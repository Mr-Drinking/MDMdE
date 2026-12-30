// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 外部文件夹那一行换了地方、并到了别处，里面开着的会话怎么跟（`SessionPool.externalFoldersDidChange`）。
/// 路径认的是哪一行，不是哪个地方：在外面改了名、挪了地方再选一次，重新授权选了别的文件夹，路径都不变，只有地址变。
/// 哪个变、什么时候变由用例定；窗口和挂载表的接线在 App 的 `ExternalFolderRenameTests`。
@available(macOS 14, iOS 17, *)
@MainActor
final class FolderRelocationTests: XCTestCase {
    @MainActor
    private final class World {
        let clock = ManualSessionClock()
        let files: MemoryFileSystem
        let mounts: MemoryFolders
        let pool: SessionPool<WatchedSession>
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

        func open(_ path: WorkspacePath, text: String = "原文\n") async throws -> WatchedSession {
            let url = try XCTUnwrap(mounts.candidateFileAddress(for: path))
            if !files.fileExists(at: url) { files.install(text, at: url) }
            let session = try obtain(path)
            await session.waitForOpening()
            XCTAssertTrue(session.isLoaded)
            return session
        }

        func obtain(_ path: WorkspacePath) throws -> WatchedSession {
            let url = try XCTUnwrap(mounts.candidateFileAddress(for: path))
            return try XCTUnwrap(pool.obtain(path: path, fileURL: url, reuse: { _ in }) {
                WatchedSession(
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

        /// 两行并成一行：`folder` 没有了，里面的跟到 `target`。
        func merge(_ folder: WorkspacePath, into target: WorkspacePath) {
            mounts.roots[folder] = nil
            pool.externalFoldersDidChange(merged: [folder: target])
        }

        /// 列表和索引换上新的一份。`address`：这个文件夹现在在哪，空的是等重新授权。
        func relist(_ folder: WorkspacePath, at address: String?) {
            mounts.roots[folder] = address
            pool.externalFoldersDidChange()
            pool.retryRemovalChecks()
        }
    }

    // MARK: - 别的文件夹移除了

    func testRemovingAnotherFolderLeavesOpenDocumentsAlone() async throws {
        let w = World(["External://资料": "/外/一", "External://资料 2": "/外/二"])
        let doc = try await w.open("External://资料 2/稿.md")
        doc.applyExternalBatchReplacement("没存的字\n")
        w.relist("External://资料", at: nil)
        XCTAssertEqual(doc.logicalPath, "External://资料 2/稿.md")
        XCTAssertTrue(w.pool.existingSession(for: "External://资料 2/稿.md") === doc)
        let saved = await doc.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(w.files.text(at: URL(fileURLWithPath: "/外/二/稿.md")), "没存的字\n")
    }

    /// 这时自己那个文件夹在拔着的盘上：页面照常留着核对，盘插回来接着存，不能当成原件没了。
    func testRemovingAnotherFolderWhileUnpluggedKeepsThePageAttached() async throws {
        let w = World(["External://资料": "/本机/资料", "External://资料 2": "/外接盘/资料"])
        let doc = try await w.open("External://资料 2/稿.md")
        doc.applyExternalBatchReplacement("没存的字\n")
        w.mounts.unplugged = ["/外接盘/资料"]
        doc.scheduleExternalAbsenceVerification()
        await w.clock.advance(by: 110)
        XCTAssertTrue(doc.isCheckingExternalRemoval)
        w.relist("External://资料", at: nil)
        await w.clock.advance(by: 110)
        XCTAssertFalse(doc.isDetached)
        XCTAssertTrue(doc.canEdit)
        w.mounts.unplugged = []
        w.pool.retryRemovalChecks()
        let isSaved = await doc.flushSaveIfNeeded()
        XCTAssertTrue(isSaved)
        XCTAssertEqual(w.files.text(at: URL(fileURLWithPath: "/外接盘/资料/稿.md")), "没存的字\n")
    }

    // MARK: - 两行并成一行

    /// 并过去的那一小会儿列表里查不到原来那一行，正好在核对原件、又看不到原件的会停住。跟过去以后马上接着核对，不等下一次巡检：
    /// 原件回来了的读进新内容，真没了的断开。
    func testCheckPausedByTheMergeContinuesRightAfter() async throws {
        for isBack in [true, false] { try await checkPausedByTheMerge(isBack: isBack) }
    }

    private func checkPausedByTheMerge(isBack: Bool) async throws {
        let w = World(["External://资料 2": "/外/二"])
        let doc = try await w.open("External://资料 2/稿.md")
        let url = doc.fileURL
        w.mounts.roots = ["External://资料": "/外/二"]
        try w.files.deleteExternally(at: url)
        await w.clock.advance(by: 110)
        XCTAssertTrue(doc.isCheckingExternalRemoval, "那一行查不到，原件也看不到，先停着")
        if isBack { w.files.install("别处存的\n", at: url) } else { w.files.install("别的一篇\n", at: url.deletingLastPathComponent().appending(path: "注.md")) }
        w.pool.externalFoldersDidChange(merged: ["External://资料 2": "External://资料"])
        w.pool.retryRemovalChecks()
        XCTAssertFalse(doc.isCheckingExternalRemoval)
        XCTAssertEqual(doc.logicalPath, "External://资料/稿.md")
        guard isBack else { return XCTAssertTrue(doc.isDetached, "列表里查得到那个文件夹了，原件确实没了") }
        XCTAssertFalse(doc.backing.isWriteBlocked)
        await doc.waitForChecks()
        XCTAssertEqual(doc.currentText, "别处存的\n", "接着读进别处存的内容")
        XCTAssertFalse(doc.isDetached)
    }

    /// 这时索引里没有这一篇，也没收到删除通知：核对一次，真没了的才断开。
    func testDocumentMissingFromTheIndexIsCheckedAfterMerging() async throws {
        let w = World(["External://资料 2": "/外/二", "External://资料": "/外/二"])
        let doc = try await w.open("External://资料 2/稿.md")
        _ = try await w.open("External://资料 2/别的.md")
        w.files.removeSilently(at: doc.fileURL)
        w.merge("External://资料 2", into: "External://资料")
        XCTAssertFalse(doc.isDetached)
        await w.clock.advance(by: 110)
        XCTAssertTrue(doc.isDetached)
    }

    /// 两行里都开着同一个原件：只留一份能写的，并过去的那一份断开，字还在。
    func testMergingKeepsOneWriter() async throws {
        let w = World(["External://资料 2": "/外/二", "External://资料": "/外/二"])
        let old = try await w.open("External://资料 2/稿.md"), fresh = try await w.open("External://资料/稿.md")
        old.applyExternalBatchReplacement("没存的字\n")
        w.merge("External://资料 2", into: "External://资料")
        XCTAssertTrue(w.pool.existingSession(for: "External://资料/稿.md") === fresh)
        XCTAssertTrue(old.isDetached)
        let isSaved = await old.flushSaveIfNeeded()
        XCTAssertFalse(isSaved)
        XCTAssertEqual(old.currentText, "没存的字\n")
        XCTAssertEqual(w.files.text(at: fresh.fileURL), "原文\n")
    }

    /// 并过去的里面有一篇已经选了放弃、系统文稿还没关完：不占留下的那一行里的路径，那边好好的页不该断开。
    func testClosedSessionDoesNotCutOffTheSurvivingFolder() async throws {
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
        w.merge("External://资料", into: "External://资料 2")
        XCTAssertFalse(second.isDetached)
        XCTAssertTrue(w.pool.existingSession(for: "External://资料 2/稿.md") === second)
        w.files.releaseCoordination()
        await save.value
        for _ in 0..<50 { await Task.yield() }
        XCTAssertFalse(second.isDetached)
        XCTAssertTrue(second.canEdit)
    }

    /// 冲突还没处理就并过去了：还在冲突里，照样两边都能选。
    func testConflictSurvivesMerging() async throws {
        let w = World(["External://资料 2": "/外/二", "External://资料": "/外/二"])
        let doc = try await w.open("External://资料 2/稿.md")
        doc.applyExternalBatchReplacement("本机\n")
        w.files.writeExternally("别处\n", at: doc.fileURL)
        await w.clock.advance(by: 10)
        await doc.waitForChecks()
        XCTAssertTrue(doc.hasExternalConflict)
        w.merge("External://资料 2", into: "External://资料")
        XCTAssertTrue(doc.hasExternalConflict)
        XCTAssertTrue(doc.canStartConflictResolution)
        XCTAssertTrue(w.pool.existingSession(for: "External://资料/稿.md") === doc)
    }

    /// 重开后恢复没存的稿，原件还没打开完就并过去了：恢复完以后，备份里也是留下的那一行。
    func testRecoveryInProgressWritesTheMergeToItsBackup() async throws {
        let disk = MemoryBackups(), backups = SessionBackups(storage: disk)
        let w = World(["External://资料 2": "/外/二", "External://资料": "/外/二"], backups: backups)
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
            WatchedSession(
                id: draft.id, logicalPath: draft.logicalPath, document: MemoryDocument(fileURL: url, files: w.files), files: w.files, clock: w.clock
            )
        })
        for _ in 0..<50 where w.files.heldCount == 0 { await Task.yield() }
        w.merge("External://资料 2", into: "External://资料")
        w.files.releaseCoordination()
        await doc.waitForOpening()
        XCTAssertEqual(doc.currentText, "没存的字\n")
        XCTAssertTrue(doc.hasExternalConflict)
        await backups.drain()
        XCTAssertEqual(disk.drafts[draft.id]?.logicalPath, "External://资料/稿.md")
    }

    /// 系统已经锁了写盘、移动通知还没落定，正好并过去：不占留下的那一行里的路径，不然从列表打开的也写不了。
    func testLockedSessionDoesNotTakeAPathInTheSurvivingFolder() async throws {
        let w = World(["External://资料 2": "/外/二", "External://资料": "/外/二"])
        let doc = try await w.open("External://资料 2/稿.md")
        doc.backing.lockWritesPermanently()
        w.merge("External://资料 2", into: "External://资料")
        XCTAssertTrue(doc.isDetached)
        XCTAssertNil(w.pool.existingSession(for: "External://资料/稿.md"))
    }

    /// 重新授权时选中了另一个已经挂着的：两个文件夹本来就不是一个地方，里面开着的断开，字留着，那边的同名文稿照常写。
    func testMergingIntoAnotherPlaceLetsGoOfTheOldPages() async throws {
        let w = World(["External://资料": "/外/一", "External://文集": "/外/二"])
        let old = try await w.open("External://资料/稿.md", text: "一的稿\n")
        old.applyExternalBatchReplacement("一没存的字\n")
        w.files.install("二的稿\n", at: URL(fileURLWithPath: "/外/二/稿.md"))
        w.merge("External://资料", into: "External://文集")
        XCTAssertTrue(old.isDetached)
        XCTAssertEqual(old.logicalPath, "External://文集/稿.md")
        let isSaved = await old.flushSaveIfNeeded()
        XCTAssertFalse(isSaved)
        XCTAssertEqual(old.currentText, "一没存的字\n")
        let fresh = try await w.open("External://文集/稿.md")
        XCTAssertEqual(fresh.currentText, "二的稿\n")
        XCTAssertTrue(fresh.canEdit)
        XCTAssertEqual(w.files.writeLog, [])
    }

    /// 早就断开的旧页也跟过去，断开的原因和正文不变。
    func testAlreadyDetachedPageFollowsTheMerge() async throws {
        let w = World(["External://资料": "/外/资料", "External://文集": "/外/资料"])
        let old = try await w.open("External://资料/稿.md")
        _ = try await w.open("External://资料/别的.md")
        old.applyExternalBatchReplacement("没存的字\n")
        try await w.files.move(from: old.fileURL, to: URL(fileURLWithPath: "/外/资料/子/稿.md"))
        await w.clock.advance(by: 110)
        XCTAssertTrue(old.isDetached)
        w.merge("External://资料", into: "External://文集")
        XCTAssertEqual(old.logicalPath, "External://文集/稿.md")
        XCTAssertEqual(old.movedToURL, URL(fileURLWithPath: "/外/资料/子/稿.md"))
        XCTAssertEqual(old.currentText, "没存的字\n")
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
        w.relist("External://资料", at: "/外/资料新")
        XCTAssertTrue(old.isDetached)
        XCTAssertEqual(old.movedToURL, URL(fileURLWithPath: "/外/资料新/稿.md"))
        XCTAssertEqual(old.logicalPath, "External://资料/稿.md")
        XCTAssertEqual(old.currentText, "没存的字\n")
        XCTAssertNil(w.pool.existingSession(for: "External://资料/稿.md"), "旧页不占着路径")
        let fresh = try await w.open("External://资料/稿.md")
        XCTAssertFalse(fresh === old)
        XCTAssertTrue(fresh.canEdit)
        XCTAssertEqual(fresh.currentText, "原文\n")
    }

    /// 移动通知还排着队，没处理就重选了：照样认得出已经移走。
    func testMoveStillInTheQueueIsNoticed() async throws {
        let w = World(["External://资料": "/外/资料"])
        let old = try await w.open("External://资料/稿.md")
        w.files.deliveryDelays = [[5000]]
        try await w.moveFolder("/外/资料", to: "/外/资料新")
        XCTAssertFalse(old.isPendingExternalMoveDetach)
        w.relist("External://资料", at: "/外/资料新")
        XCTAssertTrue(old.isDetached)
        XCTAssertEqual(old.movedToURL, URL(fileURLWithPath: "/外/资料新/稿.md"))
        await w.clock.advance(by: 6000)
        XCTAssertEqual(old.movedToURL, URL(fileURLWithPath: "/外/资料新/稿.md"), "晚到的通知不改结论")
    }

    /// 重选的时候移动通知还没到，晚到的说的正是现在那个地方，就补上新位置；说的是别处（后来占了原址的另一个文件移走了），不补。
    func testLateMoveNoticeAddsTheNewLocation() async throws {
        for place in ["/外/资料新/稿.md", "/外/别处/稿.md"] {
            let w = World(["External://资料": "/外/资料"])
            let old = try await w.open("External://资料/稿.md")
            old.applyExternalBatchReplacement("没存的字\n")
            let before = old.fileURL, target = URL(fileURLWithPath: place)
            w.files.removeSilently(at: before)
            w.files.install("原文\n", at: URL(fileURLWithPath: "/外/资料新/稿.md"))
            w.relist("External://资料", at: "/外/资料新")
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
            w.relist("External://资料", at: "/外/资料新")
            XCTAssertNil(w.pool.session(id: old.id))
            let fresh = try w.obtain("External://资料/稿.md")
            XCTAssertFalse(fresh === old)
            w.files.releaseCoordination()
            await fresh.waitForOpening()
            XCTAssertTrue(fresh.isLoaded)
            XCTAssertTrue(fresh.canEdit)
        }
    }

    /// 地址没变的，没打开成功的页留着原来的会话，文件回来以后重试照样打得开。
    func testFailedPageKeepsItsSessionWhenTheFolderStays() async throws {
        let w = World(["External://资料": "/外/二"])
        let doc = try w.obtain("External://资料/稿.md")
        await doc.waitForOpening()
        XCTAssertNotNil(doc.loadError)
        w.relist("External://资料", at: "/外/二")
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
        w.relist("External://资料", at: "/外/资料新")
        XCTAssertTrue(old.isDetached)
        XCTAssertNil(old.movedToURL)
    }

    /// 旧页的备份记着的原件不变：原址上后来有了别人的同名文件，也不能记成它。后来又并到了别处，备份里的路径跟过去，原件还是原来那个。
    func testBackupOfAnOldPageKeepsItsOwnOriginal() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let backups = SessionBackups(storage: BackupDirectory(folder))
        let w = World(["External://资料": "/外/资料", "External://文集": "/外/资料新"], backups: backups)
        let origin = URL(fileURLWithPath: "/外/资料/稿.md")
        w.fileIDs[origin] = "原来的"
        w.pool.backupOrigin = { [unowned w] _, url in BackupOrigin(url: url, fileID: w.fileIDs[url]) }
        let old = try await w.open("External://资料/稿.md")
        old.applyExternalBatchReplacement("没存的字\n")
        try await w.moveFolder("/外/资料", to: "/外/资料新")
        await w.clock.advance(by: 110)
        w.files.install("别人的\n", at: origin)
        w.fileIDs[origin] = "别人的"
        for path: WorkspacePath in ["External://资料/稿.md", "External://文集/稿.md"] {
            if path.root == "External://资料" { w.relist(path.root, at: "/外/资料新") } else { w.merge("External://资料", into: path.root) }
            _ = await old.backUpNow()?.value
            let found = await backups.list()
            let draft = try XCTUnwrap(found.first { $0.id == old.id })
            XCTAssertEqual(draft.logicalPath, path)
            XCTAssertEqual(draft.text, "没存的字\n")
            XCTAssertEqual(draft.origin.url, origin)
            XCTAssertEqual(draft.origin.fileID, "原来的")
            XCTAssertTrue(draft.detached)
        }
    }

