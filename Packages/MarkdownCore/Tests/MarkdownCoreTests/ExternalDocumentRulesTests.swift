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

    func testMatchingCopyCandidatesRespectNormalizationCaseAndOrdering() {
        let entries = [
            "原稿 10.md",
            "原稿 2.MD",
            "原稿.md",
            "原稿 1.md",
            "原稿 02.md",
            "原稿 2 副本.md",
            "原稿 2.txt",
            " 原稿.md",
            "原稿.md ",
            "原稿 999999999999999999999999999.md",
            "原稿 ２.md",
            "别的.md",
        ]
        XCTAssertEqual(
            ExternalDocumentRules.matchingCopyCandidates(for: "原稿.md", in: entries),
            ["原稿.md", "原稿 2.MD", "原稿 10.md"]
        )
        XCTAssertEqual(
            ExternalDocumentRules.matchingCopyCandidates(for: " .. .cafe\u{301}.md ", in: ["Café 2.md", "cafe\u{301}.MD", "cafe.md"]),
            ["cafe\u{301}.MD", "Café 2.md"]
        )
        XCTAssertEqual(
            ExternalDocumentRules.matchingCopyCandidates(for: "原稿 2.md", in: ["原稿.md", "原稿 2.md", "原稿 2 2.md", "原稿 3.md"]),
            ["原稿 2.md", "原稿 2 2.md"]
        )
        XCTAssertEqual(
            ExternalDocumentRules.matchingCopyCandidates(for: "README", in: ["README.md", "readme 2", "README"]),
            ["README", "readme 2"]
        )
        XCTAssertEqual(
            ExternalDocumentRules.matchingCopyCandidates(for: "  ", in: ["导入的文件 2", "导入的文件", "导入的文件.md"]),
            ["导入的文件", "导入的文件 2"]
        )
        // 带相同编号的两种大小写按本地化标准序稳定排序
        XCTAssertEqual(
            ExternalDocumentRules.matchingCopyCandidates(for: "note.md", in: ["NOTE.md", "note.md"]),
            ["note.md", "NOTE.md"]
        )
    }
}
