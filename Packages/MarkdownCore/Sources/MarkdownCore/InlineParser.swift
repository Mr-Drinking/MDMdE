// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 手写轻量 GFM 行内扫描器（ADR-002）。一行是什么块由 BlockParser 定，这里只管里面的强调、代码、链接。
// 坐标一律是 UTF-16 偏移（NSRange），与 NSTextStorage、NSString 保持一致。
// 强调、`www.` 开头的网址照 GitHub 的 cmark-gfm，和预览一致；格式栏插标记之前，另拿 CommonMark 0.31 的口径也扫一遍。

import Foundation

/// GitHub 提示块类型（`> [!NOTE]` 等）。
public enum GitHubAlertKind: String, Equatable, Hashable, Sendable {
    case note = "NOTE"
    case tip = "TIP"
    case important = "IMPORTANT"
    case warning = "WARNING"
    case caution = "CAUTION"
}

/// 单个段落的块级类型。
public enum ParagraphBlockKind: Equatable, Hashable, Sendable {
    case paragraph
    /// 代码块、YAML 头、独占几行的公式里的一段。`markerRanges` 是标记（围栏、`---`、`$$`、`\[`），其余都是内容。
    case codeBlock(markerRanges: [NSRange])
    case heading(level: Int, markerRange: NSRange, closingMarkerRange: NSRange?)
    case blockquote(level: Int, markerRange: NSRange, alert: GitHubAlertKind?, alertMarkerRange: NSRange?)
    case listItem(markerRange: NSRange, checkboxRange: NSRange?, isChecked: Bool?)
    case thematicBreak
    case setextUnderline(level: Int)
}

/// 行内元素类型。
public enum InlineSpanKind: Equatable, Hashable, Sendable {
    case escape
    case codeSpan
    case mathSpan
    case strong
    case emphasis
    case strikethrough
    case htmlStrong
    case htmlEmphasis
    case htmlStrikethrough
    case htmlCode
    case htmlInsert
    case htmlKeyboard
    case htmlTag
    case link(url: String, isImage: Bool)
    case autolink(url: String)

    /// 该元素对应的逻辑强调标记（合并 Markdown 写法与 HTML 写法，供格式栏切换语义读取）。
    public var emphasisMarker: InlineMarker? {
        switch self {
        case .strong, .htmlStrong: return .strong
        case .emphasis, .htmlEmphasis: return .emphasis
        case .strikethrough, .htmlStrikethrough: return .strikethrough
        default: return nil
        }
    }

    /// 若该元素是链接或自动链接，返回目标地址字符串。
    public var linkURL: String? {
        switch self {
        case .link(let url, _), .autolink(let url): return url
        default: return nil
        }
    }
}

/// 段落内单个行内元素的精确 UTF-16 范围结构。
public struct InlineSpan: Equatable, Hashable, Sendable {
    public let kind: InlineSpanKind
    /// 包含开标记、内容、闭标记在内的完整范围。
    public let wholeRange: NSRange
    /// 起始标记范围（如 `**`、`<strong>`、`[`、`!`+`[`、`` ` ``、`\`）。
    public let openMarkerRange: NSRange
    /// 正文内容范围。
    public let contentRange: NSRange
    /// 结束标记范围（如 `**`、`</strong>`、`](url)`、`` ` ``；无结束标记时长度为 0）。
    public let closeMarkerRange: NSRange

    public init(kind: InlineSpanKind, wholeRange: NSRange, openMarkerRange: NSRange, contentRange: NSRange, closeMarkerRange: NSRange) {
        self.kind = kind
        self.wholeRange = wholeRange
        self.openMarkerRange = openMarkerRange
        self.contentRange = contentRange
        self.closeMarkerRange = closeMarkerRange
    }
}

/// 行首的一个 `>`、`-`、`1.`。
public struct ContainerMarker: Equatable, Hashable, Sendable {
    public enum Kind: Equatable, Hashable, Sendable { case quote, list }
    public let kind: Kind
    public let range: NSRange
}

/// 单个段落的结构化解析结果：供样式层、格式栏切换、编辑菜单「打开链接」共同读取。
public struct ParsedParagraph: Equatable, Sendable {
    public let utf16Length: Int
    /// 引用、列表里的标题、代码、分隔线照它们自己算；别的在列表标记后面的算列表项，在 `>` 后面的算引用。
    public let blockKind: ParagraphBlockKind
    public let spans: [InlineSpan]
    /// 若本段为列表项，表示行首到列表正文起点的 UTF-16 偏移（用于编辑器悬挂缩进）；否则为 nil。标题、代码这些只有写在编号后面的才有。
    public let listContentStartUTF16: Int?
    /// 行首的引用、列表标记，从左到右。`> - 甲` 有两个。
    public let containerMarkers: [ContainerMarker]
    /// 在引用里。接着上一行写、没有 `>` 的也算。
    public let isQuoted: Bool
    /// 在编号列表里，为了和别的项对齐要往右挪的几截，加起来就是正文一共挪多少。编号窄的那一项里除了空行都要挪，套着几层列表就可能有几截。
    public let numberGaps: [NumberGap]

    /// 查找命中指定段内 UTF-16 偏移（或与选区相交）的链接或自动链接。
    public func linkSpan(for selection: NSRange) -> InlineSpan? {
        for span in spans {
            guard span.kind.linkURL != nil else { continue }
            if selection.length == 0 {
                if selection.location >= span.wholeRange.location && selection.location <= NSMaxRange(span.wholeRange) {
                    return span
                }
            } else if NSIntersectionRange(selection, span.wholeRange).length > 0 {
                return span
            }
        }
        return nil
    }
}

/// 轻量 GFM 段落扫描器。
public enum InlineParser {

