// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 列表什么时候开、什么时候收。预期照 VS Code 1.151.1 逐键试出来的，有意不一样的在用例里写明。
final class LinkCompletionSessionTests: XCTestCase {
    /// 假的编辑器，一个字一个字打。接法和 App 里的 `LinkCompletionModule` 一样。
    private struct Editor {
        static let document: WorkspacePath = "库/稿.md"
        /// 空的是放着根文件夹的那一层
        static let folders: [WorkspacePath: [WorkspacePath]] = [
            "": ["库", "散.md"],
            "库": ["库/docs", "库/空", "库/2026-11-03.md", "库/2026-12-25.md", "库/README.md", "库/release-notes.md", "库/读书笔记.md", "库/稿.md"],
            "库/docs": ["库/docs/old", "库/docs/guide.md", "库/docs/读者来信.md"], "库/docs/old": ["库/docs/old/guide.md"], "库/空": [],
        ]
        static let headings = ["第一章", "第二章"].map { LinkCompletion.Target(kind: .heading(1), title: $0, id: $0) }

        let text: NSMutableString
        var caret: Int
        /// 光标前面还没上屏的有几个字。
        private var unsettled = 0
        private var session = LinkCompletion.Session()
        private var list = LinkCompletion.List()
        /// 标题要读一会儿，`arrive()` 才到。
        var isSlow = false
        private var isWaiting = false
        /// 去要过几次。
        private(set) var loads = 0
        /// 列着哪几个，没开为空。
        private(set) var shown: [LinkCompletion.Item]?

        init(_ marked: String = "|") {
            let parts = marked.components(separatedBy: "|")
            text = NSMutableString(string: parts.joined())
            caret = parts[0].utf16.count
        }

        var titles: [String]? { shown?.map(\.title) }
        var marked: String {
            let copy = NSMutableString(string: text)
            copy.insert("|", at: caret)
            return copy as String
        }

        private var place: LinkCompletion.Place? {
            LinkCompletion.place(in: text, composing: NSRange(location: caret - unsettled, length: unsettled), allowsSpaces: session.hasList)
        }

        private mutating func update(after change: LinkCompletion.Session.Change) {
            guard session.isAffected(by: change) else { return XCTAssertNil(shown, "说不用管的时候，列表本来就没开") }
            let place = place
            switch session.step(after: change, at: place) {
            case .ignore: XCTAssertNil(shown, "说不用管的时候，列表本来就没开")
            case .close: shown = nil
            case .load:
                loads += 1
                list = LinkCompletion.List(items(at: place!))
                isWaiting = isSlow
                if isWaiting { shown = nil } else { show(place!) }
            case .filter: if !isWaiting { show(place!) }
            }
        }

        /// 要读一会儿的到了。
        mutating func arrive() {
            isWaiting = false
            if let place, session.isShowing(place) { show(place) }
        }

        /// 不为空时，哪个文件夹里都是这几个。
        var names: [String]?

        private func items(at place: LinkCompletion.Place) -> [LinkCompletion.Item] {
            if let names { return LinkCompletion.items(for: names.map { "库/\($0)" }, folders: [], at: place, in: Self.document) }
            switch place.request {
            case .folder(let written):
                guard let children = LinkCompletion.folder(writtenAs: written, in: Self.document).flatMap({ Self.folders[$0] }) else { return [] }
                return LinkCompletion.items(for: children, folders: Set(Self.folders.keys).subtracting([""]), at: place, in: Self.document)
            case .headings(let written):
                return written.isEmpty ? LinkCompletion.items(for: Self.headings, in: Self.document, at: place, from: Self.document) : []
            case .allHeadings:
                return [Self.document, "库/docs/guide.md"].flatMap { LinkCompletion.items(for: Self.headings, in: $0, at: place, from: Self.document) }
            }
        }

        private mutating func show(_ place: LinkCompletion.Place) {
            let rows = list.rows(matching: place.typed, composing: place.composing)
            shown = rows.isEmpty ? nil : rows.map(\.item)
            if rows.isEmpty { session.foundNothing() } else { session.didShow() }
        }

