// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Synchronization
import XCTest
@testable import MarkdownCore

@available(macOS 15, *)
final class TextSearchTests: XCTestCase {
    private func sources(_ paths: [WorkspacePath]) -> [DocumentSweep.Source] { paths.map { .init(path: $0, text: nil) } }

    /// 查完为止，交出来的最后一份；中途每交一次调一次 `each`。
    private static func last(
        _ needle: String, _ sources: [DocumentSweep.Source], each: @Sendable ([TextSearch.Hit]) -> Void = { _ in },
        reading read: @escaping @Sendable (WorkspacePath) async -> String?
    ) async -> [TextSearch.Hit]? {
        var last: [TextSearch.Hit]?
        for await report in TextSearch.reports(for: needle, in: sources, reading: read) {
            each(report.hits)
            last = report.hits
        }
        return last
    }

    /// 每一处写成「路径 行号 显示的一截」，命中的字放在方括号里。
    private static func described(_ hits: [TextSearch.Hit]) -> [String] {
        hits.flatMap { hit in ([hit.first] + hit.others).map { "\(hit.path.inner) \($0.number) \(marked($0.excerpt))" } }
    }

    private static func marked(_ excerpt: TextSearch.Excerpt) -> String {
        var text = "", end = excerpt.text.startIndex
        for match in excerpt.matches {
            text += excerpt.text[end..<match.lowerBound] + "[" + excerpt.text[match] + "]"
            end = match.upperBound
        }
        return text + excerpt.text[end...]
    }

    /// 只显示一行：命中的字要露在前头，标出来的正是它。
    func testExcerptKeepsTheMatchInSight() {
        let far = String(repeating: "前", count: 50)
        for (what, line, needle, expected) in [
            ("整行放得下，不截", "今天吃苹果", "苹果", "今天吃[苹果]"),
            ("行首的空白不要", "\t    苹果和梨", "苹果", "[苹果]和梨"),
            ("前面刚好 8 个汉字，不截", "一二三四五六七八苹果", "苹果", "一二三四五六七八[苹果]"),
            ("多一个字就截", "一二三四五六七八九苹果", "苹果", "…二三四五六七八九[苹果]"),
            ("离得很远", far + "苹果，好吃", "苹果", "…" + String(repeating: "前", count: 8) + "[苹果]，好吃"),
            ("同一截里的都标", far + "苹果和青苹果", "苹果", "…" + String(repeating: "前", count: 8) + "[苹果]和青[苹果]"),
            ("不分大小写，照原文写", "An Apple and an APPLE", "apple", "An [Apple] and an [APPLE]"),
            ("不从英文单词中间开始", "The understanding of a red apple", "apple", "…of a red [apple]"),
            ("命中的就在一个长单词里，只好从中间开始", "supercalifragilisticexpialidocious", "docious", "…agilisticexpiali[docious]"),
            ("省略号不算命中", far + "等等…苹果…", "…", "…" + String(repeating: "前", count: 6) + "等等[…]苹果[…]"),
            ("表情不拆开", String(repeating: "👨‍👩‍👧", count: 20) + "苹果", "苹果", "…" + String(repeating: "👨‍👩‍👧", count: 8) + "[苹果]"),
            ("行首的组合表情，搜它的后半个", "👩‍💻 程序员", "💻", "[👩‍💻] 程序员"),
            ("行首有空格的也一样", "  👨‍👩‍👧苹果", "👩", "[👨‍👩‍👧]苹果"),
            ("一个表情里有两个，只标一次", "👩‍❤️‍👩 好", "👩", "[👩‍❤️‍👩] 好"),
            ("旗子、带肤色的", "🇨🇳👍🏽好", "🏽", "🇨🇳[👍🏽]好"),
        ] {
            let excerpt = TextSearch.Excerpt(of: line[...], finding: needle)
            XCTAssertEqual(excerpt.map(Self.marked), expected, what)
        }
        XCTAssertNil(TextSearch.Excerpt(of: "梨", finding: "苹果"))
        // 几万字的一段只留一截，后面也有省略号
        let long = TextSearch.Excerpt(of: "苹果" + String(repeating: "后", count: 50_000), finding: "苹果")
        XCTAssertEqual(long?.text, "苹果" + String(repeating: "后", count: TextSearch.Excerpt.countAfter) + "…")
    }

