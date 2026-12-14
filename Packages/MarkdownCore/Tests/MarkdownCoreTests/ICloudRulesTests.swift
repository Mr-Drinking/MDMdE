// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

final class ICloudRulesTests: XCTestCase {

    // MARK: 占位符解析

    func testPlaceholderParsingAndConstruction() {
        XCTAssertEqual(ICloudPlaceholder.realFileName(fromPlaceholderName: ".笔记.md.icloud"), "笔记.md")
        XCTAssertEqual(ICloudPlaceholder.realFileName(fromPlaceholderName: ".2026.12.14.md.icloud"), "2026.12.14.md")
        XCTAssertEqual(ICloudPlaceholder.realFileName(fromPlaceholderName: ".photo.heic.icloud"), "photo.heic")

        // 非法或隐藏文件占位符一律过滤
        XCTAssertNil(ICloudPlaceholder.realFileName(fromPlaceholderName: ".icloud"))
        XCTAssertNil(ICloudPlaceholder.realFileName(fromPlaceholderName: "..DS_Store.icloud"))
        XCTAssertNil(ICloudPlaceholder.realFileName(fromPlaceholderName: "..git.icloud"))
        XCTAssertNil(ICloudPlaceholder.realFileName(fromPlaceholderName: ".DS_Store"))
        XCTAssertNil(ICloudPlaceholder.realFileName(fromPlaceholderName: "普通.md"))
        XCTAssertNil(ICloudPlaceholder.realFileName(fromPlaceholderName: "普通.md.icloud"))
        XCTAssertNil(ICloudPlaceholder.realFileName(fromPlaceholderName: ".a/b.md.icloud"))

        XCTAssertEqual(ICloudPlaceholder.placeholderName(forRealFileName: "笔记.md"), ".笔记.md.icloud")

        let dir = URL(fileURLWithPath: "/tmp/iCloud/Docs", isDirectory: true)
        let placeholder = dir.appendingPathComponent(".随笔.md.icloud")
        let real = dir.appendingPathComponent("随笔.md")
        XCTAssertEqual(ICloudPlaceholder.logicalURL(fromDiskURL: placeholder), real)
        XCTAssertEqual(ICloudPlaceholder.logicalURL(fromDiskURL: real), real)
        XCTAssertEqual(ICloudPlaceholder.placeholderURL(forRealURL: real), placeholder)
    }

    // MARK: 同步状态优先级

    func testSyncStatusNeedsDownloadAndMergePriority() {
        XCTAssertTrue(ICloudItemSyncStatus.notDownloaded.needsDownload)
        XCTAssertTrue(ICloudItemSyncStatus.outdated.needsDownload)
        XCTAssertFalse(ICloudItemSyncStatus.current.needsDownload)
        XCTAssertFalse(ICloudItemSyncStatus.downloading.needsDownload)

        XCTAssertTrue(ICloudItemSyncStatus.notDownloaded.isCloudOnly)
        XCTAssertFalse(ICloudItemSyncStatus.outdated.isCloudOnly)

        XCTAssertEqual(ICloudItemSyncStatus.merged(.current, .uploading), .uploading)
        XCTAssertEqual(ICloudItemSyncStatus.merged(.notDownloaded, .downloading), .downloading)
        XCTAssertEqual(ICloudItemSyncStatus.merged(.downloading, .hasConflict), .hasConflict)
        XCTAssertEqual(ICloudItemSyncStatus.merged(.error, .hasConflict), .hasConflict)
        XCTAssertEqual(ICloudItemSyncStatus.merged(.uploading, .error), .error)
    }

    // MARK: 平铺工作区跨设备收藏映射

