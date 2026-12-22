// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class FileIndexTests: XCTestCase {
    private func index(_ root: String, at url: String) -> FileIndex {
        var index = FileIndex()
        index.folders = [root, "\(root)/夹"]
        index.files = ["\(root)/稿.md", "\(root)/夹/里面.md"]
        index.childPaths = [root: ["\(root)/夹", "\(root)/稿.md"], "\(root)/夹": ["\(root)/夹/里面.md"]]
        index.urls = Dictionary(uniqueKeysWithValues: (index.folders.union(index.files)).map {
            ($0, URL(filePath: url + $0.dropFirst(root.count)))
        })
        return index
    }

    /// 改了名和重新扫一遍一样；名字是它开头的别的文件夹不受影响。
    func testRenamingARootMatchesAFreshScan() {
        XCTAssertEqual(index("Device:资料 2", at: "/二").renamed(from: "Device:资料 2", to: "Device:资料"), index("Device:资料", at: "/二"))
        let other = index("Device:资料 2", at: "/二")
        XCTAssertEqual(other.renamed(from: "Device:资料", to: "Device:新"), other)
        XCTAssertEqual(other.renamed(from: "Device:资料 2", to: "Device:资料 2"), other)
    }

    func testMergingKeepsEveryPart() {
        var merged = index("斟酌笔记", at: "/本机")
        merged.merge(index("Device:资料", at: "/外面"))
        XCTAssertEqual(merged.files.count, 4)
        XCTAssertEqual(merged.childPaths["Device:资料/夹"], ["Device:资料/夹/里面.md"])
        XCTAssertEqual(merged.urls["斟酌笔记/稿.md"]?.path, "/本机/稿.md")
        XCTAssertEqual(merged.urls["Device:资料/稿.md"]?.path, "/外面/稿.md")
    }
}
