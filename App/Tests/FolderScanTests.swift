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
        let env = try makeEnvironment()
        let (store, window) = makeApp(env)
        let drive = try makeFolder(env, "外面/网盘", ["盘.md": "# 盘\n"])
        let other = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"]), later = try makeFolder(env, "外面/后来的", ["后.md": ""])
        let loose = try makeFolder(env, "别处", ["外来.md": "# 外来\n"]).appending(path: "外来.md")
        for folder in [drive, other] { _ = try await store.mountExternalFolder(url: folder) }
        let stuck = try await Stuck(drive)
        let folder = "Device:资料"
        try await finishes("新建文稿") { _ = try await store.createDocument(at: .appDocumentsRoot, named: "新稿") }
        try await finishes("新建文件夹") { _ = try await store.createFolder(at: .folder(folder), named: "夹") }
        try await finishes("改名") { _ = try await store.rename(path: "\(folder)/稿.md", to: "改名.md") }
        try await finishes("复制") { _ = try await store.duplicate(path: "\(folder)/改名.md") }
        try await finishes("拷贝") { _ = try await store.copy(paths: ["新稿.md"], toFolder: folder, conflictPolicy: .ask) }
        try await finishes("移动") { _ = try await store.move(paths: ["\(folder)/新稿.md"], toFolder: "\(folder)/夹") }
        try await finishes("删除") { _ = try await store.trashOrDelete(paths: ["\(folder)/改名副本.md"]) }
        try await finishes("打开外来的文稿") { _ = try await store.receiveIncomingFile(url: loose) }
        try await finishes("打开别的文件夹") { _ = try await store.mountExternalFolder(url: later) }
        XCTAssertEqual(Set(store.files.filter { $0.hasPrefix(folder) }), ["\(folder)/改名.md", "\(folder)/夹/新稿.md"])
        window.removeWorkspace(named: "Device:后来的")
        try await waitUntil { names(store) == ["Device:网盘", folder] }
        // 回前台：别处的变化看得到
        try Data().write(to: other.appending(path: "外面放的.md"))
        window.handleSceneDidBecomeActive()
        try await waitUntil { store.isFile("\(folder)/外面放的.md") }
        XCTAssertTrue(store.isFile("Device:网盘/盘.md"), "卡住的那个停在原来的样子")

        stuck.release()
        try Data().write(to: drive.appending(path: "盘里新的.md"))
        await store.rescanAllWorkspacesAsync()
        XCTAssertTrue(store.isFile("Device:网盘/盘里新的.md"))
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 卡着的文件夹移除得掉；替它重新选另一个文件夹，不用等它回来。它回来得再晚，也不会又冒出来、换回去。
    func testStuckFolderCanBeRemovedOrReplaced() async throws {
        for replaces in [false, true] {
            let env = try makeEnvironment()
            let store = makeStore(env)
            let drive = try makeFolder(env, "外面/网盘", ["盘.md": ""]), other = try makeFolder(env, "外面/资料", ["稿.md": ""])
            let id = try await store.mountExternalFolder(url: drive).id
            let stuck = try await Stuck(drive)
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
            let expected = replaces ? ["Device:资料"] : []
            XCTAssertEqual(names(store), expected)
            stuck.release()
            await store.rescanAllWorkspacesAsync()
            try await waitUntil { env.ledger.activeFolders == (replaces ? ["资料": 1] : [:]) }
            XCTAssertEqual(names(store), expected)
            XCTAssertEqual(store.files.filter(WorkspacePath.isDeviceScopePath), replaces ? ["Device:资料/稿.md"] : [])
            XCTAssertEqual(env.ledger.violations, [])
        }
    }

    /// 里面有一篇还停在打开上，或者开着、回前台时的核对正停在提供器上：照样移除得掉。
    func testFolderIsRemovedWhileItsDocumentIsStuck() async throws {
        for isOpen in [false, true] {
            let env = try makeEnvironment()
            let (store, window) = makeApp(env)
            let drive = try makeFolder(env, "外面/网盘", ["盘.md": "# 盘\n"])
            try await pick(drive, in: window)
            var lock = isOpen ? nil : try await holdCopyDirectory(drive)
            window.openFile("Device:网盘/盘.md")
            let session = try XCTUnwrap(window.documentSession(for: "Device:网盘/盘.md"))
            if isOpen {
                try await waitUntil { session.isLoaded }
                lock = try await holdDocument(session)
                session.scheduleExternalModificationCheck(force: true)
            }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(session.isLoaded, isOpen)
            window.removeWorkspace(named: "Device:网盘")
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
        let env = try makeEnvironment()
        let cloud = try makeFolder(env, "云", ["云稿.md": ""]), next = try makeFolder(env, "新云", ["新云稿.md": ""])
        let store = makeStore(env, iCloud: cloud)
        XCTAssertTrue(store.isFile("iCloud:云稿.md"))
        let stuck = try await Stuck(cloud)
        let waiting = Task { await store.rescanAllWorkspacesAsync() }
        await Task.yield()
        try await finishes("断开") { await store.updateICloudState(.unavailable(.notSignedIn)) }
        try await finishes("原来等着的") { await waiting.value }
        XCTAssertFalse(store.isFile("iCloud:云稿.md"))
        try await finishes("接上新的") { await store.updateICloudState(.available(documentsURL: next)) }
        XCTAssertTrue(store.isFile("iCloud:新云稿.md"))
        stuck.release()
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(store.files.filter(WorkspacePath.isICloudContainerPath), ["iCloud:新云稿.md"])
    }

    /// 什么都没变的扫描不换列表和索引，界面不用重画。
    func testScanWithoutChangesLeavesTheIndexAlone() async throws {
        let env = try makeEnvironment()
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
        XCTAssertTrue(store.isFile("Device:资料/新.md"))
    }

    // MARK: - 启动

    /// 上次挂着两个，「网盘」这次卡着。启动不等：两个都照上次的样子列着，里面开着的标签页、收藏、最近项目都在，收藏不灰；
    /// 「资料」扫到了就能用，「网盘」回应了，等着的那一页接着打开。
    func testLaunchDoesNotWaitForAStuckFolder() async throws {
        let env = try makeEnvironment()
        let drive = try makeFolder(env, "外面/网盘", ["盘.md": "# 盘\n"]), other = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"])
        do {
            let (_, window) = makeApp(env, isPrimary: true)
            for folder in [drive, other] { try await pick(folder, in: window) }
            for path in ["Device:资料/稿.md", "Device:网盘/盘.md"] {
                window.openFile(path, inNewTab: true)
                window.toggleFavorite(path)
            }
            window.handleSceneDidEnterBackground()
        }
        try await waitUntil { env.ledger.activeFolders.isEmpty }
        let stuck = try await Stuck(drive)
        let start = ContinuousClock.now
        let (store, window) = makeApp(env, isPrimary: true)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500), "启动被一个文件夹卡住")
        XCTAssertEqual(names(store), ["Device:网盘", "Device:资料"])
        XCTAssertTrue(store.workspaces.filter(\.isExternalBookmark).allSatisfy(\.isAwaitingFirstScan))
        func check(_ when: String) {
            let expected: Set = ["Device:资料/稿.md", "Device:网盘/盘.md"]
            XCTAssertEqual(Set(window.tabs.compactMap(\.documentPath)), expected, when)
            XCTAssertEqual(Set(window.favorites), expected, when)
            XCTAssertEqual(Set(window.recent.filter(WorkspacePath.isDeviceScopePath)), expected, when)
            XCTAssertFalse(window.favorites.contains { window.favoriteStatus(of: $0).isDimmed }, "\(when)：先闪一下灰")
            XCTAssertNil(window.toastMessage, when)
        }
        check("刚启动")
        try await waitUntil { store.isFile("Device:资料/稿.md") }
        check("资料扫到了")
        XCTAssertNotNil(window.documentSession(for: "Device:资料/稿.md"))
        XCTAssertNil(window.documentSession(for: "Device:网盘/盘.md"))
        XCTAssertEqual(store.workspace(named: "Device:网盘")?.isAwaitingFirstScan, true)
        stuck.release()
        try await waitUntil { store.isFile("Device:网盘/盘.md") }
        check("网盘扫到了")
        let session = try XCTUnwrap(window.documentSession(for: "Device:网盘/盘.md"))
        try await waitUntil { session.isLoaded }
        XCTAssertEqual(session.currentText, "# 盘\n")
        XCTAssertEqual(env.ledger.violations, [])
    }

    /// 上次开着的文稿这期间在外面删了：扫到以后换成起始页，说一声，最近项目、最近关闭里也去掉；还在的那篇不动。
    func testDocumentsThatAreGoneAreDroppedOnceTheirFolderIsScanned() async throws {
        let env = try makeEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["在.md": "", "没了.md": "", "关了.md": ""])
        do {
            let (_, window) = makeApp(env, isPrimary: true)
            try await pick(folder, in: window)
            for name in ["在.md", "没了.md", "关了.md"] { window.openFile("Device:资料/\(name)", inNewTab: true) }
            window.closeTab(window.selectedID)
            try await waitUntil { window.recentlyClosed.count == 1 }
            window.handleSceneDidEnterBackground()
        }
        try await waitUntil { env.ledger.activeFolders.isEmpty }
        for name in ["没了.md", "关了.md"] { try FileManager.default.removeItem(at: folder.appending(path: name)) }
        let (store, window) = makeApp(env, isPrimary: true)
        XCTAssertTrue(window.tabs.contains { $0.documentPath == "Device:资料/没了.md" }, "还没扫到，不知道在不在")
        XCTAssertEqual(window.recentlyClosed.count, 1)
        try await waitUntil { store.isFile("Device:资料/在.md") }
        XCTAssertEqual(window.tabs.compactMap(\.documentPath), ["Device:资料/在.md"])
        XCTAssertEqual(window.recent.filter(WorkspacePath.isDeviceScopePath), ["Device:资料/在.md"])
        XCTAssertEqual(window.recentlyClosed, [])
        XCTAssertEqual(window.toastMessage, "上次打开的文稿已移动或删除：没了.md。")
    }

    /// 外部文件夹里有没存的字，重开 App：等它扫到再接回来，原件好好的，接着能写、能存，不说「原文件不可用」。
    func testUnsavedTextWaitsForItsFolderAfterLaunch() async throws {
        let env = try makeEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"])
        do {
            let (_, window) = makeApp(env, isPrimary: true)
            try await pick(folder, in: window)
            window.openFile("Device:资料/稿.md")
            let session = try XCTUnwrap(window.documentSession(for: "Device:资料/稿.md"))
            try await waitUntil { session.isLoaded }
            session.applyExternalBatchReplacement("没存的字")
            _ = await session.backUpNow()?.value
            window.saveTabs()
        }
        try await waitUntil { env.ledger.activeFolders.isEmpty }
        let stuck = try await Stuck(folder)
        let (_, window) = makeApp(env, isPrimary: true)
        try await waitUntil { !window.shared.scanningBackups }
        XCTAssertTrue(window.shared.waitingForBackup(of: "Device:资料/稿.md"))
        XCTAssertNil(window.documentSession(for: "Device:资料/稿.md"), "先不按没改过的打开")
        stuck.release()
        try await waitUntil { window.documentSession(for: "Device:资料/稿.md")?.isLoaded == true }
        let session = try XCTUnwrap(window.documentSession(for: "Device:资料/稿.md"))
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
        let env = try makeEnvironment()
        let drive = try makeFolder(env, "外面/网盘", ["盘.md": ""]), folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"])
        let loose = try makeFolder(env, "别处", ["外来.md": "# 外来\n"]).appending(path: "外来.md")
        do {
            let store = makeStore(env)
            for folder in [drive, folder] { _ = try await store.mountExternalFolder(url: folder) }
        }
        try await waitUntil { env.ledger.activeFolders.isEmpty }
        let stuck = try await Stuck(drive)
        let store = makeStore(env)
        try await finishes("原地打开") {
            let path = try await store.receiveIncomingFile(url: folder.appending(path: "稿.md"))
            XCTAssertEqual(path, "Device:资料/稿.md")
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
        let env = try makeEnvironment()
        let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
        let (store, window) = makeApp(env)
        for folder in [one, two] { try await pick(folder, in: window) }
        for path in ["Device:资料/稿.md", "Device:资料 2/稿.md"] { window.toggleFavorite(path) }
        let renamed = env.root.appending(path: "一/资料新", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: one, to: renamed)
        // 换上新名字的前一刻，存在偏好里的样子，当作 App 就停在这里
        let suite = "\(env.root.lastPathComponent).killed", copy = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let stuck = try await Stuck(renamed)
        window.mountFolder(url: renamed, replacingWorkspaceID: nil)
        try await waitUntil { env.savedNames.first == "资料新" }
        XCTAssertEqual(names(store), ["Device:资料", "Device:资料 2"], "还在扫描")
        for (key, value) in env.defaults.persistentDomain(forName: env.root.lastPathComponent) ?? [:] { copy.set(value, forKey: key) }
        stuck.release()

        let (next, later) = makeApp(env, defaults: copy)
        XCTAssertEqual(names(next), ["Device:资料", "Device:资料 2"], "先照上次的名字列着")
        await next.rescanAllWorkspacesAsync()
        XCTAssertEqual(names(next), ["Device:资料新", "Device:资料"])
        XCTAssertEqual(Set(later.favorites), ["Device:资料新/稿.md", "Device:资料/稿.md"])
        XCTAssertEqual(next.url(for: "Device:资料新/稿.md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }, "# 一\n")
    }

    /// 在「资料」里新建、改名、移动、复制、删除，磁盘上做完了，扫描卡在里面的一个子文件夹上。这时「资料」在外面改了名，
    /// 用户重新选了它，前面那一笔跟着放行。标签页、收藏要改在「资料新」里；顶上来叫「资料」的另一个文件夹，它的收藏不动。
    func testFolderTakesANewNameWhileAnOperationWaits() async throws {
        let operations: [(String, @MainActor (WindowModel) -> Void, String, String)] = [
            ("新建", { $0.createDocument(at: .folder("Device:资料"), named: "新") }, "新.md", "稿.md"),
            ("改名", { $0.rename(path: "Device:资料/稿.md", to: "改名.md") }, "改名.md", "改名.md"),
            ("移动", { $0.move(paths: ["Device:资料/稿.md"], toFolder: "Device:资料/夹") }, "夹/稿.md", "夹/稿.md"),
            ("复制", { $0.duplicate(path: "Device:资料/稿.md") }, "稿副本.md", "稿.md"),
            ("删除", {
                $0.requestDelete(["Device:资料/稿.md"])
                $0.confirmDelete($0.pendingDeleteRequest!)
            }, "", ""),
        ]
        for (name, run, onDisk, favorite) in operations {
            let env = try makeEnvironment()
            let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
            for sub in ["夹", "卡"] { _ = try makeFolder(env, "一/资料/\(sub)", [:]) }
            let (store, window) = makeApp(env)
            for folder in [one, two] { try await pick(folder, in: window) }
            for path in ["Device:资料/稿.md", "Device:资料 2/稿.md"] { window.toggleFavorite(path) }
            let stuck = try await Stuck(one.appending(path: "卡"))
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
            try await waitUntil { names(store) == ["Device:资料新", "Device:资料"] }
            stuck.release()
            try await waitUntil { !window.sessions.isBusy("Device:资料/稿.md") && !window.sessions.isBusy("Device:资料新/稿.md") }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertNil(window.pendingErrorAlert, "\(name)：\(window.pendingErrorAlert?.message ?? "")")
            XCTAssertEqual(
                Set(window.favorites), Set((favorite.isEmpty ? [] : ["Device:资料新/\(favorite)"]) + ["Device:资料/稿.md"]), name
            )
            if ["新建", "复制"].contains(name) { XCTAssertEqual(window.revealTarget ?? window.currentDocument, "Device:资料新/\(onDisk)", name) }
        }
    }

    /// 新建的命名框、导入的选择器、「找不到文稿」的提示开着的时候，前面的「资料」在另一个窗口移除了，「资料 2」顶上来叫「资料」。
    /// 回答以后还是建在、拷进原来看中的那个文件夹；看中的是移除了的那个，报错，不建到顶了名字的那个里。
    func testOpenRequestsStayWithTheFolderTheyWereAbout() async throws {
        for isAboutTheRemovedOne in [false, true] {
            let env = try makeEnvironment()
            let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
            let source = try makeFolder(env, "别处", ["外来.md": "# 外来\n"]).appending(path: "外来.md")
            let (store, window) = makeApp(env)
            for folder in [one, two] { try await pick(folder, in: window) }
            let target = isAboutTheRemovedOne ? "Device:资料" : "Device:资料 2"
            window.requestCreateDocument(in: target)
            let creating = try XCTUnwrap(window.createItemRequest)
            window.requestImportFiles(into: target)
            let importing = try XCTUnwrap(window.fileImporterRequest)
            window.openMarkdownLink("链接的.md", fromDocument: "\(target)/稿.md")
            let missing = try XCTUnwrap(window.pendingMissingLocalLink)
            WindowModel(shared: window.shared, isPrimaryWindow: false).removeWorkspace(named: "Device:资料")
            try await waitUntil { names(store) == ["Device:资料"] }

            var problems: [String] = []
            func answer(_ step: () -> Void, until path: String) async throws {
                step()
                try await waitUntil { store.isFile(path) || window.pendingErrorAlert != nil || window.toastMessage != nil }
                if let alert = window.pendingErrorAlert { problems.append(alert.title) } else if let toast = window.toastMessage { problems.append(toast) }
                window.pendingErrorAlert = nil
                window.toastMessage = nil
            }
            try await answer({ window.confirmCreateItem(creating, inputName: "新建的") }, until: "Device:资料/新建的.md")
            try await answer({ window.handleFileImporterResult(.success([source]), request: importing) }, until: "Device:资料/外来.md")
            try await answer({ window.confirmMissingLink(missing) }, until: "Device:资料/链接的.md")
            let inTwo = Set(try FileManager.default.contentsOfDirectory(atPath: two.path))
            if isAboutTheRemovedOne {
                XCTAssertEqual(problems, ["新建文稿失败", "导入失败", "找不到“链接的.md”。它可能已被移动或删除。"])
                XCTAssertEqual(inTwo, ["稿.md"], "建到了顶上来的那个里")
            } else {
                XCTAssertEqual(problems, [])
                XCTAssertEqual(inTwo, ["稿.md", "新建的.md", "外来.md", "链接的.md"])
            }
        }
    }

    /// 搜索结果开着，前面的「资料」移除了：它的结果拿掉，顶上来的那个的结果跟着改名，点开的是自己那一篇。
    func testSearchResultsFollowTheirFolder() async throws {
        let env = try makeEnvironment()
        let one = try makeFolder(env, "一/资料", ["稿.md": "苹果一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "苹果二\n"])
        let (store, window) = makeApp(env)
        for folder in [one, two] { try await pick(folder, in: window) }
        window.updateTextSearchQuery("苹果")
        try await waitUntil { !window.isSearchingText }
        XCTAssertEqual(Set(window.searchHits.map(\.line)), ["苹果一", "苹果二"])
        window.removeWorkspace(named: "Device:资料")
        try await waitUntil { names(store) == ["Device:资料"] }
        XCTAssertEqual(window.searchHits.map(\.line), ["苹果二"])
        XCTAssertEqual(window.searchHits.map(\.path), ["Device:资料/稿.md"])
        window.openFile(try XCTUnwrap(window.searchHits.first).path)
        let session = try XCTUnwrap(window.documentSession(for: "Device:资料/稿.md"))
        try await waitUntil { session.isLoaded }
        XCTAssertEqual(session.currentText, "苹果二\n")
    }

    /// 从还没有记名字的旧版升上来：启动时列出来的名字和旧版列的一样。
    func testNamesAreTheSameAfterUpgrading() async throws {
        let env = try makeEnvironment()
        do {
            let store = makeStore(env)
            for path in ["一/资料", "外面/笔记", "二/资料"] { _ = try await store.mountExternalFolder(url: makeFolder(env, path, ["稿.md": ""])) }
        }
        env.defaults.removeObject(forKey: "mdmde_followedExternalNames_v1")
        let store = makeStore(env)
        let expected = ["Device:资料", "Device:笔记", "Device:资料 2"]
        XCTAssertEqual(names(store), expected)
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(names(store), expected)
        XCTAssertTrue(store.isFile("Device:资料 2/稿.md"))
    }

    /// 旧版里挂着的文件夹改了名再选一次，存下来的会有两行指着它，列表只显示一行。移除它，两行一起没有。
    func testRemovingAFolderSavedTwiceRemovesIt() async throws {
        let env = try makeEnvironment()
        let target = try makeFolder(env, "外面/资料", ["稿.md": ""]), other = try makeFolder(env, "外面/别处", ["别.md": ""])
        let rows = try [("资料", target), ("别处", other), ("资料新", target)].map { name, folder in
            ["id": UUID().uuidString, "displayName": name, "bookmarkData": try env.ledger.system.makeBookmark(folder).base64EncodedString()]
        }
        env.defaults.set(try JSONSerialization.data(withJSONObject: rows), forKey: "mdmde_mountedFolderBookmarks_v1")
        let (store, window) = makeApp(env)
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(names(store), ["Device:资料", "Device:别处"])
        window.removeWorkspace(named: "Device:资料")
        try await waitUntil { store.workspace(named: "Device:资料") == nil }
        XCTAssertEqual(names(store), ["Device:别处"])
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(names(store), ["Device:别处"], "移除以后又冒出来一行")
        XCTAssertEqual(env.savedNames, ["别处"])
        XCTAssertEqual(env.ledger.activeFolders, ["别处": 1])
    }

    // MARK: - 辅助

    private struct Environment {
        let root: URL
        let documents: URL
        let defaults: UserDefaults
        let ledger: FolderAccessLedger

        /// 挂载表存下来的各行的名字。
        var savedNames: [String] {
            guard let data = defaults.data(forKey: "mdmde_mountedFolderBookmarks_v1"),
                  let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
            return rows.compactMap { $0["displayName"] as? String }
        }
    }

    /// 列不出目录，又有别的程序占着写，要列它只能等。`release` 以后恢复正常。
    private final class Stuck {
        private let folder: URL
        private let lock: DispatchSemaphore

        init(_ folder: URL) async throws {
            self.folder = folder
            lock = try await holdCopyDirectory(folder)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        }

        func release() {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            lock.signal()
        }

        deinit {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            lock.signal()
        }
    }

    private func makeEnvironment() throws -> Environment {
        let suite = "mdmde.folderScan.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        return Environment(root: root, documents: documents, defaults: defaults, ledger: FolderAccessLedger())
    }

    private func makeStore(_ env: Environment, iCloud: URL? = nil, defaults: UserDefaults? = nil) -> WorkspaceStore {
        WorkspaceStore(
            defaults: defaults ?? env.defaults, documentsDirectoryURL: env.documents, iCloudDocumentsDirectoryURL: iCloud,
            localDevicePrefix: "iPhone", trashItem: { try FileManager.default.removeItem(at: $0) }, securityScope: env.ledger.system
        )
    }

    private func makeApp(_ env: Environment, isPrimary: Bool = false, defaults: UserDefaults? = nil) -> (WorkspaceStore, WindowModel) {
        let store = makeStore(env, defaults: defaults)
        let shared = SharedAppStore(
            store: store, defaults: defaults ?? env.defaults,
            backupDirectory: env.root.appending(path: "Backups", directoryHint: .isDirectory)
        )
        return (store, WindowModel(shared: shared, isPrimaryWindow: isPrimary))
    }

    private func makeFolder(_ env: Environment, _ path: String, _ files: [String: String]) throws -> URL {
        let folder = env.root.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: folder.appending(path: name)) }
        return folder
    }

    private func pick(_ url: URL, in window: WindowModel) async throws {
        window.revealTarget = nil
        window.mountFolder(url: url, replacingWorkspaceID: nil)
        try await waitUntil { window.revealTarget != nil || window.pendingErrorAlert != nil }
        XCTAssertNil(window.pendingErrorAlert, window.pendingErrorAlert?.message ?? "")
    }

    /// 几秒里做得完。没做完的报出来，不一直等着。
    private func finishes(
        _ name: String, file: StaticString = #filePath, line: UInt = #line, _ work: @escaping @MainActor () async throws -> Void
    ) async throws {
        var result: Result<Void, any Error>?
        Task { @MainActor in
            do { try await work(); result = .success(()) } catch { result = .failure(error) }
        }
        for _ in 0..<150 where result == nil { try await Task.sleep(for: .milliseconds(20)) }
        guard let result else { return XCTFail("\(name)：等卡住的文件夹", file: file, line: line) }
        if case .failure(let error) = result { XCTFail("\(name)：\(error)", file: file, line: line) }
    }

    private func names(_ store: WorkspaceStore) -> [String] { store.workspaces.filter(\.isExternalBookmark).map(\.name) }

    private func waitUntil(
        timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("等待超时", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
