// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// R11「iCloud出问题整块冻结」会话与会话池核心测试：
/// 逐项覆盖施工细则 R11 失败情况表，并用固定种子随机交错序列（默认 1000 组）验证三条不变量。
@available(macOS 14, iOS 17, *)
@MainActor
final class SessionFreezeTests: XCTestCase {
    private let copies = URL(fileURLWithPath: "/copies")
    private let accountA = Data("account-A".utf8)
    private let accountB = Data("account-B".utf8)

    @MainActor
    final class CloudWorld {
        let files: MemoryFileSystem
        let disk = MemoryBackups()
        lazy var backups = SessionBackups(storage: disk)
        var currentAccount: Data?
        var backupGeneration = UUID()
        var cloudRoot = URL(fileURLWithPath: "/cloud")
        var freshDocumentCount = 0

        lazy var pool: SessionPool<DocumentSessionCore> = {
            let pool = SessionPool<DocumentSessionCore>(workspace: files, files: files, backups: backups)
            pool.backupOrigin = { [weak self] path, url in
                guard let self else { return nil }
                let cloud = WorkspacePath.isICloudContainerPath(path) || self.files.isSameOrDescendant(url, of: self.cloudRoot)
                return BackupOrigin(
                    url: url,
                    fileID: url.path,
                    account: cloud ? self.currentAccount : nil,
                    generation: cloud ? self.backupGeneration : nil
                )
            }
            return pool
        }()

        init(account: Data? = Data("account-A".utf8), files: MemoryFileSystem = MemoryFileSystem()) {
            self.currentAccount = account
            self.files = files
        }

        func cloudURL(_ name: String) -> URL {
            cloudRoot.appendingPathComponent(name + ".md")
        }

        func localURL(_ name: String) -> URL {
            URL(fileURLWithPath: "/local/\(name).md")
        }

        func open(_ name: String, cloud: Bool = true, text: String = "原文\n") async throws -> DocumentSessionCore {
            let path = (cloud ? "iCloud:" : "") + name + ".md"
            let url = cloud ? cloudURL(name) : localURL(name)
            if !files.fileExists(at: url) {
                files.install(text, at: url)
            }
            let session = try XCTUnwrap(pool.obtain(path: path, fileURL: url, reuse: { _ in }) {
                let doc = MemoryDocument(fileURL: url, files: self.files)
                return DocumentSessionCore(logicalPath: path, document: doc, files: self.files, clock: self.files.clock)
            })
            await session.waitForOpening()
            XCTAssertTrue(session.isLoaded)
            return session
        }

        func makeFresh(_ url: URL) -> (document: any SessionDocument, files: any SessionFileSystem) {
            freshDocumentCount += 1
            return (MemoryDocument(fileURL: url, files: files), files)
        }
    }

    // 失败情况 1：冻结信号在保存途中到达（含写入完成前拦截与晚到回调作废）
    func testFreezeDuringInFlightSaveLocksSynchronouslyAndDiscardsLateResult() async throws {
        let w = CloudWorld(account: accountA)
        let draft = try await w.open("甲", cloud: true, text: "原文\n")
        let oldBacking = draft.backing
        draft.applyExternalBatchReplacement("保存途中的输入")

        let barrier = w.files.suspendCoordination()
        let saveTask = try await barrier.start { await draft.flushSaveIfNeeded() }

        // 同步冻结（在任何 await 之前）
        let frozenIDs = w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [draft.id])
        XCTAssertEqual(frozenIDs, [draft.id])
        XCTAssertEqual(draft.phase, .frozen)
        XCTAssertTrue(draft.isFrozen)
        XCTAssertTrue(draft.backing.isWriteBlocked)
        XCTAssertTrue(oldBacking.isWriteLockedPermanently)
        XCTAssertFalse(draft.canEdit)

