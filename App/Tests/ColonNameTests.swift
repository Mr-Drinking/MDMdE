// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 名字里有冒号的文件、文件夹。路径怎么分级、怎么写成文字在包里测（`WorkspacePathTests`），这里看磁盘、偏好、会话接起来以后：
/// 和别的名字一样用；名字长得像另一处的，各归各的。iCloud 冻结时在 `ICloudFreezeIntegrationTests`，收藏同步在 `FavoriteKeepingTests`。
@MainActor
final class ColonNameTests: XCTestCase {
    private struct App {
        let env: FolderEnvironment
        let store: WorkspaceStore
        let shared: SharedAppStore
        let window: WindowModel

        /// 磁盘上这个文件里写的什么，`path` 相对临时目录。没有为空。
        func text(_ path: String) -> String? { try? String(contentsOf: env.root.appending(path: path), encoding: .utf8) }
    }

    /// 同一个 `env` 再建一次就是重开 App。
    private func launch(_ env: FolderEnvironment) throws -> App {
        let cloud = env.root.appending(path: "Cloud", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        let store = WorkspaceStore(
            defaults: env.defaults, documentsDirectoryURL: env.documents, iCloudDocumentsDirectoryURL: cloud, localDeviceName: "iPhone",
            trashItem: { try FileManager.default.removeItem(at: $0) }, securityScope: env.ledger.system,
            newFolderID: TestFolderID.maker(env.defaults)
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, backupDirectory: env.root.appending(path: "Backups", directoryHint: .isDirectory))
        return App(env: env, store: store, shared: shared, window: WindowModel(shared: shared, isPrimaryWindow: true))
    }

    /// 新建、写字、改名、移动、复制、收藏、最近打开、搜索、地址栏、链接、删除，每一步都看磁盘上的结果。
    func testNamesWithColonsWorkLikeAnyOther() async throws {
        let env = try makeFolderEnvironment()
        var app = try launch(env), win = app.window
        win.requestCreate(.folder, in: WorkspacePath(.local))
        XCTAssertTrue(win.press("创建", input: "10:30 会议"))
        let folder: WorkspacePath = "10:30 会议", written = folder.appending("2026-12-27T12:12.md")
        try await waitUntil { app.store.isFolder(folder) }
        win.requestCreate(.file, in: folder)
        XCTAssertTrue(win.press("创建", input: "2026-12-27T12:12"))
        try await waitUntil { win.currentDocument == written }
        let session = try await loadedSession(written, in: win)
        session.applyExternalBatchReplacement("[去](12%3A30.md)\n")
        win.requestRename(written)
        XCTAssertTrue(win.press("重新命名", input: "a:b.md"))
        let renamed = folder.appending("a:b.md")
        try await waitUntil { win.currentDocument == renamed }
        XCTAssertEqual(app.text("Documents/10:30 会议/a:b.md"), "[去](12%3A30.md)\n", "没存的字先存好再改名")
        XCTAssertFalse(app.store.isFile(written))

        // 链接：编过码的、照原样写的都打得开，没有的新建在旁边
        for (link, name) in [("12%3A30.md", "12:30"), ("2026-12-27T12:12", "2026-12-27T12:12"), ("./c:d", "c:d")] {
            let target = folder.appending("\(name).md")
            win.openMarkdownLink(link, fromDocument: renamed)
            await win.linkLookup?.value
            win.confirmMissingLink(try XCTUnwrap(win.pendingMissingLocalLink, link))
            try await waitUntil(link) { win.currentDocument == target }
            XCTAssertEqual(app.text("Documents/10:30 会议/\(name).md"), "# \(name)\n\n", link)
            win.openFile(renamed)
            win.openMarkdownLink(link, fromDocument: renamed)
            XCTAssertEqual(win.currentDocument, target, link)
        }

        // 收藏得进、列得出、取消得掉，重开以后还在；最近打开、地址栏、搜索也找得到
        win.toggleFavorite(renamed)
        win.toggleFavorite(folder)
        XCTAssertEqual(win.favorites, [folder, renamed])
        win.openFile(renamed)
        let unsaved = try await loadedSession(renamed, in: win)
        unsaved.applyExternalBatchReplacement("[去](12%3A30.md)没存\n")
        _ = await unsaved.backUpNow()?.value
        app = try launch(env)
        win = app.window
        XCTAssertEqual(win.favorites, [folder, renamed])
        XCTAssertEqual(win.favorites.map(win.favoriteStatus), [.available, .available])
        XCTAssertEqual(win.recent.first, renamed)
        XCTAssertEqual(win.currentDocument, renamed, "标签页接得回来")
        try await waitUntil { app.shared.sessions.existingSession(for: renamed)?.isLoaded == true }
        let resumed = try XCTUnwrap(app.shared.sessions.existingSession(for: renamed))
        XCTAssertEqual(resumed.currentText, "[去](12%3A30.md)没存\n", "没存的字接回原件")
        XCTAssertTrue(resumed.canEdit)
        for text in ["Local://10:30 会议/a:b.md", "10:30 会议/a:b", "a:b.md"] { XCTAssertEqual(win.resolvePath(text), .document(renamed), text) }
        XCTAssertEqual(win.searchFiles("a:b"), [renamed])
        win.toggleFavorite(folder)
        XCTAssertEqual(win.favorites, [renamed])

        // 移动、复制、删除
        let box = try await app.store.createFolder(in: WorkspacePath(.iCloud), named: "箱:子")
        XCTAssertEqual(box, WorkspacePath(.iCloud, ["箱:子"]))
        resumed.applyExternalBatchReplacement("[去](12%3A30.md)移动前刚写\n")
        XCTAssertNotEqual(app.text("Documents/10:30 会议/a:b.md"), resumed.currentText + "\n", "还没存")
        win.move(paths: [renamed], toFolder: box)
        let moved = box.appending("a:b.md")
        try await waitUntil { win.currentDocument == moved }
        XCTAssertEqual(app.text("Cloud/箱:子/a:b.md"), "[去](12%3A30.md)移动前刚写\n", "先存好再移")
        XCTAssertEqual(win.favorites, [moved], "收藏跟着走")
        win.duplicate(path: moved)
        try await waitUntil { app.store.isFile(box.appending("a:b副本.md")) }
        win.requestDelete([moved])
        XCTAssertTrue(win.press("删除"))
        try await waitUntil { !app.store.isFile(moved) }
        XCTAssertEqual(app.store.children(of: box), [box.appending("a:b副本.md")])
        XCTAssertEqual(win.favorites, [])
        XCTAssertNil(win.currentDocument)

        // 地址栏里在列着的根文件夹下新建，它的名字像网址的协议也一样
        _ = try await app.store.createFolder(in: WorkspacePath(.local), named: "Q4:计划")
        win.createDocumentAtFullPath(try XCTUnwrap(win.suggestedNewDocumentPath(from: "Q4:计划/新稿")))
        try await waitUntil { win.currentDocument == "Q4:计划/新稿.md" }
        XCTAssertEqual(app.text("Documents/Q4:计划/新稿.md"), "# 新稿\n\n")
    }

    /// 本机的文件夹叫「iCloud:笔记」「External:资料」，iCloud 里正好有「笔记」，外面正好挂着「资料」，还有叫「Local:笔记」的：
    /// 打开、存盘、收藏、没存的字、改名、删除，各归各的，一处动了别处不动。
    func testFoldersNamedLikeOtherPlacesStayApart() async throws {
        let env = try makeFolderEnvironment()
        let places: [(path: WorkspacePath, file: String)] = [
            (WorkspacePath(.local, ["iCloud:笔记", "甲.md"]), "Documents/iCloud:笔记/甲.md"), (WorkspacePath(.local, ["笔记", "甲.md"]), "Documents/笔记/甲.md"),
            (WorkspacePath(.local, ["External:资料", "甲.md"]), "Documents/External:资料/甲.md"), (WorkspacePath(.iCloud, ["笔记", "甲.md"]), "Cloud/笔记/甲.md"),
            (WorkspacePath(.iCloud, ["Local:笔记", "甲.md"]), "Cloud/Local:笔记/甲.md"), ("External://资料/甲.md", "外面/资料/甲.md"),
        ]
        for (_, file) in places { try makeFolder(env, (file as NSString).deletingLastPathComponent, ["甲.md": "\(file)\n"]) }
        var app = try launch(env), win = app.window
        try await pick(env.root.appending(path: "外面/资料", directoryHint: .isDirectory), in: win)
        win.openPlacement = .newTab
        for (path, file) in places {
            win.openFile(path)
            let session = try await loadedSession(path, in: win)
            XCTAssertEqual(session.currentText, "\(file)\n")
            session.applyExternalBatchReplacement("\(file)存过\n")
            let saved = await session.flushSaveIfNeeded()
            XCTAssertTrue(saved, file)
            win.toggleFavorite(path)
        }
        for (_, file) in places { XCTAssertEqual(app.text(file), "\(file)存过\n") }
        XCTAssertEqual(win.favorites, places.map(\.path).reversed())
        XCTAssertEqual(win.tabs.compactMap(\.documentPath), places.map(\.path))

        // 没存的字备份好，重开以后各回各的
        for (path, file) in places {
            let session = try await loadedSession(path, in: win)
            session.applyExternalBatchReplacement("\(file)没存\n")
            _ = await session.backUpNow()?.value
        }
        app = try launch(env)
        win = app.window
        try await waitUntil { places.allSatisfy { app.shared.sessions.existingSession(for: $0.path)?.isLoaded == true } }
        XCTAssertEqual(win.tabs.compactMap(\.documentPath), places.map(\.path))
        XCTAssertEqual(win.favorites, places.map(\.path).reversed())
        for (path, file) in places {
            let session = try XCTUnwrap(app.shared.sessions.existingSession(for: path))
            XCTAssertEqual(session.currentText, "\(file)没存\n")
            XCTAssertTrue(session.canEdit, file)
        }

        // 本机的改名、删掉，别处同名的不跟着动
        win.requestRename(WorkspacePath(.local, ["iCloud:笔记"]))
        XCTAssertTrue(win.press("重新命名", input: "iCloud:日记"))
        let diary = WorkspacePath(.local, ["iCloud:日记", "甲.md"]), rest = places.map(\.path).filter { $0.scope != .local }
        try await waitUntil { app.store.isFile(diary) }
        win.requestDeleteRootFolder(WorkspacePath(.local, ["External:资料"]))
        XCTAssertTrue(win.press("删除"))
        try await waitUntil { !app.store.isFile(places[2].path) }
        XCTAssertEqual(win.tabs.compactMap(\.documentPath), [diary, places[1].path] + rest)
        XCTAssertEqual(win.favorites, ([diary, places[1].path] + rest).reversed())
        XCTAssertEqual(app.text("Documents/iCloud:日记/甲.md"), "Documents/iCloud:笔记/甲.md没存\n")
        for path in rest {
            XCTAssertTrue(app.store.isFile(path), path.address)
            XCTAssertEqual(app.shared.sessions.existingSession(for: path)?.canEdit, true, path.address)
        }
        for session in win.tabs.compactMap({ win.existingSession(for: $0) }) { await session.discardAndCloseDocument() }
    }
}
