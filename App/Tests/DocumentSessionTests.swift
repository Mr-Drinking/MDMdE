// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import XCTest
@testable import MDMdE

@MainActor
final class DocumentSessionTests: XCTestCase {
    func testImportedDocumentSavesAndAddsAttachmentsWithoutChangingSource() async throws {
        let env = try makeWindowEnvironment("imported")
        let original = env.outside.appending(path: "外来.md")
        try Data("原文。\n".utf8).write(to: original)
        let path = try await env.store.receiveIncomingFile(url: original)
        let copy = try XCTUnwrap(env.store.url(for: path))
        let session = try XCTUnwrap(env.win.documentSession(for: path))
        try await waitUntil { session.isLoaded }
        let editor = session.editorController(for: env.win.windowID, preferences: EditorPreferences())
        let bytes = Data([1, 2, 3])
        let saved = await editor.onSaveAttachment?(try staged(bytes, "png"), "插图.png", .image)
        let image = try XCTUnwrap(saved)
        XCTAssertEqual(try Data(contentsOf: copy.deletingLastPathComponent().appending(path: image.linkPath)), bytes)
        session.applyExternalBatchReplacement("关页前的输入。\n\n")
        let closed = await session.closeDocument()
        XCTAssertTrue(closed)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "关页前的输入。\n")
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "原文。\n")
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
        await session.scheduleExternalModificationCheck().value
        XCTAssertEqual(session.currentText, "磁盘更新。\n")
        XCTAssertFalse(session.hasExternalConflict)
        _ = await session.closeDocument()
    }

    /// 系统登记删除到主线程收到之间打了字，核对的100毫秒里进了冲突：「保留我的版本」写成以后要走得出冲突、关得掉。
    func testKeepingLocalLeavesTheConflictAfterTypingDuringAPause() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        // 和`accommodatePresentedItemDeletion`一样：先在协调队列上编号，主线程稍后才收到
        let sequence = session.document.issuePresentedEvent()
        session.applyExternalBatchReplacement("本机的字")
        session.document.deliverPresentedDeletion(sequence: sequence)
        try replaceDiskText("另一台设备的版本\n", at: url)
        session.hasExternalConflict = true
        try await waitUntil { !session.isCheckingExternalRemoval }
        await session.resolveConflictByKeepingLocal()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "本机的字\n")
        XCTAssertFalse(session.hasExternalConflict, "本机版本已经写进原件，还停在冲突里")
        let closed = await session.closeDocument()
        XCTAssertTrue(closed)
    }

    func testConvertingToUTF8DoesNotReloadTheNormalizedSave() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = try XCTUnwrap("原文。\n".data(using: .utf16))
        try legacy.write(to: url)
        let session = await openSession(url)
        XCTAssertNotNil(session.encoding.shownAs)
        await session.convertToUTF8AndEdit(from: session.encoding.shownAs ?? "")
        session.applyExternalBatchReplacement("编辑。\n\n")

        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        await session.scheduleExternalModificationCheck().value
        XCTAssertEqual(session.currentText, "编辑。\n\n")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "编辑。\n")
        XCTAssertFalse(session.hasExternalConflict)
        _ = await session.closeDocument()
    }

    /// 少了一个字节的中文稿：按 UTF-8 显示，只读，不能转换，重读、离开都不动原件。
    /// 没打开时读到的（全文搜索、反向链接）和打开看到的是同一份字。原件修好了就能写。
    func testUTF8DocumentMissingAByteStaysReadOnlyUntilRepaired() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let short = "# 周记\n\n今天把第三章的草稿改完了，明天开始写第四章。下午去了一趟图书馆。\n"
        let long = String(repeating: short + "\n- 买牛奶\n- 回信\n\n", count: 18)
        for (text, offset) in [(short, 12), (short, 40), (short, 61), (long, 700), (long, 1501), (long, 2002)] {
            var bytes = Data(text.utf8)
            // 往后找到汉字的字节再去掉
            while bytes[bytes.startIndex + offset] < 0x80 { bytes.insert(contentsOf: "字".utf8, at: bytes.startIndex + offset) }
            let intact = bytes
            bytes.remove(at: bytes.startIndex + offset)
            try bytes.write(to: url)

            let session = await openSession(url)
            XCTAssertEqual(session.encoding, .damaged, "\(offset)")
            XCTAssertTrue(session.currentText.contains("\u{FFFD}"))
            XCTAssertTrue(session.currentText.contains("下午去了一趟图书馆。"))
            let unopened = try await WorkspaceStore.loadText(from: url)
            XCTAssertEqual(unopened, session.currentText)
            await session.convertToUTF8AndEdit(from: session.encoding.shownAs ?? "")
            session.applyExternalBatchReplacement("改过的字")
            XCTAssertFalse(session.canEdit || session.hasUnsavedChanges)
            await session.scheduleExternalModificationCheck(force: true).value
            let left = await session.flushSaveIfNeeded()
            XCTAssertTrue(left)
            XCTAssertEqual(try Data(contentsOf: url), bytes)

            try intact.write(to: url)
            await session.scheduleExternalModificationCheck(force: true).value
            XCTAssertTrue(session.canEdit)
            session.applyExternalBatchReplacement("接着写。")
            let saved = await session.flushSaveIfNeeded()
            XCTAssertTrue(saved)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "接着写。\n")
            _ = await session.closeDocument()
        }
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

    func testMissingAttachmentDestinationReportsWriteFailure() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        var toasts: [String] = []
        let session = await openSession(url, path: "笔记/审计.md", assetSetting: nil) { toasts.append($0) }
        let editor = session.editorController(for: UUID(), preferences: EditorPreferences())
        let saved = await editor.onSaveAttachment?(try staged(Data([1, 2, 3]), "png"), nil, .image)
        XCTAssertNil(saved)
        XCTAssertEqual(toasts, ["无法将附件保存到文件夹，请检查磁盘空间或权限后重试"])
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
        XCTAssertEqual(toasts.last, "无法创建附件文件夹“assets”，同目录下已有同名文件")
        _ = await session.closeDocument()
    }

    /// 修复重构计划 1D：附件文件夹名和附件名里的组合表情带零宽连接符（U+200D，属于 Cf 类格式字符），
    /// 要原样落到磁盘和链接里：文件夹名不能悄悄退回 `assets`，文件名里的连接符不能被剥掉。
    func testAttachmentFolderAndFileNamesKeepZeroWidthJoiner() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let folderName = "\u{1F468}\u{200D}\u{1F4BB}附件"          // 👨‍💻附件
        let flag = "\u{1F3F3}\u{FE0F}\u{200D}\u{1F308}"          // 🏳️‍🌈
        let session = await openSession(url, assetSetting: AssetFolderSetting(placement: .nearest, folderName: folderName))
        let editor = session.editorController(for: UUID(), preferences: EditorPreferences())
        let png = Data([0x89, 0x50, 0x4E, 0x47])

        let result = await editor.onSaveAttachment?(try staged(png, "png"), "\(flag).png", .image)
        let saved = try XCTUnwrap(result)
        XCTAssertEqual(Array(saved.fileName.unicodeScalars), Array("\(flag).png".unicodeScalars))
        XCTAssertEqual(Array(saved.linkPath.unicodeScalars), Array("\(folderName)/\(flag).png".unicodeScalars))
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: "\(folderName)/\(flag).png")), png)

        // 磁盘上的名字一个标量都不少（Swift 的字符串相等按规范等价比，这里逐个标量比）
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(
            Set(entries.map { Array($0.unicodeScalars) }),
            [Array("审计.md".unicodeScalars), Array(folderName.unicodeScalars)]
        )
        let inside = try FileManager.default.contentsOfDirectory(atPath: directory.appending(path: folderName).path)
        XCTAssertEqual(inside.map { Array($0.unicodeScalars) }, [Array("\(flag).png".unicodeScalars)])
        _ = await session.closeDocument()
    }

    func testUnsavedChangesCanBeSavedAsACopyWhenClosing() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("存不进原件的改动。\n\n")
        let folder = directory.appending(path: "斟酌笔记", directoryHint: .isDirectory)

        let savedName = await session.saveCopyOfCurrentText(into: folder)
        let name = try XCTUnwrap(savedName)
        XCTAssertTrue(name.hasPrefix("审计 (未保存的更改 "), name)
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
        await session.scheduleExternalModificationCheck().value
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
        await session.scheduleExternalModificationCheck().value
        XCTAssertTrue(session.hasExternalConflict)

        await session.resolveConflictByReloadingDisk()
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(session.currentText, "磁盘上的较新版本。\n")

        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.contains("冲突副本") })
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "尚未保存的本地草稿。\n")
        _ = await session.closeDocument()
    }

    /// 修复重构计划 2B：选用某个冲突版本写回原件之前，在协调写块里按字节复核磁盘正本。
    /// 备份之后另一台设备又存了一版：这一版没有备份过，覆盖就丢了。不写，留在冲突里提示重新选。
    func testResolveConflictUsingVersionKeepsDiskVersionWrittenAfterBackup() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let toasts = MessageRecorder()
        let session = await openSession(url, onShowToast: { toasts.messages.append($0) })
        try await enterConflict(session, url: url)
        let chosen = try makeChosenVersionFile(in: directory, text: "所选的历史版本。\n")
        let interloper = DiskInterloper(url: url, moment: .beforeWrite, text: "备份之后又存的一版。\n")
        NSFileCoordinator.addFilePresenter(interloper)
        defer { NSFileCoordinator.removeFilePresenter(interloper) }

        await session.resolveConflict(choosingVersionAt: chosen, replaceItem: Self.copyContents(of: chosen))

        XCTAssertTrue(interloper.didFire, "写回原件之前应先经过协调写入")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "备份之后又存的一版。\n", "备份之后才到的那一版不能被覆盖")
        XCTAssertTrue(session.hasExternalConflict, "没有写成，还在冲突里")
        XCTAssertEqual(session.currentText, "本机未保存的改动。")
        XCTAssertTrue(toasts.messages.contains { $0.contains("刚刚又") }, "\(toasts.messages)")
        XCTAssertFalse(toasts.messages.contains { $0.contains("磁盘空间或权限") }, "不是权限问题，不能复用写入失败的提示")
        await session.discardAndCloseDocument()
    }

    /// 重构 G2：选用版本先留副本、再写原件、再清版本。已经在等着写原件了，发起它的任务才取消：照样做完，
    /// 不停在半途、也不说成没有权限。（还在会话队列里排着的时候取消，是直接出队，不会开始。）
    func testResolveConflictFinishesAfterTheCallerIsCancelled() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let toasts = MessageRecorder()
        let session = await openSession(url, onShowToast: { toasts.messages.append($0) })
        try await enterConflict(session, url: url)
        let chosen = try makeChosenVersionFile(in: directory, text: "所选的历史版本。\n")

        let task = Task { await session.resolveConflict(choosingVersionAt: chosen, replaceItem: Self.copyContents(of: chosen)) }
        let waiter = WriteWaiter(url: url) { task.cancel() }
        NSFileCoordinator.addFilePresenter(waiter)
        defer { NSFileCoordinator.removeFilePresenter(waiter) }
        await task.value

        XCTAssertTrue(task.isCancelled, "用例要真的在等写入时取消")
        XCTAssertEqual(toasts.messages, [])
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "所选的历史版本。\n")
        XCTAssertEqual(session.currentText, "所选的历史版本。\n")
        _ = await session.closeDocument()
    }

    /// 修复重构计划 2B：写回所选版本后会话再读一遍原件，编辑器用读到的那一版，不能拿写之前读到的所选版本盖回去。
    /// 这里让写入的闭包直接写成另一版，模拟「写完到再读之间，磁盘上已经不是所选的那一版」（另一台设备紧接着又存了一次）。
    func testResolveConflictUsingVersionShowsWhatIsOnDisk() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        try await enterConflict(session, url: url)
        let chosen = try makeChosenVersionFile(in: directory, text: "所选的历史版本。\n")

        await session.resolveConflict(choosingVersionAt: chosen, replaceItem: Self.writing("写回之后又存的一版。\n"))

        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "写回之后又存的一版。\n")
        XCTAssertEqual(session.currentText, "写回之后又存的一版。\n", "编辑器跟磁盘上最新的一版一致")
        XCTAssertFalse(session.hasExternalConflict)
        _ = await session.closeDocument()
    }

    /// 同上，「重新载入磁盘版本」：备份之后磁盘又变了，编辑器用收尾时读到的那一版，不用备份前读到的旧内容。
    func testResolveConflictByReloadingDiskShowsWhatIsOnDisk() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        try await enterConflict(session, url: url)
        let interloper = DiskInterloper(url: url, moment: .beforeReadAfterBackup, text: "重读时磁盘上最新的一版。\n")
        NSFileCoordinator.addFilePresenter(interloper)
        defer { NSFileCoordinator.removeFilePresenter(interloper) }

        await session.resolveConflictByReloadingDisk()

        XCTAssertTrue(interloper.didFire, "收尾应再经过一次协调读取")
        XCTAssertEqual(session.currentText, "重读时磁盘上最新的一版。\n")
        XCTAssertFalse(session.hasExternalConflict)
        _ = await session.closeDocument()
    }

    /// 写回所选版本的正常路径：磁盘和编辑器都换成所选版本，本机改动和磁盘版本各留一份冲突副本。
    func testResolveConflictUsingVersionWritesChosenVersion() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        try await enterConflict(session, url: url)
        let chosen = try makeChosenVersionFile(in: directory, text: "所选的历史版本。\n")

        await session.resolveConflict(choosingVersionAt: chosen, replaceItem: Self.copyContents(of: chosen))

        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "所选的历史版本。\n")
        XCTAssertEqual(session.currentText, "所选的历史版本。\n")
        XCTAssertFalse(session.hasExternalConflict)
        let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("冲突副本") }
            .map { try String(contentsOf: $0, encoding: .utf8) }
        XCTAssertEqual(Set(backups), ["另一台设备的版本。\n", "本机未保存的改动。\n"])
        _ = await session.closeDocument()
    }

    /// 原件已在别处被删以后，三种冲突处理都不再动磁盘和编辑器：同一位置后来的文件是另一个文件（1A 审计跟进的同一规则）。
    func testConflictResolutionDoesNothingAfterRemoteDeletion() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        try await enterConflict(session, url: url)
        let chosen = try makeChosenVersionFile(in: directory, text: "所选的历史版本。\n")
        session.detach(.deletedRemotely)

        await session.resolveConflict(choosingVersionAt: chosen, replaceItem: Self.copyContents(of: chosen))
        await session.resolveConflictByReloadingDisk()
        await session.resolveConflictByKeepingLocal()

        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "另一台设备的版本。\n")
        XCTAssertEqual(session.currentText, "本机未保存的改动。")
        let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("冲突副本") }
        XCTAssertTrue(backups.isEmpty, "没有处理就不该写冲突副本：\(backups.map(\.lastPathComponent))")
        await session.discardAndCloseDocument()
    }

    func testRemoteDeletionKeepsSessionMountedAndPreventsWriteBack() async throws {
        let (root, defaults) = makeIsolatedStorage()
        let docs = root.appending(path: "Documents", directoryHint: .isDirectory)
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: docs)
        let shared = SharedAppStore(store: store, defaults: defaults)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)

        let path = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "远端删除测试")
        let url = try XCTUnwrap(store.url(for: path))
        win.openFile(path)
        let session = try await loadedSession(path, in: win)

        // 模拟本地已有未保存编辑后，远端/外部删除文件并触发重扫
        session.applyExternalBatchReplacement("远端删除前尚未落盘的文字\n")
        session.document.onPresentedItemWillBeDeleted?(session.document.issuePresentedEvent())
        try FileManager.default.removeItem(at: url)
        await store.rescanAllWorkspacesAsync()
        try await waitUntil { session.isDetached }

        XCTAssertEqual(session.detachment, .deletedRemotely)
        XCTAssertFalse(store.isFile(path))
        // 即使索引已无此路径，窗口仍能取回这个和原件断开了的会话，供「已删除」横幅与「另存副本」停留显示
        XCTAssertTrue(win.documentSession(for: path) === session)
        let flushed = await session.flushSaveIfNeeded()
        XCTAssertFalse(flushed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "已远端删除的文稿绝不能被自动保存复活")

        // 先退出路径索引。最后一页明确放弃时才从池里移除。
        XCTAssertNil(shared.sessions.existingSession(for: path))
        XCTAssertTrue(shared.sessions.session(id: session.id) === session)
        win.closeDetachedDocumentTab(win.selectedID, sessionID: session.id)
        try await waitUntil { shared.sessions.session(id: session.id) == nil }
        XCTAssertTrue(session.isClosed)
    }

    func testExternalMoveToTrashMarksSessionDeletedRemotely() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        let trashURL = directory.appending(path: ".Trash/审计.md")
        session.document.deliverPresentedMove(from: url, to: trashURL, sequence: session.document.issuePresentedEvent())
        XCTAssertEqual(session.detachment, .deletedRemotely)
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
        await session.scheduleExternalModificationCheck().value
        XCTAssertTrue(session.hasExternalConflict)

        await session.resolveConflictByKeepingLocal()
        XCTAssertFalse(session.hasExternalConflict, "长文件名冲突备份不应因 ENAMETOOLONG 锁死冲突横幅")

        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.lastPathComponent.contains("冲突副本") })
        XCTAssertLessThanOrEqual(backup.lastPathComponent.utf8.count, 255)
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "另一台设备写入的版本。\n")

        let copyFolder = directory.appending(path: "斟酌笔记", directoryHint: .isDirectory)
        let rawCopy = await session.saveCopyOfCurrentText(into: copyFolder)
        let savedCopy = try XCTUnwrap(rawCopy)
        XCTAssertLessThanOrEqual(savedCopy.utf8.count, 255)
        _ = await session.closeDocument()
    }

    func testExternalMoveOutOfWorkspaceMarksSessionDeletedRemotelyAndKeepsBanner() async throws {
        let (root, defaults) = makeIsolatedStorage()
        let docs = root.appending(path: "Documents", directoryHint: .isDirectory)
        let outside = root.appending(path: "Outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: docs)
        let shared = SharedAppStore(store: store, defaults: defaults)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)

        let path = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "外移测试")
        let url = try XCTUnwrap(store.url(for: path))
        win.openFile(path)
        let session = try await loadedSession(path, in: win)
        session.applyExternalBatchReplacement("移出工作区前的未保存内容\n")

        let movedURL = outside.appending(path: "外移测试.md")
        try FileManager.default.moveItem(at: url, to: movedURL)
        session.document.presentedItemDidMove(to: movedURL)
        try await waitUntil { session.isDetached }

        XCTAssertEqual(session.detachment, .deletedRemotely, "移出所有已挂载工作区后必须记成在别处被删，以展示已删除横幅")
        XCTAssertTrue(win.documentSession(for: path) === session, "移出后仍应保留活跃会话供用户另存副本")
        let flushed = await session.flushSaveIfNeeded()
        XCTAssertFalse(flushed)
        await session.discardAndCloseDocument()
    }

    func testUnregisteringPrimaryWindowPromotesNextWindowToPersistTabs() throws {
        let (root, defaults) = makeIsolatedStorage()
        let docs = root.appending(path: "Documents", directoryHint: .isDirectory)
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: docs)
        let shared = SharedAppStore(store: store, defaults: defaults)
        let win1 = WindowModel(shared: shared)
        let win2 = WindowModel(shared: shared)

        XCTAssertTrue(win1.isPrimaryTabPersistence)
        XCTAssertFalse(win2.isPrimaryTabPersistence)

        shared.unregisterWindow(win1.windowID)
        XCTAssertTrue(win2.isPrimaryTabPersistence, "主窗口关闭后应顺延下一窗口负责持久化标签页")
    }

    // MARK: - 修复重构计划 1A：只改了修改时间、保存串行化、有冲突时关页

    func testTouchWhileDirtyPreservesEdits() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("新输入。")
        // 别处只动了修改时间（同步服务、另一台设备存了同样的内容），内容没变
        try touch(url, secondsAhead: 5)

        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(session.currentText, "新输入。", "磁盘内容没变时不能拿磁盘版本盖掉没保存的输入")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "新输入。\n")
        _ = await session.closeDocument()
    }

    /// 有没保存的输入时只改了修改时间：检查外部修改后不去动 UIDocument 的状态，接下来系统的自动保存照样存得进。
    func testAutosaveStillSavesAfterTouchWhileDirty() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("新输入。")
        try touch(url, secondsAhead: 5)

        await session.scheduleExternalModificationCheck().value
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(session.currentText, "新输入。")

        let autosaved = await withCheckedContinuation { continuation in
            session.document.autosave { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(autosaved)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "新输入。\n")

        // 自己刚存的不算外部修改
        let revision = session.textRevision
        await session.scheduleExternalModificationCheck().value
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(session.textRevision, revision)
        XCTAssertEqual(session.currentText, "新输入。")
        let closed = await session.closeDocument()
        XCTAssertTrue(closed)
    }

    func testTouchWhileCleanPreservesTrailingBlankLine() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("第一段。\n\n")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "第一段。\n")
        let revision = session.textRevision

        try touch(url, secondsAhead: 5)
        await session.scheduleExternalModificationCheck().value
        XCTAssertEqual(session.currentText, "第一段。\n\n", "只改了修改时间时不能把编辑器里文末的空行抹掉")
        XCTAssertEqual(session.textRevision, revision, "内容没变不该重载")
        XCTAssertFalse(session.hasExternalConflict)

        // 接着写下一段再保存：之前的时间戳变化不该让这次保存重载或报冲突
        try touch(url, secondsAhead: 10)
        session.applyExternalBatchReplacement("第一段。\n\n第二段。\n\n")
        let savedAgain = await session.flushSaveIfNeeded()
        XCTAssertTrue(savedAgain)
        XCTAssertEqual(session.currentText, "第一段。\n\n第二段。\n\n")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "第一段。\n\n第二段。\n")
        _ = await session.closeDocument()
    }

    /// 文件在别处改了，系统自己重读：交来的新内容当场换上，系统刚放开编辑的这一拍里键入的字不能被随后的检查盖掉，也不能丢了改动标记。
    /// 键入走编辑器的真实路径（`handleUserTextEdit`）。
    func testTypingRightAfterSystemRereadIsKept() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let editor = session.editorController(for: UUID(), preferences: EditorPreferences())
        window.rootViewController = editor
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        try replaceDiskText("磁盘更新。\n", at: url)

        var typedText: String?
        let forward = session.document.onEditingDisabledChanged
        session.document.onEditingDisabledChanged = { disabled in
            forward?(disabled)
            guard !disabled, typedText == nil else { return }
            editor.textView.insertText("重载期间的新输入。")
            typedText = editor.textView.text
        }
        let reread = SystemReread(session.document)
        reread.start()
        try await waitUntil("系统自己的重读") { reread.finished != nil }
        await session.scheduleExternalModificationCheck(force: true).value

        let typed = try XCTUnwrap(typedText, "系统重读时应经过一次禁编与放开")
        XCTAssertTrue(typed.contains("磁盘更新。"), typed)
        XCTAssertTrue(typed.contains("重载期间的新输入。"), typed)
        XCTAssertEqual(session.currentText, typed, "随后的检查不能拿磁盘上的内容盖掉键入的字")
        XCTAssertEqual(editor.textView.text, typed)
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertTrue(session.document.hasUnsavedChanges)

        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(
            try String(contentsOf: url, encoding: .utf8),
            DocumentSaveSnapshot(editorText: typed, isMarkdown: true).diskText
        )
        _ = await session.closeDocument()
    }

    /// 系统重读不看有没有没存的字，读完一律清掉改动标记。内容没变时本机的字还在编辑器里，标记要补回来，系统的自动保存才会存。
    func testSystemRereadKeepsUnsavedTextMarkedForAutosave() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("还没存的字。")
        let reread = SystemReread(session.document)
        reread.start()
        try await waitUntil("系统自己的重读") { reread.finished != nil }
        XCTAssertEqual(session.currentText, "还没存的字。")
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertTrue(session.document.hasUnsavedChanges)

        let autosaved = await withCheckedContinuation { continuation in
            session.document.autosave { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(autosaved)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "还没存的字。\n")
        let closed = await session.closeDocument()
        XCTAssertTrue(closed)
    }

    /// TestFlight 构建 50～52 的崩溃：文件在别处改了，系统自己的重读还在途，我们的检查已经读完、正要换上新内容。
    /// 同一篇 `UIDocument` 不许同时有两次打开或重读，撞上就抛异常、进程退出（用例会连测试进程一起崩），所以会话自己不能再叫它重读。
    func testReloadWhileSystemRereadIsInFlight() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        try replaceDiskText("别处改的。\n", at: url)
        let reread = SystemReread(session.document)
        withObservationTracking { _ = session.textRevision } onChange: {
            MainActor.assumeIsolated { reread.start() }
        }

        await session.scheduleExternalModificationCheck().value

        XCTAssertTrue(reread.started, "没有赶在换内容的那一刻发起系统重读，这条用例什么也没测")
        try await waitUntil("系统自己的重读") { reread.finished != nil }
        XCTAssertEqual(reread.finished, true)
        XCTAssertEqual(session.currentText, "别处改的。\n")
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertFalse(session.hasUnsavedChanges)

        // 撞上以后照常能写能存能关
        session.applyExternalBatchReplacement("接着写。")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "接着写。\n")
        let closed = await session.closeDocument()
        XCTAssertTrue(closed)
    }

    /// 系统文稿读完、打开的结果还没回到会话，这时别处存了一次，没有通知：载入以后要认得出，不能把新的修改时间记成读过的。
    /// 靠的是`UIDocument`打开时记的`fileModificationDate`就是它读到的那一版的。
    func testWriteRightAfterOpeningHasReadIsPickedUp() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(url)
        var wroteBeforeLoading: Bool?
        let forward = session.document.onStateChanged
        session.document.onStateChanged = { [unowned session] state in
            forward?(state)
            guard wroteBeforeLoading == nil, session.document.hasOpened, !state.contains(.closed) else { return }
            wroteBeforeLoading = !session.isLoaded
            // 不经协调的写入，系统过一秒左右也会来通知。摘掉，只留修改时间这一条路，和不送通知的地方一样
            session.document.onPresentedItemDidChange = nil
            session.document.onExternalReload = nil
            try? self.replaceDiskText("别处改的。\n", at: url)
        }
        await session.startOpening(snapshot: nil).value
        XCTAssertEqual(wroteBeforeLoading, true, "没有赶在载入以前，这条用例什么也没测")
        try await waitUntil("跟上别处改的") { session.currentText == "别处改的。\n" }
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertFalse(session.hasUnsavedChanges)
        _ = await session.closeDocument()
    }

    /// 打开到一半离开，修剪轮到了又点回来：系统文稿已经开着，不能再打开一次，它自己正在重读时撞上就退出（用例会连测试进程一起崩）。
    func testReturningToAHalfOpenedDocumentWhileTheSystemRereads() async throws {
        let env = try makeWindowEnvironment("half-opened")
        var hits = 0
        for round in 0..<10 {
            let path = try await env.store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "半开\(round).md")
            let url = try XCTUnwrap(env.store.url(for: path))
            let session = try XCTUnwrap(env.win.documentSession(for: path))
            env.win.sessions.pruneUnused(keeping: [], activeWindowIDs: [])
            while !session.document.hasOpened { await Task.yield() }
            try replaceDiskText("别处改的。\n", at: url)
            XCTAssertTrue(env.win.documentSession(for: path) === session)
            // 打开一结束，系统就自己重读
            let reread = SystemReread(session.document)
            while session.document.isOriginalClosed { await Task.yield() }
            if !session.isLoaded { hits += 1 }
            reread.start()
            try await waitUntil("第\(round)遍的系统重读") { reread.finished != nil }
            try await waitUntil("第\(round)遍跟上") { session.isLoaded && session.currentText == "别处改的。\n" }
            XCTAssertFalse(session.hasExternalConflict)
            session.applyExternalBatchReplacement("接着写。")
            let saved = await session.flushSaveIfNeeded()
            XCTAssertTrue(saved)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "接着写。\n")
        }
        XCTAssertGreaterThan(hits, 0, "一次也没有赶在载入以前，这条用例什么也没测")
    }

    /// 关稿没关成、马上重新打开时，系统自己的重读可能还没完：等它读完再打开，不能撞上。
    func testOpeningWaitsForTheSystemRereadInFlight() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = MarkdownDocument(fileURL: url)
        let isOpen = await document.openOriginal()
        XCTAssertTrue(isOpen)
        let reread = SystemReread(document)
        reread.start()
        XCTAssertNil(reread.finished)
        let isReopened = await document.openOriginal()
        XCTAssertTrue(isReopened)
        XCTAssertEqual(reread.finished, true, "没有等系统读完")
        _ = await document.closeOriginal()
    }

    /// 同上，「重新载入磁盘版本」收尾要再读一遍原件，系统的重读赶在那一刻开始。
    func testReloadingInConflictWhileSystemRereadIsInFlight() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        try await enterConflict(session, url: url)
        let reread = SystemReread(session.document)
        let reader = ReadAfterBackupWaiter(url: url) {
            DispatchQueue.main.sync { MainActor.assumeIsolated { reread.start() } }
        }
        NSFileCoordinator.addFilePresenter(reader)
        defer { NSFileCoordinator.removeFilePresenter(reader) }

        await session.resolveConflictByReloadingDisk()

        try await expectSettled(session, reread, on: "另一台设备的版本。\n", url: url)
    }

    /// 同上，「选用某个冲突版本」：所选版本正在写进原件时系统开始重读，写完我们也要再读一遍。
    func testChoosingVersionWhileSystemRereadIsInFlight() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        try await enterConflict(session, url: url)
        let chosen = try makeChosenVersionFile(in: directory, text: "所选的历史版本。\n")
        let reread = SystemReread(session.document)

        await session.resolveConflict(choosingVersionAt: chosen) { target in
            DispatchQueue.main.sync { MainActor.assumeIsolated { reread.start() } }
            try Data(contentsOf: chosen).write(to: target, options: .atomic)
        }

        try await expectSettled(session, reread, on: "所选的历史版本。\n", url: url)
    }

    /// 冲突处理完、系统的重读也做完以后：停在 `text`，不再回到冲突，能写能存能关。
    private func expectSettled(_ session: DocumentSession, _ reread: SystemReread, on text: String, url: URL) async throws {
        XCTAssertTrue(reread.started, "没有赶在那一刻发起系统重读，这条用例什么也没测")
        try await waitUntil("系统自己的重读") { reread.finished != nil }
        await session.scheduleExternalModificationCheck(force: true).value
        XCTAssertEqual(session.currentText, text)
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertFalse(session.hasUnsavedChanges)

        session.applyExternalBatchReplacement("接着写。")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "接着写。\n")
        let closed = await session.closeDocument()
        XCTAssertTrue(closed)
    }

    /// 审计跟进（1A）：原件已在别处被删或移走以后，会话停在用户最后看到的样子。这时不接受「转成 UTF-8 再编辑」
    /// （否则白白多出一笔存不进去的改动，离开时被拦着问），磁盘上同一位置再出现的文件也不往编辑器里载。
    func testDeletedDocumentIgnoresUTF8ConversionAndLaterDiskReloads() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let legacyURL = directory.appending(path: "旧编码.md")
        try XCTUnwrap("旧编码正文。\n".data(using: .utf16)).write(to: legacyURL)
        let legacy = await openSession(legacyURL, path: "笔记/旧编码.md")
        XCTAssertNotNil(legacy.encoding.shownAs)
        legacy.detach(.deletedRemotely)
        let revisionBefore = legacy.mutationRevision
        await legacy.convertToUTF8AndEdit(from: legacy.encoding.shownAs ?? "")
        XCTAssertNotNil(legacy.encoding.shownAs, "原件已经没了，不该再放开编辑")
        XCTAssertEqual(legacy.mutationRevision, revisionBefore)
        XCTAssertFalse(legacy.hasUnsavedChanges, "没有改动的已删文稿不该变成有改动")
        await legacy.discardAndCloseDocument()

        let url = directory.appending(path: "审计.md")
        try Data("原文。\n".utf8).write(to: url)
        let session = await openSession(url)
        session.detach(.deletedRemotely)
        // 同一位置后来又出现了文件（别处恢复、同名新建）：系统让 UIDocument 重读时，会话不跟着换内容
        try replaceDiskText("别处后来写的内容。\n", at: url)
        await withCheckedContinuation { continuation in
            session.document.revert(toContentsOf: url) { _ in continuation.resume() }
        }
        XCTAssertEqual(session.currentText, "原文。\n")
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(session.detachment, .deletedRemotely)
        await session.discardAndCloseDocument()
    }

    /// 保存前的比对已完成，系统取快照时外面又写了同时间戳的新版本。
    func testCoordinatedSaveRejectsChangedBytesWithSameTimestamp() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("本机的输入")
        let originalDate = try XCTUnwrap(MarkdownDocument.contentModificationDate(of: url))
        let provider = try XCTUnwrap(session.document.textProvider)
        session.document.textProvider = {
            session.document.textProvider = provider
            do {
                try Data("外部。\n".utf8).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: url.path)
            } catch { XCTFail(error.localizedDescription) }
            return provider()
        }
        let saved = await session.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertTrue(session.hasExternalConflict)
        XCTAssertNil(session.lastSaveError)
        XCTAssertEqual(session.currentText, "本机的输入")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "外部。\n")
        await session.resolveConflictByKeepingLocal()
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "本机的输入\n")
        _ = await session.closeDocument()
    }

    /// 会话已经释放、系统文稿还在（别处要读这个文件时，系统会让它先存）：正文取不到了，不写，不能当成空的盖掉原件。
    func testDocumentOutlivingItsSessionDoesNotEmptyTheFile() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try Data(contentsOf: url)
        var session: DocumentSession? = await openSession(url)
        weak let released = session
        session?.applyExternalBatchReplacement("没存的字")
        let document = try XCTUnwrap(session?.document)
        session = nil
        try await waitUntil("会话释放，不释放这条用例什么也没测") { released == nil }
        let saved = await document.saveOriginal(overwriting: SessionBackup.digest(original))
        XCTAssertNotEqual(saved, .saved)
        XCTAssertEqual(try Data(contentsOf: url), original)
        _ = await document.closeOriginal()
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    /// 系统向呈现者要写权限时才换掉原件，验证最后一道比对在协调区里面。
    func testPresenterChangingDiskDuringCoordinationBlocksSave() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("本机")
        let interloper = DiskInterloper(url: url, moment: .beforeWrite, text: "外部")
        NSFileCoordinator.addFilePresenter(interloper)
        let saved = await session.flushSaveIfNeeded()
        NSFileCoordinator.removeFilePresenter(interloper)
        XCTAssertTrue(interloper.didFire)
        XCTAssertFalse(saved)
        XCTAssertTrue(session.hasExternalConflict)
        XCTAssertEqual(session.currentText, "本机")
        XCTAssertEqual(try Data(contentsOf: url), Data("外部".utf8))
        await session.discardAndCloseDocument()
    }

    func testSystemAutosaveWaitsForCopyAndUsesLatestText() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("第一版")
        let folder = directory.appending(path: "副本", directoryHint: .isDirectory)
        let lock = try await holdCopyDirectory(folder)
        defer { lock.signal() }
        let copy = Task { await session.saveCopyOfCurrentText(into: folder) }
        try await waitUntil { session.isSavingCopy }
        let saving = Task {
            await withCheckedContinuation { continuation in
                session.document.autosave { continuation.resume(returning: $0) }
            }
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(session.isSaving)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "原文。\n")
        session.applyExternalBatchReplacement("最后一版")
        lock.signal()
        let name = await copy.value
        let saved = await saving.value
        XCTAssertTrue(saved)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: XCTUnwrap(name))), Data("第一版\n".utf8))
        XCTAssertEqual(try Data(contentsOf: url), Data("最后一版\n".utf8))
        XCTAssertFalse(session.hasUnsavedChanges)
        _ = await session.closeDocument()
    }

    func testConcurrentFlushWhileSavingSerializesFollowUp() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        session.applyExternalBatchReplacement("第一版")

        // 第一笔保存取快照的那一刻来了新输入：等这笔保存的几个调用者合起来只该再补存一笔
        var snapshots: [String] = []
        var savingWhileSnapshotting: [Bool] = []
        let provider = try XCTUnwrap(session.document.textProvider)
        session.document.textProvider = {
            let text = provider()
            snapshots.append(text ?? "")
            savingWhileSnapshotting.append(session.isSaving)
            if snapshots.count == 1 { session.applyExternalBatchReplacement("第二版") }
            return text
        }

        let flushes = (0..<4).map { _ in Task { await session.flushSaveIfNeeded() } }
        var results: [Bool] = []
        for flush in flushes { results.append(await flush.value) }

        XCTAssertEqual(results, [true, true, true, true])
        XCTAssertEqual(snapshots, ["第一版", "第二版"], "补存不能重复并发")
        XCTAssertEqual(savingWhileSnapshotting, [true, true], "在途的保存不能被别的调用者提前清掉")
        XCTAssertFalse(session.isSaving)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "第二版\n")
        _ = await session.closeDocument()
    }

    func testCleanConflictBlocksFlushAndCloseButNotDiscard() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        // 云端来了冲突版本，本机没有没保存的改动
        session.hasExternalConflict = true

        let flushed = await session.flushSaveIfNeeded()
        XCTAssertFalse(flushed, "有冲突没处理时不能当作「没什么要存的」放行")
        let closed = await session.closeDocument()
        XCTAssertFalse(closed)
        XCTAssertFalse(session.isClosed)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "原文。\n")

        // 用户明确放弃时照样关得掉
        await session.discardAndCloseDocument()
        XCTAssertTrue(session.isClosed)
        let flushedAfterClose = await session.flushSaveIfNeeded()
        XCTAssertTrue(flushedAfterClose, "已经关掉的会话没有东西要存")
    }

    func testCloseCleanConflictTabPromptsAndCleanLegacyEncodingCloses() async throws {
        let (root, defaults) = makeIsolatedStorage()
        let docs = root.appending(path: "Documents", directoryHint: .isDirectory)
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: docs)
        let shared = SharedAppStore(store: store, defaults: defaults)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)

        let conflictPath = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "有冲突")
        let otherPath = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "另一篇")
        win.openFile(conflictPath)
        let session = try XCTUnwrap(win.documentSession(for: conflictPath))
        try await waitUntil { session.isLoaded }
        // 云端来了冲突版本，本机没有没保存的改动
        session.hasExternalConflict = true

        // 同标签换文稿：拦下，弹补救框，原因写明本机没有改动
        win.openFile(otherPath)
        try await waitUntil { win.pendingUnsavedClose != nil }
        XCTAssertEqual(win.pendingUnsavedClose?.path, conflictPath)
        XCTAssertEqual(win.pendingUnsavedClose?.reason, .conflict(hasLocalChanges: false))
        XCTAssertEqual(win.currentDocument, conflictPath)
        XCTAssertFalse(session.isClosed)
        win.cancelUnsavedClose()
        try await waitUntil { !win.isSavingBeforeClose }

        // 关标签页：同样拦下，标签页和会话都还在
        let tabID = win.selectedID
        win.closeTab(tabID)
        try await waitUntil { win.pendingUnsavedClose != nil }
        XCTAssertEqual(win.pendingUnsavedClose?.reason, .conflict(hasLocalChanges: false))
        XCTAssertTrue(win.tabs.contains { $0.id == tabID })
        XCTAssertTrue(shared.sessions.existingSession(for: conflictPath) === session)
        XCTAssertFalse(session.isClosed)

        // 选直接关闭：标签页关掉，会话清出池子（不留一个关不掉的会话在里面）
        let request = try XCTUnwrap(win.pendingUnsavedClose)
        win.resolveUnsavedClose(request, keepCopy: false)
        try await waitUntil { shared.sessions.session(id: session.id) == nil }
        XCTAssertTrue(session.isClosed)
        XCTAssertFalse(win.tabs.contains { $0.id == tabID })
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(store.url(for: conflictPath)).path), "直接关闭不动磁盘上的文稿")

        // 有改动又有冲突：原因写明本机有改动
        win.openFile(otherPath)
        let other = try XCTUnwrap(win.documentSession(for: otherPath))
        try await waitUntil { other.isLoaded }
        other.applyExternalBatchReplacement("没保存的改动。")
        other.hasExternalConflict = true
        win.closeTab(win.selectedID)
        try await waitUntil { win.pendingUnsavedClose != nil }
        XCTAssertEqual(win.pendingUnsavedClose?.reason, .conflict(hasLocalChanges: true))
        let otherRequest = try XCTUnwrap(win.pendingUnsavedClose)
        win.resolveUnsavedClose(otherRequest, keepCopy: false)
        try await waitUntil { shared.sessions.session(id: other.id) == nil }

        // 没改过的 UTF-16 只读文稿（写盘一直是锁着的）照样直接关：工作区里的和刚导入的都一样
        let legacyURL = try XCTUnwrap(store.url(for: otherPath)).deletingLastPathComponent().appending(path: "旧编码.md")
        try XCTUnwrap("旧编码正文。\n".data(using: .utf16)).write(to: legacyURL)
        await store.rescanAllWorkspacesAsync()
        let legacyPath: WorkspacePath = "\(WorkspaceStore.defaultWorkspacePath)/旧编码.md"
        win.openFile(legacyPath)
        let legacy = try XCTUnwrap(win.documentSession(for: legacyPath))
        try await waitUntil { legacy.isLoaded }
        XCTAssertNotNil(legacy.encoding.shownAs)
        let legacyFlushed = await legacy.flushSaveIfNeeded()
        XCTAssertTrue(legacyFlushed)
        let legacyTab = win.selectedID
        win.closeTab(legacyTab)
        try await waitUntil { !win.tabs.contains { $0.id == legacyTab } }
        XCTAssertNil(win.pendingUnsavedClose)

        let outside = root.appending(path: "Outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let importedURL = outside.appending(path: "外部旧编码.md")
        try XCTUnwrap("外部旧编码正文。\n".data(using: .utf16)).write(to: importedURL)
        let importedPath = try await store.receiveIncomingFile(url: importedURL)
        win.openFile(importedPath)
        let imported = try XCTUnwrap(win.documentSession(for: importedPath))
        try await waitUntil { imported.isLoaded }
        XCTAssertNotNil(imported.encoding.shownAs)
        let importedTab = win.selectedID
        win.closeTab(importedTab)
        try await waitUntil { !win.tabs.contains { $0.id == importedTab } }
        XCTAssertNil(win.pendingUnsavedClose)
        XCTAssertTrue(FileManager.default.fileExists(atPath: importedURL.path))
    }

    // MARK: - 修复重构计划 1B：原件被删或移走后的离开保护、保存期间的导航事务

    func testLeaveAfterMovingOutPromptsInsteadOfDiscarding() async throws {
        let env = try makeWindowEnvironment("leaveMovedOut")
        let (store, shared, win) = (env.store, env.shared, env.win)
        let pathA = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "甲")
        let pathB = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "乙")
        let urlA = try XCTUnwrap(store.url(for: pathA))
        let originalA = try String(contentsOf: urlA, encoding: .utf8)

        win.openFile(pathA)
        let session = try XCTUnwrap(win.documentSession(for: pathA))
        try await waitUntil { session.isLoaded }
        session.applyExternalBatchReplacement("未保存的内容。")

        // 外部把甲移出了工作区
        let movedURL = env.outside.appending(path: "甲.md")
        try FileManager.default.moveItem(at: urlA, to: movedURL)
        session.document.presentedItemDidMove(to: movedURL)
        try await waitUntil { session.isDetached }
        XCTAssertEqual(session.detachment, .deletedRemotely)

        // 同标签换文稿：不能悄悄放弃，拦下问另存、放弃还是取消
        win.openFile(pathB)
        try await waitUntil { win.pendingUnsavedClose != nil }
        XCTAssertEqual(win.pendingUnsavedClose?.path, pathA)
        XCTAssertEqual(win.pendingUnsavedClose?.reason, .deletedRemotely)
        XCTAssertEqual(win.currentDocument, pathA)
        XCTAssertFalse(session.isClosed)
        XCTAssertEqual(session.currentText, "未保存的内容。")
        XCTAssertFalse(FileManager.default.fileExists(atPath: urlA.path), "不能把改动写回旧路径，把移走的文稿重新写活")
        XCTAssertEqual(try String(contentsOf: movedURL, encoding: .utf8), originalA)
        win.cancelUnsavedClose()
        try await waitUntil { !win.isSavingBeforeClose }

        // 文件操作要关掉这篇时同样挡住，不替用户放弃
        do {
            try await shared.sessions.withClosedDocuments(at: [pathA]) {}
            XCTFail("原件没了但还有没保存的改动，不能直接关掉会话")
        } catch let error as FileOperationBlocked {
            guard case .unsaved = error else { return XCTFail("应当报这篇文稿关不掉：\(error)") }
        }
        XCTAssertFalse(session.isClosed)

        // 普通关标签页：同样拦下
        let tabID = win.selectedID
        win.closeTab(tabID)
        try await waitUntil { win.pendingUnsavedClose != nil }
        XCTAssertEqual(win.pendingUnsavedClose?.reason, .deletedRemotely)
        XCTAssertTrue(win.tabs.contains { $0.id == tabID })
        XCTAssertFalse(session.isClosed)

        // 选另存一份：改动进「斟酌笔记」，标签页关掉，已经不在的文稿不进「最近关闭」
        let request = try XCTUnwrap(win.pendingUnsavedClose)
        win.resolveUnsavedClose(request, keepCopy: true)
        try await waitUntil { !win.tabs.contains { $0.id == tabID } }
        XCTAssertTrue(session.isClosed)
        let copies = try FileManager.default.contentsOfDirectory(at: store.builtInRootURL, includingPropertiesForKeys: nil)
        let copy = try XCTUnwrap(copies.first { $0.lastPathComponent.hasPrefix("甲 (未保存的更改 ") })
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "未保存的内容。\n")
        XCTAssertFalse(win.recentlyClosed.contains { $0.documentPath == pathA })
        XCTAssertFalse(FileManager.default.fileExists(atPath: urlA.path))
        XCTAssertEqual(try String(contentsOf: movedURL, encoding: .utf8), originalA)
        try await waitUntil { shared.sessions.session(id: session.id) == nil }
    }

    func testLeavingDeletedDocumentWithoutChangesOrAfterDiscard() async throws {
        let env = try makeWindowEnvironment("leaveDeleted")
        let (store, shared, win) = (env.store, env.shared, env.win)
        let cleanPath = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "没改过")
        let dirtyPath = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "改过")
        let otherPath = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "另一篇")

        // 没有改动：原件被删后直接离开，不弹框，会话照常清掉
        win.openFile(cleanPath)
        let clean = try XCTUnwrap(win.documentSession(for: cleanPath))
        try await waitUntil { clean.isLoaded }
        let cleanURL = try XCTUnwrap(store.url(for: cleanPath))
        clean.document.onPresentedItemWillBeDeleted?(clean.document.issuePresentedEvent())
        try FileManager.default.removeItem(at: cleanURL)
        await store.rescanAllWorkspacesAsync()
        try await waitUntil { clean.isDetached }
        XCTAssertEqual(clean.detachment, .deletedRemotely)
        win.openFile(otherPath)
        try await waitUntil { win.currentDocument == otherPath }
        XCTAssertNil(win.pendingUnsavedClose)
        try await waitUntil { shared.sessions.session(id: clean.id) == nil }
        XCTAssertTrue(clean.isClosed)
        // 文件操作也不会被一篇没有改动的已删文稿挡住
        try await shared.sessions.withClosedDocuments(at: [cleanPath]) {}

        // 没有改动的已删文稿直接关标签页：不弹框，也不进「最近关闭」
        let closedCleanPath = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "没改过二")
        win.openFile(closedCleanPath, inNewTab: true)
        let closedClean = try XCTUnwrap(win.documentSession(for: closedCleanPath))
        try await waitUntil { closedClean.isLoaded }
        closedClean.document.onPresentedItemWillBeDeleted?(closedClean.document.issuePresentedEvent())
        try FileManager.default.removeItem(at: try XCTUnwrap(store.url(for: closedCleanPath)))
        await store.rescanAllWorkspacesAsync()
        try await waitUntil { closedClean.isDetached }
        let closedCleanTab = win.selectedID
        win.closeTab(closedCleanTab)
        try await waitUntil { !win.tabs.contains { $0.id == closedCleanTab } }
        XCTAssertNil(win.pendingUnsavedClose)
        XCTAssertFalse(win.recentlyClosed.contains { $0.documentPath == closedCleanPath })
        try await waitUntil { shared.sessions.session(id: closedClean.id) == nil }

        // 有改动：关标签页被拦下；选放弃改动后关掉，不进「最近关闭」，也不留副本
        win.openFile(dirtyPath, inNewTab: true)
        let dirty = try XCTUnwrap(win.documentSession(for: dirtyPath))
        try await waitUntil { dirty.isLoaded }
        dirty.applyExternalBatchReplacement("删除前没保存的字。")
        let dirtyURL = try XCTUnwrap(store.url(for: dirtyPath))
        dirty.document.onPresentedItemWillBeDeleted?(dirty.document.issuePresentedEvent())
        try FileManager.default.removeItem(at: dirtyURL)
        await store.rescanAllWorkspacesAsync()
        try await waitUntil { dirty.isDetached }
        let dirtyTab = win.selectedID
        XCTAssertEqual(win.currentDocument, dirtyPath)

        win.closeAllTabs()
        try await waitUntil { win.pendingUnsavedClose != nil }
        XCTAssertEqual(win.pendingUnsavedClose?.path, dirtyPath)
        XCTAssertEqual(win.pendingUnsavedClose?.reason, .deletedRemotely)
        XCTAssertTrue(win.tabs.contains { $0.id == dirtyTab })
        let request = try XCTUnwrap(win.pendingUnsavedClose)
        win.resolveUnsavedClose(request, keepCopy: false)
        try await waitUntil { !win.tabs.contains { $0.id == dirtyTab } }
        XCTAssertTrue(dirty.isClosed)
        XCTAssertFalse(win.recentlyClosed.contains { $0.documentPath == dirtyPath }, "已删的文稿不进「最近关闭」")
        XCTAssertTrue(win.recentlyClosed.contains { $0.documentPath == otherPath }, "一起关掉的其他文稿照常记进「最近关闭」")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirtyURL.path))
        let externalFolder = store.builtInRootURL
        let copies = (try? FileManager.default.contentsOfDirectory(at: externalFolder, includingPropertiesForKeys: nil)) ?? []
        XCTAssertFalse(copies.contains { $0.lastPathComponent.hasPrefix("改过 (未保存的更改 ") })
    }

    func testSwitchTabDuringSaveDoesNotOverwriteNewTab() async throws {
        let env = try makeWindowEnvironment("switchDuringSave")
        let (store, win) = (env.store, env.win)
        let pathA = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "甲")
        let pathB = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "乙")
        let pathC = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "丙")
        let pathD = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "丁")

        win.openFile(pathA)
        let sessionA = try XCTUnwrap(win.documentSession(for: pathA))
        try await waitUntil { sessionA.isLoaded }
        sessionA.applyExternalBatchReplacement("新输入。")
        let firstTab = win.selectedID

        // 同标签换到乙：甲要先存盘（异步）。存盘期间又新开了一个标签页
        win.openFile(pathB)
        XCTAssertTrue(win.isSavingBeforeClose)
        win.newTab(page: .document(pathC), animated: false)
        let secondTab = win.selectedID
        try await waitUntil { !win.isSavingBeforeClose }

        XCTAssertEqual(win.selectedID, secondTab)
        XCTAssertEqual(win.currentDocument, pathC, "存盘回来不能把导航落到后来新开的标签页上")
        XCTAssertEqual(win.tabs.first { $0.id == firstTab }?.documentPath, pathB, "导航落在发起它的那个标签页上")
        XCTAssertEqual(win.tabs.count, 2)
        XCTAssertEqual(try String(contentsOf: try XCTUnwrap(store.url(for: pathA)), encoding: .utf8), "新输入。\n")

        // 导入的文稿有未保存输入时，关页前先存盘确认：标签页在待关队列里的这一拍，再往这个标签页里开别的文稿
        let importedURL = env.outside.appending(path: "外部.md")
        try Data("外部正文。\n".utf8).write(to: importedURL)
        let importedPath = try await store.receiveIncomingFile(url: importedURL)
        win.openFile(importedPath, inNewTab: true)
        let imported = try XCTUnwrap(win.documentSession(for: importedPath))
        try await waitUntil { imported.isLoaded }
        let importedTab = win.selectedID
        XCTAssertEqual(win.currentDocument, importedPath)

        imported.applyExternalBatchReplacement("关页前的输入。")
        win.closeTab(importedTab)
        XCTAssertTrue(win.isSavingBeforeClose)
        win.openFile(pathD)
        try await waitUntil { !win.isSavingBeforeClose }
        XCTAssertFalse(win.tabs.contains { $0.id == importedTab })
        XCTAssertEqual(win.recentlyClosed.first?.documentPath, importedPath, "关掉的是原来那篇导入的文稿，不是后来点开的那篇")
        XCTAssertFalse(win.recentlyClosed.contains { $0.documentPath == pathD })
        XCTAssertFalse(win.tabs.contains { $0.documentPath == pathD })
    }

    // MARK: 审计跟进（1B）：存盘、删除与关页交错时的边界

    /// 这笔存盘一落盘，就把 `deleted` 标成「原件已在别处被删」。
    /// 标的是自己时：存盘成功、没有剩下的改动，但 `flushSaveIfNeeded()` 仍返回 false（原件没了）。
    private func markDeletedWhenSaveLands(of saving: DocumentSession, deleted: DocumentSession) {
        let original = saving.document.onDidSaveToDisk
        saving.document.onDidSaveToDisk = {
            original?()
            deleted.detach(.deletedRemotely)
        }
    }

    /// 离开或关页前的那笔存盘刚落盘，原件就在别处被删了：改动已经存好，不该再弹补救框，也不该挡住文件操作；
    /// 关掉的标签页不进「最近关闭」（重新打开也打不开）。
    func testDeletionRightAfterSaveLandsDoesNotPromptOrBlock() async throws {
        let env = try makeWindowEnvironment("deletedAfterSave")
        let (store, shared, win) = (env.store, env.shared, env.win)
        let folder = WorkspaceStore.defaultWorkspacePath
        let pathA = try await store.createDocument(in: folder, named: "甲")
        let pathB = try await store.createDocument(in: folder, named: "乙")
        let pathC = try await store.createDocument(in: folder, named: "丙")
        let urlA = try XCTUnwrap(store.url(for: pathA))
        let urlB = try XCTUnwrap(store.url(for: pathB))

        // 同标签换文稿
        win.openFile(pathA)
        let sessionA = try XCTUnwrap(win.documentSession(for: pathA))
        try await waitUntil { sessionA.isLoaded }
        sessionA.applyExternalBatchReplacement("甲的新内容。")
        markDeletedWhenSaveLands(of: sessionA, deleted: sessionA)
        win.openFile(pathB)
        try await waitUntil { !win.isSavingBeforeClose && sessionA.detachment == .deletedRemotely }
        XCTAssertNil(win.pendingUnsavedClose, "改动已经存好了，不该再问")
        XCTAssertEqual(win.currentDocument, pathB)
        XCTAssertEqual(try String(contentsOf: urlA, encoding: .utf8), "甲的新内容。\n")

        // 关标签页
        let tabB = win.selectedID
        let sessionB = try XCTUnwrap(win.documentSession(for: pathB))
        try await waitUntil { sessionB.isLoaded }
        sessionB.applyExternalBatchReplacement("乙的新内容。")
        markDeletedWhenSaveLands(of: sessionB, deleted: sessionB)
        win.closeTab(tabB)
        try await waitUntil { !win.isSavingBeforeClose && sessionB.detachment == .deletedRemotely }
        XCTAssertNil(win.pendingUnsavedClose, "改动已经存好了，不该再问")
        XCTAssertFalse(win.tabs.contains { $0.id == tabB })
        XCTAssertFalse(win.recentlyClosed.contains { $0.documentPath == pathB }, "原件已经没了的文稿不进「最近关闭」")
        XCTAssertEqual(try String(contentsOf: urlB, encoding: .utf8), "乙的新内容。\n")

        // 文件操作前关会话
        win.openFile(pathC)
        let sessionC = try XCTUnwrap(win.documentSession(for: pathC))
        try await waitUntil { sessionC.isLoaded }
        sessionC.applyExternalBatchReplacement("丙的新内容。")
        markDeletedWhenSaveLands(of: sessionC, deleted: sessionC)
        try await shared.sessions.withClosedDocuments(at: [pathC]) {}
        XCTAssertEqual(sessionC.detachment, .deletedRemotely)
        XCTAssertTrue(sessionC.isClosed, "没有剩下的改动，直接关掉会话，不挡文件操作")
    }

    /// 离开前要先问（原件已删、还有改动），问之前标签页已经被删除横幅上的「关闭标签页」关掉了：补救框没有对象，不该再弹。
    func testNoPromptForTabClosedWhileLeaving() async throws {
        let env = try makeWindowEnvironment("closedWhileLeaving")
        let (store, win) = (env.store, env.win)
        let folder = WorkspaceStore.defaultWorkspacePath
        let pathA = try await store.createDocument(in: folder, named: "甲")
        let pathB = try await store.createDocument(in: folder, named: "乙")

        win.openFile(pathA)
        let tabA = win.selectedID
        let sessionA = try XCTUnwrap(win.documentSession(for: pathA))
        try await waitUntil { sessionA.isLoaded }
        sessionA.applyExternalBatchReplacement("没保存的内容。")
        sessionA.detach(.deletedRemotely)

        win.openFile(pathB)                  // 发起离开：存盘（这里是直接失败）是异步的
        win.closeDetachedDocumentTab(tabA, sessionID: sessionA.id)    // 用户在横幅上明确放弃，标签页当场关掉
        try await waitUntil { !win.isSavingBeforeClose }
        try await waitUntil { sessionA.isClosed }
        XCTAssertNil(win.pendingUnsavedClose, "标签页已经关了，不该再弹一个没有对象的补救框")
        XCTAssertFalse(win.tabs.contains { $0.id == tabA })
    }

    /// 一次关好几个标签页：前一篇存盘期间，后一篇的原件被删了（它还有没保存的改动）。
    /// 照样拦下来问；放弃之后这篇不进「最近关闭」，前一篇照常进。
    func testDocumentDeletedWhileClosingOthersIsNotRecordedAsRecentlyClosed() async throws {
        let env = try makeWindowEnvironment("deletedWhileClosing")
        let (store, win) = (env.store, env.win)
        let folder = WorkspaceStore.defaultWorkspacePath
        // 存盘按路径排序依次进行：先存的那篇落盘时，后一篇的原件被删
        let pathFirst = try await store.createDocument(in: folder, named: "a先存")
        let pathSecond = try await store.createDocument(in: folder, named: "b后删")

        win.openFile(pathFirst)
        let first = try XCTUnwrap(win.documentSession(for: pathFirst))
        try await waitUntil { first.isLoaded }
        first.applyExternalBatchReplacement("先存的内容。")
        win.newTab(page: .document(pathSecond), animated: false)
        let second = try XCTUnwrap(win.documentSession(for: pathSecond))
        try await waitUntil { second.isLoaded }
        second.applyExternalBatchReplacement("没保存的内容。")
        markDeletedWhenSaveLands(of: first, deleted: second)

        win.closeAllTabs()
        try await waitUntil { win.pendingUnsavedClose != nil }
        let request = try XCTUnwrap(win.pendingUnsavedClose)
        XCTAssertEqual(request.path, pathSecond)
        XCTAssertEqual(request.reason, .deletedRemotely)
        win.resolveUnsavedClose(request, keepCopy: false)
        try await waitUntil { win.tabs.count == 1 && win.currentDocument == nil && !win.isSavingBeforeClose }
        XCTAssertTrue(win.recentlyClosed.contains { $0.documentPath == pathFirst })
        XCTAssertFalse(
            win.recentlyClosed.contains { $0.documentPath == pathSecond },
            "原件已经没了的文稿不进「最近关闭」"
        )
    }

    /// 第一篇已放弃后 SwiftUI 重算页面时，不应从原址借一篇新稿给待关闭的页。
    func testBatchCloseDoesNotReopenTheAlreadyDiscardedPage() async throws {
        let (_, _, store, _, win) = try makeWindowEnvironment("closeTombstone")
        let a = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "a甲")
        let b = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "b乙")
        win.openFile(a)
        let first = try XCTUnwrap(win.documentSession(for: a))
        let firstTab = win.selectedID
        try await waitUntil { first.isLoaded }
        first.hasExternalConflict = true
        win.openFile(b, inNewTab: true)
        let second = try XCTUnwrap(win.documentSession(for: b))
        try await waitUntil { second.isLoaded }
        second.hasExternalConflict = true
        win.closeAllTabs()
        try await waitUntil { win.pendingUnsavedClose?.sessionID == first.id && !win.isSavingBeforeClose }
        win.resolveUnsavedClose(try XCTUnwrap(win.pendingUnsavedClose), keepCopy: false)
        try await waitUntil { win.pendingUnsavedClose?.sessionID == second.id && !win.isSavingBeforeClose }
        XCTAssertTrue(first.isClosed)
        XCTAssertNil(win.documentSession(for: a, tabID: firstTab), "重算原来的标签页不应重新打开它")
        XCTAssertEqual(win.sessionIDByTab[firstTab], first.id)
        win.resolveUnsavedClose(try XCTUnwrap(win.pendingUnsavedClose), keepCopy: false)
        try await waitUntil { win.tabs.count == 1 && win.currentDocument == nil && !win.isSavingBeforeClose }
    }

    /// 保存失败的文稿仍可编辑。弹框批准旧版本后，不得一并放弃新输入。
    func testEditableSaveFailurePromptsAgainAfterNewInput() async throws {
        let (_, _, store, _, win) = try makeWindowEnvironment("rescueAfterTyping")
        let path = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "甲")
        win.openFile(path)
        let draft = try XCTUnwrap(win.documentSession(for: path))
        try await waitUntil { draft.isLoaded }
        draft.applyExternalBatchReplacement("最初的输入")
        draft.document.isWriteBlocked = true
        win.closeTab(win.selectedID)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let initial = try XCTUnwrap(win.pendingUnsavedClose)
        XCTAssertEqual(initial.reason, .saveFailed)
        draft.applyExternalBatchReplacement("补救框出现后的输入")
        win.resolveUnsavedClose(initial, keepCopy: false)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let current = try XCTUnwrap(win.pendingUnsavedClose)
        XCTAssertNotEqual(initial.mutationRevision, current.mutationRevision)
        XCTAssertEqual(draft.currentText, "补救框出现后的输入")
        XCTAssertFalse(draft.isClosed)
        win.cancelDialog(initial.id)
        win.resolveUnsavedClose(initial, keepCopy: false)
        XCTAssertEqual(win.pendingUnsavedClose?.id, current.id, "旧弹窗的回调不能回答或收掉新弹窗")
        win.cancelUnsavedClose()
        draft.document.isWriteBlocked = false
        let saved = await draft.flushSaveIfNeeded()
        XCTAssertTrue(saved)
    }

    /// 确认取消以后，从旧界面重送同一请求不可放弃原稿。
    func testCancelledUnsavedCloseCannotBeConsumed() async throws {
        let (_, _, store, _, win) = try makeWindowEnvironment("cancelRemedy")
        let path = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "甲")
        win.openFile(path)
        let session = try XCTUnwrap(win.documentSession(for: path))
        try await waitUntil { session.isLoaded }
        session.hasExternalConflict = true
        win.closeTab(win.selectedID)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let stale = try XCTUnwrap(win.pendingUnsavedClose)
        win.cancelUnsavedClose()
        win.resolveUnsavedClose(stale, keepCopy: false)
        // 排在补救任务之后，不用计时来碰等待窗口。
        await Task.yield()
        await Task.yield()
        XCTAssertEqual(win.currentDocument, path)
        XCTAssertFalse(session.isClosed)
        XCTAssertNil(win.pendingUnsavedClose)
    }

    private func makeWindowEnvironment(
        _ label: String
    ) throws -> (root: URL, outside: URL, store: WorkspaceStore, shared: SharedAppStore, win: WindowModel) {
        let (root, defaults) = makeIsolatedStorage()
        let docs = root.appending(path: "Documents", directoryHint: .isDirectory)
        let outside = root.appending(path: "Outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: docs)
        let shared = SharedAppStore(store: store, defaults: defaults)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        return (root, outside, store, shared, win)
    }

    private func makeDocument() throws -> (directory: URL, url: URL) {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "审计.md")
        try Data("原文。\n".utf8).write(to: url)
        return (directory, url)
    }

    /// 只把修改时间往后拨，内容不动。
    private func touch(_ url: URL, secondsAhead: TimeInterval) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(secondsAhead)], ofItemAtPath: url.path
        )
    }

    private func openSession(
        _ url: URL,
        path: WorkspacePath = "笔记/审计.md",
        assetSetting: AssetFolderSetting? = .standard,
        onShowToast: @escaping (String) -> Void = { _ in }
    ) async -> DocumentSession {
        let session = makeSession(url, path: path, assetSetting: assetSetting, onShowToast: onShowToast)
        await session.startOpening(snapshot: nil).value
        XCTAssertTrue(session.isLoaded)
        return session
    }

    /// 还没开始打开的会话。
    private func makeSession(
        _ url: URL,
        path: WorkspacePath = "笔记/审计.md",
        assetSetting: AssetFolderSetting? = .standard,
        onShowToast: @escaping (String) -> Void = { _ in }
    ) -> DocumentSession {
        DocumentSession(
            logicalPath: path, fileURL: url,
            preferences: EditorPreferences(), onOpenLink: { _, _, _ in }, onShowToast: onShowToast,
            onSaveError: { XCTFail($0.message) },
            assetFolderSetting: { _ in assetSetting },
            onFilesChanged: {}
        )
    }

    private func replaceDiskText(_ text: String, at url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: url.path)
    }

    /// 本机有没保存的改动时，另一台设备存了不同的内容：进入冲突。
    private func enterConflict(_ session: DocumentSession, url: URL) async throws {
        session.applyExternalBatchReplacement("本机未保存的改动。")
        try replaceDiskText("另一台设备的版本。\n", at: url)
        await session.scheduleExternalModificationCheck().value
        XCTAssertTrue(session.hasExternalConflict)
    }

    /// 用户在冲突里选中的那个版本的内容。模拟器上本地文件没有真的冲突版本（拿当前版本充当的话，
    /// `NSFileVersion.replaceItem` 直接抛 Objective-C 异常），所以放在一个普通文件里，用 `copyContents(of:)` 换进原件。
    private func makeChosenVersionFile(in directory: URL, text: String) throws -> URL {
        let folder = directory.appending(path: "版本", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "所选.md")
        try Data(text.utf8).write(to: file)
        return file
    }

    /// 代替 `NSFileVersion.replaceItem(at:options:)`：把所选版本的内容写进协调写块给的地址。
    private nonisolated static func copyContents(of chosen: URL) -> @Sendable (URL) throws -> Void {
        { target in try Data(contentsOf: chosen).write(to: target, options: .atomic) }
    }

    /// 同上，但写进去的是给定的文字（和所选版本的内容不同）。
    private nonisolated static func writing(_ text: String) -> @Sendable (URL) throws -> Void {
        { target in try Data(text.utf8).write(to: target, options: .atomic) }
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

/// 记下会话弹给用户的提示。
@MainActor
private final class MessageRecorder {
    var messages: [String] = []
}

/// 替系统发起一次重读（文件在别处改了以后 `UIDocument` 自己会这样做），记下做没做完。只发起一次。
@MainActor
private final class SystemReread {
    private let document: MarkdownDocument
    private(set) var started = false
    private(set) var finished: Bool?

    init(_ document: MarkdownDocument) { self.document = document }

    func start() {
        guard !started else { return }
        started = true
        document.revert(toContentsOf: document.fileURL) { success in
            MainActor.assumeIsolated { self.finished = success }
        }
    }
}

/// 冲突副本写出以后第一次有人要读原件、正等着这边让开的时候，做一件事再让开。只做一次。
private final class ReadAfterBackupWaiter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let action: @Sendable () -> Void
    private let lock = NSLock()
    private var fired = false

    init(url: URL, action: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        self.action = action
        super.init()
        presentedItemOperationQueue.maxConcurrentOperationCount = 4
    }

    func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        let folder = presentedItemURL?.deletingLastPathComponent().path ?? ""
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        if names.contains(where: { $0.contains("冲突副本") }), lock.withLock({ defer { fired = true }; return !fired }) {
            action()
        }
        reader(nil)
    }
}

