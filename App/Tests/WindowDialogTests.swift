// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import XCTest
@testable import MDMdE

/// 弹窗问的是谁、回答落在谁身上（ADR-007「弹窗和横幅」）。先后和「只有一个结果」的随机序列在包里（DialogQueueTests），
/// 真的弹出来在 WindowDialogPresentationTests。
@MainActor
final class WindowDialogTests: XCTestCase {
    // MARK: - 目标还是不是那一个

    /// 问着的时候这篇自己存了几次盘，每次都换上一个新文件：问的还是它，照样删得掉、改得了名。
    /// 中间被别人换过，后来又是自己存的，就不算了。
    func testConfirmationsFollowTheDocumentsOwnSaves() async throws {
        let app = try makeApp()
        for (deletes, swapped) in [(true, false), (true, true), (false, false), (false, true)] {
            let path = try await app.store.createDocument(in: folder, named: "\(deletes ? "删" : "改")\(swapped ? "换过" : "自己存")")
            let url = try XCTUnwrap(app.store.url(for: path)), new = folder.appending("新名\(swapped).md")
            app.second.openFile(path)
            let session = try await loadedSession(path, in: app.second)
            if deletes { app.first.requestDelete([path]) } else { app.first.requestRename(path) }
            let dialog = try XCTUnwrap(app.first.dialogs.all.first)
            for round in 1...3 {
                session.applyExternalBatchReplacement("第\(round)次\n")
                let saved = await session.flushSaveIfNeeded()
                XCTAssertTrue(saved)
                if swapped, round == 1 {
                    try Data("别人换上的\n".utf8).write(to: url, options: .atomic)
                    await session.scheduleExternalModificationCheck(force: true).value
                    XCTAssertEqual(session.currentText, "别人换上的\n")
                }
            }
            if case .delete(let request) = dialog { app.first.confirmDelete(request) }
            if case .rename(let request) = dialog { app.first.confirmRename(request, to: "新名\(swapped).md") }
            if swapped {
                try await waitUntil { app.first.pendingErrorAlert != nil }
                XCTAssertEqual(app.first.pendingErrorAlert?.title, deletes ? "删除失败" : "重新命名失败")
                XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "第3次\n")
                app.first.dismissFirstDialog()
            } else {
                try await waitUntil { !app.store.isFile(path) }
                XCTAssertEqual(app.store.isFile(new), !deletes)
                XCTAssertTrue(app.first.dialogs.all.isEmpty)
            }
        }
    }

    /// 改名：内容在别处改过，还是那一个文件，照改；路径上换成了另一个，不改，重扫看见了就撤下。
    func testRenameNeedsTheSameFileButNotTheSameContents() async throws {
        let app = try makeApp()
        let edited = try await app.store.createDocument(in: folder, named: "改过内容")
        app.first.requestRename(edited)
        let request = try XCTUnwrap(app.first.renameRequest)
        try edit(XCTUnwrap(app.store.url(for: edited)), "别处改过\n")
        await app.store.rescanAllWorkspacesAsync()
        XCTAssertEqual(app.first.renameRequest?.id, request.id)
        app.first.confirmRename(request, to: "改好了.md")
        try await waitUntil { app.store.isFile("\(self.folder)/改好了.md") }
        XCTAssertNil(app.first.pendingErrorAlert)

        let replaced = try await app.store.createDocument(in: folder, named: "被换掉")
        let url = try XCTUnwrap(app.store.url(for: replaced))
        app.first.requestRename(replaced)
        app.second.requestRename(replaced)
        try Data("后来者\n".utf8).write(to: url, options: .atomic)
        app.first.confirmRename(try XCTUnwrap(app.first.renameRequest), to: "不该改.md")
        XCTAssertEqual(app.first.pendingErrorAlert?.title, "重新命名失败")
        await app.store.rescanAllWorkspacesAsync()
        try await waitUntil { app.second.renameRequest == nil }
        XCTAssertFalse(app.store.isFile("\(folder)/不该改.md"))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "后来者\n")
    }

    /// 几次操作各撞上同名、各要永久删除：一次一问，后来的不顶掉先问的，答哪个动哪个。
    func testEachConflictAndFallbackIsAskedSeparately() async throws {
        let app = try makeApp(canTrash: false)
        let win = app.first, target = try await app.store.createFolder(in: folder, named: "目标")
        var sources: [WorkspacePath] = []
        for name in ["甲", "乙", "丙", "丁"] {
            sources.append(try await app.store.createDocument(in: folder, named: name))
            if sources.count <= 2 { _ = try await app.store.createDocument(in: target, named: name) }
        }
        for source in sources.prefix(2) { win.move(paths: [source], toFolder: target) }
        for source in sources.suffix(2) {
            win.requestDelete([source])
            guard case .delete(let request) = win.dialogs.all.last else { return XCTFail("没有问") }
            win.confirmDelete(request)
        }
        try await waitUntil { win.dialogs.all.count == 4 }
        func conflict(_ source: WorkspacePath) -> PendingMoveConflict? {
            win.dialogs.all.lazy.compactMap { if case .moveConflict(let request) = $0, request.conflict.sourcePath == source { request } else { nil } }.first
        }
        func fallback(_ path: WorkspacePath) -> PendingDeleteRequest? {
            win.dialogs.all.lazy.compactMap { if case .delete(let request) = $0, request.isPermanentFallback, request.paths == [path] { request } else { nil } }.first
        }
        // 从后往前答，答案各归各的
        win.confirmDelete(try XCTUnwrap(fallback(sources[3])))
        try await waitUntil { !app.store.isFile(sources[3]) }
        win.resolveMoveConflict(try XCTUnwrap(conflict(sources[1])), policy: .keepBoth)
        try await waitUntil { !app.store.isFile(sources[1]) }
        XCTAssertTrue(app.store.isFile(sources[0]) && app.store.isFile(sources[2]))
        win.cancelDialog(try XCTUnwrap(fallback(sources[2])?.id))
        win.resolveMoveConflict(try XCTUnwrap(conflict(sources[0])), policy: .skip)
        XCTAssertTrue(win.dialogs.all.isEmpty)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(app.store.isFile(sources[0]) && app.store.isFile(sources[2]))
    }

    /// 后来才打开、自己存过盘的那篇，还是同一个文件：别的窗口里问着的改名照样做得成。
    func testRenameFollowsADocumentOpenedLater() async throws {
        let app = try makeApp()
        let path = try await app.store.createDocument(in: folder, named: "后来打开")
        app.first.requestRename(path)
        let request = try XCTUnwrap(app.first.renameRequest)
        app.second.openFile(path)
        let session = try await loadedSession(path, in: app.second)
        for round in 1...2 {
            session.applyExternalBatchReplacement("第\(round)次\n")
            let saved = await session.flushSaveIfNeeded()
            XCTAssertTrue(saved)
        }
        await app.store.rescanAllWorkspacesAsync()
        XCTAssertEqual(app.first.renameRequest?.id, request.id)
        app.first.confirmRename(request, to: "改好了.md")
        try await waitUntil { app.store.isFile("\(self.folder)/改好了.md") }
        XCTAssertNil(app.first.pendingErrorAlert)
    }

    /// 要被替换的那一篇正开着、有没存的字：动手前自己存的那一次不算换了文件，点一次「替换」就成。
    func testReplacingAnOpenDocumentAsksOnce() async throws {
        let app = try makeApp()
        for isCopy in [true, false] {
            let name = isCopy ? "拷贝" : "移动"
            let target = try await app.store.createFolder(in: folder, named: "目标\(name)")
            let source = try await app.store.createDocument(in: folder, named: name)
            let existing = try await app.store.createDocument(in: target, named: name)
            try edit(XCTUnwrap(app.store.url(for: source)), "\(name)过来的\n")
            app.second.openFile(existing)
            let session = try await loadedSession(existing, in: app.second)
            if isCopy {
                app.first.setFileClipboard(.copy, path: source)
                app.first.pasteFileTreeItem(intoFolder: target)
            } else {
                app.first.move(paths: [source], toFolder: target)
            }
            try await waitUntil { app.first.pendingMoveConflict != nil }
            session.applyExternalBatchReplacement("\(name)时还没存\n")
            app.first.resolveMoveConflict(try XCTUnwrap(app.first.pendingMoveConflict), policy: .replace)
            try await waitUntil { app.store.readTextFromDisk(at: existing) == "\(name)过来的\n" || app.first.pendingMoveConflict != nil }
            XCTAssertNil(app.first.pendingMoveConflict, "不再问一遍")
            XCTAssertEqual(app.store.readTextFromDisk(at: existing), "\(name)过来的\n")
            let trashed = try FileManager.default.contentsOfDirectory(at: app.trash, includingPropertiesForKeys: nil)
            XCTAssertTrue(try trashed.contains { try String(contentsOf: $0, encoding: .utf8) == "\(name)时还没存\n" }, "没存的字先存进了被替换的那一份")
        }

        // 中间被别人换过：不算同一篇，重新问
        let target = folder.appending("目标移动"), existing = target.appending("移动.md")
        let source = try await app.store.createDocument(in: folder, named: "移动")
        app.second.openFile(existing)
        let session = try await loadedSession(existing, in: app.second)
        app.first.move(paths: [source], toFolder: target)
        try await waitUntil { app.first.pendingMoveConflict != nil }
        let request = try XCTUnwrap(app.first.pendingMoveConflict)
        try Data("别人换上的\n".utf8).write(to: session.fileURL, options: .atomic)
        await session.scheduleExternalModificationCheck(force: true).value
        session.applyExternalBatchReplacement("接着别人的写\n")
        app.first.resolveMoveConflict(request, policy: .replace)
        try await waitUntil { app.first.pendingMoveConflict.map { $0.id != request.id } == true }
        XCTAssertEqual(app.store.readTextFromDisk(at: existing), "接着别人的写\n")
        XCTAssertTrue(app.store.isFile(source))
    }

    /// 按钮上写的是什么就做什么：新建、改名、删除、同名冲突三个、补救框三个，照标题按，看磁盘上的结果。
    func testButtonsDoWhatTheySay() async throws {
        let app = try makeApp(), win = app.first
        func text(_ path: WorkspacePath) -> String? { app.store.isFile(path) ? app.store.readTextFromDisk(at: path) : nil }
        win.requestCreateDocument(in: folder)
        XCTAssertTrue(win.press("创建", input: "新写的"))
        try await waitUntil { app.store.isFile("\(folder)/新写的.md") }
        win.requestRename("\(folder)/新写的.md")
        XCTAssertTrue(win.press("好", input: "改了名.md"))
        try await waitUntil { app.store.isFile("\(folder)/改了名.md") }
        win.requestDelete(["\(folder)/改了名.md"])
        XCTAssertTrue(win.press("取消"))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNotNil(text("\(folder)/改了名.md"))
        win.requestDelete(["\(folder)/改了名.md"])
        XCTAssertTrue(win.press("删除"))
        try await waitUntil { !app.store.isFile("\(folder)/改了名.md") }

        func texts(in path: WorkspacePath) throws -> [String] {
            try FileManager.default.contentsOfDirectory(at: XCTUnwrap(app.store.url(for: path)), includingPropertiesForKeys: nil)
                .map { try String(contentsOf: $0, encoding: .utf8) }.sorted()
        }
        for (title, isLeft, result) in [("替换", false, ["移过来的\n"]), ("保留两者", false, ["原来的\n", "移过来的\n"]), ("跳过", true, ["原来的\n"])] {
            let target = try await app.store.createFolder(in: folder, named: title)
            let source = try await app.store.createDocument(in: folder, named: "\(title)的"), existing = try await app.store.createDocument(in: target, named: "\(title)的")
            try edit(XCTUnwrap(app.store.url(for: source)), "移过来的\n")
            try edit(XCTUnwrap(app.store.url(for: existing)), "原来的\n")
            win.move(paths: [source], toFolder: target)
            try await waitUntil { win.pendingMoveConflict != nil }
            XCTAssertTrue(win.press(title))
            try await waitUntil { app.store.isFile(source) == isLeft && (try? texts(in: target)) == result.sorted() }
            XCTAssertTrue(win.dialogs.all.isEmpty, title)
        }

        for (title, isClosed, copies) in [("取消", false, 0), ("放弃更改", true, 0), ("另存副本", true, 1)] {
            let path = try await app.store.createDocument(in: folder, named: "\(title)的")
            win.openFile(path, inNewTab: true)
            let session = try await loadedSession(path, in: win)
            session.applyExternalBatchReplacement("没存的字\n")
            session.hasExternalConflict = true
            win.closeTab(win.selectedID)
            try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
            XCTAssertTrue(win.press(title))
            try await waitUntil { session.isClosed == isClosed && win.dialogs.all.isEmpty && !win.isSavingBeforeClose }
            XCTAssertEqual(win.tabs.contains { $0.documentPath == path }, !isClosed, title)
            XCTAssertNotEqual(text(path), "没存的字\n", "\(title)：原件不动")
            let saved = try FileManager.default.contentsOfDirectory(at: XCTUnwrap(app.store.url(for: folder)), includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("\(title)的") && (try? String(contentsOf: $0, encoding: .utf8)) == "没存的字\n" }
            XCTAssertEqual(saved.count, copies, title)
            if !isClosed { await session.discardAndCloseDocument() }
        }

        let conflicted = try await app.store.createDocument(in: folder, named: "有冲突"), legacy = folder.appending("旧编码.md")
        try XCTUnwrap("旧编码的字\n".data(using: Self.gb18030)).write(to: app.store.documentsDirectoryURL.appending(path: legacy.inner))
        await app.store.rescanAllWorkspacesAsync()
        for (path, title, dialog) in [(conflicted, "重新载入", WindowDialog.conflictReload), (legacy, "转为UTF-8并编辑", WindowDialog.utf8Convert)]
            as [(WorkspacePath, String, (PendingDocumentAction) -> WindowDialog)] {
            win.openFile(path, inNewTab: true)
            let session = try await loadedSession(path, in: win)
            if path == conflicted {
                try edit(session.fileURL, "磁盘上的\n")
                session.applyExternalBatchReplacement("没存的字\n")
                session.hasExternalConflict = true
            }
            for button in ["取消", title] {
                win.ask(dialog(PendingDocumentAction(path: path, sessionID: session.id, revision: session.mutationRevision)))
                XCTAssertTrue(win.press(button))
                if button == "取消" { XCTAssertTrue(session.hasExternalConflict || session.encoding.isReadOnly) }
            }
            try await waitUntil { !session.hasExternalConflict && !session.encoding.isReadOnly && session.canEdit }
            XCTAssertEqual(session.currentText, path == conflicted ? "磁盘上的\n" : "旧编码的字\n")
        }
    }

    /// 一次关几页：前一篇已经选了放弃，后一篇的补救框自动撤下、或者取消了。前一篇那页照样关掉，后一篇留着。
    func testAnsweringOneRemedyStandsWhenTheNextIsWithdrawn() async throws {
        for cancels in [false, true] {
            let app = try makeApp(), win = app.first
            for name in ["甲", "乙", "没问题的"] {
                let path = try await app.store.createDocument(in: folder, named: name)
                win.openFile(path, inNewTab: true)
                let session = try await loadedSession(path, in: win)
                guard name != "没问题的" else { continue }
                session.applyExternalBatchReplacement("\(name)没存的字\n")
                session.hasExternalConflict = true
            }
            win.closeAllTabs()
            try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
            let first = try XCTUnwrap(win.pendingUnsavedClose)
            win.resolveUnsavedClose(first, keepCopy: false)
            try await waitUntil { win.pendingUnsavedClose.map { $0.id != first.id } == true && !win.isSavingBeforeClose }
            let second = try XCTUnwrap(win.pendingUnsavedClose)
            let session = try XCTUnwrap(app.shared.sessions.session(id: second.sessionID))
            if cancels {
                win.cancelUnsavedClose()
            } else {
                session.hasExternalConflict = false
                let saved = await session.flushSaveIfNeeded()
                XCTAssertTrue(saved)
                try await waitUntil { win.pendingUnsavedClose == nil }
            }
            XCTAssertEqual(win.tabs.compactMap(\.documentPath), [second.path, "\(folder)/没问题的.md"])
            XCTAssertNil(app.shared.sessions.session(id: first.sessionID))
            XCTAssertTrue(win.discardedCloseBindings.isEmpty)
            XCTAssertFalse(session.isClosed)
            XCTAssertEqual(session.currentText, "乙没存的字\n".replacingOccurrences(of: "乙", with: second.path.name.contains("乙") ? "乙" : "甲"))
        }
    }

    /// 问着的时候事情在别处解决了：提问撤下，页面照旧开着，什么都不替用户做。晚到的按钮也不算。
    func testQuestionsGoAwayOnceSettledElsewhere() async throws {
        let app = try makeApp()
        let win = app.first
        let doc = try await app.store.createDocument(in: folder, named: "甲"), other = try await app.store.createDocument(in: folder, named: "乙")
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)

        // 补救框：另一个窗口里解决了冲突、存进去了
        session.applyExternalBatchReplacement("没存的字\n")
        session.hasExternalConflict = true
        win.openFile(other)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let remedy = try XCTUnwrap(win.pendingUnsavedClose)
        app.second.openFile(doc)
        session.hasExternalConflict = false
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        try await waitUntil { win.pendingUnsavedClose == nil }
        win.resolveUnsavedClose(remedy, keepCopy: false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(win.currentDocument, doc)
        XCTAssertFalse(session.isClosed)
        XCTAssertEqual(session.currentText, "没存的字\n")

        // 重新载入
        session.hasExternalConflict = true
        let reload = PendingDocumentAction(path: doc, sessionID: session.id, revision: session.mutationRevision)
        win.ask(.conflictReload(reload))
        await Task.yield()
        XCTAssertNotNil(win.pendingConflictReload)
        session.hasExternalConflict = false
        try await waitUntil { win.pendingConflictReload == nil }
        win.confirmConflictReload(reload)
        XCTAssertEqual(session.currentText, "没存的字\n")

        // 转UTF-8：另一个窗口里转了
        let legacy: WorkspacePath = "\(folder)/旧编码.md"
        try XCTUnwrap("中文内容，转码前只读。\n".data(using: Self.gb18030)).write(to: XCTUnwrap(app.store.url(for: folder)).appending(path: "旧编码.md"))
        await app.store.rescanAllWorkspacesAsync()
        app.second.openFile(legacy)
        let old = try await loadedSession(legacy, in: app.second)
        XCTAssertNotNil(old.encoding.shownAs)
        // 问着的时候原件在别处坏了一个字节：不能转换了，撤下；晚到的确认也不算
        let url = try XCTUnwrap(app.store.url(for: legacy)), intact = try Data(contentsOf: url)
        var damaged = Data("中文内容，坏了一个字节，不能转换。\n".utf8)
        damaged.remove(at: 7)
        let convert = PendingDocumentAction(path: legacy, sessionID: old.id, revision: old.mutationRevision, shownText: old.textRevision)
        win.ask(.utf8Convert(convert))
        try damaged.write(to: url)
        await old.scheduleExternalModificationCheck(force: true).value
        XCTAssertEqual(old.encoding, .damaged)
        try await waitUntil { win.pendingUTF8Convert == nil }
        win.confirmUTF8Conversion(convert)
        XCTAssertFalse(old.canEdit)
        XCTAssertEqual(try Data(contentsOf: url), damaged)
        try intact.write(to: url)
        await old.scheduleExternalModificationCheck(force: true).value
        XCTAssertNotNil(old.encoding.shownAs)

        win.ask(.utf8Convert(PendingDocumentAction(path: legacy, sessionID: old.id, revision: old.mutationRevision, shownText: old.textRevision)))
        await old.convertToUTF8AndEdit(from: old.encoding.shownAs ?? "")
        try await waitUntil { win.pendingUTF8Convert == nil }
    }

    /// 提示「打开文稿」开着的时候，那一篇在另一个窗口里改了名：改名要先存好、关掉，没有要处理的了。点了只说明，不打开。
    func testOpeningABlockingDocumentThatWasRenamedOnlyExplains() async throws {
        let app = try makeApp()
        let doc = try await app.store.createDocument(in: folder, named: "旧名")
        app.second.openFile(doc)
        let session = try await loadedSession(doc, in: app.second)
        app.first.ask(.error(PendingErrorAlert(title: "移动失败", message: "说明", blockingDocument: doc, blockingSessionID: session.id)))
        app.second.rename(path: doc, to: "新名.md")
        try await waitUntil { app.store.isFile("\(self.folder)/新名.md") && session.isClosed }
        XCTAssertTrue(app.first.press("打开文稿"))
        XCTAssertEqual(app.first.toastMessage, "挡住操作的文稿已关闭")
        XCTAssertEqual(app.first.currentPage, .startPage)
        XCTAssertTrue(app.first.dialogs.all.isEmpty)
    }

    // MARK: - 问几次

    /// 连按两次快捷键：同一种只问一次。已经露出来的留着，里面可能写了一半；还没露出来的换成后来那个。
    /// 快速查看总是换成后来点的。别的种类各问各的。
    func testTheSameRequestIsAskedOnce() throws {
        let app = try makeApp(), win = app.first
        win.requestCreateDocument()
        let early = win.createItemRequest?.id
        win.requestCreateDocument()
        let shown = win.createItemRequest?.id
        XCTAssertEqual(win.dialogs.all.count, 1)
        XCTAssertNotEqual(shown, early)
        _ = win.dialogs.step(canShow: true)
        _ = win.dialogs.step(canShow: true, presence: .arriving)
        win.requestCreateDocument()
        let current = win.createItemRequest?.id
        XCTAssertNotEqual(current, shown, "答应了弹，屏幕上还没有")
        _ = win.dialogs.step(canShow: true, presence: .gone)
        _ = win.dialogs.step(canShow: true, presence: .visible)
        win.requestCreateDocument()
        XCTAssertEqual(win.dialogs.all.map(\.id), [current])
        win.requestOpenExternalFolder()
        win.requestOpenExternalFolder()
        XCTAssertEqual(win.dialogs.all.count, 2)

        let other = app.second, first = URL(filePath: "/甲.png"), next = URL(filePath: "/乙.png")
        other.ask(.quickLook(QuickLookRequest(url: first)))
        _ = other.dialogs.step(canShow: true)
        _ = other.dialogs.step(canShow: true, presence: .visible)
        other.ask(.quickLook(QuickLookRequest(url: next)))
        XCTAssertEqual(other.quickLookURL, next)
        XCTAssertEqual(other.dialogs.all.count, 1)
    }

    /// 一样的错连着出几次，只说一次；看过以后又出，再说一次。不一样的一条都不少。
    func testTheSameErrorIsToldOnce() throws {
        let app = try makeApp(), win = app.first
        for _ in 0..<3 { win.showError(title: "导入失败", message: "读不出来。") }
        win.showError(title: "导入失败", message: "空间不够。")
        XCTAssertEqual(win.dialogs.all.count, 2)
        win.dismissFirstDialog()
        win.showError(title: "导入失败", message: "读不出来。")
        XCTAssertEqual(win.dialogs.all.count, 2)
    }

    // MARK: - 窗口关了

    /// 关窗口的时候还排着的都当作取消：不删东西，不放弃更改，晚到的按钮也不算。
    func testClosingTheWindowAnswersNothing() async throws {
        let app = try makeApp()
        let win = app.first
        let doc = try await app.store.createDocument(in: folder, named: "甲"), other = try await app.store.createDocument(in: folder, named: "乙")
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        session.applyExternalBatchReplacement("没存的字\n")
        session.hasExternalConflict = true
        win.openFile(other)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        win.requestDelete([other])
        let remedy = try XCTUnwrap(win.pendingUnsavedClose), deletion = try XCTUnwrap(win.pendingDeleteRequest)
        app.shared.unregisterWindow(win.windowID)
        XCTAssertTrue(win.dialogs.all.isEmpty)
        win.resolveUnsavedClose(remedy, keepCopy: false)
        win.confirmDelete(deletion)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(app.store.isFile(other))
        XCTAssertTrue(app.shared.sessions.session(id: session.id) === session)
        XCTAssertFalse(session.isClosed)
        XCTAssertEqual(session.currentText, "没存的字\n")
    }

    /// 出错的提示还排着、没人看过，窗口就关了：改进横幅，不跟着窗口丢掉。
    func testUnseenErrorsMoveToTheBanner() throws {
        let app = try makeApp()
        app.first.showError(title: "移动失败", message: "甲")
        app.first.showError(title: "导入失败", message: "乙")
        app.first.dismissFirstDialog()
        app.shared.unregisterWindow(app.first.windowID)
        XCTAssertEqual(app.second.notice?.notice.title, "导入失败")
        XCTAssertEqual(app.shared.notices.entries.count, 1)
    }

    /// 窗口关了，它发起的操作才做完：没做成的进横幅，别的窗口看得到；要接着问的没有人回答，当作取消。
    func testOperationsOutlivingTheirWindow() async throws {
        let gate = DispatchSemaphore(value: 0)
        let app = try makeApp(trashItem: { _ in
            gate.wait()
            throw CocoaError(.fileWriteNoPermission)
        })
        let path = try await app.store.createDocument(in: folder, named: "删不掉")
        app.first.requestDelete([path])
        app.first.confirmDelete(try XCTUnwrap(app.first.pendingDeleteRequest))
        app.shared.unregisterWindow(app.first.windowID)
        gate.signal()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(app.first.dialogs.all.isEmpty, "移不进「最近删除」，也不会接着问要不要永久删除")
        XCTAssertTrue(app.store.isFile(path))

        app.first.rename(path: "\(folder)/没有这一篇.md", to: "新名.md")
        try await waitUntil { app.shared.currentNotice != nil }
        XCTAssertEqual(app.shared.currentNotice?.notice.title, "重新命名失败")
        XCTAssertTrue(app.first.dialogs.all.isEmpty && app.second.dialogs.all.isEmpty)
        app.shared.dismissNotice(try XCTUnwrap(app.shared.currentNotice?.id))
        XCTAssertNil(app.shared.currentNotice)
    }

    // MARK: - App级的提问

    /// 每个窗口都看得到，在哪个窗口答都只算一次，别的跟着撤下。窗口关了，问题还在。换了一次提问，上一次的按钮不能答到新的上面。
    func testSharedQuestionIsAnsweredOnceForEveryWindow() async throws {
        let sync = CloudPreferencesSync(
            cloudStore: InMemoryCloudKVStore(), defaults: MemoryDefaults(),
            deviceFamily: .phone, accountIdentity: { nil }
        )
        let app = try makeApp(preferencesSync: sync)
        func questions(in win: WindowModel) -> [SharedQuestion] {
            win.dialogs.all.compactMap { if case .question(let question) = $0 { question } else { nil } }
        }
        app.shared.syncsPreferencesWithICloud = true
        sync.initialSyncDidTimeOut()
        let old = app.shared.openQuestions
        XCTAssertEqual(old.map(\.subject), [.preferencesSync(.timedOut)])
        try await waitUntil { questions(in: app.first) == old && questions(in: app.second) == old }

        app.shared.unregisterWindow(app.first.windowID)
        XCTAssertEqual(app.shared.openQuestions, old)
        let third = WindowModel(shared: app.shared, isPrimaryWindow: false)
        try await waitUntil { questions(in: third) == old }
        third.answer(old[0]) { $0.retryPreferencesSync() }
        XCTAssertTrue(app.shared.syncsPreferencesWithICloud)
        try await waitUntil { questions(in: app.second).isEmpty }
        XCTAssertTrue(questions(in: app.first).isEmpty)

        sync.initialSyncDidTimeOut()
        try await waitUntil { questions(in: app.second) == app.shared.openQuestions }
        XCTAssertNotEqual(app.shared.openQuestions, old)
        app.second.answer(old[0]) { _ in XCTFail("上一次提问的按钮") }
        XCTAssertEqual(questions(in: app.second), app.shared.openQuestions)
        // 按下去的那一刻问题刚好作废：窗口里还没撤下，也不算
        let current = app.shared.openQuestions[0]
        app.shared.acknowledgePreferencesSyncPrompt(.timedOut)
        app.second.answer(current) { _ in XCTFail("已经作废的提问") }
    }

    // MARK: - 随机序列

    /// 两个窗口、几个真的文件，提问、回答、存盘、外部改动、换掉、删掉、重扫、关窗口随机交错。每一步核对：
    /// 删掉的、改了名的正好是当初问的那一个；目标没变的提问一定做得成；目标变了的，重扫以后自动撤下，抢先按了也不做。
    /// 重放一段：TEST_RUNNER_MDMDE_TARGET_SEED=种子；多跑几段：TEST_RUNNER_MDMDE_TARGET_SEQUENCES=n。
    func testRandomQuestionsOnlyTouchTheirTargets() async throws {
        let environment = ProcessInfo.processInfo.environment
        let first = UInt64(environment["MDMDE_TARGET_SEED"] ?? "")
        let count = UInt64(environment["MDMDE_TARGET_SEQUENCES"] ?? "") ?? (first == nil ? 25 : 1)
        var reached: [String: Int] = [:]
        for seed in (first ?? 1)..<((first ?? 1) + count) {
            let run = TargetRun(try makeApp(), seed: seed)
            if let problem = try await run.play() { return XCTFail("种子\(seed)：\(problem)\n\(run.log.joined(separator: "\n"))") }
            reached.merge(run.reached, uniquingKeysWith: +)
        }
        guard first == nil else { return }
        for kind in ["删，目标变了抢先按", "改，目标变了抢先按", "删，自己存过盘以后按", "改，自己存过盘以后按", "窗口关了还按"] {
            XCTAssertGreaterThan(reached[kind] ?? 0, 0, "这几段里一次都没走到：\(kind)")
        }
    }

    // MARK: - 工具

    private let folder = WorkspaceStore.defaultWorkspacePath
    private static let gb18030 = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
    )

    fileprivate struct App {
        let store: WorkspaceStore
        let shared: SharedAppStore
        var first: WindowModel
        let second: WindowModel
        /// 「最近删除」。
        let trash: URL
    }

    private func makeApp(
        canTrash: Bool = true, trashItem: (@Sendable (URL) throws -> Void)? = nil, preferencesSync: CloudPreferencesSync? = nil
    ) throws -> App {
        let (root, defaults) = makeIsolatedStorage()
        let trash = root.appending(path: "最近删除")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let store = WorkspaceStore(
            defaults: defaults, documentsDirectoryURL: root.appending(path: "Documents", directoryHint: .isDirectory),
            trashItem: trashItem ?? { url in
                guard canTrash else { throw CocoaError(.fileWriteNoPermission) }
                try FileManager.default.moveItem(at: url, to: trash.appending(path: UUID().uuidString))
            }
        )
        let shared = SharedAppStore(store: store, defaults: defaults, preferencesSync: preferencesSync)
        return App(
            store: store, shared: shared, first: WindowModel(shared: shared, isPrimaryWindow: false),
            second: WindowModel(shared: shared, isPrimaryWindow: false), trash: trash
        )
    }

    /// 别的App原地改写，还是那个文件。
    private func edit(_ url: URL, _ text: String) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }
}

