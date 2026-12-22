// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 修复重构计划 3E-2：工作区列表（`WorkspaceStore.workspaces`）怎么合成、什么时候换上。
//   · 列表里有什么、按什么顺序，文稿目录和 iCloud 容器里的文件夹的 ID 在重新扫描之间不变，扫描进行中又来了改动时
//     最后套上的是新的那一份：改之前就是这样，先钉住；
//   · 重新扫描时列表和文件索引一起换上，中间没有只换了一边的时候：这是 3E-2 改的，改之前的实现上这一条不过。
//     挂载外部文件夹（新挂、重新授权）是 3E-4 加进这一条的：3E-4 之前挂载时列表先换、索引等扫描。

import MarkdownCore
import Observation
import XCTest
@testable import MDMdE

@MainActor
final class WorkspaceListTests: XCTestCase {
    // MARK: - 列表里有什么

    func testListOrderAndKinds() async throws {
        let env = try makeEnvironment()
        let fm = FileManager.default
        let defaultName = WorkspaceStore.defaultWorkspaceName

        let localNames = ["乙", "甲", "10章", "2章", "外部文稿"]
        for name in localNames {
            try makeFolder(env.documents.appending(path: name, directoryHint: .isDirectory))
        }
        // 不算工作区的：隐藏的文件夹、系统的收件箱、指向文件夹的符号链接、根目录下的散文件
        try makeFolder(env.documents.appending(path: ".隐藏", directoryHint: .isDirectory))
        try makeFolder(env.documents.appending(path: "Inbox", directoryHint: .isDirectory))
        try fm.createSymbolicLink(
            at: env.documents.appending(path: "链接"),
            withDestinationURL: env.documents.appending(path: "甲", directoryHint: .isDirectory)
        )
        try Data("# 散\n".utf8).write(to: env.documents.appending(path: "散文件.md"))

        // 云端也有一个「斟酌笔记」，和本机的那个各算各的
        let cloudNames = ["云乙", "云甲", defaultName]
        for name in cloudNames {
            try makeFolder(env.iCloudDocuments.appending(path: name, directoryHint: .isDirectory))
        }
        try Data("# 云散\n".utf8).write(to: env.iCloudDocuments.appending(path: "云散.md"))

        try Data("# 交来的\n".utf8).write(to: env.documents.appending(path: "外部文稿/交来的.md"))

        // 两个同名的外部文件夹
        let firstExternal = env.root.appending(path: "外面/一/资料", directoryHint: .isDirectory)
        let secondExternal = env.root.appending(path: "外面/二/资料", directoryHint: .isDirectory)
        try makeFolder(firstExternal)
        try makeFolder(secondExternal)

        let store = makeStore(env)
        try await store.mountExternalFolder(url: firstExternal)
        try await store.mountExternalFolder(url: secondExternal)

        let byName: (String, String) -> Bool = { $0.localizedStandardCompare($1) == .orderedAscending }
        let sortedLocal = localNames.sorted(by: byName)
        let sortedCloud = cloudNames.sorted(by: byName)
        let externalNames = ["资料", "资料 2"].map { WorkspacePath.deviceLogicalRoot(forFolderName: $0) }
        let expectedNames = [defaultName]
            + sortedLocal
            + sortedCloud.map { WorkspacePath.iCloudLogicalRoot(forFolderName: $0) }
            + externalNames

        XCTAssertEqual(store.workspaces.map(\.name), expectedNames)
        XCTAssertLessThan(
            try XCTUnwrap(sortedLocal.firstIndex(of: "2章")), try XCTUnwrap(sortedLocal.firstIndex(of: "10章")),
            "同一处的文件夹按名字排，数字按大小"
        )
        XCTAssertEqual(
            store.workspaces.map(\.origin),
            [.builtIn]
                + Array(repeating: .appDocumentsFolder, count: localNames.count)
                + Array(repeating: .iCloudDocumentsFolder, count: cloudNames.count)
                + [.externalBookmark, .externalBookmark]
        )
        XCTAssertEqual(
            store.workspaces.map(\.section),
            Array(repeating: .workspace, count: 1 + localNames.count)
                + Array(repeating: .iCloud, count: cloudNames.count)
                + Array(repeating: .device, count: 2)
        )
        XCTAssertEqual(
            store.workspaces.map { $0.rootURL?.lastPathComponent },
            [defaultName] + sortedLocal + sortedCloud + ["资料", "资料"]
        )
        XCTAssertEqual(Set(store.workspaces.map(\.id)).count, expectedNames.count, "每个工作区的 ID 都不一样")
        XCTAssertFalse(store.workspaces.contains(where: \.bookmarkNeedsReauth))

        // 散文件不算工作区，平铺在各自分区的根目录下
        XCTAssertEqual(store.rootLooseFiles(in: .workspace), ["散文件.md"])
        XCTAssertEqual(store.rootLooseFiles(in: .iCloud), [WorkspacePath.iCloudLogicalRoot(forFolderName: "云散.md")])
        assertListMatchesIndex(store)

        // 下次启动合成出来的是同一份
        let relaunched = makeStore(env)
        XCTAssertEqual(relaunched.workspaces.map(\.name), expectedNames)
        XCTAssertEqual(relaunched.workspaces.map(\.origin), store.workspaces.map(\.origin))
        assertListMatchesIndex(relaunched)
    }

