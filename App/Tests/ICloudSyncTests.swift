// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

final class InMemoryCloudKVStore: KeyValueCloudStoring {
    var boolStorage: [String: Bool] = [:]
    var doubleStorage: [String: Double] = [:]
    var stringStorage: [String: String] = [:]
    var arrayStorage: [String: [String]] = [:]
    var dictionaryStorage: [String: [String: Any]] = [:]
    var synchronizeCount = 0
    /// 经 `set`、`removeObject` 写过的键，按先后记下（测试直接改上面几个字典来模拟云端来的数据，不记在这里）。
    var writtenKeys: [String] = []

    func bool(forKey key: String) -> Bool? { boolStorage[key] }
    func double(forKey key: String) -> Double? { doubleStorage[key] }
    func string(forKey key: String) -> String? { stringStorage[key] }
    func stringArray(forKey key: String) -> [String]? { arrayStorage[key] }
    func dictionary(forKey key: String) -> [String: Any]? { dictionaryStorage[key] }
    func set(_ value: Bool, forKey key: String) { boolStorage[key] = value; writtenKeys.append(key) }
    func set(_ value: Double, forKey key: String) { doubleStorage[key] = value; writtenKeys.append(key) }
    func set(_ value: String, forKey key: String) { stringStorage[key] = value; writtenKeys.append(key) }
    func set(_ strings: [String]?, forKey key: String) { arrayStorage[key] = strings; writtenKeys.append(key) }
    func set(_ dictionary: [String: Any], forKey key: String) { dictionaryStorage[key] = dictionary; writtenKeys.append(key) }
    func removeObject(forKey key: String) {
        boolStorage[key] = nil
        doubleStorage[key] = nil
        stringStorage[key] = nil
        arrayStorage[key] = nil
        dictionaryStorage[key] = nil
        writtenKeys.append(key)
    }
    var allKeys: [String] {
        Array(Set(boolStorage.keys).union(doubleStorage.keys).union(stringStorage.keys).union(arrayStorage.keys).union(dictionaryStorage.keys))
    }

    /// 写过的内容键：去掉云端标记（R1b：第一次合并、打开同步时云端没有标记就写一个）。断言「没往云端写内容」用它。
    var writtenDataKeys: [String] { writtenKeys.filter { $0 != PreferencesSyncEngine.cloudMarkerKey } }

    /// 没有任何设置键（云端标记不算设置）。
    var isPreferencesEmpty: Bool {
        boolStorage.isEmpty && doubleStorage.isEmpty
            && stringStorage.keys.allSatisfy { $0 == PreferencesSyncEngine.cloudMarkerKey }
    }

    // MARK: 收藏（R1：每条一个键）

    /// 模拟别的设备写进云端的收藏（不记在 `writtenKeys`）：第一条最新，收藏时间从 `newest` 起每条早一秒。
    func putFavorites(_ paths: [String], folders: Set<String> = [], newest: Double = 1_000) {
        for (i, path) in paths.enumerated() {
            let record = FavoriteSyncRecord(path: path, isFolder: folders.contains(path), addedAt: newest - Double(i))
            dictionaryStorage[record.key] = record.propertyList
        }
    }

    /// 模拟别的设备取消收藏。
    func dropFavorites(_ paths: [String]) {
        for path in paths { dictionaryStorage[FavoriteSyncKey.key(forCanonicalPath: path)] = nil }
    }

    /// 云端的收藏记录，按收藏时间从新到旧。
    var favoriteRecords: [FavoriteSyncRecord] {
        dictionaryStorage.filter { FavoriteSyncKey.isFavoriteKey($0.key) }
            .compactMap { FavoriteSyncRecord(propertyList: $0.value) }
            .sorted { $0.addedAt != $1.addedAt ? $0.addedAt > $1.addedAt : $0.path < $1.path }
    }

    /// 云端收藏的规范路径，按收藏时间从新到旧。
    var favoritePaths: [String] { favoriteRecords.map(\.path) }

    @discardableResult
    func synchronize() -> Bool {
        synchronizeCount += 1
        return true
    }

    var notificationObject: AnyObject? { nil }
}

extension SharedAppStore {
    /// 测试用：把收藏换成这几条，第一条最新（先依次取消原有的，再倒着收藏）。
    func replaceFavorites(_ paths: [String]) {
        for path in favorites { toggleFavorite(path) }
        for path in paths.reversed() { toggleFavorite(path) }
    }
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

