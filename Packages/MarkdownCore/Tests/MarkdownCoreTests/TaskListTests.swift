// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import MarkdownCore
import XCTest

final class TaskListTests: XCTestCase {
    private static let repository = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// 改的正好是预览里那个方框里的字，别的一个字不动。哪几行有方框，和预览同一张表：`Web/Preview/test/verify.mjs` 拿它问预览。
    /// 表里 `⟦⟧` 夹着的是方框里的字。
    func testChangesTheMarkThePreviewShows() throws {
        let table = try Data(contentsOf: Self.repository.appending(path: "Web/Preview/test/tasks.json"))
        for marked in try JSONDecoder().decode([String].self, from: table) {
            let pieces = marked.components(separatedBy: "⟦").map { $0.components(separatedBy: "⟧") }
            let text = pieces.flatMap(\.self).joined(), lines = LineIndex(text: text)
            var boxes: [Int: Int] = [:]
            var offset = pieces[0][0].utf16.count
            for piece in pieces.dropFirst() {
                boxes[lines.zeroBasedLine(atUTF16Offset: offset)] = offset
                offset += piece.joined().utf16.count
            }
            for line in -1...lines.lineCount {
                guard let mark = boxes[line] else {
                    // 预览在这一行没有方框，不会问到。代码块里的样子一样，只看这一行分不出来，不核对
                    if !text.contains("```") {
                        XCTAssertNil(TaskList.setting(true, onLine: line, of: text), "\(text) 第\(line)行")
                        XCTAssertNil(TaskList.setting(false, onLine: line, of: text), "\(text) 第\(line)行")
                    }
                    continue
                }
                let range = NSRange(location: mark, length: 1), isDone = (text as NSString).substring(with: range) != " "
                XCTAssertNil(TaskList.setting(isDone, onLine: line, of: text), "\(text) 第\(line)行已经是这样")
                let change = try XCTUnwrap(TaskList.setting(!isDone, onLine: line, of: text), "\(text) 第\(line)行")
                let expected = (text as NSString).replacingCharacters(in: range, with: isDone ? " " : "x")
                XCTAssertEqual(Array(change.text.utf8), Array(expected.utf8), "\(text) 第\(line)行")
                XCTAssertEqual(change.edit, TextEdit(range: range, changeInLength: 0))
                // 再点一下就回来了，大写的`X`写成小写
                let restored = (text as NSString).replacingCharacters(in: range, with: isDone ? "x" : " ")
                XCTAssertEqual(TaskList.setting(isDone, onLine: line, of: change.text)?.text, restored)
            }
        }
    }
}
