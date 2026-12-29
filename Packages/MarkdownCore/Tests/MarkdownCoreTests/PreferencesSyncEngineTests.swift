// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// R1b 的失败情况（施工细则 R1b 第 1 部分）逐行一条以上，加随机序列测试守 R1 的六条不变量。

import Foundation
import XCTest
@testable import MarkdownCore

final class PreferencesSyncEngineTests: XCTestCase {
    private let accountA = archivedIdentity("甲")
    private let accountB = archivedIdentity("乙")
    private let limits = PreferencesSyncEngine.Limits()

    private func device(
        _ name: String, server: FakeServer, identity: Data?, syncOn: Bool = true, loaded: Bool = true
    ) -> FakeDevice {
        let device = FakeDevice(name: name, server: server, identity: identity, limits: limits, localLimit: 1024)
        if syncOn { device.startSyncing() }
        if loaded { device.kvs.download() }
        return device
    }

    // MARK: 第 1 行：换号（两个信号任意先后，中间插合并；冷启动时已经换了）

    func testAccountSignalsInEitherOrderNeverLeakOldFavorites() {
        for kvsFirst in [true, false] {
            let serverA = FakeServer(name: "甲", hardLimit: 1024)
            let serverB = FakeServer(name: "乙", hardLimit: 1024)
            serverA.putFavorites(["甲的.md"])
            serverB.putFavorites(["乙的.md"])
            let d = device("机", server: serverA, identity: accountA)
            d.launch()
            XCTAssertEqual(d.favoritePaths, ["甲的.md"])

            // KVS 内容先换成乙的，账号标识随后才变（或反过来），中间每一步都触发一次合并
            if kvsFirst {
                d.kvs.switchAccount(to: serverB)
                d.kvs.download()
                d.setShowsLineNumbers(true)
                d.engine.pullFromCloud()
                d.identity = accountB
                d.engine.handleExternalChange(.accountChange)
                d.engine.identityDidChange()
            } else {
                d.identity = accountB
                d.engine.pullFromCloud()
                d.toggleFavorite("新的.md")
                d.engine.identityDidChange()
                d.kvs.switchAccount(to: serverB)
                d.kvs.download()
                d.engine.handleExternalChange(.accountChange)
            }
            d.kvs.upload()
            XCTAssertEqual(serverB.favoritePaths, ["乙的.md"], "kvsFirst=\(kvsFirst)")
            XCTAssertFalse(d.engine.isEnabled)
            XCTAssertTrue(d.engine.hasPendingAccountChangedNotice)
            XCTAssertFalse(d.favoritePaths.contains("甲的.md"))

            // 重新打开同步：乙的云端不出现甲的收藏
            d.enableSync()
            d.engine.handleExternalChange(.initialSync)
            if d.engine.phase == .awaitingResolution { d.engine.resolveInitialSync(.useLocal) }
            d.kvs.upload()
            XCTAssertFalse(serverB.favoritePaths.contains("甲的.md"))
        }
    }

    /// App 读出本机设置、收藏的时候也会报「本机改了」，那时还没核对过账号：`start()` 以前什么都不写（R9，原来靠 App 的 `isInitialized` 挡）。
    func testNothingIsWrittenBeforeStart() {
        let server = FakeServer(name: "甲", hardLimit: 1024), kvs = FakeKVS(server: server, localLimit: 1024)
        let defaults = MemoryDefaults(), identity = accountA
        markAsSyncing(defaults, with: server, account: identity)
        kvs.download()
        let engine = PreferencesSyncEngine(cloudStore: kvs, defaults: defaults, deviceFamily: .phone, accountIdentity: { identity })
        engine.localSnapshotProvider = {
            var preferences = SyncedPreferencesPayload()
            preferences.showsLineNumbers.toggle()
            return PreferencesSyncEngine.LocalSnapshot(preferences: preferences, favorites: [:], isReadable: true)
        }
        engine.localStateDidChange()
        XCTAssertEqual(kvs.writtenKeys, [])
        engine.start()
        XCTAssertFalse(kvs.writtenKeys.isEmpty)
    }

