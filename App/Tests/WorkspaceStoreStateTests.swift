// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 根文件夹的身份和附件设置，以及导入、改名、删除后的磁盘与索引。

import MarkdownCore
import XCTest
@testable import MDMdE

@MainActor
final class WorkspaceStoreStateTests: XCTestCase {
    // MARK: - iCloud 冻结时灰着的文件树

    /// 重新载入以后第一次扫描还没回来又冻结：还是原来的账号，照旧灰着列；换了账号的，不能拿旧账号的来列。
    func testFrozenTreeAfterAnotherFreezeBelongsToTheAccount() async throws {
        for account in ["甲", "乙"] {
            let env = try makeEnvironment(), store = makeStore(env)
            store.startICloudFreeze(ICloudFreezeMachine(initiallyNormal: true, confirmedAccount: Data("甲".utf8), lastContainerPath: "容器"))
            _ = try await store.createFolder(in: WorkspacePath(.iCloud), named: "项目")
            XCTAssertNil(store.frozenICloudTree, "没冻结时不给")
            store.loseICloud()
            XCTAssertEqual(store.displayedWorkspaces(in: .iCloud).map(\.path), ["iCloud://项目"])
            store.loseICloud()
            XCTAssertEqual(store.displayedWorkspaces(in: .iCloud).map(\.path), ["iCloud://项目"], "再撤一次索引，不能被空的盖掉")

            _ = store.applyICloudFreezeSignal(.connected(account: Data(account.utf8), containerPath: "容器"), hasFrozenItems: true)
            XCTAssertTrue(store.endICloudFreeze(try XCTUnwrap(store.iCloudFreeze.beginReload())))
            XCTAssertTrue(store.displayedWorkspaces(in: .iCloud).isEmpty)
            store.loseICloud()
            XCTAssertEqual(store.displayedWorkspaces(in: .iCloud).map(\.path), account == "甲" ? ["iCloud://项目"] : [], account)
        }
    }

    // MARK: - 根文件夹的 ID 和附件设置

    func testRenamingRootFolderKeepsItsIDAndAssetSetting() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let local = try await store.createFolder(in: WorkspacePath(.local), named: "项目")
        let cloud = try await store.createFolder(in: WorkspacePath(.iCloud), named: "项目")
        XCTAssertEqual(local, "项目")
        XCTAssertEqual(cloud, "iCloud://项目")
        let localRecord = try XCTUnwrap(store.workspace(at: local))
        let cloudRecord = try XCTUnwrap(store.workspace(at: cloud))
        let localSetting = AssetFolderSetting(placement: .topmost, folderName: "本机图片")
        let cloudSetting = AssetFolderSetting(placement: .nearest, folderName: "云端图片")
        store.setAssetFolderSetting(localSetting, for: localRecord)
        store.setAssetFolderSetting(cloudSetting, for: cloudRecord)

        let renamedLocal = try await store.rename(path: local, to: "计划")
        XCTAssertEqual(renamedLocal, "计划")
        let renamedLocalRecord = try XCTUnwrap(store.workspace(at: renamedLocal))
        XCTAssertEqual(renamedLocalRecord.id, localRecord.id, "改名以后还是同一个根文件夹")
        XCTAssertEqual(store.assetFolderSetting(for: renamedLocalRecord), localSetting)
        // 云端那个同名的文件夹不受影响
        let cloudAfterLocalRename = try XCTUnwrap(store.workspace(at: cloud))
        XCTAssertEqual(cloudAfterLocalRename.id, cloudRecord.id)
        XCTAssertEqual(store.assetFolderSetting(for: cloudAfterLocalRename), cloudSetting)

        let renamedCloud = try await store.rename(path: cloud, to: "云计划")
        XCTAssertEqual(renamedCloud, "iCloud://云计划")
        let renamedCloudRecord = try XCTUnwrap(store.workspace(at: renamedCloud))
        XCTAssertEqual(renamedCloudRecord.id, cloudRecord.id)
        XCTAssertEqual(store.assetFolderSetting(for: renamedCloudRecord), cloudSetting)
        XCTAssertEqual(store.assetFolderSetting(for: try XCTUnwrap(store.workspace(at: renamedLocal))), localSetting)

        // 原来的名字空出来以后再建一个同名的，是新的文件夹：新的 ID，设置从默认的开始
        for destination in [WorkspacePath(.local), WorkspacePath(.iCloud)] {
            let again = try await store.createFolder(in: destination, named: "项目")
            let fresh = try XCTUnwrap(store.workspace(at: again))
            XCTAssertNotEqual(fresh.id, localRecord.id)
            XCTAssertNotEqual(fresh.id, cloudRecord.id)
            XCTAssertEqual(store.assetFolderSetting(for: fresh), .standard)
        }

