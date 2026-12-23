// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import XCTest
@testable import MDMdE

/// 修复重构计划 3C：窗口里各个等用户回答的请求都记着路径。它问的文稿、文件夹在别的窗口里被改名、移走、删掉，
/// 或者 iCloud 云盘关掉以后，这个请求不能照旧路径做下去：要么落空，要么落到后来占了这个路径的另一个项目上。
@MainActor
final class WindowPendingRequestTests: XCTestCase {

    // MARK: - 补救框

    /// 补救框开着的时候，这篇文稿在另一个窗口里被删了。删之前会话已经存好关掉（存不进的话删除会被挡住），
    /// 补救框没有对象了：收起来，不留一个点了「存一份」却什么都不做的框。
    func testRemedyPromptClosesWhenItsDocumentIsDeletedInAnotherWindow() async throws {
        let app = try makeApp()
        let (store, first, second) = (app.store, app.first, app.second)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let other = try await store.createDocument(in: folder, named: "乙")
        let url = try XCTUnwrap(store.url(for: doc))

        first.openFile(doc)
        let session = try await loadedSession(doc, in: first)
        session.applyExternalBatchReplacement("没保存的改动。")
        try Data("别处的改动。\n".utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: url.path)

        // 同标签换文稿：有冲突，离不开
        first.openFile(other)
        try await waitUntil { first.pendingUnsavedClose != nil }
        XCTAssertEqual(first.pendingUnsavedClose?.path, doc)
        XCTAssertEqual(first.pendingUnsavedClose?.reason, .conflict(hasLocalChanges: true))
        try await waitUntil { !first.isSavingBeforeClose }

        // 框还开着，用户到另一个窗口里处理了冲突（保留本机的版本，改动存进了原件），接着把这篇删了
        await session.resolveConflictByKeepingLocal()
        XCTAssertFalse(session.hasExternalConflict)
        second.pendingDeleteRequest = second.makeDeleteRequest([doc], permanently: true)
        second.confirmDelete(try XCTUnwrap(second.pendingDeleteRequest))
        try await waitUntil { !store.isFile(doc) && first.currentPage == .startPage }

        XCTAssertTrue(session.isClosed, "删除之前会话已经存好关掉")
        XCTAssertNil(first.pendingUnsavedClose, "它问的那篇文稿已经删了，补救框要收起")
        XCTAssertNil(first.pendingErrorAlert)
    }

    /// 补救框回答的是「存一份」，会话却已经不在了：没有东西可以另存。要说清楚，不能什么都不做就接着关标签页，
    /// 让用户以为存下了。
    func testSavingACopyOfAClosedDocumentSaysSoInsteadOfPretending() async throws {
        let app = try makeApp()
        let (store, first) = (app.store, app.first)
        let doc = try await store.createDocument(in: folder, named: "甲")
        var retried = false
        first.openFile(doc)
        let tabID = first.selectedID
        let session = try XCTUnwrap(first.documentSession(for: doc))
        let stale = PendingUnsavedClose(
            path: doc, sessionID: session.id, mutationRevision: 0, tabIDs: [tabID],
            reason: .saveFailed, retry: { retried = true }
        )
        await first.sessions.discardAndWait(id: session.id, revision: session.mutationRevision)
        first.ask(.unsavedClose(stale))
        first.resolveUnsavedClose(stale, keepCopy: true)
        try await waitUntil { first.pendingErrorAlert != nil }
        XCTAssertEqual(first.pendingErrorAlert?.title, "无法另存")
        XCTAssertNil(first.toastMessage, "没有另存，不能提示「已另存」")
        XCTAssertFalse(retried, "没存成就不接着关标签页")
        let copies = (try? FileManager.default.contentsOfDirectory(at: store.builtInRootURL, includingPropertiesForKeys: nil)) ?? []
        XCTAssertFalse(copies.contains { $0.lastPathComponent.contains(" (未保存的更改 ") })

        // 放弃改动不需要会话还在：照常接着做原来的事
        first.pendingErrorAlert = nil
        first.ask(.unsavedClose(PendingUnsavedClose(
            path: stale.path, sessionID: stale.sessionID, mutationRevision: 0, tabIDs: [tabID], retry: stale.retry
        )))
        first.resolveUnsavedClose(try XCTUnwrap(first.pendingUnsavedClose), keepCopy: false)
        try await waitUntil { retried }
        XCTAssertNil(first.pendingErrorAlert)
    }

    // MARK: - 问的是一个现有项目的确认框

