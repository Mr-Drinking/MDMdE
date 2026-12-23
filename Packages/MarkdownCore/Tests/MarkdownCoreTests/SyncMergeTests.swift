// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

#if canImport(CryptoKit)
import CryptoKit
#endif

/// 设置与收藏共用的三方合并，六条规则逐条测（R1，决定第六节第 4 条）。
final class ThreeWayMergeTests: XCTestCase {
    private typealias Change = ThreeWayMerge.Change<String>

    private func merge(
        local: [String: String], remote: [String: String], baseline: [String: String]?
    ) -> ThreeWayMerge.Result<String, String> {
        ThreeWayMerge.merge(local: local, remote: remote, baseline: baseline)
    }

    /// 规则 1、3：本机比基线的新增、修改、删除，写到云端；本机不动。
    func testLocalChangesGoToTheCloud() {
        let base = ["改": "旧", "删": "在", "留": "同"]
        let r = merge(local: ["改": "新", "增": "加", "留": "同"], remote: base, baseline: base)
        XCTAssertEqual(r.remote, ["改": .set("新"), "增": .set("加"), "删": .remove])
        XCTAssertEqual(r.local, [:])
        XCTAssertEqual(r.merged, ["改": "新", "增": "加", "留": "同"])
    }

    /// 规则 2、3：云端比基线的新增、修改、删除，套到本机；云端不动。
    func testRemoteChangesComeToThisDevice() {
        let base = ["改": "旧", "删": "在", "留": "同"]
        let r = merge(local: base, remote: ["改": "新", "增": "加", "留": "同"], baseline: base)
        XCTAssertEqual(r.local, ["改": .set("新"), "增": .set("加"), "删": .remove])
        XCTAssertEqual(r.remote, [:])
        XCTAssertEqual(r.merged, ["改": "新", "增": "加", "留": "同"])
    }

    /// 两边各改各的键：都保留（两台设备同时各加一条收藏都在）。
    func testChangesToDifferentKeysAreBothKept() {
        let base = ["甲": "1"]
        let r = merge(local: ["甲": "1", "本机加": "a"], remote: ["甲": "1", "云端加": "b"], baseline: base)
        XCTAssertEqual(r.merged, ["甲": "1", "本机加": "a", "云端加": "b"])
        XCTAssertEqual(r.local, ["云端加": .set("b")])
        XCTAssertEqual(r.remote, ["本机加": .set("a")])
    }

    /// 规则 4：同一个键两边都动过，以本机为准：两边都改、本机删云端改、本机改云端删、两边都新加。
    func testLocalWinsWhenBothSidesChangedTheSameKey() {
        let base = ["都改": "旧", "本机删": "旧", "云端删": "旧"]
        let r = merge(
            local: ["都改": "本机", "云端删": "本机改", "都加": "本机"],
            remote: ["都改": "云端", "本机删": "云端改", "都加": "云端"],
            baseline: base
        )
        XCTAssertEqual(r.merged, ["都改": "本机", "云端删": "本机改", "都加": "本机"])
        XCTAssertEqual(r.remote, ["都改": .set("本机"), "本机删": .remove, "云端删": .set("本机改"), "都加": .set("本机")])
        XCTAssertEqual(r.local, [:])
    }

    /// 规则 5：两边已经相同的键不动，基线是什么都一样（两边都删了、都改成同一个值）。
    func testKeysAlreadyEqualOnBothSidesAreLeftAlone() {
        let r = merge(local: ["同改": "新", "原样": "x"], remote: ["同改": "新", "原样": "x"], baseline: ["同改": "旧", "都删": "在"])
        XCTAssertEqual(r.local, [:])
        XCTAssertEqual(r.remote, [:])
        XCTAssertEqual(r.merged, ["同改": "新", "原样": "x"])
    }

    /// 规则 6：没有基线时取并集，同一个键以云端为准，什么都不删。
    func testWithoutBaselineTakeTheUnionAndPreferTheCloud() {
        let r = merge(local: ["只在本机": "a", "两边都有": "本机"], remote: ["只在云端": "b", "两边都有": "云端"], baseline: nil)
        XCTAssertEqual(r.merged, ["只在本机": "a", "只在云端": "b", "两边都有": "云端"])
        XCTAssertEqual(r.local, ["只在云端": .set("b"), "两边都有": .set("云端")])
        XCTAssertEqual(r.remote, ["只在本机": .set("a")])
        XCTAssertFalse(r.local.values.contains(.remove))
        XCTAssertFalse(r.remote.values.contains(.remove))
    }

