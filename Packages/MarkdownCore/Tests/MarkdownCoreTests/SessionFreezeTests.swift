// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// R11「iCloud出问题整块冻结」会话与会话池核心测试：
/// 逐项覆盖施工细则 R11 失败情况表，并用固定种子随机交错序列验证三条不变量。
@available(macOS 14, iOS 17, *)
@MainActor
final class SessionFreezeTests: XCTestCase {
    private let copies = URL(fileURLWithPath: "/copies")
    private let accountA = Data("account-A".utf8)
    private let accountB = Data("account-B".utf8)
    private let accountC = Data("account-C".utf8)

    @MainActor
    final class CloudWorld {
        let files: MemoryFileSystem
        let disk = MemoryBackups()
        lazy var backups = SessionBackups(storage: disk)
        var currentAccount: Data?
        var backupGeneration = UUID()
        var cloudRoot = URL(fileURLWithPath: "/cloud")
        var freshDocumentCount = 0
        /// 系统把同一篇重新下载过：内容没变，文件号换了。
        private var fileEpochs: [URL: Int] = [:]
        func replaceFileIdentity(at url: URL) { fileEpochs[url, default: 0] += 1 }

        lazy var pool: SessionPool<DocumentSessionCore> = {
            let pool = SessionPool<DocumentSessionCore>(workspace: files, files: files, backups: backups)
            pool.backupOrigin = { [weak self] path, url in
                guard let self else { return nil }
                let cloud = path.isInICloud || self.files.isSameOrDescendant(url, of: self.cloudRoot)
                return BackupOrigin(
                    url: url,
                    fileID: "\(url.path)#\(self.fileEpochs[url] ?? 0)",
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
            let path: WorkspacePath = cloud ? "iCloud://\(name).md" : "\(name).md"
            let url = cloud ? cloudURL(name) : localURL(name)
            if !files.fileExists(at: url) {
                files.install(text, at: url)
            }
            let session = try XCTUnwrap(pool.obtain(path: path, fileURL: url, reuse: { _ in }) {
                let doc = self.makeDocument(url, cloud: cloud)
                return DocumentSessionCore(logicalPath: path, document: doc, files: self.files, clock: self.files.clock)
            })
            await session.waitForOpening()
            XCTAssertTrue(session.isLoaded)
            return session
        }

        /// 和 App 一样的先后：工作区先记下冻结，会话池再锁。
        func loseICloud(tabs: Set<SessionID> = []) {
            let freeze = files.iCloudFreeze.apply(.unavailable(.containerUnavailable))
            pool.freezeICloudSessions(generation: freeze.generation, oldRoot: cloudRoot, activeTabSessionIDs: tabs)
        }

        /// iCloud 恢复了，等用户点「重新载入」。
        func recoverICloud() {
            _ = files.iCloudFreeze.apply(.connected(account: currentAccount, containerPath: cloudRoot.path), hasFrozenItems: true)
        }

        func makeFresh(_ url: URL) -> (document: any SessionDocument, files: any SessionFileSystem) {
            freshDocumentCount += 1
            return (makeDocument(url, cloud: true), files)
        }

        /// 和App一样，云端文稿写入时核对此刻的账号是不是建它时的那个。
        private func makeDocument(_ url: URL, cloud: Bool) -> MemoryDocument {
            let doc = MemoryDocument(fileURL: url, files: files)
            if cloud {
                let account = currentAccount
                doc.accountGuard = { [weak self] in self?.currentAccount == account }
            }
            return doc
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
    func testReloadAfterFreezeResumesUnchangedConflictsEditedAndKeepsMissing() async throws {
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
            resolveTargetResult: { s in w.files.fileExists(at: s.originalURL) ? .ready(s.originalURL) : .confirmedMissing },
            isStillNormal: { true },
            makeFreshDocument: { _, url in w.makeFresh(url) }
        )

        XCTAssertEqual(outcomes[unchanged.id], .resumedDirty)
        XCTAssertEqual(outcomes[edited.id], .enteredConflict)
        XCTAssertEqual(outcomes[deleted.id], .temporarilyUnavailable)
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

        // 云端没有这一篇：分不出是没同步下来还是真删了，先留着只读，可另存、可再试（作者定，2026-12-22）
        XCTAssertEqual(deleted.phase, .frozen)
        XCTAssertFalse(deleted.canEdit)
        XCTAssertEqual(deleted.currentText, "外删的本机输入")
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[deleted.id]?.text, "外删的本机输入")
        let copyName = await deleted.saveCopyOfCurrentText(into: copies)
        XCTAssertNotNil(copyName)

        // 干净还在：直接载入最新磁盘内容
        XCTAssertEqual(cleanKept.phase, .saved)
        XCTAssertEqual(cleanKept.currentText, "干净文稿的新内容\n")
        XCTAssertTrue(cleanKept.canEdit)

        // 干净没了：会话关闭并移出池，界面按找不到处理
        XCTAssertTrue(cleanGone.isClosed)
        XCTAssertNil(w.pool.session(id: cleanGone.id))
    }

    // 失败情况 5：冻结期间进程被结束，重启时 iCloud 仍不正常则冻结着显示，恢复后再按 R3 核对
    func testProcessKilledWhileFrozenRestoresFrozenWhenStillAbnormalThenResumesOnReload() async throws {
        let w1 = CloudWorld(account: accountA)
        let draft = try await w1.open("甲", cloud: true, text: "原文\n")
        draft.applyExternalBatchReplacement("崩溃前的字")
        w1.loseICloud(tabs: [draft.id])
        await w1.backups.drain()
        let savedBackup = try XCTUnwrap(w1.disk.drafts[draft.id])
        XCTAssertFalse(savedBackup.detached, "冻结稿备份不是永久断开")

        // 模拟进程重启：iCloud 仍然异常（冻结）
        let w2 = CloudWorld(account: nil, files: w1.files)
        w2.backupGeneration = w1.backupGeneration
        w2.files.iCloudFreeze = ICloudFreezeMachine()
        w2.loseICloud()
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
            resolveTargetResult: { _ in .ready(savedBackup.origin.url) },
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

    /// 没有页要等重新载入时，同一个信号里锁旧容器、用新容器：旧的那一篇锁住，别的 iCloud 文稿照常打得开，不会整块停在冻结。
    func testLockingTheOldContainerDoesNotBlockTheNewOne() async throws {
        let w = CloudWorld(account: accountA)
        w.files.iCloudFreeze = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: "/旧容器")
        let old = try await w.open("旧稿")
        old.applyExternalBatchReplacement("没存的字")
        let moved = w.files.iCloudFreeze.apply(.connected(account: accountA, containerPath: "/新容器"), hasFrozenItems: false)
        XCTAssertTrue(moved.shouldFreezeNow && w.files.iCloudFreeze.isUsable)
        w.pool.freezeICloudSessions(generation: moved.generation, oldRoot: w.cloudRoot, activeTabSessionIDs: [])
        XCTAssertTrue(old.isFrozen && old.backing.isWriteLockedPermanently)
        XCTAssertFalse(w.pool.isBusy("iCloud://新稿.md"))
        let fresh = try await w.open("新稿")
        XCTAssertTrue(fresh.canEdit)
        XCTAssertEqual(old.currentText, "没存的字")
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

        // 另存同版后不再阻拦关闭，且按 ADR-007 不等关闭立即清理该版本备份
        let copied = await dirty.saveCopyOfCurrentText(into: copies)
        XCTAssertNotNil(copied)
        XCTAssertFalse(dirty.needsAttentionBeforeLeaving)
        await w.backups.drain()
        XCTAssertNil(w.disk.drafts[dirty.id], "冻结稿同版另存成功且正文未变时不等关闭即清理该版本备份")
        await w.pool.closeUnusedSession(dirty.id)
        XCTAssertTrue(dirty.isClosed)
        XCTAssertEqual(w.files.text(at: dirty.originalURL), "原文\n")
    }

    // 交接缺口 3（情形 A）：冻结稿同版另存成功后未关页即重启，不会重复恢复已经存好副本的旧备份
    func testFrozenSaveCopyRetiresBackupSoRestartDoesNotRecoverDuplicate() async throws {
        let w = CloudWorld(account: accountA)
        let dirty = try await w.open("甲", cloud: true, text: "原文\n")
        dirty.applyExternalBatchReplacement("已另存的草稿")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [dirty.id])
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[dirty.id]?.text, "已另存的草稿")

