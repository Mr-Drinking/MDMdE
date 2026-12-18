// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import Observation
import XCTest
@testable import MDMdE

/// 个人收藏什么时候去掉，找不到的怎么显示（修复重构计划 3E-6 第 4 件）。
///
/// 收藏只在用户明确的操作里去掉：取消收藏，在 App 里删掉，关 iCloud 云盘、换账号时清本机列表里的 iCloud 收藏（不推上云端）；
/// 在 App 里改名、移动跟着改。目标找不到（在别处删了、还没同步下来、iCloud 用不了）的留着，起始页上显示成灰色，点了轻提示。
/// 改之前找不到目标的收藏在 iCloud 状态落定、重开 App 时被清掉，云端记录里有、本机还没有文件的不进列表，推云端时另外带上。
/// iCloud 用不了时移除 iCloud 收藏也推上云端，只推这一次的改动（3E-6 补，最后一节）。
///
/// 测试里没有元数据查询，「初扫完成」走不到；合并和推送里也已经没有时间、初扫完成与否这样的输入（包里的 `ICloudFavoriteKeepingTests`）。
@MainActor
final class FavoriteKeepingTests: XCTestCase {

    private typealias Env = (root: URL, localDocs: URL, container: URL, containerDocs: URL, defaults: UserDefaults)

