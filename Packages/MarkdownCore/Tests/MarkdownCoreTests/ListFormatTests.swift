// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 「统一格式」：整篇的列表改成一种写法，显示出来和原来一样。
final class ListFormatTests: XCTestCase {
    private func check(_ style: ListFormat, _ cases: [(before: String, after: String?)], line: UInt = #line) {
        for (before, after) in cases {
            XCTAssertEqual(style.unified(before), after, before.debugDescription, line: line)
            // 改过一遍的不再改
            if let after { XCTAssertNil(style.unified(after), "再来一遍，\(after.debugDescription)", line: line) }
        }
    }

    func testBullets() {
        check(ListFormat(bullet: .dash), [
            ("* 甲\n* 乙", "- 甲\n- 乙"), ("+ 甲\n  * 乙\n", "- 甲\n  - 乙\n"), ("* [ ] 待办\n* [x] 做完", "- [ ] 待办\n- [x] 做完"), ("> * 甲\n> * 乙", "> - 甲\n> - 乙"),
            ("1. 甲\n   * 乙", "1. 甲\n   - 乙"), ("* 甲\r\n* 乙\r\n", "- 甲\r\n- 乙\r\n"), ("* * 甲", "- - 甲"),
            // 本来就是的、不是列表的
            ("- 甲\n- 乙", nil), ("正文 * 不是", nil), ("*强调* 开头", nil), ("* * *", nil), ("```\n* 代码\n```", nil), ("---\n键:\n  * 值\n---\n", nil), ("    * 代码", nil), ("", nil),
        ])
        check(ListFormat(bullet: .plus), [("- 甲\n- 乙", "+ 甲\n+ 乙")])
        // 紧挨着的两个列表，改成一样的就并成一个了
        check(ListFormat(bullet: .dash), [("* 甲\n+ 乙", "- 甲\n* 乙"), ("+ 甲\n\n* 乙\n- 丙", "- 甲\n\n* 乙\n- 丙"), ("* 甲\n\n正文\n\n+ 乙", "- 甲\n\n正文\n\n- 乙")])
        check(ListFormat(bullet: .asterisk), [("- 甲\n+ 乙", "* 甲\n- 乙")])
        // 改了会变成分隔线的不改，别的照改
        check(ListFormat(bullet: .asterisk), [("- * *\n\n正文\n\n- 甲", "- * *\n\n正文\n\n* 甲")])
    }

    func testIndentation() {
        let nested = "- 甲\n    - 乙\n        - 丙\n    - 丁\n- 戊"
        check(ListFormat(indentation: .content), [
            (nested, "- 甲\n  - 乙\n    - 丙\n  - 丁\n- 戊"), ("- 甲\n\t- 乙\n\t\t- 丙", "- 甲\n  - 乙\n    - 丙"), ("1. 甲\n    - 乙\n10. 丙\n     - 丁", "1. 甲\n   - 乙\n10. 丙\n    - 丁"),
            ("> - 甲\n>     - 乙", "> - 甲\n>   - 乙"), ("- 甲\n   - 乙\n     - 丙", "- 甲\n  - 乙\n    - 丙"),
            // 同级的参差不齐
            ("- 甲\n - 乙\n   - 丙", "- 甲\n- 乙\n  - 丙"),
            ("- 甲\n  - 乙", nil), ("1. 甲\n2. 乙", nil),
        ])
        check(ListFormat(indentation: .fourSpaces), [
            ("- 甲\n  - 乙\n    - 丙\n  - 丁\n- 戊", nested), ("- 甲\n\t- 乙", "- 甲\n    - 乙"), ("1. 甲\n   - 乙", "1. 甲\n    - 乙"),
            // 标记太宽，四格够不到正文底下
            ("100. 甲\n     - 乙", nil), ("-    甲\n     - 乙", nil),
        ])
        check(ListFormat(indentation: .tab), [
            ("- 甲\n  - 乙\n    - 丙", "- 甲\n\t- 乙\n\t\t- 丙"), (nested, "- 甲\n\t- 乙\n\t\t- 丙\n\t- 丁\n- 戊"), ("100. 甲\n     - 乙", "100. 甲\n\t\t- 乙"),
            // 引用里用空格
            ("> - 甲\n>   - 乙", "> - 甲\n>     - 乙"),
        ])
    }

