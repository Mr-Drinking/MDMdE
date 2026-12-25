// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 手写轻量 GFM 段落行内扫描器与段落结构层（ADR-002）。
// 坐标一律采用相对本段起点的 UTF-16 偏移（NSRange），与 NSTextStorage、NSString 保持一致。
// 强调定界直接复用 EmphasisRules 的 GitHub 口径，编辑器高亮、去掉已有标记和 GitHub、预览保持一致。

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
    /// 是否是跨行强调/行内结构切分后落在单行内的局部片段（避免单行格式切换误删半边标记）。
    public let isMultilineFragment: Bool

    public init(
        kind: InlineSpanKind,
        wholeRange: NSRange,
        openMarkerRange: NSRange,
        contentRange: NSRange,
        closeMarkerRange: NSRange,
        isMultilineFragment: Bool = false
    ) {
        self.kind = kind
        self.wholeRange = wholeRange
        self.openMarkerRange = openMarkerRange
        self.contentRange = contentRange
        self.closeMarkerRange = closeMarkerRange
        self.isMultilineFragment = isMultilineFragment
    }
}

/// 单个段落的结构化解析结果：供样式层、格式栏切换、编辑菜单「打开链接」共同读取。
public struct ParsedParagraph: Equatable, Sendable {
    public let utf16Length: Int
    public let blockKind: ParagraphBlockKind
    public let spans: [InlineSpan]
    /// 若本段为列表项，表示行首到列表正文起点的 UTF-16 偏移（用于编辑器悬挂缩进）；否则为 nil。
    public let listContentStartUTF16: Int?

    public init(
        utf16Length: Int,
        blockKind: ParagraphBlockKind,
        spans: [InlineSpan],
        listContentStartUTF16: Int? = nil
    ) {
        self.utf16Length = utf16Length
        self.blockKind = blockKind
        self.spans = spans
        self.listContentStartUTF16 = listContentStartUTF16
    }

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

    /// 返回包含或紧贴指定选区的某种强调（同时识别 Markdown 定界符与 HTML 强调标签）。
    public func enclosingEmphasis(marker: InlineMarker, for selection: NSRange) -> InlineSpan? {
        let candidates = spans.filter { !$0.isMultilineFragment && $0.kind.emphasisMarker == marker }
        // 优先取最内层（长度最短）完全包住选区的强调
        let matching = candidates.filter { span in
            if selection.length == 0 {
                return selection.location >= span.wholeRange.location && selection.location <= NSMaxRange(span.wholeRange)
            }
            let inWhole = selection.location >= span.wholeRange.location && NSMaxRange(selection) <= NSMaxRange(span.wholeRange)
            let inContent = selection.location >= span.contentRange.location && NSMaxRange(selection) <= NSMaxRange(span.contentRange)
            return inContent || inWhole
        }
        return matching.min { $0.wholeRange.length < $1.wholeRange.length }
    }
}

/// 轻量 GFM 段落扫描器。
public enum InlineParser {

    /// 开合判定照 GitHub，和预览的 `Web/Preview/src/emphasis.mjs` 一致。
    private static let punctuationRule = PunctuationRule.spec029

    /// 解析单个段落（可含尾部 `\n`）。代码块里的段落不走这里，由 `ParagraphIndex` 按 `CodeBlockMap` 生成。
    public static func parse(_ text: String) -> ParsedParagraph {
        let table = ScalarTable(text)

        // 去掉末尾单个换行符不参与块/行内扫描
        var contentEnd = table.count
        if contentEnd > 0 && table.scalars[contentEnd - 1] == "\n" {
            contentEnd -= 1
        }
        if contentEnd > 0 && table.scalars[contentEnd - 1] == "\r" {
            contentEnd -= 1
        }

        let (blockKind, inlineStart, inlineEnd, listContentUTF16) = detectBlockPrefix(in: table, limit: contentEnd)
        if case .thematicBreak = blockKind {
            return ParsedParagraph(utf16Length: table.utf16Length, blockKind: blockKind, spans: [])
        }
        if case .setextUnderline = blockKind {
            return ParsedParagraph(utf16Length: table.utf16Length, blockKind: blockKind, spans: [])
        }

        var scanner = Scanner(table: table, start: inlineStart, end: inlineEnd)
        let spans = scanner.scan()
        return ParsedParagraph(
            utf16Length: table.utf16Length,
            blockKind: blockKind,
            spans: spans,
            listContentStartUTF16: listContentUTF16
        )
    }

