// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import Synchronization
import XCTest
@testable import MDMdE

/// 往 iCloud 里写凭的许可（`ICloudImportPermit`）：点按的时候签，写进去之前、打开之前看它还作不作数。
/// 正等着文件协调的时候才换号，逐个写入点拦不拦得住，在 `ICloudFreezeIntegrationTests` 里。
@MainActor
final class ICloudPermitTests: XCTestCase {
    // MARK: - 许可从哪儿来

    private typealias Entry = (name: String, run: @MainActor (WorkspaceStore, ICloudImportPermit?) async throws -> Void)

    private let entries: [Entry] = [
        ("新建文稿", { _ = try await $0.createDocument(in: "iCloud://夹", named: "新", cloudPermit: $1) }),
        ("新建文件夹", { _ = try await $0.createFolder(in: "iCloud://夹", named: "新夹", cloudPermit: $1) }),
        ("按完整路径新建在根目录", { _ = try await $0.createDocumentAtFullLogicalPath("iCloud://新.md", cloudPermit: $1) }),
        ("按完整路径新建", { _ = try await $0.createDocumentAtFullLogicalPath("iCloud://夹/里/新.md", cloudPermit: $1) }),
        ("改名", { _ = try await $0.rename(path: "iCloud://夹/甲.md", to: "改.md", cloudPermit: $1) }),
        ("根文件夹改名", { _ = try await $0.rename(path: "iCloud://夹", to: "改夹", cloudPermit: $1) }),
        ("制作副本", { _ = try await $0.duplicate(path: "iCloud://夹/甲.md", cloudPermit: $1) }),
        ("移进", { _ = try await $0.move(paths: ["本机夹/稿.md"], toFolder: "iCloud://夹", cloudPermit: $1) }),
        ("移出", { _ = try await $0.move(paths: ["iCloud://夹/甲.md"], toFolder: "本机夹", cloudPermit: $1) }),
        ("拷进", { _ = try await $0.copy(paths: ["本机夹/稿.md"], toFolder: "iCloud://夹", conflictPolicy: .ask, cloudPermit: $1) }),
        ("拷出", { _ = try await $0.copy(paths: ["iCloud://夹/甲.md"], toFolder: "本机夹", conflictPolicy: .ask, cloudPermit: $1) }),
        ("移到iCloud根目录", { _ = try await $0.move(paths: ["本机夹/稿.md"], toRootOf: .iCloud, cloudPermit: $1) }),
        ("移到本地根目录", { _ = try await $0.move(paths: ["iCloud://夹/甲.md"], toRootOf: .local, cloudPermit: $1) }),
    ]

    /// 碰到 iCloud 又没带许可的一律不做，不在里面补签：补签认的是此刻的账号，旧请求就写进新账号了。带上就照常做。
    func testEntriesDoNotSignForThemselves() async throws {
        for (name, run) in entries {
            let env = try await makeEnv(), before = env.contents
            let result = await Task { try await run(env.store, nil) }.result
            XCTAssertThrowsError(try result.get(), name) { XCTAssertTrue(isICloudUnavailable($0), "\(name)：\($0)") }
            XCTAssertEqual(env.contents, before, name)
            try await run(env.store, env.store.iCloudImportPermit())
            XCTAssertNotEqual(env.contents, before, "\(name)：带上许可要能做成")
        }
    }

    /// 删除认的是提问那一刻的那一个。没认下来的不删，也不在做的时候现认：现认的可能已经换过了。
    func testNothingIsDeletedWithoutAConfirmedTarget() async throws {
        for path in ["iCloud://夹/甲.md", "本机夹/稿.md"] as [WorkspacePath] {
            let env = try await makeEnv(), before = env.contents
            for permanently in [false, true] {
                let result = await Task { try await env.store.trashOrDelete(paths: [path], permanently: permanently, confirmed: [:]) }.result
                XCTAssertThrowsError(try result.get(), path.address)
                XCTAssertEqual(env.contents, before, path.address)
            }
            let target = try XCTUnwrap(env.store.deleteTarget(for: path))
            let done = try await env.store.trashOrDelete(paths: [path], permanently: true, confirmed: [path: target])
            XCTAssertEqual(done.deletedPaths, [path])
        }
    }

