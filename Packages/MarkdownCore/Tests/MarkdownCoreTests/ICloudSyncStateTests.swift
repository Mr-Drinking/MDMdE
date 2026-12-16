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
