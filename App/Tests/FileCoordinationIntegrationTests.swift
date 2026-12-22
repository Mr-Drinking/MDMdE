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
            XCTAssertThrowsError(try result.get(), name) { XCTAssertTrue(isICloudUnavailable($0), "\(name)：\($0)") }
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
        let task = Task { try await WorkspaceStore.loadText(from: area.appending(path: "稿.md")) }
        try await Task.sleep(for: .milliseconds(60))
        let start = ContinuousClock.now
        task.cancel()
        let result = await task.result
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
        XCTAssertThrowsError(try result.get())
        lock.signal()
        let text = try await WorkspaceStore.loadText(from: area.appending(path: "稿.md"))
        XCTAssertEqual(text, "原文\n")
        let missing = try await WorkspaceStore.loadText(from: area.appending(path: "没有.md"))
        XCTAssertNil(missing)
    }

    // MARK: - 改名和移动

    /// 经临时名改名：两步连着做，中间没有能插进来的时候。条件在两步之间变了（iCloud 冻结）也照样改完；
    /// 新名字被占着就改回原名。都不停在临时名上。
    func testTwoStepRenameIsNotLeftAtTheTemporaryName() async throws {
        let (_, root) = try makeStore()
        for isTaken in [false, true] {
            let area = try makeArea(in: root, "两步改名\(isTaken)")
            let source = area.appending(path: "稿.md"), temporary = area.appending(path: "临时"), target = area.appending(path: "新名.md")
            if isTaken { try Data("别人的\n".utf8).write(to: target) }
            let result = await Task {
                try await WorkspaceStore.renameInTwoSteps(from: source, through: "临时", to: target) {
                    !FileManager.default.fileExists(atPath: temporary.path)
                }
            }.result
            if isTaken {
                XCTAssertThrowsError(try result.get()) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteFileExists) }
                XCTAssertEqual(contents(of: area), ["稿.md": "原文\n", "新名.md": "别人的\n"])
            } else {
                XCTAssertNoThrow(try result.get())
                XCTAssertEqual(contents(of: area), ["新名.md": "原文\n"])
            }
        }
        // 还没轮到条件就变了：一步都不做
        let area = try makeArea(in: root, "两步改名没轮到")
        let isCurrent = Flag(true)
        let lock = try await holdCopyDirectory(area)
        let waiting = Task {
            try await WorkspaceStore.renameInTwoSteps(
                from: area.appending(path: "稿.md"), through: "临时", to: area.appending(path: "新名.md")
            ) { isCurrent.value }
        }
        try await Task.sleep(for: .milliseconds(80))
        isCurrent.value = false
        lock.signal()
        let result = await waiting.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue(isICloudUnavailable($0), "\($0)") }
        XCTAssertEqual(contents(of: area), ["稿.md": "原文\n"])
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

    // MARK: - 会话的读写

    /// 存冲突副本时外层任务取消了（比如 iCloud 恢复时换了一轮重载）：照样等到做完，拿到真实的结果，不留下没登记的副本。
    /// 读盘由会话自己挡住外层的取消，见包里的 `testCancellingTheCallerDoesNotLoseTheRead`。
    func testSavingACopyIgnoresCancellationOfTheCaller() async throws {
        let (_, root) = try makeStore()
        let area = try makeArea(in: root, "会话")
        let files = CoordinatedSessionFiles()
        let lock = try await holdCopyDirectory(area)
        let write = Task {
            try await files.writeCopy(Data("副本\n".utf8), in: area, base: "稿", ext: ".md", createDirectory: false, guarding: nil)
        }
        try await Task.sleep(for: .milliseconds(60))
        write.cancel()
        try await Task.sleep(for: .milliseconds(60))
        lock.signal()
        let name = try await write.value
        XCTAssertEqual(contents(of: area), ["稿.md": "原文\n", name: "副本\n"])
    }

    /// 巡检、冲突处理停在被占着的原件上，这时冻结了。横幅上的「另存副本」存在别处，不等那次读盘；
    /// 横幅已经说明了原因，不再弹「无法读取」。
    func testCopyOfAFrozenDocumentDoesNotWaitForItsStuckRead() async throws {
        let (store, root) = try makeStore()
        let area = try makeArea(in: root, "Documents/冻结")
        await store.rescanAllWorkspacesAsync()
        for isResolving in [false, true] {
            var toasts: [String] = []
            let session = DocumentSession(
                logicalPath: "冻结/稿.md", fileURL: area.appending(path: "稿.md"), preferences: EditorPreferences(),
                onOpenLink: { _, _, _ in }, onShowToast: { toasts.append($0) }, onSaveError: { _ in },
                assetFolderSetting: { _ in .standard }, onFilesChanged: {}
            )
            await session.startOpening(snapshot: nil).value
            session.applyExternalBatchReplacement("没存的字")
            let lock = try await holdDocument(session)
            session.hasExternalConflict = isResolving
            var isReading = true
            let reading = Task {
                if isResolving { await session.resolveConflictByReloadingDisk() } else { await session.checkExternalModification(force: true) }
                isReading = false
            }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertTrue(isReading, "读盘要先停在协调上")
            session.freeze(generation: 1)
            let copies = root.appending(path: "副本\(isResolving)", directoryHint: .isDirectory)
            let start = ContinuousClock.now
            let name = await session.saveCopyOfCurrentText(into: copies)
            XCTAssertLessThan(start.duration(to: .now), .seconds(2), "等了那次卡住的读盘")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: copies.path), [try XCTUnwrap(name)])
            lock.signal()
            await reading.value
            XCTAssertEqual(toasts, [])
            await session.discardAndCloseDocument()
        }
    }

    /// 很多篇的读盘都停着，别的后台任务照常。
    func testStuckSessionReadsLeaveTheThreadsFree() async throws {
        let (_, root) = try makeStore()
        let area = try makeArea(in: root, "很多篇")
        let files = CoordinatedSessionFiles(), url = area.appending(path: "稿.md")
        let lock = try await holdCopyDirectory(area)
        let reads = (0..<ProcessInfo.processInfo.activeProcessorCount * 4).map { _ in Task { try? await files.read(at: url, version: false).data } }
        let free = expectation(description: "别的后台任务照常执行")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { Task.detached { free.fulfill() } }
        await fulfillment(of: [free], timeout: 3)
        lock.signal()
        for read in reads {
            let data = await read.value
            XCTAssertEqual(data, Data("原文\n".utf8))
        }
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

// MARK: - 等协调的时候条件变了：每个入口轮到以后都再核对一次

extension FileCoordinationIntegrationTests {
    private enum ImportChange: String, CaseIterable {
        case targetAccount = "目标那边换了号", sourceAccount = "来源那边换了号"
        case targetFolder = "目标文件夹换成了另一个", inbox = "收件箱里换成了下一份"
    }

    /// 导入正等着目标文件夹：四种条件各变一次，轮到时都不写；条件对了照常导入。
    func testImportRechecksItsConditionsAfterWaiting() async throws {
        let (_, root) = try makeStore()
        for change in ImportChange.allCases {
            let area = root.appending(path: "导入/\(change.rawValue)/目标", directoryHint: .isDirectory)
            let outside = root.appending(path: "导入/\(change.rawValue)/来源", directoryHint: .isDirectory)
            for folder in [area, outside] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            let source = outside.appending(path: "外来.md")
            try Data("外来的\n".utf8).write(to: source)
            let fence = ICloudImportFence()
            func permit(_ folder: URL) throws -> ICloudImportPermit {
                ICloudImportPermit(
                    account: nil, fence: fence, generation: fence.generation, root: folder,
                    rootIdentity: try XCTUnwrap(ImportDiskIdentity(at: folder))
                )
            }
            func run() async throws -> Task<ImportedDiskItem, any Error> {
                let sourceCloud = change == .sourceAccount ? try permit(outside) : nil
                let target = ImportDestinationSnapshot(
                    destination: .folder("夹"), folder: area, folderIdentity: ImportDiskIdentity(at: area),
                    cloud: change == .targetAccount ? try permit(area) : nil, excludedNames: []
                )
                let inbox = change == .inbox ? try await WorkspaceStore.readInboxDelivery(at: source, key: "外来") : nil
                return Task {
                    try await WorkspaceStore.coordinatedImportCopy(
                        from: source, sourceCloud: sourceCloud, named: "外来.md", isDirectory: false, into: target, inbox: inbox
                    )
                }
            }
            let lock = try await holdCopyDirectory(area)
            let task = try await run()
            try await Task.sleep(for: .milliseconds(80))
            switch change {
            case .targetAccount, .sourceAccount: fence.advance()
            case .targetFolder:
                try FileManager.default.moveItem(at: area, to: area.deletingLastPathComponent().appending(path: "原来的目标"))
                try FileManager.default.createDirectory(at: area, withIntermediateDirectories: false)
            case .inbox: try Data("下一份\n".utf8).write(to: source, options: .atomic)
            }
            lock.signal()
            let result = await task.result
            XCTAssertThrowsError(try result.get(), change.rawValue) { XCTAssertTrue($0 is FileImportIssue, "\(change.rawValue)：\($0)") }
            XCTAssertEqual(contents(of: area), [:], change.rawValue)

            let item = try await run().value
            XCTAssertEqual(item.url.lastPathComponent, "外来.md", "\(change.rawValue)：条件对了照常导入")
        }
    }

    /// 确认了永久删除，正等着协调时另一台设备存了新的一版（或者换了号）：轮到时不删；对着新的一版再确认一次才删。
    func testPermanentDeleteRechecksTheFileAfterWaiting() async throws {
        let (_, root) = try makeStore()
        for isAccountChange in [false, true] {
            let area = try makeArea(in: root, "删除\(isAccountChange)")
            let url = area.appending(path: "稿.md")
            let fence = ICloudImportFence()
            func target() throws -> DeleteTarget {
                let cloud = isAccountChange ? ICloudImportPermit(
                    account: nil, fence: fence, generation: fence.generation, root: area,
                    rootIdentity: try XCTUnwrap(ImportDiskIdentity(at: area))
                ) : nil
                return DeleteTarget(url: url, identity: try XCTUnwrap(ImportDiskIdentity(at: url)), cloud: cloud, savedByOriginal: nil)
            }
            let confirmed = try target()
            let lock = try await holdCopyDirectory(area)
            let task = Task { try await WorkspaceStore.deletePermanently(url, target: confirmed) }
            try await Task.sleep(for: .milliseconds(80))
            if isAccountChange {
                fence.advance()
            } else {
                try Data("另一台设备刚存的\n".utf8).write(to: url, options: .atomic)
            }
            let before = contents(of: area)
            lock.signal()
            let result = await task.result
            XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is FileOperationBlocked, "\($0)") }
            XCTAssertEqual(contents(of: area), before, isAccountChange ? "换了号还删" : "删掉了没确认过的那一版")

            try await WorkspaceStore.deletePermanently(url, target: try target())
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
    }

    /// 等着新建时，同名的先到了：云端还没下载的占位符（`.新.md.icloud`），或者只差大小写的。轮到时按重名报，不再建一份。
    func testCreateNoticesANameThatArrivedWhileWaiting() async throws {
        let (_, root) = try makeStore()
        for arrived in [".新.md.icloud", "新.MD"] {
            let area = try makeArea(in: root, "重名\(arrived)")
            let lock = try await holdCopyDirectory(area)
            let task = Task { try await WorkspaceStore.coordinatedCreateFile(Data("我的".utf8), to: area.appending(path: "新.md")) }
            try await Task.sleep(for: .milliseconds(80))
            try Data("先到的".utf8).write(to: area.appending(path: arrived))
            let before = contents(of: area)
            lock.signal()
            let result = await task.result
            XCTAssertThrowsError(try result.get(), arrived) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteFileExists, arrived) }
            XCTAssertEqual(contents(of: area), before, arrived)
        }
    }

    /// 打开前清收件箱，正等着协调时换了号：副本不算数，收件箱里那一份留着。
    func testInboxCleanupRechecksTheAccountAfterWaiting() async throws {
        let (_, root) = try makeStore()
        let area = try makeArea(in: root, "清收件箱"), inboxFolder = try makeArea(in: root, "收件箱")
        let source = inboxFolder.appending(path: "稿.md")
        let fence = ICloudImportFence()
        let permit = ICloudImportPermit(
            account: nil, fence: fence, generation: fence.generation, root: area, rootIdentity: try XCTUnwrap(ImportDiskIdentity(at: area))
        )
        let target = ImportDestinationSnapshot(
            destination: .folder("夹"), folder: area, folderIdentity: ImportDiskIdentity(at: area), cloud: permit, excludedNames: []
        )
        let delivery = try await WorkspaceStore.readInboxDelivery(at: source, key: "稿")
        let item = try await WorkspaceStore.coordinatedImportCopy(
            from: source, sourceCloud: nil, named: "交付.md", isDirectory: false, into: target, inbox: delivery
        )
        let lock = try await holdCopyDirectory(inboxFolder)
        let task = Task { await WorkspaceStore.verifyInboxCopy(item, from: delivery, in: target) }
        try await Task.sleep(for: .milliseconds(80))
        fence.advance()
        lock.signal()
        let isVerified = await task.value
        XCTAssertFalse(isVerified)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "换了号就不能清掉收件箱里那一份")
    }

    /// 会话读盘要等正在写它的人写完，不能读到写了一半的。
    func testSessionReadWaitsForTheWriter() async throws {
        let (_, root) = try makeStore()
        let area = try makeArea(in: root, "会话读盘")
        let url = area.appending(path: "稿.md")
        let lock = try await holdCopyDirectory(area)
        try Data("写了一".utf8).write(to: url)
        let read = Task { try await CoordinatedSessionFiles().read(at: url, version: false).data }
        try await Task.sleep(for: .milliseconds(80))
        try Data("写了一半，又写完了\n".utf8).write(to: url)
        lock.signal()
        let data = try await read.value
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "写了一半，又写完了\n")
    }

    /// 等着的时候文件换了地方（另一台设备改了名）：读到的还是它，不报找不到。
    func testReadFollowsAMoveThatHappenedWhileWaiting() async throws {
        let (_, root) = try makeStore()
        let area = try makeArea(in: root, "跟着换地方")
        let url = area.appending(path: "稿.md"), moved = area.appending(path: "改了名.md")
        let isHeld = Flag(false), release = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let coordinator = NSFileCoordinator()
            coordinator.coordinate(writingItemAt: url, options: .forMoving, writingItemAt: moved, options: .forReplacing, error: nil) { from, to in
                isHeld.value = true
                _ = release.wait(timeout: .now() + 5)
                coordinator.item(at: from, willMoveTo: to)
                try? FileManager.default.moveItem(at: from, to: to)
                coordinator.item(at: from, didMoveTo: to)
            }
        }
        for _ in 0..<200 where !isHeld.value { try await Task.sleep(for: .milliseconds(10)) }
        let read = Task { try await WorkspaceStore.loadText(from: url) }
        try await Task.sleep(for: .milliseconds(80))
        release.signal()
        let text = try await read.value
        XCTAssertEqual(text, "原文\n")
    }

    /// 系统的`trashItem`自己会协调。外面又包了协调就互相等：拿一个照样协调的替身试，要能在时限内做完。
    func testTrashIsNotWrappedInAnotherCoordination() async throws {
        let (_, root) = try makeStore()
        let documents = root.appending(path: "Documents2", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let suite = "mdmde.trash.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let isStuck = Flag(false)
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: documents, trashItem: { url in
            // 和系统一样，在自己的队列上协调；等不到就算死锁
            let done = DispatchSemaphore(value: 0)
            let coordinator = NSFileCoordinator()
            nonisolated(unsafe) let shared = coordinator
            DispatchQueue.global().async {
                shared.coordinate(writingItemAt: url, options: .forDeleting, error: nil) { try? FileManager.default.removeItem(at: $0) }
                done.signal()
            }
            if done.wait(timeout: .now() + 2) == .timedOut {
                isStuck.value = true
                coordinator.cancel()
                throw CocoaError(.userCancelled)
            }
        })
        let path = try await store.createDocument(in: WorkspaceStore.defaultWorkspaceName, named: "要删的")
        let result = try await store.trashOrDelete(paths: [path])
        XCTAssertFalse(isStuck.value, "外面又包了一层协调，和系统自己的互相等")
        XCTAssertEqual(result.deletedPaths, [path])
    }
}
