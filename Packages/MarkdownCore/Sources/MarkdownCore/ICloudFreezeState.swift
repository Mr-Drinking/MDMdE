// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// iCloud 不正常的原因（决定第五节第 8 条）。
/// 断网、iCloud 空间满、占位符没下载均不算不正常，不进入冻结。
public enum ICloudAbnormalReason: Equatable, Hashable, Sendable {
    /// 启动还没接上，或异常期间正在重新连接。
    case connecting
    /// 没登录 Apple 账号，或系统设置中未开启 iCloud。
    case notSignedIn
    /// 系统设置里关了斟酌的 iCloud 云盘。
    case driveDisabledInSystem
    /// 换了 Apple 账号。
    case accountChanged
    /// 账号标识暂时读不出（决定第五节第 7 条）。
    case identityUnreadable
    /// 容器不可用（无权限或容器解析失败）。
    case containerUnavailable
}

/// App 级 iCloud 健康状态：只有「正常」与「不正常（附原因）」两种。
public enum ICloudHealth: Equatable, Hashable, Sendable {
    case normal
    case abnormal(ICloudAbnormalReason)

    public var isNormal: Bool { self == .normal }
    public var isAbnormal: Bool { !isNormal }
    public var isConnecting: Bool { self == .abnormal(.connecting) }
}

/// 冻结恢复时的账号性质（决定第五节第 7、10 条，第九节第 1 条）。
public enum ICloudRecoveryKind: Equatable, Hashable, Sendable {
    /// 同一 Apple 账号恢复正常。
    case sameAccount
    /// 换成新的 Apple 账号后恢复正常。
    case accountChanged
}

/// 喂给冻结状态机的外部信号。App 只把系统通知和容器解析结果转成这些信号。
public enum ICloudFreezeSignal: Equatable, Sendable {
    /// 启动或异常期间重新探测中。
    case connecting
    /// 容器正常接上；`account` 为 nil 表示身份标识读不出（仍按不正常冻结）。
    case connected(account: Data?, containerPath: String)
    /// 系统明确报不可用（未登录、系统关了云盘、容器不可用、身份读不出）。
    case unavailable(ICloudAbnormalReason)
    /// `NSUbiquityIdentityDidChange` 到达。
    case identityChanged(currentAccount: Data?)
    /// `NSUbiquitousKeyValueStore` 报 `AccountChange`。
    case kvsAccountChanged(currentAccount: Data?)
    /// 用户在 App 设置里主动关掉了「使用iCloud云盘」（照旧走关闭流程，不进冻结）。
    case disabledByUser
    /// 用户在 App 设置里主动重新开启了「使用iCloud云盘」。
    case enabledByUser
    /// 断网、空间满、占位符没下载等正常波动：绝不触发冻结。
    case nonFreezingCondition
}

/// 一次信号处理后的动作指令，由 App 接线同步执行（在任何 await 之前）。
public struct ICloudFreezeTransition: Equatable, Sendable {
    /// 本次信号触发了新的同步冻结（需立刻锁写 iCloud 会话、取消下载、撤下默认文件夹询问）。
    public let shouldFreezeNow: Bool
    /// 换了 Apple 账号或容器路径变了：需要推进跨启动的备份容器代次。
    public let accountOrContainerChanged: Bool
    /// 本次信号让冻结中的 iCloud 回到正常，需展示「iCloud已恢复」（有冻结页时不自动解冻）。
    public let didRecoverAwaitingReload: Bool
    /// 冻结已经解除（例如无冻结页时自动解冻，或首次冷启动正常接上）。
    public let didBecomeUsable: Bool
    /// 本次信号属于重复的换号信号或无变化波动，调用方无需重复处理。
    public let ignored: Bool
    /// 当前冻结代次。
    public let generation: UInt64

    public init(
        shouldFreezeNow: Bool = false,
        accountOrContainerChanged: Bool = false,
        didRecoverAwaitingReload: Bool = false,
        didBecomeUsable: Bool = false,
        ignored: Bool = false,
        generation: UInt64
    ) {
        self.shouldFreezeNow = shouldFreezeNow
        self.accountOrContainerChanged = accountOrContainerChanged
        self.didRecoverAwaitingReload = didRecoverAwaitingReload
        self.didBecomeUsable = didBecomeUsable
        self.ignored = ignored
        self.generation = generation
    }
}

