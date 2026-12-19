// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 设置与个人收藏同步的编排（R1 三方合并，R1b 补上同步前提；决定第六节、第一节第 5–10 条）。
// App 只做接线：系统通知、等云端的定时器、读账号标识、把结果套到界面状态上。
//
// 三方合并能安全运行靠三条前提（借 VS Code 设置同步的做法，不搬代码）：写成功以后才存基线；读不出、不确定不当成空；
// 账号一变就停、清基线。所以每次合并先查前提（账号标识、云端标记、本机读得出），再按
// 读云端 → 合并 → 刹车 → 算键数 → 先删后写 → 读回 → 改本机 → 存基线 → synchronize() 一次做完，中间不让出线程。

import Foundation

// MARK: - 存储接口

/// 键值云存储（正式环境包装 `NSUbiquitousKeyValueStore.default`，测试注入内存实现）。
public protocol KeyValueCloudStoring: AnyObject {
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
    /// 系统通知的发送者（正式环境是 `NSUbiquitousKeyValueStore`），App 用它挂监听。
    var notificationObject: AnyObject? { get }
}

/// 本机持久化（正式环境是 `UserDefaults`，随机序列测试用内存实现）。
public protocol SyncDefaultsStoring: AnyObject {
    func object(forKey defaultName: String) -> Any?
    func data(forKey defaultName: String) -> Data?
    func bool(forKey defaultName: String) -> Bool
    func set(_ value: Any?, forKey defaultName: String)
    func removeObject(forKey defaultName: String)
}

extension UserDefaults: SyncDefaultsStoring {}

/// KVS 外部变化的原因（`NSUbiquitousKeyValueStoreChangeReasonKey`，由 App 换成这里的值）。
public enum KeyValueCloudChange: Equatable, Sendable {
    case serverChange
    case initialSync
    case quotaViolation
    case accountChange
}

/// Apple 账号标识（归档后的 `ubiquityIdentityToken`）的比较。空数据表示当时认不出，由调用方先排除。
public enum SyncAccountIdentity {
    public static func isSame(_ lhs: Data, _ rhs: Data) -> Bool {
        if lhs == rhs { return true }
        guard let a = decode(lhs), let b = decode(rhs) else { return false }
        return a.isEqual(b)
    }

    private static func decode(_ data: Data) -> NSObject? {
        guard !data.isEmpty, let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = false
        defer { unarchiver.finishDecoding() }
        return unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? NSObject
    }
}

// MARK: - 同步编排

public final class PreferencesSyncEngine {
    /// 开关是否开着。只在进入 `.active` 时写成 true：等云端、等用户选择期间 App 被关掉，下次启动开关是关着的。
    public static let syncEnabledDefaultsKey = "mdmde_syncsPreferencesWithICloud_v1"
    /// 这台设备已经和哪个 Apple 账号确认过云端状态（当时拿不到账号标识就存空数据）。
    public static let confirmedAccountDefaultsKey = "mdmde_prefsSyncConfirmedAccount_v1"
    /// 换了 Apple 账号、同步被自动关掉以后，还欠用户的一次提示。
    public static let pendingAccountChangedNoticeDefaultsKey = "mdmde_pendingAccountChangedSyncNotice_v1"
    /// 基线：设置一份、收藏一份，各记账号标识和云端标记，只记读得回的内容（决定第六节第 5、14 条）。
    public static let preferencesBaselineDefaultsKey = "mdmde_syncBaselinePreferences_v3"
    public static let favoritesBaselineDefaultsKey = "mdmde_syncBaselineFavorites_v3"
    /// 这台设备存过新版基线。之后基线没了（清掉、读不出）不再按并集合并，要先比对、两边不一样就问（决定第六节第 5 条）。
    public static let baselineEstablishedDefaultsKey = "mdmde_syncBaselineEstablished_v3"
    /// 同步的收藏超过上限的提示已经在窗口里显示过；回到上限以内时清掉。
    public static let favoriteLimitNoticedDefaultsKey = "mdmde_favoriteSyncLimitNoticed_v1"
    /// 云端标记（决定第六节第 12 条）：值是随机编号。对不上说明云端被清空、被另一台设备重新设置，或换了账号。
    public static let cloudMarkerKey = "mdmde_sync_marker_v1"
    /// R1 的基线（不记账号和标记），不再读，启动时删掉。
    static let retiredDefaultsKeys = ["mdmde_syncBaselinePreferences_v2", "mdmde_syncBaselineFavorites_v2"]

    /// 同步的生命周期。往 KVS 写东西只发生在 `.active`（以及进入 `.active` 的那一步）。
    public enum Phase: Equatable, Sendable {
        /// 开关关着：不读也不写。
        case disabled
        /// 刚打开开关，还没确认云端有什么：不写 KVS。
        case awaitingInitialSync
        /// 云端和本机不一样（或一次合并要删很多）：等用户选以云端为准、以本机为准还是取消。不写。
        case awaitingResolution
        /// 正常同步。
        case active
    }

    /// 为什么在等用户选。
    public enum ResolutionReason: Equatable, Sendable {
        /// 打开开关、云端标记对不上、基线没了以后比对，两边不一样。
        case differs
        /// 一次自动合并要删很多收藏，停下来问（决定第六节第 13 条）。
        case largeDifference
    }

