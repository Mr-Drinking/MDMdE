// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 等待之后的复核和失败路径，跑的是App使用的会话和会话池。改动保存或关闭的顺序后，这些用例必须照样通过。
@available(macOS 14, iOS 17, *)
extension SessionTimingTests {
    @MainActor
    private final class Flag {
        var raised = false
    }

    private func waitUntilHeld(_ files: MemoryFileSystem, count: Int = 1) async {
        for _ in 0..<1000 where files.heldCount < count { await Task.yield() }
        XCTAssertEqual(files.heldCount, count, "操作没有走到协调区")
    }

    func obtain(_ w: World, path: String, url: URL) throws -> DocumentSessionCore {
        try XCTUnwrap(w.pool.obtain(path: path, fileURL: url, reuse: { _ in }) {
            DocumentSessionCore(
                logicalPath: path, document: MemoryDocument(fileURL: url, files: w.files), files: w.files,
                clock: w.files.clock
            )
        })
    }

    // MARK: - 等待后的复核

    /// 保存前先比对磁盘：别处改过、本机又有改动，进冲突，不覆盖。
    func testSaveAfterUnseenExternalChangeEntersConflict() async throws {
        let w = World()
        let draft = try await w.open("先比对")
        draft.applyExternalBatchReplacement("本机的输入")
        w.files.deliveryDelays = [[]]
        w.files.writeExternally("另一处的修改", at: draft.fileURL)
        let saved = await draft.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertTrue(draft.hasExternalConflict)
        XCTAssertEqual(draft.unsavedCloseReason, .conflict(hasLocalChanges: true))
        XCTAssertEqual(w.files.text(at: draft.fileURL), "另一处的修改")
        XCTAssertEqual(draft.currentText, "本机的输入")
    }

    /// 关页等保存时才到的冲突挡下关闭。由保存循环拦下，不需要在调用方重查。
    func testConflictArrivingWhileCloseWaitsForSaveKeepsSession() async throws {
        let w = World()
        let draft = try await w.open("关页时冲突")
        let document = try XCTUnwrap(draft.backing as? MemoryDocument)
        draft.applyExternalBatchReplacement("关页前的输入")
        let armed = Flag()
        armed.raised = true
        w.files.changeObservers.append { _ in
            guard armed.raised else { return }
            armed.raised = false
            document.inConflict = true
            draft.documentStateChanged(inConflict: true, savingError: false)
        }
        let closed = await draft.closeDocument()
        XCTAssertFalse(closed)
        XCTAssertFalse(draft.isClosed)
        XCTAssertTrue(draft.hasExternalConflict)
        XCTAssertTrue(w.pool.session(id: draft.id) === draft)
        XCTAssertEqual(draft.currentText, "关页前的输入")
    }

    /// R6：文件操作关闭目录内文稿期间，乙在外部被移进这个目录。乙不跟随外部移动，
    /// 而是永久锁写并进入已移走状态；乙绝不会写入目录内的新地址，目录操作不再被乙的旧会话挡住。
    func testFileOperationRechecksDocumentsThatMovedInWhileClosing() async throws {
        let w = World()
        let inside = try await w.open("目录/甲")
        let outside = try await w.open("乙", text: "乙\n")
        inside.applyExternalBatchReplacement("甲的改动")
        outside.applyExternalBatchReplacement("乙的未存改动")
        let performed = Flag()
        let barrier = w.files.suspendCoordination()
        let operation = try await barrier.start {
            try await w.pool.withClosedDocuments(at: ["目录"]) { performed.raised = true }
        }
        // 甲的保存停在协调区外时，乙在「文件」App里被移进这个文件夹
        let movedIntoFolder = URL(fileURLWithPath: "/local/目录/乙.md")
        try await w.files.move(from: outside.fileURL, to: movedIntoFolder)
        await w.files.clock.advance(by: 0)
        XCTAssertTrue(outside.backing.isWriteBlocked)
        XCTAssertNil(w.pool.existingSession(for: "乙.md"))
        barrier.release()
        try await operation.value
        XCTAssertTrue(performed.raised)
        XCTAssertTrue(inside.isClosed)
        XCTAssertEqual(w.files.text(at: inside.fileURL), "甲的改动\n")
        await w.files.clock.advance(by: 150)
        XCTAssertEqual(outside.detachment, .deletedRemotely)
        XCTAssertEqual(outside.movedToURL, movedIntoFolder)
        XCTAssertEqual(outside.currentText, "乙的未存改动")
        XCTAssertEqual(w.files.text(at: movedIntoFolder), "乙\n", "乙的旧会话绝不往新地址写入")
    }

