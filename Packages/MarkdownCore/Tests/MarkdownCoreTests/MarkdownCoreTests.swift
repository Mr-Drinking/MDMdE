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
        /// 在 GitHub 上生不生效
        let github: Bool
        /// 在 markdown-it（CommonMark 0.31）里生不生效
        let commonMark: Bool
    }

    /// 对照答案来自 GitHub 和 markdown-it 的实际渲染（scripts/gen-github-fixtures.mjs 生成）。
    func testMatchesGitHubAndCommonMarkOnAllFixtures() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "emphasis-cases", withExtension: "json", subdirectory: "Fixtures"))
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
        XCTAssertGreaterThan(cases.count, 1000)

        var mismatches: [String] = []
        for c in cases {
            let marker = try XCTUnwrap(InlineMarker(rawValue: c.marker))
            let text = c.before + c.inner + c.after
            let start = text.index(text.startIndex, offsetBy: c.before.count)
            let selection = start..<text.index(start, offsetBy: c.inner.count)
            for (name, rule, expected) in [("GitHub", PunctuationRule.spec029, c.github), ("CommonMark", .spec031, c.commonMark)]
            where EmphasisRules.wrapsCorrectly(marker, in: text, selection: selection, rule: rule) != expected {
                mismatches.append("「\(c.before)\(c.marker)\(c.inner)\(c.marker)\(c.after)」\(name)=\(expected)")
            }
            // 格式栏只在两边都生效时才插定界符
            let decision: WrapDecision = c.github && c.commonMark ? .markdown(c.marker) : .html(tag: marker.htmlTag)
            if EmphasisRules.decision(for: marker, in: text, selection: selection) != decision {
                mismatches.append("「\(c.before)|\(c.inner)|\(c.after)」应插\(decision)")
            }
        }
        XCTAssertTrue(mismatches.isEmpty, "不一致 \(mismatches.count) 个：\(mismatches.prefix(12))")
    }

    private func range(of inner: String, in text: String) -> Range<String.Index> {
        text.range(of: inner)!
    }

    func testChinesePunctuationFallsBackToHTML() {
        let text = "这是“重点”后文"
        let selection = range(of: "“重点”", in: text)
        XCTAssertEqual(EmphasisRules.decision(for: .strong, in: text, selection: selection), .html(tag: "strong"))
        XCTAssertEqual(EmphasisRules.decision(for: .emphasis, in: text, selection: selection), .html(tag: "em"))
        XCTAssertEqual(EmphasisRules.decision(for: .strikethrough, in: text, selection: selection), .html(tag: "del"))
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

    /// 两种标点口径的差别：非 ASCII 的符号（如 ¥、℃）在 0.31 里算标点，在 GitHub 上不算。
    /// 格式栏要求两种都成立：插出来的放到别的 Markdown 软件里也得生效，所以照旧插 HTML 标签。
    func testSymbolsFallBackToHTMLInTheFormatBar() {
        for (text, inner) in [("价格¥100元", "¥100"), ("价格￥100元", "￥100"), ("温度30℃以上", "30℃"), ("重点→后文", "重点→")] {
            let selection = range(of: inner, in: text)
            XCTAssertFalse(EmphasisRules.wrapsCorrectly(.strong, in: text, selection: selection, rule: .spec031), text)
            XCTAssertTrue(EmphasisRules.wrapsCorrectly(.strong, in: text, selection: selection, rule: .spec029), text)
            for marker in InlineMarker.allCases {
                XCTAssertEqual(EmphasisRules.decision(for: marker, in: text, selection: selection), .html(tag: marker.htmlTag), text)
            }
        }
    }

    /// GitHub 判断 `*` 时当旁边的 `~` 不存在：`中~~**“重点”**~~中` 不生效，要插标签；`中~~**重点**~~中` 生效。
    func testFormatBarLooksPastTildesLikeGitHub() {
        for (text, inner, strong) in [
            ("中~~“重点”~~中", "“重点”", WrapDecision.html(tag: "strong")),
            ("中~~重点~~中", "重点", .markdown("**")),
            ("~~“重点”~~", "“重点”", .markdown("**")),
        ] {
            XCTAssertEqual(EmphasisRules.decision(for: .strong, in: text, selection: range(of: inner, in: text)), strong, text)
        }
        // 反过来不跳过：`中**~~“重点”~~**中` 的删除线在 GitHub 上生效
        XCTAssertEqual(EmphasisRules.decision(for: .strikethrough, in: "中**“重点”**中", selection: range(of: "“重点”", in: "中**“重点”**中")), .markdown("~~"))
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
        let output = try XCTUnwrap(TableFormatter.format(lines: ["| a | b |", "|---|---|", "| 1 |"]))
        XCTAssertEqual(output, ["| a   | b   |", "| --- | --- |", "| 1   |     |"])
    }

    func testRejectsNonTables() {
        XCTAssertNil(TableFormatter.format(lines: ["只是一段文字", "第二行"]))
        XCTAssertNil(TableFormatter.format(lines: ["| a | b |", "| x | y |"]))        // 第二行不是分隔行
        XCTAssertNil(TableFormatter.format(lines: ["| a | b |", "| --- |"]))          // 列数不一致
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

    /// 从大纲跳过去弹一下的是标题的字，不带井号标记。三种换行符都一样，正文变短了不越界。
    func testTitleRangeCoversOnlyTheWords() {
        for newline in ["\n", "\r\n", "\r"] {
            let source = ["前言", "", "## 第二 章 ##", "#", "  # #5 号😀", "", "下划线 式", "===", "", "占了", "两行", "---", "# 末尾"]
            let text = source.joined(separator: newline) as NSString, lines = LineIndex(text: text as String)
            let headings = OutlineScanner.headings(in: text as String)
            let words = headings.map { $0.titleRange(in: text, lines: lines).map(text.substring(with:)) }
            XCTAssertEqual(words, ["第二 章", nil, "#5 号😀", "下划线 式", "占了", "末尾"], "换行符\(newline.debugDescription)")
            XCTAssertEqual(headings.map(\.line), [2, 3, 4, 6, 9, 12])
            let last = headings[5]
            XCTAssertEqual(last.titleRange(in: text, lines: lines), NSRange(location: text.length - 2, length: 2))
            XCTAssertNil(last.titleRange(in: "前言", lines: lines), "索引比文字旧")
            XCTAssertNil(last.titleRange(in: "前言", lines: LineIndex(text: "前言")))
        }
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
    }

    func testHeadingsAreEnlargedWithoutLineNumbers() {
        let style = SemanticStyle(showsLineNumbers: false)
        XCTAssertEqual(style.headingScale(level: 1), 1.6)
        XCTAssertEqual(style.headingScale(level: 3), 1.25)
        XCTAssertEqual(style.headingScale(level: 6), 1.0)
        XCTAssertEqual(style.headingScale(level: 9), 1.0)
    }
}
