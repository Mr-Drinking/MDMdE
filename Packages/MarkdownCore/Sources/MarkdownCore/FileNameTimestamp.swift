// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 写进文件名里的时间戳：冲突副本、关页时另存的副本、没有原文件名的附件（`AttachmentMarkup.fileName` 的 `stamp`）共用。
public enum FileNameTimestamp {
    /// `20261216-093005` 这样的写法，精确到秒。固定用 `en_US_POSIX`：不跟着系统的历法和数字写法变。
    /// - Parameter timeZone: 按哪个时区写；不传就按设备当前的时区（单元测试传固定时区）。
    public static func compact(_ date: Date, timeZone: TimeZone? = nil) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if let timeZone { formatter.timeZone = timeZone }
        return formatter.string(from: date)
    }
}
