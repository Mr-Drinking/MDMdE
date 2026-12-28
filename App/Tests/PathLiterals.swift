// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore

// 测试里直接用文字写路径：`"iCloud://笔记/甲.md"`、`"External://资料/甲.md"`，没写开头的是本机的（`"笔记/甲.md"`）。
// 只有测试里能这样写，产品代码里文字和路径传混了编译不过。

extension WorkspacePath: @retroactive ExpressibleByStringLiteral, @retroactive ExpressibleByStringInterpolation {
    public init(stringLiteral value: String) { self.init(test: value) }
    public init(stringInterpolation: PathInterpolation) { self.init(test: stringInterpolation.text) }

    init(test text: String) {
        let shown = ShownPath(test: text)
        self.init(shown.scope, shown.names)
    }

    /// 写给人看的样子，写断言、报错用。
    var address: String { shown.address }
    var inner: String { shown.inner }
    var shown: ShownPath { ShownPath(scope, names) }
}

extension ShownPath: @retroactive ExpressibleByStringLiteral, @retroactive ExpressibleByStringInterpolation {
    public init(stringLiteral value: String) { self.init(test: value) }
    public init(stringInterpolation: PathInterpolation) { self.init(test: stringInterpolation.text) }

    init(test text: String) {
        // 少了斜杠的多半是写漏了，不当成名字
        let isMistyped = ["Local:", "iCloud:", "External:"].contains { text.utf8.starts(with: $0.utf8) && !text.utf8.starts(with: ($0 + "//").utf8) }
        guard !isMistyped, let path = WorkspacePath(stored: text) ?? WorkspacePath(stored: WorkspaceScope.local.prefix + text) else {
            fatalError("测试里的路径写得不对：\(text)")
        }
        self.init(path.scope, path.names)
    }
}

/// 路径里接着写路径：`"\(folder)/甲.md"`。写成普通文字的照旧有警告，要写明是名字还是写全的。
public struct PathInterpolation: StringInterpolationProtocol {
    fileprivate var text = ""

    public init(literalCapacity: Int, interpolationCount: Int) {}
    public mutating func appendLiteral(_ literal: String) { text += literal }
    public mutating func appendInterpolation(_ path: WorkspacePath) { text += path.address }
    public mutating func appendInterpolation(_ value: some CustomStringConvertible) { text += value.description }
}