    /// 单独一段字是什么样，当它前后没有别的字。文稿里的一段要问 `ParagraphIndex`：在不在代码里、接着哪一段，单看它自己看不出来。
    public static func parse(_ text: String) -> ParsedParagraph {
        var index = ParagraphIndex(text: text)
        return index.parsedParagraph(text: text, at: 0)
    }

    /// 只看强调、代码、链接，整段字当成一个段落，不管行首写了什么。
    public static func parseInlineOnly(_ text: String) -> [InlineSpan] {
        let units = text.utf16Units
        return spans(in: units, pieces: [Piece(start: 0, end: units.count)])
    }

    /// 哪些写法算数。
    enum Syntax {
        case markdown
        /// 表格的一格。里面的 `\|` 就是竖线。
        case tableCell
        /// HTML 块：里面只有标签，`**` 就是星号。
        case html
        /// 链接定义：只有写着的地址点得开。
        case addresses
    }

    /// `pieces` 是一个块里的字，一行一截，行首的 `>`、缩进已经去掉。交回的坐标是 `units` 里的；跨行的，中间那些行首也算在区间里。
    /// 强调的开合、配对照 `rule`。编辑区一律照 GitHub，和预览的 `Web/Preview/src/emphasis.mjs` 一致。
    /// `isExcerpt` 是说这个块太长，`pieces` 只是其中几行。
    static func spans(
        in units: [UInt16], pieces: some Collection<Piece>, syntax: Syntax = .markdown, rule: PunctuationRule = .spec029, isExcerpt: Bool = false
    ) -> [InlineSpan] {
        let table = ScalarTable(units, pieces: pieces, readsEscapedPipes: syntax == .tableCell)
        var scanner = Scanner(table: table, syntax: syntax, rule: rule, isExcerpt: isExcerpt)
        return scanner.scan()
    }

    // MARK: - UTF-16 标量表（O(1) 坐标映射，避开 Swift Character 把 \r\n 合并的坑）

    private struct ScalarTable {
        private(set) var scalars: [Unicode.Scalar] = []
        /// 每个标量在原文里从哪儿开始，末尾多一个终点。
        private(set) var utf16Starts: [Int] = []
        /// 写成 `\|` 的竖线是第几个标量。
        private(set) var escapedPipes: [Int] = []
        var count: Int { scalars.count }

        init(_ units: [UInt16], pieces: some Collection<Piece>, readsEscapedPipes: Bool) {
            let capacity = pieces.reduce(0) { $0 + $1.end - $1.start + 1 }
            scalars.reserveCapacity(capacity)
            utf16Starts.reserveCapacity(capacity + 1)
            var end: Int?
            for piece in pieces {
                // 前一截末尾的换行
                if let end { append("\n", at: end) }
                var offset = piece.start
                while offset < piece.end {
                    let unit = units[offset], next = offset + 1 < piece.end ? units[offset + 1] : 0
                    if let scalar = Unicode.Scalar(unit) {
                        if readsEscapedPipes, scalar == "\\", next == 0x7C {
                            escapedPipes.append(count)
                            append("|", at: offset)
                            offset += 2
                        } else {
                            append(scalar, at: offset)
                            offset += 1
                        }
                    } else if UTF16.isLeadSurrogate(unit), UTF16.isTrailSurrogate(next) {
                        append(Unicode.Scalar(0x10000 + UInt32(unit & 0x3FF) << 10 + UInt32(next & 0x3FF))!, at: offset)
                        offset += 2
                    } else {
                        append("\u{FFFD}", at: offset)
                        offset += 1
                    }
                }
                end = piece.end
            }
            utf16Starts.append(end ?? 0)
        }

        private mutating func append(_ scalar: Unicode.Scalar, at offset: Int) {
            scalars.append(scalar)
            utf16Starts.append(offset)
        }

        func range(_ start: Int, _ end: Int) -> NSRange {
            let s = utf16Starts[start]
            let e = utf16Starts[end]
            return NSRange(location: s, length: max(0, e - s))
        }

        func string(_ start: Int, _ end: Int) -> String {
            guard start < end else { return "" }
            var view = String.UnicodeScalarView()
            view.reserveCapacity(end - start)
            for idx in start..<end {
                view.append(scalars[idx])
            }
            return String(view)
        }
    }

    // MARK: - 行内扫描器（CommonMark 优先级 + 定界符栈）

    private struct DelimiterRun {
        let scalar: Unicode.Scalar
        /// 一开始有几个。后面的 `start`、`end` 是还没用掉的。
        let length: Int
        var start: Int
        var end: Int
        let canOpen: Bool
        let canClose: Bool
        /// 要在同一行里才配得上的，在第几行；不用管的都是 0。
        let line: Int
        var remaining: Int { end - start }
    }

    private struct BracketOpener {
        let isImage: Bool
        let markerStart: Int
        let textStart: Int
        let delimiterStackIndex: Int
        /// 到这里为止认出了几个。后面的都写在它里面。
        let spanCount: Int
        var active: Bool
    }

    private struct HTMLOpener {
        let tagName: String
        let kind: InlineSpanKind
        let openRange: NSRange
        let contentStartUTF16: Int
    }

    private struct Scanner {
        let table: ScalarTable
        let syntax: Syntax
        let rule: PunctuationRule
        let isExcerpt: Bool
        let start = 0
        let end: Int
        /// 末尾的空白不算，到哪儿为止。
        let contentEnd: Int

        var spans: [InlineSpan] = []
        var delimiters: [DelimiterRun] = []
        var brackets: [BracketOpener] = []
        var htmlOpeners: [HTMLOpener] = []
        /// 最后一个 `\)`、`\]` 在哪儿，没有是 -1。头一次用到才找。
        private var lastBackslashed: [Unicode.Scalar: Int] = [:]

