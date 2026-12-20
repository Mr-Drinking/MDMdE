// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    func testFailedSaveKeepsBackup() async throws {
        for error in [MemoryFileSystem.Failure.noSpace, .permissionDenied, .interrupted] {
            let w = World()
            let draft = try await w.open("失败")
            draft.applyExternalBatchReplacement("只有编辑器里有")
            w.files.writeFailure = error
            do {
                try await w.pool.withClosedDocuments(at: [draft.logicalPath]) { XCTFail("没有存好就执行了文件操作") }
            } catch let blocked as FileOperationBlocked {
                XCTAssertEqual(blocked.blockedBy?.sessionID, draft.id)
            }
            await w.backups.drain()
            XCTAssertEqual(w.disk.drafts[draft.id]?.text, draft.currentText)
            XCTAssertTrue(w.pool.session(id: draft.id) === draft)
            XCTAssertFalse(draft.isClosed)
            XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
        }
    }

    func testCopyRequiresSameRevisionAndBytes() async throws {
        let w = World()
        let draft = try await w.open("另存")
        draft.applyExternalBatchReplacement("同样的字")
        let barrier = w.files.suspendCoordination()
        let copy = try await barrier.start { await draft.saveCopyOfCurrentText(into: self.copies) }
        draft.applyExternalBatchReplacement("改了")
        draft.applyExternalBatchReplacement("同样的字")
        draft.markDeletedRemotely()
        barrier.release()
        let name = try await copy.value
        XCTAssertNotNil(name)
        XCTAssertTrue(draft.hasUnkeptChanges, "输入后又撤回，副本仍是旧版本")
        await w.pool.closeUnusedSession(draft.id)
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        XCTAssertFalse(draft.isClosed)
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[draft.id]?.revision, draft.mutationRevision)
        let current = await draft.saveCopyOfCurrentText(into: copies)
        XCTAssertNotNil(current)
        XCTAssertFalse(draft.hasUnkeptChanges)
        await w.pool.closeUnusedSession(draft.id)
        XCTAssertNil(w.pool.session(id: draft.id))
        await w.backups.drain()
        XCTAssertNil(w.disk.drafts[draft.id])
    }

    func testRemedyRequiresActualCopyOfThisSession() async throws {
        let w = World()
        let draft = try await w.open("原稿")
        let other = try await w.open("别篇")
        draft.applyExternalBatchReplacement("不能替我放弃")
        draft.markDeletedRemotely()
        let retry = await w.pool.settleRemedy(
            draft, revision: draft.mutationRevision, reason: .deletedRemotely, keepCopy: true,
            stillRequested: { true }, saveCopy: { await other.saveCopyOfCurrentText(into: self.copies) != nil },
            referencedOutside: { false }, willDiscard: { XCTFail("回调成功不能代替本篇的另存凭据") }
        )
        XCTAssertFalse(retry)
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        XCTAssertFalse(draft.isClosed)
    }

    func testPruningKeepsDirtySession() async throws {
        let w = World()
        let draft = try await w.open("不能因清缓存就写入")
        draft.applyExternalBatchReplacement("还没到自动保存时间")
        await w.pool.closeUnusedSession(draft.id)
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
        XCTAssertFalse(draft.isClosed)
        let saved = await draft.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        await w.pool.closeUnusedSession(draft.id)
        XCTAssertNil(w.pool.session(id: draft.id))
        XCTAssertEqual(w.files.text(at: draft.fileURL), "还没到自动保存时间\n")
    }

    func testPendingRecoverySurvivesPruning() async throws {
        let w = World()
        let url = URL(fileURLWithPath: "/local/恢复.md")
        let draft = SessionBackup(
            id: UUID(), revision: 4, text: "恢复的内容", logicalPath: "恢复.md",
            origin: BackupOrigin(url: url, fileID: url.path), fingerprint: SessionBackup.digest(Data()),
            legacyEncoding: nil, detached: true, tabIDs: []
        )
        let session = try XCTUnwrap(w.pool.restore(draft, at: nil) {
            DocumentSessionCore(id: draft.id, logicalPath: draft.logicalPath, document: MemoryDocument(fileURL: url, files: w.files),
                                files: w.files, clock: w.files.clock)
        })
        await w.pool.closeUnusedSession(draft.id)
        await session.waitForOpening()
        XCTAssertTrue(w.pool.session(id: draft.id) === session)
        XCTAssertEqual(session.currentText, draft.text)
        XCTAssertTrue(session.isDetached && session.hasUnkeptChanges)
    }

    func testLateEditDuringClose() async throws {
        let w = World()
        let draft = try await w.open("最后一字")
        let doc = try XCTUnwrap(draft.backing as? MemoryDocument)
        doc.beforeClose = { [weak draft] in draft?.userEdited("关闭途中才收到的输入") {} }
        do {
            try await w.pool.withClosedDocuments(at: [draft.logicalPath]) { XCTFail("有新输入不能继续文件操作") }
        } catch let blocked as FileOperationBlocked {
            XCTAssertEqual(blocked.blockedBy?.sessionID, draft.id)
        }
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        XCTAssertFalse(draft.isClosed)
        XCTAssertTrue(draft.hasUnkeptChanges)
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[draft.id]?.text, "关闭途中才收到的输入")
    }
}

