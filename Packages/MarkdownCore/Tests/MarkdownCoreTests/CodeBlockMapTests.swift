// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
import Foundation
@testable import MarkdownCore

// MARK: - 代码块区间，以及改动后要重新套样式的范围

final class CodeBlockMapTests: XCTestCase {

    private let doc = """
    ---
    title: 样例
    ---
    # 标题

    正文第一段。

    ```swift
    let a = 1
    ```

    后文。

    更多后文。

    """

    /// 把 text 里的 range 换成 replacement，返回新文本和 NSTextStorage 会报告的那次改动。
    private func apply(_ text: String, replacing range: NSRange, with replacement: String) -> (String, TextEdit) {
        let result = (text as NSString).replacingCharacters(in: range, with: replacement)
        let inserted = (replacement as NSString).length
        return (result, TextEdit(range: NSRange(location: range.location, length: inserted),
                                 changeInLength: inserted - range.length))
    }

    private func location(of needle: String, in text: String, from start: Int = 0) -> Int {
        let ns = text as NSString
        return ns.range(of: needle, range: NSRange(location: start, length: ns.length - start)).location
    }

    private func length(_ text: String) -> Int { (text as NSString).length }

    func testFindsFrontMatterAndFencedBlock() {
        let map = CodeBlockMap(text: doc)
        XCTAssertEqual(map.ranges.count, 2)
        XCTAssertEqual(map.ranges[0], NSRange(location: 0, length: length("---\ntitle: 样例\n---\n")))
        let fence = location(of: "```swift", in: doc)
        let afterClosing = location(of: "```\n", in: doc, from: fence + 3) + 4
        XCTAssertEqual(map.ranges[1], NSRange(location: fence, length: afterClosing - fence))
    }

    func testUnclosedFenceRunsToTheEnd() {
        let text = "正文\n\n```\ncode\n后文\n"
        let map = CodeBlockMap(text: text)
        XCTAssertEqual(map.ranges, [NSRange(location: location(of: "```", in: text), length: length(text) - location(of: "```", in: text))])
    }

    func testIsCode() {
        let map = CodeBlockMap(text: doc)
        XCTAssertTrue(map.isCode(at: 0))
        XCTAssertTrue(map.isCode(at: location(of: "let a", in: doc)))
        XCTAssertFalse(map.isCode(at: location(of: "正文", in: doc)))
        XCTAssertFalse(map.isCode(at: location(of: "后文", in: doc)))
    }

    /// 圆角底色要知道一个段落是不是代码块的第一行、最后一行，所以要能拿到整个代码块的区间。
    func testRangeContainingALocation() {
        let map = CodeBlockMap(text: doc)
        let inside = location(of: "let a", in: doc)
        XCTAssertEqual(map.range(containing: inside), map.ranges[1])
        XCTAssertEqual(map.range(containing: map.ranges[1].location), map.ranges[1])
        XCTAssertNil(map.range(containing: NSMaxRange(map.ranges[1])))   // 区间是半开的
        XCTAssertNil(map.range(containing: location(of: "后文", in: doc)))
    }

    /// 实验 01 的真机缺陷：在代码块前面打字，后面的区间只是整体平移，不该整篇重新套样式。
    func testTypingBeforeACodeBlockIsOnlyAShift() {
        let old = CodeBlockMap(text: doc)
        let (text, edit) = apply(doc, replacing: NSRange(location: location(of: "正文", in: doc), length: 0), with: "你好")
        XCTAssertNil(CodeBlockMap(text: text).restyleRange(comparedTo: old, edit: edit))
    }

    func testTypingInsideACodeBlockChangesNothingElse() {
        let old = CodeBlockMap(text: doc)
        let at = location(of: "= 1", in: doc) + 3
        let (text, edit) = apply(doc, replacing: NSRange(location: at, length: 0), with: "23")
        XCTAssertNil(CodeBlockMap(text: text).restyleRange(comparedTo: old, edit: edit))
    }

    func testTypingInsideFrontMatterChangesNothingElse() {
        let old = CodeBlockMap(text: doc)
        let (text, edit) = apply(doc, replacing: NSRange(location: location(of: "样例", in: doc), length: 2), with: "长文样例")
        XCTAssertNil(CodeBlockMap(text: text).restyleRange(comparedTo: old, edit: edit))
    }

