// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 修复重构计划 3E-3：iCloud 文件的同步状态和按需下载，从 `WorkspaceStore` 外面看到的表现。
// 这些用例先写、在收成子对象之前的实现上全部通过，钉住原来就有的行为：
//   · 同一路径的下载共用一个底层任务：等待的人全部取消了才取消它；取消以后还没停下来的那一次不碍着新的一次；
//     要等最新版的人不搭普通的下载；
//   · 下载成功、失败、取消以后文件和各级文件夹的徽标，要不要重新扫描；
//   · 实时元数据和磁盘上的记录怎么合：下载完成不等元数据跟上，元数据报了「已是最新」就清掉旧的出错记录，容器不可用时元数据清空。
// `ICloudSyncTests` 里原有的几条（失败后重试、两个人共用一次下载、文件夹的汇总和批量下载）照旧。

import MarkdownCore
import XCTest
@testable import MDMdE

@MainActor
final class ICloudDownloadStateTests: XCTestCase {
    private let folder = "iCloud:随笔"

    // MARK: - 共用一次下载

    func testNoDownloadForAFileThatIsAlreadyHere() async throws {
        let env = try makeEnvironment()
        try writeFile("已有.md", in: env)
        let gate = DownloadGate()
        let store = makeStore(env, gate: gate)

        let url = try await store.ensureDownloaded(path: "\(folder)/已有.md")
        XCTAssertEqual(url.lastPathComponent, "已有.md")
        XCTAssertEqual(gate.callCount, 0, "本机已经有的文件不发起下载")
        XCTAssertEqual(store.syncStatus(for: "\(folder)/已有.md"), .current)

        do {
            _ = try await store.ensureDownloaded(path: "\(folder)/没有这一篇.md")
            XCTFail("索引里没有的路径应当报错")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileNoSuchFile)
        }
        XCTAssertEqual(gate.callCount, 0)
        assertFolderBadgesMatchFiles(store)
    }

    /// 对文件夹点「立即下载」失败的横幅：里面还有没下的就留着，后来都下载下来了自己收起。
    func testFolderDownloadFailureGoesAwayOnceEverythingIsHere() async throws {
        let env = try makeEnvironment()
        for name in ["甲.md", "乙.md"] { try writePlaceholder(for: name, in: env) }
        let gate = DownloadGate()
        let store = makeStore(env, gate: gate)
        let shared = SharedAppStore(store: store, defaults: env.defaults)
        shared.reportDownloadFailure(of: folder, ICloudDownloadError.failed("网络不通"))
        for (index, name) in ["甲.md", "乙.md"].enumerated() {
            XCTAssertEqual(shared.currentNotice?.notice.title, "无法下载“随笔”", "还有没下的")
            let download = Task { try await store.ensureDownloaded(path: "\(folder)/\(name)") }
            try await waitUntil("下载开始") { gate.callCount == index + 1 }
            gate.succeed(index)
            _ = try await download.value
        }
        XCTAssertNil(shared.currentNotice)
    }

    /// 「立即下载」失败出横幅；后来从别的路上下载下来了就去掉，那个文件再改名也不会又冒出来。
    func testDownloadFailureIsGoneForGoodOnceTheFileIsHere() async throws {
        let env = try makeEnvironment()
        try writePlaceholder(for: "云端稿.md", in: env)
        let gate = DownloadGate()
        let store = makeStore(env, gate: gate), path = "\(folder)/云端稿.md"
        let shared = SharedAppStore(store: store, defaults: env.defaults)
        let window = WindowModel(shared: shared, isPrimaryWindow: false)
        window.requestDownloadICloudItem(path)
        try await waitUntil("下载开始") { gate.callCount == 1 }
        gate.fail(0, with: ICloudDownloadError.failed("网络不通"))
        try await waitUntil("横幅") { window.notice?.notice.title == "无法下载“云端稿.md”" }
        let again = Task { try await store.ensureDownloaded(path: path) }
        try await waitUntil("再下一次") { gate.callCount == 2 }
        XCTAssertNotNil(window.notice)
        gate.succeed(1)
        _ = try await again.value
        XCTAssertNil(window.notice)
        try await waitUntil("真的去掉") { shared.notices.entries.isEmpty }
        _ = try await store.rename(path: path, to: "改了名.md")
        XCTAssertFalse(store.isFile(path))
        XCTAssertNil(window.notice)
    }

    /// 给只在云端的文稿改名，命名框开着的时候它下载下来了，磁盘上换成了另一个文件：问的还是它，照改。
    func testRenamingACloudOnlyDocumentSurvivesItsDownload() async throws {
        let env = try makeEnvironment()
        try writePlaceholder(for: "云端稿.md", in: env)
        let gate = DownloadGate()
        let store = makeStore(env, gate: gate), path = "\(folder)/云端稿.md"
        let window = WindowModel(shared: SharedAppStore(store: store, defaults: env.defaults), isPrimaryWindow: false)
        window.requestRename(path)
        let download = Task { try await store.ensureDownloaded(path: path) }
        try await waitUntil("下载开始") { gate.callCount == 1 }
        gate.succeed(0)
        _ = try await download.value
        await store.rescanAllWorkspacesAsync()
        XCTAssertNotNil(window.renameRequest)
        XCTAssertTrue(window.press("好", input: "改了名.md"))
        try await waitUntil("改好") { store.isFile("\(folder)/改了名.md") }
        XCTAssertNil(window.pendingErrorAlert)
    }

    func testDownloadStopsOnlyWhenEveryWaiterHasCancelled() async throws {
        let env = try makeEnvironment()
        try writePlaceholder(for: "云端稿.md", in: env)
        let gate = DownloadGate()
        let store = makeStore(env, gate: gate)
        let path = "\(folder)/云端稿.md"
        XCTAssertEqual(store.syncStatus(for: path), .notDownloaded)

        let first = Task { try await store.ensureDownloaded(path: path) }
        let second = Task { try await store.ensureDownloaded(path: path) }
        try await waitUntil("下载开始") { gate.callCount == 1 }
        try await settle()
        XCTAssertEqual(gate.callCount, 1, "两个人等同一个文件，底层只下一次")
        XCTAssertEqual(store.syncStatus(for: path), .downloading)
        XCTAssertEqual(store.syncStatus(for: folder), .downloading)
        XCTAssertFalse(store.canRequestDownload(for: path), "正在下载的不再给「立即下载」")
        XCTAssertFalse(store.canRequestDownload(for: folder))
        XCTAssertTrue(store.isCloudOnlyFile(path), "还没下完的占位文件仍然只在云端")
        assertFolderBadgesMatchFiles(store)

        // 下载途中元数据报了进度：仍然是下载中，进度带上
        let key = try metadataKey(for: path, in: store)
        store.applyMetadataAvailability([
            key: ICloudItemAvailability(
                syncStatus: .downloading, isMissingLocalContent: true, canRequestDownload: false, downloadProgress: 0.6
            ),
        ])
        XCTAssertEqual(store.syncStatus(for: path), .downloading)
        XCTAssertEqual(try XCTUnwrap(store.downloadProgress(for: path)), 0.6, accuracy: 0.0001)
        assertFolderBadgesMatchFiles(store)
        store.applyMetadataAvailability([:])

        first.cancel()
        await assertCancelled(first)
        try await settle()
        XCTAssertEqual(gate.cancelledCalls, [], "还有人在等，底层的下载不能停")
        XCTAssertEqual(store.syncStatus(for: path), .downloading)

        second.cancel()
        await assertCancelled(second)
        try await waitUntil("底层的下载停下、徽标回到未下载") { store.syncStatus(for: path) == .notDownloaded }
        XCTAssertEqual(gate.cancelledCalls, [0], "等待的人都取消了，底层的下载跟着取消")
        XCTAssertTrue(store.canRequestDownload(for: path), "取消不算出错，可以再点「立即下载」")
        XCTAssertTrue(store.isCloudOnlyFile(path))
        XCTAssertNotNil(store.placeholderURL(for: path))
        XCTAssertEqual(store.syncStatus(for: folder), .notDownloaded)
        XCTAssertTrue(store.canRequestDownload(for: folder))
        assertFolderBadgesMatchFiles(store)

        // 再要一次是一次新的下载
        let third = Task { try await store.ensureDownloaded(path: path) }
        try await waitUntil("新的一次下载开始") { gate.callCount == 2 }
        gate.succeed(1)
        let url = try await third.value
        XCTAssertEqual(url.lastPathComponent, "云端稿.md")
        XCTAssertEqual(store.syncStatus(for: path), .current)
        XCTAssertFalse(store.isCloudOnlyFile(path))
        XCTAssertNil(store.placeholderURL(for: path))
        XCTAssertEqual(store.syncStatus(for: folder), .current)
        assertFolderBadgesMatchFiles(store)
    }

    func testRequestCancelledBeforeItStartsWaitingLeavesNothingBehind() async throws {
        let env = try makeEnvironment()
        try writePlaceholder(for: "云端稿.md", in: env)
        let gate = DownloadGate()
        let store = makeStore(env, gate: gate)
        let path = "\(folder)/云端稿.md"

        let early = Task { try await store.ensureDownloaded(path: path) }
        early.cancel()
        await assertCancelled(early)
        try await waitUntil("徽标回到未下载") {
            store.syncStatus(for: path) == .notDownloaded && store.syncStatus(for: self.folder) == .notDownloaded
        }
        XCTAssertTrue(store.canRequestDownload(for: path))
        XCTAssertTrue(store.canRequestDownload(for: folder))
        assertFolderBadgesMatchFiles(store)

        let again = Task { try await store.ensureDownloaded(path: path) }
        try await waitUntil("新的一次下载开始") { gate.callCount == 2 }
        gate.succeed(1)
        _ = try await again.value
        XCTAssertEqual(store.syncStatus(for: path), .current)
        assertFolderBadgesMatchFiles(store)
    }

    func testCancelledDownloadStillWindingDownDoesNotDisturbTheNextOne() async throws {
        let env = try makeEnvironment()
        try writePlaceholder(for: "云端稿.md", in: env)
        let gate = DownloadGate()
        // 底层的下载收到取消以后过一会儿才停下来
        gate.endsWhenCancelled = false
        let store = makeStore(env, gate: gate)
        let path = "\(folder)/云端稿.md"

        let first = Task { try await store.ensureDownloaded(path: path) }
        try await waitUntil("下载开始") { gate.callCount == 1 }
        first.cancel()
        await assertCancelled(first)
        try await waitUntil("底层的下载收到取消") { gate.cancelledCalls == [0] }
        XCTAssertEqual(store.syncStatus(for: path), .downloading, "底层那一次还没停下来")

        let second = Task { try await store.ensureDownloaded(path: path) }
        try await waitUntil("新的一次下载开始") { gate.callCount == 2 }
        XCTAssertEqual(store.syncStatus(for: path), .downloading)

        // 先前那一次这时才停下来：不能把新的这一次的状态冲掉
        gate.fail(0, with: ICloudDownloadError.cancelled)
        try await settle()
        XCTAssertEqual(store.syncStatus(for: path), .downloading)
        XCTAssertEqual(store.syncStatus(for: folder), .downloading)
        XCTAssertFalse(store.canRequestDownload(for: path))
        assertFolderBadgesMatchFiles(store)

        gate.succeed(1)
        _ = try await second.value
        XCTAssertEqual(store.syncStatus(for: path), .current)
        XCTAssertEqual(store.syncStatus(for: folder), .current)
        XCTAssertEqual(store.readTextFromDisk(at: path), "# 云端稿.md\n")
        assertFolderBadgesMatchFiles(store)
    }

    func testWaitingForTheNewestVersionDoesNotJoinAnOrdinaryDownload() async throws {
        let env = try makeEnvironment()
        try writePlaceholder(for: "云端稿.md", in: env)
        let gate = DownloadGate()
        let store = makeStore(env, gate: gate)
        let path = "\(folder)/云端稿.md"

        let ordinary = Task { try await store.ensureDownloaded(path: path) }
        try await waitUntil("普通的下载开始") { gate.callCount == 1 }

        // 「立即下载」要等到最新版，不能搭在只求有内容的那一次上
        let newest = Task { try await store.ensureDownloaded(path: path, waitForCurrent: true) }
        try await waitUntil("等最新版的下载另开一次") { gate.callCount == 2 }

        // 反过来，只求有内容的人可以搭在等最新版的那一次上
        let late = Task { try await store.ensureDownloaded(path: path) }
        try await settle()
        XCTAssertEqual(gate.callCount, 2)

        // 先开的那一次下完了：它的等待者拿到结果，但文件还算在下载中（后一次还在跑）
        gate.succeed(0)
        _ = try await ordinary.value
        try await settle()
        XCTAssertEqual(store.syncStatus(for: path), .downloading)
        XCTAssertEqual(store.syncStatus(for: folder), .downloading)
        assertFolderBadgesMatchFiles(store)

        gate.succeed(1)
        _ = try await newest.value
        _ = try await late.value
        XCTAssertEqual(store.syncStatus(for: path), .current)
        XCTAssertEqual(store.syncStatus(for: folder), .current)
        XCTAssertFalse(store.isCloudOnlyFile(path))
        assertFolderBadgesMatchFiles(store)
    }

    // MARK: - 下载完成以后

    func testRescanOnCompleteDecidesWhetherTheIndexIsRefreshedBeforeReturning() async throws {
        let env = try makeEnvironment()
        try writePlaceholder(for: "甲.md", in: env)
        try writePlaceholder(for: "乙.md", in: env)
        let gate = DownloadGate()
        let store = makeStore(env, gate: gate)
        let first = "\(folder)/甲.md"
        let second = "\(folder)/乙.md"

        // 不要求重新扫描（批量下载时每个文件都这样，最后统一扫一次）
        let quiet = Task { try await store.ensureDownloaded(path: first, rescanOnComplete: false) }
        try await waitUntil("甲开始下载") { gate.callCount == 1 }
        try writeFile("下载途中多出来的一.md", in: env)
        gate.succeed(0)
        _ = try await quiet.value
        XCTAssertFalse(store.isFile("\(folder)/下载途中多出来的一.md"), "没有要求重新扫描，索引不动")
        // 文件自己的状态不等扫描：占位的记录马上取下
        XCTAssertEqual(store.syncStatus(for: first), .current)
        XCTAssertNil(store.placeholderURL(for: first))
        XCTAssertFalse(store.isCloudOnlyFile(first))
        XCTAssertEqual(store.readTextFromDisk(at: first), "# 甲.md\n")
        // 文件夹的汇总也马上跟上：乙还没下
        XCTAssertEqual(store.syncStatus(for: folder), .notDownloaded)
        XCTAssertTrue(store.canRequestDownload(for: folder))
        assertFolderBadgesMatchFiles(store)

        // 后来搭上的人要求重新扫描：两个人拿到结果之前索引都已经跟上
        let alsoQuiet = Task { try await store.ensureDownloaded(path: second, rescanOnComplete: false) }
        try await waitUntil("乙开始下载") { gate.callCount == 2 }
        let wantsRescan = Task { try await store.ensureDownloaded(path: second) }
        try await settle()
        XCTAssertEqual(gate.callCount, 2)
        try writeFile("下载途中多出来的二.md", in: env)
        gate.succeed(1)
        _ = try await alsoQuiet.value
        XCTAssertTrue(store.isFile("\(folder)/下载途中多出来的二.md"), "有人要求了重新扫描，结果交出去之前索引已经是新的")
        _ = try await wantsRescan.value
        XCTAssertEqual(store.syncStatus(for: second), .current)
        XCTAssertEqual(store.syncStatus(for: folder), .current)
        XCTAssertFalse(store.canRequestDownload(for: folder))
        assertFolderBadgesMatchFiles(store)
    }

    func testFailedUpdateOfALocalCopyKeepsItReadableUntilLiveMetadataSaysCurrent() async throws {
        let env = try makeEnvironment()
        try writeFile("已有.md", in: env)
        let gate = DownloadGate()
        let store = makeStore(env, gate: gate)
        let path = "\(folder)/已有.md"
        let key = try metadataKey(for: path, in: store)
        let outdated = ICloudItemAvailability(syncStatus: .outdated, isMissingLocalContent: false, canRequestDownload: true)

        store.applyMetadataAvailability([key: outdated])
        XCTAssertEqual(store.syncStatus(for: path), .outdated)
        XCTAssertTrue(store.canRequestDownload(for: path))
        XCTAssertEqual(store.syncStatus(for: folder), .outdated)
        XCTAssertTrue(store.canRequestDownload(for: folder))
        assertFolderBadgesMatchFiles(store)

        // 平常打开不等新版本，先用本机这一份
        _ = try await store.ensureDownloaded(path: path)
        XCTAssertEqual(gate.callCount, 0)

        // 「立即下载」等新版本，这次没下成
        let update = Task { try await store.ensureDownloaded(path: path, waitForCurrent: true) }
        try await waitUntil("开始拉新版本") { gate.callCount == 1 }
        XCTAssertEqual(store.syncStatus(for: path), .downloading)
        XCTAssertFalse(store.isCloudOnlyFile(path), "本机有旧的一份，拉新版本的时候它仍然读得到")
        gate.fail(0, with: ICloudDownloadError.timedOut("已有.md"))
        do {
            _ = try await update.value
            XCTFail("没下成应当报错")
        } catch let error as ICloudDownloadError {
            guard case .timedOut = error else { return XCTFail("期望超时，实际 \(error)") }
        }
        XCTAssertEqual(store.syncStatus(for: path), .error)
        XCTAssertTrue(store.canRequestDownload(for: path), "出错以后可以重试")
        XCTAssertFalse(store.isCloudOnlyFile(path))
        XCTAssertEqual(store.readTextFromDisk(at: path), "# 已有.md\n")
        XCTAssertEqual(store.syncStatus(for: folder), .error)
        XCTAssertTrue(store.canRequestDownload(for: folder))
        assertFolderBadgesMatchFiles(store)

        // 元数据仍然说云端有更新：出错的记录留着
        store.applyMetadataAvailability([key: outdated])
        XCTAssertEqual(store.syncStatus(for: path), .error)
        // 系统自己把新版本拉下来了，元数据报「已是最新」：出错的记录清掉，徽标不卡在出错上
        store.applyMetadataAvailability([key: .localCurrent])
        XCTAssertEqual(store.syncStatus(for: path), .current)
        XCTAssertFalse(store.canRequestDownload(for: path))
        XCTAssertEqual(store.syncStatus(for: folder), .current)
        XCTAssertFalse(store.canRequestDownload(for: folder))
        assertFolderBadgesMatchFiles(store)

        // 取消不是出错：回到原来的「云端有更新」
        store.applyMetadataAvailability([key: outdated])
        let cancelled = Task { try await store.ensureDownloaded(path: path, waitForCurrent: true) }
        try await waitUntil("再拉一次") { gate.callCount == 2 }
        cancelled.cancel()
        await assertCancelled(cancelled)
        try await waitUntil("徽标回到云端有更新") { store.syncStatus(for: path) == .outdated }
        XCTAssertTrue(store.canRequestDownload(for: path))
        XCTAssertFalse(store.isCloudOnlyFile(path))
        XCTAssertEqual(store.syncStatus(for: folder), .outdated)
        assertFolderBadgesMatchFiles(store)
    }

    func testFinishedDownloadDoesNotWaitForLiveMetadataToCatchUp() async throws {
        let env = try makeEnvironment()
        // 两个文件在磁盘上都有（系统的免数据文件看起来就是这样），缺不缺内容由元数据说
        try writeFile("甲.md", in: env)
        try writeFile("乙.md", in: env)
        try writeFile("丙.md", in: env)
        let gate = DownloadGate()
        let store = makeStore(env, gate: gate)
        let first = "\(folder)/甲.md"
        let second = "\(folder)/乙.md"
        let third = "\(folder)/丙.md"
        let metadata = [
            try metadataKey(for: first, in: store):
                ICloudItemAvailability(syncStatus: .notDownloaded, isMissingLocalContent: true, canRequestDownload: true),
            try metadataKey(for: second, in: store):
                ICloudItemAvailability(
                    syncStatus: .downloading, isMissingLocalContent: true, canRequestDownload: false, downloadProgress: 0.3
                ),
            try metadataKey(for: third, in: store):
                ICloudItemAvailability(syncStatus: .uploading, isMissingLocalContent: false, canRequestDownload: false),
        ]
        store.applyMetadataAvailability(metadata)
        XCTAssertTrue(store.isCloudOnlyFile(first))
        XCTAssertNil(store.readTextFromDisk(at: first), "元数据说没有内容的文件不当成文本读")
        XCTAssertTrue(store.isCloudOnlyFile(second))
        XCTAssertEqual(store.syncStatus(for: second), .downloading)
        XCTAssertEqual(store.syncStatus(for: third), .uploading)
        XCTAssertEqual(store.syncStatus(for: folder), .downloading)
        XCTAssertTrue(store.canRequestDownload(for: folder))
        assertFolderBadgesMatchFiles(store)

        for (index, path) in [first, second].enumerated() {
            let download = Task { try await store.ensureDownloaded(path: path, rescanOnComplete: false) }
            try await waitUntil("开始下载") { gate.callCount == index + 1 }
            gate.succeed(index)
            _ = try await download.value
            // 元数据还是旧的那一份，没有重新扫描，也没有新的元数据
            XCTAssertEqual(store.syncStatus(for: path), .current, "下完以后不等元数据刷新")
            XCTAssertFalse(store.isCloudOnlyFile(path))
            XCTAssertEqual(store.readTextFromDisk(at: path), "# \(WorkspacePath.name(of: path))\n")
        }
        XCTAssertEqual(store.syncStatus(for: third), .uploading, "别的文件的记录不动")
        XCTAssertEqual(store.syncStatus(for: folder), .uploading)
        XCTAssertFalse(store.canRequestDownload(for: folder))
        assertFolderBadgesMatchFiles(store)
    }

    func testLosingTheContainerDropsLiveMetadata() async throws {
        let env = try makeEnvironment()
        try writeFile("已有.md", in: env)
        let store = makeStore(env, gate: DownloadGate())
        let path = "\(folder)/已有.md"
        let key = try metadataKey(for: path, in: store)
        store.applyMetadataAvailability([
            key: ICloudItemAvailability(syncStatus: .error, isMissingLocalContent: true, canRequestDownload: true),
        ])
        XCTAssertEqual(store.syncStatus(for: path), .error)
        XCTAssertEqual(store.syncStatus(for: folder), .error)

        await store.updateICloudState(.unavailable(.notSignedIn))
        XCTAssertFalse(store.isFile(path))
        await store.updateICloudState(.available(documentsURL: env.iCloudDocuments))
        XCTAssertTrue(store.isFile(path))
        XCTAssertEqual(store.syncStatus(for: path), .current, "容器离开可用时元数据清空，等查询重新报上来")
        XCTAssertFalse(store.isCloudOnlyFile(path))
        XCTAssertEqual(store.syncStatus(for: folder), .current)
        XCTAssertFalse(store.canRequestDownload(for: folder))
        assertFolderBadgesMatchFiles(store)
    }

    // MARK: - 辅助

    /// 每个文件夹的徽标都等于它下面所有文件现在的状态合起来：汇总和文件的状态没有对不上的时候。
    private func assertFolderBadgesMatchFiles(_ store: WorkspaceStore, file: StaticString = #filePath, line: UInt = #line) {
        for folder in store.folders.sorted() {
            let prefix = folder + "/"
            let descendants = store.files.filter { $0.hasPrefix(prefix) }.map { store.availability(for: $0) }
            let expectedStatus = descendants.map(\.syncStatus).reduce(.current, ICloudItemSyncStatus.merged)
            let expectedDownloadable = descendants.contains {
                ($0.canRequestDownload || $0.isMissingLocalContent) && $0.syncStatus != .downloading
            }
            XCTAssertEqual(store.syncStatus(for: folder), expectedStatus, "“\(folder)”的徽标", file: file, line: line)
            XCTAssertEqual(
                store.canRequestDownload(for: folder), expectedDownloadable, "“\(folder)”能不能立即下载", file: file, line: line
            )
        }
    }

    private func assertCancelled(_ task: Task<URL, any Error>, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await task.value
            XCTFail("取消了的等待应当报取消", file: file, line: line)
        } catch let error as ICloudDownloadError {
            guard case .cancelled = error else { return XCTFail("期望取消，实际 \(error)", file: file, line: line) }
        } catch is CancellationError {
            // 也算
        } catch {
            XCTFail("期望取消，实际 \(error)", file: file, line: line)
        }
    }

    private func waitUntil(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
    ) async throws {
        for _ in 0..<300 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "等不到：\(what)", file: file, line: line)
    }

    /// 让排着队的任务先跑完，再接着断言「没有发生」的事。
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(40))
    }

    private func metadataKey(for path: String, in store: WorkspaceStore) throws -> String {
        ICloudSyncService.normalizedPathKey(for: try XCTUnwrap(store.url(for: path)))
    }

    private struct Environment {
        let root: URL
        let documents: URL
        let iCloudDocuments: URL
        let defaults: UserDefaults

        var notes: URL { iCloudDocuments.appending(path: "随笔", directoryHint: .isDirectory) }
    }

    private func makeEnvironment() throws -> Environment {
        let suite = "mdmde.icloudDownload.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let env = Environment(
            root: root,
            documents: root.appending(path: "Documents", directoryHint: .isDirectory),
            iCloudDocuments: root.appending(path: "ICloudDocuments", directoryHint: .isDirectory),
            defaults: try XCTUnwrap(UserDefaults(suiteName: suite))
        )
        try FileManager.default.createDirectory(at: env.documents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: env.notes, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        return env
    }

    private func makeStore(_ env: Environment, gate: DownloadGate) -> WorkspaceStore {
        WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.documents,
            iCloudDocumentsDirectoryURL: env.iCloudDocuments,
            downloadUbiquitousItem: { logicalURL, placeholderURL in
                try await gate.download(logicalURL: logicalURL, placeholderURL: placeholderURL)
            }
        )
    }

    private func writeFile(_ name: String, in env: Environment) throws {
        try Data("# \(name)\n".utf8).write(to: env.notes.appending(path: name))
    }

    /// 云端有、本机还没下的文件，在磁盘上是一个 `.名字.icloud` 的占位文件。
    private func writePlaceholder(for name: String, in env: Environment) throws {
        try Data("placeholder".utf8).write(
            to: env.notes.appending(path: ICloudPlaceholder.placeholderName(forRealFileName: name))
        )
    }
}

