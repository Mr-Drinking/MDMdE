// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import Observation
import XCTest
@testable import MDMdE

/// 个人收藏什么时候去掉，找不到的怎么显示（修复重构计划 3E-6 第 4 件），收藏怎么同步（R1）。
///
/// 收藏只在用户明确的操作里去掉：取消收藏，在 App 里删掉，换账号时清本机的 iCloud 收藏（不写云端）；在 App 里改名、移动跟着改。
/// 目标找不到（在别处删了、还没同步下来、iCloud 不可用）的留着，起始页上显示成灰色，点了轻提示。关「使用iCloud云盘」只是不显示 iCloud 收藏。
/// R1 起收藏存成条目、按收藏时间从新到旧排；同步每条一个键，三方合并，不等文件索引、不等容器接上，iCloud 不可用时的改动也照常合并。
/// 测试里云端来的收藏收藏时间是 1000 秒左右（`InMemoryCloudKVStore.putFavorites`），本机新收藏的是现在，所以本机新收藏的排在前面。
@MainActor
final class FavoriteKeepingTests: XCTestCase {

    private typealias Env = (root: URL, localDocs: URL, container: URL, containerDocs: URL, defaults: UserDefaults)

    private static let savedRecentKey = "mdmde_recentDocuments_v2"

    /// 测试中途换掉容器解析结果用（解析在后台线程上跑）。
    private final class ContainerBox: @unchecked Sendable {
        private let lock = NSLock()
        private var url: URL?
        init(_ url: URL?) { self.url = url }
        var value: URL? {
            get { lock.withLock { url } }
            set { lock.withLock { url = newValue } }
        }
    }

    private struct Device {
        let store: WorkspaceStore
        let iCloudSync: ICloudSyncService?
        let prefSync: CloudPreferencesSync?
        let shared: SharedAppStore
        let window: WindowModel
    }

