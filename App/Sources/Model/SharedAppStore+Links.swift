// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 断链检查、反向链接和写链接时补全的接线：看哪些文稿、用谁的字、磁盘上有没有，从工作区和会话池取。
// 怎么判断在包里（`LinkCheck`、`Backlinks`、`LinkCompletion`），链接由 `LinkAnalyzer` 认。只读，不写盘，也不触发下载。

import Foundation
import MarkdownCore

/// 写链接时列出来的（`LinkCompletion`）。
enum LinkCompletionItems {
    /// 文件夹里有什么，索引里当场查得到。
    case ready([LinkCompletion.Item])
    /// 标题要读正文，算好一批交一批，接在已经交出来的后面。
    case arriving(AsyncStream<[LinkCompletion.Item]>)
}

extension SharedAppStore {
    /// 在后台看一批文稿要用的（交给 `DocumentSweep`）。打开着的用编辑器里的字，没存盘的也算；没打开的到磁盘上读。
    struct DocumentTexts {
        fileprivate(set) var sources: [DocumentSweep.Source] = []
        /// 没有列进来的有几篇：没下载的，不触发下载；不知道在磁盘上哪儿的。
        fileprivate(set) var skipped = 0
        /// 没打开的各在磁盘上哪儿，排哪一队读。
        fileprivate var files: [WorkspacePath: (url: URL, lane: String)] = [:]

        /// 读一篇没打开的。各处各排各的队：一处的盘停住，占不满保存、新建要用的（`FileCoordination`）。
        var read: @Sendable (WorkspacePath) async -> String? {
            { [files] path in
                guard let file = files[path] else { return nil }
                return try? await WorkspaceStore.loadText(from: file.url, lane: file.lane)
            }
        }
    }

    func documentTexts(of paths: some Sequence<WorkspacePath>) -> DocumentTexts {
        var texts = DocumentTexts()
        for path in paths {
            if let session = sessions.existingSession(for: path), session.isLoaded {
                texts.sources.append(.init(path: path, text: session.currentText))
            } else if !store.isCloudOnlyFile(path), let url = store.url(for: path) {
                texts.files[path] = (url, store.indexPart(of: path).readingLane)
                texts.sources.append(.init(path: path, text: nil))
            } else {
                texts.skipped += 1
            }
        }
        return texts
    }

    /// 一篇文稿里的断链，照它此刻的正文和文件索引算。没载入完、算不出来、途中关掉或者取消了为空。
    /// 和原件断开的、冻结的旧页也为空：它在的那个位置，现在放着的也许是别的文件夹、别的账号里的东西，查到的不算。
    func linkReport(for session: DocumentSession) async -> LinkCheck.Report? {
        guard session.isLoaded, !session.isDetached, !session.isFrozen else { return nil }
        let path = session.logicalPath
        let report = await linkReport(on: session.currentText, at: path)
        // 查的途中断开了、冻结了，或者它所在的文件夹换了名字、移除了：原来的名字可能已经归了别的文件夹，查到的不算
        let isInPlace = !session.isClosed && !session.isDetached && !session.isFrozen && session.logicalPath == path
        return Task.isCancelled || !isInPlace ? nil : report
    }

    /// 没打开的一篇，照盘上的字查。没下载的、读不出的为空，也不触发下载。
    func linkReport(ofUnopened path: WorkspacePath) async -> LinkCheck.Report? {
        guard let url = store.url(for: path), let text = await store.loadText(at: path) else { return nil }
        let report = await linkReport(on: text, at: path)
        // 同上：途中这个路径归了别的文件，查到的不算
        return Task.isCancelled || store.url(for: path) != url ? nil : report
    }

    private func linkReport(on text: String, at path: WorkspacePath) async -> LinkCheck.Report? {
        guard let analysis = await linkAnalyzer.analysis(of: text) else { return nil }
        return await LinkCheck.report(
            on: analysis, of: text, at: path, files: store.files, folders: store.folders, names: store.externalNames, settings: store.settingsMap,
            presence: { [store, linkCheckLimit] paths in await store.presenceOnDisk(of: paths, atMost: linkCheckLimit) },
            analyses: { [weak self] paths in await self?.linkAnalyses(of: paths) ?? [:] }
        )
    }

    /// 这些文稿里有哪些锚点。没下载的、到时限还没读到的，不交回；云端有更新、还没下来的也不交回：新的那份里也许就有。
    private func linkAnalyses(of paths: Set<WorkspacePath>) async -> [WorkspacePath: LinkAnalysis] {
        let texts = documentTexts(of: paths.filter { path in
            let state = store.fileAvailability(for: path)
            return !state.canRequestDownload && state.syncStatus != .downloading
        })
        let results = DocumentSweep.results(in: texts.sources, names: store.externalNames, within: linkCheckLimit, reading: texts.read) { [linkAnalyzer] path, text in
            guard let text, let analysis = await linkAnalyzer.analysis(of: text) else { return [(path: WorkspacePath, analysis: LinkAnalysis)]() }
            return [(path, analysis)]
        }
        var found: [WorkspacePath: LinkAnalysis] = [:]
        for await latest in results { found = Dictionary(latest.map { ($0.path, $0.analysis) }) { first, _ in first } }
        return found
    }