    /// 随便什么字拼在一起都不越界；找不找得到和系统的「包含」一样，标出来的不重叠、都在这一截里。
    func testExcerptOfRandomTextStaysInBounds() {
        let pieces = ["苹果", "a", "B", " ", "\t", "👩", "\u{200D}", "💻", "❤️", "🇨", "🇳", "👍", "🏽", "e", "\u{301}", "…", "กำ", "ำ", "ക്ഷ", "ß", "İ", "ﬁ", "，", "**"]
        var random = SeededGenerator(seed: 20261226)
        for _ in 0..<20_000 {
            func text(_ count: ClosedRange<Int>) -> String { (0..<Int.random(in: count, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined() }
            let line = text(0...30), needle = text(1...2)
            let excerpt = TextSearch.Excerpt(of: line[...], finding: needle)
            XCTAssertEqual(excerpt != nil, line.localizedCaseInsensitiveContains(needle), "\(line.debugDescription) 搜 \(needle.debugDescription)")
            guard let excerpt else { continue }
            XCTAssertFalse(excerpt.matches.isEmpty, "\(line.debugDescription) 搜 \(needle.debugDescription)")
            for (one, next) in zip(excerpt.matches, excerpt.matches.dropFirst()) { XCTAssertLessThanOrEqual(one.upperBound, next.lowerBound) }
            _ = Self.marked(excerpt)
        }
    }

    func testHitsComeInPathOrderFromOpenAndSavedDocuments() async {
        let onDisk: [WorkspacePath: String] = ["乙/2.md": "苹果\n梨\n青苹果", "乙/10.md": "苹果"]
        let list = [DocumentSweep.Source(path: "甲.md", text: "梨\nApple 苹果")] + sources(["乙/10.md", "乙/2.md", "读不出.md"])
        var last: [TextSearch.Hit] = []
        for await report in TextSearch.reports(for: "苹果", in: list, reading: { onDisk[$0] }) { last = report.hits }
        XCTAssertEqual(last.count, 3, "一篇一项")
        XCTAssertEqual(Self.described(last), [
            ("甲.md", "2 Apple [苹果]"), ("乙/2.md", "1 [苹果]"), ("乙/2.md", "3 青[苹果]"), ("乙/10.md", "1 [苹果]"),
        ].sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }.map { "\($0) \($1)" })
        var english: [TextSearch.Hit] = []
        for await report in TextSearch.reports(for: "APPLE", in: list, reading: { onDisk[$0] }) { english = report.hits }
        XCTAssertEqual(Self.described(english), ["甲.md 2 [Apple] 苹果"])
    }

    /// 读不出的数得出来，最后才读到的也算；它们不占「最多给多少篇」的名额，再多也不挡着后面的。
    func testDocumentsThatCannotBeReadAreCounted() async {
        let missing: [WorkspacePath] = (0..<TextSearch.limit + 50).map { "a/\($0).md" }
        let read: @Sendable (WorkspacePath) async -> String? = { path in
            if path == "b/最后.md" { try? await Task.sleep(for: .milliseconds(300)); return nil }
            return path.root == "a" ? nil : "苹果"
        }
        var last = TextSearch.Report()
        for await report in TextSearch.reports(for: "苹果", in: sources(missing + ["b/1.md", "b/最后.md"]), reading: read) { last = report }
        XCTAssertEqual(Self.described(last.hits), ["b/1.md 1 [苹果]"])
        XCTAssertEqual(last.unread, missing.count + 1)
        // 都读得出的，一篇也不报
        for await report in TextSearch.reports(for: "苹果", in: sources(["b/1.md"]), reading: read) { last = report }
        XCTAssertEqual(last.unread, 0)
    }

    /// 卡住的比同时读的还多：等一会儿就让出位置，别的都出来；一直没读完，也就一直没结束。取消了马上停。
    func testStuckDocumentsDoNotHideTheOthers() async {
        // 卡住的排在前面，先占满位置
        let stuck: [WorkspacePath] = (0..<DocumentSweep.concurrentReads + 3).map { "a/\($0).md" }, free: [WorkspacePath] = (0..<30).map { "b/\($0).md" }
        let cancelled = Mutex(0)
        let read: @Sendable (WorkspacePath) async -> String? = { path in
            guard path.root == "a" else { return "苹果" }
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

    /// 一处整个不回应，排在它后面的不用一批一批等过去，搜索也结束得了。
    func testSilentPlaceDoesNotHoldTheSearch() async {
        let dead: [WorkspacePath] = (0..<200).map { "External://停住的/\($0).md" }, start = ContinuousClock.now
        var last = TextSearch.Report()
        for await report in TextSearch.reports(
            for: "苹果", in: (dead + ["iCloud://笔记/甲.md"]).map { .init(path: $0, text: nil) }, patience: .seconds(1),
            reading: { path in
                if path.isInICloud { return "一个苹果" }
                try? await Task.sleep(for: .seconds(60))
                return nil
            }
        ) { last = report }
        XCTAssertEqual(last.hits.map(\.path), ["iCloud://笔记/甲.md"])
        XCTAssertEqual(last.unread, dead.count)
        XCTAssertLessThan(start.duration(to: .now), .seconds(8))
    }

    /// 一次只读几篇，不把两万篇一起排上。
    func testReadsAFewAtATime() async {
        let state = Mutex((now: 0, most: 0))
        let read: @Sendable (WorkspacePath) async -> String? = { _ in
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

    /// 一篇长文里再多，也不挡着后面的文稿；它自己只列前面的，说得出还有。
    func testALongDocumentDoesNotHideTheOthers() async {
        let most = TextSearch.linesPerDocument
        for (count, isCutOff) in [(most, false), (most + 1, true), (most * 50, true)] {
            let long = "\n" + Array(repeating: "苹果", count: count).joined(separator: "\n") + "\n梨"
            let texts: [WorkspacePath: String] = ["1.md": long, "2.md": "梨\n苹果", "3.md": "梨"]
            let hits = await Self.last("苹果", sources(["1.md", "2.md", "3.md"]), reading: { texts[$0] }) ?? []
            XCTAssertEqual(hits.map(\.path), ["1.md", "2.md"])
            XCTAssertEqual(hits[0].first.number, 2)
            XCTAssertEqual(hits[0].others.map(\.number), Array(3...most + 1), "\(count)处")
            XCTAssertEqual(hits.map(\.isCutOff), [isCutOff, false], "\(count)处")
            XCTAssertEqual(hits[1].others, [])
        }
    }

    func testStopsAtTheLimit() async {
        let reads = Mutex(0)
        let read: @Sendable (WorkspacePath) async -> String? = { _ in
            reads.withLock { $0 += 1 }
            return "苹果\n苹果"
        }
        var last: [TextSearch.Hit] = []
        for await report in TextSearch.reports(for: "苹果", in: sources((0..<500).map { "\($0).md" }), reading: read) { last = report.hits }
        XCTAssertEqual(last.count, TextSearch.limit)
        XCTAssertLessThan(reads.withLock { $0 }, TextSearch.limit + 50, "够了就不再读")
        for await _ in TextSearch.reports(for: "苹果", in: [], reading: read) {}
    }

    /// 够数就停时，留下的总是排在前面的几篇：开着的几篇一起查，谁先查完不能决定列出谁。按回车打开的是第一处。
    func testTheLimitKeepsTheFirstOpenDocuments() async {
        let open = (1000..<1000 + TextSearch.limit + 10).map { DocumentSweep.Source(path: "\($0).md", text: "苹果") }
        // 盘上那几篇读得慢，不等它们
        let read: @Sendable (WorkspacePath) async -> String? = { _ in try? await Task.sleep(for: .seconds(2)); return nil }
        let start = ContinuousClock.now
        for _ in 0..<30 {
            let last = await Self.last("苹果", open + sources(["1000 盘上.md", "2000.md"]), reading: read) ?? []
            XCTAssertEqual(last.map(\.path), open.prefix(TextSearch.limit).map(\.path))
        }
        XCTAssertLessThan(start.duration(to: .now), .seconds(10))
    }
}
