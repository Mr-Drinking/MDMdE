// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Darwin
import MarkdownCore
import XCTest
@testable import MDMdE

/// 做到一半停下来的文件操作：读不出、空间满、换了号、取消了。不留名字和做成了一样的半份，不把原件弄没；
/// 障碍没了照常做得成。先放成隐藏临时名的规则在包里的 `UnfinishedItemTests`，这里看各个入口有没有照着用。
@MainActor
final class UnfinishedFileOperationTests: XCTestCase {
    // MARK: - 拷贝、导入

    /// 拷贝、复制、导入文件夹，里面有一篇读不出：不留下半个文件夹，也不留隐藏的临时文件夹。读得出了再来，照常做成。
    func testFailedFolderCopyLeavesNothingBehind() async throws {
        let fm = FileManager.default
        for name in ["复制", "粘贴", "粘贴（老入口）", "导入"] {
            let env = try makeEnv()
            let source = (name == "导入" ? env.root : env.documents.appending(path: "甲夹")).appending(path: "资料", directoryHint: .isDirectory)
            try fm.createDirectory(at: source, withIntermediateDirectories: true)
            for i in 1...6 { try Data("第\(i)篇".utf8).write(to: source.appending(path: "\(i).md")) }
            let unreadable = source.appending(path: "3.md").path
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable)
            await env.store.rescanAllWorkspacesAsync()
            let target = env.documents.appending(path: name == "复制" ? "甲夹/资料副本" : "乙夹/资料")
            let before = try entries(target.deletingLastPathComponent())
            func run() async throws {
                switch name {
                case "复制": _ = try await env.store.duplicate(path: "甲夹/资料")
                case "粘贴": _ = try await env.store.copy(paths: ["甲夹/资料"], toFolder: "乙夹", conflictPolicy: .ask)
                case "导入": _ = try await env.store.importItems(from: [source], intoFolder: "乙夹")
                default: _ = try await env.store.copy(paths: ["甲夹/资料"], toFolder: "乙夹")
                }
            }
            let failed = await Task { @MainActor in try await run() }.result
            XCTAssertThrowsError(try failed.get(), name)
            XCTAssertEqual(try entries(target.deletingLastPathComponent()), before, "\(name)：留下了东西")

            try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable)
            try await run()
            XCTAssertEqual(try entries(target), (1...6).map { "\($0).md" }, "\(name)：读得出了要能做成")
            XCTAssertEqual(Set(try entries(target.deletingLastPathComponent())), Set(before + [target.lastPathComponent]), name)
        }
    }

    /// 空间满了（用单个文件的大小上限模拟）：另存副本、新建都不留下空文件或半份。
    func testRunningOutOfSpaceLeavesNothingBehind() async throws {
        let env = try makeEnv()
        let folder = env.documents.appending(path: "乙夹", directoryHint: .isDirectory)
        let before = try entries(folder)
        let big = Data(repeating: 65, count: 3 << 20)
        let writes: [(String, @Sendable () async throws -> Void)] = [
            ("另存副本", {
                _ = try await CoordinatedSessionFiles().writeCopy(big, in: folder, base: "副本", ext: ".md", createDirectory: false, guarding: nil)
            }),
            ("新建", { try await WorkspaceStore.coordinatedCreateFile(big, to: folder.appending(path: "新.md")) }),
        ]
        for (name, write) in writes {
            let failed = await withFileSizeLimit(1 << 20) { await Task { try await write() }.result }
            XCTAssertThrowsError(try failed.get(), name)
            XCTAssertEqual(try entries(folder), before, "\(name)：留下了东西")
            try await write()
            XCTAssertEqual(try entries(folder).count, before.count + 1, "\(name)：有空间了要能做成")
            for extra in Set(try entries(folder)).subtracting(before) { try FileManager.default.removeItem(at: folder.appending(path: extra)) }
        }
    }

    /// 大文件夹拷得久，拷完以后换了号、冻结了：不改成正式名字，临时的清掉。
    func testConditionsAreCheckedAgainAfterCopying() async throws {
        let env = try makeEnv()
        let source = env.documents.appending(path: "甲夹/稿.md"), folder = env.documents.appending(path: "乙夹")
        let before = try entries(folder)
        let result = await Task {
            try await WorkspaceStore.copySavedItem(from: source, to: folder.appending(path: "拷来的.md")) {
                // 临时的已经放进来了，正式名字还没有：正好在两步之间
                (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.contains { $0.hasPrefix(".mdmde-part-") } != true
            }
        }.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue(isICloudUnavailable($0), "\($0)") }
        XCTAssertEqual(try entries(folder), before)
    }

    /// 导入拷完、正要放进去时同名的先到了：不盖掉它，换个名字。
    func testImportPicksAnotherNameWhenTheFirstIsTakenAtTheLastMoment() async throws {
        let env = try makeEnv()
        let folder = env.documents.appending(path: "乙夹", directoryHint: .isDirectory), taken = folder.appending(path: "外来.md")
        let source = env.root.appending(path: "外来.md")
        try Data("外来的".utf8).write(to: source)
        let identity = try XCTUnwrap(ImportDiskIdentity(at: folder))
        let account = ICloudAccountCheck(expected: Data("甲".utf8)) {
            // 核对条件是放进去之前的最后一步：这时让同名的先到
            let isCopied = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.contains { $0.hasPrefix(".mdmde-part-") } == true
            if isCopied, !FileManager.default.fileExists(atPath: taken.path) { try? Data("先到的".utf8).write(to: taken) }
            return Data("甲".utf8)
        }
        let fence = ICloudImportFence()
        let permit = ICloudImportPermit(account: account, fence: fence, generation: fence.generation, root: folder, rootIdentity: identity)
        let item = try await WorkspaceStore.coordinatedImportCopy(
            from: source, sourceCloud: nil, named: "外来.md", isDirectory: false,
            into: ImportDestinationSnapshot(destination: .folder("乙夹"), folder: folder, folderIdentity: identity, cloud: permit, excludedNames: []),
            inbox: nil
        )
        XCTAssertEqual(item.url.lastPathComponent, "外来 2.md")
        XCTAssertEqual(text(item.url), "外来的")
        XCTAssertEqual(text(taken), "先到的")
        XCTAssertEqual(Set(try entries(folder)), ["外来 2.md", "外来.md", "稿.md"])
    }

    /// 收件箱里的那一份在等文件夹的时候被原地改写，大小和修改时间都没变：只有比内容才看得出，不能当成原来那份导进来。
    func testInboxRewrittenInPlaceWhileWaitingIsNotImported() async throws {
        let env = try makeEnv()
        let folder = env.documents.appending(path: "乙夹", directoryHint: .isDirectory)
        let source = env.root.appending(path: "交付.md")
        try Data("第一份".utf8).write(to: source)
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: source.path)
        let delivery = try await WorkspaceStore.readInboxDelivery(at: source, key: "交付")
        let target = ImportDestinationSnapshot(
            destination: .folder("乙夹"), folder: folder, folderIdentity: ImportDiskIdentity(at: folder), cloud: nil, excludedNames: []
        )
        let before = try entries(folder)
        let lock = try await holdCopyDirectory(folder)
        let task = Task {
            try await WorkspaceStore.coordinatedImportCopy(
                from: source, sourceCloud: nil, named: "交付.md", isDirectory: false, into: target, inbox: delivery
            )
        }
        try await Task.sleep(for: .milliseconds(80))
        let handle = try FileHandle(forWritingTo: source)
        try handle.write(contentsOf: Data("第二份".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: source.path)
        XCTAssertTrue(delivery.isCurrent, "只看文件属性看不出换过")
        lock.signal()
        let result = await task.result
        XCTAssertThrowsError(try result.get()) {
            guard case .inboxReplaced? = $0 as? FileImportIssue else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try entries(folder), before)
    }

    // MARK: - 等的时候又同步来的 iCloud 文件

    /// 逐个下载的时候又同步来一个没下载的：接着下载，齐了再拷。原来把占位符当成文稿拷进来，还报成功。
    func testFolderImportWaitsForFilesThatArriveWhileDownloading() async throws {
        let env = try makeEnv(download: Self.download { logical in
            guard logical.lastPathComponent == "一.md" else { return }
            try Data("占位".utf8).write(to: logical.deletingLastPathComponent().appending(path: ".二.md.icloud"))
        })
        let source = env.root.appending(path: "云盘夹", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("占位".utf8).write(to: source.appending(path: ".一.md.icloud"))
        _ = try await env.store.importItems(from: [source], intoFolder: "乙夹")
        XCTAssertEqual(try entries(env.documents.appending(path: "乙夹/云盘夹")), ["一.md", "二.md"])
        XCTAssertEqual(text(env.documents.appending(path: "乙夹/云盘夹/二.md")), "正文")
    }

    /// 工作区里拷贝、复制 iCloud 文件夹，正等着的时候又同步来一个：同样下载齐了再拷。
    func testFolderCopyWaitsForFilesThatArriveWhileWaiting() async throws {
        for name in ["粘贴", "粘贴（老入口）", "复制"] {
            let env = try makeEnv(download: Self.download())
            let source = env.cloud.appending(path: "云夹/资料", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try Data("一".utf8).write(to: source.appending(path: "一.md"))
            await env.store.rescanAllWorkspacesAsync()
            let lock = try await holdCopyDirectory(source)
            let task = Task { @MainActor in
                switch name {
                case "粘贴": _ = try await env.store.copy(paths: ["iCloud:云夹/资料"], toFolder: "乙夹", conflictPolicy: .ask)
                case "复制": _ = try await env.store.duplicate(path: "iCloud:云夹/资料")
                default: _ = try await env.store.copy(paths: ["iCloud:云夹/资料"], toFolder: "乙夹")
                }
            }
            try await Task.sleep(for: .milliseconds(120))
            try Data("占位".utf8).write(to: source.appending(path: ".二.md.icloud"))
            lock.signal()
            try await task.value
            let target = name == "复制" ? env.cloud.appending(path: "云夹/资料副本") : env.documents.appending(path: "乙夹/资料")
            XCTAssertEqual(try entries(target), ["一.md", "二.md"], name)
            XCTAssertEqual(text(target.appending(path: "二.md")), "正文", name)
        }
    }

    /// 系统说下载好了，磁盘上却还是占位符：试过一次就报下载不下来，不来回转圈，也不留半份。
    func testFolderThatNeverFinishesDownloadingIsReported() async throws {
        let env = try makeEnv(download: { logical, _ in logical })
        let source = env.root.appending(path: "云盘夹", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("占位".utf8).write(to: source.appending(path: ".一.md.icloud"))
        let before = try entries(env.documents.appending(path: "乙夹"))
        let result = await Task { @MainActor in try await env.store.importItems(from: [source], intoFolder: "乙夹") }.result
        XCTAssertThrowsError(try result.get()) {
            guard case .timedOut("一.md")? = $0 as? ICloudDownloadError else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try entries(env.documents.appending(path: "乙夹")), before)
    }

    // MARK: - 同名替换

    /// 原件刚移到「最近删除」就取消：第二步照样做完。不能原件没了，新的也没来。
    func testReplaceIsNotLeftHalfDoneWhenCancelled() async throws {
        for isCopy in [false, true] {
            let canceller = Canceller()
            let env = try makeEnv(onTrashed: { canceller.cancel() })
            let task = Task { @MainActor in
                await canceller.waitUntilSet()
                return isCopy
                    ? try await env.store.copy(paths: ["甲夹/稿.md"], toFolder: "乙夹", conflictPolicy: .replace)
                    : try await env.store.move(paths: ["甲夹/稿.md"], toFolder: "乙夹", conflictPolicy: .replace)
            }
            canceller.set { task.cancel() }
            let result = try await task.value
            XCTAssertTrue(task.isCancelled, "用例要真的在两步之间取消")
            XCTAssertEqual(result.mapping, ["甲夹/稿.md": "乙夹/稿.md"])
            XCTAssertEqual(text(env.trash.appending(path: "稿.md")), "旧稿")
            XCTAssertEqual(text(env.documents.appending(path: "乙夹/稿.md")), "新稿")
            XCTAssertEqual(text(env.documents.appending(path: "甲夹/稿.md")), isCopy ? "新稿" : nil)
        }
    }

    /// 还没开始移就取消了：一个都不移，也不当成移不进「最近删除」去问要不要永久删除。再做一次照常移走。
    func testCancelledDeleteIsNotTakenForAFailedOne() async throws {
        let env = try makeEnv()
        await env.store.rescanAllWorkspacesAsync()
        let result = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await env.store.trashOrDelete(paths: ["甲夹/稿.md", "乙夹/稿.md"])
        }.result
        XCTAssertThrowsError(try result.get()) {
            let partial = $0 as? PartialFileOperationError<DeleteResult>
            XCTAssertTrue(partial?.underlying is CancellationError, "\($0)")
            XCTAssertEqual(partial?.completed.deletedPaths, [])
        }
        XCTAssertEqual(try entries(env.trash), [])
        let deleted = try await env.store.trashOrDelete(paths: ["甲夹/稿.md"])
        XCTAssertEqual(deleted.deletedPaths, ["甲夹/稿.md"])
        XCTAssertEqual(deleted.needsPermanentConfirmation, [])
        XCTAssertEqual(try entries(env.trash), ["稿.md"])
    }

    /// 等文件协调的时候 iCloud 冻结了：什么都没改，提示说清是 iCloud 的缘故，和别的时候冻结说的一样。
    func testFreezeWhileWaitingIsExplained() async throws {
        let actions: [(String, @MainActor (WindowModel) -> Void)] = [
            ("新建", { $0.createDocument(at: .folder("iCloud:云夹"), named: "新") }),
            ("新建文件夹", { $0.createFolder(at: .folder("iCloud:云夹"), named: "新夹") }),
            ("改名", { $0.rename(path: "iCloud:云夹/云稿.md", to: "改.md") }),
            ("复制", { $0.duplicate(path: "iCloud:云夹/云稿.md") }),
            ("移动", { $0.move(paths: ["甲夹/稿.md"], toFolder: "iCloud:云夹") }),
            ("粘贴", {
                $0.setFileClipboard(.copy, path: "甲夹/稿.md")
                $0.pasteFileTreeItem(intoFolder: "iCloud:云夹")
            }),
        ]
        for (name, action) in actions {
            let env = try makeEnv()
            let folder = env.cloud.appending(path: "云夹")
            try Data("云稿".utf8).write(to: folder.appending(path: "云稿.md"))
            await env.store.rescanAllWorkspacesAsync()
            let window = WindowModel(shared: SharedAppStore(store: env.store, defaults: env.defaults), isPrimaryWindow: false)
            let lock = try await holdCopyDirectory(folder)
            action(window)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertNil(window.pendingErrorAlert, name)
            env.store.setICloudFrozen(true)
            lock.signal()
            for _ in 0..<250 where window.pendingErrorAlert == nil { try await Task.sleep(for: .milliseconds(20)) }
            let alert = try XCTUnwrap(window.pendingErrorAlert, name)
            XCTAssertEqual(alert.message, FileImportIssue.iCloudUnavailable.localizedDescription, name)
            XCTAssertEqual(try entries(folder), ["云稿.md"], name)
            XCTAssertEqual(try entries(env.documents.appending(path: "甲夹")), ["稿.md"], name)
        }
    }

    // MARK: - 支撑

    private struct Env { let root: URL, documents: URL, cloud: URL, trash: URL, store: WorkspaceStore, defaults: UserDefaults }

    private func makeEnv(
        onTrashed: (@Sendable () -> Void)? = nil, download: (@Sendable (URL, URL?) async throws -> URL)? = nil
    ) throws -> Env {
        let suite = "mdmde.unfinished.\(UUID().uuidString)", fm = FileManager.default
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(path: suite, directoryHint: .isDirectory)
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        let cloud = root.appending(path: "Cloud", directoryHint: .isDirectory), trash = root.appending(path: "Trash", directoryHint: .isDirectory)
        for folder in [documents.appending(path: "甲夹"), documents.appending(path: "乙夹"), cloud.appending(path: "云夹"), trash] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("新稿".utf8).write(to: documents.appending(path: "甲夹/稿.md"))
        try Data("旧稿".utf8).write(to: documents.appending(path: "乙夹/稿.md"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = WorkspaceStore(
            defaults: defaults, documentsDirectoryURL: documents, iCloudDocumentsDirectoryURL: cloud,
            trashItem: { url in
                try FileManager.default.moveItem(at: url, to: trash.appending(path: url.lastPathComponent))
                onTrashed?()
            }, downloadUbiquitousItem: download
        )
        return Env(root: root, documents: documents, cloud: cloud, trash: trash, store: store, defaults: defaults)
    }

    /// 下载：占位符换成正文，再做 `after`。
    private nonisolated static func download(
        after: @escaping @Sendable (URL) throws -> Void = { _ in }
    ) -> @Sendable (URL, URL?) async throws -> URL {
        { logical, placeholder in
            try Data("正文".utf8).write(to: logical)
            if let placeholder { try? FileManager.default.removeItem(at: placeholder) }
            try after(logical)
            return logical
        }
    }

    /// 文件夹里的全部条目，包括隐藏的。
    private func entries(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    /// 期间这个进程写的单个文件不能超过 `bytes`，超过就写失败，和空间满了一样。
    private func withFileSizeLimit<T: Sendable>(_ bytes: rlim_t, _ body: () async -> T) async -> T {
        let previousHandler = signal(SIGXFSZ, SIG_IGN)
        var previous = rlimit()
        getrlimit(RLIMIT_FSIZE, &previous)
        var limited = rlimit(rlim_cur: bytes, rlim_max: previous.rlim_max)
        XCTAssertEqual(setrlimit(RLIMIT_FSIZE, &limited), 0)
        let value = await body()
        XCTAssertEqual(setrlimit(RLIMIT_FSIZE, &previous), 0)
        signal(SIGXFSZ, previousHandler)
        return value
    }
}

/// 让操作自己在半途取消所在的任务：先等外面把任务交进来再开始做。
private nonisolated final class Canceller: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?
    func set(_ action: @escaping @Sendable () -> Void) { lock.withLock { self.action = action } }
    func cancel() { lock.withLock { action }?() }
    func waitUntilSet() async { while lock.withLock({ action == nil }) { await Task.yield() } }
}
