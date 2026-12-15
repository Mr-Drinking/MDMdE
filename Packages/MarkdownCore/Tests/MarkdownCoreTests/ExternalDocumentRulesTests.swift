// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class ExternalDocumentRulesTests: XCTestCase {

    private let container = "/var/mobile/Containers/Data/Application/ABCD"
    private var inbox: String { "\(container)/Documents/Inbox" }
    private var temporary: String { "\(container)/tmp" }

    private func isHandedOver(_ path: String, inbox: String? = nil, temporary: String? = nil, insideWorkspace: Bool = false) -> Bool {
        ExternalDocumentRules.isHandedOverCopy(
            filePath: path,
            inboxPath: inbox ?? self.inbox,
            temporaryPath: temporary ?? self.temporary,
            isInsideKnownWorkspace: insideWorkspace
        )
    }

    // MARK: 导入与打开的区分

    func testInboxAndTemporaryCopiesCountAsImport() {
        XCTAssertTrue(isHandedOver("\(container)/Documents/Inbox/笔记.md"))
        XCTAssertTrue(isHandedOver("\(container)/tmp/io.github.mr-drinking.mdmde-Inbox/a.md"))
        XCTAssertTrue(isHandedOver("\(container)/tmp/a.md", temporary: temporary + "/"))
    }

    /// 修复重构计划 2B：沙盒里别的目录不是系统放拷贝的地方，原地打开。
    func testOtherSandboxFoldersAreOpenedInPlace() {
        XCTAssertFalse(isHandedOver("\(container)/Library/Caches/a.md"))
        XCTAssertFalse(isHandedOver("\(container)/Library/Application Support/a.md"))
        XCTAssertFalse(isHandedOver("\(container)/Documents/斟酌笔记/a.md"))
        XCTAssertFalse(isHandedOver("\(container)/Documents/Inbox 2/a.md"), "名字以 Inbox 开头的别的文件夹不算")
    }

    /// 临时目录里、但在已知工作区下的文件（测试把 Documents 建在临时目录里）不算拷贝；`Documents/Inbox` 不受这一条影响。
    func testTemporaryFileInsideKnownWorkspaceIsNotACopy() {
        XCTAssertFalse(isHandedOver("\(container)/tmp/suite/Documents/MyRepo/.gitignore", insideWorkspace: true))
        XCTAssertTrue(isHandedOver(
            "\(container)/tmp/suite/Documents/Inbox/a.md",
            inbox: "\(container)/tmp/suite/Documents/Inbox",
            insideWorkspace: true
        ))
    }

    func testMissingInboxFolder() {
        XCTAssertFalse(ExternalDocumentRules.isHandedOverCopy(
            filePath: "\(container)/Documents/Inbox/a.md",
            inboxPath: nil,
            temporaryPath: temporary,
            isInsideKnownWorkspace: true
        ))
    }

    func testPrivateVarPrefixIsSamePlace() {
        XCTAssertTrue(isHandedOver("/private\(container)/Documents/Inbox/a.md"))
        XCTAssertTrue(isHandedOver("\(container)/tmp/a.md", temporary: "/private\(container)/tmp"))
    }

    func testFilesOutsideContainerAreOpenedInPlace() {
        // 「文件」App 里 iCloud 云盘、别的 App 的文稿目录：原地读写
        XCTAssertFalse(isHandedOver("/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/a.md"))
        XCTAssertFalse(isHandedOver("/var/mobile/Containers/Data/Application/ABCDEF/tmp/a.md"))
        XCTAssertFalse(isHandedOver(temporary), "临时目录本身不算")
        XCTAssertFalse(isHandedOver(inbox), "收件箱本身不算")
        XCTAssertFalse(isHandedOver("/a.md", inbox: "/", temporary: "/"))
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