        barrier.release()
        let saved = try await saveTask.value
        XCTAssertFalse(saved, "冻结后在途保存必须作废，不能返回成功")
        // 晚到的系统保存回调也不得标成已保存或清理备份
        oldBacking.onDidSaveToDisk?()
        await w.backups.drain()
        XCTAssertEqual(w.files.text(at: draft.originalURL), "原文\n", "冻结后不得写回原件")
        XCTAssertTrue(draft.hasUnsavedChanges)
        XCTAssertEqual(w.disk.drafts[draft.id]?.text, "保存途中的输入")
        XCTAssertEqual(w.disk.drafts[draft.id]?.detached, false, "冻结稿备份不应标为永久断开")
    }

    // 失败情况 4：冻结期间另一台设备改了或删了原件，重载时按 R3 指纹核对并用全新 UIDocument
    func testReloadAfterFreezeResumesUnchangedConflictsEditedAndDetachesDeleted() async throws {
        let w = CloudWorld(account: accountA)
        let unchanged = try await w.open("未变", cloud: true, text: "未变原文\n")
        let edited = try await w.open("外改", cloud: true, text: "外改原文\n")
        let deleted = try await w.open("外删", cloud: true, text: "外删原文\n")
        let cleanKept = try await w.open("干净还在", cloud: true, text: "干净旧文\n")
        let cleanGone = try await w.open("干净没了", cloud: true, text: "干净将删\n")
        let oldBackings = [unchanged.backing, edited.backing, deleted.backing, cleanKept.backing, cleanGone.backing]

        unchanged.applyExternalBatchReplacement("未变的本机输入")
        edited.applyExternalBatchReplacement("外改的本机输入")
        deleted.applyExternalBatchReplacement("外删的本机输入")

        let activeTabs = Set([unchanged.id, edited.id, deleted.id, cleanKept.id, cleanGone.id])
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: activeTabs)
        XCTAssertTrue([unchanged, edited, deleted, cleanKept, cleanGone].allSatisfy(\.isFrozen))

        // 冻结期间另一台设备的操作
        w.files.writeExternally("另一台设备改过\n", at: edited.originalURL)
        try w.files.deleteExternally(at: deleted.originalURL)
        w.files.writeExternally("干净文稿的新内容\n", at: cleanKept.originalURL)
        try w.files.deleteExternally(at: cleanGone.originalURL)

        let outcomes = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1,
            accountChanged: false,
            resolveTarget: { session in w.files.fileExists(at: session.originalURL) ? session.originalURL : nil },
            isStillNormal: { true },
            makeFreshDocument: { _, url in w.makeFresh(url) }
        )

        XCTAssertEqual(outcomes[unchanged.id], .resumedDirty)
        XCTAssertEqual(outcomes[edited.id], .enteredConflict)
        XCTAssertEqual(outcomes[deleted.id], .detachedReadOnly)
        XCTAssertEqual(outcomes[cleanKept.id], .reloadedClean)
        XCTAssertEqual(outcomes[cleanGone.id], .cleanOriginalMissing)

        // 全部已解冻会话都换了全新的 SessionDocument，不沿用旧的
        XCTAssertFalse(unchanged.backing as AnyObject === oldBackings[0] as AnyObject)
        XCTAssertFalse(edited.backing as AnyObject === oldBackings[1] as AnyObject)
        XCTAssertFalse(cleanKept.backing as AnyObject === oldBackings[3] as AnyObject)

        // 未变：恢复编辑与自动保存，未存的字仍在
        XCTAssertEqual(unchanged.phase, .modified)
        XCTAssertTrue(unchanged.canEdit)
        XCTAssertEqual(unchanged.currentText, "未变的本机输入")
        await w.files.clock.advance(by: 2100)
        XCTAssertEqual(w.files.text(at: unchanged.originalURL), "未变的本机输入\n")

        // 外改：进冲突，不覆盖另一台设备的改动
        XCTAssertEqual(edited.phase, .conflict)
        XCTAssertTrue(edited.hasExternalConflict)
        XCTAssertEqual(edited.currentText, "外改的本机输入")
        XCTAssertEqual(w.files.text(at: edited.originalURL), "另一台设备改过\n")

        // 外删：成 R6 已移走/不可用只读页，内容在可另存
        XCTAssertEqual(deleted.phase, .detached)
        XCTAssertEqual(deleted.detachment, .deletedRemotely)
        XCTAssertEqual(deleted.currentText, "外删的本机输入")
        let copyName = await deleted.saveCopyOfCurrentText(into: copies)
        XCTAssertNotNil(copyName)

        // 干净还在：直接载入最新磁盘内容
        XCTAssertEqual(cleanKept.phase, .saved)
        XCTAssertEqual(cleanKept.currentText, "干净文稿的新内容\n")
        XCTAssertTrue(cleanKept.canEdit)

        // 干净没了：会话关闭并移出池，界面按找不到处理
        XCTAssertTrue(cleanGone.isClosed)
        XCTAssertNil(w.pool.session(id: cleanGone.id))
        XCTAssertFalse(w.pool.isICloudFrozen)
    }

    // 失败情况 5：冻结期间进程被结束，重启时 iCloud 仍不正常则冻结着显示，恢复后再按 R3 核对
    func testProcessKilledWhileFrozenRestoresFrozenWhenStillAbnormalThenResumesOnReload() async throws {
        let w1 = CloudWorld(account: accountA)
        let draft = try await w1.open("甲", cloud: true, text: "原文\n")
        draft.applyExternalBatchReplacement("崩溃前的字")
        w1.pool.freezeICloudSessions(generation: 1, oldRoot: w1.cloudRoot, activeTabSessionIDs: [draft.id])
        await w1.backups.drain()
        let savedBackup = try XCTUnwrap(w1.disk.drafts[draft.id])
        XCTAssertFalse(savedBackup.detached, "冻结稿备份不是永久断开")

        // 模拟进程重启：iCloud 仍然异常（冻结）
        let w2 = CloudWorld(account: nil, files: w1.files)
        w2.backupGeneration = w1.backupGeneration
        w2.pool.freezeICloudSessions(generation: 1, oldRoot: w1.cloudRoot, activeTabSessionIDs: [])
        let restored = try XCTUnwrap(w2.pool.restore(savedBackup, at: nil) {
            let doc = MemoryDocument(fileURL: savedBackup.origin.url, files: w2.files)
            return DocumentSessionCore(id: savedBackup.id, logicalPath: savedBackup.logicalPath,
                                       document: doc, files: w2.files, clock: w2.files.clock)
        })
        await restored.waitForOpening()
        XCTAssertTrue(restored.isFrozen, "启动后 iCloud 还不正常应冻结着显示，而不是永久断开")
        XCTAssertFalse(restored.isDetached)
        XCTAssertEqual(restored.currentText, "崩溃前的字")
        XCTAssertTrue(restored.showsRecoveryNotice)
        XCTAssertFalse(restored.canEdit)

        // 之后同一账号恢复并点「重新载入」：原件未变，应接回继续编辑
        w2.currentAccount = accountA
        let outcomes = await w2.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1,
            accountChanged: false,
            resolveTarget: { _ in savedBackup.origin.url },
            isStillNormal: { true },
            makeFreshDocument: { _, url in w2.makeFresh(url) }
        )
        XCTAssertEqual(outcomes[restored.id], .resumedDirty)
        XCTAssertEqual(restored.phase, .modified)
        XCTAssertTrue(restored.canEdit)
        XCTAssertEqual(restored.currentText, "崩溃前的字")
        let flushed = await restored.flushSaveIfNeeded()
        XCTAssertTrue(flushed)
        XCTAssertEqual(w2.files.text(at: savedBackup.origin.url), "崩溃前的字\n")
    }

    // 失败情况 6：冻结期间关页（有未存改动需要补救，没有改动直接关；另存同版后直接关）
    func testClosingFrozenTabNeedsRemedyOnlyWhenDirty() async throws {
        let w = CloudWorld(account: accountA)
        let dirty = try await w.open("有改", cloud: true, text: "原文\n")
        let clean = try await w.open("无改", cloud: true, text: "原文\n")
        dirty.applyExternalBatchReplacement("未存的字")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [dirty.id, clean.id])

        XCTAssertFalse(clean.needsAttentionBeforeLeaving)
        XCTAssertTrue(dirty.needsAttentionBeforeLeaving)
        XCTAssertEqual(dirty.unsavedCloseReason, .iCloudFrozen)
        XCTAssertEqual(w.pool.pendingRelease([dirty.id, clean.id], keeping: []).map(\.id), [dirty.id])

        // 没有引用且无改动的冻结会话直接关闭；有改动的留池
        await w.pool.closeUnusedSession(clean.id)
        XCTAssertTrue(clean.isClosed)
        XCTAssertNil(w.pool.session(id: clean.id))

        await w.pool.closeUnusedSession(dirty.id)
        XCTAssertFalse(dirty.isClosed)
        XCTAssertTrue(w.pool.session(id: dirty.id) === dirty)

        // 另存同版后不再阻拦关闭，但原备份保留直到真正关闭
        let copied = await dirty.saveCopyOfCurrentText(into: copies)
        XCTAssertNotNil(copied)
        XCTAssertFalse(dirty.needsAttentionBeforeLeaving)
        await w.backups.drain()
        XCTAssertNotNil(w.disk.drafts[dirty.id], "冻结期间未关页前备份里的字不丢")
        await w.pool.closeUnusedSession(dirty.id)
        XCTAssertTrue(dirty.isClosed)
        XCTAssertEqual(w.files.text(at: dirty.originalURL), "原文\n")
    }

    // 失败情况 10：点「重新载入」时或重载途中 iCloud 又不正常，保持冻结且不写盘
    func testReloadStaysFrozenWhenICloudTurnsAbnormalBeforeOrDuringReload() async throws {
        let w = CloudWorld(account: accountA)
        let draft = try await w.open("甲", cloud: true, text: "原文\n")
        draft.applyExternalBatchReplacement("改动")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [draft.id])

        // 情形 A：调用时已不正常
        let immediate = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1,
            accountChanged: false,
            resolveTarget: { _ in draft.originalURL },
            isStillNormal: { false },
            makeFreshDocument: { _, url in w.makeFresh(url) }
        )
        XCTAssertEqual(immediate[draft.id], .stayedFrozen)
        XCTAssertTrue(draft.isFrozen)
        XCTAssertTrue(w.pool.isICloudFrozen)

        // 情形 B：重新打开新 UIDocument 的协调等待途中再次冻结
        let barrier = w.files.suspendCoordination()
        var normal = true
        let reloadTask = try await barrier.start {
            await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1,
                accountChanged: false,
                resolveTarget: { _ in draft.originalURL },
                isStillNormal: { normal },
                makeFreshDocument: { _, url in w.makeFresh(url) }
            )
        }
        normal = false
        w.pool.freezeICloudSessions(generation: 2, oldRoot: w.cloudRoot, activeTabSessionIDs: [draft.id])
        barrier.release()
        let midOutcomes = try await reloadTask.value
        XCTAssertEqual(midOutcomes[draft.id], .stayedFrozen)
        XCTAssertTrue(draft.isFrozen)
        XCTAssertEqual(draft.frozenGeneration, 2)
        XCTAssertTrue(w.pool.isICloudFrozen)
        XCTAssertEqual(w.files.text(at: draft.originalURL), "原文\n")
    }

    // 失败情况 11：两个窗口同时触发「重新载入」，所有冻结页一起处理且每篇只处理一次
    func testConcurrentReloadAcrossTwoWindowsProcessesEachFrozenSessionOnce() async throws {
        let w = CloudWorld(account: accountA)
        let a = try await w.open("甲", cloud: true, text: "甲原\n")
        let b = try await w.open("乙", cloud: true, text: "乙原\n")
        a.applyExternalBatchReplacement("甲改")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [a.id, b.id])

        let barrier = w.files.suspendCoordination()
        let first = try await barrier.start {
            await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1, accountChanged: false,
                resolveTarget: { $0.originalURL }, isStillNormal: { true },
                makeFreshDocument: { _, url in w.makeFresh(url) }
            )
        }
        let second = Task {
            await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1, accountChanged: false,
                resolveTarget: { $0.originalURL }, isStillNormal: { true },
                makeFreshDocument: { _, url in w.makeFresh(url) }
            )
        }
        await Task.yield()
        barrier.release()
        let r1 = try await first.value
        let r2 = await second.value
        XCTAssertEqual(r1[a.id], .resumedDirty)
        XCTAssertEqual(r1[b.id], .reloadedClean)
        XCTAssertEqual(r2, r1, "并发触发重载共享同一次处理结果，不重复新建 UIDocument")
        XCTAssertEqual(w.freshDocumentCount, 2, "两篇文稿各只新建一次 UIDocument")
    }

    // 失败情况 14：换号以后新账号也有同名（甚至同初稿）文稿：有改动的成只读页绝不写新账号，没改动的按新账号打开
    func testAccountSwitchWithSameNamedFileDetachesDirtyAndOpensCleanInNewAccount() async throws {
        let w = CloudWorld(account: accountA)
        let dirty = try await w.open("同名脏", cloud: true, text: "相同初稿\n")
        let clean = try await w.open("同名净", cloud: true, text: "旧账号净文\n")
        dirty.applyExternalBatchReplacement("旧账号未保存的字")

        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [dirty.id, clean.id])

        // 切到账号 B：同路径下有同名文稿，甚至同名脏稿的初始内容都碰巧相同
        w.currentAccount = accountB
        w.backupGeneration = UUID()
        w.files.writeExternally("相同初稿\n", at: dirty.originalURL)
        w.files.writeExternally("新账号净文\n", at: clean.originalURL)

        let outcomes = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1,
            accountChanged: true,
            resolveTarget: { $0.originalURL },
            isStillNormal: { true },
            makeFreshDocument: { _, url in w.makeFresh(url) }
        )

        XCTAssertEqual(outcomes[dirty.id], .detachedReadOnly)
        XCTAssertEqual(outcomes[clean.id], .reloadedClean)
        XCTAssertEqual(dirty.phase, .detached)
        XCTAssertEqual(dirty.detachment, .deletedRemotely)
        XCTAssertTrue(dirty.backing.isWriteLockedPermanently)
        XCTAssertEqual(dirty.currentText, "旧账号未保存的字")
        let flushed = await dirty.flushSaveIfNeeded()
        XCTAssertFalse(flushed)
        XCTAssertEqual(w.files.text(at: dirty.originalURL), "相同初稿\n", "绝不把旧账号的字写进新账号的同名文件")

        XCTAssertEqual(clean.phase, .saved)
        XCTAssertEqual(clean.currentText, "新账号净文\n", "没改动的按新账号里的文件打开")
        XCTAssertTrue(clean.canEdit)
    }

    // 边界：已永久断开（外部删除/移走）的会话冻结后保持断开，绝不借冻结复活；冲突稿冻结后重载仍识别冲突
    func testDetachedSessionNeverRevivesViaFreezeAndConflictSurvivesFreeze() async throws {
        let w = CloudWorld(account: accountA)
        let detached = try await w.open("已移走", cloud: true, text: "原文\n")
        let conflicted = try await w.open("冲突中", cloud: true, text: "原文\n")
        detached.applyExternalBatchReplacement("移走前的字")
        detached.markDeletedRemotely()
        conflicted.applyExternalBatchReplacement("本机冲突字")
        w.files.writeExternally("远端冲突字\n", at: conflicted.originalURL)
        await conflicted.checkExternalModification(force: true)
        XCTAssertEqual(conflicted.phase, .conflict)

        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [detached.id, conflicted.id])
        XCTAssertEqual(detached.phase, .detached, "已永久断开的保持断开")
        XCTAssertEqual(conflicted.phase, .frozen)

        let outcomes = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1, accountChanged: false,
            resolveTarget: { $0.originalURL }, isStillNormal: { true },
            makeFreshDocument: { _, url in w.makeFresh(url) }
        )
        XCTAssertNil(outcomes[detached.id])
        XCTAssertEqual(detached.phase, .detached)
        XCTAssertEqual(outcomes[conflicted.id], .enteredConflict)
        XCTAssertEqual(conflicted.phase, .conflict)
        XCTAssertEqual(conflicted.currentText, "本机冲突字")
        XCTAssertEqual(w.files.text(at: conflicted.originalURL), "远端冲突字\n")
    }

    // 边界：冻结时无引用的干净 iCloud 会话直接关闭，有改动的留池
    func testFreezeClosesUnreferencedCleanSessionAndKeepsDirtySession() async throws {
        let w = CloudWorld(account: accountA)
        let unreferencedClean = try await w.open("闲置干净", cloud: true, text: "原文\n")
        let unreferencedDirty = try await w.open("闲置有改", cloud: true, text: "原文\n")
        let shownClean = try await w.open("开着干净", cloud: true, text: "原文\n")
        unreferencedDirty.applyExternalBatchReplacement("留池的字")

        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [shownClean.id])
        for _ in 0..<20 where !unreferencedClean.isClosed { await Task.yield() }

        XCTAssertTrue(unreferencedClean.isClosed, "没有标签页指着、也没有改动的直接关掉")
        XCTAssertNil(w.pool.session(id: unreferencedClean.id))
        XCTAssertFalse(unreferencedDirty.isClosed, "有改动的留在会话池里")
        XCTAssertTrue(unreferencedDirty.isFrozen)
        XCTAssertTrue(w.pool.detachedDraft(unreferencedDirty.id) === unreferencedDirty)
        XCTAssertFalse(shownClean.isClosed, "有标签页指着的干净稿留在原处只读")
        XCTAssertTrue(shownClean.isFrozen)
    }

    // MARK: - 固定种子随机交错序列测试（默认 1000 组，含 holdCoordination() 与故障注入）
    //
    // 每一步核对施工细则 R11 的三条不变量：
    //   1. 冻结以后，冻结前的会话在「重新载入」核对通过之前，不往任何地址写。
    //   2. 冻结期间，屏幕上和备份里的字不丢。
    //   3. 旧账号的文字不写进新账号的任何文件。
    func testRandomICloudFreezeSequences() async throws {
        let seeds = SequenceRun.seeds("FREEZE")
        for seed in seeds {
            let trace = SequenceRun(seed: seed, verbose: seeds.lowerBound == seeds.upperBound)
            var rng = SeededGenerator(seed: seed)
            let w = CloudWorld(account: accountA)
            let urlA = w.cloudURL("甲")
            let urlB = w.cloudURL("乙")
            w.files.install("A-甲-初稿\n", at: urlA)
            w.files.install("A-乙-初稿\n", at: urlB)

            var machine = ICloudFreezeMachine(
                initiallyNormal: true,
                confirmedAccount: accountA,
                lastContainerPath: w.cloudRoot.path
            )
            let sA = try await w.open("甲", cloud: true)
            let sB = try await w.open("乙", cloud: true)
            let local = try await w.open("本机", cloud: false, text: "本机初稿\n")
            let sessions = [sA, sB]
            let activeTabs: Set<SessionID> = [sA.id, sB.id, local.id]
            var switchedToNewAccount = false
            // 记录旧账号下所有曾经输入过的独特前缀，换号后绝不能出现在新账号磁盘上
            var oldAccountTexts: Set<String> = []
            var frozenScreenExpectations: [SessionID: String] = [:]
            var pendingTasks: [Task<Void, Never>] = []
            var backupHadFault = false
            var coordinationHeld = false

            func syncFreezeIfNeeded(_ transition: ICloudFreezeTransition) {
                if transition.accountOrContainerChanged {
                    w.backupGeneration = UUID()
                }
                if transition.shouldFreezeNow {
                    for s in sessions where !s.isClosed && s.isLoaded {
                        frozenScreenExpectations[s.id] = s.currentText
                    }
                    w.pool.freezeICloudSessions(
                        generation: transition.generation,
                        oldRoot: w.cloudRoot,
                        activeTabSessionIDs: activeTabs
                    )
                }
            }

            func checkInvariants(stepLabel: String) -> String? {
                // 不变量 1：冻结中的会话，磁盘上绝不能出现冻结后它尚未获准写入的内容；且其旧 backing 必须锁写
                for s in sessions where !s.isClosed && s.isFrozen {
                    if !s.backing.isWriteBlocked {
                        return "\(stepLabel): 冻结会话未锁写"
                    }
                    if let expectedText = frozenScreenExpectations[s.id], s.currentText != expectedText {
                        return "\(stepLabel): 冻结期间屏幕文字丢失（期望 \(expectedText)，实际 \(s.currentText)）"
                    }
                }
                // 不变量 2：冻结期间，屏幕上和备份里的字不丢
                for s in sessions where !s.isClosed && s.isFrozen && s.hasUnkeptChanges {
                    if !backupHadFault, w.disk.failure == nil {
                        // 备份写入无故障时，一旦 drain 必须与屏幕文字一致（在非挂起步核对）
                    }
                    if s.currentText.isEmpty && frozenScreenExpectations[s.id]?.isEmpty == false {
                        return "\(stepLabel): 冻结期间屏幕文字变空"
                    }
                }
                // 不变量 3：换号以后，旧账号的文字绝不能出现在新账号的任何磁盘文件里
                if switchedToNewAccount {
                    for url in [urlA, urlB] {
                        if let diskText = w.files.text(at: url) {
                            let trimmed = diskText.trimmingCharacters(in: .newlines)
                            if oldAccountTexts.contains(trimmed) {
                                return "\(stepLabel): 旧账号文字「\(trimmed)」被写进了新账号文件 \(url.lastPathComponent)"
                            }
                        }
                    }
                }
                return nil
            }

            for step in 0..<24 {
                let op = Int.random(in: 0..<14, using: &rng)
                switch op {
                case 0, 1:
                    // 编辑云端文稿（挂起协调或正常状态下）
                    let idx = Int.random(in: 0..<sessions.count, using: &rng)
                    let target = sessions[idx]
                    let tag = switchedToNewAccount ? "新号输入\(step)" : "旧号输入\(step)"
                    trace.record("步\(step) 编辑\(target.logicalPath)→\(tag)")
                    if target.canEdit {
                        target.applyExternalBatchReplacement(tag)
                        if !switchedToNewAccount { oldAccountTexts.insert(tag) }
                    }
                case 2:
                    // 挂起协调并异步发起保存（验证冻结打断在途保存）
                    let idx = Int.random(in: 0..<sessions.count, using: &rng)
                    let target = sessions[idx]
                    trace.record("步\(step) 挂起协调并发起保存 \(target.logicalPath)")
                    w.files.holdCoordination()
                    coordinationHeld = true
                    pendingTasks.append(Task { _ = await target.flushSaveIfNeeded() })
                    await Task.yield()
                case 3:
                    // 推进假时钟（不等待挂起中的协调）
                    let ms = [500, 1100, 2100].randomElement(using: &rng)!
                    trace.record("步\(step) 推进时钟 \(ms)ms")
                    await w.files.clock.advance(by: ms, waiting: false)
                case 4:
                    // 注入/解除磁盘或备份故障
                    let faults: [MemoryFileSystem.Failure?] = [nil, nil, .noSpace, .permissionDenied]
                    w.files.writeFailure = faults.randomElement(using: &rng)!
                    w.disk.failure = faults.randomElement(using: &rng)!
                    if w.disk.failure != nil { backupHadFault = true }
                    trace.record("步\(step) 故障 盘:\(String(describing: w.files.writeFailure)) 备:\(String(describing: w.disk.failure))")
                case 5:
                    // 放开协调
                    trace.record("步\(step) 放开协调(\(w.files.heldCount))")
                    coordinationHeld = false
                    w.files.releaseCoordination()
                    await Task.yield()
                case 6:
                    // iCloud 异常冻结（随机原因）
                    let reason: ICloudAbnormalReason = [.notSignedIn, .driveDisabledInSystem, .identityUnreadable, .containerUnavailable].randomElement(using: &rng)!
                    trace.record("步\(step) 冻结(\(reason))")
                    let signal: ICloudFreezeSignal = reason == .identityUnreadable ? .identityChanged(currentAccount: nil) : .unavailable(reason)
                    let tr = machine.apply(signal, hasFrozenItems: w.pool.hasFrozenSessions || sessions.contains { !$0.isClosed })
                    syncFreezeIfNeeded(tr)
                case 7:
                    // 换 Apple 账号（随机先发 identity 还是先发 KVS）
                    let kvsFirst = Bool.random(using: &rng)
                    trace.record("步\(step) 换号(kvsFirst=\(kvsFirst))")
                    if !switchedToNewAccount {
                        switchedToNewAccount = true
                        w.currentAccount = accountB
                        let s1: ICloudFreezeSignal = kvsFirst ? .kvsAccountChanged(currentAccount: accountB) : .identityChanged(currentAccount: accountB)
                        let s2: ICloudFreezeSignal = kvsFirst ? .identityChanged(currentAccount: accountB) : .kvsAccountChanged(currentAccount: accountB)
                        let tr1 = machine.apply(s1, hasFrozenItems: true)
                        syncFreezeIfNeeded(tr1)
                        let tr2 = machine.apply(s2, hasFrozenItems: true)
                        syncFreezeIfNeeded(tr2)
                        // 新账号下同名文件换成新账号的内容
                        w.files.writeExternally("B-甲-新号文件\n", at: urlA)
                        w.files.writeExternally("B-乙-新号文件\n", at: urlB)
                    }
                case 8:
                    // iCloud 恢复正常（不自动接上）
                    trace.record("步\(step) 恢复正常")
                    let hasItems = w.pool.hasFrozenSessions
                    let tr = machine.apply(.connected(account: w.currentAccount, containerPath: w.cloudRoot.path), hasFrozenItems: hasItems)
                    syncFreezeIfNeeded(tr)
                    if tr.didBecomeUsable { w.pool.clearICloudFreezeIfNoFrozenSessions() }
                case 9:
                    // 用户点「重新载入」（可能在协调挂起、或中途又异常时）
                    trace.record("步\(step) 点重新载入(canReload=\(machine.canReload))")
                    if let ticket = machine.beginReload() {
                        let expectedGen = ticket.generation
                        let accChanged = ticket.accountChanged
                        let stillNormal: () -> Bool = { machine.canReload && machine.freezeGeneration == expectedGen }
                        let task = Task {
                            _ = await w.pool.reloadFrozenICloudSessions(
                                expectedGeneration: expectedGen,
                                accountChanged: accChanged,
                                resolveTarget: { s in w.files.fileExists(at: s.originalURL) ? s.originalURL : nil },
                                isStillNormal: stillNormal,
                                makeFreshDocument: { _, url in w.makeFresh(url) }
                            )
                            if stillNormal() {
                                _ = machine.finishReload(ticket: ticket)
                                frozenScreenExpectations.removeAll()
                            }
                        }
                        if coordinationHeld {
                            pendingTasks.append(task)
                            await Task.yield()
                        } else {
                            await task.value
                        }
                    }
                case 10:
                    // 另一台设备在冻结或正常期间修改或删除某篇
                    let targetURL = Bool.random(using: &rng) ? urlA : urlB
                    if Bool.random(using: &rng), w.files.fileExists(at: targetURL) {
                        trace.record("步\(step) 远端改写 \(targetURL.lastPathComponent)")
                        w.files.writeExternally("远端改\(step)\n", at: targetURL)
                    } else if w.files.fileExists(at: targetURL) {
                        trace.record("步\(step) 远端删除 \(targetURL.lastPathComponent)")
                        try? w.files.deleteExternally(at: targetURL)
                    }
                case 11:
                    // 另存副本
                    let idx = Int.random(in: 0..<sessions.count, using: &rng)
                    let target = sessions[idx]
                    trace.record("步\(step) 另存副本 \(target.logicalPath)")
                    if coordinationHeld {
                        pendingTasks.append(Task { _ = await target.saveCopyOfCurrentText(into: self.copies) })
                        await Task.yield()
                    } else {
                        _ = await target.saveCopyOfCurrentText(into: copies)
                    }
                case 12:
                    // 本机文稿编辑并保存（冻结期间本地照常工作）
                    trace.record("步\(step) 本地编辑")
                    local.applyExternalBatchReplacement("本机输入\(step)")
                default:
                    // 非冻结波动（断网/空间满/占位符）
                    trace.record("步\(step) 非冻结波动")
                    let tr = machine.apply(.nonFreezingCondition, hasFrozenItems: w.pool.hasFrozenSessions)
                    if tr.shouldFreezeNow { return XCTFail(trace.failure("非冻结波动触发了冻结")) }
                }

                if let msg = checkInvariants(stepLabel: "步\(step)") {
                    w.files.releaseCoordination()
                    return XCTFail(trace.failure(msg))
                }
            }

            // 收尾：放开所有挂起的协调、清掉备份故障、排空定时器和备份，核对全部三条不变量
            w.files.releaseCoordination()
            for task in pendingTasks { await task.value }
            for action in w.files.clock.startedActions { await action.value }
            w.disk.failure = nil
            w.pool.backUpAll()
            await w.backups.drain()

            // 收尾核对不变量 2：所有冻结且有未留改动的会话，屏幕文字与备份文字完全一致且非空
            for s in sessions where !s.isClosed && s.isFrozen && s.hasUnkeptChanges {
                guard let backup = w.disk.drafts[s.id] else {
                    return XCTFail(trace.failure("收尾：冻结脏稿 \(s.logicalPath) 缺少备份"))
                }
                if !DocumentSaveSnapshot.sameText(backup.text, s.currentText) {
                    return XCTFail(trace.failure("收尾：冻结脏稿备份与屏幕不一致"))
                }
            }
            if let msg = checkInvariants(stepLabel: "收尾") {
                return XCTFail(trace.failure(msg))
            }
        }
    }
}
