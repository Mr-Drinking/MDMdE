// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Synchronization
import XCTest
@testable import MarkdownCore

/// 先后、让位、够数就停，在 `TextSearchTests` 里借着搜索测。这里测只有别处才用的。
@available(macOS 15, *)
final class DocumentSweepTests: XCTestCase {
    /// 有一篇一直读不到：到时限就结束，已经找到的都交出来，那一篇不再等。
    func testTimeLimitKeepsWhatWasFound() async {
        let cancelled = Mutex(false)
        let start = ContinuousClock.now
        var last: [String] = []
        let results = DocumentSweep.results(
            in: ["卡住", "甲", "乙"].map { .init(path: $0, text: $0 == "甲" ? "开着的" : nil) }, within: .milliseconds(300),
            reading: { path in
                guard path == "卡住" else { return "盘上的" }
                while !Task.isCancelled { try? await Task.sleep(for: .seconds(30)) }
                cancelled.withLock { $0 = true }
                return nil
            },
            looking: { path, text in [path + (text ?? "读不出")] }
        )
        for await found in results { last = found }
        XCTAssertEqual(Set(last), ["甲开着的", "乙盘上的"])
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
        for _ in 0..<200 where !cancelled.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(cancelled.withLock { $0 }, "不等了，就别让它还在读")
    }

    /// 取消也停不下来的（盘读到一半没反应，一篇怪文稿算不完），到时限照样不等它。
    func testTimeLimitDoesNotWaitForWorkThatCannotStop() async {
        let stuck = DispatchSemaphore(value: 0)
        let start = ContinuousClock.now
        var last: [String] = []
        let results = DocumentSweep.results(
            in: ["停不下", "甲"].map { .init(path: $0, text: nil) }, within: .milliseconds(300), reading: { $0 },
            looking: { path, _ in
                // 占着自己的线程等，不占协作线程池
                if path == "停不下" { await withCheckedContinuation { done in Thread.detachNewThread { _ = stuck.wait(timeout: .now() + 20); done.resume() } } }
                return [path]
            }
        )
        for await found in results { last = found }
        XCTAssertEqual(last, ["甲"])
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
        stuck.signal()
    }

    /// 读不出的也问一声，好让人知道有几篇没看成。
    func testUnreadableDocumentsAreReported() async {
        var last: [String] = []
        for await found in DocumentSweep.results(in: [.init(path: "坏", text: nil)], reading: { _ in nil }, looking: { path, text in
            text == nil ? ["\(path)没看成"] : []
        }) { last = found }
        XCTAssertEqual(last, ["坏没看成"])
    }
}
