// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import XCTest
@testable import MDMdE

/// 修复重构计划 3B：`AppModel.swift` 拆成多个文件之前补的用例。拆的时候有几处不是原样搬：
/// 恢复上次的标签页改成先读出结果再套到窗口上，文件列表的拷贝剪切、正在存盘的标签页改成经核心文件里的方法记。
/// 这几处原来没有直接的测试，先在旧实现上跑通，再拆。
///
/// 修复重构计划 3C：「跟着路径改标签页」一节是把那几处重复的循环收成 `BrowserTab` 上的方法之前补的，同样先在旧实现上跑通。
///
/// 修复重构计划 3E-5：「新建的入口」「挪到本机或 iCloud 根目录」「文稿会话交给窗口的回调」三节（原来还有「全局替换的统计」
/// 一节，2026-12-16 随全局替换去掉了），
/// 是把这几处写了几遍的代码并成一份之前补的，原来都没有直接的测试，同样先在旧实现上跑通。
@MainActor
final class WindowModelTests: XCTestCase {

    // MARK: - 恢复上次的标签页

    func testPrimaryWindowRestoresTabsSelectionAndRecentlyClosed() async throws {
        let env = try makeEnvironment()
        let first = launch(env, primary: true)
        let docA = try await first.store.createDocument(in: folder, named: "甲")
        let docB = try await first.store.createDocument(in: folder, named: "乙")
        let docC = try await first.store.createDocument(in: folder, named: "丙")
        first.win.openFile(docA)
        let tabA = first.win.selectedID
        first.win.openFile(docB, display: .preview, inNewTab: true)
        first.win.openFile(docC, inNewTab: true)
        first.win.closeTab(first.win.selectedID)
        try await waitUntil { first.win.tabs.count == 2 }
        first.win.selectTab(tabA, animated: false)
        XCTAssertEqual(first.win.tabs.map(\.currentPage), [.document(docA), .document(docB)])

        let second = launch(env, primary: true)
        XCTAssertEqual(second.win.tabs.map(\.currentPage), [.document(docA), .document(docB)])
        XCTAssertEqual(second.win.tabs.map(\.id), first.win.tabs.map(\.id), "标签页的标识跟着存下来")
        XCTAssertEqual(second.win.tabs.map(\.display), [.edit, .preview], "显示方式跟着存下来")
        XCTAssertEqual(second.win.selectedID, tabA)
        XCTAssertEqual(second.win.currentDocument, docA)
        XCTAssertTrue(second.win.tabs[0].canGoBackInHistory, "前进后退的记录跟着存下来（甲是从起始页打开的）")
        XCTAssertEqual(second.win.recentlyClosed.map(\.documentPath), [docC])
        XCTAssertNil(second.win.toastMessage, "文稿都在，不用提示")
    }

    func testRestoreReplacesMissingDocumentsWithStartPageAndTellsUser() async throws {
        let env = try makeEnvironment()
        let first = launch(env, primary: true)
        let docA = try await first.store.createDocument(in: folder, named: "甲")
        let docB = try await first.store.createDocument(in: folder, named: "乙")
        let docC = try await first.store.createDocument(in: folder, named: "丙")
        first.win.openFile(docA)
        first.win.openFile(docB, inNewTab: true)
        let tabB = first.win.selectedID
        first.win.openFile(docC, inNewTab: true)
        first.win.closeTab(first.win.selectedID)
        try await waitUntil { first.win.tabs.count == 2 }
        XCTAssertEqual(first.win.selectedID, tabB, "关掉丙以后回到打开它的那个标签页")
        XCTAssertEqual(first.win.recentlyClosed.map(\.documentPath), [docC])

        // App 没在运行时，乙和丙在别处被删了
        try FileManager.default.removeItem(at: XCTUnwrap(first.store.url(for: docB)))
        try FileManager.default.removeItem(at: XCTUnwrap(first.store.url(for: docC)))

        let second = launch(env, primary: true)
        XCTAssertEqual(second.win.tabs.map(\.currentPage), [.document(docA), .startPage], "找不到的文稿换成起始页，标签页留着")
        XCTAssertEqual(second.win.selectedID, tabB)
        XCTAssertEqual(second.win.currentPage, .startPage)
        XCTAssertTrue(second.win.recentlyClosed.isEmpty, "找不到的文稿不留在「最近关闭」里")
        let toast = try XCTUnwrap(second.win.toastMessage)
        XCTAssertTrue(toast.hasPrefix("找不到上次打开的"), toast)
        XCTAssertTrue(toast.contains(docB.name), toast)

        // 清理过的结果已经存回去：再启动一次不再提示
        let third = launch(env, primary: true)
        XCTAssertEqual(third.win.tabs.map(\.currentPage), [.document(docA), .startPage])
        XCTAssertNil(third.win.toastMessage)
    }

    func testRestoreFallsBackToFirstTabWhenSavedSelectionIsGone() async throws {
        let env = try makeEnvironment()
        let seed = launch(env, primary: false)
        let docA = try await seed.store.createDocument(in: folder, named: "甲")
        let docB = try await seed.store.createDocument(in: folder, named: "乙")
        let tabs = [BrowserTab(page: .document(docA)), BrowserTab(page: .splitPreview(docB))]

        // 存下来的选中标签页不在列表里：选第一个
        try save(SavedTabsMirror(tabs: tabs, selectedID: UUID(), recentlyClosed: []), in: env)
        let restored = launch(env, primary: true)
        XCTAssertEqual(restored.win.tabs.map(\.currentPage), [.document(docA), .splitPreview(docB)])
        XCTAssertEqual(restored.win.selectedID, tabs[0].id)
        XCTAssertTrue(restored.win.recentlyClosed.isEmpty)

        // 一个标签页都没存下来：不恢复，窗口还是一个起始页
        try save(SavedTabsMirror(tabs: [], selectedID: nil, recentlyClosed: [BrowserTab(page: .document(docA))]), in: env)
        let empty = launch(env, primary: true)
        XCTAssertEqual(empty.win.tabs.map(\.currentPage), [.startPage])
        XCTAssertTrue(empty.win.recentlyClosed.isEmpty)
    }

    func testOnlyPrimaryWindowRestoresAndSavesTabs() async throws {
        let env = try makeEnvironment()
        let app = launch(env, primary: true)
        let docA = try await app.store.createDocument(in: folder, named: "甲")
        let docB = try await app.store.createDocument(in: folder, named: "乙")
        app.win.openFile(docA)

        // 第二个窗口不恢复主窗口的标签页，自己的标签页也不存
        let secondWindow = WindowModel(shared: app.shared, isPrimaryWindow: false)
        XCTAssertFalse(secondWindow.isPrimaryTabPersistence)
        XCTAssertEqual(secondWindow.tabs.map(\.currentPage), [.startPage])
        secondWindow.openFile(docB)
        XCTAssertEqual(launch(env, primary: true).win.tabs.map(\.currentPage), [.document(docA)])

        // 主窗口关掉以后由剩下的窗口接手，它的标签页这时存下来
        app.shared.unregisterWindow(app.win.windowID)
        XCTAssertTrue(secondWindow.isPrimaryTabPersistence)
        XCTAssertEqual(launch(env, primary: true).win.tabs.map(\.currentPage), [.document(docB)])
    }

    // MARK: - 文件列表的拷贝、剪切与粘贴

    func testCutThenPasteMovesItemAndEmptiesClipboard() async throws {
        let app = launch(try makeEnvironment(), primary: false)
        let doc = try await app.store.createDocument(in: folder, named: "甲")
        let dest = try await app.store.createFolder(in: folder, named: "目标")
        XCTAssertNil(app.win.fileClipboard)
        XCTAssertFalse(app.win.canPasteFileTreeItem(intoFolder: dest))

        app.win.cutFileTreeItem(doc)
        XCTAssertEqual(app.win.fileClipboard, FileClipboardItem(operation: .cut, path: doc))
        XCTAssertTrue(app.win.canPasteFileTreeItem(intoFolder: dest))
        XCTAssertFalse(app.win.canPasteFileTreeItem(intoFolder: folder), "剪切的粘回原处没有意义")

        app.win.pasteFileTreeItem(intoFolder: dest)
        XCTAssertNil(app.win.fileClipboard, "剪切的项目只能粘贴一次")
        let moved = dest.appending(doc.name)
        try await waitUntil { app.store.isFile(moved) }
        XCTAssertFalse(app.store.isFile(doc))
    }

    /// 在根目录的散文稿上「在此处粘贴」：拷贝的、剪切的都落在那一节的根目录，重名的取一个不重的，不问；另一节的根目录不动。
    func testPastingIntoARootLandsInThatRoot() async throws {
        let app = try launchWithICloud(try makeEnvironment())
        for (section, other) in [(WorkspaceScope.local, WorkspaceScope.iCloud), (.iCloud, .local)] {
            let root = WorkspacePath(section), before = app.store.rootLooseFiles(in: other)
            let doc = try await app.store.createDocument(in: folder, named: "甲"), box = try await app.store.createFolder(in: folder, named: "夹")
            _ = try await app.store.createDocument(in: box, named: "里面")

            app.win.setFileClipboard(.copy, path: doc)
            app.win.pasteFileTreeItem(intoFolder: root)
            try await waitUntil { app.store.isFile(root.appending("甲.md")) }
            XCTAssertTrue(app.store.isFile(doc), "拷贝的，原来的还在")

            app.win.cutFileTreeItem(doc)
            app.win.pasteFileTreeItem(intoFolder: root)
            try await waitUntil { app.store.isFile(root.appending("甲 2.md")) }
            XCTAssertFalse(app.store.isFile(doc), "剪切的，移过去了")

            app.win.cutFileTreeItem(box)
            app.win.pasteFileTreeItem(intoFolder: root)
            try await waitUntil { app.store.isFile(root.appending("夹").appending("里面.md")) }
            XCTAssertFalse(app.store.isFolder(box))

            XCTAssertEqual(Set(app.store.rootLooseFiles(in: section)), [root.appending("甲.md"), root.appending("甲 2.md")])
            XCTAssertEqual(app.store.rootLooseFiles(in: other), before, "另一节的根目录不动")
            XCTAssertTrue(app.win.dialogs.all.isEmpty)
        }

        // 剪切的粘回原处没有意义；外部文件夹外面没有地方放
        app.win.cutFileTreeItem("甲.md")
        XCTAssertFalse(app.win.canPasteFileTreeItem(intoFolder: WorkspacePath(.local)))
        XCTAssertTrue(app.win.canPasteFileTreeItem(intoFolder: WorkspacePath(.iCloud)))
        XCTAssertFalse(app.win.canPasteFileTreeItem(intoFolder: WorkspacePath(.external)))
        do {
            _ = try await app.store.move(paths: ["甲.md"], toRootOf: .external)
            XCTFail("外部文件夹外面没有地方放")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileNoSuchFile) }
        XCTAssertTrue(app.store.isFile("甲.md"))

