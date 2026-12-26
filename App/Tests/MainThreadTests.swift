// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 文件、文件夹被别的程序或提供器占住时，主线程不停；大文件夹也不在主线程上翻。
/// `directoryEntryNames`另有断言，谁在主线程上列目录，调试版和用例里当场停下。
@MainActor
final class MainThreadTests: XCTestCase {
    /// 边缘滑动返回，上一页没打开、正被别的程序占着：滑动照常，露出来先是空白，读到再填上；松手就不等了，不带到下一次。
    func testSwipingBackDoesNotWaitForAHeldDocument() async throws {
        let env = try makeEnvironment()
        let (store, window) = (env.store, env.window)
        let held = "斟酌笔记/夹/里面.md", other = "斟酌笔记/稿.md"
        window.openFile(held)
        window.openFile(other)
        XCTAssertEqual(window.previousTrailPage, .document(held))
        XCTAssertNil(window.sessions.existingSession(for: held))
        let release = await hold(try XCTUnwrap(store.url(for: held)))
        let stall = try await stall { window.beginTrailPreview() }
        XCTAssertLessThan(stall, 0.3)
        XCTAssertEqual(window.trailSnippet(for: held), "")
        release.signal()
        try await waitUntil { window.trailSnippet(for: held) == "# 里面\n" }
        window.endTrailPreview()
        XCTAssertEqual(window.trailSnippet(for: held), "")
        // 松了手才读到的不要
        let again = await hold(try XCTUnwrap(store.url(for: held)))
        window.beginTrailPreview()
        window.endTrailPreview()
        again.signal()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(window.trailSnippets, [:])
    }

    /// 文件夹正被别的程序挪走，索引还没跟上。从界面上发起新建、改名、复制、移动，都不停住主线程。
    func testOperationsOnAFolderBeingMovedAwayDoNotStopTheMainThread() async throws {
        let entries: [(String, @MainActor (Environment) -> Void)] = [
            ("长按「新建文稿」", { $0.window.requestCreateDocument(in: "斟酌笔记/夹") }),
            ("长按「新建文件夹」", { $0.window.requestCreateFolder(in: "斟酌笔记/夹") }),
            ("地址栏输入新路径", { $0.window.createDocumentAtFullPath("斟酌笔记/夹/新.md") }),
            ("重新命名", { $0.window.rename(path: "斟酌笔记/夹/里面.md", to: "改名.md") }),
            ("复制", { $0.window.duplicate(path: "斟酌笔记/夹/里面.md") }),
            ("移动到", { $0.window.move(paths: ["斟酌笔记/稿.md"], toFolder: "斟酌笔记/夹") }),
            ("替换", { $0.window.move(paths: ["斟酌笔记/稿.md"], toFolder: "斟酌笔记/夹", policy: .replace) }),
        ]
        for (name, run) in entries {
            let env = try makeEnvironment()
            let folder = try XCTUnwrap(env.store.url(for: "斟酌笔记/夹")), away = env.root.appending(path: "挪走的")
            let release = await hold(folder) { try? FileManager.default.moveItem(at: $0, to: away) }
            let stall = try await stall { run(env) }
            release.signal()
            XCTAssertLessThan(stall, 0.3, "\(name)：主线程停了\(stall)秒")
        }
    }

    /// 命名框的建议名照索引里现有的取，不重名；真建的时候再看磁盘。
    func testSuggestedNamesAvoidWhatIsListed() async throws {
        let env = try makeEnvironment(cloud: true)
        let store = env.store
        for destination in [CreateItemDestination.folder("斟酌笔记/夹"), .appDocumentsRoot, .iCloudDocumentsRoot, .builtIn("斟酌笔记")] {
            XCTAssertEqual(store.suggestedNewDocumentName(at: destination), "未命名.md")
            XCTAssertEqual(store.suggestedNewFolderName(at: destination), "未命名文件夹")
            for expected in ["未命名.md", "未命名 2.md"] {
                XCTAssertEqual(store.suggestedNewDocumentName(at: destination), expected)
                _ = try await store.createDocument(at: destination, named: expected)
            }
            _ = try await store.createFolder(at: destination, named: "未命名文件夹")
            XCTAssertEqual(store.suggestedNewDocumentName(at: destination), "未命名 3.md")
            XCTAssertEqual(store.suggestedNewFolderName(at: destination), "未命名文件夹 2")
        }
        // 没起名字的，看磁盘：索引还没跟上的也不重
        try Data().write(to: env.store.documentsDirectoryURL.appending(path: "斟酌笔记/夹/未命名 3.md"))
        let created = try await store.createDocument(at: .folder("斟酌笔记/夹"))
        XCTAssertEqual(created, "斟酌笔记/夹/未命名 4.md")
    }

