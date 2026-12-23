// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 后台出的错用横幅说（ADR-007「弹窗和横幅」）：不弹框，没有窗口也不丢，解决了自己收起。同一件事一条的随机序列在包里（NoticeBoardTests）。
@MainActor
final class WindowNoticeTests: XCTestCase {
    /// 存不进：几个窗口都不弹框，同一篇只有一条，存进去了自己收起。当前页这一篇排在最前；它的页面上已经有别的横幅在说（冲突），
    /// 就不重复，可是别的页上接着说，字还是没存住。
    func testSaveFailureStaysUntilItIsSaved() async throws {
        let app = try makeApp()
        var docs: [DocumentSession] = []
        for name in ["甲", "乙"] {
            let path = try await app.store.createDocument(in: folder, named: name)
            app.first.openFile(path, inNewTab: true)
            docs.append(try await loadedSession(path, in: app.first))
            try setWritable(false, docs.last)
            try await failSaving(docs.last)
        }
        try await failSaving(docs[0])
        XCTAssertEqual(app.shared.notices.entries.map(\.subject), docs.map { .saveFailed($0.id) })
        XCTAssertTrue(app.first.dialogs.all.isEmpty && app.second.dialogs.all.isEmpty)
        XCTAssertEqual(app.first.notice?.subject, .saveFailed(docs[1].id), "停在乙这一页")
        XCTAssertEqual(app.second.notice?.notice.document, docs[0].logicalPath, "起始页上先来的在前")

        docs[1].hasExternalConflict = true
        XCTAssertEqual(app.first.notice?.subject, .saveFailed(docs[0].id), "乙的页面上有冲突横幅了")
        docs[0].hasExternalConflict = true
        XCTAssertEqual(app.second.notice?.subject, .saveFailed(docs[0].id), "停在别的页，甲进了冲突，还是没存住")
        for doc in docs {
            doc.hasExternalConflict = false
            try setWritable(true, doc)
            let saved = await doc.flushSaveIfNeeded()
            XCTAssertTrue(saved)
            XCTAssertNotEqual(app.second.notice?.subject, .saveFailed(doc.id))
        }
        XCTAssertNil(app.first.notice ?? app.second.notice)
    }

    /// 早就在那儿没人理的旧提示，不压在「保存失败」前面。
    func testMostUrgentComesFirst() async throws {
        let app = try makeApp()
        app.shared.report(CloudPreferencesSync.Notice.favoriteLimit)
        app.shared.reportDownloadFailure(of: "iCloud:甲.pdf", CocoaError(.fileReadUnknown))
        app.shared.report(PendingErrorAlert(title: "移动失败", message: "说明"))
        app.shared.report(.writeFailed)
        let path = try await app.store.createDocument(in: folder, named: "甲")
        app.first.openFile(path)
        let session = try await loadedSession(path, in: app.first)
        try setWritable(false, session)
        try await failSaving(session)
        var order: [WindowNotice.Subject] = []
        while let entry = app.second.notice {
            order.append(entry.subject)
            app.shared.dismissNotice(entry.id)
        }
        XCTAssertEqual(order.prefix(2), [.backup(.writeFailed), .saveFailed(session.id)], "备份也写不进，退出就丢字，排最前")
        XCTAssertEqual(order.suffix(2), [.download("iCloud:甲.pdf"), .sync(.favoriteLimit)])
        XCTAssertEqual(order.count, 5)
        try setWritable(true, session)
        await session.discardAndCloseDocument()
    }

    /// 新来的一条排在别的后面，或者没有地方放：横幅上看不到它，要另说一声。看过的、已经露出来的不说。
    func testNoticesBehindAnotherAreMentioned() async throws {
        let app = try makeApp()
        app.shared.report(.writeFailed)
        let shown = try XCTUnwrap(app.first.notice?.id)
        XCTAssertNil(app.first.waitingNotice(behind: shown))
        XCTAssertEqual(app.first.waitingNotice(behind: nil)?.id, shown, "没有地方放")
        app.shared.reportDownloadFailure(of: "iCloud:甲.pdf", CocoaError(.fileReadUnknown))
        let waiting = try XCTUnwrap(app.first.waitingNotice(behind: shown))
        XCTAssertEqual(waiting.notice.brief, "无法下载“甲.pdf”")
        app.shared.noticeWasSeen(waiting.id)
        XCTAssertNil(app.first.waitingNotice(behind: shown))
        app.shared.noticeWasSeen(shown)
        XCTAssertNil(app.first.waitingNotice(behind: nil))
    }

