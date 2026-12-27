// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// HTML 实体：`&copy;`、`&#169;`。预览、GitHub 都会解开，编辑区「打开链接」、拷贝为富文本照同一套解。
enum HTMLEntity {
    /// 名字最长几个字（`&` 和 `;` 不算），同预览的 markdown-it。
    static let maxLength = 32

    /// `&` 和 `;` 中间是 `name` 时，说的是哪几个字；不是实体为 nil。
    static func text(named name: String) -> String? {
        let units = Array(name.utf8)
        guard (2...maxLength).contains(units.count) else { return nil }
        guard units[0] == UInt8(ascii: "#") else {
            guard units.allSatisfy(isAlphanumeric) else { return nil }
            // 两千多个名字的表系统里就有：它的 Markdown 解析也是 cmark-gfm。不认得的原样交回来
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            guard let parsed = try? AttributedString(markdown: "&\(name);", options: options) else { return nil }
            let text = String(parsed.characters)
            return text == "&\(name);" ? nil : text
        }
        return number(units).flatMap { isDisallowed($0.code) ? nil : Unicode.Scalar($0.code) }.map(String.init)
    }

    /// 正文里的实体都解开。编号太长的照原样，编号不成字的换成 U+FFFD，同 markdown-it；地址里这两样都不一样，见 `LinkAddress.unescaped`。
    static func decoded(_ text: String) -> String {
        guard text.utf8.contains(UInt8(ascii: "&")) else { return text }
        var pieces = text.unicodeScalars.split(separator: "&", omittingEmptySubsequences: false)[...]
        var result = String.UnicodeScalarView(pieces.removeFirst())
        for piece in pieces {
            if let end = piece.firstIndex(of: ";"), let shown = shown(String(piece[..<end])) {
                result += shown.unicodeScalars
                result += piece[piece.index(after: end)...]
            } else {
                result.append("&")
                result += piece
            }
        }
        return String(result)
    }

    private static func shown(_ name: String) -> String? {
        guard name.utf8.first == UInt8(ascii: "#") else { return text(named: name) }
        guard let number = number(Array(name.utf8)), number.length <= (number.isHex ? 6 : 7) else { return nil }
        return text(named: name) ?? "\u{FFFD}"
    }

    /// `#169`、`#xA9` 写的编号，`length` 是有几位。
    private static func number(_ units: [UInt8]) -> (code: UInt32, length: Int, isHex: Bool)? {
        guard units.count > 1 else { return nil }
        let isHex = units[1] | 0x20 == UInt8(ascii: "x"), digits = units.dropFirst(isHex ? 2 : 1)
        guard digits.allSatisfy(isAlphanumeric), let code = UInt32(String(decoding: digits, as: UTF8.self), radix: isHex ? 16 : 10) else { return nil }
        return (code, digits.count, isHex)
    }

    private static func isAlphanumeric(_ unit: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(unit) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(unit | 0x20)
    }

    /// 控制符和不是字的码位，写了编号也不解（markdown-it 的 `isValidEntityCode`）。
    private static func isDisallowed(_ code: UInt32) -> Bool {
        switch code {
        case 0...8, 0xB, 0xE...0x1F, 0x7F...0x9F, 0xFDD0...0xFDEF: true
        default: code & 0xFFFE == 0xFFFE
        }
    }
}