@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    /// 两窗共享一稿。协调确实挂起后再插入输入、换号、注销、清缓存、过时的补救框、备份及存盘故障。
    /// 用各次输入的唯一正文在磁盘和副本中找证据，不能用会话自己的判定替它证明安全。
    func testRandomRetentionSequences() async throws {
        let seeds = SequenceRun.seeds("RETENTION")
        for seed in seeds {
            let trace = SequenceRun(seed: seed, verbose: seeds.lowerBound == seeds.upperBound)
            var rng = SeededGenerator(seed: seed)
            let w = World()
            let draft = try await w.open("两窗", cloud: true)
            var visible = [true, true]
            var latest = "初稿"
            draft.applyExternalBatchReplacement(latest)
            var discarded = false
            var prompt: (revision: Int, reason: UnsavedCloseReason)?
            let copying = Bool.random(using: &rng)
            trace.record(copying ? "挂起另存" : "挂起保存")
            w.files.holdCoordination()
            defer { w.files.releaseCoordination() }
            let pending = Task {
                if copying { return await draft.saveCopyOfCurrentText(into: self.copies) != nil }
                return await draft.flushSaveIfNeeded()
            }
            for _ in 0..<1000 where w.files.heldCount == 0 { await Task.yield() }
            guard w.files.heldCount == 1 else { return XCTFail(trace.failure("未等到协调挂起")) }

            func violation() -> String? {
                let kept = w.files.text(at: draft.fileURL) == latest + "\n"
                    || w.files.copies.contains { w.files.text(at: $0) == latest + "\n" }
                let live = w.pool.session(id: draft.id) === draft && !draft.isClosed
                if !live && !discarded && !kept { return "最新输入没有保存、另存或明确放弃就离池" }
                if live && draft.currentText != latest { return "活会话丢失输入" }
                return nil
            }

            for step in 0..<12 {
                let window = Int.random(in: 0...1, using: &rng)
                if step == 6 {
                    trace.record("恢复协调")
                    w.files.releaseCoordination()
                    _ = await pending.value
                    for action in w.files.clock.startedActions { await action.value }
                } else if !draft.isClosed {
                    switch Int.random(in: 0..<10, using: &rng) {
                    case 0, 1:
                        visible[window] = true
                        trace.record("窗口\(window)输入\(step)")
                        if !draft.isDetached && !draft.hasExternalConflict {
                            latest = "输入\(step)"
                            draft.applyExternalBatchReplacement(latest)
                        }
                    case 2:
                        trace.record("推进时钟")
                        await w.files.clock.advance(by: 1100, waiting: false)
                    case 3:
                        let faults: [MemoryFileSystem.Failure?] = [nil, .noSpace, .permissionDenied, .interrupted]
                        w.files.writeFailure = faults.randomElement(using: &rng)!
                        w.disk.failure = faults.randomElement(using: &rng)!
                        trace.record("故障 原件\(String(describing: w.files.writeFailure)) 备份\(String(describing: w.disk.failure))")
                    case 4 where !draft.isDetached:
                        trace.record("换号")
                        let rescue = w.pool.beginICloudAccountTransition(oldRoot: nil)
                        _ = await w.pool.closeAfterAccountChange(rescue)
                    case 5:
                        trace.record("断开")
                        draft.markDeletedRemotely()
                    case 6 where step > 6 && !visible[1 - window]:
                        trace.record("最后一窗明确放弃")
                        discarded = true
                        await w.pool.discardAndRemove(id: draft.id, revision: draft.mutationRevision)
                    case 8:
                        trace.record("清缓存，仍显示\(visible)")
                        w.pool.pruneUnused(keeping: visible.contains(true) ? [draft.id] : [], activeWindowIDs: [])
                        for _ in 0..<20 { await Task.yield() }
                    case 9 where step > 6 && prompt != nil:
                        // 弹框以后可能又有输入。另存或放弃都只能按弹框时那一版核准。
                        let asked = prompt!
                        prompt = nil
                        let answer = Int.random(in: 0..<3, using: &rng)
                        let legit = answer != 0 && asked.revision == draft.mutationRevision
                        trace.record("窗口\(window)按第\(asked.revision)版\(["另存", "放弃", "关闭横幅"][answer])")
                        if answer == 2 {
                            // 横幅上的「关闭标签页」不经补救框，只带轻点时的版本。
                            if !visible[1 - window] {
                                await w.pool.discardAndRemove(id: draft.id, revision: asked.revision)
                            }
                        } else {
                            _ = await w.pool.settleRemedy(
                                draft, revision: asked.revision, reason: asked.reason, keepCopy: answer == 0,
                                stillRequested: { true },
                                saveCopy: { await draft.saveCopyOfCurrentText(into: self.copies) != nil },
                                referencedOutside: { visible[1 - window] }, willDiscard: {}
                            )
                        }
                        if legit && draft.isClosed { discarded = true }
                    case 9:
                        trace.record("窗口\(window)弹出第\(draft.mutationRevision)版补救框")
                        prompt = (draft.mutationRevision, draft.unsavedCloseReason)
                    default:
                        trace.record("注销窗口\(window)")
                        visible[window] = false
                        draft.backUpNow()
                        if !visible.contains(true) && (draft.isDetached || step > 6) {
                            await w.pool.closeUnusedSession(draft.id)
                        }
                    }
                }
                if let message = violation() { return XCTFail(trace.failure(message)) }
            }
            for action in w.files.clock.startedActions { await action.value }
            await w.backups.drain()
            if let message = violation() { return XCTFail(trace.failure(message)) }
        }
    }
}

