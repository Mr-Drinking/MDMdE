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
    private struct SavedTabsMirror: Encodable {
        let tabs: [BrowserTab]
        let selectedID: UUID?
        let recentlyClosed: [BrowserTab]?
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
