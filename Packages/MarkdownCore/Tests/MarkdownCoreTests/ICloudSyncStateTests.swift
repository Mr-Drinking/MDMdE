// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 云端来的收藏怎么进本机的列表（修复重构计划 3E-6 第 4 件；R1 起收藏存成条目，原来测 `ICloudFavoriteCodec.mergeFavorites` 的用例改写成测
/// 条目的显示列表和三方合并）。
///
/// 收藏不因为找不到目标而去掉，只在用户明确的操作里去掉；合并和显示都没有时间、初扫完成与否这样的输入。
final class ICloudFavoriteKeepingTests: XCTestCase {

    private let roots = [ICloudRootMapping(workspaceName: "iCloud:笔记", relativeRoot: "笔记")]

    /// 一串云端记录，第一条最新。
    private func cloudEntries(_ paths: [String], newest: Double = 100) -> [FavoriteEntry] {
        paths.enumerated().map { FavoriteEntry(location: .iCloud($0.element), isFolder: false, addedAt: newest - Double($0.offset)) }
    }

    /// 云端记录里有、这台设备上还没有文件的（顶级文件夹在不在都一样），照样换算成逻辑路径进列表，按收藏时间排。
    func testRemoteEntriesWithoutLocalFilesAreListed() {
        let entries = cloudEntries(["笔记/甲.md", "未同步/子/乙.md", "散稿.md", "笔记", "未同步"])
            + [FavoriteEntry(location: .workspace("本地/草稿.md"), isFolder: false, addedAt: 1)]
        XCTAssertEqual(
            FavoriteEntries.displayList(entries, roots: roots, showsICloud: true).map(\.path),
            ["iCloud:笔记/甲.md", "iCloud:未同步/子/乙.md", "iCloud:散稿.md", "iCloud:笔记", "iCloud:未同步", "本地/草稿.md"]
        )
    }

    /// 并多少次都还在，先后也不变：找不到的不会过一阵就被丢掉。iCloud 容器还在连接（映射表是空的）时照样显示。
    func testRepeatedMergesKeepEntriesThatNeverArrive() {
        var entries = cloudEntries(["笔记/甲.md", "未同步/乙.md"]) + [FavoriteEntry(location: .workspace("本地/草稿.md"), isFolder: false, addedAt: 1)]
        let remote = FavoriteEntries.syncRecords(entries)
        var baseline: [String: FavoriteSyncRecord]?
        for _ in 0..<5 {
            let result = ThreeWayMerge.merge(local: FavoriteEntries.syncRecords(entries), remote: remote, baseline: baseline)
            entries = FavoriteEntries.applying(result.local, to: entries)
            baseline = result.merged
            XCTAssertEqual(result.remote, [:])
        }
        let expected = ["iCloud:笔记/甲.md", "iCloud:未同步/乙.md", "本地/草稿.md"]
        XCTAssertEqual(FavoriteEntries.displayList(entries, roots: roots, showsICloud: true).map(\.path), expected)
        XCTAssertEqual(FavoriteEntries.displayList(entries, roots: [], showsICloud: true).map(\.path), expected)
    }

    /// 显示出来的逻辑路径换回去还是同一个规范路径，顶级文件夹在不在映射表里都一样（iCloud 用不了时映射表是空的）。
    /// 本机的名字带序号的，照映射表换算回去。
    func testListedEntriesRoundTripToTheSameCloudRecord() {
        let remote = ["笔记/甲.md", "未同步/子/乙.md", "散稿.md", "笔记", "未同步"]
        let entries = cloudEntries(remote)
        for mapping in [roots, []] {
            let listed = FavoriteEntries.displayList(entries, roots: mapping, showsICloud: true)
            XCTAssertEqual(listed.map { FavoriteLocation.forLogicalPath($0.path, roots: mapping) }, remote.map(FavoriteLocation.iCloud))
        }
        XCTAssertEqual(FavoriteLocation.forLogicalPath("本地/草稿.md", roots: roots), .workspace("本地/草稿.md"))
        XCTAssertEqual(FavoriteLocation.forLogicalPath("Device:外部/丙.md", roots: roots), .workspace("Device:外部/丙.md"))

        let numbered = [ICloudRootMapping(workspaceName: "iCloud:笔记 2", relativeRoot: "笔记")]
        XCTAssertEqual(FavoriteLocation.forLogicalPath("iCloud:笔记 2/甲.md", roots: numbered), .iCloud("笔记/甲.md"))
        XCTAssertEqual(FavoriteLocation.forLogicalPath("iCloud:笔记 2", roots: numbered), .iCloud("笔记"))
    }

