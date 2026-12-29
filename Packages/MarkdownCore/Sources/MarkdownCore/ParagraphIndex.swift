// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 旁路段落结构索引（ADR-002）：
// 严格遵守「文本存储只放纯文本」，不向 NSTextStorage 写自定义属性。
// 每改一次字整篇重新切一遍块（BlockParser），再拿新旧两份逐行对，找出没改到、样子却变了的段落，只有它们要重套。
// 行内的强调、代码、链接用到哪一块才扫哪一块。

import Foundation

/// UTF-16 行起始偏移索引。分行只认 `\n`、`\r\n` 与独立 `\r`，和预览一样；二分查找。
public struct LineIndex: Equatable, Sendable {
    /// 每行起始的 UTF-16 偏移（下标即从 0 数的行号）。
    public private(set) var lineStarts: [Int]

    public var lineCount: Int { lineStarts.count }

    public init(text: String) {
        self.init(utf16Units: text.utf16Units)
    }

    init(lineStarts: [Int]) {
        self.lineStarts = lineStarts
    }

    init(utf16Units units: [UInt16]) {
        var starts: [Int] = [0]
        starts.reserveCapacity(max(16, units.count / 32))
        var i = 0
        while i < units.count {
            let unit = units[i]
            if unit == 0x0A {
                starts.append(i + 1)
                i += 1
            } else if unit == 0x0D {
                if i + 1 < units.count && units[i + 1] == 0x0A {
                    starts.append(i + 2)
                    i += 2
                } else {
                    starts.append(i + 1)
                    i += 1
                }
            } else {
                i += 1
            }
        }
        self.lineStarts = starts
    }

    /// 从 0 数的行号（与 `OutlineScanner` 和预览页 `data-line` 一致）。
    public func zeroBasedLine(atUTF16Offset offset: Int) -> Int {
        guard !lineStarts.isEmpty else { return 0 }
        let clamped = max(0, offset)
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= clamped {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }

    /// 从 1 数的行号（行号栏显示用）。
    public func oneBasedLine(atUTF16Offset offset: Int) -> Int {
        zeroBasedLine(atUTF16Offset: offset) + 1
    }

    /// 给定从 0 数的行号，返回该行起始的 UTF-16 偏移。
    public func utf16Offset(forZeroBasedLine line: Int) -> Int {
        guard !lineStarts.isEmpty else { return 0 }
        let idx = min(max(0, line), lineStarts.count - 1)
        return lineStarts[idx]
    }

    /// 从 `line` 行（从 0 数）往下第一个有字的行，这一行有字就是它自己；往下都是空行时停在最后一行。
    /// `text` 是建这份索引的那篇文字。
    public func firstLineWithText(from line: Int, in text: NSString) -> Int {
        var line = min(max(0, line), max(0, lineCount - 1))
        while line + 1 < lineCount {
            let end = min(lineStarts[line + 1], text.length)
            let range = NSRange(location: min(lineStarts[line], end), length: max(0, end - lineStarts[line]))
            let visible = text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: [], range: range)
            if visible.location != NSNotFound { break }
            line += 1
        }
        return line
    }
}

/// 编辑器的旁路结构索引：每一段是什么样，改字以后哪几段要重套。非 UIKit 纯值类型，可在任何线程构建和单测。
public struct ParagraphIndex: Sendable {
    private(set) var structure: Structure
    /// 改过字、还没重套的段落。组着字时会攒着。
    private var pending: [NSRange] = []

    public var codeBlocks: CodeBlockMap { structure.codeBlocks }
    public var lineIndex: LineIndex { structure.lines }

    public init(text: String = "") {
        structure = Structure(units: text.utf16Units)
    }

    /// 重载整篇文档时调用。
    public mutating func reset(text: String) {
        self = ParagraphIndex(text: text)
    }

