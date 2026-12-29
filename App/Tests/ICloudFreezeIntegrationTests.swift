// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// R11「iCloud出问题整块冻结」App 级集成测试：
/// 覆盖双信号换号去重、账号标识不可读后同号恢复 vs 换号恢复、重启保持冻结、
/// 非冻结波动（下载失败/占位符）、手动关开关、冷启动连接中、多窗口共用一次重载、
/// 无窗口恢复横幅排队、「斟酌笔记」询问作废重问、以及冻结文件树/本地回落导入。
@MainActor
final class ICloudFreezeIntegrationTests: XCTestCase {

    private final class Box<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: T
        init(_ value: T) { self.storage = value }
        var value: T {
            get { lock.withLock { storage } }
            set { lock.withLock { storage = newValue } }
        }
    }

    /// 单文件导入定了云端落点以后iCloud冻结：选中已在工作区里的本地文稿仍原地打开，不报导入失败。
    func testDefaultPickerStillOpensIndexedLocalFileAfterFreeze() async throws {
        let d = try await auditDevice()
        let local = d.env.localDocs.appending(path: "本机稿.md")
        try Data("本机\n".utf8).write(to: local)
        await d.store.rescanAllWorkspacesAsync()
        let path = try XCTUnwrap(d.store.existingLogicalPath(forFileURL: local, incoming: true))
        d.shared.defaultCreateLocation = .iCloud
        d.win.requestImportDocument()
        let request = try XCTUnwrap(d.win.fileImporterRequest)
        XCTAssertTrue(request.targetsICloud)
        try await auditFreeze(d)
        d.win.handlePicked([local], for: request)
        try await waitUntil { d.win.currentDocument == path || d.win.pendingErrorAlert != nil }
        XCTAssertNil(d.win.pendingErrorAlert)
        XCTAssertEqual(d.win.currentDocument, path)
    }

    /// 身份已变、通知未到：指向现有文稿的链接照常打开；要新建的链接不弹询问，还问着的点了也不建稿。
    func testLinksDuringIdentityDriftOpenExistingButRefuseCreating() async throws {
        let d = try await auditDevice()
        try Data("[甲](甲.md) [新](新.md)".utf8).write(to: d.env.docsA.appending(path: "索引.md"))
        await d.store.rescanAllWorkspacesAsync()
        let index: WorkspacePath = "iCloud://索引.md"
        _ = try await open(index, in: d.win)
        d.win.openMarkdownLink("新.md", fromDocument: index)
        await d.win.linkLookup?.value
        let stale = try XCTUnwrap(d.win.pendingMissingLocalLink)
        XCTAssertNotNil(stale.cloudPermit)

        d.token.value = Data("account-B".utf8)
        d.win.openMarkdownLink("甲.md", fromDocument: index)
        try await waitUntil { d.win.currentDocument == "iCloud://甲.md" }

        d.win.toastMessage = nil
        d.win.openMarkdownLink("另.md", fromDocument: index)
        await d.win.linkLookup?.value
        XCTAssertEqual(d.win.toastMessage, "iCloud不可用，无法打开链接")
        XCTAssertEqual(d.win.dialogs.all.map(\.id), [stale.id])

        d.win.confirmMissingLink(stale)
        XCTAssertTrue(d.win.dialogs.all.isEmpty)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.env.docsA.appending(path: "新.md").path))
    }

    /// 换号以后留下的只读旧页，路径没变。里面指到 iCloud 里的链接不能打开、新建成新账号里同名的，两边的菜单、点按都一样；别的照常。
    func testLinksInAnOldPageDoNotReachTheNewAccount() async throws {
        let d = try await auditDevice()
        for (root, text) in [(d.env.docsA, "甲账号"), (d.env.docsB, "乙账号")] {
            let folder = root.appending(path: "笔记")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["旧稿.md", "同名.md"] { try Data("\(text)\n".utf8).write(to: folder.appending(path: name)) }
        }
        try Data("本机\n".utf8).write(to: d.env.localDocs.appending(path: "本机.md"))
        await d.store.rescanAllWorkspacesAsync()
        let path: WorkspacePath = "iCloud://笔记/旧稿.md"
        let page = try await open(path, in: d.win)
        page.applyExternalBatchReplacement("甲账号没存的字")
        let editor = page.editorController(for: d.win.windowID, preferences: d.win.editorPreferences)
        func follow(_ link: String) -> String? {
            d.win.pendingErrorAlert = nil
            editor.onOpenLink?(link, true)
            return d.win.pendingErrorAlert?.message
        }

        try await secondSwitchToB(d)
        XCTAssertTrue(page.isDetached)
        XCTAssertNil(d.win.mediaFolders(of: page).root, "预览里的图片也不从新账号里读")
        XCTAssertNil(d.win.mediaFolders(of: page).document)
        let tabs = d.win.tabs.map(\.id)
        for link in [
            "同名.md", "./同名", "/同名.md", "没有.md", "../甲.md", "../", "./", "iCloud://笔记/同名.md", "iCloud://", "icloud://笔记/同名.md", "iCloud:笔记/没有.md",
        ] {
            XCTAssertEqual(follow(link), "这篇文稿来自另一个Apple账户，链接“\(link)”指向那个账户的iCloud云盘。", link)
        }
        await d.win.linkLookup?.value
        XCTAssertNil(d.win.pendingMissingLocalLink)
        XCTAssertEqual(d.win.tabs.map(\.id), tabs, "一篇都没打开")

        // 指到别处的照常
        XCTAssertNil(follow("Local://本机.md"))
        try await waitUntil { d.win.currentDocument == "本机.md" }
        XCTAssertNil(follow("https://a.com"))
        XCTAssertEqual(d.win.dialogs.all.count, 1)
        // 新账号自己的那一篇，里面的链接照常打开
        let fresh = try await open("iCloud://笔记/同名.md", in: d.win, newTab: true)
        XCTAssertEqual(fresh.currentText, "乙账号\n")
        d.win.openMarkdownLink("旧稿.md", in: fresh, inNewTab: true)
        try await waitUntil { d.win.currentDocument == path }
        let own = try await loadedSession(path, in: d.win)
        XCTAssertEqual(own.currentText, "乙账号\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.env.docsB.appending(path: "笔记/没有.md").path))
    }

    /// 本机的文件夹叫「iCloud:笔记」，和 iCloud 没有关系：冻结、换号、关掉 iCloud 云盘，里面开着的照常写、照常存，不灰显、不收走。
    func testLocalFolderNamedLikeICloudIsNotFrozen() async throws {
        let d = try await auditDevice(), path = WorkspacePath(.local, ["iCloud:笔记", "甲.md"])
        let file = d.env.localDocs.appending(path: path.inner)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("本机\n".utf8).write(to: file)
        await d.store.rescanAllWorkspacesAsync()
        let cloud = try await open("iCloud://甲.md", in: d.win), local = try await open(path, in: d.win, newTab: true)
        d.win.toggleFavorite(path)
        func write(_ text: String) async throws {
            XCTAssertTrue(local.canEdit, text)
            local.applyExternalBatchReplacement(text)
            let saved = await local.flushSaveIfNeeded()
            XCTAssertTrue(saved, text)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text + "\n")
            XCTAssertTrue(d.store.isFile(path) && d.win.currentDocument == path && d.win.favorites == [path], text)
            XCTAssertFalse(d.win.isICloudItemDimmed(path) || d.store.isFrozenICloudPath(path), text)
        }
        try await auditFreeze(d)
        XCTAssertTrue(cloud.isFrozen)
        try await write("冻结着")
        try await secondSwitchToB(d)
        try await write("换号了")
        let error = await d.shared.disableICloudDrive()
        XCTAssertNil(error)
        try await write("关掉了")
        XCTAssertTrue(d.win.existingSession(for: d.win.currentTab) === local)
    }

    /// 同一个账号里原件被删了的旧页，相对链接照常打开。
    func testLinksInAPageWhoseFileWasDeletedStillWork() async throws {
        let d = try await auditDevice()
        try Data("[甲](甲.md)\n".utf8).write(to: d.env.docsA.appending(path: "索引.md"))
        await d.store.rescanAllWorkspacesAsync()
        let page = try await open("iCloud://索引.md", in: d.win)
        page.applyExternalBatchReplacement("没存的字")
        page.detach(.deletedRemotely)
        XCTAssertEqual(d.win.mediaFolders(of: page).document, d.env.docsA)
        d.win.openMarkdownLink("甲.md", in: page, inNewTab: true)
        try await waitUntil { d.win.currentDocument == "iCloud://甲.md" }
        XCTAssertNil(d.win.pendingErrorAlert)
    }

    private struct Env {
        let root: URL
        let localDocs: URL
        let containerA: URL
        let docsA: URL
        let containerB: URL
        let docsB: URL
        let backups: URL
        let defaults: UserDefaults
    }

    private func makeEnv(filesA: [String: String] = [:], filesB: [String: String] = [:]) throws -> Env {
        let suite = "mdmde.r11.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let localDocs = root.appending(path: "LocalDocuments", directoryHint: .isDirectory)
        let containerA = root.appending(path: "ContainerA", directoryHint: .isDirectory)
        let docsA = containerA.appending(path: "Documents", directoryHint: .isDirectory)
        let containerB = root.appending(path: "ContainerB", directoryHint: .isDirectory)
        let docsB = containerB.appending(path: "Documents", directoryHint: .isDirectory)
        let backups = root.appending(path: "Backups", directoryHint: .isDirectory)
        for dir in [localDocs, docsA, docsB] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        for (rel, text) in filesA {
            let url = docsA.appending(path: rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        for (rel, text) in filesB {
            let url = docsB.appending(path: rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let defaults = MemoryDefaults()
        defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
        return Env(
            root: root, localDocs: localDocs,
            containerA: containerA, docsA: docsA,
            containerB: containerB, docsB: docsB,
            backups: backups, defaults: defaults
        )
    }

    private func open(_ path: WorkspacePath, in window: WindowModel, newTab: Bool = false) async throws -> DocumentSession {
        window.openFile(path, inNewTab: newTab)
        let session = try XCTUnwrap(window.documentSession(for: path))
        try await waitUntil { session.isLoaded }
        return session
    }

    // 失败情况 2：NSUbiquityIdentityDidChange 与 KVS AccountChange 两种先后顺序均同步冻结并去重
    func testDualAccountChangeSignalsDeduplicateInBothOrders() async throws {
        for kvsFirst in [true, false] {
            let env = try makeEnv(
                filesA: ["甲.md": "账号甲原文\n"],
                filesB: ["甲.md": "账号乙原文\n"]
            )
            let tokenA = Data("account-A".utf8)
            let tokenB = Data("account-B".utf8)
            let accountBox = Box<Data?>(tokenA)
            let containerBox = Box<URL?>(env.containerA)
            let kv = InMemoryCloudKVStore()

            let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
            let sync = ICloudSyncService(
                startsMetadataQuery: false,
                defaults: env.defaults,
                identityTokenData: { accountBox.value },
                containerResolver: { _ in containerBox.value }
            )
            let prefSync = CloudPreferencesSync(
                cloudStore: kv, defaults: env.defaults, deviceFamily: .phone, accountIdentity: { accountBox.value }
            )
            let shared = SharedAppStore(
                store: store, defaults: env.defaults, iCloudSync: sync, preferencesSync: prefSync, backupDirectory: env.backups
            )
            let win = WindowModel(shared: shared, isPrimaryWindow: false)
            try await waitUntil { store.isFile("iCloud://甲.md") }

            let draft = try await open("iCloud://甲.md", in: win)
            draft.applyExternalBatchReplacement("旧账号未存字")
            // 总览卡片上的画面只按路径认。乙开着标签页，但没去看过
            win.tabs.append(BrowserTab(page: .document("iCloud://乙.md")))
            func takePictures() {
                for tab in win.tabs { win.setThumbnail(TabThumbnail(image: UIImage(), page: tab.currentPage), for: tab.id) }
                // 侧滑垫底的画面，iCloud 和本机各一张
                let picture = PagePicture(image: UIImage(), frame: .zero, hasEdgeEffect: false, facts: PageFacts(
                    session: draft.id, textRevision: 0, scroll: [], layout: PageLayout(),
                    preferences: win.editorPreferences, bodySize: 0, remoteMedia: .blocked
                ))
                for path in ["iCloud://甲.md", "斟酌笔记/甲.md"] as [WorkspacePath] {
                    shared.pagePictures.insert(picture, bytes: 1, for: PagePictureKey(
                        window: win.windowID, entry: TabHistoryEntry(page: .document(path), display: .edit)
                    ))
                }
            }
            takePictures()

            // 切换底层账号并按 kvsFirst 顺序依次送达两条信号
            accountBox.value = tokenB
            containerBox.value = env.containerB
            if kvsFirst {
                prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
                XCTAssertTrue(shared.isICloudFrozen, "KVS先到必须同步冻结")
                XCTAssertTrue(draft.isFrozen && draft.document.isWriteBlocked)
                let genAfterFirst = shared.iCloudFreeze.freezeGeneration
                sync.onIdentityDidChange?()
                XCTAssertEqual(shared.iCloudFreeze.freezeGeneration, genAfterFirst, "第二个信号必须去重")
            } else {
                sync.onIdentityDidChange?()
                XCTAssertTrue(shared.isICloudFrozen, "Identity先到必须同步冻结")
                XCTAssertTrue(draft.isFrozen && draft.document.isWriteBlocked)
                let genAfterFirst = shared.iCloudFreeze.freezeGeneration
                prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
                XCTAssertEqual(shared.iCloudFreeze.freezeGeneration, genAfterFirst, "第二个信号必须去重")
            }

            sync.refreshContainer(reportUnchanged: true)
            try await waitUntil { shared.isICloudRecoveredAwaitingReload }
            XCTAssertEqual(shared.iCloudRecoveryKind, .accountChanged)
            XCTAssertTrue(win.tabSnapshots.isEmpty, "旧账号的画面不能留给新账号里同名的文稿")
            XCTAssertEqual(shared.pagePictures.count, 1, "侧滑垫底的也一样，只留本机的")
            // 冻结期间还看得到旧稿，又拍了一张
            takePictures()

            await shared.reloadFrozenICloudSessions()
            XCTAssertTrue(win.tabSnapshots.isEmpty, "重新载入以后也不能留着")
            XCTAssertEqual(shared.pagePictures.count, 1)
            XCTAssertFalse(shared.isICloudFrozen)
            XCTAssertTrue(draft.isDetached, "换号后脏稿成只读页，绝不写进新账号")
            XCTAssertEqual(draft.currentText, "旧账号未存字")
            XCTAssertEqual(try String(contentsOf: env.docsB.appending(path: "甲.md"), encoding: .utf8), "账号乙原文\n")
        }
    }

    // 失败情况 3：账号标识读不出期间保留已确认账号，读回后分辨同账号恢复 vs 换号恢复
    func testUnreadableIdentityPreservesConfirmedAccountAndDistinguishesSameAccountVsSwitch() async throws {
        let tokenA = Data("account-A".utf8)
        let tokenB = Data("account-B".utf8)
        for switchToB in [false, true] {
            let env = try makeEnv(
                filesA: ["甲.md": "原文\n"],
                filesB: ["甲.md": "原文\n"]
            )
            let accountBox = Box<Data?>(tokenA)
            let containerBox = Box<URL?>(env.containerA)

            let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
            let sync = ICloudSyncService(
                startsMetadataQuery: false,
                defaults: env.defaults,
                identityTokenData: { accountBox.value },
                containerResolver: { _ in containerBox.value }
            )
            let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: sync, backupDirectory: env.backups)
            let win = WindowModel(shared: shared, isPrimaryWindow: false)
            try await waitUntil { store.isFile("iCloud://甲.md") }
            XCTAssertEqual(env.defaults.data(forKey: ICloudSyncService.lastIdentityTokenDefaultsKey), tokenA)

            let draft = try await open("iCloud://甲.md", in: win)
            draft.applyExternalBatchReplacement("读不出前的输入")
            win.setThumbnail(TabThumbnail(image: UIImage(), page: win.currentPage), for: win.selectedID)

            // 账号标识暂时读不出：冻结，但绝不擦掉已确认账号
            accountBox.value = nil
            sync.onIdentityDidChange?()
            sync.refreshContainer(reportUnchanged: true)
            try await waitUntil { shared.isICloudFrozen && store.iCloudState == .unavailable(.notSignedIn) }
            XCTAssertEqual(win.textSearchGaps, ["iCloud不可用，里面的文稿没有查找。"], "全文搜索查不到冻结的文稿，要说")
            XCTAssertEqual(env.defaults.data(forKey: ICloudSyncService.lastIdentityTokenDefaultsKey), tokenA, "读不出时必须保留已确认账号")
            XCTAssertEqual(shared.iCloudFreeze.confirmedAccount, tokenA)
            XCTAssertTrue(draft.isFrozen)

            // 账号标识读回（同账号 A 或新账号 B）
            accountBox.value = switchToB ? tokenB : tokenA
            containerBox.value = switchToB ? env.containerB : env.containerA
            if switchToB {
                sync.onIdentityDidChange?()
            }
            sync.refreshContainer(reportUnchanged: true)
            try await waitUntil { shared.isICloudRecoveredAwaitingReload }
            XCTAssertEqual(shared.iCloudRecoveryKind, switchToB ? .accountChanged : .sameAccount)

            await shared.reloadFrozenICloudSessions()
            XCTAssertFalse(shared.isICloudFrozen)
            XCTAssertEqual(win.tabSnapshots.isEmpty, switchToB, "还是原来的账号，画面照用")
            if switchToB {
                XCTAssertTrue(draft.isDetached)
                XCTAssertEqual(try String(contentsOf: env.docsB.appending(path: "甲.md"), encoding: .utf8), "原文\n")
            } else {
                XCTAssertFalse(draft.isDetached)
                XCTAssertFalse(draft.isFrozen)
                XCTAssertTrue(draft.canEdit)
                XCTAssertEqual(draft.currentText, "读不出前的输入")
                let saved = await draft.flushSaveIfNeeded()
                XCTAssertTrue(saved)
                XCTAssertEqual(try String(contentsOf: env.docsA.appending(path: "甲.md"), encoding: .utf8), "读不出前的输入\n")
            }
        }
    }

    // 失败情况 5：冻结期间进程被杀，重启时 iCloud 仍不正常则冻结着显示，同账号恢复并点「重新载入」后接回原件
    func testRestartWhileStillAbnormalRestoresFrozenThenResumesOnSameAccountReload() async throws {
        let env = try makeEnv(filesA: ["甲.md": "初稿\n"])
        let tokenA = Data("account-A".utf8)
        let containerBox = Box<URL?>(env.containerA)

        let draftID: SessionID
        do {
            let store1 = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
            let sync1 = ICloudSyncService(
                startsMetadataQuery: false,
                defaults: env.defaults,
                identityTokenData: { tokenA },
                containerResolver: { _ in containerBox.value }
            )
            let shared1 = SharedAppStore(store: store1, defaults: env.defaults, iCloudSync: sync1, backupDirectory: env.backups)
            let win1 = WindowModel(shared: shared1, isPrimaryWindow: true)
            try await waitUntil { store1.isFile("iCloud://甲.md") }
            let draft = try await open("iCloud://甲.md", in: win1)
            draftID = draft.id
            draft.applyExternalBatchReplacement("重启前冻结的字")

            containerBox.value = nil
            sync1.refreshContainer()
            try await waitUntil { draft.isFrozen && shared1.isICloudFrozen }
            await shared1.sessions.backups?.drain()
        }

        // 重启：iCloud 仍然不可用
        let store2 = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
        let sync2 = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            identityTokenData: { tokenA },
            containerResolver: { _ in containerBox.value }
        )
        let shared2 = SharedAppStore(store: store2, defaults: env.defaults, iCloudSync: sync2, backupDirectory: env.backups)
        let win2 = WindowModel(shared: shared2, isPrimaryWindow: true)
        try await waitUntil { shared2.sessions.session(id: draftID)?.isLoaded == true }
        let restored = try XCTUnwrap(shared2.sessions.session(id: draftID))
        XCTAssertTrue(restored.isFrozen, "重启时仍不正常应恢复为冻结只读，不是永久断开")
        XCTAssertFalse(restored.isDetached)
        XCTAssertEqual(restored.currentText, "重启前冻结的字")
        XCTAssertTrue(win2.tabs.contains { win2.existingSession(for: $0) === restored })

        // 同一账号恢复正常并点「重新载入」
        containerBox.value = env.containerA
        sync2.refreshContainer()
        try await waitUntil { shared2.isICloudRecoveredAwaitingReload }
        XCTAssertEqual(shared2.iCloudRecoveryKind, .sameAccount)

        await shared2.reloadFrozenICloudSessions()
        XCTAssertFalse(shared2.isICloudFrozen)
        XCTAssertFalse(restored.isFrozen)
        XCTAssertTrue(restored.canEdit)
        XCTAssertEqual(restored.currentText, "重启前冻结的字")
        let flushed = await restored.flushSaveIfNeeded()
        XCTAssertTrue(flushed)
        XCTAssertEqual(try String(contentsOf: env.docsA.appending(path: "甲.md"), encoding: .utf8), "重启前冻结的字\n")
    }

    // 失败情况 7：占位符未下载与下载失败不算 iCloud 不正常，绝不触发整块冻结
    func testNonFreezingDownloadFailureAndPlaceholderDoNotFreezeICloud() async throws {
        let env = try makeEnv(filesA: ["已下载.md": "正常文稿\n"])
        try Data("placeholder".utf8).write(to: env.docsA.appending(path: ".未下载.md.icloud"))
        let tokenA = Data("account-A".utf8)
        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            initialICloudState: .loading,
            downloadUbiquitousItem: { _, _ in throw ICloudDownloadError.timedOut("未下载.md") }
        )
        let containerA = env.containerA
        let sync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            identityTokenData: { tokenA },
            containerResolver: { _ in containerA }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: sync, backupDirectory: env.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud://已下载.md") && store.isFile("iCloud://未下载.md") }

        let ready = try await open("iCloud://已下载.md", in: win)
        win.openFile("iCloud://未下载.md", inNewTab: true)
        let failed = try XCTUnwrap(win.documentSession(for: "iCloud://未下载.md"))
        try await waitUntil { failed.loadError != nil }

        XCTAssertFalse(shared.isICloudFrozen, "单篇占位符下载失败绝不触发整块冻结")
        XCTAssertTrue(ready.canEdit)
        ready.applyExternalBatchReplacement("照常编辑")
        let saved = await ready.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: env.docsA.appending(path: "已下载.md"), encoding: .utf8), "照常编辑\n")
    }

    // 失败情况 8：手动关闭「使用iCloud云盘」走关闭流程不经过冻结；干净直接关，有未存改动拦下
    func testManualDisableICloudDriveBypassesFreezeAndBlocksWhenDirty() async throws {
        let env = try makeEnv(filesA: ["甲.md": "原文\n"])
        let tokenA = Data("account-A".utf8)
        let store = WorkspaceStore(
            defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading,
            evictICloudDirectory: { _ in }
        )
        let containerA = env.containerA
        let sync = ICloudSyncService(
            startsMetadataQuery: false, defaults: env.defaults,
            identityTokenData: { tokenA }, containerResolver: { _ in containerA }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: sync, backupDirectory: env.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud://甲.md") }

        let doc = try await open("iCloud://甲.md", in: win)
        doc.hasExternalConflict = true
        let blocked = await shared.disableICloudDrive()
        XCTAssertNotNil(blocked)
        XCTAssertFalse(shared.isICloudFrozen, "手动关闭被挡下也不进冻结")

        doc.hasExternalConflict = false
        let error = await shared.disableICloudDrive()
        XCTAssertNil(error)
        XCTAssertEqual(store.iCloudState, .disabledByUser)
        XCTAssertFalse(shared.isICloudFrozen)
    }

    // 失败情况 9：冷启动连接中不算冻结、不弹恢复横幅，挂载窗口恢复持久化的云端标签页并在接上后自动打开可编辑
    func testColdStartConnectingAutoOpensWithoutRecoveryBanner() async throws {
        let env = try makeEnv(filesA: ["甲.md": "冷启动文稿\n"])
        let tokenA = Data("account-A".utf8)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }

        // 先写入上次会话持久化的云端标签页，验证冷启动恢复窗口时保持该页等待而不被清成起始页
        struct SeededTabsPayload: Encodable {
            let tabs: [BrowserTab]
            let selectedID: UUID
            let recentlyClosed: [BrowserTab]
        }
        let persistedTab = BrowserTab(page: .document("iCloud://甲.md"))
        let encodedTabs = try JSONEncoder().encode(
            SeededTabsPayload(tabs: [persistedTab], selectedID: persistedTab.id, recentlyClosed: [])
        )
        env.defaults.set(encodedTabs, forKey: "mdmde_openTabs_v2")

        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
        let containerA = env.containerA
        let sync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            identityTokenData: { tokenA },
            containerResolver: { _ in
                _ = gate.wait(timeout: .now() + holdLimit)
                return containerA
            }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: sync, backupDirectory: env.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: true)
        XCTAssertTrue(shared.isICloudColdStartConnecting)
        XCTAssertFalse(shared.isICloudFrozen)
        XCTAssertFalse(shared.isICloudRecoveredAwaitingReload)
        XCTAssertEqual(win.currentDocument, "iCloud://甲.md", "冷启动连接期间应保留持久化云端标签页")
        XCTAssertNil(win.documentSession(for: "iCloud://甲.md"), "容器接好前暂不打开会话")

        gate.signal()
        try await waitUntil { store.isFile("iCloud://甲.md") && !shared.isICloudColdStartConnecting }
        XCTAssertFalse(shared.isICloudFrozen)
        XCTAssertFalse(shared.isICloudRecoveredAwaitingReload, "首次冷启动接上不算恢复，不需点重新载入")
        XCTAssertEqual(win.currentDocument, "iCloud://甲.md")

        let session = try XCTUnwrap(win.documentSession(for: "iCloud://甲.md"))
        try await waitUntil { session.isLoaded }
        XCTAssertTrue(session.canEdit, "冷启动接上后自动打开的云端文稿应直接可编辑")
        XCTAssertEqual(session.currentText, "冷启动文稿\n")
    }

    // 失败情况 11 & 12：多窗口并发点击「重新载入」共用一次处理；冻结撤下「斟酌笔记」询问、重载后重问
    func testTwoWindowsShareSingleReloadAndDefaultFolderQuestionReasksAfterReload() async throws {
        let env = try makeEnv(filesA: ["甲.md": "甲原\n", "乙.md": "乙原\n"])
        env.defaults.set(false, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let tokenA = Data("account-A".utf8)
        let containerBox = Box<URL?>(env.containerA)

        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .disabledByUser)
        let sync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            identityTokenData: { tokenA },
            containerResolver: { _ in containerBox.value }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: sync, backupDirectory: env.backups)
        let win1 = WindowModel(shared: shared, isPrimaryWindow: false)
        let win2 = WindowModel(shared: shared, isPrimaryWindow: false)

        shared.enableICloudDrive()
        try await waitUntil { store.isFile("iCloud://甲.md") && shared.isAskingAboutICloudDefaultFolder }
        let oldQuestionID = try XCTUnwrap(shared.defaultFolderQuestionID)

        let s1 = try await open("iCloud://甲.md", in: win1)
        let s2 = try await open("iCloud://乙.md", in: win2)
        s1.applyExternalBatchReplacement("窗口一改动")

        // 冻结：撤下「斟酌笔记」询问，作废旧 ID
        containerBox.value = nil
        sync.refreshContainer()
        try await waitUntil { shared.isICloudFrozen && s1.isFrozen && s2.isFrozen }
        XCTAssertFalse(shared.isAskingAboutICloudDefaultFolder)
        XCTAssertNil(shared.answerICloudDefaultFolderQuestion(.createFolder, id: oldQuestionID))

        // 恢复：等待「重新载入」，此时还不重问
        containerBox.value = env.containerA
        sync.refreshContainer()
        try await waitUntil { shared.isICloudRecoveredAwaitingReload }
        XCTAssertFalse(shared.isAskingAboutICloudDefaultFolder)

        // 两个窗口并发点「重新载入」
        async let r1: Void = shared.reloadFrozenICloudSessions()
        async let r2: Void = shared.reloadFrozenICloudSessions()
        _ = await (r1, r2)

        XCTAssertFalse(shared.isICloudFrozen)
        XCTAssertFalse(s1.isFrozen)
        XCTAssertFalse(s2.isFrozen)
        XCTAssertTrue(s1.canEdit && s2.canEdit)
        XCTAssertEqual(s1.currentText, "窗口一改动")
        XCTAssertTrue(shared.isAskingAboutICloudDefaultFolder, "恢复重载后仍需要则重问「斟酌笔记」")
        XCTAssertNotEqual(shared.defaultFolderQuestionID, oldQuestionID)
    }

    // 失败情况 15：冻结期间文件树灰显快照、禁止 iCloud 写操作、导入回落本地、本地工作区照常工作
    func testFrozenFileTreeBlocksMutationsAndIncomingImportFallsBackToLocal() async throws {
        let env = try makeEnv(filesA: ["笔记/甲.md": "云端甲\n"])
        let tokenA = Data("account-A".utf8)
        let containerBox = Box<URL?>(env.containerA)

        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
        let sync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            identityTokenData: { tokenA },
            containerResolver: { _ in containerBox.value }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: sync, backupDirectory: env.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud://笔记/甲.md") }
        shared.defaultCreateLocation = .iCloud

        // 冻结
        containerBox.value = nil
        sync.refreshContainer()
        try await waitUntil { shared.isICloudFrozen }

        // 实时索引不含任何 iCloud 项，但文件树展示快照保留灰显结构
        XCTAssertFalse(store.isFile("iCloud://笔记/甲.md"))
        XCTAssertFalse(store.isFolder("iCloud://笔记"))
        XCTAssertNil(store.url(for: "iCloud://笔记/甲.md"))
        XCTAssertEqual(store.displayedWorkspaces(in: .iCloud).map(\.path), ["iCloud://笔记"])
        XCTAssertEqual(store.displayedChildren(of: "iCloud://笔记"), ["iCloud://笔记/甲.md"])
        XCTAssertTrue(win.isICloudItemDimmed("iCloud://笔记/甲.md"))

        // 不能在冻结态打开新 iCloud 文稿或新建/改名/删除 iCloud 项
        win.openFile("iCloud://笔记/甲.md")
        XCTAssertNil(win.currentDocument)
        XCTAssertEqual(win.toastMessage, "iCloud不可用，无法打开“甲.md”")
        do {
            _ = try await store.createDocument(in: WorkspacePath(.iCloud), named: "新稿")
            XCTFail("冻结期间不得在 iCloud 新建文稿")
        } catch {}

        // 默认新建位置与单文件导入自动回落到本地工作区
        XCTAssertEqual(win.effectiveDefaultCreateLocation, .local)
        let externalFile = env.root.appending(path: "外部单文件.md")
        try Data("# 外部内容\n".utf8).write(to: externalFile)
        let importedPath = try await store.receiveIncomingFile(url: externalFile, defaultLocation: .iCloud)
        XCTAssertFalse(importedPath.isInICloud, "冻结期间导入必须回落本地")
        XCTAssertTrue(store.isFile(importedPath))

        // 来自自家 iCloud 容器的单文件在冻结期间报错而不静默导入
        let ownCloudFile = env.docsA.appending(path: "笔记/甲.md")
        do {
            _ = try await store.receiveIncomingFile(url: ownCloudFile, defaultLocation: .iCloud)
            XCTFail("冻结期间自家 iCloud 容器文件应被拒绝")
        } catch is ICloudDriveDisabledError {}

        // 本地工作区完全不受冻结影响，照常新建、编辑与保存
        let localDoc = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "本地照常")
        let localSession = try await open(localDoc, in: win)
        XCTAssertTrue(localSession.canEdit)
        localSession.applyExternalBatchReplacement("冻结期间本地照常写作")
        let saved = await localSession.flushSaveIfNeeded()
        XCTAssertTrue(saved)
    }
}

