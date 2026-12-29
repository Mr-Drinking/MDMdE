// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 只替换系统接口。保存、关闭、断开、路径绑定与补救都跑App使用的实现。
@available(macOS 14, iOS 17, *)
@MainActor
final class SessionTimingTests: XCTestCase {
    let copies = URL(fileURLWithPath: "/copies")

    @MainActor
    final class World {
        let files: MemoryFileSystem

        init(files: MemoryFileSystem = MemoryFileSystem()) { self.files = files }

        let disk = MemoryBackups()
        lazy var backups = SessionBackups(storage: disk)
        lazy var pool: SessionPool<DocumentSessionCore> = {
            let pool = SessionPool<DocumentSessionCore>(workspace: files, files: files, backups: backups)
            pool.backupOrigin = { _, url in BackupOrigin(url: url, fileID: url.path) }
            return pool
        }()

        func open(_ name: String, cloud: Bool = false, text: String = "原文\n") async throws -> WatchedSession {
            let path: WorkspacePath = cloud ? "iCloud://\(name).md" : "\(name).md"
            let url = URL(fileURLWithPath: (cloud ? "/cloud/" : "/local/") + name + ".md")
            files.install(text, at: url)
            let session = try XCTUnwrap(pool.obtain(path: path, fileURL: url, reuse: { _ in }) {
                let doc = MemoryDocument(fileURL: url, files: self.files)
                return WatchedSession(logicalPath: path, document: doc, files: self.files, clock: self.files.clock)
            } as? WatchedSession)
            await session.waitForOpening()
            XCTAssertTrue(session.isLoaded)
            return session
        }
    }

