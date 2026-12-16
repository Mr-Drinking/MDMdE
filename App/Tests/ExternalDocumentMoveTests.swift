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
/// 这一小段里在新路径上又打开这篇，借出的也是这个会话，不另开一个（3E-6 补，作者 2026-12-17 定；
/// 「在新路径上又打开」那一节，迁移由测试推后，见 `HeldMoves`）。
/// 迁完之前又搬了一次（连着搬两次），前一次的处理交给后一次，不判成在别处被删除，最后迁到最后的位置
/// （3E-6 补，作者 2026-12-17 定；「迁完之前又搬了一次」那一节，同样由测试推后迁移）。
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

    // MARK: - 迁完之前在新路径上又打开（3E-6 补）

    /// 在「文件」App 里改名以后、迁到新路径之前：重新扫描完，文件列表里已经有新路径，在同一个窗口里从文件列表打开它
    /// （默认开一个新标签页）。借出的是正在搬的这个会话，不另开一个（同一个文件两个 UIDocument，迁移时新开的那个
    /// 被放弃，里面打的字会丢）。新标签页里打的字迁完以后还在；两个标签页都在新路径上、还是这个会话，会话池里只有它一个，
    /// 字存进新地址（作者 2026-12-17 定）。
    func testOpeningTheNewPathBeforeTheMoveIsHandledBorrowsTheMovingSession() async throws {
        let app = try makeApp()
        let (store, shared, first) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        let moves = HeldMoves()
        let session = try await openHoldingMoves(doc, in: first, app: app, moves: moves)
        let oldTab = first.selectedID
        appendTextWithoutKeyboard("改名前打的字。\n", to: session, in: first)

        // 改名；会话收到通知、记下搬走之前的地址，还没迁。重新扫描完，文件列表里有了新路径
        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        try await waitUntil { moves.count == 1 && session.addressBeforeExternalMove != nil }
        await store.rescanAllWorkspacesAsync()
        let renamed = "\(folder)/甲改名.md"
        XCTAssertTrue(store.isFile(renamed), "重新扫描完，文件列表里已经有新路径")
        XCTAssertFalse(store.isFile(doc))
        XCTAssertEqual(session.logicalPath, doc, "会话还没迁")
        XCTAssertTrue(first.documentSession(for: doc) === session, "旧路径上的标签页照样取得到（第 3 件）")

        // 从文件列表打开新路径：开了一个新标签页，取到的是正在搬的这个会话
        first.openFileFromFileTree(renamed)
        XCTAssertNotEqual(first.selectedID, oldTab, "从文件列表打开，开了一个新标签页")
        XCTAssertEqual(first.currentDocument, renamed)
        let opened = try XCTUnwrap(first.documentSession(for: renamed))
        XCTAssertTrue(opened === session, "按新路径借出的是正在搬的这个会话，不另开一个")
        XCTAssertTrue(shared.sessions.existingSession(for: renamed) === session)
        try await waitUntil { opened.isLoaded }
        appendTextWithoutKeyboard("新路径上打的字。\n", to: opened, in: first)

        await moves.migrate(in: shared)
        try await settle()
        let expected = "# 甲\n\n改名前打的字。\n新路径上打的字。\n"
        XCTAssertEqual(first.tabs.map(\.documentPath), [renamed, renamed], "迁完以后两个标签页都在新路径上")
        XCTAssertTrue(first.documentSession(for: renamed) === session, "还是这个会话")
        XCTAssertFalse(opened.isClosed, "在新路径上取到的那一份没有被放弃")
        XCTAssertFalse(session.isClosed)
        XCTAssertNil(session.addressBeforeExternalMove)
        XCTAssertEqual(session.currentText, expected, "两个标签页上打的字都在")
        XCTAssertEqual(shared.sessions.allSessionPaths(), [renamed], "会话池里只有这一个会话")

        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), expected, "字存进新地址")
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path), "搬走之前的地址上没有冒出文件")
    }

    /// 同一个标签页换过去：「从文件列表打开文稿时」设成「替换当前标签页」，开着旧路径的那一页从文件列表打开新路径。
    /// 离开旧路径时先把没存的字存进去（存进的是新地址）；换过去以后旧路径不再有标签页指着这个会话（它留在会话池的非活跃缓存里），
    /// 按新路径借出的还是它。在新路径上接着打的字迁完以后还在，还是这一个标签页、在新路径上，会话池里只有它一个。
    func testReplacingTheOldPathTabWithTheNewPathKeepsTheMovingSession() async throws {
        let app = try makeApp()
        let (store, shared, first) = (app.store, app.shared, app.first)
        shared.fileTreeOpenBehavior = .replaceCurrent
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        let moves = HeldMoves()
        let session = try await openHoldingMoves(doc, in: first, app: app, moves: moves)
        let tab = first.selectedID
        appendTextWithoutKeyboard("改名前打的字。\n", to: session, in: first)

        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        try await waitUntil { moves.count == 1 && session.addressBeforeExternalMove != nil }
        await store.rescanAllWorkspacesAsync()
        let renamed = "\(folder)/甲改名.md"
        XCTAssertTrue(store.isFile(renamed))

        first.openFileFromFileTree(renamed)
        try await waitUntil { first.currentDocument == renamed }
        XCTAssertEqual(first.selectedID, tab, "还是这一个标签页")
        XCTAssertEqual(first.tabs.count, 1)
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), "# 甲\n\n改名前打的字。\n", "离开旧路径时存进了新地址")
        let opened = try XCTUnwrap(first.documentSession(for: renamed))
        XCTAssertTrue(opened === session, "旧路径不再有标签页指着它，按新路径借出的还是这个会话")
        try await settle()
        XCTAssertFalse(session.isClosed, "留在会话池里，没有被修剪掉")
        try await waitUntil { opened.isLoaded }
        appendTextWithoutKeyboard("新路径上打的字。\n", to: opened, in: first)

        await moves.migrate(in: shared)
        try await settle()
        let expected = "# 甲\n\n改名前打的字。\n新路径上打的字。\n"
        XCTAssertEqual(first.tabs.count, 1)
        XCTAssertEqual(first.currentDocument, renamed)
        XCTAssertTrue(first.documentSession(for: renamed) === session, "还是这个会话")
        XCTAssertFalse(opened.isClosed, "在新路径上取到的那一份没有被放弃")
        XCTAssertEqual(session.currentText, expected, "在新路径上打的字还在")
        XCTAssertEqual(shared.sessions.allSessionPaths(), [renamed], "会话池里只有这一个会话")

        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), expected)
    }

    /// 两个窗口各从一边打开：第一个窗口在移动之前就开着旧路径，挪进子文件夹以后、迁到新路径之前，第二个窗口从文件列表
    /// 打开新路径。两边是同一个会话，各打的字都在；这一小段里第二个窗口每次重新读都取得到它，迁完也不换；
    /// 迁完以后两个窗口都在新路径上，会话池里只有这一个会话，字存进新地址（作者 2026-12-17 定）。
    func testTwoWindowsOpeningTheOldAndNewPathsShareTheMovingSession() async throws {
        let app = try makeApp()
        let (store, shared, first, second) = (app.store, app.shared, app.first, app.second)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        let subfolder = try await store.createFolder(in: folder, named: "归档")
        let moves = HeldMoves()
        let session = try await openHoldingMoves(doc, in: first, app: app, moves: moves)
        appendTextWithoutKeyboard("第一个窗口打的字。\n", to: session, in: first)

        let movedURL = try XCTUnwrap(store.url(for: subfolder)).appending(path: "甲.md")
        try await coordinatedMove(originalURL, to: movedURL)
        try await waitUntil { moves.count == 1 && session.addressBeforeExternalMove != nil }
        await store.rescanAllWorkspacesAsync()
        let moved = "\(subfolder)/甲.md"
        XCTAssertTrue(store.isFile(moved))
        XCTAssertEqual(session.logicalPath, doc, "会话还没迁")

        // 第二个窗口只有一张空的起始页，从文件列表打开新路径就用掉它
        second.openFileFromFileTree(moved)
        XCTAssertEqual(second.currentDocument, moved)
        let opened = try XCTUnwrap(second.documentSession(for: moved))
        XCTAssertTrue(opened === session, "第二个窗口按新路径借出的是第一个窗口开着的那个会话")
        let secondLookups = SessionLookupWatcher(second, session: session)
        try await waitUntil { opened.isLoaded }
        appendTextWithoutKeyboard("第二个窗口打的字。\n", to: opened, in: second)
        XCTAssertTrue(first.documentSession(for: doc) === session, "第一个窗口按旧路径照样取得到")

        await moves.migrate(in: shared)
        try await settle()
        let expected = "# 甲\n\n第一个窗口打的字。\n第二个窗口打的字。\n"
        XCTAssertEqual(first.currentDocument, moved, "迁完以后两个窗口都在新路径上")
        XCTAssertEqual(second.currentDocument, moved)
        XCTAssertTrue(first.documentSession(for: moved) === session, "还是这个会话")
        XCTAssertTrue(second.documentSession(for: moved) === session)
        XCTAssertFalse(opened.isClosed, "第二个窗口取到的那一份没有被放弃")
        XCTAssertEqual(session.currentText, expected, "两个窗口打的字都在")
        XCTAssertEqual(shared.sessions.allSessionPaths(), [moved], "会话池里只有这一个会话")

        await secondLookups.finish()
        for sample in secondLookups.samples where sample.found !== session {
            XCTFail("第二个窗口按「\(sample.path ?? "nil")」没有取到这个会话（文件这时在 \(sample.fileURL.lastPathComponent)）")
        }
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: movedURL, encoding: .utf8), expected, "字存进新地址")
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
    }

    /// 按新路径只借出现在打开的就是那个文件的会话：两篇同时在搬（都还没迁），各自的新路径借出各自的会话；
    /// 同一个文件夹里没在搬的另一篇照常另开自己的会话，借不到正在搬的会话。迁完以后各在各的新路径上，一篇一个会话。
    func testOnlyTheFileAMovingSessionNowOpensBorrowsIt() async throws {
        let app = try makeApp()
        let (store, shared, first, second) = (app.store, app.shared, app.first, app.second)
        let jia = try await store.createDocument(in: folder, named: "甲")
        let bing = try await store.createDocument(in: folder, named: "丙")
        let yi = try await store.createDocument(in: folder, named: "乙")
        let jiaURL = try XCTUnwrap(store.url(for: jia))
        let bingURL = try XCTUnwrap(store.url(for: bing))
        let moves = HeldMoves()
        let jiaSession = try await openHoldingMoves(jia, in: first, app: app, moves: moves)
        let bingSession = try await openHoldingMoves(bing, in: first, inNewTab: true, app: app, moves: moves)

        // 两篇都在「文件」App 里改名，都还没迁
        let jiaMovedURL = jiaURL.deletingLastPathComponent().appending(path: "甲改名.md")
        let bingMovedURL = bingURL.deletingLastPathComponent().appending(path: "丙改名.md")
        try await coordinatedMove(jiaURL, to: jiaMovedURL)
        try await coordinatedMove(bingURL, to: bingMovedURL)
        try await waitUntil {
            moves.count == 2 && jiaSession.addressBeforeExternalMove != nil && bingSession.addressBeforeExternalMove != nil
        }
        await store.rescanAllWorkspacesAsync()
        let jiaMoved = "\(folder)/甲改名.md"
        let bingMoved = "\(folder)/丙改名.md"
        XCTAssertTrue(store.isFile(jiaMoved) && store.isFile(bingMoved) && store.isFile(yi))

        // 没在搬的乙：另开自己的会话
        XCTAssertNil(shared.sessions.existingSession(for: yi), "乙还没开过，借不到正在搬的会话")
        second.openFile(yi)
        let yiSession = try XCTUnwrap(second.documentSession(for: yi))
        XCTAssertFalse(yiSession === jiaSession || yiSession === bingSession, "乙不会借到正在搬的会话")
        XCTAssertTrue(shared.sessions.rawSession(for: yi) === yiSession, "乙另开了自己的会话")

        // 两篇的新路径各自借出各自的会话
        second.openFile(jiaMoved, inNewTab: true)
        XCTAssertTrue(second.documentSession(for: jiaMoved) === jiaSession)
        second.openFile(bingMoved, inNewTab: true)
        XCTAssertTrue(second.documentSession(for: bingMoved) === bingSession)
        XCTAssertTrue(shared.sessions.existingSession(for: jiaMoved) === jiaSession)
        XCTAssertTrue(shared.sessions.existingSession(for: bingMoved) === bingSession)

        await moves.migrate(in: shared)
        try await settle()
        XCTAssertEqual(first.tabs.map(\.documentPath), [jiaMoved, bingMoved])
        XCTAssertEqual(second.tabs.map(\.documentPath), [yi, jiaMoved, bingMoved])
        for win in [first, second] {
            XCTAssertTrue(win.documentSession(for: jiaMoved) === jiaSession)
            XCTAssertTrue(win.documentSession(for: bingMoved) === bingSession)
        }
        XCTAssertTrue(second.documentSession(for: yi) === yiSession)
        XCTAssertEqual(Set(shared.sessions.allSessionPaths()), [jiaMoved, bingMoved, yi], "一篇一个会话")
        XCTAssertFalse(jiaSession.isClosed || bingSession.isClosed || yiSession.isClosed)
    }

    // MARK: - 迁完之前又搬了一次（3E-6 补）

    /// 在「文件」App 里改名以后马上又挪进子文件夹，第一次的重新扫描还没完：两次移动通知都到了，一次都还没处理。
    /// 第一次的处理重新扫描完，按第一个新地址在索引里找不到它（文件已经又搬走了），会话现在打开的也已经不是那个地址：
    /// 这一次不迁、不判成在别处被删除（不出横幅），交给第二次。两次处理之间旧路径照样认得这个会话（搬走之前的地址还留着），
    /// 按最后的路径借出的也是它。第二次迁到最后的位置：没断开，还是这个会话，前后打的字都在，存进最后的地址
    /// （作者 2026-12-17 定）。
    func testMovedTwiceBeforeTheFirstMoveIsHandledEndsAtTheLastPlace() async throws {
        let app = try makeApp()
        let (store, shared, first) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        let subfolder = try await store.createFolder(in: folder, named: "归档")
        let moves = HeldMoves()
        let session = try await openHoldingMoves(doc, in: first, app: app, moves: moves)
        appendTextWithoutKeyboard("搬之前打的字。\n", to: session, in: first)
        let lookups = SessionLookupWatcher(first, session: session)

        // 改名，紧接着挪进子文件夹：两次通知都到了，都还没处理
        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        try await waitUntil { moves.count == 1 }
        let movedURL = try XCTUnwrap(store.url(for: subfolder)).appending(path: "甲改名.md")
        try await coordinatedMove(renamedURL, to: movedURL)
        try await waitUntil { moves.count == 2 }
        XCTAssertEqual(session.addressBeforeExternalMove?.lastPathComponent, "甲.md", "留着最早的那个地址")
        let moved = "\(subfolder)/甲改名.md"

        // 第一次的处理：索引里没有第一个新地址，不迁、不判删除，交给第二次
        await moves.migrateNext(in: shared)
        XCTAssertTrue(store.isFile(moved), "重新扫描完，文件列表里是最后的路径")
        XCTAssertFalse(store.isFile("\(folder)/甲改名.md"))
        XCTAssertNil(session.detachment, "没有判成在别处被删除，不出横幅")
        XCTAssertEqual(session.logicalPath, doc, "第一次不迁")
        XCTAssertNotNil(session.addressBeforeExternalMove, "搬走之前的地址留到第二次处理完")
        XCTAssertEqual(first.currentDocument, doc)
        XCTAssertTrue(first.documentSession(for: doc) === session, "两次处理之间旧路径照样认得这个会话")
        XCTAssertTrue(shared.sessions.existingSession(for: moved) === session, "按最后的路径借出的也是它")
        appendTextWithoutKeyboard("两次处理之间打的字。\n", to: session, in: first)

        // 第二次的处理：迁到最后的位置
        await moves.migrate(in: shared)
        try await settle()
        let expected = "# 甲\n\n搬之前打的字。\n两次处理之间打的字。\n"
        XCTAssertEqual(first.currentDocument, moved, "迁到最后的位置")
        XCTAssertTrue(first.documentSession(for: moved) === session, "还是这个会话")
        XCTAssertEqual(session.logicalPath, moved)
        XCTAssertNil(session.detachment, "没有和原件断开")
        XCTAssertNil(session.addressBeforeExternalMove, "处理完不再记着搬走之前的地址")
        XCTAssertFalse(session.isClosed)
        XCTAssertEqual(shared.sessions.allSessionPaths(), [moved], "会话池里只有这一个会话")
        XCTAssertEqual(session.currentText, expected, "前后打的字都在")

        await lookups.finish()
        XCTAssertFalse(lookups.samplesBeforeMigration(from: doc, movedTo: movedURL).isEmpty, "迁完之前重新读过")
        for sample in lookups.samples where sample.found !== session {
            XCTFail("按「\(sample.path ?? "nil")」没有取到这个会话（文件这时在 \(sample.fileURL.lastPathComponent)）")
        }

        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved, "没断开，存得进去")
        XCTAssertEqual(try String(contentsOf: movedURL, encoding: .utf8), expected, "字存进最后的地址")
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamedURL.path), "中间那个地址上没有冒出文件")
    }

    /// 改名以后马上又改回原来的名字（比如在「文件」App 里改完立刻撤销），第一次的重新扫描还没完。
    /// 第一次的处理按改过的名字找不到它，会话现在打开的又是原来的地址：不判删除，交给第二次；第二次看到它还在原路径上，不迁。
    /// 会话一直在原路径上、没断开，处理完不再记着搬走之前的地址，字存进原来的文件。
    func testRenamedAndRenamedBackBeforeTheFirstMoveIsHandledStaysPut() async throws {
        let app = try makeApp()
        let (store, shared, first) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        let moves = HeldMoves()
        let session = try await openHoldingMoves(doc, in: first, app: app, moves: moves)
        appendTextWithoutKeyboard("改名前打的字。\n", to: session, in: first)

        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        try await waitUntil { moves.count == 1 }
        try await coordinatedMove(renamedURL, to: originalURL)
        try await waitUntil { moves.count == 2 }

        await moves.migrateNext(in: shared)
        XCTAssertNil(session.detachment, "没有判成在别处被删除")
        XCTAssertTrue(first.documentSession(for: doc) === session)
        await moves.migrate(in: shared)
        try await settle()
        XCTAssertEqual(first.currentDocument, doc, "还在原路径上")
        XCTAssertEqual(session.logicalPath, doc)
        XCTAssertTrue(first.documentSession(for: doc) === session)
        XCTAssertNil(session.detachment, "没有和原件断开")
        XCTAssertNil(session.addressBeforeExternalMove, "处理完不再记着搬走之前的地址")
        XCTAssertEqual(shared.sessions.allSessionPaths(), [doc])

        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved, "没断开，存得进去")
        XCTAssertEqual(try String(contentsOf: originalURL, encoding: .utf8), "# 甲\n\n改名前打的字。\n", "字存进原来的文件")
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamedURL.path), "改过的名字上没有冒出文件")
    }

    /// 改名、又挪进子文件夹以后，第一个新名字马上被另一篇新放进来的文稿占了（第一次的重新扫描还没完）。
    /// 第一次的处理按第一个新地址在索引里找到的是那一篇，不是这个会话现在打开的文件：不迁过去，交给第二次；
    /// 第二次迁到最后的位置。占了名字的那一篇照常另开自己的会话，内容是它自己的，没被这个会话改写。
    func testAnotherFileTakingTheFirstNewNameDoesNotGetTheMovingSession() async throws {
        let app = try makeApp()
        let (store, shared, first) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        let subfolder = try await store.createFolder(in: folder, named: "归档")
        let moves = HeldMoves()
        let session = try await openHoldingMoves(doc, in: first, app: app, moves: moves)
        appendTextWithoutKeyboard("搬之前打的字。\n", to: session, in: first)

        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        try await waitUntil { moves.count == 1 }
        let movedURL = try XCTUnwrap(store.url(for: subfolder)).appending(path: "甲改名.md")
        try await coordinatedMove(renamedURL, to: movedURL)
        try await waitUntil { moves.count == 2 }
        try Data("另一篇。\n".utf8).write(to: renamedURL)
        let renamed = "\(folder)/甲改名.md"
        let moved = "\(subfolder)/甲改名.md"

        await moves.migrateNext(in: shared)
        XCTAssertTrue(store.isFile(renamed) && store.isFile(moved))
        XCTAssertEqual(session.logicalPath, doc, "没有迁到占了名字的那一篇的路径上")
        XCTAssertNil(shared.sessions.rawSession(for: renamed), "会话池里那个路径上没有它")
        await moves.migrate(in: shared)
        try await settle()
        XCTAssertEqual(first.currentDocument, moved, "迁到最后的位置")
        XCTAssertTrue(first.documentSession(for: moved) === session, "还是这个会话")
        XCTAssertNil(session.detachment)
        XCTAssertEqual(session.currentText, "# 甲\n\n搬之前打的字。\n")

        first.openFile(renamed, inNewTab: true)
        let other = try XCTUnwrap(first.documentSession(for: renamed), "占了名字的那一篇打得开")
        XCTAssertFalse(other === session, "另开自己的会话")
        try await waitUntil { other.isLoaded }
        XCTAssertEqual(other.currentText, "另一篇。\n")
        XCTAssertEqual(Set(shared.sessions.allSessionPaths()), [moved, renamed])

        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: movedURL, encoding: .utf8), "# 甲\n\n搬之前打的字。\n", "字存进最后的地址")
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), "另一篇。\n", "占了名字的那一篇没被改写")
    }

    /// 搬了以后真的没了，照旧判成在别处被删除（1B：标签页留在原页，横幅，字还在，旧地址上不会冒出文件）。
    /// 都是在第一次的处理还没做的时候发生的：乙改名以后又挪出了所有工作区（第二次的处理判）；丙改名以后又挪进了废纸篓
    /// （收到那次通知当时就判）；丁改名以后在别处被直接删掉、没有通知（会话现在打开的还是第一个新地址，第一次的处理判）。
    /// 钉的是原来的表现，改之前的实现上也是这样。两处不能让文件自己回来，否则测的就不是判删除了：字先存好再搬
    /// （会话停笔两秒自己存一次，存进已经删掉的地址就又冒出一个文件）；丁要等 UIDocument 把文件从改名那一次收回来
    /// 再删（收回来时文件不在，它当成被改名的那一方删掉了，自己存一份回去，见 `docs/pitfalls.md`）。
    func testMovedAndThenReallyGoneStillEndsAsDeleted() async throws {
        let app = try makeApp()
        let (store, shared, first) = (app.store, app.shared, app.first)
        let moves = HeldMoves()
        var docs: [(path: String, session: DocumentSession, originalURL: URL, renamedURL: URL, text: String)] = []
        for (index, name) in ["乙", "丙", "丁"].enumerated() {
            let path = try await store.createDocument(in: folder, named: name)
            let url = try XCTUnwrap(store.url(for: path))
            let session = try await openHoldingMoves(path, in: first, inNewTab: index > 0, app: app, moves: moves)
            appendTextWithoutKeyboard("\(name)搬之前打的字。\n", to: session, in: first)
            await letEditorReportEdits()
            let saved = await session.flushSaveIfNeeded()
            XCTAssertTrue(saved)
            XCTAssertFalse(session.document.hasUnsavedChanges, "\(name)存好了，UIDocument 上没有记着的改动")
            let renamedURL = url.deletingLastPathComponent().appending(path: "\(name)改名.md")
            docs.append((path, session, url, renamedURL, "# \(name)\n\n\(name)搬之前打的字。\n"))
        }
        for doc in docs {
            try await coordinatedMove(doc.originalURL, to: doc.renamedURL)
        }
        try await waitUntil { moves.count == 3 }
        // 让给改名的那一方期间 UIDocument 是禁编的，收回来、看过文件还在不在以后才放开
        try await waitUntil { docs.allSatisfy { !$0.session.document.documentState.contains(.editingDisabled) } }

        let outside = app.root.appending(path: "别处", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try await coordinatedMove(docs[0].renamedURL, to: outside.appending(path: "乙改名.md"))
        let trash = app.root.appending(path: ".Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try await coordinatedMove(docs[1].renamedURL, to: trash.appending(path: "丙改名.md"))
        try FileManager.default.removeItem(at: docs[2].renamedURL)
        try await waitUntil { moves.count == 4 && docs[1].session.isDetached }

        await moves.migrate(in: shared)
        try await settle()
        XCTAssertEqual(first.tabs.map(\.documentPath), docs.map(\.path), "标签页都留在原页")
        for doc in docs {
            let name = WorkspacePath.name(of: doc.path)
            XCTAssertEqual(doc.session.detachment, .deletedRemotely, "\(name)判成在别处被删除")
            XCTAssertEqual(doc.session.logicalPath, doc.path, "\(name)没有迁走")
            XCTAssertTrue(first.documentSession(for: doc.path) === doc.session, "\(name)照 1B 留着给用户另存或放弃")
            XCTAssertEqual(doc.session.currentText, doc.text, "\(name)的字还在")
            XCTAssertNil(doc.session.addressBeforeExternalMove, "\(name)不再记着搬走之前的地址")
            XCTAssertFalse(FileManager.default.fileExists(atPath: doc.originalURL.path), "\(name)搬走之前的地址上没有冒出文件")
            XCTAssertFalse(FileManager.default.fileExists(atPath: doc.renamedURL.path), "\(name)第一个新地址上没有冒出文件")
        }
        for doc in docs {
            await doc.session.discardAndCloseDocument()
        }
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

    /// 会话收到的移动通知先记下来、不马上迁，由测试决定什么时候迁（3E-6 补）。
    /// 窗口交给会话的移动回调一收到通知就去重新扫描、迁到新路径（`SharedAppStore.handleExternalDocumentMove`），
    /// 「重新扫描完、文件列表里已经有新路径、还没迁」只有一小段，测试插不进去；这里把迁移推后，测试自己先重新扫描一次，
    /// 就停在这一小段里。迁的时候调的和窗口交给的回调一样，按收到的先后迁。
    @MainActor
    private final class HeldMoves {
        private var pending: [(oldPath: String, newURL: URL)] = []
        var count: Int { pending.count }

        func hold(oldPath: String, newURL: URL) {
            pending.append((oldPath, newURL))
        }

        func migrate(in shared: SharedAppStore) async {
            let moves = pending
            pending.removeAll()
            for move in moves {
                await shared.handleExternalDocumentMove(oldPath: move.oldPath, newURL: move.newURL)
            }
        }

        /// 只处理最早收到的那一次，其余的留着：测试要在两次处理之间看一眼时用（3E-6 补，连着搬两次）。
        func migrateNext(in shared: SharedAppStore) async {
            guard !pending.isEmpty else { return }
            let move = pending.removeFirst()
            await shared.handleExternalDocumentMove(oldPath: move.oldPath, newURL: move.newURL)
        }
    }

    /// 照窗口取会话的做法（`WindowModel.documentSession(for:)`）先在会话池里开好这一篇，只是移动回调换成记下来（`HeldMoves`）；
    /// 再在窗口里打开它（池里已经有它，窗口取到的就是这个会话），等它载入完。
    private func openHoldingMoves(
        _ path: String,
        in win: WindowModel,
        inNewTab: Bool = false,
        app: App,
        moves: HeldMoves
    ) async throws -> DocumentSession {
        let store = app.store
        let url = try XCTUnwrap(store.url(for: path))
        let session = try XCTUnwrap(app.shared.sessions.session(
            for: path,
            windowID: win.windowID,
            fileURL: url,
            isStandaloneFile: false,
            preferences: EditorPreferences(),
            onOpenLink: { _, _, _ in },
            onShowToast: { _ in },
            onSaveError: { _ in },
            assetFolderSetting: { _ in nil },
            onFilesChanged: { Task { await store.rescanAllWorkspacesAsync() } },
            onDidMoveExternally: { oldPath, newURL in moves.hold(oldPath: oldPath, newURL: newURL) }
        ))
        win.openFile(path, inNewTab: inNewTab)
        XCTAssertEqual(win.currentDocument, path)
        XCTAssertTrue(win.documentSession(for: path) === session, "窗口取到的是池里的这个会话")
        try await waitUntil { session.isLoaded }
        return session
    }

    /// 往这个窗口的编辑器里加一段字，不经过键盘：直接改文本存储，写作工具、拖放、撤销改的也是这一层（规则 15）。
    private func appendTextWithoutKeyboard(_ text: String, to session: DocumentSession, in win: WindowModel) {
        let editor = session.editorController(for: win.windowID, preferences: EditorPreferences())
        let storage = editor.textView.textStorage
        storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: text)
    }

    /// 等编辑器把排在主队列上的「文本改了」交给会话：`EditorViewController` 在 `didProcessEditing` 里另起一轮主队列才通知会话，
    /// 会话这时才给 UIDocument 记一笔改动。改完马上存盘的话，存好以后又被记成有改动。
    private func letEditorReportEdits() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    /// 让排着队的任务（例如迁移时放弃另开的那个会话）跑完。
    private func settle() async throws {
        for _ in 0..<5 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(100))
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
