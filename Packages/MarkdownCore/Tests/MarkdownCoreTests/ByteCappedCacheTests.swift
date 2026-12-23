// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest

final class ByteCappedCacheTests: XCTestCase {
    func testDropsTheLeastRecentlyUsedWhenFull() {
        var cache = ByteCappedCache<String, Int>(capacity: 30)
        for (n, key) in ["甲", "乙", "丙"].enumerated() { cache.insert(n, bytes: 10, for: key) }
        XCTAssertEqual(cache.bytes, 30, "正好放满，一张都不丢")
        XCTAssertEqual(cache.count, 3)
        XCTAssertEqual(cache.value(for: "甲"), 0)
        cache.insert(3, bytes: 15, for: "丁")
        XCTAssertNil(cache.value(for: "乙"), "刚用过的是甲，最久没用的是乙")
        XCTAssertNil(cache.value(for: "丙"), "丢一张还放不下，接着丢")
        XCTAssertEqual(cache.value(for: "甲"), 0)
        XCTAssertEqual(cache.value(for: "丁"), 3)
        XCTAssertEqual(cache.bytes, 25)
    }

    func testANewOneReplacesTheOldOneForTheSameKey() {
        var cache = ByteCappedCache<String, Int>(capacity: 30)
        cache.insert(1, bytes: 20, for: "甲")
        cache.insert(2, bytes: 5, for: "乙")
        cache.insert(3, bytes: 25, for: "甲")
        XCTAssertEqual(cache.value(for: "甲"), 3)
        XCTAssertEqual(cache.value(for: "乙"), 2, "旧的先腾出来，放得下，不用挤走别的")
        XCTAssertEqual(cache.bytes, 30)
    }

    /// 自己就超过上限的不收，别的照旧；同一个键的旧东西已经过时，也不能留着。
    func testOneThatCanNeverFitIsNotKept() {
        var cache = ByteCappedCache<String, Int>(capacity: 30)
        cache.insert(1, bytes: 10, for: "甲")
        cache.insert(2, bytes: 10, for: "乙")
        cache.insert(3, bytes: 31, for: "甲")
        XCTAssertNil(cache.value(for: "甲"))
        XCTAssertEqual(cache.value(for: "乙"), 2)
        XCTAssertEqual(cache.bytes, 10)
    }

    func testRemoving() {
        var cache = ByteCappedCache<String, Int>(capacity: 30)
        for (n, key) in ["云端/甲", "本机/乙", "云端/丙"].enumerated() { cache.insert(n, bytes: 10, for: key) }
        cache.removeAll { $0.hasPrefix("云端/") }
        XCTAssertEqual(cache.count, 1)
        XCTAssertEqual(cache.bytes, 10)
        XCTAssertEqual(cache.value(for: "本机/乙"), 1)
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(cache.bytes, 0)
    }
}
