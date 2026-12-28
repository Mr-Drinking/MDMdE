// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
import Foundation
@testable import MarkdownCore

/// 点格式栏的加粗、斜体、删除线。
enum FormatBar {
    static func press(_ marker: InlineMarker, on text: String, selecting selection: NSRange) -> (text: String, selection: NSRange)? {
        FormatToggle.toggleInline(marker, selection: selection, in: ParagraphIndex(text: text)).map {
            ((text as NSString).replacingCharacters(in: $0.replaceRange, with: $0.replacement), $0.newSelection)
        }
    }

    /// `«»` 圈着选中的字，`‸` 是光标。
    static func read(_ marked: String) -> (String, NSRange) {
        let parts = marked.components(separatedBy: CharacterSet(charactersIn: "«»‸"))
        return (parts.joined(), NSRange(location: parts[0].utf16.count, length: parts.count > 2 ? parts[1].utf16.count : 0))
    }

    static func write(_ text: String, _ selection: NSRange) -> String {
        let marked = NSMutableString(string: text)
        if selection.length > 0 { marked.insert("»", at: NSMaxRange(selection)) }
        marked.insert(selection.length > 0 ? "«" : "‸", at: selection.location)
        return marked as String
    }
}

final class FormatToggleTests: XCTestCase {

    private func apply(_ edit: FormatEdit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.replaceRange, with: edit.replacement)
    }

    /// 点一次以后是什么样。`«»` 圈着选中的字，`‸` 是光标。加上去的再点一次就还原。
    private func check(_ marker: InlineMarker, _ before: String, _ after: String, line: UInt = #line) {
        let (text, selection) = FormatBar.read(before)
        guard let once = FormatBar.press(marker, on: text, selecting: selection) else { return XCTFail("没有动：\(before)", line: line) }
        XCTAssertEqual(FormatBar.write(once.text, once.selection), after, line: line)
        guard once.text.utf16.count > text.utf16.count else { return }
        XCTAssertEqual(FormatBar.press(marker, on: once.text, selecting: once.selection)?.text, text, "再点一次，\(once.text)", line: line)
    }

    /// 变样的正好是选中的字：标记两边是标点、同一段前面有失效的 `**`，插 `**` 会变错字，就插标签。
    func testStylesExactlyTheSelectedWords() {
        for (marker, before, after) in [
            (InlineMarker.strong, "中文«加粗»中文", "中文**«加粗»**中文"), (.emphasis, "make this «bold» now", "make this *«bold»* now"),
            (.strong, "选中« 带空格 »的词", "选中 **«带空格»** 的词"),
            (.strong, "这是«“重点”»后文", "这是<strong>«“重点”»</strong>后文"), (.emphasis, "这是«“重点”»后文", "这是<em>«“重点”»</em>后文"),
            (.strikethrough, "这是«“重点”»后文", "这是<del>«“重点”»</del>后文"),
            (.strong, "这是«重点。»后文", "这是<strong>«重点。»</strong>后文"), (.strong, "这是«重点»。后文", "这是**«重点»**。后文"),
            // ¥ 在 CommonMark 0.31 里算标点，GitHub 上不算：两边都要生效
            (.strong, "价格«¥100»元", "价格<strong>«¥100»</strong>元"), (.strong, "重点«→»后文", "重点<strong>«→»</strong>后文"),
            // GitHub 判断 `*` 时当旁边的 `~` 不存在，反过来不跳过
            (.strong, "中~~«“重点”»~~中", "中~~<strong>«“重点”»</strong>~~中"), (.strong, "他~~«重点»~~ 他", "他<strong>~~«重点»~~</strong> 他"),
            (.strikethrough, "中**«“重点”»**中", "中**~~«“重点”»~~**中"),
            // 前面、后面有失效的 `**`
            (.strong, "这是**“重点”**后文，还有«别的»", "这是**“重点”**后文，还有<strong>«别的»</strong>"),
            (.emphasis, "这是*“重点”*后文，还有«别的»", "这是*“重点”*后文，还有<em>«别的»</em>"),
            (.strikethrough, "这是~~“重点”~~后文，还有«别的»", "这是~~“重点”~~后文，还有<del>«别的»</del>"),
            (.strikethrough, "这是**“重点”**后文，还有«别的»", "这是**“重点”**后文，还有~~«别的»~~"),
            (.strong, "先是«别的»，再**“重点”**后文", "先是**«别的»**，再**“重点”**后文"),
            // GitHub 上生效、CommonMark 0.31 里失效的
            (.strong, "价格**¥100**元，还有«别的»", "价格**¥100**元，还有<strong>«别的»</strong>"),
            // 一段有几行；隔着空行、在别的格里的不相干
            (.strong, "> 这是**“重点”**后文，\r\n> 还有«别的»", "> 这是**“重点”**后文，\r\n> 还有<strong>«别的»</strong>"),
            (.strong, "这是**“重点”**后文\n\n还有«别的»", "这是**“重点”**后文\n\n还有**«别的»**"),
            (.strong, "| 甲**“乙”**丙 | 丁«戊» |\n| - | - |", "| 甲**“乙”**丙 | 丁**«戊»** |\n| - | - |"),
            // 挨着别的样式、里面套着同一种
            (.strong, "*«重点»*", "***«重点»***"), (.emphasis, "a**«b»**c", "a***«b»***c"), (.strong, "«[官网](u)»后", "«[**官网**](u)»后"),
            (.strong, "«甲**乙**丙»", "<strong>«甲**乙**丙»</strong>"),
            // 边上挨着一对标记，插在里面那一对会失效，或者里面不认标记，就插在外面
            (.strong, "中~~«重点»~~中", "中<strong>~~«重点»~~</strong>中"), (.strikethrough, "中**«重点»**中", "中<del>**«重点»**</del>中"),
            (.strong, "中~~重«点»~~中", "中~~重<strong>«点»~~</strong>中"), (.strong, "中~«~重点»~~中", "中<strong>~«~重点»~~</strong>中"),
            (.strikethrough, "中***«重点»***中", "中<del>***«重点»***</del>中"), (.strong, "用`«npm install»`装", "用<strong>`«npm install»`</strong>装"),
            (.strong, "\\«*»甲", "<strong>\\«*»</strong>甲"), (.strong, "«$x$甲»", "**«$x$甲»**"),
            // 紧挨着失效的 `**`，插什么都会让它跟着生效
            (.strong, "还有«别的»**“重点”**，后文", "还有<strong>«别的»</strong>**“重点”**，后文"),
            // 网址后面紧跟着中文
            (.strong, "见https://a.com/b«后文»", "见https://a.com/b<strong>«后文»</strong>"), (.strong, "见«https://a.com/b»后文", "见<strong>«https://a.com/b»</strong>后文"),
            // 单个的 `~` 在 GitHub 上也是删除线，和新插的 `~~` 配不上
            (.strong, "工期3~5天，返工6~10天，还有«别的»", "工期3~5天，返工6~10天，还有**«别的»**"), (.strikethrough, "工期3~5天，还有«别的»", "工期3~5天，还有~~«别的»~~"),
            (.strikethrough, "工期«3~5天»，", "工期~~«3~5天»~~，"),
            (.strong, "看 «www.a.com» 吧", "看 **«www.a.com»** 吧"), (.strikethrough, "«看 www.a.com»", "~~«看 www.a.com»~~"),
            // `<strong>www.` 在 GitHub 上不是链接，把前面的空格也圈进来
            (.strong, "访问 «www.a.com»即可，谢谢", "访问<strong> «www.a.com»</strong>即可，谢谢"), (.strikethrough, "看 «www.a.com。»后文", "看<del> «www.a.com。»</del>后文"),
            // 不和前面的链接交错
            (.strong, "看«[官网](u) www.a.com»即可", "看<strong>«[官网](u) www.a.com»</strong>即可"), (.strong, "看«[官网](u) https://a.com»即可", "看<strong>«[官网](u) https://a.com»</strong>即可"),
            // HTML 块里 `**` 就是星号
            (.strong, "<div>\n甲«乙»\n</div>", "<div>\n甲<strong>«乙»</strong>\n</div>"),
        ] { check(marker, before, after) }
    }

    /// 选中整行时，行首的标记、表格的竖线不算在内；选中几行时只管头一行有字的，表格只管一格。
    func testLeavesLineMarkersAlone() {
        for (before, after) in [
            ("«- 甲乙»", "- **«甲乙»**"), ("«1. [x] 甲乙\n»", "1. [x] **«甲乙»**\n"), ("«> - 甲乙»", "> - **«甲乙»**"), ("«## 题 ##»", "## **«题»** ##"),
            ("甲«\n\n- 乙\n丙»", "甲\n\n- **«乙»**\n丙"), ("«甲\n===»", "**«甲»**\n==="), ("| 甲 | 乙 |\n| - | - |\n«| 丙 | 丁 |»", "| 甲 | 乙 |\n| - | - |\n| **«丙»** | 丁 |"),
            ("«[^1]: 注»", "[^1]: **«注»**"),
        ] { check(.strong, before, after) }
    }

    /// 选中的字已经是这种样式：去掉。`**`、标签都认，跨几行的整个去掉。
    func testRemovesTheStyleAroundTheSelection() {
        for (before, after) in [
            ("中**«重点»**中", "中«重点»中"), ("中**重‸点**中", "中重‸点中"), ("**重«点»**", "重«点»"), ("«**重点**»", "«重点»"), ("**hello«**» world", "«hello» world"),
            ("<b class=\"a\">«重点»</b>", "«重点»"), ("**外<strong>«内»</strong>外**", "**外«内»外**"),
            // 手打的 `**¥100**` 在 GitHub 上是粗体，编辑区也认
            ("价格**«¥100»**元", "价格«¥100»元"), ("温度**30‸℃**以上", "温度30‸℃以上"), ("中**«~~重点~~»**中", "中«~~重点~~»中"),
            ("> **甲\n> 乙«丙»\n> 丁** 戊", "> 甲\n> 乙«丙»\n> 丁 戊"), ("**甲\n乙‸丙**", "甲\n乙‸丙"), ("- **甲\n«  乙»**", "- 甲\n  «乙»"),
        ] { check(.strong, before, after) }
        for (before, after) in [
            ("中~«重点»~中", "中«重点»中"), ("中~~重‸点~~中", "中重‸点中"), ("“~重‸点~”", "“重‸点”"),
        ] { check(.strikethrough, before, after) }
        // 单个的 `~` 挨着数字、`/` 的是正文，删掉意思就变了
        for (before, after) in [
            ("工期3~5天，«返工»6~10天", "工期3\\~5天，«返工»6\\~10天"), ("工期3~‸5天，返工6~10天", "工期3\\~‸5天，返工6\\~10天"), ("~/a，«重点»，~/b", "\\~/a，«重点»，\\~/b"),
            ("工期3«~»5天，返工6~10天", "工期3\\~«5天，返工6»\\~10天"),
        ] {
            let (text, selection) = FormatBar.read(before)
            XCTAssertEqual(FormatBar.press(.strikethrough, on: text, selecting: selection).map { FormatBar.write($0.text, $0.selection) }, after)
        }
    }

    /// 没有选中时插一对空的，光标在中间；接下来打的字会让别的变样，就插标签。夹在空的一对中间再点，拿掉这一对。
    func testCaretBetweenAPair() {
        for (marker, before, after) in [
            (InlineMarker.strong, "前缀 ‸后缀", "前缀 **‸**后缀"), (.strong, "‸", "**‸**"), (.strikethrough, "甲\n‸\n乙", "甲\n~~‸~~\n乙"),
            (.strong, "这是**“重点”**后文，还有‸", "这是**“重点”**后文，还有<strong>‸</strong>"), (.strong, "这是**“重点”**后文，‸", "这是**“重点”**后文，**‸**"),
            // 先点粗体再点斜体，一个字都没打
            (.emphasis, "前**‸**后", "前***‸***后"), (.strong, "前***‸***后", "前*‸*后"), (.emphasis, "前***‸***后", "前**‸**后"),
            (.strong, "前<strong>‸</strong>后", "前‸后"), (.emphasis, "前<em>‸</em>后", "前‸后"), (.strikethrough, "前<del>‸</del>后", "前‸后"),
        ] { check(marker, before, after) }
    }

    /// 插进去只会变成字的地方不动：代码、公式、网址、标签、注释里的一截，提示块的标题；没有选中字的也不动。
    func testLeavesTheTextAloneWhereNothingWorks() {
        for before in [
            "甲`乙«丙»`", "甲`乙‸丙`", "$a«b»c$", "[官网](https://a.com/«b»)", "见 https://a.com/«b»c", "见 www.a.com/«b»c", "<https://a.com/«b»>", "<a href=\"«b»\">", "<!-- 甲«乙»\n丙 -->",
            "> «[!NOTE]»", "[甲]: «https»://a.com", "```\n甲«乙»\n```", "甲« »乙", "«- »甲", "«\n»甲", "| 甲«|»乙 |\n| - | - |",
        ] {
            let (text, selection) = FormatBar.read(before)
            for marker in InlineMarker.allCases { XCTAssertNil(FormatBar.press(marker, on: text, selecting: selection)?.text, before) }
        }
        // 只能插标签，可是 `<strong>www.` 在 GitHub 上不是链接，前面又没有空格可圈
        let (text, selection) = FormatBar.read("«www.a.com»即可")
        XCTAssertNil(FormatBar.press(.strong, on: text, selecting: selection)?.text)
    }

    func testToggleInlineCodeHandlesBackticksInside() {
        let original = "写 a`b 代码"
        let sel = (original as NSString).range(of: "a`b")
        let added = FormatToggle.toggleInlineCode(in: original, selection: sel)
        let afterAdd = apply(added, to: original)
        XCTAssertEqual(afterAdd, "写 ``a`b`` 代码")

        let removed = FormatToggle.toggleInlineCode(in: afterAdd, selection: added.newSelection)
        XCTAssertEqual(apply(removed, to: afterAdd), original)
    }

    func testToggleBlockMutuallyExclusive() {
        let line = "普通段落"
        let e1 = FormatToggle.toggleBlock(.heading(2), in: line, selection: NSRange(location: 2, length: 0))
        let s1 = apply(e1, to: line)
        XCTAssertEqual(s1, "## 普通段落")
        XCTAssertEqual(e1.newSelection, NSRange(location: 5, length: 0))

        // 标题切引用：互斥替换而非叠成 `> ## `
        let e2 = FormatToggle.toggleBlock(.blockquote, in: s1, selection: e1.newSelection)
        let s2 = apply(e2, to: s1)
        XCTAssertEqual(s2, "> 普通段落")
        XCTAssertEqual(e2.newSelection, NSRange(location: 4, length: 0))

        // 再次点击引用：去掉前缀
        let e3 = FormatToggle.toggleBlock(.blockquote, in: s2, selection: e2.newSelection)
        XCTAssertEqual(apply(e3, to: s2), line)
        XCTAssertEqual(e3.newSelection, NSRange(location: 2, length: 0))
    }

    /// 粘贴网址、「拷贝路径」拷的。`|` 是插入点，一对 `|` 之间是选中的字，`@` 是写进去的地址。
    func testPastingALink() {
        func paste(_ address: String, into marked: String, of document: ShownPath = "库/深/稿.md") -> String {
            let parts = marked.components(separatedBy: "|"), text = parts.joined() as NSString, start = parts[0].utf16.count
            let selection = NSRange(location: start, length: parts.count > 2 ? parts[1].utf16.count : 0)
            guard let edit = FormatToggle.pasteLink(to: address, replacing: selection, in: ParagraphIndex(text: text as String), of: document) else {
                return "照原样贴"
            }
            XCTAssertEqual(edit.newSelection.length, 0)
            let result = NSMutableString(string: text.replacingCharacters(in: edit.replaceRange, with: edit.replacement))
            result.insert("|", at: edit.newSelection.location)
            return result as String
        }
        for address in ["https://a.com/x?y#z", "Local://我的%20笔记/C%23.md"] {
            for (before, after) in [
                // 地址还空着，或者整个旧地址都选中了
                ("见[甲](|)。", "见[甲](@|)。"), ("[甲](|", "[甲](@|"), ("[甲](|旧 名.md|)", "[甲](@|)"), ("[甲](|https://b.com|)", "[甲](@|)"), ("[甲](|旧.md|#一)", "[甲](@|#一)"),
                ("[甲]( | \"标题\")", "[甲]( @| \"标题\")"), ("[甲](<|旧 名.md|>)", "[甲](<@|>)"), ("[标签]: |", "[标签]: @|"), ("[标签]:|旧.md|", "[标签]:@|"),
                ("<a href=\"|\">甲</a>", "<a href=\"@|\">甲</a>"), ("<|>", "<@|>"), ("见<|", "见<@|"), ("> - [甲](|)", "> - [甲](@|)"),
                ("[![图](a.png)](|)", "[![图](a.png)](@|)"), ("[甲](a.md)[乙](|)", "[甲](a.md)[乙](@|)"), ("`代码`后[甲](|)", "`代码`后[甲](@|)"),
                // 选着字的
                ("见|日记|。", "见[日记](@)|。"), ("## |日记|", "## [日记](@)|"), ("|**粗**和`码`|", "[**粗**和`码`](@)|"), ("|![图](a.png)|", "[![图](a.png)](@)|"),
                ("|🚀|[甲](a.md)", "[🚀](@)|[甲](a.md)"),
            ] {
                XCTAssertEqual(paste(address, into: before), after.replacingOccurrences(of: "@", with: address), before.debugDescription)
            }
            for marked in [
                "见|。", "[甲](./|)", "[甲](a.md|)", "[甲](a.md)|", "[甲]|()", "[甲|]()", "（甲）(|)", "\\[甲](|)", "[^1]: |",
                // 代码、公式里
                "<b |title|=\"a\">x</b>", "见<https://b|.com>后|", "[甲](a.md \"标|题|\")", "`[甲](|)`", "`甲|乙|`", "`甲|乙`后|", "```\n[甲](|)\n```", "```\n[甲](|", "    [甲](|)", "$[甲](|)$", "---\n网址: <|\n---\n", "<code>[甲](|)</code>",
                // 选的是空白、几行、另一个地址，或者碰着别的链接
                "甲| |乙", "|甲\n乙|", "|https://b.com|", "| Local://旧.md|", "[文|字|](a.md)", "[文|字](a.md)后|", "|见[文字](a.md)|", "|[文字](a.md)|", "![图|](a.png)后|",
            ] {
                XCTAssertEqual(paste(address, into: marked), "照原样贴", marked.debugDescription)
            }
            for marked in ["{\"地址\": \"|旧的|\"}", "[甲](|)"] { XCTAssertEqual(paste(address, into: marked, of: "库/配置.json"), "照原样贴", marked) }
        }
        // 图片、音视频只认所在根文件夹里的，也不能写全
        let inside = "Local://库/图/a%20b'.png"
        for (before, after) in [
            ("![图](|)", "![图](../图/a%20b'.png|)"), ("![图](<|旧.png|>)", "![图](<../图/a%20b'.png|>)"), ("<img src='|'>", "<img src='../图/a%20b%27.png|'>"),
            ("<video poster=\"|\">", "<video poster=\"../图/a%20b'.png|\">"), ("[图](|)", "[图](Local://库/图/a%20b'.png|)"), ("<a href='|'>", "<a href='Local://库/图/a%20b%27.png|'>"),
        ] {
            XCTAssertEqual(paste(inside, into: before), after)
        }
        for (document, address, written) in [
            ("库/稿.md", inside, "图/a%20b'.png"), ("稿.md", "Local://图.png", "图.png"), ("iCloud://库/稿.md", "iCloud://库/图.png", "图.png"),
            ("External://库/深/稿.md", "External://库/图.png", "../图.png"),
            // 别的根文件夹里的怎么写都显示不出
            ("日记/稿.md", inside, inside), ("iCloud://库/稿.md", inside, inside), ("库/稿.md", "Local://图.png", "Local://图.png"), ("External://甲/稿.md", "External://乙/图.png", "External://乙/图.png"),
        ] as [(ShownPath, String, String)] {
            XCTAssertEqual(paste(address, into: "![](|)", of: document), "![](\(written)|)", document.address)
        }
        // 表格里的竖线和插入点的记号撞了，单独写
        let table = "| 甲 |\n| --- |\n| [文字]() |", caret = (table as NSString).range(of: "](").upperBound
        let edit = FormatToggle.pasteLink(to: "Local://a%7Cb.md", replacing: NSRange(location: caret, length: 0), in: ParagraphIndex(text: table), of: "稿.md")
        XCTAssertEqual(edit.map { apply($0, to: table) }, table.replacingOccurrences(of: "()", with: "(Local://a%7Cb.md)"))
    }

    func testRecognizingAPastedWebAddress() {
        for text in ["https://a.com", " https://a.com/甲?b#c\n", "http://127.0.0.1:80/"] {
            XCTAssertEqual(FormatToggle.webAddress(in: text), text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        for text in ["", "不是网址", "https://", "https://a.com 官网", "https://a.com\nhttps://b.com", "见https://a.com", "www.a.com", "mailto:a@b.com", "Local://甲.md", "[甲](https://a.com)"] {
            XCTAssertNil(FormatToggle.webAddress(in: text), text)
        }
    }

    func testFormatTablePreservesCaretCell() throws {
        let doc = """
        前言

        | 名称 | 说明 |
        |---|---|
        | A | 第一行 |
        | 长名称 | 第二行 |

        后记
        """
        let ns = doc as NSString
        // 光标放在第 3 行（| A | 第一行 |）的第 1 列「A」后
        let caret = ns.range(of: "A").location + 1
        let edit = try XCTUnwrap(FormatToggle.formatTablePreservingCaret(in: doc, caretOffset: caret))
        let updated = apply(edit, to: doc)
        let updatedNS = updated as NSString
        XCTAssertTrue(updated.contains("| A      | 第一行 |"))
        // 光标应落在对齐后的「| A」后，而不是跳到表格末尾
        let lineRange = updatedNS.lineRange(for: edit.newSelection)
        let caretLine = updatedNS.substring(with: lineRange)
        XCTAssertTrue(caretLine.contains("第一行"), "光标应仍在同一行，实际行：\(caretLine)")
        let prefixBeforeCaret = updatedNS.substring(with: NSRange(location: lineRange.location, length: edit.newSelection.location - lineRange.location))
        XCTAssertEqual(prefixBeforeCaret, "| A")
    }

    func testInsertTableAtEmptyAndMidDocument() {
        // 空文档插入 3 行 × 2 列（1 表头 + 分隔行 + 2 数据行）
        let e1 = FormatToggle.insertTable(rows: 3, columns: 2, in: "", selection: NSRange(location: 0, length: 0))
        let s1 = apply(e1, to: "")
        let expected1 = "|     |     |\n| --- | --- |\n|     |     |\n|     |     |\n"
        XCTAssertEqual(s1, expected1)
        XCTAssertEqual(e1.newSelection, NSRange(location: 2, length: 0))
        XCTAssertTrue(FormatToggle.isCursorInsideTable(in: s1, caretOffset: e1.newSelection.location))

        // 正文中间插入自动补齐前后空行
        let mid = "段落一\n段落二"
        let e2 = FormatToggle.insertTable(rows: 2, columns: 3, in: mid, selection: NSRange(location: 3, length: 0))
        let s2 = apply(e2, to: mid)
        XCTAssertTrue(s2.hasPrefix("段落一\n\n|     |     |     |\n| --- | --- | --- |\n|     |     |     |\n\n段落二"))
        XCTAssertTrue(FormatToggle.isCursorInsideTable(in: s2, caretOffset: e2.newSelection.location))
    }

    func testNormalizeMarkdownTrailingNewline() {
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline(""), "")
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("\n\n   \n\t"), "")
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("# 标题"), "# 标题\n")
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("# 标题\n"), "# 标题\n")
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("# 标题\n\n\n"), "# 标题\n")
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("# 标题\n   \n\t\n"), "# 标题\n")
        // 保留非空行尾的双空格硬换行
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("硬换行  \n\n"), "硬换行  \n")
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("第一行\r\n第二行\r\n\r\n"), "第一行\n第二行\n")
    }

    /// 点「添加链接」。`|` 是插入点，一对 `|` 之间是选中的字。
    func testAddingALink() {
        func press(_ marked: String) -> String {
            let parts = marked.components(separatedBy: "|"), text = parts.joined() as NSString, start = parts[0].utf16.count
            let selection = NSRange(location: start, length: parts.count > 2 ? parts[1].utf16.count : 0)
            guard let edit = FormatToggle.insertLink(selection: selection, in: ParagraphIndex(text: text as String)) else { return "不动" }
            XCTAssertEqual(edit.newSelection.length, 0)
            let result = NSMutableString(string: text.replacingCharacters(in: edit.replaceRange, with: edit.replacement))
            result.insert("|", at: edit.newSelection.location)
            return result as String
        }
        // 从头写一个链接：点一下，写文字，点一下，写地址，点一下，接着写
        for (before, after) in [
            ("|", "[|]()"), ("甲\n|", "甲\n[|]()"), ("见|。", "见[|]()。"), ("见[文字|]()。", "见[文字](|)。"), ("见[文字](./笔记.md|)。", "见[文字](./笔记.md)|。"),
            // 先选中文字的直接到圆括号里，选中几行的只管第一行
            ("见|文字|。", "见[文字](|)。"), ("甲|乙\n丙|丁", "甲[乙](|)\n丙丁"), ("甲|乙\r\n丙|丁", "甲[乙](|)\r\n丙丁"), ("甲|\n丙|", "甲[|]()\n丙"), ("🚀|火箭🚀|", "🚀[火箭🚀](|)"),
            // 在文字里的哪儿都行，选中了也行
            ("[|]()", "[](|)"), ("[|文字]()", "[文字](|)"), ("[文|字|]()", "[文字](|)"), ("[|文字|]()", "[文字](|)"), ("[文字]|()", "[文字](|)"), ("[a[b|]c]()", "[a[b]c](|)"),
            ("[**文|字**]()", "[**文字**](|)"), ("[第一\n第|二]()", "[第一\n第二](|)"),
            // 原来有地址的，停在地址末尾，不是标题末尾
            ("[文|字](a.md)", "[文字](a.md|)"), ("[文|字]( a.md \"标题\")", "[文字]( a.md| \"标题\")"), ("[文|字](<a b.md> '标题')", "[文字](<a b.md|> '标题')"),
            ("[文|字](a(1).md)", "[文字](a(1).md|)"), ("[文|字](  )", "[文字](  |)"), ("[文|字](<a\\>b.md>)", "[文字](<a\\>b.md|>)"),
            // 拿网址当文字的：网址到 `]` 为止，不把后面的地址吞进去
            ("[https://a.com|]()", "[https://a.com](|)"), ("[https://a.com](|)", "[https://a.com]()|"), ("[见https://a.com/x|](https://a.com/x)", "[见https://a.com/x](https://a.com/x|)"),
            ("![https://a.com|](b.png)", "![https://a.com](b.png|)"),
            // 在圆括号里的哪儿都行
            ("[文字](|)后", "[文字]()|后"), ("[文字](|a.md)后", "[文字](a.md)|后"), ("[文字](a(1|).md)后", "[文字](a(1).md)|后"), ("[文字](a.md \"标|题\")", "[文字](a.md \"标题\")|"),
            ("[文字](|a.md|)后", "[文字](a.md)|后"),
            // 图片一样；套着图片的链接先走完里面的
            ("![图|](a.png)", "![图](a.png|)"), ("[![图|](a.png)](b.md)", "[![图](a.png|)](b.md)"), ("[![图](a.png|)](b.md)", "[![图](a.png)|](b.md)"), ("[![图](a.png)|](b.md)", "[![图](a.png)](b.md|)"),
            // 列表、引用、标题、表格里一样
            ("> - 见[文|字](a.md)", "> - 见[文字](a.md|)"), ("## [文|字]()", "## [文字](|)"),
            // 挨在外面的不算在里面，照样插一个
            ("|[文字](a.md)", "[|]()[文字](a.md)"), ("[文字](a.md)|", "[文字](a.md)[|]()"), ("[甲](a.md)|[乙](b.md)", "[甲](a.md)[|]()[乙](b.md)"),
            // 不是链接的
            ("（甲|）(乙)", "（甲[|]()）(乙)"), ("[ ] 待|办", "[ ] 待[|]()办"), ("见|https://a.com|。", "见[https://a.com](|)。"),
            // 正好选中一整个链接的，当成在它的文字里；图片外面可以套链接
            ("见|[文字](a.md)|。", "见[文字](a.md|)。"), ("|![图](a.png)|", "[![图](a.png)](|)"), ("看|图![图](a.png)吧|", "看[图![图](a.png)吧](|)"),
            // 跨着链接的边、里面夹着链接的，插进去原来的就坏了
            ("[文字](a|.md)后|面", "不动"), ("[文|字](a.md)后|面", "不动"), ("见|[文|字](a.md)", "不动"), ("|见[文字](a.md)。|", "不动"), ("![图|](a.png)后|", "不动"),
            ("|[文字](a.md)\n下一行|", "[文字](a.md|)\n下一行"),
            // 尖括号括着的地址没有文字，在里面点直接到后面；跨着它的边不行
            ("见<iCloud://笔|记/甲.md>。", "见<iCloud://笔记/甲.md>|。"), ("|<https://a.com>|", "<https://a.com>|"), ("|见<https://a.com>|", "不动"), ("见<https://a|.com>吧|", "不动"),
            // 标签的一截、粗体带着一边的标记，不行；粗体里面的字行
            ("<span |class|=\"a\">x</span>", "不动"), ("|**粗|体**", "不动"), ("**粗|体**|", "不动"), ("**粗|体|**", "**粗[体](|)**"),
            // 代码也一样：整个套得，只有一截的不行
            ("|`代码`|", "[`代码`](|)"), ("见|字`代|码`", "不动"), ("`代|码|`", "不动"),
        ] {
            XCTAssertEqual(press(before), after, before.debugDescription)
        }
        // 表格里的竖线和插入点的记号撞了，单独写
        let table = "| 甲 | 乙 |\n| --- | --- |\n| [文字]() | x |", caret = (table as NSString).range(of: "字").upperBound
        XCTAssertEqual(FormatToggle.insertLink(selection: NSRange(location: caret, length: 0), in: ParagraphIndex(text: table))?.newSelection.location, caret + 2)
    }
}

