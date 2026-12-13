// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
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
        XCTAssertTrue(createdDoc.hasSuffix("/\(fileStem).md"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedFileURL.path))
        XCTAssertTrue(store.isFile(createdDoc))
        XCTAssertEqual(store.workspace(named: WorkspacePath.workspace(of: createdDoc))?.origin, .appDocumentsLooseFiles)

        for invalid in ["Inbox", WorkspaceStore.standaloneWorkspaceName, ".hidden", "a/b"] {
            do {
                _ = try await store.createFolder(at: .appDocumentsRoot, named: invalid)
                XCTFail("根目录不允许创建「\(invalid)」")
            } catch {
                // 预期拒绝非法或保留目录名
            }
        }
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
