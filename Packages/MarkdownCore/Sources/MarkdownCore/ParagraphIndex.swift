// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 旁路段落结构索引（ADR-002）：
// 严格遵守「文本存储只放纯文本」，不向 NSTextStorage 写自定义属性。
// 内部组合：全篇 CodeBlockMap + UTF-16 行起始索引 LineIndex + 按段缓存的 ParsedParagraph
// （支持跨行软换行强调 `**a\nb**` 与 Setext 标题 `===` / `---`）。

import Foundation

/// UTF-16 行起始偏移索引。按 UTF-16 码元扫描 `\n`、`\r\n` 与独立 `\r`，线性构建、二分查找。
public struct LineIndex: Equatable, Sendable {
    /// 每行起始的 UTF-16 偏移（下标即从 0 数的行号）。
    public private(set) var lineStarts: [Int]

    public var lineCount: Int { lineStarts.count }

    public init(text: String) {
        self.init(utf16Units: text.utf16Units)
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

/// 编辑器旁路结构索引：跨段代码块区间 + 行号索引 + 按段落缓存的行内结构。
/// 非 UIKit 纯值类型，可在任何线程构建和单测。
public struct ParagraphIndex: Sendable {
    public private(set) var codeBlocks: CodeBlockMap
    public private(set) var lineIndex: LineIndex

    private struct CacheEntry: Sendable {
        let text: String
        let codeMarkers: [NSRange]?
        let contextKey: Int
        let parsed: ParsedParagraph
    }

    private var utf16Units: [UInt16]
    private var cache: [Int: CacheEntry] = [:]
    private static let maxCacheEntries = 2000
    /// 记录上一轮编辑前受多行段落/Setext 标题影响、经本次编辑坐标映射后的区间，
    /// 防止删除 `===` 或拆开 `**a\nb**` 后因编辑后变成普通单行段而漏掉前置行重套。
    private var pendingPreEditDirtyRange: NSRange?

    public init(text: String = "") {
        let units = text.utf16Units
        self.utf16Units = units
        self.codeBlocks = CodeBlockMap(utf16Units: units)
        self.lineIndex = LineIndex(utf16Units: units)
    }

    /// 重载整篇文档时调用。
    public mutating func reset(text: String) {
        let units = text.utf16Units
        utf16Units = units
        codeBlocks = CodeBlockMap(utf16Units: units)
        lineIndex = LineIndex(utf16Units: units)
        cache.removeAll(keepingCapacity: true)
        pendingPreEditDirtyRange = nil
    }

    /// 重套样式完成后清空前序多行段落提示，避免后续无关单行输入重复重套。
    public mutating func clearPendingRestyleHint() {
        pendingPreEditDirtyRange = nil
    }

    /// 文本存储发生改动后同步更新索引，并平移或局部失效段落缓存。
    public mutating func update(after edit: TextEdit, newText: String) {
        let units = newText.utf16Units
        let newLen = units.count

        // 先在旧文本索引上捕获可能被本次编辑破坏的多行段落或 Setext 标题区间，再映射到新文本坐标
        var mappedPending: NSRange?
        if let existing = pendingPreEditDirtyRange {
            let s = min(max(0, edit.mapStart(existing.location)), newLen)
            let e = min(max(s, edit.mapEnd(NSMaxRange(existing))), newLen)
            if e > s {
                mappedPending = NSRange(location: s, length: e - s)
            }
        }
        if !utf16Units.isEmpty {
            let oldLen = utf16Units.count
            let oldProbeStart = min(max(0, edit.range.location), oldLen - 1)
            let oldProbeEnd = min(max(oldProbeStart, edit.oldEnd), oldLen - 1)
            let oldStartLine = max(0, lineIndex.zeroBasedLine(atUTF16Offset: oldProbeStart) - 1)
            let oldEndLine = min(lineIndex.lineCount - 1, lineIndex.zeroBasedLine(atUTF16Offset: oldProbeEnd) + 1)
            if let oldSpan = adjacentMultiLineOrSetextRange(lines: oldStartLine...oldEndLine) {
                let s = min(max(0, edit.mapStart(oldSpan.location)), newLen)
                let e = min(max(s, edit.mapEnd(NSMaxRange(oldSpan))), newLen)
                if e > s {
                    let mapped = NSRange(location: s, length: e - s)
                    mappedPending = mappedPending.map { NSUnionRange($0, mapped) } ?? mapped
                }
            }
        }
        pendingPreEditDirtyRange = mappedPending

        utf16Units = units
        codeBlocks = CodeBlockMap(utf16Units: units)
        lineIndex = LineIndex(utf16Units: units)

        guard !cache.isEmpty else { return }
        let dirtyStart = edit.range.location
        let dirtyOldEnd = edit.oldEnd
        let delta = edit.changeInLength

        var nextCache: [Int: CacheEntry] = [:]
        nextCache.reserveCapacity(cache.count)
        for (loc, entry) in cache {
            let oldEnd = loc + entry.parsed.utf16Length
            if oldEnd <= dirtyStart {
                nextCache[loc] = entry
            } else if loc >= dirtyOldEnd {
                let shifted = loc + delta
                if shifted >= 0 {
                    nextCache[shifted] = entry
                }
            }
        }
        cache = nextCache
    }

    /// 计算需要重新向 TextKit 2 索取段落副本的最小 UTF-16 范围（含代码块切换、跨行段落、Setext 标题变化）。
    public func restyleRange(comparedTo previousCodeBlocks: CodeBlockMap, edit: TextEdit) -> NSRange? {
        var dirty = codeBlocks.restyleRange(comparedTo: previousCodeBlocks, edit: edit).map(includingAdjacentParagraphs)

        let totalLen = utf16Units.count
        guard totalLen > 0 else { return dirty }
        if let pending = pendingPreEditDirtyRange {
            let clipped = NSIntersectionRange(pending, NSRange(location: 0, length: totalLen))
            if clipped.length > 0 {
                dirty = dirty.map { NSUnionRange($0, clipped) } ?? clipped
            }
        }
        let probeStart = min(max(0, edit.range.location), totalLen - 1)
        let probeEnd = min(max(probeStart, NSMaxRange(edit.range)), totalLen - 1)
        let startLine = max(0, lineIndex.zeroBasedLine(atUTF16Offset: probeStart) - 1)
        let endLine = min(lineIndex.lineCount - 1, lineIndex.zeroBasedLine(atUTF16Offset: probeEnd) + 1)

        if let groupDirty = adjacentMultiLineOrSetextRange(lines: startLine...endLine) {
            dirty = dirty.map { NSUnionRange($0, groupDirty) } ?? groupDirty
        }
        return dirty
    }

    /// 公式整块出现、消失时，紧挨着的上一段、下一段不再和它分开，或者分开了：跨行的强调、公式配对会变，要一起重套。
    private func includingAdjacentParagraphs(_ range: NSRange) -> NSRange {
        func isPartOfParagraph(_ line: Int) -> Bool {
            let start = lineIndex.utf16Offset(forZeroBasedLine: line), text = lineText(forZeroBasedLine: line)
            return canStartGroup(text, at: start).allowed || !codeBlocks.isCode(at: start) && InlineParser.setextUnderlineLevel(of: text) != nil
        }
        // 24 行同 `paragraphContext`
        let first = lineIndex.zeroBasedLine(atUTF16Offset: range.location), last = lineIndex.zeroBasedLine(atUTF16Offset: NSMaxRange(range) - 1)
        var top = first, bottom = last
        while top > max(0, first - 24), isPartOfParagraph(top - 1) { top -= 1 }
        while bottom < min(lineIndex.lineCount - 1, last + 24), isPartOfParagraph(bottom + 1) { bottom += 1 }
        let start = top < first ? lineIndex.utf16Offset(forZeroBasedLine: top) : range.location
        let end = bottom > last ? lineEndUTF16(forZeroBasedLine: bottom) : NSMaxRange(range)
        return NSRange(location: start, length: end - start)
    }

    private func adjacentMultiLineOrSetextRange(lines: ClosedRange<Int>) -> NSRange? {
        var multiStart: Int?
        var multiEnd: Int?
        var line = lines.lowerBound
        while line <= lines.upperBound {
            if let ctx = paragraphContext(atLine: line) {
                // 仅当涉及多行段落组、Setext 标题或 Setext 下划线时才需要重套相邻行
                let touchesAdjacent = ctx.groupStartLine < ctx.groupEndLine
                    || ctx.setextLevel != nil
                    || ctx.isSetextUnderline
                if touchesAdjacent {
                    let gStart = lineIndex.utf16Offset(forZeroBasedLine: ctx.groupStartLine)
                    let gEnd = lineEndUTF16(forZeroBasedLine: ctx.groupEndLine)
                    multiStart = min(multiStart ?? gStart, gStart)
                    multiEnd = max(multiEnd ?? gEnd, gEnd)
                    if ctx.setextLevel != nil, ctx.groupEndLine + 1 < lineIndex.lineCount {
                        let uEnd = lineEndUTF16(forZeroBasedLine: ctx.groupEndLine + 1)
                        multiEnd = max(multiEnd ?? uEnd, uEnd)
                    }
                    line = ctx.groupEndLine + 1
                    continue
                }
            }
            line += 1
        }
        if let s = multiStart, let e = multiEnd, e > s {
            return NSRange(location: s, length: e - s)
        }
        return nil
    }

    /// 代码块里的某个段落，哪几截是标记（坐标相对段首）；不在代码块里返回 nil。
    private func codeMarkers(at location: Int, utf16Length: Int) -> [NSRange]? {
        guard let block = codeBlocks.entry(containing: location) else { return nil }
        let paragraph = NSRange(location: location, length: utf16Length)
        return [block.opening, block.closing].compactMap { $0 }
            .map { NSIntersectionRange($0, paragraph) }
            .filter { $0.length > 0 }
            .map { NSRange(location: $0.location - location, length: $0.length) }
    }

    /// 查询或懒解析单个段落的结构（按位置缓存，并校验文本、代码块的标记与跨行上下文）。
    public mutating func parsedParagraph(text: String, at location: Int) -> ParsedParagraph {
        let utf16Len = text.utf16.count
        let codeMarkers = codeMarkers(at: location, utf16Length: utf16Len)
        let ctx = codeMarkers == nil ? paragraphContext(atLocation: location, expectedLength: utf16Len) : nil
        let ctxKey = ctx?.signature ?? 0

        if let hit = cache[location], hit.codeMarkers == codeMarkers, hit.contextKey == ctxKey, hit.text == text {
            return hit.parsed
        }

        let parsed = buildParsedParagraph(text: text, location: location, codeMarkers: codeMarkers, context: ctx)
        if cache.count >= Self.maxCacheEntries {
            cache.removeAll(keepingCapacity: true)
        }
        cache[location] = CacheEntry(text: text, codeMarkers: codeMarkers, contextKey: ctxKey, parsed: parsed)
        return parsed
    }

    /// 供单元测试核对缓存命中与失效行为。
    public var cachedParagraphCount: Int { cache.count }

    // MARK: - 跨行段落组与 Setext 标题辅助

    private struct ParagraphContext {
        let targetLine: Int
        let groupStartLine: Int
        let groupEndLine: Int
        let setextLevel: Int?
        let isSetextUnderline: Bool
        let signature: Int
    }

    private func lineEndUTF16(forZeroBasedLine line: Int) -> Int {
        if line + 1 < lineIndex.lineCount {
            return lineIndex.lineStarts[line + 1]
        }
        return utf16Units.count
    }

    private func lineRangeUTF16(forZeroBasedLine line: Int) -> NSRange {
        let start = lineIndex.utf16Offset(forZeroBasedLine: line)
        let end = lineEndUTF16(forZeroBasedLine: line)
        return NSRange(location: start, length: max(0, end - start))
    }

    private func lineText(forZeroBasedLine line: Int) -> String {
        let r = lineRangeUTF16(forZeroBasedLine: line)
        guard r.length > 0, r.location + r.length <= utf16Units.count else { return "" }
        return String(decoding: utf16Units[r.location..<(r.location + r.length)], as: UTF16.self)
    }

    private func isLineBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
    }

    private func isPlainParagraphText(_ text: String, at lineStart: Int) -> Bool {
        let start = canStartGroup(text, at: lineStart)
        return start.allowed && !start.isListItem
    }

    private func canStartGroup(_ text: String, at lineStart: Int) -> (allowed: Bool, isListItem: Bool) {
        if codeBlocks.isCode(at: lineStart) { return (false, false) }
        if isLineBlank(text) { return (false, false) }
        if InlineParser.setextUnderlineLevel(of: text) != nil { return (false, false) }
        switch InlineParser.detectBlockKind(text) {
        case .paragraph: return (true, false)
        case .listItem: return (true, true)
        default: return (false, false)
        }
    }

    /// 检查给定普通段落行向上追溯是否归属于列表项懒续行（列表项及其续行不升级为 Setext 标题）。
    private func isInsideListContinuation(atLine lineIdx: Int) -> Bool {
        var cursor = lineIdx
        let minLine = max(0, lineIdx - 24)
        while cursor > minLine {
            let prevLine = cursor - 1
            let prevLoc = lineIndex.utf16Offset(forZeroBasedLine: prevLine)
            let prevText = lineText(forZeroBasedLine: prevLine)
            let prevKind = canStartGroup(prevText, at: prevLoc)
            if !prevKind.allowed { return false }
            if prevKind.isListItem { return true }
            cursor = prevLine
        }
        return false
    }

    private func paragraphContext(atLocation location: Int, expectedLength: Int) -> ParagraphContext? {
        guard location >= 0, location <= utf16Units.count else { return nil }
        let lineIdx = lineIndex.zeroBasedLine(atUTF16Offset: location)
        let r = lineRangeUTF16(forZeroBasedLine: lineIdx)
        guard r.location == location, r.length == expectedLength else { return nil }
        return paragraphContext(atLine: lineIdx)
    }

    private func paragraphContext(atLine lineIdx: Int) -> ParagraphContext? {
        guard lineIdx >= 0, lineIdx < lineIndex.lineCount else { return nil }
        let lr = lineRangeUTF16(forZeroBasedLine: lineIdx)
        guard !codeBlocks.isCode(at: lr.location) else { return nil }
        let currentText = lineText(forZeroBasedLine: lineIdx)
        guard !isLineBlank(currentText) else { return nil }

        // 1. 当前行是否作为前一段落组的 Setext 下划线（列表项懒续行后不视为 Setext 下划线）
        if let uLevel = InlineParser.setextUnderlineLevel(of: currentText), lineIdx > 0 {
            let prevLoc = lineIndex.utf16Offset(forZeroBasedLine: lineIdx - 1)
            let prevText = lineText(forZeroBasedLine: lineIdx - 1)
            if isPlainParagraphText(prevText, at: prevLoc), !isInsideListContinuation(atLine: lineIdx - 1) {
                var hasher = Hasher()
                hasher.combine(2)
                hasher.combine(uLevel)
                hasher.combine(lineIdx)
                return ParagraphContext(
                    targetLine: lineIdx,
                    groupStartLine: lineIdx,
                    groupEndLine: lineIdx,
                    setextLevel: nil,
                    isSetextUnderline: true,
                    signature: hasher.finalize()
                )
            }
            // 上一行是普通文本之外的块（例如 `---` 分隔线或独立 `===`）
            if currentText.unicodeScalars.contains("-") {
                return nil
            }
        }

        let currentKind = canStartGroup(currentText, at: lr.location)
        guard currentKind.allowed else { return nil }

        // 2. 向上寻找段落组起点（最多回溯 24 行，避免超长连续无空行段落引起大范围重算）
        var startLine = lineIdx
        var startedWithListItem = currentKind.isListItem
        if !startedWithListItem {
            let minLine = max(0, lineIdx - 24)
            while startLine > minLine {
                let prevLine = startLine - 1
                let prevLoc = lineIndex.utf16Offset(forZeroBasedLine: prevLine)
                let prevText = lineText(forZeroBasedLine: prevLine)
                let prevKind = canStartGroup(prevText, at: prevLoc)
                if !prevKind.allowed { break }
                startLine = prevLine
                if prevKind.isListItem {
                    startedWithListItem = true
                    break
                }
            }
        }

        // 3. 向下寻找段落组终点（最多前瞻 24 行）
        var endLine = lineIdx
        let maxLine = min(lineIndex.lineCount - 1, startLine + 24)
        while endLine < maxLine {
            let nextLine = endLine + 1
            let nextLoc = lineIndex.utf16Offset(forZeroBasedLine: nextLine)
            let nextText = lineText(forZeroBasedLine: nextLine)
            if isPlainParagraphText(nextText, at: nextLoc) {
                endLine = nextLine
            } else {
                break
            }
        }

        // 4. 检查紧随其后的行是否为 Setext 标题下划线（仅对普通段落组生效，列表项不升为 Setext 标题）
        var setextLevel: Int?
        if !startedWithListItem, endLine + 1 < lineIndex.lineCount {
            let afterLoc = lineIndex.utf16Offset(forZeroBasedLine: endLine + 1)
            if !codeBlocks.isCode(at: afterLoc) {
                let afterText = lineText(forZeroBasedLine: endLine + 1)
                if let level = InlineParser.setextUnderlineLevel(of: afterText) {
                    setextLevel = level
                }
            }
        }

        if startLine == endLine && setextLevel == nil {
            return nil
        }

        let groupStartUTF16 = lineIndex.utf16Offset(forZeroBasedLine: startLine)
        let groupEndUTF16 = lineEndUTF16(forZeroBasedLine: endLine)
        var hasher = Hasher()
        hasher.combine(1)
        hasher.combine(startLine)
        hasher.combine(endLine)
        hasher.combine(setextLevel ?? 0)
        if groupEndUTF16 <= utf16Units.count && groupStartUTF16 < groupEndUTF16 {
            for unit in utf16Units[groupStartUTF16..<groupEndUTF16] {
                hasher.combine(unit)
            }
        }
        return ParagraphContext(
            targetLine: lineIdx,
            groupStartLine: startLine,
            groupEndLine: endLine,
            setextLevel: setextLevel,
            isSetextUnderline: false,
            signature: hasher.finalize()
        )
    }

    private func buildParsedParagraph(
        text: String,
        location: Int,
        codeMarkers: [NSRange]?,
        context: ParagraphContext?
    ) -> ParsedParagraph {
        if let codeMarkers {
            return ParsedParagraph(utf16Length: text.utf16.count, blockKind: .codeBlock(markerRanges: codeMarkers), spans: [])
        }
        guard let context else {
            return InlineParser.parse(text)
        }
        if context.isSetextUnderline {
            let level = InlineParser.setextUnderlineLevel(of: text) ?? 2
            return ParsedParagraph(
                utf16Length: text.utf16.count,
                blockKind: .setextUnderline(level: level),
                spans: []
            )
        }

        let groupStart = lineIndex.utf16Offset(forZeroBasedLine: context.groupStartLine)
        let groupEnd = lineEndUTF16(forZeroBasedLine: context.groupEndLine)
        guard groupEnd > groupStart, groupEnd <= utf16Units.count else {
            return InlineParser.parse(text)
        }

        let groupText = String(decoding: utf16Units[groupStart..<groupEnd], as: UTF16.self)
        let firstLineParsed = InlineParser.parse(lineText(forZeroBasedLine: context.groupStartLine))
        let inlineStartInGroup = firstLineParsed.listContentStartUTF16 ?? 0
        let allSpans = InlineParser.parseInlineOnly(groupText, fromUTF16: inlineStartInGroup)

        let lineRelStart = location - groupStart
        let lineLen = text.utf16.count
        let lineRel = NSRange(location: lineRelStart, length: lineLen)

        let projectedSpans: [InlineSpan] = allSpans.compactMap { span in
            let wholeHit = NSIntersectionRange(span.wholeRange, lineRel)
            guard wholeHit.length > 0 else { return nil }
            let isFragment = wholeHit.length < span.wholeRange.length

            func shiftClip(_ range: NSRange, fallbackLocation: Int) -> NSRange {
                let hit = NSIntersectionRange(range, lineRel)
                if hit.length > 0 {
                    return NSRange(location: hit.location - lineRelStart, length: hit.length)
                }
                return NSRange(location: fallbackLocation, length: 0)
            }

            let shiftedWhole = NSRange(location: wholeHit.location - lineRelStart, length: wholeHit.length)
            let shiftedOpen = shiftClip(span.openMarkerRange, fallbackLocation: shiftedWhole.location)
            let shiftedContent = shiftClip(span.contentRange, fallbackLocation: NSMaxRange(shiftedOpen))
            let shiftedClose = shiftClip(span.closeMarkerRange, fallbackLocation: NSMaxRange(shiftedWhole))
            return InlineSpan(
                kind: span.kind,
                wholeRange: shiftedWhole,
                openMarkerRange: shiftedOpen,
                contentRange: shiftedContent,
                closeMarkerRange: shiftedClose,
                isMultilineFragment: isFragment
            )
        }

        let blockKind: ParagraphBlockKind
        let listContentStart: Int?
        if let level = context.setextLevel {
            blockKind = .heading(level: level, markerRange: NSRange(location: 0, length: 0), closingMarkerRange: nil)
            listContentStart = nil
        } else if context.targetLine == context.groupStartLine {
            blockKind = firstLineParsed.blockKind
            listContentStart = firstLineParsed.listContentStartUTF16
        } else {
            blockKind = .paragraph
            listContentStart = nil
        }

        return ParsedParagraph(
            utf16Length: lineLen,
            blockKind: blockKind,
            spans: projectedSpans,
            listContentStartUTF16: listContentStart
        )
    }
}
