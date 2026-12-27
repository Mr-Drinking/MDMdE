// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 格式栏切换语义（参考 Paper 与 FSNotes）：
//   · 加粗、斜体、删除线：选区在同种样式内就去掉标记（`**` 和 `<strong>` 都认），不在就加上，精确保持选区；
//     插之前先在内存里插一遍、重新解析，变样的不正好是选中的字就改插 HTML 标签（`AGENTS.md` 第 9 条）；
//   · 互斥的块级前缀（标题、引用、列表）先去旧再加新；
//   · 链接插入 `[]()`，已经在链接里的只挪插入点：文字、地址、链接后面，点一次走一步；
//   · 选中文字粘贴网址自动变成 Markdown 链接；
//   · 表格对齐后把光标放回原来的单元格。

import Foundation

/// 一次可交给 UITextView 执行（并自然进入撤销栈）的局部编辑描述。
/// 所有偏移均为相对传入文本起点的 UTF-16 坐标。
public struct FormatEdit: Equatable, Sendable {
    public let replaceRange: NSRange
    public let replacement: String
    public let newSelection: NSRange

    public init(replaceRange: NSRange, replacement: String, newSelection: NSRange) {
        self.replaceRange = replaceRange
        self.replacement = replacement
        self.newSelection = newSelection
    }
}

/// 块级格式样式（行首前缀）。
public enum BlockFormatStyle: Equatable, Hashable, Sendable {
    case heading(Int)   // 1...6
    case blockquote
    case bulletList
    case orderedList
    case taskList

    var prefix: String {
        switch self {
        case .heading(let level):
            let clamped = min(max(1, level), 6)
            return String(repeating: "#", count: clamped) + " "
        case .blockquote:
            return "> "
        case .bulletList:
            return "- "
        case .orderedList:
            return "1. "
        case .taskList:
            return "- [ ] "
        }
    }
}

public enum FormatToggle {

    // MARK: - 加粗、斜体、删除线

    /// 加粗、斜体、删除线点一次：选中的字已经是这种样式就去掉，不是就加上；没有选中的，管接下来在光标处打的字。
    /// 坐标是全文的。选中几行时只管第一行，表格只管一格。
    /// 加不上时交回 nil：选中的是代码、公式、网址里的一截，标记插进去只会变成字。
    public static func toggleInline(_ marker: InlineMarker, selection: NSRange, in index: ParagraphIndex) -> FormatEdit? {
        guard selection.length == 0 else { return toggle(marker, selection, in: index.structure) }
        // 假装打了一个字，选中它点一次，再把这个字拿掉
        let text = index.structure, caret = NSRange(location: min(max(0, selection.location), text.units.count), length: 0)
        var units = text.units
        units.insert(0x5B57, at: caret.location)
        let typing = ParagraphIndex.Structure(units: units), typed = NSRange(location: caret.location, length: 1)
        // 打的字不会是这种样式，但是光标挨着它：去掉它。夹在空的一对标记中间的（`**|**`）算前一种，去掉的正好是这一对
        if emphasis(marker, around: typed, in: typing) == nil, let touching = emphasis(marker, around: caret, in: text) {
            return removing(touching, selection: caret, in: text)
        }
        return toggle(marker, typed, in: typing).map { edit in
            let typed = NSRange(location: edit.newSelection.location - edit.replaceRange.location, length: 1)
            return FormatEdit(
                replaceRange: NSRange(location: edit.replaceRange.location, length: edit.replaceRange.length - 1),
                replacement: (edit.replacement as NSString).replacingCharacters(in: typed, with: ""),
                newSelection: NSRange(location: edit.newSelection.location, length: 0)
            )
        }
    }

    private static func toggle(_ marker: InlineMarker, _ selection: NSRange, in text: ParagraphIndex.Structure) -> FormatEdit? {
        guard let words = text.words(in: selection) else { return nil }
        let selected = NSRange(words.range), block = Trial(text, words.line, words.kind)
        // 两头的标记不是字，不算选中的；选中的只有标记时，看它是哪一对的
        let seen = block.withoutMarkers(selected)
        if let existing = emphasis(marker, around: seen ?? selected, in: text) { return removing(existing, selection: selected, in: text) }
        guard let seen else { return nil }
        let tag = marker.htmlTag
        for target in block.places(around: seen) {
            for (open, close) in [(marker.rawValue, marker.rawValue), ("<\(tag)>", "</\(tag)>")] where block.fits(open, close, around: target, as: marker) {
                // 选中的还是那几个字；选区的边在插进去的标记外面时，标记也算在里面
                let start = selected.location + (selected.location < target.location ? 0 : open.utf16.count)
                let end = NSMaxRange(selected) + open.utf16.count + (NSMaxRange(selected) > NSMaxRange(target) ? close.utf16.count : 0)
                return FormatEdit(
                    replaceRange: target,
                    replacement: open + String(decoding: text.units[Range(target)!], as: UTF16.self) + close,
                    newSelection: NSRange(location: start, length: end - start)
                )
            }
        }
        return nil
    }

