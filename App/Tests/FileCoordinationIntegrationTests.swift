// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 等文件协调的时候不占线程、能取消（重构 G2）。封装自己的时序在包里的 `FileCoordinationTests`；这里看各个文件操作
/// 有没有照着用：别的 App 或文件提供器占着文件不放（`holdCopyDirectory`）时，取消了马上返回、磁盘没动，放开后能重做；
/// 不能取消的（会话读写、两步改名的收尾）照旧做完。
@MainActor
final class FileCoordinationIntegrationTests: XCTestCase {

    /// 一个要等协调的文件操作：在 `area` 里做什么、做成了是什么样。
    private struct Operation {
        let name: String
        let run: @Sendable (_ area: URL) async throws -> Void
        let isDone: (_ area: URL) -> Bool
    }

    // MARK: - 取消

    /// 逐个入口：文件被占着时取消，马上返回，磁盘一点没变；占着的放开以后，取消掉的那次不会又冒出来做一遍；再做一次照常做成。
    func testEveryWaitingOperationCanBeCancelledAndRedone() async throws {
        let (store, root) = try makeStore()
        for operation in try operations(store: store) {
            let area = try makeArea(in: root, operation.name)
            let before = contents(of: area)
            let lock = try await holdCopyDirectory(area)
            let task = Task { try await operation.run(area) }
            try await Task.sleep(for: .milliseconds(60))
            let cancelledAt = ContinuousClock.now
            task.cancel()
            let result = await task.result
            XCTAssertLessThan(cancelledAt.duration(to: .now), .seconds(2), "\(operation.name)：取消后要马上返回")
            XCTAssertThrowsError(try result.get(), operation.name) {
                XCTAssertTrue($0 is CancellationError, "\(operation.name)：\($0)")
            }
            XCTAssertEqual(contents(of: area), before, "\(operation.name)：取消了就不动磁盘")

            lock.signal()
            try await waitForCoordination(of: area)
            XCTAssertEqual(contents(of: area), before, "\(operation.name)：放开以后也不补做")

            try await operation.run(area)
            XCTAssertTrue(operation.isDone(area), "\(operation.name)：取消过的操作要能重做")
        }
    }

    /// 等协调的时候换了号、冻结了：轮到时再核对一次，不写。
    func testConditionsAreCheckedAgainAfterWaiting() async throws {
        let (_, root) = try makeStore()
        let guarded: [(String, @Sendable (URL, @escaping @Sendable () -> Bool) async throws -> Void)] = [
            ("新建文稿", { try await WorkspaceStore.coordinatedCreateFile(Data("新".utf8), to: $0.appending(path: "新.md"), isCurrent: $1) }),
            ("新建文件夹", { try await WorkspaceStore.coordinatedCreateDirectory(at: $0.appending(path: "新"), isCurrent: $1) }),
            ("改名", { try await WorkspaceStore.coordinatedRenameItem(from: $0.appending(path: "稿.md"), to: $0.appending(path: "改.md"), isCurrent: $1) }),
            ("拷贝", { try await WorkspaceStore.copySavedItem(from: $0.appending(path: "稿.md"), to: $0.appending(path: "副本.md"), isCurrent: $1) }),
        ]
        for (name, run) in guarded {
            let area = try makeArea(in: root, name)
            let before = contents(of: area)
            let isCurrent = Flag(true)
            let lock = try await holdCopyDirectory(area)
            let task = Task { try await run(area) { isCurrent.value } }
            try await Task.sleep(for: .milliseconds(60))
            isCurrent.value = false
            lock.signal()
            let result = await task.result
            XCTAssertThrowsError(try result.get(), name) { XCTAssertTrue($0 is CancellationError, "\(name)：\($0)") }
            XCTAssertEqual(contents(of: area), before, name)

            try await run(area) { true }
            XCTAssertNotEqual(contents(of: area), before, "\(name)：条件恢复以后照常能做")
        }
    }

    // MARK: - 不占线程

    /// 很多操作卡在同一个不回应的文件夹上：别的后台任务和别处的文件操作照常。协作线程池的线程数和处理器核数差不多，
    /// 原来的写法几个就占满。
    func testManyStuckOperationsDoNotStopTheRest() async throws {
        let (_, root) = try makeStore()
        let stuck = try makeArea(in: root, "卡住"), free = try makeArea(in: root, "别处")
        let before = contents(of: stuck)
        let lock = try await holdCopyDirectory(stuck)
        let tasks = (0..<ProcessInfo.processInfo.activeProcessorCount * 4).map { index in
            Task { try await WorkspaceStore.coordinatedCreateFile(Data(), to: stuck.appending(path: "\(index).md")) }
        }
        try await Task.sleep(for: .milliseconds(150))
        let start = ContinuousClock.now
        await Task.detached {}.value
        try await WorkspaceStore.coordinatedCreateFile(Data("在".utf8), to: free.appending(path: "新.md"))
        XCTAssertLessThan(start.duration(to: .now), .seconds(2), "卡住的操作占满了线程")
        XCTAssertEqual(contents(of: stuck), before)
        for task in tasks { task.cancel() }
        for task in tasks { _ = await task.result }
        lock.signal()
        try await waitForCoordination(of: stuck)
        XCTAssertEqual(contents(of: stuck), before)
    }

