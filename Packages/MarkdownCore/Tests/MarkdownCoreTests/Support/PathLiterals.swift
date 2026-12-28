// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore

/// 测试里直接用文字写路径：`"iCloud://笔记/甲.md"`、`"External://资料/甲.md"`，没写开头的是本机的（`"笔记/甲.md"`）。
/// 只有测试里能这样写，产品代码里文字和路径传混了编译不过。
extension WorkspacePath: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
    public init(stringLiteral value: String) { self.init(test: value) }

    init(test text: String) {
        // 少了斜杠的多半是写漏了，不当成名字
        let isMistyped = ["Local:", "iCloud:", "External:"].contains { text.utf8.starts(with: $0.utf8) && !text.utf8.starts(with: ($0 + "//").utf8) }
        guard !isMistyped, let path = WorkspacePath(address: text) ?? WorkspacePath(address: WorkspaceScope.local.prefix + text) else {
            fatalError("测试里的路径写得不对：\(text)")
        }
        self = path
    }
}

extension DefaultStringInterpolation {
    mutating func appendInterpolation(_ path: WorkspacePath) { appendInterpolation(path.address) }
}
