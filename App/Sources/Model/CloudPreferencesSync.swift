// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 基于 NSUbiquitousKeyValueStore 的同类设备设置同步与跨设备 iCloud 个人收藏同步（作者定，2026-12-14）：
//   · iPhone 设置只与 iPhone 同步，iPad 设置只与 iPad 同步（按 SyncDeviceFamily 分桶）；
//   · 每个偏好字段独立占一个 KVS 键，且仅推送相对本机基线实际改动的键，避免多台设备改不同设置互相覆盖；
//   · 专属 iCloud 容器内的个人收藏在所有设备间同步（存储容器规范相对路径）。

import Foundation
import MarkdownCore
import UIKit

/// 可测试的键值云存储抽象（正式环境包装 `NSUbiquitousKeyValueStore.default`，测试可注入内存实现）。
protocol KeyValueCloudStoring: AnyObject {
    func bool(forKey key: String) -> Bool?
    func double(forKey key: String) -> Double?
    func string(forKey key: String) -> String?
    func stringArray(forKey key: String) -> [String]?
    func set(_ value: Bool, forKey key: String)
    func set(_ value: Double, forKey key: String)
    func set(_ value: String, forKey key: String)
    func set(_ strings: [String]?, forKey key: String)
    @discardableResult func synchronize() -> Bool
    var notificationObject: AnyObject? { get }
}

final class SystemUbiquitousKeyValueStore: KeyValueCloudStoring {
    private let backing: NSUbiquitousKeyValueStore

    init(_ backing: NSUbiquitousKeyValueStore = .default) {
        self.backing = backing
    }

    func bool(forKey key: String) -> Bool? {
        guard let obj = backing.object(forKey: key) else { return nil }
        if let value = obj as? Bool { return value }
        return (obj as? NSNumber)?.boolValue
    }

    func double(forKey key: String) -> Double? {
        guard let obj = backing.object(forKey: key) else { return nil }
        if let value = obj as? Double { return value }
        return (obj as? NSNumber)?.doubleValue
    }

    func string(forKey key: String) -> String? {
        backing.string(forKey: key)
    }

    func stringArray(forKey key: String) -> [String]? {
        backing.array(forKey: key) as? [String]
    }

    func set(_ value: Bool, forKey key: String) {
        backing.set(value, forKey: key)
    }

    func set(_ value: Double, forKey key: String) {
        backing.set(value, forKey: key)
    }

