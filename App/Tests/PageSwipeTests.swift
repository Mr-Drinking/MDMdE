// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import SwiftUI
import WebKit
import XCTest
@testable import MDMdE

/// 侧滑放手以后：滑到头换页，没滑够弹回；要先存盘的等存完，存不进的滑回来。
/// 数值在 `PageSwipeRulesTests`，真的滑起来由界面用例看。
@MainActor
final class PageSwipeTests: SwipeTestCase {
    private let width: CGFloat = 375

    /// 页面整个出去以后才换页，换完当场归位；露出来的那一页起手时就定下。
    func testLettingGoFarEnoughTurnsThePage() async throws {
        let (win, docs) = try await openTwoDocuments()
        let swipe = PageSwipe()
        swipe.begin(back: true, in: win)
        XCTAssertEqual(swipe.destination?.page, .document(docs[0]))
        swipe.move(to: 200)
        swipe.release(velocity: 0, acceleration: 0, pageWidth: width, in: win)
        try await waitUntil { !swipe.isActive }
        XCTAssertEqual(win.currentDocument, docs[0])
        XCTAssertEqual(swipe.offset, 0)

        swipe.begin(back: false, in: win)
        XCTAssertEqual(swipe.destination?.page, .document(docs[1]))
        swipe.move(to: -20)
        swipe.release(velocity: -900, acceleration: 0, pageWidth: width, in: win)
        try await waitUntil { !swipe.isActive }
        XCTAssertEqual(win.currentDocument, docs[1], "往左甩一下就前进")
    }

    func testLettingGoTooSoonStaysOnThePage() async throws {
        let (win, docs) = try await openTwoDocuments()
        let swipe = PageSwipe()
        swipe.begin(back: true, in: win)
        swipe.move(to: 40)
        swipe.release(velocity: 0, acceleration: 0, pageWidth: width, in: win)
        try await waitUntil { !swipe.isActive }
        XCTAssertEqual(win.currentDocument, docs[1])
        XCTAssertEqual(swipe.offset, 0)
    }

