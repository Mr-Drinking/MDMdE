// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 编号列表：同一个列表里各项的正文从同一条竖线开始，照最宽的编号留位置，窄的整项往右挪（ADR-002「编号列表」）。
/// 挪多少由样式模块量字算出来，这里照它的算法，用假的字宽算。
final class NumberedListTests: XCTestCase {
    /// 一种字体：数字、空格、别的字各多宽，制表位隔多远。
    private struct Font {
        var digit = 1, space = 1, other = 1, tab = 4

        func width(_ text: some StringProtocol) -> Int {
            text.unicodeScalars.reduce(0) { width, scalar in
                switch scalar {
                case "0"..."9": width + digit
                case " ": width + space
                case "\t": (width / tab + 1) * tab
                default: width + other
                }
            }
        }

        func width(_ gap: NumberGap) -> Int { gap.widest.map(width).max()! - width(gap.prefix) }

        func shift(_ parsed: ParsedParagraph) -> Int { parsed.numberGaps.reduce(0) { $0 + width($1) } }

        /// 屏幕上看到的样子，让出来的格子画成 `·`：在行首，列表外面有引用的在那一层的 `>` 后面。
        func picture(_ line: String, _ parsed: ParsedParagraph) -> String {
            let quotes = parsed.containerMarkers.filter { $0.kind == .quote }, shown = NSMutableString(string: line)
            let places = parsed.numberGaps.map { gap in (quotes.prefix(gap.quotes).last.map { NSMaxRange($0.range) } ?? 0, width(gap)) }
            for (place, count) in places.sorted(by: { $0.0 > $1.0 }) { shown.insert(String(repeating: "·", count: count), at: place) }
            return shown as String
        }
    }

    /// 每一行怎么显示。
    private func paragraphs(_ text: String) -> [(line: String, parsed: ParsedParagraph)] {
        var index = ParagraphIndex(text: text)
        let starts = index.lineIndex.lineStarts, source = text as NSString
        return starts.indices.map { line in
            let range = NSRange(location: starts[line], length: (line + 1 < starts.count ? starts[line + 1] : source.length) - starts[line])
            let words = source.substring(with: range)
            return (words.trimmingCharacters(in: .newlines), index.parsedParagraph(text: words, at: range.location))
        }
    }

    /// 屏幕上看到的样子，一个字占一格，去掉 `·` 就是源码。
    func testNumbersLineUp() {
        for (what, picture) in [
            ("一位和两位", ["·8. 甲", "·9. 乙", "10. 丙", "11. 丁"]),
            ("跨到三位", ["··9. 甲", "·10. 乙", "·99. 丙", "100. 丁"]),
            ("都是一位", ["1. 甲", "2. 乙", "3. 丙"]),
            ("源码里没照顺序写", ["10. 甲", "·1. 乙", "·1. 丙"]),
            ("括号", ["·9) 甲", "10) 乙"]),
            ("点换成括号是另一个列表", ["·9. 甲", "10. 乙", "1) 丙", "2) 丁"]),
            ("隔着正文是另一个列表", ["9. 甲", "", "正文", "", "10. 乙"]),
            ("项目符号不动", ["- 甲", "* 乙", "- [ ] 丙", "  - 丁"]),
            // 这一项里的每一行一起挪，里外的相对位置不变。空行没有字，光标还在最左边
            ("一项里的别的内容", [
                "·9. 甲", "·接着上一行", "", "·   又一段", "·   - 子项", "·     子项的下一行", "·   > 引用", "·   ```", "·   代码", "·   ```", "", "·   | 表 | 格 |", "·   | -- | -- |",
                "10. 乙", "    后面还有",
            ]),
            ("套着的几层加起来", ["·9. 甲", "··   1. 一", "··      接着", "·   10. 二", "·       接着", "10. 乙", "·    1. 一", "    10. 二"]),
            ("只有里面的要挪", ["1. 甲", "·   1. 一", "   10. 二", "2. 乙"]),
            ("中间隔着项目符号", ["·9. 甲", "·   - 子项", "··     1. 一", "·     10. 二", "10. 乙"]),
            // 列表外面的 `>` 不动，竖着一条线。没写 `>` 的那一行没有地方让，整行挪
            ("引用里", [">· 9. 甲", ">· 接着", ">·", "> 10. 乙", "", "9. 丙"]),
            ("引用里接着写，没有大于号", [">· 9. 甲", "·接着", "> 10. 乙"]),
            ("两层引用里接着写，少一个大于号", ["> >· 9. 甲", ">· 接着", "> > 10. 乙"]),
            ("引用在列表里面", ["·9. > 甲", "·   > 乙", "10. 丙"]),
            ("引用里的列表里还有引用", [">· 9. 甲", ">·", ">·    >· 1. 一", ">·    > 10. 二", "> 10. 乙"]),
            // 行首、编号后面多打了空格，正文照样在一条线上
            ("空格多少不一样", [" 8. 甲", "9.  乙", "10. 丙", "·7. 丁"]),
            ("最宽的是空格多的那一项", ["··1. 甲", "2.   乙", "·10. 丙"]),
            // 打到一半：点打完、空格还没打，已经在它该在的地方
            ("还没有字的一项", ["·9. 甲", "10."]), ("后面空着一截", ["·9. 甲", "10.   "]),
            ("缩进代码只有一个空格算编号的", ["·9.      代码", "10. 乙"]),
            // 编号照正文的字体画，标题、代码也一样
            ("写在编号后面的标题和代码", ["·9. # 题", "10. ```", "    代码", "    ```", "·7. ---"]),
            ("待办从方框对齐", ["·9. [ ] 甲", "10. [x] 乙", "·8. 丙"]),
            ("外面的标记写在同一行", ["[^a]: 9. 甲", "·    10. 乙"]),
        ] {
            let text = picture.map { $0.replacingOccurrences(of: "·", with: "") }.joined(separator: "\n"), font = Font()
            XCTAssertEqual(paragraphs(text).map { font.picture($0.line, $0.parsed) }, picture, what)
        }
    }

