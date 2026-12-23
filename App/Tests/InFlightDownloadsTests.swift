// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 修复重构计划 3E-3：同一路径的并发下载去重（`InFlightDownloads`）自己的约定。
// 它和 `WorkspaceStore` 之间只靠 `Observer` 的几个通知连着，这里钉的是通知的先后和「被顶掉的不报」；
// 从 `WorkspaceStore` 外面看到的表现在 `ICloudDownloadStateTests` 里。

import XCTest
@testable import MDMdE

@MainActor
final class InFlightDownloadsTests: XCTestCase {
    private let path = "iCloud:随笔/甲.md"
    private let url = URL(fileURLWithPath: "/容器/Documents/随笔/甲.md")

    // MARK: - 通知的先后

    func testObserverHearsSuccessThenEndBeforeAnyWaiterGetsTheResult() async throws {
        let downloads = InFlightDownloads()
        let gate = DownloadGate()
        let log = EventLog()
        XCTAssertNil(downloads.join(path: path, waitForCurrent: false, rescanOnComplete: false), "还没有下载，没有可以搭的")

        let download = start(downloads, "第一次", gate: gate, log: log)
        XCTAssertEqual(gate.callCount, 0, "底层的下载在 start 返回以后才开始跑")
        let first = waiter(on: download, "甲", log: log)
        let joined = try XCTUnwrap(downloads.join(path: path, waitForCurrent: false, rescanOnComplete: false))
        XCTAssertTrue(joined === download, "后来的请求搭在正在进行的那一次上")
        let second = waiter(on: joined, "乙", log: log)
        try await waitUntil("底层的下载开始") { gate.callCount == 1 }
        try await settle()
        XCTAssertEqual(gate.callCount, 1)
        XCTAssertEqual(log.events, [])

        gate.succeed(0)
        let firstURL = try await first.value
        let secondURL = try await second.value
        XCTAssertEqual(firstURL, url)
        XCTAssertEqual(secondURL, url)
        XCTAssertEqual(Array(log.events.prefix(2)), ["第一次 成功", "第一次 撤下"], "没有人要求重新扫描；等待的人拿到结果以前已经撤下")
        XCTAssertEqual(Set(log.events.dropFirst(2)), ["甲 拿到结果", "乙 拿到结果"])
        XCTAssertEqual(log.events.count, 4)

        XCTAssertNil(downloads.join(path: path, waitForCurrent: false, rescanOnComplete: false), "撤下以后没有可以搭的")
        // 手里还拿着这一次的人，结果出来以后再等，直接拿到
        let late = try await download.wait()
        XCTAssertEqual(late, url)
    }

    func testRescanAskedForByALaterWaiterRunsBetweenSuccessAndEnd() async throws {
        let downloads = InFlightDownloads()
        let gate = DownloadGate()
        let rescanGate = DownloadGate()
        let log = EventLog()

        let download = start(downloads, "第一次", gate: gate, log: log, rescanGate: rescanGate)
        let first = waiter(on: download, "甲", log: log)
        let joined = try XCTUnwrap(downloads.join(path: path, waitForCurrent: false, rescanOnComplete: true))
        let second = waiter(on: joined, "乙", log: log)
        try await waitUntil("底层的下载开始") { gate.callCount == 1 }

        gate.succeed(0)
        try await waitUntil("开始重新扫描") { rescanGate.callCount == 1 }
        XCTAssertEqual(log.events, ["第一次 成功", "第一次 重新扫描开始"])

        // 扫描期间来的人还搭在这一次上，和先来的人一起等扫描做完
        let duringRescan = try XCTUnwrap(downloads.join(path: path, waitForCurrent: false, rescanOnComplete: false))
        XCTAssertTrue(duringRescan === download)
        let third = waiter(on: duringRescan, "丙", log: log)
        try await settle()
        XCTAssertEqual(log.events.count, 2, "扫描没做完，谁都还没拿到结果")

        rescanGate.succeed(0)
        _ = try await first.value
        _ = try await second.value
        _ = try await third.value
        XCTAssertEqual(
            Array(log.events.prefix(4)), ["第一次 成功", "第一次 重新扫描开始", "第一次 重新扫描结束", "第一次 撤下"]
        )
        XCTAssertEqual(Set(log.events.dropFirst(4)), ["甲 拿到结果", "乙 拿到结果", "丙 拿到结果"])
    }

