// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import MDMdE

/// 粘贴的图片等文件夹的时候（别的 App 或文件提供器占着它），用户还在做别的：接着写、选中别处、切走、改名、关稿。
/// 走真的粘贴流程（`UIPasteboard`、`UITextPasteDelegate`）：附件存好以后，链接由 UIKit 在下一轮主循环里交回来插入。
@MainActor
final class AttachmentPasteTests: XCTestCase {
    private static let body = "甲乙丙丁戊己庚辛"

    // MARK: - 插在哪

    /// 链接插在粘贴的地方。等的时候又选了别处的字：不换掉它们，还选中着。粘贴那一刻选中的、没再动过的，和平常粘贴一样换掉。
    func testLinkGoesWhereItWasPasted() async throws {
        let app = try await open()
        for (name, atPaste, later, expected) in [
            ("等着时选中前面四个字", NSRange(location: 8, length: 0), NSRange(location: 0, length: 4), "甲乙丙丁戊己庚辛|"),
            ("粘贴时选中两个字，没再动", NSRange(location: 2, length: 2), nil, "甲乙|戊己庚辛"),
            ("粘贴时选中两个字，后来选了后面的", NSRange(location: 2, length: 2), NSRange(location: 6, length: 2), "甲乙丙丁|戊己庚辛"),
            ("粘贴时选中两个字，后来选的和它有重叠", NSRange(location: 2, length: 2), NSRange(location: 1, length: 2), "甲乙丙丁|戊己庚辛"),
        ] as [(String, NSRange, NSRange?, String)] {
            app.reset(select: atPaste)
            let held = try await holdCopyDirectory(app.folder, options: [])
            app.paste()
            try await app.waitUntilSaving()
            if let later { app.textView.primarySelectedRange = later }
            let selected = app.textView.selectedText
            held.signal()
            try await app.waitForLinks(1, name)
            XCTAssertEqual(app.textWithoutLinks, expected, name)
            if later != nil { try await waitUntil("\(name)：用户选中的还选中着") { app.textView.selectedText == selected } }
            try app.assertEveryAttachmentIsLinked(name)
        }
    }

    /// 附件文件夹名里有冒号：存进这个文件夹，插进去的链接点得开，断链检查也认得。
    func testAttachmentFolderNameWithAColon() async throws {
        let app = try await open(), store = app.shared.store
        store.setAssetFolderSetting(AssetFolderSetting(folderName: "附件:图"), for: try XCTUnwrap(store.workspace(at: app.path.root)))
        app.reset(select: NSRange(location: 8, length: 0))
        app.paste()
        try await waitUntil { app.session.currentText.contains("](") && !app.session.hasPendingAttachments }
        let names = try FileManager.default.contentsOfDirectory(atPath: app.folder.appending(path: "附件:图").path), name = try XCTUnwrap(names.first)
        XCTAssertEqual(names.count, 1)
        let link = "附件%3A图/\(name)"
        XCTAssertTrue(app.session.currentText.contains("![](\(link))"), app.session.currentText)
        await store.rescanAllWorkspacesAsync()
        let report = await app.shared.linkReport(for: app.session)
        XCTAssertEqual(report?.broken.count, 0)
        app.win.openMarkdownLink(link, fromDocument: app.path)
        try await waitUntil { !app.win.dialogs.all.isEmpty }
        guard case .quickLook(let request) = app.win.dialogs.all.first else { return XCTFail("该打开图片") }
        XCTAssertEqual(request.url.lastPathComponent, name)
    }

    /// 选区的位置和长度碰巧又和粘贴时一样，选中的却已经是新写的字：不能换掉。
    func testNewTextInTheSameRangeIsKept() async throws {
        let app = try await open()
        app.reset(select: NSRange(location: 0, length: 2))
        let held = try await holdCopyDirectory(app.folder, options: [])
        app.paste()
        try await app.waitUntilSaving()
        app.textView.insertText("新字")
        app.textView.primarySelectedRange = NSRange(location: 0, length: 2)
        held.signal()
        try await app.waitForLinks(1)
        XCTAssertEqual(app.textWithoutLinks, "新字|丙丁戊己庚辛")
        try await waitUntil { app.textView.selectedText == "新字" }
    }