    /// 开关记着开，却没有和哪个账号确认过的记录：当成没开，两边都不动；再打开照常先比对。
    func testSwitchWithoutAConfirmedAccountCountsAsOff() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        server.putFavorites(["云端.md"])
        let d = device("机", server: server, identity: accountA, syncOn: false)
        d.defaults.set(true, forKey: PreferencesSyncEngine.syncEnabledDefaultsKey)
        d.launch()
        d.toggleFavorite("本机.md")
        XCTAssertFalse(d.engine.isEnabled)
        XCTAssertEqual(d.favoritePaths, ["本机.md"])
        XCTAssertEqual(d.kvs.writtenKeys, [])
        d.enableSync()
        XCTAssertEqual(d.engine.phase, .awaitingResolution)
        XCTAssertEqual(d.kvs.writtenKeys, [])
    }

    func testColdStartWithAccountAlreadyChangedWritesNothing() {
        let serverB = FakeServer(name: "乙", hardLimit: 1024)
        serverB.putFavorites(["乙的.md"])
        let d = device("机", server: serverB, identity: accountB)
        // 上次运行时是甲：条目记着甲，App 记下的账号也是甲；同步的确认标记当时是空的
        d.defaults.set(Data(), forKey: PreferencesSyncEngine.confirmedAccountDefaultsKey)
        d.defaults.set(accountA, forKey: FakeDevice.lastIdentityKey)
        d.defaults.set(FavoriteEntryStorage.encode([
            FavoriteEntry(path: "iCloud://甲的项目.md", isFolder: false, addedAt: 1, account: accountA),
            FavoriteEntry(path: "iCloud://不知道是谁的.md", isFolder: false, addedAt: 2),
            FavoriteEntry(path: "本地/a.md", isFolder: false, addedAt: 3),
        ]), forKey: FakeDevice.entriesKey)
        d.launch()
        d.kvs.upload()
        XCTAssertEqual(serverB.favoritePaths, ["乙的.md"])
        XCTAssertTrue(d.kvs.writtenKeys.isEmpty)
        XCTAssertTrue(d.favoritePaths.isEmpty)
        XCTAssertEqual(d.entries.count, 1, "本机条目留着")
        XCTAssertFalse(d.engine.isEnabled)
    }

    func testConfirmedAccountMismatchAtLaunchDropsOldEntriesBeforeMerging() {
        let serverB = FakeServer(name: "乙", hardLimit: 1024)
        let d = device("机", server: serverB, identity: accountB)
        d.defaults.set(accountA, forKey: PreferencesSyncEngine.confirmedAccountDefaultsKey)
        d.defaults.set(FavoriteEntryStorage.encode([
            FavoriteEntry(path: "iCloud://甲的项目.md", isFolder: false, addedAt: 1),
        ]), forKey: FakeDevice.entriesKey)
        d.launch()
        XCTAssertTrue(d.engine.accountChangedAtLaunch)
        XCTAssertTrue(d.entries.isEmpty)
        d.enableSync()
        d.engine.handleExternalChange(.initialSync)
        d.kvs.upload()
        XCTAssertTrue(serverB.favoritePaths.isEmpty)
    }

    // MARK: 第 2 行：超额被拒写

    func testUseLocalDeletesFirstAndRefusedWritesNeverDeleteLocalFavorites() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        server.putFavorites((0..<600).map { "旧\($0).md" })
        let d = FakeDevice(name: "机", server: server, identity: accountA, limits: limits, localLimit: 1024)
        d.kvs.download()
        d.defaults.set(FavoriteEntryStorage.encode((0..<600).map {
            FavoriteEntry(path: "iCloud://新\($0).md", isFolder: false, addedAt: Double($0), account: accountA)
        }), forKey: FakeDevice.entriesKey)
        d.launch()
        d.enableSync()
        XCTAssertEqual(d.engine.phase, .awaitingResolution)
        d.engine.resolveInitialSync(.useLocal)
        XCTAssertEqual(d.kvs.refusedWrites, 0)
        XCTAssertLessThanOrEqual(d.kvs.peakOwnKeyCount, limits.keys)
        d.kvs.upload()
        XCTAssertEqual(server.favoritePaths.count, 600)
        d.engine.handleExternalChange(.quotaViolation)
        for _ in 0..<3 { d.engine.pullFromCloud() }
        XCTAssertEqual(d.favoritePaths.count, 600)
    }

    func testRefusedAdditionsStayLocalAndAreRetriedLater() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        let d = device("机", server: server, identity: accountA)
        d.launch()
        // 本机缓存只剩几个空位：超出的写入被拒
        d.kvs.localLimit = d.kvs.cache.count + 3
        for i in 0..<8 { d.toggleFavorite("收\(i).md") }
        XCTAssertGreaterThan(d.kvs.refusedWrites, 0)
        XCTAssertTrue(d.notices.contains(.quotaExceeded))
        for _ in 0..<3 {
            d.syncNow()
            d.engine.pullFromCloud()
        }
        XCTAssertEqual(d.favoritePaths.count, 8, "被拒的写入不引起删除")
        // 空间恢复以后重启：照常补上
        d.kvs.localLimit = 1024
        d.launch()
        d.syncNow()
        XCTAssertEqual(server.favoritePaths.count, 8)
    }

    // MARK: 第 3、4 行：本机收藏、设置读不出

    func testUnreadableLocalEntriesRestoreFromCloudWithoutTouchingIt() {
        for hasMerged in [true, false] {
            let server = FakeServer(name: "甲", hardLimit: 1024)
            server.putFavorites(["甲.md", "乙.md"])
            let d = device("机", server: server, identity: accountA)
            if hasMerged {
                d.launch()
                d.kvs.upload()
                XCTAssertEqual(d.favoritePaths.count, 2)
            }
            d.corruptLocalEntries()
            let before = server.values.count
            d.launch()
            d.kvs.upload()
            XCTAssertEqual(server.favoritePaths, ["甲.md", "乙.md"], "hasMerged=\(hasMerged)")
            XCTAssertEqual(server.values.count, before)
            XCTAssertEqual(d.favoritePaths, ["甲.md", "乙.md"])
            XCTAssertFalse(d.isLocalUnreadable)
        }
    }

    func testUnreadableLocalDataWithSyncOffDoesNothing() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        server.putFavorites(["甲.md"])
        let d = device("机", server: server, identity: accountA, syncOn: false)
        d.corruptLocalEntries()
        d.launch()
        XCTAssertTrue(d.isLocalUnreadable)
        XCTAssertTrue(d.kvs.writtenKeys.isEmpty)
    }

    // MARK: 第 5 行：缓存读不到、synchronize() 失败

    func testUnavailableStoreIsNotRemoteDeletion() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        server.putFavorites(["甲.md"])
        let d = device("机", server: server, identity: accountA)
        d.launch()
        d.setShowsLineNumbers(true)
        d.kvs.isAvailable = false
        d.engine.pullFromCloud()
        XCTAssertTrue(d.preferences.showsLineNumbers)
        XCTAssertEqual(d.favoritePaths, ["甲.md"])
        d.kvs.isAvailable = true
        d.engine.pullFromCloud()
        XCTAssertEqual(d.favoritePaths, ["甲.md"])
        XCTAssertTrue(d.engine.isActive)
    }

    func testCacheNotLoadedWaitsForNotificationThenTreatsMissingMarkerAsReset() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        server.putFavorites(["甲.md", "乙.md", "丙.md"])
        let d = device("机", server: server, identity: accountA)
        d.launch()
        d.kvs.upload()
        // 缓存像没加载那样空了：不合并、不删
        d.kvs.cache = [:]
        d.engine.pullFromCloud()
        XCTAssertEqual(d.favoritePaths.count, 3)
        XCTAssertTrue(d.engine.isActive)
        // 云端真的被清空（通知到了仍没有标记）：不当成删除，重新比对；云端什么都没有就以这台设备的重新开始
        d.kvs.cache = ["mdmde_fav_v2_unknown": ["x": 1]]
        d.engine.handleExternalChange(.serverChange)
        XCTAssertEqual(d.favoritePaths.count, 3)
        XCTAssertTrue(d.engine.isActive)
        XCTAssertEqual(d.kvs.cache.keys.filter(FavoriteSyncKey.isFavoriteKey).count, 4)
        // 云端被清空后别的设备已经放进了不一样的内容：改问
        d.kvs.cache = ["mdmde_fav_v2_unknown": ["x": 1]]
        let other = FavoriteSyncRecord(path: "别的.md", isFolder: false, addedAt: 1)
        d.kvs.cache[other.key] = other.propertyList
        d.engine.handleExternalChange(.serverChange)
        XCTAssertEqual(d.favoritePaths.count, 3)
        XCTAssertEqual(d.engine.phase, .awaitingResolution)
    }

    func testMarkerMismatchStopsMergingAndAsks() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        server.putFavorites(["甲.md"])
        let d = device("机", server: server, identity: nil)
        d.launch()
        d.kvs.upload()
        // 另一台设备清空云端后以本机为准重新设置：标记换了，内容也不一样
        server.values = [PreferencesSyncEngine.cloudMarkerKey: "别人的"]
        server.putFavorites(["别的.md"])
        d.kvs.download()
        d.engine.handleExternalChange(.serverChange)
        XCTAssertEqual(d.engine.phase, .awaitingResolution)
        XCTAssertEqual(d.favoritePaths, ["甲.md"])
        XCTAssertEqual(server.favoritePaths, ["别的.md"])
    }

    /// 两份基线都没了：分不清哪些是别的设备删的，不取并集，停下来问。
    func testClearedBaselineDoesNotSilentlyTakeTheUnion() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        server.putFavorites(["甲.md"])
        let d = device("机", server: server, identity: accountA)
        d.launch()
        d.defaults.removeObject(forKey: PreferencesSyncEngine.preferencesBaselineDefaultsKey)
        d.defaults.removeObject(forKey: PreferencesSyncEngine.favoritesBaselineDefaultsKey)
        server.putFavorites(["别的.md"])
        d.kvs.download()
        d.engine.handleExternalChange(.serverChange)
        XCTAssertEqual(d.engine.phase, .awaitingResolution)
        XCTAssertEqual(d.favoritePaths, ["甲.md"])
    }

    func testUnreadableBaselineIsNotTreatedAsNoBaseline() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        server.putFavorites(["甲.md"])
        let d = device("机", server: server, identity: accountA)
        d.launch()
        d.defaults.set(Data("坏了".utf8), forKey: PreferencesSyncEngine.favoritesBaselineDefaultsKey)
        server.putFavorites(["别的.md"])
        d.kvs.download()
        d.engine.handleExternalChange(.serverChange)
        XCTAssertEqual(d.engine.phase, .awaitingResolution, "读不出的基线也不拿来合并")
        XCTAssertEqual(d.favoritePaths, ["甲.md"])
    }

    /// 一条条取消收藏照常同步；本机一下子变成有效的空列表（比如数据被换掉），删光两条以上先停下问。
    func testUserRemovalsSyncButSuddenEmptyListStops() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        server.putFavorites(["一.md", "二.md", "三.md"])
        let d = device("机", server: server, identity: accountA)
        d.launch()
        d.toggleFavorite("一.md")
        d.toggleFavorite("二.md")
        d.kvs.upload()
        XCTAssertEqual(server.favoritePaths, ["三.md"])
        server.putFavorites(["四.md"])
        d.kvs.download()
        d.engine.handleExternalChange(.serverChange)
        XCTAssertEqual(d.favoritePaths, ["三.md", "四.md"])
        d.defaults.set(FavoriteEntryStorage.encode([]), forKey: FakeDevice.entriesKey)
        d.launch()
        d.kvs.upload()
        XCTAssertEqual(d.engine.phase, .awaitingResolution)
        XCTAssertEqual(server.favoritePaths, ["三.md", "四.md"])
    }

    // MARK: 第 6 行：默认值也是值

    /// 别的设备把一项改回了默认值：云端明确写着，这台跟着改回来，不当成没有这一项。
    func testExplicitCloudDefaultIsFollowed() {
        let server = FakeServer(name: "甲", hardLimit: 1024), key = SyncedPreferenceField.showsLineNumbers.kvsKey(for: .phone)
        let d = device("机", server: server, identity: accountA)
        d.launch()
        d.setShowsLineNumbers(true)
        d.syncNow()
        XCTAssertEqual(server.values[key] as? Bool, true)
        server.values[key] = false
        d.syncNow()
        d.kvs.upload()
        XCTAssertFalse(d.preferences.showsLineNumbers)
        XCTAssertEqual(server.values[key] as? Bool, false)
    }

    // MARK: 后来才加的一项

    /// 已经在同步的设备，基线里没有后来才加的那一项。没动过的默认值不能盖掉别的设备设好的；本机改过的照样推上去；谁都没设过就不写。
    func testASettingAddedLaterIsNotOverwrittenByItsDefault() throws {
        let field = SyncedPreferenceField.opensInPreview, key = field.kvsKey(for: .phone)
        /// 同步着的设备，基线和云端都还没有这一项。
        func upgraded(_ server: FakeServer) throws -> FakeDevice {
            let d = device("机", server: server, identity: accountA)
            d.launch()
            d.setShowsLineNumbers(true)
            d.syncNow()
            let baselineKey = PreferencesSyncEngine.preferencesBaselineDefaultsKey
            var baseline = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(d.defaults.data(forKey: baselineKey))) as? [String: Any])
            var values = try XCTUnwrap(baseline["values"] as? [String: Any])
            XCTAssertNotNil(values.removeValue(forKey: field.rawValue))
            baseline["values"] = values
            d.defaults.set(try JSONSerialization.data(withJSONObject: baseline), forKey: baselineKey)
            XCTAssertNil(server.values[key], "没设过的不写")
            return d
        }

        let setElsewhere = FakeServer(name: "甲", hardLimit: 1024), first = try upgraded(setElsewhere)
        setElsewhere.values[key] = true
        first.launch()
        first.syncNow()
        first.kvs.upload()
        XCTAssertTrue(first.preferences.opensInPreview, "跟着别的设备变")
        XCTAssertEqual(setElsewhere.values[key] as? Bool, true, "没被本机的默认值盖掉")
        XCTAssertTrue(first.preferences.showsLineNumbers, "别的设置不动")

        let setHere = FakeServer(name: "乙", hardLimit: 1024), second = try upgraded(setHere)
        second.launch()
        second.preferences.opensInPreview = true
        second.engine.localStateDidChange()
        second.syncNow()
        XCTAssertEqual(setHere.values[key] as? Bool, true)
        XCTAssertTrue(second.preferences.opensInPreview)

        let untouched = FakeServer(name: "丙", hardLimit: 1024), third = try upgraded(untouched)
        third.launch()
        third.syncNow()
        third.kvs.upload()
        XCTAssertNil(untouched.values[key])
        XCTAssertFalse(third.preferences.opensInPreview)
    }

    // MARK: 第 7 行：大小写、NFC 写法不同

    func testRenameAndDeleteMatchFavoritesByCanonicalIdentity() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        server.putFavorites(["Notes/a.md", "Notes/Sub/b.md", "Café.md"])
        let d = device("机", server: server, identity: accountA)
        d.launch()
        d.renameFavorite(from: "notes/A.md", to: "notes/新.md")
        d.renameFavorite(from: "NOTES/sub", to: "notes/子")
        d.deleteFile("cafe\u{301}.md".precomposedStringWithCanonicalMapping.uppercased())
        d.kvs.upload()
        XCTAssertEqual(d.favoritePaths, ["notes/新.md", "notes/子/b.md"])
        XCTAssertEqual(server.favoritePaths, ["notes/新.md", "notes/子/b.md"])
    }

    // MARK: 第 9 行：两台设备同时用掉最后一个名额

    func testTwoDevicesUsingTheLastSlotKeepBothFavorites() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        server.putFavorites((1...799).map { "档案\($0).md" })
        let a = device("甲机", server: server, identity: accountA)
        a.launch()
        a.syncNow()
        let b = device("乙机", server: server, identity: accountA)
        b.launch()
        a.toggleFavorite("甲.md")
        b.toggleFavorite("乙.md")
        a.syncNow()
        b.syncNow()
        a.syncNow()
        for _ in 0..<3 {
            a.engine.pullFromCloud()
            b.engine.pullFromCloud()
            a.syncNow()
            b.syncNow()
        }
        XCTAssertEqual(server.favoritePaths.count, 801, "800 是软上限：不删任何一方")
        XCTAssertEqual(a.favoritePaths.count, 801)
        XCTAssertEqual(b.favoritePaths.count, 801)
        XCTAssertLessThanOrEqual(server.values.count, limits.keys)
        // 再新增的只留本机
        a.toggleFavorite("丙.md")
        a.syncNow()
        XCTAssertEqual(server.favoritePaths.count, 801)
        XCTAssertEqual(a.favoritePaths.count, 802)
        XCTAssertTrue(a.notices.contains(.favoriteLimit))
    }

    // MARK: 第 10 行：提示要真的显示过

    func testLimitNoticeIsRaisedAgainUntilShown() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        let d = device("机", server: server, identity: accountA)
        d.defaults.set(FavoriteEntryStorage.encode((0...800).map {
            FavoriteEntry(path: "iCloud://收\($0).md", isFolder: false, addedAt: Double($0), account: accountA)
        }), forKey: FakeDevice.entriesKey)
        var raised = 0
        d.launch()
        d.defaults.removeObject(forKey: PreferencesSyncEngine.favoriteLimitNoticedDefaultsKey)
        d.engine.onNotice = { if $0 == .favoriteLimit { raised += 1 } }
        d.engine.pullFromCloud()
        d.engine.pullFromCloud()
        XCTAssertEqual(raised, 2, "没显示过就一直算欠着")
        d.engine.noticeWasShown(.favoriteLimit)
        d.engine.pullFromCloud()
        XCTAssertEqual(raised, 2)
    }

    // MARK: 刹车：一次合并要删很多

    func testMassDeletionStopsAndAsks() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        server.putFavorites((0..<12).map { "收\($0).md" })
        let d = device("机", server: server, identity: accountA)
        d.launch()
        XCTAssertEqual(d.favoritePaths.count, 12)
        // 另一台设备一下子删掉了 11 条
        for i in 0..<11 { server.values[FavoriteSyncKey.key(forCanonicalPath: "收\(i).md")] = nil }
        d.kvs.download()
        d.engine.handleExternalChange(.serverChange)
        XCTAssertEqual(d.engine.phase, .awaitingResolution)
        XCTAssertEqual(d.engine.resolutionReason, .largeDifference)
        XCTAssertEqual(d.favoritePaths.count, 12)
        d.engine.resolveInitialSync(.useCloud)
        XCTAssertEqual(d.favoritePaths.count, 1)
    }

    func testRemovingAllOfTwoAlsoStops() {
        let server = FakeServer(name: "甲", hardLimit: 1024)
        server.putFavorites(["一.md", "二.md"])
        let d = device("机", server: server, identity: accountA)
        d.launch()
        server.values = server.values.filter { !FavoriteSyncKey.isFavoriteKey($0.key) }
        d.kvs.download()
        d.engine.handleExternalChange(.serverChange)
        XCTAssertEqual(d.engine.phase, .awaitingResolution)
        XCTAssertEqual(d.favoritePaths.count, 2)
    }

    // MARK: 存储

    func testEntryStorageSeparatesAbsentReadableAndUnreadable() throws {
        XCTAssertEqual(FavoriteEntryStorage.decode(nil), .absent)
        XCTAssertEqual(FavoriteEntryStorage.decode(Data("[]".utf8)), .entries([]))
        let good = FavoriteEntry(path: "iCloud://甲.md", isFolder: false, addedAt: 1, account: accountA)
        let goodJSON = try XCTUnwrap(String(data: JSONEncoder().encode(good), encoding: .utf8))
        XCTAssertEqual(FavoriteEntryStorage.decode(Data("[\(goodJSON), {}]".utf8)), .unreadable(recovered: [good]))
        XCTAssertEqual(FavoriteEntryStorage.decode(Data("不是JSON".utf8)), .unreadable(recovered: []))
        // 认不出账号时收藏的，没有账号这一项
        let unknown = Data(#"[{"kind":"iCloud","path":"甲.md","folder":false,"addedAt":1}]"#.utf8)
        XCTAssertEqual(FavoriteEntryStorage.decode(unknown), .entries([FavoriteEntry(path: "iCloud://甲.md", isFolder: false, addedAt: 1)]))
    }

    /// 只有本机的认不出：去掉它们，iCloud 的一条不少，同步照常。iCloud 的、认不出是哪种的也有坏的，就是整份读不出：
    /// 当成只少了本机的，少掉的 iCloud 收藏会被当成在本机取消了，去删云端的。
    func testUnknownLocalEntriesDoNotHideUnreadableCloudOnes() throws {
        let good = FavoriteEntry(path: "iCloud://甲.md", isFolder: false, addedAt: 1, account: accountA)
        let goodJSON = try XCTUnwrap(String(data: JSONEncoder().encode(good), encoding: .utf8))
        func decode(_ items: String...) -> FavoriteEntryStorage.Loaded {
            FavoriteEntryStorage.decode(Data("[\(([goodJSON] + items).joined(separator: ","))]".utf8))
        }
        let local = #"{"kind":"workspace","path":"笔记/甲.md","folder":false,"addedAt":2}"#
        XCTAssertEqual(decode(local), .withoutUnknownLocal([good]))
        XCTAssertEqual(decode(local, local.replacing("笔记/甲.md", with: "External:资料")), .withoutUnknownLocal([good]))
        let broken = [
            #"{"kind":"iCloud","path":5,"folder":false,"addedAt":3}"#, #"{"kind":"iCloud","folder":false,"addedAt":3}"#,
            #"{"kind":"iCloud","path":"","folder":false,"addedAt":3}"#, #"{"kind":"iCloud","path":"../乙.md","folder":false,"addedAt":3}"#,
            #"{"kind":"以后才有的","path":"笔记/乙.md"}"#, #"{"path":"笔记/乙.md"}"#, "{}", "7", #""文字""#, "null",
        ]
        for item in broken {
            XCTAssertEqual(decode(item), .unreadable(recovered: [good]), item)
            XCTAssertEqual(decode(local, item), .unreadable(recovered: [good]), item)
            XCTAssertEqual(decode(item, local), .unreadable(recovered: [good]), item)
        }
    }

    func testReconcilingAccount() {
        let mine = FavoriteEntry(path: "iCloud://我.md", isFolder: false, addedAt: 1, account: accountA)
        let theirs = FavoriteEntry(path: "iCloud://他.md", isFolder: false, addedAt: 2, account: accountB)
        let unknown = FavoriteEntry(path: "iCloud://谁.md", isFolder: false, addedAt: 3)
        let local = FavoriteEntry(path: "本地/a.md", isFolder: false, addedAt: 4)
        let all = [mine, theirs, unknown, local]
        var adopted = unknown
        adopted.account = accountA
        XCTAssertEqual(FavoriteEntries.reconcilingAccount(all, account: accountA, accountChanged: false), [mine, adopted, local])
        XCTAssertEqual(FavoriteEntries.reconcilingAccount(all, account: accountA, accountChanged: true), [mine, local])
        XCTAssertEqual(FavoriteEntries.reconcilingAccount(all, account: nil, accountChanged: false), all)
        XCTAssertEqual(FavoriteEntries.reconcilingAccount(all, account: nil, accountChanged: true), [local])
    }
}

