// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class AssetFolderRulesTests: XCTestCase {
    private let document = "根/笔记/2026/周记.md"

    func testNearestUsesTheClosestExistingFolderAndOtherwiseCreatesBesideTheDocument() {
        // 根文件夹（往上 2 级）和「笔记」（往上 1 级）里都有附件文件夹
        let both = AssetFolderRules.choose(documentPath: document, placement: .nearest) { [1, 2].contains($0) }
        XCTAssertEqual(both.levelsUp, 1)
        XCTAssertFalse(both.needsCreate)

        let none = AssetFolderRules.choose(documentPath: document, placement: .nearest) { _ in false }
        XCTAssertEqual(none.levelsUp, 0)
        XCTAssertTrue(none.needsCreate)
    }

    func testTopmostUsesTheHighestExistingFolderAndOtherwiseCreatesInTheRoot() {
        let both = AssetFolderRules.choose(documentPath: document, placement: .topmost) { [1, 2].contains($0) }
        XCTAssertEqual(both.levelsUp, 2)
        XCTAssertFalse(both.needsCreate)

        let onlyDeeper = AssetFolderRules.choose(documentPath: document, placement: .topmost) { $0 == 1 }
        XCTAssertEqual(onlyDeeper.levelsUp, 1)

        let none = AssetFolderRules.choose(documentPath: document, placement: .topmost) { _ in false }
        XCTAssertEqual(none.levelsUp, 2)
        XCTAssertTrue(none.needsCreate)
    }

    func testDocumentInTheRootFolderOnlyLooksBesideItself() {
        var asked: [Int] = []
        let choice = AssetFolderRules.choose(documentPath: "根/说明.md", placement: .topmost) { level in
            asked.append(level)
            return false
        }
        XCTAssertEqual(asked, [0])
        XCTAssertEqual(choice.levelsUp, 0)
        XCTAssertTrue(choice.needsCreate)
    }

    func testLinkPathClimbsLevelsAndEscapesCharactersThatBreakLinks() {
        XCTAssertEqual(AssetFolderRules.linkPath(levelsUp: 0, folderName: "assets", fileName: "img-1.png"), "assets/img-1.png")
        XCTAssertEqual(AssetFolderRules.linkPath(levelsUp: 2, folderName: "图片", fileName: "img-1.png"), "../../图片/img-1.png")
        XCTAssertEqual(
            AssetFolderRules.linkPath(levelsUp: 1, folderName: "my assets (旧) #1?", fileName: "100%.gif"),
            "../my%20assets%20%28旧%29%20%231%3F/100%25.gif"
        )
        // 视频、音频的链接写在 HTML 属性里，引号和 & 也要编码
        XCTAssertEqual(
            AssetFolderRules.linkPath(levelsUp: 0, folderName: "assets", fileName: "a\"b&c.mov"),
            "assets/a%22b%26c.mov"
        )
    }

    func testFolderNameValidation() {
        XCTAssertEqual(AssetFolderRules.validatedFolderName("assets"), "assets")
        XCTAssertEqual(AssetFolderRules.validatedFolderName("  图片 "), "图片")
        XCTAssertNil(AssetFolderRules.validatedFolderName(""))
        XCTAssertNil(AssetFolderRules.validatedFolderName("   "))
        XCTAssertNil(AssetFolderRules.validatedFolderName("a/b"))
        XCTAssertNil(AssetFolderRules.validatedFolderName("a:b"))
        XCTAssertNil(AssetFolderRules.validatedFolderName(".assets"))
        XCTAssertNil(AssetFolderRules.validatedFolderName(".."))
    }

    func testSettingRoundTripsThroughJSON() throws {
        let setting = AssetFolderSetting(placement: .topmost, folderName: "图片")
        let data = try JSONEncoder().encode(["id:1": setting])
        XCTAssertEqual(try JSONDecoder().decode([String: AssetFolderSetting].self, from: data)["id:1"], setting)
        XCTAssertEqual(AssetFolderSetting.standard, AssetFolderSetting(placement: .nearest, folderName: "assets"))
    }

    func testChooseFolderPreservesExistingDiskCaseAndFallsBackToPreferredName() {
        let hit = AssetFolderRules.chooseFolder(
            documentPath: document,
            placement: .nearest,
            preferredName: "assets"
        ) { level in
            level == 1 ? "Assets" : nil
        }
        XCTAssertEqual(hit.levelsUp, 1)
        XCTAssertEqual(hit.folderName, "Assets")
        XCTAssertFalse(hit.needsCreate)

        let missing = AssetFolderRules.chooseFolder(
            documentPath: document,
            placement: .topmost,
            preferredName: "assets"
        ) { _ in nil }
        XCTAssertEqual(missing.levelsUp, 2)
        XCTAssertEqual(missing.folderName, "assets")
        XCTAssertTrue(missing.needsCreate)
    }
}
