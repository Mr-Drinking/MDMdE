// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import XCTest
@testable import MDMdE

@MainActor
final class WorkspaceStoreTests: XCTestCase {
    func testReplacementStopsIfTrashFailsForCopyAndMove() async throws {
        let (root, source, target) = try makeConflict()
        let store = WorkspaceStore(trashItem: { _ in
            XCTAssertFalse(Thread.isMainThread)
            throw CocoaError(.featureUnsupported)
        })
        let path = root.lastPathComponent + "/同名.md"
        let dest = root.lastPathComponent + "/目标"
        for copy in [true, false] {
            do {
                if copy {
                    _ = try await store.copy(paths: [path], toFolder: dest, conflictPolicy: .replace)
                } else {
                    _ = try await store.move(paths: [path], toFolder: dest, conflictPolicy: .replace)
                }
                XCTFail("无法移到最近删除时必须停止替换")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("已停止替换"))
            }
            XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "旧稿")
            XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "新稿")
        }
        let result = try await store.copy(paths: [path], toFolder: dest, conflictPolicy: .keepBoth)
        XCTAssertTrue(result.replacedPaths.isEmpty)
        XCTAssertEqual(result.mapping[path], dest + "/同名 2.md")
    }

    func testSuccessfulMoveKeepsTrashedOriginalAndUpdatesPaths() async throws {
        let (root, source, target) = try makeConflict()
        let trashed = root.appending(path: "原件.md")
        let store = WorkspaceStore(trashItem: { url in
            try FileManager.default.moveItem(at: url, to: trashed)
        })
        let pool = DocumentSessionPool()
        let dest = root.lastPathComponent + "/目标"
        let path = root.lastPathComponent + "/同名.md"
        let existing = dest + "/同名.md"
        let result = try await pool.withClosedDocuments(at: [path, existing]) {
            XCTAssertTrue(pool.isBusy(existing))
            return try await store.move(paths: [path], toFolder: dest, conflictPolicy: .replace)
        }
        XCTAssertFalse(pool.isBusy(existing))
        XCTAssertEqual(result.replacedPaths, [existing])
        XCTAssertEqual(result.mapping[path], existing)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "新稿")
        XCTAssertEqual(try String(contentsOf: trashed, encoding: .utf8), "旧稿")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(store.isFile(path))
    }

    func testFailedTransferKeepsTrashedOriginalAndRefreshesIndex() async throws {
        let (root, source, _) = try makeConflict()
        let trashed = root.appending(path: "原件.md")
        let store = WorkspaceStore(trashItem: { url in
            try FileManager.default.moveItem(at: url, to: trashed)
            // 原件已移走之后，来源被其他进程改名。
            try FileManager.default.moveItem(at: source, to: root.appending(path: "改名.md"))
        })
        let dest = root.lastPathComponent + "/目标"
        do {
            _ = try await store.copy(paths: [root.lastPathComponent + "/同名.md"], toFolder: dest, conflictPolicy: .replace)
            XCTFail("来源已经不在原处，拷贝应该失败")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("已移到“最近删除”"))
        }
        XCTAssertEqual(try String(contentsOf: trashed, encoding: .utf8), "旧稿")
        XCTAssertFalse(store.isFile(dest + "/同名.md"))
    }

    func testFailedReplacementReturnsItemsAlreadyMoved() async throws {
        let (root, _, target) = try makeConflict()
        let first = root.appending(path: "甲.md")
        try Data("甲".utf8).write(to: first)
        let store = WorkspaceStore(trashItem: { _ in throw CocoaError(.featureUnsupported) })
        let dest = root.lastPathComponent + "/目标"
        let firstPath = root.lastPathComponent + "/甲.md"
        let conflictPath = root.lastPathComponent + "/同名.md"
        do {
            _ = try await store.move(paths: [firstPath, conflictPath], toFolder: dest, conflictPolicy: .replace)
            XCTFail("第二项移不进最近删除，整批应该报错")
        } catch let error as PartialFileOperationError<MoveResult> {
            // 第一项已经移过去，界面要靠这份结果改标签页路径
            XCTAssertEqual(error.completed.mapping, [firstPath: dest + "/甲.md"])
            XCTAssertTrue(error.completed.replacedPaths.isEmpty)
            XCTAssertTrue(error.localizedDescription.contains("已停止替换"))
        }
        XCTAssertTrue(store.isFile(dest + "/甲.md"))
        XCTAssertFalse(store.isFile(firstPath))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "旧稿")
    }

    func testFileOperationOnBusyPathReportsInsteadOfDoingNothing() async throws {
        let pool = DocumentSessionPool()
        let folder = "工作区/文件夹"
        try await pool.withClosedDocuments(at: [folder]) {
            for path in [folder + "/甲.md", "工作区"] {
                do {
                    try await pool.withClosedDocuments(at: [path]) { XCTFail("正在处理的路径不能再开始另一项操作") }
                    XCTFail("应该报「正在进行另一项文件操作」")
                } catch let error as FileOperationBlocked {
                    XCTAssertTrue(error.localizedDescription.contains("正在进行另一项文件操作"))
                }
            }
        }
        XCTAssertFalse(pool.isBusy(folder))
    }

    func testDeletingFolderRequiresSecondConfirmationWhenTrashIsUnavailable() async throws {
        let root = URL.documentsDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let target = root.appending(path: "原稿.md")
        try Data("原稿".utf8).write(to: target)
        let store = WorkspaceStore(trashItem: { _ in throw CocoaError(.featureUnsupported) })
        let paths = [root.lastPathComponent]
        let pending = try await store.trashOrDelete(paths: paths)
        XCTAssertTrue(pending.deletedPaths.isEmpty)
        XCTAssertEqual(pending.needsPermanentConfirmation, paths)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "原稿")
        let confirmed = try await store.trashOrDelete(paths: pending.needsPermanentConfirmation, permanently: true)
        XCTAssertEqual(confirmed.deletedPaths, paths)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertNil(store.url(for: paths[0]))
    }

    func testCreateDocumentAndFolderInAppDocumentsRoot() async throws {
        let store = WorkspaceStore()
        let stamp = UUID().uuidString.prefix(8)
        let folderName = "根目录文件夹\(stamp)"
        let fileStem = "根目录文稿\(stamp)"
        let expectedFileURL = store.documentsDirectoryURL.appending(path: "\(fileStem).md")
        let expectedFolderURL = store.documentsDirectoryURL.appending(path: folderName, directoryHint: .isDirectory)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: expectedFileURL)
            try? FileManager.default.removeItem(at: expectedFolderURL)
        }

        let createdFolder = try await store.createFolder(at: .appDocumentsRoot, named: folderName)
        XCTAssertEqual(createdFolder, folderName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedFolderURL.path))
        XCTAssertEqual(store.workspace(named: folderName)?.origin, .appDocumentsFolder)

        let createdDoc = try await store.createDocument(at: .appDocumentsRoot, named: fileStem)
        XCTAssertEqual(createdDoc, "\(fileStem).md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedFileURL.path))
        XCTAssertTrue(store.isFile(createdDoc))
        XCTAssertTrue(store.isRootLooseFile(createdDoc))
        XCTAssertTrue(store.rootLooseFiles(in: .workspace).contains(createdDoc))

        for invalid in ["Inbox", WorkspaceStore.standaloneFolderName, ".hidden", "a/b"] {
            do {
                _ = try await store.createFolder(at: .appDocumentsRoot, named: invalid)
                XCTFail("根目录不允许创建「\(invalid)」")
            } catch {
                // 预期拒绝非法或保留目录名
            }
        }
    }

    /// 每次用全新的文稿目录和书签，测试不移动或改写模拟器里用户的文稿。
    private func makeWindow(
        trashItem: @escaping @Sendable (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    ) throws -> WindowModel {
        let suite = "mdmde.fileTree.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = WorkspaceStore(
            defaults: defaults,
            documentsDirectoryURL: root.appending(path: "Documents", directoryHint: .isDirectory),
            trashItem: trashItem
        )
        return WindowModel(shared: SharedAppStore(store: store), isPrimaryWindow: false)
    }

    private func open(_ path: String, in model: WindowModel) async throws -> DocumentSession {
        let session = try XCTUnwrap(model.documentSession(for: path))
        for _ in 0..<150 where !session.isLoaded { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(session.isLoaded)
        return session
    }

    func testRootCreationAndRenameCoexistCleanlyWithDeviceScopedExternalWorkspace() async throws {
        let model = try makeWindow()
        let store = model.store
        let root = store.documentsDirectoryURL
        try FileManager.default.removeItem(at: root.appending(path: WorkspaceStore.defaultWorkspaceName))
        let external = root.deletingLastPathComponent().appending(path: "项目", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let original = external.appending(path: "笔记.md")
        try Data("外部原件\n".utf8).write(to: original)
        let mounted = try await store.mountExternalFolder(url: external)
        XCTAssertEqual(mounted.name, WorkspacePath.deviceLogicalRoot(forFolderName: "项目"))
        let path = mounted.name + "/笔记.md"
        let session = try await open(path, in: model)

        model.requestCreateFromFileTreeToolbar(.folder)
        let destination = try XCTUnwrap(model.createItemRequest?.destination)
        XCTAssertEqual(destination, .appDocumentsRoot)

        // 本机根目录新建同名「项目」使用独立作用域，既不覆盖也不顶掉外部挂载的 Device:项目
        let localSameName = try await store.createFolder(at: destination, named: "项目")
        XCTAssertEqual(localSameName, "项目")
        XCTAssertEqual(store.workspace(named: mounted.name)?.id, mounted.id)
        XCTAssertTrue(model.documentSession(for: path) === session)

        let local = try await store.createDocument(in: localSameName, named: "笔记")
        let newSession = try await open(local, in: model)
        newSession.applyExternalBatchReplacement("本地新稿")
        _ = await newSession.closeDocument()
        XCTAssertEqual(store.readTextFromDisk(at: local), "本地新稿\n")
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "外部原件\n")
        _ = await session.closeDocument()
    }

    func testToolbarUsesRestoredBuiltInFolderEvenBeforeRescan() async throws {
        let model = try makeWindow()
        let store = model.store
        let name = WorkspaceStore.defaultWorkspaceName
        let local = store.documentsDirectoryURL.appending(path: name, directoryHint: .isDirectory)
        let external = store.documentsDirectoryURL.deletingLastPathComponent().appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: local, to: external)
        let mounted = try await store.mountExternalFolder(url: external)
        XCTAssertEqual(mounted.name, WorkspacePath.deviceLogicalRoot(forFolderName: name))
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        model.requestCreateFromFileTreeToolbar(.file)
        let destination = try XCTUnwrap(model.createItemRequest?.destination)
        let path = try await store.createDocument(at: destination, named: "新稿")
        XCTAssertTrue(store.isFile(path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.appending(path: "新稿.md").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: external.appending(path: "新稿.md").path))
    }

    func testReservedAndHiddenNamesAtEveryCreationDestination() async throws {
        let store = try makeWindow().store
        let file = try await store.createDocument(at: .appDocumentsRoot, named: "散文件")
        XCTAssertEqual(file, "散文件.md")
        XCTAssertTrue(store.isRootLooseFile(file))
        let created = try await store.createFolder(at: .appDocumentsRoot, named: "根文件夹")
        XCTAssertEqual(created, "根文件夹")
        for destination: CreateItemDestination in [.appDocumentsRoot, .folder(created), .builtIn(WorkspaceStore.defaultWorkspaceName)] {
            for name in [".草稿", "a:b", "a/b"] {
                do {
                    _ = try await store.createDocument(at: destination, named: name)
                    XCTFail("不应创建文稿：\(name)")
                } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteInvalidFileName) }
                do {
                    _ = try await store.createFolder(at: destination, named: name)
                    XCTFail("不应创建文件夹：\(name)")
                } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteInvalidFileName) }
            }
        }
        for name in ["inbox", "INBOX", "外部文稿"] {
            do {
                _ = try await store.createFolder(at: .appDocumentsRoot, named: name)
                XCTFail("不能以保留名创建根文件夹：\(name)")
            } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteInvalidFileName) }
        }
        let legacy = store.documentsDirectoryURL.appending(path: "inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let original = legacy.appending(path: "原稿.md")
        try Data("原稿".utf8).write(to: original)
        let suite = "mdmde.inbox.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        _ = WorkspaceStore(defaults: defaults, documentsDirectoryURL: store.documentsDirectoryURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    }

    /// 修复重构计划 1D：名字里带零宽连接符（U+200D）的组合表情可以新建、改名，磁盘上的名字一个标量都不少；
    /// Cc 类控制符照旧不行。
    func testCreateAndRenameKeepZeroWidthJoinerInNames() async throws {
        let store = try makeWindow().store
        let technologist = "\u{1F468}\u{200D}\u{1F4BB}"            // 👨‍💻
        let flag = "\u{1F3F3}\u{FE0F}\u{200D}\u{1F308}"          // 🏳️‍🌈
        let persian = "می\u{200C}خواهم"                               // 带 U+200C 的波斯文

        let folder = try await store.createFolder(at: .appDocumentsRoot, named: "\(technologist)项目")
        XCTAssertEqual(Array(folder.unicodeScalars), Array("\(technologist)项目".unicodeScalars))
        let document = try await store.createDocument(in: folder, named: "\(technologist)周报")
        XCTAssertEqual(Array(document.unicodeScalars), Array("\(folder)/\(technologist)周报.md".unicodeScalars))
        XCTAssertTrue(store.isFile(document))

        let renamed = try await store.rename(path: document, to: "\(flag).md")
        XCTAssertEqual(Array(renamed.unicodeScalars), Array("\(folder)/\(flag).md".unicodeScalars))
        let subfolder = try await store.createFolder(in: folder, named: persian)
        XCTAssertTrue(store.isFolder(subfolder))

        let folderURL = store.documentsDirectoryURL.appending(path: folder, directoryHint: .isDirectory)
        let onDisk = try FileManager.default.contentsOfDirectory(atPath: folderURL.path)
        XCTAssertEqual(
            Set(onDisk.map { Array($0.unicodeScalars) }),
            [Array("\(flag).md".unicodeScalars), Array(persian.unicodeScalars)]
        )

        do {
            _ = try await store.rename(path: renamed, to: "a\u{0007}b.md")
            XCTFail("控制符不该出现在文件名里")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteInvalidFileName) }
    }

    func testFolderTransferStopsOnConflictAndReleasesShareState() async throws {
        let model = try makeWindow()
        let store = model.store
        let folder = try await store.createFolder(at: .appDocumentsRoot, named: "文件夹")
        let path = try await store.createDocument(in: folder, named: "笔记")
        let url = try XCTUnwrap(store.url(for: path))
        let session = try await open(path, in: model)
        session.applyExternalBatchReplacement("编辑器版本")
        try Data("磁盘版本\n".utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: url.path)
        model.shareFileTreeItem(folder)
        model.shareFileTreeItem("不存在的路径")
        XCTAssertTrue(model.isPresentingShareSheet)
        XCTAssertNil(model.pendingErrorAlert)
        for _ in 0..<150 where model.isPresentingShareSheet { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.isPresentingShareSheet)
        XCTAssertTrue(session.hasExternalConflict)
        XCTAssertTrue(model.pendingErrorAlert?.message.contains("笔记.md") == true)
        XCTAssertEqual(session.currentText, "编辑器版本")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "磁盘版本\n")
        await session.resolveConflictByReloadingDisk()
        _ = await session.closeDocument()
    }

    func testFolderTransferFlushesDescendantsButNotSimilarlyNamedSiblings() async throws {
        let model = try makeWindow()
        let store = model.store
        let root = try await store.createFolder(at: .appDocumentsRoot, named: "项目")
        let other = try await store.createFolder(at: .appDocumentsRoot, named: "项目二")
        let nested = try await store.createFolder(in: root, named: "子目录")
        let path = try await store.createDocument(in: nested, named: "笔记")
        let sibling = try await store.createDocument(in: other, named: "笔记")
        let first = try await open(path, in: model)
        let second = try await open(sibling, in: model)
        first.applyExternalBatchReplacement("应保存")
        second.applyExternalBatchReplacement("无关改动")
        let url = try XCTUnwrap(store.transferURL(for: root))
        try await model.prepareForTransfer(root, expectedURL: url)
        XCTAssertEqual(store.readTextFromDisk(at: path), "应保存\n")
        let siblingURL = try XCTUnwrap(store.url(for: sibling))
        XCTAssertEqual(try String(contentsOf: siblingURL, encoding: .utf8), "# 笔记\n\n")
        let target = try await store.createFolder(at: .appDocumentsRoot, named: "拷贝位置")
        let result = try await store.copy(paths: [root], toFolder: target, conflictPolicy: .ask)
        XCTAssertEqual(result.mapping[root], "\(target)/\(root)")
        XCTAssertEqual(store.readTextFromDisk(at: "\(target)/\(path)"), "应保存\n")
        _ = await first.closeDocument()
        _ = await second.closeDocument()
    }

    func testTransferWaitsForEditsMadeDuringEarlierSave() async throws {
        let model = try makeWindow()
        let path = try await model.store.createDocument(in: WorkspaceStore.defaultWorkspaceName, named: "保存")
        let url = try XCTUnwrap(model.store.url(for: path))
        let session = try await open(path, in: model)
        session.applyExternalBatchReplacement("第一版")
        let provider = try XCTUnwrap(session.document.textProvider)
        var transfer: Task<Void, Error>?
        session.document.textProvider = {
            let snapshot = provider()
            if transfer == nil {
                transfer = Task { @MainActor in
                    session.applyExternalBatchReplacement("第二版")
                    try await model.prepareForTransfer(path, expectedURL: url)
                }
            }
            return snapshot
        }
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        let task = try XCTUnwrap(transfer)
        try await task.value
        session.document.textProvider = provider
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "第二版\n")
        _ = await session.closeDocument()
    }

    func testCombinedExternalDocumentsGroupCannotTransferOnlyItsCopies() async throws {
        let model = try makeWindow()
        let store = model.store
        let root = WorkspaceStore.standaloneWorkspaceName
        let folder = store.externalDocumentsFolderURL
        let original = store.documentsDirectoryURL.deletingLastPathComponent().appending(path: "原件.md")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("副本".utf8).write(to: folder.appending(path: "副本.md"))
        try Data("原件".utf8).write(to: original)
        let path = try await store.registerExternalSingleFile(url: original)
        XCTAssertNil(store.transferURL(for: root))
        XCTAssertNotNil(store.transferURL(for: path))
        XCTAssertNotNil(store.transferURL(for: root + "/副本.md"))
        let session = try await open(path, in: model)
        session.applyExternalBatchReplacement("改动")
        model.shareFileTreeItem(root)
        XCTAssertFalse(model.isPresentingShareSheet)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "原件")
        _ = await session.closeDocument()
    }

    func testShareDismissalIsIdempotentAndHandlesLostPresenter() {
        var calls = 0
        var completion: ShareSheetPresenter.Completion? = .init { calls += 1 }
        completion?.finish()
        completion?.finish()
        completion = nil
        XCTAssertEqual(calls, 1)
        var dropped: ShareSheetPresenter.Completion? = .init { calls += 1 }
        XCTAssertNotNil(dropped)
        dropped = nil
        XCTAssertEqual(calls, 2)
        ShareSheetPresenter.present(url: .temporaryDirectory, from: UIViewController(), sourceView: nil) { calls += 1 }
        XCTAssertEqual(calls, 3)
    }

    func testCaseOnlyRenameAndCaseInsensitiveCreateCollision() async throws {
        let store = try makeWindow().store
        let root = try await store.createFolder(at: .appDocumentsRoot, named: "notes")
        let rootRecord = try XCTUnwrap(store.workspace(named: root))
        let customSetting = AssetFolderSetting(placement: .topmost, folderName: "img")
        store.setAssetFolderSetting(customSetting, for: rootRecord)

        let sub = try await store.createFolder(in: root, named: "sub")
        let doc = try await store.createDocument(in: sub, named: "readme")
        XCTAssertEqual(doc, "notes/sub/readme.md")

        // 同目录不能新建仅大小写不同的文件或文件夹
        do {
            _ = try await store.createDocument(in: sub, named: "README")
            XCTFail("不应允许新建仅大小写不同的文稿")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteFileExists)
        }
        do {
            _ = try await store.createFolder(in: root, named: "SUB")
            XCTFail("不应允许新建仅大小写不同的文件夹")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteFileExists)
        }

        // 允许纯改大小写：文件、子目录、根目录文件夹
        let renamedDoc = try await store.rename(path: doc, to: "README.md")
        XCTAssertEqual(renamedDoc, "notes/sub/README.md")
        XCTAssertTrue(store.isFile("notes/sub/README.md"))
        XCTAssertFalse(store.isFile("notes/sub/readme.md"))
        let subURL = try XCTUnwrap(store.url(for: sub))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: subURL.path), ["README.md"])

        let renamedSub = try await store.rename(path: sub, to: "Sub")
        XCTAssertEqual(renamedSub, "notes/Sub")
        XCTAssertTrue(store.isFile("notes/Sub/README.md"))

        let renamedRoot = try await store.rename(path: root, to: "Notes")
        XCTAssertEqual(renamedRoot, "Notes")
        XCTAssertEqual(store.workspace(named: "Notes")?.id, rootRecord.id)
        XCTAssertEqual(store.assetFolderSetting(forDocument: "Notes/Sub/README.md"), customSetting)

        // 把别的文稿改名成仅大小写不同的已存在名称：拦截
        let other = try await store.createDocument(in: "Notes/Sub", named: "other")
        do {
            _ = try await store.rename(path: other, to: "readme.md")
            XCTFail("不能把别的文稿改名成与 README.md 仅大小写不同的名字")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteFileExists)
        }
    }

    func testMoveAndCopyCaseInsensitiveConflictClosesAndReplacesActualDiskPath() async throws {
        let trashDir = URL.temporaryDirectory.appending(path: "mdmde.trash.\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: trashDir) }
        let trashedURL = trashDir.appending(path: "trashed.md")

        let model = try makeWindow(trashItem: { url in
            if FileManager.default.fileExists(atPath: trashedURL.path) {
                try FileManager.default.removeItem(at: trashedURL)
            }
            try FileManager.default.moveItem(at: url, to: trashedURL)
        })
        let store = model.store
        let work = try await store.createFolder(at: .appDocumentsRoot, named: "work")
        let folderA = try await store.createFolder(in: work, named: "A")
        let folderB = try await store.createFolder(in: work, named: "B")
        let sourcePath = try await store.createDocument(in: folderA, named: "readme")
        let existingPath = try await store.createDocument(in: folderB, named: "README")
        try Data("新稿\n".utf8).write(to: try XCTUnwrap(store.url(for: sourcePath)))
        try Data("旧稿\n".utf8).write(to: try XCTUnwrap(store.url(for: existingPath)))

        // 询问冲突时应报磁盘真实名字 B/README.md
        let asked = try await store.move(paths: [sourcePath], toFolder: folderB, conflictPolicy: .ask)
        XCTAssertEqual(asked.conflicts.count, 1)
        XCTAssertEqual(asked.conflicts.first?.existingPath, existingPath)

        // 保留两者时按不区分大小写自动加序号
        let kept = try await store.copy(paths: [sourcePath], toFolder: folderB, conflictPolicy: .keepBoth)
        XCTAssertEqual(kept.mapping[sourcePath], "\(folderB)/readme 2.md")
        XCTAssertTrue(store.isFile("\(folderB)/readme 2.md"))

        // 替换前先打开 B/README.md：替换时必须关闭其会话并清理旧标签页
        model.openFile(existingPath)
        _ = try await open(existingPath, in: model)
        XCTAssertTrue(model.tabs.contains { $0.documentPath == existingPath })

        model.move(paths: [sourcePath], toFolder: folderB, policy: .replace)
        for _ in 0..<150 where store.isFile(sourcePath) { try await Task.sleep(for: .milliseconds(20)) }

        XCTAssertNil(model.pendingErrorAlert)
        XCTAssertNil(model.sessions.existingSession(for: existingPath))
        XCTAssertFalse(model.tabs.contains { $0.documentPath == existingPath })
        XCTAssertTrue(store.isFile("\(folderB)/readme.md"))
        XCTAssertFalse(store.isFile(existingPath))
        XCTAssertEqual(store.readTextFromDisk(at: "\(folderB)/readme.md"), "新稿\n")
        XCTAssertEqual(try String(contentsOf: trashedURL, encoding: .utf8), "旧稿\n")
    }

    func testMarkdownLinkCaseMismatchAndCreateCanonicalizesExistingFolders() async throws {
        let model = try makeWindow()
        let store = model.store
        let work = try await store.createFolder(at: .appDocumentsRoot, named: "work")
        let docs = try await store.createFolder(in: work, named: "Docs")
        let readme = try await store.createDocument(in: docs, named: "README")
        let index = try await store.createDocument(in: work, named: "Index")

        model.openMarkdownLink("docs/readme.md", fromDocument: index)
        XCTAssertEqual(model.pendingMissingLocalLink?.caseMismatchPath, readme)
        XCTAssertNil(model.pendingMissingLocalLink?.suggestedPath)

        let created = try await store.createDocumentAtFullLogicalPath("work/docs/new.md")
        XCTAssertEqual(created, "work/Docs/new.md")
        XCTAssertTrue(store.isFile("work/Docs/new.md"))

        let existing = try await store.createDocumentAtFullLogicalPath("work/docs/readme.md")
        XCTAssertEqual(existing, readme)
    }

    func testPreviewAssetHandlerRequiresExactDiskCase() throws {
        let root = URL.temporaryDirectory.appending(path: "mdmde.preview.\(UUID().uuidString)", directoryHint: .isDirectory)
        let assets = root.appending(path: "Assets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let photo = assets.appending(path: "Photo.PNG")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: photo)

        let handler = WorkspaceAssetSchemeHandler()
        handler.workspaceRootURL = root

        let exact = handler.resolveAsset(try XCTUnwrap(URL(string: "mdmde-asset://ws/Assets/Photo.PNG")))
        XCTAssertNotNil(exact)
        XCTAssertTrue(exact.map { WorkspaceStore.sameFile($0, photo) } == true)

        XCTAssertNil(handler.resolveAsset(try XCTUnwrap(URL(string: "mdmde-asset://ws/assets/photo.png"))))
        XCTAssertNil(handler.resolveAsset(try XCTUnwrap(URL(string: "mdmde-asset://ws/Assets/photo.png"))))
        XCTAssertNil(handler.resolveAsset(try XCTUnwrap(URL(string: "mdmde-asset://ws/assets/Photo.PNG"))))
        XCTAssertEqual(handler.baseURL(for: assets), "mdmde-asset://ws/Assets/")
    }

    func testIntraBatchReplaceCollisionIsRejectedBeforeTouchingDisk() async throws {
        let store = try makeWindow().store
        let work = try await store.createFolder(at: .appDocumentsRoot, named: "batch")
        let dirA = try await store.createFolder(in: work, named: "A")
        let dirB = try await store.createFolder(in: work, named: "B")
        let dest = try await store.createFolder(in: work, named: "Dest")
        let docA = try await store.createDocument(in: dirA, named: "readme")
        let docB = try await store.createDocument(in: dirB, named: "README")

        do {
            _ = try await store.move(paths: [docA, docB], toFolder: dest, conflictPolicy: .replace)
            XCTFail("同批次仅大小写不同的文件在 replace 模式下必须被提前拦截")
        } catch is IntraBatchCollisionError { }

        XCTAssertTrue(store.isFile(docA))
        XCTAssertTrue(store.isFile(docB))
    }

    func testReceiveIncomingFileInsideLocalDocumentsDoesNotStealToExternalDocs() async throws {
        let store = try makeWindow().store
        let notesDir = store.documentsDirectoryURL.appending(path: WorkspaceStore.defaultWorkspaceName, directoryHint: .isDirectory)
        // 直接在磁盘新建（不先调用 rescan），模拟外部写入后立即传入 openURL
        let freshFile = notesDir.appending(path: "未扫描新稿.md")
        try Data("# 本地新稿\n".utf8).write(to: freshFile)

        let path = try await store.receiveIncomingFile(url: freshFile)
        XCTAssertEqual(path, "\(WorkspaceStore.defaultWorkspaceName)/未扫描新稿.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshFile.path), "原文件必须留在本地工作区，不得被挪进外部文稿")
        XCTAssertFalse(store.isInExternalDocuments(path))
    }

    func testMountExternalFolderHandlesNestedLocalDocumentsAndEmptyICloudContainer() async throws {
        let suite = "mdmde.mount.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let localDocs = root.appending(path: "LocalDocs", directoryHint: .isDirectory)
        let iCloudDocs = root.appending(path: "EmptyICloudDocs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: localDocs.appending(path: "我的项目/深层目录", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: iCloudDocs, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: localDocs, iCloudDocumentsDirectoryURL: iCloudDocs)
        // 挂载 Documents 内部嵌套子目录应直接归位所属本地工作区，而不是重复生成外部书签
        let mounted = try await store.mountExternalFolder(url: localDocs.appending(path: "我的项目/深层目录", directoryHint: .isDirectory))
        XCTAssertEqual(mounted.name, "我的项目")
        XCTAssertFalse(mounted.isExternalBookmark)

        // 挂载空的自有 iCloud/Documents 根目录应抛出明确内置提示，不得挂载成外部书签
        do {
            _ = try await store.mountExternalFolder(url: iCloudDocs)
            XCTFail("空的 iCloud 容器根目录不应挂载为外部书签")
        } catch let error as BuiltInWorkspaceAlreadyManagedError {
            XCTAssertEqual(error, .iCloudDocumentsRoot)
        }
    }

    func testPreviewAnchorLinkDoesNotTriggerMissingDocumentAlert() async throws {
        let model = try makeWindow()
        let store = model.store
        let work = try await store.createFolder(at: .appDocumentsRoot, named: "docs")
        let sub = try await store.createFolder(in: work, named: "Sub")
        let doc = try await store.createDocument(in: sub, named: "Guide")

        model.openMarkdownLink("mdmde-asset://ws/Sub/#section-1", fromDocument: doc)
        XCTAssertNil(model.pendingMissingLocalLink, "预览页内 #锚点 被 WebKit 按 <base> 解析后不应误报找不到文稿")
        model.openMarkdownLink("mdmde-asset://ws/#top", fromDocument: doc)
        XCTAssertNil(model.pendingMissingLocalLink)
    }

    func testReceiveIncomingUnindexedDotfileInsideDocumentsDoesNotMoveOriginal() async throws {
        let store = try makeWindow().store
        let repoDir = store.documentsDirectoryURL.appending(path: "MyRepo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let gitignore = repoDir.appending(path: ".gitignore")
        try Data("*.xcuserstate\n".utf8).write(to: gitignore)

        let path = try await store.receiveIncomingFile(url: gitignore)
        XCTAssertTrue(FileManager.default.fileExists(atPath: gitignore.path), "Documents 内未被索引的隐藏文件绝不能被挪进外部文稿")
        XCTAssertTrue(store.isStandaloneFile(at: path))
    }

    /// 修复重构计划 2B：系统交来的文件只有 `Documents/Inbox` 和临时目录里的拷贝才挪进「外部文稿」。
    /// 沙盒里别的目录（`Library/Caches` 等）里的文件按原地打开登记，原件留在原处。
    func testReceiveIncomingCacheFileIsNotMoved() async throws {
        let store = try makeWindow().store
        let fm = FileManager.default
        let cacheFolder = URL.cachesDirectory.appending(path: "mdmde.incoming.\(UUID().uuidString)", directoryHint: .isDirectory)
        let handOverFolder = URL.temporaryDirectory.appending(path: "mdmde.handover.\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        try fm.createDirectory(at: handOverFolder, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: cacheFolder)
            try? FileManager.default.removeItem(at: handOverFolder)
        }

        let cached = cacheFolder.appending(path: "缓存里的稿.md")
        try Data("# 缓存\n".utf8).write(to: cached)
        let cachedPath = try await store.receiveIncomingFile(url: cached)
        XCTAssertTrue(fm.fileExists(atPath: cached.path), "Library/Caches 里的文件不是系统转交的拷贝，不能挪走")
        XCTAssertTrue(store.isStandaloneFile(at: cachedPath), "按原地打开的外部文稿登记")
        XCTAssertTrue(store.isInExternalDocuments(cachedPath))

        // 临时目录里系统转交的拷贝（「用斟酌打开」）照旧挪进「外部文稿」
        let handedOver = handOverFolder.appending(path: "交来的稿.md")
        try Data("# 交来\n".utf8).write(to: handedOver)
        let handedPath = try await store.receiveIncomingFile(url: handedOver)
        XCTAssertFalse(fm.fileExists(atPath: handedOver.path), "临时目录里的拷贝要挪进「外部文稿」")
        XCTAssertFalse(store.isStandaloneFile(at: handedPath))
        XCTAssertTrue(store.isFile(handedPath))
        XCTAssertEqual(handedPath, "\(WorkspaceStore.standaloneWorkspaceName)/交来的稿.md")

        // Documents/Inbox 里的同样挪走
        let inbox = store.documentsDirectoryURL.appending(path: "Inbox", directoryHint: .isDirectory)
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let inboxCopy = inbox.appending(path: "收件箱的稿.md")
        try Data("# 收件箱\n".utf8).write(to: inboxCopy)
        let inboxPath = try await store.receiveIncomingFile(url: inboxCopy)
        XCTAssertFalse(fm.fileExists(atPath: inboxCopy.path))
        XCTAssertEqual(inboxPath, "\(WorkspaceStore.standaloneWorkspaceName)/收件箱的稿.md")
    }

    func testStandaloneFileRenameIsRejectedAndReservedRootFileNamesAreBlocked() async throws {
        let store = try makeWindow().store
        let externalDir = URL.temporaryDirectory.appending(path: "mdmde.standalone.\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: externalDir) }
        let extFile = externalDir.appending(path: "note.md")
        try Data("# 外部原件\n".utf8).write(to: extFile)

        let standalonePath = try await store.registerExternalSingleFile(url: extFile)
        XCTAssertTrue(store.isStandaloneFile(at: standalonePath))
        do {
            _ = try await store.rename(path: standalonePath, to: "renamed.md")
            XCTFail("原地打开的外部单文件不允许在 App 内重命名")
        } catch let err as CocoaError {
            XCTAssertEqual(err.code, .fileWriteNoPermission)
        }

        // 根目录散文稿不得创建或改名为保留目录名（Inbox / 外部文稿）
        for reserved in ["Inbox", "inbox", "外部文稿"] {
            do {
                _ = try await store.createDocumentAtFullLogicalPath(reserved)
                XCTFail("根目录散文稿不应允许保留名 \(reserved)")
            } catch let err as CocoaError {
                XCTAssertEqual(err.code, .fileWriteInvalidFileName)
            }
        }
        let loose = try await store.createDocument(at: .appDocumentsRoot, named: "散稿.md")
        for reserved in ["Inbox", "外部文稿"] {
            do {
                _ = try await store.rename(path: loose, to: reserved)
                XCTFail("根目录散文稿不应允许改名为保留名 \(reserved)")
            } catch let err as CocoaError {
                XCTAssertEqual(err.code, .fileWriteInvalidFileName)
            }
        }
    }

    func testUnmountingDuplicateExternalWorkspaceReportsShiftedWorkspaceName() async throws {
        let store = try makeWindow().store
        let base = URL.temporaryDirectory.appending(path: "mdmde.dupext.\(UUID().uuidString)", directoryHint: .isDirectory)
        let dir1 = base.appending(path: "A/Notes", directoryHint: .isDirectory)
        let dir2 = base.appending(path: "B/Notes", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        try Data("# 1\n".utf8).write(to: dir1.appending(path: "a.md"))
        try Data("# 2\n".utf8).write(to: dir2.appending(path: "b.md"))
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }

        let ws1 = try await store.mountExternalFolder(url: dir1)
        let ws2 = try await store.mountExternalFolder(url: dir2)
        XCTAssertNotEqual(ws1.name, ws2.name)
        _ = store.consumeShiftedWorkspaceNames()

        let unmounted = await store.unmountExternalWorkspace(named: ws1.name)
        XCTAssertTrue(unmounted)
        let shifted = store.consumeShiftedWorkspaceNames()
        XCTAssertEqual(shifted.count, 1)
        XCTAssertEqual(shifted.first?.old, ws2.name)
        XCTAssertEqual(shifted.first?.new, ws1.name)
        XCTAssertTrue(store.isFile("\(ws1.name)/b.md"))
    }

    private func makeConflict() throws -> (root: URL, source: URL, target: URL) {
        let root = URL.documentsDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "目标", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = root.appending(path: "同名.md")
        let target = folder.appending(path: "同名.md")
        try Data("新稿".utf8).write(to: source)
        try Data("旧稿".utf8).write(to: target)
        return (root, source, target)
    }
}
