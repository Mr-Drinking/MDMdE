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
/// 迁完、判成删除以后，会话不再按搬走之前的地址认旧路径（`DocumentSession.pendingExternalMove`）。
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
        XCTAssertNil(shared.sessions.existingSession(for: doc), "会话池里旧路径不再指着它")
        XCTAssertNil(session.pendingExternalMove, "迁完以后不再按搬走之前的地址认它")

        // 再挪进一个子文件夹（App 里建的）：上一次迁完清掉了旧地址，这一次按这一次搬走之前的地址认
        let subfolder = try await store.createFolder(in: folder, named: "归档")
        let movedURL = try XCTUnwrap(store.url(for: subfolder)).appending(path: "甲改名.md")
        try await coordinatedMove(renamedURL, to: movedURL)
        let moved = "\(subfolder)/甲改名.md"
        try await waitUntil { first.currentDocument == moved && second.currentDocument == moved }
        XCTAssertTrue(first.documentSession(for: moved) === session)
        XCTAssertTrue(second.documentSession(for: moved) === session)
        XCTAssertNil(shared.sessions.existingSession(for: renamed))
        XCTAssertNil(session.pendingExternalMove)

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
        XCTAssertNil(session.pendingExternalMove, "判成删除以后不再按搬走之前的地址认它")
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

    /// 会话何时接收和释放移动凭据（直接把移动通知交给会话，不真的搬文件）：
    /// 收到通知、交给上层迁移之前记下；迁完之前又搬了一次，只有最后的凭据有效；这次移动处理完、和原件断开、关掉都清掉。
    /// 没有上层来迁的（没有移动回调）不记，照旧只通知文件列表；已经和原件断开的不记；挪进废纸篓的直接判成删除，不记。
    func testOnlyTheLatestMoveTokenIsKeptUntilTheMoveIsHandled() async throws {
        let directory = URL.temporaryDirectory.appending(path: "mdmde.moveState.\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appending(path: "丙.md")
        try Data("丙。\n".utf8).write(to: original)
        let renamed = directory.appending(path: "丙改名.md")
        let movedAgain = directory.appending(path: "归档/丙改名.md")
        var handled: [URL] = []
        var filesChanged = 0
        func makeSession(handlesMoves: Bool) async -> DocumentSession {
            let session = DocumentSession(
                logicalPath: "笔记/丙.md", fileURL: original,
                preferences: EditorPreferences(), onOpenLink: { _, _, _ in }, onShowToast: { _ in }, onSaveError: { _ in },
                assetFolderSetting: { _ in nil }, onFilesChanged: { filesChanged += 1 },
                onDidMoveExternally: handlesMoves ? { handled.append($0.newURL) } : nil
            )
            await session.startOpening(snapshot: nil).value
            XCTAssertTrue(session.isLoaded)
            return session
        }

        let session = await makeSession(handlesMoves: true)
        XCTAssertNil(session.pendingExternalMove)
        session.document.deliverPresentedMove(to: renamed, sequence: session.document.issuePresentedMove())
        let firstMove = try XCTUnwrap(session.pendingExternalMove)
        XCTAssertEqual(firstMove.sessionID, session.id)
        XCTAssertEqual(firstMove.newURL, renamed)
        XCTAssertEqual(handled, [renamed])
        session.document.deliverPresentedMove(to: movedAgain, sequence: session.document.issuePresentedMove())
        XCTAssertNotEqual(session.pendingExternalMove?.sequence, firstMove.sequence)
        XCTAssertEqual(session.pendingExternalMove?.newURL, movedAgain)
        XCTAssertEqual(session.logicalPath, "笔记/丙.md")
        session.finishExternalMove()
        XCTAssertNil(session.pendingExternalMove, "这次移动处理完就清掉")

        // 和原件断开（判成删除）时清掉；断开了以后再收到移动通知也不记
        session.document.deliverPresentedMove(to: renamed, sequence: session.document.issuePresentedMove())
        XCTAssertEqual(session.pendingExternalMove?.newURL, renamed)
        session.markDeletedRemotely()
        XCTAssertNil(session.pendingExternalMove, "和原件断开时清掉")
        session.document.deliverPresentedMove(to: movedAgain, sequence: session.document.issuePresentedMove())
        XCTAssertNil(session.pendingExternalMove, "断开后不能再迁移")
        await session.discardAndCloseDocument()

        // 关掉时清掉：放弃改动关掉、存好关掉两条路
        let discarded = await makeSession(handlesMoves: true)
        discarded.document.deliverPresentedMove(to: renamed, sequence: discarded.document.issuePresentedMove())
        XCTAssertEqual(discarded.pendingExternalMove?.newURL, renamed)
        await discarded.discardAndCloseDocument()
        XCTAssertNil(discarded.pendingExternalMove, "放弃改动关掉时清掉")
        let closed = await makeSession(handlesMoves: true)
        closed.document.deliverPresentedMove(to: renamed, sequence: closed.document.issuePresentedMove())
        XCTAssertEqual(closed.pendingExternalMove?.newURL, renamed)
        let didClose = await closed.closeDocument()
        XCTAssertTrue(didClose)
        XCTAssertNil(closed.pendingExternalMove, "存好关掉时清掉")

        // 没有上层来迁的不记，照旧只通知文件列表重新扫描
        let unhandled = await makeSession(handlesMoves: false)
        let changesBefore = filesChanged
        unhandled.document.deliverPresentedMove(to: renamed, sequence: unhandled.document.issuePresentedMove())
        XCTAssertNil(unhandled.pendingExternalMove, "没有上层来迁，不记")
        XCTAssertEqual(filesChanged, changesBefore + 1)
        await unhandled.discardAndCloseDocument()

        // 挪进废纸篓：直接判成删除，不记，也不交给上层迁移
        let trashed = await makeSession(handlesMoves: true)
        let handledBefore = handled.count
        trashed.document.deliverPresentedMove(to: directory.appending(path: ".Trash/丙.md"), sequence: trashed.document.issuePresentedMove())
        XCTAssertEqual(trashed.detachment, .deletedRemotely)
        XCTAssertNil(trashed.pendingExternalMove, "挪进废纸篓的不记")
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

        // 改名；会话刚收到移动通知，还没迁。重新扫描完，文件列表里有了新路径
        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        try await waitUntil { moves.count == 1 && session.pendingExternalMove != nil }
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
        XCTAssertNil(session.pendingExternalMove)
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
        try await waitUntil { moves.count == 1 && session.pendingExternalMove != nil }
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
        try await waitUntil { moves.count == 1 && session.pendingExternalMove != nil }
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
            moves.count == 2 && jiaSession.pendingExternalMove != nil && bingSession.pendingExternalMove != nil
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
        XCTAssertTrue(shared.sessions.existingSession(for: yi) === yiSession, "乙另开了自己的会话")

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
    /// 这一次不迁、不判成在别处被删除（不出横幅），交给第二次。两次处理之间旧路径照样认得这个会话（标签页仍引用同一会话），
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
        XCTAssertEqual(session.logicalPath, doc, "连移时逻辑路径仍是出发点")
        let moved = "\(subfolder)/甲改名.md"

        // 第一次的处理：索引里没有第一个新地址，不迁、不判删除，交给第二次
        await moves.migrateNext(in: shared)
        XCTAssertTrue(store.isFile(moved), "重新扫描完，文件列表里是最后的路径")
        XCTAssertFalse(store.isFile("\(folder)/甲改名.md"))
        XCTAssertNil(session.detachment, "没有判成在别处被删除，不出横幅")
        XCTAssertEqual(session.logicalPath, doc, "第一次不迁")
        XCTAssertNotNil(session.pendingExternalMove, "第二次的凭据仍然有效")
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
        XCTAssertNil(session.pendingExternalMove, "处理完不再保留移动凭据")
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
    /// 会话一直在原路径上、没断开，处理完不再保留移动凭据，字存进原来的文件。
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
        XCTAssertNil(session.pendingExternalMove, "处理完不再保留移动凭据")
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
        XCTAssertNil(shared.sessions.existingSession(for: renamed), "会话池里那个路径上没有它")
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
            XCTAssertNil(doc.session.pendingExternalMove, "\(name)不再保留移动凭据")
            XCTAssertFalse(FileManager.default.fileExists(atPath: doc.originalURL.path), "\(name)搬走之前的地址上没有冒出文件")
            XCTAssertFalse(FileManager.default.fileExists(atPath: doc.renamedURL.path), "\(name)第一个新地址上没有冒出文件")
        }
        for doc in docs {
            await doc.session.discardAndCloseDocument()
        }
    }

    // MARK: - 前置 B：同一个路径上的不同原件、同一会话的不同路径

    /// 甲仍能在原页另存，乙接替其路径且能独立编辑。补救框不能放弃同路径上的乙。
    func testReviewReusingMovedPath() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let a = try await store.createDocument(in: folder, named: "甲")
        let b = try await store.createDocument(in: folder, named: "乙")
        let oldURL = try XCTUnwrap(store.url(for: a))
        let outside = app.root.appending(path: "移出去.md")
        win.openFile(a)
        let old = try await loadedSession(a, in: win)
        let oldTab = win.selectedID
        win.openFile(b, inNewTab: true)
        let incoming = try await loadedSession(b, in: win)
        let incomingTab = win.selectedID
        old.applyExternalBatchReplacement("甲的改动")
        try await coordinatedMove(oldURL, to: outside)
        try await waitUntil { old.isDetached }
        XCTAssertNil(shared.sessions.existingSession(for: a), "断开的会话立刻退出路径槽位")
        win.closeTab(oldTab)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let prompt = try XCTUnwrap(win.pendingUnsavedClose)
        try await coordinatedMove(incoming.fileURL, to: oldURL)
        try await waitUntil { incoming.logicalPath == a }
        try await settle()
        win.selectTab(incomingTab, animated: false)
        XCTAssertTrue(win.documentSession(for: a) === incoming)
        XCTAssertEqual(incoming.currentText, "# 乙\n\n")
        win.selectTab(oldTab, animated: false)
        XCTAssertTrue(win.documentSession(for: a) === old)
        XCTAssertEqual(old.currentText, "甲的改动")
        XCTAssertFalse(old.isClosed)
        XCTAssertTrue(old.document.isWriteBlocked)
        guard !old.isClosed else { return }

        win.resolveUnsavedClose(prompt, keepCopy: true)
        try await waitUntil { !win.tabs.contains { $0.id == oldTab } }
        XCTAssertTrue(old.isClosed)
        XCTAssertFalse(incoming.isClosed)
        XCTAssertTrue(win.documentSession(for: a) === incoming)
        XCTAssertEqual(win.selectedID, incomingTab)
        let copies = try FileManager.default.contentsOfDirectory(at: store.localCopyDestination.folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("未保存的更改") }
        XCTAssertEqual(try copies.map { try String(contentsOf: $0, encoding: .utf8) }, ["甲的改动\n"])
        XCTAssertEqual(try String(contentsOf: oldURL, encoding: .utf8), "# 乙\n\n")
        XCTAssertFalse(try String(contentsOf: outside, encoding: .utf8).contains("甲的改动"))
    }

    /// 原件的路径上直接新建同名文稿（没有乙的移动通知），在本窗口和另一窗口都应打开乙。
    func testNewFileAtDetachedPathOpensIndependentlyAndPrunesByIdentity() async throws {
        let app = try makeApp()
        let (store, shared, first, second) = (app.store, app.shared, app.first, app.second)
        let path = try await store.createDocument(in: folder, named: "旧稿")
        first.openFile(path)
        let old = try await loadedSession(path, in: first)
        let oldTab = first.selectedID
        old.applyExternalBatchReplacement("仅在旧会话中的文字")
        old.markDeletedRemotely()
        try Data("新原件\n".utf8).write(to: old.fileURL, options: .atomic)
        await store.rescanAllWorkspacesAsync()
        second.openFile(path)
        let fresh = try await loadedSession(path, in: second)
        XCTAssertFalse(fresh === old)
        XCTAssertEqual(fresh.currentText, "新原件\n")
        first.openFile(path, inNewTab: true)
        XCTAssertNotEqual(first.selectedID, oldTab)
        XCTAssertTrue(first.documentSession(for: path) === fresh)
        guard fresh !== old else { return }
        first.selectTab(oldTab, animated: false)
        let previousIDs = Set(first.tabs.map(\.id))
        first.duplicateTab(oldTab)
        let copy = try XCTUnwrap(first.tabs.first { !previousIDs.contains($0.id) })
        first.closeDetachedDocumentTab(oldTab, sessionID: fresh.id)
        XCTAssertTrue(first.tabs.contains { $0.id == oldTab }, "同名新稿的回调不能关掉断开的旧页")
        first.closeDetachedDocumentTab(oldTab, sessionID: old.id)
        first.selectTab(copy.id, animated: false)
        try await settle()
        XCTAssertTrue(first.documentSession(for: path) === old)
        first.closeDetachedDocumentTab(copy.id, sessionID: old.id)
        try await waitUntil { old.isClosed }
        XCTAssertFalse(fresh.isClosed)
        XCTAssertTrue(shared.sessions.existingSession(for: path) === fresh)
        XCTAssertEqual(try String(contentsOf: old.fileURL, encoding: .utf8), "新原件\n")
    }

    /// 模拟移动通知已到、扫描完成但会话尚未迁移。两个位置和两个父目录都必须经过同一套检查。
    func testReviewMovingConflictProtectsNewPath() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let from = try await store.createFolder(in: folder, named: "旧")
        let to = try await store.createFolder(in: folder, named: "新")
        let path = try await store.createDocument(in: from, named: "甲")
        let next = "\(to)/乙.md"
        let before = try XCTUnwrap(store.url(for: path))
        let after = try XCTUnwrap(store.url(for: to)).appending(path: "乙.md")
        let moves = HeldMoves()
        let draft = try await openHoldingMoves(path, in: win, app: app, moves: moves)
        try await coordinatedMove(before, to: after)
        try await waitUntil { moves.count == 1 }
        await store.rescanAllWorkspacesAsync()
        XCTAssertTrue(win.documentSession(for: next) === draft)
        draft.hasExternalConflict = true
        do {
            try await win.prepareForTransfer(next, expectedURL: after)
            XCTFail("拷贝或共享按新路径跳过了冲突会话")
        } catch let error as FileOperationBlocked {
            XCTAssertEqual(error.blockedBy?.sessionID, draft.id)
        }
        for prefix in [path, next, from, to] {
            do {
                try await shared.sessions.flushSaves(under: prefix)
                XCTFail("拷贝或共享跳过了冲突：\(prefix)")
            } catch let error as FileOperationBlocked {
                XCTAssertEqual(error.blockedBy?.reason, .conflict(hasLocalChanges: false), prefix)
            }
            do {
                try await shared.sessions.withClosedDocuments(at: [prefix]) { XCTFail("提前放行：\(prefix)") }
            } catch let error as FileOperationBlocked {
                XCTAssertEqual(error.blockedBy?.reason, .conflict(hasLocalChanges: false), prefix)
            }
        }
        draft.hasExternalConflict = false
        appendTextWithoutKeyboard("移动中的新输入。", to: draft, in: win)
        await letEditorReportEdits()
        try await win.prepareForTransfer(next, expectedURL: after)
        XCTAssertEqual(try String(contentsOf: after, encoding: .utf8), "# 甲\n\n移动中的新输入。\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: before.path))
        await moves.migrate(in: shared)
        XCTAssertTrue(win.documentSession(for: next) === draft)
    }

    /// 还没把旧页迁到新路径，原位置已经有人新建了文稿。重写路径不能带走新页或它的待办。
    func testReoccupiedSourceDoesNotFollowTheMovingSession() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let source = try await store.createDocument(in: folder, named: "甲")
        let oldURL = try XCTUnwrap(store.url(for: source))
        let next = "\(folder)/搬走.md"
        let target = oldURL.deletingLastPathComponent().appending(path: "搬走.md")
        let moves = HeldMoves()
        let original = try await openHoldingMoves(source, in: win, app: app, moves: moves)
        let originalTab = win.selectedID
        try await coordinatedMove(oldURL, to: target)
        try await waitUntil { moves.count == 1 }
        try Data("同名的新文件。\n".utf8).write(to: oldURL)
        await store.rescanAllWorkspacesAsync()
        XCTAssertNil(shared.sessions.existingSession(for: source))
        XCTAssertTrue(win.documentSession(for: source, tabID: originalTab) === original)
        win.openFile(source)
        XCTAssertNotEqual(win.selectedID, originalTab)
        let fresh = try await loadedSession(source, in: win)
        XCTAssertNotEqual(fresh.id, original.id)
        XCTAssertEqual(fresh.currentText, "同名的新文件。\n")
        win.pendingUTF8Convert = PendingDocumentAction(path: source, sessionID: fresh.id, revision: fresh.mutationRevision)
        await moves.migrate(in: shared)
        XCTAssertEqual(win.currentDocument, source)
        XCTAssertEqual(win.pendingUTF8Convert?.path, source)
        XCTAssertTrue(win.pendingUTF8Convert?.target(in: shared.sessions) === fresh)
        XCTAssertTrue(win.documentSession(for: source) === fresh)
        win.selectTab(originalTab, animated: false)
        XCTAssertEqual(win.currentDocument, next)
        XCTAssertTrue(win.documentSession(for: next) === original)
        XCTAssertTrue(shared.sessions.existingSession(for: source) === fresh)
        XCTAssertEqual(original.currentText, "# 甲\n\n")
    }

    /// 过期的移动、补救和重载确认不能按旧路径处理另一篇；文件操作的「打开文稿」则要能回到真正挡住它的那一篇。
    func testStaleTransactionsNeverReachTheReplacement() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let source = try await store.createDocument(in: folder, named: "甲")
        let oldURL = try XCTUnwrap(store.url(for: source))
        let moves = HeldMoves()
        let original = try await openHoldingMoves(source, in: win, app: app, moves: moves)
        let originalTab = win.selectedID
        let request = PendingDocumentAction(path: source, sessionID: original.id, revision: original.mutationRevision)
        original.applyExternalBatchReplacement("刚才的输入")
        try await coordinatedMove(oldURL, to: app.root.appending(path: "甲.md"))
        try await waitUntil { moves.count == 1 }
        original.markDeletedRemotely()
        win.closeTab(originalTab)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let prompt = try XCTUnwrap(win.pendingUnsavedClose)
        XCTAssertEqual(prompt.sessionID, original.id)
        try Data("乙的原文。\n".utf8).write(to: oldURL)
        await store.rescanAllWorkspacesAsync()
        win.openFile(source, inNewTab: true)
        let fresh = try await loadedSession(source, in: win)
        let freshTab = win.selectedID
        XCTAssertNil(request.target(in: shared.sessions))
        XCTAssertTrue(shared.sessions.existingSession(for: source) === fresh)
        do {
            try await shared.sessions.withClosedDocuments(at: [source]) { XCTFail("未保存的甲应该挡住这次文件操作") }
        } catch let blocked as FileOperationBlocked {
            XCTAssertEqual(blocked.blockedBy?.sessionID, original.id)
            win.openBlockingDocument(source, sessionID: blocked.blockedBy?.sessionID)
            XCTAssertEqual(win.selectedID, originalTab)
            XCTAssertTrue(win.documentSession(for: source) === original)
        }
        XCTAssertFalse(fresh.isClosed)
        win.closeDetachedDocumentTab(originalTab, sessionID: original.id)
        try await waitUntil { original.isClosed }
        win.selectTab(freshTab, animated: false)
        await moves.migrate(in: shared)
        win.resolveUnsavedClose(prompt, keepCopy: false)
        try await settle()
        XCTAssertTrue(win.documentSession(for: source) === fresh)
        XCTAssertFalse(fresh.isDetached || fresh.isClosed)
        XCTAssertEqual(fresh.currentText, "乙的原文。\n")
        XCTAssertEqual(try String(contentsOf: oldURL, encoding: .utf8), "乙的原文。\n")
    }

    /// 确认框批准的是出现时的那一版，不能把之后输入的字一起放弃。
    func testDiscardAsksAgainAfterANewerEdit() async throws {
        let app = try makeApp()
        let win = app.first
        let path = try await app.store.createDocument(in: folder, named: "甲")
        win.openFile(path)
        let session = try await loadedSession(path, in: win)
        session.applyExternalBatchReplacement("初稿")
        session.markDeletedRemotely()
        win.closeTab(win.selectedID)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let first = try XCTUnwrap(win.pendingUnsavedClose)
        appendTextWithoutKeyboard("后来改过的字", to: session, in: win)
        await letEditorReportEdits()
        win.resolveUnsavedClose(first, keepCopy: false)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let next = try XCTUnwrap(win.pendingUnsavedClose)
        XCTAssertEqual(next.sessionID, first.sessionID)
        XCTAssertNotEqual(next.mutationRevision, first.mutationRevision)
        XCTAssertEqual(session.currentText, "初稿后来改过的字")
        XCTAssertFalse(session.isClosed)
        win.resolveUnsavedClose(next, keepCopy: false)
        try await waitUntil { session.isClosed }
    }

    func testSearchShareAndOpenBlockingTargetTheRightSameNamedPage() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let a = try await store.createDocument(in: folder, named: "甲")
        let b = try await store.createDocument(in: folder, named: "乙")
        let source = try XCTUnwrap(store.url(for: a))
        win.openFile(a)
        let original = try await loadedSession(a, in: win)
        let oldTabID = win.selectedID
        original.applyExternalBatchReplacement("旧页的稿")
        original.markDeletedRemotely()
        let opener = win.currentTab
        try Data("替代稿\n".utf8).write(to: source, options: .atomic)
        await store.rescanAllWorkspacesAsync()
        XCTAssertNil(win.shareableDocumentURL(for: a, tabID: oldTabID, sessionID: original.id))
        win.openFile(b, inNewTab: true)
        let bSession = try await loadedSession(b, in: win)
        XCTAssertEqual(win.previousTrailOpener?.id, opener.id)
        XCTAssertEqual(win.trailDocumentText(a, opener: opener), "旧页的稿")
        bSession.hasExternalConflict = true
        win.openFile(a, atOneBasedLine: 7)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        XCTAssertEqual(original.liveTopLine(for: win.windowID), 0, "切页尚未成功，不能把搜索定位交给同名旧页")
        win.resolveUnsavedClose(try XCTUnwrap(win.pendingUnsavedClose), keepCopy: false)
        try await waitUntil { win.currentDocument == a }
        let replacement = try await loadedSession(a, in: win)
        let newID = win.selectedID
        XCTAssertNotEqual(replacement.id, original.id)
        XCTAssertEqual(replacement.currentText, "替代稿\n")
        XCTAssertEqual(replacement.liveTopLine(for: win.windowID), 6)
        XCTAssertEqual(win.shareableDocumentURL(for: a, tabID: newID, sessionID: replacement.id), source)
        win.closeDetachedDocumentTab(oldTabID, sessionID: original.id)
        try await waitUntil { shared.sessions.session(id: original.id) == nil }
        win.newTab(animated: false)
        win.openBlockingDocument(a, sessionID: original.id)
        XCTAssertEqual(win.currentPage, .startPage, "明确指向旧会话的提示不得打开另一篇")
        XCTAssertEqual(win.toastMessage, "挡住操作的文稿已经关闭。")
    }

    func testOutOfOrderPresenterDeliveryCannotOverwriteTheNewerMove() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let path = try await store.createDocument(in: folder, named: "甲")
        let moves = HeldMoves()
        let session = try await openHoldingMoves(path, in: win, app: app, moves: moves)
        let document = session.document
        let older = document.issuePresentedMove()
        let newer = document.issuePresentedMove()
        // 模拟已经移回到原址，但最早的协调通知最后进入主线程。
        document.deliverPresentedMove(to: document.fileURL, sequence: newer)
        let latest = try XCTUnwrap(session.pendingExternalMove)
        document.deliverPresentedMove(to: document.fileURL.deletingLastPathComponent().appending(path: "中间名.md"), sequence: older)
        document.deliverPresentedMove(to: app.root.appending(path: ".Trash/甲.md"), sequence: older)
        XCTAssertEqual(session.pendingExternalMove, latest)
        XCTAssertEqual(moves.count, 1)
        XCTAssertFalse(session.isDetached)
        await moves.migrate(in: shared)
        XCTAssertNil(session.pendingExternalMove)
        XCTAssertTrue(shared.sessions.existingSession(for: path) === session)
    }

    func testMovingBackReclaimsTheVacatedPathSlot() async throws {
        let app = try makeApp()
        let (store, shared, first, second) = (app.store, app.shared, app.first, app.second)
        let path = try await store.createDocument(in: folder, named: "归来")
        let source = try XCTUnwrap(store.url(for: path))
        let away = source.deletingLastPathComponent().appending(path: "暂住.md")
        let moves = HeldMoves()
        let original = try await openHoldingMoves(path, in: first, app: app, moves: moves)
        try await coordinatedMove(source, to: away)
        try await waitUntil { moves.count == 1 }
        try Data("短暂占用原址。\n".utf8).write(to: source)
        await store.rescanAllWorkspacesAsync()
        second.openFile(path)
        let interim = try await loadedSession(path, in: second)
        XCTAssertNotEqual(interim.id, original.id)
        interim.markDeletedRemotely()
        await shared.sessions.discardAndRemove(id: interim.id)
        try FileManager.default.removeItem(at: source)
        try await coordinatedMove(away, to: source)
        try await waitUntil { moves.count == 2 }
        await moves.migrate(in: shared)
        XCTAssertFalse(original.isDetached)
        XCTAssertNil(original.pendingExternalMove)
        XCTAssertTrue(shared.sessions.existingSession(for: path) === original, "迁回原址也必须重新取得路径槽位")
        second.newTab(page: .document(path), animated: false)
        XCTAssertTrue(second.documentSession(for: path) === original, "原址不能再开一个UIDocument")
    }

    func testUnrenderedReplacementTabDoesNotFollowTheOriginal() async throws {
        let app = try makeApp()
        let (store, shared, first, second) = (app.store, app.shared, app.first, app.second)
        let path = try await store.createDocument(in: folder, named: "甲")
        let source = try XCTUnwrap(store.url(for: path))
        let away = source.deletingLastPathComponent().appending(path: "已移动.md")
        let moves = HeldMoves()
        let original = try await openHoldingMoves(path, in: first, app: app, moves: moves)
        try await coordinatedMove(source, to: away)
        try await waitUntil { moves.count == 1 }
        try Data("同名新稿。\n".utf8).write(to: source)
        await store.rescanAllWorkspacesAsync()
        second.openFile(path)
        XCTAssertNil(second.sessionIDByTab[second.selectedID], "尚未渲染文稿页")
        await moves.migrate(in: shared)
        XCTAssertEqual(first.currentDocument, original.logicalPath)
        XCTAssertEqual(second.currentDocument, path)
        guard second.currentDocument == path else { return }
        let fresh = try await loadedSession(path, in: second)
        XCTAssertEqual(fresh.currentText, "同名新稿。\n")
        XCTAssertNotEqual(original.id, fresh.id)
    }

    func testUnscannedRootAddressAndMoveDestinationAreProtected() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let path = try await store.createDocument(in: folder, named: "甲")
        let source = try XCTUnwrap(store.url(for: path))
        let destination = store.documentsDirectoryURL.appending(path: "根散文件.md")
        let moves = HeldMoves()
        let session = try await openHoldingMoves(path, in: win, app: app, moves: moves)
        try await coordinatedMove(source, to: destination)
        try await waitUntil { moves.count == 1 }
        XCTAssertNil(store.url(for: "根散文件.md"))
        XCTAssertTrue(shared.sessions.existingSession(for: "根散文件.md") === session)
        session.hasExternalConflict = true
        do {
            try await shared.sessions.flushSaves(under: "根散文件.md")
            XCTFail("未索引的根散文件仍须经过冲突检查")
        } catch let blocked as FileOperationBlocked {
            XCTAssertEqual(blocked.blockedBy?.sessionID, session.id)
        }
        session.hasExternalConflict = false
        try await shared.sessions.withClosedDocuments(at: [path]) {
            await store.rescanAllWorkspacesAsync()
            XCTAssertTrue(shared.sessions.isBusy("根散文件.md"), "在途关页事务持有新址，不能因重扫漏锁")
            do {
                try await shared.sessions.flushSaves(under: "根散文件.md")
                XCTFail("共享不能抢占移动目标")
            } catch FileOperationBlocked.busy {}
        }
    }

    /// 用户在连移中途从已刷新的文件列表新开预览，第二次移动后中间名又被别的文件占用。
    func testPreviewOpenedAtIntermediateNameFollowsTheSessionToItsFinalName() async throws {
        let app = try makeApp()
        let (store, first, preview) = (app.store, app.first, app.second)
        let path = try await store.createDocument(in: folder, named: "起点")
        let moves = HeldMoves()
        let draft = try await openHoldingMoves(path, in: first, app: app, moves: moves)
        let directory = draft.fileURL.deletingLastPathComponent()
        let middleURL = directory.appending(path: "中间.md")
        let finalURL = directory.appending(path: "终点.md")
        let middle = "\(folder)/中间.md"
        let final = "\(folder)/终点.md"
        try await coordinatedMove(draft.fileURL, to: middleURL)
        try await waitUntil { moves.count == 1 }
        await store.rescanAllWorkspacesAsync()
        preview.openFile(middle, display: .preview, inNewTab: true)
        let tab = preview.selectedID
        XCTAssertTrue(preview.documentSession(for: middle) === draft)
        try await coordinatedMove(middleURL, to: finalURL)
        try await waitUntil { moves.count == 2 }
        try Data("新稿\n".utf8).write(to: middleURL)
        await moves.migrate(in: app.shared)
        XCTAssertEqual(first.currentDocument, final)
        XCTAssertEqual(preview.currentDocument, final)
        XCTAssertEqual(preview.selectedID, tab)
        XCTAssertEqual(preview.currentDisplay, .preview)
        XCTAssertTrue(preview.documentSession(for: final, tabID: tab) === draft)
        preview.openFile(middle, inNewTab: true)
        let other = try await loadedSession(middle, in: preview)
        XCTAssertNotEqual(other.id, draft.id)
        XCTAssertEqual(other.currentText, "新稿\n")
    }

    /// UIDocument更新fileURL是同步的，主线程收到移动通知则可能是下一轮。
    func testLookupBetweenPresenterMoveAndMainActorDelivery() async throws {
        let app = try makeApp()
        let path = try await app.store.createDocument(in: folder, named: "起点")
        let moves = HeldMoves()
        let session = try await openHoldingMoves(path, in: app.first, app: app, moves: moves)
        let destination = session.fileURL.deletingLastPathComponent().appending(path: "落点.md")
        let target = "\(folder)/落点.md"
        try FileManager.default.moveItem(at: session.fileURL, to: destination)
        session.document.presentedItemDidMove(to: destination)
        XCTAssertEqual(moves.count, 0)
        XCTAssertTrue(app.first.documentSession(for: path) === session, "原页在回调前也不能闪断")
        XCTAssertTrue(app.shared.sessions.existingSession(for: target) === session)
        try await waitUntil { moves.count == 1 }
        await moves.migrate(in: app.shared)
        XCTAssertTrue(app.first.documentSession(for: target) === session)
    }

    /// 外部改名后，马上在应用内对新址再改名。关稿不能吞掉外部迁移，迟来的通知也不能把页面改回中间名。
    func testInternalRenameDuringExternalMoveKeepsTheTabOnTheDocument() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let path = try await store.createDocument(in: folder, named: "起点")
        let moves = HeldMoves()
        let draft = try await openHoldingMoves(path, in: win, app: app, moves: moves)
        let tab = win.selectedID
        let middle = "\(folder)/中间.md"
        let final = "\(folder)/终点.md"
        let movedURL = draft.fileURL.deletingLastPathComponent().appending(path: "中间.md")
        try await coordinatedMove(draft.fileURL, to: movedURL)
        try await waitUntil { moves.count == 1 }
        await store.rescanAllWorkspacesAsync()
        appendTextWithoutKeyboard("在新址输入。", to: draft, in: win)
        await letEditorReportEdits()
        win.rename(path: middle, to: "终点.md")
        try await waitUntil { store.isFile(final) || win.pendingErrorAlert != nil }
        await moves.migrate(in: app.shared)
        XCTAssertNil(win.pendingErrorAlert)
        XCTAssertEqual(win.selectedID, tab)
        XCTAssertEqual(win.currentDocument, final)
        let url = try XCTUnwrap(store.url(for: final))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# 起点\n\n在新址输入。\n")
        XCTAssertFalse(store.isFile(path) || store.isFile(middle))
    }

    /// 已另存的甲可留在原页查看。此时对乙改名或删除不应关掉甲或把甲的标签页改绑给乙。
    func testRenamingReplacementDoesNotCloseTheDetachedPage() async throws {
        let app = try makeApp()
        let (store, first, second) = (app.store, app.first, app.second)
        let path = try await store.createDocument(in: folder, named: "同名")
        first.openFile(path)
        let original = try await loadedSession(path, in: first)
        original.applyExternalBatchReplacement("甲的输入")
        let url = original.fileURL
        try await coordinatedMove(url, to: app.root.appending(path: "移出.md"))
        try await waitUntil { original.isDetached }
        let saved = await first.saveLocalCopy(of: original, beforeLeaving: false)
        XCTAssertTrue(saved)
        try Data("乙的原文\n".utf8).write(to: url)
        await store.rescanAllWorkspacesAsync()
        second.openFile(path)
        let incoming = try await loadedSession(path, in: second)
        XCTAssertNotEqual(incoming.id, original.id)
        second.rename(path: path, to: "新名字.md")
        let renamed = "\(folder)/新名字.md"
        try await waitUntil { second.currentDocument == renamed || second.pendingErrorAlert != nil }
        XCTAssertNil(second.pendingErrorAlert)
        XCTAssertEqual(first.currentDocument, path)
        XCTAssertTrue(first.existingSession(for: first.currentTab) === original)
        XCTAssertFalse(original.isClosed)
        XCTAssertEqual(original.currentText, "甲的输入")
        let fresh = try await loadedSession(renamed, in: second)
        XCTAssertEqual(fresh.currentText, "乙的原文\n")
    }

    /// 在重扫完成前，旧父目录触发的存盘也不能把本地输入写到工作区外的文件上。
    func testPendingMoveOutsideDoesNotFlushToTheRemovedOriginal() async throws {
        let app = try makeApp()
        let path = try await app.store.createDocument(in: folder, named: "不写回")
        let moves = HeldMoves()
        let draft = try await openHoldingMoves(path, in: app.first, app: app, moves: moves)
        draft.applyExternalBatchReplacement("只应保留在旧页")
        let outside = app.root.appending(path: "移走的文稿.md")
        try await coordinatedMove(draft.fileURL, to: outside)
        try await waitUntil { moves.count == 1 }
        do {
            try await app.shared.sessions.flushSaves(under: folder)
            XCTFail("移动尚未确认，不能把未存输入写到工作区外")
        } catch is FileOperationBlocked {}
        await moves.migrate(in: app.shared)
        XCTAssertTrue(draft.isDetached)
        XCTAssertTrue(draft.hasUnkeptChanges)
        XCTAssertEqual(draft.currentText, "只应保留在旧页")
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "# 不写回\n\n")
        XCTAssertTrue(app.first.existingSession(for: app.first.currentTab) === draft)
    }

    func testPruningCannotDiscardAnUnclaimedDetachedDraft() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let path = try await store.createDocument(in: folder, named: "缓存")
        // 没有页面时留在池里的会话也会收到删除通知。修剪缓存没有用户放弃的授权。
        let draft = try await loadedSession(path, in: win)
        draft.applyExternalBatchReplacement("尚未另存")
        draft.markDeletedRemotely()
        shared.pruneAllUnusedSessions()
        try await settle()
        XCTAssertTrue(shared.sessions.session(id: draft.id) === draft)
        XCTAssertNil(shared.sessions.existingSession(for: path))
        win.openBlockingDocument(path, sessionID: draft.id)
        XCTAssertTrue(win.existingSession(for: win.currentTab) === draft)
        XCTAssertEqual(win.currentText(of: path), "尚未另存")
    }

    // MARK: - 2026-12-18 审计补的回归

    /// 改名以后马上改回原名：路径没变，原址上的就是这一篇。这篇的文件列表剪贴板、大纲面板留着，
    /// 不当成原址被另一篇占了（修之前两样都被清掉）。
    func testRenamedBackKeepsTheClipboardAndSheetOfThatDocument() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        let moves = HeldMoves()
        _ = try await openHoldingMoves(doc, in: win, app: app, moves: moves)
        win.setFileClipboard(.copy, path: doc)
        win.activeSheet = .outline(doc)
        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        try await waitUntil { moves.count == 1 }
        try await coordinatedMove(renamedURL, to: originalURL)
        try await waitUntil { moves.count == 2 }
        await moves.migrate(in: shared)
        try await settle()
        XCTAssertEqual(win.currentDocument, doc)
        XCTAssertEqual(win.fileClipboard?.path, doc, "原地没动，剪贴板留着")
        XCTAssertEqual(win.activeSheet, .outline(doc), "原地没动，大纲面板留着")
    }

    /// 同一篇开着编辑页和预览页，在文件列表里「复制」它（先存好关掉再复制）。前台页重开会话以后，
    /// 后台的预览页也认这个新会话，不再记着已关掉的那一个；「共享…」「导出」轻点时按标签页取到的也是它。
    func testDuplicatingAnOpenDocumentRebindsItsOtherTabs() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "复制源")
        win.openFile(doc)
        let closed = try await loadedSession(doc, in: win)
        let editTab = win.selectedID
        win.showPreview(.newTab, allowsSplit: false)
        let previewTab = win.selectedID
        XCTAssertNotEqual(previewTab, editTab)
        XCTAssertTrue(win.documentSession(for: doc, tabID: previewTab) === closed)
        win.selectTab(editTab, animated: false)
        win.duplicate(path: doc)
        try await waitUntil { shared.sessions.session(id: closed.id) == nil }
        let reopened = try XCTUnwrap(win.documentSession(for: doc, tabID: editTab))
        XCTAssertNotEqual(reopened.id, closed.id)
        let preview = try XCTUnwrap(win.tabs.first { $0.id == previewTab })
        XCTAssertTrue(win.existingSession(for: preview) === reopened, "后台预览页认得新会话")
        XCTAssertTrue(win.canShareDocument(doc, inTab: preview))
        XCTAssertTrue(win.menuSession(for: doc, inTab: previewTab) === reopened)
    }

    /// 移动没确认时打的字：当时排的自动保存因为写盘暂停落空。迁完以后不等下一次输入，自己存进新地址。
    func testEditsDuringAPendingMoveAreSavedOnceTheMoveIsConfirmed() async throws {
        let app = try makeApp()
        let doc = try await app.store.createDocument(in: folder, named: "途中")
        let url = try XCTUnwrap(app.store.url(for: doc))
        let moves = HeldMoves()
        let session = try await openHoldingMoves(doc, in: app.first, app: app, moves: moves)
        let renamedURL = url.deletingLastPathComponent().appending(path: "途中改名.md")
        try await coordinatedMove(url, to: renamedURL)
        try await waitUntil { moves.count == 1 }
        appendTextWithoutKeyboard("移动途中打的字。\n", to: session, in: app.first)
        await letEditorReportEdits()
        // 等停笔两秒后的那一次自动保存因为写盘暂停落空
        try await Task.sleep(for: .milliseconds(2300))
        XCTAssertTrue(session.hasUnsavedChanges)
        await moves.migrate(in: app.shared)
        try await waitUntil { !session.hasUnsavedChanges }
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), "# 途中\n\n移动途中打的字。\n")
    }

    /// 移动没确认时确认「转为UTF-8并编辑」：字没变，只有改动标记，当时记不上。迁完以后照样用UTF-8写回新地址。
    func testConvertingToUTF8DuringAPendingMoveIsWrittenAfterTheMove() async throws {
        let app = try makeApp()
        let doc = try await app.store.createDocument(in: folder, named: "旧编码")
        let url = try XCTUnwrap(app.store.url(for: doc))
        try XCTUnwrap("原文。\n".data(using: .utf16)).write(to: url)
        let moves = HeldMoves()
        let session = try await openHoldingMoves(doc, in: app.first, app: app, moves: moves)
        XCTAssertTrue(session.requiresUTF8Conversion)
        let renamedURL = url.deletingLastPathComponent().appending(path: "旧编码改名.md")
        try await coordinatedMove(url, to: renamedURL)
        try await waitUntil { moves.count == 1 }
        session.confirmConvertToUTF8AndEdit()
        XCTAssertFalse(session.requiresUTF8Conversion)
        XCTAssertTrue(session.hasUnsavedChanges, "转换算一笔没存的改动")
        await moves.migrate(in: app.shared)
        try await waitUntil { (try? String(contentsOf: renamedURL, encoding: .utf8)) == "原文。\n" }
    }

    /// 移动没确认时关这一页：不是存不进去，不弹补救框问放弃，提示稍后再试，页和字都留着；共享也一样。
    /// 迁完以后再关，照常存进新地址、关掉。
    func testClosingDuringAPendingMoveAsksToRetryInsteadOfOfferingToDiscard() async throws {
        let app = try makeApp()
        let win = app.first
        let doc = try await app.store.createDocument(in: folder, named: "关页")
        let url = try XCTUnwrap(app.store.url(for: doc))
        let moves = HeldMoves()
        let session = try await openHoldingMoves(doc, in: win, app: app, moves: moves)
        session.applyExternalBatchReplacement("没存的字。\n")
        let renamedURL = url.deletingLastPathComponent().appending(path: "关页改名.md")
        try await coordinatedMove(url, to: renamedURL)
        try await waitUntil { moves.count == 1 }
        let tabID = win.selectedID
        win.closeTab(tabID)
        try await waitUntil { win.toastMessage != nil }
        XCTAssertEqual(win.toastMessage, "“关页.md”正在移动，请稍后再试。")
        XCTAssertNil(win.pendingUnsavedClose, "不弹补救框")
        XCTAssertTrue(win.tabs.contains { $0.id == tabID })
        XCTAssertEqual(session.currentText, "没存的字。\n")
        do {
            try await app.shared.sessions.flushSaves(under: doc)
            XCTFail("移动没确认，共享要等一等")
        } catch FileOperationBlocked.moving {}
        await moves.migrate(in: app.shared)
        win.closeTab(tabID)
        try await waitUntil { !win.tabs.contains { $0.id == tabID } }
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), "没存的字。\n")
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
        private var pending: [ExternalDocumentMove] = []
        var count: Int { pending.count }

        func hold(_ move: ExternalDocumentMove) {
            pending.append(move)
        }

        func migrate(in shared: SharedAppStore) async {
            let moves = pending
            pending.removeAll()
            for move in moves {
                await shared.handleExternalDocumentMove(move)
            }
        }

        /// 只处理最早收到的那一次，其余的留着：测试要在两次处理之间看一眼时用（3E-6 补，连着搬两次）。
        func migrateNext(in shared: SharedAppStore) async {
            guard !pending.isEmpty else { return }
            let move = pending.removeFirst()
            await shared.handleExternalDocumentMove(move)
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
            preferences: EditorPreferences(),
            onOpenLink: { _, _, _ in },
            onShowToast: { _ in },
            onSaveError: { _ in },
            assetFolderSetting: { _ in nil },
            onFilesChanged: { Task { await store.rescanAllWorkspacesAsync() } },
            onDidMoveExternally: { moves.hold($0) }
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
