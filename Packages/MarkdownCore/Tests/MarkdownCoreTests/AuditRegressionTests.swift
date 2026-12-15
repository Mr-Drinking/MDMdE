// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

final class AuditRegressionTests: XCTestCase {

    func testSavedMarkdownSnapshotKeepsEditorBlankLinesAndTracksUnsavedEdits() {
        let editorText = "第一段。\n\n"
        let saved = DocumentSaveSnapshot(editorText: editorText, isMarkdown: true)

        XCTAssertEqual(saved.diskText, "第一段。\n")
        XCTAssertEqual(saved.editorText, editorText)
        XCTAssertFalse(saved.hasUnsavedChanges(in: editorText, documentIsDirty: false))
        XCTAssertTrue(saved.hasUnsavedChanges(in: editorText + "下一段。", documentIsDirty: false))
        XCTAssertTrue(saved.hasUnsavedChanges(in: editorText + "\n", documentIsDirty: false))
        XCTAssertTrue(saved.hasUnsavedChanges(in: editorText, documentIsDirty: true))
    }

    func testLoadedSnapshotPreservesExistingTrailingLinesAndPlainTextWritesPreserveThem() {
        let text = "正文\n\n"
        let loaded = DocumentSaveSnapshot(loadedText: text)

        XCTAssertEqual(loaded.diskText, text)
        XCTAssertFalse(loaded.hasUnsavedChanges(in: text, documentIsDirty: false))
        XCTAssertEqual(DocumentSaveSnapshot(editorText: "正文\r\n\r\n", isMarkdown: false).diskText, text)
    }

    func testUnclosedYAMLFrontmatterDoesNotSwallowDocument() {
        let md = "---\n\n# 正常标题\n\n正文 **加粗**\n"
        let map = CodeBlockMap(text: md)
        XCTAssertTrue(map.ranges.isEmpty, "未闭合的 --- 不应被当成吞掉全文的 YAML 头")

        let headings = OutlineScanner.headings(in: md)
        XCTAssertEqual(headings.map(\.title), ["正常标题"])
    }

    func testIndentedCodeBlockAndNestedListDistinction() {
        let md = """
        段落一。

            let x = 1
            let y = 2

        - 父列表
            - 子列表
        """
        let map = CodeBlockMap(text: md)
        XCTAssertEqual(map.entries.count, 1)
        XCTAssertEqual(map.entries.first?.kind, .indentedCode)
        let ns = md as NSString
        XCTAssertTrue(map.isCode(at: ns.range(of: "let x = 1").location))
        XCTAssertFalse(map.isCode(at: ns.range(of: "子列表").location))
    }

    func testFencedCodeIndentAndBacktickInfoGuard() {
        let md = """
            ```swift
        not a fence

        ```foo`bar
        not a fence either
        """
        let map = CodeBlockMap(text: md)
        // 四空格缩进的是缩进代码块第一行，不是围栏代码块；含反引号的 info string 不是围栏
        XCTAssertFalse(map.entries.contains { $0.kind == .fencedCode })
    }

    func testSetextHeadingsInParagraphIndexOutlineAndHTML() {
        let md = """
        主标题
        ===

        副标题
        ---

        ---
        """
        let headings = OutlineScanner.headings(in: md)
        XCTAssertEqual(headings.count, 2)
        XCTAssertEqual(headings[0], Heading(level: 1, title: "主标题", line: 0))
        XCTAssertEqual(headings[1], Heading(level: 2, title: "副标题", line: 3))

        var index = ParagraphIndex(text: md)
        let h1 = index.parsedParagraph(text: "主标题\n", at: 0)
        if case .heading(let lvl, _, _) = h1.blockKind {
            XCTAssertEqual(lvl, 1)
        } else {
            XCTFail("应识别 Setext 一级标题")
        }
        let u1 = index.parsedParagraph(text: "===\n", at: index.lineIndex.utf16Offset(forZeroBasedLine: 1))
        XCTAssertEqual(u1.blockKind, .setextUnderline(level: 1))

        let standaloneHR = index.parsedParagraph(text: "---", at: index.lineIndex.utf16Offset(forZeroBasedLine: 6))
        XCTAssertEqual(standaloneHR.blockKind, .thematicBreak)

        let html = RichTextHTMLRenderer.renderBodyFragment(md)
        XCTAssertEqual(html, "<h1>主标题</h1>\n<h2>副标题</h2>\n<hr>")
    }

