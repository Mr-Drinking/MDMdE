// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
import Foundation
@testable import MarkdownCore

// MARK: - 加粗 / 斜体 / 删除线的定界规则

final class EmphasisRulesTests: XCTestCase {

    struct Case: Decodable {
        let marker: String
        let before: String
        let inner: String
        let after: String
        let expected: Bool
    }

    /// 对照答案来自 markdown-it 的实际渲染（scripts/gen-emphasis-fixtures.mjs 生成）。
    func testMatchesMarkdownItOnAllFixtures() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "emphasis-cases", withExtension: "json", subdirectory: "Fixtures"))
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
        XCTAssertGreaterThan(cases.count, 1000)

        var mismatches: [String] = []
        for c in cases {
            let marker = try XCTUnwrap(InlineMarker(rawValue: c.marker))
            let text = c.before + c.inner + c.after
            let start = text.index(text.startIndex, offsetBy: c.before.count)
            let end = text.index(start, offsetBy: c.inner.count)
            let actual = EmphasisRules.wrapsCorrectly(marker, in: text, selection: start..<end, rule: .spec031)
            if actual != c.expected {
                mismatches.append("「\(c.before)\(c.marker)\(c.inner)\(c.marker)\(c.after)」markdown-it=\(c.expected)")
            }
        }
        XCTAssertTrue(mismatches.isEmpty, "与 markdown-it 不一致 \(mismatches.count) 个：\(mismatches.prefix(12))")
    }

    private func range(of inner: String, in text: String) -> Range<String.Index> {
        text.range(of: inner)!
    }

    func testChinesePunctuationFallsBackToHTML() {
        let text = "这是“重点”后文"
        let selection = range(of: "“重点”", in: text)
        XCTAssertEqual(EmphasisRules.decision(for: .strong, in: text, selection: selection), .html(tag: "strong"))
        XCTAssertEqual(EmphasisRules.wrap(.strong, in: text, selection: selection), "这是<strong>“重点”</strong>后文")
        XCTAssertEqual(EmphasisRules.wrap(.emphasis, in: text, selection: selection), "这是<em>“重点”</em>后文")
        XCTAssertEqual(EmphasisRules.wrap(.strikethrough, in: text, selection: selection), "这是<del>“重点”</del>后文")
    }

    func testPlainTextUsesMarkdown() {
        let text = "中文加粗中文"
        XCTAssertEqual(EmphasisRules.wrap(.strong, in: text, selection: range(of: "加粗", in: text)), "中文**加粗**中文")
        let english = "make this bold now"
        XCTAssertEqual(EmphasisRules.wrap(.emphasis, in: english, selection: range(of: "bold", in: english)), "make this *bold* now")
    }

    func testSelectionIsTrimmedBeforeWrapping() {
        let text = "选中 带空格 的词"
        let selection = range(of: " 带空格 ", in: text)
        XCTAssertEqual(EmphasisRules.wrap(.strong, in: text, selection: selection), "选中 **带空格** 的词")
    }

    func testTrailingFullStopInsideSelection() {
        let text = "这是重点。后文"
        XCTAssertEqual(EmphasisRules.decision(for: .strong, in: text, selection: range(of: "重点。", in: text)), .html(tag: "strong"))
        // 句号留在外面就没问题
        XCTAssertEqual(EmphasisRules.decision(for: .strong, in: text, selection: range(of: "重点", in: text)), .markdown("**"))
    }

    func testAdjacentDelimiterIsTreatedAsUnsafe() {
        let text = "a*b*c"
        XCTAssertEqual(EmphasisRules.decision(for: .emphasis, in: text, selection: range(of: "b", in: text)), .html(tag: "em"))
    }

    /// 两种标点口径的差别：非 ASCII 的符号（如 ￥）在 0.31 里算标点，在 0.29 / cmark-gfm 里不算。
    func testSymbolsDifferBetweenSpecVersions() {
        let text = "价格￥100元"
        let selection = range(of: "￥100", in: text)
        XCTAssertFalse(EmphasisRules.wrapsCorrectly(.strong, in: text, selection: selection, rule: .spec031))
        XCTAssertTrue(EmphasisRules.wrapsCorrectly(.strong, in: text, selection: selection, rule: .spec029))
        // 默认要求两种口径都成立，所以这里回退到 HTML
        XCTAssertEqual(EmphasisRules.decision(for: .strong, in: text, selection: selection), .html(tag: "strong"))
    }
}

