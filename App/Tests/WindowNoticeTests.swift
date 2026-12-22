// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 后台出的错用横幅说（ADR-007「弹窗和横幅」）：不弹框，没有窗口也不丢，解决了自己收起。同一件事一条的随机序列在包里（NoticeBoardTests）。
@MainActor
final class WindowNoticeTests: XCTestCase {
    /// 存不进：几个窗口都不弹框；同一篇只有一条；页面上已经有别的横幅在说这一篇，就不用再说；存进去了自己收起。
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
        XCTAssertEqual(app.shared.currentNotice?.notice.document, docs[0].logicalPath)
        XCTAssertTrue(app.first.dialogs.all.isEmpty && app.second.dialogs.all.isEmpty)

        docs[0].hasExternalConflict = true
        XCTAssertEqual(app.shared.currentNotice?.subject, .saveFailed(docs[1].id), "冲突横幅已经在说甲了")
        docs[0].hasExternalConflict = false
        XCTAssertEqual(app.shared.currentNotice?.subject, .saveFailed(docs[0].id))
        for doc in docs {
            try setWritable(true, doc)
            let saved = await doc.flushSaveIfNeeded()
            XCTAssertTrue(saved)
            XCTAssertNotEqual(app.shared.currentNotice?.subject, .saveFailed(doc.id))
        }
        XCTAssertNil(app.shared.currentNotice)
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
            XCTAssertEqual(app.shared.currentNotice?.subject, .saveFailed(session.id))
            XCTAssertEqual(app.shared.currentNotice?.isSeen, false)
            XCTAssertTrue(win.dialogs.all.isEmpty)
            app.shared.unregisterWindow(win.windowID)
        }
        app.shared.dismissNotice(try XCTUnwrap(app.shared.currentNotice?.id))
        XCTAssertEqual(app.shared.currentNotice?.notice.title, "无法备份更改")
        app.shared.noticeWasSeen(try XCTUnwrap(app.shared.currentNotice?.id))
        XCTAssertNotNil(app.shared.currentNotice, "看过不等于关掉")
        app.shared.backupRecovered(from: .writeFailed)
        XCTAssertNil(app.shared.currentNotice)
        try setWritable(true, session)
        await session.discardAndCloseDocument()
    }

    /// 下载失败：重新下载了，上次的错不用再说。
    func testRetryingADownloadClearsItsFailure() throws {
        let app = try makeApp()
        app.shared.reportDownloadFailure(of: "iCloud:甲.md", title: "下载失败", CocoaError(.fileReadUnknown))
        app.shared.reportDownloadFailure(of: "iCloud:乙.md", title: "下载失败", CocoaError(.fileReadUnknown))
        XCTAssertTrue(app.first.dialogs.all.isEmpty)
        app.shared.willDownload("iCloud:甲.md")
        XCTAssertEqual(app.shared.notices.entries.map(\.subject), [.download("iCloud:乙.md")])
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
