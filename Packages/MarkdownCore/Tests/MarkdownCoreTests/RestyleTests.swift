// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 改字以后哪几段要重套样式：样子变了的一段不能漏（会停在旧样子），没变的不能多（看着的正文会挪）。
/// 改到的那几段不用管，文本视图自己会重新生成（macOS 27.4 上拿 TextKit 2 试过：和改动挨着、碰着的段落都会重新要一遍）。
final class RestyleTests: XCTestCase {
    /// 改一次字，交回改完的正文和要重套的那几段字。
    private func edit(_ text: String, _ range: NSRange, _ replacement: String) -> (text: String, restyled: [String], ranges: [NSRange]) {
        var index = ParagraphIndex(text: text)
        let result = (text as NSString).replacingCharacters(in: range, with: replacement)
        index.update(after: TextEdit(range: NSRange(location: range.location, length: replacement.utf16.count), changeInLength: replacement.utf16.count - range.length), newText: result)
        let ranges = index.takeRestyleRanges()
        XCTAssertEqual(index.takeRestyleRanges(), [], "交出去就清空")
        return (result, ranges.map { (result as NSString).substring(with: $0) }, ranges)
    }

    /// 把 `old` 头一次出现的地方换成 `new`；`old` 写成「甲|乙」时插在竖线那里。
    private func restyled(_ text: String, _ old: String, _ new: String) -> [String] {
        let source = text as NSString, parts = old.components(separatedBy: "|")
        guard parts.count == 2 else { return edit(text, source.range(of: old), new).restyled }
        let around = source.range(of: parts.joined())
        return edit(text, NSRange(location: around.location + parts[0].utf16.count, length: 0), new).restyled
    }

    private let doc = "---\ntitle: 样例\n---\n# 标题\n\n正文第一段。\n\n```swift\nlet a = 1\n```\n\n后文。\n\n更多后文。\n"

    /// 实验 01 的真机缺陷：在代码块前面打字，后面的只是整体平移，不该整篇重新套样式。
    func testTypingChangesNothingElse() {
        for (old, new) in [("正文|第一段", "你好"), ("= 1|", "23"), ("样例", "长文样例"), ("```swift|", "ui"), ("后文。|\n\n更多", "\n"), ("# 标题|", "二")] {
            XCTAssertEqual(restyled(doc, old, new), [], old)
        }
        XCTAssertEqual(restyled("> - 甲\n>   乙\n>\n> 丙", "甲|", "字"), [])
        XCTAssertEqual(restyled("| a | b |\n| - | - |\n| 1 | 2 |\n| 3 | 4 |", "2|", "字"), [])
    }

    /// 敲出围栏：下面的变成代码，上面的不动。敲闭合、删闭合一样，从改动处往下。
    func testFences() {
        XCTAssertEqual(restyled(doc, "|后文。\n\n更多", "```\n"), ["后文。\n\n更多后文。\n"])
        XCTAssertEqual(restyled(doc, "1\n```\n", "1\n"), ["\n后文。\n\n更多后文。\n"])
        XCTAssertEqual(restyled("正文\n\n```\ncode\n后文\n\n更多\n", "|后文", "```\n"), ["后文\n\n更多\n"])
        // 没闭合的往下接着写
        XCTAssertEqual(edit("正文\n\n```\ncode\n", NSRange(location: 13, length: 0), "x").restyled, [])
        // 起止没变，里面的一行从内容变成了围栏
        XCTAssertEqual(restyled("````\ncode\n```", "````", "```"), ["```"])
        XCTAssertEqual(edit("```\n```swift\ncode", NSRange(location: 0, length: 4), "").restyled, ["```swift\n"])
        // 给围栏写上语言名、在它末尾回车、把下一行接上来，再下面的内容没变
        for rest in ["\ncode\n更多\n```\n正文", "\ncode\n更多\n一直到文末"] {
            for (length, new) in [(0, "swift"), (0, "\n"), (0, "\n  a\n  b"), (1, "")] {
                XCTAssertEqual(edit("```" + rest, NSRange(location: 3, length: length), new).restyled, [], new.debugDescription)
            }
        }
    }

    /// 缩进代码隔着空行接上下一段：中间的空行变成代码里的一行。
    func testIndentedCodeGrowsAcrossABlankLine() {
        XCTAssertEqual(restyled("    a\n\nb\n", "|b", "    "), ["\n"])
        XCTAssertEqual(restyled("    a\n    b\n    c\n", "    b", "b"), ["    c\n"], "c 接在 b 后面，成了段落")
    }