    /// 文本存储发生改动后同步更新索引，记下哪几段要重套。
    public mutating func update(after edit: TextEdit, newText: String) {
        var old = structure
        structure = Structure(units: newText.utf16Units)
        guard structure.units.count == old.units.count + edit.changeInLength else {
            // 报来的改动和正文对不上，没法比，全部重套
            pending = [NSRange(location: 0, length: structure.units.count)]
            return
        }
        pending = pending.map {
            let start = edit.mapStart($0.location)
            return NSRange(location: start, length: max(0, edit.mapEnd(NSMaxRange($0)) - start))
        }
        pending += Structure.changedParagraphs(from: &old, to: &structure, by: edit)
    }

    /// 交出要重套的段落，从前到后，互不重叠。没有改到、样子也没变的段落不在里面；改到的那一段系统自己会重新生成，也不在里面。
    public mutating func takeRestyleRanges() -> [NSRange] {
        defer { pending = [] }
        var merged: [NSRange] = []
        for range in pending.sorted(by: { $0.location < $1.location }) where range.length > 0 {
            if let last = merged.last, range.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        // 一截一截地标很慢，截数太多时后面的并成一截。前面的不并：重套没变的段落，看着的正文会挪
        guard let last = merged.last, merged.count > Self.maxRanges else { return merged }
        return Array(merged.prefix(Self.maxRanges - 1)) + [NSUnionRange(merged[Self.maxRanges - 1], last)]
    }

    private static let maxRanges = 64

    /// 插入点停在 `location`，写的是不是代码、公式：代码块、YAML 头里的，和行内的。正好在行内代码两头的不算。
    public func isCode(at location: Int) -> Bool {
        let line = lineIndex.zeroBasedLine(atUTF16Offset: location)
        // 在行末、文末的看前面那个字
        if codeBlocks.isCode(at: location) || location > lineIndex.lineStarts[line] && codeBlocks.isCode(at: location - 1) { return true }
        return structure.inlineSpans(around: line).contains { span in
            switch span.kind {
            case .codeSpan, .mathSpan, .htmlCode: span.wholeRange.location < location && location < NSMaxRange(span.wholeRange)
            default: false
            }
        }
    }

    /// 从 `location` 开始的一段是什么样。`text` 是这一段的字，和正文对不上时当它单独一段。
    public mutating func parsedParagraph(text: String, at location: Int) -> ParsedParagraph {
        let units = text.utf16Units
        guard location >= 0, location + units.count <= structure.units.count,
              structure.units[location..<location + units.count].elementsEqual(units)
        else { return InlineParser.parse(text) }
        return structure.paragraph(NSRange(location: location, length: units.count))
    }
}

// MARK: - 某一刻的结构

extension ParagraphIndex {
    /// 一篇文稿某一刻切成的块，和每一行属于哪一块。
    struct Structure: Sendable {
        let units: [UInt16]
        let document: BlockDocument
        let lines: LineIndex
        let codeBlocks: CodeBlockMap
        private let numbers: NumberedLists
        /// 每一行在第几块里，说的是装着字的那一块，不是外面的引用、列表。空行是 -1。
        private let leaves: [Int]
        /// 除了字以外，决定这一行长什么样的：哪一种块的第几行、离块尾几行、在不在引用里、行首有哪些标记、为了对齐编号往右挪多少。
        /// 两份里这个数相同，字又没有改，样子就相同。
        private let roles: [UInt64]
        /// 扫过的块。字和块都不会变，不用管过期。
        private var scans: [Int: Scan] = [:]
        private var scannedUnits = 0

        init(units: [UInt16]) {
            let document = BlockDocument(units: units, isEditing: true)
            self.units = units
            self.document = document
            lines = LineIndex(lineStarts: document.lineStarts)
            codeBlocks = CodeBlockMap(document, units: units)
            numbers = NumberedLists(document, units: units)
            (leaves, roles) = Self.readLines(of: document, numbers)
        }
    }
}

// MARK: 每一行属于哪一块

extension ParagraphIndex.Structure {
    /// 太长的一段（没有空行的整本小说就是一段）不能每改一个字都从头扫到尾，只看前后几行：跨得更远的强调认不出来。
    static let longBlock = 20_000, reach = 8

