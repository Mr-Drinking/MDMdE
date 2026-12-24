// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 用例里 `|` 是光标，一对 `|` 之间是选中的字。预期照 VS Code 内置 Markdown 编辑器的规则推（源文件头写着取自哪里）。
final class ListEditingTests: XCTestCase {
    private enum Key { case enter, backspace, tab, shiftTab }

    /// 按下以后的样子。照系统来的写成「系统」，什么都不做的写成「不动」。
    private func press(_ key: Key, _ marked: String) -> String {
        let parts = marked.components(separatedBy: "|"), text = parts.joined() as NSString
        let start = parts[0].utf16.count, length = parts.count > 2 ? parts[1].utf16.count : 0
        let selection = NSRange(location: start, length: length)
        let outcome = switch key {
        case .enter: ListEditing.enter(in: text, caret: start)
        case .backspace: ListEditing.backspace(in: text, caret: start)
        case .tab: ListEditing.indent(in: text, selection: selection)
        case .shiftTab: ListEditing.outdent(in: text, selection: selection)
        }
        switch outcome {
        case .system: return "系统"
        case .nothing: return "不动"
        case .edit(let edit):
            let result = NSMutableString(string: text.replacingCharacters(in: edit.replaceRange, with: edit.replacement))
            if edit.newSelection.length > 0 { result.insert("|", at: NSMaxRange(edit.newSelection)) }
            result.insert("|", at: edit.newSelection.location)
            return result as String
        }
    }

    private func check(_ key: Key, _ cases: [(String, String)], file: StaticString = #filePath, line: UInt = #line) {
        for (before, after) in cases { XCTAssertEqual(press(key, before), after, before, file: file, line: line) }
    }

    func testEnterStartsTheNextItem() {
        check(.enter, [
            ("- 条目|", "- 条目\n- |"),
            ("  * 子项|", "  * 子项\n  * |"),
            ("+ plus|", "+ plus\n+ |"),
            ("3. 第三条|", "3. 第三条\n4. |"),
            ("9) 第九条|", "9) 第九条\n10) |"),
            ("- [x] 已完成|", "- [x] 已完成\n- [ ] |"),
            ("\t- [ ] 缩进的待办|", "\t- [ ] 缩进的待办\n\t- [ ] |"),
            ("> - 引用里的列表|", "> - 引用里的列表\n> - |"),
            ("-   空了三格|", "-   空了三格\n- |"),
            ("- 上\r\n- 下|\r\n", "- 上\r\n- 下\n- |\r\n"),
        ])
    }

    /// 在一项中间按，后面的字进新的一项。
    func testEnterSplitsAnItem() {
        check(.enter, [
            ("- 前半|后半", "- 前半\n- |后半"),
            ("- |整项", "- \n- |整项"),
            ("1. 甲|乙\n2. 丙", "1. 甲\n2. |乙\n2. 丙"),
            ("- [x] 做完的|剩下的", "- [x] 做完的\n- [ ] |剩下的"),
        ])
    }

    /// 光标在标记前面、标记里、复选框里：整项往下挪，不多出一个标记。
    func testEnterBeforeTheMarkerMovesTheItemDown() {
        check(.enter, [
            ("|- 条目", "\n|- 条目"),
            ("-| 条目", "\n-| 条目"),
            ("- 甲\n  |- 乙", "- 甲\n\n  |- 乙"),
            ("> |- 条目", ">\n> |- 条目"),
            ("- [|x] 条目", "\n- [|x] 条目"),
            ("- |[ ] 条目", "\n- |[ ] 条目"),
        ])
    }

    /// 空的一项：先一级一级往外退，退到头了结束列表，上下留出空行。
    func testEnterOnAnEmptyItemStepsOutThenEndsTheList() {
        check(.enter, [
            ("- 甲\n  - 乙\n  - |", "- 甲\n  - 乙\n- |"),
            ("1. 甲\n   - 乙\n   - |", "1. 甲\n   - 乙\n- |"),
            ("- 甲\n    - 乙\n    - |", "- 甲\n    - 乙\n- |"),
            ("- 甲\n\t- 乙\n\t- |", "- 甲\n\t- 乙\n- |"),
            ("- 甲\n- |", "- 甲\n\n|"),
            ("- 甲\n- |\n", "- 甲\n\n|"),
            ("- 甲\n- |\n- 乙", "- 甲\n\n|\n\n- 乙"),
            ("- 甲\n- |\n\n下一段", "- 甲\n\n|\n\n下一段"),
            ("- 甲\n\n- |", "- 甲\n\n|"),
            ("- 甲\r\n- |", "- 甲\n\n|"),
            ("- |", "|"),
            ("- |\n下一段", "|\n\n下一段"),
            ("1. |", "|"),
            ("- 甲\n- [ ] |", "- 甲\n\n|"),
            ("- 甲\n- [ ]|", "- 甲\n\n|"),
            ("> - 甲\n> - |", "> - 甲\n\n|"),
        ])
    }

