// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 云端来的收藏怎么进本机的列表、怎么推回去（修复重构计划 3E-6 第 4 件）。
///
/// 收藏不再因为找不到目标而去掉。原来这里测的是「还没落到本机的云端收藏」留多久（元数据初扫完成以后再留 300 秒），
/// 那一组随 `UnresolvedRemoteFavorites` 一起删了：现在合并和推送都没有时间、初扫完成与否这样的输入，
/// 找不到的收藏不会过一阵就被丢掉，只在用户明确的操作里去掉。
final class ICloudFavoriteKeepingTests: XCTestCase {

    private let roots = [ICloudRootMapping(workspaceName: "iCloud:笔记", relativeRoot: "笔记")]

    /// 云端记录里有、这台设备上还没有文件的（顶级文件夹在不在都一样），照样换算成逻辑路径进列表，按云端记录的先后排在本机列表前面。
    func testRemoteEntriesWithoutLocalFilesAreListed() {
        let merged = ICloudFavoriteCodec.mergeFavorites(
            localFavorites: ["本地/草稿.md"],
            remoteCanonicalFavorites: ["笔记/甲.md", "未同步/子/乙.md", "散稿.md", "笔记", "未同步"],
            roots: roots,
            isPendingICloudLoad: false
        )
        XCTAssertEqual(
            merged,
            ["iCloud:笔记/甲.md", "iCloud:未同步/子/乙.md", "iCloud:散稿.md", "iCloud:笔记", "iCloud:未同步", "本地/草稿.md"]
        )
    }

    /// 并多少次都还在，先后也不变：找不到的不会过一阵就被丢掉。iCloud 容器还在连接时原样交回本机的列表。
    func testRepeatedMergesKeepEntriesThatNeverArrive() {
        let remote = ["笔记/甲.md", "未同步/乙.md"]
        var local = ["本地/草稿.md"]
        for _ in 0..<5 {
            local = ICloudFavoriteCodec.mergeFavorites(
                localFavorites: local,
                remoteCanonicalFavorites: remote,
                roots: roots,
                isPendingICloudLoad: false,
                resolveExistingLocalPath: { _ in nil }
            )
        }
        XCTAssertEqual(local, ["iCloud:笔记/甲.md", "iCloud:未同步/乙.md", "本地/草稿.md"])

        let whileConnecting = ICloudFavoriteCodec.mergeFavorites(
            localFavorites: local,
            remoteCanonicalFavorites: [],
            roots: [],
            isPendingICloudLoad: true
        )
        XCTAssertEqual(whileConnecting, local)
    }

    /// 推回云端时照原样带上：本机列表换算回去和云端记录一样，顶级文件夹在不在映射表里都一样
    /// （iCloud 用不了时映射表是空的）。本机的名字带序号的，照映射表换算回去。
    func testListedEntriesRoundTripToTheSameCloudRecord() {
        let remote = ["笔记/甲.md", "未同步/子/乙.md", "散稿.md", "笔记", "未同步"]
        let merged = ICloudFavoriteCodec.mergeFavorites(
            localFavorites: ["本地/草稿.md", "Device:外部/丙.md"],
            remoteCanonicalFavorites: remote,
            roots: roots,
            isPendingICloudLoad: false
        )
        XCTAssertEqual(ICloudFavoriteCodec.extractCanonicalFavorites(from: merged, roots: roots), remote)
        XCTAssertEqual(ICloudFavoriteCodec.extractCanonicalFavorites(from: merged, roots: []), remote)

        let numbered = [ICloudRootMapping(workspaceName: "iCloud:笔记 2", relativeRoot: "笔记")]
        XCTAssertEqual(
            ICloudFavoriteCodec.extractCanonicalFavorites(from: ["iCloud:笔记 2/甲.md", "iCloud:笔记 2"], roots: numbered),
            ["笔记/甲.md", "笔记"]
        )
    }

