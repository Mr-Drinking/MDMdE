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

    func testRangeContainingALocation() {
        let map = CodeBlockMap(text: doc)
        let inside = location(of: "let a", in: doc)
        XCTAssertEqual(map.range(containing: inside), map.ranges[1])
        XCTAssertEqual(map.range(containing: map.ranges[1].location), map.ranges[1])
        XCTAssertNil(map.range(containing: NSMaxRange(map.ranges[1])))   // 区间是半开的
        XCTAssertNil(map.range(containing: location(of: "后文", in: doc)))
    }

    /// 代码块里哪几截是标记（变灰），其余是内容：围栏、YAML 头的 `---` 是一整行，公式只有 `$$`、`\[`；没闭合的末行、缩进代码块、`\begin{…}` 都是内容。
    func testMarkersInsideCodeBlocks() {
        /// 逐行列出是标记的那几截，不在代码块里的是 nil
        func markers(_ text: String) -> [[String]?] {
            var index = ParagraphIndex(text: text), found: [[String]?] = [], start = 0
            while start < length(text) {
                let range = (text as NSString).paragraphRange(for: NSRange(location: start, length: 0))
                let line = (text as NSString).substring(with: range)
                if case .codeBlock(let ranges) = index.parsedParagraph(text: line, at: start).blockKind {
                    found.append(ranges.map { (line as NSString).substring(with: $0) })
                } else {
                    found.append(nil)
                }
                start = NSMaxRange(range)
            }
            return found
        }
        let samples: [(String, [[String]?])] = [
            ("---\nt: 1\n---\n正文", [["---\n"], [], ["---\n"], nil]),
            ("前\n```swift\nlet a\n```\n正文", [nil, ["```swift\n"], [], ["```\n"], nil]),
            ("  ~~~\n~~\n~~~~", [["  ~~~\n"], [], ["~~~~"]]),
            ("```\na\n``", [["```\n"], [], []]),
            ("```", [["```"]]),
            ("    a\n\n    b\n", [[], [], []]),
            ("$$\nx\n$$\n正文", [["$$"], [], ["$$"], nil]),
            ("  $$ x $$ \n", [["$$", "$$"]]),
            ("$$ a\nb $$ \n", [["$$"], ["$$"]]),
            ("\\[\nx\n\\]\n正文", [["\\["], [], ["\\]"], nil]), (" \\[ x \\] ", [["\\[", "\\]"]]),
            ("\\begin{align}\nx\n\\end{align}\n正文", [[], [], [], nil]),
            // 没有收尾的、收尾后面还有字的不是独占几行的公式，和预览一样
            ("$$\nx", [nil, nil]), ("\\[\nx", [nil, nil]), ("\\begin{align}\nx", [nil, nil]), ("$$x$$ 后\n正文\n甲 $$", [nil, nil, nil]),
        ]
        for (text, expected) in samples { XCTAssertEqual(markers(text), expected, text.debugDescription) }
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

    /// 文末未闭合的代码块往下接着写，上面的内容没变，只重套新写的。
    func testExtendingAnUnclosedBlockRestylesOnlyWhatIsNew() {
        let open = "正文\n\n```\ncode\n"
        let old = CodeBlockMap(text: open)
        let (text, edit) = apply(open, replacing: NSRange(location: length(open), length: 0), with: "x")
        let range = CodeBlockMap(text: text).restyleRange(comparedTo: old, edit: edit)
        XCTAssertEqual(range, NSRange(location: length(open), length: 1))
    }

    /// 代码块占的那一段没变，里面的一行却从内容变成了围栏，也要重套：开头少一个反引号，文末那一行就算闭合了；删掉开头那一行，下一行接着当开头。
    func testLinesThatBecomeFencesAreRestyled() throws {
        for (open, removed, changed) in [("````\ncode\n```", NSRange(location: 3, length: 1), "\n```"), ("```\n```swift\ncode", NSRange(location: 0, length: 4), "```swift")] {
            let (text, edit) = apply(open, replacing: removed, with: "")
            let range = try XCTUnwrap(CodeBlockMap(text: text).restyleRange(comparedTo: CodeBlockMap(text: open), edit: edit), open.debugDescription)
            XCTAssertTrue(NSIntersectionRange(range, NSRange(location: location(of: changed, in: text), length: length(changed))).length > 1, open.debugDescription)
        }
    }

    /// 给围栏写上语言名、在它末尾回车、把下一行接上来，再下面的内容没变，不重套。没闭合的也一样，不然长文里从这里到文末都要重来一遍。
    func testEditingTheOpeningFenceLeavesTheRestAlone() {
        for rest in ["\ncode\n更多\n```\n正文", "\ncode\n更多\n一直到文末"] {
            for (removed, inserted, changed) in [(0, "swift", "```swift\n"), (0, "\n", "```\n\n"), (0, "\n  a\n  b", "```\n  a\n  b\n"), (1, "", "```code\n")] {
                let (text, edit) = apply("```" + rest, replacing: NSRange(location: 3, length: removed), with: inserted)
                let range = CodeBlockMap(text: text).restyleRange(comparedTo: CodeBlockMap(text: "```" + rest), edit: edit) ?? NSRange(location: 0, length: 0)
                XCTAssertTrue(text.hasPrefix(changed))
                XCTAssertLessThanOrEqual(NSMaxRange(range), length(changed), text.debugDescription)
            }
        }
    }

    /// 缩进代码块隔着空行接上下一段：中间的空行变成代码块里的一行，也要重套。
    func testIndentedBlockGrowingAcrossABlankLineRestylesTheGap() {
        let base = "    a\n\nb\n"
        let old = CodeBlockMap(text: base)
        let at = location(of: "b", in: base)
        let (text, edit) = apply(base, replacing: NSRange(location: at, length: 0), with: "    ")
        let map = CodeBlockMap(text: text)
        XCTAssertEqual(map.ranges, [NSRange(location: 0, length: length(text))])
        let range = map.restyleRange(comparedTo: old, edit: edit)
        XCTAssertEqual(range, NSRange(location: length("    a\n"), length: length(text) - length("    a\n")))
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

    /// 写着开头、还没收尾时，下面的正文不动；收了尾，从开头那一行起整块重套，后面的不动。
    func testMathBlockRestylesOnlyOnceItIsClosed() {
        for (opener, closer) in [("$$", "$$"), ("\\[", "\\]"), ("\\begin{align}", "\\end{align}")] {
            let base = "前文\n\n公式行\n后文\n", old = CodeBlockMap(text: base), at = location(of: "公式行", in: base)
            let (opened, editOpen) = apply(base, replacing: NSRange(location: at, length: 0), with: opener + "\n")
            let openMap = CodeBlockMap(text: opened)
            XCTAssertNil(openMap.restyleRange(comparedTo: old, edit: editOpen), opener)
            XCTAssertEqual(openMap.entries, [], opener)

            let afterFormula = location(of: "后文", in: opened)
            let (closed, editClose) = apply(opened, replacing: NSRange(location: afterFormula, length: 0), with: closer + "\n")
            let closeMap = CodeBlockMap(text: closed), end = afterFormula + length(closer) + 1
            XCTAssertEqual(closeMap.restyleRange(comparedTo: openMap, edit: editClose), NSRange(location: at, length: end - at), opener)
            XCTAssertEqual(closeMap.ranges, [NSRange(location: at, length: end - at)], opener)
        }
    }

    /// 许多个不收尾的、收尾后面有字的，不用每个都从头找到底。
    func testManyUnclosedFormulasAreNotSlow() {
        for text in [String(repeating: "\\[a\n", count: 20_000), String(repeating: "\\[a\n", count: 20_000) + "\\] 后", String(repeating: "$$a\n", count: 20_000),
                     MathRules.bareEnvironments.map { "\\begin{\($0)}\n" }.joined() + String(repeating: "\\begin{align}\n", count: 20_000)] {
            let start = ContinuousClock.now
            XCTAssertEqual(CodeBlockMap(text: text).entries, [])
            XCTAssertLessThan(start.duration(to: .now), .seconds(2), text.prefix(12).debugDescription)
        }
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
}