@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    func testSessionStateTransitions() async throws {
        let w = World()
        let draft = try await w.open("转换")
        XCTAssertEqual(draft.phase, .saved)
        draft.applyExternalBatchReplacement("改动")
        XCTAssertEqual(draft.phase, .modified)
        let barrier = w.files.suspendCoordination()
        let saving = try await barrier.start { await draft.flushSaveIfNeeded() }
        XCTAssertEqual(draft.phase, .saving)
        w.files.writeFailure = .noSpace
        barrier.release()
        let result = try await saving.value
        XCTAssertFalse(result)
        XCTAssertEqual(draft.phase, .failed)
        w.files.writeFailure = nil
        let saved = await draft.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(draft.phase, .saved)
        draft.hasExternalConflict = true
        XCTAssertEqual(draft.phase, .conflict)
        XCTAssertTrue(draft.beginConflictResolution())
        XCTAssertFalse(draft.beginConflictResolution())
        draft.hasExternalConflict = false
        draft.endConflictResolution()
        XCTAssertEqual(draft.phase, .saved)
        draft.applyExternalBatchReplacement("最后一次")
        let hold = w.files.suspendCoordination()
        let task = try await hold.start { await draft.flushSaveIfNeeded() }
        draft.detach(.iCloudUnavailable)
        hold.release()
        _ = try await task.value
        draft.hasExternalConflict = true
        draft.markDeletedRemotely()
        draft.backing.onDidSaveToDisk?()
        XCTAssertEqual(draft.phase, .detached)
        XCTAssertFalse(draft.hasExternalConflict)
        XCTAssertFalse(draft.beginConflictResolution())
        XCTAssertEqual(draft.detachment, .iCloudUnavailable)
        XCTAssertTrue(draft.hasUnkeptChanges)
        XCTAssertTrue(draft.backing.isWriteBlocked)
        await w.pool.discardAndRemove(id: draft.id, revision: draft.mutationRevision)
        XCTAssertEqual(draft.phase, .closed)
        XCTAssertNil(draft.retryOpening())
        draft.userEdited("不能复活") {}
        XCTAssertEqual(draft.currentText, "最后一次")
    }

    func testLoadingFailureCanOnlyRetryWhileConnected() async throws {
        let w = World()
        let url = URL(fileURLWithPath: "/local/重试.md")
        let draft = DocumentSessionCore(logicalPath: "重试.md", document: MemoryDocument(fileURL: url, files: w.files),
                                        files: w.files, clock: w.files.clock)
        XCTAssertEqual(draft.phase, .opening)
        await draft.startOpening(snapshot: nil).value
        XCTAssertEqual(draft.phase, .failed)
        w.files.install("读出来了", at: url)
        await draft.retryOpening()?.value
        XCTAssertEqual(draft.phase, .saved)
        XCTAssertNil(draft.loadError)
        draft.markDeletedRemotely()
        await draft.startOpening(snapshot: nil).value
        XCTAssertEqual(draft.phase, .detached)
        XCTAssertFalse(draft.canEdit)
    }
}