extension ICloudFreezeIntegrationTests {
    private struct AuditDevice {
        let env: Env
        let store: WorkspaceStore
        let shared: SharedAppStore
        let win: WindowModel
        let sync: ICloudSyncService
        let prefs: CloudPreferencesSync
        let token: Box<Data?>
        let root: Box<URL?>
    }

    private func auditDevice() async throws -> AuditDevice {
        let e = try makeEnv(filesA: ["甲.md": "原文\n"], filesB: ["甲.md": "原文\n"])
        let token = Box<Data?>(Data("account-A".utf8))
        let root = Box<URL?>(e.containerA)
        let store = WorkspaceStore(defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading,
                                   downloadUbiquitousItem: { _, _ in throw ICloudDownloadError.timedOut("甲.md") })
        let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults,
                                     identityTokenData: { token.value }, containerResolver: { _ in root.value })
        let prefs = CloudPreferencesSync(cloudStore: InMemoryCloudKVStore(), defaults: e.defaults,
                                         deviceFamily: .phone, accountIdentity: { token.value })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, preferencesSync: prefs,
                                    backupDirectory: e.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud://甲.md") && store.stage(of: .iCloud) != .waiting }
        return AuditDevice(env: e, store: store, shared: shared, win: win, sync: sync, prefs: prefs, token: token, root: root)
    }

    private func auditFreeze(_ d: AuditDevice) async throws {
        d.root.value = nil
        d.sync.refreshContainer()
        try await waitUntil { d.shared.isICloudFrozen && d.store.iCloudState == .unavailable(.containerUnavailable) }
    }

    private func auditRecover(_ d: AuditDevice) async throws {
        d.root.value = d.env.containerA
        d.sync.refreshContainer()
        try await waitUntil { d.shared.isICloudRecoveredAwaitingReload && d.store.iCloudDocumentsDirectoryURL == d.env.docsA }
        await d.shared.reloadFrozenICloudSessions()
    }

    func testR11AuditLateKVSAfterReload() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        d.token.value = Data("account-B".utf8)
        d.root.value = d.env.containerB
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        XCTAssertTrue(s.isFrozen)
        try await waitUntil { d.shared.isICloudRecoveredAwaitingReload && d.store.iCloudDocumentsDirectoryURL == d.env.docsB }
        await d.shared.reloadFrozenICloudSessions()
        XCTAssertTrue(s.canEdit)
        s.applyExternalBatchReplacement("新账号刚写的字")
        let gen = d.shared.iCloudFreeze.freezeGeneration
        let originGen = d.shared.backupGeneration
        d.prefs.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
        d.sync.resumeMonitoring()
        XCTAssertEqual(d.shared.iCloudFreeze.freezeGeneration, gen)
        XCTAssertEqual(d.shared.backupGeneration, originGen)
        XCTAssertTrue(d.sync.state.isAvailable)
        XCTAssertTrue(s.canEdit, "同一轮换号的晚到KVS不能再冻结刚接上的新稿")
        XCTAssertTrue(d.store.isFile("iCloud://甲.md"))
    }

    func testR11AuditIdentityChangesAfterOriginSample() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        s.applyExternalBatchReplacement("属于甲账号的字")
        try await auditFreeze(d)
        await d.shared.sessions.backups?.drain()
        // 协调器即将读盘，容器复用相同路径、初稿字节相同，身份通知尚未投递。
        let gate = AuditPresenter(url: s.originalURL, writing: false) {
            d.token.value = Data("account-B".utf8)
        }
        NSFileCoordinator.addFilePresenter(gate)
        defer { NSFileCoordinator.removeFilePresenter(gate) }
        try await auditRecover(d)
        XCTAssertEqual(d.sync.currentIdentityTokenData(), Data("account-B".utf8))
        XCTAssertNil(d.sync.connectedAccount)
        XCTAssertFalse(s.canEdit, "不得接回旧稿")
        _ = await s.flushSaveIfNeeded()
        XCTAssertEqual(try String(contentsOf: d.env.docsA.appending(path: "甲.md"), encoding: .utf8), "原文\n")
        XCTAssertTrue(s.hasUnkeptChanges)
    }

    func testR11AuditOriginalWasReplacedWithIdenticalFile() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        s.applyExternalBatchReplacement("仅属于旧文件")
        try await auditFreeze(d)
        let url = d.env.docsA.appending(path: "甲.md")
        let old = try XCTUnwrap(d.shared.sessions.backupOrigin?("iCloud://甲.md", url)?.fileID)
        try FileManager.default.moveItem(at: url, to: d.env.root.appending(path: "移走.md"))
        try Data("原文\n".utf8).write(to: url)
        let new = try XCTUnwrap(d.shared.sessions.backupOrigin?("iCloud://甲.md", url)?.fileID)
        XCTAssertNotEqual(old, new)
        try await auditRecover(d)
        XCTAssertTrue(s.hasExternalConflict, "内容一样、文件换了：和重启恢复一样进冲突，由用户选")
        XCTAssertFalse(s.canEdit)
        _ = await s.flushSaveIfNeeded()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "原文\n")
    }

    func testR11AuditTimeoutIsNotDeletion() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        s.applyExternalBatchReplacement("离线输入")
        try await auditFreeze(d)
        let url = d.env.docsA.appending(path: "甲.md")
        try FileManager.default.moveItem(at: url, to: d.env.root.appending(path: "暂缺.md"))
        try Data("placeholder".utf8).write(to: ICloudPlaceholder.placeholderURL(forRealURL: url))
        try await auditRecover(d)
        XCTAssertEqual(s.currentText, "离线输入")
        XCTAssertFalse(s.isDetached, "下载超时不可确认为已移走")
        XCTAssertFalse(s.canEdit)
    }

    // 审计 11 补充：同批重载里单篇占位符下载超时保留原会话与备份待重试，其余正常文稿先行恢复可用。
    func testSingleTimeoutPlaceholderDoesNotBlockOtherFrozenDocumentReloadAndRetriesCleanly() async throws {
        let e = try makeEnv(filesA: ["正常.md": "正常原文\n", "超时.md": "超时原文\n"])
        let token = Box<Data?>(Data("account-A".utf8))
        let root = Box<URL?>(e.containerA)
        let shouldFailDownload = Box(true)
        let timeoutURL = e.docsA.appending(path: "超时.md")
        let backupOriginal = e.root.appending(path: "暂存超时原件.md")

        let store = WorkspaceStore(
            defaults: e.defaults,
            documentsDirectoryURL: e.localDocs,
            initialICloudState: .loading,
            downloadUbiquitousItem: { logicalURL, placeholderURL in
                if shouldFailDownload.value {
                    throw ICloudDownloadError.timedOut(logicalURL.lastPathComponent)
                }
                if let placeholderURL {
                    try? FileManager.default.removeItem(at: placeholderURL)
                }
                if FileManager.default.fileExists(atPath: backupOriginal.path) {
                    try FileManager.default.moveItem(at: backupOriginal, to: logicalURL)
                }
                return logicalURL
            }
        )
        let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults,
                                     identityTokenData: { token.value }, containerResolver: { _ in root.value })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, backupDirectory: e.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud://正常.md") && store.isFile("iCloud://超时.md") }

        let normalSession = try await open("iCloud://正常.md", in: win)
        let timedOutSession = try await open("iCloud://超时.md", in: win, newTab: true)
        normalSession.applyExternalBatchReplacement("正常修改")
        timedOutSession.applyExternalBatchReplacement("超时修改")

        root.value = nil
        sync.refreshContainer()
        try await waitUntil { shared.isICloudFrozen && normalSession.isFrozen && timedOutSession.isFrozen }

        try FileManager.default.moveItem(at: timeoutURL, to: backupOriginal)
        try Data("placeholder".utf8).write(to: ICloudPlaceholder.placeholderURL(forRealURL: timeoutURL))

        root.value = e.containerA
        sync.refreshContainer()
        try await waitUntil { shared.isICloudRecoveredAwaitingReload }
        await shared.reloadFrozenICloudSessions()

        XCTAssertFalse(shared.isICloudFrozen, "单篇占位符下载超时不应令其余正常云端文件永久不可用")
        XCTAssertTrue(store.isFile("iCloud://正常.md"))
        XCTAssertFalse(normalSession.isFrozen)
        XCTAssertTrue(normalSession.canEdit)
        XCTAssertTrue(timedOutSession.isFrozen)
        XCTAssertFalse(timedOutSession.isDetached)
        XCTAssertEqual(timedOutSession.currentText, "超时修改")

        // 恢复网络后再次点击「重新载入」重试单篇超时稿
        shouldFailDownload.value = false
        await shared.reloadFrozenICloudSessions()
        XCTAssertFalse(timedOutSession.isFrozen)
        XCTAssertTrue(timedOutSession.canEdit)
        XCTAssertEqual(timedOutSession.currentText, "超时修改")
        let saved = await timedOutSession.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: timeoutURL, encoding: .utf8), "超时修改\n")
    }

    func testR11AuditStaleScan() async throws {
        let d = try await auditDevice()
        let folder = d.store.builtInRootURL
        for n in 0..<300 { try Data("a".utf8).write(to: folder.appending(path: "扫描\(n).md")) }
        var finished = false
        let scan = Task { await d.store.rescanAllWorkspacesAsync()
            finished = true
        }
        try await Task.sleep(for: .milliseconds(4))
        XCTAssertFalse(finished)
        d.token.value = Data("account-B".utf8)
        d.prefs.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
        XCTAssertTrue(d.store.isICloudFrozen)
        XCTAssertNil(d.store.url(for: "iCloud://甲.md"))
        await scan.value
        XCTAssertTrue(d.store.isICloudFrozen)
        XCTAssertFalse(d.store.isFile("iCloud://甲.md"), "冻结前发出的扫描不得恢复实时索引")
        XCTAssertNil(d.store.url(for: "iCloud://甲.md"))
        XCTAssertTrue(d.store.isFile("\(WorkspaceStore.defaultWorkspacePath)/扫描299.md"))
    }
}