        init(table: ScalarTable, syntax: Syntax, rule: PunctuationRule, isExcerpt: Bool) {
            (self.table, self.syntax, self.rule, self.isExcerpt, end) = (table, syntax, rule, isExcerpt, table.count)
            contentEnd = table.scalars.lastIndex { !isASCIISpace($0) }.map { $0 + 1 } ?? 0
        }

        mutating func scan() -> [InlineSpan] {
            let s = table.scalars
            var i = start
            // 数到哪儿了，前面有几个换行。只有几行的时候才数
            var counted = (index: start, lines: 0)

            while i < end {
                let ch = s[i]

                switch syntax {
                case .markdown, .tableCell:
                    break
                case .html:
                    if ch == "<", let html = parseHTMLTag(from: i) {
                        handleHTMLTag(html)
                        i = html.nextIndex
                    } else {
                        i += 1
                    }
                    continue
                case .addresses:
                    let address = ch == "<" ? parseAngleAutolink(from: i) : ch == "h" || ch == "H" ? parseBareURL(from: i) : parseAppAddress(from: i)
                    if let address { spans.append(address.span) }
                    i = address?.nextIndex ?? i + 1
                    continue
                }

                // 0. `\(…\)`、`\[…\]` 公式，先于转义：没有收尾的才是转义的括号
                if ch == "\\", let math = parseBackslashMath(from: i) {
                    spans.append(math.span)
                    i = math.nextIndex
                    continue
                }

                // 1. 反斜杠转义（后跟 ASCII 标点）
                if ch == "\\", i + 1 < end, isASCIIPunctuation(s[i + 1]) {
                    spans.append(InlineSpan(
                        kind: .escape,
                        wholeRange: table.range(i, i + 2),
                        openMarkerRange: table.range(i, i + 1),
                        contentRange: table.range(i + 1, i + 2),
                        closeMarkerRange: NSRange(location: table.utf16Starts[i + 2], length: 0)
                    ))
                    i += 2
                    continue
                }

                // 2. 行内代码（最高行内优先级，内部不做任何解析）
                if ch == "`" {
                    var tickEnd = i
                    while tickEnd < end && s[tickEnd] == "`" { tickEnd += 1 }
                    let tickCount = tickEnd - i
                    if let closeStart = findClosingBackticks(count: tickCount, from: tickEnd) {
                        let closeEnd = closeStart + tickCount
                        spans.append(InlineSpan(
                            kind: .codeSpan,
                            wholeRange: table.range(i, closeEnd),
                            openMarkerRange: table.range(i, tickEnd),
                            contentRange: table.range(tickEnd, closeStart),
                            closeMarkerRange: table.range(closeStart, closeEnd)
                        ))
                        i = closeEnd
                    } else {
                        // 无闭合反引号：整个反引号串按普通字符跳过
                        i = tickEnd
                    }
                    continue
                }

                // 2b. 行内数学公式（`$...$` 与段内 `$$...$$`，内部不做强调解析，与预览 MathJax 口径一致）
                if ch == "$" {
                    if let math = parseInlineMath(from: i) {
                        spans.append(math.span)
                        i = math.nextIndex
                        continue
                    }
                }

                // 3. 自动链接 `<scheme:...>` 或行内 HTML 标签
                if ch == "<" {
                    if let autolink = parseAngleAutolink(from: i) {
                        spans.append(autolink.span)
                        i = autolink.nextIndex
                        continue
                    }
                    if let html = parseHTMLTag(from: i) {
                        handleHTMLTag(html)
                        i = html.nextIndex
                        continue
                    }
                }

                // 4. 图片或链接起始 `![` / `[`
                if ch == "!", i + 1 < end, s[i + 1] == "[" {
                    brackets.append(BracketOpener(
                        isImage: true,
                        markerStart: i,
                        textStart: i + 2,
                        delimiterStackIndex: delimiters.count,
                        spanCount: spans.count,
                        active: true
                    ))
                    i += 2
                    continue
                }
                if ch == "[" {
                    brackets.append(BracketOpener(
                        isImage: false,
                        markerStart: i,
                        textStart: i + 1,
                        delimiterStackIndex: delimiters.count,
                        spanCount: spans.count,
                        active: true
                    ))
                    i += 1
                    continue
                }

                // 5. 链接或图片结束 `]`
                if ch == "]" {
                    if let nextIdx = tryCloseBracket(at: i) {
                        i = nextIdx
                        continue
                    }
                    i += 1
                    continue
                }

                // 6. 强调 / 删除线定界符串 `*`、`_`、`~`
                if ch == "*" || ch == "_" || ch == "~" {
                    var runEnd = i
                    while runEnd < end && s[runEnd] == ch { runEnd += 1 }
                    let runLen = runEnd - i
                    // GitHub 上一个 `~` 也是删除线，别的软件多半只认两个；三个以上都不是
                    if ch != "~" || runLen == 2 || runLen == 1 && rule == .spec029 {
                        let sees = { EmphasisRules.sees($0, from: ch, rule: rule) }
                        let before = s[start..<i].last(where: sees)
                        let after = s[runEnd..<end].first(where: sees)
                        let left = EmphasisRules.isLeftFlanking(before: before, after: after, rule: rule)
                        let right = EmphasisRules.isRightFlanking(before: before, after: after, rule: rule)
                        let canOpen: Bool
                        let canClose: Bool
                        if ch == "_" {
                            canOpen = left && (!right || EmphasisRules.isPunctuation(before, rule: rule))
                            canClose = right && (!left || EmphasisRules.isPunctuation(after, rule: rule))
                        } else {
                            canOpen = left
                            canClose = right
                        }
                        if canOpen || canClose {
                            // 夹在字中间的 `~` 既能开又能合，和谁配对要从块的开头数起。只有其中几行时数不准，每行各数各的就互相矛盾，
                            // 所以只在同一行里配
                            if isExcerpt, ch == "~", runLen == 1 {
                                counted.lines += s[counted.index..<i].count { $0 == "\n" }
                                counted.index = i
                            }
                            delimiters.append(DelimiterRun(
                                scalar: ch,
                                length: runLen,
                                start: i,
                                end: runEnd,
                                canOpen: canOpen,
                                canClose: canClose,
                                line: isExcerpt && ch == "~" && runLen == 1 ? counted.lines : 0
                            ))
                        }
                    }
                    i = runEnd
                    continue
                }

                // 7. 裸网址自动链接（与预览保持一致，方便编辑菜单「打开链接」）
                if let bare = ch == "h" || ch == "H" ? parseBareURL(from: i) : ch == "w" ? parseWWW(from: i) : nil {
                    spans.append(bare.span)
                    i = bare.nextIndex
                    continue
                }

                i += 1
            }

            // 处理剩余定界符栈
            processEmphasis(from: 0)

            // 未闭合的 HTML 强调起始标签退化为普通 `.htmlTag` 变淡显示
            for opener in htmlOpeners {
                spans.append(InlineSpan(
                    kind: .htmlTag,
                    wholeRange: opener.openRange,
                    openMarkerRange: opener.openRange,
                    contentRange: NSRange(location: NSMaxRange(opener.openRange), length: 0),
                    closeMarkerRange: NSRange(location: NSMaxRange(opener.openRange), length: 0)
                ))
            }

            // `\|` 的反斜杠和别的转义一样变淡，在代码、公式里的不动
            for index in table.escapedPipes {
                let whole = table.range(index, index + 1)
                guard !spans.contains(where: { ($0.kind == .codeSpan || $0.kind == .mathSpan) && NSLocationInRange(whole.location, $0.wholeRange) }) else { continue }
                let marker = NSRange(location: whole.location, length: 1), pipe = NSRange(location: whole.location + 1, length: 1)
                spans.append(InlineSpan(
                    kind: .escape, wholeRange: whole, openMarkerRange: marker, contentRange: pipe,
                    closeMarkerRange: NSRange(location: NSMaxRange(whole), length: 0)
                ))
            }

            spans.sort { lhs, rhs in
                if lhs.wholeRange.location != rhs.wholeRange.location {
                    return lhs.wholeRange.location < rhs.wholeRange.location
                }
                return lhs.wholeRange.length > rhs.wholeRange.length
            }
            return spans
        }