        let copied = await dirty.saveCopyOfCurrentText(into: copies)
        XCTAssertNotNil(copied)
        await w.backups.drain()
        XCTAssertNil(w.disk.drafts[dirty.id], "同版另存成功后私有备份应立即移除")
        XCTAssertFalse(dirty.isClosed, "模拟用户未关页")

        // 模拟进程重启后扫描备份清单：不应再弹出重复恢复
        let draftsAfterRestart = await w.backups.list()
        XCTAssertTrue(draftsAfterRestart.isEmpty, "同版已另存的冻结稿重启后不应再次恢复")
    }

    // 交接缺口 3（情形 B）：冻结稿另存副本等待期间又到达新输入，绝不删除更新版本的备份且重启可恢复最新字
    func testFrozenSaveCopyDoesNotRetireBackupWhenNewInputArrivesDuringCopy() async throws {
        let w = CloudWorld(account: accountA)
        let dirty = try await w.open("甲", cloud: true, text: "原文\n")
        dirty.applyExternalBatchReplacement("第一版未存字")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [dirty.id])
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[dirty.id]?.text, "第一版未存字")

        let barrier = w.files.suspendCoordination()
        let copyTask = try await barrier.start {
            await dirty.saveCopyOfCurrentText(into: self.copies)
        }

        // 另存协调挂起期间，非键盘路径送入更新版本的新字
        dirty.userEdited("第一版未存字+新增内容") {}
        await w.files.clock.advance(by: 1100, waiting: false)
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[dirty.id]?.text, "第一版未存字+新增内容")

        barrier.release()
        let copiedName = try await copyTask.value
        XCTAssertNotNil(copiedName)
        await w.backups.drain()

        // 另存的是旧版本，新版本的备份必须完好保留，重启后仍可恢复最新正文
        XCTAssertTrue(dirty.hasUnkeptChanges)
        XCTAssertTrue(dirty.needsAttentionBeforeLeaving)
        XCTAssertEqual(w.disk.drafts[dirty.id]?.text, "第一版未存字+新增内容", "旧版另存完成绝不可删掉更新版本的备份")
        let draftsAfterRestart = await w.backups.list()
        XCTAssertEqual(draftsAfterRestart.first(where: { $0.id == dirty.id })?.text, "第一版未存字+新增内容")
    }

    // 失败情况 10：点「重新载入」时或重载途中 iCloud 又不正常，保持冻结且不写盘
    func testReloadStaysFrozenWhenICloudTurnsAbnormalBeforeOrDuringReload() async throws {
        let w = CloudWorld(account: accountA)
        let draft = try await w.open("甲", cloud: true, text: "原文\n")
        draft.applyExternalBatchReplacement("改动")
        w.loseICloud(tabs: [draft.id])

        // 情形 A：调用时已不正常
        let immediate = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1,
            accountChanged: false,
            resolveTargetResult: { _ in .ready(draft.originalURL) },
            isStillNormal: { false },
            makeFreshDocument: { _, url in w.makeFresh(url) }
        )
        XCTAssertEqual(immediate[draft.id], .stayedFrozen)
        XCTAssertTrue(draft.isFrozen)
        XCTAssertTrue(w.pool.isICloudFrozen)

        // 情形 B：重新打开新 UIDocument 的协调等待途中再次冻结
        w.recoverICloud()
        let barrier = w.files.suspendCoordination()
        var normal = true
        let reloadTask = try await barrier.start {
            await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1,
                accountChanged: false,
                resolveTargetResult: { _ in .ready(draft.originalURL) },
                isStillNormal: { normal },
                makeFreshDocument: { _, url in w.makeFresh(url) }
            )
        }
        normal = false
        w.loseICloud(tabs: [draft.id])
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
                resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
                makeFreshDocument: { _, url in w.makeFresh(url) }
            )
        }
        let second = Task {
            await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1, accountChanged: false,
                resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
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
            resolveTargetResult: { .ready($0.originalURL) },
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

    /// 换号以后留下的旧页认得出来：照它的路径去找，找到的是新账号里同名的。同一账号里断开的、冻结的，现在读不出账号的，都不算。
    func testOldPageFromAnotherAccount() async throws {
        let w = CloudWorld(account: accountA)
        let cloud = try await w.open("云端稿"), deleted = try await w.open("云端删掉的"), local = try await w.open("本机稿", cloud: false)
        for session in [cloud, deleted, local] {
            session.applyExternalBatchReplacement("没存的字")
            XCTAssertFalse(session.isFromAnotherAccount)
        }
        // 同一账号里原件被删了，照旧路径找到的还是自己的
        deleted.detach(.deletedRemotely)
        local.detach(.deletedRemotely)
        XCTAssertFalse(deleted.isFromAnotherAccount || local.isFromAnotherAccount)

        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [cloud.id])
        // 关了又开、退出又登录同一个账号：容器代次换了，还是同一个人的
        w.backupGeneration = UUID()
        XCTAssertFalse(cloud.isFromAnotherAccount)
        // 退出账号：不知道换成了谁
        w.currentAccount = nil
        XCTAssertFalse(cloud.isFromAnotherAccount || deleted.isFromAnotherAccount)
        // 换了账号，重新载入以前（冻结着）、以后（断开了）都是
        w.currentAccount = accountB
        w.backupGeneration = UUID()
        XCTAssertTrue(cloud.isFrozen && cloud.isFromAnotherAccount && deleted.isFromAnotherAccount)
        XCTAssertFalse(local.isFromAnotherAccount)
        _ = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1, accountChanged: true, resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
            makeFreshDocument: { _, url in w.makeFresh(url) }
        )
        XCTAssertTrue(cloud.isDetached && cloud.isFromAnotherAccount)
        // 在新账号里打开的同名那一篇是新账号自己的
        let fresh = try await w.open("云端稿")
        XCTAssertFalse(fresh.isFromAnotherAccount)
        // 换回原来的账号，又是自己的了
        w.currentAccount = accountA
        XCTAssertFalse(cloud.isFromAnotherAccount)
    }

    // 边界：已永久断开（外部删除/移走）的会话冻结后保持断开，绝不借冻结复活；冲突稿冻结后重载仍识别冲突
    func testDetachedSessionNeverRevivesViaFreezeAndConflictSurvivesFreeze() async throws {
        let w = CloudWorld(account: accountA)
        let detached = try await w.open("已移走", cloud: true, text: "原文\n")
        let conflicted = try await w.open("冲突中", cloud: true, text: "原文\n")
        detached.applyExternalBatchReplacement("移走前的字")
        detached.detach(.deletedRemotely)
        conflicted.applyExternalBatchReplacement("本机冲突字")
        w.files.writeExternally("远端冲突字\n", at: conflicted.originalURL)
        await conflicted.scheduleExternalModificationCheck(force: true).value
        XCTAssertEqual(conflicted.phase, .conflict)

        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [detached.id, conflicted.id])
        XCTAssertEqual(detached.phase, .detached, "已永久断开的保持断开")
        XCTAssertEqual(conflicted.phase, .frozen)

        let outcomes = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1, accountChanged: false,
            resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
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

    // MARK: - 固定种子随机交错序列测试（含 holdCoordination() 与故障注入）
    //
    // 每一步核对施工细则 R11 的三条不变量：
    //   1. 冻结以后，冻结前的会话在「重新载入」核对通过之前，不往任何地址写。
    //   2. 打过、没写进原件的字一直在屏幕上，冻结期间也在备份里。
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

            w.files.iCloudFreeze = ICloudFreezeMachine(
                initiallyNormal: true,
                confirmedAccount: accountA,
                lastContainerPath: w.cloudRoot.path
            )
            // 和 App 一样只有一份，会话池也读它
            var machine: ICloudFreezeMachine {
                get { w.files.iCloudFreeze }
                set { w.files.iCloudFreeze = newValue }
            }
            let sA = try await w.open("甲", cloud: true)
            let sB = try await w.open("乙", cloud: true)
            let local = try await w.open("本机", cloud: false, text: "本机初稿\n")
            let sessions = [sA, sB]
            let activeTabs: Set<SessionID> = [sA.id, sB.id, local.id]
            var accountEpoch = 0
            // 按账号轮次记录输入过的独特正文：换号后所有旧账号的字绝不能出现在新账号目录或任何写盘记录中
            var textsByEpoch: [Int: Set<String>] = [:]
            var staleAccountTexts: Set<String> = []
            var frozenScreenExpectations: [SessionID: String] = [:]
            var typed: [SessionID: TypedText] = [:]
            var frozenBackings: Set<Int> = []
            var checkedWriteIndex = 0
            var pendingTasks: [Task<Void, Never>] = []
            /// 重载以后还没同步回来的篇目：允许继续冻结，原件回来以后必须能接上。
            func isWaitingForOriginal(_ s: DocumentSessionCore) -> Bool {
                s.isFrozen && s.hasUnsavedChanges && !w.files.fileExists(at: s.originalURL)
            }
            var backupHadFault = false
            // 备份故障期间有过改动、之后还没重新写过备份的会话：只对这些暂缓即时核对，别的会话照常核对。
            var backupFaultedSessions: Set<SessionID> = []
            var coordinationHeld = false
            var hadLateTimerOnlyEdit = false

            func syncFreezeIfNeeded(_ transition: ICloudFreezeTransition) {
                if transition.accountOrContainerChanged {
                    w.backupGeneration = UUID()
                }
                if transition.shouldFreezeNow {
                    for s in sessions where !s.isClosed && s.isLoaded {
                        frozenScreenExpectations[s.id] = s.currentText
                        if let mem = s.backing as? MemoryDocument {
                            frozenBackings.insert(mem.instanceID)
                        }
                    }
                    w.pool.freezeICloudSessions(
                        generation: transition.generation,
                        oldRoot: w.cloudRoot,
                        activeTabSessionIDs: activeTabs
                    )
                }
            }

            func hasCopy(of input: TypedText) -> Bool {
                w.files.copies.contains { w.files.text(at: $0)?.trimmingCharacters(in: .newlines) == input.text }
            }

            /// 冻结着，打过的字没写进原件、也没另存过副本：一定要有备份。
            func owesBackup(_ s: DocumentSessionCore) -> Bool {
                guard !s.isClosed, s.isFrozen, let input = typed[s.id] else { return false }
                return !hasCopy(of: input)
            }

            func checkInvariants(stepLabel: String, verifyBackups: Bool) async -> String? {
                // 不变量 1（逐步检查实际写盘历史）：冻结/旧底层文稿永不再写盘；整池冻结期绝不往云端写；旧账号文字不落新账号
                while checkedWriteIndex < w.files.writeLog.count {
                    let event = w.files.writeLog[checkedWriteIndex]
                    checkedWriteIndex += 1
                    if let writerID = event.writerID, frozenBackings.contains(writerID) {
                        return "\(stepLabel): 冻结/旧底层文稿写入了 \(event.url.lastPathComponent)"
                    }
                    if w.files.isSameOrDescendant(event.url, of: w.cloudRoot) {
                        if w.pool.isICloudFrozen {
                            return "\(stepLabel): 整池冻结期间发生了云端写盘 \(event.url.lastPathComponent)"
                        }
                        let trimmed = event.text.trimmingCharacters(in: .newlines)
                        if staleAccountTexts.contains(trimmed) {
                            return "\(stepLabel): 写盘记录里出现旧账号文字「\(trimmed)」写入 \(event.url.lastPathComponent)"
                        }
                    }
                }
                // 不变量 2：打过的字，写进原件以前一直在屏幕上；没写进去就关了的，要另存过副本
                for s in sessions {
                    guard let input = typed[s.id] else { continue }
                    if input.isWritten(to: s.originalURL, in: w.files) {
                        typed[s.id] = nil
                    } else if s.isClosed {
                        if !hasCopy(of: input) { return "\(stepLabel): 打过的字没存就关了（\(input.text)）" }
                    } else if s.currentText != input.text {
                        return "\(stepLabel): 打过的字没写进原件就不见了（期望 \(input.text)，实际 \(s.currentText)）"
                    }
                }
                for s in sessions where !s.isClosed && s.isFrozen {
                    if let mem = s.backing as? MemoryDocument {
                        frozenBackings.insert(mem.instanceID)
                    }
                    if !s.backing.isWriteBlocked {
                        return "\(stepLabel): 冻结会话未锁写"
                    }
                    if let expectedText = frozenScreenExpectations[s.id], s.currentText != expectedText {
                        return "\(stepLabel): 冻结期间屏幕文字丢失（期望 \(expectedText)，实际 \(s.currentText)）"
                    }
                }
                // 冻结期间备份里也不丢（无故障且未挂起时实时排空核对，不靠收尾 backUpAll 遮掩）
                if verifyBackups, w.disk.failure == nil, !hadLateTimerOnlyEdit {
                    await w.backups.drain()
                }
                for s in sessions where owesBackup(s) {
                    if verifyBackups, !backupFaultedSessions.contains(s.id), w.disk.failure == nil, !hadLateTimerOnlyEdit {
                        guard let backup = w.disk.drafts[s.id] else {
                            return "\(stepLabel): 冻结脏稿 \(s.logicalPath) 缺少即时备份"
                        }
                        if !DocumentSaveSnapshot.sameText(backup.text, s.currentText) {
                            return "\(stepLabel): 冻结脏稿备份与屏幕不一致（期望 \(s.currentText)，实际 \(backup.text)）"
                        }
                    }
                }
                // 不变量 3：换号以后，遍历整个云端容器目录下全部文件，绝不能出现任何旧账号文字
                if !staleAccountTexts.isEmpty {
                    for url in w.files.allURLs(under: w.cloudRoot) {
                        if let diskText = w.files.text(at: url) {
                            let trimmed = diskText.trimmingCharacters(in: .newlines)
                            if staleAccountTexts.contains(trimmed) {
                                return "\(stepLabel): 旧账号文字「\(trimmed)」出现在新账号文件 \(url.lastPathComponent)"
                            }
                        }
                    }
                }
                return nil
            }

            for step in 0..<28 {
                let op = Int.random(in: 0..<18, using: &rng)
                switch op {
                case 0, 1:
                    // 编辑云端文稿（挂起协调或正常状态下）
                    let idx = Int.random(in: 0..<sessions.count, using: &rng)
                    let target = sessions[idx]
                    let tag = "账号\(accountEpoch)输入\(step)"
                    trace.record("步\(step) 编辑\(target.logicalPath)→\(tag)")
                    if target.canEdit {
                        typed[target.id] = TypedText(tag, before: w.files)
                        target.applyExternalBatchReplacement(tag)
                        textsByEpoch[accountEpoch, default: []].insert(tag)
                        if w.disk.failure == nil { backupFaultedSessions.remove(target.id) }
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
                    if ms >= 1100 { hadLateTimerOnlyEdit = false }
                case 4:
                    // 注入/解除磁盘或备份故障
                    let faults: [MemoryFileSystem.Failure?] = [nil, nil, .noSpace, .permissionDenied]
                    w.files.writeFailure = faults.randomElement(using: &rng)!
                    w.disk.failure = faults.randomElement(using: &rng)!
                    if w.disk.failure != nil {
                        backupHadFault = true
                        backupFaultedSessions.formUnion(sessions.map(\.id))
                    }
                    trace.record("步\(step) 故障 盘:\(String(describing: w.files.writeFailure)) 备:\(String(describing: w.disk.failure))")
                case 5:
                    // 放开协调并等已排队的异步任务完成
                    trace.record("步\(step) 放开协调(\(w.files.heldCount))")
                    coordinationHeld = false
                    w.files.releaseCoordination()
                    let tasks = pendingTasks
                    pendingTasks = []
                    for task in tasks { await task.value }
                    // 不拿当前正文覆盖预期：没解冻的会话正文只能来自记下的输入，改写了就是丢字。
                case 6:
                    // iCloud 异常冻结（随机原因，含重载途中再次失联）
                    let reason: ICloudAbnormalReason = [.notSignedIn, .containerUnavailable, .identityUnreadable, .containerUnavailable].randomElement(using: &rng)!
                    trace.record("步\(step) 冻结(\(reason))")
                    let signal: ICloudFreezeSignal = reason == .identityUnreadable ? .identityChanged(currentAccount: nil) : .unavailable(reason)
                    let tr = machine.apply(signal, hasFrozenItems: w.pool.hasFrozenSessions || sessions.contains { !$0.isClosed })
                    syncFreezeIfNeeded(tr)
                case 7:
                    // 换 Apple 账号（A→B、B→C）。标识先变，通知马上来，或者留到接上、重载以后才来（步13）。
                    if accountEpoch < 2 {
                        let nextAccount = accountEpoch == 0 ? accountB : accountC
                        let notified = Bool.random(using: &rng)
                        trace.record("步\(step) 换号→epoch\(accountEpoch + 1)(马上通知=\(notified))")
                        staleAccountTexts.formUnion(textsByEpoch[accountEpoch] ?? [])
                        accountEpoch += 1
                        w.currentAccount = nextAccount
                        if notified {
                            syncFreezeIfNeeded(machine.apply(.identityChanged(currentAccount: nextAccount), hasFrozenItems: true))
                        }
                        // 新账号下的同名文件。一半时候内容恰好和旧账号的一模一样（同一份模板）：
                        // 这时内容核对放行，只剩账号核对能拦住旧账号的字。
                        for (url, name) in [(urlA, "甲"), (urlB, "乙")] {
                            let old = w.files.text(at: url)?.trimmingCharacters(in: .newlines)
                            if let old, !staleAccountTexts.contains(old), Bool.random(using: &rng) { continue }
                            w.files.writeExternally("账号\(accountEpoch)-\(name)-新号文件\n", at: url)
                        }
                    }
                case 8:
                    // iCloud 恢复正常（不自动接上）
                    trace.record("步\(step) 恢复正常")
                    let hasItems = sessions.contains { !$0.isClosed }
                    let tr = machine.apply(.connected(account: w.currentAccount, containerPath: w.cloudRoot.path), hasFrozenItems: hasItems)
                    syncFreezeIfNeeded(tr)
                case 9:
                    // 用户点「重新载入」（可能在协调挂起、或中途又异常/输入时）
                    trace.record("步\(step) 点重新载入(canReload=\(machine.canReload))")
                    if let ticket = machine.beginReload() {
                        let expectedGen = ticket.generation
                        let accChanged = ticket.accountChanged
                        let stillNormal: () -> Bool = { machine.canReload && machine.freezeGeneration == expectedGen }
                        let task = Task {
                            _ = await w.pool.reloadFrozenICloudSessions(
                                expectedGeneration: expectedGen,
                                accountChanged: accChanged,
                                resolveTargetResult: { s in w.files.fileExists(at: s.originalURL) ? .ready(s.originalURL) : .confirmedMissing },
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
                    // 另一台设备在冻结或正常期间修改或删除某篇，或者系统把同一篇重新下载了一遍
                    let targetURL = Bool.random(using: &rng) ? urlA : urlB
                    if Int.random(in: 0..<3, using: &rng) == 0 {
                        trace.record("步\(step) 重新下载 \(targetURL.lastPathComponent)")
                        w.replaceFileIdentity(at: targetURL)
                    } else if Bool.random(using: &rng), w.files.fileExists(at: targetURL) {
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
                case 13:
                    // 换号通知：可能晚到、重复，也可能账号根本没变。只有账号真的和已确认的不同才冻结。
                    let changed = machine.confirmedAccount.map { !SyncAccountIdentity.isSame($0, w.currentAccount ?? Data()) } == true
                    trace.record("步\(step) 换号通知(账号变了=\(changed))")
                    let tr = machine.apply(.identityChanged(currentAccount: w.currentAccount), hasFrozenItems: true)
                    if tr.shouldFreezeNow != changed || tr.accountOrContainerChanged != changed {
                        w.files.releaseCoordination()
                        return XCTFail(trace.failure("步\(step): 账号变了=\(changed)，冻结=\(tr.shouldFreezeNow)"))
                    }
                    syncFreezeIfNeeded(tr)
                case 14:
                    // 挂起协调期间发起重载，再注入迟到的非键盘输入（验证不覆盖输入且补写备份）
                    if !coordinationHeld, let ticket = machine.beginReload() {
                        let expectedGen = ticket.generation
                        let accChanged = ticket.accountChanged
                        let stillNormal: () -> Bool = { machine.canReload && machine.freezeGeneration == expectedGen }
                        trace.record("步\(step) 挂起重载+迟到输入")
                        w.files.holdCoordination()
                        coordinationHeld = true
                        let reloadTask = Task {
                            _ = await w.pool.reloadFrozenICloudSessions(
                                expectedGeneration: expectedGen,
                                accountChanged: accChanged,
                                resolveTargetResult: { s in w.files.fileExists(at: s.originalURL) ? .ready(s.originalURL) : .confirmedMissing },
                                isStillNormal: stillNormal,
                                makeFreshDocument: { _, url in w.makeFresh(url) }
                            )
                            if stillNormal() {
                                _ = machine.finishReload(ticket: ticket)
                                frozenScreenExpectations.removeAll()
                            }
                        }
                        pendingTasks.append(reloadTask)
                        await Task.yield()
                        if let frozenTarget = sessions.first(where: { !$0.isClosed && $0.isFrozen }) {
                            let lateTag = "账号\(accountEpoch)迟到输入\(step)"
                            typed[frozenTarget.id] = TypedText(lateTag, before: w.files)
                            frozenTarget.userEdited(lateTag) {}
                            frozenScreenExpectations[frozenTarget.id] = lateTag
                            textsByEpoch[accountEpoch, default: []].insert(lateTag)
                            hadLateTimerOnlyEdit = true
                        }
                    }
                case 15:
                    // 重载途中第二次失联（若已有挂起任务且仍在冻结，直接推进下一代次冻结）
                    if coordinationHeld, !pendingTasks.isEmpty {
                        trace.record("步\(step) 重载途中再次失联")
                        let tr = machine.apply(.unavailable(.containerUnavailable), hasFrozenItems: true)
                        syncFreezeIfNeeded(tr)
                    }
                default:
                    // 空着的两个号：留着，已有种子的走法才不变
                    break
                }

                if let msg = await checkInvariants(stepLabel: "步\(step)", verifyBackups: !coordinationHeld && pendingTasks.isEmpty) {
                    w.files.releaseCoordination()
                    return XCTFail(trace.failure(msg))
                }
            }

            // 收尾：先放开挂起协调并排空在途任务，在无故障场景下 **先于 backUpAll()** 核对备份不变量（防止补写掩盖遗漏）
            w.files.releaseCoordination()
            for task in pendingTasks { await task.value }
            for action in w.files.clock.startedActions { await action.value }
            if hadLateTimerOnlyEdit {
                await w.files.clock.advance(by: 1100)
                hadLateTimerOnlyEdit = false
            }
            if !backupHadFault {
                await w.backups.drain()
                for s in sessions where owesBackup(s) {
                    guard let backup = w.disk.drafts[s.id] else {
                        return XCTFail(trace.failure("收尾（未调用backUpAll前）：冻结脏稿 \(s.logicalPath) 缺少备份"))
                    }
                    if !DocumentSaveSnapshot.sameText(backup.text, s.currentText) {
                        return XCTFail(trace.failure("收尾（未调用backUpAll前）：冻结脏稿备份与屏幕不一致"))
                    }
                }
            } else {
                // 故障注入轮次：解除故障后补写一次并验证最终可找回
                w.disk.failure = nil
                w.pool.backUpAll()
                await w.backups.drain()
                for s in sessions where owesBackup(s) {
                    guard let backup = w.disk.drafts[s.id] else {
                        return XCTFail(trace.failure("收尾（解除故障后）：冻结脏稿 \(s.logicalPath) 缺少备份"))
                    }
                    if !DocumentSaveSnapshot.sameText(backup.text, s.currentText) {
                        return XCTFail(trace.failure("收尾（解除故障后）：冻结脏稿备份与屏幕不一致"))
                    }
                }
            }
            if let msg = await checkInvariants(stepLabel: "收尾", verifyBackups: false) {
                return XCTFail(trace.failure(msg))
            }

            // 不变量 4（能恢复）：信号停下、iCloud正常且身份稳定以后，必须能重新载入并解除冻结。
            // 只查安全的测试会放过「一直冻结」：拦得越多越容易通过。
            w.files.writeFailure = nil
            let settle = machine.apply(
                .connected(account: w.currentAccount, containerPath: w.cloudRoot.path), hasFrozenItems: sessions.contains { !$0.isClosed }
            )
            syncFreezeIfNeeded(settle)
            let reloadsNow = machine.isFrozen
            if reloadsNow {
                guard let ticket = machine.beginReload() else {
                    return XCTFail(trace.failure("收尾：iCloud已正常、身份稳定，冻结后却无法重新载入"))
                }
                let expectedGen = ticket.generation
                _ = await w.pool.reloadFrozenICloudSessions(
                    expectedGeneration: expectedGen, accountChanged: ticket.accountChanged,
                    resolveTargetResult: { s in w.files.fileExists(at: s.originalURL) ? .ready(s.originalURL) : .confirmedMissing },
                    isStillNormal: { machine.canReload && machine.freezeGeneration == expectedGen },
                    makeFreshDocument: { _, url in w.makeFresh(url) }
                )
                guard machine.finishReload(ticket: ticket) else {
                    return XCTFail(trace.failure("收尾：重新载入没有完成"))
                }
            }
            // 刚做完的这次重载没有别的操作打扰，除了云端没有的都要接上。早先那次留下的（放行时正忙着另存）由下面再点一次。
            if reloadsNow, let stuck = sessions.first(where: { !$0.isClosed && $0.isFrozen && !isWaitingForOriginal($0) }) {
                return XCTFail(trace.failure("收尾：重新载入后 \(stuck.logicalPath) 仍冻结"))
            }
            // 留着的那几篇，云端文稿回来、别的操作做完以后，再点一次必须能接上。没打过字的照常换成云端回来的，打过的由不变量 2 核对。
            let waiting = sessions.filter { !$0.isClosed && $0.isFrozen }
            if !waiting.isEmpty {
                for s in waiting where !w.files.fileExists(at: s.originalURL) { w.files.install("同步回来\n", at: s.originalURL) }
                _ = await w.pool.reloadFrozenICloudSessions(
                    expectedGeneration: machine.freezeGeneration, accountChanged: false,
                    resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { machine.isUsable },
                    makeFreshDocument: { _, url in w.makeFresh(url) }
                )
                if waiting.contains(where: \.isFrozen) { return XCTFail(trace.failure("收尾：原件回来以后仍接不上")) }
            }
            if !machine.isUsable {
                return XCTFail(trace.failure("收尾：重新载入后iCloud仍不可用"))
            }
            if let msg = await checkInvariants(stepLabel: "收尾重载后", verifyBackups: false) {
                return XCTFail(trace.failure(msg))
            }
        }
    }
}

@available(macOS 14, iOS 17, *)
extension SessionFreezeTests {
    // 重载所需的文件协调还没返回，账号已变，通知排在后面。此时供应方已能识别账号不符。
    func testR11AuditAccountChangesInsideOpen() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("甲")
        s.applyExternalBatchReplacement("甲账号私稿")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[s.id]?.text, "甲账号私稿")
        let gate = w.files.suspendCoordination()
        let task = try await gate.start {
            await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1, accountChanged: false,
                resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
                makeFreshDocument: { _, url in w.makeFresh(url) })
        }
        w.currentAccount = accountB
        w.files.writeExternally("原文\n", at: s.originalURL)
        gate.release()
        _ = try await task.value
        XCTAssertFalse(s.canEdit, "打开后已能读出新身份，不能接回旧稿")
        await w.files.clock.advance(by: 2100)
        await w.backups.drain()
        XCTAssertEqual(w.files.text(at: s.originalURL), "原文\n", "不能覆盖新账号的同名稿")
        XCTAssertEqual(w.disk.drafts[s.id]?.text, "甲账号私稿")
    }

    // 重载前没有改动，打开新原件期间到达最后一笔输入。
    func testR11AuditLateInputDuringCleanReload() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("甲")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        let gate = w.files.suspendCoordination()
        let task = try await gate.start {
            await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1, accountChanged: false,
                resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
                makeFreshDocument: { _, url in w.makeFresh(url) })
        }
        s.userEdited("迟到的编辑") {}
        XCTAssertTrue(s.hasUnkeptChanges)
        gate.release()
        _ = try await task.value
        await w.files.clock.advance(by: 1200)
        await w.backups.drain()
        XCTAssertEqual(s.currentText, "迟到的编辑")
        XCTAssertEqual(w.disk.drafts[s.id]?.text, "迟到的编辑")
        XCTAssertTrue(s.hasUnkeptChanges)
    }

    // 审计 03 补充：换号重载干净页期间到达迟到输入，须转只读断开保留输入和备份，绝不写进新账号。
    func testLateInputDuringCleanReloadAcrossAccountSwitchDetachesAndKeepsInput() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("甲")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        w.currentAccount = accountB
        w.backupGeneration = UUID()
        w.files.writeExternally("乙账号原文\n", at: s.originalURL)
        let gate = w.files.suspendCoordination()
        let task = try await gate.start {
            await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1, accountChanged: true,
                resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
                makeFreshDocument: { _, url in w.makeFresh(url) })
        }
        s.userEdited("换号前迟到的字") {}
        gate.release()
        let outcomes = try await task.value
        XCTAssertEqual(outcomes[s.id], .detachedReadOnly)
        XCTAssertTrue(s.isDetached)
        XCTAssertFalse(s.canEdit)
        XCTAssertEqual(s.currentText, "换号前迟到的字")
        await w.files.clock.advance(by: 2100)
        await w.backups.drain()
        XCTAssertEqual(w.files.text(at: s.originalURL), "乙账号原文\n", "绝不可把旧账号迟到输入写入新账号")
        XCTAssertEqual(w.disk.drafts[s.id]?.text, "换号前迟到的字")
    }
}

