// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 气泡贴着正在写的那一行，不盖住它，也不出能摆的地方。
final class LinkCompletionBubblePlaceTests: XCTestCase {
    /// 手机竖屏开着键盘：安全区以内、键盘和格式条上面，顶栏到 110。
    private let portrait = CGRect(x: 16, y: 50, width: 343, height: 400)

    private func place(_ rows: Int, at y: CGFloat, x: CGFloat = 100, in area: CGRect? = nil, chrome: CGFloat = 110, wasAbove: Bool? = nil) -> LinkCompletionBubblePlace {
        LinkCompletionBubblePlace(
            rows: rows, rowHeight: 44, beside: CGRect(x: x, y: y, width: 0, height: 24), titleInset: 48, in: area ?? portrait, chromeBottom: chrome, wasAbove: wasAbove
        )
    }

    func testNeverCoversTheLineOrLeavesTheArea() {
        for area in [portrait, CGRect(x: 16, y: 0, width: 780, height: 150), CGRect(x: 16, y: 24, width: 800, height: 1_100)] {
            for y in stride(from: area.minY, through: area.maxY - 24, by: 7) {
                for rows in [1, 2, 3, 6, 7, 500] {
                    for wasAbove in [nil, true, false] {
                        let place = place(rows, at: y, in: area, wasAbove: wasAbove), line = CGRect(x: 0, y: y, width: 1_000, height: 24)
                        XCTAssertFalse(place.frame.intersects(line), "盖住了正在写的那一行")
                        XCTAssertEqual(place.isAbove, place.frame.maxY < y)
                        XCTAssertGreaterThanOrEqual(place.frame.height, 44 + 2 * place.padding, "至少看得见一行")
                        // 只剩不到一行的地方时没有办法，别的时候都不出去
                        if max(y - area.minY, area.maxY - y - 24) >= 44 + 8 + 6 { XCTAssertTrue(area.contains(place.frame), "\(area) \(y) \(rows) \(place)") }
                    }
                }
            }
        }
    }

    func testPrefersBelowAndLeavesTheChromeAlone() {
        XCTAssertFalse(place(3, at: 150).isAbove)
        XCTAssertEqual(place(3, at: 150).frame.minY, 150 + 24 + 6)
        XCTAssertTrue(place(3, at: 380).isAbove, "下面放不下")
        XCTAssertGreaterThanOrEqual(place(6, at: 330).frame.minY, 110, "上面够放，不盖顶栏")
        // 两边都放不下全部，哪边宽就在哪边，露半行
        let tight = place(6, at: 280)
        XCTAssertGreaterThanOrEqual(tight.frame.minY, 110)
        XCTAssertEqual((tight.frame.height - 24).truncatingRemainder(dividingBy: 44), 22, "露半行，看得出能往下滚")
        // 横屏手机：两边都只剩一两行，才盖住顶栏
        let landscape = CGRect(x: 60, y: 8, width: 690, height: 150)
        XCTAssertTrue(place(5, at: 125, in: landscape, chrome: 60).isAbove)
        XCTAssertLessThan(place(5, at: 125, in: landscape, chrome: 60).frame.minY, 60)
    }

    /// 边打边筛，行数一直在变：放得下就留在原来那一边，不来回跳。
    func testStaysOnItsSide() {
        let many = place(20, at: 330)
        XCTAssertTrue(many.isAbove)
        XCTAssertTrue(place(1, at: 330, wasAbove: true).isAbove, "只剩一行，下面也放得下了")
        XCTAssertFalse(place(1, at: 330).isAbove)
        // 贴着那一行的那条边不动，只有另一边伸缩
        XCTAssertEqual(place(1, at: 330, wasAbove: true).frame.maxY, many.frame.maxY)
        // 键盘出来，这边放不下了才换
        XCTAssertTrue(place(6, at: 380, wasAbove: false).isAbove)
    }

    /// 左右跟着光标走，名字从光标底下开始；到边就停。手机上不占满，也跟得动。
    func testFollowsTheCaret() {
        let wide = CGRect(x: 16, y: 24, width: 800, height: 700)
        for x in stride(from: CGFloat(76), through: 500, by: 53) { XCTAssertEqual(place(3, at: 100, x: x, in: wide).frame.minX, x - 60) }
        XCTAssertEqual(place(3, at: 100, x: 300, in: wide).frame.width, 360)
        XCTAssertEqual(place(3, at: 100, x: 20, in: wide).frame.minX, 16)
        XCTAssertEqual(place(3, at: 100, x: 800, in: wide).frame.maxX, 816)
        XCTAssertEqual(place(3, at: 100, x: 20).frame.minX, 16)
        XCTAssertEqual(place(3, at: 100, x: 100).frame.minX, 40)
        XCTAssertEqual(place(3, at: 100, x: 300).frame.maxX, 359)
    }

    /// 平时四周留 12。横屏手机开着键盘，连一行带留白都放不下时缩小留白，不去压正在写的那一行。
    func testShrinksItsPaddingWhenTight() {
        XCTAssertEqual(place(1, at: 200).padding, 12)
        XCTAssertEqual(place(1, at: 200).frame.height, 68)
        let tight = place(8, at: 63, in: CGRect(x: 60, y: 0, width: 690, height: 150), chrome: 0)
        XCTAssertEqual(tight.padding, 6.5)
        XCTAssertEqual(tight.frame.height, 57)
    }
}
