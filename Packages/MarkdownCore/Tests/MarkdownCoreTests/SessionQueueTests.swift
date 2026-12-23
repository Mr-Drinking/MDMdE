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
                let action = Int.random(in: 0...9, using: &rng)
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
                    case 8 where session.hasExternalConflict:
                        trace.record("窗口\(window)保留本机解决冲突")
                        jobs.append(Task {
                            await session.resolveConflictInQueue {
                                guard let disk = await session.coordinatedReadDataWithModDate() else { return }
                                session.noteKnownDiskModificationDate(disk.modDate)
                                let backedUp = String(decoding: disk.data, as: UTF8.self)
                                let result = await session.saveLocalConflictVersion(overwriting: SessionBackup.digest(disk.data))
                                if result == .saved, outside == backedUp { outside = nil }
                            }
                        })
                    default:
                        trace.record("推进时钟")
                        await w.files.clock.advance(by: 2100, waiting: false)
                    }
                }
                for _ in 0..<3 { await Task.yield() }
                if let message = violation() { return XCTFail(trace.failure(message)) }
            }
            for job in jobs + w.files.clock.startedActions { await job.value }
            await draft.scheduleExternalModificationCheck().value
            if let message = violation() { return XCTFail(trace.failure(message)) }
            if draft.isSaving || draft.isSavingCopy {
                return XCTFail(trace.failure("全部操作结束后仍有保存状态残留"))
            }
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

