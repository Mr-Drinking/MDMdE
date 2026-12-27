// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 写全的路径（`iCloud://笔记/甲.md`）：界面上显示、拷贝出来的，粘贴回地址栏就是那一篇；不写开头也找得到；旧写法不认。
final class AddressPathTests: XCTestCase {
    private let roots = ["笔记", "iCloud:笔记", "iCloud:日记", "External:资料", "External:项目"]
    private let documents: Set<String> = [
        "草稿.md", "笔记/同名.md", "笔记/iCloud/甲.md", "iCloud:云草稿.md", "iCloud:笔记/同名.md", "iCloud:日记/今天.md",
        "External:资料/同名.md", "External:资料/手册/安装.markdown", "External:项目/README.md",
    ]
    private let folders: Set<String> = ["笔记", "笔记/iCloud", "iCloud:笔记", "iCloud:日记", "External:资料", "External:资料/手册", "External:项目"]

    private func resolve(_ raw: String, from current: String? = nil) -> PathResolution {
        PathResolver.resolve(
            raw, currentDocument: current, lastOpenedFolder: nil, workspaceNames: roots, documents: documents, folders: folders
        )
    }

    private func suggest(_ raw: String, from current: String? = nil) -> String? {
        PathResolver.suggestedNewDocumentPath(
            from: raw, currentDocument: current, defaultWorkspace: "笔记", workspaceNames: roots, documents: documents, folders: folders
        )
    }

    func testWrittenForms() {
        let forms: [(path: String, shown: String, parent: String, short: String)] = [
            ("草稿.md", "Local://草稿.md", "Local://", "草稿.md"),
            ("笔记", "Local://笔记", "Local://", "笔记"),
            ("笔记/写作/大纲.md", "Local://笔记/写作/大纲.md", "Local://笔记/写作", "写作/大纲.md"),
            ("iCloud:草稿.md", "iCloud://草稿.md", "iCloud://", "草稿.md"),
            ("iCloud:笔记", "iCloud://笔记", "iCloud://", "笔记"),
            ("iCloud:笔记/今天.md", "iCloud://笔记/今天.md", "iCloud://笔记", "今天.md"),
            ("External:资料", "External://资料", "External://", "资料"),
            ("External:资料/a.md", "External://资料/a.md", "External://资料", "a.md"),
        ]
        for form in forms {
            XCTAssertEqual(WorkspacePath.displayPath(of: form.path), form.shown)
            XCTAssertEqual(WorkspacePath.displayParent(of: form.path), form.parent)
            XCTAssertEqual(WorkspacePath.copyablePath(of: form.path, style: .long), form.shown)
            XCTAssertEqual(WorkspacePath.copyablePath(of: form.path, style: .short), form.short)
        }
        XCTAssertEqual(WorkspacePath.displayPath(of: ""), "")
    }

    /// 显示出来的写法原样输入，正看着哪一篇都一样；开头不分大小写，中文键盘的全角冒号也认，扩展名可以不写。
    func testShownPathLeadsBack() {
        for current in [nil, "笔记/同名.md", "iCloud:日记/今天.md", "External:资料/同名.md"] {
            for path in documents.union(folders) {
                let shown = WorkspacePath.displayPath(of: path), inner = shown.split(separator: "://")[1]
                let expected: PathResolution = documents.contains(path) ? .document(path) : .folder(path)
                let head = WorkspacePath.displayScope(of: path).prefix.dropLast(3)
                var inputs = [shown, " \(shown) ", "\(head.uppercased())://\(inner)", "\(head.lowercased())：//\(inner)", "\(head)://\(inner.uppercased())"]
                inputs.append(documents.contains(path) ? String(shown.prefix { $0 != "." }) : shown + "/")
                for input in inputs { XCTAssertEqual(resolve(input, from: current), expected, "\(input)，从\(current ?? "起始页")") }
            }
        }
    }

