// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class TabListLogicTests: XCTestCase {

    // MARK: 拖动重排

    func testMoveForwardAndBackward() {
        let ids = ["a", "b", "c", "d"]
        // a 拖到 d 之前
        XCTAssertEqual(TabListLogic.reordered(ids, moving: ["a"], before: "d"), ["b", "c", "a", "d"])
        // d 拖到 b 之前
        XCTAssertEqual(TabListLogic.reordered(ids, moving: ["d"], before: "b"), ["a", "d", "b", "c"])
        // 拖到最前
        XCTAssertEqual(TabListLogic.reordered(ids, moving: ["c"], before: "a"), ["c", "a", "b", "d"])
    }

    func testMoveToEndWhenTargetIsNilOrMissing() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(TabListLogic.reordered(ids, moving: ["a"], before: nil), ["b", "c", "a"])
        // 目标已经被关掉（不在列表里）时放到末尾
        XCTAssertEqual(TabListLogic.reordered(ids, moving: ["a"], before: "x"), ["b", "c", "a"])
    }

    func testDropOntoOwnPositionKeepsOrder() {
        let ids = ["a", "b", "c"]
        // b 放回 c 之前：顺序不变
        XCTAssertEqual(TabListLogic.reordered(ids, moving: ["b"], before: "c"), ids)
    }

    func testTargetInsideMovingGroupFallsBackToNextStayingItem() {
        let ids = ["a", "b", "c", "d"]
        // 目标 b 自己也在挪：插到 b 后面第一个不挪的 d 之前
        XCTAssertEqual(TabListLogic.reordered(ids, moving: ["b", "c"], before: "b"), ["a", "b", "c", "d"])
        // 目标后面全在挪：放到末尾
        XCTAssertEqual(TabListLogic.reordered(ids, moving: ["c", "d"], before: "c"), ["a", "b", "c", "d"])
        XCTAssertEqual(TabListLogic.reordered(ids, moving: ["a", "d"], before: "d"), ["b", "c", "a", "d"])
    }

    func testMultipleSourcesFollowSelectionOrder() {
        let ids = ["a", "b", "c", "d", "e"]
        // 先选 d 再选 a：按选中先后排在 b 之前
        XCTAssertEqual(TabListLogic.reordered(ids, moving: ["d", "a"], before: "b"), ["d", "a", "b", "c", "e"])
    }

    func testDuplicateAndUnknownSourcesAreIgnored() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(TabListLogic.reordered(ids, moving: ["c", "c", "zzz"], before: "a"), ["c", "a", "b"])
        // 全是不认识的条目：原样返回
        XCTAssertEqual(TabListLogic.reordered(ids, moving: ["zzz"], before: "a"), ids)
        XCTAssertEqual(TabListLogic.reordered(ids, moving: [], before: "a"), ids)
    }

    func testReorderKeepsEveryItemExactlyOnce() {
        let ids = Array(0..<12)
        for source in ids {
            for target in [nil] + ids.map(Optional.some) {
                let result = TabListLogic.reordered(ids, moving: [source], before: target)
                XCTAssertEqual(result.sorted(), ids, "source \(source) target \(String(describing: target))")
            }
        }
    }

    // MARK: 关掉标签页后的选中

    func testClosingAnotherTabKeepsSelection() {
        XCTAssertEqual(TabListLogic.selectionAfterClosing("a", in: ["a", "b", "c"], selected: "b", opener: nil), "b")
    }

    func testClosingSelectedTabPicksRightNeighborThenLeft() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(TabListLogic.selectionAfterClosing("b", in: ids, selected: "b", opener: nil), "c")
        XCTAssertEqual(TabListLogic.selectionAfterClosing("a", in: ids, selected: "a", opener: nil), "b")
        // 最右的被关：选左侧
        XCTAssertEqual(TabListLogic.selectionAfterClosing("c", in: ids, selected: "c", opener: nil), "b")
    }

    func testClosingSelectedTabReturnsToOpenerWhenStillOpen() {
        let ids = ["a", "b", "c", "d"]
        XCTAssertEqual(TabListLogic.selectionAfterClosing("d", in: ids, selected: "d", opener: "a"), "a")
        // 来源标签页已经关了：按位置选
        XCTAssertEqual(TabListLogic.selectionAfterClosing("b", in: ids, selected: "b", opener: "x"), "c")
        // 来源就是它自己（异常数据）：按位置选
        XCTAssertEqual(TabListLogic.selectionAfterClosing("b", in: ids, selected: "b", opener: "b"), "c")
    }

    func testClosingLastRemainingTabReturnsNil() {
        XCTAssertNil(TabListLogic.selectionAfterClosing("a", in: ["a"], selected: "a", opener: nil))
    }

    func testClosingUnknownTabKeepsSelection() {
        XCTAssertEqual(TabListLogic.selectionAfterClosing("x", in: ["a", "b"], selected: "a", opener: nil), "a")
    }

    // MARK: 挪到第几位

    func testPlacingPutsTheItemExactlyThere() {
        let ids = ["a", "b", "c", "d"]
        XCTAssertEqual(TabListLogic.placing("a", at: 2, in: ids), ["b", "c", "a", "d"])
        XCTAssertEqual(TabListLogic.placing("d", at: 1, in: ids), ["a", "d", "b", "c"])
        for index in ids.indices { XCTAssertEqual(TabListLogic.placing("b", at: index, in: ids).firstIndex(of: "b"), index) }
    }

    func testPlacingClampsAndIgnoresStrangers() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(TabListLogic.placing("a", at: 9, in: ids), ["b", "c", "a"])
        XCTAssertEqual(TabListLogic.placing("c", at: -1, in: ids), ["c", "a", "b"])
        XCTAssertEqual(TabListLogic.placing("b", at: 1, in: ids), ids)
        XCTAssertEqual(TabListLogic.placing("x", at: 0, in: ids), ids)
    }
}
