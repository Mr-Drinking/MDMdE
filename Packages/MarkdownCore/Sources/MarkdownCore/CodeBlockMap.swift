// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 整篇文档里「不做行内解析」的区间（已闭合的 YAML 头、围栏代码块、缩进代码块、独占几行的公式），
// 以及文本改动之后哪些地方要重新套样式。
// 坐标一律是 UTF-16 偏移，与 NSString、NSRange、NSTextStorage 一致。

import Foundation

/// 一次文本改动。`range` 是改动之后、新文本里被替换进来的那一段；`changeInLength` 是整篇长度的变化。
/// 两者的含义与 NSTextStorage 的 `editedRange`、`changeInLength` 相同。
public struct TextEdit: Equatable, Sendable {
    public var range: NSRange
    public var changeInLength: Int

    public init(range: NSRange, changeInLength: Int) {
        self.range = range
        self.changeInLength = changeInLength
    }

    /// 从 `old` 变成 `new`，差在哪一段：去掉两头一样的，剩下的那一段。两篇一样时是 nil。不把代理对（emoji、扩展区汉字）从中间切开。
    public init?(from old: String, to new: String) {
        let old = old as NSString, new = new as NSString, shorter = min(old.length, new.length)
        var prefix = 0
        while prefix < shorter, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        if prefix > 0, prefix < shorter, UTF16.isLeadSurrogate(old.character(at: prefix - 1)) { prefix -= 1 }
        var suffix = 0
        while suffix < shorter - prefix, old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        if suffix > 0, suffix < shorter - prefix, UTF16.isTrailSurrogate(old.character(at: old.length - suffix)) { suffix -= 1 }
        self.init(range: NSRange(location: prefix, length: new.length - prefix - suffix), changeInLength: new.length - old.length)
        if range.length == 0, oldRange.length == 0 { return nil }
    }

    /// 改动之前的文本里，被替换掉的那一段。
    public var oldRange: NSRange { NSRange(location: range.location, length: range.length - changeInLength) }

    /// 改动之前的文本里，被替换掉的那一段的终点。
    var oldEnd: Int { NSMaxRange(range) - changeInLength }

    /// 先发生 self、再发生 next，合成一次改动。范围取两者的并集：宁可多算，不能少算。
    /// 输入法组字时，一个词提交之前会有好几次改动，要合起来判断。
    public func followed(by next: TextEdit) -> TextEdit {
        let lower = min(next.mapStart(range.location), next.range.location)
        let upper = max(next.mapEnd(NSMaxRange(range)), NSMaxRange(next.range))
        return TextEdit(range: NSRange(location: lower, length: upper - lower),
                        changeInLength: changeInLength + next.changeInLength)
    }

    /// 把改动之前的一个区间起点换算到改动之后。落在被替换掉的那段里的，夹到改动的起点。
    func mapStart(_ position: Int) -> Int {
        if position >= oldEnd { return position + changeInLength }
        return min(position, range.location)
    }

    /// 把改动之前的一个区间终点换算到改动之后。落在被替换掉的那段里的，夹到改动的终点。
    func mapEnd(_ position: Int) -> Int {
        if position <= range.location { return position }
        if position >= oldEnd { return position + changeInLength }
        return NSMaxRange(range)
    }
}

/// 整篇文档里「不做行内解析」的区间：已闭合的 YAML 头、围栏代码块、缩进代码块与独占几行的公式，按位置排好序。
/// 公式照预览认（`MathRules`）：`$$…$$`、`\[…\]`、不带 `$` 的 `\begin{…}`，没有收尾的不算。围栏照 CommonMark，没闭合的一直到文末。
/// 标记按码元认，不按 `Character`：后面跟着组合附加符号（U+0301、U+FE0F、U+200D）的照样是标记，U+1FEF 不是反引号。
/// CommonMark 和预览用的 markdown-it 都按码位看，编辑器里哪些算代码这样才和预览一致。
public struct CodeBlockMap: Equatable, Sendable {
    public enum BlockKind: Equatable, Sendable {
        case frontmatter
        case fencedCode
        case indentedCode
        case mathBlock
    }

    public struct Entry: Equatable, Sendable {
        public let range: NSRange
        public let kind: BlockKind
        /// 开头、结尾的标记，其余都是内容：围栏、YAML 头的 `---` 是一整行，公式只有 `$$`、`\[`、`\]`。
        /// 缩进代码块、`\begin{…}` 没有；没闭合的没有结尾。
        var opening, closing: NSRange?
    }