final class WorkspaceLogicTests: XCTestCase {

    func testPathResolutionVariants() {
        let workspaces: [WorkspacePath] = ["我的笔记", "MDMdE"]
        let docs: Set<WorkspacePath> = [
            "我的笔记/日记.md",
            "我的笔记/资料/大纲.md",
            "MDMdE/README.md",
            "MDMdE/docs/scope.md",
            "MDMdE/docs/decisions.md",
        ]
        let folders: Set<WorkspacePath> = [
            "我的笔记",
            "我的笔记/资料",
            "MDMdE",
            "MDMdE/docs",
        ]

        // 完整路径
        XCTAssertEqual(
            PathResolver.resolve("MDMdE/docs/scope.md", currentDocument: nil, lastOpenedFolder: nil, roots: workspaces, documents: docs, folders: folders),
            .document("MDMdE/docs/scope.md")
        )
        // 跨工作区后缀 + 省略 .md
        XCTAssertEqual(
            PathResolver.resolve("docs/scope", currentDocument: nil, lastOpenedFolder: nil, roots: workspaces, documents: docs, folders: folders),
            .document("MDMdE/docs/scope.md")
        )
        // 相对当前文稿（含 ..）
        XCTAssertEqual(
            PathResolver.resolve("../README.md", currentDocument: "MDMdE/docs/scope.md", lastOpenedFolder: nil, roots: workspaces, documents: docs, folders: folders),
            .document("MDMdE/README.md")
        )
        // 文件夹定位
        XCTAssertEqual(
            PathResolver.resolve("/我的笔记/资料/", currentDocument: nil, lastOpenedFolder: nil, roots: workspaces, documents: docs, folders: folders),
            .folder("我的笔记/资料")
        )
        // 不存在时给出新建建议
        XCTAssertEqual(
            PathResolver.suggestedNewDocumentPath(from: "docs/new-note", currentDocument: "MDMdE/README.md", defaultWorkspace: "我的笔记", roots: workspaces, documents: docs, folders: folders),
            "MDMdE/docs/new-note.md"
        )
    }