    func testFailureIsReportedThenEndedAndWaitersGetTheError() async throws {
        let downloads = InFlightDownloads()
        let gate = DownloadGate()
        let log = EventLog()

        // 失败以后不重新扫描，哪怕有人要求过
        let download = start(downloads, "第一次", rescanOnComplete: true, gate: gate, log: log)
        let first = waiter(on: download, "甲", log: log)
        try await waitUntil("底层的下载开始") { gate.callCount == 1 }
        gate.fail(0, with: ICloudDownloadError.timedOut("甲.md"))
        do {
            _ = try await first.value
            XCTFail("失败的下载应当把错误交给等它的人")
        } catch let error as ICloudDownloadError {
            guard case .timedOut = error else { return XCTFail("期望超时，实际 \(error)") }
        }
        XCTAssertEqual(log.events, ["第一次 失败", "第一次 撤下"])
        XCTAssertNil(downloads.join(path: path, waitForCurrent: false, rescanOnComplete: false))
    }

    // MARK: - 顶掉

    func testNewestVersionRequestDoesNotJoinAnOrdinaryDownloadAndTakesOverThePath() async throws {
        let downloads = InFlightDownloads()
        let gate = DownloadGate()
        let log = EventLog()

        let ordinary = start(downloads, "普通", gate: gate, log: log)
        let first = waiter(on: ordinary, "甲", log: log)
        try await waitUntil("普通的下载开始") { gate.callCount == 1 }
        XCTAssertNil(downloads.join(path: path, waitForCurrent: true, rescanOnComplete: false), "要等最新版的不搭普通的下载")

        let newest = start(downloads, "最新", waitForCurrent: true, gate: gate, log: log)
        let second = waiter(on: newest, "乙", log: log)
        try await waitUntil("等最新版的下载开始") { gate.callCount == 2 }
        XCTAssertTrue(
            downloads.join(path: path, waitForCurrent: false, rescanOnComplete: false) === newest, "只求有内容的可以搭等最新版的"
        )
        XCTAssertTrue(downloads.join(path: path, waitForCurrent: true, rescanOnComplete: false) === newest)

        // 被顶掉的那一次照常跑完、把结果交给等它的人，但它的经过不报
        gate.succeed(0)
        _ = try await first.value
        try await settle()
        XCTAssertEqual(log.events, ["甲 拿到结果"])
        XCTAssertTrue(downloads.join(path: path, waitForCurrent: true, rescanOnComplete: false) === newest, "新的那一次还在表里")

        gate.succeed(1)
        _ = try await second.value
        XCTAssertEqual(log.events, ["甲 拿到结果", "最新 成功", "最新 撤下", "乙 拿到结果"])
    }

    func testDownloadTakenOverWhileRescanningIsNotReportedAsEnded() async throws {
        let downloads = InFlightDownloads()
        let gate = DownloadGate()
        let rescanGate = DownloadGate()
        let log = EventLog()

        let ordinary = start(downloads, "普通", rescanOnComplete: true, gate: gate, log: log, rescanGate: rescanGate)
        let first = waiter(on: ordinary, "甲", log: log)
        try await waitUntil("普通的下载开始") { gate.callCount == 1 }
        gate.succeed(0)
        try await waitUntil("开始重新扫描") { rescanGate.callCount == 1 }

        // 扫描期间来了要等最新版的：另开一次，顶掉它
        XCTAssertNil(downloads.join(path: path, waitForCurrent: true, rescanOnComplete: false))
        let newest = start(downloads, "最新", waitForCurrent: true, gate: gate, log: log)
        let second = waiter(on: newest, "乙", log: log)
        try await waitUntil("等最新版的下载开始") { gate.callCount == 2 }

        rescanGate.succeed(0)
        _ = try await first.value
        try await settle()
        XCTAssertEqual(
            log.events, ["普通 成功", "普通 重新扫描开始", "普通 重新扫描结束", "甲 拿到结果"],
            "被顶掉的不报撤下：这个路径还有一次在跑"
        )
        XCTAssertTrue(downloads.join(path: path, waitForCurrent: true, rescanOnComplete: false) === newest)

        gate.succeed(1)
        _ = try await second.value
        XCTAssertEqual(Array(log.events.suffix(3)), ["最新 成功", "最新 撤下", "乙 拿到结果"])
    }

    // MARK: - 只要文件的（预览里的图片和视频、冻结后的重新载入）

    /// 几处同时要同一个文件只下一次。一处不要了，别处照样拿到；都不要了才停，下次要再另开。
    func testDownloadSharesOneOperationPerPath() async throws {
        let downloads = InFlightDownloads(), gate = DownloadGate(), path = path, url = url
        func request() -> Task<URL, any Error> {
            Task {
                try await downloads.download(path: path) {
                    try await gate.hold()
                    return url
                }
            }
        }
        let first = request(), second = request()
        try await waitUntil("底层的下载开始") { gate.callCount == 1 }
        try await settle()
        XCTAssertEqual(gate.callCount, 1, "同一个文件只下一次")
        first.cancel()
        await assertCancelled(first)
        try await settle()
        XCTAssertEqual(gate.cancelledCalls, [], "还有人在等，底层的下载不能停")
        gate.succeed(0)
        let ready = try await second.value
        XCTAssertEqual(ready, url)

        let third = request()
        try await waitUntil("下完以后再要，另开一次") { gate.callCount == 2 }
        third.cancel()
        await assertCancelled(third)
        try await waitUntil("没人要了，底层的下载停下") { gate.cancelledCalls == [1] }
    }

