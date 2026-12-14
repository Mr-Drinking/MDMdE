// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

private final class InMemoryCloudKVStore: KeyValueCloudStoring {
    var dataStorage: [String: Data] = [:]
    var arrayStorage: [String: [String]] = [:]
    var synchronizeCount = 0

    func data(forKey key: String) -> Data? { dataStorage[key] }
    func stringArray(forKey key: String) -> [String]? { arrayStorage[key] }
    func set(_ data: Data?, forKey key: String) { dataStorage[key] = data }
    func set(_ strings: [String]?, forKey key: String) { arrayStorage[key] = strings }

    @discardableResult
    func synchronize() -> Bool {
        synchronizeCount += 1
        return true
    }

    var notificationObject: AnyObject? { nil }
}

@MainActor
final class ICloudSyncTests: XCTestCase {

    private func makeIsolatedDirectories() throws -> (root: URL, localDocs: URL, iCloudDocs: URL, defaults: UserDefaults, suite: String) {
        let suite = "mdmde.icloud.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let localDocs = root.appending(path: "LocalDocuments", directoryHint: .isDirectory)
        let iCloudDocs = root.appending(path: "ICloudDocuments", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: localDocs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: iCloudDocs, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        return (root, localDocs, iCloudDocs, defaults, suite)
    }

    func testICloudContainerFlattensTopLevelFoldersAndDeduplicatesWithLocalNames() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default

        // 本机与 iCloud 同时存在「日记」文件夹
        try fm.createDirectory(at: env.localDocs.appending(path: "日记", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try fm.createDirectory(at: env.iCloudDocs.appending(path: "日记", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try fm.createDirectory(at: env.iCloudDocs.appending(path: "项目", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("# 云端日记\n".utf8).write(to: env.iCloudDocs.appending(path: "日记/今天.md"))
        try Data("# 散稿\n".utf8).write(to: env.iCloudDocs.appending(path: "草稿.md"))

        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            iCloudDocumentsDirectoryURL: env.iCloudDocs
        )

        let localDiary = try XCTUnwrap(store.workspace(named: "日记"))
        let iCloudDiary = try XCTUnwrap(store.workspace(named: "日记 2"))
        let iCloudProject = try XCTUnwrap(store.workspace(named: "项目"))
        let iCloudLoose = try XCTUnwrap(store.workspace(named: WorkspaceStore.iCloudLooseFilesWorkspaceName))

        XCTAssertEqual(localDiary.kind, .local)
        XCTAssertEqual(localDiary.origin, .appDocumentsFolder)

        XCTAssertEqual(iCloudDiary.kind, .iCloud)
        XCTAssertEqual(iCloudDiary.origin, .iCloudDocumentsFolder)
        XCTAssertEqual(iCloudProject.kind, .iCloud)
        XCTAssertEqual(iCloudLoose.origin, .iCloudDocumentsLooseFiles)
        XCTAssertNil(store.transferURL(for: iCloudLoose.name))

        XCTAssertTrue(store.isFile("日记 2/今天.md"))
        XCTAssertTrue(store.isFile("\(WorkspaceStore.iCloudLooseFilesWorkspaceName)/草稿.md"))

        // 本机「日记」与 iCloud「日记 2」的附件设置相互独立，且改名跟随
        store.setAssetFolderSetting(AssetFolderSetting(placement: .topmost, folderName: "local-assets"), for: localDiary)
        store.setAssetFolderSetting(AssetFolderSetting(placement: .nearest, folderName: "cloud-assets"), for: iCloudDiary)
        XCTAssertEqual(store.assetFolderSetting(for: localDiary).folderName, "local-assets")
        XCTAssertEqual(store.assetFolderSetting(for: iCloudDiary).folderName, "cloud-assets")

        let renamed = try await store.rename(path: "日记 2", to: "云端日记")
        XCTAssertEqual(renamed, "云端日记")
        let renamedWS = try XCTUnwrap(store.workspace(named: "云端日记"))
        XCTAssertEqual(store.assetFolderSetting(for: renamedWS).folderName, "cloud-assets")
        XCTAssertEqual(store.assetFolderSetting(for: localDiary).folderName, "local-assets")
    }

    func testICloudPlaceholderScanningCollisionAndDeduplication() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default
        let notesDir = env.iCloudDocs.appending(path: "随笔", directoryHint: .isDirectory)
        try fm.createDirectory(at: notesDir, withIntermediateDirectories: true)

        // 云端尚未下载的占位符与普通隐藏文件
        let placeholder = notesDir.appending(path: ".待下载.md.icloud")
        try Data("placeholder-plist".utf8).write(to: placeholder)
        try Data("hidden".utf8).write(to: notesDir.appending(path: ".DS_Store"))
        try Data("hidden-placeholder".utf8).write(to: notesDir.appending(path: "..secret.icloud"))

        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            iCloudDocumentsDirectoryURL: env.iCloudDocs
        )

        XCTAssertTrue(store.isFile("随笔/待下载.md"))
        XCTAssertFalse(store.isFile("随笔/.DS_Store"))
        XCTAssertFalse(store.isFile("随笔/.secret"))
        XCTAssertEqual(store.syncStatus(for: "随笔/待下载.md"), .notDownloaded)
        XCTAssertTrue(store.isCloudOnlyFile("随笔/待下载.md"))
        XCTAssertEqual(store.placeholderURL(for: "随笔/待下载.md")?.lastPathComponent, ".待下载.md.icloud")
        // 未下载的占位符文件绝不能被当成普通文本读进全局搜索
        XCTAssertNil(store.readTextFromDisk(at: "随笔/待下载.md"))
        // 同名校验必须识别占位符还原后的真实名字（不区分大小写）
        XCTAssertEqual(store.conflictingChildName(for: "待下载.MD", inFolder: "随笔"), "待下载.md")

        // 当真实文件下载到位与占位符短暂共存时，真实文件优先且状态切回 current
        try Data("# 已下载正文\n".utf8).write(to: notesDir.appending(path: "待下载.md"))
        await store.rescanAllWorkspacesAsync()
        XCTAssertNil(store.placeholderURL(for: "随笔/待下载.md"))
        XCTAssertFalse(store.isCloudOnlyFile("随笔/待下载.md"))
        XCTAssertEqual(store.readTextFromDisk(at: "随笔/待下载.md"), "# 已下载正文\n")

        // 直接删除占位符文件无需先下载
        let placeholder2 = notesDir.appending(path: ".未下载删除.md.icloud")
        try Data("placeholder".utf8).write(to: placeholder2)
        await store.rescanAllWorkspacesAsync()
        XCTAssertTrue(store.isFile("随笔/未下载删除.md"))
        let deleted = try await store.trashOrDelete(paths: ["随笔/未下载删除.md"], permanently: true)
        XCTAssertEqual(deleted.deletedPaths, ["随笔/未下载删除.md"])
        XCTAssertFalse(fm.fileExists(atPath: placeholder2.path))
    }

    func testICloudRootCreationMoveAndGitMutexWarning() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default
        let gitInICloud = env.iCloudDocs.appending(path: "误放仓库", directoryHint: .isDirectory)
        try fm.createDirectory(at: gitInICloud.appending(path: ".git", directoryHint: .isDirectory), withIntermediateDirectories: true)

        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            iCloudDocumentsDirectoryURL: env.iCloudDocs
        )

        // iCloud 与 Git 互斥：包含 .git 的 iCloud 文件夹仍归入 iCloud 并挂警示标记
        let repoWS = try XCTUnwrap(store.workspace(named: "误放仓库"))
        XCTAssertEqual(repoWS.kind, .iCloud)
        XCTAssertTrue(repoWS.hasGitInsideICloudWarning)

        // 在 iCloud 根目录创建与本机「斟酌笔记」同名的顶级文件夹，自动分配序号
        let createdFolder = try await store.createFolder(at: .iCloudDocumentsRoot, named: WorkspaceStore.defaultWorkspaceName)
        XCTAssertEqual(createdFolder, "\(WorkspaceStore.defaultWorkspaceName) 2")
        XCTAssertEqual(store.workspace(named: createdFolder)?.origin, .iCloudDocumentsFolder)

        // 在 iCloud 根目录直接新建散文稿
        let createdDoc = try await store.createDocument(at: .iCloudDocumentsRoot, named: "灵感")
        XCTAssertEqual(createdDoc, "\(WorkspaceStore.iCloudLooseFilesWorkspaceName)/灵感.md")
        XCTAssertTrue(store.isFile(createdDoc))

        // 把本机文稿一键移动到 iCloud 根目录
        let localDoc = try await store.createDocument(in: WorkspaceStore.defaultWorkspaceName, named: "待上传")
        let moved = try await store.moveToICloudDocumentsRoot(paths: [localDoc])
        XCTAssertEqual(moved.mapping[localDoc], "\(WorkspaceStore.iCloudLooseFilesWorkspaceName)/待上传.md")
        XCTAssertTrue(store.isFile("\(WorkspaceStore.iCloudLooseFilesWorkspaceName)/待上传.md"))
        XCTAssertFalse(store.isFile(localDoc))
    }

    func testPreferencesAndICloudFavoritesSyncAcrossDevicesWithDifferentLocalCollisions() async throws {
        let sharedCloudKV = InMemoryCloudKVStore()

        // 设备 A：本机有「日记」，因此 iCloud 里的「日记」被命名为「日记 2」
        let envA = try makeIsolatedDirectories()
        try FileManager.default.createDirectory(at: envA.localDocs.appending(path: "日记", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("本机私密".utf8).write(to: envA.localDocs.appending(path: "日记/私密.md"))

        // 共用同一份模拟 iCloud 容器目录
        let sharedICloudDocs = envA.iCloudDocs
        try FileManager.default.createDirectory(at: sharedICloudDocs.appending(path: "日记", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("云端日记".utf8).write(to: sharedICloudDocs.appending(path: "日记/今天.md"))

        let storeA = WorkspaceStore(
            defaults: envA.defaults,
            documentsDirectoryURL: envA.localDocs,
            iCloudDocumentsDirectoryURL: sharedICloudDocs
        )
        let prefSyncA = CloudPreferencesSync(cloudStore: sharedCloudKV, defaults: envA.defaults)
        let sharedA = SharedAppStore(store: storeA, defaults: envA.defaults, preferencesSync: prefSyncA)

        // 设备 A 修改通用偏好，并同时收藏本机文件与 iCloud 文件
        sharedA.editorPreferences.showsLineNumbers = true
        sharedA.editorPreferences.theme = .dark
        sharedA.imagePasteFormat = .heif
        sharedA.favorites = ["日记/私密.md", "日记 2/今天.md"]

        // 设备 B：本机没有「日记」，因此同一份 iCloud 文件夹叫「日记」
        let envB = try makeIsolatedDirectories()
        let storeB = WorkspaceStore(
            defaults: envB.defaults,
            documentsDirectoryURL: envB.localDocs,
            iCloudDocumentsDirectoryURL: sharedICloudDocs
        )
        let prefSyncB = CloudPreferencesSync(cloudStore: sharedCloudKV, defaults: envB.defaults)
        let sharedB = SharedAppStore(store: storeB, defaults: envB.defaults, preferencesSync: prefSyncB)

        // 设备 B 同步到设备 A 的偏好，且 iCloud 收藏自动映射成设备 B 的「日记/今天.md」，不含设备 A 的本机私密文件
        XCTAssertTrue(sharedB.editorPreferences.showsLineNumbers)
        XCTAssertEqual(sharedB.editorPreferences.theme, .dark)
        XCTAssertEqual(sharedB.imagePasteFormat, .heif)
        XCTAssertEqual(sharedB.favorites, ["日记/今天.md"])

        // 设备 B 修改设置并模拟推送通知回到设备 A
        sharedB.previewMode = .split
        prefSyncA.handleExternalChange(
            reason: NSUbiquitousKeyValueStoreServerChange,
            changedKeys: [CloudPreferencesSync.preferencesKey]
        )
        XCTAssertEqual(sharedA.previewMode, .split)

        // 设备 A 关闭同步后，云端变更不再覆盖设备 A
        sharedA.syncsPreferencesWithICloud = false
        sharedB.previewMode = .inPlace
        prefSyncA.handleExternalChange(
            reason: NSUbiquitousKeyValueStoreServerChange,
            changedKeys: [CloudPreferencesSync.preferencesKey]
        )
        XCTAssertEqual(sharedA.previewMode, .split)
    }

    func testPendingICloudLoadPreservesSavedFavoritesUntilContainerResolves() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default
        try fm.createDirectory(at: env.iCloudDocs.appending(path: "随笔", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("内容".utf8).write(to: env.iCloudDocs.appending(path: "随笔/草稿.md"))

        // 模拟上次启动已经记下 iCloud 顶级工作区名「随笔」与其中的收藏
        env.defaults.set(["随笔"], forKey: "mdmde_lastKnownICloudWorkspaces_v1")
        env.defaults.set(["随笔/草稿.md"], forKey: "mdmde_favorites_v1")

        let loadingStore = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            initialICloudState: .loading
        )
        // containerResolver 返回的容器根目录下面需要有 Documents/
        let fakeContainer = env.root.appending(path: "FakeContainer", directoryHint: .isDirectory)
        let fakeDocs = fakeContainer.appending(path: "Documents", directoryHint: .isDirectory)
        try fm.createDirectory(at: fakeDocs.appending(path: "随笔", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("内容".utf8).write(to: fakeDocs.appending(path: "随笔/草稿.md"))

        let resolverService = ICloudSyncService(
            startsMetadataQuery: false,
            hasIdentityToken: { true },
            containerResolver: { _ in fakeContainer }
        )
        let shared = SharedAppStore(store: loadingStore, defaults: env.defaults, iCloudSync: resolverService)

        // 加载期绝不误删历史 iCloud 收藏
        XCTAssertEqual(shared.favorites, ["随笔/草稿.md"])

        for _ in 0..<100 where loadingStore.isICloudContainerLoading {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(loadingStore.isICloudContainerAvailable)
        XCTAssertTrue(loadingStore.isFile("随笔/草稿.md"))
        XCTAssertEqual(shared.favorites, ["随笔/草稿.md"])
    }

    func testPreviewAssetResolverAcceptsExactCaseICloudPlaceholder() throws {
        let env = try makeIsolatedDirectories()
        let assetsDir = env.iCloudDocs.appending(path: "assets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        let placeholder = assetsDir.appending(path: ".Demo.png.icloud")
        try Data("placeholder".utf8).write(to: placeholder)

        let handler = WorkspaceAssetSchemeHandler()
        handler.workspaceRootURL = env.iCloudDocs

        let exactURL = try XCTUnwrap(URL(string: "mdmde-asset://ws/assets/Demo.png"))
        let resolved = try XCTUnwrap(handler.resolveAssetLocation(exactURL))
        XCTAssertEqual(resolved.fileURL.lastPathComponent, "Demo.png")
        XCTAssertEqual(resolved.placeholderURL?.lastPathComponent, ".Demo.png.icloud")

        let wrongCaseURL = try XCTUnwrap(URL(string: "mdmde-asset://ws/assets/demo.png"))
        XCTAssertNil(handler.resolveAssetLocation(wrongCaseURL))
    }
}