    private static let savedFavoritesKey = "mdmde_favorites_v1"
    private static let savedRecentKey = "mdmde_recentDocuments_v1"
    private static let cloudFavoritesKey = CloudPreferencesSync.iCloudFavoritesKey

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
        let suite = "mdmde.favorites.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let localDocs = root.appending(path: "LocalDocuments", directoryHint: .isDirectory)
        let container = root.appending(path: "Container", directoryHint: .isDirectory)
        let containerDocs = container.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: localDocs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: containerDocs, withIntermediateDirectories: true)
        for (path, text) in local { try write(text, to: path, in: localDocs) }
        for (path, text) in cloud { try write(text, to: path, in: containerDocs) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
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
    /// - `kv` 给了就开着「同步设置与个人收藏」（按一直在同步处理）。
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
            env.defaults.set(true, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
            prefSync = CloudPreferencesSync(cloudStore: kv, defaults: env.defaults, deviceFamily: .phone, accountIdentity: identity)
        }
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: iCloudSync, preferencesSync: prefSync)
        let window = WindowModel(shared: shared, isPrimaryWindow: false)
        return Device(store: store, iCloudSync: iCloudSync, prefSync: prefSync, shared: shared, window: window)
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

    /// 点起始页上的这一条，返回轻提示（没有提示为 nil）。
    private func tapFavorite(_ path: String, in window: WindowModel) -> String? {
        window.toastMessage = nil
        window.openFavorite(path, usesSidebar: true)
        return window.toastMessage
    }

    // MARK: - 找不到目标的收藏

    /// 本机工作区里的收藏，目标在「文件」App 里被删掉：重新扫描、iCloud 状态落定、重开 App 以后都还在，
    /// 起始页上灰着，点了提示找不到、不动当前页；长按移除才去掉。启动时目标就已经不在的也留着。
    func testMissingLocalFavoritesStayThroughICloudResolutionAndRelaunch() async throws {
        let env = try makeEnv(local: ["本地/甲.md": "甲", "本地/乙.md": "乙", "本地/子/丙.md": "丙"])
        let saved = ["本地/甲.md", "本地/乙.md", "本地/子", "本地/早就没了.md"]
        env.defaults.set(saved, forKey: Self.savedFavoritesKey)
        // 「最近项目」照旧会清：拿它看 iCloud 状态落定以后那一步跑完了没有
        env.defaults.set(["iCloud:笔记/旧.md", "本地/乙.md", "本地/甲.md"], forKey: Self.savedRecentKey)
        let container = ContainerBox(nil)
        let device = makeDevice(env: env, container: container)
        XCTAssertEqual(device.shared.favorites, saved, "启动时目标已经不在的也留着")

        // 第一次落定：容器接不上
        try await waitUntil { !device.shared.recent.contains("iCloud:笔记/旧.md") }
        XCTAssertEqual(device.store.iCloudState, .unavailable(.containerUnavailable))

        // 在「文件」App 里删掉乙，重新扫描
        try FileManager.default.removeItem(at: env.localDocs.appending(path: "本地/乙.md"))
        await device.shared.rescanAndCheckExternalModifications()
        XCTAssertFalse(device.store.isFile("本地/乙.md"))
        XCTAssertEqual(device.shared.favorites, saved)
        XCTAssertEqual(device.shared.recent, ["本地/乙.md", "本地/甲.md"])

        // 又落定一次（容器接上了）：「最近项目」清掉乙，收藏不清
        container.value = env.container
        device.iCloudSync?.refreshContainer()
        try await waitUntil { !device.shared.recent.contains("本地/乙.md") }
        XCTAssertTrue(device.store.isICloudContainerAvailable)
        XCTAssertEqual(device.shared.favorites, saved)
        XCTAssertEqual(device.window.favoriteStatus(of: "本地/甲.md"), .available)
        XCTAssertEqual(device.window.favoriteStatus(of: "本地/子"), .available)
        XCTAssertEqual(device.window.favoriteStatus(of: "本地/乙.md"), .missing)
        XCTAssertEqual(device.window.favoriteStatus(of: "本地/早就没了.md"), .missing)

        // 点灰着的：提示找不到，不开标签页
        XCTAssertEqual(tapFavorite("本地/乙.md", in: device.window), "找不到“乙.md”。它可能已被移动或删除。")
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
        XCTAssertEqual(relaunched.window.favoriteStatus(of: "本地/乙.md"), .missing)

        // 长按「从个人收藏中移除」
        relaunched.window.toggleFavorite("本地/乙.md")
        XCTAssertEqual(relaunched.shared.favorites, ["本地/甲.md", "本地/子", "本地/早就没了.md"])
    }

    /// iCloud 还在连接时 iCloud 收藏照常显示，点了提示正在连接；iCloud 用不了（不是连接中）时留着、灰着，
    /// 点了提示 iCloud 用不了；恢复以后找得到的变回正常，找不到的灰着、提示找不到。同步没开。
    func testICloudFavoritesStayWhileICloudIsUnavailable() async throws {
        let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲"])
        let saved = ["iCloud:笔记/甲.md", "iCloud:笔记/乙.md", "本地/草稿.md"]
        env.defaults.set(saved, forKey: Self.savedFavoritesKey)
        env.defaults.set(["iCloud:笔记/甲.md"], forKey: Self.savedRecentKey)
        let container = ContainerBox(nil)
        let device = makeDevice(env: env, container: container)
        XCTAssertEqual(device.shared.favorites, saved, "连接中一条不删")
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud:笔记/甲.md"), .connectingICloud)
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud:笔记/乙.md"), .connectingICloud)
        XCTAssertEqual(device.window.favoriteStatus(of: "本地/草稿.md"), .available)
        XCTAssertEqual(tapFavorite("iCloud:笔记/甲.md", in: device.window), "正在连接iCloud，请稍候…")

        try await waitUntil { !device.shared.recent.contains("iCloud:笔记/甲.md") }
        XCTAssertEqual(device.store.iCloudState, .unavailable(.containerUnavailable))
        XCTAssertEqual(device.shared.favorites, saved)
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud:笔记/甲.md"), .iCloudUnavailable)
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud:笔记/乙.md"), .iCloudUnavailable)
        XCTAssertEqual(device.window.favoriteStatus(of: "本地/草稿.md"), .available)
        XCTAssertEqual(tapFavorite("iCloud:笔记/甲.md", in: device.window), "iCloud不可用，无法打开“甲.md”。")
        XCTAssertEqual(device.window.currentPage, .startPage)

        container.value = env.container
        device.iCloudSync?.refreshContainer()
        try await waitUntil { device.store.isFile("iCloud:笔记/甲.md") }
        XCTAssertEqual(device.shared.favorites, saved)
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud:笔记/甲.md"), .available)
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud:笔记/乙.md"), .missing)
        XCTAssertEqual(
            tapFavorite("iCloud:笔记/乙.md", in: device.window),
            "找不到“乙.md”。它可能尚未从iCloud同步，或已被删除。"
        )
        XCTAssertEqual(device.window.currentPage, .startPage)
        XCTAssertNil(tapFavorite("iCloud:笔记/甲.md", in: device.window))
        XCTAssertEqual(device.window.currentDocument, "iCloud:笔记/甲.md")
    }

    /// 冷启动时 iCloud 还在连接；容器接好以后、文件索引跟上之前还有一小段（`updateICloudState` 先换状态、再等扫描）。
    /// 这两段里 iCloud 收藏都照常显示，不先闪一下灰。像起始页那样盯着状态，每次变了都记下来。
    func testICloudFavoritesDoNotFlashGrayWhileICloudConnects() async throws {
        let env = try makeEnv(cloud: ["笔记/甲.md": "甲"])
        let paths = ["iCloud:笔记/甲.md", "iCloud:笔记"]
        env.defaults.set(paths, forKey: Self.savedFavoritesKey)
        let device = makeDevice(env: env, container: ContainerBox(env.container))
        let watcher = FavoriteStatusWatcher(device.window, paths: paths)

        try await waitUntil { device.store.isFile("iCloud:笔记/甲.md") }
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
        kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/甲.md", "笔记/乙.md"]
        var device = makeDevice(env: env, kv: kv)
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "iCloud:笔记/乙.md"])

        try FileManager.default.removeItem(at: env.containerDocs.appending(path: "笔记/乙.md"))
        await device.shared.rescanAndCheckExternalModifications()
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "iCloud:笔记/乙.md"])
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud:笔记/乙.md"), .missing)

        // 重开 App
        device = makeDevice(env: env, kv: kv)
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "iCloud:笔记/乙.md"])
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud:笔记/乙.md"), .missing)
        XCTAssertTrue(kv.writtenKeys.isEmpty)

        // 在这台设备上收藏一篇本机的：推上去的云端记录里仍有乙
        device.window.toggleFavorite("本地/草稿.md")
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud:笔记/甲.md", "iCloud:笔记/乙.md"])
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/甲.md", "笔记/乙.md"])

        // 长按移除灰着的乙：去掉，推上云端
        device.window.toggleFavorite("iCloud:笔记/乙.md")
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud:笔记/甲.md"])
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/甲.md"])
    }

    /// 云端记录里的写法和文件到了以后的大小写不一样（「Readme.md」和「README.md」）：文件到之前按云端的写法进列表、灰着；
    /// 到了以后再并一次，换成本机的写法、变回正常（不会一直灰着），不往云端写。
    func testCloudFavoriteArrivingWithDifferentCaseIsReconverted() async throws {
        let env = try makeEnv(cloud: ["笔记/甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/Readme.md"]
        let device = makeDevice(env: env, kv: kv)
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/Readme.md"])
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud:笔记/Readme.md"), .missing)

        try write("说明", to: "笔记/README.md", in: env.containerDocs)
        await device.shared.rescanAndCheckExternalModifications()
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/README.md"])
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud:笔记/README.md"), .available)
        XCTAssertTrue(kv.writtenKeys.isEmpty)
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/Readme.md"])
    }

    /// 容器刚接好、文件索引还没跟上的那一小段里收到云端的收藏记录：不并（这时按索引找不到本机的写法，会把已经换成本机写法的
    /// 那一条换回云端的写法、挪到最前面），等索引跟上以后再并；本机列表不变。
    func testCloudRecordArrivingBeforeTheICloudIndexIsNotMergedYet() async throws {
        let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/README.md": "说明"])
        let kv = InMemoryCloudKVStore()
        kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/Readme.md"]
        // 上一次运行时文件已经到了，换成了本机的写法
        let saved = ["本地/草稿.md", "iCloud:笔记/README.md"]
        env.defaults.set(saved, forKey: Self.savedFavoritesKey)
        // 「最近项目」照旧会清：拿它看容器接好以后的那一步跑完了没有
        env.defaults.set(["iCloud:笔记/不在了.md"], forKey: Self.savedRecentKey)
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv)
        let prefSync = try XCTUnwrap(device.prefSync)
        XCTAssertEqual(device.shared.favorites, saved)

        // 容器一接好、索引还没跟上时，别的设备改了云端记录，通知正好这时到
        let probe = AwaitingICloudIndexProbe(store: device.store) {
            prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [Self.cloudFavoritesKey])
        }

        try await waitUntil { device.shared.recent.isEmpty }
        XCTAssertTrue(probe.didFire, "通知要在容器接好、索引还没跟上的那一小段里到（不然这条用例什么也没测）")
        XCTAssertTrue(device.store.isFile("iCloud:笔记/README.md"))
        XCTAssertEqual(device.shared.favorites, saved)
        XCTAssertTrue(kv.writtenKeys.isEmpty)
    }

    // MARK: - 用户明确的操作

    /// 在 App 里取消收藏、改名、删掉：照旧跟着去掉或改掉，推上云端。
    func testUnfavoriteRenameAndDeleteInAppUpdateTheCloudRecord() async throws {
        let env = try makeEnv(cloud: ["笔记/甲.md": "甲", "笔记/乙.md": "乙", "笔记/丙.md": "丙"])
        let kv = InMemoryCloudKVStore()
        kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/甲.md", "笔记/乙.md", "笔记/丙.md"]
        let device = makeDevice(env: env, kv: kv)
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "iCloud:笔记/乙.md", "iCloud:笔记/丙.md"])

        device.window.toggleFavorite("iCloud:笔记/乙.md")
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "iCloud:笔记/丙.md"])
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/甲.md", "笔记/丙.md"])

        device.window.rename(path: "iCloud:笔记/甲.md", to: "甲改.md")
        try await waitUntil { device.shared.favorites.contains("iCloud:笔记/甲改.md") }
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲改.md", "iCloud:笔记/丙.md"])
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/甲改.md", "笔记/丙.md"])

        device.window.confirmDelete(PendingDeleteRequest(paths: ["iCloud:笔记/丙.md"], isPermanentFallback: false))
        try await waitUntil { !device.shared.favorites.contains("iCloud:笔记/丙.md") }
        XCTAssertFalse(device.store.isFile("iCloud:笔记/丙.md"))
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲改.md"])
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/甲改.md"])
    }

    /// 关掉「使用iCloud云盘」：只清本机列表里的 iCloud 收藏，不推；关着的时候云端记录变了也不并进来。
    /// 再打开时按云端记录并回来，这台设备上没有文件的那一条也进列表、灰着。
    func testTurningICloudDriveOffClearsLocalCloudFavoritesWithoutPushing() async throws {
        let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/甲.md"]
        env.defaults.set(["本地/草稿.md"], forKey: Self.savedFavoritesKey)
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv)
        try await waitUntil { device.shared.favorites.contains("iCloud:笔记/甲.md") }
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "本地/草稿.md"])

        let error = await device.window.disableICloudDrive()
        XCTAssertNil(error)
        XCTAssertEqual(device.store.iCloudState, .disabledByUser)
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md"])
        XCTAssertTrue(kv.writtenKeys.isEmpty)
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/甲.md"])

        // 别的设备又收藏了一篇（这台设备上没有这个文件）
        kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/甲.md", "笔记/新.md"]
        device.prefSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [Self.cloudFavoritesKey])
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md"])

        device.shared.enableICloudDrive()
        try await waitUntil { device.shared.favorites.contains("iCloud:笔记/甲.md") }
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "iCloud:笔记/新.md", "本地/草稿.md"])
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud:笔记/新.md"), .missing)
        XCTAssertTrue(kv.writtenKeys.isEmpty)
    }

    // MARK: - iCloud 用不了时移除（修复重构计划 3E-6 补，作者 2026-12-17 定）
    //
    // iCloud 用不了（容器接不上，映射表是空的）时 iCloud 收藏留着、灰着（第 4 件）。在这台设备上移除一条，原来推不上云端
    // （容器不可用时不推），开着「同步设置与个人收藏」的话 iCloud 恢复以后按云端记录又回来，要再移除一次。现在这时也推，
    // 只把这一次的改动套到云端此刻的记录上：用不了的时候本机列表不和云端记录并，整份推上去会盖掉别的设备这期间的改动。
    // 关 iCloud 云盘、换账号时清本机列表照旧不推，收藏同步关着时照旧不推。

    private static let missingLocalRecent = "本地/不在了.md"

    /// 一台开着「使用iCloud云盘」和「同步设置与个人收藏」的设备，等容器接好、按云端记录并过一次再返回。
    /// 「最近项目」里放一条不存在的 iCloud 路径，连接中留着，接好以后的处理清掉它，清掉了就是并过了（同一段同步代码里）。
    private func makeConnectedSyncingDevice(env: Env, kv: InMemoryCloudKVStore) async throws -> (Device, ContainerBox) {
        env.defaults.set(["iCloud:不在了.md"], forKey: Self.savedRecentKey)
        let container = ContainerBox(env.container)
        let device = makeDevice(env: env, container: container, kv: kv)
        try await waitUntil { device.shared.recent.isEmpty }
        XCTAssertTrue(device.store.isICloudContainerAvailable)
        return (device, container)
    }

    /// 做 `trigger`（换掉容器解析的结果再重新连接、换账号），等它引起的那一轮 iCloud 状态处理做完：「最近项目」里先放一条
    /// 不存在的本机路径，状态落定以后的处理会清掉它（`pruneStalePathsAfterICloudResolution`；换账号清的是 iCloud 那几条，清不到它），
    /// 容器接好时并云端记录紧跟在它后面、在同一段同步代码里。
    private func settle(_ device: Device, _ trigger: () -> Void) async throws {
        device.shared.recent = [Self.missingLocalRecent]
        trigger()
        try await waitUntil { device.shared.recent.isEmpty }
    }

    private func reconnect(_ device: Device, _ container: ContainerBox, to url: URL?) async throws {
        try await settle(device) {
            container.value = url
            device.iCloudSync?.refreshContainer()
        }
    }

    /// iCloud 用不了时在起始页上长按移除几条 iCloud 收藏（文件夹里的文稿、容器根目录的散稿、文件夹本身）：每移除一条就推上云端，
    /// 云端记录里没有了，别的条目和先后不动；iCloud 恢复以后按云端记录并一次，移除的都不回来。
    /// 原来容器不可用时不推，云端记录不变，恢复以后这几条又回到列表最前面。
    func testRemovingICloudFavoritesWhileICloudIsUnavailableReachesTheCloud() async throws {
        let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲", "笔记/乙.md": "乙", "散稿.md": "散稿"])
        let kv = InMemoryCloudKVStore()
        kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/甲.md", "笔记/乙.md", "散稿.md", "笔记"]
        env.defaults.set(["本地/草稿.md"], forKey: Self.savedFavoritesKey)
        let (device, container) = try await makeConnectedSyncingDevice(env: env, kv: kv)
        XCTAssertEqual(
            device.shared.favorites,
            ["iCloud:笔记/甲.md", "iCloud:笔记/乙.md", "iCloud:散稿.md", "iCloud:笔记", "本地/草稿.md"]
        )

        // iCloud 用不了了：映射表空了，iCloud 收藏留着、灰着，什么都没写
        try await reconnect(device, container, to: nil)
        XCTAssertEqual(device.store.iCloudState, .unavailable(.containerUnavailable))
        XCTAssertTrue(device.store.iCloudRootMappings().isEmpty)
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud:笔记/乙.md"), .iCloudUnavailable)
        XCTAssertTrue(kv.writtenKeys.isEmpty)

        // 长按「从个人收藏中移除」：一条一条推上去
        device.window.toggleFavorite("iCloud:笔记/乙.md")
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/甲.md", "散稿.md", "笔记"])
        device.window.toggleFavorite("iCloud:散稿.md")
        device.window.toggleFavorite("iCloud:笔记")
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/甲.md"])
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "本地/草稿.md"])

        // iCloud 恢复：按云端记录并一次，移除的都不回来
        try await reconnect(device, container, to: env.container)
        XCTAssertTrue(device.store.isFile("iCloud:笔记/乙.md"))
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "本地/草稿.md"])
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/甲.md"])
    }

    /// iCloud 用不了的这段时间里别的设备改了云端记录（收藏了丙、取消了甲），这台设备的列表没有跟着并（用不了的时候不并）。
    /// 这时取消收藏、再收藏本机的文稿不往云端写；移除乙只把乙从云端此刻的记录里去掉，别的设备收藏的丙、丁还在
    /// （丁已经进了本机的缓存、通知还没处理，也照缓存里此刻的记录算），取消的甲不回来；再移除别的设备已经取消了的甲，
    /// 云端记录不用改、不写。恢复以后按云端记录并：丁、丙进来（文件还没有，灰着），甲、乙都不在。
    func testChangesWhileICloudIsUnavailableKeepWhatOtherDevicesDidMeanwhile() async throws {
        let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲", "笔记/乙.md": "乙"])
        let kv = InMemoryCloudKVStore()
        kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/甲.md", "笔记/乙.md"]
        env.defaults.set(["本地/草稿.md"], forKey: Self.savedFavoritesKey)
        let (device, container) = try await makeConnectedSyncingDevice(env: env, kv: kv)
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "iCloud:笔记/乙.md", "本地/草稿.md"])
        try await reconnect(device, container, to: nil)
        XCTAssertEqual(device.store.iCloudState, .unavailable(.containerUnavailable))

        // 别的设备收藏了丙、取消了甲
        kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/丙.md", "笔记/乙.md"]
        device.prefSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [Self.cloudFavoritesKey])
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "iCloud:笔记/乙.md", "本地/草稿.md"], "用不了的时候不并")

        // 取消收藏、再收藏本机的文稿：云端记录里没有它，不写
        device.window.toggleFavorite("本地/草稿.md")
        device.window.toggleFavorite("本地/草稿.md")
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md", "iCloud:笔记/甲.md", "iCloud:笔记/乙.md"])
        XCTAssertTrue(kv.writtenKeys.isEmpty)

        // 别的设备又收藏了丁：已经进了本机的缓存，通知还没处理
        kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/丁.md", "笔记/丙.md", "笔记/乙.md"]

        // 移除乙：只去掉乙
        device.window.toggleFavorite("iCloud:笔记/乙.md")
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/丁.md", "笔记/丙.md"])
        device.prefSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [Self.cloudFavoritesKey])
        // 移除甲：云端记录里已经没有它了，不写
        let writes = kv.writtenKeys.count
        device.window.toggleFavorite("iCloud:笔记/甲.md")
        XCTAssertEqual(kv.writtenKeys.count, writes)
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/丁.md", "笔记/丙.md"])
        XCTAssertEqual(device.shared.favorites, ["本地/草稿.md"])

        try await reconnect(device, container, to: env.container)
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/丁.md", "iCloud:笔记/丙.md", "本地/草稿.md"])
        XCTAssertEqual(device.window.favoriteStatus(of: "iCloud:笔记/丙.md"), .missing)
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/丁.md", "笔记/丙.md"])
    }

    /// iCloud 用不了时移除了乙又收藏回来（开着的标签页上还是乙的时候，例如有没存改动、和原件断开的那一篇，地址栏菜单里的
    /// 「添加到个人收藏」）：收藏回来也推上云端，插在云端记录最前面；恢复以后乙还在。原来两次都不推，云端记录一直没变。
    func testFavoritingAgainWhileICloudIsUnavailableReachesTheCloud() async throws {
        let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲", "笔记/乙.md": "乙"])
        let kv = InMemoryCloudKVStore()
        kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/甲.md", "笔记/乙.md"]
        env.defaults.set(["本地/草稿.md"], forKey: Self.savedFavoritesKey)
        let (device, container) = try await makeConnectedSyncingDevice(env: env, kv: kv)
        try await reconnect(device, container, to: nil)
        XCTAssertEqual(device.store.iCloudState, .unavailable(.containerUnavailable))

        device.window.toggleFavorite("iCloud:笔记/乙.md")
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/甲.md"])
        device.window.toggleFavorite("iCloud:笔记/乙.md")
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/乙.md", "iCloud:笔记/甲.md", "本地/草稿.md"])
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/乙.md", "笔记/甲.md"])

        try await reconnect(device, container, to: env.container)
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/乙.md", "iCloud:笔记/甲.md", "本地/草稿.md"])
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/乙.md", "笔记/甲.md"])
    }

    /// 关掉「使用iCloud云盘」、换 Apple 账号时清本机列表里的 iCloud 收藏是本机的清理，不是用户移除：照旧不推。
    /// 这之后 iCloud 用不了（关着，新账号的容器接不上），再取消收藏、收藏本机的文稿也不往云端写，云端记录一直不变。
    /// 收藏同步关着时，iCloud 用不了时移除 iCloud 收藏照旧不推。钉的是原来就有的表现：整份推本机列表的话，清过的列表会跟着推上去。
    func testClearingOnDriveOffOrAccountChangeAndSyncOffStillWriteNothing() async throws {
        // 一、iCloud 用不了时关掉「使用iCloud云盘」
        do {
            let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲"])
            let kv = InMemoryCloudKVStore()
            kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/甲.md"]
            env.defaults.set(["本地/草稿.md"], forKey: Self.savedFavoritesKey)
            let (device, container) = try await makeConnectedSyncingDevice(env: env, kv: kv)
            try await reconnect(device, container, to: nil)
            XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "本地/草稿.md"])

            let error = await device.window.disableICloudDrive()
            XCTAssertNil(error)
            XCTAssertEqual(device.store.iCloudState, .disabledByUser)
            XCTAssertEqual(device.shared.favorites, ["本地/草稿.md"])
            device.window.toggleFavorite("本地/草稿.md")
            device.window.toggleFavorite("本地/草稿.md")
            XCTAssertTrue(kv.writtenKeys.isEmpty)
            XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/甲.md"])
        }

        // 二、换 Apple 账号，新账号的容器接不上（和同步服务里一样：先回调上层，再重新连接）
        do {
            let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲"])
            let kv = InMemoryCloudKVStore()
            kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/甲.md"]
            env.defaults.set(["本地/草稿.md"], forKey: Self.savedFavoritesKey)
            let (device, container) = try await makeConnectedSyncingDevice(env: env, kv: kv)
            XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "本地/草稿.md"])

            try await settle(device) {
                device.iCloudSync?.onIdentityDidChange?()
                container.value = nil
                device.iCloudSync?.refreshContainer()
            }
            XCTAssertEqual(device.store.iCloudState, .unavailable(.containerUnavailable))
            XCTAssertEqual(device.shared.favorites, ["本地/草稿.md"])
            XCTAssertTrue(kv.writtenKeys.isEmpty)
            device.window.toggleFavorite("本地/草稿.md")
            device.window.toggleFavorite("本地/草稿.md")
            XCTAssertTrue(kv.writtenKeys.isEmpty)
            XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/甲.md"])
        }

        // 三、收藏同步关着，iCloud 用不了时移除一条 iCloud 收藏
        do {
            let env = try makeEnv(local: ["本地/草稿.md": "草稿"], cloud: ["笔记/甲.md": "甲", "笔记/乙.md": "乙"])
            let kv = InMemoryCloudKVStore()
            kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/甲.md", "笔记/乙.md"]
            env.defaults.set(["本地/草稿.md"], forKey: Self.savedFavoritesKey)
            let (device, container) = try await makeConnectedSyncingDevice(env: env, kv: kv)
            device.shared.syncsPreferencesWithICloud = false
            XCTAssertEqual(device.prefSync?.phase, .disabled)
            try await reconnect(device, container, to: nil)

            device.window.toggleFavorite("iCloud:笔记/乙.md")
            XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "本地/草稿.md"])
            XCTAssertTrue(kv.writtenKeys.isEmpty)
            XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/甲.md", "笔记/乙.md"])
        }
    }
}

