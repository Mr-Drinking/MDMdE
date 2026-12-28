// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 工作区里的位置：在哪一处，和从那里往下一级一级的名字（ADR-007「打开与工作区」）。
// 链接、地址栏里写的文字怎么认成它，在 WorkspaceLogic.swift。

import Foundation

/// 文稿存在哪一处：App 自己的本机工作区、专属 iCloud 容器、用「打开文件夹…」挂进来的本机文件夹，都含里面的 Git 仓库。
public enum WorkspaceScope: String, CaseIterable, Hashable, Sendable {
    case local
    case iCloud
    case external

    /// 路径写全时的开头（作者定）。写法照网址，只写一段的`iCloud/…`会和同名的文件夹分不清。
    public var prefix: String {
        switch self {
        case .local: "Local://"
        case .iCloud: "iCloud://"
        case .external: "External://"
        }
    }

    /// 文件面板里这一节的标题（作者定，2026-12-14）：本地工作区、iCloud工作区、我的iPhone（iPad 上为我的iPad，和「文件」App 一致）。
    /// `localDeviceName` 是 `iPhone` 或 `iPad`（App 的 `WorkspaceStore.localDeviceName`）。
    /// 「我的」加设备名只在这里拼：用「打开文件夹…」挂整个「我的iPhone」时那一行也叫这个名字（`ExternalFolderNaming`）。
    public func sectionTitle(localDeviceName: String) -> String {
        switch self {
        case .local: "本地工作区"
        case .iCloud: "iCloud工作区"
        case .external: "我的\(localDeviceName)"
        }
    }
}

/// 工作区里的一个文件、文件夹在哪：哪一处，和从那里往下各级的名字。
///
/// 两样分开记，名字也一级一级分开存：名字里有什么字都只是名字，本机里叫 `iCloud:笔记` 的文件夹不会当成 iCloud 里的，也没有地方要去切斜杠。
///
/// 写成一串文字只有一种，写全的 `address`（`iCloud://笔记/甲.md`）：给人看、拷贝、写进链接、存盘都是它，`init(address:)` 读回来。
///
/// `==` 和当键用时不分 NFC、NFD，同 Swift 的文字比较。磁盘上只换了写法的要分出来用 `isSpelledLike`，大小写也不分的用 `folded`。
public struct WorkspacePath: Hashable, Sendable {
    public let scope: WorkspaceScope
    /// 从根文件夹起各级的名字，散文件只有一级。空的是放着根文件夹、散文件的那一节自己（`iCloud://`）。
    /// 外部文件夹的第一级是它在列表里的名字（`ExternalFolderNaming`）。
    public let names: [String]

    /// 每个都是磁盘上的一级名字，不能是空的，也不能带斜杠。
    public init(_ scope: WorkspaceScope, _ names: [String] = []) {
        assert(names.allSatisfy { !$0.isEmpty && !$0.hasScalar("/") }, "不是一级一级的名字：\(names)")
        self.init(scope, known: names[...])
    }

    /// 从已有的路径上取来的，不用再看一遍。
    private init(_ scope: WorkspaceScope, known names: ArraySlice<String>) {
        self.scope = scope
        self.names = Array(names)
    }

    public var isInICloud: Bool { scope == .iCloud }
    public var isExternal: Bool { scope == .external }

    // MARK: 往上、往下

    /// 最后一级的名字。那一节自己没有名字，是空的。
    public var name: String { names.last ?? "" }
    /// 名字的扩展名，不带点。
    public var pathExtension: String { (name as NSString).pathExtension }

    /// 所在的文件夹。根文件夹、散文件直接放在那一节里，为 nil。
    public var parent: WorkspacePath? { names.count > 1 ? container : nil }
    /// 放着它的那一层：所在的文件夹，根文件夹、散文件的是那一节自己。改名、在旁边新建，都从这里往下接。
    public var container: WorkspacePath { WorkspacePath(scope, known: names.dropLast()) }
    /// 所在的根文件夹。散文件的是它自己。
    public var root: WorkspacePath { WorkspacePath(scope, known: names.prefix(1)) }
    /// 各级所在的文件夹，从最近一级排到根文件夹，不含它自己。
    public var ancestors: [WorkspacePath] {
        names.indices.dropFirst().reversed().map { WorkspacePath(scope, known: names[..<$0]) }
    }

    /// 在哪一处：本机、iCloud，或者哪一个外部文件夹。相对路径走不到别处；一处不回应，别处的照常。
    public var location: WorkspacePath { isExternal ? root : WorkspacePath(scope) }

    public func appending(_ name: String) -> WorkspacePath { appending(contentsOf: CollectionOfOne(name)) }
    public func appending(contentsOf more: some Sequence<String>) -> WorkspacePath { WorkspacePath(scope, names + more) }
    /// 最后一级的名字后面接上 `suffix`：链接里省了的 `.md`。
    func appendingToName(_ suffix: String) -> WorkspacePath { container.appending(name + suffix) }

    // MARK: 比较

    /// 就是 `folder`，或者在它里面，隔几级都算。
    public func isSameOrDescendant(of folder: WorkspacePath) -> Bool { scope == folder.scope && names.starts(with: folder.names) }
    /// 在 `folder` 里面，隔几级都算，不含它自己。
    public func isDescendant(of folder: WorkspacePath) -> Bool { names.count > folder.names.count && isSameOrDescendant(of: folder) }

    /// 写法一个字节都不差。
    public func isSpelledLike(_ other: WorkspacePath) -> Bool { address.utf8.elementsEqual(other.address.utf8) }