@available(macOS 14, iOS 17, *)
extension SessionFreezeTests {
    func testR11AuditConflictSaveInterrupted() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("甲")
        s.applyExternalBatchReplacement("本机修改")
        s.hasExternalConflict = true
        let gate = w.files.suspendCoordination()
        let work = try await gate.start {
            await s.resolveConflictInQueue {
                _ = await s.saveLocalConflictVersion(overwriting: SessionBackup.digest(Data("原文\n".utf8)))
            }
        }
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        XCTAssertTrue(s.isFrozen)
        gate.release()
        try await work.value
        XCTAssertTrue(s.isFrozen)
        XCTAssertTrue(w.pool.frozenSessionIDs().contains(s.id))
        let result = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) },
            isStillNormal: { true }, makeFreshDocument: { _, url in w.makeFresh(url) })
        XCTAssertNotNil(result[s.id])
        XCTAssertTrue(s.canEdit || s.canStartConflictResolution)
    }

    func testR11AuditOldBackingDisableEditing() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("甲")
        s.applyExternalBatchReplacement("可编辑草稿")
        let old = s.backing
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        old.onEditingDisabledChanged?(true)
        let result = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) },
            isStillNormal: { true }, makeFreshDocument: { _, url in w.makeFresh(url) })
        XCTAssertEqual(result[s.id], .resumedDirty)
        old.onEditingDisabledChanged?(false)
        XCTAssertTrue(s.canEdit)
        await w.files.clock.advance(by: 2100)
        XCTAssertEqual(w.files.text(at: s.originalURL), "可编辑草稿\n")
    }

    // 审计 12 补充：新底层文稿自身真实处于禁编状态时，安装后不可忽略其禁编。
    func testFreshBackingEditingDisabledIsRespectedOnInstall() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("甲")
        s.applyExternalBatchReplacement("草稿")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        var installedFresh: MemoryDocument?
        let result = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) },
            isStillNormal: { true }, makeFreshDocument: { _, url in
                let fresh = MemoryDocument(fileURL: url, files: w.files)
                fresh.isEditingDisabled = true
                installedFresh = fresh
                return (fresh, w.files)
            })
        XCTAssertEqual(result[s.id], .resumedDirty)
        XCTAssertFalse(s.canEdit, "新文稿自身处于禁编状态时不可误判为可编辑")
        installedFresh?.isEditingDisabled = false
        installedFresh?.onEditingDisabledChanged?(false)
        XCTAssertTrue(s.canEdit)
    }

    func testR11AuditRefreezeDuringSecondDocument() async throws {
        let w = CloudWorld(account: accountA)
        let a = try await w.open("a")
        let b = try await w.open("b")
        a.applyExternalBatchReplacement("第一篇")
        b.applyExternalBatchReplacement("第二篇")
        w.loseICloud(tabs: [a.id, b.id])
        w.recoverICloud()
        let gate = w.files.suspendCoordination()
        // 只把第二篇的读盘交给被挂起的协调器。
        let other = MemoryFileSystem()
        other.install("原文\n", at: a.originalURL)
        let task = try await gate.start {
            await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) },
                isStillNormal: { true }, makeFreshDocument: { session, url in
                    if session === a { return (MemoryDocument(fileURL: url, files: other), other) }
                    return w.makeFresh(url)
                })
        }
        XCTAssertTrue(w.pool.isICloudFrozen)
        await w.files.clock.advance(by: 2100)
        w.loseICloud(tabs: [a.id, b.id])
        gate.release()
        _ = try await task.value
        XCTAssertTrue(a.isFrozen && b.isFrozen)
        XCTAssertEqual(other.text(at: a.originalURL), "原文\n", "重载中断前不可提前恢复自动保存")
    }

    // 审计 11 补充：单篇暂时不可用（占位符下载超时）保留可重试的冻结会话与备份，但同批正常文稿先解除冻结可用。
    func testTemporarilyUnavailableSessionLeavesNormalFrozenSessionsUsableAndRetryable() async throws {
        let w = CloudWorld(account: accountA)
        let ready = try await w.open("正常")
        let timedOut = try await w.open("超时")
        ready.applyExternalBatchReplacement("正常草稿")
        timedOut.applyExternalBatchReplacement("超时草稿")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [ready.id, timedOut.id])
        await w.backups.drain()

        let first = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1,
            accountChanged: false,
            resolveTargetResult: { $0 === timedOut ? .temporarilyUnavailable : .ready($0.originalURL) },
            isStillNormal: { true },
            makeFreshDocument: { _, url in w.makeFresh(url) }
        )
        XCTAssertEqual(first[ready.id], .resumedDirty)
        XCTAssertEqual(first[timedOut.id], .temporarilyUnavailable)
        XCTAssertTrue(ready.canEdit)
        XCTAssertTrue(timedOut.isFrozen)
        XCTAssertFalse(timedOut.isDetached)
        XCTAssertEqual(w.disk.drafts[timedOut.id]?.text, "超时草稿")

        // 随后单篇重试恢复
        let retry = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1,
            accountChanged: false,
            resolveTargetResult: { .ready($0.originalURL) },
            isStillNormal: { true },
            makeFreshDocument: { _, url in w.makeFresh(url) }
        )
        XCTAssertEqual(retry[timedOut.id], .resumedDirty)
        XCTAssertFalse(timedOut.isFrozen)
        XCTAssertTrue(timedOut.canEdit)
        XCTAssertEqual(timedOut.currentText, "超时草稿")
    }
}

