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
        XCTAssertTrue(toast.contains("上次打开的文稿已移动或删除"), toast)
        XCTAssertTrue(toast.contains(WorkspacePath.name(of: docB)), toast)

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
        let tabs = [BrowserTab(page: .document(docA)), BrowserTab(page: .document(docB), display: .split)]

        // 存下来的选中标签页不在列表里：选第一个。没有「最近关闭」这一项（旧版本存的）：留空
        try save(SavedTabsMirror(tabs: tabs, selectedID: UUID(), recentlyClosed: nil), in: env)
        let restored = launch(env, primary: true)
        XCTAssertEqual(restored.win.tabs.map(\.currentPage), [.document(docA), .document(docB)])
        XCTAssertEqual(restored.win.selectedID, tabs[0].id)
        XCTAssertEqual(restored.win.tabs[1].display, .split)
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
        let moved = "\(dest)/\(WorkspacePath.name(of: doc))"
        try await waitUntil { app.store.isFile(moved) }
        XCTAssertFalse(app.store.isFile(doc))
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
        let copied = "\(dest)/\(WorkspacePath.name(of: doc))"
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
        XCTAssertEqual(app.win.tabSnapshots[tab.id]?.page, .document("归档/新/乙.md"), "改名不换页面，截图留着，跟着换成新名字")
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
            historyEntries: [entry(.document("笔记/本机.md"), .split), entry(.document("iCloud:随笔/甲.md"), .preview)],
            historyIndex: 1,
            pathForwardStack: ["iCloud:随笔", "笔记/本机.md", "iCloud:散文稿.md"]
        )
        let local = BrowserTab(
            historyEntries: [entry(.document("iCloud:随笔/甲.md")), entry(.document("笔记/本机.md"), .preview)],
            historyIndex: 1
        )
        let closedCloud = BrowserTab(page: .document("iCloud:随笔/乙.md"))
        let closedLocal = BrowserTab(
            historyEntries: [entry(.document("iCloud:随笔/乙.md"), .split), entry(.document("笔记/本机.md"))],
            historyIndex: 1,
            pathForwardStack: ["iCloud:随笔"]
        )
        app.win.tabs = [current, local]
        app.win.selectedID = current.id
        app.win.recentlyClosed = [closedCloud, closedLocal]
        for tab in [current, local] { app.win.setThumbnail(thumbnail(of: tab), for: tab.id) }
        app.win.lastOpenedFolder = "iCloud:随笔"

        app.win.cleanupICloudContainerPaths()

        let expectedCurrent = replacing(current, entries: [entry(.document("笔记/本机.md"), .split), entry(.startPage)], forward: ["笔记/本机.md"])
        let expectedLocal = replacing(local, entries: [entry(.startPage), entry(.document("笔记/本机.md"), .preview)])
        XCTAssertEqual(app.win.tabs, [expectedCurrent, expectedLocal])
        XCTAssertNil(app.win.tabSnapshots[current.id])
        XCTAssertNotNil(app.win.tabSnapshots[local.id])
        let expectedClosed = replacing(closedLocal, entries: [entry(.startPage), entry(.document("笔记/本机.md"))], forward: [])
        XCTAssertEqual(app.win.recentlyClosed, [expectedClosed])
        XCTAssertEqual(app.win.lastOpenedFolder, WorkspaceStore.defaultWorkspaceName)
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
        XCTAssertTrue(store.isFile("iCloud:随笔/在.md"))

        let current = BrowserTab(
            historyEntries: [
                entry(.document("iCloud:随笔/在.md"), .preview),
                entry(.document("笔记/本机不在.md"), .split),
                entry(.document("iCloud:随笔/不在.md"), .split),
            ],
            historyIndex: 2,
            pathForwardStack: ["iCloud:随笔", "iCloud:随笔/在.md", "iCloud:不在的文件夹", "笔记/本机不在.md"]
        )
        let kept = BrowserTab(page: .document("iCloud:随笔/在.md"), display: .split)
        let closedGone = BrowserTab(page: .document("iCloud:随笔/不在.md"))
        let closedKept = BrowserTab(
            historyEntries: [entry(.document("iCloud:随笔/不在.md")), entry(.document("iCloud:随笔/在.md"))], historyIndex: 1
        )
        let closedLocal = BrowserTab(page: .document("笔记/本机不在.md"))
        win.tabs = [current, kept]
        win.selectedID = current.id
        win.recentlyClosed = [closedGone, closedKept, closedLocal]
        for tab in [current, kept] { win.setThumbnail(thumbnail(of: tab), for: tab.id) }
        win.lastOpenedFolder = "iCloud:不在的文件夹"

        win.dropMissingDocuments { WorkspacePath.isICloudContainerPath($0) && !store.isFile($0) }

        let expectedCurrent = replacing(current, entries: [
            entry(.document("iCloud:随笔/在.md"), .preview),
            entry(.document("笔记/本机不在.md"), .split),
            entry(.startPage),
        ], forward: ["iCloud:随笔", "iCloud:随笔/在.md", "笔记/本机不在.md"])
        XCTAssertEqual(win.tabs, [expectedCurrent, kept], "只清文件列表里没有的云端文稿，本机的不归这里管")
        XCTAssertNil(win.tabSnapshots[current.id])
        XCTAssertNotNil(win.tabSnapshots[kept.id])
        XCTAssertEqual(win.recentlyClosed, [closedKept, closedLocal], "「最近关闭」只去掉停在没有了的云端文稿上的，里面的记录不动")
        XCTAssertEqual(win.lastOpenedFolder, WorkspaceStore.defaultWorkspaceName)
    }

    func testScrubbingPersistedICloudTabsBeforeAnyWindowExists() throws {
        let env = try makeEnvironment()
        let tab = BrowserTab(
            historyEntries: [entry(.document("笔记/本机.md"), .split), entry(.document("iCloud:随笔/甲.md"), .preview)],
            historyIndex: 1,
            pathForwardStack: ["iCloud:随笔", "笔记/本机.md"]
        )
        let closedCloud = BrowserTab(page: .document("iCloud:随笔/乙.md"))
        let closedLocal = BrowserTab(
            historyEntries: [entry(.document("iCloud:随笔/乙.md"), .split), entry(.document("笔记/本机.md"))],
            historyIndex: 1,
            pathForwardStack: ["iCloud:随笔"]
        )
        try save(SavedTabsMirror(tabs: [tab], selectedID: tab.id, recentlyClosed: [closedCloud, closedLocal]), in: env)

        WindowModel.scrubPersistedICloudTabs(in: env.defaults)

        let saved = try JSONDecoder().decode(SavedTabsMirror.self, from: try XCTUnwrap(env.defaults.data(forKey: "mdmde_openTabs_v1")))
        let expectedTab = replacing(tab, entries: [entry(.document("笔记/本机.md"), .split), entry(.startPage)], forward: ["笔记/本机.md"])
        XCTAssertEqual(saved.tabs, [expectedTab])
        XCTAssertEqual(saved.selectedID, tab.id)
        let expectedClosed = replacing(closedLocal, entries: [entry(.startPage), entry(.document("笔记/本机.md"))], forward: [])
        XCTAssertEqual(saved.recentlyClosed, [expectedClosed])

        // 旧版本存的记录里没有「最近关闭」：洗完还是没有
        try save(SavedTabsMirror(tabs: [tab], selectedID: nil, recentlyClosed: nil), in: env)
        WindowModel.scrubPersistedICloudTabs(in: env.defaults)
        let legacy = try JSONDecoder().decode(SavedTabsMirror.self, from: try XCTUnwrap(env.defaults.data(forKey: "mdmde_openTabs_v1")))
        XCTAssertEqual(legacy.tabs, [expectedTab])
        XCTAssertNil(legacy.recentlyClosed)
    }

    func testLegacyExternalCopiesMigrateTogetherAndMissingReferencesStayOnlyInFavorites() throws {
        let env = try makeEnvironment()
        let existing = "外部文稿/旧稿.md"
        let legacy = "Device:" + existing
        let missing = "Device:外部文稿/丢失.md"
        let file = env.documents.appending(path: existing)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("旧稿正文".utf8).write(to: file)
        // 上一版还保存着可以解析的单文件书签，升级时也不能重新打开工作区外的原件。
        let outside = env.documents.deletingLastPathComponent().appending(path: "丢失.md")
        try Data("外部原件".utf8).write(to: outside)
        let bookmark = try outside.bookmarkData(options: .minimalBookmark)
        let oldRecord = [missing: ["lastKnownPath": outside.path, "bookmarkData": bookmark.base64EncodedString()]]
        env.defaults.set(try JSONEncoder().encode(oldRecord), forKey: "mdmde_standaloneFileBookmarks_v1")
        let tab = BrowserTab(page: .document(legacy))
        let gone = BrowserTab(page: .document(missing))
        try save(SavedTabsMirror(tabs: [tab, gone], selectedID: tab.id, recentlyClosed: [tab, gone]), in: env)
        env.defaults.set([legacy, missing, existing], forKey: "mdmde_favorites_v1")
        env.defaults.set([legacy, missing], forKey: "mdmde_recentDocuments_v1")
        let viewport = SavedViewportSnapshot(caretOffset: 2, scrollY: 42)
        let key = "mdmde_viewportSnapshots_v1"
        env.defaults.set(try JSONEncoder().encode([legacy: viewport]), forKey: key)

        let app = launch(env, primary: true)
        XCTAssertEqual(app.win.currentDocument, existing)
        XCTAssertEqual(app.win.tabs.last?.currentPage, .startPage)
        XCTAssertEqual(app.win.recentlyClosed.compactMap(\.documentPath), [existing])
        XCTAssertEqual(app.shared.favorites, [existing, missing])
        XCTAssertEqual(app.win.favoriteStatus(of: missing), .missing)
        XCTAssertNil(app.store.url(for: missing))
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "外部原件")
        XCTAssertEqual(app.shared.recent, [existing])
        XCTAssertEqual(app.store.displayPath(of: existing), "Workspace/外部文稿/旧稿.md")
        XCTAssertTrue(app.win.canAddItems(in: "外部文稿"))
        XCTAssertNotNil(app.store.assetFolderSetting(forDocument: existing))
        let data = try XCTUnwrap(env.defaults.data(forKey: key))
        XCTAssertEqual(try JSONDecoder().decode([String: SavedViewportSnapshot].self, from: data), [existing: viewport])
        XCTAssertEqual(try Data(contentsOf: file), Data("旧稿正文".utf8))
        XCTAssertNil(env.defaults.object(forKey: "mdmde_favorites_v1"), "旧的收藏路径数组转成条目以后删掉（R1）")
        XCTAssertEqual(env.defaults.stringArray(forKey: "mdmde_recentDocuments_v1"), [existing])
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
        win.openIncomingFile(item)
        try await waitUntil { win.tabs.compactMap(\.documentPath).count == 2 || win.pendingErrorAlert != nil }
        XCTAssertNil(win.pendingErrorAlert)
        XCTAssertEqual(Set(win.tabs.compactMap(\.documentPath)), ["iCloud:交来的.md", "iCloud:残留.md"])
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
        try await waitUntil { win.currentDocument == "iCloud:交来的 2.md" }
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
        try await waitUntil { win.currentDocument == "iCloud:交来的.md" || win.pendingErrorAlert != nil }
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
                "已导入到“本地工作区/斟酌笔记”，打开的是副本，原文件未修改。",
                "已打开“本地工作区/斟酌笔记”中的现有副本，原文件未修改。",
            ]
        )

        // 再次单独打开时仍复用同一份副本并提示现有副本
        app.win.toastMessage = nil
        app.win.openIncomingFile(original)
        try await waitUntil { app.win.toastMessage != nil }
        XCTAssertEqual(app.win.currentDocument, "斟酌笔记/双击.md")
        XCTAssertEqual(app.win.toastMessage, "已打开“本地工作区/斟酌笔记”中的现有副本，原文件未修改。")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: app.store.builtInRootURL.path).filter { $0.hasPrefix("双击") },
            ["双击.md"]
        )
    }

    // MARK: - 返回和前进

    /// 侧滑和设成「返回上一个文件」的按钮走同样的步子：逐页后退、前进，到头不动；没存的字先存好再离开。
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
            var docs: [String] = []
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

    /// 没有上一页可退的，侧滑回打开它的那个标签页，顺手关掉自己（照 Safari，作者定）：没存的字先存好，
    /// 能从「最近关闭」找回来接着读。来源已经关掉的回起始页，能前进回来。按钮设成哪一种都一样。
    func testSwipingBackFromALinkedTabClosesItAndReturnsToItsOpener() async throws {
        for behavior in NavButtonBehavior.allCases {
            let app = launch(try makeEnvironment(), primary: false)
            let win = app.win
            win.navBehavior = behavior
            let source = try await app.store.createDocument(in: folder, named: "来源")
            let linked = try await app.store.createDocument(in: folder, named: "链接")
            win.openFile(source)
            let opener = win.selectedID
            win.openFile(linked, inNewTab: true)
            let session = try XCTUnwrap(win.documentSession(for: linked))
            try await waitUntil { session.isLoaded }
            session.applyExternalBatchReplacement("第一行\n第二行\n")
            let editor = session.editorController(for: win.windowID, preferences: EditorPreferences())
            editor.textView.selectedRanges = [NSRange(location: 4, length: 0)]

            XCTAssertTrue(win.canGoBackAlongTrail)
            win.goBackAlongTrail()
            try await waitUntil { win.selectedID == opener }
            XCTAssertEqual(win.tabs.map(\.id), [opener], "\(behavior.displayTitle)：链接那一页关掉了")
            XCTAssertEqual(win.recentlyClosed.first?.documentPath, linked, behavior.displayTitle)
            XCTAssertEqual(try String(contentsOf: XCTUnwrap(app.store.url(for: linked)), encoding: .utf8), "第一行\n第二行\n")

            win.reopenMostRecentlyClosedTab()
            let tab = win.selectedID
            XCTAssertEqual(win.currentDocument, linked, behavior.displayTitle)
            let reopened = try XCTUnwrap(win.documentSession(for: linked)).editorController(for: win.windowID, preferences: EditorPreferences())
            XCTAssertEqual(reopened.textView.selectedRanges.first?.location, 4, "\(behavior.displayTitle)：找回来接着读")
            win.closeTab(opener)
            try await waitUntil { win.tabs.map(\.id) == [tab] }
            win.goBackAlongTrail()
            try await waitUntil { win.currentPage == .startPage }
            XCTAssertEqual(win.tabs.map(\.id), [tab], "没有来源可回，留着自己")
            XCTAssertFalse(win.canGoBackAlongTrail, behavior.displayTitle)
            win.goForwardAlongTrail()
            XCTAssertEqual(win.currentDocument, linked, behavior.displayTitle)
        }
    }

    /// 自己还有更早的历史就先退历史，退到头才回来源。存不进、有冲突的关不掉，留在原页上问。
    func testSwipingBackKeepsATabThatCannotBeClosedYet() async throws {
        let app = launch(try makeEnvironment(), primary: false)
        let win = app.win
        var docs: [String] = []
        for name in ["来源", "链接", "又一篇"] { docs.append(try await app.store.createDocument(in: folder, named: name)) }
        win.openFile(docs[0])
        let opener = win.selectedID
        win.openFile(docs[1], inNewTab: true)
        let tab = win.selectedID
        win.openFile(docs[2])
        win.goBackAlongTrail()
        try await waitUntil { win.currentDocument == docs[1] }
        XCTAssertEqual(win.tabs.map(\.id), [opener, tab], "先退自己的历史")

        let session = try XCTUnwrap(win.documentSession(for: docs[1]))
        try await waitUntil { session.isLoaded }
        session.hasExternalConflict = true
        win.goBackAlongTrail()
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        XCTAssertEqual(win.tabs.map(\.id), [opener, tab])
        XCTAssertEqual(win.selectedID, tab)
        XCTAssertEqual(win.currentDocument, docs[1])
        XCTAssertTrue(win.recentlyClosed.isEmpty)
        win.cancelUnsavedClose()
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

        try await waitUntil(timeout: 8) { !session.hasUnsavedChanges }
        XCTAssertTrue(app.store.unsavedDocumentPaths().isEmpty, "自动保存以后不再排除")
    }

    func testSingleFileImportFollowsToolbarAndNeverMovesOriginal() async throws {
        let env = try makeEnvironment()
        let (store, shared, win) = try launchWithICloud(env)
        let cloud = try XCTUnwrap(store.iCloudDocumentsDirectoryURL)
        try FileManager.default.createDirectory(at: cloud.appending(path: folder), withIntermediateDirectories: true)
        shared.defaultCreateLocation = .iCloud
        let original = env.documents.deletingLastPathComponent().appending(path: ".稿.md")
        try Data("外部原件".utf8).write(to: original)
        win.requestImportDocument()
        let request = try XCTUnwrap(win.fileImporterRequest)
        XCTAssertFalse(request.allowsMultipleSelection)
        win.pick([original])
        XCTAssertNil(win.fileImporterRequest)
        let path = "iCloud:斟酌笔记/稿.md"
        try await waitUntil { win.currentDocument != nil || win.pendingErrorAlert != nil }
        XCTAssertEqual(win.currentDocument, path)
        XCTAssertTrue(store.isFile(path))
        XCTAssertTrue(store.workspaces(in: .device).isEmpty)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "外部原件")
    }

    /// 旧根目录路径恢复时换成现在的写法，缺失的单文件引用按找不到处理。
    func testRestoreMigratesLegacyPathsInHistoryForwardStackAndRecentlyClosed() async throws {
        let env = try makeEnvironment()
        let seed = launch(env, primary: false)
        let loose = try await seed.store.createDocument(at: .appDocumentsRoot, named: "散文稿")
        let inFolder = try await seed.store.createDocument(in: folder, named: "甲")
        XCTAssertEqual(loose, "散文稿.md")
        let legacyLoose = "斟酌（根目录）/散文稿.md"
        let legacyExternal = "Device:外部文稿/不在了.md"

        let tab = BrowserTab(
            historyEntries: [
                entry(.document(legacyLoose), .preview),
                entry(.document(legacyExternal), .split),
                entry(.document(inFolder), .split),
            ],
            historyIndex: 2,
            pathForwardStack: [legacyLoose, legacyExternal, inFolder]
        )
        let closedLoose = BrowserTab(
            historyEntries: [entry(.document(legacyExternal)), entry(.document(legacyLoose), .preview)],
            historyIndex: 1,
            pathForwardStack: [legacyExternal]
        )
        let closedGone = BrowserTab(page: .document(legacyExternal))
        try save(SavedTabsMirror(tabs: [tab], selectedID: tab.id, recentlyClosed: [closedLoose, closedGone]), in: env)

        let restored = launch(env, primary: true)
        let expectedTab = replacing(tab, entries: [entry(.document(loose), .preview), entry(.startPage), entry(.document(inFolder), .split)], forward: [loose, legacyExternal, inFolder])
        XCTAssertEqual(restored.win.tabs, [expectedTab], "记录里的路径换成现在的写法，找不到的文稿换成起始页；「前进」栈只换写法")
        let expectedClosed = replacing(closedLoose, entries: [entry(.document(legacyExternal)), entry(.document(loose), .preview)], forward: [legacyExternal])
        XCTAssertEqual(restored.win.recentlyClosed, [expectedClosed], "「最近关闭」里的记录只换写法，停在找不到的文稿上的整条去掉")
        let toast = try XCTUnwrap(restored.win.toastMessage)
        XCTAssertTrue(toast.contains("不在了.md"), toast)
    }

    /// 存进偏好的格式不能变：下面两段是 0.3.2 写出来的样子和更早只存页面、不存每页显示方式的样子。
    func testSavedTabFormatStaysReadable() throws {
        let current = """
        {"historyEntries":[{"display":"edit","page":{"startPage":{}}},{"display":"split","page":{"document":{"_0":"笔记/甲.md"}}}],\
        "historyIndex":1,"id":"11111111-2222-3333-4444-555555555555","openerID":"AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",\
        "pathForwardStack":["笔记/乙.md"]}
        """
        let tab = try JSONDecoder().decode(BrowserTab.self, from: Data(current.utf8))
        let expected = BrowserTab(
            id: try XCTUnwrap(UUID(uuidString: "11111111-2222-3333-4444-555555555555")),
            historyEntries: [entry(.startPage), entry(.document("笔记/甲.md"), .split)],
            historyIndex: 1,
            openerID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"),
            pathForwardStack: ["笔记/乙.md"]
        )
        XCTAssertEqual(tab, expected)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        XCTAssertEqual(String(decoding: try encoder.encode(expected), as: UTF8.self), current, "写出来的也还是这个样子")

        let legacy = """
        {"id":"11111111-2222-3333-4444-555555555555","historyEntries":[{"startPage":{}},{"document":{"_0":"笔记/甲.md"}}],\
        "historyIndex":1,"display":"preview"}
        """
        let migrated = try JSONDecoder().decode(BrowserTab.self, from: Data(legacy.utf8))
        XCTAssertEqual(migrated.historyEntries, [entry(.startPage), entry(.document("笔记/甲.md"), .preview)])
        XCTAssertEqual(migrated.historyIndex, 1)
        XCTAssertEqual(migrated.pathForwardStack, [])
        XCTAssertNil(migrated.openerID)

        // 什么都对不上的记录：退回一个起始页，不让整个列表读不出来
        let broken = try JSONDecoder().decode(BrowserTab.self, from: Data(#"{"historyEntries":[],"historyIndex":7}"#.utf8))
        XCTAssertEqual(broken.historyEntries, [entry(.startPage)])
        XCTAssertEqual(broken.historyIndex, 0)
    }

    // MARK: - 快速查看

    func testNonTextFileOpensInQuickLookWithoutChangingTab() async throws {
        let app = launch(try makeEnvironment(), primary: false)
        let folderURL = try XCTUnwrap(app.store.url(for: folder))
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: folderURL.appending(path: "图.png"))
        await app.store.rescanAllWorkspacesAsync()
        let image = "\(folder)/图.png"
        XCTAssertTrue(app.store.isFile(image))

        app.win.openFile(image)
        XCTAssertEqual(app.win.quickLookURL, app.store.url(for: image))
        XCTAssertEqual(app.win.currentPage, .startPage, "图片用快速查看打开，不占标签页")
        XCTAssertTrue(app.win.hasAnyModalPresented)

        // 快速查看开着的时候不再弹设置
        app.win.presentSettings()
        XCTAssertNil(app.win.activeSheet)
        app.win.dismissFirstDialog()
        app.win.presentSettings()
        XCTAssertEqual(app.win.activeSheet, .settings)
    }

    // MARK: - 新建的入口

    /// 文件面板「＋」、两个分区空着时的入口、长按菜单「在此处…」弹出的命名框：种类、目标位置、按种类和目标位置给的建议名字、
    /// 要不要提示长按「在此处…」。各个位置先放上数目不同的同名项目，建议的名字才分得出是按哪里、按哪一种算的。
    func testCreatePromptsCarryTheirDestinationSuggestedNameAndHint() async throws {
        let app = try launchWithICloud(try makeEnvironment())
        let sub = try await app.store.createFolder(in: folder, named: "子")
        _ = try await app.store.createDocument(in: sub, named: "未命名")
        _ = try await app.store.createDocument(at: .appDocumentsRoot, named: "未命名")
        _ = try await app.store.createFolder(at: .appDocumentsRoot, named: "未命名文件夹")
        _ = try await app.store.createFolder(at: .appDocumentsRoot, named: "未命名文件夹 2")
        _ = try await app.store.createDocument(at: .iCloudDocumentsRoot, named: "未命名")
        _ = try await app.store.createDocument(at: .iCloudDocumentsRoot, named: "未命名 2")

        // 文件面板「＋」：默认新建位置是本机，「斟酌笔记」在，就建在它下面；提示长按
        app.win.requestCreateFromFileTreeToolbar(.file)
        try assertCreatePrompt(in: app.win, .file, at: .builtIn(folder), named: "未命名.md", hint: true)
        app.win.requestCreateFromFileTreeToolbar(.folder)
        try assertCreatePrompt(in: app.win, .folder, at: .builtIn(folder), named: "未命名文件夹", hint: true)

        // 「本地工作区」分区空着时的入口：本机根目录
        app.win.requestCreateInLocalWorkspaceRoot(.file)
        try assertCreatePrompt(in: app.win, .file, at: .appDocumentsRoot, named: "未命名 2.md", hint: false)
        app.win.requestCreateInLocalWorkspaceRoot(.folder)
        try assertCreatePrompt(in: app.win, .folder, at: .appDocumentsRoot, named: "未命名文件夹 3", hint: false)

        // 「iCloud工作区」分区空着时的入口：iCloud 根目录
        app.win.requestCreateInICloud(.file)
        try assertCreatePrompt(in: app.win, .file, at: .iCloudDocumentsRoot, named: "未命名 3.md", hint: false)
        app.win.requestCreateInICloud(.folder)
        try assertCreatePrompt(in: app.win, .folder, at: .iCloudDocumentsRoot, named: "未命名文件夹", hint: false)

        // 长按菜单「在此处…」：建在那个文件夹里
        app.win.requestCreateDocument(in: sub)
        try assertCreatePrompt(in: app.win, .file, at: .folder(sub), named: "未命名 2.md", hint: false)
        app.win.requestCreateFolder(in: sub)
        try assertCreatePrompt(in: app.win, .folder, at: .folder(sub), named: "未命名文件夹", hint: false)

        // 没说建在哪（或者给的是空的）：建在当前文稿所在的文件夹
        let doc = try await app.store.createDocument(in: sub, named: "甲")
        app.win.openFile(doc)
        try await waitUntil { app.win.currentDocument == doc }
        app.win.requestCreateDocument()
        try assertCreatePrompt(in: app.win, .file, at: .folder(sub), named: "未命名 2.md", hint: false)
        app.win.requestCreateFolder(in: "")
        try assertCreatePrompt(in: app.win, .folder, at: .folder(sub), named: "未命名文件夹", hint: false)
    }

    /// iCloud 用不了的时候，「iCloud工作区」分区的入口不弹命名框；文件面板「＋」就算默认新建位置选的是 iCloud，也回落到本机。
    func testICloudCreatePromptNeedsAnAvailableContainer() async throws {
        let app = launch(try makeEnvironment(), primary: false)
        XCTAssertFalse(app.store.isICloudContainerAvailable)
        app.win.requestCreateInICloud(.file)
        app.win.requestCreateInICloud(.folder)
        XCTAssertNil(app.win.createItemRequest)

        app.win.defaultCreateLocation = .iCloud
        app.win.requestCreateFromFileTreeToolbar(.file)
        try assertCreatePrompt(in: app.win, .file, at: .builtIn(folder), named: "未命名.md", hint: true)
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
        app.win.setLocationSectionExpanded(.workspace, false)
        app.win.setLocationSectionExpanded(.iCloud, false)

        app.win.moveToICloudRoot(paths: [doc])
        let docInICloud = WorkspacePath.iCloudLogicalRoot(forFolderName: "甲.md")
        try await waitUntil { app.win.currentDocument == docInICloud }
        XCTAssertTrue(app.store.isFile(docInICloud))
        XCTAssertTrue(app.win.isLocationSectionExpanded(.iCloud))
        XCTAssertFalse(app.win.isLocationSectionExpanded(.workspace))
        XCTAssertEqual(app.win.revealTarget, docInICloud)

        app.win.moveToICloudRoot(paths: [toICloud])
        let folderInICloud = WorkspacePath.iCloudLogicalRoot(forFolderName: "资料")
        try await waitUntil { app.win.revealTarget == folderInICloud }
        XCTAssertTrue(app.store.isFolder(folderInICloud))
        XCTAssertTrue(app.win.expanded.contains(folderInICloud))

        app.win.setLocationSectionExpanded(.iCloud, false)
        app.win.moveToLocalRoot(paths: [docInICloud])
        try await waitUntil { app.win.currentDocument == "甲.md" }
        XCTAssertTrue(app.win.isLocationSectionExpanded(.workspace))
        XCTAssertFalse(app.win.isLocationSectionExpanded(.iCloud))
        XCTAssertEqual(app.win.revealTarget, "甲.md")

        app.win.moveToLocalRoot(paths: [toLocal])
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
        app.win.setLocationSectionExpanded(.workspace, false)
        app.win.setLocationSectionExpanded(.iCloud, false)
        // 乙在磁盘上没了、文件列表还记着（还没重新扫描）：挪到它时出错，这时甲已经挪过去了
        try FileManager.default.removeItem(at: XCTUnwrap(app.store.url(for: docB)))

        app.win.moveToICloudRoot(paths: [docA, docB])
        try await waitUntil { app.win.pendingErrorAlert != nil }
        let docInICloud = WorkspacePath.iCloudLogicalRoot(forFolderName: "甲.md")
        XCTAssertEqual(app.win.pendingErrorAlert?.title, "移动失败")
        XCTAssertEqual(app.win.currentDocument, docInICloud)
        XCTAssertTrue(app.win.isLocationSectionExpanded(.iCloud))
        XCTAssertFalse(app.win.isLocationSectionExpanded(.workspace))
        XCTAssertEqual(app.win.revealTarget, docInICloud)

        // 挪回本机根目录，同样挪了一半
        app.win.pendingErrorAlert = nil
        app.win.setLocationSectionExpanded(.iCloud, false)
        let docC = try await app.store.createDocument(at: .iCloudDocumentsRoot, named: "丙")
        try FileManager.default.removeItem(at: XCTUnwrap(app.store.url(for: docC)))
        app.win.moveToLocalRoot(paths: [docInICloud, docC])
        try await waitUntil { app.win.pendingErrorAlert != nil }
        XCTAssertEqual(app.win.pendingErrorAlert?.title, "移动失败")
        XCTAssertEqual(app.win.currentDocument, "甲.md")
        XCTAssertTrue(app.win.isLocationSectionExpanded(.workspace))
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
        editorA.onOpenLink?("不存在.md", false)
        let missing = try XCTUnwrap(winA.pendingMissingLocalLink)
        XCTAssertEqual(missing.rawLink, "不存在.md")
        XCTAssertEqual(missing.suggestedPath, "\(folder)/不存在.md")
        XCTAssertFalse(missing.openInNewTab, "设置里默认开新标签页，这里按链接自己说的")
        XCTAssertNil(winB.pendingMissingLocalLink)

        // 保存失败不弹框，几个窗口都看得到横幅
        _ = session.editorController(for: winB.windowID, preferences: EditorPreferences())
        session.applyExternalBatchReplacement("没存进的字\n")
        session.document.onSaveRefused?()
        let failure = try XCTUnwrap(app.shared.currentNotice)
        XCTAssertEqual(failure.subject, .saveFailed(session.id))
        XCTAssertEqual(failure.notice.title, "保存失败")
        XCTAssertEqual(failure.notice.message, try XCTUnwrap(session.lastSaveError))
        XCTAssertEqual(failure.notice.document, doc)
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
        winC.openBlockingDocument(doc, sessionID: session.id)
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

    private let folder = WorkspaceStore.defaultWorkspaceName

    private struct Environment {
        let documents: URL
        let defaults: UserDefaults
    }

    /// 和 `WindowModel` 存标签页用的格式一样（那个类型是私有的）。
    private struct SavedTabsMirror: Codable {
        let tabs: [BrowserTab]
        let selectedID: UUID?
        let recentlyClosed: [BrowserTab]?
    }

    private func thumbnail(of tab: BrowserTab) -> TabThumbnail { TabThumbnail(image: UIImage(), page: tab.currentPage) }

    private func entry(_ page: TabPage, _ display: DocDisplay = .edit) -> TabHistoryEntry {
        TabHistoryEntry(page: page, display: display)
    }

    /// 还是那个标签页（标识、当前位置、来源标签页不变），换一份前进后退记录；`forward` 不给就是「前进」栈也不变。
    private func replacing(_ tab: BrowserTab, entries: [TabHistoryEntry], forward: [String]? = nil) -> BrowserTab {
        BrowserTab(
            id: tab.id,
            historyEntries: entries,
            historyIndex: tab.historyIndex,
            openerID: tab.openerID,
            pathForwardStack: forward ?? tab.pathForwardStack
        )
    }

    private func makeEnvironment() throws -> Environment {
        let suite = "mdmde.windowModel.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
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
        at destination: CreateItemDestination,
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
        env.defaults.set(try JSONEncoder().encode(payload), forKey: "mdmde_openTabs_v1")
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
