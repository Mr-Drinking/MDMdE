// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 按 GB/T 15834—2011《标点符号用法》4.5.3.5 拼中文引号并列项：
// 标有引号的并列成分之间通常不用顿号（如“甲”“乙”等3篇文稿）。

import Foundation

public enum QuotedListFormatting {
    /// 找不到上次打开的文稿轻提示：去重排序。
    public static func missingDocuments(_ names: [String]) -> String? {
        documents(Set(names).sorted()).map { "找不到上次打开的\($0)，可能已被移动或删除" }
    }

    /// 说的是哪几篇：2 篇用「和」，3 篇及以上列出前两篇并写明总数。一篇都没有为空。
    public static func documents(_ names: [String]) -> String? {
        switch names.count {
        case 0: nil
        case 1: "“\(names[0])”"
        case 2: "“\(names[0])”和“\(names[1])”"
        default: "“\(names[0])”“\(names[1])”等\(names.count)篇文稿"
        }
    }
}
