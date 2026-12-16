// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 在「文件」App 里改名、移动开着的文稿（修复重构计划 3E-6 第 3 件）。
///
/// 收到移动通知以后，会话要等重新扫描完工作区才迁到新路径（`SharedAppStore.handleExternalDocumentMove`）。
/// 这一小段里标签页还按旧路径找会话，要一直取得到同一个会话；迁完以后标签页跟着改到新路径，还是那个会话。
/// 迁完、判成删除以后，会话不再按搬走之前的地址认旧路径（`DocumentSession.addressBeforeExternalMove`）。
/// 文稿页和预览的样子（不闪、还是那个网页视图）见 `PreviewTabTests.testExternalRenameAndMoveKeepPreviewReadingPosition`。
@MainActor
final class ExternalDocumentMoveTests: XCTestCase {

    /// 两个窗口都开着这一篇，编辑器里有还没存的字。在「文件」App 里改名，再挪进一个子文件夹：
    /// 这两段里两个窗口按旧路径每次都取得到这个会话；迁完以后两个窗口的标签页都改到新路径，还是这个会话，
    /// 不再按搬走之前的地址认它。没存的字存进新地址，旧地址上不会冒出一个文件。
    func testOldPathKeepsFindingTheSessionUntilItMigrates() async throws {
        let app = try makeApp()
        let (store, shared, first, second) = (app.store, app.shared, app.first, app.second)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        first.openFile(doc)
        let session = try await loadedSession(doc, in: first)
        second.openFile(doc)
        XCTAssertTrue(second.documentSession(for: doc) === session)
        session.applyExternalBatchReplacement("改名前打的字。\n")
        let firstLookups = SessionLookupWatcher(first, session: session)
        let secondLookups = SessionLookupWatcher(second, session: session)

        // 同一个文件夹里改名
        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        let renamed = "\(folder)/甲改名.md"
        try await waitUntil { first.currentDocument == renamed && second.currentDocument == renamed }
        XCTAssertTrue(first.documentSession(for: renamed) === session, "迁完还是同一个会话")
        XCTAssertTrue(second.documentSession(for: renamed) === session)
        XCTAssertEqual(session.logicalPath, renamed)
        XCTAssertNil(shared.sessions.rawSession(for: doc), "会话池里旧路径不再指着它")
        XCTAssertNil(session.addressBeforeExternalMove, "迁完以后不再按搬走之前的地址认它")

        // 再挪进一个子文件夹（App 里建的）：上一次迁完清掉了旧地址，这一次按这一次搬走之前的地址认
        let subfolder = try await store.createFolder(in: folder, named: "归档")
        let movedURL = try XCTUnwrap(store.url(for: subfolder)).appending(path: "甲改名.md")
        try await coordinatedMove(renamedURL, to: movedURL)
        let moved = "\(subfolder)/甲改名.md"
        try await waitUntil { first.currentDocument == moved && second.currentDocument == moved }
        XCTAssertTrue(first.documentSession(for: moved) === session)
        XCTAssertTrue(second.documentSession(for: moved) === session)
        XCTAssertNil(shared.sessions.rawSession(for: renamed))
        XCTAssertNil(session.addressBeforeExternalMove)

        for (name, lookups) in [("第一个窗口", firstLookups), ("第二个窗口", secondLookups)] {
            await lookups.finish()
            XCTAssertFalse(lookups.samplesBeforeMigration(from: doc, movedTo: renamedURL).isEmpty, "\(name)在改名以后、迁完之前重新读过")
            XCTAssertFalse(lookups.samplesBeforeMigration(from: renamed, movedTo: movedURL).isEmpty, "\(name)在移动以后、迁完之前重新读过")
            for sample in lookups.samples where sample.found !== session {
                XCTFail("\(name)按「\(sample.path ?? "nil")」没有取到这个会话（文件这时在 \(sample.fileURL.lastPathComponent)）")
            }
        }

        // 没存的字存进现在的地址，搬走之前的两个地址上都没有冒出文件
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: movedURL, encoding: .utf8), "改名前打的字。\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamedURL.path))
    }

    /// 在「文件」App 里挪出了所有工作区：重新扫描以后找不到它，判成在别处被删除（1B，标签页留着、显示横幅）。
    /// 判定之前按旧路径每次都取得到这个会话；判定以后和原件断开，不再按搬走之前的地址认它，没存的字还在，
    /// 旧地址上不会被写回一个文件。
    func testMovedOutOfTheWorkspacesEndsAsDeletedAndForgetsTheOldAddress() async throws {
        let app = try makeApp()
        let (store, first) = (app.store, app.first)
        let doc = try await store.createDocument(in: folder, named: "乙")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        first.openFile(doc)
        let session = try await loadedSession(doc, in: first)
        session.applyExternalBatchReplacement("挪走前打的字。\n")
        let lookups = SessionLookupWatcher(first, session: session)

        let outside = app.root.appending(path: "别处", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let movedURL = outside.appending(path: "乙.md")
        try await coordinatedMove(originalURL, to: movedURL)
        try await waitUntil { session.isDetached }
        XCTAssertEqual(session.detachment, .deletedRemotely)
        XCTAssertNil(session.addressBeforeExternalMove, "判成删除以后不再按搬走之前的地址认它")
        XCTAssertEqual(first.currentDocument, doc, "标签页留在原页")
        XCTAssertTrue(first.documentSession(for: doc) === session, "照 1B 留着给用户另存或放弃")
        XCTAssertEqual(session.currentText, "挪走前打的字。\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path), "旧地址上不会冒出文件")

        await lookups.finish()
        XCTAssertFalse(lookups.samplesBeforeMigration(from: doc, movedTo: movedURL).isEmpty, "挪走以后、判定之前重新读过")
        for sample in lookups.samples where sample.found !== session {
            XCTFail("按「\(sample.path ?? "nil")」没有取到这个会话（文件这时在 \(sample.fileURL.path(percentEncoded: false))）")
        }
        await session.discardAndCloseDocument()
    }

    /// 原地打开的外部文稿（「文件」App 里的原件）在「文件」App 里改名：「外部文稿」下的这一条跟着改名，
    /// 迁完之前按旧路径每次都取得到会话。再把它挪到别的文件夹、名字不变：逻辑路径不变，
    /// 等重新扫描完换上新地址，这期间同样取得到；之后不再按搬走之前的地址认它。
    func testStandaloneDocumentRenamedOrMovedInFilesKeepsItsSession() async throws {
        let app = try makeApp()
        let (store, first) = (app.store, app.first)
        let outside = app.root.appending(path: "外面", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let originalURL = outside.appending(path: "原件.md")
        try Data("原件的内容。\n".utf8).write(to: originalURL)
        let path = try await store.registerExternalSingleFile(url: originalURL)
        XCTAssertTrue(store.isStandaloneFile(at: path))
        first.openFile(path)
        let session = try await loadedSession(path, in: first)
        let lookups = SessionLookupWatcher(first, session: session)

        let renamedURL = outside.appending(path: "原件改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        let renamed = "\(WorkspaceStore.standaloneWorkspaceName)/原件改名.md"
        try await waitUntil { first.currentDocument == renamed }
        XCTAssertTrue(first.documentSession(for: renamed) === session)
        XCTAssertTrue(store.isStandaloneFile(at: renamed))
        XCTAssertNil(session.addressBeforeExternalMove)

        // 挪到别的文件夹，名字不变：逻辑路径还是这一个，地址换成新的
        let elsewhere = app.root.appending(path: "另一处", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let movedURL = elsewhere.appending(path: "原件改名.md")
        try await coordinatedMove(renamedURL, to: movedURL)
        try await waitUntil {
            store.url(for: renamed)?.standardizedFileURL.path(percentEncoded: false)
                == movedURL.standardizedFileURL.path(percentEncoded: false)
                && session.addressBeforeExternalMove == nil
        }
        XCTAssertEqual(first.currentDocument, renamed)
        XCTAssertTrue(first.documentSession(for: renamed) === session)

        await lookups.finish()
        XCTAssertFalse(lookups.samplesBeforeMigration(from: path, movedTo: renamedURL).isEmpty, "改名以后、迁完之前重新读过")
        XCTAssertFalse(lookups.samplesBeforeMigration(from: renamed, movedTo: movedURL).isEmpty, "移动以后、换上新地址之前重新读过")
        for sample in lookups.samples where sample.found !== session {
            XCTFail("按「\(sample.path ?? "nil")」没有取到这个会话（文件这时在 \(sample.fileURL.path(percentEncoded: false))）")
        }
    }

    /// 会话记着的「搬走之前的地址」什么时候记、什么时候清（直接把移动通知交给会话，不真的搬文件）：
    /// 收到通知、交给上层迁移之前记下；迁完之前又搬了一次，留最早的那个；这次移动处理完、和原件断开、关掉都清掉。
    /// 没有上层来迁的（没有移动回调）不记，照旧只通知文件列表；已经和原件断开的不记；挪进废纸篓的直接判成删除，不记。
    func testAddressBeforeTheMoveIsKeptOnlyUntilTheMoveIsHandled() async throws {
        let directory = URL.temporaryDirectory.appending(path: "mdmde.moveState.\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appending(path: "丙.md")
        try Data("丙。\n".utf8).write(to: original)
        let renamed = directory.appending(path: "丙改名.md")
        let movedAgain = directory.appending(path: "归档/丙改名.md")
        var handled: [String] = []
        var filesChanged = 0
        func makeSession(handlesMoves: Bool) async -> DocumentSession {
            let session = DocumentSession(
                logicalPath: "笔记/丙.md", fileURL: original, isStandaloneFile: false,
                preferences: EditorPreferences(), onOpenLink: { _, _, _ in }, onShowToast: { _ in }, onSaveError: { _ in },
                assetFolderSetting: { _ in nil }, onFilesChanged: { filesChanged += 1 },
                onDidMoveExternally: handlesMoves ? { oldPath, _ in handled.append(oldPath) } : nil
            )
            await session.startOpening(snapshot: nil).value
            XCTAssertTrue(session.isLoaded)
            return session
        }

        let session = await makeSession(handlesMoves: true)
        XCTAssertNil(session.addressBeforeExternalMove)
        session.document.onPresentedItemDidMove?(original, renamed)
        XCTAssertEqual(session.addressBeforeExternalMove, original, "交给上层迁移之前记下搬走之前的地址")
        XCTAssertEqual(handled, ["笔记/丙.md"])
        session.document.onPresentedItemDidMove?(renamed, movedAgain)
        XCTAssertEqual(session.addressBeforeExternalMove, original, "迁完之前又搬了一次：旧路径对着的还是最早那个地址")
        session.finishExternalMove()
        XCTAssertNil(session.addressBeforeExternalMove, "这次移动处理完就清掉")

        // 和原件断开（判成删除）时清掉；断开了以后再收到移动通知也不记
        session.document.onPresentedItemDidMove?(original, renamed)
        XCTAssertEqual(session.addressBeforeExternalMove, original)
        session.markDeletedRemotely()
        XCTAssertNil(session.addressBeforeExternalMove, "和原件断开时清掉")
        session.document.onPresentedItemDidMove?(renamed, movedAgain)
        XCTAssertNil(session.addressBeforeExternalMove, "断开了的按旧路径本来就认，不记")
        await session.discardAndCloseDocument()

        // 关掉时清掉：放弃改动关掉、存好关掉两条路
        let discarded = await makeSession(handlesMoves: true)
        discarded.document.onPresentedItemDidMove?(original, renamed)
        XCTAssertEqual(discarded.addressBeforeExternalMove, original)
        await discarded.discardAndCloseDocument()
        XCTAssertNil(discarded.addressBeforeExternalMove, "放弃改动关掉时清掉")
        let closed = await makeSession(handlesMoves: true)
        closed.document.onPresentedItemDidMove?(original, renamed)
        XCTAssertEqual(closed.addressBeforeExternalMove, original)
        let didClose = await closed.closeDocument()
        XCTAssertTrue(didClose)
        XCTAssertNil(closed.addressBeforeExternalMove, "存好关掉时清掉")

        // 没有上层来迁的不记，照旧只通知文件列表重新扫描
        let unhandled = await makeSession(handlesMoves: false)
        let changesBefore = filesChanged
        unhandled.document.onPresentedItemDidMove?(original, renamed)
        XCTAssertNil(unhandled.addressBeforeExternalMove, "没有上层来迁，不记")
        XCTAssertEqual(filesChanged, changesBefore + 1)
        await unhandled.discardAndCloseDocument()

        // 挪进废纸篓：直接判成删除，不记，也不交给上层迁移
        let trashed = await makeSession(handlesMoves: true)
        let handledBefore = handled.count
        trashed.document.onPresentedItemDidMove?(original, directory.appending(path: ".Trash/丙.md"))
        XCTAssertEqual(trashed.detachment, .deletedRemotely)
        XCTAssertNil(trashed.addressBeforeExternalMove, "挪进废纸篓的不记")
        XCTAssertEqual(handled.count, handledBefore)
        await trashed.discardAndCloseDocument()
    }

    // MARK: - 工具

    private let folder = WorkspaceStore.defaultWorkspaceName

    private struct App {
        /// 这份环境的临时目录，「斟酌」的文稿目录是它下面的 `Documents`。
        let root: URL
        let store: WorkspaceStore
        let shared: SharedAppStore
        let first: WindowModel
        let second: WindowModel
    }

    /// 一份全新的磁盘和偏好，上面开两个窗口。
    private func makeApp() throws -> App {
        let suite = "mdmde.externalMove.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: root.appending(path: "Documents", directoryHint: .isDirectory))
        let shared = SharedAppStore(store: store, defaults: defaults)
        return App(
            root: root,
            store: store,
            shared: shared,
            first: WindowModel(shared: shared, isPrimaryWindow: false),
            second: WindowModel(shared: shared, isPrimaryWindow: false)
        )
    }

    private func loadedSession(_ path: String, in win: WindowModel) async throws -> DocumentSession {
        let session = try XCTUnwrap(win.documentSession(for: path))
        try await waitUntil { session.isLoaded }
        return session
    }

    /// 照「文件」App 的做法协调移动，开着的文稿的 UIDocument 会收到 presentedItemDidMove。
    /// 要在后台线程做：主线程同步等协调时，UIDocument 让出文件要回主线程，会互相等死（`docs/pitfalls.md`）。
    private func coordinatedMove(_ source: URL, to destination: URL) async throws {
        try await Task.detached { try Self.moveCoordinated(source, to: destination) }.value
    }

    private nonisolated static func moveCoordinated(_ source: URL, to destination: URL) throws {
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var moveError: Error?
        coordinator.coordinate(
            writingItemAt: source, options: .forMoving,
            writingItemAt: destination, options: .forReplacing,
            error: &coordError
        ) { from, to in
            do {
                try FileManager.default.moveItem(at: from, to: to)
                coordinator.item(at: from, didMoveTo: to)
            } catch {
                moveError = error
            }
        }
        if let error = coordError ?? moveError { throw error }
    }

    private func waitUntil(
        timeout: TimeInterval = 5,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("等待超时", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
