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
    /// KVS 报换号后等满时限，云盘身份仍未变成别的账号。之后读到原账号就按换号恢复，不再一直等配对通知。
    case accountDepartureWaitElapsed
    /// 用户在 App 设置里主动关掉了「使用iCloud云盘」（照旧走关闭流程，不进冻结）。
    case disabledByUser
    /// 尚未做过用户选择且只读探测未发现现有云端文稿：静默待命，不视作显式关闭，后续自动开启可直接转入正常态。
    case unconfiguredStandby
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
    /// 未做过手动选择且探测为空时的静默待命态（区分于用户显式关闭）。
    public private(set) var isUnconfiguredStandby: Bool = false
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
    /// 同一轮换号中 Identity 先到、尚未收到配对 KVS 通知时的目标账号（跨连接完成与手动重载保留去重）。
    private var pendingLateKVSMatchingAccount: Data?
    /// KVS先报换号时，云盘标识可能仍属于原账号。等待时限内，原账号的解析成功不能作为换号完成的证据。
    private var awaitingDepartureFrom: Data?
    /// 等待时限已过：原账号可以按换号恢复，但晚到的配对身份通知仍去重。
    private var departureWaitElapsed = false

    /// KVS 报了换号，云盘身份还停在原账号或读不出。App 据此安排等待时限（`accountDepartureWaitElapsed`）。
    public var isAwaitingAccountDeparture: Bool { awaitingDepartureFrom != nil && !departureWaitElapsed }

    private func stillPreviousAccount(_ current: Data?) -> Bool {
        guard let previous = awaitingDepartureFrom else { return false }
        guard let current else { return true }
        return SyncAccountIdentity.isSame(previous, current)
    }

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

    public var isUsable: Bool { !isUserDisabled && !isUnconfiguredStandby && !isColdStartConnecting && !isFrozen && health.isNormal }
    public var canReload: Bool { !isUserDisabled && !isUnconfiguredStandby && isFrozen && health.isNormal }
    public var showsRecoveryBanner: Bool { canReload }
    public var isAbnormalIncludingConnecting: Bool { !isUserDisabled && !isUnconfiguredStandby && health.isAbnormal }
    /// 本轮换号已由 KVS 先触发，正等待配对的 `NSUbiquityIdentityDidChange` 去重收敛。
    public var isAwaitingPairedIdentitySignal: Bool {
        isFrozen && health.isAbnormal && accountChangedSinceFreeze
            && receivedKVSSignalForCurrentSwitch && !receivedIdentitySignalForCurrentSwitch
    }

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

        case .accountDepartureWaitElapsed:
            // 只有KVS一条通知、账号其实没变时，不能一直冻结。恢复仍按换号处理：有改动的页重新载入后只读。
            guard isAwaitingAccountDeparture else {
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            departureWaitElapsed = true
            return ICloudFreezeTransition(ignored: false, generation: freezeGeneration)

        case .disabledByUser:
            awaitingDepartureFrom = nil
            isUserDisabled = true
            isUnconfiguredStandby = false
            isColdStartConnecting = false
            isFrozen = false
            health = .abnormal(.notSignedIn)
            recoveryKind = nil
            accountChangedSinceFreeze = false
            hasPendingRecoveryBanner = false
            receivedIdentitySignalForCurrentSwitch = false
            receivedKVSSignalForCurrentSwitch = false
            pendingLateKVSMatchingAccount = nil
            lastContainerPath = nil
            return ICloudFreezeTransition(generation: freezeGeneration)

        case .unconfiguredStandby:
            awaitingDepartureFrom = nil
            isUserDisabled = false
            isUnconfiguredStandby = true
            isColdStartConnecting = false
            isFrozen = false
            health = .abnormal(.notSignedIn)
            recoveryKind = nil
            accountChangedSinceFreeze = false
            hasPendingRecoveryBanner = false
            receivedIdentitySignalForCurrentSwitch = false
            receivedKVSSignalForCurrentSwitch = false
            pendingLateKVSMatchingAccount = nil
            lastContainerPath = nil
            return ICloudFreezeTransition(generation: freezeGeneration)

        case .enabledByUser:
            awaitingDepartureFrom = nil
            isUserDisabled = false
            isUnconfiguredStandby = false
            isColdStartConnecting = true
            isFrozen = false
            health = .abnormal(.connecting)
            recoveryKind = nil
            accountChangedSinceFreeze = false
            hasPendingRecoveryBanner = false
            receivedIdentitySignalForCurrentSwitch = false
            receivedKVSSignalForCurrentSwitch = false
            pendingLateKVSMatchingAccount = nil
            return ICloudFreezeTransition(generation: freezeGeneration)

        case .connecting:
            guard !isUserDisabled, !isUnconfiguredStandby else {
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
            guard !isUserDisabled, !isUnconfiguredStandby else {
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            if reason == .accountChanged {
                accountChangedSinceFreeze = true
            }
            return enterAbnormal(
                reason,
                accountOrContainerChanged: reason == .accountChanged,
                forceAdvance: reason == .accountChanged
            )

        case .identityChanged(let rawAccount):
            let current = Self.normalizedAccount(rawAccount)
            guard let current else {
                // 身份暂缺仍保留已确认账号和可能晚到的配对通知。
                guard !isUserDisabled, !isUnconfiguredStandby else {
                    return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
                }
                return enterAbnormal(.identityUnreadable)
            }
            if stillPreviousAccount(current) {
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            guard let confirmed = confirmedAccount else {
                confirmedAccount = current
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            if SyncAccountIdentity.isSame(confirmed, current) {
                guard !isUserDisabled, !isUnconfiguredStandby else {
                    return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
                }
                if isAwaitingPairedIdentitySignal {
                    receivedIdentitySignalForCurrentSwitch = true
                    pendingLateKVSMatchingAccount = nil
                    health = .abnormal(.accountChanged)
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
            if isUserDisabled || isUnconfiguredStandby {
                pendingLateKVSMatchingAccount = nil
                return ICloudFreezeTransition(accountOrContainerChanged: true, ignored: true, generation: freezeGeneration)
            }
            let alreadyFrozeThisSwitch = isAwaitingPairedIdentitySignal && awaitingDepartureFrom != nil
            awaitingDepartureFrom = nil
            receivedIdentitySignalForCurrentSwitch = true
            accountChangedSinceFreeze = true
            if alreadyFrozeThisSwitch {
                pendingLateKVSMatchingAccount = nil
                health = .abnormal(.accountChanged)
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            receivedKVSSignalForCurrentSwitch = false
            pendingLateKVSMatchingAccount = current
            return enterAbnormal(.accountChanged, accountOrContainerChanged: true, forceAdvance: true)

        case .kvsAccountChanged(let rawAccount):
            let current = Self.normalizedAccount(rawAccount)
            if isUserDisabled || isUnconfiguredStandby {
                if let current {
                    confirmedAccount = current
                }
                pendingLateKVSMatchingAccount = nil
                return ICloudFreezeTransition(accountOrContainerChanged: true, ignored: true, generation: freezeGeneration)
            }
            // 情况 1：仍在本轮换号冻结中（尚未恢复），Identity 先到、KVS 后到且未切到第三个账号。
            let sameAsConfirmedForCurrentFreeze = current == nil
                || confirmedAccount == nil
                || SyncAccountIdentity.isSame(confirmedAccount!, current!)
            let alreadyFrozeThisSwitch = isFrozen
                && health.isAbnormal
                && accountChangedSinceFreeze
                && receivedIdentitySignalForCurrentSwitch
                && !receivedKVSSignalForCurrentSwitch
                && sameAsConfirmedForCurrentFreeze
            if alreadyFrozeThisSwitch {
                receivedKVSSignalForCurrentSwitch = true
                pendingLateKVSMatchingAccount = nil
                health = .abnormal(.accountChanged)
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            // 情况 2：Identity 先到并已完成连接或重载，同一轮换号的 KVS 晚到且实时身份确认为同一目标账号。
            // 若实时身份读不出（nil）或已变成第三个账号（B→C），不吞信号，立即冻结保安全。
            if let pending = pendingLateKVSMatchingAccount,
               let current,
               let confirmed = confirmedAccount,
               SyncAccountIdentity.isSame(pending, current),
               SyncAccountIdentity.isSame(confirmed, current)
            {
                pendingLateKVSMatchingAccount = nil
                receivedKVSSignalForCurrentSwitch = true
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            if isAwaitingPairedIdentitySignal, awaitingDepartureFrom != nil {
                if let current, !stillPreviousAccount(current) {
                    confirmedAccount = current
                    awaitingDepartureFrom = nil
                }
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            pendingLateKVSMatchingAccount = nil
            awaitingDepartureFrom = sameAsConfirmedForCurrentFreeze ? confirmedAccount : nil
            departureWaitElapsed = false
            if let current { confirmedAccount = current }
            receivedKVSSignalForCurrentSwitch = true
            receivedIdentitySignalForCurrentSwitch = false
            accountChangedSinceFreeze = true
            return enterAbnormal(.accountChanged, accountOrContainerChanged: true, forceAdvance: true)

        case .connected(let rawAccount, let containerPath):
            guard !isUserDisabled else {
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            let current = Self.normalizedAccount(rawAccount)
            if isUnconfiguredStandby {
                if requiresReadableIdentity && current == nil {
                    return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
                }
                var switched = false
                if let current {
                    if let confirmed = confirmedAccount, !SyncAccountIdentity.isSame(confirmed, current) {
                        switched = true
                    }
                    confirmedAccount = current
                }
                let containerChanged = lastContainerPath != nil && lastContainerPath != containerPath
                isUnconfiguredStandby = false
                isColdStartConnecting = false
                isFrozen = false
                health = .normal
                recoveryKind = nil
                accountChangedSinceFreeze = false
                hasPendingRecoveryBanner = false
                receivedIdentitySignalForCurrentSwitch = false
                receivedKVSSignalForCurrentSwitch = false
                pendingLateKVSMatchingAccount = nil
                lastContainerPath = containerPath
                return ICloudFreezeTransition(
                    accountOrContainerChanged: switched || containerChanged,
                    didBecomeUsable: true,
                    generation: freezeGeneration
                )
            }
            if requiresReadableIdentity && current == nil {
                // 决定五7：即使容器地址存在，只要身份标识读不出就仍处于冻结。
                return enterAbnormal(.identityUnreadable)
            }
            if stillPreviousAccount(current) && !departureWaitElapsed {
                health = .abnormal(.accountChanged)
                return ICloudFreezeTransition(ignored: true, generation: freezeGeneration)
            }
            awaitingDepartureFrom = nil
            departureWaitElapsed = false
            var switched = accountChangedSinceFreeze
            if let current {
                if let confirmed = confirmedAccount, !SyncAccountIdentity.isSame(confirmed, current) {
                    switched = true
                }
                confirmedAccount = current
                if let pending = pendingLateKVSMatchingAccount, !SyncAccountIdentity.isSame(pending, current) {
                    pendingLateKVSMatchingAccount = nil
                }
            } else {
                pendingLateKVSMatchingAccount = nil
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
