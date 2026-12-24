// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 整篇文档里「不做行内解析」的区间（已闭合的 YAML 头、围栏代码块、缩进代码块、`$$` 块级公式），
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

/// 整篇文档里「不做行内解析」的区间：已闭合的 YAML 头、围栏代码块、缩进代码块与 `$$` 块级公式，按位置排好序。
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
    }

    public private(set) var entries: [Entry] = []
    /// 文末是否存在未闭合的围栏代码块或 `$$` 公式块（用于区分文末空行是否仍在块内）。
    public private(set) var isUnclosedAtEnd: Bool = false
    public var ranges: [NSRange] { entries.map(\.range) }

    public init(text: String) {
        let content = text as NSString
        let totalLength = content.length
        guard totalLength > 0 else { return }

        var location = 0

        // 1. 仅识别已闭合的文首 YAML Frontmatter（第 0 行无缩进的 `---`，且后续存在无缩进的 `---` 或 `...`）
        let firstLineRange = content.lineRange(for: NSRange(location: 0, length: 0))
        let firstRaw = Self.stripTrailingNewlines(content.substring(with: firstLineRange))
        if Self.isExactUnindentedMarker(firstRaw, marker: "---") {
            var scanLoc = NSMaxRange(firstLineRange)
            var foundCloseEnd: Int?
            while scanLoc < totalLength {
                let lr = content.lineRange(for: NSRange(location: scanLoc, length: 0))
                let raw = Self.stripTrailingNewlines(content.substring(with: lr))
                if Self.isExactUnindentedMarker(raw, marker: "---") || Self.isExactUnindentedMarker(raw, marker: "...") {
                    foundCloseEnd = NSMaxRange(lr)
                    break
                }
                scanLoc = NSMaxRange(lr)
            }
            if let closeEnd = foundCloseEnd {
                entries.append(Entry(range: NSRange(location: 0, length: closeEnd), kind: .frontmatter))
                location = closeEnd
            }
        }

        // 2. 扫描围栏代码块、`$$` 公式块与 4 空格/Tab 缩进代码块
        var fenceStart: Int?
        var fenceMarker = ""
        var fenceKind: BlockKind = .fencedCode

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
            let lineRange = content.lineRange(for: NSRange(location: location, length: 0))
            let rawLine = Self.stripTrailingNewlines(content.substring(with: lineRange))
            let indentCols = Self.leadingIndentColumns(rawLine)
            let isBlank = Self.isBlankLine(rawLine)
            let trimmedLeft = Self.dropLeadingSpacesAndTabs(rawLine)

            if let start = fenceStart {
                if fenceMarker == "$$" {
                    let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                    if Self.isClosingDollarFence(trimmed) {
                        entries.append(Entry(range: NSRange(location: start, length: NSMaxRange(lineRange) - start), kind: .mathBlock))
                        fenceStart = nil
                        canInterruptWithIndented = true
                        inListContext = false
                    }
                } else if indentCols <= 3,
                          let ch = fenceMarker.first,
                          trimmedLeft.hasPrefix(fenceMarker)
                {
                    let run = trimmedLeft.prefix(while: { $0 == ch }).count
                    let afterClose = trimmedLeft.dropFirst(run)
                    if run >= fenceMarker.count && afterClose.allSatisfy({ $0 == " " || $0 == "\t" }) {
                        entries.append(Entry(range: NSRange(location: start, length: NSMaxRange(lineRange) - start), kind: fenceKind))
                        fenceStart = nil
                        canInterruptWithIndented = true
                        inListContext = false
                    }
                }
                location = NSMaxRange(lineRange)
                continue
            }

            if isBlank {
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
            if indentCols <= 3, (trimmedLeft.hasPrefix("```") || trimmedLeft.hasPrefix("~~~")) {
                let marker = trimmedLeft.first!
                let run = trimmedLeft.prefix(while: { $0 == marker }).count
                let info = trimmedLeft.dropFirst(run)
                if !(marker == "`" && info.contains("`")) {
                    fenceMarker = String(repeating: marker, count: run)
                    fenceKind = .fencedCode
                    fenceStart = lineRange.location
                    canInterruptWithIndented = false
                    inListContext = false
                    location = NSMaxRange(lineRange)
                    continue
                }
            }

            // 块级公式（0–3 空格缩进，`$$` 开头）
            if indentCols <= 3, trimmedLeft.hasPrefix("$$") {
                let trimmed = trimmedLeft.trimmingCharacters(in: .whitespaces)
                if Self.isSingleLineDollarBlock(trimmed) {
                    entries.append(Entry(range: lineRange, kind: .mathBlock))
                    canInterruptWithIndented = true
                    inListContext = false
                } else {
                    fenceMarker = "$$"
                    fenceKind = .mathBlock
                    fenceStart = lineRange.location
                    canInterruptWithIndented = false
                    inListContext = false
                }
                location = NSMaxRange(lineRange)
                continue
            }

            // 缩进代码块（>= 4 列缩进，且不能打断普通段落，也不能误把嵌套列表项当成缩进代码块）
            if indentCols >= 4, canInterruptWithIndented {
                if !(inListContext && Self.looksLikeListMarker(trimmedLeft)) {
                    indentedStart = lineRange.location
                    indentedLastNonBlankEnd = NSMaxRange(lineRange)
                    inListContext = false
                    location = NSMaxRange(lineRange)
                    continue
                }
            }

            // 更新段落 / 列表状态，决定下一行若出现 4 空格能否开缩进代码块
            if indentCols <= 3 && Self.isBlockBoundaryLine(trimmedLeft) {
                canInterruptWithIndented = true
                inListContext = Self.looksLikeListMarker(trimmedLeft)
            } else if inListContext && Self.looksLikeListMarker(trimmedLeft) {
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
        // 未闭合的围栏（或 $$ 块）一直延伸到文末
        if let start = fenceStart {
            isUnclosedAtEnd = true
            entries.append(Entry(range: NSRange(location: start, length: totalLength - start), kind: fenceKind))
        }
    }

    // MARK: - 行解析辅助

    private static func stripTrailingNewlines(_ line: String) -> String {
        var scalars = Substring.UnicodeScalarView(line.unicodeScalars)
        while let last = scalars.last, last == "\n" || last == "\r" {
            scalars = scalars.dropLast()
        }
        return String(scalars)
    }

    private static func isExactUnindentedMarker(_ rawWithoutNewline: String, marker: String) -> Bool {
        guard rawWithoutNewline.hasPrefix(marker) else { return false }
        let rest = rawWithoutNewline.dropFirst(marker.count)
        return rest.allSatisfy { $0 == " " || $0 == "\t" }
    }

    private static func isBlankLine(_ rawWithoutNewline: String) -> Bool {
        rawWithoutNewline.unicodeScalars.allSatisfy { $0 == " " || $0 == "\t" }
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

    private static func dropLeadingSpacesAndTabs(_ rawWithoutNewline: String) -> Substring {
        rawWithoutNewline.drop(while: { $0 == " " || $0 == "\t" })
    }

    private static func looksLikeListMarker(_ trimmedLeft: Substring) -> Bool {
        if let f = trimmedLeft.first, f == "-" || f == "*" || f == "+" {
            let next = trimmedLeft.dropFirst().first
            return next == " " || next == "\t"
        }
        let digits = trimmedLeft.prefix(while: { $0.isASCII && $0.isNumber })
        if !digits.isEmpty, digits.count <= 9 {
            let after = trimmedLeft.dropFirst(digits.count)
            if let d = after.first, d == "." || d == ")" {
                let next = after.dropFirst().first
                return next == " " || next == "\t"
            }
        }
        return false
    }

    private static func isBlockBoundaryLine(_ trimmedLeft: Substring) -> Bool {
        if looksLikeListMarker(trimmedLeft) { return true }
        if trimmedLeft.hasPrefix("#") {
            let level = trimmedLeft.prefix(while: { $0 == "#" }).count
            let after = trimmedLeft.dropFirst(level)
            if level <= 6 && (after.isEmpty || after.first == " " || after.first == "\t") { return true }
        }
        if trimmedLeft.hasPrefix(">") { return true }
        return InlineParser.isThematicBreak(trimmedLeft.unicodeScalars)
    }

    /// 独立一行的 `$$ ... $$` 公式块（不含 `$$$$` 空块或被反斜杠转义的 `\$$`）。
    private static func isSingleLineDollarBlock(_ trimmedLine: String) -> Bool {
        guard trimmedLine.count > 4, trimmedLine.hasPrefix("$$"), trimmedLine.hasSuffix("$$") else { return false }
        let beforeClose = trimmedLine.dropLast(2)
        return !hasOddTrailingBackslashes(beforeClose)
    }

    private static func isClosingDollarFence(_ trimmedLine: String) -> Bool {
        guard trimmedLine.hasSuffix("$$") else { return false }
        let beforeClose = trimmedLine.dropLast(2)
        return !hasOddTrailingBackslashes(beforeClose)
    }

    private static func hasOddTrailingBackslashes<S: StringProtocol>(_ text: S) -> Bool {
        var count = 0
        for scalar in text.unicodeScalars.reversed() {
            if scalar == "\\" { count += 1 } else { break }
        }
        return (count & 1) == 1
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

    /// 文本改动之后，哪一段文字「是不是代码」可能和改动之前不同，需要重新套样式；没有返回 nil。
    public func restyleRange(comparedTo previous: CodeBlockMap, edit: TextEdit) -> NSRange? {
        let mapped = previous.entries.map { entry -> NSRange in
            let start = edit.mapStart(entry.range.location)
            let end = max(start, edit.mapEnd(NSMaxRange(entry.range)))
            return NSRange(location: start, length: end - start)
        }
        let currentRanges = ranges
        if mapped == currentRanges { return nil }

        var head = 0
        while head < mapped.count, head < currentRanges.count, mapped[head] == currentRanges[head] { head += 1 }
        var mappedTail = mapped.count - 1
        var currentTail = currentRanges.count - 1
        while mappedTail >= head, currentTail >= head, mapped[mappedTail] == currentRanges[currentTail] {
            mappedTail -= 1
            currentTail -= 1
        }
        var changed: [NSRange] = []
        if head <= mappedTail { changed += mapped[head...mappedTail] }
        if head <= currentTail { changed += currentRanges[head...currentTail] }
        guard let lowest = changed.map(\.location).min(), let highest = changed.map(NSMaxRange).max() else { return nil }

        // 若变更首段是「起点未变、仅尾部伸长或缩短的同一个代码块」，改动之前的内容并未改变归属，不必从块起点整块重套。
        // 但新旧两个结尾里靠前的那一行要重绘，所以从它的最后一个码元起算（碰到这一段，内容存储就会重新生成它）：
        //   · 缩短：新结尾落在编辑位置之前或正好在那里，新末行要加上下圆角；
        //   · 伸长：旧末行完好（旧结尾不在改动范围里）时，它要去掉下圆角。缩进代码块隔着空行接上下一段时，
        //     中间的空行也从这里起被盖住。旧末行本身被改掉（删掉闭合围栏）时不用，改动处起算就够了。
        // 若是整块新出现或消失（如闭合/破坏 YAML 头），必须从 lowest（含第 0 行）起全段重套。
        let lower: Int
        if head <= mappedTail,
           head <= currentTail,
           mapped[head].location == currentRanges[head].location,
           mapped[head].location < edit.range.location
        {
            let mappedEnd = NSMaxRange(mapped[head])
            let newEnd = NSMaxRange(currentRanges[head])
            let previousEnd = NSMaxRange(previous.entries[head].range)
            let boundary: Int?
            if newEnd < mappedEnd {
                boundary = newEnd <= edit.range.location ? newEnd : nil
            } else {
                boundary = previousEnd <= edit.range.location ? mappedEnd : nil
            }
            if let boundary, boundary > mapped[head].location {
                lower = boundary - 1
            } else {
                lower = max(lowest, edit.range.location)
            }
        } else {
            lower = lowest
        }
        guard highest > lower else { return nil }
        return NSRange(location: lower, length: highest - lower)
    }
}
