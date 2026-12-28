// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 用例里 `|` 是光标。规则照 VS Code 1.151.1，有意不一样的在 ADR-004「补全」里列着。
final class LinkCompletionTests: XCTestCase {
    private func unmark(_ marked: String) -> (text: NSString, caret: Int) {
        let parts = marked.components(separatedBy: "|")
        return (parts.joined() as NSString, parts[0].utf16.count)
    }

    private func place(_ marked: String) -> LinkCompletion.Place? {
        let (text, caret) = unmark(marked)
        return LinkCompletion.place(in: text, caret: caret)
    }

    // MARK: - 光标在哪儿

    func testPlacesInsideAnAddress() throws {
        // 光标在哪儿、列什么、拿什么去筛、从哪儿换起（写出要换掉的字）、后面还剩几个
        let cases: [(String, LinkCompletion.Request, String, String, Int)] = [
            ("[甲](.|)", .folder(""), ".", ".", 0),
            ("[甲](./|)", .folder("./"), "", "", 0),
            ("[甲](读书|笔记.md)", .folder(""), "读书", "读书", 5),
            ("[甲](../归档/2025/读|)", .folder("../归档/2025/"), "读", "读", 0),
            ("[甲](/|", .folder("/"), "", "", 0),
            ("[甲](a%20b/c%20|)", .folder("a%20b/"), "c ", "c%20", 0),
            ("[甲](a(1)/|)", .folder("a(1)/"), "", "", 0),
            ("[甲](a(1|)/b.md)", .folder(""), "a(1", "a(1", 6),
            ("[甲](#|)", .headings(""), "", "", 0),
            ("[甲](#第%E4%B8%80|)", .headings(""), "第一", "第%E4%B8%80", 0),
            ("[甲](../b.md#节|末)", .headings("../b.md"), "节", "节", 1),
            ("[甲](##第|)", .allHeadings, "第", "##第", 0),
            ("[甲]( ./|)", .folder("./"), "", "", 0),
            ("[甲](<a b/c d|e.md>)", .folder("a b/"), "c d", "c d", 4),
            ("[甲](<#|>)", .headings(""), "", "", 0),
            ("![图](图片/|)", .folder("图片/"), "", "", 0),
            ("[a[b]](x|)", .folder(""), "x", "x", 0),
            (#"[a\]](x|)"#, .folder(""), "x", "x", 0),
            ("[甲](b.md) 后面 [乙](./|)", .folder("./"), "", "", 0),
            ("[![](图.png)](a.md#|)", .headings("a.md"), "", "", 0),
            (#"\![甲](#|)"#, .headings(""), "", "", 0),
            ("上一行\n- [ ] 见[甲](./|)\n下一行)", .folder("./"), "", "", 0),
            ("[标签]: ./|", .folder("./"), "", "", 0),
            ("[标签]: a/b|c.md '标题'\n", .folder("a/"), "b", "b", 4),
            ("[标签]: <a b|c.md>", .folder(""), "a b", "a b", 4),
            (#"<a class="x" href="./|">"#, .folder("./"), "", "", 0),
            ("<IMG SRC='图片/|封面.png' alt=''>", .folder("图片/"), "", "", 6),
            (#"<video controls poster="a|"#, .folder(""), "a", "a", 0),
            // 后面还有标题的也算有收尾
            (#"[甲](a|b.md "标题")"#, .folder(""), "a", "a", 4),
            // 写全的路径
            ("[甲](iCloud://|)", .folder("iCloud://"), "", "", 0),
            ("[甲](Local://读书/笔|记.md)", .folder("Local://读书/"), "笔", "笔", 4),
            ("[甲](External://资料/手册.md#|)", .headings("External://资料/手册.md"), "", "", 0),
            ("[标签]: iCloud://读|", .folder("iCloud://"), "读", "读", 0),
            ("见<iCloud://|", .folder("iCloud://"), "", "", 0),
            ("[甲](a.md)，<Local://读书/笔|记.md>。", .folder("Local://读书/"), "笔", "笔", 4),
            ("<External://资料/手册.md#|>", .headings("External://资料/手册.md"), "", "", 0),
            // 没有收尾的，后面的字不算地址：中文没有空格，会一直算到句子外面去
            ("见[说明](./|这篇文章。下一句 再来", .folder("./"), "", "", 0),
            ("[甲](a|b", .folder(""), "a", "a", 0),
        ]
        for (marked, request, typed, replaced, rest) in cases {
            let (text, caret) = unmark(marked)
            let found = try XCTUnwrap(place(marked), marked)
            XCTAssertEqual(found.request, request, marked)
            XCTAssertEqual(found.typed, typed, marked)
            XCTAssertEqual(text.substring(with: NSRange(location: found.replaceStart, length: caret - found.replaceStart)), replaced, marked)
            XCTAssertEqual(found.rest, rest, marked)
        }
    }

    func testPlacesOutsideAnAddress() {
        for marked in [
            // 还什么都没写：不自己弹出来，常常要写的是网址（作者定）
            "[甲](|)", "[甲](|", "[甲](<|>)", "[标签]: |", #"<a href="|">"#,
            // 网址、别的 App
            "[甲](https:|)", "[甲](https://example.com/a.|)", "[甲](//example.com/|)", "[甲](mailto:a.|)", #"<a href="https://a.|">"#,
            // 写到一半的、大小写不对的开头，设置
            "[甲](iCloud:|)", "[甲](iCloud:/|)", "[甲](icloud://|)", "[甲](iCloud：//笔记/|)", "[甲](iCloud:笔记/|)", "[甲](Settings://|)", "[甲](Settings://附件/|)",
            // 地址外面
            "[甲](a.md)|", "[甲](a.md) .|", "[甲](a b|)", #"[甲](a.md "标./|题")"#, "[甲](<a>/|)", "正文./|", "|", "[甲|](a.md)", "[甲]|(a.md)",
            // 不是链接
            "甲](./|)", #"[甲\](./|)"#, "[a]b](./|)", "【甲】（./|）", "[^1]: ./|", #"<img alt="./|">"#, "<b class='./|'>", "[甲\n乙](./|)",
            // 图片没有标题可跳
            "![图](#|)", "![图](a.md#|)", ##"<img src="#|">"##,
        ] {
            XCTAssertNil(place(marked), marked)
        }
    }

    // MARK: - 列出来的

    func testFolderWrittenInTheAddress() {
        for (written, document, folder) in [
            ("", "库/文/稿.md", "库/文"), ("./", "库/文/稿.md", "库/文"), ("子/", "库/文/稿.md", "库/文/子"), ("../", "库/文/稿.md", "库"),
            ("../图%20片/", "库/文/稿.md", "库/图 片"), ("/", "库/文/稿.md", "库"), ("/文/", "库/文/稿.md", "库/文"),
            ("../../", "库/文/稿.md", ""), ("../../日记/", "库/文/稿.md", "日记"), ("../../../", "库/文/稿.md", nil), ("a?b/", "库/文/稿.md", nil),
            ("库:/", "库/文/稿.md", "库/文/库:"), ("a:/", "库/文/稿.md", nil), ("./a:/", "库/文/稿.md", "库/文/a:"),
            ("", "散.md", ""), ("./", "散.md", ""), ("/", "散.md", ""), ("库/", "散.md", "库"), ("../", "散.md", nil),
            ("", "iCloud://散.md", "iCloud://"), ("库/", "iCloud://散.md", "iCloud://库"), ("./", "iCloud://库/稿.md", "iCloud://库"), ("../", "iCloud://库/稿.md", "iCloud://"),
            ("", "External://资料/稿.md", "External://资料"), ("../", "External://资料/稿.md", nil),
            ("Local://", "iCloud://库/稿.md", ""), ("iCloud://", "库/稿.md", "iCloud://"), ("External://", "库/稿.md", "External://"),
            ("iCloud://%E6%97%A5%E8%AE%B0/深/", "库/稿.md", "iCloud://日记/深"), ("External://资料/", "散.md", "External://资料"), ("iCloud://../", "库/稿.md", nil),
        ] as [(String, WorkspacePath, WorkspacePath?)] {
            XCTAssertEqual(LinkCompletion.folder(writtenAs: written, in: document), folder, "\(document) 里写 \(written)")
        }
    }

    /// 图片只读得到自己根文件夹里的：外面的列出来，选了也显示不出。
    func testImagesOnlyListTheirRootFolder() throws {
        for (marked, folder) in [("(../|)", "库"), ("(../../|)", nil), ("(iCloud://|)", nil), ("(Local://库/|)", nil), ("(/|)", "库")] as [(String, WorkspacePath?)] {
            XCTAssertEqual(LinkCompletion.folder(at: try XCTUnwrap(place("![图]" + marked)), in: "库/文/稿.md"), folder, marked)
        }
        XCTAssertEqual(LinkCompletion.folder(at: try XCTUnwrap(place("[甲](../../|)")), in: "库/文/稿.md"), "")
        XCTAssertEqual(LinkCompletion.items(for: [], folders: ["库", "日记"], at: try XCTUnwrap(place("![图](./|)")), in: "库/稿.md"), [], "没有「..」")
    }

    func testItemsInAFolder() throws {
        let children: [WorkspacePath] = ["库/图 (1)", "库/空", "库/a:b.md", "库/100%.md", "库/cafe\u{301}.md", "库/读书笔记.md"]
        let items = LinkCompletion.items(for: children, folders: ["库/图 (1)", "库/空"], at: try XCTUnwrap(place("[甲](./|)")), in: "库/稿.md")
        XCTAssertEqual(items.map(\.title), ["图 (1)", "空", "a:b.md", "100%.md", "caf\u{E9}.md", "读书笔记.md"], "照给的先后")
        XCTAssertEqual(items.map(\.insertion), ["图%20%281%29/", "空/", "a:b.md", "100%25.md", "cafe\u{301}.md", "读书笔记.md"])
        XCTAssertEqual(items.map(\.kind), [.folder, .folder, .file, .file, .file, .file])
        // 冒号只有写在地址最前面的一级里才要编码：`a:b.md` 会当成 `a:` 开头的网址
        for (marked, written) in [("[甲](.|)", "a%3Ab.md"), ("[甲](a|)", "a%3Ab.md"), ("[甲](Local://库/|)", "a:b.md"), ("[甲](/|)", "a:b.md")] {
            let item = LinkCompletion.items(for: ["库/a:b.md"], folders: [], at: try XCTUnwrap(place(marked)), in: "库/稿.md").last
            XCTAssertEqual(item?.insertion, written, marked)
        }
        let angled = LinkCompletion.items(for: ["库/a b.md"], folders: [], at: try XCTUnwrap(place("[甲](<./|>)")), in: "库/稿.md")
        XCTAssertEqual(angled.map(\.insertion), ["a%20b.md"], "尖括号里的空格也编码：在两头的，认链接时会去掉")
        XCTAssertEqual(LinkCompletion.items(for: ["库/node_modules", "库/甲.md"], folders: ["库/node_modules"], at: try XCTUnwrap(place("[甲](./|)")), in: "库/稿.md").map(\.title), ["甲.md"])
        let attribute = LinkCompletion.items(for: ["库/it's.md"], folders: [], at: try XCTUnwrap(place("<a href='./|'>")), in: "库/稿.md")
        XCTAssertEqual(attribute.map(\.insertion), ["it%27s.md"])
    }

    /// 选中 `name` 以后是什么样。
    private func choose(_ marked: String, _ name: String, isFolder: Bool = false, replacingRest: Bool = false) throws -> String {
        let place = try XCTUnwrap(place(marked), marked), text = NSMutableString(string: unmark(marked).text)
        let item = try XCTUnwrap(LinkCompletion.items(for: ["库/\(name)"], folders: isFolder ? ["库/\(name)"] : [], at: place, in: "库/稿.md").last)
        let edit = LinkCompletion.edit(choosing: item, at: place, replacingRest: replacingRest)
        text.replaceCharacters(in: edit.replaceRange, with: edit.replacement)
        text.insert("|", at: edit.newSelection.location)
        return text as String
    }

    func testChoosingReplacesWhatWasTyped() throws {
        XCTAssertEqual(try choose("[甲](./re|)", "README.md"), "[甲](./README.md|)")
        XCTAssertEqual(try choose("[甲](.|)", "a b.md"), "[甲](a%20b.md|)")
        XCTAssertEqual(try choose("[甲](do|", "docs", isFolder: true), "[甲](docs/|", "不补右括号")
        // 光标后面的字留着；⇧回车连它们一起换掉
        XCTAssertEqual(try choose("[甲](docs/|old.md#节)", "new.md"), "[甲](docs/new.md|old.md#节)")
        XCTAssertEqual(try choose("[甲](docs/|old.md#节)", "new.md", replacingRest: true), "[甲](docs/new.md|)")
        XCTAssertEqual(try choose("见[甲](./|这一句。", "a.md", replacingRest: true), "见[甲](./a.md|这一句。")
        XCTAssertEqual(try choose("见[甲](./|这一句 和 [乙](b.md) 一样。", "a.md", replacingRest: true), "见[甲](./a.md|这一句 和 [乙](b.md) 一样。", "别的链接的右括号不算它的收尾")
        XCTAssertEqual(try choose(#"[甲](./|old.md "标题")"#, "a.md", replacingRest: true), #"[甲](./a.md| "标题")"#)
        XCTAssertEqual(try choose(#"[甲](./|a\)b.md)"#, "a.md", replacingRest: true), "[甲](./a.md|)")
        XCTAssertEqual(try choose(#"[甲](./|a\(b.md)"#, "a.md", replacingRest: true), "[甲](./a.md|)")
        XCTAssertEqual(try choose("[甲](./|old\u{3000}名.md)", "a.md", replacingRest: true), "[甲](./a.md|)", "全角空格不把地址断开")
    }

    /// 触屏上点一行，连后面剩下的旧地址一起换掉。链接还没收尾、或者看不准的，后面的是正文，一个字都不能少。
    func testReplacingTheRestNeverEatsTheText() throws {
        for (before, after) in [
            // 右括号是外面那一层的
            ("(参见[甲](./|其他文章)后面。", "(参见[甲](./a.md|其他文章)后面。"), ("(参见[甲](./|[乙](b.md))", "(参见[甲](./a.md|[乙](b.md))"),
            ("（见[甲](./|说明)后面", "（见[甲](./a.md|说明)后面"), ("(参见[甲](./|其他文章 )后面", "(参见[甲](./a.md|其他文章 )后面"),
            ("(参见[甲](iCloud://|其他文章)", "(参见[甲](iCloud://a.md|其他文章)"),
            // 后面正文里的右括号、尖括号、引号
            ("见[甲](./|，理由有：1)便宜；2)好用。", "见[甲](./a.md|，理由有：1)便宜；2)好用。"), ("见[甲](<./|其他 -> 后面", "见[甲](<./a.md|其他 -> 后面"),
            ("<a href=\"./|>甲</a>说\"乙\"", "<a href=\"./a.md|>甲</a>说\"乙\""), ("见<iCloud://|其他 -> 后面", "见<iCloud://a.md|其他 -> 后面"), ("[标签]: ./|其他文章，后面。", "[标签]: ./a.md|其他文章，后面。"),
            // 写好的照样换得掉
            ("(参见[甲](./|旧.md))", "(参见[甲](./a.md|))"), ("([甲](a.md)，[乙](./|旧.md))", "([甲](a.md)，[乙](./a.md|))"), ("（见[甲](./|旧.md)）", "（见[甲](./a.md|)）"),
            ("(参见[甲](./|旧.md \"标题\"))", "(参见[甲](./a.md| \"标题\"))"), ("[甲](./|你好，世界.md#一)", "[甲](./a.md|)"), ("[甲](./|第一章：开始（上）.md)", "[甲](./a.md|)"),
            ("[![图](./|旧(1).png)](b.md)", "[![图](./a.md|)](b.md)"), ("[甲](<./|旧 名.md>)", "[甲](<./a.md|>)"), ("[甲](<./|旧 名.md> '标题')", "[甲](<./a.md|> '标题')"),
            ("<a href=\"./|旧 名.md\">甲</a>", "<a href=\"./a.md|\">甲</a>"), ("见<iCloud://|旧.md>。", "见<iCloud://a.md|>。"), ("[标签]: ./|旧.md", "[标签]: ./a.md|"),
        ] {
            XCTAssertEqual(try choose(before, "a.md", replacingRest: true), after, before)
        }
    }

    /// 手里有列表时，正在打的名字里可以有空格；文件夹里的不行，没有列表时也不行。
    func testSpacesInTheNameBeingTyped() throws {
        func typed(_ marked: String) -> String? {
            let (text, caret) = unmark(marked)
            return LinkCompletion.place(in: text, caret: caret, allowsSpaces: true)?.typed
        }
        XCTAssertEqual(typed("[甲](./2024 年|)"), "2024 年")
        XCTAssertEqual(typed("[甲](#第 一|)"), "第 一")
        XCTAssertEqual(typed("[甲](my f|)"), "my f")
        XCTAssertEqual(typed("[甲](./pic (1|)"), "pic (1")
        XCTAssertEqual(typed("[标签]: ./my f|"), "my f")
        XCTAssertNil(typed("[甲](./pic (1))|"), "自己收了尾")
        XCTAssertNil(typed("[甲](a b/c|)"))
        XCTAssertNil(typed("[甲](a.md) 后面 b|"))
        XCTAssertNil(place("[甲](./2024 年|)"))
    }

    /// 右括号打成了全角的，后面一整段都会算在地址里：长得不像名字，不去筛。
    func testVeryLongAddressesAreNotNames() {
        XCTAssertNotNil(place("[甲](./" + String(repeating: "字", count: 100) + "|"))
        XCTAssertNil(place("[甲](docs/a.md），" + String(repeating: "后面的正文", count: 100) + ".|"))
    }

    /// 一行里有很多落单的 `<`（粘贴进来的代码、日志），每打一个字都要看一遍这一行，不能越长慢得越多。
    func testManyAngleBracketsStayQuick() {
        let start = ContinuousClock.now
        XCTAssertNil(place(String(repeating: "if a<b and c<d then ", count: 2_500) + ".|"))
        XCTAssertLessThan(start.duration(to: .now), .seconds(1), "原来要好几秒")
    }

    /// 「..」：选了把写着的地址换成上一级的。根文件夹上面那一层有别的根文件夹时才有，再往上没有。
    func testParentFolder() throws {
        let folders: Set<WorkspacePath> = ["库", "库/文", "日记", "iCloud://库", "iCloud://日记", "External://资料", "External://别的"]
        for (marked, document, expected, name) in [
            ("[甲](./|)", "库/文/深/稿.md", "[甲](../|)", "文"), ("[甲](.|)", "库/文/深/稿.md", "[甲](../|)", "文"), ("[甲](../|)", "库/文/深/稿.md", "[甲](../../|)", "库"),
            ("[甲](docs/|)", "库/稿.md", "[甲](./|)", "库"), ("[甲](./docs/|)", "库/稿.md", "[甲](./|)", "库"), ("[甲](../图%20片/深/|b.md)", "库/文/稿.md", "[甲](../图%20片/|b.md)", "图 片"),
            ("[甲](/文/|)", "库/文/稿.md", "[甲](/|)", "库"), ("[甲](库/|)", "散.md", "[甲](./|)", "这一处"), ("[甲](库/文/|)", "iCloud://散.md", "[甲](库/|)", "库"),
            ("[甲](<a b/|>)", "库/稿.md", "[甲](<./|>)", "库"),
            ("[甲](./|)", "库/稿.md", "[甲](../|)", "这一处"), ("[甲](../|)", "库/文/稿.md", "[甲](../../|)", "这一处"), ("[甲](../日记/|)", "库/稿.md", "[甲](../|)", "这一处"),
            ("[甲](./|)", "iCloud://库/稿.md", "[甲](../|)", "这一处"),
            ("[甲](iCloud://库/深/|)", "库/稿.md", "[甲](iCloud://库/|)", "库"), ("[甲](External://资料/|)", "库/稿.md", "[甲](External://|)", "这一处"),
        ] as [(String, WorkspacePath, String, String)] {
            let place = try XCTUnwrap(place(marked), marked)
            let parent = try XCTUnwrap(LinkCompletion.items(for: [], folders: folders, sectionTitle: "这一处", at: place, in: document).first, marked)
            XCTAssertEqual(parent.kind, .parent)
            XCTAssertEqual(parent.title, "..")
            XCTAssertEqual(parent.source, name, marked)
            let edit = LinkCompletion.edit(choosing: parent, at: place), text = NSMutableString(string: unmark(marked).text)
            text.replaceCharacters(in: edit.replaceRange, with: edit.replacement)
            text.insert("|", at: edit.newSelection.location)
            XCTAssertEqual(text as String, expected, marked)
        }
        for (marked, document) in [
            ("[甲](../|)", "库/稿.md"), ("[甲](/|)", "库/文/稿.md"), ("[甲](./|)", "散.md"), ("[甲](/|)", "iCloud://散.md"), ("[甲](./|)", "External://资料/稿.md"),
            ("[甲](iCloud://|)", "库/稿.md"), ("[甲](Local://|)", "散.md"),
        ] as [(String, WorkspacePath)] {
            XCTAssertEqual(LinkCompletion.items(for: [], folders: folders, at: try XCTUnwrap(place(marked)), in: document), [], "\(document) 里写 \(marked)")
        }
        // 只有一个根文件夹，上去了也没什么可选；外面散着文件的有
        for (marked, document, looseFiles, count) in [
            ("[甲](./|)", "库/稿.md", [], 0), ("[甲](../|)", "库/文/稿.md", [], 0), ("[甲](./|)", "iCloud://库/稿.md", [], 0), ("[甲](iCloud://库/|)", "库/稿.md", [], 0),
            ("[甲](./|)", "库/文/稿.md", [], 1), ("[甲](iCloud://库/文/|)", "库/稿.md", [], 1), ("[甲](库/|)", "散.md", ["散.md"], 1),
            ("[甲](./|)", "库/稿.md", ["散.md"], 1), ("[甲](../|)", "库/文/稿.md", ["散.md"], 1), ("![图](./|)", "库/稿.md", ["图.png"], 0), ("[甲](../|)", "库/稿.md", ["散.md"], 0),
        ] as [(String, WorkspacePath, [WorkspacePath], Int)] {
            let items = LinkCompletion.items(
                for: [], folders: ["库", "库/文", "iCloud://库", "External://资料"], looseFiles: looseFiles, at: try XCTUnwrap(place(marked)), in: document
            )
            XCTAssertEqual(items.count, count, "\(document) 里写 \(marked)，外面有 \(looseFiles)")
        }
    }

    func testNearbyDocuments() {
        let files: Set<WorkspacePath> = [
            "库/稿.md", "库/深/b.markdown", "库/图.png", "库/a:b.md", "库 2/c.md", "散.md", "散 2.md", "iCloud://库/d.md", "iCloud://散.md", "External://库/e.md",
            "库/node_modules/包/README.md",
        ]
        func nearby(_ document: WorkspacePath) -> Set<WorkspacePath> { Set(LinkCompletion.nearbyDocuments(of: document, in: files)) }
        XCTAssertEqual(nearby("库/稿.md"), ["库/深/b.markdown", "库/a:b.md"], "不看别的根文件夹")
        XCTAssertEqual(nearby("散.md"), ["散 2.md", "库/稿.md", "库/深/b.markdown", "库/a:b.md", "库 2/c.md"])
        XCTAssertEqual(nearby("iCloud://散.md"), ["iCloud://库/d.md"])
        XCTAssertEqual(nearby("External://库/e.md"), [])
        // 从地址栏、链接打开的，路径照用户写的，和索引里（磁盘上）的写法可以一个是 NFC、一个是 NFD
        let index: Set<WorkspacePath> = ["cafe\u{301}/甲.md", "cafe\u{301}/子/乙.md", "cafe\u{301}/\u{200D}丙.md", "cafe/丁.md"]
        for document: WorkspacePath in ["caf\u{E9}/甲.md", "cafe\u{301}/甲.md"] {
            XCTAssertEqual(LinkCompletion.nearbyDocuments(of: document, in: index).count, 2, document.address)
        }
    }

    /// 写出来的相对路径，解析回来还是那个文件。
    func testRelativePathsResolveBack() {
        var random = SeededGenerator(seed: 20261225)
        let names = ["甲", "a b", "c%20d", "#e", "图", "..f", "g(1)", "12:30", "h:i", "iCloud:库"]
        func path(_ root: WorkspacePath) -> WorkspacePath {
            root.appending(contentsOf: (0...Int.random(in: 0...3, using: &random)).map { _ in names.randomElement(using: &random)! })
        }
        for _ in 0..<2_000 {
            for (document, target) in [
                (path("库"), path("库")), ("散.md", path("库")), ("iCloud://散.md", path("iCloud://库")), (path("External://库"), path("External://库")),
                (path("库"), path("日记")), (path("库"), "散.md"), (path("iCloud://库"), path("iCloud://日记")),
            ] as [(WorkspacePath, WorkspacePath)] where document != target {
                guard let written = LinkAddress.relativeNames(from: document, to: target).map({ LinkAddress.relative($0) }) else {
                    XCTAssertTrue(document.isDescendant(of: target), "\(document) → \(target)：只有往上到自己所在的文件夹写不出名字")
                    continue
                }
                XCTAssertEqual(WorkspacePath.resolveLink(written, from: document), target, "\(document) → \(written)")
            }
            // 相对路径走不到的
            for (document, target) in [(path("库"), path("iCloud://库")), (path("iCloud://库"), path("库")), (path("External://库"), path("External://资料")), (path("External://库"), path("库"))] {
                XCTAssertNil(LinkAddress.relativeNames(from: document, to: target), "\(document) → \(target)")
            }
        }
    }

    // MARK: - 筛

    private func titles(_ names: [String], _ typed: String, composing: String = "") -> [String] {
        var list = LinkCompletion.List(LinkCompletion.items(for: names.map { "库/\($0)" }, folders: [], at: place("[甲](./|)")!, in: "库/稿.md"))
        return list.rows(matching: typed, composing: composing).map { row in
            let title = row.item.title as NSString
            // 对上的字括起来看
            return row.matched.reversed().reduce(into: title as String) { text, range in
                text = (text as NSString).replacingCharacters(in: NSRange(range), with: "<\(title.substring(with: NSRange(range)))>")
            }
        }
    }

    func testRowsAreRankedLikeVSCode() {
        let names = ["读书笔记.md", "笔记.md", "会议-笔记.md", "README.md", "release-notes.md", "roadmap.md", "2026-11-03.md", "2026-12-25.md"]
        XCTAssertEqual(titles(names, ""), names, "什么都没打，照原来的先后")
        XCTAssertEqual(titles(names, "re"), ["<re>lease-notes.md", "<RE>ADME.md"])
        XCTAssertEqual(titles(names, "raodmap"), ["<roadmap>.md"], "相邻两个打反了")
        XCTAssertEqual(titles(names, "2026-12"), ["<2026-12>-25.md"], "VS Code 打到日期的「-12」就不再筛，回车插进去的是 11 月那篇，不照抄")
        XCTAssertEqual(titles(names, "zzz"), [])
        // 汉字之间没有空格，从中间打起的也找得到，排在后面
        XCTAssertEqual(titles(names, "笔记"), ["<笔记>.md", "会议-<笔记>.md", "读书<笔记>.md"])
    }

    func testPinyin() {
        let names = ["热爱的.md", "读书笔记.md", "第一章讨论.md", "du-list.md", "2024 年总结.md", "README.md"]
        XCTAssertEqual(titles(names, "dushu"), ["<读书>笔记.md"])
        XCTAssertEqual(titles(names, "dsbj"), ["<读书笔记>.md"])
        XCTAssertEqual(titles(names, "shubi"), ["读<书笔>记.md"])
        XCTAssertEqual(titles(names, "du"), ["<du>-list.md", "<读>书笔记.md"], "照名字对得上的在前；「第…论」不算：每个字都要从头对起")
        XCTAssertEqual(titles(names, "2024zongjie"), ["<2024> 年<总结>.md"])
        XCTAssertEqual(titles(names, "re"), ["<RE>ADME.md", "<热>爱的.md"])
        // 还没上屏的拼音，音节之间有输入法插的空格
        XCTAssertEqual(titles(names, "", composing: "du\u{2006}sh"), ["<读书>笔记.md"])
        XCTAssertEqual(titles(names, "读", composing: "shu"), ["<读书>笔记.md"])
        // 五笔、注音对不上：先不管它，照已经上屏的筛
        XCTAssertEqual(titles(names, "读", composing: "nnhg"), ["<读>书笔记.md"])
        XCTAssertEqual(titles(names, "", composing: "ㄉㄨ"), names)
        // 英文名字也会整个留着不上屏，和上屏以后筛出来的一样；隔开音节的撇号不算
        XCTAssertEqual(titles(["guide.md", "西安.md", "先.md"], "", composing: "guide.m"), ["<guide.m>d"])
        XCTAssertEqual(titles(["guide.md", "西安.md", "先.md"], "", composing: "xi'an"), ["<西安>.md", "<先>.md"])
        // 只打了汉字的不比读音；混着打的，汉字照原字比
        XCTAssertEqual(titles(names, "毒"), [])
        let more = ["回忆集锦.md", "汇报.md", "会议记录.md", "旅行计划.md", "女儿.md", "笔记2.md", "第12章.md", "会议记录1201.md"]
        XCTAssertEqual(titles(more, "会议ji"), ["<会议记>录.md", "<会议记>录1201.md"])
        XCTAssertEqual(titles(more, "会议", composing: "ji"), ["<会议记>录.md", "<会议记>录1201.md"])
        // ü 打 v
        XCTAssertEqual(titles(more, "lvxing"), ["<旅行>计划.md"])
        XCTAssertEqual(titles(more, "nver"), ["<女儿>.md"])
        // 汉字后面的数字
        XCTAssertEqual(titles(more, "2"), ["笔记<2>.md"])
        XCTAssertEqual(titles(more, "12"), ["第<12>章.md", "会议记录<12>01.md"])
        // 字挨着的排在前面，回车选中的就是它；同一个名字里也找挨着的那一种
        XCTAssertEqual(titles(["独特的书.md", "读书笔记.md"], "dushu"), ["<读书>笔记.md", "<独>特的<书>.md"])
        XCTAssertEqual(titles(["回复建议.md", "回忆.md", "会议.md"], "huiyi"), ["<回忆>.md", "<会议>.md", "<回>复建<议>.md"])
        XCTAssertEqual(titles(["独特读书.md"], "dushu"), ["独特<读书>.md"])
        XCTAssertEqual(titles(["旅行计划.md", "ubuntu.md", "ubuntu 安装.md"], "", composing: "lü xing"), ["<旅行>计划.md"])
        XCTAssertEqual(titles(["ubuntu 安装.md"], "vb"), [], "只有汉字的 ü 打 v")
        // 打了点的是在写还没有的文件名
        XCTAssertEqual(titles(more, "bj"), ["<笔记>2.md"])
        let dotted = ["笔记.md", "1.引言.md", "v2.0更新.md"]
        XCTAssertEqual(titles(dotted, "b.md"), [])
        XCTAssertEqual(titles(dotted, "bj.md"), ["<笔记.md>"])
        XCTAssertEqual(titles(dotted, "1.yin"), ["<1.引>言.md"])
        XCTAssertEqual(titles(dotted, "v2.0gx"), ["<v2.0更新>.md"])
    }

    /// 加粗的总是整个字：生僻字、表情占两个 UTF-16，不能只切出半个。
    func testWholeCharactersAreHighlighted() {
        XCTAssertEqual(titles(["𬬻的性质.md"], "l"), ["<𬬻>的性质.md"])
        XCTAssertEqual(titles(["😀 😁.md"], "😁"), ["<😀> <😁>.md"])
        XCTAssertEqual(titles(["cafe\u{301} 笔记.md"], "e"), [])
    }

    /// 没有空行的一整章下面写着 `---`，几千字都是一个标题。主线程的栈只有 1MB，一个字一层地往下找会闪退。
    func testAVeryLongTitleDoesNotOverflowTheStack() {
        let title = String(repeating: "这一章写得很长，中间没有空行。", count: 500)
        let items = LinkCompletion.items(for: [.init(kind: .heading(2), title: title, id: title)], in: "库/稿.md", at: place("[甲](#|)")!, from: "库/稿.md")
        let done = expectation(description: "筛完了")
        let thread = Thread {
            var list = LinkCompletion.List(items)
            // 头一个字母到处都对得上，后一个一处都没有：要一直找到底
            XCTAssertEqual(list.rows(matching: "zq"), [])
            XCTAssertEqual(list.rows(matching: "zhyz").count, 1)
            done.fulfill()
        }
        thread.stackSize = 1 << 20
        thread.start()
        wait(for: [done], timeout: 10)
    }

    /// 接着往下打的只在上一次对得上的里面筛，后来才读到的只筛新来的：结果要和每次从头筛的一样。
    /// 差别只有一种，VS Code 也这样：前几个字就对不上、多打一个字调换了次序才对得上的，不再回来。
    func testTypingOnNarrowsWhatAlreadyMatched() {
        let words = ["读书", "笔记", "会议", "notes", "road", "map", "release", "2026", "总结", "docs", "x"]
        var seed: UInt64 = 7
        func random(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % count
        }
        func items(_ count: Int) -> [LinkCompletion.Item] {
            let names = (0..<count).map { _ in (0...random(3)).map { _ in words[random(words.count)] }.joined(separator: ["", "-", " "][random(3)]) + ".md" }
            return LinkCompletion.items(for: names.map { "库/\($0)" }, folders: [], at: place("[甲](./|)")!, in: "库/稿.md")
        }
        for _ in 0..<60 {
            var list = LinkCompletion.List(items(40)), typed = "", alive = Set(0..<40)
            for letter in ["dushubiji", "roadmap", "notes", "2026zj", "读书笔记", "rlsnts"][random(6)] {
                typed.append(letter)
                if random(3) == 0 {
                    alive.formUnion(list.items.count..<(list.items.count + 5))
                    list.append(items(5))
                }
                var fresh = LinkCompletion.List(list.items)
                let expected = fresh.rows(matching: typed).filter { alive.contains($0.id) }
                XCTAssertEqual(list.rows(matching: typed), expected, typed)
                alive = Set(expected.map(\.id))
                XCTAssertEqual(list.rows(matching: typed), expected, "没变的字再筛一次")
            }
            // 往回删要从头筛
            var fresh = LinkCompletion.List(list.items)
            typed.removeLast(random(typed.count))
            XCTAssertEqual(list.rows(matching: typed), fresh.rows(matching: typed), typed)
        }
    }

    /// 标题照它在链接里的写法打，也对得上。
    func testHeadingsMatchTheirAnchors() throws {
        let targets: [LinkCompletion.Target] = [
            .init(kind: .heading(2), title: "C++ 与 Rust：对比", id: "c-与-rust对比"), .init(kind: .heading(2), title: "第一章：开始", id: "第一章开始"),
            .init(kind: .heading(2), title: "Q & A", id: "q--a"), .init(kind: .heading(2), title: "UITextView 的坑", id: "uitextview-的坑"),
        ]
        let items = LinkCompletion.items(for: targets, in: "库/稿.md", at: try XCTUnwrap(place("[甲](#|)")), from: "库/稿.md")
        XCTAssertEqual(items.map(\.insertion), ["c-与-rust对比", "第一章开始", "q--a", "uitextview-的坑"])
        var list = LinkCompletion.List(items)
        XCTAssertEqual(list.rows(matching: "q--a").map(\.item.title), ["Q & A"])
        XCTAssertEqual(list.rows(matching: "textv").map(\.item.title), ["UITextView 的坑"], "标题从哪儿打起都行")
        var both = LinkCompletion.List(["Windows 设置", "读书笔记"].enumerated().map { .init(kind: .heading(1), title: $1, source: nil, insertion: $1, slug: $1) })
        XCTAssertEqual(both.rows(matching: "ds").map(\.item.title), ["读书笔记", "Windows 设置"], "从单词中间对起的排在拼音后面")
        XCTAssertEqual(list.rows(matching: "第一章开").map(\.matched), [[0..<3, 4..<5]])
    }

    /// 一个文件夹里两千个文件，打一个字要筛得动。
    func testManyFilesStayQuick() {
        let names: [WorkspacePath] = (0..<2_000).map { "库/读书笔记与回复整理第\($0)稿 meeting-notes.md" }
        var list = LinkCompletion.List(LinkCompletion.items(for: names, folders: [], at: place("[甲](./|)")!, in: "库/稿.md"))
        _ = list.rows(matching: "dushu")
        let start = ContinuousClock.now
        XCTAssertEqual(list.rows(matching: "dsbj").count, 2_000)
        XCTAssertLessThan(start.duration(to: .now), .seconds(2), "没优化的构建里也不该到这么久")
    }
}
