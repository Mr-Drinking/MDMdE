// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import AppKit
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

    #if canImport(JavaScriptCore)
    /// 正文里的 HTML 实体拷出去是它说的那个字，和预览显示的一样；代码、公式里的，转义过的，不成实体的照原样。预期取自预览渲染出来的文字。
    func testRichTextShowsTheCharactersEntitiesStandFor() throws {
        let entities = [
            "&copy;", "&nbsp;", "&amp;", "&lt;b&gt;", "&quot;", "&NotEqualTilde;", "&Afr;", "&#169;", "&#xA9;", "&#x1F600;", "&amp;copy;", "&copy;&reg;", "&ast;甲&ast;", "&bsol;&copy;",
            // 不成实体的；编号不成字的换成 U+FFFD
            "&copy", "&Copy;", "&没有;", "&foo;", "&;", "&#;", "a&b;c", "&#0;", "&#xD800;", "&#150;", "&#00000169;", "&#x00000A9;", #"\&copy;"#, #"&copy\;"#,
        ]
        let places = [
            "甲|乙", "# 甲|乙", "- 甲|乙", "**甲|乙**", "[甲|乙](b.md)", "甲`|`乙", "| 甲 |\n| --- |\n| |乙 |", "甲<b>|</b>乙", "> 甲|乙", "```\n甲|乙\n```", "甲$|$乙", "<https://a.com/|>",
        ]
        let cases = places.flatMap { place in entities.map { (place: place, text: place.replacingOccurrences(of: place.hasPrefix("| 甲") ? "| |乙" : "|", with: place.hasPrefix("| 甲") ? "| \($0)乙" : $0)) } }
        let shown: [String] = try PreviewParser.run("(sources) => JSON.stringify(sources.map((s) => MDLinks.md.render(s)))", cases.map(\.text))
        /// 一段 HTML 显示出来的字，空白不计。
        func words(_ html: String) -> String {
            let text = html.replacing(/<[^>]*>/, with: "")
            return [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&amp;", "&")].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .literal) }
                .filter { $0 != "\n" && $0 != " " }
        }
        for ((place, text), html) in zip(cases, shown) {
            XCTAssertEqual(Array(words(RichTextHTMLRenderer.renderBodyFragment(text)).unicodeScalars), Array(words(html).unicodeScalars), "\(place)：\(text)")
        }
        // 解出来的 `<b>` 是字，不能变成标签
        XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("甲&lt;b&gt;乙"), "甲&lt;b&gt;乙")
        // 图片换成文字，说明里的实体、转义也解开
        XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment(#"![甲&copy;\*\&reg;](a.png)"#), "[图片：甲©*&amp;reg;]")
        // YAML 头照原样，它不是 Markdown
        XCTAssertTrue(RichTextHTMLRenderer.renderBodyFragment("---\ntitle: A&copy;B\n---\n").contains("<td>A&amp;copy;B</td>"))
    }
    #endif

    /// 表格的列对齐和 GitHub 一样。右边是 GitHub 的 Markdown 接口（mode: gfm）对左边这段的回答，只抄单元格：写了对齐的列每一格都带 `align`，
    /// 缺的格子也带，没写的什么都不带。
    func testRichTextKeepsColumnAlignment() {
        for (text, github) in [
            ("| 左 | 中 | 右 | 无 |\n| :-- | :-: | --: | --- |\n| 1 | 2 | 3 | 4 |\n| 5 |", """
                <th align="left">左</th><th align="center">中</th><th align="right">右</th><th>无</th><td align="left">1</td><td align="center">2</td><td align="right">3</td><td>4</td>\
                <td align="left">5</td><td align="center"></td><td align="right"></td><td></td>
                """),
            // 两头不写竖线、格子里有转义的竖线、分隔行里有 Tab、一列的表格分隔行没有竖线
            ("甲\\|乙 | 丙 | 丁\n:-: | -: | :-\n\\| | 2", """
                <th align="center">甲|乙</th><th align="right">丙</th><th align="left">丁</th><td align="center">|</td><td align="right">2</td><td align="left"></td>
                """),
            ("|甲|乙|\n|\t:-:\t|-:|  \n|1|2|3|", #"<th align="center">甲</th><th align="right">乙</th><td align="center">1</td><td align="right">2</td>"#),
            ("| 甲 |\n:-:\n| 1 |", #"<th align="center">甲</th><td align="center">1</td>"#),
            // 套在引用、列表里，分隔行前面有 `>` 和缩进
            ("> - | 甲 | 乙 |\n>   | --: | :-: |\n>   | 1 | 2 |", #"<th align="right">甲</th><th align="center">乙</th><td align="right">1</td><td align="center">2</td>"#),
            ("1. 甲\n\n   > | 乙 | 丙 |\n   > | --- | --: |\n   > | 1 | 2 |", #"<th>乙</th><th align="right">丙</th><td>1</td><td align="right">2</td>"#),
            ("> > | 甲 | 乙 |\n>> | :-: | --- |\n> > | 1 | 2 |", #"<th align="center">甲</th><th>乙</th><td align="center">1</td><td>2</td>"#),
        ] {
            let cells = RichTextHTMLRenderer.renderBodyFragment(text).matches(of: /<(t[hd])\b.*?<\/\1>/).map { String($0.output.0) }
            XCTAssertEqual(cells.joined(), github, text.debugDescription)
        }
    }

    /// 只有 `align` 不够，样式表会盖掉它。粘贴到别的 App 要先转成富文本，照系统转出来的看每一格靠哪边；没写对齐的，表头和正文都靠左。
    func testRichTextColumnAlignmentSurvivesTheStyleSheet() throws {
        let html = RichTextHTMLRenderer.renderDocument("| 左头 | 中头 | 右头 | 无头 |\n| :-- | :-: | --: | --- |\n| 左 | 中 | 右 | 无 |")
        let text = try NSAttributedString(data: Data(html.utf8), options: [.documentType: NSAttributedString.DocumentType.html], documentAttributes: nil)
        let names: [NSTextAlignment: String] = [.left: "靠左", .center: "居中", .right: "靠右"]
        var shown: [String: String] = [:]
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { style, range, _ in
            shown[text.attributedSubstring(from: range).string.trimmingCharacters(in: .whitespacesAndNewlines)] = (style as? NSParagraphStyle).flatMap { names[$0.alignment] }
        }
        XCTAssertEqual(shown, ["左头": "靠左", "中头": "居中", "右头": "靠右", "无头": "靠左", "左": "靠左", "中": "居中", "右": "靠右", "无": "靠左"])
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

    /// 浏览器解析网址时会删掉其中的 Tab 和换行、首尾的 C0 控制符（WHATWG URL 规范），`href(for:)` 见到任何控制符、换行都不放行。
    /// `[文字](地址)` 里带 C0 控制符的，`InlineParser` 不当链接，走不到 `href(for:)`，所以直接测它；
    /// DEL 和 GFM 自动链接里夹着的控制符走得到，整套渲染也测一遍。
    /// 只多一个控制符的合法地址也要拦，不然只靠协议白名单也能拦下的 `java\tscript:` 测不出这道检查。
    func testSafeHrefRejectsAnyControlCharacter() {
        for unsafe in [
            "java\tscript:alert(1)", "java\nscript:alert(1)", "java\rscript:alert(1)",
            "\u{0001}javascript:alert(1)", "javascript\u{0000}:alert(1)", "jav\u{001F}ascript:alert(1)", "javascript\u{007F}:alert(1)",
            "https://example.com/a\tb", "https://example.com/\u{0008}", "mailto:a@example.com\u{0000}",
            "docs/a\u{007F}.md", "#标题\u{001B}",
            "javascript:alert(1)", "JavaScript:alert(1)", " \tjavascript:alert(1)", "data:text/html,x", "vbscript:x",
            // Mac 把网页转成富文本时会去掉打头的这三种换行，后面的协议就露出来了
            "\u{2028}javascript:alert(1)", "\u{2029} sms:10086", "\u{85}file:///etc/hosts", " \u{2028}javascript:alert(1)",
            "", " \t ",
        ] {
            XCTAssertNil(RichTextHTMLRenderer.href(for: unsafe), unsafe.debugDescription)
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
            "docs/a%3Ab.md", "./图片/a.png", "#标题", "?q=1", " https://example.com ", "\thttps://example.com\t",
        ] {
            XCTAssertEqual(RichTextHTMLRenderer.href(for: safe), safe.trimmingCharacters(in: .whitespaces), safe.debugDescription)
        }
    }

    /// 名字里有冒号的是路径，拷出去链接还在，指的还是那一篇；像协议的照旧只留打得开的几种。哪些算路径，和编辑区里点开的一样。
    /// 相对链接里的冒号都写成`%3A`：Mac 把网页转成富文本时先去掉`./`、`x/../`再认协议，照原样写就绕过了检查。
    func testRichTextLinksWithColons() {
        for (address, written) in [
            ("12:30.md", "12%3A30.md"), ("会议:记录.md", "会议%3A记录.md"), ("2026-12-27T12:12.md#一", "2026-12-27T12%3A12.md#一"),
            ("10:30 会议/甲.md", "10%3A30 会议/甲.md"), ("12%3A30.md", "12%3A30.md"), ("./a:b.md", "./a%3Ab.md"), ("笔记/a:b.md", "笔记/a%3Ab.md"),
            ("甲.md", "甲.md"), ("./sms:10086", "./sms%3A10086"), ("x/../file:///etc/hosts", "x/../file%3A///etc/hosts"), ("./javascript:\u{301}alert", "./javascript%3A\u{301}alert"),
        ] {
            XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("[去](<\(address)>)"), "<a href=\"\(written)\">去</a>", address)
            let destination = LinkDestination(href: address, in: "笔记/稿.md")
            guard case .path = destination else { XCTFail(address); continue }
            XCTAssertEqual(LinkDestination(href: written, in: "笔记/稿.md"), destination, address)
        }
        for (address, isKept) in [
            ("a:b.md", false), ("v1.2:计划.md", false), ("sms:10086", false), ("file:///etc/hosts", false), ("javascript:\u{301}alert", false),
            ("https://a.com:8080/a", true), ("HTTPS://a.com", true), ("mailto:a@b.c", true), ("tel:10086", true), ("//a.com:8080/a", true),
        ] {
            XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("[去](<\(address)>)"), isKept ? "<a href=\"\(address)\">去</a>" : "去", address)
            XCTAssertEqual(LinkDestination(href: address, in: "笔记/稿.md"), .external, address)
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
