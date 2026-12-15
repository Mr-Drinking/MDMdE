// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class TopChromeHitAreaTests: XCTestCase {

    private func range(center: Double, height: Double = 44, barHeight: Double) -> ClosedRange<Double> {
        let shift = TopChromeHitArea.verticalShift(center: center, height: height, barHeight: barHeight)
        return (center + shift - height / 2)...(center + shift + height / 2)
    }

    /// iPhone 竖屏：第一行中线 22pt，收起后顶栏 44pt，居中正好放下，不用挪。
    func testPortraitFitsWithoutShift() {
        XCTAssertEqual(TopChromeHitArea.verticalShift(center: 22, height: 44, barHeight: 44), 0)
    }

    /// 横屏：中线 30pt、顶栏 49pt。居中是 [8, 52]，往上挪 3pt 变成 [5, 49]。
    func testLandscapeShiftsUpIntoTheBar() {
        XCTAssertEqual(range(center: 30, barHeight: 49), 5...49)
    }

    /// 超大字号：小胶囊 34pt，顶栏 51pt，居中是 [8, 52]，挪到 [7, 51]。
    func testLargeTextLandscape() {
        XCTAssertEqual(range(center: 30, barHeight: 51), 7...51)
    }

    /// 紧凑高度的窄窗口（`CompactTopBar`）：中线 32pt、顶栏 51pt，居中是 [10, 54]，挪到 [7, 51]。
    func testNarrowCompactHeightWindow() {
        XCTAssertEqual(range(center: 32, barHeight: 51), 7...51)
    }

    /// 还没量到第一行时的兜底：竖屏小胶囊顶边 2pt、中线 17pt，居中是 [-5, 39]，往下挪到 [0, 44]。
    func testFallbackShiftsDownBelowTheTopEdge() {
        XCTAssertEqual(range(center: 17, barHeight: 44), 0...44)
        // 中线 23pt 时居中是 [1, 45]，下沿伸出 1pt，往上挪到 [0, 44]
        XCTAssertEqual(range(center: 23, barHeight: 44), 0...44)
    }

    /// 收起过渡的中途顶栏还高，点按区按胶囊居中就在顶栏里，不挪。
    func testTransitionFrameWithTallerBar() {
        XCTAssertEqual(TopChromeHitArea.verticalShift(center: 40, height: 44, barHeight: 90), 0)
    }

    /// 顶栏比点按区还矮（不该出现）：贴着顶栏下沿，不穿到正文。
    func testBarShorterThanHitAreaKeepsBottomInside() {
        XCTAssertEqual(range(center: 20, barHeight: 40).upperBound, 40)
    }
}