    /// 相对路径走得出根文件夹，到同一处并排的根文件夹和散文件；外部文件夹出不去。
    func testRelativeLinksAcrossRootFolders() {
        for (link, document, path) in [
            ("../README.md#intro", "MDMdE/docs/scope.md", "MDMdE/README.md"),
            ("../../日记/甲.md", "MDMdE/docs/scope.md", "日记/甲.md"), ("../../草稿.md", "MDMdE/docs/scope.md", "草稿.md"), ("../日记", "MDMdE/稿.md", "日记"),
            ("../%E6%97%A5%E8%AE%B0/a%20b.md?x#节", "MDMdE/稿.md", "日记/a b.md"), ("/../日记/甲.md", "MDMdE/docs/scope.md", "日记/甲.md"),
            ("../MDMdE/README.md", "MDMdE/稿.md", "MDMdE/README.md"),
            ("../日记/甲.md", "iCloud://笔记/稿.md", "iCloud://日记/甲.md"), ("../草稿.md", "iCloud://笔记/稿.md", "iCloud://草稿.md"),
            // 再往上什么都没有；正好停在放着根文件夹的那一层，也说不出是哪个文件夹
            ("../../../外面.md", "MDMdE/docs/scope.md", nil), ("../外面.md", "草稿.md", nil), ("../外面.md", "iCloud://草稿.md", nil),
            ("../", "MDMdE/稿.md", nil), ("../..", "MDMdE/docs/scope.md", nil), ("..", "iCloud://笔记/稿.md", nil),
            // 外部文件夹各在各的地方，绕出去再回来也不行
            ("../甲.md", "External://资料/深/稿.md", "External://资料/甲.md"), ("../别的/甲.md", "External://资料/稿.md", nil),
            ("../资料/甲.md", "External://资料/稿.md", nil), ("/../甲.md", "External://资料/深/稿.md", nil),
        ] as [(String, WorkspacePath, WorkspacePath?)] {
            XCTAssertEqual(WorkspacePath.resolveLink(link, from: document), path, "\(document) 里写 \(link)")
        }
    }