        private func findClosingBackticks(count: Int, from searchStart: Int) -> Int? {
            let s = table.scalars
            var j = searchStart
            while j < end {
                if s[j] == "`" {
                    var runEnd = j
                    while runEnd < end && s[runEnd] == "`" { runEnd += 1 }
                    if runEnd - j == count {
                        return j
                    }
                    j = runEnd
                } else {
                    j += 1
                }
            }
            return nil
        }

        /// `\(…\)`、`\[…\]`，中间不能是空的。
        private mutating func parseBackslashMath(from index: Int) -> (span: InlineSpan, nextIndex: Int)? {
            let s = table.scalars
            guard index + 1 < end, s[index + 1] == "(" || s[index + 1] == "[" else { return nil }
            let closer: Unicode.Scalar = s[index + 1] == "(" ? ")" : "]"
            // 后面已经没有收尾的就不找了，不然许多个不收尾的凑在一起，每个都要从头找到底
            let last = lastBackslashed[closer] ?? (start..<end - 1).last { s[$0] == "\\" && s[$0 + 1] == closer } ?? -1
            lastBackslashed[closer] = last
            guard last >= index + 2 else { return nil }
            var j = index + 2
            while j + 1 < end {
                guard s[j] == "\\" else { j += 1; continue }
                guard s[j + 1] == closer else { j += 2; continue }
                guard !s[index + 2..<j].allSatisfy(MathRules.isTrimmed) else { return nil }
                return (InlineSpan(
                    kind: .mathSpan,
                    wholeRange: table.range(index, j + 2),
                    openMarkerRange: table.range(index, index + 2),
                    contentRange: table.range(index + 2, j),
                    closeMarkerRange: table.range(j, j + 2)
                ), j + 2)
            }
            return nil
        }

        private func parseInlineMath(from index: Int) -> (span: InlineSpan, nextIndex: Int)? {
            let s = table.scalars
            guard index < end, s[index] == "$" else { return nil }

            // 1. 段内 $$ ... $$
            if index + 1 < end && s[index + 1] == "$" {
                var j = index + 2
                while j + 1 < end {
                    if s[j] == "\\" {
                        j += 2
                        continue
                    }
                    if s[j] == "$" && s[j + 1] == "$" {
                        guard !s[index + 2..<j].allSatisfy(MathRules.isTrimmed) else { return nil }
                        let span = InlineSpan(
                            kind: .mathSpan,
                            wholeRange: table.range(index, j + 2),
                            openMarkerRange: table.range(index, index + 2),
                            contentRange: table.range(index + 2, j),
                            closeMarkerRange: table.range(j, j + 2)
                        )
                        return (span, j + 2)
                    }
                    j += 1
                }
                return nil
            }

            // 2. 行内 $ ... $（紧邻中文无需空格；避开 $5 和 $10 等货币价格）
            guard index + 1 < end else { return nil }
            let afterOpen = s[index + 1]
            if afterOpen == " " || afterOpen == "\t" || afterOpen == "\n" || afterOpen == "\r" {
                return nil
            }
            var j = index + 1
            while j < end {
                if s[j] == "\\" {
                    j += 2
                    continue
                }
                if s[j] == "$" {
                    let beforeClose = s[j - 1]
                    if j == index + 1 || beforeClose == " " || beforeClose == "\t" || beforeClose == "\n" || beforeClose == "\r" {
                        return nil
                    }
                    if j + 1 < end && isASCIIDigit(s[j + 1]) {
                        return nil
                    }
                    let span = InlineSpan(
                        kind: .mathSpan,
                        wholeRange: table.range(index, j + 1),
                        openMarkerRange: table.range(index, index + 1),
                        contentRange: table.range(index + 1, j),
                        closeMarkerRange: table.range(j, j + 1)
                    )
                    return (span, j + 1)
                }
                j += 1
            }
            return nil
        }