    /// 把 `selection` 整个包住的、挨着光标的那一层，几层都是时取最里面的。
    private static func emphasis(_ marker: InlineMarker, around selection: NSRange, in text: ParagraphIndex.Structure) -> InlineSpan? {
        text.inlineSpans(around: text.lines.zeroBasedLine(atUTF16Offset: selection.location)).filter {
            $0.kind.emphasisMarker == marker && $0.wholeRange.location <= selection.location && NSMaxRange(selection) <= NSMaxRange($0.wholeRange)
        }.min { $0.wholeRange.length < $1.wholeRange.length }
    }

    /// 去掉这一层的标记，选中的还是那几个字。
    private static func removing(_ span: InlineSpan, selection: NSRange, in text: ParagraphIndex.Structure) -> FormatEdit {
        let content = span.contentRange
        // `3~5天，返工6~10天`、`~/a，~/b` 里的 `~` 是正文，删掉意思就变了：前面加反斜杠，字一个不少
        let isText = span.openMarkerRange.length == 1 && span.kind == .strikethrough && [span.openMarkerRange, span.closeMarkerRange].contains { mark in
            [mark.location - 1, NSMaxRange(mark)].contains { text.units.indices.contains($0) && (0x2F...0x39).contains(text.units[$0]) }
        }
        let mark = isText ? "\\~" : "", shift = span.openMarkerRange.length - mark.utf16.count
        let start = min(max(selection.location, content.location), NSMaxRange(content))
        let end = min(max(NSMaxRange(selection), content.location), NSMaxRange(content))
        var kept = NSRange(location: start - shift, length: end - start)
        // 选中的只有标记，去掉以后就选中里面的字
        if selection.length > 0, kept.length == 0 { kept = NSRange(location: content.location - shift, length: content.length) }
        return FormatEdit(
            replaceRange: span.wholeRange,
            replacement: mark + String(decoding: text.units[content.location..<NSMaxRange(content)], as: UTF16.self) + mark,
            newSelection: kept
        )
    }

    // MARK: 插之前先试一遍

    /// 选中的字所在的那一块，拿来试插标记。
    private struct Trial {
        private let text: ParagraphIndex.Structure
        private let line: Int
        private let kind: Block.Kind
        private let pieces: Range<Int>
        private let start: Int
        /// 块太长，`pieces` 只是其中几行。
        private let isExcerpt: Bool
        /// 现在是什么样，两种口径各一份。两种都要对：插出来的放到别的 Markdown 软件里也认。
        private let before: [(rule: PunctuationRule, looks: [Look])]

        init(_ text: ParagraphIndex.Structure, _ line: Int, _ kind: Block.Kind) {
            let pieces = text.pieces(around: line)
            (self.text, self.line, self.kind, self.pieces, start) = (text, line, kind, pieces, text.document.pieces[pieces.lowerBound].start)
            isExcerpt = text.isExcerpt(around: line)
            before = [.spec029, .spec031].map { [isExcerpt] in ($0, looks(kind, text.document.pieces[pieces], in: text.units, rule: $0, isExcerpt: isExcerpt)) }
        }

        /// 从头一个字到末一个字，两头的标记去掉。全是标记时没有。
        func withoutMarkers(_ range: NSRange) -> NSRange? {
            let looks = before[0].looks[range.location - start..<NSMaxRange(range) - start]
            guard let first = looks.firstIndex(where: { !$0.isMarker }), let last = looks.lastIndex(where: { !$0.isMarker }) else { return nil }
            return NSRange(location: first + start, length: last - first + 1)
        }

        /// 可以插在哪儿。边上挨着别的标记时，插在它里面还是外面，显示出来都一样，可是不一定都行得通：
        /// `中~~重点~~中` 里加粗，插在里面删除线就失效了。先从里到外试不和别的标记交错的，再试交错的。
        func places(around seen: NSRange) -> [NSRange] {
            // 选中的是公式里面的字，不插到公式外面：公式加粗没有效果
            let spans = before.flatMap { text.inlineSpans(around: line, rule: $0.rule) }.filter { $0.kind != .mathSpan || NSIntersectionRange($0.contentRange, seen) != seen }
            let markers = spans.flatMap { [$0.openMarkerRange, $0.closeMarkerRange] }.filter { $0.length > 0 }
            var starts = [seen.location], ends = [NSMaxRange(seen)]
            while starts.count < 4, let next = markers.first(where: { NSMaxRange($0) == starts.last }) { starts.append(next.location) }
            while ends.count < 4, let next = markers.first(where: { $0.location == ends.last }) { ends.append(NSMaxRange(next)) }
            // `<strong>www.a.com` 在 GitHub 上不是链接，前面得有空格：把空格也圈进来
            if seen.location > start, text.units[seen.location - 1] == 0x20, text.units[seen.location...].starts(with: "www.".utf16) { starts.append(seen.location - 1) }
            let places = starts.flatMap { start in ends.map { NSRange(location: start, length: $0 - start) } }
            func isCrossed(_ place: NSRange) -> Bool {
                spans.contains {
                    // 裸网址没有标记，后面紧跟着的中文也算在里面，不看
                    let shared = NSIntersectionRange($0.wholeRange, place)
                    return $0.openMarkerRange.length > 0 && shared.length > 0 && shared != $0.wholeRange && NSIntersectionRange($0.contentRange, place) != place
                }
            }
            return places.filter { !isCrossed($0) } + places.filter(isCrossed)
        }