    /// 一项里的段落、代码、引用、表格跟着挪，代码里的空白一格不差；折下来的几行和标记后面的字对齐。
    func testContentMovesWithItsItem() {
        check(ListFormat(indentation: .content), [
            ("- 甲\n\n    第二段\n    - 乙\n\n        乙的第二段", "- 甲\n\n  第二段\n  - 乙\n\n    乙的第二段"),
            ("- 甲\n    ```swift\n    if a {\n        b\n\n      }\n    ```\n    - 乙", "- 甲\n  ```swift\n  if a {\n      b\n\n    }\n  ```\n  - 乙"),
            ("- 甲\n    - 乙\n\n          代码\n            多两格", "- 甲\n  - 乙\n\n        代码\n          多两格"),
            ("- 甲\n    > 引用\n    > - 乙\n    >     - 丙", "- 甲\n  > 引用\n  > - 乙\n  >   - 丙"), ("- 甲\n    折下来的\n顶格的", "- 甲\n  折下来的\n顶格的"),
            ("- 甲\n\n    | a | b |\n    | - | - |\n    | 1 | 2 |", "- 甲\n\n  | a | b |\n  | - | - |\n  | 1 | 2 |"),
            ("- 甲\n    - 乙\n      折下来的", "- 甲\n  - 乙\n    折下来的"), ("- 甲\n\t- 乙\n\n\t\t```\n\t\t\t三个Tab\n\t\t```", "- 甲\n  - 乙\n\n    ```\n    \t三个Tab\n    ```"),
        ])
        check(ListFormat(indentation: .fourSpaces), [
            ("- 甲\n  折下来的\n\n  第二段\n  - 乙", "- 甲\n  折下来的\n\n    第二段\n    - 乙"), ("- 甲\n\n      代码\n  - 乙", "- 甲\n\n      代码\n    - 乙"),
        ])
        check(ListFormat(indentation: .tab), [("- 甲\n  折下来的\n\n  第二段\n  - 乙\n    折下来的", "- 甲\n  折下来的\n\n\t第二段\n\t- 乙\n\t  折下来的")])
    }

    /// 编号靠右对齐的，参差照旧。
    func testRaggedNumbersStayRagged() {
        check(ListFormat(indentation: .fourSpaces), [(" 9. 甲\n10. 乙\n    - 丙", nil), ("- 甲\n\n   9. 乙\n  10. 丙", "- 甲\n\n     9. 乙\n    10. 丙")])
    }

    // MARK: 随机

    /// 改完以后光标、看着的那一行还跟着原来的字。
    func testTheCaretStaysWithItsWords() {
        for seed in 1...300 as ClosedRange<UInt64> {
            var random = SeededGenerator(seed: seed)
            let text = Self.lists(using: &random), format = ListFormat(bullet: .allCases.randomElement(using: &random)!, indentation: .allCases.randomElement(using: &random)!)
            guard let after = format.unified(text) else { continue }
            let follower = PlaceFollower(from: text, to: after), old = LineIndex(text: text), new = LineIndex(text: after)
            let before = text as NSString, now = after as NSString
            for offset in 0..<before.length where before.character(at: offset) > 0x7F {
                let moved = follower.offset(offset)
                XCTAssertEqual(now.character(at: moved), before.character(at: offset), "种子 \(seed)，第\(offset)个字")
                XCTAssertEqual(new.zeroBasedLine(atUTF16Offset: moved), old.zeroBasedLine(atUTF16Offset: offset), "种子 \(seed)，第\(offset)个字")
            }
        }
    }

