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
            looking: { path, text in [path.inner + (text ?? "读不出")] }
        )
        for await found in results { last = found }
        XCTAssertEqual(Set(last), ["甲开着的", "乙盘上的"])
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
        for _ in 0..<200 where !cancelled.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(cancelled.withLock { $0 }, "不等了，就别让它还在读")
    }

    /// 几处一起看的，先看本机的，再看 iCloud、外部的，同文件面板：够数就停的时候，不会一篇本机的都没有。
    func testPlacesAreReadInTheOrderOfTheFilePanel() async {
        let paths: [WorkspacePath] = ["External://a/1.md", "iCloud://a/1.md", "资料/1.md", "External://a/2.md", "资料/2.md"]
        var last: [WorkspaceScope] = []
        let results = DocumentSweep.results(in: paths.map { .init(path: $0, text: nil) }, reading: { _ in "" }, looking: { path, _ in [path.scope] })
        for await found in results { last = found }
        XCTAssertEqual(last, [.local, .local, .iCloud, .external, .external])
    }

    /// 取消也停不下来的（盘读到一半没反应，一篇怪文稿算不完），到时限照样不等它。
    func testTimeLimitDoesNotWaitForWorkThatCannotStop() async {
        let stuck = DispatchSemaphore(value: 0)
        let start = ContinuousClock.now
        var last: [String] = []
        let results = DocumentSweep.results(
            in: ["停不下", "甲"].map { .init(path: $0, text: nil) }, within: .milliseconds(300), reading: { $0.inner },
            looking: { path, _ in
                // 占着自己的线程等，不占协作线程池
                if path == "停不下" { await withCheckedContinuation { done in Thread.detachNewThread { _ = stuck.wait(timeout: .now() + 20); done.resume() } } }
                return [path.inner]
            }
        )
        for await found in results { last = found }
        XCTAssertEqual(last, ["甲"])
        XCTAssertLessThan(start.duration(to: .now), .seconds(5))
        stuck.signal()
    }

    /// 一处（这里是一个外部文件夹）整个不回应，里面有几百篇：等够时限就都当作读不出，不一批一批等下去；别处的照常读到。
    /// 同一处里只有几篇没有回应的，别的照样读到。
    func testPlaceThatDoesNotAnswerIsGivenUpAsAWhole() async {
        let dead: [WorkspacePath] = (0..<400).map { "External://停住的/\($0).md" }
        let stuck: [WorkspacePath] = (0..<DocumentSweep.concurrentReads + 2).map { "库/a\($0).md" }
        let fine: [WorkspacePath] = (0..<60).map { "库/b\($0).md" } + ["iCloud://云.md", "External://好的/甲.md"], started = Mutex(0), start = ContinuousClock.now
        var last: [String] = []
        let results = DocumentSweep.results(
            in: (dead + stuck + fine).map { .init(path: $0, text: nil) }, patience: .seconds(2),
            reading: { path in
                if fine.contains(path) { return "有" }
                if path.root == "External://停住的" { started.withLock { $0 += 1 } }
                // 取消也停不下来的
                await withCheckedContinuation { done in Thread.detachNewThread { Thread.sleep(forTimeInterval: 8); done.resume() } }
                return "太晚了"
            },
            looking: { path, text in [path.inner + (text ?? "没看成")] }
        )
        for await found in results { last = found }
        XCTAssertEqual(Set(last), Set(fine.map { $0.inner + "有" } + (dead + stuck).map { $0.inner + "没看成" }))
        XCTAssertLessThan(start.duration(to: .now), .seconds(7))
        XCTAssertLessThan(started.withLock { $0 }, 100, "不回应了还接着往那一处塞")
    }

    /// 读得慢、一直有回应的一处：同时只取得到两篇，排在后面的等得比 `patience` 还久，也都读到。
    func testSlowPlaceThatKeepsAnsweringIsReadToTheEnd() async {
        let lane = OperationQueue(), paths: [WorkspacePath] = (0..<24).map { "External://网盘/\($0).md" }
        lane.maxConcurrentOperationCount = 2
        var last: [String] = []
        let results = DocumentSweep.results(
            in: paths.map { .init(path: $0, text: nil) }, patience: .milliseconds(600),
            reading: { _ in await withCheckedContinuation { done in lane.addOperation { Thread.sleep(forTimeInterval: 0.2); done.resume(returning: "有") } } },
            looking: { path, text in [path.inner + (text ?? "没看成")] }
        )
        for await found in results { last = found }
        XCTAssertEqual(Set(last), Set(paths.map { $0.inner + "有" }))
    }

    /// 一处里有一篇卡住，别的都读到了：只放弃那一篇。同一处里排在很后面的，隔了很久才轮到，照样读。
    func testOneStuckDocumentDoesNotSilenceItsPlace() async {
        let slow: [WorkspacePath] = (0..<24).map { "External://网盘/\($0).md" }, late: [WorkspacePath] = (0..<5).map { "库/\($0).md" }
        var last: [String] = []
        let results = DocumentSweep.results(
            in: (["A/卡住.md", "A/好的.md"] + slow + late).map { .init(path: $0, text: nil) },
            // 汉字和字母谁在前看系统语言，这里要本机的这几篇排在最后
            startingWith: { !late.contains($0) }, patience: .milliseconds(800),
            reading: { path in
                if path == "A/卡住.md" { try? await Task.sleep(for: .seconds(30)) }
                if path.isExternal { try? await Task.sleep(for: .milliseconds(500)) }
                return Task.isCancelled ? nil : "有"
            },
            looking: { path, text in [path.inner + (text ?? "没看成")] }
        )
        for await found in results { last = found }
        XCTAssertEqual(Set(last), Set((["A/好的.md"] + slow + late).map { $0.inner + "有" } + ["A/卡住.md没看成"]))
    }

    /// App 挂起的时候钟照走，读却停着：那一段不算等过。
    func testTimeSpentSuspendedDoesNotCount() {
        let start = ContinuousClock.now
        var time = DocumentSweep.AwakeTime(at: start)
        for tick in 1...20 { time.tick(at: start + .milliseconds(100 * tick)) }
        XCTAssertEqual(time.elapsed, .seconds(2))
        time.tick(at: start + .seconds(600))
        XCTAssertLessThanOrEqual(time.elapsed, .seconds(3))
        time.tick(at: start + .seconds(600) + .milliseconds(100))
        XCTAssertGreaterThan(time.elapsed, .seconds(2))
    }

    /// 读到了、看得慢的（一长串文稿排着队解析）不算没有回应。
    func testSlowLookingIsNotASilentPlace() async {
        var last: [String] = []
        let results = DocumentSweep.results(
            in: ["甲.md", "乙.md"].map { .init(path: $0, text: nil) }, patience: .milliseconds(200), reading: { _ in "有" },
            looking: { path, text in
                try? await Task.sleep(for: .milliseconds(700))
                return [path.inner + (text ?? "没看成")]
            }
        )
        for await found in results { last = found }
        XCTAssertEqual(Set(last), ["甲.md有", "乙.md有"])
    }

    /// 读不出的也问一声，好让人知道有几篇没看成。
    func testUnreadableDocumentsAreReported() async {
        var last: [String] = []
        for await found in DocumentSweep.results(in: [.init(path: "坏", text: nil)], reading: { _ in nil }, looking: { path, text in
            text == nil ? ["\(path.inner)没看成"] : []
        }) { last = found }
        XCTAssertEqual(last, ["坏没看成"])
    }
}
