// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

#if canImport(Darwin)
import Foundation
import XCTest
@testable import MarkdownCore

/// 一笔文件操作停不停得下来。系统什么时候给访问由假协调器定。
@available(macOS 15, iOS 18, *)
@MainActor
final class FileOperationTests: XCTestCase {
    private nonisolated static let writing = FileCoordination.Access.writing(URL(filePath: "/tmp/不会真的写"))
    private nonisolated static let reading = FileCoordination.Access.reading(URL(filePath: "/tmp/不会真的读"))

    /// 一步：等到访问以后改一次。
    private nonisolated static func change(
        _ script: Script, _ access: FileCoordination.Access = writing, cancellable: Bool = true,
        _ body: @escaping @Sendable () throws -> Void
    ) async throws {
        try await FileCoordination.coordinate([access], with: script.coordinator(), cancellable: cancellable) { _ in try body() }
    }

    /// 等的时候停下来：马上返回，这一步和后面的都不做，系统晚给的访问也不用。
    func testStoppingWhileWaitingChangesNothingFromThenOn() async {
        let first = Script(.hold), ran = Counter()
        var errors: [any Error] = []
        let operation = FileOperation()
        let task = operation.start {
            // 不看结果接着往下做的，也过不去
            for script in [first, Script(.grant)] {
                do { try await Self.change(script) { ran.add() } } catch { errors.append(error) }
            }
            do { try await FileCoordination.offPoolUnlessCancelled { _ = ran.add() } } catch { errors.append(error) }
        }
        await first.waitUntilRegistered()
        XCTAssertTrue(operation.canCancel)
        XCTAssertTrue(operation.cancel())
        XCTAssertFalse(operation.canCancel)
        await task.value
        first.release()
        await first.settle()
        XCTAssertEqual(ran.value, 0)
        XCTAssertEqual(errors.count, 3)
        XCTAssertTrue(errors.allSatisfy { $0 is CancellationError }, "\(errors)")
        XCTAssertFalse(operation.cancel(), "停过一次了")
    }

    /// 另起一个任务做的那一步收不到取消，轮到它的时候照样不做。
    func testStepInItsOwnTaskIsStoppedWhenItsTurnComes() async {
        let script = Script(.hold), ran = Counter()
        var failure: (any Error)?
        let operation = FileOperation()
        let task = operation.start {
            do { try await Task { try await Self.change(script) { ran.add() } }.value } catch { failure = error }
        }
        await script.waitUntilRegistered()
        XCTAssertTrue(operation.cancel())
        script.release()
        await task.value
        XCTAssertEqual(ran.value, 0)
        XCTAssertTrue(failure is CancellationError)
    }

    /// 正在改的停不下来，改完一步也不再停；轮到下一项，又停得下来，做完的留着。
    func testOnlyStopsBetweenItems() async {
        let changing = Gate(), started = Gate(), next = Script(.hold), ran = Counter()
        var couldStopAfterChanging: Bool?
        let operation = FileOperation()
        let task = operation.start {
            FileOperation.current?.beginItem()
            try? await Self.change(Script(.grant)) {
                started.open()
                changing.wait()
                ran.add()
            }
            couldStopAfterChanging = operation.canCancel
            FileOperation.current?.beginItem()
            try? await Self.change(next) { ran.add() }
        }
        await started.opened()
        XCTAssertFalse(operation.canCancel)
        XCTAssertFalse(operation.cancel(), "正在改")
        changing.open()
        await next.waitUntilRegistered()
        XCTAssertEqual(couldStopAfterChanging, false, "这一项改过了")
        XCTAssertTrue(operation.canCancel)
        XCTAssertTrue(operation.cancel())
        await task.value
        next.release()
        await next.settle()
        XCTAssertEqual(ran.value, 1)
    }

    /// 没改成的一步不算改过；系统不给访问的也一样。
    func testFailedStepCanStillBeStopped() async {
        let operation = FileOperation(), waiting = Script(.hold)
        let task = operation.start {
            try? await Self.change(Script(.grant)) { throw CocoaError(.fileWriteFileExists) }
            try? await Self.change(Script(.fail(CocoaError(.fileReadUnknown)))) {}
            try? await Self.change(waiting) {}
        }
        await waiting.waitUntilRegistered()
        XCTAssertTrue(operation.cancel())
        await task.value
    }

    /// 只读的不算改；标着不能半途停的（存盘、写副本）不归它管，停住以后照样做完。
    func testReadingAndUninterruptibleStepsAreLeftAlone() async {
        let operation = FileOperation(), saving = Script(.hold), saved = Counter()
        let task = operation.start {
            try? await Self.change(Script(.grant), Self.reading) {}
            try? await Self.change(Script(.grant), cancellable: false) {}
            XCTAssertTrue(operation.canCancel)
            try? await Self.change(saving, cancellable: false) { saved.add() }
        }
        await saving.waitUntilRegistered()
        XCTAssertTrue(operation.cancel())
        saving.release()
        await task.value
        XCTAssertEqual(saved.value, 1)
    }

