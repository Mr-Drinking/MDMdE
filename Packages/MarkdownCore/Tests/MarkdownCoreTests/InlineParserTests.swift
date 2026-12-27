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

    /// 逐条对照 GitHub 的实际渲染结果（scripts/gen-github-fixtures.mjs 生成）。
    func testMatchesGitHubInlineFixtures() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "inline-cases", withExtension: "json", subdirectory: "Fixtures"))
        let cases = try JSONDecoder().decode([FixtureCase].self, from: Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(cases.count, 35)

        var mismatches: [String] = []
        for c in cases {
            let parsed = InlineParser.parse(c.input)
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
        XCTAssertTrue(mismatches.isEmpty, "与 GitHub 不一致 \(mismatches.count) 条：\n\(mismatches.joined(separator: "\n"))")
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
    }

    /// 引用、列表套着别的块时，每一行是什么。一行写成：种类、行首的标记、在不在引用里（「引」）。
    func testBlocksInsideQuotesAndLists() {
        func describe(_ text: String) -> [String] {
            var index = ParagraphIndex(text: text)
            let ns = text as NSString, lines = text.components(separatedBy: "\n")
            return lines.enumerated().map { number, line in
                let start = index.lineIndex.utf16Offset(forZeroBasedLine: number)
                let parsed = index.parsedParagraph(text: number == lines.count - 1 ? line : line + "\n", at: start)
                func words(_ range: NSRange) -> String { ns.substring(with: NSRange(location: start + range.location, length: range.length)).trimmingCharacters(in: .newlines) }
                let kind = switch parsed.blockKind {
                case .paragraph: "字"
                case .codeBlock(let markers): "代码" + markers.map { "[\(words($0))]" }.joined()
                case .heading(let level, let marker, _): "标题\(level)[\(words(marker))]"
                case .blockquote(let level, _, let alert, _): "引用\(level)\(alert?.rawValue ?? "")"
                case .listItem(let marker, _, let isChecked): "列表[\(words(marker))]\(isChecked.map { $0 ? "完" : "未" } ?? "")"
                case .thematicBreak: "线"
                case .setextUnderline(let level): "下划线\(level)"
                }
                return ([kind] + parsed.containerMarkers.map { words($0.range) } + (parsed.isQuoted ? ["引"] : [])).joined(separator: " ")
            }
        }
        for (text, expected) in [
            ("> 甲\n接着\n\n乙", ["引用1 > 引", "字 引", "字", "字"]),
            ("> # 题 #\n> 甲\n> ===\n> ---", ["标题1[#] > 引", "标题1[] > 引", "下划线1 > 引", "线 > 引"]),
            ("> - 甲\n>   乙\n> > 丙", ["列表[-] > - 引", "引用1 > 引", "引用2 > > 引"]),
            ("- # 题\n- [x] 甲\n- > 乙\n- - 丙\n-", ["标题1[#] -", "列表[-]完 -", "列表[-] - > 引", "列表[-] - -", "列表[-] -"]),
            ("1. ```sh\n   ls\n   ```", ["代码[```sh] 1.", "代码", "代码[   ```]"]),
            ("> ```\n> - 甲\n> ```", ["代码[```] > 引", "代码 > 引", "代码[```] > 引"]),
            ("- $$\n  x\n  $$", ["代码[$$] -", "代码", "代码[$$]"]),
            // 提示块的标题只能是最外层引用的头一段
            ("> [!TIP]\n> 甲\n>\n> [!NOTE]", ["引用1TIP > 引", "引用1 > 引", "引用1 > 引", "引用1 > 引"]), ("- > [!TIP]", ["列表[-] - > 引"]),
            ("| 甲 |\n| - |\n| 乙 |\n\n[a]: b\n<div>\n# 甲", ["字", "字", "字", "字", "字", "字", "字"]),
            ("[^a]: # 题\n\n    甲", ["标题1[#]", "字", "字"]),
        ] { XCTAssertEqual(describe(text), expected, text.debugDescription) }
    }

    /// 跨行的强调切成一行一截：行首的 `>`、缩进不算，前面几行连着换行。
    func testSpansAcrossLinesSkipTheLineStarts() {
        let text = "> - ~~甲\n>     乙\n>   丙~~ 丁", ns = text as NSString
        var index = ParagraphIndex(text: text), start = 0, found: [[String]] = []
        while start < ns.length {
            let range = ns.paragraphRange(for: NSRange(location: start, length: 0)), line = ns.substring(with: range) as NSString
            found += index.parsedParagraph(text: line as String, at: start).spans.map { [$0.wholeRange, $0.openMarkerRange, $0.contentRange, $0.closeMarkerRange].map(line.substring(with:)) }
            start = NSMaxRange(range)
        }
        XCTAssertEqual(found, [["~~甲\n", "~~", "甲\n", ""], ["乙\n", "", "乙\n", ""], ["丙~~", "", "丙", "~~"]])
    }

    /// 一行表格再长，每一格照样看；只有合起来扫的长段落才只看前后几行。
    func testEveryCellOfALongTableRow() {
        let cells = (0..<30).map { "\(String(repeating: "字", count: 800))**第\($0)格**" }, row = "|" + cells.joined(separator: "|") + "|\n"
        let parsed = InlineParser.parse(row + String(repeating: "|-", count: 30) + "|\n")
        XCTAssertEqual(parsed.spans.filter { $0.kind == .strong }.count, 30)
    }

    /// 折行后对齐到正文第一个字：行首的引用标记也算在前面。标题、代码写在编号后面的也对齐，写在项目符号后面的不管。
    func testHangingIndentCountsEverythingBeforeTheWords() {
        for (text, start) in [
            ("- 甲", 2), ("> - 甲", 4), ("> 1.  [ ] 甲", 10), ("- - 甲", 4), ("- ", 2), ("-", 1), ("1. # 题", 3), ("> 1)  ```", 6), ("- 1. ---", 5), ("1. - # 题", 3), ("1.      码", 3),
        ] {
            XCTAssertEqual(InlineParser.parse(text).listContentStartUTF16, start, text)
        }
        for text in ["> 甲", "甲", "- # 题", "- ```"] { XCTAssertNil(InlineParser.parse(text).listContentStartUTF16, text) }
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

    /// 裸网址到哪儿为止、写在链接文字里算不算链接。预期是预览的 markdown-it 对同一段字渲染出来的。
    func testBareAddressesStopAtTheBracket() {
        for (text, addresses, links) in [
            ("[https://a.com](b.md)", [], ["b.md"]), ("[见https://a.com/x](b.md)", [], ["b.md"]), ("[https://a.com]()", [], [""]), ("![https://a.com](b.png)", [], ["b.png"]),
            ("[https://a.com](https://a.com)", [], ["https://a.com"]), ("[https://a.com **粗**](b.md)和https://c.com", ["https://c.com"], ["b.md"]),
            ("[https://a.com/a[1]](b.md)", [], ["b.md"]), ("[https://a.com]", ["https://a.com"], []), ("[a https://a.com", ["https://a.com"], []),
            ("https://a.com/[x]", ["https://a.com/[x]"], []), ("https://a.com/[x]y", ["https://a.com/[x]y"], []), ("https://a.com/a_[b](c)", ["https://a.com/a_[b](c)"], []),
            ("https://a.com/x]y", ["https://a.com/x"], []), ("https://a.com/x].", ["https://a.com/x"], []),
            ("https://a.com/x[y", ["https://a.com/x"], []), ("https://a.com/(x)(y", ["https://a.com/(x)"], []),
            // 末尾的标记是正文的
            ("**https://a.com/b**", ["https://a.com/b"], []), ("~~见 https://a.com/b.~~", ["https://a.com/b"], []),
            // 到中文标点为止
            ("他说“见https://a.com/b”，然后", ["https://a.com/b"], []), ("https://a.com/b…后", ["https://a.com/b"], []), ("https://a.com/b——后", ["https://a.com/b"], []), ("https://a.com/b～后", ["https://a.com/b"], []), ("~https://a.com/b~。", ["https://a.com/b"], []), ("_https://a.com/b_c_", ["https://a.com/b_c"], []),
            // 尖括号括着的写在链接文字里，照样是一个链接
            ("[<https://a.com>](b.md)", ["https://a.com"], ["b.md"]),
        ] as [(String, [String], [String])] {
            let spans = InlineParser.parse(text).spans
            XCTAssertEqual(spans.compactMap { if case .autolink(let url) = $0.kind { url } else { nil } }, addresses, text)
            XCTAssertEqual(spans.compactMap { if case .link(let url, _) = $0.kind { url } else { nil } }, links, text)
        }
        XCTAssertEqual(
            RichTextHTMLRenderer.renderDocument("[https://a.com](https://a.com/b)").components(separatedBy: "<a href=\"").dropFirst().map { $0.prefix { $0 != "\"" } },
            ["https://a.com/b"], "拷贝成富文本也只有一个链接"
        )
    }

    /// 超过两万字、没有空行的一段每行只看前后几行：单个的 `~` 只在同一行里配，不然相邻几行各数各的，每行都从 `~` 划到行尾。
    func testSingleTildesInAVeryLongParagraph() {
        func struck(_ line: String) -> [String] {
            let text = (0..<1200).map { _ in line }.joined(separator: "\n"), source = text as NSString
            XCTAssertGreaterThan(source.length, 20_000)
            var index = ParagraphIndex(text: text)
            return [0, 1, 30, 31, 32, 1199].map { number in
                let range = NSRange(location: number * (line.utf16.count + 1), length: line.utf16.count + (number == 1199 ? 0 : 1)), row = source.substring(with: range)
                return index.parsedParagraph(text: row, at: range.location).spans.filter { $0.kind == .strikethrough }.map { (row as NSString).substring(with: $0.contentRange) }.joined(separator: "|")
            }
        }
        XCTAssertEqual(struck("工期3~5天，正文正文正文正文正文正文"), Array(repeating: "", count: 6))
        XCTAssertEqual(struck("工期3~5天，返工6~10天，正文正文正文"), Array(repeating: "5天，返工6", count: 6))
        XCTAssertEqual(struck("划掉的~~两个~~照旧，正文正文正文正文"), Array(repeating: "两个", count: 6))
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

    func testParagraphIndexFollowsEdits() {
        let doc = "# 标题\n\n第一段**加粗**\n\n```\nlet x = 1\n```\n\n尾段*斜体*"
        var index = ParagraphIndex(text: doc)
        let ns = doc as NSString

        let p1Range = ns.paragraphRange(for: ns.range(of: "第一段"))
        let pTailRange = ns.paragraphRange(for: ns.range(of: "尾段"))
        let codeRange = ns.paragraphRange(for: ns.range(of: "let x = 1"))

        let p1 = index.parsedParagraph(text: ns.substring(with: p1Range), at: p1Range.location)
        XCTAssertTrue(p1.spans.contains { $0.kind == .strong })

        let pCode = index.parsedParagraph(text: ns.substring(with: codeRange), at: codeRange.location)
        guard case .codeBlock = pCode.blockKind else { return XCTFail("应识别为代码块") }

        let pTail = index.parsedParagraph(text: ns.substring(with: pTailRange), at: pTailRange.location)
        XCTAssertTrue(pTail.spans.contains { $0.kind == .emphasis })

        // 在第一段插入 2 个字：后面的只是平移
        let insertLoc = p1Range.location + 3
        let edited = ns.replacingCharacters(in: NSRange(location: insertLoc, length: 0), with: "新增")
        let edit = TextEdit(range: NSRange(location: insertLoc, length: 2), changeInLength: 2)
        index.update(after: edit, newText: edited)

        let newTailLoc = pTailRange.location + 2
        let tailText = (edited as NSString).substring(with: NSRange(location: newTailLoc, length: pTailRange.length))
        let pTailAgain = index.parsedParagraph(text: tailText, at: newTailLoc)
        XCTAssertEqual(pTailAgain, pTail)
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
