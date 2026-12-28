// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 写链接时的补全：光标在不在一个链接的地址里，该列出哪些文件和标题，打的字对得上哪几个，选中以后写成什么，列表什么时候开、什么时候收。
///
/// 输入的规则照 VS Code 1.151.1（作者定）。哪些有意不一样、为什么，在 docs/decisions/004-language-service.md「补全」。
public enum LinkCompletion {
    // MARK: - 光标在哪儿

    /// 该列什么。值是地址里原样写的那一截。
    public enum Request: Equatable, Hashable, Sendable {
        /// 这个文件夹里的文件和文件夹：空的是文稿自己所在的，别的以 `/` 结尾。
        case folder(String)
        /// `#` 前面写着的这一篇的标题，空的是本篇。
        case headings(String)
        /// 写了 `##`：附近的全部文稿（`nearbyDocuments`）的标题，本篇在前。
        case allHeadings
    }

    /// 光标停在一个链接的地址里。位置都是在整篇里的（UTF-16）。
    public struct Place: Equatable, Sendable {
        enum Syntax: Equatable, Sendable { case plain, angled, attribute(quote: Character) }

        /// 地址从哪儿开始。
        public let start: Int
        public let caret: Int
        public let request: Request
        /// 拿来筛的字：最后一个 `/`、`#` 后面到光标，百分号编码已经解开。
        public let typed: String
        /// 还没上屏的字，拆成两截：已经写成路径的，正在打的名字。平时都是空的。
        public let settled: String, composing: String
        /// 选中以后从哪儿换起。
        public let replaceStart: Int
        /// 光标后面还有多长也是这个地址的。
        public let rest: Int
        /// 图片、音视频的地址，只够得着自己根文件夹里的（`ShownPath.resolveLink`）。
        let isMedia: Bool
        /// 光标后面到行末一共还有多长。
        let after: Int
        let syntax: Syntax
    }

    /// 光标在不在链接的地址里。地址还一个字都没写、写的是网址、光标已经在地址外面了，都为空。
    /// 只看光标这一行：`[文字](`、图片、`[标签]: `，和 HTML 的 `href`、`src`。在不在代码里不归这里管。
    /// `allowsSpaces`：正在打的名字里可以有空格。写进地址里本来不行，可是照着文件名打的人不知道，手里有列表时照样拿去筛，选中以后写成 `%20`。
    public static func place(in text: NSString, caret: Int, allowsSpaces: Bool = false) -> Place? {
        place(in: text, composing: NSRange(location: caret, length: 0), allowsSpaces: allowsSpaces)
    }

    /// `composing` 是还没上屏的字，到光标为止。里面打了 `/`、`#` 的是在写路径，到那儿为止当成已经上屏了，后面的当成还没打：
    /// 实体键盘开着拼音，`docs/ro` 会整串留着不上屏。
    public static func place(in text: NSString, composing range: NSRange, allowsSpaces: Bool = false) -> Place? {
        guard NSMaxRange(range) <= text.length else { return nil }
        // 拼音键盘给音节之间垫了细空格：打 `docs/`，先来的是 `do c s/`，过一会儿才理好
        let unsettled = text.substring(with: range).replacingOccurrences(of: "\u{2006}", with: "")
        let unfinished = unsettled.unicodeScalars.reversed().prefix { $0 != "/" && $0 != "#" }.count
        let settled = String(unsettled.unicodeScalars.dropLast(unfinished)), caret = range.location + settled.utf16.count
        let line = text.lineRange(for: range)
        let before = text.substring(with: NSRange(location: line.location, length: range.location - line.location)) + settled
        guard let address = Address(endingAt: before, allowsSpaces: allowsSpaces) ?? Address(autolinkEndingAt: before, allowsSpaces: allowsSpaces) else { return nil }
        let written = address.written
        guard !written.isEmpty else { return nil }
        // 写全的路径（`iCloud://笔记/`）照样列，网址、别的 App、设置不列
        switch LinkDestination(href: written) {
        case .external, .settings, .misspelled: return nil
        case .here, .path, .section, .unreachable: break
        }

        let request: Request, typed: String
        if written.unicodeScalars.starts(with: "##".unicodeScalars) {
            (request, typed) = (.allHeadings, String(written.unicodeScalars.dropFirst(2)))
        } else if case (let path, let fragment?) = written.split(atFirst: "#") {
            (request, typed) = (.headings(path), fragment)
        } else {
            let name = written.unicodeScalars.reversed().prefix { $0 != "/" }.count
            request = .folder(String(written.unicodeScalars.dropLast(name)))
            typed = String(written.unicodeScalars.suffix(name))
        }
        // 图片没有标题可跳。右括号打成了全角的，后面的正文会一直算在地址里，长得不像名字
        if address.isImage && written.unicodeScalars.contains("#") || typed.utf16.count > FuzzyMatch.maxLength { return nil }
        let start = caret - written.utf16.count
        let after = text.substring(with: NSRange(location: NSMaxRange(range), length: NSMaxRange(line) - NSMaxRange(range)))
        return Place(
            start: start, caret: caret, request: request, typed: LinkAddress.decoded(typed),
            settled: settled, composing: String(unsettled.unicodeScalars.suffix(unfinished)),
            replaceStart: request == .allHeadings ? start : caret - typed.utf16.count, rest: address.rest(in: after), isMedia: address.isImage,
            after: after.utf16.count, syntax: address.syntax
        )
    }

