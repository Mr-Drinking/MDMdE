// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 写全的路径（`iCloud://笔记/甲.md`）：界面上显示、拷贝出来的，粘贴回地址栏就是那一篇；不写开头也找得到；旧写法不认。
final class AddressPathTests: XCTestCase {
    private let scopes: [String: WorkspaceDisplayScope] = [
        "笔记": .workspace, "iCloud:笔记": .iCloud, "iCloud:日记": .iCloud, "Device:资料": .device, "旧挂载": .device,
    ]
    private let documents: Set<String> = [
        "草稿.md", "笔记/同名.md", "笔记/iCloud/甲.md", "iCloud:云草稿.md", "iCloud:笔记/同名.md", "iCloud:日记/今天.md",
        "Device:资料/同名.md", "Device:资料/手册/安装.markdown", "旧挂载/README.md",
    ]
    private let folders: Set<String> = ["笔记", "笔记/iCloud", "iCloud:笔记", "iCloud:日记", "Device:资料", "Device:资料/手册", "旧挂载"]

    private func scope(of path: String) -> WorkspaceDisplayScope {
        scopes[WorkspacePath.workspace(of: path)] ?? WorkspacePath.displayScope(of: path)
    }

    private func resolve(_ raw: String, from current: String? = nil) -> PathResolution {
        PathResolver.resolve(
            raw, currentDocument: current, lastOpenedFolder: nil, workspaceNames: scopes.keys.sorted(),
            documents: documents, folders: folders, workspaceScopes: scopes
        )
    }

    private func suggest(_ raw: String, from current: String? = nil) -> String? {
        PathResolver.suggestedNewDocumentPath(
            from: raw, currentDocument: current, defaultWorkspace: "笔记", workspaceNames: scopes.keys.sorted(),
            documents: documents, folders: folders, workspaceScopes: scopes
        )
    }

    func testWrittenForms() {
        let forms: [(path: String, scope: WorkspaceDisplayScope, shown: String, parent: String, relative: String)] = [
            ("草稿.md", .workspace, "Local://草稿.md", "Local://", "草稿.md"),
            ("笔记", .workspace, "Local://笔记", "Local://", "笔记"),
            ("笔记/写作/大纲.md", .workspace, "Local://笔记/写作/大纲.md", "Local://笔记/写作", "写作/大纲.md"),
            ("iCloud:草稿.md", .iCloud, "iCloud://草稿.md", "iCloud://", "草稿.md"),
            ("iCloud:笔记", .iCloud, "iCloud://笔记", "iCloud://", "笔记"),
            ("iCloud:笔记/今天.md", .iCloud, "iCloud://笔记/今天.md", "iCloud://笔记", "今天.md"),
            ("Device:资料/a.md", .device, "External://资料/a.md", "External://资料", "a.md"),
            ("旧挂载/a.md", .device, "External://旧挂载/a.md", "External://旧挂载", "a.md"),
        ]
        for form in forms {
            XCTAssertEqual(WorkspacePath.displayPath(of: form.path, in: form.scope), form.shown)
            XCTAssertEqual(WorkspacePath.displayParent(of: form.path, in: form.scope), form.parent)
            XCTAssertEqual(WorkspacePath.copyablePath(of: form.path, in: form.scope, style: .absolute), form.shown)
            XCTAssertEqual(WorkspacePath.copyablePath(of: form.path, in: form.scope, style: .relative), form.relative)
        }
        XCTAssertEqual(WorkspacePath.displayPath(of: "", in: .iCloud), "")
    }

    /// 显示出来的写法原样输入，正看着哪一篇都一样；开头不分大小写，中文键盘的全角冒号也认，扩展名可以不写。
    func testShownPathLeadsBack() {
        for current in [nil, "笔记/同名.md", "iCloud:日记/今天.md", "Device:资料/同名.md"] {
            for path in documents.union(folders) {
                let shown = WorkspacePath.displayPath(of: path, in: scope(of: path)), inner = shown.split(separator: "://")[1]
                let expected: PathResolution = documents.contains(path) ? .document(path) : .folder(path)
                let head = scope(of: path).prefix.dropLast(3)
                var inputs = [shown, " \(shown) ", "\(head.uppercased())://\(inner)", "\(head.lowercased())：//\(inner)", "\(head)://\(inner.uppercased())"]
                inputs.append(documents.contains(path) ? String(shown.prefix { $0 != "." }) : shown + "/")
                for input in inputs { XCTAssertEqual(resolve(input, from: current), expected, "\(input)，从\(current ?? "起始页")") }
            }
        }
    }

    /// 写了开头的只在那一处找，别处有同名的也不算。
    func testPrefixIsNeverIgnored() {
        for input in ["iCloud://草稿.md", "Local://云草稿.md", "External://今天.md", "Local://资料", "iCloud://资料/同名.md"] {
            for current in [nil, "笔记/同名.md", "Device:资料/同名.md"] { XCTAssertEqual(resolve(input, from: current), .notFound, input) }
        }
        XCTAssertEqual(resolve("iCloud://今天.md"), .document("iCloud:日记/今天.md"), "可以省掉根文件夹")
        for input in ["Local://", "iCloud:///", "External:// "] { XCTAssertEqual(resolve(input), .notFound, input) }
    }

    func testPrefixCanBeLeftOut() {
        let found: [String: PathResolution] = [
            "草稿.md": .document("草稿.md"), "云草稿": .document("iCloud:云草稿.md"), "日记/今天": .document("iCloud:日记/今天.md"),
            "今天.md": .document("iCloud:日记/今天.md"), "手册/安装": .document("Device:资料/手册/安装.markdown"), "资料": .folder("Device:资料"),
            "README": .document("旧挂载/README.md"), "/笔记/同名.md": .document("笔记/同名.md"), "~/笔记/": .folder("笔记"),
        ]
        for (input, expected) in found { XCTAssertEqual(resolve(input), expected, input) }
        XCTAssertEqual(resolve("同名", from: "iCloud:笔记/别的.md"), .document("iCloud:笔记/同名.md"), "先找正看着的这一篇旁边的")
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
        XCTAssertEqual(search("安装"), ["Device:资料/手册/安装.markdown"])
        XCTAssertEqual(search("ws"), [], "没写开头的不拿开头那几个字母去对")
        XCTAssertEqual(search(" "), documents.sorted())
        XCTAssertEqual(
            PathResolver.ranked(["甲/乙.md", "乙/甲.md"], matching: "甲", name: WorkspacePath.name(of:), path: { $0 }), ["乙/甲.md", "甲/乙.md"]
        )
    }

    func testSuggestedNewDocument() {
        let suggestions: [String: String?] = [
            "Local://笔记/新稿": "笔记/新稿.md", "iCloud://笔记/新稿": "iCloud:笔记/新稿.md", "ICLOUD：//日记/新/稿.md": "iCloud:日记/新/稿.md",
            "External://资料/手册/新稿": "Device:资料/手册/新稿.md", "External://旧挂载/新稿": "旧挂载/新稿.md",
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
