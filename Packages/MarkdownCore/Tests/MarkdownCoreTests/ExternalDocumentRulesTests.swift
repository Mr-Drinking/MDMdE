// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class ExternalDocumentRulesTests: XCTestCase {

    private let container = "/var/mobile/Containers/Data/Application/ABCD"

    // MARK: 导入与打开的区分

    func testInboxCopyCountsAsImport() {
        XCTAssertTrue(ExternalDocumentRules.isCopyInsideContainer(
            filePath: "\(container)/Documents/Inbox/笔记.md",
            containerPath: container
        ))
        XCTAssertTrue(ExternalDocumentRules.isCopyInsideContainer(
            filePath: "\(container)/tmp/io.github.mr-drinking.mdmde-Inbox/a.md",
            containerPath: container + "/"
        ))
    }

    func testPrivateVarPrefixIsSamePlace() {
        XCTAssertTrue(ExternalDocumentRules.isCopyInsideContainer(
            filePath: "/private\(container)/Documents/Inbox/a.md",
            containerPath: container
        ))
        XCTAssertTrue(ExternalDocumentRules.isCopyInsideContainer(
            filePath: "\(container)/Documents/Inbox/a.md",
            containerPath: "/private\(container)"
        ))
    }

    func testFilesOutsideContainerAreOpenedInPlace() {
        // 「文件」App 里 iCloud 云盘、别的 App 的文稿目录：原地读写
        XCTAssertFalse(ExternalDocumentRules.isCopyInsideContainer(
            filePath: "/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/a.md",
            containerPath: container
        ))
        XCTAssertFalse(ExternalDocumentRules.isCopyInsideContainer(
            filePath: "/var/mobile/Containers/Data/Application/ABCDEF/Documents/a.md",
            containerPath: container
        ))
        XCTAssertFalse(ExternalDocumentRules.isCopyInsideContainer(filePath: container, containerPath: container))
        XCTAssertFalse(ExternalDocumentRules.isCopyInsideContainer(filePath: "/a.md", containerPath: "/"))
    }

    // MARK: 不重名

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
        XCTAssertEqual(ExternalDocumentRules.uniqueName(for: "  ", taken: []), "外部文稿.md")
    }
}
