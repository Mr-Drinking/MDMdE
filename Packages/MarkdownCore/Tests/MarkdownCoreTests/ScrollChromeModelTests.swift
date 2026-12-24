// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// Chrome 式顶栏收起进度（移植自 Chromium 的 FullscreenModel，见 ScrollChromeModel.swift）。
final class ScrollChromeModelTests: XCTestCase {

    func testDefaultCollapseDistanceAndDeadzoneKeepShortDragExpanded() {
        var model = ScrollChromeModel()
        model.toolbarHeightsDidChange(delta: 4)
        XCTAssertEqual(model.toolbarHeightDelta, ScrollChromeModel.minimumCollapseDistance)
        XCTAssertEqual(model.collapseThreshold, ScrollChromeModel.defaultCollapseThreshold)

        // 16pt 死区内顶栏完全不动
        model.handle(editor(.dragBegan, 0))
        model.handle(editor(.scrolled, 16))
        XCTAssertEqual(model.progress, 1)

        // 单次拖 30pt（越过死区 14pt）：仍在过半以上，松手回到展开
        model.handle(editor(.scrolled, 30))
        XCTAssertGreaterThan(model.progress, 0.5)
        model.handle(editor(.dragEnded, 30))
        model.handle(editor(.scrollEnded, 30))
        XCTAssertEqual(model.progress, 1)

        // 新一轮拖动：16pt 死区 + 40pt = 56pt 到一半，16 + 80 = 96pt 完全收起
        model.handle(editor(.dragBegan, 30))
        model.handle(editor(.scrolled, 86))
        XCTAssertEqual(model.progress, 0.5, accuracy: 0.0001)
        model.handle(editor(.scrolled, 126))
        XCTAssertEqual(model.progress, 0)
    }

    func testCollapseDistanceRespectsTallerToolbarAndShortPage() {
        var model = ScrollChromeModel()
        model.toolbarHeightsDidChange(delta: 96)
        XCTAssertEqual(model.toolbarHeightDelta, 96)
        model.toolbarHeightsDidChange(delta: 44)
        XCTAssertEqual(model.toolbarHeightDelta, ScrollChromeModel.minimumCollapseDistance)
        // 正文连同顶部留白只能滚 90pt：超过 80pt 行程，但不足「80pt + 16pt 死区」，不应收起。
        model.handle(editor(.dragBegan, -103, contentHeight: 861))
        model.handle(editor(.scrolled, -13, contentHeight: 861))
        XCTAssertFalse(model.canCollapseToolbar)
        XCTAssertEqual(model.progress, 1)
    }

    func testDeadzonePreservedAcrossDuplicateOffsetAndSkippedOnExpand() {
        var model = ScrollChromeModel(toolbarHeightDelta: 80, collapseThreshold: 16)
        model.handle(editor(.dragBegan, 100))
        // 已在死区里拖了 10pt，重复相同偏移回调不能重置死区
        model.handle(editor(.scrolled, 110))
        XCTAssertEqual(model.progress, 1)
        model.handle(editor(.scrolled, 110))
        XCTAssertEqual(model.progress, 1)
        // 再拖 10pt（累计 20pt，超出死区 4pt）：进度应立刻降到 1 - 4/80 = 0.95
        model.handle(editor(.scrolled, 120))
        XCTAssertEqual(model.progress, 0.95, accuracy: 0.0001)

        // 收到底后往回滚：展开不设死区
        model.handle(editor(.scrolled, 220))
        XCTAssertEqual(model.progress, 0)
        model.handle(editor(.scrolled, 210))
        XCTAssertEqual(model.progress, 0)
        model.handle(editor(.scrolled, 170))
        XCTAssertEqual(model.progress, 0.5, accuracy: 0.0001)
        model.handle(editor(.scrolled, 130))
        XCTAssertEqual(model.progress, 1, accuracy: 0.0001)

        // 回到完全展开后再次反转往下滚：重新启用 16pt 死区
        model.handle(editor(.scrolled, 135))
        XCTAssertEqual(model.progress, 1)
        model.handle(editor(.scrolled, 151))
        XCTAssertEqual(model.progress, 1)
        model.handle(editor(.scrolled, 159))
        XCTAssertEqual(model.progress, 0.9, accuracy: 0.0001)
    }