        /// 在内存里插一遍，整篇重新解析：块没有变，圈住的字都有了这种样式，别的字和原来一样，才算对。
        /// 标签放宽一点，旁边失效的标记可以跟着生效，原来有的样式不少就行：紧挨着的（`别的**“重点”**，` 里的「别的」），插什么都会这样。
        func fits(_ open: String, _ close: String, around target: NSRange, as marker: InlineMarker) -> Bool {
            var units = text.units
            units.insert(contentsOf: close.utf16, at: NSMaxRange(target))
            units.insert(contentsOf: open.utf16, at: target.location)
            let document = BlockDocument(units: units)
            guard document.blocks == text.document.blocks else { return false }
            let inside = target.location - start..<NSMaxRange(target) - start
            func mark(_ tag: String) -> [Look] { [Look](repeating: .emphasisMarker, count: tag.utf16.count) }
            return before.allSatisfy { rule, before in
                let styled = before[inside].map { $0.isMarker ? $0 : $0.union(.of(marker)) }
                let expected = before[..<inside.lowerBound] + mark(open) + styled + mark(close) + before[inside.upperBound...]
                let after = looks(kind, document.pieces[pieces], in: units, rule: rule, isExcerpt: isExcerpt)
                return after == expected || open != marker.rawValue && zip(after, expected).allSatisfy { $0.isMarker || !$1.isMarker && $0.isSuperset(of: $1) }
            }
        }
    }

    /// 一个字看起来怎样，一种样式一位。是标记的不看样式：它本来就不是字。
    private struct Look: OptionSet {
        var rawValue: UInt16
        static let emphasisMarker = Look(rawValue: 1 << 15), otherMarker = Look(rawValue: 1 << 14), address = Look(rawValue: 1 << 9)
        var isMarker: Bool { self == .emphasisMarker || self == .otherMarker }

        static func of(_ marker: InlineMarker) -> Look {
            switch marker {
            case .strong: Look(rawValue: 1)
            case .emphasis: Look(rawValue: 1 << 1)
            case .strikethrough: Look(rawValue: 1 << 2)
            }
        }

        static func of(_ kind: InlineSpanKind) -> Look {
            switch kind {
            case .codeSpan: Look(rawValue: 1 << 3)
            case .htmlCode: Look(rawValue: 1 << 4)
            case .htmlKeyboard: Look(rawValue: 1 << 5)
            case .htmlInsert: Look(rawValue: 1 << 6)
            case .mathSpan: Look(rawValue: 1 << 7)
            case .link: Look(rawValue: 1 << 8)
            case .autolink: .address
            default: kind.emphasisMarker.map(of) ?? []
            }
        }
    }

    /// 这几截字，从头一截的开头到末一截的末尾，一个字一个。
    private static func looks(_ kind: Block.Kind, _ pieces: ArraySlice<Piece>, in units: [UInt16], rule: PunctuationRule, isExcerpt: Bool) -> [Look] {
        guard let start = pieces.first?.start, let end = pieces.last?.end else { return [] }
        let spans = ParagraphIndex.Structure.inlineSpans(kind, pieces, in: units, rule: rule, isExcerpt: isExcerpt) ?? []
        var looks = [Look](repeating: [], count: end - start), painted: [UInt16: Int] = [:]
        for span in spans {
            // 同一种样式套着许多层时，涂过的不重涂
            let look = Look.of(span.kind), from = max(span.contentRange.location, painted[look.rawValue] ?? 0), to = NSMaxRange(span.contentRange)
            guard !look.isEmpty, from < to else { continue }
            // 网址后面紧跟着的中文也算进了网址，多半是正文：插了标签，网址就在那里断开
            for offset in from..<to where look != .address || units[offset] < 0x80 { looks[offset - start].formUnion(look) }
            painted[look.rawValue] = to
        }
        for span in spans {
            for range in [span.openMarkerRange, span.closeMarkerRange] {
                for offset in range.location..<NSMaxRange(range) { looks[offset - start] = span.kind.emphasisMarker == nil ? .otherMarker : .emphasisMarker }
            }
        }
        return looks
    }

    // MARK: - 行内代码切换

