// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 起始页上一条个人收藏现在该怎么显示、点了做什么（修复重构计划 3E-6 第 4 件）。
///
/// 收藏不因为找不到目标而自动去掉，只在用户明确的操作里去掉（取消收藏、在 App 里删掉，关 iCloud 云盘、换账号时清本机的 iCloud 收藏）；
/// 找不到的显示成灰色，由用户自己移除。这里只看这一刻的文件索引和 iCloud 的状态，不记历史。
public enum FavoriteStatus: Equatable, Sendable {
    /// 找得到（文件或文件夹），或者在等重新授权（外部文件夹、单独打开的文稿）：照常显示，点了照常打开，或者请用户重新授权。
    case available
    /// 专属 iCloud 容器里的，iCloud 还在连接，或者刚接好、文件索引还没跟上：照常显示（不先闪一下灰），点了提示正在连接。
    case connectingICloud
    /// 专属 iCloud 容器里的，iCloud 用不了（不是连接中）：灰着，点了提示 iCloud 用不了。
    case iCloudUnavailable
    /// 找不到：灰着，点了提示找不到（可能还没同步下来，也可能已经在别处删掉）。
    case missing

    /// 图标按当前索引优先。只有目标暂时不可见时才参考记忆，取消收藏同时忘记类型。
    /// 旧收藏从未出现在索引里时不猜类型，尤其不能靠扩展名识别文件夹。
    public static func rememberedFolders(
        favorites: [String], folders: Set<String>, files: Set<String>, previous: Set<String>
    ) -> Set<String> {
        Set(favorites.filter { path in
            folders.contains(path) || (!files.contains(path) && previous.contains(path))
        })
    }

    /// 显示成灰色。
    public var isDimmed: Bool {
        self == .iCloudUnavailable || self == .missing
    }

    /// - Parameters:
    ///   - exists: 文件索引里有这个文件或文件夹。
    ///   - awaitsReauthorization: 在等重新授权的外部文件夹里，或者是等重新授权的单独打开的文稿。
    ///   - isInICloud: 在专属 iCloud 容器里（逻辑路径带 `iCloud:`）。
    ///   - iCloudIsConnecting: iCloud 容器还在连接，或者接好了、文件索引里还没有它的内容。
    ///   - iCloudIsAvailable: iCloud 容器接好了。
    public static func evaluate(
        exists: Bool,
        awaitsReauthorization: Bool,
        isInICloud: Bool,
        iCloudIsConnecting: Bool,
        iCloudIsAvailable: Bool
    ) -> FavoriteStatus {
        if awaitsReauthorization { return .available }
        // 连接中的 iCloud 收藏一律算连接中：这时文件索引里的 iCloud 部分不是最新的
        if isInICloud, iCloudIsConnecting { return .connectingICloud }
        if exists { return .available }
        if isInICloud, !iCloudIsAvailable { return .iCloudUnavailable }
        return .missing
    }
}
