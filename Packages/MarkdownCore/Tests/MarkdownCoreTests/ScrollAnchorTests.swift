// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 滚动锚定：手指走多少，正文就走多少。预期都从画面推：看着的那一段在屏幕上的高度，前后只差手指走的那一步。
final class ScrollAnchorTests: XCTestCase {
    private typealias Paragraph = ScrollAnchor.Paragraph
    private let visible = 58.0..<440.0, limits = -58.0...90_000.0

    /// 从 `first` 起一段挨一段排下来。
    private func laidOut(from first: Int, at minY: Double, heights: [(length: Int, height: Double)]) -> [Paragraph] {
        var start = first, y = minY
        return heights.map { length, height in
            defer { start += length; y += height }
            return Paragraph(start: start, minY: y, height: height)
        }
    }

    /// 八段一样长、一样高的。
    private func page(at minY: Double) -> [Paragraph] { laidOut(from: 0, at: minY, heights: Array(repeating: (10, 100), count: 8)) }

    /// 模拟器里记下的一次：往上 60 点，上面露出来的一段比估的高 104 点，下面的都被推下去 104。补 104，看着的还在原来的高度。
    func testParagraphAboveTurnsOutTaller() {
        var anchor = ScrollAnchor()
        XCTAssertNil(anchor.didDraw(laidOut(from: 77_442, at: 58_149, heights: [(1, 26), (221, 234), (1, 26)]), contentHeight: 90_000, scrollY: 58_165, visible: visible, limits: limits))
        let taller = laidOut(from: 77_251, at: 58_045, heights: [(191, 208), (1, 26), (221, 234), (1, 26)])
        XCTAssertEqual(anchor.didDraw(taller, contentHeight: 90_000, scrollY: 58_105, visible: visible, limits: limits), 58_209)
        XCTAssertNil(anchor.didDraw(taller, contentHeight: 90_000, scrollY: 58_209, visible: visible, limits: limits), "补一次就稳了")
    }

    func testFingerAloneNeedsNothing() {
        var anchor = ScrollAnchor()
        for y in stride(from: 700.0, through: -58, by: -30) { XCTAssertNil(anchor.didDraw(page(at: 0), contentHeight: 90_000, scrollY: y, visible: visible, limits: limits)) }
    }

    /// 一下跳到远处，停在那儿，不回来。停下来以后照常守着。
    func testJumpingFarStaysThere() {
        var anchor = ScrollAnchor()
        XCTAssertNil(anchor.didDraw(page(at: 12), contentHeight: 90_000, scrollY: -58, visible: visible, limits: limits))
        func there(at minY: Double) -> [Paragraph] { laidOut(from: 9000, at: minY, heights: Array(repeating: (10, 100), count: 8)) }
        XCTAssertNil(anchor.didDraw(there(at: 1494), contentHeight: 90_000, scrollY: 1500, visible: visible, limits: limits))
        XCTAssertEqual(anchor.didDraw(there(at: 1520), contentHeight: 90_000, scrollY: 1500, visible: visible, limits: limits), 1526)
    }

    /// 改了字，和上一轮的对不上号，不比了。程序在滚只记不补，滚完手指一动还接得上。
    func testForgettingAndRemembering() {
        var anchor = ScrollAnchor()
        anchor.remember(page(at: 0), contentHeight: 90_000)
        XCTAssertEqual(anchor.didDraw(page(at: 50), contentHeight: 90_000, scrollY: 0, visible: visible, limits: limits), 50)
        anchor.forget()
        XCTAssertNil(anchor.didDraw(page(at: 0), contentHeight: 90_000, scrollY: 0, visible: visible, limits: limits))
        XCTAssertEqual(anchor.didDraw(page(at: 50), contentHeight: 90_000, scrollY: 0, visible: visible, limits: limits), 50)
    }

    /// 模拟器里记下的一次按回车：两轮之间，文本视图自己把坐标、总高、滚动位置一起挪了 143，看着的没动。再补就补重了。
    func testLeavesItAloneWhenTheTextViewAlreadyCorrected() {
        var anchor = ScrollAnchor()
        func text(at minY: Double) -> [Paragraph] { laidOut(from: 34_916, at: minY, heights: [(240, 260), (1, 26), (22, 26)]) }
        XCTAssertNil(anchor.didDraw(text(at: 26_390), contentHeight: 78_584, scrollY: 26_434, visible: visible, limits: limits))
        XCTAssertNil(anchor.didDraw(text(at: 26_533), contentHeight: 78_727, scrollY: 26_577, visible: visible, limits: limits))
        // 接着往上滚又挪了，照常补
        XCTAssertEqual(anchor.didDraw(text(at: 26_563), contentHeight: 78_727, scrollY: 26_547, visible: visible, limits: limits), 26_577)
    }

