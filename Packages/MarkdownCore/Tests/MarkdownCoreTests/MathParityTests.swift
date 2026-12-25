// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 编辑区认的公式和预览一样。答案是 scripts/gen-math-fixtures.mjs 跑预览的解析器取的，前端的 test/math.test.mjs 核对它没有过时。
final class MathParityTests: XCTestCase {
    private struct Found: Equatable { var blocks: [[Int]] = [], inline: [String] = [] }

    /// 从编辑器用的那份索引里取，一段一段地问，和套样式时一样。
    private func math(in text: String) -> Found {
        var index = ParagraphIndex(text: text), found = Found(), pending: String?
        let source = text as NSString, lines = index.lineIndex
        for range in index.codeBlocks.entries.filter({ $0.kind == .mathBlock }).map(\.range) {
            found.blocks.append([lines.zeroBasedLine(atUTF16Offset: range.location), lines.zeroBasedLine(atUTF16Offset: NSMaxRange(range) - 1) + 1])
        }
        var start = 0
        while start < source.length {
            let range = source.paragraphRange(for: NSRange(location: start, length: 0)), line = source.substring(with: range)
            for span in index.parsedParagraph(text: line, at: start).spans where span.kind == .mathSpan {
                // 跨行的切成了几截，接回去
                if span.openMarkerRange.length > 0 { pending = "" }
                pending? += (line as NSString).substring(with: span.contentRange)
                if span.closeMarkerRange.length > 0, let whole = pending {
                    found.inline.append(String(String.UnicodeScalarView(whole.unicodeScalars.drop(while: MathRules.isTrimmed).reversed().drop(while: MathRules.isTrimmed).reversed())))
                    pending = nil
                }
            }
            start = NSMaxRange(range)
        }
        return found
    }

    func testSameFormulasAsThePreview() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "math-cases", withExtension: "json", subdirectory: "Fixtures"))
        let cases = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[Any]])
        XCTAssertGreaterThan(cases.count, 900)
        var wrong: [String] = []
        for item in cases {
            let text = try XCTUnwrap(item[0] as? String)
            // 预览先把换行符都换成 LF。跨行的，编辑区不把行首的缩进算进公式，预览留着，对 TeX 没有分别
            let expected = Found(blocks: try XCTUnwrap(item[1] as? [[Int]]), inline: try XCTUnwrap(item[2] as? [String]).map {
                $0.replacingOccurrences(of: "\n[ \t]+", with: "\n", options: .regularExpression)
            })
            let actual = math(in: text)
            if actual != expected { wrong.append("\(text.debugDescription)\n  预览 \(expected)\n  这里 \(actual)") }
        }
        XCTAssertEqual(wrong.count, 0, "\(cases.count)条里有\(wrong.count)条不对：\n" + wrong.prefix(12).joined(separator: "\n"))
    }
}
