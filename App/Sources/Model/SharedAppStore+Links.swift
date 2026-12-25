// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 断链检查和反向链接的接线：看哪些文稿、用谁的字、磁盘上有没有，从工作区和会话池取。
// 怎么判断在包里（`LinkCheck`、`Backlinks`），链接由 `LinkAnalyzer` 认。只读，不写盘，也不触发下载。

import Foundation
import MarkdownCore

extension SharedAppStore {
    /// 在后台看一批文稿要用的（交给 `DocumentSweep`）。打开着的用编辑器里的字，没存盘的也算；没打开的到磁盘上读。
    struct DocumentTexts {
        fileprivate(set) var sources: [DocumentSweep.Source] = []
        /// 没有列进来的有几篇：没下载的，不触发下载；不知道在磁盘上哪儿的。
        fileprivate(set) var skipped = 0
        fileprivate var urls: [String: URL] = [:]

        /// 读一篇没打开的。
        var read: @Sendable (String) async -> String? {
            { [urls] path in
                guard let url = urls[path] else { return nil }
                return try? await WorkspaceStore.loadText(from: url)
            }
        }
    }

    func documentTexts(of paths: some Sequence<String>) -> DocumentTexts {
        var texts = DocumentTexts()
        for path in paths {
            if let session = sessions.existingSession(for: path), session.isLoaded {
                texts.sources.append(.init(path: path, text: session.currentText))
            } else if !store.isCloudOnlyFile(path), let url = store.url(for: path) {
                texts.urls[path] = url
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
    func linkReport(ofUnopened path: String) async -> LinkCheck.Report? {
        guard let url = store.url(for: path), let text = await store.loadText(at: path) else { return nil }
        let report = await linkReport(on: text, at: path)
        // 同上：途中这个路径归了别的文件，查到的不算
        return Task.isCancelled || store.url(for: path) != url ? nil : report
    }

    private func linkReport(on text: String, at path: String) async -> LinkCheck.Report? {
        guard let analysis = await linkAnalyzer.analysis(of: text) else { return nil }
        return await LinkCheck.report(
            on: analysis, of: text, at: path, files: store.files, folders: store.folders,
            presence: { [store, linkCheckLimit] paths in await store.presenceOnDisk(of: paths, atMost: linkCheckLimit) },
            analyses: { [weak self] paths in await self?.linkAnalyses(of: paths) ?? [:] }
        )
    }

    /// 这些文稿里有哪些锚点。没下载的、到时限还没读到的，不交回；云端有更新、还没下来的也不交回：新的那份里也许就有。
    private func linkAnalyses(of paths: Set<String>) async -> [String: LinkAnalysis] {
        let texts = documentTexts(of: paths.filter { path in
            let state = store.fileAvailability(for: path)
            return !state.canRequestDownload && state.syncStatus != .downloading
        })
        let results = DocumentSweep.results(in: texts.sources, within: linkCheckLimit, reading: texts.read) { [linkAnalyzer] path, text in
            guard let text, let analysis = await linkAnalyzer.analysis(of: text) else { return [(path: String, analysis: LinkAnalysis)]() }
            return [(path, analysis)]
        }
        var found: [String: LinkAnalysis] = [:]
        for await latest in results { found = Dictionary(latest.map { ($0.path, $0.analysis) }) { first, _ in first } }
        return found
    }

    /// 找别的文稿里指向 `target`（文稿、图片、附件都行）的链接，一次次交出目前找到的全部，都看完了返回。任务取消了马上停。
    /// `target` 那一份索引没齐时（`WorkspaceStore.stage(of:)`），还没扫到的文稿不在里面。
    func findBacklinks(to target: String, _ update: (Backlinks.Report) -> Void) async {
        let files = store.files
        // 看的时候文件夹可能换了名字
        let names = store.folderNames()
        let texts = documentTexts(of: Backlinks.candidates(for: target, in: files))
        let reports = Backlinks.reports(for: target, in: texts.sources, files: files, reading: texts.read) { [linkAnalyzer] text in
            await linkAnalyzer.analysis(of: text)
        }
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
}