    // 审查01（R11 改写）：换号同步冻结两篇有改动的云端稿，自动保存到点不写原址，本机文稿照常写盘；
    // 换号后重载核对账号不符转 R6 只读断开页，字在备份与屏幕上完整保留。
    func testReviewTwoDirty() async throws {
        let w = World()
        let accountA = Data("account-A".utf8)
        let accountB = Data("account-B".utf8)
        var currentAccount = accountA
        var generation = UUID()
        w.pool.backupOrigin = { path, url in
            let cloud = path.isInICloud
            return BackupOrigin(url: url, fileID: url.path, account: cloud ? currentAccount : nil, generation: cloud ? generation : nil)
        }
        let a = try await w.open("甲", cloud: true)
        let b = try await w.open("乙", cloud: true)
        let local = try await w.open("本地")
        local.applyExternalBatchReplacement("本地的输入")
        for draft in [a, b] { draft.applyExternalBatchReplacement(draft.logicalPath.address) }

        let frozen = w.pool.freezeICloudSessions(
            generation: w.files.iCloudFreeze.apply(.identityChanged(currentAccount: nil)).generation,
            oldRoot: URL(fileURLWithPath: "/cloud"),
            activeTabSessionIDs: [a.id, b.id]
        )
        XCTAssertEqual(frozen, [a.id, b.id])
        XCTAssertTrue([a, b].allSatisfy { $0.isFrozen && !$0.isDetached && $0.backing.isWriteBlocked && $0.backing.isWriteLockedPermanently })
        XCTAssertFalse(local.isFrozen || local.isDetached)
        XCTAssertTrue(w.pool.isBusy(a.logicalPath))

        await w.files.clock.advance(by: 2400)
        XCTAssertEqual(w.files.text(at: local.fileURL), "本地的输入\n")
        XCTAssertFalse(a.isClosed || b.isClosed)
        await w.backups.drain()
        XCTAssertTrue(w.files.copies.isEmpty)

        for draft in [a, b] {
            let backup = try XCTUnwrap(w.disk.drafts[draft.id])
            XCTAssertFalse(backup.detached)
            XCTAssertEqual(backup.text, draft.logicalPath.address)
            XCTAssertEqual(w.files.text(at: draft.originalURL), "原文\n")
            XCTAssertTrue(w.pool.session(id: draft.id) === draft)
            XCTAssertTrue(draft.isFrozen && draft.hasUnkeptChanges)
            XCTAssertFalse(draft.isClosed)
        }

        // 切到新账号并点击重新载入：两篇有改动的旧账号稿转 R6 只读页，绝不写进新账号原址
        currentAccount = accountB
        generation = UUID()
        let outcomes = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1,
            accountChanged: true,
            resolveTargetResult: { .ready($0.originalURL) },
            isStillNormal: { true },
            makeFreshDocument: { _, url in (MemoryDocument(fileURL: url, files: w.files), w.files) }
        )
        for draft in [a, b] {
            XCTAssertEqual(outcomes[draft.id], .detachedReadOnly)
            XCTAssertEqual(draft.detachment, .deletedRemotely)
            XCTAssertEqual(w.files.text(at: draft.originalURL), "原文\n")
            let backup = try XCTUnwrap(w.disk.drafts[draft.id])
            let reopened = try await SessionBackupTests.Device().restart(backup, at: draft.originalURL)
            XCTAssertTrue(reopened.isDetached)
            XCTAssertEqual(reopened.currentText, draft.logicalPath.address)
        }
    }

    // 审查02（R11 改写）：冻结且无窗口显示、备份失败时也不能自动生成副本或丢掉原稿。
    func testReviewUnregister() async throws {
        let w = World()
        let draft = try await w.open("甲", cloud: true)
        draft.applyExternalBatchReplacement("留住我")
        w.disk.failure = .noSpace
        w.pool.freezeICloudSessions(generation: 1, oldRoot: URL(fileURLWithPath: "/cloud"), activeTabSessionIDs: [draft.id])
        await w.backups.drain()
        XCTAssertTrue(draft.isFrozen)
        XCTAssertTrue(w.pool.detachedDraft(draft.id) === draft)
        XCTAssertNil(w.disk.drafts[draft.id])
        w.disk.failure = nil
        w.pool.backUpAll()
        await w.backups.drain()
        await w.pool.closeUnusedSession(draft.id)
        XCTAssertTrue(w.pool.detachedDraft(draft.id) === draft)
        XCTAssertFalse(draft.isClosed)
        XCTAssertTrue(w.files.copies.isEmpty)
        let backup = try XCTUnwrap(w.disk.drafts[draft.id])
        let restored = try await SessionBackupTests.Device().restart(backup, at: nil)
        XCTAssertTrue(restored.isDetached)
        XCTAssertEqual(restored.currentText, "留住我")
        XCTAssertEqual(w.files.text(at: draft.originalURL), "原文\n")
    }

    // 审查03：保存甲时，乙从另一窗口的最后引用变成这批要处理的冲突稿。
    func testReviewBatchConflict() async throws {
        let w = World()
        let a = try await w.open("A")
        let b = try await w.open("B")
        a.applyExternalBatchReplacement("修改")
        var referenced: Set<SessionID> = [b.id]
        let batch = w.pool.pendingRelease([a.id, b.id], keeping: referenced)
        XCTAssertEqual(batch.map(\.id), [a.id])
        let barrier = w.files.suspendCoordination()
        let task = try await barrier.start { await w.pool.flushBeforeRelease(batch) }
        b.hasExternalConflict = true
        XCTAssertTrue(w.pool.pendingRelease([b.id], keeping: referenced).isEmpty)
        referenced.removeAll()
        barrier.release()
        let failed = try await task.value
        XCTAssertNil(failed)
        let remaining = w.pool.pendingRelease([a.id, b.id], keeping: referenced)
        XCTAssertEqual(remaining.map(\.id), [b.id])
        let blocked = await w.pool.flushBeforeRelease(remaining)
        XCTAssertTrue(blocked === b)
        XCTAssertEqual(b.unsavedCloseReason, .conflict(hasLocalChanges: false))
        XCTAssertFalse(b.isClosed)
        XCTAssertTrue(w.pool.session(id: b.id) === b)
        XCTAssertEqual(w.files.text(at: a.fileURL), "修改\n")
    }

    // 审查04：在旧页补救框停留期间，乙在外部被搬到了甲的原路径。甲保持断开只读，乙按新文件独立打开、互不影响。
    func testReviewReusingMovedPath() async throws {
        let w = World()
        let old = try await w.open("甲")
        let incoming = try await w.open("乙", text: "乙\n")
        let previous = old.fileURL
        let outside = URL(fileURLWithPath: "/outside/甲.md")
        old.applyExternalBatchReplacement("甲的改动")
        try await w.files.move(from: previous, to: outside)
        await w.files.clock.advance(by: 150)
        XCTAssertEqual(old.detachment, .deletedRemotely)
        XCTAssertNil(w.pool.existingSession(for: old.logicalPath))
        let revision = old.mutationRevision
        try await w.files.move(from: incoming.fileURL, to: previous)
        await w.files.clock.advance(by: 150)
        XCTAssertEqual(incoming.detachment, .deletedRemotely)
        XCTAssertEqual(incoming.movedToURL, previous)
        XCTAssertNil(w.pool.existingSession(for: "甲.md"))
        let replacement = try await w.open("甲", text: "乙\n")
        XCTAssertNotEqual(replacement.id, old.id)
        XCTAssertNotEqual(replacement.id, incoming.id)
        XCTAssertTrue(w.pool.existingSession(for: "甲.md") === replacement)
        XCTAssertTrue(w.pool.session(id: old.id) === old)
        let retry = await w.pool.settleRemedy(
            old, revision: revision, reason: .deletedRemotely, keepCopy: true,
            stillRequested: { true }, saveCopy: { await old.saveCopyOfCurrentText(into: self.copies) != nil },
            referencedOutside: { false }, willDiscard: {}
        )
        XCTAssertTrue(retry)
        XCTAssertTrue(old.isClosed)
        XCTAssertFalse(replacement.isClosed)
        XCTAssertTrue(w.pool.existingSession(for: "甲.md") === replacement)
        XCTAssertEqual(w.files.text(at: previous), "乙\n")
        XCTAssertEqual(w.files.text(at: outside), "原文\n")
        XCTAssertEqual(w.files.text(at: try XCTUnwrap(w.files.copies.first)), "甲的改动\n")
    }

    // 审查11：另存拿到的快照不含后来输入的字，不能依旧版本放弃原会话。
    func testReviewEditsWhileSavingCopyOnClose() async throws {
        let w = World()
        let draft = try await w.open("慢存")
        draft.applyExternalBatchReplacement("第一行")
        w.files.writeFailure = .permissionDenied
        let saved = await draft.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        w.files.writeFailure = nil
        let barrier = w.files.suspendCoordination()
        let revision = draft.mutationRevision
        let task = try await barrier.start {
            await w.pool.settleRemedy(
                draft, revision: revision, reason: .saveFailed, keepCopy: true,
                stillRequested: { true }, saveCopy: { await draft.saveCopyOfCurrentText(into: self.copies) != nil },
                referencedOutside: { false }, willDiscard: { XCTFail("后来的输入不能放弃") }
            )
        }
        draft.applyExternalBatchReplacement("第一行\n第二行")
        barrier.release()
        let retry = try await task.value
        XCTAssertTrue(retry)
        XCTAssertEqual(w.files.text(at: try XCTUnwrap(w.files.copies.first)), "第一行\n")
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        XCTAssertTrue(draft.needsAttentionBeforeLeaving)
        XCTAssertNotEqual(draft.mutationRevision, revision)
        XCTAssertTrue(draft.hasUnkeptChanges)
        await w.files.clock.advance(by: 1999)
        XCTAssertEqual(w.disk.drafts[draft.id]?.text, draft.currentText)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
        await w.files.clock.advance(by: 1)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "第一行\n第二行\n")
    }
}

