// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 设置与个人收藏同步的 App 接线（R1b）：系统的 KVS、外部变化通知、等云端的定时器、设备类别和账号标识。
// 什么时候合并、合并前查哪些前提、怎么写云端、基线怎么记，都在 `MarkdownCore.PreferencesSyncEngine`，这里只转发。
//   · iPhone 设置只与 iPhone 同步，iPad 设置只与 iPad 同步（按 SyncDeviceFamily 分桶，作者定 2026-12-14）；
//   · 专属 iCloud 容器内的个人收藏在所有设备间同步。

import Foundation
import MarkdownCore
import UIKit

/// 正式环境的 KVS：包装 `NSUbiquitousKeyValueStore.default`。
nonisolated final class SystemUbiquitousKeyValueStore: KeyValueCloudStoring {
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

    func string(forKey key: String) -> String? { backing.string(forKey: key) }
    func dictionary(forKey key: String) -> [String: Any]? { backing.dictionary(forKey: key) }
    func set(_ value: Bool, forKey key: String) { backing.set(value, forKey: key) }
    func set(_ value: Double, forKey key: String) { backing.set(value, forKey: key) }
    func set(_ value: String, forKey key: String) { backing.set(value, forKey: key) }
    func set(_ dictionary: [String: Any], forKey key: String) { backing.set(dictionary, forKey: key) }
    func removeObject(forKey key: String) { backing.removeObject(forKey: key) }
    var allKeys: [String] { Array(backing.dictionaryRepresentation.keys) }

    @discardableResult
    func synchronize() -> Bool { backing.synchronize() }

    var notificationObject: AnyObject? { backing }
}

/// 同步对象：持有包里的编排，挂系统通知和等云端的定时器。
final class CloudPreferencesSync {
    typealias Phase = PreferencesSyncEngine.Phase
    typealias InitialSyncChoice = PreferencesSyncEngine.InitialSyncChoice
    typealias LocalSnapshot = PreferencesSyncEngine.LocalSnapshot
    typealias Notice = PreferencesSyncEngine.Notice

    static let syncEnabledDefaultsKey = PreferencesSyncEngine.syncEnabledDefaultsKey
    static let confirmedAccountDefaultsKey = PreferencesSyncEngine.confirmedAccountDefaultsKey
    static let pendingAccountChangedNoticeDefaultsKey = PreferencesSyncEngine.pendingAccountChangedNoticeDefaultsKey
    static let preferencesBaselineDefaultsKey = PreferencesSyncEngine.preferencesBaselineDefaultsKey
    static let favoritesBaselineDefaultsKey = PreferencesSyncEngine.favoritesBaselineDefaultsKey
    static let favoriteLimitNoticedDefaultsKey = PreferencesSyncEngine.favoriteLimitNoticedDefaultsKey

    let engine: PreferencesSyncEngine
    private let cloudStore: KeyValueCloudStoring
    private let initialSyncTimeout: Duration
    private var observer: NSObjectProtocol?
    private var timeoutTask: Task<Void, Never>?

    /// 阶段变了（开关显示、要不要弹框跟着它）。
    var onPhaseChanged: (() -> Void)?
    /// KVS 上报了 Apple 账号切换（双信号入口之一，R11）：同步转给共享状态先冻结。
    var onKVSAccountChange: (() -> Void)?

    var deviceFamily: SyncDeviceFamily { engine.deviceFamily }
    var phase: Phase { engine.phase }
    var isEnabled: Bool { engine.isEnabled }
    var isAwaitingInitialSync: Bool { engine.isAwaitingInitialSync }
    var isActive: Bool { engine.isActive }
    var isApplyingRemoteChange: Bool { engine.isApplyingRemoteChange }
    var hasStarted: Bool { engine.hasStarted }
    var resolutionReason: PreferencesSyncEngine.ResolutionReason { engine.resolutionReason }
    var accountChangedAtLaunch: Bool { engine.accountChangedAtLaunch }
    var hasPendingAccountChangedNotice: Bool { engine.hasPendingAccountChangedNotice }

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
        self.initialSyncTimeout = initialSyncTimeout
        engine = PreferencesSyncEngine(
            cloudStore: cloudStore, defaults: defaults, deviceFamily: deviceFamily, accountIdentity: accountIdentity
        )
        engine.onPhaseChanged = { [weak self] in
            guard let self else { return }
            if !engine.isAwaitingInitialSync {
                timeoutTask?.cancel()
                timeoutTask = nil
            }
            onPhaseChanged?()
        }
        engine.onAwaitingInitialSync = { [weak self] in self?.scheduleInitialSyncTimeout() }
    }

    isolated deinit {
        timeoutTask?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func currentAccountIdentity() -> Data? { engine.currentAccountIdentity() }

    /// 第一次合并以前核对账号（见 `PreferencesSyncEngine.checkAccountAtLaunch`）。
    func checkAccountAtLaunch(previousIdentity: Data?) { engine.checkAccountAtLaunch(previousIdentity: previousIdentity) }

    /// 挂上系统通知；已经在同步的设备顺带合并一次。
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
        engine.start()
    }

    func enable() { engine.enable() }
    func disable() { engine.disable() }
    func resolveInitialSync(_ choice: InitialSyncChoice) { engine.resolveInitialSync(choice) }
    func startFromLocalWithoutConfirmation() { engine.startFromLocalWithoutConfirmation() }
    func clearAccountChangedNotice() { engine.clearAccountChangedNotice() }
    func noticeWasShown(_ notice: Notice) { engine.noticeWasShown(notice) }
    func pullFromCloud() { engine.pullFromCloud() }
    func localStateDidChange() { engine.localStateDidChange() }
    func identityDidChange() { engine.identityDidChange() }
    func initialSyncDidTimeOut() { engine.initialSyncDidTimeOut() }

    /// 处理系统发来的 `NSUbiquitousKeyValueStore.didChangeExternallyNotification`（同时供单元测试直接驱动）。
    func handleExternalChange(reason: Int?, changedKeys: [String]?) {
        let change: KeyValueCloudChange = switch reason {
        case NSUbiquitousKeyValueStoreAccountChange: .accountChange
        case NSUbiquitousKeyValueStoreInitialSyncChange: .initialSync
        case NSUbiquitousKeyValueStoreQuotaViolationChange: .quotaViolation
        default: .serverChange
        }
        if change == .accountChange {
            onKVSAccountChange?()
        }
        engine.handleExternalChange(change)
    }

    private func scheduleInitialSyncTimeout() {
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self, initialSyncTimeout] in
            try? await Task.sleep(for: initialSyncTimeout)
            guard !Task.isCancelled else { return }
            self?.initialSyncDidTimeOut()
        }
    }
}