        // 设置按文件夹名存，下次启动读得回来
        let relaunched = makeStore(env)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(at: "计划"))), localSetting)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(at: "iCloud://云计划"))), cloudSetting)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(at: "项目"))), .standard)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(at: "iCloud://项目"))), .standard)
    }

    /// 「斟酌笔记」没了以后把别的文件夹改成这个名字，它就成了内置的默认工作区，设置的键也换成内置的那一个。
    func testRootFolderRenamedToDefaultNameKeepsAssetSetting() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let defaultFolder = WorkspaceStore.defaultWorkspacePath
        try FileManager.default.removeItem(at: env.documents.appending(path: defaultFolder.name, directoryHint: .isDirectory))
        await store.rescanAllWorkspacesAsync()
        XCTAssertNil(store.workspace(at: defaultFolder))

        let folder = try await store.createFolder(in: WorkspacePath(.local), named: "草稿箱")
        let setting = AssetFolderSetting(placement: .topmost, folderName: "插图")
        store.setAssetFolderSetting(setting, for: try XCTUnwrap(store.workspace(at: folder)))

        let renamed = try await store.rename(path: folder, to: defaultFolder.name)
        XCTAssertEqual(renamed, defaultFolder)
        let record = try XCTUnwrap(store.workspace(at: renamed))
        XCTAssertTrue(record.isBuiltIn)
        XCTAssertEqual(store.assetFolderSetting(for: record), setting)

        let relaunched = makeStore(env)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(at: defaultFolder))), setting)
    }

    /// 散在根目录下的文稿，附件放在哪里本地、iCloud 各设各的，和里面的文件夹互不相干，下次启动读得回来。
    func testRootLooseAssetSettingsAreKeptApart() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let folder = try await store.createFolder(in: WorkspacePath(.local), named: "项目")
        let local = AssetFolderSetting(placement: .topmost, folderName: "本机图片"), cloud = AssetFolderSetting(placement: .nearest, folderName: "云端图片")
        store.setAssetFolderSetting(local, for: .localRoot)
        XCTAssertEqual(store.assetFolderSetting(forDocument: "iCloud://散稿.md"), .standard, "没设过的是默认的")
        store.setAssetFolderSetting(cloud, for: .iCloudRoot)
        for store in [store, makeStore(env)] {
            XCTAssertEqual(store.assetFolderSetting(forDocument: "散稿.md"), local)
            XCTAssertEqual(store.assetFolderSetting(forDocument: "iCloud://散稿.md"), cloud)
            XCTAssertEqual(store.assetFolderSetting(forDocument: "\(folder)/稿.md"), .standard)
        }
    }

    /// 附件设置存盘的键不能改：改了，升级以后设过的就读不出了。照存盘的写法写进去，看各处读到的是不是自己那一份。
    func testSavedAssetSettingsAreStillFoundUnderTheirKeys() async throws {
        let env = try makeEnvironment()
        let fm = FileManager.default, defaultName = WorkspaceStore.defaultWorkspaceName
        for folder in [env.documents, env.iCloudDocuments] {
            for name in ["项目", defaultName] {
                try fm.createDirectory(at: folder.appending(path: name, directoryHint: .isDirectory), withIntermediateDirectories: true)
            }
        }
        let outside = env.root.appending(path: "外面/项目", directoryHint: .isDirectory)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let external = try await makeStore(env).mountExternalFolder(url: outside)

        let roots: [(key: String, root: WorkspacePath)] = [
            ("root:local", WorkspacePath(.local)), ("root:iCloud", WorkspacePath(.iCloud)),
            ("folder:项目", "项目"), ("icloud-folder:项目", "iCloud://项目"),
            ("id:00000000-0000-4000-8000-000000000001", WorkspaceStore.defaultWorkspacePath),
            ("icloud-folder:\(defaultName)", WorkspaceStore.iCloudDefaultWorkspacePath),
            ("id:\(external.id.uuidString)", external.path),
        ]
        let saved = Dictionary(uniqueKeysWithValues: roots.enumerated().map { number, item in
            (item.key, AssetFolderSetting(placement: .topmost, folderName: "图片\(number)"))
        })
        let defaultsKey = "mdmde_assetFolderSettings_v1"
        env.defaults.set(try JSONEncoder().encode(saved), forKey: defaultsKey)

        let store = makeStore(env)
        for (key, root) in roots {
            XCTAssertEqual(store.assetFolderSetting(forDocument: root.appending("稿.md")), saved[key], key)
        }
        // 再存一次，写回去的还是这几个键
        store.setAssetFolderSetting(.standard, for: .localRoot)
        let written = try JSONDecoder().decode([String: AssetFolderSetting].self, from: XCTUnwrap(env.defaults.data(forKey: defaultsKey)))
        XCTAssertEqual(written, saved.merging(["root:local": .standard]) { $1 })
    }

    func testDeletingRootFolderForgetsItsIDAndAssetSetting() async throws {
        let env = try makeEnvironment()
        // 移不进「最近删除」：先走「没删成」，再走永久删除
        let store = makeStore(env, trashItem: { _ in throw CocoaError(.featureUnsupported) })
        let setting = AssetFolderSetting(placement: .topmost, folderName: "图")

        for destination in [WorkspacePath(.local), WorkspacePath(.iCloud)] {
            let path = try await store.createFolder(in: destination, named: "临时")
            let record = try XCTUnwrap(store.workspace(at: path))
            store.setAssetFolderSetting(setting, for: record)

            let pending = try await store.trashOrDelete(paths: [path])
            XCTAssertEqual(pending.deletedPaths, [])
            XCTAssertEqual(pending.needsPermanentConfirmation, [path])
            let kept = try XCTUnwrap(store.workspace(at: path), "没删成，文件夹还在")
            XCTAssertEqual(kept.id, record.id)
            XCTAssertEqual(store.assetFolderSetting(for: kept), setting, "没删成，设置也还在")

            let deleted = try await store.trashOrDelete(paths: [path], permanently: true)
            XCTAssertEqual(deleted.deletedPaths, [path])
            XCTAssertNil(store.workspace(at: path))

            let again = try await store.createFolder(in: destination, named: "临时")
            XCTAssertEqual(again, path)
            let fresh = try XCTUnwrap(store.workspace(at: again))
            XCTAssertNotEqual(fresh.id, record.id, "删掉以后再建的同名文件夹是新的")
            XCTAssertEqual(store.assetFolderSetting(for: fresh), .standard, "不沿用被删的那个文件夹的设置")
        }

        let relaunched = makeStore(env)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(at: "临时"))), .standard)
        XCTAssertEqual(relaunched.assetFolderSetting(for: try XCTUnwrap(relaunched.workspace(at: "iCloud://临时"))), .standard)
    }

    /// 「＋」的默认位置照磁盘定：「斟酌笔记」刚在「文件」App里建好、索引里还没有，也建得进去；刚在那边删掉、索引里还有，就报错，不在别处另建。
    func testDefaultFolderIsFoundOnDiskBeforeItIsIndexed() async throws {
        let env = try makeEnvironment(), store = makeStore(env), fm = FileManager.default
        try fm.removeItem(at: env.documents.appending(path: WorkspaceStore.defaultWorkspaceName, directoryHint: .isDirectory))
        await store.rescanAllWorkspacesAsync()
        for (location, path, root) in [
            (DefaultCreateLocation.local, WorkspaceStore.defaultWorkspacePath, env.documents),
            (.iCloud, WorkspaceStore.iCloudDefaultWorkspacePath, env.iCloudDocuments),
        ] {
            let folder = root.appending(path: path.name, directoryHint: .isDirectory)
            XCTAssertEqual(store.toolbarDestination(for: location), WorkspacePath(path.scope), "没有「斟酌笔记」，建在根目录")
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            XCTAssertFalse(store.isFolder(path), "还没重新扫描")
            XCTAssertEqual(store.toolbarDestination(for: location), path)
            let made = try await store.createDocument(in: path, named: "新稿")
            XCTAssertEqual(made, path.appending("新稿.md"))
            XCTAssertTrue(store.isFile(made))

            try fm.removeItem(at: folder)
            XCTAssertTrue(store.isFolder(path), "还没重新扫描")
            let others = try fm.contentsOfDirectory(atPath: root.path)
            do {
                _ = try await store.createDocument(in: path, named: "再来一篇")
                XCTFail("文件夹没了，不能说建好了")
            } catch {}
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), others, "不在别处另建")
        }
    }

    /// iCloud 正在重新连接（账号没变，列表还留着）：往里面导入，说的是 iCloud 用不了，不是文件夹不存在。「斟酌笔记」和别的文件夹一样。
    func testImportingWhileICloudReconnectsSaysItIsUnavailable() async throws {
        let env = try makeEnvironment(), store = makeStore(env)
        let folder = try await store.createFolder(in: WorkspacePath(.iCloud), named: WorkspaceStore.defaultWorkspaceName)
        let other = try await store.createFolder(in: WorkspacePath(.iCloud), named: "项目")
        await store.updateICloudState(.loading)
        for path in [folder, other] {
            XCTAssertTrue(store.isFolder(path), "列表还留着")
            XCTAssertThrowsError(try store.importDestinationSnapshot(path), path.address) { error in
                guard case .iCloudUnavailable = error as? FileImportIssue else { return XCTFail("\(path.address)：\(error)") }
            }
        }
    }

    /// 导入到根目录的文件夹不能占用系统的收件箱，另取名字，两边都一样；放进别的文件夹里照用原名。
    func testImportedFolderDoesNotTakeOverTheSystemInbox() async throws {
        let env = try makeEnvironment(), store = makeStore(env)
        let source = try makeExternalFile(in: env, folder: "外面/Inbox", name: "稿.md").deletingLastPathComponent()
        let inner = try await store.createFolder(in: WorkspaceStore.defaultWorkspacePath, named: "夹")
        for (destination, name) in [(WorkspacePath(.local), "Inbox 2"), (WorkspacePath(.iCloud), "Inbox 2"), (inner, "Inbox")] {
            let imported = try await store.importItems(from: [source], into: store.importDestinationSnapshot(destination))
            XCTAssertEqual(imported, [destination.appending(name)])
            XCTAssertTrue(store.isFile(destination.appending(name).appending("稿.md")))
        }
    }

    func testRepeatedImportsReuseIdenticalCopyWhilePickerCreatesNewCopy() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let original = try makeExternalFile(in: env, folder: "外面", name: "原稿.md")
        let first = try await store.receiveIncomingFile(url: original)
        let second = try await store.receiveIncomingFile(url: original)
        let picked = try await store.receiveIncomingFile(url: original, fromPicker: true)
        XCTAssertEqual(first, "斟酌笔记/原稿.md")
        XCTAssertEqual(second, "斟酌笔记/原稿.md", "再次打开未修改的原件应复用已有副本")
        XCTAssertEqual(picked, "斟酌笔记/原稿 2.md", "通过选择器主动导入仍创建新副本")
        XCTAssertEqual(store.assetFolderSetting(forDocument: first), .standard)
        let renamed = try await store.rename(path: first, to: "改名.md")
        let deleted = try await store.trashOrDelete(paths: [picked])
        XCTAssertEqual(deleted.deletedPaths, [picked])
        let relaunched = makeStore(env)
        XCTAssertTrue(relaunched.isFile(renamed))
        XCTAssertFalse(relaunched.isFile(picked))
        XCTAssertTrue(relaunched.workspaces(in: .external).isEmpty)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "# 原稿.md\n")
    }

    func testModifiedOriginalOrCopyCreatesNewNumberedCopyThenReusesIt() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let original = try makeExternalFile(in: env, folder: "外面", name: "稿.md")
        let first = try await store.receiveIncomingFile(url: original)
        XCTAssertEqual(first, "斟酌笔记/稿.md")
        // 与原件字节数相同但内容不同时，不能误复用
        let firstURL = try XCTUnwrap(store.url(for: first))
        try Data("# 变.md\n".utf8).write(to: firstURL)
        let second = try await store.receiveIncomingFile(url: original)
        XCTAssertEqual(second, "斟酌笔记/稿 2.md")
        let third = try await store.receiveIncomingFile(url: original)
        XCTAssertEqual(third, "斟酌笔记/稿 2.md")
        XCTAssertEqual(store.readTextFromDisk(at: first), "# 变.md\n")
        XCTAssertEqual(store.readTextFromDisk(at: second), "# 稿.md\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.builtInRootURL.appending(path: "稿 3.md").path))
    }

    func testIncomingDedupSkipsSymlinkUnreadableAndPlaceholderCandidates() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let fm = FileManager.default
        let original = try makeExternalFile(in: env, folder: "外面", name: "稿.md")

        // 1. 同名符号链接指向原件也不能误复用
        let symlink = store.builtInRootURL.appending(path: "稿.md")
        try fm.createSymbolicLink(at: symlink, withDestinationURL: original)
        // 2. 同名占位符跳过（仍占掉编号 2）
        let placeholder = store.builtInRootURL.appending(path: ".稿 2.md.icloud")
        try Data("占位符".utf8).write(to: placeholder)
        // 3. 不可读的普通文件跳过（仍占掉编号 3）
        let unreadable = store.builtInRootURL.appending(path: "稿 3.md")
        try Data("# 稿.md\n".utf8).write(to: unreadable)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path) }

        let imported = try await store.receiveIncomingFile(url: original)
        XCTAssertEqual(imported, "斟酌笔记/稿 4.md")
        let importedURL = try XCTUnwrap(store.url(for: imported))
        XCTAssertNotEqual(importedURL.resolvingSymlinksInPath(), original.resolvingSymlinksInPath())
        let reused = try await store.receiveIncomingFile(url: original)
        XCTAssertEqual(reused, "斟酌笔记/稿 4.md")
    }

    func testIncomingReuseSkipsCopiesWithUnsavedChanges() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let original = try makeExternalFile(in: env, folder: "外面", name: "稿.md")
        let first = try await store.receiveIncomingFile(url: original)
        XCTAssertEqual(first, "斟酌笔记/稿.md")

        // 磁盘上一致、但打开着且有未保存更改的副本不复用，免得结果取决于自动保存赶没赶上
        var unsaved: Set<WorkspacePath> = [first]
        store.unsavedDocumentPaths = { unsaved }
        let second = try await store.receiveIncomingFile(url: original)
        XCTAssertEqual(second, "斟酌笔记/稿 2.md")
        // 大小写不同的同一文件名也算
        unsaved = ["斟酌笔记/稿.MD", second]
        let third = try await store.receiveIncomingFile(url: original)
        XCTAssertEqual(third, "斟酌笔记/稿 3.md")

        // 别的目录里同名的未保存文稿不影响这里的复用
        unsaved = ["别处/稿.md"]
        let fourth = try await store.receiveIncomingFile(url: original)
        XCTAssertEqual(fourth, first, "更改保存或放弃以后照常复用编号最小的一份")
        XCTAssertEqual(store.readTextFromDisk(at: first), "# 稿.md\n")
    }

    func testIncomingEmptyFileReusesExistingEmptyCopy() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let original = env.root.appending(path: "空稿.md")
        try Data().write(to: original)
        let first = try await store.receiveIncomingFile(url: original)
        let second = try await store.receiveIncomingFile(url: original)
        XCTAssertEqual(first, "斟酌笔记/空稿.md")
        XCTAssertEqual(second, "斟酌笔记/空稿.md")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.builtInRootURL.appending(path: "空稿 2.md").path))
    }

    func testReusedInboxCopyChecksDiskAndPreservesInboxOnMismatchOrIdentityChange() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let fm = FileManager.default
        let existing = store.builtInRootURL.appending(path: "稿.md")
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        try Data("甲".utf8).write(to: existing)
        try fm.setAttributes([.modificationDate: timestamp], ofItemAtPath: existing.path)
        let inbox = env.documents.appending(path: "Inbox", directoryHint: .isDirectory)
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let source = inbox.appending(path: "稿.md")
        try Data("甲".utf8).write(to: source)

        // 正常复用并清理 Inbox
        let path = try await store.receiveIncomingFile(url: source)
        XCTAssertEqual(path, "斟酌笔记/稿.md")
        XCTAssertFalse(fm.fileExists(atPath: source.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: store.builtInRootURL.path).filter { $0.hasPrefix("稿") }, ["稿.md"])

        // 复核前现有副本被原地等长改写：必须报错并保留 Inbox 来源和修改后的副本
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        try Data("甲".utf8).write(to: source)
        let prepared = try await store.prepareIncomingFile(url: source)
        let before = try XCTUnwrap(ImportDiskIdentity(at: existing))
        let writer = try FileHandle(forWritingTo: existing)
        try writer.write(contentsOf: Data("乙".utf8))
        try writer.close()
        try fm.setAttributes([.modificationDate: timestamp], ofItemAtPath: existing.path)
        XCTAssertEqual(ImportDiskIdentity(at: existing), before)
        try await assertCopyNotOpened(prepared, in: store, reused: true)
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "甲")
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "乙")

        // 复用没有写入文件，不留「已复制未确认」的标记：重启后重新核对，现有副本已不一致就正常导入新副本并清掉 Inbox
        let relaunched = makeStore(env)
        let retried = try await relaunched.receiveIncomingFile(url: source)
        XCTAssertEqual(retried, "斟酌笔记/稿 2.md")
        XCTAssertEqual(relaunched.readTextFromDisk(at: retried), "甲")
        XCTAssertFalse(fm.fileExists(atPath: source.path))
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "乙")

        // 复用候选在打开前被换成另一份不同身份的文件：不打开、不删除新文件
        let another = try makeExternalFile(in: env, folder: "外面", name: "替换.md")
        let target = store.builtInRootURL.appending(path: "替换.md")
        try Data("# 替换.md\n".utf8).write(to: target)
        await store.rescanAllWorkspacesAsync()
        let reusedPrepared = try await store.prepareIncomingFile(url: another)
        guard case .copy(let reusedPending) = reusedPrepared else {
            return XCTFail("应走复用副本路径：\(reusedPrepared)")
        }
        XCTAssertTrue(reusedPending.diskItem.reused)
        let moved = store.builtInRootURL.appending(path: "原副本.md")
        try fm.moveItem(at: target, to: moved)
        try Data("新同名稿".utf8).write(to: target)
        await store.rescanAllWorkspacesAsync()
        try await assertCopyNotOpened(reusedPrepared, in: store, named: "替换.md", reused: true)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "新同名稿")
        XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "# 替换.md\n")
    }

    func testReusedICloudCopyRejectsGenerationChangeBeforeOpening() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let existing = env.iCloudDocuments.appending(path: "云稿.md")
        try Data("一致正文".utf8).write(to: existing)
        let source = try makeExternalFile(in: env, folder: "外面", name: "云稿.md")
        try Data("一致正文".utf8).write(to: source)
        await store.rescanAllWorkspacesAsync()

        let prepared = try await store.prepareIncomingFile(url: source, defaultLocation: .iCloud)
        guard case .copy(let pending) = prepared else {
            return XCTFail("应走复用副本路径：\(prepared)")
        }
        XCTAssertTrue(pending.diskItem.reused)
        let next = store.beginICloudImportTransition()
        await store.updateICloudState(.available(documentsURL: env.iCloudDocuments), announcedGeneration: next)
        try await assertCopyNotOpened(prepared, in: store, named: "云稿.md", reused: true)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: env.iCloudDocuments.path), ["云稿.md"])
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
        XCTAssertEqual(path, mounted.path.appending("新稿.md"))
        XCTAssertTrue(WorkspaceStore.sameFile(try XCTUnwrap(store.url(for: path)), fresh))
        XCTAssertFalse(store.isFile("iCloud://新稿.md"))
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

    func testOutsideSourceDoesNotOpenIndexedAliasInsideWorkspace() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let original = try makeExternalFile(in: env, folder: "外面", name: "原稿.md")
        let alias = store.builtInRootURL.appending(path: "链接.md")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: original)
        await store.rescanAllWorkspacesAsync()
        let aliasPath: WorkspacePath = "斟酌笔记/链接.md"
        XCTAssertTrue(store.isFile(aliasPath))
        let opened = try await store.receiveIncomingFile(url: alias)
        XCTAssertEqual(opened, aliasPath, "明确点的是已索引的入口")
        let imported = try await store.receiveIncomingFile(url: original)
        XCTAssertEqual(imported, "斟酌笔记/原稿.md")
        let copy = try XCTUnwrap(store.url(for: imported))
        XCTAssertFalse(WorkspaceStore.sameFile(copy, original))
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: original))
    }

    func testCloudDestinationChangeDuringDownloadDoesNotCopyOrOpenAnotherFile() async throws {
        let env = try makeEnvironment()
        let cloudB = env.root.appending(path: "容器乙", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cloudB, withIntermediateDirectories: true)
        let otherDraft = cloudB.appending(path: "慢稿.md")
        try Data("乙账号自己的稿".utf8).write(to: otherDraft)
        let source = try makeExternalFile(in: env, folder: "来源", name: ".慢稿.md.icloud")
        let gate = ImportDownloadGate()
        let store = WorkspaceStore(
            defaults: env.defaults, documentsDirectoryURL: env.documents, iCloudDocumentsDirectoryURL: env.iCloudDocuments,
            downloadUbiquitousItem: { logical, _ in
                await gate.pause()
                try Data("待导入正文".utf8).write(to: logical)
                return logical
            }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults)
        shared.defaultCreateLocation = .iCloud
        let window = WindowModel(shared: shared, isPrimaryWindow: false)
        window.openIncomingFile(source)
        let paused = try await waitForImportCondition { await gate.isPaused }
        XCTAssertTrue(paused)
        await store.updateICloudState(.available(documentsURL: cloudB))
        await gate.resume()
        let completed = try await waitForImportCondition { window.pendingErrorAlert != nil || window.currentDocument != nil }
        XCTAssertTrue(completed)
        XCTAssertNil(window.currentDocument)
        XCTAssertEqual(window.pendingErrorAlert?.title, "无法导入文稿")
        XCTAssertFalse(FileManager.default.fileExists(atPath: env.iCloudDocuments.appending(path: "慢稿.md").path))
        XCTAssertEqual(try String(contentsOf: otherDraft, encoding: .utf8), "乙账号自己的稿")
    }

    func testGenerationChangeAtSameCloudURLDoesNotPublishCopyOrConsumeInbox() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let inbox = env.documents.appending(path: "Inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let source = inbox.appending(path: "待打开.md")
        try Data("已交付正文".utf8).write(to: source)
        let prepared = try await store.prepareIncomingFile(url: source, defaultLocation: .iCloud)

        let next = store.beginICloudImportTransition()
        await store.updateICloudState(.available(documentsURL: env.iCloudDocuments), announcedGeneration: next)
        try await assertCopyNotOpened(prepared, in: store, named: "待打开.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        let relaunched = makeStore(env)
        do {
            _ = try await relaunched.receiveIncomingFile(url: source, defaultLocation: .iCloud)
            XCTFail("重启时也不能对已落盘的同一交付盲目复制")
        } catch let issue as FileImportIssue {
            guard case .copiedButNotOpened("待打开.md") = issue else { return XCTFail("错误状态：\(issue)") }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: env.iCloudDocuments.path), ["待打开.md"])
    }

    func testCopiedFileAtSamePathWithDifferentIdentityIsNotOpenedOrDeleted() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let source = try makeExternalFile(in: env, folder: "外面", name: "稿.md")
        let initial = try await store.prepareIncomingFile(url: source)
        let destination = store.builtInRootURL.appending(path: "稿.md")
        let renamed = store.builtInRootURL.appending(path: "实际副本.md")
        try FileManager.default.moveItem(at: destination, to: renamed)
        try Data("新同名稿，不能误开或误删".utf8).write(to: destination)
        await store.rescanAllWorkspacesAsync()
        try await assertCopyNotOpened(initial, in: store)
        let retry = try await store.prepareIncomingFile(url: source)
        // 重试沿用上一次复制的结果，这一次没有新建文件，按「现有副本」报
        try await assertCopyNotOpened(retry, in: store, reused: true)
        XCTAssertEqual(try Data(contentsOf: renamed), try Data(contentsOf: source))
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "新同名稿，不能误开或误删")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.builtInRootURL.appending(path: "稿 2.md").path))
    }

    func testSuccessfulCopyDoesNotRemoveNewInboxDeliveryAtSamePath() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let inbox = env.documents.appending(path: "Inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let source = inbox.appending(path: "交付.md")
        try Data("第一份".utf8).write(to: source)
        let first = try await store.prepareIncomingFile(url: source)
        try Data("第二份".utf8).write(to: source, options: .atomic)

        let opened = try await store.completeIncomingFile(first)
        XCTAssertEqual(opened.path, "斟酌笔记/交付.md")
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "第二份")
        let second = try await store.receiveIncomingFile(url: source)
        XCTAssertEqual(second, "斟酌笔记/交付 2.md")
        XCTAssertEqual(store.readTextFromDisk(at: "斟酌笔记/交付.md"), "第一份")
        XCTAssertEqual(store.readTextFromDisk(at: second), "第二份")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    }

    private func assertCopyNotOpened(
        _ prepared: PreparedIncomingFile, in store: WorkspaceStore, named name: String = "稿.md", reused: Bool = false,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        do {
            _ = try await store.completeIncomingFile(prepared)
            XCTFail("不应打开未经确认的副本", file: file, line: line)
        } catch FileImportIssue.copiedButNotOpened(let copiedName) {
            XCTAssertFalse(reused, "复用现有副本时不应说成「已复制」", file: file, line: line)
            XCTAssertEqual(copiedName, name, file: file, line: line)
        } catch FileImportIssue.reusedButNotOpened(let reusedName) {
            XCTAssertTrue(reused, "新复制的副本不应说成「现有副本」", file: file, line: line)
            XCTAssertEqual(reusedName, name, file: file, line: line)
        }
    }

    private actor ImportDownloadGate {
        private var waiter: CheckedContinuation<Void, Never>?
        private var released = false
        var isPaused: Bool { waiter != nil }

        func pause() async {
            guard !released else { return }
            await withCheckedContinuation { waiter = $0 }
        }

        func resume() {
            released = true
            waiter?.resume()
            waiter = nil
        }
    }

    private func waitForImportCondition(_ condition: () async -> Bool) async throws -> Bool {
        for _ in 0..<200 {
            if await condition() { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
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
        let (root, defaults) = makeIsolatedStorage()
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        let iCloudDocuments = root.appending(path: "ICloudDocuments", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: iCloudDocuments, withIntermediateDirectories: true)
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

// MARK: - 复制和确认之间的变更

extension WorkspaceStoreStateTests {
    /// 复制了还没确认打开就被结束，App又更新过，数据容器换了地址：收件箱里还是同一份交付，不再复制一份。
    /// 同一个名字换成另一份交付，照常导入。
    func testUnconfirmedInboxCopyIsRememberedAfterTheContainerMoves() async throws {
        var env = try makeEnvironment()
        let store = makeStore(env)
        let source = env.documents.appending(path: "Inbox/交付.md")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("正文".utf8).write(to: source)
        guard case .copy(let pending) = try await store.prepareIncomingFile(url: source) else { return XCTFail("应当复制进来") }
        // 副本后来改过，内容和交付不一样了：再导入一次就会多出一份
        try Data("副本里接着写的字".utf8).write(to: pending.diskItem.url)

        let container = env.root.appending(path: "换过地址的容器", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let documents = container.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: env.documents, to: documents)
        env = Environment(root: env.root, documents: documents, iCloudDocuments: env.iCloudDocuments, defaults: env.defaults)
        let relaunched = makeStore(env)
        let delivery = try XCTUnwrap(relaunched.leftoverInboxCopies().first)
        do {
            let path = try await relaunched.receiveIncomingFile(url: delivery)
            XCTFail("同一份交付又复制了一份：\(path.address)")
        } catch FileImportIssue.copiedButNotOpened(let name) {
            XCTAssertEqual(name, "交付.md")
        }
        let copies = try FileManager.default.contentsOfDirectory(atPath: relaunched.builtInRootURL.path).filter { $0.hasPrefix("交付") }
        XCTAssertEqual(copies, ["交付.md"])

        try Data("另一份正文".utf8).write(to: delivery, options: .atomic)
        let another = try await relaunched.receiveIncomingFile(url: delivery)
        XCTAssertEqual(relaunched.readTextFromDisk(at: another), "另一份正文")
        XCTAssertFalse(FileManager.default.fileExists(atPath: delivery.path))
        XCTAssertNil(env.defaults.data(forKey: "mdmde_unconfirmedInboxCopies_v1"), "确认打开以后标记清掉")
    }

    /// 故意还原时间戳，保证同样大小的原地改写只能靠正文区分。
    func testInboxRewriteWithPreservedMetadataIsNeverConsumedAsTheFirstDelivery() async throws {
        for changeSource in [true, false] {
            let env = try makeEnvironment()
            let store = makeStore(env)
            let fm = FileManager.default
            let inbox = env.documents.appending(path: "Inbox", directoryHint: .isDirectory)
            try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
            let source = inbox.appending(path: "稿.md")
            let copy = store.builtInRootURL.appending(path: "稿.md")
            let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
            try Data("甲".utf8).write(to: source)
            try fm.setAttributes([.modificationDate: timestamp], ofItemAtPath: source.path)
            let prepared = try await store.prepareIncomingFile(url: source)
            let changed = changeSource ? source : copy
            let before = try XCTUnwrap(ImportDiskIdentity(at: changed))
            let writer = try FileHandle(forWritingTo: changed)
            try writer.write(contentsOf: Data("乙".utf8))
            try writer.close()
            try fm.setAttributes([.modificationDate: timestamp], ofItemAtPath: changed.path)
            XCTAssertEqual(ImportDiskIdentity(at: changed), before)
            if changeSource {
                _ = try await store.completeIncomingFile(prepared)
                XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "乙")
                // 再启动时不能被旧交付的去重记录挡住。
                let relaunched = makeStore(env)
                let second = try await relaunched.receiveIncomingFile(url: source)
                XCTAssertEqual(second, "斟酌笔记/稿 2.md")
                XCTAssertEqual(relaunched.readTextFromDisk(at: second), "乙")
                XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "甲")
                XCTAssertFalse(fm.fileExists(atPath: source.path))
            } else {
                try await assertCopyNotOpened(prepared, in: store)
                XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "甲")
                XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "乙")
            }
        }
    }

    func testPickerCanRetryAfterCopyMovedEvenIfOriginalAndDestinationAreUnchanged() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let original = try makeExternalFile(in: env, folder: "外面", name: "稿.md")
        let prepared = try await store.prepareIncomingFile(url: original)
        let moved = store.builtInRootURL.appending(path: "移过的稿.md")
        try FileManager.default.moveItem(at: store.builtInRootURL.appending(path: "稿.md"), to: moved)
        try await assertCopyNotOpened(prepared, in: store)
        let window = WindowModel(shared: SharedAppStore(store: store, defaults: env.defaults), isPrimaryWindow: false)
        window.requestImportDocument()
        window.pick([original])
        let done = try await waitForImportCondition { window.currentDocument != nil || window.pendingErrorAlert != nil }
        XCTAssertTrue(done)
        XCTAssertNil(window.pendingErrorAlert)
        XCTAssertEqual(window.currentDocument, "斟酌笔记/稿.md")
        XCTAssertEqual(store.readTextFromDisk(at: "斟酌笔记/稿.md"), "# 稿.md\n")
        XCTAssertEqual(try Data(contentsOf: moved), try Data(contentsOf: original))
    }

    func testCloudSourceChangeAfterLocalCopyDoesNotPublishStaleResult() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let hidden = env.iCloudDocuments.appending(path: ".测试", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        let source = hidden.appending(path: "稿.md")
        try Data("甲".utf8).write(to: source)
        let prepared = try await store.prepareIncomingFile(url: source)
        await store.updateICloudState(.disabledByUser)
        try await assertCopyNotOpened(prepared, in: store)
        XCTAssertEqual(store.readTextFromDisk(at: "斟酌笔记/稿.md"), "甲")
    }

    func testReviewInboxInPlaceRewriteSurvivesCleanup() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let inbox = env.documents.appending(path: "Inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let source = inbox.appending(path: "稿.md")
        try Data("第一份".utf8).write(to: source)
        let prepared = try await store.prepareIncomingFile(url: source)
        let writer = try FileHandle(forWritingTo: source)
        try writer.write(contentsOf: Data("第二份".utf8))
        try writer.close()
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "第二份")
        let opened = try await store.completeIncomingFile(prepared)
        XCTAssertEqual(opened.path, "斟酌笔记/稿.md")
        XCTAssertEqual(store.readTextFromDisk(at: "斟酌笔记/稿.md"), "第一份")
        XCTAssertEqual(try? String(contentsOf: source, encoding: .utf8), "第二份", "还没导入的正文不能被第一份的清理删掉")
    }

    func testReviewCloudSourceSwitchDuringLocalImport() async throws {
        let env = try makeEnvironment()
        let hidden = env.iCloudDocuments.appending(path: ".测试", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        let placeholder = hidden.appending(path: ".稿.md.icloud")
        let logical = hidden.appending(path: "稿.md")
        try Data().write(to: placeholder)
        let gate = ImportDownloadGate()
        let store = WorkspaceStore(
            defaults: env.defaults, documentsDirectoryURL: env.documents, iCloudDocumentsDirectoryURL: env.iCloudDocuments,
            downloadUbiquitousItem: { url, _ in
                await gate.pause()
                return url
            }
        )
        XCTAssertTrue(store.isOwnICloudContainerURL(placeholder))
        XCTAssertFalse(store.isFile("iCloud://.测试/稿.md"))
        let shared = SharedAppStore(store: store, defaults: env.defaults)
        shared.defaultCreateLocation = .local
        let window = WindowModel(shared: shared, isPrimaryWindow: false)
        window.openIncomingFile(placeholder)
        let paused = try await waitForImportCondition { await gate.isPaused }
        XCTAssertTrue(paused)
        await store.updateICloudState(.loading)
        try FileManager.default.removeItem(at: placeholder)
        try Data("乙账号的正文".utf8).write(to: logical)
        await store.updateICloudState(.available(documentsURL: env.iCloudDocuments))
        await gate.resume()
        let done = try await waitForImportCondition { window.currentDocument != nil || window.pendingErrorAlert != nil }
        XCTAssertTrue(done)
        XCTAssertEqual(window.pendingErrorAlert?.title, "无法导入文稿")
        if let opened = window.currentDocument {
            XCTFail("旧请求打开了 \(opened.address)，正文为 \(store.readTextFromDisk(at: opened) ?? "空")")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.builtInRootURL.appending(path: "稿.md").path))
    }

    func testReviewRetryNewDestinationAfterUnconfirmedCopy() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let original = try makeExternalFile(in: env, folder: "外面", name: "稿.md")
        let prepared = try await store.prepareIncomingFile(url: original, defaultLocation: .iCloud)
        await store.updateICloudState(.disabledByUser)
        try await assertCopyNotOpened(prepared, in: store)
        try FileManager.default.removeItem(at: env.iCloudDocuments.appending(path: "稿.md"))
        let writer = try FileHandle(forWritingTo: original)
        try writer.truncate(atOffset: 0)
        try writer.write(contentsOf: Data("修改后的原稿".utf8))
        try writer.close()
        let second = try await store.receiveIncomingFile(url: original, defaultLocation: .local)
        XCTAssertEqual(second, "斟酌笔记/稿.md")
        XCTAssertEqual(store.readTextFromDisk(at: second), "修改后的原稿")
    }

    func testReviewInboxCopyChangedInPlaceBeforeOpening() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)
        let inbox = env.documents.appending(path: "Inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let source = inbox.appending(path: "稿.md")
        try Data("原始稿".utf8).write(to: source)
        let prepared = try await store.prepareIncomingFile(url: source)
        let target = store.builtInRootURL.appending(path: "稿.md")
        let writer = try FileHandle(forWritingTo: target)
        try writer.write(contentsOf: Data("其他稿".utf8))
        try writer.close()
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "其他稿")
        try await assertCopyNotOpened(prepared, in: store)
        XCTAssertEqual(try? String(contentsOf: source, encoding: .utf8), "原始稿", "不能删除仅存的原始稿")
    }
}