    public enum InitialSyncChoice: Sendable {
        /// 这台设备改用云端的设置和收藏。
        case useCloud
        /// 云端改成这台设备的设置和收藏。
        case useLocal
        /// 不开了：开关退回关闭，两边都不动。
        case cancel
    }

    /// 要给用户看的提示。App 排进待显示队列，窗口真的显示过再调 `noticeWasShown`（决定第六节第 19 条）。
    public enum Notice: Equatable, Sendable {
        /// 同步的收藏超过上限，超出的只留本机。
        case favoriteLimit
        /// KVS 空间满了（系统报了超额，或写入读回不对）。
        case quotaExceeded
    }

    /// 本机此刻的设置与 iCloud 个人收藏。
    public struct LocalSnapshot {
        public var preferences: SyncedPreferencesPayload
        /// 这个账号的 iCloud 收藏，按 KVS 键。
        public var favorites: [String: FavoriteSyncRecord]
        /// 本机的收藏和设置都读得出（决定第六节第 17 条）。读不出时这一份是空的、默认值，不能当成本机的真实状态。
        public var isReadable: Bool

        public init(preferences: SyncedPreferencesPayload, favorites: [String: FavoriteSyncRecord], isReadable: Bool = true) {
            self.preferences = preferences
            self.favorites = favorites
            self.isReadable = isReadable
        }
    }

    public struct Limits: Equatable, Sendable {
        /// 本机往云端新增收藏的软上限（决定第六节第 7 条）。
        public var favorites: Int
        /// 写完以后 KVS 的全部键数上限（系统上限 1024，留出余量；决定第六节第 15 条）。
        public var keys: Int
        /// 一次自动合并在一边删掉超过这么多条收藏就停下来问（决定第六节第 13 条）。
        public var massDeletion: Int

        public init(favorites: Int = FavoriteSyncLimit.maximum, keys: Int = 1000, massDeletion: Int = 10) {
            self.favorites = favorites
            self.keys = keys
            self.massDeletion = massDeletion
        }
    }

    public let deviceFamily: SyncDeviceFamily
    public let limits: Limits
    private let cloudStore: KeyValueCloudStoring
    private let defaults: SyncDefaultsStoring
    private let accountIdentity: () -> Data?
    private let makeMarker: () -> String

    public private(set) var phase: Phase = .disabled
    public private(set) var resolutionReason: ResolutionReason = .differs
    /// 正在把合并结果套到本机，期间本机的改动不再触发合并。
    public private(set) var isApplyingRemoteChange = false
    /// `start()` 以前不合并：App 初始化给属性赋初值时不该触发。
    public private(set) var hasStarted = false
    /// 启动时已经认出换了 Apple 账号（记下的账号和此刻的不一样）。App 据此在第一次合并前清掉旧账号的条目。
    public private(set) var accountChangedAtLaunch = false
    /// KVS 报了空间满或写入被拒：先不往云端新增，删掉一些以后恢复。只在内存里，下次启动重试。
    private var isQuotaExceeded = false
    private var quotaNoticeShown = false

    /// 取本机此刻的设置与收藏。每次用到都现取，不缓存。
    public var localSnapshotProvider: (() -> LocalSnapshot)?
    public var onPhaseChanged: (() -> Void)?
    /// 合并得出本机的设置要改：交回合并后的整套设置。
    public var onApplyRemotePreferences: ((SyncedPreferencesPayload) -> Void)?
    /// 合并得出本机的 iCloud 收藏要改：键 → 改成什么。
    public var onApplyRemoteFavorites: (([String: ThreeWayMerge.Change<FavoriteSyncRecord>]) -> Void)?
    /// 用户选了以云端为准：整套设置套到本机，本机这个账号的 iCloud 收藏整个换成云端的。
    public var onAdoptCloudState: ((SyncedPreferencesPayload, [String: FavoriteSyncRecord]) -> Void)?
    /// 确知换了 Apple 账号：本机清掉旧账号的 iCloud 收藏（不往云端写）。
    public var onAccountChanged: (() -> Void)?
    /// 本机此刻的状态已经和云端对上（比对一致、选完以哪边为准、读不出的数据按云端套用过）：本机读不出的标记可以清掉了。
    public var onLocalStateConfirmed: (() -> Void)?
    /// 开始等云端状态、而且这个账号还没确认过：App 起一个定时器，到点调 `initialSyncDidTimeOut()`。
    public var onAwaitingInitialSync: (() -> Void)?
    /// 等了一阵没能确认云端状态，开关已经退回关闭。
    public var onInitialSyncTimedOut: (() -> Void)?
    public var onNotice: ((Notice) -> Void)?

    public var isEnabled: Bool { phase != .disabled }
    public var isAwaitingInitialSync: Bool { phase == .awaitingInitialSync }
    public var isActive: Bool { phase == .active }

    public var hasPendingAccountChangedNotice: Bool {
        defaults.bool(forKey: Self.pendingAccountChangedNoticeDefaultsKey)
    }

    /// 此刻的 Apple 账号标识；认不出时为 nil。
    public func currentAccountIdentity() -> Data? {
        accountIdentity().flatMap { $0.isEmpty ? nil : $0 }
    }