    // MARK: - 根文件夹的 ID

    /// 文稿目录和 iCloud 容器里的文件夹没有存下来的 ID，这次运行期间按文件夹名记着：重新扫描多少次都是同一个。
    func testManagedRootFolderIDsStayTheSameAcrossRescans() async throws {
        let env = try makeEnvironment()
        try makeFolder(env.documents.appending(path: "甲", directoryHint: .isDirectory))
        try makeFolder(env.iCloudDocuments.appending(path: "甲", directoryHint: .isDirectory))
        let store = makeStore(env)
        let cloudPath = WorkspacePath.iCloudLogicalRoot(forFolderName: "甲")
        let localID = try XCTUnwrap(store.workspace(named: "甲")).id
        let cloudID = try XCTUnwrap(store.workspace(named: cloudPath)).id
        XCTAssertNotEqual(localID, cloudID, "本机和云端同名的文件夹各有各的 ID")

        for _ in 0..<3 {
            await store.rescanAllWorkspacesAsync()
            XCTAssertEqual(store.workspace(named: "甲")?.id, localID)
            XCTAssertEqual(store.workspace(named: cloudPath)?.id, cloudID)
        }

        // 运行中才出现的文件夹：第一次扫到时拿到 ID，以后不变，也不影响原有的
        try makeFolder(env.documents.appending(path: "乙", directoryHint: .isDirectory))
        await store.rescanAllWorkspacesAsync()
        let laterID = try XCTUnwrap(store.workspace(named: "乙")).id
        XCTAssertNotEqual(laterID, localID)
        XCTAssertNotEqual(laterID, cloudID)

        // 几次扫描叠在一起（先开始的那一份结果作废、重扫）也一样
        try makeFolder(env.documents.appending(path: "丙", directoryHint: .isDirectory))
        let overlapping = (0..<3).map { _ in Task { await store.rescanAllWorkspacesAsync() } }
        for task in overlapping { await task.value }
        let overlappedID = try XCTUnwrap(store.workspace(named: "丙")).id
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(store.workspace(named: "丙")?.id, overlappedID)
        XCTAssertEqual(store.workspace(named: "乙")?.id, laterID)
        XCTAssertEqual(store.workspace(named: "甲")?.id, localID)
        XCTAssertEqual(store.workspace(named: cloudPath)?.id, cloudID)
    }

    // MARK: - 什么时候换上

