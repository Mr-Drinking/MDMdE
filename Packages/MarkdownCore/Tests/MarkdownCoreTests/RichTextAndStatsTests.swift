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

    /// 照块的结构写：列表套列表、引用和列表里的代码、公式、表格都在原来的位置。
    func testRichTextKeepsTheStructure() {
        for (text, html) in [
            ("- 甲\n  - 乙\n    1. 丙\n- 丁", "<ul><li>甲<ul><li>乙<ol><li>丙</li></ol></li></ul></li><li>丁</li></ul>"),
            ("3. 甲\n4. 乙", "<ol start=\"3\"><li>甲</li><li>乙</li></ol>"),
            ("1. 甲\n   ```sh\n   # 注释\n     ls\n   ```\n2. [ ] 乙", "<ol><li>甲<pre><code># 注释\n  ls</code></pre></li><li>☐ 乙</li></ol>"),
            ("- 甲\n\n  乙", "<ul><li>甲<p>乙</p></li></ul>"),
            ("> **甲\n> 乙**\n>\n> ```\n> > 丙\n> ```\n>\n> $$\n> x\n> $$", "<blockquote><p><strong>甲<br>乙</strong></p>\n<pre><code>&gt; 丙</code></pre>\n<pre><code>x</code></pre></blockquote>"),
            ("| a\\|b | `c\\|d` |\n|-|-|\n| **e | f** | 多 |\n", "<table><thead><tr><th>a|b</th><th><code>c|d</code></th></tr></thead><tbody><tr><td>**e</td><td>f**</td></tr></tbody></table>"),
            ("甲\n<!-- # 不是标题 -->\n\n<div>\n**乙**\n</div>", "<p>甲</p>\n<p>&lt;!-- # 不是标题 --&gt;</p>\n<p>&lt;div&gt;<br>**乙**<br>&lt;/div&gt;</p>"),
            ("[^1]: 甲\n\n    乙", "<p>[^1]: 甲</p>\n<p>乙</p>"), ("---\n没有收尾", "<hr>\n<p>没有收尾</p>"),
        ] { XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment(text), html, text.debugDescription) }
        XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("> 甲\r\n> 乙\r\n"), "<blockquote><p>甲<br>乙</p></blockquote>")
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

    /// 公式照编辑区认：各种写法都留干净的源码，里面的 `*`、`_`、`\\\\` 不当标记；没有收尾的 `$$` 不吞下面的正文。
    func testEveryKindOfFormulaIsCopiedAsSource() {
        let tex = "a_1 * b * c \\\\ d"
        for (open, close) in [("$$", "$$"), ("\\[", "\\]")] {
            XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("甲\n\(open)\n\(tex)\n\(close)\n乙"), "<p>甲</p>\n<pre><code>\(tex)</code></pre>\n<p>乙</p>", open)
            XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("甲\n\n\(open) \(tex) \(close)"), "<p>甲</p>\n<pre><code>\(tex)</code></pre>", open)
            XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("\(open)x\(close) 后文\n\n乙"), "<p><code>x</code> 后文</p>\n<p>乙</p>", open)
        }
        let environment = "\\begin{align}\n\(tex)\n\\end{align}", oneLine = "\\begin{align}\(tex)\\end{align}"
        XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("甲\n\(environment)\n乙"), "<p>甲</p>\n<pre><code>\(environment)</code></pre>\n<p>乙</p>")
        XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment(oneLine), "<pre><code>\(oneLine)</code></pre>")
        XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("行内\\(\(tex)\\)"), "行内<code>\(tex)</code>")
        XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("$$100一张\n\n**粗体**"), "<p>$$100一张</p>\n<p><strong>粗体</strong></p>")
    }

    func testRichTextFiltersUnsafeLinks() {
        let html = RichTextHTMLRenderer.renderBodyFragment("[点我](javascript:alert(1))")
        XCTAssertEqual(html, "点我")
        XCTAssertFalse(html.contains("javascript:"))
    }

    /// 浏览器解析网址时会删掉其中的 Tab 和换行、首尾的 C0 控制符（WHATWG URL 规范），`isSafeHref` 见到任何 ASCII 控制符都不放行。
    /// `[文字](地址)` 里带 C0 控制符的，`InlineParser` 不当链接，走不到 `isSafeHref`，所以直接测它；
    /// DEL 和 GFM 自动链接里夹着的控制符走得到，整套渲染也测一遍。
    /// 只多一个控制符的合法地址也要拦，不然只靠协议白名单也能拦下的 `java\tscript:` 测不出这道检查。
    func testSafeHrefRejectsAnyASCIIControlCharacter() {
        for unsafe in [
            "java\tscript:alert(1)", "java\nscript:alert(1)", "java\rscript:alert(1)",
            "\u{0001}javascript:alert(1)", "javascript\u{0000}:alert(1)", "jav\u{001F}ascript:alert(1)", "javascript\u{007F}:alert(1)",
            "https://example.com/a\tb", "https://example.com/\u{0008}", "mailto:a@example.com\u{0000}",
            "docs/a\u{007F}.md", "#标题\u{001B}",
            "javascript:alert(1)", "JavaScript:alert(1)", " \tjavascript:alert(1)", "data:text/html,x", "vbscript:x",
            "", " \t ",
        ] {
            XCTAssertFalse(RichTextHTMLRenderer.isSafeHref(unsafe), unsafe.debugDescription)
            // 经过整套渲染：写出来的 href 里没有控制符、不是脚本协议（GFM 自动链接认出的 `https://example.com/a` 这类照常）
            for markdown in ["[点我](\(unsafe))", "[点我](<\(unsafe)>)"] {
                for href in hrefs(in: RichTextHTMLRenderer.renderBodyFragment(markdown)) {
                    XCTAssertFalse(href.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }, markdown.debugDescription)
                    XCTAssertFalse(["javascript:", "data:", "vbscript:"].contains { href.lowercased().hasPrefix($0) }, markdown.debugDescription)
                }
            }
        }
        for safe in [
            "https://example.com/a?b=1#c", "http://example.com", "mailto:a@example.com", "tel:+86-10-1234",
            "docs/a:b.md", "./图片/a.png", "#标题", "?q=1", " https://example.com ", "\thttps://example.com\t",
        ] {
            XCTAssertTrue(RichTextHTMLRenderer.isSafeHref(safe), safe.debugDescription)
        }
    }

    /// 渲染结果里所有 `href` 的值
    private func hrefs(in html: String) -> [String] {
        html.components(separatedBy: "href=\"").dropFirst().map { String($0.prefix { $0 != "\"" }) }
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
