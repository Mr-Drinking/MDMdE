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
/// 「斟酌笔记」的几条 3E-6 第 5 件改写了：App 不再自己建，用户打开「使用iCloud云盘」、容器接好以后容器里没有就问一次，
/// 原来排补建时机的 `ICloudSeedSchedule`（等初扫完成再补建那一路只有它的单元测试）删了。
@MainActor
final class SharedAppStoreCloudStateTests: XCTestCase {

    private typealias Env = (root: URL, localDocs: URL, iCloudDocs: URL, defaults: UserDefaults)

    /// 旧版的本机收藏路径数组：启动时转成条目（第一条最新）。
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
        kv.putFavorites(cloudFavorites)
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
        XCTAssertTrue(device.kv.writtenDataKeys.isEmpty)
        XCTAssertEqual(device.kv.favoritePaths, ["笔记/甲.md", "待同步/远端.md"])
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
        device.kv.dropFavorites(["待同步/远端.md"])
        device.shared.syncsPreferencesWithICloud = true

        XCTAssertEqual(device.shared.preferencesSyncPrompt, .chooseSide, "本机还收藏着那一条，云端已经没有了")
        XCTAssertTrue(device.kv.writtenDataKeys.isEmpty)
        device.shared.resolvePreferencesSync(.useCloud)
        XCTAssertTrue(device.prefSync.isActive)
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md"])
        XCTAssertTrue(device.kv.writtenDataKeys.isEmpty)
    }

    /// 提示框上的三个按钮各做各的，不能接反：接反了会用错的一边盖掉收藏。
    func testChoosingASideWithTheButtons() async throws {
        let both = ["iCloud:笔记/甲.md", "iCloud:待同步/远端.md"]
        for (title, favorites, cloud, isActive) in [
            ("以云端为准", ["iCloud:笔记/甲.md"], ["笔记/甲.md"], true),
            ("以本机为准", both, ["笔记/甲.md", "待同步/远端.md"], true),
            ("取消", both, ["笔记/甲.md"], false),
        ] {
            let env = try makeEnv()
            try write("甲", to: "笔记/甲.md", in: env.iCloudDocs)
            let device = makeSyncingDevice(env: env, cloudFavorites: ["笔记/甲.md", "待同步/远端.md"])
            let window = WindowModel(shared: device.shared, isPrimaryWindow: false)
            device.shared.syncsPreferencesWithICloud = false
            device.kv.dropFavorites(["待同步/远端.md"])
            device.shared.syncsPreferencesWithICloud = true
            try await waitUntilOrFail { window.dialogs.all.count == 1 }
            XCTAssertTrue(window.press(title))
            XCTAssertEqual(device.prefSync.isActive, isActive, title)
            XCTAssertEqual(device.shared.favorites, favorites, title)
            XCTAssertEqual(device.kv.favoritePaths, cloud, title)
        }
    }

    // MARK: - 这次改动不往云端推

    /// 云端变了（别的设备又收藏了一篇，这台设备上还没有它的文件）：并进本机的收藏，按收藏时间排在前面，
    /// 不往云端写。文件随后同步下来，列表不变，也不写。
    func testMergingRemoteFavoritesDoesNotWriteBackToCloud() async throws {
        let env = try makeEnv()
        try write("甲", to: "笔记/甲.md", in: env.iCloudDocs)
        let device = makeSyncingDevice(env: env, cloudFavorites: ["笔记/甲.md"])
        XCTAssertEqual(device.shared.favorites, ["iCloud:笔记/甲.md"])

        device.kv.putFavorites(["待同步/远端.md"], newest: 2_000)
        device.prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreServerChange, changedKeys: [])
        // 新来的一条收藏时间新，排在前面
        XCTAssertEqual(device.shared.favorites, ["iCloud:待同步/远端.md", "iCloud:笔记/甲.md"])
        XCTAssertTrue(device.kv.writtenDataKeys.isEmpty, "套用云端来的收藏不反推回去")
        let cloudFavorites = ["待同步/远端.md", "笔记/甲.md"]
        XCTAssertEqual(device.kv.favoritePaths, cloudFavorites)

        try write("远端", to: "待同步/远端.md", in: env.iCloudDocs)
        await device.shared.rescanAndCheckExternalModifications()
        XCTAssertEqual(device.shared.favorites, ["iCloud:待同步/远端.md", "iCloud:笔记/甲.md"])
        XCTAssertTrue(device.kv.writtenDataKeys.isEmpty)
        XCTAssertEqual(device.kv.favoritePaths, cloudFavorites)
    }

    /// 启动时容器还在连接，存着的云端收藏都留着。容器接好以后，目标已经不在的那一条（在别处删掉了，没人取消收藏，
    /// 云端记录里也还有）照样留着、灰着，什么都不往云端写。升级后第一次合并没有基线，同一条以云端为准，所以先后跟云端的收藏时间走（R1）。
    func testMissingFavoritesStayAfterContainerResolvesAndNothingIsWritten() async throws {
        let env = try makeEnv()
        try write("甲", to: "笔记/甲.md", in: env.iCloudDocs)
        try write("乙", to: "笔记/乙.md", in: env.iCloudDocs)
        let container = env.iCloudDocs.deletingLastPathComponent()

        let kv = InMemoryCloudKVStore()
        // 云端的先后和本机存着的相反
        let cloudFavorites = ["笔记/旧.md", "笔记/乙.md", "笔记/甲.md"]
        kv.putFavorites(cloudFavorites)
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
        let cloudOrder = cloudFavorites.map { "iCloud:\($0)" }
        XCTAssertEqual(Set(shared.favorites), Set(saved), "容器还在连接时一条都不删")
        XCTAssertEqual(shared.favorites, cloudOrder)
        XCTAssertEqual(window.favoriteStatus(of: "iCloud:笔记/旧.md"), .connectingICloud)

        try await waitUntil { shared.recent.isEmpty }

        XCTAssertTrue(store.isICloudContainerAvailable)
        XCTAssertEqual(shared.favorites, cloudOrder)
        XCTAssertEqual(window.favoriteStatus(of: "iCloud:笔记/甲.md"), .available)
        XCTAssertEqual(window.favoriteStatus(of: "iCloud:笔记/旧.md"), .missing)
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)
        XCTAssertEqual(kv.favoritePaths, cloudFavorites)
    }

    /// App 没在运行时换了 Apple 账号：启动时马上清掉本机旧账号的 iCloud 收藏，不往云端写（R1：清掉的同时清收藏基线，
    /// 不会被当成删除合并上去）。KVS 随后也报换号，同步关掉。
    func testColdStartIdentityChangeClearsLocalICloudFavoritesWithoutWipingCloud() async throws {
        let env = try makeEnv()
        try write("草稿", to: "本地/草稿.md", in: env.localDocs)
        try write("甲", to: "笔记/甲.md", in: env.iCloudDocs)

        let kv = InMemoryCloudKVStore()
        kv.putFavorites(["笔记/甲.md"])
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
        // 同步读的账号标识和 iCloud 云盘读的是同一个（正式环境都来自 ubiquityIdentityToken）
        let newAccount = try NSKeyedArchiver.archivedData(withRootObject: "mock-token" as NSString, requiringSecureCoding: true)
        let prefSync = CloudPreferencesSync(cloudStore: kv, defaults: env.defaults, deviceFamily: .phone, accountIdentity: { newAccount })
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: iCloudSync, preferencesSync: prefSync)
        XCTAssertEqual(shared.favorites, ["本地/草稿.md"], "启动时一发现换号就清")

        try await waitUntil { !store.isICloudContainerAvailable }
        prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
        shared.handleAppDidBecomeActive()

        XCTAssertEqual(shared.favorites, ["本地/草稿.md"])
        XCTAssertFalse(store.isICloudContainerAvailable)
        XCTAssertFalse(prefSync.isEnabled)
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)
        XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md"], "换号时清本机的收藏，不清云端的")
    }

    // MARK: - 打开「使用iCloud云盘」时问一次「斟酌笔记」（修复重构计划 3E-6 第 5 件改写）
    //
    // 原来是 App 自己猜着建：用户打开开关时容器里没有就建；以前就开着、容器又是空的，也建一次（记下建过）；
    // 开着元数据查询时等初扫完成再建。现在 App 不再自己建：用户打开开关、容器接好以后，容器里没有「斟酌笔记」就问一次，
    // 选「新建“斟酌笔记”」才建，选「等待同步」不建、开关开着，选「取消」开关退回关闭。

    /// 模拟的 Apple 账号标识，换号时改它。
    private final class TokenBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: Data?
        init(_ value: Data?) { storage = value }
        var value: Data? {
            get { lock.withLock { storage } }
            set { lock.withLock { storage = newValue } }
        }
    }

    private typealias DriveDevice = (store: WorkspaceStore, iCloudSync: ICloudSyncService, shared: SharedAppStore)

    private final class EvictCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private func makeDriveDevice(
        env: Env,
        container: ContainerBox,
        initialState: ICloudAvailabilityState,
        token: TokenBox = TokenBox(Data("account-A".utf8)),
        evict: @escaping @Sendable (URL) -> Void = { _ in }
    ) -> DriveDevice {
        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            initialICloudState: initialState,
            evictICloudDirectory: evict
        )
        let iCloudSync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            identityTokenData: { token.value },
            containerResolver: { _ in container.value }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: iCloudSync)
        return (store, iCloudSync, shared)
    }

    /// 一台还没打开「使用iCloud云盘」的设备（开关存着关），容器能接上。
    private func makeDriveOffDevice(
        env: Env, token: TokenBox = TokenBox(Data("account-A".utf8)), evict: @escaping @Sendable (URL) -> Void = { _ in }
    ) -> DriveDevice {
        env.defaults.set(false, forKey: ICloudSyncService.userEnabledDefaultsKey)
        return makeDriveDevice(
            env: env,
            container: ContainerBox(env.iCloudDocs.deletingLastPathComponent()),
            initialState: .disabledByUser,
            token: token,
            evict: evict
        )
    }

    private func defaultFolderExists(in env: Env) -> Bool {
        FileManager.default.fileExists(atPath: env.iCloudDocs.appending(path: WorkspaceStore.defaultWorkspaceName).path)
    }

    private static let missingRecent = "iCloud:不在了.md"

    /// 等到条件成立，最多 5 秒；等不到就报错。
    private func waitUntilOrFail(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            if Date() > deadline {
                XCTFail("等待超时", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// 做 `trigger`（拨开关、重新连接容器），等它引起的那一轮「容器接好」的处理做完：先在「最近项目」里放一条不存在的
    /// iCloud 路径，容器接好以后的处理会把它清掉（`pruneStalePathsAfterICloudResolution`），清掉了就是这一轮做完了。
    /// 问不问「斟酌笔记」排在清「最近项目」之前，等到了就知道问没问。
    private func connect(
        _ device: DriveDevice,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ trigger: () -> Void
    ) async throws {
        device.shared.recent = [Self.missingRecent]
        trigger()
        try await waitUntilOrFail(file: file, line: line) {
            device.shared.recent.isEmpty && device.store.isICloudContainerAvailable
        }
    }

    /// 重开 App：开关存着开，同一份偏好和容器再建一台设备，等容器接好以后的处理做完（「最近项目」里那一条不存在的被清掉）。
    private func relaunch(env: Env, container: ContainerBox) async throws -> DriveDevice {
        env.defaults.set([Self.missingRecent], forKey: "mdmde_recentDocuments_v1")
        let device = makeDriveDevice(env: env, container: container, initialState: .loading)
        XCTAssertEqual(device.shared.recent, [Self.missingRecent], "连接中留着，接好以后才清")
        try await waitUntilOrFail { device.shared.recent.isEmpty && device.store.isICloudContainerAvailable }
        return device
    }

    /// 回答「iCloud云盘里还没有“斟酌笔记”」，等回答引起的那一步（新建、关闭）做完；选「取消」而关不掉时带回错误。
    private func answer(_ device: DriveDevice, _ choice: SharedAppStore.ICloudDefaultFolderChoice) async -> Error? {
        guard let answering = device.shared.answerICloudDefaultFolderQuestion(choice, id: device.shared.defaultFolderQuestionID) else { return nil }
        return await answering.value
    }

    /// 容器 `Documents/` 下面一层的名字（排好序，不算隐藏的）。
    private func topLevelNames(in env: Env) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: env.iCloudDocs.path).filter { !$0.hasPrefix(".") }.sorted()
    }

    private func defaultFolderContents(in env: Env) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: env.iCloudDocs.appending(path: WorkspaceStore.defaultWorkspaceName).path)
            .filter { !$0.hasPrefix(".") }
            .sorted()
    }

    /// 用户自己打开开关，容器里有别的文稿、没有「斟酌笔记」：容器接好以后问一次，问之前不建。选「新建“斟酌笔记”」才建，
    /// 建的是空文件夹，容器里原有的东西不动，iCloud 那一节和这个文件夹展开。之后容器重新连接（回前台）不再问。
    /// 原来：一打开就建，不问。
    func testTurningDriveOnAsksAndCreatesOnlyWhenChosen() async throws {
        let env = try makeEnv()
        try write("# 已有\n", to: "已有.md", in: env.iCloudDocs)
        let device = makeDriveOffDevice(env: env)
        device.shared.setLocationSectionExpanded(.iCloud, false)
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)

        try await connect(device) { device.shared.enableICloudDrive() }
        XCTAssertTrue(device.store.isFile("iCloud:已有.md"))
        XCTAssertTrue(device.shared.isAskingAboutICloudDefaultFolder, "容器里没有「斟酌笔记」：问")
        XCTAssertFalse(defaultFolderExists(in: env), "问之前不建")

        let error = await answer(device, .createFolder)
        XCTAssertNil(error)
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertTrue(defaultFolderExists(in: env))
        XCTAssertEqual(try defaultFolderContents(in: env), [], "只建一个空文件夹")
        XCTAssertEqual(try topLevelNames(in: env), ["已有.md", "斟酌笔记"], "原有的东西不动")
        XCTAssertNotNil(device.store.workspace(named: WorkspaceStore.iCloudDefaultWorkspacePath))
        XCTAssertTrue(device.shared.isLocationSectionExpanded(.iCloud), "展开 iCloud 那一节")
        XCTAssertTrue(device.shared.expanded.contains(WorkspaceStore.iCloudDefaultWorkspacePath))

        try await connect(device) { device.iCloudSync.refreshContainer() }
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder, "只问打开开关以后的那一次")
        XCTAssertEqual(try topLevelNames(in: env), ["已有.md", "斟酌笔记"])
    }

    /// 选「等待同步」：开关开着、容器接着，不建。别的设备上的「斟酌笔记」随后同步过来，不再问，也不多出「斟酌笔记 2」。
    /// 原来：一打开就建，那边同步过来以后撞出「斟酌笔记 2」。
    func testWaitingForCloudKeepsDriveOnWithoutCreating() async throws {
        let env = try makeEnv()
        let device = makeDriveOffDevice(env: env)

        try await connect(device) { device.shared.enableICloudDrive() }
        XCTAssertTrue(device.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertFalse(defaultFolderExists(in: env))

        let error = await answer(device, .waitForCloud)
        XCTAssertNil(error)
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertTrue(device.iCloudSync.isUserEnabled, "开关开着")
        XCTAssertTrue(device.shared.isICloudDriveEnabled)
        XCTAssertTrue(device.store.isICloudContainerAvailable)
        XCTAssertFalse(defaultFolderExists(in: env), "不建")
        XCTAssertEqual(try topLevelNames(in: env), [])

        // 别的设备的「斟酌笔记」同步过来了
        try write("# 别的设备\n", to: "斟酌笔记/别的设备.md", in: env.iCloudDocs)
        await device.shared.rescanAndCheckExternalModifications()
        XCTAssertTrue(device.store.isFile("iCloud:斟酌笔记/别的设备.md"))
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertEqual(try topLevelNames(in: env), ["斟酌笔记"])
    }

    /// 选「取消」：开关退回关闭，走关闭「使用iCloud云盘」的那一套（回收本机副本、不再接着容器），不建，云端已有的东西不动。
    /// 原来：一打开就建，没有取消这一说。
    func testCancelTurnsDriveBackOffWithoutCreating() async throws {
        let env = try makeEnv()
        try write("# 已有\n", to: "已有.md", in: env.iCloudDocs)
        let evictions = EvictCounter()
        let device = makeDriveOffDevice(env: env, evict: { _ in evictions.increment() })

        try await connect(device) { device.shared.enableICloudDrive() }
        XCTAssertTrue(device.shared.isAskingAboutICloudDefaultFolder)

        let error = await answer(device, .cancel)
        XCTAssertNil(error)
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertFalse(device.shared.isDisablingICloudDrive)
        XCTAssertFalse(device.iCloudSync.isUserEnabled, "开关退回关闭")
        XCTAssertFalse(device.shared.isICloudDriveEnabled)
        XCTAssertEqual(env.defaults.object(forKey: ICloudSyncService.userEnabledDefaultsKey) as? Bool, false)
        XCTAssertEqual(device.store.iCloudState, .disabledByUser)
        XCTAssertEqual(evictions.count, 1, "回收了本机副本")
        XCTAssertFalse(device.store.isFile("iCloud:已有.md"))
        XCTAssertFalse(defaultFolderExists(in: env), "不建")
        XCTAssertEqual(try topLevelNames(in: env), ["已有.md"], "云端已有的东西不动")
    }

    /// 选「取消」而关不掉（容器里一篇有冲突没处理的文稿开着）：错误交回界面去提示，开关还开着，提示框照样收起，不建。
    func testCancelThatCannotTurnDriveOffHandsBackTheError() async throws {
        let env = try makeEnv()
        try write("# 已有\n", to: "已有.md", in: env.iCloudDocs)
        let device = makeDriveOffDevice(env: env)
        let window = WindowModel(shared: device.shared, isPrimaryWindow: false)

        try await connect(device) { device.shared.enableICloudDrive() }
        XCTAssertTrue(device.shared.isAskingAboutICloudDefaultFolder)
        window.openFile("iCloud:已有.md")
        let session = try XCTUnwrap(window.documentSession(for: "iCloud:已有.md"))
        try await waitUntilOrFail { session.isLoaded }
        session.hasExternalConflict = true

        try await waitUntilOrFail { window.dialogs.all.count == 1 }
        XCTAssertTrue(window.press("取消"))
        try await waitUntilOrFail { window.pendingErrorAlert != nil }
        XCTAssertEqual(window.pendingErrorAlert?.title, "无法关闭iCloud云盘")
        XCTAssertEqual(window.pendingErrorAlert?.blockingDocument, "iCloud:已有.md")
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertTrue(device.iCloudSync.isUserEnabled, "关不掉，开关还开着")
        XCTAssertFalse(session.isClosed)
        XCTAssertFalse(defaultFolderExists(in: env))
        session.hasExternalConflict = false
    }

    /// 容器里已经有「斟酌笔记」（别的设备建的，里面有文稿）：用户打开开关时不问，也不再建一个，里面的东西不动。
    func testContainerAlreadyHoldingDefaultFolderIsNotAsked() async throws {
        let env = try makeEnv()
        try write("# 别的设备\n", to: "斟酌笔记/别的设备.md", in: env.iCloudDocs)
        let device = makeDriveOffDevice(env: env)

        try await connect(device) { device.shared.enableICloudDrive() }

        XCTAssertTrue(device.store.isFile("iCloud:斟酌笔记/别的设备.md"))
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder, "已经有了，不问")
        XCTAssertEqual(try topLevelNames(in: env), ["斟酌笔记"], "不多出「斟酌笔记 2」")
        XCTAssertEqual(try defaultFolderContents(in: env), ["别的设备.md"])
    }

    /// 没拨过开关、容器里已经有别的文稿：同步服务探测到以后自动接上，既不问也不建；容器以后重新连接也一样。
    func testAutoConnectedContainerIsNeitherAskedNorSeeded() async throws {
        let env = try makeEnv()
        try write("# 已有\n", to: "已有.md", in: env.iCloudDocs)
        env.defaults.set([Self.missingRecent], forKey: "mdmde_recentDocuments_v1")
        let device = makeDriveDevice(
            env: env,
            container: ContainerBox(env.iCloudDocs.deletingLastPathComponent()),
            initialState: .loading
        )
        try await waitUntilOrFail { device.shared.recent.isEmpty && device.store.isICloudContainerAvailable }
        XCTAssertTrue(device.iCloudSync.isUserEnabled, "探测到容器里有东西，自动打开")
        XCTAssertTrue(device.store.isFile("iCloud:已有.md"))
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertFalse(defaultFolderExists(in: env))

        // 容器重新连接一次（回到前台、网络恢复时会这样）
        try write("# 后来\n", to: "后来.md", in: env.iCloudDocs)
        try await connect(device) { device.iCloudSync.refreshContainer() }
        XCTAssertTrue(device.store.isFile("iCloud:后来.md"))
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertFalse(defaultFolderExists(in: env))
    }

    /// 开关是以前打开的（存着开），容器是空的：容器接好时既不问也不建（这次运行里用户没拨开关）；回前台、重开 App 也一样。
    /// 原来：从没建过、容器又是空的，自动建一次。
    func testDriveLeftOnFromEarlierIsNeitherAskedNorSeeded() async throws {
        let env = try makeEnv()
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let container = ContainerBox(env.iCloudDocs.deletingLastPathComponent())
        env.defaults.set([Self.missingRecent], forKey: "mdmde_recentDocuments_v1")
        let device = makeDriveDevice(env: env, container: container, initialState: .loading)
        try await waitUntilOrFail { device.shared.recent.isEmpty && device.store.isICloudContainerAvailable }
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertFalse(defaultFolderExists(in: env), "App 不再自己建")

        try await connect(device) { device.iCloudSync.refreshContainer() }
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertFalse(defaultFolderExists(in: env))

        let relaunched = try await relaunch(env: env, container: container)
        XCTAssertFalse(relaunched.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertFalse(defaultFolderExists(in: env))
        withExtendedLifetime(device.shared) {}
    }

    /// 打开开关、选了新建，之后在「文件」App 里删掉「斟酌笔记」：回前台（容器重新连接）、重开 App 都不会自己回来，也不再问。
    func testDeletedDefaultFolderStaysGoneAfterForegroundAndRelaunch() async throws {
        let env = try makeEnv()
        let device = makeDriveOffDevice(env: env)
        try await connect(device) { device.shared.enableICloudDrive() }
        let createFolderError = await answer(device, .createFolder)
        XCTAssertNil(createFolderError)
        XCTAssertTrue(defaultFolderExists(in: env))

        try FileManager.default.removeItem(at: env.iCloudDocs.appending(path: WorkspaceStore.defaultWorkspaceName))
        try await connect(device) { device.iCloudSync.refreshContainer() }
        XCTAssertFalse(defaultFolderExists(in: env), "回前台不会自己回来")
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)

        let relaunched = try await relaunch(env: env, container: ContainerBox(env.iCloudDocs.deletingLastPathComponent()))
        XCTAssertFalse(defaultFolderExists(in: env), "重开 App 也不会自己回来")
        XCTAssertFalse(relaunched.shared.isAskingAboutICloudDefaultFolder)
        withExtendedLifetime(device.shared) {}
    }

    /// 提示框开着就退出 App：下次打开不再问，也不建（要问的标记只在内存里）。
    func testUnansweredQuestionIsNotAskedAgainAfterRelaunch() async throws {
        let env = try makeEnv()
        let device = makeDriveOffDevice(env: env)
        try await connect(device) { device.shared.enableICloudDrive() }
        XCTAssertTrue(device.shared.isAskingAboutICloudDefaultFolder)

        let relaunched = try await relaunch(env: env, container: ContainerBox(env.iCloudDocs.deletingLastPathComponent()))
        XCTAssertTrue(relaunched.iCloudSync.isUserEnabled)
        XCTAssertFalse(relaunched.shared.isAskingAboutICloudDefaultFolder, "下次不再问")
        XCTAssertFalse(defaultFolderExists(in: env))
        withExtendedLifetime(device.shared) {}
    }

    /// 关掉开关再打开会再问：提示框开着时关 iCloud 云盘，提示框跟着收起；再打开时容器里还是没有，再问一次。
    func testTurningDriveOffAndOnAsksAgain() async throws {
        let env = try makeEnv()
        let device = makeDriveOffDevice(env: env)
        try await connect(device) { device.shared.enableICloudDrive() }
        XCTAssertTrue(device.shared.isAskingAboutICloudDefaultFolder)

        let disableError = await device.shared.disableICloudDrive()
        XCTAssertNil(disableError)
        XCTAssertEqual(device.store.iCloudState, .disabledByUser)
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder, "开关关掉了，不用再问")

        try await connect(device) { device.shared.enableICloudDrive() }
        XCTAssertTrue(device.shared.isAskingAboutICloudDefaultFolder, "再打开会再问")
        let waitForCloudError = await answer(device, .waitForCloud)
        XCTAssertNil(waitForCloudError)
        XCTAssertFalse(defaultFolderExists(in: env))
    }

    /// 用户打开开关时容器接不上：先不问，要问的标记留着；等容器接上了再问，选了才建。
    /// 原来：容器接上时直接建。
    func testQuestionWaitsUntilContainerBecomesAvailable() async throws {
        let env = try makeEnv()
        try write("# 已有\n", to: "已有.md", in: env.iCloudDocs)
        env.defaults.set(false, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let container = ContainerBox(nil)
        let device = makeDriveDevice(env: env, container: container, initialState: .disabledByUser)

        device.shared.enableICloudDrive()
        try await waitUntilOrFail { device.store.iCloudState == .unavailable(.containerUnavailable) }
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertFalse(defaultFolderExists(in: env))

        container.value = env.iCloudDocs.deletingLastPathComponent()
        try await connect(device) { device.iCloudSync.refreshContainer() }
        XCTAssertTrue(device.store.isFile("iCloud:已有.md"))
        XCTAssertTrue(device.shared.isAskingAboutICloudDefaultFolder, "容器当时接不上，要问的标记不丢")
        XCTAssertFalse(defaultFolderExists(in: env), "问之前不建")
        let createFolderError = await answer(device, .createFolder)
        XCTAssertNil(createFolderError)
        XCTAssertTrue(defaultFolderExists(in: env))
    }

    /// 让关稿确实排在同篇的另存后面。冲突可以同步挡下关闭，单靠让出主线程可能错过整个过程。
    private func enableDuringDisable(_ device: DriveDevice, session: DocumentSession, folder: URL) async throws -> Error? {
        let lock = try await holdCopyDirectory(folder)
        defer { lock.signal() }
        let copy = Task { await session.saveCopyOfCurrentText(into: folder) }
        try await waitUntilOrFail { session.isSavingCopy }
        async let disabling = device.shared.disableICloudDrive()
        try await waitUntilOrFail { device.shared.sessions.isBusy(session.logicalPath) }
        XCTAssertTrue(device.shared.isDisablingICloudDrive)
        device.shared.enableICloudDrive()
        lock.signal()
        let name = await copy.value
        XCTAssertNotNil(name)
        return await disabling
    }

    /// 正在关闭 iCloud 云盘时拨开关不算数：不留下要问的标记，关完以后容器再接上也不问、不建。
    func testEnableIsIgnoredWhileDriveIsBeingDisabled() async throws {
        let env = try makeEnv()
        try write("# 已有\n", to: "已有.md", in: env.iCloudDocs)
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        env.defaults.set([Self.missingRecent], forKey: "mdmde_recentDocuments_v1")
        let device = makeDriveDevice(
            env: env,
            container: ContainerBox(env.iCloudDocs.deletingLastPathComponent()),
            initialState: .loading
        )
        try await waitUntilOrFail { device.shared.recent.isEmpty && device.store.isFile("iCloud:已有.md") }
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertFalse(defaultFolderExists(in: env))

        let window = WindowModel(shared: device.shared, isPrimaryWindow: false)
        window.openFile("iCloud:已有.md")
        let session = try XCTUnwrap(window.documentSession(for: "iCloud:已有.md"))
        try await waitUntilOrFail { session.isLoaded }
        let error = try await enableDuringDisable(device, session: session, folder: env.localDocs)

        XCTAssertNil(error)
        XCTAssertFalse(device.shared.isDisablingICloudDrive)
        XCTAssertFalse(device.iCloudSync.isUserEnabled)
        XCTAssertEqual(device.store.iCloudState, .disabledByUser)
        XCTAssertFalse(device.store.isFile("iCloud:已有.md"))

        // 容器随后重新接上（不经过共享存储的开关）：刚才那一下没有留下要问的标记
        try await connect(device) { device.iCloudSync.setUserEnabled(true) }
        XCTAssertTrue(device.store.isFile("iCloud:已有.md"))
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertFalse(defaultFolderExists(in: env))
    }

    /// 正在关闭时拨的那一下，关闭又没关成（容器里一篇有冲突没处理的文稿开着）：同样不算数。容器照旧接着，不问。
    /// 一篇的另存停在协调上时，重扫照常结束：外部修改检查只排进那篇自己的队列，等另存做完再查。
    /// 下拉刷新、回前台和iCloud状态处理都等着重扫，不能被一篇拖住。
    func testRescanDoesNotWaitForDocumentStuckInCoordination() async throws {
        let env = try makeEnv()
        try write("# 已有\n", to: "已有.md", in: env.iCloudDocs)
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let device = makeDriveDevice(
            env: env,
            container: ContainerBox(env.iCloudDocs.deletingLastPathComponent()),
            initialState: .loading
        )
        let shared = device.shared
        let window = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntilOrFail { device.store.isFile("iCloud:已有.md") }
        window.openFile("iCloud:已有.md")
        let session = try XCTUnwrap(window.documentSession(for: "iCloud:已有.md"))
        try await waitUntilOrFail { session.isLoaded }

        let lock = try await holdCopyDirectory(env.localDocs)
        defer { lock.signal() }
        let copy = Task { await session.saveCopyOfCurrentText(into: env.localDocs) }
        try await waitUntilOrFail { session.isSavingCopy }
        let rescanned = RescanFlag()
        let rescan = Task {
            await shared.rescanAndCheckExternalModifications()
            rescanned.done = true
        }
        try await waitUntilOrFail { rescanned.done }
        XCTAssertTrue(session.isSavingCopy, "另存仍停在协调上，重扫没有等它")
        lock.signal()
        let name = await copy.value
        XCTAssertNotNil(name)
        await rescan.value
    }

    @MainActor private final class RescanFlag {
        var done = false
    }

    func testEnableWhileDisablingIsIgnoredEvenIfDisablingFails() async throws {
        let env = try makeEnv()
        try write("# 已有\n", to: "已有.md", in: env.iCloudDocs)
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        env.defaults.set([Self.missingRecent], forKey: "mdmde_recentDocuments_v1")
        let device = makeDriveDevice(
            env: env,
            container: ContainerBox(env.iCloudDocs.deletingLastPathComponent()),
            initialState: .loading
        )
        let window = WindowModel(shared: device.shared, isPrimaryWindow: false)
        try await waitUntilOrFail { device.shared.recent.isEmpty && device.store.isFile("iCloud:已有.md") }
        window.openFile("iCloud:已有.md")
        let session = try XCTUnwrap(window.documentSession(for: "iCloud:已有.md"))
        try await waitUntilOrFail { session.isLoaded }
        session.hasExternalConflict = true

        // 关不成以后会重新连接容器：等那一轮接好的处理做完
        device.shared.recent = [Self.missingRecent]
        let error = try await enableDuringDisable(device, session: session, folder: env.localDocs)
        XCTAssertNotNil(error, "有冲突没处理的文稿挡住了关闭")
        try await waitUntilOrFail { device.shared.recent.isEmpty && device.store.isICloudContainerAvailable }

        XCTAssertTrue(device.iCloudSync.isUserEnabled)
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder, "关闭途中拨的那一下没有留下要问的标记")
        XCTAssertFalse(defaultFolderExists(in: env))
        session.hasExternalConflict = false
    }

    /// 打开开关时容器接不上（要问的标记留着），随后又把开关关掉：标记跟着丢掉。容器之后再接上（不经过共享存储的开关）也不问。
    func testTurningDriveOffDropsTheQuestionNotYetAsked() async throws {
        let env = try makeEnv()
        env.defaults.set(false, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let container = ContainerBox(nil)
        let device = makeDriveDevice(env: env, container: container, initialState: .disabledByUser)

        device.shared.enableICloudDrive()
        try await waitUntilOrFail { device.store.iCloudState == .unavailable(.containerUnavailable) }
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        let disableError = await device.shared.disableICloudDrive()
        XCTAssertNil(disableError)
        XCTAssertEqual(device.store.iCloudState, .disabledByUser)

        container.value = env.iCloudDocs.deletingLastPathComponent()
        try await connect(device) { device.iCloudSync.setUserEnabled(true) }
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder, "开关关过，还没问的不再问")
        XCTAssertFalse(defaultFolderExists(in: env))
    }
}

