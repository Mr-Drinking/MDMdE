// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 按 GB/T 15834—2011《标点符号用法》4.5.3.5 拼中文引号并列项：
// 标有引号的并列成分之间通常不用顿号（如“甲”“乙”等3篇文稿）。

import Foundation

public enum QuotedListFormatting {
    /// 找不到上次打开的文稿轻提示：去重排序；2 篇用「和」，3 篇及以上列出前两篇并写明总数。
    public static func missingDocuments(_ names: [String]) -> String? {
        let unique = Set(names).sorted()
        guard !unique.isEmpty else { return nil }
        let list = switch unique.count {
        case 1: "“\(unique[0])”"
        case 2: "“\(unique[0])”和“\(unique[1])”"
        default: "“\(unique[0])”“\(unique[1])”等\(unique.count)篇文稿"
        }
        return "找不到上次打开的\(list)，可能已被移动或删除"
    }
}