    func testUnreadableOriginalAtWrite() async throws {
        let w = World()
        let draft = try await w.open("读不出")
        draft.applyExternalBatchReplacement("本机的输入")
        let barrier = w.files.suspendCoordination()
        let save = try await barrier.start { await draft.flushSaveIfNeeded() }
        w.files.readFailure = .permissionDenied
        barrier.release()
        let saved = try await save.value
        XCTAssertFalse(saved)
        XCTAssertTrue(draft.hasUnsavedChanges)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
        XCTAssertNil(draft.backing.lastSavedContents.text.revision)
    }

    /// 原件在保存前比对之后、真正取得写入权之前又变了。
    func testExternalChangeWhileSaveWaitsForCoordinationIsNotOverwritten() async throws {
        let w = World()
        let draft = try await w.open("等协调时被改")
        draft.applyExternalBatchReplacement("本机的输入")
        w.files.holdCoordination()
        let save = Task { await draft.flushSaveIfNeeded() }
        await waitUntilHeld(w.files)
        w.files.writeExternally("另一处的修改", at: draft.fileURL)
        w.files.releaseCoordination()
        let saved = await save.value
        XCTAssertEqual(draft.currentText, "本机的输入")
        XCTAssertEqual(w.files.text(at: draft.fileURL), "另一处的修改")
        XCTAssertFalse(saved)
        XCTAssertTrue(draft.hasExternalConflict)
    }

    // MARK: - 失败情况表里只靠测试替身自测的几行，在会话上再测一遍

    /// 读不出：iCloud占位符没下载时打不开，不当成空文稿，关闭时也不写。
    func testUnreadablePlaceholderIsNeverSavedAsEmpty() async throws {
        let w = World()
        let url = URL(fileURLWithPath: "/cloud/占位.md")
        w.files.install("云端正文", at: url, placeholder: true)
        let session = try obtain(w, path: "iCloud:占位.md", url: url)
        await session.waitForOpening()
        XCTAssertFalse(session.isLoaded)
        XCTAssertNotNil(session.loadError)
        session.applyExternalBatchReplacement("不该写进去")
        XCTAssertFalse(session.hasUnsavedChanges)
        let flushed = await session.flushSaveIfNeeded()
        let closed = await session.closeDocument()
        XCTAssertTrue(flushed)
        XCTAssertTrue(closed)
        XCTAssertEqual(w.files.history(at: url), [.external("云端正文")])
        let info = try await w.files.info(at: url)
        XCTAssertTrue(info.isPlaceholder)
    }

    /// 写到一半被打断：不算已保存，原件是上一版，改动和错误提示都留着；之后能重存。
    func testInterruptedSaveIsNotRecordedAsSaved() async throws {
        let w = World()
        let draft = try await w.open("中断")
        draft.applyExternalBatchReplacement("新的字")
        w.files.writeFailure = .interrupted
        let saved = await draft.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "原文\n")
        XCTAssertTrue(draft.hasUnsavedChanges)
        XCTAssertNotNil(draft.lastSaveError)
        w.files.writeFailure = nil
        let retried = await draft.flushSaveIfNeeded()
        XCTAssertTrue(retried)
        XCTAssertEqual(w.files.text(at: draft.fileURL), "新的字\n")
        XCTAssertFalse(draft.hasUnsavedChanges)
        XCTAssertNil(draft.lastSaveError)
    }

    /// 两步之间失败：文稿已存好关掉，改名失败。原件留在原处、是存好的那一版，路径不再被占，能重新打开。
    func testRenameFailureAfterClosingKeepsSavedOriginal() async throws {
        let w = World()
        let draft = try await w.open("改名")
        let original = draft.fileURL
        let target = URL(fileURLWithPath: "/local/新名.md")
        draft.applyExternalBatchReplacement("改名前的字")
        w.files.moveFailure = .permissionDenied
        do {
            try await w.pool.withClosedDocuments(at: [draft.logicalPath]) {
                try await w.files.move(from: original, to: target)
            }
            XCTFail("改名应失败")
        } catch {
            XCTAssertEqual(error as? MemoryFileSystem.Failure, .permissionDenied)
        }
        XCTAssertTrue(draft.isClosed)
        XCTAssertNil(w.pool.session(id: draft.id))
        XCTAssertFalse(w.pool.isBusy(draft.logicalPath))
        XCTAssertEqual(w.files.text(at: original), "改名前的字\n")
        XCTAssertFalse(w.files.fileExists(at: target))
        let reopened = try obtain(w, path: draft.logicalPath, url: original)
        await reopened.waitForOpening()
        XCTAssertEqual(reopened.currentText, "改名前的字\n")
    }
}
