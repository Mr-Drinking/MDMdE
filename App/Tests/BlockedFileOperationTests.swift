// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 文件操作被打开着的文稿挡下时，说清是哪一篇、为什么，提示框上能直接打开它（修复重构计划 3E-6 第 2 件）。
/// 和原件断开的文稿另存副本以后不再挡（3E-6 补）。
///
/// 挡住的原因（`PendingUnsavedClose.Reason`）：有冲突没处理、改动存不进原文件、原件在别处被删了还有没存的改动，
/// 和 iCloud 用不了时锁住的。最后一种要 iCloud 的环境，在 `ICloudUnsavedChangesTests` 里。
@MainActor
final class BlockedFileOperationTests: XCTestCase {

    // MARK: - 说清是哪一篇、为什么

    /// 改名、删除、移动各被一种原因挡下：错误带着挡住它的那篇文稿（移动的是文件夹时，是里面的那一篇）和原因；
    /// 窗口的提示框按原因说一句，单纯的冲突不说成存不进去；提示框记着那一篇，给「打开这篇文稿」用。
    func testEachReasonIsReportedWithTheDocumentThatBlocks() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let conflictFolder = try await store.createFolder(in: folder, named: "冲突")
        let failingFolder = try await store.createFolder(in: folder, named: "存不进")
        let deletedFolder = try await store.createFolder(in: folder, named: "已删")
        let target = try await store.createFolder(in: folder, named: "目标")
        let conflictDoc = try await store.createDocument(in: conflictFolder, named: "甲")
        let failingDoc = try await store.createDocument(in: failingFolder, named: "乙")
        let deletedDoc = try await store.createDocument(in: deletedFolder, named: "丙")

        // 有冲突没处理（本机也有没存的字）：改名被挡下
        win.openFile(conflictDoc)
        let conflicted = try await loadedSession(conflictDoc, in: win)
        try await makeConflict(conflicted, localText: "甲没存的字。")
        win.rename(path: conflictDoc, to: "甲改")
        let renameAlert = try await alert(titled: "重新命名失败", in: win)
        XCTAssertEqual(renameAlert.blockingDocument, conflictDoc)
        XCTAssertTrue(renameAlert.message.contains("“甲.md”"), renameAlert.message)
        XCTAssertTrue(renameAlert.message.contains("冲突还没处理"), renameAlert.message)
        XCTAssertFalse(renameAlert.message.contains("存不进"), "单纯的冲突不说成存不进去：\(renameAlert.message)")
        XCTAssertTrue(store.isFile(conflictDoc), "被挡下时还没动文件")
        let conflictError = try await blockedError {
            try await shared.sessions.withClosedDocuments(at: [conflictFolder]) {}
        }
        XCTAssertEqual(conflictError.blockedBy?.path, conflictDoc)
        XCTAssertEqual(conflictError.blockedBy?.reason, .conflict(hasLocalChanges: true))
        win.pendingErrorAlert = nil