extension ICloudFreezeIntegrationTests {
    /// 没登录、也从没用过iCloud云盘的设备，全文搜索不提iCloud。
    func testSearchDoesNotMentionICloudWhereItWasNeverUsed() async throws {
        let e = try makeEnv()
        e.defaults.removeObject(forKey: ICloudSyncService.userEnabledDefaultsKey)
        let store = WorkspaceStore(defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading)
        let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults, identityTokenData: { nil }, containerResolver: { _ in nil })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, backupDirectory: e.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.stage(of: .iCloud) != .waiting }
        XCTAssertEqual(store.stage(of: .iCloud), .unavailable)
        XCTAssertEqual(win.textSearchGaps, [])
    }

    func testR11AuditAutoEnableAfterEmptyProbe() async throws {
        let e = try makeEnv()
        e.defaults.removeObject(forKey: ICloudSyncService.userEnabledDefaultsKey)
        let token = Box<Data?>(Data("A".utf8))
        let root = e.containerA
        let store = WorkspaceStore(defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading)
        let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults,
                                    identityTokenData: { token.value }, containerResolver: { _ in root })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, backupDirectory: e.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.iCloudState == .disabledByUser }
        XCTAssertFalse(sync.hasExplicitUserPreference)
        let file = e.docsA.appending(path: "甲.md")
        try Data("原文\n".utf8).write(to: file)
        shared.handleAppDidBecomeActive()
        try await waitUntil { store.isFile("iCloud://甲.md") }
        XCTAssertTrue(sync.isUserEnabled)
        let s = try await open("iCloud://甲.md", in: win)
        s.applyExternalBatchReplacement("甲账号不应外流")
        token.value = Data("B".utf8)
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        XCTAssertTrue(shared.isICloudFrozen)
        XCTAssertTrue(s.document.isWriteLockedPermanently)
        XCTAssertFalse(s.canEdit)
        _ = await s.flushSaveIfNeeded()
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "原文\n")
    }

    // 审计 01 补充：自动开启后再测身份消失与 KVS 先到均同步锁写；显式关闭后新文件出现仍不自动开启。
    func testAutoEnableAfterEmptyProbeFreezesOnUnreadableIdentityAndKVSFirstWhileExplicitDisableStaysOff() async throws {
        for useKVS in [false, true] {
            let e = try makeEnv()
            e.defaults.removeObject(forKey: ICloudSyncService.userEnabledDefaultsKey)
            let token = Box<Data?>(Data("A".utf8))
            let root = e.containerA
            let store = WorkspaceStore(defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading)
            let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults,
                                         identityTokenData: { token.value }, containerResolver: { _ in root })
            let prefs = CloudPreferencesSync(cloudStore: InMemoryCloudKVStore(), defaults: e.defaults,
                                             deviceFamily: .phone, accountIdentity: { token.value })
            let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, preferencesSync: prefs,
                                        backupDirectory: e.backups)
            let win = WindowModel(shared: shared, isPrimaryWindow: false)
            try await waitUntil { store.iCloudState == .disabledByUser }
            let file = e.docsA.appending(path: "甲.md")
            try Data("原文\n".utf8).write(to: file)
            shared.handleAppDidBecomeActive()
            try await waitUntil { store.isFile("iCloud://甲.md") }
            let s = try await open("iCloud://甲.md", in: win)
            s.applyExternalBatchReplacement("不可落盘的草稿")
            if useKVS {
                token.value = Data("B".utf8)
                prefs.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
            } else {
                token.value = nil
                NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
            }
            XCTAssertTrue(shared.isICloudFrozen)
            XCTAssertTrue(s.document.isWriteLockedPermanently)
            XCTAssertFalse(s.canEdit)
            _ = await s.flushSaveIfNeeded()
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "原文\n")
        }

        // 显式关闭后即使容器出现文件也不自动开启
        let offEnv = try makeEnv()
        offEnv.defaults.set(false, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let offStore = WorkspaceStore(defaults: offEnv.defaults, documentsDirectoryURL: offEnv.localDocs, initialICloudState: .disabledByUser)
        let offRoot = offEnv.containerA
        let offSync = ICloudSyncService(startsMetadataQuery: false, defaults: offEnv.defaults,
                                        identityTokenData: { Data("A".utf8) }, containerResolver: { _ in offRoot })
        let offShared = SharedAppStore(store: offStore, defaults: offEnv.defaults, iCloudSync: offSync, backupDirectory: offEnv.backups)
        try Data("新文稿\n".utf8).write(to: offEnv.docsA.appending(path: "甲.md"))
        offShared.handleAppDidBecomeActive()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(offSync.isUserEnabled)
        XCTAssertEqual(offStore.iCloudState, .disabledByUser)
        XCTAssertFalse(offStore.isFile("iCloud://甲.md"))
    }

    func testR11AuditQueuedMoveIntoRoot() async throws {
        let d = try await auditDevice()
        let path = try await d.store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "本地稿")
        let src = try XCTUnwrap(d.store.url(for: path))
        let dst = d.env.docsA.appending(path: src.lastPathComponent)
        d.win.move(paths: [path], toRootOf: .iCloud)
        // 与按钮同一轮主线程中投递换号消息，实际移动尚未启动。
        d.token.value = Data("account-B".utf8)
        d.prefs.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
        XCTAssertTrue(d.store.isICloudFrozen)
        XCTAssertTrue(FileManager.default.fileExists(atPath: src.path))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(FileManager.default.fileExists(atPath: src.path), "本地原件不应移走")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.path), "冻结后不应移入iCloud根目录")
    }

    /// 重载以后还剩一篇没接回来：有没存的字，移不出iCloud，说清是哪一篇挡着；别的照常往iCloud根目录里移。
    func testMovesToARootAroundAPageThatIsStillFrozen() async throws {
        let d = try await auditDevice(), path: WorkspacePath = "iCloud://甲.md"
        let local = try await d.store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "本地稿")
        let page = try await open(path, in: d.win), original = page.originalURL, parked = d.env.root.appending(path: "暂存.md")
        page.applyExternalBatchReplacement("没存的字")
        try await auditFreeze(d)
        try FileManager.default.moveItem(at: original, to: parked)
        try await auditRecover(d)
        XCTAssertTrue(page.isFrozen && !d.shared.isICloudFrozen, "这一篇云端还没有，留作冻结")

        d.win.move(paths: [local], toRootOf: .iCloud)
        try await waitUntil { d.store.isFile("iCloud://本地稿.md") || d.win.pendingErrorAlert != nil }
        XCTAssertNil(d.win.pendingErrorAlert)

        try FileManager.default.moveItem(at: parked, to: original)
        await d.store.rescanAllWorkspacesAsync()
        d.win.move(paths: [path], toRootOf: .local)
        try await waitUntil { d.win.pendingErrorAlert != nil }
        XCTAssertEqual(d.win.pendingErrorAlert?.blockingSessionID, page.id)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "原文\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.env.localDocs.appending(path: "甲.md").path))
        XCTAssertEqual(page.currentText, "没存的字")
    }

    func testR11AuditCreateInFlight() async throws {
        let d = try await auditDevice()
        let dst = d.env.docsA.appending(path: "等待协调.md")
        let release = try await holdCopyDirectory(d.env.docsA)
        defer { release.signal() }
        var started = false
        let work = Task { () -> WorkspacePath? in
            started = true
            return try? await d.store.createDocument(in: WorkspacePath(.iCloud), named: "等待协调")
        }
        try await waitUntil { started }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.path))
        d.token.value = Data("account-B".utf8)
        d.prefs.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
        XCTAssertTrue(d.store.isICloudFrozen)
        release.signal()
        _ = await work.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.path), "协调期间已冻结，不能再新建")
    }

    /// 文件协调开始后才换号，排除附件任务本来就没启动的情况。通知到了，文稿当场冻结；还没到，靠文稿自己核对账号。
    func testR11AuditAttachmentInFlight() async throws {
        for announces in [true, false] {
            let d = try await auditDevice()
            let s = try await open("iCloud://甲.md", in: d.win)
            let editor = s.editorController(for: d.win.windowID, preferences: EditorPreferences())
            let src = d.env.root.appending(path: "附件.pdf"), asked = Box(false)
            try Data("不应该传到新账号".utf8).write(to: src)
            let gate = AuditPresenter(url: d.env.docsA, writing: true) {
                asked.value = true
                d.token.value = Data("account-B".utf8)
                if announces { d.prefs.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: []) }
            }
            NSFileCoordinator.addFilePresenter(gate)
            defer { NSFileCoordinator.removeFilePresenter(gate) }
            let result = await editor.onSaveAttachment?(src, "附件.pdf", .file)
            XCTAssertTrue(asked.value, "用例要真的在协调的时候换号")
            XCTAssertEqual(s.isFrozen, announces)
            XCTAssertNil(result, "通知\(announces)")
            let files = FileManager.default.subpaths(atPath: d.env.docsA.path) ?? []
            XCTAssertFalse(files.contains { $0.hasSuffix(".pdf") }, "换号后写入了附件 \(files)，通知\(announces)")
        }
    }

    /// 在账号甲的文稿里贴图，图还在读、还在排队、还没插进去的时候换了号，又点了「重新载入」：编辑器还是这一个，文稿已经是乙的。
    /// 图和链接都不能进乙的文稿。换完再贴一次照常。
    func testAttachmentsPastedBeforeTheSwitchDoNotReachTheNewAccount() async throws {
        func attachments(_ d: AuditDevice) -> [String] {
            [d.env.docsA, d.env.docsB].flatMap { FileManager.default.subpaths(atPath: $0.path) ?? [] }.filter { $0.contains("assets/") }
        }
        func openForPasting() async throws -> (d: AuditDevice, session: DocumentSession, editor: EditorViewController, clipboard: ClipboardModule) {
            let d = try await auditDevice(), session = try await open("iCloud://甲.md", in: d.win)
            let editor = session.editorController(for: d.win.windowID, preferences: EditorPreferences())
            editor.loadViewIfNeeded()
            return (d, session, editor, try XCTUnwrap(editor.textView.pasteDelegate as? ClipboardModule))
        }

        // 还在读
        do {
            let (d, session, editor, clipboard) = try await openForPasting(), item = SlowPasteItem()
            clipboard.textPasteConfigurationSupporting(editor.textView, transform: item)
            try await waitUntil { item.isBeingRead }
            try await secondSwitchToB(d)
            XCTAssertTrue(session.canEdit, "乙的同名文稿已经接上")
            d.win.toastMessage = nil
            item.finishReading()
            try await waitUntil { item.hasNoResult || item.result != nil }
            XCTAssertTrue(item.hasNoResult)
            XCTAssertEqual(d.win.toastMessage, "文稿暂时无法编辑，未粘贴图片")
            XCTAssertEqual(attachments(d), [])

            let again = SlowPasteItem()
            clipboard.textPasteConfigurationSupporting(editor.textView, transform: again)
            try await waitUntil { again.isBeingRead }
            again.finishReading()
            try await waitUntil { again.hasNoResult || again.result != nil }
            XCTAssertNotNil(again.result, "在乙的文稿里再贴一次要能成")
            XCTAssertEqual(attachments(d).count, 1)
        }

        // 排在前一个后面，前一个停在文件夹上
        do {
            let (d, session, editor, _) = try await openForPasting()
            let sources = try ["一.pdf", "二.pdf"].map { name in
                let url = d.env.root.appending(path: name)
                try Data(name.utf8).write(to: url)
                return url
            }
            // 不用「替换」占：系统会先通知文稿要被删除，附件当场就不收，排不上队
            let save = try XCTUnwrap(editor.onSaveAttachment), lock = try await holdCopyDirectory(d.env.docsA, options: .forMerging)
            let first = Task { await save(sources[0], "一.pdf", .file) }
            try await Task.sleep(for: .milliseconds(100))
            let second = Task { await save(sources[1], "二.pdf", .file) }
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertNil(d.win.toastMessage, "用例要真的排上队")
            try await secondSwitchToB(d)
            XCTAssertTrue(session.canEdit)
            lock.signal()
            let results = await [first.value, second.value]
            XCTAssertTrue(results.allSatisfy { $0 == nil })
            XCTAssertEqual(attachments(d), [])
        }

        // 图已经存在甲那边，链接还没插
        do {
            let (d, session, editor, clipboard) = try await openForPasting(), item = SlowPasteItem()
            clipboard.textPasteConfigurationSupporting(editor.textView, transform: item)
            try await waitUntil { item.isBeingRead }
            item.finishReading()
            try await waitUntil { item.result != nil }
            try await secondSwitchToB(d)
            let text = session.currentText
            d.win.toastMessage = nil
            _ = clipboard.textPasteConfigurationSupporting(
                editor.textView, performPasteOf: try XCTUnwrap(item.result), to: try XCTUnwrap(editor.textView.selectedTextRange)
            )
            XCTAssertEqual(session.latestTextSnapshot(), text, "甲那边图片的链接插进了乙的文稿")
            XCTAssertEqual(d.win.toastMessage, "图片已存入附件文件夹，但无法插入文稿")
        }
    }

    func testR11AuditLateInputApp() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        let editor = s.editorController(for: d.win.windowID, preferences: EditorPreferences())
        editor.loadViewIfNeeded()
        try await auditFreeze(d)
        let arrived = Box(false)
        let gate = AuditPresenter(url: s.originalURL, writing: false) {
            guard !arrived.value else { return }
            arrived.value = true
            let storage = editor.textView.textStorage
            storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: "迟到的字")
            XCTAssertTrue(s.hasUnkeptChanges)
        }
        NSFileCoordinator.addFilePresenter(gate)
        defer { NSFileCoordinator.removeFilePresenter(gate) }
        try await auditRecover(d)
        XCTAssertTrue(arrived.value)
        XCTAssertTrue(s.currentText.hasSuffix("迟到的字"), "编辑器被改回：\(s.currentText)")
        XCTAssertTrue(s.hasUnkeptChanges)
    }

    func testR11AuditPendingImportAcrossSwitch() async throws {
        let d = try await auditDevice()
        let second = WindowModel(shared: d.shared, isPrimaryWindow: false)
        d.win.requestImportFiles(into: WorkspacePath(.iCloud))
        let request = try XCTUnwrap(d.win.fileImporterRequest)
        let src = d.env.root.appending(path: "只给账号甲.md")
        try Data("账号甲的资料".utf8).write(to: src)
        d.token.value = Data("account-B".utf8)
        d.root.value = d.env.containerB
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        try await waitUntil { d.shared.isICloudRecoveredAwaitingReload && d.store.iCloudDocumentsDirectoryURL == d.env.docsB }
        // 另一窗口先完成了全局重载，旧窗口的文件选择器这时才结束。
        await second.shared.reloadFrozenICloudSessions()
        XCTAssertFalse(d.shared.isICloudFrozen)
        d.win.handlePicked([src], for: request)
        try await Task.sleep(for: .milliseconds(500))
        let dst = d.env.docsB.appending(path: src.lastPathComponent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.path), "旧请求写进了账号乙，内容为\((try? String(contentsOf: dst, encoding: .utf8)) ?? "")")
    }

    func testR11AuditSameAccountRoundTripControl() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        let old = s.document
        s.applyExternalBatchReplacement("正常重载")
        try await auditFreeze(d)
        try await auditRecover(d)
        XCTAssertFalse(s.document === old)
        XCTAssertTrue(s.canEdit)
        let ok = await s.flushSaveIfNeeded()
        XCTAssertTrue(ok)
        XCTAssertEqual(try String(contentsOf: d.env.docsA.appending(path: "甲.md"), encoding: .utf8), "正常重载\n")
    }
}