extension SessionTimingTests {
    func testConflictCopiesRequireAllReadsAndPreserveDistinctVersions() async throws {
        let w = World()
        let draft = try await w.open("原稿")
        draft.applyExternalBatchReplacement("本机")
        draft.hasExternalConflict = true
        let other = URL(fileURLWithPath: "/versions/另一版.md")
        let duplicate = URL(fileURLWithPath: "/versions/重复.md")
        func backup() async -> Bool {
            await draft.saveConflictBackups(
                for: [.init(url: other, device: "手机"), .init(url: duplicate, device: nil)],
                excludingContents: ConflictContent(editorText: "保留"), extraDiskData: Data("原文\n".utf8),
                extraLocalData: draft.unsavedLocalDataForBackup
            )
        }
        w.files.install("手机上的更改", at: other)
        let missing = await backup()
        XCTAssertFalse(missing)
        XCTAssertTrue(w.files.copies.isEmpty)
        w.files.install("本机\n", at: duplicate)
        w.files.writeFailure = .noSpace
        let full = await backup()
        XCTAssertFalse(full)
        XCTAssertTrue(w.files.copies.isEmpty)
        XCTAssertTrue(draft.hasExternalConflict)
        w.files.writeFailure = nil
        let saved = await backup()
        XCTAssertTrue(saved)
        XCTAssertEqual(w.files.copies.compactMap(w.files.text(at:)), ["原文\n", "本机\n", "手机上的更改"])
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
        XCTAssertEqual(draft.currentText, "本机")
    }