        // 改动存不进原文件（原件只读）：删除被挡下
        win.openFile(failingDoc, inNewTab: true)
        let failing = try await loadedSession(failingDoc, in: win)
        failing.applyExternalBatchReplacement("乙存不进的字。")
        let failingURL = try XCTUnwrap(store.url(for: failingDoc))
        try makeReadOnly(failingURL)
        win.confirmDelete(PendingDeleteRequest(paths: [failingDoc], isPermanentFallback: false))
        let deleteAlert = try await alert(titled: "删除失败", in: win)
        XCTAssertEqual(deleteAlert.blockingDocument, failingDoc)
        XCTAssertTrue(deleteAlert.message.contains("“乙.md”"), deleteAlert.message)
        XCTAssertTrue(deleteAlert.message.contains("存不进原文件"), deleteAlert.message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: failingURL.path), "被挡下时还没动文件")
        let failedError = try await blockedError {
            try await shared.sessions.withClosedDocuments(at: [failingDoc]) {}
        }
        XCTAssertEqual(failedError.blockedBy?.path, failingDoc)
        XCTAssertEqual(failedError.blockedBy?.reason, .saveFailed)
        win.pendingErrorAlert = nil

        // 原件已在别处被删，还有没存的字：移动它所在的文件夹被挡下，挡住的是里面的那一篇
        win.openFile(deletedDoc, inNewTab: true)
        let deleted = try await loadedSession(deletedDoc, in: win)
        deleted.applyExternalBatchReplacement("丙没存的字。")
        try await deleteBehind(deleted, store: store)
        win.move(paths: [deletedFolder], toFolder: target)
        let moveAlert = try await alert(titled: "移动失败", in: win)
        XCTAssertEqual(moveAlert.blockingDocument, deletedDoc, "挡住的是文件夹里的那一篇，不是文件夹")
        XCTAssertTrue(moveAlert.message.contains("“丙.md”"), moveAlert.message)
        XCTAssertTrue(moveAlert.message.contains("已在别处被删除"), moveAlert.message)
        XCTAssertTrue(store.isFolder(deletedFolder), "被挡下时还没动文件")
        let deletedError = try await blockedError {
            try await shared.sessions.withClosedDocuments(at: [deletedFolder]) {}
        }
        XCTAssertEqual(deletedError.blockedBy?.path, deletedDoc)
        XCTAssertEqual(deletedError.blockedBy?.reason, .deletedRemotely)

        // 都没有替用户放弃：三个会话都还开着，字都还在
        XCTAssertFalse(conflicted.isClosed || failing.isClosed || deleted.isClosed)
        XCTAssertEqual(conflicted.currentText, "甲没存的字。")
        XCTAssertEqual(failing.currentText, "乙存不进的字。")
        XCTAssertEqual(deleted.currentText, "丙没存的字。")
    }

    /// 别的会被打开着的文稿挡下的入口，提示框也都按原因说、记着挡住它的那一篇：移除外部文件夹、生成副本、拷贝、共享、
    /// 在此处粘贴（拷贝的）、挪到本地工作区根目录。删除、改名、移动见上一条，关 iCloud 云盘见 `ICloudUnsavedChangesTests`。
    func testOtherBlockedEntriesAlsoNameTheDocument() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let outside = app.root.appending(path: "Outside/外部", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("外部的原文。\n".utf8).write(to: outside.appending(path: "外.md"))
        let workspace = try await store.mountExternalFolder(url: outside)
        let doc = "\(workspace.name)/外.md"
        try await waitUntil { store.isFile(doc) }

        // 外部文件夹里的这一篇有冲突没处理（本机没有改动）
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        session.hasExternalConflict = true

        let entries: [(title: String, run: () -> Void)] = [
            ("无法移除工作区", { win.removeWorkspace(named: workspace.name) }),
            ("复制失败", { win.duplicate(path: doc) }),
            ("拷贝失败", { win.copyFileTreeItem(doc) }),
            ("无法共享", { win.shareFileTreeItem(doc) }),
            ("粘贴失败", {
                win.setFileClipboard(.copy, path: doc)
                win.pasteFileTreeItem(intoFolder: self.folder)
            }),
            ("粘贴失败", {
                win.setFileClipboard(.copy, path: doc)
                win.pasteFileTreeItem(intoRootICloud: false)
            }),
            ("移动失败", { win.moveToLocalRoot(paths: [doc]) }),
        ]
        for (index, entry) in entries.enumerated() {
            entry.run()
            let shown = try await alert(titled: entry.title, in: win)
            XCTAssertEqual(shown.blockingDocument, doc, "第\(index + 1)个入口：\(entry.title)")
            XCTAssertTrue(shown.message.contains("“外.md”在别处被修改了"), "第\(index + 1)个入口：\(shown.message)")
            win.pendingErrorAlert = nil
        }
        XCTAssertFalse(session.isClosed)
        XCTAssertNotNil(store.workspace(named: workspace.name), "外部文件夹没有移除")
        XCTAssertTrue(store.isFile(doc), "文稿没有挪走")
    }

    // MARK: - 打开这篇文稿

    /// 「打开这篇文稿」：本窗口已经有标签页开着它就切过去，不多开；它就在当前页就留在这里。
    /// 没有标签页开着它（会话只留在池里）就新开一个标签页，原来的当前页不动；新标签页显示的是池里那个会话，
    /// 带着冲突，不是从磁盘重新读一份。
    func testOpenBlockingDocumentSwitchesToItsTabOrOpensANewOne() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let docA = try await store.createDocument(in: folder, named: "甲")
        let docB = try await store.createDocument(in: folder, named: "乙")
        let docC = try await store.createDocument(in: folder, named: "丙")

        // 已开：甲在第一个标签页上，有冲突（本机没有改动）；当前是第二个标签页上的乙
        win.openFile(docA)
        let sessionA = try await loadedSession(docA, in: win)
        let tabA = win.selectedID
        sessionA.hasExternalConflict = true
        win.openFile(docB, inNewTab: true)
        _ = try await loadedSession(docB, in: win)
        let tabB = win.selectedID
        win.rename(path: docA, to: "甲改")
        let renameAlert = try await alert(titled: "重新命名失败", in: win)
        XCTAssertEqual(renameAlert.blockingDocument, docA)
        XCTAssertFalse(renameAlert.message.contains("存不进"), "本机没有改动的冲突不说成存不进去：\(renameAlert.message)")
        win.pendingErrorAlert = nil
        win.openBlockingDocument(docA)
        XCTAssertEqual(win.selectedID, tabA, "切到开着它的那个标签页")
        XCTAssertEqual(win.tabs.count, 2, "不多开一个")
        XCTAssertEqual(win.tabs.first { $0.id == tabB }?.documentPath, docB, "乙的标签页不动")
        win.openBlockingDocument(docA)
        XCTAssertEqual(win.selectedID, tabA, "它就在当前页：留在这里")
        XCTAssertEqual(win.tabs.count, 2)

        // 没开：丙在第二个标签页上开过又换回乙，会话照规矩留在非活跃的缓存里，没有标签页指着它；之后来了冲突版本
        win.selectTab(tabB)
        win.openFile(docC)
        let sessionC = try await loadedSession(docC, in: win)
        win.openFile(docB)
        try await waitUntil { win.currentDocument == docB }
        XCTAssertFalse(win.tabs.contains { $0.documentPath == docC })
        XCTAssertTrue(shared.sessions.rawSession(for: docC) === sessionC, "会话还留在池里")
        let textInSession = sessionC.currentText
        sessionC.hasExternalConflict = true
        // 磁盘上换成别的字（不通知会话）：新标签页要是从磁盘重新读一份，读到的就是这一句
        try Data("磁盘上后来的字。\n".utf8).write(to: sessionC.fileURL, options: .atomic)

        win.confirmDelete(PendingDeleteRequest(paths: [docC], isPermanentFallback: false))
        let deleteAlert = try await alert(titled: "删除失败", in: win)
        XCTAssertEqual(deleteAlert.blockingDocument, docC)
        let cleanConflict = try await blockedError {
            try await shared.sessions.withClosedDocuments(at: [docC]) {}
        }
        XCTAssertEqual(cleanConflict.blockedBy?.reason, .conflict(hasLocalChanges: false))
        win.pendingErrorAlert = nil

        win.openBlockingDocument(docC)
        XCTAssertEqual(win.tabs.count, 3, "新开一个标签页")
        XCTAssertEqual(win.currentDocument, docC)
        XCTAssertNotEqual(win.selectedID, tabB)
        XCTAssertEqual(win.tabs.first { $0.id == tabB }?.documentPath, docB, "原来的当前页不动")
        XCTAssertEqual(win.tabs.first { $0.id == tabA }?.documentPath, docA)
        XCTAssertTrue(win.documentSession(for: docC) === sessionC, "显示的是池里那个会话")
        XCTAssertTrue(sessionC.hasExternalConflict, "冲突还在，横幅照样显示")
        XCTAssertEqual(sessionC.currentText, textInSession, "不是从磁盘重新读的")
    }

    /// 挡住的那篇开在另一个窗口里：在这个窗口新开一个标签页，显示的是同一个会话，带着没存的字和冲突，不从磁盘重新读。
    /// 原件已在别处被删、文件列表里已经没有它的，也照样打开。
    func testOpenBlockingDocumentShownInAnotherWindow() async throws {
        let app = try makeApp()
        let (store, first, second) = (app.store, app.first, app.second)
        let conflictFolder = try await store.createFolder(in: folder, named: "冲突")
        let deletedFolder = try await store.createFolder(in: folder, named: "已删")
        let target = try await store.createFolder(in: folder, named: "目标")
        let conflictDoc = try await store.createDocument(in: conflictFolder, named: "甲")
        let deletedDoc = try await store.createDocument(in: deletedFolder, named: "乙")

        // 这两篇都开在第二个窗口里，各有没存的字：甲有冲突，乙的原件在别处被删了
        second.openFile(conflictDoc)
        let conflicted = try await loadedSession(conflictDoc, in: second)
        try await makeConflict(conflicted, localText: "第二个窗口里没存的字。")
        second.openFile(deletedDoc, inNewTab: true)
        let deleted = try await loadedSession(deletedDoc, in: second)
        deleted.applyExternalBatchReplacement("删之前没存的字。")
        try await deleteBehind(deleted, store: store)
        let firstStartTab = first.selectedID

        // 第一个窗口里删甲所在的文件夹：挡下，打开甲
        first.confirmDelete(PendingDeleteRequest(paths: [conflictFolder], isPermanentFallback: false))
        let deleteAlert = try await alert(titled: "删除失败", in: first)
        XCTAssertEqual(deleteAlert.blockingDocument, conflictDoc)
        first.pendingErrorAlert = nil
        first.openBlockingDocument(conflictDoc)
        XCTAssertEqual(first.tabs.count, 2, "在这个窗口新开一个标签页")
        XCTAssertEqual(first.currentDocument, conflictDoc)
        XCTAssertEqual(first.tabs.first { $0.id == firstStartTab }?.currentPage, .startPage, "原来的当前页不动")
        XCTAssertTrue(first.documentSession(for: conflictDoc) === conflicted, "是第二个窗口里那个会话")
        XCTAssertEqual(conflicted.currentText, "第二个窗口里没存的字。")
        XCTAssertTrue(conflicted.hasExternalConflict)
        XCTAssertEqual(store.readTextFromDisk(at: conflictDoc), "别处的版本。\n", "磁盘上的没动")
        XCTAssertTrue(second.tabs.contains { $0.documentPath == conflictDoc }, "第二个窗口里照样开着")

        // 第一个窗口里移动乙所在的文件夹：挡下；乙已经不在文件列表里了，照样打开
        first.move(paths: [deletedFolder], toFolder: target)
        let moveAlert = try await alert(titled: "移动失败", in: first)
        XCTAssertEqual(moveAlert.blockingDocument, deletedDoc)
        first.pendingErrorAlert = nil
        XCTAssertFalse(store.isFile(deletedDoc))
        first.openBlockingDocument(deletedDoc)
        XCTAssertEqual(first.tabs.count, 3)
        XCTAssertEqual(first.currentDocument, deletedDoc)
        XCTAssertTrue(first.documentSession(for: deletedDoc) === deleted, "是第二个窗口里那个会话")
        XCTAssertEqual(deleted.currentText, "删之前没存的字。")
        XCTAssertEqual(deleted.detachment, .deletedRemotely, "删除横幅照样显示")
    }

    /// 提示框开着的时候，挡住的那篇在「文件」App 里被改了名：「打开这篇文稿」跟着改名以后的那一篇走。
    /// 已经找不到的（会话关了，文件也不在了）提示找不到，不新开标签页。
    func testOpenBlockingDocumentFollowsAnExternalRenameAndSaysWhenItIsGone() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let doc = try await store.createDocument(in: folder, named: "甲")
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        let docTab = win.selectedID
        session.hasExternalConflict = true
        win.newTab(animated: false)
        win.confirmDelete(PendingDeleteRequest(paths: [doc], isPermanentFallback: false))
        let deleteAlert = try await alert(titled: "删除失败", in: win)
        XCTAssertEqual(deleteAlert.blockingDocument, doc)

        let oldURL = try XCTUnwrap(store.url(for: doc))
        try await coordinatedMove(oldURL, to: oldURL.deletingLastPathComponent().appending(path: "甲改名.md"))
        let renamed = "\(folder)/甲改名.md"
        try await waitUntil { session.logicalPath == renamed }
        XCTAssertEqual(win.pendingErrorAlert?.blockingDocument, renamed, "提示框记着的那一篇跟着改名")
        win.pendingErrorAlert = nil
        win.openBlockingDocument(renamed)
        XCTAssertEqual(win.selectedID, docTab, "切到开着它的那个标签页")
        XCTAssertTrue(win.documentSession(for: renamed) === session)

        let tabCount = win.tabs.count
        win.openBlockingDocument("\(folder)/没有这篇.md")
        XCTAssertEqual(win.tabs.count, tabCount, "找不到就不新开")
        XCTAssertEqual(win.toastMessage, "找不到文稿“没有这篇.md”")
    }

    // MARK: - 另存副本以后（修复重构计划 3E-6 补）

    /// 原件已在别处被删、还有没存的字：横幅上的「另存副本」成功以后，改动算已经留下了（作者 2026-12-16 定）。
    /// 拷贝、共享前的存盘和删它所在的文件夹都不再被它挡下，删文件夹时这一篇直接放弃；被删的原件始终没有被写回来。
    /// 另存以后字又变了（不管从哪里来的）又算没留下：又挡下，提示让用户到那一页点「另存副本」或「关闭标签页」。
    func testDeletedDocumentStopsBlockingFileOperationsOnceSavedAsACopy() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let deletedFolder = try await store.createFolder(in: folder, named: "已删")
        let doc = try await store.createDocument(in: deletedFolder, named: "甲")
        let copies = store.externalDocumentsFolderURL

        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        let docTab = win.selectedID
        let originalURL = session.fileURL
        session.applyExternalBatchReplacement("甲没存的字。")
        try await deleteBehind(session, store: store)
        XCTAssertTrue(session.needsAttentionBeforeLeaving, "另存之前离开要问")

        // 横幅上的「另存副本」（`DocumentTabView`）调的就是这一句
        let firstName = await session.saveCopyOfCurrentText(into: copies)
        let firstCopy = try XCTUnwrap(firstName)
        XCTAssertEqual(try String(contentsOf: copies.appending(path: firstCopy), encoding: .utf8), "甲没存的字。\n")
        XCTAssertEqual(session.detachment, .deletedRemotely, "横幅照样显示")
        XCTAssertFalse(session.needsAttentionBeforeLeaving, "另存以后改动算已经留下了，离开不再问")
        do {
            try await shared.sessions.flushSaves(under: deletedFolder)
        } catch {
            XCTFail("另存以后拷贝、共享前的存盘不再被它挡下：\(error)")
        }

        // 字又变了（不经过键盘）：又算没留下，删它所在的文件夹又被挡下
        appendTextWithoutKeyboard("又改的字。", to: session, in: win)
        XCTAssertEqual(session.currentText, "甲没存的字。又改的字。")
        XCTAssertTrue(session.needsAttentionBeforeLeaving, "另存以后字又变了，离开又要问")
        win.confirmDelete(PendingDeleteRequest(paths: [deletedFolder], isPermanentFallback: true))
        let blockedAlert = try await alert(titled: "删除失败", in: win)
        XCTAssertEqual(blockedAlert.blockingDocument, doc)
        XCTAssertTrue(blockedAlert.message.contains("“甲.md”已在别处被删除"), blockedAlert.message)
        XCTAssertTrue(blockedAlert.message.contains("“另存副本”"), "提示让用户到那一页点横幅上的按钮：\(blockedAlert.message)")
        XCTAssertTrue(blockedAlert.message.contains("“关闭标签页”"), blockedAlert.message)
        XCTAssertTrue(store.isFolder(deletedFolder), "被挡下时还没动文件")
        win.pendingErrorAlert = nil
        _ = try await blockedError {
            try await shared.sessions.flushSaves(under: deletedFolder)
        }
        // 没有排出往原件写的自动保存：等过自动保存的那 2 秒，被删的原件没有被写回来
        try await Task.sleep(for: .milliseconds(2500))
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path), "被删的原件不能被写回来")

        // 再另存一次：又不挡了，删它所在的文件夹时这一篇直接放弃，两份副本都在
        let secondName = await session.saveCopyOfCurrentText(into: copies)
        let secondCopy = try XCTUnwrap(secondName)
        XCTAssertEqual(try String(contentsOf: copies.appending(path: secondCopy), encoding: .utf8), "甲没存的字。又改的字。\n")
        XCTAssertFalse(session.needsAttentionBeforeLeaving)
        win.confirmDelete(PendingDeleteRequest(paths: [deletedFolder], isPermanentFallback: true))
        try await waitUntil { !store.isFolder(deletedFolder) || win.pendingErrorAlert != nil }
        XCTAssertNil(win.pendingErrorAlert?.message, "另存以后删它所在的文件夹不再被它挡下")
        XCTAssertFalse(store.isFolder(deletedFolder))
        XCTAssertTrue(session.isClosed, "这一篇直接放弃了")
        XCTAssertNil(shared.sessions.rawSession(for: doc))
        XCTAssertEqual(win.tabs.first { $0.id == docTab }?.currentPage, .startPage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copies.appending(path: firstCopy).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copies.appending(path: secondCopy).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
    }

    /// 原件已在别处被删的文稿另存副本以后，从标签栏关它（标签页总览也是 `closeTab`）、同标签换文稿都不再弹补救框，
    /// 直接放弃，不进「最近关闭」。另存以后字又变了：关它又问（原因是原件已删），再另存一次又不问了。
    func testDeletedDocumentClosesWithoutAskingOnceSavedAsACopy() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let closedDoc = try await store.createDocument(in: folder, named: "甲")
        let switchedDoc = try await store.createDocument(in: folder, named: "乙")
        let otherDoc = try await store.createDocument(in: folder, named: "丙")
        let copies = store.externalDocumentsFolderURL

        // 甲：另存以后从标签栏关它
        win.openFile(closedDoc)
        let closed = try await loadedSession(closedDoc, in: win)
        let closedTab = win.selectedID
        closed.applyExternalBatchReplacement("甲没存的字。")
        try await deleteBehind(closed, store: store)
        let closedCopy = await closed.saveCopyOfCurrentText(into: copies)
        XCTAssertNotNil(closedCopy)
        win.closeTab(closedTab)
        try await waitUntil { !win.tabs.contains { $0.id == closedTab } || win.pendingUnsavedClose != nil }
        XCTAssertNil(win.pendingUnsavedClose?.path, "另存以后关它不再问")
        XCTAssertFalse(win.tabs.contains { $0.id == closedTab })
        XCTAssertFalse(win.recentlyClosed.contains { $0.documentPath == closedDoc }, "已删的文稿不进「最近关闭」")
        try await waitUntil { shared.sessions.rawSession(for: closedDoc) == nil }
        XCTAssertTrue(closed.isClosed)

        // 乙：另存以后字又变了，关它又问；再另存一次，同标签换文稿不问
        win.openFile(switchedDoc, inNewTab: true)
        let switched = try await loadedSession(switchedDoc, in: win)
        let switchedTab = win.selectedID
        switched.applyExternalBatchReplacement("乙没存的字。")
        try await deleteBehind(switched, store: store)
        let firstCopy = await switched.saveCopyOfCurrentText(into: copies)
        XCTAssertNotNil(firstCopy)
        appendTextWithoutKeyboard("又改的字。", to: switched, in: win)
        win.closeTab(switchedTab)
        try await waitUntil { win.pendingUnsavedClose != nil }
        XCTAssertEqual(win.pendingUnsavedClose?.path, switchedDoc)
        XCTAssertEqual(win.pendingUnsavedClose?.reason, .deletedRemotely)
        win.pendingUnsavedClose = nil
        try await waitUntil { !win.isSavingBeforeClose }
        XCTAssertTrue(win.tabs.contains { $0.id == switchedTab })
        XCTAssertFalse(switched.isClosed)

        let secondName = await switched.saveCopyOfCurrentText(into: copies)
        let secondCopy = try XCTUnwrap(secondName)
        XCTAssertEqual(try String(contentsOf: copies.appending(path: secondCopy), encoding: .utf8), "乙没存的字。又改的字。\n")
        win.openFile(otherDoc)
        try await waitUntil { win.currentDocument == otherDoc || win.pendingUnsavedClose != nil }
        XCTAssertNil(win.pendingUnsavedClose?.path, "另存以后同标签换文稿不再问")
        XCTAssertEqual(win.selectedID, switchedTab)
        XCTAssertEqual(win.currentDocument, otherDoc)
        try await waitUntil { shared.sessions.rawSession(for: switchedDoc) == nil }
        XCTAssertTrue(switched.isClosed)
    }

    // MARK: - 工具

    private let folder = WorkspaceStore.defaultWorkspaceName

    /// 往这个窗口的编辑器里加一段字，不经过键盘：直接改文本存储，写作工具、拖放、撤销改的也是这一层（规则 15）。
    /// 和原件断开以后编辑区不能打字，这一层照样改得动。
    private func appendTextWithoutKeyboard(_ text: String, to session: DocumentSession, in win: WindowModel) {
        let editor = session.editorController(for: win.windowID, preferences: EditorPreferences())
        let storage = editor.textView.textStorage
        storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: text)
    }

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
        let suite = "mdmde.blockedOperations.\(UUID().uuidString)"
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

    /// 本机有没存的字时，别处存了不一样的内容：进入冲突（本机有改动）。
    private func makeConflict(_ session: DocumentSession, localText: String) async throws {
        session.applyExternalBatchReplacement(localText)
        try Data("别处的版本。\n".utf8).write(to: session.fileURL, options: .atomic)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(2)], ofItemAtPath: session.fileURL.path
        )
        await session.checkExternalModification()
        XCTAssertTrue(session.hasExternalConflict)
    }

    /// 原件改成只读：之后往里存都被拦下（`MarkdownDocument` 不让系统把只读的原件导入 App 再存）。
    private func makeReadOnly(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        }
    }

    /// 原件在别处被删掉（「文件」App、另一台设备）：文稿先收到要被删的通知，文件随后没了，重新扫描以后文件列表里也没有了。
    private func deleteBehind(_ session: DocumentSession, store: WorkspaceStore) async throws {
        session.document.onPresentedItemWillBeDeleted?()
        try FileManager.default.removeItem(at: session.fileURL)
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(session.detachment, .deletedRemotely)
    }

    /// 等窗口弹出这个标题的提示框。
    private func alert(
        titled title: String,
        in win: WindowModel,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> PendingErrorAlert {
        try await waitUntil(file: file, line: line) { win.pendingErrorAlert?.title == title }
        return try XCTUnwrap(win.pendingErrorAlert, file: file, line: line)
    }

    /// 这个操作应当被打开着的文稿挡下，返回挡下它的错误。
    private func blockedError(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ operation: () async throws -> Void
    ) async throws -> FileOperationBlocked {
        do {
            try await operation()
        } catch let error as FileOperationBlocked {
            return error
        }
        XCTFail("应当被打开着的文稿挡下", file: file, line: line)
        throw CancellationError()
    }

    /// 照「文件」App 的做法协调移动，文稿的 UIDocument 会收到 presentedItemDidMove。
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
