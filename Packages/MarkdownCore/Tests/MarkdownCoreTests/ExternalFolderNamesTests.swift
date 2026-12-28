// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 外部文件夹的路径认编号，叫什么另查名字表（ADR-007「路径的显示与输入」）。漏查了，界面上冒出编号，链接、地址栏认不出名字；
/// 写进用户的文稿就救不回来。用到名字表的地方，这里各走一遍。
final class ExternalFolderNamesTests: XCTestCase {
    /// 编号的先后和名字的反过来，照编号排当场就错。
    private let names = ExternalFolderNames(["F0": "资料", "E0": "资料 2", "D0": "资料 10", "C0": "Docs", "B0": "node_modules"])
    private let first = WorkspacePath(.external, ["F0"]), second = WorkspacePath(.external, ["E0"]), tenth = WorkspacePath(.external, ["D0"])
    private let docs = WorkspacePath(.external, ["C0"]), dependency = WorkspacePath(.external, ["B0"])
    /// `别的` 在本机，排在外部的前面：找错了地方，找到的就是它。
    private var roots: [WorkspacePath] { ["别的", first, second, tenth, docs, dependency] }
    private var folders: Set<WorkspacePath> { Set(roots + ["别的/文", first.appending("文"), first.appending("深")]) }
    private var files: Set<WorkspacePath> {
        [
            first.appending("稿.md"), path("深", "稿.md"), path("文", "甲.md"), path("文", "乙.md"), first.appending("图.png"), second.appending("README.md"),
            docs.appending("a b.md"), "别的/文/甲.md", "别的/深/文/乙.md",
        ]
    }

    private func path(_ names: String...) -> WorkspacePath { first.appending(contentsOf: names) }
    private func place(_ marked: String) throws -> LinkCompletion.Place {
        let parts = marked.components(separatedBy: "|")
        return try XCTUnwrap(LinkCompletion.place(in: parts.joined() as NSString, caret: parts[0].utf16.count), marked)
    }

    func testBothWays() {
        XCTAssertEqual(names.shown(path("文", "甲.md")), "External://资料/文/甲.md")
        XCTAssertEqual(names.shown(first).name, "资料")
        XCTAssertEqual(names.path(of: "External://资料/没有.md"), path("没有.md"), "里面有没有不归它管")
        XCTAssertEqual(names.path(of: "External://资料 2"), second)
        for unlisted: ShownPath in ["External://没挂的/甲.md", "External://F0/稿.md"] {
            XCTAssertNil(names.path(of: unlisted))
            XCTAssertNil(names.path(closestTo: unlisted))
        }
        // 反过来，编号不在表里的（移除了，旧页还开着）不写出编号
        XCTAssertEqual(names.shown(WorkspacePath(externalFolder: UUID()).appending("甲.md")), "External://未打开的文件夹/甲.md")
        XCTAssertNil(names.path(of: "External://docs/甲.md"))
        XCTAssertEqual(names.path(closestTo: "External://docs/甲.md"), docs.appending("甲.md"))
        // 本机、iCloud 里的没有名字要查，同名的也不相干
        for path: WorkspacePath in ["资料/甲.md", "iCloud://F0/甲.md", "散.md", WorkspacePath(.external)] {
            XCTAssertEqual(names.path(of: names.shown(path)), path)
            XCTAssertEqual(names.shown(path).address, path.stored)
        }
    }

    /// 写进用户文稿的三处：补全、断链的改法、粘贴「拷贝路径」拷的。
    func testNothingWritesTheIDIntoADocument() throws {
        // 补全
        let listed = LinkCompletion.items(for: [first, second, dependency], folders: folders, names: names, at: try place("[甲](External://|)"), in: "别的/稿.md")
        XCTAssertEqual(listed.map(\.title), ["资料", "资料 2"], "自己就叫 node_modules 的照样不列")
        XCTAssertEqual(listed.map(\.insertion), ["资料/", "资料%202/"])
        for (marked, document) in [("[甲](External://资料/文/|)", "别的/稿.md"), ("[甲](./|)", path("文", "甲.md"))] as [(String, WorkspacePath)] {
            let parent = try XCTUnwrap(LinkCompletion.items(for: [], folders: folders, names: names, at: try place(marked), in: document).first)
            XCTAssertEqual(parent.kind, .parent)
            XCTAssertEqual(parent.source, "资料")
            XCTAssertFalse(parent.insertion.contains("F0"))
        }
        // 断链的改法
        XCTAssertEqual(
            LinkDestination.corrections(
                of: ["External://docs/A%20B.md#节", "External://docs/", "External://资料 2/readme"], files: files, folders: folders, names: names, settings: SettingsMap()
            ),
            ["External://docs/A%20B.md#节": "External://Docs/a%20b.md#节", "External://docs/": "External://Docs/", "External://资料 2/readme": "External://资料%202/README.md"]
        )
        // 粘贴
        let copied = LinkAddress.encoded(names.shown(first.appending("图.png")).address)
        XCTAssertEqual(copied, "External://资料/图.png")
        let edit = FormatToggle.pasteLink(
            to: copied, replacing: NSRange(location: 5, length: 0), in: ParagraphIndex(text: "![图]()"), of: names.shown(path("文", "甲.md"))
        )
        XCTAssertEqual(edit?.replacement, "../图.png")
    }