extension SharedAppStoreCloudStateTests {
    /// 容器已经接好，用户明确点了新建，权限错误应交回界面。
    func testReviewDefaultFolderCreationError() async throws {
        let env = try makeEnv()
        let device = makeDriveOffDevice(env: env)
        try await connect(device) { device.shared.enableICloudDrive() }
        XCTAssertTrue(device.shared.isAskingAboutICloudDefaultFolder)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: env.iCloudDocs.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: env.iCloudDocs.path)
        }
        // 照提示框上的按钮按：没建成要说一声
        let window = WindowModel(shared: device.shared, isPrimaryWindow: false)
        try await waitUntilOrFail { window.dialogs.all.count == 1 }
        XCTAssertTrue(window.press("新建“斟酌笔记”"))
        try await waitUntilOrFail { window.pendingErrorAlert != nil }
        XCTAssertEqual(window.pendingErrorAlert?.title, "无法新建文件夹")
        XCTAssertFalse(defaultFolderExists(in: env))
    }
}

extension SharedAppStoreCloudStateTests {
    /// 先切换容器，再回答旧问题。换号时必须同步作废旧提问。
    func testReviewQuestionFollowsCurrentContainer() async throws {
        let a = try makeEnv()
        let b = try makeEnv()
        a.defaults.set(false, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let container = ContainerBox(a.iCloudDocs.deletingLastPathComponent())
        let token = TokenBox(Data("account-A".utf8))
        let device = makeDriveDevice(env: a, container: container, initialState: .disabledByUser, token: token)
        try await connect(device) { device.shared.enableICloudDrive() }
        XCTAssertTrue(device.shared.isAskingAboutICloudDefaultFolder)
        let old = try XCTUnwrap(device.shared.defaultFolderQuestionID)
        container.value = b.iCloudDocs.deletingLastPathComponent()
        token.value = Data("account-B".utf8)
        device.iCloudSync.recheckIdentity()
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder)
        try await waitUntilOrFail { device.store.iCloudDocumentsDirectoryURL == b.iCloudDocs && device.shared.isAskingAboutICloudDefaultFolder }
        let fresh = try XCTUnwrap(device.shared.defaultFolderQuestionID)
        XCTAssertNotEqual(old, fresh)
        XCTAssertNil(device.shared.answerICloudDefaultFolderQuestion(.createFolder, id: old))
        XCTAssertNil(device.shared.answerICloudDefaultFolderQuestion(.cancel, id: old))
        XCTAssertEqual(device.shared.defaultFolderQuestionID, fresh)
        XCTAssertNil(device.shared.answerICloudDefaultFolderQuestion(.waitForCloud, id: fresh))
        XCTAssertNil(device.shared.answerICloudDefaultFolderQuestion(.createFolder, id: fresh))
        XCTAssertTrue(device.iCloudSync.isUserEnabled)
        XCTAssertFalse(defaultFolderExists(in: a))
        XCTAssertFalse(defaultFolderExists(in: b))
    }
}

