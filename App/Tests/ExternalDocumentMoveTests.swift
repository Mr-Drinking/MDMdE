// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// R6：外部改名、移动、删除不再跟随，旧页停在「已移走」/「原文件不可用」并永久锁写，
/// 经 100ms 核对避免原子写入误报；仅大小写/NFC 变化、iCloud 占位符与不可达不误判。
@MainActor
final class ExternalDocumentMoveTests: XCTestCase {

    // MARK: - 外部改名、移动与「打开新位置」

    func testExternalRenameAndMoveDetachOldTabAndOfferNewLocation() async throws {
        let app = try makeApp()
        let (store, shared, first, second) = (app.store, app.shared, app.first, app.second)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        first.openFile(doc)
        let session = try await loadedSession(doc, in: first)
        second.openFile(doc)
        XCTAssertTrue(second.documentSession(for: doc) === session)
        session.applyExternalBatchReplacement("移走前的未保存内容\n")
        let oldTabID = first.selectedID

        let subfolder = try await store.createFolder(in: folder, named: "归档")
        let movedURL = try XCTUnwrap(store.url(for: subfolder)).appending(path: "甲改名.md")
        try await coordinatedMove(originalURL, to: movedURL)
        try await waitUntil { session.isDetached }
        await store.rescanAllWorkspacesAsync()

        XCTAssertEqual(session.detachment, .deletedRemotely)
        XCTAssertEqual(session.movedToURL?.standardizedFileURL, movedURL.standardizedFileURL)
        XCTAssertEqual(first.currentDocument, doc, "旧标签页停留在原页")
        XCTAssertEqual(second.currentDocument, doc)
        XCTAssertTrue(session.document.isWriteBlocked)
        XCTAssertNil(shared.sessions.existingSession(for: doc), "旧路径已解绑")
        let savedMoved = await session.flushSaveIfNeeded()
        XCTAssertFalse(savedMoved)
        XCTAssertEqual(try String(contentsOf: movedURL, encoding: .utf8), "# 甲\n\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))

        let newPath = try XCTUnwrap(first.movedLocationPath(for: session))
        XCTAssertEqual(newPath, "\(subfolder)/甲改名.md")

        // 旧会话有未保留改动：打开新位置必须新开标签页，保留旧稿与另存入口
        first.openMovedDocument(from: oldTabID, sessionID: session.id)
        XCTAssertEqual(first.tabs.count, 2)
        XCTAssertEqual(first.currentDocument, newPath)
        let fresh = try await loadedSession(newPath, in: first)
        XCTAssertNotEqual(fresh.id, session.id)
        XCTAssertEqual(fresh.currentText, "# 甲\n\n")
        XCTAssertEqual(session.currentText, "移走前的未保存内容\n")
        XCTAssertTrue(first.tabs.contains { $0.id == oldTabID && first.existingSession(for: $0) === session })
        await session.discardAndCloseDocument()
    }

    /// 回归：外部移动回调后、100ms 核对完成前的窗口期内，原路径槽位已解绑但 `store.url(for:)` 尚未重扫；
    /// 此时界面再次向 `documentSession(for:tabID:)` 取会话时必须继续返回原会话，绝不新建幽灵会话或覆盖绑定。
    func testQueryingTabSessionDuringPendingExternalMoveKeepsOriginalSession() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "窗口期")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        let movedURL = originalURL.deletingLastPathComponent().appending(path: "窗口期移走.md")
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        let tabID = win.selectedID

        session.document.deliverPresentedMove(from: originalURL, to: movedURL, sequence: session.document.issuePresentedEvent())
        XCTAssertTrue(session.isPendingExternalMoveDetach)
        XCTAssertFalse(session.isDetached)
        XCTAssertNil(shared.sessions.existingSession(for: doc), "原路径槽位应已立即解绑")
        XCTAssertNotNil(store.url(for: doc), "模拟尚未重扫时索引仍保留旧地址")

        let during = win.documentSession(for: doc, tabID: tabID)
        XCTAssertTrue(during === session, "100ms 核对期内必须继续返回原会话，不得新建幽灵会话")
        XCTAssertEqual(win.sessionIDByTab[tabID], session.id)
        XCTAssertEqual(shared.sessions.allSessionPaths().count, 1)