    /// 本机文稿目录里放好 `local`，iCloud 容器的 `Documents/` 里放好 `cloud`（相对路径和内容）。
    private func makeEnv(local: [String: String] = [:], cloud: [String: String] = [:]) throws -> Env {
        let (root, defaults) = makeIsolatedStorage(asShipped: true)
        let localDocs = root.appending(path: "LocalDocuments", directoryHint: .isDirectory)
        let container = root.appending(path: "Container", directoryHint: .isDirectory)
        let containerDocs = container.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: localDocs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: containerDocs, withIntermediateDirectories: true)
        for (path, text) in local { try write(text, to: path, in: localDocs) }
        for (path, text) in cloud { try write(text, to: path, in: containerDocs) }
        return (root, localDocs, container, containerDocs, defaults)
    }

    private func write(_ text: String, to relativePath: String, in directory: URL) throws {
        let url = directory.appending(path: relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// 一台设备，用 `env` 里的偏好、文稿目录和容器（同一个 `env` 再建一次就是重开 App）。
    /// - `container` 给了就带 iCloud 同步服务（打开了「使用iCloud云盘」，容器从它解析，启动时先是连接中）；
    ///   不给就直接接好 `env.containerDocs`，没有同步服务。
    /// - `kv` 给了就开着「同步设置与个人收藏」，头一次用这个 `env` 时当成已经和它同步过。
    private func makeDevice(
        env: Env, container: ContainerBox? = nil, kv: InMemoryCloudKVStore? = nil,
        identity: @escaping () -> Data? = { nil }
    ) -> Device {
        let store: WorkspaceStore
        var iCloudSync: ICloudSyncService?
        if let container {
            env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
            store = WorkspaceStore(
                defaults: env.defaults,
                documentsDirectoryURL: env.localDocs,
                initialICloudState: .loading,
                trashItem: { try FileManager.default.removeItem(at: $0) },
                evictICloudDirectory: { _ in }
            )
            iCloudSync = ICloudSyncService(
                startsMetadataQuery: false,
                defaults: env.defaults,
                hasIdentityToken: { true },
                containerResolver: { _ in container.value }
            )
        } else {
            store = WorkspaceStore(
                defaults: env.defaults,
                documentsDirectoryURL: env.localDocs,
                iCloudDocumentsDirectoryURL: env.containerDocs,
                trashItem: { try FileManager.default.removeItem(at: $0) }
            )
        }
        var prefSync: CloudPreferencesSync?
        if let kv {
            if env.defaults.object(forKey: CloudPreferencesSync.syncEnabledDefaultsKey) == nil {
                env.defaults.markAsSyncing(with: kv, account: identity())
            }
            prefSync = CloudPreferencesSync(cloudStore: kv, defaults: env.defaults, deviceFamily: .phone, accountIdentity: identity)
        }
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: iCloudSync, preferencesSync: prefSync)
        let window = WindowModel(shared: shared, isPrimaryWindow: false)
        return Device(store: store, iCloudSync: iCloudSync, prefSync: prefSync, shared: shared, window: window)
    }

    /// 点起始页上的这一条，返回轻提示（没有提示为 nil）。
    private func tapFavorite(_ path: WorkspacePath, in window: WindowModel) -> String? {
        window.toastMessage = nil
        window.openFavorite(path, usesSidebar: true)
        return window.toastMessage
    }

    // MARK: - 找不到目标的收藏

    /// 本机工作区里的收藏，目标在「文件」App 里被删掉：重新扫描、iCloud 状态落定、重开 App 以后都还在，
    /// 起始页上灰着，点了提示找不到、不动当前页；长按移除才去掉。启动时目标就已经不在的也留着。
    func testMissingLocalFavoritesStayThroughICloudResolutionAndRelaunch() async throws {
        let env = try makeEnv(local: ["本地/甲.md": "甲", "本地/乙.md": "乙", "本地/子/丙.md": "丙"])
        let saved: [WorkspacePath] = ["本地/甲.md", "本地/乙.md", "本地/子", "本地/早就没了.md"]
        env.defaults.saveFavorites(saved, folders: ["本地/子"])
        // 「最近项目」照旧会清：拿它看 iCloud 状态落定以后那一步跑完了没有
        env.defaults.set(["iCloud://笔记/旧.md", "Local://本地/乙.md", "Local://本地/甲.md"], forKey: Self.savedRecentKey)
        let container = ContainerBox(nil)
        let device = makeDevice(env: env, container: container)
        XCTAssertEqual(device.shared.favorites, saved, "启动时目标已经不在的也留着")

        // 第一次落定：容器接不上 -> R11 冻结期间保留最近项目灰显
        try await waitUntil { device.store.iCloudState == .unavailable(.containerUnavailable) && device.shared.isICloudFrozen }
        XCTAssertEqual(device.store.iCloudState, .unavailable(.containerUnavailable))
        XCTAssertTrue(device.shared.recent.contains("iCloud://笔记/旧.md"), "R11冻结期间保留iCloud最近项目")

        // 在「文件」App 里删掉乙，重新扫描
        try FileManager.default.removeItem(at: env.localDocs.appending(path: "本地/乙.md"))
        await device.shared.rescanAndCheckExternalModifications()
        XCTAssertFalse(device.store.isFile("本地/乙.md"))
        XCTAssertEqual(device.shared.favorites, saved)
        XCTAssertEqual(device.shared.recent, ["iCloud://笔记/旧.md", "本地/乙.md", "本地/甲.md"])

        // 又落定一次（同一个账号，容器接上了）：云端的文稿可能还没回来，「最近项目」里的旧项这次运行不清（R9），收藏也不清。
        // 本地乙同样要到下次启动才清
        container.value = env.container
        device.iCloudSync?.refreshContainer()
        try await waitUntil { device.store.stage(of: .iCloud) == .complete }
        XCTAssertEqual(device.shared.recent, ["iCloud://笔记/旧.md", "本地/乙.md", "本地/甲.md"])
        XCTAssertTrue(device.store.isICloudContainerAvailable)
        XCTAssertEqual(device.shared.favorites, saved)
        XCTAssertEqual(device.window.favoriteStatus(of: "本地/甲.md"), .available)
        XCTAssertEqual(device.window.favoriteStatus(of: "本地/子"), .available)
        XCTAssertEqual(device.window.favoriteStatus(of: "本地/乙.md"), .missing)
        XCTAssertEqual(device.window.favoriteStatus(of: "本地/早就没了.md"), .missing)

        // 点灰着的：提示找不到，不开标签页
        XCTAssertEqual(tapFavorite("本地/乙.md", in: device.window), "找不到“乙.md”，可能已被移动或删除")
        XCTAssertEqual(device.window.currentPage, .startPage)
        XCTAssertEqual(device.window.tabs.count, 1)
        // 点找得到的：文件夹在文件列表里显示出来，文稿打开
        XCTAssertNil(tapFavorite("本地/子", in: device.window))
        XCTAssertEqual(device.window.revealTarget, "本地/子")
        XCTAssertNil(tapFavorite("本地/甲.md", in: device.window))
        XCTAssertEqual(device.window.currentDocument, "本地/甲.md")

        // 重开 App：都还在
        let relaunched = makeDevice(env: env)
        XCTAssertEqual(relaunched.shared.favorites, saved)
        XCTAssertFalse(relaunched.shared.recent.contains("本地/乙.md"))
        XCTAssertEqual(relaunched.window.favoriteStatus(of: "本地/乙.md"), .missing)

        // 长按「从个人收藏中移除」
        relaunched.window.toggleFavorite("本地/乙.md")
        XCTAssertEqual(relaunched.shared.favorites, ["本地/甲.md", "本地/子", "本地/早就没了.md"])
    }

    /// iCloud 还在连接时 iCloud 收藏照常显示，点了提示正在连接；iCloud 用不了（不是连接中）时留着、灰着，
    /// 点了提示 iCloud 用不了；恢复以后找得到的变回正常，找不到的灰着、提示找不到。同步没开。
    func testICloudFavoritesStayWhileICloudIsUnavailable() async throws {
        let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲"])
        let saved: [WorkspacePath] = ["iCloud://笔记/甲.md", "iCloud://笔记/乙.md", "本地/草稿.md"]
        env.defaults.saveFavorites(saved)
        env.defaults.set(["iCloud://笔记/甲.md"], forKey: Self.savedRecentKey)
        let container = ContainerBox(nil)
        let device = makeDevice(env: env, container: container)
        XCTAssertEqual(device.shared.favorites, saved, "连接中一条不删")
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud://笔记/甲.md"), .connectingICloud)
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud://笔记/乙.md"), .connectingICloud)
        XCTAssertEqual(device.window.favoriteStatus(of: "本地/草稿.md"), .available)
        XCTAssertEqual(tapFavorite("iCloud://笔记/甲.md", in: device.window), "正在连接iCloud，请稍候…")

        try await waitUntil { device.store.iCloudState == .unavailable(.containerUnavailable) && device.shared.isICloudFrozen }
        XCTAssertEqual(device.store.iCloudState, .unavailable(.containerUnavailable))
        XCTAssertEqual(device.shared.recent, ["iCloud://笔记/甲.md"], "R11冻结期间最近项目保留灰显")
        XCTAssertTrue(device.window.isICloudItemDimmed("iCloud://笔记/甲.md"))
        XCTAssertEqual(device.shared.favorites, saved)
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud://笔记/甲.md"), .iCloudUnavailable)
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud://笔记/乙.md"), .iCloudUnavailable)
        XCTAssertEqual(device.window.favoriteStatus(of: "本地/草稿.md"), .available)
        XCTAssertEqual(tapFavorite("iCloud://笔记/甲.md", in: device.window), "iCloud不可用，无法打开“甲.md”")
        XCTAssertEqual(device.window.currentPage, .startPage)

        container.value = env.container
        device.iCloudSync?.refreshContainer()
        try await waitUntil { device.store.isFile("iCloud://笔记/甲.md") || device.shared.isICloudRecoveredAwaitingReload }
        if device.shared.isICloudRecoveredAwaitingReload {
            await device.shared.reloadFrozenICloudSessions()
        }
        try await waitUntil { device.store.isFile("iCloud://笔记/甲.md") }
        XCTAssertEqual(device.shared.favorites, saved)
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud://笔记/甲.md"), .available)
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud://笔记/乙.md"), .missing)
        XCTAssertEqual(
            tapFavorite("iCloud://笔记/乙.md", in: device.window),
            "找不到“乙.md”，可能尚未从iCloud同步，或已被删除"
        )
        XCTAssertEqual(device.window.currentPage, .startPage)
        XCTAssertNil(tapFavorite("iCloud://笔记/甲.md", in: device.window))
        XCTAssertEqual(device.window.currentDocument, "iCloud://笔记/甲.md")
    }

    /// 冷启动时 iCloud 还在连接；容器接好以后、文件索引跟上之前还有一小段（`updateICloudState` 先换状态、再等扫描）。
    /// 这两段里 iCloud 收藏都照常显示，不先闪一下灰。像起始页那样盯着状态，每次变了都记下来。
    func testICloudFavoritesDoNotFlashGrayWhileICloudConnects() async throws {
        let env = try makeEnv(cloud: ["笔记/甲.md": "甲"])
        let paths: [WorkspacePath] = ["iCloud://笔记/甲.md", "iCloud://笔记"]
        env.defaults.saveFavorites(paths, folders: ["iCloud://笔记"])
        let device = makeDevice(env: env, container: ContainerBox(env.container))
        let watcher = FavoriteStatusWatcher(device.window, paths: paths)

        try await waitUntil { device.store.isFile("iCloud://笔记/甲.md") }
        await watcher.finish()

        XCTAssertEqual(watcher.samples.first, .init(iCloudIsAvailable: false, statuses: [.connectingICloud, .connectingICloud]))
        XCTAssertEqual(watcher.samples.last, .init(iCloudIsAvailable: true, statuses: [.available, .available]))
        XCTAssertTrue(
            watcher.samples.contains(.init(iCloudIsAvailable: true, statuses: [.connectingICloud, .connectingICloud])),
            "容器接好、索引还没跟上的那一小段要读到过（不然这条用例什么也没测）"
        )
        let dimmed = watcher.samples.filter { $0.statuses.contains(where: \.isDimmed) }
        XCTAssertTrue(dimmed.isEmpty, "闪了一下灰：\(dimmed)")
    }

    // MARK: - 云端来的收藏

    /// 云端记录里有、这台设备上文件已经没了（在别的设备上删掉了，那边没取消收藏）：重新扫描、重开 App 都留着，灰着；
    /// 推上云端时照原样带上。用户自己移除了才去掉，并推上云端。
    func testCloudFavoriteWhoseFileIsGoneStaysAndIsPushedAlong() async throws {
        let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲", "笔记/乙.md": "乙"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["笔记/甲.md", "笔记/乙.md"])
        var device = makeDevice(env: env, kv: kv)
        XCTAssertEqual(device.shared.favorites, ["iCloud://笔记/甲.md", "iCloud://笔记/乙.md"])

        try FileManager.default.removeItem(at: env.containerDocs.appending(path: "笔记/乙.md"))
        await device.shared.rescanAndCheckExternalModifications()
        XCTAssertEqual(device.shared.favorites, ["iCloud://笔记/甲.md", "iCloud://笔记/乙.md"])
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud://笔记/乙.md"), .missing)

        // 重开 App
        device = makeDevice(env: env, kv: kv)
        XCTAssertEqual(device.shared.favorites, ["iCloud://笔记/甲.md", "iCloud://笔记/乙.md"])
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud://笔记/乙.md"), .missing)
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)

        // 在这台设备上收藏一篇本机的：云端的乙不受影响
        device.window.toggleFavorite("本地/草稿.md")
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/甲.md", "iCloud://笔记/乙.md"])
        XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md", "笔记/乙.md"])
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)

        // 长按移除灰着的乙：去掉，云端删掉这一条
        device.window.toggleFavorite("iCloud://笔记/乙.md")
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/甲.md"])
        XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md"])
    }

    /// 云端记录里的写法和文件到了以后的大小写不一样（「Readme.md」和「README.md」）：文件到之前按云端的写法进列表、灰着；
    /// 到了以后再并一次，换成本机的写法、变回正常（不会一直灰着），不往云端写。
    func testCloudFavoriteArrivingWithDifferentCaseIsReconverted() async throws {
        let env = try makeEnv(cloud: ["笔记/甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["笔记/Readme.md"])
        let device = makeDevice(env: env, kv: kv)
        XCTAssertEqual(device.shared.favorites, ["iCloud://笔记/Readme.md"])
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud://笔记/Readme.md"), .missing)

        try write("说明", to: "笔记/README.md", in: env.containerDocs)
        await device.shared.rescanAndCheckExternalModifications()
        XCTAssertEqual(device.shared.favorites, ["iCloud://笔记/README.md"])
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud://笔记/README.md"), .available)
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)
        XCTAssertEqual(kv.favoritePaths, ["笔记/Readme.md"])
    }

    /// 容器刚接好、文件索引还没跟上的那一小段里收到云端的通知：照常合并（R1 起合并只看规范路径），什么都不用改、不写；
    /// 显示路径等索引跟上以后换成本机文件的写法。云端记录大小写不同的那一条和本机的是同一个键，按云端的记录。
    func testCloudRecordArrivingBeforeTheICloudIndexIsNotMergedYet() async throws {
        let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/README.md": "说明"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["笔记/Readme.md"])
        let saved: [WorkspacePath] = ["本地/草稿.md", "iCloud://笔记/README.md"]
        env.defaults.saveFavorites(saved, matching: kv)
        // 「最近项目」照旧会清：拿它看容器接好以后的那一步跑完了没有
        env.defaults.set(["iCloud://笔记/不在了.md"], forKey: Self.savedRecentKey)
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv)
        let prefSync = try XCTUnwrap(device.prefSync)
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/Readme.md"], "连接中按记录的写法显示")

        // 容器一接好、索引还没跟上时，通知正好到
        let probe = AwaitingICloudIndexProbe(store: device.store) {
            prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [])
        }

        try await waitUntil { device.shared.recent.isEmpty }
        XCTAssertTrue(probe.didFire, "通知要在容器接好、索引还没跟上的那一小段里到（不然这条用例什么也没测）")
        XCTAssertTrue(device.store.isFile("iCloud://笔记/README.md"))
        XCTAssertEqual(device.shared.favorites, saved)
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)
    }

    // MARK: - 用户明确的操作

    /// 在 App 里取消收藏、改名、删掉：照旧跟着去掉或改掉，推上云端。
    func testUnfavoriteRenameAndDeleteInAppUpdateTheCloudRecord() async throws {
        let env = try makeEnv(cloud: ["笔记/甲.md": "甲", "笔记/乙.md": "乙", "笔记/丙.md": "丙"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["笔记/甲.md", "笔记/乙.md", "笔记/丙.md"])
        let device = makeDevice(env: env, kv: kv)
        XCTAssertEqual(device.shared.favorites, ["iCloud://笔记/甲.md", "iCloud://笔记/乙.md", "iCloud://笔记/丙.md"])

        device.window.toggleFavorite("iCloud://笔记/乙.md")
        XCTAssertEqual(device.shared.favorites, ["iCloud://笔记/甲.md", "iCloud://笔记/丙.md"])
        XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md", "笔记/丙.md"])

        device.window.rename(path: "iCloud://笔记/甲.md", to: "甲改.md")
        try await waitUntil { device.shared.favorites.contains("iCloud://笔记/甲改.md") }
        XCTAssertEqual(device.shared.favorites, ["iCloud://笔记/甲改.md", "iCloud://笔记/丙.md"])
        XCTAssertEqual(kv.favoritePaths, ["笔记/甲改.md", "笔记/丙.md"], "改名换了键，收藏时间不变")

        device.window.pendingDeleteRequest = device.window.makeDeleteRequest(["iCloud://笔记/丙.md"], permanently: false)
        device.window.confirmDelete(try XCTUnwrap(device.window.pendingDeleteRequest))
        try await waitUntil { !device.shared.favorites.contains("iCloud://笔记/丙.md") }
        XCTAssertFalse(device.store.isFile("iCloud://笔记/丙.md"))
        XCTAssertEqual(device.shared.favorites, ["iCloud://笔记/甲改.md"])
        XCTAssertEqual(kv.favoritePaths, ["笔记/甲改.md"])
    }

    /// 关掉「使用iCloud云盘」（R1 改写）：iCloud 收藏只是不显示，记录不动，不写云端；关着的时候别的设备又收藏了一篇，
    /// 照样合并进记录（不显示）。再打开时都显示出来，这台设备上没有文件的那一条灰着。原来关的时候清掉本机列表里的 iCloud 收藏。
    func testTurningICloudDriveOffClearsLocalCloudFavoritesWithoutPushing() async throws {
        let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["笔记/甲.md"])
        env.defaults.saveFavorites(["本地/草稿.md"])
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv)
        try await waitUntil { device.shared.favorites.contains("iCloud://笔记/甲.md") }
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/甲.md"])

        let error = await device.window.shared.disableICloudDrive()
        XCTAssertNil(error)
        XCTAssertEqual(device.store.iCloudState, .disabledByUser)
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md"])
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)
        XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md"])

        // 别的设备又收藏了一篇（这台设备上没有这个文件）：并进记录，不显示
        kv.putFavorites(["笔记/新.md"], newest: 2_000)
        device.prefSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [])
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md"])

        device.shared.enableICloudDrive()
        try await waitUntil { device.shared.favorites.contains("iCloud://笔记/甲.md") }
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/新.md", "iCloud://笔记/甲.md"])
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud://笔记/新.md"), .missing)
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)
    }

    // MARK: - iCloud 不可用时移除（修复重构计划 3E-6 补，作者 2026-12-17 定；R1 改写）
    //
    // iCloud 不可用（容器接不上，映射表是空的）时 iCloud 收藏留着、灰着（第 4 件）。在这台设备上移除一条也写上云端，
    // 恢复以后不回来。R1 起不分可用不可用，一律三方合并：有基线就分得清哪些是这台设备改的、哪些是别的设备这期间改的，
    // 别的设备的改动这时也照样并进来。换账号时清本机的 iCloud 收藏照旧不写，收藏同步关着时照旧不写。

    /// 一台开着「使用iCloud云盘」和「同步设置与个人收藏」的设备，等容器接好、按云端记录并过一次再返回。
    /// 「最近项目」里放一条不存在的 iCloud 路径，连接中留着，接好以后的处理清掉它，清掉了就是并过了（同一段同步代码里）。
    private func makeConnectedSyncingDevice(
        env: Env, kv: InMemoryCloudKVStore, identity: @escaping () -> Data? = { nil }
    ) async throws -> (Device, ContainerBox) {
        env.defaults.set(["iCloud://不在了.md"], forKey: Self.savedRecentKey)
        let container = ContainerBox(env.container)
        let device = makeDevice(env: env, container: container, kv: kv, identity: identity)
        try await waitUntil { device.shared.recent.isEmpty }
        XCTAssertTrue(device.store.isICloudContainerAvailable)
        return (device, container)
    }

    private func reconnect(_ device: Device, _ container: ContainerBox, to url: URL?) async throws {
        container.value = url
        device.iCloudSync?.refreshContainer()
        if url == nil {
            try await waitUntil {
                device.store.iCloudState == .unavailable(.containerUnavailable) && device.shared.isICloudFrozen
            }
        } else {
            try await waitUntil {
                device.store.iCloudState.isAvailable && (device.shared.isICloudRecoveredAwaitingReload || device.store.isICloudContainerAvailable)
            }
            if device.shared.isICloudRecoveredAwaitingReload {
                await device.shared.reloadFrozenICloudSessions()
            }
            try await waitUntil { device.store.isICloudContainerAvailable && device.store.stage(of: .iCloud) != .waiting }
        }
    }

    /// iCloud 用不了时在起始页上长按移除几条 iCloud 收藏（文件夹里的文稿、容器根目录的散稿、文件夹本身）：每移除一条就推上云端，
    /// 云端记录里没有了，别的条目和先后不动；iCloud 恢复以后按云端记录并一次，移除的都不回来。
    /// 原来容器不可用时不推，云端记录不变，恢复以后这几条又回到列表最前面。
    func testRemovingICloudFavoritesWhileICloudIsUnavailableReachesTheCloud() async throws {
        let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲", "笔记/乙.md": "乙", "散稿.md": "散稿"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["笔记/甲.md", "笔记/乙.md", "散稿.md", "笔记"], folders: ["笔记"])
        env.defaults.saveFavorites(["本地/草稿.md"])
        let (device, container) = try await makeConnectedSyncingDevice(env: env, kv: kv)
        XCTAssertEqual(
            device.shared.favorites,
            ["本地/草稿.md", "iCloud://笔记/甲.md", "iCloud://笔记/乙.md", "iCloud://散稿.md", "iCloud://笔记"]
        )

        // iCloud 用不了了：文件夹都不列了，iCloud 收藏留着、灰着，什么都没写
        try await reconnect(device, container, to: nil)
        XCTAssertEqual(device.store.iCloudState, .unavailable(.containerUnavailable))
        XCTAssertTrue(device.store.workspaces(in: .iCloud).isEmpty)
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud://笔记/乙.md"), .iCloudUnavailable)
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)

        // 长按「从个人收藏中移除」：一条一条写上去
        device.window.toggleFavorite("iCloud://笔记/乙.md")
        XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md", "散稿.md", "笔记"])
        device.window.toggleFavorite("iCloud://散稿.md")
        device.window.toggleFavorite("iCloud://笔记")
        XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md"])
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/甲.md"])

        // iCloud 恢复：移除的都不回来
        try await reconnect(device, container, to: env.container)
        XCTAssertTrue(device.store.isFile("iCloud://笔记/乙.md"))
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/甲.md"])
        XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md"])
    }

    /// iCloud 不可用的这段时间里别的设备改了云端（收藏了丙、取消了甲）：R1 起照样合并，本机跟着改，不等恢复。
    /// 这时取消收藏、再收藏本机的文稿不往云端写；移除乙只删乙这一条，别的设备收藏的丙、丁都在（丁已经进了本机的缓存、
    /// 通知还没处理，合并时照缓存里此刻的读）。恢复以后丁、丙还在（文件还没有，灰着），甲、乙都不在。
    func testChangesWhileICloudIsUnavailableKeepWhatOtherDevicesDidMeanwhile() async throws {
        let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲", "笔记/乙.md": "乙"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["笔记/甲.md", "笔记/乙.md"])
        env.defaults.saveFavorites(["本地/草稿.md"])
        let (device, container) = try await makeConnectedSyncingDevice(env: env, kv: kv)
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/甲.md", "iCloud://笔记/乙.md"])
        try await reconnect(device, container, to: nil)
        XCTAssertEqual(device.store.iCloudState, .unavailable(.containerUnavailable))

        // 别的设备收藏了丙、取消了甲
        kv.putFavorites(["笔记/丙.md"], newest: 2_000)
        kv.dropFavorites(["笔记/甲.md"])
        device.prefSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [])
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/丙.md", "iCloud://笔记/乙.md"], "不可用的时候也合并")
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)

        // 取消收藏、再收藏本机的文稿：同步记录里没有它，不写
        device.window.toggleFavorite("本地/草稿.md")
        device.window.toggleFavorite("本地/草稿.md")
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/丙.md", "iCloud://笔记/乙.md"])
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)

        // 别的设备又收藏了丁：已经进了本机的缓存，通知还没处理
        kv.putFavorites(["笔记/丁.md"], newest: 3_000)

        // 移除乙：只删乙
        device.window.toggleFavorite("iCloud://笔记/乙.md")
        XCTAssertEqual(kv.favoritePaths, ["笔记/丁.md", "笔记/丙.md"])
        XCTAssertEqual(kv.writtenDataKeys, [FavoriteSyncKey.key(forCanonicalPath: "笔记/乙.md")])
        device.prefSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [])
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/丁.md", "iCloud://笔记/丙.md"])

        try await reconnect(device, container, to: env.container)
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/丁.md", "iCloud://笔记/丙.md"])
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud://笔记/丙.md"), .missing)
        XCTAssertEqual(kv.favoritePaths, ["笔记/丁.md", "笔记/丙.md"])
    }

    /// iCloud 不可用时移除了乙又收藏回来（开着的标签页上还是乙的时候，例如有没存改动、和原件断开的那一篇，地址栏菜单里的
    /// 「添加到个人收藏」）：收藏回来也写上云端，收藏时间是现在、排在最前面；恢复以后乙还在。
    func testFavoritingAgainWhileICloudIsUnavailableReachesTheCloud() async throws {
        let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲", "笔记/乙.md": "乙"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["笔记/甲.md", "笔记/乙.md"])
        env.defaults.saveFavorites(["本地/草稿.md"])
        let (device, container) = try await makeConnectedSyncingDevice(env: env, kv: kv)
        try await reconnect(device, container, to: nil)
        XCTAssertEqual(device.store.iCloudState, .unavailable(.containerUnavailable))

        device.window.toggleFavorite("iCloud://笔记/乙.md")
        XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md"])
        device.window.toggleFavorite("iCloud://笔记/乙.md")
        XCTAssertEqual(device.shared.favorites, ["iCloud://笔记/乙.md", "本地/草稿.md", "iCloud://笔记/甲.md"])
        XCTAssertEqual(kv.favoritePaths, ["笔记/乙.md", "笔记/甲.md"])

        try await reconnect(device, container, to: env.container)
        XCTAssertEqual(device.shared.favorites, ["iCloud://笔记/乙.md", "本地/草稿.md", "iCloud://笔记/甲.md"])
        XCTAssertEqual(kv.favoritePaths, ["笔记/乙.md", "笔记/甲.md"])
    }

    /// 关掉「使用iCloud云盘」（只是不显示）、换 Apple 账号（清本机的 iCloud 收藏）都是本机的事，不往云端写；
    /// 这之后再取消收藏、收藏本机的文稿也不写，云端一直不变。收藏同步关着时，iCloud 不可用时移除 iCloud 收藏照旧不写。
    func testClearingOnDriveOffOrAccountChangeAndSyncOffStillWriteNothing() async throws {
        // 一、iCloud 不可用时关掉「使用iCloud云盘」
        do {
            let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲"])
            let kv = InMemoryCloudKVStore()
            kv.putFavorites(["笔记/甲.md"])
            env.defaults.saveFavorites(["本地/草稿.md"])
            let (device, container) = try await makeConnectedSyncingDevice(env: env, kv: kv)
            try await reconnect(device, container, to: nil)
            XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/甲.md"])

            let error = await device.window.shared.disableICloudDrive()
            XCTAssertNil(error)
            XCTAssertEqual(device.store.iCloudState, .disabledByUser)
            XCTAssertEqual(device.shared.favorites, ["本地/草稿.md"])
            device.window.toggleFavorite("本地/草稿.md")
            device.window.toggleFavorite("本地/草稿.md")
            XCTAssertTrue(kv.writtenDataKeys.isEmpty)
            XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md"])
        }

        // 二、换 Apple 账号，新账号的容器接不上（和同步服务里一样：先回调上层，再重新连接）；KVS 随后也报换号
        do {
            let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲"])
            let kv = InMemoryCloudKVStore()
            kv.putFavorites(["笔记/甲.md"])
            env.defaults.saveFavorites(["本地/草稿.md"])
            // R1b：换号要真的换了账号标识（同步和 iCloud 云盘读的是同一个），只来一个身份变化的回调不算换号
            let account = AccountBox(Data("甲账号".utf8))
            let (device, container) = try await makeConnectedSyncingDevice(env: env, kv: kv, identity: { account.value })
            XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/甲.md"])

            account.value = Data("乙账号".utf8)
            device.iCloudSync?.onIdentityDidChange?()
            container.value = nil
            device.iCloudSync?.refreshContainer()
            try await waitUntil { device.store.iCloudState == .unavailable(.containerUnavailable) && device.shared.isICloudFrozen }
            XCTAssertEqual(device.store.iCloudState, .unavailable(.containerUnavailable))
            XCTAssertEqual(device.shared.favorites, ["本地/草稿.md"])
            XCTAssertTrue(kv.writtenDataKeys.isEmpty)
            device.prefSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
            device.window.toggleFavorite("本地/草稿.md")
            device.window.toggleFavorite("本地/草稿.md")
            XCTAssertEqual(device.shared.favorites, ["本地/草稿.md"])
            XCTAssertTrue(kv.writtenDataKeys.isEmpty)
            XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md"])
        }

        // 三、收藏同步关着，iCloud 不可用时移除一条 iCloud 收藏
        do {
            let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲", "笔记/乙.md": "乙"])
            let kv = InMemoryCloudKVStore()
            kv.putFavorites(["笔记/甲.md", "笔记/乙.md"])
            env.defaults.saveFavorites(["本地/草稿.md"])
            let (device, container) = try await makeConnectedSyncingDevice(env: env, kv: kv)
            device.shared.syncsPreferencesWithICloud = false
            XCTAssertEqual(device.prefSync?.phase, .disabled)
            try await reconnect(device, container, to: nil)

            device.window.toggleFavorite("iCloud://笔记/乙.md")
            XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud://笔记/甲.md"])
            XCTAssertTrue(kv.writtenDataKeys.isEmpty)
            XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md", "笔记/乙.md"])
        }
    }
}

