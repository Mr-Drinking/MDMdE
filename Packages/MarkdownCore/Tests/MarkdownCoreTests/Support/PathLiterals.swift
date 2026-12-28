// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
@testable import MarkdownCore

// 测试里直接用文字写路径：`"iCloud://笔记/甲.md"`、`"External://资料/甲.md"`，没写开头的是本机的（`"笔记/甲.md"`）。
// 只有测试里能这样写，产品代码里文字和路径传混了编译不过。

/// 外部文件夹写的是名字，路径的头一级换成由名字算出来的编号：和名字一点不像，漏查了名字表当场就对不上。
/// 同一个名字总是同一个编号，要测编号有没有被重用的，自己给真随机的。
enum TestFolderID {
    static func of(_ name: String) -> String {
        // 接着写随机编号的路径，头一级已经是编号
        UUID(uuidString: name) == nil ? PathIdentity.nfc(name).utf8.map { String(format: "%02X", $0) }.joined() : name
    }

    /// 不是上面算出来的为 nil。
    static func name(of id: String) -> String? {
        let digits = Array(id.utf8)
        guard !digits.isEmpty, digits.count.isMultiple(of: 2) else { return nil }
        let bytes = stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(decoding: digits[$0...$0 + 1], as: UTF8.self), radix: 16) }
        let name = String(decoding: bytes, as: UTF8.self)
        return of(name) == id ? name : nil
    }
}

extension WorkspacePath: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
    public init(stringLiteral value: String) { self.init(test: value) }

    init(test text: String) { self.init(ShownPath(test: text)) }

    /// 列在文件面板里的 `shown` 是哪一条路径。
    init(_ shown: ShownPath) {
        self.init(shown.scope, shown.isExternal ? shown.names.prefix(1).map(TestFolderID.of) + shown.names.dropFirst() : shown.names)
    }

    /// 写给人看的样子，写断言、报错用。
    var address: String { shown.address }
    var inner: String { shown.inner }
    var shown: ShownPath { ShownPath(scope, isExternal ? names.prefix(1).map { TestFolderID.name(of: $0) ?? $0 } + names.dropFirst() : names) }
}

extension ShownPath: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
    public init(stringLiteral value: String) { self.init(test: value) }

    init(test text: String) {
        // 少了斜杠的多半是写漏了，不当成名字
        let isMistyped = ["Local:", "iCloud:", "External:"].contains { text.utf8.starts(with: $0.utf8) && !text.utf8.starts(with: ($0 + "//").utf8) }
        guard !isMistyped, let path = WorkspacePath(stored: text) ?? WorkspacePath(stored: WorkspaceScope.local.prefix + text) else {
            fatalError("测试里的路径写得不对：\(text)")
        }
        self.init(path.scope, path.names)
    }
}

extension DefaultStringInterpolation {
    mutating func appendInterpolation(_ path: WorkspacePath) { appendInterpolation(path.address) }
    mutating func appendInterpolation(_ path: ShownPath) { appendInterpolation(path.address) }
}

extension ExternalFolderNames {
    /// 这些路径所在的外部文件夹都列着。
    init(listing paths: some Sequence<WorkspacePath>) {
        self.init(Dictionary(paths.filter { $0.isExternal && !$0.names.isEmpty }.map { ($0.names[0], $0.shown.names[0]) }) { first, _ in first })
    }
}