    public static func toggleInlineCode(
        in paragraph: String,
        selection: NSRange,
        parsed: ParsedParagraph? = nil
    ) -> FormatEdit {
        let ns = paragraph as NSString
        let clampedLoc = min(max(0, selection.location), ns.length)
        let clampedLen = min(max(0, selection.length), ns.length - clampedLoc)
        let safeSel = NSRange(location: clampedLoc, length: clampedLen)
        let structure = parsed ?? InlineParser.parse(paragraph)

        if let existing = structure.spans.first(where: { span in
            guard span.kind == .codeSpan else { return false }
            if safeSel.length == 0 {
                return safeSel.location >= span.wholeRange.location && safeSel.location <= NSMaxRange(span.wholeRange)
            }
            return safeSel.location >= span.wholeRange.location && NSMaxRange(safeSel) <= NSMaxRange(span.wholeRange)
        }) {
            var content = ns.substring(with: existing.contentRange)
            // CommonMark 规则：多反引号且首尾加过对称空格的，去掉一对保护空格
            if existing.openMarkerRange.length > 1, content.hasPrefix(" "), content.hasSuffix(" "), content.count >= 2 {
                content = String(content.dropFirst().dropLast())
            }
            let newSel: NSRange
            if safeSel.length == 0 {
                let offset = min((content as NSString).length, max(0, safeSel.location - existing.contentRange.location))
                newSel = NSRange(location: existing.wholeRange.location + offset, length: 0)
            } else {
                newSel = NSRange(location: existing.wholeRange.location, length: (content as NSString).length)
            }
            return FormatEdit(replaceRange: existing.wholeRange, replacement: content, newSelection: newSel)
        }

        if safeSel.length == 0 {
            if safeSel.location >= 1, safeSel.location + 1 <= ns.length,
               ns.substring(with: NSRange(location: safeSel.location - 1, length: 2)) == "``"
            {
                let pair = NSRange(location: safeSel.location - 1, length: 2)
                return FormatEdit(replaceRange: pair, replacement: "", newSelection: NSRange(location: pair.location, length: 0))
            }
            return FormatEdit(replaceRange: safeSel, replacement: "``", newSelection: NSRange(location: safeSel.location + 1, length: 0))
        }

        // 排除末尾换行符，避免跨段选区把 `\n`/`\r` 一起包进反引号
        var wrapRange = safeSel
        while wrapRange.length > 0 {
            let lastUnit = ns.character(at: NSMaxRange(wrapRange) - 1)
            if lastUnit == 0x0A || lastUnit == 0x0D {
                wrapRange.length -= 1
            } else {
                break
            }
        }
        guard wrapRange.length > 0 else {
            return FormatEdit(replaceRange: safeSel, replacement: "``", newSelection: NSRange(location: safeSel.location + 1, length: 0))
        }

        let inner = ns.substring(with: wrapRange)
        // 如果内容包含反引号，自动选择比最长连续反引号多 1 个的定界符
        var maxRun = 0
        var run = 0
        for scalar in inner.unicodeScalars {
            if scalar == "`" {
                run += 1
                maxRun = max(maxRun, run)
            } else {
                run = 0
            }
        }
        let ticks = String(repeating: "`", count: maxRun + 1)
        let needsSpacePad = inner.hasPrefix("`") || inner.hasSuffix("`")
        let open = needsSpacePad ? "\(ticks) " : ticks
        let close = needsSpacePad ? " \(ticks)" : ticks
        let replacement = open + inner + close
        let newSel = NSRange(location: wrapRange.location + (open as NSString).length, length: wrapRange.length)
        return FormatEdit(replaceRange: wrapRange, replacement: replacement, newSelection: newSel)
    }

    // MARK: - 块级前缀切换（标题 / 引用 / 列表，互斥替换）

    /// 标题循环：普通段落 → H1 → H2 → … → H(maxLevel) → 普通段落（默认循环至 H4）。
    public static func cycleHeading(
        in paragraph: String,
        selection: NSRange,
        maxLevel: Int = 4
    ) -> FormatEdit {
        let cap = min(max(1, maxLevel), 6)
        if let existing = detectLeadingBlockPrefix(in: paragraph),
           case .heading(let level) = existing.style
        {
            if level < cap {
                return toggleBlock(.heading(level + 1), in: paragraph, selection: selection)
            } else {
                // 已达到最高循环层级：去掉标题前缀回到普通段落
                return toggleBlock(.heading(level), in: paragraph, selection: selection)
            }
        }
        return toggleBlock(.heading(1), in: paragraph, selection: selection)
    }