/// 盯着 iCloud 的状态，等到容器接好、文件索引还没跟上的那一小段（`WorkspaceStore.stage(of: .iCloud)` 还是「等着」），在这一小段里做一次 `action`。
@MainActor
private final class AwaitingICloudIndexProbe {
    private let store: WorkspaceStore
    private let action: () -> Void
    private(set) var didFire = false

    init(store: WorkspaceStore, action: @escaping () -> Void) {
        self.store = store
        self.action = action
        watch()
    }

    private func watch() {
        withObservationTracking {
            _ = store.iCloudState
        } onChange: { [weak self] in
            // 这里是在属性改之前调的；改完、改它的那段代码让出主线程以后再看
            Task { @MainActor in
                guard let self, !self.didFire else { return }
                if self.store.isICloudContainerAvailable, self.store.stage(of: .iCloud) == .waiting {
                    self.didFire = true
                    self.action()
                } else {
                    self.watch()
                }
            }
        }
    }
}

/// 照起始页的做法盯着几条收藏的显示状态：读的时候用到的被观察属性（文件索引、iCloud 的状态）一变，
/// 等改它的那段代码让出主线程就再读一遍，记下来。起始页就是在这些时候重新画的，哪一次读到灰的，那一刻界面上就闪了一下灰。
@MainActor
private final class FavoriteStatusWatcher {
    struct Sample: Equatable {
        let iCloudIsAvailable: Bool
        let statuses: [FavoriteStatus]
    }

