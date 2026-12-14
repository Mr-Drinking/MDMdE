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
        XCTAssertTrue(ICloudItemSyncStatus.error.needsDownload)
        XCTAssertFalse(ICloudItemSyncStatus.current.needsDownload)
        XCTAssertFalse(ICloudItemSyncStatus.downloading.needsDownload)
        XCTAssertFalse(ICloudItemSyncStatus.uploading.needsDownload)

        XCTAssertTrue(ICloudItemSyncStatus.notDownloaded.isCloudOnly)
        XCTAssertFalse(ICloudItemSyncStatus.outdated.isCloudOnly)

        XCTAssertEqual(ICloudItemSyncStatus.merged(.current, .uploading), .uploading)
        XCTAssertEqual(ICloudItemSyncStatus.merged(.notDownloaded, .downloading), .downloading)
        XCTAssertEqual(ICloudItemSyncStatus.merged(.downloading, .hasConflict), .hasConflict)
        XCTAssertEqual(ICloudItemSyncStatus.merged(.error, .hasConflict), .hasConflict)
        XCTAssertEqual(ICloudItemSyncStatus.merged(.uploading, .error), .error)

        XCTAssertEqual(ICloudItemSyncStatus.folderSummary(of: [.current, .current]), .current)
        XCTAssertEqual(ICloudItemSyncStatus.folderSummary(of: [.current, .notDownloaded]), .notDownloaded)
        XCTAssertEqual(ICloudItemSyncStatus.folderSummary(of: [.notDownloaded, .downloading]), .downloading)
        XCTAssertEqual(ICloudItemSyncStatus.folderSummary(of: [.downloading, .error]), .error)
        XCTAssertEqual(ICloudItemSyncStatus.folderSummary(of: [.error, .hasConflict]), .hasConflict)
    }

    func testAvailabilityKeepsMissingLocalContentDuringDownloadAndError() {
        // File Provider dataless 文件正在下载：展示态为 .downloading，但本地仍无实体内容
        let downloadingDataless = ICloudItemAvailability.evaluate(
            realFileExists: true,
            placeholderExists: false,
            downloadStage: .notDownloaded,
            isDownloading: true,
            hasDownloadingError: true, // 上次残留的错误在下载中不应压过下载态
            isUploading: false,
            hasUploadingError: false,
            hasUnresolvedConflicts: false,
            percentDownloaded: 45
        )
        XCTAssertEqual(downloadingDataless.syncStatus, .downloading)
        XCTAssertTrue(downloadingDataless.isMissingLocalContent)
        XCTAssertFalse(downloadingDataless.canRequestDownload)
        XCTAssertEqual(downloadingDataless.downloadProgress ?? -1, 0.45, accuracy: 0.0001)

        // File Provider dataless 文件上次下载出错：展示态为 .error，但本地仍无实体内容且允许重试「立即下载」
        let erroredDataless = ICloudItemAvailability.evaluate(
            realFileExists: true,
            placeholderExists: false,
            downloadStage: .notDownloaded,
            isDownloading: false,
            hasDownloadingError: true,
            isUploading: false,
            hasUploadingError: false,
            hasUnresolvedConflicts: false
        )
        XCTAssertEqual(erroredDataless.syncStatus, .error)
        XCTAssertTrue(erroredDataless.isMissingLocalContent)
        XCTAssertTrue(erroredDataless.canRequestDownload)
        XCTAssertNil(erroredDataless.downloadProgress)

        // 本地已有旧副本（.downloaded），云端有新版：本地可读，且允许手动触发更新
        let outdated = ICloudItemAvailability.evaluate(
            realFileExists: true,
            placeholderExists: false,
            downloadStage: .downloaded,
            isDownloading: false,
            hasDownloadingError: false,
            isUploading: false,
            hasUploadingError: false,
            hasUnresolvedConflicts: false
        )
        XCTAssertEqual(outdated.syncStatus, .outdated)
        XCTAssertFalse(outdated.isMissingLocalContent)
        XCTAssertTrue(outdated.canRequestDownload)

        // 传统 .icloud 占位符即使 downloadStage 为 unknown 也必须判为缺失本地内容
        let placeholderOnly = ICloudItemAvailability.evaluate(
            realFileExists: false,
            placeholderExists: true,
            downloadStage: .unknown,
            isDownloading: false,
            hasDownloadingError: false,
            isUploading: false,
            hasUploadingError: false,
            hasUnresolvedConflicts: false
        )
        XCTAssertEqual(placeholderOnly.syncStatus, .notDownloaded)
        XCTAssertTrue(placeholderOnly.isMissingLocalContent)
        XCTAssertTrue(placeholderOnly.canRequestDownload)

        // 合并磁盘与元数据：任一方指示缺少本地内容时保持保守判定
        let merged = ICloudItemAvailability.merged(.localCurrent, downloadingDataless)
        XCTAssertEqual(merged.syncStatus, .downloading)
        XCTAssertTrue(merged.isMissingLocalContent)
        XCTAssertFalse(merged.canRequestDownload)
        XCTAssertEqual(merged.downloadProgress ?? -1, 0.45, accuracy: 0.0001)
    }

    func testPollingErrorFilterGracePeriod() {
        let oldSig = "NSURLErrorDomain:-1009:离线"
        let newSig = "NSURLErrorDomain:-1001:超时"

        // 正在下载时忽略旧错
        XCTAssertTrue(ICloudPollingErrorFilter.shouldIgnoreError(
            currentErrorSignature: oldSig,
            initialErrorSignature: oldSig,
            isDownloading: true,
            elapsedSinceStart: 5.0
        ))
        // 宽限期内完全相同的旧错忽略
        XCTAssertTrue(ICloudPollingErrorFilter.shouldIgnoreError(
            currentErrorSignature: oldSig,
            initialErrorSignature: oldSig,
            isDownloading: false,
            elapsedSinceStart: 0.5,
            gracePeriod: 2.0
        ))
        // 超过宽限期仍报同样错，立即判败
        XCTAssertFalse(ICloudPollingErrorFilter.shouldIgnoreError(
            currentErrorSignature: oldSig,
            initialErrorSignature: oldSig,
            isDownloading: false,
            elapsedSinceStart: 2.1,
            gracePeriod: 2.0
        ))
        // 出现新错误时，即使在宽限期内也立即判败
        XCTAssertFalse(ICloudPollingErrorFilter.shouldIgnoreError(
            currentErrorSignature: newSig,
            initialErrorSignature: oldSig,
            isDownloading: false,
            elapsedSinceStart: 0.2,
            gracePeriod: 2.0
        ))
        // 无初始错误时，非下载中的错误立即判败
        XCTAssertFalse(ICloudPollingErrorFilter.shouldIgnoreError(
            currentErrorSignature: newSig,
            initialErrorSignature: nil,
            isDownloading: false,
            elapsedSinceStart: 0.1,
            gracePeriod: 2.0
        ))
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

    func testFavoriteMergePreservesUnresolvedRemoteEntriesUntilFilesArrive() {
        let deviceBRoots = [
            ICloudRootMapping(workspaceName: "日记", relativeRoot: "日记"),
            ICloudRootMapping(workspaceName: "斟酌（iCloud根目录）", relativeRoot: nil),
        ]
        let remote = ["日记/今天.md", "未同步目录/明早.md", "新散稿.md"]
        var existingOnB: Set<String> = ["本机文件夹/旧藏.md", "日记/今天.md"]

        // 首次合并：新设备只同步下来了「日记/今天.md」，其余两条远端收藏先保留在 unresolved 中
        let firstMerge = ICloudFavoriteCodec.mergeFavoritesDetailed(
            localFavorites: ["本机文件夹/旧藏.md"],
            remoteCanonicalFavorites: remote,
            roots: deviceBRoots,
            isPendingICloudLoad: false,
            isExistingLocalPath: existingOnB.contains
        )
        XCTAssertEqual(firstMerge.mergedFavorites, ["日记/今天.md", "本机文件夹/旧藏.md"])
        XCTAssertEqual(firstMerge.unresolvedRemoteCanonicalFavorites, ["未同步目录/明早.md", "新散稿.md"])

        // 这台设备改动本机收藏后推回云端：尚未同步到达的远端收藏不会被抹掉
        let pushed = ICloudFavoriteCodec.extractCanonicalFavorites(
            from: firstMerge.mergedFavorites + ["本机文件夹/新增本地.md"],
            roots: deviceBRoots,
            preservingUnresolved: firstMerge.unresolvedRemoteCanonicalFavorites
        )
        XCTAssertEqual(pushed, ["日记/今天.md", "未同步目录/明早.md", "新散稿.md"])

        // 随后「新散稿.md」同步落盘：再次合并时自动恢复显示并移出 unresolved，且保持已有收藏顺序
        existingOnB.insert("斟酌（iCloud根目录）/新散稿.md")
        let secondMerge = ICloudFavoriteCodec.mergeFavoritesDetailed(
            localFavorites: firstMerge.mergedFavorites,
            remoteCanonicalFavorites: pushed,
            roots: deviceBRoots,
            isPendingICloudLoad: false,
            isExistingLocalPath: existingOnB.contains
        )
        XCTAssertEqual(
            secondMerge.mergedFavorites,
            ["斟酌（iCloud根目录）/新散稿.md", "日记/今天.md", "本机文件夹/旧藏.md"]
        )
        XCTAssertEqual(secondMerge.unresolvedRemoteCanonicalFavorites, ["未同步目录/明早.md"])

        // 初扫确认外部已删除后（preservesUnresolved = false），清理僵尸远端收藏
        let prunedMerge = ICloudFavoriteCodec.mergeFavoritesDetailed(
            localFavorites: secondMerge.mergedFavorites,
            remoteCanonicalFavorites: pushed,
            roots: deviceBRoots,
            isPendingICloudLoad: false,
            preservesUnresolved: false,
            isExistingLocalPath: existingOnB.contains
        )
        XCTAssertTrue(prunedMerge.unresolvedRemoteCanonicalFavorites.isEmpty)
        XCTAssertEqual(prunedMerge.mergedFavorites, secondMerge.mergedFavorites)
    }

    func testScopedICloudLogicalPathsAndToolbarDestinationRules() {
        let root = WorkspacePath.iCloudLogicalRoot(forFolderName: "斟酌笔记")
        XCTAssertEqual(root, "iCloud:斟酌笔记")
        XCTAssertTrue(WorkspacePath.isICloudContainerPath(root))
        XCTAssertEqual(WorkspacePath.name(of: root), "斟酌笔记")
        XCTAssertEqual(WorkspacePath.name(of: "\(root)/今天.md"), "今天.md")
        XCTAssertEqual(WorkspacePath.displayPath(of: "\(root)/子目录"), "iCloud/斟酌笔记/子目录")
        XCTAssertEqual(WorkspacePath.displayPath(of: "iCloud:斟酌（根目录）/草稿.md", scopePrefix: "iCloud"), "iCloud/斟酌（根目录）/草稿.md")
        XCTAssertEqual(WorkspacePath.displayPath(of: "斟酌笔记/本地.md", scopePrefix: "Workspace"), "Workspace/斟酌笔记/本地.md")
        XCTAssertEqual(WorkspacePath.displayPath(of: "MDMdE/README.md", scopePrefix: "iPhone"), "iPhone/MDMdE/README.md")
        XCTAssertEqual(WorkspacePath.displayPath(of: "MDMdE/README.md", scopePrefix: "iPad"), "iPad/MDMdE/README.md")
        XCTAssertEqual(WorkspacePath.displayParent(of: "iCloud:斟酌笔记", scopePrefix: "iCloud"), "iCloud")
        XCTAssertEqual(WorkspacePath.displayParent(of: "斟酌笔记", scopePrefix: "Workspace"), "Workspace")
        XCTAssertEqual(WorkspacePath.displayParent(of: "斟酌笔记/写作/大纲.md", scopePrefix: "Workspace"), "Workspace/斟酌笔记/写作")
        XCTAssertEqual(WorkspacePath.copyablePath(of: "斟酌笔记/写作/大纲.md", scopePrefix: "Workspace", style: .relative), "写作/大纲.md")
        XCTAssertEqual(WorkspacePath.copyablePath(of: "斟酌笔记/写作/大纲.md", scopePrefix: "Workspace", style: .absolute), "Workspace/斟酌笔记/写作/大纲.md")
        XCTAssertEqual(WorkspacePath.copyablePath(of: "MDMdE/README.md", scopePrefix: "iPhone", style: .absolute), "iPhone/MDMdE/README.md")
        XCTAssertEqual(WorkspacePath.copyablePath(of: "iCloud:斟酌笔记/草稿.md", scopePrefix: "iCloud", style: .relative), "草稿.md")
        XCTAssertEqual(WorkspacePath.copyablePath(of: "iCloud:斟酌笔记/草稿.md", scopePrefix: "iCloud", style: .absolute), "iCloud/斟酌笔记/草稿.md")
        XCTAssertEqual(WorkspacePath.copyablePath(of: "iCloud:斟酌笔记", scopePrefix: "iCloud", style: .relative), "斟酌笔记")
        XCTAssertEqual(WorkspacePath.copyablePath(of: "iCloud:斟酌笔记", scopePrefix: "iCloud", style: .absolute), "iCloud/斟酌笔记")

        // 地址栏支持用 Workspace/（本地工作区）、iCloud/（iCloud工作区）、iPhone/（iPad/，外部项目）前缀或省略前缀命中作用域路径
        let docs: Set<String> = ["斟酌笔记/同名.md", "iCloud:斟酌笔记/同名.md", "iCloud:日记/今天.md", "MDMdE/README.md"]
        let folders: Set<String> = ["斟酌笔记", "iCloud:斟酌笔记", "iCloud:日记", "MDMdE"]
        let wsNames = ["斟酌笔记", "iCloud:斟酌笔记", "iCloud:日记", "MDMdE"]
        let scopes: [String: WorkspaceDisplayScope] = [
            "斟酌笔记": .workspace,
            "iCloud:斟酌笔记": .iCloud,
            "iCloud:日记": .iCloud,
            "MDMdE": .device,
        ]
        XCTAssertEqual(
            PathResolver.resolve("Workspace/斟酌笔记/同名", currentDocument: nil, lastOpenedFolder: nil, workspaceNames: wsNames, documents: docs, folders: folders, workspaceScopes: scopes),
            .document("斟酌笔记/同名.md")
        )
        XCTAssertEqual(
            PathResolver.resolve("本地工作区/斟酌笔记/同名.md", currentDocument: nil, lastOpenedFolder: nil, workspaceNames: wsNames, documents: docs, folders: folders, workspaceScopes: scopes),
            .document("斟酌笔记/同名.md")
        )
        XCTAssertEqual(
            PathResolver.resolve("iCloud/斟酌笔记/同名", currentDocument: nil, lastOpenedFolder: nil, workspaceNames: wsNames, documents: docs, folders: folders, workspaceScopes: scopes),
            .document("iCloud:斟酌笔记/同名.md")
        )
        XCTAssertEqual(
            PathResolver.resolve("iPhone/MDMdE/README", currentDocument: nil, lastOpenedFolder: nil, workspaceNames: wsNames, documents: docs, folders: folders, workspaceScopes: scopes),
            .document("MDMdE/README.md")
        )
        XCTAssertEqual(
            PathResolver.resolve("iPad/MDMdE/README.md", currentDocument: nil, lastOpenedFolder: nil, workspaceNames: wsNames, documents: docs, folders: folders, workspaceScopes: scopes),
            .document("MDMdE/README.md")
        )
        XCTAssertEqual(
            PathResolver.resolve("日记/今天.md", currentDocument: nil, lastOpenedFolder: nil, workspaceNames: wsNames, documents: docs, folders: folders, workspaceScopes: scopes),
            .document("iCloud:日记/今天.md")
        )
        XCTAssertEqual(
            PathResolver.suggestedNewDocumentPath(from: "Workspace/斟酌笔记/新建草稿", currentDocument: nil, defaultWorkspace: "斟酌笔记", workspaceNames: wsNames, documents: docs, folders: folders, workspaceScopes: scopes),
            "斟酌笔记/新建草稿.md"
        )
        XCTAssertEqual(
            PathResolver.suggestedNewDocumentPath(from: "iCloud/斟酌笔记/新建草稿", currentDocument: nil, defaultWorkspace: "斟酌笔记", workspaceNames: wsNames, documents: docs, folders: folders, workspaceScopes: scopes),
            "iCloud:斟酌笔记/新建草稿.md"
        )
        XCTAssertEqual(
            PathResolver.suggestedNewDocumentPath(from: "iPhone/MDMdE/docs/guide", currentDocument: nil, defaultWorkspace: "斟酌笔记", workspaceNames: wsNames, documents: docs, folders: folders, workspaceScopes: scopes),
            "MDMdE/docs/guide.md"
        )

        // 工具栏「＋」遵循默认新建位置（本地 / iCloud）设置，且 iCloud 不可用时自动回落本地
        XCTAssertEqual(
            FileTreeCreateRules.toolbarDestination(
                defaultLocation: .iCloud,
                hasLocalDefaultWorkspace: true,
                hasICloudDefaultWorkspace: true,
                isICloudAvailable: true
            ),
            .iCloudBuiltIn("斟酌笔记")
        )
        XCTAssertEqual(
            FileTreeCreateRules.toolbarDestination(
                defaultLocation: .iCloud,
                hasLocalDefaultWorkspace: true,
                hasICloudDefaultWorkspace: false,
                isICloudAvailable: true
            ),
            .iCloudDocumentsRoot
        )
        XCTAssertEqual(
            FileTreeCreateRules.toolbarDestination(
                defaultLocation: .iCloud,
                hasLocalDefaultWorkspace: true,
                hasICloudDefaultWorkspace: true,
                isICloudAvailable: false
            ),
            .builtIn("斟酌笔记")
        )
        XCTAssertEqual(
            FileTreeCreateRules.promptMessage(destination: .iCloudBuiltIn("斟酌笔记"), defaultName: "未命名.md", showsLongPressHint: false),
            "在iCloud的“斟酌笔记”中创建。不填名称则使用“未命名.md”。"
        )

        // NFC 规范化：NFD 输入转为 NFC
        let nfd = "cafe\u{0301}"
        let nfc = "caf\u{00E9}"
        XCTAssertEqual(FileNameCollisionRules.normalizedNFC(nfd).utf8.map { $0 }, nfc.utf8.map { $0 })
        XCTAssertEqual(DocumentFileNaming.normalizedNewFileName(nfd).utf8.map { $0 }, "\(nfc).md".utf8.map { $0 })
    }

    func testPerDeviceFamilyPreferenceKeysAndPartialOverrides() {
        for field in SyncedPreferenceField.allCases {
            let phoneKey = field.kvsKey(for: .phone)
            let padKey = field.kvsKey(for: .pad)
            XCTAssertNotEqual(phoneKey, padKey)
            XCTAssertLessThanOrEqual(phoneKey.utf8.count, 64)
            XCTAssertLessThanOrEqual(padKey.utf8.count, 64)
        }

        let base = SyncedPreferencesPayload(showsLineNumbers: false, fontSizeOffset: 0, themeRaw: "system", defaultCreateLocationRaw: "local")
        let updated = base.applying([
            .showsLineNumbers: .bool(true),
            .fontSizeOffset: .double(99),
            .defaultCreateLocationRaw: .string("iCloud"),
        ])
        XCTAssertTrue(updated.showsLineNumbers)
        XCTAssertEqual(updated.fontSizeOffset, 8)
        XCTAssertEqual(updated.themeRaw, "system")
        XCTAssertEqual(updated.defaultCreateLocationRaw, "iCloud")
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

        // 外部 iCloud 路径判定：App 专属容器内放行，容器外的 iCloud 路径一律拦截
        let appContainer = "/private/var/mobile/Library/Mobile Documents/iCloud~io~github~mr-drinking~mdmde/Documents"
        XCTAssertFalse(ICloudWorkspaceRules.isExternalICloudPath(
            "/var/mobile/Library/Mobile Documents/iCloud~io~github~mr-drinking~mdmde/Documents/斟酌笔记/今天.md",
            isUbiquitous: true,
            appICloudDocumentsPath: appContainer
        ))
        XCTAssertTrue(ICloudWorkspaceRules.isExternalICloudPath(
            "/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/文稿/外稿.md",
            isUbiquitous: false,
            appICloudDocumentsPath: appContainer
        ))
        XCTAssertTrue(ICloudWorkspaceRules.isExternalICloudPath(
            "/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/笔记",
            isUbiquitous: true,
            appICloudDocumentsPath: appContainer
        ))
        XCTAssertTrue(ICloudWorkspaceRules.isExternalICloudPath(
            "/var/mobile/Library/Mobile Documents/iCloud~io~github~mr-drinking~mdmde/Documents/斟酌笔记",
            isUbiquitous: true,
            appICloudDocumentsPath: nil
        ))
        XCTAssertFalse(ICloudWorkspaceRules.isExternalICloudPath(
            "/var/mobile/Containers/Data/Application/123/Documents/斟酌笔记",
            isUbiquitous: false,
            appICloudDocumentsPath: appContainer
        ))
    }
}
