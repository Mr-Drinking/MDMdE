// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 外部文件夹在列表里换了名字，里面开着的会话怎么跟（`SessionPool.externalFoldersDidChange`）。
/// 换名有三种来历：在外面改了名再选一次、重新授权选了改过名的文件夹、前面的同名文件夹移除后顺移。
/// 名字和地址在这里分开记，哪个变、什么时候变由用例定；窗口和挂载表的接线在 App 的 `ExternalFolderRenameTests`。
@available(macOS 14, iOS 17, *)
@MainActor
final class WorkspaceRenameTests: XCTestCase {
    @MainActor
    private final class World {
        let clock = ManualSessionClock()
        let files: MemoryFileSystem
        let mounts: MemoryFolders
        let pool: SessionPool<DocumentSessionCore>
        /// 地址上现在是哪个文件（同一地址先后是两个文件时，备份靠它分辨）。
        var fileIDs: [URL: String] = [:]

        init(_ roots: [WorkspacePath: String], backups: SessionBackups? = nil) {
            files = MemoryFileSystem(clock: clock)
            mounts = MemoryFolders(files: files)
            mounts.roots = roots
            pool = SessionPool(
                workspace: mounts, files: files, backups: backups, fileChanges: FileChangeChannel()
            )
            pool.isWorkspaceInaccessible = { [mounts] in mounts.isInaccessible($0) }
        }

        func open(_ path: WorkspacePath, text: String = "原文\n") async throws -> DocumentSessionCore {
            let url = try XCTUnwrap(mounts.candidateFileAddress(for: path))
            if !files.fileExists(at: url) { files.install(text, at: url) }
            let session = try obtain(path)
            await session.waitForOpening()
            XCTAssertTrue(session.isLoaded)
            return session
        }

        func obtain(_ path: WorkspacePath) throws -> DocumentSessionCore {
            let url = try XCTUnwrap(mounts.candidateFileAddress(for: path))
            return try XCTUnwrap(pool.obtain(path: path, fileURL: url, reuse: { _ in }) {
                DocumentSessionCore(
                    logicalPath: path, document: MemoryDocument(fileURL: url, files: files), files: files, clock: clock, onFilesChanged: {}
                )
            })
        }

        /// 在外面给文件夹改名：里面的文件都换了地址，列表还不知道。
        func moveFolder(_ old: String, to new: String) async throws {
            for url in files.allURLs(under: URL(fileURLWithPath: old)).sorted(by: { $0.path < $1.path }) {
                try await files.move(from: url, to: URL(fileURLWithPath: new + url.path.dropFirst(old.count)))
            }
        }

        /// 同上，但是没有一篇收到通知。
        func moveFolderSilently(_ old: String, to new: String) {
            for url in files.allURLs(under: URL(fileURLWithPath: old)) {
                guard let text = files.text(at: url) else { continue }
                files.removeSilently(at: url)
                files.install(text, at: URL(fileURLWithPath: new + url.path.dropFirst(old.count)))
            }
        }

        /// 列表换名，会话跟着换。
        func rename(_ mappings: [WorkspacePath: WorkspacePath]) {
            let roots = mounts.roots
            for old in mappings.keys { mounts.roots[old] = nil }
            for (old, new) in mappings { mounts.roots[new] = roots[old] }
            pool.externalFoldersDidChange(renamed: mappings)
        }

        /// 列表和索引换上新的一份，名字一个没变。`address`：这个文件夹现在在哪，空的是等重新授权。
        func relist(_ folder: WorkspacePath, at address: String?) {
            mounts.roots[folder] = address
            pool.externalFoldersDidChange()
            pool.retryRemovalChecks()
        }
    }

    // MARK: - 没移动过的文稿

    func testOpenDocumentKeepsSavingUnderTheNewName() async throws {
        let w = World(["External://资料": "/外/一", "External://资料 2": "/外/二"])
        let doc = try await w.open("External://资料 2/稿.md")
        doc.applyExternalBatchReplacement("没存的字\n")
        w.mounts.roots["External://资料"] = nil
        w.rename(["External://资料 2": "External://资料"])
        XCTAssertEqual(doc.logicalPath, "External://资料/稿.md")
        XCTAssertTrue(w.pool.existingSession(for: "External://资料/稿.md") === doc)
        XCTAssertNil(w.pool.existingSession(for: "External://资料 2/稿.md"))
        let saved = await doc.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(w.files.text(at: URL(fileURLWithPath: "/外/二/稿.md")), "没存的字\n")
    }

    /// 顺移的那一小会儿列表里查不到旧名字，正好在核对原件（别处刚原子替换过）的会停住。换好名字马上接着核对，不等下一次巡检。
    func testCheckPausedByTheRenameContinuesRightAfter() async throws {
        let w = World(["External://资料 2": "/外/二"])
        let doc = try await w.open("External://资料 2/稿.md")
        let url = doc.fileURL
        w.mounts.roots = ["External://资料": "/外/二"]
        try w.files.deleteExternally(at: url)
        w.files.install("别处存的\n", at: url)
        await w.clock.advance(by: 110)
        XCTAssertTrue(doc.isCheckingExternalRemoval, "旧名字查不到，先停着")
        w.pool.externalFoldersDidChange(renamed: ["External://资料 2": "External://资料"])
        w.pool.retryRemovalChecks()
        XCTAssertFalse(doc.isCheckingExternalRemoval)
        XCTAssertFalse(doc.backing.isWriteBlocked)
        for _ in 0..<200 where doc.currentText != "别处存的\n" { await Task.yield() }
        XCTAssertEqual(doc.currentText, "别处存的\n", "接着读进别处存的内容")
        XCTAssertFalse(doc.isDetached)
    }