        /// 一下插进去一串：上屏、听写。
        mutating func insert(_ words: String) {
            text.insert(words, at: caret)
            caret += words.utf16.count
            update(after: .inserted(words.last))
        }

        /// 没上屏的字换成这些。
        @discardableResult
        mutating func compose(_ letters: String) -> [String]? {
            text.replaceCharacters(in: NSRange(location: caret - unsettled, length: unsettled), with: letters)
            caret += letters.utf16.count - unsettled
            unsettled = letters.utf16.count
            update(after: .inserted(letters.last))
            return titles
        }

        /// 照原样上屏。
        mutating func commit() { unsettled = 0 }

        @discardableResult
        mutating func type(_ words: String) -> [String]? {
            for character in words { insert(String(character)) }
            return titles
        }

        @discardableResult
        mutating func delete(_ count: Int = 1) -> [String]? {
            for _ in 0..<count {
                caret -= 1
                text.deleteCharacters(in: NSRange(location: caret, length: 1))
                update(after: .deleted)
            }
            return titles
        }

        @discardableResult
        mutating func move(_ offset: Int) -> [String]? {
            caret += offset
            update(after: .moved)
            return titles
        }

        mutating func escape() {
            session.close()
            shown = nil
        }

        mutating func choose(_ title: String) throws {
            let item = try XCTUnwrap(shown?.first { $0.title == title }, title), settled = try XCTUnwrap(place).settled
            text.replaceCharacters(in: NSRange(location: caret - unsettled, length: unsettled), with: settled)
            caret += settled.utf16.count - unsettled
            commit()
            let place = try XCTUnwrap(place)
            let edit = LinkCompletion.edit(choosing: item, at: place, typedAfter: session.typedAfter(place))
            text.replaceCharacters(in: edit.replaceRange, with: edit.replacement)
            caret = edit.newSelection.location
            escape()
            // 选了文件夹、「..」，接着列那里面的
            if item.kind == .folder || item.kind == .parent { update(after: .inserted(edit.replacement.last)) }
        }
    }

    private let all = ["docs", "空", "2026-11-03.md", "2026-12-25.md", "README.md", "release-notes.md", "读书笔记.md", "稿.md"]

    /// 只有 `.`、`/`、`#` 会让它出来。打 `[](`、打字母都不出来：很多时候要写的是网址（作者定）。
    func testOnlyThreeCharactersOpenIt() {
        var editor = Editor()
        XCTAssertNil(editor.type("见 [说明](re"))
        XCTAssertNil(editor.delete(2))
        XCTAssertEqual(editor.type("."), all)
        XCTAssertEqual(editor.type("/"), all)
        XCTAssertNil(editor.type("x)"))
        XCTAssertNil(editor.type(" 和 a/b.md #1"))
        var other = Editor("[甲](|)")
        XCTAssertEqual(other.type("/"), all, "从根文件夹起")
        other = Editor("[甲](|)")
        XCTAssertEqual(other.type("#"), ["第一章", "第二章"])
        XCTAssertEqual(other.type("#").map(\.count), 4, "全部文稿的")
        other = Editor("[甲](|)")
        XCTAssertNil(other.type("https://example.com/docs/a.b#c"))
        XCTAssertNil(other.type("没有这个文件夹/"))
    }