/// 盯着 iCloud 的状态，等到容器接好、文件索引还没跟上的那一小段（`WorkspaceStore.isAwaitingICloudIndex`），在这一小段里做一次 `action`。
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
                if self.store.isICloudContainerAvailable, self.store.isAwaitingICloudIndex {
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
    private let paths: [String]
    private(set) var samples: [Sample] = []
    private var isFinished = false

    init(_ model: WindowModel, paths: [String]) {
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
    /// 容器接好、还没并过云端记录的那一刻，本机的收藏操作不能覆盖云端。
    func testReviewLocalFavoriteWhileAwaitingIndex() async throws {
        let env = try makeEnv(local: ["本地/手记.md": "手记"], cloud: ["云端/乙.md": "乙"])
        let kv = InMemoryCloudKVStore()
        kv.arrayStorage[Self.cloudFavoritesKey] = ["云端/乙.md"]
        env.defaults.set(["iCloud:云端/旧.md"], forKey: Self.savedFavoritesKey)
        env.defaults.set(["iCloud:不在了.md"], forKey: Self.savedRecentKey)
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv)
        let probe = AwaitingICloudIndexProbe(store: device.store) {
            device.window.toggleFavorite("本地/手记.md")
        }
        try await waitUntil { device.shared.recent.isEmpty }
        XCTAssertTrue(probe.didFire)
        XCTAssertTrue(device.shared.favorites.contains("本地/手记.md"))
        XCTAssertTrue(kv.writtenKeys.isEmpty, "只改本地收藏不能改动其他设备的记录")
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["云端/乙.md"])
        XCTAssertTrue(device.shared.favorites.contains("iCloud:云端/乙.md"))
    }
}