    /// 光标停在一个链接的地址里，地址还一个字都没写：是不是图片、音视频的，外面是什么括着。`line` 是这一行到光标为止的字。
    static func emptyAddress(endingAt line: String) -> (isMedia: Bool, syntax: Place.Syntax)? {
        if let address = Address(endingAt: line, allowsSpaces: false) { return address.written.isEmpty ? (address.isImage, address.syntax) : nil }
        // `<地址>`
        return line.hasSuffix("<") ? (false, .angled) : nil
    }

    /// 写到一半的地址，到光标为止。
    private struct Address {
        var written: String
        var syntax = Place.Syntax.plain
        var isImage = false
        /// 收尾的是右括号。不是的，写到空白或者行末为止。
        var endsWithBracket = true
        /// `<iCloud://…>`，收尾的是尖括号，里面不能有空白。
        var isAutolink = false
        /// 链接前面，这一行里还有几个左括号没有收尾，全角的也算。
        var openedOutside = 0

        /// HTML 里写的，别的属性不算。和 `Web/Preview/src/links.mjs` 认的一样。
        private static let attribute = pattern(#"<([a-z]+)\b[^<>]*\s([a-z]+)\s*=\s*(?:"([^"]*)|'([^']*))$"#)
        private static let linkAttributes: [String: Set<String>] = [
            "a": ["href"], "area": ["href"], "img": ["src"], "video": ["src", "poster"], "audio": ["src"], "source": ["src"], "track": ["src"],
        ]
        /// `[标签]: 地址`，脚注 `[^1]: ` 不是。
        private static let definition = pattern(#"^ {0,3}\[(?!\^)(?:\\.|[^\[\]\\])+\]:[ \t]*(<[^<>]*|[^\s<]\S*|)$"#)

        /// 地址后面到右括号为止：空白，也许还有标题。
        private static let ending = pattern(#"^[ \t]+(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\((?:\\.|[^()\\])*\))?[ \t]*\)"#)
        /// `<iCloud://…`，写全的地址不带文字的写法。
        private static let autolink = pattern("<((?:" + AddressInput.schemes.joined(separator: "|") + #")://[^\s<>]*)$"#, options: [])
        /// 有逗号、句号，又没有扩展名：是后面的正文，不是地址。「你好，世界.md」是地址。
        private static let prose = pattern(#"[，。；！？](?!.*\.[a-z0-9]{1,8}(?:[#?].*)?$)"#)

        private static func pattern(_ source: String, options: NSRegularExpression.Options = .caseInsensitive) -> NSRegularExpression {
            // 写死的，错了一跑测试就知道
            try! NSRegularExpression(pattern: source, options: options)
        }

        init?(endingAt line: String, allowsSpaces: Bool) {
            let text = line as NSString, whole = NSRange(location: 0, length: text.length)
            // 正在打的名字里的空格先换成别的字去认，一样长，位置不变
            let before = allowsSpaces ? Self.hidingSpaces(in: line) : line
            if let match = Self.attribute.firstMatch(in: before, range: whole) {
                let tag = text.substring(with: match.range(at: 1)).lowercased(), name = text.substring(with: match.range(at: 2)).lowercased()
                guard Self.linkAttributes[tag]?.contains(name) == true else { return nil }
                let isDouble = match.range(at: 3).location != NSNotFound
                written = text.substring(with: match.range(at: isDouble ? 3 : 4))
                syntax = .attribute(quote: isDouble ? "\"" : "'")
                isImage = tag != "a" && tag != "area"
                return
            }
            if let match = Self.definition.firstMatch(in: before, range: whole) {
                written = text.substring(with: match.range(at: 1))
                endsWithBracket = false
            } else if let link = Self.inlineLink(in: before.utf16Units) {
                written = text.substring(from: link.address)
                isImage = link.isImage
                openedOutside = Self.unpairedBrackets(in: text.substring(to: link.start)).left
            } else {
                return nil
            }
            if written.hasPrefix("<") {
                written.removeFirst()
                guard !written.contains(where: { $0 == "<" || $0 == ">" }) else { return nil }
                syntax = .angled
            } else if endsWithBracket, Self.openBrackets(in: (before as NSString).substring(from: text.length - written.utf16.count)) == nil {
                return nil
            }
        }

        init?(autolinkEndingAt line: String, allowsSpaces: Bool) {
            let text = line as NSString, before = allowsSpaces ? Self.hidingSpaces(in: line) : line
            guard let match = Self.autolink.firstMatch(in: before, range: NSRange(location: 0, length: text.length)) else { return nil }
            written = text.substring(with: match.range(at: 1))
            (syntax, endsWithBracket, isAutolink) = (.angled, false, true)
        }

        /// 最后一个 `/`、`#` 后面的，都没有就是 `](` 后面的。
        private static func hidingSpaces(in line: String) -> String {
            let text = line as NSString
            var start = text.rangeOfCharacter(from: CharacterSet(charactersIn: "/#"), options: .backwards)
            if start.location == NSNotFound { start = text.range(of: "](", options: .backwards) }
            guard start.location != NSNotFound else { return line }
            return text.replacingOccurrences(of: " ", with: "_", range: NSRange(location: NSMaxRange(start), length: text.length - NSMaxRange(start)))
        }

        /// 最后一个 `[文字](`：整个链接从第几个字开始，括号后面第几个是地址的开头。前面配不上方括号的不是链接。
        private static func inlineLink(in units: [UInt16]) -> (start: Int, address: Int, isImage: Bool)? {
            let open: UInt16 = 0x5B, close: UInt16 = 0x5D, bracket: UInt16 = 0x28, backslash: UInt16 = 0x5C, mark: UInt16 = 0x21
            func isEscaped(_ index: Int) -> Bool { !units[..<index].reversed().prefix { $0 == backslash }.count.isMultiple(of: 2) }
            guard let end = units.indices.dropLast().last(where: { units[$0] == close && units[$0 + 1] == bracket }), !isEscaped(end) else { return nil }
            var depth = 0
            for index in (0...end).reversed() where (units[index] == open || units[index] == close) && !isEscaped(index) {
                depth += units[index] == close ? 1 : -1
                guard depth == 0 else { continue }
                let blanks = units[(end + 2)...].prefix { $0 == 0x20 || $0 == 0x09 }.count
                return (index, end + 2 + blanks, index > 0 && units[index - 1] == mark && !isEscaped(index - 1))
            }
            return nil
        }

        /// 把地址断开的空白。全角空格、不换行的空格不算，和 CommonMark 一样。
        private static func isBlank(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || 0x09...0x0D ~= scalar.value }

        /// 还有几个左括号没收尾。中间有空白、右括号配不上对的，光标已经在地址外面了，为空。
        private static func openBrackets(in written: String) -> Int? {
            var depth = 0, isEscaped = false
            for scalar in written.unicodeScalars {
                if isBlank(scalar) { return nil }
                if isEscaped {
                    isEscaped = false
                } else if scalar == "\\" {
                    isEscaped = true
                } else if scalar == "(" {
                    depth += 1
                } else if scalar == ")" {
                    depth -= 1
                }
                if depth < 0 { return nil }
            }
            return depth
        }

        /// 两头配不上对的圆括号各有几个，全角的也算：中文里常一边全角一边半角。
        private static func unpairedBrackets(in text: String) -> (left: Int, right: Int) {
            text.unicodeScalars.reduce(into: (0, 0)) { count, scalar in
                switch scalar {
                case "(", "（": count.0 += 1
                case ")", "）": if count.0 > 0 { count.0 -= 1 } else { count.1 += 1 }
                default: break
                }
            }
        }

        /// 光标后面还有多长是这个地址的，`after` 是这一行后面的字。没有收尾的、看不准的都不算：选中以后这一截会一起换掉，不能把后面的正文删了。
        func rest(in after: String) -> Int {
            let line = after as NSString, length = lengthToEnd(in: line), left = line.substring(to: length)
            // 引号、尖括号没有收尾的，会一直找到后面正文里的那一个
            if syntax != .plain, left.contains(where: { $0 == "<" || $0 == ">" }) { return 0 }
            return Self.prose.firstMatch(in: left, range: NSRange(location: 0, length: length)) == nil ? length : 0
        }

        private func lengthToEnd(in after: NSString) -> Int {
            /// 这个右括号是不是链接自己的。外面还开着几个括号，它后面就要还有那么多个，不够的是外面那一层的，链接还没有收尾。
            func isOwn(_ bracket: Int) -> Bool { Self.unpairedBrackets(in: after.substring(from: bracket)).right > openedOutside }
            var length = 0, depth = Self.openBrackets(in: written) ?? 0
            var isEscaped = !written.unicodeScalars.reversed().prefix { $0 == "\\" }.count.isMultiple(of: 2)
            for scalar in (after as String).unicodeScalars {
                switch syntax {
                case .attribute(let quote): if Character(scalar) == quote { return length }
                case .angled:
                    if isAutolink, Self.isBlank(scalar) { return 0 }
                    if scalar == ">", !isEscaped {
                        // 外面还有圆括号的，后面紧跟着右括号或者标题才是收尾
                        let left = after.substring(from: length + 1), whole = NSRange(location: 0, length: left.utf16.count)
                        return !endsWithBracket || left.hasPrefix(")") || Self.ending.firstMatch(in: left, range: whole) != nil ? length : 0
                    }
                case .plain:
                    if Self.isBlank(scalar) {
                        guard endsWithBracket else { return length }
                        // 后面还有标题：`[文字](地址 "标题")`。不是这样的没有收尾
                        let left = after.substring(from: length)
                        guard let ending = Self.ending.firstMatch(in: left, range: NSRange(location: 0, length: left.utf16.count)) else { return 0 }
                        return isOwn(length + NSMaxRange(ending.range) - 1) ? length : 0
                    }
                    if !isEscaped { depth += scalar == "(" ? 1 : scalar == ")" ? -1 : 0 }
                    if depth < 0, endsWithBracket { return isOwn(length) ? length : 0 }
                }
                isEscaped = scalar == "\\" && !isEscaped
                length += String(scalar).utf16.count
            }
            return syntax == .plain && !endsWithBracket ? length : 0
        }
    }

    // MARK: - 列出来的

    public struct Item: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// 「..」，回上一级。
            case parent
            case folder, file
            /// 几级标题。
            case heading(Int)
            /// HTML 里写的 `id`、`name`。
            case anchor
        }

        public let kind: Kind
        /// 显示的名字。
        public let title: String
        /// 右边的灰字：`##` 列出来的、别的文稿里的标题，写在哪个文件里（相对这一篇的路径）；「..」写上一级叫什么。别的没有。
        public let source: String?
        /// 选中以后写进去的字。
        public let insertion: String
        /// 标题在链接里的写法，照它打的也对得上。
        let slug: String?
    }

    /// 正在写的是哪个文件夹里的，也可以是放着根文件夹、散文件的那一节自己。够不着的、写得不像路径的、没有列着那个外部文件夹的为空。
    public static func folder(at place: Place, in document: WorkspacePath, names: ExternalFolderNames) -> WorkspacePath? {
        guard case .folder(let written) = place.request else { return nil }
        return folder(writtenAs: written, in: document, names: names, isMedia: place.isMedia)
    }

    static func folder(writtenAs written: String, in document: WorkspacePath, names: ExternalFolderNames, isMedia: Bool = false) -> WorkspacePath? {
        // 随便加个名字去认，再看它在哪个文件夹里
        guard !written.contains("?") else { return nil }
        return ShownPath.resolveLink(written + "a", from: names.shown(document), isMedia: isMedia).flatMap { names.path(of: $0.container) }
    }

    /// 一个文件夹（`folder(at:in:)` 认出来的）里的，照给的先后列。上面还够得着的，最前面是「..」。
    /// `node_modules` 和里面的不列，同 VS Code。
    /// - Parameters:
    ///   - folders: 索引里的全部文件夹。
    ///   - names: 外部文件夹各叫什么。写进文稿的是名字。
    ///   - looseFiles: 这一处散在根文件夹外面的文件。
    ///   - sectionTitle: 这一处在文件列表里叫什么（「本地工作区」），放着根文件夹的那一层自己没有名字。
    public static func items(
        for children: [WorkspacePath], folders: Set<WorkspacePath>, names: ExternalFolderNames, looseFiles: [WorkspacePath] = [], sectionTitle: String = "",
        at place: Place, in document: WorkspacePath
    ) -> [Item] {
        let listed = children.filter { !isDependency($0, names) }.map { path in
            let isFolder = folders.contains(path), name = names.shown(path).name
            return Item(
                kind: isFolder ? .folder : .file, title: PathIdentity.nfc(name), source: nil,
                // 前面一个字都没写的，这就是地址的头一级（`LinkAddress.relative`）
                insertion: encoded(name, at: place, encodesColon: place.request == .folder("")) + (isFolder ? "/" : ""), slug: nil
            )
        }
        guard case .folder(let written) = place.request, let address = parentAddress(of: written),
              let parent = folder(writtenAs: address, in: document, names: names, isMedia: place.isMedia),
              let current = folder(at: place, in: document, names: names),
              isWorthListing(parent, from: current, folders: folders, looseFiles: looseFiles) else { return listed }
        let source = parent.names.isEmpty ? sectionTitle : PathIdentity.nfc(names.shown(parent).name)
        return [Item(kind: .parent, title: "..", source: source, insertion: address, slug: nil)] + listed
    }

    /// 从 `current` 回到上一级，有没有东西可选。根文件夹上面那一层只有这一个根文件夹时没有。
    private static func isWorthListing(
        _ parent: WorkspacePath, from current: WorkspacePath, folders: Set<WorkspacePath>, looseFiles: [WorkspacePath]
    ) -> Bool {
        !parent.names.isEmpty || !looseFiles.isEmpty || folders.contains { $0.parent == nil && $0 != current && $0.scope == parent.scope }
    }

    private static func isDependency(_ path: WorkspacePath, _ names: ExternalFolderNames) -> Bool { names.shown(path).names.contains("node_modules") }

    /// 从 `written` 这个文件夹回上一级，地址写成什么。`/` 上面不写。
    private static func parentAddress(of written: String) -> String? {
        var parts = WorkspacePath.components(of: written, omittingEmpty: false).dropLast().map(String.init)
        // 写着名字的去掉名字，`./`、`../` 再往上写一层。全去掉了要留个 `./`，空的地址不列东西
        if let last = parts.last, !["", ".", ".."].contains(last) {
            parts.removeLast()
            if parts.isEmpty { parts = ["."] }
        } else if parts == [""] {
            return nil
        } else {
            parts = parts.filter { $0 != "." } + [".."]
        }
        return parts.joined(separator: "/") + "/"
    }

    /// 一篇文稿里链接跳得到的一处。
    public struct Target: Equatable, Sendable {
        public let kind: Item.Kind
        /// 标题的字，照源码的写法；HTML 的是 `id`。
        public let title: String
        /// 链接里 `#` 后面写的。
        public let id: String
    }

    /// 一篇文稿里链接跳得到的，照在正文里的先后，HTML 的排在标题后面。没有字的标题不列。`analysis` 是从 `text` 算出来的。
    public static func targets(in text: String, _ analysis: LinkAnalysis) -> [Target] {
        let titles = Dictionary(OutlineScanner.everyHeading(in: text).map { ($0.line, $0) }) { first, _ in first }
        var known: Set<[UInt8]> = []
        func isNew(_ anchor: LinkAnalysis.Anchor) -> Bool { !anchor.id.isEmpty && known.insert(Array(anchor.id.utf8)).inserted }
        let headings = analysis.anchors.compactMap { anchor in
            guard anchor.kind == .heading, isNew(anchor), let heading = titles[anchor.line], !heading.title.isEmpty else { return nil as Target? }
            return Target(kind: .heading(heading.level), title: heading.title, id: anchor.id)
        }
        return headings + analysis.anchors.filter { $0.kind != .heading && isNew($0) }.map { Target(kind: .anchor, title: $0.id, id: $0.id) }
    }

    /// 写了 `##` 时要看的别的 Markdown 文稿：同一个根文件夹里的，散文件看那一处的全部。
    /// 别的根文件夹里的也指得到，不列：一处有上万篇时，光标题就有几万个，读和筛都太慢。
    public static func nearbyDocuments(of document: WorkspacePath, in files: Set<WorkspacePath>, names: ExternalFolderNames) -> [WorkspacePath] {
        let place = document.parent == nil ? document.container : document.root
        return files.filter { $0 != document && $0.isDescendant(of: place) && $0.isMarkdown && !isDependency($0, names) }
    }

    /// `path` 这一篇里的标题。写了 `##` 的，前面的路径要一起写上；写了 `某篇.md#` 的，路径已经有了。
    public static func items(for targets: [Target], in path: WorkspacePath, at place: Place, from document: WorkspacePath) -> [Item] {
        let names = place.request == .allHeadings && path != document ? LinkAddress.relativeNames(from: document, to: path) : nil
        let address = LinkAddress.relative(names ?? [], encodesApostrophe: place.syntax == .attribute(quote: "'"))
        let prefix = place.request == .allHeadings ? address + "#" : ""
        return targets.map { target in
            Item(
                kind: target.kind, title: PathIdentity.nfc(target.title), source: names?.joined(separator: "/"),
                insertion: prefix + encoded(target.id, at: place), slug: target.id
            )
        }
    }

    private static func encoded(_ text: String, at place: Place, encodesColon: Bool = false) -> String {
        LinkAddress.encoded(text, encodesApostrophe: place.syntax == .attribute(quote: "'"), encodesColon: encodesColon)
    }

    // MARK: - 选中

    /// 选中这一个以后改哪儿：打的那几个字换成它，「..」是把前面写的地址整个换掉，光标停在后面。
    /// - Parameters:
    ///   - typedAfter: 光标后面有几个字也是刚打的，一起换掉（`Session.typedAfter(_:)`）。
    ///   - replacingRest: 光标后面还剩的地址全都换掉。
    public static func edit(choosing item: Item, at place: Place, typedAfter: Int = 0, replacingRest: Bool = false) -> FormatEdit {
        let start = item.kind == .parent ? place.start : place.replaceStart, end = place.caret + max(typedAfter, replacingRest ? place.rest : 0)
        return FormatEdit(
            replaceRange: NSRange(location: start, length: end - start), replacement: item.insertion,
            newSelection: NSRange(location: start + item.insertion.utf16.count, length: 0)
        )
    }
}
