// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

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
        let path = await store.registerExternalSingleFile(url: url)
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
        let folder = URL.documentsDirectory.appending(path: WorkspaceStore.standaloneWorkspaceName, directoryHint: .isDirectory)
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
        let firstPath = try XCTUnwrap(editor.onSaveImage?(first, "gif"))
        let secondPath = try XCTUnwrap(editor.onSaveImage?(second, "gif"))

        XCTAssertNotEqual(firstPath, secondPath)
        XCTAssertTrue(secondPath.hasSuffix(".gif"))
        XCTAssertFalse(secondPath.contains(" "))
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: firstPath)), first)
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: secondPath)), second)
        _ = await session.closeDocument()
    }

    private func makeDocument() throws -> (directory: URL, url: URL) {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "审计.md")
        try Data("原文。\n".utf8).write(to: url)
        return (directory, url)
    }

    private func openSession(_ url: URL, path: String = "笔记/审计.md", standalone: Bool = false) async -> DocumentSession {
        let session = DocumentSession(
            logicalPath: path, fileURL: url, isStandaloneFile: standalone,
            preferences: EditorPreferences(), onOpenLink: { _, _ in }, onShowToast: { _ in },
            onSaveError: { XCTFail($0) }
        )
        await session.startOpening(snapshot: nil).value
        XCTAssertTrue(session.isLoaded)
        return session
    }

    private func replaceDiskText(_ text: String, at url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: url.path)
    }
}