// MARK: - 随机序列

/// 多台设备随机操作，随机插入故障，每一步后检查 R1 的六条不变量。失败时打印种子和步骤，能单独重放。
final class PreferencesSyncRandomSequenceTests: XCTestCase {
    private static let accounts = ["甲", "乙"]
    private static let limits = PreferencesSyncEngine.Limits(favorites: 8, keys: 28, massDeletion: 3)
    /// 服务器的上限和一台设备的预算一样：几台设备同时新增时服务器会拒一部分。设备本机缓存的上限稍宽，偶尔被挤到只剩一个空位。
    private static let hardLimit = 28
    private static let localLimit = 30

    /// `MDMDE_SYNC_SEQUENCES=n` 改组数，`MDMDE_SYNC_SEED=种子` 只重放这一组并打印每一步。
    func testRandomSequencesKeepTheInvariants() {
        let seeds = SequenceRun.seeds("SYNC")
        for seed in seeds {
            if let failure = Self.run(seed: seed, steps: 40, verbose: seeds.lowerBound == seeds.upperBound) {
                XCTFail(failure)
                return
            }
        }
    }

    private final class World {
        var servers: [String: FakeServer] = [:]
        var devices: [FakeDevice] = []
        var accountOf: [Int: String] = [:]
        /// 换号的两个信号还没送到。
        var pendingSignals: [Int: [String]] = [:]
        var offline: Set<Int> = []
        /// 用户明确删过的收藏（按账号）：取消收藏、改名前的旧名、在 App 里删掉、选以哪边为准时被换掉的。
        var userDeleted: [String: Set<String>] = [:]
        /// 这一步注入的故障直接毁掉了本机数据的位置（写坏本机收藏）：这一步不按第 1 条比它自己，云端和别的设备照样比。
        var resetLocations: Set<String> = []