// MARK: - 表格对齐

final class TableFormatterTests: XCTestCase {

    func testDisplayWidth() {
        XCTAssertEqual(DisplayWidth.of("abc"), 3)
        XCTAssertEqual(DisplayWidth.of("中文"), 4)
        XCTAssertEqual(DisplayWidth.of("Mermaid 流程图"), 14)
        XCTAssertEqual(DisplayWidth.of("ｆｕｌｌ"), 8)
        XCTAssertEqual(DisplayWidth.of("e\u{301}"), 1)          // 组合重音不占宽度
        XCTAssertEqual(DisplayWidth.of("👨‍👩‍👧"), 2)                // 零宽连接符组成的表情按 2 格
        XCTAssertEqual(DisplayWidth.of("“引号”"), 6)
        XCTAssertEqual(DisplayWidth.of("“引号”", ambiguousIsWide: true), 8)
    }

    func testFormatsMixedWidthTable() throws {
        let input = [
            "| 功能 | 状态 | 备注 |",
            "| :--- | :---: | ---: |",
            "| 脚注 | 支持 | 见下文 |",
            "| Mermaid 流程图 | ok | x |",
        ]
        let output = try XCTUnwrap(TableFormatter.format(lines: input))
        XCTAssertEqual(output, [
            "| 功能           | 状态 |   备注 |",
            "| :------------- | :--: | -----: |",
            "| 脚注           | 支持 | 见下文 |",
            "| Mermaid 流程图 |  ok  |      x |",
        ])
        let widths = Set(output.map { DisplayWidth.of($0) })
        XCTAssertEqual(widths.count, 1, "每一行的显示宽度应当相同")
        XCTAssertEqual(TableFormatter.format(lines: output), output, "再格式化一次不应有变化")
    }

    func testEscapedPipeStaysInCell() throws {
        let output = try XCTUnwrap(TableFormatter.format(lines: ["a|b", "-|-", "x \\| y|z"]))
        XCTAssertEqual(output, [
            "| a      | b   |",
            "| ------ | --- |",
            "| x \\| y | z   |",
        ])
    }

    func testShortRowsArePadded() throws {
        let output = try XCTUnwrap(TableFormatter.format("| a | b |\n|---|---|\n| 1 |"))
        XCTAssertEqual(output, "| a   | b   |\n| --- | --- |\n| 1   |     |")
    }

    func testRejectsNonTables() {
        XCTAssertNil(TableFormatter.format(lines: ["只是一段文字", "第二行"]))
        XCTAssertNil(TableFormatter.format(lines: ["| a | b |", "| x | y |"]))        // 第二行不是分隔行
        XCTAssertNil(TableFormatter.format(lines: ["| a | b |", "| --- |"]))          // 列数不一致
    }
}

// MARK: - 列表续行

final class ListContinuationTests: XCTestCase {

    func testContinuesLists() {
        XCTAssertEqual(ListContinuation.action(forLine: "- 条目"), .insert("\n- "))
        XCTAssertEqual(ListContinuation.action(forLine: "  * 子项"), .insert("\n  * "))
        XCTAssertEqual(ListContinuation.action(forLine: "+ plus"), .insert("\n+ "))
        XCTAssertEqual(ListContinuation.action(forLine: "3. 第三条"), .insert("\n4. "))
        XCTAssertEqual(ListContinuation.action(forLine: "9) 第九条"), .insert("\n10) "))
        XCTAssertEqual(ListContinuation.action(forLine: "- [x] 已完成"), .insert("\n- [ ] "))
        XCTAssertEqual(ListContinuation.action(forLine: "\t- [ ] 缩进的待办"), .insert("\n\t- [ ] "))
        XCTAssertEqual(ListContinuation.action(forLine: "> 引用"), .insert("\n> "))
        XCTAssertEqual(ListContinuation.action(forLine: "> - 引用里的列表"), .insert("\n> - "))
    }

