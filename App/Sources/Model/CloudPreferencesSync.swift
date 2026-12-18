// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 基于 NSUbiquitousKeyValueStore 的同类设备设置同步与跨设备 iCloud 个人收藏同步：
//   · iPhone 设置只与 iPhone 同步，iPad 设置只与 iPad 同步（按 SyncDeviceFamily 分桶，作者定 2026-12-14）；
//   · 专属 iCloud 容器内的个人收藏在所有设备间同步。
// R1（2026-12-18 定，借 VS Code 设置同步）：设置每项一个键、收藏每条一个键，本机持久化一份基线，设置和收藏用同一个
// 三方合并函数（`MarkdownCore.ThreeWayMerge`）。收到云端变化、本机改了、回到前台、开关选完以后都整份合并一次，
// 全程在主线程一次做完，中间没有 `await`；合并只看规范路径，不等文件索引、不等容器接上。
// 打开开关时先确认云端有什么，两边不一样就让用户选以哪边为准；换了 Apple 账号自动关闭（作者定 2026-12-15）。

import Foundation
import MarkdownCore
import UIKit

/// 可测试的键值云存储抽象（正式环境包装 `NSUbiquitousKeyValueStore.default`，测试可注入内存实现）。
protocol KeyValueCloudStoring: AnyObject {
    func bool(forKey key: String) -> Bool?
    func double(forKey key: String) -> Double?
    func string(forKey key: String) -> String?
    func dictionary(forKey key: String) -> [String: Any]?
    func set(_ value: Bool, forKey key: String)
    func set(_ value: Double, forKey key: String)
    func set(_ value: String, forKey key: String)
    func set(_ dictionary: [String: Any], forKey key: String)
    func removeObject(forKey key: String)
    /// 本机缓存里的全部键。
    var allKeys: [String] { get }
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

    func dictionary(forKey key: String) -> [String: Any]? {
        backing.dictionary(forKey: key)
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

    func set(_ dictionary: [String: Any], forKey key: String) {
        backing.set(dictionary, forKey: key)
    }

    func removeObject(forKey key: String) {
        backing.removeObject(forKey: key)
    }

    var allKeys: [String] {
        Array(backing.dictionaryRepresentation.keys)
    }

    @discardableResult
    func synchronize() -> Bool {
        backing.synchronize()
    }

    var notificationObject: AnyObject? { backing }
}


/// 负责同类设备偏好设置与全设备 iCloud 个人收藏的键值同步：每项一个键，三方合并（R1）。
final class CloudPreferencesSync {
    /// 开关是否开着。只在进入 `.active` 时写成 true：等云端、等用户选择期间 App 被关掉，下次启动开关是关着的。
    static let syncEnabledDefaultsKey = "mdmde_syncsPreferencesWithICloud_v1"
    /// 这台设备已经和哪个 Apple 账号确认过云端状态（`ubiquityIdentityToken` 归档后的数据；当时拿不到账号标识就存空数据）。
    /// 有它且账号没变，冷启动直接进 `.active`，再开开关也不用重新等首次同步的通知（那个通知只来一次）。
    static let confirmedAccountDefaultsKey = "mdmde_prefsSyncConfirmedAccount_v1"
    /// 换了 Apple 账号、同步被自动关掉以后，还欠用户的一次提示。
    static let pendingAccountChangedNoticeDefaultsKey = "mdmde_pendingAccountChangedSyncNotice_v1"
    /// 三方合并的基线：上次合并后两边应有的状态。设置一份（只记和默认值不一样的字段）、收藏一份（按 KVS 键）；
    /// 换号、关「同步设置与个人收藏」时清空，清空以后第一次合并按并集。
    static let preferencesBaselineDefaultsKey = "mdmde_syncBaselinePreferences_v2"
    static let favoritesBaselineDefaultsKey = "mdmde_syncBaselineFavorites_v2"
    /// 同步的收藏超过上限、已经提示过；回到上限以内时清掉，下次再超过再提示。
    static let favoriteLimitNoticedDefaultsKey = "mdmde_favoriteSyncLimitNoticed_v1"