    /// 接着写：链接在它们前面，光标不动，后面写的字不会跑进链接里。删掉前文：位置跟着往前移。
    func testTypingAndDeletingWhileWaiting() async throws {
        let app = try await open()
        app.reset(select: NSRange(location: 4, length: 0))
        var held = try await holdCopyDirectory(app.folder, options: [])
        app.paste()
        try await app.waitUntilSaving()
        app.textView.insertText("新字")
        held.signal()
        try await app.waitForLinks(1)
        app.textView.insertText("，接着写")
        XCTAssertEqual(app.textWithoutLinks, "甲乙丙丁|新字，接着写戊己庚辛")

        app.reset(select: NSRange(location: 6, length: 0))
        held = try await holdCopyDirectory(app.folder, options: [])
        app.paste()
        try await app.waitUntilSaving()
        app.textView.primarySelectedRange = NSRange(location: 0, length: 4)
        app.textView.deleteBackward()
        held.signal()
        try await app.waitForLinks(1)
        XCTAssertEqual(app.textWithoutLinks, "戊己|庚辛")
        XCTAssertEqual(app.textView.primarySelectedRange, NSRange(location: 0, length: 0))
        try app.assertEveryAttachmentIsLinked()
    }

    /// 正用输入法组字：不打断，组完再插，仍在粘贴的地方。组到一半要关稿就不等了。
    func testLinkDoesNotInterruptAComposition() async throws {
        let app = try await open()
        app.reset(select: NSRange(location: 4, length: 0))
        var held = try await holdCopyDirectory(app.folder, options: [])
        app.paste()
        try await app.waitUntilSaving()
        app.textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        held.signal()
        try await waitUntil { app.attachments.count == 1 }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNotNil(app.textView.markedTextRange, "还在组字")
        app.textView.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0))
        app.textView.insertText("你好")
        try await app.waitForLinks(1)
        app.textView.insertText("呀")
        XCTAssertEqual(app.textWithoutLinks, "甲乙丙丁|你好呀戊己庚辛")

        app.reset(select: NSRange(location: 4, length: 0))
        held = try await holdCopyDirectory(app.folder, options: [])
        app.paste()
        try await app.waitUntilSaving()
        app.textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        held.signal()
        try await waitUntil { app.attachments.count == 1 }
        try await Task.sleep(for: .milliseconds(120))
        let closed = await app.session.closeDocument()
        XCTAssertTrue(closed)
        let text = try app.diskText()
        XCTAssertTrue(text.contains(try XCTUnwrap(app.attachments.first)), text)
        XCTAssertTrue(text.hasSuffix(")ni戊己庚辛\n"), text)
    }

    /// 连着粘贴两次：按先后排开，后一张不会插进前一张的`[]`里。等的时候选了别处的字也留着。
    func testTwoPastesInFlightLineUp() async throws {
        let app = try await open()
        for later in [nil, NSRange(location: 0, length: 2)] {
            app.reset(select: NSRange(location: 4, length: 0))
            let held = try await holdCopyDirectory(app.folder, options: [])
            app.paste()
            try await app.waitUntilSaving()
            app.paste()
            try await Task.sleep(for: .milliseconds(80))
            if let later { app.textView.primarySelectedRange = later }
            held.signal()
            try await app.waitForLinks(2)
            XCTAssertEqual(app.textWithoutLinks, "甲乙丙丁||戊己庚辛")
            if later != nil { try await waitUntil { app.textView.selectedText == "甲乙" } }
            XCTAssertEqual(app.attachments.count, 2)
            try app.assertEveryAttachmentIsLinked()
        }
    }

    /// 等的时候这一篇在别处改过、整篇重新载入了：位置对不上了，插在此刻的光标处，也不换掉此刻选中的字。
    func testReloadWhileWaiting() async throws {
        let app = try await open()
        app.reset(select: NSRange(location: 8, length: 0))
        let saved = await app.session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        let held = try await holdCopyDirectory(app.folder, options: [])
        app.paste()
        try await app.waitUntilSaving()
        app.editor.reloadExternalText("子丑寅卯辰巳午未申酉")
        app.textView.primarySelectedRange = NSRange(location: 1, length: 2)
        held.signal()
        try await waitUntil { app.textView.text.contains("](assets/") }
        XCTAssertTrue(app.textView.text.hasPrefix("子丑寅![]("), app.textView.text)
        XCTAssertTrue(app.textView.text.hasSuffix(")卯辰巳午未申酉"), app.textView.text)
    }

    /// 拖进来的和选区无关，插在系统给的位置（放手的地方），光标进第一张图的`[]`，和原来一样。
    func testDroppedImageGoesWhereItWasDropped() async throws {
        let app = try await open()
        app.reset(select: NSRange(location: 2, length: 2))
        let clipboard = try XCTUnwrap(app.textView.pasteDelegate as? ClipboardModule)
        let item = SlowPasteItem()
        clipboard.textPasteConfigurationSupporting(app.textView, transform: item)
        try await waitUntil { item.isBeingRead }
        item.finishReading()
        try await waitUntil { item.result != nil }
        let start = try XCTUnwrap(app.textView.position(from: app.textView.beginningOfDocument, offset: 6))
        let dropped = try XCTUnwrap(app.textView.textRange(from: start, to: start))
        _ = clipboard.textPasteConfigurationSupporting(app.textView, performPasteOf: try XCTUnwrap(item.result), to: dropped)
        XCTAssertEqual(app.textWithoutLinks, "甲乙丙丁戊己|庚辛")
        XCTAssertEqual(app.textView.primarySelectedRange, NSRange(location: 8, length: 0))
        XCTAssertFalse(app.session.hasPendingAttachments)
    }

    // MARK: - 离开这一页

    /// 切走标签页：编辑器不在窗口上了，图片和链接照样进这一篇，最后存进原件。读图片的时候就切走也一样。
    func testSwitchingAwayWhileWaiting() async throws {
        let app = try await open()
        for leavesBeforeSaving in [false, true] {
            app.reset(select: NSRange(location: 4, length: 0))
            let held = try await holdCopyDirectory(app.folder, options: [])
            app.paste()
            if !leavesBeforeSaving { try await app.waitUntilSaving() }
            app.window.rootViewController = UIViewController()
            held.signal()
            try await app.waitForLinks(1)
            XCTAssertEqual(app.textWithoutLinks, "甲乙丙丁|戊己庚辛")
            try app.assertEveryAttachmentIsLinked()
            app.window.rootViewController = app.editor
        }
        let saved = await app.session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try app.diskText(), app.session.currentText + "\n")
    }

    /// 等着的时候改名：改名等图片和链接都进了正文再关稿，改完名的原件里有链接。
    func testRenamingWaitsForTheLink() async throws {
        let app = try await open()
        app.reset(select: NSRange(location: 4, length: 0))
        let held = try await holdCopyDirectory(app.folder, options: [])
        app.paste()
        try await app.waitUntilSaving()
        app.win.rename(path: app.path, to: "乙.md")
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(app.textView.isEditable, "等的时候照常能写")
        app.textView.insertText("还在写")
        held.signal()
        let renamed = app.folder.appending(path: "乙.md")
        try await waitUntil { FileManager.default.fileExists(atPath: renamed.path) }
        let text = try String(contentsOf: renamed, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("甲乙丙丁![]("), text)
        XCTAssertTrue(text.hasSuffix(")还在写戊己庚辛\n"), text)
        XCTAssertEqual(app.attachments.count, 1)
        XCTAssertTrue(text.contains(try XCTUnwrap(app.attachments.first)), text)
        XCTAssertNil(app.win.pendingErrorAlert)
    }

    /// 不经界面直接关稿也一样：链接先进正文，再存盘、关掉。
    func testClosingWaitsForTheLink() async throws {
        let app = try await open()
        app.reset(select: NSRange(location: 8, length: 0))
        let held = try await holdCopyDirectory(app.folder, options: [])
        app.paste()
        try await app.waitUntilSaving()
        let closing = Task { await app.session.closeDocument() }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertFalse(app.session.isClosed)
        held.signal()
        let closed = await closing.value
        XCTAssertTrue(closed)
        let text = try app.diskText()
        XCTAssertTrue(text.hasPrefix(Self.body + "![]("), text)
        XCTAssertTrue(text.contains(try XCTUnwrap(app.attachments.first)), text)
    }

    // MARK: - 插不进去

    /// 等文件夹的时候文稿不能编辑了（在别处改过，进了冲突）：什么都不留下，也说一声。冲突处理完了照常能粘贴。
    func testPasteRefusedWhileWaitingIsReported() async throws {
        let app = try await open()
        app.reset(select: NSRange(location: 8, length: 0))
        let held = try await holdCopyDirectory(app.folder, options: [])
        app.paste()
        try await app.waitUntilSaving()
        app.session.hasExternalConflict = true
        held.signal()
        try await waitUntil { app.win.toastMessage != nil }
        XCTAssertEqual(app.win.toastMessage, "文稿暂时无法编辑，未粘贴图片")
        XCTAssertEqual(app.attachments, [])
        XCTAssertEqual(app.session.currentText, Self.body)
        try await waitUntil { !app.session.hasPendingAttachments }

        app.session.hasExternalConflict = false
        app.win.toastMessage = nil
        app.paste()
        try await app.waitForLinks(1)
        XCTAssertNil(app.win.toastMessage)
    }

    /// 图片刚存好，文稿就不能编辑了：图片已经在文件夹里，说清楚，不能一声不响。
    func testSavedAttachmentThatCannotBeInsertedIsReported() async throws {
        let app = try await open()
        app.reset(select: NSRange(location: 8, length: 0))
        let save = try XCTUnwrap(app.editor.onSaveAttachment)
        app.editor.onSaveAttachment = { url, name, kind in
            let saved = await save(url, name, kind)
            app.session.hasExternalConflict = true
            return saved
        }
        app.paste()
        try await waitUntil { app.win.toastMessage != nil }
        XCTAssertEqual(app.win.toastMessage, "图片已存入附件文件夹，但无法插入文稿")
        XCTAssertEqual(app.attachments.count, 1)
        XCTAssertEqual(app.session.currentText, Self.body)
        XCTAssertFalse(app.session.hasPendingAttachments)
        app.session.hasExternalConflict = false
    }

    /// 图片还没存好，从大纲里删不掉一节：链接要插回粘贴的地方，那里没了就会插进下一节的标题。存好以后照常能删。
    func testDeletingASectionWaitsForAttachments() async throws {
        let app = try await open()
        app.reset(select: NSRange(location: 0, length: 0))
        app.session.applyExternalBatchReplacement("# 甲\n一\n\n# 乙\n二\n")
        app.textView.primarySelectedRange = NSRange(location: 5, length: 0)
        let held = try await holdCopyDirectory(app.folder, options: [])
        app.paste()
        try await app.waitUntilSaving()
        var asked = await app.win.deleteInOutline("甲", in: app.path)
        XCTAssertFalse(asked)
        XCTAssertEqual(app.win.pendingErrorAlert?.message, "附件尚未保存，请稍后再试。")
        app.win.pendingErrorAlert = nil
        held.signal()
        try await waitUntil { !app.session.hasPendingAttachments }
        XCTAssertTrue(app.session.currentText.contains("](assets/"))
        asked = await app.win.deleteInOutline("甲", in: app.path)
        XCTAssertTrue(asked)
        XCTAssertEqual(app.session.currentText, "# 乙\n二\n")
    }

    /// 还在读图片，文稿就不能编辑了：不往文件夹里存，也说一声。
    func testPasteThatCannotStartIsReported() async throws {
        let app = try await open()
        app.reset(select: NSRange(location: 8, length: 0))
        app.paste()
        app.session.hasExternalConflict = true
        try await waitUntil { app.win.toastMessage != nil }
        XCTAssertEqual(app.win.toastMessage, "文稿暂时无法编辑，未粘贴图片")
        XCTAssertEqual(app.attachments, [])
        XCTAssertEqual(app.session.currentText, Self.body)
        app.session.hasExternalConflict = false
    }

    /// 图片还没读出来（从别的 App 拷来的大图），这一篇就改名关掉了：改名不等它，告诉用户没粘贴进来。
    func testRenamingWhileTheImageIsStillBeingRead() async throws {
        let app = try await open()
        app.reset(select: NSRange(location: 8, length: 0))
        let item = SlowPasteItem()
        let clipboard = try XCTUnwrap(app.textView.pasteDelegate as? ClipboardModule)
        clipboard.textPasteConfigurationSupporting(app.textView, transform: item)
        try await waitUntil { item.isBeingRead }
        app.win.rename(path: app.path, to: "乙.md")
        let renamed = app.folder.appending(path: "乙.md")
        try await waitUntil { FileManager.default.fileExists(atPath: renamed.path) && app.session.isClosed }
        app.win.toastMessage = nil
        item.finishReading()
        try await waitUntil { app.win.toastMessage != nil }
        XCTAssertEqual(app.win.toastMessage, "文稿暂时无法编辑，未粘贴图片")
        XCTAssertEqual(app.attachments, [])
        XCTAssertTrue(item.hasNoResult)
        XCTAssertEqual(try String(contentsOf: renamed, encoding: .utf8), Self.body + "\n")
    }

    // MARK: - 文件夹没了

    /// 等文件夹时，别的程序不经协调把它整个挪走了：原址不该又冒出一个只有图片的文件夹。
    func testAttachmentDoesNotRecreateAFolderThatIsGone() async throws {
        let app = try await open()
        app.reset(select: NSRange(location: 8, length: 0))
        let held = try await holdCopyDirectory(app.folder, options: [])
        app.paste()
        try await app.waitUntilSaving()
        try FileManager.default.moveItem(at: app.folder, to: app.root.appending(path: "挪走"))
        held.signal()
        try await waitUntil { app.win.toastMessage != nil }
        XCTAssertEqual(app.win.toastMessage, "无法将附件保存到文件夹，请检查磁盘空间或权限后重试")
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.folder.path), "原址又冒出了文件夹")
        XCTAssertEqual(app.session.currentText, Self.body)
        await app.session.discardAndCloseDocument()
    }

    // MARK: - 支撑

    @MainActor
    private final class App {
        let root: URL, folder: URL, path: WorkspacePath
        let shared: SharedAppStore, win: WindowModel, session: DocumentSession, editor: EditorViewController, window: UIWindow
        var textView: EditorTextView { editor.textView }

        init(root: URL, shared: SharedAppStore, win: WindowModel, session: DocumentSession, window: UIWindow) {
            self.root = root
            folder = root.appending(path: "Documents/笔记", directoryHint: .isDirectory)
            path = "笔记/甲.md"
            self.shared = shared
            self.win = win
            self.session = session
            self.window = window
            editor = session.editorController(for: win.windowID, preferences: EditorPreferences())
        }

        /// 换回原文，清掉上一轮的附件。
        func reset(select: NSRange) {
            try? FileManager.default.removeItem(at: folder.appending(path: "assets"))
            session.applyExternalBatchReplacement(AttachmentPasteTests.body)
            win.toastMessage = nil
            // 设好选区就能粘贴，用不着成为第一响应者、弹键盘
            textView.primarySelectedRange = select
        }

        func paste() {
            let png = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 4, height: 4)) }
            UIPasteboard.general.setItems([[UTType.png.identifier: png]], options: [:])
            textView.paste(nil)
        }

        /// 图片读出来了，正停在文件夹的协调上。
        func waitUntilSaving() async throws {
            let deadline = Date().addingTimeInterval(5)
            while !session.hasPendingAttachments {
                guard Date() < deadline else {
                    XCTFail("没有开始存附件")
                    throw CancellationError()
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            try await Task.sleep(for: .milliseconds(80))
        }

        func waitForLinks(_ count: Int, _ name: String = "", line: UInt = #line) async throws {
            let deadline = Date().addingTimeInterval(5)
            while session.currentText.components(separatedBy: "](assets/").count - 1 < count || session.hasPendingAttachments {
                guard Date() < deadline else {
                    XCTFail("\(name)：等不到链接，正文 \(session.currentText)", line: line)
                    throw CancellationError()
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        /// 链接换成「|」，看它落在哪。
        var textWithoutLinks: String {
            session.currentText.replacing(/!\[\]\(assets\/[^)]*\)/, with: "|")
        }

        var attachments: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "assets").path)) ?? []).sorted()
        }

        func assertEveryAttachmentIsLinked(_ name: String = "") throws {
            XCTAssertFalse(attachments.isEmpty, name)
            for file in attachments { XCTAssertTrue(session.currentText.contains(file), "\(name)：\(file) 没有链接") }
        }

        func diskText() throws -> String { try String(contentsOf: folder.appending(path: "甲.md"), encoding: .utf8) }
    }

    private func open() async throws -> App {
        let suite = "mdmde.attachmentPaste.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        let folder = documents.appending(path: "笔记", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data((Self.body + "\n").utf8).write(to: folder.appending(path: "甲.md"))
        let defaults = MemoryDefaults()
        let shared = SharedAppStore(store: WorkspaceStore(defaults: defaults, documentsDirectoryURL: documents), defaults: defaults)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        win.openFile("笔记/甲.md")
        let session = try XCTUnwrap(win.documentSession(for: "笔记/甲.md"))
        try await waitUntil { session.isLoaded }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let app = App(root: root, shared: shared, win: win, session: session, window: window)
        window.rootViewController = app.editor
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.isHidden = true
            if !session.isClosed { await session.discardAndCloseDocument() }
            try? FileManager.default.removeItem(at: root)
        }
        return app
    }
}

