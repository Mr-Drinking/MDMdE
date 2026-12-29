// SPDX-License-Identifier: GPL-3.0-only AND MIT
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
//
// 一篇文稿怎么切成块：标题、段落、列表、引用、代码、表格、公式……。编辑区的上色、大纲、拷贝成富文本、判断「是不是代码」都读这一份结果，
// 和预览认得一样（ADR-002）。由 markdown-it 逐条移植成 Swift：
//   · npm 包 markdown-it 15.0.3 的 rules_block（state_block、table、code、fence、blockquote、hr、list、reference、html_block、heading、
//     lheading、paragraph）、parser_block，和它们用到的 parse_link_destination、parse_link_title、validateLink、html_re；
//   · markdown-it-footnote 4.0.0 的 footnote_def；
//   · 公式（mathBlock）、YAML 头（frontMatter）是预览自己的规则，照 Web/Preview/src/markdown.mjs，改一边就改另一边。
// 函数、变量的名字和先后照着原来的写，升级时好逐行对。写法不一样的：只看码元，不建字符串；坐标是原文的 UTF-16 偏移，不先把 CRLF 换成 LF、
// NUL 换成 U+FFFD（所以 NUL 不算控制字符）。结果会不一样的有一处，真实文稿很难碰到（docs/known-issues.md）：
// HTML 标签里没加引号的属性值夹着全角空格时，不退回去重认。
// 和预览比对的是 BlockParityTests：拿仓库里的文稿、随机拼的文稿，跑预览的 links.js 逐块对。
//
// 以下是 markdown-it 的版权声明与许可证（MIT），markdown-it-footnote 的文字和它一样，只有年份不同
// （Copyright (c) 2014-2015 Vitaly Puzrin, Alex Kocharin.）。移植的部分照它们分发；App 内声明见 LegalInfoView.swift：
//
// Copyright (c) 2014 Vitaly Puzrin, Alex Kocharin.
//
// Permission is hereby granted, free of charge, to any person
// obtaining a copy of this software and associated documentation
// files (the "Software"), to deal in the Software without
// restriction, including without limitation the rights to use,
// copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the
// Software is furnished to do so, subject to the following
// conditions:
//
// The above copyright notice and this permission notice shall be
// included in all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
// EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES
// OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
// NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
// HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
// WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
// FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
// OTHER DEALINGS IN THE SOFTWARE.

import Foundation

struct Block: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// 装着别的块的。
        case blockquote, bulletList, listItem, footnote
        /// 从几开始编号。
        case orderedList(start: Int)
        /// 表格，里面一行一个 `tableRow`；表头下面那一行 `| --- |` 只属于表格自己。
        case table, tableRow
        case heading(Int)
        /// 下划线式标题，末一行是 `===`、`---`。
        case underlinedHeading(Int)
        case paragraph, html, reference, hr
        case frontMatter, codeBlock
        /// 代码围栏。没闭合的，末一行还是代码。
        case fence(isClosed: Bool)
        /// 独占几行的公式。`$$`、`\[` 两头有标记，不带 `$` 的 `\begin{…}` 没有。
        case math(hasDelimiters: Bool)

        /// 是几级标题，不是标题就没有。
        var headingLevel: Int? {
            switch self {
            case .heading(let level), .underlinedHeading(let level): level
            default: nil
            }
        }
    }
    var kind: Kind
    /// 套了几层，最外面是 0。块按先外后里、从上到下排，后面层数更大的都在它里面。
    var level: Int
    /// 在几层引用里，不算它自己。
    var quotes: Int
    /// 从 0 数的行，不含末行。
    var start, end: Int
    /// 它的字在 `BlockDocument.pieces` 里的哪几截：表格的一行每格一截，别的每行一截，不含井号、围栏、`$$` 这些标记。
    var pieces: Range<Int>
}

/// 一行里去掉引用、列表前缀以后剩下的，也就是交给行内解析的那些字。
struct Piece: Equatable, Sendable {
    var start, end: Int
    /// Tab 只用掉一半时，前面要补几个空格。
    var padding = 0
}

/// 一行开头的 `>`、`-`、`1.`、`[^1]:`。
struct BlockMarker: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case quote, list, footnote }
    var kind: Kind
    var line: Int
    var start, end: Int
    /// 列表项的正文从哪儿开始。后面空了五格以上的是缩进代码，没写字的说不准会空几格，都只算空一格：写到行尾时，这个位置在行尾后面一格。
    /// 别的标记和 `end` 一样。
    var content: Int
    /// 同一行里它左边的那一个，在 `BlockDocument.markers` 里第几个；没有是 -1。
    fileprivate var previous: Int
}

struct BlockDocument: Sendable {
    /// 一行。末尾没有换行、只有空白的那一行不算，和 markdown-it 一样；多出来的最后一个是占位的。
    struct Line: Sendable {
        /// 行首、行尾（不含换行）、行首有几个空白、空白占几列。解析的时候会临时改成去掉前缀以后的，完了都还原。
        fileprivate(set) var bMark, eMark, tShift, sCount: Int
        fileprivate var bsCount = 0
        /// 这一行最右边的标记，在 `markers` 里第几个；没有是 -1。
        fileprivate var marker = -1
    }

    private(set) var blocks: [Block] = []
    private(set) var pieces: [Piece] = []
    private(set) var markers: [BlockMarker] = []
    private(set) var lines: ContiguousArray<Line> = []
    /// 每一行从哪儿开始。文末换行后面的空行也算一行。
    private(set) var lineStarts: [Int] = []

    /// `isEditing`：正在写的文稿放宽一条，和 VS Code 的编辑状态一样：刚开出来、还没写字的列表项也算列表项。照标准它接在一段字下面时
    /// 不算，`- ` 还会把上面那一段变成标题。预览、大纲不放宽。
    init(units: [UInt16], isEditing: Bool = false) {
        units.withUnsafeBufferPointer { src in
            splitLines(src)
            lines.withUnsafeMutableBufferPointer { lines in
                var state = StateBlock(src: src, lines: lines.baseAddress!, lineMax: lines.count - 1, isEditing: isEditing)
                state.tokenize(0, state.lineMax)
                (blocks, pieces, markers) = (state.blocks, state.pieces, state.markers)
            }
        }
    }