    /// 同步的生命周期。任何时刻只处在其中一个阶段，往 KVS 写东西只发生在 `.active`（以及进入 `.active` 的那一步）。
    enum Phase: Equatable {
        /// 开关关着：不读也不写。
        case disabled
        /// 刚打开开关，还没确认云端有什么：严格不写 KVS。等的这段时间里本机可能又改了设置和收藏，云端状态到了以后拿当时最新的来比。
        case awaitingInitialSync
        /// 云端状态到了，和本机此刻的状态不一样：等用户选以云端为准、以本机为准还是取消。期间仍然不写。
        case awaitingResolution
        /// 正常同步。
        case active
    }

    /// 云端和本机不一样时用户的选择。
    enum InitialSyncChoice {
        /// 这台设备改用云端的设置和收藏。
        case useCloud
        /// 云端改成这台设备的设置和收藏。
        case useLocal
        /// 不开了：开关退回关闭，两边都不动。
        case cancel
    }

    /// 本机此刻的设置与 iCloud 个人收藏。
    struct LocalSnapshot {
        var preferences: SyncedPreferencesPayload
        /// 专属 iCloud 容器里的收藏，按 KVS 键（`FavoriteEntries.syncRecords`）。
        var favorites: [String: FavoriteSyncRecord]
    }

    let deviceFamily: SyncDeviceFamily
    private let cloudStore: KeyValueCloudStoring
    private let defaults: UserDefaults
    private let accountIdentity: () -> Data?
    private let initialSyncTimeout: Duration
    private var observer: NSObjectProtocol?
    private var timeoutTask: Task<Void, Never>?

    private(set) var phase: Phase = .disabled

    /// 正在把合并结果套到本机，期间本机的改动不再触发合并。
    private(set) var isApplyingRemoteChange = false
    /// 标记是否已完成 `start()` 监听挂载，避免 `SharedAppStore.init` 给属性赋初始值期间触发合并。
    private(set) var hasStarted = false

    /// 开关显示成开着：等云端、等用户选择期间也算。
    var isEnabled: Bool { phase != .disabled }
    /// 刚打开开关、正在等云端状态（界面在开关旁边转圈）。
    var isAwaitingInitialSync: Bool { phase == .awaitingInitialSync }
    /// 正在正常同步（只有这时才往 KVS 写）。
    var isActive: Bool { phase == .active }

    /// 换号后同步被自动关闭，还没提示过用户。
    var hasPendingAccountChangedNotice: Bool {
        defaults.bool(forKey: Self.pendingAccountChangedNoticeDefaultsKey)
    }

    /// 取本机此刻的设置与收藏。每次用到都现取，不缓存。
    var localSnapshotProvider: (() -> LocalSnapshot)?
    var onPhaseChanged: (() -> Void)?
    /// 合并得出本机的设置要改：交回合并后的整套设置。
    var onApplyRemotePreferences: ((SyncedPreferencesPayload) -> Void)?
    /// 合并得出本机的 iCloud 收藏要改：键 → 改成什么。
    var onApplyRemoteFavorites: (([String: ThreeWayMerge.Change<FavoriteSyncRecord>]) -> Void)?
    /// 用户选了以云端为准：整套设置套到本机，本机的 iCloud 收藏整个换成云端的。
    var onAdoptCloudState: ((SyncedPreferencesPayload, [String: FavoriteSyncRecord]) -> Void)?
    /// KVS 报了换号：本机清掉旧账号的 iCloud 收藏（不往云端写）。
    var onAccountChanged: (() -> Void)?
    /// 等了一阵没能确认云端状态，开关已经退回关闭。
    var onInitialSyncTimedOut: (() -> Void)?
    var onQuotaViolation: (() -> Void)?
    /// 同步的收藏超过上限，超出的只留在本机（每次超过提示一次）。
    var onFavoriteLimitExceeded: (() -> Void)?

    static func currentDeviceFamily() -> SyncDeviceFamily {
        UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone
    }

