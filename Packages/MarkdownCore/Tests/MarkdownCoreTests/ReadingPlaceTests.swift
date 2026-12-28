// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

// MARK: - 看到哪儿：存下来的位置，正文在别处改过以后跟着挪

final class ReadingPlaceTests: XCTestCase {
    /// 有的没记第几行（那一篇只留着光标），和别的混在一张表里也都读得出。读不出一条，整张表就全丢了。
    func testPlacesWithoutALineReadWithTheOthers() throws {
        let saved = Data(#"{"甲.md":{"caretOffset":3,"scrollY":120.5},"乙.md":{"caretOffset":7,"topLine":41.25,"previewLine":60}}"#.utf8)
        let read = try JSONDecoder().decode([String: SavedViewportSnapshot].self, from: saved)
        XCTAssertEqual(read, [
            "甲.md": SavedViewportSnapshot(caretOffset: 3), "乙.md": SavedViewportSnapshot(caretOffset: 7, topLine: 41.25, previewLine: 60),
        ])
        XCTAssertEqual(try JSONDecoder().decode([String: SavedViewportSnapshot].self, from: JSONEncoder().encode(read)), read)
    }

    /// 混进认不出的（路径是别的写法，位置写坏了），只丢那一条；整份读不出的当成没有。
    func testUnknownPlacesOnlyDropThemselves() {
        let saved = Data(#"{"Local://甲.md":{"caretOffset":3},"乙.md":{"caretOffset":7},"Local://丙.md":{"caretOffset":"多"},"Local://丁.md":null,"iCloud://戊.md":{"caretOffset":9,"topLine":2}}"#.utf8)
        XCTAssertEqual(SavedViewportSnapshot.records(from: saved), [
            "甲.md": SavedViewportSnapshot(caretOffset: 3), "iCloud://戊.md": SavedViewportSnapshot(caretOffset: 9, topLine: 2),
        ])
        for broken in ["", "[]", "甲"] { XCTAssertEqual(SavedViewportSnapshot.records(from: Data(broken.utf8)), [:]) }
    }

    /// JSON 存不了无穷和非数，有一条就整张表都写不出去。
    func testUnusableLinesAreNotStored() throws {
        let place = SavedViewportSnapshot(caretOffset: 0, topLine: .infinity, previewLine: .nan)
        XCTAssertNil(place.topLine)
        XCTAssertNil(place.previewLine)
        XCTAssertNoThrow(try JSONEncoder().encode(["甲.md": place]))
    }

    func testFindsTheChangedPart() throws {
        /// 照算出来的改动把旧文改一遍，要得到新文；改动不能比真正改的大。
        func check(_ old: String, _ new: String, changed: Int, line: UInt = #line) throws {
            let edit = try XCTUnwrap(TextEdit(from: old, to: new), line: line)
            let replacement = (new as NSString).substring(with: edit.range)
            XCTAssertEqual((old as NSString).replacingCharacters(in: edit.oldRange, with: replacement), new, line: line)
            XCTAssertEqual(edit.range.length + edit.oldRange.length, changed, line: line)
            XCTAssertFalse(replacement.unicodeScalars.contains("\u{FFFD}"), "代理对从中间切开了", line: line)
        }
        XCTAssertNil(TextEdit(from: "一样", to: "一样"))
        XCTAssertNil(TextEdit(from: "", to: ""))
        try check("", "新", changed: 1)
        try check("旧", "", changed: 1)
        try check("甲乙丙", "甲丙", changed: 1)
        try check("甲丙", "甲乙丙", changed: 1)
        try check("甲甲", "甲甲甲", changed: 1)
        try check("前中后", "前改了后", changed: 3)
        // 这两个 emoji 头一个代理相同，那两个末一个代理相同
        try check("前😀后", "前😁后", changed: 4)
        try check("前\u{1F600}后", "前\u{1F200}后", changed: 4)
    }

    private static let hundred = (0..<100).map { "第\($0)行" }

    /// 前面多了几行、少了几行，行号跟着挪，还指着同一段文字；改动在后面的不动。
    func testLinesFollowTheText() {
        func moved(_ line: Double, _ change: (inout [String]) -> Void) -> Double {
            var lines = Self.hundred
            change(&lines)
            return PlaceFollower(from: Self.hundred.joined(separator: "\n"), to: lines.joined(separator: "\n")).line(line)
        }
        XCTAssertEqual(moved(50.25) { $0.insert(contentsOf: ["新一", "新二"], at: 10) }, 52.25)
        XCTAssertEqual(moved(50.25) { $0.removeSubrange(10..<13) }, 47.25)
        XCTAssertEqual(moved(50.25) { $0.insert("新", at: 50) }, 51.25, "正好插在这一行前面")
        XCTAssertEqual(moved(50.25) { $0.insert("新", at: 51) }, 50.25)
        XCTAssertEqual(moved(50.25) { $0.append("新") }, 50.25)
        XCTAssertEqual(moved(50.25) { $0[3] = "改了" }, 50.25)
        XCTAssertEqual(moved(50) { $0.removeSubrange(40..<60) }, 40, "这一行没了，停在改动的地方")
        XCTAssertEqual(moved(60) { $0.removeSubrange(40..<60) }, 40, "删掉的紧挨在前面")
        XCTAssertEqual(moved(50.25) { _ in }, 50.25)

        // 改了不止一处，看着的在中间
        XCTAssertEqual(moved(50.25) { $0[0] = "改了"; $0.append("新") }, 50.25)
        XCTAssertEqual(moved(50.25) { $0.insert(contentsOf: ["新一", "新二"], at: 2); $0[90] = "改了" }, 52.25)
        XCTAssertEqual(moved(50.25) { $0.removeSubrange(5..<8); $0.append("新") }, 47.25)
        XCTAssertEqual(moved(50.25) { $0.insert("新", at: 2); $0[51] = "这一行也改了"; $0.append("新") }, 51.25, "照挨着的那一行挪")
        XCTAssertEqual(moved(50.25) { $0 = $0.map { "全改了" + $0 } }, 50.25, "一行都没剩下，还是第几行就第几行")
        XCTAssertEqual(moved(50.25) { $0 = ["只剩一行"] }, 0)
        XCTAssertEqual(moved(50.25) { $0.removeSubrange(40..<60); $0[0] = "改了"; $0.append("新") }, 40, "中间删了一段，首尾也改过")
        XCTAssertEqual(moved(80.5) { $0.swapAt(20, 90); $0.append("新") }, 80.5, "前后两行调换过")
    }

    /// 知道删的是哪几行：挨着的两节开头一样时，光比两份正文会以为删的是后面几行。对不上的不用，照旧去比。
    func testAKnownEditIsNotGuessed() {
        let day = ["## 今天", "### 完成"], old = (day + ["- 甲"] + day + ["- 丙", "末"]).joined(separator: "\n")
        let new = (day + ["- 丙", "末"]).joined(separator: "\n"), removed = (day + ["- 甲", ""]).joined(separator: "\n").utf16.count
        let edit = TextEdit(range: NSRange(location: 0, length: 0), changeInLength: -removed)
        XCTAssertNotEqual(PlaceFollower(from: old, to: new).line(3), 0, "前提：光比会认错")
        let follower = PlaceFollower(from: old, to: new, edit: edit)
        XCTAssertEqual((1...6).map { follower.line(Double($0)) }, [0, 0, 0, 1, 2, 3])
        XCTAssertEqual(follower.line(1.5), 0, "删掉的，停到它下面那一行的开头")
        XCTAssertEqual(follower.offset(removed + 3), 3)
        XCTAssertEqual(follower.offset(5), 0)
        let wrong = TextEdit(range: NSRange(location: 0, length: 0), changeInLength: 1 - removed)
        XCTAssertEqual(PlaceFollower(from: old, to: new, edit: wrong).edit, PlaceFollower(from: old, to: new).edit)
    }

    /// 停在最顶的，前面加了什么都还在最顶，从加的那里看起；空文稿写进一篇长的，也从头看。
    func testTheVeryTopStaysAtTheTop() {
        let text = Self.hundred.joined(separator: "\n")
        XCTAssertEqual(PlaceFollower(from: text, to: "# 新标题\n\n" + text).line(0), 0)
        XCTAssertEqual(PlaceFollower(from: "", to: text).line(0), 0)
        XCTAssertEqual(PlaceFollower(from: "", to: text).offset(0), 0)
    }

    /// 空行、重复的行多的文稿：照最近的、认得准的那一行挪，不认错。
    func testRepeatedAndBlankLinesDoNotMislead() {
        let old = (0..<40).flatMap { ["第\($0)段", "", "---", ""] }
        var new = old
        new.insert(contentsOf: ["---", ""], at: 1)
        new[new.count - 4] = "末段改了"
        let follower = PlaceFollower(from: old.joined(separator: "\n"), to: new.joined(separator: "\n"))
        for line in [80, 81, 82, 83] { XCTAssertEqual(follower.line(Double(line) + 0.5), Double(line) + 2.5) }
    }

    /// 光标还在那个字前面；它在的那一段字被换掉了，停到换上的字后面。
    func testCaretFollowsTheText() {
        func moved(_ old: String, _ new: String, _ caret: Int) -> Int { PlaceFollower(from: old, to: new).offset(caret) }
        XCTAssertEqual(moved("甲乙丙丁", "甲乙新丙丁", 3), 4)
        XCTAssertEqual(moved("甲乙丙丁", "甲新丁", 2), 2, "在换掉的那一段里")
        XCTAssertEqual(moved("甲乙丙丁", "甲乙丙丁戊", 2), 2)
        let old = Self.hundred.joined(separator: "\n"), caret = (old as NSString).range(of: "50行").location
        var lines = Self.hundred
        lines[0] = "改长了一些"
        lines.append("新")
        let new = lines.joined(separator: "\n")
        XCTAssertEqual(moved(old, new, caret), (new as NSString).range(of: "50行").location, "前后都改过，中间没动")
        lines[50] = "😀这一行也改了"
        let changed = lines.joined(separator: "\n")
        XCTAssertEqual(moved(old, changed, caret), (changed as NSString).range(of: "😀").location, "这一行也改了，停在行首")
        // 这一行和别的行一模一样：照上下两行认得准的数过来，内容对得上，那一列就还在
        XCTAssertEqual(moved("头\n重复\n甲\n重复\n乙\n尾", "新头\n重复\n甲\n重复\n乙\n新尾", 8), 9)
    }
}