    private mutating func splitLines(_ src: UnsafeBufferPointer<UInt16>) {
        let len = src.count, guess = len / 24 + 16
        lines.reserveCapacity(guess)
        lineStarts.reserveCapacity(guess)
        var start = 0
        while start < len {
            var pos = start, offset = 0
            while pos < len, isSpace(src[pos]) { offset += src[pos] == 9 ? 4 - offset % 4 : 1; pos += 1 }
            lineStarts.append(start)
            // 原来的写法不收「只有空白、又没有换行」的最后一行
            if pos == len { start = len + 1; break }
            let indent = pos - start
            while pos < len, !isNewline(src[pos]) { pos += 1 }
            lines.append(Line(bMark: start, eMark: pos, tShift: indent, sCount: offset))
            start = pos + (pos + 1 < len && src[pos] == 13 && src[pos + 1] == 10 ? 2 : 1)
        }
        if start <= len { lineStarts.append(start) }
        lines.append(Line(bMark: len, eMark: len, tShift: 0, sCount: 0))
    }

    /// 这一行没有字，只有空白的也算。
    func isBlank(_ line: Int) -> Bool { lines[line].bMark + lines[line].tShift >= lines[line].eMark }

    /// 这一行到哪儿为止，不含换行。文末只有空白的那一行没有记在 `lines` 里，到 `count` 为止。
    func lineEnd(_ line: Int, _ count: Int) -> Int { line < lines.count - 1 ? lines[line].eMark : count }

    /// 整行都是空白，行首连 `>` 都没有。
    func isBlankLine(_ line: Int) -> Bool { line >= lines.count - 1 || isBlank(line) }

    /// 这一行开头的标记，从左到右。
    func markers(on line: Int) -> [BlockMarker] {
        guard line < lines.count, lines[line].marker >= 0 else { return [] }
        var found: [BlockMarker] = [], index = lines[line].marker
        while index >= 0 {
            found.append(markers[index])
            index = markers[index].previous
        }
        return found.reversed()
    }
}

@inline(__always) private func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 }
@inline(__always) private func isNewline(_ c: UInt16) -> Bool { c == 10 || c == 13 }
@inline(__always) private func isLetter(_ c: UInt16) -> Bool { (c | 32) >= 97 && (c | 32) <= 122 }
@inline(__always) private func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
/// JavaScript 的 `\s`、`trim()`。
private func isJSSpace(_ c: UInt16) -> Bool { Unicode.Scalar(c).map(MathRules.isTrimmed) ?? false }

/// 用结构体，不用类：类的属性每读写一次都要查一遍独占访问，108 万字多花 1 毫秒。
private struct StateBlock {
    enum Parent { case root, table, blockquote, list, reference, paragraph, footnote }
    enum Terminators { case paragraph, blockquote, list }

    let src: UnsafeBufferPointer<UInt16>
    let lines: UnsafeMutablePointer<BlockDocument.Line>
    var lineMax: Int
    let isEditing: Bool
    var blkIndent = 0, line = 0, listIndent = -1, level = 0, quotes = 0
    var parentType = Parent.root
    var blocks: [Block] = [], pieces: [Piece] = [], markers: [BlockMarker] = []

    /// 从 `from` 起往下找过收尾，到 `to` 为止没有能用的：这几行里同样的开头不用再各自找到底，不然许多个不收尾的凑在一起会慢得没有头。
    struct FailedMath { var from, to, indent, end: Int }
    var failedDollars: FailedMath?, failedBracket: FailedMath?, failedEnvironments: [String: FailedMath] = [:]
    /// 上面没算成的 `$$`，它在行首的收尾。
    var mathClosers: Set<Int> = []

    init(src: UnsafeBufferPointer<UInt16>, lines: UnsafeMutablePointer<BlockDocument.Line>, lineMax: Int, isEditing: Bool) {
        (self.src, self.lines, self.lineMax, self.isEditing) = (src, lines, lineMax, isEditing)
        blocks.reserveCapacity(lineMax + 8)
        pieces.reserveCapacity(lineMax + 8)
    }

    // MARK: - 取字

    @inline(__always) func char(_ pos: Int) -> UInt16 { pos < src.count ? src[pos] : 0 }
    @inline(__always) func first(_ line: Int) -> Int { lines[line].bMark + lines[line].tShift }
    @inline(__always) func isEmpty(_ line: Int) -> Bool { first(line) >= lines[line].eMark }
    @inline(__always) func isCode(_ line: Int) -> Bool { lines[line].sCount - blkIndent >= 4 }

    func skipSpaces(_ pos: Int) -> Int {
        var pos = pos
        while pos < src.count, isSpace(src[pos]) { pos += 1 }
        return pos
    }

    func skipChars(_ pos: Int, _ code: UInt16) -> Int {
        var pos = pos
        while pos < src.count, src[pos] == code { pos += 1 }
        return pos
    }

    func trimmed(_ start: Int, _ end: Int, _ isTrimmed: (UInt16) -> Bool) -> (Int, Int) {
        var (start, end) = (start, end)
        while start < end, isTrimmed(src[start]) { start += 1 }
        while end > start, isTrimmed(src[end - 1]) { end -= 1 }
        return (start, end)
    }

    func hasPrefix(_ text: StaticString, at pos: Int, limit: Int, ignoringCase: Bool = false) -> Bool {
        guard pos + text.utf8CodeUnitCount <= limit else { return false }
        return text.withUTF8Buffer { bytes in
            bytes.indices.allSatisfy { i in
                let c = src[pos + i]
                return c == UInt16(bytes[i]) || ignoringCase && isLetter(c) && c | 32 == UInt16(bytes[i])
            }
        }
    }

