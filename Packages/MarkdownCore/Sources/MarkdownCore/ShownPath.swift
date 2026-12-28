// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 路径写给人看是什么样，和它与 `WorkspacePath` 之间怎么换（ADR-007「打开与工作区」）。

import Foundation

/// 一个文件、文件夹写给人看的路径，也是链接、地址栏里写的：外部文件夹的头一级是它在列表里的名字，别的和 `WorkspacePath` 一样。
///
/// 显示、排先后、拷贝、写进链接都用它。拿它找不到文件，要先换回 `WorkspacePath`；两边由名字表换（`ExternalFolderNames`），忘了查编译不过。
public struct ShownPath: Hashable, Sendable {
    public let scope: WorkspaceScope
    /// 从根文件夹起各级的名字，散文件只有一级。空的是放着根文件夹、散文件的那一节自己（`iCloud://`）。
    public let names: [String]

    public init(_ scope: WorkspaceScope, _ names: [String] = []) {
        self.scope = scope
        self.names = names
    }

    public var isExternal: Bool { scope == .external }

    /// 最后一级的名字。那一节自己没有名字，是空的。
    public var name: String { names.last ?? "" }
    var isMarkdown: Bool { WorkspacePath.isMarkdown(named: name) }
    /// 放着它的那一层：所在的文件夹，根文件夹、散文件的是那一节自己。
    var container: ShownPath { ShownPath(scope, names.dropLast()) }
    func appending(contentsOf more: some Sequence<String>) -> ShownPath { ShownPath(scope, names + more) }
    /// 最后一级的名字后面接上 `suffix`：链接里省了的 `.md`。
    func appendingToName(_ suffix: String) -> ShownPath { container.appending(contentsOf: CollectionOfOne(name + suffix)) }

    /// 大小写也不分时，拿来比、当键用的。
    var folded: WorkspacePath.Folded { WorkspacePath.Folded(scope: scope, names: names) }

    // MARK: 写成文字

    /// 不写在哪一处的（`笔记/甲.md`），按路径模糊搜索用。光看它分不出在哪一处。
    public var inner: String { names.joined(separator: "/") }

    /// 写全的（`Local://斟酌笔记/a.md`、`iCloud://草稿.md`、`External://外部文件夹/a.md`）。写进链接要先编码（`LinkAddress`）。
    public var address: String { scope.prefix + inner }
    /// 放着它的那一层写全的。根文件夹、散文件的只有开头（`Local://`）。
    public var parentAddress: String { container.address }

    /// 「拷贝路径」拷出来的文字。
    public func copyable(_ style: CopyPathStyle) -> String {
        switch style {
        case .long: address
        case .short: names.count > 1 ? names.dropFirst().joined(separator: "/") : name
        }
    }

    // MARK: 列出来的先后

    /// 几处混在一起的，先后同文件面板的各节，本机在前；再比名字，数字按大小，同「文件」App。
    /// 要比很多次的先取好，不在每次比较时再拼。
    struct ListingOrder {
        private let section: Int
        private let text: String

        init(_ path: ShownPath) { (section, text) = (path.scope.listingOrder, path.inner) }

        func isBefore(_ other: Self) -> Bool {
            section == other.section ? text.localizedStandardCompare(other.text) == .orderedAscending : section < other.section
        }
    }

    /// 列给人看时排在 `other` 前面。
    func isListed(before other: ShownPath) -> Bool { ListingOrder(self).isBefore(ListingOrder(other)) }
}

/// 列着的外部文件夹各叫什么。路径的头一级是编号，认的是哪一个文件夹；名字另查，都查这一份。
/// 编号绝不能给人看，更不能写进用户的文稿：别的设备、以后重新挂上的都认不得它，写进去就救不回来。
///
/// 是一个值，要用的时候从工作区取现在的（App 的 `WorkspaceStore.externalNames`）。收它的参数不给默认值：漏传了，外部文件夹会悄悄当成没有打开。
public struct ExternalFolderNames: Hashable, Sendable {
    /// 不在表里的叫什么：移除了的文件夹，还开着没存的旧页。
    static let unlistedName = "未打开的文件夹"

    /// 路径的头一级 → 名字。
    private let names: [String: String]
    /// 反过来，另有一份不分大小写的。名字不分大小写也不重（`ExternalFolderNaming.unique`）。
    private let roots: [String: String], foldedRoots: [String: String]

    /// - Parameter names: 路径的头一级 → 名字。
    public init(_ names: [String: String]) {
        self.names = names
        roots = Dictionary(names.map { ($0.value, $0.key) }) { first, _ in first }
        foldedRoots = Dictionary(names.map { (PathIdentity.canonicalKey(for: $0.value), $0.key) }) { first, _ in first }
    }

    /// 写给人看是什么样。没有列着的外部文件夹说「未打开的文件夹」。
    public func shown(_ path: WorkspacePath) -> ShownPath {
        guard path.isExternal, let root = path.names.first else { return ShownPath(path.scope, path.names) }
        return ShownPath(.external, [names[root] ?? Self.unlistedName] + path.names.dropFirst())
    }

    /// 写着的这一条说的是哪个文件、文件夹。外部文件夹的名字要一字不差，没有列着这个名字的为空。里面的各级不管有没有。
    public func path(of shown: ShownPath) -> WorkspacePath? { replacingFolder(of: shown) { roots[$0] } }

    /// 同上，外部文件夹的名字可以差大小写。里面的各级照原样。
    public func path(closestTo shown: ShownPath) -> WorkspacePath? {
        replacingFolder(of: shown) { roots[$0] ?? foldedRoots[PathIdentity.canonicalKey(for: $0)] }
    }

    private func replacingFolder(of shown: ShownPath, with root: (String) -> String?) -> WorkspacePath? {
        guard shown.isExternal, let name = shown.names.first else { return WorkspacePath(shown.scope, shown.names) }
        return root(name).map { WorkspacePath(.external, [$0] + shown.names.dropFirst()) }
    }
}

extension Sequence<WorkspacePath> {
    /// 按列给人看的先后排。
    public func sortedForListing(_ names: ExternalFolderNames) -> [WorkspacePath] {
        map { (path: $0, order: ShownPath.ListingOrder(names.shown($0))) }.sorted { $0.order.isBefore($1.order) }.map(\.path)
    }
}
