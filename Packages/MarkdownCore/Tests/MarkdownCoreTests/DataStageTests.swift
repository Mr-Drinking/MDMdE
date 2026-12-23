// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 一份数据齐不齐（重构 R9）。只有「齐了」和「没有这一份」能把查不到的当成没有了。
@available(macOS 15, *)
final class DataStageTests: XCTestCase {
    private func iCloud(
        frozen: Bool = false, connecting: Bool = false, off: Bool = false, available: Bool = true, indexed: Bool = true, listed: Bool = true
    ) -> DataStage {
        .iCloud(isFrozen: frozen, isConnecting: connecting, isTurnedOff: off, isAvailable: available, isIndexed: indexed, isFullyListed: listed)
    }

    func testICloudStages() {
        XCTAssertEqual(iCloud(), .complete)
        XCTAssertEqual(iCloud(connecting: true, available: false, indexed: false), .waiting, "冷启动还没接上")
        XCTAssertEqual(iCloud(indexed: false), .waiting, "接上了，第一次扫描还没回来")
        XCTAssertEqual(iCloud(connecting: true), .waiting, "刚收到新状态，还没换上：索引是上一次的")
        XCTAssertEqual(iCloud(connecting: true, off: true, available: false), .waiting, "正在打开开关")
        XCTAssertEqual(iCloud(off: true, available: false), .absent)
        XCTAssertEqual(iCloud(available: false), .unavailable)
        XCTAssertEqual(iCloud(listed: false), .incomplete)
        XCTAssertEqual(iCloud(frozen: true), .unavailable, "恢复了、还没重新载入")
        XCTAssertEqual(iCloud(frozen: true, connecting: true, available: false), .unavailable, "冻结中重新探测")
    }

    /// 不管别的事实怎样：冻结着、在连接、索引没跟上、有列不出的，都不能把查不到的当成没有了。
    func testNothingUncertainIsConclusive() {
        for bits in 0..<64 {
            let flags = (0..<6).map { bits >> $0 & 1 == 1 }
            let stage = iCloud(frozen: flags[0], connecting: flags[1], off: flags[2], available: flags[3], indexed: flags[4], listed: flags[5])
            if flags[0] || flags[1] { XCTAssertFalse(stage.isConclusive, "\(flags)") }
            if !flags[2], !flags[3] || !flags[4] || !flags[5] { XCTAssertFalse(stage.isConclusive, "\(flags)") }
        }
    }

    func testFolderStages() {
        XCTAssertEqual(DataStage.folder(isScanned: false, isReachable: false, isFullyListed: true), .waiting)
        XCTAssertEqual(DataStage.folder(isScanned: true, isReachable: false, isFullyListed: true), .unavailable)
        XCTAssertEqual(DataStage.folder(isScanned: true, isReachable: true, isFullyListed: false), .incomplete)
        XCTAssertEqual(DataStage.folder(isScanned: true, isReachable: true, isFullyListed: true), .complete)
        XCTAssertEqual([DataStage.waiting, .incomplete, .unavailable, .absent, .complete].filter(\.isConclusive), [.absent, .complete])
    }

    /// 等一个不回来的任务：到时限就返回，不等它，也不取消它；赶得上的拿到结果。
    @MainActor
    func testTaskTimeLimit() async {
        let (stream, continuation) = AsyncStream<Int>.makeStream()
        let stuck = Task { for await value in stream { return value }; return -1 }
        let start = ContinuousClock.now
        let early = await stuck.value(atMost: .milliseconds(50))
        XCTAssertNil(early)
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
        XCTAssertFalse(stuck.isCancelled)
        continuation.yield(7)
        let late = await stuck.value(atMost: .seconds(30))
        XCTAssertEqual(late, 7)
    }
}
