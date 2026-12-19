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
    private let copies = URL(fileURLWithPath: "/copies")

    @MainActor
    private final class World {
        let files: MemoryFileSystem

        init(files: MemoryFileSystem = MemoryFileSystem()) { self.files = files }

        lazy var pool = SessionPool<DocumentSessionCore>(workspace: files, files: files)

        func open(_ name: String, cloud: Bool = false, text: String = "原文\n") async throws -> DocumentSessionCore {
            let path = (cloud ? "iCloud:" : "") + name + ".md"
            let url = URL(fileURLWithPath: (cloud ? "/cloud/" : "/local/") + name + ".md")
            files.install(text, at: url)
            let session = try XCTUnwrap(pool.obtain(path: path, fileURL: url, reuse: { _ in }) {
                let doc = MemoryDocument(fileURL: url, files: self.files)
                return DocumentSessionCore(logicalPath: path, document: doc, files: self.files, clock: self.files.clock)
            })
            await session.waitForOpening()
            XCTAssertTrue(session.isLoaded)
            return session
        }
    }

    // 审查01：第一份副本仍在等协调，第二篇的自动保存时间已到。
    func testReviewTwoDirty() async throws {
        let w = World()
        let a = try await w.open("甲", cloud: true)
        let b = try await w.open("乙", cloud: true)
        let local = try await w.open("本地")
        local.applyExternalBatchReplacement("本地的输入")
        for draft in [a, b] { draft.applyExternalBatchReplacement(draft.logicalPath) }
        let barrier = w.files.suspendCoordination()
        let rescue = w.pool.beginICloudAccountTransition(oldRoot: URL(fileURLWithPath: "/cloud"))
        let fence = try XCTUnwrap(w.pool.iCloudAccountFence)
        XCTAssertTrue([a, b].allSatisfy { $0.isDetached && $0.backing.isWriteBlocked })
        XCTAssertFalse(local.isDetached)
        let task = try await barrier.start { await w.pool.forceCloseOrDiscard(rescue, keepingUnsavedCopiesIn: self.copies) }
        await w.files.clock.advance(by: 2400)
        XCTAssertEqual(w.files.text(at: local.fileURL), "本地的输入\n")
        XCTAssertFalse(a.isClosed || b.isClosed)
        barrier.release()
        let results = try await task.value
        XCTAssertEqual(results.map(\.path), [a.logicalPath, b.logicalPath].sorted())
        for draft in [a, b] {
            let result = try XCTUnwrap(results.first { $0.path == draft.logicalPath })
            let copy = copies.appendingPathComponent(try XCTUnwrap(result.copyName))
            XCTAssertEqual(w.files.text(at: copy), draft.logicalPath + "\n")
            XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
            XCTAssertNil(w.pool.session(id: draft.id))
        }
        _ = w.pool.beginICloudAccountTransition(oldRoot: nil)
        w.pool.finishICloudAccountTransition(fence)
        XCTAssertTrue(w.pool.isBusy(a.logicalPath))
    }

    // 审查02：最后一个窗口消失，另存失败仍能找回原稿。另一个窗口在显示它时不抢救。
    func testReviewUnregister() async throws {
        let w = World()
        let draft = try await w.open("甲", cloud: true)
        draft.applyExternalBatchReplacement("留住我")
        w.pool.detachUnsavedSessions([draft.id], because: .iCloudUnavailable)
        var visible = true
        func recover() async -> Bool {
            await w.pool.recoverDraftAfterDisconnect(draft.id, into: copies, isShowing: { visible }, didSave: { _ in })
        }
        let skipped = await recover()
        XCTAssertFalse(skipped)
        XCTAssertTrue(w.files.copies.isEmpty)
        visible = false
        w.files.writeFailure = .noSpace
        let needsWindow = await recover()
        XCTAssertTrue(needsWindow)
        XCTAssertTrue(w.pool.detachedDraftNeedingCopy(draft.id) === draft)
        w.files.writeFailure = nil
        let restored = await recover()
        XCTAssertFalse(restored)
        XCTAssertNil(w.pool.detachedDraftNeedingCopy(draft.id))
        XCTAssertEqual(w.files.text(at: try XCTUnwrap(w.files.copies.first)), "留住我\n")
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
        await w.pool.closeUnusedSession(draft.id, isStillUnused: { _ in true })
        XCTAssertNil(w.pool.session(id: draft.id))
    }

    // 审查03：保存甲时，乙从另一窗口的最后引用变成这批要处理的冲突稿。
    func testReviewBatchConflict() async throws {
        let w = World()
        let a = try await w.open("A")
        let b = try await w.open("B")
        a.applyExternalBatchReplacement("修改")
        var referenced: Set<SessionID> = [b.id]
        func next() -> DocumentSessionCore? {
            w.pool.nextToFlush([a.id, b.id], referencedOutside: { referenced.contains($0) })
        }
        XCTAssertTrue(next() === a)
        let barrier = w.files.suspendCoordination()
        let task = try await barrier.start { await a.flushSaveIfNeeded() }
        b.hasExternalConflict = true
        XCTAssertNil(w.pool.nextToFlush([b.id], referencedOutside: { referenced.contains($0) }))
        referenced.removeAll()
        barrier.release()
        let saved = try await task.value
        XCTAssertTrue(saved)
        XCTAssertTrue(next() === b)
        let canLeave = await b.flushSaveIfNeeded()
        XCTAssertFalse(canLeave)
        XCTAssertEqual(b.unsavedCloseReason, .conflict(hasLocalChanges: false))
        XCTAssertFalse(b.isClosed)
    }

    // 审查04：在旧页补救框停留期间，乙搬到了甲的原路径。
    func testReviewReusingMovedPath() async throws {
        let w = World()
        let old = try await w.open("甲")
        let incoming = try await w.open("乙", text: "乙\n")
        let previous = old.fileURL
        let outside = URL(fileURLWithPath: "/outside/甲.md")
        old.applyExternalBatchReplacement("甲的改动")
        old.onDidMoveExternally = { [weak old] _ in old?.markDeletedRemotely() }
        try await w.files.move(from: previous, to: outside)
        await w.files.clock.advance(by: 0)
        XCTAssertNil(w.pool.existingSession(for: old.logicalPath))
        let revision = old.mutationRevision
        incoming.onDidMoveExternally = { [weak incoming, weak w] move in
            _ = w?.pool.migrateActiveSession(id: move.sessionID, to: "甲.md")
            incoming?.finishExternalMove()
        }
        try await w.files.move(from: incoming.fileURL, to: previous)
        await w.files.clock.advance(by: 0)
        XCTAssertTrue(w.pool.existingSession(for: "甲.md") === incoming)
        XCTAssertTrue(w.pool.session(id: old.id) === old)
        let retry = await w.pool.settleRemedy(
            old, revision: revision, reason: .deletedRemotely, keepCopy: true,
            stillRequested: { true }, saveCopy: { await old.saveCopyOfCurrentText(into: self.copies) != nil },
            referencedOutside: { false }, willDiscard: {}
        )
        XCTAssertTrue(retry)
        XCTAssertTrue(old.isClosed)
        XCTAssertTrue(w.pool.existingSession(for: "甲.md") === incoming)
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
        await w.files.clock.advance(by: 1999)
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
                excludingContents: ["保留"], extraDiskData: Data("原文\n".utf8),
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
        var seen: [UInt64] = []
        draft.onDidMoveExternally = { seen.append($0.sequence) }
        w.files.deliveryDelays = [[20, 40], [10]]
        try await w.files.move(from: draft.fileURL, to: middle)
        try await w.files.move(from: middle, to: final)
        await w.files.clock.advance(by: 10)
        draft.backing.confirmMove(1)
        XCTAssertTrue(draft.backing.isWriteBlocked)
        await w.files.clock.advance(by: 50)
        XCTAssertEqual(seen, [2])
        XCTAssertEqual(draft.pendingExternalMove?.newURL, final)
        XCTAssertTrue(w.pool.migrateActiveSession(id: draft.id, to: "丙.md"))
        draft.finishExternalMove()
        XCTAssertFalse(draft.backing.isWriteBlocked)
        XCTAssertTrue(w.pool.existingSession(for: "丙.md") === draft)
    }

    func testUnreadableReloadKeepsEditorAndRechecksConflict() async throws {
        let w = World()
        let draft = try await w.open("原稿")
        draft.userEdited("输入") {}
        w.files.install("外部修改", at: draft.fileURL)
        w.files.readFailure = .permissionDenied
        await draft.checkExternalModification()
        XCTAssertEqual(draft.currentText, "输入")
        XCTAssertTrue(draft.hasUnsavedChanges)
        w.files.readFailure = nil
        await draft.checkExternalModification()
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
        let device = FakeDevice(name: "手机", server: old, identity: archivedIdentity(old.name),
                                limits: .init(), localLimit: 1024)
        device.defaults.set(true, forKey: PreferencesSyncEngine.syncEnabledDefaultsKey)
        device.kvs.download()
        device.launch()
        let w = World(files: device.files)
        let draft = try await w.open("旧稿", cloud: true)
        draft.applyExternalBatchReplacement("旧账号的输入")
        device.identity = archivedIdentity(new.name)
        device.engine.identityDidChange()
        let rescue = w.pool.beginICloudAccountTransition(oldRoot: nil)
        device.kvs.switchAccount(to: new)
        device.kvs.download()
        let timer = device.files.clock.schedule(afterMilliseconds: 2100) {
            device.engine.handleExternalChange(.accountChange)
            device.kvs.upload()
        }
        defer { timer.cancel() }
        await w.files.clock.advance(by: 2300)
        _ = await w.pool.forceCloseOrDiscard(rescue, keepingUnsavedCopiesIn: copies)
        XCTAssertEqual(new.favoritePaths, ["新稿.md"])
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
        XCTAssertEqual(w.files.text(at: try XCTUnwrap(w.files.copies.first)), "旧账号的输入\n")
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
                    draft.markDeletedRemotely()
                    detached = true
                case 8:
                    trace.record(prefix + "检查最后引用")
                    let next = w.pool.nextToFlush([draft.id]) { _ in visible[1 - window] }
                    let expected = dirty && !(detached && copied == editor) && !visible[1 - window]
                    if (next === draft) != expected { violation = "关页漏查或误拦最后引用" }
                default:
                    trace.record(prefix + "注销并检查是否需要恢复")
                    visible[window] = false
                    let needsCopy = detached && dirty && copied != editor && !visible.contains(true)
                    let needsWindow = await w.pool.recoverDraftAfterDisconnect(
                        draft.id, into: copies, isShowing: { visible.contains(true) }, didSave: { _ in }
                    )
                    if needsCopy && fault == nil { copied = editor }
                    if needsWindow != (needsCopy && fault != nil) { violation = "注销丢失恢复入口" }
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
    func testParentOperationTracksBothEndsOfMove() async throws {
        let w = World()
        let draft = try await w.open("原目录/甲")
        let target = URL(fileURLWithPath: "/local/新目录/乙.md")
        draft.hasExternalConflict = true
        w.files.deliveryDelays = [[100]]
        try await w.files.move(from: draft.fileURL, to: target)
        for path in ["原目录", "新目录", "新目录/乙.md"] {
            do {
                try await w.pool.withClosedDocuments(at: [path]) { XCTFail("不能动正在迁移的冲突稿") }
                XCTFail("应被冲突挡住")
            } catch let blocked as FileOperationBlocked {
                XCTAssertEqual(blocked.blockedBy?.sessionID, draft.id)
                XCTAssertEqual(blocked.blockedBy?.reason, .conflict(hasLocalChanges: false))
            }
            XCTAssertFalse(w.pool.isBusy(path))
        }
        XCTAssertTrue(w.pool.existingSession(for: "新目录/乙.md") === draft)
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
        XCTAssertEqual(draft.detachment, .deletedRemotely)
        XCTAssertEqual(draft.currentText, "三")
        XCTAssertTrue(draft.hasUnkeptChanges)
    }
}
