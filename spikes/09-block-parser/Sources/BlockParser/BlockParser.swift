// SPDX-License-Identifier: GPL-3.0-only AND MIT
// Copyright (c) 2026 Mr. Drinking.
// 移植自 markdown-it 15.0.3 的块级解析（MIT）：
// Copyright (c) 2014 Vitaly Puzrin, Alex Kocharin. 许可证全文见同一个包的 LICENSE-markdown-it。
// YAML 头、脚注定义移植自 markdown-it-front-matter、markdown-it-footnote（MIT），公式移植自 Web/Preview/src/markdown.mjs。

// 函数、变量的名字和先后照着原来的写，升级时好逐行对。只看码元，不建字符串；坐标是原文的 UTF-16 偏移，不先把 CRLF 换成 LF。

public struct Block: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case frontMatter, table, tableRow, codeBlock, fence, blockquote, math, hr
        case orderedList, bulletList, listItem, footnote, reference, html, paragraph
        case heading(Int)
    }
    public var kind: Kind
    /// 从 0 数的行，不含末行。
    public var start, end: Int
    /// 它的字在 `pieces` 里的哪几截：段落、标题、代码每行一截，表格每格一截。
    public var pieces: Range<Int>
}

/// 一行里去掉引用、列表前缀以后剩下的。`padding`：Tab 只用掉一半时，前面要补几个空格。
public struct Piece: Equatable, Sendable {
    public var start, end, padding: Int
}

public struct BlockDocument: Sendable {
    public var blocks: [Block] = []
    public var pieces: [Piece] = []

    public init(units: [UInt16]) {
        units.withUnsafeBufferPointer { buffer in
            let state = StateBlock(buffer)
            state.tokenize(0, state.lineMax)
            (blocks, pieces) = (state.blocks, state.pieces)
        }
    }
}

@inline(__always) private func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 }
@inline(__always) private func isNewline(_ c: UInt16) -> Bool { c == 10 || c == 13 }
@inline(__always) private func isLetter(_ c: UInt16) -> Bool { (c | 32) >= 97 && (c | 32) <= 122 }
@inline(__always) private func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
/// JavaScript 的 `\s`、`trim()`。
private func isJSSpace(_ c: UInt16) -> Bool {
    switch c {
    case 9...13, 32, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
    default: false
    }
}

private final class StateBlock {
    enum Parent { case root, table, blockquote, list, reference, paragraph, footnote, container }
    enum Terminators { case paragraph, blockquote, list }

    let src: UnsafeBufferPointer<UInt16>
    var bMarks: ContiguousArray<Int> = [], eMarks: ContiguousArray<Int> = [], tShift: ContiguousArray<Int> = []
    var sCount: ContiguousArray<Int> = [], bsCount: ContiguousArray<Int> = []
    var blkIndent = 0, line = 0, lineMax = 0, listIndent = -1, level = 0
    var parentType = Parent.root
    var blocks: [Block] = [], pieces: [Piece] = []

    struct FailedMath { var from, to, indent, end: Int }
    var failedDollars: FailedMath?, failedBracket: FailedMath?, mathClosers: Set<Int> = []

    init(_ src: UnsafeBufferPointer<UInt16>) {
        self.src = src
        let guess = src.count / 24 + 16
        bMarks.reserveCapacity(guess); eMarks.reserveCapacity(guess); tShift.reserveCapacity(guess)
        sCount.reserveCapacity(guess); bsCount.reserveCapacity(guess)
        let len = src.count
        var start = 0
        while start < len {
            var pos = start, offset = 0
            while pos < len, isSpace(src[pos]) { offset += src[pos] == 9 ? 4 - offset % 4 : 1; pos += 1 }
            // 原来的写法不收「只有空白、又没有换行」的最后一行
            if pos == len { break }
            let indent = pos - start
            while pos < len, !isNewline(src[pos]) { pos += 1 }
            push(start, pos, indent, offset)
            start = pos + (pos + 1 < len && src[pos] == 13 && src[pos + 1] == 10 ? 2 : 1)
        }
        push(len, len, 0, 0)
        lineMax = bMarks.count - 1
    }

