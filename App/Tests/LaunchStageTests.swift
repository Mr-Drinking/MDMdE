// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 启动时每一份数据（iCloud、每个外部文件夹）各等各的（重构 R9，`MarkdownCore.DataStage`）：
///   · 没齐的那一份，记着的标签页、最近项目、最近关闭、收藏、备份都留着；
///   · 一处等不到，别处照常；
///   · 晚到的那一份到了，等着的事自己接着做。
/// 「不回应」用列不出目录、又有别的程序占着写来模拟，「读不出」只收走读目录的权限。
/// 随机序列在 `LaunchStageSequenceTests`。
@MainActor
final class LaunchStageTests: XCTestCase {
    // MARK: - 外部文件夹还没扫到

    /// 「网盘」不回应时重新打开它里面刚关掉的一页：不说已不存在，记录不丢；等它扫到了接着打开。
    func testReopeningAClosedTabWaitsForItsFolder() async throws {
        let env = try makeEnvironment()
        let drive = try makeFolder(env, "外面/网盘", ["盘.md": "# 盘\n"])
        try await firstRun(env) { window in
            try await self.pick(drive, in: window)
            window.openFile("External://网盘/盘.md", inNewTab: true)
            window.closeTab(window.selectedID)
            try await self.waitUntil { window.recentlyClosed.count == 1 }
        }
        let stuck = try await StuckFolder(drive)
        let app = makeApp(env)
        app.window.reopenMostRecentlyClosedTab()
        XCTAssertNil(app.window.toastMessage)
        XCTAssertEqual(app.window.currentDocument, "External://网盘/盘.md", "先到这一页等着")
        XCTAssertEqual(app.window.placeholder(for: "External://网盘/盘.md"), .openingFolder)
        stuck.release()
        try await waitUntil { app.window.documentSession(for: "External://网盘/盘.md")?.isLoaded == true }
    }

    /// 「前进」记着的文稿在还没扫到的文件夹里：点了到那一页等着，不悄悄丢掉。
    func testForwardEntryWaitsForItsFolder() async throws {
        let env = try makeEnvironment()
        let drive = try makeFolder(env, "外面/网盘", ["盘.md": "# 盘\n"])
        try await firstRun(env) { window in
            try await self.pick(drive, in: window)
            window.tabs[0].pathForwardStack = ["External://网盘/盘.md"]
        }
        let stuck = try await StuckFolder(drive)
        let app = makeApp(env)
        app.shared.navBehavior = .parentPath
        XCTAssertEqual(app.window.currentTab.pathForwardStack, ["External://网盘/盘.md"])
        app.window.tapForward(usesSidebar: false)
        XCTAssertEqual(app.window.currentDocument, "External://网盘/盘.md")
        stuck.release()
        try await waitUntil { app.window.documentSession(for: "External://网盘/盘.md")?.isLoaded == true }
    }

    /// 本机的文稿里，链接指着还没扫到的外部文件夹：说正在读取，不说成没有，不给新建。扫到了再点，照常打开；没有的、只差大小写的那时说得清楚。
    func testLinksWaitForTheirFolder() async throws {
        let env = try makeEnvironment()
        let drive = try makeFolder(env, "外面/网盘", ["盘.md": "# 盘\n", "图.png": ""])
        try await firstRun(env) { window in try await self.pick(drive, in: window) }
        let stuck = try await StuckFolder(drive), app = makeApp(env)
        func follow(_ link: String) -> String? { tap(app.window) { $0.openMarkdownLink(link, fromDocument: "斟酌笔记/本机.md", inNewTab: true) } }
        for link in ["External://网盘/子/", "External://网盘/图.png", "External://网盘/盘", "External://网盘/盘.md#没有", "External://网盘/盘.MD"] {
            XCTAssertEqual(follow(link), "正在读取“网盘”，请稍候…", link)
        }
        XCTAssertNil(app.window.currentDocument)
        XCTAssertTrue(app.window.dialogs.all.isEmpty)
        stuck.release()
        try await waitUntil { app.store.isFile("External://网盘/盘.md") }
        XCTAssertNil(follow("External://网盘/盘.MD"))
        XCTAssertEqual(app.window.pendingMissingLocalLink?.caseMismatchPath, "External://网盘/盘.md")
        for dialog in app.window.dialogs.all { app.window.cancelDialog(dialog.id) }
        XCTAssertNil(follow("External://网盘/盘.md#没有"))
        XCTAssertEqual(app.window.currentDocument, "External://网盘/盘.md")
        try await waitUntil("打开以后接着去找那个标题") { app.window.toastMessage == "“盘.md”里没有标题“没有”" }
    }

    /// 照提示去选了那个文件夹，头一次还没扫完就又点链接：说正在读取，不叫人再选一次。
    func testLinksWaitForAFolderBeingOpened() async throws {
        let env = try makeEnvironment(), drive = try makeFolder(env, "外面/网盘", ["盘.md": "# 盘\n"]), app = makeApp(env)
        func follow(_ link: String) -> String? { tap(app.window) { $0.openMarkdownLink(link, fromDocument: "斟酌笔记/本机.md", inNewTab: true) } }
        XCTAssertNil(follow("External://网盘/盘.md"))
        XCTAssertEqual(app.window.pendingErrorAlert?.title, "找不到文件夹")
        for dialog in app.window.dialogs.all { app.window.cancelDialog(dialog.id) }
        let stuck = try await StuckFolder(drive)
        app.window.mountFolder(url: drive, replacingWorkspaceID: nil)
        try await waitUntil { app.store.isMountingExternalFolder(named: "网盘") }
        XCTAssertEqual(follow("External://网盘/盘.md"), "正在读取“网盘”，请稍候…")
        XCTAssertTrue(app.window.dialogs.all.isEmpty)
        stuck.release()
        try await waitUntil { app.store.isFile("External://网盘/盘.md") }
        XCTAssertFalse(app.store.isMountingExternalFolder(named: "网盘"))
        XCTAssertNil(follow("External://网盘/盘.md"))
        XCTAssertEqual(app.window.currentDocument, "External://网盘/盘.md")
    }

    /// iCloud 第一次扫描还没回来，点指着里面的链接：有没有还不知道，不说没有，不给新建。扫到了照常。
    func testLinksToICloudWaitForTheFirstScan() async throws {
        let env = try makeEnvironment(cloud: ["云稿.md": "# 云\n"])
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let stuck = try await StuckFolder(env.cloudDocuments), app = makeApp(env, cloud: CloudGate(env.container))
        try await waitUntil { app.store.isICloudContainerAvailable }
        func follow(_ link: String) -> String? { tap(app.window) { $0.openMarkdownLink(link, fromDocument: "斟酌笔记/本机.md", inNewTab: true) } }
        for link in ["iCloud://云稿.md", "iCloud://没有.md", "iCloud://夹/"] { XCTAssertEqual(follow(link), "正在连接iCloud，请稍候…", link) }
        XCTAssertTrue(app.window.dialogs.all.isEmpty)
        XCTAssertNil(app.window.currentDocument)
        stuck.release()
        try await waitUntil { app.store.isFile("iCloud://云稿.md") && app.store.stage(of: .iCloud) == .complete }
        XCTAssertNil(follow("iCloud://云稿.md"))
        XCTAssertEqual(app.window.currentDocument, "iCloud://云稿.md")
        XCTAssertNil(follow("iCloud://没有.md"))
        await app.window.linkLookup?.value
        XCTAssertEqual(app.window.pendingMissingLocalLink?.suggestedPath, "iCloud://没有.md")
    }