    public static func toggleBlock(
        _ style: BlockFormatStyle,
        in paragraph: String,
        selection: NSRange
    ) -> FormatEdit {
        let ns = paragraph as NSString
        let clampedLoc = min(max(0, selection.location), ns.length)
        let clampedLen = min(max(0, selection.length), ns.length - clampedLoc)
        let safeSel = NSRange(location: clampedLoc, length: clampedLen)

        let existing = detectLeadingBlockPrefix(in: paragraph)
        let targetPrefix = style.prefix

        let replaceRange: NSRange
        let replacement: String

        if let existing {
            if existing.style == style {
                // 再次点击同种块样式：移除前缀
                replaceRange = existing.range
                replacement = ""
            } else {
                // 互斥替换（如把引用换成标题，或二级标题换成三级标题）
                replaceRange = existing.range
                replacement = targetPrefix
            }
        } else {
            replaceRange = NSRange(location: 0, length: 0)
            replacement = targetPrefix
        }

        let repLen = (replacement as NSString).length
        let delta = repLen - replaceRange.length
        let prefixEnd = NSMaxRange(replaceRange)
        let newLoc: Int
        let newLen: Int
        if safeSel.location >= prefixEnd {
            newLoc = max(0, safeSel.location + delta)
            newLen = safeSel.length
        } else {
            let selEnd = NSMaxRange(safeSel)
            newLoc = repLen
            newLen = max(0, selEnd - prefixEnd)
        }
        let newSel = NSRange(location: newLoc, length: newLen)
        return FormatEdit(replaceRange: replaceRange, replacement: replacement, newSelection: newSel)
    }

    private static func detectLeadingBlockPrefix(in paragraph: String) -> (style: BlockFormatStyle, range: NSRange)? {
        let ns = paragraph as NSString
        var idx = 0
        while idx < ns.length && ns.character(at: idx) == 0x20 && idx < 3 { idx += 1 }
        guard idx < ns.length else { return nil }
        let rest = ns.substring(from: idx)

        // 标题 `# `..`###### `（允许多个空格或仅 `#`；按标量检查换行，避开 Swift Character 把 `\r\n` 合并）
        if rest.hasPrefix("#") {
            let count = rest.prefix(while: { $0 == "#" }).count
            let afterHashes = rest.dropFirst(count)
            let nextScalar = afterHashes.unicodeScalars.first
            if (1...6).contains(count),
               (nextScalar == nil || nextScalar == " " || nextScalar == "\t" || nextScalar == "\n" || nextScalar == "\r")
            {
                let wsCount = afterHashes.prefix(while: { $0 == " " || $0 == "\t" }).count
                return (.heading(count), NSRange(location: 0, length: idx + count + wsCount))
            }
        }
        // 引用 `> `
        if rest.hasPrefix("> ") || rest.hasPrefix(">\t") {
            return (.blockquote, NSRange(location: 0, length: idx + 2))
        }
        if rest.hasPrefix(">") {
            return (.blockquote, NSRange(location: 0, length: idx + 1))
        }
        // 任务列表 `- [ ] ` / `* [ ] ` / `+ [ ] `
        for bullet in ["-", "*", "+"] {
            for box in ["[ ]", "[x]", "[X]"] {
                let prefixSpace = "\(bullet) \(box) "
                let prefixTab = "\(bullet) \(box)\t"
                if rest.hasPrefix(prefixSpace) {
                    return (.taskList, NSRange(location: 0, length: idx + (prefixSpace as NSString).length))
                }
                if rest.hasPrefix(prefixTab) {
                    return (.taskList, NSRange(location: 0, length: idx + (prefixTab as NSString).length))
                }
            }
        }
        // 无序列表 `- ` / `* ` / `+ `
        if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ")
            || rest.hasPrefix("-\t") || rest.hasPrefix("*\t") || rest.hasPrefix("+\t")
        {
            return (.bulletList, NSRange(location: 0, length: idx + 2))
        }
        // 有序列表 `1. ` / `1) `
        let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
        if !digits.isEmpty, digits.count <= 9 {
            let after = rest.dropFirst(digits.count)
            if after.hasPrefix(". ") || after.hasPrefix(") ") || after.hasPrefix(".\t") || after.hasPrefix(")\t") {
                return (.orderedList, NSRange(location: 0, length: idx + digits.count + 2))
            }
        }
        return nil
    }

    // MARK: - 链接模板与粘贴网址自动变成 Markdown 链接