    private static func isLong(_ block: Block, in document: BlockDocument) -> Bool {
        guard block.pieces.count > 1, isFlowing(block.kind) else { return false }
        return document.pieces[block.pieces.upperBound - 1].end - document.pieces[block.pieces.lowerBound].start > longBlock
    }

    /// 几行合起来扫的：里面哪一行改了字，别的行都可能跟着变样。
    private static func isFlowing(_ kind: Block.Kind) -> Bool {
        switch kind {
        case .paragraph, .underlinedHeading, .html, .reference: true
        default: false
        }
    }

    private static func readLines(of document: BlockDocument, _ numbers: NumberedLists) -> ([Int], [UInt64]) {
        var leaves = [Int](repeating: -1, count: document.lineStarts.count), roles = [UInt64](repeating: 0, count: document.lineStarts.count)
        for (index, block) in document.blocks.enumerated() {
            let kind: Int, start = block.start, end = block.end
            switch block.kind {
            case .blockquote, .orderedList, .bulletList, .listItem, .footnote: continue
            case .table: kind = 1
            case .tableRow: kind = 2 + block.pieces.count << 8
            case .heading(let level): kind = 3 + level << 8
            case .underlinedHeading(let level): kind = 4 + level << 8
            case .paragraph: kind = isAlertTitle(index, in: document) ? 6 : 5
            case .html: kind = 7
            case .reference: kind = 8
            case .hr: kind = 9
            case .frontMatter: kind = 10
            case .codeBlock: kind = 11
            case .fence(let isClosed): kind = isClosed ? 13 : 12
            case .math(let hasDelimiters): kind = hasDelimiters ? 15 : 14
            }
            var role = mix(UInt64(kind), UInt64(block.quotes))
            if block.kind == .table {
                // 只有表头下面那一行是表格自己的
                (leaves[start + 1], roles[start + 1]) = (index, role)
            } else if isFlowing(block.kind) {
                let isLong = isLong(block, in: document), limit = isLong ? reach + 1 : Int.max
                if isLong { role = mix(role, 1) }
                for line in start..<end {
                    leaves[line] = index
                    roles[line] = mix(mix(role, UInt64(min(line - start, limit))), UInt64(min(end - line, limit)))
                }
            } else {
                for line in start..<end {
                    leaves[line] = index
                    roles[line] = mix(role, (line == start ? 1 : 0) + (line == end - 1 ? 2 : 0))
                }
            }
        }
        for marker in document.markers {
            let line = marker.line, start = document.lineStarts[line]
            let kind: UInt64 = switch marker.kind { case .quote: 1; case .list: 2; case .footnote: 3 }
            roles[line] = mix(mix(roles[line], kind), UInt64(marker.start - start) << 32 | UInt64(marker.end - start))
        }
        for line in roles.indices {
            let gaps = numbers.role(on: line)
            if gaps != 0 { roles[line] = mix(roles[line], gaps) }
        }
        return (leaves, roles)
    }

    static func mix(_ hash: UInt64, _ value: UInt64) -> UInt64 {
        let product = (hash ^ value &+ 0x9E37_79B9_7F4A_7C15) &* 0xFF51_AFD7_ED55_8CCD
        return product ^ product >> 32
    }

    /// 是不是最外层引用里的头一段。提示块的标题 `[!NOTE]` 只能写在这里，GitHub 不认套在列表里的。
    private static func isAlertTitle(_ index: Int, in document: BlockDocument) -> Bool {
        index > 0 && document.blocks[index - 1].kind == .blockquote && document.blocks[index - 1].level == 0
    }
}

// MARK: 一段是什么样

extension ParagraphIndex.Structure {
    /// `range` 是文本视图的一段，按 LF、CR、CRLF 和 U+2029 分：一般就是一行，行里有 U+2029 时是半行。
    mutating func paragraph(_ range: NSRange) -> ParsedParagraph {
        frame(of: range, spans: spans(in: range))
    }

