// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import XCTest
@testable import MDMdE

/// 侧滑手势什么时候开着、和页面里的滚动谁先谁后。真的滑起来怎么样由界面用例看（`MDMdERegressionTests`）。
@MainActor
final class PageSwipeInstallerTests: XCTestCase {

    /// 只有能横着滚的才先让它；竖着滚的两边不抢，也不让它等返回手势，不然每次上下滚都晚一点才开始。
    func testOnlyContentThatScrollsSidewaysGoesFirst() {
        let swipes = install()
        let wide = scrollView(contentSize: CGSize(width: 900, height: 200))
        let tall = scrollView(contentSize: CGSize(width: 300, height: 2000))
        XCTAssertTrue(swipes.waits(swipes.content, for: wide), "停在最左边也让")
        wide.contentOffset.x = 400
        XCTAssertTrue(swipes.waits(swipes.content, for: wide))
        XCTAssertFalse(swipes.waits(swipes.content, for: tall))
        XCTAssertFalse(swipes.blocks(swipes.content, tall), "上下滚不用等")
        wide.isScrollEnabled = false
        XCTAssertFalse(swipes.waits(swipes.content, for: wide), "关了滚动就不用让")

        // 从屏幕边缘起手的，页面里的滚动都等它
        for edge in [swipes.left, swipes.right] {
            XCTAssertFalse(swipes.waits(edge, for: scrollView(contentSize: CGSize(width: 900, height: 200))))
            XCTAssertTrue(swipes.blocks(edge, tall))
        }
    }

    /// 随手写时从左往右的一笔不能当成返回；手指、触控板和鼠标都行。
    func testApplePencilNeverSwipesThePage() {
        let swipes = install()
        for swipe in [swipes.left, swipes.right, swipes.content] {
            let types = swipe.allowedTouchTypes.compactMap { UITouch.TouchType(rawValue: $0.intValue) }
            XCTAssertEqual(types, [.direct, .indirect, .indirectPointer])
        }
    }

    func testEachSwipeIsOnOnlyWhenItLeadsSomewhere() {
        let both = install()
        XCTAssertEqual(both.enabled, [true, true, true])
        XCTAssertEqual(install(back: false).enabled, [false, true, false])
        XCTAssertEqual(install(forward: false).enabled, [true, false, true])
        XCTAssertEqual(install(content: false).enabled, [true, true, false], "编辑地址栏时只留左右边缘")
        XCTAssertEqual(install(back: false, ownsLeftEdge: true).enabled, [true, true, false], "退不回去也占住左边缘")
    }

    /// 滑到一半，手势跟着页面一起拆掉了，或者页面的宽度变了：说一声打断了，只说一次。没在滑的时候不用说。
    /// 宽度变了的，手势还开着，等下一次按下去。
    func testTakingTheSwipeDownMidwayCountsAsCancelled() {
        for isDragging in [false, true] {
            for interrupt in [PageSwipeInstaller.Coordinator.uninstallRecognizers, PageSwipeInstaller.Coordinator.interrupt] {
                var began = 0, cancelled = 0
                let swipes = install(onBegan: { _ in began += 1 }, onCancelled: { cancelled += 1 })
                if isDragging { HeldPan.press(swipes.content, swipes.coordinator) }
                XCTAssertEqual(began, isDragging ? 1 : 0)
                interrupt(swipes.coordinator)()
                interrupt(swipes.coordinator)()
                XCTAssertEqual(cancelled, began)
                XCTAssertEqual(swipes.enabled, [true, true, true])
            }
        }
    }

    // MARK: -

    @MainActor private struct Swipes {
        let coordinator: PageSwipeInstaller.Coordinator
        let host: UIView
        let left, right, content: UIPanGestureRecognizer

        var enabled: [Bool] { [left, right, content].map { $0.isEnabled } }

        func waits(_ swipe: UIPanGestureRecognizer, for scroll: UIScrollView) -> Bool {
            coordinator.gestureRecognizer(swipe, shouldRequireFailureOf: scroll.panGestureRecognizer)
        }

        func blocks(_ swipe: UIPanGestureRecognizer, _ scroll: UIScrollView) -> Bool {
            coordinator.gestureRecognizer(swipe, shouldBeRequiredToFailBy: scroll.panGestureRecognizer)
        }
    }

    private func install(
        back: Bool = true, forward: Bool = true, content: Bool = true, ownsLeftEdge: Bool = false,
        onBegan: @escaping (PageSwipeRules.Start) -> Void = { _ in }, onCancelled: @escaping () -> Void = {}
    ) -> Swipes {
        let coordinator = PageSwipeInstaller.Coordinator(PageSwipeInstaller(
            canSwipeBack: back, canSwipeForward: forward, allowsContentSwipe: content, contentTop: 0,
            ownsLeftEdge: ownsLeftEdge, isBusy: false, onBegan: onBegan, onChanged: { _ in }, onEnded: { _, _ in }, onCancelled: onCancelled
        ))
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        coordinator.installRecognizers(on: host)
        let pans = (host.gestureRecognizers ?? []).compactMap { $0 as? UIPanGestureRecognizer }
        func edge(_ edges: UIRectEdge) -> UIPanGestureRecognizer {
            pans.first { ($0 as? UIScreenEdgePanGestureRecognizer)?.edges == edges }!
        }
        return Swipes(
            coordinator: coordinator, host: host, left: edge(.left), right: edge(.right),
            content: pans.first { !($0 is UIScreenEdgePanGestureRecognizer) }!
        )
    }

    private func scrollView(contentSize: CGSize) -> UIScrollView {
        let view = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        view.contentSize = contentSize
        return view
    }
}