    /// 删除确认框开着的时候，另一个窗口把一篇同名文稿移进来、替换掉了它问的那一篇。
    /// 这个路径上现在是另一篇文稿，确认框再点「删除」删掉的就是刚移进来的那一篇。
    func testDeleteConfirmationDoesNotFallOnTheDocumentThatReplacedIt() async throws {
        let trash = URL.temporaryDirectory.appending(path: "mdmde.trash.\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: trash) }
        let app = try makeApp(trashItem: { url in
            try FileManager.default.moveItem(at: url, to: trash.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)"))
        })
        let (store, first, second) = (app.store, app.first, app.second)
        let folderA = try await store.createFolder(in: folder, named: "来源")
        let folderB = try await store.createFolder(in: folder, named: "目标")
        let incoming = try await store.createDocument(in: folderA, named: "同名")
        let existing = try await store.createDocument(in: folderB, named: "同名")
        try Data("新稿\n".utf8).write(to: try XCTUnwrap(store.url(for: incoming)))
        try Data("旧稿\n".utf8).write(to: try XCTUnwrap(store.url(for: existing)))

        first.requestDelete([existing])
        XCTAssertEqual(first.pendingDeleteRequest?.paths, [existing])

        second.move(paths: [incoming], toFolder: folderB, policy: .replace)
        try await waitUntil { !store.isFile(incoming) }
        XCTAssertNil(second.pendingErrorAlert)
        XCTAssertEqual(store.readTextFromDisk(at: existing), "新稿\n")

        XCTAssertNil(first.pendingDeleteRequest, "它问的那一篇已经被替换掉了，确认框要收起")
        // 确认框还在的话（旧实现），点「删除」
        if let staleRequest = first.pendingDeleteRequest {
            first.confirmDelete(staleRequest)
            try await Task.sleep(for: .milliseconds(400))
        }
        XCTAssertEqual(store.readTextFromDisk(at: existing), "新稿\n", "刚移进来的那一篇不能被这个确认框删掉")
    }

    /// 两个外部文件夹同名，列表里是「笔记」和「笔记 2」。「移除笔记？」的确认框开着的时候，另一个窗口先把「笔记」移除了，
    /// 「笔记 2」顶上来改叫「笔记」。确认框再点「移除」，移掉的就是另一个文件夹。
    func testRemoveWorkspaceConfirmationDoesNotFallOnTheWorkspaceThatTookItsName() async throws {
        let app = try makeApp()
        let (store, first, second) = (app.store, app.first, app.second)
        let base = URL.temporaryDirectory.appending(path: "mdmde.dupext.\(UUID().uuidString)", directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        let dir1 = base.appending(path: "A/笔记", directoryHint: .isDirectory)
        let dir2 = base.appending(path: "B/笔记", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        try Data("# 1\n".utf8).write(to: dir1.appending(path: "a.md"))
        try Data("# 2\n".utf8).write(to: dir2.appending(path: "b.md"))
        let ws1 = try await store.mountExternalFolder(url: dir1)
        let ws2 = try await store.mountExternalFolder(url: dir2)
        _ = store.consumeExternalNameChanges().renamed
        XCTAssertNotEqual(ws1.name, ws2.name)

        first.requestRemoveWorkspace(named: ws1.name)
        let stale = try XCTUnwrap(first.pendingRemoveWorkspace)
        let third = WindowModel(shared: app.shared, isPrimaryWindow: false)
        third.requestRemoveWorkspace(named: ws2.name)
        XCTAssertEqual(third.pendingRemoveWorkspace?.workspaceID, ws2.id)
        second.removeWorkspace(named: ws1.name)
        try await waitUntil { store.isFile("\(ws1.name)/b.md") }
        // 问的那个还在，只是顶上来换了名字：标题里写的是旧名字，也收起
        try await waitUntil { third.pendingRemoveWorkspace == nil }
        XCTAssertTrue(store.workspaces.contains { $0.id == ws2.id })
        XCTAssertNil(store.workspace(named: ws2.name), "剩下的那个文件夹顶上来，用了被移除的那个的名字")

        XCTAssertNil(first.pendingRemoveWorkspace, "它问的那个文件夹已经移除了，确认框要收起")
        // 点「移除」和收起撞在一起，后到的不算；就算先到，按ID也移除不到另一个文件夹
        first.confirmRemoveWorkspace(stale)
        first.ask(.removeWorkspace(stale))
        first.confirmRemoveWorkspace(stale)
        try await waitUntil { first.pendingErrorAlert != nil }
        XCTAssertEqual(first.pendingErrorAlert?.title, "无法移除工作区")
        XCTAssertTrue(store.isFile("\(ws1.name)/b.md"), "另一个文件夹不能被这个确认框移除")

        // 列表里多了别的文件夹，问的这个没变，留着
        first.requestRemoveWorkspace(named: ws1.name)
        XCTAssertEqual(first.pendingRemoveWorkspace?.workspaceID, ws2.id)
        second.mountFolder(url: dir1, replacingWorkspaceID: nil)
        try await waitUntil { store.workspaces.filter(\.isExternalBookmark).count == 2 }
        XCTAssertNotNil(first.pendingRemoveWorkspace)
        // 没变的，按下去正好移除它
        first.dismissFirstDialog()
        XCTAssertTrue(first.press("移除"))
        try await waitUntil { !store.workspaces.contains { $0.id == ws2.id } }
        XCTAssertEqual(store.workspaces.filter(\.isExternalBookmark).count, 1)
        XCTAssertTrue(first.dialogs.all.isEmpty)
    }

    func testReauthorizingAnEarlierWorkspaceShiftsDuplicateNamesInOneBatch() async throws {
        let app = try makeApp()
        let (store, shared, first, second) = (app.store, app.shared, app.first, app.second)
        let root = URL.temporaryDirectory.appending(path: "mdmde.shift.\(UUID().uuidString)", directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var sources: [WorkspaceRecord] = []
        for (index, relative) in ["A/Other", "B/Notes", "C/Notes"].enumerated() {
            let url = root.appending(path: relative)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try Data("# \(index)\n".utf8).write(to: url.appending(path: "共同文件名.md"))
            sources.append(try await store.mountExternalFolder(url: url))
        }
        let b = "\(sources[1].name)/共同文件名.md"
        let c = "\(sources[2].name)/共同文件名.md"
        first.openFile(b)
        second.openFile(c)
        let bSession = try XCTUnwrap(first.documentSession(for: b))
        let cSession = try XCTUnwrap(second.documentSession(for: c))
        try await waitUntil { bSession.isLoaded && cSession.isLoaded }
        shared.replaceFavorites([b, c])
        let replacement = root.appending(path: "A/Notes")
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: true)
        first.mountFolder(url: replacement, replacingWorkspaceID: sources[0].id)
        let bNew = c
        let cNew = "\(WorkspacePath.deviceLogicalRoot(forFolderName: "Notes 3"))/共同文件名.md"
        try await waitUntil { store.isFile(cNew) }
        try await waitUntil { cSession.logicalPath == cNew || bSession.isDetached }
        XCTAssertFalse(bSession.isDetached || cSession.isDetached)
        XCTAssertEqual(first.currentDocument, bNew)
        XCTAssertEqual(second.currentDocument, cNew)
        XCTAssertTrue(first.documentSession(for: bNew) === bSession)
        XCTAssertTrue(second.documentSession(for: cNew) === cSession)
        XCTAssertEqual(shared.favorites, [bNew, cNew], "不能把已改过一次的路径接着改第二次")
        XCTAssertEqual(bSession.currentText, "# 1\n")
        XCTAssertEqual(cSession.currentText, "# 2\n")
    }

    /// 改名、移动、删除广播过来时，哪些请求收起、哪些跟着改、哪些不动。
    func testRequestsFollowOrCloseWhenTheirPathIsRenamedOrDeleted() async throws {
        let app = try makeApp()
        let (shared, win) = (app.shared, app.first)
        let old = "\(folder)/旧"
        let new = "\(folder)/新"
        let inside = "\(old)/文稿.md"
        let movedInside = "\(new)/文稿.md"
        let unrelated = "\(folder)/别的.md"
        let sibling = "\(folder)/旧的.md"   // 只是名字以「旧」开头，不在「旧」里面
        _ = try await app.store.createFolder(in: folder, named: "旧")
        _ = try await app.store.createDocument(in: old, named: "文稿")
        _ = try await app.store.createDocument(in: folder, named: "旧的")
        // 两篇都有冲突没处理，离不开
        win.openFile(inside)
        let insideSession = try await loadedSession(inside, in: win)
        app.second.openFile(sibling)
        let siblingSession = try await loadedSession(sibling, in: app.second)
        insideSession.hasExternalConflict = true
        siblingSession.hasExternalConflict = true

        // 问的是一个现有项目的确认框，和补救框：收起。删根文件夹和删文件同一种只留一个，放在另一个窗口里问
        func raiseClosingRequests(about session: DocumentSession, at path: String) {
            win.cancelUnsavedClose()
            win.sessionIDByTab[win.selectedID] = session.id
            win.ask(.unsavedClose(PendingUnsavedClose(
                path: path, sessionID: session.id, mutationRevision: 0, tabIDs: [win.selectedID], retry: {}
            )))
            win.requestRename(path)
            win.requestDelete([unrelated, path])
            app.second.requestDeleteRootFolder(path)
            win.pendingMoveConflict = PendingMoveConflict(
                conflict: MoveConflict(sourcePath: unrelated, destinationFolder: folder, existingPath: unrelated),
                remainingPaths: [path]
            )
        }
        func assertClosingRequests(open: Bool, _ note: String, line: UInt = #line) {
            XCTAssertEqual(win.pendingUnsavedClose != nil, open, "补救框：\(note)", line: line)
            XCTAssertEqual(win.renameRequest != nil, open, "改名：\(note)", line: line)
            XCTAssertEqual(win.pendingDeleteRequest != nil, open, "删除：\(note)", line: line)
            XCTAssertEqual(app.second.folderDeleteRequest != nil, open, "删除根文件夹：\(note)", line: line)
            XCTAssertEqual(win.pendingMoveConflict != nil, open, "同名冲突：\(note)", line: line)
        }

        raiseClosingRequests(about: insideSession, at: inside)
        assertClosingRequests(open: true, "刚问")
        shared.publishInternalRewrites([old: new])
        assertClosingRequests(open: false, "所在的文件夹改了名")

        raiseClosingRequests(about: insideSession, at: inside)
        shared.publishInternalDelete(old)
        assertClosingRequests(open: false, "所在的文件夹删了")

        raiseClosingRequests(about: siblingSession, at: sibling)
        shared.publishInternalRewrites([old: new])
        shared.publishInternalDelete(old)
        assertClosingRequests(open: true, "改的、删的是别的项目")

        // 同名冲突：来源或者要移进去的文件夹变了就收起；只有同名项没了则撤销替换许可，空位仍可使用
        win.pendingMoveConflict = PendingMoveConflict(
            conflict: MoveConflict(sourcePath: inside, destinationFolder: folder, existingPath: unrelated), remainingPaths: []
        )
        shared.publishInternalDelete(old)
        XCTAssertNil(win.pendingMoveConflict)
        win.pendingMoveConflict = PendingMoveConflict(
            conflict: MoveConflict(sourcePath: unrelated, destinationFolder: old, existingPath: inside), remainingPaths: []
        )
        shared.publishInternalRewrites([old: new])
        XCTAssertNil(win.pendingMoveConflict)
        win.pendingMoveConflict = PendingMoveConflict(
            conflict: MoveConflict(sourcePath: unrelated, destinationFolder: folder, existingPath: inside), remainingPaths: []
        )
        let identity = try XCTUnwrap(ImportDiskIdentity(at: app.store.builtInRootURL))
        win.pendingMoveConflict?.replacementIdentities = [inside: identity, sibling: identity]
        shared.publishInternalDelete(inside)
        XCTAssertEqual(win.pendingMoveConflict?.replacementIdentities, [sibling: identity])
        while !win.dialogs.all.isEmpty { win.dismissFirstDialog() }
        while !app.second.dialogs.all.isEmpty { app.second.dismissFirstDialog() }

        // 标题里不带名字、换个路径照样成立的：改名时跟着改，删除时收起
        let legacy = "\(old)/旧编码.md"
        try XCTUnwrap("中文内容，转码前只读。\n".data(using: Self.gb18030))
            .write(to: XCTUnwrap(app.store.url(for: old)).appending(path: "旧编码.md"))
        await app.store.rescanAllWorkspacesAsync()
        app.second.openFile(legacy)
        let legacySession = try await loadedSession(legacy, in: app.second)
        XCTAssertTrue(legacySession.requiresUTF8Conversion)
        func raiseFollowingRequests() {
            for (session, isConversion) in [(insideSession, false), (legacySession, true)] {
                let request = PendingDocumentAction(path: session.logicalPath, sessionID: session.id, revision: session.mutationRevision)
                win.ask(isConversion ? .utf8Convert(request) : .conflictReload(request))
            }
            win.activeSheet = .outline(inside)
            win.pendingActiveSheet = .stats(inside)
            win.setFileClipboard(.cut, path: inside)
            win.lastOpenedFolder = old
        }
        raiseFollowingRequests()
        shared.publishInternalRewrites([old: new])
        XCTAssertEqual(win.pendingConflictReload?.path, movedInside)
        XCTAssertEqual(win.pendingUTF8Convert?.path, "\(new)/旧编码.md")
        XCTAssertEqual(win.activeSheet, .outline(movedInside))
        XCTAssertEqual(win.pendingActiveSheet, .stats(movedInside))
        XCTAssertEqual(win.fileClipboard, FileClipboardItem(operation: .cut, path: movedInside))
        XCTAssertEqual(win.lastOpenedFolder, new)
        let moveRequest = MoveRequest(paths: [movedInside, unrelated])
        win.activeSheet = .movePicker(moveRequest)
        shared.publishInternalRewrites([new: old])
        guard case .movePicker(let followed) = win.activeSheet else { return XCTFail("移动面板应当还开着") }
        XCTAssertEqual(followed.paths, [inside, unrelated])

        raiseFollowingRequests()
        shared.publishInternalDelete(old)
        XCTAssertNil(win.pendingConflictReload)
        XCTAssertNil(win.pendingUTF8Convert)
        XCTAssertNil(win.activeSheet)
        XCTAssertNil(win.pendingActiveSheet)
        XCTAssertNil(win.fileClipboard)
        XCTAssertEqual(win.lastOpenedFolder, WorkspaceStore.defaultWorkspaceName)

        // 新建到某个文件夹里、找不到的链接：不动。回答的时候按当时的文件列表去找，文件夹没了就报错
        let create = CreateItemRequest(kind: .file, destination: .folder(old), defaultName: "未命名.md")
        let missing = PendingMissingLink(rawLink: "文稿.md", suggestedPath: inside)
        win.createItemRequest = create
        win.pendingMissingLocalLink = missing
        shared.publishInternalRewrites([old: new])
        shared.publishInternalDelete(old)
        XCTAssertEqual(win.createItemRequest, create)
        XCTAssertEqual(win.pendingMissingLocalLink, missing)
    }

    /// 上一条里「不动」的新建请求，回答时确实只是报错，不会把删掉的文件夹建回来。
    func testStaleCreateRequestFailsCleanly() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let sub = try await store.createFolder(in: folder, named: "子文件夹")
        _ = try await store.createDocument(in: sub, named: "文稿")
        let subURL = try XCTUnwrap(store.url(for: sub))
        win.requestCreateDocument(in: sub)
        let create = try XCTUnwrap(win.createItemRequest)

        app.second.pendingDeleteRequest = app.second.makeDeleteRequest([sub], permanently: true)
        app.second.confirmDelete(try XCTUnwrap(app.second.pendingDeleteRequest))
        try await waitUntil { !store.isFolder(sub) }

        win.confirmCreateItem(create, inputName: "新文稿")
        try await waitUntil { win.pendingErrorAlert != nil }
        XCTAssertEqual(win.pendingErrorAlert?.title, "新建文稿失败")
        XCTAssertFalse(FileManager.default.fileExists(atPath: subURL.path), "删掉的文件夹不能被建回来")
    }

    // MARK: - 关掉 iCloud 云盘

    func testTurningOffICloudDriveClosesRequestsAboutCloudItems() async throws {
        let app = try await makeICloudApp()
        let (store, shared, win) = (app.store, app.shared, app.win)
        let cloudDoc = try await store.createDocument(at: .iCloudBuiltIn(WorkspaceStore.defaultWorkspaceName), named: "云端")
        let localDoc = try await store.createDocument(at: .appDocumentsRoot, named: "本机")
        XCTAssertTrue(WorkspacePath.isICloudContainerPath(cloudDoc))
        XCTAssertFalse(WorkspacePath.isICloudContainerPath(localDoc))

        // 云端文稿有冲突（本机没有改动），同标签换文稿时被拦下；随后冲突在别处处理掉了
        win.openFile(cloudDoc)
        let session = try await loadedSession(cloudDoc, in: win)
        session.hasExternalConflict = true
        win.openFile(localDoc)
        try await waitUntil { win.pendingUnsavedClose != nil }
        try await waitUntil { !win.isSavingBeforeClose }
        session.hasExternalConflict = false
        win.requestRename(cloudDoc)
        win.requestDeleteRootFolder(WorkspaceStore.iCloudDefaultWorkspacePath)

        let error = await shared.disableICloudDrive()
        XCTAssertNil(error)
        XCTAssertFalse(store.isICloudContainerAvailable)
        XCTAssertEqual(win.currentPage, .startPage)
        XCTAssertNil(win.pendingUnsavedClose, "云端文稿的会话已经存好关掉，补救框要收起")
        XCTAssertNil(win.renameRequest)
        XCTAssertNil(win.folderDeleteRequest)

        // 本机项目的请求不受影响
        win.requestRename(localDoc)
        win.requestDelete([localDoc])
        win.cleanupICloudContainerPaths()
        XCTAssertEqual(win.renameRequest?.path, localDoc)
        XCTAssertEqual(win.pendingDeleteRequest?.paths, [localDoc])
    }

    // MARK: - 工具

    private let folder = WorkspaceStore.defaultWorkspaceName
    private static let gb18030 = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
    )

    private struct App {
        let store: WorkspaceStore
        let shared: SharedAppStore
        let first: WindowModel
        let second: WindowModel
    }

    /// 一份全新的磁盘和偏好，上面开两个窗口。
    private func makeApp(
        trashItem: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws -> App {
        let suite = "mdmde.pendingRequests.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = WorkspaceStore(
            defaults: defaults,
            documentsDirectoryURL: root.appending(path: "Documents", directoryHint: .isDirectory),
            trashItem: trashItem
        )
        let shared = SharedAppStore(store: store, defaults: defaults)
        return App(
            store: store,
            shared: shared,
            first: WindowModel(shared: shared, isPrimaryWindow: false),
            second: WindowModel(shared: shared, isPrimaryWindow: false)
        )
    }

    /// iCloud 云盘开着的一份环境（容器是临时目录里的假容器），容器里已经有「斟酌笔记」
    /// （打开开关时不问；修复重构计划 3E-6 第 5 件起 App 不再自己建）。
    private func makeICloudApp() async throws -> (store: WorkspaceStore, shared: SharedAppStore, win: WindowModel) {
        let suite = "mdmde.pendingRequests.icloud.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let container = root.appending(path: "Container", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: container.appending(path: "Documents/\(WorkspaceStore.defaultWorkspaceName)", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = WorkspaceStore(
            defaults: defaults,
            documentsDirectoryURL: root.appending(path: "LocalDocuments", directoryHint: .isDirectory),
            initialICloudState: .disabledByUser,
            evictICloudDirectory: { _ in }
        )
        let sync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: defaults,
            hasIdentityToken: { true },
            containerResolver: { _ in container }
        )
        let shared = SharedAppStore(store: store, defaults: defaults, iCloudSync: sync)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        win.enableICloudDrive()
        try await waitUntil {
            store.isICloudContainerAvailable && store.workspace(named: WorkspaceStore.iCloudDefaultWorkspacePath) != nil
        }
        return (store, shared, win)
    }

    private func loadedSession(_ path: String, in win: WindowModel) async throws -> DocumentSession {
        let session = try XCTUnwrap(win.documentSession(for: path))
        try await waitUntil { session.isLoaded }
        return session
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

extension WindowPendingRequestTests {
    func testReviewConcurrentWindowClose() async throws {
        let app = try makeApp()
        let (store, first, second) = (app.store, app.first, app.second)
        let saving = try await store.createDocument(in: folder, named: "待存")
        let detached = try await store.createDocument(in: folder, named: "断开")
        first.openFile(saving)
        let a = try await loadedSession(saving, in: first)
        first.openFile(detached, inNewTab: true)
        second.openFile(detached)
        let b = try await loadedSession(detached, in: second)
        a.applyExternalBatchReplacement("改动一")
        b.applyExternalBatchReplacement("改动二")
        b.detach(.deletedRemotely)
        first.closeAllTabs()
        XCTAssertTrue(first.isSavingBeforeClose)
        second.closeCurrentTab()
        try await waitUntil { !first.isSavingBeforeClose && !second.isSavingBeforeClose }
        let requests = [first, second].compactMap(\.pendingUnsavedClose)
        XCTAssertEqual(requests.map(\.sessionID), [b.id])
        XCTAssertEqual(requests.first?.path, detached)
        app.shared.handleMemoryWarning()
        XCTAssertEqual(b.currentText, "改动二")
        XCTAssertTrue([first, second].contains { $0.tabs.contains { $0.documentPath == detached } })
        XCTAssertFalse(b.isClosed)
        XCTAssertTrue(app.shared.sessions.session(id: b.id) === b)
    }
}

extension WindowPendingRequestTests {
    func testReviewReplaceTwice() async throws {
        let trash = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: trash) }
        let app = try makeApp(trashItem: { url in
            try FileManager.default.moveItem(at: url, to: trash.appending(path: UUID().uuidString))
        })
        let (store, first, second) = (app.store, app.first, app.second)
        var paths: [String] = []
        for name in ["甲", "乙", "目标"] {
            let parent = try await store.createFolder(in: folder, named: name)
            let doc = try await store.createDocument(in: parent, named: "同名")
            try Data(name.utf8).write(to: try XCTUnwrap(store.url(for: doc)))
            paths.append(doc)
        }
        let target = WorkspacePath.parent(of: paths[2])
        first.move(paths: [paths[0]], toFolder: target)
        try await waitUntil { first.pendingMoveConflict != nil }
        let stale = try XCTUnwrap(first.pendingMoveConflict)
        second.move(paths: [paths[1]], toFolder: target, policy: .replace)
        try await waitUntil { !store.isFile(paths[1]) }
        XCTAssertEqual(store.readTextFromDisk(at: paths[2]), "乙")
        first.resolveMoveConflict(stale, policy: .replace)
        try await waitUntil { first.pendingMoveConflict != nil || !store.isFile(paths[0]) }
        XCTAssertEqual(store.readTextFromDisk(at: paths[2]), "乙")
        let fresh = try XCTUnwrap(first.pendingMoveConflict)
        XCTAssertNotEqual(fresh.id, stale.id)
        first.resolveMoveConflict(stale, policy: .replace)
        XCTAssertEqual(first.pendingMoveConflict?.id, fresh.id)
        first.resolveMoveConflict(fresh, policy: .replace)
        try await waitUntil { !store.isFile(paths[0]) }
        XCTAssertEqual(store.readTextFromDisk(at: paths[2]), "甲")
    }
}