    func testEmptyItemEndsList() {
        XCTAssertEqual(ListContinuation.action(forLine: "- "), .endList(prefixLength: 2))
        XCTAssertEqual(ListContinuation.action(forLine: "1. "), .endList(prefixLength: 3))
        XCTAssertEqual(ListContinuation.action(forLine: "- [ ] "), .endList(prefixLength: 6))
        XCTAssertEqual(ListContinuation.action(forLine: "> "), .endList(prefixLength: 2))
    }

    func testOrdinaryLines() {
        XCTAssertEqual(ListContinuation.action(forLine: "普通段落"), .none)
        XCTAssertEqual(ListContinuation.action(forLine: "-不是列表"), .none)
        XCTAssertEqual(ListContinuation.action(forLine: "2026.12 不是列表"), .none)
        XCTAssertEqual(ListContinuation.action(forLine: ""), .none)
    }
}

// MARK: - 字数统计

final class WordCounterTests: XCTestCase {

    func testMixedChineseAndEnglish() {
        let stats = WordCounter.count("写作 is fun，共 3 个词。")
        XCTAssertEqual(stats.cjkCharacters, 5)
        XCTAssertEqual(stats.latinWords, 3)
        XCTAssertEqual(stats.words, 8)
    }

    func testWordJoiners() {
        XCTAssertEqual(WordCounter.count("don't state-of-the-art 3.14 1,000").latinWords, 4)
        XCTAssertEqual(WordCounter.count("end. Start, again").latinWords, 3)
    }

    func testKanaAndHangul() {
        XCTAssertEqual(WordCounter.count("こんにちは 한국어").cjkCharacters, 8)
    }

    func testCharacterCounts() {
        let stats = WordCounter.count("a b\n")
        XCTAssertEqual(stats.characters, 2)
        XCTAssertEqual(stats.charactersIncludingSpaces, 4)
    }
}

// MARK: - UTF-8 与 LF

final class TextNormalizerTests: XCTestCase {

    func testStripsBOMAndCRLF() throws {
        let data = Data([0xEF, 0xBB, 0xBF] + Array("标题\r\n正文\r\n".utf8))
        let result = try XCTUnwrap(TextNormalizer.decodeUTF8(data))
        XCTAssertEqual(result.text, "标题\n正文\n")
        XCTAssertTrue(result.report.hadBOM)
        XCTAssertEqual(result.report.lineEnding, .crlf)
        XCTAssertTrue(result.report.changed)
    }

    func testCleanFileIsUnchanged() throws {
        let result = try XCTUnwrap(TextNormalizer.decodeUTF8(Data("a\nb".utf8)))
        XCTAssertEqual(result.report.lineEnding, .lf)
        XCTAssertFalse(result.report.changed)
    }

    func testMixedLineEndings() throws {
        let result = try XCTUnwrap(TextNormalizer.decodeUTF8(Data("a\r\nb\nc\rd".utf8)))
        XCTAssertEqual(result.text, "a\nb\nc\nd")
        XCTAssertEqual(result.report.lineEnding, .mixed)
    }

    func testRejectsNonUTF8() {
        // 「你好」的 GBK 编码
        XCTAssertNil(TextNormalizer.decodeUTF8(Data([0xC4, 0xE3, 0xBA, 0xC3])))
    }

    func testEncodeAlwaysWritesLF() {
        XCTAssertEqual(TextNormalizer.encode("a\r\nb\rc\n"), Data("a\nb\nc\n".utf8))
    }
}

// MARK: - 大纲

final class OutlineScannerTests: XCTestCase {

    let document = """
    ---
    title: 示例
    ---

    # 一级
    正文
    ## 二级 A ##
    ```swift
    # 代码里的井号不是标题
    ```
    ### 三级
    ## 二级 B
    #不是标题
    # 另一个一级
    """

