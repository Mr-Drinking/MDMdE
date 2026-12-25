// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
import Foundation
@testable import MarkdownCore

// MARK: - 代码块区间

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

    /// 引用、列表里的代码和公式也算，缩进多少都行。`quoteDepth` 是在几层引用里；和列表标记写在同一行的，从围栏那里起。
    func testCodeInsideQuotesAndLists() {
        let text = """
        > ```sh
        > ls -l
        > ```
        > 引用里的正文
        > > $$
        > > x
        > > $$

        1. ```sh
           npm i
           ```
        - 甲
            - 乙

              ```
              # 不是标题
              ```

        后文
        """
        let map = CodeBlockMap(text: text), ns = text as NSString
        XCTAssertEqual(map.entries.map(\.kind), [.fencedCode, .mathBlock, .fencedCode, .fencedCode])
        XCTAssertEqual(map.entries.map(\.quoteDepth), [1, 2, 0, 0])
        XCTAssertEqual(map.ranges.map { ns.substring(with: $0) }, [
            "```sh\n> ls -l\n> ```\n", "$$\n> > x\n> > $$\n", "```sh\n   npm i\n   ```\n", "      ```\n      # 不是标题\n      ```\n",
        ])
        for word in ["引用里", "甲", "乙", "后文"] { XCTAssertFalse(map.isCode(at: location(of: word, in: text)), word) }
        XCTAssertFalse(map.isCode(at: location(of: "1. ```", in: text)))
    }

    /// 插入点停在哪儿算在代码里。文末换了行以后，只有没闭合的围栏还接着是代码；引用里没闭合的，换一行就出来了。
    func testCaretInsideCode() {
        // 「|」是插入点
        for (marked, quotes) in [
            ("```\na|\n```", 0), ("```\na\n```|", 0), ("```\na\n```\n|", nil), ("```\na\n|", 0), ("```|", 0), ("前\n|```\na\n```", 0), ("前|\n```\na\n```", nil),
            ("1. ```sh|", 0), ("1.| ```sh", nil), ("> ```\n> a|", 1), ("> ```\n> a\n|", nil), ("> > ```sh|\n", 2), ("    a|", 0), ("    a\n|", nil), ("|", nil), ("字|", nil),
        ] as [(String, Int?)] {
            let caret = location(of: "|", in: marked), text = marked.replacingOccurrences(of: "|", with: "")
            XCTAssertEqual(CodeBlockMap(text: text).entry(atCaret: caret, in: text as NSString)?.quoteDepth, quotes, marked.debugDescription)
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
