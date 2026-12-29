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
        draft.detach(.deletedRemotely)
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
        draft.detach(.deletedRemotely)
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
        // 系统文稿已经关上：重新打开原件，之后照常保存，不卡在关闭的文稿上。
        XCTAssertFalse(doc.isOriginalClosed)
        doc.beforeClose = nil
        let saved = await draft.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "关闭途中才收到的输入\n")
        await w.backups.drain()
        XCTAssertNil(w.disk.drafts[draft.id])
    }

    /// 关闭途中原件在别处被改过：重开时进冲突，不拿本机的字盖掉。
    func testLateEditDuringCloseWithOutsideChangeBecomesConflict() async throws {
        let w = World()
        let draft = try await w.open("关闭时别处也改了")
        let doc = try XCTUnwrap(draft.backing as? MemoryDocument)
        doc.beforeClose = { [weak draft, weak w] in
            guard let draft, let w else { return }
            draft.userEdited("本机晚到的字") {}
            w.files.writeExternally("别处改的\n", at: draft.fileURL)
        }
        _ = await draft.closeDocument()
        doc.beforeClose = nil
        XCTAssertFalse(draft.isClosed)
        XCTAssertFalse(doc.isOriginalClosed)
        XCTAssertTrue(draft.hasExternalConflict)
        XCTAssertEqual(draft.currentText, "本机晚到的字")
        let saved = await draft.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "别处改的\n")
    }

    /// 修剪关到一半时又被借出（按路径打开），或者窗口不经借出直接显示它：关闭作废，原件重新打开，照常编辑保存。
    func testPruneAbortsWhenSessionIsUsedAgainWhileClosing() async throws {
        for viaWindow in [false, true] {
            let w = World()
            let draft = try await w.open(viaWindow ? "窗口又显示" : "又被借走")
            let doc = try XCTUnwrap(draft.backing as? MemoryDocument)
            var shown = false
            doc.beforeClose = { [weak draft, weak w] in
                guard let draft, let w else { return }
                if viaWindow {
                    shown = true
                } else {
                    _ = w.pool.obtain(path: draft.logicalPath, fileURL: draft.fileURL, reuse: { _ in }) {
                        XCTFail("应复用原会话")
                        return draft
                    }
                }
            }
            await w.pool.closeUnusedSession(draft.id) { _ in !shown }
            doc.beforeClose = nil
            XCTAssertTrue(w.pool.session(id: draft.id) === draft)
            XCTAssertFalse(draft.isClosed)
            XCTAssertFalse(doc.isOriginalClosed)
            XCTAssertTrue(draft.canEdit)
            draft.applyExternalBatchReplacement("借走以后照常编辑")
            let saved = await draft.flushSaveIfNeeded()
            XCTAssertTrue(saved)
            XCTAssertEqual(w.files.text(at: draft.fileURL), "借走以后照常编辑\n")
        }
    }

    @MainActor private final class SlowDownload: DocumentSessionCore {
        var downloads = 0
        var onWaitingForAttachments: () -> Void = {}
        override func downloadBeforeOpening() -> Task<URL, Error>? {
            downloads += 1
            guard downloads == 1 else { return nil }
            let url = fileURL
            return Task {
                try await Task.sleep(for: .seconds(60))
                return url
            }
        }
        override func waitForAttachments() async { onWaitingForAttachments() }
    }

    /// 修剪取消了下载，会话却又被借走：重新发起打开，不停在载入中。
    func testPruneThatCancelledDownloadReopensWhenUsedAgain() async throws {
        let w = World()
        let url = URL(fileURLWithPath: "/cloud/下载中.md")
        w.files.install("云端原文", at: url)
        let draft = SlowDownload(logicalPath: "iCloud://下载中.md", document: MemoryDocument(fileURL: url, files: w.files),
                                 files: w.files, clock: w.files.clock)
        _ = w.pool.obtain(path: draft.logicalPath, fileURL: url, reuse: { _ in }, create: { draft })
        for _ in 0..<100 where !draft.isDownloadingFromICloud { await Task.yield() }
        XCTAssertTrue(draft.isDownloadingFromICloud)
        var shown = false
        draft.onWaitingForAttachments = { shown = true }
        await w.pool.closeUnusedSession(draft.id) { _ in !shown }
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        await draft.waitForOpening()
        XCTAssertTrue(draft.isLoaded)
        XCTAssertNil(draft.loadError)
        XCTAssertEqual(draft.currentText, "云端原文")
    }

    @MainActor private final class FailingDownload: DocumentSessionCore {
        override func downloadBeforeOpening() -> Task<URL, Error>? {
            Task {
                try? await Task.sleep(for: .seconds(60))
                throw URLError(.timedOut)
            }
        }
    }

    /// 放弃以后下载才报错（不是取消）：已关闭的会话不再记成打开失败。
    func testDownloadErrorAfterDiscardLeavesClosedSessionAlone() async throws {
        let w = World()
        let url = URL(fileURLWithPath: "/cloud/放弃时还在下载.md")
        w.files.install("云端原文", at: url)
        let draft = FailingDownload(logicalPath: "iCloud://放弃时还在下载.md", document: MemoryDocument(fileURL: url, files: w.files),
                                    files: w.files, clock: w.files.clock)
        _ = w.pool.obtain(path: draft.logicalPath, fileURL: url, reuse: { _ in }, create: { draft })
        for _ in 0..<100 where !draft.isDownloadingFromICloud { await Task.yield() }
        XCTAssertTrue(draft.isDownloadingFromICloud)
        await w.pool.discardAndWait(id: draft.id, revision: draft.mutationRevision)
        XCTAssertTrue(draft.isClosed)
        XCTAssertNil(w.pool.session(id: draft.id))
        XCTAssertNil(draft.loadError)
        XCTAssertFalse(draft.failedDueToICloudDownload)
        XCTAssertEqual(draft.phase, .closed)
    }

    /// 保存失败以后采用磁盘版本，正文已和原件一致：之前的失败不再算数，状态回到已保存。
    func testAdoptingDiskVersionClearsEarlierSaveFailure() async throws {
        let w = World()
        let draft = try await w.open("先失败后采用磁盘")
        draft.applyExternalBatchReplacement("存不进去")
        w.files.writeFailure = .noSpace
        let saved = await draft.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertEqual(draft.phase, .failed)
        w.files.writeFailure = nil
        draft.hasExternalConflict = true
        XCTAssertTrue(draft.beginConflictResolution())
        await draft.finishConflictResolutionAdoptingDisk(fallback: DecodedDocumentText(decoding: Data("原文\n".utf8)), modDate: nil)
        draft.endConflictResolution()
        XCTAssertEqual(draft.currentText, "原文\n")
        XCTAssertNil(draft.lastSaveError)
        XCTAssertEqual(draft.phase, .saved)
    }

    /// 连着原件时另存过同一版，之后断开、自动关掉：备份一并清理，下次启动不再弹恢复页。
    func testCopyBeforeDetachRetiresBackupWhenClosed() async throws {
        let w = World()
        let draft = try await w.open("先另存后断开")
        draft.applyExternalBatchReplacement("另存过的字")
        draft.backUpNow()
        await w.backups.drain()
        XCTAssertNotNil(w.disk.drafts[draft.id])
        let copied = await draft.saveCopyOfCurrentText(into: copies)
        XCTAssertNotNil(copied)
        await w.backups.drain()
        XCTAssertNotNil(w.disk.drafts[draft.id], "连着原件时副本不代替备份")
        draft.detach(.deletedRemotely)
        XCTAssertFalse(draft.hasUnkeptChanges)
        await w.pool.closeUnusedSession(draft.id)
        XCTAssertNil(w.pool.session(id: draft.id))
        await w.backups.drain()
        XCTAssertNil(w.disk.drafts[draft.id])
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
                        if !draft.isDetached && !draft.isFrozen && !draft.hasExternalConflict {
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
                    case 4 where !draft.isDetached && !draft.isFrozen:
                        trace.record("冻结")
                        w.pool.freezeICloudSessions(
                            generation: w.files.iCloudFreeze.apply(.unavailable(.notSignedIn)).generation,
                            oldRoot: nil,
                            activeTabSessionIDs: visible.contains(true) ? [draft.id] : []
                        )
                    case 5:
                        trace.record("断开")
                        draft.detach(.deletedRemotely)
                    case 6 where step > 6 && !visible[1 - window]:
                        trace.record("最后一窗明确放弃")
                        discarded = true
                        await w.pool.discardAndWait(id: draft.id, revision: draft.mutationRevision)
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
                                await w.pool.discardAndWait(id: draft.id, revision: asked.revision)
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
        XCTAssertTrue(draft.freeze(generation: 1))
        hold.release()
        _ = try await task.value
        XCTAssertEqual(draft.phase, .frozen)
        XCTAssertTrue(draft.isFrozen)
        XCTAssertFalse(draft.isDetached)
        XCTAssertTrue(draft.hasUnkeptChanges)
        XCTAssertTrue(draft.backing.isWriteBlocked)
        // 冻结后可转为永久断开（如重载核对失败或外部移走），断开后不可再恢复
        draft.detach(.deletedRemotely)
        draft.hasExternalConflict = true
        draft.backing.onDidSaveToDisk?()
        XCTAssertEqual(draft.phase, .detached)
        XCTAssertFalse(draft.hasExternalConflict)
        XCTAssertFalse(draft.beginConflictResolution())
        XCTAssertEqual(draft.detachment, .deletedRemotely)
        XCTAssertTrue(draft.hasUnkeptChanges)
        XCTAssertTrue(draft.backing.isWriteBlocked)
        await w.pool.discardAndWait(id: draft.id, revision: draft.mutationRevision)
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
        draft.detach(.deletedRemotely)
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
        draft.detach(.deletedRemotely)
        let other = URL(fileURLWithPath: "/other")
        let next = Task { await draft.saveCopyOfCurrentText(into: other) }
        for _ in 0..<30 { await Task.yield() }
        XCTAssertTrue(w.files.copies.isEmpty)
        barrier.release()
        let old = try await first.value
        let second = await next.value
        XCTAssertNotNil(second)
        XCTAssertNotNil(old)
        XCTAssertEqual(w.files.copies.compactMap(w.files.text(at:)), ["第一版\n", "第二版\n"])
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
        draft.detach(.deletedRemotely)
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

    /// 放弃只认提问时用户看到的正文。编辑器里另有还没通知会话的字（听写、输入法）时，补救框和横幅都不放弃。
    func testDiscardRefusesTextTheUserHasNotSeen() async throws {
        let w = World()
        let url = URL(fileURLWithPath: "/local/没看到.md")
        w.files.install("原文", at: url)
        let draft = LateEditor(logicalPath: "没看到.md", document: MemoryDocument(fileURL: url, files: w.files),
                               files: w.files, clock: w.files.clock)
        _ = w.pool.obtain(path: draft.logicalPath, fileURL: url, reuse: { _ in }, create: { draft })
        await draft.waitForOpening()
        draft.applyExternalBatchReplacement("提问时的字")
        draft.detach(.deletedRemotely)
        let revision = draft.mutationRevision
        let asked = draft.currentText
        draft.displayedText = "提问时的字，又听写进来一句"
        let result = await w.pool.settleRemedy(
            draft, revision: revision, text: asked, reason: .deletedRemotely, keepCopy: false,
            stillRequested: { true }, saveCopy: { false }, referencedOutside: { false },
            willDiscard: { XCTFail("用户没看到的字不能一起放弃") }
        )
        XCTAssertFalse(result)
        XCTAssertFalse(w.pool.discardNow(id: draft.id, revision: revision, text: asked) { XCTFail("横幅同样不能放弃") })
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        XCTAssertFalse(draft.isClosed)
        XCTAssertEqual(draft.currentText, "提问时的字，又听写进来一句")
    }

    /// 横幅上的放弃要当场核准：还在恢复、别处正在关它时交回false，什么都不动（App改走关页流程等完再问）。
    func testDiscardNowWaitsForRecoveryAndOtherClosers() async throws {
        let w = World()
        let url = URL(fileURLWithPath: "/local/恢复中.md")
        let backup = SessionBackup(
            id: UUID(), revision: 3, text: "恢复出来的字", logicalPath: "恢复中.md",
            origin: BackupOrigin(url: url, fileID: url.path), fingerprint: SessionBackup.digest(Data()),
            legacyEncoding: nil, detached: true, tabIDs: []
        )
        let restored = try XCTUnwrap(w.pool.restore(backup, at: nil) {
            DocumentSessionCore(id: backup.id, logicalPath: backup.logicalPath, document: MemoryDocument(fileURL: url, files: w.files),
                                files: w.files, clock: w.files.clock)
        })
        XCTAssertTrue(restored.isDetached)
        XCTAssertFalse(w.pool.discardNow(id: restored.id, revision: restored.mutationRevision, text: restored.currentText) {
            XCTFail("恢复完之前不能放弃")
        })
        await restored.waitForOpening()
        XCTAssertTrue(w.pool.session(id: restored.id) === restored)
        XCTAssertEqual(restored.currentText, "恢复出来的字")
        var tabClosed = false
        XCTAssertTrue(w.pool.discardNow(id: restored.id, revision: restored.mutationRevision, text: restored.currentText) {
            tabClosed = true
        })
        XCTAssertTrue(tabClosed)
        for _ in 0..<100 where w.pool.session(id: restored.id) != nil { await Task.yield() }
        XCTAssertNil(w.pool.session(id: restored.id))
        await w.backups.drain()
        XCTAssertNil(w.disk.drafts[restored.id])

        let other = World()
        let closing = try await other.open("正在关")
        closing.applyExternalBatchReplacement("文件操作关它时断开")
        let barrier = other.files.suspendCoordination()
        let operation = try await barrier.start {
            await Task { try await other.pool.withClosedDocuments(at: [closing.logicalPath]) {} }.result
        }
        XCTAssertFalse(closing.canEdit, "正在关")
        closing.detach(.deletedRemotely)
        XCTAssertFalse(other.pool.discardNow(id: closing.id, revision: closing.mutationRevision, text: closing.currentText) {
            XCTFail("别处正在关时不能当场放弃")
        })
        barrier.release()
        switch try await operation.value {
        case .success: XCTFail("断开稿还有未保存的更改")
        case .failure(let error): XCTAssertEqual((error as? FileOperationBlocked)?.blockedBy?.sessionID, closing.id, "\(error)")
        }
        XCTAssertTrue(other.pool.session(id: closing.id) === closing)
        XCTAssertTrue(closing.hasUnkeptChanges)
    }

    func testStaleDiscardAndDuplicateIDKeepNewInput() async throws {
        let w = World()
        let draft = try await w.open("版本")
        draft.applyExternalBatchReplacement("第一版")
        let revision = draft.mutationRevision
        draft.applyExternalBatchReplacement("第二版")
        draft.detach(.deletedRemotely)
        await w.pool.discardAndWait(id: draft.id, revision: revision)
        let replacement = w.pool.obtain(path: draft.logicalPath, fileURL: draft.fileURL, reuse: { _ in }) {
            DocumentSessionCore(id: draft.id, logicalPath: draft.logicalPath,
                                document: MemoryDocument(fileURL: draft.fileURL, files: w.files), files: w.files)
        }
        XCTAssertNil(replacement)
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[draft.id]?.text, "第二版")
        await w.pool.discardAndWait(id: draft.id, revision: draft.mutationRevision)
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

    @MainActor private final class PastingSession: DocumentSessionCore {
        var isPasting = true
        private var waiters: [CheckedContinuation<Void, Never>] = []
        override var hasPendingAttachments: Bool { isPasting }
        override func waitForAttachments() async {
            while isPasting { await withCheckedContinuation { waiters.append($0) } }
        }
        func finishPasting() {
            isPasting = false
            userEdited(currentText + "![](assets/图.png)") {}
            for waiter in waiters { waiter.resume() }
            waiters = []
        }
        var isWaitedFor: Bool { !waiters.isEmpty }
    }

    private func openPasting(_ w: World) async -> PastingSession {
        let url = URL(fileURLWithPath: "/local/粘贴.md")
        w.files.install("原件", at: url)
        let draft = PastingSession(logicalPath: "粘贴.md", document: MemoryDocument(fileURL: url, files: w.files),
                                   files: w.files, clock: w.files.clock)
        _ = w.pool.obtain(path: draft.logicalPath, fileURL: url, reuse: { _ in }, create: { draft })
        await draft.waitForOpening()
        return draft
    }

    /// 没有标签页用它了，附件却还在存：修剪放过它，不占着它的队列干等，等的时候照常保存。插好、存好以后再关。
    func testPruneLeavesADocumentWithAPasteInFlight() async throws {
        let w = World()
        let draft = await openPasting(w)
        let pruning = Task { await w.pool.closeUnusedSession(draft.id) }
        for _ in 0..<100 { await Task.yield() }
        XCTAssertFalse(draft.isClosed)
        guard !draft.isWaitedFor else {
            draft.finishPasting()
            return XCTFail("修剪占着队列等附件")
        }
        await pruning.value
        draft.applyExternalBatchReplacement("等的时候写的")
        let saved = await draft.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        draft.finishPasting()
        await w.pool.closeUnusedSession(draft.id)
        XCTAssertFalse(draft.isClosed, "链接还没存进原件")
        let savedLink = await draft.flushSaveIfNeeded()
        XCTAssertTrue(savedLink)
        await w.pool.closeUnusedSession(draft.id)
        XCTAssertTrue(draft.isClosed)
        XCTAssertEqual(w.files.text(at: URL(fileURLWithPath: "/local/粘贴.md")), "等的时候写的![](assets/图.png)\n")
    }

    /// 文件操作要关稿：等链接进了正文再锁编辑器，等的时候照常能写，最后一起存进原件。
    func testFileOperationWaitsForThePasteBeforeLockingTheEditor() async throws {
        let w = World()
        let draft = await openPasting(w)
        let url = draft.fileURL
        let operation = Task { try await w.pool.withClosedDocuments(at: [draft.logicalPath]) { w.files.text(at: url) } }
        for _ in 0..<1000 where !draft.isWaitedFor { await Task.yield() }
        XCTAssertTrue(draft.isWaitedFor)
        XCTAssertTrue(draft.canEdit)
        draft.applyExternalBatchReplacement("等的时候写的")
        draft.finishPasting()
        let text = try await operation.value
        XCTAssertEqual(text, "等的时候写的![](assets/图.png)\n")
        XCTAssertTrue(draft.isClosed)
    }

    /// 文件操作等着附件、还没开始关的时候，用户在横幅上关掉这一页：当场放弃，操作接着做，不报有未保存的更改。
    func testDiscardingWhileAFileOperationWaitsForThePaste() async throws {
        let w = World()
        let draft = await openPasting(w)
        let url = draft.fileURL
        draft.applyExternalBatchReplacement("不要了")
        let operation = Task { try await w.pool.withClosedDocuments(at: [draft.logicalPath]) { w.files.text(at: url) } }
        for _ in 0..<1000 where !draft.isWaitedFor { await Task.yield() }
        XCTAssertTrue(w.pool.discardNow(id: draft.id, revision: draft.mutationRevision, text: draft.currentText) {})
        draft.finishPasting()
        let text = try await operation.value
        XCTAssertEqual(text, "原件")
        XCTAssertNil(w.pool.session(id: draft.id))
    }

    /// 等附件的时候用户明确放弃了：关稿照常收尾，不把放弃掉的字存回去。
    func testDiscardingWhileClosingWaitsForThePaste() async throws {
        let w = World()
        let draft = await openPasting(w)
        let url = draft.fileURL
        let closing = Task { await draft.closeDocument() }
        for _ in 0..<1000 where !draft.isWaitedFor { await Task.yield() }
        draft.applyExternalBatchReplacement("不要了")
        let discarding = Task { await draft.discardAndCloseDocument() }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertTrue(draft.isClosed)
        draft.finishPasting()
        let closed = await closing.value
        await discarding.value
        XCTAssertTrue(closed)
        XCTAssertEqual(w.files.text(at: url), "原件")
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
        draft.detach(.deletedRemotely)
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
        draft.detach(.deletedRemotely)
        XCTAssertFalse(draft.hasUnkeptChanges)
        let prune = Task { await w.pool.closeUnusedSession(draft.id) }
        for _ in 0..<100 where draft.waiting.isEmpty { await Task.yield() }
        let operation = Task { try await w.pool.withClosedDocuments(at: [draft.logicalPath]) { "已执行" } }
        for _ in 0..<100 where !w.pool.isBusy(draft.logicalPath) { await Task.yield() }
        XCTAssertTrue(w.pool.isBusy(draft.logicalPath))
        XCTAssertEqual(draft.waiting.count, 1, "关稿排队，后到的不能再进附件等待")
        draft.finishAttachments()
        await prune.value
        let result = try await operation.value
        XCTAssertEqual(result, "已执行")
        XCTAssertTrue(draft.isClosed)
        XCTAssertNil(w.pool.session(id: draft.id))
    }

    func testOnlyAllowedConnectionTransitionsAreAccepted() {
        typealias State = DocumentSessionCore.State
        let states: [State.Connection] = [.attached, .conflict, .frozen(generation: 1), .detached(.deletedRemotely)]
        for source in states {
            for target in states {
                var value = State()
                _ = value.changeConnection(to: source)
                let allowedDefault: Bool
                switch (source, target) {
                case (.attached, .conflict), (.conflict, .attached),
                     (.attached, .frozen), (.conflict, .frozen),
                     (.attached, .detached), (.conflict, .detached), (.frozen, .detached):
                    allowedDefault = true
                default:
                    allowedDefault = false
                }
                XCTAssertEqual(value.changeConnection(to: target), allowedDefault, "\(source) → \(target) (default)")
                XCTAssertEqual(value.connection, allowedDefault ? target : source)

                // 仅显式允许解除冻结的解冻提交通道才允许从 .frozen 切回 .attached / .conflict（防止冲突失败或晚到回调抹掉冻结态）
                if case .frozen = source, target == .attached || target == .conflict {
                    var unfreezing = State()
                    _ = unfreezing.changeConnection(to: source)
                    XCTAssertTrue(unfreezing.changeConnection(to: target, allowingExitFromFrozen: true), "\(source) → \(target) (unfreeze)")
                    XCTAssertEqual(unfreezing.connection, target)
                }

                value.finish(.discarded)
                XCTAssertFalse(value.changeConnection(to: target))
                XCTAssertFalse(value.changeConnection(to: target, allowingExitFromFrozen: true))
                XCTAssertEqual(value.phase(dirty: true), .closed)
            }
        }
        // 冻结态允许推进到更新的冻结代次，但不允许退回旧代次
        var frozen = State()
        XCTAssertTrue(frozen.changeConnection(to: .frozen(generation: 2)))
        XCTAssertTrue(frozen.changeConnection(to: .frozen(generation: 3)))
        XCTAssertFalse(frozen.changeConnection(to: .frozen(generation: 2)))
        XCTAssertEqual(frozen.connection, .frozen(generation: 3))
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
