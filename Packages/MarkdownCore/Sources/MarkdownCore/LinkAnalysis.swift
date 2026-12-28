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

        public init(href: String, kind: Kind, line: Int, start: Int, length: Int) {
            self.href = href
            self.kind = kind
            self.line = line
            self.start = start
            self.length = length
        }

        /// 在正文里原样的写法，给人看的：换行连同下一行行首的缩进、引用的 `>` 换成一个空格，太长的截断。没有找到位置的给地址。
        /// `text` 是算出它的那份正文。
        public func source(in text: NSString) -> String {
            guard length > 0, start + length <= text.length else { return href }
            let limit = 200
            let range = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: min(length, limit)))
            // 后面没有别的字的 `>` 是 HTML 标签自己的收尾，要留着
            let lineBreak = #"\s*\n(?:[\s>]*(?=[^\s>])|\s*)"#
            return text.substring(with: range).replacingOccurrences(of: lineBreak, with: " ", options: .regularExpression)
                + (range.length < length ? "…" : "")
        }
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

    /// 预览里显示出来的一个标题，没有字的也算。
    public struct Heading: Equatable, Hashable, Sendable, Decodable {
        public let line: Int
        /// 套在列表、引用、脚注里面。
        public let isNested: Bool

        public init(line: Int, isNested: Bool) {
            self.line = line
            self.isNested = isNested
        }
    }

    public let links: [Link]
    public let anchors: [Anchor]
    /// 预览里显示出来的全部标题，大纲不列的（引用里的）也在内。要照着标题改正文的，以这里为准。
    public let headings: [Heading]

    init(links: [Link], anchors: [Anchor], headings: [Heading] = []) {
        self.links = links
        self.anchors = anchors
        self.headings = headings
    }

    /// 链接里 `#` 后面那一段（可以是百分号编码）跳到第几行（从 0 数），跳不到为空。
    ///
    /// 规则同预览的 `anchorTarget`：先按 `id` 找带 `user-content-` 前缀的，照原样的、转成小写的都算；再找 `id`、`name` 照原样的。
    /// 标题在网页里的 `id` 都带这个前缀。都没有时，空的和 `top` 是页首，`L10` 是第 10 行。
    public func line(of fragment: String) -> Int? {
        let id = fragment.removingPercentEncoding ?? fragment, prefix = Self.headingPrefix
        // 网页逐码元比：同一个字的两种写法（NFC、NFD）跳不到，`==` 却当成一样
        for name in [prefix + id, prefix + id.lowercased(), id].map(\.utf8) {
            let heading = name.starts(with: prefix.utf8) ? name.dropFirst(prefix.utf8.count) : nil
            let found = anchors.first { anchor in
                switch anchor.kind {
                case .heading: heading?.elementsEqual(anchor.id.utf8) == true
                case .id: name.elementsEqual(anchor.id.utf8)
                case .name: false
                }
            }
            if let found { return found.line }
        }
        let named = anchors.first { $0.kind == .name && $0.id.utf8.elementsEqual(id.utf8) }
        return named?.line ?? Self.lineWithoutAnchor(fragment)
    }

    /// 跳不跳得到。
    public func reaches(_ fragment: String) -> Bool { line(of: fragment) != nil }

    /// 不用有锚点也跳得到的在哪一行：空的和 `top` 是页首；`L10`、`L10-L20` 说的就是第几行。别的为空。
    static func lineWithoutAnchor(_ fragment: String) -> Int? {
        let id = fragment.removingPercentEncoding ?? fragment
        if id.isEmpty || id.lowercased() == "top" { return 0 }
        guard id.range(of: "^L[0-9]+(-L?[0-9]+)?$", options: .regularExpression) != nil else { return nil }
        // 大得 `Int` 装不下的也是「很靠后」，跳的时候停在文末。封顶：再大的转成 `Double` 又转回来会溢出
        return min(max(0, (Int(id.dropFirst().prefix(while: \.isNumber)) ?? .max) - 1), Int(Int32.max))
    }

    private static let headingPrefix = "user-content-"
}

/// 链接指向哪儿。只看写法和文稿在哪儿，不管那里有没有东西。
public enum LinkDestination: Equatable, Sendable {
    /// 网址、邮件、电话、别的 App。
    case external
    /// 本篇里的位置，`#` 后面那一段。
    case here(fragment: String)
    /// 工作区里的一个文件、文件夹，也许还有 `#` 后面那一段。照写法认的：外部文件夹列没列着这个名字，要去名字表里查。
    case path(ShownPath, fragment: String?)
    /// 放着根文件夹的那一层：只写了 `iCloud://`，或者 `../` 正好走到那里。
    case section(WorkspaceScope)
    /// 设置里的一级，`Settings://` 后面写的（`SettingsMap.match(_:)`）。
    case settings(String)
    /// 斟酌自己的地址，开头写错了，改对开头是这个链接（`AddressInput.corrected`）。后面的名字对不对见 `corrections(of:)`。
    case misspelled(String)
    /// 够不着的地方，或者写得不像路径。App 看不到那里，说不出有没有。
    case unreachable