    /// 本机的不用许可。
    func testLocalOperationsNeedNoPermit() async throws {
        let env = try await makeEnv()
        env.account.value = nil
        XCTAssertNil(try env.store.iCloudImportPermit(touching: ["本机夹", "本机夹/稿.md"]))
        XCTAssertThrowsError(try env.store.iCloudImportPermit(touching: ["本机夹", "iCloud://夹"]))
        let created = try await env.store.createDocument(in: "本机夹", named: "新", cloudPermit: nil)
        let moved = try await env.store.move(paths: [created], toRootOf: .local, cloudPermit: nil)
        XCTAssertEqual(moved.mapping, ["本机夹/新.md": "新.md"])
    }

    /// 点按的那一刻签不出许可（账号标识变了，通知还没到），紧接着又签得出了：不做，说是 iCloud 的缘故。再点一次照常做。
    /// 轮到做的时候再签，认的是那时的账号。
    func testNothingIsSignedLaterThanTheTap() async throws {
        typealias Tap = (name: String, start: (WindowModel) -> Void, finish: (WindowModel) -> Void)
        let paste: (WorkspacePath) -> (WindowModel) -> Void = { folder in {
            $0.setFileClipboard(.copy, path: "本机夹/稿.md")
            $0.pasteFileTreeItem(intoFolder: folder)
        } }
        let taps: [Tap] = [
            ("命名框里新建文稿", { $0.requestCreate(.file, in: "iCloud://夹") }, { $0.confirmCreateItem($0.createItemRequest!, inputName: "新") }),
            ("命名框里新建文件夹", { $0.requestCreate(.folder, in: "iCloud://夹") }, { $0.confirmCreateItem($0.createItemRequest!, inputName: "新夹") }),
            ("地址栏里新建", { $0.createDocumentAtFullPath("iCloud://夹/新.md") }, { _ in }),
            ("改名", { $0.rename(path: "iCloud://夹/甲.md", to: "改.md") }, { _ in }),
            ("制作副本", { $0.duplicate(path: "iCloud://夹/甲.md") }, { _ in }),
            ("移进", { $0.move(paths: ["本机夹/稿.md"], toFolder: "iCloud://夹") }, { _ in }),
            ("移出", { $0.move(paths: ["iCloud://夹/甲.md"], toFolder: "本机夹") }, { _ in }),
            ("移到iCloud根目录", { $0.move(paths: ["本机夹/稿.md"], toRootOf: .iCloud) }, { _ in }),
            ("移到本地根目录", { $0.move(paths: ["iCloud://夹/甲.md"], toRootOf: .local) }, { _ in }),
            ("粘贴", paste("iCloud://夹"), { _ in }),
            ("粘贴到根目录", paste(WorkspacePath(.iCloud)), { _ in }),
        ]
        for (name, start, finish) in taps {
            let env = try await makeEnv(), before = env.contents, window = env.window
            env.account.value = Data("乙".utf8)
            start(window)
            env.account.value = LiveAccount.ours
            finish(window)
            try await waitUntil(name) { window.pendingErrorAlert != nil }
            XCTAssertEqual(window.pendingErrorAlert?.message, FileImportIssue.iCloudUnavailable.localizedDescription, name)
            XCTAssertEqual(env.contents, before, name)

            window.pendingErrorAlert = nil
            start(window)
            finish(window)
            try await waitUntil("\(name)：再点一次要能做成") { env.contents != before || window.pendingErrorAlert != nil }
            XCTAssertNil(window.pendingErrorAlert, name)
        }
    }

    // MARK: - 什么时候看

