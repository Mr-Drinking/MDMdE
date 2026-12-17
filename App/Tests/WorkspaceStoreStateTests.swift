// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 根文件夹的身份和附件设置，以及导入、改名、删除后的磁盘与索引。

import MarkdownCore
import XCTest
@testable import MDMdE

@MainActor
final class WorkspaceStoreStateTests: XCTestCase {
    // MARK: - 根文件夹的 ID 和附件设置

    func testRenamingRootFolderKeepsItsIDAndAssetSetting() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let local = try await store.createFolder(at: .appDocumentsRoot, named: "项目")
        let cloud = try await store.createFolder(at: .iCloudDocumentsRoot, named: "项目")
        XCTAssertEqual(local, "项目")
        XCTAssertEqual(cloud, "iCloud:项目")
        let localRecord = try XCTUnwrap(store.workspace(named: local))
        let cloudRecord = try XCTUnwrap(store.workspace(named: cloud))
        let localSetting = AssetFolderSetting(placement: .topmost, folderName: "本机图片")
        let cloudSetting = AssetFolderSetting(placement: .nearest, folderName: "云端图片")
        store.setAssetFolderSetting(localSetting, for: localRecord)
        store.setAssetFolderSetting(cloudSetting, for: cloudRecord)

        let renamedLocal = try await store.rename(path: local, to: "计划")
        XCTAssertEqual(renamedLocal, "计划")
        let renamedLocalRecord = try XCTUnwrap(store.workspace(named: renamedLocal))
        XCTAssertEqual(renamedLocalRecord.id, localRecord.id, "改名以后还是同一个根文件夹")
        XCTAssertEqual(store.assetFolderSetting(for: renamedLocalRecord), localSetting)
        // 云端那个同名的文件夹不受影响
        let cloudAfterLocalRename = try XCTUnwrap(store.workspace(named: cloud))
        XCTAssertEqual(cloudAfterLocalRename.id, cloudRecord.id)
        XCTAssertEqual(store.assetFolderSetting(for: cloudAfterLocalRename), cloudSetting)

        let renamedCloud = try await store.rename(path: cloud, to: "云计划")
        XCTAssertEqual(renamedCloud, "iCloud:云计划")
        let renamedCloudRecord = try XCTUnwrap(store.workspace(named: renamedCloud))
        XCTAssertEqual(renamedCloudRecord.id, cloudRecord.id)
        XCTAssertEqual(store.assetFolderSetting(for: renamedCloudRecord), cloudSetting)
        XCTAssertEqual(store.assetFolderSetting(for: try XCTUnwrap(store.workspace(named: renamedLocal))), localSetting)

        // 原来的名字空出来以后再建一个同名的，是新的文件夹：新的 ID，设置从默认的开始
        for destination in [CreateItemDestination.appDocumentsRoot, .iCloudDocumentsRoot] {
            let again = try await store.createFolder(at: destination, named: "项目")
            let fresh = try XCTUnwrap(store.workspace(named: again))
            XCTAssertNotEqual(fresh.id, localRecord.id)
            XCTAssertNotEqual(fresh.id, cloudRecord.id)
            XCTAssertEqual(store.assetFolderSetting(for: fresh), .standard)
        }