        private func parseAngleAutolink(from index: Int) -> (span: InlineSpan, nextIndex: Int)? {
            let s = table.scalars
            guard index + 3 < end, s[index] == "<" else { return nil }
            var j = index + 1
            while j < end && s[j] != ">" {
                let c = s[j]
                if c == "<" || c == " " || c == "\t" || c == "\n" || c == "\r" || c.value < 0x20 {
                    return nil
                }
                j += 1
            }
            guard j < end, s[j] == ">", j > index + 2 else { return nil }
            let inner = table.string(index + 1, j)
            // URI 自动链接：scheme 2–32 个字母/数字/+/-/., 首字符字母，后接 `:`
            if let colon = inner.firstIndex(of: ":") {
                let scheme = inner[..<colon]
                if scheme.count >= 2 && scheme.count <= 32,
                   let first = scheme.unicodeScalars.first, isASCIIAlpha(first),
                   scheme.unicodeScalars.allSatisfy({ isASCIIAlpha($0) || isASCIIDigit($0) || $0 == "+" || $0 == "." || $0 == "-" })
                {
                    let span = InlineSpan(
                        kind: .autolink(url: inner),
                        wholeRange: table.range(index, j + 1),
                        openMarkerRange: table.range(index, index + 1),
                        contentRange: table.range(index + 1, j),
                        closeMarkerRange: table.range(j, j + 1)
                    )
                    return (span, j + 1)
                }
            }
            // 邮箱自动链接
            if let at = inner.firstIndex(of: "@"),
               at > inner.startIndex,
               inner.index(after: at) < inner.endIndex,
               inner[inner.index(after: at)...].contains(".")
            {
                let span = InlineSpan(
                    kind: .autolink(url: "mailto:\(inner)"),
                    wholeRange: table.range(index, j + 1),
                    openMarkerRange: table.range(index, index + 1),
                    contentRange: table.range(index + 1, j),
                    closeMarkerRange: table.range(j, j + 1)
                )
                return (span, j + 1)
            }
            return nil
        }

        private struct ParsedHTMLTag {
            let tagName: String
            let isClosing: Bool
            let isSelfClosing: Bool
            let range: NSRange
            let nextIndex: Int
        }

        private var noHTMLCommentCloseAfter: Int?
        private var noCloseParenAfter: Int?

        private mutating func parseHTMLTag(from index: Int) -> ParsedHTMLTag? {
            let s = table.scalars
            guard index + 2 < end, s[index] == "<" else { return nil }

            // HTML 注释 `<!-- ... -->`（若从更早位置扫到结尾仍未找到 `-->`，后续位置直接 O(1) 返回）
            if index + 6 < end, s[index + 1] == "!", s[index + 2] == "-", s[index + 3] == "-" {
                if let failed = noHTMLCommentCloseAfter, index >= failed {
                    return nil
                }
                var j = index + 4
                while j + 2 < end {
                    if s[j] == "-" && s[j + 1] == "-" && s[j + 2] == ">" {
                        return ParsedHTMLTag(
                            tagName: "!--",
                            isClosing: false,
                            isSelfClosing: true,
                            range: table.range(index, j + 3),
                            nextIndex: j + 3
                        )
                    }
                    j += 1
                }
                noHTMLCommentCloseAfter = min(noHTMLCommentCloseAfter ?? index, index)
                return nil
            }

            var j = index + 1
            let isClosing: Bool
            if s[j] == "/" {
                isClosing = true
                j += 1
            } else {
                isClosing = false
            }
            guard j < end, isASCIIAlpha(s[j]) else { return nil }
            let nameStart = j
            j += 1
            while j < end && (isASCIIAlpha(s[j]) || isASCIIDigit(s[j]) || s[j] == "-") {
                j += 1
            }
            let tagName = table.string(nameStart, j).lowercased()

            if isClosing {
                while j < end && (s[j] == " " || s[j] == "\t") { j += 1 }
                guard j < end && s[j] == ">" else { return nil }
                return ParsedHTMLTag(
                    tagName: tagName,
                    isClosing: true,
                    isSelfClosing: false,
                    range: table.range(index, j + 1),
                    nextIndex: j + 1
                )
            }

            // 开标签：标签名后必须紧跟空白、`/`（自闭合）或 `>`，拒绝 `<strong!>` 等非法形式
            guard j < end else { return nil }
            let afterName = s[j]
            if afterName == ">" {
                return ParsedHTMLTag(
                    tagName: tagName,
                    isClosing: false,
                    isSelfClosing: false,
                    range: table.range(index, j + 1),
                    nextIndex: j + 1
                )
            }
            if afterName == "/" {
                guard j + 1 < end && s[j + 1] == ">" else { return nil }
                return ParsedHTMLTag(
                    tagName: tagName,
                    isClosing: false,
                    isSelfClosing: true,
                    range: table.range(index, j + 2),
                    nextIndex: j + 2
                )
            }
            guard afterName == " " || afterName == "\t" || afterName == "\n" || afterName == "\r" else {
                return nil
            }

            // 开标签：跳过属性（支持单双引号值）
            var quote: Unicode.Scalar?
            while j < end {
                let c = s[j]
                if let q = quote {
                    if c == q { quote = nil }
                } else {
                    if c == "\"" || c == "'" {
                        quote = c
                    } else if c == "<" {
                        return nil
                    } else if c == ">" {
                        let isSelfClosing = (j > nameStart && s[j - 1] == "/")
                        return ParsedHTMLTag(
                            tagName: tagName,
                            isClosing: false,
                            isSelfClosing: isSelfClosing,
                            range: table.range(index, j + 1),
                            nextIndex: j + 1
                        )
                    }
                }
                j += 1
            }
            return nil
        }

