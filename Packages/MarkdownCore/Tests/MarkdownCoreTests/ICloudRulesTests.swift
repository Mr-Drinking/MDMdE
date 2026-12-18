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

        // 从设备 A 同步到设备 B：A 上的逻辑路径换成规范路径存成条目（本机工作区的不进同步记录，重复的只留一条）
        let entriesOnA = FavoriteEntries.convertingLegacy(
            paths: ["斟酌笔记/本地.md", "日记 2/2026/今天.md", "斟酌（iCloud根目录）/草稿.md", "日记 2/2026/今天.md"],
            folders: [], roots: deviceARoots, now: 100, indexedIsFolder: { _ in false }
        )
        let records = FavoriteEntries.syncRecords(entriesOnA)
        XCTAssertEqual(Set(records.values.map(\.path)), ["日记/2026/今天.md", "草稿.md"])

        // B 上本机自己的收藏留着；别的设备取消收藏的（B 有基线、云端已经没有）跟着去掉
        let gone = FavoriteSyncRecord(path: "项目/已被另一台取消收藏.md", isFolder: false, addedAt: 1)
        let entriesOnB = [
            FavoriteEntry(location: .workspace("本机文件夹/旧藏.md"), isFolder: false, addedAt: 2),
            FavoriteEntry(record: gone),
        ]
        let result = ThreeWayMerge.merge(local: FavoriteEntries.syncRecords(entriesOnB), remote: records, baseline: [gone.key: gone])
        let mergedOnB = FavoriteEntries.applying(result.local, to: entriesOnB)
        XCTAssertEqual(
            FavoriteEntries.displayList(mergedOnB, roots: deviceBRoots, showsICloud: true).map(\.path),
            ["日记/2026/今天.md", "斟酌（iCloud根目录）/草稿.md", "本机文件夹/旧藏.md"]
        )
    }

    /// iCloud 还在连接（映射表是空的）时，收藏照常显示、照常合并：R1 起合并只看规范路径，不等容器接上。
    func testFavoriteMergePreservesLocalWhileICloudStillLoading() {
        let entries = [
            FavoriteEntry(location: .iCloud("日记/今天.md"), isFolder: false, addedAt: 2),
            FavoriteEntry(location: .workspace("斟酌笔记/本地.md"), isFolder: false, addedAt: 1),
        ]
        XCTAssertEqual(
            FavoriteEntries.displayList(entries, roots: [], showsICloud: true).map(\.path),
            ["iCloud:日记/今天.md", "斟酌笔记/本地.md"]
        )
        let local = FavoriteEntries.syncRecords(entries)
        let result = ThreeWayMerge.merge(local: local, remote: [:], baseline: nil)
        XCTAssertEqual(result.local, [:], "没有基线时什么都不删")
        XCTAssertEqual(result.merged, local)
    }

    /// 新设备拿到云端的收藏记录时，大半文件还没同步下来：没下来的也换算成逻辑路径进列表（起始页上灰着），
    /// 本机改收藏时云端的记录不受影响；文件陆续下来以后列表和先后都不变（修复重构计划 3E-6 第 4 件）。
    func testFavoriteMergeListsRemoteEntriesBeforeTheirFilesArrive() {
        let deviceBRoots = [ICloudRootMapping(workspaceName: "iCloud:日记", relativeRoot: "日记")]
        let remote = ["日记/今天.md", "未同步目录/明早.md", "新散稿.md"].enumerated().reduce(into: [String: FavoriteSyncRecord]()) {
            let record = FavoriteSyncRecord(path: $1.element, isFolder: false, addedAt: Double(10 - $1.offset))
            $0[record.key] = record
        }
        var entries = [FavoriteEntry(location: .workspace("本机文件夹/旧藏.md"), isFolder: false, addedAt: 1)]
        let first = ThreeWayMerge.merge(local: FavoriteEntries.syncRecords(entries), remote: remote, baseline: nil)
        entries = FavoriteEntries.applying(first.local, to: entries)
        let firstList = FavoriteEntries.displayList(entries, roots: deviceBRoots, showsICloud: true).map(\.path)
        XCTAssertEqual(firstList, ["iCloud:日记/今天.md", "iCloud:未同步目录/明早.md", "iCloud:新散稿.md", "本机文件夹/旧藏.md"])

        // 这台设备收藏一个本地文件：同步记录不变，不会把别的设备上的收藏抹掉
        entries.append(FavoriteEntry(location: .workspace("本机文件夹/新增本地.md"), isFolder: false, addedAt: 20))
        let second = ThreeWayMerge.merge(local: FavoriteEntries.syncRecords(entries), remote: remote, baseline: first.merged)
        XCTAssertEqual(second.remote, [:])
        XCTAssertEqual(second.local, [:])

        // 「未同步目录」陆续同步下来：列表和先后都不变
        let rootsAfterArrival = deviceBRoots + [ICloudRootMapping(workspaceName: "iCloud:未同步目录", relativeRoot: "未同步目录")]
        XCTAssertEqual(
            FavoriteEntries.displayList(entries, roots: rootsAfterArrival, showsICloud: true).map(\.path),
            ["本机文件夹/新增本地.md"] + firstList
        )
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
        XCTAssertFalse(FileTreeCreateRules.isValidAppRootFolderName("Inbox"))
        XCTAssertTrue(FileTreeCreateRules.isValidAppRootFolderName("外部文稿"))

        XCTAssertTrue(ICloudWorkspaceRules.isGitInsideICloud(hasGitDirectory: true, isInICloud: true))
        XCTAssertFalse(ICloudWorkspaceRules.isGitInsideICloud(hasGitDirectory: true, isInICloud: false))
        XCTAssertTrue(ICloudWorkspaceRules.isMobileDocumentsPath("/var/mobile/Library/Mobile Documents/iCloud~io~github~mr-drinking~mdmde/Documents"))
        XCTAssertFalse(ICloudWorkspaceRules.isMobileDocumentsPath("/var/mobile/Containers/Data/Application/Documents"))
        XCTAssertFalse(ICloudWorkspaceRules.isMobileDocumentsPath("/Volumes/USB/Mobile Documents/note.md"))

        // 外部云盘路径判定：App 专属容器（即便 appICloudDocumentsPath 尚未解析）准确识别为自家容器，外部 iCloud 与第三方云盘一律拦截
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
        // 自家容器在未加载/关闭态下不被误判成外部云盘
        XCTAssertTrue(ICloudWorkspaceRules.isOwnICloudContainerPath(
            "/var/mobile/Library/Mobile Documents/iCloud~io~github~mr-drinking~mdmde/Documents/斟酌笔记",
            containerIdentifier: "iCloud.io.github.mr-drinking.mdmde",
            appICloudDocumentsPath: nil
        ))
        XCTAssertFalse(ICloudWorkspaceRules.isExternalICloudPath(
            "/var/mobile/Library/Mobile Documents/iCloud~io~github~mr-drinking~mdmde/Documents/斟酌笔记",
            isUbiquitous: true,
            appICloudDocumentsPath: nil
        ))
        // 第三方云盘（isUbiquitous == true 且不在自家容器）同样拦截
        XCTAssertTrue(ICloudWorkspaceRules.isExternalICloudPath(
            "/var/mobile/Containers/Shared/AppGroup/Dropbox/notes.md",
            isUbiquitous: true,
            appICloudDocumentsPath: appContainer
        ))
        XCTAssertFalse(ICloudWorkspaceRules.isExternalICloudPath(
            "/var/mobile/Containers/Data/Application/123/Documents/斟酌笔记",
            isUbiquitous: false,
            appICloudDocumentsPath: appContainer
        ))
    }

    func testAuditFixesMergedUploadErrorUnionFavoritesAndEnumValidation() {
        // 1. 纯上传错误合并后不翻成可「立即下载」
        let uploadErr = ICloudItemAvailability.evaluate(
            realFileExists: true,
            placeholderExists: false,
            downloadStage: .current,
            isDownloading: false,
            hasDownloadingError: false,
            isUploading: false,
            hasUploadingError: true,
            hasUnresolvedConflicts: false
        )
        XCTAssertEqual(uploadErr.syncStatus, .error)
        XCTAssertFalse(uploadErr.canRequestDownload)
        let merged = ICloudItemAvailability.merged(uploadErr, .localCurrent)
        XCTAssertEqual(merged.syncStatus, .error)
        XCTAssertFalse(merged.canRequestDownload)

        // 2. 平铺 iCloud 根散文件编解码（首次开启时不再自动取并集，改为比对后由用户选，见 InitialSyncComparison）
        let roots = [ICloudRootMapping(workspaceName: "iCloud:斟酌笔记", relativeRoot: "斟酌笔记")]
        XCTAssertEqual(ICloudFavoriteCodec.canonicalPath(forLogicalPath: "iCloud:草稿.md", roots: roots), "草稿.md")
        XCTAssertEqual(ICloudFavoriteCodec.logicalPath(forCanonicalPath: "草稿.md", roots: roots), "iCloud:草稿.md")

        // 3. 未知未来枚举值不污染 SyncedPreferencesPayload
        let base = SyncedPreferencesPayload()
        let applied = base.applying([
            .themeRaw: .string("futureSepiaTheme"),
            .previewModeRaw: .string("future3D"),
            .showsLineNumbers: .bool(true),
        ])
        XCTAssertEqual(applied.themeRaw, "system")
        XCTAssertEqual(applied.previewModeRaw, "auto")
        XCTAssertTrue(applied.showsLineNumbers)
        XCTAssertEqual(applied.nonDefaultFields(), [.showsLineNumbers])

        // 4. Device 作用域前缀与旧虚拟根路径迁移
        XCTAssertEqual(WorkspacePath.deviceLogicalRoot(forFolderName: "Notes"), "Device:Notes")
        XCTAssertEqual(WorkspacePath.displayPath(of: "Device:Notes/a.md", scopePrefix: "iPhone"), "iPhone/Notes/a.md")
        XCTAssertEqual(WorkspacePath.migratingLegacyLooseRootPath("斟酌（根目录）/草稿.md"), "草稿.md")
        XCTAssertEqual(WorkspacePath.migratingLegacyLooseRootPath("iCloud:斟酌（根目录）/草稿.md"), "iCloud:草稿.md")
        XCTAssertEqual(WorkspacePath.migratingLegacyLooseRootPath("斟酌（根目录）"), "")

        // 5. 地址栏上下文路径优先于分区前缀（不被同名 `iCloud` 子文件夹劫持）
        let docs: Set<String> = ["斟酌笔记/iCloud/x.md", "iCloud:工作/x.md", "草稿.md", "iCloud:云草稿.md"]
        let folders: Set<String> = ["斟酌笔记", "斟酌笔记/iCloud", "iCloud:工作"]
        let res = PathResolver.resolve(
            "iCloud/x.md",
            currentDocument: "斟酌笔记/首页.md",
            lastOpenedFolder: nil,
            workspaceNames: ["斟酌笔记", "iCloud:工作"],
            documents: docs,
            folders: folders,
            workspaceScopes: ["斟酌笔记": .workspace, "iCloud:工作": .iCloud]
        )
        XCTAssertEqual(res, .document("斟酌笔记/iCloud/x.md"))

        // 根目录散文件地址栏解析与链接解析
        XCTAssertEqual(WorkspacePath.resolveLink("other.md", from: "iCloud:云草稿.md"), "iCloud:other.md")
        XCTAssertEqual(
            PathResolver.suggestedNewDocumentPath(
                from: "iCloud/新草稿.md",
                currentDocument: nil,
                defaultWorkspace: "斟酌笔记",
                workspaceNames: ["斟酌笔记", "iCloud:工作"],
                documents: docs,
                folders: folders,
                workspaceScopes: ["斟酌笔记": .workspace, "iCloud:工作": .iCloud]
            ),
            "iCloud:新草稿.md"
        )
        // 同名的普通本地文件夹和外部挂载目录都允许新建
        XCTAssertEqual(
            LocalLinkMatch.resolve("new.md", from: "外部文稿/a.md", files: [], folders: ["外部文稿"]),
            .missing(suggestedPath: "外部文稿/new.md")
        )
        XCTAssertEqual(
            PathResolver.suggestedNewDocumentPath(
                from: "new.md",
                currentDocument: "Device:外部文稿/a.md",
                defaultWorkspace: "斟酌笔记",
                workspaceNames: ["斟酌笔记", "Device:外部文稿"],
                documents: ["Device:外部文稿/a.md"],
                folders: ["斟酌笔记", "Device:外部文稿"],
                workspaceScopes: ["斟酌笔记": .workspace, "Device:外部文稿": .device]
            ),
            "Device:外部文稿/new.md"
        )
        // 根目录附件名禁用保留名与规范化 NFC
        XCTAssertNil(AssetFolderRules.validatedFolderName("Inbox", forbiddingReservedRootNames: true))
        XCTAssertEqual(AssetFolderRules.validatedFolderName("外部文稿", forbiddingReservedRootNames: true), "外部文稿")
        XCTAssertEqual(AssetFolderRules.validatedFolderName("assets", forbiddingReservedRootNames: true), "assets")
    }

    // MARK: 打开同步时云端与本机的比对（修复重构计划 1C）

    private func compare(
        local: SyncedPreferencesPayload = SyncedPreferencesPayload(),
        localFavorites: [String]? = [],
        remote: [SyncedPreferenceField: SyncedPreferenceValue] = [:],
        remoteFavorites: [String]? = nil
    ) -> InitialSyncComparison {
        InitialSyncComparison(
            localPreferences: local,
            localCanonicalFavorites: localFavorites,
            remotePreferences: remote,
            remoteCanonicalFavorites: remoteFavorites
        )
    }

    func testInitialSyncComparisonIdenticalStates() {
        // 两边都是默认值、都没有收藏
        XCTAssertTrue(compare().isIdentical)
        // 云端只存了和默认值不一样的键，本机整套设置正好对得上
        let local = SyncedPreferencesPayload(showsLineNumbers: true, themeRaw: "dark")
        let same = compare(
            local: local,
            localFavorites: ["笔记/甲.md"],
            remote: [.showsLineNumbers: .bool(true), .themeRaw: .string("dark")],
            remoteFavorites: ["笔记/甲.md"]
        )
        XCTAssertTrue(same.isIdentical)
        XCTAssertEqual(same.cloudPreferences, local)
    }

    func testInitialSyncComparisonTreatsMissingCloudKeysAsDefaults() {
        // 本机改过行号，云端没有这个键：算不一样；云端这边的整套设置里行号是默认值
        let localOnly = compare(local: SyncedPreferencesPayload(showsLineNumbers: true), remote: [.themeRaw: .string("dark")])
        XCTAssertTrue(localOnly.preferencesDiffer)
        XCTAssertFalse(localOnly.cloudPreferences.showsLineNumbers)
        XCTAssertEqual(localOnly.cloudPreferences.themeRaw, "dark")
        // 本机是默认值，云端改过：同样算不一样（选以本机为准时默认值要盖得掉云端的改动）
        let cloudOnly = compare(remote: [.fontSizeOffset: .double(2)])
        XCTAssertTrue(cloudOnly.preferencesDiffer)
        XCTAssertFalse(cloudOnly.favoritesDiffer)
        XCTAssertFalse(cloudOnly.isIdentical)
    }

    func testInitialSyncComparisonIgnoresInvalidCloudValues() {
        // 越界的字号、认不出的主题当作云端没有这个键
        let invalid = compare(remote: [.maxLineWidth: .double(123), .themeRaw: .string("来自未来的主题")])
        XCTAssertTrue(invalid.isIdentical)
        XCTAssertEqual(invalid.cloudPreferences, SyncedPreferencesPayload())
    }

    func testInitialSyncComparisonFavoritesIgnoreOrderAndMissingRecord() {
        // 只看有哪些收藏，不看顺序，也不看首尾的斜杠
        XCTAssertFalse(compare(localFavorites: ["甲.md", "笔记/乙.md"], remoteFavorites: ["/笔记/乙.md", "甲.md"]).favoritesDiffer)
        // 云端没有收藏记录按空的算
        XCTAssertFalse(compare(localFavorites: [], remoteFavorites: nil).favoritesDiffer)
        XCTAssertFalse(compare(localFavorites: [], remoteFavorites: []).favoritesDiffer)
        XCTAssertTrue(compare(localFavorites: ["甲.md"], remoteFavorites: nil).favoritesDiffer)
        XCTAssertTrue(compare(localFavorites: [], remoteFavorites: ["甲.md"]).favoritesDiffer)
        XCTAssertTrue(compare(localFavorites: ["甲.md"], remoteFavorites: ["乙.md"]).favoritesDiffer)
    }

    func testInitialSyncComparisonSkipsFavoritesWhenLocalOnesAreUnknown() {
        // iCloud 云盘没开时本机的 iCloud 收藏算不出来：不比收藏
        let unknown = compare(localFavorites: nil, remoteFavorites: ["甲.md"])
        XCTAssertFalse(unknown.favoritesDiffer)
        XCTAssertTrue(unknown.isIdentical)
        XCTAssertEqual(unknown.cloudCanonicalFavorites, ["甲.md"])
    }
}
