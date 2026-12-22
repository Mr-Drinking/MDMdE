// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 文件操作做得慢的时候，文件列表里哪一行转圈、能不能取消，取消以后怎么样。停不停得下来本身的规则在包里的 `FileOperationTests`。
@MainActor
final class FileActivityTests: XCTestCase {
    // MARK: - 取消

    /// 每一种操作：提供器不回应时，那一行转圈、能取消；取消当场不转了，磁盘没变，不弹提示；提供器回来以后不补做；再做一次照常做成。
    func testEveryWaitingOperationCanBeCancelledFromItsRow() async throws {
        struct Case {
            let name: String, kind: FileActivity.Kind, row: String, start: @MainActor (WindowModel) -> Void
            let isDone: (Env) -> Bool
        }
        let cases: [Case] = [
            Case(name: "新建文稿", kind: .create, row: "甲夹", start: { $0.createDocument(at: .folder("甲夹"), named: "新") }) { $0.has("甲夹/新.md") },
            Case(name: "新建文件夹", kind: .create, row: "甲夹", start: { $0.createFolder(at: .folder("甲夹"), named: "新夹") }) { $0.has("甲夹/新夹") },
            Case(name: "地址栏里新建", kind: .create, row: "甲夹", start: { $0.createDocumentAtFullPath("甲夹/里面/新.md") }) { $0.has("甲夹/里面/新.md") },
            Case(name: "导入", kind: .importing, row: "甲夹", start: { window in
                guard let target = try? window.store.importDestinationSnapshot(.folder("甲夹")) else { return XCTFail("定不下目标") }
                window.handleFileImporterResult(.success([window.store.documentsDirectoryURL.appending(path: "../外来.md")]), request: .importFiles(into: target))
            }) { $0.has("甲夹/外来.md") },
            Case(name: "粘贴", kind: .paste, row: "甲夹", start: {
                $0.setFileClipboard(.copy, path: "乙夹/乙稿.md")
                $0.pasteFileTreeItem(intoFolder: "甲夹")
            }) { $0.has("甲夹/乙稿.md") && $0.has("乙夹/乙稿.md") },
            Case(name: "改名", kind: .rename, row: "甲夹/稿.md", start: { $0.rename(path: "甲夹/稿.md", to: "改了.md") }) { $0.has("甲夹/改了.md") && !$0.has("甲夹/稿.md") },
            Case(name: "复制", kind: .duplicate, row: "甲夹/稿.md", start: { $0.duplicate(path: "甲夹/稿.md") }) { $0.has("甲夹/稿副本.md") },
            Case(name: "移动", kind: .move, row: "乙夹/乙稿.md", start: { $0.move(paths: ["乙夹/乙稿.md"], toFolder: "甲夹") }) { $0.has("甲夹/乙稿.md") && !$0.has("乙夹/乙稿.md") },
            Case(name: "永久删除", kind: .delete, row: "甲夹/稿.md", start: { window in
                let request = window.makeDeleteRequest(["甲夹/稿.md"], permanently: true)
                window.pendingDeleteRequest = request
                window.confirmDelete(request)
            }) { !$0.has("甲夹/稿.md") },
        ]
        // 都等在同一段时间里，不一种一种地等
        var waiting: [(Case, Env, [String], DispatchSemaphore)] = []
        for item in cases {
            let env = try makeEnv()
            let before = env.contents, lock = try await holdCopyDirectory(env.documents.appending(path: "甲夹"))
            item.start(env.window)
            waiting.append((item, env, before, lock))
        }
        for (item, env, before, lock) in waiting {
            try await waitUntil(item.name) { env.window.fileActivities(on: item.row).first?.canCancel == true }
            let activity = try XCTUnwrap(env.window.fileActivities(on: item.row).first, item.name)
            XCTAssertEqual(activity.kind, item.kind, item.name)
            env.window.shared.fileActivities.cancel(activity)
            XCTAssertTrue(env.window.fileActivities(on: item.row).isEmpty, "\(item.name)：取消了还在转")
            lock.signal()
            XCTAssertEqual(env.contents, before, item.name)
        }
        try await Task.sleep(for: .milliseconds(300))
        for (item, env, before, _) in waiting {
            XCTAssertEqual(env.contents, before, "\(item.name)：放开以后又补做了")
            XCTAssertNil(env.window.pendingErrorAlert, "\(item.name)：\(env.window.pendingErrorAlert?.message ?? "")")
            item.start(env.window)
        }
        for (item, env, _, _) in waiting {
            try await waitUntil("\(item.name)：再做一次") { item.isDone(env) }
            XCTAssertNil(env.window.pendingErrorAlert, item.name)
        }
    }

