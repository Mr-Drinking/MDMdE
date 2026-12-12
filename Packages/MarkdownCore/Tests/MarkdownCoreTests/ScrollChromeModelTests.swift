// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// Chrome 式顶栏收起进度（移植自 Chromium 的 FullscreenModel，见 ScrollChromeModel.swift）。
final class ScrollChromeModelTests: XCTestCase {

    func testDefaultCollapseDistanceKeepsShortDragExpanded() {
        var model = ScrollChromeModel()
        model.toolbarHeightsDidChange(delta: 4)
        XCTAssertEqual(model.toolbarHeightDelta, ScrollChromeModel.minimumCollapseDistance)
        model.handle(editor(.dragBegan, 0))
        model.handle(editor(.scrolled, 20))
        XCTAssertGreaterThan(model.progress, 0.5)
        model.handle(editor(.dragEnded, 20))
        model.handle(editor(.scrollEnded, 20))
        XCTAssertEqual(model.progress, 1)

        model.handle(editor(.dragBegan, 20))
        model.handle(editor(.scrolled, 44))
        XCTAssertEqual(model.progress, 0.5, accuracy: 0.0001)
        model.handle(editor(.scrolled, 68))
        XCTAssertEqual(model.progress, 0)
    }

    func testCollapseDistanceRespectsTallerToolbarAndShortPage() {
        var model = ScrollChromeModel()
        model.toolbarHeightsDidChange(delta: 96)
        XCTAssertEqual(model.toolbarHeightDelta, 96)
        model.toolbarHeightsDidChange(delta: 44)
        XCTAssertEqual(model.toolbarHeightDelta, ScrollChromeModel.minimumCollapseDistance)
        // 正文连同顶部留白只能滚 46pt：比高度差长，比收起距离短。
        model.handle(editor(.dragBegan, -103, contentHeight: 817))
        model.handle(editor(.scrolled, -57, contentHeight: 817))
        XCTAssertFalse(model.canCollapseToolbar)
        XCTAssertEqual(model.progress, 1)
    }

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

    private final class Editor {}
    private final class Preview {}

    private func editor(
        _ phase: ScrollChromeSample.Phase, _ offset: Double, contentHeight: Double = 20_000
    ) -> ScrollChromeSample {
        ScrollChromeSample(phase, source: ObjectIdentifier(Editor.self), offsetY: offset,
                           topInset: 103, contentHeight: contentHeight, viewportHeight: 874)
    }

    private func preview(_ phase: ScrollChromeSample.Phase, _ offset: Double) -> ScrollChromeSample {
        ScrollChromeSample(phase, source: ObjectIdentifier(Preview.self), offsetY: offset,
                           topInset: 0, contentHeight: 30_000, viewportHeight: 874)
    }

    func testEditorDragIgnoresPreviewScrollingInEitherDirection() {
        for (scale, translation) in [(1.4, 100.0), (0.6, 0.0)] {
            var model = ScrollChromeModel(toolbarHeightDelta: 32)
            model.handle(editor(.dragBegan, 2000))
            for step in 1...5 {
                let y = 2000 + Double(step * 3)
                model.handle(editor(.scrolled, y))
                model.handle(preview(.scrolled, y * scale + translation))
            }
            XCTAssertEqual(model.progress, 0.53125)
            model.handle(preview(.dragEnded, 0))
            model.handle(preview(.scrollEnded, 0))
            XCTAssertTrue(model.isDragging)
            XCTAssertTrue(model.isScrolling)
            model.handle(editor(.dragEnded, 2015))
            for step in 1...20 {
                let y = 2015 - Double(step * 3)
                model.handle(editor(.scrolled, y))
                model.handle(preview(.scrolled, y * scale + translation))
            }
            model.handle(editor(.scrollEnded, 1955))
            XCTAssertEqual(model.progress, 1)
        }
    }

    func testPreviewCanTakeOverDuringEditorDecelerationAndScrollToTopLater() {
        var model = ScrollChromeModel(toolbarHeightDelta: 32)
        model.handle(editor(.dragBegan, 2000))
        model.handle(editor(.scrolled, 2010))
        model.handle(editor(.dragEnded, 2010))
        model.handle(preview(.dragBegan, 4000))
        XCTAssertEqual(model.progress, 0.6875)
        model.handle(editor(.scrollEnded, 2030))
        model.handle(preview(.scrolled, 4032))
        XCTAssertEqual(model.progress, 0)
        model.handle(preview(.scrollEnded, 4032))
        XCTAssertTrue(model.handle(preview(.scrolled, 0)))
        XCTAssertEqual(model.progress, 1)
    }

    func testShortContentUsesTopInsetAndCanStillExpand() {
        var model = ScrollChromeModel(toolbarHeightDelta: 32)
        model.handle(editor(.dragBegan, -103, contentHeight: 791))
        model.handle(editor(.scrolled, -83, contentHeight: 791))
        model.handle(editor(.scrollEnded, -83, contentHeight: 791))
        XCTAssertEqual(model.progress, 1)

        model.handle(editor(.dragBegan, -103, contentHeight: 804))
        XCTAssertTrue(model.canCollapseToolbar)
        model.handle(editor(.scrolled, -71, contentHeight: 804))
        XCTAssertEqual(model.progress, 0)
        model.handle(editor(.scrolled, -85, contentHeight: 791))
        model.handle(editor(.scrolled, -102, contentHeight: 791))
        XCTAssertEqual(model.progress, 0.53125)
    }

    func testSecondDragAtBottomExpandsAndKeepsToolbarOpenThroughBounce() {
        var model = ScrollChromeModel(toolbarHeightDelta: 32)
        let height = 5000.0
        let bottom = height - 874
        model.handle(editor(.dragBegan, bottom - 200, contentHeight: height))
        for step in 1...20 {
            model.handle(editor(.scrolled, bottom - 200 + Double(step * 10), contentHeight: height))
        }
        model.handle(editor(.scrollEnded, bottom, contentHeight: height))
        XCTAssertEqual(model.progress, 0)
        XCTAssertTrue(model.handle(editor(.dragBegan, bottom, contentHeight: height)))
        model.handle(editor(.scrolled, bottom + 20, contentHeight: height))
        model.handle(editor(.scrolled, bottom, contentHeight: height))
        model.handle(editor(.scrollEnded, bottom, contentHeight: height))
        XCTAssertEqual(model.progress, 1)
    }

    func testDragDuringSnapStartsFromPresentedProgress() {
        var model = ScrollChromeModel(toolbarHeightDelta: 32)
        model.handle(editor(.dragBegan, 2000))
        model.handle(editor(.scrolled, 2024))
        XCTAssertTrue(model.handle(editor(.scrollEnded, 2024)))
        XCTAssertEqual(model.progress, 0)

        model.handle(editor(.dragBegan, 2024), presentedProgress: 0.125)
        model.handle(editor(.scrolled, 2016))
        XCTAssertEqual(model.progress, 0.375)
    }
}