    /// 写全的路径从哪一篇里都指到同一个；开头要一字不差（作者定）。名字里有冒号的，长得再像开头也只是名字，不会跑到另一处去。
    func testFullAddressesInLinks() {
        for document: WorkspacePath in ["MDMdE/docs/scope.md", "草稿.md", "iCloud://笔记/稿.md", "External://资料/稿.md"] {
            for (link, path) in [
                ("Local://笔记/甲.md", "笔记/甲.md"), ("Local://草稿.md", "草稿.md"), ("iCloud://笔记/甲.md#节", "iCloud://笔记/甲.md"), ("iCloud://笔记", "iCloud://笔记"),
                ("iCloud://%E7%AC%94%E8%AE%B0/a%20b%23.md?x", "iCloud://笔记/a b#.md"), ("External://资料/深/甲", "External://资料/深/甲"),
                (" iCloud:///笔记//深/./../甲.md ", "iCloud://笔记/甲.md"), ("iCloud://笔记/../日记/甲.md", "iCloud://日记/甲.md"),
                // 没有写是哪一个；从最上面再往上
                ("iCloud://", nil), ("Local:///", nil), ("iCloud://..", nil), ("iCloud://../笔记/甲.md", nil),
                // 大小写不对的，少了斜杠的，别的网址
                ("icloud://笔记/甲.md", nil), ("LOCAL://笔记/甲.md", nil), ("iCloud:笔记/甲.md", nil), ("iCloud:/笔记/甲.md", nil),
                ("Settings://附件", nil), ("https://笔记/甲.md", nil), ("a:b.md", nil),
                ("Local://iCloud:笔记/甲.md", WorkspacePath(.local, ["iCloud:笔记", "甲.md"])), ("Local://iCloud%3A笔记/甲.md", WorkspacePath(.local, ["iCloud:笔记", "甲.md"])),
                ("iCloud://External%3A资料/甲.md", WorkspacePath(.iCloud, ["External:资料", "甲.md"])), ("Local://笔记/2026-12-27T12:12.md", WorkspacePath(.local, ["笔记", "2026-12-27T12:12.md"])),
            ] as [(String, WorkspacePath?)] {
                XCTAssertEqual(WorkspacePath.resolveLink(link, from: document), path, "\(document) 里写 \(link)")
            }
            for (link, names) in [
                ("2026-12-27T12:12.md", ["2026-12-27T12:12.md"]), ("a%3Ab.md", ["a:b.md"]), ("./a:b.md", ["a:b.md"]), ("日记/12:30.md", ["日记", "12:30.md"]),
                ("iCloud%3A笔记/甲.md", ["iCloud:笔记", "甲.md"]), ("Local%3A//笔记/甲.md", ["Local:", "笔记", "甲.md"]),
            ] {
                XCTAssertEqual(WorkspacePath.resolveLink(link, from: document), document.container.appending(contentsOf: names), "\(document) 里写 \(link)")
            }
        }
    }

