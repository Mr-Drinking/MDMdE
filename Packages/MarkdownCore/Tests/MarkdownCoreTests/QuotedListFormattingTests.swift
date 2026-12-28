// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest

final class QuotedListFormattingTests: XCTestCase {
    func testMissingDocumentsNoticeDeduplicatesSortsAndCounts() {
        XCTAssertNil(QuotedListFormatting.missingDocuments([]))
        XCTAssertEqual(
            QuotedListFormatting.missingDocuments(["没了.md"]),
            "找不到上次打开的“没了.md”，可能已被移动或删除"
        )
        XCTAssertEqual(
            QuotedListFormatting.missingDocuments(["没了.md", "没了.md"]),
            "找不到上次打开的“没了.md”，可能已被移动或删除"
        )
        XCTAssertEqual(
            QuotedListFormatting.missingDocuments(["乙.md", "甲.md"]),
            "找不到上次打开的“乙.md”和“甲.md”，可能已被移动或删除"
        )
        XCTAssertEqual(
            QuotedListFormatting.missingDocuments(["c.md", "a.md", "b.md", "a.md"]),
            "找不到上次打开的“a.md”“b.md”等3篇文稿，可能已被移动或删除"
        )
        XCTAssertEqual(
            QuotedListFormatting.missingDocuments(["d.md", "c.md", "b.md", "a.md"]),
            "找不到上次打开的“a.md”“b.md”等4篇文稿，可能已被移动或删除"
        )
    }
}
