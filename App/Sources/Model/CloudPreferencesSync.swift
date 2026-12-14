// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 基于 NSUbiquitousKeyValueStore 的跨设备通用偏好与 iCloud 个人收藏同步：
//   · 同步通用设置（编辑器排版、外观、预览、标签页与图片格式偏好）；
//   · 同步专属 iCloud 容器内的个人收藏（存储容器规范相对路径，自动适配不同设备的平铺重名序号）；
//   · 不跨设备同步设备专属状态（外部文件夹书签、打开的标签页、窗口分栏状态、本机目录收藏）。

import Foundation
import MarkdownCore

/// 可测试的键值云存储抽象（正式环境包装 `NSUbiquitousKeyValueStore.default`，测试可注入内存实现）。
protocol KeyValueCloudStoring: AnyObject {
    func data(forKey key: String) -> Data?
    func stringArray(forKey key: String) -> [String]?
    func set(_ data: Data?, forKey key: String)
    func set(_ strings: [String]?, forKey key: String)
    @discardableResult func synchronize() -> Bool
    var notificationObject: AnyObject? { get }
}

final class SystemUbiquitousKeyValueStore: KeyValueCloudStoring {
    private let backing: NSUbiquitousKeyValueStore

    init(_ backing: NSUbiquitousKeyValueStore = .default) {
        self.backing = backing
    }

    func data(forKey key: String) -> Data? {
        backing.data(forKey: key)
    }

    func stringArray(forKey key: String) -> [String]? {
        backing.array(forKey: key) as? [String]
    }

    func set(_ data: Data?, forKey key: String) {
        backing.set(data, forKey: key)
    }

    func set(_ strings: [String]?, forKey key: String) {
        backing.set(strings, forKey: key)
    }

    @discardableResult
    func synchronize() -> Bool {
        backing.synchronize()
    }

    var notificationObject: AnyObject? { backing }
}

/// 负责通用偏好设置与专属 iCloud 容器收藏的双向键值同步，带回环防护。
final class CloudPreferencesSync {
    static let preferencesKey = "mdmde_synced_preferences_v1"
    static let iCloudFavoritesKey = "mdmde_synced_icloud_favorites_v1"
    static let syncEnabledDefaultsKey = "mdmde_syncsPreferencesWithICloud_v1"

    private let cloudStore: KeyValueCloudStoring
    private let defaults: UserDefaults
    private var observer: NSObjectProtocol?