/// 别的对象要写原件、正等着这边让开的时候，做一件事再让开。
private final class WriteWaiter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let action: @Sendable () -> Void

    init(url: URL, action: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        self.action = action
        super.init()
    }

    func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        action()
        writer(nil)
    }
}

/// 冲突处理途中「另一台设备」在关键的那一刻存了一版：作为文件呈现者登记在原件上，
/// 在别的对象协调写入原件之前（`beforeWrite`），或冲突副本已经写出之后的第一次协调读取之前（`beforeReadAfterBackup`），
/// 不经协调直接把原件换成 `text`。只动一次。
private final class DiskInterloper: NSObject, NSFilePresenter, @unchecked Sendable {
    enum Moment {
        case beforeWrite
        case beforeReadAfterBackup
    }

    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let moment: Moment
    private let text: String
    private let lock = NSLock()
    private var fired = false

    init(url: URL, moment: Moment, text: String) {
        presentedItemURL = url
        self.moment = moment
        self.text = text
        super.init()
    }

    var didFire: Bool {
        lock.withLock { fired }
    }

    func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        if moment == .beforeWrite { fire() }
        writer(nil)
    }

    func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        if moment == .beforeReadAfterBackup, backupExists { fire() }
        reader(nil)
    }

    private var backupExists: Bool {
        guard let folder = presentedItemURL?.deletingLastPathComponent() else { return false }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.contains { $0.contains("冲突副本") }
    }

    private func fire() {
        let first = lock.withLock { () -> Bool in
            if fired { return false }
            fired = true
            return true
        }
        guard first, let url = presentedItemURL else { return }
        try? Data(text.utf8).write(to: url, options: .atomic)
    }
}