    // MARK: - 取消

    func testOperationIsCancelledOnlyWhenEveryWaiterHasGone() async throws {
        let downloads = InFlightDownloads()
        let gate = DownloadGate()
        // 底层的下载收到取消以后过一会儿才停下来
        gate.endsWhenCancelled = false
        let log = EventLog()

        let download = start(downloads, "第一次", gate: gate, log: log)
        let first = waiter(on: download, "甲", log: log)
        let second = waiter(on: download, "乙", log: log)
        try await waitUntil("底层的下载开始") { gate.callCount == 1 }
        try await settle()

        first.cancel()
        await assertCancelled(first)
        try await settle()
        XCTAssertEqual(gate.cancelledCalls, [], "还有人在等，底层的下载不能停")
        XCTAssertTrue(downloads.join(path: path, waitForCurrent: false, rescanOnComplete: false) === download)

        second.cancel()
        await assertCancelled(second)
        try await waitUntil("底层的下载收到取消") { gate.cancelledCalls == [0] }
        XCTAssertNil(
            downloads.join(path: path, waitForCurrent: false, rescanOnComplete: false), "已经取消、还没停下来的那一次不能再搭"
        )
        XCTAssertEqual(log.events, [])

        // 这时再来的人另开一次；先前那一次停下来的时候已经被顶掉，不报
        let again = start(downloads, "第二次", gate: gate, log: log)
        let third = waiter(on: again, "丙", log: log)
        try await waitUntil("新的一次下载开始") { gate.callCount == 2 }
        gate.fail(0, with: ICloudDownloadError.cancelled)
        try await settle()
        XCTAssertEqual(log.events, [])

        gate.succeed(1)
        _ = try await third.value
        XCTAssertEqual(log.events, ["第二次 成功", "第二次 撤下", "丙 拿到结果"])
    }

    func testCancelledOperationIsReportedAsAFailure() async throws {
        let downloads = InFlightDownloads()
        let gate = DownloadGate()
        let log = EventLog()

        let download = start(downloads, "第一次", gate: gate, log: log)
        // 还没开始等就被取消的人，也算「等待的人一个不剩」
        let early = waiter(on: download, "甲", log: log)
        early.cancel()
        await assertCancelled(early)
        try await waitUntil("报了失败和撤下") { log.events.count == 2 }
        XCTAssertEqual(log.events, ["第一次 失败", "第一次 撤下"])
        XCTAssertEqual(gate.cancelledCalls, [0])
        XCTAssertNil(downloads.join(path: path, waitForCurrent: false, rescanOnComplete: false))
    }

    // MARK: - 辅助

    private func start(
        _ downloads: InFlightDownloads,
        _ name: String,
        waitForCurrent: Bool = false,
        rescanOnComplete: Bool = false,
        gate: DownloadGate,
        log: EventLog,
        rescanGate: DownloadGate? = nil
    ) -> InFlightDownloads.Download {
        let url = url
        return downloads.start(
            path: path,
            waitForCurrent: waitForCurrent,
            rescanOnComplete: rescanOnComplete,
            operation: {
                try await gate.hold()
                return url
            },
            observer: InFlightDownloads.Observer(
                succeeded: { log.events.append("\(name) 成功") },
                rescan: {
                    log.events.append("\(name) 重新扫描开始")
                    try? await rescanGate?.hold()
                    log.events.append("\(name) 重新扫描结束")
                },
                failed: { _ in log.events.append("\(name) 失败") },
                ended: { log.events.append("\(name) 撤下") }
            )
        )
    }

    /// 一个等结果的人；拿到以后记一笔，好看它排在通知的后面。
    private func waiter(on download: InFlightDownloads.Download, _ name: String, log: EventLog) -> Task<URL, any Error> {
        Task {
            let url = try await download.wait()
            log.events.append("\(name) 拿到结果")
            return url
        }
    }

    private func assertCancelled(_ task: Task<URL, any Error>, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await task.value
            XCTFail("取消了的等待应当报取消", file: file, line: line)
        } catch let error as ICloudDownloadError {
            guard case .cancelled = error else { return XCTFail("期望取消，实际 \(error)", file: file, line: line) }
        } catch {
            XCTFail("期望取消，实际 \(error)", file: file, line: line)
        }
    }

    private func waitUntil(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
    ) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "等不到：\(what)", file: file, line: line)
    }

    /// 让排着队的任务先跑完，再接着断言「没有发生」的事。
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(40))
    }
}

/// 去重表报回来的经过，和等待的人拿到结果的时刻，按先后记。
@MainActor
private final class EventLog {
    var events: [String] = []
}