    func testInlineHTMLCodeInsKbdAndStrictTagBoundary() {
        let parsed = InlineParser.parse("按 <kbd>⌘K</kbd> 插入 <code>foo</code> 和 <ins>新增</ins>，忽略 <strong!>非法</strong>")
        XCTAssertTrue(parsed.spans.contains { $0.kind == .htmlKeyboard })
        XCTAssertTrue(parsed.spans.contains { $0.kind == .htmlCode })
        XCTAssertTrue(parsed.spans.contains { $0.kind == .htmlInsert })
        XCTAssertFalse(parsed.spans.contains { $0.kind == .htmlStrong })

        let html = RichTextHTMLRenderer.renderBodyFragment("按 <kbd>⌘K</kbd> 与 <code>a</code> 和 <ins>b</ins>")
        XCTAssertEqual(html, "按 <kbd>⌘K</kbd> 与 <code>a</code> 和 <ins>b</ins>")
    }

    func testMultilineEmphasisAcrossSoftLineBreak() {
        let md = "第一行 **跨行\n加粗** 结束"
        var index = ParagraphIndex(text: md)
        let line0Loc = 0
        let line0Text = "第一行 **跨行\n"
        let p0 = index.parsedParagraph(text: line0Text, at: line0Loc)
        XCTAssertTrue(p0.spans.contains { $0.kind == .strong && $0.isMultilineFragment })

        let line1Loc = (line0Text as NSString).length
        let line1Text = "加粗** 结束"
        let p1 = index.parsedParagraph(text: line1Text, at: line1Loc)
        XCTAssertTrue(p1.spans.contains { $0.kind == .strong && $0.isMultilineFragment })

        let html = RichTextHTMLRenderer.renderBodyFragment(md)
        XCTAssertEqual(html, "<p>第一行 <strong>跨行<br>加粗</strong> 结束</p>")
    }

    func testListContentStartUTF16ForHangingIndent() {
        let bullet = InlineParser.parse("  - 项目正文")
        XCTAssertEqual(bullet.listContentStartUTF16, 4)

        let ordered = InlineParser.parse("12. 编号条目")
        XCTAssertEqual(ordered.listContentStartUTF16, 4)

        let task = InlineParser.parse("- [x] 完成事项")
        XCTAssertEqual(task.listContentStartUTF16, 6)
    }

    func testCycleHeadingUpToH4AndBackToParagraph() {
        var text = "标题正文"
        var sel = NSRange(location: 0, length: 0)
        for expected in ["# 标题正文", "## 标题正文", "### 标题正文", "#### 标题正文", "标题正文"] {
            let edit = FormatToggle.cycleHeading(in: text, selection: sel, maxLevel: 4)
            text = (text as NSString).replacingCharacters(in: edit.replaceRange, with: edit.replacement)
            sel = edit.newSelection
            XCTAssertEqual(text, expected)
        }
    }

    func testCRLFHandlingAcrossLineIndexListContinuationWordCounterAndFormatToggle() {
        let crlf = "a\r\nb\r\nc"
        let idx = LineIndex(text: crlf)
        XCTAssertEqual(idx.lineCount, 3)
        XCTAssertEqual(idx.utf16Offset(forZeroBasedLine: 1), 3)
        XCTAssertEqual(idx.utf16Offset(forZeroBasedLine: 2), 6)

        XCTAssertEqual(ListContinuation.action(forLine: "- 条目\r\n"), .insert("\n- "))
        XCTAssertEqual(ListContinuation.action(forLine: "- \r\n"), .endList(prefixLength: 2))

        let stats = WordCounter.count("一\r二\r\n三")
        XCTAssertEqual(stats.lines, 3)

        XCTAssertNil(FormatToggle.pasteURL("https://example.com", replacing: NSRange(location: 0, length: 4), in: "第一\r\n第二"))
    }

