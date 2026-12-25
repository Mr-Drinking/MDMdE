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

    /// 引用、脚注里的不列，和列表标记写在同一行的也不列；列表里单独起一行的照列。
    func testWhichHeadingsAreListed() {
        let text = "# 甲\n> ## 引用里\n\n- ## 同一行\n\n  ## 另起一行\n    - 乙\n\n      ### 深的\n\n[^a]: # 脚注\n\n      # 脚注里\n\n丙\n---\n    # 缩进代码\n"
        XCTAssertEqual(OutlineScanner.headings(in: text), [
            Heading(level: 1, title: "甲", line: 0), Heading(level: 2, title: "另起一行", line: 5), Heading(level: 3, title: "深的", line: 8), Heading(level: 2, title: "丙", line: 14),
        ])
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

    // MARK: 拷贝、删掉一节

    private func lines(of title: String, withSubsections: Bool, in text: String) throws -> Range<Int> {
        let (tree, headings) = tree(text)
        let index = try XCTUnwrap(headings.firstIndex { $0.title == title }, title)
        return tree.lines(of: index, withSubsections: withSubsections, lineCount: OutlineSection.lineCount(of: text))
    }

    private let book = """
        开头

        # 书名
        简介

        ## 第一章
        一

        ### 示例
        例

        ## 第二章
        二
        """

    func testASectionRunsToTheNextHeading() throws {
        // 每一行：标题，只有自己那几行，连同下级
        for (title, own, all) in [("书名", 2..<5, 2..<13), ("第一章", 5..<8, 5..<11), ("示例", 8..<11, 8..<11), ("第二章", 11..<13, 11..<13)] {
            XCTAssertEqual(try lines(of: title, withSubsections: false, in: book), own, title)
            XCTAssertEqual(try lines(of: title, withSubsections: true, in: book), all, title)
        }
        // 末尾的换行后面没有字，不算一行；空标题、只有一行的也至少有一行
        XCTAssertEqual(try lines(of: "第二章", withSubsections: true, in: book + "\n"), 11..<13)
        XCTAssertEqual(try lines(of: "尾", withSubsections: false, in: "# 尾"), 0..<1)
        XCTAssertEqual(OutlineSection.lineCount(of: "一\r\n二\r\n"), 2)
        XCTAssertEqual(OutlineSection.lineCount(of: "一\n\n"), 2)
    }

    func testRemovingASectionLeavesEverythingElseAlone() throws {
        let chapter = try lines(of: "第一章", withSubsections: false, in: book)
        XCTAssertEqual(OutlineSection.source(of: chapter, in: book), "## 第一章\n一\n\n")
        for (title, all, left) in [
            ("第一章", false, "开头\n\n# 书名\n简介\n\n### 示例\n例\n\n## 第二章\n二"),
            ("第一章", true, "开头\n\n# 书名\n简介\n\n## 第二章\n二"), ("书名", true, "开头\n\n"),
        ] {
            let removal = OutlineSection.removal(of: try lines(of: title, withSubsections: all, in: book), from: book)
            XCTAssertEqual(removal.text, left)
            XCTAssertEqual((book as NSString).replacingCharacters(in: removal.edit.oldRange, with: ""), left, "改动的地方")
        }
    }

    /// 同名的按先后编号，删掉前面一个，后面的号都往前挪：收起的还得是原来那几个。
    func testCollapsedHeadingsSurviveRemovingATwin() throws {
        let text = "## 小结\n### 甲\n## 小结\n### 乙\n## 小结\n### 丙\n"
        let (old, headings) = tree(text)
        func left(removing title: Int, collapsed: [Int]) -> [String] {
            let lines = old.lines(of: title, withSubsections: true, lineCount: OutlineSection.lineCount(of: text))
            let new = OutlineSection.removal(of: lines, from: text).text
            let keys = old.collapsed(Set(collapsed.map { old.keys[$0] }), afterRemoving: lines, in: tree(new).tree)
            return rows(new, collapsed: keys)
        }
        XCTAssertEqual(headings.count, 6)
        XCTAssertEqual(left(removing: 0, collapsed: [0]), ["小结", "·乙", "小结", "·丙"], "收起的就是删掉的")
        XCTAssertEqual(left(removing: 0, collapsed: [2]), ["小结", "小结", "·丙"])
        XCTAssertEqual(left(removing: 2, collapsed: [0, 4]), ["小结", "小结"])
    }
}

/// 删掉一节以前，照预览认的标题核对。跑的是仓库里提交的 `Web/Preview/dist/links.js`。
#if canImport(JavaScriptCore)
final class OutlineRemovalTests: XCTestCase {
    private static let repository = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardizedFileURL
    private let analyzer = LinkAnalyzer(script: repository.appending(path: "Web/Preview/dist/links.js"))