@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    /// P1-1：排在冲突处理后面的保存不能拉高写盘状态把冲突处理中止；干净文稿排队不误入saving。
    func testConflictResolutionNotBlockedByQueuedSave() async throws {
        let w = World()
        let draft = try await w.open("冲突排队")
        draft.applyExternalBatchReplacement("待解决")
        let barrier = w.files.suspendCoordination()
        let copy = try await barrier.start { await draft.saveCopyOfCurrentText(into: self.copies) }
        draft.hasExternalConflict = true
        var resolved = false
        let resolution = Task {
            await draft.resolveConflictInQueue {
                resolved = true
                draft.hasExternalConflict = false
            }
        }
        for _ in 0..<20 { await Task.yield() }
        let trailingSave = Task { await draft.flushSaveIfNeeded() }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(draft.isSaving, "冲突文稿排队等待时不应显示正在保存")
        barrier.release()
        _ = try await copy.value
        await resolution.value
        _ = await trailingSave.value
        XCTAssertTrue(resolved, "排在后面的保存不能中止冲突处理")
        XCTAssertFalse(draft.hasExternalConflict)

        // 干净文稿在慢检查期间被调用flushSaveIfNeeded，不应变成saving态。
        let clean = try await w.open("干净")
        w.files.deliveryDelays = [[]]
        w.files.writeExternally("原文\n", at: clean.fileURL)
        let readBarrier = w.files.suspendCoordination()
        let check = try await readBarrier.start { await clean.scheduleExternalModificationCheck().value }
        let cleanSave = Task { await clean.flushSaveIfNeeded() }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(clean.phase, .saved)
        XCTAssertFalse(clean.isSaving)
        XCTAssertFalse(clean.needsAttentionBeforeLeaving)
        readBarrier.release()
        _ = try await check.value
        let saved = await cleanSave.value
        XCTAssertTrue(saved)
    }

    /// P1-2：相邻合并的保存成功后，交接间隙的新输入、冲突或断开不能被过时的true掩盖。
    func testQueuedSaveBatchDoesNotReuseStaleSuccessAcrossNewEditsOrDetachment() async throws {
        let w = World()
        let draft = try await w.open("同批交接")
        draft.applyExternalBatchReplacement("第一版")
        let barrier = w.files.suspendCoordination()
        let copy = try await barrier.start { await draft.saveCopyOfCurrentText(into: self.copies) }
        let firstSave = Task { await draft.flushSaveIfNeeded() }
        let secondSave = Task { await draft.flushSaveIfNeeded() }
        for _ in 0..<30 { await Task.yield() }

        // 第一笔保存刚写完、还未轮到同批第二个等待者时，插入新输入。
        var injected = false
        w.files.changeObservers.append { [weak draft] url in
            guard let draft, !injected, url == draft.fileURL,
                  w.files.text(at: url) == "第一版\n" else { return }
            injected = true
            Task { @MainActor in
                draft.applyExternalBatchReplacement("间隙输入")
            }
        }
        barrier.release()
        _ = try await copy.value
        let r1 = await firstSave.value
        let r2 = await secondSave.value
        XCTAssertTrue(r1)
        XCTAssertTrue(r2)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "间隙输入\n")
        XCTAssertFalse(draft.hasUnsavedChanges)

        // 同批第一笔写完后、第二笔恢复前发生断开，第二笔必须返回false。
        let draft2 = try await w.open("同批断开")
        draft2.applyExternalBatchReplacement("先写")
        let barrier2 = w.files.suspendCoordination()
        let copy2 = try await barrier2.start { await draft2.saveCopyOfCurrentText(into: self.copies) }
        let s1 = Task { await draft2.flushSaveIfNeeded() }
        let s2 = Task { await draft2.flushSaveIfNeeded() }
        for _ in 0..<30 { await Task.yield() }
        var detached = false
        w.files.changeObservers.append { [weak draft2] url in
            guard let draft2, !detached, url == draft2.fileURL,
                  w.files.text(at: url) == "先写\n" else { return }
            detached = true
            Task { @MainActor in
                draft2.detach(.deletedRemotely)
            }
        }
        barrier2.release()
        _ = try await copy2.value
        _ = await s1.value
        let secondResult = await s2.value
        XCTAssertFalse(secondResult, "交接间隙已断开，同批后续保存不能返回过时的true")
    }

    /// P1-3：外部仅改CRLF或增删UTF-8 BOM判为unchanged后，基线指纹须同步，后续保存不能进假冲突。
    func testUnchangedCRLFOrBOMDoesNotCauseFalseConflictOnNextSave() async throws {
        let w = World()
        let draft = try await w.open("换行", text: "第一行\n")
        w.files.writeExternally("第一行\r\n", at: draft.fileURL)
        await draft.scheduleExternalModificationCheck().value
        XCTAssertFalse(draft.hasExternalConflict)
        draft.applyExternalBatchReplacement("第一行\n第二行")
        let saved = await draft.flushSaveIfNeeded()
        XCTAssertTrue(saved, "纯CRLF外部变化判为无变化后，后续保存应成功")
        XCTAssertFalse(draft.hasExternalConflict)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "第一行\n第二行\n")

        // 同时间戳且无通知的BOM变化：写入时发现指纹不同，复查判无变化后刷新指纹并完成保存。
        let bomDraft = try await w.open("炸弹", text: "正文\n")
        bomDraft.applyExternalBatchReplacement("改后")
        w.files.writeExternallyPreservingTimestamp("\u{FEFF}正文\n", at: bomDraft.fileURL)
        let savedAfterBOM = await bomDraft.flushSaveIfNeeded()
        XCTAssertTrue(savedAfterBOM, "同时间戳纯BOM变化不应导致假冲突")
        XCTAssertFalse(bomDraft.hasExternalConflict)
        XCTAssertEqual(w.files.text(at: bomDraft.fileURL), "改后\n")
    }

    /// P1-4：共享/拷贝目录时，等待期间已关闭的会话不误报无权限；正在收尾的已放弃子文稿须阻塞父目录。
    func testFlushSavesUnderPrefixHandlesClosedAndClosingBoundSessions() async throws {
        let w = World()
        let draft = try await w.open("目录/甲")
        draft.applyExternalBatchReplacement("改动")
        let barrier = w.files.suspendCoordination()
        let copy = try await barrier.start { await draft.saveCopyOfCurrentText(into: self.copies) }
        let share = Task { try await w.pool.flushSaves(under: "目录") }
        for _ in 0..<30 { await Task.yield() }
        XCTAssertTrue(w.pool.discardNow(id: draft.id, revision: draft.mutationRevision, text: draft.currentText) {})
        XCTAssertTrue(w.pool.isBusy("目录", includingAncestors: true), "子文稿尚在队列收尾时，父目录必须报告忙")

        // 父目录新的共享请求在旧文稿关完前必须被.busy挡下，不能跳过收尾中的UIDocument。
        do {
            try await w.pool.flushSaves(under: "目录")
            XCTFail("子文稿正在收尾，父目录共享应报忙")
        } catch let blocked as FileOperationBlocked {
            guard case .busy = blocked else { return XCTFail("应报.busy而非\(blocked)") }
        }

        barrier.release()
        _ = try await copy.value
        for _ in 0..<1000 where w.pool.session(id: draft.id) != nil { await Task.yield() }
        do {
            try await share.value
        } catch let blocked as FileOperationBlocked {
            guard case .busy = blocked else {
                return XCTFail("已放弃并关闭的文稿不应误报.unsaved：\(blocked)")
            }
        }
    }

    /// P2-1：排队等待中的保存被取消后，应立即退出队列并释放isSaving，不必等到前面慢操作结束。
    func testCancelledQueuedSaveReleasesSavingStateImmediately() async throws {
        let w = World()
        let draft = try await w.open("取消排队")
        draft.applyExternalBatchReplacement("待存")
        let barrier = w.files.suspendCoordination()
        let copy = try await barrier.start { await draft.saveCopyOfCurrentText(into: self.copies) }
        let queued = Task { await draft.flushSaveIfNeeded() }
        for _ in 0..<100 where !draft.isSaving { await Task.yield() }
        XCTAssertTrue(draft.isSaving)
        queued.cancel()
        for _ in 0..<200 where draft.isSaving { await Task.yield() }
        XCTAssertFalse(draft.isSaving, "取消后应立即释放保存中状态，不等前面慢另存完成")
        barrier.release()
        let saved = await queued.value
        XCTAssertFalse(saved)
        _ = try await copy.value
    }

    /// P2-2：系统关闭途中若有晚到输入导致closeOriginal返回false，应重开原件、补备份且不误报权限错。
    func testFailedCloseWithLateInputReopensOriginalWithoutSaveError() async throws {
        let w = World()
        let draft = try await w.open("关途输入")
        let doc = try XCTUnwrap(draft.backing as? MemoryDocument)
        doc.closeSucceeds = false
        doc.beforeClose = {
            draft.userEdited("关闭途中才到", synchronizeEditors: {})
        }
        let closed = await draft.closeDocument()
        XCTAssertFalse(closed)
        XCTAssertFalse(draft.isClosed)
        XCTAssertFalse(doc.isOriginalClosed, "系统文稿被关上后应重新打开")
        XCTAssertNil(draft.lastSaveError, "关闭途中的晚到输入不应误报磁盘权限或空间错")
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[draft.id]?.text, "关闭途中才到")
    }

    /// P2-3：同一编辑版本再次落盘成功（如冲突保留本机版本）也必须刷新backupOrigin的文件标识。
    func testSameRevisionSaveRefreshesBackupFileIdentity() async throws {
        let w = World()
        let draft = try await w.open("同版换号")
        var currentFileID = "id-1"
        draft.currentOrigin = {
            BackupOrigin(url: draft.fileURL, fileID: currentFileID, account: nil, generation: nil)
        }
        draft.backupOrigin = draft.currentOrigin?()
        draft.applyExternalBatchReplacement("已存版")
        let first = await draft.flushSaveIfNeeded()
        XCTAssertTrue(first)
        XCTAssertEqual(draft.backupOrigin?.fileID, "id-1")

        // 外部覆盖生成新fileID，用户未输入新字（mutationRevision不变），冲突中保留本机版本落盘。
        w.files.writeExternally("外部版", at: draft.fileURL)
        currentFileID = "id-2"
        draft.hasExternalConflict = true
        draft.noteKnownDiskModificationDate(w.files.modificationDate(at: draft.fileURL))
        let diskBytes = Data("外部版".utf8)
        await draft.resolveConflictInQueue {
            let saved = await draft.saveLocalConflictVersion(overwriting: SessionBackup.digest(diskBytes))
            XCTAssertEqual(saved, .saved)
        }
        XCTAssertEqual(draft.backupOrigin?.fileID, "id-2", "同版本再次写盘成功也须更新文件标识")
    }

    /// P2-7：同步核准放弃关闭的那一拍就应通知编辑器禁用编辑、收起键盘，不等排队收尾完成。
    @MainActor private final class TrackingSession: DocumentSessionCore {
        var editorUpdateCalls: [Bool] = []
        override func updateEditors(resignKeyboard: Bool) {
            editorUpdateCalls.append(resignKeyboard)
        }
    }

    func testFinishClosingDisablesEditorsImmediately() async throws {
        let w = World()
        let url = URL(fileURLWithPath: "/local/禁编.md")
        w.files.install("原文\n", at: url)
        let draft = TrackingSession(
            logicalPath: "禁编.md", document: MemoryDocument(fileURL: url, files: w.files),
            files: w.files, clock: w.files.clock
        )
        await draft.startOpening(snapshot: nil).value
        draft.applyExternalBatchReplacement("改动")
        let barrier = w.files.suspendCoordination()
        let saving = try await barrier.start { await draft.flushSaveIfNeeded() }
        draft.editorUpdateCalls = []
        let discard = Task { await draft.discardAndCloseDocument() }
        for _ in 0..<100 where !draft.isClosed { await Task.yield() }
        XCTAssertEqual(draft.editorUpdateCalls.last, true, "核准关闭的同一拍应通知编辑器禁编并收键盘")
        barrier.release()
        _ = try await saving.value
        await discard.value
    }

    /// P2-8：回前台常规巡检在修改时间未变时跳过协调读取，文件变化通知仍强制读取。
    func testRegularExternalCheckSkipsUnchangedTimestampWhileNotificationForcesRead() async throws {
        let w = World()
        let draft = try await w.open("巡检", text: "原文\n")
        w.files.holdCoordination()
        defer { w.files.releaseCoordination() }

        // 修改时间未变：常规巡检不进协调区
        let regular = Task { await draft.scheduleExternalModificationCheck().value }
        for _ in 0..<30 { await Task.yield() }
        XCTAssertEqual(w.files.heldCount, 0, "时间戳未变时常规巡检不应强制协调读取")
        if w.files.heldCount > 0 {
            w.files.releaseCoordination()
            await regular.value
            w.files.holdCoordination()
        } else {
            await regular.value
        }

        // 收到系统文件变化通知（即便同时间戳改写）：必须强制进协调区读盘
        w.files.writeExternallyPreservingTimestamp("同时间戳外改\n", at: draft.fileURL)
        draft.backing.onPresentedItemDidChange?()
        for _ in 0..<100 where w.files.heldCount == 0 { await Task.yield() }
        XCTAssertEqual(w.files.heldCount, 1, "文件变化通知必须强制协调读取")
        w.files.releaseCoordination()
        for _ in 0..<1000 where draft.currentText != "同时间戳外改\n" { await Task.yield() }
        XCTAssertEqual(draft.currentText, "同时间戳外改\n")
    }
}