    /// 大小写也不分时，拿来比、当键用的。在哪一处照样分。
    public struct Folded: Hashable, Sendable {
        let scope: WorkspaceScope
        let names: String
    }

    public var folded: Folded { Folded(scope: scope, names: PathIdentity.canonicalKey(for: inner)) }

    // MARK: 跟着改名、移动

    /// `folder` 改名、移到 `target` 以后，这条路径变成什么。下面各级的写法不变；不是它、也不在它里面的为 nil。
    public func rewritten(from folder: WorkspacePath, to target: WorkspacePath) -> WorkspacePath? {
        isSameOrDescendant(of: folder) ? target.appending(contentsOf: names.dropFirst(folder.names.count)) : nil
    }

    /// 一批一起改了的（原来的 → 现在的），按最长的那一段只改一次：A→B、B→C 时，A 里的到 B 为止，不接着变成 C。
    public func rewritten(using mappings: [WorkspacePath: WorkspacePath]) -> WorkspacePath? {
        guard !mappings.isEmpty else { return nil }
        for folder in [self] + ancestors {
            if let target = mappings[folder] { return rewritten(from: folder, to: target) }
        }
        return nil
    }

    // MARK: 写成文字

    /// 不写在哪一处的（`笔记/甲.md`）：按路径模糊搜索、换算成云端的路径用。光看它分不出在哪一处，不拿来存、不拿来认。
    public var inner: String { names.joined(separator: "/") }
    /// 从根文件夹里面写起（`写作/大纲.md`）。根文件夹、散文件的是空的。
    public var pathInRoot: String { names.dropFirst().joined(separator: "/") }

    /// 写全的（`Local://斟酌笔记/a.md`、`iCloud://草稿.md`、`External://外部文件夹/a.md`）。写进链接要先编码（`LinkAddress`）。
    public var address: String { scope.prefix + inner }
    /// 放着它的那一层写全的。根文件夹、散文件的只有开头（`Local://`）。
    public var parentAddress: String { container.address }

    /// 「拷贝路径」拷出来的文字。
    public func copyable(_ style: CopyPathStyle) -> String {
        switch style {
        case .long: address
        case .short: parent == nil ? name : pathInRoot
        }
    }

    /// 存下来的 `address` 读回来。开头要一字不差，各级名字都要有；读得回来的，再写出去一个字节都不变，备份的校验和靠这一条。
    /// 用户打的、文稿里写的用 `AddressInput` 认。
    public init?(address: String) {
        for scope in WorkspaceScope.allCases {
            guard let inner = address.removing(prefix: scope.prefix) else { continue }
            let names = inner.isEmpty ? [] : Self.components(of: inner, omittingEmpty: false).map(String.init)
            guard !names.contains("") else { return nil }
            self.init(scope, names)
            return
        }
        return nil
    }
}

extension WorkspacePath: Codable, CodingKeyRepresentable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer(), text = try container.decode(String.self)
        guard let path = WorkspacePath(address: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "不是写全的路径")
        }
        self = path
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(address)
    }

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// 拿路径当键的字典，存成 JSON 对象。
    public var codingKey: any CodingKey { Key(stringValue: address) }
    public init?(codingKey: some CodingKey) { self.init(address: codingKey.stringValue) }
}

extension WorkspacePath: CustomDebugStringConvertible {
    public var debugDescription: String { address }
}

/// 只为先后固定。列给人看的用 `sortedForListing()`。
extension WorkspacePath: Comparable {
    public static func < (lhs: WorkspacePath, rhs: WorkspacePath) -> Bool {
        lhs.scope == rhs.scope ? lhs.names.lexicographicallyPrecedes(rhs.names) : lhs.scope.listingOrder < rhs.scope.listingOrder
    }
}

extension WorkspaceScope {
    /// 在文件面板里是第几节。
    fileprivate var listingOrder: Int {
        switch self {
        case .local: 0
        case .iCloud: 1
        case .external: 2
        }
    }
}

extension WorkspacePath {
    /// 列给人看时的先后：几处混在一起的，先后同文件面板的各节，本机在前；再比名字，数字按大小，同「文件」App。
    /// 要比很多次的先取好，不在每次比较时再拼。
    struct ListingOrder {
        private let section: Int
        private let text: String

        init(_ path: WorkspacePath) { (section, text) = (path.scope.listingOrder, path.inner) }

        func isBefore(_ other: Self) -> Bool {
            section == other.section ? text.localizedStandardCompare(other.text) == .orderedAscending : section < other.section
        }
    }

    /// 列给人看时排在 `other` 前面。
    func isListed(before other: WorkspacePath) -> Bool { ListingOrder(self).isBefore(ListingOrder(other)) }
}

extension Sequence<WorkspacePath> {
    /// 按列给人看的先后排。
    public func sortedForListing() -> [WorkspacePath] {
        map { (path: $0, order: WorkspacePath.ListingOrder($0)) }.sorted { $0.order.isBefore($1.order) }.map(\.path)
    }
}

extension DefaultStringInterpolation {
    /// 直接放进 `"\(…)"` 会印出整个结构，编译器不报错。这里给一个警告，仓库里不许有警告。
    @available(*, deprecated, message: "路径不能直接放进文字里：给人看名字用 name，写全的用 address")
    public mutating func appendInterpolation(_ path: WorkspacePath) { appendInterpolation(path.address) }

    @available(*, deprecated, message: "路径不能直接放进文字里：给人看名字用 name，写全的用 address")
    public mutating func appendInterpolation(_ path: WorkspacePath?) { appendInterpolation(path?.address ?? "") }
}
