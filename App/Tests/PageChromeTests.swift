// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import WebKit
import XCTest
@testable import MDMdE

/// 整页摆在一起才看得出的：顶栏什么时候收放、滚动条停在哪、并排的两边对不对得上、底色一不一样。
/// 顶栏跟着手指收放的规则在包里测（`ScrollChromeModelTests`）。
@MainActor
final class PageChromeTests: SwipeTestCase {
    private let long = (1...240).map { "第\($0)段，用来把正文撑长。" }.joined(separator: "\n\n")

    private func editor(_ app: App) throws -> EditorViewController {
        try XCTUnwrap(XCTUnwrap(app.win.existingSession(for: app.win.currentTab)).existingEditorController(for: app.win.windowID))
    }

    /// 像手指那样把正文拖到 `end`，松手停住。
    private func drag(_ text: UITextView, to end: CGFloat) async throws {
        let start = text.contentOffset.y
        text.delegate?.scrollViewWillBeginDragging?(text)
        for step in 1...12 {
            text.contentOffset.y = start + (end - start) * CGFloat(step) / 12
            try await Task.sleep(for: .milliseconds(16))
        }
        text.delegate?.scrollViewDidEndDragging?(text, willDecelerate: false)
    }

    /// 收起或展开顶栏，正文停在中间。
    private func setToolbar(collapsed: Bool, in app: App) async throws {
        let text = try editor(app).textView
        try await drag(text, to: 1400)
        if !collapsed { try await drag(text, to: 1100) }
        try await waitUntil(collapsed ? "顶栏收起" : "顶栏展开") { app.win.screen.isTopChromeExpanded != collapsed }
    }

    /// 顶栏收着时切到预览、切回来，还收着；展开的也还展开。在原位、在新标签页、并排都一样。换一篇文稿才展开。
    func testSwitchingToThePreviewKeepsTheToolbar() async throws {
        for (layout, modes) in [(Layout.phone, [PreviewMode.inPlace, .newTab]), (.landscape, [.inPlace, .split])] {
            let app = try await openInAWindow(layout, texts: [long, long]), win = app.win
            for mode in modes {
                for collapsed in [true, false] {
                    let what = "\(layout.rawValue) \(mode) 收着\(collapsed)"
                    try await setToolbar(collapsed: collapsed, in: app)
                    win.showPreview(mode, allowsSplit: true)
                    try await waitUntil("\(what)，画好") { win.isCurrentPageDrawn }
                    try await Task.sleep(for: .milliseconds(900))
                    XCTAssertEqual(win.screen.isTopChromeExpanded, !collapsed, "\(what)，打开预览")
                    win.tapPreview(allowsSplit: true)
                    try await Task.sleep(for: .milliseconds(900))
                    XCTAssertEqual(win.currentDisplay, .edit)
                    XCTAssertEqual(win.screen.isTopChromeExpanded, !collapsed, "\(what)，收起预览")
                }
            }
            try await setToolbar(collapsed: true, in: app)
            win.openFile(app.docs[0])
            try await waitUntil("换一篇就展开") { win.screen.isTopChromeExpanded }
            app.close()
        }
    }

    /// 编辑区里很长、预览里只有一行的文稿：收着顶栏切过去，那边滚不动，收着就再也滚不出来了，要展开。
    func testAPreviewTooShortToScrollShowsTheToolbar() async throws {
        let app = try await openInAWindow(.phone, texts: ["一行\n\n<!--\n\(long)\n-->\n"]), win = app.win
        try await setToolbar(collapsed: true, in: app)
        win.showPreview(.inPlace, allowsSplit: false)
        try await waitUntil("画好") { win.isCurrentPageDrawn }
        try await waitUntil("展开", timeout: 5) { win.screen.isTopChromeExpanded }
    }