        try await waitUntil { session.isDetached }
        XCTAssertTrue(win.documentSession(for: doc, tabID: tabID) === session)
        await session.discardAndCloseDocument()
    }

    func testOpenMovedDocumentSwitchesToExistingPreviewTabWithoutDuplicating() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let doc = try await store.createDocument(in: folder, named: "切换")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        let oldTabID = win.selectedID

        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "切换新名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        try await waitUntil { session.isDetached }
        await store.rescanAllWorkspacesAsync()

        let newPath = "\(folder)/切换新名.md"
        win.openFile(newPath, display: .preview, inNewTab: true)
        let previewTabID = win.selectedID
        XCTAssertNotEqual(previewTabID, oldTabID)

        win.selectTab(oldTabID, animated: false)
        win.openMovedDocument(from: oldTabID, sessionID: session.id)
        XCTAssertEqual(win.selectedID, previewTabID, "新位置已在仅预览标签页打开时直接切换过去")
        XCTAssertEqual(win.tabs.count, 2)
        await session.discardAndCloseDocument()
    }

    func testOpenMovedDocumentReplacesCleanDetachedTabInPlace() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "干净")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        let tabID = win.selectedID

        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "干净新名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        try await waitUntil { session.isDetached }
        await store.rescanAllWorkspacesAsync()

        let newPath = "\(folder)/干净新名.md"
        win.openMovedDocument(from: tabID, sessionID: session.id)
        try await waitUntil { win.currentDocument == newPath && shared.sessions.session(id: session.id) == nil }
        XCTAssertEqual(win.tabs.count, 1)
        let fresh = try await loadedSession(newPath, in: win)
        XCTAssertNotEqual(fresh.id, session.id)
    }

    func testMovedOutOfWorkspacesDetachesAndHidesNewLocationButton() async throws {
        let app = try makeApp()
        let (store, first) = (app.store, app.first)
        let doc = try await store.createDocument(in: folder, named: "乙")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        first.openFile(doc)
        let session = try await loadedSession(doc, in: first)
        session.applyExternalBatchReplacement("挪走前打的字。\n")

        let outside = app.root.appending(path: "别处", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let movedURL = outside.appending(path: "乙.md")
        try await coordinatedMove(originalURL, to: movedURL)
        try await waitUntil { session.isDetached }
        await store.rescanAllWorkspacesAsync()

        XCTAssertEqual(session.detachment, .deletedRemotely)
        XCTAssertNil(first.movedLocationPath(for: session), "新地址不在任何工作区里，不显示「打开新位置」")
        XCTAssertEqual(first.currentDocument, doc)
        XCTAssertTrue(first.documentSession(for: doc) === session)
        XCTAssertEqual(session.currentText, "挪走前打的字。\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        await session.discardAndCloseDocument()
    }

    func testMoveAwayAndMoveBackNeverReattaches() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "往返")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        let awayURL = originalURL.deletingLastPathComponent().appending(path: "暂走.md")
        win.openFile(doc)
        let old = try await loadedSession(doc, in: win)
        old.applyExternalBatchReplacement("旧稿文字\n")

        try await coordinatedMove(originalURL, to: awayURL)
        try await waitUntil { !old.document.documentState.contains(.editingDisabled) }
        try await coordinatedMove(awayURL, to: originalURL)
        try await waitUntil { old.isDetached }
        await store.rescanAllWorkspacesAsync()

        XCTAssertEqual(old.detachment, .deletedRemotely)
        XCTAssertTrue(old.document.isWriteBlocked)
        XCTAssertNil(shared.sessions.existingSession(for: doc))
        win.openFile(doc, inNewTab: true)
        let fresh = try await loadedSession(doc, in: win)
        XCTAssertNotEqual(fresh.id, old.id)
        XCTAssertEqual(fresh.currentText, "# 往返\n\n")
        XCTAssertEqual(old.currentText, "旧稿文字\n")
        await old.discardAndCloseDocument()
    }

    func testTrashMoveDetachesImmediatelyWithoutNewLocation() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let doc = try await store.createDocument(in: folder, named: "废纸篓")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        let trash = app.root.appending(path: ".Trash/废纸篓.md")
        try FileManager.default.createDirectory(at: trash.deletingLastPathComponent(), withIntermediateDirectories: true)
        session.document.deliverPresentedMove(from: originalURL, to: trash, sequence: session.document.issuePresentedEvent())
        XCTAssertEqual(session.detachment, .deletedRemotely)
        XCTAssertNil(session.movedToURL)
        XCTAssertNil(win.movedLocationPath(for: session))
        await session.discardAndCloseDocument()
    }

    // MARK: - 原子写入、大小写/NFC 与父目录删除实测

    func testAtomicWriteAndReplaceItemAtDoNotDetach() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let doc = try await store.createDocument(in: folder, named: "原子写")
        let url = try XCTUnwrap(store.url(for: doc))
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)

        // 1. Data.write(.atomic) 同内容
        try Data("# 原子写\n\n".utf8).write(to: url, options: .atomic)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(session.isDetached, "Data.write(.atomic) 同内容不得误判已移走")

        // 2. Data.write(.atomic) 新内容（干净会话自动重载）
        try Data("# 原子写\n\n外部原子更新。\n".utf8).write(to: url, options: .atomic)
        try await waitUntil { session.currentText.contains("外部原子更新。") }
        XCTAssertFalse(session.isDetached)

        // 3. FileManager.replaceItemAt 脏会话进冲突而不是断开
        try await waitUntil { session.canEdit }
        session.applyExternalBatchReplacement("本机草稿\n")
        XCTAssertEqual(session.currentText, "本机草稿\n", "确认草稿已进入会话后再发起 replaceItemAt")
        let temp = url.deletingLastPathComponent().appending(path: "replace-tmp-\(UUID().uuidString).md")
        try Data("# 原子写\n\nreplaceItemAt新文。\n".utf8).write(to: temp)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        try await Task.sleep(for: .milliseconds(250))
        await session.checkExternalModification(force: true)
        XCTAssertFalse(session.isDetached, "replaceItemAt 不得误判已移走")
        XCTAssertTrue(session.hasExternalConflict)
        XCTAssertEqual(session.currentText, "本机草稿\n")
        await session.discardAndCloseDocument()
    }

    func testCaseOnlyAndNFCOnlyExternalRenamesKeepSessionAttached() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let doc = try await store.createDocument(in: folder, named: "cafe.md")
        let url = try XCTUnwrap(store.url(for: doc))
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        session.applyExternalBatchReplacement("大小写改名不断开\n")

        let upperURL = url.deletingLastPathComponent().appending(path: "CAFE.md")
        try await coordinatedMove(url, to: upperURL, isCaseOnly: true)
        try await waitUntil { session.logicalPath == "\(folder)/CAFE.md" }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(session.isDetached, "仅大小写变化不断开")
        XCTAssertFalse(session.document.isWriteBlocked)
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: upperURL, encoding: .utf8), "大小写改名不断开\n")
    }

    func testParentFolderDeletedExternallyDetachesOpenChildViaChannel() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let sub = try await store.createFolder(in: folder, named: "将被删")
        let doc = try await store.createDocument(in: sub, named: "子文稿")
        let subURL = try XCTUnwrap(store.url(for: sub))
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        session.applyExternalBatchReplacement("文件夹删除前的改动\n")

        // 模拟外部直接删除父目录（不逐个发子文件回调），重扫差分经统一通道断开子会话
        try FileManager.default.removeItem(at: subURL)
        await store.rescanAllWorkspacesAsync()
        try await waitUntil { session.isDetached }
        XCTAssertEqual(session.detachment, .deletedRemotely)
        XCTAssertEqual(session.currentText, "文件夹删除前的改动\n")
        let savedChild = await session.flushSaveIfNeeded()
        XCTAssertFalse(savedChild)
        XCTAssertFalse(FileManager.default.fileExists(atPath: subURL.path))
        await session.discardAndCloseDocument()
    }

    func testInternalRenameClosesOriginalAndDoesNotTriggerDetachedBanner() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "内部改名")
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        let oldFav = doc
        shared.toggleFavorite(oldFav)
        XCTAssertTrue(shared.isFavorite(oldFav))

        win.rename(path: doc, to: "内部新名.md")
        let renamed = "\(folder)/内部新名.md"
        try await waitUntil { win.currentDocument == renamed && shared.isFavorite(renamed) }
        XCTAssertFalse(session.isDetached)
        XCTAssertFalse(shared.isFavorite(oldFav))
    }

    func testVolumeCaseSensitivityProbeReturnsBoolOnSimulator() throws {
        let app = try makeApp()
        let result = WorkspaceStore.volumeSupportsCaseSensitiveNames(at: app.store.documentsDirectoryURL)
        XCTAssertNotNil(result, "模拟器本机卷应能读出 volumeSupportsCaseSensitiveNamesKey")
    }

    // MARK: - 审查04 / 审查12（R6重写）

    /// 审查04：甲移出后旧页停在补救框，乙被搬进甲的原路径。甲保持断开只读并可另存，乙完全独立且不被补救框误关。
    func testReviewReusingMovedPath() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let a = try await store.createDocument(in: folder, named: "甲")
        let b = try await store.createDocument(in: folder, named: "乙")
        let oldURL = try XCTUnwrap(store.url(for: a))
        let outside = app.root.appending(path: "移出去.md")
        win.openFile(a)
        let old = try await loadedSession(a, in: win)
        let oldTab = win.selectedID
        win.openFile(b, inNewTab: true)
        let incoming = try await loadedSession(b, in: win)
        let incomingTab = win.selectedID
        old.applyExternalBatchReplacement("甲的改动")
        try await coordinatedMove(oldURL, to: outside)
        try await waitUntil { old.isDetached }
        XCTAssertNil(shared.sessions.existingSession(for: a), "断开的会话立刻退出路径槽位")
        win.closeTab(oldTab)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let prompt = try XCTUnwrap(win.pendingUnsavedClose)

        try await coordinatedMove(incoming.fileURL, to: oldURL)
        try await waitUntil { incoming.isDetached }
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(incoming.detachment, .deletedRemotely)
        XCTAssertNil(shared.sessions.existingSession(for: a))

        win.openFile(a, inNewTab: true)
        let replacement = try await loadedSession(a, in: win)
        let replacementTab = win.selectedID
        XCTAssertNotEqual(replacement.id, old.id)
        XCTAssertNotEqual(replacement.id, incoming.id)
        XCTAssertEqual(replacement.currentText, "# 乙\n\n")

        win.resolveUnsavedClose(prompt, keepCopy: true)
        try await waitUntil { !win.tabs.contains { $0.id == oldTab } }
        XCTAssertTrue(old.isClosed)
        XCTAssertFalse(replacement.isClosed)
        XCTAssertTrue(win.documentSession(for: a, tabID: replacementTab) === replacement)
        XCTAssertTrue(win.tabs.contains { $0.id == incomingTab })
        let copies = try FileManager.default.contentsOfDirectory(at: store.localCopyDestination.folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("未保存的更改") }
        XCTAssertEqual(try copies.map { try String(contentsOf: $0, encoding: .utf8) }, ["甲的改动\n"])
        await incoming.discardAndCloseDocument()
    }

    /// 审查12（R6重写）：外部移动不再把冲突稿迁到新路径；新目录与新路径立即可操作，旧稿保持断开。
    func testReviewMovingConflictProtectsNewPath() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let from = try await store.createFolder(in: folder, named: "旧")
        let to = try await store.createFolder(in: folder, named: "新")
        let path = try await store.createDocument(in: from, named: "甲")
        let next = "\(to)/乙.md"
        let before = try XCTUnwrap(store.url(for: path))
        let after = try XCTUnwrap(store.url(for: to)).appending(path: "乙.md")
        win.openFile(path)
        let draft = try await loadedSession(path, in: win)
        draft.hasExternalConflict = true

        try await coordinatedMove(before, to: after)
        try await waitUntil { draft.isDetached }
        await store.rescanAllWorkspacesAsync()

        XCTAssertNil(shared.sessions.existingSession(for: next), "外部移动不跟随，新路径没有绑定旧冲突稿")
        XCTAssertEqual(draft.movedToURL?.standardizedFileURL, after.standardizedFileURL)
        try await win.prepareForTransfer(next, expectedURL: after)
        var entered = false
        try await shared.sessions.withClosedDocuments(at: [to, next]) { entered = true }
        XCTAssertTrue(entered)
        await draft.discardAndCloseDocument()
    }

    // MARK: - 既有隔离与保底用例（保留）

    func testNewFileAtDetachedPathOpensIndependentlyAndPrunesByIdentity() async throws {
        let app = try makeApp()
        let (store, shared, first, second) = (app.store, app.shared, app.first, app.second)
        let path = try await store.createDocument(in: folder, named: "旧稿")
        first.openFile(path)
        let old = try await loadedSession(path, in: first)
        let oldTab = first.selectedID
        old.applyExternalBatchReplacement("仅在旧会话中的文字")
        old.markDeletedRemotely()
        try Data("新原件\n".utf8).write(to: old.fileURL, options: .atomic)
        await store.rescanAllWorkspacesAsync()
        second.openFile(path)
        let fresh = try await loadedSession(path, in: second)
        XCTAssertFalse(fresh === old)
        XCTAssertEqual(fresh.currentText, "新原件\n")
        first.openFile(path, inNewTab: true)
        XCTAssertNotEqual(first.selectedID, oldTab)
        XCTAssertTrue(first.documentSession(for: path) === fresh)
        guard fresh !== old else { return }
        first.selectTab(oldTab, animated: false)
        let previousIDs = Set(first.tabs.map(\.id))
        first.duplicateTab(oldTab)
        let copy = try XCTUnwrap(first.tabs.first { !previousIDs.contains($0.id) })
        first.closeDetachedDocumentTab(oldTab, sessionID: fresh.id)
        XCTAssertTrue(first.tabs.contains { $0.id == oldTab }, "同名新稿的回调不能关掉断开的旧页")
        first.closeDetachedDocumentTab(oldTab, sessionID: old.id)
        first.selectTab(copy.id, animated: false)
        try await settle()
        XCTAssertTrue(first.documentSession(for: path) === old)
        first.closeDetachedDocumentTab(copy.id, sessionID: old.id)
        try await waitUntil { old.isClosed }
        XCTAssertFalse(fresh.isClosed)
        XCTAssertTrue(shared.sessions.existingSession(for: path) === fresh)
        XCTAssertEqual(try String(contentsOf: old.fileURL, encoding: .utf8), "新原件\n")
    }

    func testDiscardAsksAgainAfterANewerEdit() async throws {
        let app = try makeApp()
        let win = app.first
        let path = try await app.store.createDocument(in: folder, named: "甲")
        win.openFile(path)
        let session = try await loadedSession(path, in: win)
        session.applyExternalBatchReplacement("初稿")
        session.markDeletedRemotely()
        win.closeTab(win.selectedID)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let first = try XCTUnwrap(win.pendingUnsavedClose)
        appendTextWithoutKeyboard("后来改过的字", to: session, in: win)
        await letEditorReportEdits()
        win.resolveUnsavedClose(first, keepCopy: false)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let next = try XCTUnwrap(win.pendingUnsavedClose)
        XCTAssertEqual(next.sessionID, first.sessionID)
        XCTAssertNotEqual(next.mutationRevision, first.mutationRevision)
        XCTAssertEqual(session.currentText, "初稿后来改过的字")
        XCTAssertFalse(session.isClosed)
        win.resolveUnsavedClose(next, keepCopy: false)
        try await waitUntil { session.isClosed }
    }

    func testSearchShareAndOpenBlockingTargetTheRightSameNamedPage() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let a = try await store.createDocument(in: folder, named: "甲")
        let b = try await store.createDocument(in: folder, named: "乙")
        let source = try XCTUnwrap(store.url(for: a))
        win.openFile(a)
        let original = try await loadedSession(a, in: win)
        let oldTabID = win.selectedID
        original.applyExternalBatchReplacement("旧页的稿")
        original.markDeletedRemotely()
        let opener = win.currentTab
        try Data("替代稿\n".utf8).write(to: source, options: .atomic)
        await store.rescanAllWorkspacesAsync()
        XCTAssertNil(win.shareableDocumentURL(for: a, tabID: oldTabID, sessionID: original.id))
        win.openFile(b, inNewTab: true)
        let bSession = try await loadedSession(b, in: win)
        XCTAssertEqual(win.previousTrailOpener?.id, opener.id)
        XCTAssertEqual(win.trailDocumentText(a, opener: opener), "旧页的稿")
        bSession.hasExternalConflict = true
        win.openFile(a, atOneBasedLine: 7)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        XCTAssertEqual(original.liveTopLine(for: win.windowID), 0)
        win.resolveUnsavedClose(try XCTUnwrap(win.pendingUnsavedClose), keepCopy: false)
        try await waitUntil { win.currentDocument == a }
        let replacement = try await loadedSession(a, in: win)
        let newID = win.selectedID
        XCTAssertNotEqual(replacement.id, original.id)
        XCTAssertEqual(replacement.currentText, "替代稿\n")
        XCTAssertEqual(replacement.liveTopLine(for: win.windowID), 6)
        XCTAssertEqual(win.shareableDocumentURL(for: a, tabID: newID, sessionID: replacement.id), source)
        win.closeDetachedDocumentTab(oldTabID, sessionID: original.id)
        try await waitUntil { shared.sessions.session(id: original.id) == nil }
        win.newTab(animated: false)
        win.openBlockingDocument(a, sessionID: original.id)
        XCTAssertEqual(win.currentPage, .startPage)
        XCTAssertEqual(win.toastMessage, "挡住操作的文稿已经关闭。")
    }

    func testRenamingReplacementDoesNotCloseTheDetachedPage() async throws {
        let app = try makeApp()
        let (store, first, second) = (app.store, app.first, app.second)
        let path = try await store.createDocument(in: folder, named: "同名")
        first.openFile(path)
        let original = try await loadedSession(path, in: first)
        original.applyExternalBatchReplacement("甲的输入")
        let url = original.fileURL
        try await coordinatedMove(url, to: app.root.appending(path: "移出.md"))
        try await waitUntil { original.isDetached }
        let saved = await first.saveLocalCopy(of: original, beforeLeaving: false)
        XCTAssertTrue(saved)
        try Data("乙的原文\n".utf8).write(to: url)
        await store.rescanAllWorkspacesAsync()
        second.openFile(path)
        let incoming = try await loadedSession(path, in: second)
        XCTAssertNotEqual(incoming.id, original.id)
        second.rename(path: path, to: "新名字.md")
        let renamed = "\(folder)/新名字.md"
        try await waitUntil { second.currentDocument == renamed || second.pendingErrorAlert != nil }
        XCTAssertNil(second.pendingErrorAlert)
        XCTAssertEqual(first.currentDocument, path)
        XCTAssertTrue(first.existingSession(for: first.currentTab) === original)
        XCTAssertFalse(original.isClosed)
        XCTAssertEqual(original.currentText, "甲的输入")
        let fresh = try await loadedSession(renamed, in: second)
        XCTAssertEqual(fresh.currentText, "乙的原文\n")
    }

    func testPruningCannotDiscardAnUnclaimedDetachedDraft() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let path = try await store.createDocument(in: folder, named: "缓存")
        let draft = try await loadedSession(path, in: win)
        draft.applyExternalBatchReplacement("尚未另存")
        draft.markDeletedRemotely()
        shared.pruneAllUnusedSessions()
        try await settle()
        XCTAssertTrue(shared.sessions.session(id: draft.id) === draft)
        XCTAssertNil(shared.sessions.existingSession(for: path))
        win.openBlockingDocument(path, sessionID: draft.id)
        XCTAssertTrue(win.existingSession(for: win.currentTab) === draft)
        XCTAssertEqual(win.currentText(of: path), "尚未另存")
    }

    func testDuplicatingAnOpenDocumentRebindsItsOtherTabs() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "复制源")
        win.openFile(doc)
        let closed = try await loadedSession(doc, in: win)
        let editTab = win.selectedID
        win.showPreview(.newTab, allowsSplit: false)
        let previewTab = win.selectedID
        XCTAssertNotEqual(previewTab, editTab)
        XCTAssertTrue(win.documentSession(for: doc, tabID: previewTab) === closed)
        win.selectTab(editTab, animated: false)
        win.duplicate(path: doc)
        try await waitUntil { shared.sessions.session(id: closed.id) == nil }
        let reopened = try XCTUnwrap(win.documentSession(for: doc, tabID: editTab))
        XCTAssertNotEqual(reopened.id, closed.id)
        let preview = try XCTUnwrap(win.tabs.first { $0.id == previewTab })
        XCTAssertTrue(win.existingSession(for: preview) === reopened)
        XCTAssertTrue(win.canShareDocument(doc, inTab: preview))
        XCTAssertTrue(win.menuSession(for: doc, inTab: previewTab) === reopened)
    }

    // MARK: - 工具

    private let folder = WorkspaceStore.defaultWorkspaceName

    private struct App {
        let root: URL
        let store: WorkspaceStore
        let shared: SharedAppStore
        let first: WindowModel
        let second: WindowModel
    }

    private func makeApp() throws -> App {
        let suite = "mdmde.externalMove.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: root.appending(path: "Documents", directoryHint: .isDirectory))
        let shared = SharedAppStore(store: store, defaults: defaults)
        return App(
            root: root,
            store: store,
            shared: shared,
            first: WindowModel(shared: shared, isPrimaryWindow: false),
            second: WindowModel(shared: shared, isPrimaryWindow: false)
        )
    }

    private func loadedSession(_ path: String, in win: WindowModel) async throws -> DocumentSession {
        let session = try XCTUnwrap(win.documentSession(for: path))
        try await waitUntil { session.isLoaded }
        return session
    }

    private func appendTextWithoutKeyboard(_ text: String, to session: DocumentSession, in win: WindowModel) {
        let editor = session.editorController(for: win.windowID, preferences: EditorPreferences())
        let storage = editor.textView.textStorage
        storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: text)
    }

    private func letEditorReportEdits() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func settle() async throws {
        for _ in 0..<5 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(100))
    }

    private func coordinatedMove(_ source: URL, to destination: URL, isCaseOnly: Bool = false) async throws {
        try await Task.detached { try Self.moveCoordinated(source, to: destination, isCaseOnly: isCaseOnly) }.value
    }

    private nonisolated static func moveCoordinated(_ source: URL, to destination: URL, isCaseOnly: Bool) throws {
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var moveError: Error?
        coordinator.coordinate(
            writingItemAt: source, options: .forMoving,
            writingItemAt: destination, options: isCaseOnly ? .forMoving : .forReplacing,
            error: &coordError
        ) { from, to in
            do {
                try FileManager.default.moveItem(at: from, to: to)
                coordinator.item(at: from, didMoveTo: to)
            } catch {
                moveError = error
            }
        }
        if let error = coordError ?? moveError { throw error }
    }

    private func waitUntil(
        timeout: TimeInterval = 5,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("等待超时", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

extension ExternalDocumentMoveTests {
    // 先由应用内改名，重新打开新地址，再让另一个协调器立即移走文件。
    func testR6AuditRegistryGraceMustNotLetOldDraftWriteAtExternalDestination() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let a = try await store.createDocument(in: folder, named: "最初")
        let b = try await app.shared.sessions.withClosedDocuments(at: [a]) {
            try await store.rename(path: a, to: "中间.md")
        }
        app.shared.publishInternalRewrites([a: b])
        win.openFile(b)
        let session = try await loadedSession(b, in: win)
        let url = session.fileURL
        let target = url.deletingLastPathComponent().appending(path: "外部终点.md")
        let original = try Data(contentsOf: url)
        session.applyExternalBatchReplacement("不应外写的草稿\n")
        XCTAssertTrue(session.hasUnsavedChanges)
        try await coordinatedMove(url, to: target)
        try await waitUntil { session.fileURL.standardizedFileURL == target.standardizedFileURL }
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertTrue(session.document.isWriteLockedPermanently)
        XCTAssertTrue(session.isDetached)
        let saved = await session.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), String(decoding: original, as: UTF8.self))
        await session.discardAndCloseDocument()
    }

    func testR6AuditVanishedDestinationMustNotConsumeCleanTab() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let path = try await store.createDocument(in: folder, named: "仅存")
        win.openFile(path)
        let session = try await loadedSession(path, in: win)
        let url = session.fileURL
        let target = url.deletingLastPathComponent().appending(path: "一度在此.md")
        try await coordinatedMove(url, to: target)
        try await waitUntil { session.isDetached }
        await store.rescanAllWorkspacesAsync()
        XCTAssertNotNil(win.movedLocationPath(for: session))
        let tab = win.selectedID
        try FileManager.default.removeItem(at: target)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertNil(win.movedLocationPath(for: session))
        win.openMovedDocument(from: tab, sessionID: session.id)
        XCTAssertEqual(win.currentDocument, path)
        XCTAssertTrue(win.existingSession(for: win.currentTab) === session)
        XCTAssertFalse(session.isClosed)
        await session.discardAndCloseDocument()
    }

    func testR6AuditConflictChoiceHonorsPermanentLock() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let path = try await store.createDocument(in: folder, named: "冲突")
        win.openFile(path)
        let session = try await loadedSession(path, in: win)
        let before = try String(contentsOf: session.fileURL, encoding: .utf8)
        session.applyExternalBatchReplacement("未保存的输入\n")
        session.hasExternalConflict = true
        let alternative = app.root.appending(path: "所选版本.md")
        try Data("所选冲突版本\n".utf8).write(to: alternative)
        // 注入从呈现者已永久锁写到主线程处理之间的状态。
        session.document.lockWritesPermanently()
        XCTAssertFalse(session.canStartConflictResolution)
        await session.resolveConflict(choosingVersionAt: alternative) { target in
            try Data(contentsOf: alternative).write(to: target)
        }
        XCTAssertEqual(try String(contentsOf: session.fileURL, encoding: .utf8), before)
        XCTAssertEqual(session.currentText, "未保存的输入\n")
        await session.discardAndCloseDocument()
    }
}