    /// 扫描还没做完又来了改动：最后套上的是改动之后的那一份，先开始的那次扫描不会把旧的列表或索引写回去。
    func testChangeArrivingDuringAScanEndsUpInBothListAndIndex() async throws {
        let env = try makeEnvironment()
        let store = makeStore(env)

        // 让先开始的那次扫描走到不同的地方再插进来（还没开始、在后台列目录、在后台扫文件）
        for yields in 0..<6 {
            let name = "后到\(yields)"
            let earlier = Task { await store.rescanAllWorkspacesAsync() }
            for _ in 0..<yields { await Task.yield() }
            let folder = env.documents.appending(path: name, directoryHint: .isDirectory)
            try makeFolder(folder)
            try Data("# 稿\n".utf8).write(to: folder.appending(path: "稿.md"))
            await store.rescanAllWorkspacesAsync()
            XCTAssertNotNil(store.workspace(named: name), "让出 \(yields) 次")
            XCTAssertTrue(store.isFile("\(name)/稿.md"), "让出 \(yields) 次")
            await earlier.value
            XCTAssertNotNil(store.workspace(named: name), "让出 \(yields) 次")
            XCTAssertTrue(store.isFile("\(name)/稿.md"), "让出 \(yields) 次")
            assertListMatchesIndex(store)
        }

        // 扫描进行中挂载、卸载外部文件夹
        let externalName = WorkspacePath.deviceLogicalRoot(forFolderName: "资料")
        for yields in 0..<6 {
            let external = env.root.appending(path: "外面/\(yields)/资料", directoryHint: .isDirectory)
            try makeFolder(external)
            try Data("# 稿\n".utf8).write(to: external.appending(path: "稿.md"))

            let beforeMount = Task { await store.rescanAllWorkspacesAsync() }
            for _ in 0..<yields { await Task.yield() }
            let mounted = try await store.mountExternalFolder(url: external)
            XCTAssertEqual(mounted.name, externalName)
            await beforeMount.value
            XCTAssertEqual(store.workspace(named: externalName)?.id, mounted.id, "让出 \(yields) 次")
            XCTAssertTrue(store.isFile("\(externalName)/稿.md"), "让出 \(yields) 次")
            assertListMatchesIndex(store)

            let beforeUnmount = Task { await store.rescanAllWorkspacesAsync() }
            for _ in 0..<yields { await Task.yield() }
            let removed = await store.unmountExternalWorkspace(named: externalName)
            XCTAssertTrue(removed)
            await beforeUnmount.value
            XCTAssertNil(store.workspace(named: externalName), "让出 \(yields) 次")
            XCTAssertFalse(store.isFile("\(externalName)/稿.md"), "让出 \(yields) 次")
            assertListMatchesIndex(store)
        }
    }