    func testPastedTextWinsOverImageUnlessItIsJustTheImageAddress() {
        // 只有图片：存图
        XCTAssertTrue(PasteContentRule.prefersImage(hasImage: true, plainText: nil))
        XCTAssertTrue(PasteContentRule.prefersImage(hasImage: true, plainText: "  \n"))
        // 网页上拷图片：附带的文字只是图片地址
        XCTAssertTrue(PasteContentRule.prefersImage(hasImage: true, plainText: "https://example.com/a/图.png?x=1\n"))
        // 表格、图文：粘文字
        XCTAssertFalse(PasteContentRule.prefersImage(hasImage: true, plainText: "名称\t数量\n苹果\t3"))
        XCTAssertFalse(PasteContentRule.prefersImage(hasImage: true, plainText: "见 https://example.com"))
        XCTAssertFalse(PasteContentRule.prefersImage(hasImage: true, plainText: "mailto:a@example.com"))
        XCTAssertFalse(PasteContentRule.prefersImage(hasImage: false, plainText: nil))
    }

    func testDroppedFilesThatAreNeitherImageNorTextAreNotInserted() {
        typealias Rule = PasteContentRule
        // 「照片」拷贝、截屏「拷贝并删除」：只有图片
        XCTAssertEqual(Rule.handling(hasImage: true, plainText: nil, hasTextType: false, hasWebAddress: false), .image)
        // Safari 拷图：附带图片地址
        XCTAssertEqual(Rule.handling(hasImage: true, plainText: "https://example.com/a.png", hasTextType: true, hasWebAddress: true), .image)
        // Numbers 拷单元格：文字优先
        XCTAssertEqual(Rule.handling(hasImage: true, plainText: "名称\t数量", hasTextType: true, hasWebAddress: false), .text)
        // 地址栏拷网址、拖一个网页链接
        XCTAssertEqual(Rule.handling(hasImage: false, plainText: nil, hasTextType: false, hasWebAddress: true), .text)
        // 富文本里没有纯文字也照样交给系统
        XCTAssertEqual(Rule.handling(hasImage: false, plainText: nil, hasTextType: true, hasWebAddress: false), .text)
        // 「文件」里拖来的 PDF、「照片」里拷的视频：当附件（系统默认会插入本机的 file:// 路径，0.2.3 验收 2.11）
        XCTAssertEqual(Rule.handling(hasImage: false, plainText: nil, hasTextType: false, hasWebAddress: false), .attachment)
    }

    func testAttachmentMarkupByKind() {
        typealias M = AttachmentMarkup
        XCTAssertEqual(M.markup(kind: .image, linkPath: "assets/a.heic", fileName: "a.heic"), "![](assets/a.heic)")
        XCTAssertEqual(M.markup(kind: .video, linkPath: "../assets/%E7.mov", fileName: "x.mov"), "<video src=\"../assets/%E7.mov\" controls></video>")
        XCTAssertEqual(M.markup(kind: .audio, linkPath: "assets/a.m4a", fileName: "a.m4a"), "<audio src=\"assets/a.m4a\" controls></audio>")
        XCTAssertEqual(M.markup(kind: .file, linkPath: "assets/%E5%90%88%E5%90%8C.pdf", fileName: "合同[终版].pdf"),
                       "[合同\\[终版\\].pdf](assets/%E5%90%88%E5%90%8C.pdf)")
    }