    /// 「链接与引用」面板开在本机的文稿上，链接和引用它的文稿都在还没扫到的外部文件夹里：扫到以后两节跟着变，不用重新打开。
    func testLinksPanelFollowsOtherPlaces() async throws {
        let env = try makeEnvironment(), path: WorkspacePath = "斟酌笔记/本机.md"
        try Data("[坏](External://网盘/没有.md)\n".utf8).write(to: env.documents.appending(path: path.inner))
        let drive = try makeFolder(env, "外面/网盘", ["引.md": "[本机](Local://斟酌笔记/本机.md)\n"])
        // 多放一些，重新找要花一会儿
        for index in 0..<600 { try Data("说到了本机，没有链接。\n".utf8).write(to: drive.appending(path: "\(index).md")) }
        try await firstRun(env) { window in try await self.pick(drive, in: window) }
        let stuck = try await StuckFolder(drive), app = makeApp(env), panel = LinksPanel()
        app.window.openFile(path)
        let tasks = [
            Task { await panel.checkLinks(in: path, tab: app.window.selectedID, window: app.window) }, Task { await panel.findReferences(to: path, in: app.shared) },
        ]
        func counts() -> [Int]? { if case .done(let report) = panel.check { [report.broken.count, report.unchecked] } else { nil } }
        try await waitUntil { counts() == [0, 1] && !panel.isSearching }
        XCTAssertEqual(panel.references.links, [])
        let reading = "有的文件夹正在读取，里面的文稿还没有查找。"
        XCTAssertTrue(SearchGap.unlisted(in: app.store).contains(reading))
        // 那里刚扫到、还在重新找的那一会儿，「正在读取」已经不说了，不能只剩下一句「没有引用」
        var saidNone = false
        stuck.release()
        try await waitUntil {
            if !panel.isSearching, panel.references.links.isEmpty, !SearchGap.unlisted(in: app.store).contains(reading) { saidNone = true }
            return counts() == [1, 0] && panel.references.links.map(\.path) == ["External://网盘/引.md"] && !panel.isSearching
        }
        XCTAssertFalse(saidNone)
        XCTAssertFalse(SearchGap.unlisted(in: app.store).contains(reading))
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    /// 重新打开 App，当前页所在的外部文件夹还没扫到就打开「链接与引用」面板：等着，扫到以后两节都有结果。
    func testLinksPanelWaitsForTheFolder() async throws {
        let env = try makeEnvironment()
        let drive = try makeFolder(env, "外面/网盘", ["盘.md": "[坏](没有.md)\n", "引.md": "[盘](盘.md)\n"])
        // 多放一些，重新找要花一会儿
        for index in 0..<600 { try Data("说到了盘，没有链接。\n".utf8).write(to: drive.appending(path: "\(index).md")) }
        try await firstRun(env) { window in
            try await self.pick(drive, in: window)
            window.openFile("External://网盘/盘.md", inNewTab: true)
        }
        let stuck = try await StuckFolder(drive), app = makeApp(env), path: WorkspacePath = "External://网盘/盘.md", panel = LinksPanel()
        XCTAssertEqual(app.window.placeholder(for: path), .openingFolder)
        let tasks = [
            Task { await panel.checkLinks(in: path, tab: app.window.selectedID, window: app.window) }, Task { await panel.findReferences(to: path, in: app.shared) },
        ]
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(panel.check, .running)
        XCTAssertTrue(panel.isSearching)
        // 列表读完了、引用还在重新找的那一会儿，也不能说没有
        var saidNone = false
        stuck.release()
        try await waitUntil {
            if !panel.isSearching, panel.references.links.isEmpty { saidNone = true }
            return panel.references.links.map(\.path) == ["External://网盘/引.md"] && !panel.isSearching
        }
        XCTAssertFalse(saidNone)
        try await waitUntil { if case .done(let report) = panel.check { report.broken.count == 1 } else { false } }
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    // MARK: - iCloud 一直没有结果

    /// 容器接上了，第一次扫描一直不回来：点里面的文稿、重新打开刚关掉的页都说正在连接，记录都在；
    /// 新建落在本机，本机的文稿照常打开、能改、能存。扫到了，原来开着的那一页接着打开，没有了的去掉。
    func testFirstICloudScanThatNeverReturnsHoldsNothingElse() async throws {
        let env = try makeEnvironment(cloud: ["云稿.md": "# 云\n", "没了.md": "", "关了.md": "# 关\n"])
        try await firstRun(env, cloud: true) { window in
            for path in ["iCloud://没了.md", "iCloud://云稿.md", "iCloud://关了.md"] as [WorkspacePath] { window.openFile(path, inNewTab: true) }
            window.closeTab(window.selectedID)
            try await self.waitUntil { window.recentlyClosed.count == 1 }
        }
        try FileManager.default.removeItem(at: env.cloudDocuments.appending(path: "没了.md"))
        let stuck = try await StuckFolder(env.cloudDocuments)
        let app = makeApp(env, cloud: CloudGate(env.container))
        try await waitUntil { app.store.isICloudContainerAvailable }
        XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), ["iCloud://没了.md", "iCloud://云稿.md"])
        XCTAssertEqual(tap(app.window) { $0.openFile("iCloud://关了.md") }, "正在连接iCloud，请稍候…")
        XCTAssertEqual(tap(app.window) { $0.reopenMostRecentlyClosedTab() }, "正在连接iCloud，请稍候…")
        XCTAssertEqual(app.window.placeholder(for: "iCloud://云稿.md"), .connectingICloud, "不能先闪一下「找不到文稿」")
        app.shared.navBehavior = .parentPath
        app.window.tabs[app.window.currentIndex].pathForwardStack = ["iCloud://关了.md"]
        XCTAssertEqual(tap(app.window) { $0.tapForward(usesSidebar: false) }, "正在连接iCloud，请稍候…")
        XCTAssertEqual(app.window.currentTab.pathForwardStack, ["iCloud://关了.md"], "没开成，这一条留着")
        XCTAssertEqual(app.window.recentlyClosed.count, 1)
        XCTAssertEqual(app.shared.recent.count, 3)

        app.shared.defaultCreateLocation = .iCloud
        XCTAssertEqual(app.window.defaultToolbarDestination, WorkspaceStore.defaultWorkspacePath, "iCloud里有没有「斟酌笔记」还不知道，不能建在它的根目录")
        app.window.openFile("斟酌笔记/本机.md", inNewTab: true)
        let local = try XCTUnwrap(app.window.documentSession(for: "斟酌笔记/本机.md"))
        try await waitUntil { local.isLoaded }
        local.applyExternalBatchReplacement("改过")
        let saved = await local.flushSaveIfNeeded()
        XCTAssertTrue(saved)

        stuck.release()
        try await waitUntil { app.store.isFile("iCloud://云稿.md") }
        try await waitUntil { !app.window.tabs.contains { $0.documentPath == "iCloud://没了.md" } }
        XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), ["iCloud://云稿.md", "斟酌笔记/本机.md"])
        XCTAssertEqual(app.window.recentlyClosed.compactMap(\.documentPath), ["iCloud://关了.md"])
        XCTAssertFalse(app.shared.recent.contains("iCloud://没了.md"))
        let cloud = try XCTUnwrap(app.window.tabs.first { $0.documentPath == "iCloud://云稿.md" })
        try await waitUntil { app.window.documentSession(for: "iCloud://云稿.md", tabID: cloud.id)?.isLoaded == true }
    }

    /// 第一次扫描不回来，点开的、要挂的就在自家容器里：到时限说正在连接，不接着没完没了地等；文件列表里也不当成空的，不给新建。
    func testItemsInTheOwnContainerDoNotWaitForever() async throws {
        let env = try makeEnvironment(cloud: ["云稿.md": ""])
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let stuck = try await StuckFolder(env.cloudDocuments)
        let app = makeApp(env, cloud: CloudGate(env.container))
        app.shared.iCloudResultLimit = .milliseconds(200)
        try await waitUntil { app.store.isICloudContainerAvailable }
        for open in [
            { app.window.openIncomingFile(env.cloudDocuments.appending(path: "云稿.md")) },
            { app.window.mountFolder(url: env.cloudDocuments, replacingWorkspaceID: nil) },
        ] as [@MainActor () -> Void] {
            app.window.toastMessage = nil
            open()
            try await waitUntil(timeout: 2) { app.window.toastMessage != nil }
            XCTAssertEqual(app.window.toastMessage, "正在连接iCloud，请稍候…")
        }
        app.window.requestCreate(.file, in: WorkspacePath(.iCloud))
        XCTAssertTrue(app.window.dialogs.all.isEmpty)
        stuck.release()
    }

    /// iCloud 正在重新连接，旧索引还在：没下载的那篇点了说正在连接，不打开成出错页。
    func testCloudOnlyFileWaitsWhileICloudReconnects() async throws {
        let env = try makeEnvironment(cloud: [".云稿.md.icloud": "", "下好的.md": ""])
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let app = makeApp(env, cloud: CloudGate(env.container))
        try await waitUntil { app.store.isFile("iCloud://云稿.md") }
        app.sync?.onStateChanged?(.loading)
        XCTAssertEqual(app.store.stage(of: .iCloud), .waiting)
        XCTAssertEqual(tap(app.window) { $0.openFile("iCloud://云稿.md") }, "正在连接iCloud，请稍候…")
        XCTAssertEqual(app.window.currentPage, .startPage)
        XCTAssertNil(tap(app.window) { $0.openFile("iCloud://下好的.md") })
        XCTAssertEqual(app.window.currentDocument, "iCloud://下好的.md")
    }

    /// 第一次扫描不回来时关「使用iCloud云盘」：关得掉，再打开又能接上。
    func testICloudCanBeTurnedOffWhileItsFirstScanIsStuck() async throws {
        let env = try makeEnvironment(cloud: ["云稿.md": ""])
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let stuck = try await StuckFolder(env.cloudDocuments)
        let app = makeApp(env, cloud: CloudGate(env.container))
        try await waitUntil { app.store.isICloudContainerAvailable }
        try await finishes("关掉iCloud云盘") {
            let error = await app.shared.disableICloudDrive()
            XCTAssertNil(error)
        }
        XCTAssertFalse(app.shared.isICloudDriveEnabled)
        XCTAssertFalse(app.shared.isDisablingICloudDrive)
        XCTAssertEqual(app.store.stage(of: .iCloud), .absent)
        stuck.release()
        app.shared.enableICloudDrive()
        XCTAssertEqual(app.store.stage(of: .iCloud), .waiting, "刚打开开关，新状态还没换上，也算等着")
        try await waitUntil { app.store.isFile("iCloud://云稿.md") }
    }

    /// 冻结过、点了「重新载入」，接着的扫描不回来：重载算做完了，不再显示正在处理，这时同样关得掉。
    func testICloudCanBeTurnedOffWhileTheScanAfterAReloadIsStuck() async throws {
        let env = try makeEnvironment(cloud: ["云稿.md": ""])
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let gate = CloudGate(env.container)
        let app = makeApp(env, cloud: gate)
        try await waitUntil { app.store.isFile("iCloud://云稿.md") }
        app.window.openFile("iCloud://云稿.md")
        gate.switchAccount(to: nil, container: env.container)
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        XCTAssertTrue(app.shared.isICloudFrozen)
        gate.switchAccount(to: "account-A", container: env.container)
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        try await waitUntil { app.canReload }
        let stuck = try await StuckFolder(env.cloudDocuments)
        let reload = Task { await app.shared.reloadFrozenICloudSessions() }
        try await waitUntil { !app.shared.isICloudFrozen }
        XCTAssertFalse(app.shared.isReloadingFrozenICloud)
        XCTAssertEqual(app.window.placeholder(for: "iCloud://云稿.md"), .connectingICloud)
        try await finishes("关掉iCloud云盘") {
            let error = await app.shared.disableICloudDrive()
            XCTAssertNil(error)
        }
        XCTAssertFalse(app.shared.isICloudDriveEnabled)
        try await finishes("重载") { await reload.value }
        stuck.release()
    }

    /// 重载留下一篇没载入，接着的扫描不回来：再点「重新载入」真的再试一次，不是点了没反应。
    func testReloadingAgainRetriesWhileTheScanIsStuck() async throws {
        let env = try makeEnvironment(cloud: ["云稿.md": "# 云\n"])
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let gate = CloudGate(env.container)
        let app = makeApp(env, cloud: gate)
        try await waitUntil { app.store.isFile("iCloud://云稿.md") }
        app.window.openFile("iCloud://云稿.md")
        let session = try XCTUnwrap(app.window.documentSession(for: "iCloud://云稿.md"))
        try await waitUntil { session.isLoaded }
        session.applyExternalBatchReplacement("没存的字")
        try await freezeAndRecover(app, gate, env)
        let stuck = try await StuckFolder(env.cloudDocuments)
        let first = Task { await app.shared.reloadFrozenICloudSessions() }
        try await waitUntil { !app.shared.isICloudFrozen }
        XCTAssertTrue(session.isFrozen, "读不到原件，留作冻结")
        XCTAssertFalse(app.shared.isReloadingFrozenICloud)
        let again = Task { await app.shared.reloadFrozenICloudSessions() }
        await Task.yield()
        XCTAssertTrue(app.shared.isReloadingFrozenICloud)
        XCTAssertEqual(app.window.placeholder(for: "iCloud://别的云稿.md"), .working)
        XCTAssertEqual(app.window.placeholder(for: "斟酌笔记/本机的.md"), .missing, "本机的不用等iCloud")
        stuck.release()
        await first.value
        await again.value
        if session.isFrozen { await app.shared.reloadFrozenICloudSessions() }
        XCTAssertFalse(session.isFrozen)
        XCTAssertEqual(session.currentText, "没存的字")
    }

    /// 容器地址一直取不到时关「使用iCloud云盘」：同样关得掉。
    func testICloudCanBeTurnedOffWhileItsContainerNeverResolves() async throws {
        let env = try makeEnvironment(cloud: ["云稿.md": ""])
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let gate = CloudGate(env.container, isOpen: false)
        let app = makeApp(env, cloud: gate)
        XCTAssertTrue(app.store.iCloudState.isLoading)
        try await finishes("关掉iCloud云盘", within: 7) {
            let error = await app.shared.disableICloudDrive()
            XCTAssertNil(error)
        }
        XCTAssertFalse(app.shared.isICloudDriveEnabled)
        gate.open()
        app.shared.enableICloudDrive()
        try await waitUntil { app.store.isFile("iCloud://云稿.md") }
    }

    /// 默认新建位置是 iCloud，从「文件」里点开工作区外的一篇把斟酌带起来，iCloud 却没有结果：到时限就导入本机，不一直等，也不报错。
    func testImportFallsBackToLocalWhenICloudNeverArrives() async throws {
        for stopsAtScan in [true, false] {
            let env = try makeEnvironment(cloud: ["云稿.md": ""])
            env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
            let loose = try makeFolder(env, "别处", ["外来.md": "# 外来\n"]).appending(path: "外来.md")
            let stuck = stopsAtScan ? try await StuckFolder(env.cloudDocuments) : nil
            let gate = CloudGate(env.container, isOpen: stopsAtScan)
            let app = makeApp(env, cloud: gate)
            app.shared.defaultCreateLocation = .iCloud
            if stopsAtScan { try await waitUntil { app.store.isICloudContainerAvailable } }
            app.window.openIncomingFile(loose)
            try await waitUntil { app.window.currentDocument != nil || app.window.pendingErrorAlert != nil }
            XCTAssertNil(app.window.pendingErrorAlert, app.window.pendingErrorAlert?.message ?? "")
            XCTAssertEqual(app.window.currentDocument, "斟酌笔记/外来.md", "停在扫描上=\(stopsAtScan)")
            stuck?.release()
            gate.open()
        }
    }

    /// 旧账号的容器卡在第一次扫描上，这时换了账号：不等旧的，新账号的照常接上，旧的晚到了也不套上。
    func testSwitchingAccountsDoesNotWaitForTheOldContainer() async throws {
        let env = try makeEnvironment(cloud: ["旧稿.md": ""])
        let next = try makeFolder(env, "新容器/Documents", ["新稿.md": ""]).deletingLastPathComponent()
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let stuck = try await StuckFolder(env.cloudDocuments)
        let gate = CloudGate(env.container)
        let app = makeApp(env, cloud: gate)
        try await waitUntil { app.store.isICloudContainerAvailable }
        gate.switchAccount(to: "account-B", container: next)
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        try await waitUntil { app.store.isFile("iCloud://新稿.md") || app.shared.isICloudRecoveredAwaitingReload }
        if app.shared.isICloudRecoveredAwaitingReload {
            try await waitUntil { app.canReload }
            await app.shared.reloadFrozenICloudSessions()
        }
        try await waitUntil { app.store.isFile("iCloud://新稿.md") }
        stuck.release()
        await app.store.rescan(.iCloud)
        XCTAssertEqual(app.store.files.filter(\.isInICloud), ["iCloud://新稿.md"])
    }

    /// 没存的字还等着 iCloud 接上，这时账号读不出、整块冻结：恢复成冻结的页，不是和原件断开的只读页；
    /// 账号回来、重新载入以后接着写，存得进原件。
    func testDraftWaitingForICloudFreezesInsteadOfDetaching() async throws {
        let env = try makeEnvironment(cloud: ["云稿.md": "# 云\n"])
        try await firstRun(env, cloud: true) { window in
            window.openFile("iCloud://云稿.md")
            let session = try XCTUnwrap(window.documentSession(for: "iCloud://云稿.md"))
            try await self.waitUntil { session.isLoaded }
            session.applyExternalBatchReplacement("没存的字")
            _ = await session.backUpNow()?.value
        }
        let gate = CloudGate(env.container, isOpen: false)
        let app = makeApp(env, cloud: gate)
        try await waitUntil { !app.shared.scanningBackups }
        XCTAssertTrue(app.shared.waitingForBackup(of: "iCloud://云稿.md"))
        gate.switchAccount(to: nil, container: env.container)
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        try await waitUntil { app.window.existingSession(for: app.window.currentTab)?.isLoaded == true }
        let session = try XCTUnwrap(app.window.existingSession(for: app.window.currentTab))
        XCTAssertTrue(session.isFrozen)
        XCTAssertFalse(session.isDetached)
        XCTAssertEqual(session.currentText, "没存的字")
        gate.switchAccount(to: "account-A", container: env.container)
        gate.open()
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        try await waitUntil { app.canReload }
        await app.shared.reloadFrozenICloudSessions()
        try await waitUntil { session.canEdit }
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: env.cloudDocuments.appending(path: "云稿.md"), encoding: .utf8), "没存的字\n")
    }

    /// iCloud 还没接上就冻结了，同一个账号回来、重新载入：云端的文稿是陆续回来的，这时没有不等于没了，记录都留着；
    /// 下次启动照常接上，才清。
    func testSameAccountComingBackKeepsRecordsUntilTheNextLaunch() async throws {
        let env = try makeEnvironment(cloud: ["云稿.md": "", "没了.md": ""])
        try await firstRun(env, cloud: true) { window in
            for path in ["iCloud://没了.md", "iCloud://云稿.md"] as [WorkspacePath] { window.openFile(path, inNewTab: true) }
        }
        try FileManager.default.removeItem(at: env.cloudDocuments.appending(path: "没了.md"))
        do {
            let gate = CloudGate(env.container, isOpen: false)
            let app = makeApp(env, cloud: gate)
            gate.switchAccount(to: nil, container: env.container)
            NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
            XCTAssertTrue(app.shared.isICloudFrozen)
            gate.switchAccount(to: "account-A", container: env.container)
            gate.open()
            NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
            try await waitUntil { app.canReload }
            await app.shared.reloadFrozenICloudSessions()
            try await waitUntil { app.store.stage(of: .iCloud) == .complete }
            await app.store.rescan(.iCloud)
            XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), ["iCloud://没了.md", "iCloud://云稿.md"])
            XCTAssertEqual(app.shared.recent.filter(\.isInICloud).count, 2)
            app.window.saveTabs()
        }
        let app = makeApp(env, cloud: CloudGate(env.container))
        try await waitUntil { app.window.tabs.compactMap(\.documentPath) == ["iCloud://云稿.md"] }
        XCTAssertEqual(app.shared.recent.filter(\.isInICloud), ["iCloud://云稿.md"])
    }

    /// 冻结的时候没有开着 iCloud 的页，同一个账号回来就自动解冻，不经过「重新载入」；文稿还没回来，最近项目、最近关闭同样留着。
    /// 重新载入以后又重新连接一次，也不清。
    func testSameAccountReconnectingNeverDropsRecords() async throws {
        let env = try makeEnvironment(cloud: ["甲.md": "", "乙.md": ""])
        try await firstRun(env, cloud: true) { window in
            for path in ["iCloud://甲.md", "iCloud://乙.md"] as [WorkspacePath] { window.openFile(path, inNewTab: true) }
            for _ in 0..<2 {
                let count = window.recentlyClosed.count
                window.closeTab(window.selectedID)
                try await self.waitUntil { window.recentlyClosed.count == count + 1 }
            }
        }
        for name in ["甲.md", "乙.md"] { try FileManager.default.removeItem(at: env.cloudDocuments.appending(path: name)) }
        let gate = CloudGate(env.container, account: nil)
        let app = makeApp(env, cloud: gate)
        XCTAssertTrue(app.shared.isICloudFrozen)
        gate.switchAccount(to: "account-A", container: env.container)
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        try await waitUntil { app.store.stage(of: .iCloud) == .complete }
        for _ in 0..<2 {
            await app.store.rescan(.iCloud)
            XCTAssertEqual(app.shared.recent.filter(\.isInICloud).count, 2)
            XCTAssertEqual(app.window.recentlyClosed.count, 2)
            app.sync?.refreshContainer()
            XCTAssertTrue(app.sync?.state.isLoading == true)
            try await waitUntil { app.sync?.state.isAvailable == true && app.store.stage(of: .iCloud) == .complete }
        }
    }

    /// 账号刚退出、通知还没到，容器已经空了，第一次扫描这时才回来：记录不清。
    func testRecordsStayIfTheAccountIsAlreadyGone() async throws {
        let env = try makeEnvironment(cloud: ["云稿.md": ""])
        try await firstRun(env, cloud: true) { $0.openFile("iCloud://云稿.md") }
        try FileManager.default.removeItem(at: env.cloudDocuments.appending(path: "云稿.md"))
        let stuck = try await StuckFolder(env.cloudDocuments)
        let gate = CloudGate(env.container)
        let app = makeApp(env, cloud: gate)
        try await waitUntil { app.store.isICloudContainerAvailable }
        gate.switchAccount(to: nil, container: env.container)
        stuck.release()
        try await waitUntil { app.store.stage(of: .iCloud) == .complete }
        XCTAssertEqual(app.window.currentDocument, "iCloud://云稿.md")
        XCTAssertTrue(app.shared.recent.contains("iCloud://云稿.md"))
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        XCTAssertTrue(app.shared.isICloudFrozen)
        XCTAssertEqual(app.window.currentDocument, "iCloud://云稿.md")
        XCTAssertTrue(app.shared.recent.contains("iCloud://云稿.md"))
    }

    /// 换了账号，重新载入时新容器还有列不出的地方：以后列得出了再清，当前页照样留着原来的路径。
    func testPageOfTheOldAccountStaysEvenIfCheckedLater() async throws {
        let env = try makeEnvironment(cloud: ["旧稿.md": ""])
        let next = try makeFolder(env, "新容器/Documents", ["新稿.md": ""])
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let gate = CloudGate(env.container)
        let app = makeApp(env, cloud: gate)
        try await waitUntil { app.store.isFile("iCloud://旧稿.md") }
        app.window.openFile("iCloud://旧稿.md")
        try await waitUntil { app.window.documentSession(for: "iCloud://旧稿.md")?.isLoaded == true }
        gate.switchAccount(to: "account-B", container: next.deletingLastPathComponent())
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        try await waitUntil { app.canReload }
        try setListable(next, false)
        await app.shared.reloadFrozenICloudSessions()
        XCTAssertEqual(app.store.stage(of: .iCloud), .incomplete)
        XCTAssertTrue(app.shared.recent.contains("iCloud://旧稿.md"))
        try setListable(next, true)
        await app.store.rescan(.iCloud)
        XCTAssertFalse(app.shared.recent.contains("iCloud://旧稿.md"))
        XCTAssertEqual(app.window.currentDocument, "iCloud://旧稿.md")
        XCTAssertEqual(app.window.placeholder(for: "iCloud://旧稿.md"), .missing)
    }

    // MARK: - 读不出不等于空

    /// 容器里的文稿目录整个被删了：是没有了，不是读不出。打开着的那篇照常和原件断开，可以另存，不停在核对里。
    func testDeletedICloudFolderIsEmptyNotUnreadable() async throws {
        let env = try makeEnvironment(cloud: ["云稿.md": "# 云\n"])
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let app = makeApp(env, cloud: CloudGate(env.container))
        try await waitUntil { app.store.isFile("iCloud://云稿.md") }
        app.window.openFile("iCloud://云稿.md")
        let session = try XCTUnwrap(app.window.documentSession(for: "iCloud://云稿.md"))
        try await waitUntil { session.isLoaded }
        session.applyExternalBatchReplacement("没存的字")
        try FileManager.default.removeItem(at: env.cloudDocuments)
        await app.store.rescan(.iCloud)
        XCTAssertEqual(app.store.stage(of: .iCloud), .complete)
        try await waitUntil { session.isDetached }
        XCTAssertEqual(session.currentText, "没存的字")
    }

    /// 「资料」打得开、却列不出里面有什么：标签页、最近项目、最近关闭、收藏和没存的字都留着，不说已移动或删除。
    /// 又列得出了：没存的字接着写，真的没有了的那几条去掉。
    func testFolderThatCannotBeListedIsNotEmpty() async throws {
        let env = try makeEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n", "没了.md": "", "关了.md": ""])
        try await firstRun(env) { window in
            try await self.pick(folder, in: window)
            for name in ["没了.md", "稿.md", "关了.md"] { window.openFile("External://资料/\(name)", inNewTab: true) }
            window.toggleFavorite("External://资料/稿.md")
            window.closeTab(window.selectedID)
            try await self.waitUntil { window.recentlyClosed.count == 1 }
            let session = try XCTUnwrap(window.documentSession(for: "External://资料/稿.md"))
            try await self.waitUntil { session.isLoaded }
            session.applyExternalBatchReplacement("没存的字")
            _ = await session.backUpNow()?.value
        }
        for name in ["没了.md", "关了.md"] { try FileManager.default.removeItem(at: folder.appending(path: name)) }
        try setListable(folder, false)
        let app = makeApp(env)
        await app.store.rescanAllWorkspacesAsync()
        try await waitUntil { !app.shared.scanningBackups }
        XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), ["External://资料/没了.md", "External://资料/稿.md"])
        XCTAssertEqual(app.window.recentlyClosed.compactMap(\.documentPath), ["External://资料/关了.md"])
        XCTAssertEqual(app.shared.recent.filter(\.isExternal).count, 3)
        XCTAssertEqual(app.shared.favorites, ["External://资料/稿.md"])
        XCTAssertNil(app.window.toastMessage)
        XCTAssertNil(app.window.documentSession(for: "External://资料/稿.md"), "不知道原件怎么了，先不接回来，更不能成了只读页")
        XCTAssertEqual(app.window.placeholder(for: "External://资料/稿.md"), .unreadable)
        XCTAssertEqual(tap(app.window) { $0.openFile("External://资料/没了.md") }, "暂时无法访问“没了.md”所在的文件夹")
        XCTAssertFalse(app.window.favoriteStatus(of: "External://资料/稿.md").isDimmed)

        try setListable(folder, true)
        await app.store.rescanAllWorkspacesAsync()
        XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), ["External://资料/稿.md"])
        XCTAssertEqual(app.window.recentlyClosed, [])
        XCTAssertEqual(app.shared.recent.filter(\.isExternal), ["External://资料/稿.md"])
        let tab = try XCTUnwrap(app.window.tabs.first { $0.documentPath == "External://资料/稿.md" })
        try await waitUntil { app.window.documentSession(for: "External://资料/稿.md", tabID: tab.id)?.isLoaded == true }
        let session = try XCTUnwrap(app.window.existingSession(for: tab))
        try await waitUntil { session.canEdit }
        XCTAssertEqual(session.currentText, "没存的字")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
    }

    /// iCloud 容器接上了、却列不出里面有什么：同样都留着，列得出了再对。
    func testICloudThatCannotBeListedIsNotEmpty() async throws {
        let env = try makeEnvironment(cloud: ["云稿.md": "# 云\n", "没了.md": ""])
        try await firstRun(env, cloud: true) { window in
            for path in ["iCloud://没了.md", "iCloud://云稿.md"] as [WorkspacePath] { window.openFile(path, inNewTab: true) }
        }
        try FileManager.default.removeItem(at: env.cloudDocuments.appending(path: "没了.md"))
        try setListable(env.cloudDocuments, false)
        let app = makeApp(env, cloud: CloudGate(env.container))
        try await waitUntil { app.store.isICloudContainerAvailable }
        await app.store.rescan(.iCloud)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), ["iCloud://没了.md", "iCloud://云稿.md"])
        XCTAssertEqual(app.shared.recent.filter(\.isInICloud).count, 2)
        app.window.toggleFavorite("iCloud://云稿.md")
        XCTAssertFalse(app.window.favoriteStatus(of: "iCloud://云稿.md").isDimmed)
        XCTAssertEqual(tap(app.window) { $0.openFavorite("iCloud://云稿.md", usesSidebar: false) }, "暂时无法访问“云稿.md”所在的文件夹")
        try setListable(env.cloudDocuments, true)
        await app.store.rescan(.iCloud)
        try await waitUntil { app.window.tabs.compactMap(\.documentPath) == ["iCloud://云稿.md"] }
        XCTAssertEqual(app.shared.recent.filter(\.isInICloud), ["iCloud://云稿.md"])
    }

    /// 只有一个子文件夹列不出：正开着的那一篇不当成被移走；里面的字照样存得进。
    func testUnlistableSubfolderIsNotADeletion() async throws {
        let env = try makeEnvironment()
        let folder = try makeFolder(env, "外面/资料", [:])
        let inner = try makeFolder(env, "外面/资料/里面", ["稿.md": "# 稿\n"])
        let app = makeApp(env)
        try await pick(folder, in: app.window)
        app.window.openFile("External://资料/里面/稿.md")
        let session = try XCTUnwrap(app.window.documentSession(for: "External://资料/里面/稿.md"))
        try await waitUntil { session.isLoaded }
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: inner.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: inner.path) }
        await app.store.rescanAllWorkspacesAsync()
        XCTAssertFalse(session.isCheckingExternalRemoval)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(session.isDetached)
        session.applyExternalBatchReplacement("接着写")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: inner.path)
        XCTAssertEqual(try String(contentsOf: inner.appending(path: "稿.md"), encoding: .utf8), "接着写\n")
    }

    // MARK: - 用不了的那一份

    /// 用着的时候外接盘拔了，接着 iCloud 有了结果：iCloud 只对自己那一份，盘上的最近项目、最近关闭不清。
    func testICloudArrivingLeavesTheUnpluggedFolderAlone() async throws {
        let env = try makeEnvironment(cloud: ["云稿.md": ""])
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let drive = try makeFolder(env, "外面/盘", ["稿.md": "", "关了.md": ""])
        let gate = CloudGate(env.container, isOpen: false)
        let app = makeApp(env, cloud: gate)
        try await pick(drive, in: app.window)
        for name in ["稿.md", "关了.md"] { app.window.openFile("External://盘/\(name)", inNewTab: true) }
        app.window.closeTab(app.window.selectedID)
        try await waitUntil { app.window.recentlyClosed.count == 1 }
        env.unplug(drive)
        await app.store.rescan(touching: Set(app.store.indexParts.filter { $0 != .iCloud }))
        gate.open()
        try await waitUntil { app.store.isFile("iCloud://云稿.md") }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(app.shared.recent.filter(\.isExternal).count, 2)
        XCTAssertEqual(app.window.recentlyClosed.count, 1)
        env.plug(drive)
        await app.store.rescan(touching: Set(app.store.indexParts))
        XCTAssertEqual(app.shared.recent.filter(\.isExternal).count, 2)
    }

    /// 盘上的文件夹先是列不出，接着盘拔了，地址上什么都没有：同样不当成空的，记录都留着；插回来、列得出了照常打开。
    func testUnpluggingBeforeTheFirstListingKeepsRecords() async throws {
        let env = try makeEnvironment()
        let drive = try makeFolder(env, "外面/盘", ["稿.md": "# 稿\n"])
        try await firstRun(env) { window in
            try await self.pick(drive, in: window)
            window.openFile("External://盘/稿.md")
        }
        try setListable(drive, false)
        let app = makeApp(env)
        await app.store.rescanAllWorkspacesAsync()
        env.unplug(drive)
        await app.store.rescanAllWorkspacesAsync()
        XCTAssertEqual(app.store.stage(ofPath: "External://盘/稿.md"), .incomplete)
        XCTAssertEqual(app.window.currentDocument, "External://盘/稿.md")
        XCTAssertTrue(app.shared.recent.contains("External://盘/稿.md"))
        env.plug(drive)
        try setListable(drive, true)
        await app.store.rescanAllWorkspacesAsync()
        try await waitUntil { app.window.documentSession(for: "External://盘/稿.md")?.isLoaded == true }
    }

    /// 启动时盘没插着，那一行等重新授权，记录都留着。插上以后自己接回来，这时才看哪些真的没有了，不用重启。
    func testRecordsAreCheckedOnceTheDriveComesBack() async throws {
        let env = try makeEnvironment()
        let drive = try makeFolder(env, "外面/盘", ["稿.md": "# 稿\n", "没了.md": "", "关了.md": ""])
        try await firstRun(env) { window in
            try await self.pick(drive, in: window)
            for name in ["没了.md", "稿.md", "关了.md"] { window.openFile("External://盘/\(name)", inNewTab: true) }
            window.closeTab(window.selectedID)
            try await self.waitUntil { window.recentlyClosed.count == 1 }
        }
        for name in ["没了.md", "关了.md"] { try FileManager.default.removeItem(at: drive.appending(path: name)) }
        env.unplug(drive)
        let app = makeApp(env)
        await app.store.rescanAllWorkspacesAsync()
        XCTAssertEqual(app.store.workspace(at: "External://盘")?.bookmarkNeedsReauth, true)
        XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), ["External://盘/没了.md", "External://盘/稿.md"])
        XCTAssertEqual(app.window.recentlyClosed.count, 1)
        env.plug(drive)
        await app.store.rescanAllWorkspacesAsync()
        XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), ["External://盘/稿.md"])
        XCTAssertEqual(app.window.toastMessage, "找不到上次打开的“没了.md”，可能已被移动或删除")
        XCTAssertEqual(app.window.recentlyClosed, [])
        XCTAssertEqual(app.shared.recent.filter(\.isExternal), ["External://盘/稿.md"])
        try await waitUntil { app.window.documentSession(for: "External://盘/稿.md")?.isLoaded == true }
    }

    /// 那一行等重新授权，用户重新选了一个文件夹，却不是原来那个：里面没有不能说明原来的没了，记录都留着；
    /// 再选回原来的，照常打开。
    func testPickingAnotherFolderDoesNotDropTheOldRecords() async throws {
        let env = try makeEnvironment()
        let papers = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n", "关了.md": ""]), other = try makeFolder(env, "别处/资料", ["别的.md": ""])
        try await firstRun(env) { window in
            try await self.pick(papers, in: window)
            for name in ["稿.md", "关了.md"] { window.openFile("External://资料/\(name)", inNewTab: true) }
            window.closeTab(window.selectedID)
            try await self.waitUntil { window.recentlyClosed.count == 1 }
        }
        env.ledger.revokeBookmarks(for: papers)
        let app = makeApp(env)
        await app.store.rescanAllWorkspacesAsync()
        for (folder, name) in [(other, "别的.md"), (papers, "稿.md")] {
            let row = try XCTUnwrap(app.store.workspaces.first(where: \.isExternalBookmark))
            app.window.revealTarget = nil
            app.window.mountFolder(url: folder, replacingWorkspaceID: row.id)
            try await waitUntil { app.store.isFile("External://资料/\(name)") && app.window.revealTarget != nil }
            await app.store.rescanAllWorkspacesAsync()
            XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), ["External://资料/稿.md"], name)
            XCTAssertEqual(app.window.recentlyClosed.count, 1, name)
            XCTAssertEqual(app.shared.recent.filter(\.isExternal).count, 2, name)
            XCTAssertNil(app.window.toastMessage)
        }
        try await waitUntil { app.window.documentSession(for: "External://资料/稿.md")?.isLoaded == true }
    }

    /// 原件在外面删了，没存的字还在备份里，窗口却还没显示、备份还没接回来：扫描先完，那一页也不换成起始页，不说已移动或删除，
    /// 字就接回在那一页上。
    func testPageWithUnsavedTextIsKeptUntilItsBackupIsRestored() async throws {
        let env = try makeEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["稿.md": "# 稿\n"])
        try await firstRun(env) { window in
            try await self.pick(folder, in: window)
            window.openFile("External://资料/稿.md")
            let session = try XCTUnwrap(window.documentSession(for: "External://资料/稿.md"))
            try await self.waitUntil { session.isLoaded }
            session.applyExternalBatchReplacement("没存的字")
            _ = await session.backUpNow()?.value
        }
        try FileManager.default.removeItem(at: folder.appending(path: "稿.md"))
        let app = LaunchedApp(env, waitsForPresentation: true)
        let tab = try XCTUnwrap(app.window.tabs.first { $0.documentPath == "External://资料/稿.md" })
        await app.store.rescanAllWorkspacesAsync()
        try await waitUntil { !app.shared.scanningBackups }
        await app.store.rescanAllWorkspacesAsync()
        XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), ["External://资料/稿.md"])
        XCTAssertTrue(app.shared.recent.contains("External://资料/稿.md"))
        XCTAssertNil(app.window.toastMessage)
        app.window.presentRecoveredDrafts()
        XCTAssertEqual(app.window.tabs.map(\.id), [tab.id])
        let session = try XCTUnwrap(app.window.existingSession(for: tab))
        try await waitUntil { session.isLoaded }
        XCTAssertEqual(session.currentText, "没存的字")
    }

    /// 文件夹列不出，里面没存的字还等着。用户替它重新选，选中了另一个已经打开的：两行并成一行，备份跟过去，没存的字接回来，
    /// 不写进那边的同名文稿。没等到就退出的，下次启动也认得。
    func testWaitingBackupFollowsAMerge() async throws {
        let env = try makeEnvironment()
        let one = try makeFolder(env, "外面/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "外面/文集", ["稿.md": "# 二\n"])
        let path: WorkspacePath = "External://资料/稿.md", target: WorkspacePath = "External://文集/稿.md"
        try await firstRun(env) { window in
            for folder in [one, two] { try await self.pick(folder, in: window) }
            window.openFile(path)
            let session = try XCTUnwrap(window.documentSession(for: path))
            try await self.waitUntil { session.isLoaded }
            session.applyExternalBatchReplacement("没存的字")
            _ = await session.backUpNow()?.value
        }
        try setListable(one, false)
        let app = makeApp(env)
        await app.store.rescanAllWorkspacesAsync()
        try await waitUntil { !app.shared.scanningBackups }
        XCTAssertEqual(app.shared.waitingBackups.map(\.logicalPath), [path])
        app.window.mountFolder(url: two, replacingWorkspaceID: app.store.workspace(at: path.root)?.id)
        try await waitUntil { app.store.externalFolderNames == ["文集"] && app.shared.waitingBackups.isEmpty }
        XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), [target])
        let session = try XCTUnwrap(app.window.existingSession(for: app.window.currentTab))
        try await waitUntil { session.isLoaded }
        XCTAssertEqual(session.currentText, "没存的字")
        let isSaved = await session.flushSaveIfNeeded()
        XCTAssertFalse(isSaved)
        await app.shared.sessions.backups?.drain()
        let onDisk = await app.shared.sessions.backups?.list()
        XCTAssertEqual(onDisk?.map(\.logicalPath), [target])
        try setListable(one, true)
        for (folder, text) in [(one, "# 一\n"), (two, "# 二\n")] { XCTAssertEqual(try String(contentsOf: folder.appending(path: "稿.md"), encoding: .utf8), text) }
    }

    /// 两个文件夹同名，后一个列不出，里面有没存的字。前一个移除了：备份照旧等着，列得出了接着写，存进原来那个文件夹。
    func testWaitingBackupStaysWhenAnotherFolderIsRemoved() async throws {
        let env = try makeEnvironment()
        let one = try makeFolder(env, "一/资料", ["稿.md": "# 一\n"]), two = try makeFolder(env, "二/资料", ["稿.md": "# 二\n"])
        let path: WorkspacePath = "External://资料 2/稿.md"
        try await firstRun(env) { window in
            for folder in [one, two] { try await self.pick(folder, in: window) }
            window.openFile(path)
            let session = try XCTUnwrap(window.documentSession(for: path))
            try await self.waitUntil { session.isLoaded }
            session.applyExternalBatchReplacement("没存的字")
            _ = await session.backUpNow()?.value
        }
        try setListable(two, false)
        let app = makeApp(env)
        await app.store.rescanAllWorkspacesAsync()
        try await waitUntil { !app.shared.scanningBackups }
        app.window.removeWorkspace(at: "External://资料")
        try await waitUntil { app.store.externalFolderNames == ["资料 2"] }
        XCTAssertEqual(app.shared.waitingBackups.map(\.logicalPath), [path])
        try setListable(two, true)
        await app.store.rescanAllWorkspacesAsync()
        XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), [path], "接回原来那一页，不另开")
        let session = try XCTUnwrap(app.window.existingSession(for: app.window.currentTab))
        try await waitUntil { session.isLoaded && session.canEdit }
        XCTAssertEqual(session.currentText, "没存的字")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: two.appending(path: "稿.md"), encoding: .utf8), "没存的字\n")
        XCTAssertEqual(try String(contentsOf: one.appending(path: "稿.md"), encoding: .utf8), "# 一\n")
    }

    /// 扫描比备份列表先到：还不知道哪几篇有没存的字，先不清；备份列出来以后自己接着清，不是就此不清了。
    /// 备份目录里放一份很大的坏记录，列起来比扫描慢。
    func testMissingRecordsAreDroppedOnceBackupsAreListed() async throws {
        let env = try makeEnvironment()
        let folder = try makeFolder(env, "外面/资料", ["稿.md": "", "没了.md": ""])
        try await firstRun(env) { window in
            try await self.pick(folder, in: window)
            for name in ["没了.md", "稿.md"] { window.openFile("External://资料/\(name)", inNewTab: true) }
        }
        try FileManager.default.removeItem(at: folder.appending(path: "没了.md"))
        let backups = env.root.appending(path: "Backups")
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let record = backups.appending(path: "\(UUID().uuidString).json")
        try Data().write(to: record)
        let handle = try FileHandle(forWritingTo: record)
        try handle.truncate(atOffset: 400 << 20)
        try handle.close()
        let app = makeApp(env)
        await app.store.rescanAllWorkspacesAsync()
        XCTAssertTrue(app.shared.scanningBackups, "备份先列完了，这条用例什么也没测")
        XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), ["External://资料/没了.md", "External://资料/稿.md"])
        try await waitUntil(timeout: 20) { !app.shared.scanningBackups }
        XCTAssertEqual(app.window.tabs.compactMap(\.documentPath), ["External://资料/稿.md"])
    }

    // MARK: - 辅助

    private func makeEnvironment(cloud: [String: String] = [:]) throws -> LaunchEnvironment {
        let env = try LaunchEnvironment()
        addTeardownBlock { env.cleanUp() }
        for (name, text) in cloud { try Data(text.utf8).write(to: env.cloudDocuments.appending(path: name)) }
        return env
    }

    private func makeApp(_ env: LaunchEnvironment, cloud: CloudGate? = nil) -> LaunchedApp { LaunchedApp(env, cloud: cloud) }

    private func makeFolder(_ env: LaunchEnvironment, _ path: String, _ files: [String: String]) throws -> URL {
        try env.makeFolder(path, files)
    }

    /// 账号标识读不出，又读到同一个：冻结，等用户重新载入。
    private func freezeAndRecover(_ app: LaunchedApp, _ gate: CloudGate, _ env: LaunchEnvironment) async throws {
        gate.switchAccount(to: nil, container: env.container)
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        XCTAssertTrue(app.shared.isICloudFrozen)
        gate.switchAccount(to: "account-A", container: env.container)
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        try await waitUntil { app.canReload }
    }

    private func setListable(_ folder: URL, _ listable: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: listable ? 0o755 : 0o300], ofItemAtPath: folder.path)
        if !listable { addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) } }
    }

    /// 上一次运行：开好、做完、退出，占着的访问都放掉。
    private func firstRun(
        _ env: LaunchEnvironment, cloud: Bool = false, _ work: @MainActor (WindowModel) async throws -> Void
    ) async throws {
        do {
            if cloud { env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey) }
            let app = makeApp(env, cloud: cloud ? CloudGate(env.container) : nil)
            if cloud { try await waitUntil { app.store.files.contains(where: \.isInICloud) } }
            try await work(app.window)
            app.window.saveTabs()
        }
        try await waitUntil { env.ledger.activeFolders.isEmpty }
    }

    /// 点一下，返回这一下出的提示。
    private func tap(_ window: WindowModel, _ action: (WindowModel) -> Void) -> String? {
        window.toastMessage = nil
        action(window)
        return window.toastMessage
    }

    /// 时限里做得完。没做完的报出来，不一直等着。
    private func finishes(
        _ name: String, within seconds: Double = 3, file: StaticString = #filePath, line: UInt = #line,
        _ work: @escaping @MainActor () async throws -> Void
    ) async throws {
        var result: Result<Void, any Error>?
        Task { @MainActor in
            do { try await work(); result = .success(()) } catch { result = .failure(error) }
        }
        for _ in 0..<Int(seconds * 50) where result == nil { try await Task.sleep(for: .milliseconds(20)) }
        guard let result else { return XCTFail("\(name)：一直等着", file: file, line: line) }
        if case .failure(let error) = result { XCTFail("\(name)：\(error)", file: file, line: line) }
    }
}

