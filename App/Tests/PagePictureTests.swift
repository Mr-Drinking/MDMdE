// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import SwiftUI
import WebKit
import XCTest
@testable import MDMdE

/// 离开一页时留下的画面：侧滑时垫在底下，落地时盖着真页面（docs/safari-tabs.md「侧滑返回来时路」）。
/// 按字节封顶在 `ByteCappedCacheTests`，换账号时作废在 `ICloudFreezeIntegrationTests`。
@MainActor
final class PagePictureTests: SwipeTestCase {
    private static func text(_ word: String) -> String {
        (1...80).map { "## 第\($0)节\n\n\(word)是写Markdown的编辑器，**文稿就是普通的文件**，存在你选择的文件夹里。\n\n- 一条\n- 又一条\n" }.joined(separator: "\n")
    }
    private let texts: [String?] = [text("甲"), text("乙"), text("丙")]

    // MARK: 落地

    /// 滑回去，从换好页的那一刻起，不管盖没盖着、撤没撤掉，一直是离开时的样子，一个像素都不错开，连顶栏底下渐隐的那一截也一样。
    /// 退回来时滑走的那一页，在屏幕外面才拍，正文也要一样；虚化可能画了两层，只比它下面的。
    func testLandingLooksTheSameAsWhenThePageWasLeft() async throws {
        for layout in Layout.allCases {
            for display in [DocDisplay.edit, .preview, .split] where display != .split || layout != .phone {
                let app = try await openInAWindow(layout, texts: Array(texts.prefix(2)), displays: [display, display])
                try await go(app) { $0.goBackAlongTrail() }
                try await scroll(app, to: 900)
                try await expandTopChrome(app)
                let first = screenshot(app)
                try await go(app) { $0.goForwardAlongTrail() }
                try await scroll(app, to: 600)
                try await expandTopChrome(app)
                let second = screenshot(app)
                for (back, expected) in [(true, first), (false, second)] {
                    let name = "\(layout.rawValue) \(display) \(back ? "返回" : "前进")"
                    // 一直在截屏，网页画得慢，不要赶上「最多盖多久」
                    app.swipe.longestCover = .seconds(30)
                    try await letGo(app, back: back)
                    let picture = try XCTUnwrap(app.swipe.destination?.picture, "\(name)：应该有画面")
                    XCTAssertEqual(picture.hasEdgeEffect, back, name)
                    try await waitUntil("\(name) 换页") { app.win.currentDocument == app.docs[back ? 0 : 1] }
                    // 编辑区当场就位，网页要盖一会儿
                    XCTAssertEqual(app.swipe.covering != nil, display != .edit, name)
                    // 并排时网页那一半上屏的那一下，系统会给两半的虚化重新配一次
                    try await assertStaysLike(expected, app, name, below: back && display != .split ? 0 : 32)
                }
                app.close()
            }
        }
    }

    /// 从此刻到侧滑收了尾、再过半秒，屏幕上一直是这个样子。`below` 见 `difference`。
    private func assertStaysLike(_ expected: Pixels, _ app: App, _ name: String, below: CGFloat) async throws {
        // 换页的这一帧还没画到屏幕上
        try await Task.sleep(for: .milliseconds(20))
        let start = Date()
        // iPad 大小的截一次要两三百毫秒，光看时间的话，收尾以后可能一次都没截到
        var end = start.addingTimeInterval(0.5), samplesAfterwards = 0
        while samplesAfterwards < 3 || Date() < end {
            if app.swipe.isActive {
                guard Date().timeIntervalSince(start) < 20 else { return XCTFail("\(name)：一直没收尾") }
                end = Date().addingTimeInterval(0.5)
                samplesAfterwards = 0
            } else {
                samplesAfterwards += 1
            }
            let state = app.swipe.covering == nil ? "没盖着" : "盖着\(app.swipe.cover)", shot = screenshot(app)
            if let difference = difference(expected, shot, in: app, below: below) {
                XCTFail("\(name)，\(Int(Date().timeIntervalSince(start) * 1000))毫秒，\(state)：\(difference)")
            }
            try await Task.sleep(for: .milliseconds(8))
        }
    }