    func testAttachmentKeepsOriginalNameWhenKnown() {
        typealias M = AttachmentMarkup
        // 原文件名带不带扩展名都只留一个
        XCTAssertEqual(M.fileName(suggestedName: "IMG_0001.HEIC", fileExtension: "heic", kind: .image, stamp: "20261212-150000").base, "IMG_0001")
        XCTAssertEqual(M.fileName(suggestedName: "合同 终版", fileExtension: "pdf", kind: .file, stamp: "s").base, "合同 终版")
        XCTAssertEqual(M.fileName(suggestedName: "合同 终版", fileExtension: "pdf", kind: .file, stamp: "s").ext, "pdf")
        // 没有名字：截屏、网页上拷的图
        XCTAssertEqual(M.fileName(suggestedName: nil, fileExtension: "png", kind: .image, stamp: "20261212-150000").base, "img-20261212-150000")
        XCTAssertEqual(M.fileName(suggestedName: "  ", fileExtension: "mov", kind: .video, stamp: "20261212-150000").base, "file-20261212-150000")
        // 不能有「/」「:」，不以「.」开头
        XCTAssertEqual(M.fileName(suggestedName: ".a/b:c", fileExtension: "zip", kind: .file, stamp: "s").base, "a-b-c")
        XCTAssertEqual(M.fileName(suggestedName: ".pdf", fileExtension: "pdf", kind: .file, stamp: "s").base, "file-s")
    }

    func testSeveralPastedItemsGoOnSeparateParagraphs() {
        XCTAssertEqual(
            PasteContentRule.joinedItems(["![](assets/a.jpeg)", "", "![](assets/b.jpeg)"]),
            "![](assets/a.jpeg)\n\n![](assets/b.jpeg)"
        )
        XCTAssertEqual(PasteContentRule.joinedItems(["只有一项"]), "只有一项")
        XCTAssertEqual(PasteContentRule.joinedItems([]), "")
    }

    func testImagePasteFormatTranscodeRulesAndStorageRoundTrip() throws {
        // 原图不转码
        XCTAssertNil(ImagePasteFormat.original.transcodeTarget(isAnimated: false, isVector: false, alreadyMatchesTarget: false))
        // 静态位图且不是目标格式：转码
        XCTAssertEqual(ImagePasteFormat.png.transcodeTarget(isAnimated: false, isVector: false, alreadyMatchesTarget: false), .png)
        XCTAssertEqual(ImagePasteFormat.heif.transcodeTarget(isAnimated: false, isVector: false, alreadyMatchesTarget: false), .heif)
        // 动图、矢量图、已是目标格式：保留原图
        XCTAssertNil(ImagePasteFormat.png.transcodeTarget(isAnimated: true, isVector: false, alreadyMatchesTarget: false))
        XCTAssertNil(ImagePasteFormat.heif.transcodeTarget(isAnimated: true, isVector: false, alreadyMatchesTarget: false))
        XCTAssertNil(ImagePasteFormat.png.transcodeTarget(isAnimated: false, isVector: true, alreadyMatchesTarget: false))
        XCTAssertNil(ImagePasteFormat.heif.transcodeTarget(isAnimated: false, isVector: true, alreadyMatchesTarget: false))
        XCTAssertNil(ImagePasteFormat.png.transcodeTarget(isAnimated: false, isVector: false, alreadyMatchesTarget: true))
        XCTAssertNil(ImagePasteFormat.heif.transcodeTarget(isAnimated: false, isVector: false, alreadyMatchesTarget: true))

        // 存储值兼容与 JSON 编解码
        XCTAssertEqual(ImagePasteFormat(fromStored: "png"), .png)
        XCTAssertEqual(ImagePasteFormat(fromStored: "heif"), .heif)
        XCTAssertEqual(ImagePasteFormat(fromStored: "heic"), .heif)
        XCTAssertEqual(ImagePasteFormat(fromStored: "unknown"), .original)
        for format in ImagePasteFormat.allCases {
            let data = try JSONEncoder().encode(format)
            XCTAssertEqual(try JSONDecoder().decode(ImagePasteFormat.self, from: data), format)
        }
    }

