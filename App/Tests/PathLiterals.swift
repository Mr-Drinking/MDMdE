// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import CryptoKit
import Foundation
import MarkdownCore

// 测试里直接用文字写路径：`"iCloud://笔记/甲.md"`、`"External://资料/甲.md"`，没写开头的是本机的（`"笔记/甲.md"`）。
// 只有测试里能这样写，产品代码里文字和路径传混了编译不过。

/// 外部文件夹写的是挂上时的名字，路径的头一级换成由那个名字算出来的编号；工作区也要这样给（`WorkspaceStore(newFolderID:)`）才对得上。
/// 以后名字变了，照旧写挂上时的。移除以后再挂上的也还是同一个编号，要测编号有没有重用的不能用它：不给 `newFolderID`，拿挂上时交回的路径。
enum TestFolderID {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var names: [String: String] = [:]

    static func of(_ name: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(name.precomposedStringWithCanonicalMapping.utf8)).prefix(16))
        let id = digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        lock.withLock { names[id.uuidString] = name }
        return id
    }

    /// 不是上面算出来的为 nil。
    static func name(of id: String) -> String? { lock.withLock { names[id] } }

    /// 照挂上那一刻在列表里会叫什么算，`defaults` 里存着已经挂了哪些。
    static func maker(_ defaults: UserDefaults) -> (String) -> UUID {
        { folderName in
            var used = Set(ExternalFolderTable.decode(defaults.data(forKey: "mdmde_mountedFolderBookmarks_v1")).table.rows.map(\.name))
            return of(ExternalFolderNaming.unique(folderName, among: &used))
        }
    }
}

extension WorkspacePath: @retroactive ExpressibleByStringLiteral, @retroactive ExpressibleByStringInterpolation {
    public init(stringLiteral value: String) { self.init(test: value) }
    public init(stringInterpolation: PathInterpolation) { self.init(test: stringInterpolation.text) }

    init(test text: String) {
        let shown = ShownPath(test: text)
        // 接着写随机编号的路径，头一级已经是编号
        func root(_ name: String) -> String { UUID(uuidString: name)?.uuidString ?? TestFolderID.of(name).uuidString }
        self.init(shown.scope, shown.isExternal ? shown.names.prefix(1).map(root) + shown.names.dropFirst() : shown.names)
    }

    /// 用例里怎么写它，写断言、报错用。外部文件夹是挂上时的名字，现在叫什么问 `WorkspaceStore.shown`。
    var address: String { shown.address }
    var inner: String { shown.inner }
    var shown: ShownPath { ShownPath(scope, isExternal ? names.prefix(1).map { TestFolderID.name(of: $0) ?? $0 } + names.dropFirst() : names) }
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