    // MARK: 什么时候留

    /// 不管从哪个入口离开，要滑得回去、滑得过去的那一页都留下了画面，而且是离开那一刻的样子。
    func testEveryWayOfLeavingAPageKeepsItsPicture() async throws {
        typealias Way = (name: String, back: Bool, leave: @MainActor (App) async throws -> Void)
        let ways: [Way] = [
            ("打开另一篇", true, { $0.win.openFile($0.docs[2]) }),
            ("点链接", true, { $0.win.openMarkdownLink("丙.md", fromDocument: $0.docs[1], inNewTab: false) }),
            ("按钮后退", false, { $0.win.navBehavior = .previousFile; $0.win.tapBack(usesSidebar: false) }),
            ("菜单里的返回", false, { $0.win.goBackAlongTrail() }),
            ("从历史里跳", false, { $0.win.jumpToHistory(index: 1) }),
            ("滑回去", false, { [self] in try await swipe($0) }),
        ]
        for way in ways {
            let app = try await openInAWindow(.phone, texts: texts)
            // 停在乙上，前后都有页。丙的那一条往前走的历史，打开别的时会被换掉
            try await go(app) { $0.goBackAlongTrail() }
            XCTAssertEqual(app.win.currentDocument, app.docs[1])
            try await scroll(app, to: 700)
            let before = screenshot(app), region = app.win.screen.layout.content
            try await way.leave(app)
            try await settle(app)
            XCTAssertNotEqual(app.win.currentDocument, app.docs[1], way.name)
            let picture = try XCTUnwrap(app.win.trailPicture(back: way.back), "\(way.name)：没有留下画面")
            XCTAssertNil(difference(before, pixels(of: picture.image), in: app, below: 32), "\(way.name)：不是离开时的样子")
            XCTAssertEqual(picture.frame, CGRect(x: 0, y: 0, width: region.width, height: region.maxY), way.name)
            app.close()
        }
    }

    /// 起手不拍，滑一半弹回来也不拍：拍一张占住主线程两帧，手指会觉得顿。
    func testStartingToSwipeTakesNoPicture() async throws {
        let app = try await openInAWindow(.phone, texts: Array(texts.prefix(2))), win = app.win
        win.shared.pagePictures.removeAll()
        win.setThumbnail(nil, for: win.selectedID)
        app.hand.onBegan(.content)
        try await drag(app.hand, to: 60)
        XCTAssertNil(win.tabSnapshots[win.selectedID])
        app.hand.onCancelled()
        try await waitUntil { !app.swipe.isActive }
        XCTAssertEqual(win.shared.pagePictures.count, 0)
    }

    /// 拍出来是一片空白的不留，露出来的宁可是文字；原来那一张也不能留着，它是有字时的样子。
    func testABlankPageLeavesNoPicture() async throws {
        let app = try await openInAWindow(.phone, texts: Array(texts.prefix(2))), win = app.win
        try await go(app) { $0.goBackAlongTrail() }
        try await go(app) { $0.goForwardAlongTrail() }
        XCTAssertNotNil(win.trailPicture(back: true))
        try await go(app) { $0.goBackAlongTrail() }
        win.shared.pagePictures.removeAll { $0.entry.page == .document(app.docs[1]) }
        win.documentSession(for: app.docs[0])?.applyExternalBatchReplacement("")
        try await Task.sleep(for: .milliseconds(200))
        try await go(app) { $0.goForwardAlongTrail() }
        XCTAssertEqual(win.shared.pagePictures.count, 0)
    }

    // MARK: 过没过时

