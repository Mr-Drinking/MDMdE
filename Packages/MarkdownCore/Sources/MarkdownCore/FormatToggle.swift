// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 格式栏切换语义（参考 Paper 与 FSNotes）：
//   · 基于 ParsedParagraph 结构层识别已有样式，同时认得 Markdown 定界符与 HTML 强调标签；
//   · 选区在同种样式内就去掉标记，不含就加上（中文标点旁自动改插 HTML 标签），精确保持选区；
//   · 互斥的块级前缀（标题、引用、列表）先去旧再加新；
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

    // MARK: - 行内强调切换（加粗 / 斜体 / 删除线）

    /// 在单个段落文本上切换行内强调（同时识别 Markdown 定界符与 HTML 强调标签）。
    /// - Parameters:
    ///   - marker: `.strong` / `.emphasis` / `.strikethrough`。
    ///   - paragraph: 段落纯文本。
    ///   - selection: 相对段首的 UTF-16 选区。
    ///   - parsed: 可选的已解析结构；传 `nil` 时现场解析。
    public static func toggleInline(
        _ marker: InlineMarker,
        in paragraph: String,
        selection: NSRange,
        parsed: ParsedParagraph? = nil
    ) -> FormatEdit {
        let ns = paragraph as NSString
        let clampedLoc = min(max(0, selection.location), ns.length)
        let clampedLen = min(max(0, selection.length), ns.length - clampedLoc)
        let safeSel = NSRange(location: clampedLoc, length: clampedLen)

        let structure = parsed ?? InlineParser.parse(paragraph)

        // 1. 选区或光标命中已有同种强调（无论是 ** 还是 <strong>）：去掉标记
        if let existing = structure.enclosingEmphasis(marker: marker, for: safeSel) {
            let content = ns.substring(with: existing.contentRange)
            let openLen = existing.openMarkerRange.length
            let newSel: NSRange
            if safeSel.length == 0 {
                let relOffset = max(0, min(existing.contentRange.length, safeSel.location - existing.contentRange.location))
                newSel = NSRange(location: existing.wholeRange.location + relOffset, length: 0)
            } else {
                let start = max(existing.contentRange.location, safeSel.location) - openLen
                let end = min(NSMaxRange(existing.contentRange), NSMaxRange(safeSel)) - openLen
                let length = max(0, end - start)
                if length == 0 {
                    // 选区完全落在定界符上（如只选中闭合 `**`）：取消强调后选中整段去掉标记的正文
                    newSel = NSRange(location: existing.wholeRange.location, length: existing.contentRange.length)
                } else {
                    newSel = NSRange(
                        location: existing.wholeRange.location + max(0, start - existing.wholeRange.location),
                        length: length
                    )
                }
            }
            return FormatEdit(replaceRange: existing.wholeRange, replacement: content, newSelection: newSel)
        }

        // 2. 光标（无选区）：若正好夹在空的定界符中间（如 **|** 或 <strong>|</strong>），则删掉空标记
        if safeSel.length == 0 {
            let delim = marker.rawValue
            let delimLen = (delim as NSString).length
            if safeSel.location >= delimLen, safeSel.location + delimLen <= ns.length {
                let left = ns.substring(with: NSRange(location: safeSel.location - delimLen, length: delimLen))
                let right = ns.substring(with: NSRange(location: safeSel.location, length: delimLen))
                if left == delim && right == delim {
                    let pairRange = NSRange(location: safeSel.location - delimLen, length: delimLen * 2)
                    return FormatEdit(
                        replaceRange: pairRange,
                        replacement: "",
                        newSelection: NSRange(location: pairRange.location, length: 0)
                    )
                }
            }
            let openTag = "<\(marker.htmlTag)>"
            let closeTag = "</\(marker.htmlTag)>"
            let openLen = (openTag as NSString).length
            let closeLen = (closeTag as NSString).length
            if safeSel.location >= openLen, safeSel.location + closeLen <= ns.length {
                let left = ns.substring(with: NSRange(location: safeSel.location - openLen, length: openLen))
                let right = ns.substring(with: NSRange(location: safeSel.location, length: closeLen))
                if left.lowercased() == openTag && right.lowercased() == closeTag {
                    let pairRange = NSRange(location: safeSel.location - openLen, length: openLen + closeLen)
                    return FormatEdit(
                        replaceRange: pairRange,
                        replacement: "",
                        newSelection: NSRange(location: pairRange.location, length: 0)
                    )
                }
            }

            // 否则插入成对 Markdown 定界符并把光标放在中间
            let inserted = delim + delim
            return FormatEdit(
                replaceRange: safeSel,
                replacement: inserted,
                newSelection: NSRange(location: safeSel.location + delimLen, length: 0)
            )
        }

        // 3. 非空选区且未被包裹：收缩首尾空白，按 EmphasisRules 决定 Markdown 定界符或 HTML 标签
        guard let swiftRange = Range(safeSel, in: paragraph) else {
            let delim = marker.rawValue
            let inner = ns.substring(with: safeSel)
            return FormatEdit(
                replaceRange: safeSel,
                replacement: delim + inner + delim,
                newSelection: NSRange(location: safeSel.location + (delim as NSString).length, length: safeSel.length)
            )
        }
        let trimmed = EmphasisRules.trimmed(swiftRange, in: paragraph)
        guard !trimmed.isEmpty else {
            let delim = marker.rawValue
            return FormatEdit(
                replaceRange: safeSel,
                replacement: delim + delim,
                newSelection: NSRange(location: safeSel.location + (delim as NSString).length, length: 0)
            )
        }

        let trimmedNS = NSRange(trimmed, in: paragraph)
        let inner = String(paragraph[trimmed])
        let openStr: String
        let closeStr: String
        switch EmphasisRules.decision(for: marker, in: paragraph, selection: trimmed) {
        case .markdown(let delim):
            openStr = delim
            closeStr = delim
        case .html(let tag):
            openStr = "<\(tag)>"
            closeStr = "</\(tag)>"
        }
        let replacement = openStr + inner + closeStr
        let newSel = NSRange(location: trimmedNS.location + (openStr as NSString).length, length: trimmedNS.length)
        return FormatEdit(replaceRange: trimmedNS, replacement: replacement, newSelection: newSel)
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

    /// 插入 `[]( )` 链接模板；若选区跨多行，仅在首行（换行前）加链接标记，避免生成跨行破坏结构的 `[a\nb]()`。
    public static func insertLink(in text: String, selection: NSRange) -> FormatEdit {
        let ns = text as NSString
        let loc = min(max(0, selection.location), ns.length)
        let len = min(max(0, selection.length), ns.length - loc)
        var effectiveSel = NSRange(location: loc, length: len)
        if effectiveSel.length > 0 {
            let raw = ns.substring(with: effectiveSel)
            if containsNewline(raw) {
                var firstLineUTF16 = 0
                for scalar in raw.unicodeScalars {
                    if scalar == "\n" || scalar == "\r" { break }
                    firstLineUTF16 += scalar.utf16.count
                }
                effectiveSel = NSRange(location: loc, length: firstLineUTF16)
            }
        }
        if effectiveSel.length > 0 {
            let selected = ns.substring(with: effectiveSel)
            let replacement = "[\(selected)]()"
            return FormatEdit(
                replaceRange: effectiveSel,
                replacement: replacement,
                newSelection: NSRange(location: effectiveSel.location + (selected as NSString).length + 3, length: 0)
            )
        }
        return FormatEdit(
            replaceRange: effectiveSel,
            replacement: "[]()",
            newSelection: NSRange(location: effectiveSel.location + 1, length: 0)
        )
    }

    private static func containsNewline(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0 == "\n" || $0 == "\r" }
    }

    /// 当用户选中一段文字并粘贴合法的 http/https 网址时，返回 `[选中文字](网址)` 编辑；否则返回 nil 走默认粘贴。
    public static func pasteURL(
        _ pasted: String,
        replacing selection: NSRange,
        in text: String
    ) -> FormatEdit? {
        guard selection.length > 0 else { return nil }
        let trimmedURL = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty,
              !containsNewline(trimmedURL),
              !trimmedURL.contains(" "),
              (trimmedURL.hasPrefix("https://") || trimmedURL.hasPrefix("http://")),
              let parsedURL = URL(string: trimmedURL),
              let host = parsedURL.host, !host.isEmpty
        else { return nil }

        let ns = text as NSString
        guard selection.location >= 0, NSMaxRange(selection) <= ns.length else { return nil }
        let selectedText = ns.substring(with: selection)
        // 选区跨行或本身已是网址时，直接替换，不套链接
        if containsNewline(selectedText) { return nil }
        let trimmedSel = selectedText.trimmingCharacters(in: .whitespaces)
        if trimmedSel.isEmpty || trimmedSel.hasPrefix("http://") || trimmedSel.hasPrefix("https://") {
            return nil
        }

        let replacement = "[\(selectedText)](\(trimmedURL))"
        let newCaret = selection.location + (replacement as NSString).length
        return FormatEdit(
            replaceRange: selection,
            replacement: replacement,
            newSelection: NSRange(location: newCaret, length: 0)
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