    /// 从文稿的链接里拷来的也认：编过码，后面带着 `#标题`。名字里真有这些字的先照原样找。
    func testAddressesCopiedOutOfLinksLeadBack() {
        let odd: Set<String> = ["我的 笔记/C# (1).md", "我的 笔记/C%23%20%281%29.md", "我的 笔记/甲.md", "我的 笔记/甲.md#一.md", "iCloud:我的 笔记/100%.md"]
        func resolve(_ raw: String) -> PathResolution {
            PathResolver.resolve(
                raw, currentDocument: nil, lastOpenedFolder: nil, workspaceNames: ["我的 笔记", "iCloud:我的 笔记"], documents: odd, folders: ["我的 笔记", "iCloud:我的 笔记"]
            )
        }
        for (input, expected) in [
            ("Local://我的%20笔记/甲.md", PathResolution.document("我的 笔记/甲.md")), (" Local://我的%20笔记/甲.md#第二章 ", .document("我的 笔记/甲.md")),
            ("iCloud://%E6%88%91%E7%9A%84%20%E7%AC%94%E8%AE%B0/100%25.md", .document("iCloud:我的 笔记/100%.md")), ("Local://我的%20笔记/", .folder("我的 笔记")),
            ("Local://我的 笔记/C# (1).md", .document("我的 笔记/C# (1).md")), ("Local://我的 笔记/C%23%20%281%29.md", .document("我的 笔记/C%23%20%281%29.md")),
            ("Local://我的 笔记/甲.md#一.md", .document("我的 笔记/甲.md#一.md")), ("Local://我的%20笔记/没有.md", .notFound), ("iCloud://我的%20笔记/甲.md", .notFound),
            // 中文键盘打的斜杠是全角的
            ("Local：／／我的 笔记／甲.md", .document("我的 笔记/甲.md")), ("我的 笔记／甲", .document("我的 笔记/甲.md")),
        ] {
            XCTAssertEqual(resolve(input), expected, input)
        }
        let map = SettingsMap(), place = SettingsPlace.about
        XCTAssertEqual(
            PathResolver.resolve(
                LinkAddress.encoded(map.path(to: place)) + "#一", currentDocument: nil, lastOpenedFolder: nil, workspaceNames: [], documents: [], folders: [], settings: map
            ), .settings(place)
        )
    }

    /// 写了开头的只在那一处找，别处有同名的也不算。
    func testPrefixIsNeverIgnored() {
        for input in ["iCloud://草稿.md", "Local://云草稿.md", "External://今天.md", "Local://资料", "iCloud://资料/同名.md"] {
            for current in [nil, "笔记/同名.md", "External:资料/同名.md"] { XCTAssertEqual(resolve(input, from: current), .notFound, input) }
        }
        XCTAssertEqual(resolve("iCloud://今天.md"), .document("iCloud:日记/今天.md"), "可以省掉根文件夹")
        // 一个根文件夹都没有、只散着文稿时也一样
        for (input, expected) in [("Local://草稿.md", PathResolution.document("草稿.md")), ("External://草稿.md", .notFound), ("iCloud://草稿.md", .notFound)] {
            XCTAssertEqual(
                PathResolver.resolve(input, currentDocument: nil, lastOpenedFolder: nil, workspaceNames: [], documents: ["草稿.md"], folders: []),
                expected, input
            )
        }
        for input in ["Local://", "iCloud:///", "External:// "] { XCTAssertEqual(resolve(input), .notFound, input) }
    }

    /// 没写开头的，名字里真有 `#`、`%20` 的先找到，再当链接解开：旁边有 `C.md` 时，`C#.md` 说的不是它。
    func testNamesBesideTheDocumentAreReadLiterallyFirst() {
        let odd: Set<String> = ["笔记/稿.md", "笔记/C.md", "笔记/C#.md", "笔记/a%20b.md", "笔记/a b.md", "日记/甲 乙.md"]
        func resolve(_ raw: String) -> PathResolution {
            PathResolver.resolve(raw, currentDocument: "笔记/稿.md", lastOpenedFolder: nil, workspaceNames: ["笔记", "日记"], documents: odd, folders: ["笔记", "日记"])
        }
        for (input, found) in [("C#.md", "笔记/C#.md"), ("C.md#一", "笔记/C.md"), ("a%20b.md", "笔记/a%20b.md"), ("a b", "笔记/a b.md"), ("../日记/甲%20乙.md#二", "日记/甲 乙.md")] {
            XCTAssertEqual(resolve(input), .document(found), input)
        }
    }

