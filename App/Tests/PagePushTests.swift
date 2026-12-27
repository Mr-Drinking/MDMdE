// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import XCTest
@testable import MDMdE

/// 点进一页、按按钮退回来的过场（docs/safari-tabs.md「侧滑返回来时路」）。走得多快在 `PageSwipeRulesTests`，样子由录像看。
@MainActor
final class PagePushTests: SwipeTestCase {
    /// 和右滑同进同退（作者定）：在当前标签页里往前走，新的一页压上来；往回退，眼前这一页让开；新开、切换、关掉标签页都没有。
    func testPagesPushOnlyInsideATab() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        typealias Way = (name: String, isForward: Bool?, go: @MainActor () -> Void)
        let ways: [Way] = [
            ("替换成另一篇", true, { win.openFile(app.docs[0]) }),
            ("设置", true, { win.presentSettings() }),
            ("设置里的下一级", true, { win.presentSettings(at: .about) }),
            ("设置里往上", false, { win.goUpInSettings(to: .main) }),
            ("退回", false, { win.goBackAlongTrail() }),
            ("前进", true, { win.goForwardAlongTrail() }),
            ("从历史里跳回去", false, { win.jumpToHistory(index: 1) }),
            ("新开设置", nil, { win.openPlacement = .newTab; win.presentSettings() }),
            ("「<」从新开的设置回来源", nil, { win.tapBack(usesSidebar: false) }),
            ("新开又一篇", nil, { win.openFile(app.docs[1]) }),
            ("新开的里面往前走", true, { win.openPlacement = .replaceCurrent; win.presentSettings(at: .about) }),
            ("「<」退回新开的那一篇", false, { win.navBehavior = .previousFile; win.tapBack(usesSidebar: false) }),
            ("「<」从新开的文稿回来源", nil, { win.tapBack(usesSidebar: false) }),
            ("再新开设置", nil, { win.openPlacement = .newTab; win.presentSettings() }),
            ("新开的文稿", nil, { win.openFile(app.docs[1]) }),
            ("切标签页", nil, { win.selectAdjacentTab(offset: 1) }),
            ("关标签页", nil, { win.closeCurrentTab() }),
        ]
        for way in ways {
            let before = PageSwipe.Place(win)
            way.go()
            XCTAssertNotEqual(PageSwipe.Place(win), before, way.name)
            XCTAssertEqual(app.push.ride?.isForward, way.isForward, way.name)
            try await waitUntil("\(way.name)：停稳") { app.push.ride == nil && win.isCurrentPageFinished }
            try await Task.sleep(for: .milliseconds(300))
        }
        // 已经开着的是切过去，不算往前走
        let open = try XCTUnwrap(win.tabs.first { $0.currentPage == .document(app.docs[1]) }).id
        XCTAssertNotEqual(win.selectedID, open)
        win.openPlacement = .replaceCurrent
        win.openFile(app.docs[1])
        XCTAssertEqual(win.selectedID, open)
        XCTAssertNil(app.push.ride)
    }

    /// 真的从右边走过来，停稳以后在原处，旧的一页不留在屏幕上。从拉开的文件面板里点也一样。
    func testAPushEndsInPlace() async throws {
        for (layout, fromPanel) in [(Layout.phone, false), (.phone, true), (.landscape, false), (.wide, false)] {
            let app = try await openInAWindow(layout), win = app.win, name = "\(layout.rawValue)\(fromPanel ? "，从文件面板" : "")"
            if fromPanel {
                win.toggleSidebarFromCommand()
                try await waitUntil { win.isFileSheetExpanded }
                try await Task.sleep(for: .milliseconds(500))
            }
            win.openFile(app.docs[0])
            func x() -> CGFloat? { app.editor.flatMap { $0.window == nil ? nil : $0.convert(CGPoint.zero, to: nil).x } }
            let old = try XCTUnwrap(app.push.ride, name).old
            var seen: [CGFloat] = []
            while app.push.ride != nil {
                if let x = x() { seen.append(x) }
                try await Task.sleep(for: .milliseconds(8))
            }
            XCTAssertGreaterThan(seen.max() ?? 0, app.window.bounds.width * 0.2, "\(name)：从右边过来")
            XCTAssertGreaterThan(seen.min() ?? -1, -0.5, "\(name)：不冲过头")
            try await Task.sleep(for: .milliseconds(60))
            XCTAssertEqual(try XCTUnwrap(x()), 0, accuracy: 0.5, name)
            XCTAssertNil(old.window, name)
            XCTAssertEqual(win.currentDocument, app.docs[0], name)
            app.close()
        }
    }

    /// 途中点屏幕：新的一页画到哪儿，就在哪儿接；还没盖到的地方点不着旧的一页，它已经不在了。
    func testTouchesDuringAPushReachTheNewPageOnly() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        win.openFile(app.docs[0])
        let page = try XCTUnwrap(app.editor), old = try XCTUnwrap(app.push.ride).old, bounds = app.window.bounds
        var checked = 0
        while app.push.ride != nil {
            let x = page.convert(CGPoint.zero, to: nil).x
            if page.window != nil, x > 40, x < bounds.width - 40 {
                XCTAssertTrue(app.window.hitTest(CGPoint(x: x + 30, y: bounds.midY), with: nil)?.isDescendant(of: page) == true, "盖到\(x)")
                let left = app.window.hitTest(CGPoint(x: x - 30, y: bounds.midY), with: nil)
                XCTAssertFalse(left?.isDescendant(of: page) == true || left?.isDescendant(of: old) == true, "盖到\(x)")
                checked += 1
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        XCTAssertGreaterThan(checked, 0, "要真的在途中点过")
    }

    /// 半路上又点了别处：这一段当场收掉，页面停在该在的地方，不叠着两段，也不留到后面。
    func testAPushGivesWay() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        typealias Interruption = (name: String, act: @MainActor () throws -> Void, undo: @MainActor () -> Void)
        let interruptions: [Interruption] = [
            ("又点进一页", { win.presentSettings(at: .about) }, { win.goBackAlongTrail() }),
            ("马上退回", { win.goBackAlongTrail() }, { win.goForwardAlongTrail() }),
            ("新建标签页", { win.newTab() }, { win.closeCurrentTab() }),
            ("打开总览", { win.openTabOverview() }, { win.closeTabOverview() }),
            ("开始右滑", { app.hand.onBegan(.content) }, { app.hand.onCancelled() }),
            ("转屏", { [self] in resize(app.window, to: .landscape) }, { [self] in resize(app.window, to: .phone) }),
        ]
        for interruption in interruptions {
            win.presentSettings()
            let ride = try XCTUnwrap(app.push.ride, interruption.name).id
            try await Task.sleep(for: .milliseconds(80))
            try interruption.act()
            try await waitUntil(interruption.name, timeout: 0.25) { app.push.ride?.id != ride }
            try await waitUntil("\(interruption.name)：停稳") { app.push.ride == nil && (win.overview.isLanded || !win.overview.isMounted) }
            interruption.undo()
            try await waitUntil("\(interruption.name)：还原") { app.push.ride == nil && !app.swipe.isActive && !win.overview.isMounted }
            XCTAssertEqual(win.currentPage, .settings(.main), interruption.name)
            win.goBackAlongTrail()
            try await waitUntil { app.push.ride == nil && win.currentDocument == app.docs[1] }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(try XCTUnwrap(app.editor).convert(CGPoint.zero, to: nil).x, 0, accuracy: 0.5, interruption.name)
        }
    }

    /// 窗口不在前台、搜索结果还盖着页面时，没有人看得见旧的一页：不走这一段。
    func testNoPushWhenNobodyIsWatching() async throws {
        let app = try await openInAWindow(.phone), win = app.win
        win.isSceneActive = false
        win.openFile(app.docs[0])
        XCTAssertNil(app.push.ride)
        win.isSceneActive = true
        win.beginAddressEditing()
        try await waitUntil("搜索页") { win.isSearchPageShown }
        win.openFile(app.docs[1])
        XCTAssertNil(app.push.ride)
        XCTAssertEqual(win.currentDocument, app.docs[1])
    }

    /// 赶在新值写进去之前就重画的，改完要再告诉一次（docs/pitfalls/tabs-and-overview.md）：不然旧的一页、盖着的画面会一直留在屏幕上。
    func testLayersDrawnTooEarlyAreToldAgain() async throws {
        let (win, docs) = try await openTwoDocuments(), push = PagePush(), swipe = win.screen.swipe
        let ride = EagerReader { push.ride.map { "\($0.id)，到\(String(describing: $0.destination?.page))" } }
        push.begin(forward: true, over: UIView(), in: win.screen.layout)
        XCTAssertNotNil(push.ride)
        XCTAssertEqual(ride.drawn, ride.read(), "开始")
        push.arrive(at: .init(win))
        XCTAssertEqual(ride.drawn, ride.read(), "换好页")
        push.end()
        XCTAssertNil(push.ride)
        XCTAssertNil(ride.drawn, "收掉")

        let turning = EagerReader { swipe.destination.map { "\($0.id)" } }
        swipe.begin(back: true, in: win)
        XCTAssertNotNil(swipe.destination)
        XCTAssertEqual(turning.drawn, turning.read(), "起手")
        swipe.comeBack(in: win)
        try await waitUntil { !swipe.isActive }
        XCTAssertNil(turning.drawn, "弹回来")
        XCTAssertEqual(win.currentDocument, docs[1])
    }

    /// 一说要变就马上重画，读到的还是旧值，和 SwiftUI 有时做的一样。
    @MainActor private final class EagerReader {
        private(set) var drawn: String?
        let read: () -> String?

        init(_ read: @escaping () -> String?) {
            self.read = read
            draw()
        }

        private func draw() {
            drawn = withObservationTracking { read() } onChange: { [weak self] in MainActor.assumeIsolated { self?.draw() } }
        }
    }
}