private final class AuditPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    let writing: Bool
    let action: @MainActor @Sendable () -> Void
    init(url: URL, writing: Bool, action: @escaping @MainActor @Sendable () -> Void) {
        self.presentedItemURL = url
        self.writing = writing
        self.action = action
        super.init()
    }
    func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        guard writing else { writer(nil); return }
        Task { @MainActor in action()
            writer(nil)
        }
    }
    func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        guard !writing else { reader(nil); return }
        Task { @MainActor in action()
            reader(nil)
        }
    }
}

extension ICloudFreezeIntegrationTests {
    func testR11AuditCancelReloadDownload() async throws {
        let e = try makeEnv(filesA: ["甲.md": "原文\n"])
        let root = Box<URL?>(e.containerA)
        let started = Box(false)
        let cancelled = Box(false)
        let store = WorkspaceStore(defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading,
                                   downloadUbiquitousItem: { _, _ in
            started.value = true
            do { try await Task.sleep(for: .seconds(2)) }
            catch { cancelled.value = true
                throw error
            }
            throw ICloudDownloadError.timedOut("甲.md")
        })
        let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults,
                                    identityTokenData: { Data("A".utf8) }, containerResolver: { _ in root.value })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, backupDirectory: e.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud://甲.md") }
        let s = try await open("iCloud://甲.md", in: win)
        s.applyExternalBatchReplacement("我的稿")
        root.value = nil
        sync.refreshContainer()
        try await waitUntil { s.isFrozen }
        let url = e.docsA.appending(path: "甲.md")
        try FileManager.default.moveItem(at: url, to: e.root.appending(path: "暂缺.md"))
        try Data("placeholder".utf8).write(to: ICloudPlaceholder.placeholderURL(forRealURL: url))
        root.value = e.containerA
        sync.refreshContainer()
        try await waitUntil { shared.isICloudRecoveredAwaitingReload && store.iCloudDocumentsDirectoryURL == e.docsA }
        let task = Task { await shared.reloadFrozenICloudSessions() }
        try await waitUntil { started.value }
        root.value = nil
        sync.refreshContainer()
        try await waitUntil { !shared.isICloudRecoveredAwaitingReload }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(cancelled.value, "再次冻结时要取消重载期间发起的下载")
        XCTAssertFalse(shared.isReloadingFrozenICloud)
        await task.value
        XCTAssertTrue(s.isFrozen)
        XCTAssertEqual(s.currentText, "我的稿")
    }
}