// MARK: - 和随机序列共用

/// 一台设备上的磁盘和偏好，几次启动共用。
@MainActor
final class LaunchEnvironment {
    let root: URL
    let documents: URL
    let container: URL
    let defaults: UserDefaults
    let ledger = FolderAccessLedger()
    private let suite = "mdmde.launch.\(UUID().uuidString)"
    var cloudDocuments: URL { container.appending(path: "Documents", directoryHint: .isDirectory) }

    init() throws {
        root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        container = root.appending(path: "容器", directoryHint: .isDirectory)
        defaults = MemoryDefaults()
        try FileManager.default.createDirectory(at: cloudDocuments, withIntermediateDirectories: true)
        _ = try makeFolder("Documents/斟酌笔记", ["本机.md": "# 本机\n"])
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }

    func makeFolder(_ path: String, _ files: [String: String]) throws -> URL {
        let folder = root.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: folder.appending(path: name)) }
        return folder
    }

    /// 外接盘拔了：地址上什么都没有，书签也解析不出。
    func unplug(_ folder: URL) {
        try? FileManager.default.moveItem(at: folder, to: away(folder))
        ledger.failBookmarkResolution(for: folder)
    }

    func plug(_ folder: URL) {
        try? FileManager.default.moveItem(at: away(folder), to: folder)
        ledger.failBookmarkResolution(for: folder, false)
    }

    private func away(_ folder: URL) -> URL { root.appending(path: "拔下的-\(folder.lastPathComponent)", directoryHint: .isDirectory) }
}