    func testHeadings() {
        let headings = OutlineScanner.headings(in: document)
        XCTAssertEqual(headings.map(\.title), ["一级", "二级 A", "三级", "二级 B", "另一个一级"])
        XCTAssertEqual(headings.map(\.level), [1, 2, 3, 2, 1])
        XCTAssertEqual(headings.map(\.line), [4, 6, 10, 11, 13])
    }

    func testTree() {
        let tree = OutlineScanner.tree(from: OutlineScanner.headings(in: document))
        XCTAssertEqual(tree.count, 2)
        XCTAssertEqual(tree[0].children.map(\.heading.title), ["二级 A", "二级 B"])
        XCTAssertEqual(tree[0].children[0].children.map(\.heading.title), ["三级"])
        XCTAssertTrue(tree[1].children.isEmpty)
    }

    func testHandlesCRLF() {
        XCTAssertEqual(OutlineScanner.headings(in: "# a\r\n\r\n## b\r\n").map(\.title), ["a", "b"])
    }
}

// MARK: - 大纲的当前位置

final class OutlinePositionTests: XCTestCase {

    private let document = OutlineScannerTests().document
    /// 标题在第 4、6、10、11、13 行（从 0 数）
    private var headings: [Heading] { OutlineScanner.headings(in: document) }

    private func title(atLine line: Int) -> String? {
        OutlineScanner.headingIndex(atLine: line, in: headings).map { headings[$0].title }
    }

    func testLineBelongsToTheNearestHeadingAtOrAboveIt() {
        XCTAssertEqual(title(atLine: 4), "一级", "标题那一行就算这一节")
        XCTAssertEqual(title(atLine: 5), "一级")
        XCTAssertEqual(title(atLine: 6), "二级 A")
        XCTAssertEqual(title(atLine: 8), "二级 A", "代码块里的井号不是标题")
        XCTAssertEqual(title(atLine: 10), "三级")
        XCTAssertEqual(title(atLine: 12), "二级 B", "上一节层级再深，也只看离得最近的")
        XCTAssertEqual(title(atLine: 500), "另一个一级", "超出文末按最后一节")
    }

    func testNothingIsMarkedBeforeTheFirstHeadingOrWithoutHeadings() {
        XCTAssertNil(title(atLine: 0), "停在 YAML 头里")
        XCTAssertNil(title(atLine: 3))
        XCTAssertNil(OutlineScanner.headingIndex(atLine: 3, in: []))
    }

    /// 停在空行上时，最先看到的是下面有字的那一行。三种换行符都一样。
    func testFirstLineWithTextSkipsBlankLines() {
        for newline in ["\n", "\r\n", "\r"] {
            let text = ["", "甲", "", " \t　", "# 乙", "丙", "", ""].joined(separator: newline)
            let index = LineIndex(text: text)
            XCTAssertEqual(index.lineCount, 8)
            let found = (-1...9).map { index.firstLineWithText(from: $0, in: text as NSString) }
            XCTAssertEqual(found, [1, 1, 1, 4, 4, 4, 5, 7, 7, 7, 7], "换行符\(newline.debugDescription)")
        }
        XCTAssertEqual(LineIndex(text: "").firstLineWithText(from: 3, in: ""), 0)
        // 索引比文字旧（文字刚变短）时不越界
        XCTAssertEqual(LineIndex(text: "甲\n乙\n丙").firstLineWithText(from: 1, in: "甲"), 2)
    }
}

// MARK: - 语义化样式

final class SemanticStyleTests: XCTestCase {

    func testHeadingsAreNotEnlargedWithLineNumbers() {
        let style = SemanticStyle(showsLineNumbers: true)
        for level in 1...6 { XCTAssertEqual(style.headingScale(level: level), 1.0) }
        XCTAssertTrue(style.headingIsBold)
    }

    func testHeadingsAreEnlargedWithoutLineNumbers() {
        let style = SemanticStyle(showsLineNumbers: false)
        XCTAssertEqual(style.headingScale(level: 1), 1.6)
        XCTAssertEqual(style.headingScale(level: 3), 1.25)
        XCTAssertEqual(style.headingScale(level: 6), 1.0)
        XCTAssertEqual(style.headingScale(level: 9), 1.0)
    }
}
