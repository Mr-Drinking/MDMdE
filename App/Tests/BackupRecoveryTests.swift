// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

@MainActor
final class BackupRecoveryTests: XCTestCase {
    struct Fixture {
        let root: URL
        let defaults: UserDefaults
        var folder: URL { root.appending(path: "Library/Application Support/Backups") }
        var url: URL { root.appending(path: "Documents/手稿.md") }

        @MainActor
        func launch() -> SharedAppStore {
            let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: root.appending(path: "Documents"))
            return SharedAppStore(store: store, defaults: defaults, backupDirectory: folder)
        }
    }

    private func makeFixture() throws -> Fixture {
        let name = "mdmde.backup.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: name)
        let env = Fixture(root: root, defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
        try FileManager.default.createDirectory(at: env.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("原文\n".utf8).write(to: env.url)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: name)
        }
        return env
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("等待备份或恢复超时")
        throw CancellationError()
    }

    private func stage(_ env: Fixture, convert: Bool = false) async throws -> (SessionID, UUID) {
        let app = env.launch()
        let window = WindowModel(shared: app)
        window.openFile("手稿.md")
        let doc = try XCTUnwrap(window.documentSession(for: "手稿.md"))
        await doc.waitForOpening()
        if convert {
            XCTAssertTrue(doc.requiresUTF8Conversion)
            doc.confirmConvertToUTF8AndEdit()
        }
        doc.applyExternalBatchReplacement("新字e\u{301}\n\n")
        app.sessions.backUpAll()
        await app.sessions.backups?.drain()
        let backups = await app.sessions.backups?.list()
        let draft = try XCTUnwrap(backups?.first)
        XCTAssertEqual(draft.tabIDs, [window.selectedID])
        XCTAssertEqual(draft.legacyEncoding != nil, convert)
        // 模拟终止：关掉旧呈现者而不再触发保存，不走用户放弃入口。
        await doc.discardAndCloseDocument()
        return (doc.id, window.selectedID)
    }

    func testRestoreWindow() async throws {
        let env = try makeFixture()
        let (id, tab) = try await stage(env)
        let app = env.launch()
        try await wait { !app.scanningBackups }
        XCTAssertNil(app.sessions.session(id: id))
        XCTAssertEqual(app.waitingBackups.map(\.id), [id])
        let window = WindowModel(shared: app)
        let doc = try XCTUnwrap(app.sessions.session(id: id))
        await doc.waitForOpening()
        XCTAssertEqual(window.tabs.map(\.id), [tab])
        XCTAssertTrue(window.existingSession(for: window.currentTab) === doc)
        XCTAssertTrue(doc.showsRecoveryNotice && doc.canEdit)
        XCTAssertEqual(Array(doc.currentText.utf8), Array("新字e\u{301}\n\n".utf8))
        doc.dismissRecoveryNotice()
        XCTAssertFalse(doc.showsRecoveryNotice)
        let other = WindowModel(shared: app)
        XCTAssertTrue(other.currentTab.isEmptyStartPage)
        let saved = await doc.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        let remaining = await app.sessions.backups?.list()
        XCTAssertTrue(remaining?.isEmpty == true)
        XCTAssertEqual(try Data(contentsOf: env.url), Data("新字e\u{301}\n".utf8))
        _ = await doc.closeDocument()
    }

    func testConversion() async throws {
        let env = try makeFixture()
        try XCTUnwrap("原文\n".data(using: .utf16)).write(to: env.url)
        let (id, _) = try await stage(env, convert: true)
        let app = env.launch()
        let window = WindowModel(shared: app)
        try await wait { app.sessions.session(id: id)?.isLoaded == true }
        let doc = try XCTUnwrap(window.existingSession(for: window.currentTab))
        XCTAssertFalse(doc.requiresUTF8Conversion)
        XCTAssertTrue(doc.canEdit)
        let saved = await doc.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try Data(contentsOf: env.url), Data("新字e\u{301}\n".utf8))
        _ = await doc.closeDocument()
    }

    func testMissingOriginalCanBeSavedAsLocalCopy() async throws {
        let env = try makeFixture()
        let (id, tab) = try await stage(env)
        try FileManager.default.removeItem(at: env.url)
        let app = env.launch()
        let window = WindowModel(shared: app)
        try await wait { app.sessions.session(id: id)?.isLoaded == true }
        XCTAssertEqual(window.selectedID, tab)
        let doc = try XCTUnwrap(window.existingSession(for: window.currentTab))
        XCTAssertTrue(doc.isDetached && doc.showsRecoveryNotice && doc.hasUnkeptChanges)
        XCTAssertFalse(doc.canEdit)
        await window.saveLocalCopy(of: doc, beforeLeaving: false)
        let saved = await app.sessions.backups?.list()
        XCTAssertTrue(saved?.isEmpty == true)
        XCTAssertFalse(doc.hasUnkeptChanges)
        XCTAssertFalse(FileManager.default.fileExists(atPath: env.url.path))
    }

    func testUnreadableNoticeWaitsForWindow() async throws {
        let env = try makeFixture()
        try FileManager.default.createDirectory(at: env.folder, withIntermediateDirectories: true)
        let damaged = env.folder.appending(path: UUID().uuidString + ".json")
        try Data([0]).write(to: damaged)
        let app = env.launch()
        try await wait { !app.scanningBackups }
        let first = WindowModel(shared: app)
        XCTAssertEqual(first.pendingErrorAlert?.title, "无法读取备份")
        app.unregisterWindow(first.windowID)
        let second = WindowModel(shared: app)
        XCTAssertEqual(second.pendingErrorAlert?.title, "无法读取备份")
        second.pendingErrorAlert = nil
        _ = await app.sessions.backups?.list()
        XCTAssertNil(second.pendingErrorAlert)
        XCTAssertEqual(try Data(contentsOf: damaged), Data([0]))
    }

    /// 认不出的备份原样留着，但提示过的同一份下次启动不再提示；新出现的另提示一次。
    func testUnreadableNoticeShowsOncePerRecord() async throws {
        let env = try makeFixture()
        try FileManager.default.createDirectory(at: env.folder, withIntermediateDirectories: true)
        let damaged = env.folder.appending(path: UUID().uuidString + ".json")
        try Data([0]).write(to: damaged)
        func launchAndScan() async throws -> (SharedAppStore, WindowModel) {
            let app = env.launch()
            try await wait { !app.scanningBackups }
            return (app, WindowModel(shared: app))
        }
        let (_, first) = try await launchAndScan()
        XCTAssertEqual(first.pendingErrorAlert?.title, "无法读取备份")
        // 没点掉就结束，下次照样提示
        let (_, again) = try await launchAndScan()
        XCTAssertEqual(again.pendingErrorAlert?.title, "无法读取备份")
        again.pendingErrorAlert = nil
        let (_, quiet) = try await launchAndScan()
        XCTAssertNil(quiet.pendingErrorAlert)
        try Data([1]).write(to: env.folder.appending(path: UUID().uuidString + ".json"))
        let (_, fresh) = try await launchAndScan()
        XCTAssertEqual(fresh.pendingErrorAlert?.title, "无法读取备份")
        XCTAssertEqual(try Data(contentsOf: damaged), Data([0]))
    }

    /// 恢复出来的只读页上点「关闭标签页」先问；另存过副本以后直接关。
    func testClosingRecoveredReadOnlyPageAsksFirst() async throws {
        let env = try makeFixture()
        let (id, tab) = try await stage(env)
        try FileManager.default.removeItem(at: env.url)
        let app = env.launch()
        let win = WindowModel(shared: app)
        try await wait { app.sessions.session(id: id)?.isLoaded == true }
        let session = try XCTUnwrap(win.existingSession(for: win.currentTab))
        XCTAssertTrue(session.isDetached && session.hasRecoveredChanges)
        win.closeDetachedDocumentTab(tab, sessionID: id)
        try await wait { win.pendingUnsavedClose != nil }
        XCTAssertEqual(win.pendingUnsavedClose?.reason, .deletedRemotely)
        win.cancelUnsavedClose()
        XCTAssertTrue(win.tabs.contains { $0.id == tab })
        let kept = await app.sessions.backups?.list()
        XCTAssertEqual(kept?.map(\.id), [id])

        let copied = await win.saveLocalCopy(of: session, beforeLeaving: false)
        XCTAssertTrue(copied)
        win.closeDetachedDocumentTab(tab, sessionID: id)
        XCTAssertNil(win.pendingUnsavedClose)
        try await wait { app.sessions.session(id: id) == nil }
        let remaining = await app.sessions.backups?.list()
        XCTAssertTrue(remaining?.isEmpty == true)
    }
}

