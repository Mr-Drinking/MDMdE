// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// `SharedAppStore` 里 iCloud 云盘和偏好同步共用的几组状态，从外面看得到的表现（修复重构计划 3E-1）：
/// 云端来的、这台设备上还没有文件的收藏，「这次改动不往云端推」，补建 iCloud「斟酌笔记」的时机。
/// 收拢这几组状态之前补的，在收之前的实现上全部通过。
///
/// 收藏的几条 3E-6 第 4 件按新的规矩改写了：收藏不再因为找不到目标而清掉，云端来的、这台设备上还没有文件的收藏
/// 直接进收藏列表（起始页上灰着），原来另外记着它们、初扫完成后再留 300 秒的那一组（`UnresolvedRemoteFavorites`）删了。
/// 这里走不到的一处由 `MarkdownCore` 的单元测试管：等初扫完成再补建（测试里没有元数据查询，初扫永远不算完成）。
@MainActor
final class SharedAppStoreCloudStateTests: XCTestCase {

    private typealias Env = (root: URL, localDocs: URL, iCloudDocs: URL, defaults: UserDefaults)

    private static let favoritesKey = CloudPreferencesSync.iCloudFavoritesKey
    private static let savedFavoritesKey = "mdmde_favorites_v1"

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

    private func makeEnv() throws -> Env {
        let suite = "mdmde.cloudstate.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let localDocs = root.appending(path: "LocalDocuments", directoryHint: .isDirectory)
        let iCloudDocs = root.appending(path: "Container/Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: localDocs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: iCloudDocs, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        return (root, localDocs, iCloudDocs, defaults)
    }

    private func write(_ text: String, to relativePath: String, in directory: URL) throws {
        let url = directory.appending(path: relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// 等到条件成立（最多约 3 秒）。条件一直不成立时照常返回，由后面的断言报错。
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<150 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// 一台一直开着同步的设备：容器已经接好，云端的收藏记录是 `cloudFavorites`。
    private func makeSyncingDevice(
        env: Env,
        cloudFavorites: [String]
    ) -> (kv: InMemoryCloudKVStore, prefSync: CloudPreferencesSync, shared: SharedAppStore) {
        let kv = InMemoryCloudKVStore()
        kv.arrayStorage[Self.favoritesKey] = cloudFavorites
        env.defaults.set(true, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            iCloudDocumentsDirectoryURL: env.iCloudDocs
        )
        let prefSync = CloudPreferencesSync(cloudStore: kv, defaults: env.defaults, deviceFamily: .phone, accountIdentity: { nil })
        let shared = SharedAppStore(store: store, defaults: env.defaults, preferencesSync: prefSync)
        return (kv, prefSync, shared)
    }

    // MARK: - 云端来的、这台设备上还没有文件的收藏（修复重构计划 3E-6 第 4 件改写）

    /// 云端收藏里有一条的文件还没同步到这台设备：照样进收藏列表（起始页上灰着）。同步开始以后首次下载的通知才到，
    /// 要重新比一次：那一条在本机的列表里，两边一样，不弹框。原来它不进列表，另外记着，比的时候也算在本机这边。
    func testRemoteFavoriteWithoutLocalFileIsListedAndCountsAsLocal() throws {
        let env = try makeEnv()
        try write("甲", to: "笔记/甲.md", in: env.iCloudDocs)
        let device = makeSyncingDevice(env: env, cloudFavorites: ["笔记/甲.md", "待同步/远端.md"])
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "iCloud:待同步/远端.md"])
        let window = WindowModel(shared: device.shared, isPrimaryWindow: false)
        XCTAssertEqual(window.favoriteStatus(of: "iCloud:待同步/远端.md"), .missing)

        device.prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [])

        XCTAssertTrue(device.prefSync.isActive)
        XCTAssertNil(device.shared.preferencesSyncPrompt, "还没落盘的云端收藏在本机的列表里，两边一样")
        XCTAssertTrue(device.kv.writtenKeys.isEmpty)
        XCTAssertEqual(device.kv.arrayStorage[Self.favoritesKey], ["笔记/甲.md", "待同步/远端.md"])
    }