/// 开着的一次 App，一个主窗口。
@MainActor
struct LaunchedApp {
    let store: WorkspaceStore
    let sync: ICloudSyncService?
    let shared: SharedAppStore
    let window: WindowModel

    init(_ env: LaunchEnvironment, cloud: CloudGate? = nil, waitsForPresentation: Bool = false, usesRandomIDs: Bool = false) {
        store = WorkspaceStore(
            defaults: env.defaults, documentsDirectoryURL: env.documents, initialICloudState: cloud == nil ? nil : .loading,
            localDeviceName: "iPhone", trashItem: { try FileManager.default.removeItem(at: $0) },
            evictICloudDirectory: { _ in }, securityScope: env.ledger.system,
            newFolderID: usesRandomIDs ? { _ in UUID() } : TestFolderID.maker(env.defaults)
        )
        sync = cloud.map { cloud in
            ICloudSyncService(
                startsMetadataQuery: false, defaults: env.defaults, identityTokenData: { cloud.account },
                containerResolver: { _ in cloud.resolve() }
            )
        }
        shared = SharedAppStore(
            store: store, defaults: env.defaults, iCloudSync: sync,
            backupDirectory: env.root.appending(path: "Backups", directoryHint: .isDirectory)
        )
        window = WindowModel(shared: shared, isPrimaryWindow: true, waitsForPresentation: waitsForPresentation)
    }

