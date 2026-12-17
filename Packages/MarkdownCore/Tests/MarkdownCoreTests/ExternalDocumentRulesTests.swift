// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class ExternalDocumentRulesTests: XCTestCase {
    func testOnlyExistingLegacyCopiesChangeScope() {
        let old = "Device:外部文稿/子目录/甲.md"
        XCTAssertEqual(WorkspacePath.migratingLegacyImportedPath(old) { $0 == "外部文稿/子目录/甲.md" }, "外部文稿/子目录/甲.md")
        XCTAssertEqual(WorkspacePath.migratingLegacyImportedPath(old) { _ in false }, old)
        for path in ["Device:外部文稿备份/甲.md", "外部文稿/甲.md", "iCloud:外部文稿/甲.md"] {
            XCTAssertEqual(WorkspacePath.migratingLegacyImportedPath(path) { _ in true }, path)
        }
    }

    func testVisibleNormalizedImportNames() {
        let name = ExternalDocumentRules.uniqueName(for: " .. .cafe\u{301}.md ", taken: ["Café.md"])
        XCTAssertEqual(Array(name.utf8), Array("café 2.md".utf8))
        XCTAssertEqual(ExternalDocumentRules.uniqueName(for: ".gitignore", taken: []), "gitignore")
        XCTAssertEqual(ExternalDocumentRules.uniqueName(for: "目录.1", taken: ["目录.1"], isDirectory: true), "目录.1 2")
    }

    func testUniqueNameKeepsFreeName() {
        XCTAssertEqual(ExternalDocumentRules.uniqueName(for: "笔记.md", taken: ["别的.md"]), "笔记.md")
    }

    func testUniqueNameAddsNumberBeforeExtension() {
        XCTAssertEqual(ExternalDocumentRules.uniqueName(for: "笔记.md", taken: ["笔记.md"]), "笔记 2.md")
        XCTAssertEqual(ExternalDocumentRules.uniqueName(for: "笔记.md", taken: ["笔记.md", "笔记 2.md"]), "笔记 3.md")
        XCTAssertEqual(ExternalDocumentRules.uniqueName(for: "README", taken: ["README"]), "README 2")
        XCTAssertEqual(ExternalDocumentRules.uniqueName(for: "readme.md", taken: ["README.md"]), "readme 2.md")
        XCTAssertEqual(
            ExternalDocumentRules.uniqueName(for: "README.md", taken: ["readme.md", "README 2.md"]),
            "README 3.md"
        )
    }

    func testUniqueNameForEmptyName() {
        XCTAssertEqual(ExternalDocumentRules.uniqueName(for: "  ", taken: []), "导入的文件")
    }
}
