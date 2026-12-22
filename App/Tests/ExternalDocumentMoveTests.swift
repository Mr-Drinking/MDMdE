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

        // 2. Data.write(.atomic) 新内容（干净会话自动重载）。没经协调的写入，系统几时通知说不准，这里替它通知一次
        try Data("# 原子写\n\n外部原子更新。\n".utf8).write(to: url, options: .atomic)
        session.document.presentedItemDidChange()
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
        XCTAssertEqual(win.trailSnippet(for: a, opener: opener), "旧页的稿")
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
        XCTAssertEqual(win.openText(of: path), "尚未另存")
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

// 构建44以前跟随外部移动的回归用例，R6起按「不跟随」改写断言：旧页留在原路径、只读、字都在，
// 新位置另开会话，旧稿的字不写进任何地址。每条注明原用例名。
extension ExternalDocumentMoveTests {
    // 原 testAnotherFileTakingTheFirstNewNameDoesNotGetTheMovingSession
    func testAnotherFileTakingTheFirstNewNameDoesNotGetTheMovedDraft() async throws {
        let app = try makeApp()
        let (store, shared, first) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        let subfolder = try await store.createFolder(in: folder, named: "归档")
        first.openFile(doc)
        let session = try await loadedSession(doc, in: first)
        appendTextWithoutKeyboard("搬之前打的字。\n", to: session, in: first)
        await letEditorReportEdits()

        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        let movedURL = try XCTUnwrap(store.url(for: subfolder)).appending(path: "甲改名.md")
        try await coordinatedMove(renamedURL, to: movedURL)
        try Data("另一篇。\n".utf8).write(to: renamedURL)
        try await waitUntil { session.isDetached }
        await store.rescanAllWorkspacesAsync()
        let renamed = "\(folder)/甲改名.md"
        let moved = "\(subfolder)/甲改名.md"

        XCTAssertTrue(store.isFile(renamed) && store.isFile(moved))
        XCTAssertEqual(session.logicalPath, doc, "不跟随，留在原路径")
        XCTAssertEqual(first.currentDocument, doc)
        XCTAssertTrue(first.documentSession(for: doc) === session)
        XCTAssertEqual(session.currentText, "# 甲\n\n搬之前打的字。\n")
        XCTAssertNil(shared.sessions.existingSession(for: renamed), "占了名字的那一篇借不到旧稿")
        XCTAssertNil(shared.sessions.existingSession(for: moved))
        XCTAssertNotEqual(first.movedLocationPath(for: session), renamed, "不能把占了名字的另一篇当成新位置")

        first.openFile(renamed, inNewTab: true)
        let other = try await loadedSession(renamed, in: first)
        XCTAssertFalse(other === session, "另开自己的会话")
        XCTAssertEqual(other.currentText, "另一篇。\n")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertFalse(saved, "旧稿不写回任何地址")
        XCTAssertEqual(try String(contentsOf: movedURL, encoding: .utf8), "# 甲\n\n")
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), "另一篇。\n", "占了名字的那一篇没被改写")
        await session.discardAndCloseDocument()
    }

    // 原 testEditsDuringAPendingMoveAreSavedOnceTheMoveIsConfirmed
    func testEditsAroundAnExternalMoveStayOnTheOldPage() async throws {
        let app = try makeApp()
        let doc = try await app.store.createDocument(in: folder, named: "途中")
        let url = try XCTUnwrap(app.store.url(for: doc))
        app.first.openFile(doc)
        let session = try await loadedSession(doc, in: app.first)
        appendTextWithoutKeyboard("移动前打的字。\n", to: session, in: app.first)
        await letEditorReportEdits()
        let renamedURL = url.deletingLastPathComponent().appending(path: "途中改名.md")
        try FileManager.default.moveItem(at: url, to: renamedURL)
        session.document.presentedItemDidMove(to: renamedURL)
        // 呈现者入口已锁写，主线程还没处理：这时进来的字也只留在旧页
        appendTextWithoutKeyboard("通知送达前打的字。\n", to: session, in: app.first)
        await letEditorReportEdits()
        try await waitUntil { session.isDetached }
        XCTAssertFalse(session.canEdit)
        // 停笔两秒后的自动保存也不能写到新位置
        try await Task.sleep(for: .milliseconds(2300))
        XCTAssertTrue(session.hasUnsavedChanges)
        XCTAssertEqual(session.currentText, "# 途中\n\n移动前打的字。\n通知送达前打的字。\n")
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), "# 途中\n\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        await session.discardAndCloseDocument()
    }

    // 原 testInternalRenameDuringExternalMoveKeepsTheTabOnTheDocument
    func testInAppRenameOfTheNewLocationLeavesTheMovedPageAlone() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let path = try await store.createDocument(in: folder, named: "起点")
        win.openFile(path)
        let draft = try await loadedSession(path, in: win)
        let tab = win.selectedID
        appendTextWithoutKeyboard("移动前输入。", to: draft, in: win)
        await letEditorReportEdits()
        let middle = "\(folder)/中间.md"
        let final = "\(folder)/终点.md"
        let movedURL = draft.fileURL.deletingLastPathComponent().appending(path: "中间.md")
        try await coordinatedMove(draft.fileURL, to: movedURL)
        try await waitUntil { draft.isDetached }
        await store.rescanAllWorkspacesAsync()

        win.rename(path: middle, to: "终点.md")
        try await waitUntil { store.isFile(final) || win.pendingErrorAlert != nil }
        try await settle()
        XCTAssertNil(win.pendingErrorAlert, "新位置没有开着的会话，应用内改名不受旧页阻挡")
        XCTAssertEqual(win.selectedID, tab)
        XCTAssertEqual(win.currentDocument, path, "旧页不跟随")
        XCTAssertTrue(win.documentSession(for: path) === draft)
        XCTAssertNotEqual(win.movedLocationPath(for: draft), middle, "新位置已改名，不能再指旧名")
        let url = try XCTUnwrap(store.url(for: final))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# 起点\n\n", "旧页的字没有写进去")
        XCTAssertEqual(draft.currentText, "# 起点\n\n移动前输入。")
        XCTAssertFalse(store.isFile(path) || store.isFile(middle))
        await draft.discardAndCloseDocument()
    }

    // 原 testMovedAndThenReallyGoneStillEndsAsDeleted
    func testMovedAndThenReallyGoneStaysOnTheOldPages() async throws {
        let app = try makeApp()
        let (store, first) = (app.store, app.first)
        var docs: [(path: String, session: DocumentSession, originalURL: URL, renamedURL: URL, text: String)] = []
        for (index, name) in ["乙", "丙", "丁"].enumerated() {
            let path = try await store.createDocument(in: folder, named: name)
            let url = try XCTUnwrap(store.url(for: path))
            first.openFile(path, inNewTab: index > 0)
            let session = try await loadedSession(path, in: first)
            appendTextWithoutKeyboard("\(name)搬之前打的字。\n", to: session, in: first)
            await letEditorReportEdits()
            let saved = await session.flushSaveIfNeeded()
            XCTAssertTrue(saved)
            XCTAssertFalse(session.document.hasUnsavedChanges, "\(name)存好了，UIDocument 上没有记着的改动")
            let renamedURL = url.deletingLastPathComponent().appending(path: "\(name)改名.md")
            docs.append((path, session, url, renamedURL, "# \(name)\n\n\(name)搬之前打的字。\n"))
        }
        for doc in docs {
            try await coordinatedMove(doc.originalURL, to: doc.renamedURL)
        }
        try await waitUntil { docs.allSatisfy { $0.session.isDetached } }

        let outside = app.root.appending(path: "别处", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try await coordinatedMove(docs[0].renamedURL, to: outside.appending(path: "乙改名.md"))
        let trash = app.root.appending(path: ".Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try await coordinatedMove(docs[1].renamedURL, to: trash.appending(path: "丙改名.md"))
        try FileManager.default.removeItem(at: docs[2].renamedURL)
        await store.rescanAllWorkspacesAsync()
        try await settle()

        XCTAssertEqual(first.tabs.map(\.documentPath), docs.map(\.path), "标签页都留在原页")
        for doc in docs {
            let name = WorkspacePath.name(of: doc.path)
            XCTAssertEqual(doc.session.detachment, .deletedRemotely, "\(name)和原件断开")
            XCTAssertEqual(doc.session.logicalPath, doc.path, "\(name)没有迁走")
            XCTAssertTrue(first.documentSession(for: doc.path) === doc.session, "\(name)留着给用户另存或放弃")
            XCTAssertEqual(doc.session.currentText, doc.text, "\(name)的字还在")
            XCTAssertNil(first.movedLocationPath(for: doc.session), "\(name)的新位置已经不在，不给按钮")
            XCTAssertFalse(FileManager.default.fileExists(atPath: doc.originalURL.path), "\(name)搬走之前的地址上没有冒出文件")
            XCTAssertFalse(FileManager.default.fileExists(atPath: doc.renamedURL.path), "\(name)第一个新地址上没有冒出文件")
        }
        for doc in docs {
            await doc.session.discardAndCloseDocument()
        }
    }

    // 原 testMovedOutOfTheWorkspacesEndsAsDeletedAndForgetsTheOldAddress
    func testTabKeepsFindingTheDraftWhileItIsMovedOutOfTheWorkspaces() async throws {
        let app = try makeApp()
        let (store, shared, first) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "乙")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        first.openFile(doc)
        let session = try await loadedSession(doc, in: first)
        session.applyExternalBatchReplacement("挪走前打的字。\n")

        var samples: [Bool] = []
        let sampler = Task { @MainActor in
            while !session.isDetached, samples.count < 500 {
                samples.append(first.documentSession(for: doc) === session)
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        let outside = app.root.appending(path: "别处", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let movedURL = outside.appending(path: "乙.md")
        try await coordinatedMove(originalURL, to: movedURL)
        try await waitUntil { session.isDetached }
        await sampler.value
        XCTAssertFalse(samples.isEmpty, "挪走以后、断开之前重新读过")
        XCTAssertTrue(samples.allSatisfy { $0 }, "挪走到断开之间，标签页一直取到原会话")
        XCTAssertEqual(session.detachment, .deletedRemotely)
        XCTAssertNil(shared.sessions.existingSession(for: doc), "让出了旧路径")
        XCTAssertEqual(first.currentDocument, doc, "标签页留在原页")
        XCTAssertTrue(first.documentSession(for: doc) === session)
        XCTAssertEqual(session.currentText, "挪走前打的字。\n")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path), "旧地址上不会冒出文件")
        XCTAssertEqual(try String(contentsOf: movedURL, encoding: .utf8), "# 乙\n\n")
        await session.discardAndCloseDocument()
    }

    // 原 testMovedTwiceBeforeTheFirstMoveIsHandledEndsAtTheLastPlace
    func testMovedTwiceBeforeHandlingPointsAtTheLastPlace() async throws {
        let app = try makeApp()
        let (store, shared, first) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        let subfolder = try await store.createFolder(in: folder, named: "归档")
        first.openFile(doc)
        let session = try await loadedSession(doc, in: first)
        appendTextWithoutKeyboard("搬之前打的字。\n", to: session, in: first)
        await letEditorReportEdits()

        // 改名，紧接着挪进子文件夹：两次都进了呈现者入口，主线程一次都还没处理
        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        let movedURL = try XCTUnwrap(store.url(for: subfolder)).appending(path: "甲改名.md")
        try FileManager.default.moveItem(at: originalURL, to: renamedURL)
        session.document.presentedItemDidMove(to: renamedURL)
        try FileManager.default.moveItem(at: renamedURL, to: movedURL)
        session.document.presentedItemDidMove(to: movedURL)
        XCTAssertTrue(session.document.isWriteLockedPermanently)
        XCTAssertEqual(session.logicalPath, doc)
        try await waitUntil { session.isDetached }
        await store.rescanAllWorkspacesAsync()
        let moved = "\(subfolder)/甲改名.md"

        XCTAssertEqual(session.movedToURL?.standardizedFileURL, movedURL.standardizedFileURL, "横幅指向最后的位置")
        XCTAssertEqual(first.movedLocationPath(for: session), moved)
        XCTAssertEqual(first.currentDocument, doc)
        XCTAssertTrue(first.documentSession(for: doc) === session)
        XCTAssertNil(shared.sessions.existingSession(for: moved), "按最后的路径借不到旧稿")
        XCTAssertEqual(session.currentText, "# 甲\n\n搬之前打的字。\n")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertEqual(try String(contentsOf: movedURL, encoding: .utf8), "# 甲\n\n", "最后的地址上没有旧稿的字")
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamedURL.path), "中间那个地址上没有冒出文件")
        await session.discardAndCloseDocument()
    }

    // 原 testMovingBackReclaimsTheVacatedPathSlot
    func testMovingBackNeverReclaimsThePathSlot() async throws {
        let app = try makeApp()
        let (store, shared, first, second) = (app.store, app.shared, app.first, app.second)
        let path = try await store.createDocument(in: folder, named: "归来")
        let source = try XCTUnwrap(store.url(for: path))
        let away = source.deletingLastPathComponent().appending(path: "暂住.md")
        first.openFile(path)
        let original = try await loadedSession(path, in: first)
        original.applyExternalBatchReplacement("旧稿的字。\n")
        try await coordinatedMove(source, to: away)
        try await waitUntil { original.isDetached }
        try Data("短暂占用原址。\n".utf8).write(to: source)
        await store.rescanAllWorkspacesAsync()
        second.openFile(path)
        let interim = try await loadedSession(path, in: second)
        XCTAssertNotEqual(interim.id, original.id)
        interim.markDeletedRemotely()
        await shared.sessions.discardAndRemove(id: interim.id, revision: interim.mutationRevision)
        try FileManager.default.removeItem(at: source)
        try await coordinatedMove(away, to: source)
        await store.rescanAllWorkspacesAsync()
        try await settle()

        XCTAssertTrue(original.isDetached, "移回原址也不重新接上")
        XCTAssertFalse(shared.sessions.existingSession(for: path) === original)
        second.newTab(page: .document(path), animated: false)
        let reopened = try await loadedSession(path, in: second)
        XCTAssertNotEqual(reopened.id, original.id, "原址上的文件按新文稿独立打开")
        XCTAssertEqual(reopened.currentText, "# 归来\n\n")
        XCTAssertEqual(original.currentText, "旧稿的字。\n")
        XCTAssertTrue(first.documentSession(for: path, tabID: first.selectedID) === original)
        await original.discardAndCloseDocument()
    }

    // 原 testOldPathKeepsFindingTheSessionUntilItMigrates
    func testOldPagesInTwoWindowsKeepTheDraftAfterExternalRenames() async throws {
        let app = try makeApp()
        let (store, shared, first, second) = (app.store, app.shared, app.first, app.second)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        first.openFile(doc)
        let session = try await loadedSession(doc, in: first)
        second.openFile(doc)
        XCTAssertTrue(second.documentSession(for: doc) === session)
        session.applyExternalBatchReplacement("改名前打的字。\n")

        var samples: [Bool] = []
        let sampler = Task { @MainActor in
            while !session.isDetached, samples.count < 500 {
                samples.append(first.documentSession(for: doc) === session && second.documentSession(for: doc) === session)
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        try await waitUntil { session.isDetached }
        await sampler.value
        await store.rescanAllWorkspacesAsync()
        let renamed = "\(folder)/甲改名.md"
        XCTAssertFalse(samples.isEmpty)
        XCTAssertTrue(samples.allSatisfy { $0 }, "改名到断开之间，两个窗口一直取到原会话")
        XCTAssertEqual(first.currentDocument, doc)
        XCTAssertEqual(second.currentDocument, doc)
        XCTAssertTrue(first.documentSession(for: doc) === session)
        XCTAssertTrue(second.documentSession(for: doc) === session)
        XCTAssertEqual(session.logicalPath, doc)
        XCTAssertNil(shared.sessions.existingSession(for: doc))
        XCTAssertNil(shared.sessions.existingSession(for: renamed))
        XCTAssertEqual(first.movedLocationPath(for: session), renamed)

        // 新位置又在「文件」App 里挪走：旧页不再跟着变，按钮也撤下
        let subfolder = try await store.createFolder(in: folder, named: "归档")
        let movedURL = try XCTUnwrap(store.url(for: subfolder)).appending(path: "甲改名.md")
        try await coordinatedMove(renamedURL, to: movedURL)
        await store.rescanAllWorkspacesAsync()
        try await settle()
        XCTAssertEqual(first.currentDocument, doc)
        XCTAssertEqual(second.currentDocument, doc)
        XCTAssertNil(first.movedLocationPath(for: session))

        let saved = await session.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertEqual(try String(contentsOf: movedURL, encoding: .utf8), "# 甲\n\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamedURL.path))
        XCTAssertEqual(session.currentText, "改名前打的字。\n")
        await session.discardAndCloseDocument()
    }

    // 原 testOnlyTheFileAMovingSessionNowOpensBorrowsIt
    func testNewLocationsOpenTheirOwnSessions() async throws {
        let app = try makeApp()
        let (store, shared, first, second) = (app.store, app.shared, app.first, app.second)
        let jia = try await store.createDocument(in: folder, named: "甲")
        let bing = try await store.createDocument(in: folder, named: "丙")
        let yi = try await store.createDocument(in: folder, named: "乙")
        let jiaURL = try XCTUnwrap(store.url(for: jia))
        let bingURL = try XCTUnwrap(store.url(for: bing))
        first.openFile(jia)
        let jiaSession = try await loadedSession(jia, in: first)
        first.openFile(bing, inNewTab: true)
        let bingSession = try await loadedSession(bing, in: first)

        try await coordinatedMove(jiaURL, to: jiaURL.deletingLastPathComponent().appending(path: "甲改名.md"))
        try await coordinatedMove(bingURL, to: bingURL.deletingLastPathComponent().appending(path: "丙改名.md"))
        try await waitUntil { jiaSession.isDetached && bingSession.isDetached }
        await store.rescanAllWorkspacesAsync()
        let jiaMoved = "\(folder)/甲改名.md"
        let bingMoved = "\(folder)/丙改名.md"
        XCTAssertTrue(store.isFile(jiaMoved) && store.isFile(bingMoved) && store.isFile(yi))

        second.openFile(yi)
        let yiSession = try await loadedSession(yi, in: second)
        XCTAssertFalse(yiSession === jiaSession || yiSession === bingSession)
        second.openFile(jiaMoved, inNewTab: true)
        let jiaFresh = try await loadedSession(jiaMoved, in: second)
        second.openFile(bingMoved, inNewTab: true)
        let bingFresh = try await loadedSession(bingMoved, in: second)
        XCTAssertFalse(jiaFresh === jiaSession, "新位置另开会话")
        XCTAssertFalse(bingFresh === bingSession)
        XCTAssertEqual(jiaFresh.currentText, "# 甲\n\n")
        XCTAssertEqual(bingFresh.currentText, "# 丙\n\n")

        try await settle()
        XCTAssertEqual(first.tabs.map(\.documentPath), [jia, bing], "旧页留在原路径")
        XCTAssertEqual(second.tabs.map(\.documentPath), [yi, jiaMoved, bingMoved])
        XCTAssertTrue(first.documentSession(for: jia) === jiaSession)
        XCTAssertTrue(first.documentSession(for: bing) === bingSession)
        XCTAssertEqual(Set(shared.sessions.allSessionPaths()), [jia, bing, jiaMoved, bingMoved, yi], "旧稿留着，新位置各一个会话")
        XCTAssertFalse(jiaSession.isClosed || bingSession.isClosed || yiSession.isClosed)
    }

    // 原 testOnlyTheLatestMoveTokenIsKeptUntilTheMoveIsHandled
    func testOnlyTheLatestPresenterEventDecidesTheNewLocation() async throws {
        let app = try makeApp()
        let (store, win) = (app.store, app.first)
        let path = try await store.createDocument(in: folder, named: "丙")
        let url = try XCTUnwrap(store.url(for: path))
        win.openFile(path)
        let session = try await loadedSession(path, in: win)
        let document = session.document
        let renamed = url.deletingLastPathComponent().appending(path: "丙改名.md")
        let archive = url.deletingLastPathComponent().appending(path: "归档", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let movedAgain = archive.appending(path: "丙改名.md")
        try FileManager.default.moveItem(at: url, to: movedAgain)
        let older = document.issuePresentedEvent()
        let newer = document.issuePresentedEvent()
        document.deliverPresentedMove(from: url, to: movedAgain, sequence: newer)
        XCTAssertTrue(session.isPendingExternalMoveDetach)
        document.deliverPresentedMove(from: url, to: renamed, sequence: older)
        try await waitUntil { session.isDetached }
        XCTAssertEqual(session.movedToURL?.standardizedFileURL, movedAgain.standardizedFileURL, "晚到的旧通知不改目标")
        // 断开以后再收到移动通知也不记
        document.deliverPresentedMove(from: movedAgain, to: renamed, sequence: document.issuePresentedEvent())
        XCTAssertEqual(session.movedToURL?.standardizedFileURL, movedAgain.standardizedFileURL)
        await session.discardAndCloseDocument()

        // 核对期间放弃改动关掉：关掉以后不再断开、不再发变化
        let other = try await store.createDocument(in: folder, named: "丁")
        let otherURL = try XCTUnwrap(store.url(for: other))
        win.openFile(other, inNewTab: true)
        let discarded = try await loadedSession(other, in: win)
        discarded.document.deliverPresentedMove(
            from: otherURL, to: otherURL.deletingLastPathComponent().appending(path: "丁改名.md"),
            sequence: discarded.document.issuePresentedEvent()
        )
        XCTAssertTrue(discarded.isPendingExternalMoveDetach)
        await discarded.discardAndCloseDocument()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(discarded.isClosed)
        XCTAssertNil(discarded.detachment, "关掉以后不再断开")
    }

    // 原 testOpeningTheNewPathBeforeTheMoveIsHandledBorrowsTheMovingSession
    func testOpeningTheNewPathBeforeDeliveryGetsItsOwnSession() async throws {
        let app = try makeApp()
        let (store, first) = (app.store, app.first)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        first.openFile(doc)
        let session = try await loadedSession(doc, in: first)
        let oldTab = first.selectedID
        appendTextWithoutKeyboard("改名前打的字。\n", to: session, in: first)
        await letEditorReportEdits()

        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try FileManager.default.moveItem(at: originalURL, to: renamedURL)
        session.document.presentedItemDidMove(to: renamedURL)
        await store.rescanAllWorkspacesAsync()
        let renamed = "\(folder)/甲改名.md"
        XCTAssertTrue(store.isFile(renamed))
        XCTAssertFalse(store.isFile(doc))
        XCTAssertTrue(first.documentSession(for: doc, tabID: oldTab) === session, "旧页照样取到原会话")

        first.newTab(animated: false)
        first.openFileFromFileTree(renamed)
        XCTAssertNotEqual(first.selectedID, oldTab, "新位置不落在旧页上")
        XCTAssertEqual(first.tabs.count, 2)
        let opened = try await loadedSession(renamed, in: first)
        XCTAssertFalse(opened === session, "新位置另开会话，不借正在移走的旧稿")
        XCTAssertEqual(opened.currentText, "# 甲\n\n")
        try await waitUntil { session.isDetached }
        XCTAssertTrue(first.documentSession(for: doc, tabID: oldTab) === session)

        appendTextWithoutKeyboard("新位置上打的字。\n", to: opened, in: first)
        await letEditorReportEdits()
        let saved = await opened.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), "# 甲\n\n新位置上打的字。\n", "新位置只有新会话的字")
        XCTAssertEqual(session.currentText, "# 甲\n\n改名前打的字。\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        await session.discardAndCloseDocument()
    }

    // 原 testOutOfOrderPresenterDeliveryCannotOverwriteTheNewerMove
    func testOutOfOrderPresenterDeliveryCannotUndoTheNewerEvent() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let path = try await store.createDocument(in: folder, named: "甲")
        win.openFile(path)
        let session = try await loadedSession(path, in: win)
        let document = session.document
        let url = document.fileURL
        let older = document.issuePresentedEvent()
        let newer = document.issuePresentedEvent()
        // 模拟已经移回到原址，最早的协调通知最后才进主线程
        document.deliverPresentedMove(from: url, to: url, sequence: newer)
        document.deliverPresentedMove(from: url, to: url.deletingLastPathComponent().appending(path: "中间名.md"), sequence: older)
        document.deliverPresentedMove(from: url, to: app.root.appending(path: ".Trash/甲.md"), sequence: older)
        try await settle()
        XCTAssertFalse(session.isDetached)
        XCTAssertFalse(session.isPendingExternalMoveDetach)
        XCTAssertFalse(document.isWriteLockedPermanently)
        XCTAssertTrue(shared.sessions.existingSession(for: path) === session)
        session.applyExternalBatchReplacement("还能照常保存。\n")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "还能照常保存。\n")
    }

    // 原 testPreviewOpenedAtIntermediateNameFollowsTheSessionToItsFinalName
    func testPreviewOfTheIntermediateNameIsItsOwnDocument() async throws {
        let app = try makeApp()
        let (store, first, preview) = (app.store, app.first, app.second)
        let path = try await store.createDocument(in: folder, named: "起点")
        first.openFile(path)
        let draft = try await loadedSession(path, in: first)
        draft.applyExternalBatchReplacement("移动前输入。\n")
        let directory = draft.fileURL.deletingLastPathComponent()
        let middleURL = directory.appending(path: "中间.md")
        let finalURL = directory.appending(path: "终点.md")
        let middle = "\(folder)/中间.md"
        try await coordinatedMove(draft.fileURL, to: middleURL)
        try await waitUntil { draft.isDetached }
        await store.rescanAllWorkspacesAsync()

        preview.openFile(middle, display: .preview, inNewTab: true)
        let tab = preview.selectedID
        let interim = try await loadedSession(middle, in: preview)
        XCTAssertFalse(interim === draft, "预览新位置另开会话")
        XCTAssertEqual(interim.currentText, "# 起点\n\n")
        try await coordinatedMove(middleURL, to: finalURL)
        try await waitUntil { interim.isDetached }
        try Data("新稿\n".utf8).write(to: middleURL)
        await store.rescanAllWorkspacesAsync()
        try await settle()

        XCTAssertEqual(first.currentDocument, path, "原稿页不跟随")
        XCTAssertEqual(preview.currentDocument, middle, "预览页也不跟随")
        XCTAssertEqual(preview.selectedID, tab)
        XCTAssertEqual(preview.currentDisplay, .preview)
        XCTAssertTrue(preview.documentSession(for: middle, tabID: tab) === interim)
        XCTAssertEqual(interim.movedToURL?.standardizedFileURL, finalURL.standardizedFileURL)
        preview.openFile(middle, inNewTab: true)
        let other = try await loadedSession(middle, in: preview)
        XCTAssertNotEqual(other.id, interim.id)
        XCTAssertNotEqual(other.id, draft.id)
        XCTAssertEqual(other.currentText, "新稿\n")
        XCTAssertEqual(try String(contentsOf: finalURL, encoding: .utf8), "# 起点\n\n", "旧稿的字没有写进最后的地址")
        await draft.discardAndCloseDocument()
    }

    // 原 testRenamedAndRenamedBackBeforeTheFirstMoveIsHandledStaysPut
    func testRenamedAndRenamedBackBeforeHandlingStaysDetached() async throws {
        let app = try makeApp()
        let (store, shared, first) = (app.store, app.shared, app.first)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        first.openFile(doc)
        let session = try await loadedSession(doc, in: first)
        appendTextWithoutKeyboard("改名前打的字。\n", to: session, in: first)
        await letEditorReportEdits()

        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try FileManager.default.moveItem(at: originalURL, to: renamedURL)
        session.document.presentedItemDidMove(to: renamedURL)
        try FileManager.default.moveItem(at: renamedURL, to: originalURL)
        session.document.presentedItemDidMove(to: originalURL)
        XCTAssertTrue(session.document.isWriteLockedPermanently, "移回来也不解锁")
        try await waitUntil { session.isDetached }
        await store.rescanAllWorkspacesAsync()
        try await settle()

        XCTAssertEqual(first.currentDocument, doc)
        XCTAssertTrue(first.documentSession(for: doc) === session)
        XCTAssertEqual(session.logicalPath, doc)
        XCTAssertNil(shared.sessions.existingSession(for: doc), "让出了原路径，不再接上")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertEqual(try String(contentsOf: originalURL, encoding: .utf8), "# 甲\n\n", "原件没有被旧会话写回")
        XCTAssertFalse(FileManager.default.fileExists(atPath: renamedURL.path), "改过的名字上没有冒出文件")
        first.openFile(doc, inNewTab: true)
        let fresh = try await loadedSession(doc, in: first)
        XCTAssertNotEqual(fresh.id, session.id)
        XCTAssertEqual(fresh.currentText, "# 甲\n\n")
        XCTAssertEqual(session.currentText, "# 甲\n\n改名前打的字。\n")
        await session.discardAndCloseDocument()
    }

    // 原 testReoccupiedSourceDoesNotFollowTheMovingSession
    func testReoccupiedSourceOpensItsOwnSession() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let source = try await store.createDocument(in: folder, named: "甲")
        let oldURL = try XCTUnwrap(store.url(for: source))
        let target = oldURL.deletingLastPathComponent().appending(path: "搬走.md")
        win.openFile(source)
        let original = try await loadedSession(source, in: win)
        let originalTab = win.selectedID
        try FileManager.default.moveItem(at: oldURL, to: target)
        original.document.presentedItemDidMove(to: target)
        // 新来的这一篇不是UTF-8，转码的确认才问得着
        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        )
        try XCTUnwrap("同名的新文件。\n".data(using: gb18030)).write(to: oldURL)
        await store.rescanAllWorkspacesAsync()
        XCTAssertFalse(shared.sessions.existingSession(for: source) === original)
        XCTAssertTrue(win.documentSession(for: source, tabID: originalTab) === original)
        win.openFile(source)
        XCTAssertNotEqual(win.selectedID, originalTab, "同名新稿不落在旧页上")
        let fresh = try await loadedSession(source, in: win)
        XCTAssertNotEqual(fresh.id, original.id)
        XCTAssertEqual(fresh.currentText, "同名的新文件。\n")
        XCTAssertTrue(fresh.requiresUTF8Conversion)
        win.pendingUTF8Convert = PendingDocumentAction(path: source, sessionID: fresh.id, revision: fresh.mutationRevision)
        try await waitUntil { original.isDetached }
        try await settle()
        XCTAssertEqual(win.pendingUTF8Convert?.path, source, "针对新稿的确认不因旧稿断开撤下")
        XCTAssertTrue(win.pendingUTF8Convert?.target(in: shared.sessions) === fresh)
        XCTAssertTrue(win.documentSession(for: source) === fresh)
        win.selectTab(originalTab, animated: false)
        XCTAssertEqual(win.currentDocument, source, "旧页停在原路径")
        XCTAssertTrue(win.documentSession(for: source, tabID: originalTab) === original)
        XCTAssertTrue(shared.sessions.existingSession(for: source) === fresh)
        XCTAssertEqual(original.currentText, "# 甲\n\n")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "# 甲\n\n")
    }

    // 原 testReplacingTheOldPathTabWithTheNewPathKeepsTheMovingSession
    func testReplacingTheMovedPageAsksBeforeDroppingTheDraft() async throws {
        let app = try makeApp()
        let (store, shared, first) = (app.store, app.shared, app.first)
        shared.fileTreeOpenBehavior = .replaceCurrent
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        first.openFile(doc)
        let session = try await loadedSession(doc, in: first)
        let tab = first.selectedID
        appendTextWithoutKeyboard("改名前打的字。\n", to: session, in: first)
        await letEditorReportEdits()

        let renamedURL = originalURL.deletingLastPathComponent().appending(path: "甲改名.md")
        try await coordinatedMove(originalURL, to: renamedURL)
        try await waitUntil { session.isDetached }
        await store.rescanAllWorkspacesAsync()
        let renamed = "\(folder)/甲改名.md"
        XCTAssertTrue(store.isFile(renamed))

        first.openFileFromFileTree(renamed)
        try await waitUntil { first.pendingUnsavedClose != nil }
        let prompt = try XCTUnwrap(first.pendingUnsavedClose)
        XCTAssertEqual(prompt.sessionID, session.id)
        XCTAssertEqual(first.currentDocument, doc, "旧页有没留下的字，先问，不直接换掉")
        XCTAssertEqual(first.tabs.count, 1)
        XCTAssertFalse(session.isClosed)

        first.resolveUnsavedClose(prompt, keepCopy: false)
        try await waitUntil { first.currentDocument == renamed }
        let fresh = try await loadedSession(renamed, in: first)
        XCTAssertNotEqual(fresh.id, session.id)
        XCTAssertEqual(fresh.currentText, "# 甲\n\n")
        XCTAssertEqual(first.tabs.count, 1)
        XCTAssertEqual(first.selectedID, tab)
        try await waitUntil { session.isClosed }
        XCTAssertEqual(try String(contentsOf: renamedURL, encoding: .utf8), "# 甲\n\n")
    }

    // 原 testTwoWindowsOpeningTheOldAndNewPathsShareTheMovingSession
    func testTwoWindowsKeepTheOldPageAndTheNewLocationApart() async throws {
        let app = try makeApp()
        let (store, first, second) = (app.store, app.first, app.second)
        let doc = try await store.createDocument(in: folder, named: "甲")
        let originalURL = try XCTUnwrap(store.url(for: doc))
        let subfolder = try await store.createFolder(in: folder, named: "归档")
        first.openFile(doc)
        let session = try await loadedSession(doc, in: first)
        appendTextWithoutKeyboard("第一个窗口打的字。\n", to: session, in: first)
        await letEditorReportEdits()

        let movedURL = try XCTUnwrap(store.url(for: subfolder)).appending(path: "甲.md")
        try await coordinatedMove(originalURL, to: movedURL)
        try await waitUntil { session.isDetached }
        await store.rescanAllWorkspacesAsync()
        let moved = "\(subfolder)/甲.md"

        second.openFileFromFileTree(moved)
        XCTAssertEqual(second.currentDocument, moved)
        let opened = try await loadedSession(moved, in: second)
        XCTAssertFalse(opened === session, "第二个窗口按新路径另开会话")
        XCTAssertEqual(opened.currentText, "# 甲\n\n")
        appendTextWithoutKeyboard("第二个窗口打的字。\n", to: opened, in: second)
        await letEditorReportEdits()
        XCTAssertEqual(first.currentDocument, doc)
        XCTAssertTrue(first.documentSession(for: doc) === session)

        let saved = await opened.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: movedURL, encoding: .utf8), "# 甲\n\n第二个窗口打的字。\n", "新地址只有新会话的字")
        let oldSaved = await session.flushSaveIfNeeded()
        XCTAssertFalse(oldSaved)
        XCTAssertEqual(session.currentText, "# 甲\n\n第一个窗口打的字。\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        await session.discardAndCloseDocument()
    }

    // 原 testUnscannedRootAddressAndMoveDestinationAreProtected
    func testUnscannedDestinationNeverReceivesTheMovedDraft() async throws {
        let app = try makeApp()
        let (store, shared, win) = (app.store, app.shared, app.first)
        let path = try await store.createDocument(in: folder, named: "甲")
        let source = try XCTUnwrap(store.url(for: path))
        let destination = store.documentsDirectoryURL.appending(path: "根散文件.md")
        win.openFile(path)
        let session = try await loadedSession(path, in: win)
        session.applyExternalBatchReplacement("移走前的字。\n")
        try FileManager.default.moveItem(at: source, to: destination)
        session.document.presentedItemDidMove(to: destination)
        XCTAssertNil(store.url(for: "根散文件.md"), "还没扫描")
        XCTAssertNil(shared.sessions.existingSession(for: "根散文件.md"), "新地址借不到旧稿")
        do {
            try await shared.sessions.flushSaves(under: "根散文件.md")
        } catch {
            XCTFail("新地址上没有会话，不该被旧稿挡住：\(error)")
        }
        try await waitUntil { session.isDetached }
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "# 甲\n\n", "旧稿的字没有写进新地址")
        XCTAssertEqual(session.currentText, "移走前的字。\n")
        do {
            try await shared.sessions.withClosedDocuments(at: [path]) { XCTFail("有没留下的字，原路径上的文件操作要先补救") }
        } catch let blocked as FileOperationBlocked {
            XCTAssertEqual(blocked.blockedBy?.sessionID, session.id)
        }
        await session.discardAndCloseDocument()
    }
}
