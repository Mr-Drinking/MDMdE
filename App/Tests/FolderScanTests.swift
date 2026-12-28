// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 各处各扫各的：一个外部文件夹的提供器一直不回应，别处照常；启动时不等外部文件夹，扫到以前先照上次的样子列着，
/// 标签页、收藏、最近项目、备份都等着它，不当成没有了。先后本身的规则在包里的 `ScanSchedulerTests`。
/// 「不回应」用列不出目录、又有别的程序占着写来模拟。
@MainActor
final class FolderScanTests: XCTestCase {
    // MARK: - 一处卡住，别处照常

    /// 「网盘」卡着，别处的新建、改名、复制、拷贝、移动、删除、导入、打开和移除别的文件夹、回前台刷新，都做得完。
    func testOneStuckFolderDoesNotHoldTheOthers() async throws {
        let env = try makeFolderEnvironment()
        let (store, window) = makeApp(env)
        let drive = try makeFolder(env, "外面/网盘", ["盘.md": "# 盘\n"])
        let other = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"]), later = try makeFolder(env, "外面/后来的", ["后.md": ""])
        let loose = try makeFolder(env, "别处", ["外来.md": "# 外来\n"]).appending(path: "外来.md")
        for folder in [drive, other] { _ = try await store.mountExternalFolder(url: folder) }
        let stuck = try await StuckFolder(drive)
        let folder: WorkspacePath = "External://资料"
        try await finishes("新建文稿") { _ = try await store.createDocument(at: .appDocumentsRoot, named: "新稿") }
        try await finishes("新建文件夹") { _ = try await store.createFolder(at: .folder(folder), named: "夹") }
        try await finishes("改名") { _ = try await store.rename(path: "\(folder)/稿.md", to: "改名.md") }
        try await finishes("复制") { _ = try await store.duplicate(path: "\(folder)/改名.md") }
        try await finishes("拷贝") { _ = try await store.copy(paths: ["新稿.md"], toFolder: folder, conflictPolicy: .ask) }
        try await finishes("移动") { _ = try await store.move(paths: ["\(folder)/新稿.md"], toFolder: "\(folder)/夹") }
        try await finishes("删除") { _ = try await store.trashOrDelete(paths: ["\(folder)/改名副本.md"]) }
        try await finishes("打开外来的文稿") { _ = try await store.receiveIncomingFile(url: loose) }
        try await finishes("打开别的文件夹") { _ = try await store.mountExternalFolder(url: later) }
        XCTAssertEqual(Set(store.files.filter { $0.isDescendant(of: folder) }), ["\(folder)/改名.md", "\(folder)/夹/新稿.md"])
        window.removeWorkspace(at: "External://后来的")
        try await waitUntil { names(store) == ["External://网盘", folder] }
        // 回前台：别处的变化看得到
        try Data().write(to: other.appending(path: "外面放的.md"))
        window.handleSceneDidBecomeActive()
        try await waitUntil { store.isFile("\(folder)/外面放的.md") }
        XCTAssertTrue(store.isFile("External://网盘/盘.md"), "卡住的那个停在原来的样子")

        stuck.release()
        try Data().write(to: drive.appending(path: "盘里新的.md"))
        await store.rescanAllWorkspacesAsync()
        XCTAssertTrue(store.isFile("External://网盘/盘里新的.md"))
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 卡着的文件夹移除得掉；替它重新选另一个文件夹，不用等它回来。它回来得再晚，也不会又冒出来、换回去。
    func testStuckFolderCanBeRemovedOrReplaced() async throws {
        for replaces in [false, true] {
            let env = try makeFolderEnvironment()
            let store = makeStore(env)
            let drive = try makeFolder(env, "外面/网盘", ["盘.md": ""]), other = try makeFolder(env, "外面/资料", ["稿.md": ""])
            let id = try await store.mountExternalFolder(url: drive).id
            let stuck = try await StuckFolder(drive)
            let waiting = Task { await store.rescanAllWorkspacesAsync() }
            await Task.yield()
            if replaces {
                try await finishes("换一个文件夹") {
                    let record = try await store.mountExternalFolder(url: other, replacingWorkspaceID: id)
                    XCTAssertEqual(record.id, id)
                }
            } else {
                XCTAssertTrue(store.unmountExternalWorkspace(id))
            }
            try await finishes("原来等着的") { await waiting.value }
            let expected: [WorkspacePath] = replaces ? ["External://资料"] : []
            XCTAssertEqual(names(store), expected)
            stuck.release()
            await store.rescanAllWorkspacesAsync()
            try await waitUntil { env.ledger.activeFolders == (replaces ? ["资料": 1] : [:]) }
            XCTAssertEqual(names(store), expected)
            XCTAssertEqual(store.files.filter(\.isExternal), replaces ? ["External://资料/稿.md"] : [])
            XCTAssertEqual(env.ledger.violations, [])
        }
    }

    /// 里面有一篇还停在打开上，或者开着、回前台时的核对正停在提供器上：照样移除得掉。
    func testFolderIsRemovedWhileItsDocumentIsStuck() async throws {
        for isOpen in [false, true] {
            let env = try makeFolderEnvironment()
            let (store, window) = makeApp(env)
            let drive = try makeFolder(env, "外面/网盘", ["盘.md": "# 盘\n"])
            try await pick(drive, in: window)
            var lock = isOpen ? nil : try await holdCopyDirectory(drive)
            window.openFile("External://网盘/盘.md")
            let session = try XCTUnwrap(window.documentSession(for: "External://网盘/盘.md"))
            if isOpen {
                try await waitUntil { session.isLoaded }
                lock = try await holdDocument(session)
                session.scheduleExternalModificationCheck(force: true)
            }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(session.isLoaded, isOpen)
            window.removeWorkspace(at: "External://网盘")
            try await waitUntil { names(store).isEmpty }
            XCTAssertNil(window.pendingErrorAlert)
            XCTAssertTrue(session.isClosed)
            lock?.signal()
            try await waitUntil { session.document.isOriginalClosed }
            XCTAssertEqual(env.ledger.violations, [])
        }
    }

    /// iCloud 容器卡着时，断开、换容器都不等它；它回来以后也不套上。
    func testStuckICloudContainerCanBeLeft() async throws {
        let env = try makeFolderEnvironment()
        let cloud = try makeFolder(env, "云", ["云稿.md": ""]), next = try makeFolder(env, "新云", ["新云稿.md": ""])
        let store = makeStore(env, iCloud: cloud)
        XCTAssertTrue(store.isFile("iCloud://云稿.md"))
        let stuck = try await StuckFolder(cloud)
        let waiting = Task { await store.rescanAllWorkspacesAsync() }
        await Task.yield()
        try await finishes("断开") { await store.updateICloudState(.unavailable(.notSignedIn)) }
        try await finishes("原来等着的") { await waiting.value }
        XCTAssertFalse(store.isFile("iCloud://云稿.md"))
        try await finishes("接上新的") { await store.updateICloudState(.available(documentsURL: next)) }
        XCTAssertTrue(store.isFile("iCloud://新云稿.md"))
        stuck.release()
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(store.files.filter(\.isInICloud), ["iCloud://新云稿.md"])
    }

    /// 什么都没变的扫描不换列表和索引，界面不用重画。
    func testScanWithoutChangesLeavesTheIndexAlone() async throws {
        let env = try makeFolderEnvironment()
        let store = makeStore(env)
        let folder = try makeFolder(env, "外面/资料", ["稿.md": ""])
        _ = try await store.mountExternalFolder(url: folder)
        await store.rescanAllWorkspacesAsync()
        let revision = store.indexRevision
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(store.indexRevision, revision)
        try Data().write(to: folder.appending(path: "新.md"))
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(store.indexRevision, revision + 1)
        XCTAssertTrue(store.isFile("External://资料/新.md"))
    }

    // MARK: - 启动

    /// 上次挂着两个，「网盘」这次卡着。启动不等：两个都照上次的样子列着，里面开着的标签页、收藏、最近项目都在，收藏不灰；
    /// 「资料」扫到了就能用，「网盘」回应了，等着的那一页接着打开。
    func testLaunchDoesNotWaitForAStuckFolder() async throws {
        let env = try makeFolderEnvironment()
        let drive = try makeFolder(env, "外面/网盘", ["盘.md": "# 盘\n"]), other = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"])
        do {
            let (_, window) = makeApp(env, isPrimary: true)
            for folder in [drive, other] { try await pick(folder, in: window) }
            for path in ["External://资料/稿.md", "External://网盘/盘.md"] as [WorkspacePath] {
                window.openFile(path, inNewTab: true)
                window.toggleFavorite(path)
            }
            window.handleSceneDidEnterBackground()
        }
        try await waitUntil { env.ledger.activeFolders.isEmpty }
        let stuck = try await StuckFolder(drive)
        let start = ContinuousClock.now
        let (store, window) = makeApp(env, isPrimary: true)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500), "启动被一个文件夹卡住")
        XCTAssertEqual(names(store), ["External://网盘", "External://资料"])
        XCTAssertTrue(store.workspaces.filter(\.isExternalBookmark).allSatisfy { $0.externalStage == .waiting })
        func check(_ when: String) {
            let expected: Set<WorkspacePath> = ["External://资料/稿.md", "External://网盘/盘.md"]
            XCTAssertEqual(Set(window.tabs.compactMap(\.documentPath)), expected, when)
            XCTAssertEqual(Set(window.favorites), expected, when)
            XCTAssertEqual(Set(window.recent.filter(\.isExternal)), expected, when)
            XCTAssertFalse(window.favorites.contains { window.favoriteStatus(of: $0).isDimmed }, "\(when)：先闪一下灰")
            XCTAssertNil(window.toastMessage, when)
        }
        check("刚启动")
        try await waitUntil { store.isFile("External://资料/稿.md") }
        check("资料扫到了")
        XCTAssertNotNil(window.documentSession(for: "External://资料/稿.md"))
        XCTAssertNil(window.documentSession(for: "External://网盘/盘.md"))
        XCTAssertEqual(store.stage(ofPath: "External://网盘/盘.md"), .waiting)
        stuck.release()
        try await waitUntil { store.isFile("External://网盘/盘.md") }
        check("网盘扫到了")
        let session = try XCTUnwrap(window.documentSession(for: "External://网盘/盘.md"))
        try await waitUntil { session.isLoaded }
        XCTAssertEqual(session.currentText, "# 盘\n")
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 记着的名字是旧写法，认不出：提供器又正好不回应，照挂载表里的名字列着，移除得掉。没记过的扫到了才列。
    func testFolderWithAnUnknownSavedNameIsStillListed() async throws {
        let env = try makeFolderEnvironment()
        let drive = try makeFolder(env, "外面/网盘", ["盘.md": ""]), other = try makeFolder(env, "外面/资料", ["稿.md": ""])
        let ids = [UUID(), UUID(), UUID()]
        let rows = try zip(ids, [("网盘", drive), ("网盘", other), ("没记过", drive)]).map { id, row in
            ["id": id.uuidString, "displayName": row.0, "bookmarkData": try env.ledger.system.makeBookmark(row.1).base64EncodedString()]
        }
        env.defaults.set(try JSONSerialization.data(withJSONObject: rows), forKey: "mdmde_mountedFolderBookmarks_v1")
        env.defaults.set([ids[0].uuidString: "External:网盘", ids[1].uuidString: "External:网盘 2"], forKey: "mdmde_followedExternalNames_v1")
        let stuck = try await StuckFolder(drive)
        let (store, window) = makeApp(env, isPrimary: true)
        XCTAssertEqual(names(store), ["External://网盘", "External://网盘 2"])
        XCTAssertEqual(store.workspace(at: "External://网盘")?.externalStage, .waiting)
        try await waitUntil { store.isFile("External://网盘 2/稿.md") }
        window.removeWorkspace(at: "External://网盘")
        try await waitUntil { store.workspace(at: "External://网盘 2") == nil }
        XCTAssertEqual(names(store), ["External://网盘"], "后面的同名文件夹顶上来")
        XCTAssertTrue(store.isFile("External://网盘/稿.md"))
        stuck.release()
        try await waitUntil { names(store).count == 2 }
        XCTAssertEqual(names(store), ["External://网盘", "External://没记过"])
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 上次开着的文稿这期间在外面删了：扫到以后换成起始页，说一声，最近项目、最近关闭里也去掉；还在的那篇不动。
    func testDocumentsThatAreGoneAreDroppedOnceTheirFolderIsScanned() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["在.md": "", "没了.md": "", "关了.md": ""])
        do {
            let (_, window) = makeApp(env, isPrimary: true)
            try await pick(folder, in: window)
            for name in ["在.md", "没了.md", "关了.md"] { window.openFile("External://资料/\(name)", inNewTab: true) }
            window.closeTab(window.selectedID)
            try await waitUntil { window.recentlyClosed.count == 1 }
            window.handleSceneDidEnterBackground()
        }
        try await waitUntil { env.ledger.activeFolders.isEmpty }
        for name in ["没了.md", "关了.md"] { try FileManager.default.removeItem(at: folder.appending(path: name)) }
        let (store, window) = makeApp(env, isPrimary: true)
        XCTAssertTrue(window.tabs.contains { $0.documentPath == "External://资料/没了.md" }, "还没扫到，不知道在不在")
        XCTAssertEqual(window.recentlyClosed.count, 1)
        try await waitUntil { store.isFile("External://资料/在.md") }
        XCTAssertEqual(window.tabs.compactMap(\.documentPath), ["External://资料/在.md"])
        XCTAssertEqual(window.recent.filter(\.isExternal), ["External://资料/在.md"])
        XCTAssertEqual(window.recentlyClosed, [])
        XCTAssertEqual(window.toastMessage, "找不到上次打开的“没了.md”，可能已被移动或删除")
    }

    /// 外部文件夹里有没存的字，重开 App：等它扫到再接回来，原件好好的，接着能写、能存，不说「原文件不可用」。
    func testUnsavedTextWaitsForItsFolderAfterLaunch() async throws {
        let env = try makeFolderEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"])
        do {
            let (_, window) = makeApp(env, isPrimary: true)
            try await pick(folder, in: window)
            window.openFile("External://资料/稿.md")
            let session = try XCTUnwrap(window.documentSession(for: "External://资料/稿.md"))
            try await waitUntil { session.isLoaded }
            session.applyExternalBatchReplacement("没存的字")
            _ = await session.backUpNow()?.value
            window.saveTabs()
        }
        try await waitUntil { env.ledger.activeFolders.isEmpty }
        let stuck = try await StuckFolder(folder)
        let (_, window) = makeApp(env, isPrimary: true)
        try await waitUntil { !window.shared.scanningBackups }
        XCTAssertTrue(window.shared.waitingForBackup(of: "External://资料/稿.md"))
        XCTAssertNil(window.documentSession(for: "External://资料/稿.md"), "先不按没改过的打开")
        stuck.release()
        try await waitUntil { window.documentSession(for: "External://资料/稿.md")?.isLoaded == true }
        let session = try XCTUnwrap(window.documentSession(for: "External://资料/稿.md"))
        XCTAssertEqual(session.currentText, "没存的字")
        XCTAssertFalse(session.isDetached)
        try await waitUntil { session.canEdit }
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: folder.appending(path: "稿.md"), encoding: .utf8), "没存的字\n")
    }

    /// 从「文件」里点开一篇把斟酌带起来：它在挂着的文件夹里，等那个文件夹扫到，原地打开，不另存一份；
    /// 不在的，别的文件夹卡着也马上拷进来。
    func testFileThatOpensTheAppFindsItsFolder() async throws {
        let env = try makeFolderEnvironment()
        let drive = try makeFolder(env, "外面/网盘", ["盘.md": ""]), folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"])
        let loose = try makeFolder(env, "别处", ["外来.md": "# 外来\n"]).appending(path: "外来.md")
        do {
            let store = makeStore(env)
            for folder in [drive, folder] { _ = try await store.mountExternalFolder(url: folder) }
        }
        try await waitUntil { env.ledger.activeFolders.isEmpty }
        let stuck = try await StuckFolder(drive)
        let store = makeStore(env)
        try await finishes("原地打开") {
            let path = try await store.receiveIncomingFile(url: folder.appending(path: "稿.md"))
            XCTAssertEqual(path, "External://资料/稿.md")
        }
        try await finishes("拷进来") {
            let path = try await store.receiveIncomingFile(url: loose)
            XCTAssertEqual(path, "斟酌笔记/外来.md")
        }
        stuck.release()
    }

    // MARK: - 名字

    /// 重选改了名的「资料」时，书签和新名字先存下了，扫描完才改收藏。中间 App 被关掉：重开以后收藏跟到「资料新」，
    /// 不指到顶上来的那个「资料」。
    func testKilledWhileScanningDoesNotHandReferencesToTheOther() async throws {
        let env = try makeFolderEnvironment()
        let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
        let (store, window) = makeApp(env)
        for folder in [one, two] { try await pick(folder, in: window) }
        for path in ["External://资料/稿.md", "External://资料 2/稿.md"] as [WorkspacePath] { window.toggleFavorite(path) }
        let renamed = env.root.appending(path: "一/资料新", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: one, to: renamed)
        let stuck = try await StuckFolder(renamed)
        window.mountFolder(url: renamed, replacingWorkspaceID: nil)
        try await waitUntil { env.savedNames.first == "资料新" }
        XCTAssertEqual(names(store), ["External://资料", "External://资料 2"], "还在扫描")
        // 换上新名字的前一刻，存在偏好里的样子，当作 App 就停在这里
        let copy = MemoryDefaults(copying: env.defaults)
        stuck.release()

        let (next, later) = makeApp(env, defaults: copy)
        XCTAssertEqual(names(next), ["External://资料", "External://资料 2"], "先照上次的名字列着")
        await next.rescanAllWorkspacesAsync()
        XCTAssertEqual(names(next), ["External://资料新", "External://资料"])
        XCTAssertEqual(Set(later.favorites), ["External://资料新/稿.md", "External://资料/稿.md"])
        XCTAssertEqual(next.url(for: "External://资料新/稿.md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }, "# 一\n")
    }

    /// 在「资料」里新建、改名、移动、复制、删除，磁盘上做完了，扫描卡在里面的一个子文件夹上。这时「资料」在外面改了名，
    /// 用户重新选了它，前面那一笔跟着放行。标签页、收藏要改在「资料新」里；顶上来叫「资料」的另一个文件夹，它的收藏不动。
    func testFolderTakesANewNameWhileAnOperationWaits() async throws {
        let operations: [(String, @MainActor (WindowModel) -> Void, String, String)] = [
            ("新建", { $0.createDocument(at: .folder("External://资料"), named: "新") }, "新.md", "稿.md"),
            ("改名", { $0.rename(path: "External://资料/稿.md", to: "改名.md") }, "改名.md", "改名.md"),
            ("移动", { $0.move(paths: ["External://资料/稿.md"], toFolder: "External://资料/夹") }, "夹/稿.md", "夹/稿.md"),
            ("复制", { $0.duplicate(path: "External://资料/稿.md") }, "稿副本.md", "稿.md"),
            ("删除", {
                $0.requestDelete(["External://资料/稿.md"])
                $0.confirmDelete($0.pendingDeleteRequest!)
            }, "", ""),
        ]
        for (name, run, onDisk, favorite) in operations {
            let env = try makeFolderEnvironment()
            let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
            for sub in ["夹", "卡"] { _ = try makeFolder(env, "一/资料/\(sub)", [:]) }
            let (store, window) = makeApp(env)
            for folder in [one, two] { try await pick(folder, in: window) }
            for path in ["External://资料/稿.md", "External://资料 2/稿.md"] as [WorkspacePath] { window.toggleFavorite(path) }
            let stuck = try await StuckFolder(one.appending(path: "卡"))
            window.revealTarget = nil
            run(window)
            let fm = FileManager.default
            try await waitUntil {
                onDisk.isEmpty ? !fm.fileExists(atPath: one.appending(path: "稿.md").path) : fm.fileExists(atPath: one.appending(path: onDisk).path)
            }
            let renamed = env.root.appending(path: "一/资料新", directoryHint: .isDirectory)
            try fm.moveItem(at: one, to: renamed)
            let other = WindowModel(shared: window.shared, isPrimaryWindow: false)
            other.mountFolder(url: renamed, replacingWorkspaceID: nil)
            try await waitUntil { names(store) == ["External://资料新", "External://资料"] }
            stuck.release()
            try await waitUntil { !window.sessions.isBusy("External://资料/稿.md") && !window.sessions.isBusy("External://资料新/稿.md") }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertNil(window.pendingErrorAlert, "\(name)：\(window.pendingErrorAlert?.message ?? "")")
            XCTAssertEqual(
                Set(window.favorites), Set((favorite.isEmpty ? [] : ["External://资料新/\(favorite)"]) + ["External://资料/稿.md"]), name
            )
            if ["新建", "复制"].contains(name) { XCTAssertEqual(window.revealTarget ?? window.currentDocument, "External://资料新/\(onDisk)", name) }
        }
    }

    /// 新建的命名框、导入的选择器、「找不到文稿」的提示开着的时候，前面的「资料」在另一个窗口移除了，「资料 2」顶上来叫「资料」。
    /// 回答以后还是建在、拷进原来看中的那个文件夹；看中的是移除了的那个，报错，不建到顶了名字的那个里。
    func testOpenRequestsStayWithTheFolderTheyWereAbout() async throws {
        for isAboutTheRemovedOne in [false, true] {
            let env = try makeFolderEnvironment()
            let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
            let source = try makeFolder(env, "别处", ["外来.md": "# 外来\n"]).appending(path: "外来.md")
            let (store, window) = makeApp(env)
            for folder in [one, two] { try await pick(folder, in: window) }
            let target: WorkspacePath = isAboutTheRemovedOne ? "External://资料" : "External://资料 2"
            window.requestCreateDocument(in: target)
            let creating = try XCTUnwrap(window.createItemRequest)
            window.requestImportFiles(into: .folder(target))
            let importing = try XCTUnwrap(window.fileImporterRequest)
            window.openMarkdownLink("链接的.md", fromDocument: "\(target)/稿.md")
            await window.linkLookup?.value
            let missing = try XCTUnwrap(window.pendingMissingLocalLink)
            WindowModel(shared: window.shared, isPrimaryWindow: false).removeWorkspace(at: "External://资料")
            try await waitUntil { names(store) == ["External://资料"] }

            var problems: [String] = []
            func answer(_ step: () -> Void, until path: WorkspacePath) async throws {
                step()
                try await waitUntil { store.isFile(path) || window.pendingErrorAlert != nil || window.toastMessage != nil }
                if let alert = window.pendingErrorAlert { problems.append(alert.title) } else if let toast = window.toastMessage { problems.append(toast) }
                window.pendingErrorAlert = nil
                window.toastMessage = nil
            }
            try await answer({ window.confirmCreateItem(creating, inputName: "新建的") }, until: "External://资料/新建的.md")
            try await answer({ window.handlePicked([source], for: importing) }, until: "External://资料/外来.md")
            try await answer({ window.confirmMissingLink(missing) }, until: "External://资料/链接的.md")
            let inTwo = Set(try FileManager.default.contentsOfDirectory(atPath: two.path))
            if isAboutTheRemovedOne {
                XCTAssertEqual(problems, ["新建文稿失败", "导入失败", "找不到“链接的.md”，可能已被移动或删除"])
                XCTAssertEqual(inTwo, ["稿.md"], "建到了顶上来的那个里")
            } else {
                XCTAssertEqual(problems, [])
                XCTAssertEqual(inTwo, ["稿.md", "新建的.md", "外来.md", "链接的.md"])
            }
        }
    }

    /// 读不出的文稿、列不出的文件夹，搜索要说没有查，找到、没找到都说；都读得出了就不说。
    func testSearchSaysWhatItCouldNotRead() async throws {
        let env = try makeFolderEnvironment(), fm = FileManager.default
        let folder = try makeFolder(env, "一/资料", ["稿.md": "苹果\n", "读不出.md": "苹果\n"])
        let locked = try makeFolder(env, "一/资料/锁着的", ["里面.md": "苹果\n"]), unreadable = folder.appending(path: "读不出.md")
        func setLocked(_ isLocked: Bool) throws {
            try fm.setAttributes([.posixPermissions: isLocked ? 0 : 0o644], ofItemAtPath: unreadable.path)
            try fm.setAttributes([.posixPermissions: isLocked ? 0 : 0o755], ofItemAtPath: locked.path)
        }
        try setLocked(true)
        defer { try? setLocked(false) }
        let (store, window) = makeApp(env)
        try await pick(folder, in: window)
        // 这个环境没有接iCloud的服务，一直算冻结着。iCloud那一句在`ICloudFreezeIntegrationTests`里测
        func gaps() -> [String] { window.textSearchGaps.filter { !$0.hasPrefix("iCloud") } }
        for (word, found) in [("苹果", 1), ("没有这个词", 0)] {
            window.updateTextSearchQuery(word)
            XCTAssertEqual(window.textSearchGaps, [], "还在查，数不全，先不说")
            try await waitUntil { !window.isSearchingText }
            XCTAssertEqual(window.searchHits.count, found)
            XCTAssertEqual(gaps(), ["有1篇尚未下载或无法读取，没有查找。", "有的文件夹无法读取，里面的文稿没有查找。"])
        }
        try setLocked(false)
        await store.rescanAllWorkspacesAsync()
        window.updateTextSearchQuery("苹果")
        try await waitUntil { !window.isSearchingText }
        XCTAssertEqual(window.searchHits.count, 3)
        XCTAssertEqual(gaps(), [])
    }

    /// 搜索结果开着，前面的「资料」移除了：它的结果拿掉，顶上来的那个的结果跟着改名，点开的是自己那一篇。
    func testSearchResultsFollowTheirFolder() async throws {
        let env = try makeFolderEnvironment()
        let one = try makeFolder(env, "一/资料", ["稿.md": "苹果一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "苹果二\n"])
        let (store, window) = makeApp(env)
        for folder in [one, two] { try await pick(folder, in: window) }
        window.updateTextSearchQuery("苹果")
        try await waitUntil { !window.isSearchingText }
        XCTAssertEqual(Set(window.searchHits.map(\.first.excerpt.text)), ["苹果一", "苹果二"])
        window.removeWorkspace(at: "External://资料")
        try await waitUntil { names(store) == ["External://资料"] }
        XCTAssertEqual(window.searchHits.map(\.first.excerpt.text), ["苹果二"])
        XCTAssertEqual(window.searchHits.map(\.path), ["External://资料/稿.md"])
        window.openFile(try XCTUnwrap(window.searchHits.first).path)
        let session = try XCTUnwrap(window.documentSession(for: "External://资料/稿.md"))
        try await waitUntil { session.isLoaded }
        XCTAssertEqual(session.currentText, "苹果二\n")
    }

    /// 旧版里挂着的文件夹改了名再选一次，存下来的会有两行指着它，列表只显示一行。移除它，两行一起没有。
    func testRemovingAFolderSavedTwiceRemovesIt() async throws {
        let env = try makeFolderEnvironment()
        let target = try makeFolder(env, "外面/资料", ["稿.md": ""]), other = try makeFolder(env, "外面/别处", ["别.md": ""])
        let rows = try [("资料", target), ("别处", other), ("资料新", target)].map { name, folder in
            ["id": UUID().uuidString, "displayName": name, "bookmarkData": try env.ledger.system.makeBookmark(folder).base64EncodedString()]
        }
        env.defaults.set(try JSONSerialization.data(withJSONObject: rows), forKey: "mdmde_mountedFolderBookmarks_v1")
        let (store, window) = makeApp(env)
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(names(store), ["External://资料", "External://别处"])
        window.removeWorkspace(at: "External://资料")
        try await waitUntil { store.workspace(at: "External://资料") == nil }
        XCTAssertEqual(names(store), ["External://别处"])
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(names(store), ["External://别处"], "移除以后又冒出来一行")
        XCTAssertEqual(env.savedNames, ["别处"])
        XCTAssertEqual(env.ledger.activeFolders, ["别处": 1])
    }

    // MARK: - 辅助

    private func makeStore(_ env: FolderEnvironment, iCloud: URL? = nil, defaults: UserDefaults? = nil) -> WorkspaceStore {
        WorkspaceStore(
            defaults: defaults ?? env.defaults, documentsDirectoryURL: env.documents, iCloudDocumentsDirectoryURL: iCloud,
            localDeviceName: "iPhone", trashItem: { try FileManager.default.removeItem(at: $0) }, securityScope: env.ledger.system
        )
    }

    private func makeApp(_ env: FolderEnvironment, isPrimary: Bool = false, defaults: UserDefaults? = nil) -> (WorkspaceStore, WindowModel) {
        let store = makeStore(env, defaults: defaults)
        let shared = SharedAppStore(
            store: store, defaults: defaults ?? env.defaults,
            backupDirectory: env.root.appending(path: "Backups", directoryHint: .isDirectory)
        )
        return (store, WindowModel(shared: shared, isPrimaryWindow: isPrimary))
    }

    /// 不等卡住的文件夹，做得完。
    private func finishes(
        _ name: String, file: StaticString = #filePath, line: UInt = #line, _ work: @escaping @MainActor () async throws -> Void
    ) async throws {
        var result: Result<Void, any Error>?
        Task { @MainActor in
            do { try await work(); result = .success(()) } catch { result = .failure(error) }
        }
        try await waitUntil("\(name)做完，它不该等卡住的文件夹", file: file, line: line) { result != nil }
        if case .failure(let error)? = result { XCTFail("\(name)：\(error)", file: file, line: line) }
    }

    private func names(_ store: WorkspaceStore) -> [WorkspacePath] { store.workspaces.filter(\.isExternalBookmark).map(\.path) }
}

private extension FolderEnvironment {
    /// 挂载表存下来的各行的名字。
    var savedNames: [String] {
        guard let data = defaults.data(forKey: "mdmde_mountedFolderBookmarks_v1"),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return rows.compactMap { $0["displayName"] as? String }
    }
}
