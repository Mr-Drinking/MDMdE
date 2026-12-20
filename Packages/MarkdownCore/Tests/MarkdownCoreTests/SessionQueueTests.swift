// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    func testQueuedSaves() async throws {
        let w = World()
        let draft = try await w.open("甲")
        let other = try await w.open("乙")
        draft.applyExternalBatchReplacement("第一版")
        let barrier = w.files.suspendCoordination()
        let copy = try await barrier.start { await draft.saveCopyOfCurrentText(into: self.copies) }
        let requests = (0..<5).map { _ in Task { await draft.flushSaveIfNeeded() } }
        for _ in 0..<30 { await Task.yield() }
        draft.applyExternalBatchReplacement("最后一版")
        await w.files.clock.advance(by: 60_000, waiting: false)
        other.applyExternalBatchReplacement("乙仍能保存")
        let savedOther = await other.flushSaveIfNeeded()
        XCTAssertTrue(savedOther)
        XCTAssertEqual(w.files.text(at: other.fileURL), "乙仍能保存\n")
        XCTAssertTrue(draft.isSaving)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
        barrier.release()
        let copied = try await copy.value
        XCTAssertNotNil(copied)
        for request in requests {
            let saved = await request.value
            XCTAssertTrue(saved)
        }
        for task in w.files.clock.startedActions { await task.value }
        XCTAssertEqual(w.files.copies.compactMap(w.files.text(at:)), ["第一版\n"])
        XCTAssertEqual(w.files.history(at: draft.fileURL), [.external("原文\n"), .adopted("原文\n"), .session("最后一版\n")])
        XCTAssertEqual(draft.backing.lastSavedContents.text.revision, draft.mutationRevision)
        XCTAssertFalse(draft.isSaving)
    }

    func testCancelledSave() async throws {
        let w = World()
        let draft = try await w.open("取消")
        draft.applyExternalBatchReplacement("等候中")
        draft.backUpNow()
        let barrier = w.files.suspendCoordination()
        let task = try await barrier.start { await draft.flushSaveIfNeeded() }
        task.cancel()
        barrier.release()
        let saved = try await task.value
        XCTAssertFalse(saved)
        XCTAssertTrue(draft.hasUnsavedChanges)
        XCTAssertNil(draft.lastSaveError)
        XCTAssertNil(draft.backing.lastSavedContents.text.revision)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[draft.id]?.text, "等候中")
    }

    func testDiscardInvalidatesQueuedWork() async throws {
        let w = World()
        let draft = try await w.open("放弃")
        draft.applyExternalBatchReplacement("不要写出")
        let barrier = w.files.suspendCoordination()
        let saving = try await barrier.start { await draft.flushSaveIfNeeded() }
        let copy = Task { await draft.saveCopyOfCurrentText(into: copies) }
        let followUp = Task { await draft.flushSaveIfNeeded() }
        for _ in 0..<30 { await Task.yield() }
        XCTAssertTrue(w.pool.discardNow(id: draft.id, revision: draft.mutationRevision, text: draft.currentText) {})
        XCTAssertNil(w.pool.existingSession(for: draft.logicalPath))
        XCTAssertTrue(w.pool.isBusy(draft.logicalPath))
        XCTAssertNil(w.pool.obtain(path: draft.logicalPath, fileURL: draft.fileURL, reuse: { _ in
            XCTFail("不借出已关会话")
        }, create: { XCTFail("旧文稿还没关完"); return draft }))
        for _ in 0..<30 { await Task.yield() }
        XCTAssertFalse(draft.backing.isOriginalClosed)
        barrier.release()
        let saved = try await saving.value
        let copied = await copy.value
        let repeated = await followUp.value
        XCTAssertFalse(saved || repeated)
        XCTAssertNil(copied)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
        XCTAssertTrue(w.files.copies.isEmpty)
        for _ in 0..<1000 where w.pool.session(id: draft.id) != nil { await Task.yield() }
        XCTAssertNil(w.pool.session(id: draft.id))
        XCTAssertFalse(w.pool.isBusy(draft.logicalPath))
        let reopened = try obtain(w, path: draft.logicalPath, url: draft.fileURL)
        await reopened.waitForOpening()
        XCTAssertNotEqual(reopened.id, draft.id)
        XCTAssertTrue(reopened.canEdit)
    }

    /// 通知在写入途中送达，磁盘后来又变了。不能丢掉通知，也不能把旧通知的正文盖到编辑器上。
    func testNotificationDuringSave() async throws {
        let w = World()
        let draft = try await w.open("通知")
        draft.applyExternalBatchReplacement("本机")
        let barrier = w.files.suspendCoordination()
        let saving = try await barrier.start { await draft.flushSaveIfNeeded() }
        draft.backing.onPresentedItemDidChange?()
        for _ in 0..<20 { await Task.yield() }
        w.files.changeObservers.append { [weak w] url in
            guard let w, w.files.text(at: url) == "本机\n" else { return }
            w.files.writeExternally("后来", at: url)
        }
        barrier.release()
        let saved = try await saving.value
        XCTAssertTrue(saved)
        for _ in 0..<1000 where draft.currentText != "后来" { await Task.yield() }
        XCTAssertEqual(draft.currentText, "后来")
        XCTAssertEqual(w.files.text(at: draft.fileURL), "后来")
        XCTAssertFalse(draft.hasExternalConflict)
    }

    @MainActor private final class NestedSession: DocumentSessionCore {
        var nestedResult: String?
        override func waitForAttachments() async {
            nestedResult = await saveCopyOfCurrentText(into: URL(fileURLWithPath: "/nested"))
        }
    }

    func testNestedSessionOperation() async throws {
        let w = World()
        let url = URL(fileURLWithPath: "/local/嵌套.md")
        w.files.install("原件", at: url)
        let draft = NestedSession(logicalPath: "嵌套.md", document: MemoryDocument(fileURL: url, files: w.files),
                                  files: w.files, clock: w.files.clock)
        await draft.startOpening(snapshot: nil).value
        let closed = await draft.closeDocument()
        XCTAssertTrue(closed)
        XCTAssertNil(draft.nestedResult)
        XCTAssertTrue(w.files.copies.isEmpty)
    }
}