    /// 开头写得差一点的，说得出该怎么写；里面照原样，编码的不解开。全角的冒号、斜杠是中文键盘打的。
    /// 少了斜杠的，只有半角冒号才算：全角的也许就是文件夹的名字。
    func testMisspelledAddresses() {
        for (link, corrected) in [
            ("icloud://笔记/甲.md#节", "iCloud://笔记/甲.md#节"), ("ICLOUD://", "iCloud://"), ("local://a%20b%23.md", "Local://a%20b%23.md"), ("external://资料", "External://资料"),
            ("settings://附件", "Settings://附件"), ("iCloud：//笔记/甲.md", "iCloud://笔记/甲.md"), ("settings%EF%BC%9A//%E9%99%84%E4%BB%B6", "Settings://%E9%99%84%E4%BB%B6"),
            ("iCloud：／／笔记/甲.md", "iCloud://笔记/甲.md"), ("iCloud：／／笔记//甲.md", "iCloud://笔记//甲.md"), (" iCloud:／/笔记/", "iCloud://笔记/"),
            ("icloud%EF%BC%9A%EF%BC%8F%EF%BC%8F%E7%AC%94%E8%AE%B0/", "iCloud://%E7%AC%94%E8%AE%B0/"), ("iCloud%3A//笔记", "iCloud://笔记"),
            ("iCloud:/笔记/甲.md", "iCloud://笔记/甲.md"), ("icloud:笔记/甲.md", "iCloud://笔记/甲.md"), ("Settings:外观", "Settings://外观"), ("External:", "External://"),
            ("iCloud://笔记/甲.md", nil), ("Settings://", nil), ("https://a.com", nil), ("icloud/甲.md", nil), ("obsidian://open", nil), ("localhost:3000", nil),
            // 正文里没加反引号的泛型、命名空间
            ("settings::Config", nil), ("Local:://甲.md", nil),
            ("笔记：甲//乙.md", nil), ("iCloud：甲.md", nil), ("iCloud：/甲.md", nil), ("iCloud%3A甲.md", nil), ("日记/iCloud://甲.md", nil), ("//iCloud://甲.md", nil),
        ] as [(String, String?)] {
            XCTAssertEqual(AddressInput.corrected(link), corrected, link)
            XCTAssertEqual(LinkDestination(href: link, in: "库/稿.md") == corrected.map(LinkDestination.misspelled), corrected != nil, link)
        }
    }

