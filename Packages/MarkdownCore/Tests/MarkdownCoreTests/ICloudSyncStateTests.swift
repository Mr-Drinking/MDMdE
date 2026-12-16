// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 还没落到本机磁盘的云端收藏留多久（修复重构计划 3E-1）。
/// App 侧的测试里没有元数据查询，初扫永远不算完成，宽限期只有这里测得到。
final class UnresolvedRemoteFavoritesTests: XCTestCase {

    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    func testStartsEmpty() {
        let favorites = UnresolvedRemoteFavorites()
        XCTAssertTrue(favorites.isEmpty)
        XCTAssertEqual(favorites.preserved, [])
    }

    func testKeepsEverythingUntilInitialGatherFinishes() {
        var favorites = UnresolvedRemoteFavorites()
        favorites.update(with: ["笔记/甲.md", "笔记/乙.md"], finishedInitialGather: false, now: at(0))
        XCTAssertEqual(favorites.preserved, ["笔记/甲.md", "笔记/乙.md"])

        // 初扫没完成，过多久都留着
        favorites.update(with: ["笔记/甲.md", "笔记/乙.md"], finishedInitialGather: false, now: at(86_400))
        XCTAssertEqual(favorites.preserved, ["笔记/甲.md", "笔记/乙.md"])
        XCTAssertFalse(favorites.isEmpty)
    }

    func testAfterInitialGatherKeepsEachItemForGracePeriodFromFirstSeen() {
        var favorites = UnresolvedRemoteFavorites()
        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: true, now: at(0))
        XCTAssertEqual(favorites.preserved, ["笔记/甲.md"], "初扫完成以后新收到的，先留着")

        // 中途再合并不重新计时
        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: true, now: at(200))
        XCTAssertEqual(favorites.preserved, ["笔记/甲.md"])
        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: true, now: at(299.9))
        XCTAssertEqual(favorites.preserved, ["笔记/甲.md"])

        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: true, now: at(UnresolvedRemoteFavorites.gracePeriod))
        XCTAssertEqual(favorites.preserved, [], "满 300 秒还没出现，当它已经在别处删了")
        XCTAssertTrue(favorites.isEmpty)
    }

    func testEachItemHasItsOwnClock() {
        var favorites = UnresolvedRemoteFavorites()
        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: true, now: at(0))
        favorites.update(with: ["笔记/甲.md", "笔记/乙.md"], finishedInitialGather: true, now: at(250))
        XCTAssertEqual(favorites.preserved, ["笔记/甲.md", "笔记/乙.md"])

        favorites.update(with: ["笔记/甲.md", "笔记/乙.md"], finishedInitialGather: true, now: at(320))
        XCTAssertEqual(favorites.preserved, ["笔记/乙.md"], "甲过了宽限期，乙才 70 秒")

        favorites.update(with: ["笔记/甲.md", "笔记/乙.md"], finishedInitialGather: true, now: at(550))
        XCTAssertEqual(favorites.preserved, [])
    }

    /// 初扫完成之前就收到的，时间从收到那一刻算，不从初扫完成算。
    func testItemsSeenBeforeGatherFinishedCountFromFirstSeen() {
        var favorites = UnresolvedRemoteFavorites()
        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: false, now: at(0))
        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: false, now: at(400))
        XCTAssertEqual(favorites.preserved, ["笔记/甲.md"])

        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: true, now: at(401))
        XCTAssertEqual(favorites.preserved, [])
    }

    /// 过了宽限期的那一条还在云端记录里：不重新计时；初扫重新开始（查询重启）以后又留着。
    func testExpiredItemStaysExpiredUntilGatherRestarts() {
        var favorites = UnresolvedRemoteFavorites()
        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: true, now: at(0))
        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: true, now: at(301))
        XCTAssertEqual(favorites.preserved, [])

        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: true, now: at(302))
        XCTAssertEqual(favorites.preserved, [], "过期的那一条没有被当成新收到的")

        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: false, now: at(303))
        XCTAssertEqual(favorites.preserved, ["笔记/甲.md"])
    }

    /// 这次合并里已经没有的（落盘了，或者云端记录里删了），连时间一起忘掉；以后再出现算新收到的。
    func testItemMissingFromAMergeIsForgottenAndRestartsItsClock() {
        var favorites = UnresolvedRemoteFavorites()
        favorites.update(with: ["笔记/甲.md", "笔记/乙.md"], finishedInitialGather: true, now: at(0))
        favorites.update(with: ["笔记/乙.md"], finishedInitialGather: true, now: at(100))
        XCTAssertEqual(favorites.preserved, ["笔记/乙.md"])

        favorites.update(with: ["笔记/甲.md", "笔记/乙.md"], finishedInitialGather: true, now: at(350))
        XCTAssertEqual(favorites.preserved, ["笔记/甲.md"], "甲从 350 秒重新算起，乙从 0 秒算起已经过期")

        favorites.update(with: [], finishedInitialGather: true, now: at(360))
        XCTAssertTrue(favorites.isEmpty)
    }

    func testRemoveAllForgetsItemsAndClocks() {
        var favorites = UnresolvedRemoteFavorites()
        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: true, now: at(0))
        favorites.removeAll()
        XCTAssertTrue(favorites.isEmpty)
        XCTAssertEqual(favorites, UnresolvedRemoteFavorites())

        // 清掉以后再收到同一条：重新计时
        favorites.update(with: ["笔记/甲.md"], finishedInitialGather: true, now: at(400))
        XCTAssertEqual(favorites.preserved, ["笔记/甲.md"])
    }

    /// 顺序照合并给出的来；容器还在连接时合并原样交回云端记录，里面重复的、带斜杠的不在这里整理
    /// （写云端时 `extractCanonicalFavorites` 会去重、去掉首尾的斜杠）。
    func testPreservesOrderAndLeavesEntriesAsGiven() {
        var favorites = UnresolvedRemoteFavorites()
        favorites.update(with: ["乙.md", "/甲.md/", "乙.md"], finishedInitialGather: false, now: at(0))
        XCTAssertEqual(favorites.preserved, ["乙.md", "/甲.md/", "乙.md"])

        let canonical = ICloudFavoriteCodec.extractCanonicalFavorites(from: [], roots: [], preservingUnresolved: favorites.preserved)
        XCTAssertEqual(canonical, ["乙.md", "甲.md"])
    }
}