    func testDelayedMoveCannotUnlockLaterMove() async throws {
        let w = World()
        let draft = try await w.open("甲")
        let middle = URL(fileURLWithPath: "/local/乙.md")
        let final = URL(fileURLWithPath: "/local/丙.md")
        w.files.deliveryDelays = [[20, 40], [10]]
        try await w.files.move(from: draft.fileURL, to: middle)
        try await w.files.move(from: middle, to: final)
        await w.files.clock.advance(by: 10)
        draft.backing.confirmTemporaryPause(1)
        XCTAssertTrue(draft.backing.isWriteBlocked, "永久锁写后过期确认不得解锁")
        await w.files.clock.advance(by: 150)
        XCTAssertEqual(draft.detachment, .deletedRemotely)
        XCTAssertEqual(draft.movedToURL, final, "连移保留最终的新地址")
        XCTAssertTrue(draft.backing.isWriteBlocked)
        XCTAssertNil(w.pool.existingSession(for: "丙.md"))
        XCTAssertNil(w.pool.existingSession(for: "甲.md"))
    }

    func testUnreadableReloadKeepsEditorAndRechecksConflict() async throws {
        let w = World()
        let draft = try await w.open("原稿")
        draft.userEdited("输入") {}
        w.files.install("外部修改", at: draft.fileURL)
        w.files.readFailure = .permissionDenied
        await draft.scheduleExternalModificationCheck().value
        XCTAssertEqual(draft.currentText, "输入")
        XCTAssertTrue(draft.hasUnsavedChanges)
        w.files.readFailure = nil
        await draft.scheduleExternalModificationCheck().value
        XCTAssertTrue(draft.hasExternalConflict)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "外部修改")
    }
}

extension SessionTimingTests {
    func testAccountChangeWithDelayedKVSSignal() async throws {
        let old = FakeServer(name: "旧", hardLimit: 1024)
        let new = FakeServer(name: "新", hardLimit: 1024)
        old.putFavorites(["旧稿.md"])
        new.putFavorites(["新稿.md"])
        let oldID = archivedIdentity(old.name)
        let newID = archivedIdentity(new.name)
        let device = FakeDevice(name: "手机", server: old, identity: oldID,
                                limits: .init(), localLimit: 1024)
        device.startSyncing()
        device.kvs.download()
        device.launch()
        let w = World(files: device.files)
        var freeze = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: oldID, lastContainerPath: "/cloud")
        let draft = try await w.open("旧稿", cloud: true)
        draft.applyExternalBatchReplacement("旧账号的输入")

        device.identity = newID
        device.engine.identityDidChange()
        let first = freeze.apply(.identityChanged(currentAccount: newID), hasFrozenItems: true)
        XCTAssertTrue(first.shouldFreezeNow)
        w.pool.freezeICloudSessions(generation: first.generation, oldRoot: nil, activeTabSessionIDs: [draft.id])

