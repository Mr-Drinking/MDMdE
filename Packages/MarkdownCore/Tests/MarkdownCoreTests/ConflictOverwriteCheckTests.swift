// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

final class ConflictOverwriteCheckTests: XCTestCase {

    private let backedUp = Data("另一台设备的版本。\n".utf8)

    func testSameBytesProceed() {
        XCTAssertEqual(ConflictOverwriteCheck.evaluate(backedUp: backedUp, fileExists: true, current: backedUp), .proceed)
    }

    func testNewerVersionWrittenAfterBackupIsNotOverwritten() {
        let newer = Data("备份之后又存的一版。\n".utf8)
        XCTAssertEqual(ConflictOverwriteCheck.evaluate(backedUp: backedUp, fileExists: true, current: newer), .diskChanged)
    }

    /// 按字节比，不按字符：换行从 LF 变成 CRLF、只差一个 BOM，都算变了。
    func testComparesBytesNotCharacters() {
        let crlf = Data("另一台设备的版本。\r\n".utf8)
        XCTAssertEqual(ConflictOverwriteCheck.evaluate(backedUp: backedUp, fileExists: true, current: crlf), .diskChanged)
        let bom = Data([0xEF, 0xBB, 0xBF]) + backedUp
        XCTAssertEqual(ConflictOverwriteCheck.evaluate(backedUp: backedUp, fileExists: true, current: bom), .diskChanged)
    }

    func testFileThatAppearedAfterBackupIsNotOverwritten() {
        XCTAssertEqual(ConflictOverwriteCheck.evaluate(backedUp: nil, fileExists: true, current: backedUp), .diskChanged)
        XCTAssertEqual(ConflictOverwriteCheck.evaluate(backedUp: nil, fileExists: true, current: Data()), .diskChanged)
    }

    func testFileThatDisappearedAfterBackupIsNotRecreated() {
        XCTAssertEqual(ConflictOverwriteCheck.evaluate(backedUp: backedUp, fileExists: false, current: nil), .diskChanged)
    }

    func testFileStillAbsentProceeds() {
        XCTAssertEqual(ConflictOverwriteCheck.evaluate(backedUp: nil, fileExists: false, current: nil), .proceed)
    }

    func testUnreadableFileStops() {
        XCTAssertEqual(ConflictOverwriteCheck.evaluate(backedUp: backedUp, fileExists: true, current: nil), .unreadable)
        XCTAssertEqual(ConflictOverwriteCheck.evaluate(backedUp: nil, fileExists: true, current: nil), .unreadable)
    }

    /// 空文件也是内容：备份时是空的、现在还是空的，可以写。
    func testEmptyFileUnchangedProceeds() {
        XCTAssertEqual(ConflictOverwriteCheck.evaluate(backedUp: Data(), fileExists: true, current: Data()), .proceed)
    }
}