    /// 实体键盘开着拼音，`docs/gu` 整串都不上屏，音节之间先垫着细空格，过一会儿才理好（iOS 27.3 的拼音键盘依次送来的就是这些）。
    /// 照样进那个文件夹里筛，什么时候选，留下的路径都是好的。
    func testPathsThatAreNotCommittedYet() throws {
        let inside = ["..", "old", "guide.md", "读者来信.md"]
        let keys: [(String, [String])] = [
            ("do", ["docs"]), ("do\u{2006}c", ["docs"]), ("do\u{2006}c\u{2006}s", ["docs"]),
            ("do\u{2006}c\u{2006}s/", inside), ("docs/", inside), ("docs/\u{2006}g", ["guide.md"]), ("docs/gu", ["guide.md"]),
        ]
        // 打得快的，理好的那一下不来
        for keys in [keys, keys.filter { $0.0 != "docs/" }] {
            var editor = Editor("[甲](|)")
            editor.type("./")
            for (letters, titles) in keys {
                XCTAssertEqual(editor.compose(letters), titles, letters)
                guard letters.contains("/") else { continue }
                var other = Editor("[甲](|)")
                other.type("./")
                other.compose(letters)
                try other.choose("guide.md")
                XCTAssertEqual(other.marked, "[甲](./docs/guide.md|)", letters)
            }
            XCTAssertEqual(editor.loads, 3, "`.`、`/`、`docs/` 各一次")
        }
        // 上屏以后往左挪了光标再选，右边那个字也是刚打的
        var editor = Editor("[甲](|)")
        editor.type("./")
        editor.compose("docs/gu")
        editor.commit()
        XCTAssertEqual(editor.move(-1), ["guide.md"])
        try editor.choose("guide.md")
        XCTAssertEqual(editor.marked, "[甲](./docs/guide.md|)")
    }

    /// 标题读得比打字慢，到的时候已经没有对得上的：往回删照样出来，和读得快时一样。删来删去要的是同一份，不重新去读。
    func testDeletingBringsItBackWithoutLoadingAgain() {
        var editor = Editor("[甲](|)")
        editor.isSlow = true
        editor.type("#第三")
        editor.arrive()
        XCTAssertNil(editor.titles)
        XCTAssertEqual(editor.delete(), ["第一章", "第二章"])
        editor = Editor("[甲](|)")
        editor.type("##第一章abcdef")
        XCTAssertNil(editor.titles)
        let loads = editor.loads
        XCTAssertEqual(editor.delete(6), ["第一章", "第一章"])
        XCTAssertEqual(editor.loads, loads)
    }

    /// 从来没列出来过的，往回删也不冒出来：打了 `www.` 又删掉的人在写网址。
    func testDeletingAWebAddressDoesNotOpenIt() {
        var editor = Editor("[甲](|)")
        editor.names = ["weekly.md"]
        XCTAssertNil(editor.type("www."))
        XCTAssertNil(editor.delete(3))
        XCTAssertEqual(editor.marked, "[甲](w|)")
    }

    /// 文件名里有空格，照着名字打的人不会先想到 `%20`。
    func testNamesWithSpaces() throws {
        var editor = Editor("[甲](|)")
        editor.names = ["2024 年总结.md", "2024-10.md"]
        XCTAssertEqual(editor.type("./2024"), ["2024 年总结.md", "2024-10.md"])
        XCTAssertEqual(editor.type(" "), ["2024 年总结.md"])
        XCTAssertEqual(editor.type("年"), ["2024 年总结.md"])
        XCTAssertNil(editor.type("x"))
        XCTAssertEqual(editor.delete(3), ["2024 年总结.md", "2024-10.md"])
        editor.type(" ")
        try editor.choose("2024 年总结.md")
        XCTAssertEqual(editor.marked, "[甲](./2024%20年总结.md|)")
        // 选好以后写标题、接着写正文，不再出来
        XCTAssertNil(editor.type(" \"第 2.1 节"))
    }

    /// 打完把光标往回挪了再选：刚打的字落在光标后面的也换掉，原来就有的旧地址留着。
    func testChoosingAfterMovingBack() throws {
        for (marked, expected) in [("[甲](|)", "[甲](./README.md|)"), ("[甲](|old.md)", "[甲](./README.md|old.md)")] {
            var editor = Editor(marked)
            editor.type("./READ")
            XCTAssertEqual(editor.move(-2), ["README.md", "release-notes.md"])
            try editor.choose("README.md")
            XCTAssertEqual(editor.marked, expected)
        }
    }

