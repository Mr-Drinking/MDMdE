// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class FuzzyMatchTests: XCTestCase {
    /// 分数和对上的位置，跟 VS Code 的源码跑出来的一样（scripts/gen-fuzzy-fixtures.mjs）。
    func testScoresMatchVSCode() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "fuzzy-cases", withExtension: "json", subdirectory: "Fixtures"))
        let groups = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: [[Any]]])
        for (group, startsAnywhere) in [("strict", false), ("weak", true)] {
            let cases = try XCTUnwrap(groups[group])
            XCTAssertGreaterThan(cases.count { $0.count == 4 }, 300, "对得上的不能太少")
            for one in cases {
                let typed = try XCTUnwrap(one[0] as? String), name = try XCTUnwrap(one[1] as? String)
                let match = FuzzyMatch(typed, in: name, startsAnywhere: startsAnywhere)
                XCTAssertEqual(match?.score, one.count == 4 ? one[2] as? Int : nil, "\(group)：\(typed) → \(name)")
                XCTAssertEqual(match?.positions, one.count == 4 ? one[3] as? [Int] : nil, "\(group)：\(typed) → \(name)")
            }
        }
    }

    /// 小写比大写长的字（İ）不让后面的位置错开，也不会越界。
    func testLettersWhoseLowercaseIsLonger() {
        XCTAssertEqual(FuzzyMatch("b", in: "İİ-b")?.positions, [3])
        XCTAssertEqual(FuzzyMatch("İİ", in: "İİ")?.positions, [0, 1])
        XCTAssertNil(FuzzyMatch("", in: "a"))
        XCTAssertNil(FuzzyMatch("a", in: ""))
    }
}