extension FavoriteKeepingTests {
    /// 连接中只记录这次增删，连上后只改云端对应的条目。
    func testReviewRemovalWhileConnecting() async throws {
        let env = try makeEnv(cloud: ["笔记/甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/甲.md"]
        let a = "iCloud:笔记/甲.md"
        env.defaults.set([a], forKey: Self.savedFavoritesKey)
        env.defaults.set(["iCloud:不在了.md"], forKey: Self.savedRecentKey)
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv, identity: { Data("甲账号".utf8) })
        XCTAssertTrue(device.store.isICloudContainerLoading)
        XCTAssertTrue(device.shared.favorites.contains(a))
        device.window.toggleFavorite(a)
        XCTAssertFalse(device.shared.favorites.contains(a))
        device.window.toggleFavorite("iCloud:笔记/新.md")
        XCTAssertTrue(kv.writtenKeys.isEmpty)
        kv.arrayStorage[Self.cloudFavoritesKey] = ["笔记/丙.md", "笔记/甲.md", "笔记/乙.md"]
        try await waitUntil { device.shared.recent.isEmpty }
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记/新.md", "笔记/丙.md", "笔记/乙.md"])
        XCTAssertFalse(device.shared.favorites.contains(a))
        XCTAssertTrue(device.shared.favorites.contains("iCloud:笔记/新.md"))
    }
}