        // 设置按文件夹名存，下次启动读得回来
        let relaunched = makeStore(env)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(named: "计划"))), localSetting)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(named: "iCloud:云计划"))), cloudSetting)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(named: "项目"))), .standard)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(named: "iCloud:项目"))), .standard)
    }

    /// 「斟酌笔记」没了以后把别的文件夹改成这个名字，它就成了内置的默认工作区，设置的键也换成内置的那一个。
    func testRootFolderRenamedToDefaultNameKeepsAssetSetting() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let defaultName = WorkspaceStore.defaultWorkspaceName
        try FileManager.default.removeItem(at: env.documents.appending(path: defaultName, directoryHint: .isDirectory))
        await store.rescanAllWorkspacesAsync()
        XCTAssertNil(store.workspace(named: defaultName))

        let folder = try await store.createFolder(at: .appDocumentsRoot, named: "草稿箱")
        let setting = AssetFolderSetting(placement: .topmost, folderName: "插图")
        store.setAssetFolderSetting(setting, for: try XCTUnwrap(store.workspace(named: folder)))

        let renamed = try await store.rename(path: folder, to: defaultName)
        XCTAssertEqual(renamed, defaultName)
        let record = try XCTUnwrap(store.workspace(named: renamed))
        XCTAssertTrue(record.isBuiltIn)
        XCTAssertEqual(store.assetFolderSetting(for: record), setting)

        let relaunched = makeStore(env)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(named: defaultName))), setting)
    }

    func testDeletingRootFolderForgetsItsIDAndAssetSetting() async throws {
        let env = try makeEnvironment()
        // 移不进「最近删除」：先走「没删成」，再走永久删除
        let store = makeStore(env, trashItem: { _ in throw CocoaError(.featureUnsupported) })
        let setting = AssetFolderSetting(placement: .topmost, folderName: "图")

        for destination in [CreateItemDestination.appDocumentsRoot, .iCloudDocumentsRoot] {
            let path = try await store.createFolder(at: destination, named: "临时")
            let record = try XCTUnwrap(store.workspace(named: path))
            store.setAssetFolderSetting(setting, for: record)

            let pending = try await store.trashOrDelete(paths: [path])
            XCTAssertEqual(pending.deletedPaths, [])
            XCTAssertEqual(pending.needsPermanentConfirmation, [path])
            let kept = try XCTUnwrap(store.workspace(named: path), "没删成，文件夹还在")
            XCTAssertEqual(kept.id, record.id)
            XCTAssertEqual(store.assetFolderSetting(for: kept), setting, "没删成，设置也还在")

            let deleted = try await store.trashOrDelete(paths: [path], permanently: true)
            XCTAssertEqual(deleted.deletedPaths, [path])
            XCTAssertNil(store.workspace(named: path))

            let again = try await store.createFolder(at: destination, named: "临时")
            XCTAssertEqual(again, path)
            let fresh = try XCTUnwrap(store.workspace(named: again))
            XCTAssertNotEqual(fresh.id, record.id, "删掉以后再建的同名文件夹是新的")
            XCTAssertEqual(store.assetFolderSetting(for: fresh), .standard, "不沿用被删的那个文件夹的设置")
        }

        let relaunched = makeStore(env)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(named: "临时"))), .standard)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(named: "iCloud:临时"))), .standard)
    }

    func testRepeatedImportsLeaveOriginalAloneAndCanBeRenamedAndDeleted() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let original = try makeExternalFile(in: env, folder: "外面", name: "原稿.md")
        let first = try await store.receiveIncomingFile(url: original)
        let second = try await store.receiveIncomingFile(url: original)
        XCTAssertEqual(first, "斟酌笔记/原稿.md")
        XCTAssertEqual(second, "斟酌笔记/原稿 2.md")
        XCTAssertEqual(store.assetFolderSetting(forDocument: first), .standard)
        let renamed = try await store.rename(path: first, to: "改名.md")
        let deleted = try await store.trashOrDelete(paths: [second])
        XCTAssertEqual(deleted.deletedPaths, [second])
        let relaunched = makeStore(env)
        XCTAssertTrue(relaunched.isFile(renamed))
        XCTAssertFalse(relaunched.isFile(second))
        XCTAssertTrue(relaunched.workspaces(in: .device).isEmpty)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "# 原稿.md\n")
    }

    func testRecoveryCannotFollowLocalDefaultFolderSymlinkIntoCloud() throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let fm = FileManager.default
        try fm.removeItem(at: store.builtInRootURL)
        try fm.createSymbolicLink(at: store.builtInRootURL, withDestinationURL: env.iCloudDocuments)
        XCTAssertEqual(store.localCopyDestination.folder, env.documents)
        XCTAssertEqual(store.localCopyDestination.name, "本地工作区")
    }

    func testInboxSourceSurvivesFailedImport() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let fm = FileManager.default
        let inbox = env.documents.appending(path: "Inbox")
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let source = inbox.appending(path: "待导入.md")
        try Data("待处理".utf8).write(to: source)
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: store.builtInRootURL.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.builtInRootURL.path) }
        do {
            _ = try await store.receiveIncomingFile(url: source)
            XCTFail("只读目的目录不能导入")
        } catch {
            XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "待处理")
            XCTAssertFalse(store.isFile("斟酌笔记/待导入.md"))
        }
    }

    func testImportThroughSymlinkDoesNotKeepWritingToOriginal() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let original = try makeExternalFile(in: env, folder: "外面", name: "稿.md")
        let link = env.root.appending(path: "链接.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        let path = try await store.receiveIncomingFile(url: link)
        let copy = try XCTUnwrap(store.url(for: path))
        XCTAssertNotEqual(copy.resolvingSymlinksInPath(), original.resolvingSymlinksInPath())
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: original))
        try Data("只修改导入稿".utf8).write(to: copy)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "# 稿.md\n")
    }

    func testIncomingFileInMountedFolderIsOpenedAfterRescan() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let mounted = try await store.mountExternalFolder(
            url: try makeExternalFile(in: env, folder: "外面", name: "旧稿.md").deletingLastPathComponent()
        )
        let fresh = try makeExternalFile(in: env, folder: "外面", name: "新稿.md")
        let path = try await store.receiveIncomingFile(url: fresh, defaultLocation: .iCloud)
        XCTAssertEqual(path, mounted.name + "/新稿.md")
        XCTAssertTrue(WorkspaceStore.sameFile(try XCTUnwrap(store.url(for: path)), fresh))
        XCTAssertFalse(store.isFile("iCloud:新稿.md"))
        XCTAssertFalse(store.isFile("斟酌笔记/新稿.md"))
    }

    func testIncomingFileFallsBackToLocalRootWhenCloudUnavailable() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        try FileManager.default.removeItem(at: store.builtInRootURL)
        await store.updateICloudState(.unavailable(.notSignedIn))
        let original = try makeExternalFile(in: env, folder: "外面", name: "稿.md")
        let path = try await store.receiveIncomingFile(url: original, defaultLocation: .iCloud)
        XCTAssertEqual(path, "稿.md")
        XCTAssertTrue(store.isRootLooseFile(path))
        XCTAssertFalse(store.hasDefaultWorkspace)
    }

    // MARK: - 辅助

    private struct Environment {
        let root: URL
        let documents: URL
        let iCloudDocuments: URL
        let defaults: UserDefaults
    }

    /// 每次用全新的文稿目录、云端目录和偏好，测试不碰模拟器里用户的文稿。
    private func makeEnvironment() throws -> Environment {
        let suite = "mdmde.storeState.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        let iCloudDocuments = root.appending(path: "ICloudDocuments", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: iCloudDocuments, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        return Environment(root: root, documents: documents, iCloudDocuments: iCloudDocuments, defaults: defaults)
    }

    /// 同一个环境再建一个，相当于下次启动。
    private func makeStore(
        _ env: Environment,
        trashItem: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    ) -> WorkspaceStore {
        WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.documents,
            iCloudDocumentsDirectoryURL: env.iCloudDocuments,
            trashItem: trashItem
        )
    }

    /// 文稿目录和云端目录以外的一个文件，当作「文件」App 里别处的原件。
    private func makeExternalFile(in env: Environment, folder: String, name: String) throws -> URL {
        let directory = env.root.appending(path: folder, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name)
        try Data("# \(name)\n".utf8).write(to: url)
        return url
    }
}
