// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest

final class PreviewModeTests: XCTestCase {
    func testAlternativesExcludeWhatTappingWouldOpen() {
        XCTAssertEqual(PreviewMode.auto.alternatives(allowsSplit: true), [.inPlace, .newTab])
        XCTAssertEqual(PreviewMode.auto.alternatives(allowsSplit: false), [.newTab])
        XCTAssertEqual(PreviewMode.split.alternatives(allowsSplit: false), [.newTab])
        XCTAssertEqual(PreviewMode.inPlace.alternatives(allowsSplit: true), [.split, .newTab])
        XCTAssertEqual(PreviewMode.newTab.alternatives(allowsSplit: false), [.inPlace])
        XCTAssertEqual(PreviewMode.newTab.alternatives(allowsSplit: true), [.inPlace, .split])
    }

    func testLegacySettingAndRawValueRoundTrip() throws {
        let legacy = Data("\"并排预览（宽屏）\"".utf8)
        XCTAssertEqual(try JSONDecoder().decode(PreviewMode.self, from: legacy), .split)
        for mode in PreviewMode.allCases {
            let stored = try JSONEncoder().encode(mode)
            XCTAssertEqual(try JSONDecoder().decode(PreviewMode.self, from: stored), mode)
        }
    }
}
