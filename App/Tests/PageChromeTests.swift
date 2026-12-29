// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import SwiftUI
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
            // 滚动条两头离滚动视图上下边多远。开着自动调整时，系统会替它另加一份安全区
            func ends(_ view: UIScrollView) -> (top: CGFloat, bottom: CGFloat) {
                let insets = view.verticalScrollIndicatorInsets, safeArea = view.automaticallyAdjustsScrollIndicatorInsets ? view.safeAreaInsets : .zero
                return (insets.top + safeArea.top, insets.bottom + safeArea.bottom)
            }
            for collapsed in [true, false] {
                try await setToolbar(collapsed: collapsed, in: app)
                try await Task.sleep(for: .milliseconds(600))
                let what = "\(layout.rawValue) 收着\(collapsed)", bar = app.window.safeAreaInsets.top + win.screen.topChromeHeight
                XCTAssertEqual(ends(text).top, bar, accuracy: 1, what)
                XCTAssertEqual(ends(web.scrollView).top, bar, accuracy: 1, what)
                XCTAssertEqual(ends(text).bottom, ends(web.scrollView).bottom, accuracy: 1, what)
            }
            func spaceAfterEnd() async throws -> CGFloat? {
                try await web.callAsyncJavaScript(
                    "return parseFloat(getComputedStyle(document.getElementById('content')).paddingBottom)", contentWorld: .page
                ) as? CGFloat
            }
            func assertBothSidesEndTogether(_ what: String, line: UInt = #line) async throws {
                let own = text.contentInset.bottom + text.textContainerInset.bottom, end = try await spaceAfterEnd(), other = try XCTUnwrap(end)
                XCTAssertEqual(own, other, accuracy: 1, "\(layout.rawValue) \(what)，文末留的空", line: line)
                XCTAssertEqual(ends(text).bottom, ends(web.scrollView).bottom, accuracy: 1, "\(layout.rawValue) \(what)", line: line)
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
            XCTAssertGreaterThanOrEqual(ends(text).bottom, text.contentInset.bottom)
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

    /// 横屏时滚动条照「文件」：右边是刘海、灵动岛就停在它左侧，不钻到后面；没有遮挡就贴着边。正文两边都避开安全区。
    /// 编辑区、预览、起始页、设置一样。量的是滚动条实际画在哪儿：是系统替它让的，看设置的值看不出来。
    func testScrollIndicatorsStayClearOfTheNotch() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        try XCTSkipIf(scene.traitCollection.userInterfaceIdiom == .pad, "iPad 没有刘海")
        addTeardownBlock { @MainActor in
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
            try? await Task.sleep(for: .milliseconds(600))
        }
        // 刘海先在左边，再转到右边
        for orientation in [UIInterfaceOrientation.landscapeRight, .landscapeLeft] {
            try await rotate(scene, to: orientation)
            let app = try await openInAWindow(.landscape, texts: [long], displays: [.split]), win = app.win
            app.window.frame = scene.screen.bounds
            let text = try editor(app).textView, web = try XCTUnwrap(first(WKWebView.self, in: app.window))
            try await waitUntil("占满屏幕") { web.convert(web.bounds, to: nil).maxX == app.window.bounds.width }
            let safeArea = app.window.safeAreaInsets.right
            // 安全区比刘海宽十来点
            let expected = orientation == .landscapeLeft && safeArea > 0 ? safeArea - 16...safeArea + 4 : 0...10

            // 右边多留的那份间距放不下字，算在边距里（extra.css 的 --mdmde-line-end）
            let raw = try await web.callAsyncJavaScript(
                "const s = getComputedStyle(document.getElementById('content')); return parseFloat(s.paddingRight) + parseFloat(s.fontSize) / 8", contentWorld: .page
            )
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(raw as? Double), safeArea + 15.5, "预览的正文避开安全区")
            var gap = try await indicatorGap(in: web.scrollView)
            XCTAssertTrue(expected ~= gap, "预览，安全区\(safeArea)，滚动条离边\(gap)")
            gap = try await indicatorGap(in: text)
            XCTAssertLessThan(gap, 10, "并排时编辑区的贴着中缝")

            win.tapPreview(allowsSplit: true)
            try await waitUntil("只剩编辑区") { text.convert(text.bounds, to: nil).maxX == app.window.bounds.width }
            XCTAssertGreaterThanOrEqual(text.textContainerInset.right, safeArea, "编辑区的正文避开安全区")
            gap = try await indicatorGap(in: text)
            XCTAssertTrue(expected ~= gap, "编辑区，安全区\(safeArea)，滚动条离边\(gap)")

            win.newTab()
            try await waitUntil("起始页") { win.screen.startPage?()?.view.window != nil }
            gap = try await indicatorGap(in: XCTUnwrap(first(UICollectionView.self, in: XCTUnwrap(win.screen.startPage?()?.view))))
            XCTAssertTrue(expected ~= gap, "起始页，安全区\(safeArea)，滚动条离边\(gap)")

            win.presentSettings()
            func settings() -> UIView? { win.screen.settingsPages[SettingsPageID(tab: win.selectedID, place: .main)]?()?.view }
            try await waitUntil("设置") { settings()?.window != nil && app.push.ride == nil }
            gap = try await indicatorGap(in: XCTUnwrap(first(UICollectionView.self, in: XCTUnwrap(settings()))))
            XCTAssertTrue(expected ~= gap, "设置，安全区\(safeArea)，滚动条离边\(gap)")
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

    /// 正在改正文、接着实体键盘时点开地址栏，输入框当场接过键盘，不等搜索页：晚一会儿，头几个字会打进正文，搜索页盖着还看不见。
    /// 都不是时反过来，搜索页出来了才要键盘：弹键盘要占住主线程，抢在前面的话顶栏半天没有反应。
    func testTheAddressFieldTakesOverTheKeyboardWhileEditing() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        let text = try editor(app).textView
        func field() -> EscapableTextField? { app.window.firstInTree { $0 as? EscapableTextField } }
        var wasSearchPageShown: Bool?
        let observer = NotificationCenter.default.addObserver(forName: UITextField.textDidBeginEditingNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { wasSearchPageShown = win.isSearchPageShown }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        for (name, isEditing, hasKeyboard) in [("正在改正文", true, false), ("没在打字", false, false), ("接着实体键盘", false, true)] {
            win.isHardwareKeyboardConnected = { hasKeyboard }
            if isEditing { XCTAssertTrue(text.becomeFirstResponder()) }
            XCTAssertEqual(text.isFirstResponder, isEditing, name)
            wasSearchPageShown = nil
            win.beginAddressEditing()
            try await waitUntil("输入框接过键盘：\(name)") { wasSearchPageShown != nil }
            XCTAssertFalse(text.isFirstResponder, name)
            XCTAssertEqual(wasSearchPageShown, !isEditing && !hasKeyboard, name)
            try await waitUntil("搜索页出来：\(name)") { win.isSearchPageShown }
            win.endAddressEditing()
            // 还在淡出就点开，接着用的是它，头一轮收底栏时欠它的键盘系统会抢先还给它（docs/pitfalls/keyboard.md）
            try await waitUntil("淡出的输入框走了：\(name)") { field() == nil }
        }
    }

    /// 点「×」退出，紧接着又点开：键盘照样出来，路径全选着。头一次的输入框还在淡出，SwiftUI 会接着用它，不新建。
    func testReopeningTheAddressFieldRightAwayBringsBackTheKeyboard() async throws {
        for layout in [Layout.phone, .wide] {
            let app = try await openInAWindow(layout), win = app.win
            func field() -> UITextField? {
                func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
                return app.window.rootViewController.flatMap { all($0.view).lazy.compactMap { $0 as? UITextField }.first { $0.isFirstResponder } }
            }
            win.beginAddressEditing()
            try await waitUntil("头一次") { win.isSearchPageShown && field() != nil }
            // 0 是还没来得及收，1200 是已经收完了
            for gap in [0, 150, 400, 1200] {
                win.addressQuery = "段"
                try await waitUntil("打的字") { field()?.text == "段" }
                win.endAddressEditing()
                try await Task.sleep(for: .milliseconds(gap))
                XCTAssertNil(field(), "退出以后键盘收起来，\(layout)，隔\(gap)毫秒")
                win.beginAddressEditing()
                try await waitUntil("键盘再出来，\(layout)，隔\(gap)毫秒", timeout: 4) { win.isSearchPageShown && field() != nil }
                let reopened = try XCTUnwrap(field())
                XCTAssertEqual(reopened.text, win.currentEditableAddress)
                try await waitUntil("全选，\(layout)，隔\(gap)毫秒", timeout: 2) {
                    reopened.selectedTextRange.flatMap(reopened.text(in:)) == win.currentEditableAddress
                }
            }
            win.endAddressEditing()
            try await waitUntil("搜索页收走") { !win.isSearchPageShown }
            app.close()
        }
    }

    /// 搜着的时候换范围：打了 `%` 的换成文件名，`%` 都去掉，拼音还没上屏也一样，输入框、查询词、选中的那一格三样对得上。平常组字不受打扰。
    func testChoosingFileNamesDropsThePrefixEvenWhileComposing() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        func views<T: UIView>(_ type: T.Type) -> [T] { app.window.rootViewController.map { all($0.view).compactMap { $0 as? T } } ?? [] }
        win.beginAddressEditing()
        try await waitUntil("输入框要到键盘") { win.isSearchPageShown && views(UITextField.self).contains { $0.isFirstResponder } }
        let field = try XCTUnwrap(views(UITextField.self).first { $0.isFirstResponder })
        func scope() throws -> UISegmentedControl { try XCTUnwrap(views(UISegmentedControl.self).first) }
        func choose(_ index: Int) throws {
            let scope = try scope()
            scope.selectedSegmentIndex = index
            scope.sendActions(for: .valueChanged)
        }
        for (typed, composing, left) in [("%", "jia cu", "jia cu"), ("%加粗", nil, "加粗"), ("%% 甲", nil, "甲")] as [(String, String?, String)] {
            field.selectAll(nil)
            field.insertText(typed)
            var query = typed
            if let composing {
                // 一个字母一个字母地打，中间界面一直在更新，拼音不能被打断
                for length in 1...composing.count {
                    field.setMarkedText(String(composing.prefix(length)), selectedRange: NSRange(location: length, length: 0))
                    query = typed + composing.prefix(length)
                    try await waitUntil("查询词跟着变：\(query)") { win.addressQuery == query }
                    try await Task.sleep(for: .milliseconds(30))
                    XCTAssertNotNil(field.markedTextRange, "打到\(query)，组字被打断了")
                }
            }
            try await waitUntil("\(typed)是搜正文") { win.addressQuery == query && (try? scope().selectedSegmentIndex) == 1 }
            try choose(0)
            try await waitUntil("\(typed)换成文件名") { field.text == left && (try? scope().selectedSegmentIndex) == 0 }
            XCTAssertNil(field.markedTextRange)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(win.addressQuery, left)
            XCTAssertEqual(win.quickOpenMode, .files)
            XCTAssertTrue(field.isFirstResponder, "键盘不掉")
            try choose(1)
            try await waitUntil("换回来") { win.quickOpenMode == .text }
            XCTAssertEqual(field.text, left, "换成正文不改查询词")
            try choose(0)
        }
        win.endAddressEditing()
        try await waitUntil("搜索页收走") { !win.isSearchPageShown }
    }

    /// 打着字转屏、拖窗口边，窄顶栏和宽顶栏互换，地址框也换了一个：键盘还在，打的字也在，换回来也一样。
    func testRotatingWhileSearchingKeepsTheKeyboard() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        func field() -> UITextField? {
            func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
            return app.window.rootViewController.flatMap { all($0.view).lazy.compactMap { $0 as? UITextField }.first { $0.isFirstResponder } }
        }
        win.beginAddressEditing()
        try await waitUntil("输入框要到键盘") { win.isSearchPageShown && field() != nil }
        win.addressQuery = "苹果"
        var before = try XCTUnwrap(field())
        for layout in [Layout.landscape, .phone] {
            resize(app.window, to: layout)
            try await waitUntil("换上另一套顶栏，键盘还在：\(layout)") { field().map { $0 !== before } == true }
            before = try XCTUnwrap(field())
            XCTAssertEqual(before.text, "苹果")
            XCTAssertEqual(before.selectedTextRange?.isEmpty, true, "没有全选，接着打不会换掉前面的")
        }
        // 往下滑结果把键盘收了，再转屏也不弹回来
        before.resignFirstResponder()
        try await Task.sleep(for: .milliseconds(100))
        resize(app.window, to: .landscape)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertNil(field(), "键盘自己弹回来了")
        win.endAddressEditing()
        try await waitUntil("搜索页收走") { !win.isSearchPageShown }
    }

    /// SwiftUI放动画时在它自己的线程上取色（长按标签条的一格，灰底淡入）。跟着深浅色变的颜色不在主线程上也取得到，不闪退。
    func testColorsResolveOffTheMainThread() async {
        let colors = [
            EditorPreferences.editorBackgroundColor(usesOLEDBlack: true), EditorPreferences.gutterBackgroundColor(usesOLEDBlack: true),
            StylingModule.Palette.blue, UIColor(ICloudFolderIcon.defaultTint),
        ]
        func resolved(_ style: UIUserInterfaceStyle) async -> [UIColor] {
            await Task.detached { colors.map { $0.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)) } }.value
        }
        let light = await resolved(.light), dark = await resolved(.dark)
        XCTAssertEqual(Array(dark.prefix(2)), [.black, .black], "纯黑背景")
        for (index, pair) in zip(light, dark).enumerated() { XCTAssertNotEqual(pair.0, pair.1, "第\(index)个颜色深浅色下一样") }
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

    /// 目录再短也写在地址栏里，整行居中。设置里的「附件/Local:斟酌笔记」、文稿「Sub/README.md」在 3x 屏上宽度凑得巧，
    /// 系统拿总宽再排一遍时会差约 1e-14，目录不见了，整行偏左。「关于斟酌/法律信息」是本来就好的，用来对照。
    func testAddressBarShowsShortFolderPrefixCentered() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        app.window.overrideUserInterfaceStyle = .light
        let midX = app.window.bounds.midX

        func inkSpan() -> ClosedRange<CGFloat>? {
            let bounds = app.window.bounds, width = Int(bounds.width), height = Int(bounds.height)
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: bounds.size, format: format).image { _ in
                app.window.drawHierarchy(in: CGRect(origin: .zero, size: bounds.size), afterScreenUpdates: true)
            }
            pixels.withUnsafeMutableBytes { bytes in
                CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )!.draw(image.cgImage!, in: CGRect(origin: .zero, size: bounds.size))
            }
            let top = Int((app.window.safeAreaInsets.top + 8).rounded())
            let bottom = min(height, Int((app.window.safeAreaInsets.top + 36).rounded()))
            let left = 34, right = width - 34
            var minX = width, maxX = -1
            for y in top..<bottom {
                for x in left..<right {
                    let i = (y * width + x) * 4
                    if pixels[i] < 195 && pixels[i + 1] < 195 && pixels[i + 2] < 195 {
                        minX = min(minX, x)
                        maxX = max(maxX, x)
                    }
                }
            }
            return minX <= maxX ? CGFloat(minX)...CGFloat(maxX) : nil
        }

        // 1. 设置「附件/Local:斟酌笔记」：短目录前缀必须画出且整行居中
        let workspace = try XCTUnwrap(win.store.workspace(at: WorkspaceStore.defaultWorkspacePath))
        let assetPlace = SettingsPlace.assetFolder(.folder(workspace.id))
        win.presentSettings(at: assetPlace)
        try await waitUntil("打开附件文件夹设置") { win.currentPage == .settings(assetPlace) && app.push.ride == nil }
        try await Task.sleep(for: .milliseconds(300))
        let assetSpan = try XCTUnwrap(inkSpan(), "附件/Local:斟酌笔记 应画出文字")
        XCTAssertEqual((assetSpan.lowerBound + assetSpan.upperBound) / 2, midX, accuracy: 2.5, "附件/Local:斟酌笔记 应居中（实际 \(assetSpan)）")
        XCTAssertGreaterThan(assetSpan.upperBound - assetSpan.lowerBound, 140, "「附件/」不应消失（实际宽 \(assetSpan.upperBound - assetSpan.lowerBound)）")

        // 2. 较长目录「关于斟酌/法律信息」
        win.presentSettings(at: .legal)
        try await waitUntil("打开法律信息") { win.currentPage == .settings(.legal) && app.push.ride == nil }
        try await Task.sleep(for: .milliseconds(300))
        let legalSpan = try XCTUnwrap(inkSpan(), "关于斟酌/法律信息 应画出文字")
        XCTAssertEqual((legalSpan.lowerBound + legalSpan.upperBound) / 2, midX, accuracy: 2.5, "关于斟酌/法律信息 应居中（实际 \(legalSpan)）")

        // 3. 文稿「Sub/README.md」：比不在文件夹里的同名文稿宽，也居中
        let rootDoc = try await win.store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "README")
        let folder = try await win.store.createFolder(in: WorkspaceStore.defaultWorkspacePath, named: "Sub")
        let nestedDoc = try await win.store.createDocument(in: folder, named: "README")

        win.openFile(rootDoc)
        try await waitUntil("打开根文稿") { win.currentDocument == rootDoc && app.push.ride == nil }
        try await Task.sleep(for: .milliseconds(300))
        let rootSpan = try XCTUnwrap(inkSpan(), "README.md 应画出文字")
        XCTAssertEqual((rootSpan.lowerBound + rootSpan.upperBound) / 2, midX, accuracy: 2.5, "README.md 应居中（实际 \(rootSpan)）")

        win.openFile(nestedDoc)
        try await waitUntil("打开子目录文稿") { win.currentDocument == nestedDoc && app.push.ride == nil }
        try await Task.sleep(for: .milliseconds(300))
        let nestedSpan = try XCTUnwrap(inkSpan(), "Sub/README.md 应画出文字")
        XCTAssertEqual((nestedSpan.lowerBound + nestedSpan.upperBound) / 2, midX, accuracy: 2.5, "Sub/README.md 应居中（实际 \(nestedSpan)）")
        XCTAssertGreaterThan(
            (nestedSpan.upperBound - nestedSpan.lowerBound) - (rootSpan.upperBound - rootSpan.lowerBound), 25,
            "「Sub/」应真正画出（根 \(rootSpan)，子目录 \(nestedSpan)）"
        )
    }

    /// 竖直滚动条离滚动视图右边缘多远。滚动条是滚动视图里又细又长、靠右的那个子视图。
    private func indicatorGap(in view: UIScrollView, file: StaticString = #filePath, line: UInt = #line) async throws -> CGFloat {
        var bar: CGRect?
        try await waitUntil(file: file, line: line) {
            // 滚动条过一会儿就淡出，还没找到就接着闪
            view.flashScrollIndicators()
            bar = view.subviews.map(\.frame).first { $0.width > 0 && $0.width < 12 && $0.height > 30 && $0.midX > view.bounds.midX }
            return bar != nil
        }
        return view.bounds.maxX - (try XCTUnwrap(bar, file: file, line: line)).maxX
    }
}