extension SharedAppStoreCloudStateTests {
    func testSameNameFileAppearingAfterQuestionIsPreserved() async throws {
        let env = try makeEnv()
        let device = makeDriveOffDevice(env: env)
        try await connect(device) { device.shared.enableICloudDrive() }
        let file = env.iCloudDocs.appending(path: WorkspaceStore.defaultWorkspaceName)
        try Data("同名原件".utf8).write(to: file)
        let error = await answer(device, .createFolder)
        XCTAssertTrue(error?.localizedDescription.contains("已有") == true)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "同名原件")
    }

    func testAccountChangeInvalidatesQueuedFolderCreation() async throws {
        let env = try makeEnv()
        let token = TokenBox(Data("account-A".utf8))
        let device = makeDriveOffDevice(env: env, token: token)
        try await connect(device) { device.shared.enableICloudDrive() }
        let id = try XCTUnwrap(device.shared.defaultFolderQuestionID)
        let creation = try XCTUnwrap(device.shared.answerICloudDefaultFolderQuestion(.createFolder, id: id))
        token.value = Data("account-B".utf8)
        device.iCloudSync.recheckIdentity()
        _ = await creation.value
        XCTAssertFalse(defaultFolderExists(in: env))
    }
}

extension SharedAppStoreCloudStateTests {
    func testR11AuditQuestionAfterSameIdentityRefresh() async throws {
        let env = try makeEnv()
        let device = makeDriveOffDevice(env: env)
        try await connect(device) { device.shared.enableICloudDrive() }
        let old = try XCTUnwrap(device.shared.defaultFolderQuestionID)
        try await connect(device) {
            NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
        }
        let current = try XCTUnwrap(device.shared.defaultFolderQuestionID)
        XCTAssertNotEqual(old, current)
        _ = device.shared.answerICloudDefaultFolderQuestion(.waitForCloud, id: current)
        XCTAssertFalse(device.shared.isAskingAboutICloudDefaultFolder, "显示中的询问应能回答")
    }
}