    /// 别的设备上取消了收藏（或者在 App 里删掉了）：本机跟着去掉，这台设备上有没有那个文件都一样；
    /// 本机工作区、外部文件夹里的收藏不动。
    func testEntriesDroppedFromTheCloudRecordLeaveTheList() {
        let entries = cloudEntries(["笔记/甲.md", "未同步/乙.md", "笔记/丁.md"])
            + [FavoriteEntry(location: .workspace("本地/草稿.md"), isFolder: false, addedAt: 50),
               FavoriteEntry(location: .workspace("Device:外部/丙.md"), isFolder: false, addedAt: 40)]
        let local = FavoriteEntries.syncRecords(entries)
        let remote = local.filter { $0.value.path != "未同步/乙.md" }
        let result = ThreeWayMerge.merge(local: local, remote: remote, baseline: local)
        let merged = FavoriteEntries.applying(result.local, to: entries)
        XCTAssertEqual(
            FavoriteEntries.displayList(merged, roots: roots, showsICloud: true).map(\.path),
            ["iCloud:笔记/甲.md", "iCloud:笔记/丁.md", "本地/草稿.md", "Device:外部/丙.md"]
        )
    }

    /// 大小写：文件还没到时按云端的写法显示；到了以后用本机文件的写法（不会一直灰着），记录不改。
    /// 顶级文件夹名不区分大小写地对映射表，用本机的写法。
    func testSpellingFollowsTheLocalFileOnceItArrives() {
        var existing: Set<String> = []
        let resolve: (String) -> String? = { path in
            existing.first { $0.caseInsensitiveCompare(path) == .orderedSame }
        }
        let entries = cloudEntries(["笔记/Readme.md"])
        XCTAssertEqual(FavoriteEntries.displayList(entries, roots: roots, showsICloud: true, resolveExistingLocalPath: resolve).map(\.path), ["iCloud:笔记/Readme.md"])
        existing = ["iCloud:笔记/README.md"]
        XCTAssertEqual(FavoriteEntries.displayList(entries, roots: roots, showsICloud: true, resolveExistingLocalPath: resolve).map(\.path), ["iCloud:笔记/README.md"])
        XCTAssertEqual(FavoriteEntries.syncRecords(entries).values.map(\.path), ["笔记/Readme.md"])

        let localSpelling = [ICloudRootMapping(workspaceName: "iCloud:Notes", relativeRoot: "Notes")]
        XCTAssertEqual(ICloudFavoriteCodec.logicalPath(forCanonicalPath: "notes/a.md", roots: localSpelling), "iCloud:Notes/a.md")
    }

    /// 顶级文件夹不在映射表里时两个方向的换算；只有 `iCloud:` 路径算专属容器里的，不合法的云端路径不换算。
    func testConversionWithoutTheTopFolderInTheMapping() {
        XCTAssertEqual(ICloudFavoriteCodec.logicalPath(forCanonicalPath: "未同步/子/乙.md", roots: []), "iCloud:未同步/子/乙.md")
        XCTAssertEqual(ICloudFavoriteCodec.logicalPath(forCanonicalPath: "/未同步/乙.md/", roots: []), "iCloud:未同步/乙.md")
        XCTAssertEqual(ICloudFavoriteCodec.canonicalPath(forLogicalPath: "iCloud:未同步/子/乙.md", roots: []), "未同步/子/乙.md")
        XCTAssertEqual(ICloudFavoriteCodec.canonicalPath(forLogicalPath: "iCloud:未同步", roots: []), "未同步")
        XCTAssertNil(ICloudFavoriteCodec.canonicalPath(forLogicalPath: "本地/草稿.md", roots: []))
        XCTAssertNil(ICloudFavoriteCodec.canonicalPath(forLogicalPath: "Device:外部/丙.md", roots: []))
        XCTAssertNil(ICloudFavoriteCodec.logicalPath(forCanonicalPath: "未同步/../乙.md", roots: []))
        XCTAssertNil(ICloudFavoriteCodec.logicalPath(forCanonicalPath: "未同步/a:b.md", roots: []))
        XCTAssertNil(ICloudFavoriteCodec.logicalPath(forCanonicalPath: "/", roots: []))
    }
}