extension ExternalDocumentMoveTests {
    func testR6AuditRealMoveAfterRepeatedTransientGapsCannotWriteChosenVersion() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let path = try await store.createDocument(in: folder, named: "先重扫")
        win.openFile(path)
        let session = try await loadedSession(path, in: win)
        let url = session.fileURL
        let sub = try await store.createFolder(in: folder, named: "新目录")
        let parent = try XCTUnwrap(store.url(for: sub))
        let target = parent.appending(path: "目标.md")
        let before = try String(contentsOf: url, encoding: .utf8)
        session.applyExternalBatchReplacement("不应进入新目录的输入\n")
        session.hasExternalConflict = true
        // 注入两次索引短时缺项，文件在100ms核对时已经可见。
        for _ in 0..<2 {
            app.shared.fileChanges.publish(.init(changes: [.init(path: path, kind: .deleted)], isRescan: true))
            try await waitUntil { !session.isCheckingExternalRemoval }
            app.shared.fileChanges.publish(.init(changes: [.init(path: path, kind: .added)], isRescan: true))
        }
        XCTAssertEqual(session.document.latestPresentedEvent, 0)
        let alternative = app.root.appending(path: "所选.md")
        try Data("所选版本\n".utf8).write(to: alternative)
        try await coordinatedMove(url, to: target)
        try await waitUntil { session.fileURL.standardizedFileURL == target.standardizedFileURL }
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertTrue(session.document.isWriteLockedPermanently)
        XCTAssertTrue(session.isDetached)
        XCTAssertFalse(session.canStartConflictResolution)
        await session.resolveConflict(choosingVersionAt: alternative) { target in
            try Data(contentsOf: alternative).write(to: target)
        }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), before)
        XCTAssertEqual(session.currentText, "不应进入新目录的输入\n")
        let files = try FileManager.default.contentsOfDirectory(atPath: parent.path)
        XCTAssertEqual(files, ["目标.md"], "不能在新目录生成冲突副本")
        await session.discardAndCloseDocument()
    }

    func testR6AuditCopyDoesNotMaskUnrelatedExternalRemoval() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let dest = try await store.createFolder(in: folder, named: "目的地")
        let source = try await store.createDocument(in: folder, named: "待拷贝")
        let path = try await store.createDocument(in: dest, named: "另一篇")
        win.openFile(path)
        let session = try await loadedSession(path, in: win)
        session.applyExternalBatchReplacement("旧页文字")
        try FileManager.default.removeItem(at: session.fileURL)
        let result = try await store.copy(paths: [source], toFolder: dest, conflictPolicy: .ask)
        XCTAssertNotNil(result.mapping[source])
        XCTAssertFalse(store.isFile(path))
        await app.shared.rescanAndCheckExternalModifications()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(session.isDetached)
        XCTAssertFalse(session.canEdit)
        XCTAssertEqual(session.currentText, "旧页文字")
        await session.discardAndCloseDocument()
    }

    func testR6AuditLocalHiddenFileIsNotCloudEviction() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let path = try await store.createDocument(in: folder, named: "本机")
        win.openFile(path)
        let session = try await loadedSession(path, in: win)
        let url = session.fileURL
        let target = url.deletingLastPathComponent().appending(path: ".本机.md.icloud")
        let before = try String(contentsOf: url, encoding: .utf8)
        session.applyExternalBatchReplacement("不可写进隐藏文件\n")
        try await coordinatedMove(url, to: target)
        try await waitUntil { session.fileURL.standardizedFileURL == target.standardizedFileURL }
        await store.rescanAllWorkspacesAsync()
        try await Task.sleep(for: .milliseconds(240))
        XCTAssertTrue(session.isDetached)
        XCTAssertTrue(session.document.isWriteLockedPermanently)
        let saved = await session.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), before)
        await session.discardAndCloseDocument()
    }
}

