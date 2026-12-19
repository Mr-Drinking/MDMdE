// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

@MainActor
final class SessionEnvironmentTests: XCTestCase {
    private let url = URL(fileURLWithPath: "/local/café.md")

    func testWriteFailuresAndInterruptedReplacement() async throws {
        let files = MemoryFileSystem()
        files.install("上一版", at: url)
        let before = try await files.info(at: url)
        for fault in [MemoryFileSystem.Failure.noSpace, .permissionDenied, .interrupted] {
            files.writeFailure = fault
            do {
                try await files.replace(Data("新版本".utf8), at: url)
                XCTFail("写入应失败")
            } catch { XCTAssertEqual(error as? MemoryFileSystem.Failure, fault) }
            let unchanged = try await files.info(at: url)
            XCTAssertEqual(unchanged, before)
            XCTAssertEqual(files.text(at: url), "上一版")
        }
        XCTAssertEqual(files.interruptedBytes, Data("新版本".utf8).prefix(4))
        files.writeFailure = nil
        let barrier = files.suspendCoordination()
        let task = try await barrier.start { try await files.replace(Data("新版本".utf8), at: self.url) }
        XCTAssertEqual(files.text(at: url), "上一版")
        barrier.release()
        try await task.value
        let after = try await files.info(at: url)
        XCTAssertNotEqual(after.fingerprint, before.fingerprint)
        XCTAssertEqual(files.text(at: url), "新版本")
    }

    func testMoveAndNames() async throws {
        let files = MemoryFileSystem(caseSensitive: false)
        files.install("内容", at: url)
        let alias = URL(fileURLWithPath: "/local/CAFE\u{301}.md")
        let first = try await files.info(at: url)
        let second = try await files.info(at: alias)
        XCTAssertEqual(first, second)
        let target = URL(fileURLWithPath: "/local/new.md")
        files.moveFailure = .permissionDenied
        do {
            try await files.move(from: alias, to: target)
            XCTFail("改名应失败")
        } catch { XCTAssertEqual(error as? MemoryFileSystem.Failure, .permissionDenied) }
        XCTAssertEqual(files.text(at: url), "内容")
        XCTAssertNil(files.text(at: target))
        files.moveFailure = nil
        try await files.move(from: alias, to: target)
        XCTAssertNil(files.text(at: url))
        XCTAssertEqual(files.text(at: target), "内容")
        let sensitive = MemoryFileSystem()
        sensitive.install("甲", at: url)
        sensitive.install("乙", at: alias)
        XCTAssertEqual(sensitive.text(at: url), "甲")
        XCTAssertEqual(sensitive.text(at: alias), "乙")
        XCTAssertEqual(sensitive.text(at: URL(fileURLWithPath: "/local/cafe\u{301}.md")), "甲")
    }

    func testUnavailableAndPlaceholder() async throws {
        let files = MemoryFileSystem()
        let cloud = URL(fileURLWithPath: "/cloud/文稿.md")
        files.install("本地", at: url)
        files.install("还在云端", at: cloud, placeholder: true)
        let info = try await files.info(at: cloud)
        XCTAssertTrue(info.isPlaceholder)
        XCTAssertNil(info.fingerprint)
        for fault in [MemoryFileSystem.Failure.notDownloaded, .cloudUnavailable, .permissionDenied] {
            files.cloudAvailable = fault != .cloudUnavailable
            files.readFailure = fault == .permissionDenied ? fault : nil
            do {
                _ = try await files.read(at: cloud)
                XCTFail("不可用或未下载不能当作空文件")
            } catch { XCTAssertEqual(error as? MemoryFileSystem.Failure, fault) }
        }
        files.readFailure = nil
        files.cloudAvailable = false
        do {
            _ = try await files.info(at: cloud)
            XCTFail("云端不可用")
        } catch { XCTAssertEqual(error as? MemoryFileSystem.Failure, .cloudUnavailable) }
        XCTAssertEqual(files.text(at: url), "本地")
    }

    func testEventDeliveryAndClock() async throws {
        let clock = ManualSessionClock()
        let start = clock.now
        let files = MemoryFileSystem(clock: clock)
        var events: [Int] = []
        files.install("开始", at: url)
        files.deliveryDelays = [[30], [10, 10], []]
        for i in 1...3 {
            files.enqueueEvent { events.append(i) }
        }
        let cancelled = clock.schedule(afterMilliseconds: 5) { events.append(0) }
        cancelled.cancel()
        _ = clock.schedule(afterMilliseconds: 10) {
            events.append(4)
            _ = clock.schedule(afterMilliseconds: 2) { events.append(5) }
        }
        await clock.advance(by: 9)
        XCTAssertTrue(events.isEmpty)
        await clock.advance(by: 21)
        XCTAssertEqual(events, [2, 2, 4, 5, 1])
        XCTAssertEqual(clock.now.timeIntervalSince(start), 0.03, accuracy: 0.00001)
    }

    func testReplayReportsSeedAndEveryStep() {
        let replay = SequenceRun(seed: 123, verbose: false)
        replay.record("甲")
        replay.record("乙")
        let message = replay.failure("错误")
        XCTAssertTrue(message.contains("123"))
        XCTAssertTrue(message.contains("0: 甲\n1: 乙"))
        XCTAssertEqual(SequenceRun.seeds("SESSION", environment: ["MDMDE_SESSION_SEED": "123"]), 123...123)
        XCTAssertEqual(SequenceRun.seeds("SESSION", environment: [:]), 1...1000)
    }
}

extension SessionEnvironmentTests {
    func testSkippedCoordinationFailsWithoutWaitingForever() async {
        let barrier = MemoryFileSystem().suspendCoordination()
        do {
            _ = try await barrier.start { false }
            XCTFail("没有进协调区的操作不能当成已挂起")
        } catch {
            XCTAssertTrue(error is CoordinationBarrier.NotReached)
        }
    }
}