        private mutating func handleHTMLTag(_ tag: ParsedHTMLTag) {
            let emphasisKind: InlineSpanKind? = switch tag.tagName {
            case "strong", "b": .htmlStrong
            case "em", "i": .htmlEmphasis
            case "del", "s", "strike": .htmlStrikethrough
            case "code": .htmlCode
            case "ins": .htmlInsert
            case "kbd": .htmlKeyboard
            default: nil
            }

            if let kind = emphasisKind, !tag.isSelfClosing {
                if !tag.isClosing {
                    htmlOpeners.append(HTMLOpener(
                        tagName: tag.tagName,
                        kind: kind,
                        openRange: tag.range,
                        contentStartUTF16: NSMaxRange(tag.range)
                    ))
                    return
                } else if let idx = htmlOpeners.lastIndex(where: { $0.tagName == tag.tagName }) {
                    let opener = htmlOpeners[idx]
                    // 清理夹在内层但未闭合的 HTML 标签，避免产生跨层交叉区间
                    if idx + 1 < htmlOpeners.count {
                        for inner in htmlOpeners[(idx + 1)...] {
                            spans.append(InlineSpan(
                                kind: .htmlTag,
                                wholeRange: inner.openRange,
                                openMarkerRange: inner.openRange,
                                contentRange: NSRange(location: NSMaxRange(inner.openRange), length: 0),
                                closeMarkerRange: NSRange(location: NSMaxRange(inner.openRange), length: 0)
                            ))
                        }
                    }
                    htmlOpeners.removeSubrange(idx..<htmlOpeners.count)
                    let contentLength = max(0, tag.range.location - opener.contentStartUTF16)
                    let wholeLength = NSMaxRange(tag.range) - opener.openRange.location
                    spans.append(InlineSpan(
                        kind: opener.kind,
                        wholeRange: NSRange(location: opener.openRange.location, length: wholeLength),
                        openMarkerRange: opener.openRange,
                        contentRange: NSRange(location: opener.contentStartUTF16, length: contentLength),
                        closeMarkerRange: tag.range
                    ))
                    return
                }
            }

            spans.append(InlineSpan(
                kind: .htmlTag,
                wholeRange: tag.range,
                openMarkerRange: tag.range,
                contentRange: NSRange(location: NSMaxRange(tag.range), length: 0),
                closeMarkerRange: NSRange(location: NSMaxRange(tag.range), length: 0)
            ))
        }

        private mutating func tryCloseBracket(at closeBracketIndex: Int) -> Int? {
            guard let opener = brackets.popLast() else { return nil }
            let s = table.scalars

            // 必须是行内链接/图片 `[text](url ...)`
            guard closeBracketIndex + 1 < end, s[closeBracketIndex + 1] == "(" else {
                return nil
            }
            if !opener.isImage && !opener.active {
                return nil
            }

            guard let dest = parseLinkDestination(from: closeBracketIndex + 2) else {
                return nil
            }

            // 先结算链接文字内部的强调
            processEmphasis(from: opener.delimiterStackIndex)
            if opener.delimiterStackIndex < delimiters.count {
                delimiters.removeSubrange(opener.delimiterStackIndex..<delimiters.count)
            }

            // 链接文字里的裸网址只是字，不另外成一个链接（同预览）
            spans[opener.spanCount...].removeAll { if case .autolink = $0.kind { $0.openMarkerRange.length == 0 } else { false } }
            let closeEnd = dest.closeParenIndex + 1
            spans.append(InlineSpan(
                kind: .link(url: dest.url, isImage: opener.isImage),
                wholeRange: table.range(opener.markerStart, closeEnd),
                openMarkerRange: table.range(opener.markerStart, opener.textStart),
                contentRange: table.range(opener.textStart, closeBracketIndex),
                closeMarkerRange: table.range(closeBracketIndex, closeEnd)
            ))

            // CommonMark 规则：链接内部不能再套链接
            if !opener.isImage {
                for idx in brackets.indices where !brackets[idx].isImage {
                    brackets[idx].active = false
                }
            }
            return closeEnd
        }