    /// 盘拔着的时候，前面的同名文件夹移除、名字顺移。页面照常留着核对，盘插回来接着存，不能当成原件没了。
    func testRenamingWhileTheDiskIsUnpluggedKeepsThePageAttached() async throws {
        let w = World(["External://资料": "/本机/资料", "External://资料 2": "/外接盘/资料"])
        let doc = try await w.open("External://资料 2/稿.md")
        doc.applyExternalBatchReplacement("没存的字\n")
        w.mounts.unplugged = ["/外接盘/资料"]
        doc.scheduleExternalAbsenceVerification()
        await w.clock.advance(by: 110)
        XCTAssertTrue(doc.isCheckingExternalRemoval)
        w.mounts.roots["External://资料"] = nil
        w.rename(["External://资料 2": "External://资料"])
        await w.clock.advance(by: 110)
        XCTAssertFalse(doc.isDetached)
        XCTAssertTrue(doc.canEdit)
        w.mounts.unplugged = []
        w.pool.retryRemovalChecks()
        let isSaved = await doc.flushSaveIfNeeded()
        XCTAssertTrue(isSaved)
        XCTAssertEqual(w.files.text(at: URL(fileURLWithPath: "/外接盘/资料/稿.md")), "没存的字\n")
    }

    /// 换名时索引里没有这一篇，也没收到删除通知：核对一次，真没了的才断开。
    func testDocumentMissingFromTheIndexIsCheckedAfterRenaming() async throws {
        let w = World(["External://资料 2": "/外/二"])
        let doc = try await w.open("External://资料 2/稿.md")
        _ = try await w.open("External://资料 2/别的.md")
        w.files.removeSilently(at: doc.fileURL)
        w.rename(["External://资料 2": "External://资料"])
        XCTAssertFalse(doc.isDetached)
        await w.clock.advance(by: 110)
        XCTAssertTrue(doc.isDetached)
    }

    /// 新名字下面已经有别的会话连着同一个原件：只留一份能写的，后来的断开，字还在。
    func testNameAlreadyTakenKeepsOneWriter() async throws {
        let w = World(["External://资料 2": "/外/二"])
        let old = try await w.open("External://资料 2/稿.md")
        old.applyExternalBatchReplacement("没存的字\n")
        w.mounts.roots = ["External://资料": "/外/二"]
        let fresh = try await w.open("External://资料/稿.md")
        w.pool.externalFoldersDidChange(renamed: ["External://资料 2": "External://资料"])
        XCTAssertTrue(w.pool.existingSession(for: "External://资料/稿.md") === fresh)
        XCTAssertTrue(old.isDetached)
        let isSaved = await old.flushSaveIfNeeded()
        XCTAssertFalse(isSaved)
        XCTAssertEqual(old.currentText, "没存的字\n")
        XCTAssertEqual(w.files.text(at: fresh.fileURL), "原文\n")
    }

    /// 前一个文件夹里有一篇已经选了放弃、系统文稿还没关完，仍占着旧名字。后一个顶上来，它里面好好的页不该断开。
    func testClosedSessionStillHoldingTheNameDoesNotCutOffTheNextFolder() async throws {
        let w = World(["External://资料": "/外/一/资料", "External://资料 2": "/外/二/资料"])
        let first = try await w.open("External://资料/稿.md", text: "一的稿\n")
        let second = try await w.open("External://资料 2/稿.md", text: "二的稿\n")
        first.applyExternalBatchReplacement("一没存的字\n")
        w.files.holdCoordination()
        let save = Task { _ = await first.flushSaveIfNeeded() }
        for _ in 0..<50 where w.files.heldCount == 0 { await Task.yield() }
        XCTAssertEqual(w.files.heldCount, 1)
        XCTAssertTrue(w.pool.discardNow(id: first.id, revision: first.mutationRevision, text: first.currentText) {})
        XCTAssertTrue(first.isClosed)
        w.mounts.roots["External://资料"] = "/外/一/资料新"
        w.rename(["External://资料": "External://资料新", "External://资料 2": "External://资料"])
        XCTAssertFalse(second.isDetached)
        XCTAssertTrue(w.pool.existingSession(for: "External://资料/稿.md") === second)
        w.files.releaseCoordination()
        await save.value
        for _ in 0..<50 { await Task.yield() }
        XCTAssertFalse(second.isDetached)
        XCTAssertTrue(second.canEdit)
    }

    /// 冲突还没处理就换了名：还在冲突里，照样两边都能选。
    func testConflictSurvivesRenaming() async throws {
        let w = World(["External://资料 2": "/外/二"])
        let doc = try await w.open("External://资料 2/稿.md")
        doc.applyExternalBatchReplacement("本机\n")
        w.files.writeExternally("别处\n", at: doc.fileURL)
        await w.clock.advance(by: 10)
        for _ in 0..<50 where !doc.hasExternalConflict { await Task.yield() }
        XCTAssertTrue(doc.hasExternalConflict)
        w.rename(["External://资料 2": "External://资料"])
        XCTAssertTrue(doc.hasExternalConflict)
        XCTAssertTrue(doc.canStartConflictResolution)
        XCTAssertTrue(w.pool.existingSession(for: "External://资料/稿.md") === doc)
    }

    /// 重开后恢复没存的稿，原件还没打开完就换了名：恢复完以后，备份里也是新名字。
    func testRecoveryInProgressWritesTheNewNameToItsBackup() async throws {
        let disk = MemoryBackups(), backups = SessionBackups(storage: disk)
        let w = World(["External://资料 2": "/外/二"], backups: backups)
        w.pool.backupOrigin = { _, url in BackupOrigin(url: url, fileID: url.path) }
        let url = URL(fileURLWithPath: "/外/二/稿.md")
        w.files.install("别处改过的\n", at: url)
        let draft = SessionBackup(
            id: UUID(), revision: 3, text: "没存的字\n", logicalPath: "External://资料 2/稿.md",
            origin: BackupOrigin(url: url, fileID: url.path), fingerprint: SessionBackup.digest(Data("原文\n".utf8)),
            legacyEncoding: nil, detached: false, tabIDs: []
        )
        disk.drafts[draft.id] = draft
        w.files.holdCoordination()
        let doc = try XCTUnwrap(w.pool.restore(draft, at: url) {
            DocumentSessionCore(
                id: draft.id, logicalPath: draft.logicalPath, document: MemoryDocument(fileURL: url, files: w.files), files: w.files, clock: w.clock
            )
        })
        for _ in 0..<50 where w.files.heldCount == 0 { await Task.yield() }
        w.rename(["External://资料 2": "External://资料"])
        w.files.releaseCoordination()
        await doc.waitForOpening()
        XCTAssertEqual(doc.currentText, "没存的字\n")
        XCTAssertTrue(doc.hasExternalConflict)
        await backups.drain()
        XCTAssertEqual(disk.drafts[draft.id]?.logicalPath, "External://资料/稿.md")
    }