    /// 开头改对了，后面的名字只差大小写的也一起改对，照着写就打得开。没有的、认不出的不动。
    func testCorrectionsReachTheRealName() {
        let id = UUID(), files: Set<WorkspacePath> = ["iCloud://Notes/README.md", "iCloud://Notes/a b.md", "Work/甲.md", "真有／斜杠.md"], folders: Set<WorkspacePath> = ["iCloud://Notes", "Work"]
        let settings = SettingsMap(folders: [
            .init(target: .localRoot, scope: .local, name: "根目录"),
            .init(target: .folder(id), scope: .local, name: "Work"),
        ])
        let cases = [
            "iCloud://notes/readme.md?x#节": "iCloud://Notes/README.md?x#节", "iCloud://notes/readme": "iCloud://Notes/README.md", "iCloud://NOTES/A%20B.md": "iCloud://Notes/a%20b.md",
            "iCloud://notes/": "iCloud://Notes/", "Local://work": "Local://Work", "Local://work/甲.md": "Local://Work/甲.md",
            "Settings://附件/local:work": "Settings://附件/Local:Work", "Settings://附件/local:": "Settings://附件/Local:",
            "Settings://关于斟酌/法律信息/gpl-3.0": "Settings://关于斟酌/法律信息/GPL-3.0",
            // 后面的斜杠也打成了全角的
            "Local://Work／甲.md#节": "Local://Work/甲.md#节", "iCloud://notes%EF%BC%8Freadme.md": "iCloud://Notes/README.md",
            "Settings://附件／Local:Work": "Settings://附件/Local:Work", "Settings://附件／local:work": "Settings://附件/Local:Work",
        ]
        let right: Set = ["Local://真有／斜杠.md", "iCloud://Notes/README.md", "Local://Work/", "Settings://附件", "Settings://附件/Work", "iCloud://没有的/a.md", "Settings://没有的", "iCloud://", "https://a.com"]
        let found = LinkDestination.corrections(of: Set(cases.keys).union(right), files: files, folders: folders, settings: settings)
        XCTAssertEqual(found, cases)
        for link in found.values {
            switch LinkDestination(href: link, in: "库/稿.md") {
            case .settings(let path): if case .exact = settings.match(path) {} else { XCTFail(link) }
            default:
                switch LocalLinkMatch.resolve(link, from: "库/稿.md", files: files, folders: folders) {
                case .exact, .folder: break
                case .caseMismatch, .missing: XCTFail(link)
                }
            }
        }
    }

    /// 说大小写不对时，从写错的那一级起写全。
    func testCorrectedPart() {
        for (written, actual, part) in [
            ("库/readme.md", "库/README.md", "README.md"), ("库/readme", "库/README.md", "README.md"), ("库/Docs/a.md", "库/docs/a.md", "docs/a.md"),
            ("Work/甲.md", "work/甲.md", "work/甲.md"), ("iCloud://Work/甲.md", "iCloud://work/甲.md", "work/甲.md"), ("iCloud://readme.md", "iCloud://README.md", "README.md"), ("库", "库", "库"),
        ] as [(ShownPath, ShownPath, String)] {
            XCTAssertEqual(ShownPath.correctedPart(of: written, as: actual), part)
        }
    }

    /// 百分号编码：不合法的那几截留着，不连累别处的。文稿里原样写的、预览编过码再交来的，解出来一样。
    func testDecodingKeepsWhatIsNotEncoded() {
        for (written, decoded) in [
            ("a%20b%23.md", "a b#.md"), ("%E7%AC%94记", "笔记"), ("涨价50%分析%20v2.md", "涨价50%分析 v2.md"), ("占比30%90后.md", "占比30%90后.md"), ("100%", "100%"), ("100%2", "100%2"),
            ("100%25%20", "100% "), ("%2520", "%20"), ("%E6%97.md", "%E6%97.md"), ("%e6%97%a5%zz", "日%zz"), ("%F0%9F%98%80%F0", "😀%F0"), ("", ""), ("日记/甲.md", "日记/甲.md"),
        ] {
            XCTAssertEqual(LinkAddress.decoded(written), decoded, written)
            // markdown-it 的写法：合法的 `%XX` 留着，落单的 `%` 写成 `%25`，汉字编成字节
            let handed = written.replacingOccurrences(of: "%(?![0-9A-Fa-f]{2})", with: "%25", options: .regularExpression).utf8
                .map { $0 < 0x80 ? String(UnicodeScalar($0)) : "%" + String($0, radix: 16, uppercase: true) }.joined()
            XCTAssertEqual(LinkAddress.decoded(handed), decoded, "预览交来的 \(handed)")
        }
    }

    /// 预览里拷出来的链接：汉字看得懂，贴回去还是同一个链接。
    func testReadableLinks() {
        for (link, readable) in [
            ("../%E6%97%A5%E8%AE%B0/a%20b%23.md?x#%E8%8A%82", "../日记/a%20b%23.md?x#节"), ("iCloud://%E7%AC%94%E8%AE%B0/%F0%9F%98%80.md", "iCloud://笔记/😀.md"),
            ("a%E3%80%80b.md", "a%E3%80%80b.md"), ("%E6%97.md", "%E6%97.md"), ("100%.md", "100%.md"), ("日记/甲.md", "日记/甲.md"),
            // HTML 里、尖括号里原样写着的
            ("我的 笔记/甲.md", "我的%20笔记/甲.md"), ("a(1).md", "a(1).md"), ("1)%20开始.md", "1%29%20开始.md"), ("附录(一.md", "附录%28一.md"), (")(.md", "%29%28.md"), ("<尖>\\_a.md", "%3C尖%3E%5C_a.md"),
        ] {
            XCTAssertEqual(LinkAddress.readable(link), readable)
            XCTAssertEqual(WorkspacePath.resolveLink(LinkAddress.readable(link), from: "库/稿.md"), WorkspacePath.resolveLink(link, from: "库/稿.md"), link)
        }
    }

    /// 图片、音视频还是只读得到自己根文件夹里的：写到外面去的，网页里也读不到（ADR-003「对不可信文稿设防」）。
    func testMediaStaysInItsRootFolder() {
        for (link, document, path) in [
            ("图/a.png", "库/稿.md", "库/图/a.png"), ("../图.png", "库/文/稿.md", "库/图.png"), ("/图.png", "iCloud://库/文/稿.md", "iCloud://库/图.png"),
            ("库/图.png", "散.md", "库/图.png"),
            ("../日记/图.png", "库/稿.md", nil), ("../../图.png", "库/文/稿.md", nil), ("/../日记/图.png", "库/文/稿.md", nil), ("../库/图.png", "库/稿.md", nil),
            ("../图.png", "散.md", nil), ("../图.png", "External://资料/稿.md", nil),
            ("Local://库/图.png", "库/稿.md", nil), ("iCloud://库/图.png", "iCloud://库/稿.md", nil),
        ] as [(String, WorkspacePath, WorkspacePath?)] {
            XCTAssertEqual(WorkspacePath.resolveLink(link, from: document, isMedia: true), path, "\(document) 里写 \(link)")
        }
    }