    /// 删掉文件夹后面的 `/`，接着找这个名字，名字以什么字结尾都一样。
    func testDeletingTheSlashAfterAnyName() throws {
        for name in ["docs", "笔记（旧）", "🚀"] {
            var session = LinkCompletion.Session()
            func place(_ address: String) throws -> LinkCompletion.Place {
                try XCTUnwrap(LinkCompletion.place(in: "[甲](\(address)" as NSString, caret: 4 + address.utf16.count))
            }
            XCTAssertEqual(session.step(after: .inserted("/"), at: try place("./\(name)/")), .load)
            XCTAssertEqual(session.step(after: .deleted, at: try place("./\(name)")), .load, name)
        }
    }

    /// 拼音键盘上整串一起上屏的路径：列表开着就换到新的文件夹接着筛，没开的照旧不出来。
    func testAPathCommittedAtOnceKeepsListing() {
        var editor = Editor("[甲](|)")
        editor.type("./")
        editor.insert("docs/gu")
        XCTAssertEqual(editor.titles, ["guide.md"])
        editor.insert("ide.md#第")
        XCTAssertNil(editor.titles, "这篇没有标题")
        var closed = Editor("[甲](|)")
        closed.insert("docs/gu")
        XCTAssertNil(closed.titles)
    }

    /// 打着字就地筛。筛到一个不剩就收起，接着打也不再出来；删回来有对得上的又出来（VS Code 默认不出来，要按 ⌃Space，触屏上没有）。
    func testTypingFiltersAndDeletingBringsItBack() {
        var editor = Editor("[甲](|)")
        XCTAssertEqual(editor.type("./re"), ["release-notes.md", "README.md"])
        XCTAssertEqual(editor.type("a"), ["README.md", "release-notes.md"])
        XCTAssertNil(editor.type("x"))
        XCTAssertNil(editor.type("d"), "再打也不出来")
        XCTAssertNil(editor.delete(), "还是对不上")
        XCTAssertEqual(editor.delete(), ["README.md", "release-notes.md"])
        XCTAssertEqual(editor.delete(3), all, "删到 `/` 后面，全列出来")
        XCTAssertNil(editor.delete(), "`/` 也删了")
        XCTAssertNil(editor.delete())
        // 从来没列出来过的，删的时候不冒出来
        editor = Editor("[甲](read|)")
        XCTAssertNil(editor.delete())
        editor = Editor("[甲](没有/x|)")
        XCTAssertNil(editor.delete(3))
    }

    /// 名字里带 `-` 的，删一个字不会收起；日期打到一半也照样筛。VS Code 把 `-` 后面当成新词，这两处都不对，不照抄。
    func testNamesWithHyphens() {
        var editor = Editor("[甲](|)")
        XCTAssertEqual(editor.type("./release-n"), ["release-notes.md"])
        XCTAssertEqual(editor.delete(), ["release-notes.md"])
        editor = Editor("[甲](|)")
        XCTAssertEqual(editor.type("./2026-"), ["2026-11-03.md", "2026-12-25.md"])
        XCTAssertEqual(editor.type("12"), ["2026-12-25.md"])
    }

    /// 按 Esc 关掉以后，打字、删字都不再出来，再打那三个字才出来。
    func testClosedByHandStaysClosed() {
        var editor = Editor("[甲](|)")
        editor.type("./re")
        editor.escape()
        XCTAssertNil(editor.type("a"))
        XCTAssertNil(editor.delete(2))
        XCTAssertNil(editor.delete())
        XCTAssertEqual(editor.type("docs/"), ["..", "old", "guide.md", "读者来信.md"])
    }

    /// 删掉 `/`：前面是个词就接着找它，不是词就收起。全删光了不留着。
    func testDeletingASlash() {
        var editor = Editor("[甲](|)")
        editor.type("docs/")
        XCTAssertEqual(editor.delete(), ["docs"])
        XCTAssertEqual(editor.delete(3), ["docs", "读书笔记.md"])
        XCTAssertNil(editor.delete(), "地址里什么都没有了")
        for start in ["./", "#", "##"] {
            editor = Editor("[甲](|)")
            editor.type(start)
            XCTAssertNil(editor.delete(), start)
        }
    }