    #if canImport(JavaScriptCore)
    /// 随机的文稿改成随机的写法，拿预览的解析器渲染：改前改后一个字节不差，再改一遍不动。
    /// 重放一篇：MDMDE_LIST_FORMAT_SEED=种子；改篇数：MDMDE_LIST_FORMAT_SEQUENCES=n。
    func testRandomDocumentsLookTheSame() throws {
        var tries: [(seed: UInt64, before: String, after: String, style: ListFormat)] = [], kept = 0, lists = 0
        for seed in SequenceRun.seeds("LIST_FORMAT") {
            var random = SeededGenerator(seed: seed)
            let text = seed % 4 == 0 ? RandomMarkdown.document(using: &random) : Self.lists(using: &random)
            let style = ListFormat(bullet: .allCases.randomElement(using: &random)!, indentation: .allCases.randomElement(using: &random)!)
            let units = text.utf16Units, changes = ListLayout(BlockDocument(units: units), units: units).changes(to: style)
            if !changes.isEmpty { lists += 1 }
            guard let after = style.unified(text) else { kept += changes.isEmpty ? 0 : 1; continue }
            XCTAssertEqual(after.split(separator: "\n", omittingEmptySubsequences: false).count, text.split(separator: "\n", omittingEmptySubsequences: false).count, "种子 \(seed)")
            if let again = style.unified(after) { XCTFail("种子 \(seed) 再改一遍又变了 \(style)\n  \(text.debugDescription)\n  \(after.debugDescription)\n  \(again.debugDescription)") }
            tries.append((seed, text, after, style))
        }
        let shown: [[String]] = try PreviewParser.run("(pairs) => JSON.stringify(pairs.map((pair) => pair.map((text) => MDLinks.md.render(text))))", tries.map { [$0.before, $0.after] })
        let wrong = zip(tries, shown).filter { $1[0] != $1[1] }.map { "种子 \($0.0.seed) \($0.0.style.bullet.rawValue) \($0.0.style.indentation)\n  \($0.0.before.debugDescription)\n  \($0.0.after.debugDescription)" }
        XCTAssertEqual(wrong.count, 0, "\(tries.count)篇里有\(wrong.count)篇显示得不一样：\n" + wrong.sorted { $0.count < $1.count }.prefix(6).joined(separator: "\n"))
        // 绝大多数要真的改了，不能靠退回去通过
        XCTAssertGreaterThan(tries.count * 4, SequenceRun.seeds("LIST_FORMAT").count, "改了的太少")
        XCTAssertLessThan(kept * 20, max(lists, 20), "\(lists)篇里有\(kept)篇退回去了")
    }

    /// 一行一行随机拼的列表：缩进、标记、里面的东西都乱着来，解析成什么由解析器定。
    private static func lists(using random: inout SeededGenerator) -> String {
        let marks = ["- ", "- ", "* ", "+ ", "1. ", "2. ", "10. ", "1) ", "-   ", "-\t", "- [ ] ", "* [x] ", "- - ", "-"]
        let bodies = ["甲", "乙", "**粗**", "a", "", "```", "```", "~~~", "> 引用", "> - 丙", "| a | b |", "| - | - |", "<div>", "<!-- 注", "-->", "# 题", "$$", "---", "===", "* * *", "[a]: b", "\t丁", "  戊"]
        let unit = ["  ", "  ", "   ", "    ", "    ", "\t"].randomElement(using: &random)!
        var depth = 0
        return (0..<Int.random(in: 2...14, using: &random)).map { _ in
            depth = max(0, min(4, depth + Int.random(in: -2...1, using: &random)))
            let odd = Int.random(in: 0..<6, using: &random) == 0 ? [" ", "  ", "   ", "\t", "      "].randomElement(using: &random)! : ""
            let quote = Int.random(in: 0..<12, using: &random) == 0 ? ["> ", ">", ">\t"].randomElement(using: &random)! : ""
            let mark = Int.random(in: 0..<5, using: &random) < 3 ? marks.randomElement(using: &random)! : ""
            return quote + String(repeating: unit, count: depth) + odd + mark + bodies.randomElement(using: &random)!
        }.joined(separator: ["\n", "\n", "\n", "\r\n"].randomElement(using: &random)!)
    }
    #endif
}
