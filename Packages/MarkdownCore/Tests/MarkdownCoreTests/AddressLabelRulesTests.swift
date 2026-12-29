// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class AddressLabelRulesTests: XCTestCase {
    /// 一行里的东西。文件名、目录给的是截短时各档的宽度，从窄到宽，最后一档是完整的。
    private struct Line {
        var icon = 16.0
        var name: [Double]
        var folder: [Double] = []

        /// 照系统文字的样子量：整个字整个字地截，少给 0.0002 点以内不截。目录给的和量到的都乘过 `fraction`（`CollapsingWidth`）。
        func row(in width: Double, expanded: Double? = nil, fraction: Double = 1) -> AddressLabelRules.Layout {
            func fit(_ stops: [Double], in limit: Double) -> Double { stops.last { $0 <= limit + 0.0002 } ?? 0 }
            return AddressLabelRules.layout(
                availableWidth: width, expandedWidth: expanded, iconWidth: icon, nameWidth: name.last!, nameHeight: 18,
                folderWidth: folder.last.map { $0 * fraction }, folderFraction: fraction,
                fitFolder: { min(fit(folder, in: $0 / fraction) * fraction, $0) }, fitName: { fit(name, in: $0) }
            )
        }
    }

    /// 像系统那样排两遍：先按能给的宽度，再拿算出的总宽。两遍要一样，不然看得见的字会偏。返回第一遍。
    @discardableResult
    private func settle(_ line: Line, in width: Double, at number: UInt = #line) -> AddressLabelRules.Layout {
        let first = line.row(in: width), second = line.row(in: first.totalWidth)
        XCTAssertEqual(second.folderWidth, first.folderWidth, accuracy: 1e-9, "目录变了：\(line)，宽 \(width)", line: number)
        XCTAssertEqual(second.nameWidth, first.nameWidth, accuracy: 1e-9, "文件名变了：\(line)，宽 \(width)", line: number)
        return first
    }

    /// 完整放得下的目录照写，再短也写。宽度是在 3x 屏上量的，单位是像素。
    /// 头两行拿总宽再排时，剩给目录的比它自己少约 1e-14：设置里「附件/」不见了、整行偏左，就是这样来的。
    func testFolderThatFitsStays() {
        let pixel = 1.0 / 3
        for (text, icon, folder, name) in [
            ("附件/Local:斟酌笔记", 48, 108, 307), ("Sub/README.md", 43, 94, 270), ("a/今天.md", 43, 38, 172), ("关于斟酌/法律信息", 48, 198, 179),
        ] as [(String, Double, Double, Double)] {
            let row = settle(Line(icon: icon * pixel, name: [name * pixel], folder: [folder * pixel]), in: 384)
            XCTAssertEqual(row.folderWidth, folder * pixel, text)
            XCTAssertEqual(row.nameWidth, name * pixel, text)
        }
    }

    /// 放不下的目录截掉开头。截完不够「…」和两个字（行高 18 时是 43.2）的整个不写，不管是本来就不够，还是截完才不够。
    func testFolderTooShortToReadIsLeftOut() {
        let line = Line(name: [280], folder: [17, 32, 47, 62, 77, 200])
        for (room, shown) in [(50, 47), (47, 47), (44, 0), (30, 0)] as [(Double, Double)] {
            XCTAssertEqual(settle(line, in: 22 + 280 + room).folderWidth, shown, "剩 \(room) 点")
        }
        XCTAssertEqual(settle(Line(name: [280], folder: [21, 36]), in: 22 + 280 + 30).folderWidth, 0, "短目录放不下，也不截着写")
    }

    /// 文件名自己都放不下时不写目录，文件名截掉开头。
    func testNameComesFirst() {
        let row = settle(Line(name: [80, 160, 240, 318, 420], folder: [21, 36]), in: 346)
        XCTAssertEqual(row.folderWidth, 0)
        XCTAssertEqual(row.nameWidth, 318)
    }

    /// 收起的途中，目录写哪几个字照展开时的宽度定，字不增不减，只是占的宽度跟着收窄。
    func testCollapsingKeepsTheSameWords() {
        // 展开时剩给目录 104 点：放得下 92 那一档，104.3 那一档差一点
        let line = Line(name: [180, 220], folder: [32, 47, 92, 104.3, 180])
        XCTAssertEqual(settle(line, in: 346).folderWidth, 92)
        for fraction in [0.99, 0.7, 0.35, 0.05] {
            // 胶囊收到这时候，正好只放得下这么宽
            let row = line.row(in: 22 + 92 * fraction + 220, expanded: 346, fraction: fraction)
            XCTAssertEqual(row.folderWidth, 92 * fraction, accuracy: 1e-9, "目录留 \(fraction)")
            XCTAssertEqual(row.nameWidth, 220)
        }
        // 收完只剩图标和文件名。给的宽度乘过缩放比又除回来，差不到半点不截
        let collapsed = line.row(in: 22 + 220 - 0.3, expanded: 346, fraction: 0)
        XCTAssertEqual(collapsed.folderWidth, 0)
        XCTAssertEqual(collapsed.nameWidth, 220)
    }

    /// 长长短短凑在一起，在 2x、3x 屏上排两遍都一样；不超出给的宽度，目录完整放得下就一定写全。
    func testEveryCombinationSettles() {
        for pixel in [1.0 / 3, 1.0 / 2] {
            let folders = [36, 64, 103, 108, 130, 141, 198, 360, 600].map { $0 * pixel }
            let names = [90, 182, 262, 307, 542, 840, 1080].map { $0 * pixel }
            for icon in [43, 46, 48].map({ $0 * pixel }) {
                for (f, n) in (0...folders.count).flatMap({ f in (1...names.count).map { (f, $0) } }) {
                    let line = Line(icon: icon, name: Array(names.prefix(n)), folder: Array(folders.prefix(f)))
                    let whole = icon + 6 + names[n - 1] + (line.folder.last ?? 0)
                    for width in Array(stride(from: 120.0, through: 480, by: 7)) + [whole, .infinity] {
                        let row = settle(line, in: width)
                        XCTAssertLessThanOrEqual(row.totalWidth, width + 0.5, "超出去了：\(line)，宽 \(width)")
                        if width >= whole { XCTAssertEqual(row.folderWidth, line.folder.last ?? 0, "放得下却没写全：\(line)，宽 \(width)") }
                    }
                }
            }
        }
    }
}