    /// 选文件夹、「..」，接着列那里面的。选文件就收起，接着打 `#` 列它的标题。
    func testChoosing() throws {
        var editor = Editor("见[甲](|)。")
        editor.type("./d")
        try editor.choose("docs")
        XCTAssertEqual(editor.titles, ["..", "old", "guide.md", "读者来信.md"])
        try editor.choose("old")
        XCTAssertEqual(editor.titles, ["..", "guide.md"])
        try editor.choose("..")
        XCTAssertEqual(editor.marked, "见[甲](./docs/|)。")
        XCTAssertEqual(editor.titles, ["..", "old", "guide.md", "读者来信.md"])
        try editor.choose("old")
        try editor.choose("guide.md")
        XCTAssertEqual(editor.marked, "见[甲](./docs/old/guide.md|)。")
        XCTAssertNil(editor.titles)
        XCTAssertNil(editor.delete(), "选好了的，删字不冒出来")
        editor = Editor("[甲](|)")
        editor.type("./")
        try editor.choose("空")
        XCTAssertEqual(editor.marked, "[甲](./空/|)")
        XCTAssertEqual(editor.titles, [".."], "空文件夹里只有回去的")
        try editor.choose("..")
        XCTAssertEqual(editor.marked, "[甲](./|)")
        XCTAssertEqual(editor.titles, all)
        editor = Editor("[甲](|)")
        editor.type("##二")
        try editor.choose("第二章")
        XCTAssertEqual(editor.marked, "[甲](#第二章|)")
    }

    /// 光标在打的字里挪，照它左边的筛；出了这一截、去了别处就收起，回来也不再出来。
    func testMovingTheCaret() {
        var editor = Editor("[甲](|)后面")
        editor.type("./read")
        XCTAssertEqual(editor.move(-2), ["release-notes.md", "README.md"])
        XCTAssertEqual(editor.move(2), ["README.md", "release-notes.md"])
        XCTAssertNil(editor.move(1), "右括号外面")
        XCTAssertNil(editor.move(-1))
        XCTAssertNil(editor.type("m"))
        editor = Editor("[甲](|)后面")
        editor.type("docs/")
        XCTAssertNil(editor.move(-1), "`/` 前面是另一层")
        // 两个链接挨着，不会串
        editor = Editor("[甲](|)[乙](./re)")
        editor.type("./")
        XCTAssertNil(editor.move(9))
    }

    /// 一下上屏一串，看最后一个字。
    func testInsertingSeveralAtOnce() {
        var editor = Editor("[甲](|)")
        editor.insert("读书")
        XCTAssertNil(editor.titles)
        editor = Editor("[甲](|)")
        editor.insert("docs/")
        XCTAssertEqual(editor.titles, ["..", "old", "guide.md", "读者来信.md"])
        editor.insert("读者")
        XCTAssertEqual(editor.titles, ["读者来信.md"])
        editor.insert("来信.md")
        XCTAssertEqual(editor.titles, ["读者来信.md"])
        editor.insert(")。")
        XCTAssertNil(editor.titles)
    }

    /// 往上一级：点还没打完时列表留着不动，打了 `/` 换成上一级的。VS Code 拿点去筛，会收起再弹出来。根文件夹上面是各个根文件夹和散文件，再往上没有了。
    func testParentFolder() {
        var editor = Editor("[甲](|)")
        XCTAssertEqual(editor.type(".."), all)
        XCTAssertEqual(editor.type("/"), ["库", "散.md"])
        XCTAssertNil(editor.type("../"), "上面没有了")
        XCTAssertEqual(editor.delete(), ["库", "散.md"], "删回来又有了")
        editor = Editor("[甲](|)")
        XCTAssertEqual(editor.type("docs/../"), all)
    }
}
