// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

final class ICloudFreezeStateTests: XCTestCase {
    private let accountA = Data("account-A".utf8)
    private let accountB = Data("account-B".utf8)
    private let accountC = Data("account-C".utf8)
    private let containerA = "/container-A/Documents"
    private let containerB = "/container-B/Documents"

    func testColdStartConnectingToNormalIsNotRecovery() {
        var m = ICloudFreezeMachine()
        XCTAssertTrue(m.isColdStartConnecting)
        XCTAssertFalse(m.isFrozen)
        XCTAssertFalse(m.isUsable)
        XCTAssertEqual(m.health, .abnormal(.connecting))
        XCTAssertTrue(m.isAbnormalIncludingConnecting)
        XCTAssertFalse(m.showsRecoveryBanner)

        let t = m.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: true)
        XCTAssertTrue(t.didBecomeUsable)
        XCTAssertFalse(t.didRecoverAwaitingReload)
        XCTAssertFalse(t.shouldFreezeNow)
        XCTAssertTrue(m.isUsable)
        XCTAssertFalse(m.isColdStartConnecting)
        XCTAssertFalse(m.isFrozen)
        XCTAssertFalse(m.showsRecoveryBanner)
        XCTAssertFalse(m.hasPendingRecoveryBanner)
        XCTAssertEqual(m.confirmedAccount, accountA)
    }

    func testColdStartConnectingToAbnormalFreezes() {
        var m = ICloudFreezeMachine()
        let t = m.apply(.unavailable(.notSignedIn), hasFrozenItems: true)
        XCTAssertTrue(t.shouldFreezeNow)
        XCTAssertFalse(m.isColdStartConnecting)
        XCTAssertTrue(m.isFrozen)
        XCTAssertEqual(m.health, .abnormal(.notSignedIn))
        XCTAssertEqual(m.freezeGeneration, 1)
        XCTAssertFalse(m.canReload)
    }

    func testAllAbnormalReasonsFreezeAndNonFreezingConditionsDoNot() {
        let reasons: [ICloudAbnormalReason] = [
            .notSignedIn, .driveDisabledInSystem, .accountChanged, .identityUnreadable, .containerUnavailable,
        ]
        for reason in reasons {
            var m = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
            XCTAssertTrue(m.isUsable)

            // 断网、空间满、占位符没下载均不冻结
            let noop = m.apply(.nonFreezingCondition, hasFrozenItems: true)
            XCTAssertTrue(noop.ignored)
            XCTAssertFalse(noop.shouldFreezeNow)
            XCTAssertTrue(m.isUsable)
            XCTAssertFalse(m.isFrozen)

            let freeze = m.apply(.unavailable(reason), hasFrozenItems: true)
            XCTAssertTrue(freeze.shouldFreezeNow, "\(reason)")
            XCTAssertTrue(m.isFrozen, "\(reason)")
            XCTAssertEqual(m.health, .abnormal(reason))
            XCTAssertFalse(m.isUsable)
            XCTAssertGreaterThan(m.freezeGeneration, 0)
        }
    }

    func testManualDisableByUserDoesNotFreezeAndReenableIsFreshConnect() {
        var m = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        let off = m.apply(.disabledByUser)
        XCTAssertFalse(off.shouldFreezeNow)
        XCTAssertTrue(m.isUserDisabled)
        XCTAssertFalse(m.isFrozen)
        XCTAssertFalse(m.showsRecoveryBanner)
        XCTAssertFalse(m.isUsable)

        // 用户关闭期间系统不可用通知不会进入冻结横幅态
        let unavail = m.apply(.unavailable(.notSignedIn))
        XCTAssertTrue(unavail.ignored)
        XCTAssertFalse(m.isFrozen)

        // 用户重新开启：进入首次连接，接上不算恢复
        _ = m.apply(.enabledByUser)
        XCTAssertFalse(m.isUserDisabled)
        XCTAssertTrue(m.isColdStartConnecting)
        XCTAssertFalse(m.isFrozen)
        let back = m.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: true)
        XCTAssertTrue(back.didBecomeUsable)
        XCTAssertFalse(back.didRecoverAwaitingReload)
        XCTAssertTrue(m.isUsable)
    }

    func testUnreadableIdentityFreezesAndDistinguishesRecoveryVsAccountSwitch() {
        // 情形 1：读不出 -> 又读到同一账号 -> 恢复
        var same = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        let froze = same.apply(.identityChanged(currentAccount: nil), hasFrozenItems: true)
        XCTAssertTrue(froze.shouldFreezeNow)
        XCTAssertTrue(same.isFrozen)
        XCTAssertEqual(same.health, .abnormal(.identityUnreadable))
        XCTAssertEqual(same.confirmedAccount, accountA, "读不到期间不能丢掉已确认账号")

        // 即使容器回来时身份仍读不出，也不允许解除异常
        let stillUnreadable = same.apply(.connected(account: nil, containerPath: containerA), hasFrozenItems: true)
        XCTAssertFalse(stillUnreadable.didRecoverAwaitingReload)
        XCTAssertTrue(same.isFrozen)
        XCTAssertEqual(same.health, .abnormal(.identityUnreadable))

        _ = same.apply(.identityChanged(currentAccount: accountA), hasFrozenItems: true)
        let recovered = same.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: true)
        XCTAssertTrue(recovered.didRecoverAwaitingReload)
        XCTAssertFalse(recovered.accountOrContainerChanged)
        XCTAssertEqual(same.recoveryKind, .sameAccount)
        XCTAssertTrue(same.canReload)
        XCTAssertTrue(same.hasPendingRecoveryBanner)

        // 情形 2：读不出 -> 又读到另一账号 -> 换号（决定五7）
        var switched = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        _ = switched.apply(.identityChanged(currentAccount: nil), hasFrozenItems: true)
        XCTAssertEqual(switched.confirmedAccount, accountA)

        let idB = switched.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
        XCTAssertTrue(idB.accountOrContainerChanged)
        XCTAssertEqual(switched.health, .abnormal(.accountChanged))
        XCTAssertEqual(switched.confirmedAccount, accountB)
        XCTAssertTrue(switched.accountChangedSinceFreeze)

        let recoveredB = switched.apply(.connected(account: accountB, containerPath: containerB), hasFrozenItems: true)
        XCTAssertTrue(recoveredB.didRecoverAwaitingReload)
        XCTAssertEqual(switched.recoveryKind, .accountChanged)
        XCTAssertTrue(switched.canReload)
    }

    func testTwoAccountChangeSignalsInEitherOrderFreezeOnceAndDeduplicateSecond() {
        // 顺序 1：NSUbiquityIdentityDidChange 先到，KVS AccountChange 后到
        var m1 = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        let first1 = m1.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
        XCTAssertTrue(first1.shouldFreezeNow)
        XCTAssertTrue(first1.accountOrContainerChanged)
        let gen1 = m1.freezeGeneration
        let second1 = m1.apply(.kvsAccountChanged(currentAccount: accountB), hasFrozenItems: true)
        XCTAssertFalse(second1.shouldFreezeNow)
        XCTAssertTrue(second1.ignored)
        XCTAssertEqual(m1.freezeGeneration, gen1)
        XCTAssertTrue(m1.isFrozen)
        XCTAssertEqual(m1.confirmedAccount, accountB)

        // 顺序 2：KVS AccountChange 先到（此时系统 identity 可能还没更新仍为 A 或为 nil），NSUbiquityIdentityDidChange 后到
        var m2 = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        let first2 = m2.apply(.kvsAccountChanged(currentAccount: accountA), hasFrozenItems: true)
        XCTAssertTrue(first2.shouldFreezeNow)
        XCTAssertTrue(first2.accountOrContainerChanged)
        let gen2 = m2.freezeGeneration
        let second2 = m2.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
        XCTAssertFalse(second2.shouldFreezeNow)
        XCTAssertTrue(second2.ignored)
        XCTAssertEqual(m2.freezeGeneration, gen2)
        XCTAssertTrue(m2.isFrozen)
        XCTAssertEqual(m2.confirmedAccount, accountB)
        XCTAssertTrue(m2.accountChangedSinceFreeze)

        // 若未重载前又再次换到第三个账号 C，则再次推进代次
        let third = m2.apply(.identityChanged(currentAccount: accountC), hasFrozenItems: true)
        XCTAssertTrue(third.shouldFreezeNow)
        XCTAssertGreaterThan(m2.freezeGeneration, gen2)
        XCTAssertEqual(m2.confirmedAccount, accountC)
    }

    func testRecoveryBannerStaysPendingUntilMarkedDisplayedAndReloadValidatesGeneration() {
        var m = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        _ = m.apply(.unavailable(.containerUnavailable), hasFrozenItems: true)
        _ = m.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: true)
        XCTAssertTrue(m.showsRecoveryBanner)
        XCTAssertTrue(m.hasPendingRecoveryBanner, "没有窗口显示过时须留在待显示队列")

        m.markRecoveryBannerDisplayed()
        XCTAssertFalse(m.hasPendingRecoveryBanner)
        XCTAssertTrue(m.showsRecoveryBanner, "标记已显示过不等于已重新载入")

        let ticket = m.beginReload()
        XCTAssertNotNil(ticket)
        // 重载途中 iCloud 又不正常：不能完成解冻
        let brokeAgain = m.apply(.unavailable(.notSignedIn), hasFrozenItems: true)
        XCTAssertTrue(brokeAgain.shouldFreezeNow)
        XCTAssertFalse(m.finishReload(ticket: ticket!))
        XCTAssertTrue(m.isFrozen)
        XCTAssertNil(m.beginReload())

        // 再次恢复并完成重载
        _ = m.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: true)
        XCTAssertTrue(m.hasPendingRecoveryBanner)
        let freshTicket = m.beginReload()
        XCTAssertNotNil(freshTicket)
        XCTAssertTrue(m.finishReload(ticket: freshTicket!))
        XCTAssertFalse(m.isFrozen)
        XCTAssertTrue(m.isUsable)
        XCTAssertFalse(m.showsRecoveryBanner)
        XCTAssertFalse(m.hasPendingRecoveryBanner)
    }

    func testReconnectingWhileFrozenKeepsAbnormalHealthAndReloadDisabled() {
        var m = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        _ = m.apply(.unavailable(.containerUnavailable), hasFrozenItems: true)
        _ = m.apply(.connecting, hasFrozenItems: true)
        XCTAssertTrue(m.isFrozen)
        XCTAssertEqual(m.health, .abnormal(.connecting))
        XCTAssertTrue(m.isAbnormalIncludingConnecting)
        XCTAssertFalse(m.canReload)
    }

    func testRecoveryWithZeroFrozenItemsBecomesUsableDirectly() {
        var m = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        _ = m.apply(.unavailable(.notSignedIn), hasFrozenItems: false)
        XCTAssertTrue(m.isFrozen)
        let recovered = m.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: false)
        XCTAssertTrue(recovered.didBecomeUsable)
        XCTAssertFalse(recovered.didRecoverAwaitingReload)
        XCTAssertFalse(m.isFrozen)
        XCTAssertTrue(m.isUsable)
    }

    // 审计 01：未配置时的空探测待命与用户显式关闭分开；自动开启后正常响应身份消失、换号与 KVS 先到，显式关闭永不自动开启。
    func testUnconfiguredStandbyAutoEnablesAndFreezesOnSwitchWhileExplicitDisableStaysOff() {
        var standby = ICloudFreezeMachine()
        _ = standby.apply(.unconfiguredStandby)
        XCTAssertTrue(standby.isUnconfiguredStandby)
        XCTAssertFalse(standby.isUserDisabled)
        XCTAssertFalse(standby.isFrozen)
        XCTAssertFalse(standby.isUsable)

        // 待命期忽略不可用与连接中，直到自动探测发现云端文稿并连接
        XCTAssertTrue(standby.apply(.unavailable(.notSignedIn), hasFrozenItems: false).ignored)
        let autoEnabled = standby.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: false)
        XCTAssertTrue(autoEnabled.didBecomeUsable)
        XCTAssertFalse(standby.isUnconfiguredStandby)
        XCTAssertTrue(standby.isUsable)
        XCTAssertEqual(standby.confirmedAccount, accountA)

        // 自动开启后收到身份消失与换号均正常冻结
        let unreadable = standby.apply(.identityChanged(currentAccount: nil), hasFrozenItems: true)
        XCTAssertTrue(unreadable.shouldFreezeNow)
        XCTAssertTrue(standby.isFrozen)
        XCTAssertEqual(standby.confirmedAccount, accountA)

        // 自动开启后 KVS 先到同样冻结
        var standbyKVS = ICloudFreezeMachine()
        _ = standbyKVS.apply(.unconfiguredStandby)
        _ = standbyKVS.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: false)
        let kvsFroze = standbyKVS.apply(.kvsAccountChanged(currentAccount: accountA), hasFrozenItems: true)
        XCTAssertTrue(kvsFroze.shouldFreezeNow)
        XCTAssertTrue(kvsFroze.accountOrContainerChanged)
        XCTAssertTrue(standbyKVS.isFrozen)

        // 显式关闭的机器收到 .connected 仍保持关闭，绝不自动开启
        var explicitOff = ICloudFreezeMachine(initiallyDisabledByUser: true)
        let stillOff = explicitOff.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: false)
        XCTAssertTrue(stillOff.ignored)
        XCTAssertTrue(explicitOff.isUserDisabled)
        XCTAssertFalse(explicitOff.isUsable)
    }

    // 审计 07：同一轮换号的 KVS 晚到（已连接且已手动重载后）去重一次；归属不确定（nil）、再次 KVS 或真正 B→C 绝不吞掉。
    func testLateKVSAfterConnectAndReloadDeduplicatesOnceWithoutSwallowingUncertainOrThirdAccount() {
        // 情形 1：Identity 先到 → 连接 B → 完成重载 → 同一轮 KVS 晚到且实时身份确认为 B：去重不冻结
        var m = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        let f1 = m.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
        XCTAssertTrue(f1.shouldFreezeNow)
        let gen1 = m.freezeGeneration
        let conn = m.apply(.connected(account: accountB, containerPath: containerB), hasFrozenItems: true)
        XCTAssertTrue(conn.didRecoverAwaitingReload)
        let ticket = m.beginReload()
        XCTAssertNotNil(ticket)
        XCTAssertTrue(m.finishReload(ticket: ticket!))
        XCTAssertTrue(m.isUsable)

        let lateKVS = m.apply(.kvsAccountChanged(currentAccount: accountB), hasFrozenItems: true)
        XCTAssertTrue(lateKVS.ignored)
        XCTAssertFalse(lateKVS.shouldFreezeNow)
        XCTAssertFalse(lateKVS.accountOrContainerChanged)
        XCTAssertEqual(m.freezeGeneration, gen1)
        XCTAssertTrue(m.isUsable)

        // 已经消耗掉一次去重后，再收到 KVS 必须正常冻结（不能吞掉后续切号）
        let secondKVS = m.apply(.kvsAccountChanged(currentAccount: accountB), hasFrozenItems: true)
        XCTAssertTrue(secondKVS.shouldFreezeNow)
        XCTAssertGreaterThan(m.freezeGeneration, gen1)
        XCTAssertTrue(m.isFrozen)

        // 情形 2：归属不确定（currentAccount == nil）时绝不吞信号，先冻结保安全
        var mNil = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        _ = mNil.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
        _ = mNil.apply(.connected(account: accountB, containerPath: containerB), hasFrozenItems: true)
        _ = mNil.finishReload(ticket: mNil.beginReload()!)
        let uncertain = mNil.apply(.kvsAccountChanged(currentAccount: nil), hasFrozenItems: true)
        XCTAssertTrue(uncertain.shouldFreezeNow)
        XCTAssertFalse(uncertain.ignored)
        XCTAssertTrue(mNil.isFrozen)

        // 情形 3：B→C 真正再次换号（KVS 读到 C），绝不吞掉
        var mC = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        _ = mC.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
        _ = mC.apply(.connected(account: accountB, containerPath: containerB), hasFrozenItems: true)
        _ = mC.finishReload(ticket: mC.beginReload()!)
        let switchC = mC.apply(.kvsAccountChanged(currentAccount: accountC), hasFrozenItems: true)
        XCTAssertTrue(switchC.shouldFreezeNow)
        XCTAssertTrue(switchC.accountOrContainerChanged)
        XCTAssertEqual(mC.confirmedAccount, accountC)
        XCTAssertTrue(mC.isFrozen)
    }

    /// 复审06及其修复的放行方向：KVS 先报换号时，等待时限内读到原账号不算恢复；
    /// 到时限仍是原账号（只来一条通知）必须能恢复，并按换号处理；时限后晚到的配对身份仍去重。
    func testKVSFirstWithOldAccountWaitsThenRecoversAsAccountChange() {
        // 只来KVS一条通知，账号其实没变。
        var m = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        XCTAssertTrue(m.apply(.kvsAccountChanged(currentAccount: accountA), hasFrozenItems: true).shouldFreezeNow)
        let gen = m.freezeGeneration
        XCTAssertTrue(m.isAwaitingAccountDeparture)
        _ = m.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: true)
        XCTAssertFalse(m.canReload, "时限内读到原账号不能放行")
        _ = m.apply(.identityChanged(currentAccount: accountA), hasFrozenItems: true)
        XCTAssertFalse(m.canReload)
        XCTAssertFalse(m.apply(.accountDepartureWaitElapsed, hasFrozenItems: true).ignored)
        XCTAssertFalse(m.isAwaitingAccountDeparture)
        let recovered = m.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: true)
        XCTAssertTrue(recovered.didRecoverAwaitingReload)
        XCTAssertEqual(m.recoveryKind, .accountChanged)
        XCTAssertEqual(m.beginReload()?.accountChanged, true, "有改动的页重新载入后只读")
        XCTAssertEqual(m.freezeGeneration, gen)
        XCTAssertTrue(m.apply(.accountDepartureWaitElapsed, hasFrozenItems: true).ignored)

        // 恢复以后才真的换号：必须重新冻结，作废已经发出的重载凭据。
        let ticket = m.beginReload()
        let late = m.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
        XCTAssertTrue(late.shouldFreezeNow)
        XCTAssertGreaterThan(m.freezeGeneration, gen)
        XCTAssertFalse(m.finishReload(ticket: ticket!))

        // 时限已过、还没重新探测时身份通知才到：属于同一轮换号，不重复推进代次。
        var paired = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        _ = paired.apply(.kvsAccountChanged(currentAccount: accountA), hasFrozenItems: true)
        let pairedGen = paired.freezeGeneration
        _ = paired.apply(.accountDepartureWaitElapsed, hasFrozenItems: true)
        let identity = paired.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
        XCTAssertFalse(identity.shouldFreezeNow)
        XCTAssertEqual(paired.freezeGeneration, pairedGen)
        XCTAssertTrue(paired.apply(.connected(account: accountB, containerPath: containerB), hasFrozenItems: true).didRecoverAwaitingReload)
        XCTAssertEqual(paired.confirmedAccount, accountB)

        // KVS时身份读不出：照样等待，时限后读到原账号按换号恢复，读不出仍冻结。
        var unreadable = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        _ = unreadable.apply(.kvsAccountChanged(currentAccount: nil), hasFrozenItems: true)
        XCTAssertTrue(unreadable.isAwaitingAccountDeparture)
        _ = unreadable.apply(.accountDepartureWaitElapsed, hasFrozenItems: true)
        _ = unreadable.apply(.connected(account: nil, containerPath: containerA), hasFrozenItems: true)
        XCTAssertFalse(unreadable.canReload)
        _ = unreadable.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: true)
        XCTAssertTrue(unreadable.canReload)
        XCTAssertEqual(unreadable.recoveryKind, .accountChanged)
    }
}