@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    func testNewerCopySurvivesOlderCompletion() async throws {
        let w = World()
        let draft = try await w.open("回调乱序")
        draft.applyExternalBatchReplacement("第一版")
        let barrier = w.files.suspendCoordination()
        let first = try await barrier.start { await draft.saveCopyOfCurrentText(into: self.copies) }
        draft.applyExternalBatchReplacement("第二版")
        draft.markDeletedRemotely()
        let other = URL(fileURLWithPath: "/other")
        let second = await draft.saveCopyOfCurrentText(into: other)
        XCTAssertNotNil(second)
        barrier.release()
        let old = try await first.value
        XCTAssertNotNil(old)
        XCTAssertEqual(w.files.copies.compactMap(w.files.text(at:)), ["第二版\n", "第一版\n"])
        XCTAssertFalse(draft.hasUnkeptChanges)
        await w.pool.closeUnusedSession(draft.id)
        XCTAssertNil(w.pool.session(id: draft.id))
    }

    @MainActor private final class LateEditor: DocumentSessionCore {
        var displayedText: String?
        override func editorText() -> String? { displayedText }
    }

    func testCopyCannotAuthorizeDifferentBytesBeforeEditNotification() async throws {
        let w = World()
        let url = URL(fileURLWithPath: "/local/晚到.md")
        w.files.install("原文", at: url)
        let draft = LateEditor(logicalPath: "晚到.md", document: MemoryDocument(fileURL: url, files: w.files),
                               files: w.files, clock: w.files.clock)
        _ = w.pool.obtain(path: draft.logicalPath, fileURL: url, reuse: { _ in }, create: { draft })
        await draft.waitForOpening()
        draft.applyExternalBatchReplacement("é")
        draft.markDeletedRemotely()
        let version = draft.mutationRevision
        let result = await w.pool.settleRemedy(
            draft, revision: version, reason: .deletedRemotely, keepCopy: true, stillRequested: { true },
            saveCopy: {
                let copied = await draft.saveCopyOfCurrentText(into: self.copies)
                draft.displayedText = "e\u{301}"
                return copied != nil
            }, referencedOutside: { false }, willDiscard: { XCTFail("编辑器已经有不同字节") }
        )
        XCTAssertFalse(result)
        XCTAssertEqual(draft.mutationRevision, version)
        XCTAssertTrue(draft.hasUnkeptChanges)
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        XCTAssertEqual(Array(draft.currentText.utf8), Array("e\u{301}".utf8))
    }

    func testStaleDiscardAndDuplicateIDKeepNewInput() async throws {
        let w = World()
        let draft = try await w.open("版本")
        draft.applyExternalBatchReplacement("第一版")
        let revision = draft.mutationRevision
        draft.applyExternalBatchReplacement("第二版")
        draft.markDeletedRemotely()
        await w.pool.discardAndRemove(id: draft.id, revision: revision)
        let replacement = w.pool.obtain(path: draft.logicalPath, fileURL: draft.fileURL, reuse: { _ in }) {
            DocumentSessionCore(id: draft.id, logicalPath: draft.logicalPath,
                                document: MemoryDocument(fileURL: draft.fileURL, files: w.files), files: w.files)
        }
        XCTAssertNil(replacement)
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[draft.id]?.text, "第二版")
        await w.pool.discardAndRemove(id: draft.id, revision: draft.mutationRevision)
        await w.backups.drain()
        XCTAssertNil(w.pool.session(id: draft.id))
        XCTAssertNil(w.disk.drafts[draft.id])
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
    }

    func testCacheLimitSkipsDirtyAndReborrowedSessions() async throws {
        let w = World()
        let dirty = try await w.open("未保存")
        dirty.applyExternalBatchReplacement("没到自动保存")
        let again = try await w.open("刚刚重开")
        let oldest = try await w.open("真正闲置")
        for index in 0..<6 { _ = try await w.open("缓存\(index)") }
        w.pool.pruneUnused(keeping: [], activeWindowIDs: [])
        let reused = w.pool.obtain(path: again.logicalPath, fileURL: again.fileURL, reuse: { _ in }) {
            XCTFail("应复用原会话")
            return again
        }
        XCTAssertTrue(reused === again)
        for _ in 0..<1000 where w.pool.session(id: oldest.id) != nil { await Task.yield() }
        XCTAssertNil(w.pool.session(id: oldest.id))
        XCTAssertTrue(w.pool.session(id: again.id) === again)
        XCTAssertTrue(w.pool.session(id: dirty.id) === dirty)
        XCTAssertFalse(again.isClosed || dirty.isClosed)
        XCTAssertEqual(w.files.text(at: dirty.fileURL), "原文\n")
    }

    func testReleaseRevisitsEditsToAlreadySavedDocument() async throws {
        let w = World()
        let a = try await w.open("A")
        let b = try await w.open("B")
        a.applyExternalBatchReplacement("旧输入")
        b.applyExternalBatchReplacement("后存的稿")
        let ids: Set<SessionID> = [a.id, b.id]
        w.files.changeObservers.append { [weak a, weak b] url in
            if url == b?.fileURL { a?.applyExternalBatchReplacement("后来输入") }
        }
        let first = w.pool.pendingRelease(ids, keeping: [])
        XCTAssertEqual(first.map(\.id), [a.id, b.id])
        let failure = await w.pool.flushBeforeRelease(first)
        XCTAssertNil(failure)
        XCTAssertTrue(w.pool.pendingRelease(ids, keeping: [a.id]).isEmpty)
        let last = w.pool.pendingRelease(ids, keeping: [])
        XCTAssertEqual(last.map(\.id), [a.id])
        let retry = await w.pool.flushBeforeRelease(last)
        XCTAssertNil(retry)
        XCTAssertTrue(w.pool.pendingRelease(ids, keeping: []).isEmpty)
        XCTAssertEqual(w.files.text(at: a.fileURL), "后来输入\n")
    }
}