    /// 云端记录里没有了（别的设备上取消了收藏，或者在 App 里删掉了）：本机列表跟着去掉，这台设备上有没有那个文件都一样；
    /// 本机工作区、外部文件夹里的收藏不动，先后不变。
    func testEntriesDroppedFromTheCloudRecordLeaveTheList() {
        let local = ["iCloud:笔记/甲.md", "本地/草稿.md", "iCloud:未同步/乙.md", "Device:外部/丙.md", "iCloud:笔记/丁.md"]
        let merged = ICloudFavoriteCodec.mergeFavorites(
            localFavorites: local,
            remoteCanonicalFavorites: ["笔记/丁.md", "笔记/甲.md"],
            roots: roots,
            isPendingICloudLoad: false,
            resolveExistingLocalPath: { $0 == "iCloud:笔记/甲.md" ? $0 : nil }
        )
        XCTAssertEqual(merged, ["iCloud:笔记/甲.md", "本地/草稿.md", "Device:外部/丙.md", "iCloud:笔记/丁.md"])
    }

    /// 大小写：文件还没到时按云端的写法换算；到了以后再并一次，换成本机文件的写法（不会一直灰着）。
    /// 顶级文件夹名不区分大小写地对映射表，用本机的写法。
    func testSpellingFollowsTheLocalFileOnceItArrives() {
        var existing: Set<String> = []
        let resolve: (String) -> String? = { path in
            existing.first { $0.caseInsensitiveCompare(path) == .orderedSame }
        }
        let remote = ["笔记/Readme.md"]
        var local = ICloudFavoriteCodec.mergeFavorites(
            localFavorites: [],
            remoteCanonicalFavorites: remote,
            roots: roots,
            isPendingICloudLoad: false,
            resolveExistingLocalPath: resolve
        )
        XCTAssertEqual(local, ["iCloud:笔记/Readme.md"])

        existing = ["iCloud:笔记/README.md"]
        local = ICloudFavoriteCodec.mergeFavorites(
            localFavorites: local,
            remoteCanonicalFavorites: remote,
            roots: roots,
            isPendingICloudLoad: false,
            resolveExistingLocalPath: resolve
        )
        XCTAssertEqual(local, ["iCloud:笔记/README.md"])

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

/// iCloud 用不了的时候（映射表是空的）这台设备上对 iCloud 收藏的改动怎么推上云端（修复重构计划 3E-6 补，作者 2026-12-17 定）：
/// 只把这一次的改动套到云端此刻的记录上。这时本机列表没和云端记录并过，别的设备这期间的改动只在云端记录里，不能整份盖掉。
final class ICloudFavoriteChangesWhileUnavailableTests: XCTestCase {

    private func apply(from previous: [String], to local: [String], onto remote: [String]?, roots: [ICloudRootMapping] = []) -> [String]? {
        ICloudFavoriteCodec.canonicalFavorites(applyingLocalChangesFrom: previous, to: local, onto: remote, roots: roots)
    }

    /// 移除的（文件夹里的文稿、容器根目录的散稿、文件夹本身）从云端记录里去掉，去前缀换算；云端记录里别的条目和先后不动，
    /// 包括本机列表里还没有的（别的设备这期间收藏的丙）。别的设备这期间取消了的甲，不因为本机列表里还有它而回来。
    func testRemovedEntriesLeaveTheCloudRecordAndOtherDevicesChangesStay() {
        let previous = ["iCloud:笔记/甲.md", "iCloud:笔记/乙.md", "本地/草稿.md", "iCloud:散稿.md", "iCloud:笔记"]
        let local = ["iCloud:笔记/甲.md", "本地/草稿.md"]
        let remote = ["笔记/丙.md", "笔记/乙.md", "散稿.md", "笔记"]
        XCTAssertEqual(apply(from: previous, to: local, onto: remote), ["笔记/丙.md"])
    }

    /// 只改了本机工作区、外部文件夹的收藏，iCloud 收藏没动（换了先后的也不算）：不用写，不拿本机列表盖云端记录。
    func testChangesOutsideICloudLeaveTheCloudRecordAlone() {
        let previous = ["iCloud:笔记/甲.md", "本地/草稿.md", "iCloud:笔记/乙.md"]
        XCTAssertNil(apply(from: previous, to: ["Device:外部/丙.md", "iCloud:笔记/甲.md", "iCloud:笔记/乙.md"], onto: ["笔记/丁.md"]))
        XCTAssertNil(apply(from: previous, to: ["iCloud:笔记/乙.md", "iCloud:笔记/甲.md"], onto: ["笔记/甲.md", "笔记/乙.md"]))
        XCTAssertNil(apply(from: previous, to: previous, onto: nil))
    }

    /// 移除的在云端记录里已经没有了（别的设备先取消了）：不用写。云端还没有记录、移除以后也是空的：不写空数组。
    func testNothingIsWrittenWhenTheCloudRecordWouldNotChange() {
        XCTAssertNil(apply(from: ["iCloud:笔记/甲.md"], to: [], onto: ["笔记/丙.md"]))
        XCTAssertNil(apply(from: ["iCloud:笔记/甲.md"], to: [], onto: []))
        XCTAssertNil(apply(from: ["iCloud:笔记/甲.md"], to: [], onto: nil))
        XCTAssertEqual(apply(from: ["iCloud:笔记/甲.md"], to: [], onto: ["笔记/甲.md"]), [])
    }

    /// 新收藏的插到云端记录最前面，几条按本机列表的先后；云端还没有记录时就是这几条；云端已经有的不重复加。
    func testAddedEntriesGoToTheFrontOnce() {
        XCTAssertEqual(
            apply(from: ["iCloud:笔记/甲.md"], to: ["iCloud:笔记/乙.md", "iCloud:散稿.md", "iCloud:笔记/甲.md"], onto: ["笔记/丙.md", "笔记/甲.md"]),
            ["笔记/乙.md", "散稿.md", "笔记/丙.md", "笔记/甲.md"]
        )
        XCTAssertEqual(apply(from: [], to: ["iCloud:笔记/乙.md"], onto: nil), ["笔记/乙.md"])
        XCTAssertNil(apply(from: [], to: ["iCloud:笔记/乙.md"], onto: ["笔记/甲.md", "笔记/乙.md"]))
    }

    /// 大小写只差一点的算同一条：本机列表里已经换成本机文件写法的「README.md」，移除时去掉云端记录里的「Readme.md」
    /// （不然恢复以后合并按本机的文件认回来）；收藏「readme.md」时云端记录里已经有「Readme.md」，不重复加。
    func testCaseVariantsCountAsTheSameEntry() {
        XCTAssertEqual(apply(from: ["iCloud:笔记/README.md"], to: [], onto: ["笔记/Readme.md", "笔记/甲.md"]), ["笔记/甲.md"])
        XCTAssertNil(apply(from: [], to: ["iCloud:笔记/readme.md"], onto: ["笔记/Readme.md"]))
    }

    /// 映射表里有的顶级文件夹照表换算（本机的名字带序号的换回容器里的名字），和平时推云端一样。
    func testMappedTopFoldersFollowTheMapping() {
        let numbered = [ICloudRootMapping(workspaceName: "iCloud:笔记 2", relativeRoot: "笔记")]
        XCTAssertEqual(
            apply(from: ["iCloud:笔记 2/甲.md", "iCloud:笔记 2"], to: ["iCloud:笔记 2"], onto: ["笔记/甲.md", "笔记"], roots: numbered),
            ["笔记"]
        )
    }
}

/// 起始页上一条收藏该怎么显示（修复重构计划 3E-6 第 4 件）。
final class FavoriteStatusTests: XCTestCase {
    func testFolderMemoryFollowsIndexAndForgetsRemovedFavorites() {
        let folders = FavoriteStatus.rememberedFolders(
            favorites: ["目录.md", "已变成文件", "暂时失联", "旧收藏"],
            folders: ["目录.md", "未收藏"], files: ["已变成文件"],
            previous: ["暂时失联", "已变成文件", "已移除"]
        )
        XCTAssertEqual(folders, ["目录.md", "暂时失联"])
    }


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

    /// iCloud 用不了（不是连接中）：iCloud 收藏灰着，说的是 iCloud 用不了；接好了还找不到的才算找不到。
    func testICloudFavoritesWhileUnavailableAreDimmed() {
        XCTAssertEqual(status(iCloud: true, available: false), .iCloudUnavailable)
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