/// 一段随机序列。每个文件的内容都不一样，按内容认是哪一个。
@MainActor
private final class TargetRun {
    private struct Ask {
        let id: UUID
        let window: UUID
        let path: WorkspacePath
        let deletes: Bool
        let session: SessionID?
        let answer: (WindowModel) -> Void
        /// 还等着回答。
        var isOpen = true
        /// 它问的已经不是原来那个了。
        var isStale = false
        /// 问着的时候这篇自己存过盘。
        var hasSaved = false
    }

    private var app: WindowDialogTests.App
    private var random: SplitMix
    private(set) var log: [String] = []
    private let folder = WorkspaceStore.defaultWorkspacePath
    /// 路径 → 磁盘上该是什么内容。
    private var files: [WorkspacePath: String] = [:]
    private var trashed: Set<String> = []
    private var asks: [Ask] = []
    private var closed: [WindowModel] = []
    /// 要查的几种情形各走到几次。
    private(set) var reached: [String: Int] = [:]
    private var serial = 0

    init(_ app: WindowDialogTests.App, seed: UInt64) {
        self.app = app
        random = SplitMix(state: seed)
    }

    private func text() -> String { serial += 1; return "内容\(serial)\n" }
    private func url(_ path: WorkspacePath) -> URL { app.store.documentsDirectoryURL.appending(path: path.inner) }
    private func window(_ id: UUID) -> WindowModel? { ([app.first, app.second] + closed).first { $0.windowID == id } }