/// 补建 iCloud「斟酌笔记」排在什么时候（修复重构计划 3E-1）。
/// App 侧的测试里没有元数据查询，「等初扫完成再补建」只有这里测得到。
final class ICloudSeedScheduleTests: XCTestCase {

    private let docs = URL(fileURLWithPath: "/容器/Documents", isDirectory: true)
    private let otherDocs = URL(fileURLWithPath: "/另一个容器/Documents", isDirectory: true)

    private func request(_ url: URL, force: Bool) -> ICloudSeedSchedule.Request {
        ICloudSeedSchedule.Request(documentsURL: url, forceIfMissing: force)
    }

    func testContainerAvailableWithoutUserRequestSeedsWithoutForce() {
        var schedule = ICloudSeedSchedule()
        XCTAssertEqual(schedule.containerDidBecomeAvailable(at: docs, awaitsInitialGather: false), request(docs, force: false))
        XCTAssertFalse(schedule.hasDeferredRequest)
    }

    func testUserRequestForcesOnlyTheNextAvailable() {
        var schedule = ICloudSeedSchedule()
        schedule.userDidEnableDrive()
        XCTAssertEqual(schedule.containerDidBecomeAvailable(at: docs, awaitsInitialGather: false), request(docs, force: true))
        XCTAssertEqual(
            schedule.containerDidBecomeAvailable(at: docs, awaitsInitialGather: false),
            request(docs, force: false),
            "用户的请求只管一次"
        )
    }

    /// 用户打开开关时容器接不上：请求留着，容器几经连接中、不可用也不丢。
    func testUserRequestSurvivesUntilContainerIsAvailable() {
        var schedule = ICloudSeedSchedule()
        schedule.userDidEnableDrive()
        schedule.cancelDeferredRequest()
        schedule.cancelDeferredRequest()
        XCTAssertEqual(schedule.containerDidBecomeAvailable(at: docs, awaitsInitialGather: false), request(docs, force: true))
    }

