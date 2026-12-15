// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

@MainActor
final class DocumentSessionTests: XCTestCase {
    func testCloseSavesStandaloneDocumentAndRestoresBookmark() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "mdmde.audit.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = WorkspaceStore(defaults: defaults)
        let path = try await store.registerExternalSingleFile(url: url)
        let session = await openSession(url, path: path, standalone: true)
        session.applyExternalBatchReplacement("关页前的输入。\n\n")

        let closed = await session.closeDocument()
        XCTAssertTrue(closed)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "关页前的输入。\n")

        let restored = WorkspaceStore(defaults: defaults)
        let restoredURL = try XCTUnwrap(restored.url(for: path))
        let reopened = await openSession(restoredURL, path: path, standalone: true)
        XCTAssertEqual(reopened.currentText, "关页前的输入。\n")
        let closedAgain = await reopened.closeDocument()
        XCTAssertTrue(closedAgain)

        try FileManager.default.removeItem(at: url)
        let unavailable = WorkspaceStore(defaults: defaults)
        XCTAssertTrue(unavailable.standaloneFileNeedsReauth(at: path))
        XCTAssertFalse(unavailable.isFile(path))
    }

    func testSavingPreservesEditorBlankLinesAndCleanSessionAcceptsExternalChanges() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("第一段。\n\n")

        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(session.currentText, "第一段。\n\n")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "第一段。\n")

        try replaceDiskText("磁盘更新。\n", at: url)
        await session.checkExternalModification()
        XCTAssertEqual(session.currentText, "磁盘更新。\n")
        XCTAssertFalse(session.hasExternalConflict)
        _ = await session.closeDocument()
    }

    func testConvertingToUTF8DoesNotReloadTheNormalizedSave() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = try XCTUnwrap("原文。\n".data(using: .utf16))
        try legacy.write(to: url)
        let session = await openSession(url)
        XCTAssertTrue(session.requiresUTF8Conversion)
        session.confirmConvertToUTF8AndEdit()
        session.applyExternalBatchReplacement("编辑。\n\n")

        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        await session.checkExternalModification()
        XCTAssertEqual(session.currentText, "编辑。\n\n")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "编辑。\n")
        XCTAssertFalse(session.hasExternalConflict)
        _ = await session.closeDocument()
    }

    func testDirtySessionKeepsItsTextWhenExternalChangesPreventClosing() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("未保存的输入。")
        try replaceDiskText("另一处的输入。\n", at: url)

        let closed = await session.closeDocument()
        XCTAssertFalse(closed)
        XCTAssertTrue(session.hasExternalConflict)
        XCTAssertEqual(session.currentText, "未保存的输入。")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "另一处的输入。\n")

        await session.resolveConflictByKeepingLocal()
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "未保存的输入。\n")
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.contains("冲突副本") })
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "另一处的输入。\n")
        _ = await session.closeDocument()
    }

    func testStandaloneConflictCopyGoesIntoExternalDocumentsFolder() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url, path: "外部文稿/审计.md", standalone: true)
        session.applyExternalBatchReplacement("未保存的输入。")
        try replaceDiskText("另一处的输入。\n", at: url)
        let closed = await session.closeDocument()
        XCTAssertFalse(closed)

        await session.resolveConflictByKeepingLocal()
        XCTAssertFalse(session.hasExternalConflict)
        let folder = URL.documentsDirectory.appending(path: WorkspaceStore.standaloneFolderName, directoryHint: .isDirectory)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("审计 (冲突副本") })
        defer { try? FileManager.default.removeItem(at: backup) }
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "另一处的输入。\n")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "未保存的输入。\n")
        _ = await session.closeDocument()
    }

    func testSavingTwoImagesKeepsBothOriginalByteStreams() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        let editor = session.editorController(for: UUID(), preferences: EditorPreferences())
        let first = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])
        let second = first + Data([1])
        let firstSaved = await editor.onSaveAttachment?(try staged(first, "gif"), nil, .image)
        let secondSaved = await editor.onSaveAttachment?(try staged(second, "gif"), nil, .image)
        let firstPath = try XCTUnwrap(firstSaved?.linkPath)
        let secondPath = try XCTUnwrap(secondSaved?.linkPath)

        XCTAssertNotEqual(firstPath, secondPath)
        XCTAssertTrue(secondPath.hasSuffix(".gif"))
        XCTAssertFalse(secondPath.contains(" "))
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: firstPath)), first)
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: secondPath)), second)
        _ = await session.closeDocument()
    }

    func testPastedFilesKeepTheirOriginalNameAndBytes() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        let editor = session.editorController(for: UUID(), preferences: EditorPreferences())
        let pdf = Data("%PDF-1.7\n".utf8)
        let source = try staged(pdf, "pdf")

        let savedResult = await editor.onSaveAttachment?(source, "合同 终版.pdf", .file)
        let saved = try XCTUnwrap(savedResult)
        XCTAssertEqual(saved.fileName, "合同 终版.pdf")
        XCTAssertEqual(saved.linkPath, "assets/合同%20终版.pdf")
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: "assets/合同 终版.pdf")), pdf)
        // 原件是挪过去的，临时目录里不留
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        // 重名加序号
        let againResult = await editor.onSaveAttachment?(try staged(pdf, "pdf"), "合同 终版", .file)
        let again = try XCTUnwrap(againResult)
        XCTAssertEqual(again.fileName, "合同 终版-2.pdf")
        // 原名的扩展名写法不同但是同一种类型：沿用原名
        let photoResult = await editor.onSaveAttachment?(try staged(Data([0xFF, 0xD8, 0xFF]), "jpeg"), "photo.jpg", .image)
        let photo = try XCTUnwrap(photoResult)
        XCTAssertEqual(photo.fileName, "photo.jpg")
        // 图片转码后剥掉旧图片扩展名，不留下 photo.jpg.heic / IMG_0001.HEIC.png
        let transcodedPngResult = await editor.onSaveAttachment?(try staged(Data([0x89, 0x50, 0x4E, 0x47]), "png"), "IMG_0001.HEIC", .image)
        let transcodedPng = try XCTUnwrap(transcodedPngResult)
        XCTAssertEqual(transcodedPng.fileName, "IMG_0001.png")
        let transcodedHeicResult = await editor.onSaveAttachment?(try staged(Data([0x00, 0x00, 0x00, 0x18]), "heic"), "photo.jpg", .image)
        let transcodedHeic = try XCTUnwrap(transcodedHeicResult)
        XCTAssertEqual(transcodedHeic.fileName, "photo.heic")
        // 原文件名没有图片扩展名（含点号版本号）时保留完整主名
        let versionedResult = await editor.onSaveAttachment?(try staged(Data([0x89, 0x50, 0x4E, 0x47]), "png"), "chart.v2", .image)
        let versioned = try XCTUnwrap(versionedResult)
        XCTAssertEqual(versioned.fileName, "chart.v2.png")
        _ = await session.closeDocument()
    }

    func testImagesGoWhereTheRootFolderSettingSays() async throws {
        // 逻辑路径「根/笔记/2026/周记.md」对应磁盘上的 root/笔记/2026/周记.md
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "笔记/2026", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "周记.md")
        try Data("原文。\n".utf8).write(to: url)
        let gif = Data([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])

        // 统一：一个都没有时建在根文件夹里
        let topmost = await openSession(url, path: "根/笔记/2026/周记.md",
                                        assetSetting: AssetFolderSetting(placement: .topmost, folderName: "图片"))
        let editor = topmost.editorController(for: UUID(), preferences: EditorPreferences())
        let firstResult = await editor.onSaveAttachment?(try staged(gif, "gif"), nil, .image)
        let first = try XCTUnwrap(firstResult?.linkPath)
        XCTAssertTrue(first.hasPrefix("../../图片/img-"), first)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: first)), gif)
        _ = await topmost.closeDocument()

        // 就近：用离文稿最近的已有文件夹（「笔记/图片」比根文件夹的「图片」近）
        try FileManager.default.createDirectory(at: root.appending(path: "笔记/图片"), withIntermediateDirectories: true)
        let nearest = await openSession(url, path: "根/笔记/2026/周记.md",
                                        assetSetting: AssetFolderSetting(placement: .nearest, folderName: "图片"))
        let nearestEditor = nearest.editorController(for: UUID(), preferences: EditorPreferences())
        let secondResult = await nearestEditor.onSaveAttachment?(try staged(gif, "gif"), nil, .image)
        let second = try XCTUnwrap(secondResult?.linkPath)
        XCTAssertTrue(second.hasPrefix("../图片/img-"), second)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: second)), gif)
        _ = await nearest.closeDocument()
    }

    func testAttachmentReusesCaseDifferentExistingFolderAndWritesRealDiskCaseLink() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let docs = root.appending(path: "Docs", directoryHint: .isDirectory)
        let existingAssets = docs.appending(path: "Assets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: existingAssets, withIntermediateDirectories: true)
        let noteURL = docs.appending(path: "Note.md")
        try Data("原文。\n".utf8).write(to: noteURL)

        let session = await openSession(
            noteURL,
            path: "根/Docs/Note.md",
            assetSetting: AssetFolderSetting(placement: .nearest, folderName: "assets")
        )
        let editor = session.editorController(for: UUID(), preferences: EditorPreferences())
        let png = Data([0x89, 0x50, 0x4E, 0x47])

        let firstResult = await editor.onSaveAttachment?(try staged(png, "png"), "Photo.png", .image)
        let first = try XCTUnwrap(firstResult)
        XCTAssertEqual(first.fileName, "Photo.png")
        XCTAssertEqual(first.linkPath, "Assets/Photo.png")

        // 同目录内附件文件名也不允许仅大小写冲突
        let secondResult = await editor.onSaveAttachment?(try staged(png, "png"), "photo.png", .image)
        let second = try XCTUnwrap(secondResult)
        XCTAssertEqual(second.fileName, "photo-2.png")
        XCTAssertEqual(second.linkPath, "Assets/photo-2.png")

        let entries = try FileManager.default.contentsOfDirectory(atPath: docs.path).sorted()
        XCTAssertEqual(entries, ["Assets", "Note.md"])
        _ = await session.closeDocument()
    }

    func testExternalDocumentsCannotAddImages() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        var toasts: [String] = []
        let session = await openSession(url, path: "外部文稿/审计.md", assetSetting: nil) { toasts.append($0) }
        let editor = session.editorController(for: UUID(), preferences: EditorPreferences())
        let saved = await editor.onSaveAttachment?(try staged(Data([1, 2, 3]), "png"), nil, .image)
        XCTAssertNil(saved)
        XCTAssertEqual(toasts.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: "assets").path))
        _ = await session.closeDocument()
    }

    func testAttachmentBlockedBySameNameFileShowsAccurateMessage() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("occupied".utf8).write(to: directory.appending(path: "assets"))

        var toasts: [String] = []
        let session = await openSession(url) { toasts.append($0) }
        let editor = session.editorController(for: UUID(), preferences: EditorPreferences())
        let saved = await editor.onSaveAttachment?(try staged(Data([0x89, 0x50, 0x4E, 0x47]), "png"), "pic.png", .image)
        XCTAssertNil(saved)
        XCTAssertEqual(toasts.last, "无法创建附件文件夹“assets”，同目录下已有同名文件。")
        _ = await session.closeDocument()
    }

    func testUnsavedChangesCanBeSavedAsACopyWhenClosing() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("存不进原件的改动。\n\n")
        let folder = directory.appending(path: "外部文稿", directoryHint: .isDirectory)

        let savedName = await session.saveCopyOfCurrentText(into: folder)
        let name = try XCTUnwrap(savedName)
        XCTAssertTrue(name.hasPrefix("审计 (未保存的改动 "), name)
        XCTAssertTrue(name.hasSuffix(".md"), name)
        XCTAssertEqual(try String(contentsOf: folder.appending(path: name), encoding: .utf8), "存不进原件的改动。\n")
        _ = await session.closeDocument()
    }

    func testFlushSaveUpdatesKnownModificationDateWithoutFalseExternalReload() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("本机保存后的新正文。\n")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        let revBeforeCheck = session.textRevision
        await session.checkExternalModification()
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(session.textRevision, revBeforeCheck, "自己刚保存的文件不应在外部修改检查时触发重读或误报冲突")
        _ = await session.closeDocument()
    }

    func testResolveConflictByReloadingDiskPreservesUnsavedLocalBackup() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("尚未保存的本地草稿。\n")
        try replaceDiskText("磁盘上的较新版本。\n", at: url)
        await session.checkExternalModification()
        XCTAssertTrue(session.hasExternalConflict)

        await session.resolveConflictByReloadingDisk()
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(session.currentText, "磁盘上的较新版本。\n")

        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.contains("冲突副本") })
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "尚未保存的本地草稿。\n")
        _ = await session.closeDocument()
    }

    func testRemoteDeletionKeepsSessionMountedAndPreventsWriteBack() async throws {
        let suite = "mdmde.remoteDelete.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let docs = root.appending(path: "Documents", directoryHint: .isDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: docs)
        let shared = SharedAppStore(store: store, defaults: defaults)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)

        let path = try await store.createDocument(in: WorkspaceStore.defaultWorkspaceName, named: "远端删除测试")
        let url = try XCTUnwrap(store.url(for: path))
        win.openFile(path)
        let session = try XCTUnwrap(win.documentSession(for: path))
        for _ in 0..<150 where !session.isLoaded { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(session.isLoaded)

        // 模拟本地已有未保存编辑后，远端/外部删除文件并触发重扫
        session.applyExternalBatchReplacement("远端删除前尚未落盘的文字\n")
        session.document.onPresentedItemWillBeDeleted?()
        try FileManager.default.removeItem(at: url)
        await store.rescanAllWorkspacesAsync()

        XCTAssertTrue(session.wasDeletedRemotely)
        XCTAssertFalse(store.isFile(path))
        // 即使索引已无此路径，窗口仍能取回带 wasDeletedRemotely 标记的会话，供「已删除」横幅与「另存副本」停留显示
        XCTAssertTrue(win.documentSession(for: path) === session)
        let flushed = await session.flushSaveIfNeeded()
        XCTAssertFalse(flushed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "已远端删除的文稿绝不能被自动保存复活")

        // 关闭标签页后，若无其他窗口打开该文稿，会话应被清理出池
        win.closeDeletedDocumentTab(win.selectedID)
        for _ in 0..<150 where shared.sessions.existingSession(for: path) != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(shared.sessions.existingSession(for: path))
    }

    func testExternalMoveToTrashMarksSessionDeletedRemotely() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        let trashURL = directory.appending(path: ".Trash/审计.md")
        session.document.onPresentedItemDidMove?(trashURL)
        XCTAssertTrue(session.wasDeletedRemotely)
        XCTAssertTrue(session.document.isWriteBlocked)
        let saved = await session.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        await session.discardAndCloseDocument()
    }

    func testLongChineseFilenameConflictBackupAndCopyStayWithinUTF8ByteLimit() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // 75 个汉字 = 225 UTF-8 字节，若不截断再拼「 (冲突副本 …).md」必然触发 APFS ENAMETOOLONG
        let longStem = String(repeating: "斟", count: 75)
        let url = directory.appending(path: "\(longStem).md")
        try Data("原磁盘内容。\n".utf8).write(to: url)

        let session = await openSession(url, path: "笔记/\(longStem).md")
        session.applyExternalBatchReplacement("本地尚未落盘的长文件名改动。\n")
        try replaceDiskText("另一台设备写入的版本。\n", at: url)
        await session.checkExternalModification()
        XCTAssertTrue(session.hasExternalConflict)

        await session.resolveConflictByKeepingLocal()
        XCTAssertFalse(session.hasExternalConflict, "长文件名冲突备份不应因 ENAMETOOLONG 锁死冲突横幅")

        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.lastPathComponent.contains("冲突副本") })
        XCTAssertLessThanOrEqual(backup.lastPathComponent.utf8.count, 255)
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "另一台设备写入的版本。\n")

        let copyFolder = directory.appending(path: "外部文稿", directoryHint: .isDirectory)
        let rawCopy = await session.saveCopyOfCurrentText(into: copyFolder)
        let savedCopy = try XCTUnwrap(rawCopy)
        XCTAssertLessThanOrEqual(savedCopy.utf8.count, 255)
        _ = await session.closeDocument()
    }

    func testExternalMoveOutOfWorkspaceMarksSessionDeletedRemotelyAndKeepsBanner() async throws {
        let suite = "mdmde.moveOut.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let docs = root.appending(path: "Documents", directoryHint: .isDirectory)
        let outside = root.appending(path: "Outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: docs)
        let shared = SharedAppStore(store: store, defaults: defaults)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)

        let path = try await store.createDocument(in: WorkspaceStore.defaultWorkspaceName, named: "外移测试")
        let url = try XCTUnwrap(store.url(for: path))
        win.openFile(path)
        let session = try XCTUnwrap(win.documentSession(for: path))
        for _ in 0..<150 where !session.isLoaded { try await Task.sleep(for: .milliseconds(20)) }
        session.applyExternalBatchReplacement("移出工作区前的未保存内容\n")

        let movedURL = outside.appending(path: "外移测试.md")
        try FileManager.default.moveItem(at: url, to: movedURL)
        await shared.handleExternalDocumentMove(oldPath: path, newURL: movedURL)

        XCTAssertTrue(session.wasDeletedRemotely, "移出所有已挂载工作区后必须置 wasDeletedRemotely 以展示已删除横幅")
        XCTAssertTrue(win.documentSession(for: path) === session, "移出后仍应保留活跃会话供用户另存副本")
        let flushed = await session.flushSaveIfNeeded()
        XCTAssertFalse(flushed)
        await session.discardAndCloseDocument()
    }

    func testUnregisteringPrimaryWindowPromotesNextWindowToPersistTabs() throws {
        let suite = "mdmde.primaryWindow.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let docs = root.appending(path: "Documents", directoryHint: .isDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: docs)
        let shared = SharedAppStore(store: store, defaults: defaults)
        let win1 = WindowModel(shared: shared)
        let win2 = WindowModel(shared: shared)

        XCTAssertTrue(win1.isPrimaryTabPersistence)
        XCTAssertFalse(win2.isPrimaryTabPersistence)

        shared.unregisterWindow(win1.windowID)
        XCTAssertTrue(win2.isPrimaryTabPersistence, "主窗口关闭后应顺延下一窗口负责持久化标签页")
    }

    private func makeDocument() throws -> (directory: URL, url: URL) {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "审计.md")
        try Data("原文。\n".utf8).write(to: url)
        return (directory, url)
    }

    private func openSession(
        _ url: URL,
        path: String = "笔记/审计.md",
        standalone: Bool = false,
        assetSetting: AssetFolderSetting? = .standard,
        onShowToast: @escaping (String) -> Void = { _ in }
    ) async -> DocumentSession {
        let session = DocumentSession(
            logicalPath: path, fileURL: url, isStandaloneFile: standalone,
            preferences: EditorPreferences(), onOpenLink: { _, _, _ in }, onShowToast: onShowToast,
            onSaveError: { XCTFail($0) },
            assetFolderSetting: { _ in assetSetting },
            onFilesChanged: {}
        )
        await session.startOpening(snapshot: nil).value
        XCTAssertTrue(session.isLoaded)
        return session
    }

    private func replaceDiskText(_ text: String, at url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: url.path)
    }

    /// 粘贴模块交给会话的是拷在临时目录里的原件：这里照样放一份。
    private func staged(_ data: Data, _ ext: String) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "pasted.\(ext)")
        try data.write(to: url)
        return url
    }
}