    /// 多数时候挑正问着的那几个，不然碰不到「问着的时候它变了」。
    private func somePath() -> WorkspacePath? {
        let asked = Set(asks.filter(\.isOpen).map(\.path)).intersection(files.keys).sorted()
        return (Int.random(in: 0..<3, using: &random) > 0 ? asked.randomElement(using: &random) : nil) ?? files.keys.sorted().randomElement(using: &random)
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(4)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    func play() async throws -> String? {
        for name in ["甲", "乙", "丙"] {
            let path = try await app.store.createDocument(in: folder, named: name)
            files[path] = text()
            try Data((files[path] ?? "").utf8).write(to: url(path))
        }
        await app.store.rescanAllWorkspacesAsync()
        // 有的一开始就开着，问的时候会话已经在了
        for path in files.keys.sorted() where Bool.random(using: &random) { _ = await openSession(path) }
        for _ in 0..<Int.random(in: 8...20, using: &random) {
            if let problem = try await step() { return problem }
            if let problem = await check() { return problem }
        }
        return nil
    }

    private func step() async throws -> String? {
        let path = somePath()
        switch Int.random(in: 0..<20, using: &random) {
        case 0...5:
            guard let path = files.keys.sorted().randomElement(using: &random), app.store.isFile(path) else { return nil }
            ask(path, deletes: Bool.random(using: &random), in: Bool.random(using: &random) ? app.first : app.second)
        case 6...11: return await answer()
        case 12, 13:
            guard let path, let session = await openSession(path) else { return nil }
            let new = text()
            log.append("\(path.address)自己存成\(new.dropLast())")
            session.applyExternalBatchReplacement(new)
            guard await session.flushSaveIfNeeded() else { return "\(path.address)存不进去" }
            files[path] = new
            // 删除连内容一起认，后来才打开的会话存的盘不知道来历；改名只认文件
            markStale(path) { $0.deletes && $0.session != session.id }
            for index in asks.indices where asks[index].path == path { asks[index].hasSaved = true }
            if Bool.random(using: &random) { return await answer(about: path) }
        case 14, 15:
            guard let path else { return nil }
            let new = text(), replaces = Bool.random(using: &random)
            log.append("\(path.address)在外面\(replaces ? "换成了" : "改成了")\(new.dropLast())")
            if replaces {
                try Data(new.utf8).write(to: url(path), options: .atomic)
            } else {
                let handle = try FileHandle(forWritingTo: url(path))
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: Data(new.utf8))
                try handle.close()
            }
            files[path] = new
            markStale(path) { replaces || $0.deletes }
            await app.shared.sessions.existingSession(for: path)?.scheduleExternalModificationCheck(force: true).value
            switch Int.random(in: 0..<3, using: &random) {
            case 0: return await rescan()
            case 1: return await answer(about: path)
            default: break
            }
        case 16:
            guard let path, files.count > 1 else { return nil }
            log.append("\(path.address)在外面被删了")
            try FileManager.default.removeItem(at: url(path))
            files[path] = nil
            markStale(path) { _ in true }
            return await rescan()
        case 17: return await rescan()
        case 18:
            log.append("关掉第一个窗口，另开一个")
            app.shared.unregisterWindow(app.first.windowID)
            for index in asks.indices where asks[index].window == app.first.windowID { asks[index].isOpen = false }
            closed.append(app.first)
            app.first = WindowModel(shared: app.shared, isPrimaryWindow: false)
        default:
            let path: WorkspacePath = "\(folder)/新\(serial).md", new = text()
            log.append("外面放进来\(path.address)，\(new.dropLast())")
            try Data(new.utf8).write(to: url(path))
            files[path] = new
            return await rescan()
        }
        return nil
    }

