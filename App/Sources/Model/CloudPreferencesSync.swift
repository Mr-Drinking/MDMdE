// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 基于 NSUbiquitousKeyValueStore 的同类设备设置同步与跨设备 iCloud 个人收藏同步（作者定，2026-12-14）：
//   · iPhone 设置只与 iPhone 同步，iPad 设置只与 iPad 同步（按 SyncDeviceFamily 分桶）；
//   · 每个偏好字段独立占一个 KVS 键，且仅推送相对本机基线实际改动的键，避免多台设备改不同设置互相覆盖；
//   · 专属 iCloud 容器内的个人收藏在所有设备间同步（存储容器规范相对路径）。
// 打开开关时先确认云端有什么，两边不一样就让用户选以哪边为准；换了 Apple 账号自动关闭（作者定，2026-12-15，
// 修复重构计划 1C）。生命周期用一个显式的阶段枚举（`Phase`）表示，不再靠几个互相牵连的布尔位和待补种的快照。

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
    /// 旧客户端只识别上面的路径数组。类型单独存，不能单凭它添加或恢复收藏。
    static let favoriteFoldersKey = "mdmde_synced_icloud_favorite_folders_v1"
    var favoriteIsFolder: ((String) -> Bool?)?

    var remoteFavoriteFolders: [String] {
        guard isActive else { return [] }
        return cloudStore.stringArray(forKey: Self.favoriteFoldersKey) ?? []
    }

    /// 开关是否开着。只在进入 `.active` 时写成 true：等云端、等用户选择期间 App 被关掉，下次启动开关是关着的。
    static let syncEnabledDefaultsKey = "mdmde_syncsPreferencesWithICloud_v1"
    /// 这台设备已经和哪个 Apple 账号确认过云端状态（`ubiquityIdentityToken` 归档后的数据；当时拿不到账号标识就存空数据）。
    /// 有它且账号没变，冷启动直接进 `.active`，再开开关也不用重新等首次同步的通知（那个通知只来一次）。
    static let confirmedAccountDefaultsKey = "mdmde_prefsSyncConfirmedAccount_v1"
    /// 换了 Apple 账号、同步被自动关掉以后，还欠用户的一次提示。
    static let pendingAccountChangedNoticeDefaultsKey = "mdmde_pendingAccountChangedSyncNotice_v1"

    /// 同步的生命周期。任何时刻只处在其中一个阶段，往 KVS 写东西只发生在 `.active`（以及进入 `.active` 的那一步）。
    enum Phase: Equatable {
        /// 开关关着：不读也不写。
        case disabled
        /// 刚打开开关，还没确认云端有什么：严格不写 KVS，也不记任何本机快照。
        /// 等的这段时间里本机可能又改了设置和收藏，云端状态到了以后拿当时最新的来比。
        case awaitingInitialSync
        /// 云端状态到了，和本机此刻的状态不一样：等用户选以云端为准、以本机为准还是取消。期间仍然不写。
        case awaitingResolution(remotePreferences: [SyncedPreferenceField: SyncedPreferenceValue], remoteFavorites: [String]?)
        /// 正常同步。`remoteCanonicalFavorites` 是最近一次从云端读到（或本机写出）的收藏记录，云端还没有记录时为 nil。
        case active(remoteCanonicalFavorites: [String]?)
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
        /// 容器规范相对路径；iCloud 云盘不可用、算不出来时为 nil（这时不比收藏，也不动两边的收藏）。
        var canonicalFavorites: [String]?
    }

    let deviceFamily: SyncDeviceFamily
    private let cloudStore: KeyValueCloudStoring
    private let defaults: UserDefaults
    private let accountIdentity: () -> Data?
    private let initialSyncTimeout: Duration
    private var observer: NSObjectProtocol?
    private var timeoutTask: Task<Void, Never>?

    private(set) var phase: Phase = .disabled

    /// 正在把云端变更写回本机状态，期间禁止反向推回云端造成死循环。
    private(set) var isApplyingRemoteChange = false
    /// 标记是否已完成 `start()` 监听挂载，避免 `SharedAppStore.init` 给属性赋初始值期间触发写入。
    private(set) var hasStarted = false
    /// 最近一次已知的本机偏好快照，用于差分只推用户真正修改过的字段。
    /// 只会被换成另一份完整的快照，不会置空：空的基线会让下一次改动被当成 14 项全变了，一股脑写进云端。
    private var baselinePreferences: SyncedPreferencesPayload?

    /// 开关显示成开着：等云端、等用户选择期间也算。
    var isEnabled: Bool { phase != .disabled }
    /// 刚打开开关、正在等云端状态（界面在开关旁边转圈）。
    var isAwaitingInitialSync: Bool { phase == .awaitingInitialSync }
    /// 正在正常同步（只有这时才往 KVS 写）。
    var isActive: Bool {
        if case .active = phase { return true }
        return false
    }
    /// 云端状态已经确认过、同步已经开始。
    var hasReceivedInitialCloudState: Bool { isActive }
    /// 最近一次已知的云端收藏记录；不在 `.active` 或云端还没有记录时为 nil。
    var remoteCanonicalFavorites: [String]? {
        if case .active(let favorites) = phase { return favorites }
        return nil
    }
    /// 延迟写入必须能认出操作时的账号。暂时取不到标识时等下一次连接，不把未知当作相同。
    var favoriteAccount: Data? {
        guard isActive else { return nil }
        if let saved = defaults.data(forKey: Self.confirmedAccountDefaultsKey), !saved.isEmpty { return saved }
        return accountIdentity()
    }

    func stillUsingFavoriteAccount(_ account: Data) -> Bool {
        guard isActive, !account.isEmpty, let current = accountIdentity() else { return false }
        return Self.isSameAccount(confirmed: account, current: current)
    }

    /// 换号后同步被自动关闭，还没提示过用户。
    var hasPendingAccountChangedNotice: Bool {
        defaults.bool(forKey: Self.pendingAccountChangedNoticeDefaultsKey)
    }

    /// 取本机此刻的设置与收藏。每次用到都现取，不缓存。
    var localSnapshotProvider: (() -> LocalSnapshot)?
    var onPhaseChanged: (() -> Void)?
    var onRemotePreferenceOverridesReceived: (([SyncedPreferenceField: SyncedPreferenceValue]) -> Void)?
    var onRemoteFavoritesReceived: (([String]) -> Void)?
    /// 用户选了以云端为准：把这整套设置套到本机，用云端的收藏记录换掉本机的 iCloud 收藏（没有记录时为 nil）。
    var onAdoptCloudState: ((SyncedPreferencesPayload, [String]?) -> Void)?
    /// 等了一阵没能确认云端状态，开关已经退回关闭。
    var onInitialSyncTimedOut: (() -> Void)?
    var onQuotaViolation: (() -> Void)?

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
                phase = .active(remoteCanonicalFavorites: nil)
            } else {
                // App 没在运行的时候换了 Apple 账号：和运行中收到 AccountChange 一样，关掉并记下要提示一次
                defaults.set(false, forKey: Self.syncEnabledDefaultsKey)
                defaults.removeObject(forKey: Self.confirmedAccountDefaultsKey)
                defaults.set(true, forKey: Self.pendingAccountChangedNoticeDefaultsKey)
            }
        } else {
            // 0.3.2 及更早的版本没有这个标记：开着同步升级上来的设备一直在同步，按已经和当前账号确认过算
            defaults.set(accountIdentity() ?? Data(), forKey: Self.confirmedAccountDefaultsKey)
            phase = .active(remoteCanonicalFavorites: nil)
        }
    }

    isolated deinit {
        timeoutTask?.cancel()
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - 启动与开关

    /// 启动监听；已经在同步的设备顺带拉取一次（云端已有的键逐字段回填本机，读到 nil 不反推默认值）。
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

    /// 用户关掉开关（或在差异选择里点了取消）。云端的数据不动。
    func disable() {
        guard isEnabled else { return }
        setPhase(.disabled)
    }

    /// 云端和本机不一样时，按用户的选择开始同步或退回关闭。
    func resolveInitialSync(_ choice: InitialSyncChoice) {
        guard case .awaitingResolution = phase else { return }
        switch choice {
        case .cancel:
            setPhase(.disabled)
        case .useLocal:
            adoptLocalState(currentLocalSnapshot(), overwritingAllFields: true)
        case .useCloud:
            // 用云端此刻的状态，不用弹框时记下的那一份：等用户选的这段时间里云端可能又变了
            let remotePreferences = readRemotePreferenceOverrides(restrictingTo: nil)
            let remoteFavorites = cloudStore.stringArray(forKey: Self.iCloudFavoritesKey)
            // 云端没有的键回到默认值，不留下本机以前的改动
            let cloudPreferences = SyncedPreferencesPayload().applying(remotePreferences)
            baselinePreferences = cloudPreferences
            setPhase(.active(remoteCanonicalFavorites: remoteFavorites))
            isApplyingRemoteChange = true
            defer { isApplyingRemoteChange = false }
            onAdoptCloudState?(cloudPreferences, remoteFavorites)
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

    // MARK: - 推送与拉取

    /// 回到前台等时机主动看一眼云端：已经在同步的拉取并套用；还在等云端的，缓存里有数据了就开始比对。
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
            applyIncomingChanges(restrictingTo: nil)
        }
    }

    /// 差分推送：仅把相对上次基线实际发生改动的字段写入当前设备类别对应的独立 KVS 键。
    func pushPreferencesIfNeeded(_ payload: SyncedPreferencesPayload) {
        guard hasStarted, isActive, !isApplyingRemoteChange else { return }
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

    private func writeFavoriteRecord(_ paths: [String]) {
        let knownFolders = cloudStore.stringArray(forKey: Self.favoriteFoldersKey) ?? []
        let folders = paths.filter { path in
            favoriteIsFolder?(path) ?? FileNameCollisionRules.containsCaseInsensitively(path, in: knownFolders)
        }
        if knownFolders != folders { cloudStore.set(folders, forKey: Self.favoriteFoldersKey) }
        cloudStore.set(paths, forKey: Self.iCloudFavoritesKey)
    }

    func pushICloudFavoritesIfNeeded(_ canonicalFavorites: [String]) {
        guard hasStarted, isActive, !isApplyingRemoteChange else { return }
        if remoteCanonicalFavorites == canonicalFavorites,
           cloudStore.stringArray(forKey: Self.iCloudFavoritesKey) == canonicalFavorites
        {
            return
        }
        writeFavoriteRecord(canonicalFavorites)
        _ = cloudStore.synchronize()
        setPhase(.active(remoteCanonicalFavorites: canonicalFavorites))
    }

    /// iCloud 用不了时（本机列表里的 iCloud 收藏没和云端记录并过），把这台设备上的改动套到云端此刻的记录上再写回去，
    /// 不整份盖掉别的设备这期间的改动（修复重构计划 3E-6 补）。`applyChanges` 拿到本机缓存里此刻的收藏记录（还没有记录为 nil），
    /// 交回要写上去的记录，交回 nil 是不用写。照缓存此刻的值来套，不照 `remoteCanonicalFavorites`（最近一次处理过的通知）：
    /// 写回去盖掉的就是缓存里这一份，别的设备的改动已经进了缓存、通知还没处理的，也不会被盖掉。
    func pushICloudFavoriteChanges(_ applyChanges: ([String]?) -> [String]?) {
        guard hasStarted, isActive, !isApplyingRemoteChange else { return }
        let current = cloudStore.stringArray(forKey: Self.iCloudFavoritesKey)
        if let updated = applyChanges(current) {
            pushICloudFavoritesIfNeeded(updated)
        } else {
            // 本机要删的条目可能已在别处删掉。后续合并也要认这次读到的记录。
            setPhase(.active(remoteCanonicalFavorites: current))
        }
    }

    /// 处理系统发来的 `NSUbiquitousKeyValueStore.didChangeExternallyNotification`（同时供单元测试直接驱动）。
    func handleExternalChange(reason: Int?, changedKeys: [String]?) {
        if reason == NSUbiquitousKeyValueStoreAccountChange {
            // 换号以后 KVS 里已经是另一个账号的数据：处理完立刻返回，绝不接着往下拉取或写入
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
            // 空数组 `[]` 视为全量复查（部分系统版本传空数组）
            let keySet: Set<String>? = changedKeys.flatMap { $0.isEmpty ? nil : Set($0) }
            applyIncomingChanges(restrictingTo: keySet)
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

    // MARK: - 阶段切换

    private func setPhase(_ newPhase: Phase) {
        guard newPhase != phase else { return }
        let wasActive = isActive
        phase = newPhase
        if phase != .awaitingInitialSync {
            timeoutTask?.cancel()
            timeoutTask = nil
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

    /// 云端状态到了（或者这个账号早就确认过）：读出云端这一类设备的全部键和收藏记录，和本机此刻的状态比。
    /// 通知里列了哪些键不管：没列出来不等于云端没有，一律整份读。
    private func cloudStateDidArrive() {
        markCloudStateConfirmed()
        let remotePreferences = readRemotePreferenceOverrides(restrictingTo: nil)
        let remoteFavorites = cloudStore.stringArray(forKey: Self.iCloudFavoritesKey)
        let local = currentLocalSnapshot()
        let comparison = InitialSyncComparison(
            localPreferences: local.preferences,
            localCanonicalFavorites: local.canonicalFavorites,
            remotePreferences: remotePreferences,
            remoteCanonicalFavorites: remoteFavorites
        )
        if comparison.isIdentical {
            baselinePreferences = local.preferences
            setPhase(.active(remoteCanonicalFavorites: remoteFavorites))
        } else if remotePreferences.isEmpty, remoteFavorites == nil {
            // 云端什么都没有：没有另一边可选，直接以这台设备的开始
            adoptLocalState(local, overwritingAllFields: false)
        } else {
            setPhase(.awaitingResolution(remotePreferences: remotePreferences, remoteFavorites: remoteFavorites))
        }
    }

    /// 等用户选择的时候云端又变了：按最新的重新比，碰巧变得一样了就直接开始。
    private func refreshPendingResolution() {
        guard case .awaitingResolution = phase else { return }
        cloudStateDidArrive()
    }

    /// 把这台设备的设置与收藏写上云端并开始同步。
    /// - Parameter overwritingAllFields: 用户明确选了以本机为准时为真，14 项全写（本机的默认值也要盖得掉云端的改动）；
    ///   云端是空的时候只写和默认值不一样的键（云端没有的键本来就按默认值算）。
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
        var remoteFavorites = cloudStore.stringArray(forKey: Self.iCloudFavoritesKey)
        // 本机一条 iCloud 收藏都没有、云端也没有记录时不写空数组
        if let favorites = local.canonicalFavorites,
           remoteFavorites != favorites,
           !(favorites.isEmpty && remoteFavorites == nil)
        {
            writeFavoriteRecord(favorites)
            remoteFavorites = favorites
        }
        _ = cloudStore.synchronize()
        baselinePreferences = local.preferences
        setPhase(.active(remoteCanonicalFavorites: remoteFavorites))
    }

    private func accountDidChange() {
        defaults.removeObject(forKey: Self.confirmedAccountDefaultsKey)
        // 基线重设成本机此刻的状态，不置空
        baselinePreferences = currentLocalSnapshot().preferences
        let wasEnabled = isEnabled
        guard wasEnabled else { return }
        defaults.set(true, forKey: Self.pendingAccountChangedNoticeDefaultsKey)
        setPhase(.disabled)
    }

    private func currentLocalSnapshot() -> LocalSnapshot {
        localSnapshotProvider?()
            ?? LocalSnapshot(preferences: baselinePreferences ?? SyncedPreferencesPayload(), canonicalFavorites: nil)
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

    /// 本机的 KVS 缓存里有没有斟酌写过的任何键：收藏记录，或任何一类设备的设置。
    /// 有就说明云端数据已经下载到过这台设备，缓存可以当作云端的状态来比
    /// （只有 iPhone 写过设置时，iPad 这一类的键全是空的，但缓存同样是确认过的）。
    private func cloudCacheHasAnyKey() -> Bool {
        if cloudStore.stringArray(forKey: Self.iCloudFavoritesKey) != nil { return true }
        for family in SyncDeviceFamily.allCases {
            for field in SyncedPreferenceField.allCases where readFieldValue(field, forKey: field.kvsKey(for: family)) != nil {
                return true
            }
        }
        return false
    }

    /// 已经在同步时套用云端来的变更：云端有的键盖过本机，收藏以云端记录为准合并。
    private func applyIncomingChanges(restrictingTo keySet: Set<String>?) {
        let overrides = readRemotePreferenceOverrides(restrictingTo: keySet)
        if !overrides.isEmpty {
            applyRemotePreferenceOverrides(overrides)
        }
        let shouldCheckFavorites = keySet == nil || keySet?.contains(Self.iCloudFavoritesKey) == true
            || keySet?.contains(Self.favoriteFoldersKey) == true
        if shouldCheckFavorites, let remoteFavorites = cloudStore.stringArray(forKey: Self.iCloudFavoritesKey) {
            setPhase(.active(remoteCanonicalFavorites: remoteFavorites))
            applyRemoteFavorites(remoteFavorites)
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
}