extension BackupRecoveryTests {
    func testRestoreWaitsForPresentedWindow() async throws {
        let env = try makeFixture()
        let (id, tab) = try await stage(env)
        try FileManager.default.removeItem(at: env.url)
        let app = env.launch()
        try await wait { !app.scanningBackups }
        let temporary = WindowModel(shared: app, waitsForPresentation: true)
        XCTAssertNil(app.sessions.session(id: id))
        app.unregisterWindow(temporary.windowID)
        let actual = WindowModel(shared: app, waitsForPresentation: true)
        actual.presentRecoveredDrafts()
        try await wait { app.sessions.session(id: id)?.isLoaded == true }
        XCTAssertEqual(actual.selectedID, tab)
        XCTAssertEqual(actual.existingSession(for: actual.currentTab)?.id, id)
        XCTAssertTrue(actual.existingSession(for: actual.currentTab)?.isDetached == true)
    }

    func testAlreadySavedAfterRestartIsSilent() async throws {
        let env = try makeFixture()
        let (id, _) = try await stage(env)
        try Data("新字e\u{301}\n".utf8).write(to: env.url, options: .atomic)
        let app = env.launch()
        let win = WindowModel(shared: app)
        try await wait { app.sessions.session(id: id)?.isLoaded == true }
        let session = try XCTUnwrap(win.existingSession(for: win.currentTab))
        XCTAssertFalse(session.showsRecoveryNotice || session.hasUnsavedChanges)
        let remaining = await app.sessions.backups?.list()
        XCTAssertTrue(remaining?.isEmpty == true)
        _ = await session.closeDocument()
    }