    private func markStale(_ path: WorkspacePath, where changes: (Ask) -> Bool) {
        for index in asks.indices where asks[index].path == path && changes(asks[index]) { asks[index].isStale = true }
    }

    private func ask(_ path: WorkspacePath, deletes: Bool, in win: WindowModel) {
        if deletes { win.requestDelete([path]) } else { win.requestRename(path) }
        guard let dialog = win.dialogs.all.last else { return }
        log.append("\(win === app.first ? "一" : "二")号窗口问\(deletes ? "删" : "改")\(path.address)")
        // 同一种只留一个
        for index in asks.indices where asks[index].window == win.windowID && asks[index].deletes == deletes { asks[index].isOpen = false }
        let name = "改\(serial).md"
        serial += 1
        asks.append(Ask(
            id: dialog.id, window: win.windowID, path: path, deletes: deletes, session: app.shared.sessions.existingSession(for: path)?.id
        ) { win in
            if case .delete(let request) = dialog { win.confirmDelete(request) }
            if case .rename(let request) = dialog { win.confirmRename(request, to: name) }
        })
    }

    /// 答一个问过的，早就有了结果的、窗口关了的也去按一下。`path`：刚变了的那一个，抢在重扫前面按。
    private func answer(about path: WorkspacePath? = nil) async -> String? {
        let open = asks.indices.filter { asks[$0].isOpen && (path == nil || asks[$0].path == path) }
        if path != nil, open.isEmpty { return nil }
        guard let index = (Int.random(in: 0..<4, using: &random) > 0 ? open.randomElement(using: &random) : nil) ?? asks.indices.randomElement(using: &random)
        else { return nil }
        let ask = asks[index], win = window(ask.window)
        guard Int.random(in: 0..<4, using: &random) > 0 else {
            log.append("取消\(ask.deletes ? "删" : "改")\(ask.path.address)")
            win?.cancelDialog(ask.id)
            asks[index].isOpen = false
            return nil
        }
        log.append("确认\(ask.deletes ? "删" : "改")\(ask.path.address)\(ask.isOpen ? "" : "（早就有结果了）")\(ask.isStale ? "（目标变了）" : "")")
        guard let win else { return nil }
        // 目标变了的，应用内别的操作带出来的重扫可能已经把它撤下了
        let isAsking = ask.isOpen && win.dialogs.all.contains { $0.id == ask.id }
        let before = app.store.files
        if closed.contains(where: { $0 === win }) { reached["窗口关了还按", default: 0] += 1 }
        if isAsking, ask.isStale || ask.hasSaved {
            reached["\(ask.deletes ? "删" : "改")，\(ask.isStale ? "目标变了抢先按" : "自己存过盘以后按")", default: 0] += 1
        }
        ask.answer(win)
        asks[index].isOpen = false
        guard isAsking else { return nil }
        if ask.isStale {
            guard await waitUntil({ win.pendingErrorAlert != nil }) else { return "目标变了，按了没有说做不了" }
            win.pendingErrorAlert = nil
            return nil
        }
        guard await waitUntil({ !app.store.isFile(ask.path) || win.pendingErrorAlert != nil }), win.pendingErrorAlert == nil else {
            return "目标没变，却没有做成：\(win.pendingErrorAlert?.message ?? "没有动静")"
        }
        let contents = files.removeValue(forKey: ask.path) ?? ""
        if ask.deletes {
            trashed.insert(contents)
        } else {
            guard let new = app.store.files.first(where: { !before.contains($0) }) else { return "改了名却不在列表里" }
            files[new] = contents
        }
        // 应用内的删除、改名：别处问着它的都撤下
        for index in asks.indices where asks[index].path == ask.path { asks[index].isOpen = false }
        return nil
    }