    func contains(_ text: StaticString, from: Int, to: Int, ignoringCase: Bool = false) -> Bool {
        var pos = from
        while pos < to { if hasPrefix(text, at: pos, limit: to, ignoringCase: ignoringCase) { return true }; pos += 1 }
        return false
    }

    /// 原来的 `getLines`，一行一截。
    mutating func addLines(_ begin: Int, _ end: Int, _ indent: Int) {
        guard begin < end else { return }
        for line in begin..<end {
            let info = lines[line]
            var lineIndent = 0, first = info.bMark
            while first < info.eMark, lineIndent < indent {
                let ch = src[first]
                if isSpace(ch) {
                    lineIndent += ch == 9 ? 4 - (lineIndent + info.bsCount) % 4 : 1
                } else if first - info.bMark < info.tShift {
                    lineIndent += 1
                } else { break }
                first += 1
            }
            pieces.append(Piece(start: first, end: info.eMark, padding: max(0, lineIndent - indent)))
        }
    }

    /// 段落、标题：头一行去掉前面的空白，末一行去掉后面的（`asciiTrim`）。
    mutating func addTrimmedLines(_ begin: Int, _ end: Int) {
        let from = pieces.count
        addLines(begin, end, blkIndent)
        guard pieces.count > from else { return }
        pieces[from].start = trimmed(pieces[from].start, pieces[from].end, isSpace).0
        pieces[from].padding = 0
        let last = pieces.count - 1
        pieces[last].end = trimmed(pieces[last].start, pieces[last].end, isSpace).1
    }

    @discardableResult
    mutating func add(_ kind: Block.Kind, _ start: Int, _ end: Int, pieces from: Int? = nil) -> Int {
        blocks.append(Block(kind: kind, level: level, quotes: quotes, start: start, end: end, pieces: (from ?? pieces.count)..<pieces.count))
        return blocks.count - 1
    }

    mutating func addMarker(_ kind: BlockMarker.Kind, _ line: Int, _ start: Int, _ end: Int, content: Int? = nil) {
        markers.append(BlockMarker(kind: kind, line: line, start: start, end: end, content: content ?? end, previous: lines[line].marker))
        lines[line].marker = markers.count - 1
    }

    // MARK: - 主循环

    mutating func tokenize(_ startLine: Int, _ endLine: Int) {
        var line = startLine
        while line < endLine {
            while line < lineMax, isEmpty(line) { line += 1 }
            self.line = line
            if line >= endLine || lines[line].sCount < blkIndent { break }
            if level >= 100 { self.line = endLine; break }
            _ = frontMatter(line, endLine) || table(line, endLine, false) || code(line, endLine) || fence(line, endLine, false)
                || blockquote(line, endLine, false) || mathBlock(line, endLine, false) || hr(line, false) || list(line, endLine, false)
                || footnote(line, endLine, false) || reference(line) || html(line, endLine, false) || heading(line, false)
                || lheading(line, endLine) || paragraph(line, endLine)
            line = self.line
            if line < endLine, isEmpty(line) { line += 1; self.line = line }
        }
    }

    /// 有没有别的块从这一行开始，把正在读的打断。先后照原来的规则表。
    mutating func terminates(_ set: Terminators, _ line: Int, _ endLine: Int) -> Bool {
        if set == .paragraph, table(line, endLine, true) { return true }
        if fence(line, endLine, true) || blockquote(line, endLine, true) || mathBlock(line, endLine, true) || hr(line, true) { return true }
        if set == .list { return false }
        if list(line, endLine, true) { return true }
        if set == .paragraph, footnote(line, endLine, true) { return true }
        return html(line, endLine, true) || heading(line, true)
    }

    // MARK: - 各条规则

    /// 只认已经收尾的（ADR-002）：头一行正好是 `---`，下面有一行正好是 `---` 或 `...`，都不缩进，后面可以有空格和 Tab。
    mutating func frontMatter(_ startLine: Int, _ endLine: Int) -> Bool {
        guard startLine == 0, first(0) == 0, isFrontMatterFence(0, 45) else { return false }
        var nextLine = 1
        while nextLine < endLine, !isFrontMatterFence(nextLine, 45), !isFrontMatterFence(nextLine, 46) { nextLine += 1 }
        guard nextLine < endLine else { return false }
        line = nextLine + 1
        let from = pieces.count
        addLines(1, nextLine, 0)
        add(.frontMatter, 0, line, pieces: from)
        return true
    }

    private func isFrontMatterFence(_ line: Int, _ marker: UInt16) -> Bool {
        let start = lines[line].bMark
        return char(start) == marker && skipChars(start, marker) == start + 3 && skipSpaces(start + 3) >= lines[line].eMark
    }

    /// 一行表格分格，`cells` 交回每格的起止（已去掉两头空白）。
    private func split(_ line: Int, _ cells: inout [Piece]) {
        cells.removeAll(keepingCapacity: true)
        let (start, end) = trimmed(first(line), lines[line].eMark, isJSSpace)
        var last = start, pos = start, isEscaped = false
        while pos < end {
            let ch = src[pos]
            if ch == 124, !isEscaped { cells.append(Piece(start: last, end: pos)); last = pos + 1 }
            isEscaped = ch == 92
            pos += 1
        }
        cells.append(Piece(start: last, end: end))
        if let first = cells.first, first.start == first.end { cells.removeFirst() }
        if let last = cells.last, last.start == last.end { cells.removeLast() }
        for i in cells.indices { (cells[i].start, cells[i].end) = trimmed(cells[i].start, cells[i].end, isJSSpace) }
    }