/// App 级 iCloud 冻结与恢复纯逻辑状态机（R11）。
public struct ICloudFreezeMachine: Equatable, Sendable {
    public struct ReloadTicket: Equatable, Sendable {
        public let generation: UInt64
        public let account: Data?
        public let accountChanged: Bool

        public init(generation: UInt64, account: Data?, accountChanged: Bool) {
            self.generation = generation
            self.account = account
            self.accountChanged = accountChanged
        }
    }

    public private(set) var health: ICloudHealth
    public private(set) var isUserDisabled: Bool
    public private(set) var isColdStartConnecting: Bool
    public private(set) var isFrozen: Bool
    public private(set) var freezeGeneration: UInt64 = 0
    public private(set) var confirmedAccount: Data?
    public private(set) var lastContainerPath: String?
    public private(set) var recoveryKind: ICloudRecoveryKind?
    public private(set) var accountChangedSinceFreeze: Bool = false
    /// 恢复横幅已进入待显示队列：仅在真正呈现过的窗口显示以后才清掉（决定第一节第 6 条）。
    public private(set) var hasPendingRecoveryBanner: Bool = false

    private let requiresReadableIdentity: Bool
    private var receivedIdentitySignalForCurrentSwitch = false
    private var receivedKVSSignalForCurrentSwitch = false

    public init(
        initiallyDisabledByUser: Bool = false,
        initiallyNormal: Bool = false,
        confirmedAccount: Data? = nil,
        lastContainerPath: String? = nil,
        requiresReadableIdentity: Bool = true
    ) {
        self.isUserDisabled = initiallyDisabledByUser
        self.isColdStartConnecting = !initiallyDisabledByUser && !initiallyNormal
        self.isFrozen = false
        self.health = initiallyNormal ? .normal : .abnormal(.connecting)
        self.confirmedAccount = confirmedAccount.flatMap { $0.isEmpty ? nil : $0 }
        self.lastContainerPath = lastContainerPath
        self.requiresReadableIdentity = requiresReadableIdentity
    }

    public var isUsable: Bool { !isUserDisabled && !isColdStartConnecting && !isFrozen && health.isNormal }
    public var canReload: Bool { !isUserDisabled && isFrozen && health.isNormal }
    public var showsRecoveryBanner: Bool { canReload }
    public var isAbnormalIncludingConnecting: Bool { !isUserDisabled && health.isAbnormal }

    private static func normalizedAccount(_ data: Data?) -> Data? {
        guard let data, !data.isEmpty else { return nil }
        return data
    }

    private mutating func enterAbnormal(
        _ reason: ICloudAbnormalReason,
        accountOrContainerChanged: Bool = false,
        forceAdvance: Bool = false
    ) -> ICloudFreezeTransition {
        let wasFrozenAndAbnormal = isFrozen && health.isAbnormal
        isColdStartConnecting = false
        isFrozen = true
        health = .abnormal(reason)
        recoveryKind = nil
        hasPendingRecoveryBanner = false
        if !wasFrozenAndAbnormal || forceAdvance {
            freezeGeneration &+= 1
            return ICloudFreezeTransition(
                shouldFreezeNow: true,
                accountOrContainerChanged: accountOrContainerChanged,
                generation: freezeGeneration
            )
        }
        return ICloudFreezeTransition(
            shouldFreezeNow: false,
            accountOrContainerChanged: accountOrContainerChanged,
            ignored: false,
            generation: freezeGeneration
        )
    }