    /// 不管用什么字体、随便怎么套，同一个列表里各项的正文都从同一处开始，一项里的各行挪得一样多。
    func testEveryItemStartsAtTheSamePlaceInAnyFont() {
        var compared = 0
        for seed in UInt64(1)...300 {
            var random = SeededGenerator(seed: seed)
            // 多放几行编号，才凑得成列表
            let numbers = ["1. 甲\n", "2.  乙\n", "10. 丙\n", " 3.\t丁\n", "   100. 戊\n", "    7. 己\n", "\t12. 庚\n", "> 1. 辛\n", ">10. 壬\n", "1. 2. 癸\n", "9.\n", "\n"]
            let text = RandomMarkdown.document(using: &random) + (0..<8).map { _ in
                Int.random(in: 0..<4, using: &random) > 0 ? numbers.randomElement(using: &random)! : RandomMarkdown.line(of: ["乙"], using: &random)
            }.joined()
            let units = text.utf16Units, document = BlockDocument(units: units), shown = paragraphs(text)
            var markers = document.markers.filter { $0.kind == .list }[...], lists: [Int: [BlockMarker]] = [:], owner = [Int](repeating: -1, count: shown.count)
            for (index, block) in document.blocks.enumerated() where block.kind == .listItem {
                let marker = markers.removeFirst(), list = document.blocks[..<index].lastIndex { $0.level == block.level - 1 }!
                guard case .orderedList = document.blocks[list].kind else { continue }
                lists[list, default: []].append(marker)
                for line in block.start..<block.end { owner[line] = marker.start }
            }
            for font in [Font(), Font(digit: 10, space: 4, other: 5, tab: 28), Font(digit: 3, space: 7, other: 2, tab: 5)] {
                for items in lists.values {
                    // 同一行右边还有编号的，那一行归右边那个列表对齐
                    let places = items.filter { owner[$0.line] == $0.start }.map { marker in
                        // 编号写到行尾的，当它后面空着一格
                        let line = shown[marker.line].line.utf16, prefix = line.prefix(marker.content - document.lineStarts[marker.line])
                        return font.shift(shown[marker.line].parsed) + font.width(String(decoding: prefix, as: UTF16.self) + (marker.end - document.lineStarts[marker.line] == line.count ? " " : ""))
                    }
                    if places.count > 1 { compared += 1 }
                    XCTAssertEqual(Set(places).count, places.isEmpty ? 0 : 1, "种子 \(seed)，正文从 \(places) 开始：\(text.debugDescription)")
                    for marker in items where owner[marker.line] == marker.start {
                        for line in shown.indices where owner[line] == marker.start && !document.isBlank(line) {
                            XCTAssertEqual(font.shift(shown[line].parsed), font.shift(shown[marker.line].parsed), "种子 \(seed) 第 \(line) 行：\(text.debugDescription)")
                        }
                    }
                }
                for line in shown.indices where owner[line] < 0 { XCTAssertEqual(shown[line].parsed.numberGaps, [], "种子 \(seed) 第 \(line) 行不在编号列表里") }
            }
        }
        XCTAssertGreaterThan(compared, 100, "没有凑成几个列表，等于没测")
    }

    /// 每打一个字都要重算一遍：几万项的列表、套了许多层的、一项底下几万行的，都不能越长越慢。
    func testLongListsAreNotSlow() {
        let items = (1...20_000).map { "\($0). 甲\n" }.joined(), deep = (0..<60).map { String(repeating: "   ", count: $0) + "1. 甲\n" }.joined()
        for text in [items, String(repeating: deep, count: 100), "9. 甲\n" + String(repeating: "   接着\n", count: 20_000) + "10. 乙"] {
            let start = ContinuousClock.now
            _ = ParagraphIndex(text: text)
            XCTAssertLessThan(start.duration(to: .now), .seconds(1), "\(text.prefix(20))")
        }
    }
}