    mutating func table(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        if startLine + 2 > endLine { return false }
        var nextLine = startLine + 1
        if lines[nextLine].sCount < blkIndent || isCode(nextLine) { return false }
        let start = first(nextLine), max = lines[nextLine].eMark
        if start + 1 >= max { return false }
        let a = src[start], b = src[start + 1]
        guard a == 124 || a == 45 || a == 58, b == 124 || b == 45 || b == 58 || isSpace(b), !(a == 45 && isSpace(b)) else { return false }
        for pos in start..<max { let c = src[pos]; guard c == 124 || c == 45 || c == 58 || isSpace(c) else { return false } }
        // 分隔行每格是 `:?-+:?`
        var aligns = 0, cellStart = start, isFirst = true, pos = start
        while pos <= max {
            if pos == max || src[pos] == 124 {
                var (s, e) = trimmed(cellStart, pos, isSpace)
                if s == e { guard isFirst || pos == max else { return false } } else {
                    if src[s] == 58 { s += 1 }
                    if e > s, src[e - 1] == 58 { e -= 1 }
                    guard s < e, skipChars(s, 45) >= e else { return false }
                    aligns += 1
                }
                isFirst = false; cellStart = pos + 1
            }
            pos += 1
        }
        guard contains("|", from: first(startLine), to: lines[startLine].eMark), !isCode(startLine) else { return false }
        var cells: [Piece] = []
        split(startLine, &cells)
        guard !cells.isEmpty, cells.count == aligns else { return false }
        if silent { return true }
        let columnCount = cells.count, oldParent = parentType
        parentType = .table
        let table = add(.table, startLine, 0)
        level += 1
        addRow(startLine, cells, columnCount)
        var autocompleted = 0
        nextLine = startLine + 2
        while nextLine < endLine {
            if lines[nextLine].sCount < blkIndent || terminates(.blockquote, nextLine, endLine) { break }
            let (s, e) = trimmed(first(nextLine), lines[nextLine].eMark, isJSSpace)
            if s == e || isCode(nextLine) { break }
            split(nextLine, &cells)
            autocompleted += columnCount - cells.count
            if autocompleted > 65536 { break }
            addRow(nextLine, cells, columnCount)
            nextLine += 1
        }
        level -= 1
        blocks[table].end = nextLine
        parentType = oldParent
        line = nextLine
        return true
    }

    /// 比表头多出来的格不要，少的补空的。
    private mutating func addRow(_ line: Int, _ cells: [Piece], _ columnCount: Int) {
        let from = pieces.count, end = lines[line].eMark
        for i in 0..<columnCount { pieces.append(i < cells.count ? cells[i] : Piece(start: end, end: end)) }
        add(.tableRow, line, line + 1, pieces: from)
    }

    mutating func code(_ startLine: Int, _ endLine: Int) -> Bool {
        guard isCode(startLine) else { return false }
        var nextLine = startLine + 1, last = nextLine
        while nextLine < endLine {
            if isEmpty(nextLine) { nextLine += 1; continue }
            guard isCode(nextLine) else { break }
            nextLine += 1
            last = nextLine
        }
        line = last
        let from = pieces.count
        addLines(startLine, last, 4 + blkIndent)
        add(.codeBlock, startLine, last, pieces: from)
        return true
    }

    mutating func fence(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        let start = first(startLine), marker = char(start)
        guard marker == 126 || marker == 96, !isCode(startLine) else { return false }
        var pos = skipChars(start, marker)
        let len = pos - start
        guard len >= 3 else { return false }
        if marker == 96 { while pos < lines[startLine].eMark { if src[pos] == 96 { return false }; pos += 1 } }
        if silent { return true }
        var nextLine = startLine, haveEndMarker = false
        while true {
            nextLine += 1
            if nextLine >= endLine { break }
            let mem = first(nextLine), max = lines[nextLine].eMark
            if mem < max, lines[nextLine].sCount < blkIndent { break }
            guard char(mem) == marker, !isCode(nextLine) else { continue }
            pos = skipChars(mem, marker)
            guard pos - mem >= len, skipSpaces(pos) >= max else { continue }
            haveEndMarker = true
            break
        }
        line = nextLine + (haveEndMarker ? 1 : 0)
        let from = pieces.count
        addLines(startLine + 1, nextLine, lines[startLine].sCount)
        add(.fence(isClosed: haveEndMarker), startLine, line, pieces: from)
        return true
    }

    mutating func blockquote(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        guard char(first(startLine)) == 62, !isCode(startLine), first(startLine) < lines[startLine].eMark else { return false }
        if silent { return true }
        let oldLineMax = lineMax, oldParent = parentType
        var old: [BlockDocument.Line] = []
        parentType = .blockquote
        var lastLineEmpty = false, nextLine = startLine
        while nextLine < endLine {
            let isOutdented = lines[nextLine].sCount < blkIndent
            var pos = first(nextLine)
            let max = lines[nextLine].eMark
            if pos >= max { break }
            if src[pos] == 62, !isOutdented {
                addMarker(.quote, nextLine, pos, pos + 1)
                pos += 1
                var initial = lines[nextLine].sCount + 1
                var spaceAfterMarker = false, adjustTab = 0
                if char(pos) == 32 {
                    pos += 1; initial += 1; spaceAfterMarker = true
                } else if char(pos) == 9 {
                    spaceAfterMarker = true
                    if (lines[nextLine].bsCount + initial) % 4 == 3 { pos += 1; initial += 1 } else { adjustTab = 1 }
                }
                var offset = initial
                old.append(lines[nextLine])
                lines[nextLine].bMark = pos
                while pos < max, isSpace(src[pos]) {
                    offset += src[pos] == 9 ? 4 - (offset + lines[nextLine].bsCount + adjustTab) % 4 : 1
                    pos += 1
                }
                lastLineEmpty = pos >= max
                lines[nextLine].bsCount = lines[nextLine].sCount + 1 + (spaceAfterMarker ? 1 : 0)
                lines[nextLine].sCount = offset - initial
                lines[nextLine].tShift = pos - lines[nextLine].bMark
                nextLine += 1
                continue
            }
            if lastLineEmpty { break }
            if terminates(.blockquote, nextLine, endLine) {
                lineMax = nextLine
                if blkIndent != 0 { old.append(lines[nextLine]); lines[nextLine].sCount -= blkIndent }
                break
            }
            old.append(lines[nextLine])
            lines[nextLine].sCount = -1
            nextLine += 1
        }
        let oldIndent = blkIndent
        blkIndent = 0
        let block = add(.blockquote, startLine, 0)
        level += 1; quotes += 1
        tokenize(startLine, nextLine)
        level -= 1; quotes -= 1
        lineMax = oldLineMax
        parentType = oldParent
        blocks[block].end = line
        for (i, saved) in old.enumerated() {
            // 标记是解析的结果，不是要还原的状态
            let marker = lines[startLine + i].marker
            lines[startLine + i] = saved
            lines[startLine + i].marker = marker
        }
        blkIndent = oldIndent
        return true
    }