    /// 许可还作数，iCloud 就一定能写：冻结、断开、重新连接、关 iCloud 云盘，每一种都当场换代次（`ICloudImportFence`），所以看许可就够了。
    /// 以后给「能不能写」加条件，忘了换代次，这里会报。出错时按种子重放：`TEST_RUNNER_MDMDE_PERMIT_SEED`、`TEST_RUNNER_MDMDE_PERMIT_SEQUENCES`。
    func testAValidPermitMeansICloudCanBeWritten() async throws {
        let variables = ProcessInfo.processInfo.environment
        let first = variables["MDMDE_PERMIT_SEED"].flatMap(UInt64.init) ?? 1
        let count = variables["MDMDE_PERMIT_SEQUENCES"].flatMap(UInt64.init) ?? 25
        for seed in first..<(first + count) {
            var random = SplitMix(state: seed), log: [String] = [], signed: [ICloudImportPermit] = []
            let env = try await makeEnv(), root = Mutex<URL?>(env.container)
            try FileManager.default.createDirectory(at: env.root.appending(path: "乙/Documents/夹"), withIntermediateDirectories: true)
            let roots = [env.container, env.root.appending(path: "乙"), nil], accounts = [LiveAccount.ours, Data("乙".utf8), nil]
            let account = env.account, defaults = MemoryDefaults()
            defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
            let store = WorkspaceStore(
                defaults: defaults, documentsDirectoryURL: env.local, initialICloudState: .loading, evictICloudDirectory: { _ in }
            )
            let sync = ICloudSyncService(
                startsMetadataQuery: false, defaults: defaults, identityTokenData: { account.value }, containerResolver: { _ in root.withLock { $0 } }
            )
            let shared = SharedAppStore(store: store, defaults: defaults, iCloudSync: sync)
            let window = WindowModel(shared: shared, isPrimaryWindow: false)
            try await waitUntil("种子 \(seed)") { (try? store.iCloudImportPermit()) != nil }
            for _ in 0..<40 {
                switch random.next() % 10 {
                case 0:
                    let place = Int(random.next() % 3)
                    root.withLock { $0 = roots[place] }
                    sync.refreshContainer()
                    log.append("容器换成\(place)，重新连接")
                case 1, 2:
                    let place = Int(random.next() % 3)
                    account.value = accounts[place]
                    if random.next() % 2 == 0 { sync.recheckIdentity() }
                    log.append("账号换成\(place)")
                case 3:
                    sync.recheckIdentity()
                    log.append("核对账号")
                case 4, 5:
                    Task { await shared.reloadFrozenICloudSessions() }
                    log.append("重新载入")
                case 6:
                    Task { _ = await shared.disableICloudDrive() }
                    log.append("关iCloud云盘")
                case 7:
                    shared.enableICloudDrive()
                    log.append("开iCloud云盘")
                case 8:
                    window.openFile("iCloud://夹/甲.md")
                    log.append("打开一篇")
                default:
                    root.withLock { $0 = roots[0] }
                    account.value = accounts[0]
                    sync.refreshContainer(reportUnchanged: true)
                    log.append("都恢复")
                }
                for _ in 0..<(random.next() % 6 + 1) {
                    if let permit = try? store.iCloudImportPermit() { signed.append(permit) }
                    let stale = signed.contains { $0.isCurrent && !store.canUseICloudImportGeneration($0.generation) }
                    guard !stale else { return XCTFail("种子 \(seed)：许可还作数，iCloud却不能写了\n\(log.joined(separator: "\n"))") }
                    if random.next() % 4 == 0 { try await Task.sleep(for: .milliseconds(3)) } else { await Task.yield() }
                }
            }
            XCTAssertFalse(signed.isEmpty)
        }
    }

    /// 建好了，等重新扫描的时候换了号：同一个路径在新账号里是另一篇，不打开，说是 iCloud 的缘故。
    func testNothingIsOpenedWhenTheAccountChangesDuringTheRescan() async throws {
        let existing: Entry = ("按完整路径新建，已经有了", { _ = try await $0.createDocumentAtFullLogicalPath("iCloud://夹/甲.md", cloudPermit: $1) })
        let creations = entries.filter { $0.name.contains("新建") } + [existing]
        XCTAssertEqual(creations.count, 5)
        for (name, run) in creations {
            let env = try await makeEnv(), permit = try env.store.iCloudImportPermit()
            env.store.onIndexApplied = { _ in env.account.value = Data("乙".utf8) }
            let result = await Task { try await run(env.store, permit) }.result
            XCTAssertThrowsError(try result.get(), name) { XCTAssertTrue(isICloudUnavailable($0), "\(name)：\($0)") }
        }
    }

