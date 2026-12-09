// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// Chrome 式顶栏收起进度（移植自 Chromium 的 FullscreenModel，见 ScrollChromeModel.swift）。
final class ScrollChromeModelTests: XCTestCase {

    /// 顶栏可收 40pt，顶部留白 60pt，可见 700pt，内容 3000pt；手指按下、开始滚动。
    private func makeModel() -> ScrollChromeModel {
        var model = ScrollChromeModel(toolbarHeightDelta: 40)
        model.topInset = 60
        model.scrollViewHeight = 700
        model.contentHeight = 3000
        model.setYContentOffset(-60)
        model.setDragging(true)
        model.setScrolling(true)
        return model
    }

    func testFollowsFingerWhileScrollingDown() {
        var model = makeModel()
        model.setYContentOffset(-40)
        XCTAssertEqual(model.progress, 0.5, accuracy: 0.0001)
        model.setYContentOffset(-20)
        XCTAssertEqual(model.progress, 0, accuracy: 0.0001)
        model.setYContentOffset(300)
        XCTAssertEqual(model.progress, 0, accuracy: 0.0001)
    }

    func testReversingDirectionShowsToolbarImmediately() {
        var model = makeModel()
        model.setYContentOffset(100)
        model.setYContentOffset(400)
        XCTAssertEqual(model.progress, 0)
        // 不用滚回收起的地方：一往回滚就从 0 开始涨（Chromium 的 SetLastScrollDirection）
        model.setYContentOffset(380)
        model.setYContentOffset(370)
        XCTAssertEqual(model.progress, 0.25, accuracy: 0.0001)
        model.setYContentOffset(300)
        XCTAssertEqual(model.progress, 1, accuracy: 0.0001)
    }

    func testSnapsToNearestEndWhenScrollEnds() {
        var model = makeModel()
        model.setYContentOffset(-35)   // 收了 25pt，进度 0.375
        model.setDragging(false)
        XCTAssertEqual(model.setScrolling(false), 0)
        model.animationEnded(withProgress: 0)
        XCTAssertEqual(model.progress, 0)

        var other = makeModel()
        other.setYContentOffset(-50)   // 收了 10pt，进度 0.75
        other.setDragging(false)
        XCTAssertEqual(other.setScrolling(false), 1)
    }

    func testNewDragContinuesFromCurrentProgress() {
        var model = makeModel()
        model.setYContentOffset(500)
        model.setDragging(false)
        model.setScrolling(false)
        model.animationEnded(withProgress: 0)
        // 再按下往下滚：仍是收起
        model.setDragging(true)
        model.setScrolling(true)
        model.setYContentOffset(600)
        XCTAssertEqual(model.progress, 0)
        // 往回滚：反转的那一帧从当前进度重新起算（同 Chromium，那一帧的位移不计），之后每滚 1pt 展开 1/40
        model.setYContentOffset(590)
        XCTAssertEqual(model.progress, 0)
        model.setYContentOffset(570)
        XCTAssertEqual(model.progress, 0.5, accuracy: 0.0001)
    }

    func testIgnoresBounceAtTopAndShortContent() {
        var model = makeModel()
        // 在顶上往下拉（越界）再回弹：回弹不收顶栏
        model.setYContentOffset(-120)
        model.setYContentOffset(-90)
        model.setYContentOffset(-60)
        XCTAssertEqual(model.progress, 1)

        var short = ScrollChromeModel(toolbarHeightDelta: 40)
        short.topInset = 60
        short.scrollViewHeight = 700
        short.contentHeight = 500
        short.setYContentOffset(-60)
        short.setDragging(true)
        short.setScrolling(true)
        short.setYContentOffset(-30)
        XCTAssertEqual(short.progress, 1)
        XCTAssertFalse(short.canCollapseToolbar)
    }

    func testProgrammaticScrollAndDisabledModelDoNotMoveToolbar() {
        var model = ScrollChromeModel(toolbarHeightDelta: 40)
        model.topInset = 60
        model.scrollViewHeight = 700
        model.contentHeight = 3000
        model.setYContentOffset(-60)
        // 没在滚（程序跳转）
        model.setYContentOffset(800)
        XCTAssertEqual(model.progress, 1)

        var disabled = makeModel()
        disabled.isEnabled = false
        disabled.setYContentOffset(200)
        XCTAssertEqual(disabled.progress, 1)
    }

    func testResetForNavigationExpandsToolbar() {
        var model = makeModel()
        model.setYContentOffset(200)
        XCTAssertEqual(model.progress, 0)
        model.resetForNavigation()
        XCTAssertEqual(model.progress, 1)
        XCTAssertFalse(model.isScrolling)
    }
}
