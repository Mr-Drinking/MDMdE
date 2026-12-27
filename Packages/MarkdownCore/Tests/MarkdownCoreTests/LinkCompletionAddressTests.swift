// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 补全写进去的地址，拿预览的解析（`Web/Preview/dist/links.js`）和断链检查真跑一遍：得是个链接，指的就是选中的那个。
#if canImport(JavaScriptCore)
import XCTest
@testable import MarkdownCore

final class LinkCompletionAddressTests: XCTestCase {
    private static let repository = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardizedFileURL
    private let analyzer = LinkAnalyzer(script: repository.appending(path: "Web/Preview/dist/links.js"))

    /// 选中 `item` 以后整篇变成什么样。
    private func choose(_ item: (LinkCompletion.Place) -> LinkCompletion.Item, in marked: String) throws -> String {
        let parts = marked.components(separatedBy: "|光标|"), text = parts.joined() as NSString
        let place = try XCTUnwrap(LinkCompletion.place(in: text, caret: parts[0].utf16.count), marked)
        let edit = LinkCompletion.edit(choosing: item(place), at: place)
        return text.replacingCharacters(in: edit.replaceRange, with: edit.replacement)
    }

    private static let names = [
        "读书笔记.md", "2024 年总结.md", "a(1).md", "a)1.md", "a(1.md", "C# 笔记.md", "为什么?.md", "100%.md", "100%25.md", "a&b.md", "a&copy;b.md", "a<b>.md", "<尖>.md",
        #"a\b.md"#, "a[b].md", "a]b.md", "*星*.md", "a_b_.md", "a|b.md", "a`b`.md", "价格$5$.md", "美元$.md", "it's.md", #""引".md"#, "~~删~~.md", "🚀 火箭.md", "cafe\u{301}.md",
        " 前空格.md", "\u{3000}全角空格.md", "a\tb.md", "第一章：开始（上）.md", "没有扩展名", "图 (2).png", "a.b.c.md", "-.md", "+1.md", "#开头.md", "‘弯’.md", "末尾是全角空格\u{3000}", "\u{FEFF}零宽\u{200B}",
        "@收件箱", "甲@乙", "[归档]", "[归档] 2", "user:密码@主机".replacingOccurrences(of: ":", with: "："),
    ]

    /// 文件名里什么怪字都有，写在哪种地方都不断、不指到别处去。
    func testChosenFilesAreGoodLinks() async throws {
        let places = [
            "见[甲](./|光标|)。", "[甲](/文/|光标|)", "[甲](<./|光标|>)", "![图](./|光标|)", "[标签]: ./|光标|\n\n见[标签]。", #"<a href="./|光标|">甲</a>"#, "<a href='./|光标|'>甲</a>",
            "落单的`和$x，后面[甲](./|光标|)", "**粗[甲](./|光标|)体**",
            // 只打了一个点，选中以后名字就在地址的开头
            "[甲](.|光标|)", "[甲](<.|光标|>)", "[标签]: .|光标|\n\n见[标签]。",
            "| 甲 | 乙 |\n| --- | --- |\n| [甲](./|光标|) | x |",
            // 写全的
            "[甲](Local://库/文/|光标|)",
        ]
        for name in Self.names {
            for marked in places {
                let path = "库/文/" + name, document = "库/文/稿.md"
                let text = try choose({ LinkCompletion.items(for: [path], folders: [], at: $0, in: document).last! }, in: marked)
                let result = await analyzer.analysis(of: text), analysis = try XCTUnwrap(result)
                let report = await LinkCheck.report(
                    on: analysis, of: text, at: document, files: [document, path], folders: ["库", "库/文"], settings: SettingsMap(),
                    presence: { Dictionary(uniqueKeysWithValues: $0.map { ($0, .absent) }) }, analyses: { _ in [:] }
                )
                XCTAssertEqual(Backlinks.links(to: path, in: analysis, at: document, text: text, files: [document, path], folders: ["库", "库/文"]).count, 1, text)
                XCTAssertTrue(report.broken.isEmpty && report.unchecked == 0, text)
            }
        }
    }