    func testWaitsForInitialGatherThenHandsOutTheRequestOnce() {
        var schedule = ICloudSeedSchedule()
        schedule.userDidEnableDrive()
        XCTAssertNil(schedule.containerDidBecomeAvailable(at: docs, awaitsInitialGather: true), "初扫没完成先不建")
        XCTAssertTrue(schedule.hasDeferredRequest)

        XCTAssertEqual(schedule.initialGatherDidFinish(isContainerAvailable: true), request(docs, force: true))
        XCTAssertFalse(schedule.hasDeferredRequest)
        XCTAssertNil(schedule.initialGatherDidFinish(isContainerAvailable: true), "同一次补建不做两遍")
    }

    func testInitialGatherFinishingWithNothingDeferredDoesNothing() {
        var schedule = ICloudSeedSchedule()
        XCTAssertNil(schedule.initialGatherDidFinish(isContainerAvailable: true))
        _ = schedule.containerDidBecomeAvailable(at: docs, awaitsInitialGather: false)
        XCTAssertNil(schedule.initialGatherDidFinish(isContainerAvailable: true))
    }

    /// 等初扫的时候容器不可用了、换了账号或者正在关闭云盘：这一次作废，连同它带着的用户请求。
    func testCancellingDropsTheDeferredRequestAndTheForceItCarried() {
        var schedule = ICloudSeedSchedule()
        schedule.userDidEnableDrive()
        XCTAssertNil(schedule.containerDidBecomeAvailable(at: docs, awaitsInitialGather: true))
        schedule.cancelDeferredRequest()
        XCTAssertFalse(schedule.hasDeferredRequest)
        XCTAssertNil(schedule.initialGatherDidFinish(isContainerAvailable: true))

        XCTAssertEqual(
            schedule.containerDidBecomeAvailable(at: docs, awaitsInitialGather: false),
            request(docs, force: false),
            "用户的请求已经在上一次容器接好时用掉了"
        )
    }

    /// 初扫完成的通知到的时候容器不可用：不建，等着的那一次留着。
    func testInitialGatherFinishingWhileContainerUnavailableKeepsTheRequest() {
        var schedule = ICloudSeedSchedule()
        XCTAssertNil(schedule.containerDidBecomeAvailable(at: docs, awaitsInitialGather: true))
        XCTAssertNil(schedule.initialGatherDidFinish(isContainerAvailable: false))
        XCTAssertTrue(schedule.hasDeferredRequest)
        XCTAssertEqual(schedule.initialGatherDidFinish(isContainerAvailable: true), request(docs, force: false))
    }

    /// 等初扫的时候用户又拨了一次开关：等着的那一次不变，新的请求留给下一次容器接好。
    func testUserRequestWhileWaitingForGatherIsKeptForTheNextAvailable() {
        var schedule = ICloudSeedSchedule()
        XCTAssertNil(schedule.containerDidBecomeAvailable(at: docs, awaitsInitialGather: true))
        schedule.userDidEnableDrive()

        XCTAssertEqual(schedule.initialGatherDidFinish(isContainerAvailable: true), request(docs, force: false))
        XCTAssertEqual(
            schedule.containerDidBecomeAvailable(at: otherDocs, awaitsInitialGather: false),
            request(otherDocs, force: true)
        )
    }

    /// 容器重新接好、又要等初扫：记下的是新的这一次。
    func testNewDeferredRequestReplacesTheOldOne() {
        var schedule = ICloudSeedSchedule()
        XCTAssertNil(schedule.containerDidBecomeAvailable(at: docs, awaitsInitialGather: true))
        schedule.cancelDeferredRequest()
        schedule.userDidEnableDrive()
        XCTAssertNil(schedule.containerDidBecomeAvailable(at: otherDocs, awaitsInitialGather: true))
        XCTAssertEqual(schedule.initialGatherDidFinish(isContainerAvailable: true), request(otherDocs, force: true))
    }
}
