// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 大纲：文稿里的标题，`#` 开头的和下面画线（=== / ---）的。哪些是标题由 BlockParser 定，和预览一样。

import Foundation

public struct Heading: Equatable, Sendable {
    public let level: Int
    public let title: String
    /// 从 0 数的行号
    public let line: Int

    public init(level: Int, title: String, line: Int) {
        self.level = level
        self.title = title
        self.line = line
    }

    /// 标题的字在源码里的范围，不含`#`标记和首尾空白。标题没有字、正文已经没有这一行时为 nil。
    /// 下划线式标题的字可以占几行，只给第一行的。
    public func titleRange(in text: NSString, lines: LineIndex) -> NSRange? {
        guard !title.isEmpty, line < lines.lineCount else { return nil }
        let start = lines.utf16Offset(forZeroBasedLine: line)
        let end = line + 1 < lines.lineCount ? lines.utf16Offset(forZeroBasedLine: line + 1) : text.length
        guard start < end, end <= text.length else { return nil }
        let raw = text.substring(with: NSRange(location: start, length: end - start))
        let words = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var range = (raw as NSString).range(of: title, options: .literal)
        if range.length == 0 { range = (raw as NSString).range(of: words, options: .literal) }
        return range.length == 0 ? nil : NSRange(location: start + range.location, length: range.length)
    }
}

public enum OutlineScanner {

    /// 和预览认得一样，只是有的不列：引用、脚注里的，多半是引来的别处的标题；和列表标记写在同一行的（`- # 甲`），列出来后面各节就都挂到它下面了。
    /// 列表里单独起一行的照列。
    public static func headings(in text: String) -> [Heading] {
        let units = text.utf16Units, document = BlockDocument(units: units)
        var footnoteEnd = 0
        return document.blocks.compactMap { block in
            if block.kind == .footnote { footnoteEnd = max(footnoteEnd, block.end) }
            guard block.quotes == 0, block.start >= footnoteEnd, document.markers(on: block.start).isEmpty else { return nil }
            return heading(block, in: document, units)
        }
    }

    /// 全部标题，大纲不列的也在内：预览里一样跳得到。
    static func everyHeading(in text: String) -> [Heading] {
        let units = text.utf16Units, document = BlockDocument(units: units)
        return document.blocks.compactMap { heading($0, in: document, units) }
    }

    private static func heading(_ block: Block, in document: BlockDocument, _ units: [UInt16]) -> Heading? {
        guard let level = block.kind.headingLevel else { return nil }
        // 下划线式标题的字可以占几行，接成一行
        let words = document.pieces[block.pieces].map { String(decoding: units[$0.start..<$0.end], as: UTF16.self).trimmingCharacters(in: .whitespaces) }
        return Heading(level: level, title: words.joined(separator: " "), line: block.start)
    }

    /// 第 `line` 行（从 0 数）属于第几个标题：这一行或它上面离得最近的那个。大纲标出「当前位置」用。
    /// 第一个标题之前、没有标题时为 nil。
    public static func headingIndex(atLine line: Int, in headings: [Heading]) -> Int? {
        headings.lastIndex { $0.line <= line }
    }
}