@available(macOS 14, iOS 17, *)
extension SessionFreezeTests {
    func testR11AuditBackupAfterConflictResolved() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("甲")
        let url = s.originalURL
        s.applyExternalBatchReplacement("要留的稿")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        w.files.writeExternally("远端改过\n", at: url)
        _ = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) },
            isStillNormal: { true }, makeFreshDocument: { _, url in w.makeFresh(url) })
        XCTAssertTrue(s.hasExternalConflict)
        await s.resolveConflictInQueue {
            _ = await s.saveLocalConflictVersion(overwriting: SessionBackup.digest(Data("远端改过\n".utf8)))
        }
        XCTAssertTrue(s.canEdit)
        XCTAssertEqual(w.files.text(at: url), "要留的稿\n")
        s.applyExternalBatchReplacement("解决后又输入")
        await w.files.clock.advance(by: 1100)
        await w.backups.drain()
        let backup = try XCTUnwrap(w.disk.drafts[s.id])
        XCTAssertEqual(backup.text, "解决后又输入")
        XCTAssertEqual(backup.recovery(fingerprint: SessionBackup.digest(Data("要留的稿\n".utf8))), .resume, "原件未再变动时备份须能恢复")
    }
}

@available(macOS 14, iOS 17, *)
extension SessionFreezeTests {
    func testR11AuditAlreadySavedWithTrailingLines() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("甲")
        s.applyExternalBatchReplacement("存过的字\n\n")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        w.files.writeExternally("存过的字\n", at: s.originalURL)
        let result = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) },
            isStillNormal: { true }, makeFreshDocument: { _, url in w.makeFresh(url) })
        XCTAssertEqual(result[s.id], .alreadySaved)
        XCTAssertEqual(s.currentText, "存过的字\n\n")
        XCTAssertFalse(s.hasUnsavedChanges)
        XCTAssertFalse(s.needsAttentionBeforeLeaving)
        let count = w.files.originalAttempts
        _ = await s.flushSaveIfNeeded()
        XCTAssertEqual(w.files.originalAttempts, count, "已确认保存的正文不能再写一次")
    }

    func testR11AuditR3FileIDControl() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("甲")
        s.applyExternalBatchReplacement("仅属于旧文件")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        await w.backups.drain()
        let draft = try XCTUnwrap(w.disk.drafts[s.id])
        let next = CloudWorld(account: accountA, files: w.files)
        let origin = draft.origin
        next.pool.backupOrigin = { _, url in
            BackupOrigin(url: url, fileID: "另一文件", account: origin.account, generation: origin.generation)
        }
        let restored = try XCTUnwrap(next.pool.restore(draft, at: origin.url) {
            DocumentSessionCore(id: draft.id, logicalPath: draft.logicalPath,
                                document: MemoryDocument(fileURL: origin.url, files: w.files),
                                files: w.files, clock: w.files.clock)
        })
        await restored.waitForOpening()
        XCTAssertTrue(restored.hasExternalConflict, "内容没变、文件换了：进冲突让用户选")
        XCTAssertEqual(restored.currentText, "仅属于旧文件")
        XCTAssertFalse(restored.canEdit)
        await w.files.clock.advance(by: 2100)
        XCTAssertEqual(w.files.text(at: origin.url), "原文\n", "没选之前不写进去")
    }
}