        private mutating func parseLinkDestination(from startIndex: Int) -> (url: String, closeParenIndex: Int)? {
            if let noClose = noCloseParenAfter, startIndex >= noClose {
                return nil
            }
            let s = table.scalars
            var j = startIndex
            while j < end && (s[j] == " " || s[j] == "\t") { j += 1 }
            if j < end && s[j] == ")" {
                return ("", j)
            }

            var urlChars: [Unicode.Scalar] = []
            if j < end && s[j] == "<" {
                j += 1
                while j < end && s[j] != ">" {
                    if s[j] == "<" || s[j].value < 0x20 || s[j].value == 0x7F { return nil }
                    if s[j] == "\\", j + 1 < end, isASCIIPunctuation(s[j + 1]) {
                        urlChars.append(s[j + 1])
                        j += 2
                    } else if let entity = parseEntity(from: j) {
                        urlChars.append(entity.scalar)
                        j = entity.nextIndex
                    } else {
                        urlChars.append(s[j])
                        j += 1
                    }
                }
                guard j < end && s[j] == ">" else { return nil }
                j += 1
            } else {
                var parenDepth = 0
                while j < end {
                    let c = s[j]
                    if c == " " || c == "\t" || c == "\n" || c == "\r" || c.value < 0x20 {
                        break
                    }
                    if c == "\\" && j + 1 < end && isASCIIPunctuation(s[j + 1]) {
                        urlChars.append(s[j + 1])
                        j += 2
                        continue
                    }
                    if c == "(" {
                        parenDepth += 1
                        if parenDepth > 32 { return nil }
                        urlChars.append(c)
                        j += 1
                        continue
                    }
                    if c == ")" {
                        if parenDepth == 0 { break }
                        parenDepth -= 1
                        urlChars.append(c)
                        j += 1
                        continue
                    }
                    if let entity = parseEntity(from: j) {
                        urlChars.append(entity.scalar)
                        j = entity.nextIndex
                        continue
                    }
                    urlChars.append(c)
                    j += 1
                }
                if parenDepth != 0 {
                    return nil
                }
            }

            // 跳过可选空白与标题（"..." / '...' / (...)）
            while j < end && (s[j] == " " || s[j] == "\t") { j += 1 }
            if j < end && (s[j] == "\"" || s[j] == "'" || s[j] == "(") {
                let closeQuote: Unicode.Scalar = s[j] == "(" ? ")" : s[j]
                j += 1
                while j < end && s[j] != closeQuote {
                    if s[j] == "\\" && j + 1 < end { j += 2 } else { j += 1 }
                }
                guard j < end && s[j] == closeQuote else { return nil }
                j += 1
                while j < end && (s[j] == " " || s[j] == "\t") { j += 1 }
            }

            guard j < end && s[j] == ")" else {
                if j == end {
                    // 只有从 startIndex 到段尾确实完全不含 `)` 时才缓存失败边界，避免大量无闭合 `[](` 退化为 O(N²)
                    var hasLaterClose = false
                    var k = startIndex
                    while k < end {
                        if s[k] == ")" { hasLaterClose = true; break }
                        k += 1
                    }
                    if !hasLaterClose {
                        noCloseParenAfter = min(noCloseParenAfter ?? startIndex, startIndex)
                    }
                }
                return nil
            }
            return (String(String.UnicodeScalarView(urlChars)), j)
        }

        private func parseBareURL(from index: Int) -> (span: InlineSpan, nextIndex: Int)? {
            let s = table.scalars
            // 避免匹配单词中间（如 foohttps://）
            if index > start {
                let prev = s[index - 1]
                if isASCIIAlpha(prev) || isASCIIDigit(prev) { return nil }
            }
            let remaining = end - index
            guard remaining >= 8 else { return nil }
            let prefix = table.string(index, min(index + 8, end)).lowercased()
            let schemeLen: Int
            if prefix.hasPrefix("https://") {
                schemeLen = 8
            } else if prefix.hasPrefix("http://") {
                schemeLen = 7
            } else {
                return nil
            }
            var j = index + schemeLen
            // 还没合上的括号
            var open: [(closer: Unicode.Scalar, index: Int)] = []
            while j < end {
                let c = s[j]
                if c == " " || c == "\t" || c == "\n" || c == "\r" || c == "<" || c == ">" || c == "\"" || c == "'" {
                    break
                }
                if EmphasisRules.endsAddress(c) { break }
                // 圆括号、方括号要成对：`[https://a.com](b.md)` 里的网址到 `]` 为止（同预览）
                if c == "(" || c == "[" { open.append((c == "(" ? ")" : "]", j)) }
                if c == ")" || c == "]" {
                    guard let pair = open.lastIndex(where: { $0.closer == c }) else { break }
                    open.remove(at: pair)
                }
                j += 1
            }
            if let first = open.first { j = first.index }
            // 去掉末尾常见的句末标点，和正文的标记：`**https://a.com/b**`
            while j > index + schemeLen, ".,;:!?*_~".unicodeScalars.contains(s[j - 1]) { j -= 1 }
            guard j > index + schemeLen else { return nil }
            let url = table.string(index, j)
            guard url.contains(".") else { return nil }
            return (bareLink(url, index, j), j)
        }

        private func bareLink(_ url: String, _ from: Int, _ to: Int) -> InlineSpan {
            let range = table.range(from, to)
            return InlineSpan(
                kind: .autolink(url: url),
                wholeRange: range,
                openMarkerRange: NSRange(location: range.location, length: 0),
                contentRange: range,
                closeMarkerRange: NSRange(location: NSMaxRange(range), length: 0)
            )
        }

        /// 链接定义里写全的地址，到空白为止：`[标签]: iCloud://笔记/甲.md`。
        private func parseAppAddress(from index: Int) -> (span: InlineSpan, nextIndex: Int)? {
            let s = table.scalars
            guard index == start || isASCIISpace(s[index - 1]),
                  AddressInput.schemes.contains(where: { scheme in s[index...].starts(with: (scheme + "://").unicodeScalars) }) else { return nil }
            let to = s[index..<end].firstIndex(where: isASCIISpace) ?? end
            return (bareLink(table.string(index, to), index, to), to)
        }

