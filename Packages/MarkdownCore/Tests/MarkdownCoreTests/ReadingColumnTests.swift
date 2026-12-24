// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class ReadingColumnTests: XCTestCase {
    /// iOS 27.3 上 17 号系统字体里一个汉字的宽度。
    private let han = 16.851

    private func column(_ width: Double, maxWidth: Double = 700, margin: Double = 16, gutter: Double = 0, character: Double? = nil, scale: Double = 3) -> ReadingColumn {
        ReadingColumn(width: width, maxWidth: maxWidth, margin: margin, gutter: gutter, padding: 5, characterWidth: character ?? han, scale: scale)
    }

    /// 一行排满汉字以后，右边比左边多空出多少。
    private func difference(_ column: ReadingColumn, width: Double, character: Double) -> Double {
        let line = width - column.leading - column.trailing - 10
        let text = (line / character).rounded(.down) * character
        return line - text + column.trailing - column.leading
    }

    /// 各种手机、iPad 的宽度，各种字号：两边一样宽，差不到一个点；每行的字数和不平分时一样。
    func testBothSidesAreEquallyWide() {
        for scale in [2.0, 3] {
            for width in stride(from: 320.0, through: 1400, by: 7) {
                for character in [12.9, 14.88, 16.851, 18.83, 23.8, 30.35] {
                    let column = column(width, character: character, scale: scale)
                    XCTAssertLessThan(abs(difference(column, width: width, character: character)), 1, "宽\(width)，字宽\(character)")
                    let plain = min(width - 32, 700) - 10, line = width - column.leading - column.trailing - 10
                    XCTAssertEqual((line / character).rounded(.down), ((plain - 0.01) / character).rounded(.down), "宽\(width)，字宽\(character)")
                    XCTAssertGreaterThanOrEqual(min(column.leading, column.trailing), 16 - 1 / scale)
                }
            }
        }
    }

    func testWideScreensKeepTheLineLength() {
        let column = column(1194, scale: 2)
        XCTAssertEqual(column.leading, column.trailing)
        XCTAssertLessThanOrEqual(1194 - column.leading - column.trailing, 700)
        XCTAssertGreaterThan(1194 - column.leading - column.trailing, 700 - han - 1)
    }

    /// 显示行号时一样有上限。空白放得下行号的，开关行号正文不挪。
    func testLineNumbersHangInTheMargin() {
        let plain = column(1194, margin: 8), numbered = column(1194, margin: 8, gutter: 45)
        XCTAssertEqual(numbered.leading, plain.leading)
        XCTAssertEqual(numbered.trailing, plain.trailing)
        XCTAssertFalse(numbered.isGutterAtEdge)
    }

    /// 空白不够放行号，正文往右让，总宽仍不超过上限。
    func testLineNumbersPushTheTextWhenThereIsNoRoom() {
        for width in [375.0, 402, 712, 760] {
            let column = column(width, margin: 8, gutter: 45)
            XCTAssertTrue(column.isGutterAtEdge)
            XCTAssertGreaterThanOrEqual(column.leading, 45 - 1.0 / 3)
            XCTAssertGreaterThanOrEqual(column.trailing, 8 - 1.0 / 3)
            XCTAssertLessThanOrEqual(width - column.leading - column.trailing, 700 + 1)
        }
    }

    /// 文末总露得出底栏、键盘上面，没有它们时也不贴着底边。
    func testSpaceAfterEndClearsWhateverCoversThePage() {
        XCTAssertEqual(ReadingColumn.spaceAfterEnd(chrome: 40, covered: 0), 140)
        XCTAssertGreaterThan(ReadingColumn.spaceAfterEnd(chrome: 150, covered: 0), 150)
        XCTAssertGreaterThan(ReadingColumn.spaceAfterEnd(chrome: 40, covered: 330), 330)
    }

    /// 还没拿到真实尺寸、窄得一个字都放不下，也给得出数。
    func testTooNarrowForACharacter() {
        let column = column(40)
        XCTAssertEqual(column.leading, 16)
        XCTAssertEqual(column.trailing, 16)
    }
}