    func testFrontMatter() {
        XCTAssertEqual(edit("---\ntitle: hi\n--", NSRange(location: 16, length: 0), "-").restyled, ["---\ntitle: hi\n"])
        XCTAssertEqual(edit("---\ntitle: hi\n---", NSRange(location: 16, length: 1), "").restyled, ["---\ntitle: hi\n"])
        XCTAssertEqual(edit(doc, NSRange(location: 0, length: 4), "").restyled, ["title: 样例\n---\n"])
    }

    /// 写着开头、还没收尾时，下面的正文不动；收了尾，从开头那一行起整块重套，后面的不动。
    func testMathBlockRestylesOnlyOnceItIsClosed() {
        for (opener, closer) in [("$$", "$$"), ("\\[", "\\]"), ("\\begin{align}", "\\end{align}")] {
            XCTAssertEqual(restyled("前文\n\n公式行\n后文\n", "|公式行", opener + "\n"), [], opener)
            XCTAssertEqual(restyled("前文\n\n\(opener)\n公式行\n后文\n", "|后文", closer + "\n"), ["\(opener)\n公式行\n"], opener)
        }
    }

    /// 下划线式标题、跨行强调：拆开、接上时，挨着的几行一起变。
    func testLinesThatDependOnEachOther() {
        XCTAssertEqual(edit("前\n\nTitle\n===", NSRange(location: 9, length: 3), "").restyled, ["Title\n"])
        XCTAssertEqual(restyled("**hello\nworld**", "hello\n|", "\n"), ["**hello\n", "world**"])
        XCTAssertEqual(restyled("甲\n**乙\n丙\n丁\n戊", "丁|", "**"), ["**乙\n丙\n"])
        // 引用里、列表里的也一样
        XCTAssertEqual(restyled("> 甲\n> **乙\n> 丙\n> 丁\n> 戊", "丁|", "**"), ["> **乙\n> 丙\n"])
        // 表头写完，上面那一行才是表格：里面的 `**` 不再和下一格的配上
        XCTAssertEqual(edit("**甲 | 乙**\n|-", NSRange(location: 12, length: 0), "|-").restyled, ["**甲 | 乙**\n"])
    }

    /// 编号列表里最宽的编号变了，编号窄的那些项才跟着挪；接着写、加一项一样宽的或者更窄的，别的都不动。
    func testNumberedListsMoveOnlyWhenTheWidestNumberChanges() {
        func items(_ numbers: ClosedRange<Int>) -> String { numbers.map { "\($0). 甲\n" }.joined() }
        /// 在末尾一个字一个字地打，打到哪儿的时候重套了哪几段。
        func typed(_ new: String, after text: String) -> [String: [String]] {
            var found: [String: [String]] = [:]
            for end in new.indices {
                let before = text + new[..<end], restyled = edit(before, NSRange(location: before.utf16.count, length: 0), String(new[end])).restyled
                if !restyled.isEmpty { found[String(new[...end])] = restyled }
            }
            return found
        }
        // 打到「10.」就是第 10 项了，前面九项让出一位；空格、正文、第 11 项都不再动
        XCTAssertEqual(typed("10. 乙\n11. 丙", after: items(1...9)), ["10.": [items(1...9)]])
        XCTAssertEqual(restyled(items(1...12), "9. 甲|", "字"), [])
        // 删到只剩九项，变回来；到一百项，前面的全动
        XCTAssertEqual(restyled(items(1...10), "10. 甲\n", ""), [items(1...9)])
        XCTAssertEqual(restyled(items(1...11), "11. 甲\n", ""), [])
        XCTAssertEqual(typed("100. 乙", after: items(1...99)), ["100.": [items(1...99)]])
        // 加进来的比别的窄，只挪它自己
        XCTAssertEqual(restyled("正文\n\n10. 甲\n11. 乙\n", "|10. 甲", "9. 丙\n"), [])
        // 这一项里的都跟着：续行、子项、代码、引用。空行和后面的正文不动
        let first = "9. 甲\n   续\n", others = "   - 子\n   ```\n   码\n   ```\n   > 引\n", nine = first + "\n" + others
        XCTAssertEqual(edit(nine + "\n正文\n", NSRange(location: nine.utf16.count, length: 0), "10. 乙\n").restyled, [first, others])
        // 里面的列表多了一位，外面的不动；外面的多了一位，里面的整个跟着
        let inner = "1. 甲\n   1. 一\n   2. 二\n", outer = "2. 乙\n"
        XCTAssertEqual(restyled(inner + outer, "|2. 乙", "   10. 三\n"), ["   1. 一\n   2. 二\n"])
        XCTAssertEqual(edit(inner + outer, NSRange(location: (inner + outer).utf16.count, length: 0), "10. 丙").restyled, [inner + outer])
        // 点换成括号，后面的成了另一个列表，前面的不用再给它留位置
        XCTAssertEqual(restyled("8. 甲\n9. 乙\n10. 丙\n", "10.", "10)"), ["8. 甲\n9. 乙\n"])
    }

