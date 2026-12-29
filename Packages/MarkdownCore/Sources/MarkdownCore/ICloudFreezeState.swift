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
    /// 换了 Apple 账号。
    case accountChanged
    /// 账号标识暂时读不出（决定第五节第 7 条）。
    case identityUnreadable
    /// 容器不可用（无权限或容器解析失败）。
    case containerUnavailable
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
    /// 重新核对了云盘账号，附此刻实际读到的标识。`NSUbiquityIdentityDidChange` 和 KVS 的 `AccountChange` 都只是
    /// 「去核对一次」的提醒，走同一个信号：冻不冻结只看读到的账号，不看来了几条通知、谁先到。
    case identityChanged(currentAccount: Data?)
    /// 用户在 App 设置里主动关掉了「使用iCloud云盘」（照旧走关闭流程，不进冻结）。
    case disabledByUser
    /// 尚未做过用户选择且只读探测未发现现有云端文稿：静默待命，不视作显式关闭，后续自动开启可直接转入正常态。
    case unconfiguredStandby
    /// 用户在 App 设置里主动重新开启了「使用iCloud云盘」。
    case enabledByUser
}

/// 一次信号处理后的动作指令，由 App 接线同步执行（在任何 await 之前）。
public struct ICloudFreezeTransition: Equatable, Sendable {
    /// 本次信号触发了新的同步冻结（需立刻锁写 iCloud 会话、取消下载、撤下默认文件夹询问）。
    /// 没有要等用户重新载入的页时，锁完旧容器马上就能用新的：这一项为真，状态机也已经是正常。
    public var shouldFreezeNow = false
    /// 换了 Apple 账号或容器路径变了：需要推进跨启动的备份容器代次。
    public var accountOrContainerChanged = false
    /// 当前冻结代次。
    public var generation: UInt64
}