/// iCloud 不可用时这台设备上对 iCloud 收藏的改动（修复重构计划 3E-6 补，作者 2026-12-17 定）。原来是「只把这一次的改动套到云端此刻的记录上」
/// （`canonicalFavorites(applyingLocalChangesFrom:to:onto:roots:)`），R1 起不分可用不可用，一律用三方合并：有基线就分得清
/// 哪些是这台设备改的、哪些是别的设备这期间改的。下面把原来的用例改写成记录上的合并。
final class ICloudFavoriteChangesWhileUnavailableTests: XCTestCase {

    private func records(_ paths: [String]) -> [String: FavoriteSyncRecord] {
        var result: [String: FavoriteSyncRecord] = [:]
        for (i, path) in paths.enumerated() {
            let record = FavoriteSyncRecord(path: path, isFolder: false, addedAt: Double(100 - i))
            result[record.key] = record
        }
        return result
    }

    private func paths(_ records: [String: FavoriteSyncRecord]) -> Set<String> {
        Set(records.values.map(\.path))
    }

    /// 移除的（文件夹里的文稿、容器根目录的散稿、文件夹本身）从云端去掉；别的设备这期间收藏的丙留着，
    /// 别的设备这期间取消了的甲，不因为本机还有它而回来（本机跟着去掉）。
    func testRemovedEntriesLeaveTheCloudRecordAndOtherDevicesChangesStay() {
        let baseline = records(["笔记/甲.md", "笔记/乙.md", "散稿.md", "笔记"])
        let local = records(["笔记/甲.md"])
        let remote = records(["笔记/丙.md", "笔记/乙.md", "散稿.md", "笔记"])
        let result = ThreeWayMerge.merge(local: local, remote: remote, baseline: baseline)
        XCTAssertEqual(paths(result.merged), ["笔记/丙.md"])
        XCTAssertEqual(Set(result.remote.keys), Set(records(["笔记/乙.md", "散稿.md", "笔记"]).keys))
        XCTAssertTrue(result.remote.values.allSatisfy { $0 == .remove })
    }

    /// 只改了本机工作区、外部文件夹的收藏：iCloud 记录不变，不用写。
    func testChangesOutsideICloudLeaveTheCloudRecordAlone() {
        let entries = [
            FavoriteEntry(location: .iCloud("笔记/甲.md"), isFolder: false, addedAt: 2),
            FavoriteEntry(location: .workspace("本地/草稿.md"), isFolder: false, addedAt: 1),
        ]
        let before = FavoriteEntries.syncRecords(entries)
        let after = FavoriteEntries.syncRecords(FavoriteEntries.removing(.workspace("本地/草稿.md"), from: entries)
            + [FavoriteEntry(location: .workspace("Device:外部/丙.md"), isFolder: false, addedAt: 3)])
        XCTAssertEqual(before, after)
        XCTAssertEqual(ThreeWayMerge.merge(local: after, remote: before, baseline: before).remote, [:])
    }

    /// 移除的在云端已经没有了（别的设备先取消了）：不用写。
    func testNothingIsWrittenWhenTheCloudRecordWouldNotChange() {
        let baseline = records(["笔记/甲.md", "笔记/丙.md"])
        let result = ThreeWayMerge.merge(local: records(["笔记/丙.md"]), remote: records(["笔记/丙.md"]), baseline: baseline)
        XCTAssertEqual(result.remote, [:])
        XCTAssertEqual(result.local, [:])
    }

    /// 新收藏的写上云端，云端已有的不重复加。
    func testAddedEntriesGoToTheCloudOnce() {
        let baseline = records(["笔记/丙.md", "笔记/甲.md"])
        let local = baseline.merging(records(["笔记/乙.md", "散稿.md"])) { old, _ in old }
        let result = ThreeWayMerge.merge(local: local, remote: baseline, baseline: baseline)
        XCTAssertEqual(Set(result.remote.keys), Set(records(["笔记/乙.md", "散稿.md"]).keys))
        XCTAssertEqual(result.merged.count, 4)
    }