    public mutating func apply(_ signal: ICloudFreezeSignal, hasFrozenItems: Bool = false) -> ICloudFreezeTransition {
        switch signal {
        case .nonFreezingCondition:
            return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)

        case .disabledByUser:
            isUserDisabled = true
            isColdStartConnecting = false
            isFrozen = false
            health = .abnormal(.notSignedIn)
            recoveryKind = nil
            accountChangedSinceFreeze = false
            hasPendingRecoveryBanner = false
            receivedIdentitySignalForCurrentSwitch = false
            receivedKVSSignalForCurrentSwitch = false
            lastContainerPath = nil
            return ICloudFreezeTransition(generation: freezeGeneration)

        case .enabledByUser:
            isUserDisabled = false
            isColdStartConnecting = true
            isFrozen = false
            health = .abnormal(.connecting)
            recoveryKind = nil
            accountChangedSinceFreeze = false
            hasPendingRecoveryBanner = false
            receivedIdentitySignalForCurrentSwitch = false
            receivedKVSSignalForCurrentSwitch = false
            return ICloudFreezeTransition(generation: freezeGeneration)

        case .connecting:
            guard !isUserDisabled else {
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            if isColdStartConnecting {
                health = .abnormal(.connecting)
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            if isFrozen {
                let wasRecovered = health.isNormal
                health = .abnormal(.connecting)
                recoveryKind = nil
                hasPendingRecoveryBanner = false
                if wasRecovered {
                    freezeGeneration &+= 1
                    return ICloudFreezeTransition(shouldFreezeNow: true, generation: freezeGeneration)
                }
                return ICloudFreezeTransition(ignored: false, generation: freezeGeneration)
            }
            return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)

        case .unavailable(let reason):
            guard !isUserDisabled else {
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            if reason == .accountChanged {
                accountChangedSinceFreeze = true
            }
            return enterAbnormal(reason, accountOrContainerChanged: reason == .accountChanged)

        case .identityChanged(let rawAccount):
            let current = Self.normalizedAccount(rawAccount)
            guard let current else {
                // 决定五7：账号标识读不出期间保留已确认账号，按不正常冻结。
                guard !isUserDisabled else {
                    return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
                }
                return enterAbnormal(.identityUnreadable)
            }
            guard let confirmed = confirmedAccount else {
                confirmedAccount = current
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            if SyncAccountIdentity.isSame(confirmed, current) {
                guard !isUserDisabled else {
                    return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
                }
                if isFrozen && health == .abnormal(.identityUnreadable) {
                    health = .abnormal(.connecting)
                    return ICloudFreezeTransition(ignored: false, generation: freezeGeneration)
                }
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            // 读到了与已确认不同的账号：换号。
            confirmedAccount = current
            if isUserDisabled {
                return ICloudFreezeTransition(accountOrContainerChanged: true, ignored: true, generation: freezeGeneration)
            }
            let alreadyFrozeThisSwitch = isFrozen
                && health.isAbnormal
                && accountChangedSinceFreeze
                && receivedKVSSignalForCurrentSwitch
                && !receivedIdentitySignalForCurrentSwitch
            receivedIdentitySignalForCurrentSwitch = true
            accountChangedSinceFreeze = true
            if alreadyFrozeThisSwitch {
                health = .abnormal(.accountChanged)
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            receivedKVSSignalForCurrentSwitch = false
            return enterAbnormal(.accountChanged, accountOrContainerChanged: true, forceAdvance: true)

        case .kvsAccountChanged(let rawAccount):
            if let current = Self.normalizedAccount(rawAccount) {
                if let confirmed = confirmedAccount {
                    if !SyncAccountIdentity.isSame(confirmed, current) {
                        confirmedAccount = current
                    }
                } else {
                    confirmedAccount = current
                }
            }
            if isUserDisabled {
                return ICloudFreezeTransition(accountOrContainerChanged: true, ignored: true, generation: freezeGeneration)
            }
            let alreadyFrozeThisSwitch = isFrozen
                && health.isAbnormal
                && accountChangedSinceFreeze
                && receivedIdentitySignalForCurrentSwitch
                && !receivedKVSSignalForCurrentSwitch
            receivedKVSSignalForCurrentSwitch = true
            accountChangedSinceFreeze = true
            if alreadyFrozeThisSwitch {
                health = .abnormal(.accountChanged)
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            receivedIdentitySignalForCurrentSwitch = false
            return enterAbnormal(.accountChanged, accountOrContainerChanged: true, forceAdvance: true)

        case .connected(let rawAccount, let containerPath):
            guard !isUserDisabled else {
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            let current = Self.normalizedAccount(rawAccount)
            if requiresReadableIdentity && current == nil {
                // 决定五7：即使容器地址存在，只要身份标识读不出就仍处于冻结。
                return enterAbnormal(.identityUnreadable)
            }
            var switched = accountChangedSinceFreeze
            if let current {
                if let confirmed = confirmedAccount, !SyncAccountIdentity.isSame(confirmed, current) {
                    switched = true
                }
                confirmedAccount = current
            }
            let containerChanged = lastContainerPath != nil && lastContainerPath != containerPath
            lastContainerPath = containerPath

            // 冷启动首次正常接上（且没有换号）：不算恢复，直接可用。
            if isColdStartConnecting && !isFrozen && !switched {
                isColdStartConnecting = false
                isFrozen = false
                health = .normal
                recoveryKind = nil
                accountChangedSinceFreeze = false
                hasPendingRecoveryBanner = false
                receivedIdentitySignalForCurrentSwitch = false
                receivedKVSSignalForCurrentSwitch = false
                return ICloudFreezeTransition(
                    accountOrContainerChanged: containerChanged,
                    didBecomeUsable: true,
                    generation: freezeGeneration
                )
            }

            // 原本就是正常态：只有账号或容器意外变化时才冻结。
            if !isFrozen && !isColdStartConnecting && health.isNormal {
                guard switched || containerChanged else {
                    return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
                }
                freezeGeneration &+= 1
                receivedIdentitySignalForCurrentSwitch = false
                receivedKVSSignalForCurrentSwitch = false
                if hasFrozenItems {
                    isFrozen = true
                    health = .normal
                    accountChangedSinceFreeze = switched
                    recoveryKind = switched ? .accountChanged : .sameAccount
                    hasPendingRecoveryBanner = true
                    return ICloudFreezeTransition(
                        shouldFreezeNow: true,
                        accountOrContainerChanged: true,
                        didRecoverAwaitingReload: true,
                        generation: freezeGeneration
                    )
                }
                return ICloudFreezeTransition(
                    shouldFreezeNow: true,
                    accountOrContainerChanged: true,
                    didBecomeUsable: true,
                    generation: freezeGeneration
                )
            }

            // 冻结中（或冷启动即检测到换号）回到正常。
            isColdStartConnecting = false
            health = .normal
            receivedIdentitySignalForCurrentSwitch = false
            receivedKVSSignalForCurrentSwitch = false
            accountChangedSinceFreeze = switched
            if hasFrozenItems {
                isFrozen = true
                recoveryKind = switched ? .accountChanged : .sameAccount
                hasPendingRecoveryBanner = true
                return ICloudFreezeTransition(
                    accountOrContainerChanged: switched || containerChanged,
                    didRecoverAwaitingReload: true,
                    generation: freezeGeneration
                )
            }
            isFrozen = false
            recoveryKind = nil
            accountChangedSinceFreeze = false
            hasPendingRecoveryBanner = false
            return ICloudFreezeTransition(
                accountOrContainerChanged: switched || containerChanged,
                didBecomeUsable: true,
                generation: freezeGeneration
            )
        }
    }

    public func beginReload() -> ReloadTicket? {
        guard canReload else { return nil }
        return ReloadTicket(
            generation: freezeGeneration,
            account: confirmedAccount,
            accountChanged: accountChangedSinceFreeze
        )
    }

    public mutating func finishReload(ticket: ReloadTicket) -> Bool {
        guard canReload, ticket.generation == freezeGeneration else { return false }
        isFrozen = false
        recoveryKind = nil
        accountChangedSinceFreeze = false
        hasPendingRecoveryBanner = false
        return true
    }

    /// 恢复后若最后一个冻结页已被用户关闭，自动解除整块冻结。
    public mutating func liftFreezeIfEmpty(hasFrozenItems: Bool) -> Bool {
        guard canReload, !hasFrozenItems else { return false }
        isFrozen = false
        recoveryKind = nil
        accountChangedSinceFreeze = false
        hasPendingRecoveryBanner = false
        return true
    }

    public mutating func markRecoveryBannerDisplayed() {
        hasPendingRecoveryBanner = false
    }
}
