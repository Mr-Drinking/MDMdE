// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 圆角半径取自 iOS 27.2 模拟器上量到的值（ContainerCornerRadiusReader，布局坐标）：收起时面板是 80pt 高的胶囊，圆角 40pt；
/// 中等高度 13 mini 36pt、18 Pro Max 54pt；全高时面板的底角就是屏幕圆角，13 mini 44pt、18 Pro Max 62pt。
final class SheetControlBarLayoutTests: XCTestCase {

    private func insets(_ radius: Double, _ horizontal: Double, _ bottom: Double) -> (Double, Double) {
        let result = SheetControlBarLayout.insets(cornerRadius: radius, barHeight: 52, baseHorizontal: horizontal, baseBottom: bottom)
        return (result.horizontal, result.bottom)
    }

    func testInsetsAtTheMeasuredCorners() {
        let cases: [(radius: Double, base: (Double, Double), expected: (Double, Double), note: String)] = [
            (40, (12, 14), (12, 14), "收起：上下各 14pt，按钮在胶囊里居中"),
            (36, (12, 12), (12, 12), "13 mini 中等高度"),
            (44, (12, 20), (12, 20), "13 mini 全高：面板的底角就是屏幕圆角"),
            (54, (12, 12), (22, 22), "18 Pro Max 中等高度：同心要 28pt，留 6pt 余量"),
            (62, (12, 20), (30, 30), "18 Pro Max 全高：屏幕圆角 62pt"),
        ]
        for c in cases {
            let (h, v) = insets(c.radius, c.base.0, c.base.1)
            XCTAssertEqual(h, c.expected.0, accuracy: 0.001, c.note)
            XCTAssertEqual(v, c.expected.1, accuracy: 0.001, c.note)
        }
    }

    func testInsetsChangeContinuouslyWithTheRadius() {
        // 拖动面板时圆角一帧帧变：离边距离不能跳
        var previous = insets(30, 12, 12)
        var radius = 30.0
        while radius <= 70 {
            let current = insets(radius, 12, 12)
            XCTAssertGreaterThanOrEqual(current.0, previous.0)
            XCTAssertLessThanOrEqual(current.0 - previous.0, 0.5 + 1e-9)
            previous = current
            radius += 0.5
        }
    }
}