    /// 正在把云端变更写回本机状态，期间禁止反向推回云端造成死循环。
    private(set) var isApplyingRemoteChange = false
    /// 必须先完成首次 `start()` 拉取，才允许把本机变更推向云端，防止新设备启动初始化时用默认值抹掉云端数据。
    private(set) var hasStarted = false
    /// 最近一次从云端读到（或同步写出）的 iCloud 容器规范收藏路径列表。
    private(set) var remoteCanonicalFavorites: [String]?

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.syncEnabledDefaultsKey)
        }
    }

    var onRemotePreferencesReceived: ((SyncedPreferencesPayload) -> Void)?
    var onRemoteFavoritesReceived: (([String]) -> Void)?

    init(
        cloudStore: KeyValueCloudStoring = SystemUbiquitousKeyValueStore(),
        defaults: UserDefaults = .standard
    ) {
        self.cloudStore = cloudStore
        self.defaults = defaults
        self.isEnabled = defaults.object(forKey: Self.syncEnabledDefaultsKey) as? Bool ?? true
    }

    isolated deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// 启动监听并执行首次拉取（云端已有值则回填本机，云端为空则上传当前本机值）。
    func start(currentLocalPreferences: () -> SyncedPreferencesPayload) {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: cloudStore.notificationObject,
                queue: .main
            ) { [weak self] notification in
                let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
                let keys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
                MainActor.assumeIsolated {
                    self?.handleExternalChange(reason: reason, changedKeys: keys)
                }
            }
        }
        hasStarted = true
        guard isEnabled else { return }
        pullFromCloudOrSeed(currentLocalPreferences: currentLocalPreferences)
    }

    /// 重新开启同步开关时立即同步一次。
    func setEnabled(_ enabled: Bool, currentLocalPreferences: () -> SyncedPreferencesPayload, currentCanonicalFavorites: [String]?) {
        isEnabled = enabled
        guard enabled else { return }
        pullFromCloudOrSeed(currentLocalPreferences: currentLocalPreferences)
        if remoteCanonicalFavorites == nil, let currentCanonicalFavorites, !currentCanonicalFavorites.isEmpty {
            pushICloudFavoritesIfNeeded(currentCanonicalFavorites)
        }
    }

    func pullFromCloudOrSeed(currentLocalPreferences: () -> SyncedPreferencesPayload) {
        guard isEnabled else { return }
        _ = cloudStore.synchronize()

        if let data = cloudStore.data(forKey: Self.preferencesKey),
           let payload = SyncedPreferencesPayload.decode(from: data)
        {
            applyRemotePreferences(payload)
        } else {
            pushPreferencesIfNeeded(currentLocalPreferences())
        }

        if let remoteFavs = cloudStore.stringArray(forKey: Self.iCloudFavoritesKey) {
            remoteCanonicalFavorites = remoteFavs
            applyRemoteFavorites(remoteFavs)
        }
    }

    func pushPreferencesIfNeeded(_ payload: SyncedPreferencesPayload) {
        guard hasStarted, isEnabled, !isApplyingRemoteChange else { return }
        guard let encoded = payload.encodedData() else { return }
        if cloudStore.data(forKey: Self.preferencesKey) == encoded { return }
        cloudStore.set(encoded, forKey: Self.preferencesKey)
        _ = cloudStore.synchronize()
    }

    func pushICloudFavoritesIfNeeded(_ canonicalFavorites: [String]) {
        guard hasStarted, isEnabled, !isApplyingRemoteChange else { return }
        if remoteCanonicalFavorites == canonicalFavorites,
           cloudStore.stringArray(forKey: Self.iCloudFavoritesKey) == canonicalFavorites
        {
            return
        }
        remoteCanonicalFavorites = canonicalFavorites
        cloudStore.set(canonicalFavorites, forKey: Self.iCloudFavoritesKey)
        _ = cloudStore.synchronize()
    }

    /// 处理系统发来的 `NSUbiquitousKeyValueStore.didChangeExternallyNotification`（同时供单元测试直接驱动）。
    func handleExternalChange(reason: Int?, changedKeys: [String]?) {
        guard isEnabled else { return }
        if let reason, reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
            return
        }
        let keySet = changedKeys.map(Set.init)
        let shouldCheckPrefs = keySet == nil || keySet?.contains(Self.preferencesKey) == true
        let shouldCheckFavs = keySet == nil || keySet?.contains(Self.iCloudFavoritesKey) == true

        if shouldCheckPrefs,
           let data = cloudStore.data(forKey: Self.preferencesKey),
           let payload = SyncedPreferencesPayload.decode(from: data)
        {
            applyRemotePreferences(payload)
        }
        if shouldCheckFavs, let remoteFavs = cloudStore.stringArray(forKey: Self.iCloudFavoritesKey) {
            remoteCanonicalFavorites = remoteFavs
            applyRemoteFavorites(remoteFavs)
        }
    }

    private func applyRemotePreferences(_ payload: SyncedPreferencesPayload) {
        isApplyingRemoteChange = true
        defer { isApplyingRemoteChange = false }
        onRemotePreferencesReceived?(payload)
    }

    private func applyRemoteFavorites(_ favorites: [String]) {
        isApplyingRemoteChange = true
        defer { isApplyingRemoteChange = false }
        onRemoteFavoritesReceived?(favorites)
    }
}