    /// 移到「最近删除」由系统自己做，开始了就停不下来：转圈，没有取消；硬要取消也不管用，照常做完。
    func testTrashingShowsProgressWithoutCancel() async throws {
        let gate = DispatchSemaphore(value: 0)
        let env = try makeEnv(whileTrashing: { _ = gate.wait(timeout: .now() + 10) })
        let request = env.window.makeDeleteRequest(["甲夹/稿.md"])
        env.window.pendingDeleteRequest = request
        env.window.confirmDelete(request)
        try await waitUntil { !env.window.fileActivities(on: "甲夹/稿.md").isEmpty }
        let activity = try XCTUnwrap(env.window.fileActivities(on: "甲夹/稿.md").first)
        try await waitUntil { !activity.canCancel }
        env.window.shared.fileActivities.cancel(activity)
        XCTAssertFalse(env.window.fileActivities(on: "甲夹/稿.md").isEmpty, "没停住，照旧转圈")
        gate.signal()
        try await waitUntil { !env.has("甲夹/稿.md") && env.window.shared.fileActivities.slow.isEmpty }
        XCTAssertFalse(env.store.isFile("甲夹/稿.md"))
        XCTAssertNil(env.window.pendingErrorAlert)
    }

    /// 一次导入三篇，第一篇放进来了，第二篇的原件停着：取消以后第一篇留着、列表里看得到，后面的不拷。
    func testCancellingABatchKeepsWhatIsDone() async throws {
        let env = try makeEnv()
        let folder = env.root.appending(path: "外面", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sources = try ["一", "二", "三"].map { name in
            let url = folder.appending(path: "\(name).md")
            try Data("\(name)\n".utf8).write(to: url)
            return url
        }
        let release = try await hold(sources[1])
        let target = try env.store.importDestinationSnapshot(.folder("甲夹"))
        env.window.handleFileImporterResult(.success(sources), request: .importFiles(into: target))
        try await waitUntil { env.has("甲夹/一.md") && env.window.fileActivities(on: "甲夹").first?.canCancel == true }
        env.window.shared.fileActivities.cancel(try XCTUnwrap(env.window.fileActivities(on: "甲夹").first))
        try await waitUntil { env.store.isFile("甲夹/一.md") }
        release.signal()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(env.contents.filter { $0.hasPrefix("甲夹/") }, ["甲夹/一.md", "甲夹/稿.md"])
        XCTAssertNil(env.window.pendingErrorAlert)
    }

    /// 一次移动两篇，第一篇移过去了，第二篇停着：取消以后，第一篇的标签页跟到新位置，第二篇留在原处。
    func testCancellingABatchMoveCarriesTheMovedTabsAlong() async throws {
        let env = try makeEnv()
        try Data("还有一篇\n".utf8).write(to: env.documents.appending(path: "甲夹/另一篇.md"))
        await env.store.rescanAllWorkspacesAsync()
        env.window.openFile("甲夹/另一篇.md")
        let session = try XCTUnwrap(env.window.documentSession(for: "甲夹/另一篇.md"))
        try await waitUntil { session.isLoaded }
        let release = try await hold(env.documents.appending(path: "甲夹/稿.md"))
        env.window.move(paths: ["甲夹/另一篇.md", "甲夹/稿.md"], toFolder: "乙夹")
        try await waitUntil { env.has("乙夹/另一篇.md") && env.window.fileActivities(on: "甲夹/稿.md").first?.canCancel == true }
        env.window.shared.fileActivities.cancel(try XCTUnwrap(env.window.fileActivities(on: "甲夹/稿.md").first))
        try await waitUntil { env.window.currentDocument == "乙夹/另一篇.md" }
        release.signal()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(env.has("甲夹/稿.md"))
        XCTAssertFalse(env.has("乙夹/稿.md"))
        XCTAssertNil(env.window.pendingErrorAlert)
    }

    /// 开着的一篇有没存的字，提供器不回应时给它改名，页面停在「正在处理文稿…」。取消以后马上回来，能接着写；不接着写的，
    /// 没存的字也不丢。提供器回来以后照常存进原来的名字，不会又改了名。
    func testCancellingARenameGivesThePageBack() async throws {
        var waiting: [(Env, DocumentSession, DispatchSemaphore, String)] = []
        let path = "甲夹/稿.md"
        for keepsTyping in [true, false] {
            let env = try makeEnv()
            env.window.openFile(path)
            let session = try XCTUnwrap(env.window.documentSession(for: path))
            try await waitUntil { session.isLoaded }
            // 占着读：写不进去，编辑照常。占着写的话，系统会先锁住编辑，打不进字
            let lock = try await hold(env.documents.appending(path: path), reading: true)
            session.applyExternalBatchReplacement("没存的字\n")
            XCTAssertTrue(session.hasUnsavedChanges)
            env.window.rename(path: path, to: "改了.md")
            XCTAssertTrue(env.window.fileActivities(on: path).isEmpty, "半秒以内不显示")
            waiting.append((env, session, lock, keepsTyping ? "接着写的字\n" : "没存的字\n"))
        }
        for (env, session, lock, text) in waiting {
            try await waitUntil { env.window.fileActivities(on: path).first?.canCancel == true }
            XCTAssertNil(env.window.documentSession(for: path), "正在关")
            XCTAssertTrue(session.isSaving && !session.isClosed, "要停在存盘上")
            env.window.shared.fileActivities.cancel(try XCTUnwrap(env.window.fileActivities(on: path).first))
            XCTAssertTrue(env.window.documentSession(for: path) === session, "页面没有马上回来")
            XCTAssertTrue(session.canEdit)
            XCTAssertEqual(session.currentText, "没存的字\n")
            if text != session.currentText { session.applyExternalBatchReplacement(text) }
            lock.signal()
        }
        for (env, session, _, text) in waiting {
            try await waitUntil { (try? String(contentsOf: env.documents.appending(path: path), encoding: .utf8)) == text }
            XCTAssertFalse(env.has("甲夹/改了.md"))
            XCTAssertEqual(env.window.currentDocument, path)
            XCTAssertFalse(session.isClosed || session.hasExternalConflict)
            XCTAssertNil(env.window.pendingErrorAlert)
        }
    }

    /// 等的时候iCloud冻结了，用户又取消了：是自己取消的，不再提示iCloud不可用。
    func testCancellingAfterAFreezeSaysNothing() async throws {
        let env = try makeEnv()
        let lock = try await holdCopyDirectory(env.cloud.appending(path: "云夹"))
        env.window.rename(path: "iCloud:云夹/云稿.md", to: "改了.md")
        try await waitUntil { !env.window.fileActivities(on: "iCloud:云夹/云稿.md").isEmpty }
        env.store.setICloudFrozen(true)
        let activity = try XCTUnwrap(env.window.fileActivities(on: "iCloud:云夹/云稿.md").first, "变灰的那一行也要能取消")
        env.window.shared.fileActivities.cancel(activity)
        lock.signal()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(env.window.pendingErrorAlert)
        XCTAssertTrue(FileManager.default.fileExists(atPath: env.cloud.appending(path: "云夹/云稿.md").path))
    }

    // MARK: - 显示

    /// 等了一小会儿、半秒以内做完的，列表里什么都不出来。
    func testQuickOperationsNeverShow() async throws {
        let env = try makeEnv()
        let lock = try await holdCopyDirectory(env.documents.appending(path: "甲夹"))
        var seen: [FileActivity.Kind] = []
        env.window.createDocument(at: .folder("甲夹"), named: "新")
        env.window.duplicate(path: "甲夹/稿.md")
        for step in 0..<40 {
            if step == 12 { lock.signal() }
            seen += env.window.shared.fileActivities.slow.map(\.kind)
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(env.has("甲夹/新.md") && env.has("甲夹/稿副本.md"))
        XCTAssertTrue(seen.isEmpty, "\(seen)")
    }

    /// 两个窗口的列表都转圈，在哪个窗口都能取消。往根目录里建的转在分区标题上。
    func testEveryWindowShowsAndCancelsTheSameOperation() async throws {
        let env = try makeEnv()
        let other = WindowModel(shared: env.window.shared, isPrimaryWindow: false)
        let lock = try await holdCopyDirectory(env.documents)
        env.window.duplicate(path: "甲夹/稿.md")
        env.window.createDocument(at: .appDocumentsRoot, named: "散稿")
        try await waitUntil { other.fileActivities(on: "甲夹/稿.md").first?.canCancel == true && env.window.shared.fileActivities.slow.count == 2 }
        XCTAssertTrue(env.window.shared.fileActivities.slow.contains { $0.kind == .create && $0.rows == [.section(.workspace)] })
        XCTAssertTrue(other.fileActivities(on: "甲夹").isEmpty, "只转它自己那一行")
        for activity in env.window.shared.fileActivities.slow { other.shared.fileActivities.cancel(activity) }
        XCTAssertTrue(env.window.fileActivities(on: "甲夹/稿.md").isEmpty)
        lock.signal()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(env.has("甲夹/稿副本.md") || env.has("散稿.md"))
    }

    /// 等的时候前面的同名外部文件夹移除了、名字顺移：转圈跟着它自己那一行走。
    func testProgressFollowsTheFolderWhenItsNameChanges() async throws {
        let env = try makeEnv()
        var folders: [URL] = []
        for place in ["一", "二"] {
            let folder = env.root.appending(path: "\(place)/资料", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("\(place)\n".utf8).write(to: folder.appending(path: "稿.md"))
            _ = try await env.store.mountExternalFolder(url: folder)
            folders.append(folder)
        }
        let lock = try await holdCopyDirectory(folders[1])
        env.window.rename(path: "Device:资料 2/稿.md", to: "改了.md")
        try await waitUntil { !env.window.fileActivities(on: "Device:资料 2/稿.md").isEmpty }
        env.window.removeWorkspace(named: "Device:资料")
        try await waitUntil { env.store.workspace(named: "Device:资料 2") == nil }
        XCTAssertEqual(env.window.fileActivities(on: "Device:资料/稿.md").map(\.kind), [.rename])
        lock.signal()
        try await waitUntil { FileManager.default.fileExists(atPath: folders[1].appending(path: "改了.md").path) }
        try await waitUntil { env.window.shared.fileActivities.slow.isEmpty }
    }

    // MARK: - 辅助

    private struct Env {
        let root: URL, documents: URL, cloud: URL, store: WorkspaceStore, window: WindowModel

        func has(_ path: String) -> Bool { FileManager.default.fileExists(atPath: documents.appending(path: path).path) }

        /// 本机文稿目录里的全部项目，包括隐藏的。
        var contents: [String] {
            (try? FileManager.default.subpathsOfDirectory(atPath: documents.path).filter { !$0.hasPrefix("斟酌笔记") })?.sorted() ?? []
        }
    }

    private func makeEnv(whileTrashing: (@Sendable () -> Void)? = nil) throws -> Env {
        let suite = "mdmde.activity.\(UUID().uuidString)", fm = FileManager.default
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(path: suite, directoryHint: .isDirectory)
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory), cloud = root.appending(path: "Cloud", directoryHint: .isDirectory)
        for (path, text) in [("Documents/甲夹/稿.md", "稿\n"), ("Documents/乙夹/乙稿.md", "乙稿\n"), ("Cloud/云夹/云稿.md", "云稿\n"), ("外来.md", "外来\n")] {
            let url = root.appending(path: path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = WorkspaceStore(
            defaults: defaults, documentsDirectoryURL: documents, iCloudDocumentsDirectoryURL: cloud, localDevicePrefix: "iPhone",
            trashItem: { url in
                whileTrashing?()
                try FileManager.default.removeItem(at: url)
            }
        )
        return Env(
            root: root, documents: documents, cloud: cloud, store: store,
            window: WindowModel(shared: SharedAppStore(store: store, defaults: defaults), isPrimaryWindow: false)
        )
    }

    /// 像别的程序正在写（或者正在读）那样占住一个文件。
    private func hold(_ url: URL, reading: Bool = false) async throws -> DispatchSemaphore {
        let release = DispatchSemaphore(value: 0)
        await withCheckedContinuation { continuation in
            let occupy: @Sendable (URL) -> Void = { _ in
                continuation.resume()
                _ = release.wait(timeout: .now() + 10)
            }
            Thread.detachNewThread {
                if reading {
                    NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: nil, byAccessor: occupy)
                } else {
                    NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: nil, byAccessor: occupy)
                }
            }
        }
        return release
    }

    private func waitUntil(
        _ what: String = "", file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(6)
        while !condition() {
            if Date() > deadline {
                XCTFail("\(what)等待超时", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