extension ExternalDocumentMoveTests {
    func testReoccupiedMoveDestinationCannotReplaceCleanTab() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let path = try await store.createDocument(in: folder, named: "保留旧页")
        win.openFile(path)
        let session = try await loadedSession(path, in: win)
        let destination = session.fileURL.deletingLastPathComponent().appending(path: "后来同名.md")
        try await coordinatedMove(session.fileURL, to: destination)
        try await waitUntil { session.isDetached }
        await store.rescanAllWorkspacesAsync()
        XCTAssertNotNil(win.movedLocationPath(for: session))
        try Data("新稿".utf8).write(to: destination, options: .atomic)
        XCTAssertNil(win.movedLocationPath(for: session))
        win.openMovedDocument(from: win.selectedID, sessionID: session.id)
        try await settle()
        XCTAssertTrue(win.existingSession(for: win.currentTab) === session)
        XCTAssertFalse(session.isClosed)
        await session.discardAndCloseDocument()
    }

    func testSpellingChangeUpdatesTabAndRecentBytes() async throws {
        let app = try makeApp()
        let path = try await app.store.createDocument(in: folder, named: "café")
        let alt = path.decomposedStringWithCanonicalMapping
        app.first.openFile(path, display: .preview)
        let session = try await loadedSession(path, in: app.first)
        app.shared.noteRecent(path)
        app.shared.fileChanges.publish(.init(caseOrNFCRenames: [path: alt]))
        XCTAssertEqual(Array(try XCTUnwrap(app.first.currentDocument).utf8), Array(alt.utf8))
        XCTAssertEqual(Array(try XCTUnwrap(app.shared.recent.first).utf8), Array(alt.utf8))
        XCTAssertEqual(app.first.existingSession(for: app.first.currentTab)?.id, session.id)
        await session.discardAndCloseDocument()
    }
}