    /// 仅检测段落的块级类型（不运行行内扫描，供 ParagraphIndex 与 OutlineScanner 快速判断使用）。
    public static func detectBlockKind(_ text: String) -> ParagraphBlockKind {
        let table = ScalarTable(text)
        var contentEnd = table.count
        if contentEnd > 0 && table.scalars[contentEnd - 1] == "\n" {
            contentEnd -= 1
        }
        if contentEnd > 0 && table.scalars[contentEnd - 1] == "\r" {
            contentEnd -= 1
        }
        return detectBlockPrefix(in: table, limit: contentEnd).0
    }

    /// 仅按给定起始行内偏移与跨度直接解析整段（允许内部含 `\n` 软换行，供跨行强调与 Setext 标题使用）。
    public static func parseInlineOnly(
        _ text: String,
        fromUTF16 inlineStartUTF16: Int = 0
    ) -> [InlineSpan] {
        let table = ScalarTable(text)
        var contentEnd = table.count
        if contentEnd > 0 && table.scalars[contentEnd - 1] == "\n" { contentEnd -= 1 }
        if contentEnd > 0 && table.scalars[contentEnd - 1] == "\r" { contentEnd -= 1 }
        var startIdx = 0
        while startIdx < contentEnd && table.utf16Starts[startIdx] < inlineStartUTF16 {
            startIdx += 1
        }
        var scanner = Scanner(table: table, start: startIdx, end: contentEnd)
        return scanner.scan()
    }

    /// 判断一行纯文本（不含末尾换行）是否为 Setext 标题下划线（0–3 空格缩进，纯 `=` 或 `-` 后仅可跟空白），返回对应级别（1 或 2）。
    public static func setextUnderlineLevel(of line: String) -> Int? {
        var scalars = Array(line.unicodeScalars)
        while let last = scalars.last, last == "\n" || last == "\r" {
            scalars.removeLast()
        }
        var i = 0
        var leadingSpaces = 0
        while i < scalars.count && scalars[i] == " " {
            leadingSpaces += 1
            i += 1
        }
        guard leadingSpaces <= 3, i < scalars.count else { return nil }
        let ch = scalars[i]
        guard ch == "=" || ch == "-" else { return nil }
        while i < scalars.count && scalars[i] == ch { i += 1 }
        while i < scalars.count {
            if scalars[i] != " " && scalars[i] != "\t" { return nil }
            i += 1
        }
        return ch == "=" ? 1 : 2
    }

    // MARK: - UTF-16 标量表（O(1) 坐标映射，避开 Swift Character 把 \r\n 合并的坑）

    private struct ScalarTable {
        let scalars: [Unicode.Scalar]
        let utf16Starts: [Int]
        var count: Int { scalars.count }
        var utf16Length: Int { utf16Starts[scalars.count] }