    mutating func hr(_ startLine: Int, _ silent: Bool) -> Bool {
        var pos = first(startLine)
        let marker = char(pos), max = lines[startLine].eMark
        guard marker == 42 || marker == 45 || marker == 95, !isCode(startLine) else { return false }
        var count = 0
        while pos < max {
            let ch = src[pos]
            if ch == marker { count += 1 } else if !isSpace(ch) { return false }
            pos += 1
        }
        guard count >= 3 else { return false }
        if silent { return true }
        line = startLine + 1
        add(.hr, startLine, line)
        return true
    }

    private func skipBulletMarker(_ line: Int) -> Int {
        let pos = first(line), marker = char(pos)
        guard marker == 42 || marker == 45 || marker == 43 else { return -1 }
        return pos + 1 < lines[line].eMark && !isSpace(src[pos + 1]) ? -1 : pos + 1
    }

    private func skipOrderedMarker(_ line: Int) -> Int {
        let start = first(line), max = lines[line].eMark
        guard start + 1 < max, isDigit(src[start]) else { return -1 }
        var pos = start + 1
        while true {
            if pos >= max { return -1 }
            let ch = src[pos]
            pos += 1
            if isDigit(ch) { if pos - start >= 10 { return -1 }; continue }
            if ch == 41 || ch == 46 { break }
            return -1
        }
        return pos < max && !isSpace(src[pos]) ? -1 : pos
    }

    mutating func list(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        var nextLine = startLine
        if isCode(nextLine) { return false }
        if listIndent >= 0, lines[nextLine].sCount - listIndent >= 4, lines[nextLine].sCount < blkIndent { return false }
        let endsParagraph = silent && parentType == .paragraph && lines[nextLine].sCount >= blkIndent
        var posAfterMarker = skipOrderedMarker(nextLine), markerValue = 0
        let isOrdered = posAfterMarker >= 0
        if isOrdered {
            for pos in first(nextLine)..<posAfterMarker - 1 { markerValue = markerValue * 10 + Int(src[pos] - 48) }
            if endsParagraph, markerValue != 1 { return false }
        } else {
            posAfterMarker = skipBulletMarker(nextLine)
            if posAfterMarker < 0 { return false }
        }
        if endsParagraph, skipSpaces(posAfterMarker) >= lines[nextLine].eMark, !isEditing || posAfterMarker == lines[nextLine].eMark { return false }
        if silent { return true }

        let marker = src[posAfterMarker - 1]
        let block = add(isOrdered ? .orderedList(start: markerValue) : .bulletList, startLine, 0)
        level += 1
        let oldParent = parentType
        parentType = .list
        while nextLine < endLine {
            var pos = posAfterMarker
            let max = lines[nextLine].eMark
            let initial = lines[nextLine].sCount + posAfterMarker - first(nextLine)
            var offset = initial
            while pos < max, isSpace(src[pos]) {
                offset += src[pos] == 9 ? 4 - (offset + lines[nextLine].bsCount) % 4 : 1
                pos += 1
            }
            var indentAfterMarker = pos >= max ? 1 : offset - initial
            if indentAfterMarker > 4 { indentAfterMarker = 1 }
            let item = add(.listItem, nextLine, 0)
            addMarker(.list, nextLine, first(nextLine), posAfterMarker, content: indentAfterMarker == offset - initial ? pos : posAfterMarker + 1)
            level += 1
            let (oldTShift, oldSCount, oldListIndent) = (lines[nextLine].tShift, lines[nextLine].sCount, listIndent)
            listIndent = blkIndent
            blkIndent = initial + indentAfterMarker
            lines[nextLine].tShift = pos - lines[nextLine].bMark
            lines[nextLine].sCount = offset
            if pos >= max, isEmpty(nextLine + 1) { line = min(line + 2, endLine) } else { tokenize(nextLine, endLine) }
            blkIndent = listIndent
            listIndent = oldListIndent
            lines[nextLine].tShift = oldTShift
            lines[nextLine].sCount = oldSCount
            level -= 1
            nextLine = line
            blocks[item].end = nextLine
            if nextLine >= endLine || lines[nextLine].sCount < blkIndent || isCode(nextLine) || terminates(.list, nextLine, endLine) { break }
            posAfterMarker = isOrdered ? skipOrderedMarker(nextLine) : skipBulletMarker(nextLine)
            if posAfterMarker < 0 || src[posAfterMarker - 1] != marker { break }
        }
        level -= 1
        blocks[block].end = nextLine
        line = nextLine
        parentType = oldParent
        return true
    }