extension ICloudFreezeIntegrationTests {
    private func secondSwitchToB(_ d: AuditDevice) async throws {
        d.token.value = Data("account-B".utf8)
        d.root.value = d.env.containerB
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        try await waitUntil { d.shared.isICloudRecoveredAwaitingReload && d.store.iCloudDocumentsDirectoryURL == d.env.docsB }
        await d.shared.reloadFrozenICloudSessions()
        XCTAssertFalse(d.shared.isICloudFrozen)
        XCTAssertTrue(d.store.isFile("iCloud://甲.md"))
    }

    func testR11SecondUnresolvedConflictRepeatsOnDisk() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        let url = s.originalURL
        s.applyExternalBatchReplacement("本机待合并")
        try await auditFreeze(d)
        try Data("另一台设备\n".utf8).write(to: url)
        try await auditRecover(d)
        XCTAssertTrue(s.hasExternalConflict, "第一次恢复已发生冲突")
        XCTAssertFalse(s.canEdit)
        try await auditFreeze(d)
        try await auditRecover(d)
        XCTAssertTrue(s.hasExternalConflict, "用户尚未处理，不能自动解决")
        try await Task.sleep(for: .milliseconds(2500))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "另一台设备\n")
        XCTAssertEqual(s.currentText, "本机待合并")
    }

    func testR11SecondDefaultPickerAcrossAccounts() async throws {
        let d = try await auditDevice()
        let second = WindowModel(shared: d.shared, isPrimaryWindow: false)
        d.shared.defaultCreateLocation = .iCloud
        XCTAssertEqual(d.win.defaultToolbarDestination, WorkspacePath(.iCloud))
        d.win.requestImportDocument()
        let request = try XCTUnwrap(d.win.fileImporterRequest)
        let src = d.env.root.appending(path: "仅限甲账号.md")
        try Data("不交给账号乙".utf8).write(to: src)
        try await secondSwitchToB(d)
        XCTAssertFalse(second.shared.isICloudFrozen)
        d.win.handlePicked([src], for: request)
        let dst = d.env.docsB.appending(path: src.lastPathComponent)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.path), "甲的单文件选择器回调写入乙：\((try? String(contentsOf: dst, encoding: .utf8)) ?? "")")
    }

    func testR11SecondImportPermitLiveIdentity() async throws {
        let d = try await auditDevice()
        let src = d.env.root.appending(path: "甲的资料.md")
        try Data("还是甲的私稿".utf8).write(to: src)
        let dst = d.env.docsA.appending(path: src.lastPathComponent)
        d.win.requestImportFiles(into: WorkspacePath(.iCloud))
        let request = try XCTUnwrap(d.win.fileImporterRequest)
        // 模拟换号后容器路径和根目录标识均未变、通知还在路上，真实标识已变化。
        d.token.value = Data("account-B".utf8)
        XCTAssertNil(d.sync.connectedAccount)
        d.win.handlePicked([src], for: request)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.path), "已能采到身份变化，仍写出了\((try? String(contentsOf: dst, encoding: .utf8)) ?? "")")
    }

    func testR11SecondOrdinarySaveWithIdentityDriftControl() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        s.applyExternalBatchReplacement("不准写")
        d.token.value = Data("account-B".utf8)
        XCTAssertNil(d.sync.connectedAccount)
        let saved = await s.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertEqual(try String(contentsOf: s.originalURL, encoding: .utf8), "原文\n")
        XCTAssertTrue(s.hasUnkeptChanges)
    }

    func testR11SecondConflictChoiceWithIdentityDrift() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        s.applyExternalBatchReplacement("甲账号私稿")
        s.hasExternalConflict = true
        let chosen = d.env.root.appending(path: "甲账号冲突版.md")
        let content = Data("甲账号选中的版本\n".utf8)
        try content.write(to: chosen)
        d.token.value = Data("account-B".utf8)
        XCTAssertNil(d.sync.connectedAccount)
        // 沿用工程的本地冲突版本测试入口，替代NSFileVersion的实际替换动作。
        await s.resolveConflict(choosingVersionAt: chosen) { url in
            try content.write(to: url, options: .atomic)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: d.env.docsA.path)
        let texts = try names.map { try String(contentsOf: d.env.docsA.appending(path: $0), encoding: .utf8) }
        XCTAssertEqual(texts, ["原文\n"], "身份已变，不能写回所选版本或在云端留冲突副本")
        XCTAssertEqual(s.currentText, "甲账号私稿")
        XCTAssertTrue(s.hasExternalConflict)
    }

    func testR11SecondMoveWhenIdentityChangesBeforeNotification() async throws {
        let d = try await auditDevice()
        let path = try await d.store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "只给甲")
        let src = try XCTUnwrap(d.store.url(for: path))
        let dst = d.env.docsA.appending(path: src.lastPathComponent)
        d.win.move(paths: [path], toRootOf: .iCloud)
        d.token.value = Data("account-B".utf8)
        XCTAssertNil(d.sync.connectedAccount)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(FileManager.default.fileExists(atPath: src.path), "不能移走本地原件")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.path))
    }

    func testR11SecondMissingLinkPromptTargetsOldAccount() async throws {
        let d = try await auditDevice()
        let folder = "笔记"
        for root in [d.env.docsA, d.env.docsB] {
            let dir = root.appending(path: folder)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("[私密](new.md)".utf8).write(to: dir.appending(path: "index.md"))
        }
        await d.store.rescanAllWorkspacesAsync()
        let path: WorkspacePath = "iCloud://笔记/index.md"
        _ = try await open(path, in: d.win)
        d.win.openMarkdownLink("new.md", fromDocument: path)
        await d.win.linkLookup?.value
        let suggestion = try XCTUnwrap(d.win.pendingMissingLocalLink?.suggestedPath)
        XCTAssertEqual(suggestion, "iCloud://笔记/new.md")
        try await secondSwitchToB(d)
        XCTAssertNil(d.win.pendingMissingLocalLink)
        if let target = d.win.pendingMissingLocalLink?.suggestedPath {
            d.win.pendingMissingLocalLink = nil
            d.win.createDocumentAtFullPath(target)
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.env.docsB.appending(path: "笔记/new.md").path))
    }
}

