// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 设置里的「统一所有文稿的格式」和「恢复」（ADR-007「统一格式」）：一篇一篇地改，几个窗口共用一份，离开设置页、关掉窗口照样做完。
//   · 开着的（连同没有标签页、还留在池子里的）经会话改，编辑器跟着变，能撤销；
//   · 没打开的占住它的位置，在同一次写协调里读出来、留原件、写回去，中间没有别人插得进来；
//   · 改以前一律先留原件（`KeptOriginals`），留不下就不改那一篇。动不了的跳过，做完一起说。
// 半路停下、App 被结束都不要紧：改过的不会再改，接着点一次就把剩下的做完。

import MarkdownCore
import Observation
import UIKit

/// 一篇没有改，是因为什么。
enum FormatSkip: Error, Hashable, CaseIterable {
    case undownloaded, missing, unreadable, notUTF8, readOnly, link, inUse, conflict, iCloudUnavailable, copyFailed, notSaved, edited

    nonisolated init(_ error: any Error) {
        self = switch error {
        case let skip as FormatSkip: skip
        case is FileOperationBlocked, is CancellationError: .inUse
        case FileImportIssue.iCloudUnavailable: .iCloudUnavailable
        case let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile: .missing
        case let error as CocoaError where error.code == .fileWriteNoPermission || error.code == .fileWriteVolumeReadOnly: .readOnly
        case let error as CocoaError where error.isFileError && error.code.rawValue >= CocoaError.fileWriteUnknown.rawValue: .notSaved
        default: .unreadable
        }
    }

    var message: String {
        switch self {
        case .undownloaded: "尚未下载，请联网后重试"
        case .missing: "找不到，可能已移动、改名或删除"
        case .unreadable: "无法读取"
        case .notUTF8: "不是UTF-8编码，需要先转换"
        case .readOnly: "文件是只读的"
        case .link: "是指向另一个文件的链接"
        case .inUse: "正在进行其他操作，请稍后重试"
        case .conflict: "有冲突的版本尚未处理"
        case .iCloudUnavailable: "iCloud不可用"
        case .copyFailed: "无法留下原件，请检查磁盘空间"
        case .notSaved: "无法存储，请检查磁盘空间或权限"
        case .edited: "统一格式后又有更改，保持不变"
        }
    }
}

struct FormatReport {
    var changed = 0
    var skipped: [(path: WorkspacePath, reason: FormatSkip)] = []
    var isStopped = false
}

@MainActor
@Observable
final class FormatUnifier {
    enum Work: Equatable {
        case checking
        case unifying(done: Int, total: Int)
        case restoring(done: Int, total: Int)
    }

    private(set) var work: Work?
    /// 留着几份原件。
    private(set) var originalCount: Int
    /// 等一篇下载、打开这么久。下载等不到的多半是断网，后面没下载的不再一篇篇等。
    @ObservationIgnored var patience: Duration = .seconds(30)

    @ObservationIgnored let originals: KeptOriginals
    @ObservationIgnored private unowned let shared: SharedAppStore
    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var isOffline = false
    /// 没打开的那一篇正等着的协调。还没轮到就能停，已经在写的写完。
    @ObservationIgnored private var closedStep: Task<Bool, any Error>?
    /// 后台时间用完了：先不开始下一篇，免得改到一半被挂起，文件一直占着。
    @ObservationIgnored private var isOutOfBackgroundTime = false
    @ObservationIgnored private var backgroundTime = UIBackgroundTaskIdentifier.invalid

    init(shared: SharedAppStore, originals: KeptOriginals) {
        self.shared = shared
        self.originals = originals
        originalCount = originals.count
    }

    /// 正在改，不能再开始一笔，也不能换写法。
    var isWorking: Bool { work != nil && work != .checking }

    /// 做完手上这一篇就停，还在等的马上不等了。
    func stop() {
        isStopping = true
        closedStep?.cancel()
    }

    // MARK: 先看要改哪些

