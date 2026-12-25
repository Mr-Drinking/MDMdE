// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 一篇文稿里的链接和锚点，由 `LinkAnalyzer` 算出来。解析和预览用的是同一份规则（`Web/Preview/src/markdown.mjs`）：
/// 预览里点得动的才是链接，预览里跳得到的才是锚点。位置按 UTF-16 数，行号从 0 数。
///
/// 编辑器自己的 `InlineParser` 不认引用式链接、HTML 里的链接和换了行的地址，不拿它列链接。
public struct LinkAnalysis: Equatable, Sendable, Decodable {
    public struct Link: Equatable, Hashable, Sendable, Decodable {
        public enum Kind: String, Equatable, Hashable, Sendable, Decodable {
            /// 点得开的。
            case link
            /// 图片、音视频。
            case media
        }

        /// 预览里 `<a href>`、`<img src>` 的那个值。Markdown 写的，非 ASCII 字符已经按百分号编码；原始 HTML 里的照原样。
        public let href: String
        public let kind: Kind
        public let line: Int
        /// 整个链接（`[文字](地址)`、`<a …>`）在正文里的位置。长度为 0 是没有找到，只知道在这一行上下。
        public let start: Int
        public let length: Int
    }

    public struct Anchor: Equatable, Hashable, Sendable, Decodable {
        /// 标题，或者 HTML 里写的 `id`、`name`。
        public enum Kind: String, Equatable, Hashable, Sendable, Decodable {
            case heading, id, name
        }

        /// 链接里 `#` 后面写的。标题的不带 `user-content-` 前缀。
        public let id: String
        public let kind: Kind
        public let line: Int
    }

    public let links: [Link]
    public let anchors: [Anchor]

    /// 链接里 `#` 后面那一段（可以是百分号编码）跳不跳得到，规则同预览的 `anchorTarget`：先按 `id` 找带 `user-content-` 前缀的，
    /// 照原样的、转成小写的都算；再找 `id`、`name` 照原样的。标题在网页里的 `id` 都带这个前缀。
    public func reaches(_ fragment: String) -> Bool {
        if Self.needsNoAnchor(fragment) { return true }
        let id = fragment.removingPercentEncoding ?? fragment, prefix = Self.headingPrefix
        let ids = [prefix + id, prefix + id.lowercased(), id]
        let headings = ids.filter { $0.utf8.starts(with: prefix.utf8) }.map { String($0.unicodeScalars.dropFirst(prefix.unicodeScalars.count)) }
        return anchors.contains { anchor in
            let wanted = switch anchor.kind {
            case .heading: headings
            case .id: ids
            case .name: [id]
            }
            // 网页逐码元比：同一个字的两种写法（NFC、NFD）跳不到，`==` 却当成一样
            return wanted.contains { $0.utf8.elementsEqual(anchor.id.utf8) }
        }
    }

    /// 不看有哪些锚点就知道跳得到：空的和 `top` 是回到页首；`L10`、`L10-L20` 说的是第几行，不是标题，不查。
    static func needsNoAnchor(_ fragment: String) -> Bool {
        let id = fragment.removingPercentEncoding ?? fragment
        return id.isEmpty || id.lowercased() == "top" || id.range(of: #"^L\d+(-L?\d+)?$"#, options: .regularExpression) != nil
    }

    private static let headingPrefix = "user-content-"
}

/// 链接指向哪儿。只看写法和文稿在哪儿，不管那里有没有东西。
public enum LinkDestination: Equatable, Sendable {
    /// 网址、邮件、电话、别的 App。
    case external
    /// 本篇里的位置，`#` 后面那一段。
    case here(fragment: String)
    /// 工作区里的一个路径（逻辑路径），也许还有 `#` 后面那一段。
    case path(String, fragment: String?)
    /// 出了根文件夹，或者写得不像路径。App 看不到那里，说不出有没有。
    case unreachable

    /// 路径的认法和点链接时是同一个（`WorkspacePath.resolveLink`）。
    public init(href: String, in documentPath: String) {
        let (place, fragment) = href.split(atFirst: "#")
        if place.isEmpty {
            self = .here(fragment: fragment ?? "")
        } else if place.hasPrefix("//") || WorkspacePath.hasExternalURIScheme(place) {
            self = .external
        } else if let path = WorkspacePath.resolveLink(place, from: documentPath) {
            self = .path(path, fragment: fragment)
        } else {
            self = .unreachable
        }
    }
}