    // MARK: - 换成了别的文件夹

    /// 重新授权时选了另一个文件夹。开着的页连着的还是原来那个：马上断开，字留着，两边都不写；从列表打开的是新选的那个里的，能写。
    /// 没打开成功过的页里面什么都没有，放掉，再取就是新的。
    func testPickingAnotherFolderLetsGoOfTheOldPages() async throws {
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
            let fresh = try w.obtain("External://资料/\(name).md")
            await fresh.waitForOpening()
            XCTAssertEqual(fresh.currentText, "二的\(name)\n")
            fresh.applyExternalBatchReplacement("二的新\(name)\n")
            let isSaved = await fresh.flushSaveIfNeeded()
            XCTAssertTrue(isSaved)
            XCTAssertEqual(w.files.text(at: URL(fileURLWithPath: "/外/二/资料/\(name).md")), "二的新\(name)\n")
        }
        XCTAssertEqual(w.files.text(at: URL(fileURLWithPath: "/外/一/资料/稿.md")), "一的稿\n")
    }

    /// 在外面整个挪了地方，按书签接了回来，移动通知一直没到：旧页断开，不接着往老地方存。通知晚到，说的正是新地址的，补上新位置。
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

    /// 原来的文件夹改了名，原址上换成了别的文件夹，这一行从此指着新来的，地址没变。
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
            WatchedSession(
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

    /// 移动、移除要先等开着的稿存完。等的时候这一行重新选到了别处，路径不变：不能做到新地方头上。
    /// 等的正是里面那一篇，它写不进去了，字留在旧页上，说它有没存的；等的是同一次操作里别处的一篇，说位置变了。
    func testOperationDoesNotLandOnTheFolderPickedMeanwhile() async throws {
        for isItsOwnDocument in [true, false] {
            let w = World(["External://资料": "/外/一", "External://文集": "/外/三"]), folder: WorkspacePath = "External://资料"
            let old = URL(fileURLWithPath: "/外/一/稿.md"), new = URL(fileURLWithPath: "/外/二/稿.md")
            for (url, text) in [(old, "一的稿\n"), (new, "二的稿\n")] { w.files.install(text, at: url) }
            let doc = try await w.open(isItsOwnDocument ? "External://资料/稿.md" : "External://文集/稿.md")
            doc.applyExternalBatchReplacement("没存的字\n")
            w.files.holdCoordination()
            let operation = Task { () -> (any Error)? in
                do {
                    try await w.pool.withClosedDocuments(at: [folder, "External://文集"]) { XCTFail("做到了\(w.mounts.roots[folder] ?? "")") }
                    return nil
                } catch { return error }
            }
            for _ in 0..<50 where w.files.heldCount == 0 { await Task.yield() }
            XCTAssertEqual(w.files.heldCount, 1)
            w.relist(folder, at: "/外/二")
            w.files.releaseCoordination()
            switch await operation.value as? FileOperationBlocked {
            case .unsaved(_, .deletedRemotely, doc.id) where isItsOwnDocument:
                XCTAssertTrue(doc.isDetached)
                XCTAssertEqual(doc.currentText, "没存的字\n")
                XCTAssertTrue(w.pool.discardNow(id: doc.id, revision: doc.mutationRevision, text: doc.currentText) {})
                for _ in 0..<50 { await Task.yield() }
            case .changed where !isItsOwnDocument:
                XCTAssertEqual(w.files.text(at: URL(fileURLWithPath: "/外/三/稿.md")), "没存的字\n", "别处那一篇照样存好")
            case let error: XCTFail("\(isItsOwnDocument)：\(String(describing: error))")
            }
            for (url, text) in [(old, "一的稿\n"), (new, "二的稿\n")] { XCTAssertEqual(w.files.text(at: url), text) }
            // 再来一次，照常能做
            let isDone = try await w.pool.withClosedDocuments(at: [folder]) { true }
            XCTAssertTrue(isDone)
        }
    }

    // MARK: - 接回来

    /// 文件夹在外面改了名、没有重选，动别的文件夹时顺带接了回来。里面移走的页马上断开、给出新位置，不等巡检。
    func testMovedDocumentIsSettledWhenItsFolderComesBack() async throws {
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

    /// 三个文件夹里各有一篇同名文稿。随机地在外面改名、挪地方、原址上又来一个同名文件夹、重选、按书签接回来、移除、再挂上、两行并成一行、
    /// 从列表重新打开、打字、保存、过一会儿，检查：会话始终在自己那一行里，别的行怎么变都不动它；占着路径的是最新那一份，打开了一定能写、
    /// 是自己的内容；一行里不会有两份能写的；写盘只写自己那个文件夹；重选以后没有锁着又没断开的页，换了地址没有还连着老地方的页；
    /// 移除了再挂上，拿不到以前的页。
    /// 重放：`MDMDE_FOLDER_RELOCATION_SEED`，加量：`MDMDE_FOLDER_RELOCATION_SEQUENCES`。
    func testRandomRelocations() async throws {
        for seed in SequenceRun.seeds("FOLDER_RELOCATION") {
            var random = SeededGenerator(seed: seed)
            let run = SequenceRun(seed: seed, verbose: false)
            var folders = (0..<3).map {
                Folder(id: $0, address: "/外/\($0)/资料", listed: "/外/\($0)/资料", row: WorkspacePath(externalFolder: UUID(using: &random)))
            }
            func roots() -> [WorkspacePath: String] {
                Dictionary(uniqueKeysWithValues: folders.filter(\.isMounted).map { ($0.row, $0.listed) })
            }
            let w = World(roots())
            /// 移除了的那几行里开过的。没有要存的旧页，标签页关掉以前还在。
            var gone: [DocumentSessionCore] = []
            for index in folders.indices {
                folders[index].docs.append(try await w.open(folders[index].row.appending("稿.md"), text: "\(index)的稿\n"))
            }
            /// 列表换上新的一份，会话跟上。
            func relist(merged: [WorkspacePath: WorkspacePath] = [:]) {
                w.mounts.roots = roots()
                w.pool.externalFoldersDidChange(merged: merged)
                w.pool.retryRemovalChecks()
                for folder in folders where folder.isMounted {
                    for doc in folder.docs where !doc.isClosed && !doc.isDetached && !doc.backing.isWriteLockedPermanently {
                        XCTAssertTrue(doc.originalURL.path.hasPrefix(folder.listed + "/"), run.failure("\(folder.id)换了地方，页还连着\(doc.originalURL.path)"))
                    }
                }
            }
            for step in 0..<16 {
                let index = Int.random(in: folders.indices, using: &random)
                switch Int.random(in: 0..<15, using: &random) {
                case 0, 1:
                    // 挪了地方的，名字还一样
                    let target = "/外/\(index)/" + (Bool.random(using: &random) ? "资料\(step)" : "挪\(step)/资料"), isNoticed = Bool.random(using: &random)
                    run.record("外面把\(index)改到\(target)，\(isNoticed ? "" : "没有")通知")
                    if isNoticed { try await w.moveFolder(folders[index].address, to: target) } else { w.moveFolderSilently(folders[index].address, to: target) }
                    folders[index].address = target
                case 2, 3, 11:
                    guard folders[index].isMounted else { continue }
                    run.record("重选\(index)，或者按书签接回来")
                    folders[index].listed = folders[index].address
                    relist()
                    for doc in folders[index].docs where !doc.isClosed && !doc.isDetached {
                        XCTAssertFalse(doc.backing.isWriteLockedPermanently, run.failure("\(index)的页锁着，又没有断开"))
                    }
                case 4:
                    guard folders[index].isMounted, folders.filter(\.isMounted).count > 1 else { continue }
                    run.record("移除\(index)")
                    do {
                        try await w.pool.withClosedDocuments(at: [folders[index].row]) { folders[index].isMounted = false }
                        gone += folders[index].docs
                        folders[index].docs = []
                        relist()
                    } catch { run.record("有没存的字，移除不了") }
                case 12:
                    guard !folders[index].isMounted else { continue }
                    run.record("再挂上\(index)")
                    folders[index].row = WorkspacePath(externalFolder: UUID(using: &random))
                    folders[index].listed = folders[index].address
                    folders[index].isMounted = true
                    relist()
                    XCTAssertNil(w.pool.existingSession(for: folders[index].row.appending("稿.md")), run.failure("再挂上的拿到了以前的页"))
                case 13:
                    // 替这一行重新授权，选中了另一个已经挂着的
                    guard folders[index].isMounted, let other = folders.indices.filter({ $0 != index && folders[$0].isMounted }).randomElement(using: &random)
                    else { continue }
                    run.record("\(index)并进\(other)")
                    folders[index].isMounted = false
                    folders[other].docs.insert(contentsOf: folders[index].docs, at: 0)
                    folders[index].docs = []
                    relist(merged: [folders[index].row: folders[other].row])
                case 5:
                    let origin = "/外/\(index)/资料"
                    guard folders[index].address != origin, !w.files.fileExists(at: URL(fileURLWithPath: origin + "/稿.md")) else { continue }
                    run.record("\(index)的原址上来了同名的新文件夹")
                    w.files.install("别人的稿\n", at: URL(fileURLWithPath: origin + "/稿.md"))
                case 6:
                    guard let doc = folders[index].docs.last, doc.canEdit, doc.currentText.first == Character("\(index)") else { continue }
                    run.record("在\(index)里打字")
                    doc.applyExternalBatchReplacement("\(index)的字\(step)\n")
                case 7:
                    guard let doc = folders[index].docs.last, !doc.isClosed else { continue }
                    run.record("保存\(index)")
                    _ = await doc.flushSaveIfNeeded()
                case 8, 9, 10:
                    guard folders[index].isMounted, folders[index].docs.last.map({ $0.isClosed || $0.isDetached }) != false else { continue }
                    let path = folders[index].row.appending("稿.md"), address = URL(fileURLWithPath: folders[index].listed + "/稿.md")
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
                        XCTAssertEqual(doc.logicalPath, folder.row.appending("稿.md"), run.failure("会话不在自己那一行里"))
                        if let owner = w.pool.existingSession(for: doc.logicalPath) {
                            XCTAssertTrue(owner === folder.docs.last, run.failure("占着路径的不是最新那一份"))
                        }
                        if doc !== folder.docs.last { XCTAssertTrue(doc.isDetached, run.failure("一行里有两份能写的")) }
                    }
                }
                for doc in gone where !doc.isClosed {
                    XCTAssertFalse(folders.contains { $0.isMounted && $0.row == doc.logicalPath.root }, run.failure("移除了的那一行里的页，到了\(doc.logicalPath)"))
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
        /// 列表里的哪一行，挂上时定，移除了再挂上是新的。
        var row: WorkspacePath
        var isMounted = true
        /// 这一行里开过的，包括并进来的，最新的在最后。
        var docs: [DocumentSessionCore] = []
    }
}