        /// 地址里的 HTML 实体，预览、GitHub 都先解开：`?a=1&amp;b=2`。名字只认导出工具常写的几个。
        private func parseEntity(from index: Int) -> (scalar: Unicode.Scalar, nextIndex: Int)? {
            let s = table.scalars
            guard s[index] == "&", let close = s[index..<min(end, index + 10)].firstIndex(of: ";") else { return nil }
            let name = table.string(index + 1, close)
            let scalar: Unicode.Scalar? = switch name {
            case "amp": "&"
            case "lt": "<"
            case "gt": ">"
            case "quot": "\""
            case "apos": "'"
            case "nbsp": "\u{A0}"
            default:
                name.hasPrefix("#x") || name.hasPrefix("#X") ? UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init)
                    : name.hasPrefix("#") ? UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init) : nil
            }
            return scalar.map { ($0, close + 1) }
        }

        /// `www.` 开头的网址，照 GitHub 的 cmark-gfm。预览的 `Web/Preview/src/bare-links.mjs` 是同一套，改一边就改另一边。
        private func parseWWW(from index: Int) -> (span: InlineSpan, nextIndex: Int)? {
            let s = table.scalars, prefix = 4
            // 还开着的方括号里不认，成不成链接都一样
            guard brackets.isEmpty, index + prefix < end, s[index + 1] == "w", s[index + 2] == "w", s[index + 3] == "." else { return nil }
            guard index == start || isASCIISpace(s[index - 1]) || "*_~(".unicodeScalars.contains(s[index - 1]) else { return nil }
            let end = contentEnd

            // 域名：一直看到头一个不能写在域名里的字。最后两节里不能有下划线，节数很多的除外；整段的末一个字不看
            var dots = 0, underscores = (0, 0), i = index + 1
            while i < end - 1 {
                if s[i] == "\\", i < end - 2 { i += 1 }
                if s[i] == "_" {
                    underscores.1 += 1
                } else if s[i] == "." {
                    underscores = (underscores.1, 0)
                    dots += 1
                } else if s[i] != "-", !isASCIIAlpha(s[i]), !isASCIIDigit(s[i]) {
                    break
                }
                i += 1
            }
            guard dots > 0, dots > 10 || underscores == (0, 0) else { return nil }

            // 后面一直算到空白或 `<`。GitHub 连中文标点也算进去，点开是错的，这里到标点为止
            var to = index + prefix, opening = 0, closing = 0
            while to < end, !isASCIISpace(s[to]), s[to] != "<", !EmphasisRules.endsAddress(s[to]) {
                if s[to] == "(" { opening += 1 }
                if s[to] == ")" { closing += 1 }
                to += 1
            }
            // 末尾的标点、多出来的右括号、`&amp;` 这样的都不算
            trimming: while true {
                switch s[to - 1] {
                case ")" where closing > opening:
                    closing -= 1
                case ";":
                    var name = to - 2
                    while isASCIIAlpha(s[name]) { name -= 1 }
                    if name < to - 2, s[name] == "&" { to = name + 1 }
                case "?", "!", ".", ",", ":", "*", "_", "~", "'", "\"":
                    break
                default:
                    break trimming
                }
                to -= 1
            }
            return (bareLink("http://" + table.string(index, to), index, to), to)
        }

        private struct OpenerBottomKey: Hashable {
            let scalar: UInt32
            let mod3: Int
            let canOpen: Bool
        }

        /// 从左往右，每个能收尾的往回找最近一个配得上的开头（cmark-gfm 的 process_emphasis）。
        /// 预览的 `Web/Preview/src/emphasis.mjs`（`pairRuns`）是同一套，改一边就改另一边。
        private mutating func processEmphasis(from stackBottom: Int) {
            // 往回找过、没找到的，下次不再往前找，不然会慢成平方
            var searched: [OpenerBottomKey: Int] = [:]
            var openers: [Int] = []
            for index in stackBottom..<max(stackBottom, delimiters.count) {
                while delimiters[index].canClose, delimiters[index].remaining > 0 {
                    let closer = delimiters[index]
                    // GitHub 不分这一串能不能也当开头，CommonMark 0.31 分开记，配对因此不同
                    let key = OpenerBottomKey(scalar: closer.scalar.value, mod3: closer.length % 3, canOpen: rule == .spec031 && closer.canOpen)
                    let bottom = searched[key] ?? stackBottom
                    guard let at = openers.lastIndex(where: { $0 < bottom || Self.matches(delimiters[$0], closer) }), openers[at] >= bottom else {
                        searched[key] = index
                        break
                    }
                    let openerIndex = openers[at], opener = delimiters[openerIndex]
                    // 夹在中间没配上的都不算了
                    openers.removeSubrange((at + 1)...)
                    guard closer.scalar != "~" || opener.length == closer.length else {
                        // 一头一个、一头两个的不成对，两头都不再算
                        openers.removeLast()
                        delimiters[index].start = closer.end
                        break
                    }
                    let kind: InlineSpanKind, used: Int
                    if closer.scalar == "~" {
                        (kind, used) = (.strikethrough, closer.length)
                    } else if opener.remaining >= 2, closer.remaining >= 2 {
                        (kind, used) = (.strong, 2)
                    } else {
                        (kind, used) = (.emphasis, 1)
                    }
                    spans.append(InlineSpan(
                        kind: kind,
                        wholeRange: table.range(opener.end - used, closer.start + used),
                        openMarkerRange: table.range(opener.end - used, opener.end),
                        contentRange: table.range(opener.end, closer.start),
                        closeMarkerRange: table.range(closer.start, closer.start + used)
                    ))
                    delimiters[openerIndex].end -= used
                    delimiters[index].start += used
                    if delimiters[openerIndex].remaining == 0 { openers.removeLast() }
                }
                if delimiters[index].canOpen, delimiters[index].remaining > 0 { openers.append(index) }
            }
        }

        private static func matches(_ opener: DelimiterRun, _ closer: DelimiterRun) -> Bool {
            guard opener.scalar == closer.scalar, opener.line == closer.line else { return false }
            // 两头里有一头开合都行时，长度加起来不能是 3 的倍数，除非各自都是
            return !(opener.canClose || closer.canOpen) || closer.length % 3 == 0 || (opener.length + closer.length) % 3 != 0
        }
    }

    // MARK: - ASCII 工具

    private static func isASCIIAlpha(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x61 && scalar.value <= 0x7A)
    }

    private static func isASCIISpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || (0x09...0x0D).contains(scalar.value)
    }

    private static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x30 && scalar.value <= 0x39
    }

    private static func isASCIIPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x21 && v <= 0x2F)
            || (v >= 0x3A && v <= 0x40)
            || (v >= 0x5B && v <= 0x60)
            || (v >= 0x7B && v <= 0x7E)
    }
}