    private func openSession(_ path: WorkspacePath) async -> DocumentSession? {
        if let session = app.shared.sessions.existingSession(for: path), session.isLoaded { return session }
        guard app.store.isFile(path) else { return nil }
        app.second.openFile(path)
        guard let session = app.second.documentSession(for: path), await waitUntil({ session.isLoaded }) else { return nil }
        return session
    }

    private func rescan() async -> String? {
        log.append("重扫")
        await app.store.rescanAllWorkspacesAsync()
        for index in asks.indices where asks[index].isStale { asks[index].isOpen = false }
        return nil
    }

    private func check() async -> String? {
        for win in [app.first, app.second] {
            let expected = asks.filter { $0.isOpen && $0.window == win.windowID }.map(\.id)
            let changed = Set(asks.filter(\.isStale).map(\.id))
            guard await waitUntil({
                let queued = win.dialogs.all.map(\.id)
                return queued == expected.filter { !changed.contains($0) || queued.contains($0) }
            }) else {
                let names = Dictionary(uniqueKeysWithValues: asks.map { ($0.id, "\($0.deletes ? "删" : "改")\($0.path.address)") })
                return "\(win === app.first ? "一" : "二")号窗口排着\(win.dialogs.all.map { names[$0.id] ?? "别的" })，该是\(expected.map { names[$0] ?? "" })"
            }
        }
        for (path, contents) in files where (try? String(contentsOf: url(path), encoding: .utf8)) != contents {
            return "\(path.address)里该是\(contents.dropLast())，是\((try? String(contentsOf: url(path), encoding: .utf8)) ?? "没有")"
        }
        let names = (try? FileManager.default.contentsOfDirectory(at: app.trash, includingPropertiesForKeys: nil)) ?? []
        let gone = Set(names.compactMap { try? String(contentsOf: $0, encoding: .utf8) })
        return gone == trashed ? nil : "删掉的是\(gone.sorted())，该是\(trashed.sorted())"
    }
}
