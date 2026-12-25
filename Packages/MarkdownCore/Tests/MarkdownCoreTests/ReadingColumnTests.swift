// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class ReadingColumnTests: XCTestCase {
    /// iOS 27.3 上 17 号系统字体里一个汉字的宽度，和夹在汉字中间的逗号比它宽多少。
    private let han = 16.851, excess = 0.232
    private let padding = 5.0

    private func column(
        _ width: Double, maxWidth: Double = 700, margin: Double = 11, gutter: Double = 0,
        character: Double? = nil, excess: Double? = nil, scale: Double = 3
    ) -> ReadingColumn {
        ReadingColumn(
            width: width, maxWidth: maxWidth, margin: margin, gutter: gutter, padding: padding,
            characterWidth: character ?? han, punctuationExcess: excess ?? self.excess, scale: scale
        )
    }

    /// 各种字号的汉字宽度，和逗号多出来的宽度（iOS 27.3：12～19 号多 1.4%，21 号起多 3.2%）。
    private let sizes = [(11.918, 0.014), (13.891, 0.014), (16.851, 0.014), (18.834, 0.014), (20.053, 0.031), (23.802, 0.032), (30.346, 0.032)]

    /// 排满汉字的一行，左右两边到屏幕边一样宽，都不少于 16 点；放得下几个字就是几个，不会还能再放一个。
    func testTheGridSitsInTheMiddle() {
        for scale in [2.0, 3] {
            for width in stride(from: 320.0, through: 1400, by: 1) {
                for (character, share) in sizes {
                    let column = column(width, character: character, excess: character * share, scale: scale)
                    let left = column.leading + padding, right = width - left - column.gridWidth
                    XCTAssertEqual(left, right, accuracy: 1 / scale + 0.001, "宽\(width)，字宽\(character)")
                    XCTAssertGreaterThanOrEqual(min(left, right), 16 - 0.5 / scale - 0.001, "宽\(width)，字宽\(character)")
                    let characters = column.gridWidth / character
                    XCTAssertEqual(characters, characters.rounded(), accuracy: 0.001)
                    XCTAssertGreaterThan((characters + 1) * character, min(width - 32, 690), "宽\(width)，字宽\(character)，还放得下一个")
                }
            }
        }
    }

    /// 夹着标点的一行也排得满：四个字里有一个逗号，总宽仍放得进文字容器。也只多留这一点，放不下再多一个字。
    func testPunctuationDoesNotPushACharacterOut() {
        for width in stride(from: 320.0, through: 1400, by: 1) {
            for (character, share) in sizes {
                let column = column(width, character: character, excess: character * share)
                let room = width - column.leading - column.trailing - 2 * padding - column.gridWidth
                let commas = (column.gridWidth / character / 4).rounded(.down)
                XCTAssertGreaterThan(room, commas * character * share, "宽\(width)，字宽\(character)")
                XCTAssertLessThan(room, character / 2, "宽\(width)，字宽\(character)")
            }
        }
    }

    func testWideScreensKeepTheLineLength() {
        let column = column(1194, scale: 2)
        XCTAssertLessThanOrEqual(column.gridWidth, 690)
        XCTAssertGreaterThan(column.gridWidth, 690 - han)
    }

    /// 显示行号时一样有上限。空白放得下行号的，开关行号正文不挪。
    func testLineNumbersHangInTheMargin() {
        let plain = column(1194), numbered = column(1194, margin: 8, gutter: 45)
        XCTAssertEqual(numbered.leading, plain.leading)
        XCTAssertEqual(numbered.trailing, plain.trailing)
        XCTAssertFalse(numbered.isGutterAtEdge)
    }

    /// 空白不够放行号，正文往右让：到行号栏和到屏幕边一样宽，总宽仍不超过上限。
    func testLineNumbersPushTheTextWhenThereIsNoRoom() {
        for width in [375.0, 402, 712, 760] {
            let column = column(width, margin: 8, gutter: 45)
            XCTAssertTrue(column.isGutterAtEdge)
            let left = column.leading + padding - 37, right = width - column.leading - padding - column.gridWidth
            XCTAssertGreaterThanOrEqual(left, 13 - 1.0 / 3)
            if width < 745 { XCTAssertEqual(left, right, accuracy: 0.5) }
            XCTAssertLessThanOrEqual(column.gridWidth, 690)
        }
    }

    /// 代码块的灰底比字宽出一圈，两边离屏幕边（贴着边的行号栏）一样远，都不少于 8 点；代码再长也不伸出灰底。
    /// 「正文宽度」选「铺满」、字号大时一行的字最多，给标点留的地方也最宽。
    func testCodeBlocksStayOffTheEdges() {
        for width in stride(from: 320.0, through: 1400, by: 1) {
            for (character, share) in sizes {
                for (maxWidth, gutter) in [(700.0, 0.0), (700, 45), (2000, 0), (2000, 45)] {
                    let column = column(width, maxWidth: maxWidth, margin: gutter > 0 ? 8 : 11, gutter: gutter, character: character, excess: character * share)
                    let what = "宽\(width)，最宽\(maxWidth)，字宽\(character)，行号\(gutter)"
                    let start = column.leading + padding - column.blockOutset, end = start + column.gridWidth + 2 * column.blockOutset
                    let left = start - (column.isGutterAtEdge ? gutter - 8 : 0), right = width - end
                    // 宽到有上限、空白又还不够挂行号的那一小段，多出来的都在右边
                    if !(column.isGutterAtEdge && width > maxWidth + gutter + 8) { XCTAssertEqual(left, right, accuracy: 0.5, what) }
                    XCTAssertGreaterThanOrEqual(min(left, right), 8 - 0.4, what)
                    XCTAssertGreaterThanOrEqual(column.blockOutset, 4.6, "\(what)，字离灰底的边太近")
                    XCTAssertLessThan(width - column.trailing - padding, end - 1.6, "\(what)，代码伸出了灰底")
                }
            }
        }
        XCTAssertEqual(column(1194).blockOutset, 13)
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
        XCTAssertEqual(column.leading, 11)
        XCTAssertEqual(column.gridWidth, 8)
    }
}