// 从呈现者换址到主线程收到通知之间，旧稿仍按原会话处理。
extension ExternalDocumentMoveTests {
    func testStaleTransactionsNeverReachTheReplacement() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let source = try await store.createDocument(in: folder, named: "甲")
        let oldURL = try XCTUnwrap(store.url(for: source))
        win.openFile(source)
        let original = try await loadedSession(source, in: win)
        let originalTab = win.selectedID
        let request = PendingDocumentAction(path: source, sessionID: original.id, revision: original.mutationRevision)
        original.applyExternalBatchReplacement("刚才的输入")
        try await coordinatedMove(oldURL, to: app.root.appending(path: "甲.md"))
        try await waitUntil { original.isDetached }
        win.closeTab(originalTab)
        try await waitUntil { win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        let prompt = try XCTUnwrap(win.pendingUnsavedClose)
        XCTAssertEqual(prompt.sessionID, original.id)
        try Data("乙的原文。\n".utf8).write(to: oldURL)
        await store.rescanAllWorkspacesAsync()
        win.openFile(source, inNewTab: true)
        let fresh = try await loadedSession(source, in: win)
        let freshTab = win.selectedID
        XCTAssertNil(request.target(in: shared.sessions))
        XCTAssertTrue(shared.sessions.existingSession(for: source) === fresh)
        do {
            try await shared.sessions.withClosedDocuments(at: [source]) { XCTFail("未保存的甲应该挡住这次文件操作") }
        } catch let blocked as FileOperationBlocked {
            XCTAssertEqual(blocked.blockedBy?.sessionID, original.id)
            win.openBlockingDocument(source, sessionID: blocked.blockedBy?.sessionID)
            XCTAssertEqual(win.selectedID, originalTab)
            XCTAssertTrue(win.documentSession(for: source) === original)
        }
        XCTAssertFalse(fresh.isClosed)
        win.closeDetachedDocumentTab(originalTab, sessionID: original.id)
        try await waitUntil { original.isClosed }
        win.selectTab(freshTab, animated: false)
        win.resolveUnsavedClose(prompt, keepCopy: false)
        try await settle()
        XCTAssertTrue(win.documentSession(for: source) === fresh)
        XCTAssertFalse(fresh.isDetached || fresh.isClosed)
        XCTAssertEqual(fresh.currentText, "乙的原文。\n")
        XCTAssertEqual(try String(contentsOf: oldURL, encoding: .utf8), "乙的原文。\n")
    }