extension FavoriteKeepingTests {
    func testConnectingFavoriteEditsNeverCrossAccountChanges() async throws {
        let env = try makeEnv(cloud: ["甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        kv.arrayStorage[Self.cloudFavoritesKey] = ["甲.md"]
        env.defaults.set(["iCloud:甲.md"], forKey: Self.savedFavoritesKey)
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv, identity: { Data("甲账号".utf8) })
        device.window.toggleFavorite("iCloud:甲.md")
        device.window.toggleFavorite("iCloud:旧账号.md")
        kv.arrayStorage[Self.cloudFavoritesKey] = ["甲.md", "乙.md"]
        device.iCloudSync?.onIdentityDidChange?()
        device.iCloudSync?.refreshContainer()
        try await waitUntil { device.store.isFile("iCloud:甲.md") && !device.shared.sessions.isBusy("iCloud:甲.md") }
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["甲.md", "乙.md"])
        XCTAssertTrue(kv.writtenKeys.isEmpty)
        XCTAssertFalse(device.shared.favorites.contains("iCloud:旧账号.md"))
    }
}

extension FavoriteKeepingTests {
    /// 旧版只有路径。能读到时补记，丢失、重启、改名、被文件接替或主动移除时分别处理。
    func testRememberedFolderSurvivesMissingAndRelaunchButYieldsToFile() async throws {
        let env = try makeEnv(local: ["目录/归档/甲.md": "甲"])
        let path = "目录/归档"
        let url = env.localDocs.appending(path: path)
        env.defaults.set([path, "目录/从未见过"], forKey: Self.savedFavoritesKey)
        var d = makeDevice(env: env)
        XCTAssertTrue(d.shared.isFavoriteFolder(path))
        XCTAssertFalse(d.shared.isFavoriteFolder("目录/从未见过"))
        try FileManager.default.removeItem(at: url)
        await d.store.rescanAllWorkspacesAsync()
        XCTAssertEqual(d.window.favoriteStatus(of: path), .missing)
        XCTAssertTrue(d.shared.isFavoriteFolder(path))
        d = makeDevice(env: env)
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
        let renamed = "目录/新名字"
        try await waitUntil { d.shared.favorites.contains(renamed) }
        try FileManager.default.removeItem(at: env.localDocs.appending(path: renamed))
        await d.store.rescanAllWorkspacesAsync()
        XCTAssertTrue(d.shared.isFavoriteFolder(renamed))
        d.window.toggleFavorite(renamed)
        d.window.toggleFavorite(renamed)
        XCTAssertFalse(d.shared.isFavoriteFolder(renamed))
    }