    public init(
        cloudStore: KeyValueCloudStoring,
        defaults: SyncDefaultsStoring,
        deviceFamily: SyncDeviceFamily,
        accountIdentity: @escaping () -> Data?,
        limits: Limits = Limits(),
        makeMarker: @escaping () -> String = { UUID().uuidString }
    ) {
        self.cloudStore = cloudStore
        self.defaults = defaults
        self.deviceFamily = deviceFamily
        self.accountIdentity = accountIdentity
        self.limits = limits
        self.makeMarker = makeMarker
        for key in Self.retiredDefaultsKeys { defaults.removeObject(forKey: key) }

        guard defaults.object(forKey: Self.syncEnabledDefaultsKey) as? Bool == true else { return }
        let identity = currentAccountIdentity()
        if let confirmed = defaults.data(forKey: Self.confirmedAccountDefaultsKey) {
            if let identity, recordedAccounts().contains(where: { !SyncAccountIdentity.isSame($0, identity) }) {
                // App 没在运行的时候换了 Apple 账号：关掉、清基线、记下要提示一次。旧账号的条目由 App 在第一次合并前清掉
                defaults.set(false, forKey: Self.syncEnabledDefaultsKey)
                defaults.removeObject(forKey: Self.confirmedAccountDefaultsKey)
                defaults.set(true, forKey: Self.pendingAccountChangedNoticeDefaultsKey)
                clearBaselines()
                accountChangedAtLaunch = true
            } else {
                // 记下的标识是空的（当时认不出）而现在认得出：补记上，以后才认得出换号
                if confirmed.isEmpty, let identity { defaults.set(identity, forKey: Self.confirmedAccountDefaultsKey) }
                phase = .active
            }
        } else {
            // 0.3.2 及更早的版本没有这个标记：开着同步升级上来的设备一直在同步，按已经和当前账号确认过算
            defaults.set(identity ?? Data(), forKey: Self.confirmedAccountDefaultsKey)
            phase = .active
        }
    }

    // MARK: - 启动与开关

    /// 启动时、第一次合并以前核对账号。`previousIdentity` 是 App 上次见到的账号（iCloud 云盘记下的标识）：
    /// 和此刻的不一样就是 App 没在运行时换了号，按换号处理（决定第六节第 6 条：不靠两个换号信号的先后）。
    /// 结果记在 `accountChangedAtLaunch`，App 据此清掉旧账号的条目，再调 `start()`。
    public func checkAccountAtLaunch(previousIdentity: Data?) {
        guard !hasStarted, let identity = currentAccountIdentity(), let previousIdentity, !previousIdentity.isEmpty,
              !SyncAccountIdentity.isSame(previousIdentity, identity)
        else { return }
        accountDidChange()
        accountChangedAtLaunch = true
    }

    /// 开始合并：已经在同步的设备合并一次。
    public func start() {
        hasStarted = true
        pullFromCloud()
    }

    /// 用户打开开关。先确认云端有什么再决定怎么开始，这之前不往 KVS 写任何东西。
    public func enable() {
        guard phase == .disabled else { return }
        _ = cloudStore.synchronize()
        setPhase(.awaitingInitialSync)
        if isCloudStateConfirmedForCurrentAccount || cloudCacheHasAnyKey() {
            cloudStateDidArrive()
        } else {
            onAwaitingInitialSync?()
        }
    }

    /// 用户关掉开关。云端的数据不动，本机的记录不动，基线清空。
    public func disable() {
        guard isEnabled else { return }
        setPhase(.disabled)
    }

    /// 云端和本机不一样时，按用户的选择开始同步或退回关闭。
    public func resolveInitialSync(_ choice: InitialSyncChoice) {
        guard phase == .awaitingResolution else { return }
        switch choice {
        case .cancel: setPhase(.disabled)
        case .useLocal: adoptLocalState(currentLocalSnapshot(), writesDefaults: true)
        case .useCloud: adoptCloudState()
        }
    }

    /// 超时以后用户确定云端没有要留的东西，直接拿这台设备的设置与收藏开始同步。本机缓存里已经有云端数据的话照常比对。
    public func startFromLocalWithoutConfirmation() {
        guard phase == .disabled else { return }
        _ = cloudStore.synchronize()
        setPhase(.awaitingInitialSync)
        if cloudCacheHasAnyKey() {
            cloudStateDidArrive()
        } else {
            markCloudStateConfirmed()
            adoptLocalState(currentLocalSnapshot(), writesDefaults: false)
        }
    }

    public func clearAccountChangedNotice() {
        defaults.removeObject(forKey: Self.pendingAccountChangedNoticeDefaultsKey)
    }

    /// 提示已经在窗口里显示过。
    public func noticeWasShown(_ notice: Notice) {
        switch notice {
        case .favoriteLimit: defaults.set(true, forKey: Self.favoriteLimitNoticedDefaultsKey)
        case .quotaExceeded: quotaNoticeShown = true
        }
    }

    /// iCloud 云盘报了账号身份变化。认得出新账号、和记下的不一样就是换了号；认不出（没登录、iCloud 云盘关着）不算，
    /// 合并前照样核对云端标记（决定第六节第 11 条）。可以重复调用，和 KVS 的 `AccountChange` 谁先到都一样。
    public func identityDidChange() {
        guard let identity = currentAccountIdentity() else { return }
        if recordedAccounts().contains(where: { !SyncAccountIdentity.isSame($0, identity) }) {
            accountDidChange()
        }
    }

    // MARK: - 触发