    /// 同步关掉以后那一条还在本机的收藏列表里（灰着，用户自己移除才去掉）。别的设备随后取消了那条收藏，
    /// 再打开同步时两边不一样了，问用户以哪边为准；选以云端为准就跟着去掉，不往云端写。
    /// 原来关同步时就忘了那一条，再打开时两边一样、不问。
    func testTurningSyncOffKeepsRemoteFavoritesWithoutLocalFiles() throws {
        let env = try makeEnv()
        try write("甲", to: "笔记/甲.md", in: env.iCloudDocs)
        let device = makeSyncingDevice(env: env, cloudFavorites: ["笔记/甲.md", "待同步/远端.md"])

        device.shared.syncsPreferencesWithICloud = false
        XCTAssertEqual(device.prefSync.phase, .disabled)
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md", "iCloud:待同步/远端.md"])
        device.kv.arrayStorage[Self.favoritesKey] = ["笔记/甲.md"]
        device.shared.syncsPreferencesWithICloud = true

        XCTAssertEqual(device.shared.preferencesSyncPrompt, .chooseSide, "本机还收藏着那一条，云端已经没有了")
        XCTAssertTrue(device.kv.writtenKeys.isEmpty)
        device.shared.resolvePreferencesSync(.useCloud)
        XCTAssertTrue(device.prefSync.isActive)
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md"])
        XCTAssertTrue(device.kv.writtenKeys.isEmpty)
    }

    // MARK: - 这次改动不往云端推

    /// 云端记录变了（别的设备又收藏了一篇，这台设备上还没有它的文件）：并进本机的收藏列表，新的一条排在前面，
    /// 本机列表的先后和云端记录不一样，也不把本机的列表写回云端。文件随后同步下来，列表不变，也不写。
    func testMergingRemoteFavoritesDoesNotWriteBackToCloud() async throws {
        let env = try makeEnv()
        try write("甲", to: "笔记/甲.md", in: env.iCloudDocs)
        let device = makeSyncingDevice(env: env, cloudFavorites: ["笔记/甲.md"])
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md"])

        let cloudFavorites = ["笔记/甲.md", "待同步/远端.md"]
        device.kv.arrayStorage[Self.favoritesKey] = cloudFavorites
        device.prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [Self.favoritesKey])
        // 新来的一条排在前面，和云端记录的顺序相反
        XCTAssertEqual(device.shared.favorites, ["iCloud:待同步/远端.md", "iCloud:笔记/甲.md"])
        XCTAssertTrue(device.kv.writtenKeys.isEmpty, "套用云端来的收藏不反推回去")
        XCTAssertEqual(device.kv.arrayStorage[Self.favoritesKey], cloudFavorites)

