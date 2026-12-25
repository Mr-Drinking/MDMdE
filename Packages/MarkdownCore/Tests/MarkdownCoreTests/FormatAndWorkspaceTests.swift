// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
import Foundation
@testable import MarkdownCore

final class FormatToggleTests: XCTestCase {

    private func apply(_ edit: FormatEdit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.replaceRange, with: edit.replacement)
    }

    func testToggleStrongMarkdownAddAndRemove() {
        let original = "中文加粗中文"
        let sel = (original as NSString).range(of: "加粗")
        let added = FormatToggle.toggleInline(.strong, in: original, selection: sel)
        let afterAdd = apply(added, to: original)
        XCTAssertEqual(afterAdd, "中文**加粗**中文")
        XCTAssertEqual((afterAdd as NSString).substring(with: added.newSelection), "加粗")

        // 用上次返回的新选区再切一次：干净还原
        let removed = FormatToggle.toggleInline(.strong, in: afterAdd, selection: added.newSelection)
        let afterRemove = apply(removed, to: afterAdd)
        XCTAssertEqual(afterRemove, original)
        XCTAssertEqual((afterRemove as NSString).substring(with: removed.newSelection), "加粗")
    }

    func testToggleTrimsTheSelectionAndUsesOneAsteriskForEmphasis() {
        for (kind, original, selected, expected) in [
            (InlineMarker.strong, "选中 带空格 的词", " 带空格 ", "选中 **带空格** 的词"),
            (.emphasis, "make this bold now", "bold", "make this *bold* now"),
        ] {
            let edit = FormatToggle.toggleInline(kind, in: original, selection: (original as NSString).range(of: selected))
            XCTAssertEqual(apply(edit, to: original), expected)
        }
    }

    func testToggleStrongChinesePunctuationHTMLRoundTrip() {
        let original = "这是“重点”后文"
        let sel = (original as NSString).range(of: "“重点”")
        let added = FormatToggle.toggleInline(.strong, in: original, selection: sel)
        let afterAdd = apply(added, to: original)
        XCTAssertEqual(afterAdd, "这是<strong>“重点”</strong>后文")
        XCTAssertEqual((afterAdd as NSString).substring(with: added.newSelection), "“重点”")

        // 识别 <strong> 标签并一键去除
        let removed = FormatToggle.toggleInline(.strong, in: afterAdd, selection: added.newSelection)
        let afterRemove = apply(removed, to: afterAdd)
        XCTAssertEqual(afterRemove, original)
    }

    /// 手打的 `**¥100**` 在 GitHub 上是粗体，编辑区也认：再点一次粗体能去掉，不会又套一层
    func testToggleRemovesHandTypedMarkersAroundSymbols() {
        for (text, inner, plain) in [("价格**¥100**元", "¥100", "价格¥100元"), ("温度**30℃**以上", "30℃", "温度30℃以上"), ("中**~~重点~~**中", "重点", "中~~重点~~中")] {
            for selection in [(text as NSString).range(of: inner), NSRange(location: (text as NSString).range(of: inner).location + 1, length: 0)] {
                let edit = FormatToggle.toggleInline(.strong, in: text, selection: selection)
                XCTAssertEqual(apply(edit, to: text), plain)
            }
        }
    }

    /// 格式栏加上的样式，编辑区都认得出来，再点一次就还原
    func testToggleTwiceRestoresTheTextNextToAnySymbol() {
        for original in ["价格¥100元", "温度30℃以上", "这是“重点”后文", "中~~“重点”~~中", "中~~重点~~中", "中**“重点”**中", "a→b"] {
            let inner = ["¥100", "30℃", "“重点”", "重点", "→"].first(where: original.contains)!
            for marker in InlineMarker.allCases where !original.contains(marker.rawValue) {
                let added = FormatToggle.toggleInline(marker, in: original, selection: (original as NSString).range(of: inner))
                let styled = apply(added, to: original)
                XCTAssertNotNil(InlineParser.parse(styled).enclosingEmphasis(marker: marker, for: added.newSelection), "\(styled)应当生效")
                let removed = FormatToggle.toggleInline(marker, in: styled, selection: added.newSelection)
                XCTAssertEqual(apply(removed, to: styled), original)
            }
        }
    }

    func testToggleCancelsAnEmptyHTMLPair() {
        for (marker, tag) in [(InlineMarker.strong, "strong"), (.emphasis, "em"), (.strikethrough, "del")] {
            let text = "前<\(tag)></\(tag)>后"
            let caret = NSRange(location: 1 + tag.count + 2, length: 0)
            let edit = FormatToggle.toggleInline(marker, in: text, selection: caret)
            XCTAssertEqual(apply(edit, to: text), "前后", tag)
            XCTAssertEqual(edit.newSelection, NSRange(location: 1, length: 0), tag)
        }
    }

    func testToggleEmptyCaretInsertsAndCancelsPair() {
        let original = "前缀 后缀"
        let caret = NSRange(location: 3, length: 0)
        let inserted = FormatToggle.toggleInline(.strong, in: original, selection: caret)
        let afterInsert = apply(inserted, to: original)
        XCTAssertEqual(afterInsert, "前缀 ****后缀")
        XCTAssertEqual(inserted.newSelection, NSRange(location: 5, length: 0))

        let canceled = FormatToggle.toggleInline(.strong, in: afterInsert, selection: inserted.newSelection)
        XCTAssertEqual(apply(canceled, to: afterInsert), original)
        XCTAssertEqual(canceled.newSelection, caret)
    }

    func testToggleInlineCodeHandlesBackticksInside() {
        let original = "写 a`b 代码"
        let sel = (original as NSString).range(of: "a`b")
        let added = FormatToggle.toggleInlineCode(in: original, selection: sel)
        let afterAdd = apply(added, to: original)
        XCTAssertEqual(afterAdd, "写 ``a`b`` 代码")

        let removed = FormatToggle.toggleInlineCode(in: afterAdd, selection: added.newSelection)
        XCTAssertEqual(apply(removed, to: afterAdd), original)
    }

    func testToggleBlockMutuallyExclusive() {
        let line = "普通段落"
        let e1 = FormatToggle.toggleBlock(.heading(2), in: line, selection: NSRange(location: 2, length: 0))
        let s1 = apply(e1, to: line)
        XCTAssertEqual(s1, "## 普通段落")
        XCTAssertEqual(e1.newSelection, NSRange(location: 5, length: 0))

        // 标题切引用：互斥替换而非叠成 `> ## `
        let e2 = FormatToggle.toggleBlock(.blockquote, in: s1, selection: e1.newSelection)
        let s2 = apply(e2, to: s1)
        XCTAssertEqual(s2, "> 普通段落")
        XCTAssertEqual(e2.newSelection, NSRange(location: 4, length: 0))

        // 再次点击引用：去掉前缀
        let e3 = FormatToggle.toggleBlock(.blockquote, in: s2, selection: e2.newSelection)
        XCTAssertEqual(apply(e3, to: s2), line)
        XCTAssertEqual(e3.newSelection, NSRange(location: 2, length: 0))
    }

    func testPasteURLTurnsSelectionIntoMarkdownLink() {
        let text = "欢迎访问 官网 查看"
        let sel = (text as NSString).range(of: "官网")
        let edit = FormatToggle.pasteURL("https://example.com/md", replacing: sel, in: text)
        XCTAssertNotNil(edit)
        if let edit {
            XCTAssertEqual(apply(edit, to: text), "欢迎访问 [官网](https://example.com/md) 查看")
        }

        // 粘贴普通文字或空选区不拦截
        XCTAssertNil(FormatToggle.pasteURL("不是网址", replacing: sel, in: text))
        XCTAssertNil(FormatToggle.pasteURL("https://example.com", replacing: NSRange(location: 0, length: 0), in: text))
    }

    func testFormatTablePreservesCaretCell() throws {
        let doc = """
        前言

        | 名称 | 说明 |
        |---|---|
        | A | 第一行 |
        | 长名称 | 第二行 |

        后记
        """
        let ns = doc as NSString
        // 光标放在第 3 行（| A | 第一行 |）的第 1 列「A」后
        let caret = ns.range(of: "A").location + 1
        let edit = try XCTUnwrap(FormatToggle.formatTablePreservingCaret(in: doc, caretOffset: caret))
        let updated = apply(edit, to: doc)
        let updatedNS = updated as NSString
        XCTAssertTrue(updated.contains("| A      | 第一行 |"))
        // 光标应落在对齐后的「| A」后，而不是跳到表格末尾
        let lineRange = updatedNS.lineRange(for: edit.newSelection)
        let caretLine = updatedNS.substring(with: lineRange)
        XCTAssertTrue(caretLine.contains("第一行"), "光标应仍在同一行，实际行：\(caretLine)")
        let prefixBeforeCaret = updatedNS.substring(with: NSRange(location: lineRange.location, length: edit.newSelection.location - lineRange.location))
        XCTAssertEqual(prefixBeforeCaret, "| A")
    }

    func testInsertTableAtEmptyAndMidDocument() {
        // 空文档插入 3 行 × 2 列（1 表头 + 分隔行 + 2 数据行）
        let e1 = FormatToggle.insertTable(rows: 3, columns: 2, in: "", selection: NSRange(location: 0, length: 0))
        let s1 = apply(e1, to: "")
        let expected1 = "|     |     |\n| --- | --- |\n|     |     |\n|     |     |\n"
        XCTAssertEqual(s1, expected1)
        XCTAssertEqual(e1.newSelection, NSRange(location: 2, length: 0))
        XCTAssertTrue(FormatToggle.isCursorInsideTable(in: s1, caretOffset: e1.newSelection.location))

        // 正文中间插入自动补齐前后空行
        let mid = "段落一\n段落二"
        let e2 = FormatToggle.insertTable(rows: 2, columns: 3, in: mid, selection: NSRange(location: 3, length: 0))
        let s2 = apply(e2, to: mid)
        XCTAssertTrue(s2.hasPrefix("段落一\n\n|     |     |     |\n| --- | --- | --- |\n|     |     |     |\n\n段落二"))
        XCTAssertTrue(FormatToggle.isCursorInsideTable(in: s2, caretOffset: e2.newSelection.location))
    }

    func testNormalizeMarkdownTrailingNewline() {
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline(""), "")
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("\n\n   \n\t"), "")
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("# 标题"), "# 标题\n")
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("# 标题\n"), "# 标题\n")
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("# 标题\n\n\n"), "# 标题\n")
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("# 标题\n   \n\t\n"), "# 标题\n")
        // 保留非空行尾的双空格硬换行
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("硬换行  \n\n"), "硬换行  \n")
        XCTAssertEqual(TextNormalizer.normalizeMarkdownTrailingNewline("第一行\r\n第二行\r\n\r\n"), "第一行\n第二行\n")
    }
}

