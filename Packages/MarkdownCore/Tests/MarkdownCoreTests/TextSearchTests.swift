// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Synchronization
import XCTest
@testable import MarkdownCore

@available(macOS 15, *)
final class TextSearchTests: XCTestCase {
    private func sources(_ paths: [String]) -> [DocumentSweep.Source] { paths.map { .init(path: $0, text: nil) } }

    /// 查完为止，交出来的最后一份；中途每交一次调一次 `each`。
    private static func last(
        _ needle: String, _ sources: [DocumentSweep.Source], each: @Sendable ([TextSearch.Hit]) -> Void = { _ in },
        reading read: @escaping @Sendable (String) async -> String?
    ) async -> [TextSearch.Hit]? {
        var last: [TextSearch.Hit]?
        for await report in TextSearch.reports(for: needle, in: sources, reading: read) {
            each(report.hits)
            last = report.hits
        }
        return last
    }

    func testHitsComeInPathOrderFromOpenAndSavedDocuments() async {
        let onDisk = ["乙/2.md": "苹果\n梨\n青苹果", "乙/10.md": "苹果"]
        let list = [DocumentSweep.Source(path: "甲.md", text: "梨\nApple 苹果")] + sources(["乙/10.md", "乙/2.md", "读不出.md"])
        var last: [TextSearch.Hit] = []
        for await report in TextSearch.reports(for: "苹果", in: list, reading: { onDisk[$0] }) { last = report.hits }
        XCTAssertEqual(last, [
            .init(path: "甲.md", lineNumber: 2, line: "Apple 苹果"),
            .init(path: "乙/2.md", lineNumber: 1, line: "苹果"), .init(path: "乙/2.md", lineNumber: 3, line: "青苹果"),
            .init(path: "乙/10.md", lineNumber: 1, line: "苹果"),
        ].sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
        var english: [TextSearch.Hit] = []
        for await report in TextSearch.reports(for: "APPLE", in: list, reading: { onDisk[$0] }) { english = report.hits }
        XCTAssertEqual(english.map(\.lineNumber), [2])
    }

    /// 读不出的数得出来，最后才读到的也算；它们不占「最多给多少处」的名额，再多也不挡着后面的。
    func testDocumentsThatCannotBeReadAreCounted() async {
        let missing = (0..<TextSearch.limit + 50).map { "a/\($0).md" }
        let read: @Sendable (String) async -> String? = { path in
            if path == "b/最后.md" { try? await Task.sleep(for: .milliseconds(300)); return nil }
            return path.hasPrefix("a/") ? nil : "苹果"
        }
        var last = TextSearch.Report()
        for await report in TextSearch.reports(for: "苹果", in: sources(missing + ["b/1.md", "b/最后.md"]), reading: read) { last = report }
        XCTAssertEqual(last, .init(hits: [.init(path: "b/1.md", lineNumber: 1, line: "苹果")], unread: missing.count + 1))
        // 都读得出的，一篇也不报
        for await report in TextSearch.reports(for: "苹果", in: sources(["b/1.md"]), reading: read) { last = report }
        XCTAssertEqual(last.unread, 0)
    }

    /// 卡住的比同时读的还多：等一会儿就让出位置，别的都出来；一直没读完，也就一直没结束。取消了马上停。
    func testStuckDocumentsDoNotHideTheOthers() async {
        // 卡住的排在前面，先占满位置
        let stuck = (0..<DocumentSweep.concurrentReads + 3).map { "a/\($0).md" }, free = (0..<30).map { "b/\($0).md" }
        let cancelled = Mutex(0)
        let read: @Sendable (String) async -> String? = { path in
            guard path.hasPrefix("a/") else { return "苹果" }
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(5)) }
            cancelled.withLock { $0 += 1 }
            return nil
        }
        let everything = expectation(description: "没卡住的都出来了")
        let list = sources(stuck + free), count = free.count
        let search = Task {
            _ = await Self.last("苹果", list, each: { if $0.count == count { everything.fulfill() } }, reading: read)
        }
        await fulfillment(of: [everything], timeout: 5)
        search.cancel()
        await search.value
        for _ in 0..<100 where cancelled.withLock({ $0 }) < stuck.count { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(cancelled.withLock { $0 }, stuck.count, "不要了，在读的一起取消")
    }

    /// 一次只读几篇，不把两万篇一起排上。
    func testReadsAFewAtATime() async {
        let state = Mutex((now: 0, most: 0))
        let read: @Sendable (String) async -> String? = { _ in
            state.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
            try? await Task.sleep(for: .milliseconds(1))
            state.withLock { $0.now -= 1 }
            return "没有"
        }
        var last: [TextSearch.Hit]?
        for await report in TextSearch.reports(for: "苹果", in: sources((0..<200).map { "\($0).md" }), reading: read) { last = report.hits }
        XCTAssertEqual(last, [], "没找到也要交一次，好换掉上一个词的结果")
        XCTAssertLessThanOrEqual(state.withLock { $0.most }, DocumentSweep.concurrentReads)
        XCTAssertGreaterThan(state.withLock { $0.most }, 1)
    }

    func testStopsAtTheLimit() async {
        let reads = Mutex(0)
        let read: @Sendable (String) async -> String? = { _ in
            reads.withLock { $0 += 1 }
            return Array(repeating: "苹果", count: 150).joined(separator: "\n")
        }
        var last: [TextSearch.Hit] = []
        for await report in TextSearch.reports(for: "苹果", in: sources((0..<500).map { "\($0).md" }), reading: read) { last = report.hits }
        XCTAssertEqual(last.count, TextSearch.limit)
        XCTAssertLessThan(reads.withLock { $0 }, 50, "够了就不再读")
        for await _ in TextSearch.reports(for: "苹果", in: [], reading: read) {}
    }

    /// 够数就停时，留下的总是排在前面的几篇：开着的几篇一起查，谁先查完不能决定列出谁。按回车打开的是第一处。
    func testTheLimitKeepsTheFirstOpenDocuments() async {
        let text = Array(repeating: "苹果", count: 150).joined(separator: "\n")
        let open = (0..<10).map { DocumentSweep.Source(path: "0\($0).md", text: text) }
        // 盘上那几篇读得慢，不等它们
        let read: @Sendable (String) async -> String? = { _ in try? await Task.sleep(for: .seconds(2)); return nil }
        let start = ContinuousClock.now
        for _ in 0..<30 {
            let last = await Self.last("苹果", open + sources(["00 盘上.md", "1.md"]), reading: read) ?? []
            XCTAssertEqual(last.map(\.path), Array(repeating: "00.md", count: 150) + Array(repeating: "01.md", count: 50))
        }
        XCTAssertLessThan(start.duration(to: .now), .seconds(10))
    }
}
