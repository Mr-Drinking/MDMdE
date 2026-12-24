// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest

/// 每条从同一刻算起，数字是过了几秒。
@available(macOS 13, iOS 16, *)
final class PreviewCrashLimitTests: XCTestCase {
    private let start = ContinuousClock.now
    private var limit = PreviewCrashLimit()

    private func draw(_ seconds: Double) { limit.pageDidDraw(at: start + .seconds(seconds)) }
    private func crash(_ seconds: Double) -> Bool { limit.pageDidCrash(at: start + .seconds(seconds)) }

    /// 图太多的文稿：每次都画得出来，过几秒解码图片时才崩。
    func testStopsWhenThePageKeepsCrashingSoonAfterDrawing() {
        draw(1)
        XCTAssertTrue(crash(4), "头一次自动重新载入")
        draw(6)
        XCTAssertFalse(limit.hasStopped)
        XCTAssertFalse(crash(9), "画好了又马上没了，不再自动载入")
        XCTAssertTrue(limit.hasStopped)
    }

    /// 没画出来就没了的，不管隔多久都算接连：图表很慢的文稿，一次就可能画上一分钟。
    func testStopsWhenThePageNeverDraws() {
        XCTAssertTrue(crash(60))
        XCTAssertFalse(crash(600))
    }

    /// 撑过来了就从头数，以后偶尔没了一次照常自动载入。
    func testReloadsAgainAfterAPageThatHeldUp() {
        for round in 0..<5 {
            draw(Double(round) * 100)
            XCTAssertTrue(crash(Double(round) * 100 + 30), "第\(round + 1)次")
        }
        draw(500)
        XCTAssertFalse(crash(529.9), "差一点没撑到")
    }

    /// 并排打字，每停一次笔重画一遍：从头一次画好算起，不能总是「刚画好」。
    func testRedrawingWhileTypingDoesNotPutOffTheClock() {
        draw(0)
        XCTAssertTrue(crash(1))
        for second in 2...60 { draw(Double(second)) }
        XCTAssertTrue(crash(60.5))
        draw(62)
        XCTAssertFalse(crash(63), "重新载入以后重新计时，不接着上一次的算")
    }

    func testStartsOver() {
        XCTAssertTrue(crash(1))
        limit.startOver()
        XCTAssertTrue(crash(2))
        XCTAssertFalse(crash(3))
        limit.startOver()
        XCTAssertFalse(limit.hasStopped)
        XCTAssertTrue(crash(4), "停下以后，用户点了重新载入")
    }

    /// 停下以后改「远程图片和媒体」也会重新载入：画出来了就不算停着，但还要撑过 30 秒，才又肯自动载入。
    func testReloadingForAnotherReasonAfterStopping() {
        XCTAssertTrue(crash(1))
        XCTAssertFalse(crash(2))
        draw(10)
        XCTAssertFalse(limit.hasStopped)
        XCTAssertFalse(crash(12))
        draw(20)
        XCTAssertTrue(crash(51))
    }
}