@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    /// 存不进也只尝试一次，不能拿第一次失败后第二次重试成功冒充合并。
    func testQueuedSavesShareFailureAndSkipCancelledCaller() async throws {
        let w = World()
        let draft = try await w.open("排队")
        draft.applyExternalBatchReplacement("输入")
        let barrier = w.files.suspendCoordination()
        let copy = try await barrier.start { await draft.saveCopyOfCurrentText(into: self.copies) }
        let cancelled = Task { await draft.flushSaveIfNeeded() }
        for _ in 0..<1000 where !draft.isSaving { await Task.yield() }
        cancelled.cancel()
        let saves = (0..<4).map { _ in Task { await draft.flushSaveIfNeeded() } }
        for _ in 0..<30 { await Task.yield() }
        w.files.writeFailure = .noSpace
        barrier.release()
        _ = try await copy.value
        for request in saves + [cancelled] {
            let result = await request.value
            XCTAssertFalse(result)
        }
        XCTAssertEqual(w.files.originalAttempts, 1)
        XCTAssertEqual(w.files.peakWrites, 1)
        XCTAssertTrue(draft.hasUnkeptChanges)
        XCTAssertFalse(draft.isSaving)
    }

    /// 两个窗口共用一篇，挂起第一笔协调，在其间插入写入、取消、外改、关闭和故障。
    /// 每个版本的正文都不同，用实际写入历史核验保存记录。
    func testRandomQueuedSessionSequences() async throws {
        let seeds = SequenceRun.seeds("QUEUE")
        for seed in seeds {
            let trace = SequenceRun(seed: seed, verbose: seeds.count == 1)
            var rng = SeededGenerator(seed: seed)
            let w = World()
            let draft = try await w.open("队列")
            let other = try obtain(w, path: draft.logicalPath, url: draft.fileURL)
            let windows = [draft, other]
            draft.applyExternalBatchReplacement("初稿")
            var versions = [draft.mutationRevision: "初稿"]
            var jobs: [Task<Void, Never>] = []
            let url = draft.fileURL
            var outside: String?
            let firstIsCopy = Bool.random(using: &rng)
            w.files.holdCoordination()
            defer { w.files.releaseCoordination() }
            trace.record(firstIsCopy ? "挂起另存" : "挂起保存")
            jobs.append(Task {
                if firstIsCopy { _ = await draft.saveCopyOfCurrentText(into: self.copies) }
                else { _ = await draft.flushSaveIfNeeded() }
            })
            for _ in 0..<1000 where w.files.heldCount == 0 { await Task.yield() }
            guard w.files.heldCount == 1 else { return XCTFail(trace.failure("没有挂起第一笔操作")) }

            func violation() -> String? {
                if w.files.peakWrites > 1 || w.files.heldCount > 1 { return "同一篇同时进入多次协调" }
                let writes = w.files.history(at: url).compactMap { entry -> String? in
                    if case .session(let text) = entry { return text }
                    return nil
                }
                if let revision = draft.backing.lastSavedContents.text.revision {
                    guard let text = versions[revision], writes.last == text + "\n" else { return "已保存版本与写入历史不符" }
                }
                if let outside, w.files.text(at: url) != outside { return "未采用的外部版本被覆盖" }
                if let text = versions[draft.mutationRevision], draft.currentText != text, !writes.contains(text + "\n") {
                    return "输入消失"
                }
                if draft.isClosed && draft.hasUnkeptChanges { return "未保存就关稿" }
                return nil
            }

            for step in 0..<12 {
                let window = Int.random(in: 0...1, using: &rng)
                let session = windows[window]
                let action = Int.random(in: 0...8, using: &rng)
                if step == 8 {
                    trace.record("恢复协调")
                    w.files.releaseCoordination()
                } else if !draft.isClosed {
                    switch action {
                    case 0, 1:
                        let text = "窗口\(window)输入\(step)"
                        trace.record(text)
                        session.applyExternalBatchReplacement(text)
                        if session.currentText == text { versions[session.mutationRevision] = text }
                    case 2:
                        trace.record("窗口\(window)保存")
                        jobs.append(Task { _ = await session.flushSaveIfNeeded() })
                    case 3:
                        trace.record("窗口\(window)另存")
                        jobs.append(Task { _ = await session.saveCopyOfCurrentText(into: self.copies) })
                    case 4 where step < 8:
                        let text = "外部\(step)"
                        trace.record(text)
                        outside = text
                        w.files.writeExternally(text, at: url)
                    case 5:
                        let faults: [MemoryFileSystem.Failure?] = [nil, .noSpace, .permissionDenied, .interrupted]
                        w.files.writeFailure = faults.randomElement(using: &rng)!
                        trace.record("故障\(String(describing: w.files.writeFailure))")
                    case 6:
                        let index = Int.random(in: jobs.indices, using: &rng)
                        trace.record("取消任务\(index)")
                        jobs[index].cancel()
                    case 7:
                        trace.record("窗口\(window)关稿")
                        jobs.append(Task { _ = await session.closeDocument() })
                    default:
                        trace.record("推进时钟")
                        await w.files.clock.advance(by: 2100, waiting: false)
                    }
                }
                for _ in 0..<3 { await Task.yield() }
                if let message = violation() { return XCTFail(trace.failure(message)) }
            }
            for job in jobs + w.files.clock.startedActions { await job.value }
            await draft.checkExternalModification()
            if let message = violation() { return XCTFail(trace.failure(message)) }
        }
    }
}