extension DocumentSessionTests {
    func testReviewBatchConflict() async throws {
        let env = try makeWindowEnvironment("batchConflict")
        let (store, win) = (env.store, env.win)
        let pathA = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "甲")
        let pathB = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "乙")
        win.openFile(pathA)
        let first = try XCTUnwrap(win.documentSession(for: pathA))
        win.newTab(page: .document(pathB), animated: false)
        let second = try XCTUnwrap(win.documentSession(for: pathB))
        try await waitUntil { first.isLoaded && second.isLoaded }
        first.applyExternalBatchReplacement("另一篇在存盘")
        let original = first.document.onDidSaveToDisk
        first.document.onDidSaveToDisk = {
            original?()
            second.hasExternalConflict = true
            win.newTab(animated: false)
        }
        win.closeAllTabs()
        try await waitUntil { !win.isSavingBeforeClose && second.hasExternalConflict }
        XCTAssertEqual(win.pendingUnsavedClose?.path, pathB)
        XCTAssertEqual(win.pendingUnsavedClose?.sessionID, second.id)
        XCTAssertTrue(win.sessions.session(id: second.id) === second)
        XCTAssertTrue(win.tabs.contains { $0.documentPath == pathB })
        let fresh = try XCTUnwrap(win.tabs.first { $0.currentPage == .startPage })
        win.resolveUnsavedClose(try XCTUnwrap(win.pendingUnsavedClose), keepCopy: false)
        try await waitUntil { !win.isSavingBeforeClose && win.tabs.count == 1 }
        XCTAssertEqual(win.selectedID, fresh.id)
        XCTAssertNil(win.sessions.session(id: second.id))
    }
}

