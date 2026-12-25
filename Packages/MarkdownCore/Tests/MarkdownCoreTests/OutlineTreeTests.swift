// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 大纲面板的层级和收起。
final class OutlineTreeTests: XCTestCase {
    private let document = """
        # 书名
        ## 第一章
        ### 示例
        ### 小结
        ## 第二章
        ### 示例
        #### 细节
        # 附录
        """

    private func tree(_ text: String) -> (tree: OutlineTree, headings: [Heading]) {
        let headings = OutlineScanner.headings(in: text)
        return (OutlineTree(headings), headings)
    }

    /// 看得见的各行，每深一层多一个「·」
    private func rows(_ text: String, collapsed: Set<String> = []) -> [String] {
        let (tree, headings) = tree(text)
        return tree.visibleRows(collapsed: collapsed).map {
            String(repeating: "·", count: $0.depth) + headings[$0.index].title
        }
    }

    /// 标题的记号。`path` 是从最外层到它的各级标题
    private func key(_ path: [String], in text: String) throws -> String {
        var nodes = tree(text).tree.roots
        var found: OutlineNode?
        for title in path {
            found = nodes.first { $0.heading.title == title }
            nodes = found?.children ?? []
        }
        return try XCTUnwrap(found, path.joined(separator: "/")).key
    }

    func testEachHeadingHangsUnderTheNearestHigherOne() {
        XCTAssertEqual(
            rows(document),
            ["书名", "·第一章", "··示例", "··小结", "·第二章", "··示例", "···细节", "附录"]
        )
        XCTAssertEqual(rows("没有标题"), [])
    }

    /// 跳级只深一层；开头不是一级标题的，后面更高的标题和它并列。
    func testSkippedLevelsIndentOnlyOnce() {
        XCTAssertEqual(rows("# 甲\n### 乙\n###### 丙\n## 丁\n"), ["甲", "·乙", "··丙", "·丁"])
        XCTAssertEqual(rows("### 甲\n## 乙\n### 丙\n# 丁\n"), ["甲", "乙", "·丙", "丁"])
    }

    func testCollapsingHidesEverythingBelowAndExpandingBringsItBack() throws {
        let chapter = try key(["书名", "第二章"], in: document)
        XCTAssertEqual(rows(document, collapsed: [chapter]), ["书名", "·第一章", "··示例", "··小结", "·第二章", "附录"])
        let book = try key(["书名"], in: document)
        XCTAssertEqual(rows(document, collapsed: [chapter, book]), ["书名", "附录"])
        // 外层展开以后，里面收起的还收着
        XCTAssertEqual(rows(document, collapsed: [chapter]).last { $0.hasPrefix("·") }, "·第二章")
    }

    /// 只收起点到的那一个：别处同名的、同一个上级下面重名的都不动。
    func testSameTitlesCollapseSeparately() throws {
        let example = try key(["书名", "第二章", "示例"], in: document)
        XCTAssertEqual(
            rows(document.replacingOccurrences(of: "### 小结", with: "#### 细节"), collapsed: [example]),
            ["书名", "·第一章", "··示例", "···细节", "·第二章", "··示例", "附录"]
        )
        let twins = "## 日记\n### 早\n## 日记\n### 晚\n"
        XCTAssertEqual(rows(twins, collapsed: [try key(["日记"], in: twins)]), ["日记", "日记", "·晚"])
    }

    /// 收起一章，再改别处：在前面加字、加一节，改书名，最前面补一个书名，这一章都还收着；改了它自己的字就回到展开。
    func testCollapsedHeadingsSurviveEditsElsewhere() throws {
        let chapter = try key(["书名", "第二章"], in: document)
        let inserted = document.replacingOccurrences(of: "## 第一章", with: "多一段字\n\n## 序章\n### 示例\n## 第一章")
        XCTAssertEqual(
            rows(inserted, collapsed: [chapter]),
            ["书名", "·序章", "··示例", "·第一章", "··示例", "··小结", "·第二章", "附录"]
        )
        XCTAssertEqual(
            rows(document.replacingOccurrences(of: "# 书名\n", with: "# 新书名\n"), collapsed: [chapter]),
            ["新书名", "·第一章", "··示例", "··小结", "·第二章", "附录"]
        )
        let untitled = "## 第一章\n### 甲\n## 第二章\n### 乙\n"
        let second = try key(["第二章"], in: untitled)
        XCTAssertEqual(rows("# 书名\n" + untitled, collapsed: [second]), ["书名", "·第一章", "··甲", "·第二章"])

        let renamed = document.replacingOccurrences(of: "第二章", with: "第二章（改）")
        XCTAssertEqual(rows(renamed, collapsed: [chapter]), rows(renamed))
    }

    /// 分隔线和下一行对齐：下一行更靠外就往左退，收起以后按看得见的下一行算。
    func testSeparatorsLineUpWithTheNextVisibleRow() throws {
        func outdents(_ collapsed: Set<String> = []) -> [String] {
            let (tree, headings) = tree(document)
            let levels = tree.separatorOutdents(collapsed: collapsed)
            return tree.visibleRows(collapsed: collapsed).map { "\(headings[$0.index].title)\(levels[$0.index] ?? -1)" }
        }
        XCTAssertEqual(outdents(), ["书名0", "第一章0", "示例0", "小结1", "第二章0", "示例0", "细节3", "附录0"])
        let chapter = try key(["书名", "第二章"], in: document)
        XCTAssertEqual(outdents([chapter]), ["书名0", "第一章0", "示例0", "小结1", "第二章1", "附录0"])
    }

    /// 「当前位置」收起来以后标在看得见的那一行上，而且那一行一定在列表里。
    func testCurrentHeadingMovesToTheRowThatHidesIt() throws {
        let (tree, headings) = tree(document)
        let detail = try XCTUnwrap(headings.firstIndex { $0.title == "细节" })
        let book = try key(["书名"], in: document)
        let chapter = try key(["书名", "第二章"], in: document)
        let example = try key(["书名", "第二章", "示例"], in: document)
        let choices: [(collapsed: Set<String>, marked: String)] = [
            ([], "细节"), ([example], "示例"), ([chapter, example], "第二章"), ([book, example], "书名"), ([book, chapter, example], "书名"),
        ]
        for (collapsed, marked) in choices {
            let index = tree.visibleIndex(of: detail, collapsed: collapsed)
            XCTAssertEqual(headings[index].title, marked)
            XCTAssertTrue(tree.visibleRows(collapsed: collapsed).contains { $0.index == index }, marked)
        }
        // 收起的是它自己：它那一行还在
        let last = headings.count - 1
        XCTAssertEqual(tree.visibleIndex(of: last, collapsed: [try key(["附录"], in: document)]), last)
    }
}
