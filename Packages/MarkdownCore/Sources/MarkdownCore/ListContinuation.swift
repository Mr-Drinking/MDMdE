// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 列表自动续行：光标在行尾按回车时，根据当前行的前缀决定插入什么。

import Foundation

public enum ListContinuation {

    public enum Action: Equatable, Sendable {
        /// 在光标处插入这段文本（以换行开头）
        case insert(String)
        /// 当前项是空的：删掉这段前缀，结束列表（prefixLength 为 UTF-16 长度）
        case endList(prefixLength: Int)
        /// 普通行，按默认方式换行
        case none
    }

    struct Prefix: Equatable {
        var indent = ""
        var quote = ""            // 例如 "> " 或 "> > "
        var marker = ""           // "-" "*" "+" 或 "12." "3)"
        var task: Bool = false
        var utf16Length = 0       // 前缀的 UTF-16 长度
        var rest = ""             // 前缀之后的内容
    }

    static func parse(_ line: String) -> Prefix? {
        let clean = stripTrailingNewlines(line)
        var p = Prefix()
        var chars = Substring(clean)

        while let c = chars.first, c == " " || c == "\t" { p.indent.append(c); chars = chars.dropFirst() }
        while chars.hasPrefix(">") {
            chars = chars.dropFirst()
            p.quote += ">"
            if chars.hasPrefix(" ") { p.quote += " "; chars = chars.dropFirst() }
        }

        if let c = chars.first, c == "-" || c == "*" || c == "+", chars.dropFirst().first == " ",
           !InlineParser.isThematicBreak(chars.unicodeScalars) {
            p.marker = String(c)
            chars = chars.dropFirst(2)
        } else {
            let digits = chars.prefix(while: { $0.isASCII && $0.isNumber })
            let after = chars.dropFirst(digits.count)
            if !digits.isEmpty, digits.count <= 9, let d = after.first, d == "." || d == ")",
               after.dropFirst().first == " " {
                p.marker = String(digits) + String(d)
                chars = after.dropFirst(2)
            }
        }
        if p.marker.isEmpty && p.quote.isEmpty { return nil }

        if !p.marker.isEmpty {
            for box in ["[ ] ", "[x] ", "[X] "] where chars.hasPrefix(box) {
                p.task = true
                chars = chars.dropFirst(box.count)
                break
            }
            // 「- [ ]」后面还没打空格就回车的情况
            if !p.task, chars == "[ ]" || chars == "[x]" || chars == "[X]" { p.task = true; chars = "" }
        }
        p.rest = String(chars)
        p.utf16Length = clean.utf16.count - p.rest.utf16.count
        return p
    }

    public static func action(forLine line: String) -> Action {
        let clean = stripTrailingNewlines(line)
        guard let p = parse(clean) else { return .none }
        if p.rest.allSatisfy({ $0 == " " || $0 == "\t" }) {
            return .endList(prefixLength: clean.utf16.count)
        }
        var next = p.marker
        if let last = p.marker.last, last == "." || last == ")", let n = Int(p.marker.dropLast()) {
            next = String(n + 1) + String(last)
        }
        var text = "\n" + p.indent + p.quote
        if !next.isEmpty { text += next + " " }
        if p.task { text += "[ ] " }
        return .insert(text)
    }

    private static func stripTrailingNewlines(_ line: String) -> String {
        var view = Substring.UnicodeScalarView(line.unicodeScalars)
        while let last = view.last, last == "\n" || last == "\r" {
            view = view.dropLast()
        }
        return String(view)
    }
}