    private func removal(_ lines: Range<Int>, _ text: String) async -> String? {
        await OutlineSection.checkedRemoval(of: lines, from: text) { [analyzer] in await analyzer.analysis(of: $0)?.headings }?.text
    }

    /// 长按 `title` 点「删除章节」（`all`：及其子章节）以后的全文，不让删为 nil。
    private func remove(_ title: String, all: Bool = false, from text: String) async throws -> String? {
        let headings = OutlineScanner.headings(in: text)
        let index = try XCTUnwrap(headings.firstIndex { $0.title == title }, title)
        return await removal(OutlineTree(headings).lines(of: index, withSubsections: all, lineCount: OutlineSection.lineCount(of: text)), text)
    }

    func testOrdinarySectionsCanBeRemoved() async throws {
        let text = "---\ntags: 一\n---\n# 甲\n一\n\n```sh\n# 注释\n```\n\n> # 引用里的\n\n## 乙\n二\n\n#\n\n丙\n===\n三"
        let cases: [(title: String, all: Bool, left: String)] = [
            ("甲", false, "---\ntags: 一\n---\n## 乙\n二\n\n#\n\n丙\n===\n三"), ("甲", true, "---\ntags: 一\n---\n#\n\n丙\n===\n三"),
            ("乙", false, "---\ntags: 一\n---\n# 甲\n一\n\n```sh\n# 注释\n```\n\n> # 引用里的\n\n#\n\n丙\n===\n三"),
            ("丙", true, "---\ntags: 一\n---\n# 甲\n一\n\n```sh\n# 注释\n```\n\n> # 引用里的\n\n## 乙\n二\n\n#\n\n"),
        ]
        for (title, all, left) in cases {
            for newline in ["\n", "\r\n"] {
                let result = try await remove(title, all: all, from: text.replacingOccurrences(of: "\n", with: newline))
                XCTAssertEqual(result, left.replacingOccurrences(of: "\n", with: newline), title)
            }
        }
    }

    /// 代码、注释里的 `#` 不是标题，跟着它在的那一节走；列表项同一行开的围栏后面，标题一个不漏。
    func testCodeAndCommentsBelongToTheirSection() async throws {
        let fence = "# 安装\n1. ```bash\n   # 注释\n   npm i\n   ```\n2. 完成\n\n# 用法\n很多字\n\n# 许可证\nMIT\n"
        let comment = "# 甲\n<!--\n# 旧版\n旧文\n-->\n正文\n\n# 乙\n二\n"
        XCTAssertEqual(OutlineScanner.headings(in: fence).map(\.title), ["安装", "用法", "许可证"])
        XCTAssertEqual(OutlineScanner.headings(in: comment).map(\.title), ["甲", "乙"])
        for (title, text, left) in [
            ("安装", fence, "# 用法\n很多字\n\n# 许可证\nMIT\n"), ("甲", comment, "# 乙\n二\n"), ("乙", comment, "# 甲\n<!--\n# 旧版\n旧文\n-->\n正文\n\n"),
            // 行首没有收尾的 `$$`、`\\[` 不是公式，后面的标题认得出来
            ("价格", "# 价格\n$$100一张，不退\n\n# 地址\n某处\n", "# 地址\n某处\n"), ("价格", "# 价格\n\\[1\\] 说明\n\n# 地址\n某处\n", "# 地址\n某处\n"),
        ] {
            let result = try await remove(title, all: true, from: text)
            XCTAssertEqual(result, left, title)
        }
    }

    /// 预览认得和大纲不一样、删完以后别的标题多了少了、认不出来，都不删。
    func testNothingIsRemovedWhenThePreviewDisagrees() async throws {
        typealias Heading = LinkAnalysis.Heading
        let text = "# 甲\n一\n# 乙\n二\n# 丙\n", first = 0..<2
        let all = [0, 2, 4].map { Heading(line: $0, isNested: false) }, rest = [0, 2].map { Heading(line: $0, isNested: false) }
        func removal(_ before: [Heading]?, _ after: [Heading]?) async -> String? {
            let removal = await OutlineSection.checkedRemoval(of: first, from: text) { $0 == text ? before : after }
            return removal?.text
        }
        let agreed = await removal(all, rest)
        XCTAssertEqual(agreed, "# 乙\n二\n# 丙\n")
        let disagreements: [([Heading]?, [Heading]?)] = [
            (nil, rest), (all, nil), (Array(all.dropFirst()), rest), ([all[0], Heading(line: 1, isNested: false)] + all[1...], rest), (all, Array(rest.dropLast())), (all, rest + rest),
        ]
        for (before, after) in disagreements {
            let result = await removal(before, after)
            XCTAssertNil(result, "\(String(describing: before)) \(String(describing: after))")
        }
        // 头一行的 `$$` 没配上；中间一节没了，它就和「字 $$」配上，「二」成了公式里的字
        let formula = "$$ 甲\n# 一\n$$ 后\n# 二\n字 $$\n# 三\n"
        XCTAssertEqual(OutlineScanner.headings(in: formula).map(\.title), ["一", "二", "三"])
        let swallowed = try await remove("一", from: formula), last = try await remove("三", from: formula)
        XCTAssertNil(swallowed)
        XCTAssertEqual(last, "$$ 甲\n# 一\n$$ 后\n# 二\n字 $$\n")
    }

