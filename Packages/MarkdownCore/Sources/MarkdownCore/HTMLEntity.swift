// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 地址里的 HTML 实体：`&copy;`、`&#169;`。预览、GitHub 都先解开再当地址用，编辑区「打开链接」照同一套解。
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
        let isHex = units[1] | 0x20 == UInt8(ascii: "x"), digits = units.dropFirst(isHex ? 2 : 1)
        guard digits.allSatisfy(isAlphanumeric),
              let code = UInt32(String(decoding: digits, as: UTF8.self), radix: isHex ? 16 : 10), !isDisallowed(code) else { return nil }
        return Unicode.Scalar(code).map(String.init)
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