    /// 空的基线和没有基线不一样：空基线时云端多出来的是别的设备新加的，本机少的不会被删。
    func testEmptyBaselineIsNotMissingBaseline() {
        let r = merge(local: [:], remote: ["云端加": "b"], baseline: [:])
        XCTAssertEqual(r.local, ["云端加": .set("b")])
        let gone = merge(local: [:], remote: [:], baseline: ["都删了": "x"])
        XCTAssertEqual(gone, ThreeWayMerge.Result())
    }

    /// 合并完再合并一次：什么都不用改（合并结果存作基线后是稳定的）。
    func testMergingAgainWithTheNewBaselineChangesNothing() {
        let first = merge(local: ["a": "1", "b": "本机"], remote: ["b": "云端", "c": "3"], baseline: ["b": "旧"])
        var local = ["a": "1", "b": "本机"]
        var remote = ["b": "云端", "c": "3"]
        for (key, change) in first.local {
            if case .set(let value) = change { local[key] = value } else { local[key] = nil }
        }
        for (key, change) in first.remote {
            if case .set(let value) = change { remote[key] = value } else { remote[key] = nil }
        }
        XCTAssertEqual(local, remote)
        let second = merge(local: local, remote: remote, baseline: first.merged)
        XCTAssertEqual(second.local, [:])
        XCTAssertEqual(second.remote, [:])
        XCTAssertEqual(second.merged, first.merged)
    }
}