    func testDuplicateOffsetAtFullExpansionKeepsDeadzoneOnReversal() {
        var model = ScrollChromeModel()
        model.handle(editor(.dragBegan, 200))
        model.handle(editor(.scrolled, 296))
        XCTAssertEqual(model.progress, 0)
        model.handle(editor(.scrolled, 292))
        model.handle(editor(.scrolled, 212))
        XCTAssertEqual(model.progress, 1)

        // 刚好完全展开时收到重复回调。反向再滚 44pt，扣掉死区后还不到一半。
        model.handle(editor(.scrolled, 212))
        model.handle(editor(.scrolled, 216))
        XCTAssertEqual(model.progress, 1)
        model.handle(editor(.scrolled, 256))
        XCTAssertEqual(model.progress, 0.7, accuracy: 1e-6)
        model.handle(editor(.scrollEnded, 256))
        XCTAssertEqual(model.progress, 1)
    }

    func testMidDragReversalAdoptsPresentedProgressButBounceDoesNot() {
        var model = ScrollChromeModel(toolbarHeightDelta: 80, collapseThreshold: 16)
        model.handle(editor(.dragBegan, 200))
        // 快速往下拖，模型瞬间归零，但屏幕追赶动画只收到 0.6
        model.handle(editor(.scrolled, 320))
        XCTAssertEqual(model.progress, 0)

        // 同方向继续往下拖：不打断追赶，模型仍为 0
        model.handle(editor(.scrolled, 340), presentedProgress: 0.5)
        XCTAssertEqual(model.progress, 0)

        // 手指仍在屏幕上突然往回拖：从屏幕实际进度 0.5 接手，随后往 1 展开，不逆着手指往下掉
        model.handle(editor(.scrolled, 330), presentedProgress: 0.5)
        XCTAssertEqual(model.progress, 0.5, accuracy: 0.0001)
        model.handle(editor(.scrolled, 310))
        XCTAssertEqual(model.progress, 0.75, accuracy: 0.0001)

        // 惯性阶段（已松手）在顶部过冲回弹：即使 presentedProgress 滞后，也不能打断展开
        model.handle(editor(.scrolled, 100))
        XCTAssertEqual(model.progress, 1)
        model.handle(editor(.dragEnded, 100))
        model.handle(editor(.scrolled, -130), presentedProgress: 0.4)
        model.handle(editor(.scrolled, -110), presentedProgress: 0.5)
        XCTAssertEqual(model.progress, 1)
        XCTAssertTrue(model.handle(editor(.scrollEnded, -103)))
        XCTAssertEqual(model.progress, 1)
    }