// MARK: - 新建「斟酌笔记」停在文件协调上

extension SharedAppStoreCloudStateTests {
    /// iCloud 一直不回应，新建停着：照样关得掉 iCloud 云盘，关了以后那次新建作废。
    func testStuckFolderCreationDoesNotBlockTurningDriveOff() async throws {
        let env = try makeEnv()
        try write("# 已有\n", to: "已有.md", in: env.iCloudDocs)
        let device = makeDriveOffDevice(env: env)
        try await connect(device) { device.shared.enableICloudDrive() }
        let id = try XCTUnwrap(device.shared.defaultFolderQuestionID)
        let lock = try await holdCopyDirectory(env.iCloudDocs)
        let creation = try XCTUnwrap(device.shared.answerICloudDefaultFolderQuestion(.createFolder, id: id))
        try await Task.sleep(for: .milliseconds(100))
        let start = ContinuousClock.now
        let error = await device.shared.disableICloudDrive()
        XCTAssertLessThan(start.duration(to: .now), .seconds(2), "等了那次新建")
        XCTAssertNil(error)
        XCTAssertFalse(device.iCloudSync.isUserEnabled)
        lock.signal()
        let creationError = await creation.value
        XCTAssertNil(creationError, "用户自己关掉的，不用再说新建失败")
        XCTAssertFalse(defaultFolderExists(in: env))
        XCTAssertEqual(try topLevelNames(in: env), ["已有.md"])
    }