    private let model: WindowModel
    private let paths: [WorkspacePath]
    private(set) var samples: [Sample] = []
    private var isFinished = false

    init(_ model: WindowModel, paths: [WorkspacePath]) {
        self.model = model
        self.paths = paths
        record()
        watch()
    }

    private func watch() {
        withObservationTracking {
            _ = model.store.isICloudContainerAvailable
            for path in paths {
                _ = model.favoriteStatus(of: path)
            }
        } onChange: { [weak self] in
            // 这里是在属性改之前调的，新的值要等这一段同步代码跑完才读得到
            Task { @MainActor in
                guard let self, !self.isFinished else { return }
                self.record()
                self.watch()
            }
        }
    }

    private func record() {
        samples.append(Sample(
            iCloudIsAvailable: model.store.isICloudContainerAvailable,
            statuses: paths.map { model.favoriteStatus(of: $0) }
        ))
    }

    /// 等排着队的那一次读完，再读最后一遍，不再盯着。
    func finish() async {
        for _ in 0..<3 { await Task.yield() }
        record()
        isFinished = true
    }
}

extension FavoriteKeepingTests {
    /// 审查 15（R1 改写）：容器接好、文件索引还没跟上的那一刻收藏一篇本机的文稿，不改云端的任何一条。
    /// 原来靠「索引没跟上不推」守住；R1 起合并只看规范路径，不等索引，本机工作区的收藏本来就不进同步记录。
    /// 启动时那次合并，本机多出来的写上云端，云端多出来的乙并进本机，什么都不删。
    func testReviewLocalFavoriteWhileAwaitingIndex() async throws {
        let env = try makeEnv(local: ["本地/手记.md": "手记"], cloud: ["云端/乙.md": "乙"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["云端/乙.md"])
        env.defaults.saveFavorites(["iCloud://云端/旧.md"])
        env.defaults.set(["iCloud://不在了.md"], forKey: Self.savedRecentKey)
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv)
        XCTAssertEqual(Set(kv.favoritePaths), ["云端/乙.md", "云端/旧.md"], "本机的写上去，云端的留着")
        var writesBeforeProbe = -1
        let probe = AwaitingICloudIndexProbe(store: device.store) {
            writesBeforeProbe = kv.writtenDataKeys.count
            device.window.toggleFavorite("本地/手记.md")
        }
        try await waitUntil { device.shared.recent.isEmpty }
        XCTAssertTrue(probe.didFire)
        XCTAssertTrue(device.shared.favorites.contains("本地/手记.md"))
        XCTAssertEqual(kv.writtenDataKeys.count, writesBeforeProbe, "只改本地收藏不能改动云端的记录")
        XCTAssertEqual(Set(kv.favoritePaths), ["云端/乙.md", "云端/旧.md"])
        XCTAssertTrue(device.shared.favorites.contains("iCloud://云端/乙.md"))
        XCTAssertTrue(device.shared.favorites.contains("iCloud://云端/旧.md"))
    }
}