        device.kvs.switchAccount(to: new)
        device.kvs.download()
        var duplicateFreeze = false
        let timer = device.files.clock.schedule(afterMilliseconds: 2100) {
            device.engine.handleExternalChange(.accountChange)
            let second = freeze.apply(.identityChanged(currentAccount: newID), hasFrozenItems: true)
            if second.shouldFreezeNow { duplicateFreeze = true }
            device.kvs.upload()
        }
        defer { timer.cancel() }
        await w.files.clock.advance(by: 2300)
        await w.backups.drain()
        XCTAssertFalse(duplicateFreeze, "后到的 KVS 换号信号不重复冻结")
        XCTAssertTrue(draft.isFrozen)
        XCTAssertTrue(w.files.copies.isEmpty)
        XCTAssertEqual(new.favoritePaths, ["新稿.md"])
        XCTAssertEqual(w.files.text(at: draft.originalURL), "原文\n")
        XCTAssertEqual(w.disk.drafts[draft.id]?.text, "旧账号的输入")
    }

    /// 两个窗口轮流输入、释放或取回引用。每步对照独立记录的编辑器正文、磁盘正文和副本。
    func testRandomSessionSequences() async throws {
        let seeds = SequenceRun.seeds("SESSION")
        for seed in seeds {
            let trace = SequenceRun(seed: seed, verbose: seeds.lowerBound == seeds.upperBound)
            var rng = SeededGenerator(seed: seed)
            let w = World()
            let draft = try await w.open("共享")
            var visible = [true, true]
            var editor = "原文\n"
            var disk = editor
            var copied: String?
            var detached = false
            var dirty = false
            for step in 0..<20 {
                let window = Int.random(in: 0...1, using: &rng)
                let faults: [MemoryFileSystem.Failure?] = [nil, nil, nil, .noSpace, .permissionDenied, .interrupted]
                let fault = faults.randomElement(using: &rng)!
                let operation = Int.random(in: 0..<10, using: &rng)
                w.files.writeFailure = fault
                let prefix = "窗口\(window) " + (fault.map { "\($0) " } ?? "")
                let original = w.files.text(at: draft.fileURL)
                let count = w.files.copies.count
                var violation: String?
                switch operation {
                case 0...3:
                    visible[window] = true
                    let text = "窗口\(window)输入\(step)"
                    trace.record(prefix + text)
                    draft.applyExternalBatchReplacement(text)
                    if !detached {
                        editor = text
                        dirty = true
                    }
                case 4:
                    trace.record(prefix + "保存")
                    let saved = await draft.flushSaveIfNeeded()
                    if !detached && dirty && fault == nil {
                        disk = editor + "\n"
                        dirty = false
                    }
                    if saved != (!detached && !dirty) { violation = "保存结果与版本不符" }
                case 5:
                    trace.record(prefix + "另存")
                    let name = await draft.saveCopyOfCurrentText(into: copies)
                    if fault == nil { copied = editor }
                    if (name == nil) != (fault != nil) { violation = "副本写入结果不符" }
                case 6:
                    trace.record(prefix + "切换引用")
                    visible[window].toggle()
                case 7 where step >= 5:
                    trace.record(prefix + "断开")
                    draft.detach(.deletedRemotely)
                    detached = true
                case 8:
                    trace.record(prefix + "检查最后引用")
                    let next = w.pool.pendingRelease([draft.id], keeping: visible[1 - window] ? [draft.id] : []).first
                    let expected = dirty && !(detached && copied == editor) && !visible[1 - window]
                    if (next === draft) != expected { violation = "关页漏查或误拦最后引用" }
                default:
                    trace.record(prefix + "注销并检查是否需要恢复")
                    visible[window] = false
                    let needsWindow = detached && dirty && copied != editor && !visible.contains(true)
                    if !visible.contains(true) { draft.backUpNow() }
                    let canRestore = w.pool.detachedDraft(draft.id) != nil && !visible.contains(true)
                    if canRestore != needsWindow || w.files.copies.count != count { violation = "注销丢失恢复入口或自动另存" }
                }
                if draft.currentText != editor || w.files.text(at: draft.fileURL) != disk { violation = "正文不符" }
                if draft.hasUnsavedChanges != dirty || draft.hasUnkeptChanges != (dirty && !(detached && copied == editor)) {
                    violation = "错误推进保存或另存记录"
                }
                if w.pool.session(id: draft.id) !== draft || (w.pool.existingSession(for: draft.logicalPath) === draft) == detached {
                    violation = "会话被丢弃或路径绑定有误"
                }
                if detached && (!draft.backing.isWriteBlocked || original != w.files.text(at: draft.fileURL)) {
                    violation = "断开后写回了原件"
                }
                if w.files.copies.count > count, let url = w.files.copies.last,
                   w.files.text(at: url) != (editor.hasSuffix("\n") ? editor : editor + "\n") {
                    violation = "副本内容不符"
                }
                if let violation { return XCTFail(trace.failure(violation)) }
            }
        }
    }
}