    /// 除了行内的强调、代码、链接。
    private func frame(of range: NSRange, spans: [InlineSpan] = []) -> ParsedParagraph {
        let line = lines.zeroBasedLine(atUTF16Offset: range.location), limit = NSMaxRange(range)
        /// 换成从这一段开头数的，不在这一段里的部分去掉。
        func local(_ start: Int, _ end: Int) -> NSRange? {
            let start = max(start, range.location), end = min(end, limit)
            return start < end ? NSRange(location: start - range.location, length: end - start) : nil
        }
        let markers = document.markers(on: line), quotes = markers.filter { $0.kind == .quote }
        // 这一行的字，去掉行首的标记和空白、行尾的换行
        let end = document.lines[line].eMark, start = skipBlanks(from: markers.last?.end ?? lines.lineStarts[line], to: end)
        let block = leaves[line] >= 0 ? document.blocks[leaves[line]] : nil

        var kind = block.flatMap { block in
            blockKind(of: block, line: line, words: start..<end, whole: (markers.isEmpty ? lines.lineStarts[line] : start)..<lineEnd(line), local: local)
        }
        // 写在编号后面的标题、代码，编号也要和别的项对齐
        var contentStart = kind == nil ? nil : markers.last { (0x30...0x39).contains(units[$0.start]) }?.content
        if kind == nil, let marker = markers.last(where: { $0.kind == .list }), let markerRange = local(marker.start, marker.end) {
            let box = block?.kind == .paragraph && line == block?.start ? Self.checkbox(in: units, from: start, to: end) : nil
            contentStart = box.map { skipBlanks(from: $0.end, to: end) } ?? start
            kind = .listItem(markerRange: markerRange, checkboxRange: box.flatMap { local($0.start, $0.end) }, isChecked: box?.isChecked)
        } else if kind == nil, let first = quotes.first, let last = quotes.last, let markerRange = local(first.start, last.end) {
            let isTitle = block?.kind == .paragraph && line == block?.start && Self.isAlertTitle(leaves[line], in: document)
            let alert = isTitle ? alertTitle(from: start, to: end) : nil
            kind = .blockquote(
                level: quotes.count, markerRange: markerRange, alert: alert?.kind, alertMarkerRange: alert.flatMap { local($0.start, $0.end) }
            )
        }
        return ParsedParagraph(
            utf16Length: range.length,
            blockKind: kind ?? .paragraph,
            spans: spans,
            listContentStartUTF16: contentStart.map { max(0, $0 - range.location) },
            containerMarkers: markers.filter { $0.kind != .footnote }.compactMap { marker in
                local(marker.start, marker.end).map { ContainerMarker(kind: marker.kind == .quote ? .quote : .list, range: $0) }
            },
            isQuoted: !quotes.isEmpty || (block?.quotes ?? 0) > 0,
            numberGaps: numbers.gaps(on: line)
        )
    }

    /// 标题、代码、分隔线照它们自己算；段落这些没有自己的样子，看行首的标记，交回 nil。
    /// `words` 是这一行的字，`whole` 是整行：没有行首标记时连缩进、换行都算。
    private func blockKind(of block: Block, line: Int, words: Range<Int>, whole: Range<Int>, local: (Int, Int) -> NSRange?) -> ParagraphBlockKind? {
        let none = NSRange(location: 0, length: 0), pieces = document.pieces[block.pieces]
        switch block.kind {
        case .heading(let level):
            let closing = skipBlanks(from: pieces.last?.end ?? words.upperBound, to: words.upperBound)
            let closingEnd = units[closing..<words.upperBound].firstIndex { $0 != 0x23 } ?? words.upperBound
            return .heading(
                level: level, markerRange: local(words.lowerBound, words.lowerBound + level) ?? none, closingMarkerRange: local(closing, closingEnd)
            )
        case .underlinedHeading(let level):
            return line == block.end - 1 ? .setextUnderline(level: level) : .heading(level: level, markerRange: none, closingMarkerRange: nil)
        case .hr:
            return .thematicBreak
        case .codeBlock, .math(hasDelimiters: false):
            return .codeBlock(markerRanges: [])
        case .math(hasDelimiters: true):
            guard let opening = pieces.first?.start, let closing = pieces.last?.end else { return .codeBlock(markerRanges: []) }
            return .codeBlock(markerRanges: [local(opening - 2, opening), local(closing, closing + 2)].compactMap { $0 })
        case .fence, .frontMatter:
            let isMarker = line == block.start || line == block.end - 1 && block.kind != .fence(isClosed: false)
            return .codeBlock(markerRanges: isMarker ? [local(whole.lowerBound, whole.upperBound)].compactMap { $0 } : [])
        default:
            return nil
        }
    }