    func testTranscodedImageFileNameReplacesPreviousExtension() {
        typealias M = AttachmentMarkup
        let heicToPng = M.fileName(
            suggestedName: "IMG_0001.HEIC", fileExtension: "png", replacingExtension: "HEIC", kind: .image, stamp: "s"
        )
        XCTAssertEqual(heicToPng.base, "IMG_0001")
        XCTAssertEqual(heicToPng.ext, "png")

        let jpgToHeic = M.fileName(
            suggestedName: "v1.2.jpg", fileExtension: "heic", replacingExtension: "jpg", kind: .image, stamp: "s"
        )
        XCTAssertEqual(jpgToHeic.base, "v1.2")
        XCTAssertEqual(jpgToHeic.ext, "heic")

        // 没有旧图片扩展名时保留点后的版本号
        let noImageExt = M.fileName(
            suggestedName: "v1.2", fileExtension: "heic", replacingExtension: nil, kind: .image, stamp: "s"
        )
        XCTAssertEqual(noImageExt.base, "v1.2")
        XCTAssertEqual(noImageExt.ext, "heic")

        // 只剩旧扩展名时退回时间戳
        let onlyExt = M.fileName(
            suggestedName: ".heic", fileExtension: "png", replacingExtension: "heic", kind: .image, stamp: "20261214"
        )
        XCTAssertEqual(onlyExt.base, "img-20261214")
        XCTAssertEqual(onlyExt.ext, "png")
    }

    func testImagePasteCaretLandsInsideFirstImageBrackets() {
        XCTAssertEqual(AttachmentMarkup.imageAltCaretOffset(in: "![](assets/a.png)"), 2)
        XCTAssertNil(AttachmentMarkup.imageAltCaretOffset(in: "![alt](assets/a.png)"))
        XCTAssertNil(AttachmentMarkup.imageAltCaretOffset(in: "[a.pdf](assets/a.pdf)"))

        // 单张图片
        let single = PasteContentRule.combinedPaste([("![](assets/a.png)", 2)])
        XCTAssertEqual(single.text, "![](assets/a.png)")
        XCTAssertEqual(single.caretOffset, 2)

        // 多张图片：停在第一张图的 [] 内
        let multi = PasteContentRule.combinedPaste([
            ("![](assets/a.png)", 2),
            ("![](assets/b.heic)", 2),
        ])
        XCTAssertEqual(multi.text, "![](assets/a.png)\n\n![](assets/b.heic)")
        XCTAssertEqual(multi.caretOffset, 2)

        // 前面有非图片附件（含表情符号测试 UTF-16 偏移），后面是图片：落在第一张图的 [] 内
        let pdf = "[📄.pdf](assets/a.pdf)"
        let mixed = PasteContentRule.combinedPaste([
            ("", nil),
            (pdf, nil),
            ("![](assets/b.png)", 2),
            ("![](assets/c.png)", 2),
        ])
        XCTAssertEqual(mixed.text, "\(pdf)\n\n![](assets/b.png)\n\n![](assets/c.png)")
        XCTAssertEqual(mixed.caretOffset, (pdf as NSString).length + 2 + 2)

        // 纯文字或非图片附件：不移动光标
        let plain = PasteContentRule.combinedPaste([("![](assets/a.png)", nil)])
        XCTAssertNil(plain.caretOffset)
    }

    func testThematicBreakDoesNotContinueAList() {
        XCTAssertEqual(ListContinuation.action(forLine: "* * *"), .none)
        XCTAssertEqual(ListContinuation.action(forLine: "  - -\t- \r\n"), .none)
        XCTAssertEqual(ListContinuation.action(forLine: "> * * *"), .insert("\n> "))
        XCTAssertEqual(ListContinuation.action(forLine: "- -"), .insert("\n- "))
        XCTAssertEqual(ListContinuation.action(forLine: "* - *"), .insert("\n* "))
    }