    /// 隔得远的各标各的，中间没变的不动；太多了才把后面的并成一截。
    func testFarApartParagraphsAreRestyledSeparately() {
        let quoted = (0..<10).map { "> 第\($0)行\n```\n字\n" }.joined()
        let ranges = edit(quoted + "尾", NSRange(location: 0, length: 0), "```\n").ranges
        XCTAssertGreaterThan(ranges.count, 5)
        XCTAssertTrue(zip(ranges, ranges.dropFirst()).allSatisfy { NSMaxRange($0) < $1.location })
        let many = (0..<500).map { "> 第\($0)行\n```\n字\n" }.joined(), (text, _, merged) = edit(many + "尾", NSRange(location: 0, length: 0), "```\n")
        XCTAssertEqual(merged.count, 64)
        XCTAssertEqual(merged.last.map(NSMaxRange), text.utf16.count)
    }

    /// 拼音组字：n → ni → nihao → 你好，攒着，组完一起交。攒着的时候前面又改了字，位置跟着挪。
    func testRangesAreKeptUntilTakenAndMoveWithTheText() {
        var text = "甲\n\n**乙\n丙\n" as NSString, index = ParagraphIndex(text: text as String)
        func replace(_ range: NSRange, _ new: String) {
            text = text.replacingCharacters(in: range, with: new) as NSString
            index.update(after: TextEdit(range: NSRange(location: range.location, length: new.utf16.count), changeInLength: new.utf16.count - range.length), newText: text as String)
        }
        replace(NSRange(location: text.range(of: "丙").location + 1, length: 0), "**")
        var typed = 0
        for pinyin in ["n", "ni", "nihao", "你好"] {
            replace(NSRange(location: 1, length: typed), pinyin)
            typed = pinyin.utf16.count
        }
        XCTAssertEqual(text, "甲你好\n\n**乙\n丙**\n")
        XCTAssertEqual(index.takeRestyleRanges().map(text.substring(with:)), ["**乙\n"])
    }

    /// 报来的改动和正文对不上，没法比，就全部重套，不能停在旧样子。
    func testMismatchedEditRestylesEverything() {
        var index = ParagraphIndex(text: "甲\n乙")
        index.update(after: TextEdit(range: NSRange(location: 0, length: 1), changeInLength: 1), newText: "甲\n乙丙丁")
        XCTAssertEqual(index.takeRestyleRanges(), [NSRange(location: 0, length: 5)])
        XCTAssertEqual(index.parsedParagraph(text: "甲\n", at: 0), InlineParser.parse("甲\n"))
    }

    // MARK: 随机改

    /// 每一段从哪儿开始、有多长、是什么样。
    private typealias Paragraphs = [Int: (length: Int, parsed: ParsedParagraph)]

    /// 随便改，每改一次：没重套的段落和重新认一遍的一样；重套的每一截，头尾两段都真的变了。
    /// 重放一组：MDMDE_RESTYLE_SEED=种子；改组数：MDMDE_RESTYLE_SEQUENCES=n。
    func testRandomEditsRestyleExactlyWhatChanged() {
        for seed in SequenceRun.seeds("RESTYLE") {
            if let failure = Self.run(seed: seed) { return XCTFail("种子 \(seed) \(failure)") }
        }
    }

    private static let inlinePieces = ["**", "*", "~~", "`", "$", "**粗", "体**", "*斜", "体*", "\\(", "\\)", "[链", "](a.md)", "<strong>", "</strong>", "|", "\u{2029}", "\u{2028}"]