    /// 第 `line` 行到哪儿为止，连同换行。
    private func lineEnd(_ line: Int) -> Int { line + 1 < lines.lineCount ? lines.lineStarts[line + 1] : units.count }

    private func skipBlanks(from start: Int, to end: Int) -> Int {
        var offset = start
        while offset < end, units[offset] == 0x20 || units[offset] == 0x09 { offset += 1 }
        return offset
    }

    /// `[ ]`、`[x]`，后面是空白或行尾。
    static func checkbox(in units: [UInt16], from start: Int, to end: Int) -> (start: Int, end: Int, isChecked: Bool)? {
        guard start + 3 <= end, units[start] == 0x5B, units[start + 2] == 0x5D, start + 3 == end || units[start + 3] == 0x20 || units[start + 3] == 0x09
        else { return nil }
        switch units[start + 1] {
        case 0x20: return (start, start + 3, false)
        case 0x78, 0x58: return (start, start + 3, true)
        default: return nil
        }
    }

    /// 整行只有 `[!NOTE]` 这样一个标题。
    private func alertTitle(from start: Int, to end: Int) -> (kind: GitHubAlertKind, start: Int, end: Int)? {
        guard start + 3 < end, units[start] == 0x5B, units[start + 1] == 0x21,
              let close = units[start..<end].firstIndex(of: 0x5D), skipBlanks(from: close + 1, to: end) == end,
              let kind = GitHubAlertKind(rawValue: String(decoding: units[start + 2..<close], as: UTF16.self).uppercased())
        else { return nil }
        return (kind, start, close + 1)
    }
}

// MARK: 行内

extension ParagraphIndex.Structure {
    struct Scan: Sendable {
        /// 坐标是原文的，按开头排。
        var spans: [InlineSpan] = []
        /// 到这一个为止最远到哪儿。跨行的强调很长，不能只看开头找。
        var furthest: [Int] = []
    }

    /// 这一段里的强调、代码、链接，坐标从这一段的开头数。跨了几行的只留落在这一段里的那一截。
    private mutating func spans(in range: NSRange) -> [InlineSpan] {
        guard range.length > 0 else { return [] }
        let first = lines.zeroBasedLine(atUTF16Offset: range.location), last = lines.zeroBasedLine(atUTF16Offset: NSMaxRange(range) - 1)
        guard first == last else {
            // 问的是好几行（拿一段字单独解析），一块一块地接起来
            return (first...last).filter { $0 == first || leaves[$0] != leaves[$0 - 1] }.flatMap { spans(ofBlockAt: $0, in: range, isWhole: true) }
        }
        return spans(ofBlockAt: first, in: range, isWhole: false)
    }