        try write("远端", to: "待同步/远端.md", in: env.iCloudDocs)
        await device.shared.rescanAndCheckExternalModifications()
        XCTAssertEqual(device.shared.favorites, ["iCloud:待同步/远端.md", "iCloud:笔记/甲.md"])
        XCTAssertTrue(device.kv.writtenKeys.isEmpty)
        XCTAssertEqual(device.kv.arrayStorage[Self.favoritesKey], cloudFavorites)
    }

    /// 启动时容器还在连接，存着的云端收藏都留着。容器接好以后，目标已经不在的那一条（在别处删掉了，没人取消收藏，
    /// 云端记录里也还有）照样留着、灰着，什么都不往云端写。原来这一步清掉它（只清本机的列表，不写云端）。
    func testMissingFavoritesStayAfterContainerResolvesAndNothingIsWritten() async throws {
        let env = try makeEnv()
        try write("甲", to: "笔记/甲.md", in: env.iCloudDocs)
        try write("乙", to: "笔记/乙.md", in: env.iCloudDocs)
        let container = env.iCloudDocs.deletingLastPathComponent()

        let kv = InMemoryCloudKVStore()
        // 云端记录的顺序和本机存着的相反
        let cloudFavorites = ["笔记/旧.md", "笔记/乙.md", "笔记/甲.md"]
        kv.arrayStorage[Self.favoritesKey] = cloudFavorites
        env.defaults.set(true, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let saved = ["iCloud:笔记/甲.md", "iCloud:笔记/乙.md", "iCloud:笔记/旧.md"]
        env.defaults.set(saved, forKey: Self.savedFavoritesKey)
        // 「最近项目」照旧会清：拿它看容器接好以后的那一步跑完了没有
        env.defaults.set(["iCloud:笔记/不在了.md"], forKey: "mdmde_recentDocuments_v1")

        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
        let iCloudSync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            hasIdentityToken: { true },
            containerResolver: { _ in container }
        )
        let prefSync = CloudPreferencesSync(cloudStore: kv, defaults: env.defaults, deviceFamily: .phone, accountIdentity: { nil })
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: iCloudSync, preferencesSync: prefSync)
        let window = WindowModel(shared: shared, isPrimaryWindow: false)
        XCTAssertEqual(shared.favorites, saved, "容器还在连接时一条都不删")
        XCTAssertEqual(window.favoriteStatus(of: "iCloud:笔记/旧.md"), .connectingICloud)

        try await waitUntil { shared.recent.isEmpty }

        XCTAssertTrue(store.isICloudContainerAvailable)
        XCTAssertEqual(shared.favorites, saved)
        XCTAssertEqual(window.favoriteStatus(of: "iCloud:笔记/甲.md"), .available)
        XCTAssertEqual(window.favoriteStatus(of: "iCloud:笔记/旧.md"), .missing)
        XCTAssertTrue(kv.writtenKeys.isEmpty)
        XCTAssertEqual(kv.arrayStorage[Self.favoritesKey], cloudFavorites)
    }

    /// App 没在运行时换了 Apple 账号：启动时清掉本机列表里旧账号的云端收藏，不把清空以后的列表推上云端。
    func testColdStartIdentityChangeClearsLocalICloudFavoritesWithoutWipingCloud() async throws {
        let env = try makeEnv()
        try write("草稿", to: "本地/草稿.md", in: env.localDocs)
        try write("甲", to: "笔记/甲.md", in: env.iCloudDocs)

        let kv = InMemoryCloudKVStore()
        kv.arrayStorage[Self.favoritesKey] = ["笔记/甲.md"]
        env.defaults.set(true, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        env.defaults.set(["iCloud:笔记/甲.md", "本地/草稿.md"], forKey: Self.savedFavoritesKey)
        let oldAccount = try NSKeyedArchiver.archivedData(withRootObject: "account-A" as NSString, requiringSecureCoding: true)
        env.defaults.set(oldAccount, forKey: ICloudSyncService.lastIdentityTokenDefaultsKey)

        // 容器这时还接着（清收藏的那一步只有「不往云端推」这一道挡着），新账号的容器解析不出来
        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            iCloudDocumentsDirectoryURL: env.iCloudDocs
        )
        let iCloudSync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            hasIdentityToken: { true },
            containerResolver: { _ in nil }
        )
        let prefSync = CloudPreferencesSync(cloudStore: kv, defaults: env.defaults, deviceFamily: .phone, accountIdentity: { nil })
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: iCloudSync, preferencesSync: prefSync)
        XCTAssertEqual(shared.favorites, ["iCloud:笔记/甲.md", "本地/草稿.md"])

        try await waitUntil { shared.favorites == ["本地/草稿.md"] && !store.isICloudContainerAvailable }

        XCTAssertEqual(shared.favorites, ["本地/草稿.md"])
        XCTAssertFalse(store.isICloudContainerAvailable)
        XCTAssertTrue(kv.writtenKeys.isEmpty)
        XCTAssertEqual(kv.arrayStorage[Self.favoritesKey], ["笔记/甲.md"], "换号时清本机的列表，不清云端的记录")
    }

    // MARK: - 补建 iCloud「斟酌笔记」的时机

    private func makeDriveDevice(
        env: Env,
        container: ContainerBox,
        initialState: ICloudAvailabilityState
    ) -> (store: WorkspaceStore, iCloudSync: ICloudSyncService, shared: SharedAppStore) {
        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            initialICloudState: initialState,
            evictICloudDirectory: { _ in }
        )
        let iCloudSync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            hasIdentityToken: { true },
            containerResolver: { _ in container.value }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: iCloudSync)
        return (store, iCloudSync, shared)
    }

    private func defaultFolderExists(in env: Env) -> Bool {
        FileManager.default.fileExists(atPath: env.iCloudDocs.appending(path: WorkspaceStore.defaultWorkspaceName).path)
    }

    /// 没拨过开关、容器里已经有别的文稿：自动接上，但不替用户建「斟酌笔记」；容器以后重新连接也不建。
    func testAutoDetectedContainerWithContentNeverGetsDefaultFolder() async throws {
        let env = try makeEnv()
        try write("# 已有\n", to: "已有.md", in: env.iCloudDocs)
        let device = makeDriveDevice(
            env: env,
            container: ContainerBox(env.iCloudDocs.deletingLastPathComponent()),
            initialState: .loading
        )

        try await waitUntil { device.store.isFile("iCloud:已有.md") }
        XCTAssertTrue(device.store.isICloudContainerAvailable)
        XCTAssertFalse(defaultFolderExists(in: env))

        // 容器重新连接一次（回到前台、网络恢复时会这样）
        try write("# 后来\n", to: "后来.md", in: env.iCloudDocs)
        device.iCloudSync.refreshContainer()
        try await waitUntil { device.store.isFile("iCloud:后来.md") }
        XCTAssertTrue(device.store.isICloudContainerAvailable)
        XCTAssertFalse(defaultFolderExists(in: env))
        withExtendedLifetime(device.shared) {}
    }

    /// 用户自己打开开关：容器里有别的文稿也补建「斟酌笔记」，但只在这一次。
    /// 之后在「文件」App 里删掉它，容器重新连接不再补建；再拨一次开关才补建。
    func testTurningDriveOnSeedsDefaultFolderOncePerRequest() async throws {
        let env = try makeEnv()
        try write("# 已有\n", to: "已有.md", in: env.iCloudDocs)
        env.defaults.set(false, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let device = makeDriveDevice(
            env: env,
            container: ContainerBox(env.iCloudDocs.deletingLastPathComponent()),
            initialState: .disabledByUser
        )
        XCTAssertFalse(defaultFolderExists(in: env))

        device.shared.enableICloudDrive()
        try await waitUntil { device.store.isFile("iCloud:已有.md") }
        XCTAssertTrue(device.store.isICloudContainerAvailable)
        XCTAssertTrue(defaultFolderExists(in: env), "用户显式打开时，容器里有别的东西也补建")

        // 在别处删掉，容器重新连接：不是用户拨的开关，不补建
        try FileManager.default.removeItem(at: env.iCloudDocs.appending(path: WorkspaceStore.defaultWorkspaceName))
        try write("# 后来\n", to: "后来.md", in: env.iCloudDocs)
        device.iCloudSync.refreshContainer()
        try await waitUntil { device.store.isFile("iCloud:后来.md") }
        XCTAssertTrue(device.store.isICloudContainerAvailable)
        XCTAssertFalse(defaultFolderExists(in: env), "补建的请求只管用户拨开关的那一次")

        // 再拨一次开关
        device.shared.enableICloudDrive()
        try await waitUntil { defaultFolderExists(in: env) && device.store.isICloudContainerAvailable }
        XCTAssertTrue(defaultFolderExists(in: env))
        XCTAssertTrue(device.store.isICloudContainerAvailable)
    }

    /// 用户打开开关时容器接不上：这次请求留着，等容器接上了照样补建。
    func testSeedRequestSurvivesUntilContainerBecomesAvailable() async throws {
        let env = try makeEnv()
        try write("# 已有\n", to: "已有.md", in: env.iCloudDocs)
        env.defaults.set(false, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let container = ContainerBox(nil)
        let device = makeDriveDevice(env: env, container: container, initialState: .disabledByUser)

        device.shared.enableICloudDrive()
        try await waitUntil { device.store.iCloudState == .unavailable(.containerUnavailable) }
        XCTAssertEqual(device.store.iCloudState, .unavailable(.containerUnavailable))
        XCTAssertFalse(defaultFolderExists(in: env))

        container.value = env.iCloudDocs.deletingLastPathComponent()
        device.iCloudSync.refreshContainer()
        try await waitUntil { device.store.isFile("iCloud:已有.md") }
        XCTAssertTrue(device.store.isICloudContainerAvailable)
        XCTAssertTrue(defaultFolderExists(in: env), "容器当时接不上，补建的请求不丢")
    }

    /// 正在关闭 iCloud 云盘时拨开关不算数：不留下补建的请求，关完以后容器再接上也不补建。
    func testEnableIsIgnoredWhileDriveIsBeingDisabled() async throws {
        let env = try makeEnv()
        try write("# 已有\n", to: "已有.md", in: env.iCloudDocs)
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let device = makeDriveDevice(
            env: env,
            container: ContainerBox(env.iCloudDocs.deletingLastPathComponent()),
            initialState: .loading
        )
        try await waitUntil { device.store.isFile("iCloud:已有.md") }
        XCTAssertFalse(defaultFolderExists(in: env))

        async let disabling = device.shared.disableICloudDrive()
        // 让关闭先跑到它的第一个挂起点
        for _ in 0..<1000 where !device.shared.isDisablingICloudDrive {
            await Task.yield()
        }
        XCTAssertTrue(device.shared.isDisablingICloudDrive)
        device.shared.enableICloudDrive()
        let error = await disabling

        XCTAssertNil(error)
        XCTAssertFalse(device.shared.isDisablingICloudDrive)
        XCTAssertFalse(device.iCloudSync.isUserEnabled)
        XCTAssertEqual(device.store.iCloudState, .disabledByUser)
        XCTAssertFalse(device.store.isFile("iCloud:已有.md"))

        // 容器随后重新接上（不经过共享存储的开关）：刚才那一下没有留下补建的请求
        device.iCloudSync.setUserEnabled(true)
        try await waitUntil { device.store.isFile("iCloud:已有.md") }
        XCTAssertTrue(device.store.isICloudContainerAvailable)
        XCTAssertFalse(defaultFolderExists(in: env))
    }
}