    func testWorkspaceLogicFixesAndMigration() {
        // 锚点、查询串、外部协议与绝对/相对链接
        XCTAssertNil(WorkspacePath.resolveLink("#section", from: "WS/a.md"))
        XCTAssertNil(WorkspacePath.resolveLink("https://example.com/a.md", from: "WS/a.md"))
        XCTAssertNil(WorkspacePath.resolveLink("tel:12345", from: "WS/a.md"))
        XCTAssertEqual(WorkspacePath.resolveLink("sub/b.md?raw=1#top", from: "WS/dir/a.md"), "WS/dir/sub/b.md")
        XCTAssertEqual(WorkspacePath.resolveLink("/root.md", from: "WS/dir/a.md"), "WS/root.md")
        XCTAssertEqual(WorkspacePath.relative("WS"), "")

        // 新建文件名扩展名白名单
        XCTAssertEqual(DocumentFileNaming.normalizedNewFileName("版本1.2"), "版本1.2.md")
        XCTAssertEqual(DocumentFileNaming.normalizedNewFileName("notes.txt"), "notes.txt")
        XCTAssertEqual(DocumentFileNaming.normalizedNewFileName("guide.markdown"), "guide.markdown")

        // 文件夹改名映射所有子会话
        let mappings = WorkspacePathMigration.affectedSessionMappings(
            sessionPaths: ["WS/docs/a.md", "WS/docs/sub/b.md", "WS/other.md"],
            from: "WS/docs",
            to: "WS/archive"
        )
        XCTAssertEqual(mappings.count, 2)
        XCTAssertEqual(mappings[0].oldPath, "WS/docs/a.md")
        XCTAssertEqual(mappings[0].newPath, "WS/archive/a.md")
        XCTAssertEqual(mappings[1].oldPath, "WS/docs/sub/b.md")
        XCTAssertEqual(mappings[1].newPath, "WS/archive/sub/b.md")

        // TabHistory 容量与去重
        var hist = TabHistory(entries: ["1", "2", "3", "4"], currentIndex: 3, fallback: "0", capacity: 2)
        XCTAssertEqual(hist.entries, ["3", "4"])
        hist.prependAndJumpToRoot("0")
        XCTAssertEqual(hist.entries, ["0", "3"])
        hist.prependAndJumpToRoot("0")
        XCTAssertEqual(hist.entries, ["0", "3"])
    }

    // MARK: - v0.3.2-35 审计回归（安全、增量重套、格式切换、路径隔离、iCloud 合并）

    func testRichTextHTMLRendererBlocksControlCharSchemeBypassAndNonAllowlistedSchemes() {
        // 带制表符或 C0 控制字符的 <javascript:...> 不得逃逸为 <a href>
        let tabBypass = RichTextHTMLRenderer.renderDocument("[点我](<java\tscript:alert(1)>)")
        XCTAssertFalse(tabBypass.contains("<a "), "含 Tab 的 javascript: 必须被拦下，实际：\(tabBypass)")

        let c0Bypass = RichTextHTMLRenderer.renderDocument("[点我](<\u{0001}javascript:alert(1)>)")
        XCTAssertFalse(c0Bypass.contains("<a "), "含 C0 控制字符的 javascript: 必须被拦下，实际：\(c0Bypass)")

        let fileScheme = RichTextHTMLRenderer.renderDocument("[本地](file:///etc/passwd)")
        XCTAssertFalse(fileScheme.contains("<a "), "file:// 不在安全白名单中")

        let safeHTTPS = RichTextHTMLRenderer.renderDocument("[安全](https://example.com/a)")
        XCTAssertTrue(safeHTTPS.contains("href=\"https://example.com/a\""))

        let safeRelative = RichTextHTMLRenderer.renderDocument("[相对](notes/intro.md#top)")
        XCTAssertTrue(safeRelative.contains("href=\"notes/intro.md#top\""))
    }

    func testWorkspaceLinkRejectsPercentEncodedScopeEscapeAndColonSegments() {
        // 本地根目录散文稿不得凭 %3A 跨作用域逃逸到 iCloud: / Device:
        XCTAssertNil(WorkspacePath.resolveLink("iCloud%3A日记/秘密.md", from: "草稿.md"))
        XCTAssertNil(WorkspacePath.resolveLink("Device%3A外部/a.md", from: "草稿.md"))
        XCTAssertNil(WorkspacePath.resolveLink("iCloud%3Afoo.md", from: "斟酌笔记/a.md"))

        // 文件夹不区分大小写判重：已存在 Archive.v1 时不得建议新建 archive.v1
        let match = LocalLinkMatch.resolve(
            "archive.v1",
            from: "斟酌笔记/a.md",
            files: ["斟酌笔记/a.md"],
            folders: ["斟酌笔记", "斟酌笔记/Archive.v1"]
        )
        XCTAssertEqual(match, .missing(suggestedPath: nil))
    }

