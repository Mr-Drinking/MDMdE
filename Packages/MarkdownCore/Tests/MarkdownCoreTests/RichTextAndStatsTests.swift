// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class RichTextAndStatsTests: XCTestCase {

    func testRichTextWholeLineInlineSpan() {
        XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("**重点**"), "<strong>重点</strong>")
        XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("*italic*"), "<em>italic</em>")
        XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("~~删掉~~"), "<del>删掉</del>")
        XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("`code()`"), "<code>code()</code>")
    }

    func testRichTextRespectsCJKEmphasisRulesAndHTMLTags() {
        // GitHub 规则下不生效的加粗原样保留
        let failed = RichTextHTMLRenderer.renderBodyFragment("这是**“重点”**后文")
        XCTAssertEqual(failed, "这是**“重点”**后文")

        // HTML 标签强调正常转换
        let htmlStrong = RichTextHTMLRenderer.renderBodyFragment("这是<strong>“重点”</strong>后文")
        XCTAssertEqual(htmlStrong, "这是<strong>“重点”</strong>后文")
    }

    func testRichTextNestedAndBlocks() {
        let md = """
        ---
        title: 斟酌
        author: Mr. Drinking
        ---

        # 标题

        一段含 **加粗与 *斜体*** 以及 [链接](https://example.com) 的正文。

        > 引用第一行
        > 引用第二行

        - [x] 已完成
        - [ ] 未完成

        | 列一 | 列二 |
        | --- | --- |
        | A | B |
        """
        let html = RichTextHTMLRenderer.renderBodyFragment(md)
        XCTAssertTrue(html.contains("<tr><th>title</th><td>斟酌</td></tr>"))
        XCTAssertTrue(html.contains("<tr><th>author</th><td>Mr. Drinking</td></tr>"))
        XCTAssertTrue(html.contains("<h1>标题</h1>"))
        XCTAssertTrue(html.contains("<strong>加粗与 <em>斜体</em></strong>"))
        XCTAssertTrue(html.contains("<a href=\"https://example.com\">链接</a>"))
        XCTAssertTrue(html.contains("<blockquote><p>引用第一行<br>引用第二行</p></blockquote>"))
        XCTAssertTrue(html.contains("<ul><li>☑ 已完成</li><li>☐ 未完成</li></ul>"))
        XCTAssertTrue(html.contains("<table><thead><tr><th>列一</th><th>列二</th></tr></thead><tbody><tr><td>A</td><td>B</td></tr></tbody></table>"))
    }

    func testRichTextMathStaysCleanWithoutKaTeXDuplication() {
        let md = """
        行内公式 $E = mc^2$ 测试。

        $$
        \\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}
        $$

        $$a^2 + b^2 = c^2$$
        """
        let doc = RichTextHTMLRenderer.renderDocument(md)
        XCTAssertFalse(doc.contains("katex-mathml"))
        XCTAssertFalse(doc.contains("katex-html"))
        XCTAssertTrue(doc.contains("font-synthesis-style: none"))
        XCTAssertTrue(doc.contains("<pre><code>\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}</code></pre>"))
        XCTAssertTrue(doc.contains("<pre><code>a^2 + b^2 = c^2</code></pre>"))
    }

    func testRichTextFiltersUnsafeLinks() {
        let html = RichTextHTMLRenderer.renderBodyFragment("[点我](javascript:alert(1))")
        XCTAssertEqual(html, "点我")
        XCTAssertFalse(html.contains("javascript:"))
    }

    func testWordCounterLinesParagraphsAndReadingTime() {
        XCTAssertEqual(WordCounter.count(""), TextStatistics())

        let sample = """
        第一段第一行
        第一段第二行

        Second paragraph with 4 words.
        """
        let stats = WordCounter.count(sample)
        XCTAssertEqual(stats.lines, 4)
        XCTAssertEqual(stats.paragraphs, 2)
        XCTAssertEqual(stats.cjkCharacters, 12)
        XCTAssertEqual(stats.latinWords, 5)
        XCTAssertEqual(stats.words, 17)
        XCTAssertGreaterThanOrEqual(stats.estimatedReadingSeconds, 1)

        // 400 个汉字约 60 秒
        let fourHundred = String(repeating: "字", count: 400)
        XCTAssertEqual(WordCounter.count(fourHundred).estimatedReadingSeconds, 60)
    }
}