    func set(_ value: String, forKey key: String) {
        backing.set(value, forKey: key)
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

/// 负责同类设备偏好设置与全设备 iCloud 个人收藏的双向键值同步，带字段级差分与回环防护。
final class CloudPreferencesSync {
    static let iCloudFavoritesKey = "mdmde_synced_icloud_favorites_v1"
    static let syncEnabledDefaultsKey = "mdmde_syncsPreferencesWithICloud_v1"

    let deviceFamily: SyncDeviceFamily
    private let cloudStore: KeyValueCloudStoring
    private let defaults: UserDefaults
    private var observer: NSObjectProtocol?

    /// 正在把云端变更写回本机状态，期间禁止反向推回云端造成死循环。
    private(set) var isApplyingRemoteChange = false
    /// 标记是否已完成 `start()` 监听挂载，避免 `SharedAppStore.init` 给属性赋初始值期间触发写入。
    private(set) var hasStarted = false
    /// 最近一次已知的本机偏好快照，用于差分只推用户真正修改过的字段。
    private var baselinePreferences: SyncedPreferencesPayload?
    /// 最近一次从云端读到（或本机用户主动同步写出）的 iCloud 容器规范收藏路径列表。
    private(set) var remoteCanonicalFavorites: [String]?
    /// 标记是否已收到系统初次同步通知或成功读取过非空云端键，防止新设备在首次网络同步到位前误覆盖云端。
    private(set) var hasReceivedInitialCloudState = false
    /// 开启同步时若尚未收到首次云端状态，暂存本机待补种偏好与收藏，待 `InitialSyncChange` 到位后再合并补种。
    private var pendingInitialSeedPreferences: SyncedPreferencesPayload?
    private var pendingInitialFavorites: [String]?

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.syncEnabledDefaultsKey)
        }
    }

    var onRemotePreferenceOverridesReceived: (([SyncedPreferenceField: SyncedPreferenceValue]) -> Void)?
    var onRemoteFavoritesReceived: (([String]) -> Void)?
    /// 首次开启同步或收到 `InitialSyncChange` 时执行收藏并集（本机 ∪ 云端），返回合并后的完整规范收藏列表供回推。
    var onInitialEnableFavoritesUnion: (([String]) -> [String])?
    var onAccountDidChange: (() -> Void)?
    var onQuotaViolation: (() -> Void)?

    static func currentDeviceFamily() -> SyncDeviceFamily {
        UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone
    }

    init(
        cloudStore: KeyValueCloudStoring = SystemUbiquitousKeyValueStore(),
        defaults: UserDefaults = .standard,
        deviceFamily: SyncDeviceFamily = CloudPreferencesSync.currentDeviceFamily()
    ) {
        self.cloudStore = cloudStore
        self.defaults = defaults
        self.deviceFamily = deviceFamily
        self.isEnabled = defaults.object(forKey: Self.syncEnabledDefaultsKey) as? Bool ?? false
    }

    isolated deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// 启动监听并执行首次拉取（云端已有键则逐字段回填本机；读到 nil 时保持静默，不反推本机默认值覆盖云端）。
    func start(initialLocalPreferences: SyncedPreferencesPayload) {
        baselinePreferences = initialLocalPreferences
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
        pullFromCloud()
    }

    /// 重新开启同步开关时的双向对齐（作者定，2026-12-14）：
    ///   · 偏好：先拉取云端已有键覆盖本机，对云端缺失但本机相对默认值有改动的字段补种推送（未改动过的默认字段不反推）；
    ///   · 收藏：若云端已有记录则先做「本机 ∪ 云端」并集再回推，避免丢失第二台设备本机独有的 iCloud 收藏；若云端尚无记录且本机非空则补传。
    func setEnabled(
        _ enabled: Bool,
        currentLocalPreferences: SyncedPreferencesPayload,
        currentCanonicalFavorites: [String]?
    ) {
        isEnabled = enabled
        baselinePreferences = currentLocalPreferences
        guard enabled else {
            pendingInitialSeedPreferences = nil
            pendingInitialFavorites = nil
            return
        }

        _ = cloudStore.synchronize()
        let overrides = readRemotePreferenceOverrides(restrictingTo: nil)
        let remoteFavs = cloudStore.stringArray(forKey: Self.iCloudFavoritesKey)
        if !overrides.isEmpty || remoteFavs != nil {
            hasReceivedInitialCloudState = true
        }
        if !overrides.isEmpty {
            applyRemotePreferenceOverrides(overrides)
        }

        // 若尚未确认首次云端同步到位（本地 KVS 缓存全空且未收到 InitialSyncChange），
        // 绝不抢先写盘覆写其他设备云端键，暂存待 InitialSyncChange 到达后再安全补种/并集。
        if hasReceivedInitialCloudState {
            pendingInitialSeedPreferences = nil
            pendingInitialFavorites = nil
            seedMissingNonDefaultPreferences(from: currentLocalPreferences, remoteOverrides: overrides)
            if let remoteFavs {
                remoteCanonicalFavorites = remoteFavs
                applyInitialUnionFavorites(remoteFavs)
            } else if let currentCanonicalFavorites, !currentCanonicalFavorites.isEmpty {
                pushICloudFavoritesIfNeeded(currentCanonicalFavorites)
            }
        } else {
            pendingInitialSeedPreferences = currentLocalPreferences
            pendingInitialFavorites = currentCanonicalFavorites
        }
    }

    private func seedMissingNonDefaultPreferences(
        from localPreferences: SyncedPreferencesPayload,
        remoteOverrides: [SyncedPreferenceField: SyncedPreferenceValue]
    ) {
        // 补种云端缺失但本机相对默认值确实被用户修改过的偏好字段（全默认的新设备不会推送任何键）
        let effectiveLocal = localPreferences.applying(remoteOverrides)
        var seededAny = false
        for field in effectiveLocal.nonDefaultFields() where remoteOverrides[field] == nil {
            let key = field.kvsKey(for: deviceFamily)
            if readFieldValue(field, forKey: key) == nil {
                writeFieldValue(effectiveLocal.value(for: field), forKey: key)
                seededAny = true
            }
        }
        baselinePreferences = effectiveLocal
        if seededAny {
            _ = cloudStore.synchronize()
        }
    }

    /// 仅从云端拉取并应用当前设备类别桶内已有的键与收藏，绝不在读到 `nil` 时用默认值或空数组覆盖云端。
    func pullFromCloud() {
        guard isEnabled else { return }
        _ = cloudStore.synchronize()

        let overrides = readRemotePreferenceOverrides(restrictingTo: nil)
        if !overrides.isEmpty {
            hasReceivedInitialCloudState = true
            applyRemotePreferenceOverrides(overrides)
        }

        if let remoteFavs = cloudStore.stringArray(forKey: Self.iCloudFavoritesKey) {
            hasReceivedInitialCloudState = true
            remoteCanonicalFavorites = remoteFavs
            applyRemoteFavorites(remoteFavs)
        }
    }

    /// 差分推送：仅把相对上次基线实际发生改动的字段写入当前设备类别对应的独立 KVS 键。
    func pushPreferencesIfNeeded(_ payload: SyncedPreferencesPayload) {
        guard hasStarted, isEnabled, !isApplyingRemoteChange else { return }
        let baseline = baselinePreferences
        var wroteAny = false
        for field in SyncedPreferenceField.allCases {
            let newValue = payload.value(for: field)
            if let baseline, baseline.value(for: field) == newValue {
                continue
            }
            let key = field.kvsKey(for: deviceFamily)
            if readFieldValue(field, forKey: key) == newValue {
                continue
            }
            writeFieldValue(newValue, forKey: key)
            wroteAny = true
        }
        baselinePreferences = payload
        if wroteAny {
            _ = cloudStore.synchronize()
        }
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
        if let reason, reason == NSUbiquitousKeyValueStoreAccountChange {
            remoteCanonicalFavorites = nil
            hasReceivedInitialCloudState = false
            onAccountDidChange?()
        }
        if let reason, reason == NSUbiquitousKeyValueStoreInitialSyncChange {
            hasReceivedInitialCloudState = true
        }
        guard isEnabled else { return }
        if let reason, reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
            onQuotaViolation?()
            return
        }

        // 空数组 `[]` 视为全量复查（例如 AccountChange 下部分系统版本传空数组）
        let keySet: Set<String>? = changedKeys.flatMap { $0.isEmpty ? nil : Set($0) }
        let overrides = readRemotePreferenceOverrides(restrictingTo: keySet)
        if !overrides.isEmpty {
            hasReceivedInitialCloudState = true
            applyRemotePreferenceOverrides(overrides)
        }

        let shouldCheckFavs = keySet == nil || keySet?.contains(Self.iCloudFavoritesKey) == true
        let remoteFavs = shouldCheckFavs ? cloudStore.stringArray(forKey: Self.iCloudFavoritesKey) : nil
        if let remoteFavs {
            hasReceivedInitialCloudState = true
            remoteCanonicalFavorites = remoteFavs
            if reason == NSUbiquitousKeyValueStoreInitialSyncChange || pendingInitialFavorites != nil {
                pendingInitialFavorites = nil
                // 首次网络同步到达时做并集，防止开启同步后尚未拉取完毕期间本地新增的收藏或云端老收藏互相覆写
                applyInitialUnionFavorites(remoteFavs)
            } else {
                applyRemoteFavorites(remoteFavs)
            }
        } else if reason == NSUbiquitousKeyValueStoreInitialSyncChange,
                  let pendingFavs = pendingInitialFavorites
        {
            pendingInitialFavorites = nil
            if !pendingFavs.isEmpty {
                pushICloudFavoritesIfNeeded(pendingFavs)
            }
        }

        if hasReceivedInitialCloudState, let pendingPrefs = pendingInitialSeedPreferences {
            pendingInitialSeedPreferences = nil
            let allRemote = readRemotePreferenceOverrides(restrictingTo: nil)
            seedMissingNonDefaultPreferences(from: pendingPrefs, remoteOverrides: allRemote)
        }
    }

    private func readRemotePreferenceOverrides(
        restrictingTo keySet: Set<String>?
    ) -> [SyncedPreferenceField: SyncedPreferenceValue] {
        var result: [SyncedPreferenceField: SyncedPreferenceValue] = [:]
        for field in SyncedPreferenceField.allCases {
            let key = field.kvsKey(for: deviceFamily)
            if let keySet, !keySet.contains(key) { continue }
            if let value = readFieldValue(field, forKey: key) {
                result[field] = value
            }
        }
        return result
    }

    private func readFieldValue(_ field: SyncedPreferenceField, forKey key: String) -> SyncedPreferenceValue? {
        switch field {
        case .showsLineNumbers, .usesOLEDBlack, .opensFileLinksInNewTab, .alwaysShowTabStripOnWide:
            return cloudStore.bool(forKey: key).map(SyncedPreferenceValue.bool)
        case .lineHeightMultiple, .fontSizeOffset, .maxLineWidth:
            return cloudStore.double(forKey: key).map(SyncedPreferenceValue.double)
        case .themeRaw, .previewModeRaw, .navBehaviorRaw, .fileTreeOpenBehaviorRaw,
             .imagePasteFormatRaw, .defaultCreateLocationRaw, .copyPathStyleRaw:
            return cloudStore.string(forKey: key).map(SyncedPreferenceValue.string)
        }
    }

    private func writeFieldValue(_ value: SyncedPreferenceValue, forKey key: String) {
        switch value {
        case .bool(let v): cloudStore.set(v, forKey: key)
        case .double(let v): cloudStore.set(v, forKey: key)
        case .string(let v): cloudStore.set(v, forKey: key)
        }
    }

    private func applyRemotePreferenceOverrides(_ overrides: [SyncedPreferenceField: SyncedPreferenceValue]) {
        isApplyingRemoteChange = true
        defer { isApplyingRemoteChange = false }
        if let baseline = baselinePreferences {
            baselinePreferences = baseline.applying(overrides)
        }
        onRemotePreferenceOverridesReceived?(overrides)
    }

    private func applyRemoteFavorites(_ favorites: [String]) {
        isApplyingRemoteChange = true
        defer { isApplyingRemoteChange = false }
        onRemoteFavoritesReceived?(favorites)
    }

    private func applyInitialUnionFavorites(_ remoteFavorites: [String]) {
        guard let unionHandler = onInitialEnableFavoritesUnion else {
            applyRemoteFavorites(remoteFavorites)
            return
        }
        let mergedCanonical: [String]
        do {
            isApplyingRemoteChange = true
            defer { isApplyingRemoteChange = false }
            mergedCanonical = unionHandler(remoteFavorites)
        }
        if mergedCanonical != remoteFavorites, !mergedCanonical.isEmpty {
            pushICloudFavoritesIfNeeded(mergedCanonical)
        }
    }
}