extension FavoriteKeepingTests {
    /// 决定 12（R1 改写）：连接中取消收藏、新收藏，马上改云端对应的那一条（合并不等容器接上），别的条目不动；
    /// 别的设备这期间加的丙、乙照样并进来，取消的甲不回来。原来连接中只记下增删，连上以后再套到云端的整份记录上。
    func testReviewRemovalWhileConnecting() async throws {
        let env = try makeEnv(cloud: ["笔记/甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["笔记/甲.md"])
        let a: WorkspacePath = "iCloud://笔记/甲.md"
        env.defaults.saveFavorites([a], matching: kv)
        env.defaults.set(["iCloud://不在了.md"], forKey: Self.savedRecentKey)
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv, identity: { Data("甲账号".utf8) })
        XCTAssertEqual(device.store.stage(of: .iCloud), .waiting)
        XCTAssertTrue(device.shared.favorites.contains(a))
        device.window.toggleFavorite(a)
        XCTAssertFalse(device.shared.favorites.contains(a))
        device.window.toggleFavorite("iCloud://笔记/新.md")
        XCTAssertEqual(kv.favoritePaths, ["笔记/新.md"], "连接中也直接改云端对应的那一条")
        kv.putFavorites(["笔记/丙.md", "笔记/乙.md"], newest: 2_000)
        device.prefSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [])
        try await waitUntil { device.shared.recent.isEmpty }
        XCTAssertEqual(Set(kv.favoritePaths), ["笔记/新.md", "笔记/丙.md", "笔记/乙.md"])
        XCTAssertFalse(device.shared.favorites.contains(a))
        XCTAssertTrue(device.shared.favorites.contains("iCloud://笔记/新.md"))
        XCTAssertTrue(device.shared.favorites.contains("iCloud://笔记/丙.md"))
    }
}