extension SessionTimingTests {
    // 审查12（R6重写）：外部移动不再把冲突稿迁到新路径；原路径受保护直到100ms落定，新路径完全独立可操作。
    func testParentOperationTracksBothEndsOfMove() async throws {
        let w = World()
        let draft = try await w.open("原目录/甲")
        let target = URL(fileURLWithPath: "/local/新目录/乙.md")
        draft.hasExternalConflict = true
        w.files.deliveryDelays = [[100]]
        try await w.files.move(from: draft.fileURL, to: target)
        XCTAssertTrue(draft.backing.isWriteBlocked, "外移入口必须在回主线程前同步锁写")
        do {
            try await w.pool.withClosedDocuments(at: ["原目录"]) { XCTFail("原目录里的冲突稿还没落定，不能放行") }
            XCTFail("应被原目录冲突稿挡住")
        } catch let blocked as FileOperationBlocked {
            XCTAssertEqual(blocked.blockedBy?.sessionID, draft.id)
            XCTAssertEqual(blocked.blockedBy?.reason, .conflict(hasLocalChanges: false))
        }
        // 新目录与新文件不受旧会话牵制
        for path: WorkspacePath in ["新目录", "新目录/乙.md"] {
            var entered = false
            try await w.pool.withClosedDocuments(at: [path]) { entered = true }
            XCTAssertTrue(entered, "外部移动不跟随，\(path)不应被旧会话锁住")
            XCTAssertFalse(w.pool.isBusy(path))
        }
        await w.files.clock.advance(by: 250)
        XCTAssertEqual(draft.detachment, .deletedRemotely)
        XCTAssertEqual(draft.movedToURL, target)
        XCTAssertNil(w.pool.existingSession(for: "新目录/乙.md"))
        XCTAssertNil(w.pool.existingSession(for: "原目录/甲.md"))
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
    }

    func testAutosaveRestartsAndDeletionLocksBeforeSignal() async throws {
        let w = World()
        let draft = try await w.open("甲")
        let revision = draft.textRevision
        draft.userEdited("一") {}
        await w.files.clock.advance(by: 200)
        draft.userEdited("二") {}
        await w.files.clock.advance(by: 259)
        XCTAssertEqual(draft.textRevision, revision)
        await w.files.clock.advance(by: 1)
        XCTAssertEqual(draft.textRevision, revision + 1)
        await w.files.clock.advance(by: 1540)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
        await w.files.clock.advance(by: 200)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "二\n")
        draft.userEdited("三") {}
        w.files.deliveryDelays = [[3000]]
        try w.files.deleteExternally(at: draft.fileURL)
        XCTAssertTrue(draft.backing.isWriteBlocked)
        await w.files.clock.advance(by: 2000)
        XCTAssertFalse(w.files.fileExists(at: draft.fileURL))
        await w.files.clock.advance(by: 1000)
        await w.files.clock.advance(by: 150)
        XCTAssertEqual(draft.detachment, .deletedRemotely)
        XCTAssertEqual(draft.currentText, "三")
        XCTAssertTrue(draft.hasUnkeptChanges)
    }
}
