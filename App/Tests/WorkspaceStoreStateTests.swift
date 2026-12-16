// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 修复重构计划 3D：拆 `WorkspaceStore.swift` 时改了写法的两组状态，拆之前先钉住它们现在的行为。
//   · 根文件夹的 ID 和附件设置：改名以后跟着走，删掉以后清掉；
//   · 原地打开的外部文稿的登记表：登记、重新登记、在外面被移走、移除引用，以及下次启动读回来。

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

    // MARK: - 原地打开的外部文稿的登记表

    func testRegisteringExternalFilesKeepsOneEntryPerFile() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let first = try makeExternalFile(in: env, folder: "甲", name: "note.md")
        let second = try makeExternalFile(in: env, folder: "乙", name: "note.md")
        let group = WorkspaceStore.standaloneWorkspaceName

        let firstPath = try await store.registerExternalSingleFile(url: first)
        XCTAssertEqual(firstPath, "\(group)/note.md")
        XCTAssertTrue(store.isStandaloneFile(at: firstPath))
        XCTAssertTrue(store.isFile(firstPath))
        XCTAssertFalse(store.standaloneFileNeedsReauth(at: firstPath))

        // 同一个文件再打开一次，不多登记一条
        let firstAgain = try await store.registerExternalSingleFile(url: first)
        XCTAssertEqual(firstAgain, firstPath)
        XCTAssertEqual(store.children(of: group), [firstPath])

        // 另一个文件夹里的同名文件是另一篇，名字后面加序号
        let secondPath = try await store.registerExternalSingleFile(url: second)
        XCTAssertEqual(secondPath, "\(group)/note 2.md")
        XCTAssertEqual(Set(store.children(of: group)), [firstPath, secondPath])
        XCTAssertTrue(WorkspaceStore.sameFile(try XCTUnwrap(store.url(for: firstPath)), first))
        XCTAssertTrue(WorkspaceStore.sameFile(try XCTUnwrap(store.url(for: secondPath)), second))

        let relaunched = makeStore(env)
        for (path, url) in [(firstPath, first), (secondPath, second)] {
            XCTAssertTrue(relaunched.isStandaloneFile(at: path))
            XCTAssertTrue(relaunched.isFile(path))
            XCTAssertFalse(relaunched.standaloneFileNeedsReauth(at: path))
            XCTAssertTrue(WorkspaceStore.sameFile(try XCTUnwrap(relaunched.url(for: path)), url))
        }
    }

    func testReRegisteringUnavailableExternalFileMakesItUsableAgain() async throws {
        let env = try makeEnvironment()
        let original = try makeExternalFile(in: env, folder: "甲", name: "稿.md")
        let path = try await makeStore(env).registerExternalSingleFile(url: original)

        // 原件没了：下次启动时这一条还在，只是打不开，等用户重新选
        try FileManager.default.removeItem(at: original)
        let store = makeStore(env)
        XCTAssertTrue(store.isStandaloneFile(at: path))
        XCTAssertTrue(store.standaloneFileNeedsReauth(at: path))
        XCTAssertFalse(store.isFile(path))
        XCTAssertNil(store.url(for: path))

        // 原处又有了这个文件，重新选它：还是原来那一条，能打开了
        try Data("# 回来了\n".utf8).write(to: original)
        let again = try await store.registerExternalSingleFile(url: original)
        XCTAssertEqual(again, path)
        XCTAssertFalse(store.standaloneFileNeedsReauth(at: path))
        XCTAssertTrue(store.isFile(path))
        XCTAssertEqual(store.children(of: WorkspaceStore.standaloneWorkspaceName), [path])

        let relaunched = makeStore(env)
        XCTAssertFalse(relaunched.standaloneFileNeedsReauth(at: path))
        XCTAssertTrue(relaunched.isFile(path))
    }

    func testExternalMoveOfStandaloneFileMovesItsEntry() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let fm = FileManager.default
        let group = WorkspaceStore.standaloneWorkspaceName
        let original = try makeExternalFile(in: env, folder: "甲", name: "note.md")
        let oldPath = try await store.registerExternalSingleFile(url: original)

        let missing = await store.migrateStandaloneExternalMove(from: "\(group)/没登记过.md", to: original)
        XCTAssertNil(missing, "没登记过的路径不迁移")

        // 在「文件」App 里改了名、换了文件夹
        let movedFolder = env.root.appending(path: "乙", directoryHint: .isDirectory)
        try fm.createDirectory(at: movedFolder, withIntermediateDirectories: true)
        let moved = movedFolder.appending(path: "改过名.md")
        try fm.moveItem(at: original, to: moved)
        let migrated = await store.migrateStandaloneExternalMove(from: oldPath, to: moved)
        let newPath = try XCTUnwrap(migrated)
        XCTAssertEqual(newPath, "\(group)/改过名.md")
        XCTAssertFalse(store.isStandaloneFile(at: oldPath))
        XCTAssertFalse(store.isFile(oldPath))
        XCTAssertTrue(store.isStandaloneFile(at: newPath))
        XCTAssertTrue(store.isFile(newPath))
        XCTAssertFalse(store.standaloneFileNeedsReauth(at: newPath))
        XCTAssertEqual(store.children(of: group), [newPath])
        XCTAssertTrue(WorkspaceStore.sameFile(try XCTUnwrap(store.url(for: newPath)), moved))

        // 只换了文件夹、名字没变：路径不变，地址换成新的
        let movedAgain = env.root.appending(path: "丙", directoryHint: .isDirectory).appending(path: "改过名.md")
        try fm.createDirectory(at: movedAgain.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: moved, to: movedAgain)
        let samePath = await store.migrateStandaloneExternalMove(from: newPath, to: movedAgain)
        XCTAssertEqual(samePath, newPath)
        XCTAssertTrue(store.isStandaloneFile(at: newPath))
        XCTAssertEqual(store.children(of: group), [newPath])
        XCTAssertTrue(WorkspaceStore.sameFile(try XCTUnwrap(store.url(for: newPath)), movedAgain))

        let relaunched = makeStore(env)
        XCTAssertFalse(relaunched.isStandaloneFile(at: oldPath))
        XCTAssertTrue(relaunched.isStandaloneFile(at: newPath))
        XCTAssertFalse(relaunched.standaloneFileNeedsReauth(at: newPath))
        XCTAssertEqual(relaunched.children(of: group), [newPath])
        XCTAssertTrue(WorkspaceStore.sameFile(try XCTUnwrap(relaunched.url(for: newPath)), movedAgain))
    }

    func testRemovingStandaloneFileDropsItsEntryAndLeavesTheOriginal() async throws {
        let env = try makeEnvironment()
        // 「移除」原地打开的文稿不该动磁盘：真去删就让用例失败
        let store = makeStore(env, trashItem: { url in
            XCTFail("原地打开的外部文稿不能移到「最近删除」：\(url.lastPathComponent)")
        })
        let group = WorkspaceStore.standaloneWorkspaceName
        let kept = try makeExternalFile(in: env, folder: "甲", name: "留着.md")
        let removed = try makeExternalFile(in: env, folder: "甲", name: "移除.md")
        let keptPath = try await store.registerExternalSingleFile(url: kept)
        let removedPath = try await store.registerExternalSingleFile(url: removed)
        XCTAssertEqual(Set(store.children(of: group)), [removedPath, keptPath])

        let result = try await store.trashOrDelete(paths: [removedPath])
        XCTAssertEqual(result.deletedPaths, [removedPath])
        XCTAssertEqual(result.needsPermanentConfirmation, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: removed.path), "只移除引用，原件留在原处")
        XCTAssertFalse(store.isStandaloneFile(at: removedPath))
        XCTAssertFalse(store.isFile(removedPath))
        XCTAssertFalse(store.standaloneFileNeedsReauth(at: removedPath))
        XCTAssertEqual(store.children(of: group), [keptPath])

        // 永久删除也一样只移除引用；最后一条移走以后「外部文稿」这一组不再列出来
        let last = try await store.trashOrDelete(paths: [keptPath], permanently: true)
        XCTAssertEqual(last.deletedPaths, [keptPath])
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertNil(store.workspace(named: group))

        let relaunched = makeStore(env)
        XCTAssertFalse(relaunched.isStandaloneFile(at: removedPath))
        XCTAssertFalse(relaunched.isStandaloneFile(at: keptPath))
        XCTAssertNil(relaunched.workspace(named: group))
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