    /// 停在列目录这类停不下来的等待上：占着的当场放开，不用等它回来；它回来以后也不改磁盘。
    func testStoppingReleasesAtOnceWhenTheWaitCannotBeInterrupted() async {
        let listing = Gate(), entered = Gate(), ran = Counter(), released = Counter()
        let operation = FileOperation()
        let task = operation.start {
            FileOperation.current?.whenCancelled { released.add() }
            await FileCoordination.offPool {
                entered.open()
                listing.wait()
            }
            // 停住以后才来登记的，当场就放
            FileOperation.current?.whenCancelled { released.add() }
            try? await Self.change(Script(.grant)) { ran.add() }
        }
        await entered.opened()
        XCTAssertTrue(operation.cancel())
        XCTAssertEqual(released.value, 1, "没有当场放开")
        listing.open()
        await task.value
        XCTAssertEqual(released.value, 2)
        XCTAssertEqual(ran.value, 0)
    }

    /// 操作里另起、留在后面的任务，在它结束以后照常写，不受它停没停住影响。
    func testTasksLeftBehindAreNotStopped() async throws {
        let operation = FileOperation(), waiting = Script(.hold), over = Gate(), ran = Counter()
        var left: Task<Void, any Error>?
        let task = operation.start {
            left = Task {
                await over.opened()
                try await Self.change(Script(.grant)) { ran.add() }
            }
            try? await Self.change(waiting) {}
        }
        await waiting.waitUntilRegistered()
        XCTAssertTrue(operation.cancel())
        await task.value
        over.open()
        try await left?.value
        XCTAssertEqual(ran.value, 1)
        XCTAssertNil(FileOperation.current)
    }

    /// 操作要求的扫描不算在它里面：它停住了、自己还没回来，扫描照样换上，换上时另起的事（关掉移走的文稿等）照常做得成。
    func testScanOutlivesTheOperationThatAskedForIt() async throws {
        let scanning = Gate(), listing = Gate(), entered = Gate(), ran = Counter()
        let applied = expectation(description: "扫描换上了")
        var followUp: Task<Void, any Error>?
        let scans = ScanScheduler<String, Int, Int>(
            basis: { _ in 0 },
            scan: { _, _ in
                await scanning.opened()
                return 0
            },
            apply: { _, _ in
                followUp = Task { try await Self.change(Script(.grant)) { ran.add() } }
                applied.fulfill()
            }
        )
        let operation = FileOperation()
        let task = operation.start {
            scans.request("本机")
            await FileCoordination.offPool {
                entered.open()
                listing.wait()
            }
        }
        await entered.opened()
        XCTAssertTrue(operation.cancel())
        scanning.open()
        await fulfillment(of: [applied], timeout: 10)
        try await followUp?.value
        XCTAssertEqual(ran.value, 1)
        listing.open()
        await task.value
    }

    /// 几项连着做，访问随机地来，随机地停。停住了的，从那一刻起一项都不多做；停不住的照常做完；做完几项就是几项。
    func testRandomStops() async {
        for seed in SequenceRun.seeds("FILE_OPERATION") {
            var random = SeededGenerator(seed: seed)
            let run = SequenceRun(seed: seed, verbose: SequenceRun.seeds("FILE_OPERATION").count == 1)
            let scripts = (0..<Int.random(in: 1...4, using: &random)).map { _ in Script(.hold) }
            let ran = Counter(), operation = FileOperation()
            var done = 0
            let task = operation.start {
                for script in scripts {
                    FileOperation.current?.beginItem()
                    do {
                        try await Self.change(script) { ran.add() }
                        done += 1
                    } catch { return }
                }
            }
            var whenStopped: Int?
            for script in scripts.shuffled(using: &random) {
                for _ in 0..<Int.random(in: 0..<4, using: &random) { await Task.yield() }
                if Int.random(in: 0..<3, using: &random) == 0, whenStopped == nil {
                    let stopped = operation.cancel()
                    run.record("停：\(stopped)")
                    if stopped { whenStopped = ran.value }
                }
                run.record("给一次访问")
                script.release()
            }
            await task.value
            for script in scripts { await script.settle() }
            if let whenStopped {
                XCTAssertEqual(ran.value, whenStopped, run.failure("停住以后又做了"))
            } else {
                XCTAssertEqual(ran.value, scripts.count, run.failure("没停住，却没做完"))
            }
            XCTAssertEqual(done, ran.value, run.failure("做了的没照实说"))
            if (testRun?.totalFailureCount ?? 0) > 0 { return }
        }
    }
}
#endif