    func testRecoveryConflictSurvivesSecondRestart() async throws {
        let env = try makeFixture()
        let (id, _) = try await stage(env)
        try Data("别处的输入".utf8).write(to: env.url)
        for _ in 0..<2 {
            let app = env.launch()
            let win = WindowModel(shared: app)
            try await wait { app.sessions.session(id: id)?.isLoaded == true }
            let session = try XCTUnwrap(win.existingSession(for: win.currentTab))
            XCTAssertTrue(session.hasExternalConflict)
            XCTAssertTrue(session.document.isWriteBlocked)
            win.handleSceneDidEnterBackground()
            await app.sessions.backups?.drain()
            XCTAssertEqual(try String(contentsOf: env.url, encoding: .utf8), "别处的输入")
            await session.discardAndCloseDocument()
        }
    }
}

extension BackupRecoveryTests {
    func testTwoSessionsAtSamePathRestoreToTheirOwnTabs() async throws {
        let env = try makeFixture()
        let app = env.launch()
        let win = WindowModel(shared: app)
        win.openFile("手稿.md")
        let oldTab = win.selectedID
        let first = try XCTUnwrap(win.documentSession(for: "手稿.md"))
        await first.waitForOpening()
        first.applyExternalBatchReplacement("旧稿")
        first.markDeletedRemotely()
        await first.discardAndCloseDocument()
        try Data("新原件\n".utf8).write(to: env.url, options: .atomic)
        win.openFile("手稿.md", inNewTab: true)
        let newTab = win.selectedID
        let second = try XCTUnwrap(win.documentSession(for: "手稿.md", tabID: newTab))
        await second.waitForOpening()
        second.applyExternalBatchReplacement("新稿")
        app.sessions.backUpAll()
        await app.sessions.backups?.drain()
        await second.discardAndCloseDocument()

        let next = env.launch()
        let window = WindowModel(shared: next)
        try await wait { next.sessions.session(id: first.id)?.isLoaded == true && next.sessions.session(id: second.id)?.isLoaded == true }
        XCTAssertEqual(window.tabs.map(\.id), [oldTab, newTab])
        XCTAssertEqual(window.documentSession(for: "手稿.md", tabID: oldTab)?.currentText, "旧稿")
        XCTAssertEqual(window.documentSession(for: "手稿.md", tabID: newTab)?.currentText, "新稿")
        XCTAssertEqual(next.sessions.existingSession(for: "手稿.md")?.id, second.id)
        next.handleMemoryWarning()
        // 恢复出来的字可能是唯一一份：横幅上的「关闭标签页」先弹补救框，选「放弃更改」才删备份。
        window.closeDetachedDocumentTab(oldTab, sessionID: first.id)
        try await wait { window.pendingUnsavedClose != nil }
        XCTAssertNotNil(next.sessions.session(id: first.id))
        let request = try XCTUnwrap(window.pendingUnsavedClose)
        XCTAssertEqual(request.sessionID, first.id)
        window.resolveUnsavedClose(request, keepCopy: false)
        try await wait { next.sessions.session(id: first.id) == nil }
        let remaining = await next.sessions.backups?.list()
        XCTAssertEqual(remaining?.map(\.id), [second.id])
        _ = await next.sessions.session(id: second.id)?.closeDocument()
    }

    /// 恢复成冲突后选「保留我的版本」：原件写入恢复稿，别处的版本留成冲突副本，保存后备份清除。
    func testKeepingRecoveredTextResolvesConflictAndKeepsOtherVersion() async throws {
        let env = try makeFixture()
        let (id, _) = try await stage(env)
        try Data("别处的输入".utf8).write(to: env.url)
        let app = env.launch()
        let win = WindowModel(shared: app)
        try await wait { app.sessions.session(id: id)?.isLoaded == true }
        let session = try XCTUnwrap(win.existingSession(for: win.currentTab))
        XCTAssertTrue(session.hasExternalConflict)
        await session.resolveConflictByKeepingLocal()
        XCTAssertFalse(session.hasExternalConflict)
        XCTAssertEqual(try Data(contentsOf: env.url), Data("新字e\u{301}\n".utf8))
        let copy = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: env.url.deletingLastPathComponent(), includingPropertiesForKeys: nil
        ).first { $0.lastPathComponent.contains("冲突副本") })
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "别处的输入")
        let remaining = await app.sessions.backups?.list()
        XCTAssertTrue(remaining?.isEmpty == true)
        _ = await session.closeDocument()
    }
}