    /// 大小写只差一点的算同一条（同一个键）：移除「README.md」去掉云端的「Readme.md」；收藏「readme.md」时云端已经有
    /// 「Readme.md」，还是一个键，按本机的写法。
    func testCaseVariantsCountAsTheSameEntry() {
        let cloud = records(["笔记/Readme.md", "笔记/甲.md"])
        let removed = ThreeWayMerge.merge(local: records(["笔记/甲.md"]), remote: cloud, baseline: records(["笔记/README.md", "笔记/甲.md"]))
        XCTAssertEqual(paths(removed.merged), ["笔记/甲.md"])

        let added = ThreeWayMerge.merge(local: records(["笔记/readme.md"]), remote: records(["笔记/Readme.md"]), baseline: [:])
        XCTAssertEqual(added.merged.count, 1)
        XCTAssertEqual(paths(added.merged), ["笔记/readme.md"])
    }

    /// 映射表里有的顶级文件夹照表换算（本机的名字带序号的换回容器里的名字）。
    func testMappedTopFoldersFollowTheMapping() {
        let numbered = [ICloudRootMapping(workspaceName: "iCloud:笔记 2", relativeRoot: "笔记")]
        XCTAssertEqual(FavoriteLocation.forLogicalPath("iCloud:笔记 2/甲.md", roots: numbered), .iCloud("笔记/甲.md"))
        XCTAssertEqual(FavoriteLocation.forLogicalPath("iCloud:笔记 2", roots: numbered), .iCloud("笔记"))
    }
}

/// 起始页上一条收藏该怎么显示（修复重构计划 3E-6 第 4 件）。
final class FavoriteStatusTests: XCTestCase {
    private func status(
        exists: Bool = false,
        reauth: Bool = false,
        iCloud: Bool = false,
        connecting: Bool = false,
        available: Bool = true
    ) -> FavoriteStatus {
        FavoriteStatus.evaluate(
            exists: exists,
            awaitsReauthorization: reauth,
            isInICloud: iCloud,
            iCloudIsConnecting: connecting,
            iCloudIsAvailable: available
        )
    }

    /// 找得到的、等重新授权的照常显示，和 iCloud 的状态无关。
    func testExistingAndReauthorizingFavoritesShowNormally() {
        XCTAssertEqual(status(exists: true), .available)
        XCTAssertEqual(status(exists: true, available: false), .available)
        XCTAssertEqual(status(reauth: true, available: false), .available)
        XCTAssertEqual(status(exists: true, iCloud: true), .available)
    }

    /// iCloud 还在连接（或者接好了、索引还没跟上）：iCloud 收藏照常显示，不先闪一下灰；
    /// 索引里还留着上一回的也算连接中。本机的收藏不受影响。
    func testICloudFavoritesWhileConnectingShowNormally() {
        XCTAssertEqual(status(iCloud: true, connecting: true, available: false), .connectingICloud)
        XCTAssertEqual(status(iCloud: true, connecting: true, available: true), .connectingICloud)
        XCTAssertEqual(status(exists: true, iCloud: true, connecting: true), .connectingICloud)
        XCTAssertEqual(status(connecting: true), .missing)
        XCTAssertEqual(status(exists: true, connecting: true), .available)
    }

    /// iCloud 用不了（不是连接中）：iCloud 收藏灰着，说的是 iCloud 用不了（哪怕旧索引里还留着它）；接好了还找不到的才算找不到。
    func testICloudFavoritesWhileUnavailableAreDimmed() {
        XCTAssertEqual(status(iCloud: true, available: false), .iCloudUnavailable)
        XCTAssertEqual(status(exists: true, iCloud: true, available: false), .iCloudUnavailable)
        XCTAssertEqual(status(iCloud: true, available: true), .missing)
        XCTAssertEqual(status(available: false), .missing)
    }

    func testOnlyUnavailableAndMissingAreDimmed() {
        XCTAssertFalse(FavoriteStatus.available.isDimmed)
        XCTAssertFalse(FavoriteStatus.connectingICloud.isDimmed)
        XCTAssertTrue(FavoriteStatus.iCloudUnavailable.isDimmed)
        XCTAssertTrue(FavoriteStatus.missing.isDimmed)
    }
}