extension DocumentSessionTests {
    func testReviewBatchLostText() async throws {
        let env = try makeWindowEnvironment("batchLostText")
        let (store, win) = (env.store, env.win)
        let pathA = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "甲")
        let pathB = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "乙")
        win.openFile(pathA)
        let first = try XCTUnwrap(win.documentSession(for: pathA))
        win.newTab(page: .document(pathB), animated: false)
        let second = try XCTUnwrap(win.documentSession(for: pathB))
        try await waitUntil { first.isLoaded && second.isLoaded }
        first.applyExternalBatchReplacement("另一篇在存盘")
        let original = first.document.onDidSaveToDisk
        first.document.onDidSaveToDisk = {
            original?()
            second.applyExternalBatchReplacement("在另一篇存盘期间输入的文字")
            second.detach(.deletedRemotely)
        }
        win.closeAllTabs()
        try await waitUntil { !win.isSavingBeforeClose && second.isDetached }
        win.shared.handleMemoryWarning()
        XCTAssertEqual(second.currentText, "在另一篇存盘期间输入的文字")
        XCTAssertTrue(second.hasUnsavedChanges)
        XCTAssertEqual(win.pendingUnsavedClose?.path, pathB)
        XCTAssertEqual(win.pendingUnsavedClose?.sessionID, second.id)
        XCTAssertTrue(win.sessions.session(id: second.id) === second)
        XCTAssertTrue(win.tabs.contains { $0.documentPath == pathB })
        XCTAssertFalse(second.isClosed)
    }
}