        func identity(_ account: String) -> Data { archivedIdentity(account) }
    }

    /// 跑一个种子，违反不变量时交回说明。
    static func run(seed: UInt64, steps: Int, verbose: Bool = false) -> String? {
        var rng = SeededGenerator(seed: seed)
        let world = World()
        for account in accounts { world.servers[account] = FakeServer(name: account, hardLimit: hardLimit) }
        for i in 0..<3 {
            let account = accounts[0]
            let device = FakeDevice(
                name: "设备\(i)", server: world.servers[account]!, identity: world.identity(account),
                limits: limits, localLimit: localLimit
            )
            device.startSyncing()
            world.devices.append(device)
            world.accountOf[i] = account
            device.launch()
        }

        let trace = SequenceRun(seed: seed, verbose: verbose)
        var previous = snapshot(world)
        for _ in 0..<steps {
            trace.record(performRandomAction(world, rng: &rng))
            if let violation = check(world, previous: previous) { return trace.failure(violation) }
            previous = snapshot(world)
        }
        if let violation = healAndCheckConvergence(world, previous: &previous) {
            return trace.failure("收尾：" + violation)
        }
        return nil
    }

    private static func pool(_ account: String) -> [String] {
        (0..<10).map { "\(account)\($0).md" }
    }

    private static func randomCase(_ path: String, rng: inout SeededGenerator) -> String {
        Bool.random(using: &rng) ? path.uppercased() : path
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func performRandomAction(_ world: World, rng: inout SeededGenerator) -> String {
        let index = Int.random(in: 0..<world.devices.count, using: &rng)
        let device = world.devices[index]
        let account = world.accountOf[index]!
        switch Int.random(in: 0..<100, using: &rng) {
        case 0..<26:
            let path = pool(account).randomElement(using: &rng)!
            let had = device.favoriteIdentities.contains(FavoriteSyncKey.identity(ofCanonicalPath: path))
            if had { world.userDeleted[account, default: []].insert(FavoriteSyncKey.identity(ofCanonicalPath: path)) }
            device.toggleFavorite(path)
            return "\(device.name) \(had ? "取消" : "")收藏 \(path)"
        case 26..<32:
            let value = Bool.random(using: &rng)
            device.setShowsLineNumbers(value)
            return "\(device.name) 行号 \(value)"
        case 32..<52:
            guard !world.offline.contains(index), device.kvs.isAvailable else { return "\(device.name) 离线，没同步" }
            device.syncNow()
            return "\(device.name) 同步"
        case 52..<58:
            device.engine.pullFromCloud()
            return "\(device.name) 回到前台"
        case 58..<62:
            if world.offline.contains(index) { world.offline.remove(index) } else { world.offline.insert(index) }
            return "\(device.name) \(world.offline.contains(index) ? "离线" : "上线")"
        case 62..<66:
            deliverSignals(world, index: index)
            device.launch()
            return "\(device.name) 重启"
        case 66..<69:
            deliverSignals(world, index: index)
            world.resetLocations.insert("\(device.name):\(world.accountOf[index]!)")
            device.corruptLocalEntries()
            device.launch()
            return "\(device.name) 本机收藏写坏后重启"
        case 69..<73:
            // 换号：内容先换（或身份先换），两个信号随机先后、可能隔几步才到
            guard world.pendingSignals[index] == nil else {
                deliverSignals(world, index: index)
                return "\(device.name) 换号信号送到"
            }
            let next = accounts.first { $0 != account }!
            world.accountOf[index] = next
            device.identity = world.identity(next)
            device.kvs.switchAccount(to: world.servers[next]!)
            world.pendingSignals[index] = Bool.random(using: &rng) ? ["drive", "kvs"] : ["kvs", "drive"]
            return "\(device.name) 换成账号\(next)"
        case 73..<78:
            guard var signals = world.pendingSignals[index], !signals.isEmpty else { return "\(device.name) 没有待送的信号" }
            deliverSignal(signals.removeFirst(), to: device)
            world.pendingSignals[index] = signals.isEmpty ? nil : signals
            return "\(device.name) 送到一个换号信号"
        case 78..<86:
            switch device.engine.phase {
            case .awaitingResolution:
                let choices: [PreferencesSyncEngine.InitialSyncChoice] = [.useCloud, .useLocal, .cancel]
                let choice = choices.randomElement(using: &rng)!
                noteChoiceDeletions(world, device: device, account: account, choice: choice)
                device.engine.resolveInitialSync(choice)
                return "\(device.name) 选 \(choice)"
            case .disabled:
                guard world.pendingSignals[index] == nil else { return "\(device.name) 等换号信号" }
                device.enableSync()
                return "\(device.name) 打开同步"
            case .awaitingInitialSync:
                device.engine.initialSyncDidTimeOut()
                return "\(device.name) 等云端超时"
            case .active:
                return "\(device.name) 已在同步"
            }
        case 86..<92:
            let favorites = Array(device.favoritePaths).sorted()
            guard let from = favorites.randomElement(using: &rng) else { return "\(device.name) 没有可改名的" }
            let to = pool(account).randomElement(using: &rng)!
            guard FavoriteSyncKey.identity(ofCanonicalPath: from) != FavoriteSyncKey.identity(ofCanonicalPath: to) else {
                return "\(device.name) 改名到同名"
            }
            world.userDeleted[account, default: []].insert(FavoriteSyncKey.identity(ofCanonicalPath: from))
            world.userDeleted[account, default: []].insert(FavoriteSyncKey.identity(ofCanonicalPath: to))
            device.renameFavorite(from: randomCase(from, rng: &rng), to: to)
            return "\(device.name) 改名 \(from) → \(to)"
        case 92..<95:
            let favorites = Array(device.favoritePaths).sorted()
            guard let path = favorites.randomElement(using: &rng) else { return "\(device.name) 没有可删的" }
            world.userDeleted[account, default: []].insert(FavoriteSyncKey.identity(ofCanonicalPath: path))
            device.deleteFile(randomCase(path, rng: &rng))
            return "\(device.name) 删掉 \(path)"
        case 95..<98:
            device.kvs.isAvailable.toggle()
            return "\(device.name) 存储\(device.kvs.isAvailable ? "恢复" : "不可用")"
        default:
            // 本机缓存被挤到只剩一个空位（超出的写入在 set 时就被拒），或者恢复
            device.kvs.localLimit = device.kvs.localLimit == localLimit ? device.kvs.cache.count + 1 : localLimit
            return "\(device.name) 本机缓存上限 \(device.kvs.localLimit)"
        }
    }

    private static func deliverSignal(_ signal: String, to device: FakeDevice) {
        if signal == "drive" {
            device.engine.identityDidChange()
            device.rememberIdentity()
        } else {
            device.engine.handleExternalChange(.accountChange)
        }
    }

    private static func deliverSignals(_ world: World, index: Int) {
        for signal in world.pendingSignals[index] ?? [] { deliverSignal(signal, to: world.devices[index]) }
        world.pendingSignals[index] = nil
    }

    /// 用户选以哪边为准时被换掉的收藏，算用户明确删的。
    private static func noteChoiceDeletions(
        _ world: World, device: FakeDevice, account: String, choice: PreferencesSyncEngine.InitialSyncChoice
    ) {
        let cloud = Set(device.kvs.cache.compactMap { key, value in
            FavoriteSyncKey.isFavoriteKey(key) ? FavoriteSyncRecord(propertyList: value).map { FavoriteSyncKey.identity(ofCanonicalPath: $0.path) } : nil
        })
        let local = device.favoriteIdentities
        switch choice {
        case .useCloud: world.userDeleted[account, default: []].formUnion(local.subtracting(cloud))
        case .useLocal: world.userDeleted[account, default: []].formUnion(cloud.subtracting(local))
        case .cancel: break
        }
    }

    // MARK: 不变量

    private struct Snapshot {
        /// 位置 → 收藏身份。位置是「服务器:账号」或「设备:账号」。
        var locations: [String: Set<String>] = [:]
    }

    private static func snapshot(_ world: World) -> Snapshot {
        var result = Snapshot()
        for (name, server) in world.servers { result.locations["服务器:\(name)"] = server.favoriteIdentities }
        for (i, device) in world.devices.enumerated() where world.pendingSignals[i] == nil && !device.isLocalUnreadable {
            result.locations["\(device.name):\(world.accountOf[i]!)"] = device.favoriteIdentities
        }
        return result
    }

    private static func check(_ world: World, previous: Snapshot) -> String? {
        let now = snapshot(world)
        // 1. 没有用户删除时收藏不减少（读不出的设备、换号途中的设备不算在内：它们看到的不是本机的真实状态）
        defer { world.resetLocations.removeAll() }
        for (location, before) in previous.locations where !world.resetLocations.contains(location) {
            guard let after = now.locations[location] else { continue }
            let account = String(location.split(separator: ":").last!)
            let lost = before.subtracting(after).subtracting(world.userDeleted[account] ?? [])
            if !lost.isEmpty { return "不变量1：\(location) 丢了 \(lost.sorted())" }
        }
        // 2. 账号甲的条目不出现在乙的云端或本机列表里
        for (name, server) in world.servers {
            if let leaked = server.favoritePaths.first(where: { !$0.lowercased().hasPrefix(name.lowercased()) }) {
                return "不变量2：服务器\(name) 里有 \(leaked)"
            }
        }
        for (i, device) in world.devices.enumerated() where world.pendingSignals[i] == nil {
            let account = world.accountOf[i]!
            if let leaked = device.favoritePaths.first(where: { !$0.lowercased().hasPrefix(account.lowercased()) }) {
                return "不变量2：\(device.name)（账号\(account)）列表里有 \(leaked)"
            }
        }
        // 3. 设备自己的写入不让键数超过上限；服务器始终不超过系统上限
        for device in world.devices where device.kvs.peakOwnKeyCount > limits.keys {
            return "不变量3：\(device.name) 写到了 \(device.kvs.peakOwnKeyCount) 个键"
        }
        for (name, server) in world.servers where server.values.count > hardLimit {
            return "不变量3：服务器\(name) 有 \(server.values.count) 个键"
        }
        // 4、5 由第 1 条覆盖：读不出的设备、被拒的写入引起的删除都会让服务器或别的设备少收藏
        return nil
    }

    /// 6. 故障都解除、不再操作以后，几轮合并内各设备与云端一致（超出上限、只留本机的除外）。
    private static func healAndCheckConvergence(_ world: World, previous: inout Snapshot) -> String? {
        for (i, device) in world.devices.enumerated() {
            deliverSignals(world, index: i)
            device.kvs.isAvailable = true
            device.kvs.localLimit = localLimit
        }
        world.offline.removeAll()
        for device in world.devices {
            device.launch()
            if device.engine.phase == .awaitingResolution {
                noteChoiceDeletions(world, device: device, account: world.accountOf[world.devices.firstIndex { $0 === device }!]!, choice: .useCloud)
                device.engine.resolveInitialSync(.useCloud)
            }
        }
        previous = snapshot(world)
        for _ in 0..<4 {
            for device in world.devices {
                device.syncNow()
                device.engine.pullFromCloud()
            }
            if let violation = check(world, previous: previous) { return violation }
            previous = snapshot(world)
        }
        for (i, device) in world.devices.enumerated() where device.engine.isActive {
            let server = world.servers[world.accountOf[i]!]!
            let cloud = server.favoriteIdentities
            let local = device.favoriteIdentities
            if !cloud.isSubset(of: local) { return "不变量6：\(device.name) 少了云端的 \(cloud.subtracting(local).sorted())" }
            let full = cloud.count >= limits.favorites || server.values.count >= limits.keys
            if local != cloud, !full { return "不变量6：\(device.name) 多了 \(local.subtracting(cloud).sorted())，云端没满" }
            let key = SyncedPreferenceField.showsLineNumbers.kvsKey(for: .phone)
            if let remote = server.values[key] as? Bool, remote != device.preferences.showsLineNumbers {
                return "不变量6：\(device.name) 行号和云端不一致"
            }
        }
        return nil
    }
}
