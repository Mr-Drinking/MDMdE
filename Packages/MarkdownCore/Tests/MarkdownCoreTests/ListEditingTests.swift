// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 用例里 `|` 是光标，一对 `|` 之间是选中的字。预期照 VS Code 内置 Markdown 编辑器的规则推（源文件头写着取自哪里）。
final class ListEditingTests: XCTestCase {
    private enum Key { case enter, backspace, tab, shiftTab }

    private func unmark(_ marked: String) -> (text: NSString, selection: NSRange) {
        let parts = marked.components(separatedBy: "|")
        return (parts.joined() as NSString, NSRange(location: parts[0].utf16.count, length: parts.count > 2 ? parts[1].utf16.count : 0))
    }

    private func result(of edit: FormatEdit, in text: NSString) -> String {
        let result = NSMutableString(string: text.replacingCharacters(in: edit.replaceRange, with: edit.replacement))
        if edit.newSelection.length > 0 { result.insert("|", at: NSMaxRange(edit.newSelection)) }
        result.insert("|", at: edit.newSelection.location)
        return result as String
    }

    /// 按下以后的样子。照系统来的写成「系统」，什么都不做的写成「不动」。
    private func press(_ key: Key, _ marked: String) -> String {
        let (text, selection) = unmark(marked), start = selection.location
        let outcome = switch key {
        // 光标在不在代码里，和编辑器一样问同一份结果
        case .enter: ListEditing.enter(in: text, caret: start, codeQuoteDepth: CodeBlockMap(text: text as String).entry(atCaret: start, in: text)?.quoteDepth)
        case .backspace: ListEditing.backspace(in: text, caret: start)
        case .tab: ListEditing.indent(in: text, selection: selection)
        case .shiftTab: ListEditing.outdent(in: text, selection: selection)
        }
        switch outcome {
        case .system: return "系统"
        case .nothing: return "不动"
        case .edit(let edit): return result(of: edit, in: text)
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
            ("- 上\n\t- [ ] 缩进的待办|", "- 上\n\t- [ ] 缩进的待办\n\t- [ ] |"),
            ("> - 引用里的列表|", "> - 引用里的列表\n> - |"),
            ("-   空了三格|", "-   空了三格\n- |"),
            ("- 上\r\n- 下|\r\n", "- 上\r\n- 下\n- |\r\n"),
        ])
    }

    /// 代码里的 `- `、`1. ` 不是列表；代码在引用里时，只把引用接下去，几层就接几层，空着的那一行也接。
    func testEnterInsideCode() {
        check(.enter, [
            ("```yaml\n- 名字|\n```", "系统"),
            ("- 甲\n\n  ```yaml\n  - 名字|\n  ```", "系统"),
            ("1. ```sh|", "系统"),
            ("> ```yaml|", "> ```yaml\n> |"),
            ("> ```yaml\n> - 名字|\n> ```", "> ```yaml\n> - 名字\n> |\n> ```"),
            ("> ```yaml\n> |\n> ```", "> ```yaml\n> \n> |\n> ```"),
            ("> > ```\n> > > 字|", "> > ```\n> > > 字\n> > |"),
            ("> $$\n> - x|\n> $$", "> $$\n> - x\n> |\n> $$"),
            // 出了代码照旧
            ("> ```\n> 字\n> ```\n> - 甲|", "> ```\n> 字\n> ```\n> - 甲\n> - |"),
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
        check(.enter, [
            ("- |\n  子段落", "- \n- |\n  子段落"), ("- |\n  - 子项", "- \n- |\n  - 子项"), ("- |\n  > 引用", "- \n- |\n  > 引用"),
        ])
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
            // 编号底下接项目符号也一样，少一格都进不去；已经缩了两格的补足
            ("1. 甲\n- 乙|", "1. 甲\n   - 乙|"),
            ("1. 甲\n  - 乙|", "1. 甲\n   - 乙|"),
            ("1. 甲\n   - 子\n- 乙|", "1. 甲\n   - 子\n   - 乙|"),
            // 用 Tab 字符缩进的照旧
            ("- 甲\n\t- 子\n- 乙|", "- 甲\n\t- 子\n\t- 乙|"),
            ("- 甲\n\t- 子\n\t- 乙|", "- 甲\n\t- 子\n\t\t- 乙|"),
        ])
    }

    /// 一项里面带着引用、代码块：都是它的内容，跟着一起进、一起退，中间不断开。
    func testQuotesInsideAnItemMoveWithIt() {
        check(.tab, [
            ("- 甲\n- 乙|\n  > 摘录\n  - 补充\n- 丙", "- 甲\n  - 乙|\n    > 摘录\n    - 补充\n- 丙"),
            ("- 甲\n- 乙|\n  ```\n  > npm install\n  ```\n- 丙", "- 甲\n  - 乙|\n    ```\n    > npm install\n    ```\n- 丙"),
            ("- 甲\n|- 乙\n  > 摘录|", "- 甲\n|  - 乙\n    > 摘录|"),
            ("> - 甲\n> - 乙|\n>   > 两层\n\n外面", "> - 甲\n>   - 乙|\n>     > 两层\n\n外面"),
            // 隔着上一项里的引用，也认得出缩到哪儿
            ("1. 甲\n   > 摘录\n2. 乙|", "1. 甲\n   > 摘录\n   2. 乙|"),
            // 顶格的引用不是上一项的，列表到那里就断了
            ("1. 甲\n> 引用\n- 乙|", "1. 甲\n> 引用\n  - 乙|"),
        ])
        check(.shiftTab, [
            ("1. 甲\n   > 摘录\n   - 乙|\n     > 两层", "1. 甲\n   > 摘录\n- 乙|\n  > 两层"),
        ])
    }

    /// 回车刚开出来、还没写字的一项，底下缩进着的是上一项的：缩进时只动它自己，正好和它们同级。写了字的照旧带着子项走。
    func testTabOnAnUnwrittenItemLeavesTheLinesBelowAlone() {
        for (below, indent) in [("    - 子", "    "), ("  - 子", "  "), ("\t- 子", "\t"), ("   - 子", "   "), ("    - [x] 子", "    ")] {
            let opened = "- 父\n- |\n\(below)"
            check(.enter, [("- 父|\n\(below)", opened)])
            check(.tab, [(opened, "- 父\n\(indent)- |\n\(below)")])
            tapBullet(opened, ["- 父\n\(indent)- |\n\(below)"])
        }
        check(.tab, [
            ("1. 父\n2. |\n   - 子", "1. 父\n   2. |\n   - 子"), ("- [ ] 父\n- [ ] |\n    - [ ] 子", "- [ ] 父\n    - [ ] |\n    - [ ] 子"),
            ("> - 父\n> - |\n>   - 子", "> - 父\n>   - |\n>   - 子"), ("- 父\n- 新|\n    - 子", "- 父\n    - 新|\n        - 子"),
        ])
    }

    /// 缩进多少照这个列表里已有的，用不用 Tab 字符也是。编号底下照着缩还不够的，缩到正文底下。
    func testTabFollowsTheIndentationAlreadyInUse() {
        check(.tab, [
            ("- 甲\n    - 子\n- 乙|", "- 甲\n    - 子\n    - 乙|"), ("- 甲\n    - 子\n    - 乙|", "- 甲\n    - 子\n        - 乙|"),
            ("- 甲\n- 乙|\n- 丙\n    - 子", "- 甲\n    - 乙|\n- 丙\n    - 子"), ("- 甲\n    - 子\n\n正文\n\n- 乙\n- 丙|", "- 甲\n    - 子\n\n正文\n\n- 乙\n    - 丙|"),
            ("1. 甲\n   - 子\n\n正文\n\n- 乙\n- 丙|", "1. 甲\n   - 子\n\n正文\n\n- 乙\n  - 丙|"), ("- 甲\n    - 子\n\n正文\n\n100. 乙\n101. 丙|", "- 甲\n    - 子\n\n正文\n\n100. 乙\n     101. 丙|"),
        ])
    }

    /// 接在一段字下面、还没写字的列表项，编辑区照列表项显示，上面那一段不变成标题：照标准（GitHub、预览）`- ` 是标题的下划线，`* `、`1. ` 只是字。
    /// 光写一个标记、还没打空格的是字；两个以上的 `-` 是真的下划线。预期照 VS Code 的 Markdown 编辑器的说明（README，editing presentation）。
    func testAnUnwrittenItemLooksLikeAnItem() {
        func looks(_ text: String) -> [String] {
            var index = ParagraphIndex(text: text), start = 0
            return text.components(separatedBy: "\n").map { line in
                let length = line.utf16.count + (start + line.utf16.count < text.utf16.count ? 1 : 0)
                defer { start += length }
                switch index.parsedParagraph(text: (text as NSString).substring(with: NSRange(location: start, length: length)), at: start).blockKind {
                case .paragraph: return "字"
                case .listItem: return "项"
                case .blockquote: return "引"
                case .heading(let level, _, _): return "题\(level)"
                case .setextUnderline: return "线"
                case .codeBlock: return "码"
                case .thematicBreak: return "隔"
                }
            }
        }
        for (text, expected) in [
            ("- 父\n  - ", "项项"), ("- 父\n    - \n    - 子", "项项项"), ("- 父\n  - \n      - 子", "项项项"), ("1. 父\n   - ", "项项"), ("- 父\n  * ", "项项"),
            ("一段\n- ", "字项"), ("一段\n* ", "字项"), ("一段\n+\t", "字项"), ("一段\n1. ", "字项"), ("> 一段\n> - ", "引项"), ("一段\n- \n\n下一段", "字项字字"),
            ("一段\n-", "字字"), ("一段\n*", "字字"), ("一段\n2. ", "字字"), ("一段\n--", "题2线"), ("一段\n---", "题2线"), ("一段\n=", "题1线"), ("一段\n- 字", "字项"),
        ] { XCTAssertEqual(looks(text).joined(), expected, text.debugDescription) }
        // 预览、大纲照标准
        XCTAssertEqual(OutlineScanner.headings(in: "一段\n- ").map(\.title), ["一段"])
        // 点格式栏时拿同一种口径比，文稿里有这样的一项也照样加粗
        let (text, selection) = FormatBar.read("一段\n- \n\n«重点»")
        XCTAssertEqual(FormatBar.press(.strong, on: text, selecting: selection)?.text, "一段\n- \n\n**重点**")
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

    // MARK: 格式栏的「项目符号列表」

    /// 连着点几下，每一下以后的样子。
    private func tapBullet(_ marked: String, _ expected: [String], file: StaticString = #filePath, line: UInt = #line) {
        var current = marked
        for (index, after) in expected.enumerated() {
            let (text, selection) = unmark(current)
            current = ListEditing.cycleBullet(in: text, selection: selection).map { result(of: $0, in: text) } ?? "不动"
            XCTAssertEqual(current, after, "\(marked)，第\(index + 1)下", file: file, line: line)
        }
    }

    /// 正文 → 一级 → 二级 → 正文，三下回到原样，光标一直跟着字。
    func testBulletButtonGoesTwoLevelsDeepThenBackToText() {
        tapBullet("买牛|奶", ["- 买牛|奶", "  - 买牛|奶", "买牛|奶"])
        tapBullet("|", ["- |", "  - |", "|"])
        tapBullet("- 甲\n乙|", ["- 甲\n- 乙|", "- 甲\n  - 乙|", "- 甲\n乙|"])
        tapBullet("上一段\r\n买|牛奶\r\n下一段", ["上一段\r\n- 买|牛奶\r\n下一段", "上一段\r\n  - 买|牛奶\r\n下一段", "上一段\r\n买|牛奶\r\n下一段"])
        tapBullet("买|牛|奶", ["- 买|牛|奶", "  - 买|牛|奶", "买|牛|奶"])
        tapBullet("> - 引|用", [">   - 引|用", "> 引|用"])
    }

    /// 缩到上一项的正文底下，和 Tab 一样；用 Tab 字符缩进的照旧用 Tab 字符。`*`、`+` 也是项目符号。
    func testBulletButtonIndentsLikeTab() {
        tapBullet("-   空了三格\n-   乙|", ["-   空了三格\n    -   乙|", "-   空了三格\n乙|"])
        tapBullet("* 甲\n\t* 子\n* 乙|", ["* 甲\n\t* 子\n\t* 乙|", "* 甲\n\t* 子\n乙|"])
        tapBullet("+ 甲|", ["  + 甲|", "甲|"])
    }

    /// 编号底下要缩三格、四格才算下一级，少了还是顶层的圆点，编号也断成两截。
    func testBulletButtonNestsUnderNumbers() {
        tapBullet("1. 甲\n乙|", ["1. 甲\n- 乙|", "1. 甲\n   - 乙|", "1. 甲\n乙|"])
        tapBullet("10. 甲\n- 乙|", ["10. 甲\n    - 乙|", "10. 甲\n乙|"])
        tapBullet("1. 甲\n2. 乙|", ["1. 甲\n- 乙|", "1. 甲\n   - 乙|"])
    }

    /// 子项跟着进、跟着退。恢复成正文时退一级，接替它的位置，和本来同级的还是同级。
    func testBulletButtonTakesTheChildrenAlong() {
        tapBullet("- 甲\n- 乙|\n  - 丙\n\n    续\n- 丁", [
            "- 甲\n  - 乙|\n    - 丙\n\n      续\n- 丁",
            "- 甲\n乙|\n  - 丙\n\n    续\n- 丁",
        ])
        tapBullet("- 甲\n  - 乙|\n    - 丙\n  - 丁", ["- 甲\n乙|\n  - 丙\n  - 丁"])
        tapBullet("- 甲\n\t- 乙|\n\t\t- 丙\n\t- 丁", ["- 甲\n乙|\n\t- 丙\n\t- 丁"])
        tapBullet("- 甲\n- 乙|\n  > 摘录", ["- 甲\n  - 乙|\n    > 摘录", "- 甲\n乙|\n  > 摘录"])
    }

    /// 上面没有它归的那一项，或者空着一行、列表到这里就断了：子项退到外面，留在四格深的地方会变成代码。
    func testChildrenComeAllTheWayOutWhenTheListEnds() {
        tapBullet("- 乙|\n    - 丙", ["  - 乙|\n      - 丙", "乙|\n  - 丙"])
        tapBullet("- 乙|\n  - 丙", ["  - 乙|\n    - 丙", "乙|\n- 丙"])
        tapBullet("- 甲\n\n  - 乙|\n    - 丙", ["- 甲\n\n乙|\n- 丙"])
        tapBullet("- 甲\n\n\t- 乙|\n\t\t- 丙", ["- 甲\n\n乙|\n  - 丙"])
    }

    /// 手打得更深的也算到头了，再点就恢复。
    func testBulletButtonRestoresAnyDeeperLevel() {
        tapBullet("- 甲\n  - 乙\n    - 丙|", ["- 甲\n  - 乙\n丙|"])
        tapBullet("1. 甲\n   - 乙|", ["1. 甲\n乙|"])
    }

    /// 编号、核对清单先换成项目符号，在第几级还在第几级；标题、引用照旧换掉。
    func testBulletButtonReplacesOtherMarkers() {
        tapBullet("1. 甲|", ["- 甲|", "  - 甲|", "甲|"])
        tapBullet("- [x] 甲|", ["- 甲|"])
        tapBullet("- 甲\n    3) 乙|", ["- 甲\n    - 乙|", "- 甲\n乙|"])
        tapBullet("## 甲|", ["- 甲|"])
        tapBullet("> 甲|", ["- 甲|"])
    }

    /// 光标停在标记里也一样，恢复以后落在字的前面。
    func testBulletButtonWithTheCaretInTheMarker() {
        tapBullet("|- 甲", ["  |- 甲", "|甲"])
        tapBullet("- 甲\n -| 乙", ["- 甲\n  -| 乙", "- 甲\n|乙"])
    }
}