    /// 重新扫描时工作区列表和文件索引一起换上：界面什么时候重新读，列表里的工作区和索引里的顶层文件夹都对得上。
    /// 改之前列表先换、索引要等后台扫完才换，中间那一段新文件夹已经在列表里、索引里还没有（修复重构计划 1E 记过）。
    /// 挂载外部文件夹也在这一条里（3E-4 起挂载也等扫描完一起换）。卸载不在：它先放掉安全作用域、
    /// 马上从列表里拿掉，索引随后跟上（作者 2026-12-16 定不改）。
    func testRescanSwapsListAndIndexTogether() async throws {
        let env = try makeEnvironment()
        let ledger = FolderAccessLedger()
        // 上次运行挂着「资料」「笔记」，两次启动之间书签失效：这次一开始就是两行等重新授权的
        let lost = try makeExternalFolder(in: env, "外面/一/资料")
        let third = try makeExternalFolder(in: env, "外面/笔记")
        let (lostRecord, thirdRecord) = try await mountInEarlierRun(env, ledger: ledger, lost, third)
        ledger.revokeBookmarks(for: lost)
        ledger.revokeBookmarks(for: third)
        let store = makeStore(env, ledger: ledger)
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(store.workspaces(in: .device).map(\.bookmarkNeedsReauth), [true, true])
        let fm = FileManager.default
        let watcher = ListIndexWatcher(store)

        // 文稿目录、iCloud 容器里在外面多出来和少掉的文件夹
        let local = env.documents.appending(path: "外面建的", directoryHint: .isDirectory)
        let cloud = env.iCloudDocuments.appending(path: "云端来的", directoryHint: .isDirectory)
        let cloudPath = WorkspacePath.iCloudLogicalRoot(forFolderName: "云端来的")
        try makeFolder(local)
        try makeFolder(cloud)
        await store.rescanAllWorkspacesAsync()
        XCTAssertNotNil(store.workspace(named: "外面建的"))
        XCTAssertNotNil(store.workspace(named: cloudPath))
        try fm.removeItem(at: local)
        try fm.removeItem(at: cloud)
        await store.rescanAllWorkspacesAsync()
        XCTAssertNil(store.workspace(named: "外面建的"))
        XCTAssertNil(store.workspace(named: cloudPath))

        // App 里新建、改名、删除根文件夹
        let created = try await store.createFolder(at: .appDocumentsRoot, named: "项目")
        let renamed = try await store.rename(path: created, to: "计划")
        XCTAssertNotNil(store.workspace(named: renamed))
        let deleted = try await store.trashOrDelete(paths: [renamed], permanently: true)
        XCTAssertEqual(deleted.deletedPaths, [renamed])
        let cloudCreated = try await store.createFolder(at: .iCloudDocumentsRoot, named: "云项目")

        // 导入、删除单文件都同步刷新索引，工作区列表不增加分区。
        let original = try makeExternalFile(in: env, folder: "别处", name: "原件.md")
        let imported = try await store.receiveIncomingFile(url: original)
        XCTAssertEqual(store.workspaces(in: .device).map(\.id), [lostRecord.id, thirdRecord.id])
        let removed = try await store.trashOrDelete(paths: [imported])
        XCTAssertEqual(removed.deletedPaths, [imported])
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))

        // iCloud 云盘不可用、又可用：云端的工作区和它们在索引里的内容一起消失、一起回来
        await store.updateICloudState(.unavailable(.notSignedIn))
        XCTAssertNil(store.workspace(named: cloudCreated))
        await store.updateICloudState(.available(documentsURL: env.iCloudDocuments))
        XCTAssertNotNil(store.workspace(named: cloudCreated))

        // 挂载外部文件夹：新挂的连同里面的文件一起出现
        let kept = try makeExternalFolder(in: env, "外面/二/资料")
        let keptRecord = try await store.mountExternalFolder(url: kept)
        XCTAssertTrue(store.isFile("\(keptRecord.name)/稿.md"))

        // 「资料 2」的书签失效了，再挂一个：只动新挂的那一行，它正开着，照旧能用（重构 G3；要重新授权也是下次启动的事）
        ledger.revokeBookmarks(for: kept)
        _ = try await store.mountExternalFolder(url: try makeExternalFolder(in: env, "外面/又一个"))
        XCTAssertEqual(store.workspace(named: keptRecord.name)?.bookmarkNeedsReauth, false)
        XCTAssertTrue(store.isFile("\(keptRecord.name)/稿.md"))

        // 重新授权，选的是另一个文件夹：这一行换了名字和地址
        let found = try makeExternalFolder(in: env, "外面/找回来的")
        let foundRecord = try await store.mountExternalFolder(url: found, replacingWorkspaceID: lostRecord.id)
        XCTAssertEqual(foundRecord.id, lostRecord.id)
        XCTAssertTrue(store.isFile("\(foundRecord.name)/稿.md"))

        // 「笔记」重新授权时选中了另一个已经挂着的文件夹：两行并成一行
        XCTAssertEqual(store.workspace(named: thirdRecord.name)?.bookmarkNeedsReauth, true)
        let merged = try await store.mountExternalFolder(url: kept, replacingWorkspaceID: thirdRecord.id)
        XCTAssertEqual(merged.id, keptRecord.id)
        XCTAssertNil(store.workspace(named: thirdRecord.name))

        // 挂着的文件夹在外面改了名，再挂一次：还是这一行，名字和索引一起跟上
        let foundRenamed = found.deletingLastPathComponent().appending(path: "又改名的", directoryHint: .isDirectory)
        try fm.moveItem(at: found, to: foundRenamed)
        let followed = try await store.mountExternalFolder(url: foundRenamed)
        XCTAssertEqual(followed.id, foundRecord.id)
        XCTAssertTrue(store.isFile("\(followed.name)/稿.md"))
        XCTAssertEqual(ledger.violations, [])

        let mismatches = await watcher.finish()
        XCTAssertGreaterThanOrEqual(watcher.checks, 16, "工作区变化和单文件导入、删除都应触发检查")
        XCTAssertEqual(mismatches, [])
    }

    // MARK: - 辅助

    /// 列表里的工作区和文件索引里的顶层文件夹是同一批：扫描把每个工作区的名字记成顶层文件夹，别的文件夹路径里都带 `/`。
    private func assertListMatchesIndex(_ store: WorkspaceStore, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(
            Set(store.workspaces.map(\.name)), store.folders.filter { !$0.contains("/") },
            "工作区列表和文件索引对不上", file: file, line: line
        )
    }

    private struct Environment {
        let root: URL
        let documents: URL
        let iCloudDocuments: URL
        let defaults: UserDefaults
    }

    /// 每次用全新的文稿目录、云端目录和偏好，测试不碰模拟器里用户的文稿。
    private func makeEnvironment() throws -> Environment {
        let suite = "mdmde.workspaceList.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        let iCloudDocuments = root.appending(path: "ICloudDocuments", directoryHint: .isDirectory)
        try makeFolder(documents)
        try makeFolder(iCloudDocuments)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        return Environment(root: root, documents: documents, iCloudDocuments: iCloudDocuments, defaults: defaults)
    }

    /// 上次运行里挂好两个外部文件夹，然后退出 App。
    private func mountInEarlierRun(
        _ env: Environment, ledger: FolderAccessLedger, _ first: URL, _ second: URL
    ) async throws -> (WorkspaceRecord, WorkspaceRecord) {
        let store = makeStore(env, ledger: ledger)
        return (try await store.mountExternalFolder(url: first), try await store.mountExternalFolder(url: second))
    }

    /// 同一个环境再建一个，相当于下次启动。给了账本的话，安全作用域和书签走账本（能让书签失效）。
    private func makeStore(_ env: Environment, ledger: FolderAccessLedger? = nil) -> WorkspaceStore {
        WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.documents,
            iCloudDocumentsDirectoryURL: env.iCloudDocuments,
            trashItem: { try FileManager.default.removeItem(at: $0) },
            securityScope: ledger?.system ?? .live
        )
    }

    private func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    /// 文稿目录和云端目录以外的一个文件夹，里面有一篇文稿，当作「文件」App 里别处的文件夹。
    private func makeExternalFolder(in env: Environment, _ path: String) throws -> URL {
        let folder = env.root.appending(path: path, directoryHint: .isDirectory)
        try makeFolder(folder)
        try Data("# 稿\n".utf8).write(to: folder.appending(path: "稿.md"))
        return folder
    }

    /// 文稿目录和云端目录以外的一个文件，当作「文件」App 里别处的原件。
    private func makeExternalFile(in env: Environment, folder: String, name: String) throws -> URL {
        let directory = env.root.appending(path: folder, directoryHint: .isDirectory)
        try makeFolder(directory)
        let url = directory.appending(path: name)
        try Data("# \(name)\n".utf8).write(to: url)
        return url
    }
}