    /// 看着的那一段这一轮没画出来，就看下面一段。
    func testFallsBackToTheNextParagraph() {
        var anchor = ScrollAnchor()
        anchor.remember(page(at: 0), contentHeight: 90_000)
        XCTAssertEqual(anchor.didDraw(Array(page(at: 30).dropFirst(3)), contentHeight: 90_000, scrollY: 0, visible: visible, limits: limits), 30)
        XCTAssertNil(anchor.didDraw(laidOut(from: 5000, at: 0, heights: [(10, 100)]), contentHeight: 90_000, scrollY: 30, visible: visible, limits: limits))
    }

    /// 橡皮筋拉过了头不碰；离边上不够补的，补到边上为止。
    func testStopsAtTheEdges() {
        func target(scrollY: Double, movedBy: Double) -> Double? {
            var anchor = ScrollAnchor()
            anchor.remember(page(at: 0), contentHeight: 90_000)
            return anchor.didDraw(page(at: movedBy), contentHeight: 90_000, scrollY: scrollY, visible: visible, limits: -58...300)
        }
        XCTAssertNil(target(scrollY: -90, movedBy: 40))
        XCTAssertNil(target(scrollY: 330, movedBy: -40))
        XCTAssertEqual(target(scrollY: -30, movedBy: -40), -58)
        XCTAssertEqual(target(scrollY: 280, movedBy: 40), 300)
        XCTAssertNil(target(scrollY: -58, movedBy: -40))
        XCTAssertEqual(target(scrollY: 100, movedBy: 40), 140)
    }

    /// 和文本视图来回改，永远停不稳：每补一次，它隔一轮又挪开。一轮运行循环里补几次就放手，不把界面卡死；下一轮照常能用。
    func testEndlessRelayoutGivesUp() {
        for quietPasses in 0...2 {
            var anchor = ScrollAnchor(), scrollY = 300.0, corrections = 0
            anchor.remember(page(at: 0), contentHeight: 90_000)
            for pass in 1...1000 {
                let minY = pass % (2 * (quietPasses + 1)) <= quietPasses ? 0.0 : 70
                if let target = anchor.didDraw(page(at: minY), contentHeight: 90_000, scrollY: scrollY, visible: visible, limits: limits) {
                    corrections += 1
                    scrollY = target
                }
            }
            XCTAssertEqual(corrections, ScrollAnchor.maxCorrections, "中间隔\(quietPasses)轮")
            anchor.turnDidEnd()
            anchor.remember(page(at: 0), contentHeight: 90_000)
            XCTAssertEqual(anchor.didDraw(page(at: 70), contentHeight: 90_000, scrollY: 300, visible: visible, limits: limits), 370)
        }
    }

    /// 假的文本视图：每一步排几轮，每轮把全部坐标随机挪一截。不管里面怎么折腾，一步下来，正文在屏幕上正好走了手指走的那么多。
    func testTextFollowsTheFingerWhateverTheLayoutDoes() {
        for seed in 1...300 as ClosedRange<UInt64> {
            var random = SeededGenerator(seed: seed), anchor = ScrollAnchor()
            let heights = (0..<400).map { _ in Double(Int.random(in: 1...12, using: &random)) * 26 }
            let tops = heights.reduce(into: [0.0]) { $0.append($0.last! + $1) }
            var shift = 0.0, scrollY = tops[250]
            /// 盖住这一屏，前后多画几段。
            func layOut() {
                let first = (tops.firstIndex { $0 + shift > scrollY } ?? 1) - 1, from = max(0, first - Int.random(in: 0...3, using: &random))
                let drawn = (from..<from + 30).map { Paragraph(start: $0 * 100, minY: tops[$0] + shift, height: heights[$0]) }
                if let target = anchor.didDraw(drawn, contentHeight: 90_000, scrollY: scrollY, visible: visible, limits: -1e6...1e6) {
                    scrollY = target
                    layOut()
                }
            }
            layOut()
            for step in 0..<60 {
                let distance = Double(Int.random(in: -90...90, using: &random)), before = shift - scrollY
                scrollY += distance
                for _ in 0..<Int.random(in: 1...4, using: &random) {
                    shift += Double(Int.random(in: -8...8, using: &random)) * 13
                    layOut()
                }
                XCTAssertEqual(shift - scrollY, before - distance, accuracy: 0.5, "种子\(seed)，第\(step)步")
                anchor.turnDidEnd()
            }
        }
    }
}