    /// 有一样和离开时不同，就不用，露出来的是文字；变回去了照常用。
    func testAPictureIsUsedOnlyWhileNothingHasChanged() async throws {
        typealias Change = (name: String, make: @MainActor (App) -> Void, undo: (@MainActor (App) -> Void)?)
        let changes: [Change] = [
            ("换深浅色", { $0.window.overrideUserInterfaceStyle = .dark }, { $0.window.overrideUserInterfaceStyle = .light }),
            ("转屏", { [self] in resize($0.window, to: .landscape) }, { [self] in resize($0.window, to: .phone) }),
            // 不在屏幕上的编辑器停在哪儿只认记着的那一行，改它的滚动点数不算（`EditorViewController.place`）
            ("跳到别处", { $0.win.documentSession(for: $0.docs[0])?.existingEditorController(for: $0.win.windowID)?.scrollToZeroBasedLine(60) }, nil),
            ("改了字", { $0.win.documentSession(for: $0.docs[0])?.applyExternalBatchReplacement("新写的") }, nil),
            ("换字号", { $0.win.editorPreferences.fontSizeOffset += 3 }, nil),
        ]
        for change in changes {
            let app = try await openInAWindow(.phone, texts: Array(texts.prefix(2))), win = app.win
            app.window.overrideUserInterfaceStyle = .light
            try await go(app) { $0.goBackAlongTrail() }
            try await scroll(app, to: 900)
            try await go(app) { $0.goForwardAlongTrail() }
            func isUsed() -> Bool { win.trailPicture(back: true) != nil }
            XCTAssertTrue(isUsed(), change.name)
            change.make(app)
            try await settle(app)
            XCTAssertFalse(isUsed(), "\(change.name)以后还在用")
            // 退回文字：手指底下有东西可看
            app.hand.onBegan(.content)
            try await drag(app.hand, to: 60)
            XCTAssertNil(app.swipe.destination?.picture, change.name)
            XCTAssertFalse(win.trailSnippet(for: app.docs[0]).isEmpty, change.name)
            app.hand.onCancelled()
            try await waitUntil { !app.swipe.isActive }
            if let undo = change.undo {
                undo(app)
                try await settle(app)
                XCTAssertTrue(isUsed(), "\(change.name)又换回来，照常用")
            }
            app.close()
        }
    }

    /// 关过再开的文稿不认原来的画面，哪怕字数、版本、滚到哪儿都一样：换了一个会话，同一个路径可能已经是另一篇。
    func testAReopenedDocumentDoesNotUseItsOldPicture() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        let doc = try await win.store.createDocument(in: WorkspaceStore.defaultWorkspaceName, named: "关过再开")
        try Data(Self.text("旧的").utf8).write(to: XCTUnwrap(win.store.url(for: doc)))
        try await go(app) { $0.openFile(doc) }
        try await go(app) { $0.openFile(app.docs[0]) }
        func picture() -> PagePicture? { win.trailPicture(back: true) }
        let facts = try XCTUnwrap(picture()).facts