    /// 新建停着的时候换了账号：新账号的容器照样接上，那次新建不落到任何一个容器里。
    func testStuckFolderCreationDoesNotBlockTheNextAccount() async throws {
        let a = try makeEnv(), b = try makeEnv()
        try write("# 新容器\n", to: "新容器.md", in: b.iCloudDocs)
        a.defaults.set(false, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let container = ContainerBox(a.iCloudDocs.deletingLastPathComponent()), token = TokenBox(Data("account-A".utf8))
        let device = makeDriveDevice(env: a, container: container, initialState: .disabledByUser, token: token)
        try await connect(device) { device.shared.enableICloudDrive() }
        let id = try XCTUnwrap(device.shared.defaultFolderQuestionID)
        let lock = try await holdCopyDirectory(a.iCloudDocs)
        let creation = try XCTUnwrap(device.shared.answerICloudDefaultFolderQuestion(.createFolder, id: id))
        try await Task.sleep(for: .milliseconds(100))
        container.value = b.iCloudDocs.deletingLastPathComponent()
        token.value = Data("account-B".utf8)
        device.iCloudSync.recheckIdentity()
        try await waitUntilOrFail { device.store.isFile("iCloud:新容器.md") }
        lock.signal()
        _ = await creation.value
        XCTAssertFalse(defaultFolderExists(in: a))
        XCTAssertFalse(defaultFolderExists(in: b))
    }
}