    /// 当前 Apple 账号的标识（归档后的 `ubiquityIdentityToken`）；没登录或 iCloud 云盘整个关着时为 nil。
    static func currentAccountIdentity() -> Data? {
        guard let token = FileManager.default.ubiquityIdentityToken else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }

    init(
        cloudStore: KeyValueCloudStoring = SystemUbiquitousKeyValueStore(),
        defaults: UserDefaults = .standard,
        deviceFamily: SyncDeviceFamily = CloudPreferencesSync.currentDeviceFamily(),
        accountIdentity: @escaping () -> Data? = { CloudPreferencesSync.currentAccountIdentity() },
        initialSyncTimeout: Duration = .seconds(8)
    ) {
        self.cloudStore = cloudStore
        self.defaults = defaults
        self.deviceFamily = deviceFamily
        self.accountIdentity = accountIdentity
        self.initialSyncTimeout = initialSyncTimeout

        guard defaults.object(forKey: Self.syncEnabledDefaultsKey) as? Bool == true else { return }
        if let confirmed = defaults.data(forKey: Self.confirmedAccountDefaultsKey) {
            let identity = accountIdentity()
            if Self.isSameAccount(confirmed: confirmed, current: identity) {
                // 记下的标识是空的（当时没登录、iCloud 云盘整个关着，拿不到）而现在拿到了：补记上。
                // 不补的话标记一直是空的，以后 App 没在运行时换了账号，冷启动永远认不出来
                if confirmed.isEmpty, let identity {
                    defaults.set(identity, forKey: Self.confirmedAccountDefaultsKey)
                }
                phase = .active
            } else {
                // App 没在运行的时候换了 Apple 账号：和运行中收到 AccountChange 一样，关掉、清基线并记下要提示一次
                defaults.set(false, forKey: Self.syncEnabledDefaultsKey)
                defaults.removeObject(forKey: Self.confirmedAccountDefaultsKey)
                defaults.set(true, forKey: Self.pendingAccountChangedNoticeDefaultsKey)
                clearBaselines()
            }
        } else {
            // 0.3.2 及更早的版本没有这个标记：开着同步升级上来的设备一直在同步，按已经和当前账号确认过算
            defaults.set(accountIdentity() ?? Data(), forKey: Self.confirmedAccountDefaultsKey)
            phase = .active
        }
    }

