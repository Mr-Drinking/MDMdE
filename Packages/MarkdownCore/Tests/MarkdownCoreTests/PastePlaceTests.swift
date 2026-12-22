// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
@testable import MarkdownCore
import XCTest

final class PastePlaceTests: XCTestCase {
    private func moved(_ place: NSRange, _ old: NSRange, _ length: Int, after earlier: Bool = false) -> NSRange {
        var result = PastePlace(place)
        result.textDidChange(replacing: old, with: length, isEarlierPaste: earlier)
        return result.range
    }

    func testCaretFollowsEditsBeforeItOnly() {
        let caret = NSRange(location: 4, length: 0)
        XCTAssertEqual(moved(caret, NSRange(location: 4, length: 0), 2), caret, "接着写的字排在链接后面")
        XCTAssertEqual(moved(caret, NSRange(location: 6, length: 2), 0), caret, "后面的增删不动它")
        XCTAssertEqual(moved(caret, NSRange(location: 4, length: 3), 1), caret, "从光标往后替换")
        XCTAssertEqual(moved(caret, NSRange(location: 1, length: 0), 3), NSRange(location: 7, length: 0), "前面多了字")
        XCTAssertEqual(moved(caret, NSRange(location: 2, length: 2), 0), NSRange(location: 2, length: 0), "退格删到光标")
        XCTAssertEqual(moved(caret, NSRange(location: 2, length: 5), 1), NSRange(location: 3, length: 0), "连同周围一起换掉")
        XCTAssertEqual(moved(caret, NSRange(location: 0, length: 9), 0), NSRange(location: 0, length: 0), "整篇删光")
    }

    func testSelectionIsGivenUpOnceItsTextChanges() {
        let selection = NSRange(location: 2, length: 3)
        XCTAssertEqual(moved(selection, NSRange(location: 2, length: 0), 1), NSRange(location: 3, length: 3), "紧挨着前面插入")
        XCTAssertEqual(moved(selection, NSRange(location: 5, length: 0), 1), selection, "紧挨着后面插入")
        XCTAssertEqual(moved(selection, NSRange(location: 0, length: 2), 0), NSRange(location: 0, length: 3), "删掉前面的")
        XCTAssertEqual(moved(selection, NSRange(location: 2, length: 3), 2), NSRange(location: 4, length: 0), "选中的字被换掉了")
        XCTAssertEqual(moved(selection, NSRange(location: 3, length: 1), 1), NSRange(location: 4, length: 0), "改了中间一个字")
        XCTAssertEqual(moved(selection, NSRange(location: 4, length: 4), 0), NSRange(location: 4, length: 0), "删掉后半截")
    }

    func testLaterPasteAtTheSamePlaceGoesAfterTheEarlierOne() {
        let caret = NSRange(location: 4, length: 0)
        XCTAssertEqual(moved(caret, caret, 16, after: true), NSRange(location: 20, length: 0))
        XCTAssertEqual(moved(caret, NSRange(location: 6, length: 0), 16, after: true), caret, "先粘贴的插在后面，不推它")
        let selection = NSRange(location: 4, length: 2)
        XCTAssertEqual(moved(selection, selection, 16, after: true), NSRange(location: 20, length: 0), "都是对着同一段选中的字粘贴的")
    }
}