    func testOpeningAFenceRestylesFromThereToTheEnd() {
        let old = CodeBlockMap(text: doc)
        let at = location(of: "后文", in: doc)
        let (text, edit) = apply(doc, replacing: NSRange(location: at, length: 0), with: "```\n")
        let range = CodeBlockMap(text: text).restyleRange(comparedTo: old, edit: edit)
        XCTAssertEqual(range, NSRange(location: at, length: length(text) - at))
    }

    /// 删掉闭合的围栏：代码块延伸到文末。代码块开头在改动之前，状态没变，不该从那里开始重新套样式。
    func testDeletingTheClosingFenceRestylesFromThereToTheEnd() {
        let old = CodeBlockMap(text: doc)
        let closing = location(of: "```\n", in: doc, from: location(of: "let a", in: doc))
        let (text, edit) = apply(doc, replacing: NSRange(location: closing, length: 4), with: "")
        let range = CodeBlockMap(text: text).restyleRange(comparedTo: old, edit: edit)
        XCTAssertEqual(range, NSRange(location: closing, length: length(text) - closing))
    }

    func testClosingAnOpenFenceRestylesTheTextThatLeavesTheBlock() {
        let open = "正文\n\n```\ncode\n后文\n\n更多\n"
        let old = CodeBlockMap(text: open)
        let at = location(of: "后文", in: open)
        let (text, edit) = apply(open, replacing: NSRange(location: at, length: 0), with: "```\n")
        let range = CodeBlockMap(text: text).restyleRange(comparedTo: old, edit: edit)
        XCTAssertEqual(range, NSRange(location: at, length: length(text) - at))
    }

    /// 修复重构计划 2B：文末未闭合的代码块往下伸长时，原来的末行不再是末行，要重套它去掉下圆角；
    /// 只从改动处开始重套的话，旧末行的下圆角留在原地，代码块中间像断开一样。
    func testExtendingAnUnclosedFenceRestylesTheOldLastLine() {
        let open = "正文\n\n```\ncode\n"
        let old = CodeBlockMap(text: open)
        let (text, edit) = apply(open, replacing: NSRange(location: length(open), length: 0), with: "x")
        let range = CodeBlockMap(text: text).restyleRange(comparedTo: old, edit: edit)
        // 从旧末行 `code\n` 的最后一个码元起（碰到这一段就会重新生成，不必从代码块开头整块重套），一直到文末
        XCTAssertEqual(range, NSRange(location: length(open) - 1, length: length(text) - (length(open) - 1)))
    }

    func testExtendingAnUnclosedMathBlockRestylesTheOldLastLine() {
        let open = "$$\nE = mc^2\n"
        let old = CodeBlockMap(text: open)
        let (text, edit) = apply(open, replacing: NSRange(location: length(open), length: 0), with: "a")
        let range = CodeBlockMap(text: text).restyleRange(comparedTo: old, edit: edit)
        XCTAssertEqual(range, NSRange(location: length(open) - 1, length: length(text) - (length(open) - 1)))
    }

    /// 缩进代码块隔着空行接上下一段：中间的空行和旧末行都要重套（空行变成代码块里的一行、旧末行去掉下圆角）。
    func testIndentedBlockGrowingAcrossABlankLineRestylesTheGap() {
        let base = "    a\n\nb\n"
        let old = CodeBlockMap(text: base)
        let at = location(of: "b", in: base)
        let (text, edit) = apply(base, replacing: NSRange(location: at, length: 0), with: "    ")
        let map = CodeBlockMap(text: text)
        XCTAssertEqual(map.ranges, [NSRange(location: 0, length: length(text))])
        let range = map.restyleRange(comparedTo: old, edit: edit)
        // 从旧末行 `    a\n` 的最后一个码元起，盖住中间的空行，一直到文末
        XCTAssertEqual(range, NSRange(location: length("    a\n") - 1, length: length(text) - (length("    a\n") - 1)))
    }

    func testRemovingTheFrontMatterRestylesFromTheTop() {
        let old = CodeBlockMap(text: doc)
        let (text, edit) = apply(doc, replacing: NSRange(location: 0, length: 4), with: "")
        let range = CodeBlockMap(text: text).restyleRange(comparedTo: old, edit: edit)
        XCTAssertEqual(range?.location, 0)
    }