    isolated deinit {
        timeoutTask?.cancel()
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - 启动与开关

    /// 启动监听；已经在同步的设备顺带合并一次。
    func start() {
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
        pullFromCloud()
    }

    /// 用户打开开关。先确认云端有什么再决定怎么开始，这之前不往 KVS 写任何东西。
    func enable() {
        guard phase == .disabled else { return }
        _ = cloudStore.synchronize()
        setPhase(.awaitingInitialSync)
        if isCloudStateConfirmedForCurrentAccount || cloudCacheHasAnyKey() {
            cloudStateDidArrive()
        } else {
            scheduleInitialSyncTimeout()
        }
    }

    /// 用户关掉开关（或在差异选择里点了取消）。云端的数据不动，本机的记录不动，基线清空。
    func disable() {
        guard isEnabled else { return }
        setPhase(.disabled)
    }

    /// 云端和本机不一样时，按用户的选择开始同步或退回关闭。
    func resolveInitialSync(_ choice: InitialSyncChoice) {
        guard phase == .awaitingResolution else { return }
        switch choice {
        case .cancel:
            setPhase(.disabled)
        case .useLocal:
            adoptLocalState(currentLocalSnapshot(), overwritingAllFields: true)
        case .useCloud:
            // 用云端此刻的状态，不用弹框时的那一份：等用户选的这段时间里云端可能又变了。云端没有的键回到默认值
            let cloudPreferences = SyncedPreferencesPayload().applying(readRemotePreferenceFields())
            let cloudFavorites = readRemoteFavorites(baseline: nil)
            saveBaselines(preferences: cloudPreferences.syncMap, favorites: cloudFavorites)
            setPhase(.active)
            isApplyingRemoteChange = true
            defer { isApplyingRemoteChange = false }
            onAdoptCloudState?(cloudPreferences, cloudFavorites)
        }
    }

    /// 超时以后用户确定云端没有要留的东西，直接拿这台设备的设置与收藏开始同步（云端状态始终没确认到）。
    /// 这时候本机缓存里要是已经有云端数据，还是照常比对，不直接盖掉。
    func startFromLocalWithoutConfirmation() {
        guard phase == .disabled else { return }
        _ = cloudStore.synchronize()
        setPhase(.awaitingInitialSync)
        if cloudCacheHasAnyKey() {
            cloudStateDidArrive()
        } else {
            markCloudStateConfirmed()
            adoptLocalState(currentLocalSnapshot(), overwritingAllFields: false)
        }
    }

    /// 换号提示已经给用户看过。
    func clearAccountChangedNotice() {
        defaults.removeObject(forKey: Self.pendingAccountChangedNoticeDefaultsKey)
    }

    /// iCloud 云盘的账号身份变了，本机已经清掉了 iCloud 收藏：收藏的基线跟着清，下一次合并按并集，
    /// 不把清掉的那几条当成用户的删除推上云端。
    func forgetFavoritesBaseline() {
        defaults.removeObject(forKey: Self.favoritesBaselineDefaultsKey)
    }

    // MARK: - 合并

    /// 回到前台等时机主动看一眼云端：已经在同步的合并一次；还在等云端的，缓存里有数据了就开始比对。
    func pullFromCloud() {
        switch phase {
        case .disabled:
            return
        case .awaitingInitialSync:
            _ = cloudStore.synchronize()
            if cloudCacheHasAnyKey() { cloudStateDidArrive() }
        case .awaitingResolution:
            _ = cloudStore.synchronize()
            refreshPendingResolution()
        case .active:
            _ = cloudStore.synchronize()
            mergeNow()
        }
    }

    /// 本机改了设置或收藏。
    func localStateDidChange() {
        mergeNow()
    }

    /// 处理系统发来的 `NSUbiquitousKeyValueStore.didChangeExternallyNotification`（同时供单元测试直接驱动）。
    /// 通知里列了哪些键不管：每次都整份合并。
    func handleExternalChange(reason: Int?, changedKeys: [String]?) {
        if reason == NSUbiquitousKeyValueStoreAccountChange {
            // 换号以后 KVS 里已经是另一个账号的数据：处理完立刻返回，绝不接着往下合并或写入
            accountDidChange()
            return
        }
        let isInitialSync = reason == NSUbiquitousKeyValueStoreInitialSyncChange
        if isInitialSync {
            // 开关关着的时候收到也记下：这个通知只来一次，以后再开开关就不用等它了
            markCloudStateConfirmed()
        }
        switch phase {
        case .disabled:
            return
        case .awaitingInitialSync:
            if isInitialSync || cloudCacheHasAnyKey() { cloudStateDidArrive() }
        case .awaitingResolution:
            refreshPendingResolution()
        case .active:
            if reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
                onQuotaViolation?()
                return
            }
            if isInitialSync {
                // 已经开始同步以后才等到首次下载（没确认就以本机开始、从备份恢复的设备）：这之前写的可能被系统丢掉了，
                // 云端的真实状态现在才到，重新比一次，不一样照样问
                cloudStateDidArrive()
                return
            }
            mergeNow()
        }
    }

    /// 等了一阵没能确认云端状态（定时器到点时调用，单元测试也直接调）。
    func initialSyncDidTimeOut() {
        guard phase == .awaitingInitialSync else { return }
        // 最后再看一眼：通知可能没来，但缓存里已经有数据了
        _ = cloudStore.synchronize()
        if cloudCacheHasAnyKey() {
            cloudStateDidArrive()
            return
        }
        setPhase(.disabled)
        onInitialSyncTimedOut?()
    }