    /// 回到前台时看一眼云端。
    public func pullFromCloud() {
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
            mergeNow(afterNotification: false)
        }
    }

    /// 本机改了设置或收藏。
    public func localStateDidChange() {
        mergeNow(afterNotification: false)
    }

    /// 系统发来的 `didChangeExternallyNotification`。通知里列了哪些键不管：每次都整份合并。
    public func handleExternalChange(_ change: KeyValueCloudChange) {
        switch change {
        case .accountChange:
            // 换号以后 KVS 里已经是另一个账号的数据：处理完立刻返回，绝不接着往下合并或写入
            accountDidChange()
            return
        case .quotaViolation:
            guard isEnabled else { return }
            noteQuotaExceeded()
            forgetUnconfirmedFavoritesInBaseline()
            return
        case .initialSync:
            // 开关关着的时候收到也记下：这个通知只来一次，以后再开开关就不用等它了
            markCloudStateConfirmed()
        case .serverChange:
            break
        }
        switch phase {
        case .disabled:
            return
        case .awaitingInitialSync:
            if change == .initialSync || cloudCacheHasAnyKey() { cloudStateDidArrive() }
        case .awaitingResolution:
            refreshPendingResolution()
        case .active:
            mergeNow(afterNotification: true)
        }
    }

    /// 等了一阵没能确认云端状态。
    public func initialSyncDidTimeOut() {
        guard phase == .awaitingInitialSync else { return }
        _ = cloudStore.synchronize()
        if cloudCacheHasAnyKey() {
            cloudStateDidArrive()
            return
        }
        setPhase(.disabled)
        onInitialSyncTimedOut?()
    }

    // MARK: - 合并

    /// 查前提，然后本机、云端、基线三份合并一次。
    /// - Parameter afterNotification: 由云端通知触发。读不到云端标记时，通知前当作缓存没到、等着；通知后仍没有才当作云端被清空。
    private func mergeNow(afterNotification: Bool) {
        guard hasStarted, phase == .active, !isApplyingRemoteChange else { return }
        let identity = currentAccountIdentity()
        let loaded = loadBaseline()

        // 前提一：账号。认得出时要和记下的一致；认不出时只看云端标记
        if let identity, recordedAccounts(loaded).contains(where: { !SyncAccountIdentity.isSame($0, identity) }) {
            accountDidChange()
            return
        }

        // 前提二：云端标记与基线一致
        let cloudMarker = readMarker()
        let baseline: Baseline?
        let marker: String
        switch loaded {
        case .valid(let stored):
            guard let cloudMarker else {
                if afterNotification { restartComparison() }
                return
            }
            guard cloudMarker == stored.marker else {
                restartComparison()
                return
            }
            baseline = stored
            marker = cloudMarker
        case .unreadable:
            restartComparison()
            return
        case .none:
            guard !defaults.bool(forKey: Self.baselineEstablishedDefaultsKey) else {
                restartComparison()
                return
            }
            // 升级后第一次合并：这台设备从没有过新版基线，按并集合并
            baseline = nil
            marker = cloudMarker ?? makeMarker()
        }

        // 前提三：本机读得出。读不出时以云端为准套用一次，不往云端推（决定第六节第 17 条）
        let local = currentLocalSnapshot()
        guard local.isReadable else {
            restoreUnreadableLocalState(local, marker: marker, writesMarker: cloudMarker == nil, account: identity ?? baseline?.account)
            return
        }

        // 设置：全部 14 项；云端没有的键按基线（没变）算
        let preferencesBaseline = baseline?.preferences
        let remotePreferences = SyncedPreferencesPayload.fullMap(
            fromRemote: readRemotePreferenceFields(), baseline: preferencesBaseline
        )
        let preferences = ThreeWayMerge.merge(
            local: local.preferences.fullMap, remote: remotePreferences, baseline: preferencesBaseline
        )

        // 收藏
        let favoritesBaseline = baseline?.favorites
        let remoteFavorites = readRemoteFavorites(baseline: favoritesBaseline)
        var favorites = ThreeWayMerge.merge(local: local.favorites, remote: remoteFavorites, baseline: favoritesBaseline)
        let braked = isMassDeletion(favorites, localCount: local.favorites.count, remoteCount: remoteFavorites.count)

        var plan = WritePlan()
        if cloudMarker == nil { plan.marker = marker }
        let defaultPreferences = SyncedPreferencesPayload()
        for (field, change) in preferences.remote {
            // 斟酌不删设置键：改回默认值时写默认值（还没升级的设备只认有的键）
            let value = switch change {
            case .set(let value): value
            case .remove: defaultPreferences.value(for: field)
            }
            // 没有基线时云端缺的键不补默认值：缓存可能还没到齐，补上会盖掉别的设备在服务器上的值
            if preferencesBaseline == nil, remotePreferences[field] == nil, value == defaultPreferences.value(for: field) {
                continue
            }
            plan.preferences[field] = value
        }
        var isOverLimit = false
        if !braked {
            let capped = FavoriteSyncLimit.capping(favorites, remote: remoteFavorites, maximum: limits.favorites)
            favorites = capped.result
            isOverLimit = capped.isOverLimit
            for (key, change) in favorites.remote {
                switch change {
                case .set(let record): plan.favoriteSets[key] = record
                case .remove: plan.favoriteRemovals.insert(key)
                }
            }
            let dropped = fitToKeyBudget(&plan)
            for key in dropped {
                favorites.remote[key] = nil
                favorites.merged[key] = nil
            }
            if !dropped.isEmpty, !isQuotaExceeded { isOverLimit = true }
        }

        // 先删后写，读回
        let wrote = execute(plan)
        let markerVerified = readMarker() == marker
        let verifiedPreferences = verifiedPreferenceBaseline(
            merged: preferences.merged, written: plan.preferences, old: preferencesBaseline
        )
        let verifiedFavorites = braked
            ? (favoritesBaseline ?? [:])
            : verifiedFavoriteBaseline(merged: favorites.merged, plan: plan, old: favoritesBaseline)

        // 改本机
        if !preferences.local.isEmpty || (!braked && !favorites.local.isEmpty) {
            isApplyingRemoteChange = true
            if !preferences.local.isEmpty {
                onApplyRemotePreferences?(SyncedPreferencesPayload(syncMap: preferences.merged))
            }
            if !braked, !favorites.local.isEmpty {
                onApplyRemoteFavorites?(favorites.local)
            }
            isApplyingRemoteChange = false
        }

        // 存基线：标记读不回就不存，下次照样按这次之前的基线合并
        if markerVerified {
            saveBaseline(Baseline(
                account: identity ?? baseline?.account ?? confirmedAccount(),
                marker: marker,
                preferences: verifiedPreferences,
                favorites: verifiedFavorites
            ))
            if let identity, defaults.data(forKey: Self.confirmedAccountDefaultsKey)?.isEmpty != false {
                defaults.set(identity, forKey: Self.confirmedAccountDefaultsKey)
            }
        }
        if wrote { _ = cloudStore.synchronize() }

        if braked {
            resolutionReason = .largeDifference
            setPhase(.awaitingResolution)
        } else {
            noteFavoriteLimit(isOverLimit)
        }
    }

    /// 本机的收藏或设置读不出：以云端为准套用一次。云端有的键套到本机，本机独有的留着（下一次正常合并再推上去），
    /// 这次不往云端写内容；云端没有标记时只写标记。基线记云端此刻的状态。
    private func restoreUnreadableLocalState(_ local: LocalSnapshot, marker: String, writesMarker: Bool, account: Data?) {
        let remotePreferences = SyncedPreferencesPayload.fullMap(fromRemote: readRemotePreferenceFields(), baseline: nil)
        let remoteFavorites = readRemoteFavorites(baseline: nil)
        if writesMarker {
            cloudStore.set(marker, forKey: Self.cloudMarkerKey)
            guard readMarker() == marker else {
                noteQuotaExceeded()
                return
            }
            _ = cloudStore.synchronize()
        }
        let localPreferences = local.preferences.fullMap
        let preferenceChanges = remotePreferences.filter { localPreferences[$0.key] != $0.value }
        var favoriteChanges: [String: ThreeWayMerge.Change<FavoriteSyncRecord>] = [:]
        for (key, record) in remoteFavorites where local.favorites[key] != record {
            favoriteChanges[key] = .set(record)
        }
        isApplyingRemoteChange = true
        if !preferenceChanges.isEmpty {
            onApplyRemotePreferences?(local.preferences.applying(remotePreferences))
        }
        if !favoriteChanges.isEmpty {
            onApplyRemoteFavorites?(favoriteChanges)
        }
        isApplyingRemoteChange = false
        saveBaseline(Baseline(
            account: account ?? confirmedAccount(), marker: marker, preferences: remotePreferences, favorites: remoteFavorites
        ))
        onLocalStateConfirmed?()
    }

    /// 系统报了空间满：服务器可能拒了已经写进本机缓存的新增。基线里有、缓存里此刻没有的收藏先从基线去掉，
    /// 下次合并它们算本机新增（重试），不会被当成别的设备删的（决定第六节第 14 条）。代价是这一刻还没合并进来的
    /// 远端删除会被当成本机新增推回去：宁可少删，不可误删。
    private func forgetUnconfirmedFavoritesInBaseline() {
        guard case .valid(var baseline) = loadBaseline() else { return }
        let present = Set(cloudStore.allKeys)
        let kept = baseline.favorites.filter { present.contains($0.key) }
        guard kept.count != baseline.favorites.count else { return }
        baseline.favorites = kept
        saveBaseline(baseline)
    }

    /// 基线不能用了（云端标记对不上、读不到标记且通知已到、基线读不出或清空过）：清掉基线，重新比对，不一样就问。
    private func restartComparison() {
        clearBaselines()
        cloudStateDidArrive()
    }

    /// 一次合并要删很多收藏：在一边删掉超过门槛，或删光那一边的全部（2 条及以上）。
    private func isMassDeletion(
        _ result: ThreeWayMerge.Result<String, FavoriteSyncRecord>, localCount: Int, remoteCount: Int
    ) -> Bool {
        let localRemovals = result.local.values.filter { $0 == .remove }.count
        let remoteRemovals = result.remote.values.filter { $0 == .remove }.count
        func isMass(_ removals: Int, of total: Int) -> Bool {
            removals > limits.massDeletion || (removals >= 2 && removals == total)
        }
        return isMass(localRemovals, of: localCount) || isMass(remoteRemovals, of: remoteCount)
    }

    // MARK: - 写云端

    private struct WritePlan {
        var marker: String?
        var preferences: [SyncedPreferenceField: SyncedPreferenceValue] = [:]
        var favoriteSets: [String: FavoriteSyncRecord] = [:]
        var favoriteRemovals: Set<String> = []

        var isEmpty: Bool { marker == nil && preferences.isEmpty && favoriteSets.isEmpty && favoriteRemovals.isEmpty }
    }

    /// 按 KVS 里的全部键（含设置、标记、旧版本留下的键）算出写完以后的键数，超过上限就少加收藏，从最早收藏的开始让出。
    /// 空间已满时一条也不新增。交回让出的键。
    private func fitToKeyBudget(_ plan: inout WritePlan) -> [String] {
        let existing = Set(cloudStore.allKeys)
        var count = existing.count - plan.favoriteRemovals.filter(existing.contains).count
        if plan.marker != nil, !existing.contains(Self.cloudMarkerKey) { count += 1 }
        count += plan.preferences.keys.filter { !existing.contains($0.kvsKey(for: deviceFamily)) }.count
        let additions = plan.favoriteSets.values
            .filter { !existing.contains($0.key) }
            .sorted { $0.addedAt != $1.addedAt ? $0.addedAt > $1.addedAt : $0.path < $1.path }
        let room = isQuotaExceeded ? 0 : max(0, limits.keys - count)
        let dropped = additions.dropFirst(room).map(\.key)
        for key in dropped { plan.favoriteSets[key] = nil }
        return dropped
    }

    /// 先删后写（决定第六节第 15 条）。新加的收藏从新到旧写，写不进时先保住新的。
    private func execute(_ plan: WritePlan) -> Bool {
        guard !plan.isEmpty else { return false }
        for key in plan.favoriteRemovals.sorted() { cloudStore.removeObject(forKey: key) }
        if !plan.favoriteRemovals.isEmpty { isQuotaExceeded = false }
        if let marker = plan.marker { cloudStore.set(marker, forKey: Self.cloudMarkerKey) }
        for (field, value) in plan.preferences.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            writeFieldValue(value, forKey: field.kvsKey(for: deviceFamily))
        }
        let sets = plan.favoriteSets.values.sorted { $0.addedAt != $1.addedAt ? $0.addedAt > $1.addedAt : $0.path < $1.path }
        for record in sets { cloudStore.set(record.propertyList, forKey: record.key) }
        return true
    }

    /// 写过的设置键读回：读回的和要写的一样才按合并结果记；不一样记读回的，读不到沿用旧基线。
    private func verifiedPreferenceBaseline(
        merged: [SyncedPreferenceField: SyncedPreferenceValue],
        written: [SyncedPreferenceField: SyncedPreferenceValue],
        old: [SyncedPreferenceField: SyncedPreferenceValue]?
    ) -> [SyncedPreferenceField: SyncedPreferenceValue] {
        var result = merged
        var refused = false
        for (field, value) in written {
            let readback = readFieldValue(field, forKey: field.kvsKey(for: deviceFamily))
                .flatMap { SyncedPreferencesPayload.normalizedValue($0, for: field) }
            guard readback != value else { continue }
            refused = true
            result[field] = readback ?? old?[field]
        }
        if refused { noteQuotaExceeded() }
        return result
    }

    /// 写过、删过的收藏键读回（决定第六节第 14 条）：读回的和要写的一样才按合并结果记；被拒的新增不进基线，
    /// 下次合并它仍算本机新增；没删掉的按云端此刻的记，下次接着删。
    private func verifiedFavoriteBaseline(
        merged: [String: FavoriteSyncRecord], plan: WritePlan, old: [String: FavoriteSyncRecord]?
    ) -> [String: FavoriteSyncRecord] {
        var result = merged
        var refused = false
        for key in plan.favoriteRemovals.union(plan.favoriteSets.keys) {
            let raw = cloudStore.dictionary(forKey: key)
            let readback = FavoriteSyncRecord(propertyList: raw).flatMap { $0.key == key ? $0 : nil }
            let intended = plan.favoriteSets[key]
            guard readback != intended else { continue }
            refused = true
            if raw == nil {
                result[key] = nil
            } else {
                result[key] = readback ?? old?[key]
            }
        }
        if refused { noteQuotaExceeded() }
        return result
    }

    // MARK: - 阶段切换

    private func setPhase(_ newPhase: Phase) {
        guard newPhase != phase else { return }
        let wasActive = isActive
        phase = newPhase
        if phase == .disabled {
            // 关同步（含取消、超时、换号）：基线清空，以后再开从比对开始
            clearBaselines()
            isQuotaExceeded = false
        }
        if isActive != wasActive {
            defaults.set(isActive, forKey: Self.syncEnabledDefaultsKey)
        }
        onPhaseChanged?()
    }

    /// 云端状态到了（或者这个账号早就确认过、基线不能用了）：读出云端这一类设备的全部键和全部收藏，和本机此刻的状态比。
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
            guard let marker = ensureMarker() else {
                noteQuotaExceeded()
                return
            }
            // 两边一样：本机这一份就是基线。收藏的收藏时间、大小写若不同，下一次合并以云端的为准
            saveBaseline(Baseline(
                account: currentAccountIdentity() ?? confirmedAccount(),
                marker: marker,
                preferences: local.preferences.fullMap,
                favorites: local.favorites
            ))
            setPhase(.active)
            onLocalStateConfirmed?()
            mergeNow(afterNotification: false)
        } else if remotePreferences.isEmpty, remoteFavorites.isEmpty {
            // 云端什么都没有：没有另一边可选，直接以这台设备的开始
            adoptLocalState(local, writesDefaults: false)
        } else {
            if phase != .awaitingResolution { resolutionReason = .differs }
            setPhase(.awaitingResolution)
        }
    }

    /// 等用户选择的时候云端又变了：按最新的重新比，碰巧变得一样了就直接开始。问的理由不变。
    private func refreshPendingResolution() {
        guard phase == .awaitingResolution else { return }
        cloudStateDidArrive()
    }

    /// 以本机为准：先算键数，先删掉本机没有的，再写本机有的；读回以后只把读得回的记进基线（决定第六节第 6、14、15 条）。
    /// 收藏超过上限时只写最新的那些，其余只留本机。
    /// - Parameter writesDefaults: 用户明确选了以本机为准时为真，14 项全写（本机的默认值也要盖得掉云端的改动）；
    ///   云端是空的、直接以本机开始时只写和默认值不一样的键（缓存可能没到齐，不拿默认值盖别的设备的值）。
    private func adoptLocalState(_ local: LocalSnapshot, writesDefaults: Bool) {
        let cloudMarker = readMarker()
        let marker = cloudMarker ?? makeMarker()
        var plan = WritePlan()
        if cloudMarker == nil { plan.marker = marker }
        let defaultPreferences = SyncedPreferencesPayload()
        for field in SyncedPreferenceField.allCases {
            let value = local.preferences.value(for: field)
            let remote = readFieldValue(field, forKey: field.kvsKey(for: deviceFamily))
                .flatMap { SyncedPreferencesPayload.normalizedValue($0, for: field) }
            if !writesDefaults, remote == nil, value == defaultPreferences.value(for: field) { continue }
            if remote != value { plan.preferences[field] = value }
        }
        // 云端有、本机没有的删掉；两边都有的保留（只改成本机的值）；本机独有的按上限从新到旧加，上限只管新增，
        // 不为了腾位子删掉云端已有、本机也有的收藏（别的设备会把它当成删除）
        let remoteFavorites = readRemoteFavorites(baseline: nil)
        plan.favoriteRemovals = Set(remoteFavorites.keys).subtracting(local.favorites.keys)
        let shared = local.favorites.filter { remoteFavorites[$0.key] != nil }
        let additions = local.favorites.values
            .filter { remoteFavorites[$0.key] == nil }
            .sorted { $0.addedAt != $1.addedAt ? $0.addedAt > $1.addedAt : $0.path < $1.path }
            .prefix(max(0, limits.favorites - shared.count))
        var target = shared
        for record in additions { target[record.key] = record }
        var isOverLimit = target.count < local.favorites.count
        for (key, record) in target where remoteFavorites[key] != record { plan.favoriteSets[key] = record }
        let dropped = fitToKeyBudget(&plan)
        for key in dropped { target[key] = nil }
        if !dropped.isEmpty, !isQuotaExceeded { isOverLimit = true }

        let wrote = execute(plan)
        if wrote { _ = cloudStore.synchronize() }
        guard readMarker() == marker else {
            noteQuotaExceeded()
            return
        }
        saveBaseline(Baseline(
            account: currentAccountIdentity() ?? confirmedAccount(),
            marker: marker,
            preferences: verifiedPreferenceBaseline(merged: local.preferences.fullMap, written: plan.preferences, old: nil),
            favorites: verifiedFavoriteBaseline(merged: target, plan: plan, old: nil)
        ))
        setPhase(.active)
        onLocalStateConfirmed?()
        noteFavoriteLimit(isOverLimit)
    }

    /// 以云端为准：云端的设置套到本机（云端没有的键回到默认值），本机这个账号的 iCloud 收藏换成云端的。
    private func adoptCloudState() {
        let cloudPreferences = SyncedPreferencesPayload().applying(readRemotePreferenceFields())
        let cloudFavorites = readRemoteFavorites(baseline: nil)
        guard let marker = ensureMarker() else {
            noteQuotaExceeded()
            return
        }
        saveBaseline(Baseline(
            account: currentAccountIdentity() ?? confirmedAccount(),
            marker: marker,
            preferences: cloudPreferences.fullMap,
            favorites: cloudFavorites
        ))
        setPhase(.active)
        isApplyingRemoteChange = true
        onAdoptCloudState?(cloudPreferences, cloudFavorites)
        isApplyingRemoteChange = false
        onLocalStateConfirmed?()
    }

    private func accountDidChange() {
        defaults.removeObject(forKey: Self.confirmedAccountDefaultsKey)
        clearBaselines()
        if isEnabled {
            defaults.set(true, forKey: Self.pendingAccountChangedNoticeDefaultsKey)
            setPhase(.disabled)
        }
        isQuotaExceeded = false
        onAccountChanged?()
    }

    private func currentLocalSnapshot() -> LocalSnapshot {
        localSnapshotProvider?() ?? LocalSnapshot(preferences: SyncedPreferencesPayload(), favorites: [:])
    }

    // MARK: - 提示

    private func noteFavoriteLimit(_ isOverLimit: Bool) {
        let noticed = defaults.bool(forKey: Self.favoriteLimitNoticedDefaultsKey)
        if isOverLimit, !noticed {
            onNotice?(.favoriteLimit)
        } else if !isOverLimit, noticed {
            defaults.removeObject(forKey: Self.favoriteLimitNoticedDefaultsKey)
        }
    }

    private func noteQuotaExceeded() {
        isQuotaExceeded = true
        if !quotaNoticeShown { onNotice?(.quotaExceeded) }
    }

    // MARK: - 基线

    struct Baseline {
        var account: Data?
        var marker: String
        var preferences: [SyncedPreferenceField: SyncedPreferenceValue]
        var favorites: [String: FavoriteSyncRecord]
    }

    enum LoadedBaseline {
        case none
        case valid(Baseline)
        /// 存了但读不出、两份对不上：读不出不等于没有，不能当成没有基线去取并集。
        case unreadable
    }

    private struct StoredPreferences: Codable {
        var account: Data?
        var marker: String
        var values: [String: SyncedPreferenceValue]
    }

    private struct StoredFavorites: Codable {
        var account: Data?
        var marker: String
        var records: [String: FavoriteSyncRecord]
    }

    func loadBaseline() -> LoadedBaseline {
        let preferencesData = defaults.data(forKey: Self.preferencesBaselineDefaultsKey)
        let favoritesData = defaults.data(forKey: Self.favoritesBaselineDefaultsKey)
        if preferencesData == nil, favoritesData == nil { return .none }
        guard let preferencesData, let favoritesData,
              let preferences = try? JSONDecoder().decode(StoredPreferences.self, from: preferencesData),
              let favorites = try? JSONDecoder().decode(StoredFavorites.self, from: favoritesData),
              preferences.marker == favorites.marker, !preferences.marker.isEmpty
        else { return .unreadable }
        var values: [SyncedPreferenceField: SyncedPreferenceValue] = [:]
        for (raw, value) in preferences.values {
            if let field = SyncedPreferenceField(rawValue: raw) { values[field] = value }
        }
        let account = [preferences.account, favorites.account].compactMap { $0 }.first { !$0.isEmpty }
        return .valid(Baseline(account: account, marker: preferences.marker, preferences: values, favorites: favorites.records))
    }

    private func saveBaseline(_ baseline: Baseline) {
        let account = baseline.account.flatMap { $0.isEmpty ? nil : $0 }
        let preferences = StoredPreferences(
            account: account,
            marker: baseline.marker,
            values: Dictionary(uniqueKeysWithValues: baseline.preferences.map { ($0.key.rawValue, $0.value) })
        )
        let favorites = StoredFavorites(account: account, marker: baseline.marker, records: baseline.favorites)
        guard let preferencesData = try? JSONEncoder().encode(preferences),
              let favoritesData = try? JSONEncoder().encode(favorites)
        else { return }
        defaults.set(preferencesData, forKey: Self.preferencesBaselineDefaultsKey)
        defaults.set(favoritesData, forKey: Self.favoritesBaselineDefaultsKey)
        defaults.set(true, forKey: Self.baselineEstablishedDefaultsKey)
    }

    private func clearBaselines() {
        defaults.removeObject(forKey: Self.preferencesBaselineDefaultsKey)
        defaults.removeObject(forKey: Self.favoritesBaselineDefaultsKey)
    }

    // MARK: - 账号标识

    private func confirmedAccount() -> Data? {
        defaults.data(forKey: Self.confirmedAccountDefaultsKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// 记下的账号：基线里的和确认过的（认得出的那些）。
    private func recordedAccounts(_ loaded: LoadedBaseline? = nil) -> [Data] {
        var accounts: [Data] = []
        if case .valid(let baseline) = loaded ?? loadBaseline(), let account = baseline.account { accounts.append(account) }
        if let confirmed = confirmedAccount() { accounts.append(confirmed) }
        return accounts
    }

    private var isCloudStateConfirmedForCurrentAccount: Bool {
        guard let confirmed = defaults.data(forKey: Self.confirmedAccountDefaultsKey) else { return false }
        guard !confirmed.isEmpty, let identity = currentAccountIdentity() else { return true }
        return SyncAccountIdentity.isSame(confirmed, identity)
    }

    private func markCloudStateConfirmed() {
        // 初始同步只说明云端状态到了。身份暂时读不到时保留上次的标识，首次确认才写空标记
        if let identity = currentAccountIdentity() {
            defaults.set(identity, forKey: Self.confirmedAccountDefaultsKey)
        } else if defaults.data(forKey: Self.confirmedAccountDefaultsKey) == nil {
            defaults.set(Data(), forKey: Self.confirmedAccountDefaultsKey)
        }
    }

    // MARK: - 读写 KVS

    private func readMarker() -> String? {
        cloudStore.string(forKey: Self.cloudMarkerKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// 云端已有标记就沿用，没有就写一个并读回核对（写标记前调用方已确认云端状态到了）。
    private func ensureMarker() -> String? {
        if let existing = readMarker() { return existing }
        let marker = makeMarker()
        cloudStore.set(marker, forKey: Self.cloudMarkerKey)
        guard readMarker() == marker else { return nil }
        _ = cloudStore.synchronize()
        return marker
    }

    /// 本机的 KVS 缓存里有没有斟酌写过的任何键：标记、任何一条收藏，或任何一类设备的设置。
    private func cloudCacheHasAnyKey() -> Bool {
        if readMarker() != nil { return true }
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
            if let value = readFieldValue(field, forKey: field.kvsKey(for: deviceFamily)) { result[field] = value }
        }
        return result
    }

    /// 云端的全部收藏，按键。值读不懂的（更新的版本写的、键和路径对不上）当作没变，取基线里的那一条。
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