    private mutating func spans(ofBlockAt line: Int, in range: NSRange, isWhole: Bool) -> [InlineSpan] {
        guard leaves[line] >= 0 else { return [] }
        let index = leaves[line], block = document.blocks[index], scan = scan(index, around: line)
        guard !scan.spans.isEmpty else { return [] }
        // 跨行的强调不把行首的 `>`、缩进算进来，行尾的换行算
        var lower = range.location, upper = NSMaxRange(range)
        if !isWhole, block.end - block.start > 1, line - block.start < block.pieces.count {
            let piece = document.pieces[block.pieces.lowerBound + line - block.start]
            lower = max(lower, skipBlanks(from: piece.start, to: piece.end))
            if line - block.start == block.pieces.count - 1 { upper = min(upper, piece.end) }
        }
        var found: [InlineSpan] = [], next = scan.furthest.partitioningIndex { $0 > lower }
        while next < scan.spans.count, scan.spans[next].wholeRange.location < upper {
            let span = scan.spans[next]
            next += 1
            let start = max(span.wholeRange.location, lower), end = min(NSMaxRange(span.wholeRange), upper)
            guard start < end else { continue }
            func clip(_ part: NSRange, orAt fallback: Int) -> NSRange {
                let partStart = max(part.location, start), partEnd = min(NSMaxRange(part), end)
                return partStart < partEnd ? NSRange(location: partStart - range.location, length: partEnd - partStart) : NSRange(location: fallback, length: 0)
            }
            let open = clip(span.openMarkerRange, orAt: start - range.location)
            found.append(InlineSpan(
                kind: span.kind,
                wholeRange: NSRange(location: start - range.location, length: end - start),
                openMarkerRange: open,
                contentRange: clip(span.contentRange, orAt: NSMaxRange(open)),
                closeMarkerRange: clip(span.closeMarkerRange, orAt: end - range.location)
            ))
        }
        return found
    }

    private mutating func scan(_ index: Int, around line: Int) -> Scan {
        let block = document.blocks[index], isLong = Self.isLong(block, in: document)
        // 太长的一段，每一行看到的都不一样，各记各的
        let key = isLong ? -1 - line : index
        if let scan = scans[key] { return scan }
        // 一路滚下来不改字，看过的都会留着
        if scans.count >= 1000 { scans.removeAll(keepingCapacity: true) }
        let pieces = document.pieces[pieces(around: line)]
        guard let spans = Self.inlineSpans(block.kind, pieces, in: units, isExcerpt: isLong) else { return Scan() }
        var scan = Scan(spans: spans)
        var furthest = 0
        scan.furthest = scan.spans.map { furthest = max(furthest, NSMaxRange($0.wholeRange)); return furthest }
        for piece in pieces { scannedUnits += piece.end - piece.start + 1 }
        scans[key] = scan
        return scan
    }

    /// 和 `line` 行同在一块、要合起来扫的那几截字。太长的一段只有前后几行。
    func pieces(around line: Int) -> Range<Int> {
        let block = document.blocks[leaves[line]]
        guard Self.isLong(block, in: document) else { return block.pieces }
        let own = min(block.pieces.lowerBound + line - block.start, block.pieces.upperBound - 1)
        return max(block.pieces.lowerBound, own - Self.reach)..<min(block.pieces.upperBound, own + Self.reach + 1)
    }

    /// `line` 行所在的那一块里的强调、代码、链接，坐标是原文的，跨行的不切开。
    func inlineSpans(around line: Int, rule: PunctuationRule = .spec029) -> [InlineSpan] {
        guard leaves[line] >= 0 else { return [] }
        return Self.inlineSpans(document.blocks[leaves[line]].kind, document.pieces[pieces(around: line)], in: units, rule: rule, isExcerpt: isExcerpt(around: line)) ?? []
    }

    /// `line` 行所在的那一块太长，`pieces(around:)` 只是其中几行。
    func isExcerpt(around line: Int) -> Bool { Self.isLong(document.blocks[leaves[line]], in: document) }

    /// 这几截字里的强调、代码、链接。表格一格一格地扫，别的合起来扫。代码、分隔线这些里面没有行内写法的，交回 nil。
    /// `isExcerpt` 是说块太长，这只是其中几行。
    static func inlineSpans(
        _ kind: Block.Kind, _ pieces: ArraySlice<Piece>, in units: [UInt16], rule: PunctuationRule = .spec029, isExcerpt: Bool = false
    ) -> [InlineSpan]? {
        switch kind {
        case .paragraph, .heading, .underlinedHeading: InlineParser.spans(in: units, pieces: pieces, rule: rule, isExcerpt: isExcerpt)
        case .tableRow: pieces.flatMap { InlineParser.spans(in: units, pieces: CollectionOfOne($0), syntax: .tableCell, rule: rule) }
        case .html: InlineParser.spans(in: units, pieces: pieces, syntax: .html, rule: rule)
        case .reference: InlineParser.spans(in: units, pieces: pieces, syntax: .addresses, rule: rule)
        default: nil
        }
    }
}

// MARK: 格式栏要改的是哪些字

extension ParagraphIndex.Structure {
    /// 选中的一截字，和它在哪一行、是哪种块。
    typealias Words = (range: Range<Int>, line: Int, kind: Block.Kind)

