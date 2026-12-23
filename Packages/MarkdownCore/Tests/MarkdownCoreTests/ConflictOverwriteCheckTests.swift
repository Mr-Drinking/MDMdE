// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

final class ConflictOverwriteCheckTests: XCTestCase {

    private let backedUp = Data("另一台设备的版本。\n".utf8)

    func testEvaluate() {
        let newer = Data("备份之后又存的一版。\n".utf8), crlf = Data("另一台设备的版本。\r\n".utf8)
        let bom = Data([0xEF, 0xBB, 0xBF]) + backedUp
        let cases: [(backedUp: Data?, exists: Bool, current: Data?, expected: ConflictOverwriteCheck, note: String)] = [
            (backedUp, true, backedUp, .proceed, "没变过"),
            (backedUp, true, newer, .diskChanged, "备份之后又存了一版"),
            (backedUp, true, crlf, .diskChanged, "按字节比，不按字符：换行从LF变成CRLF也算变了"),
            (backedUp, true, bom, .diskChanged, "按字节比：只差一个BOM也算变了"),
            (nil, true, backedUp, .diskChanged, "备份以后才冒出来的，不盖掉"),
            (nil, true, Data(), .diskChanged, "冒出来的是空文件"),
            (backedUp, false, nil, .diskChanged, "备份以后没了，不重新建"),
            (nil, false, nil, .proceed, "一直没有"),
            (backedUp, true, nil, .unreadable, "读不出"),
            (nil, true, nil, .unreadable, "冒出来的读不出"),
            (Data(), true, Data(), .proceed, "空文件也是内容：备份时是空的，现在还是空的"),
        ]
        for c in cases {
            XCTAssertEqual(ConflictOverwriteCheck.evaluate(backedUp: c.backedUp, fileExists: c.exists, current: c.current), c.expected, c.note)
        }
    }
}