    /// 拷贝出来的写全的路径，编码以后就是一个链接，指回原来那个，从哪一篇里都一样。
    func testShownPathsWorkAsLinks() {
        for path: WorkspacePath in [
            "草稿.md", "笔记/甲 乙.md", "笔记/100%/c#.md", "iCloud://日记/2026？/a(1).md", "iCloud://草稿.md", "External://资料/cafe\u{301}/[图].md", "External://资料",
            "Local://iCloud:笔记/甲.md", "iCloud://a:b/12:30.md",
        ] {
            let link = LinkAddress.encoded(path.address)
            for document: WorkspacePath in ["库/文/稿.md", "散.md", "iCloud://库/稿.md", "External://别的/稿.md"] { XCTAssertEqual(WorkspacePath.resolveLink(link, from: document), path, link) }
        }
    }

    /// 别处、别的根文件夹里的，点了也是一字不差才打开，只差大小写的说出真名；没有的，建得出来才建议新建。
    func testMatchingAcrossPlaces() {
        let files: Set<WorkspacePath> = ["笔记/稿.md", "日记/README.md", "草稿.md", "iCloud://笔记/README.md", "External://资料/手册.md"]
        let folders: Set<WorkspacePath> = ["笔记", "日记", "日记/Docs", "iCloud://笔记", "iCloud://笔记/Docs", "External://资料"]
        for (link, expected) in [
            ("../日记/README", .exact("日记/README.md")), ("../草稿.md", .exact("草稿.md")), ("iCloud://笔记/README.md", .exact("iCloud://笔记/README.md")),
            ("External://资料/手册#节", .exact("External://资料/手册.md")), ("../日记/", .folder("日记")), ("../日记", .folder("日记")), ("iCloud://笔记", .folder("iCloud://笔记")),
            ("../日记/readme.md", .caseMismatch(actualPath: "日记/README.md")), ("iCloud://笔记/readme", .caseMismatch(actualPath: "iCloud://笔记/README.md")),
            ("iCloud://笔记/docs/", .caseMismatch(actualPath: "iCloud://笔记/Docs")),
            // 这几篇在别处才有，不去别处找
            ("Local://笔记/README.md", .missing(suggestedPath: "笔记/README.md")), ("iCloud://草稿.md", .missing(suggestedPath: "iCloud://草稿.md")),
            ("../日记/docs/新稿", .missing(suggestedPath: "日记/Docs/新稿.md")), ("iCloud://笔记/docs/新稿.md", .missing(suggestedPath: "iCloud://笔记/Docs/新稿.md")),
            ("../新稿", .missing(suggestedPath: "新稿.md")), ("External://资料/新稿.md", .missing(suggestedPath: "External://资料/新稿.md")),
            // 没有这个根文件夹；外部文件夹外面没有地方放；写的是文件夹；开头写错了
            ("../没有的/新稿.md", .missing(suggestedPath: nil)), ("iCloud://资料/新稿.md", .missing(suggestedPath: nil)), ("External://新稿.md", .missing(suggestedPath: nil)),
            ("iCloud://没有的/", .missing(suggestedPath: nil)), ("icloud://笔记/README.md", .missing(suggestedPath: nil)), ("iCloud://笔记/a%3Ab.md", .missing(suggestedPath: "iCloud://笔记/a:b.md")),
        ] as [(String, LocalLinkMatch)] {
            XCTAssertEqual(LocalLinkMatch.resolve(link, from: "笔记/稿.md", files: files, folders: folders), expected, link)
        }
        XCTAssertEqual(LocalLinkMatch.resolve("没有的/新稿.md", from: "草稿.md", files: files, folders: folders), .missing(suggestedPath: nil), "点了「新建并打开」只会失败")
        // 新建成什么：名字里的点不是扩展名，省了的 `.md` 补上；斟酌不能编辑的不建
        for (link, name) in [
            ("2026.12.26", "2026.12.26.md"), ("版本1.2", "版本1.2.md"), ("第3.5节#一", "第3.5节.md"), ("www.a.com", "www.a.com.md"), ("甲", "甲.md"), ("说明.TXT", "说明.TXT"), ("甲.ts", "甲.ts"),
            ("图.svg", nil), ("图.PNG", nil), ("附录.pdf", nil), ("信.rtf", nil), ("片.mov", nil), ("表.xlsx", nil),
        ] as [(String, String?)] {
            XCTAssertEqual(LocalLinkMatch.resolve(link, from: "笔记/稿.md", files: files, folders: folders), .missing(suggestedPath: name.map { "笔记/\($0)" }), link)
        }
    }

    func testFileNameCollisionRulesPreferExactMatchAndSupportCaseOnlyRename() {
        // 外部 Git 仓库里可能已同时存在两个大小写不同的文件：精确匹配优先
        XCTAssertEqual(
            FileNameCollisionRules.conflictingName(for: "readme.md", in: ["README.md", "readme.md"]),
            "readme.md"
        )
        XCTAssertEqual(
            FileNameCollisionRules.conflictingName(for: "Readme.md", in: ["README.md", "notes.md"]),
            "README.md"
        )
        // 纯改大小写时排除自身：没有别家撞名则允许
        XCTAssertNil(
            FileNameCollisionRules.conflictingName(for: "README.md", in: ["readme.md", "notes.md"], excludingExact: "readme.md")
        )
        // 如果磁盘上本来就有另一个 README.md，仍拦截，防止覆盖
        XCTAssertEqual(
            FileNameCollisionRules.conflictingName(for: "README.md", in: ["readme.md", "README.md"], excludingExact: "readme.md"),
            "README.md"
        )
        XCTAssertTrue(FileNameCollisionRules.isCaseOnlyChange(from: "readme.md", to: "README.md"))
        XCTAssertFalse(FileNameCollisionRules.isCaseOnlyChange(from: "README.md", to: "README.md"))
        XCTAssertEqual(
            FileNameCollisionRules.uniqueName(base: "photo", ext: ".png", separator: "-", taken: ["Photo.png", "PHOTO-2.png"]),
            "photo-3.png"
        )
    }