    /// 标记那一行空着，底下却有缩进进来的内容，不算空。
    func testAnItemWithContentBelowIsNotEmpty() {
        check(.enter, [("- |\n  子段落", "- \n- |\n  子段落"), ("- |\n  - 子项", "- \n- |\n  - 子项")])
    }

    func testEnterInQuotes() {
        check(.enter, [
            ("> 引用|", "> 引用\n> |"),
            ("> 前半|后半", "> 前半\n> |后半"),
            (">> 两层|", ">> 两层\n>> |"),
            ("> 甲\n> |", "> 甲\n\n|"),
            ("> |", "|"),
            ("|> 引用", "系统"),
            ("> * * *|", "> * * *\n> |"),
        ])
    }

    func testEnterLeavesOrdinaryLinesAlone() {
        check(.enter, [
            ("普通段落|", "系统"), ("-不是列表|", "系统"), ("2026.12 不是列表|", "系统"), ("|", "系统"), ("-|", "系统"),
            ("* * *|", "系统"), ("  - -\t- |\r\n", "系统"), ("- 甲\n  甲的下一段|", "系统"), ("**粗体** 开头|", "系统"),
        ])
    }

    func testBackspaceRemovesTheWholeMarker() {
        check(.backspace, [
            ("- |条目", "|条目"),
            ("- |", "|"),
            ("  - |条目", "  |条目"),
            ("12. |条目", "|条目"),
            ("- [ ] |条目", "|条目"),
            ("- |[ ] 条目", "|[ ] 条目"),
            ("> - |条目", "> |条目"),
            ("- 甲\n- |", "- 甲\n|"),
            ("- 条|目", "系统"), ("|- 条目", "系统"), ("-| 条目", "系统"), ("> |引用", "系统"), ("普通|", "系统"),
        ])
    }

    func testTabNestsUnderThePreviousItem() {
        check(.tab, [
            ("- 甲\n- 乙|", "- 甲\n  - 乙|"),
            ("- 甲\n- |", "- 甲\n  - |"),
            ("- 甲\n|- 乙", "- 甲\n  |- 乙"),
            ("- 甲\n- 乙|\n  - 丙\n\n  乙的下一段\n- 丁", "- 甲\n  - 乙|\n    - 丙\n\n    乙的下一段\n- 丁"),
            ("- 甲\n  - 子\n- 乙|", "- 甲\n  - 子\n  - 乙|"),
            ("- 甲\n接着甲写\n- 乙|", "- 甲\n接着甲写\n  - 乙|"),
            ("> - 甲\n> - 乙|", "> - 甲\n>   - 乙|"),
            // 有序列表要缩到上一项的正文底下才算下一级
            ("1. 甲\n2. 乙|", "1. 甲\n   2. 乙|"),
            ("10. 甲\n11. 乙|", "10. 甲\n    11. 乙|"),
            // 用 Tab 字符缩进的照旧
            ("- 甲\n\t- 子\n- 乙|", "- 甲\n\t- 子\n\t- 乙|"),
            ("- 甲\n\t- 子\n\t- 乙|", "- 甲\n\t- 子\n\t\t- 乙|"),
        ])
    }

    /// 每个列表的第一项：顶格的可以缩两格，已经缩进过的不再动。
    func testTabOnTheFirstItem() {
        check(.tab, [
            ("- 甲|", "  - 甲|"),
            ("  - 甲|", "不动"),
            ("- 甲\n  - 乙|", "不动"),
            ("- 甲\n\n一段字\n\n- 乙|", "- 甲\n\n一段字\n\n  - 乙|"),
            ("- 甲\n  * 乙|", "不动"),
        ])
    }

    func testShiftTabStepsOut() {
        check(.shiftTab, [
            ("- 甲\n  - 乙|", "- 甲\n- 乙|"),
            ("- 甲\n  - 乙|\n    - 丙", "- 甲\n- 乙|\n  - 丙"),
            ("1. 甲\n   2. 乙|", "1. 甲\n2. 乙|"),
            ("- 甲\n    - 乙|", "- 甲\n- 乙|"),
            ("- 甲\n\t- 乙|", "- 甲\n- 乙|"),
            ("- 甲\n |  - 乙", "- 甲\n|- 乙"),
            ("- 甲|", "不动"),
            ("普通段落|", "系统"),
        ])
    }

    func testSeveralSelectedLines() {
        check(.tab, [
            ("- 甲\n|- 乙\n- 丙|\n- 丁", "- 甲\n|  - 乙\n  - 丙|\n- 丁"),
            ("- 甲\n- 乙|一二\n- 丙|丁", "- 甲\n  - 乙|一二\n  - 丙|丁"),
            // 选中一行里的几个字，照系统的来
            ("- 甲\n- 乙|一|二", "系统"),
        ])
        check(.shiftTab, [("- 甲\n|  - 乙\n  - 丙|", "- 甲\n|- 乙\n- 丙|")])
    }

    /// 普通段落里 Tab 不归这里管。
    func testTabLeavesOrdinaryLinesAlone() {
        check(.tab, [("普通|段落", "系统"), ("|一行\n两行|", "系统"), ("* * *|", "系统")])
    }
}