    /// 恢复了、新的容器地址也换上了，「重新载入」点得动。
    var canReload: Bool { shared.isICloudRecoveredAwaitingReload && store.iCloudDocumentsDirectoryURL != nil }
}

/// 取 iCloud 容器地址：关着的时候一直不回来。
nonisolated final class CloudGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen: Bool
    private var container: URL?
    private var token: Data?

    init(_ container: URL?, account: String? = "account-A", isOpen: Bool = true) {
        self.container = container
        self.isOpen = isOpen
        token = account.map { Data($0.utf8) }
    }

    var account: Data? { condition.withLock { token } }

    func resolve() -> URL? {
        condition.withLock {
            // 用例早退了也不占着后台队列不放
            let deadline = Date().addingTimeInterval(holdLimit)
            while !isOpen, condition.wait(until: deadline) {}
            return container
        }
    }

    func open() { set { $0.isOpen = true } }
    func close() { set { $0.isOpen = false } }
    func switchAccount(to account: String?, container: URL?) {
        set { $0.token = account.map { Data($0.utf8) }; $0.container = container }
    }

    private func set(_ change: (CloudGate) -> Void) {
        condition.withLock { change(self); condition.broadcast() }
    }
}

/// 列不出目录，又有别的程序占着写，要列它只能等。`release` 以后恢复正常。
@MainActor
final class StuckFolder {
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

    isolated deinit { release() }
}