    public private(set) var entries: [Entry] = []
    /// 文末是否存在未闭合的围栏代码块（用于区分文末空行是否仍在块内）。
    public private(set) var isUnclosedAtEnd: Bool = false
    public var ranges: [NSRange] { entries.map(\.range) }

    public init(text: String) {
        self.init(utf16Units: text.utf16Units)
    }

    /// 每改一次字，整篇都要重认一遍，所以只看码元，不逐行建字符串。
    init(utf16Units units: [UInt16]) {
        let totalLength = units.count
        guard totalLength > 0 else { return }

        var location = 0

        // 1. 仅识别已闭合的文首 YAML Frontmatter（第 0 行无缩进的 `---`，且后续存在无缩进的 `---` 或 `...`）
        let firstLine = Line(units, at: 0)
        if Self.isExactUnindentedMarker(firstLine, marker: "-") {
            var scanLoc = NSMaxRange(firstLine.range)
            var closing: NSRange?
            while scanLoc < totalLength {
                let line = Line(units, at: scanLoc)
                if Self.isExactUnindentedMarker(line, marker: "-") || Self.isExactUnindentedMarker(line, marker: ".") {
                    closing = line.range
                    break
                }
                scanLoc = NSMaxRange(line.range)
            }
            if let closing {
                location = NSMaxRange(closing)
                entries.append(Entry(range: NSRange(location: 0, length: location), kind: .frontmatter, opening: firstLine.range, closing: closing))
            }
        }

        // 2. 扫描围栏代码块、公式与 4 空格/Tab 缩进代码块
        var fenceStart: Int?, opening = NSRange()
        var fenceMarker: Unicode.Scalar = "`", fenceLength = 0
        /// 从这个位置往后才可能是公式的开头，前面的往下找过了。许多个不收尾的凑在一起，也不用每个都从头找到底
        var mathSearchStart: [MathRules.BlockOpener: Int] = [:]

        var indentedStart: Int?
        var indentedLastNonBlankEnd: Int?

        var canInterruptWithIndented = true
        var inListContext = false

        func flushIndentedIfNeeded() {
            if let start = indentedStart, let end = indentedLastNonBlankEnd, end > start {
                entries.append(Entry(range: NSRange(location: start, length: end - start), kind: .indentedCode))
            }
            indentedStart = nil
            indentedLastNonBlankEnd = nil
        }

        while location < totalLength {
            let line = Line(units, at: location)
            let lineRange = line.range, indentCols = line.indentCols

            if let start = fenceStart {
                if indentCols <= 3 {
                    let run = line.run(of: fenceMarker)
                    if run >= fenceLength && line.isBlank(from: run) {
                        entries.append(Entry(
                            range: NSRange(location: start, length: NSMaxRange(lineRange) - start), kind: .fencedCode, opening: opening, closing: lineRange
                        ))
                        fenceStart = nil
                        canInterruptWithIndented = true
                        inListContext = false
                    }
                }
                location = NSMaxRange(lineRange)
                continue
            }

            if line.isBlank(from: 0) {
                // 缩进代码块内部允许夹空行，等待后续缩进行决定是否把末尾空行裁剪
                canInterruptWithIndented = true
                location = NSMaxRange(lineRange)
                continue
            }

            // 如果正在收集缩进代码块，遇到 >= 4 列的行继续延伸；否则先结算缩进代码块
            if indentedStart != nil {
                if indentCols >= 4 {
                    indentedLastNonBlankEnd = NSMaxRange(lineRange)
                    location = NSMaxRange(lineRange)
                    continue
                } else {
                    flushIndentedIfNeeded()
                }
            }

            // 围栏代码块（0–3 空格缩进；反引号围栏的 info string 不能包含反引号）
            if indentCols <= 3, let marker = line[0], marker == "`" || marker == "~" {
                let run = line.run(of: marker)
                if run >= 3 && !(marker == "`" && (run..<line.count).contains { line[$0] == "`" }) {
                    fenceMarker = marker
                    fenceLength = run
                    fenceStart = lineRange.location
                    opening = lineRange
                    canInterruptWithIndented = false
                    inListContext = false
                    location = NSMaxRange(lineRange)
                    continue
                }
            }

            // 公式（0–3 空格缩进），可以紧接在段落后面
            if indentCols <= 3, let opener = Self.mathOpener(of: line), location >= mathSearchStart[opener, default: 0] {
                switch Self.mathBlock(startingWith: opener, at: line, in: units) {
                case .found(let entry):
                    entries.append(entry)
                    canInterruptWithIndented = true
                    inListContext = false
                    location = NSMaxRange(entry.range)
                    continue
                case .notFound(let next):
                    mathSearchStart[opener] = next
                }
            }

            // 缩进代码块（>= 4 列缩进，且不能打断普通段落，也不能误把嵌套列表项当成缩进代码块）
            if indentCols >= 4, canInterruptWithIndented {
                if !(inListContext && Self.looksLikeListMarker(line)) {
                    indentedStart = lineRange.location
                    indentedLastNonBlankEnd = NSMaxRange(lineRange)
                    inListContext = false
                    location = NSMaxRange(lineRange)
                    continue
                }
            }

            // 更新段落 / 列表状态，决定下一行若出现 4 空格能否开缩进代码块
            if indentCols <= 3 && Self.isBlockBoundaryLine(line) {
                canInterruptWithIndented = true
                inListContext = Self.looksLikeListMarker(line)
            } else if inListContext && Self.looksLikeListMarker(line) {
                canInterruptWithIndented = true
            } else {
                canInterruptWithIndented = false
                if indentCols == 0 {
                    inListContext = false
                }
            }

            location = NSMaxRange(lineRange)
        }

        flushIndentedIfNeeded()
        // 未闭合的围栏一直延伸到文末
        if let start = fenceStart {
            isUnclosedAtEnd = true
            entries.append(Entry(range: NSRange(location: start, length: totalLength - start), kind: .fencedCode, opening: opening))
        }
    }