    mutating func footnote(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        let start = first(startLine), max = lines[startLine].eMark
        guard start + 4 <= max, src[start] == 91, src[start + 1] == 94 else { return false }
        var pos = start + 2
        while pos < max, src[pos] != 93 { if src[pos] == 32 { return false }; pos += 1 }
        guard pos != start + 2, pos + 1 < max, src[pos + 1] == 58 else { return false }
        if silent { return true }
        pos += 2
        addMarker(.footnote, startLine, start, pos)
        let block = add(.footnote, startLine, 0)
        let old = lines[startLine], oldParent = parentType, content = pos
        level += 1
        let initial = old.sCount + pos - start
        var offset = initial
        while pos < max, isSpace(src[pos]) { offset += src[pos] == 9 ? 4 - offset % 4 : 1; pos += 1 }
        lines[startLine].tShift = pos - content
        lines[startLine].sCount = offset - initial
        lines[startLine].bMark = content
        blkIndent += 4
        parentType = .footnote
        if lines[startLine].sCount < blkIndent { lines[startLine].sCount += blkIndent }
        tokenize(startLine, endLine)
        blkIndent -= 4
        parentType = oldParent
        (lines[startLine].bMark, lines[startLine].tShift, lines[startLine].sCount) = (old.bMark, old.tShift, old.sCount)
        level -= 1
        blocks[block].end = line
        return true
    }

    // MARK: 链接定义

    private func lineEnd(_ line: Int) -> Int { min(lines[line].eMark + 1, src.count) }

    private mutating func nextLinePos(_ nextLine: Int) -> Int {
        if nextLine >= lineMax || isEmpty(nextLine) { return -1 }
        if !(lines[nextLine].sCount - blkIndent > 3 || lines[nextLine].sCount < 0) {
            let old = parentType
            parentType = .reference
            defer { parentType = old }
            if terminates(.paragraph, nextLine, lineMax) { return -1 }
        }
        return first(nextLine)
    }

    mutating func reference(_ startLine: Int) -> Bool {
        var pos = first(startLine), nextLine = startLine + 1
        guard char(pos) == 91, !isCode(startLine) else { return false }
        var max = lineEnd(startLine), labelEnd = -1, hasLabel = false, length = 0
        pos += 1
        while pos < max {
            if length > 999 * 2 { return false }
            var ch = src[pos]
            if ch == 91 { return false }
            if ch == 93 { labelEnd = pos; break }
            if !isJSSpace(ch) { hasLabel = true }
            if ch == 92 { pos += 1; length += 1; ch = char(pos) }
            if isNewline(ch), pos < max {
                let next = nextLinePos(nextLine)
                if next < 0 { return false }
                pos = next; max = lineEnd(nextLine); nextLine += 1; length += 1
                continue
            }
            pos += 1; length += 1
        }
        guard labelEnd >= 0, char(labelEnd + 1) == 58, length <= 999 else { return false }
        pos = labelEnd + 2

        (pos, max, nextLine) = skipBlank(pos, max, nextLine)
        guard let destination = linkDestination(pos, max), isValidLink(destination.0, destination.1) else { return false }
        pos = destination.2
        let (destEndPos, destEndMax, destEndLine) = (pos, max, nextLine)
        (pos, max, nextLine) = skipBlank(pos, max, nextLine)
        let titleStart = pos
        var hasTitle = false
        if pos < max, src[pos] == 34 || src[pos] == 39 || src[pos] == 40, titleStart != destEndPos {
            let open = src[pos], close: UInt16 = open == 40 ? 41 : open
            pos += 1
            search: while true {
                while pos < max {
                    let ch = src[pos]
                    if ch == close { pos += 1; hasTitle = true; break search }
                    if ch == 40, close == 41 { break search }
                    if ch == 92, pos + 1 < max { pos += 1 }
                    pos += 1
                }
                let next = nextLinePos(nextLine)
                if next < 0 { break }
                pos = next; max = lineEnd(nextLine); nextLine += 1
            }
        }
        func restIsBlank() -> Bool {
            while pos < max, isSpace(src[pos]) { pos += 1 }
            return pos >= max || isNewline(src[pos])
        }
        // 标题不算数的，退回地址后面
        if !hasTitle { (pos, max, nextLine) = (destEndPos, destEndMax, destEndLine) }
        if !restIsBlank() {
            guard hasTitle else { return false }
            (pos, max, nextLine) = (destEndPos, destEndMax, destEndLine)
            guard restIsBlank() else { return false }
        }
        guard hasLabel else { return false }
        line = nextLine
        let from = pieces.count
        addTrimmedLines(startLine, nextLine)
        add(.reference, startLine, nextLine, pieces: from)
        return true
    }

    /// 跳过空白和换行。
    private mutating func skipBlank(_ pos: Int, _ max: Int, _ nextLine: Int) -> (Int, Int, Int) {
        var (pos, max, nextLine) = (pos, max, nextLine)
        while pos < max {
            if isNewline(src[pos]) {
                let next = nextLinePos(nextLine)
                if next < 0 { break }
                pos = next; max = lineEnd(nextLine); nextLine += 1
            } else if isSpace(src[pos]) { pos += 1 } else { break }
        }
        return (pos, max, nextLine)
    }

    /// 地址的起止、它后面的位置。
    private func linkDestination(_ start: Int, _ max: Int) -> (Int, Int, Int)? {
        var pos = start
        if char(pos) == 60 {
            pos += 1
            while pos < max {
                let ch = src[pos]
                if isNewline(ch) || ch == 60 { return nil }
                if ch == 62 { return (start + 1, pos, pos + 1) }
                pos += ch == 92 && pos + 1 < max ? 2 : 1
            }
            return nil
        }
        var level = 0
        while pos < max {
            let ch = src[pos]
            if ch <= 32 && ch != 0 || ch == 127 { break }
            if ch == 92, pos + 1 < max { pos += char(pos + 1) == 32 ? 1 : 2; continue }
            if ch == 40 { level += 1; if level > 32 { return nil } }
            if ch == 41 { if level == 0 { break }; level -= 1 }
            pos += 1
        }
        return pos == start || level != 0 ? nil : (start, pos, pos)
    }