final class SHA256DigestTests: XCTestCase {
    func testKnownVectors() {
        XCTAssertEqual(
            SHA256Digest.hexString(SHA256Digest.hash(Array("".utf8))),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        XCTAssertEqual(
            SHA256Digest.hexString(SHA256Digest.hash(Array("abc".utf8))),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        XCTAssertEqual(
            SHA256Digest.hexString(SHA256Digest.hash(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        )
    }

    #if canImport(CryptoKit)
    /// 和系统的实现对照：长度跨过 55、56、64 字节的边界，含中文。
    func testMatchesCryptoKit() {
        for length in [0, 1, 55, 56, 57, 63, 64, 65, 119, 120, 128, 1000] {
            let bytes = (0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
            XCTAssertEqual(SHA256Digest.hash(bytes), Array(SHA256.hash(data: Data(bytes))), "长度 \(length)")
        }
        let text = Array("笔记/二〇二六/今天的日记.md".utf8)
        XCTAssertEqual(SHA256Digest.hash(text), Array(SHA256.hash(data: Data(text))))
    }
    #endif
}

/// 收藏的键、值和本机条目（R1，决定第六节第 3、7、8、10 条）。
final class FavoriteSyncTests: XCTestCase {

    // MARK: 键

    func testKeyIsPrefixPlusFirstSixteenBytesOfTheHash() {
        let key = FavoriteSyncKey.key(forCanonicalPath: "笔记/甲.md")
        XCTAssertEqual(key, "mdmde_fav_v2_c37fbc641df189a03e04e2c83ca0dd91")
        XCTAssertEqual(key.utf16.count, 45)
        XCTAssertTrue(FavoriteSyncKey.isFavoriteKey(key))
        XCTAssertFalse(FavoriteSyncKey.isFavoriteKey("mdmde_p_phone_themeRaw"))
        // 路径再长键名也是 45 个字符（KVS 键名上限 128 个 UTF-16 字符）
        let long = String(repeating: "很长的文件夹名/", count: 40) + "文稿.md"
        XCTAssertEqual(FavoriteSyncKey.key(forCanonicalPath: long).utf16.count, 45)
    }

    /// 大小写不同、组合字符写法不同、首尾带斜杠的同一条落在同一个键上；不同的路径键不同。
    func testKeyIgnoresCaseNormalizationAndSlashes() {
        let key = FavoriteSyncKey.key(forCanonicalPath: "README.md")
        XCTAssertEqual(key, "mdmde_fav_v2_5a831ea67cf5cf8703b0de46901ab25b")
        XCTAssertEqual(FavoriteSyncKey.key(forCanonicalPath: "Readme.md"), key)
        XCTAssertEqual(FavoriteSyncKey.key(forCanonicalPath: "/readme.md/"), key)
        let composed = "笔记/Caf\u{e9}.md"
        let decomposed = "笔记/CAFE\u{301}.md"
        XCTAssertEqual(FavoriteSyncKey.key(forCanonicalPath: composed), FavoriteSyncKey.key(forCanonicalPath: decomposed))
        XCTAssertTrue(FileNameCollisionRules.equalsCaseInsensitively(composed, decomposed))
        XCTAssertNotEqual(FavoriteSyncKey.key(forCanonicalPath: "笔记/甲.md"), FavoriteSyncKey.key(forCanonicalPath: "笔记/乙.md"))
        XCTAssertNotEqual(FavoriteSyncKey.key(forCanonicalPath: "笔记"), FavoriteSyncKey.key(forCanonicalPath: "笔记/笔记"))
    }

    // MARK: 值

    func testRecordRoundTripsThroughThePropertyList() {
        let record = FavoriteSyncRecord(path: "笔记/Readme.md", isFolder: false, addedAt: 1_800_000_000.5)
        XCTAssertEqual(FavoriteSyncRecord(propertyList: record.propertyList), record)
        XCTAssertEqual(record.key, FavoriteSyncKey.key(forCanonicalPath: "笔记/README.md"))
        // KVS 读回来的数字是 NSNumber
        let bridged: [String: Any] = ["path": "笔记", "folder": NSNumber(value: true), "addedAt": NSNumber(value: 12)]
        XCTAssertEqual(FavoriteSyncRecord(propertyList: bridged), FavoriteSyncRecord(path: "笔记", isFolder: true, addedAt: 12))
    }

    func testMalformedRecordsAreRejected() {
        XCTAssertNil(FavoriteSyncRecord(propertyList: nil))
        XCTAssertNil(FavoriteSyncRecord(propertyList: ["笔记/甲.md"]))
        XCTAssertNil(FavoriteSyncRecord(propertyList: ["path": "笔记/甲.md", "folder": false]))
        XCTAssertNil(FavoriteSyncRecord(propertyList: ["path": "", "folder": false, "addedAt": 1.0]))
        XCTAssertNil(FavoriteSyncRecord(propertyList: ["path": "../甲.md", "folder": false, "addedAt": 1.0]))
        XCTAssertNil(FavoriteSyncRecord(propertyList: ["path": "a:b.md", "folder": false, "addedAt": 1.0]))
        XCTAssertNil(FavoriteSyncRecord(propertyList: ["path": "甲.md", "folder": false, "addedAt": Double.nan]))
    }

    // MARK: 本机条目

    private func entry(_ location: FavoriteLocation, _ addedAt: Double, folder: Bool = false) -> FavoriteEntry {
        FavoriteEntry(location: location, isFolder: folder, addedAt: addedAt)
    }

    func testEntriesRoundTripThroughJSON() throws {
        let entries = [entry(.workspace("本地/草稿.md"), 3), entry(.iCloud("笔记"), 2, folder: true), entry(.workspace("Device:外部/甲.md"), 1)]
        let data = try JSONEncoder().encode(entries)
        XCTAssertEqual(try JSONDecoder().decode([FavoriteEntry].self, from: data), entries)
    }

    /// 列表按收藏时间从新到旧，时间一样的保持原来的先后；重新收藏置顶。
    func testListIsNewestFirstAndRefavoritingMovesToTop() {
        var entries = [entry(.workspace("旧.md"), 1), entry(.workspace("同时甲.md"), 5), entry(.workspace("同时乙.md"), 5), entry(.workspace("新.md"), 9)]
        XCTAssertEqual(FavoriteEntries.displayList(entries, roots: [], showsICloud: true).map(\.path), ["新.md", "同时甲.md", "同时乙.md", "旧.md"])

        let at = FavoriteEntries.nextAddedAt(now: 3, entries: entries)
        XCTAssertGreaterThan(at, 9, "本机时钟慢了，新收藏也排在最前面")
        entries = FavoriteEntries.adding(entry(.workspace("旧.md"), at), to: entries)
        XCTAssertEqual(entries.count, 4)
        XCTAssertEqual(FavoriteEntries.displayList(entries, roots: [], showsICloud: true).map(\.path), ["旧.md", "新.md", "同时甲.md", "同时乙.md"])
        XCTAssertEqual(FavoriteEntries.nextAddedAt(now: 100, entries: entries), 100)
    }

    /// iCloud 条目大小写不同的算同一条：重新收藏换掉旧的那条；本机条目按路径原样。
    func testICloudEntriesWithDifferentCaseAreTheSameFavorite() {
        var entries = [entry(.iCloud("笔记/Readme.md"), 1), entry(.workspace("本地/a.md"), 2)]
        entries = FavoriteEntries.adding(entry(.iCloud("笔记/README.md"), 3), to: entries)
        XCTAssertEqual(entries.map(\.location), [.workspace("本地/a.md"), .iCloud("笔记/README.md")])
        entries = FavoriteEntries.adding(entry(.workspace("本地/A.md"), 4), to: entries)
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(FavoriteEntries.removing(.iCloud("笔记/readme.md"), from: entries).count, 2)
    }

    /// 关了「使用iCloud云盘」：iCloud 条目不显示，记录不动；同步记录只有 iCloud 条目。
    func testICloudEntriesAreHiddenWithoutTouchingTheRecords() {
        let entries = [entry(.iCloud("笔记/甲.md"), 2), entry(.workspace("本地/草稿.md"), 1)]
        XCTAssertEqual(FavoriteEntries.displayList(entries, roots: [], showsICloud: false).map(\.path), ["本地/草稿.md"])
        XCTAssertEqual(
            FavoriteEntries.syncRecords(entries),
            [FavoriteSyncKey.key(forCanonicalPath: "笔记/甲.md"): FavoriteSyncRecord(path: "笔记/甲.md", isFolder: false, addedAt: 2)]
        )
    }

    /// 合并得出的本机改动套到条目上：iCloud 的按键增删改，本机条目不动；以云端为准时 iCloud 条目整个换掉。
    func testApplyingMergeChangesAndReplacingICloudEntries() {
        let a = FavoriteSyncRecord(path: "笔记/甲.md", isFolder: false, addedAt: 1)
        let b = FavoriteSyncRecord(path: "笔记/乙.md", isFolder: false, addedAt: 2)
        let entries = [FavoriteEntry(record: a), FavoriteEntry(record: b), entry(.workspace("本地/草稿.md"), 0)]
        let renamed = FavoriteSyncRecord(path: "笔记/甲.md", isFolder: true, addedAt: 5)
        let c = FavoriteSyncRecord(path: "丙.md", isFolder: false, addedAt: 3)
        let applied = FavoriteEntries.applying([a.key: .set(renamed), b.key: .remove, c.key: .set(c)], to: entries)
        XCTAssertEqual(FavoriteEntries.syncRecords(applied), [a.key: renamed, c.key: c])
        XCTAssertTrue(applied.contains(entry(.workspace("本地/草稿.md"), 0)))

        let replaced = FavoriteEntries.replacingICloudEntries(of: entries, with: [c.key: c])
        XCTAssertEqual(FavoriteEntries.syncRecords(replaced), [c.key: c])
        XCTAssertEqual(replaced.count, 2)
    }

    /// 图标按当前索引优先：索引里看得到的按索引改，看不到的照旧（原来 `FavoriteStatus.rememberedFolders` 的用例改写）。
    func testFolderFlagsFollowTheIndexAndKeepMemoryWhileUnseen() {
        let entries = [
            entry(.workspace("目录.md"), 4), entry(.workspace("已变成文件"), 3, folder: true),
            entry(.workspace("暂时失联"), 2, folder: true), entry(.workspace("旧收藏"), 1),
        ]
        let folders: Set<String> = ["目录.md", "未收藏"]
        let files: Set<String> = ["已变成文件"]
        let items = FavoriteEntries.displayList(entries, roots: [], showsICloud: true)
        let updated = FavoriteEntries.updatingFolderFlags(entries, listed: items) { path in
            folders.contains(path) ? true : files.contains(path) ? false : nil
        }
        XCTAssertEqual(updated.filter(\.isFolder).map(\.location), [.workspace("目录.md"), .workspace("暂时失联")])
    }

    /// 旧版本机收藏转成条目：按原先后补收藏时间（第一条最新），类型以索引为准、看不到的看旧类型表；
    /// iCloud 的换成规范路径（容器还没接上也行），重复的只留一条。
    func testLegacyLocalFavoritesAreConvertedOnce() {
        let roots = [ICloudRootMapping(workspaceName: "iCloud:笔记 2", relativeRoot: "笔记")]
        let entries = FavoriteEntries.convertingLegacy(
            paths: ["iCloud:笔记 2/甲.md", "本地/草稿.md", "iCloud:未同步", "本地/草稿.md", "本地/没了", "Device:外部/乙.md"],
            folders: ["iCloud:未同步", "本地/没了", "本地/草稿.md"],
            roots: roots,
            now: 1000,
            indexedIsFolder: { $0 == "本地/草稿.md" ? false : nil }
        )
        XCTAssertEqual(entries, [
            entry(.iCloud("笔记/甲.md"), 1000),
            entry(.workspace("本地/草稿.md"), 999),
            entry(.iCloud("未同步"), 998, folder: true),
            entry(.workspace("本地/没了"), 997, folder: true),
            entry(.workspace("Device:外部/乙.md"), 996),
        ])
        XCTAssertEqual(
            FavoriteEntries.displayList(entries, roots: roots, showsICloud: true).map(\.path),
            ["iCloud:笔记 2/甲.md", "本地/草稿.md", "iCloud:未同步", "本地/没了", "Device:外部/乙.md"]
        )
    }

    // MARK: 上限

    private func records(_ count: Int, from start: Int = 0, at time: (Int) -> Double) -> [String: FavoriteSyncRecord] {
        var result: [String: FavoriteSyncRecord] = [:]
        for i in start..<(start + count) {
            let record = FavoriteSyncRecord(path: "收藏/\(i).md", isFolder: false, addedAt: time(i))
            result[record.key] = record
        }
        return result
    }

    /// 同步的收藏最多 800 条：本机新加、云端还没有的那几条只留本机，先留新的；不写上云端，也不进基线，
    /// 下次合并还是本机新加的，照旧不写。没超过就原样交回。
    func testFavoritesBeyondTheLimitStayOnThisDevice() {
        let remote = records(798, at: { Double($0) })
        var local = remote
        let newer = records(3, from: 1000, at: { Double($0) })
        local.merge(newer) { $1 }
        let merged = ThreeWayMerge.merge(local: local, remote: remote, baseline: remote)
        let capped = FavoriteSyncLimit.capping(merged, remote: remote)
        XCTAssertTrue(capped.isOverLimit)
        XCTAssertEqual(capped.result.merged.count, 800)
        let written = Set(capped.result.remote.compactMap { key, change -> String? in
            if case .set(let record) = change { return record.path } else { return nil }
        })
        XCTAssertEqual(written, ["收藏/1001.md", "收藏/1002.md"])
        XCTAssertEqual(capped.result.local, [:])

        // 下次合并：本机多出来的那一条还是本机新加的，照旧只留本机
        var remoteAfter = remote
        for (key, change) in capped.result.remote { if case .set(let r) = change { remoteAfter[key] = r } }
        let again = FavoriteSyncLimit.capping(
            ThreeWayMerge.merge(local: local, remote: remoteAfter, baseline: capped.result.merged), remote: remoteAfter
        )
        XCTAssertTrue(again.isOverLimit)
        XCTAssertEqual(again.result.remote, [:])
        XCTAssertEqual(again.result.local, [:])

        let small = ThreeWayMerge.merge(local: newer, remote: [:], baseline: nil)
        let notCapped = FavoriteSyncLimit.capping(small, remote: [:])
        XCTAssertFalse(notCapped.isOverLimit)
        XCTAssertEqual(notCapped.result, small)
    }

    /// 合并收藏：两台设备各加一条、一台删一条，大小写不同的同一条只占一个键（用记录走一遍合并）。
    func testMergingRecordsFromTwoDevices() {
        let shared = FavoriteSyncRecord(path: "笔记/甲.md", isFolder: false, addedAt: 1)
        let gone = FavoriteSyncRecord(path: "笔记/乙.md", isFolder: false, addedAt: 2)
        let mine = FavoriteSyncRecord(path: "本机加.md", isFolder: false, addedAt: 3)
        let theirs = FavoriteSyncRecord(path: "云端加.md", isFolder: false, addedAt: 4)
        let baseline = [shared.key: shared, gone.key: gone]
        let result = ThreeWayMerge.merge(
            local: [shared.key: shared, gone.key: gone, mine.key: mine],
            remote: [shared.key: shared, theirs.key: theirs],
            baseline: baseline
        )
        XCTAssertEqual(result.local, [gone.key: .remove, theirs.key: .set(theirs)])
        XCTAssertEqual(result.remote, [mine.key: .set(mine)])
        XCTAssertEqual(Set(result.merged.values.map(\.path)), ["笔记/甲.md", "本机加.md", "云端加.md"])
    }
}

/// 设置走同一个合并函数时用的口径（R1b，决定第六节第 16 条）：全部 14 项都列出，默认值也是值；
/// 云端没有的键、认不出的值当作没变，取基线里的。
final class SyncedPreferencesSyncMapTests: XCTestCase {
    func testFullMapListsAllFieldsIncludingDefaults() {
        let payload = SyncedPreferencesPayload(showsLineNumbers: true, themeRaw: "dark")
        XCTAssertEqual(payload.fullMap.count, SyncedPreferenceField.allCases.count)
        XCTAssertEqual(payload.fullMap[.showsLineNumbers], .bool(true))
        XCTAssertEqual(payload.fullMap[.usesOLEDBlack], .bool(false))
        XCTAssertEqual(SyncedPreferencesPayload(syncMap: payload.fullMap), payload)
    }

    /// 云端读到的键：旧写法换成现在的，默认值照样列出；认不出的、云端没有的取基线里的，没有基线就不列。
    func testRemoteValuesAreNormalizedAndMissingKeysKeepTheBaseline() {
        let raw: [SyncedPreferenceField: SyncedPreferenceValue] = [
            .themeRaw: .string("深色"),
            .previewModeRaw: .string("auto"),
            .navBehaviorRaw: .string("来自未来"),
            .copyPathStyleRaw: .string("也来自未来"),
            .fontSizeOffset: .double(2.4),
            .lineHeightMultiple: .double(9.9),
            .maxLineWidth: .bool(true),
        ]
        let baseline: [SyncedPreferenceField: SyncedPreferenceValue] = [
            .navBehaviorRaw: .string("switchTab"), .showsLineNumbers: .bool(true),
        ]
        let map = SyncedPreferencesPayload.fullMap(fromRemote: raw, baseline: baseline)
        XCTAssertEqual(map, [
            .themeRaw: .string("dark"), .previewModeRaw: .string("auto"), .fontSizeOffset: .double(2),
            .navBehaviorRaw: .string("switchTab"), .showsLineNumbers: .bool(true),
        ])
        XCTAssertEqual(SyncedPreferencesPayload.fullMap(fromRemote: raw, baseline: nil).count, 3)
        XCTAssertNil(SyncedPreferencesPayload.normalizedValue(.double(1), for: .showsLineNumbers))
        XCTAssertEqual(SyncedPreferencesPayload.normalizedValue(.double(20), for: .fontSizeOffset), .double(8))
    }

    /// 两台同类设备同时改不同的设置：都保留；一台改回默认值，另一台也回到默认值（写的是默认值，不是删键）。
    func testSettingsMergeKeepsChangesFromBothDevices() {
        let base = SyncedPreferencesPayload(themeRaw: "dark").fullMap
        let local = SyncedPreferencesPayload(fontSizeOffset: 2, themeRaw: "dark").fullMap
        let remote = SyncedPreferencesPayload(themeRaw: "dark", previewModeRaw: "split").fullMap
        let result = ThreeWayMerge.merge(local: local, remote: remote, baseline: base)
        XCTAssertEqual(
            SyncedPreferencesPayload(syncMap: result.merged),
            SyncedPreferencesPayload(fontSizeOffset: 2, themeRaw: "dark", previewModeRaw: "split")
        )
        let reset = ThreeWayMerge.merge(local: SyncedPreferencesPayload().fullMap, remote: base, baseline: base)
        XCTAssertEqual(reset.remote, [.themeRaw: .set(.string("system"))])
    }

    /// 升级后第一次合并（没有基线）：云端明确写了默认值，同一项以云端为准（审查 P1·5）。
    func testExplicitCloudDefaultWinsWithoutBaseline() {
        let local = SyncedPreferencesPayload(showsLineNumbers: true).fullMap
        let remote = SyncedPreferencesPayload.fullMap(fromRemote: [.showsLineNumbers: .bool(false)], baseline: nil)
        let result = ThreeWayMerge.merge(local: local, remote: remote, baseline: nil)
        XCTAssertEqual(result.local[.showsLineNumbers], .set(.bool(false)))
        XCTAssertNil(result.remote[.showsLineNumbers])
    }
}