final class WorkspaceLogicTests: XCTestCase {

    func testPathResolutionVariants() {
        let workspaces = ["我的笔记", "MDMdE"]
        let docs: Set<String> = [
            "我的笔记/日记.md",
            "我的笔记/资料/大纲.md",
            "MDMdE/README.md",
            "MDMdE/docs/scope.md",
            "MDMdE/docs/decisions.md",
        ]
        let folders: Set<String> = [
            "我的笔记",
            "我的笔记/资料",
            "MDMdE",
            "MDMdE/docs",
        ]

        // 完整路径
        XCTAssertEqual(
            PathResolver.resolve("MDMdE/docs/scope.md", currentDocument: nil, lastOpenedFolder: nil, workspaceNames: workspaces, documents: docs, folders: folders),
            .document("MDMdE/docs/scope.md")
        )
        // 跨工作区后缀 + 省略 .md
        XCTAssertEqual(
            PathResolver.resolve("docs/scope", currentDocument: nil, lastOpenedFolder: nil, workspaceNames: workspaces, documents: docs, folders: folders),
            .document("MDMdE/docs/scope.md")
        )
        // 相对当前文稿（含 ..）
        XCTAssertEqual(
            PathResolver.resolve("../README.md", currentDocument: "MDMdE/docs/scope.md", lastOpenedFolder: nil, workspaceNames: workspaces, documents: docs, folders: folders),
            .document("MDMdE/README.md")
        )
        // 文件夹定位
        XCTAssertEqual(
            PathResolver.resolve("/我的笔记/资料/", currentDocument: nil, lastOpenedFolder: nil, workspaceNames: workspaces, documents: docs, folders: folders),
            .folder("我的笔记/资料")
        )
        // 不存在时给出新建建议
        XCTAssertEqual(
            PathResolver.suggestedNewDocumentPath(from: "docs/new-note", currentDocument: "MDMdE/README.md", defaultWorkspace: "我的笔记", workspaceNames: workspaces, documents: docs, folders: folders),
            "MDMdE/docs/new-note.md"
        )
    }