    /// 点「添加链接」。不在链接里的插入 `[]()`：有选中的字就套上它，插入点停在圆括号里；没有就停在方括号里，先写文字。
    /// 选中几行的只管第一行，免得生成跨行破坏结构的 `[a\nb]()`。
    ///
    /// 已经在一个链接里的不再套一个，只挪插入点，往后走一步：从文字到地址末尾，从地址到链接后面。手机上挪插入点不方便，写完文字、选好文件都接着点它。
    /// `<地址>` 没有文字，在里面点直接到它后面。选中的字跨着链接、代码的边，里面夹着链接的交回 nil：套上去原来的就坏了。
    /// 只认写在一行里的，引用式的、HTML 写的不认（`InlineParser`）。
    public static func insertLink(selection: NSRange, in index: ParagraphIndex) -> FormatEdit? {
        let text = index.structure, start = min(max(0, selection.location), text.units.count), end = min(max(start, NSMaxRange(selection)), text.units.count)
        let words = text.units[start..<end].prefix { $0 != 0x0A && $0 != 0x0D }, selected = NSRange(words.indices)
        let spans = text.inlineSpans(around: text.lines.zeroBasedLine(atUTF16Offset: start))
        let links = spans.filter { if case .link = $0.kind { true } else { isAngled($0) } }
        // 几层都是时取最里面的。正好选中一整个链接的，也算在它的文字里；图片可以再套一层链接
        let around = links.filter { link in
            NSMaxRange(link.openMarkerRange) <= start && NSMaxRange(selected) < NSMaxRange(link.wholeRange) || link.wholeRange == selected && !isImage(link)
        }.min { $0.wholeRange.length < $1.wholeRange.length }
        if let link = around, isAngled(link) {
            let caret = NSRange(location: NSMaxRange(link.wholeRange), length: 0)
            return FormatEdit(replaceRange: caret, replacement: "", newSelection: caret)
        }
        if let link = around {
            // `](` 后面到 `)` 前面：地址，也许还有标题
            let inside = text.units[link.closeMarkerRange.location + 2..<NSMaxRange(link.wholeRange) - 1]
            let isInText = NSMaxRange(selected) < inside.startIndex || link.wholeRange == selected
            let caret = NSRange(location: isInText ? addressEnd(in: inside) : NSMaxRange(link.wholeRange), length: 0)
            return FormatEdit(replaceRange: caret, replacement: "", newSelection: caret)
        }
        guard canBecomeLinkText(selected, among: spans) else { return nil }
        return FormatEdit(
            replaceRange: selected, replacement: "[" + String(decoding: words, as: UTF16.self) + "]()",
            newSelection: NSRange(location: start + (words.isEmpty ? 1 : words.count + 3), length: 0)
        )
    }

    private static func isImage(_ span: InlineSpan) -> Bool { if case .link(_, isImage: true) = span.kind { true } else { false } }

    /// 尖括号括着的 `<地址>`，和 `<local:MyControl/>` 这样的代码。
    private static func isAngled(_ span: InlineSpan) -> Bool {
        switch span.kind {
        case .autolink: span.openMarkerRange.length > 0
        case .angledCode: true
        default: false
        }
    }

    /// 选中的这一段能不能套成链接的文字。链接不能套链接；代码、公式、图片、标签要整个在里面，粗体这些可以只有里面的字，不能带着一边的标记。
    private static func canBecomeLinkText(_ selected: NSRange, among spans: [InlineSpan]) -> Bool {
        spans.allSatisfy { span in
            let shared = NSIntersectionRange(span.wholeRange, selected)
            guard shared.length > 0 else { return true }
            switch span.kind {
            case .link(_, isImage: false): return false
            case .link, .codeSpan, .mathSpan, .htmlCode, .htmlTag, .escape: return shared == span.wholeRange
            default:
                return !isAngled(span) && (shared == span.wholeRange || [span.openMarkerRange, span.closeMarkerRange].allSatisfy { NSIntersectionRange($0, selected).length == 0 })
            }
        }
    }

    /// 圆括号里，地址到哪儿为止：空白前面；尖括号括着的到收尾的尖括号前面，转义的不算。
    private static func addressEnd(in inside: ArraySlice<UInt16>) -> Int {
        func isBlank(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 }
        guard let start = inside.firstIndex(where: { !isBlank($0) }) else { return inside.endIndex }
        guard inside[start] == 0x3C else { return inside[start...].firstIndex(where: isBlank) ?? inside.endIndex }
        var isEscaped = false
        return inside[start...].firstIndex { unit in
            defer { isEscaped = unit == 0x5C && !isEscaped }
            return unit == 0x3E && !isEscaped
        } ?? inside.endIndex
    }