    /// 一批移了一项以后冻结：后面的没有移，要说出来。冻结时索引整个空了，不能当成没有这几项悄悄跳过去。
    func testFreezeBetweenTwoItemsIsReported() async throws {
        typealias Move = (WorkspaceStore, ICloudImportPermit) async throws -> MoveResult
        let paths: [WorkspacePath] = ["iCloud://夹/甲.md", "iCloud://夹/乙.md"]
        let moves: [(String, Move)] = [
            ("移到文件夹", { try await $0.move(paths: paths, toFolder: "本机夹", cloudPermit: $1) }),
            ("移到根目录", { try await $0.move(paths: paths, toRootOf: .local, cloudPermit: $1) }),
        ]
        for (name, move) in moves {
            var store: WorkspaceStore?
            let env = try await makeEnv(files: NotifyingFiles { @MainActor in store?.loseICloud() })
            store = env.store
            let permit = try env.store.iCloudImportPermit()
            let result = await Task { try await move(env.store, permit) }.result
            XCTAssertThrowsError(try result.get(), name) { error in
                let partial = error as? PartialFileOperationError<MoveResult>
                XCTAssertTrue(partial.map { isICloudUnavailable($0.underlying) } == true, "\(name)：\(error)")
                XCTAssertEqual(partial?.completed.mapping.keys.sorted(), [paths[0]], name)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: env.cloud.appending(path: "夹/甲.md").path), name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: env.cloud.appending(path: "夹/乙.md").path), name)
        }
    }

    /// 一项移好了、一项同名，等最后那次扫描的时候冻结：不再问同名的怎么办。那时答了，签的已经是另一个账号的许可。
    func testConflictsAreNotAskedAfterAFreeze() async throws {
        typealias Transfer = (WorkspaceStore, ICloudImportPermit) async throws -> MoveResult
        let paths: [WorkspacePath] = ["本机夹/稿.md", "本机夹/乙.md"]
        let transfers: [(String, Transfer)] = [
            ("移动", { try await $0.move(paths: paths, toFolder: "iCloud://夹", cloudPermit: $1) }),
            ("拷贝", { try await $0.copy(paths: paths, toFolder: "iCloud://夹", conflictPolicy: .ask, cloudPermit: $1) }),
        ]
        for (name, transfer) in transfers {
            let env = try await makeEnv()
            try Data("本机的\n".utf8).write(to: env.local.appending(path: "本机夹/乙.md"))
            await env.store.rescanAllWorkspacesAsync()
            let asked = try await transfer(env.store, env.store.iCloudImportPermit())
            XCTAssertEqual(asked.conflicts.map(\.sourcePath), [paths[1]], "\(name)：平时照常问")

            try FileManager.default.removeItem(at: env.cloud.appending(path: "夹/稿.md"))
            try Data("稿\n".utf8).write(to: env.local.appending(path: "本机夹/稿.md"))
            await env.store.rescanAllWorkspacesAsync()
            let permit = try env.store.iCloudImportPermit()
            env.store.onIndexApplied = { _ in env.account.value = Data("乙".utf8) }
            let result = await Task { try await transfer(env.store, permit) }.result
            XCTAssertThrowsError(try result.get(), name) { error in
                let partial = error as? PartialFileOperationError<MoveResult>
                XCTAssertTrue(partial.map { isICloudUnavailable($0.underlying) } == true, "\(name)：\(error)")
                XCTAssertEqual(partial?.completed.mapping, [paths[0]: "iCloud://夹/稿.md"], "\(name)：做完的照常交回")
                XCTAssertEqual(partial?.completed.conflicts, [], name)
            }
        }
    }

    /// 同名的选了替换，原件刚移进「最近删除」就换了号：新的不往里放，那里可能已经是新账号的。来源留在原处，说清原件在哪儿。
    func testReplacementStopsWhenTheAccountChangesRightAfterTrashing() async throws {
        typealias Transfer = (WorkspaceStore, ICloudImportPermit) async throws -> MoveResult
        let transfers: [(String, Transfer)] = [
            ("移动", { try await $0.move(paths: ["本机夹/乙.md"], toFolder: "iCloud://夹", conflictPolicy: .replace, cloudPermit: $1) }),
            ("拷贝", { try await $0.copy(paths: ["本机夹/乙.md"], toFolder: "iCloud://夹", conflictPolicy: .replace, cloudPermit: $1) }),
        ]
        for (name, transfer) in transfers {
            let env = try await makeEnv(trash: { url, account in
                try FileManager.default.removeItem(at: url)
                account.value = Data("乙".utf8)
            })
            try Data("本机的\n".utf8).write(to: env.local.appending(path: "本机夹/乙.md"))
            await env.store.rescanAllWorkspacesAsync()
            let permit = try env.store.iCloudImportPermit()
            let result = await Task { try await transfer(env.store, permit) }.result
            XCTAssertThrowsError(try result.get(), name) { error in
                let partial = error as? PartialFileOperationError<MoveResult>
                XCTAssertTrue(error.localizedDescription.contains("已移到“最近删除”"), "\(name)：\(error.localizedDescription)")
                XCTAssertEqual(partial?.completed.replacedPaths, ["iCloud://夹/乙.md"], "\(name)：原件的标签页要关")
                XCTAssertEqual(partial?.completed.mapping, [:], name)
            }
            XCTAssertNil(env.contents["甲/Documents/夹/乙.md"], name)
            XCTAssertEqual(env.contents["Documents/本机夹/乙.md"], "本机的\n", name)
        }
    }

    /// 粘到根目录，已经拷好了，等扫描的时候换了号：说拷好了、没打开。说成没做成的话，照着再来一次就有两份。
    func testAFinishedPasteIsReportedAsCopied() async throws {
        let env = try await makeEnv(), window = env.window
        window.setFileClipboard(.copy, path: "iCloud://夹/甲.md")
        env.store.onIndexApplied = { _ in env.account.value = Data("乙".utf8) }
        window.pasteFileTreeItem(intoFolder: WorkspacePath(.local))
        try await waitUntil { window.pendingErrorAlert != nil }
        XCTAssertEqual(window.pendingErrorAlert?.message, FileImportIssue.copiedButNotOpened("甲.md").localizedDescription)
        XCTAssertEqual(env.contents["Documents/甲.md"], "甲\n")
    }

    /// 还在关稿、还在下载就冻结了：报的是位置变了、取消了，也要照实说是 iCloud 的缘故。
    func testFreezeBeforeTheDiskIsTouchedIsExplained() async throws {
        let cloudOnly: WorkspacePath = "iCloud://夹/云.md"
        for (name, folder) in [("粘贴", "本机夹"), ("粘贴到根目录", WorkspacePath(.local))] {
            let gate = DownloadGate(), env = try await makeEnv(download: gate.download), window = env.window
            try Data("占位".utf8).write(to: env.cloud.appending(path: "夹/.云.md.icloud"))
            await env.store.rescanAllWorkspacesAsync()
            window.setFileClipboard(.copy, path: cloudOnly)
            window.pasteFileTreeItem(intoFolder: folder)
            try await waitUntil(name) { gate.callCount == 1 }
            env.store.loseICloud()
            try await waitUntil(name) { window.pendingErrorAlert != nil }
            XCTAssertEqual(window.pendingErrorAlert?.message, FileImportIssue.iCloudUnavailable.localizedDescription, name)
        }

        let path: WorkspacePath = "iCloud://夹/甲.md"
        let actions: [(String, (WindowModel) throws -> Void)] = [
            ("改名", { $0.rename(path: path, to: "改.md") }),
            ("删除", { window in
                window.requestDelete([path])
                window.confirmDelete(try XCTUnwrap(window.pendingDeleteRequest))
            }),
        ]
        for (name, start) in actions {
            let env = try await makeEnv(), window = env.window
            window.openFile(path)
            let session = try XCTUnwrap(window.documentSession(for: path))
            try await waitUntil { session.isLoaded }
            session.applyExternalBatchReplacement("没存的字")
            let release = try await holdDocument(session)
            try start(window)
            try await waitUntil { window.sessions.isBusy(path) }
            try await Task.sleep(for: .milliseconds(100))
            env.store.loseICloud()
            release.signal()
            try await waitUntil(name) { window.pendingErrorAlert != nil }
            XCTAssertEqual(window.pendingErrorAlert?.message, FileImportIssue.iCloudUnavailable.localizedDescription, name)
            XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: env.cloud.appending(path: "夹").path)), ["甲.md", "乙.md"], name)
        }
    }

    /// 从自家容器里选了一篇拷到本机，还没轮到就换了一代（冻结、重新载入过）：不拷。那时同一个地址上是新账号的另一篇。
    func testImportSourceIsBoundWhenItIsPicked() async throws {
        let env = try await makeEnv(), window = env.window, before = env.contents
        window.requestImportFiles(into: "本机夹")
        window.pick([env.cloud.appending(path: "夹/甲.md")])
        let generation = env.store.beginICloudImportTransition()
        await env.store.updateICloudState(.available(documentsURL: env.cloud), announcedGeneration: generation)
        XCTAssertNoThrow(try env.store.iCloudImportPermit(), "此刻又签得出了，轮到再签就会拷过来")
        try await waitUntil { window.pendingErrorAlert != nil }
        XCTAssertEqual(window.pendingErrorAlert?.message, FileImportIssue.iCloudUnavailable.localizedDescription)
        XCTAssertEqual(env.contents, before)

        window.pendingErrorAlert = nil
        window.requestImportFiles(into: "本机夹")
        window.pick([env.cloud.appending(path: "夹/甲.md")])
        try await waitUntil("再选一次要能拷") { env.contents["Documents/本机夹/甲.md"] == "甲\n" || window.pendingErrorAlert != nil }
        XCTAssertNil(window.pendingErrorAlert)
    }

    /// 系统交来的文件，开始导入时落点就定了。那时冻结着，落在本机；等着读它的时候 iCloud 恢复了，也不改落到 iCloud：那可能是另一个账号的。
    func testIncomingFileKeepsTheDestinationChosenAtTheStart() async throws {
        let env = try await makeEnv(), store = env.store
        let inbox = env.local.appending(path: "Inbox", directoryHint: .isDirectory), delivery = inbox.appending(path: "交来的.md")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try Data("交来的\n".utf8).write(to: delivery)
        store.loseICloud()
        let lock = try await holdCopyDirectory(inbox)
        let task = Task { try await store.receiveIncomingFile(url: delivery, defaultLocation: .iCloud) }
        try await Task.sleep(for: .milliseconds(100))
        _ = store.applyICloudFreezeSignal(.connected(account: LiveAccount.ours, containerPath: env.cloud.path))
        await store.updateICloudState(.available(documentsURL: env.cloud), announcedGeneration: store.beginICloudImportTransition())
        XCTAssertTrue(store.acceptsNewICloudItems, "这时已经能往 iCloud 里放了")
        lock.signal()
        let path = try await task.value
        XCTAssertEqual(path.scope, .local)
        XCTAssertFalse(env.contents.keys.contains { $0.hasPrefix("甲/") && $0.hasSuffix("交来的.md") })
    }

    /// 正等着下载的时候冻结：下载报的是取消，可用户没有取消，照实说是 iCloud 的缘故。
    func testFreezeDuringADownloadIsExplained() async throws {
        let cloudOnly: WorkspacePath = "iCloud://夹/云.md"
        let operations: [Entry] = [
            ("改名", { _ = try await $0.rename(path: cloudOnly, to: "改.md", cloudPermit: $1) }),
            ("制作副本", { _ = try await $0.duplicate(path: cloudOnly, cloudPermit: $1) }),
            ("移出", { _ = try await $0.move(paths: [cloudOnly], toFolder: "本机夹", cloudPermit: $1) }),
            ("拷出", { _ = try await $0.copy(paths: [cloudOnly], toFolder: "本机夹", conflictPolicy: .ask, cloudPermit: $1) }),
            ("移到本地根目录", { _ = try await $0.move(paths: [cloudOnly], toRootOf: .local, cloudPermit: $1) }),
        ]
        for (name, run) in operations {
            let gate = DownloadGate(), env = try await makeEnv(download: gate.download)
            try Data("占位".utf8).write(to: env.cloud.appending(path: "夹/.云.md.icloud"))
            await env.store.rescanAllWorkspacesAsync()
            let before = env.contents, permit = try env.store.iCloudImportPermit()
            let task = Task { try await run(env.store, permit) }
            try await waitUntil(name) { gate.callCount == 1 }
            env.store.loseICloud()
            let result = await task.result
            XCTAssertThrowsError(try result.get(), name) { error in
                let cause = (error as? PartialFileOperationError<MoveResult>)?.underlying ?? error
                XCTAssertTrue(isICloudUnavailable(cause), "\(name)：\(cause)")
            }
            XCTAssertEqual(env.contents, before, name)
        }
    }

    // MARK: - 支撑

    private struct Env {
        let root: URL, local: URL, container: URL, account: LiveAccount
        let store: WorkspaceStore, window: WindowModel
        var cloud: URL { container.appending(path: "Documents", directoryHint: .isDirectory) }

        /// 本机和 iCloud 里的全部条目和内容。
        var contents: [String: String] {
            var result: [String: String] = [:]
            for path in (try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? [] {
                result[path] = (try? String(contentsOf: root.appending(path: path), encoding: .utf8)) ?? "/"
            }
            return result
        }
    }

    /// 本机有「本机夹/稿.md」，iCloud 有「夹/甲.md」「夹/乙.md」。
    private func makeEnv(
        files: any SessionFileSystem = CoordinatedSessionFiles(), download: (@Sendable (URL, URL?) async throws -> URL)? = nil,
        trash: @escaping @Sendable (URL, LiveAccount) throws -> Void = { url, _ in try FileManager.default.removeItem(at: url) }
    ) async throws -> Env {
        let root = URL.temporaryDirectory.resolvingSymlinksInPath().appending(path: "mdmde.permit.\(UUID().uuidString)", directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let local = root.appending(path: "Documents", directoryHint: .isDirectory), container = root.appending(path: "甲", directoryHint: .isDirectory)
        let cloud = container.appending(path: "Documents", directoryHint: .isDirectory)
        for (folder, names) in [(local.appending(path: "本机夹"), ["稿"]), (cloud.appending(path: "夹"), ["甲", "乙"])] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in names { try Data("\(name)\n".utf8).write(to: folder.appending(path: "\(name).md")) }
        }
        let defaults = MemoryDefaults(), account = LiveAccount()
        let store = WorkspaceStore(
            defaults: defaults, documentsDirectoryURL: local, iCloudDocumentsDirectoryURL: cloud,
            trashItem: { try trash($0, account) }, downloadUbiquitousItem: download, sessionFiles: files
        )
        store.cloudAccountCheck = { ICloudAccountCheck(expected: LiveAccount.ours) { account.value } }
        let window = WindowModel(shared: SharedAppStore(store: store, defaults: defaults), isPrimaryWindow: false)
        await store.rescanAllWorkspacesAsync()
        return Env(root: root, local: local, container: container, account: account, store: store, window: window)
    }
}