extension WindowPendingRequestTests {
    func testCopyRechecksReplacedItemAndUsesVacantDestination() async throws {
        let app = try makeApp(trashItem: { try FileManager.default.removeItem(at: $0) })
        let (store, win) = (app.store, app.first)
        let dest = try await store.createFolder(in: folder, named: "目标")
        let src = try await store.createDocument(in: folder, named: "甲")
        let dst = try await store.createDocument(in: dest, named: "甲")
        let url = try XCTUnwrap(store.url(for: dst))
        win.setFileClipboard(.copy, path: src)
        win.pasteFileTreeItem(intoFolder: dest)
        try await waitUntil { win.pendingMoveConflict != nil }
        let stale = try XCTUnwrap(win.pendingMoveConflict)
        try Data("换了原件".utf8).write(to: url, options: .atomic)
        win.resolveMoveConflict(stale, policy: .replace)
        try await waitUntil { win.pendingMoveConflict != nil || store.readTextFromDisk(at: dst) != "换了原件" }
        XCTAssertEqual(store.readTextFromDisk(at: dst), "换了原件")
        let fresh = try XCTUnwrap(win.pendingMoveConflict)
        try FileManager.default.removeItem(at: url)
        win.resolveMoveConflict(fresh, policy: .replace)
        try await waitUntil { FileManager.default.fileExists(atPath: url.path) }
        XCTAssertEqual(store.readTextFromDisk(at: dst), store.readTextFromDisk(at: src))
        XCTAssertTrue(store.isFile(src))
        XCTAssertNil(win.pendingMoveConflict)
    }

