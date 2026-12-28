// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 文件索引的一份：各扫各的，一份卡在提供器上，别的照常。
public enum IndexPart: Hashable, Sendable {
    /// App 自己的文稿目录。
    case local
    /// 专属 iCloud 容器。
    case iCloud
    /// 挂着的一个外部文件夹，按它在挂载表里的编号。
    case external(UUID)

    /// 这条路径在这一份里。
    public func contains(_ path: WorkspacePath) -> Bool {
        switch self {
        case .local: path.scope == .local
        case .iCloud: path.isInICloud
        case .external(let id): path.isSameOrDescendant(of: WorkspacePath(externalFolder: id))
        }
    }

    /// 成批读这里的文稿排哪一队（`FileCoordination`）。外部文件夹不按名字：停住的那个移除以后，后来的可能还叫这个名字，不能排进占满的那一队。
    public var readingLane: String {
        switch self {
        case .local: "local"
        case .iCloud: "iCloud"
        case .external(let id): id.uuidString
        }
    }
}

/// 一份数据（本机文稿目录、专属 iCloud 容器、一个外部文件夹）现在齐不齐（重构 R9）。
///
/// 索引里查不到一篇文稿，可能是没有了，也可能是还没看到。清理记录、恢复备份、打开、新建以前都先问它，不各自拿几个标志去拼。
/// 各份各有各的，一份没齐不影响别的。它照此刻的事实现算，不另存，也不等通知：换了账号、重新连接以后再问，就是新的答案。
public enum DataStage: Equatable, Hashable, Sendable {
    /// 还没有结果，会自己来：正在连接、还没扫到。
    case waiting
    /// 有一部分读不出：那里面查不到的，不知道是没有还是没看到。下次扫描再试。
    case incomplete
    /// 用不了，要用户做点什么才会好：iCloud 冻结着、不可用，外部文件夹等重新授权。
    case unavailable
    /// 没有这一份：iCloud 云盘关着，外部文件夹移除了。
    case absent
    /// 齐了：查不到的就是没有。
    case complete

    /// 查不到的能不能当成没有了。不能的时候，它的标签页、最近项目、收藏和备份都留着。
    public var isConclusive: Bool { self == .complete || self == .absent }

    /// 专属 iCloud 容器。
    /// - Parameters:
    ///   - isConnecting: 正在取容器，或者刚收到新状态、还没换上。
    ///   - isIndexed: 索引里的 iCloud 部分是按现在这个容器扫的。
    public static func iCloud(
        isFrozen: Bool, isConnecting: Bool, isTurnedOff: Bool, isAvailable: Bool, isIndexed: Bool, isFullyListed: Bool
    ) -> DataStage {
        if isFrozen { return .unavailable }
        if isConnecting { return .waiting }
        if isTurnedOff { return .absent }
        guard isAvailable else { return .unavailable }
        guard isIndexed else { return .waiting }
        return isFullyListed ? .complete : .incomplete
    }

    /// 挂着的一个外部文件夹。`isReachable`：书签找得到、读得了，不用重新授权。
    public static func folder(isScanned: Bool, isReachable: Bool, isFullyListed: Bool) -> DataStage {
        guard isScanned else { return .waiting }
        guard isReachable else { return .unavailable }
        return isFullyListed ? .complete : .incomplete
    }
}