    // MARK: - 行解析辅助

    /// 一行：在全文里的区间（连同断行）、缩进占几列（算法同 `leadingIndentColumns`）、缩进以后到行尾有几个码元。要看哪个码元再去取。
    private struct Line {
        let range: NSRange, indentCols: Int, count: Int
        private let units: [UInt16], first: Int

        /// 分行照 `NSString.lineRange`。`LineIndex` 只认 LF、CR、CRLF，要和预览的行号一致，两边口径不要合成一个。
        init(_ units: [UInt16], at start: Int) {
            var end = start, cols = 0
            while end < units.count, units[end] == 0x20 || units[end] == 0x09 {
                cols += units[end] == 0x20 ? 1 : 4 - (cols % 4)
                end += 1
            }
            (self.units, first, indentCols) = (units, end, cols)
            scan: while end < units.count {
                switch units[end] {
                case 0x0A, 0x0D, 0x85, 0x2028, 0x2029: break scan
                default: end += 1
                }
            }
            var next = min(end + 1, units.count)
            if next < units.count, units[end] == 0x0D, units[next] == 0x0A { next += 1 }
            // LF、CR 不算在行里；U+0085、U+2028、U+2029 留在行里，以它们结尾的不是空行，也不是闭合的围栏
            if end < units.count, units[end] > 0x0D { end = next }
            count = end - first
            range = NSRange(location: start, length: next - start)
        }

        /// 缩进以后的第 `offset` 个码元，不在这一行里就是 nil。代理项什么标记都不是，当成 U+FFFD。
        subscript(offset: Int) -> Unicode.Scalar? {
            offset >= 0 && offset < count ? Unicode.Scalar(units[first + offset]) ?? "\u{FFFD}" : nil
        }

        /// 从缩进以后第 `offset` 个码元起的 `$$`、`\[`、`\]`，在全文里的区间。
        func marker(at offset: Int) -> NSRange { NSRange(location: first + offset, length: 2) }

        /// 从第 `offset` 个码元起，是不是正好写着 `other`。
        func starts(with other: some Collection<UInt16>, at offset: Int) -> Bool {
            offset + other.count <= count && units[(first + offset)...].starts(with: other)
        }

        /// 有没有写着 `tag`。逐个比之前先比头一个码元，长文里快得多。
        func contains(_ tag: [UInt16]) -> Bool {
            var index = 0
            while index + tag.count <= count {
                if units[first + index] == tag[0], starts(with: tag, at: index) { return true }
                index += 1
            }
            return false
        }