    func testBatchMoveRechecksEveryReplacement() async throws {
        let app = try makeApp(trashItem: { try FileManager.default.removeItem(at: $0) })
        let (store, win) = (app.store, app.first)
        let dest = try await store.createFolder(in: folder, named: "目标")
        let a = try await store.createDocument(in: folder, named: "甲")
        let b = try await store.createDocument(in: folder, named: "乙")
        _ = try await store.createDocument(in: dest, named: "甲")
        let target = try await store.createDocument(in: dest, named: "乙")
        win.move(paths: [a, b], toFolder: dest)
        try await waitUntil { win.pendingMoveConflict != nil }
        let stale = try XCTUnwrap(win.pendingMoveConflict)
        try Data("后来放进来的乙".utf8).write(to: try XCTUnwrap(store.url(for: target)), options: .atomic)
        win.resolveMoveConflict(stale, policy: .replace)
        try await waitUntil { !store.isFile(a) }
        XCTAssertTrue(store.isFile(b))
        XCTAssertEqual(store.readTextFromDisk(at: target), "后来放进来的乙")
        XCTAssertEqual(win.pendingMoveConflict?.conflict.sourcePath, b)
    }
}

extension WindowPendingRequestTests {
    func testReviewTargetRenamedDuringPrompt() async throws {
        let app = try makeApp()
        let (store, first, second) = (app.store, app.first, app.second)
        let a = try await store.createDocument(in: folder, named: "甲")
        let b = try await store.createDocument(in: folder, named: "乙")
        first.openFile(a)
        let doc = try await loadedSession(a, in: first)
        doc.applyExternalBatchReplacement("甲的改动")
        doc.hasExternalConflict = true
        first.openFile(b)
        try await waitUntil { first.pendingUnsavedClose != nil }
        second.rename(path: b, to: "丙")
        try await waitUntil { !store.isFile(b) }
        if let request = first.pendingUnsavedClose {
            first.resolveUnsavedClose(request, keepCopy: false)
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertNotEqual(first.currentDocument, b)
    }
}

extension WindowPendingRequestTests {
    func testOpenRechecksTargetBeforeDiscardingSourceWithoutNotification() async throws {
        let app = try makeApp()
        let win = app.first
        let a = try await app.store.createDocument(in: folder, named: "来源")
        let b = try await app.store.createDocument(in: folder, named: "目标")
        win.openFile(a)
        let draft = try await loadedSession(a, in: win)
        draft.applyExternalBatchReplacement("等着离开的输入")
        draft.hasExternalConflict = true
        win.openFile(b)
        try await waitUntil { win.pendingUnsavedClose != nil }
        let request = try XCTUnwrap(win.pendingUnsavedClose)
        try Data("新原件".utf8).write(to: try XCTUnwrap(app.store.url(for: b)), options: .atomic)
        win.resolveUnsavedClose(request, keepCopy: false)
        try await waitUntil { !win.isSavingBeforeClose }
        XCTAssertEqual(win.currentDocument, a)
        XCTAssertTrue(win.existingSession(for: win.currentTab) === draft)
        XCTAssertEqual(draft.currentText, "等着离开的输入")
        XCTAssertFalse(draft.isClosed)
        XCTAssertNotNil(win.toastMessage)
    }
}

extension WindowPendingRequestTests {
    func testBatchDoesNotCloseAPageThatAcquiredANewSessionDuringSave() async throws {
        let app = try makeApp()
        let win = app.first
        let a = try await app.store.createDocument(in: folder, named: "甲")
        let b = try await app.store.createDocument(in: folder, named: "乙")
        win.openFile(a)
        let saving = try await loadedSession(a, in: win)
        saving.applyExternalBatchReplacement("等待保存")
        win.newTab(page: .document(b), animated: false)
        let page = win.selectedID
        XCTAssertNil(win.sessionIDByTab[page])
        let callback = saving.document.onDidSaveToDisk
        saving.document.onDidSaveToDisk = {
            callback?()
            _ = app.second.documentSession(for: b)
        }
        win.closeAllTabs()
        try await waitUntil { !win.isSavingBeforeClose }
        saving.document.onDidSaveToDisk = callback
        XCTAssertEqual(win.currentDocument, b)
        XCTAssertEqual(win.selectedID, page)
        XCTAssertNotNil(win.existingSession(for: win.currentTab))
    }
}

extension WindowPendingRequestTests {
    func testStaleDiscardNeverAppliesToTheNextRequestOrSession() async throws {
        let app = try makeApp()
        let win = app.first
        let path = try await app.store.createDocument(in: folder, named: "同名")
        win.openFile(path)
        let old = try await loadedSession(path, in: win)
        old.applyExternalBatchReplacement("原稿")
        old.detach(.deletedRemotely)
        win.closeCurrentTab()
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let first = try XCTUnwrap(win.pendingUnsavedClose)
        win.cancelUnsavedClose()
        win.closeCurrentTab()
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let next = try XCTUnwrap(win.pendingUnsavedClose)
        win.resolveUnsavedClose(first, keepCopy: false)
        XCTAssertEqual(win.pendingUnsavedClose?.id, next.id)
        app.second.openFile(path)
        let replacement = try await loadedSession(path, in: app.second)
        XCTAssertNotEqual(old.id, replacement.id)
        replacement.applyExternalBatchReplacement("新稿")
        win.sessionIDByTab[win.selectedID] = replacement.id
        win.resolveUnsavedClose(next, keepCopy: false)
        try await waitUntil { !win.isSavingBeforeClose }
        XCTAssertTrue(app.shared.sessions.session(id: old.id) === old)
        XCTAssertTrue(app.shared.sessions.session(id: replacement.id) === replacement)
        XCTAssertEqual(old.currentText, "原稿")
        XCTAssertEqual(replacement.currentText, "新稿")
    }
}

extension WindowPendingRequestTests {
    func testR6AuditPermanentConfirmationCannotDeleteNewOccupant() async throws {
        let app = try makeApp(trashItem: { _ in throw CocoaError(.fileWriteNoPermission) })
        let (store, win) = (app.store, app.first)
        let path = try await store.createDocument(in: folder, named: "待删除")
        let url = try XCTUnwrap(store.url(for: path))
        win.requestDelete([path])
        win.confirmDelete(try XCTUnwrap(win.pendingDeleteRequest))
        try await waitUntil { win.pendingDeleteRequest?.isPermanentFallback == true }
        let moved = url.deletingLastPathComponent().appending(path: "已移走.md")
        try FileManager.default.moveItem(at: url, to: moved)
        try Data("同名新文稿\n".utf8).write(to: url, options: .withoutOverwriting)
        await store.rescanAllWorkspacesAsync()
        XCTAssertTrue(store.isFile(path))
        XCTAssertTrue(store.isFile("\(folder)/已移走.md"))
        if let stale = win.pendingDeleteRequest, stale.isPermanentFallback {
            win.confirmDelete(stale)
            for _ in 0..<100 where store.isFile(path) && win.pendingErrorAlert == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
        XCTAssertEqual(try? String(contentsOf: url, encoding: .utf8), "同名新文稿\n", "不能根据旧的确认永久删除新文件")
    }
}

extension WindowPendingRequestTests {
    func testInitialDeleteRequiresSameOccupantWithoutRescan() async throws {
        let app = try makeApp(trashItem: { try FileManager.default.removeItem(at: $0) })
        let path = try await app.store.createDocument(in: folder, named: "首问")
        let url = try XCTUnwrap(app.store.url(for: path))
        app.first.requestDelete([path])
        let stale = try XCTUnwrap(app.first.pendingDeleteRequest)
        try Data("后来者".utf8).write(to: url, options: .atomic)
        app.first.confirmDelete(stale)
        try await waitUntil { app.first.pendingErrorAlert != nil || !app.store.isFile(path) }
        XCTAssertEqual(try? String(contentsOf: url, encoding: .utf8), "后来者")
    }

