// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import WebKit
import XCTest
@testable import MDMdE

/// 从「链接与引用」面板、带 `#标题` 的链接跳过去，在真窗口里停在哪儿、看不看得见。
/// 打开的是哪一篇、第几行，在 `DocumentTabTests`、`LinkCheckTests` 里核对。
@MainActor
final class LinkJumpTests: SwipeTestCase {
    /// 「第二节」在第 202 行（从 0 数）。
    private let long = "# 开头\n\n" + String(repeating: "正文正文。\n\n", count: 100) + "## 第二节\n\n" + String(repeating: "后面的字。\n\n", count: 100)

    /// 并排着跳去一篇以前在仅预览里看过的：刚切到那一页时，编辑区要照预览看过的地方对过去，不能把刚跳到的拉回来。
    func testJumpsInSplitStayWhereTheyLand() async throws {
        for (name, jump) in [
            ("带标题的链接", { win, target, source in win.openMarkdownLink("甲.md#第二节", fromDocument: source, inNewTab: true) }),
            ("引用里的一行", { win, target, _ in win.openFile(target, atOneBasedLine: 203) }),
        ] as [(String, (WindowModel, WorkspacePath, WorkspacePath) -> Void)] {
            let app = try await openInAWindow(.wide, inNewTab: true, texts: [long, "[去](甲.md#第二节)\n\n" + long]), win = app.win
            let target = try XCTUnwrap(win.documentSession(for: app.docs[0], tabID: win.tabs[0].id))
            win.selectTab(win.tabs[0].id, animated: false)
            win.showPreview(.inPlace, allowsSplit: true)
            try await waitUntil("\(name)：预览画好") { self.preview(in: app).map { $0.scrollView.contentSize.height > 3000 } == true }
            // 真的滚网页，由它自己回报看到哪儿。刚画完的一小会儿它不回报，多滚几次
            let scrollView = try XCTUnwrap(preview(in: app)).scrollView
            try await waitUntil("\(name)：记下预览的位置") {
                scrollView.setContentOffset(CGPoint(x: 0, y: scrollView.contentOffset.y == 2000 ? 2010 : 2000), animated: false)
                return (target.previewScrolledLine(for: win.windowID) ?? 0) > 20
            }
            win.selectTab(win.tabs[1].id, animated: false)
            win.showPreview(.split, allowsSplit: true)
            XCTAssertEqual(win.currentDisplay, .split)

            jump(win, app.docs[0], app.docs[1])
            XCTAssertEqual(win.currentDocument, app.docs[0], name)
            XCTAssertEqual(win.currentDisplay, .split, name)
            let editor = try XCTUnwrap(target.existingEditorController(for: win.windowID))
            try await waitUntil("\(name)：编辑区跳到，停在\(editor.currentTopLine)") { abs(editor.currentTopLine - 202) < 3 }
            // 机器忙的时候网页一秒还没载入完
            try await waitUntil("\(name)：预览画好") { win.isCurrentPageDrawn }
            // 对过去的那一下在切到这一页 0.3 秒以后
            try await Task.sleep(for: .milliseconds(800))
            XCTAssertEqual(editor.currentTopLine, 202, accuracy: 3, name)
            let shown = try await topLine(in: app)
            XCTAssertEqual(shown, 202, accuracy: 3, "\(name)：预览也停在那里")
            app.close()
        }
    }

    /// 断链在编辑区里弹一下。在很长的一段末尾也滚到看得见的地方；正文已经改过、那里不是它了就不弹；预览里不弹。
    /// 面板是从文件列表打开的也一样，只要点的就是当前页这一篇。
    func testBrokenLinksFlashWhereTheyCanBeSeen() async throws {
        let paragraph = String(repeating: "海面上没有风，船身却一直在轻轻地晃。", count: 70)
        let app = try await openInAWindow(
            .phone, texts: ["# 开头\n\n[短](没有甲.md)在这里。\n\n\(paragraph)[长](没有乙.md)。\n\n\(long)"], displays: [.edit]
        )
        let win = app.win, path = app.docs[0], session = try XCTUnwrap(win.documentSession(for: path))
        let found = await win.shared.linkReport(for: session)
        let items = try XCTUnwrap(found).broken
        XCTAssertEqual(items.map(\.source), ["[短](没有甲.md)", "[长](没有乙.md)"])
        let textView = try XCTUnwrap(session.existingEditorController(for: win.windowID)).textView
        for (item, jump) in [(items[0], win.jumpToLink), (items[1], win.jumpToLink), (items[0], win.openLink), (items[1], win.openLink)] {
            XCTAssertEqual(app.window.highlightedPoints, 0, "\(item.source)：还没弹")
            jump(item, path)
            try await waitUntil("\(item.source)弹出来") { app.window.highlightedPoints > 500 }
            try await waitUntil("\(item.source)收掉", timeout: 5) { app.window.highlightedPoints == 0 }
            // 后面几轮布局没有把它挪走，也没有停在底栏后面
            let end = try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: item.link.start + item.link.length))
            let bottom = textView.caretRect(for: end).maxY - textView.contentOffset.y
            XCTAssertLessThan(bottom, textView.bounds.height * 0.7, item.source)
            XCTAssertGreaterThan(bottom, textView.adjustedContentInset.top, item.source)
        }

        let short = items[0]
        session.applyExternalBatchReplacement("# 开头\n\n新加了一段，\n\n" + session.currentText)
        win.jumpToLink(short, inDocument: path)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(app.window.highlightedPoints, 0, "那里已经是别的字了")

        win.showPreview(.inPlace, allowsSplit: false)
        let again = await win.shared.linkReport(for: session)
        let moved = try XCTUnwrap(XCTUnwrap(again).broken.first)
        win.jumpToLink(moved, inDocument: path)
        XCTAssertEqual(session.readingLine(for: win.windowID, previewOnly: true), moved.link.line)
        win.openLink(moved, inDocument: path)
        XCTAssertEqual(win.currentDisplay, .preview, "正看着预览，不切成编辑")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(app.window.highlightedPoints, 0, "预览里只滚过去")
    }

    private func preview(in app: App) -> WKWebView? { first(WKWebView.self, in: app.window) }

    private func topLine(in app: App) async throws -> Double {
        let line = try await XCTUnwrap(preview(in: app)).callAsyncJavaScript("return MDPreview.topLine()", contentWorld: .page)
        return try XCTUnwrap(line as? Double)
    }
}
