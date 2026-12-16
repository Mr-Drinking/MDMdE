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
        XCTAssertEqual(UIPasteboard.general.url, app.store.transferURL(for: doc), "同时按系统的习惯把文件地址放进系统剪贴板")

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
        app.win.confirmDelete(PendingDeleteRequest(paths: [renamed], isPermanentFallback: true))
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
        app.win.tabSnapshots[tab.id] = UIImage()

        app.shared.broadcastPathRewrite(from: "笔记/旧", to: "归档/新")

        let expected = replacing(tab, entries: [
            entry(.startPage),
            entry(.document("归档/新/甲.md"), .preview),
            entry(.document("笔记/别的.md"), .split),
            entry(.document("归档/新/乙.md"), .split),
        ], forward: ["归档/新/丙.md", "归档/新", "笔记/别的.md"])
        XCTAssertEqual(app.win.tabs, [expected, sibling], "标识、当前位置、显示方式、来源标签页都不变，名字只是以「旧」开头的不动")
        XCTAssertEqual(app.win.currentDocument, "归档/新/乙.md")
        XCTAssertNotNil(app.win.tabSnapshots[tab.id], "改名不换页面，截图留着")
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
        app.win.tabSnapshots = [current.id: UIImage(), background.id: UIImage()]

        app.shared.broadcastDeletedPrefix("笔记/旧")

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
        app.win.tabSnapshots = [current.id: UIImage(), local.id: UIImage()]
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
        win.tabSnapshots = [current.id: UIImage(), kept.id: UIImage()]
        win.lastOpenedFolder = "iCloud:不在的文件夹"

        win.pruneStaleICloudTabs()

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

    /// 旧版本存下的路径（「外部文稿」没有 `Device:` 前缀、根目录的文稿挂在「斟酌（根目录）」下面）恢复时换成现在的写法。
    func testRestoreMigratesLegacyPathsInHistoryForwardStackAndRecentlyClosed() async throws {
        let env = try makeEnvironment()
        let seed = launch(env, primary: false)
        let loose = try await seed.store.createDocument(at: .appDocumentsRoot, named: "散文稿")
        let inFolder = try await seed.store.createDocument(in: folder, named: "甲")
        XCTAssertEqual(loose, "散文稿.md")
        let legacyLoose = "斟酌（根目录）/散文稿.md"
        let legacyExternal = "\(WorkspaceStore.standaloneFolderName)/不在了.md"
        let migratedExternal = "\(WorkspaceStore.standaloneWorkspaceName)/不在了.md"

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
        let expectedTab = replacing(tab, entries: [entry(.document(loose), .preview), entry(.startPage), entry(.document(inFolder), .split)], forward: [loose, migratedExternal, inFolder])
        XCTAssertEqual(restored.win.tabs, [expectedTab], "记录里的路径换成现在的写法，找不到的文稿换成起始页；「前进」栈只换写法")
        let expectedClosed = replacing(closedLoose, entries: [entry(.document(migratedExternal)), entry(.document(loose), .preview)], forward: [migratedExternal])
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
        app.win.quickLookURL = nil
        app.win.presentSettings()
        XCTAssertEqual(app.win.activeSheet, .settings)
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
