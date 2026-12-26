// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 在预览里点待办的方框，改源码里对应的那一个字（ADR-003「待办」）。

import Foundation

public enum TaskList {
    /// 改好的全文，和改动的地方。
    public struct Change: Equatable, Sendable {
        public let text: String
        public let edit: TextEdit
    }

    /// 把第 `line` 行（从 0 数，网页方框的 `data-task`）的待办改成做完、没做完。这一行没有方框、已经是这样的，为 nil。
    ///
    /// 哪一行有方框由网页认，这里只找它在这一行的哪儿：前面只能有列表、引用、脚注的标记，所以是头一个。只换方框里的一个字，别的一个字不动。
    public static func setting(_ isDone: Bool, onLine line: Int, of text: String) -> Change? {
        let units = text.utf16Units, lines = LineIndex(utf16Units: units)
        guard line >= 0, line < lines.lineCount,
              let mark = markOffset(in: units, from: lines.utf16Offset(forZeroBasedLine: line)),
              (units[mark] != space) != isDone
        else { return nil }
        let range = NSRange(location: mark, length: 1)
        return Change(
            text: (text as NSString).replacingCharacters(in: range, with: isDone ? "x" : " "),
            edit: TextEdit(range: range, changeInLength: 0)
        )
    }

    private static let space = UInt16(UInt8(ascii: " ")), close = UInt16(UInt8(ascii: "]"))

    /// 从行首越过列表、引用、脚注的标记，到方框里的那个字。后面要跟着空格，没有的不是待办。
    private static func markOffset(in units: [UInt16], from start: Int) -> Int? {
        func unit(_ index: Int) -> UInt16? { index < units.count ? units[index] : nil }
        func character(_ index: Int) -> Character? { unit(index).flatMap(Unicode.Scalar.init).map(Character.init) }
        var i = start
        while let next = character(i) {
            switch next {
            case " ", "\t", ">", "-", "*", "+":
                i += 1
            case "0"..."9":
                while let digit = character(i), ("0"..."9").contains(digit) { i += 1 }
                guard character(i) == "." || character(i) == ")" else { return nil }
                i += 1
            case "[" where character(i + 1) == "^":
                // 脚注的内容接着写在 `[^1]:` 后面
                while let label = unit(i), label != close {
                    guard label != 0x0A, label != 0x0D else { return nil }
                    i += 1
                }
                guard character(i + 1) == ":" else { return nil }
                i += 2
            case "[":
                guard let mark = character(i + 1), " xX".contains(mark), unit(i + 2) == close, unit(i + 3) == space else { return nil }
                return i + 1
            default:
                return nil
            }
        }
        return nil
    }
}