/// 像界面那样看着工作区列表和文件索引：哪一个变了，就在改它的那段代码让出主线程以后重新读一遍，
/// 记下列表和索引对不上的时候。对得上是指：列表里的工作区和索引里的顶层文件夹是同一批；
/// 列表里能用的工作区，索引里记着的根目录就是它的地址，等重新授权的那些索引里没有地址。
@MainActor
private final class ListIndexWatcher {
    private let store: WorkspaceStore
    private(set) var checks = 0
    private var mismatches: [String] = []
    private var isFinished = false

    init(_ store: WorkspaceStore) {
        self.store = store
        watch()
    }

    private func watch() {
        withObservationTracking {
            _ = store.workspaces
            _ = store.folders
            _ = store.files
        } onChange: { [weak self] in
            // 这里是在属性改之前调的，新的值要等这一段同步代码跑完才读得到
            Task { @MainActor in
                guard let self, !self.isFinished else { return }
                self.check()
                self.watch()
            }
        }
    }

    private func check() {
        checks += 1
        let listed = Set(store.workspaces.map(\.name))
        let indexed = store.folders.filter { !$0.contains("/") }
        if listed != indexed {
            mismatches.append("第 \(checks) 次：列表 \(listed.sorted())，索引 \(indexed.sorted())")
        }
        for workspace in store.workspaces {
            let listedRoot = workspace.bookmarkNeedsReauth ? nil : workspace.rootURL
            if store.url(for: workspace.name) != listedRoot {
                mismatches.append("第 \(checks) 次：\(workspace.name) 在列表里的地址和索引里的不一样")
            }
        }
    }

    /// 等排着队的那一次读完，再读最后一遍，交出对不上的记录。
    func finish() async -> [String] {
        for _ in 0..<3 { await Task.yield() }
        check()
        isFinished = true
        return mismatches
    }
}
