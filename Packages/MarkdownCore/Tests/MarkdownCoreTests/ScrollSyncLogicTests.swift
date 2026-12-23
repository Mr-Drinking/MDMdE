// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class ScrollSyncLogicTests: XCTestCase {

    func testEditorLeadsAtStart() {
        var sync = ScrollSyncLogic()
        XCTAssertEqual(sync.leader, .editor)
        XCTAssertEqual(sync.topLineDidChange(3.5, on: .editor), 3.5)
        // 预览这时是被带着滚的，它报的位置是回声，不回传
        XCTAssertNil(sync.topLineDidChange(3.4, on: .preview))
    }

    func testDraggingThePreviewMakesItLead() {
        var sync = ScrollSyncLogic()
        _ = sync.topLineDidChange(10, on: .editor)
        sync.userDidInteract(with: .preview)
        XCTAssertEqual(sync.leader, .preview)
        XCTAssertEqual(sync.topLineDidChange(12.25, on: .preview), 12.25)
        // 编辑区被带着滚时报的位置不回传
        XCTAssertNil(sync.topLineDidChange(12.2, on: .editor))
        // 再去拖编辑区，又换回编辑区领头
        sync.userDidInteract(with: .editor)
        XCTAssertEqual(sync.topLineDidChange(13, on: .editor), 13)
        XCTAssertNil(sync.topLineDidChange(13, on: .preview))
    }

    /// 两个方向是同一套规则：同样的操作顺序，把两边对调，结果也对调。
    func testBothDirectionsFollowTheSameRules() {
        let steps: [(ScrollSyncLogic.Side, Double?)] = [
            (.editor, 1), (.preview, 1.1), (.editor, 1.0005), (.editor, 2),
            (.preview, nil), (.preview, 5), (.editor, 4.9), (.preview, 5.0001),
            (.editor, nil), (.editor, 7), (.preview, 6.5),
        ]
        func run(startingWith leader: ScrollSyncLogic.Side, swapped: Bool) -> [Double?] {
            var sync = ScrollSyncLogic(leader: leader)
            var output: [Double?] = []
            for (side, line) in steps {
                let actual: ScrollSyncLogic.Side = swapped ? (side == .editor ? .preview : .editor) : side
                if let line {
                    output.append(sync.topLineDidChange(line, on: actual))
                } else {
                    sync.userDidInteract(with: actual)
                }
            }
            return output
        }
        let normal = run(startingWith: .editor, swapped: false)
        let mirrored = run(startingWith: .preview, swapped: true)
        XCTAssertEqual(normal, mirrored)
        XCTAssertEqual(normal, [1, nil, nil, 2, 5, nil, nil, 7, nil])
    }

    func testTinyChangesAreNotSentTwice() {
        var sync = ScrollSyncLogic(minimumDelta: 0.01)
        XCTAssertEqual(sync.topLineDidChange(4, on: .editor), 4)
        XCTAssertNil(sync.topLineDidChange(4.005, on: .editor))
        XCTAssertEqual(sync.topLineDidChange(4.02, on: .editor), 4.02)
    }

    func testSwitchingLeaderForgetsTheLastSentLine() {
        var sync = ScrollSyncLogic(minimumDelta: 0.5)
        XCTAssertEqual(sync.topLineDidChange(8, on: .editor), 8)
        sync.userDidInteract(with: .preview)
        // 换方向后第一次报的位置照发，哪怕和刚才编辑区发出的差不多
        XCTAssertEqual(sync.topLineDidChange(8.1, on: .preview), 8.1)
    }

    func testInteractingWithTheLeaderKeepsTheDedupState() {
        var sync = ScrollSyncLogic(minimumDelta: 0.5)
        XCTAssertEqual(sync.topLineDidChange(8, on: .editor), 8)
        // 一边打字一边滚：领头的还是编辑区，门槛照旧
        sync.userDidInteract(with: .editor)
        XCTAssertNil(sync.topLineDidChange(8.1, on: .editor))
    }

    func testRejectsInvalidLinesAndClampsAtTop() {
        var sync = ScrollSyncLogic()
        XCTAssertNil(sync.topLineDidChange(.nan, on: .editor))
        XCTAssertNil(sync.topLineDidChange(.infinity, on: .editor))
        // 往上拉过头（回弹）时报出负数，按第 0 行算
        XCTAssertEqual(sync.topLineDidChange(-0.6, on: .editor), 0)
    }
}