    /// 等容器接好以后文件索引也跟上（最多约 2 秒）。`updateICloudState` 先改容器状态、再等扫描把索引套上，
    /// 只等「不再是加载中」就去查索引，会卡在这两步之间，偶尔误报失败。
    private func waitUntilIndexed(_ path: String, in store: WorkspaceStore) async throws {
        for _ in 0..<100 where !store.isFile(path) {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testICloudContainerFlattensTopLevelFoldersAndDeduplicatesWithLocalNames() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default

        // 本机与 iCloud 同时存在「日记」文件夹，以及本机 Git 仓库「代码」
        try fm.createDirectory(at: env.localDocs.appending(path: "日记", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try fm.createDirectory(at: env.localDocs.appending(path: "代码/.git", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("# README\n".utf8).write(to: env.localDocs.appending(path: "代码/README.md"))
        try fm.createDirectory(at: env.iCloudDocs.appending(path: "日记", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try fm.createDirectory(at: env.iCloudDocs.appending(path: "项目", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("# 云端日记\n".utf8).write(to: env.iCloudDocs.appending(path: "日记/今天.md"))
        try Data("# 散稿\n".utf8).write(to: env.iCloudDocs.appending(path: "草稿.md"))

        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            iCloudDocumentsDirectoryURL: env.iCloudDocs,
            localDevicePrefix: "iPhone"
        )

        let localDiary = try XCTUnwrap(store.workspace(named: "日记"))
        let localGit = try XCTUnwrap(store.workspace(named: "代码"))
        let iCloudDiary = try XCTUnwrap(store.workspace(named: "iCloud:日记"))
        let iCloudProject = try XCTUnwrap(store.workspace(named: "iCloud:项目"))

        // App 内部目录（含本地 Git 仓库）统一归属「本地工作区」，Git 仅靠 isGitRepository（图标）区分
        XCTAssertEqual(localDiary.section, .workspace)
        XCTAssertFalse(localDiary.isGitRepository)
        XCTAssertEqual(localDiary.origin, .appDocumentsFolder)
        XCTAssertEqual(localDiary.displayName, "日记")
        XCTAssertEqual(localGit.section, .workspace)
        XCTAssertTrue(localGit.isGitRepository)

        // iCloud 容器使用 `iCloud:` 内部作用域隔离，归属「iCloud工作区」，展示名不再追加「 2」；
        // 根目录散文稿不再包进虚拟「斟酌（根目录）」文件夹，而是直接扁平列在对应分区下方
        XCTAssertEqual(iCloudDiary.section, .iCloud)
        XCTAssertTrue(iCloudDiary.isICloud)
        XCTAssertEqual(iCloudDiary.origin, .iCloudDocumentsFolder)
        XCTAssertEqual(iCloudDiary.displayName, "日记")
        XCTAssertEqual(iCloudProject.section, .iCloud)
        XCTAssertEqual(iCloudProject.displayName, "项目")
        XCTAssertEqual(store.rootLooseFiles(in: .iCloud), ["iCloud:草稿.md"])
        XCTAssertTrue(store.isRootLooseFile("iCloud:草稿.md"))
        XCTAssertEqual(store.displayPath(of: "iCloud:草稿.md"), "iCloud/草稿.md")
        XCTAssertEqual(store.displayParent(of: "iCloud:草稿.md"), "iCloud")

        // 挂载一个工作区外的本机 Git 文件夹：独立归属「我的iPhone」（内部作用域 Device:，显示前缀 iPhone/）
        let externalRepo = env.root.appending(path: "ExternalRepo", directoryHint: .isDirectory)
        try fm.createDirectory(at: externalRepo.appending(path: ".git", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("# External\n".utf8).write(to: externalRepo.appending(path: "GUIDE.md"))
        let mountedExternal = try await store.mountExternalFolder(url: externalRepo)
        XCTAssertEqual(mountedExternal.section, .device)
        XCTAssertTrue(WorkspacePath.isDeviceScopePath(mountedExternal.name))
        XCTAssertTrue(mountedExternal.isGitRepository)

        XCTAssertTrue(store.isFile("iCloud:日记/今天.md"))
        XCTAssertTrue(store.isFile("iCloud:草稿.md"))

        // 统一展示路径：本地工作区为 Workspace/，iCloud工作区为 iCloud/，外部文件夹为 iPhone/（iPad 上为 iPad/）
        XCTAssertEqual(store.displayPath(of: "日记"), "Workspace/日记")
        XCTAssertEqual(store.displayPath(of: "代码/README.md"), "Workspace/代码/README.md")
        XCTAssertEqual(store.displayPath(of: "iCloud:日记/今天.md"), "iCloud/日记/今天.md")
        XCTAssertEqual(store.displayParent(of: "iCloud:日记/今天.md"), "iCloud/日记")
        XCTAssertEqual(store.displayParent(of: "iCloud:日记"), "iCloud")
        XCTAssertEqual(store.displayPath(of: "\(mountedExternal.name)/GUIDE.md"), "iPhone/ExternalRepo/GUIDE.md")
        XCTAssertEqual(store.displayParent(of: mountedExternal.name), "iPhone")

        // 拷贝路径设置：相对路径 vs 绝对路径；地址栏胶囊显示相对路径，点进去编辑显示绝对路径
        let shared = SharedAppStore(store: store, defaults: env.defaults)
        let win = WindowModel(shared: shared)
        win.openFile("iCloud:日记/今天.md")
        XCTAssertEqual(win.currentAddressDisplayText, "今天.md")
        XCTAssertEqual(win.currentEditableAddress, "iCloud/日记/今天.md")
        XCTAssertEqual(win.currentDocument, "iCloud:日记/今天.md")
        win.openFile("iCloud:草稿.md")
        XCTAssertEqual(win.currentAddressDisplayText, "草稿.md")
        XCTAssertEqual(win.currentEditableAddress, "iCloud/草稿.md")
        XCTAssertEqual(win.currentDocument, "iCloud:草稿.md")
        win.openFile("代码/README.md")
        XCTAssertEqual(win.currentAddressDisplayText, "README.md")
        XCTAssertEqual(win.currentEditableAddress, "Workspace/代码/README.md")
        win.openFile("\(mountedExternal.name)/GUIDE.md")
        XCTAssertEqual(win.currentAddressDisplayText, "GUIDE.md")
        XCTAssertEqual(win.currentEditableAddress, "iPhone/ExternalRepo/GUIDE.md")

        win.copyPathStyle = .relative
        XCTAssertEqual(win.copyablePath(of: "iCloud:日记/今天.md"), "今天.md")
        XCTAssertEqual(win.copyablePath(of: "代码/README.md"), "README.md")
        XCTAssertEqual(win.copyablePath(of: "\(mountedExternal.name)/GUIDE.md"), "GUIDE.md")
        win.copyPathStyle = .absolute
        XCTAssertEqual(win.copyablePath(of: "iCloud:日记/今天.md"), "iCloud/日记/今天.md")
        XCTAssertEqual(win.copyablePath(of: "代码/README.md"), "Workspace/代码/README.md")
        XCTAssertEqual(win.copyablePath(of: "\(mountedExternal.name)/GUIDE.md"), "iPhone/ExternalRepo/GUIDE.md")

        // 本机「日记」与 iCloud「iCloud:日记」的附件设置相互独立，且改名跟随
        store.setAssetFolderSetting(AssetFolderSetting(placement: .topmost, folderName: "local-assets"), for: localDiary)
        store.setAssetFolderSetting(AssetFolderSetting(placement: .nearest, folderName: "cloud-assets"), for: iCloudDiary)
        XCTAssertEqual(store.assetFolderSetting(for: localDiary).folderName, "local-assets")
        XCTAssertEqual(store.assetFolderSetting(for: iCloudDiary).folderName, "cloud-assets")

        let renamed = try await store.rename(path: "iCloud:日记", to: "云端日记")
        XCTAssertEqual(renamed, "iCloud:云端日记")
        let renamedWS = try XCTUnwrap(store.workspace(named: "iCloud:云端日记"))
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

        XCTAssertTrue(store.isFile("iCloud:随笔/待下载.md"))
        XCTAssertFalse(store.isFile("iCloud:随笔/.DS_Store"))
        XCTAssertFalse(store.isFile("iCloud:随笔/.secret"))
        XCTAssertEqual(store.syncStatus(for: "iCloud:随笔/待下载.md"), .notDownloaded)
        XCTAssertTrue(store.isCloudOnlyFile("iCloud:随笔/待下载.md"))
        XCTAssertEqual(store.placeholderURL(for: "iCloud:随笔/待下载.md")?.lastPathComponent, ".待下载.md.icloud")
        // 未下载的占位符文件绝不能被当成普通文本读进全局搜索
        XCTAssertNil(store.readTextFromDisk(at: "iCloud:随笔/待下载.md"))
        // 同名校验必须识别占位符还原后的真实名字（不区分大小写）
        let targets = await store.replacementTargets(["iCloud:随笔/待下载.md"], in: "iCloud:随笔", policy: .replace)
        XCTAssertEqual(targets, ["iCloud:随笔/待下载.md"], "占位符也算同名")

        // 当真实文件下载到位与占位符短暂共存时，真实文件优先且状态切回 current
        try Data("# 已下载正文\n".utf8).write(to: notesDir.appending(path: "待下载.md"))
        await store.rescanAllWorkspacesAsync()
        XCTAssertNil(store.placeholderURL(for: "iCloud:随笔/待下载.md"))
        XCTAssertFalse(store.isCloudOnlyFile("iCloud:随笔/待下载.md"))
        XCTAssertEqual(store.readTextFromDisk(at: "iCloud:随笔/待下载.md"), "# 已下载正文\n")

        // 直接删除占位符文件无需先下载
        let placeholder2 = notesDir.appending(path: ".未下载删除.md.icloud")
        try Data("placeholder".utf8).write(to: placeholder2)
        await store.rescanAllWorkspacesAsync()
        XCTAssertTrue(store.isFile("iCloud:随笔/未下载删除.md"))
        let deleted = try await store.trashOrDelete(paths: ["iCloud:随笔/未下载删除.md"], permanently: true)
        XCTAssertEqual(deleted.deletedPaths, ["iCloud:随笔/未下载删除.md"])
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

        // iCloud 与 Git 互斥：包含 .git 的 iCloud 文件夹仍归入 iCloud工作区 并挂警示标记
        let repoWS = try XCTUnwrap(store.workspace(named: "iCloud:误放仓库"))
        XCTAssertEqual(repoWS.section, .iCloud)
        XCTAssertFalse(repoWS.isGitRepository)
        XCTAssertTrue(repoWS.hasGitInsideICloudWarning)

        // 在 iCloud 根目录创建与本机「斟酌笔记」同名的顶级文件夹：作用域隔离，逻辑根为 iCloud:斟酌笔记，展示名为「斟酌笔记」
        let createdFolder = try await store.createFolder(at: .iCloudDocumentsRoot, named: WorkspaceStore.defaultWorkspaceName)
        XCTAssertEqual(createdFolder, WorkspaceStore.iCloudDefaultWorkspacePath)
        XCTAssertEqual(store.workspace(named: createdFolder)?.displayName, WorkspaceStore.defaultWorkspaceName)
        XCTAssertEqual(store.workspace(named: createdFolder)?.origin, .iCloudDocumentsFolder)

        // 在 iCloud 根目录直接新建散文稿（扁平挂载，不包裹虚拟根目录）
        let createdDoc = try await store.createDocument(at: .iCloudDocumentsRoot, named: "灵感")
        XCTAssertEqual(createdDoc, "iCloud:灵感.md")
        XCTAssertTrue(store.isFile(createdDoc))
        XCTAssertTrue(store.isRootLooseFile(createdDoc))

        // 把本机文稿一键移动到 iCloud 根目录
        let localDoc = try await store.createDocument(in: WorkspaceStore.defaultWorkspaceName, named: "待上传")
        let moved = try await store.moveToICloudDocumentsRoot(paths: [localDoc])
        XCTAssertEqual(moved.mapping[localDoc], "iCloud:待上传.md")
        XCTAssertTrue(store.isFile("iCloud:待上传.md"))
        XCTAssertFalse(store.isFile(localDoc))

        // 把 iCloud 根目录文稿移回本地根目录
        let movedBack = try await store.moveToLocalDocumentsRoot(paths: ["iCloud:待上传.md"])
        XCTAssertEqual(movedBack.mapping["iCloud:待上传.md"], "待上传.md")
        XCTAssertTrue(store.isRootLooseFile("待上传.md"))
        XCTAssertFalse(store.isFile("iCloud:待上传.md"))
    }

    func testPreferencesPerDeviceFamilyAndICloudFavoritesSyncAcrossDevices() async throws {
        let sharedCloudKV = InMemoryCloudKVStore()

        // iPhone A：本机与 iCloud 均有「日记」（开启偏好与收藏同步）
        let envA = try makeIsolatedDirectories()
        envA.defaults.set(true, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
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
        let prefSyncA = CloudPreferencesSync(cloudStore: sharedCloudKV, defaults: envA.defaults, deviceFamily: .phone)
        let sharedA = SharedAppStore(store: storeA, defaults: envA.defaults, preferencesSync: prefSyncA)

        // iPhone A 修改通用偏好，并同时收藏本机文件与 iCloud 文件
        sharedA.editorPreferences.showsLineNumbers = true
        sharedA.editorPreferences.theme = .dark
        sharedA.imagePasteFormat = .heif
        sharedA.defaultCreateLocation = .iCloud
        sharedA.copyPathStyle = .absolute
        sharedA.replaceFavorites(["日记/私密.md", "iCloud:日记/今天.md"])

        // iPhone B（同类设备）：开启同步后同步到 iPhone A 的偏好和 iCloud 收藏，不含本机私密文件
        let envB = try makeIsolatedDirectories()
        envB.defaults.set(true, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
        let storeB = WorkspaceStore(
            defaults: envB.defaults,
            documentsDirectoryURL: envB.localDocs,
            iCloudDocumentsDirectoryURL: sharedICloudDocs
        )
        let prefSyncB = CloudPreferencesSync(cloudStore: sharedCloudKV, defaults: envB.defaults, deviceFamily: .phone)
        let sharedB = SharedAppStore(store: storeB, defaults: envB.defaults, preferencesSync: prefSyncB)

        XCTAssertTrue(sharedB.editorPreferences.showsLineNumbers)
        XCTAssertEqual(sharedB.editorPreferences.theme, .dark)
        XCTAssertEqual(sharedB.imagePasteFormat, .heif)
        XCTAssertEqual(sharedB.defaultCreateLocation, .iCloud)
        XCTAssertEqual(sharedB.copyPathStyle, .absolute)
        XCTAssertEqual(sharedB.favorites, ["iCloud:日记/今天.md"])

        // iPad C（跨类别设备）：绝不拉取 iPhone 的设置，但照常同步 iCloud 个人收藏
        let envC = try makeIsolatedDirectories()
        envC.defaults.set(true, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
        let storeC = WorkspaceStore(
            defaults: envC.defaults,
            documentsDirectoryURL: envC.localDocs,
            iCloudDocumentsDirectoryURL: sharedICloudDocs
        )
        let prefSyncC = CloudPreferencesSync(cloudStore: sharedCloudKV, defaults: envC.defaults, deviceFamily: .pad)
        let sharedC = SharedAppStore(store: storeC, defaults: envC.defaults, preferencesSync: prefSyncC)

        XCTAssertFalse(sharedC.editorPreferences.showsLineNumbers, "iPhone 的设置不应同步到 iPad")
        XCTAssertEqual(sharedC.editorPreferences.theme, .system)
        XCTAssertEqual(sharedC.imagePasteFormat, .original)
        XCTAssertEqual(sharedC.favorites, ["iCloud:日记/今天.md"], "iCloud 个人收藏应在 iPhone 与 iPad 之间同步")

        // 逐键独立同步：iPhone B 只改 previewMode，同时 iPhone A 只改 fontSizeOffset，两者互不覆盖
        sharedA.editorPreferences.fontSizeOffset = 4
        sharedB.previewMode = .split
        prefSyncA.handleExternalChange(
            reason: NSUbiquitousKeyValueStoreServerChange,
            changedKeys: [SyncedPreferenceField.previewModeRaw.kvsKey(for: .phone)]
        )
        XCTAssertEqual(sharedA.previewMode, .split)
        XCTAssertEqual(sharedA.editorPreferences.fontSizeOffset, 4, "逐键合并时另一设备改别的字段不应覆盖本机字号")

        // iPhone A 关闭同步后，云端变更不再覆盖 iPhone A
        sharedA.syncsPreferencesWithICloud = false
        sharedB.previewMode = .inPlace
        prefSyncA.handleExternalChange(
            reason: NSUbiquitousKeyValueStoreServerChange,
            changedKeys: [SyncedPreferenceField.previewModeRaw.kvsKey(for: .phone)]
        )
        XCTAssertEqual(sharedA.previewMode, .split)
    }

    func testPendingICloudLoadPreservesSavedFavoritesUntilContainerResolves() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default
        try fm.createDirectory(at: env.iCloudDocs.appending(path: "随笔", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("内容".utf8).write(to: env.iCloudDocs.appending(path: "随笔/草稿.md"))

        // 历史 iCloud 收藏带 `iCloud:` 前缀，无需依赖旧版 lastKnownICloudWorkspaces 列表即可识别
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        env.defaults.set(["iCloud:随笔/草稿.md"], forKey: "mdmde_favorites_v1")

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
            defaults: env.defaults,
            hasIdentityToken: { true },
            containerResolver: { _ in fakeContainer }
        )
        let shared = SharedAppStore(store: loadingStore, defaults: env.defaults, iCloudSync: resolverService)

        // 加载期绝不误删历史 iCloud 收藏
        XCTAssertEqual(shared.favorites, ["iCloud:随笔/草稿.md"])

        try await waitUntilIndexed("iCloud:随笔/草稿.md", in: loadingStore)
        // 索引套上以后，同一次状态处理接着清「最近项目」里失效的记录（收藏 3E-6 第 4 件起不清了）；让它跑完再看收藏还在不在
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(loadingStore.isICloudContainerAvailable)
        XCTAssertTrue(loadingStore.isFile("iCloud:随笔/草稿.md"))
        XCTAssertEqual(shared.favorites, ["iCloud:随笔/草稿.md"])
    }

    func testPreviewAssetResolverAcceptsExactCaseICloudPlaceholderAndRejectsSymlink() throws {
        let env = try makeIsolatedDirectories()
        let assetsDir = env.iCloudDocs.appending(path: "assets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        let placeholder = assetsDir.appending(path: ".Demo.png.icloud")
        try Data("placeholder".utf8).write(to: placeholder)

        // 指向根目录外部文件的符号链接占位符必须被拦截
        let secretOutside = env.root.appending(path: "secret.png")
        try Data("secret".utf8).write(to: secretOutside)
        let symlinkPlaceholder = assetsDir.appending(path: ".Leak.png.icloud")
        try FileManager.default.createSymbolicLink(at: symlinkPlaceholder, withDestinationURL: secretOutside)

        let handler = WorkspaceAssetSchemeHandler()
        handler.workspaceRootURL = env.iCloudDocs

        let exactURL = try XCTUnwrap(URL(string: "mdmde-asset://ws/assets/Demo.png"))
        let resolved = try XCTUnwrap(handler.resolveAssetLocation(exactURL))
        XCTAssertEqual(resolved.fileURL.lastPathComponent, "Demo.png")
        XCTAssertEqual(resolved.placeholderURL?.lastPathComponent, ".Demo.png.icloud")

        let wrongCaseURL = try XCTUnwrap(URL(string: "mdmde-asset://ws/assets/demo.png"))
        XCTAssertNil(handler.resolveAssetLocation(wrongCaseURL))

        let leakURL = try XCTUnwrap(URL(string: "mdmde-asset://ws/assets/Leak.png"))
        XCTAssertNil(handler.resolveAssetLocation(leakURL), "指向外部路径的符号链接占位符绝不能被放行")
    }

    func testNewDeviceDoesNotOverwriteCloudPreferencesOrWipeUnsyncedRemoteFavorites() async throws {
        // 1. 全新设备首次启动面对空 KVS（含同步尚未到达前）：不主动把本地默认值或空收藏列表写入云端
        let emptyKV = InMemoryCloudKVStore()
        let freshEnv = try makeIsolatedDirectories()
        freshEnv.defaults.set(true, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
        let freshStore = WorkspaceStore(
            defaults: freshEnv.defaults,
            documentsDirectoryURL: freshEnv.localDocs,
            iCloudDocumentsDirectoryURL: freshEnv.iCloudDocs
        )
        let freshPrefSync = CloudPreferencesSync(cloudStore: emptyKV, defaults: freshEnv.defaults, deviceFamily: .phone)
        let freshShared = SharedAppStore(store: freshStore, defaults: freshEnv.defaults, preferencesSync: freshPrefSync)
        XCTAssertTrue(emptyKV.isPreferencesEmpty, "首次启动不应把默认偏好写回云端覆盖其他设备")
        XCTAssertTrue(emptyKV.writtenDataKeys.isEmpty, "首次启动什么都不写")
        // 本地触发重扫也一样
        await freshShared.rescanAndCheckExternalModifications()
        XCTAssertTrue(emptyKV.writtenDataKeys.isEmpty)

        // 2. 新设备拿到云端收藏时，部分云端文件还没同步落盘：修改本机收藏不应抹掉未同步的远端收藏，文件到达后自动浮现
        let populatedKV = InMemoryCloudKVStore()
        populatedKV.putFavorites(["日记/今天.md", "待同步目录/远端文稿.md"])

        let envB = try makeIsolatedDirectories()
        envB.defaults.set(true, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
        let fm = FileManager.default
        try fm.createDirectory(at: envB.localDocs.appending(path: "本地", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("本地稿".utf8).write(to: envB.localDocs.appending(path: "本地/草稿.md"))
        try fm.createDirectory(at: envB.iCloudDocs.appending(path: "日记", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("云端稿".utf8).write(to: envB.iCloudDocs.appending(path: "日记/今天.md"))

        let storeB = WorkspaceStore(
            defaults: envB.defaults,
            documentsDirectoryURL: envB.localDocs,
            iCloudDocumentsDirectoryURL: envB.iCloudDocs
        )
        let prefSyncB = CloudPreferencesSync(cloudStore: populatedKV, defaults: envB.defaults, deviceFamily: .phone)
        let sharedB = SharedAppStore(store: storeB, defaults: envB.defaults, preferencesSync: prefSyncB)
        // 还没同步下来的那一条也进收藏列表（起始页上灰着；修复重构计划 3E-6 第 4 件，原来它不进列表、另外记着）
        XCTAssertEqual(sharedB.favorites, ["iCloud:日记/今天.md", "iCloud:待同步目录/远端文稿.md"])

        // 这台设备收藏一个本地文件：云端的收藏完整保留「待同步目录/远端文稿.md」，什么都不写
        sharedB.toggleFavorite("本地/草稿.md")
        XCTAssertEqual(populatedKV.favoritePaths, ["日记/今天.md", "待同步目录/远端文稿.md"])
        XCTAssertTrue(populatedKV.writtenDataKeys.isEmpty)

        // 随后「待同步目录/远端文稿.md」同步落盘并刷新索引：还在收藏列表里，先后不变
        try fm.createDirectory(at: envB.iCloudDocs.appending(path: "待同步目录", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("延迟到达".utf8).write(to: envB.iCloudDocs.appending(path: "待同步目录/远端文稿.md"))
        await sharedB.rescanAndCheckExternalModifications()
        XCTAssertEqual(sharedB.favorites, ["本地/草稿.md", "iCloud:日记/今天.md", "iCloud:待同步目录/远端文稿.md"])
    }

    func testFreshURLCacheInvalidationAndEnsureDownloadedCancellation() async throws {
        let env = try makeIsolatedDirectories()
        let fileURL = env.localDocs.appending(path: "cache-test.md")
        try Data("1234".utf8).write(to: fileURL)

        // 通过 contentsOfDirectory 拿到预填充缓存的 URL，改写磁盘后再用 freshURL 应立刻读到新大小
        let listed = try FileManager.default.contentsOfDirectory(
            at: env.localDocs,
            includingPropertiesForKeys: [.fileSizeKey]
        )
        let cachedURL = try XCTUnwrap(listed.first { $0.lastPathComponent == "cache-test.md" })
        XCTAssertEqual(try cachedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, 4)

        try Data("0123456789".utf8).write(to: fileURL)
        XCTAssertEqual(try cachedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, 4, "未清缓存的 URL 会继续返回旧值")
        XCTAssertEqual(
            try ICloudSyncService.freshURL(cachedURL).resourceValues(forKeys: [.fileSizeKey]).fileSize,
            10,
            "freshURL 清缓存后必须读到最新文件状态"
        )

        // 已取消的下载任务应立即返回 cancelled
        let placeholder = env.iCloudDocs.appending(path: ".取消测试.md.icloud")
        let logical = env.iCloudDocs.appending(path: "取消测试.md")
        try Data("placeholder".utf8).write(to: placeholder)

        let cancelledTask = Task { () throws -> URL in
            try await ICloudSyncService.ensureDownloaded(at: logical, placeholderURL: placeholder, timeoutSeconds: 10)
        }
        cancelledTask.cancel()
        do {
            _ = try await cancelledTask.value
            XCTFail("已取消的下载不应成功返回")
        } catch let error as ICloudDownloadError {
            if case .cancelled = error {
                // 符合预期
            } else {
                XCTFail("期望 ICloudDownloadError.cancelled，实际为 \(error)")
            }
        }
    }

    func testReplaceICloudPlaceholderRenamePrefillAndSearchSkipsCloudOnly() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default
        try fm.createDirectory(at: env.localDocs.appending(path: "日记", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try fm.createDirectory(at: env.iCloudDocs.appending(path: "日记", directoryHint: .isDirectory), withIntermediateDirectories: true)
        let targetDir = env.iCloudDocs.appending(path: "目标", directoryHint: .isDirectory)
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

        // 目标目录里只有一个未下载的占位符文件，内容里故意放独特 token 检验全文搜索不会读取它
        let placeholder = targetDir.appending(path: ".笔记.md.icloud")
        try Data("cloud-placeholder-secret-token".utf8).write(to: placeholder)
        // 本机目录放同名文稿
        let localDir = env.localDocs.appending(path: WorkspaceStore.defaultWorkspaceName, directoryHint: .isDirectory)
        try fm.createDirectory(at: localDir, withIntermediateDirectories: true)
        try Data("本地正文-searchable-token".utf8).write(to: localDir.appending(path: "笔记.md"))

        let trashedDir = env.root.appending(path: "Trashed", directoryHint: .isDirectory)
        try fm.createDirectory(at: trashedDir, withIntermediateDirectories: true)

        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            iCloudDocumentsDirectoryURL: env.iCloudDocs,
            trashItem: { url in
                try FileManager.default.moveItem(at: url, to: trashedDir.appending(path: url.lastPathComponent))
            }
        )
        // iCloud 的「日记」逻辑根为 `iCloud:日记`，重命名输入框默认应填真实磁盘名「日记」
        XCTAssertEqual(store.editableNameForRename(of: "iCloud:日记"), "日记")
        XCTAssertEqual(store.editableNameForRename(of: "iCloud:目标/笔记.md"), "笔记.md")

        // 全文搜索跳过未下载的云端占位符文件
        let shared = SharedAppStore(store: store, defaults: env.defaults)
        let window = WindowModel(shared: shared)
        window.updateTextSearchQuery("cloud-placeholder-secret-token")
        try await Task.sleep(for: .milliseconds(320))
        XCTAssertTrue(window.searchHits.isEmpty, "未下载的云端文件不应被全文搜索读取")

        window.updateTextSearchQuery("searchable-token")
        try await Task.sleep(for: .milliseconds(320))
        XCTAssertEqual(window.searchHits.map(\.path), ["\(WorkspaceStore.defaultWorkspaceName)/笔记.md"])

        // 用本地「笔记.md」替换云端未下载的「iCloud:目标/笔记.md」（实际占位符为 .笔记.md.icloud）
        let moved = try await store.move(
            paths: ["\(WorkspaceStore.defaultWorkspaceName)/笔记.md"],
            toFolder: "iCloud:目标",
            conflictPolicy: .replace
        )
        XCTAssertEqual(moved.mapping["\(WorkspaceStore.defaultWorkspaceName)/笔记.md"], "iCloud:目标/笔记.md")
        XCTAssertEqual(moved.replacedPaths, ["iCloud:目标/笔记.md"])
        XCTAssertFalse(fm.fileExists(atPath: placeholder.path), "被替换的 .icloud 占位符应已被移走/移入废纸篓")
        XCTAssertTrue(fm.fileExists(atPath: trashedDir.appending(path: ".笔记.md.icloud").path), "移入废纸篓的应是实际的 .icloud 占位符文件")
        XCTAssertEqual(store.readTextFromDisk(at: "iCloud:目标/笔记.md"), "本地正文-searchable-token")
    }

    /// R11：iCloud 解析成用不了后整块冻结，个人收藏和「最近项目」里的云端记录均保留并灰显，不趁不可用清空（决定五9）。
    func testPendingICloudLoadKeepsFavoritesAndRecentDimmedWhenICloudUnavailable() async throws {
        let env = try makeIsolatedDirectories()
        env.defaults.set(["iCloud:随笔/草稿.md"], forKey: "mdmde_favorites_v1")
        env.defaults.set(["iCloud:随笔/草稿.md"], forKey: "mdmde_recentDocuments_v1")
        // 用过iCloud云盘的设备才会有这些记录；从没开过的不冻结（`testNeverUsedICloudIsNotFrozenAndStillAutoEnables`）
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)

        let loadingStore = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            initialICloudState: .loading
        )
        let unavailableService = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            hasIdentityToken: { false }
        )
        let shared = SharedAppStore(store: loadingStore, defaults: env.defaults, iCloudSync: unavailableService)
        let window = WindowModel(shared: shared, isPrimaryWindow: false)
        // 启动即无账号标识时同步落入冻结；收藏与最近项目均保留不清空
        for _ in 0..<100 where loadingStore.iCloudState.isLoading {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(loadingStore.isICloudContainerAvailable)
        XCTAssertTrue(shared.isICloudFrozen)
        XCTAssertEqual(shared.recent, ["iCloud:随笔/草稿.md"], "R11冻结期间最近项目里的iCloud项留着灰显，不删")
        XCTAssertTrue(window.isICloudItemDimmed("iCloud:随笔/草稿.md"))
        XCTAssertEqual(shared.favorites, ["iCloud:随笔/草稿.md"], "收藏不因为 iCloud 用不了而清掉")
        XCTAssertEqual(window.favoriteStatus(of: "iCloud:随笔/草稿.md"), .iCloudUnavailable)
    }

    func testFailedICloudDownloadCanRetryIsNotCachedAndAutoRecovers() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default
        let notesDir = env.iCloudDocs.appending(path: "随笔", directoryHint: .isDirectory)
        try fm.createDirectory(at: notesDir, withIntermediateDirectories: true)
        let placeholder = notesDir.appending(path: ".云端稿.md.icloud")
        try Data("placeholder".utf8).write(to: placeholder)

        final class DownloadController: @unchecked Sendable {
            private let lock = NSLock()
            var attempt = 0
            var shouldSucceed = false

            func nextAttempt() -> (Int, Bool) {
                lock.lock()
                defer { lock.unlock() }
                attempt += 1
                return (attempt, shouldSucceed)
            }

            func setShouldSucceed(_ value: Bool) {
                lock.lock()
                shouldSucceed = value
                lock.unlock()
            }
        }
        let controller = DownloadController()

        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            iCloudDocumentsDirectoryURL: env.iCloudDocs,
            downloadUbiquitousItem: { logicalURL, placeholderURL in
                let (_, ok) = controller.nextAttempt()
                if !ok {
                    throw ICloudDownloadError.timedOut(logicalURL.lastPathComponent)
                }
                if let placeholderURL {
                    try? FileManager.default.removeItem(at: placeholderURL)
                }
                try Data("# 云端恢复正文\n".utf8).write(to: logicalURL)
                return logicalURL
            }
        )

        let shared = SharedAppStore(store: store, defaults: env.defaults)
        let window = WindowModel(shared: shared)
        let path = "iCloud:随笔/云端稿.md"

        // 1. 首次打开失败（超时）：停在错误页，但文件和父文件夹仍可重试「立即下载」
        window.openFile(path)
        let firstSession = try XCTUnwrap(window.documentSession(for: path))
        for _ in 0..<100 where firstSession.loadError == nil && !firstSession.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(firstSession.loadError)
        XCTAssertTrue(firstSession.failedDueToICloudDownload)
        XCTAssertEqual(store.syncStatus(for: path), .error)
        XCTAssertTrue(store.canRequestDownload(for: path))
        XCTAssertTrue(store.canRequestDownload(for: "iCloud:随笔"))

        // 2. 关掉失败标签页后，失败会话不应滞留在非活跃缓存池中
        window.closeCurrentTab()
        for _ in 0..<100 where shared.sessions.existingSession(for: path) != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(shared.sessions.existingSession(for: path), "加载失败的会话关闭标签页后应立即移出缓存池")

        // 3. 再次在失败态打开，不关标签页，允许下载成功后直接点击「重试」恢复打开
        window.openFile(path)
        let retrySession = try XCTUnwrap(window.documentSession(for: path))
        for _ in 0..<100 where retrySession.loadError == nil && !retrySession.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(retrySession.loadError)

        controller.setShouldSucceed(true)
        await retrySession.retryOpening()?.value
        XCTAssertTrue(retrySession.isLoaded)
        XCTAssertNil(retrySession.loadError)
        XCTAssertEqual(retrySession.currentText, "# 云端恢复正文\n")
        XCTAssertEqual(store.syncStatus(for: path), .current)
        XCTAssertEqual(store.syncStatus(for: "iCloud:随笔"), .current)
        XCTAssertFalse(store.canRequestDownload(for: "iCloud:随笔"))

        // 4. 若停在下载失败页期间，文件在别处（或长按「立即下载」）落盘就位，重扫后应自动恢复打开
        let placeholder2 = notesDir.appending(path: ".自动恢复.md.icloud")
        let real2 = notesDir.appending(path: "自动恢复.md")
        try Data("placeholder".utf8).write(to: placeholder2)
        await store.rescanAllWorkspacesAsync()
        controller.setShouldSucceed(false)
        let path2 = "iCloud:随笔/自动恢复.md"
        window.openFile(path2)
        let session2 = try XCTUnwrap(window.documentSession(for: path2))
        for _ in 0..<100 where session2.loadError == nil && !session2.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(session2.failedDueToICloudDownload)

        try fm.removeItem(at: placeholder2)
        try Data("# 外部下载到位\n".utf8).write(to: real2)
        await shared.rescanAndCheckExternalModifications()
        for _ in 0..<100 where !session2.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(session2.isLoaded)
        XCTAssertEqual(session2.currentText, "# 外部下载到位\n")
    }

    func testSharedInFlightDownloadDeduplicatesAndCancellationPreservesOtherWaiter() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default
        let notesDir = env.iCloudDocs.appending(path: "随笔", directoryHint: .isDirectory)
        try fm.createDirectory(at: notesDir, withIntermediateDirectories: true)
        let placeholder = notesDir.appending(path: ".并发测试.md.icloud")
        try Data("placeholder".utf8).write(to: placeholder)

        final class Gate: @unchecked Sendable {
            private let lock = NSLock()
            private var _callCount = 0
            private var continuation: CheckedContinuation<Void, Error>?

            var callCount: Int {
                lock.withLock { _callCount }
            }

            private func recordCall() {
                lock.withLock { _callCount += 1 }
            }

            private func storeContinuation(_ cont: CheckedContinuation<Void, Error>) {
                lock.withLock { continuation = cont }
            }

            private func takeContinuation() -> CheckedContinuation<Void, Error>? {
                lock.withLock {
                    let cont = continuation
                    continuation = nil
                    return cont
                }
            }

            func waitForRelease() async throws {
                recordCall()
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { cont in
                        storeContinuation(cont)
                    }
                } onCancel: {
                    takeContinuation()?.resume(throwing: ICloudDownloadError.cancelled)
                }
            }

            func release() {
                takeContinuation()?.resume()
            }
        }
        let gate = Gate()

        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            iCloudDocumentsDirectoryURL: env.iCloudDocs,
            downloadUbiquitousItem: { logicalURL, placeholderURL in
                try await gate.waitForRelease()
                if let placeholderURL {
                    try? FileManager.default.removeItem(at: placeholderURL)
                }
                try Data("# 共享下载完成\n".utf8).write(to: logicalURL)
                return logicalURL
            }
        )

        let path = "iCloud:随笔/并发测试.md"
        // 即使此前元数据残留 .error，一旦开始下载也应显示 .downloading
        let key = ICloudSyncService.normalizedPathKey(for: try XCTUnwrap(store.url(for: path)))
        store.applyMetadataAvailability([
            key: ICloudItemAvailability(syncStatus: .error, isMissingLocalContent: true, canRequestDownload: true),
        ])
        XCTAssertEqual(store.syncStatus(for: path), .error)

        let waiterA = Task { try await store.ensureDownloaded(path: path) }
        let waiterB = Task { try await store.ensureDownloaded(path: path) }

        for _ in 0..<100 where store.syncStatus(for: path) != .downloading {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(store.syncStatus(for: path), .downloading)
        XCTAssertEqual(store.syncStatus(for: "iCloud:随笔"), .downloading)
        XCTAssertEqual(gate.callCount, 1, "同一路径并发下载应去重共享单个底层任务")

        // 取消其中一个等待者，不应打断另一等待者
        waiterA.cancel()
        do {
            _ = try await waiterA.value
            XCTFail("被取消的等待者应抛出取消错误")
        } catch let err as ICloudDownloadError {
            if case .cancelled = err { } else { XCTFail("期望 cancelled，实际 \(err)") }
        } catch is CancellationError {
            // 符合预期
        }

        gate.release()
        let readyURL = try await waiterB.value
        XCTAssertEqual(readyURL.lastPathComponent, "并发测试.md")
        XCTAssertEqual(store.syncStatus(for: path), .current)
        XCTAssertEqual(store.syncStatus(for: "iCloud:随笔"), .current)
        XCTAssertEqual(store.readTextFromDisk(at: path), "# 共享下载完成\n")
    }

    func testFolderSummaryBadgesRecursiveDownloadAndDatalessMetadata() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default
        let subDir = env.iCloudDocs.appending(path: "随笔/归档", directoryHint: .isDirectory)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
        try Data("# 本地已有\n".utf8).write(to: subDir.appending(path: "已下载.md"))
        try Data("p1".utf8).write(to: subDir.appending(path: ".甲.md.icloud"))
        try Data("p2".utf8).write(to: subDir.appending(path: ".乙.md.icloud"))

        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            iCloudDocumentsDirectoryURL: env.iCloudDocs,
            downloadUbiquitousItem: { logicalURL, placeholderURL in
                if let placeholderURL {
                    try? FileManager.default.removeItem(at: placeholderURL)
                }
                try Data("# \(logicalURL.lastPathComponent)\n".utf8).write(to: logicalURL)
                return logicalURL
            }
        )

        // 文件夹行应汇总子文件未下载状态并支持「立即下载」
        XCTAssertEqual(store.syncStatus(for: "iCloud:随笔/归档"), .notDownloaded)
        XCTAssertEqual(store.syncStatus(for: "iCloud:随笔"), .notDownloaded)
        XCTAssertTrue(store.canRequestDownload(for: "iCloud:随笔/归档"))
        XCTAssertTrue(store.canRequestDownload(for: "iCloud:随笔"))

        let downloadedCount = try await store.downloadICloudItems(under: "iCloud:随笔/归档")
        XCTAssertEqual(downloadedCount, 2)
        XCTAssertEqual(store.syncStatus(for: "iCloud:随笔/归档"), .current)
        XCTAssertEqual(store.syncStatus(for: "iCloud:随笔"), .current)
        XCTAssertFalse(store.canRequestDownload(for: "iCloud:随笔/归档"))
        XCTAssertEqual(store.readTextFromDisk(at: "iCloud:随笔/归档/甲.md"), "# 甲.md\n")
        XCTAssertEqual(store.readTextFromDisk(at: "iCloud:随笔/归档/乙.md"), "# 乙.md\n")

        // Dataless 文件在元数据处于 .downloading 或 .error 时，依然应判为缺本地内容（跳过全文搜索、允许重试下载）
        let key = ICloudSyncService.normalizedPathKey(for: try XCTUnwrap(store.url(for: "iCloud:随笔/归档/已下载.md")))
        store.applyMetadataAvailability([
            key: ICloudItemAvailability.evaluate(
                realFileExists: true,
                placeholderExists: false,
                downloadStage: .notDownloaded,
                isDownloading: true,
                hasDownloadingError: false,
                isUploading: false,
                hasUploadingError: false,
                hasUnresolvedConflicts: false,
                percentDownloaded: 60
            ),
        ])
        XCTAssertEqual(store.syncStatus(for: "iCloud:随笔/归档/已下载.md"), .downloading)
        XCTAssertEqual(store.downloadProgress(for: "iCloud:随笔/归档/已下载.md") ?? -1, 0.6, accuracy: 0.0001)
        XCTAssertTrue(store.isCloudOnlyFile("iCloud:随笔/归档/已下载.md"))
        XCTAssertNil(store.readTextFromDisk(at: "iCloud:随笔/归档/已下载.md"))
        XCTAssertEqual(store.syncStatus(for: "iCloud:随笔/归档"), .downloading)

        store.applyMetadataAvailability([
            key: ICloudItemAvailability.evaluate(
                realFileExists: true,
                placeholderExists: false,
                downloadStage: .notDownloaded,
                isDownloading: false,
                hasDownloadingError: true,
                isUploading: false,
                hasUploadingError: false,
                hasUnresolvedConflicts: false
            ),
        ])
        XCTAssertEqual(store.syncStatus(for: "iCloud:随笔/归档/已下载.md"), .error)
        XCTAssertTrue(store.isCloudOnlyFile("iCloud:随笔/归档/已下载.md"))
        XCTAssertTrue(store.canRequestDownload(for: "iCloud:随笔/归档/已下载.md"))
        XCTAssertTrue(store.canRequestDownload(for: "iCloud:随笔/归档"))
    }

    func testExternalICloudFolderRejectedWhileSingleFileImportDownloadsPlaceholders() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default
        let externalCloudDrive = env.root.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/其他笔记", directoryHint: .isDirectory)
        try fm.createDirectory(at: externalCloudDrive, withIntermediateDirectories: true)
        let externalCloudFile = externalCloudDrive.appending(path: "漫游稿.md")
        try Data("# 外部云原件\n".utf8).write(to: externalCloudFile)

        let ownICloudSubDir = env.iCloudDocs.appending(path: "云端笔记/子目录", directoryHint: .isDirectory)
        try fm.createDirectory(at: ownICloudSubDir, withIntermediateDirectories: true)
        let ownICloudFile = ownICloudSubDir.appending(path: "自有.md")
        try Data("# 自有云稿\n".utf8).write(to: ownICloudFile)

        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            iCloudDocumentsDirectoryURL: env.iCloudDocs,
            downloadUbiquitousItem: { logicalURL, placeholderURL in
                if let placeholderURL {
                    try? FileManager.default.removeItem(at: placeholderURL)
                }
                try Data("# 从云端导入正文\n".utf8).write(to: logicalURL)
                return logicalURL
            }
        )

        // 1. 挂载外部 iCloud 文件夹必须被拒绝，并提示移入「iCloud云盘 › 斟酌」
        do {
            _ = try await store.mountExternalFolder(url: externalCloudDrive)
            XCTFail("外部 iCloud 文件夹不应允许挂载")
        } catch let error as ExternalICloudNotAllowedError {
            XCTAssertEqual(error, .folder)
            XCTAssertTrue(error.localizedDescription.contains("iCloud云盘 › 斟酌"))
        }

        // 2. 外部单文件一律拷贝，只有占位符时先下载内容
        let importedCloud = try await store.receiveIncomingFile(url: externalCloudFile)
        XCTAssertEqual(importedCloud, "斟酌笔记/漫游稿.md")
        XCTAssertEqual(try String(contentsOf: externalCloudFile, encoding: .utf8), "# 外部云原件\n")
        let strayPlaceholder = externalCloudDrive.appending(path: ".外部占位.md.icloud")
        try Data("p".utf8).write(to: strayPlaceholder)
        let downloaded = try await store.receiveIncomingFile(url: strayPlaceholder)
        XCTAssertEqual(downloaded, "斟酌笔记/外部占位.md")
        let downloadedURL = try XCTUnwrap(store.url(for: downloaded))
        XCTAssertEqual(try String(contentsOf: downloadedURL, encoding: .utf8), "# 从云端导入正文\n")

        // 3. App 自己的 iCloud 容器里的目录与文稿照常放行并映射到 iCloud工作区
        let ownMounted = try await store.mountExternalFolder(url: ownICloudSubDir)
        XCTAssertEqual(ownMounted.name, "iCloud:云端笔记")
        let ownFilePath = try await store.receiveIncomingFile(url: ownICloudFile)
        XCTAssertEqual(ownFilePath, "iCloud:云端笔记/子目录/自有.md")

        // 4. 拷贝导入（「在此处… › 导入」）仍按需下载 `.icloud` 占位符并还原真实文件名
        let importSourceFile = externalCloudDrive.appending(path: ".导入单稿.md.icloud")
        try Data("p".utf8).write(to: importSourceFile)
        let importSourceDir = externalCloudDrive.appending(path: "云文件夹", directoryHint: .isDirectory)
        try fm.createDirectory(at: importSourceDir, withIntermediateDirectories: true)
        try Data("p".utf8).write(to: importSourceDir.appending(path: ".子文稿.md.icloud"))

        XCTAssertTrue(WorkspaceStore.containsCloudOnlySource(in: [importSourceFile]))
        XCTAssertTrue(WorkspaceStore.containsCloudOnlySource(in: [importSourceDir]))

        let imported = try await store.importItems(
            from: [importSourceFile, importSourceDir],
            into: store.importDestinationSnapshot(.folder(WorkspaceStore.defaultWorkspaceName))
        )
        XCTAssertEqual(imported.count, 2)
        XCTAssertTrue(imported.contains("\(WorkspaceStore.defaultWorkspaceName)/导入单稿.md"))
        XCTAssertTrue(store.isFile("\(WorkspaceStore.defaultWorkspaceName)/云文件夹/子文稿.md"))
        XCTAssertEqual(store.readTextFromDisk(at: "\(WorkspaceStore.defaultWorkspaceName)/导入单稿.md"), "# 从云端导入正文\n")
        XCTAssertEqual(store.readTextFromDisk(at: "\(WorkspaceStore.defaultWorkspaceName)/云文件夹/子文稿.md"), "# 从云端导入正文\n")
    }

    /// 修复重构计划 3E-6 第 5 件改写：App 不再自己建「斟酌笔记」，打开开关、容器接好以后容器里没有就问一次（第 1、5 步原来是自动建）。
    func testICloudDriveAsksForDefaultFolderDisableEvictAndDefaultCreateLocation() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default
        let fakeContainer = env.root.appending(path: "FakeSeedContainer", directoryHint: .isDirectory)
        let fakeDocs = fakeContainer.appending(path: "Documents", directoryHint: .isDirectory)
        try fm.createDirectory(at: fakeDocs, withIntermediateDirectories: true)

        final class EvictRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var evictedURLs: [URL] = []
            func record(_ url: URL) { lock.withLock { evictedURLs.append(url) } }
            var count: Int { lock.withLock { evictedURLs.count } }
        }
        let evictRecorder = EvictRecorder()

        let kv = InMemoryCloudKVStore()
        let loadingStore = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            initialICloudState: .disabledByUser,
            evictICloudDirectory: { evictRecorder.record($0) }
        )
        let syncService = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            hasIdentityToken: { true },
            containerResolver: { _ in fakeContainer }
        )
        let prefSync = CloudPreferencesSync(cloudStore: kv, defaults: env.defaults, deviceFamily: .phone)
        let shared = SharedAppStore(store: loadingStore, defaults: env.defaults, iCloudSync: syncService, preferencesSync: prefSync)
        let window = WindowModel(shared: shared)

        // 0. 默认关闭 iCloud 云盘与设置/收藏同步，且此时禁止默认新建到 iCloud
        XCTAssertFalse(syncService.isUserEnabled, "iCloud 云盘应默认关闭")
        XCTAssertFalse(window.isICloudDriveEnabled, "应用内 iCloud 开关应默认关闭")
        XCTAssertFalse(window.syncsPreferencesWithICloud, "iCloud 设置与收藏同步应默认关闭")
        XCTAssertEqual(loadingStore.iCloudState, .disabledByUser)
        XCTAssertFalse(loadingStore.isICloudContainerAvailable)
        XCTAssertFalse(window.canCreateInICloud, "无 iCloud 时应禁用默认新建到 iCloud")
        XCTAssertEqual(window.effectiveDefaultCreateLocation, .local)

        // 1. 用户开启 iCloud 云盘和设置同步。容器里没有「斟酌笔记」：容器接好以后问一次，选「新建“斟酌笔记”」才建
        //    设置同步要先确认云端有什么：这里云端是空的、本机也是默认值，首次同步的通知一到就开始同步
        window.syncsPreferencesWithICloud = true
        XCTAssertEqual(prefSync.phase, .awaitingInitialSync)
        prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [])
        XCTAssertTrue(prefSync.isActive)
        XCTAssertTrue(kv.writtenDataKeys.isEmpty, "两边都是默认值、都没有收藏时不用往云端写任何东西")
        window.enableICloudDrive()
        for _ in 0..<100 where !window.shared.isAskingAboutICloudDefaultFolder {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(loadingStore.isICloudContainerAvailable)
        XCTAssertTrue(window.shared.isAskingAboutICloudDefaultFolder, "容器里没有「斟酌笔记」：问")
        XCTAssertFalse(loadingStore.hasICloudDefaultWorkspace, "问之前不建")
        let created = await window.shared.answerICloudDefaultFolderQuestion(.createFolder, id: window.shared.defaultFolderQuestionID)?.value
        XCTAssertNil(created ?? nil)
        XCTAssertFalse(window.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertTrue(loadingStore.hasICloudDefaultWorkspace)
        XCTAssertNotNil(loadingStore.workspace(named: WorkspaceStore.iCloudDefaultWorkspacePath))

        // 2. 默认新建位置设为 iCloud 后，工具栏「＋」与起始页新建均落进 iCloud 的「斟酌笔记」
        XCTAssertTrue(window.canCreateInICloud, "iCloud 就绪后应开放默认新建到 iCloud")
        window.defaultCreateLocation = .iCloud
        XCTAssertEqual(window.effectiveDefaultCreateLocation, .iCloud)
        XCTAssertEqual(window.defaultToolbarDestination, .iCloudBuiltIn(WorkspaceStore.defaultWorkspaceName))
        let cloudDoc = try await loadingStore.createDocument(at: window.defaultToolbarDestination, named: "云端笔记")
        XCTAssertEqual(cloudDoc, "\(WorkspaceStore.iCloudDefaultWorkspacePath)/云端笔记.md")
        shared.replaceFavorites([cloudDoc])
        XCTAssertEqual(kv.favoritePaths, ["斟酌笔记/云端笔记.md"])

        // 3. 在起始页打开云端文稿并产生未解决冲突时，关闭 iCloud 应中止且不回收、不隐藏
        window.openFile(cloudDoc)
        let session = try XCTUnwrap(window.documentSession(for: cloudDoc))
        for _ in 0..<100 where !session.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        session.applyExternalBatchReplacement("未保存冲突稿")
        let diskURL = try XCTUnwrap(loadingStore.url(for: cloudDoc))
        try Data("云端另一版本\n".utf8).write(to: diskURL, options: .atomic)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(2)], ofItemAtPath: diskURL.path)
        await session.scheduleExternalModificationCheck().value
        XCTAssertTrue(session.hasExternalConflict)

        let blockedError = await window.shared.disableICloudDrive()
        XCTAssertNotNil(blockedError, "有未解决冲突的云端文稿时关闭 iCloud 应被拦截")
        XCTAssertTrue(loadingStore.isICloudContainerAvailable)
        XCTAssertEqual(evictRecorder.count, 0)

        // 4. 解决冲突后关闭 iCloud 云盘：回收本机副本、隐藏 iCloud 工作区、默认新建自动回落本地、且绝不清空 KVS 里的远端收藏
        await session.resolveConflictByReloadingDisk()
        let disableError = await window.shared.disableICloudDrive()
        XCTAssertNil(disableError)
        XCTAssertEqual(evictRecorder.count, 1)
        XCTAssertEqual(loadingStore.iCloudState, .disabledByUser)
        XCTAssertFalse(loadingStore.isICloudContainerAvailable)
        XCTAssertFalse(window.canCreateInICloud, "关闭 iCloud 后应禁用默认新建到 iCloud")
        XCTAssertEqual(window.effectiveDefaultCreateLocation, .local, "关闭 iCloud 后实际生效的默认新建位置应立即回落本地")
        XCTAssertEqual(window.defaultToolbarDestination, .builtIn(WorkspaceStore.defaultWorkspaceName))
        XCTAssertEqual(kv.favoritePaths, ["斟酌笔记/云端笔记.md"], "本机关闭 iCloud 云盘不应抹掉其他设备的云端收藏")

        // 5. 删掉磁盘上的 iCloud「斟酌笔记」后重新开启 iCloud 开关：再问一次，不自己补建。选「等待同步」不建、开关开着，
        //    默认新建位置仍是 iCloud，没有「斟酌笔记」时新文稿落在 iCloud 根目录
        try fm.removeItem(at: fakeDocs.appending(path: WorkspaceStore.defaultWorkspaceName))
        window.enableICloudDrive()
        for _ in 0..<100 where !window.shared.isAskingAboutICloudDefaultFolder {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(loadingStore.isICloudContainerAvailable)
        XCTAssertTrue(window.shared.isAskingAboutICloudDefaultFolder, "关掉开关再打开会再问")
        XCTAssertFalse(loadingStore.hasICloudDefaultWorkspace, "不自己补建")
        XCTAssertNil(window.shared.answerICloudDefaultFolderQuestion(.waitForCloud, id: window.shared.defaultFolderQuestionID), "等待同步：没有要接着做的")
        XCTAssertFalse(window.shared.isAskingAboutICloudDefaultFolder)
        XCTAssertTrue(syncService.isUserEnabled)
        XCTAssertTrue(window.isICloudDriveEnabled)
        XCTAssertFalse(loadingStore.hasICloudDefaultWorkspace)
        XCTAssertEqual(window.effectiveDefaultCreateLocation, .iCloud)
        XCTAssertEqual(window.defaultToolbarDestination, .iCloudDocumentsRoot)
        let rootDoc = try await loadingStore.createDocument(at: window.defaultToolbarDestination, named: "根目录笔记")
        XCTAssertEqual(rootDoc, "iCloud:根目录笔记.md")
        XCTAssertTrue(loadingStore.isRootLooseFile(rootDoc))
    }

    /// 修复重构计划 1A：云端文稿有冲突没处理时，即使本机没有未保存的改动，关闭 iCloud 云盘也要中止（ADR-007 的 iCloud 补充约定）。
    func testDisableICloudDriveBlockedByCleanConflict() async throws {
        let env = try makeIsolatedDirectories()
        let fakeContainer = env.root.appending(path: "FakeConflictContainer", directoryHint: .isDirectory)
        // 容器里已经有「斟酌笔记」：打开开关时不问（修复重构计划 3E-6 第 5 件起 App 不再自己建）
        try FileManager.default.createDirectory(
            at: fakeContainer.appending(path: "Documents/\(WorkspaceStore.defaultWorkspaceName)", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )

        final class EvictCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            var count: Int { lock.withLock { value } }
        }
        let evictCounter = EvictCounter()

        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            initialICloudState: .disabledByUser,
            evictICloudDirectory: { _ in evictCounter.increment() }
        )
        let syncService = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            hasIdentityToken: { true },
            containerResolver: { _ in fakeContainer }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: syncService)
        let window = WindowModel(shared: shared)

        window.enableICloudDrive()
        for _ in 0..<100 where store.workspace(named: WorkspaceStore.iCloudDefaultWorkspacePath) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(store.isICloudContainerAvailable)
        XCTAssertTrue(store.hasICloudDefaultWorkspace)

        let cloudDoc = try await store.createDocument(at: .iCloudBuiltIn(WorkspaceStore.defaultWorkspaceName), named: "笔记")
        XCTAssertTrue(WorkspacePath.isICloudContainerPath(cloudDoc))
        window.openFile(cloudDoc)
        let session = try XCTUnwrap(window.documentSession(for: cloudDoc))
        for _ in 0..<100 where !session.isLoaded {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(session.isLoaded)

        // 云端来了冲突版本，本机没有未保存的改动
        session.hasExternalConflict = true
        let blockedError = await shared.disableICloudDrive()
        XCTAssertNotNil(blockedError, "有冲突没处理的云端文稿应拦住关闭 iCloud 云盘，哪怕本机没有改动")
        XCTAssertFalse(session.isClosed)
        XCTAssertTrue(store.isICloudContainerAvailable)
        XCTAssertEqual(evictCounter.count, 0)
        XCTAssertEqual(window.currentDocument, cloudDoc)

        // 冲突处理掉以后照常关闭
        session.hasExternalConflict = false
        let disableError = await shared.disableICloudDrive()
        XCTAssertNil(disableError)
        XCTAssertEqual(evictCounter.count, 1)
        XCTAssertFalse(store.isICloudContainerAvailable)
    }

    func testAutoDetectICloudDriveAutoEnablesOnlyWhenNonEmptyAndRespectsExplicitDisable() async throws {
        // 1. 全新安装/从未配置开关，且 iCloud Documents 为空 → 保持关闭，不自动开启
        let envEmpty = try makeIsolatedDirectories()
        let emptyContainer = envEmpty.root.appending(path: "EmptyContainer", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: emptyContainer.appending(path: "Documents", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        let emptyStore = WorkspaceStore(
            defaults: envEmpty.defaults,
            documentsDirectoryURL: envEmpty.localDocs,
            initialICloudState: .loading
        )
        let emptySync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: envEmpty.defaults,
            hasIdentityToken: { true },
            containerResolver: { _ in emptyContainer }
        )
        let emptyShared = SharedAppStore(store: emptyStore, defaults: envEmpty.defaults, iCloudSync: emptySync)
        for _ in 0..<100 where emptyStore.stage(of: .iCloud) == .waiting {
            try await Task.sleep(for: .milliseconds(20))
        }
        withExtendedLifetime(emptyShared) {
            XCTAssertEqual(emptyStore.iCloudState, .disabledByUser)
            XCTAssertFalse(emptySync.isUserEnabled)
        }

        // 2. 从未配置开关，但云端容器已有文稿 → 自动开启 iCloud 云盘并挂载
        let envPopulated = try makeIsolatedDirectories()
        let populatedContainer = envPopulated.root.appending(path: "PopulatedContainer", directoryHint: .isDirectory)
        let populatedDocs = populatedContainer.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: populatedDocs, withIntermediateDirectories: true)
        try Data("# 云端已有稿\n".utf8).write(to: populatedDocs.appending(path: "已有.md"))

        let populatedStore = WorkspaceStore(
            defaults: envPopulated.defaults,
            documentsDirectoryURL: envPopulated.localDocs,
            initialICloudState: .loading
        )
        let populatedSync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: envPopulated.defaults,
            hasIdentityToken: { true },
            containerResolver: { _ in populatedContainer }
        )
        let populatedShared = SharedAppStore(store: populatedStore, defaults: envPopulated.defaults, iCloudSync: populatedSync)
        try await waitUntilIndexed("iCloud:已有.md", in: populatedStore)
        withExtendedLifetime(populatedShared) {
            XCTAssertTrue(populatedStore.isICloudContainerAvailable)
            XCTAssertTrue(populatedSync.isUserEnabled)
            XCTAssertTrue(populatedStore.isFile("iCloud:已有.md"))
        }

        // 3. 用户明确关闭（false）后，即使云端容器有文件，也不得再次自动开启
        let envDisabled = try makeIsolatedDirectories()
        envDisabled.defaults.set(false, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let disabledStore = WorkspaceStore(
            defaults: envDisabled.defaults,
            documentsDirectoryURL: envDisabled.localDocs,
            initialICloudState: .disabledByUser
        )
        let disabledSync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: envDisabled.defaults,
            hasIdentityToken: { true },
            containerResolver: { _ in populatedContainer }
        )
        let disabledShared = SharedAppStore(store: disabledStore, defaults: envDisabled.defaults, iCloudSync: disabledSync)
        try await Task.sleep(for: .milliseconds(80))
        withExtendedLifetime(disabledShared) {
            XCTAssertEqual(disabledStore.iCloudState, .disabledByUser)
            XCTAssertFalse(disabledSync.isUserEnabled)
        }
    }

    func testGitRepositoryCannotBeMovedCopiedOrImportedIntoICloud() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default
        let localRepo = env.localDocs.appending(path: "工作/我的仓库", directoryHint: .isDirectory)
        try fm.createDirectory(at: localRepo.appending(path: ".git", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("# Repo\n".utf8).write(to: localRepo.appending(path: "README.md"))
        try fm.createDirectory(at: env.iCloudDocs.appending(path: "云端目录", directoryHint: .isDirectory), withIntermediateDirectories: true)

        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            iCloudDocumentsDirectoryURL: env.iCloudDocs
        )

        do {
            _ = try await store.move(paths: ["工作/我的仓库"], toFolder: "iCloud:云端目录", conflictPolicy: .ask)
            XCTFail("包含 .git 的文件夹不能移入 iCloud 子目录")
        } catch is GitMoveIntoICloudNotAllowedError { }

        do {
            _ = try await store.moveToICloudDocumentsRoot(paths: ["工作/我的仓库"])
            XCTFail("包含 .git 的文件夹不能移入 iCloud 根目录")
        } catch is GitMoveIntoICloudNotAllowedError { }

        do {
            _ = try await store.copy(paths: ["工作/我的仓库"], toFolder: "iCloud:云端目录", conflictPolicy: .ask)
            XCTFail("包含 .git 的文件夹不能拷贝进 iCloud")
        } catch is GitMoveIntoICloudNotAllowedError { }

        do {
            _ = try await store.importItems(from: [localRepo], into: store.importDestinationSnapshot(.folder("iCloud:云端目录")))
            XCTFail("包含 .git 的文件夹不能导入进 iCloud")
        } catch is GitMoveIntoICloudNotAllowedError { }
    }

    func testNormalizedPathKeyMatchesPrivateVarAndVarPaths() {
        let nonexistentPrivate = URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/iCloud~demo/Documents/a.md")
        let nonexistentVar = URL(fileURLWithPath: "/var/mobile/Library/Mobile Documents/iCloud~demo/Documents/a.md")
        XCTAssertEqual(
            ICloudSyncService.normalizedPathKey(for: nonexistentPrivate),
            ICloudSyncService.normalizedPathKey(for: nonexistentVar)
        )
    }

    func testOwnICloudContainerThrowsDisabledErrorInsteadOfExternalErrorWhenICloudOff() async throws {
        let env = try makeIsolatedDirectories()
        // 自有容器按宿主 App 的包标识认（`WorkspaceStore.isOwnICloudContainerURL`）：用临时包标识跑测试时路径也要跟着变
        let containerID = Bundle.main.bundleIdentifier.map { "iCloud.\($0)" } ?? ICloudSyncService.officialContainerIdentifier
        let containerFolder = containerID.replacingOccurrences(of: ".", with: "~")
        let fakeOwnContainer = env.root.appending(
            path: "Library/Mobile Documents/\(containerFolder)/Documents/笔记",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: fakeOwnContainer, withIntermediateDirectories: true)
        let ownFile = fakeOwnContainer.appending(path: "草稿.md")
        try Data("# 草稿\n".utf8).write(to: ownFile)

        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            initialICloudState: .disabledByUser
        )
        do {
            _ = try await store.mountExternalFolder(url: fakeOwnContainer)
            XCTFail("关闭 iCloud 时打开自有容器目录应报 ICloudDriveDisabledError")
        } catch let error as ICloudDriveDisabledError {
            XCTAssertEqual(error, .folder)
        }
        do {
            _ = try await store.receiveIncomingFile(url: ownFile)
            XCTFail("关闭 iCloud 时打开自有容器文件应报 ICloudDriveDisabledError")
        } catch let error as ICloudDriveDisabledError {
            XCTAssertEqual(error, .file)
        }
    }

    // MARK: - 修复重构计划 1C：打开同步先确认云端、差异由用户选、换号自动关闭

    private struct PreferencesSyncContext {
        let env: (root: URL, localDocs: URL, iCloudDocs: URL, defaults: UserDefaults, suite: String)
        let kv: InMemoryCloudKVStore
        let prefSync: CloudPreferencesSync
        let shared: SharedAppStore
    }

    private static let themeKey = SyncedPreferenceField.themeRaw.kvsKey(for: .phone)
    private static let lineNumbersKey = SyncedPreferenceField.showsLineNumbers.kvsKey(for: .phone)
    private static let fontSizeKey = SyncedPreferenceField.fontSizeOffset.kvsKey(for: .phone)

    /// 本机「本地/草稿.md」，iCloud 容器里「笔记/甲.md、乙.md、本地.md、云端.md」。
    /// 传入 `env` 与 `kv` 可以在同一台设备上再启动一次（冷启动）。
    private func makePreferencesSyncContext(
        env existingEnv: (root: URL, localDocs: URL, iCloudDocs: URL, defaults: UserDefaults, suite: String)? = nil,
        kv: InMemoryCloudKVStore = InMemoryCloudKVStore(),
        accountIdentity: @escaping () -> Data? = { nil },
        initialSyncTimeout: Duration = .seconds(60)
    ) throws -> PreferencesSyncContext {
        let env = try existingEnv ?? makeIsolatedDirectories()
        let fm = FileManager.default
        if existingEnv == nil {
            try fm.createDirectory(at: env.localDocs.appending(path: "本地", directoryHint: .isDirectory), withIntermediateDirectories: true)
            try Data("草稿".utf8).write(to: env.localDocs.appending(path: "本地/草稿.md"))
            try fm.createDirectory(at: env.iCloudDocs.appending(path: "笔记", directoryHint: .isDirectory), withIntermediateDirectories: true)
            for name in ["甲", "乙", "本地", "云端"] {
                try Data(name.utf8).write(to: env.iCloudDocs.appending(path: "笔记/\(name).md"))
            }
        }
        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, iCloudDocumentsDirectoryURL: env.iCloudDocs)
        let prefSync = CloudPreferencesSync(
            cloudStore: kv,
            defaults: env.defaults,
            deviceFamily: .phone,
            accountIdentity: accountIdentity,
            initialSyncTimeout: initialSyncTimeout
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, preferencesSync: prefSync)
        return PreferencesSyncContext(env: env, kv: kv, prefSync: prefSync, shared: shared)
    }

    func testEditOrClearFavoritesDuringAwaitUsesLatestLiveSnapshot() throws {
        // 一、等云端期间把收藏清空：首次同步后那条收藏不能复活
        do {
            let ctx = try makePreferencesSyncContext()
            let (kv, prefSync, shared) = (ctx.kv, ctx.prefSync, ctx.shared)
            shared.replaceFavorites(["iCloud:笔记/甲.md"])
            shared.syncsPreferencesWithICloud = true
            XCTAssertEqual(prefSync.phase, .awaitingInitialSync)
            XCTAssertTrue(shared.syncsPreferencesWithICloud, "等云端确认期间开关显示成开着")
            XCTAssertNotEqual(ctx.env.defaults.object(forKey: CloudPreferencesSync.syncEnabledDefaultsKey) as? Bool, true)

            // 等的这段时间里改收藏、改设置：一个键都不往 KVS 写
            shared.replaceFavorites(["iCloud:笔记/乙.md"])
            shared.editorPreferences.showsLineNumbers = true
            shared.replaceFavorites([])
            XCTAssertTrue(kv.writtenDataKeys.isEmpty, "云端状态确认之前严格不写")

            // 云端状态到了：通知里只列了主题一个键
            kv.stringStorage[Self.themeKey] = AppTheme.dark.rawValue
            prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [Self.themeKey])
            XCTAssertEqual(prefSync.phase, .awaitingResolution)
            XCTAssertEqual(shared.preferencesSyncPrompt, .chooseSide)
            XCTAssertTrue(kv.writtenDataKeys.isEmpty, "等用户选以哪边为准的时候仍然不写")
            XCTAssertEqual(shared.editorPreferences.theme, .system, "没选之前云端的设置也不套到本机")

            // 以本机为准：写上去的是此刻的本机状态（行号开着、没有收藏），开开关那一刻的收藏没有被带上去
            shared.resolvePreferencesSync(.useLocal)
            XCTAssertTrue(prefSync.isActive)
            XCTAssertNil(shared.preferencesSyncPrompt)
            XCTAssertTrue(kv.favoriteRecords.isEmpty, "已经取消的收藏不能在首次同步后复活")
            XCTAssertEqual(kv.boolStorage[Self.lineNumbersKey], true)
            XCTAssertEqual(kv.stringStorage[Self.themeKey], AppTheme.system.rawValue)
            XCTAssertEqual(shared.favorites, [])
        }

        // 二、等云端期间把收藏从甲换成乙：比对和写出用的都是乙
        do {
            let ctx = try makePreferencesSyncContext()
            let (kv, prefSync, shared) = (ctx.kv, ctx.prefSync, ctx.shared)
            shared.replaceFavorites(["iCloud:笔记/甲.md"])
            shared.syncsPreferencesWithICloud = true
            shared.replaceFavorites(["iCloud:笔记/乙.md"])
            XCTAssertTrue(kv.writtenDataKeys.isEmpty)

            kv.stringStorage[Self.themeKey] = AppTheme.dark.rawValue
            prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [Self.themeKey])
            XCTAssertEqual(shared.preferencesSyncPrompt, .chooseSide)
            shared.resolvePreferencesSync(.useLocal)
            XCTAssertEqual(kv.favoritePaths, ["笔记/乙.md"])
            XCTAssertEqual(shared.favorites, ["iCloud:笔记/乙.md"])
        }
    }

    func testInitialSyncTimeoutRollsBackToDisabled() async throws {
        let ctx = try makePreferencesSyncContext()
        let (kv, prefSync, shared) = (ctx.kv, ctx.prefSync, ctx.shared)
        shared.editorPreferences.showsLineNumbers = true
        shared.replaceFavorites(["iCloud:笔记/甲.md"])
        shared.syncsPreferencesWithICloud = true
        XCTAssertEqual(prefSync.phase, .awaitingInitialSync)

        // 超时：开关退回关闭，什么都没写，界面拿到「超时」可以重试
        prefSync.initialSyncDidTimeOut()
        XCTAssertEqual(prefSync.phase, .disabled)
        XCTAssertFalse(shared.syncsPreferencesWithICloud)
        XCTAssertEqual(shared.preferencesSyncPrompt, .timedOut)
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)
        XCTAssertNotEqual(ctx.env.defaults.object(forKey: CloudPreferencesSync.syncEnabledDefaultsKey) as? Bool, true)

        // 重试：重新等云端
        shared.retryPreferencesSync()
        XCTAssertEqual(prefSync.phase, .awaitingInitialSync)
        XCTAssertTrue(shared.syncsPreferencesWithICloud)
        XCTAssertNil(shared.preferencesSyncPrompt)

        // 又超时；这次用户确定云端没有要留的东西，直接以这台设备的开始：只写和默认值不一样的键
        prefSync.initialSyncDidTimeOut()
        XCTAssertEqual(shared.preferencesSyncPrompt, .timedOut)
        shared.startPreferencesSyncFromLocal()
        XCTAssertTrue(prefSync.isActive)
        XCTAssertTrue(shared.syncsPreferencesWithICloud)
        XCTAssertNil(shared.preferencesSyncPrompt)
        XCTAssertEqual(kv.boolStorage[Self.lineNumbersKey], true)
        XCTAssertNil(kv.stringStorage[Self.themeKey], "和默认值一样的键不用写")
        XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md"])

        // 这之后首次下载才到、而且之前写的被系统丢掉了（云端还是空的，R1b 起连同云端标记）：重新写一遍，不弹框
        kv.boolStorage[Self.lineNumbersKey] = nil
        kv.stringStorage[PreferencesSyncEngine.cloudMarkerKey] = nil
        kv.dictionaryStorage.removeAll()
        prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [])
        XCTAssertTrue(prefSync.isActive)
        XCTAssertNil(shared.preferencesSyncPrompt)
        XCTAssertEqual(kv.boolStorage[Self.lineNumbersKey], true)
        XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md"])

        // 真的定时器走的是同一条路
        let timed = try makePreferencesSyncContext(initialSyncTimeout: .milliseconds(60))
        timed.shared.syncsPreferencesWithICloud = true
        XCTAssertEqual(timed.prefSync.phase, .awaitingInitialSync)
        for _ in 0..<100 where timed.prefSync.phase != .disabled {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(timed.prefSync.phase, .disabled)
        XCTAssertEqual(timed.shared.preferencesSyncPrompt, .timedOut)
        XCTAssertTrue(timed.kv.writtenDataKeys.isEmpty)

        // 定时器到点之前云端状态到了，就不再超时
        let arrived = try makePreferencesSyncContext(initialSyncTimeout: .milliseconds(60))
        arrived.shared.syncsPreferencesWithICloud = true
        arrived.prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [])
        XCTAssertTrue(arrived.prefSync.isActive)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(arrived.prefSync.isActive)
        XCTAssertNil(arrived.shared.preferencesSyncPrompt)
    }