    /// 哪些文稿里的列表和 `style` 不一样。没下载的、此刻读不出的还不知道，另列，轮到时再看。
    func candidates(for style: ListFormat) async -> (toChange: [WorkspacePath], unchecked: [WorkspacePath]) {
        guard !isWorking else { return ([], []) }
        work = .checking
        defer { if work == .checking, !Task.isCancelled { work = nil } }
        let store = shared.store
        // 装来的依赖里的说明不是用户的文稿
        let paths = store.files.filter { $0.isMarkdown && !$0.names.contains("node_modules") }
        let texts = shared.documentTexts(of: paths)
        var found: [(path: WorkspacePath, isRead: Bool)] = []
        let results = DocumentSweep.results(
            in: texts.sources, names: store.externalNames, patience: shared.linkCheckLimit, reading: texts.read
        ) { path, text -> [(path: WorkspacePath, isRead: Bool)] in
            guard let text else { return [(path, false)] }
            return style.unified(text) == nil ? [] : [(path, true)]
        }
        for await batch in results { found = batch }
        let unchecked = Set(paths.filter(store.isCloudOnlyFile)).union(found.filter { !$0.isRead }.map(\.path))
        return (found.filter(\.isRead).map(\.path), unchecked.sorted { $0.stored < $1.stored })
    }

    // MARK: 一篇一篇地做

    /// 照 `style` 改这些。已经有一笔在做的为空。`permit`：点按的那一刻签的 iCloud 许可，作废了云端的都跳过，别处的照做。
    func unify(_ paths: [WorkspacePath], as style: ListFormat, permit: ICloudImportPermit?) async -> FormatReport? {
        await run(paths, { .unifying(done: $0, total: $1) }) { [self] path in
            if let session = try await prepare(path, permit) {
                let originals = originals
                return try Self.check(await session.rewrite({ style.unified($0) }) { original, written in
                    await FileCoordination.offPool { (try? originals.keep(original, of: path, rewrittenAs: written)) != nil }
                })
            }
            return try await rewriteClosed(path, permit) { [originals] data in
                let now = DecodedDocumentText(decoding: data)
                guard now.encoding == .utf8 else { throw FormatSkip.notUTF8 }
                guard let new = style.unified(now.text) else { return nil }
                let written = Data(DocumentSaveSnapshot(editorText: new, isMarkdown: true).diskText.utf8)
                do { try originals.keep(data, of: path, rewrittenAs: written) } catch { throw FormatSkip.copyFailed }
                return written
            }
        }
    }

    /// 换回统一格式以前的原件，换回一篇就不再留它。以后又改过的不动，原件还留着。
    func restore(permit: ICloudImportPermit?) async -> FormatReport? {
        let records = Dictionary(uniqueKeysWithValues: originals.all().map { ($0.path, $0) })
        return await run(records.keys.sorted { $0.stored < $1.stored }, { .restoring(done: $0, total: $1) }) { [self] path in
            guard let record = records[path] else { return false }
            if let session = try await prepare(path, permit) {
                let text = DecodedDocumentText(decoding: record.original).text
                let isRestored = try Self.check(await session.rewrite({ now in
                    let bytes = Data(DocumentSaveSnapshot(editorText: now, isMarkdown: true).diskText.utf8)
                    return SessionBackup.digest(bytes) == record.rewritten ? text : nil
                }) { _, _ in true })
                // 留了原件、还没改就被结束的，本来就是原件
                guard isRestored || DocumentSaveSnapshot.sameText(session.currentText, text) else { throw FormatSkip.edited }
            } else {
                _ = try await rewriteClosed(path, permit) { data in
                    if data == record.original { return nil }
                    guard SessionBackup.digest(data) == record.rewritten else { throw FormatSkip.edited }
                    return record.original
                }
            }
            try? originals.remove(path)
            return true
        }
    }

    func deleteOriginals() {
        try? originals.removeAll()
        originalCount = originals.count
    }

    private func run(
        _ paths: [WorkspacePath], _ progress: (Int, Int) -> Work, each: @MainActor (WorkspacePath) async throws -> Bool
    ) async -> FormatReport? {
        guard !isWorking else { return nil }
        (isStopping, isOffline) = (false, false)
        var report = FormatReport()
        work = progress(0, paths.count)
        beginBackgroundTime()
        defer {
            endBackgroundTime()
            work = nil
            originalCount = originals.count
        }
        for (index, path) in paths.enumerated() {
            if isOutOfBackgroundTime {
                while UIApplication.shared.applicationState == .background { try? await Task.sleep(for: .milliseconds(500)) }
                beginBackgroundTime()
            }
            guard !isStopping else {
                report.isStopped = true
                break
            }
            work = progress(index, paths.count)
            do { if try await each(path) { report.changed += 1 } } catch {
                guard !isStopping || !(error is CancellationError) else {
                    report.isStopped = true
                    break
                }
                report.skipped.append((path, FormatSkip(error)))
            }
        }
        return report
    }