extension ICloudFreezeIntegrationTests {
    func testR11SecondEmptyContainerChangesAddress() async throws {
        let e = try makeEnv(filesB: ["新目录.md":"内容\n"])
        let root = Box<URL?>(e.containerA)
        let store = WorkspaceStore(defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading)
        let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults, identityTokenData: { Data("A".utf8) },
                                    containerResolver: { _ in root.value })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, backupDirectory: e.backups)
        try await waitUntil { store.isICloudContainerAvailable && store.stage(of: .iCloud) != .waiting }
        XCTAssertTrue(store.rootLooseFiles(in: .iCloud).isEmpty)
        root.value = e.containerB
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        try await waitUntil { store.iCloudDocumentsDirectoryURL == e.docsB }
        await store.rescanAllWorkspacesAsync()
        XCTAssertTrue(shared.iCloudFreeze.isUsable)
        XCTAssertFalse(store.isICloudFrozen)
        XCTAssertFalse(shared.sessions.isICloudFrozen)
        XCTAssertTrue(store.isFile("iCloud://新目录.md"))
    }

    func testR11SecondRetryRefreshesPlaceholderIndex() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        let url = s.originalURL
        let parked = d.env.root.appending(path: "原件暂存.md")
        let placeholder = ICloudPlaceholder.placeholderURL(forRealURL: url)
        s.applyExternalBatchReplacement("保留本机")
        try await auditFreeze(d)
        try FileManager.default.moveItem(at: url, to: parked)
        try Data("placeholder".utf8).write(to: placeholder)
        try await auditRecover(d)
        guard s.isFrozen && !d.shared.isICloudFrozen else {
            XCTFail("超时后应仅单篇待重试")
            return
        }
        XCTAssertTrue(d.store.isCloudOnlyFile(s.logicalPath))
        try FileManager.default.removeItem(at: placeholder)
        try FileManager.default.moveItem(at: parked, to: url)
        await d.shared.reloadFrozenICloudSessions()
        XCTAssertTrue(s.canEdit)
        XCTAssertFalse(d.store.isCloudOnlyFile(s.logicalPath))
        XCTAssertEqual(d.store.diskURL(for: s.logicalPath)?.path, url.path)
        XCTAssertNotNil(d.store.deleteTarget(for: s.logicalPath, document: s.document))
    }

    /// KVS 先报换号、云盘标识还是原账号：不冻结。标识一变就写不进去，身份通知到了再冻结（作者定，2026-12-22）。
    func testR11SecondKVSFirstWithOldToken() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        s.applyExternalBatchReplacement("原稿")
        d.prefs.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
        XCTAssertFalse(s.isFrozen)
        XCTAssertTrue(d.sync.state.isAvailable, "账号没变，不重新探测")

        d.token.value = Data("account-B".utf8)
        d.root.value = d.env.containerB
        let saved = await s.flushSaveIfNeeded()
        XCTAssertFalse(saved, "通知还没到，标识已经变了：不写")
        XCTAssertEqual(try String(contentsOf: d.env.docsA.appending(path: "甲.md"), encoding: .utf8), "原文\n")

        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        XCTAssertTrue(s.isFrozen)
        try await waitUntil { d.shared.isICloudRecoveredAwaitingReload && d.store.iCloudDocumentsDirectoryURL == d.env.docsB }
        XCTAssertEqual(d.shared.iCloudRecoveryKind, .accountChanged)
        await d.shared.reloadFrozenICloudSessions()
        XCTAssertTrue(s.isDetached)
        XCTAssertEqual(s.latestTextSnapshot(), "原稿")
        XCTAssertEqual(try String(contentsOf: d.env.docsB.appending(path: "甲.md"), encoding: .utf8), "原文\n")
    }

    /// 只来 KVS 一条通知、账号没变：照常编辑和保存，不冻结、不要用户做什么。
    func testKVSOnlyWithUnchangedAccountKeepsWorking() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        s.applyExternalBatchReplacement("本机未存")
        let generation = d.shared.backupGeneration
        for _ in 0..<3 {
            d.prefs.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
        }
        XCTAssertFalse(d.shared.isICloudFrozen)
        XCTAssertTrue(s.canEdit)
        XCTAssertEqual(d.shared.backupGeneration, generation)
        let saved = await s.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: d.env.docsA.appending(path: "甲.md"), encoding: .utf8), "本机未存\n")
    }

    func testR11SecondInaccessibleParentIsNotDeletion() async throws {
        let d = try await auditDevice()
        let dir = d.env.docsA.appending(path: "子目录", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "甲.md")
        try Data("原文\n".utf8).write(to: url)
        await d.store.rescanAllWorkspacesAsync()
        let s = try await open("iCloud://子目录/甲.md", in: d.win)
        s.applyExternalBatchReplacement("本机输入")
        try await auditFreeze(d)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        guard !FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("环境未能模拟不可访问目录") }
        try await auditRecover(d)
        XCTAssertFalse(s.isDetached, "读不出不等于删除")
        XCTAssertTrue(s.isFrozen)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "原文\n")
        await d.shared.reloadFrozenICloudSessions()
        XCTAssertTrue(s.canEdit)
        XCTAssertEqual(s.currentText, "本机输入")
    }
}

extension ICloudFreezeIntegrationTests {
    func testR11SecondDeleteAfterIdentityDrift() async throws {
        let d = try await auditDevice()
        let path: WorkspacePath = "iCloud://甲.md"
        let target = try XCTUnwrap(d.store.deleteTarget(for: path))
        let url = try XCTUnwrap(d.store.url(for: path))
        XCTAssertTrue(url.path.hasPrefix(d.env.root.path + "/"))
        d.token.value = Data("account-B".utf8)
        XCTAssertNil(d.sync.connectedAccount)
        // 仅删除测试自己创建的临时目录中的模拟文稿。
        _ = try? await d.store.trashOrDelete(paths: [path], permanently: true, confirmed: [path: target])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "旧身份签出的删除确认仍生效")
    }

    func testR11SecondBackupArrivesDuringReload() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        s.applyExternalBatchReplacement("启动时应找回")
        try await auditFreeze(d)
        await d.shared.sessions.backups?.drain()
        let e = d.env
        let other = e.docsA.appending(path: "另一篇.md")
        try Data("另一篇\n".utf8).write(to: other)
        let root = Box<URL?>(e.containerA)
        let store = WorkspaceStore(defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading)
        let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults,
                                     identityTokenData: { Data("account-A".utf8) }, containerResolver: { _ in root.value })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, backupDirectory: e.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false, waitsForPresentation: true)
        try await waitUntil { !shared.scanningBackups && shared.waitingForBackup(of: s.logicalPath) && store.isFile("iCloud://另一篇.md") }
        let current = try await open("iCloud://另一篇.md", in: win)
        root.value = nil
        sync.refreshContainer()
        try await waitUntil { current.isFrozen }
        root.value = e.containerA
        sync.refreshContainer()
        try await waitUntil { shared.isICloudRecoveredAwaitingReload && store.iCloudDocumentsDirectoryURL == e.docsA }
        let gate = AuditPresenter(url: other, writing: false) {
            if !win.acceptsBackups { win.presentRecoveredDrafts() }
        }
        NSFileCoordinator.addFilePresenter(gate)
        defer { NSFileCoordinator.removeFilePresenter(gate) }
        await shared.reloadFrozenICloudSessions()
        XCTAssertTrue(win.acceptsBackups)
        XCTAssertFalse(shared.isReloadingFrozenICloud)
        XCTAssertFalse(shared.isICloudFrozen)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(shared.waitingForBackup(of: s.logicalPath))
        XCTAssertEqual(shared.sessions.session(id: s.id)?.currentText, "启动时应找回")
        // 单独再触发一次作为对照，证明不是备份损坏或当前无可接收窗口。
        shared.restoreWaitingBackups()
        try await waitUntil { shared.sessions.session(id: s.id)?.isLoaded == true }
        XCTAssertEqual(shared.sessions.session(id: s.id)?.currentText, "启动时应找回")
    }
}

extension ICloudFreezeIntegrationTests {
    func testR11SecondStagedDocumentChangesOnDisk() async throws {
        let d = try await auditDevice()
        let aURL = d.env.docsA.appending(path: "a.md")
        let bURL = d.env.docsA.appending(path: "b.md")
        try Data("第一篇初稿\n".utf8).write(to: aURL)
        try Data("第二篇初稿\n".utf8).write(to: bURL)
        await d.store.rescanAllWorkspacesAsync()
        let a = try await open("iCloud://a.md", in: d.win)
        let b = try await open("iCloud://b.md", in: d.win, newTab: true)
        try await auditFreeze(d)
        let gate = AuditPresenter(url: bURL, writing: false) {
            do { try Data("第一篇远端修改\n".utf8).write(to: aURL) }
            catch { XCTFail(error.localizedDescription) }
        }
        NSFileCoordinator.addFilePresenter(gate)
        defer { NSFileCoordinator.removeFilePresenter(gate) }
        try await auditRecover(d)
        XCTAssertTrue(b.canEdit)
        XCTAssertEqual(try String(contentsOf: aURL, encoding: .utf8), "第一篇远端修改\n")
        await a.scheduleExternalModificationCheck().value
        XCTAssertTrue(!a.canEdit || a.currentText == "第一篇远端修改\n", "已可编辑，常规检查仍显示\(a.currentText)")
        // 各篇同时复读。改动落在甲读完以后，甲就留作冻结，再点一次要能接上远端那一版。
        if a.isFrozen {
            XCTAssertFalse(a.isDetached)
            await d.shared.reloadFrozenICloudSessions()
            XCTAssertTrue(a.canEdit)
        }
        await a.scheduleExternalModificationCheck(force: true).value
        XCTAssertEqual(a.currentText, "第一篇远端修改\n", "强制读盘作对照")
    }
}

/// 三审（2026-12-22）的回归用例。
extension ICloudFreezeIntegrationTests {
    private func signOut(_ d: AuditDevice) async throws {
        d.token.value = nil
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        try await waitUntil { d.shared.isICloudFrozen && d.store.iCloudState == .unavailable(.notSignedIn) }
    }

    private func hasMetadataQuery(_ sync: ICloudSyncService) -> Bool {
        Mirror(reflecting: sync).children.first { $0.label == "metadataQuery" }.map { "\($0.value)" != "nil" } ?? false
    }