    /// 拼音组字：n → ni → nihao → 你好，四次改动合成一次，等于直接插入「你好」。
    func testMergesAPinyinCompositionIntoOneEdit() {
        let at = location(of: "正文", in: doc)
        var text = doc
        var merged: TextEdit?
        for (range, replacement) in [(NSRange(location: at, length: 0), "n"),
                                     (NSRange(location: at, length: 1), "ni"),
                                     (NSRange(location: at, length: 2), "nihao"),
                                     (NSRange(location: at, length: 5), "你好")] {
            let (next, edit) = apply(text, replacing: range, with: replacement)
            text = next
            merged = merged.map { $0.followed(by: edit) } ?? edit
        }
        XCTAssertEqual(merged, TextEdit(range: NSRange(location: at, length: 2), changeInLength: 2))
        XCTAssertNil(CodeBlockMap(text: text).restyleRange(comparedTo: CodeBlockMap(text: doc), edit: merged!))
    }

    func testMergedEditsCoverBothChanges() {
        let first = TextEdit(range: NSRange(location: 10, length: 3), changeInLength: 3)   // 在 10 处插入 3 个字
        let second = TextEdit(range: NSRange(location: 2, length: 0), changeInLength: -4)  // 再删掉 2..<6
        let merged = first.followed(by: second)
        XCTAssertEqual(merged.changeInLength, -1)
        XCTAssertEqual(merged.range, NSRange(location: 2, length: 7))                     // 覆盖到原来插入的那段（平移到 6..<9）
    }

    func testFindsMultiLineAndSingleLineDollarMathBlocks() {
        let text = """
        正文。

        $$
        \\int_{-\\infty}^{\\infty} e^{-x^2}\\,dx = \\sqrt{\\pi}
        $$

        $$E = mc^2$$

        后文。

        """
        let map = CodeBlockMap(text: text)
        XCTAssertEqual(map.ranges.count, 2)
        XCTAssertTrue(map.isCode(at: location(of: "\\int", in: text)))
        XCTAssertTrue(map.isCode(at: location(of: "E = mc^2", in: text)))
        XCTAssertFalse(map.isCode(at: location(of: "正文", in: text)))
        XCTAssertFalse(map.isCode(at: location(of: "后文", in: text)))
    }

    func testDollarFenceInsideCodeBlockDoesNotCloseCodeBlock() {
        let text = "```\n$$\nlet x = 1\n```\n正文\n"
        let map = CodeBlockMap(text: text)
        XCTAssertEqual(map.ranges.count, 1)
        XCTAssertTrue(map.isCode(at: location(of: "let x = 1", in: text)))
        XCTAssertFalse(map.isCode(at: location(of: "正文", in: text)))
    }

    func testOpeningAndClosingDollarMathBlockRestylesIncrementally() {
        let base = "前文\n\n公式行\n后文\n"
        let old = CodeBlockMap(text: base)
        let at = location(of: "公式行", in: base)
        let (opened, editOpen) = apply(base, replacing: NSRange(location: at, length: 0), with: "$$\n")
        let openMap = CodeBlockMap(text: opened)
        let restyle1 = openMap.restyleRange(comparedTo: old, edit: editOpen)
        XCTAssertEqual(restyle1, NSRange(location: at, length: length(opened) - at))

        let afterFormula = location(of: "后文", in: opened)
        let (closed, editClose) = apply(opened, replacing: NSRange(location: afterFormula, length: 0), with: "$$\n")
        let closeMap = CodeBlockMap(text: closed)
        let restyle2 = closeMap.restyleRange(comparedTo: openMap, edit: editClose)
        XCTAssertEqual(restyle2, NSRange(location: afterFormula, length: length(closed) - afterFormula))
        XCTAssertFalse(closeMap.isCode(at: location(of: "后文", in: closed)))
    }
}

final class LineHeightTests: XCTestCase {
    func testDefaultLineHeightIsOneOfTheChoices() {
        let style = SemanticStyle()
        XCTAssertTrue(SemanticStyle.lineHeightChoices.contains(style.lineHeightMultiple))
        XCTAssertGreaterThanOrEqual(style.lineHeightMultiple, 1.0)
        XCTAssertEqual(SemanticStyle(showsLineNumbers: true).lineHeightMultiple, style.lineHeightMultiple)
        XCTAssertEqual(style.lineHeightMultiple, 1.2)                                  // 已定的默认值
        XCTAssertEqual(SemanticStyle.lineHeightChoices.first, 1.0)                    // 设置项的范围 1.0～1.5
        XCTAssertEqual(SemanticStyle.lineHeightChoices.last, 1.5)
    }

    /// 代码与正文同一字号：段落变成代码或变回正文时不改变行高，下面的内容就不会挪动。
    func testCodeUsesTheBodyFontSize() {
        XCTAssertEqual(SemanticStyle().codeFontScale, 1.0)
        XCTAssertEqual(SemanticStyle(showsLineNumbers: true).codeFontScale, 1.0)
    }
}