@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    @MainActor private final class AttachingSession: DocumentSessionCore {
        override func waitForAttachments() async {
            userEdited("附件插入的链接") {}
        }
    }

    func testPruneDoesNotSaveLateEdit() async throws {
        let w = World()
        let url = URL(fileURLWithPath: "/local/附件.md")
        w.files.install("原件", at: url)
        let draft = AttachingSession(logicalPath: "附件.md", document: MemoryDocument(fileURL: url, files: w.files),
                                     files: w.files, clock: w.files.clock)
        _ = w.pool.obtain(path: draft.logicalPath, fileURL: url, reuse: { _ in }, create: { draft })
        await draft.waitForOpening()
        await w.pool.closeUnusedSession(draft.id)
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        XCTAssertEqual(w.files.text(at: url), "原件")
        XCTAssertTrue(draft.hasUnkeptChanges)
        await w.files.clock.advance(by: 1000)
        XCTAssertEqual(w.disk.drafts[draft.id]?.text, "附件插入的链接")
        await w.files.clock.advance(by: 1000)
        XCTAssertEqual(w.files.text(at: url), "附件插入的链接\n")
    }

    /// 断开稿、换号和文件操作都走不保存的自动关闭。等附件时插入的链接同样要拦下关闭。
    func testDetachedAutomaticCloseKeepsLinkInsertedWhileWaiting() async throws {
        let w = World()
        let url = URL(fileURLWithPath: "/local/断开附件.md")
        w.files.install("原件", at: url)
        let draft = AttachingSession(logicalPath: "断开附件.md", document: MemoryDocument(fileURL: url, files: w.files),
                                     files: w.files, clock: w.files.clock)
        _ = w.pool.obtain(path: draft.logicalPath, fileURL: url, reuse: { _ in }, create: { draft })
        await draft.waitForOpening()
        draft.markDeletedRemotely()
        XCTAssertFalse(draft.hasUnkeptChanges)
        await w.pool.closeUnusedSession(draft.id)
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        XCTAssertFalse(draft.isClosed)
        XCTAssertEqual(draft.currentText, "附件插入的链接")
        XCTAssertTrue(draft.hasUnkeptChanges)
        await w.files.clock.advance(by: 1000)
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[draft.id]?.text, "附件插入的链接")
        XCTAssertEqual(w.files.text(at: url), "原件")
    }

    @MainActor private final class GatedAttachments: DocumentSessionCore {
        var waiting: [CheckedContinuation<Void, Never>] = []
        var holds = true
        override func waitForAttachments() async {
            guard holds else { return }
            await withCheckedContinuation { waiting.append($0) }
        }
        func finishAttachments() {
            holds = false
            for waiter in waiting { waiter.resume() }
            waiting = []
        }
    }

    /// 修剪和文件操作同时关同一篇断开稿。先关掉的一方移除会话，另一方不能误报有未保存的更改。
    func testFileOperationProceedsWhenDetachedDraftClosedConcurrently() async throws {
        let w = World()
        let url = URL(fileURLWithPath: "/local/并发.md")
        w.files.install("原件", at: url)
        let draft = GatedAttachments(logicalPath: "并发.md", document: MemoryDocument(fileURL: url, files: w.files),
                                     files: w.files, clock: w.files.clock)
        _ = w.pool.obtain(path: draft.logicalPath, fileURL: url, reuse: { _ in }, create: { draft })
        await draft.waitForOpening()
        try w.files.deleteExternally(at: url)
        draft.markDeletedRemotely()
        XCTAssertFalse(draft.hasUnkeptChanges)
        let prune = Task { await w.pool.closeUnusedSession(draft.id) }
        for _ in 0..<100 where draft.waiting.isEmpty { await Task.yield() }
        let operation = Task { try await w.pool.withClosedDocuments(at: [draft.logicalPath]) { "已执行" } }
        for _ in 0..<100 where draft.waiting.count < 2 { await Task.yield() }
        XCTAssertEqual(draft.waiting.count, 2)
        draft.finishAttachments()
        await prune.value
        let result = try await operation.value
        XCTAssertEqual(result, "已执行")
        XCTAssertTrue(draft.isClosed)
        XCTAssertNil(w.pool.session(id: draft.id))
    }

    func testOnlyAllowedConnectionTransitionsAreAccepted() {
        typealias State = DocumentSessionCore.State
        let states: [State.Connection] = [.attached, .conflict, .detached(.deletedRemotely), .detached(.iCloudUnavailable)]
        for source in states {
            for target in states {
                var value = State()
                _ = value.changeConnection(to: source)
                let allowed: Bool
                switch (source, target) {
                case (.attached, .conflict), (.conflict, .attached), (.attached, .detached), (.conflict, .detached):
                    allowed = true
                default:
                    allowed = false
                }
                XCTAssertEqual(value.changeConnection(to: target), allowed, "\(source) → \(target)")
                XCTAssertEqual(value.connection, allowed ? target : source)
                value.finish(.discarded)
                XCTAssertFalse(value.changeConnection(to: target))
                XCTAssertEqual(value.phase(dirty: true), .closed)
            }
        }
    }
}

@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    func testBlockedSaveKeepsBackup() async throws {
        let w = World()
        let draft = try await w.open("写入前受阻")
        draft.applyExternalBatchReplacement("不能等下一次定时器")
        draft.backing.isWriteBlocked = true
        let saved = await draft.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[draft.id]?.text, draft.currentText)
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
    }
}
