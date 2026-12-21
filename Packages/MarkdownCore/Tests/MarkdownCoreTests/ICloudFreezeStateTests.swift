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
}