    /// 指着 iCloud 里的一处，开头写错的照改对了的算。
    public var isInICloud: Bool {
        switch self {
        case .path(let path, _): path.scope == .iCloud
        case .section(let scope): scope == .iCloud
        case .misspelled(let corrected): LinkDestination(href: corrected).isInICloud
        case .external, .here, .settings, .unreachable: false
        }
    }

    /// 链接里 `#` 后面那一段，没写为空。
    public static func fragment(of href: String) -> String? { href.split(atFirst: "#").after }

    /// 点链接、断链检查、反向链接都照它认，路径见 `ShownPath.resolveLink`。
    /// - Parameter documentPath: 写在哪一篇里。写全的地址从哪一篇里看都一样，可以不给。
    public init(href: String, in documentPath: ShownPath = ShownPath(.local), isMedia: Bool = false) {
        let (place, fragment) = href.split(atFirst: "#"), address = AddressInput(link: href)
        if place.isEmpty {
            self = .here(fragment: fragment ?? "")
        } else if let address, address.place == .settings, !isMedia {
            self = .settings(address.path)
        } else if !isMedia, let corrected = AddressInput.corrected(href) {
            self = .misspelled(corrected)
        } else if address == nil, place.hasPrefix("//") || WorkspacePath.hasExternalURIScheme(place) {
            self = .external
        } else if let path = ShownPath.resolveLink(place, from: documentPath, isMedia: isMedia) {
            self = .path(path, fragment: fragment)
        } else if !isMedia, let scope = ShownPath.section(of: place, from: documentPath) {
            self = .section(scope)
        } else {
            self = .unreachable
        }
    }

    /// 开头改对了的链接（`misspelled`），后面的名字只差大小写的、斜杠也打成全角的一起改对，照着写就打得开。写对了的、没有的不在里面。
    /// 一次给一批，索引只过一遍。
    public static func corrections(
        of links: Set<String>, files: Set<WorkspacePath>, folders: Set<WorkspacePath>, names: ExternalFolderNames, settings: SettingsMap
    ) -> [String: String] {
        let found = caseCorrections(of: links, files: files, folders: folders, names: names, settings: settings)
        // 名字里真有 `／` 的先照原样找，找不到的才当成打错了
        let narrowed = Dictionary(uniqueKeysWithValues: links.subtracting(found.keys).filter {
            !isListed($0, files: files, folders: folders, names: names, settings: settings)
        }.compactMap { link in
            let narrow = link.replacingOccurrences(of: "／|%EF%BC%8F", with: "/", options: [.regularExpression, .caseInsensitive])
            return narrow == link ? nil : (link, narrow)
        })
        let corrected = caseCorrections(of: Set(narrowed.values), files: files, folders: folders, names: names, settings: settings)
        return found.merging(narrowed.mapValues { corrected[$0] ?? $0 }) { first, _ in first }
    }

    private static func isListed(
        _ link: String, files: Set<WorkspacePath>, folders: Set<WorkspacePath>, names: ExternalFolderNames, settings: SettingsMap
    ) -> Bool {
        switch LinkDestination(href: link) {
        case .path(let path, _):
            LocalLinkMatch.listed(LocalLinkMatch.names(writtenAs: path, in: link), writtenAs: link, files: files, folders: folders, names: names) != nil
        case .settings(let path): if case .exact = settings.match(path) { true } else { false }
        case .external, .here, .section, .misspelled, .unreachable: false
        }
    }

    private static func caseCorrections(
        of links: Set<String>, files: Set<WorkspacePath>, folders: Set<WorkspacePath>, names: ExternalFolderNames, settings: SettingsMap
    ) -> [String: String] {
        /// 换掉写错的路径，`#`、`?` 后面的留着
        func rewrite(_ link: String, to address: String) -> String {
            let rest = String(String.UnicodeScalarView(link.unicodeScalars.drop { $0 != "#" && $0 != "?" }))
            return LinkAddress.encoded(address) + (WorkspacePath.isFolderLink(link) ? "/" : "") + rest
        }
        var found: [String: String] = [:], unlisted: [String: [ShownPath]] = [:]
        for link in links {
            switch LinkDestination(href: link) {
            case .settings(let path):
                if case .caseMismatch(let place) = settings.match(path) { found[link] = LinkAddress.encoded(settings.path(to: place)) }
            case .path(let path, _):
                let written = LocalLinkMatch.names(writtenAs: path, in: link)
                if LocalLinkMatch.listed(written, writtenAs: link, files: files, folders: folders, names: names) == nil { unlisted[link] = written }
            case .external, .here, .section, .misspelled, .unreachable: break
            }
        }
        let actualFiles = LocalLinkMatch.caseVariants(of: Set(unlisted.values.joined()), in: files, names: names)
        let actualFolders = LocalLinkMatch.caseVariants(of: Set(unlisted.values.map { $0[0] }), in: folders, names: names)
        for (link, written) in unlisted {
            guard let actual = LocalLinkMatch.caseVariant(of: written, writtenAs: link, files: actualFiles, folders: actualFolders) else { continue }
            found[link] = rewrite(link, to: names.shown(actual).address)
        }
        return found
    }
}
