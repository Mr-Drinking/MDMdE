// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// R11「iCloud出问题整块冻结」App 级集成测试：
/// 覆盖双信号换号去重、账号标识不可读后同号恢复 vs 换号恢复、重启保持冻结、
/// 非冻结波动（下载失败/占位符）、手动关开关、冷启动连接中、多窗口共用一次重载、
/// 无窗口恢复横幅排队、「斟酌笔记」询问作废重问、以及冻结文件树/本地回落导入。
@MainActor
final class ICloudFreezeIntegrationTests: XCTestCase {

    private final class Box<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: T
        init(_ value: T) { self.storage = value }
        var value: T {
            get { lock.withLock { storage } }
            set { lock.withLock { storage = newValue } }
        }
    }

    private struct Env {
        let root: URL
        let localDocs: URL
        let containerA: URL
        let docsA: URL
        let containerB: URL
        let docsB: URL
        let backups: URL
        let defaults: UserDefaults
    }

    private func makeEnv(filesA: [String: String] = [:], filesB: [String: String] = [:]) throws -> Env {
        let suite = "mdmde.r11.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let localDocs = root.appending(path: "LocalDocuments", directoryHint: .isDirectory)
        let containerA = root.appending(path: "ContainerA", directoryHint: .isDirectory)
        let docsA = containerA.appending(path: "Documents", directoryHint: .isDirectory)
        let containerB = root.appending(path: "ContainerB", directoryHint: .isDirectory)
        let docsB = containerB.appending(path: "Documents", directoryHint: .isDirectory)
        let backups = root.appending(path: "Backups", directoryHint: .isDirectory)
        for dir in [localDocs, docsA, docsB] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        for (rel, text) in filesA {
            let url = docsA.appending(path: rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        for (rel, text) in filesB {
            let url = docsB.appending(path: rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        return Env(
            root: root, localDocs: localDocs,
            containerA: containerA, docsA: docsA,
            containerB: containerB, docsB: docsB,
            backups: backups, defaults: defaults
        )
    }

    private func waitUntil(
        timeout: TimeInterval = 5,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("等待超时", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func open(_ path: String, in window: WindowModel, newTab: Bool = false) async throws -> DocumentSession {
        window.openFile(path, inNewTab: newTab)
        let session = try XCTUnwrap(window.documentSession(for: path))
        try await waitUntil { session.isLoaded }
        return session
    }

    // 失败情况 2：NSUbiquityIdentityDidChange 与 KVS AccountChange 两种先后顺序均同步冻结并去重
    func testDualAccountChangeSignalsDeduplicateInBothOrders() async throws {
        for kvsFirst in [true, false] {
            let env = try makeEnv(
                filesA: ["甲.md": "账号甲原文\n"],
                filesB: ["甲.md": "账号乙原文\n"]
            )
            let tokenA = Data("account-A".utf8)
            let tokenB = Data("account-B".utf8)
            let accountBox = Box<Data?>(tokenA)
            let containerBox = Box<URL?>(env.containerA)
            let kv = InMemoryCloudKVStore()

            let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
            let sync = ICloudSyncService(
                startsMetadataQuery: false,
                defaults: env.defaults,
                identityTokenData: { accountBox.value },
                containerResolver: { _ in containerBox.value }
            )
            let prefSync = CloudPreferencesSync(
                cloudStore: kv, defaults: env.defaults, deviceFamily: .phone, accountIdentity: { accountBox.value }
            )
            let shared = SharedAppStore(
                store: store, defaults: env.defaults, iCloudSync: sync, preferencesSync: prefSync, backupDirectory: env.backups
            )
            let win = WindowModel(shared: shared, isPrimaryWindow: false)
            try await waitUntil { store.isFile("iCloud:甲.md") }

            let draft = try await open("iCloud:甲.md", in: win)
            draft.applyExternalBatchReplacement("旧账号未存字")

            // 切换底层账号并按 kvsFirst 顺序依次送达两条信号
            accountBox.value = tokenB
            containerBox.value = env.containerB
            if kvsFirst {
                prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
                XCTAssertTrue(shared.isICloudFrozen, "KVS先到必须同步冻结")
                XCTAssertTrue(draft.isFrozen && draft.document.isWriteBlocked)
                let genAfterFirst = shared.iCloudFreeze.freezeGeneration
                sync.onIdentityDidChange?()
                XCTAssertEqual(shared.iCloudFreeze.freezeGeneration, genAfterFirst, "第二个信号必须去重")
            } else {
                sync.onIdentityDidChange?()
                XCTAssertTrue(shared.isICloudFrozen, "Identity先到必须同步冻结")
                XCTAssertTrue(draft.isFrozen && draft.document.isWriteBlocked)
                let genAfterFirst = shared.iCloudFreeze.freezeGeneration
                prefSync.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
                XCTAssertEqual(shared.iCloudFreeze.freezeGeneration, genAfterFirst, "第二个信号必须去重")
            }

            sync.refreshContainer(reportUnchanged: true)
            try await waitUntil { shared.isICloudRecoveredAwaitingReload }
            XCTAssertEqual(shared.iCloudRecoveryKind, .accountChanged)

            await shared.reloadFrozenICloudSessions()
            XCTAssertFalse(shared.isICloudFrozen)
            XCTAssertTrue(draft.isDetached, "换号后脏稿成只读页，绝不写进新账号")
            XCTAssertEqual(draft.currentText, "旧账号未存字")
            XCTAssertEqual(try String(contentsOf: env.docsB.appending(path: "甲.md"), encoding: .utf8), "账号乙原文\n")
        }
    }

    // 失败情况 3：账号标识读不出期间保留已确认账号，读回后分辨同账号恢复 vs 换号恢复
    func testUnreadableIdentityPreservesConfirmedAccountAndDistinguishesSameAccountVsSwitch() async throws {
        let tokenA = Data("account-A".utf8)
        let tokenB = Data("account-B".utf8)
        for switchToB in [false, true] {
            let env = try makeEnv(
                filesA: ["甲.md": "原文\n"],
                filesB: ["甲.md": "原文\n"]
            )
            let accountBox = Box<Data?>(tokenA)
            let containerBox = Box<URL?>(env.containerA)

            let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
            let sync = ICloudSyncService(
                startsMetadataQuery: false,
                defaults: env.defaults,
                identityTokenData: { accountBox.value },
                containerResolver: { _ in containerBox.value }
            )
            let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: sync, backupDirectory: env.backups)
            let win = WindowModel(shared: shared, isPrimaryWindow: false)
            try await waitUntil { store.isFile("iCloud:甲.md") }
            XCTAssertEqual(env.defaults.data(forKey: ICloudSyncService.lastIdentityTokenDefaultsKey), tokenA)

            let draft = try await open("iCloud:甲.md", in: win)
            draft.applyExternalBatchReplacement("读不出前的输入")

            // 账号标识暂时读不出：冻结，但绝不擦掉已确认账号
            accountBox.value = nil
            sync.onIdentityDidChange?()
            sync.refreshContainer(reportUnchanged: true)
            try await waitUntil { shared.isICloudFrozen && store.iCloudState == .unavailable(.notSignedIn) }
            XCTAssertEqual(env.defaults.data(forKey: ICloudSyncService.lastIdentityTokenDefaultsKey), tokenA, "读不出时必须保留已确认账号")
            XCTAssertEqual(shared.iCloudFreeze.confirmedAccount, tokenA)
            XCTAssertTrue(draft.isFrozen)

            // 账号标识读回（同账号 A 或新账号 B）
            accountBox.value = switchToB ? tokenB : tokenA
            containerBox.value = switchToB ? env.containerB : env.containerA
            if switchToB {
                sync.onIdentityDidChange?()
            }
            sync.refreshContainer(reportUnchanged: true)
            try await waitUntil { shared.isICloudRecoveredAwaitingReload }
            XCTAssertEqual(shared.iCloudRecoveryKind, switchToB ? .accountChanged : .sameAccount)

            await shared.reloadFrozenICloudSessions()
            XCTAssertFalse(shared.isICloudFrozen)
            if switchToB {
                XCTAssertTrue(draft.isDetached)
                XCTAssertEqual(try String(contentsOf: env.docsB.appending(path: "甲.md"), encoding: .utf8), "原文\n")
            } else {
                XCTAssertFalse(draft.isDetached)
                XCTAssertFalse(draft.isFrozen)
                XCTAssertTrue(draft.canEdit)
                XCTAssertEqual(draft.currentText, "读不出前的输入")
                let saved = await draft.flushSaveIfNeeded()
                XCTAssertTrue(saved)
                XCTAssertEqual(try String(contentsOf: env.docsA.appending(path: "甲.md"), encoding: .utf8), "读不出前的输入\n")
            }
        }
    }

    // 失败情况 5：冻结期间进程被杀，重启时 iCloud 仍不正常则冻结着显示，同账号恢复并点「重新载入」后接回原件
    func testRestartWhileStillAbnormalRestoresFrozenThenResumesOnSameAccountReload() async throws {
        let env = try makeEnv(filesA: ["甲.md": "初稿\n"])
        let tokenA = Data("account-A".utf8)
        let containerBox = Box<URL?>(env.containerA)

        let draftID: SessionID
        do {
            let store1 = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
            let sync1 = ICloudSyncService(
                startsMetadataQuery: false,
                defaults: env.defaults,
                identityTokenData: { tokenA },
                containerResolver: { _ in containerBox.value }
            )
            let shared1 = SharedAppStore(store: store1, defaults: env.defaults, iCloudSync: sync1, backupDirectory: env.backups)
            let win1 = WindowModel(shared: shared1, isPrimaryWindow: true)
            try await waitUntil { store1.isFile("iCloud:甲.md") }
            let draft = try await open("iCloud:甲.md", in: win1)
            draftID = draft.id
            draft.applyExternalBatchReplacement("重启前冻结的字")

            containerBox.value = nil
            sync1.refreshContainer()
            try await waitUntil { draft.isFrozen && shared1.isICloudFrozen }
            await shared1.sessions.backups?.drain()
        }

        // 重启：iCloud 仍然不可用
        let store2 = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
        let sync2 = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            identityTokenData: { tokenA },
            containerResolver: { _ in containerBox.value }
        )
        let shared2 = SharedAppStore(store: store2, defaults: env.defaults, iCloudSync: sync2, backupDirectory: env.backups)
        let win2 = WindowModel(shared: shared2, isPrimaryWindow: true)
        try await waitUntil { shared2.sessions.session(id: draftID)?.isLoaded == true }
        let restored = try XCTUnwrap(shared2.sessions.session(id: draftID))
        XCTAssertTrue(restored.isFrozen, "重启时仍不正常应恢复为冻结只读，不是永久断开")
        XCTAssertFalse(restored.isDetached)
        XCTAssertEqual(restored.currentText, "重启前冻结的字")
        XCTAssertTrue(win2.tabs.contains { win2.existingSession(for: $0) === restored })

        // 同一账号恢复正常并点「重新载入」
        containerBox.value = env.containerA
        sync2.refreshContainer()
        try await waitUntil { shared2.isICloudRecoveredAwaitingReload }
        XCTAssertEqual(shared2.iCloudRecoveryKind, .sameAccount)

        await shared2.reloadFrozenICloudSessions()
        XCTAssertFalse(shared2.isICloudFrozen)
        XCTAssertFalse(restored.isFrozen)
        XCTAssertTrue(restored.canEdit)
        XCTAssertEqual(restored.currentText, "重启前冻结的字")
        let flushed = await restored.flushSaveIfNeeded()
        XCTAssertTrue(flushed)
        XCTAssertEqual(try String(contentsOf: env.docsA.appending(path: "甲.md"), encoding: .utf8), "重启前冻结的字\n")
    }

    // 失败情况 7：占位符未下载与下载失败不算 iCloud 不正常，绝不触发整块冻结
    func testNonFreezingDownloadFailureAndPlaceholderDoNotFreezeICloud() async throws {
        let env = try makeEnv(filesA: ["已下载.md": "正常文稿\n"])
        try Data("placeholder".utf8).write(to: env.docsA.appending(path: ".未下载.md.icloud"))
        let tokenA = Data("account-A".utf8)
        let store = WorkspaceStore(
            defaults: env.defaults,
            documentsDirectoryURL: env.localDocs,
            initialICloudState: .loading,
            downloadUbiquitousItem: { _, _ in throw ICloudDownloadError.timedOut("未下载.md") }
        )
        let containerA = env.containerA
        let sync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            identityTokenData: { tokenA },
            containerResolver: { _ in containerA }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: sync, backupDirectory: env.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud:已下载.md") && store.isFile("iCloud:未下载.md") }

        let ready = try await open("iCloud:已下载.md", in: win)
        win.openFile("iCloud:未下载.md", inNewTab: true)
        let failed = try XCTUnwrap(win.documentSession(for: "iCloud:未下载.md"))
        try await waitUntil { failed.loadError != nil }

        XCTAssertFalse(shared.isICloudFrozen, "单篇占位符下载失败绝不触发整块冻结")
        XCTAssertTrue(ready.canEdit)
        ready.applyExternalBatchReplacement("照常编辑")
        let saved = await ready.flushSaveIfNeeded()
        XCTAssertTrue(saved)
        XCTAssertEqual(try String(contentsOf: env.docsA.appending(path: "已下载.md"), encoding: .utf8), "照常编辑\n")
    }

    // 失败情况 8：手动关闭「使用iCloud云盘」走关闭流程不经过冻结；干净直接关，有未存改动拦下
    func testManualDisableICloudDriveBypassesFreezeAndBlocksWhenDirty() async throws {
        let env = try makeEnv(filesA: ["甲.md": "原文\n"])
        let tokenA = Data("account-A".utf8)
        let store = WorkspaceStore(
            defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading,
            evictICloudDirectory: { _ in }
        )
        let containerA = env.containerA
        let sync = ICloudSyncService(
            startsMetadataQuery: false, defaults: env.defaults,
            identityTokenData: { tokenA }, containerResolver: { _ in containerA }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: sync, backupDirectory: env.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud:甲.md") }

        let doc = try await open("iCloud:甲.md", in: win)
        doc.hasExternalConflict = true
        let blocked = await shared.disableICloudDrive()
        XCTAssertNotNil(blocked)
        XCTAssertFalse(shared.isICloudFrozen, "手动关闭被挡下也不进冻结")

        doc.hasExternalConflict = false
        let error = await shared.disableICloudDrive()
        XCTAssertNil(error)
        XCTAssertEqual(store.iCloudState, .disabledByUser)
        XCTAssertFalse(shared.isICloudFrozen)
    }

    // 失败情况 9：冷启动连接中不算冻结、不弹恢复横幅，接上后自动打开；接不上再进入冻结
    func testColdStartConnectingAutoOpensWithoutRecoveryBanner() async throws {
        let env = try makeEnv(filesA: ["甲.md": "冷启动文稿\n"])
        let tokenA = Data("account-A".utf8)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }

        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
        let containerA = env.containerA
        let sync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            identityTokenData: { tokenA },
            containerResolver: { _ in
                _ = gate.wait(timeout: .now() + 2)
                return containerA
            }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: sync, backupDirectory: env.backups)
        XCTAssertTrue(shared.isICloudColdStartConnecting)
        XCTAssertFalse(shared.isICloudFrozen)
        XCTAssertFalse(shared.isICloudRecoveredAwaitingReload)
        XCTAssertFalse(shared.hasPendingICloudRecoveryBanner)

        gate.signal()
        try await waitUntil { store.isFile("iCloud:甲.md") }
        XCTAssertFalse(shared.isICloudColdStartConnecting)
        XCTAssertFalse(shared.isICloudFrozen)
        XCTAssertFalse(shared.isICloudRecoveredAwaitingReload, "首次冷启动接上不算恢复，不需点重新载入")
        XCTAssertFalse(shared.hasPendingICloudRecoveryBanner)
    }

    // 失败情况 11 & 12：多窗口并发点击「重新载入」共用一次处理；冻结撤下「斟酌笔记」询问、重载后重问
    func testTwoWindowsShareSingleReloadAndDefaultFolderQuestionReasksAfterReload() async throws {
        let env = try makeEnv(filesA: ["甲.md": "甲原\n", "乙.md": "乙原\n"])
        env.defaults.set(false, forKey: ICloudSyncService.userEnabledDefaultsKey)
        let tokenA = Data("account-A".utf8)
        let containerBox = Box<URL?>(env.containerA)

        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .disabledByUser)
        let sync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            identityTokenData: { tokenA },
            containerResolver: { _ in containerBox.value }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: sync, backupDirectory: env.backups)
        let win1 = WindowModel(shared: shared, isPrimaryWindow: false)
        let win2 = WindowModel(shared: shared, isPrimaryWindow: false)

        shared.enableICloudDrive()
        try await waitUntil { store.isFile("iCloud:甲.md") && shared.isAskingAboutICloudDefaultFolder }
        let oldQuestionID = try XCTUnwrap(shared.defaultFolderQuestionID)

        let s1 = try await open("iCloud:甲.md", in: win1)
        let s2 = try await open("iCloud:乙.md", in: win2)
        s1.applyExternalBatchReplacement("窗口一改动")

        // 冻结：撤下「斟酌笔记」询问，作废旧 ID
        containerBox.value = nil
        sync.refreshContainer()
        try await waitUntil { shared.isICloudFrozen && s1.isFrozen && s2.isFrozen }
        XCTAssertFalse(shared.isAskingAboutICloudDefaultFolder)
        XCTAssertNil(shared.answerICloudDefaultFolderQuestion(.createFolder, id: oldQuestionID))

        // 恢复：等待「重新载入」，此时还不重问
        containerBox.value = env.containerA
        sync.refreshContainer()
        try await waitUntil { shared.isICloudRecoveredAwaitingReload }
        XCTAssertFalse(shared.isAskingAboutICloudDefaultFolder)

        // 两个窗口并发点「重新载入」
        async let r1: Void = shared.reloadFrozenICloudSessions()
        async let r2: Void = shared.reloadFrozenICloudSessions()
        _ = await (r1, r2)

        XCTAssertFalse(shared.isICloudFrozen)
        XCTAssertFalse(s1.isFrozen)
        XCTAssertFalse(s2.isFrozen)
        XCTAssertTrue(s1.canEdit && s2.canEdit)
        XCTAssertEqual(s1.currentText, "窗口一改动")
        XCTAssertTrue(shared.isAskingAboutICloudDefaultFolder, "恢复重载后仍需要则重问「斟酌笔记」")
        XCTAssertNotEqual(shared.defaultFolderQuestionID, oldQuestionID)
    }

    // 失败情况 13：恢复时没有已呈现窗口，待显示横幅必须保留到真正呈现的窗口显示过才清掉
    func testRecoveryBannerWaitsForPresentedWindowBeforeClearing() async throws {
        let env = try makeEnv(filesA: ["甲.md": "原文\n"])
        let tokenA = Data("account-A".utf8)
        let containerBox = Box<URL?>(env.containerA)

        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
        let sync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            identityTokenData: { tokenA },
            containerResolver: { _ in containerBox.value }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: sync, backupDirectory: env.backups)
        try await waitUntil { store.isFile("iCloud:甲.md") }

        let unpresented = WindowModel(shared: shared, isPrimaryWindow: false, waitsForPresentation: true)
        XCTAssertFalse(unpresented.acceptsBackups)

        containerBox.value = nil
        sync.refreshContainer()
        try await waitUntil { shared.isICloudFrozen }

        containerBox.value = env.containerA
        sync.refreshContainer()
        try await waitUntil { shared.isICloudRecoveredAwaitingReload }
        XCTAssertTrue(shared.hasPendingICloudRecoveryBanner)

        // 未呈现窗口不能消费待显示横幅
        shared.markICloudRecoveryBannerDisplayed(in: unpresented)
        XCTAssertTrue(shared.hasPendingICloudRecoveryBanner)

        // 真正呈现后展示横幅才清掉待显示标记
        unpresented.presentRecoveredDrafts()
        XCTAssertTrue(unpresented.acceptsBackups)
        shared.markICloudRecoveryBannerDisplayed(in: unpresented)
        XCTAssertFalse(shared.hasPendingICloudRecoveryBanner)
    }

    // 失败情况 15：冻结期间文件树灰显快照、禁止 iCloud 写操作、导入回落本地、本地工作区照常工作
    func testFrozenFileTreeBlocksMutationsAndIncomingImportFallsBackToLocal() async throws {
        let env = try makeEnv(filesA: ["笔记/甲.md": "云端甲\n"])
        let tokenA = Data("account-A".utf8)
        let containerBox = Box<URL?>(env.containerA)

        let store = WorkspaceStore(defaults: env.defaults, documentsDirectoryURL: env.localDocs, initialICloudState: .loading)
        let sync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: env.defaults,
            identityTokenData: { tokenA },
            containerResolver: { _ in containerBox.value }
        )
        let shared = SharedAppStore(store: store, defaults: env.defaults, iCloudSync: sync, backupDirectory: env.backups)
        let win = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { store.isFile("iCloud:笔记/甲.md") }
        shared.defaultCreateLocation = .iCloud

        // 冻结
        containerBox.value = nil
        sync.refreshContainer()
        try await waitUntil { shared.isICloudFrozen }

        // 实时索引不含任何 iCloud 项，但文件树展示快照保留灰显结构
        XCTAssertFalse(store.isFile("iCloud:笔记/甲.md"))
        XCTAssertFalse(store.isFolder("iCloud:笔记"))
        XCTAssertNil(store.url(for: "iCloud:笔记/甲.md"))
        XCTAssertEqual(store.displayedWorkspaces(in: .iCloud).map(\.name), ["iCloud:笔记"])
        XCTAssertEqual(store.displayedChildren(of: "iCloud:笔记"), ["iCloud:笔记/甲.md"])
        XCTAssertTrue(win.isICloudItemDimmed("iCloud:笔记/甲.md"))

        // 不能在冻结态打开新 iCloud 文稿或新建/改名/删除 iCloud 项
        win.openFile("iCloud:笔记/甲.md")
        XCTAssertNil(win.currentDocument)
        XCTAssertEqual(win.toastMessage, "iCloud不可用，无法打开“甲.md”。")
        do {
            _ = try await store.createDocument(at: .iCloudDocumentsRoot, named: "新稿")
            XCTFail("冻结期间不得在 iCloud 新建文稿")
        } catch {}

        // 默认新建位置与单文件导入自动回落到本地工作区
        XCTAssertEqual(win.effectiveDefaultCreateLocation, .local)
        let externalFile = env.root.appending(path: "外部单文件.md")
        try Data("# 外部内容\n".utf8).write(to: externalFile)
        let importedPath = try await store.receiveIncomingFile(url: externalFile, defaultLocation: .iCloud)
        XCTAssertFalse(WorkspacePath.isICloudContainerPath(importedPath), "冻结期间导入必须回落本地")
        XCTAssertTrue(store.isFile(importedPath))

        // 来自自家 iCloud 容器的单文件在冻结期间报错而不静默导入
        let ownCloudFile = env.docsA.appending(path: "笔记/甲.md")
        do {
            _ = try await store.receiveIncomingFile(url: ownCloudFile, defaultLocation: .iCloud)
            XCTFail("冻结期间自家 iCloud 容器文件应被拒绝")
        } catch is ICloudDriveDisabledError {}

        // 本地工作区完全不受冻结影响，照常新建、编辑与保存
        let localDoc = try await store.createDocument(in: WorkspaceStore.defaultWorkspaceName, named: "本地照常")
        let localSession = try await open(localDoc, in: win)
        XCTAssertTrue(localSession.canEdit)
        localSession.applyExternalBatchReplacement("冻结期间本地照常写作")
        let saved = await localSession.flushSaveIfNeeded()
        XCTAssertTrue(saved)
    }
}