/// 图片要等测试放行才读得出来的粘贴项（`ICloudFreezeIntegrationTests` 也用）。
@MainActor
final class SlowPasteItem: NSObject, UITextPasteItem {
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var completion: ((Data?, (any Error)?) -> Void)?
        func wait(_ completion: @escaping (Data?, (any Error)?) -> Void) { lock.withLock { self.completion = completion } }
        var isWaiting: Bool { lock.withLock { completion != nil } }
        func open(_ data: Data) { lock.withLock { completion }?(data, nil) }
    }

    let itemProvider = NSItemProvider()
    let localObject: Any? = nil
    let defaultAttributes: [NSAttributedString.Key: Any] = [:]
    private(set) var hasNoResult = false
    private(set) var result: NSAttributedString?
    private let gate = Gate()
    var isBeingRead: Bool { gate.isWaiting }

    override init() {
        super.init()
        itemProvider.registerDataRepresentation(for: .png, visibility: .all) { [gate] completion in
            gate.wait(completion)
            return nil
        }
    }

    func finishReading() {
        gate.open(UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 4, height: 4)) })
    }

    func setResult(string: String) {}
    func setResult(attributedString: NSAttributedString) { result = attributedString }
    func setResult(attachment: NSTextAttachment) {}
    func setNoResult() { hasNoResult = true }
    func setDefaultResult() {}
}

private extension EditorTextView {
    /// 首个主选区里的文字。
    var selectedText: String { (textStorage.string as NSString).substring(with: primarySelectedRange) }
}
