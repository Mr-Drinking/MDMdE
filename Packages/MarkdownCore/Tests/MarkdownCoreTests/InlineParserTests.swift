// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
import Foundation
@testable import MarkdownCore

final class InlineParserTests: XCTestCase {

    struct FixtureCase: Decodable {
        let input: String
        let hasStrong: Bool
        let hasEmphasis: Bool
        let hasStrike: Bool
        let hasCode: Bool
        let hasLink: Bool
        let hasImage: Bool
    }

    /// 逐条对照 markdown-it（CommonMark 0.31 + strikethrough + html）的实际渲染结果。
    func testMatchesMarkdownItInlineFixtures() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "inline-cases", withExtension: "json", subdirectory: "Fixtures"))
        let cases = try JSONDecoder().decode([FixtureCase].self, from: Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(cases.count, 35)

        var mismatches: [String] = []
        for c in cases {
            let parsed = InlineParser.parse(c.input, rule: .spec031)
            let actualStrong = parsed.spans.contains { $0.kind == .strong || $0.kind == .htmlStrong }
            let actualEmphasis = parsed.spans.contains { $0.kind == .emphasis || $0.kind == .htmlEmphasis }
            let actualStrike = parsed.spans.contains { $0.kind == .strikethrough || $0.kind == .htmlStrikethrough }
            let actualCode = parsed.spans.contains { $0.kind == .codeSpan }
            let actualLink = parsed.spans.contains {
                switch $0.kind {
                case .link(_, let isImage): return !isImage
                case .autolink: return true
                default: return false
                }
            }
            let actualImage = parsed.spans.contains {
                if case .link(_, let isImage) = $0.kind { return isImage }
                return false
            }

            if actualStrong != c.hasStrong || actualEmphasis != c.hasEmphasis || actualStrike != c.hasStrike
                || actualCode != c.hasCode || actualLink != c.hasLink || actualImage != c.hasImage
            {
                mismatches.append("""
                「\(c.input)」
                  strong: \(actualStrong) vs \(c.hasStrong)
                  em: \(actualEmphasis) vs \(c.hasEmphasis)
                  strike: \(actualStrike) vs \(c.hasStrike)
                  code: \(actualCode) vs \(c.hasCode)
                  link: \(actualLink) vs \(c.hasLink)
                  img: \(actualImage) vs \(c.hasImage)
                """)
            }
        }
        XCTAssertTrue(mismatches.isEmpty, "与 markdown-it 不一致 \(mismatches.count) 条：\n\(mismatches.joined(separator: "\n"))")
    }

    func testExactUTF16RangesWithEmojiAndCJK() {
        let text = "😀 **加粗** 和 [链接](docs/a.md)"
        let ns = text as NSString
        let parsed = InlineParser.parse(text)

        let strong = parsed.spans.first { $0.kind == .strong }
        XCTAssertNotNil(strong)
        if let strong {
            XCTAssertEqual(ns.substring(with: strong.wholeRange), "**加粗**")
            XCTAssertEqual(ns.substring(with: strong.openMarkerRange), "**")
            XCTAssertEqual(ns.substring(with: strong.contentRange), "加粗")
            XCTAssertEqual(ns.substring(with: strong.closeMarkerRange), "**")
        }

        let link = parsed.spans.first { $0.kind.linkURL != nil }
        XCTAssertNotNil(link)
        if let link {
            XCTAssertEqual(link.kind, .link(url: "docs/a.md", isImage: false))
            XCTAssertEqual(ns.substring(with: link.openMarkerRange), "[")
            XCTAssertEqual(ns.substring(with: link.contentRange), "链接")
            XCTAssertEqual(ns.substring(with: link.closeMarkerRange), "](docs/a.md)")
        }
    }

    func testHeadingKeepsInlineSpansAndClosingHashes() {
        let text = "## 标题里的 **重点** 与 `代码` ##"
        let ns = text as NSString
        let parsed = InlineParser.parse(text)
        guard case let .heading(level, markerRange, closingRange) = parsed.blockKind else {
            return XCTFail("应识别为标题")
        }
        XCTAssertEqual(level, 2)
        XCTAssertEqual(ns.substring(with: markerRange), "##")
        XCTAssertEqual(closingRange.map { ns.substring(with: $0) }, "##")
        XCTAssertTrue(parsed.spans.contains { $0.kind == .strong })
        XCTAssertTrue(parsed.spans.contains { $0.kind == .codeSpan })
    }

    func testGitHubAlertBlockquote() {
        let text = "> [!IMPORTANT]"
        let ns = text as NSString
        let parsed = InlineParser.parse(text)
        guard case let .blockquote(level, markerRange, alert, alertRange) = parsed.blockKind else {
            return XCTFail("应识别为引用提示块")
        }
        XCTAssertEqual(level, 1)
        XCTAssertEqual(ns.substring(with: markerRange), ">")
        XCTAssertEqual(alert, .important)
        XCTAssertEqual(alertRange.map { ns.substring(with: $0) }, "[!IMPORTANT]")
    }

    func testTaskListItem() {
        let text = "  - [x] 完成 `InlineParser`"
        let ns = text as NSString
        let parsed = InlineParser.parse(text)
        guard case let .listItem(markerRange, checkboxRange, isChecked) = parsed.blockKind else {
            return XCTFail("应识别为任务列表项")
        }
        XCTAssertEqual(ns.substring(with: markerRange), "-")
        XCTAssertEqual(checkboxRange.map { ns.substring(with: $0) }, "[x]")
        XCTAssertEqual(isChecked, true)
        XCTAssertTrue(parsed.hasInlineCode)
    }

    func testLinkLookupForEditMenu() {
        let text = "请看 [设计说明](docs/safari-tabs.md) 以及 https://example.com/path。"
        let ns = text as NSString
        let parsed = InlineParser.parse(text)

        let mdLinkRange = ns.range(of: "设计说明")
        let hit1 = parsed.linkSpan(for: NSRange(location: mdLinkRange.location + 1, length: 0))
        XCTAssertEqual(hit1?.kind.linkURL, "docs/safari-tabs.md")

        let bareRange = ns.range(of: "https://example.com/path")
        let hit2 = parsed.linkSpan(for: NSRange(location: bareRange.location + 5, length: 0))
        XCTAssertEqual(hit2?.kind.linkURL, "https://example.com/path")

        let plainRange = ns.range(of: "以及")
        XCTAssertNil(parsed.linkSpan(for: NSRange(location: plainRange.location, length: 0)))
    }

    func testNoNestedLinks() {
        let text = "[外层 [内层](https://inner.example) 尾部](docs/outer.md)"
        let parsed = InlineParser.parse(text)
        let mdLinks = parsed.spans.compactMap { span -> String? in
            if case .link(let url, false) = span.kind { return url }
            return nil
        }
        // CommonMark 禁止链接套链接，内层链接生效，外层不生效
        XCTAssertEqual(mdLinks, ["https://inner.example"])
    }

    func testParagraphIndexCacheAndEditShift() {
        let doc = "# 标题\n\n第一段**加粗**\n\n```\nlet x = 1\n```\n\n尾段*斜体*"
        var index = ParagraphIndex(text: doc)
        let ns = doc as NSString

        let p1Range = ns.paragraphRange(for: ns.range(of: "第一段"))
        let pTailRange = ns.paragraphRange(for: ns.range(of: "尾段"))
        let codeRange = ns.paragraphRange(for: ns.range(of: "let x = 1"))

        let p1 = index.parsedParagraph(text: ns.substring(with: p1Range), at: p1Range.location)
        XCTAssertTrue(p1.spans.contains { $0.kind == .strong })

        let pCode = index.parsedParagraph(text: ns.substring(with: codeRange), at: codeRange.location)
        XCTAssertTrue(pCode.isCodeBlock)

        let pTail = index.parsedParagraph(text: ns.substring(with: pTailRange), at: pTailRange.location)
        XCTAssertTrue(pTail.spans.contains { $0.kind == .emphasis })
        XCTAssertEqual(index.cachedParagraphCount, 3)

        // 在第一段插入 2 个字：第一段失效，尾段和代码段偏移自动平移保留
        let insertLoc = p1Range.location + 3
        let edited = ns.replacingCharacters(in: NSRange(location: insertLoc, length: 0), with: "新增")
        let edit = TextEdit(range: NSRange(location: insertLoc, length: 2), changeInLength: 2)
        index.update(after: edit, newText: edited)
        XCTAssertEqual(index.cachedParagraphCount, 2)

        let newTailLoc = pTailRange.location + 2
        let tailText = (edited as NSString).substring(with: NSRange(location: newTailLoc, length: pTailRange.length))
        let pTailAgain = index.parsedParagraph(text: tailText, at: newTailLoc)
        XCTAssertEqual(pTailAgain, pTail)
        XCTAssertEqual(index.cachedParagraphCount, 2) // 命中平移后的缓存
    }

    func testLineIndexLookupAndReverse() {
        let text = "第一行\n第二行\n\n第四行"
        let index = LineIndex(text: text)
        XCTAssertEqual(index.lineCount, 4)
        XCTAssertEqual(index.oneBasedLine(atUTF16Offset: 0), 1)
        XCTAssertEqual(index.oneBasedLine(atUTF16Offset: 4), 2)
        XCTAssertEqual(index.oneBasedLine(atUTF16Offset: 8), 3)
        XCTAssertEqual(index.oneBasedLine(atUTF16Offset: 9), 4)
        XCTAssertEqual(index.utf16Offset(forZeroBasedLine: 0), 0)
        XCTAssertEqual(index.utf16Offset(forZeroBasedLine: 3), 9)
    }

    func testInlineMathSpansAndPriceGuards() {
        let text = "质能方程$E=mc^2$与$a_1 * b_2$成立，花了 $5 和 $10 元，段内 $$x+y$$ 也可。"
        let ns = text as NSString
        let parsed = InlineParser.parse(text)
        let maths = parsed.spans.filter { $0.kind == .mathSpan }
        XCTAssertEqual(maths.count, 3)
        XCTAssertEqual(ns.substring(with: maths[0].wholeRange), "$E=mc^2$")
        XCTAssertEqual(ns.substring(with: maths[0].contentRange), "E=mc^2")
        XCTAssertEqual(ns.substring(with: maths[1].wholeRange), "$a_1 * b_2$")
        XCTAssertEqual(ns.substring(with: maths[2].wholeRange), "$$x+y$$")
        XCTAssertEqual(ns.substring(with: maths[2].openMarkerRange), "$$")
        XCTAssertEqual(ns.substring(with: maths[2].closeMarkerRange), "$$")
        // 公式内的下划线与星号不应被误识别为斜体或加粗
        XCTAssertFalse(parsed.spans.contains { $0.kind == .emphasis || $0.kind == .strong })
        XCTAssertTrue(parsed.hasInlineCode)
    }

    func testEscapedDollarAndBacktickCodeBeatInlineMath() {
        let text = "转义 \\$5 与 \\$10，代码 `$E=mc^2$`，内部转义 $\\text{\\$5}+x$。"
        let ns = text as NSString
        let parsed = InlineParser.parse(text)
        let maths = parsed.spans.filter { $0.kind == .mathSpan }
        XCTAssertEqual(maths.count, 1)
        XCTAssertEqual(ns.substring(with: maths[0].wholeRange), "$\\text{\\$5}+x$")
        XCTAssertEqual(parsed.spans.filter { $0.kind == .codeSpan }.count, 1)
    }
}