    func testCloudFolderHintSurvivesDisconnectionAndOldPathRecords() async throws {
        let env = try makeEnv(cloud: ["笔记/甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        let (d, container) = try await makeConnectedSyncingDevice(env: env, kv: kv)
        let folder = "iCloud:笔记"
        d.window.toggleFavorite(folder)
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["笔记"])
        try await reconnect(d, container, to: nil)
        XCTAssertEqual(d.window.favoriteStatus(of: folder), .iCloudUnavailable)
        XCTAssertTrue(d.shared.isFavoriteFolder(folder))

        // 新设备连目录都还没有。旧版仍然只看和写原来的路径数组。
        let other = try makeEnv()
        kv.writtenKeys.removeAll()
        let d2 = makeDevice(env: other, kv: kv)
        XCTAssertEqual(d2.shared.favorites, [folder])
        XCTAssertTrue(d2.shared.isFavoriteFolder(folder))
        kv.arrayStorage[Self.cloudFavoritesKey] = ["旧版.md", "笔记"]
        d2.prefSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [Self.cloudFavoritesKey])
        XCTAssertFalse(d2.shared.isFavoriteFolder("iCloud:旧版.md"))
        XCTAssertTrue(d2.shared.isFavoriteFolder(folder))
        XCTAssertTrue(kv.writtenKeys.isEmpty)
        d.window.toggleFavorite(folder)
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["旧版.md"])
        XCTAssertFalse(d.shared.isFavoriteFolder(folder))
    }
}