    /// 横屏手机打字时顶栏收成小胶囊；收起键盘还收着，不自己弹开，往回滚才展开。停在最顶上的收起键盘就展开：那里滚不出来。
    func testHidingTheKeyboardInLandscapeLeavesTheToolbarCollapsed() async throws {
        let app = try await openInAWindow(.landscape, texts: [long]), win = app.win, size = app.window.bounds.size
        let text = try editor(app).textView
        // 测试窗口横着放在竖着的屏幕上，真键盘碰不到它，只发通知
        func showKeyboard() async throws {
            NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [
                UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: CGRect(x: 0, y: size.height - 284, width: size.width, height: 284)),
            ])
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertFalse(win.screen.isTopChromeExpanded, "打字时收着")
        }
        func hideKeyboard() async throws {
            for name in [UIResponder.keyboardWillHideNotification, UIResponder.keyboardDidHideNotification] {
                NotificationCenter.default.post(name: name, object: nil)
            }
            try await Task.sleep(for: .milliseconds(900))
        }
        for collapsed in [true, false] {
            try await setToolbar(collapsed: collapsed, in: app)
            try await showKeyboard()
            try await hideKeyboard()
            XCTAssertFalse(win.screen.isTopChromeExpanded, "打字以前收着\(collapsed)")
        }
        try await drag(text, to: text.contentOffset.y - 300)
        try await waitUntil("往回滚就展开") { win.screen.isTopChromeExpanded }

        text.contentOffset.y = -text.adjustedContentInset.top
        try await showKeyboard()
        try await hideKeyboard()
        XCTAssertTrue(win.screen.isTopChromeExpanded, "停在最顶上")
    }

    /// 滚动条的上端贴着顶栏此刻的下沿：展开时不钻到它后面，收起时不空着一截，两边一样高；打字时下端都在格式条上面。
    /// 文末底下留的空也一样，一边滚到底，另一边也到底。
    func testScrollIndicatorsOnBothSidesFollowTheToolbar() async throws {
        for layout in [Layout.landscape, .wide] {
            let app = try await openInAWindow(layout, texts: [long], displays: [.split]), win = app.win
            let text = try editor(app).textView, web = try XCTUnwrap(first(WKWebView.self, in: app.window))
            for collapsed in [true, false] {
                try await setToolbar(collapsed: collapsed, in: app)
                try await Task.sleep(for: .milliseconds(600))
                let what = "\(layout.rawValue) 收着\(collapsed)", bar = app.window.safeAreaInsets.top + win.screen.topChromeHeight
                XCTAssertEqual(text.verticalScrollIndicatorInsets.top, bar, accuracy: 1, what)
                XCTAssertEqual(web.scrollView.verticalScrollIndicatorInsets.top, bar, accuracy: 1, what)
                XCTAssertEqual(text.verticalScrollIndicatorInsets.bottom, web.scrollView.verticalScrollIndicatorInsets.bottom, accuracy: 1, what)
            }
            func spaceAfterEnd() async throws -> CGFloat? {
                try await web.callAsyncJavaScript(
                    "return parseFloat(getComputedStyle(document.getElementById('content')).paddingBottom)", contentWorld: .page
                ) as? CGFloat
            }
            func assertBothSidesEndTogether(_ what: String, line: UInt = #line) async throws {
                let own = text.contentInset.bottom + text.textContainerInset.bottom, end = try await spaceAfterEnd(), other = try XCTUnwrap(end)
                XCTAssertEqual(own, other, accuracy: 1, "\(layout.rawValue) \(what)，文末留的空", line: line)
                XCTAssertEqual(
                    text.verticalScrollIndicatorInsets.bottom, web.scrollView.verticalScrollIndicatorInsets.bottom, accuracy: 1,
                    "\(layout.rawValue) \(what)", line: line
                )
            }
            try await assertBothSidesEndTogether("没在打字")
            guard layout == .wide else { app.close(); continue }

            // 键盘、格式条贴着屏幕底边，窗口也要占满屏幕才碰得到
            app.window.frame = try XCTUnwrap(app.window.windowScene).screen.bounds
            try await waitUntil("占满屏幕") { text.bounds.height == app.window.bounds.height }
            guard win.showsEditor, win.currentDisplay == .split else { app.close(); continue }
            XCTAssertTrue(text.becomeFirstResponder())
            try await waitUntil("格式条出来") { text.contentInset.bottom > 0 }
            try await Task.sleep(for: .milliseconds(900))
            XCTAssertGreaterThanOrEqual(text.verticalScrollIndicatorInsets.bottom, text.contentInset.bottom)
            try await assertBothSidesEndTogether("打着字")
            // 键盘收完才关窗口（docs/pitfalls/keyboard.md）
            let hidden = expectation(forNotification: UIResponder.keyboardDidHideNotification, object: nil)
            text.resignFirstResponder()
            await fulfillment(of: [hidden], timeout: 10)
            try await Task.sleep(for: .milliseconds(600))
            try await assertBothSidesEndTogether("收起键盘")
            app.close()
        }
    }

    /// iPad 上窗口不占满屏幕时，系统把深色的底色从纯黑抬成深灰：并排的两边、只看预览时都跟着，不留一块纯黑。
    /// 设置里开了「纯黑背景」的两边都是纯黑。
    func testPreviewSharesTheEditorsBackground() async throws {
        let app = try await openInAWindow(.wide, texts: ["# 标题\n\n一段字"], displays: [.split]), win = app.win
        let root = try XCTUnwrap(app.window.rootViewController), size = app.window.bounds.size
        // 两边正文下面空着的地方。左边三百来点是文件列表
        let sides = [0.45, 0.85].map { CGRect(x: size.width * $0, y: size.height * 0.7, width: 40, height: 40) }
        func check(_ expected: UInt8, _ what: String) async throws {
            for (side, name) in zip(sides, ["编辑区", "预览"]) {
                func share() -> Int { app.window.countPoints(in: side) { abs(Int($0) - Int(expected)) < 4 && abs(Int($2) - Int(expected)) < 6 } }
                try? await waitUntil("\(what)，\(name)", timeout: 5) { share() == 1600 }
                XCTAssertEqual(share(), 1600, "\(what)，\(name)")
            }
        }
        root.overrideUserInterfaceStyle = .light
        try await check(255, "浅色")
        root.overrideUserInterfaceStyle = .dark
        try await check(0, "深色，占满屏幕")
        root.traitOverrides.userInterfaceLevel = .elevated
        try await check(28, "深色，窗口化")
        win.editorPreferences.usesOLEDBlack = true
        try await check(0, "深色，窗口化，纯黑背景")
    }

    /// 从别的文稿切回并排：两边停在同一行，哪怕上次离开时窄屏只剩预览、只有预览滚过。
    func testReturningToASplitTabLinesUpBothSides() async throws {
        let app = try await openInAWindow(.wide, inNewTab: true, texts: [long, long], displays: [.edit, .edit]), win = app.win
        win.showPreview(.split, allowsSplit: true)
        let split = win.selectedID, text = try editor(app).textView, controller = try editor(app)
        try await waitUntil("并排画好") { win.isCurrentPageDrawn }
        resize(app.window, to: .phone)
        try await waitUntil("只剩预览") { !win.showsEditor }
        try await Task.sleep(for: .milliseconds(800))
        let web = try XCTUnwrap(first(WKWebView.self, in: app.window))
        web.scrollView.delegate?.scrollViewWillBeginDragging?(web.scrollView)
        web.scrollView.setContentOffset(CGPoint(x: 0, y: 5200), animated: false)
        try await Task.sleep(for: .milliseconds(800))
        win.selectTab(win.tabs[0].id, animated: false)
        try await waitUntil("换到另一篇") { win.isCurrentPageDrawn }
        resize(app.window, to: .wide)
        try await Task.sleep(for: .milliseconds(800))
        win.selectTab(split, animated: false)
        try await waitUntil("并排又画好") { win.isCurrentPageDrawn && text.window != nil }
        try await Task.sleep(for: .milliseconds(1200))
        let shown = try await first(WKWebView.self, in: app.window)?.callAsyncJavaScript("return MDPreview.topLine()", contentWorld: .page) as? Double
        XCTAssertGreaterThan(try XCTUnwrap(shown), 60, "预览停在滚到的地方")
        XCTAssertEqual(controller.currentTopLine, try XCTUnwrap(shown), accuracy: 3, "两边停在同一行")
    }

    /// 并排着切到另一篇：预览还没换上字的那一会儿露出底色，不留着上一篇的字。
    func testSwitchingDocumentsInSplitDoesNotShowTheOldPreview() async throws {
        // 一篇密一篇疏：编辑区那边疏了，就是屏幕已经换过来了
        let dense = (1...200).map { _ in String(repeating: "黑", count: 60) }.joined(separator: "\n\n")
        let sparse = (1...200).map { _ in "一" }.joined(separator: "\n\n")
        let app = try await openInAWindow(.wide, inNewTab: true, texts: [sparse, dense], displays: [.split, .split]), win = app.win
        app.window.overrideUserInterfaceStyle = .light
        let size = app.window.bounds.size
        func ink(atX x: CGFloat) -> Int {
            app.window.countPoints(in: CGRect(x: size.width * x, y: size.height * 0.3, width: 200, height: size.height * 0.5)) { r, _, _ in r < 100 }
        }
        func editorInk() -> Int { ink(atX: 0.4) }
        func previewInk() -> Int { ink(atX: 0.65) }
        for round in 1...3 {
            try await waitUntil("密的那篇画好") { win.isCurrentPageDrawn && previewInk() > 1500 && editorInk() > 1500 }
            win.selectTab(win.tabs[0].id, animated: false)
            var looks = 0
            while !win.isCurrentPageDrawn {
                try await Task.sleep(for: .milliseconds(4))
                let hasSwitched = editorInk() < 700, old = previewInk()
                guard hasSwitched, !win.isCurrentPageDrawn else { continue }
                XCTAssertLessThan(old, 50, "第\(round)次切换，第\(looks + 1)眼，还没画好就露出了上一篇")
                looks += 1
            }
            XCTAssertGreaterThan(looks, 0, "前提：看到过还没画好的时候")
            try await waitUntil("疏的那篇画好，露出来") { previewInk() > 50 }
            win.selectTab(win.tabs[1].id, animated: false)
        }
    }
}