    func testWorkspacePathResolveLinkRespectsBoundary() {
        XCTAssertEqual(WorkspacePath.resolveLink("../README.md#intro", from: "MDMdE/docs/scope.md"), "MDMdE/README.md")
        XCTAssertNil(WorkspacePath.resolveLink("../../outside.md", from: "MDMdE/docs/scope.md"))
    }

    func testFileNameCollisionRulesPreferExactMatchAndSupportCaseOnlyRename() {
        // 外部 Git 仓库里可能已同时存在两个大小写不同的文件：精确匹配优先
        XCTAssertEqual(
            FileNameCollisionRules.conflictingName(for: "readme.md", in: ["README.md", "readme.md"]),
            "readme.md"
        )
        XCTAssertEqual(
            FileNameCollisionRules.conflictingName(for: "Readme.md", in: ["README.md", "notes.md"]),
            "README.md"
        )
        // 纯改大小写时排除自身：没有别家撞名则允许
        XCTAssertNil(
            FileNameCollisionRules.conflictingName(for: "README.md", in: ["readme.md", "notes.md"], excludingExact: "readme.md")
        )
        // 如果磁盘上本来就有另一个 README.md，仍拦截，防止覆盖
        XCTAssertEqual(
            FileNameCollisionRules.conflictingName(for: "README.md", in: ["readme.md", "README.md"], excludingExact: "readme.md"),
            "README.md"
        )
        XCTAssertTrue(FileNameCollisionRules.isCaseOnlyChange(from: "readme.md", to: "README.md"))
        XCTAssertFalse(FileNameCollisionRules.isCaseOnlyChange(from: "README.md", to: "README.md"))
        XCTAssertEqual(
            FileNameCollisionRules.uniqueName(base: "photo", ext: ".png", separator: "-", taken: ["Photo.png", "PHOTO-2.png"]),
            "photo-3.png"
        )
    }

