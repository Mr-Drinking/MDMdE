// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 选用某个冲突版本写回原件之前，在协调写块里复核磁盘正本（修复重构计划 2B）。
///
/// 写回之前先把磁盘正本备份成冲突副本，备份和写回之间隔着好几次等待：另一台设备可能又存了一版，
/// 这一版没有备份过，直接覆盖就丢了。所以在写块里（别的写入者进不来）重读一次，按字节和备份时读到的比，
/// 不看修改时间（有的文件系统只精确到秒，同一秒里的两次保存分不出来）。只判定，不带副作用。
public enum ConflictOverwriteCheck: Sendable, Equatable {
    /// 和备份时一样：可以写。
    case proceed
    /// 备份之后磁盘又变了：内容不同、原来没有现在有了，或者原来有现在没了。不写，留在冲突里让用户重新选。
    case diskChanged
    /// 文件在，但读不出来：不写，请用户稍后重试。
    case unreadable

    /// - Parameters:
    ///   - backedUp: 备份时读到的磁盘正本；那时原件不存在为 nil。
    ///   - fileExists: 写块里原件此刻在不在。
    ///   - current: 写块里此刻读到的原件；不在或读不出来为 nil。
    public static func evaluate(backedUp: Data?, fileExists: Bool, current: Data?) -> ConflictOverwriteCheck {
        guard fileExists else {
            return backedUp == nil ? .proceed : .diskChanged
        }
        guard let current else { return .unreadable }
        return current == backedUp ? .proceed : .diskChanged
    }
}