    func testCodeBlockMapRestylesYAMLFrontmatterCloseAndIndentedBlockShrink() {
        // 闭合 YAML 头：必须从 0 起重套整段 frontmatter
        let openYAML = "---\ntitle: hi\n--"
        let oldMap = CodeBlockMap(text: openYAML)
        let closedYAML = "---\ntitle: hi\n---"
        let closeEdit = TextEdit(range: NSRange(location: 14, length: 1), changeInLength: 1)
        let closeDirty = CodeBlockMap(text: closedYAML).restyleRange(comparedTo: oldMap, edit: closeEdit)
        XCTAssertEqual(closeDirty, NSRange(location: 0, length: (closedYAML as NSString).length))

        // 破坏已闭合 YAML 头：同样必须从 0 起重套
        let brokenEdit = TextEdit(range: NSRange(location: 14, length: 0), changeInLength: -1)
        let breakDirty = CodeBlockMap(text: openYAML).restyleRange(comparedTo: CodeBlockMap(text: closedYAML), edit: brokenEdit)
        XCTAssertEqual(breakDirty?.location, 0)

        // 缩短缩进代码块尾部：必须回退覆盖新末行以重绘下圆角
        let twoLineCode = "    a\n    b\n"
        let unindented = "    a\nb\n"
        let shrinkEdit = TextEdit(range: NSRange(location: 6, length: 0), changeInLength: -4)
        let shrinkDirty = CodeBlockMap(text: unindented).restyleRange(comparedTo: CodeBlockMap(text: twoLineCode), edit: shrinkEdit)
        XCTAssertNotNil(shrinkDirty)
        XCTAssertLessThan(shrinkDirty!.location, 6, "应覆盖前一行 `    a\\n` 以重绘 .bottom 圆角")
    }

    func testParagraphIndexRestylesPrecedingLineWhenSetextOrMultilineEmphasisBreaks() {
        // 删除 Setext 下划线后，第 0 行必须收到重套范围
        var idx1 = ParagraphIndex(text: "Title\n===")
        let prevCB1 = idx1.codeBlocks
        let delEdit = TextEdit(range: NSRange(location: 6, length: 0), changeInLength: -3)
        idx1.update(after: delEdit, newText: "Title\n")
        let dirty1 = idx1.restyleRange(comparedTo: prevCB1, edit: delEdit)
        XCTAssertNotNil(dirty1)
        XCTAssertEqual(dirty1?.location, 0)
        XCTAssertGreaterThanOrEqual(NSMaxRange(dirty1!), 5)

        // 插入空行拆断跨行加粗后，上下两行都必须重套
        var idx2 = ParagraphIndex(text: "**hello\nworld**")
        let prevCB2 = idx2.codeBlocks
        let splitEdit = TextEdit(range: NSRange(location: 8, length: 1), changeInLength: 1)
        idx2.update(after: splitEdit, newText: "**hello\n\nworld**")
        let dirty2 = idx2.restyleRange(comparedTo: prevCB2, edit: splitEdit)
        XCTAssertNotNil(dirty2)
        XCTAssertEqual(dirty2?.location, 0)
        XCTAssertGreaterThanOrEqual(NSMaxRange(dirty2!), 15)

        // 列表项懒续行后接 `---` 不应成为 Setext 标题或下划线
        let listDoc = "- item\ncontinuation\n---\n"
        XCTAssertTrue(OutlineScanner.headings(in: listDoc).isEmpty)
        var listIdx = ParagraphIndex(text: listDoc)
        let dashLoc = (listDoc as NSString).range(of: "---").location
        let dashParsed = listIdx.parsedParagraph(text: "---\n", at: dashLoc)
        XCTAssertEqual(dashParsed.blockKind, .thematicBreak)
    }