    /// 移除、改名要先等里面的稿存完。等的时候名字顺移，「资料 2」成了另一个文件夹：不能做到它头上。
    func testOperationDoesNotLandOnTheFolderThatTookTheName() async throws {
        let w = World(["External://资料": "/外/一/资料", "External://资料 2": "/外/二/资料", "External://资料 3": "/外/三/资料"])
        let doc = try await w.open("External://资料 2/稿.md")
        w.files.install("三的稿\n", at: URL(fileURLWithPath: "/外/三/资料/稿.md"))
        doc.applyExternalBatchReplacement("二没存的字\n")
        w.files.holdCoordination()
        let operation = Task { () -> Result<Void, any Error> in
            do {
                try await w.pool.withClosedDocuments(at: ["External://资料 2"]) { XCTFail("做到了\(w.mounts.roots["External://资料 2"] ?? "")") }
                return .success(())
            } catch { return .failure(error) }
        }
        for _ in 0..<50 where w.files.heldCount == 0 { await Task.yield() }
        w.rename(["External://资料": "External://资料新", "External://资料 2": "External://资料", "External://资料 3": "External://资料 2"])
        w.files.releaseCoordination()
        guard case .failure(FileOperationBlocked.changed) = await operation.value else { return XCTFail("该报位置变了") }
        XCTAssertEqual(w.files.text(at: URL(fileURLWithPath: "/外/二/资料/稿.md")), "二没存的字\n", "稿照样存进自己的文件夹")
        // 按新名字再来一次，照常能做
        let isDone = try await w.pool.withClosedDocuments(at: ["External://资料"]) { true }
        XCTAssertTrue(isDone)
    }

    // MARK: - 在外面移走的文稿

    /// 文件夹在外面改了名：原址不可访问，核对没有结论。重选以后马上断开，给出新位置，不留一份锁着又没有横幅的页；
    /// 从列表打开的是新的一份，能写。
    func testMovedDocumentIsDetachedAtOnceAndLeavesThePathFree() async throws {
        let w = World(["External://资料": "/外/资料"])
        let old = try await w.open("External://资料/稿.md")
        old.applyExternalBatchReplacement("没存的字\n")
        try await w.moveFolder("/外/资料", to: "/外/资料新")
        await w.clock.advance(by: 110)
        XCTAssertTrue(old.isPendingExternalMoveDetach, "原址不可访问，还没有结论")
        w.mounts.roots["External://资料"] = "/外/资料新"
        w.rename(["External://资料": "External://资料新"])
        XCTAssertTrue(old.isDetached)
        XCTAssertEqual(old.movedToURL, URL(fileURLWithPath: "/外/资料新/稿.md"))
        XCTAssertEqual(old.logicalPath, "External://资料新/稿.md")
        XCTAssertEqual(old.currentText, "没存的字\n")
        XCTAssertNil(w.pool.existingSession(for: "External://资料新/稿.md"), "旧页不占新名字")
        let fresh = try await w.open("External://资料新/稿.md")
        XCTAssertFalse(fresh === old)
        XCTAssertTrue(fresh.canEdit)
        XCTAssertEqual(fresh.currentText, "原文\n")
    }

    /// 移动通知还排着队，没处理就换名了：照样认得出已经移走。
    func testMoveStillInTheQueueIsNoticedBeforeRenaming() async throws {
        let w = World(["External://资料": "/外/资料"])
        let old = try await w.open("External://资料/稿.md")
        w.files.deliveryDelays = [[5000]]
        try await w.moveFolder("/外/资料", to: "/外/资料新")
        XCTAssertFalse(old.isPendingExternalMoveDetach)
        w.mounts.roots["External://资料"] = "/外/资料新"
        w.rename(["External://资料": "External://资料新"])
        XCTAssertTrue(old.isDetached)
        XCTAssertEqual(old.movedToURL, URL(fileURLWithPath: "/外/资料新/稿.md"))
        await w.clock.advance(by: 6000)
        XCTAssertEqual(old.movedToURL, URL(fileURLWithPath: "/外/资料新/稿.md"), "晚到的通知不改结论")
    }

    /// 系统已经锁了写盘、移动通知还没落定，正好换名：不占新名字，不然从列表打开的也写不了。
    func testLockedSessionDoesNotTakeTheNewName() async throws {
        let w = World(["External://资料 2": "/外/二"])
        let doc = try await w.open("External://资料 2/稿.md")
        doc.backing.lockWritesPermanently()
        w.rename(["External://资料 2": "External://资料"])
        XCTAssertTrue(doc.isDetached)
        XCTAssertNil(w.pool.existingSession(for: "External://资料/稿.md"))
    }

    /// 还没收到移动通知，换名时地址已经对不上：旧会话不登记到新名字下面，从列表打开的是能写的新一份。
    func testMoveNotNoticedYetDoesNotTakeTheNewName() async throws {
        let w = World(["External://资料": "/外/资料"])
        let old = try await w.open("External://资料/稿.md")
        old.applyExternalBatchReplacement("没存的字\n")
        w.files.removeSilently(at: old.fileURL)
        w.files.install("原文\n", at: URL(fileURLWithPath: "/外/资料新/稿.md"))
        w.mounts.roots["External://资料"] = "/外/资料新"
        w.rename(["External://资料": "External://资料新"])
        XCTAssertTrue(old.isDetached)
        XCTAssertEqual(old.currentText, "没存的字\n")
        let fresh = try await w.open("External://资料新/稿.md")
        XCTAssertFalse(fresh === old)
        XCTAssertTrue(fresh.canEdit)
    }

    /// 上面那种，移动通知晚到：说的正是新名字下面的那个地方，就补上新位置；说的是别处（后来占用旧名的另一个文件移走了），不补。
    func testLateMoveNoticeAddsTheNewLocation() async throws {
        for place in ["/外/资料新/稿.md", "/外/别处/稿.md"] {
            let w = World(["External://资料": "/外/资料"])
            let old = try await w.open("External://资料/稿.md")
            old.applyExternalBatchReplacement("没存的字\n")
            let before = old.fileURL, target = URL(fileURLWithPath: place)
            w.files.removeSilently(at: before)
            w.files.install("原文\n", at: URL(fileURLWithPath: "/外/资料新/稿.md"))
            w.mounts.roots["External://资料"] = "/外/资料新"
            w.rename(["External://资料": "External://资料新"])
            XCTAssertTrue(old.isDetached)
            XCTAssertNil(old.movedToURL)
            for observer in w.files.moveObservers { observer(before, target) }
            await w.clock.advance(by: 110)
            XCTAssertEqual(old.movedToURL, place.contains("资料新") ? target : nil)
            XCTAssertEqual(old.detachment, .deletedRemotely)
            XCTAssertEqual(old.currentText, "没存的字\n")
        }
    }

    /// 没打开成功过的页（打不开的、还停在打开上的）里面什么都没有：地址变了就放掉，再取是新的一份，打得开。
    func testPageThatNeverOpenedStartsOver() async throws {
        for isStuck in [false, true] {
            let w = World(["External://资料": "/外/资料"])
            let before = URL(fileURLWithPath: "/外/资料/稿.md")
            if isStuck {
                w.files.install("原文\n", at: before)
                w.files.holdCoordination()
            }
            let old = try w.obtain("External://资料/稿.md")
            if isStuck {
                for _ in 0..<100 where w.files.heldCount == 0 { await Task.yield() }
                XCTAssertEqual(w.files.heldCount, 1)
                w.files.removeSilently(at: before)
            } else {
                await old.waitForOpening()
                XCTAssertNotNil(old.loadError)
            }
            w.files.install("原文\n", at: URL(fileURLWithPath: "/外/资料新/稿.md"))
            w.mounts.roots["External://资料"] = "/外/资料新"
            w.rename(["External://资料": "External://资料新"])
            XCTAssertNil(w.pool.session(id: old.id))
            let fresh = try w.obtain("External://资料新/稿.md")
            XCTAssertFalse(fresh === old)
            w.files.releaseCoordination()
            await fresh.waitForOpening()
            XCTAssertTrue(fresh.isLoaded)
            XCTAssertTrue(fresh.canEdit)
        }
    }

    /// 只换名字、地址没变的，没打开成功的页留着原来的会话，文件回来以后重试照样打得开。
    func testFailedPageKeepsItsSessionWhenOnlyTheNameChanges() async throws {
        let w = World(["External://资料 2": "/外/二"])
        let doc = try w.obtain("External://资料 2/稿.md")
        await doc.waitForOpening()
        XCTAssertNotNil(doc.loadError)
        w.rename(["External://资料 2": "External://资料"])
        XCTAssertTrue(w.pool.session(id: doc.id) === doc)
        w.files.install("原文\n", at: doc.fileURL)
        await doc.retryOpening()?.value
        XCTAssertTrue(doc.isLoaded)
        XCTAssertEqual(doc.logicalPath, "External://资料/稿.md")
    }

    /// 移除文件夹时里面有一页还停在打开上：没有要存的，不等它。
    func testFolderCanBeRemovedWhileAPageIsStillOpening() async throws {
        let w = World(["External://资料": "/外/资料"])
        w.files.install("原文\n", at: URL(fileURLWithPath: "/外/资料/稿.md"))
        w.files.holdCoordination()
        let doc = try w.obtain("External://资料/稿.md")
        for _ in 0..<100 where w.files.heldCount == 0 { await Task.yield() }
        var isRemoved = false
        let removing = Task { try await w.pool.withClosedDocuments(at: ["External://资料"]) { isRemoved = true } }
        for _ in 0..<300 where !isRemoved { await Task.yield() }
        XCTAssertTrue(isRemoved)
        XCTAssertTrue(doc.isClosed)
        w.files.releaseCoordination()
        try await removing.value
        for _ in 0..<300 where !doc.backing.isOriginalClosed { await Task.yield() }
        XCTAssertTrue(doc.backing.isOriginalClosed, "打开晚回来的，也要关上")
    }

    /// 移走以后又删掉了：断开，但没有新位置可开。
    func testMovedThenDeletedOffersNoNewLocation() async throws {
        let w = World(["External://资料": "/外/资料"])
        let old = try await w.open("External://资料/稿.md")
        try await w.moveFolder("/外/资料", to: "/外/资料新")
        await w.clock.advance(by: 10)
        try w.files.deleteExternally(at: URL(fileURLWithPath: "/外/资料新/稿.md"))
        await w.clock.advance(by: 110)
        w.files.install("还有一篇\n", at: URL(fileURLWithPath: "/外/资料新/别的.md"))
        w.mounts.roots["External://资料"] = "/外/资料新"
        w.rename(["External://资料": "External://资料新"])
        XCTAssertTrue(old.isDetached)
        XCTAssertNil(old.movedToURL)
    }

    /// 两个同名文件夹，前一个改名重选，后一个顶上它的名字。前一个的旧页跟着自己的文件夹走，不能变成后一个的文稿，也不挡它。
    func testOldPageStaysWithItsOwnFolderWhenAnotherTakesTheName() async throws {
        let w = World(["External://资料": "/外/一/资料", "External://资料 2": "/外/二/资料"])
        let first = try await w.open("External://资料/稿.md", text: "一的稿\n")
        let second = try await w.open("External://资料 2/稿.md", text: "二的稿\n")
        first.applyExternalBatchReplacement("一没存的字\n")
        try await w.moveFolder("/外/一/资料", to: "/外/一/资料新")
        await w.clock.advance(by: 110)
        w.mounts.roots["External://资料"] = "/外/一/资料新"
        w.rename(["External://资料": "External://资料新", "External://资料 2": "External://资料"])
        XCTAssertEqual(first.logicalPath, "External://资料新/稿.md")
        XCTAssertTrue(first.isDetached)
        XCTAssertTrue(w.pool.existingSession(for: "External://资料/稿.md") === second)
        XCTAssertTrue(second.canEdit)
        // 「资料」现在是后一个：改名、移除它，只看它自己的文稿
        let closed = try await w.pool.withClosedDocuments(at: ["External://资料"]) { second.isClosed }
        XCTAssertTrue(closed)
        XCTAssertEqual(first.currentText, "一没存的字\n")
    }

    /// 早就断开的旧页也跟着换名字，断开的原因和正文不变。
    func testAlreadyDetachedPageFollowsTheName() async throws {
        let w = World(["External://资料": "/外/资料"])
        let old = try await w.open("External://资料/稿.md")
        _ = try await w.open("External://资料/别的.md")
        old.applyExternalBatchReplacement("没存的字\n")
        try await w.files.move(from: old.fileURL, to: URL(fileURLWithPath: "/外/资料/子/稿.md"))
        await w.clock.advance(by: 110)
        XCTAssertTrue(old.isDetached)
        w.rename(["External://资料": "External://文集"])
        XCTAssertEqual(old.logicalPath, "External://文集/稿.md")
        XCTAssertEqual(old.movedToURL, URL(fileURLWithPath: "/外/资料/子/稿.md"))
        XCTAssertEqual(old.currentText, "没存的字\n")
    }

    /// 旧页换名字以后，备份里的名字跟着换，记着的原件不变：原址上后来有了别人的同名文件，也不能记成它。
    func testBackupOfAnOldPageKeepsItsOwnOriginal() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let backups = SessionBackups(storage: BackupDirectory(folder))
        let w = World(["External://资料": "/外/资料"], backups: backups)
        let origin = URL(fileURLWithPath: "/外/资料/稿.md")
        w.fileIDs[origin] = "原来的"
        w.pool.backupOrigin = { [unowned w] _, url in BackupOrigin(url: url, fileID: w.fileIDs[url]) }
        let old = try await w.open("External://资料/稿.md")
        old.applyExternalBatchReplacement("没存的字\n")
        try await w.moveFolder("/外/资料", to: "/外/资料新")
        await w.clock.advance(by: 110)
        w.files.install("别人的\n", at: origin)
        w.fileIDs[origin] = "别人的"
        w.mounts.roots["External://资料"] = "/外/资料新"
        w.rename(["External://资料": "External://资料新"])
        _ = await old.backUpNow()?.value
        let found = await backups.list()
        let draft = try XCTUnwrap(found.first { $0.id == old.id })
        XCTAssertEqual(draft.logicalPath, "External://资料新/稿.md")
        XCTAssertEqual(draft.text, "没存的字\n")
        XCTAssertEqual(draft.origin.url, origin)
        XCTAssertEqual(draft.origin.fileID, "原来的")
        XCTAssertTrue(draft.detached)
    }

    // MARK: - 名字没变，换了地址

    /// 重新授权时选了另一个同名的文件夹。开着的页连着的还是原来那个：马上断开，字留着，两边都不写；从列表打开的是新选的那个里的，能写。
    /// 没打开成功过的页里面什么都没有，放掉，再取就是新的。
    func testPickingAnotherFolderWithTheSameNameLetsGoOfTheOldPages() async throws {
        let w = World(["External://资料": "/外/一/资料"])
        let dirty = try await w.open("External://资料/稿.md", text: "一的稿\n"), clean = try await w.open("External://资料/净.md", text: "一的净\n")
        let failed = try w.obtain("External://资料/坏.md")
        await failed.waitForOpening()
        XCTAssertNotNil(failed.loadError)
        dirty.applyExternalBatchReplacement("一没存的字\n")
        for name in ["稿", "净", "坏"] { w.files.install("二的\(name)\n", at: URL(fileURLWithPath: "/外/二/资料/\(name).md")) }
        w.relist("External://资料", at: "/外/二/资料")
        for page in [dirty, clean] { XCTAssertTrue(page.isDetached, page.logicalPath.address) }
        XCTAssertNil(w.pool.session(id: failed.id))
        XCTAssertEqual(dirty.currentText, "一没存的字\n")
        XCTAssertEqual(clean.currentText, "一的净\n")
        let isSaved = await dirty.flushSaveIfNeeded()
        XCTAssertFalse(isSaved)
        XCTAssertEqual(w.files.writeLog, [])
        for name in ["稿", "净", "坏"] {
            let fresh = try w.obtain(WorkspacePath(.external, ["资料", "\(name).md"]))
            await fresh.waitForOpening()
            XCTAssertEqual(fresh.currentText, "二的\(name)\n")
            fresh.applyExternalBatchReplacement("二的新\(name)\n")
            let isSaved = await fresh.flushSaveIfNeeded()
            XCTAssertTrue(isSaved)
            XCTAssertEqual(w.files.text(at: URL(fileURLWithPath: "/外/二/资料/\(name).md")), "二的新\(name)\n")
        }
        XCTAssertEqual(w.files.text(at: URL(fileURLWithPath: "/外/一/资料/稿.md")), "一的稿\n")
    }

    /// 在外面整个挪了地方，按书签接了回来，名字不变，移动通知一直没到：旧页断开，不接着往老地方存。通知晚到，说的正是新地址的，补上新位置。
    func testFolderFoundElsewhereLetsGoOfTheOldPages() async throws {
        let w = World(["External://资料": "/外/资料"])
        let old = try await w.open("External://资料/稿.md")
        old.applyExternalBatchReplacement("没存的字\n")
        let before = old.fileURL, target = URL(fileURLWithPath: "/别处/资料/稿.md")
        w.files.removeSilently(at: before)
        w.files.install("原文\n", at: target)
        w.relist("External://资料", at: "/别处/资料")
        XCTAssertTrue(old.isDetached)
        XCTAssertNil(old.movedToURL)
        let fresh = try await w.open("External://资料/稿.md")
        XCTAssertFalse(fresh === old)
        XCTAssertTrue(fresh.canEdit)
        for observer in w.files.moveObservers { observer(before, target) }
        await w.clock.advance(by: 110)
        XCTAssertEqual(old.movedToURL, target)
        XCTAssertEqual(old.currentText, "没存的字\n")
        XCTAssertFalse(fresh.isDetached)
    }

    /// 文件夹挪走的时候原件的核对正停着（老地方什么都没有，没有结论）。接回来的地址变了，马上断开，不一直停在核对里。
    func testPageWaitingForItsFolderIsSettledWhenItComesBackElsewhere() async throws {
        let w = World(["External://资料": "/外/资料"])
        let old = try await w.open("External://资料/稿.md")
        old.applyExternalBatchReplacement("没存的字\n")
        w.files.removeSilently(at: old.fileURL)
        old.scheduleExternalAbsenceVerification()
        await w.clock.advance(by: 110)
        XCTAssertTrue(old.isCheckingExternalRemoval)
        w.files.install("原文\n", at: URL(fileURLWithPath: "/别处/资料/稿.md"))
        w.files.inaccessibleParentURLs = [URL(fileURLWithPath: "/外/资料")]
        w.relist("External://资料", at: "/别处/资料")
        XCTAssertTrue(old.isDetached)
        XCTAssertFalse(old.isCheckingExternalRemoval)
        XCTAssertEqual(old.currentText, "没存的字\n")
    }

    /// 原来的文件夹改了名，原址上换成了别的文件夹，这一行从此指着新来的，地址、名字都没变。
    /// 移动通知到了的：旧页给出新位置，从列表打开的是新来的那个里的。没到的：同一个地址换了文件，照原件被换过处理，不悄悄盖掉。
    func testAnotherFolderAtTheSameAddressIsNotOverwritten() async throws {
        for isNoticed in [true, false] {
            let w = World(["External://资料": "/外/资料"])
            let dirty = try await w.open("External://资料/稿.md"), clean = try await w.open("External://资料/净.md")
            dirty.applyExternalBatchReplacement("没存的字\n")
            if isNoticed {
                try await w.moveFolder("/外/资料", to: "/外/资料旧")
            } else {
                for page in [dirty, clean] {
                    w.files.removeSilently(at: page.fileURL)
                    w.files.install("原文\n", at: URL(fileURLWithPath: "/外/资料旧/" + page.fileURL.lastPathComponent))
                }
            }
            for name in ["稿", "净"] { w.files.install("新来的\(name)\n", at: URL(fileURLWithPath: "/外/资料/\(name).md")) }
            w.relist("External://资料", at: "/外/资料")
            await w.pool.checkExternalModifications().value
            await w.clock.advance(by: 110)
            XCTAssertEqual(dirty.currentText, "没存的字\n")
            XCTAssertEqual(w.files.writeLog, [])
            if isNoticed {
                for page in [dirty, clean] {
                    XCTAssertTrue(page.isDetached)
                    XCTAssertEqual(page.movedToURL, URL(fileURLWithPath: "/外/资料旧/" + page.originalURL.lastPathComponent))
                }
                let fresh = try w.obtain("External://资料/稿.md")
                await fresh.waitForOpening()
                XCTAssertEqual(fresh.currentText, "新来的稿\n")
                XCTAssertTrue(fresh.canEdit)
            } else {
                XCTAssertTrue(dirty.hasExternalConflict)
                XCTAssertEqual(clean.currentText, "新来的净\n")
                XCTAssertTrue(clean.canEdit)
            }
        }
    }

    /// 重开后正在恢复没存的稿，原件还没打开完，文件夹换了地址：字恢复出来，只读，不写进新地方那一篇，备份也还在。
    func testRecoveryInProgressStaysReadOnlyWhenTheFolderIsElsewhere() async throws {
        let disk = MemoryBackups(), backups = SessionBackups(storage: disk)
        let w = World(["External://资料": "/外/一/资料"], backups: backups)
        w.pool.backupOrigin = { _, url in BackupOrigin(url: url, fileID: url.path) }
        let url = URL(fileURLWithPath: "/外/一/资料/稿.md"), other = URL(fileURLWithPath: "/外/二/资料/稿.md")
        for address in [url, other] { w.files.install("原文\n", at: address) }
        let draft = SessionBackup(
            id: UUID(), revision: 3, text: "没存的字\n", logicalPath: "External://资料/稿.md",
            origin: BackupOrigin(url: url, fileID: url.path), fingerprint: SessionBackup.digest(Data("原文\n".utf8)),
            legacyEncoding: nil, detached: false, tabIDs: []
        )
        disk.drafts[draft.id] = draft
        w.files.holdCoordination()
        let doc = try XCTUnwrap(w.pool.restore(draft, at: url) {
            DocumentSessionCore(
                id: draft.id, logicalPath: draft.logicalPath, document: MemoryDocument(fileURL: url, files: w.files), files: w.files, clock: w.clock
            )
        })
        for _ in 0..<50 where w.files.heldCount == 0 { await Task.yield() }
        w.relist("External://资料", at: "/外/二/资料")
        w.files.releaseCoordination()
        await doc.waitForOpening()
        await w.clock.advance(by: 3000)
        XCTAssertEqual(doc.currentText, "没存的字\n")
        XCTAssertTrue(doc.isDetached)
        XCTAssertEqual(w.files.writeLog, [])
        await backups.drain()
        XCTAssertEqual(disk.drafts[draft.id]?.text, "没存的字\n")
        let fresh = try await w.open("External://资料/稿.md")
        XCTAssertFalse(fresh === doc)
        XCTAssertTrue(fresh.canEdit)
    }

    /// 等重新授权的没有地址，不算对不上：页面照旧留着，接回原来的地方，断开时打的字照常存进去。盘拔着的地址还在，也一样。
    func testFolderWithoutAnAddressKeepsItsPages() async throws {
        for isUnplugged in [true, false] {
            let w = World(["External://资料": "/外接盘/资料"])
            let page = try await w.open("External://资料/稿.md")
            w.mounts.unplugged = isUnplugged ? ["/外接盘/资料"] : []
            w.relist("External://资料", at: isUnplugged ? "/外接盘/资料" : nil)
            page.applyExternalBatchReplacement("断开时打的字\n")
            await w.clock.advance(by: 110)
            XCTAssertFalse(page.isDetached)
            XCTAssertTrue(page.canEdit)
            w.mounts.unplugged = []
            w.relist("External://资料", at: "/外接盘/资料")
            XCTAssertTrue(w.pool.existingSession(for: "External://资料/稿.md") === page)
            let isSaved = await page.flushSaveIfNeeded()
            XCTAssertTrue(isSaved)
            XCTAssertEqual(w.files.text(at: page.fileURL), "断开时打的字\n")
        }
    }

    /// 文件夹没动，只是里面的一篇挪了位置：照平常那样过100毫秒核对，给出新位置。正好换上新索引，也不抢先当成换了地址。
    func testMoveInsideTheFolderKeepsItsOwnCheck() async throws {
        let w = World(["External://资料": "/外/资料"])
        let page = try await w.open("External://资料/稿.md")
        let target = URL(fileURLWithPath: "/外/资料/子/稿.md")
        try await w.files.move(from: page.fileURL, to: target)
        w.relist("External://资料", at: "/外/资料")
        XCTAssertFalse(page.isDetached)
        await w.clock.advance(by: 110)
        XCTAssertTrue(page.isDetached)
        XCTAssertEqual(page.movedToURL, target)
    }

    // MARK: - 接回来，名字没变

    /// 文件夹在外面改了名、没有重选，动别的文件夹时顺带接了回来，名字还是原来的。里面移走的页马上断开、给出新位置，不等巡检。
    func testMovedDocumentIsSettledWhenItsFolderComesBackUnderTheSameName() async throws {
        let w = World(["External://资料": "/外/资料"])
        let old = try await w.open("External://资料/稿.md")
        try await w.moveFolder("/外/资料", to: "/外/资料新")
        await w.clock.advance(by: 110)
        w.pool.retryRemovalChecks()
        XCTAssertFalse(old.isDetached, "还访问不到，没有结论")
        w.mounts.roots["External://资料"] = "/外/资料新"
        w.pool.retryRemovalChecks()
        XCTAssertTrue(old.isDetached)
        XCTAssertEqual(old.movedToURL, URL(fileURLWithPath: "/外/资料新/稿.md"))
        XCTAssertEqual(old.logicalPath, "External://资料/稿.md")
    }

    // MARK: - 文件夹不在了

    /// 文件夹整个不见了（拔了盘、在别处删了），核对没有结论。没有要存的字的关得掉，没载入成的也算；
    /// 有的留着：核对期间才打的、正在冲突里的都算。
    func testOnlyPagesWithNothingToSaveCanBeClosedWhileTheFolderIsGone() async throws {
        let w = World(["External://资料": "/外/资料"])
        let clean = try await w.open("External://资料/净.md"), dirty = try await w.open("External://资料/稿.md")
        let late = try await w.open("External://资料/晚.md"), conflicted = try await w.open("External://资料/冲突.md")
        w.files.install("原文\n", at: URL(fileURLWithPath: "/外/资料/坏.md"))
        w.files.readFailure = .permissionDenied
        let failed = try w.obtain("External://资料/坏.md")
        await failed.waitForOpening()
        w.files.readFailure = nil
        XCTAssertFalse(failed.isLoaded)
        dirty.applyExternalBatchReplacement("没存的字\n")
        let pages = [clean, dirty, late, conflicted, failed]
        for doc in pages {
            w.files.removeSilently(at: doc.fileURL)
            doc.scheduleExternalAbsenceVerification()
        }
        await w.clock.advance(by: 110)
        for doc in pages { XCTAssertTrue(doc.isCheckingExternalRemoval, doc.logicalPath.address) }
        late.applyExternalBatchReplacement("核对时才打的字\n")
        conflicted.hasExternalConflict = true
        for doc in [clean, failed] {
            let isClosed = await doc.closeDocument()
            XCTAssertTrue(isClosed, "\(doc.logicalPath)没有什么会丢")
        }
        for (doc, text) in [(dirty, "没存的字\n"), (late, "核对时才打的字\n"), (conflicted, "原文\n")] {
            let isSaved = await doc.flushSaveIfNeeded(), isClosed = await doc.closeDocument()
            XCTAssertFalse(isSaved || isClosed, doc.logicalPath.address)
            XCTAssertEqual(doc.currentText, text)
        }
        XCTAssertTrue(w.files.writeLog.isEmpty, "核对期间不往原址写")
    }

    // MARK: - 随机序列

    /// 三个文件夹里各有一篇同名文稿。随机地在外面改名、挪地方、原址上又来一个同名文件夹、重选、按书签接回来（名字不变）、移除后顺移、
    /// 从列表重新打开、打字、保存、过一会儿，检查：会话始终叫自己那个文件夹现在的名字；占着路径的是最新那一份，打开了一定能写、是自己的内容；
    /// 一个文件夹里不会有两份能写的；写盘只写自己那个文件夹；换完名字没有锁着又没断开的页，换了地址没有还连着老地方的页。
    /// 重放：`MDMDE_WORKSPACE_RENAME_SEED`，加量：`MDMDE_WORKSPACE_RENAME_SEQUENCES`。
    func testRandomRenames() async throws {
        for seed in SequenceRun.seeds("WORKSPACE_RENAME") {
            var random = SeededGenerator(seed: seed)
            let run = SequenceRun(seed: seed, verbose: false)
            var folders = (0..<3).map { Folder(id: $0, address: "/外/\($0)/资料", listed: "/外/\($0)/资料", base: "资料", name: "") }
            func names() -> [WorkspacePath: String] {
                var used: Set<String> = [], result: [WorkspacePath: String] = [:]
                for index in folders.indices where folders[index].isMounted {
                    let base = folders[index].base
                    var name = base, suffix = 2
                    while used.contains(name) { name = "\(base) \(suffix)"; suffix += 1 }
                    used.insert(name)
                    folders[index].next = WorkspacePath(.external, [name])
                    result[folders[index].next] = folders[index].listed
                }
                return result
            }
            let w = World(names())
            for index in folders.indices { folders[index].name = folders[index].next }
            for index in folders.indices {
                folders[index].docs.append(try await w.open(folders[index].name.appending("稿.md"), text: "\(index)的稿\n"))
            }
            /// 列表换上新的一份，会话跟着换名。
            func relist() {
                w.mounts.roots = names()
                var mappings: [WorkspacePath: WorkspacePath] = [:]
                for index in folders.indices where folders[index].isMounted && folders[index].next != folders[index].name {
                    mappings[folders[index].name] = folders[index].next
                    folders[index].name = folders[index].next
                }
                w.pool.externalFoldersDidChange(renamed: mappings)
                w.pool.retryRemovalChecks()
                for folder in folders where folder.isMounted {
                    for doc in folder.docs where !doc.isClosed && !doc.isDetached {
                        if doc.backing.isWriteLockedPermanently {
                            XCTAssertFalse(mappings.values.contains(folder.name), run.failure("“\(folder.name)”的页锁着，又没有断开"))
                        } else {
                            XCTAssertTrue(doc.originalURL.path.hasPrefix(folder.listed + "/"), run.failure("“\(folder.name)”换了地方，页还连着\(doc.originalURL.path)"))
                        }
                    }
                }
            }
            for step in 0..<16 {
                let index = Int.random(in: folders.indices, using: &random)
                switch Int.random(in: 0..<13, using: &random) {
                case 0, 1:
                    // 挪了地方的，名字还一样
                    let target = "/外/\(index)/" + (Bool.random(using: &random) ? "资料\(step)" : "挪\(step)/资料"), isNoticed = Bool.random(using: &random)
                    run.record("外面把\(index)改到\(target)，\(isNoticed ? "" : "没有")通知")
                    if isNoticed { try await w.moveFolder(folders[index].address, to: target) } else { w.moveFolderSilently(folders[index].address, to: target) }
                    folders[index].address = target
                case 2, 3:
                    guard folders[index].isMounted else { continue }
                    run.record("重选\(index)")
                    folders[index].listed = folders[index].address
                    folders[index].base = (folders[index].address as NSString).lastPathComponent
                    relist()
                case 11:
                    guard folders[index].isMounted, folders[index].listed != folders[index].address else { continue }
                    run.record("按书签接回\(index)，名字不变")
                    folders[index].listed = folders[index].address
                    relist()
                case 4:
                    guard folders[index].isMounted, folders.filter(\.isMounted).count > 1 else { continue }
                    run.record("移除\(index)")
                    let name = folders[index].name
                    do {
                        try await w.pool.withClosedDocuments(at: [name]) { folders[index].isMounted = false }
                        relist()
                    } catch { run.record("有没存的字，移除不了") }
                case 5:
                    let origin = "/外/\(index)/资料"
                    guard folders[index].address != origin, !w.files.fileExists(at: URL(fileURLWithPath: origin + "/稿.md")) else { continue }
                    run.record("\(index)的原址上来了同名的新文件夹")
                    w.files.install("别人的稿\n", at: URL(fileURLWithPath: origin + "/稿.md"))
                case 6:
                    guard let doc = folders[index].docs.last, doc.canEdit else { continue }
                    run.record("在\(index)里打字")
                    doc.applyExternalBatchReplacement("\(index)的字\(step)\n")
                case 7:
                    guard let doc = folders[index].docs.last, !doc.isClosed else { continue }
                    run.record("保存\(index)")
                    _ = await doc.flushSaveIfNeeded()
                case 8, 9, 10:
                    guard folders[index].isMounted, let last = folders[index].docs.last, last.isClosed || last.isDetached else { continue }
                    let path = folders[index].name.appending("稿.md"), address = URL(fileURLWithPath: folders[index].listed + "/稿.md")
                    guard w.files.text(at: address)?.hasPrefix("\(index)") == true, w.pool.existingSession(for: path) == nil else { continue }
                    run.record("从列表重新打开\(index)")
                    let fresh = try await w.open(path)
                    XCTAssertTrue(fresh.canEdit, run.failure("重新打开的不能写"))
                    XCTAssertEqual(fresh.currentText.first, Character("\(index)"), run.failure("打开的是别人的"))
                    folders[index].docs.append(fresh)
                default:
                    let wait = [0, 40, 110, 1200].randomElement(using: &random)!
                    run.record("过\(wait)毫秒")
                    await w.clock.advance(by: wait)
                }
                for folder in folders where folder.isMounted {
                    for doc in folder.docs where !doc.isClosed {
                        XCTAssertEqual(doc.logicalPath, folder.name.appending("稿.md"), run.failure("会话没有跟着自己的文件夹"))
                        if let owner = w.pool.existingSession(for: doc.logicalPath) {
                            XCTAssertTrue(owner === folder.docs.last, run.failure("占着路径的不是最新那一份"))
                        }
                        if doc !== folder.docs.last { XCTAssertTrue(doc.isDetached, run.failure("一个文件夹里有两份能写的")) }
                    }
                }
                for write in w.files.writeLog {
                    let owner = write.text.first.flatMap { Int(String($0)) }
                    XCTAssertTrue(owner.map { write.url.path.hasPrefix("/外/\($0)/") } == true, run.failure("“\(write.text)”写到了\(write.url.path)"))
                }
                if (testRun?.totalFailureCount ?? 0) > 0 { return }
            }
        }
    }

    private struct Folder {
        let id: Int
        /// 真正所在的目录。
        var address: String
        /// 列表记着的目录：外面改名以后还是旧的，重选、按书签接回来才跟上。
        var listed: String
        /// 重名加序号以前的名字，只在重选的那一下取。
        var base: String
        /// 会话现在用的名字，和按列表算出来的下一个名字。
        var name: WorkspacePath
        var next: WorkspacePath = ""
        var isMounted = true
        var docs: [DocumentSessionCore] = []
    }
}
