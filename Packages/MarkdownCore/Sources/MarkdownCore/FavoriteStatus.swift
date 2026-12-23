// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 起始页上一条个人收藏现在该怎么显示、点了做什么（修复重构计划 3E-6 第 4 件）。
///
/// 收藏不因为找不到目标而自动去掉，只在用户明确的操作里去掉（取消收藏、在 App 里删掉，关 iCloud 云盘、换账号时清本机的 iCloud 收藏）；
/// 找不到的显示成灰色，由用户自己移除。这里只看这一刻的文件索引和 iCloud 的状态，不记历史。
public enum FavoriteStatus: Equatable, Sendable {
    /// 找得到（文件或文件夹），或者所在的外部文件夹还没扫到、读不出、等重新授权：照常显示，点了照常打开，或者请用户重新授权。
    case available
    /// 专属 iCloud 容器里的，iCloud 还没有结果（在连接、文件索引还没跟上）：照常显示（不先闪一下灰），点了提示正在连接。
    case connectingICloud
    /// 专属 iCloud 容器里的，iCloud 用不了（不是连接中）：灰着，点了提示 iCloud 用不了。
    case iCloudUnavailable
    /// 找不到：灰着，点了提示找不到（可能还没同步下来，也可能已经在别处删掉）。
    case missing

    /// 显示成灰色。
    public var isDimmed: Bool {
        self == .iCloudUnavailable || self == .missing
    }

    /// - Parameters:
    ///   - exists: 文件索引里有这个文件或文件夹。
    ///   - isInICloud: 在专属 iCloud 容器里（逻辑路径带 `iCloud:`）。
    ///   - stage: 它所在的那一份齐不齐。
    public static func evaluate(exists: Bool, isInICloud: Bool, stage: DataStage) -> FavoriteStatus {
        guard isInICloud else { return exists || !stage.isConclusive ? .available : .missing }
        switch stage {
        // 还没有结果时，文件索引里的 iCloud 部分不是最新的，找得到也算连接中
        case .waiting: return .connectingICloud
        // 冻结、不可用、关着的时候，即使旧索引里曾有记录也一律灰显（R11）
        case .unavailable, .absent: return .iCloudUnavailable
        // 所在的文件夹列不出：照常显示，点了再说暂时无法访问
        case .incomplete: return .available
        case .complete: return exists ? .available : .missing
        }
    }
}