        /// 从第 `offset` 个码元起，头一个没转义的 `marker` 在哪儿。反斜杠连着后面那个字一起跳过，`marker` 自己可以是反斜杠开头的。
        func firstUnescaped(_ marker: (UInt16, UInt16), from offset: Int) -> Int? {
            var index = offset
            while index + 1 < count {
                let unit = units[first + index]
                if unit == marker.0, units[first + index + 1] == marker.1 { return index }
                index += unit == 0x5C ? 2 : 1
            }
            return nil
        }

        /// 这一截都是空白，口径同预览。
        func isTrimmed(_ offsets: Range<Int>) -> Bool {
            offsets.allSatisfy { self[$0].map(MathRules.isTrimmed) ?? true }
        }

        /// 缩进以后连着几个 `marker`。
        func run(of marker: Unicode.Scalar) -> Int {
            (0..<count).first { self[$0] != marker } ?? count
        }

        /// 从第 `offset` 个码元到行尾只有空格和 Tab。
        func isBlank(from offset: Int) -> Bool {
            (offset..<count).allSatisfy { self[$0] == " " || self[$0] == "\t" }
        }
    }

    /// 没有缩进，正好三个 `marker`，后面只有空格和 Tab。
    private static func isExactUnindentedMarker(_ line: Line, marker: Unicode.Scalar) -> Bool {
        line.indentCols == 0 && line.run(of: marker) == 3 && line.isBlank(from: 3)
    }

    /// 行首缩进占几列：空格算 1 列，Tab 补到 4 的倍数。
    static func leadingIndentColumns(_ line: String) -> Int {
        var cols = 0
        for s in line.unicodeScalars {
            if s == " " { cols += 1 }
            else if s == "\t" { cols += 4 - (cols % 4) }
            else { break }
        }
        return cols
    }

    private static func looksLikeListMarker(_ line: Line) -> Bool {
        var digits = 0
        while digits < 10, let digit = line[digits], ("0"..."9").contains(digit) { digits += 1 }
        switch (digits, line[digits]) {
        case (0, "-"), (0, "*"), (0, "+"), (1...9, "."), (1...9, ")"):   // 序号最多 9 位，上面数到第 10 个就停
            return line[digits + 1] == " " || line[digits + 1] == "\t"
        default: return false
        }
    }

    private static func isBlockBoundaryLine(_ line: Line) -> Bool {
        if looksLikeListMarker(line) { return true }
        let level = line.run(of: "#")
        if (1...6).contains(level), line[level] == nil || line[level] == " " || line[level] == "\t" { return true }
        return line[0] == ">" || InlineParser.isThematicBreak((0..<line.count).lazy.map { line[$0]! })
    }

    // MARK: - 公式

    private enum MathSearch {
        case found(Entry)
        /// 不算公式。同样的开头要到这个位置往后才可能算。
        case notFound(next: Int)
    }

    /// 这一行是不是公式的开头。
    private static func mathOpener(of line: Line) -> MathRules.BlockOpener? {
        switch (line[0], line[1]) {
        case ("$", "$"): return .dollars
        case ("\\", "["): return .bracket
        case ("\\", "b"):
            let head = "\\begin{", names = MathRules.bareEnvironments
            guard line.starts(with: head.utf16, at: 0) else { return nil }
            return names.first { line.starts(with: "\($0)}".utf16, at: head.utf16.count) }.map(MathRules.BlockOpener.environment)
        default: return nil
        }
    }

    /// 从 `line` 起往下找收尾。`$$`、`\[` 找头一个没转义的，它后面到行尾没有别的字才算独占几行；还有字的整段交给行内。
    private static func mathBlock(startingWith opener: MathRules.BlockOpener, at line: Line, in units: [UInt16]) -> MathSearch {
        let start = line.range.location
        func entry(to end: Int, opening: NSRange? = nil, closing: NSRange? = nil) -> MathSearch {
            .found(Entry(range: NSRange(location: start, length: end - start), kind: .mathBlock, opening: opening, closing: closing))
        }
        let closer: (UInt16, UInt16), endTag: [UInt16]
        switch opener {
        case .dollars: (closer, endTag) = ((0x24, 0x24), [])
        case .bracket: (closer, endTag) = ((0x5C, 0x5D), [])
        case .environment(let name): (closer, endTag) = ((0, 0), Array("\\end{\(name)}".utf16))
        }
        var current = line
        while true {
            let isFirst = current.range.location == start, next = NSMaxRange(current.range)
            if !endTag.isEmpty {
                if current.contains(endTag) { return entry(to: next) }
            } else if let close = current.firstUnescaped(closer, from: isFirst ? 2 : 0) {
                let isLast = current.isTrimmed(close + 2..<current.count), isEmpty = isFirst && current.isTrimmed(2..<close)
                if isLast, !isEmpty { return entry(to: next, opening: line.marker(at: 0), closing: current.marker(at: close)) }
                // `$$` 两头一样：放在行首的收尾是上面那个的，不能又当成新的开头
                return .notFound(next: isFirst || opener == .dollars && close == 0 ? next : current.range.location)
            }
            guard next < units.count else { return .notFound(next: .max) }
            current = Line(units, at: next)
        }
    }