    func testFormatToggleAndAttachmentAndTableEdgeCases() {
        // 仅选中闭合 ** 取消加粗时，新选区应为正文而非越界/右移
        let unwrapped = FormatToggle.toggleInline(.strong, in: "**hello** world", selection: NSRange(location: 7, length: 2))
        XCTAssertEqual(unwrapped.replacement, "hello")
        XCTAssertEqual(unwrapped.newSelection, NSRange(location: 0, length: 5))

        // 行内代码跨段选区不包裹尾换行
        let codeEdit = FormatToggle.toggleInlineCode(in: "abc\ndef", selection: NSRange(location: 2, length: 2))
        XCTAssertEqual(codeEdit.replaceRange, NSRange(location: 2, length: 1))
        XCTAssertEqual(codeEdit.replacement, "`c`")

        // CRLF `#\r\n` 按标量识别为一级标题，不再叠加第二个 `#`
        let crlfHeading = FormatToggle.toggleBlock(.heading(1), in: "#\r\n", selection: NSRange(location: 1, length: 0))
        XCTAssertEqual(crlfHeading.replacement, "")

        // 表格文末换行后的新空行不在表格内
        XCTAssertFalse(FormatToggle.isCursorInsideTable(in: "| a | b |\n| - | - |\n| 1 | 2 |\n", caretOffset: 30))

        // 附件清理不得产出隐藏点文件；linkPath 编码反斜杠；目录名/文件名拒绝内嵌换行
        XCTAssertEqual(AttachmentMarkup.sanitized(". .secret"), "secret")
        XCTAssertEqual(AssetFolderRules.linkPath(levelsUp: 0, folderName: "assets", fileName: "a\\b.png"), "assets/a%5Cb.png")
        XCTAssertNil(AssetFolderRules.validatedFolderName("foo\nbar"))
        XCTAssertFalse(FileTreeCreateRules.isValidItemName("bad\tname.md"))

        // 表格末尾 `\\|` 与多冒号分隔单元格
        XCTAssertEqual(TableFormatter.cells(of: "| a\\\\|"), ["a\\\\"])
        XCTAssertNil(TableFormatter.alignment(of: ":::---:::"))

        // 空 headingScales 不崩溃
        XCTAssertEqual(SemanticStyle(showsLineNumbers: false, headingScales: []).headingScale(level: 1), 1.0)
    }

    func testICloudMergedDownloadingOverridesStaleDiskErrorAndCodecRejectsDotSegments() {
        let diskErr = ICloudItemAvailability.evaluate(
            realFileExists: false, placeholderExists: true, downloadStage: .notDownloaded,
            isDownloading: false, hasDownloadingError: true, isUploading: false, hasUploadingError: false, hasUnresolvedConflicts: false
        )
        let metaDownloading = ICloudItemAvailability.evaluate(
            realFileExists: false, placeholderExists: true, downloadStage: .notDownloaded,
            isDownloading: true, hasDownloadingError: false, isUploading: false, hasUploadingError: false, hasUnresolvedConflicts: false,
            percentDownloaded: 42
        )
        let merged = ICloudItemAvailability.merged(diskErr, metaDownloading)
        XCTAssertEqual(merged.syncStatus, .downloading)
        XCTAssertEqual(merged.downloadProgress, 0.42)
        XCTAssertFalse(merged.canRequestDownload)

        XCTAssertNil(ICloudFavoriteCodec.logicalPath(forCanonicalPath: "../secret.md", roots: []))
        XCTAssertNil(ICloudFavoriteCodec.logicalPath(forCanonicalPath: "a:b/c.md", roots: []))
    }

    func testInlineParserLinearPerformanceOnPathologicalInput() {
        // 5000 组交错无闭合定界符 + 未闭合注释/链接在 O(N) 优化下应在毫秒级完成
        let nasty = String(repeating: "*a ", count: 2000) + String(repeating: "b_ ", count: 2000)
            + String(repeating: "<!--", count: 500) + String(repeating: "[](x", count: 500)
        let start = Date()
        _ = InlineParser.parse(nasty)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }
}
