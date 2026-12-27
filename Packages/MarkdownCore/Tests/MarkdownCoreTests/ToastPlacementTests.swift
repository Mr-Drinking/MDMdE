// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest

final class ToastPlacementTests: XCTestCase {
    /// 平时紧贴顶栏：展开、收成小胶囊、没有顶栏，都只隔一点。
    func testSitsRightBelowTheBar() {
        for bar in [0.0, 44, 56, 92] {
            XCTAssertEqual(ToastPlacement.top(below: bar, cards: nil, visibleBottom: 600), bar + 6)
        }
    }

    /// 有横幅、提示卡片时排在它们下面。顶栏收起来，它们不跟着上去，轻提示也不能上去。
    func testSitsBelowTheCards() {
        for bar in [44.0, 56] {
            XCTAssertEqual(ToastPlacement.top(below: bar, cards: 190, visibleBottom: 600), 196)
        }
    }

    /// 卡片下面放不下了：紧贴顶栏，总归看得见。放得下的那一刻起又排回去。
    func testStaysVisibleWhenThereIsNoRoomBelowTheCards() {
        XCTAssertEqual(ToastPlacement.top(below: 58, cards: 320, visibleBottom: 354), 64)
        XCTAssertEqual(ToastPlacement.top(below: 58, cards: 284, visibleBottom: 354), 290)
        XCTAssertEqual(ToastPlacement.top(below: 58, cards: 285, visibleBottom: 354), 64)
        // 竖屏叠着两张，文件面板拉到一半，只剩上半屏
        XCTAssertEqual(ToastPlacement.top(below: 56, cards: 320, visibleBottom: 315), 62)
    }
}