extension FavoriteKeepingTests {
    func testChangesAfterReconnectNotificationWaitForConfirmation() async throws {
        let env = try makeEnv(cloud: ["甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        kv.arrayStorage[Self.cloudFavoritesKey] = ["甲.md"]
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv, identity: { Data("甲".utf8) })
        try await waitUntil { device.shared.favorites.contains("iCloud:甲.md") }
        kv.arrayStorage[Self.cloudFavoritesKey] = ["新收藏.md", "甲.md"]
        // 连接通知到了，但主线程还没把工作区换成「连接中」。
        device.iCloudSync?.onStateChanged?(.loading)
        device.window.toggleFavorite("iCloud:甲.md")
        XCTAssertTrue(kv.writtenKeys.isEmpty)
        device.iCloudSync?.onStateChanged?(.available(documentsURL: env.containerDocs))
        try await waitUntil { !device.store.isICloudContainerLoading && device.shared.favorites.contains("iCloud:新收藏.md") }
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["新收藏.md"])
        XCTAssertFalse(device.shared.favorites.contains("iCloud:甲.md"))
    }

    func testConnectingEditsWaitOutAnUnavailableAccountToken() async throws {
        let env = try makeEnv(cloud: ["甲.md": "甲"])
        let kv = InMemoryCloudKVStore()
        let token = Data("甲".utf8)
        env.defaults.set(token, forKey: CloudPreferencesSync.confirmedAccountDefaultsKey)
        env.defaults.set(["iCloud:甲.md"], forKey: Self.savedFavoritesKey)
        kv.arrayStorage[Self.cloudFavoritesKey] = ["甲.md", "乙.md"]
        final class Identity { var token: Data? }
        let identity = Identity()
        let device = makeDevice(env: env, container: ContainerBox(env.container), kv: kv, identity: { identity.token })
        device.window.toggleFavorite("iCloud:甲.md")
        try await waitUntil { device.store.isFile("iCloud:甲.md") }
        XCTAssertTrue(kv.writtenKeys.isEmpty)
        XCTAssertFalse(device.shared.favorites.contains("iCloud:甲.md"))
        identity.token = token
        device.iCloudSync?.refreshContainer()
        try await waitUntil { device.shared.favorites.contains("iCloud:乙.md") }
        XCTAssertEqual(kv.arrayStorage[Self.cloudFavoritesKey], ["乙.md"])
    }
}