    /// 找别的文稿里指向 `target`（文稿、图片、附件都行）的链接，一次次交出目前找到的全部，都看完了返回。任务取消了马上停。
    /// 几处的文稿都要看，到时限还没读到的算没看成：等着的话，一个不回应的文件夹会让每个文件的面板都一直找下去。
    /// 索引没齐的几处（`WorkspaceStore.unlistedStages`），还没扫到的文稿不在里面。
    func findBacklinks(to target: WorkspacePath, _ update: (Backlinks.Report) -> Void) async {
        let files = store.files
        // 看的时候文件夹可能换了名字
        let names = store.folderNames()
        let texts = documentTexts(of: Backlinks.candidates(for: target, in: files))
        let reports = Backlinks.reports(
            for: target, in: texts.sources, files: files, folders: store.folders, names: store.externalNames, patience: linkCheckLimit, reading: texts.read
        ) { [linkAnalyzer] text in await linkAnalyzer.analysis(of: text) }
        for await report in reports {
            guard !Task.isCancelled else { return }
            update(.init(
                links: report.links.compactMap { link in
                    store.listedPath(link.path, since: names).map { .init(path: $0, link: link.link, excerpt: link.excerpt) }
                },
                unread: report.unread + texts.skipped
            ))
        }
    }

    /// 在 `session` 这一篇里写链接，写到 `place` 这里时该列什么。不是 Markdown 的不列；和原件断开的、冻结的旧页也不列，理由同上。
    /// 标题读的是打开着的编辑器里的字，没打开的读盘；没下载的不去下载，也就没有它的标题。
    func linkCompletionItems(at place: LinkCompletion.Place, in session: DocumentSession) -> LinkCompletionItems {
        let document = session.logicalPath
        guard document.isMarkdown, session.isLoaded, !session.isDetached, !session.isFrozen else { return .ready([]) }
        switch place.request {
        case .folder:
            guard let folder = LinkCompletion.folder(at: place, in: document, names: store.externalNames) else { return .ready([]) }
            let section = WorkspaceSection(folder.scope)
            // 没有名字的是放着根文件夹的那一层，列的是各个根文件夹和散文件
            let isTop = folder.names.isEmpty
            guard isTop || store.isFolder(folder) else { return .ready([]) }
            let children = isTop ? store.workspaces(in: section).map(\.path) + store.rootLooseFiles(in: section) : store.children(of: folder)
            return .ready(LinkCompletion.items(
                for: children, folders: store.folders, names: store.externalNames, looseFiles: store.rootLooseFiles(in: section),
                sectionTitle: section.sectionTitle(localDeviceName: store.localDeviceName), at: place, in: document
            ))
        case .headings(let written):
            var path: WorkspacePath? = document
            if !written.isEmpty {
                let match = LocalLinkMatch.resolve(written, from: document, files: store.files, folders: store.folders, names: store.externalNames)
                path = if case .exact(let file) = match { file } else { nil }
            }
            guard let path, path.isMarkdown else { return .ready([]) }
            return .arriving(headingItems(in: [[path]], within: linkCheckLimit, at: place, from: document))
        case .allHeadings:
            // 本篇的先列出来，别的读到一篇接一篇。没有时限：列表开着就接着读，收起就停
            let others = LinkCompletion.nearbyDocuments(of: document, in: store.files, names: store.externalNames)
            return .arriving(headingItems(in: [[document], others], within: nil, at: place, from: document))
        }
    }

    /// 一组一组地看这些文稿里的标题。
    private func headingItems(
        in groups: [[WorkspacePath]], within time: Duration?, at place: LinkCompletion.Place, from document: WorkspacePath
    ) -> AsyncStream<[LinkCompletion.Item]> {
        AsyncStream { continuation in
            let task = Task {
                for paths in groups where !Task.isCancelled {
                    let texts = documentTexts(of: paths)
                    let results = DocumentSweep.results(in: texts.sources, names: store.externalNames, within: time, reading: texts.read) { [linkAnalyzer] path, text in
                        guard let text, let analysis = await linkAnalyzer.analysis(of: text) else { return [(path: WorkspacePath, items: [LinkCompletion.Item])]() }
                        return [(path, LinkCompletion.items(for: LinkCompletion.targets(in: text, analysis), in: path, at: place, from: document))]
                    }
                    // 每次交出来的是目前的全部，按路径排的；已经列出来的不能挪，只取新来的
                    var seen: Set<WorkspacePath> = []
                    for await found in results {
                        let news = found.filter { seen.insert($0.path).inserted }.flatMap(\.items)
                        if !news.isEmpty { continuation.yield(news) }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
