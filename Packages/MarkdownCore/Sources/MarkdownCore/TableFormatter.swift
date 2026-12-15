// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 表格自动对齐：按「显示宽度」补空格，中日韩字符与全角符号算 2 格。
// 只有在等宽且中文恰为两个西文字宽的字体下，补齐后的表格看起来才是对齐的。

public enum DisplayWidth {

    /// 东亚宽度为 W / F 的主要区段，加上常见的表情符号区段。完整的 Unicode 表可换用 swift-displaywidth 包。
    private static let wideRanges: [ClosedRange<UInt32>] = [
        0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
        0xA000...0xA4CF, 0xA960...0xA97F, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19,
        0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
        0x1F300...0x1F64F, 0x1F680...0x1F6FF, 0x1F900...0x1F9FF, 0x1FA70...0x1FAFF,
        0x20000...0x2FFFD, 0x30000...0x3FFFD,
    ]

    /// 东亚宽度为「歧义」的常见标点：在西文等宽字体里占 1 格，在不少中文等宽字体里占 2 格。
    private static let ambiguous: Set<UInt32> = [0x00B7, 0x2014, 0x2018, 0x2019, 0x201C, 0x201D, 0x2026, 0x2030, 0x203B]

    public static func of(_ scalar: Unicode.Scalar, ambiguousIsWide: Bool = false) -> Int {
        let v = scalar.value
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format, .control: return 0
        default: break
        }
        if (0xFE00...0xFE0F).contains(v) { return 0 } // 变体选择符
        if ambiguousIsWide && ambiguous.contains(v) { return 2 }
        // 区段有序，二分查找
        var low = 0
        var high = wideRanges.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = wideRanges[mid]
            if v < range.lowerBound { high = mid - 1 } else if v > range.upperBound { low = mid + 1 } else { return 2 }
        }
        return 1
    }

    /// 一个字符（字素簇）的宽度取其中最宽的码位：带零宽连接符的表情按 2 格。
    public static func of(_ character: Character, ambiguousIsWide: Bool = false) -> Int {
        character.unicodeScalars.reduce(0) { max($0, of($1, ambiguousIsWide: ambiguousIsWide)) }
    }

    public static func of(_ string: some StringProtocol, ambiguousIsWide: Bool = false) -> Int {
        string.reduce(0) { $0 + of($1, ambiguousIsWide: ambiguousIsWide) }
    }
}

public enum TableFormatter {

    public enum Alignment: Equatable, Sendable { case none, left, center, right }

    /// 把一行拆成单元格：去掉首尾的竖线，按未转义的竖线切分。
    static func cells(of line: String) -> [String]? {
        var text = Substring(line).trimmingWhitespace()
        guard text.contains("|") else { return nil }
        if text.hasPrefix("|") { text = text.dropFirst() }
        if text.hasSuffix("|") {
            // 数末尾竖线前连续反斜杠数量：偶数个（含 0）说明竖线未转义，可剥除；奇数个说明竖线被转义
            let beforePipe = text.dropLast()
            var backslashes = 0
            for ch in beforePipe.reversed() {
                if ch == "\\" { backslashes += 1 } else { break }
            }
            if backslashes % 2 == 0 {
                text = beforePipe
            }
        }
        var result: [String] = []
        var current = ""
        var escaped = false
        for ch in text {
            if escaped { current.append(ch); escaped = false; continue }
            if ch == "\\" { current.append(ch); escaped = true; continue }
            if ch == "|" { result.append(String(Substring(current).trimmingWhitespace())); current = ""; continue }
            current.append(ch)
        }
        result.append(String(Substring(current).trimmingWhitespace()))
        return result
    }

    static func alignment(of cell: String) -> Alignment? {
        var slice = Substring(cell)
        let left = slice.hasPrefix(":")
        if left { slice = slice.dropFirst() }
        let right = slice.hasSuffix(":")
        if right { slice = slice.dropLast() }
        guard !slice.isEmpty, slice.allSatisfy({ $0 == "-" }) else { return nil }
        switch (left, right) {
        case (true, true): return .center
        case (true, false): return .left
        case (false, true): return .right
        default: return Alignment.none
        }
    }

    /// 输入一张 GFM 表格的全部行（表头、分隔行、数据行），返回对齐后的行；不是合法表格时返回 nil。
    public static func format(lines: [String], ambiguousIsWide: Bool = false) -> [String]? {
        guard lines.count >= 2,
              let header = cells(of: lines[0]),
              let delimiter = cells(of: lines[1]),
              header.count == delimiter.count else { return nil }
        var alignments: [Alignment] = []
        for cell in delimiter {
            guard let a = alignment(of: cell) else { return nil }
            alignments.append(a)
        }
        let columns = header.count
        var rows: [[String]] = [header]
        for line in lines.dropFirst(2) {
            guard var row = cells(of: line) else { return nil }
            while row.count < columns { row.append("") }
            rows.append(row)
        }

        let width: (String) -> Int = { DisplayWidth.of($0, ambiguousIsWide: ambiguousIsWide) }
        var widths = [Int](repeating: 3, count: columns)
        for row in rows {
            for (i, cell) in row.prefix(columns).enumerated() { widths[i] = max(widths[i], width(cell)) }
        }

        func pad(_ cell: String, _ i: Int) -> String {
            let space = widths[i] - width(cell)
            switch alignments[i] {
            case .right: return String(repeating: " ", count: space) + cell
            case .center:
                let left = space / 2
                return String(repeating: " ", count: left) + cell + String(repeating: " ", count: space - left)
            default: return cell + String(repeating: " ", count: space)
            }
        }
        func render(_ row: [String]) -> String {
            var parts: [String] = []
            for (i, cell) in row.enumerated() {
                parts.append(i < columns ? pad(cell, i) : cell) // 多出来的单元格原样保留
            }
            return "| " + parts.joined(separator: " | ") + " |"
        }
        func rule(_ i: Int) -> String {
            let w = widths[i]
            switch alignments[i] {
            case .left: return ":" + String(repeating: "-", count: w - 1)
            case .right: return String(repeating: "-", count: w - 1) + ":"
            case .center: return ":" + String(repeating: "-", count: w - 2) + ":"
            case .none: return String(repeating: "-", count: w)
            }
        }

        var output = [render(rows[0])]
        output.append("| " + (0..<columns).map(rule).joined(separator: " | ") + " |")
        for row in rows.dropFirst() { output.append(render(row)) }
        return output
    }

    public static func format(_ table: String, ambiguousIsWide: Bool = false) -> String? {
        let lines = table.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).map(String.init)
        return format(lines: lines, ambiguousIsWide: ambiguousIsWide)?.joined(separator: "\n")
    }
}

extension Substring {
    fileprivate func trimmingWhitespace() -> Substring {
        var s = self
        while let f = s.first, f == " " || f == "\t" { s = s.dropFirst() }
        while let l = s.last, l == " " || l == "\t" { s = s.dropLast() }
        return s
    }
}