    func testUnrenderedReplacementTabDoesNotFollowTheOriginal() async throws {
        let app = try makeApp()
        let (store, first, second) = (app.store, app.first, app.second)
        let path = try await store.createDocument(in: folder, named: "甲")
        let source = try XCTUnwrap(store.url(for: path))
        let away = source.deletingLastPathComponent().appending(path: "已移动.md")
        first.openFile(path)
        let original = try await loadedSession(path, in: first)
        try await coordinatedMove(source, to: away)
        try await waitUntil { original.isPendingExternalMoveDetach || original.isDetached }
        try Data("同名新稿。\n".utf8).write(to: source)
        await store.rescanAllWorkspacesAsync()
        second.openFile(path)
        XCTAssertNil(second.sessionIDByTab[second.selectedID], "尚未渲染文稿页")
        try await waitUntil { original.isDetached }
        XCTAssertEqual(first.currentDocument, original.logicalPath)
        XCTAssertEqual(second.currentDocument, path)
        guard second.currentDocument == path else { return }
        let fresh = try await loadedSession(path, in: second)
        XCTAssertEqual(fresh.currentText, "同名新稿。\n")
        XCTAssertNotEqual(original.id, fresh.id)
    }

    func testRenamedBackKeepsTheClipboardAndSheetOfThatDocument() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        win.openFile(doc)
        let old = try await loadedSession(doc, in: win)
        win.setFileClipboard(.copy, path: doc)
        win.activeSheet = .outline(doc)
        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        try await waitUntil { old.isDetached }
        try await coordinatedMove(renamedURL, to: originalURL)
        await store.rescanAllWorkspacesAsync()
        XCTAssertTrue(old.isDetached)
        try await settle()
        XCTAssertEqual(win.currentDocument, doc)
        XCTAssertEqual(win.fileClipboard?.path, doc, "文件剪贴板仍指原路径")
        XCTAssertEqual(win.activeSheet, .outline(doc), "大纲面板仍指旧页")
    }

    func testPendingMoveOutsideDoesNotFlushToTheRemovedOriginal() async throws {
        let app = try makeApp()
        let path = try await app.store.createDocument(in: folder, named: "不写回")
        app.first.openFile(path)
        let draft = try await loadedSession(path, in: app.first)
        draft.applyExternalBatchReplacement("只应保留在旧页")
        let outside = app.root.appending(path: "移走的文稿.md")
        try FileManager.default.moveItem(at: draft.fileURL, to: outside)
        draft.document.presentedItemDidMove(to: outside)
        XCTAssertTrue(draft.document.isWriteLockedPermanently)
        XCTAssertTrue(app.first.documentSession(for: path) === draft)
        do {
            try await app.shared.sessions.flushSaves(under: folder)
            XCTFail("移动尚未确认，不能把未存输入写到工作区外")
        } catch is FileOperationBlocked {}
        try await waitUntil { draft.isDetached }
        XCTAssertTrue(draft.hasUnkeptChanges)
        XCTAssertEqual(draft.currentText, "只应保留在旧页")
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "# 不写回\n\n")
        XCTAssertTrue(app.first.existingSession(for: app.first.currentTab) === draft)
    }

    func testLookupBetweenPresenterMoveAndMainActorDelivery() async throws {
        let app = try makeApp()
        let path = try await app.store.createDocument(in: folder, named: "起点")
        app.first.openFile(path)
        let session = try await loadedSession(path, in: app.first)
        let destination = session.fileURL.deletingLastPathComponent().appending(path: "落点.md")
        let target = "\(folder)/落点.md"
        try FileManager.default.moveItem(at: session.fileURL, to: destination)
        session.document.presentedItemDidMove(to: destination)
        XCTAssertTrue(session.document.isWriteLockedPermanently)
        XCTAssertTrue(app.first.documentSession(for: path) === session, "原页在回调前也不能闪断")
        XCTAssertNil(app.shared.sessions.existingSession(for: target))
        await app.store.rescanAllWorkspacesAsync()
        app.second.openFile(target, display: .preview)
        let fresh = try await loadedSession(target, in: app.second)
        try await waitUntil { session.isDetached }
        XCTAssertNotEqual(fresh.id, session.id)
        XCTAssertTrue(app.first.documentSession(for: path) === session)
        XCTAssertFalse(fresh.isDetached)
    }

    // 原 testConvertingToUTF8DuringAPendingMoveIsWrittenAfterTheMove（跟随外部移动），按不跟随改写断言。
    func testStaleConversionDuringAPendingMoveCannotChangeEitherVersion() async throws {
        let app = try makeApp()
        let doc = try await app.store.createDocument(in: folder, named: "旧编码")
        let url = try XCTUnwrap(app.store.url(for: doc))
        try XCTUnwrap("原文。\n".data(using: .utf16)).write(to: url)
        app.first.openFile(doc)
        let session = try await loadedSession(doc, in: app.first)
        XCTAssertTrue(session.requiresUTF8Conversion)
        let renamedURL = url.deletingLastPathComponent().appending(path: "旧编码改名.md")
        let action = PendingDocumentAction(path: doc, sessionID: session.id, revision: session.mutationRevision)
        let before = try Data(contentsOf: url)
        try FileManager.default.moveItem(at: url, to: renamedURL)
        session.document.presentedItemDidMove(to: renamedURL)
        XCTAssertNil(action.target(in: app.shared.sessions))
        session.confirmConvertToUTF8AndEdit()
        XCTAssertTrue(session.requiresUTF8Conversion)
        XCTAssertEqual(session.mutationRevision, action.revision)
        try await waitUntil { session.isDetached }
        XCTAssertEqual(try Data(contentsOf: renamedURL), before)
    }

    // 原 testClosingDuringAPendingMoveAsksToRetryInsteadOfOfferingToDiscard，按不跟随改写断言。
    func testClosingDuringAPendingMoveKeepsRemedyBoundToOldTab() async throws {
        let app = try makeApp()
        let win = app.first
        let doc = try await app.store.createDocument(in: folder, named: "关页")
        let url = try XCTUnwrap(app.store.url(for: doc))
        win.openFile(doc)
        let session = try await loadedSession(doc, in: win)
        session.applyExternalBatchReplacement("没存的字。\n")
        let renamedURL = url.deletingLastPathComponent().appending(path: "关页改名.md")
        try FileManager.default.moveItem(at: url, to: renamedURL)
        session.document.presentedItemDidMove(to: renamedURL)
        let tab = win.selectedID
        win.closeTab(tab)
        try await waitUntil { session.isDetached && win.pendingUnsavedClose != nil && !win.isSavingBeforeClose }
        XCTAssertEqual(win.pendingUnsavedClose?.sessionID, session.id)
        XCTAssertTrue(win.tabs.contains { $0.id == tab })
        XCTAssertEqual(session.currentText, "没存的字。\n")
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), "# 关页\n\n")
    }
}
