// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 格式栏选中几行：每一行都管。有一行还没有就都加上，都有了再点都去掉。
/// `«»` 圈着选中的字，`‸` 是光标。
final class FormatBarLinesTests: XCTestCase {
    private enum Button { case heading, bullet, task, quote, bold, code }

    private func press(_ button: Button, _ marked: String, _ style: ListFormat, _ depth: Int?) -> String {
        let (text, selection) = FormatBar.read(marked), index = ParagraphIndex(text: text), source = text as NSString
        let edit = switch button {
        case .heading: FormatToggle.cycleHeading(selection: selection, in: index, maxLevel: depth ?? 4)
        case .bullet: ListEditing.cycleBullet(in: source, selection: selection, style: style, maxLevel: depth ?? 2)
        case .task: ListEditing.toggleTask(in: source, selection: selection, style: style)
        case .quote: FormatToggle.toggleQuote(selection: selection, in: index)
        case .bold: FormatToggle.toggleInline(.strong, selection: selection, in: index)
        case .code: FormatToggle.toggleInlineCode(selection: selection, in: index)
        }
        return edit.map { FormatBar.write(source.replacingCharacters(in: $0.replaceRange, with: $0.replacement), $0.newSelection) } ?? "不动"
    }

    /// 从头一个开始，点一下变成下一个。
    private func tap(_ button: Button, _ steps: [String], style: ListFormat = ListFormat(), depth: Int? = nil, line: UInt = #line) {
        for (before, after) in zip(steps, steps.dropFirst()) { XCTAssertEqual(press(button, before, style, depth), after, before.debugDescription, line: line) }
    }

    func testHeadings() {
        tap(.heading, ["«甲\n乙»", "«# 甲\n# 乙»", "«## 甲\n## 乙»", "«### 甲\n### 乙»", "«#### 甲\n#### 乙»", "«甲\n乙»"])
        tap(.heading, ["«甲\n乙»", "«# 甲\n# 乙»", "«## 甲\n## 乙»", "«甲\n乙»"], depth: 2)
        // 照头一行走，别的行都改成一样的；列表、引用的标记换掉，深一点的列表项也认得
        tap(.heading, ["«# 甲\n乙\n\n- 丙\n    - 丁\n> 戊»", "«## 甲\n## 乙\n\n## 丙\n## 丁\n## 戊»"])
        tap(.heading, ["«\n甲\n### 乙»", "«\n# 甲\n# 乙»"])
        // 只选中半行的也算那一行；末尾只带上换行的，下一行不算
        tap(.heading, ["甲«一\r\n乙»二\r\n丙", "# 甲«一\r\n# 乙»二\r\n丙"])
        tap(.heading, ["«甲\n»乙", "# «甲\n»乙"])
        // 代码、表格、分隔线不动
        tap(.heading, ["«甲\n\n```\n码\n```\n\n| a |\n| - |\n| b |\n\n---\n\n乙»", "«# 甲\n\n```\n码\n```\n\n| a |\n| - |\n| b |\n\n---\n\n# 乙»"])
        tap(.heading, ["甲\n\n«| a |\n| - |»", "不动"])
        // 只有一行的照旧
        tap(.heading, ["甲‸乙", "# 甲‸乙", "## 甲‸乙"])
        tap(.heading, ["> 甲‸", "# 甲‸"])
        tap(.heading, ["‸", "# ‸"])
    }

