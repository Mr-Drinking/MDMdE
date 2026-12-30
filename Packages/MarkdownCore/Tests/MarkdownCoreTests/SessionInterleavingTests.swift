// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 构建39审查的P0都是「流程等待期间状态变了」。这里每一步都不等上一步做完：保存、另存、比对磁盘可以停在
/// 被挂住的协调上，期间插进输入、外部修改、推进时钟、写入故障、断开，以及修剪了又借走。打开也不等它做完：
/// 系统文稿读完、结果还没回到会话的那一段有长有短，期间照样来外部修改，照样离开又回来。
@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    func testRandomInterleavedSessionSequences() async throws {
        let seeds = SequenceRun.seeds("INTERLEAVE")
        for seed in seeds {
            let trace = SequenceRun(seed: seed, verbose: seeds.lowerBound == seeds.upperBound)
            var rng = SeededGenerator(seed: seed)
            let w = World()
            let url = URL(fileURLWithPath: "/local/交错.md")
            w.files.install("原文\n", at: url)
            // 有的地方一条通知也不来（比如网络盘），只靠巡检看修改时间
            let isSilent = Int.random(in: 0..<4, using: &rng) == 0
            var sessions: [WatchedSession] = []
            var documents: [MemoryDocument] = []
            var latest: String?
            var detachedAt: Int?
            var tasks: [Task<Void, Never>] = []

            /// 回到这一页。上一个会话还没关完的借不到，返回空，下一次再借。
            func borrow() -> WatchedSession? {
                let gaps = (0..<4).map { _ in Int.random(in: 0...60, using: &rng) }
                return w.pool.obtain(path: "交错.md", fileURL: url, reuse: { _ in }) {
                    let document = MemoryDocument(fileURL: url, files: w.files)
                    var openings = 0
                    document.beforeOpenCompletes = {
                        openings += 1
                        for _ in 0..<gaps[openings % gaps.count] { await Task.yield() }
                    }
                    let session = WatchedSession(logicalPath: "交错.md", document: document, files: w.files, clock: w.files.clock)
                    documents.append(document)
                    sessions.append(session)
                    return session
                } as? WatchedSession
            }

            if Int.random(in: 0..<4, using: &rng) == 0 {
                trace.record("协调一开始就挂住")
                w.files.holdCoordination()
            }
            var draft = try XCTUnwrap(borrow())
            /// 离开了，还没借到。
            var isAway = false

            func comeBack() {
                guard let session = borrow() else { return isAway = true }
                draft = session
                isAway = false
            }

            func settle() async {
                for _ in 0..<8 { await Task.yield() }
            }

            func violation() -> String? {
                if documents.contains(where: { $0.readCollisions > 0 }) { return "系统的重读在途，会话又叫它读了一次" }
                if documents.contains(where: { $0.opensWhileOpen > 0 }) { return "系统文稿已经开着，会话又叫它打开" }
                if !isAway, w.pool.session(id: draft.id) !== draft { return "会话离开了会话池" }
                return Self.interleavingViolation(
                    shown: draft.currentText, files: w.files, url: url, latest: latest, detachedAt: detachedAt
                )
            }

            for step in 0..<30 {
                if isAway { comeBack() }
                let draft = draft
                switch Int.random(in: 0..<17, using: &rng) {
                case 0...2:
                    let text = "输入\(step)"
                    trace.record(text)
                    draft.applyExternalBatchReplacement(text)
                    if draft.currentText == text { latest = text }
                case 3:
                    trace.record("保存")
                    tasks.append(Task { _ = await draft.flushSaveIfNeeded() })
                case 4:
                    trace.record("另存")
                    tasks.append(Task { _ = await draft.saveCopyOfCurrentText(into: self.copies) })
                case 5:
                    trace.record("回前台比对")
                    tasks.append(Task { await draft.scheduleExternalModificationCheck().value })
                case 6:
                    let milliseconds = Int.random(in: 0...2600, using: &rng)
                    trace.record("推进\(milliseconds)毫秒")
                    await w.files.clock.advance(by: milliseconds, waiting: false)
                case 7:
                    trace.record("挂住协调")
                    w.files.holdCoordination()
                case 8:
                    trace.record("放开协调")
                    w.files.releaseCoordination()
                case 9:
                    let text = "外部\(step)"
                    // 整份换过的、修改时间没变的，都要有通知才认得出
                    switch isSilent ? 3 : Int.random(in: 0..<4, using: &rng) {
                    case 0:
                        trace.record(text + "，整份换过")
                        try w.files.deleteExternally(at: url)
                        w.files.writeExternally(text, at: url)
                    case 1:
                        trace.record(text + "，修改时间没变")
                        w.files.writeExternallyPreservingTimestamp(text, at: url, notifies: true)
                    default:
                        trace.record(text + (isSilent ? "，没有通知" : ""))
                        if isSilent { w.files.deliveryDelays = [[]] }
                        w.files.writeExternally(text, at: url)
                    }
                case 10:
                    let faults: [MemoryFileSystem.Failure?] = [nil, nil, .noSpace, .permissionDenied, .interrupted]
                    let fault = faults.randomElement(using: &rng)!
                    trace.record("写入故障" + (fault.map { "\($0)" } ?? "清除"))
                    w.files.writeFailure = fault
                case 11...12:
                    // 可以停在读盘上，也可以读到了还没交出来
                    let turns = Int.random(in: 0...12, using: &rng)
                    trace.record("系统自行重读，读到后隔\(turns)拍交出")
                    let document = draft.backing as! MemoryDocument
                    tasks.append(Task {
                        await document.rereadBySystem { for _ in 0..<turns { await Task.yield() } }
                    })
                case 13...15 where detachedAt == nil:
                    // 离开以后修剪，隔几拍又点回来。没载入完的当场修剪，关掉了的重新打开
                    let turns = Int.random(in: 0...20, using: &rng)
                    trace.record("修剪，隔\(turns)拍又借走")
                    let id = draft.id
                    isAway = true
                    // 和App一样，修剪轮到时先看有没有窗口在用
                    tasks.append(Task { await w.pool.closeUnusedSession(id) { _ in isAway } })
                    for _ in 0..<turns { await Task.yield() }
                    comeBack()
                default:
                    if step >= 20, detachedAt == nil, !isAway {
                        trace.record("断开")
                        draft.detach(.deletedRemotely)
                        detachedAt = w.files.history(at: url).count
                    } else {
                        trace.record("空转")
                    }
                }
                await settle()
                if let message = violation() {
                    w.files.releaseCoordination()
                    return XCTFail(trace.failure(message))
                }
            }

            // 收尾：放开协调、清掉故障、走完时钟，等所有任务和会话自己排的检查结束；没断开、没冲突时最后一次保存必须存得进去。
            trace.record("收尾")
            w.files.writeFailure = nil
            for _ in 0..<2 {
                w.files.releaseCoordination()
                await w.files.clock.advance(by: 5000, waiting: false)
                for task in tasks + w.files.clock.startedActions { await task.value }
                if isAway { comeBack() }
                await draft.waitForOpening()
                for session in sessions { await session.waitForChecks() }
            }
            // 没有通知的只靠这一次巡检，有通知的不用它补
            if isSilent { await w.pool.checkExternalModifications().value }
            if isAway || !(draft.isLoaded || draft.isDetached) { return XCTFail(trace.failure("信号都停下，这一页还是没打开")) }
            if !draft.isDetached, !draft.hasExternalConflict {
                if draft.isCheckingExternalRemoval { return XCTFail(trace.failure("原件在，还停在核对里")) }
                let disk = w.files.text(at: url) ?? ""
                if !draft.hasUnsavedChanges, Self.trimmed(disk) != Self.trimmed(draft.currentText) {
                    return XCTFail(trace.failure("信号都停下、没有要存的字，编辑器里却不是磁盘上的这一版“\(disk)”"))
                }
                if draft.hasUnsavedChanges, !draft.backing.hasUnsavedChanges {
                    return XCTFail(trace.failure("还有没存的字，系统文稿却当成没有改动"))
                }
            }
            let saved = await draft.flushSaveIfNeeded()
            if let message = violation() { return XCTFail(trace.failure(message)) }
            if !draft.isDetached, !draft.hasExternalConflict {
                let disk = w.files.text(at: url) ?? ""
                if !saved || Self.trimmed(disk) != Self.trimmed(draft.currentText) {
                    return XCTFail(trace.failure("没断开、没冲突，最后仍存不进原件"))
                }
            }
        }
    }

    private static func trimmed(_ text: String) -> String {
        text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    /// 三条不变量：用户最新的输入在编辑器、原件或副本里；会话不写在它没读进的外部修改之后；断开后不写原件。
    private static func interleavingViolation(
        shown: String, files: MemoryFileSystem, url: URL, latest: String?, detachedAt: Int?
    ) -> String? {
        let history = files.history(at: url)
        var written: [String] = []
        var unseenExternal: String?
        for entry in history {
            switch entry {
            case .external(let text):
                unseenExternal = text
            case .adopted(let text):
                if text == unseenExternal { unseenExternal = nil }
            case .session(let text):
                if let unseenExternal { return "保存盖掉了没读进的外部修改“\(unseenExternal)”" }
                written.append(text)
            }
        }
        let kept = ([shown] + written + files.copies.compactMap(files.text(at:))).map(trimmed)
        if let latest, !kept.contains(trimmed(latest)) { return "最新输入“\(latest)”不在编辑器、原件或副本里" }
        if let detachedAt, history.dropFirst(detachedAt).contains(where: {
            if case .session = $0 { true } else { false }
        }) {
            return "断开以后写了原件"
        }
        return nil
    }
}