    /// 全文。
    var string: NSString { String(decoding: units, as: UTF16.self) as NSString }

    /// 选中的是哪几行。末尾只带上了换行的，下一行不算。
    func lines(in selection: NSRange) -> ClosedRange<Int> {
        let first = lines.zeroBasedLine(atUTF16Offset: selection.location)
        return first...max(first, lines.zeroBasedLine(atUTF16Offset: NSMaxRange(selection) - 1))
    }

    /// 这一行的字在哪一块里，空行没有。
    func block(on line: Int) -> Block? { leaves[line] >= 0 ? document.blocks[leaves[line]] : nil }

    /// 这几行（从前到后）各在最外层的哪一块里，按块分好。列表一项算一块：单拿出来解析，切出来的块还是一样。
    /// 太长的一段本来就只看前后几行，几十行算一块。
    func excerpts(around lines: [Int]) -> [(lines: Range<Int>, members: [Int])] {
        let tops = document.blocks.filter { $0.level == 0 && !$0.kind.isList || $0.level == 1 && $0.kind == .listItem }.flatMap { block in
            guard block.kind == .paragraph, Self.isLong(block, in: document) else { return [block.start..<block.end] }
            return stride(from: block.start, to: block.end, by: 4 * Self.reach).map { $0..<min(block.end, $0 + 4 * Self.reach) }
        }
        var found: [(lines: Range<Int>, members: [Int])] = [], next = 0
        for (index, line) in lines.enumerated() {
            while next < tops.count, tops[next].upperBound <= line { next += 1 }
            guard next < tops.count, tops[next].contains(line) else { continue }
            if found.last?.lines == tops[next] { found[found.count - 1].members.append(index) } else { found.append((tops[next], [index])) }
        }
        return found
    }

    /// `offset` 所在的那一行是段落、`#` 标题，或者只写了标记的列表项、引用：换得了行首的标记。代码、表格、分隔线这些换不了。
    func isPlain(at offset: Int) -> Bool {
        let line = lines.zeroBasedLine(atUTF16Offset: offset)
        guard leaves[line] >= 0 else { return !document.markers(on: line).isEmpty }
        switch document.blocks[leaves[line]].kind {
        case .paragraph, .heading: return true
        default: return false
        }
    }

    /// 选中的里面真正是字的那几截，一行一截，表格一格一截。两头的空白，行首的 `>`、`-`、`#`、`[ ]`，表格的竖线都不算，
    /// 代码、提示块的标题也不算。
    func words(in selection: NSRange) -> [Words] {
        let start = min(max(0, selection.location), units.count), end = min(max(start, NSMaxRange(selection)), units.count)
        guard start < end else { return [] }
        var found: [Words] = []
        for line in lines.zeroBasedLine(atUTF16Offset: start)...lines.zeroBasedLine(atUTF16Offset: end - 1) where leaves[line] >= 0 {
            let block = document.blocks[leaves[line]], own = block.pieces.lowerBound + line - block.start
            let pieces: ArraySlice<Piece> = switch block.kind {
            case .tableRow: document.pieces[block.pieces]
            case .paragraph, .heading, .underlinedHeading, .html, .reference: block.pieces.contains(own) ? document.pieces[own...own] : []
            default: []
            }
            guard !pieces.isEmpty else { continue }
            let lineStart = lines.lineStarts[line], frame = frame(of: NSRange(location: lineStart, length: lineEnd(line) - lineStart))
            if case .blockquote(_, _, .some, _) = frame.blockKind { continue }
            for piece in pieces {
                var lower = max(start, piece.start, lineStart + (frame.listContentStartUTF16 ?? 0)), upper = min(end, piece.end)
                while lower < upper, isBlank(lower) { lower += 1 }
                while lower < upper, isBlank(upper - 1) { upper -= 1 }
                if lower < upper { found.append((lower..<upper, line, block.kind)) }
            }
        }
        return found
    }