    private func push(_ b: Int, _ e: Int, _ t: Int, _ s: Int) {
        bMarks.append(b); eMarks.append(e); tShift.append(t); sCount.append(s); bsCount.append(0)
    }

    // MARK: - 取字

    @inline(__always) func char(_ pos: Int) -> UInt16 { pos < src.count ? src[pos] : 0 }
    @inline(__always) func first(_ line: Int) -> Int { bMarks[line] + tShift[line] }
    @inline(__always) func isEmpty(_ line: Int) -> Bool { first(line) >= eMarks[line] }
    @inline(__always) func isCode(_ line: Int) -> Bool { sCount[line] - blkIndent >= 4 }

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
    func addLines(_ begin: Int, _ end: Int, _ indent: Int) {
        guard begin < end else { return }
        for line in begin..<end {
            var lineIndent = 0, first = bMarks[line]
            let lineStart = first, last = eMarks[line]
            while first < last, lineIndent < indent {
                let ch = src[first]
                if isSpace(ch) {
                    lineIndent += ch == 9 ? 4 - (lineIndent + bsCount[line]) % 4 : 1
                } else if first - lineStart < tShift[line] {
                    lineIndent += 1
                } else { break }
                first += 1
            }
            pieces.append(Piece(start: first, end: last, padding: max(0, lineIndent - indent)))
        }
    }

    /// 段落、标题：头一行去掉前面的空白，末一行去掉后面的（`asciiTrim`）。
    func addTrimmedLines(_ begin: Int, _ end: Int) {
        let from = pieces.count
        addLines(begin, end, blkIndent)
        guard pieces.count > from else { return }
        pieces[from].start = trimmed(pieces[from].start, pieces[from].end, isSpace).0
        pieces[from].padding = 0
        let last = pieces.count - 1
        pieces[last].end = trimmed(pieces[last].start, pieces[last].end, isSpace).1
    }

    @discardableResult
    func add(_ kind: Block.Kind, _ start: Int, _ end: Int, pieces from: Int? = nil) -> Int {
        blocks.append(Block(kind: kind, start: start, end: end, pieces: (from ?? pieces.count)..<pieces.count))
        return blocks.count - 1
    }

    // MARK: - 主循环

    func tokenize(_ startLine: Int, _ endLine: Int) {
        var line = startLine
        while line < endLine {
            while line < lineMax, isEmpty(line) { line += 1 }
            self.line = line
            if line >= endLine || sCount[line] < blkIndent { break }
            if level >= 100 { self.line = endLine; break }
            _ = frontMatter(line, endLine, false) || table(line, endLine, false) || code(line, endLine) || fence(line, endLine, false)
                || blockquote(line, endLine, false) || mathBlock(line, endLine, false) || hr(line, false) || list(line, endLine, false)
                || footnote(line, endLine, false) || reference(line) || html(line, endLine, false) || heading(line, false)
                || lheading(line, endLine) || paragraph(line, endLine)
            line = self.line
            if line < endLine, isEmpty(line) { line += 1; self.line = line }
        }
    }

    /// 有没有别的块从这一行开始，把正在读的打断。先后照原来的规则表。
    func terminates(_ set: Terminators, _ line: Int, _ endLine: Int) -> Bool {
        // 打断得了的，开头不会是字母、汉字：表格除外，它看的是下一行
        if set == .paragraph, table(line, endLine, true) { return true }
        if fence(line, endLine, true) || blockquote(line, endLine, true) || mathBlock(line, endLine, true) || hr(line, true) { return true }
        if set == .list { return false }
        if list(line, endLine, true) { return true }
        if set == .paragraph, footnote(line, endLine, true) { return true }
        return html(line, endLine, true) || heading(line, true)
    }

    // MARK: - 各条规则