    /// 1：退出A，在系统设置里登录B，回到App。回前台的重探先认出B，身份通知后到，KVS最后到，还重复了一次。
    func testForegroundProbeFirstThenLateNoticesDoNotFreezeNewAccount() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        try await signOut(d)
        XCTAssertTrue(s.isFrozen)
        d.token.value = Data("account-B".utf8)
        d.root.value = d.env.containerB
        d.shared.handleAppDidBecomeActive()
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        try await waitUntil { d.shared.isICloudRecoveredAwaitingReload && d.store.iCloudDocumentsDirectoryURL == d.env.docsB }
        await d.shared.reloadFrozenICloudSessions()
        XCTAssertTrue(s.canEdit)
        s.applyExternalBatchReplacement("在账号B里刚写的字")
        for _ in 0..<2 {
            d.prefs.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
        }
        XCTAssertFalse(s.isFrozen, "同一轮换号晚到的KVS又冻结了账号B")
        let saved = await s.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: d.env.docsB.appending(path: "甲.md"), encoding: .utf8), "在账号B里刚写的字\n")
    }

    /// App开着时换了账号：同一个路径在新账号里是另一篇，行号从头算，开着的那一页和记下来的都是。本机的不动。
    func testSwitchingAccountsForgetsLineNumbersOfCloudDocuments() async throws {
        let d = try await auditDevice()
        let local = d.env.localDocs.appending(path: "本机稿.md")
        try Data("本机\n".utf8).write(to: local)
        await d.store.rescanAllWorkspacesAsync()
        let localPath = try XCTUnwrap(d.store.existingLogicalPath(forFileURL: local, incoming: true))
        _ = try await open(localPath, in: d.win)
        d.win.toggleLineNumbers()
        let s = try await open("iCloud://甲.md", in: d.win)
        d.win.toggleLineNumbers()
        XCTAssertTrue(d.win.showsLineNumbers)

        d.token.value = Data("account-B".utf8)
        d.root.value = d.env.containerB
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        try await waitUntil { d.shared.isICloudRecoveredAwaitingReload && d.store.iCloudDocumentsDirectoryURL == d.env.docsB }
        await d.shared.reloadFrozenICloudSessions()
        XCTAssertTrue(s.canEdit)
        XCTAssertEqual(d.win.currentDocument, "iCloud://甲.md")
        XCTAssertFalse(d.win.showsLineNumbers)
        XCTAssertNil(s.showsLineNumbers)
        XCTAssertNil(d.shared.sessions.showsLineNumbers(for: "iCloud://甲.md"))
        XCTAssertEqual(d.shared.sessions.showsLineNumbers(for: localPath), true)
    }

    /// 1：App没在运行时换了号。冷启动接上B、开始写，KVS再报换号。
    func testColdStartSwitchThenLateKVSDoesNotFreeze() async throws {
        let e = try makeEnv(filesB: ["乙.md": "乙原文\n"])
        e.defaults.set(Data("account-A".utf8), forKey: ICloudSyncService.lastIdentityTokenDefaultsKey)
        let containerB = e.containerB
        let store = WorkspaceStore(defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading)
        let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults,
                                     identityTokenData: { Data("account-B".utf8) }, containerResolver: { _ in containerB })
        let prefs = CloudPreferencesSync(cloudStore: InMemoryCloudKVStore(), defaults: e.defaults,
                                         deviceFamily: .phone, accountIdentity: { Data("account-B".utf8) })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, preferencesSync: prefs, backupDirectory: e.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud://乙.md") && store.stage(of: .iCloud) != .waiting }
        let s = try await open("iCloud://乙.md", in: win)
        s.applyExternalBatchReplacement("冷启动后写的字")
        prefs.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
        XCTAssertFalse(s.isFrozen)
        XCTAssertTrue(s.canEdit)
    }

    /// 2：重载时一篇被别的进程占着文件协调，途中又失联、再恢复。第二次点「重新载入」不用等第一次。
    func testReloadAgainWhileAnEarlierOneIsStuck() async throws {
        let e = try makeEnv(filesA: ["甲.md": "甲\n", "乙.md": "乙\n"])
        let root = Box<URL?>(e.containerA)
        let store = WorkspaceStore(defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading)
        let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults,
                                     identityTokenData: { Data("A".utf8) }, containerResolver: { _ in root.value })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, backupDirectory: e.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud://甲.md") && store.isFile("iCloud://乙.md") && store.stage(of: .iCloud) != .waiting }
        let a = try await open("iCloud://甲.md", in: win)
        let b = try await open("iCloud://乙.md", in: win, newTab: true)
        func lose() async throws {
            root.value = nil
            sync.refreshContainer()
            try await waitUntil { a.isFrozen && b.isFrozen && store.iCloudState == .unavailable(.containerUnavailable) }
        }
        func recover() async throws {
            root.value = e.containerA
            sync.refreshContainer()
            try await waitUntil { shared.isICloudRecoveredAwaitingReload && store.iCloudDocumentsDirectoryURL == e.docsA }
        }
        try await lose()
        let held = Box(false), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let stuck = e.docsA.appending(path: "乙.md")
        Thread.detachNewThread {
            NSFileCoordinator().coordinate(writingItemAt: stuck, options: [], error: nil) { _ in
                held.value = true
                release.wait()
            }
        }
        try await waitUntil { held.value }
        try await recover()
        let first = Task { await shared.reloadFrozenICloudSessions() }
        try await waitUntil { shared.isReloadingFrozenICloud && shared.sessions.isReloadingFrozenICloud }
        try await lose()
        XCTAssertFalse(shared.isReloadingFrozenICloud, "作废的重载不占着按钮")
        await first.value
        try await recover()
        let second = Task { await shared.reloadFrozenICloudSessions() }
        try await waitUntil { shared.isReloadingFrozenICloud }
        release.signal()
        await second.value
        XCTAssertFalse(shared.isICloudFrozen)
        XCTAssertTrue(a.canEdit)
        XCTAssertTrue(b.canEdit)
    }

    /// 2：几篇都没下载下来时一起等，总共只等一个时限；本机已有的照常放行，之后能单独再试。
    func testReloadWaitsOnceForAllMissingDownloads() async throws {
        let names = ["甲", "乙", "丙", "丁"]
        let e = try makeEnv(filesA: Dictionary(uniqueKeysWithValues: (names + ["在"]).map { ("\($0).md", "\($0)\n") }))
        let root = Box<URL?>(e.containerA)
        let store = WorkspaceStore(defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading,
                                   downloadUbiquitousItem: { _, _ in
            try await Task.sleep(for: .seconds(60))
            throw ICloudDownloadError.timedOut("")
        })
        let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults,
                                     identityTokenData: { Data("A".utf8) }, containerResolver: { _ in root.value })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, backupDirectory: e.backups)
        shared.reloadDownloadLimit = .milliseconds(400)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud://在.md") && store.stage(of: .iCloud) != .waiting }
        var pending: [DocumentSession] = []
        for name in names { pending.append(try await open("iCloud://\(name).md", in: win, newTab: true)) }
        let ready = try await open("iCloud://在.md", in: win, newTab: true)
        root.value = nil
        sync.refreshContainer()
        try await waitUntil { ready.isFrozen && store.iCloudState == .unavailable(.containerUnavailable) }
        for name in names {
            let url = e.docsA.appending(path: "\(name).md")
            try FileManager.default.removeItem(at: url)
            try Data("placeholder".utf8).write(to: ICloudPlaceholder.placeholderURL(forRealURL: url))
        }
        root.value = e.containerA
        sync.refreshContainer()
        try await waitUntil { shared.isICloudRecoveredAwaitingReload && store.iCloudDocumentsDirectoryURL == e.docsA }
        let clock = ContinuousClock()
        let spent = await clock.measure { await shared.reloadFrozenICloudSessions() }
        XCTAssertLessThan(spent, .milliseconds(1400), "四篇要一起等，不是一篇接一篇")
        XCTAssertTrue(ready.canEdit)
        XCTAssertTrue(pending.allSatisfy { $0.isFrozen && !$0.isDetached })
        XCTAssertFalse(shared.isICloudFrozen)
        XCTAssertEqual(win.toastMessage, "暂时无法从iCloud载入4篇文稿，请稍后重试")
    }

    /// 3：从没开过iCloud云盘、也没登录Apple账号，不算「iCloud不可用」。登录以后探测到云端文稿照样自动开启。
    func testNeverUsedICloudIsNotFrozenAndStillAutoEnables() async throws {
        let e = try makeEnv(filesA: ["甲.md": "甲\n"])
        e.defaults.removeObject(forKey: ICloudSyncService.userEnabledDefaultsKey)
        let token = Box<Data?>(nil), root = e.containerA
        let store = WorkspaceStore(defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading)
        let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults,
                                     identityTokenData: { token.value }, containerResolver: { _ in root })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, backupDirectory: e.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.iCloudState == .unavailable(.notSignedIn) }
        XCTAssertFalse(shared.isICloudFrozen)
        XCTAssertFalse(store.isICloudFrozen)
        XCTAssertFalse(shared.isICloudColdStartConnecting)
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        XCTAssertFalse(shared.isICloudFrozen || store.isICloudFrozen, "没登录的通知也不冻结")

        token.value = Data("A".utf8)
        shared.handleAppDidBecomeActive()
        try await waitUntil { store.isFile("iCloud://甲.md") }
        XCTAssertFalse(shared.isICloudFrozen)
        let s = try await open("iCloud://甲.md", in: win)
        XCTAssertTrue(s.canEdit)
        // 用起来以后再退出，照常冻结
        token.value = nil
        sync.recheckIdentity()
        XCTAssertTrue(s.isFrozen)
    }

    /// 冻结时要往iCloud里写的提问都撤下，问本机的都留着；离不开的那篇的补救框也留着。
    func testFreezingWithdrawsOnlyQuestionsThatWriteToICloud() async throws {
        let d = try await auditDevice(), other = WindowModel(shared: d.shared, isPrimaryWindow: false)
        let local = try await d.store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "甲")
        func ask(_ win: WindowModel, about path: WorkspacePath, in folder: WorkspacePath) {
            win.requestRename(path)
            win.requestDelete([path])
            win.requestCreate(.file, in: folder)
            win.requestImportFiles(into: folder)
            win.ask(.missingLink(PendingMissingLink(rawLink: "没有.md", suggestedPath: folder.appending("没有.md"))))
            win.ask(.moveConflict(PendingMoveConflict(
                conflict: MoveConflict(
                    sourcePath: folder.appending("源.md"), destinationFolder: folder.appending("目标"), existingPath: folder.appending("目标").appending("源.md")
                ), remainingPaths: []
            )))
        }
        let session = try await open("iCloud://甲.md", in: d.win)
        session.applyExternalBatchReplacement("没存的字")
        session.hasExternalConflict = true
        d.win.closeTab(d.win.selectedID)
        try await waitUntil { d.win.pendingUnsavedClose != nil && !d.win.isSavingBeforeClose }
        ask(d.win, about: "iCloud://甲.md", in: WorkspacePath(.iCloud))
        ask(other, about: local, in: WorkspaceStore.defaultWorkspacePath)
        XCTAssertEqual(d.win.dialogs.all.count, 7)
        XCTAssertEqual(other.dialogs.all.count, 6)
        // 发出换号信号的这一拍就要撤下，等一等的话别的核对也会撤，看不出是不是冻结时撤的
        d.token.value = nil
        NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        XCTAssertEqual(d.win.dialogs.all.map(\.id), [try XCTUnwrap(d.win.pendingUnsavedClose).id])
        XCTAssertEqual(other.dialogs.all.count, 6)
        XCTAssertTrue(session.isFrozen)
    }

    /// 3：退出账号以后不打算再用的，能关掉iCloud云盘，不再显示「iCloud不可用」。
    func testSignedOutUserCanTurnOffICloudDrive() async throws {
        let d = try await auditDevice()
        _ = try await open("iCloud://甲.md", in: d.win)
        for path in ["iCloud://乙.pdf", "External://资料/乙.pdf"] as [WorkspacePath] { d.shared.reportDownloadFailure(of: path, CocoaError(.fileReadUnknown)) }
        try await signOut(d)
        XCTAssertEqual(d.win.notice?.subject, .download("External://资料/乙.pdf"), "iCloud里的下载失败不用再说")
        XCTAssertTrue(d.shared.isICloudDriveEnabled)
        // 两个窗口都在问要不要关，在一个里答了，另一个跟着撤下
        let other = WindowModel(shared: d.shared, isPrimaryWindow: false)
        for win in [d.win, other] { win.ask(.turnOffICloudDrive()) }
        XCTAssertTrue(d.win.press("关闭并移除本地副本"))
        try await waitUntil { !d.shared.isICloudDriveEnabled && other.dialogs.all.isEmpty }
        XCTAssertNil(d.win.pendingErrorAlert)
        XCTAssertFalse(d.shared.isICloudFrozen)
        XCTAssertFalse(d.store.isICloudFrozen)
        XCTAssertFalse(d.shared.isICloudDriveEnabled)
        XCTAssertFalse(d.win.tabs.contains { $0.documentPath == "iCloud://甲.md" })
        XCTAssertTrue(d.store.displayedWorkspaces(in: .iCloud).isEmpty && d.store.displayedRootLooseFiles(in: .iCloud).isEmpty)
        d.shared.handleAppDidBecomeActive()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(d.shared.isICloudFrozen, "关掉以后回前台不能又冻结")
    }

    /// 关iCloud云盘，正回收本机副本的时候换了号：没关成，开关还开着，和平常换号一样冻结、等重新载入。以后再断开，照样冻结。
    func testAccountChangeWhileTurningOffICloudDriveStillFreezesLater() async throws {
        let e = try makeEnv(filesA: ["甲.md": "甲\n"], filesB: ["甲.md": "乙\n"])
        let token = Box<Data?>(Data("account-A".utf8)), root = Box<URL?>(e.containerA), containerB = e.containerB
        let store = WorkspaceStore(
            defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading,
            evictICloudDirectory: { _ in
                token.value = Data("account-B".utf8)
                root.value = containerB
                DispatchQueue.main.sync { NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil) }
            }
        )
        let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults,
                                     identityTokenData: { token.value }, containerResolver: { _ in root.value })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, backupDirectory: e.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud://甲.md") && store.stage(of: .iCloud) != .waiting }
        _ = await shared.disableICloudDrive()
        XCTAssertTrue(shared.isICloudDriveEnabled)
        try await waitUntil { shared.isICloudRecoveredAwaitingReload && store.iCloudDocumentsDirectoryURL == e.docsB }
        XCTAssertEqual(shared.iCloudRecoveryKind, .accountChanged)
        await shared.reloadFrozenICloudSessions()
        let s = try await open("iCloud://甲.md", in: win)
        XCTAssertEqual(s.currentText, "乙\n")
        XCTAssertTrue(s.canEdit)
        token.value = nil
        sync.recheckIdentity()
        XCTAssertTrue(s.isFrozen, "开着的iCloud断开了，要冻结")
    }

    /// 已恢复、等着重新载入的时候关iCloud云盘，正回收本机副本时又点了「重新载入」：不理，照样关掉。
    /// 理了会换一代，关到一半的作废，开关还开着，也没有一句话。
    func testReloadIsIgnoredWhileICloudDriveIsTurningOff() async throws {
        let e = try makeEnv(filesA: ["甲.md": "甲\n"])
        let root = Box<URL?>(e.containerA), isEvicting = Box(false), release = DispatchSemaphore(value: 0)
        let store = WorkspaceStore(
            defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading,
            evictICloudDirectory: { _ in
                isEvicting.value = true
                _ = release.wait(timeout: .now() + holdLimit)
            }
        )
        let sync = ICloudSyncService(startsMetadataQuery: false, defaults: e.defaults,
                                     identityTokenData: { Data("A".utf8) }, containerResolver: { _ in root.value })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, backupDirectory: e.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud://甲.md") && store.stage(of: .iCloud) != .waiting }
        _ = try await open("iCloud://甲.md", in: win)
        root.value = nil
        sync.refreshContainer()
        try await waitUntil { shared.isICloudFrozen && store.iCloudState == .unavailable(.containerUnavailable) }
        root.value = e.containerA
        sync.refreshContainer()
        try await waitUntil { shared.isICloudRecoveredAwaitingReload && store.iCloudDocumentsDirectoryURL == e.docsA }

        let turningOff = Task { await shared.disableICloudDrive() }
        try await waitUntil { isEvicting.value }
        XCTAssertTrue(shared.isICloudReloadDisabled)
        await shared.reloadFrozenICloudSessions()
        release.signal()
        let error = await turningOff.value
        XCTAssertNil(error)
        XCTAssertFalse(shared.isICloudDriveEnabled, "要真的关掉")
        XCTAssertFalse(shared.isICloudFrozen)
        XCTAssertFalse(shared.isICloudReloadDisabled)
    }

    /// 4：冻结时关iCloud云盘被未存更改挡下，停掉的探测和元数据监听都要接回来。
    func testBlockedDisableWhileFrozenResumesConnection() async throws {
        let e = try makeEnv(filesA: ["甲.md": "甲\n"])
        let root = Box<URL?>(e.containerA), slow = Box(false)
        let store = WorkspaceStore(defaults: e.defaults, documentsDirectoryURL: e.localDocs, initialICloudState: .loading)
        let sync = ICloudSyncService(startsMetadataQuery: true, defaults: e.defaults, identityTokenData: { Data("A".utf8) },
                                     containerResolver: { _ in if slow.value { Thread.sleep(forTimeInterval: 0.4) }; return root.value })
        let shared = SharedAppStore(store: store, defaults: e.defaults, iCloudSync: sync, backupDirectory: e.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud://甲.md") && store.stage(of: .iCloud) != .waiting }
        let s = try await open("iCloud://甲.md", in: win)
        s.applyExternalBatchReplacement("未存")
        func lose() async throws {
            root.value = nil
            sync.refreshContainer()
            try await waitUntil { s.isFrozen && store.iCloudState == .unavailable(.containerUnavailable) }
        }
        // 正在重新连接时
        try await lose()
        root.value = e.containerA
        slow.value = true
        sync.refreshContainer()
        let whileConnecting = await shared.disableICloudDrive()
        XCTAssertNotNil(whileConnecting)
        try await waitUntil { shared.isICloudRecoveredAwaitingReload && store.iCloudDocumentsDirectoryURL == e.docsA }
        slow.value = false
        // 已恢复、等重新载入时
        XCTAssertTrue(hasMetadataQuery(sync))
        let whileRecovered = await shared.disableICloudDrive()
        XCTAssertNotNil(whileRecovered)
        XCTAssertTrue(shared.isICloudRecoveredAwaitingReload, "挡下以后不退回「iCloud不可用」")
        XCTAssertTrue(hasMetadataQuery(sync))
        await shared.reloadFrozenICloudSessions()
        XCTAssertTrue(s.canEdit)
        XCTAssertEqual(s.currentText, "未存")
    }

    /// 6：冻结期间到的首轮同步状态，重载以后补上。
    func testMetadataDeliveredWhileFrozenAppliesAfterReload() async throws {
        let d = try await auditDevice()
        _ = try await open("iCloud://甲.md", in: d.win)
        try await auditFreeze(d)
        d.root.value = d.env.containerA
        d.sync.refreshContainer()
        try await waitUntil { d.shared.isICloudRecoveredAwaitingReload && d.store.iCloudDocumentsDirectoryURL == d.env.docsA }
        let uploading = ICloudItemAvailability.evaluate(
            realFileExists: true, placeholderExists: false, downloadStage: .current, isDownloading: false, hasDownloadingError: false,
            isUploading: true, hasUploadingError: false, hasUnresolvedConflicts: false)
        let key = ICloudSyncService.normalizedPathKey(for: d.env.docsA.appending(path: "甲.md"))
        d.sync.scheduleMetadataDelivery([key: uploading], needsDiskRescan: true)
        try await waitUntil { d.sync.metadataAvailabilityByPath[key] == uploading }
        XCTAssertTrue(d.shared.isICloudFrozen)
        await d.shared.reloadFrozenICloudSessions()
        XCTAssertEqual(d.store.syncStatus(for: "iCloud://甲.md"), uploading.syncStatus)
    }

    /// 退到后台以后才到的云端状态先留着，回到前台补上，徽标不停在旧的样子。
    func testMetadataDeliveredWhilePausedAppliesAfterResume() async throws {
        let d = try await auditDevice()
        let uploading = ICloudItemAvailability(syncStatus: .uploading, isMissingLocalContent: false, canRequestDownload: false)
        let key = ICloudSyncService.normalizedPathKey(for: d.env.docsA.appending(path: "甲.md"))
        d.sync.pauseMonitoring()
        d.sync.scheduleMetadataDelivery([key: uploading], needsDiskRescan: false)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(d.store.syncStatus(for: "iCloud://甲.md"), .current, "在后台时不动")
        d.sync.resumeMonitoring()
        try await waitUntil { d.store.syncStatus(for: "iCloud://甲.md") == .uploading }
    }

    /// 8：重新登录后云端文稿还没回来就点「重新载入」：有改动的页和最近项目都留着，回来以后再点一次就接上。
    func testReloadBeforeCloudFilesReturnKeepsDraftAndRecents() async throws {
        let d = try await auditDevice()
        let path: WorkspacePath = "iCloud://甲.md"
        let url = d.env.docsA.appending(path: "甲.md")
        let s = try await open(path, in: d.win)
        s.applyExternalBatchReplacement("未存")
        XCTAssertTrue(d.shared.recent.contains(path))
        try await signOut(d)
        try FileManager.default.removeItem(at: url)
        d.token.value = Data("account-A".utf8)
        d.shared.handleAppDidBecomeActive()
        try await waitUntil { d.shared.isICloudRecoveredAwaitingReload && d.store.iCloudDocumentsDirectoryURL == d.env.docsA }
        await d.shared.reloadFrozenICloudSessions()
        XCTAssertFalse(d.shared.isICloudFrozen)
        XCTAssertTrue(s.isFrozen && !s.isDetached)
        XCTAssertEqual(s.currentText, "未存")
        XCTAssertTrue(d.shared.recent.contains(path), "最近项目先不清")
        XCTAssertEqual(d.win.toastMessage, "暂时无法从iCloud载入“甲.md”，请稍后重试")

        try Data("原文\n".utf8).write(to: url)
        await d.shared.reloadFrozenICloudSessions()
        XCTAssertFalse(s.isFrozen)
        XCTAssertTrue(s.hasExternalConflict, "重新下载回来的是新文件，由用户选")
        await s.resolveConflictByKeepingLocal()
        XCTAssertTrue(s.canEdit)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "未存\n")
    }
}