    /// 这个位置是否在代码块或 YAML 头里。
    public func isCode(at location: Int) -> Bool {
        range(containing: location) != nil
    }

    /// 包含这个位置的代码块（或 YAML 头）的区间；不在任何代码块里返回 nil。区间按位置有序，二分查找。
    public func range(containing location: Int) -> NSRange? {
        entry(containing: location)?.range
    }

    public func entry(containing location: Int) -> Entry? {
        var low = 0
        var high = entries.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let entry = entries[mid]
            if location < entry.range.location {
                high = mid - 1
            } else if location >= NSMaxRange(entry.range) {
                low = mid + 1
            } else {
                return entry
            }
        }
        return nil
    }

    /// 文本改动之后，哪一段文字「是不是代码、是不是标记」可能和改动之前不同，需要重新套样式；没有返回 nil。
    public func restyleRange(comparedTo previous: CodeBlockMap, edit: TextEdit) -> NSRange? {
        // 起止没变，内容也可能变成标记：删掉开头那一行，下一行接着当开头；开头少一个反引号，文末那一行就算闭合了
        struct Block: Equatable { let start, end: Int, openingEnd: Int?, isClosed: Bool }
        let mapped = previous.entries.map { entry -> Block in
            let start = edit.mapStart(entry.range.location)
            return Block(
                start: start, end: max(start, edit.mapEnd(NSMaxRange(entry.range))),
                openingEnd: entry.opening.map { edit.mapEnd(NSMaxRange($0)) }, isClosed: entry.closing != nil
            )
        }
        let current = entries.map {
            Block(start: $0.range.location, end: NSMaxRange($0.range), openingEnd: $0.opening.map(NSMaxRange), isClosed: $0.closing != nil)
        }
        if mapped == current { return nil }

        var head = 0
        while head < mapped.count, head < current.count, mapped[head] == current[head] { head += 1 }
        var mappedTail = mapped.count - 1
        var currentTail = current.count - 1
        while mappedTail >= head, currentTail >= head, mapped[mappedTail] == current[currentTail] {
            mappedTail -= 1
            currentTail -= 1
        }
        var changed: [Block] = []
        if head <= mappedTail { changed += mapped[head...mappedTail] }
        if head <= currentTail { changed += current[head...currentTail] }
        guard var lower = changed.map(\.start).min(), var highest = changed.map(\.end).max() else { return nil }

        // 起点没变、只是尾部伸长或缩短的同一个代码块，改动之前的内容归属没变，不从块的起点整块重套，从改动处起。
        // 缩进代码块隔着空行接上、断开下一段时，变的是中间那几行，从新旧两个结尾里靠前的那个起。
        // 整块新出现或消失的（闭合、拆掉 YAML 头），还是从块的起点（含第 0 行）起全段重套。
        if head <= mappedTail, head <= currentTail, mapped[head].start == current[head].start, lower < edit.range.location {
            lower = min(edit.range.location, mapped[head].end, current[head].end)
        }
        // 起止、闭没闭合都一样，只是开头那一行变长变短、换了一行（在围栏末尾回车），再下面的内容没变，到开头为止。
        if head == mappedTail, head == currentTail, mapped[head].start == current[head].start, mapped[head].end == current[head].end,
           mapped[head].isClosed == current[head].isClosed {
            highest = max(mapped[head].openingEnd ?? 0, current[head].openingEnd ?? 0)
        }
        guard highest > lower else { return nil }
        return NSRange(location: lower, length: highest - lower)
    }
}