    func frontMatter(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        guard startLine == 0, char(0) == 45 else { return false }
        var start = first(0)
        let count = skipChars(start + 1, 45) - start
        guard count >= 3 else { return false }
        if silent { return true }
        var nextLine = 0, isClosed = false, max = eMarks[0]
        while true {
            nextLine += 1
            if nextLine >= endLine { break }
            if max - start == 3, hasPrefix("...", at: start, limit: max) { break }
            start = first(nextLine); max = eMarks[nextLine]
            if start < max, sCount[nextLine] < blkIndent { break }
            guard char(start) == 45, !isCode(nextLine) else { continue }
            let pos = skipChars(start + 1, 45)
            guard pos - start >= count, skipSpaces(pos) >= max else { continue }
            isClosed = true
            break
        }
        line = nextLine + (isClosed ? 1 : 0)
        add(.frontMatter, 0, line)
        return true
    }

    /// 一行表格分格，`cells` 交回每格的起止（已去掉两头空白）。
    private func split(_ line: Int, _ cells: inout [(Int, Int)]) {
        cells.removeAll(keepingCapacity: true)
        let (start, end) = trimmed(first(line), eMarks[line], isJSSpace)
        var last = start, pos = start, isEscaped = false, raw: [(Int, Int)] = []
        while pos < end {
            let ch = src[pos]
            if ch == 124, !isEscaped { raw.append((last, pos)); last = pos + 1 }
            isEscaped = ch == 92
            pos += 1
        }
        raw.append((last, end))
        if let f = raw.first, f.0 == f.1 { raw.removeFirst() }
        if let l = raw.last, l.0 == l.1 { raw.removeLast() }
        for cell in raw { cells.append(trimmed(cell.0, cell.1, isJSSpace)) }
    }

    func table(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        if startLine + 2 > endLine { return false }
        var nextLine = startLine + 1
        if sCount[nextLine] < blkIndent || isCode(nextLine) { return false }
        let start = first(nextLine), max = eMarks[nextLine]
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
        guard contains("|", from: first(startLine), to: eMarks[startLine]), !isCode(startLine) else { return false }
        var cells: [(Int, Int)] = []
        split(startLine, &cells)
        guard !cells.isEmpty, cells.count == aligns else { return false }
        if silent { return true }
        let columnCount = cells.count, oldParent = parentType
        parentType = .table
        let table = add(.table, startLine, 0)
        func addRow(_ line: Int) {
            let from = pieces.count
            for i in 0..<columnCount {
                let cell = i < cells.count ? cells[i] : (eMarks[line], eMarks[line])
                pieces.append(Piece(start: cell.0, end: cell.1, padding: 0))
            }
            add(.tableRow, line, line + 1, pieces: from)
        }
        addRow(startLine)
        var autocompleted = 0
        nextLine = startLine + 2
        while nextLine < endLine {
            if sCount[nextLine] < blkIndent || terminates(.blockquote, nextLine, endLine) { break }
            let (s, e) = trimmed(first(nextLine), eMarks[nextLine], isJSSpace)
            if s == e || isCode(nextLine) { break }
            split(nextLine, &cells)
            autocompleted += columnCount - cells.count
            if autocompleted > 65536 { break }
            addRow(nextLine)
            nextLine += 1
        }
        blocks[table].end = nextLine
        parentType = oldParent
        line = nextLine
        return true
    }

