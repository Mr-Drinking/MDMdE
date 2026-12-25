// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 大纲：扫描 ATX 标题（# 开头）与 Setext 标题（=== / --- 下划线），
// 复用 CodeBlockMap 跳过已闭合的 YAML 头、围栏代码块、缩进代码块和独占几行的公式。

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

    public static func headings(in text: String) -> [Heading] {
        guard !text.isEmpty else { return [] }
        let codeBlocks = CodeBlockMap(text: text)
        let lineIndex = LineIndex(text: text)
        let ns = text as NSString
        let lineCount = lineIndex.lineCount

        var result: [Heading] = []
        var pendingParagraphLines: [(line: Int, text: String)] = []
        var inListContinuation = false

        for idx in 0..<lineCount {
            let start = lineIndex.lineStarts[idx]
            let end = idx + 1 < lineCount ? lineIndex.lineStarts[idx + 1] : ns.length
            if codeBlocks.isCode(at: start) {
                pendingParagraphLines.removeAll(keepingCapacity: true)
                inListContinuation = false
                continue
            }

            var raw = ns.substring(with: NSRange(location: start, length: max(0, end - start)))
            while let last = raw.unicodeScalars.last, last == "\n" || last == "\r" {
                raw.removeLast()
            }
            let indent = raw.prefix(while: { $0 == " " }).count
            let trimmedLeft = raw.dropFirst(indent)

            if trimmedLeft.allSatisfy({ $0 == " " || $0 == "\t" }) {
                pendingParagraphLines.removeAll(keepingCapacity: true)
                inListContinuation = false
                continue
            }

            // Setext 标题下划线（仅对前序普通段落有效；列表项懒续行后不得升格为 Setext 标题）
            if !inListContinuation, !pendingParagraphLines.isEmpty, let setextLevel = InlineParser.setextUnderlineLevel(of: raw) {
                let title = pendingParagraphLines
                    .map { $0.text.trimmingCharacters(in: .whitespaces) }
                    .joined(separator: " ")
                let firstLine = pendingParagraphLines[0].line
                result.append(Heading(level: setextLevel, title: title, line: firstLine))
                pendingParagraphLines.removeAll(keepingCapacity: true)
                continue
            }

            // ATX 标题（0–3 空格，1–6 个 #，后接空白或行尾）
            if indent <= 3, trimmedLeft.first == "#" {
                let level = trimmedLeft.prefix(while: { $0 == "#" }).count
                let rest = trimmedLeft.dropFirst(level)
                if level <= 6, rest.isEmpty || rest.first == " " || rest.first == "\t" {
                    var title = rest.trimmed()
                    let closing = title.reversed().prefix(while: { $0 == "#" }).count
                    if closing > 0 {
                        let body = title.dropLast(closing)
                        if body.isEmpty || body.last == " " || body.last == "\t" {
                            title = body.trimmed()
                        }
                    }
                    result.append(Heading(level: level, title: String(title), line: idx))
                    pendingParagraphLines.removeAll(keepingCapacity: true)
                    inListContinuation = false
                    continue
                }
            }

            // 检查是否可以作为 Setext 标题文本行累积（只做块级前缀检测，避免全行行内解析）
            switch InlineParser.detectBlockKind(raw) {
            case .paragraph:
                if !inListContinuation {
                    pendingParagraphLines.append((idx, raw))
                }
            case .listItem:
                pendingParagraphLines.removeAll(keepingCapacity: true)
                inListContinuation = true
            default:
                pendingParagraphLines.removeAll(keepingCapacity: true)
                inListContinuation = false
            }
        }
        return result
    }

    /// 第 `line` 行（从 0 数）属于第几个标题：这一行或它上面离得最近的那个。大纲标出「当前位置」用。
    /// 第一个标题之前、没有标题时为 nil。
    public static func headingIndex(atLine line: Int, in headings: [Heading]) -> Int? {
        headings.lastIndex { $0.line <= line }
    }
}

extension Substring {
    fileprivate func trimmed() -> Substring {
        var s = self
        while let f = s.first, f == " " || f == "\t" { s = s.dropFirst() }
        while let l = s.last, l == " " || l == "\t" { s = s.dropLast() }
        return s
    }
}