    /// 本机、云端、基线三份合并一次：本机的改动写上云端，云端的改动套到本机，结果存作新基线。
    /// 读、算、写、存一次做完，中间不让出主线程；套到本机放在最后，回调里本机的改动不再触发合并。
    private func mergeNow() {
        guard hasStarted, isActive, !isApplyingRemoteChange else { return }
        let local = currentLocalSnapshot()
        var wroteAny = false

        // 设置：只比和默认值不一样的字段，云端没有的键按默认值算
        let preferencesBaseline = loadPreferencesBaseline()
        let remotePreferences = SyncedPreferencesPayload.syncMap(
            fromRemote: readRemotePreferenceFields(), baseline: preferencesBaseline
        )
        let preferences = ThreeWayMerge.merge(
            local: local.preferences.syncMap, remote: remotePreferences, baseline: preferencesBaseline
        )
        let defaultPreferences = SyncedPreferencesPayload()
        for (field, change) in preferences.remote {
            // 改回默认值时写默认值，不删键：还没升级的设备只认有的键
            let value = switch change {
            case .set(let value): value
            case .remove: defaultPreferences.value(for: field)
            }
            writeFieldValue(value, forKey: field.kvsKey(for: deviceFamily))
            wroteAny = true
        }

        // 收藏：每条一个键，超过上限的只留本机
        let favoritesBaseline = loadFavoritesBaseline()
        let remoteFavorites = readRemoteFavorites(baseline: favoritesBaseline)
        let (favorites, isOverLimit) = FavoriteSyncLimit.capping(
            ThreeWayMerge.merge(local: local.favorites, remote: remoteFavorites, baseline: favoritesBaseline),
            remote: remoteFavorites
        )
        for (key, change) in favorites.remote {
            switch change {
            case .set(let record): cloudStore.set(record.propertyList, forKey: key)
            case .remove: cloudStore.removeObject(forKey: key)
            }
            wroteAny = true
        }

        saveBaselines(preferences: preferences.merged, favorites: favorites.merged)
        if wroteAny { _ = cloudStore.synchronize() }

        if !preferences.local.isEmpty || !favorites.local.isEmpty {
            isApplyingRemoteChange = true
            defer { isApplyingRemoteChange = false }
            if !preferences.local.isEmpty {
                onApplyRemotePreferences?(SyncedPreferencesPayload(syncMap: preferences.merged))
            }
            if !favorites.local.isEmpty {
                onApplyRemoteFavorites?(favorites.local)
            }
        }
        noteFavoriteLimit(isOverLimit)
    }

    // MARK: - 阶段切换

    private func setPhase(_ newPhase: Phase) {
        guard newPhase != phase else { return }
        let wasActive = isActive
        phase = newPhase
        if phase != .awaitingInitialSync {
            timeoutTask?.cancel()
            timeoutTask = nil
        }
        if phase == .disabled {
            // 关同步（含取消、超时、换号）：基线清空，以后再开从比对开始
            clearBaselines()
        }
        if isActive != wasActive {
            defaults.set(isActive, forKey: Self.syncEnabledDefaultsKey)
        }
        onPhaseChanged?()
    }