        init(_ text: String) {
            let count = text.unicodeScalars.count
            var scalars: [Unicode.Scalar] = []
            var starts: [Int] = []
            scalars.reserveCapacity(count)
            starts.reserveCapacity(count + 1)
            var offset = 0
            for s in text.unicodeScalars {
                scalars.append(s)
                starts.append(offset)
                offset += s.utf16.count
            }
            starts.append(offset)
            self.scalars = scalars
            self.utf16Starts = starts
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

    // MARK: - 块级前缀识别

    static func isThematicBreak(_ scalars: some Collection<Unicode.Scalar>) -> Bool {
        guard let marker = scalars.first, marker == "*" || marker == "-" || marker == "_" else { return false }
        var count = 0
        for scalar in scalars {
            if scalar == marker {
                count += 1
            } else if scalar != " " && scalar != "\t" {
                return false
            }
        }
        return count >= 3
    }

    private static func detectBlockPrefix(
        in table: ScalarTable,
        limit: Int
    ) -> (ParagraphBlockKind, Int, Int, Int?) {
        let s = table.scalars
        var i = 0
        var leadingSpaces = 0
        while i < limit && s[i] == " " {
            leadingSpaces += 1
            i += 1
        }

        // 1. 分隔线（0–3 空格，至少 3 个相同的 * / - / _，中间可夹空白）
        if leadingSpaces <= 3 && isThematicBreak(s[i..<limit]) {
            return (.thematicBreak, limit, limit, nil)
        }

        // 2. ATX 标题（0–3 空格，1–6 个 #，后接空白或行尾）
        if leadingSpaces <= 3 && i < limit && s[i] == "#" {
            let hashStart = i
            while i < limit && s[i] == "#" { i += 1 }
            let level = i - hashStart
            if level <= 6 && (i == limit || s[i] == " " || s[i] == "\t") {
                let markerRange = table.range(hashStart, i)
                var contentStart = i
                while contentStart < limit && (s[contentStart] == " " || s[contentStart] == "\t") {
                    contentStart += 1
                }
                // 识别可选的闭合井号：「## 标题 ##」
                var contentEnd = limit
                var closingRange: NSRange?
                var tail = limit
                while tail > contentStart && (s[tail - 1] == " " || s[tail - 1] == "\t") {
                    tail -= 1
                }
                var closeStart = tail
                while closeStart > contentStart && s[closeStart - 1] == "#" {
                    closeStart -= 1
                }
                if closeStart < tail && (closeStart == contentStart || s[closeStart - 1] == " " || s[closeStart - 1] == "\t") {
                    closingRange = table.range(closeStart, tail)
                    contentEnd = closeStart
                }
                return (.heading(level: level, markerRange: markerRange, closingMarkerRange: closingRange), contentStart, contentEnd, nil)
            }
            i = hashStart
        }

        // 3. 引用块（0–3 空格，一个或多个 `>`，支持 GitHub 提示块 `> [!NOTE]`）
        if leadingSpaces <= 3 && i < limit && s[i] == ">" {
            let quoteStart = i
            var level = 0
            var markerEnd = i
            var j = i
            while j < limit {
                if s[j] == ">" {
                    level += 1
                    j += 1
                    markerEnd = j
                    if j < limit && (s[j] == " " || s[j] == "\t") {
                        j += 1
                    }
                } else if s[j] == " " {
                    // 允许嵌套引用间有最多 3 个空格
                    var sp = j
                    while sp < limit && s[sp] == " " && sp - j < 3 { sp += 1 }
                    if sp < limit && s[sp] == ">" {
                        j = sp
                    } else {
                        break
                    }
                } else {
                    break
                }
            }
            let markerRange = table.range(quoteStart, markerEnd)
            let inlineStart = j

            // 检查是否整行是 GitHub 提示块头部（> [!NOTE] 等）
            if level == 1, let (alert, alertRange, afterAlert) = parseGitHubAlert(in: table, from: inlineStart, limit: limit) {
                return (.blockquote(level: level, markerRange: markerRange, alert: alert, alertMarkerRange: alertRange), afterAlert, limit, nil)
            }
            return (.blockquote(level: level, markerRange: markerRange, alert: nil, alertMarkerRange: nil), inlineStart, limit, nil)
        }

        // 4. 列表项（任意缩进的 `-` / `*` / `+` 或 1–9 位数字加 `.`/`)`，后接空白，支持任务复选框）
        var listPos = 0
        while listPos < limit && (s[listPos] == " " || s[listPos] == "\t") {
            listPos += 1
        }
        if listPos < limit {
            let markerStart = listPos
            var markerEnd: Int?
            if s[listPos] == "-" || s[listPos] == "*" || s[listPos] == "+" {
                let next = listPos + 1
                if next < limit && (s[next] == " " || s[next] == "\t") {
                    markerEnd = next
                }
            } else if isASCIIDigit(s[listPos]) {
                var d = listPos
                while d < limit && isASCIIDigit(s[d]) && d - listPos < 9 { d += 1 }
                if d < limit && (s[d] == "." || s[d] == ")") {
                    let next = d + 1
                    if next < limit && (s[next] == " " || s[next] == "\t") {
                        markerEnd = next
                    }
                }
            }

            if let mEnd = markerEnd {
                var contentStart = mEnd + 1
                while contentStart < limit && (s[contentStart] == " " || s[contentStart] == "\t") {
                    contentStart += 1
                }
                var checkboxRange: NSRange?
                var isChecked: Bool?
                if contentStart + 2 < limit
                    && s[contentStart] == "["
                    && (s[contentStart + 1] == " " || s[contentStart + 1] == "x" || s[contentStart + 1] == "X")
                    && s[contentStart + 2] == "]"
                    && (contentStart + 3 == limit || s[contentStart + 3] == " " || s[contentStart + 3] == "\t")
                {
                    checkboxRange = table.range(contentStart, contentStart + 3)
                    isChecked = s[contentStart + 1] != " "
                    contentStart += 3
                    while contentStart < limit && (s[contentStart] == " " || s[contentStart] == "\t") {
                        contentStart += 1
                    }
                }
                return (
                    .listItem(markerRange: table.range(markerStart, mEnd), checkboxRange: checkboxRange, isChecked: isChecked),
                    contentStart,
                    limit,
                    table.utf16Starts[contentStart]
                )
            }
        }

        return (.paragraph, 0, limit, nil)
    }

    private static func parseGitHubAlert(
        in table: ScalarTable,
        from start: Int,
        limit: Int
    ) -> (GitHubAlertKind, NSRange, Int)? {
        let s = table.scalars
        var i = start
        while i < limit && (s[i] == " " || s[i] == "\t") { i += 1 }
        guard i + 3 < limit, s[i] == "[", s[i + 1] == "!" else { return nil }
        var j = i + 2
        while j < limit && s[j] != "]" && isASCIIAlpha(s[j]) { j += 1 }
        guard j < limit, s[j] == "]" else { return nil }
        let name = table.string(i + 2, j).uppercased()
        guard let kind = GitHubAlertKind(rawValue: name) else { return nil }
        var tail = j + 1
        while tail < limit && (s[tail] == " " || s[tail] == "\t") { tail += 1 }
        guard tail == limit else { return nil }
        return (kind, table.range(i, j + 1), tail)
    }

    // MARK: - 行内扫描器（CommonMark 优先级 + 定界符栈）

    private struct DelimiterRun {
        let scalar: Unicode.Scalar
        let originalCount: Int
        var start: Int
        var end: Int
        let canOpen: Bool
        let canClose: Bool
        var remaining: Int { end - start }
    }

    private struct BracketOpener {
        let isImage: Bool
        let markerStart: Int
        let textStart: Int
        let delimiterStackIndex: Int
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
        let start: Int
        let end: Int

        var spans: [InlineSpan] = []
        var delimiters: [DelimiterRun] = []
        var brackets: [BracketOpener] = []
        var htmlOpeners: [HTMLOpener] = []
        /// 最后一个 `\)`、`\]` 在哪儿，没有是 -1。头一次用到才找。
        private var lastBackslashed: [Unicode.Scalar: Int] = [:]

        init(table: ScalarTable, start: Int, end: Int) {
            (self.table, self.start, self.end) = (table, start, end)
        }

        mutating func scan() -> [InlineSpan] {
            let s = table.scalars
            var i = start

            while i < end {
                let ch = s[i]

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
                    if ch != "~" || runLen == 2 {
                        let sees = { EmphasisRules.sees($0, from: ch, rule: punctuationRule) }
                        let before = s[start..<i].last(where: sees)
                        let after = s[runEnd..<end].first(where: sees)
                        let left = EmphasisRules.isLeftFlanking(before: before, after: after, rule: punctuationRule)
                        let right = EmphasisRules.isRightFlanking(before: before, after: after, rule: punctuationRule)
                        let canOpen: Bool
                        let canClose: Bool
                        if ch == "_" {
                            canOpen = left && (!right || EmphasisRules.isPunctuation(before, rule: punctuationRule))
                            canClose = right && (!left || EmphasisRules.isPunctuation(after, rule: punctuationRule))
                        } else {
                            canOpen = left
                            canClose = right
                        }
                        if canOpen || canClose {
                            delimiters.append(DelimiterRun(
                                scalar: ch,
                                originalCount: runLen,
                                start: i,
                                end: runEnd,
                                canOpen: canOpen,
                                canClose: canClose
                            ))
                        }
                    }
                    i = runEnd
                    continue
                }

                // 7. 裸网址自动链接（与预览的 markdown-it linkify 保持一致，方便编辑菜单「打开链接」）
                if (ch == "h" || ch == "H"), let bare = parseBareURL(from: i) {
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
            var openParens = 0
            while j < end {
                let c = s[j]
                if c == " " || c == "\t" || c == "\n" || c == "\r" || c == "<" || c == ">" || c == "\"" || c == "'" {
                    break
                }
                // 中文标点或全角字符通常不是裸网址正文
                if c.value >= 0x3000 && c.value <= 0x303F { break }
                if c.value >= 0xFF00 && c.value <= 0xFFEF { break }
                if c == "(" { openParens += 1 }
                if c == ")" {
                    if openParens == 0 { break }
                    openParens -= 1
                }
                j += 1
            }
            // 去掉末尾常见的句末标点
            while j > index + schemeLen {
                let last = s[j - 1]
                if last == "." || last == "," || last == ";" || last == ":" || last == "!" || last == "?" || last == "]" {
                    j -= 1
                } else {
                    break
                }
            }
            guard j > index + schemeLen else { return nil }
            let url = table.string(index, j)
            guard url.contains(".") else { return nil }
            let range = table.range(index, j)
            let span = InlineSpan(
                kind: .autolink(url: url),
                wholeRange: range,
                openMarkerRange: NSRange(location: range.location, length: 0),
                contentRange: range,
                closeMarkerRange: NSRange(location: NSMaxRange(range), length: 0)
            )
            return (span, j)
        }

        private struct OpenerBottomKey: Hashable {
            let scalar: UInt32
            let mod3: Int
            let canOpen: Bool
        }

        private mutating func processEmphasis(from stackBottom: Int) {
            guard stackBottom < delimiters.count else { return }

            // CommonMark 规范的 openers_bottom 剪枝表，防止无匹配闭合定界符退化为 O(N²)
            var openersBottom: [OpenerBottomKey: Int] = [:]
            var closerIdx = stackBottom
            while closerIdx < delimiters.count {
                guard delimiters[closerIdx].canClose && delimiters[closerIdx].remaining > 0 else {
                    closerIdx += 1
                    continue
                }

                let closer = delimiters[closerIdx]
                let closerChar = closer.scalar
                let bottomKey = OpenerBottomKey(
                    scalar: closerChar.value,
                    mod3: closer.originalCount % 3,
                    canOpen: closer.canOpen
                )
                let minOpener = max(stackBottom, (openersBottom[bottomKey] ?? (stackBottom - 1)) + 1)
                var openerIdx = closerIdx - 1
                var foundOpener: Int?

                while openerIdx >= minOpener {
                    let opener = delimiters[openerIdx]
                    if opener.canOpen && opener.remaining > 0 && opener.scalar == closerChar {
                        // CommonMark Rule of 3（* 与 _）
                        if closerChar != "~" {
                            let eitherBoth = (opener.canOpen && opener.canClose) || (closer.canOpen && closer.canClose)
                            if eitherBoth
                                && (opener.originalCount + closer.originalCount) % 3 == 0
                                && !(opener.originalCount % 3 == 0 && closer.originalCount % 3 == 0)
                            {
                                openerIdx -= 1
                                continue
                            }
                        }
                        foundOpener = openerIdx
                        break
                    }
                    openerIdx -= 1
                }

                guard let matchOpenerIdx = foundOpener else {
                    openersBottom[bottomKey] = closerIdx - 1
                    if !delimiters[closerIdx].canOpen {
                        delimiters[closerIdx].end = delimiters[closerIdx].start
                    }
                    closerIdx += 1
                    continue
                }

                let opener = delimiters[matchOpenerIdx]
                let useCount: Int
                let kind: InlineSpanKind
                if closerChar == "~" {
                    useCount = 2
                    kind = .strikethrough
                } else if opener.remaining >= 2 && closer.remaining >= 2 {
                    useCount = 2
                    kind = .strong
                } else {
                    useCount = 1
                    kind = .emphasis
                }

                let openMarkerStart = opener.end - useCount
                let openMarkerEnd = opener.end
                let closeMarkerStart = closer.start
                let closeMarkerEnd = closer.start + useCount

                spans.append(InlineSpan(
                    kind: kind,
                    wholeRange: table.range(openMarkerStart, closeMarkerEnd),
                    openMarkerRange: table.range(openMarkerStart, openMarkerEnd),
                    contentRange: table.range(openMarkerEnd, closeMarkerStart),
                    closeMarkerRange: table.range(closeMarkerStart, closeMarkerEnd)
                ))

                delimiters[matchOpenerIdx].end -= useCount
                delimiters[closerIdx].start += useCount

                // 清除夹在开闭之间的未配对定界符，避免产生交叉强调
                if matchOpenerIdx + 1 < closerIdx {
                    for mid in (matchOpenerIdx + 1)..<closerIdx {
                        delimiters[mid].end = delimiters[mid].start
                    }
                }

                if delimiters[closerIdx].remaining == 0 {
                    closerIdx += 1
                }
            }
        }
    }

    // MARK: - ASCII 工具

    private static func isASCIIAlpha(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x61 && scalar.value <= 0x7A)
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