    private static func containsNewline(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0 == "\n" || $0 == "\r" }
    }

    /// 粘贴的整个就是一个网址（`http`、`https`）时，是哪个网址。
    public static func webAddress(in pasted: String) -> String? {
        let address = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isWebAddress(address), !containsNewline(address), !address.contains(" "), let host = URL(string: address)?.host, !host.isEmpty else { return nil }
        return address
    }

    private static func isWebAddress(_ text: String) -> Bool { text.hasPrefix("https://") || text.hasPrefix("http://") }

    /// 粘贴一个网址，或者「拷贝路径」拷的路径。插入点在链接空着的地址里，或者选中了整个旧地址，写成地址；选着字的，变成 `[选中的字](地址)`。
    /// 别处、代码里、选中的跨着行，和套上去会坏掉别的的，交回 nil：照原样贴文字。`document` 不是 Markdown 的（`.json`、`.txt`）也一样。
    /// - Parameter address: 写进链接里的，已经编过码。
    public static func pasteLink(to address: String, replacing selection: NSRange, in index: ParagraphIndex, of document: String) -> FormatEdit? {
        let text = index.structure
        guard WorkspacePath.isMarkdownFile(document), selection.location >= 0, NSMaxRange(selection) <= text.units.count else { return nil }
        let line = text.lines.zeroBasedLine(atUTF16Offset: selection.location)
        let selected = String(decoding: text.units[selection.location..<NSMaxRange(selection)], as: UTF16.self)
        guard !containsNewline(selected), !index.isCode(at: selection.location) else { return nil }
        let before = String(decoding: text.units[text.lines.lineStarts[line]..<selection.location], as: UTF16.self)

        let replacement: String
        if let place = LinkCompletion.emptyAddress(endingAt: before) {
            let written = place.isMedia ? LinkAddress.forMedia(address, in: document) : address
            replacement = place.syntax == .attribute(quote: "'") ? written.replacingOccurrences(of: "'", with: "%27") : written
        } else {
            // 选中的本来就是地址，是要换掉它
            let words = selected.trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty, !isWebAddress(words), AddressInput(link: words) == nil,
                  canBecomeLinkText(selection, among: text.inlineSpans(around: line)) else { return nil }
            replacement = "[\(selected)](\(address))"
        }
        return FormatEdit(
            replaceRange: selection, replacement: replacement, newSelection: NSRange(location: selection.location + replacement.utf16.count, length: 0)
        )
    }

    // MARK: - 新建与对齐 Markdown 表格

    /// 在指定选区位置插入指定行列数的 GFM 表格（rows 为含表头的总行数，至少 2 行；columns 为列数，至少 1 列）。
    /// 自动补齐前后空行以保证 GFM 正确解析，并将光标放在第 1 个表头单元格内方便直接输入。
    public static func insertTable(
        rows: Int,
        columns: Int,
        in text: String,
        selection: NSRange
    ) -> FormatEdit {
        let cols = min(max(1, columns), 12)
        let totalRows = min(max(2, rows), 30)

        let ns = text as NSString
        let loc = min(max(0, selection.location), ns.length)
        let len = min(max(0, selection.length), ns.length - loc)
        let safeSel = NSRange(location: loc, length: len)

        let prefix: String
        if loc == 0 {
            prefix = ""
        } else {
            let prev = trailingNewlineCount(before: loc, in: ns)
            if prev >= 2 {
                prefix = ""
            } else if prev == 1 {
                prefix = "\n"
            } else {
                prefix = "\n\n"
            }
        }

        let afterLoc = NSMaxRange(safeSel)
        let suffix: String
        if afterLoc >= ns.length {
            suffix = "\n"
        } else {
            let next = leadingNewlineCount(from: afterLoc, in: ns)
            if next >= 2 {
                suffix = ""
            } else if next == 1 {
                suffix = "\n"
            } else {
                suffix = "\n\n"
            }
        }

        let emptyRow = "| " + Array(repeating: "   ", count: cols).joined(separator: " | ") + " |"
        let separatorRow = "| " + Array(repeating: "---", count: cols).joined(separator: " | ") + " |"
        var lines: [String] = [emptyRow, separatorRow]
        for _ in 0..<(totalRows - 1) {
            lines.append(emptyRow)
        }
        let body = lines.joined(separator: "\n")
        let replacement = prefix + body + suffix
        // 光标落到第 1 个表头单元格内部（`| ` 之后）
        let caret = loc + (prefix as NSString).length + 2
        return FormatEdit(
            replaceRange: safeSel,
            replacement: replacement,
            newSelection: NSRange(location: caret, length: 0)
        )
    }

    /// 判断当前光标是否位于合法的 GFM 表格内。
    public static func isCursorInsideTable(in text: String, caretOffset: Int) -> Bool {
        formatTablePreservingCaret(in: text, caretOffset: caretOffset) != nil
    }

    /// 找到光标所在的 GFM 表格范围，按显示宽度对齐，并把光标放回原来的行与列单元格内。
    public static func formatTablePreservingCaret(
        in text: String,
        caretOffset: Int,
        ambiguousIsWide: Bool = false
    ) -> FormatEdit? {
        let ns = text as NSString
        guard ns.length > 0 else { return nil }
        let safeCaret = min(max(0, caretOffset), ns.length)
        // 光标停在文末尾换行之后的全新空行上，不属于上方表格
        if safeCaret == ns.length, ns.length > 0 {
            let lastUnit = ns.character(at: ns.length - 1)
            if lastUnit == 0x0A || lastUnit == 0x0D {
                return nil
            }
        }
        let probeOffset = min(safeCaret, max(0, ns.length - 1))

        var tableRange = ns.lineRange(for: NSRange(location: probeOffset, length: 0))
        func isTableLine(_ r: NSRange) -> Bool {
            ns.substring(with: r).contains("|")
        }
        guard isTableLine(tableRange) else { return nil }

        while tableRange.location > 0 {
            let prev = ns.lineRange(for: NSRange(location: tableRange.location - 1, length: 0))
            guard isTableLine(prev) else { break }
            tableRange = NSUnionRange(prev, tableRange)
        }
        while NSMaxRange(tableRange) < ns.length {
            let next = ns.lineRange(for: NSRange(location: NSMaxRange(tableRange), length: 0))
            guard isTableLine(next) else { break }
            tableRange = NSUnionRange(tableRange, next)
        }

        let originalTable = ns.substring(with: tableRange)
        let lineSeparator = originalTable.unicodeScalars.contains("\r") && originalTable.contains("\r\n") ? "\r\n" : "\n"
        let hasTrailingNewline = originalTable.unicodeScalars.last == "\n" || originalTable.unicodeScalars.last == "\r"
        let originalLines = originalTable.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map(String.init)
            .filter { !$0.isEmpty }

        guard let formattedLines = TableFormatter.format(lines: originalLines, ambiguousIsWide: ambiguousIsWide) else {
            return nil
        }

        // 记录对齐前光标处于第几行、第几列（以未转义 `|` 计数）
        let relCaret = max(0, safeCaret - tableRange.location)
        let beforeCaret = (originalTable as NSString).substring(to: min(relCaret, (originalTable as NSString).length))
        let rowsBefore = beforeCaret.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let targetRowIndex = min(max(0, rowsBefore.count - 1), formattedLines.count - 1)
        let currentLinePrefix = String(rowsBefore.last ?? "")
        let pipeCount = countUnescapedPipes(in: currentLinePrefix)
        let targetCol = max(0, pipeCount - 1)

        let formattedBody = formattedLines.joined(separator: lineSeparator) + (hasTrailingNewline ? lineSeparator : "")

        // 计算对齐后该单元格内容末尾的 UTF-16 偏移
        let sepLen = (lineSeparator as NSString).length
        var lineOffset = 0
        for r in 0..<targetRowIndex {
            lineOffset += (formattedLines[r] as NSString).length + sepLen
        }
        let targetLine = formattedLines[targetRowIndex]
        let cellOffset = utf16OffsetInFormattedCell(line: targetLine, columnIndex: targetCol)
        let finalCaret = tableRange.location + lineOffset + cellOffset

        return FormatEdit(
            replaceRange: tableRange,
            replacement: formattedBody,
            newSelection: NSRange(location: finalCaret, length: 0)
        )
    }

    private static func countUnescapedPipes(in line: String) -> Int {
        var count = 0
        var escaped = false
        for s in line.unicodeScalars {
            if escaped { escaped = false; continue }
            if s == "\\" { escaped = true; continue }
            if s == "|" { count += 1 }
        }
        return count
    }

    private static func utf16OffsetInFormattedCell(line: String, columnIndex: Int) -> Int {
        let ns = line as NSString
        var pipesSeen = 0
        var cellStart: Int?
        var cellEnd: Int?
        var escaped = false
        var offset = 0
        for s in line.unicodeScalars {
            let len = s.utf16.count
            if escaped {
                escaped = false
            } else if s == "\\" {
                escaped = true
            } else if s == "|" {
                if pipesSeen == columnIndex {
                    cellStart = offset + len
                } else if pipesSeen == columnIndex + 1 {
                    cellEnd = offset
                    break
                }
                pipesSeen += 1
            }
            offset += len
        }
        guard let start = cellStart else { return ns.length }
        let end = cellEnd ?? ns.length
        // 跳过单元格左边的单个保护空格，并落在内容之后（去掉右侧填充空格）
        var pos = min(end, start + 1)
        var contentEnd = end
        while contentEnd > pos && ns.character(at: contentEnd - 1) == 0x20 {
            contentEnd -= 1
        }
        pos = max(pos, contentEnd)
        return pos
    }

    private static func trailingNewlineCount(before loc: Int, in ns: NSString) -> Int {
        var count = 0
        var cursor = loc
        while cursor > 0 && count < 2 {
            let ch = ns.character(at: cursor - 1)
            if ch == 0x0A {
                count += 1
                cursor -= 1
                if cursor > 0 && ns.character(at: cursor - 1) == 0x0D {
                    cursor -= 1
                }
            } else if ch == 0x0D {
                count += 1
                cursor -= 1
            } else {
                break
            }
        }
        return count
    }

    private static func leadingNewlineCount(from loc: Int, in ns: NSString) -> Int {
        var count = 0
        var cursor = loc
        while cursor < ns.length && count < 2 {
            let ch = ns.character(at: cursor)
            if ch == 0x0D {
                count += 1
                cursor += 1
                if cursor < ns.length && ns.character(at: cursor) == 0x0A {
                    cursor += 1
                }
            } else if ch == 0x0A {
                count += 1
                cursor += 1
            } else {
                break
            }
        }
        return count
    }
}