    private static func run(seed: UInt64) -> String? {
        var random = SeededGenerator(seed: seed)
        let palette = RandomMarkdown.palette(using: &random) + (0..<2).map { _ in inlinePieces.randomElement(using: &random)! }
        // 取属性字符串的 `mutableString`，才和文本存储交出来的一样是系统字符串
        let storage = NSMutableAttributedString(string: (0..<Int.random(in: 1...12, using: &random)).map { _ in RandomMarkdown.line(of: palette, using: &random) }.joined())
        var index = ParagraphIndex(text: storage.mutableString as String)
        /// 文本视图手里的样子。改字时它只重新生成碰到的那几段，别的要等我们说
        var shown = Self.paragraphs(of: storage.mutableString, in: &index)
        for step in 0..<20 {
            // 位置和长短都随机，可以从 CRLF、代理对中间切开；一次输入可能连着改几处，最后才重套
            var edits: [TextEdit] = []
            for _ in 0..<[1, 1, 1, 2, 3].randomElement(using: &random)! {
                let start = Int.random(in: 0...storage.length, using: &random), removed = Int.random(in: 0...min(6, storage.length - start), using: &random)
                let inserted = ["", palette.randomElement(using: &random)!, "\n", RandomMarkdown.line(of: palette, using: &random)].randomElement(using: &random)!
                let range = NSRange(location: start, length: removed), touched = Self.regenerated(by: range, in: storage.mutableString)
                storage.replaceCharacters(in: range, with: inserted)
                let edit = TextEdit(range: NSRange(location: start, length: inserted.utf16.count), changeInLength: inserted.utf16.count - removed)
                edits.append(edit)
                index.update(after: edit, newText: storage.mutableString as String)
                // 没碰到的原样挪过去，碰到的重新生成
                let kept = Dictionary(uniqueKeysWithValues: shown.filter { !touched.contains($0.key) }.map { location, paragraph in
                    (location < NSMaxRange(range) ? location : location + edit.changeInLength, paragraph)
                })
                shown = Self.paragraphs(of: storage.mutableString, in: &index)
                for (location, paragraph) in kept where shown[location]?.length == paragraph.length { shown[location] = paragraph }
            }
            let ranges = index.takeRestyleRanges(), before = shown
            var fresh = ParagraphIndex(text: storage.mutableString as String)
            let now = Self.paragraphs(of: storage.mutableString, in: &fresh)
            func failure(_ what: String) -> String {
                "第 \(step) 步以后\(what)\n改动 \(edits)\n重套了 \(ranges)\n全文 \(storage.string.debugDescription)"
            }
            if index.lineIndex != LineIndex(text: storage.string) { return failure("，行号不对 \(index.lineIndex.lineStarts)") }
            for (location, paragraph) in now {
                let range = NSRange(location: location, length: paragraph.length), isRestyled = ranges.contains { NSIntersectionRange($0, range).length > 0 }
                if index.parsedParagraph(text: storage.mutableString.substring(with: range), at: location) != paragraph.parsed { return failure("，索引和重新认的不一样 \(range)") }
                if !isRestyled, shown[location]?.parsed != paragraph.parsed {
                    return failure("，没有重套 \(range)：原来 \(shown[location].map { "\($0.parsed)" } ?? "没有")，现在 \(paragraph.parsed)")
                }
            }
            if edits.count == 1 {
                for range in ranges {
                    let last = now.keys.filter { $0 < NSMaxRange(range) }.max()!
                    for location in [range.location, last] where before[location]?.parsed == now[location]?.parsed { return failure("，没变的也重套了 \(location)") }
                }
            }
            shown = now
        }
        return nil
    }

    /// 改字时文本视图自己会重新生成的那几段（原来的位置）：和换掉的字有重叠的；插在中间的。挨着边的它其实也会重新生成，这里不指望。
    private static func regenerated(by range: NSRange, in text: NSString) -> Set<Int> {
        var found: Set<Int> = [], start = 0
        while start < text.length {
            let paragraph = text.paragraphRange(for: NSRange(location: start, length: 0))
            if paragraph.location < NSMaxRange(range), NSMaxRange(paragraph) > range.location { found.insert(paragraph.location) }
            start = NSMaxRange(paragraph)
        }
        return found
    }

    private static func paragraphs(of text: NSString, in index: inout ParagraphIndex) -> Paragraphs {
        var found: Paragraphs = [:], start = 0
        while start < text.length {
            let range = text.paragraphRange(for: NSRange(location: start, length: 0))
            found[start] = (range.length, index.parsedParagraph(text: text.substring(with: range), at: start))
            start = NSMaxRange(range)
        }
        return found
    }
}