    /// markdown-it 的 `validateLink`。转义和实体先解开：`&#106;avascript:` 也是 `javascript:`。
    private func isValidLink(_ start: Int, _ end: Int) -> Bool {
        let address = LinkAddress.unescaped(String(decoding: src[start..<end], as: UTF16.self)).utf16.drop(while: isJSSpace)
        // 只看开头，最长的一种 16 个字
        let head = String(decoding: Array(address.prefix(16)), as: UTF16.self).lowercased()
        guard ["javascript:", "vbscript:", "file:", "data:"].contains(where: head.hasPrefix) else { return true }
        return ["data:image/gif;", "data:image/png;", "data:image/jpeg;", "data:image/webp;"].contains(where: head.hasPrefix)
    }

    // MARK: HTML

    private static let blockTags: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col", "colgroup", "dd", "details",
        "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset", "h1", "h2", "h3",
        "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link", "main", "menu", "menuitem", "nav", "noframes",
        "ol", "optgroup", "option", "p", "param", "search", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "title",
        "tr", "track", "ul",
    ]

    /// 是第几种 HTML 块（CommonMark 的 1 到 7），不是就是 0。
    private func htmlKind(_ pos: Int, _ max: Int) -> Int {
        if hasPrefix("<!--", at: pos, limit: max) { return 2 }
        if hasPrefix("<?", at: pos, limit: max) { return 3 }
        if hasPrefix("<!", at: pos, limit: max), pos + 2 < max, isLetter(src[pos + 2]) { return 4 }
        if hasPrefix("<![CDATA[", at: pos, limit: max) { return 5 }
        let isClosing = hasPrefix("</", at: pos, limit: max), nameStart = pos + (isClosing ? 2 : 1)
        guard nameStart < max, isLetter(src[nameStart]) else { return 0 }
        var end = nameStart
        while end < max, isLetter(src[end]) || isDigit(src[end]) { end += 1 }
        let name = String(decoding: src[nameStart..<end], as: UTF16.self).lowercased()
        let isBoundary = end == max || isJSSpace(src[end]) || src[end] == 62
        if !isClosing, isBoundary, ["script", "pre", "style", "textarea"].contains(name) { return 1 }
        if isBoundary || hasPrefix("/>", at: end, limit: max), Self.blockTags.contains(name) { return 6 }
        return isWholeTag(nameStart, max, isClosing: isClosing) ? 7 : 0
    }

    private func isWholeTag(_ nameStart: Int, _ max: Int, isClosing: Bool) -> Bool {
        var pos = nameStart
        func skipBlank() { while pos < max, isJSSpace(src[pos]) { pos += 1 } }
        while pos < max, isLetter(src[pos]) || isDigit(src[pos]) || src[pos] == 45 { pos += 1 }
        if !isClosing {
            while true {
                let before = pos
                skipBlank()
                guard pos > before, pos < max, isLetter(src[pos]) || src[pos] == 95 || src[pos] == 58 else { break }
                while pos < max, isLetter(src[pos]) || isDigit(src[pos]) || [58, 46, 95, 45].contains(src[pos]) { pos += 1 }
                let afterName = pos
                skipBlank()
                guard pos < max, src[pos] == 61 else { pos = afterName; continue }
                pos += 1
                skipBlank()
                guard pos < max else { return false }
                let quote = src[pos]
                if quote == 34 || quote == 39 {
                    pos += 1
                    while pos < max, src[pos] != quote { pos += 1 }
                    guard pos < max else { return false }
                    pos += 1
                } else {
                    let from = pos
                    while pos < max, src[pos] > 32 || src[pos] == 0, ![34, 39, 61, 60, 62, 96].contains(src[pos]) { pos += 1 }
                    guard pos > from else { return false }
                }
            }
        }
        skipBlank()
        if !isClosing, pos < max, src[pos] == 47 { pos += 1 }
        guard pos < max, src[pos] == 62 else { return false }
        pos += 1
        skipBlank()
        return pos == max
    }

    private func endsHTML(_ kind: Int, _ pos: Int, _ max: Int) -> Bool {
        switch kind {
        case 1:
            contains("</script>", from: pos, to: max, ignoringCase: true) || contains("</pre>", from: pos, to: max, ignoringCase: true)
                || contains("</style>", from: pos, to: max, ignoringCase: true) || contains("</textarea>", from: pos, to: max, ignoringCase: true)
        case 2: contains("-->", from: pos, to: max)
        case 3: contains("?>", from: pos, to: max)
        case 4: contains(">", from: pos, to: max)
        case 5: contains("]]>", from: pos, to: max)
        default: pos >= max
        }
    }

    mutating func html(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        let pos = first(startLine), max = lines[startLine].eMark
        guard pos < max, src[pos] == 60, !isCode(startLine) else { return false }
        let kind = htmlKind(pos, max)
        if kind == 0 { return false }
        if silent { return kind != 7 }
        var nextLine = startLine + 1
        if !endsHTML(kind, pos, max) {
            while nextLine < endLine {
                if lines[nextLine].sCount < blkIndent, kind >= 6 || !isEmpty(nextLine) { break }
                if endsHTML(kind, first(nextLine), lines[nextLine].eMark) {
                    if !isEmpty(nextLine) { nextLine += 1 }
                    break
                }
                nextLine += 1
            }
        }
        line = nextLine
        let from = pieces.count
        addLines(startLine, nextLine, blkIndent)
        add(.html, startLine, nextLine, pieces: from)
        return true
    }

    // MARK: 标题和段落

    mutating func heading(_ startLine: Int, _ silent: Bool) -> Bool {
        let start = first(startLine)
        var max = lines[startLine].eMark
        guard start < max, src[start] == 35, !isCode(startLine) else { return false }
        let pos = min(skipChars(start, 35), max), level = pos - start
        guard level <= 6, pos == max || isSpace(src[pos]) else { return false }
        if silent { return true }
        while max > pos, isSpace(src[max - 1]) { max -= 1 }
        var tmp = max
        while tmp > pos, src[tmp - 1] == 35 { tmp -= 1 }
        if tmp > pos, isSpace(src[tmp - 1]) { max = tmp }
        line = startLine + 1
        let (from, to) = trimmed(pos, max, isSpace)
        pieces.append(Piece(start: from, end: to))
        add(.heading(level), startLine, line, pieces: pieces.count - 1)
        return true
    }

    mutating func lheading(_ startLine: Int, _ endLine: Int) -> Bool {
        guard !isCode(startLine) else { return false }
        let oldParent = parentType
        parentType = .paragraph
        defer { parentType = oldParent }
        var level = 0, nextLine = startLine + 1
        while nextLine < endLine, !isEmpty(nextLine) {
            if lines[nextLine].sCount - blkIndent > 3 { nextLine += 1; continue }
            if lines[nextLine].sCount >= blkIndent {
                let pos = first(nextLine), marker = src[pos]
                let end = skipChars(pos, marker), isLoneDash = marker == 45 && end == pos + 1
                if marker == 45 || marker == 61, skipSpaces(end) >= lines[nextLine].eMark, !isEditing || !isLoneDash {
                    level = marker == 61 ? 1 : 2
                    break
                }
            }
            if lines[nextLine].sCount < 0 { nextLine += 1; continue }
            if terminates(.paragraph, nextLine, endLine) { break }
            nextLine += 1
        }
        // 接着的 `paragraph` 要找的是同一个地方，不再找一遍
        paragraphEnd = (startLine, endLine, nextLine)
        guard level > 0 else { return false }
        let from = pieces.count
        addTrimmedLines(startLine, nextLine)
        line = nextLine + 1
        add(.underlinedHeading(level), startLine, line, pieces: from)
        return true
    }

    private var paragraphEnd = (start: -1, limit: -1, end: -1)

    mutating func paragraph(_ startLine: Int, _ endLine: Int) -> Bool {
        precondition(paragraphEnd.start == startLine && paragraphEnd.limit == endLine)
        line = paragraphEnd.end
        let from = pieces.count
        addTrimmedLines(startLine, line)
        add(.paragraph, startLine, line, pieces: from)
        return true
    }

    // MARK: 公式

    mutating func mathBlock(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        let start = first(startLine), a = char(start)
        guard a == 36 || a == 92, start < lines[startLine].eMark, !isCode(startLine) else { return false }

        // 1. `$$ … $$`、`\[ … \]`。往下找头一个没转义的收尾，它后面到行尾没有别的字才独占几行
        let isDollars = a == 36
        if char(start + 1) == (isDollars ? 36 : 91) {
            if isDollars, mathClosers.contains(startLine) { return false }
            if hasFailed(isDollars ? failedDollars : failedBracket, startLine, endLine) { return false }
            let close: UInt16 = isDollars ? 36 : 93
            var nextLine = startLine, found = -1
            while nextLine < endLine {
                if nextLine > startLine, lines[nextLine].sCount < blkIndent { break }
                var pos = first(nextLine) + (nextLine == startLine ? 2 : 0)
                while pos + 1 < lines[nextLine].eMark {
                    if src[pos] == a, src[pos + 1] == close { found = pos; break }
                    pos += src[pos] == 92 ? 2 : 1
                }
                if found >= 0 { break }
                nextLine += 1
            }
            func isBlank(_ from: Int, _ to: Int) -> Bool { from >= to || (from..<to).allSatisfy { isJSSpace(src[$0]) } }
            if found < 0 || !isBlank(found + 2, lines[nextLine].eMark) || nextLine == startLine && isBlank(start + 2, found) {
                // `$$` 两头一样：放在行首的收尾是上面那个的，不能又当成新的开头
                if isDollars, found >= 0, found == first(nextLine) { mathClosers.insert(nextLine) }
                let failed = FailedMath(from: startLine, to: nextLine, indent: blkIndent, end: endLine)
                if isDollars { failedDollars = failed } else { failedBracket = failed }
                return false
            }
            if silent { return true }
            line = nextLine + 1
            let from = pieces.count
            pieces.append(Piece(start: start + 2, end: nextLine == startLine ? found : lines[startLine].eMark))
            if nextLine > startLine {
                addLines(startLine + 1, nextLine, blkIndent)
                pieces.append(Piece(start: first(nextLine), end: found))
            }
            add(.math(hasDelimiters: true), startLine, line, pieces: from)
            return true
        }

        // 2. 不带 `$` 的 `\begin{…}`
        guard hasPrefix("\\begin{", at: start, limit: lines[startLine].eMark) else { return false }
        var end = start + 7
        while end < lines[startLine].eMark, isLetter(src[end]) || src[end] == 42 { end += 1 }
        guard end < lines[startLine].eMark, src[end] == 125 else { return false }
        let name = src[start + 7..<end], environment = String(decoding: name, as: UTF16.self)
        guard MathRules.bareEnvironments.contains(environment), !hasFailed(failedEnvironments[environment], startLine, endLine) else { return false }
        var nextLine = startLine
        while nextLine < endLine {
            if nextLine > startLine, lines[nextLine].sCount < blkIndent { break }
            let limit = lines[nextLine].eMark
            var pos = first(nextLine)
            while pos < limit {
                if src[pos] == 92, hasPrefix("\\end{", at: pos, limit: limit), pos + 5 + name.count < limit,
                   src[pos + 5..<pos + 5 + name.count].elementsEqual(name), src[pos + 5 + name.count] == 125 {
                    if silent { return true }
                    line = nextLine + 1
                    let from = pieces.count
                    addLines(startLine, line, blkIndent)
                    add(.math(hasDelimiters: false), startLine, line, pieces: from)
                    return true
                }
                pos += 1
            }
            nextLine += 1
        }
        failedEnvironments[environment] = FailedMath(from: startLine, to: nextLine, indent: blkIndent, end: endLine)
        return false
    }

    private func hasFailed(_ failed: FailedMath?, _ startLine: Int, _ endLine: Int) -> Bool {
        guard let failed else { return false }
        return startLine >= failed.from && startLine < failed.to && blkIndent == failed.indent && endLine == failed.end
    }
}