    func code(_ startLine: Int, _ endLine: Int) -> Bool {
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

    func fence(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        let start = first(startLine), marker = char(start)
        guard marker == 126 || marker == 96, !isCode(startLine) else { return false }
        var pos = skipChars(start, marker)
        let len = pos - start
        guard len >= 3 else { return false }
        if marker == 96 { while pos < eMarks[startLine] { if src[pos] == 96 { return false }; pos += 1 } }
        if silent { return true }
        var nextLine = startLine, haveEndMarker = false
        while true {
            nextLine += 1
            if nextLine >= endLine { break }
            let mem = first(nextLine), max = eMarks[nextLine]
            if mem < max, sCount[nextLine] < blkIndent { break }
            guard char(mem) == marker, !isCode(nextLine) else { continue }
            pos = skipChars(mem, marker)
            guard pos - mem >= len, skipSpaces(pos) >= max else { continue }
            haveEndMarker = true
            break
        }
        line = nextLine + (haveEndMarker ? 1 : 0)
        let from = pieces.count
        addLines(startLine + 1, nextLine, sCount[startLine])
        add(.fence, startLine, line, pieces: from)
        return true
    }

    func blockquote(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        guard char(first(startLine)) == 62, !isCode(startLine), first(startLine) < eMarks[startLine] else { return false }
        if silent { return true }
        let oldLineMax = lineMax, oldParent = parentType
        var old: [(Int, Int, Int, Int)] = []
        func save(_ line: Int) { old.append((bMarks[line], tShift[line], sCount[line], bsCount[line])) }
        parentType = .blockquote
        var lastLineEmpty = false, nextLine = startLine
        while nextLine < endLine {
            let isOutdented = sCount[nextLine] < blkIndent
            var pos = first(nextLine)
            let max = eMarks[nextLine]
            if pos >= max { break }
            if src[pos] == 62, !isOutdented {
                pos += 1
                var initial = sCount[nextLine] + 1
                var spaceAfterMarker = false, adjustTab = 0
                if char(pos) == 32 {
                    pos += 1; initial += 1; spaceAfterMarker = true
                } else if char(pos) == 9 {
                    spaceAfterMarker = true
                    if (bsCount[nextLine] + initial) % 4 == 3 { pos += 1; initial += 1 } else { adjustTab = 1 }
                }
                var offset = initial
                save(nextLine)
                bMarks[nextLine] = pos
                while pos < max, isSpace(src[pos]) {
                    offset += src[pos] == 9 ? 4 - (offset + bsCount[nextLine] + adjustTab) % 4 : 1
                    pos += 1
                }
                lastLineEmpty = pos >= max
                bsCount[nextLine] = sCount[nextLine] + 1 + (spaceAfterMarker ? 1 : 0)
                sCount[nextLine] = offset - initial
                tShift[nextLine] = pos - bMarks[nextLine]
                nextLine += 1
                continue
            }
            if lastLineEmpty { break }
            if terminates(.blockquote, nextLine, endLine) {
                lineMax = nextLine
                if blkIndent != 0 { save(nextLine); sCount[nextLine] -= blkIndent }
                break
            }
            save(nextLine)
            sCount[nextLine] = -1
            nextLine += 1
        }
        let oldIndent = blkIndent
        blkIndent = 0
        let block = add(.blockquote, startLine, 0)
        level += 1
        tokenize(startLine, nextLine)
        level -= 1
        lineMax = oldLineMax
        parentType = oldParent
        blocks[block].end = line
        for (i, saved) in old.enumerated() {
            (bMarks[startLine + i], tShift[startLine + i], sCount[startLine + i], bsCount[startLine + i]) = saved
        }
        blkIndent = oldIndent
        return true
    }

    func hr(_ startLine: Int, _ silent: Bool) -> Bool {
        var pos = first(startLine)
        let marker = char(pos), max = eMarks[startLine]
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
        return pos + 1 < eMarks[line] && !isSpace(src[pos + 1]) ? -1 : pos + 1
    }

    private func skipOrderedMarker(_ line: Int) -> Int {
        let start = first(line), max = eMarks[line]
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

    func list(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        var nextLine = startLine
        if isCode(nextLine) { return false }
        if listIndent >= 0, sCount[nextLine] - listIndent >= 4, sCount[nextLine] < blkIndent { return false }
        let endsParagraph = silent && parentType == .paragraph && sCount[nextLine] >= blkIndent
        var posAfterMarker = skipOrderedMarker(nextLine)
        let isOrdered = posAfterMarker >= 0
        if isOrdered {
            if endsParagraph {
                var value = 0
                for pos in first(nextLine)..<posAfterMarker - 1 { value = value * 10 + Int(src[pos] - 48) }
                if value != 1 { return false }
            }
        } else {
            posAfterMarker = skipBulletMarker(nextLine)
            if posAfterMarker < 0 { return false }
        }
        if endsParagraph, skipSpaces(posAfterMarker) >= eMarks[nextLine] { return false }
        if silent { return true }

        let marker = src[posAfterMarker - 1]
        let block = add(isOrdered ? .orderedList : .bulletList, startLine, 0)
        level += 1
        let oldParent = parentType
        parentType = .list
        while nextLine < endLine {
            var pos = posAfterMarker
            let max = eMarks[nextLine]
            let initial = sCount[nextLine] + posAfterMarker - first(nextLine)
            var offset = initial
            while pos < max, isSpace(src[pos]) {
                offset += src[pos] == 9 ? 4 - (offset + bsCount[nextLine]) % 4 : 1
                pos += 1
            }
            var indentAfterMarker = pos >= max ? 1 : offset - initial
            if indentAfterMarker > 4 { indentAfterMarker = 1 }
            let item = add(.listItem, nextLine, 0)
            level += 1
            let (oldTShift, oldSCount, oldListIndent) = (tShift[nextLine], sCount[nextLine], listIndent)
            listIndent = blkIndent
            blkIndent = initial + indentAfterMarker
            tShift[nextLine] = pos - bMarks[nextLine]
            sCount[nextLine] = offset
            if pos >= max, isEmpty(nextLine + 1) { line = min(line + 2, endLine) } else { tokenize(nextLine, endLine) }
            blkIndent = listIndent
            listIndent = oldListIndent
            tShift[nextLine] = oldTShift
            sCount[nextLine] = oldSCount
            level -= 1
            nextLine = line
            blocks[item].end = nextLine
            if nextLine >= endLine || sCount[nextLine] < blkIndent || isCode(nextLine) || terminates(.list, nextLine, endLine) { break }
            posAfterMarker = isOrdered ? skipOrderedMarker(nextLine) : skipBulletMarker(nextLine)
            if posAfterMarker < 0 || src[posAfterMarker - 1] != marker { break }
        }
        level -= 1
        blocks[block].end = nextLine
        line = nextLine
        parentType = oldParent
        return true
    }

    func footnote(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        let start = first(startLine), max = eMarks[startLine]
        guard start + 4 <= max, src[start] == 91, src[start + 1] == 94 else { return false }
        var pos = start + 2
        while pos < max, src[pos] != 93 { if src[pos] == 32 { return false }; pos += 1 }
        guard pos != start + 2, pos + 1 < max, src[pos + 1] == 58 else { return false }
        if silent { return true }
        pos += 2
        let block = add(.footnote, startLine, 0)
        let old = (bMarks[startLine], tShift[startLine], sCount[startLine], parentType), content = pos
        level += 1
        let initial = sCount[startLine] + pos - start
        var offset = initial
        while pos < max, isSpace(src[pos]) { offset += src[pos] == 9 ? 4 - offset % 4 : 1; pos += 1 }
        tShift[startLine] = pos - content
        sCount[startLine] = offset - initial
        bMarks[startLine] = content
        blkIndent += 4
        parentType = .footnote
        if sCount[startLine] < blkIndent { sCount[startLine] += blkIndent }
        tokenize(startLine, endLine)
        blkIndent -= 4
        (bMarks[startLine], tShift[startLine], sCount[startLine], parentType) = old
        level -= 1
        blocks[block].end = line
        return true
    }

    // MARK: 链接定义

    private func lineEnd(_ line: Int) -> Int { min(eMarks[line] + 1, src.count) }

    private func nextLinePos(_ nextLine: Int) -> Int {
        if nextLine >= lineMax || isEmpty(nextLine) { return -1 }
        if !(sCount[nextLine] - blkIndent > 3 || sCount[nextLine] < 0) {
            let old = parentType
            parentType = .reference
            defer { parentType = old }
            if terminates(.paragraph, nextLine, lineMax) { return -1 }
        }
        return first(nextLine)
    }

    func reference(_ startLine: Int) -> Bool {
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

        /// 跳过空白和换行。
        func skipBlank() {
            while pos < max {
                if isNewline(src[pos]) {
                    let next = nextLinePos(nextLine)
                    if next < 0 { break }
                    pos = next; max = lineEnd(nextLine); nextLine += 1
                } else if isSpace(src[pos]) { pos += 1 } else { break }
            }
        }
        skipBlank()
        guard let destination = linkDestination(pos, max), isValidLink(destination.0, destination.1) else { return false }
        pos = destination.2
        let (destEndPos, destEndMax, destEndLine) = (pos, max, nextLine)
        skipBlank()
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
        /// 标题不算数，退回地址后面。
        func dropTitle() { (pos, max, nextLine) = (destEndPos, destEndMax, destEndLine) }
        func restIsBlank() -> Bool {
            while pos < max, isSpace(src[pos]) { pos += 1 }
            return pos >= max || isNewline(src[pos])
        }
        if !hasTitle { dropTitle() }
        if !restIsBlank() {
            guard hasTitle else { return false }
            dropTitle()
            guard restIsBlank() else { return false }
        }
        guard hasLabel else { return false }
        line = nextLine
        add(.reference, startLine, nextLine)
        return true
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
            if ch <= 32 || ch == 127 { break }
            if ch == 92, pos + 1 < max { pos += char(pos + 1) == 32 ? 1 : 2; continue }
            if ch == 40 { level += 1; if level > 32 { return nil } }
            if ch == 41 { if level == 0 { break }; level -= 1 }
            pos += 1
        }
        return pos == start || level != 0 ? nil : (start, pos, pos)
    }

    /// markdown-it 的 `validateLink`。地址里的实体没有先还原。
    private func isValidLink(_ start: Int, _ end: Int) -> Bool {
        let (start, end) = trimmed(start, end, isJSSpace)
        let isData = hasPrefix("data:", at: start, limit: end, ignoringCase: true)
        guard isData || hasPrefix("javascript:", at: start, limit: end, ignoringCase: true)
            || hasPrefix("vbscript:", at: start, limit: end, ignoringCase: true)
            || hasPrefix("file:", at: start, limit: end, ignoringCase: true) else { return true }
        return ["data:image/gif;", "data:image/png;", "data:image/jpeg;", "data:image/webp;"].contains {
            hasPrefix($0, at: start, limit: end, ignoringCase: true)
        }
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
        if hasPrefix("<!", at: pos, limit: max), isLetter(char(pos + 2)), pos + 2 < max { return 4 }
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

    func html(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        let pos = first(startLine), max = eMarks[startLine]
        guard pos < max, src[pos] == 60, !isCode(startLine) else { return false }
        let kind = htmlKind(pos, max)
        if kind == 0 { return false }
        if silent { return kind != 7 }
        var nextLine = startLine + 1
        if !endsHTML(kind, pos, max) {
            while nextLine < endLine {
                if sCount[nextLine] < blkIndent, kind >= 6 || !isEmpty(nextLine) { break }
                if endsHTML(kind, first(nextLine), eMarks[nextLine]) {
                    if !isEmpty(nextLine) { nextLine += 1 }
                    break
                }
                nextLine += 1
            }
        }
        line = nextLine
        add(.html, startLine, nextLine)
        return true
    }

    // MARK: 标题和段落

    func heading(_ startLine: Int, _ silent: Bool) -> Bool {
        let start = first(startLine)
        var max = eMarks[startLine]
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
        pieces.append(Piece(start: from, end: to, padding: 0))
        add(.heading(level), startLine, line, pieces: pieces.count - 1)
        return true
    }

    func lheading(_ startLine: Int, _ endLine: Int) -> Bool {
        guard !isCode(startLine) else { return false }
        let oldParent = parentType
        parentType = .paragraph
        defer { parentType = oldParent }
        var level = 0, nextLine = startLine + 1
        while nextLine < endLine, !isEmpty(nextLine) {
            if sCount[nextLine] - blkIndent > 3 { nextLine += 1; continue }
            if sCount[nextLine] >= blkIndent {
                let pos = first(nextLine), marker = src[pos]
                if marker == 45 || marker == 61, skipSpaces(skipChars(pos, marker)) >= eMarks[nextLine] {
                    level = marker == 61 ? 1 : 2
                    break
                }
            }
            if sCount[nextLine] < 0 { nextLine += 1; continue }
            if terminates(.paragraph, nextLine, endLine) { break }
            nextLine += 1
        }
        // 接着的 `paragraph` 要找的是同一个地方，不再找一遍
        paragraphEnd = (startLine, endLine, nextLine)
        guard level > 0 else { return false }
        let from = pieces.count
        addTrimmedLines(startLine, nextLine)
        line = nextLine + 1
        add(.heading(level), startLine, line, pieces: from)
        return true
    }

    private var paragraphEnd = (start: -1, limit: -1, end: -1)

    func paragraph(_ startLine: Int, _ endLine: Int) -> Bool {
        precondition(paragraphEnd.start == startLine && paragraphEnd.limit == endLine)
        line = paragraphEnd.end
        let from = pieces.count
        addTrimmedLines(startLine, line)
        add(.paragraph, startLine, line, pieces: from)
        return true
    }

    // MARK: 公式

    static let bareEnvironments: Set<String> = [
        "equation", "equation*", "align", "align*", "aligned", "alignat", "alignat*", "gather", "gather*", "gathered", "multline",
        "multline*", "eqnarray", "eqnarray*", "flalign", "flalign*", "split", "cases", "dcases", "rcases", "matrix", "pmatrix", "bmatrix",
        "Bmatrix", "vmatrix", "Vmatrix", "CD", "subequations", "empheq",
    ]

    func mathBlock(_ startLine: Int, _ endLine: Int, _ silent: Bool) -> Bool {
        let start = first(startLine), a = char(start)
        guard a == 36 || a == 92, start < eMarks[startLine], !isCode(startLine) else { return false }
        let isDollars = a == 36
        if char(start + 1) == (isDollars ? 36 : 91) {
            if isDollars, mathClosers.contains(startLine) { return false }
            if let failed = isDollars ? failedDollars : failedBracket, startLine >= failed.from, startLine < failed.to,
               blkIndent == failed.indent, endLine == failed.end { return false }
            let close: UInt16 = isDollars ? 36 : 93
            var nextLine = startLine, found = -1
            while nextLine < endLine {
                if nextLine > startLine, sCount[nextLine] < blkIndent { break }
                var pos = first(nextLine) + (nextLine == startLine ? 2 : 0)
                while pos + 1 < eMarks[nextLine] {
                    if src[pos] == a, src[pos + 1] == close { found = pos; break }
                    pos += src[pos] == 92 ? 2 : 1
                }
                if found >= 0 { break }
                nextLine += 1
            }
            func isBlank(_ from: Int, _ to: Int) -> Bool { from >= to || (from..<to).allSatisfy { isJSSpace(src[$0]) } }
            if found < 0 || !isBlank(found + 2, eMarks[nextLine]) || nextLine == startLine && isBlank(start + 2, found) {
                if isDollars, found >= 0, found == first(nextLine) { mathClosers.insert(nextLine) }
                let failed = FailedMath(from: startLine, to: nextLine, indent: blkIndent, end: endLine)
                if isDollars { failedDollars = failed } else { failedBracket = failed }
                return false
            }
            if silent { return true }
            line = nextLine + 1
            add(.math, startLine, line)
            return true
        }
        guard hasPrefix("\\begin{", at: start, limit: eMarks[startLine]) else { return false }
        var end = start + 7
        while end < eMarks[startLine], isLetter(src[end]) || src[end] == 42 { end += 1 }
        guard end < eMarks[startLine], src[end] == 125 else { return false }
        let name = src[start + 7..<end]
        guard Self.bareEnvironments.contains(String(decoding: name, as: UTF16.self)) else { return false }
        var nextLine = startLine
        while nextLine < endLine {
            if nextLine > startLine, sCount[nextLine] < blkIndent { return false }
            let limit = eMarks[nextLine]
            var pos = first(nextLine)
            while pos < limit {
                if hasPrefix("\\end{", at: pos, limit: limit), pos + 5 + name.count < limit,
                   src[pos + 5..<pos + 5 + name.count].elementsEqual(name), src[pos + 5 + name.count] == 125 {
                    if silent { return true }
                    line = nextLine + 1
                    add(.math, startLine, line)
                    return true
                }
                pos += 1
            }
            nextLine += 1
        }
        return false
    }
}