    func testQuotes() {
        // 整块包起来，再点原样还回去
        for (before, after) in [
            ("«甲\n\n乙»", "«> 甲\n>\n> 乙»"), ("«甲\n乙\n»丙", "«> 甲\n> 乙\n»丙"),
            ("«# 题\n\n- 甲\n    - 乙\n\n```\n码\n\n码\n```\n\n| a |\n| - |»", "«> # 题\n>\n> - 甲\n>     - 乙\n>\n> ```\n> 码\n>\n> 码\n> ```\n>\n> | a |\n> | - |»"),
            ("- 甲\n«- 乙\n- 丙»\n- 丁", "- 甲\n«> - 乙\n> - 丙»\n- 丁"),
            // 写在列表项底下的，还在那一项底下
            ("- 甲\n\n«  第二段\n\n  第三段»", "- 甲\n\n«  > 第二段\n  >\n  > 第三段»"), ("- 甲\n«    - 乙\n    - 丙»", "- 甲\n«  >   - 乙\n  >   - 丙»"),
        ] { tap(.quote, [before, after, before]) }
        // 有的已经是了，只加别的
        tap(.quote, ["«> 甲\n\n乙»", "«> 甲\n>\n> 乙»", "«甲\n\n乙»"])
        tap(.quote, ["«> > 甲\n> > 乙»", "«> 甲\n> 乙»", "«甲\n乙»"])
        // 只选中半截的代码不动
        tap(.quote, ["«甲\n\n```\n码»\n```", "«> 甲\n\n```\n码»\n```"])
        // 只有一行的，标题、列表的标记换掉
        tap(.quote, ["‸甲", "> ‸甲", "‸甲"])
        tap(.quote, ["## 甲‸", "> 甲‸", "甲‸"])
        tap(.quote, ["- 甲\n\n  乙‸", "- 甲\n\n  > 乙‸", "- 甲\n\n  乙‸"])
    }

    func testTasks() {
        tap(.task, ["«甲\n\n乙»", "«- [ ] 甲\n\n- [ ] 乙»", "«甲\n\n乙»"])
        // 在第几级还在第几级，做完的不动；符号照原来的
        tap(.task, ["«- 甲\n  - 乙\n- [x] 丙»", "«- [ ] 甲\n  - [ ] 乙\n- [x] 丙»"])
        tap(.task, ["«* 甲\n1. 乙\n## 丙\n> 丁»", "«* [ ] 甲\n* [ ] 乙\n* [ ] 丙\n* [ ] 丁»"])
        // 一项里的第二段还是它的，恢复成正文时一起退出来
        tap(.task, ["«- 甲\n\n  第二段\n- 乙»", "«- [ ] 甲\n\n  第二段\n- [ ] 乙»", "«甲\n\n第二段\n乙»"])
        tap(.task, ["- 甲\n    - 乙‸", "- 甲\n    - [ ] 乙‸", "- 甲\n乙‸"])
        tap(.task, ["> - 甲‸", "> - [ ] 甲‸"])
        tap(.task, ["甲‸", "- [ ] 甲‸", "甲‸"])
    }

    func testBullets() {
        tap(.bullet, ["«甲\n乙»", "«- 甲\n- 乙»", "«  - 甲\n  - 乙»", "«甲\n乙»"])
        tap(.bullet, ["- 头\n«甲\n乙»", "- 头\n«- 甲\n- 乙»", "- 头\n«  - 甲\n  - 乙»", "- 头\n«甲\n乙»"])
        tap(.bullet, ["«甲\n1. 乙\n- [ ] 丙\n## 丁\n- 戊»", "«- 甲\n- 乙\n- 丙\n- 丁\n- 戊»"])
        // 子项、一项里的第二段跟着走，夹在中间的正文不动
        tap(.bullet, ["- 头\n«- 甲\n\n  第二段\n- 乙»\n  - 丙", "- 头\n«  - 甲\n\n    第二段\n  - 乙»\n    - 丙", "- 头\n«甲\n\n第二段\n乙»\n  - 丙"])
        tap(.bullet, ["- 头\n«- 甲\n\n正文\n\n- 乙»", "- 头\n«  - 甲\n\n正文\n\n  - 乙»"])
        tap(.bullet, ["«甲\n```\n码\n```\n乙»", "«- 甲\n```\n码\n```\n- 乙»"])
        // 最多几级
        tap(.bullet, ["- 甲\n  - 乙\n  - 丙‸", "- 甲\n  - 乙\n    - 丙‸", "- 甲\n  - 乙\n丙‸"], depth: 3)
        tap(.bullet, ["甲‸", "- 甲‸", "甲‸"], depth: 1)
        tap(.bullet, ["- 甲\n«- 乙\n- 丙»", "- 甲\n«  - 乙\n  - 丙»", "- 甲\n«乙\n丙»"])
    }