/// 此刻读到的账号标识。写入点在后台也读它。
private nonisolated final class LiveAccount: Sendable {
    static let ours = Data("甲".utf8)
    private let stored = Mutex<Data?>(LiveAccount.ours)
    var value: Data? {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
}

/// 和真的一样，移完一项叫一声，叫完才返回。
private struct NotifyingFiles: SessionFileSystem {
    let files = CoordinatedSessionFiles()
    let didMove: @MainActor @Sendable () -> Void

    init(didMove: @escaping @MainActor @Sendable () -> Void) { self.didMove = didMove }

    func sameFile(_ lhs: URL, _ rhs: URL) -> Bool { files.sameFile(lhs, rhs) }
    func isSameOrDescendant(_ candidate: URL, of ancestor: URL) -> Bool { files.isSameOrDescendant(candidate, of: ancestor) }
    func fileExists(at url: URL) -> Bool { files.fileExists(at: url) }
    func modificationDate(at url: URL) -> Date? { files.modificationDate(at: url) }
    func isPlaceholder(at url: URL) -> Bool { files.isPlaceholder(at: url) }
    func isParentAccessible(for url: URL) -> Bool { files.isParentAccessible(for: url) }
    func read(at url: URL, version: Bool) async throws -> SessionFileContents { try await files.read(at: url, version: version) }
    func writeCopy(
        _ data: Data, in folder: URL, base: String, ext: String, createDirectory: Bool, guarding target: ConflictTarget?
    ) async throws -> String {
        try await files.writeCopy(data, in: folder, base: base, ext: ext, createDirectory: createDirectory, guarding: target)
    }
    func move(from source: URL, to target: URL) async throws { try await files.move(from: source, to: target) }
    func move(from source: URL, to target: URL, isCurrent: @escaping @Sendable () -> Bool) async throws {
        try await files.move(from: source, to: target, isCurrent: isCurrent)
        didMove()
    }
}