        let session = try XCTUnwrap(win.sessions.existingSession(for: doc))
        await win.sessions.discardAndWait(id: session.id, revision: session.mutationRevision)
        XCTAssertNil(picture(), "关着的时候")
        try await waitUntil { win.documentSession(for: doc)?.isLoaded == true }
        let reopened = try XCTUnwrap(win.sessions.existingSession(for: doc))
        reopened.editorController(for: win.windowID, preferences: win.editorPreferences).textView.contentOffset.y = facts.scroll[0]
        XCTAssertEqual(reopened.scrollPlace(display: .edit, windowID: win.windowID), facts.scroll)
        XCTAssertEqual(reopened.textRevision, facts.textRevision)
        XCTAssertNil(picture(), "重新打开以后")
    }

    /// 总共不超过上限，丢的是最久没用的；内存吃紧全丢；窗口关了，它的那些跟着丢，别的窗口的留着。
    func testPicturesAreLetGo() async throws {
        let app = try await openInAWindow(.phone, texts: [Self.text("甲"), Self.text("乙"), Self.text("丙"), Self.text("丁")], displays: [.edit, .edit, .edit, .edit])
        let win = app.win, shared = win.shared
        for _ in 0..<3 { try await go(app) { $0.goBackAlongTrail() } }
        XCTAssertEqual(win.currentDocument, app.docs[0])
        for _ in 0..<3 { try await go(app) { $0.goForwardAlongTrail() } }
        let one = try XCTUnwrap(win.trailPicture(back: true))
        let size = CGSize(width: one.image.size.width * one.image.scale, height: one.image.size.height * one.image.scale)
        XCTAssertGreaterThanOrEqual(one.bytes, Int(size.width * size.height) * 4, "按解开以后占的内存算")
        XCTAssertLessThanOrEqual(shared.pagePictures.bytes, 50 * 1024 * 1024)
        XCTAssertGreaterThanOrEqual(shared.pagePictures.count, 3)

        let other = PagePictureKey(window: UUID(), entry: .startPage)
        shared.pagePictures.insert(one, bytes: 1, for: other)
        shared.unregisterWindow(win.windowID)
        XCTAssertEqual(shared.pagePictures.count, 1)
        XCTAssertNotNil(shared.pagePictures.value(for: other))
        shared.handleMemoryWarning()
        XCTAssertEqual(shared.pagePictures.count, 0)
    }

    // MARK: 盖着，撤掉

    /// 预览要等网页画好：没画好一直盖着，画好就撤；一直画不好，到时候也撤。
    func testThePictureStaysUntilThePreviewIsDrawn() async throws {
        let app = try await coveredPreview(finishes: true, longest: .seconds(30))
        try await waitUntil("画好") {
            if app.win.isCurrentPageFinished { return true }
            XCTAssertEqual(app.swipe.cover, 1, "还没画好")
            return false
        }
        try await waitUntil("撤掉", timeout: 1) { !app.swipe.isActive }
        app.close()

        let stuck = try await coveredPreview(finishes: false, longest: .seconds(2))
        let landed = ContinuousClock.now
        while ContinuousClock.now - landed < .milliseconds(500) {
            XCTAssertEqual(stuck.swipe.cover, 1)
            try await Task.sleep(for: .milliseconds(10))
        }
        try await waitUntil("到时候也撤", timeout: 3) { !stuck.swipe.isActive }
        XCTAssertFalse(stuck.win.isCurrentPageFinished)
        stuck.close()
    }

    /// 按钮、菜单退一步，从历史里跳，也用离开时的画面盖到网页画好。存盘回来时已经切到别的标签页的，不盖到那一页上。
    func testButtonsCoverThePageToo() async throws {
        let app = try await openInAWindow(.phone, texts: texts, displays: [.edit, .preview, .edit]), win = app.win
        for _ in 0..<2 {
            try await go(app) { $0.goBackAlongTrail() }
            try await go(app) { $0.goForwardAlongTrail() }
        }
        let ways: [(String, @MainActor () -> Void)] = [
            ("退一步", { win.goBackAlongTrail() }), ("从历史里跳", { win.jumpToHistory(index: win.currentTab.historyIndex - 1) }),
        ]
        for (name, leave) in ways {
            // 网页有时还留着上次的样子，退回去就是画好的，用不着盖：当它还没排好
            win.screen.isPreviewTypeset = false
            leave()
            XCTAssertEqual(win.currentDocument, app.docs[1], name)
            XCTAssertNotNil(app.swipe.covering?.shown.picture, name)
            try await waitUntil("\(name)：撤掉") { !app.swipe.isActive && app.push.ride == nil }
            win.screen.isPreviewTypeset = true
            try await go(app) { $0.goForwardAlongTrail() }
        }

        let leaving = try XCTUnwrap(win.documentSession(for: app.docs[2])), tab = win.selectedID
        leaving.applyExternalBatchReplacement("离开前没存的字。\n")
        XCTAssertTrue(leaving.needsAttentionBeforeLeaving)
        win.goBackAlongTrail()
        win.newTab()
        try await waitUntil("存好了，换了页") { win.tabs.first { $0.id == tab }?.documentPath == app.docs[1] }
        XCTAssertNil(app.swipe.covering, "看不见的那一页不用盖")
        XCTAssertNil(app.push.ride)
    }

    /// 还盖着的时候接着滑：照样跟手，盖着的画面跟着页面一起走，半路放弃还盖在原处，滑过去就换页，盖着的跟着撤掉。
    /// 这时不接的话，竖屏上会轮到系统分栏，拉出一块空边栏。
    func testSwipingAgainWhileThePictureIsStillUp() async throws {
        let app = try await coveredPreview(finishes: false, longest: .seconds(30)), win = app.win
        try await waitUntil("盖着的时候接新的滑动") { showsPicture(app) && !app.hand.isBusy }
        func pictureX() -> CGFloat? { picture(in: app).map { $0.convert(CGPoint.zero, to: nil).x } }
        app.hand.onBegan(.content)
        try await drag(app.hand, to: 200)
        XCTAssertEqual(try XCTUnwrap(pictureX()), 200, accuracy: 1, "跟着手指走")
        XCTAssertEqual(app.swipe.cover, 1)
        app.hand.onCancelled()
        try await waitUntil { !app.swipe.isTurning }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(try XCTUnwrap(pictureX()), 0, accuracy: 0.5, "半路放弃，还盖在原处")

        try await letGo(app)
        try await waitUntil("接着退") { win.currentDocument == app.docs[0] }
        try await waitUntil { !app.swipe.isActive }
        XCTAssertFalse(showsPicture(app))
    }

    /// 画面开始撤的时候，网页已经到了屏幕上。刚建的网页，主线程又忙，字换上以后要两三百毫秒才看得见，按固定的时间等会白一下。
    func testThePreviewIsOnScreenByTheTimeThePictureGoes() async throws {
        let app = try await coveredPreview(finishes: true, longest: .seconds(30))
        func ink() -> Int {
            guard let web = first(WKWebView.self, in: app.window) else { return 0 }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let shot = pixels(of: UIGraphicsImageRenderer(bounds: CGRect(x: 20, y: 200, width: 300, height: 300), format: format).image { _ in
                web.drawHierarchy(in: web.bounds, afterScreenUpdates: false)
            })
            return stride(from: 0, to: shot.bytes.count, by: 4).filter { shot.bytes[$0] < 128 }.count
        }
        // 不停地截，主线程也就一直忙着
        try await waitUntil("开始撤") { ink() < 0 || app.swipe.cover < 1 }
        // 差一两帧看不出来，画面还是实的
        try await Task.sleep(for: .milliseconds(34))
        XCTAssertGreaterThan(ink(), 200, "网页还是一片白")
    }

    /// 离开预览马上又回来：网页拆了重建，还是空的；或者还是那个网页，却已经在换另一篇的字。从那一刻起就不算画好了，
    /// 晚一会儿才改口的话，画面撤早了，露出来、拍下来的是白页或者另一篇。
    func testAPreviewIsNotDrawnFromTheMomentItIsReplaced() async throws {
        let app = try await openInAWindow(.phone, inNewTab: true, texts: Array(texts.prefix(2)), displays: [.preview, .preview]), win = app.win
        let sessions = try app.docs.map { try XCTUnwrap(win.documentSession(for: $0)) }
        func web(_ index: Int) -> UIView? { sessions[index].pageViews(display: .preview, windowID: win.windowID)?.first }
        /// 停在视图刚更新完的那一刻：在这里转运行循环，排着队的任务轮不到
        func updateViews(until isUpdated: () -> Bool) {
            for _ in 0..<200 where !isUpdated() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
        }
        let old = try XCTUnwrap(web(1))
        XCTAssertTrue(win.isCurrentPageDrawn)
        win.tabs[1].display = .edit
        updateViews { web(1) == nil }
        win.tabs[1].display = .preview
        updateViews { web(1) != nil }
        let new = try XCTUnwrap(web(1))
        XCTAssertNotIdentical(new, old, "前提：拆了重建")
        XCTAssertFalse(win.isCurrentPageDrawn, "新网页还是空的")
        try await waitUntil("新网页画好") { win.isCurrentPageFinished }

        win.selectTab(win.tabs[0].id, animated: false)
        updateViews { web(0) != nil }
        XCTAssertIdentical(web(0), new, "前提：还是那个网页，换给了另一篇")
        win.selectTab(win.tabs[1].id, animated: false)
        updateViews { web(1) != nil }
        XCTAssertIdentical(web(1), new)
        XCTAssertFalse(win.isCurrentPageDrawn, "正在换成另一篇的字，要重新画回来")
        try await waitUntil("换回来画好") { win.isCurrentPageFinished }
    }

    /// 还盖着的时候手指一开始滚，当场撤：真页面已经在底下跟着滚了，上面那一张不动。网页还一个字都没画出来时不撤，撤了是一片白。
    func testScrollingTakesThePictureAway() async throws {
        let app = try await coveredPreview(finishes: false, longest: .seconds(30))
        try await waitUntil { first(WKWebView.self, in: app.window) != nil }
        let scroll = try XCTUnwrap(first(WKWebView.self, in: app.window)).scrollView
        XCTAssertFalse(app.win.isCurrentPageDrawn)
        scroll.delegate?.scrollViewWillBeginDragging?(scroll)
        XCTAssertEqual(app.swipe.cover, 1, "网页还没画出来")
        try await waitUntil("画出来") { app.win.isCurrentPageDrawn }
        XCTAssertEqual(app.swipe.cover, 1)
        scroll.delegate?.scrollViewWillBeginDragging?(scroll)
        XCTAssertEqual(app.swipe.cover, 0)
        try await waitUntil { !app.swipe.isActive }
    }

    /// 退回一篇并排着的，预览还没排好、画面还盖着，已经点进编辑区打字了：当场撤，不然看不见光标和字。
    func testTypingTakesThePictureAway() async throws {
        let app = try await openInAWindow(.wide, texts: Array(texts.prefix(2)), displays: [.split, .edit]), win = app.win
        try await go(app) { $0.goBackAlongTrail() }
        try await go(app) { $0.goForwardAlongTrail() }
        app.swipe.longestCover = .seconds(30)
        win.screen.isPreviewTypeset = false
        win.goBackAlongTrail()
        XCTAssertNotNil(app.swipe.covering)
        let screen = win.screen, keeper = Task { while !Task.isCancelled { screen.isPreviewTypeset = false; await Task.yield() } }
        defer { keeper.cancel() }
        let text = try XCTUnwrap(win.existingSession(for: win.currentTab)?.existingEditorController(for: win.windowID)).textView
        try await waitUntil { text.window != nil && app.push.ride == nil }
        XCTAssertEqual(app.swipe.cover, 1, "预览还没排好")
        XCTAssertTrue(text.becomeFirstResponder())
        try await waitUntil("撤掉", timeout: 1) { !app.swipe.isActive }
        text.resignFirstResponder()
    }

    /// 还盖着的时候又打开了别的，或者转了屏：不能再盖着，那已经不是它了。
    func testThePictureNeverCoversAnotherPage() async throws {
        let app = try await coveredPreview(finishes: false, longest: .seconds(30))
        try await waitUntil { showsPicture(app) }
        XCTAssertTrue(app.swipe.isCovering(.init(app.win), in: app.win.screen.layout))
        app.win.openFile(app.docs[2])
        XCTAssertFalse(app.swipe.isCovering(.init(app.win), in: app.win.screen.layout), "换页的那一帧就不能再盖着")
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertFalse(showsPicture(app), "另一篇上面还盖着")
        try await waitUntil { !app.swipe.isActive }
        app.close()

        let turned = try await coveredPreview(finishes: false, longest: .seconds(30))
        let layout = turned.win.screen.layout
        try await waitUntil { showsPicture(turned) }
        turned.window.frame.size.height -= 100
        try await waitUntil { turned.win.screen.layout != layout }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertFalse(showsPicture(turned), "版面变了还盖着")
        turned.close()
    }

    /// 转屏时页面不重建，手势也还在。手指还在拖、正在滑出去、画面还盖着，不管哪一步转的屏，那一次都要当场收尾：横着、转回来以后都照常能滑。
    func testTurningTheScreenDoesNotLeaveASwipeUnfinished() async throws {
        for step in ["拖着", "滑出去", "盖着"] {
            let app = step == "盖着"
                ? try await coveredPreview(finishes: true, longest: .seconds(1)) : try await openInAWindow(.phone, texts: Array(texts.prefix(2)))
            let win = app.win, swipe = app.swipe
            if step == "拖着" {
                try touchDown(in: app)
                try await drag(app.hand, to: 250)
            } else if step == "滑出去" {
                try await letGo(app)
            }
            XCTAssertTrue(swipe.isActive, step)
            resize(app.window, to: .landscape)
            try await settle(app)
            XCTAssertFalse(swipe.isActive, "\(step)：没有收尾")
            XCTAssertFalse(app.hand.isBusy, step)
            XCTAssertEqual(win.currentDocument, app.docs[step == "滑出去" ? 0 : 1], step)
            resize(app.window, to: .phone)
            try await settle(app)
            XCTAssertFalse(swipe.isActive, step)
            XCTAssertFalse(app.hand.isBusy, step)
            let page = win.currentPage
            try await self.swipe(app)
            XCTAssertNotEqual(win.currentPage, page, "\(step)：转回来滑不动了")
            app.close()
        }
    }

    // MARK: 没有画面

    /// 上一页这次还没打开过（重开 App 以后）：露出来的是它的字，不是一张白纸；放手就开始打开它，打开以前文字一直盖着，不闪「正在打开…」。
    func testGoingBackToAPageThatWasNeverOpened() async throws {
        let app = try await openInAWindow(.phone, texts: [nil, texts[1]]), win = app.win
        let doc = try await win.store.createDocument(in: WorkspaceStore.defaultWorkspaceName, named: "没打开过")
        try Data(Self.text("旧的").utf8).write(to: XCTUnwrap(win.store.url(for: doc)))
        win.tabs[0].history = TabHistory(entries: [TabHistoryEntry(page: .document(doc)), win.currentTab.currentEntry], currentIndex: 1, fallback: .startPage)
        try await settle(app)
        XCTAssertNil(win.sessions.existingSession(for: doc))
        app.hand.onBegan(.content)
        try await drag(app.hand, to: 200)
        try await waitUntil("读出字来") { win.trailSnippet(for: doc).hasPrefix("## 第1节") }
        XCTAssertNil(win.sessions.existingSession(for: doc), "还没放手，不急着打开")
        app.hand.onEnded(900, 0)
        XCTAssertNotNil(win.sessions.existingSession(for: doc), "放手就开始打开")
        try await waitUntil { win.currentDocument == doc }
        while !win.isCurrentPageDrawn {
            XCTAssertEqual(app.swipe.cover, 1)
            XCTAssertNotNil(app.swipe.covering)
            XCTAssertFalse(win.trailSnippet(for: doc).isEmpty, "盖着的时候字还在")
            await Task.yield()
        }
        try await waitUntil { !app.swipe.isActive }
        XCTAssertTrue(win.trailSnippets.isEmpty)
    }

    // MARK: -

    /// 预览着甲，换到乙，再滑回甲，停在刚落地、网页还没画好的时候。`finishes` 为 false 时网页一直报没画好。
    private func coveredPreview(finishes: Bool, longest: Duration = .milliseconds(600)) async throws -> App {
        let app = try await openInAWindow(.phone, texts: texts, displays: [.edit, .preview, .edit])
        try await go(app) { $0.goBackAlongTrail() }
        try await scroll(app, to: 900)
        try await go(app) { $0.goForwardAlongTrail() }
        app.swipe.longestCover = longest
        try await letGo(app)
        if !finishes {
            let screen = app.win.screen, keeper = Task { while !Task.isCancelled { screen.isPreviewTypeset = false; await Task.yield() } }
            addTeardownBlock { keeper.cancel() }
        }
        try await waitUntil { app.swipe.covering != nil }
        XCTAssertNotNil(app.swipe.covering?.shown.picture)
        XCTAssertFalse(app.win.isCurrentPageFinished)
        return app
    }

    /// 离开时留下的画面此刻在不在屏幕上。
    private func showsPicture(_ app: App) -> Bool { picture(in: app) != nil }

    /// 盖着真页面的那一张，不在屏幕上为 nil。
    private func picture(in app: App) -> UIImageView? {
        func find(_ view: UIView) -> UIImageView? {
            if let image = view as? UIImageView, let shown = image.image, shown === app.swipe.covering?.shown.picture?.image { return image }
            return view.subviews.lazy.compactMap(find).first
        }
        return find(app.window)
    }

    /// 换一页，等它画好、停稳。
    private func go(_ app: App, _ change: (WindowModel) -> Void) async throws {
        let page = app.win.currentPage, tab = app.win.selectedID
        change(app.win)
        try await waitUntil("换页") { app.win.currentPage != page || app.win.selectedID != tab }
        try await settle(app)
    }

    private func settle(_ app: App) async throws {
        try await waitUntil("画好") { app.win.isCurrentPageFinished }
        // 滚动条淡出、顶栏展开、换页的动画、补拍的缩略图
        try await Task.sleep(for: .milliseconds(700))
    }

    /// 像手指那样一点点滚：一下子跳过去的话，并排的另一半对不准。
    private func scroll(_ app: App, to y: CGFloat) async throws {
        let session = app.win.existingSession(for: app.win.currentTab)
        let view: UIScrollView = if app.win.currentDisplay == .preview {
            try XCTUnwrap(first(WKWebView.self, in: app.window)).scrollView
        } else {
            try XCTUnwrap(session?.existingEditorController(for: app.win.windowID)?.textView)
        }
        view.delegate?.scrollViewWillBeginDragging?(view)
        while view.contentOffset.y < y {
            view.contentOffset.y = min(y, view.contentOffset.y + 60)
            try await Task.sleep(for: .milliseconds(16))
        }
        view.delegate?.scrollViewDidEndDragging?(view, willDecelerate: false)
        try await settle(app)
    }

    /// 顶栏展开。滑一下又没走，就会展开。
    private func expandTopChrome(_ app: App) async throws {
        app.hand.onBegan(.content)
        app.hand.onCancelled()
        try await waitUntil { !app.swipe.isActive }
        try await settle(app)
        XCTAssertTrue(app.win.screen.isTopChromeExpanded)
    }

    private struct Pixels { let bytes: [UInt8], width: Int, height: Int, scale: CGFloat }

    /// 窗口此刻的画面，连顶栏、底栏。
    private func screenshot(_ app: App) -> Pixels {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.preferredRange = .standard
        return pixels(of: UIGraphicsImageRenderer(bounds: app.window.bounds, format: format).image { _ in
            app.window.drawHierarchy(in: app.window.bounds, afterScreenUpdates: false)
        })
    }

    private func pixels(of image: UIImage) -> Pixels {
        let source = image.cgImage!, width = source.width, height = source.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Pixels(bytes: bytes, width: width, height: height, scale: image.scale)
    }

    /// 正文那一块里哪里不一样，一样就是 nil。`below`：从顶栏下沿往下多少开始比，系统的虚化要到 24pt 左右才隐没。
    /// 顶栏自己是玻璃，底下的东西一变它也变，不比；竖屏手机最下面的底栏也一样。
    private func difference(_ a: Pixels, _ b: Pixels, in app: App, below: CGFloat) -> String? {
        guard a.width == b.width, a.height == b.height else { return "大小不一样" }
        let region = app.win.screen.layout.content
        let top = region.minY + below, bottom = region.maxY - (app.win.usesSidebarLayout ? 0 : 110)
        var count = 0, box = CGRect.null
        a.bytes.withUnsafeBufferPointer { a8 in
            b.bytes.withUnsafeBufferPointer { b8 in
                for y in Int(top * a.scale)..<Int(bottom * a.scale) {
                    let row = (y * a.width + Int(region.minX * a.scale)) * 4, length = Int(region.width * a.scale) * 4
                    guard memcmp(a8.baseAddress! + row, b8.baseAddress! + row, length) != 0 else { continue }
                    for i in stride(from: row, to: row + length, by: 4) where abs(Int(a8[i]) - Int(b8[i])) > 3 {
                        count += 1
                        box = box.union(CGRect(x: CGFloat(i / 4 % a.width) / a.scale, y: CGFloat(y) / a.scale, width: 1 / a.scale, height: 1 / a.scale))
                    }
                }
            }
        }
        return count == 0 ? nil : "\(count)个像素，在\(box.integral)"
    }
}