    /// 拷进 iCloud 以前找`.git`，两万个文件要翻一会儿，不停住主线程。找得到照样拦下，一篇也不拷。
    func testLookingForGitDoesNotStopTheMainThread() async throws {
        let env = try makeEnvironment(cloud: true)
        let big = env.store.documentsDirectoryURL.appending(path: "斟酌笔记/大", directoryHint: .isDirectory)
        for index in 0..<50 {
            let sub = big.appending(path: "\(1000 + index)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            for file in 0..<200 { FileManager.default.createFile(atPath: sub.appending(path: "\(file).md").path, contents: nil) }
        }
        try FileManager.default.createDirectory(at: big.appending(path: "zzz/.git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: env.cloud.appending(path: "云端"), withIntermediateDirectories: true)
        await env.store.rescanAllWorkspacesAsync()
        for moves in [true, false] {
            var result: Result<MoveResult, any Error>?
            let stall = try await stall(until: { result != nil }) {
                Task {
                    do {
                        result = .success(try await moves
                            ? env.store.move(paths: ["斟酌笔记/大"], toFolder: "iCloud:云端")
                            : env.store.copy(paths: ["斟酌笔记/大"], toFolder: "iCloud:云端", conflictPolicy: .ask))
                    } catch { result = .failure(error) }
                }
            }
            XCTAssertThrowsError(try XCTUnwrap(result).get()) { XCTAssertTrue($0 is GitMoveIntoICloudNotAllowedError, "\($0)") }
            XCTAssertLessThan(stall, 0.1, "主线程停了\(stall)秒")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: env.cloud.appending(path: "云端").path), [])
    }

    /// 可能一直不回的系统调用不占协作线程：关 iCloud 时取容器地址、回收本机副本。
    func testBlockingCallsLeaveTheCooperativePoolAlone() async throws {
        let env = try makeEnvironment(cloud: true)
        let labels = Labels()
        let store = WorkspaceStore(
            defaults: env.defaults, documentsDirectoryURL: env.store.documentsDirectoryURL, iCloudDocumentsDirectoryURL: env.cloud,
            evictICloudDirectory: { _ in labels.note("回收本机副本") }
        )
        await store.evictLocalICloudCopies()
        let sync = ICloudSyncService(
            startsMetadataQuery: false, defaults: env.defaults, hasIdentityToken: { true },
            containerResolver: { _ in labels.note("取容器地址"); return nil }
        )
        _ = await sync.resolveExistingContainerDocumentsURLReadOnly()
        XCTAssertEqual(labels.all.map(\.0), ["回收本机副本", "取容器地址"])
        for (what, label) in labels.all { XCTAssertFalse(label.contains("cooperative"), "\(what)：\(label)") }
    }

    // MARK: - 全文搜索

    /// 排在最前面的一篇一直被占着，后面的篇里找到的照样出来，还在转圈；放开以后它的也出来，才算查完。
    func testStuckDocumentDoesNotHideOtherSearchResults() async throws {
        let env = try makeEnvironment()
        let window = env.window
        let paths = ["斟酌笔记/稿.md", "斟酌笔记/夹/里面.md"].sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let release = await hold(try XCTUnwrap(env.store.url(for: paths[0])))
        window.updateTextSearchQuery("#")
        try await waitUntil { window.searchHits.map(\.path) == [paths[1]] }
        XCTAssertTrue(window.isSearchingText)
        release.signal()
        try await waitUntil { !window.isSearchingText }
        XCTAssertEqual(window.searchHits.map(\.path), paths)
    }

    /// 换了词马上按回车：列表里还是上一个词的结果，不打开它；新的出来以后再按才打开。
    func testReturnNeverOpensAHitOfThePreviousWord() async throws {
        let env = try makeEnvironment(texts: ["会议", "会议纪要"])
        let window = env.window
        window.beginAddressEditing(mode: .text)
        window.updateTextSearchQuery("会议")
        try await waitUntil { !window.isSearchingText }
        XCTAssertEqual(window.searchHits.count, 2)
        window.updateTextSearchQuery("会议纪要")
        XCTAssertFalse(window.submitAddress("会议纪要", usesSidebar: false))
        XCTAssertNil(window.currentDocument)
        XCTAssertTrue(window.isAddressEditing)
        try await waitUntil { !window.isSearchingText }
        XCTAssertTrue(window.submitAddress("会议纪要", usesSidebar: false))
        XCTAssertEqual(window.currentDocument, "斟酌笔记/夹/里面.md")
        // 从文件名那边打「%会议」也一样
        window.beginAddressEditing(mode: .files)
        window.updateTextSearchQuery("会议")
        XCTAssertFalse(window.submitAddress("%会议", usesSidebar: false))
        try await waitUntil { !window.isSearchingText }
        XCTAssertTrue(window.submitAddress("% 会议", usesSidebar: false))
    }

    /// 查到一半，已经列出来的一篇改了名、删掉了：剩下的查完以后，旧名字不回来。
    func testRenamingOrDeletingAHitWhileStillSearching() async throws {
        for isDeleting in [false, true] {
            let env = try makeEnvironment(), window = env.window
            let paths = ["斟酌笔记/稿.md", "斟酌笔记/夹/里面.md"].sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let release = await hold(try XCTUnwrap(env.store.url(for: paths[0])))
            window.updateTextSearchQuery("#")
            try await waitUntil { window.searchHits.map(\.path) == [paths[1]] }
            if isDeleting {
                window.requestDelete([paths[1]])
                window.confirmDelete(try XCTUnwrap(window.pendingDeleteRequest))
            } else {
                window.rename(path: paths[1], to: "改名.md")
            }
            let left = isDeleting ? [] : [WorkspacePath.parent(of: paths[1]) + "/改名.md"]
            try await waitUntil { window.searchHits.map(\.path) == left }
            XCTAssertTrue(window.isSearchingText)
            release.signal()
            try await waitUntil { !window.isSearchingText }
            XCTAssertEqual(Set(window.searchHits.map(\.path)), Set(left + [paths[0]]), isDeleting ? "删掉" : "改名")
        }
    }

    /// 找够数就停了，再删掉列出来的一篇：后面的还是没有查，不能当成全找完了。
    func testDeletingAHitDoesNotMakeAStoppedSearchComplete() async throws {
        let env = try makeEnvironment(texts: ["苹果", "苹果"], copies: TextSearch.limit - 1), window = env.window
        window.updateTextSearchQuery("苹果")
        try await waitUntil { !window.isSearchingText }
        XCTAssertEqual(window.searchHits.count, TextSearch.limit)
        XCTAssertTrue(window.didSearchStopEarly)
        window.requestDelete([try XCTUnwrap(window.searchHits.last).path])
        window.confirmDelete(try XCTUnwrap(window.pendingDeleteRequest))
        try await waitUntil { window.searchHits.count == TextSearch.limit - 1 }
        window.searchUnread = 3
        XCTAssertTrue(window.didSearchStopEarly)
        XCTAssertEqual(window.textSearchGaps, [], "数不全，不说")
        // 换个词查完，又说得出了
        window.updateTextSearchQuery("没有这个词")
        try await waitUntil { !window.isSearchingText }
        XCTAssertFalse(window.didSearchStopEarly)
    }

    /// 展开着的一篇：同一个词再查一遍、改了名，都还展开着；换了词就收起来。
    func testExpandedHitsLastAsLongAsTheWord() async throws {
        let env = try makeEnvironment(texts: ["苹果\n梨\n苹果", "苹果"]), window = env.window
        func search(_ word: String) async throws {
            window.updateTextSearchQuery(word)
            try await waitUntil { !window.isSearchingText }
        }
        try await search("苹果")
        XCTAssertEqual(window.expandedHits, [], "默认收着")
        window.expandedHits = ["斟酌笔记/稿.md"]
        try await search("苹果")
        XCTAssertEqual(window.expandedHits, ["斟酌笔记/稿.md"])
        window.rename(path: "斟酌笔记/稿.md", to: "改名.md")
        try await waitUntil { !window.isSearchingText && window.searchHits.contains { $0.path == "斟酌笔记/改名.md" } }
        XCTAssertEqual(window.expandedHits, ["斟酌笔记/改名.md"])
        try await search("梨")
        XCTAssertEqual(window.searchHits.map(\.path), ["斟酌笔记/改名.md"])
        XCTAssertEqual(window.expandedHits, [])
    }

    /// 查不到的词，上一个词的结果要换掉。
    func testWordWithoutHitsClearsTheList() async throws {
        let env = try makeEnvironment()
        env.window.updateTextSearchQuery("稿")
        try await waitUntil { !env.window.isSearchingText && !env.window.searchHits.isEmpty }
        env.window.updateTextSearchQuery("没有这个词")
        try await waitUntil { !env.window.isSearchingText }
        XCTAssertTrue(env.window.searchHits.isEmpty)
    }

    // MARK: - 辅助

    private struct Environment {
        let root: URL
        let cloud: URL
        let defaults: UserDefaults
        let store: WorkspaceStore
        let window: WindowModel
    }

    /// `copies`：「里面.md」再放几份。
    private func makeEnvironment(cloud: Bool = false, texts: [String] = ["# 稿", "# 里面"], copies: Int = 0) throws -> Environment {
        let (root, defaults) = makeIsolatedStorage()
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory), cloudFolder = root.appending(path: "Cloud")
        let folder = documents.appending(path: "斟酌笔记/夹", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cloudFolder, withIntermediateDirectories: true)
        try Data("\(texts[0])\n".utf8).write(to: documents.appending(path: "斟酌笔记/稿.md"))
        try Data("\(texts[1])\n".utf8).write(to: folder.appending(path: "里面.md"))
        for index in 0..<copies { try Data("\(texts[1])\n".utf8).write(to: folder.appending(path: "里面\(index).md")) }
        let store = WorkspaceStore(
            defaults: defaults, documentsDirectoryURL: documents, iCloudDocumentsDirectoryURL: cloud ? cloudFolder : nil,
            trashItem: { try FileManager.default.removeItem(at: $0) }
        )
        let window = WindowModel(shared: SharedAppStore(store: store, defaults: defaults), isPrimaryWindow: false)
        return Environment(root: root, cloud: cloudFolder, defaults: defaults, store: store, window: window)
    }

    /// 在别的线程上占住写协调，占上了才返回；`signal`以后放开。
    /// 最久五秒，不用 `holdLimit`：主线程真被它卡住的话，没有别人能放开它。
    private func hold(_ url: URL, _ inside: @escaping @Sendable (URL) -> Void = { _ in }) async -> DispatchSemaphore {
        let release = DispatchSemaphore(value: 0)
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            Thread.detachNewThread {
                NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: nil) { coordinated in
                    inside(coordinated)
                    ready.resume()
                    _ = release.wait(timeout: .now() + 5)
                }
            }
        }
        return release
    }

    /// 做一件事，量主线程最长多久没理会别人（秒）。默认看它以后的半秒。
    private func stall(until isDone: (() -> Bool)? = nil, _ body: () -> Void) async throws -> Double {
        let watch = MainWatch()
        try await Task.sleep(for: .milliseconds(30))
        watch.reset()
        body()
        if let isDone { try await waitUntil { isDone() } } else { try await Task.sleep(for: .milliseconds(500)) }
        return watch.finish()
    }
}

private nonisolated final class Labels: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(String, String)] = []

    func note(_ what: String) {
        let label = String(cString: __dispatch_queue_get_label(nil))
        lock.withLock { stored.append((what, label)) }
    }

    var all: [(String, String)] { lock.withLock { stored } }
}
