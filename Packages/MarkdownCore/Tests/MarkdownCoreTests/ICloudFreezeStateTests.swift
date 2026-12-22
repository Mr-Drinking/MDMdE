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

    /// 身份通知和 KVS 都只是「去核对一次」。读到新账号就冻结，同一个账号再来几条都不重复冻结。
    func testTwoAccountChangeSignalsInEitherOrderFreezeOnceAndDeduplicateSecond() {
        var m1 = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        let first1 = m1.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
        XCTAssertTrue(first1.shouldFreezeNow)
        XCTAssertTrue(first1.accountOrContainerChanged)
        let gen1 = m1.freezeGeneration
        let second1 = m1.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
        XCTAssertFalse(second1.shouldFreezeNow)
        XCTAssertTrue(second1.ignored)
        XCTAssertEqual(m1.freezeGeneration, gen1)
        XCTAssertTrue(m1.isFrozen)
        XCTAssertEqual(m1.confirmedAccount, accountB)

        // 第一条到的时候标识还是原账号：不冻结。变了以后再来一条才冻结。
        var m2 = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        let early = m2.apply(.identityChanged(currentAccount: accountA), hasFrozenItems: true)
        XCTAssertTrue(early.ignored)
        XCTAssertTrue(m2.isUsable)
        let second2 = m2.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
        XCTAssertTrue(second2.shouldFreezeNow)
        XCTAssertTrue(second2.accountOrContainerChanged)
        let gen2 = m2.freezeGeneration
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

        // 自动开启后来了通知：账号没变不冻结，变了照样冻结
        var standbyKVS = ICloudFreezeMachine()
        _ = standbyKVS.apply(.unconfiguredStandby)
        _ = standbyKVS.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: false)
        XCTAssertTrue(standbyKVS.apply(.identityChanged(currentAccount: accountA), hasFrozenItems: true).ignored)
        XCTAssertTrue(standbyKVS.isUsable)
        let kvsFroze = standbyKVS.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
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

    /// 换号并接上以后，这一轮剩下的通知不管从哪条路来、晚多久、来几条，都不再冻结（审计07、三审1）。
    func testLateNoticesAfterSwitchNeverFreezeAgain() {
        enum Route: CaseIterable { case notice, probe, signOutThenIn, coldStart }
        for route in Route.allCases {
            var m = route == .coldStart
                ? ICloudFreezeMachine(confirmedAccount: accountA)
                : ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
            switch route {
            case .notice:
                XCTAssertTrue(m.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true).shouldFreezeNow)
            case .probe:
                // 退出A，在系统设置里登录B，回前台的重探先认出B
                _ = m.apply(.unavailable(.notSignedIn), hasFrozenItems: true)
                _ = m.apply(.connecting, hasFrozenItems: true)
            case .signOutThenIn:
                _ = m.apply(.identityChanged(currentAccount: nil), hasFrozenItems: true)
                _ = m.apply(.identityChanged(currentAccount: nil), hasFrozenItems: true)
                _ = m.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
            case .coldStart:
                break
            }
            let connected = m.apply(.connected(account: accountB, containerPath: containerB), hasFrozenItems: route != .coldStart)
            XCTAssertTrue(connected.accountOrContainerChanged, "\(route)")
            if let ticket = m.beginReload() {
                XCTAssertTrue(ticket.accountChanged)
                XCTAssertTrue(m.finishReload(ticket: ticket))
            }
            XCTAssertTrue(m.isUsable, "\(route)")
            let generation = m.freezeGeneration
            for _ in 0..<3 {
                let late = m.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
                XCTAssertTrue(late.ignored && !late.shouldFreezeNow && !late.accountOrContainerChanged, "\(route)")
            }
            XCTAssertEqual(m.freezeGeneration, generation)
            XCTAssertTrue(m.isUsable, "\(route)")
        }
    }

    /// 放行晚到的通知不等于放过真的变化：读不出、又换到第三个账号都照样冻结。
    func testNoticeAfterSwitchStillFreezesOnUnreadableOrThirdAccount() {
        for next in [nil, accountC] {
            var m = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
            _ = m.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true)
            _ = m.apply(.connected(account: accountB, containerPath: containerB), hasFrozenItems: true)
            _ = m.finishReload(ticket: m.beginReload()!)
            let t = m.apply(.identityChanged(currentAccount: next), hasFrozenItems: true)
            XCTAssertTrue(t.shouldFreezeNow)
            XCTAssertTrue(m.isFrozen)
            XCTAssertEqual(t.accountOrContainerChanged, next != nil)
            XCTAssertEqual(m.confirmedAccount, next ?? accountB)
        }
    }

    /// 只来一条换号通知、账号其实没变：不冻结，已经发出的重载凭据也不作废（作者定，2026-12-22）。
    func testNoticeWithUnchangedAccountNeverFreezes() {
        var m = ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: accountA, lastContainerPath: containerA)
        XCTAssertTrue(m.apply(.identityChanged(currentAccount: accountA), hasFrozenItems: true).ignored)
        XCTAssertTrue(m.isUsable)
        XCTAssertEqual(m.freezeGeneration, 0)

        _ = m.apply(.unavailable(.containerUnavailable), hasFrozenItems: true)
        _ = m.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: true)
        let ticket = m.beginReload()
        XCTAssertEqual(ticket?.accountChanged, false)
        XCTAssertTrue(m.apply(.identityChanged(currentAccount: accountA), hasFrozenItems: true).ignored)
        XCTAssertTrue(m.finishReload(ticket: ticket!))

        // 恢复以后才真的换号：重新冻结，作废已经发出的凭据。
        _ = m.apply(.unavailable(.containerUnavailable), hasFrozenItems: true)
        _ = m.apply(.connected(account: accountA, containerPath: containerA), hasFrozenItems: true)
        let stale = m.beginReload()
        XCTAssertTrue(m.apply(.identityChanged(currentAccount: accountB), hasFrozenItems: true).shouldFreezeNow)
        XCTAssertFalse(m.finishReload(ticket: stale!))

        // 冻结中账号仍读不出：来通知也不放行。
        _ = m.apply(.connected(account: nil, containerPath: containerA), hasFrozenItems: true)
        XCTAssertFalse(m.canReload)
    }

    /// 冷启动就发现换了号、又已经有iCloud页时，要真的冻结会话，不能只有状态机记着冻结。
    func testColdStartSwitchWithOpenItemsFreezesThem() {
        var m = ICloudFreezeMachine(confirmedAccount: accountA)
        let t = m.apply(.connected(account: accountB, containerPath: containerB), hasFrozenItems: true)
        XCTAssertTrue(t.shouldFreezeNow)
        XCTAssertTrue(t.didRecoverAwaitingReload)
        XCTAssertEqual(t.generation, m.freezeGeneration)
        XCTAssertTrue(m.canReload)
        XCTAssertEqual(m.beginReload()?.accountChanged, true)
    }
}