    /// 顶栏可收 40pt（无死区），顶部留白 60pt，可见 700pt，内容 3000pt；手指按下、开始滚动。
    private func makeModel() -> ScrollChromeModel {
        var model = ScrollChromeModel(toolbarHeightDelta: 40, collapseThreshold: 0)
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

        var short = ScrollChromeModel(toolbarHeightDelta: 40, collapseThreshold: 0)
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

    /// 滚到没排过的地方，滚动位置补来补去，正文在屏幕上没动：顶栏只认手指走的那些。往上、往下滚，收着、展开、收到一半都一样。
    func testShiftedContentDoesNotCountAsScrolling() {
        var random = SeededGenerator(seed: 7)
        for _ in 0..<200 {
            var plain = ScrollChromeModel(), shifted = ScrollChromeModel(), offset = 5000.0, shift = 0.0
            for model in [0, 1] {
                if model == 0 { plain.handle(editor(.dragBegan, offset)) } else { shifted.handle(editor(.dragBegan, offset)) }
            }
            for _ in 0..<40 {
                offset += Double(Int.random(in: -60...60, using: &random))
                plain.handle(editor(.scrolled, offset))
                shifted.handle(editor(.scrolled, offset + shift))
                // 一步里可能补几次，方向不一定
                for _ in 0..<Int.random(in: 0...3, using: &random) {
                    shift += Double(Int.random(in: -300...300, using: &random))
                    shifted.handle(editor(.contentShifted, offset + shift))
                }
                XCTAssertEqual(shifted.progress, plain.progress, accuracy: 1e-9)
            }
            XCTAssertEqual(shifted.handle(editor(.scrollEnded, offset + shift)), plain.handle(editor(.scrollEnded, offset)))
            XCTAssertEqual(shifted.progress, plain.progress)
        }
    }

    func testProgrammaticScrollDoesNotMoveToolbar() {
        var model = ScrollChromeModel(toolbarHeightDelta: 40, collapseThreshold: 0)
        model.topInset = 60
        model.scrollViewHeight = 700
        model.contentHeight = 3000
        model.setYContentOffset(-60)
        // 没在滚（程序跳转）
        model.setYContentOffset(800)
        XCTAssertEqual(model.progress, 1)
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
            var model = ScrollChromeModel(toolbarHeightDelta: 32, collapseThreshold: 0)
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

    func testLatePreviewLoadDoesNotExpandChromeAfterEditorStops() {
        var model = ScrollChromeModel()
        model.handle(editor(.dragBegan, -103))
        model.handle(editor(.scrolled, 200))
        model.handle(editor(.scrollEnded, 200))
        XCTAssertEqual(model.progress, 0)

        // 并排预览首次载入比编辑区的拖动晚，网页还停在顶部。
        XCTAssertFalse(model.handle(preview(.scrolled, 0)))
        XCTAssertEqual(model.progress, 0)
        // 用户转到预览侧拖动后，由预览控制顶栏。
        model.handle(preview(.dragBegan, 300))
        model.handle(preview(.scrolled, 200))
        model.handle(preview(.scrollEnded, 200))
        XCTAssertEqual(model.progress, 1)
    }

    func testPreviewCanTakeOverDuringEditorDecelerationAndScrollToTopLater() {
        var model = ScrollChromeModel(toolbarHeightDelta: 32, collapseThreshold: 0)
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
        var model = ScrollChromeModel(toolbarHeightDelta: 32, collapseThreshold: 0)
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
        var model = ScrollChromeModel(toolbarHeightDelta: 32, collapseThreshold: 0)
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

    /// 同一篇在编辑和预览之间切换：顶栏停在原来的样子。换上来的那一侧还在载入、被程序滚来滚去，都不算；停稳以后再滚，照常收放。
    func testHeldToolbarIgnoresThePageUntilItSettles() {
        for collapsed in [true, false] {
            var model = ScrollChromeModel()
            model.hold(collapsed: collapsed)
            for y in [0.0, 4000, 1200, -20, 900] {
                XCTAssertFalse(model.handle(preview(.scrolled, y)))
                XCTAssertEqual(model.progress, collapsed ? 0 : 1, "载入时滚到\(y)")
            }
            XCTAssertFalse(model.settle(on: preview(.scrolled, 900)))
            XCTAssertEqual(model.progress, collapsed ? 0 : 1, "停稳了")

            model.handle(preview(.dragBegan, 900))
            for step in 1...20 { model.handle(preview(.scrolled, 900 + Double(step) * (collapsed ? -8 : 8))) }
            model.handle(preview(.scrollEnded, collapsed ? 740 : 1060))
            XCTAssertEqual(model.progress, collapsed ? 1 : 0, "手指滚了一截")
        }
    }

    /// 换上来的那一侧停在最顶上，或者短得滚不动：收着的顶栏没有办法滚出来，要展开。手指已经在滚的不管。
    func testSettlingExpandsAToolbarThatCannotBeScrolledOut() {
        let atTop = editor(.scrolled, -103), short = editor(.scrolled, -60, contentHeight: 500)
        for page in [atTop, short] {
            var model = ScrollChromeModel()
            model.hold(collapsed: true)
            XCTAssertTrue(model.settle(on: page))
            XCTAssertEqual(model.progress, 1)
        }
        var model = ScrollChromeModel()
        model.hold(collapsed: true)
        model.handle(editor(.dragBegan, 400))
        XCTAssertFalse(model.settle(on: atTop))
        XCTAssertEqual(model.progress, 0)
    }

    /// 慢慢滚回最顶上，剩下的路不够展开到一半，停下来也要展开：再往上没有正文了，收着只剩一块空白。
    func testStoppingAtTheVeryTopExpands() {
        for (start, expected) in [(-83.0, 1.0), (300, 0)] {
            var model = ScrollChromeModel()
            model.hold(collapsed: true)
            XCTAssertFalse(model.settle(on: editor(.scrolled, start)))
            model.handle(editor(.dragBegan, start))
            for step in 1...10 { model.handle(editor(.scrolled, start - Double(step) * 2)) }
            XCTAssertLessThan(model.progress, 0.5)
            model.handle(editor(.scrollEnded, start - 20))
            XCTAssertEqual(model.progress, expected, "停在\(start - 20)")
        }
    }

    func testDragDuringSnapStartsFromPresentedProgress() {
        var model = ScrollChromeModel(toolbarHeightDelta: 32, collapseThreshold: 0)
        model.handle(editor(.dragBegan, 2000))
        model.handle(editor(.scrolled, 2024))
        XCTAssertTrue(model.handle(editor(.scrollEnded, 2024)))
        XCTAssertEqual(model.progress, 0)

        model.handle(editor(.dragBegan, 2024), presentedProgress: 0.125)
        model.handle(editor(.scrolled, 2016))
        XCTAssertEqual(model.progress, 0.375)
    }
}