    func testLocalLinkMatchDistinguishesExactCaseMismatchAndMissing() {
        let files: Set<WorkspacePath> = [
            "MDMdE/README.md",
            "MDMdE/Docs/Note.MD",
            "MDMdE/Docs/Guide.md",
        ]
        let folders: Set<WorkspacePath> = [
            "MDMdE",
            "MDMdE/Docs",
        ]

        XCTAssertEqual(
            LocalLinkMatch.resolve("README.md", from: "MDMdE/Docs/Guide.md", files: files, folders: folders),
            .missing(suggestedPath: "MDMdE/Docs/README.md")
        )
        XCTAssertEqual(
            LocalLinkMatch.resolve("../README.md", from: "MDMdE/Docs/Guide.md", files: files, folders: folders),
            .exact("MDMdE/README.md")
        )
        XCTAssertEqual(
            LocalLinkMatch.resolve("Guide", from: "MDMdE/Docs/Note.MD", files: files, folders: folders),
            .exact("MDMdE/Docs/Guide.md")
        )
        // HTML 里写的锚点没有编码，`#` 后面可能紧跟着变体选择符
        XCTAssertEqual(
            LocalLinkMatch.resolve("Guide.md#\u{FE0F}-设置", from: "MDMdE/Docs/Note.MD", files: files, folders: folders),
            .exact("MDMdE/Docs/Guide.md")
        )
        XCTAssertEqual(LocalLinkMatch.resolve("a.MD", from: "MDMdE/b.md", files: ["MDMdE/a.MD.md"]), .exact("MDMdE/a.MD.md"), "省了`.md`的名字自己也像带着")
        // 仅大小写不同：报 caseMismatch 而不是静默打开或建议新建撞名文件
        XCTAssertEqual(
            LocalLinkMatch.resolve("../readme.md", from: "MDMdE/Docs/Guide.md", files: files, folders: folders),
            .caseMismatch(actualPath: "MDMdE/README.md")
        )
        XCTAssertEqual(
            LocalLinkMatch.resolve("docs/note", from: "MDMdE/README.md", files: files, folders: folders),
            .caseMismatch(actualPath: "MDMdE/Docs/Note.MD")
        )
        // 真正不存在的新文稿：已有父目录规范到真实大小写，避免新建平行目录
        XCTAssertEqual(
            LocalLinkMatch.resolve("docs/new-note", from: "MDMdE/README.md", files: files, folders: folders),
            .missing(suggestedPath: "MDMdE/Docs/new-note.md")
        )
        XCTAssertEqual(
            LocalLinkMatch.resolve("../../../outside.md", from: "MDMdE/Docs/Guide.md", files: files, folders: folders),
            .missing(suggestedPath: nil)
        )
    }

    /// 指着文件夹的各种写法。以 `/` 收尾的只认文件夹；别的先看文稿，有同名的挨着时（`甲.md` 和 `甲`），是省了 `.md` 的那一篇。
    func testLinksToFolders() {
        let files: Set<WorkspacePath> = ["库/稿.md", "库/甲.md", "库/甲/乙.md", "库.md"], folders: Set<WorkspacePath> = ["库", "库/甲", "库/甲/a b", "库/Docs"]
        for (link, source, folder) in [
            ("甲/", "库/稿.md", "库/甲"), ("./甲/", "库/稿.md", "库/甲"), ("%E7%94%B2/", "库/稿.md", "库/甲"), ("甲%2F", "库/稿.md", "库/甲"), ("甲/#节", "库/稿.md", "库/甲"),
            ("甲/?plain=1", "库/稿.md", "库/甲"), ("甲/a%20b", "库/稿.md", "库/甲/a b"), ("甲/.", "库/稿.md", "库/甲"), ("Docs", "库/稿.md", "库/Docs"),
            // 根文件夹旁边有一篇同名的散文稿，也不是它
            ("..", "库/甲/乙.md", "库"), ("../", "库/甲/乙.md", "库"), ("./", "库/稿.md", "库"), (".", "库/甲/乙.md", "库/甲"), ("/", "库/甲/乙.md", "库"), ("库/", "库.md", "库"),
        ] as [(String, WorkspacePath, WorkspacePath)] {
            XCTAssertEqual(LocalLinkMatch.resolve(link, from: source, files: files, folders: folders), .folder(folder), link)
        }
        XCTAssertEqual(LocalLinkMatch.resolve("甲", from: "库/稿.md", files: files, folders: folders), .exact("库/甲.md"))
        XCTAssertEqual(LocalLinkMatch.resolve("甲#节", from: "库/稿.md", files: files, folders: folders), .exact("库/甲.md"))
        XCTAssertEqual(LocalLinkMatch.resolve("甲.md", from: "库/稿.md", files: files, folders: folders), .exact("库/甲.md"))
        // 只差大小写的先说真名，和文稿一样
        for (link, beside, actual) in [("docs/", "库/docs.md", "库/Docs"), ("docs/", "库/DOCS.md", "库/Docs"), ("docs", "库/DOCS.md", "库/DOCS.md"), ("docs", "库/别的.md", "库/Docs")] as [(String, WorkspacePath, WorkspacePath)] {
            XCTAssertEqual(LocalLinkMatch.resolve(link, from: "库/稿.md", files: files.union([beside]), folders: folders), .caseMismatch(actualPath: actual), "\(link) \(beside)")
        }
        // 没有这个文件夹的，旁边有同名的文稿也不是它，也不建议新建一篇
        for link in ["../", "没有/", "稿/"] {
            XCTAssertEqual(LocalLinkMatch.resolve(link, from: "库/稿.md", files: files, folders: folders), .missing(suggestedPath: nil), link)
        }
        for link in ["", "#节", "甲", "甲.md", "甲/乙.md", "https://example.com", "...", "甲/..乙", "?a=/", "#/"] { XCTAssertFalse(WorkspacePath.isFolderLink(link), link) }
    }

    func testSuggestedNewDocumentPathCanonicalizesExistingAncestorsAndUppercaseExtension() {
        let workspaces: [WorkspacePath] = ["MDMdE"]
        let docs: Set<WorkspacePath> = ["MDMdE/Docs/Scope.md"]
        let folders: Set<WorkspacePath> = ["MDMdE", "MDMdE/Docs"]

        XCTAssertEqual(
            PathResolver.suggestedNewDocumentPath(
                from: "mdmde/docs/Draft.MD",
                currentDocument: nil,
                defaultWorkspace: "MDMdE",
                roots: workspaces,
                documents: docs,
                folders: folders
            ),
            "MDMdE/Docs/Draft.MD"
        )
    }

    /// 往上走一级：前一条就是上一级的退回去，不是的插一条；再往前都回到刚才那一条，更早的记录不动。
    func testTabHistoryGoesUp() {
        func up(_ entries: [String], at index: Int, to page: String, capacity: Int = 40) -> TabHistory<String> {
            var history = TabHistory(entries: entries, currentIndex: index, fallback: "", capacity: capacity)
            history.goUp(to: page)
            return history
        }
        func history(_ entries: [String], at index: Int, capacity: Int = 40) -> TabHistory<String> {
            TabHistory(entries: entries, currentIndex: index, fallback: "", capacity: capacity)
        }
        XCTAssertEqual(up(["顶", "中", "底"], at: 2, to: "中"), history(["顶", "中", "底"], at: 1))
        XCTAssertEqual(up(["底"], at: 0, to: "中"), history(["中", "底"], at: 0))
        XCTAssertEqual(up(["别处", "底", "再往前"], at: 1, to: "中"), history(["别处", "中", "底", "再往前"], at: 1))
        XCTAssertEqual(up(["中", "底"], at: 0, to: "中"), history(["中", "底"], at: 0), "已经在那一级了")
        // 装满了：先丢最早的，当前就是最早的才丢最远的前进记录
        XCTAssertEqual(up(["一", "二", "底"], at: 2, to: "中", capacity: 3), history(["二", "中", "底"], at: 1, capacity: 3))
        XCTAssertEqual(up(["底", "一", "二"], at: 0, to: "中", capacity: 3), history(["中", "底", "一"], at: 0, capacity: 3))
    }

    func testTabHistoryNavigationAndCapacity() {
        var history = TabHistory<String>(initial: "start", capacity: 3)
        history.navigate(to: "a")
        history.navigate(to: "b")
        XCTAssertEqual(history.current, "b")
        XCTAssertTrue(history.canGoBack)
        XCTAssertFalse(history.canGoForward)

        XCTAssertTrue(history.goBack())
        XCTAssertEqual(history.current, "a")
        XCTAssertTrue(history.canGoForward)

        // 后退后导航到新页面，截断前进分支
        history.navigate(to: "c")
        XCTAssertFalse(history.canGoForward)
        XCTAssertEqual(history.entries, ["start", "a", "c"])

        // 超过容量上限 3 时淘汰最旧记录
        history.navigate(to: "d")
        XCTAssertEqual(history.entries, ["a", "c", "d"])
        XCTAssertEqual(history.current, "d")
    }
}