@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    /// 一篇停在协调上时，全局巡检不等它：别的文稿照常重读，这一篇的检查只排一轮，排在保存之后再查。
    func testPoolCheckDoesNotWaitForDocumentStuckInCoordination() async throws {
        let w = World()
        let stuck = try await w.open("卡住")
        let other = try await w.open("别篇")
        stuck.applyExternalBatchReplacement("等协调")
        let barrier = w.files.suspendCoordination()
        let saving = try await barrier.start { await stuck.flushSaveIfNeeded() }
        w.files.writeExternally("别处改了", at: other.fileURL)

        let round = w.pool.checkExternalModifications()
        for _ in 0..<1000 where other.currentText != "别处改了" { await Task.yield() }
        XCTAssertEqual(other.currentText, "别处改了", "别的文稿不等卡住的那篇")
        XCTAssertTrue(stuck.isSaving)

        // 再巡检、再来文件通知，卡住的那篇仍只排着一轮检查，不在队列里越积越多。
        let again = w.pool.checkExternalModifications()
        let notified = stuck.scheduleExternalModificationCheck(force: true)
        XCTAssertEqual(stuck.scheduleExternalModificationCheck(), notified)
        for _ in 0..<200 { await Task.yield() }
        XCTAssertTrue(stuck.isSaving)

        barrier.release()
        let saved = try await saving.value
        XCTAssertTrue(saved)
        await round.value
        await again.value
        await notified.value
        XCTAssertFalse(stuck.hasExternalConflict)
        XCTAssertEqual(w.files.text(at: stuck.fileURL), "等协调\n")
        XCTAssertEqual(w.files.history(at: stuck.fileURL).filter {
            if case .session = $0 { return true }
            return false
        }.count, 1)
    }

    /// 外部只改换行符、正文判为没变时，备份里记的原件指纹也跟上磁盘：重启恢复接着编辑，不误进冲突。
    func testUnchangedCRLFRefreshesBackupFingerprintForRestart() async throws {
        let w = World()
        let draft = try await w.open("换行备份", text: "第一行\n")
        draft.applyExternalBatchReplacement("第一行\n本机输入")
        draft.backUpNow()
        await w.backups.drain()
        let before = try XCTUnwrap(w.disk.drafts[draft.id])
        w.files.writeExternally("第一行\r\n", at: draft.fileURL)
        await draft.scheduleExternalModificationCheck().value
        XCTAssertFalse(draft.hasExternalConflict)
        await w.backups.drain()
        let after = try XCTUnwrap(w.disk.drafts[draft.id])
        let disk = Data("第一行\r\n".utf8)
        XCTAssertEqual(before.recovery(fingerprint: SessionBackup.digest(disk)), .conflict, "旧指纹在重启时会误判")
        XCTAssertEqual(after.fingerprint, SessionBackup.digest(disk))
        XCTAssertEqual(after.recovery(fingerprint: SessionBackup.digest(disk)), .resume)
        XCTAssertEqual(after.text, "第一行\n本机输入")
    }

    // MARK: - 停在协调上的读盘

    /// 发起读盘的任务取消了，照样读完，读到的照样用上：没读完不当成读不出，外面的更改不会漏掉。
    func testCancellingTheCallerDoesNotLoseTheRead() async throws {
        let w = World()
        let doc = try await w.open("外层取消")
        w.files.holdCoordination()
        w.files.install("外面改的\n", at: doc.fileURL)
        let check = doc.scheduleExternalModificationCheck(force: true)
        for _ in 0..<50 where w.files.heldCount == 0 { await Task.yield() }
        check.cancel()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(w.files.heldCount, 1)
        w.files.releaseCoordination()
        await check.value
        XCTAssertEqual(doc.currentText, "外面改的\n")
        XCTAssertFalse(doc.hasExternalConflict)
    }

    /// 巡检停在协调上，这时冻结了、断开了、放弃了、要关掉：那次读盘当场不要了，后面的不用等它。
    func testStuckReadIsAbandonedWhenNobodyNeedsIt() async throws {
        for how in ["冻结", "断开", "放弃", "关闭"] {
            let w = World()
            let doc = try await w.open(how)
            if how != "关闭" { doc.applyExternalBatchReplacement("没存的字") }
            w.files.holdCoordination()
            let first = doc.scheduleExternalModificationCheck(force: true)
            for _ in 0..<50 where w.files.heldCount == 0 { await Task.yield() }
            XCTAssertEqual(w.files.heldCount, 1, how)
            // 后面又排了一次
            let second = doc.scheduleExternalModificationCheck(force: true)
            XCTAssertNotEqual(first, second, how)
            var isClosed = false
            switch how {
            case "冻结": doc.freeze(generation: 1)
            case "断开": doc.detach(.deletedRemotely)
            case "放弃": Task { await doc.discardAndCloseDocument(); isClosed = true }
            default: Task { isClosed = await doc.closeDocument() }
            }
            let closes = ["放弃", "关闭"].contains(how)
            for _ in 0..<300 where w.files.heldCount > 0 || closes && !isClosed { await Task.yield() }
            XCTAssertEqual(w.files.heldCount, 0, "\(how)：还有读盘停着")
            XCTAssertEqual(isClosed, closes, how)
            if !closes {
                // 横幅上的「另存副本」马上轮到，只等它自己写
                let copy = Task { await doc.saveCopyOfCurrentText(into: URL(fileURLWithPath: "/副本")) }
                for _ in 0..<300 where w.files.heldCount == 0 { await Task.yield() }
                XCTAssertEqual(w.files.heldCount, 1, how)
                w.files.releaseCoordination()
                let name = await copy.value
                XCTAssertNotNil(name, how)
                XCTAssertEqual(doc.currentText, "没存的字", how)
            }
            w.files.releaseCoordination()
            await first.value
            await second.value
        }
    }

    /// 关稿没关成，取消掉的巡检补上：外面的更改不漏掉，以后的巡检也照常。
    func testCheckIsMadeUpWhenClosingIsRefused() async throws {
        let w = World()
        let doc = try await w.open("补查")
        w.files.holdCoordination()
        doc.scheduleExternalModificationCheck(force: true)
        for _ in 0..<50 where w.files.heldCount == 0 { await Task.yield() }
        w.files.install("外面改的\n", at: doc.fileURL)
        // 发起关稿的那一方不关了
        let closing = Task { await doc.closeDocument() }
        closing.cancel()
        let closed = await closing.value
        XCTAssertFalse(closed)
        w.files.releaseCoordination()
        for _ in 0..<300 where doc.currentText != "外面改的\n" { await Task.yield() }
        XCTAssertEqual(doc.currentText, "外面改的\n")
        w.files.install("又改了\n", at: doc.fileURL)
        await doc.scheduleExternalModificationCheck().value
        XCTAssertEqual(doc.currentText, "又改了\n")
        let closedLater = await doc.closeDocument()
        XCTAssertTrue(closedLater)
    }

    /// 冲突处理在读盘时来了关稿：它的读盘不取消，照样处理完，再关。
    func testClosingDoesNotAbandonTheReadOfAConflictResolution() async throws {
        let w = World()
        let doc = try await w.open("处理冲突")
        doc.applyExternalBatchReplacement("我的")
        w.files.install("外面改的\n", at: doc.fileURL)
        await doc.scheduleExternalModificationCheck(force: true).value
        XCTAssertTrue(doc.hasExternalConflict)
        w.files.holdCoordination()
        var read: SessionFileContents?
        let resolving = Task { await doc.resolveConflictInQueue { read = await doc.coordinatedReadDataWithModDate() } }
        for _ in 0..<50 where w.files.heldCount == 0 { await Task.yield() }
        let closing = Task { await doc.closeDocument() }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(w.files.heldCount, 1)
        w.files.releaseCoordination()
        await resolving.value
        XCTAssertEqual(read?.data, Data("外面改的\n".utf8))
        let closed = await closing.value
        XCTAssertFalse(closed, "还有冲突")
    }
}
