// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

@MainActor
final class BackupRecoveryTests: XCTestCase {
    struct Fixture {
        /// 这条用例的目录。`root`是里面的一个文件夹，当作App的数据容器。
        let home: URL
        var root: URL
        let defaults: UserDefaults
        /// 文稿在列表里的路径，和它在文稿目录里的实际位置。
        let path: WorkspacePath
        let location: String
        var folder: URL { root.appending(path: "Library/Application Support/Backups") }
        var url: URL { root.appending(path: "Documents").appending(path: location) }

        @MainActor
        func launch(securityScope: SecurityScopeSystem = .live) -> SharedAppStore {
            let store = WorkspaceStore(
                defaults: defaults, documentsDirectoryURL: root.appending(path: "Documents"), securityScope: securityScope,
                newFolderID: TestFolderID.maker(defaults)
            )
            return SharedAppStore(store: store, defaults: defaults, backupDirectory: folder)
        }

        /// App更新、重装：系统给数据容器换一个目录名，里面的文件原样搬过去。
        mutating func moveContainer() throws {
            let next = home.appending(path: UUID().uuidString)
            try FileManager.default.moveItem(at: root, to: next)
            root = next
        }
    }

    private func makeFixture(path: WorkspacePath = "手稿.md", location: String? = nil) throws -> Fixture {
        let name = "mdmde.backup.\(UUID().uuidString)"
        let home = URL.temporaryDirectory.appending(path: name)
        let env = Fixture(
            home: home, root: home.appending(path: UUID().uuidString), defaults: MemoryDefaults(),
            path: path, location: location ?? path.inner
        )
        try FileManager.default.createDirectory(at: env.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("原文\n".utf8).write(to: env.url)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: home)
        }
        return env
    }

    private func stage(_ env: Fixture, convert: Bool = false) async throws -> (SessionID, UUID) {
        let app = env.launch()
        let window = WindowModel(shared: app)
        window.openFile(env.path)
        let doc = try XCTUnwrap(window.documentSession(for: env.path))
        await doc.waitForOpening()
        if convert {
            XCTAssertNotNil(doc.encoding.shownAs)
            await doc.convertToUTF8AndEdit(from: doc.encoding.shownAs ?? "")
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
        try await waitUntil { !app.scanningBackups }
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

    /// 看着预览标签页退出，写的字没存进去，原文件又没了：重开以后只留文稿页那一个标签页，字恢复在它上面，而且就在眼前，不落到别的标签页。
    func testDraftBehindAPreviewTabComesBackInFront() async throws {
        let env = try makeFixture()
        try Data("别的\n".utf8).write(to: env.root.appending(path: "Documents/别的.md"))
        let first = env.launch(), before = WindowModel(shared: first)
        before.openFile("别的.md")
        before.openFile(env.path, inNewTab: true)
        let home = before.selectedID, doc = try XCTUnwrap(before.documentSession(for: env.path))
        await doc.waitForOpening()
        before.showPreview(.newTab, allowsSplit: true)
        XCTAssertEqual(before.tabs.count, 3)
        doc.applyExternalBatchReplacement("新字\n")
        first.sessions.backUpAll()
        await first.sessions.backups?.drain()
        await doc.discardAndCloseDocument()
        try FileManager.default.removeItem(at: env.url)

        let app = env.launch(), window = WindowModel(shared: app)
        try await waitUntil { app.sessions.session(id: doc.id)?.isLoaded == true }
        XCTAssertEqual(window.tabs.map(\.currentPage), [.document("别的.md"), .document(env.path)])
        XCTAssertEqual(window.selectedID, home)
        let draft = try XCTUnwrap(window.existingSession(for: window.currentTab))
        XCTAssertEqual(draft.currentText, "新字\n")
        XCTAssertTrue(draft.showsRecoveryNotice)
        await draft.discardAndCloseDocument()
    }

    func testConversion() async throws {
        let env = try makeFixture()
        try XCTUnwrap("原文\n".data(using: .utf16)).write(to: env.url)
        let (id, _) = try await stage(env, convert: true)
        let app = env.launch()
        let window = WindowModel(shared: app)
        try await waitUntil { app.sessions.session(id: id)?.isLoaded == true }
        let doc = try XCTUnwrap(window.existingSession(for: window.currentTab))
        XCTAssertFalse(doc.encoding.isReadOnly)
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
        try await waitUntil { app.sessions.session(id: id)?.isLoaded == true }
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
        try await waitUntil { !app.scanningBackups }
        XCTAssertEqual(app.currentNotice?.notice.title, "无法读取备份", "还没有窗口，先留着")
        let first = WindowModel(shared: app)
        XCTAssertNil(first.pendingErrorAlert, "后台出的错不弹框")
        app.unregisterWindow(first.windowID)
        let second = WindowModel(shared: app)
        XCTAssertEqual(app.currentNotice?.notice.title, "无法读取备份", "窗口关了不跟着丢")
        app.dismissNotice(try XCTUnwrap(app.currentNotice?.id))
        _ = await app.sessions.backups?.list()
        XCTAssertNil(app.currentNotice)
        XCTAssertNil(second.pendingErrorAlert)
        XCTAssertEqual(try Data(contentsOf: damaged), Data([0]))
    }

    /// 认不出的备份原样留着，但提示过的同一份下次启动不再提示；新出现的另提示一次。
    func testUnreadableNoticeShowsOncePerRecord() async throws {
        let env = try makeFixture()
        try FileManager.default.createDirectory(at: env.folder, withIntermediateDirectories: true)
        let damaged = env.folder.appending(path: UUID().uuidString + ".json")
        try Data([0]).write(to: damaged)
        func launchAndScan() async throws -> SharedAppStore {
            let app = env.launch()
            try await waitUntil { !app.scanningBackups }
            return app
        }
        let first = try await launchAndScan()
        XCTAssertEqual(first.currentNotice?.notice.title, "无法读取备份")
        // 露出来过，没关掉就结束，下次照样提示
        first.noticeWasSeen(try XCTUnwrap(first.currentNotice?.id))
        let again = try await launchAndScan()
        XCTAssertEqual(again.currentNotice?.notice.title, "无法读取备份")
        again.dismissNotice(try XCTUnwrap(again.currentNotice?.id))
        let quiet = try await launchAndScan()
        XCTAssertNil(quiet.currentNotice)
        try Data([1]).write(to: env.folder.appending(path: UUID().uuidString + ".json"))
        let fresh = try await launchAndScan()
        XCTAssertEqual(fresh.currentNotice?.notice.title, "无法读取备份")
        XCTAssertEqual(try Data(contentsOf: damaged), Data([0]))
    }

    /// 恢复出来的只读页上点「关闭标签页」先问；另存过副本以后直接关。
    func testClosingRecoveredReadOnlyPageAsksFirst() async throws {
        let env = try makeFixture()
        let (id, tab) = try await stage(env)
        try FileManager.default.removeItem(at: env.url)
        let app = env.launch()
        let win = WindowModel(shared: app)
        try await waitUntil { app.sessions.session(id: id)?.isLoaded == true }
        let session = try XCTUnwrap(win.existingSession(for: win.currentTab))
        XCTAssertTrue(session.isDetached && session.hasRecoveredChanges)
        win.closeDetachedDocumentTab(tab, sessionID: id)
        try await waitUntil { win.pendingUnsavedClose != nil }
        XCTAssertEqual(win.pendingUnsavedClose?.reason, .deletedRemotely)
        win.cancelUnsavedClose()
        XCTAssertTrue(win.tabs.contains { $0.id == tab })
        let kept = await app.sessions.backups?.list()
        XCTAssertEqual(kept?.map(\.id), [id])

        let copied = await win.saveLocalCopy(of: session, beforeLeaving: false)
        XCTAssertTrue(copied)
        win.closeDetachedDocumentTab(tab, sessionID: id)
        XCTAssertNil(win.pendingUnsavedClose)
        try await waitUntil { app.sessions.session(id: id) == nil }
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
        try await waitUntil { !app.scanningBackups }
        let temporary = WindowModel(shared: app, waitsForPresentation: true)
        XCTAssertNil(app.sessions.session(id: id))
        app.unregisterWindow(temporary.windowID)
        let actual = WindowModel(shared: app, waitsForPresentation: true)
        actual.presentRecoveredDrafts()
        try await waitUntil { app.sessions.session(id: id)?.isLoaded == true }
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
        try await waitUntil { app.sessions.session(id: id)?.isLoaded == true }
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
            try await waitUntil { app.sessions.session(id: id)?.isLoaded == true }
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
        first.detach(.deletedRemotely)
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
        try await waitUntil { next.sessions.session(id: first.id)?.isLoaded == true && next.sessions.session(id: second.id)?.isLoaded == true }
        XCTAssertEqual(window.tabs.map(\.id), [oldTab, newTab])
        XCTAssertEqual(window.documentSession(for: "手稿.md", tabID: oldTab)?.currentText, "旧稿")
        XCTAssertEqual(window.documentSession(for: "手稿.md", tabID: newTab)?.currentText, "新稿")
        XCTAssertEqual(next.sessions.existingSession(for: "手稿.md")?.id, second.id)
        next.handleMemoryWarning()
        // 恢复出来的字可能是唯一一份：横幅上的「关闭标签页」先弹补救框，选「放弃更改」才删备份。
        window.closeDetachedDocumentTab(oldTab, sessionID: first.id)
        try await waitUntil { window.pendingUnsavedClose != nil }
        XCTAssertNotNil(next.sessions.session(id: first.id))
        let request = try XCTUnwrap(window.pendingUnsavedClose)
        XCTAssertEqual(request.sessionID, first.id)
        window.resolveUnsavedClose(request, keepCopy: false)
        try await waitUntil { next.sessions.session(id: first.id) == nil }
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
        try await waitUntil { app.sessions.session(id: id)?.isLoaded == true }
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

// MARK: - App更新以后数据容器换了地址

extension BackupRecoveryTests {
    /// 原件还是那一个：没存的字回到原来的页，接着写，存进现在的容器。放在根目录、子文件夹、逻辑名字和磁盘上不一样的
    /// 文件夹（磁盘上叫inbox，列表里避开保留名）都一样；窗口先到、备份先列好也都一样。
    func testDraftStaysEditableAfterTheContainerMoves() async throws {
        for (path, location) in [
            ("手稿.md", "手稿.md"), ("斟酌笔记/日记/手稿.md", "斟酌笔记/日记/手稿.md"), ("inbox 2/手稿.md", "inbox/手稿.md"),
        ] as [(WorkspacePath, String)] {
            for windowComesFirst in [true, false] {
                let what = "\(path.address)，\(windowComesFirst ? "窗口先到" : "备份先列好")"
                var env = try makeFixture(path: path, location: location)
                let (id, tab) = try await stage(env)
                try env.moveContainer()
                let app = env.launch()
                if !windowComesFirst { try await waitUntil { !app.scanningBackups } }
                let window = WindowModel(shared: app)
                try await waitUntil { app.sessions.session(id: id)?.isLoaded == true }
                XCTAssertEqual(window.selectedID, tab, what)
                let doc = try XCTUnwrap(window.existingSession(for: window.currentTab), what)
                XCTAssertFalse(doc.isDetached || doc.hasExternalConflict, what)
                XCTAssertTrue(doc.canEdit && doc.showsRecoveryNotice, what)
                XCTAssertEqual(Array(doc.currentText.utf8), Array("新字e\u{301}\n\n".utf8), what)
                doc.applyExternalBatchReplacement("更新以后接着写\n")
                let saved = await doc.flushSaveIfNeeded()
                XCTAssertTrue(saved, what)
                XCTAssertEqual(try String(contentsOf: env.url, encoding: .utf8), "更新以后接着写\n", what)
                let remaining = await app.sessions.backups?.list()
                XCTAssertTrue(remaining?.isEmpty == true, what)
                _ = await doc.closeDocument()
            }
        }
    }

    /// 同一个位置成了另一个文件，内容一样也进冲突，不写进去。
    func testReplacedOriginalInTheMovedContainerIsAConflict() async throws {
        var env = try makeFixture()
        let (id, _) = try await stage(env)
        try env.moveContainer()
        try FileManager.default.removeItem(at: env.url)
        try Data("原文\n".utf8).write(to: env.url)
        let app = env.launch()
        let window = WindowModel(shared: app)
        try await waitUntil { app.sessions.session(id: id)?.isLoaded == true }
        let doc = try XCTUnwrap(window.existingSession(for: window.currentTab))
        XCTAssertTrue(doc.hasExternalConflict && doc.document.isWriteBlocked)
        XCTAssertEqual(Array(doc.currentText.utf8), Array("新字e\u{301}\n\n".utf8))
        let saved = await doc.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertEqual(try String(contentsOf: env.url, encoding: .utf8), "原文\n")
        await doc.discardAndCloseDocument()
    }

    /// 原件不在了：只读页，字还在。记着的地址是现在的容器，预览靠它找文稿旁边的图片；另存也存进现在的容器。
    func testMissingOriginalInTheMovedContainerStaysReadOnly() async throws {
        var env = try makeFixture(path: "斟酌笔记/日记/手稿.md")
        let (id, _) = try await stage(env)
        try env.moveContainer()
        try FileManager.default.removeItem(at: env.url)
        let app = env.launch()
        let window = WindowModel(shared: app)
        try await waitUntil { app.sessions.session(id: id)?.isLoaded == true }
        let doc = try XCTUnwrap(app.sessions.session(id: id))
        XCTAssertTrue(doc.isDetached && doc.showsRecoveryNotice && doc.hasUnkeptChanges)
        XCTAssertTrue(PathIdentity.equalsDiskURL(doc.originalURL, env.url), doc.originalURL.path)
        let copied = await window.saveLocalCopy(of: doc, beforeLeaving: false)
        XCTAssertTrue(copied)
        XCTAssertFalse(FileManager.default.fileExists(atPath: env.url.path))
        let copies = try FileManager.default.contentsOfDirectory(at: app.store.builtInRootURL, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("手稿") }
        XCTAssertEqual(try copies.map { try String(contentsOf: $0, encoding: .utf8) }, ["新字e\u{301}\n"])
    }

    /// 外部文件夹不放宽：文件夹搬走了，书签跟得过去，名字、内容、文件标识都没变，地址对不上仍按换了地方处理。
    func testDraftInAMovedExternalFolderStaysReadOnly() async throws {
        let env = try makeFixture()
        let ledger = FolderAccessLedger()
        let folder = env.home.appending(path: "外面/资料", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("原文\n".utf8).write(to: folder.appending(path: "稿.md"))
        let app = env.launch(securityScope: ledger.system)
        _ = try await app.store.mountExternalFolder(url: folder)
        let first = WindowModel(shared: app)
        first.openFile("External://资料/稿.md")
        let old = try XCTUnwrap(first.documentSession(for: "External://资料/稿.md"))
        await old.waitForOpening()
        old.applyExternalBatchReplacement("没存的字")
        app.sessions.backUpAll()
        await app.sessions.backups?.drain()
        await old.discardAndCloseDocument()

        let moved = env.home.appending(path: "别处/资料", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: folder, to: moved)
        let next = env.launch(securityScope: ledger.system)
        let window = WindowModel(shared: next)
        try await waitUntil { next.sessions.session(id: old.id)?.isLoaded == true }
        XCTAssertTrue(next.store.isFile("External://资料/稿.md"), "文件夹已经按书签接回来")
        let doc = try XCTUnwrap(window.tabs.lazy.compactMap { window.existingSession(for: $0) }.first { $0.id == old.id })
        XCTAssertTrue(doc.isDetached)
        XCTAssertEqual(doc.currentText, "没存的字")
        let saved = await doc.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertEqual(try String(contentsOf: moved.appending(path: "稿.md"), encoding: .utf8), "原文\n")
    }
}