    private func isBlank(_ offset: Int) -> Bool { Unicode.Scalar(units[offset])?.properties.isWhitespace == true }
}

// MARK: 改字以后哪几段变了样

extension ParagraphIndex.Structure {
    /// 没有改到、样子却和原来不一样的段落，从前到后。改到的那一段，文本视图自己会重新生成。
    ///
    /// 要比的只有两种行：身份（`roles`）变了的；和改到的行同在一段里、合起来扫的。逐段比过样子才算，不凭身份变了就算：
    /// 上面的段落要是没变也重套，看着的正文会挪。
    static func changedParagraphs(from old: inout Self, to new: inout Self, by edit: TextEdit) -> [NSRange] {
        let shift = new.lines.lineCount - old.lines.lineCount
        // 改到的那几行，两头都算
        let top = min(old.lines.zeroBasedLine(atUTF16Offset: edit.range.location), new.lines.zeroBasedLine(atUTF16Offset: edit.range.location))
        let bottom = new.lines.zeroBasedLine(atUTF16Offset: NSMaxRange(edit.range))

        // 和改到的行同在一段里的。原来同在一段、现在不在了的，离块尾的远近变了，身份就不一样
        var nearby = top...bottom
        for line in [top, bottom] where new.leaves[line] >= 0 {
            let block = new.document.blocks[new.leaves[line]], isLong = isLong(block, in: new.document)
            guard isFlowing(block.kind) else { continue }
            let first = isLong ? max(block.start, line - reach) : block.start, last = isLong ? min(block.end - 1, line + reach) : block.end - 1
            nearby = min(nearby.lowerBound, first)...max(nearby.upperBound, last)
        }

        var changed: [NSRange] = []
        let budget = old.scannedUnits + new.scannedUnits + 500_000
        func check(_ line: Int) {
            for paragraph in new.textParagraphs(in: line) {
                let isAbove = NSMaxRange(paragraph) <= edit.range.location, isBelow = paragraph.location >= NSMaxRange(edit.range)
                guard isAbove || isBelow else { continue }
                let before = NSRange(location: paragraph.location - (isAbove ? 0 : edit.changeInLength), length: paragraph.length)
                // 原来不是这样一段：接上了、拆开了，文本视图也会重新生成
                guard old.isTextParagraph(before) else { continue }
                if old.scannedUnits + new.scannedUnits > budget || old.frame(of: before) != new.frame(of: paragraph)
                    || old.spans(in: before) != new.spans(in: paragraph) {
                    changed.append(paragraph)
                }
            }
        }
        // 上面的先比。一下子变了很多时（百万字开头敲了 `<!--`），扫的字数超过预算，剩下的不比了，都算变了
        for line in 0..<top where nearby.contains(line) || old.roles[line] != new.roles[line] { check(line) }
        for line in top...bottom { check(line) }
        for line in bottom + 1..<max(bottom + 1, new.lines.lineCount) where nearby.contains(line) || old.roles[line - shift] != new.roles[line] { check(line) }
        return changed
    }

    /// 这一行里文本视图的各段。只有行里有 U+2029 时才不止一段。
    private func textParagraphs(in line: Int) -> [NSRange] {
        var start = lines.lineStarts[line], found: [NSRange] = []
        let end = lineEnd(line)
        while start < end {
            let next = units[start..<end].firstIndex(of: 0x2029).map { $0 + 1 } ?? end
            found.append(NSRange(location: start, length: next - start))
            start = next
        }
        return found
    }

    /// 正好是文本视图的一段。
    private func isTextParagraph(_ range: NSRange) -> Bool {
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= units.count else { return false }
        return textParagraphs(in: lines.zeroBasedLine(atUTF16Offset: range.location)).contains(range)
    }
}

private extension Array {
    /// 前面的都不满足、从这里起都满足 `belongsAfter`，二分查找。
    func partitioningIndex(where belongsAfter: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if belongsAfter(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