    /// 关掉横幅只是嫌它挡着：还没存住的，窗口都进了后台就放回来。存进去了的、别的提示不放。
    func testDismissedFailuresComeBack() async throws {
        let app = try makeApp()
        let path = try await app.store.createDocument(in: folder, named: "甲")
        app.first.openFile(path)
        let session = try await loadedSession(path, in: app.first)
        try setWritable(false, session)
        try await failSaving(session)
        app.shared.report(.writeFailed)
        app.shared.report(CloudPreferencesSync.Notice.quotaExceeded)
        while let entry = app.second.notice { app.shared.dismissNotice(entry.id) }
        app.shared.handleSceneDidEnterBackground(leavingScene: nil)
        XCTAssertNil(app.second.notice, "还有别的窗口在前台，不去打扰它")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        app.shared.handleSceneDidEnterBackground(leavingScene: scene)
        XCTAssertEqual(Set(app.shared.notices.entries.map(\.subject)), [.saveFailed(session.id), .backup(.writeFailed)])
        XCTAssertEqual(app.second.notice?.isSeen, false)

        while let entry = app.second.notice { app.shared.dismissNotice(entry.id) }
        try setWritable(true, session)
        let saved = await session.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        app.shared.backupRecovered(from: .writeFailed)
        app.shared.handleSceneDidEnterBackground(leavingScene: scene)
        XCTAssertNil(app.second.notice)
    }

    /// 冲突里点「保留我的版本」却写不进：冲突横幅还占着，存不进的横幅不出，要另说一声。
    func testKeepingTheLocalVersionSaysWhenItCannotWrite() async throws {
        let app = try makeApp()
        let path = try await app.store.createDocument(in: folder, named: "甲")
        app.first.openFile(path)
        let session = try await loadedSession(path, in: app.first)
        session.applyExternalBatchReplacement("本机的字\n")
        try Data("别处的字\n".utf8).write(to: session.fileURL, options: .atomic)
        await session.scheduleExternalModificationCheck(force: true).value
        XCTAssertTrue(session.hasExternalConflict)
        try setWritable(false, session)
        app.first.toastMessage = nil
        await session.resolveConflictByKeepingLocal()
        XCTAssertTrue(session.hasExternalConflict)
        XCTAssertEqual(app.first.toastMessage, "无法写入原文件，请检查磁盘空间或权限后重试。")
        XCTAssertNil(app.first.notice)
        try setWritable(true, session)
        await session.discardAndCloseDocument()
    }

    /// 点「重试」：还是写不进，横幅一个字不变，要说一声；写进去了横幅收起；这时才发现别处改过，就不说空间和权限。
    func testRetryingSaysSoWhenItStillCannotSave() async throws {
        let app = try makeApp()
        let path = try await app.store.createDocument(in: folder, named: "甲")
        app.first.openFile(path)
        let session = try await loadedSession(path, in: app.first)
        func retry() async throws -> String? {
            app.first.toastMessage = nil
            await app.first.retrySaving(session.id, for: try XCTUnwrap(app.first.notice?.id))
            return app.first.toastMessage
        }
        try setWritable(false, session)
        try await failSaving(session)
        var said = try await retry()
        XCTAssertEqual(said, "仍然无法保存，请检查磁盘空间或权限。")
        XCTAssertNotNil(app.first.notice)
        try setWritable(true, session)
        said = try await retry()
        XCTAssertNil(said)
        XCTAssertNil(app.first.notice)

        try setWritable(false, session)
        try await failSaving(session)
        try Data("别处的字\n".utf8).write(to: session.fileURL, options: .atomic)
        said = try await retry()
        XCTAssertTrue(session.hasExternalConflict)
        XCTAssertNil(said, "有冲突横幅了，不是空间和权限的事")
        await session.discardAndCloseDocument()
    }