    /// 链接里写的是名字，写成编号的不认。
    @available(macOS 15, *)
    func testLinksAreReadByName() async {
        for (link, source, expected) in [
            ("External://资料/文/甲", "别的/稿.md", .exact(path("文", "甲.md"))), ("文/甲.md", path("稿.md"), .exact(path("文", "甲.md"))), ("/文/", path("深", "稿.md"), .folder(path("文"))),
            ("External://docs/a b.md", "别的/稿.md", .caseMismatch(actualPath: docs.appending("a b.md"))), ("新稿", path("文", "甲.md"), .missing(suggestedPath: path("文", "新稿.md"))),
            ("External://F0/稿.md", "别的/稿.md", .missing(suggestedPath: nil)),
        ] as [(String, WorkspacePath, LocalLinkMatch)] {
            XCTAssertEqual(LocalLinkMatch.resolve(link, from: source, files: files, folders: folders, names: names), expected, link)
        }

        @Sendable func analysis(_ hrefs: [String]) -> LinkAnalysis {
            LinkAnalysis(links: hrefs.enumerated().map { .init(href: $1, kind: .link, line: 0, start: $0, length: 0) }, anchors: [])
        }
        let hrefs = ["文/甲.md", "External://资料/文/甲.md", "External://F0/文/甲.md"]
        let found = Backlinks.links(to: path("文", "甲.md"), in: analysis(hrefs), at: path("稿.md"), text: "", files: files, folders: folders, names: names)
        XCTAssertEqual(found.map(\.link.href), Array(hrefs.prefix(2)))

        let report = await LinkCheck.report(
            on: analysis(["文/甲.md#没有", "External://docs/a b.md"]), of: "", at: path("稿.md"), files: files, folders: folders, names: names, settings: SettingsMap(),
            presence: { Dictionary(uniqueKeysWithValues: $0.map { ($0, .absent) }) }, analyses: { Dictionary(uniqueKeysWithValues: $0.map { ($0, analysis([])) }) }
        )
        XCTAssertEqual(report.broken.map(\.target), [.path("External://资料/文/甲.md"), .path("External://docs/a b.md")])
        XCTAssertEqual(report.broken.map(\.reason), [.noAnchor("没有"), .wrongCase(actual: "External://Docs/a b.md")])
    }

    /// 地址栏打的也是名字。写开头、不写开头，从正看着的、上次打开的文件夹找起，都一样。
    func testAddressBarReadsNames() {
        func resolve(_ raw: String, from document: WorkspacePath? = nil, last: WorkspacePath? = nil) -> PathResolution {
            PathResolver.resolve(raw, currentDocument: document, lastOpenedFolder: last, roots: roots, documents: files, folders: folders, names: names)
        }
        func suggest(_ raw: String) -> WorkspacePath? {
            PathResolver.suggestedNewDocumentPath(
                from: raw, currentDocument: "别的/文/甲.md", defaultWorkspace: "别的", roots: roots, documents: files, folders: folders, names: names
            )
        }
        for (raw, document, last, expected) in [
            ("External://资料/稿", nil, nil, .document(path("稿.md"))), ("资料/稿.md", nil, nil, .document(path("稿.md"))), ("资料 2", nil, nil, .folder(second)),
            // 不写文件夹叫什么，在各个文件夹里面找
            ("External://文/乙.md", nil, nil, .document(path("文", "乙.md"))), ("文/乙.md", nil, nil, .document(path("文", "乙.md"))),
            // 本机也有一篇：旁边的、同一个文件夹里的、上次打开的文件夹里的先找
            ("文/甲.md", nil, nil, .document("别的/文/甲.md")), ("文/甲.md", path("稿.md"), nil, .document(path("文", "甲.md"))),
            ("文/甲.md", path("深", "稿.md"), nil, .document(path("文", "甲.md"))), ("../文/甲.md", path("深", "稿.md"), nil, .document(path("文", "甲.md"))),
            ("文/甲.md", nil, path("深"), .document(path("文", "甲.md"))),
            ("External://F0/稿.md", nil, nil, .notFound), ("F0/稿.md", nil, nil, .notFound), ("F0", nil, nil, .notFound),
        ] as [(String, WorkspacePath?, WorkspacePath?, PathResolution)] {
            XCTAssertEqual(resolve(raw, from: document, last: last), expected, "\(raw) 从 \(document?.stored ?? last?.stored ?? "起始页")")
        }
        XCTAssertEqual(suggest("External://资料/新稿"), path("新稿.md"))
        XCTAssertEqual(suggest("docs/新稿.md"), docs.appending("新稿.md"))
        XCTAssertNil(suggest("External://F0/新稿.md"))
    }

    /// 列出来的先后照名字，数字按大小，同「文件」App；问在哪儿新建时说的也是名字。
    @available(macOS 15, *)
    func testListedByName() async {
        let documents = [second, tenth, first].map { $0.appending("a.md") }
        XCTAssertEqual(documents.reversed().sortedForListing(names), documents)
        var found: [WorkspacePath] = []
        for await report in TextSearch.reports(for: "字", in: documents.reversed().map { .init(path: $0, text: "字") }, names: names, reading: { _ in nil }) {
            found = report.hits.map(\.path)
        }
        XCTAssertEqual(found, documents)
        XCTAssertEqual(
            FileTreeCreateRules.promptMessage(destination: .folder(second), names: names, defaultName: "未命名", showsLongPressHint: false),
            "在“资料 2”中创建。不填名称则使用“未命名”。"
        )
    }
}
