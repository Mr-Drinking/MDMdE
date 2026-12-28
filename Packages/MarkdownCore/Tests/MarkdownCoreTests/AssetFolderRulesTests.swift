// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class AssetFolderRulesTests: XCTestCase {
    private let document: WorkspacePath = "根/笔记/2026/周记.md"

    /// `existing` 是往上第几级里已经有附件文件夹。
    private func choose(_ placement: AssetPlacement, existing: Set<Int>) -> (levelsUp: Int, folderName: String, needsCreate: Bool) {
        AssetFolderRules.chooseFolder(documentPath: document, placement: placement, preferredName: "assets") {
            existing.contains($0) ? "assets" : nil
        }
    }

    func testNearestUsesTheClosestExistingFolderAndOtherwiseCreatesBesideTheDocument() {
        // 根文件夹（往上 2 级）和「笔记」（往上 1 级）里都有附件文件夹
        let both = choose(.nearest, existing: [1, 2])
        XCTAssertEqual(both.levelsUp, 1)
        XCTAssertFalse(both.needsCreate)

        let none = choose(.nearest, existing: [])
        XCTAssertEqual(none.levelsUp, 0)
        XCTAssertTrue(none.needsCreate)
    }

    func testTopmostUsesTheHighestExistingFolderAndOtherwiseCreatesInTheRoot() {
        let both = choose(.topmost, existing: [1, 2])
        XCTAssertEqual(both.levelsUp, 2)
        XCTAssertFalse(both.needsCreate)

        let onlyDeeper = choose(.topmost, existing: [1])
        XCTAssertEqual(onlyDeeper.levelsUp, 1)

        let none = choose(.topmost, existing: [])
        XCTAssertEqual(none.levelsUp, 2)
        XCTAssertTrue(none.needsCreate)
    }

    func testDocumentInTheRootFolderOnlyLooksBesideItself() {
        var asked: [Int] = []
        let choice = AssetFolderRules.chooseFolder(documentPath: "根/说明.md", placement: .topmost, preferredName: "assets") { level in
            asked.append(level)
            return nil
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
        // 头一级里的冒号照原样写就成了网址的协议；别的几级不会
        XCTAssertEqual(AssetFolderRules.linkPath(levelsUp: 0, folderName: "图:1", fileName: "12:30.png"), "图%3A1/12:30.png")
        XCTAssertEqual(AssetFolderRules.linkPath(levelsUp: 1, folderName: "图:1", fileName: "12:30.png"), "../图:1/12:30.png")
    }

    func testFolderNameValidation() {
        XCTAssertEqual(AssetFolderRules.validatedFolderName("assets"), "assets")
        XCTAssertEqual(AssetFolderRules.validatedFolderName("  图片 "), "图片")
        XCTAssertNil(AssetFolderRules.validatedFolderName(""))
        XCTAssertNil(AssetFolderRules.validatedFolderName("   "))
        XCTAssertNil(AssetFolderRules.validatedFolderName("a/b"))
        XCTAssertEqual(AssetFolderRules.validatedFolderName("2026-12-27T12:12"), "2026-12-27T12:12")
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