    /// 先照文稿里离得最近的写法，没有先例才照设置。
    func testListFormatComesFromTheDocumentFirst() {
        let style = ListFormat(bullet: .asterisk, indentation: .fourSpaces)
        tap(.bullet, ["甲‸", "* 甲‸"], style: style)
        tap(.bullet, ["* 甲\n* 乙‸", "* 甲\n    * 乙‸"], style: style)
        tap(.bullet, ["1. 甲\n* 乙‸", "1. 甲\n    * 乙‸"], style: style)
        tap(.bullet, ["100. 甲\n* 乙‸", "100. 甲\n     * 乙‸"], style: style)
        tap(.bullet, ["- 甲\n  - 子\n\n正文\n\n乙‸", "- 甲\n  - 子\n\n正文\n\n- 乙‸"], style: style)
        tap(.bullet, ["- 甲\n  - 子\n\n正文\n\n- 乙\n- 丙‸", "- 甲\n  - 子\n\n正文\n\n- 乙\n  - 丙‸"], style: style)
        // 离得最近的说了算；代码里的不是先例
        tap(.bullet, ["+ 远\n\n正文\n\n- 近\n\n正文\n\n甲‸", "+ 远\n\n正文\n\n- 近\n\n正文\n\n- 甲‸"], style: style)
        tap(.bullet, ["```\n- 码\n```\n\n甲‸", "```\n- 码\n```\n\n* 甲‸"], style: style)
        tap(.task, ["«甲\n乙»", "«* [ ] 甲\n* [ ] 乙»"], style: style)
        let tabs = ListFormat(indentation: .tab)
        tap(.bullet, ["- 甲\n- 乙‸", "- 甲\n\t- 乙‸"], style: tabs)
        tap(.bullet, ["100. 甲\n- 乙‸", "100. 甲\n\t\t- 乙‸"], style: tabs)
        // 引用里、顶层的头一项用空格
        tap(.bullet, ["> - 甲\n> - 乙‸", "> - 甲\n>     - 乙‸"], style: tabs)
        tap(.bullet, ["- 甲‸", "  - 甲‸"], style: tabs)
    }

    func testBold() {
        tap(.bold, ["«甲\n乙»", "**«甲**\n**乙»**", "«甲\n乙»"])
        tap(.bold, ["«- 甲\n- [ ] 乙\n> 丙»", "- **«甲**\n- [ ] **乙**\n> **丙»**", "- «甲\n- [ ] 乙\n> 丙»"])
        tap(.bold, ["«| 甲 | 乙 |\n| - | - |\n| 丙 | 丁 |»", "| **«甲** | **乙** |\n| - | - |\n| **丙** | **丁»** |", "| «甲 | 乙 |\n| - | - |\n| 丙 | 丁» |"])
        // 有的已经是了，只加别的；代码里的不算
        tap(.bold, ["«**甲**\n\n```\n码\n```\n\n乙»", "«**甲**\n\n```\n码\n```\n\n**乙»**", "«甲\n\n```\n码\n```\n\n乙»"])
        // 标点挨着的改插标签，一截一截地定
        tap(.bold, ["这是«“重点”\n别的»后文", "这是<strong>«“重点”</strong>\n**别的»**后文", "这是«“重点”\n别的»后文"])
        tap(.bold, ["«甲\n乙»“丙”", "**«甲**\n**乙»**“丙”"])
        // 一对标记圈着几行的，整个去掉
        tap(.bold, ["«**甲\n乙\n丙**»", "«甲\n乙\n丙»"])
        tap(.bold, ["«甲\n»乙", "**«甲»**\n乙"])
    }

    func testCode() {
        tap(.code, ["«甲\n乙»", "«`甲`\n`乙`»", "«甲\n乙»"])
        tap(.code, ["«- 甲\n- `乙`»", "- «`甲`\n- `乙`»", "- «甲\n- 乙»"])
        tap(.code, ["甲«乙»", "甲`«乙»`", "甲«乙»"])
    }
}