    func testInitialSyncResolutionLocalCloudAndCancel() throws {
        // 云端：主题深色、字号加 2、收藏了「笔记/云端.md」
        // 本机：行号开着（主题、字号是默认值），收藏了 iCloud 里的「笔记/本地.md」和本机工作区的「本地/草稿.md」
        func makeDivergedContext() throws -> PreferencesSyncContext {
            let kv = InMemoryCloudKVStore()
            kv.stringStorage[Self.themeKey] = AppTheme.dark.rawValue
            kv.doubleStorage[Self.fontSizeKey] = 2
            kv.putFavorites(["笔记/云端.md"])
            let ctx = try makePreferencesSyncContext(kv: kv)
            ctx.shared.editorPreferences.showsLineNumbers = true
            ctx.shared.replaceFavorites(["本地/草稿.md", "iCloud:笔记/本地.md"])
            XCTAssertTrue(kv.writtenDataKeys.isEmpty)
            // 本机缓存里已经有云端数据：不用等通知，马上比出不一样
            ctx.shared.syncsPreferencesWithICloud = true
            XCTAssertEqual(ctx.shared.preferencesSyncPrompt, .chooseSide)
            XCTAssertTrue(ctx.shared.syncsPreferencesWithICloud)
            XCTAssertFalse(ctx.prefSync.isActive)
            XCTAssertTrue(kv.writtenDataKeys.isEmpty)
            XCTAssertEqual(ctx.shared.editorPreferences.theme, .system)
            return ctx
        }

        // 取消：开关退回关闭，两边都不动
        do {
            let ctx = try makeDivergedContext()
            ctx.shared.resolvePreferencesSync(.cancel)
            XCTAssertEqual(ctx.prefSync.phase, .disabled)
            XCTAssertFalse(ctx.shared.syncsPreferencesWithICloud)
            XCTAssertNil(ctx.shared.preferencesSyncPrompt)
            XCTAssertTrue(ctx.kv.writtenDataKeys.isEmpty)
            XCTAssertEqual(ctx.shared.editorPreferences.theme, .system)
            XCTAssertTrue(ctx.shared.editorPreferences.showsLineNumbers)
            XCTAssertEqual(ctx.shared.favorites, ["本地/草稿.md", "iCloud:笔记/本地.md"])
            XCTAssertNotEqual(ctx.env.defaults.object(forKey: CloudPreferencesSync.syncEnabledDefaultsKey) as? Bool, true)
        }

        // 以云端为准：云端有的键套到本机，云端没有的键回到默认值；iCloud 收藏换成云端的，本机工作区的收藏留着；云端不动
        do {
            let ctx = try makeDivergedContext()
            ctx.shared.resolvePreferencesSync(.useCloud)
            XCTAssertTrue(ctx.prefSync.isActive)
            XCTAssertNil(ctx.shared.preferencesSyncPrompt)
            XCTAssertEqual(ctx.shared.editorPreferences.theme, .dark)
            XCTAssertEqual(ctx.shared.editorPreferences.fontSizeOffset, 2)
            XCTAssertFalse(ctx.shared.editorPreferences.showsLineNumbers, "云端没有的键回到默认值，不留下本机以前的改动")
            XCTAssertEqual(Set(ctx.shared.favorites), ["本地/草稿.md", "iCloud:笔记/云端.md"])
            XCTAssertTrue(ctx.kv.writtenDataKeys.isEmpty, "以云端为准不往云端写")
            XCTAssertEqual(ctx.kv.favoritePaths, ["笔记/云端.md"])
            XCTAssertEqual(ctx.env.defaults.object(forKey: CloudPreferencesSync.syncEnabledDefaultsKey) as? Bool, true)

            // 之后只改一项设置，只写这一个键
            ctx.shared.editorPreferences.maxLineWidth = 820
            XCTAssertEqual(ctx.kv.writtenDataKeys, [SyncedPreferenceField.maxLineWidth.kvsKey(for: .phone)])

            // 冷启动：这个账号已经确认过，直接接着同步，不再等、不再问
            let relaunched = try makePreferencesSyncContext(env: ctx.env, kv: ctx.kv)
            XCTAssertTrue(relaunched.prefSync.isActive)
            XCTAssertTrue(relaunched.shared.syncsPreferencesWithICloud)
            XCTAssertNil(relaunched.shared.preferencesSyncPrompt)
            XCTAssertEqual(relaunched.shared.editorPreferences.theme, .dark)
        }

        // 以本机为准：14 项设置全写，本机的默认值盖得掉云端的改动；云端收藏换成本机的；本机不动
        do {
            let ctx = try makeDivergedContext()
            ctx.shared.resolvePreferencesSync(.useLocal)
            XCTAssertTrue(ctx.prefSync.isActive)
            XCTAssertNil(ctx.shared.preferencesSyncPrompt)
            XCTAssertEqual(ctx.kv.stringStorage[Self.themeKey], AppTheme.system.rawValue, "本机的默认主题要盖掉云端的深色")
            XCTAssertEqual(ctx.kv.doubleStorage[Self.fontSizeKey], 0)
            XCTAssertEqual(ctx.kv.boolStorage[Self.lineNumbersKey], true)
            for field in SyncedPreferenceField.allCases {
                let key = field.kvsKey(for: .phone)
                XCTAssertTrue(
                    ctx.kv.boolStorage[key] != nil || ctx.kv.doubleStorage[key] != nil || ctx.kv.stringStorage[key] != nil,
                    "以本机为准时 \(field.rawValue) 也要写上云端"
                )
            }
            XCTAssertEqual(ctx.kv.favoritePaths, ["笔记/本地.md"], "云端有、本机没有的收藏删掉")
            XCTAssertEqual(ctx.shared.editorPreferences.theme, .system)
            XCTAssertTrue(ctx.shared.editorPreferences.showsLineNumbers)
            XCTAssertEqual(ctx.shared.favorites, ["本地/草稿.md", "iCloud:笔记/本地.md"])
        }

        // 两边本来就一样：不问，直接开始，也不用写
        do {
            let kv = InMemoryCloudKVStore()
            kv.boolStorage[Self.lineNumbersKey] = true
            kv.putFavorites(["笔记/乙.md", "笔记/甲.md"])
            let ctx = try makePreferencesSyncContext(kv: kv)
            ctx.shared.editorPreferences.showsLineNumbers = true
            ctx.shared.replaceFavorites(["iCloud:笔记/甲.md", "本地/草稿.md", "iCloud:笔记/乙.md"])
            ctx.shared.syncsPreferencesWithICloud = true
            XCTAssertTrue(ctx.prefSync.isActive)
            XCTAssertNil(ctx.shared.preferencesSyncPrompt)
            XCTAssertTrue(kv.writtenDataKeys.isEmpty)
        }

        // 全是默认值、一条收藏都没有的设备：云端也是空的。确认一次以后，关了再开、冷启动都不再等那个只来一次的通知
        do {
            let ctx = try makePreferencesSyncContext()
            ctx.shared.syncsPreferencesWithICloud = true
            XCTAssertEqual(ctx.prefSync.phase, .awaitingInitialSync)
            ctx.prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [])
            XCTAssertTrue(ctx.prefSync.isActive)
            XCTAssertTrue(ctx.kv.writtenDataKeys.isEmpty)

            ctx.shared.syncsPreferencesWithICloud = false
            XCTAssertEqual(ctx.prefSync.phase, .disabled)
            ctx.shared.syncsPreferencesWithICloud = true
            XCTAssertTrue(ctx.prefSync.isActive, "同一个账号已经确认过云端状态，再开开关不用重新等")

            let relaunched = try makePreferencesSyncContext(env: ctx.env, kv: ctx.kv)
            XCTAssertTrue(relaunched.prefSync.isActive)
            XCTAssertNil(relaunched.shared.preferencesSyncPrompt)
            XCTAssertTrue(ctx.kv.writtenDataKeys.isEmpty)
        }
    }

    func testAccountChangeAutoDisablesAndDoesNotLeakThroughSharedAppStore() throws {
        let noticeKey = CloudPreferencesSync.pendingAccountChangedNoticeDefaultsKey

        // 一、正在同步时换号（通知不带键）
        do {
            let ctx = try makePreferencesSyncContext()
            let (kv, prefSync, shared) = (ctx.kv, ctx.prefSync, ctx.shared)
            shared.replaceFavorites(["iCloud:笔记/甲.md", "本地/草稿.md"])
            shared.syncsPreferencesWithICloud = true
            prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [])
            XCTAssertTrue(prefSync.isActive)
            XCTAssertEqual(kv.favoritePaths, ["笔记/甲.md"])

            // 换号：KVS 里现在是新账号的数据
            kv.writtenKeys.removeAll()
            kv.stringStorage[Self.themeKey] = AppTheme.dark.rawValue
            kv.dictionaryStorage.removeAll()
            kv.putFavorites(["别人的/收藏.md"])
            prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])

            XCTAssertEqual(prefSync.phase, .disabled)
            XCTAssertFalse(shared.syncsPreferencesWithICloud, "换号后自动关闭同步")
            XCTAssertEqual(ctx.env.defaults.object(forKey: CloudPreferencesSync.syncEnabledDefaultsKey) as? Bool, false)
            XCTAssertTrue(ctx.env.defaults.bool(forKey: noticeKey))
            XCTAssertEqual(shared.preferencesSyncPrompt, .accountChanged)
            XCTAssertTrue(kv.writtenDataKeys.isEmpty, "旧账号的设置和收藏不能写进新账号")
            XCTAssertEqual(kv.favoritePaths, ["别人的/收藏.md"])
            XCTAssertEqual(shared.editorPreferences.theme, .system, "新账号的设置不直接套到这台设备上")
            XCTAssertEqual(shared.favorites, ["本地/草稿.md"], "旧账号的 iCloud 收藏从本机清掉，本机工作区的留着（R1）")
            XCTAssertNil(ctx.env.defaults.object(forKey: CloudPreferencesSync.favoritesBaselineDefaultsKey))
            XCTAssertNil(ctx.env.defaults.object(forKey: CloudPreferencesSync.preferencesBaselineDefaultsKey))

            // 新账号的首次同步随后到达：开关已经关了，不读也不写
            prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [Self.themeKey])
            XCTAssertEqual(prefSync.phase, .disabled)
            XCTAssertTrue(kv.writtenDataKeys.isEmpty)
            XCTAssertEqual(shared.editorPreferences.theme, .system)

            // 提示看过以后不再提示；冷启动也不再提示
            shared.acknowledgePreferencesSyncPrompt(.accountChanged)
            XCTAssertNil(shared.preferencesSyncPrompt)
            XCTAssertFalse(ctx.env.defaults.bool(forKey: noticeKey))
            let relaunched = try makePreferencesSyncContext(env: ctx.env, kv: kv)
            XCTAssertEqual(relaunched.prefSync.phase, .disabled)
            XCTAssertNil(relaunched.shared.preferencesSyncPrompt)
        }

        // 二、还在等云端确认时换号（通知带着键）
        do {
            let ctx = try makePreferencesSyncContext()
            let (kv, prefSync, shared) = (ctx.kv, ctx.prefSync, ctx.shared)
            shared.editorPreferences.showsLineNumbers = true
            shared.replaceFavorites(["iCloud:笔记/甲.md"])
            shared.syncsPreferencesWithICloud = true
            XCTAssertEqual(prefSync.phase, .awaitingInitialSync)

            kv.stringStorage[Self.themeKey] = AppTheme.dark.rawValue
            prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [Self.themeKey])
            XCTAssertEqual(prefSync.phase, .disabled)
            XCTAssertFalse(shared.syncsPreferencesWithICloud)
            XCTAssertEqual(shared.preferencesSyncPrompt, .accountChanged)
            XCTAssertTrue(kv.writtenDataKeys.isEmpty)
            XCTAssertEqual(shared.editorPreferences.theme, .system)

            // 提示还没看就关了 App：下次打开时补上这一次提示
            let relaunched = try makePreferencesSyncContext(env: ctx.env, kv: kv)
            XCTAssertEqual(relaunched.shared.preferencesSyncPrompt, .accountChanged)
            XCTAssertFalse(relaunched.shared.syncsPreferencesWithICloud)
        }

        // 三、开关本来就关着：换号不提示；之后打开同步，只改一项设置时只写一个键（基线没有被置空）
        do {
            let ctx = try makePreferencesSyncContext()
            let (kv, prefSync, shared) = (ctx.kv, ctx.prefSync, ctx.shared)
            shared.editorPreferences.showsLineNumbers = true
            prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
            XCTAssertEqual(prefSync.phase, .disabled)
            XCTAssertNil(shared.preferencesSyncPrompt)
            XCTAssertFalse(ctx.env.defaults.bool(forKey: noticeKey), "开关关着时换号不该冒出提示")

            // 新账号云端的设置正好和本机一样：直接开始
            kv.boolStorage[Self.lineNumbersKey] = true
            shared.syncsPreferencesWithICloud = true
            XCTAssertTrue(prefSync.isActive)
            XCTAssertTrue(kv.writtenDataKeys.isEmpty)
            shared.editorPreferences.fontSizeOffset = 2
            XCTAssertEqual(kv.writtenDataKeys, [Self.fontSizeKey], "只改了字号就只写字号这一个键")
        }

        // 四、App 没在运行的时候换了号：下次启动发现账号标识对不上，同样自动关闭并提示一次
        do {
            let first = try makePreferencesSyncContext(accountIdentity: { Data("账号甲".utf8) })
            first.shared.replaceFavorites(["iCloud:笔记/甲.md"])
            first.shared.syncsPreferencesWithICloud = true
            first.prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [])
            XCTAssertTrue(first.prefSync.isActive)
            first.kv.writtenKeys.removeAll()

            // 同一个账号冷启动：接着同步
            let sameAccount = try makePreferencesSyncContext(env: first.env, kv: first.kv, accountIdentity: { Data("账号甲".utf8) })
            XCTAssertTrue(sameAccount.prefSync.isActive)
            XCTAssertNil(sameAccount.shared.preferencesSyncPrompt)

            // 换成另一个账号冷启动
            let otherAccount = try makePreferencesSyncContext(env: first.env, kv: first.kv, accountIdentity: { Data("账号乙".utf8) })
            XCTAssertEqual(otherAccount.prefSync.phase, .disabled)
            XCTAssertFalse(otherAccount.shared.syncsPreferencesWithICloud)
            XCTAssertEqual(otherAccount.shared.preferencesSyncPrompt, .accountChanged)
            XCTAssertTrue(first.kv.writtenDataKeys.isEmpty)
            XCTAssertEqual(first.env.defaults.object(forKey: CloudPreferencesSync.syncEnabledDefaultsKey) as? Bool, false)
        }
    }

    /// 云端只有 iPad 写过的设置，iPhone 这一类的键是空的：缓存已经确认过，不用等通知；
    /// iPhone 这边云端没有数据，直接以这台 iPhone 的设置开始，不动 iPad 的键。
    func testOtherDeviceFamilyKeysConfirmCloudStateWithoutWaiting() throws {
        let kv = InMemoryCloudKVStore()
        let padThemeKey = SyncedPreferenceField.themeRaw.kvsKey(for: .pad)
        kv.stringStorage[padThemeKey] = AppTheme.dark.rawValue
        let ctx = try makePreferencesSyncContext(kv: kv)
        ctx.shared.editorPreferences.showsLineNumbers = true
        ctx.shared.syncsPreferencesWithICloud = true
        XCTAssertTrue(ctx.prefSync.isActive)
        XCTAssertNil(ctx.shared.preferencesSyncPrompt)
        XCTAssertEqual(kv.writtenDataKeys, [Self.lineNumbersKey])
        XCTAssertEqual(kv.stringStorage[padThemeKey], AppTheme.dark.rawValue)
        XCTAssertEqual(ctx.shared.editorPreferences.theme, .system, "iPad 的设置不套到 iPhone 上")
    }

    /// 0.3.2 及更早的版本开着同步升级上来：没有「已确认」标记，按一直在同步处理，不弹框也不重新比对。
    /// 旧版的整份收藏数组不再读（R1）：只认每条一个键的收藏。
    func testLegacyEnabledDeviceKeepsSyncingAfterUpgrade() throws {
        let kv = InMemoryCloudKVStore()
        kv.stringStorage[Self.themeKey] = AppTheme.dark.rawValue
        kv.putFavorites(["笔记/云端.md"])
        kv.arrayStorage["mdmde_synced_icloud_favorites_v1"] = ["笔记/旧版.md"]
        let env = try makeIsolatedDirectories()
        env.defaults.set(true, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
        let fm = FileManager.default
        try fm.createDirectory(at: env.iCloudDocs.appending(path: "笔记", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("云端".utf8).write(to: env.iCloudDocs.appending(path: "笔记/云端.md"))
        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, iCloudDocumentsDirectoryURL: env.iCloudDocs)
        let prefSync = CloudPreferencesSync(cloudStore: kv, defaults: env.defaults, deviceFamily: .phone, accountIdentity: { nil })
        let shared = SharedAppStore(store: store, defaults: env.defaults, preferencesSync: prefSync)

        XCTAssertTrue(prefSync.isActive)
        XCTAssertTrue(shared.syncsPreferencesWithICloud)
        XCTAssertNil(shared.preferencesSyncPrompt)
        // 和以前一样：启动时拉取云端已有的键和收藏
        XCTAssertEqual(shared.editorPreferences.theme, .dark)
        XCTAssertEqual(shared.favorites, ["iCloud:笔记/云端.md"])
        XCTAssertTrue(kv.writtenDataKeys.isEmpty)
        XCTAssertNotNil(env.defaults.data(forKey: CloudPreferencesSync.confirmedAccountDefaultsKey))
    }

    /// 审计跟进（1C）：旧版本开着同步升级上来时拿不到账号标识（没登录、iCloud 云盘整个关着），「已确认」标记只能先记成空的。
    /// 以后哪次启动拿到标识了就补记上，这样再往后 App 没在运行时换了 Apple 账号，冷启动才认得出来。
    func testEmptyConfirmedAccountMarkerIsFilledOnceIdentityIsKnown() throws {
        let env = try makeIsolatedDirectories()
        env.defaults.set(true, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
        let accountA = Data("账号甲".utf8)
        let accountB = Data("账号乙".utf8)
        func coldStart(identity: Data?) -> CloudPreferencesSync {
            CloudPreferencesSync(
                cloudStore: InMemoryCloudKVStore(), defaults: env.defaults, deviceFamily: .phone, accountIdentity: { identity }
            )
        }

        // 升级后第一次启动：拿不到标识，按一直在同步处理
        XCTAssertTrue(coldStart(identity: nil).isActive)
        XCTAssertEqual(env.defaults.data(forKey: CloudPreferencesSync.confirmedAccountDefaultsKey), Data())

        // 之后某次启动拿到了：补记
        XCTAssertTrue(coldStart(identity: accountA).isActive)
        XCTAssertEqual(env.defaults.data(forKey: CloudPreferencesSync.confirmedAccountDefaultsKey), accountA)

        // 再往后 App 没在运行时换了账号：冷启动自动关闭同步，并记下要提示一次
        let switched = coldStart(identity: accountB)
        XCTAssertFalse(switched.isEnabled)
        XCTAssertTrue(switched.hasPendingAccountChangedNotice)
        XCTAssertEqual(env.defaults.object(forKey: CloudPreferencesSync.syncEnabledDefaultsKey) as? Bool, false)
    }

    func testColdStartIdentityChangeScrubsPersistedICloudTabsBeforeWindowMounts() async throws {
        let env = try makeIsolatedDirectories()
        let fm = FileManager.default
        try fm.createDirectory(at: env.iCloudDocs.appending(path: "云笔记", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try Data("# 旧账号文稿\n".utf8).write(to: env.iCloudDocs.appending(path: "云笔记/旧.md"))

        // 先用旧账号打开 iCloud 文稿并持久化标签页到 env.defaults
        do {
            let store1 = WorkspaceStore(
                defaults: env.defaults,
                documentsDirectoryURL: env.localDocs,
                iCloudDocumentsDirectoryURL: env.iCloudDocs
            )
            let shared1 = SharedAppStore(store: store1, defaults: env.defaults)
            let win1 = WindowModel(shared: shared1, isPrimaryWindow: true)
            win1.openFile("iCloud:云笔记/旧.md")
            XCTAssertEqual(win1.currentDocument, "iCloud:云笔记/旧.md")
        }

        // 冷启动时在 WindowModel 挂载前发生 Apple ID 切换：持久化标签页中的旧账号 iCloud 路径必须被清洗
        let oldTokenData = try NSKeyedArchiver.archivedData(withRootObject: "account-A" as NSString, requiringSecureCoding: true)
        env.defaults.set(oldTokenData, forKey: ICloudSyncService.lastIdentityTokenDefaultsKey)

        let store2 = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            initialICloudState: .loading
        )
        let sync2 = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            hasIdentityToken: { true },
            containerResolver: { _ in nil }
        )
        let shared2 = SharedAppStore(store: store2, defaults: env.defaults, iCloudSync: sync2)
        try await Task.sleep(for: .milliseconds(120))

        let win2 = WindowModel(shared: shared2, isPrimaryWindow: true)
        XCTAssertEqual(win2.currentPage, TabPage.startPage, "冷启动切换 Apple ID 后持久化里的旧账号 iCloud 标签页应已被清洗为起始页")
    }
}

extension ICloudSyncTests {
    func testReviewLosingConfirmedAccount() throws {
        let a = Data("账号甲".utf8)
        let b = Data("账号乙".utf8)
        let first = try makePreferencesSyncContext(accountIdentity: { a })
        first.shared.syncsPreferencesWithICloud = true
        first.prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [])
        XCTAssertEqual(first.env.defaults.data(forKey: CloudPreferencesSync.confirmedAccountDefaultsKey), a)
        let middle = try makePreferencesSyncContext(env: first.env, kv: first.kv, accountIdentity: { nil })
        XCTAssertTrue(middle.prefSync.isActive)
        middle.prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [])
        XCTAssertEqual(first.env.defaults.data(forKey: CloudPreferencesSync.confirmedAccountDefaultsKey), a)
        let latest = try makePreferencesSyncContext(env: first.env, kv: first.kv, accountIdentity: { b })
        XCTAssertFalse(latest.prefSync.isEnabled)
        XCTAssertEqual(latest.shared.preferencesSyncPrompt, .accountChanged)
        first.kv.writtenKeys.removeAll()
        latest.shared.editorPreferences.theme = .dark
        latest.shared.replaceFavorites(["iCloud:乙.md"])
        XCTAssertTrue(first.kv.writtenDataKeys.isEmpty)
        latest.shared.acknowledgePreferencesSyncPrompt(.accountChanged)
        let reopened = try makePreferencesSyncContext(env: first.env, kv: first.kv, accountIdentity: { b })
        XCTAssertNil(reopened.shared.preferencesSyncPrompt)
        XCTAssertFalse(reopened.prefSync.isEnabled)
    }
}