    /// 写全的路径，根文件夹名正好在网址里写主机名的地方：什么怪字都不能丢、不能变。`<…>` 这样写的也点得开。
    func testFullAddressesSurviveTheParser() async throws {
        for name in Self.names {
            let target = "iCloud:\(name)/\(name)", address = LinkAddress.encoded(WorkspacePath.displayPath(of: target))
            for text in ["见[甲](\(address))。", "[甲](<\(address)>)", "<\(address)>", "[标签]: \(address)\n\n见[标签]。", #"<a href="\#(address)">甲</a>"#] {
                let result = await analyzer.analysis(of: text), links = try XCTUnwrap(result).links
                XCTAssertEqual(links.map { LinkDestination(href: $0.href, in: "库/稿.md") }, [.path(target, fragment: nil)], text)
                XCTAssertEqual(links.map { ($0.length > 0) }, [true], text)
                XCTAssertEqual(Backlinks.links(to: target, in: try XCTUnwrap(result), at: "库/稿.md", text: text, files: [target], folders: []).count, 1, text)
            }
        }
    }

    /// 从别的文件夹、从散文件选过去的，文件夹名也是怪的。
    func testChosenFilesInOtherFoldersAreGoodLinks() async throws {
        let targets: [LinkCompletion.Target] = [.init(kind: .heading(1), title: "一 二", id: "一-二"), .init(kind: .anchor, title: "a b\"c", id: "a b\"c")]
        let body = "# 一 二\n\n<a id='a b\"c'></a>\n"
        let bodyResult = await analyzer.analysis(of: body), bodyAnalysis = try XCTUnwrap(bodyResult)
        for (document, path) in [
            ("库/文 (1)/深/稿.md", "库/文 (1)/a#b.md"), ("库/稿.md", "库/100% 对/深/a.md"), ("散.md", "库/深/a b.md"), ("iCloud:散.md", "iCloud:库/a.md"),
            ("External:资 料/甲/稿.md", "External:资 料/乙/a.md"), ("库 (1)/深/稿.md", "日 记#/a?.md"), ("iCloud:库/稿.md", "iCloud:散 (2).md"),
        ] {
            for index in targets.indices {
                let text = try choose({ LinkCompletion.items(for: targets, in: path, at: $0, from: document)[index] }, in: "[甲](##|光标|)")
                let result = await analyzer.analysis(of: text), analysis = try XCTUnwrap(result)
                let report = await LinkCheck.report(
                    on: analysis, of: text, at: document, files: [document, path], folders: [], settings: SettingsMap(),
                    presence: { Dictionary(uniqueKeysWithValues: $0.map { ($0, .absent) }) }, analyses: { _ in [path: bodyAnalysis] }
                )
                XCTAssertEqual(analysis.links.count, 1, text)
                XCTAssertTrue(report.broken.isEmpty && report.unchecked == 0, "\(document)：\(text)")
            }
        }
    }

    /// 列出来的标题都跳得到，名字、级别看得明白；没有字、跳不到的不列。
    func testHeadingsThatCanBeReached() async throws {
        let text = """
        # 第一章：开始（上） #

        ## Q & A

        ## Q & A

        ## 😀

        下划线式
        ---

        > ### 引用里的

        - ## 列表里的

        > 2024 年计划
        > ---

        - 3 月
          ===

        ##

        ##

        ```
        # 代码里的
        ```

        ### `代码` 与 **粗体**

        <h2 id="HTML里的">标题</h2><a name="旧锚点"></a><a id="旧锚点"></a>
        """
        let result = await analyzer.analysis(of: text), analysis = try XCTUnwrap(result)
        let targets = LinkCompletion.targets(in: text, analysis)
        XCTAssertEqual(targets.map { "\($0.kind) \($0.title) #\($0.id)" }, [
            "heading(1) 第一章：开始（上） #第一章开始上", "heading(2) Q & A #q--a", "heading(2) Q & A #q--a-1", "heading(2) 下划线式 #下划线式",
            "heading(3) 引用里的 #引用里的", "heading(2) 列表里的 #列表里的", "heading(2) 2024 年计划 #2024-年计划", "heading(1) 3 月 #3-月",
            // 没有字的标题不列
            "heading(3) `代码` 与 **粗体** #代码-与-粗体", "anchor HTML里的 #HTML里的", "anchor 旧锚点 #旧锚点",
        ])
        let place = try XCTUnwrap(LinkCompletion.place(in: "[甲](#)", caret: 5))
        for item in LinkCompletion.items(for: targets, in: "库/稿.md", at: place, from: "库/稿.md") {
            XCTAssertTrue(analysis.reaches(item.insertion), item.insertion)
        }
    }
}
#endif