extension DocumentSessionTests {
    func testReviewUnicodeDisk() async throws {
        let (dir, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: dir) }
        let before = "\u{00E9}\n"
        let after = "e\u{301}\n"
        try Data(before.utf8).write(to: url)
        let session = await openSession(url)
        let editor = session.editorController(for: UUID(), preferences: EditorPreferences())
        editor.loadViewIfNeeded()
        XCTAssertEqual(Array(editor.currentText.utf8), Array(before.utf8))
        XCTAssertFalse(session.hasUnsavedChanges)
        try replaceDiskText(after, at: url)
        await session.scheduleExternalModificationCheck().value
        XCTAssertEqual(Array(editor.currentText.utf8), Array(after.utf8))
        XCTAssertFalse(session.hasUnsavedChanges)
        _ = await session.closeDocument()
        XCTAssertEqual(Array(try Data(contentsOf: url)), Array(after.utf8))
    }
}

extension DocumentSessionTests {
    /// R5审计：外部仅改CRLF或加UTF-8 BOM时判为无变化，后续真实UIDocument协调保存不应触发假冲突。
    func testCoordinatedSaveAfterExternalCRLFChangeSucceedsWithoutFalseConflict() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("第一行\n".utf8).write(to: url)
        let session = await openSession(url)
        try replaceDiskText("第一行\r\n", at: url)
        await session.scheduleExternalModificationCheck().value
        XCTAssertFalse(session.hasExternalConflict)
        session.applyExternalBatchReplacement("第一行\n第二行")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "第一行\n第二行\n")

        // 同时间戳且无通知的BOM变化：协调区指纹不同，重读判无变化后自动同步指纹完成保存。
        session.applyExternalBatchReplacement("第三版")
        let originalDate = try XCTUnwrap(MarkdownDocument.contentModificationDate(of: url))
        try Data("\u{FEFF}第一行\n第二行\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: url.path)
        let savedAfterBOM = await session.flushSaveIfNeeded()
        XCTAssertTrue(savedAfterBOM)
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "第三版\n")
        _ = await session.closeDocument()
    }

    /// R5审计：保留我的版本在协调写入前若磁盘再次变化，应不覆盖外部版本并弹轻提示。
    func testKeepLocalShowsToastWhenDiskChangesDuringCoordinatedWrite() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        var toasts: [String] = []
        let session = DocumentSession(
            logicalPath: "测试.md",
            fileURL: url,
            preferences: EditorPreferences(),
            onOpenLink: { _, _, _ in },
            onShowToast: { toasts.append($0) },
            onSaveError: { _ in },
            assetFolderSetting: { _ in nil },
            onFilesChanged: {}
        )
        await session.startOpening(snapshot: nil).value
        session.applyExternalBatchReplacement("本机版本")
        try replaceDiskText("外部一\n", at: url)
        await session.scheduleExternalModificationCheck().value
        XCTAssertTrue(session.hasExternalConflict)

        let originalDate = try XCTUnwrap(MarkdownDocument.contentModificationDate(of: url))
        let provider = try XCTUnwrap(session.document.textProvider)
        session.document.textProvider = {
            session.document.textProvider = provider
            do {
                try Data("外部二\n".utf8).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: url.path)
            } catch { XCTFail(error.localizedDescription) }
            return provider()
        }
        await session.resolveConflictByKeepingLocal()
        XCTAssertTrue(session.hasExternalConflict)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "外部二\n")
        XCTAssertTrue(
            toasts.contains("磁盘上的文稿刚刚又有更改，未覆盖，请重新选择要保留的版本"),
            "保留我的版本撞上外部更新时应给轻提示，实际：\(toasts)"
        )
        await session.discardAndCloseDocument()
    }

    /// R5审计：同时间戳外部改写使磁盘内容恰好与本机一致（判reloaded未进冲突）时，晚到的.savingError通知不应误报权限错。
    func testLateSavingErrorNotificationAfterSuppressedWriteIsIgnored() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        var saveErrors: [String] = []
        let session = DocumentSession(
            logicalPath: "测试.md",
            fileURL: url,
            preferences: EditorPreferences(),
            onOpenLink: { _, _, _ in },
            onShowToast: { _ in },
            onSaveError: { saveErrors.append($0.message) },
            assetFolderSetting: { _ in nil },
            onFilesChanged: {}
        )
        await session.startOpening(snapshot: nil).value
        session.applyExternalBatchReplacement("同步一致\n")
        let originalDate = try XCTUnwrap(MarkdownDocument.contentModificationDate(of: url))
        let provider = try XCTUnwrap(session.document.textProvider)
        session.document.textProvider = {
            session.document.textProvider = provider
            do {
                try Data("同步一致\n".utf8).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: url.path)
            } catch { XCTFail(error.localizedDescription) }
            return provider()
        }
        _ = await session.flushSaveIfNeeded()
        // 模拟UIDocument在save返回后才发出的状态通知（此前保存因diskChanged主动抛错）。
        NotificationCenter.default.post(name: UIDocument.stateChangedNotification, object: session.document)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(session.lastSaveError)
        XCTAssertTrue(saveErrors.isEmpty, "主动中止写入后的晚到.savingError不应误报权限错")
        _ = await session.closeDocument()
    }
}