@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    func testQueuedCopyKeepsRequestedVersion() async throws {
        let w = World()
        let draft = try await w.open("排队另存")
        draft.applyExternalBatchReplacement("请求另存时的字")
        let barrier = w.files.suspendCoordination()
        let save = try await barrier.start { await draft.flushSaveIfNeeded() }
        let copy = Task { await draft.saveCopyOfCurrentText(into: copies) }
        for _ in 0..<100 where !draft.isSavingCopy { await Task.yield() }
        XCTAssertTrue(draft.isSavingCopy)
        draft.applyExternalBatchReplacement("另存之后才输入")
        barrier.release()
        _ = try await save.value
        let name = await copy.value
        XCTAssertNotNil(name)
        XCTAssertEqual(w.files.copies.compactMap(w.files.text(at:)), ["请求另存时的字\n"])
        XCTAssertEqual(w.files.text(at: draft.fileURL), "另存之后才输入\n")
    }

    func testDirectDiscardInvalidatesSaveBeforeClosingBacking() async throws {
        let w = World()
        let draft = try await w.open("直接放弃")
        draft.applyExternalBatchReplacement("未保存")
        let barrier = w.files.suspendCoordination()
        let saving = try await barrier.start { await draft.flushSaveIfNeeded() }
        let discard = Task { await draft.discardAndCloseDocument() }
        for _ in 0..<100 where !draft.isClosed { await Task.yield() }
        XCTAssertTrue(draft.isClosed)
        XCTAssertFalse(draft.backing.isOriginalClosed)
        barrier.release()
        let saved = try await saving.value
        await discard.value
        XCTAssertFalse(saved)
        XCTAssertTrue(draft.backing.isOriginalClosed)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
    }
}

@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    /// 取快照的同步回调不能等待队列。从里面另外启动的共享任务可以在本次保存之后运行。
    func testIndependentRequestFromSnapshotCallback() async throws {
        let w = World()
        let draft = try await w.open("回调")
        draft.applyExternalBatchReplacement("第一版")
        let provider = draft.backing.textProvider
        var next: Task<Bool, Never>?
        draft.backing.textProvider = {
            draft.backing.textProvider = provider
            next = Task {
                draft.applyExternalBatchReplacement("第二版")
                return await draft.flushSaveIfNeeded()
            }
            return provider?() ?? ""
        }
        let barrier = w.files.suspendCoordination()
        let task = try await barrier.start { await draft.flushSaveIfNeeded() }
        for _ in 0..<100 where draft.currentText != "第二版" { await Task.yield() }
        XCTAssertEqual(draft.currentText, "第二版")
        barrier.release()
        let first = try await task.value
        XCTAssertTrue(first)
        let second = await next?.value
        XCTAssertEqual(second, true)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "第二版\n")
    }
}