    func testStaleDeleteButtonCannotConsumeNextRequest() async throws {
        let app = try makeApp(trashItem: { try FileManager.default.removeItem(at: $0) })
        let path = try await app.store.createDocument(in: folder, named: "先问")
        app.first.requestDelete([path])
        let stale = try XCTUnwrap(app.first.pendingDeleteRequest)
        app.first.requestDelete([path])
        let current = try XCTUnwrap(app.first.pendingDeleteRequest)
        app.first.confirmDelete(stale)
        XCTAssertEqual(app.first.pendingDeleteRequest?.id, current.id)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(app.store.isFile(path))
    }

    func testDeleteAllowsSaveByTheSameSessionOnClose() async throws {
        let app = try makeApp(trashItem: { try FileManager.default.removeItem(at: $0) })
        let path = try await app.store.createDocument(in: folder, named: "自己的保存")
        app.first.openFile(path)
        let session = try await loadedSession(path, in: app.first)
        session.applyExternalBatchReplacement("先保存")
        app.first.requestDelete([path])
        app.first.confirmDelete(try XCTUnwrap(app.first.pendingDeleteRequest))
        try await waitUntil { app.first.pendingErrorAlert != nil || !app.store.isFile(path) }
        XCTAssertNil(app.first.pendingErrorAlert)
        XCTAssertFalse(app.store.isFile(path))
    }
}