extension DocumentSessionTests {
    /// 用测试目录替代已确认的云端工作区，只验证呈现者地址变化期间的写入限制。
    func testPlaceholderMoveStaysPausedUntilOriginalAddressReturns() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url, path: "iCloud://笔记/审计.md")
        session.applyExternalBatchReplacement("保留")
        let hidden = ICloudPlaceholder.placeholderURL(forRealURL: url)
        try await WorkspaceStore.coordinatedMoveItem(from: url, to: hidden) { true }
        try await waitUntil { session.isCheckingExternalRemoval }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(session.document.isWriteBlocked)
        XCTAssertFalse(session.isDetached)
        let paused = await session.flushSaveIfNeeded()
        XCTAssertFalse(paused)
        XCTAssertEqual(try String(contentsOf: hidden, encoding: .utf8), "原文。\n")
        try await WorkspaceStore.coordinatedMoveItem(from: hidden, to: url) { true }
        try await waitUntil { session.canEdit && !session.document.isWriteBlocked }
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "保留\n")
        await session.discardAndCloseDocument()
    }

    func testUnrelatedLocalDotICloudFileDoesNotPreventRemoval() async throws {
        let (directory, url) = try makeDocument()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = await openSession(url)
        let hidden = ICloudPlaceholder.placeholderURL(forRealURL: url)
        try Data("隐藏文件".utf8).write(to: hidden)
        try FileManager.default.removeItem(at: url)
        session.scheduleExternalAbsenceVerification()
        try await waitUntil { session.isDetached }
        XCTAssertEqual(try String(contentsOf: hidden, encoding: .utf8), "隐藏文件")
        await session.discardAndCloseDocument()
    }
}