    /// 全文搜索卡在一篇读不出来的文稿上，又输入了字：上一次马上停下，不等那一篇。
    func testReadingForSearchStopsWhenCancelled() async throws {
        let (_, root) = try makeStore()
        let area = try makeArea(in: root, "搜索")
        let lock = try await holdCopyDirectory(area)
        let task = Task { try await WorkspaceStore.loadData(from: area.appending(path: "稿.md")) }
        try await Task.sleep(for: .milliseconds(60))
        let start = ContinuousClock.now
        task.cancel()
        let result = await task.result
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
        XCTAssertThrowsError(try result.get())
        lock.signal()
        let data = try await WorkspaceStore.loadData(from: area.appending(path: "稿.md"))
        XCTAssertEqual(data, Data("原文\n".utf8))
        let missing = try await WorkspaceStore.loadData(from: area.appending(path: "没有.md"))
        XCTAssertNil(missing)
    }

    // MARK: - 改名和移动

    /// 经临时名改名，第一步刚做完就取消：第二步照样做完，文件不停在临时名上。
    func testTwoStepRenameIsNotLeftAtTheTemporaryName() async throws {
        let (_, root) = try makeStore()
        // 第二步做得成：改成新名。做不成（目标已被占）：改回原名
        for isTaken in [false, true] {
            let area = try makeArea(in: root, "两步改名\(isTaken)")
            let source = area.appending(path: "稿.md"), temporary = area.appending(path: "临时")
            let target = area.appending(path: "新名.md")
            if isTaken { try Data("别人的\n".utf8).write(to: target) }
            let started = TaskBox()
            let task = Task {
                await started.wait()
                try await WorkspaceStore.renameInTwoSteps(from: source, through: temporary, to: target) {
                    if FileManager.default.fileExists(atPath: temporary.path) { started.cancel() }
                    return true
                }
            }
            started.set { task.cancel() }
            let result = await task.result
            XCTAssertTrue(task.isCancelled, "用例要真的在两步之间取消")
            XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path), "不能停在临时名上")
            if isTaken {
                XCTAssertThrowsError(try result.get())
                XCTAssertEqual(contents(of: area), ["稿.md": "原文\n", "新名.md": "别人的\n"])
            } else {
                XCTAssertNoThrow(try result.get())
                XCTAssertEqual(contents(of: area), ["新名.md": "原文\n"])
            }
        }
    }

    /// 打开着的文稿靠「已移动」的通知跟着换地址：移动失败就不能收到，成功了只收到一次。
    func testPresenterOnlyHearsAboutMovesThatHappened() async throws {
        let (_, root) = try makeStore()
        let area = try makeArea(in: root, "通知")
        let source = area.appending(path: "稿.md"), taken = area.appending(path: "占着.md")
        try Data("别人的\n".utf8).write(to: taken)
        let presenter = MovePresenter(url: source)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        do {
            try await WorkspaceStore.coordinatedMoveItem(from: source, to: taken)
            XCTFail("目标已有同名文件，不该移动成功")
        } catch {}
        try await waitForCoordination(of: area)
        XCTAssertEqual(presenter.moves, [])
        XCTAssertEqual(contents(of: area), ["稿.md": "原文\n", "占着.md": "别人的\n"])

        let target = area.appending(path: "新名.md")
        try await WorkspaceStore.coordinatedMoveItem(from: source, to: target)
        try await waitForCoordination(of: area)
        XCTAssertEqual(presenter.moves.map(\.lastPathComponent), ["新名.md"])
    }

    // MARK: - 会话的读写不随外层取消

    /// 会话读盘、存冲突副本时外层任务取消了（比如 iCloud 恢复时换了一轮重载）：照样等到做完，拿到真实的结果。
    func testSessionReadsAndCopiesIgnoreCancellationOfTheCaller() async throws {
        let (_, root) = try makeStore()
        let area = try makeArea(in: root, "会话")
        let files = CoordinatedSessionFiles()
        let lock = try await holdCopyDirectory(area)
        let read = Task { try await files.read(at: area.appending(path: "稿.md"), version: false) }
        let write = Task {
            try await files.writeCopy(Data("副本\n".utf8), in: area, base: "稿", ext: ".md", createDirectory: false, guarding: nil)
        }
        try await Task.sleep(for: .milliseconds(60))
        read.cancel()
        write.cancel()
        try await Task.sleep(for: .milliseconds(60))
        lock.signal()
        let text = try await read.value.data
        XCTAssertEqual(text, Data("原文\n".utf8))
        let name = try await write.value
        XCTAssertEqual(contents(of: area), ["稿.md": "原文\n", name: "副本\n"])
    }

    // MARK: - 支撑

    private func operations(store: WorkspaceStore) throws -> [Operation] {
        let source = store.documentsDirectoryURL.deletingLastPathComponent().appending(path: "外来.md")
        try Data("外来的\n".utf8).write(to: source)
        let exists: @Sendable (URL, String) -> Bool = { FileManager.default.fileExists(atPath: $0.appending(path: $1).path) }
        return [
            Operation(name: "新建文稿") {
                try await WorkspaceStore.coordinatedCreateFile(Data("新".utf8), to: $0.appending(path: "新.md"))
            } isDone: { exists($0, "新.md") },
            Operation(name: "新建文件夹") {
                try await WorkspaceStore.coordinatedCreateDirectory(at: $0.appending(path: "新文件夹"))
            } isDone: { exists($0, "新文件夹") },
            Operation(name: "改名") {
                try await WorkspaceStore.coordinatedRenameItem(from: $0.appending(path: "稿.md"), to: $0.appending(path: "改.md"))
            } isDone: { exists($0, "改.md") && !exists($0, "稿.md") },
            Operation(name: "只改大小写") {
                try await WorkspaceStore.coordinatedRenameItem(from: $0.appending(path: "Note.md"), to: $0.appending(path: "note.md"))
            } isDone: { (try? FileManager.default.contentsOfDirectory(atPath: $0.path))?.contains("note.md") == true },
            Operation(name: "移动") {
                try await WorkspaceStore.coordinatedMoveItem(from: $0.appending(path: "稿.md"), to: $0.appending(path: "夹/稿.md"))
            } isDone: { exists($0, "夹/稿.md") && !exists($0, "稿.md") },
            Operation(name: "拷贝") {
                try await WorkspaceStore.copySavedItem(from: $0.appending(path: "稿.md"), to: $0.appending(path: "副本.md"))
            } isDone: { exists($0, "稿.md") && exists($0, "副本.md") },
            Operation(name: "导入") { area in
                let target = ImportDestinationSnapshot(
                    destination: .folder("夹"), folder: area, folderIdentity: ImportDiskIdentity(at: area), cloud: nil, excludedNames: []
                )
                _ = try await WorkspaceStore.coordinatedImportCopy(
                    from: source, sourceCloud: nil, named: "外来.md", isDirectory: false, into: target,
                    inbox: nil, allowReuseExisting: false, skippingReuseOf: []
                )
            } isDone: { exists($0, "外来.md") },
            Operation(name: "读收件箱") {
                let delivery = try await WorkspaceStore.readInboxDelivery(at: $0.appending(path: "稿.md"), key: "稿")
                XCTAssertTrue(delivery.isCurrent)
            } isDone: { exists($0, "稿.md") },
            Operation(name: "永久删除") {
                let url = $0.appending(path: "稿.md")
                let identity = try XCTUnwrap(ImportDiskIdentity(at: url))
                try await WorkspaceStore.deletePermanently(
                    url, target: DeleteTarget(url: url, identity: identity, cloud: nil, savedByOriginal: nil)
                )
            } isDone: { !exists($0, "稿.md") },
        ]
    }

    private func makeStore() throws -> (store: WorkspaceStore, root: URL) {
        let suite = "mdmde.fileCoordination.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        return (WorkspaceStore(defaults: defaults, documentsDirectoryURL: documents), root)
    }

    /// 每个操作一个新的文件夹，里面有「稿.md」「Note.md」和空文件夹「夹」（只有改大小写和移动用得到的才放）。
    private func makeArea(in root: URL, _ name: String) throws -> URL {
        let area = root.appending(path: "区域/\(name)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: area, withIntermediateDirectories: true)
        try Data("原文\n".utf8).write(to: area.appending(path: "稿.md"))
        if name == "只改大小写" { try Data("note\n".utf8).write(to: area.appending(path: "Note.md")) }
        if name == "移动" {
            try FileManager.default.createDirectory(at: area.appending(path: "夹"), withIntermediateDirectories: false)
        }
        return area
    }

    /// 文件夹里的全部条目（相对路径 → 内容，文件夹记成「/」）。
    private func contents(of area: URL) -> [String: String] {
        var result: [String: String] = [:]
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: area.path)) ?? [] {
            result[path] = (try? String(contentsOf: area.appending(path: path), encoding: .utf8)) ?? "/"
        }
        return result
    }

    /// 自己也排一次，轮到了说明前面登记过的都有了结果。
    private func waitForCoordination(of area: URL) async throws {
        try await FileCoordination.coordinate([.writing(area, .forReplacing)]) { _ in }
    }
}

private nonisolated final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// 让操作自己在半途取消所在的任务：先等外面把任务交进来再开始做。
private nonisolated final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?
    func set(_ action: @escaping @Sendable () -> Void) { lock.withLock { self.action = action } }
    func cancel() { lock.withLock { action }?() }
    func wait() async {
        while lock.withLock({ action == nil }) { await Task.yield() }
    }
}

private nonisolated final class MovePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    private let lock = NSLock()
    private var url: URL
    private var heard: [URL] = []
    let presentedItemOperationQueue = OperationQueue()
    init(url: URL) { self.url = url }
    var presentedItemURL: URL? { lock.withLock { url } }
    var moves: [URL] { lock.withLock { heard } }
    func presentedItemDidMove(to newURL: URL) {
        lock.withLock {
            url = newURL
            heard.append(newURL)
        }
    }
}