// MARK: - 已经在等文件协调了才换号

/// 通知还没到，账号先变了：逐个写入点轮到时都要自己核对。
extension ICloudFreezeIntegrationTests {
    private typealias CloudOperation = (name: String, run: @MainActor (AuditDevice) async throws -> Void)

    private var cloudOperations: [CloudOperation] {
        [
            ("新建文稿", { _ = try await $0.store.createDocument(in: WorkspacePath(.iCloud), named: "新") }),
            ("新建文件夹", { _ = try await $0.store.createFolder(in: WorkspacePath(.iCloud), named: "新夹") }),
            ("按链接新建", { _ = try await $0.store.createDocumentAtFullLogicalPath("iCloud://夹/新.md") }),
            ("按链接新建（带文件夹）", { _ = try await $0.store.createDocumentAtFullLogicalPath("iCloud://夹/新夹/新.md") }),
            ("改名", { _ = try await $0.store.rename(path: "iCloud://甲.md", to: "改.md") }),
            ("复制", { _ = try await $0.store.duplicate(path: "iCloud://甲.md") }),
            ("粘贴", { _ = try await $0.store.copy(paths: ["iCloud://甲.md"], toFolder: "iCloud://夹", conflictPolicy: .ask) }),
            ("拷贝", { _ = try await $0.store.copy(paths: ["iCloud://甲.md"], toFolder: "iCloud://夹", conflictPolicy: .keepBoth) }),
            ("移动", { _ = try await $0.store.move(paths: ["iCloud://甲.md"], toFolder: "iCloud://夹") }),
            ("移到iCloud根目录", { _ = try await $0.store.move(paths: ["iCloud://夹/乙.md"], toRootOf: .iCloud) }),
            ("移出iCloud", { _ = try await $0.store.move(paths: ["iCloud://甲.md"], toRootOf: .local) }),
            ("导入", { d in
                let source = d.env.root.appending(path: "外来.md")
                try Data("外来".utf8).write(to: source)
                _ = try await d.store.importItems(from: [source], into: d.store.importDestinationSnapshot(WorkspacePath(.iCloud)))
            }),
            ("永久删除", { _ = try await $0.store.trashOrDelete(paths: ["iCloud://甲.md"], permanently: true) }),
            ("新建“斟酌笔记”", { d in
                try await d.store.ensureICloudDefaultWorkspaceSeeded(at: d.env.docsA, generation: d.store.iCloudImportFence.generation)
            }),
        ]
    }

    /// 逐个写入点：正等着云端文件夹的协调时账号标识变了（通知还没到），轮到时不写。
    func testEveryCloudWriteStopsWhenTheAccountChangesWhileWaiting() async throws {
        for (name, run) in cloudOperations {
            let d = try await auditDevice()
            let folder = d.env.docsA.appending(path: "夹", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("乙".utf8).write(to: folder.appending(path: "乙.md"))
            await d.store.rescanAllWorkspacesAsync()
            func snapshot() -> [String] { (FileManager.default.subpaths(atPath: d.env.docsA.path) ?? []).sorted() }
            func local() -> [String] { (FileManager.default.subpaths(atPath: d.env.localDocs.path) ?? []).sorted() }
            let before = snapshot(), localBefore = local()
            let lock = try await holdCopyDirectory(d.env.docsA)
            let task = Task { try await run(d) }
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(snapshot(), before, "\(name)：用例要真的卡在协调上")
            d.token.value = Data("account-B".utf8)
            lock.signal()
            let result = await task.result
            XCTAssertThrowsError(try result.get(), name)
            XCTAssertEqual(snapshot(), before, name)
            XCTAssertEqual(local(), localBefore, name)
        }
    }

    /// 「统一所有文稿的格式」正等着写云端的一篇时换了号：轮到时不写，后面云端的也跳过，本机的照改。没有许可的一样。
    func testUnifyingStopsForTheCloudWhenTheAccountChangesWhileWaiting() async throws {
        let d = try await auditDevice(), first = d.env.docsA.appending(path: "甲.md"), local = d.env.localDocs.appending(path: "本机.md")
        try Data("* 云端\n".utf8).write(to: first)
        try Data("* 本机\n".utf8).write(to: local)
        await d.store.rescanAllWorkspacesAsync()
        let permit = try d.store.iCloudImportPermit(), paths: [WorkspacePath] = ["iCloud://甲.md", "本机.md"], formats = d.shared.formats
        let lock = try await holdCopyDirectory(d.env.docsA)
        let task = Task { await formats.unify(paths, as: ListFormat(), permit: permit) }
        try await waitUntil { formats.work == .unifying(done: 0, total: 2) }
        try await Task.sleep(for: .milliseconds(150))
        d.token.value = Data("account-B".utf8)
        lock.signal()
        let report = await task.value
        XCTAssertEqual(report?.skipped.map(\.reason), [.iCloudUnavailable])
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "* 云端\n")
        XCTAssertEqual(try String(contentsOf: local, encoding: .utf8), "- 本机\n")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: d.env.docsA.path), ["甲.md"], "不留临时文件")

        // 换回原来的账号，重新签了才写
        d.token.value = Data("account-A".utf8)
        let unsigned = await formats.unify(["iCloud://甲.md"], as: ListFormat(), permit: nil)
        XCTAssertEqual(unsigned?.skipped.map(\.reason), [.iCloudUnavailable])
        let signed = await formats.unify(["iCloud://甲.md"], as: ListFormat(), permit: try d.store.iCloudImportPermit())
        XCTAssertEqual(signed?.changed, 1)
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "- 云端\n")
    }

    /// 选用冲突版本，已经在等着写原件时换了号：轮到时不写，旧账号的版本不进新账号的同名文件。
    func testConflictChoiceStopsWhenTheAccountChangesWhileWaiting() async throws {
        for announces in [false, true] {
            let d = try await auditDevice()
            let s = try await open("iCloud://甲.md", in: d.win)
            s.applyExternalBatchReplacement("甲账号私稿")
            s.hasExternalConflict = true
            let chosen = d.env.root.appending(path: "所选.md")
            try Data("甲账号选中的版本\n".utf8).write(to: chosen)
            let asked = Box(false)
            let gate = AuditPresenter(url: s.originalURL, writing: true) {
                asked.value = true
                d.token.value = Data("account-B".utf8)
                if announces { NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil) }
            }
            NSFileCoordinator.addFilePresenter(gate)
            defer { NSFileCoordinator.removeFilePresenter(gate) }
            await s.resolveConflict(choosingVersionAt: chosen) { try Data(contentsOf: chosen).write(to: $0, options: .atomic) }
            XCTAssertTrue(asked.value, "用例要真的在等写原件时换号")
            XCTAssertEqual(try String(contentsOf: d.env.docsA.appending(path: "甲.md"), encoding: .utf8), "原文\n", "通知\(announces)")
            XCTAssertEqual(s.currentText, "甲账号私稿")
        }
    }

    /// 选用冲突版本，正等着写冲突副本时换了号：旧账号的字不留在新账号的文件夹里。
    func testConflictCopyStopsWhenTheAccountChangesWhileWaiting() async throws {
        let d = try await auditDevice()
        let s = try await open("iCloud://甲.md", in: d.win)
        s.applyExternalBatchReplacement("甲账号私稿")
        s.hasExternalConflict = true
        let chosen = d.env.root.appending(path: "所选.md")
        try Data("甲账号选中的版本\n".utf8).write(to: chosen)
        // 读原件时排上一次占着整个文件夹的写入：原件读完轮到它，写副本的只能等着，这时换号
        let held = Box(false), docsA = d.env.docsA, token = d.token
        let gate = ReadGate(url: s.originalURL) {
            Thread.detachNewThread {
                NSFileCoordinator().coordinate(writingItemAt: docsA, options: .forMoving, error: nil) { _ in
                    held.value = true
                    Thread.sleep(forTimeInterval: 0.15)
                    token.value = Data("account-B".utf8)
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        NSFileCoordinator.addFilePresenter(gate)
        defer { NSFileCoordinator.removeFilePresenter(gate) }
        await s.resolveConflict(choosingVersionAt: chosen) { try Data(contentsOf: chosen).write(to: $0, options: .atomic) }
        XCTAssertTrue(held.value, "用例要真的卡在写副本上")
        let names = try FileManager.default.contentsOfDirectory(atPath: docsA.path)
        XCTAssertEqual(names, ["甲.md"], "旧账号的字留在了新账号的文件夹里")
        XCTAssertEqual(try String(contentsOf: docsA.appending(path: "甲.md"), encoding: .utf8), "原文\n")
        XCTAssertEqual(s.currentText, "甲账号私稿")
    }
}

/// 第一次有人要读原件时做一件事再让开。
private final class ReadGate: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?

    init(url: URL, action: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        self.action = action
        super.init()
    }

    func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        let first = lock.withLock { () -> (@Sendable () -> Void)? in defer { action = nil }; return action }
        first?()
        reader(nil)
    }
}