    /// 上面一段后面没有空行、下面是下划线式标题：接上去会并成一个标题，或者并进引用里。中间留一个空行，换行符照原来的。
    func testTheNextUnderlinedHeadingStaysAHeading() async throws {
        for above in ["一段字", "> 引用", "> [!NOTE]\n> 提示", "- 列表"] {
            for newline in ["\n", "\r\n"] {
                func text(_ middle: String) -> String { "# 甲\n\(above)\n\(middle)丙\n===\n三\n".replacingOccurrences(of: "\n", with: newline) }
                let result = try await remove("乙", from: text("## 乙\n二\n\n"))
                XCTAssertEqual(result, text("\n"), above)
                // 本来就有空行的不多加
                let spaced = try await remove("乙", from: text("\n## 乙\n二\n\n"))
                XCTAssertEqual(spaced, text("\n"), above)
            }
        }
    }

    /// 随便拼的文稿，删掉随便哪一节：让删的，预览里别的标题一个不多、一个不少，字也只少了那几行。写法平常的都要让删。
    func testRemovingAnySectionKeepsTheOtherHeadings() async throws {
        var random = SeededGenerator(seed: 20_261_225)
        let plain = ["# 一", "## 二", "### 三", "二级\n---", "一级\n===", "字", "- 列表", "> 引用", "", "", "```\n# 代码\n```", "| a |\n| - |", "#"]
        let odd = ["    # 缩进", "1. ```sh\n   # 代码\n   ```", "$$100", "$$\n# 公式\n$$", "<!--", "-->", "> # 引用里", "- # 列表里", "<div>", "</div>", "```"]
        var refused = 0, removed = 0
        for round in 0..<300 {
            let isPlain = round % 3 == 0, pieces = isPlain ? plain : plain + odd
            // 平常的写法每样之间空一行，不会接在一起
            let text = (0..<Int.random(in: 1...12, using: &random)).map { _ in pieces.randomElement(using: &random)! }
                .joined(separator: isPlain ? "\n\n" : "\n")
            let headings = OutlineScanner.headings(in: text), tree = OutlineTree(headings), found = await analyzer.analysis(of: text)
            let before = try XCTUnwrap(found).headings.map(\.line), source = text as NSString, lines = LineIndex(text: text)
            func words(_ line: Int, _ text: NSString, _ lines: LineIndex) -> String {
                text.substring(from: lines.utf16Offset(forZeroBasedLine: line)).components(separatedBy: "\n")[0]
            }
            for index in headings.indices {
                for all in [false, true] {
                    let section = tree.lines(of: index, withSubsections: all, lineCount: OutlineSection.lineCount(of: text))
                    guard let left = await removal(section, text) else {
                        XCTAssertFalse(isPlain, "平常的写法应能删：\(text.debugDescription) 删 \(section)")
                        refused += 1
                        continue
                    }
                    removed += 1
                    let analysis = await analyzer.analysis(of: left), after = try XCTUnwrap(analysis).headings.map(\.line)
                    let leftSource = left as NSString, leftLines = LineIndex(text: left)
                    XCTAssertEqual(
                        after.map { words($0, leftSource, leftLines) },
                        before.filter { !section.contains($0) }.map { words($0, source, lines) }, "\(text.debugDescription) 删 \(section)"
                    )
                    let gone = OutlineSection.source(of: section, in: text)
                    XCTAssertTrue([0, 1].contains(left.utf16.count + gone.utf16.count - text.utf16.count), "\(text.debugDescription) 删 \(section)")
                }
            }
        }
        XCTAssertGreaterThan(removed, 500)
        XCTAssertLessThan(refused, removed / 20, "两边认得一样，刁钻的写法也很少有不能删的")
    }
}
#endif