        // iCloud 用不了，不能往它的根目录粘
        let offline = launch(try makeEnvironment(), primary: false)
        offline.win.setFileClipboard(.copy, path: try await offline.store.createDocument(in: folder, named: "甲"))
        XCTAssertTrue(offline.win.canPasteFileTreeItem(intoFolder: WorkspacePath(.local)))
        XCTAssertFalse(offline.win.canPasteFileTreeItem(intoFolder: WorkspacePath(.iCloud)))
    }

    func testCopyRecordsClipboardAndPasteKeepsBoth() async throws {
        let app = launch(try makeEnvironment(), primary: false)
        let doc = try await app.store.createDocument(in: folder, named: "甲")
        let dest = try await app.store.createFolder(in: folder, named: "目标")

        // 拷贝要先等存盘、下载，记进剪贴板是异步的
        app.win.copyFileTreeItem(doc)
        try await waitUntil { app.win.fileClipboard == FileClipboardItem(operation: .copy, path: doc) }
        XCTAssertEqual(UIPasteboard.general.url, app.store.url(for: doc), "同时按系统的习惯把文件地址放进系统剪贴板")

        app.win.pasteFileTreeItem(intoFolder: dest)
        let copied = dest.appending(doc.name)
        try await waitUntil { app.store.isFile(copied) }
        XCTAssertTrue(app.store.isFile(doc))
        XCTAssertEqual(app.win.fileClipboard, FileClipboardItem(operation: .copy, path: doc), "拷贝的可以接着粘贴")

        // 拷贝还在等的时候又剪切了别的：以后一次为准
        let other = try await app.store.createDocument(in: folder, named: "乙")
        app.win.copyFileTreeItem(doc)
        app.win.cutFileTreeItem(other)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(app.win.fileClipboard, FileClipboardItem(operation: .cut, path: other))
    }

    func testRenameAndDeleteUpdateTabsAndClipboard() async throws {
        let app = launch(try makeEnvironment(), primary: false)
        let doc = try await app.store.createDocument(in: folder, named: "甲")
        app.win.openFile(doc)
        app.win.cutFileTreeItem(doc)

        // 改名：标签页、剪贴板里记的路径跟着换
        app.win.rename(path: doc, to: "新名字")
        try await waitUntil { app.win.currentDocument != doc }
        let renamed = try XCTUnwrap(app.win.currentDocument)
        XCTAssertTrue(app.store.isFile(renamed))
        XCTAssertEqual(app.win.fileClipboard, FileClipboardItem(operation: .cut, path: renamed))
        XCTAssertTrue(app.win.tabs[0].canGoBackInHistory)

        // 删除：标签页回到起始页，剪贴板清掉
        app.win.pendingDeleteRequest = app.win.makeDeleteRequest([renamed], permanently: true)
        app.win.confirmDelete(try XCTUnwrap(app.win.pendingDeleteRequest))
        try await waitUntil { app.win.currentPage == .startPage }
        XCTAssertFalse(app.store.isFile(renamed))
        XCTAssertNil(app.win.fileClipboard)
        XCTAssertFalse(app.win.tabs[0].historyEntries.contains { $0.page == .document(renamed) })
    }

    // MARK: - 跟着路径改标签页

    func testRenameRewritesHistoryForwardStackAndRecentlyClosed() throws {
        let app = launch(try makeEnvironment(), primary: false)
        let tab = BrowserTab(
            historyEntries: [
                entry(.startPage),
                entry(.document("笔记/旧/甲.md"), .preview),
                entry(.document("笔记/别的.md"), .split),
                entry(.document("笔记/旧/乙.md"), .split),
            ],
            historyIndex: 3,
            openerID: UUID(),
            pathForwardStack: ["笔记/旧/丙.md", "笔记/旧", "笔记/别的.md"]
        )
        let sibling = BrowserTab(page: .document("笔记/旧的.md"), display: .preview)
        let closed = BrowserTab(
            historyEntries: [entry(.document("笔记/旧/丁.md")), entry(.document("笔记/旧"), .preview)],
            historyIndex: 0,
            pathForwardStack: ["笔记/旧/戊.md"]
        )
        app.win.tabs = [tab, sibling]
        app.win.selectedID = tab.id
        app.win.recentlyClosed = [closed, sibling]
        app.win.setThumbnail(thumbnail(of: tab), for: tab.id)

        app.shared.publishInternalRewrites(["笔记/旧": "归档/新"])

        let expected = replacing(tab, entries: [
            entry(.startPage),
            entry(.document("归档/新/甲.md"), .preview),
            entry(.document("笔记/别的.md"), .split),
            entry(.document("归档/新/乙.md"), .split),
        ], forward: ["归档/新/丙.md", "归档/新", "笔记/别的.md"])
        XCTAssertEqual(app.win.tabs, [expected, sibling], "标识、当前位置、显示方式、来源标签页都不变，名字只是以「旧」开头的不动")
        XCTAssertEqual(app.win.currentDocument, "归档/新/乙.md")
        XCTAssertEqual(app.win.tabSnapshots[tab.id]?.page, .splitPreview("归档/新/乙.md"), "改名不换页面，截图留着，跟着换成新名字")
        let expectedClosed = replacing(closed, entries: [entry(.document("归档/新/丁.md")), entry(.document("归档/新"), .preview)], forward: ["归档/新/戊.md"])
        XCTAssertEqual(app.win.recentlyClosed, [expectedClosed, sibling])
    }

    func testDeleteTurnsDocumentsIntoStartPageAndDropsRecentlyClosed() throws {
        let app = launch(try makeEnvironment(), primary: false)
        let current = BrowserTab(
            historyEntries: [
                entry(.document("笔记/别的.md"), .split),
                entry(.document("笔记/旧/甲.md"), .preview),
                entry(.document("笔记/旧/乙.md"), .split),
            ],
            historyIndex: 2,
            pathForwardStack: ["笔记/旧/丙.md", "笔记/别的.md", "笔记/旧"]
        )
        let background = BrowserTab(
            historyEntries: [entry(.document("笔记/旧/甲.md")), entry(.document("笔记/别的.md"), .preview)],
            historyIndex: 1,
            pathForwardStack: ["笔记/旧"]
        )
        let closedInside = BrowserTab(page: .document("笔记/旧/丁.md"))
        let closedOutside = BrowserTab(
            historyEntries: [entry(.document("笔记/旧/丁.md"), .preview), entry(.document("笔记/旧的.md"), .split)],
            historyIndex: 1,
            pathForwardStack: ["笔记/旧/戊.md", "笔记/旧的.md"]
        )
        app.win.tabs = [current, background]
        app.win.selectedID = current.id
        app.win.recentlyClosed = [closedInside, closedOutside]
        for tab in [current, background] { app.win.setThumbnail(thumbnail(of: tab), for: tab.id) }

        app.shared.publishInternalDelete("笔记/旧")

        let expectedCurrent = replacing(current, entries: [entry(.document("笔记/别的.md"), .split), entry(.startPage), entry(.startPage)], forward: ["笔记/别的.md"])
        let expectedBackground = replacing(background, entries: [entry(.startPage), entry(.document("笔记/别的.md"), .preview)], forward: [])
        XCTAssertEqual(app.win.tabs, [expectedCurrent, expectedBackground], "删掉的文稿换成起始页（显示方式回到编辑），位置不动")
        XCTAssertEqual(app.win.currentPage, .startPage)
        XCTAssertNil(app.win.tabSnapshots[current.id], "页面换了，旧截图作废")
        XCTAssertNotNil(app.win.tabSnapshots[background.id], "当前页没变的标签页，截图留着")
        let expectedClosed = replacing(closedOutside, entries: [entry(.startPage), entry(.document("笔记/旧的.md"), .split)], forward: ["笔记/旧的.md"])
        XCTAssertEqual(app.win.recentlyClosed, [expectedClosed], "「最近关闭」里停在被删文稿上的整条去掉")
    }

    func testTurningOffICloudTurnsCloudDocumentsIntoStartPage() throws {
        let app = launch(try makeEnvironment(), primary: false)
        let current = BrowserTab(
            historyEntries: [entry(.document("笔记/本机.md"), .split), entry(.document("iCloud://随笔/甲.md"), .preview)],
            historyIndex: 1,
            pathForwardStack: ["iCloud://随笔", "笔记/本机.md", "iCloud://散文稿.md"]
        )
        let local = BrowserTab(
            historyEntries: [entry(.document("iCloud://随笔/甲.md")), entry(.document("笔记/本机.md"), .preview)],
            historyIndex: 1
        )
        let closedCloud = BrowserTab(page: .document("iCloud://随笔/乙.md"))
        let closedLocal = BrowserTab(
            historyEntries: [entry(.document("iCloud://随笔/乙.md"), .split), entry(.document("笔记/本机.md"))],
            historyIndex: 1,
            pathForwardStack: ["iCloud://随笔"]
        )
        app.win.tabs = [current, local]
        app.win.selectedID = current.id
        app.win.recentlyClosed = [closedCloud, closedLocal]
        for tab in [current, local] { app.win.setThumbnail(thumbnail(of: tab), for: tab.id) }
        app.win.lastOpenedFolder = "iCloud://随笔"

        app.win.cleanupICloudContainerPaths()

        let expectedCurrent = replacing(current, entries: [entry(.document("笔记/本机.md"), .split), entry(.startPage)], forward: ["笔记/本机.md"])
        let expectedLocal = replacing(local, entries: [entry(.startPage), entry(.document("笔记/本机.md"), .preview)])
        XCTAssertEqual(app.win.tabs, [expectedCurrent, expectedLocal])
        XCTAssertNil(app.win.tabSnapshots[current.id])
        XCTAssertNotNil(app.win.tabSnapshots[local.id])
        let expectedClosed = replacing(closedLocal, entries: [entry(.startPage), entry(.document("笔记/本机.md"))], forward: [])
        XCTAssertEqual(app.win.recentlyClosed, [expectedClosed])
        XCTAssertEqual(app.win.lastOpenedFolder, WorkspaceStore.defaultWorkspacePath)
    }

    /// iCloud 的状态落定以后，冷启动时暂时留着的云端标签页里，文件列表里没有的才清掉。
    func testPruningStaleICloudTabsKeepsWhatStillExists() async throws {
        let env = try makeEnvironment()
        let iCloudDocs = env.documents.deletingLastPathComponent().appending(path: "ICloudDocuments", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: iCloudDocs.appending(path: "随笔"), withIntermediateDirectories: true)
        try Data("# 在\n".utf8).write(to: iCloudDocs.appending(path: "随笔/在.md"))
        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.documents, iCloudDocumentsDirectoryURL: iCloudDocs)
        let shared = SharedAppStore(store: store, defaults: env.defaults)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        await store.rescanAllWorkspacesAsync()
        XCTAssertTrue(store.isFile("iCloud://随笔/在.md"))

        let current = BrowserTab(
            historyEntries: [
                entry(.document("iCloud://随笔/在.md"), .preview),
                entry(.document("笔记/本机不在.md"), .split),
                entry(.document("iCloud://随笔/不在.md"), .split),
            ],
            historyIndex: 2,
            pathForwardStack: ["iCloud://随笔", "iCloud://随笔/在.md", "iCloud://不在的文件夹", "笔记/本机不在.md"]
        )
        let kept = BrowserTab(page: .document("iCloud://随笔/在.md"), display: .split)
        let closedGone = BrowserTab(page: .document("iCloud://随笔/不在.md"))
        let closedKept = BrowserTab(
            historyEntries: [entry(.document("iCloud://随笔/不在.md")), entry(.document("iCloud://随笔/在.md"))], historyIndex: 1
        )
        let closedLocal = BrowserTab(page: .document("笔记/本机不在.md"))
        win.tabs = [current, kept]
        win.selectedID = current.id
        win.recentlyClosed = [closedGone, closedKept, closedLocal]
        for tab in [current, kept] { win.setThumbnail(thumbnail(of: tab), for: tab.id) }
        win.lastOpenedFolder = "iCloud://不在的文件夹"

        win.dropMissingDocuments { $0.isInICloud && !store.isFile($0) }

        let expectedCurrent = replacing(current, entries: [
            entry(.document("iCloud://随笔/在.md"), .preview),
            entry(.document("笔记/本机不在.md"), .split),
            entry(.startPage),
        ], forward: ["iCloud://随笔", "iCloud://随笔/在.md", "笔记/本机不在.md"])
        XCTAssertEqual(win.tabs, [expectedCurrent, kept], "只清文件列表里没有的云端文稿，本机的不归这里管")
        XCTAssertNil(win.tabSnapshots[current.id])
        XCTAssertNotNil(win.tabSnapshots[kept.id])
        XCTAssertEqual(win.recentlyClosed, [closedKept, closedLocal], "「最近关闭」只去掉停在没有了的云端文稿上的，里面的记录不动")
        XCTAssertEqual(win.lastOpenedFolder, WorkspaceStore.defaultWorkspacePath)
    }

    func testScrubbingPersistedICloudTabsBeforeAnyWindowExists() throws {
        let env = try makeEnvironment()
        let tab = BrowserTab(
            historyEntries: [entry(.document("笔记/本机.md"), .split), entry(.document("iCloud://随笔/甲.md"), .preview)],
            historyIndex: 1,
            pathForwardStack: ["iCloud://随笔", "笔记/本机.md"]
        )
        let closedCloud = BrowserTab(page: .document("iCloud://随笔/乙.md"))
        let closedLocal = BrowserTab(
            historyEntries: [entry(.document("iCloud://随笔/乙.md"), .split), entry(.document("笔记/本机.md"))],
            historyIndex: 1,
            pathForwardStack: ["iCloud://随笔"]
        )
        // 同一篇云端文稿的并排预览标签页不多留一张起始页，选中的是它就换成文稿页那一个
        let split = BrowserTab(page: .splitPreview("iCloud://随笔/甲.md"))
        try save(SavedTabsMirror(tabs: [tab, split], selectedID: split.id, recentlyClosed: [closedCloud, closedLocal]), in: env)

        WindowModel.scrubPersistedICloudTabs(in: env.defaults)

        let saved = try JSONDecoder().decode(SavedTabsMirror.self, from: try XCTUnwrap(env.defaults.data(forKey: "mdmde_openTabs_v2")))
        let expectedTab = replacing(tab, entries: [entry(.document("笔记/本机.md"), .split), entry(.startPage)], forward: ["笔记/本机.md"])
        XCTAssertEqual(saved.tabs, [expectedTab])
        XCTAssertEqual(saved.selectedID, tab.id)
        let expectedClosed = replacing(closedLocal, entries: [entry(.startPage), entry(.document("笔记/本机.md"))], forward: [])
        XCTAssertEqual(saved.recentlyClosed, [expectedClosed])
    }

    func testColdInboxAndOpenURLImportOnceIntoPreferredCloudRoot() async throws {
        let env = try makeEnvironment()
        env.defaults.set(DefaultCreateLocation.iCloud.rawValue, forKey: "mdmde_defaultCreateLocation_v1")
        let cloud = env.documents.deletingLastPathComponent().appending(path: "云")
        let inbox = env.documents.appending(path: "Inbox")
        let fm = FileManager.default
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        try fm.createDirectory(at: cloud, withIntermediateDirectories: true)
        let item = inbox.appending(path: "交来的.md")
        try Data("交来的".utf8).write(to: item)
        try Data("上次留下的".utf8).write(to: inbox.appending(path: "残留.md"))
        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.documents, iCloudDocumentsDirectoryURL: cloud)
        let shared = SharedAppStore(store: store, defaults: env.defaults)
        let win = WindowModel(shared: shared, isPrimaryWindow: true)
        win.openPlacement = .newTab
        win.openIncomingFile(item)
        try await waitUntil { win.tabs.compactMap(\.documentPath).count == 2 || win.pendingErrorAlert != nil }
        XCTAssertNil(win.pendingErrorAlert)
        XCTAssertEqual(Set(win.tabs.compactMap(\.documentPath)), ["iCloud://交来的.md", "iCloud://残留.md"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: cloud.path).sorted(), ["交来的.md", "残留.md"].sorted())
        XCTAssertEqual(try String(contentsOf: cloud.appending(path: "交来的.md"), encoding: .utf8), "交来的")
        XCTAssertFalse(fm.fileExists(atPath: inbox.path))

        // 有时系统回调晚于启动接管。原路径已被清理时，不应再报一次打开失败。
        win.openIncomingFile(item)
        await store.rescanAllWorkspacesAsync()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(win.pendingErrorAlert)

        // 同一路径又收到一份新拷贝，仍然要导入。
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        try Data("另一份".utf8).write(to: item)
        win.openIncomingFile(item)
        try await waitUntil { win.currentDocument == "iCloud://交来的 2.md" }
        XCTAssertEqual(try String(contentsOf: cloud.appending(path: "交来的 2.md"), encoding: .utf8), "另一份")
    }

    func testColdInboxProcessesReplacementWhileClaimIsStillInFlight() async throws {
        let env = try makeEnvironment()
        env.defaults.set(DefaultCreateLocation.iCloud.rawValue, forKey: "mdmde_defaultCreateLocation_v1")
        let cloud = env.documents.deletingLastPathComponent().appending(path: "云", directoryHint: .isDirectory)
        let inbox = env.documents.appending(path: "Inbox", directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        try fm.createDirectory(at: cloud, withIntermediateDirectories: true)
        let item = inbox.appending(path: "交来的.md")
        try Data("较早的交付".utf8).write(to: item)
        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.documents, initialICloudState: .loading)
        let shared = SharedAppStore(store: store, defaults: env.defaults)
        let win = WindowModel(shared: shared, isPrimaryWindow: true)
        win.openIncomingFile(item)  // 与启动批次重叠的回调
        await Task.yield()
        try Data("同地址的新交付".utf8).write(to: item, options: .atomic)
        win.openIncomingFile(item)
        await store.updateICloudState(.available(documentsURL: cloud))
        try await waitUntil { win.currentDocument == "iCloud://交来的.md" || win.pendingErrorAlert != nil }
        XCTAssertNil(win.pendingErrorAlert)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: cloud.path), ["交来的.md"])
        XCTAssertEqual(try String(contentsOf: cloud.appending(path: "交来的.md"), encoding: .utf8), "同地址的新交付")
        XCTAssertFalse(fm.fileExists(atPath: item.path))
    }

    func testSimultaneousIncomingFilesUseSeparateNamesAndOnlyCopiesShowImportToast() async throws {
        let env = try makeEnvironment()
        let app = launch(env, primary: true)
        let secondWindow = WindowModel(shared: app.shared, isPrimaryWindow: false)
        let fm = FileManager.default
        let firstFolder = env.documents.deletingLastPathComponent().appending(path: "来源甲", directoryHint: .isDirectory)
        let secondFolder = env.documents.deletingLastPathComponent().appending(path: "来源乙", directoryHint: .isDirectory)
        try fm.createDirectory(at: firstFolder, withIntermediateDirectories: true)
        try fm.createDirectory(at: secondFolder, withIntermediateDirectories: true)
        let first = firstFolder.appending(path: "同名.md")
        let second = secondFolder.appending(path: "同名.md")
        try Data("甲".utf8).write(to: first)
        try Data("乙".utf8).write(to: second)
        app.win.openIncomingFile(first)
        secondWindow.openIncomingFile(second)
        try await waitUntil { app.win.currentDocument != nil && secondWindow.currentDocument != nil }
        let firstPath = try XCTUnwrap(app.win.currentDocument)
        let secondPath = try XCTUnwrap(secondWindow.currentDocument)
        XCTAssertEqual(Set([firstPath, secondPath]), ["斟酌笔记/同名.md", "斟酌笔记/同名 2.md"])
        XCTAssertEqual(app.store.readTextFromDisk(at: firstPath), "甲")
        XCTAssertEqual(app.store.readTextFromDisk(at: secondPath), "乙")
        XCTAssertTrue(app.win.toastMessage?.contains("斟酌笔记") == true)
        XCTAssertTrue(secondWindow.toastMessage?.contains("打开的是副本") == true)
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "甲")
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "乙")

        app.win.toastMessage = nil
        app.win.openIncomingFile(try XCTUnwrap(app.store.url(for: secondPath)))
        try await waitUntil { app.win.currentDocument == secondPath }
        XCTAssertNil(app.win.toastMessage)
    }

    func testReopeningIdenticalExternalFileReusesExistingCopyWithToastAndConcurrentOpenCreatesOneCopy() async throws {
        let env = try makeEnvironment()
        let app = launch(env, primary: true)
        let secondWindow = WindowModel(shared: app.shared, isPrimaryWindow: false)
        let folder = env.documents.deletingLastPathComponent().appending(path: "外部", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appending(path: "双击.md")
        try Data("正文".utf8).write(to: original)

        // 两个窗口几乎同时打开同一份未修改的外部文件，只生成一份副本
        app.win.openIncomingFile(original)
        secondWindow.openIncomingFile(original)
        try await waitUntil {
            app.win.currentDocument == "斟酌笔记/双击.md"
                && secondWindow.currentDocument == "斟酌笔记/双击.md"
                && app.win.toastMessage != nil
                && secondWindow.toastMessage != nil
        }
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: app.store.builtInRootURL.path).filter { $0.hasPrefix("双击") },
            ["双击.md"]
        )
        let toasts = Set([app.win.toastMessage, secondWindow.toastMessage].compactMap { $0 })
        XCTAssertEqual(
            toasts,
            [
                "已导入到“Local://斟酌笔记”，打开的是副本，原文件未更改",
                "已打开“Local://斟酌笔记”中的现有副本，原文件未更改",
            ]
        )

        // 再次单独打开时仍复用同一份副本并提示现有副本
        app.win.toastMessage = nil
        app.win.openIncomingFile(original)
        try await waitUntil { app.win.toastMessage != nil }
        XCTAssertEqual(app.win.currentDocument, "斟酌笔记/双击.md")
        XCTAssertEqual(app.win.toastMessage, "已打开“Local://斟酌笔记”中的现有副本，原文件未更改")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: app.store.builtInRootURL.path).filter { $0.hasPrefix("双击") },
            ["双击.md"]
        )
    }

    // MARK: - 默认打开方式

    /// 选预览以后，从哪里打开文稿都先看预览。要写的照写：新建的、不能预览的、正并排着的。已经开着的，再打开一次还是原来的样子。
    func testDocumentsOpenInPreviewByDefault() async throws {
        let app = launch(try makeEnvironment(), primary: false), win = app.win
        var docs: [WorkspacePath] = []
        for name in ["甲", "乙", "丙", "丁", "戊"] { docs.append(try await app.store.createDocument(in: folder, named: name)) }
        for opening in DefaultOpening.allCases {
            win.editorPreferences.defaultOpening = opening
            XCTAssertEqual(win.editorPreferences.defaultOpening, opening)
            XCTAssertEqual(win.editorPreferences.showsLineNumbers, opening == .lineNumbers)
        }
        win.editorPreferences.defaultOpening = .preview
        let ways: [(WindowModel, WorkspacePath) -> Void] = [
            { $0.openFile($1) }, { $0.openFile($1, inNewTab: true) }, { _ = $0.submitAddress($1.address, usesSidebar: false) },
            { $0.openFile($1, atOneBasedLine: 1) },
        ]
        for (index, open) in ways.enumerated() {
            open(win, docs[index])
            XCTAssertEqual(win.currentDocument, docs[index], "第\(index)种")
            XCTAssertEqual(win.currentDisplay, .preview, "第\(index)种")
        }

        let writing = win.selectedID
        win.tapPreview(allowsSplit: false)
        XCTAssertEqual(win.currentDisplay, .edit)
        win.openFile(docs[3])
        XCTAssertEqual(win.currentDisplay, .edit, "正在写的，再点一次还在写")
        win.newTab()
        win.openFile(docs[3])
        XCTAssertEqual(win.selectedID, writing)
        XCTAssertEqual(win.currentDisplay, .edit, "切回去也还在写")

        win.createDocument(in: folder, named: "新写的")
        try await waitUntil { win.currentDocument == "\(self.folder)/新写的.md" }
        XCTAssertEqual(win.currentDisplay, .edit, "新建的直接写")
        win.createDocumentAtFullPath("\(folder)/也是新写的.md")
        try await waitUntil { win.currentDocument == "\(self.folder)/也是新写的.md" }
        XCTAssertEqual(win.currentDisplay, .edit, "按路径新建的也是")

        try Data("纯文本".utf8).write(to: XCTUnwrap(app.store.url(for: folder)).appending(path: "清单.txt"))
        await app.store.rescanAllWorkspacesAsync()
        win.openFile("\(folder)/清单.txt")
        XCTAssertEqual(win.currentDisplay, .edit, "不能预览的")

        win.usesSidebarLayout = true
        win.openFile(docs[0], display: .split)
        win.openFile(docs[4])
        XCTAssertEqual(win.currentDisplay, .split, "正并排着的也并排")
    }

    // MARK: - 设置

    /// 「打开文稿和设置时」一个选项管所有打开的地方（作者定）：文件列表、起始页、搜索结果、地址栏、链接，和设置。
    /// 新建的开在当前标签页右边，空的起始页用掉，不留在旁边；替换的就在当前标签页里往前走。已经开着的总是切过去。
    /// 菜单里点名「在新标签页中打开」的照点的来。
    func testWhereDocumentsOpenFollowsOneSetting() async throws {
        let ways: [(String, @MainActor (WindowModel, WorkspacePath) -> Void)] = [
            ("文件列表、起始页、搜索结果", { $0.openFile($1) }),
            ("搜到的那一行", { $0.openFile($1, atOneBasedLine: 1) }),
            ("地址栏", { _ = $0.submitAddress($1.address, usesSidebar: false) }),
            ("链接", { $0.openMarkdownLink($1.name, fromDocument: $0.currentDocument ?? $1) }),
        ]
        for placement in OpenPlacement.allCases {
            let app = launch(try makeEnvironment(), primary: false), win = app.win
            win.openPlacement = placement
            let first = try await app.store.createDocument(in: folder, named: "先开着的")
            win.openFile(first)
            XCTAssertEqual(win.tabs.count, 1, "空的起始页用掉")
            for (index, (name, open)) in ways.enumerated() {
                let doc = try await app.store.createDocument(in: folder, named: "第\(index)篇"), before = win.selectedID, count = win.tabs.count
                open(win, doc)
                try await waitUntil(name) { win.currentDocument == doc }
                XCTAssertEqual(win.selectedID == before, placement == .replaceCurrent, "\(name)，\(placement)")
                XCTAssertEqual(win.tabs.count, placement == .newTab ? count + 1 : count, "\(name)，\(placement)")
                XCTAssertEqual(win.canGoBackAlongTrail, placement == .replaceCurrent, "\(name)，\(placement)：右滑")
                win.newTab()
                let elsewhere = win.tabs.count
                open(win, doc)
                try await waitUntil(name) { win.currentDocument == doc }
                XCTAssertEqual(win.tabs.count, elsewhere, "\(name)，\(placement)：开着就切过去")
                win.closeTab(try XCTUnwrap(win.tabs.first { $0.currentPage == .startPage }).id)
            }
            // 点名的照点的来，链接指着的还没有、当场新建的也一样
            let named = try await app.store.createDocument(in: folder, named: "点名新开"), count = win.tabs.count
            win.openFile(named, inNewTab: true)
            XCTAssertEqual(win.tabs.count, count + 1, "\(placement)")
            for (inNewTab, name) in [(true, "新开的"), (false, "换上的")] {
                let before = win.tabs.count
                win.openMarkdownLink("\(name).md", fromDocument: named, inNewTab: inNewTab)
                await win.linkLookup?.value
                win.confirmMissingLink(try XCTUnwrap(win.pendingMissingLocalLink))
                try await waitUntil(name) { win.currentDocument == "\(self.folder)/\(name).md" }
                XCTAssertEqual(win.tabs.count, inNewTab ? before + 1 : before, "\(name)，\(placement)")
            }
        }
    }

    /// 替换当前标签页时，「文件」App 交来一篇，当前这一页有冲突还离不开：先把话问清楚，不说已经打开了；答完打开了才说。
    func testImportedDocumentIsAnnouncedOnceItIsOpen() async throws {
        let app = launch(try makeEnvironment(), primary: false), win = app.win
        let doc = try await app.store.createDocument(in: folder, named: "有冲突的")
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        session.hasExternalConflict = true
        let outside = URL.temporaryDirectory.appending(path: "交来的\(UUID().uuidString).md")
        try Data("外面的".utf8).write(to: outside)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        win.openIncomingFile(outside)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        XCTAssertEqual(win.currentDocument, doc)
        XCTAssertNil(win.toastMessage)
        win.resolveUnsavedClose(try XCTUnwrap(win.pendingUnsavedClose), keepCopy: false)
        try await waitUntil { win.currentDocument != doc }
        XCTAssertEqual(win.toastMessage?.hasPrefix("已导入到"), true, win.toastMessage ?? "没说")
    }

    /// 设置照同一个选项开，能同时开几个，各停在各自那一级。正看着设置点里面的一行，总在这个标签页里走。
    /// 新开的关掉回打开它的那一页；替换的在同一个标签页里，退得回去。
    func testSettingsOpenLikeDocuments() async throws {
        let app = launch(try makeEnvironment(), primary: false), win = app.win
        let docA = try await app.store.createDocument(in: folder, named: "甲"), docB = try await app.store.createDocument(in: folder, named: "乙")
        win.openPlacement = .newTab
        win.openFile(docA)
        let tabA = win.selectedID
        win.openFile(docB)
        let tabB = win.selectedID
        win.selectTab(tabA, animated: false)

        win.toggleSidebarFromCommand()
        XCTAssertTrue(win.isFileSheetExpanded)
        win.presentSettings()
        let first = win.selectedID
        XCTAssertEqual(win.currentPage, .settings(.main))
        XCTAssertEqual(win.tabs.map(\.id), [tabA, first, tabB])
        XCTAssertFalse(win.isFileSheetExpanded, "拉高的文件面板要收，不然盖着设置")
        win.presentSettings(at: .about)
        win.presentSettings(at: .legal)
        XCTAssertEqual(win.selectedID, first)
        XCTAssertEqual(win.currentTab.historyEntries.map(\.page), [.settings(.main), .settings(.about), .settings(.legal)])

        win.beginAddressEditing()
        win.presentSettings()
        let second = win.selectedID
        XCTAssertFalse(win.isAddressEditing, "搜索收起来，不然盖着设置")
        XCTAssertEqual(win.tabs.map(\.id), [tabA, first, second, tabB])
        XCTAssertEqual(win.currentPage, .settings(.main))
        XCTAssertEqual(win.tabs[1].currentPage, .settings(.legal), "原来那个停在原处")
        win.closeCurrentTab()
        XCTAssertEqual(win.selectedID, first, "回打开它的那一页")
        win.closeCurrentTab()
        XCTAssertEqual(win.selectedID, tabA)
        XCTAssertEqual(win.recentlyClosed.map(\.currentPage), [.settings(.legal), .settings(.main)], "和文稿一样记进「最近关闭」")

        win.openPlacement = .replaceCurrent
        win.presentSettings()
        XCTAssertEqual(win.tabs.map(\.id), [tabA, tabB])
        XCTAssertEqual(win.currentPage, .settings(.main))
        win.goBackAlongTrail()
        XCTAssertEqual(win.currentDocument, docA)

        // 设置替换了文稿，这时关掉标签页：记的是设置，被替换掉的文稿不算（作者定），重新打开以后还退得回去
        win.goForwardAlongTrail()
        win.presentSettings(at: .about)
        win.closeCurrentTab()
        XCTAssertEqual(win.recentlyClosed.map(\.currentPage), [.settings(.about), .settings(.legal), .settings(.main)])
        // 同一级正开着也另开，设置能同时开几个
        win.openPlacement = .newTab
        win.presentSettings(at: .about)
        let open = win.selectedID
        win.reopenMostRecentlyClosedTab()
        XCTAssertNotEqual(win.selectedID, open)
        XCTAssertEqual(win.currentPage, .settings(.about))
        XCTAssertEqual(win.recentlyClosed.map(\.currentPage), [.settings(.legal), .settings(.main)])
        win.goBackAlongTrail()
        win.goBackAlongTrail()
        XCTAssertEqual(win.currentDocument, docA)
    }

    /// 从设置里打开文稿也照选项来（作者定）：新开的，设置原样留着；替换的，退得回设置。全部关闭时停在哪一页就记哪一页，替换过的那一篇不记。
    func testOpeningDocumentsFromSettings() async throws {
        let app = launch(try makeEnvironment(), primary: false), win = app.win
        let docA = try await app.store.createDocument(in: folder, named: "甲"), docB = try await app.store.createDocument(in: folder, named: "乙")
        win.presentSettings()
        win.presentSettings(at: .editor)
        let settings = win.currentTab
        win.openPlacement = .newTab
        win.openFile(docA)
        XCTAssertEqual(win.currentTab.openerID, settings.id)
        XCTAssertEqual(win.tabs.first, settings, "设置原样留着")
        win.selectTab(settings.id, animated: false)
        win.openPlacement = .replaceCurrent
        win.openFile(docB)
        XCTAssertEqual(win.selectedID, settings.id)
        win.goBackAlongTrail()
        try await waitUntil { win.currentPage == .settings(.editor) }

        win.closeAllTabs()
        try await waitUntil { win.tabs.count == 1 }
        XCTAssertEqual(win.recentlyClosed.map(\.currentPage), [.settings(.editor), .document(docA)])
    }

    /// 「返回路径上一级」一级一级往上，不管是从哪里直接进来的；「返回上一页」和右滑按来时的顺序退。「>」都回到刚退出来的那一级。
    /// 退到头都回打开设置的那一页。
    func testBackAndForwardInsideSettings() async throws {
        func pages(_ win: WindowModel, _ steps: Int, _ step: (WindowModel) -> Void) -> [TabPage] {
            (0..<steps).map { _ in step(win); return win.currentPage }
        }
        for (behavior, placement) in [(NavButtonBehavior.parentPath, OpenPlacement.newTab), (.parentPath, .replaceCurrent), (.previousFile, .newTab), (.previousFile, .replaceCurrent)] {
            let app = launch(try makeEnvironment(), primary: false), win = app.win
            win.navBehavior = behavior
            win.openPlacement = placement
            win.openFile(try await app.store.createDocument(in: folder, named: "甲"))
            let source = win.selectedID, page = win.currentPage
            // 从地址栏直接进到里面，再跳到不挨着的一级
            win.presentSettings(at: .thirdParty)
            win.presentSettings(at: .editor)
            XCTAssertEqual(win.tabs.count, placement == .newTab ? 2 : 1)
            let up: [SettingsPlace] = behavior == .parentPath ? [.main] : [.thirdParty]
            XCTAssertEqual(pages(win, 1) { $0.tapBack(usesSidebar: false) }, up.map(TabPage.settings), behavior.displayTitle)
            win.tapForward(usesSidebar: false)
            XCTAssertEqual(win.currentPage, .settings(.editor), behavior.displayTitle)
            XCTAssertFalse(win.canTapForward, behavior.displayTitle)

            win.goBackAlongTrail()
            if win.currentPage != .settings(.thirdParty) { win.goBackAlongTrail() }
            XCTAssertEqual(win.currentPage, .settings(.thirdParty), "右滑回到来时那一级：\(behavior.displayTitle)")
            if behavior == .parentPath {
                XCTAssertEqual(pages(win, 3) { $0.tapBack(usesSidebar: false) }, [.settings(.legal), .settings(.about), .settings(.main)])
                XCTAssertEqual(pages(win, 3) { $0.tapForward(usesSidebar: false) }, [.settings(.about), .settings(.legal), .settings(.thirdParty)])
                // 长按「<」隔着几级往上，「>」照样一级一级回
                win.goUpInSettings(to: .main)
                XCTAssertEqual(pages(win, 2) { $0.tapForward(usesSidebar: false) }, [.settings(.about), .settings(.legal)])
                win.goUpInSettings(to: .main)
            }
            XCTAssertTrue(win.canTapBack, behavior.displayTitle)
            win.tapBack(usesSidebar: false)
            XCTAssertEqual(win.selectedID, source, behavior.displayTitle)
            XCTAssertEqual(win.tabs.map(\.currentPage), [page], behavior.displayTitle)
        }
    }

    /// 设置的路径和文稿的一样用：平时写短的，点开、拷贝写全的，输入写全的就到那一级，正看着设置就在这个标签页里走。不写开头的不找设置。
    func testSettingsPathsInTheAddressBar() async throws {
        let app = launch(try makeEnvironment(), primary: false), win = app.win
        win.openPlacement = .newTab
        win.openFile(try await app.store.createDocument(in: folder, named: "附件"))
        let source = win.selectedID, root = try XCTUnwrap(app.store.workspace(at: folder))
        win.beginAddressEditing()
        XCTAssertTrue(win.submitAddress("Settings://附件/Local:\(folder.name)", usesSidebar: false))
        XCTAssertFalse(win.isAddressEditing)
        XCTAssertEqual(win.currentPage, .settings(.assetFolder(.folder(root.id))))
        XCTAssertEqual(win.currentTab.openerID, source)
        XCTAssertEqual(win.currentAddressDisplayText, "附件/Local:\(folder.name)", "平时不写「设置/」（作者定）")
        XCTAssertEqual(win.currentEditableAddress, "Settings://附件/Local:\(folder.name)")
        XCTAssertEqual(win.title(of: win.currentTab), "Local:\(folder.name)")
        XCTAssertEqual(win.subtitle(of: win.currentTab), "Settings://附件", "名称下面不写它自己这一级（作者定）")

        let settings = win.selectedID
        for (input, place) in [("Settings：//关于斟酌/法律信息/", SettingsPlace.legal), ("Settings://gpl", .legalText(.gpl)), ("Settings://", .main)] {
            win.beginAddressEditing()
            XCTAssertTrue(win.submitAddress(input, usesSidebar: false), input)
            XCTAssertEqual(win.currentPage, .settings(place), input)
        }
        XCTAssertEqual(win.selectedID, settings)
        XCTAssertEqual(win.currentAddressDisplayText, "设置")
        XCTAssertEqual(win.currentEditableAddress, "Settings://")
        win.selectTab(source, animated: false)
        XCTAssertTrue(win.submitAddress("Settings://外观", usesSidebar: false))
        XCTAssertEqual(win.currentPage, .settings(.appearance))
        XCTAssertEqual(win.tabs.count, 3, "从文稿里输的，另开一个")

        // 不写开头的只找文稿；写了的不找文稿，也不能在设置里新建
        XCTAssertEqual(win.resolvePath("附件"), .document("\(folder)/附件.md"))
        XCTAssertNil(win.searchSettings("附件"))
        XCTAssertEqual(win.searchFiles("Settings://附件"), [])
        XCTAssertNil(win.suggestedNewDocumentPath(from: "Settings://附件/新稿.md"))
        XCTAssertFalse(win.submitAddress("Settings://没有这一级", usesSidebar: false))
    }

    /// 「附件」照文件面板分节：每一节只列自己的，散着文稿的先列根目录，行里只写名字。自己成一页、写进路径时前面没有小标题，名字里写明在哪一节。
    func testAttachmentFoldersAreListedLikeTheFilePanel() async throws {
        let env = try makeEnvironment()
        let (store, _, win) = try launchWithICloud(env)
        _ = try await store.createFolder(in: WorkspacePath(.iCloud), named: folder.name)
        let outside = env.documents.deletingLastPathComponent().appending(path: "外面/资料", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        _ = try await store.mountExternalFolder(url: outside)
        func names() -> [[String]] { WorkspaceScope.allCases.map { win.store.settingsFolders(in: $0).map(\.name) } }
        XCTAssertEqual(names(), [[folder.name], [folder.name], ["资料"]])

        for destination in [WorkspacePath(.local), WorkspacePath(.iCloud)] { _ = try await store.createDocument(in: destination, named: "散稿") }
        XCTAssertEqual(names(), [["根目录", folder.name], ["根目录", folder.name], ["资料"]])
        let listed = WorkspaceScope.allCases.flatMap(win.store.settingsFolders)
        XCTAssertEqual(listed.map(\.scope), [.local, .local, .iCloud, .iCloud, .external])
        XCTAssertEqual(
            listed.map { win.title(of: .assetFolder($0.target)) },
            ["Local:", "Local:\(folder.name)", "iCloud:", "iCloud:\(folder.name)", "External:资料"]
        )
        XCTAssertEqual(
            listed.map { win.settingsMap.path(to: .assetFolder($0.target)) },
            ["Settings://附件/Local:", "Settings://附件/Local:\(folder.name)", "Settings://附件/iCloud:", "Settings://附件/iCloud:\(folder.name)", "Settings://附件/External:资料"]
        )
        XCTAssertEqual(win.settingsMap.children(of: .attachments), listed.map { .assetFolder($0.target) }, "搜出来的先后和页面上一样")
        // 根目录散文件页可经末尾带冒号的路径直达，地址栏与标签条同样显示单段前缀
        XCTAssertTrue(win.submitAddress("Settings://附件/Local:", usesSidebar: false))
        XCTAssertEqual(win.currentPage, .settings(.assetFolder(.localRoot)))
        XCTAssertEqual(win.currentAddressDisplayText, "附件/Local:")
        XCTAssertEqual(win.currentEditableAddress, "Settings://附件/Local:")
        XCTAssertEqual(win.title(of: win.currentTab), "Local:")
        XCTAssertEqual(win.subtitle(of: win.currentTab), "Settings://附件")
        XCTAssertTrue(win.submitAddress("Settings://附件/iCloud:", usesSidebar: false))
        XCTAssertEqual(win.currentPage, .settings(.assetFolder(.iCloudRoot)))
        XCTAssertEqual(win.currentAddressDisplayText, "附件/iCloud:")
        XCTAssertEqual(win.resolvePath("Settings://附件/\(folder.name)"), .notFound, "漏写前缀不走路径直达")
        XCTAssertEqual(win.resolvePath("Settings://附件/Local:\(folder.name)"), .settings(.assetFolder(listed[1].target)))
        XCTAssertEqual(win.resolvePath("Settings://附件/iCloud:\(folder.name)"), .settings(.assetFolder(listed[3].target)))
        XCTAssertEqual(win.resolvePath("Settings://附件/External:资料"), .settings(.assetFolder(listed[4].target)))
    }

    /// 根文件夹改名，它那一级跟着改名；移除了，记录里的换成「附件」。
    func testAssetFolderPageFollowsItsFolder() async throws {
        let app = launch(try makeEnvironment(), primary: false), win = app.win
        let made = try await app.store.createFolder(in: WorkspacePath(.local), named: "稿子")
        let place = SettingsPlace.assetFolder(.folder(try XCTUnwrap(app.store.workspace(at: made)).id))
        win.presentSettings(at: .attachments)
        win.presentSettings(at: place)
        XCTAssertEqual(win.currentAddressDisplayText, "附件/Local:稿子")
        let renamed = try await app.store.rename(path: made, to: "旧稿")
        XCTAssertEqual(win.currentAddressDisplayText, "附件/Local:旧稿")
        try FileManager.default.removeItem(at: XCTUnwrap(app.store.url(for: renamed)))
        await app.store.rescanAllWorkspacesAsync()
        XCTAssertEqual(win.title(of: place), "")
        XCTAssertEqual(win.title(of: win.currentTab), "附件", "标签条、「最近关闭」里先照它要退回的那一级写，不能空着")
        XCTAssertEqual(win.subtitle(of: win.currentTab), "Settings://")
        win.duplicateTab(win.selectedID)
        win.dropSettings(place)
        for tab in win.tabs { XCTAssertEqual(tab.historyEntries.map(\.page), [.startPage, .settings(.attachments)], "几个设置标签页一起改") }
    }

    /// 新开的设置：「<」退到头，回打开它的那一页，设置跟着关掉；设成「切换标签页」的只切到左边那一页。来源没了就退到起始页，往前又回到设置。
    /// 右滑没有可退的，不动。
    func testLeavingSettings() async throws {
        for behavior in NavButtonBehavior.allCases {
            let app = launch(try makeEnvironment(), primary: false), win = app.win
            win.navBehavior = behavior
            win.openPlacement = .newTab
            win.openFile(try await app.store.createDocument(in: folder, named: "甲"))
            let source = win.selectedID
            win.presentSettings()
            let settings = win.selectedID
            XCTAssertFalse(win.canGoBackAlongTrail, behavior.displayTitle)
            win.goBackAlongTrail()
            XCTAssertEqual(win.selectedID, settings, "\(behavior.displayTitle)：右滑")
            XCTAssertTrue(win.canTapBack, behavior.displayTitle)
            win.tapBack(usesSidebar: false)
            XCTAssertEqual(win.selectedID, source, behavior.displayTitle)
            XCTAssertEqual(win.tabs.count, behavior == .switchTab ? 2 : 1, behavior.displayTitle)

            guard behavior != .switchTab else { continue }
            win.presentSettings()
            win.closeTab(source)
            try await waitUntil { win.tabs.count == 1 }
            win.tapBack(usesSidebar: false)
            XCTAssertEqual(win.currentPage, .startPage, behavior.displayTitle)
            win.goForwardAlongTrail()
            XCTAssertEqual(win.currentPage, .settings(.main), behavior.displayTitle)
        }
    }

    /// 「返回上一页」从哪儿来就回哪儿去（作者定）：在标签页里换过页的一页页退，退到头，新开的关掉自己，回打开它的那一页。
    /// 「＋」新建的、来源已经关掉的，退到头变灰；「返回路径上一级」只拉出文件列表，不关标签页。
    func testBackReturnsToWhereThePageCameFrom() async throws {
        let app = launch(try makeEnvironment(), primary: false), win = app.win
        win.navBehavior = .previousFile
        win.openPlacement = .newTab
        var docs: [WorkspacePath] = []
        for name in ["甲", "乙", "丙", "丁"] { docs.append(try await app.store.createDocument(in: folder, named: name)) }
        XCTAssertFalse(win.canTapBack, "起始页")
        win.openFile(docs[0])
        let first = win.selectedID
        win.openFile(docs[1])
        let second = win.selectedID
        XCTAssertEqual(win.openerTab?.id, first)
        win.openFile(docs[2], inNewTab: false)
        _ = try await loadedSession(docs[2], in: win)

        // 丙替换了乙，乙是从甲里新开的，甲用掉了起始页：一路退回起始页
        win.tapBack(usesSidebar: false)
        try await waitUntil { win.currentDocument == docs[1] }
        XCTAssertEqual(win.selectedID, second)
        XCTAssertTrue(win.canTapBack)
        win.tapBack(usesSidebar: false)
        try await waitUntil { win.tabs.map(\.id) == [first] }
        XCTAssertEqual(win.currentDocument, docs[0])
        XCTAssertEqual(win.recentlyClosed.map(\.id), [second], "照常找得回来")
        win.tapBack(usesSidebar: false)
        XCTAssertEqual(win.currentPage, .startPage)
        XCTAssertFalse(win.canTapBack, "到头了")
        win.tapForward(usesSidebar: false)
        XCTAssertEqual(win.currentDocument, docs[0])

        // 重新打开的还认得来源。来源换过页了，回到它此刻停的那一页；长按菜单里点来源不用先退到头
        win.reopenClosedTab(second)
        let reopened = win.selectedID
        win.selectTab(first, animated: false)
        win.openFile(docs[3], inNewTab: false)
        win.selectTab(reopened, animated: false)
        win.openFile(docs[2], inNewTab: false)
        XCTAssertEqual(win.openerTab?.id, first)
        win.returnToOpener()
        try await waitUntil { win.tabs.map(\.id) == [first] }
        XCTAssertEqual(win.currentDocument, docs[3])

        // 「＋」新建的没有来处，来源关掉了也没有，正开着的文稿不动。来源又打开了，还认得它
        win.newTab()
        XCTAssertFalse(win.canTapBack, "「＋」新建的")
        win.tapBack(usesSidebar: false)
        XCTAssertEqual(win.tabs.count, 2)
        win.closeCurrentTab()
        win.openFile(docs[1])
        let last = win.selectedID
        win.closeTab(first)
        try await waitUntil { win.tabs.map(\.id) == [last] }
        XCTAssertFalse(win.canTapBack, "来源关掉了")
        win.tapBack(usesSidebar: false)
        XCTAssertEqual(win.currentDocument, docs[1])
        win.reopenClosedTab(first)
        let source = win.selectedID
        win.selectTab(last, animated: false)
        XCTAssertEqual(win.openerTab?.id, source, "来源又打开了")
        win.closeAllTabs()
        try await waitUntil { win.currentPage == .startPage }
        win.reopenClosedTab(source)
        win.reopenClosedTab(last)
        XCTAssertEqual(win.openerTab?.currentPage, .document(docs[3]), "两个都关掉再打开")

        win.navBehavior = .parentPath
        let tabs = win.tabs.map(\.id)
        win.tapBack(usesSidebar: false)
        XCTAssertEqual(win.currentDocument, docs[1], "返回路径上一级")
        XCTAssertEqual(win.tabs.map(\.id), tabs)
    }

    /// 回来处要关掉这一页，没存的字先存；有冲突的离不开，留在原页上问，放弃了才接着回去。
    /// 存盘的时候切到了别的标签页，照样关掉，人留在切过去的那一页。
    func testReturningToTheOpenerSavesFirst() async throws {
        let app = launch(try makeEnvironment(), primary: false), win = app.win
        win.navBehavior = .previousFile
        win.openPlacement = .newTab
        let docA = try await app.store.createDocument(in: folder, named: "甲"), docB = try await app.store.createDocument(in: folder, named: "乙")
        win.openFile(docA)
        let opener = win.selectedID
        func open() async throws -> DocumentSession {
            win.selectTab(opener, animated: false)
            win.openFile(docB)
            return try await loadedSession(docB, in: win)
        }

        var session = try await open()
        session.applyExternalBatchReplacement("没存的字。\n")
        XCTAssertTrue(session.needsAttentionBeforeLeaving)
        win.tapBack(usesSidebar: false)
        try await waitUntil { win.tabs.map(\.id) == [opener] }
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(app.store.url(for: docB)), encoding: .utf8), "没存的字。\n")

        session = try await open()
        win.newTab()
        let elsewhere = win.selectedID
        win.selectTab(try XCTUnwrap(win.tabs.first { $0.documentPath == docB }).id, animated: false)
        session.applyExternalBatchReplacement("又没存。\n")
        win.tapBack(usesSidebar: false)
        win.selectTab(elsewhere, animated: false)
        try await waitUntil { !win.tabs.contains { $0.documentPath == docB } }
        XCTAssertEqual(win.selectedID, elsewhere)
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(app.store.url(for: docB)), encoding: .utf8), "又没存。\n")
        win.closeTab(elsewhere)

        session = try await open()
        let conflicted = win.selectedID
        session.hasExternalConflict = true
        win.tapBack(usesSidebar: false)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        XCTAssertEqual(win.tabs.map(\.id), [opener, conflicted])
        XCTAssertEqual(win.selectedID, conflicted)
        win.resolveUnsavedClose(try XCTUnwrap(win.pendingUnsavedClose), keepCopy: false)
        try await waitUntil { win.tabs.map(\.id) == [opener] }
        XCTAssertEqual(win.selectedID, opener)
    }

    /// 停在设置上退出，重开还在设置上，都从第一级开始：几个设置标签页都在，和文稿记在一起的前后都还在，退得回去、走得过去。
    /// 「最近关闭」里的设置也还在，都成了第一级，只留最近的一个。
    func testPrimaryWindowRestoresSettings() async throws {
        let env = try makeEnvironment(), first = launch(env, primary: true)
        let docA = try await first.store.createDocument(in: folder, named: "甲"), docB = try await first.store.createDocument(in: folder, named: "乙")
        first.win.openFile(docA)
        first.win.presentSettings()
        first.win.presentSettings(at: .about)
        first.win.openFile(docB)
        first.win.goBackAlongTrail()
        try await waitUntil { first.win.currentPage == .settings(.about) }
        first.win.openPlacement = .newTab
        for place in [SettingsPlace.main, .appearance] {
            first.win.presentSettings()
            first.win.presentSettings(at: place)
            first.win.closeCurrentTab()
        }
        XCTAssertEqual(first.win.recentlyClosed.map(\.currentPage), [.settings(.appearance), .settings(.main)])
        first.win.presentSettings()
        first.win.presentSettings(at: .editor)

        let second = launch(env, primary: true).win
        XCTAssertNil(second.toastMessage)
        XCTAssertEqual(second.recentlyClosed.map(\.id), [first.win.recentlyClosed[0].id])
        XCTAssertEqual(second.recentlyClosed.map(\.currentPage), [.settings(.main)])
        XCTAssertEqual(second.tabs.map(\.id), first.win.tabs.map(\.id))
        XCTAssertEqual(second.tabs.map(\.currentPage), [.settings(.main), .settings(.main)])
        XCTAssertEqual(second.tabs[0].historyEntries.map(\.page), [.startPage, .document(docA), .settings(.main), .document(docB)])
        XCTAssertFalse(second.canGoBackAlongTrail, "新开的那个没有可退的")
        second.selectTab(second.tabs[0].id, animated: false)
        second.goForwardAlongTrail()
        XCTAssertEqual(second.currentDocument, docB)
        second.goBackAlongTrail()
        try await waitUntil { second.currentPage == .settings(.main) }
        second.goBackAlongTrail()
        XCTAssertEqual(second.currentDocument, docA)
    }

    // MARK: - 返回和前进

    /// 在标签页自己的记录里，侧滑和设成「返回上一页」的按钮走同样的步子：逐页后退、前进，到头不动；没存的字先存好再离开。
    /// 退到头还有来源的，见 `testBackReturnsToWhereThePageCameFrom`。
    func testSwipingAndTheButtonsWalkTheSameHistory() async throws {
        typealias Step = (WindowModel) -> Void
        let walks: [(name: String, back: Step, forward: Step)] = [
            ("按钮", { $0.tapBack(usesSidebar: false) }, { $0.tapForward(usesSidebar: false) }),
            ("侧滑", { $0.goBackAlongTrail() }, { $0.goForwardAlongTrail() }),
        ]
        for walk in walks {
            let app = launch(try makeEnvironment(), primary: false)
            let win = app.win
            win.navBehavior = .previousFile
            var docs: [WorkspacePath] = []
            for name in ["甲", "乙", "丙"] { docs.append(try await app.store.createDocument(in: folder, named: name)) }
            for doc in docs {
                win.openFile(doc)
                try await waitUntil { win.documentSession(for: doc)?.isLoaded == true }
            }
            XCTAssertEqual(win.tabs.count, 1, walk.name)

            let last = try XCTUnwrap(win.documentSession(for: docs[2]))
            last.applyExternalBatchReplacement("离开前没存的字。\n")
            XCTAssertTrue(last.needsAttentionBeforeLeaving, walk.name)
            walk.back(win)
            try await waitUntil { win.currentDocument == docs[1] }
            let saved = try String(contentsOf: XCTUnwrap(app.store.url(for: docs[2])), encoding: .utf8)
            XCTAssertEqual(saved, "离开前没存的字。\n", walk.name)

            walk.back(win)
            XCTAssertEqual(win.currentDocument, docs[0], walk.name)
            walk.forward(win)
            XCTAssertEqual(win.currentDocument, docs[1], walk.name)
            walk.forward(win)
            XCTAssertEqual(win.currentDocument, docs[2], walk.name)
            walk.forward(win)
            XCTAssertEqual(win.currentDocument, docs[2], "\(walk.name)：到头了，不动")
        }
    }

    /// 右滑、菜单里的「返回」只在这个标签页自己的记录里退（作者定）：新开的标签页没有可退的，不关自己，也不回来源。
    /// 退到头就停住。有冲突的离不开，留在原页上问。
    func testGoingBackStaysInsideTheTab() async throws {
        for behavior in NavButtonBehavior.allCases {
            let app = launch(try makeEnvironment(), primary: false), win = app.win
            win.navBehavior = behavior
            var docs: [WorkspacePath] = []
            for name in ["来源", "新开的", "又一篇"] { docs.append(try await app.store.createDocument(in: folder, named: name)) }
            win.openFile(docs[0])
            let opener = win.selectedID
            win.openFile(docs[1], inNewTab: true)
            let tab = win.selectedID
            XCTAssertFalse(win.canGoBackAlongTrail, behavior.displayTitle)
            win.goBackAlongTrail()
            XCTAssertEqual(win.currentDocument, docs[1], behavior.displayTitle)
            win.openFile(docs[2])
            let session = try await loadedSession(docs[2], in: win)
            win.goBackAlongTrail()
            try await waitUntil { win.currentDocument == docs[1] }
            XCTAssertFalse(win.canGoBackAlongTrail, behavior.displayTitle)
            win.goForwardAlongTrail()
            XCTAssertEqual(win.currentDocument, docs[2], behavior.displayTitle)

            session.hasExternalConflict = true
            win.goBackAlongTrail()
            try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
            XCTAssertEqual(win.tabs.map(\.id), [opener, tab], behavior.displayTitle)
            XCTAssertEqual(win.currentDocument, docs[2], behavior.displayTitle)
            XCTAssertTrue(win.recentlyClosed.isEmpty, behavior.displayTitle)
            win.cancelUnsavedClose()
        }
    }

    /// 导入复用前要知道哪些文稿还有未保存的更改：会话池接到存储上，存好以后就不再算。
    func testUnsavedSessionsAreReportedToImportReuse() async throws {
        let env = try makeEnvironment()
        let app = launch(env, primary: true)
        let doc = try await app.store.createDocument(in: "斟酌笔记", named: "在改")
        XCTAssertTrue(app.store.unsavedDocumentPaths().isEmpty)
        app.win.openFile(doc)
        let session = try XCTUnwrap(app.win.documentSession(for: doc))
        try await waitUntil { session.isLoaded }
        XCTAssertTrue(app.store.unsavedDocumentPaths().isEmpty, "只是打开不算更改")

        let editor = session.editorController(for: app.win.windowID, preferences: EditorPreferences())
        let storage = editor.textView.textStorage
        storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: "没存的字。\n")
        try await waitUntil { session.hasUnsavedChanges }
        XCTAssertEqual(app.store.unsavedDocumentPaths(), [doc])

        try await waitUntil { !session.hasUnsavedChanges }
        XCTAssertTrue(app.store.unsavedDocumentPaths().isEmpty, "自动保存以后不再排除")
    }

    func testSingleFileImportFollowsToolbarAndNeverMovesOriginal() async throws {
        let env = try makeEnvironment()
        let (store, shared, win) = try launchWithICloud(env)
        let cloud = try XCTUnwrap(store.iCloudDocumentsDirectoryURL)
        try FileManager.default.createDirectory(at: cloud.appending(path: folder.name), withIntermediateDirectories: true)
        shared.defaultCreateLocation = .iCloud
        let original = env.documents.deletingLastPathComponent().appending(path: ".稿.md")
        try Data("外部原件".utf8).write(to: original)
        win.requestImportDocument()
        let request = try XCTUnwrap(win.fileImporterRequest)
        XCTAssertFalse(request.allowsMultipleSelection)
        win.pick([original])
        XCTAssertNil(win.fileImporterRequest)
        let path: WorkspacePath = "iCloud://斟酌笔记/稿.md"
        try await waitUntil { win.currentDocument != nil || win.pendingErrorAlert != nil }
        XCTAssertEqual(win.currentDocument, path)
        XCTAssertTrue(store.isFile(path))
        XCTAssertTrue(store.workspaces(in: .external).isEmpty)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "外部原件")
    }

    /// 存着的路径是什么就是什么，不猜它指着别处：最外层有个叫「斟酌（根目录）」的文件夹，根目录又有同名的一篇，开着的、最近打开、展开的、看到哪儿，都还是夹里那一篇。
    /// 找不到的文稿换成起始页；「前进」栈里的留着，到用的时候再看；「最近关闭」里停在找不到的文稿上的整条去掉。
    func testRestoreTakesSavedPathsAsTheyAre() async throws {
        let env = try makeEnvironment()
        let seed = launch(env, primary: false)
        let named = try await seed.store.createFolder(in: WorkspacePath(.local), named: "斟酌（根目录）")
        let inside = try await seed.store.createDocument(in: named, named: "甲"), loose = try await seed.store.createDocument(in: WorkspacePath(.local), named: "甲")
        XCTAssertEqual([inside, loose], ["斟酌（根目录）/甲.md", "甲.md"])
        let missing: WorkspacePath = "External://外部文稿/不在了.md"

        let tab = BrowserTab(
            historyEntries: [entry(.document(loose), .preview), entry(.document(missing), .split), entry(.document(inside), .split)],
            historyIndex: 2,
            pathForwardStack: [inside, missing, loose]
        )
        let closed = BrowserTab(
            historyEntries: [entry(.document(missing)), entry(.document(inside), .preview)], historyIndex: 1, pathForwardStack: [missing]
        )
        try save(SavedTabsMirror(tabs: [tab], selectedID: tab.id, recentlyClosed: [closed, BrowserTab(page: .document(missing))]), in: env)
        env.defaults.set([inside, missing, loose].map(\.stored), forKey: "mdmde_recentDocuments_v2")
        env.defaults.set([named.stored], forKey: "mdmde_expandedFolders_v2")
        let snapshots = [inside: SavedViewportSnapshot(caretOffset: 2, topLine: 42)]
        env.defaults.set(try JSONEncoder().encode(snapshots), forKey: "mdmde_viewportSnapshots_v2")

        let restored = launch(env, primary: true)
        let expected = replacing(tab, entries: [entry(.document(loose), .preview), entry(.startPage), entry(.document(inside), .split)])
        XCTAssertEqual(restored.win.tabs, [expected])
        XCTAssertEqual(restored.win.recentlyClosed, [closed])
        XCTAssertEqual(restored.shared.recent, [inside, loose])
        XCTAssertEqual(restored.shared.expanded, [named])
        let kept = try XCTUnwrap(env.defaults.data(forKey: "mdmde_viewportSnapshots_v2"))
        XCTAssertEqual(try JSONDecoder().decode([WorkspacePath: SavedViewportSnapshot].self, from: kept), snapshots)
        let toast = try XCTUnwrap(restored.win.toastMessage)
        XCTAssertTrue(toast.contains("不在了.md"), toast)
    }

    /// 存进偏好的格式：改了，已经存下的标签页就读不出来。每种页怎么写见 `BrowserTabTests`。
    func testSavedTabFormatStaysReadable() throws {
        let current = """
        {"historyEntries":[{"display":"edit","page":{"startPage":{}}},{"display":"preview","page":{"document":{"_0":"Local://笔记/甲.md"}}}],\
        "historyIndex":1,"id":"11111111-2222-3333-4444-555555555555","openerID":"AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",\
        "pathForwardStack":["Local://笔记/乙.md"]}
        """
        let tab = try JSONDecoder().decode(BrowserTab.self, from: Data(current.utf8))
        let expected = BrowserTab(
            id: try XCTUnwrap(UUID(uuidString: "11111111-2222-3333-4444-555555555555")),
            historyEntries: [entry(.startPage), entry(.document("笔记/甲.md"), .preview)],
            historyIndex: 1,
            openerID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"),
            pathForwardStack: ["笔记/乙.md"]
        )
        XCTAssertEqual(tab, expected)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        XCTAssertEqual(String(decoding: try encoder.encode(expected), as: UTF8.self), current, "写出来的也还是这个样子")

        // 一页都没有、位置也对不上的记录：退回一个起始页
        let empty = #"{"historyEntries":[],"historyIndex":7,"id":"11111111-2222-3333-4444-555555555555","pathForwardStack":[]}"#
        XCTAssertEqual(try JSONDecoder().decode(BrowserTab.self, from: Data(empty.utf8)), BrowserTab(id: expected.id))
    }

    // MARK: - 搜索

    /// 正在搜索时从边栏、结果的长按菜单里打开文稿：到那一页，搜索收起来。不收的话页面在搜索底下换了，看不见。
    func testOpeningADocumentEndsTheSearch() async throws {
        let app = launch(try makeEnvironment(), primary: true)
        let doc = try await app.store.createDocument(in: folder, named: "甲")
        app.win.beginAddressEditing()
        XCTAssertTrue(app.win.isAddressEditing)
        app.win.openFile(doc)
        XCTAssertEqual(app.win.currentDocument, doc)
        XCTAssertFalse(app.win.isAddressEditing)
    }

    // MARK: - 快速查看

    func testNonTextFileOpensInQuickLookWithoutChangingTab() async throws {
        let app = launch(try makeEnvironment(), primary: false)
        let folderURL = try XCTUnwrap(app.store.url(for: folder))
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: folderURL.appending(path: "图.png"))
        await app.store.rescanAllWorkspacesAsync()
        let image = folder.appending("图.png")
        XCTAssertTrue(app.store.isFile(image))

        app.win.openFile(image)
        XCTAssertEqual(app.win.quickLookURL, app.store.url(for: image))
        XCTAssertEqual(app.win.currentPage, .startPage, "图片用快速查看打开，不占标签页")
        XCTAssertTrue(app.win.hasAnyModalPresented)

        // 快速查看开着的时候不开设置，关掉以后照常能开
        app.win.presentSettings()
        XCTAssertEqual(app.win.tabs.map(\.currentPage), [.startPage])
        app.win.dismissFirstDialog()
        app.win.presentSettings()
        XCTAssertEqual(app.win.currentPage, .settings(.main))
    }

    // MARK: - 新建的入口

    /// 文件面板「＋」、两个分区空着时的入口、长按菜单「在此处…」弹出的命名框：种类、目标位置、按种类和目标位置给的建议名字、
    /// 要不要提示长按「在此处…」。各个位置先放上数目不同的同名项目，建议的名字才分得出是按哪里、按哪一种算的。
    func testCreatePromptsCarryTheirDestinationSuggestedNameAndHint() async throws {
        let app = try launchWithICloud(try makeEnvironment())
        let sub = try await app.store.createFolder(in: folder, named: "子")
        _ = try await app.store.createDocument(in: sub, named: "未命名")
        _ = try await app.store.createDocument(in: WorkspacePath(.local), named: "未命名")
        _ = try await app.store.createFolder(in: WorkspacePath(.local), named: "未命名文件夹")
        _ = try await app.store.createFolder(in: WorkspacePath(.local), named: "未命名文件夹 2")
        _ = try await app.store.createDocument(in: WorkspacePath(.iCloud), named: "未命名")
        _ = try await app.store.createDocument(in: WorkspacePath(.iCloud), named: "未命名 2")

        // 文件面板「＋」：默认新建位置是本机，「斟酌笔记」在，就建在它下面；提示长按
        app.win.requestCreateFromFileTreeToolbar(.file)
        try assertCreatePrompt(in: app.win, .file, at: folder, named: "未命名.md", hint: true)
        app.win.requestCreateFromFileTreeToolbar(.folder)
        try assertCreatePrompt(in: app.win, .folder, at: folder, named: "未命名文件夹", hint: true)

        // 「本地工作区」分区空着时的入口：本机根目录
        app.win.requestCreate(.file, in: WorkspacePath(.local))
        try assertCreatePrompt(in: app.win, .file, at: WorkspacePath(.local), named: "未命名 2.md", hint: false)
        app.win.requestCreate(.folder, in: WorkspacePath(.local))
        try assertCreatePrompt(in: app.win, .folder, at: WorkspacePath(.local), named: "未命名文件夹 3", hint: false)

        // 「iCloud工作区」分区空着时的入口：iCloud 根目录
        app.win.requestCreate(.file, in: WorkspacePath(.iCloud))
        try assertCreatePrompt(in: app.win, .file, at: WorkspacePath(.iCloud), named: "未命名 3.md", hint: false)
        app.win.requestCreate(.folder, in: WorkspacePath(.iCloud))
        try assertCreatePrompt(in: app.win, .folder, at: WorkspacePath(.iCloud), named: "未命名文件夹", hint: false)

        // 长按菜单「在此处…」：建在那个文件夹里
        app.win.requestCreate(.file, in: sub)
        try assertCreatePrompt(in: app.win, .file, at: sub, named: "未命名 2.md", hint: false)
        app.win.requestCreate(.folder, in: sub)
        try assertCreatePrompt(in: app.win, .folder, at: sub, named: "未命名文件夹", hint: false)

        // 没说建在哪：建在当前文稿所在的文件夹
        let doc = try await app.store.createDocument(in: sub, named: "甲")
        app.win.openFile(doc)
        try await waitUntil { app.win.currentDocument == doc }
        app.win.requestCreate(.file)
        try assertCreatePrompt(in: app.win, .file, at: sub, named: "未命名 2.md", hint: false)
        app.win.requestCreate(.folder)
        try assertCreatePrompt(in: app.win, .folder, at: sub, named: "未命名文件夹", hint: false)
    }

    /// iCloud 用不了的时候，「iCloud工作区」分区的入口不弹命名框；文件面板「＋」就算默认新建位置选的是 iCloud，也回落到本机。
    func testICloudCreatePromptNeedsAnAvailableContainer() async throws {
        let app = launch(try makeEnvironment(), primary: false)
        XCTAssertFalse(app.store.isICloudContainerAvailable)
        app.win.requestCreate(.file, in: WorkspacePath(.iCloud))
        app.win.requestCreate(.folder, in: WorkspacePath(.iCloud))
        XCTAssertNil(app.win.createItemRequest)

        app.win.defaultCreateLocation = .iCloud
        app.win.requestCreateFromFileTreeToolbar(.file)
        try assertCreatePrompt(in: app.win, .file, at: folder, named: "未命名.md", hint: true)
    }

    // MARK: - 挪到本机或 iCloud 根目录

    /// 挪到 iCloud 根目录、挪回本机根目录：开着的标签页跟到新路径，展开目标的那一个分区（另一个不动），滚到挪过去的那一项；
    /// 挪的是文件夹，它成了一个根文件夹，也展开。
    func testMovingToRootFollowsTabsAndRevealsTheMovedItemInItsSection() async throws {
        let app = try launchWithICloud(try makeEnvironment())
        let doc = try await app.store.createDocument(in: folder, named: "甲")
        let toICloud = try await app.store.createFolder(in: folder, named: "资料")
        let toLocal = try await app.store.createFolder(in: folder, named: "归档")
        app.win.openFile(doc)
        try await waitUntil { app.win.currentDocument == doc }
        app.win.setLocationSectionExpanded(.local, false)
        app.win.setLocationSectionExpanded(.iCloud, false)

        app.win.move(paths: [doc], toRootOf: .iCloud)
        let docInICloud = WorkspacePath(.iCloud, ["甲.md"])
        try await waitUntil { app.win.currentDocument == docInICloud }
        XCTAssertTrue(app.store.isFile(docInICloud))
        XCTAssertTrue(app.win.isLocationSectionExpanded(.iCloud))
        XCTAssertFalse(app.win.isLocationSectionExpanded(.local))
        XCTAssertEqual(app.win.revealTarget, docInICloud)

        app.win.move(paths: [toICloud], toRootOf: .iCloud)
        let folderInICloud = WorkspacePath(.iCloud, ["资料"])
        try await waitUntil { app.win.revealTarget == folderInICloud }
        XCTAssertTrue(app.store.isFolder(folderInICloud))
        XCTAssertTrue(app.win.expanded.contains(folderInICloud))

        app.win.setLocationSectionExpanded(.iCloud, false)
        app.win.move(paths: [docInICloud], toRootOf: .local)
        try await waitUntil { app.win.currentDocument == "甲.md" }
        XCTAssertTrue(app.win.isLocationSectionExpanded(.local))
        XCTAssertFalse(app.win.isLocationSectionExpanded(.iCloud))
        XCTAssertEqual(app.win.revealTarget, "甲.md")

        app.win.move(paths: [toLocal], toRootOf: .local)
        try await waitUntil { app.win.revealTarget == "归档" }
        XCTAssertTrue(app.store.isFolder("归档"))
        XCTAssertTrue(app.win.expanded.contains("归档"))
        XCTAssertNil(app.win.pendingErrorAlert)
    }

    /// 挪了一半出错：挪过去的那些照样跟上、展开分区、滚到，再报错。
    func testMovingToRootThatFailsHalfwayStillAppliesWhatMoved() async throws {
        let app = try launchWithICloud(try makeEnvironment())
        let docA = try await app.store.createDocument(in: folder, named: "甲")
        let docB = try await app.store.createDocument(in: folder, named: "乙")
        app.win.openFile(docA)
        try await waitUntil { app.win.currentDocument == docA }
        app.win.setLocationSectionExpanded(.local, false)
        app.win.setLocationSectionExpanded(.iCloud, false)
        // 乙在磁盘上没了、文件列表还记着（还没重新扫描）：挪到它时出错，这时甲已经挪过去了
        try FileManager.default.removeItem(at: XCTUnwrap(app.store.url(for: docB)))

        app.win.move(paths: [docA, docB], toRootOf: .iCloud)
        try await waitUntil { app.win.pendingErrorAlert != nil }
        let docInICloud = WorkspacePath(.iCloud, ["甲.md"])
        XCTAssertEqual(app.win.pendingErrorAlert?.title, "移动失败")
        XCTAssertEqual(app.win.currentDocument, docInICloud)
        XCTAssertTrue(app.win.isLocationSectionExpanded(.iCloud))
        XCTAssertFalse(app.win.isLocationSectionExpanded(.local))
        XCTAssertEqual(app.win.revealTarget, docInICloud)

        // 挪回本机根目录，同样挪了一半
        app.win.pendingErrorAlert = nil
        app.win.setLocationSectionExpanded(.iCloud, false)
        let docC = try await app.store.createDocument(in: WorkspacePath(.iCloud), named: "丙")
        try FileManager.default.removeItem(at: XCTUnwrap(app.store.url(for: docC)))
        app.win.move(paths: [docInICloud, docC], toRootOf: .local)
        try await waitUntil { app.win.pendingErrorAlert != nil }
        XCTAssertEqual(app.win.pendingErrorAlert?.title, "移动失败")
        XCTAssertEqual(app.win.currentDocument, "甲.md")
        XCTAssertTrue(app.win.isLocationSectionExpanded(.local))
        XCTAssertFalse(app.win.isLocationSectionExpanded(.iCloud))
        XCTAssertEqual(app.win.revealTarget, "甲.md")
    }

    // MARK: - 文稿会话交给窗口的回调

    /// 窗口取文稿会话的时候把自己的回调交给会话：会话里出的提示、点的链接交到这个窗口上，两个窗口开着同一篇时各归各的。
    /// 存不进是后台出的错，哪个窗口都不弹框，进 App 级的横幅。
    /// 原件已在别处被删、文件列表里没有了的会话也一样，这时才来取的窗口也交得上。
    func testDocumentSessionHandsLinksToastsAndSaveErrorsToItsWindow() async throws {
        let app = launch(try makeEnvironment(), primary: false)
        let doc = try await app.store.createDocument(in: folder, named: "甲")
        let winA = app.win
        let winB = WindowModel(shared: app.shared, isPrimaryWindow: false)
        winA.openFile(doc)
        winB.openFile(doc)
        let session = try XCTUnwrap(winA.documentSession(for: doc))
        XCTAssertTrue(winB.documentSession(for: doc) === session, "第二个窗口取到的是同一个会话")
        try await waitUntil { session.isLoaded }

        // 提示交给指名的窗口
        session.notifyShowToast("给甲", preferredWindowID: winA.windowID)
        session.notifyShowToast("给乙", preferredWindowID: winB.windowID)
        XCTAssertEqual(winA.toastMessage, "给甲")
        XCTAssertEqual(winB.toastMessage, "给乙")

        // 编辑器里点的链接交给编辑器所在的窗口：链接、出自哪一篇、开不开新标签页都带到
        let editorA = session.editorController(for: winA.windowID, preferences: EditorPreferences())
        winA.openPlacement = .newTab
        editorA.onOpenLink?("不存在.md", false)
        await winA.linkLookup?.value
        let missing = try XCTUnwrap(winA.pendingMissingLocalLink)
        XCTAssertEqual(missing.rawLink, "不存在.md")
        XCTAssertEqual(missing.suggestedPath, "\(folder)/不存在.md")
        XCTAssertEqual(missing.openInNewTab, false, "设置里选的是新建标签页，这里按链接自己说的")
        XCTAssertNil(winB.pendingMissingLocalLink)

        // 保存失败不弹框，几个窗口都看得到横幅
        _ = session.editorController(for: winB.windowID, preferences: EditorPreferences())
        session.applyExternalBatchReplacement("没存进的字\n")
        session.document.onSaveRefused?()
        let failure = try XCTUnwrap(app.shared.currentNotice)
        XCTAssertEqual(failure.subject, .saveFailed(session.id))
        XCTAssertEqual(failure.notice.title, "保存失败")
        XCTAssertEqual(failure.notice.message, try XCTUnwrap(session.lastSaveError))
        XCTAssertEqual(failure.notice.brief, "无法保存“\(doc.name)”")
        XCTAssertTrue(winA.dialogs.all.allSatisfy { $0.id == missing.id })
        XCTAssertTrue(winB.dialogs.all.isEmpty)

        // 原件在别处被删、文件列表里没有了：第三个窗口这时才来取，取到的还是这个会话，回调也交给了它
        session.detach(.deletedRemotely)
        XCTAssertNil(winA.notice, "页面上已经有「原文件不可用」的横幅，不再说存不进")
        XCTAssertEqual(app.shared.currentNotice?.subject, .saveFailed(session.id), "别的页上看不到那条横幅，接着说")
        try FileManager.default.removeItem(at: XCTUnwrap(app.store.url(for: doc)))
        await app.store.rescanAllWorkspacesAsync()
        XCTAssertNil(app.store.url(for: doc))
        let winC = WindowModel(shared: app.shared, isPrimaryWindow: false)
        XCTAssertNil(winC.documentSession(for: doc), "只凭旧路径不能借走已断开的会话")
        winC.openBlockingDocument(session.id)
        XCTAssertTrue(winC.documentSession(for: doc) === session)
        session.notifyShowToast("给丙", preferredWindowID: winC.windowID)
        XCTAssertEqual(winC.toastMessage, "给丙")
        XCTAssertEqual(winB.toastMessage, "给乙")
        let editorC = session.editorController(for: winC.windowID, preferences: EditorPreferences())
        editorC.onOpenLink?("https://example.com/", nil)
        XCTAssertEqual(winC.pendingExternalURL, URL(string: "https://example.com/"))
        XCTAssertNil(winA.pendingExternalURL)
        XCTAssertNil(winB.pendingExternalURL)
        // 保存失败这一路这时走不到：原件被删以后不再写盘，`onSaveRefused` 先看写盘的闸门
        await session.discardAndCloseDocument()
    }

    // MARK: - 工具

    private let folder = WorkspaceStore.defaultWorkspacePath

    private struct Environment {
        let documents: URL
        let defaults: UserDefaults
    }

    /// 和 `WindowModel` 存标签页用的格式一样（那个类型是私有的）。
    private struct SavedTabsMirror: Codable {
        let tabs: [BrowserTab]
        let selectedID: UUID?
        let recentlyClosed: [BrowserTab]
    }

    private func thumbnail(of tab: BrowserTab) -> TabThumbnail { TabThumbnail(image: UIImage(), page: tab.currentPage) }

    private func entry(_ page: TabPage, _ display: DocDisplay = .edit) -> TabHistoryEntry {
        TabHistoryEntry(page: page, display: display)
    }

    /// 还是那个标签页（标识、当前位置、来源标签页不变），换一份前进后退记录；`forward` 不给就是「前进」栈也不变。
    private func replacing(_ tab: BrowserTab, entries: [TabHistoryEntry], forward: [WorkspacePath]? = nil) -> BrowserTab {
        BrowserTab(
            id: tab.id,
            historyEntries: entries,
            historyIndex: tab.historyIndex,
            openerID: tab.openerID,
            pathForwardStack: forward ?? tab.pathForwardStack
        )
    }

    private func makeEnvironment() throws -> Environment {
        let (root, defaults) = makeIsolatedStorage()
        return Environment(documents: root.appending(path: "Documents", directoryHint: .isDirectory), defaults: defaults)
    }

    /// 相当于启动一次 App：同一份磁盘和偏好上重新建存储和窗口。
    private func launch(_ env: Environment, primary: Bool) -> (store: WorkspaceStore, shared: SharedAppStore, win: WindowModel) {
        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.documents)
        let shared = SharedAppStore(store: store, defaults: env.defaults)
        return (store, shared, WindowModel(shared: shared, isPrimaryWindow: primary))
    }

    /// 同 `launch`，另外 iCloud 云盘开着（容器是临时目录里的假容器）。窗口不是主窗口。
    private func launchWithICloud(_ env: Environment) throws -> (store: WorkspaceStore, shared: SharedAppStore, win: WindowModel) {
        let iCloudDocs = env.documents.deletingLastPathComponent().appending(path: "ICloudDocuments", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: iCloudDocs, withIntermediateDirectories: true)
        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.documents, iCloudDocumentsDirectoryURL: iCloudDocs)
        let shared = SharedAppStore(store: store, defaults: env.defaults)
        return (store, shared, WindowModel(shared: shared, isPrimaryWindow: false))
    }

    /// 命名框弹出来了，种类、目标位置、建议的名字、长按提示都对。看完收起，下一个入口从没有命名框开始。
    private func assertCreatePrompt(
        in win: WindowModel,
        _ kind: CreateItemKind,
        at destination: WorkspacePath,
        named name: String,
        hint: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let request = try XCTUnwrap(win.createItemRequest, "命名框没有弹出来", file: file, line: line)
        XCTAssertEqual(request.kind, kind, file: file, line: line)
        XCTAssertEqual(request.destination, destination, file: file, line: line)
        XCTAssertEqual(request.defaultName, name, file: file, line: line)
        XCTAssertEqual(request.showsLongPressHint, hint, file: file, line: line)
        win.createItemRequest = nil
    }

    private func save(_ payload: SavedTabsMirror, in env: Environment) throws {
        env.defaults.set(try JSONEncoder().encode(payload), forKey: "mdmde_openTabs_v2")
    }
}