    private func beginBackgroundTime() {
        isOutOfBackgroundTime = false
        backgroundTime = UIApplication.shared.beginBackgroundTask(withName: "MDMdEUnifyFormats") { [weak self] in
            self?.isOutOfBackgroundTime = true
            self?.endBackgroundTime()
        }
    }

    private func endBackgroundTime() {
        guard backgroundTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTime)
        backgroundTime = .invalid
    }

    /// 轮到这一篇：云端没下载的先下载；开着的交回会话，没打开的为空。此刻动不得的抛出原因。
    private func prepare(_ path: WorkspacePath, _ permit: ICloudImportPermit?) async throws -> DocumentSession? {
        let store = shared.store, sessions = shared.sessions
        func checkPermit() throws { if path.isInICloud, permit?.isCurrent != true { throw FormatSkip.iCloudUnavailable } }
        try checkPermit()
        guard store.files.contains(path) else { throw FormatSkip.missing }
        // 没存的字还等着接回来，这时改了原件，接回来就成了冲突
        guard !shared.waitingForBackup(of: path) else { throw FormatSkip.inUse }
        if store.isCloudOnlyFile(path) || store.fileAvailability(for: path).syncStatus == .outdated {
            let download = Task { (try? await store.ensureDownloaded(path: path, waitForCurrent: true, rescanOnComplete: false)) != nil }
            guard try await wait(for: download, atMost: isOffline ? min(patience, .seconds(1)) : patience) == true else {
                isOffline = true
                throw FormatSkip.undownloaded
            }
            try checkPermit()
        }
        guard store.fileAvailability(for: path).syncStatus != .hasConflict else { throw FormatSkip.conflict }
        if let session = sessions.existingSession(for: path) {
            let opening = Task {
                await session.waitForOpening()
                await session.waitForAttachments()
            }
            guard try await wait(for: opening, atMost: patience) != nil else { throw FormatSkip.inUse }
            guard !session.hasExternalConflict else { throw FormatSkip.conflict }
            guard session.encoding == .utf8 else { throw FormatSkip.notUTF8 }
            return session
        }
        guard !sessions.isBusy(path) else { throw FormatSkip.inUse }
        return nil
    }

    /// 等一件可能很久的事。等不到为空；点了「停止」抛出取消。一小截一小截地等，App 挂起的那段时间不算。
    private func wait<Value: Sendable>(for task: Task<Value, Never>, atMost limit: Duration) async throws -> Value? {
        let step = Duration.milliseconds(200)
        for _ in 0..<Int((limit / step).rounded(.up)) {
            if let value = await task.value(atMost: step) { return value }
            if isStopping { break }
        }
        task.cancel()
        if isStopping { throw CancellationError() }
        return nil
    }

    private static func check(_ outcome: DocumentSession.RewriteOutcome) throws -> Bool {
        switch outcome {
        case .rewritten: true
        case .unchanged: false
        case .refused: throw FormatSkip.inUse
        case .copyFailed: throw FormatSkip.copyFailed
        case .notSaved: throw FormatSkip.notSaved
        }
    }

    private func rewriteClosed(
        _ path: WorkspacePath, _ permit: ICloudImportPermit?, _ change: @escaping @Sendable (Data) throws -> Data?
    ) async throws -> Bool {
        guard let url = shared.store.url(for: path) else { throw FormatSkip.missing }
        let step = Task { [sessions = shared.sessions] in
            try await sessions.withClosedDocuments(at: [path]) {
                try await WorkspaceStore.coordinatedRewrite(of: url, isCurrent: { !path.isInICloud || permit?.isCurrent == true }, change)
            }
        }
        closedStep = step
        defer { closedStep = nil }
        return try await step.value
    }
}