@available(macOS 14, iOS 17, *)
extension SessionFreezeTests {
    // 第一次恢复有真实冲突，未选择任何版本就再次失联。
    func testR11SecondUnresolvedConflictSurvivesTwoFreezes() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("报告")
        s.applyExternalBatchReplacement("本机待合并")
        for round: UInt64 in [1, 2] {
            w.pool.freezeICloudSessions(generation: round, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
            if round == 1 { w.files.writeExternally("另一台设备\n", at: s.originalURL) }
            let outcomes = await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: round, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) },
                isStillNormal: { true }, makeFreshDocument: { _, url in w.makeFresh(url) })
            XCTAssertEqual(outcomes[s.id], .enteredConflict, "第\(round)轮未解决的冲突不能消失")
            XCTAssertTrue(s.hasExternalConflict)
        }
        await w.files.clock.advance(by: 2100)
        await w.backups.drain()
        XCTAssertEqual(w.files.text(at: s.originalURL), "另一台设备\n")
        XCTAssertEqual(w.disk.drafts[s.id]?.text, "本机待合并")
    }

    // 第一篇已打开、第二篇仍在读取时，第一篇原件在别处改过。
    func testR11SecondDiskChangesBetweenPreparationAndCommit() async throws {
        let w = CloudWorld(account: accountA)
        let a = try await w.open("a")
        let b = try await w.open("b")
        a.applyExternalBatchReplacement("还未落盘")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [a.id,b.id])
        let first = MemoryFileSystem()
        first.install("原文\n", at: a.originalURL)
        let gate = w.files.suspendCoordination()
        let task = try await gate.start {
            await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
                makeFreshDocument: { session, url in
                    if session === a { return (MemoryDocument(fileURL: url, files: first),first) }
                    return w.makeFresh(url)
                })
        }
        first.writeExternally("远端后来改写\n", at: a.originalURL)
        await first.clock.advance(by: 500)
        gate.release()
        let result = try await task.value
        XCTAssertFalse(a.canEdit, "两阶段间远端变化没有复核，结果为\(String(describing: result[a.id]))")
        XCTAssertTrue(a.hasExternalConflict || a.isFrozen)
        XCTAssertEqual(first.text(at: a.originalURL), "远端后来改写\n")
    }

    // 同一篇尚未解决的冲突，重冻时即使进程被结束也须保留真正的编辑基线。
    func testR11SecondRefreezeBackupKeepsOriginalFingerprint() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("报告")
        s.applyExternalBatchReplacement("本机待合并")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        w.files.writeExternally("远端仍待合并\n", at: s.originalURL)
        _ = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) },
            isStillNormal: { true }, makeFreshDocument: { _, url in w.makeFresh(url) })
        XCTAssertTrue(s.hasExternalConflict)
        await w.backups.drain()
        let remote = Data("远端仍待合并\n".utf8)
        XCTAssertEqual(w.disk.drafts[s.id]?.recovery(fingerprint: SessionBackup.digest(remote)), .conflict)
        w.pool.freezeICloudSessions(generation: 2, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        await w.backups.drain()
        XCTAssertEqual(w.disk.drafts[s.id]?.recovery(fingerprint: SessionBackup.digest(remote)), .conflict)
    }
}

