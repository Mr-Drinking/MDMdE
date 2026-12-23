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

    /// 点按区按胶囊居中，伸出顶栏的那一截挪回来。
    func testHitAreaStaysInsideTheBar() {
        let cases: [(center: Double, barHeight: Double, expected: ClosedRange<Double>, note: String)] = [
            (22, 44, 0...44, "iPhone 竖屏：第一行中线 22pt，居中正好放下，不挪"),
            (30, 49, 5...49, "横屏：居中是 [8, 52]，往上挪 3pt"),
            (30, 51, 7...51, "超大字号横屏：小胶囊 34pt，居中是 [8, 52]"),
            (32, 51, 7...51, "紧凑高度的窄窗口（CompactTopBar）：居中是 [10, 54]"),
            (17, 44, 0...44, "还没量到第一行时的兜底：居中是 [-5, 39]，往下挪"),
            (23, 44, 0...44, "居中是 [1, 45]，下沿伸出 1pt，往上挪"),
            (40, 90, 18...62, "收起过渡的中途顶栏还高：居中就在顶栏里，不挪"),
        ]
        for c in cases { XCTAssertEqual(range(center: c.center, barHeight: c.barHeight), c.expected, c.note) }
    }

    /// 顶栏比点按区还矮（不该出现）：贴着顶栏下沿，不穿到正文。
    func testBarShorterThanHitAreaKeepsBottomInside() {
        XCTAssertEqual(range(center: 20, barHeight: 40).upperBound, 40)
    }
}
