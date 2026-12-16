// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 云端收藏记录里有、这台设备的磁盘上还没有的那几条（容器规范相对路径），和每条首次收到的时间。
///
/// 文件同步比收藏记录慢：新设备先拿到收藏记录，文件过一阵才落盘。这期间在本机改收藏、把本机的 iCloud 收藏写上云端时，
/// 要把这几条一并带上（`ICloudFavoriteCodec.extractCanonicalFavorites` 的 `preservingUnresolved`），
/// 不然就把别的设备上的收藏抹掉了。
///
/// 留多久：元数据初扫完成之前一直留着（分不清是「还没同步到」还是「已经在别处删了」）；
/// 初扫完成以后，一条从首次收到起再留 `gracePeriod` 秒，过了还没出现就当它已经在别处删了，不再带上。
/// 路径和时间由这个类型一起改、一起清，外面只读 `preserved`。
public struct UnresolvedRemoteFavorites: Equatable, Sendable {
    /// 初扫完成以后，一条收藏从首次收到起再留多久（秒）。
    public static let gracePeriod: TimeInterval = 300

    /// 还留着的那几条，按最近一次合并给出的顺序；写云端收藏时一并带上。
    public private(set) var preserved: [String] = []
    /// 每条首次收到的时间。过了宽限期的那条也记着（它还在云端记录里），这样它不会重新计时。
    private var firstSeen: [String: Date] = [:]

    public init() {}

    /// 没有要留着的。
    public var isEmpty: Bool { preserved.isEmpty }

    /// 全部忘掉：换了 Apple 账号、关了 iCloud 云盘、关了同步。之后再收到的重新计时。
    public mutating func removeAll() {
        preserved = []
        firstSeen = [:]
    }

    /// 合并过一次云端收藏以后调用。
    /// - Parameters:
    ///   - unresolved: 这次合并里云端有、本机磁盘上还没有的收藏（`FavoriteMergeResult.unresolvedRemoteCanonicalFavorites`）。
    ///     不在里面的旧条目连同时间一起忘掉：它要么已经落盘，要么已经不在云端记录里。
    ///   - finishedInitialGather: 元数据初扫是否已经完成。
    ///   - now: 现在的时间。
    public mutating func update(with unresolved: [String], finishedInitialGather: Bool, now: Date) {
        let stillUnresolved = Set(unresolved)
        firstSeen = firstSeen.filter { stillUnresolved.contains($0.key) }
        var kept: [String] = []
        for item in unresolved {
            let seen = firstSeen[item] ?? now
            firstSeen[item] = seen
            if !finishedInitialGather || now.timeIntervalSince(seen) < Self.gracePeriod {
                kept.append(item)
            }
        }
        preserved = kept
    }
}