extension ICloudDownloadStateTests {
    func testReviewDownloadAfterContainerSwitch() async throws {
        let old = try makeEnvironment()
        let new = try makeEnvironment()
        try writePlaceholder(for: "云端稿.pdf", in: old)
        try writePlaceholder(for: "云端稿.pdf", in: new)
        let gate = DownloadGate()
        gate.endsWhenCancelled = false
        let store = makeStore(old, gate: gate)
        let path = "\(folder)/云端稿.pdf"
        let first = Task { try await store.ensureDownloaded(path: path) }
        try await waitUntil("开始下载") { gate.callCount == 1 }
        await store.updateICloudState(.loading)
        await store.updateICloudState(.available(documentsURL: new.iCloudDocuments))
        let currentURL = try XCTUnwrap(store.url(for: path))
        XCTAssertTrue(currentURL.path.contains(new.root.lastPathComponent))
        let second = Task { try await store.ensureDownloaded(path: path) }
        try await settle()
        gate.succeed(0)
        await assertCancelled(first)
        try await settle()
        XCTAssertEqual(store.syncStatus(for: path), .downloading, "旧下载的完成不能撤下新下载")
        XCTAssertTrue(store.isCloudOnlyFile(path))
        gate.succeed(1)
        let received = try await second.value
        XCTAssertEqual(received, currentURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: currentURL.path))
        XCTAssertEqual(gate.callCount, 2)
    }
}