    /// 刚打完字就滑走：存盘要一会儿，这段时间旧页不能又弹回屏幕上。
    func testPageStaysOutWhileItsTextIsBeingSaved() async throws {
        let (win, docs) = try await openTwoDocuments()
        let leaving = try XCTUnwrap(win.documentSession(for: docs[1]))
        leaving.applyExternalBatchReplacement("刚打的字。\n")
        XCTAssertTrue(leaving.needsAttentionBeforeLeaving)
        let swipe = PageSwipe()
        swipe.begin(back: true, in: win)
        swipe.move(to: 200)
        swipe.release(velocity: 0, acceleration: 0, pageWidth: width, in: win)
        try await waitUntil { win.isSavingBeforeClose }
        var waited = 0
        while win.isSavingBeforeClose {
            if win.currentDocument == docs[1] {
                XCTAssertEqual(swipe.offset, width, "还没存完，旧页留在外面")
                XCTAssertTrue(swipe.isTurning, "没换好页，不接新的滑动")
                waited += 1
            }
            await Task.yield()
        }
        XCTAssertGreaterThan(waited, 0, "要真的等到过")
        try await waitUntil { !swipe.isActive }
        XCTAssertEqual(win.currentDocument, docs[0])
        XCTAssertEqual(win.tabs.count, 1)
        XCTAssertEqual(swipe.offset, 0)
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(win.store.url(for: docs[1])), encoding: .utf8), "刚打的字。\n")
    }

    // MARK: - 真窗口

    /// 照Safari：手指还按着时地址栏不变，滑得再远也一样；手一松，算走的当场换成要去的那一页，页面还在滑；弹回去的一直不变。
    /// 上一页、退到起始页、前进都一样。
    func testTheAddressChangesTheMomentTheFingerLifts() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        func go(back: Bool, to expected: WorkspacePath?, line: UInt = #line) async throws {
            let old = win.currentDocument, sign: CGFloat = back ? 1 : -1
            for (distance, velocity, turns) in [(CGFloat(300), CGFloat(-900), false), (60, 900, true)] {
                app.hand.onBegan(back ? .content : .rightEdge)
                try await drag(app.hand, to: distance * sign)
                XCTAssertEqual(win.addressTab.documentPath, old, "手指还按着", line: line)
                app.hand.onEnded(velocity * sign, 0)
                XCTAssertEqual(win.currentDocument, old, "页面还没换", line: line)
                while app.swipe.isActive {
                    XCTAssertEqual(win.addressTab.documentPath, turns ? expected : old, "松手以后", line: line)
                    await Task.yield()
                }
            }
            XCTAssertEqual(win.currentDocument, expected, line: line)
            XCTAssertNil(app.swipe.heading, line: line)
        }
        try await go(back: true, to: app.docs[0])
        try await go(back: false, to: app.docs[1])
        while win.currentPage != .startPage { try await go(back: true, to: win.trailTab(back: true).documentPath) }
    }

    /// 新开的标签页没有可退的（作者定）：往右滑页面不动，也不关掉自己回来源；在里面往前走过，就又退得回来。
    func testANewTabHasNothingToSwipeBackTo() async throws {
        let app = try await openInAWindow(.phone, inNewTab: true), win = app.win, tabs = win.tabs.map(\.id)
        XCTAssertFalse(app.hand.canSwipeBack)
        XCTAssertFalse(app.hand.canSwipeForward)
        win.goBackAlongTrail()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(win.tabs.map(\.id), tabs)
        XCTAssertEqual(win.currentDocument, app.docs[1])

        win.presentSettings()
        try await waitUntil { app.hand.canSwipeBack }
        try await swipe(app)
        XCTAssertEqual(win.tabs.map(\.id), tabs)
        XCTAssertEqual(win.currentDocument, app.docs[1])
    }

    /// 没滑走、弹回来了：滑着的时候轮到的那一张没拍成（比如网页这时才画好），停稳以后补上。
    func testPictureMissedWhileSwipingIsTakenAfterComingBack() async throws {
        let app = try await openInAWindow(.phone)
        let win = app.win, tab = win.selectedID, region = win.screen.layout.content
        app.hand.onBegan(.content)
        try await drag(app.hand, to: 60)
        win.setThumbnail(nil, for: tab)
        app.hand.onEnded(0, 0)
        try await waitUntil { win.tabSnapshots[tab] != nil }
        XCTAssertEqual(win.currentDocument, app.docs[1])
        XCTAssertEqual(try XCTUnwrap(win.tabSnapshots[tab]).image.size.width, region.width, accuracy: 1)
    }

    /// 滑的时候整页平移，里面不重排：编辑区铺在边栏底下的那一截，不能一起手就缩回来。
    func testMovingThePageDoesNotLayItOutAgain() async throws {
        let app = try await openInAWindow(.wide)
        let editor = try XCTUnwrap(app.win.existingSession(for: app.win.currentTab)?.existingEditorController(for: app.win.windowID)).view!
        let size = editor.bounds.size
        XCTAssertGreaterThan(app.win.screen.layout.content.minX, 100, "左边要有浮动边栏")
        XCTAssertEqual(size.width, app.window.bounds.width, accuracy: 1, "编辑区铺到边栏底下")
        app.hand.onBegan(.content)
        try await drag(app.hand, to: 200)
        XCTAssertEqual(editor.convert(CGPoint.zero, to: nil).x, 200, accuracy: 1)
        XCTAssertEqual(editor.bounds.size, size)
        app.hand.onCancelled()
        try await waitUntil { abs(editor.convert(CGPoint.zero, to: nil).x) < 0.5 }
        XCTAssertEqual(editor.bounds.size, size)
    }

    /// 编辑着地址栏时从左边缘滑是结束编辑：不换页，页面当场归位，不先滑出去。
    func testSwipingWhileEditingTheAddressOnlyEndsEditing() async throws {
        let app = try await openInAWindow(.phone)
        let page = try XCTUnwrap(app.win.existingSession(for: app.win.currentTab)?.existingEditorController(for: app.win.windowID)).view!
        app.win.beginAddressEditing(mode: .files)
        app.hand.onBegan(.leftEdge)
        try await drag(app.hand, to: 250)
        app.hand.onEnded(900, 0)
        XCTAssertFalse(app.win.isAddressEditing)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(page.convert(CGPoint.zero, to: nil).x, 0, accuracy: 0.5)
        XCTAssertEqual(app.win.currentDocument, app.docs[1])
    }

    /// 没放手就被打断（转屏、系统接走了触摸）：滑过半屏也不返回，从手指停下的地方弹回去，不是当场跳回去。
    func testInterruptedSwipeSlidesBack() async throws {
        let app = try await openInAWindow(.phone)
        let page = try XCTUnwrap(app.win.existingSession(for: app.win.currentTab)?.existingEditorController(for: app.win.windowID)).view!
        func x() -> CGFloat { page.convert(CGPoint.zero, to: nil).x }
        app.hand.onBegan(.content)
        try await drag(app.hand, to: 250)
        app.hand.onCancelled()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertGreaterThan(x(), 100, "不能一下子跳回去")
        try await waitUntil { abs(x()) < 0.5 }
        try await waitUntil { !app.hand.isBusy }
        XCTAssertEqual(app.win.currentDocument, app.docs[1])
    }

    /// 用不着边栏的布局（竖屏手机、窄窗口）也套着系统分栏，边栏是空的：分栏自己的滑动手势一碰到就作罢，拉不出来（作者指出）。
    /// 用得着的不拦；页面里的滚动、我们自己的滑动不受影响。
    func testTheSplitViewCannotPullOutAnEmptySidebar() async throws {
        for layout in Layout.allCases {
            let app = try await openInAWindow(layout), swipe = try XCTUnwrap(contentSwipe(in: app.window)), host = try XCTUnwrap(swipe.pan.view)
            let others = sequence(first: host.superview, next: { $0?.superview }).prefix { $0 != nil }.compactMap { $0 }.flatMap { $0.gestureRecognizers ?? [] }
            let sidebar = others.filter { $0.name?.contains("UISplitViewController") == true }
            XCTAssertFalse(sidebar.isEmpty, "\(layout.rawValue)：系统的手势换了名字，这一条要跟着改")
            let blockers = (host.gestureRecognizers ?? []).filter { !($0 is UIPanGestureRecognizer) && $0.delegate === swipe.coordinator }
            XCTAssertEqual(blockers.map(\.isEnabled), [layout == .phone], layout.rawValue)
            for blocker in blockers {
                for other in sidebar {
                    XCTAssertTrue(swipe.coordinator.gestureRecognizer(blocker, shouldBeRequiredToFailBy: other), "\(layout.rawValue)：\(other.name ?? "")")
                }
                let scroll = try XCTUnwrap(first(UITextView.self, in: app.window)).panGestureRecognizer
                for own in [scroll, swipe.pan] {
                    XCTAssertFalse(swipe.coordinator.gestureRecognizer(blocker, shouldBeRequiredToFailBy: own), layout.rawValue)
                    XCTAssertFalse(blocker.canPrevent(own), layout.rawValue)
                    XCTAssertFalse(blocker.canBePrevented(by: own), layout.rawValue)
                }
            }
            app.close()
        }
    }

    /// 总览还在屏幕上时不接滑动，点了卡片、正在收的途中也不接：页面还带着缩放。收完又能滑。
    func testNoSwipingWhileTheOverviewIsOnScreen() async throws {
        let app = try await openInAWindow(.phone)
        func canSwipe() -> Bool { app.hand.canSwipeBack }
        XCTAssertTrue(canSwipe())
        app.win.openTabOverview()
        try await waitUntil { app.win.overview.isLanded }
        XCTAssertFalse(canSwipe())
        app.win.closeTabOverview()
        XCTAssertTrue(app.win.overview.isMounted, "还在收")
        while app.win.overview.isMounted {
            XCTAssertFalse(canSwipe())
            try await Task.sleep(for: .milliseconds(20))
        }
        try await waitUntil { canSwipe() }
    }

    /// 滑走的途中点了「标签页」：没换好页以前不理，不会停在半路；换好以后，画面还盖着也能打开。
    func testOverviewDoesNotOpenWhileThePageIsTurning() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        app.hand.onBegan(.content)
        win.openTabOverview()
        XCTAssertFalse(win.showsOverview, "手指还在拖")
        try await drag(app.hand, to: 250)
        app.hand.onEnded(900, 0)
        win.openTabOverview()
        XCTAssertFalse(win.showsOverview, "正在滑出去")
        try await waitUntil { !app.swipe.isTurning }
        XCTAssertEqual(win.currentDocument, app.docs[0])
        win.openTabOverview()
        XCTAssertTrue(win.showsOverview)
        try await waitUntil { win.overview.isLanded }
        win.closeTabOverview()
        try await waitUntil { !win.overview.isMounted && !app.swipe.isActive }
    }

    /// 从起始页前进到文稿：压上来的那一页还没有字时，底色是它自己的，不是起始页的灰底；它在上面，不压暗。
    func testRevealedPageHasItsOwnBackground() async throws {
        let app = try await openInAWindow(.phone)
        app.window.overrideUserInterfaceStyle = .light
        app.win.goBackAlongTrail()
        app.win.goBackAlongTrail()
        try await waitUntil { app.win.currentPage == .startPage && app.push.ride == nil }
        try await Task.sleep(for: .milliseconds(400))
        app.hand.onBegan(.rightEdge)
        try await drag(app.hand, to: -200)
        // 靠右边缘、屏幕中间那一点没有字。起始页的底色是偏蓝的灰
        let bounds = app.window.bounds, spot = CGRect(x: bounds.maxX - 6, y: bounds.midY, width: 2, height: 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: spot, format: format).image { _ in
            app.window.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(try XCTUnwrap(image.cgImage), in: CGRect(x: 0, y: 0, width: 1, height: 1))
        for channel in pixel.prefix(3) { XCTAssertEqual(Double(channel), 255, accuracy: 2, "\(pixel)") }
        app.hand.onCancelled()
    }

    /// 预览里拖音视频的进度条，页面不能跟着滑走（WebKit 关掉自己的整页右滑就是因为这个，bug 295448）。旁边的正文照常返回。
    /// 往下滚过以后也认得准：网页报的是页面坐标。
    func testDraggingOnMediaInThePreviewIsNotASwipe() async throws {
        let filler = String(repeating: "正文\n\n", count: 40)
        let text = "第一段\n\n<video controls src=\"没有.mp4\"></video>\n\n<audio controls src=\"没有.mp3\"></audio>\n\n" + filler
        let app = try await openInAWindow(.phone, texts: [nil, text], displays: [.edit, .preview])
        let web = try XCTUnwrap(first(WKWebView.self, in: app.window)), swipe = try XCTUnwrap(contentSwipe(in: app.window))
        func swipes(from element: String) async throws -> Bool {
            // 位置直接问网页，不用桥接脚本报的那一份
            let script = "(r => [r.left + r.width / 2, r.top + r.height / 2])(document.querySelector('\(element)').getBoundingClientRect())"
            let found = try await web.evaluateJavaScript(script) as? [Double], center = try XCTUnwrap(found)
            let touch = Touch(on: web.scrollView, at: web.convert(CGPoint(x: center[0], y: center[1]), to: nil))
            return swipe.coordinator.gestureRecognizer(swipe.pan, shouldReceive: touch)
        }
        for scrolled in [0, 200] {
            web.scrollView.contentOffset.y = CGFloat(scrolled)
            try await Task.sleep(for: .milliseconds(300))
            for media in ["video", "audio"] {
                let takesIt = try await swipes(from: media)
                XCTAssertFalse(takesIt, "\(media)，滚过\(scrolled)pt")
            }
            let takesIt = try await swipes(from: "p")
            XCTAssertTrue(takesIt, "正文，滚过\(scrolled)pt")
        }
    }

    /// 有冲突没处理，走不了：页面滑回来，标签页还在，把话问清楚。同时别处有个标签页正在关、存盘一直不回来，
    /// 不能跟着等，把页面留在屏幕外面。没收尾的时候不接新的滑动。
    func testPageComesBackOnScreenWhenLeavingIsRefused() async throws {
        let app = try await openInAWindow(.phone)
        let win = app.win, tabs = win.tabs.map(\.id), tab = win.selectedID
        let session = try XCTUnwrap(win.existingSession(for: win.currentTab))
        let page = try XCTUnwrap(session.existingEditorController(for: win.windowID)).view!
        session.hasExternalConflict = true
        let elsewhere: Set = [UUID()]
        win.beginSettlingTabs(elsewhere)
        app.hand.onBegan(.content)
        try await drag(app.hand, to: 250)
        app.hand.onEnded(900, 0)
        try await waitUntil { win.pendingUnsavedClose != nil }
        XCTAssertTrue(app.hand.isBusy, "还没收尾")
        try await waitUntil { !app.hand.isBusy }
        XCTAssertEqual(page.convert(CGPoint.zero, to: nil).x, 0, accuracy: 0.5)
        XCTAssertEqual(win.selectedID, tab)
        XCTAssertEqual(win.tabs.map(\.id), tabs)
        XCTAssertEqual(win.currentDocument, app.docs[1])
        XCTAssertEqual(win.addressTab.documentPath, app.docs[1], "没走成，地址栏换回来")
        win.endSettlingTabs(elsewhere)
        win.cancelUnsavedClose()
    }

    /// 右滑放手、页面还在滑出去时，点了别的标签页：这一次作罢，两个标签页都停在原来那一页，画面也不盖到那一页上。
    /// 要先存盘的，等的时候切走也一样，存好以后只退原来那一个。
    func testSwitchingTabsWhileThePageIsTurningLeavesTheOtherTabAlone() async throws {
        for isDirty in [false, true] {
            let app = try await openInAWindow(.wide), win = app.win, swiped = win.selectedID
            let other = try await win.store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "旁边")
            win.openFile(other, inNewTab: true)
            win.presentSettings()
            let beside = win.selectedID, page = win.currentPage
            XCTAssertTrue(win.canGoBackAlongTrail, "旁边那一页自己也退得动")
            win.selectTab(swiped)
            try await waitUntil { app.hand.canSwipeBack && app.editor?.window != nil }
            if isDirty { try XCTUnwrap(win.documentSession(for: app.docs[1])).applyExternalBatchReplacement("刚打的字。\n") }
            try await letGo(app)
            if isDirty { try await waitUntil { win.isSavingBeforeClose } }
            win.selectTab(beside)
            try await waitUntil { !app.swipe.isActive && !win.isSavingBeforeClose }
            XCTAssertNil(app.swipe.heading)
            XCTAssertEqual(win.selectedID, beside)
            XCTAssertEqual(win.currentPage, page)
            XCTAssertEqual(win.tabs.first { $0.id == swiped }?.documentPath, app.docs[isDirty ? 0 : 1])
            app.close()
        }
    }

    /// 前进时要去的那一页从右边压上来，当前页往左让一点；返回时当前页往右走（照 Safari、系统导航）。
    func testPagesMoveTheWayTheSystemDoes() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        try await swipe(app)
        let page = try XCTUnwrap(win.existingSession(for: win.currentTab)?.existingEditorController(for: win.windowID)).view!
        func x() -> CGFloat { page.convert(CGPoint.zero, to: nil).x }
        let width = app.window.bounds.width
        try await waitUntil { app.hand.canSwipeForward && abs(x()) < 0.5 }
        app.hand.onBegan(.rightEdge)
        try await drag(app.hand, to: -width / 2)
        XCTAssertEqual(x(), -0.15 * width, accuracy: 1, "前进到一半，当前页让开三成的一半")
        app.hand.onCancelled()
        try await waitUntil { !app.swipe.isActive }
        XCTAssertEqual(x(), 0, accuracy: 0.5)
        try await waitUntil { app.hand.canSwipeBack }
        app.hand.onBegan(.content)
        try await drag(app.hand, to: 200)
        XCTAssertEqual(x(), 200, accuracy: 1, "返回时跟着手指")
        app.hand.onCancelled()
        try await waitUntil { !app.swipe.isActive }
    }

    /// 落在 `view` 上的一次触摸，位置按窗口算。
    private final class Touch: UITouch {
        private let landed: UIView, point: CGPoint

        init(on view: UIView, at point: CGPoint) {
            landed = view
            self.point = point
        }

        override var view: UIView? { landed }
        override func location(in view: UIView?) -> CGPoint { landed.window!.convert(point, to: view) }
    }
}