/// App 级 iCloud 冻结与恢复纯逻辑状态机（R11）。整个 App 只有一份，在工作区里（`SessionWorkspace.iCloudFreeze`），别处都来读，不另存。
public struct ICloudFreezeMachine: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// 用户关掉了「使用iCloud云盘」。
        case off
        /// 没做过选择，也没探测到云端文稿：静默待命，以后自动开启直接进入正常。
        case standby
        /// 刚启动、刚打开开关，还没接上过。不算冻结，接上就能用，不用点「重新载入」。
        case connecting
        case normal
        /// 冻结着，iCloud 还不正常。`accountChanged`：这次冻结以来换过账号。
        case frozen(ICloudAbnormalReason, accountChanged: Bool)
        /// 冻结着，iCloud 已经恢复，等用户点「重新载入」。
        case recovered(ICloudRecoveryKind)
    }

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

    public private(set) var phase: Phase
    public private(set) var freezeGeneration: UInt64 = 0
    /// 最近一次读出来的账号。读不出期间留着，读回来才分得清是恢复还是换号。
    public private(set) var confirmedAccount: Data?
    private var lastContainerPath: String?
    private let requiresReadableIdentity: Bool

    public init(
        initiallyDisabledByUser: Bool = false,
        initiallyNormal: Bool = false,
        confirmedAccount: Data? = nil,
        lastContainerPath: String? = nil,
        requiresReadableIdentity: Bool = true
    ) {
        phase = initiallyDisabledByUser ? .off : initiallyNormal ? .normal : .connecting
        self.confirmedAccount = Self.normalizedAccount(confirmedAccount)
        self.lastContainerPath = lastContainerPath
        self.requiresReadableIdentity = requiresReadableIdentity
    }

    public var isUsable: Bool { phase == .normal }
    public var isColdStartConnecting: Bool { phase == .connecting }
    public var isFrozen: Bool { isAbnormal || canReload }
    public var canReload: Bool { recoveryKind != nil }
    public var recoveryKind: ICloudRecoveryKind? { if case .recovered(let kind) = phase { kind } else { nil } }
    /// 冻结着，还没恢复。
    public var isAbnormal: Bool { if case .frozen = phase { true } else { false } }
    public var isAbnormalIncludingConnecting: Bool { isAbnormal || isColdStartConnecting }

    /// 这次冻结以来换过账号。
    private var accountChangedSinceFreeze: Bool {
        switch phase {
        case .frozen(_, let accountChanged): accountChanged
        case .recovered(let kind): kind == .accountChanged
        case .off, .standby, .connecting, .normal: false
        }
    }

    private var unchanged: ICloudFreezeTransition { ICloudFreezeTransition(generation: freezeGeneration) }

    private static func normalizedAccount(_ data: Data?) -> Data? { data?.isEmpty == false ? data : nil }

    /// iCloud 不正常了。关着的、待命的不冻结；已经冻结着、还没恢复的只换原因，换了账号才再冻结一次。
    private mutating func freeze(_ reason: ICloudAbnormalReason, accountChanged: Bool = false) -> ICloudFreezeTransition {
        guard phase != .off, phase != .standby else { return unchanged }
        let isNew = !isAbnormal || accountChanged
        phase = .frozen(reason, accountChanged: accountChanged || accountChangedSinceFreeze)
        if isNew { freezeGeneration &+= 1 }
        return ICloudFreezeTransition(shouldFreezeNow: isNew, accountOrContainerChanged: accountChanged, generation: freezeGeneration)
    }

    /// `hasFrozenItems`：有没有要等用户点「重新载入」的页、灰着的文件树。没有的话，恢复了直接可用。
    public mutating func apply(_ signal: ICloudFreezeSignal, hasFrozenItems: Bool = false) -> ICloudFreezeTransition {
        switch signal {
        case .disabledByUser:
            (phase, lastContainerPath) = (.off, nil)
            return unchanged

        case .unconfiguredStandby:
            (phase, lastContainerPath) = (.standby, nil)
            return unchanged

        case .enabledByUser:
            phase = .connecting
            return unchanged

        case .connecting:
            // 恢复了还没重新载入又断开的，要重新冻结。正常时短暂重新探测不算。
            return isFrozen ? freeze(.connecting) : unchanged

        case .unavailable(let reason):
            return freeze(reason)

        case .identityChanged(let account):
            guard let current = Self.normalizedAccount(account) else { return freeze(.identityUnreadable) }
            guard let confirmed = confirmedAccount else {
                confirmedAccount = current
                return unchanged
            }
            if SyncAccountIdentity.isSame(confirmed, current) {
                // 账号没变：重复的、晚到的通知都到这里，不冻结也不推进代次。读回来了的，等重新接上容器。
                if case .frozen(.identityUnreadable, _) = phase { return freeze(.connecting) }
                return unchanged
            }
            confirmedAccount = current
            guard phase != .off, phase != .standby else {
                return ICloudFreezeTransition(accountOrContainerChanged: true, generation: freezeGeneration)
            }
            return freeze(.accountChanged, accountChanged: true)

        case .connected(let account, let containerPath):
            guard phase != .off else { return unchanged }
            let current = Self.normalizedAccount(account)
            // 决定五7：容器地址有了，身份标识读不出仍然算不正常。
            if requiresReadableIdentity, current == nil { return freeze(.identityUnreadable) }
            var switched = accountChangedSinceFreeze
            if let current {
                if let confirmedAccount, !SyncAccountIdentity.isSame(confirmedAccount, current) { switched = true }
                confirmedAccount = current
            }
            let changed = switched || lastContainerPath.map { $0 != containerPath } == true
            lastContainerPath = containerPath

            // 旧容器里的页还没锁过：正常着突然换了账号、换了容器，或者冷启动才发现换了号、又已经有 iCloud 的页。
            let freezesNow: Bool
            switch phase {
            case .normal:
                guard changed else { return unchanged }
                freezesNow = true
            case .connecting: freezesNow = switched && hasFrozenItems
            case .off, .standby, .frozen, .recovered: freezesNow = false
            }
            if freezesNow { freezeGeneration &+= 1 }
            let waitsForReload = hasFrozenItems && (freezesNow || isFrozen)
            phase = waitsForReload ? .recovered(switched ? .accountChanged : .sameAccount) : .normal
            return ICloudFreezeTransition(shouldFreezeNow: freezesNow, accountOrContainerChanged: changed, generation: freezeGeneration)
        }
    }

    public func beginReload() -> ReloadTicket? {
        guard let recoveryKind else { return nil }
        return ReloadTicket(generation: freezeGeneration, account: confirmedAccount, accountChanged: recoveryKind == .accountChanged)
    }

    /// 冻结着的页都处理完了，或者最后一个也关掉了：解除冻结。`ticket` 以后又冻结过的不算。
    public mutating func finishReload(ticket: ReloadTicket) -> Bool {
        guard canReload, ticket.generation == freezeGeneration else { return false }
        phase = .normal
        return true
    }
}