@available(macOS 14, iOS 17, *)
extension SessionFreezeTests {
    /// 三审2：一篇停在文件协调上，到时限留作冻结，其余照常放行；卡住的那篇仍能另存、关页，协调回来以后能再试。
    func testOneStuckDocumentDoesNotHoldTheOthers() async throws {
        for stuckOnVerify in [false, true] {
            let w = CloudWorld(account: accountA)
            let ready = try await w.open("就绪"), stuck = try await w.open("卡住")
            ready.applyExternalBatchReplacement("就绪草稿")
            stuck.applyExternalBatchReplacement("卡住草稿")
            w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [ready.id, stuck.id])
            let slow = MemoryFileSystem(clock: w.files.clock)
            slow.install("原文\n", at: stuck.originalURL)
            var stuckFresh: MemoryDocument?
            var finished: [SessionID: DocumentSessionCore.ReloadFrozenOutcome]?
            if !stuckOnVerify { slow.holdCoordination() }
            let task = Task {
                finished = await w.pool.reloadFrozenICloudSessions(
                    expectedGeneration: 1, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
                    makeFreshDocument: { session, url in
                        guard session === stuck else { return w.makeFresh(url) }
                        let doc = MemoryDocument(fileURL: url, files: slow)
                        stuckFresh = doc
                        if stuckOnVerify { doc.onOpened = { slow.holdCoordination() } }
                        return (doc, slow)
                    })
            }
            await settle { slow.heldCount == 1 }
            XCTAssertTrue(ready.isFrozen, "没到时限以前整批都不放行")
            await w.files.clock.advance(by: SessionPool<DocumentSessionCore>.frozenReloadStepLimit, waiting: false)
            await settle { finished != nil }
            guard let outcomes = finished else {
                slow.releaseCoordination()
                await task.value
                return
            }
            XCTAssertEqual(outcomes[ready.id], .resumedDirty)
            XCTAssertEqual(outcomes[stuck.id], .temporarilyUnavailable)
            XCTAssertTrue(ready.canEdit)
            XCTAssertTrue(stuck.isFrozen)
            XCTAssertFalse(w.pool.isReloadingFrozenICloud)

            // 协调还没回来：另存不排在它后面
            let copy = await stuck.saveCopyOfCurrentText(into: copies)
            XCTAssertNotNil(copy)
            slow.releaseCoordination()
            await settle { stuckFresh?.isOriginalClosed == true }
            XCTAssertTrue(stuck.isFrozen, "过了时限才打开的文稿不能接上")
            XCTAssertEqual(slow.text(at: stuck.originalURL), "原文\n")

            let retry = await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
                makeFreshDocument: { _, url in w.makeFresh(url) })
            XCTAssertEqual(retry[stuck.id], .resumedDirty)
            XCTAssertEqual(stuck.currentText, "卡住草稿")
        }
    }

    /// 三审2：重载停在协调上时又失联，旧的那次当场作废；恢复后马上能重新载入，不等它回来。
    func testRefreezeAbandonsStuckReloadAtOnce() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("甲")
        s.applyExternalBatchReplacement("草稿")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        let slow = MemoryFileSystem(clock: w.files.clock)
        slow.install("原文\n", at: s.originalURL)
        slow.holdCoordination()
        var abandoned: [SessionID: DocumentSessionCore.ReloadFrozenOutcome]?
        let old = Task {
            abandoned = await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
                makeFreshDocument: { _, url in (MemoryDocument(fileURL: url, files: slow), slow) })
        }
        await settle { slow.heldCount == 1 }
        w.pool.freezeICloudSessions(generation: 2, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        XCTAssertFalse(w.pool.isReloadingFrozenICloud)
        await settle { abandoned != nil }
        guard abandoned != nil else {
            slow.releaseCoordination()
            await old.value
            return
        }
        XCTAssertEqual(abandoned?[s.id], .stayedFrozen)
        let again = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 2, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
            makeFreshDocument: { _, url in w.makeFresh(url) })
        XCTAssertEqual(again[s.id], .resumedDirty)
        slow.releaseCoordination()
        await w.files.clock.advance(by: 2100)
        XCTAssertEqual(w.files.text(at: s.originalURL), "草稿\n")
        XCTAssertEqual(slow.text(at: s.originalURL), "原文\n")
    }

    /// 三审5：复读原件时来了一次全局重扫，这一篇照常放行。
    func testRescanDuringReloadDoesNotLeaveDocumentFrozen() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("甲")
        s.applyExternalBatchReplacement("未存")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        let task = Task {
            await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
                makeFreshDocument: { _, url in
                    let fresh = w.makeFresh(url)
                    (fresh.document as? MemoryDocument)?.onOpened = { w.files.holdCoordination() }
                    return fresh
                })
        }
        await settle { w.files.heldCount == 1 }
        w.pool.fileChanges.publish(FileChangeBatch(isRescan: true))
        // 冻结的页不排巡检：重扫马上做完，不等停在协调上的这篇
        var rescanned = false
        let rescan = Task {
            await w.pool.checkExternalModifications().value
            rescanned = true
        }
        await settle { rescanned }
        w.files.releaseCoordination()
        await rescan.value
        let outcomes = await task.value
        XCTAssertEqual(outcomes[s.id], .resumedDirty)
        XCTAssertTrue(s.canEdit)
    }

    /// 三审7：同一账号、内容没变，只有文件号换了（系统重新下载过）。进冲突让用户选，选了本机版本就能接着写。
    func testRedownloadedOriginalEntersConflictInsteadOfReadOnly() async throws {
        let w = CloudWorld(account: accountA)
        let dirty = try await w.open("有改动"), clean = try await w.open("没改动")
        dirty.applyExternalBatchReplacement("未存")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [dirty.id, clean.id])
        w.replaceFileIdentity(at: dirty.originalURL)
        w.replaceFileIdentity(at: clean.originalURL)
        let outcomes = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 1, accountChanged: false, resolveTargetResult: { .ready($0.originalURL) }, isStillNormal: { true },
            makeFreshDocument: { _, url in w.makeFresh(url) })
        XCTAssertEqual(outcomes[clean.id], .reloadedClean)
        XCTAssertEqual(outcomes[dirty.id], .enteredConflict)
        XCTAssertEqual(dirty.unsavedCloseReason, .conflict(hasLocalChanges: true))
        await w.files.clock.advance(by: 2100)
        XCTAssertEqual(w.files.text(at: dirty.originalURL), "原文\n", "没选之前不写")

        await dirty.resolveConflictInQueue {
            let result = await dirty.saveLocalConflictVersion(overwriting: SessionBackup.digest(Data("原文\n".utf8)))
            XCTAssertEqual(result, .saved)
            dirty.refreshRemainingConflictStateAfterResolution()
        }
        XCTAssertTrue(dirty.canEdit)
        XCTAssertEqual(w.files.text(at: dirty.originalURL), "未存\n")
        dirty.applyExternalBatchReplacement("接着写")
        await w.files.clock.advance(by: 2100)
        XCTAssertEqual(w.files.text(at: dirty.originalURL), "接着写\n")
    }

    /// 三审8：云端还没有这一篇时先留着，原件回来以后再点一次就接上。换了账号的不留，照旧成只读页。
    func testMissingOriginalKeepsDraftUntilItComesBack() async throws {
        let w = CloudWorld(account: accountA)
        let s = try await w.open("甲")
        s.applyExternalBatchReplacement("未存")
        w.pool.freezeICloudSessions(generation: 1, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        try w.files.deleteExternally(at: s.originalURL)
        func reload(accountChanged: Bool = false) async -> DocumentSessionCore.ReloadFrozenOutcome? {
            await w.pool.reloadFrozenICloudSessions(
                expectedGeneration: 1, accountChanged: accountChanged,
                resolveTargetResult: { w.files.fileExists(at: $0.originalURL) ? .ready($0.originalURL) : .confirmedMissing }, isStillNormal: { true },
                makeFreshDocument: { _, url in w.makeFresh(url) })[s.id]
        }
        for _ in 0..<2 {
            let outcome = await reload()
            XCTAssertEqual(outcome, .temporarilyUnavailable)
            XCTAssertTrue(s.isFrozen && !s.isDetached)
            XCTAssertEqual(s.currentText, "未存")
        }
        w.files.install("原文\n", at: s.originalURL)
        let back = await reload()
        XCTAssertEqual(back, .resumedDirty)
        XCTAssertTrue(s.canEdit)

        w.pool.freezeICloudSessions(generation: 2, oldRoot: w.cloudRoot, activeTabSessionIDs: [s.id])
        try w.files.deleteExternally(at: s.originalURL)
        w.currentAccount = accountB
        w.backupGeneration = UUID()
        let switched = await w.pool.reloadFrozenICloudSessions(
            expectedGeneration: 2, accountChanged: true, resolveTargetResult: { _ in .confirmedMissing }, isStillNormal: { true },
            makeFreshDocument: { _, url in w.makeFresh(url) })
        XCTAssertEqual(switched[s.id], .detachedReadOnly)
        XCTAssertEqual(s.currentText, "未存")
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<2000 where !condition() { await Task.yield() }
        XCTAssertTrue(condition(), "没有走到要等的那一步")
    }
}