extension FavoriteKeepingTests {
    /// 连接中的收藏改动不跨过换号（R1 改写）：换号以前的改动当时就合并进了旧账号；换号时本机清掉旧账号的 iCloud 收藏、
    /// 收藏基线跟着清，之后再合并按并集，新账号云端的一条不删，旧账号的收藏一条都不写进新账号。
    func testConnectingFavoriteEditsNeverCrossAccountChanges() async throws {
        let env = try makeEnv(cloud: ["甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["甲.md"])
        env.defaults.saveFavorites(["iCloud://甲.md"], matching: kv)
        let account = AccountBox(Data("甲账号".utf8))
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv, identity: { account.value })
        device.window.toggleFavorite("iCloud://甲.md")
        device.window.toggleFavorite("iCloud://旧账号.md")
        XCTAssertEqual(kv.favoritePaths, ["旧账号.md"], "换号以前的改动当时就合并进旧账号")

        // 换号：KVS 里换成新账号的数据
        kv.dictionaryStorage.removeAll()
        kv.putFavorites(["甲.md", "乙.md"])
        kv.writtenKeys.removeAll()
        account.value = Data("乙账号".utf8)
        device.iCloudSync?.onIdentityDidChange?()
        device.iCloudSync?.refreshContainer()
        try await waitUntil { device.store.isFile("iCloud://甲.md") && !device.shared.sessions.isBusy("iCloud://甲.md") }
        XCTAssertFalse(device.shared.favorites.contains("iCloud://旧账号.md"))
        device.prefSync?.pullFromCloud()
        XCTAssertEqual(Set(kv.favoritePaths), ["甲.md", "乙.md"])
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)
        XCTAssertFalse(device.shared.favorites.contains("iCloud://旧账号.md"))
    }
}

extension FavoriteKeepingTests {
    /// 决定 14（R1 改写）：是不是文件夹记在收藏条目里。能读到时按索引记下，丢失、重启、改名、被文件接替或主动移除时分别处理。
    func testRememberedFolderSurvivesMissingAndRelaunchButYieldsToFile() async throws {
        let env = try makeEnv(local: ["目录/归档/甲.md": "甲"])
        let path: WorkspacePath = "目录/归档"
        let url = env.localDocs.appending(path: path.inner)
        env.defaults.saveFavorites([path, "目录/从未见过"], folders: [path])
        var d = makeDevice(env: env)
        XCTAssertEqual(d.shared.favorites, [path, "目录/从未见过"])
        XCTAssertTrue(d.shared.isFavoriteFolder(path))
        XCTAssertFalse(d.shared.isFavoriteFolder("目录/从未见过"))
        try FileManager.default.removeItem(at: url)
        await d.store.rescanAllWorkspacesAsync()
        XCTAssertEqual(d.window.favoriteStatus(of: path), .missing)
        XCTAssertTrue(d.shared.isFavoriteFolder(path))
        d = makeDevice(env: env)
        XCTAssertEqual(d.shared.favorites, [path, "目录/从未见过"])
        XCTAssertTrue(d.shared.isFavoriteFolder(path))
        try Data("同名文件".utf8).write(to: url)
        await d.store.rescanAllWorkspacesAsync()
        XCTAssertTrue(d.store.isFile(path))
        XCTAssertFalse(d.shared.isFavoriteFolder(path))
        try FileManager.default.removeItem(at: url)
        await d.store.rescanAllWorkspacesAsync()
        XCTAssertFalse(d.shared.isFavoriteFolder(path))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        await d.store.rescanAllWorkspacesAsync()
        d.window.rename(path: path, to: "新名字")
        let renamed: WorkspacePath = "目录/新名字"
        try await waitUntil { d.shared.favorites.contains(renamed) }
        try FileManager.default.removeItem(at: env.localDocs.appending(path: renamed.inner))
        await d.store.rescanAllWorkspacesAsync()
        XCTAssertTrue(d.shared.isFavoriteFolder(renamed))
        d.window.toggleFavorite(renamed)
        d.window.toggleFavorite(renamed)
        XCTAssertFalse(d.shared.isFavoriteFolder(renamed))
    }

