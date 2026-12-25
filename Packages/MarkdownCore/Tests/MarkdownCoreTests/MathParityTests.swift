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
        for entry in index.codeBlocks.entries where entry.kind == .mathBlock {
            found.blocks.append([lines.zeroBasedLine(atUTF16Offset: entry.range.location), lines.zeroBasedLine(atUTF16Offset: NSMaxRange(entry.range) - 1) + 1])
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
            // 预览先把换行符都换成 LF
            let expected = Found(blocks: try XCTUnwrap(item[1] as? [[Int]]), inline: try XCTUnwrap(item[2] as? [String]))
            let actual = math(in: text)
            if actual != expected { wrong.append("\(text.debugDescription)\n  预览 \(expected)\n  这里 \(actual)") }
        }
        XCTAssertEqual(wrong.count, 0, "\(cases.count)条里有\(wrong.count)条不对：\n" + wrong.prefix(12).joined(separator: "\n"))
    }

    /// 随便改，每改一次，没重套的段落和重新认一遍的一样：公式整块出现、消失时，挨着的上下两段的强调、公式配对也会变。
    /// 重放一组：MDMDE_MATH_SEED=种子；改组数：MDMDE_MATH_SEQUENCES=n。
    func testParagraphsThatWereNotRestyledAreUpToDate() {
        let pieces = ["$$", "$$", "\\[", "\\]", "$$x$$", "$$ 后", "\\] 后", "\\begin{align}", "\\end{align}", "\\(", "\\)", "$a", "b$", "**粗", "体**", "*斜", "体*", "`码", "正文", "===", "# 标题", ""]
        func paragraphs(of text: NSString, in index: inout ParagraphIndex) -> [(range: NSRange, parsed: ParsedParagraph)] {
            var found: [(NSRange, ParsedParagraph)] = [], start = 0
            while start < text.length {
                let range = text.paragraphRange(for: NSRange(location: start, length: 0))
                found.append((range, index.parsedParagraph(text: text.substring(with: range), at: start)))
                start = NSMaxRange(range)
            }
            return found
        }
        for seed in SequenceRun.seeds("MATH", environment: ["MDMDE_MATH_SEQUENCES": "400"].merging(ProcessInfo.processInfo.environment) { $1 }) {
            var random = SeededGenerator(seed: seed)
            let palette = (0..<6).map { _ in pieces.randomElement(using: &random)! }
            func line() -> String { (0..<Int.random(in: 1...2, using: &random)).map { _ in palette.randomElement(using: &random)! }.joined() + "\n" }
            var text = (0..<Int.random(in: 2...10, using: &random)).map { _ in line() }.joined()
            var index = ParagraphIndex(text: text)
            var shown = Dictionary(uniqueKeysWithValues: paragraphs(of: text as NSString, in: &index).map { ($0.range, $0.parsed) })
            for step in 0..<20 {
                let old = text as NSString, start = Int.random(in: 0...old.length, using: &random)
                let removed = Int.random(in: 0...min(4, old.length - start), using: &random)
                let inserted = ["", palette.randomElement(using: &random)!, "\n", line()].randomElement(using: &random)!
                text = old.replacingCharacters(in: NSRange(location: start, length: removed), with: inserted)
                let edit = TextEdit(range: NSRange(location: start, length: inserted.utf16.count), changeInLength: inserted.utf16.count - removed)
                let previous = index.codeBlocks
                index.update(after: edit, newText: text)
                let restyled = index.restyleRange(comparedTo: previous, edit: edit) ?? NSRange(location: 0, length: 0)
                index.clearPendingRestyleHint()
                var fresh = ParagraphIndex(text: text)
                let now = paragraphs(of: text as NSString, in: &fresh)
                for (range, parsed) in now where NSIntersectionRange(range, restyled).length == 0 {
                    // 改到的那一段，系统自己会重新生成
                    guard NSMaxRange(range) <= start || range.location >= NSMaxRange(edit.range) else { continue }
                    let before = NSRange(location: range.location - (range.location < NSMaxRange(edit.range) ? 0 : edit.changeInLength), length: range.length)
                    guard let old = shown[before] else { continue }
                    guard old == parsed else {
                        return XCTFail("种子 \(seed) 第 \(step) 步以后，没有重套 \(range)：\(edit)，重套了 \(restyled)，全文 \(text.debugDescription)，原来 \(old)，现在 \(parsed)")
                    }
                }
                shown = Dictionary(uniqueKeysWithValues: now.map { ($0.range, $0.parsed) })
            }
        }
    }
}
