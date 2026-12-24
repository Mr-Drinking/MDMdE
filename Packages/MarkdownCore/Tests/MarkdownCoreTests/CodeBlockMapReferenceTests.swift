// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// `CodeBlockMap`、`LineIndex` 整篇只看码元。拿逐行取出字符串再比的写法（文件末尾）当对照：刁钻的片段随机拼成文稿，连着随机改，每改一次逐项比。
final class CodeBlockMapReferenceTests: XCTestCase {
    /// 重放一组：MDMDE_CODE_BLOCKS_SEED=种子；改组数：MDMDE_CODE_BLOCKS_SEQUENCES=n。对照很慢，默认只跑 500 篇。
    func testRandomEditsMatchTheReference() {
        let environment = ["MDMDE_CODE_BLOCKS_SEQUENCES": "500"].merging(ProcessInfo.processInfo.environment) { $1 }
        for seed in SequenceRun.seeds("CODE_BLOCKS", environment: environment) {
            var random = SeededGenerator(seed: seed)
            // 一篇只用几种片段，开头和闭合才碰得上
            let palette = (0..<6).map { _ in Self.pieces.randomElement(using: &random)! }
            var units = (0..<Int.random(in: 1...10, using: &random)).flatMap { _ in Self.line(of: palette, using: &random) }
            if Bool.random(using: &random) { units = Array("---\n".utf16) + units }
            // 取属性字符串的 `mutableString`，才和文本存储交出来的一样是系统字符串；`NSMutableString` 一桥接就变成 Swift 自己的字符串
            let storage = NSMutableAttributedString(string: Self.string(units))
            var index = ParagraphIndex(text: storage.mutableString as String)

            for step in 0...30 {
                let text = storage.mutableString as String
                let expected = ReferenceCodeBlockMap(text: Self.string(units.map { Self.joiners.contains($0) ? 0x6C49 : $0 }))
                guard text.utf16Units == units,
                      index.codeBlocks.entries == expected.entries,
                      index.codeBlocks.isUnclosedAtEnd == expected.isUnclosedAtEnd,
                      index.lineIndex.lineStarts == Self.referenceLineStarts(text)
                else {
                    return XCTFail("""
                    种子 \(seed) 第 \(step) 步，取出的码元\(text.utf16Units == units ? "没错" : "不对")，全文 \(text.debugDescription)
                    得到 \(index.codeBlocks.entries)，文末未闭合 \(index.codeBlocks.isUnclosedAtEnd)，行首 \(index.lineIndex.lineStarts)
                    应当 \(expected.entries)，文末未闭合 \(expected.isUnclosedAtEnd)，行首 \(Self.referenceLineStarts(text))
                    """)
                }
                // 位置和长短都随机，可以从 CRLF、代理对中间切开
                let start = Int.random(in: 0...units.count, using: &random)
                let removed = Int.random(in: 0...min(6, units.count - start), using: &random)
                let inserted = [[], palette.randomElement(using: &random)!, Self.lineBreaks.randomElement(using: &random)!,
                                Self.line(of: palette, using: &random)].randomElement(using: &random)!
                units.replaceSubrange(start..<(start + removed), with: inserted)
                storage.replaceCharacters(in: NSRange(location: start, length: removed), with: Self.string(inserted))
                index.update(after: TextEdit(range: NSRange(location: start, length: inserted.count), changeInLength: inserted.count - removed),
                             newText: storage.mutableString as String)
            }
        }
    }

    /// 有意和按 `Character` 比不一样的地方，口径同 CommonMark 和 markdown-it：围栏只看码位，后面跟着组合附加符号照样是围栏；
    /// U+1FEF 和反引号规范等价，但不是反引号。
    func testMarkersAreMatchedByCodePoint() {
        XCTAssertEqual(CodeBlockMap(text: "```\u{301}\n正文").entries.map(\.kind), [.fencedCode])
        XCTAssertEqual(CodeBlockMap(text: "\u{1FEF}\u{1FEF}\u{1FEF}\n正文").entries, [])
    }

    // MARK: - 随机文稿

    /// 会和前后的标记并成一个 `Character` 的，以及和反引号规范等价的 U+1FEF。`CodeBlockMap` 该当它们是普通字符，所以喂给对照之前先换成汉字。
    private static let joiners: [UInt16] = [0x0301, 0xFE0F, 0x200D, 0x0600, 0x1FEF]

    private static let lineBreaks: [[UInt16]] = [[0x0A], [0x0D], [0x0D, 0x0A], [0x85], [0x2028], [0x2029]]

    private static let pieces: [[UInt16]] = [
        "`", "``", "```", "````", "`````", "~~", "~~~", "~~~~", "~~~~~", "```swift", "```a`b", "~~~a`b",
        "-", "--", "---", "----", "...", "....", "- - -", "***", "* * *", "**", "___", "_ _ _",
        "$", "$$", "$$$", "$$$$", "$$$$$", "$$x$$", "$$x\\$$", "$$x\\\\$$", "\\", "\\$$", "\\\\$$",
        "- 甲", "-\t", "* ", "*", "+ 乙", "+", "1. 丙", "1.", "1)", "2) ", "1.丁", "123456789. ", "1234567890. ", "12345678901234567890",
        "#", "# ", "## 标题", "######", "#######", "####### ", "#标题", ">", "> 引用", ">引用",
        "正文", "a", "\0", "😀", "𠮷",
    ].map { Array($0.utf16) } + joiners.map { [$0] } + [[0xD83D], [0xDE00]]

    /// 行尾空白。只有空格和 Tab 算空行、算围栏闭合；`$$` 后面的全角空格、U+00A0、零宽空格也裁掉。
    private static let spaces: [UInt16] = [0x20, 0x20, 0x09, 0x3000, 0x00A0, 0x200B]

    /// 一行：缩进、零到三个片段、行尾空白、断行，除了片段都可以没有。
    private static func line(of palette: [[UInt16]], using random: inout SeededGenerator) -> [UInt16] {
        var line: [UInt16] = []
        if Bool.random(using: &random) {
            line += (0..<Int.random(in: 0...9, using: &random)).map { _ in Int.random(in: 0..<6, using: &random) == 0 ? 0x09 : 0x20 }
        }
        for _ in 0..<[0, 1, 1, 1, 1, 2, 2, 3].randomElement(using: &random)! { line += palette.randomElement(using: &random)! }
        if Int.random(in: 0..<3, using: &random) == 0 { line.append(spaces.randomElement(using: &random)!) }
        return line + lineBreaks.randomElement(using: &random)!
    }

    private static func string(_ units: [UInt16]) -> String {
        String(utf16CodeUnits: units, count: units.count)
    }

    private static func referenceLineStarts(_ text: String) -> [Int] {
        let units = Array(text.utf16)
        var starts = [0]
        for (offset, unit) in units.enumerated() {
            let isCRLF = unit == 0x0D && offset + 1 < units.count && units[offset + 1] == 0x0A
            if unit == 0x0A || unit == 0x0D && !isCRLF { starts.append(offset + 1) }
        }
        return starts
    }
}

/// 对照：逐行取出字符串、按 `Character` 比。照原样留着，不要跟着 `CodeBlockMap` 一起改。
private struct ReferenceCodeBlockMap {
    typealias BlockKind = CodeBlockMap.BlockKind
    typealias Entry = CodeBlockMap.Entry

    private(set) var entries: [Entry] = []
    private(set) var isUnclosedAtEnd = false

    init(text: String) {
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
}