    /// 决定 14（R1 改写）：iCloud 收藏是不是文件夹跟着同步记录走，新设备连目录都还没有也显示文件夹图标。
    func testCloudFolderHintSurvivesDisconnection() async throws {
        let env = try makeEnv(cloud: ["笔记/甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        let (d, container) = try await makeConnectedSyncingDevice(env: env, kv: kv)
        let folder: WorkspacePath = "iCloud://笔记"
        d.window.toggleFavorite(folder)
        XCTAssertEqual(kv.favoriteRecords.map(\.path), ["笔记"])
        XCTAssertEqual(kv.favoriteRecords.map(\.isFolder), [true])
        try await reconnect(d, container, to: nil)
        XCTAssertEqual(d.window.favoriteStatus(of: folder), .iCloudUnavailable)
        XCTAssertTrue(d.shared.isFavoriteFolder(folder))

        // 新设备连目录都还没有
        let other = try makeEnv()
        kv.writtenKeys.removeAll()
        let d2 = makeDevice(env: other, kv: kv)
        XCTAssertEqual(d2.shared.favorites, [folder])
        XCTAssertTrue(d2.shared.isFavoriteFolder(folder))
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)
        // 第一台取消收藏：第二台收到以后跟着去掉，类型一起忘掉
        d.window.toggleFavorite(folder)
        XCTAssertEqual(kv.favoritePaths, [])
        d2.prefSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [])
        XCTAssertEqual(d2.shared.favorites, [])
        XCTAssertFalse(d2.shared.isFavoriteFolder(folder))
    }
}

extension FavoriteKeepingTests {
    /// 重连通知到了、工作区还没换成「连接中」时取消收藏（R1 改写）：马上合并，只删这一条，别的设备新加的留着、并进来。
    /// 原来要等这次连接落定才推。
    func testChangesAfterReconnectNotificationWaitForConfirmation() async throws {
        let env = try makeEnv(cloud: ["甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["甲.md"])
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv, identity: { Data("甲".utf8) })
        try await waitUntil { device.shared.favorites.contains("iCloud://甲.md") }
        kv.putFavorites(["新收藏.md"], newest: 2_000)
        // 连接通知到了，但主线程还没把工作区换成「连接中」。
        device.iCloudSync?.onStateChanged?(.loading)
        device.window.toggleFavorite("iCloud://甲.md")
        XCTAssertEqual(kv.favoritePaths, ["新收藏.md"])
        XCTAssertEqual(kv.writtenDataKeys, [FavoriteSyncKey.key(forCanonicalPath: "甲.md")])
        device.iCloudSync?.onStateChanged?(.available(documentsURL: env.containerDocs))
        try await waitUntil { device.store.stage(of: .iCloud) != .waiting && device.shared.favorites.contains("iCloud://新收藏.md") }
        XCTAssertEqual(kv.favoritePaths, ["新收藏.md"])
        XCTAssertFalse(device.shared.favorites.contains("iCloud://甲.md"))
    }

    /// 暂时读不到账号标识时照常合并（R1 改写）：同步对象只认 KVS 报的换号，不再按账号标识暂存改动。
    /// 原来连接中的改动要等标识读到、确认还是同一个账号以后才推。
    func testConnectingEditsWaitOutAnUnavailableAccountToken() async throws {
        let env = try makeEnv(cloud: ["甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        let token = Data("甲".utf8)
        kv.putFavorites(["甲.md", "乙.md"])
        env.defaults.saveFavorites(["iCloud://甲.md"], matching: kv)
        env.defaults.markAsSyncing(with: kv, account: token)
        final class Identity { var token: Data? }
        let identity = Identity()
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv, identity: { identity.token })
        device.window.toggleFavorite("iCloud://甲.md")
        XCTAssertEqual(kv.favoritePaths, ["乙.md"])
        try await waitUntil { device.store.isFile("iCloud://甲.md") }
        XCTAssertFalse(device.shared.favorites.contains("iCloud://甲.md"))
        XCTAssertTrue(device.shared.favorites.contains("iCloud://乙.md"))
        identity.token = token
        device.iCloudSync?.refreshContainer()
        device.prefSync?.pullFromCloud()
        XCTAssertEqual(kv.favoritePaths, ["乙.md"])
    }
}

/// 测试里会变的 Apple 账号标识（同步和 iCloud 云盘读的是同一个）。
final class AccountBox {
    var value: Data?
    init(_ value: Data?) { self.value = value }
}

extension FavoriteKeepingTests {
    func testR6AuditCaseRenamePreservesCloudFavorites() async throws {
        let env = try makeEnv(cloud: ["笔记/a.md": "测试"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["笔记/a.md"])
        let d = makeDevice(env: env, kv: kv)
        let old: WorkspacePath = "iCloud://笔记/a.md"
        XCTAssertEqual(d.shared.favorites, [old])
        let new = try await d.shared.sessions.withClosedDocuments(at: [old]) {
            try await d.store.rename(path: old, to: "A.md")
        }
        XCTAssertEqual(new, "iCloud://笔记/A.md")
        XCTAssertTrue(d.store.isFile(new))
        d.shared.publishInternalRewrites([old: new])
        XCTAssertEqual(d.shared.favorites, [new])
        XCTAssertEqual(kv.favoritePaths.map { $0.lowercased() }, ["笔记/a.md"])
    }
}

extension FavoriteKeepingTests {
    func testCloudFolderCaseRenamePreservesChildAndKeys() async throws {
        let env = try makeEnv(cloud: ["笔记/sub/a.md": "测试"])
        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["笔记/sub", "笔记/sub/a.md"], folders: ["笔记/sub"])
        let d = makeDevice(env: env, kv: kv)
        let old: WorkspacePath = "iCloud://笔记/sub"
        func stored() -> FavoriteEntryStorage.Loaded {
            FavoriteEntryStorage.decode(env.defaults.data(forKey: "mdmde_favoriteEntries_v2"))
        }
        guard case .entries(var expected) = stored(), expected.count == 2 else {
            return XCTFail("改名前应有两条收藏")
        }
        expected[0].location = .iCloud("笔记/SUB")
        expected[1].location = .iCloud("笔记/SUB/a.md")
        let new = try await d.shared.sessions.withClosedDocuments(at: [old]) {
            try await d.store.rename(path: old, to: "SUB")
        }
        d.shared.publishInternalRewrites([old: new])
        XCTAssertEqual(stored(), .entries(expected))
        XCTAssertEqual(Set(kv.favoritePaths.map { $0.lowercased() }), ["笔记/sub", "笔记/sub/a.md"])
        XCTAssertEqual(Set(makeDevice(env: env).shared.favorites), [new, new.appending("a.md")])
    }
}

extension FavoriteKeepingTests {
    /// 名字里有冒号的：收得进、列得出、推得上云端，读回来认得，不误报空间已满，也不反复重写；别的设备取消了跟着去掉。
    /// 本机叫「iCloud:笔记」的文件夹里那一篇只记在本机，不和 iCloud 里「笔记」的混。
    func testColonNamesSyncOnceAndStaySettled() async throws {
        let env = try makeEnv(local: ["iCloud:笔记/12:30.md": "本机"], cloud: ["笔记/12:30.md": "云端"])
        let lookalike = WorkspacePath(.local, ["iCloud:笔记", "12:30.md"]), cloud: WorkspacePath = "iCloud://笔记/12:30.md"
        let kv = InMemoryCloudKVStore(), device = makeDevice(env: env, kv: kv)
        device.window.toggleFavorite(lookalike)
        device.window.toggleFavorite(cloud)
        XCTAssertEqual(device.window.favorites, [cloud, lookalike])
        XCTAssertEqual(kv.favoritePaths, ["笔记/12:30.md"])
        let writes = kv.writtenDataKeys
        device.prefSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [])
        let again = makeDevice(env: env, kv: kv)
        XCTAssertEqual(kv.writtenDataKeys, writes, "已经对上了，没有要再写的")
        XCTAssertNil(device.shared.currentNotice)
        XCTAssertNil(again.shared.currentNotice)
        XCTAssertEqual(again.window.favorites, [cloud, lookalike])
        XCTAssertEqual(again.window.favorites.map(again.window.favoriteStatus), [.available, .available])

        kv.dropFavorites(["笔记/12:30.md"])
        again.prefSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [])
        XCTAssertEqual(again.window.favorites, [lookalike])
        again.window.toggleFavorite(lookalike)
        XCTAssertEqual(again.window.favorites, [])
    }

