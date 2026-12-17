// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class FileTreeRulesTests: XCTestCase {

    func testImportedPathUsesActualNameAndPreservesDestinationScope() {
        let name = "稿 2.md"
        XCTAssertEqual(CreateItemDestination.appDocumentsRoot.logicalPath(for: name), "稿 2.md")
        XCTAssertEqual(CreateItemDestination.iCloudDocumentsRoot.logicalPath(for: name), "iCloud:稿 2.md")
        XCTAssertEqual(CreateItemDestination.builtIn("斟酌笔记").logicalPath(for: name), "斟酌笔记/稿 2.md")
        XCTAssertEqual(CreateItemDestination.iCloudBuiltIn("斟酌笔记").logicalPath(for: name), "iCloud:斟酌笔记/稿 2.md")
        for folder in ["项目/草稿", "Device:项目/草稿", "iCloud:项目/草稿"] {
            XCTAssertEqual(CreateItemDestination.folder(folder).logicalPath(for: name), "\(folder)/稿 2.md")
        }
    }

    // MARK: 行分隔线按较浅层级对齐

    func testSeparatorAlignsToShallowerAdjacentDepthAcrossNestedFolders() {
        let tree: [String: [String]] = [
            "斟酌笔记": ["斟酌笔记/assets", "斟酌笔记/欢迎.md"],
            "斟酌笔记/assets": ["斟酌笔记/assets/sample.svg"],
            "临时夹": ["临时夹/子目录A", "临时夹/甲.md"],
            "临时夹/子目录A": ["临时夹/子目录A/深层"],
            "临时夹/子目录A/深层": ["临时夹/子目录A/深层/深.md"],
            "斟酌（根目录）": ["斟酌（根目录）/散文件.md"],
        ]
        let folders = Set(tree.keys)
        let expanded: Set<String> = [
            "斟酌笔记",
            "斟酌笔记/assets",
            "临时夹",
            "临时夹/子目录A",
            "临时夹/子目录A/深层",
        ]

        let rows = FileTreeSeparatorRules.visibleRows(
            roots: ["斟酌笔记", "临时夹", "斟酌（根目录）"],
            expanded: expanded,
            isFolder: folders.contains,
            children: { tree[$0] ?? [] }
        )
        let depths = FileTreeSeparatorRules.separatorDepthByPath(for: rows)
        let outdents = FileTreeSeparatorRules.outdentLevelsByPath(for: rows)

        // 父 → 子：较浅的是父行自己
        XCTAssertEqual(depths["斟酌笔记"], 0)
        XCTAssertEqual(outdents["斟酌笔记"], 0)
        XCTAssertEqual(depths["斟酌笔记/assets"], 1)
        XCTAssertEqual(outdents["斟酌笔记/assets"], 0)

        // 子目录末项（depth 2）→ 上一级兄弟（depth 1）：回退 1 级对齐到 depth 1
        XCTAssertEqual(depths["斟酌笔记/assets/sample.svg"], 1)
        XCTAssertEqual(outdents["斟酌笔记/assets/sample.svg"], 1)

        // 根工作区末项（depth 1）→ 下一个根工作区（depth 0）：回退 1 级对齐到 depth 0
        XCTAssertEqual(depths["斟酌笔记/欢迎.md"], 0)
        XCTAssertEqual(outdents["斟酌笔记/欢迎.md"], 1)

        // 深层末项（depth 3）→ depth 1 的兄弟：回退 2 级对齐到 depth 1
        XCTAssertEqual(depths["临时夹/子目录A/深层/深.md"], 1)
        XCTAssertEqual(outdents["临时夹/子目录A/深层/深.md"], 2)

        // depth 1 → 下一个未展开的根工作区（depth 0）：回退 1 级对齐到 depth 0
        XCTAssertEqual(depths["临时夹/甲.md"], 0)
        XCTAssertEqual(outdents["临时夹/甲.md"], 1)

        // 分区末行：不需要回退
        XCTAssertEqual(depths["斟酌（根目录）"], 0)
        XCTAssertEqual(outdents["斟酌（根目录）"], 0)
        XCTAssertNil(depths["斟酌（根目录）/散文件.md"])
    }

    func testCollapsedAndEmptyFoldersAlignWithFollowingShallowerRow() {
        let tree: [String: [String]] = [
            "笔记": ["笔记/子目录"],
            "笔记/子目录": ["笔记/子目录/空目录", "笔记/子目录/未展开目录"],
            "笔记/子目录/空目录": [],
            "笔记/子目录/未展开目录": ["笔记/子目录/未展开目录/隐藏.md"],
            "第二工作区": [],
        ]
        let folders = Set(tree.keys)
        let expanded: Set<String> = ["笔记", "笔记/子目录", "笔记/子目录/空目录"]

        let outdents = FileTreeSeparatorRules.outdentLevelsByPath(
            roots: ["笔记", "第二工作区"],
            expanded: expanded,
            isFolder: folders.contains,
            children: { tree[$0] ?? [] }
        )

        // 空目录（depth 2）后面是同级未展开目录（depth 2）：不回退
        XCTAssertEqual(outdents["笔记/子目录/空目录"], 0)
        // 未展开目录（depth 2）后面直接是下一根工作区（depth 0）：回退 2 级
        XCTAssertEqual(outdents["笔记/子目录/未展开目录"], 2)
        // 折叠的子文件不应出现在可见行中
        XCTAssertNil(outdents["笔记/子目录/未展开目录/隐藏.md"])
    }

    func testReauthRootCannotExpandEvenIfMarkedExpanded() {
        let outdents = FileTreeSeparatorRules.outdentLevelsByPath(
            roots: ["失联目录", "斟酌笔记"],
            expanded: ["失联目录", "斟酌笔记"],
            isFolder: { $0 == "失联目录" || $0 == "斟酌笔记" },
            children: { folder in
                folder == "失联目录" ? ["失联目录/看不见.md"] : ["斟酌笔记/欢迎.md"]
            },
            canExpandRoot: { $0 != "失联目录" }
        )

        XCTAssertNil(outdents["失联目录/看不见.md"])
        XCTAssertEqual(outdents["失联目录"], 0)
        XCTAssertEqual(outdents["斟酌笔记"], 0)
        XCTAssertEqual(outdents["斟酌笔记/欢迎.md"], 0)
    }

    // MARK: 加号新建目标位置与提示文案

    func testToolbarDestinationUsesDefaultWorkspaceWhenPresentAndRootWhenMissing() {
        XCTAssertEqual(
            FileTreeCreateRules.toolbarDestination(hasDefaultWorkspace: true),
            .builtIn("斟酌笔记")
        )
        XCTAssertEqual(
            FileTreeCreateRules.toolbarDestination(hasDefaultWorkspace: false),
            .appDocumentsRoot
        )
    }

    func testAppRootFolderNameValidation() {
        XCTAssertTrue(FileTreeCreateRules.isValidAppRootFolderName("项目笔记"))
        XCTAssertTrue(FileTreeCreateRules.isValidAppRootFolderName("斟酌笔记"))
        XCTAssertFalse(FileTreeCreateRules.isValidAppRootFolderName("   "))
        XCTAssertFalse(FileTreeCreateRules.isValidAppRootFolderName("a/b"))
        XCTAssertFalse(FileTreeCreateRules.isValidAppRootFolderName("a:b"))
        XCTAssertFalse(FileTreeCreateRules.isValidAppRootFolderName(".hidden"))
        XCTAssertFalse(FileTreeCreateRules.isValidAppRootFolderName("Inbox"))
        XCTAssertTrue(FileTreeCreateRules.isValidAppRootFolderName("外部文稿"))
    }

    func testNamesAndReservedRootAliases() {
        for name in ["inbox", "INBOX", "iNbOx", " Inbox "] {
            XCTAssertFalse(FileTreeCreateRules.isValidAppRootFolderName(name))
            XCTAssertTrue(FileTreeCreateRules.isValidItemName(name))
        }
        // 去掉虚拟根目录分组后，普通文件夹可用任意非保留名
        XCTAssertTrue(FileTreeCreateRules.isValidAppRootFolderName("斟酌（根目录）"))
        for name in [" ", "..", ".草稿", " .草稿.md", "a:b", "a/b", "a\0b"] {
            XCTAssertFalse(FileTreeCreateRules.isValidItemName(name))
        }
        XCTAssertTrue(FileTreeCreateRules.isValidItemName("草稿.1.md"))
    }

    func testCreationSkipsInaccessibleCurrentAndRecentFolders() {
        func target(_ available: Set<String>) -> CreateItemDestination {
            FileTreeCreateRules.preferredDestination(
                currentDocument: "当前/文稿.md", lastFolder: "上次", roots: ["失联", "本地"],
                canCreate: available.contains
            )
        }
        XCTAssertEqual(target(["当前", "上次"]), .folder("当前"))
        XCTAssertEqual(target(["上次", "本地"]), .folder("上次"))
        XCTAssertEqual(target(["本地"]), .folder("本地"))
        XCTAssertEqual(target([]), .appDocumentsRoot)
    }

    func testPromptMessageIncludesLongPressHintOnlyWhenRequested() {
        let withHint = FileTreeCreateRules.promptMessage(
            destination: .folder("斟酌笔记"),
            defaultName: "未命名.md",
            showsLongPressHint: true
        )
        XCTAssertTrue(withHint.contains("在“斟酌笔记”中创建"))
        XCTAssertTrue(withHint.contains("“未命名.md”"))
        XCTAssertTrue(withHint.contains("；"))
        XCTAssertFalse(withHint.contains("\n"))
        XCTAssertTrue(withHint.contains("长按文件夹"))
        XCTAssertTrue(withHint.contains("“在此处…”"))

        let rootWithHint = FileTreeCreateRules.promptMessage(
            destination: .appDocumentsRoot,
            defaultName: "未命名文件夹",
            showsLongPressHint: true
        )
        XCTAssertTrue(rootWithHint.contains("在根目录中创建"))
        XCTAssertTrue(rootWithHint.contains("“未命名文件夹”"))
        XCTAssertTrue(rootWithHint.contains("；"))
        XCTAssertFalse(rootWithHint.contains("\n"))
        XCTAssertTrue(rootWithHint.contains("“在此处…”"))

        let contextMenuNoHint = FileTreeCreateRules.promptMessage(
            destination: .folder("斟酌笔记/子目录"),
            defaultName: "未命名.md",
            showsLongPressHint: false
        )
        XCTAssertTrue(contextMenuNoHint.contains("在“子目录”中创建"))
        XCTAssertFalse(contextMenuNoHint.contains("在此处…"))
    }

    // MARK: 文件名里的格式字符与控制符（修复重构计划 1D）

    /// 组合表情用的零宽连接符（U+200D）、波斯文和印地文用的 U+200C、软连字符这些 Cf 类格式字符可以出现在名字里，
    /// 和 APFS、Finder 一致。`CharacterSet.controlCharacters` 把它们也算成控制符，不能拿来判断。
    func testNamesAllowFormatCharactersLikeZeroWidthJoiner() {
        let technologist = "\u{1F468}\u{200D}\u{1F4BB}"           // 👨‍💻
        let rainbowFlag = "\u{1F3F3}\u{FE0F}\u{200D}\u{1F308}"   // 🏳️‍🌈
        let persian = "می\u{200C}خواهم"                            // 带 U+200C 的波斯文
        let softHyphen = "co\u{00AD}operate"

        for name in ["\(technologist)周报.md", "\(rainbowFlag).md", "\(persian).md", "\(softHyphen).md", technologist] {
            XCTAssertTrue(FileTreeCreateRules.isValidItemName(name), "应当允许：\(name.unicodeScalars.map { String($0.value, radix: 16) })")
            XCTAssertTrue(FileTreeCreateRules.isValidAppRootFolderName(name))
            XCTAssertEqual(AssetFolderRules.validatedFolderName(name), name)
        }
        XCTAssertEqual(AttachmentMarkup.sanitized("\(technologist).png"), "\(technologist).png")
        XCTAssertEqual(AttachmentMarkup.sanitized("\(rainbowFlag) 截图"), "\(rainbowFlag) 截图")
        XCTAssertEqual(AttachmentMarkup.sanitized(persian), persian)
        let named = AttachmentMarkup.fileName(
            suggestedName: "\(technologist).png", fileExtension: "png", replacingExtension: nil, kind: .image, stamp: "20261215-000000"
        )
        XCTAssertEqual(named.base, technologist)

        for scalar in ["\u{200D}", "\u{200C}", "\u{00AD}", "\u{FEFF}", "\u{202E}"].compactMap(\.unicodeScalars.first) {
            XCTAssertFalse(FileNameCollisionRules.isDisallowedControlScalar(scalar), "U+\(String(scalar.value, radix: 16)) 属于 Cf，放行")
        }
    }

    /// Cc 类控制符和各种换行仍然不行。放在名字中间测：放在首尾会先被去空白那一步裁掉，测不出来。
    func testNamesStillRejectControlCharactersAndNewlines() {
        let disallowed: [Unicode.Scalar] = [
            "\u{0000}", "\u{0007}", "\u{001F}", "\u{007F}", "\u{0085}", "\u{009F}", "\n", "\r", "\u{2028}", "\u{2029}",
        ]
        for scalar in disallowed {
            let hex = String(scalar.value, radix: 16)
            XCTAssertTrue(FileNameCollisionRules.isDisallowedControlScalar(scalar), "U+\(hex)")
            let name = "a\(Character(scalar))b.md"
            XCTAssertFalse(FileTreeCreateRules.isValidItemName(name), "U+\(hex) 不该出现在文件名里")
            XCTAssertNil(AssetFolderRules.validatedFolderName("a\(Character(scalar))b"), "U+\(hex) 不该出现在附件文件夹名里")
            XCTAssertEqual(AttachmentMarkup.sanitized(name), "ab.md", "附件名里的 U+\(hex) 直接去掉")
        }
    }
}