    private func scheduleInitialSyncTimeout() {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self, initialSyncTimeout] in
            try? await Task.sleep(for: initialSyncTimeout)
            guard !Task.isCancelled else { return }
            self?.initialSyncDidTimeOut()
        }
    }

    /// 云端状态到了（或者这个账号早就确认过）：读出云端这一类设备的全部键和全部收藏，和本机此刻的状态比。
    private func cloudStateDidArrive() {
        markCloudStateConfirmed()
        let remotePreferences = readRemotePreferenceFields()
        let remoteFavorites = readRemoteFavorites(baseline: nil)
        let local = currentLocalSnapshot()
        let comparison = InitialSyncComparison(
            localPreferences: local.preferences,
            localCanonicalFavorites: local.favorites.values.map(\.path),
            remotePreferences: remotePreferences,
            remoteCanonicalFavorites: remoteFavorites.values.map(\.path)
        )
        if comparison.isIdentical {
            setPhase(.active)
            mergeNow()
        } else if remotePreferences.isEmpty, remoteFavorites.isEmpty {
            // 云端什么都没有：没有另一边可选，直接以这台设备的开始
            adoptLocalState(local, overwritingAllFields: false)
        } else {
            setPhase(.awaitingResolution)
        }
    }

    /// 等用户选择的时候云端又变了：按最新的重新比，碰巧变得一样了就直接开始。
    private func refreshPendingResolution() {
        guard phase == .awaitingResolution else { return }
        cloudStateDidArrive()
    }

    /// 把这台设备的设置与收藏写上云端并开始同步，结果存作基线。
    /// - Parameter overwritingAllFields: 用户明确选了以本机为准时为真，14 项全写（本机的默认值也要盖得掉云端的改动），
    ///   云端有、本机没有的收藏删掉；云端是空的时候只写和默认值不一样的键。
    ///   收藏超过上限时只写最新的那些，其余只留本机。
    private func adoptLocalState(_ local: LocalSnapshot, overwritingAllFields: Bool) {
        let defaultPreferences = SyncedPreferencesPayload()
        for field in SyncedPreferenceField.allCases {
            let value = local.preferences.value(for: field)
            if !overwritingAllFields, value == defaultPreferences.value(for: field) { continue }
            let key = field.kvsKey(for: deviceFamily)
            if readFieldValue(field, forKey: key) != value {
                writeFieldValue(value, forKey: key)
            }
        }
        let remoteFavorites = readRemoteFavorites(baseline: nil)
        var favorites = local.favorites
        let isOverLimit = favorites.count > FavoriteSyncLimit.maximum
        if isOverLimit {
            let kept = favorites.values
                .sorted { $0.addedAt != $1.addedAt ? $0.addedAt > $1.addedAt : $0.path < $1.path }
                .prefix(FavoriteSyncLimit.maximum)
            favorites = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0) })
        }
        for (key, record) in favorites where remoteFavorites[key] != record {
            cloudStore.set(record.propertyList, forKey: key)
        }
        for key in remoteFavorites.keys where favorites[key] == nil {
            cloudStore.removeObject(forKey: key)
        }
        _ = cloudStore.synchronize()
        saveBaselines(preferences: local.preferences.syncMap, favorites: favorites)
        setPhase(.active)
        noteFavoriteLimit(isOverLimit)
    }

    private func accountDidChange() {
        defaults.removeObject(forKey: Self.confirmedAccountDefaultsKey)
        clearBaselines()
        if isEnabled {
            defaults.set(true, forKey: Self.pendingAccountChangedNoticeDefaultsKey)
            setPhase(.disabled)
        }
        onAccountChanged?()
    }

    private func currentLocalSnapshot() -> LocalSnapshot {
        localSnapshotProvider?() ?? LocalSnapshot(preferences: SyncedPreferencesPayload(), favorites: [:])
    }

    private func noteFavoriteLimit(_ isOverLimit: Bool) {
        let noticed = defaults.bool(forKey: Self.favoriteLimitNoticedDefaultsKey)
        if isOverLimit, !noticed {
            defaults.set(true, forKey: Self.favoriteLimitNoticedDefaultsKey)
            onFavoriteLimitExceeded?()
        } else if !isOverLimit, noticed {
            defaults.removeObject(forKey: Self.favoriteLimitNoticedDefaultsKey)
        }
    }

    // MARK: - 基线

    private func loadPreferencesBaseline() -> [SyncedPreferenceField: SyncedPreferenceValue]? {
        guard let data = defaults.data(forKey: Self.preferencesBaselineDefaultsKey),
              let stored = try? JSONDecoder().decode([String: SyncedPreferenceValue].self, from: data)
        else { return nil }
        var baseline: [SyncedPreferenceField: SyncedPreferenceValue] = [:]
        for (raw, value) in stored {
            if let field = SyncedPreferenceField(rawValue: raw) { baseline[field] = value }
        }
        return baseline
    }

    private func loadFavoritesBaseline() -> [String: FavoriteSyncRecord]? {
        guard let data = defaults.data(forKey: Self.favoritesBaselineDefaultsKey) else { return nil }
        return try? JSONDecoder().decode([String: FavoriteSyncRecord].self, from: data)
    }

    private func saveBaselines(
        preferences: [SyncedPreferenceField: SyncedPreferenceValue], favorites: [String: FavoriteSyncRecord]
    ) {
        let stored = Dictionary(uniqueKeysWithValues: preferences.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: Self.preferencesBaselineDefaultsKey)
        }
        if let data = try? JSONEncoder().encode(favorites) {
            defaults.set(data, forKey: Self.favoritesBaselineDefaultsKey)
        }
    }

    private func clearBaselines() {
        defaults.removeObject(forKey: Self.preferencesBaselineDefaultsKey)
        defaults.removeObject(forKey: Self.favoritesBaselineDefaultsKey)
    }

    // MARK: - 账号标识

    private var isCloudStateConfirmedForCurrentAccount: Bool {
        guard let confirmed = defaults.data(forKey: Self.confirmedAccountDefaultsKey) else { return false }
        return Self.isSameAccount(confirmed: confirmed, current: accountIdentity())
    }

    private func markCloudStateConfirmed() {
        // 初始同步只说明云端状态到了。身份暂时读不到时保留上次的标识，首次确认才写空标记。
        if let identity = accountIdentity(), !identity.isEmpty {
            defaults.set(identity, forKey: Self.confirmedAccountDefaultsKey)
        } else if defaults.data(forKey: Self.confirmedAccountDefaultsKey) == nil {
            defaults.set(Data(), forKey: Self.confirmedAccountDefaultsKey)
        }
    }

    /// 记下的账号和现在的是不是同一个。两边有一边拿不到标识（没登录、iCloud 云盘整个关着）时不当成换了号：
    /// 那只说明现在看不出来，真换了号运行中会收到 AccountChange，下次启动标识对不上也会发现。
    private static func isSameAccount(confirmed: Data, current: Data?) -> Bool {
        guard !confirmed.isEmpty, let current else { return true }
        if confirmed == current { return true }
        guard let lhs = decodeIdentityToken(confirmed), let rhs = decodeIdentityToken(current) else { return false }
        return lhs.isEqual(rhs)
    }

    private static func decodeIdentityToken(_ data: Data) -> NSObjectProtocol? {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = false
        defer { unarchiver.finishDecoding() }
        return unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? NSObjectProtocol
    }

    // MARK: - 读写 KVS

    /// 本机的 KVS 缓存里有没有斟酌写过的任何键：任何一条收藏，或任何一类设备的设置。
    /// 有就说明云端数据已经下载到过这台设备，缓存可以当作云端的状态来比
    /// （只有 iPhone 写过设置时，iPad 这一类的键全是空的，但缓存同样是确认过的）。旧版的整份收藏数组不再读，不算。
    private func cloudCacheHasAnyKey() -> Bool {
        if cloudStore.allKeys.contains(where: FavoriteSyncKey.isFavoriteKey) { return true }
        for family in SyncDeviceFamily.allCases {
            for field in SyncedPreferenceField.allCases where readFieldValue(field, forKey: field.kvsKey(for: family)) != nil {
                return true
            }
        }
        return false
    }

    /// 云端这一类设备已有的设置键（原样，没有换写法）。
    private func readRemotePreferenceFields() -> [SyncedPreferenceField: SyncedPreferenceValue] {
        var result: [SyncedPreferenceField: SyncedPreferenceValue] = [:]
        for field in SyncedPreferenceField.allCases {
            if let value = readFieldValue(field, forKey: field.kvsKey(for: deviceFamily)) {
                result[field] = value
            }
        }
        return result
    }

    /// 云端的全部收藏，按键。值读不懂的（更新的版本写的、键和路径对不上）当作没变，取基线里的那一条，
    /// 免得被当成别的设备删了。
    private func readRemoteFavorites(baseline: [String: FavoriteSyncRecord]?) -> [String: FavoriteSyncRecord] {
        var result: [String: FavoriteSyncRecord] = [:]
        for key in cloudStore.allKeys where FavoriteSyncKey.isFavoriteKey(key) {
            if let record = FavoriteSyncRecord(propertyList: cloudStore.dictionary(forKey: key)), record.key == key {
                result[key] = record
            } else if let kept = baseline?[key] {
                result[key] = kept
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
}