    /// 从 0.6.2 升级，存着的是没写在哪一处的旧写法，都不认（作者定）：标签页是一张起始页，最近打开清空，展开的回到默认。
    /// 收藏里本机的去掉，iCloud 的一条不少：不算读坏、不提示、不往云端写，更不能当成在本机取消了去删云端的。原来的数据都留着。
    func testRecordsFromBeforePathsHadAPrefix() async throws {
        let env = try makeEnv(local: ["笔记/甲.md": "甲"], cloud: ["笔记/甲.md": "甲", "笔记/乙.md": "乙"])
        let kv = InMemoryCloudKVStore(), kept: [WorkspacePath] = ["iCloud://笔记/甲.md", "iCloud://笔记/乙.md"]
        kv.putFavorites(["笔记/甲.md", "笔记/乙.md"])
        env.defaults.saveFavorites(kept, matching: kv)
        env.defaults.markAsSyncing(with: kv)
        var entries = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(env.defaults.data(forKey: "mdmde_favoriteEntries_v2"))) as? [Any])
        for path in ["笔记/甲.md", "External:资料"] { entries.append(["kind": "workspace", "path": path, "folder": false, "addedAt": 5]) }
        let favorites = try JSONSerialization.data(withJSONObject: entries)
        let tabs = Data(#"""
        {"tabs":[{"historyEntries":[{"display":"edit","page":{"document":{"_0":"笔记/甲.md"}}}],"historyIndex":0,"id":"11111111-2222-3333-4444-555555555555","pathForwardStack":[]}],"selectedID":"11111111-2222-3333-4444-555555555555","recentlyClosed":[]}
        """#.utf8)
        env.defaults.set(favorites, forKey: "mdmde_favoriteEntries_v2")
        env.defaults.set(tabs, forKey: "mdmde_openTabs_v1")
        let earlier: [String: Any] = [
            "mdmde_recentDocuments_v1": ["笔记/甲.md", "iCloud:笔记/甲.md"], "mdmde_expandedFolders_v1": ["笔记", "iCloud:笔记"],
            "mdmde_viewportSnapshots_v1": Data(#"{"笔记/甲.md":{"caretOffset":2,"topLine":42}}"#.utf8), "mdmde_documentLineNumbers_v1": ["笔记/甲.md": true],
        ]
        for (key, value) in earlier { env.defaults.set(value, forKey: key) }

        for round in ["头一次打开", "再打开"] {
            let device = makeDevice(env: env, kv: kv), window = WindowModel(shared: device.shared, isPrimaryWindow: true)
            XCTAssertEqual(window.tabs.map(\.currentPage), [.startPage], round)
            XCTAssertNil(window.toastMessage, round)
            XCTAssertEqual(device.shared.recent, ["斟酌笔记/欢迎使用斟酌.md"], "\(round)：和刚装好的一样")
            XCTAssertEqual(device.shared.expanded, ["斟酌笔记"], round)
            XCTAssertNil(device.shared.sessions.showsLineNumbers(for: "笔记/甲.md"), round)
            XCTAssertEqual(device.shared.favorites, kept, round)
            device.prefSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [])
            XCTAssertEqual(device.prefSync?.isActive, true, round)
            XCTAssertNil(device.shared.preferencesSyncPrompt, round)
            XCTAssertNil(device.shared.currentNotice, round)
            XCTAssertEqual(device.shared.favorites, kept, round)
            XCTAssertTrue(kv.writtenDataKeys.isEmpty, round)
            XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md", "笔记/乙.md"], round)
            XCTAssertEqual(env.defaults.array(forKey: "mdmde_unreadableFavoriteEntries_v1") as? [Data], [favorites], "\(round)：另存一份，不重复")
            XCTAssertEqual(env.defaults.data(forKey: "mdmde_openTabs_v1"), tabs, round)
            // 用过一阵，各样都重新存过，旧的照样原样留着
            let other = WindowModel(shared: device.shared, isPrimaryWindow: false)
            other.openFile("笔记/甲.md")
            let session = try XCTUnwrap(other.documentSession(for: "笔记/甲.md"))
            XCTAssertNil(session.pendingSnapshot, "\(round)：看到哪儿从头来")
            await session.waitForOpening()
            device.shared.sessions.setShowsLineNumbers(false, for: session)
            device.shared.setExpanded("笔记", true)
            device.shared.sessions.snapshotAllAndPersist()
            for (key, value) in earlier { XCTAssertEqual(env.defaults.object(forKey: key) as? NSObject, value as? NSObject, "\(round)：\(key)") }
            device.shared.sessions.forgetRecords { $0 == "笔记/甲.md" }
            device.shared.setExpanded("笔记", false)
            device.shared.recent = ["斟酌笔记/欢迎使用斟酌.md"]
        }
    }
}