    /// 收藏、设置读不出：没开同步时标记一直在，露出来过就不再每次启动都说；又读不出一次，再说。
    func testUnreadablePreferencesAreToldOnce() throws {
        let suite = "mdmde.notices.\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let documents = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: documents)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        func launch() -> SharedAppStore {
            SharedAppStore(store: WorkspaceStore(defaults: defaults, documentsDirectoryURL: documents), defaults: defaults)
        }
        // 收藏读不出时启动就重写了；设置读不出时原数据留在原处，每次启动都会再读不出一次，也只说一次
        for (key, data) in [("mdmde_favoriteEntries_v2", "读不出一"), ("mdmde_editorPrefs_v1", "读不出二"), ("mdmde_editorPrefs_v1", "读不出三")] {
            defaults.set(Data(data.utf8), forKey: key)
            XCTAssertEqual(launch().currentNotice?.subject, .unreadablePreferences)
            let again = launch()
            XCTAssertEqual(again.currentNotice?.subject, .unreadablePreferences, "没露出来过，不算说过")
            again.noticeWasSeen(try XCTUnwrap(again.currentNotice?.id))
            XCTAssertNil(launch().currentNotice)
        }
    }

    /// 存不进以后原件又被删了：停在别的页的窗口接着说，字还没保住；另存过副本，就不用再说了。
    func testSaveFailureOfADeletedOriginalEndsOnceACopyIsKept() async throws {
        let app = try makeApp()
        let path = try await app.store.createDocument(in: folder, named: "甲")
        app.first.openFile(path)
        let session = try await loadedSession(path, in: app.first)
        try setWritable(false, session)
        try await failSaving(session)
        session.detach(.deletedRemotely)
        XCTAssertNil(app.first.notice, "这一页有「原文件不可用」的横幅")
        XCTAssertEqual(app.second.notice?.subject, .saveFailed(session.id))
        try setWritable(true, session)
        await app.first.saveLocalCopy(of: session, beforeLeaving: false)
        XCTAssertNil(app.second.notice)
        await session.discardAndCloseDocument()
    }

    /// 界面上的横幅跟着变，每一种收起、换一条都有通知，不用等别的事来刷新。
    func testTheBannerFollowsEveryChange() async throws {
        let app = try makeApp()
        var docs: [DocumentSession] = []
        for name in ["甲", "乙", "丙"] {
            let path = try await app.store.createDocument(in: folder, named: name)
            app.first.openFile(path, inNewTab: true)
            docs.append(try await loadedSession(path, in: app.first))
        }
        let first = Watcher(app.first), second = Watcher(app.second)
        func expect(_ inFirst: WindowNotice.Subject?, _ inSecond: WindowNotice.Subject?, _ note: String, line: UInt = #line) async throws {
            for _ in 0..<100 where first.subject != inFirst || second.subject != inSecond { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(first.subject, inFirst, "停在丙的窗口：\(note)", line: line)
            XCTAssertEqual(second.subject, inSecond, "起始页：\(note)", line: line)
            XCTAssertEqual([app.first.notice?.subject, app.second.notice?.subject], [inFirst, inSecond], note, line: line)
        }
        let failed = docs.map { WindowNotice.Subject.saveFailed($0.id) }
        for doc in docs { try setWritable(false, doc) }
        try await failSaving(docs[0])
        try await expect(failed[0], failed[0], "甲存不进")
        try await failSaving(docs[2])
        try await expect(failed[2], failed[0], "丙也存不进")
        docs[2].hasExternalConflict = true
        try await expect(failed[0], failed[0], "丙进了冲突")
        docs[2].hasExternalConflict = false
        try await expect(failed[2], failed[0], "冲突没有了")
        app.first.selectTab(try XCTUnwrap(app.first.tabs.first { $0.documentPath == docs[1].logicalPath }).id)
        try await expect(failed[0], failed[0], "切到乙")
        app.first.selectTab(try XCTUnwrap(app.first.tabs.first { $0.documentPath == docs[2].logicalPath }).id)
        try await expect(failed[2], failed[0], "切回丙")
        try setWritable(true, docs[0])
        let saved = await docs[0].flushSaveIfNeeded()
        XCTAssertTrue(saved)
        try await expect(failed[2], failed[2], "甲存进去了")
        docs[2].detach(.deletedRemotely)
        try await expect(nil, failed[2], "丙的原件没了")
        await app.first.saveLocalCopy(of: docs[2], beforeLeaving: false)
        try await expect(nil, nil, "丙另存过副本")
        try await failSaving(docs[1])
        try await expect(failed[1], failed[1], "乙存不进")
        await docs[1].discardAndCloseDocument()
        try await expect(nil, nil, "乙放弃了")
        app.shared.report(.writeFailed)
        try await expect(.backup(.writeFailed), .backup(.writeFailed), "备份写不进")
        app.shared.dismissNotice(try XCTUnwrap(app.first.notice?.id))
        try await expect(nil, nil, "关掉了")
    }

    /// 照界面的方式盯着：只有收到变化的通知才重新读。
    @MainActor private final class Watcher {
        private(set) var subject: WindowNotice.Subject?
        private var task: Task<Void, Never>?

        init(_ window: WindowModel) {
            task = Task { [weak self] in
                for await subject in Observations({ window.notice?.subject }) { self?.subject = subject }
            }
        }

        isolated deinit { task?.cancel() }
    }

    /// 出错的时候一个窗口都没有：留着，下一个窗口看得到。窗口开开关关，没看过就不算看过，关掉了才去掉。
    func testNoticesOutliveTheirWindows() async throws {
        let app = try makeApp()
        let path = try await app.store.createDocument(in: folder, named: "甲")
        app.first.openFile(path)
        let session = try await loadedSession(path, in: app.first)
        for win in [app.first, app.second] { app.shared.unregisterWindow(win.windowID) }
        try setWritable(false, session)
        try await failSaving(session)
        app.shared.report(.writeFailed)
        for _ in 0..<2 {
            let win = WindowModel(shared: app.shared, isPrimaryWindow: false)
            XCTAssertEqual(win.notice?.subject, .backup(.writeFailed))
            XCTAssertEqual(win.notice?.isSeen, false)
            XCTAssertTrue(win.dialogs.all.isEmpty)
            app.shared.unregisterWindow(win.windowID)
        }
        app.shared.noticeWasSeen(try XCTUnwrap(app.shared.currentNotice?.id))
        XCTAssertEqual(app.shared.currentNotice?.notice.title, "无法备份更改", "看过不等于关掉")
        app.shared.backupRecovered(from: .writeFailed)
        XCTAssertEqual(app.shared.currentNotice?.notice.title, "保存失败")
        app.shared.dismissNotice(try XCTUnwrap(app.shared.currentNotice?.id))
        XCTAssertNil(app.shared.currentNotice)
        try setWritable(true, session)
        await session.discardAndCloseDocument()
    }

    /// 下载失败：说清是哪个文件；重新下载了、别的路上已经下载下来了，都不用再说。
    func testDownloadFailureGoesAwayOnceItIsHere() async throws {
        let app = try makeApp()
        app.shared.reportDownloadFailure(of: "iCloud:甲.pdf", CocoaError(.fileReadUnknown))
        app.shared.reportDownloadFailure(of: "iCloud:乙.pdf", CocoaError(.fileReadUnknown))
        XCTAssertTrue(app.first.dialogs.all.isEmpty)
        XCTAssertEqual(app.first.notice?.notice.title, "无法下载“甲.pdf”")
        app.shared.willDownload("iCloud:甲.pdf")
        XCTAssertEqual(app.first.notice?.subject, .download("iCloud:乙.pdf"))
        app.shared.willDownload("iCloud:乙.pdf")
        let here = try await app.store.createDocument(in: folder, named: "已经在本机")
        app.shared.reportDownloadFailure(of: here, CocoaError(.fileReadUnknown))
        XCTAssertNil(app.first.notice)
    }

    // MARK: - 工具

    private let folder = WorkspaceStore.defaultWorkspaceName

    private func makeApp() throws -> (store: WorkspaceStore, shared: SharedAppStore, first: WindowModel, second: WindowModel) {
        let suite = "mdmde.notices.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: root.appending(path: "Documents", directoryHint: .isDirectory))
        let shared = SharedAppStore(store: store, defaults: defaults)
        return (store, shared, WindowModel(shared: shared, isPrimaryWindow: false), WindowModel(shared: shared, isPrimaryWindow: false))
    }

    private func setWritable(_ isWritable: Bool, _ session: DocumentSession?) throws {
        try FileManager.default.setAttributes([.posixPermissions: isWritable ? 0o644 : 0o444], ofItemAtPath: XCTUnwrap(session).fileURL.path)
    }

    private func failSaving(_ session: DocumentSession?) async throws {
        let session = try XCTUnwrap(session)
        session.applyExternalBatchReplacement("写不进的字\(UUID().uuidString)\n")
        let saved = await session.flushSaveIfNeeded()
        XCTAssertFalse(saved)
        XCTAssertNotNil(session.lastSaveError)
    }

    private func loadedSession(_ path: String, in win: WindowModel) async throws -> DocumentSession {
        let session = try XCTUnwrap(win.documentSession(for: path))
        for _ in 0..<500 where !session.isLoaded { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(session.isLoaded)
        return session
    }
}