    func testLocalLinkMatchDistinguishesExactCaseMismatchAndMissing() {
        let files: Set<String> = [
            "MDMdE/README.md",
            "MDMdE/Docs/Note.MD",
            "MDMdE/Docs/Guide.md",
        ]
        let folders: Set<String> = [
            "MDMdE",
            "MDMdE/Docs",
        ]

        XCTAssertEqual(
            LocalLinkMatch.resolve("README.md", from: "MDMdE/Docs/Guide.md", files: files, folders: folders),
            .missing(suggestedPath: "MDMdE/Docs/README.md")
        )
        XCTAssertEqual(
            LocalLinkMatch.resolve("../README.md", from: "MDMdE/Docs/Guide.md", files: files, folders: folders),
            .exact("MDMdE/README.md")
        )
        XCTAssertEqual(
            LocalLinkMatch.resolve("Guide", from: "MDMdE/Docs/Note.MD", files: files, folders: folders),
            .exact("MDMdE/Docs/Guide.md")
        )
        // HTML 里写的锚点没有编码，`#` 后面可能紧跟着变体选择符
        XCTAssertEqual(
            LocalLinkMatch.resolve("Guide.md#\u{FE0F}-设置", from: "MDMdE/Docs/Note.MD", files: files, folders: folders),
            .exact("MDMdE/Docs/Guide.md")
        )
        XCTAssertEqual(LocalLinkMatch.resolve("a.MD", from: "MDMdE/b.md", files: ["MDMdE/a.MD.md"]), .exact("MDMdE/a.MD.md"), "省了`.md`的名字自己也像带着")
        // 仅大小写不同：报 caseMismatch 而不是静默打开或建议新建撞名文件
        XCTAssertEqual(
            LocalLinkMatch.resolve("../readme.md", from: "MDMdE/Docs/Guide.md", files: files, folders: folders),
            .caseMismatch(actualPath: "MDMdE/README.md")
        )
        XCTAssertEqual(
            LocalLinkMatch.resolve("docs/note", from: "MDMdE/README.md", files: files, folders: folders),
            .caseMismatch(actualPath: "MDMdE/Docs/Note.MD")
        )
        // 真正不存在的新文稿：已有父目录规范到真实大小写，避免新建平行目录
        XCTAssertEqual(
            LocalLinkMatch.resolve("docs/new-note", from: "MDMdE/README.md", files: files, folders: folders),
            .missing(suggestedPath: "MDMdE/Docs/new-note.md")
        )
        XCTAssertEqual(
            LocalLinkMatch.resolve("../../outside.md", from: "MDMdE/Docs/Guide.md", files: files, folders: folders),
            .missing(suggestedPath: nil)
        )
    }

    func testSuggestedNewDocumentPathCanonicalizesExistingAncestorsAndUppercaseExtension() {
        let workspaces = ["MDMdE"]
        let docs: Set<String> = ["MDMdE/Docs/Scope.md"]
        let folders: Set<String> = ["MDMdE", "MDMdE/Docs"]

        XCTAssertEqual(
            PathResolver.suggestedNewDocumentPath(
                from: "mdmde/docs/Draft.MD",
                currentDocument: nil,
                defaultWorkspace: "MDMdE",
                workspaceNames: workspaces,
                documents: docs,
                folders: folders
            ),
            "MDMdE/Docs/Draft.MD"
        )
    }

    func testTabHistoryNavigationAndCapacity() {
        var history = TabHistory<String>(initial: "start", capacity: 3)
        history.navigate(to: "a")
        history.navigate(to: "b")
        XCTAssertEqual(history.current, "b")
        XCTAssertTrue(history.canGoBack)
        XCTAssertFalse(history.canGoForward)

        XCTAssertTrue(history.goBack())
        XCTAssertEqual(history.current, "a")
        XCTAssertTrue(history.canGoForward)

        // 后退后导航到新页面，截断前进分支
        history.navigate(to: "c")
        XCTAssertFalse(history.canGoForward)
        XCTAssertEqual(history.entries, ["start", "a", "c"])

        // 超过容量上限 3 时淘汰最旧记录
        history.navigate(to: "d")
        XCTAssertEqual(history.entries, ["a", "c", "d"])
        XCTAssertEqual(history.current, "d")
    }
}