    func testPrefixCanBeLeftOut() {
        let found: [String: PathResolution] = [
            "草稿.md": .document("草稿.md"), "云草稿": .document("iCloud:云草稿.md"), "日记/今天": .document("iCloud:日记/今天.md"),
            "今天.md": .document("iCloud:日记/今天.md"), "手册/安装": .document("External:资料/手册/安装.markdown"), "资料": .folder("External:资料"),
            "README": .document("External:项目/README.md"), "/笔记/同名.md": .document("笔记/同名.md"), "~/笔记/": .folder("笔记"),
        ]
        for (input, expected) in found { XCTAssertEqual(resolve(input), expected, input) }
        XCTAssertEqual(resolve("同名", from: "iCloud:笔记/别的.md"), .document("iCloud:笔记/同名.md"), "先找正看着的这一篇旁边的")
        XCTAssertEqual(resolve("../日记/今天", from: "iCloud:笔记/别的.md"), .document("iCloud:日记/今天.md"), "`..` 走得到哪儿，和文稿里的链接一样")
        XCTAssertEqual(resolve("../项目/README", from: "External:资料/同名.md"), .notFound)
    }

    /// 旧写法（作者定，不认）当成普通的文件夹名：真有这么叫的文件夹才找得到。
    func testOldFormsAreOrdinaryFolderNames() {
        let inner = ["笔记/同名.md", "日记/今天.md", "资料/同名.md"]
        for head in ["Workspace", "工作区", "本地工作区", "iCloud", "iCloud工作区", "iPhone", "iPad", "我的iPhone", "我的iPad", "本机", "外部"] {
            for path in inner {
                XCTAssertEqual(resolve("\(head)/\(path)"), .notFound, "\(head)/\(path)")
                XCTAssertEqual(search("\(head)/\(path)"), [], "\(head)/\(path)")
            }
        }
        // 别的开头也不认，不会拿后面那一截去找、去新建
        for input in ["workspace://笔记/同名.md", "https://笔记/同名.md", "Local:/笔记/同名.md"] {
            XCTAssertEqual(resolve(input), .notFound, input)
            XCTAssertNil(suggest(input.replacingOccurrences(of: "同名", with: "新稿")), input)
        }
        XCTAssertEqual(resolve("iCloud/甲.md", from: "笔记/同名.md"), .document("笔记/iCloud/甲.md"))
        XCTAssertEqual(suggest("iCloud/乙.md", from: "笔记/同名.md"), "笔记/iCloud/乙.md")
    }

    private func search(_ needle: String) -> [String] {
        PathResolver.ranked(documents.sorted(), matching: needle, name: WorkspacePath.name(of:), path: WorkspacePath.stripScopePrefix)
    }

    /// 名字对得上的排在路径对得上的前面；空着的全都列，先后不变。
    func testRanking() {
        XCTAssertEqual(search("同名").count, 3)
        XCTAssertEqual(search("笔记/同"), ["iCloud:笔记/同名.md", "笔记/同名.md"])
        XCTAssertEqual(search("安装"), ["External:资料/手册/安装.markdown"])
        XCTAssertEqual(search("ws"), [], "没写开头的不拿开头那几个字母去对")
        XCTAssertEqual(search(" "), documents.sorted())
        XCTAssertEqual(
            PathResolver.ranked(["甲/乙.md", "乙/甲.md"], matching: "甲", name: WorkspacePath.name(of:), path: { $0 }), ["乙/甲.md", "甲/乙.md"]
        )
    }

    func testSuggestedNewDocument() {
        let suggestions: [String: String?] = [
            "Local://笔记/新稿": "笔记/新稿.md", "iCloud://笔记/新稿": "iCloud:笔记/新稿.md", "ICLOUD：//日记/新/稿.md": "iCloud:日记/新/稿.md",
            "External://资料/手册/新稿": "External:资料/手册/新稿.md", "External://项目/新稿": "External:项目/新稿.md",
            "Local://新稿": "新稿.md", "iCloud://新稿.md": "iCloud:新稿.md",
            // 外部文件夹外面没有地方放，那一处没有这个根文件夹，已经有了，写得不合规的，设置里
            "External://新稿.md": nil, "Local://没有的/新稿.md": nil, "iCloud://资料/新稿.md": nil, "iCloud://笔记/同名.md": nil,
            "Local://": nil, "Local://笔记/": nil, "Local://笔记//新稿.md": nil, "iCloud://笔记/../新稿.md": nil,
            "Settings://附件/新稿.md": nil,
            "笔记/新稿": "笔记/新稿.md", "新稿.md": "笔记/新稿.md", "新稿": nil,
        ]
        for (input, expected) in suggestions { XCTAssertEqual(suggest(input), expected, input) }
        XCTAssertEqual(suggest("新稿.md", from: "iCloud:日记/今天.md"), "iCloud:日记/新稿.md")
        XCTAssertEqual(suggest("Local://笔记/新稿.md", from: "iCloud:日记/今天.md"), "笔记/新稿.md")
    }
}