    func testFavoriteCodecHandlesRenameCollisionAcrossDevices() {
        // 设备 A 上，容器里的「日记」因为和本机同名被展示为「日记 2」
        let deviceARoots = [
            ICloudRootMapping(workspaceName: "日记 2", relativeRoot: "日记"),
            ICloudRootMapping(workspaceName: "项目", relativeRoot: "项目"),
            ICloudRootMapping(workspaceName: "斟酌（iCloud根目录）", relativeRoot: nil),
        ]
        // 设备 B 上，本机没有「日记」，所以容器里的「日记」直接展示为「日记」
        let deviceBRoots = [
            ICloudRootMapping(workspaceName: "日记", relativeRoot: "日记"),
            ICloudRootMapping(workspaceName: "项目", relativeRoot: "项目"),
            ICloudRootMapping(workspaceName: "斟酌（iCloud根目录）", relativeRoot: nil),
        ]

        XCTAssertEqual(
            ICloudFavoriteCodec.canonicalPath(forLogicalPath: "日记 2/2026/今天.md", roots: deviceARoots),
            "日记/2026/今天.md"
        )
        XCTAssertEqual(
            ICloudFavoriteCodec.canonicalPath(forLogicalPath: "日记 2", roots: deviceARoots),
            "日记"
        )
        XCTAssertEqual(
            ICloudFavoriteCodec.canonicalPath(forLogicalPath: "斟酌（iCloud根目录）/草稿.md", roots: deviceARoots),
            "草稿.md"
        )
        XCTAssertNil(ICloudFavoriteCodec.canonicalPath(forLogicalPath: "斟酌（iCloud根目录）", roots: deviceARoots))
        XCTAssertNil(ICloudFavoriteCodec.canonicalPath(forLogicalPath: "斟酌笔记/本地.md", roots: deviceARoots))

        // 从设备 A 同步到设备 B
        let canonical = ICloudFavoriteCodec.extractCanonicalFavorites(
            from: ["斟酌笔记/本地.md", "日记 2/2026/今天.md", "斟酌（iCloud根目录）/草稿.md", "日记 2/2026/今天.md"],
            roots: deviceARoots
        )
        XCTAssertEqual(canonical, ["日记/2026/今天.md", "草稿.md"])

        let existingOnB: Set<String> = ["日记/2026/今天.md", "斟酌（iCloud根目录）/草稿.md", "本机文件夹/旧藏.md"]
        let mergedOnB = ICloudFavoriteCodec.mergeFavorites(
            localFavorites: ["本机文件夹/旧藏.md", "项目/已被另一台取消收藏.md"],
            remoteCanonicalFavorites: canonical,
            roots: deviceBRoots,
            isPendingICloudLoad: false,
            isExistingLocalPath: existingOnB.contains
        )
        XCTAssertEqual(mergedOnB, ["日记/2026/今天.md", "斟酌（iCloud根目录）/草稿.md", "本机文件夹/旧藏.md"])
    }

    func testFavoriteMergePreservesLocalWhileICloudStillLoading() {
        let local = ["日记 2/今天.md", "斟酌笔记/本地.md"]
        let merged = ICloudFavoriteCodec.mergeFavorites(
            localFavorites: local,
            remoteCanonicalFavorites: [],
            roots: [],
            isPendingICloudLoad: true,
            isExistingLocalPath: { _ in false }
        )
        XCTAssertEqual(merged, local)
    }

    // MARK: 偏好设置编解码与容错

    func testSyncedPreferencesRoundTripAndClamping() throws {
        let payload = SyncedPreferencesPayload(
            showsLineNumbers: true,
            lineHeightMultiple: 1.4,
            fontSizeOffset: 3,
            maxLineWidth: 820,
            usesOLEDBlack: true,
            themeRaw: "dark",
            previewModeRaw: "split",
            navBehaviorRaw: "switchTab",
            fileTreeOpenBehaviorRaw: "replaceCurrent",
            opensFileLinksInNewTab: false,
            alwaysShowTabStripOnWide: true,
            imagePasteFormatRaw: "heif"
        )
        let data = try XCTUnwrap(payload.encodedData())
        XCTAssertEqual(SyncedPreferencesPayload.decode(from: data), payload)

        // 缺字段与越界值自动回退安全默认
        let partialJSON = Data(#"{"showsLineNumbers":true,"fontSizeOffset":99,"lineHeightMultiple":9.9,"maxLineWidth":123}"#.utf8)
        let decoded = try XCTUnwrap(SyncedPreferencesPayload.decode(from: partialJSON))
        XCTAssertTrue(decoded.showsLineNumbers)
        XCTAssertEqual(decoded.fontSizeOffset, 8)
        XCTAssertEqual(decoded.lineHeightMultiple, SemanticStyle().lineHeightMultiple)
        XCTAssertEqual(decoded.maxLineWidth, 700)
        XCTAssertEqual(decoded.imagePasteFormatRaw, "original")
    }

    // MARK: iCloud 根目录新建提示与 Git 互斥规则

    func testICloudRootPromptAndGitMutexRules() {
        let prompt = FileTreeCreateRules.promptMessage(
            destination: .iCloudDocumentsRoot,
            defaultName: "未命名文件夹",
            showsLongPressHint: false
        )
        XCTAssertEqual(prompt, "在iCloud根目录中创建。不填名称则使用“未命名文件夹”。")
        XCTAssertFalse(FileTreeCreateRules.isValidAppRootFolderName("斟酌（iCloud根目录）"))

        XCTAssertTrue(ICloudWorkspaceRules.isGitInsideICloud(hasGitDirectory: true, isInICloud: true))
        XCTAssertFalse(ICloudWorkspaceRules.isGitInsideICloud(hasGitDirectory: true, isInICloud: false))
        XCTAssertTrue(ICloudWorkspaceRules.isMobileDocumentsPath("/var/mobile/Library/Mobile Documents/iCloud~io~github~mr-drinking~mdmde/Documents"))
        XCTAssertFalse(ICloudWorkspaceRules.isMobileDocumentsPath("/var/mobile/Containers/Data/Application/Documents"))
    }
}
