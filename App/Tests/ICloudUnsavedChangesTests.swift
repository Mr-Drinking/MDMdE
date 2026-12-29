// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import Observation
import XCTest
@testable import MDMdE

/// 模拟的 Apple 账号标识。
private final class TokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Data?
    init(_ value: Data?) { storage = value }
    var value: Data? {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

/// R11「iCloud出问题整块冻结」与未保存改动保护测试（含旧保护映射第 1–5 项）：
///   · iCloud 中途用不了、换 Apple 账号时同步冻结全部 iCloud 会话（锁写、解绑、有改动写本地备份）；
///   · 有改动和无改动的标签页均留在原处只读，恢复后由用户点「重新载入」按 R3 核对，换号后旧账号脏稿成只读页绝不写新账号；
///   · 冻结期间关页、关 iCloud 云盘、另存副本、多窗口注销等旧保护不丢。
@MainActor
final class ICloudUnsavedChangesTests: XCTestCase {

    /// 测试中途换掉容器解析结果用（解析在后台线程上跑）。
    private final class ContainerBox: @unchecked Sendable {
        private let lock = NSLock()
        private var url: URL?
        init(_ url: URL?) { self.url = url }
        var value: URL? {
            get { lock.withLock { url } }
            set { lock.withLock { url = newValue } }
        }
    }

    private struct Device {
        let containerURL: URL
        let containerBox: ContainerBox
        let token: TokenBox
        let store: WorkspaceStore
        let iCloudSync: ICloudSyncService
        let shared: SharedAppStore
        let window: WindowModel
        var backups: URL { containerURL.deletingLastPathComponent().appending(path: "Backups") }
    }

    /// 一台打开了「使用iCloud云盘」的设备，容器里放好 `files`（相对容器 `Documents/` 的路径和内容），等它们进了文件索引再返回。
    private func makeDevice(files: [String: String]) async throws -> Device {
        let suite = "mdmde.icloudunsaved.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let localDocs = root.appending(path: "LocalDocuments", directoryHint: .isDirectory)
        let containerURL = root.appending(path: "Container", directoryHint: .isDirectory)
        let containerDocs = containerURL.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: localDocs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: containerDocs, withIntermediateDirectories: true)
        for (relativePath, text) in files {
            let url = containerDocs.appending(path: relativePath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let defaults = MemoryDefaults()
        defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: localDocs.appending(path: WorkspaceStore.defaultWorkspaceName).path
            )
            try? FileManager.default.removeItem(at: root)
        }

        let box = ContainerBox(containerURL)
        let token = TokenBox(Data("account-A".utf8))
        let store = WorkspaceStore(
            defaults: defaults,
            documentsDirectoryURL: localDocs,
            initialICloudState: .loading,
            evictICloudDirectory: { _ in }
        )
        let iCloudSync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: defaults,
            identityTokenData: { token.value },
            containerResolver: { _ in box.value }
        )
        let shared = SharedAppStore(store: store, defaults: defaults, iCloudSync: iCloudSync,
                                    backupDirectory: root.appending(path: "Backups"))
        let window = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { files.keys.allSatisfy { store.isFile("iCloud://\($0)") } }
        return Device(containerURL: containerURL, containerBox: box, token: token, store: store, iCloudSync: iCloudSync, shared: shared, window: window)
    }

    /// 退出再打开：全是新的，只接着磁盘上的文件、偏好和备份，iCloud 还是退出时的样子。
    private func reopen(_ device: Device, id: SessionID, expectFrozen: Bool = false) async throws -> DocumentSession {
        await device.shared.sessions.backups?.drain()
        let store = WorkspaceStore(
            defaults: device.store.defaults, documentsDirectoryURL: device.store.documentsDirectoryURL, initialICloudState: device.store.iCloudState
        )
        let next = SharedAppStore(store: store, defaults: store.defaults, backupDirectory: device.backups)
        let window = WindowModel(shared: next, isPrimaryWindow: true)
        try await waitUntil { next.sessions.session(id: id)?.isLoaded == true }
        let restored = try XCTUnwrap(next.sessions.session(id: id))
        XCTAssertTrue(window.tabs.contains { window.existingSession(for: $0) === restored })
        if expectFrozen {
            XCTAssertTrue(restored.isFrozen && restored.document.isWriteBlocked)
        } else {
            XCTAssertTrue(restored.isDetached && restored.document.isWriteBlocked)
        }
        XCTAssertTrue(restored.showsRecoveryNotice)
        return restored
    }

    /// 在这个窗口里打开这几篇（第一篇在当前标签页，其余各开一个新标签页），等全部载入完，按顺序返回会话。
    private func open(_ paths: [WorkspacePath], in window: WindowModel) async throws -> [DocumentSession] {
        var opened: [DocumentSession] = []
        for (index, path) in paths.enumerated() {
            window.openFile(path, inNewTab: index > 0)
            opened.append(try XCTUnwrap(window.documentSession(for: path)))
        }
        try await waitUntil { opened.allSatisfy(\.isLoaded) }
        return opened
    }

    private func tabID(showing path: WorkspacePath, in window: WindowModel) throws -> UUID {
        try XCTUnwrap(window.tabs.first { $0.documentPath == path }?.id)
    }

    /// 「斟酌笔记」里另存的「原名 (未保存的更改 时间)」。
    private func unsavedCopies(of stem: String, in store: WorkspaceStore) -> [URL] {
        let folder = store.builtInRootURL
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.lastPathComponent.hasPrefix("\(stem) (未保存的更改 ") }
    }

    // MARK: - 同步冻结与旧保护映射第 1 项

    func testIdentityChangeLocksCleanAndMovingSessionsBeforeAwaitAndRejectsReopen() async throws {
        let device = try await makeDevice(files: ["甲.md": "旧账号甲。\n", "乙.md": "旧账号乙。\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let (a, b): (WorkspacePath, WorkspacePath) = ("iCloud://甲.md", "iCloud://乙.md")
        let cloud = try await open([a, b], in: win)
        let (dirty, clean) = (cloud[0], cloud[1])
        let cleanURL = clean.fileURL
        dirty.applyExternalBatchReplacement("要抢救的输入")
        let local = try await store.createDocument(in: WorkspaceStore.defaultWorkspacePath, named: "移进云盘")
        win.openFile(local, inNewTab: true)
        let original = try XCTUnwrap(win.documentSession(for: local))
        try await waitUntil { original.isLoaded }
        original.applyExternalBatchReplacement("移动中的稿")
        let dest = try XCTUnwrap(store.iCloudDocumentsDirectoryURL).appending(path: "移进云盘.md")
        let originalURL = original.fileURL
        try FileManager.default.moveItem(at: originalURL, to: dest)
        original.document.presentedItemDidMove(to: dest)
        let other = WindowModel(shared: shared, isPrimaryWindow: false)

        switchAppleAccount(on: device)
        XCTAssertTrue(shared.isICloudFrozen, "通知返回前必须同步冻结")
        XCTAssertTrue(clean.isFrozen && clean.document.isWriteBlocked, "通知返回前，干净的原件也必须锁写")
        XCTAssertTrue(dirty.isFrozen && dirty.document.isWriteBlocked)
        XCTAssertTrue(original.document.isWriteBlocked, "仍是本地逻辑名但实际已在旧容器")
        XCTAssertTrue(shared.sessions.isBusy(a))
        other.openFile(a)
        XCTAssertNil(other.documentSession(for: a), "冻结期间不能新开文稿")
        clean.applyExternalBatchReplacement("不能写进旧容器")
        try await waitUntil { shared.isICloudRecoveredAwaitingReload }
        XCTAssertTrue(shared.isICloudFrozen, "恢复后在点「重新载入」前保持冻结")

        await shared.reloadFrozenICloudSessions()
        XCTAssertFalse(shared.isICloudFrozen)
        XCTAssertTrue(dirty.isDetached && dirty.hasUnkeptChanges, "换号后脏稿成只读页")
        XCTAssertFalse(clean.isFrozen, "干净页按新账号重新载入")
        XCTAssertTrue(clean.canEdit)
        XCTAssertTrue(shared.sessions.session(id: original.id) === original)
        XCTAssertTrue(original.isDetached && original.hasUnkeptChanges)
        XCTAssertEqual(try String(contentsOf: cleanURL, encoding: .utf8), "旧账号乙。\n")
        XCTAssertTrue(unsavedCopies(of: "甲", in: store).isEmpty)
        XCTAssertTrue(unsavedCopies(of: "移进云盘", in: store).isEmpty)
    }

    func testIdentityChangeEndsItsFenceEvenIfCloudStaysDisabled() async throws {
        let device = try await makeDevice(files: ["甲.md": "旧账号甲。\n"])
        let error = await device.shared.disableICloudDrive()
        XCTAssertNil(error)
        try await waitUntil { device.store.iCloudState == .disabledByUser }
        switchAppleAccount(on: device)
        XCTAssertFalse(device.shared.isICloudFrozen, "用户主动关云盘期间不进入冻结")
        XCTAssertFalse(device.shared.sessions.isBusy("iCloud://甲.md"))
        try await waitUntil { device.store.iCloudState == .disabledByUser }
        XCTAssertEqual(device.store.iCloudState, .disabledByUser)
    }

    func testUnscannedCloudPlaceholderAtOldAddressIsNotBorrowedFromMovingSession() async throws {
        let device = try await makeDevice(files: ["甲.md": "旧稿。\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let path: WorkspacePath = "iCloud://甲.md"
        let draft = try await open([path], in: win)[0]
        let original = draft.fileURL
        let destination = original.deletingLastPathComponent().appending(path: "移走.md")
        try FileManager.default.moveItem(at: original, to: destination)
        draft.document.presentedItemDidMove(to: destination)
        try await waitUntil { draft.isDetached }
        let placeholder = ICloudPlaceholder.placeholderURL(forRealURL: original)
        try Data().write(to: placeholder)
        XCTAssertNil(shared.sessions.existingSession(for: path), "重扫前磁盘占位符就占着旧地址")
        await store.rescanAllWorkspacesAsync()
        XCTAssertEqual(store.placeholderURL(for: path), placeholder)
        XCTAssertNil(shared.sessions.existingSession(for: path), "已索引后不能把占位符认成已断开的会话")
        XCTAssertTrue(win.documentSession(for: path) === draft, "原页按会话ID不受占位符影响")
    }

    /// 让容器解析不出来，再重新连接一次：iCloud 落定成用不了并冻结。
    private func makeICloudUnavailable(on device: Device) {
        device.containerBox.value = nil
        device.iCloudSync.refreshContainer()
    }

    /// 真的换掉账号标识，再像系统通知到了那样核对一次：同步冻结，随后重新连接容器。
    private func switchAppleAccount(on device: Device) {
        device.token.value = Data("account-\(UUID().uuidString)".utf8)
        device.iCloudSync.recheckIdentity()
    }

    // MARK: - iCloud 不可用整块冻结

    /// R11：iCloud 用不了后，有改动和没改动的 iCloud 标签页都留在原处只读，不再把干净页换成起始页；
    /// 有改动的关页弹补救框（.iCloudFrozen），另存副本后关页；没改动的直接关页。
    func testUnsavedCloudDocumentIsFrozenInsteadOfDroppedWhenICloudBecomesUnavailable() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n", "笔记/乙.md": "乙的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let dirtyPath: WorkspacePath = "iCloud://笔记/甲.md"
        let cleanPath: WorkspacePath = "iCloud://笔记/乙.md"
        let dirtyURL = try XCTUnwrap(store.url(for: dirtyPath))
        let sessions = try await open([cleanPath, dirtyPath], in: win)
        let (clean, dirty) = (sessions[0], sessions[1])
        let dirtyTab = try tabID(showing: dirtyPath, in: win)
        let cleanTab = try tabID(showing: cleanPath, in: win)
        dirty.applyExternalBatchReplacement("iCloud冻结前没存的字。")

        makeICloudUnavailable(on: device)
        try await waitUntil { shared.isICloudFrozen && dirty.isFrozen && clean.isFrozen }
        XCTAssertEqual(store.iCloudState, .unavailable(.containerUnavailable))

        // 有改动和无改动的标签页都留在原处只读（决定二13）
        XCTAssertEqual(win.tabs.first { $0.id == dirtyTab }?.documentPath, dirtyPath)
        XCTAssertEqual(win.tabs.first { $0.id == cleanTab }?.documentPath, cleanPath, "无改动的iCloud页也留在原处只读，不换成起始页")
        XCTAssertTrue(win.documentSession(for: dirtyPath) === dirty)
        XCTAssertTrue(win.documentSession(for: cleanPath) === clean)
        XCTAssertFalse(dirty.isClosed)
        XCTAssertFalse(clean.isClosed)
        XCTAssertTrue(dirty.isFrozen && dirty.document.isWriteBlocked && !dirty.canEdit)
        XCTAssertTrue(clean.isFrozen && clean.document.isWriteBlocked && !clean.canEdit)
        XCTAssertNil(dirty.detachment, "iCloud冻结不算永久断开")
        XCTAssertEqual(dirty.currentText, "iCloud冻结前没存的字。")

        // 不再自动保存，原件不动
        try await Task.sleep(for: .milliseconds(2500))
        XCTAssertEqual(try String(contentsOf: dirtyURL, encoding: .utf8), "甲的原文\n")
        let flushed = await dirty.flushSaveIfNeeded()
        XCTAssertFalse(flushed)
        XCTAssertNil(win.pendingErrorAlert)

        // 没改动的冻结页直接关掉，不弹补救框
        win.closeTab(cleanTab)
        try await waitUntil { !win.tabs.contains { $0.id == cleanTab } }
        XCTAssertNil(win.pendingUnsavedClose)

        // 有改动的冻结页关页弹补救框，原因是 .iCloudFrozen
        win.closeTab(dirtyTab)
        try await waitUntil { win.pendingUnsavedClose != nil }
        XCTAssertEqual(win.pendingUnsavedClose?.path, dirtyPath)
        XCTAssertEqual(win.pendingUnsavedClose?.reason, .iCloudFrozen)
        XCTAssertTrue(win.tabs.contains { $0.id == dirtyTab })
        XCTAssertFalse(dirty.isClosed)

        let request = try XCTUnwrap(win.pendingUnsavedClose)
        win.resolveUnsavedClose(request, keepCopy: true)
        try await waitUntil { !win.tabs.contains { $0.id == dirtyTab } }
        XCTAssertTrue(dirty.isClosed)
        let copy = try XCTUnwrap(unsavedCopies(of: "甲", in: store).first)
        XCTAssertEqual(win.toastMessage, "已将“\(copy.lastPathComponent)”保存到“斟酌笔记”")
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "iCloud冻结前没存的字。\n")
        XCTAssertEqual(try String(contentsOf: dirtyURL, encoding: .utf8), "甲的原文\n")
        try await waitUntil { shared.sessions.session(id: dirty.id) == nil }
    }

    func testUnsavedCloudDocumentStaysReachableWhenItsContainerIsGone() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n", "笔记/乙.md": "乙的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let dirtyPath: WorkspacePath = "iCloud://笔记/甲.md"
        let cleanPath: WorkspacePath = "iCloud://笔记/乙.md"
        let sessions = try await open([cleanPath, dirtyPath], in: win)
        let dirty = sessions[1]
        let dirtyTab = try tabID(showing: dirtyPath, in: win)
        dirty.applyExternalBatchReplacement("容器没了之前没存的字。")

        try FileManager.default.removeItem(at: device.containerURL)
        makeICloudUnavailable(on: device)
        try await waitUntil { shared.isICloudFrozen && dirty.isFrozen }

        XCTAssertEqual(win.tabs.first { $0.id == dirtyTab }?.documentPath, dirtyPath)
        XCTAssertTrue(win.documentSession(for: dirtyPath) === dirty)
        XCTAssertFalse(dirty.isClosed)
        XCTAssertTrue(dirty.isFrozen)
        XCTAssertNil(win.pendingErrorAlert)

        let name = await dirty.saveCopyOfCurrentText(into: store.builtInRootURL)
        let copyName = try XCTUnwrap(name)
        let copied = try String(contentsOf: store.builtInRootURL.appending(path: copyName), encoding: .utf8)
        XCTAssertEqual(copied, "容器没了之前没存的字。\n")
    }

    /// 冻结中的脏稿挡住关闭 iCloud 云盘（.iCloudFrozen），「打开文稿」先收起设置页并切到该标签页。
    func testFrozenDocumentBlocksDisableICloudDriveAndAllowsOpenBlockingDocument() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let path: WorkspacePath = "iCloud://笔记/甲.md"
        let dirty = try await open([path], in: win)[0]
        let dirtyTab = try tabID(showing: path, in: win)
        dirty.applyExternalBatchReplacement("iCloud冻结前没存的字。")

        makeICloudUnavailable(on: device)
        try await waitUntil { dirty.isFrozen && !store.isFile(path) }

        // 恢复但尚未重新载入：仍处于冻结态
        device.containerBox.value = device.containerURL
        device.iCloudSync.refreshContainer()
        try await waitUntil { shared.isICloudRecoveredAwaitingReload }
        XCTAssertTrue(dirty.isFrozen)

        // 在设置页里关 iCloud 云盘：被冻结脏稿挡下
        win.newTab(animated: false)
        win.presentSettings()
        XCTAssertEqual(win.currentPage, .settings(.main))
        let settingsTab = win.selectedID
        let error = await shared.disableICloudDrive()
        let blocked = try XCTUnwrap(error as? FileOperationBlocked)
        XCTAssertEqual(blocked.blockedBy?.path, path)
        XCTAssertEqual(blocked.blockedBy?.reason, .iCloudFrozen)
        XCTAssertTrue(blocked.localizedDescription.contains("“甲.md”"))
        XCTAssertTrue(shared.isICloudDriveEnabled)

        // 「打开文稿」先收起开着的表单，再切到开着它的标签页，设置那一页留着
        win.activeSheet = .stats(path)
        win.ask(.error(PendingErrorAlert(title: "无法关闭iCloud云盘", fileOperationError: blocked)))
        XCTAssertTrue(win.press("打开文稿"))
        XCTAssertNil(win.activeSheet)
        XCTAssertEqual(win.selectedID, dirtyTab)
        XCTAssertEqual(win.tabs.first { $0.id == settingsTab }?.currentPage, .settings(.main))
        XCTAssertTrue(win.documentSession(for: path) === dirty)
        XCTAssertEqual(dirty.currentText, "iCloud冻结前没存的字。")
        XCTAssertFalse(dirty.isClosed)
    }

    /// 冻结横幅与补救框标题随 iCloud 不正常（含连接中）/ 已恢复待重载 联动（决定二12、二13）。
    func testFrozenDocumentTitlesFollowICloudAbnormalAndRecoveredStates() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let path: WorkspacePath = "iCloud://笔记/甲.md"
        let frozen = try await open([path], in: win)[0]
        let docTab = try tabID(showing: path, in: win)
        frozen.applyExternalBatchReplacement("冻结前没存的字。")
        makeICloudUnavailable(on: device)
        try await waitUntil { frozen.isFrozen && !store.isFile(path) }

        let banner = FrozenBannerWatcher(win, session: frozen)
        XCTAssertEqual(banner.titles, ["iCloud不可用，无法保存更改"])

        // 恢复但未重新载入：横幅改为「iCloud已恢复」，补救框标题去掉「iCloud不可用，」
        device.containerBox.value = device.containerURL
        device.iCloudSync.refreshContainer()
        try await waitUntil { shared.isICloudRecoveredAwaitingReload }
        XCTAssertEqual(banner.titles.last, "iCloud已恢复", "横幅读到过的标题：\(banner.titles)")

        win.closeTab(docTab)
        try await waitUntil { win.pendingUnsavedClose != nil }
        let request = try XCTUnwrap(win.pendingUnsavedClose)
        XCTAssertEqual(request.reason, .iCloudFrozen)
        XCTAssertEqual(
            UnsavedCloseWording(
                request: request, iCloudIsAbnormal: shared.isICloudAbnormalIncludingConnecting,
                copyLocation: store.localCopyDestination.name
            ).title,
            "无法保存“甲.md”"
        )
        win.cancelUnsavedClose()
        try await waitUntil { !win.isSavingBeforeClose }

        // 尚未重载前又不可用：标题再带回「iCloud不可用，」
        makeICloudUnavailable(on: device)
        try await waitUntil {
            shared.isICloudAbnormalIncludingConnecting && banner.titles.last == "iCloud不可用，无法保存更改"
        }
        XCTAssertEqual(banner.titles.last, "iCloud不可用，无法保存更改", "横幅读到过的标题：\(banner.titles)")
        XCTAssertEqual(
            UnsavedCloseWording(
                request: request, iCloudIsAbnormal: shared.isICloudAbnormalIncludingConnecting,
                copyLocation: store.localCopyDestination.name
            ).title,
            "iCloud不可用，无法保存“甲.md”"
        )
    }

    // MARK: - 换 Apple 账号

    /// 换号后同步冻结并写备份，绝不写盘；重载后脏稿成只读页、干净页按新账号重开。
    func testAccountChangeFreezesSynchronouslyAndReloadDetachesDirtyWithoutWritingNewAccount() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n", "笔记/乙.md": "乙的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let dirtyPath: WorkspacePath = "iCloud://笔记/甲.md"
        let cleanPath: WorkspacePath = "iCloud://笔记/乙.md"
        let dirtyURL = try XCTUnwrap(store.url(for: dirtyPath))
        let sessions = try await open([cleanPath, dirtyPath], in: win)
        let (clean, dirty) = (sessions[0], sessions[1])
        dirty.applyExternalBatchReplacement("换账号前没存的字。")

        switchAppleAccount(on: device)
        XCTAssertTrue(dirty.isFrozen && clean.isFrozen, "换号通知返回前同步冻结全部云端页")
        try await waitUntil { shared.isICloudRecoveredAwaitingReload }
        XCTAssertEqual(shared.iCloudRecoveryKind, .accountChanged)
        XCTAssertTrue(win.tabs.contains { win.existingSession(for: $0) === dirty })
        XCTAssertTrue(win.tabs.contains { win.existingSession(for: $0) === clean })

        await shared.reloadFrozenICloudSessions()
        XCTAssertFalse(shared.isICloudFrozen)
        XCTAssertTrue(dirty.isDetached && !dirty.isClosed, "换号重载后脏稿成只读页")
        XCTAssertFalse(clean.isFrozen && clean.isClosed)
        XCTAssertTrue(clean.canEdit, "干净页按新账号恢复编辑")
        XCTAssertTrue(unsavedCopies(of: "甲", in: store).isEmpty)
        let reopened = try await reopen(device, id: dirty.id)
        XCTAssertEqual(reopened.currentText, "换账号前没存的字。")
        XCTAssertEqual(try String(contentsOf: dirtyURL, encoding: .utf8), "甲的原文\n", "绝不把旧账号文字写回磁盘")
    }

    func testDetachedCopyReportsLocationAndKeepsOriginalLocked() async throws {
        let device = try await makeDevice(files: ["甲.md": "原文\n"])
        let (store, win) = (device.store, device.window)
        let session = try await open(["iCloud://甲.md"], in: win)[0]
        session.applyExternalBatchReplacement("本地输入。")
        makeICloudUnavailable(on: device)
        try await waitUntil { session.isFrozen && !store.isFile("iCloud://甲.md") }
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: store.builtInRootURL.path)
        await win.saveLocalCopy(of: session, beforeLeaving: false)
        XCTAssertEqual(win.pendingErrorAlert?.message, "无法将副本保存到“斟酌笔记”，请检查磁盘空间或权限后重试。")
        win.pendingErrorAlert = nil
        await win.saveLocalCopy(of: session, beforeLeaving: true)
        XCTAssertEqual(win.pendingErrorAlert?.message, "无法将副本保存到“斟酌笔记”。标签页仍然打开，请检查磁盘空间或权限后重试。")
        XCTAssertTrue(session.hasUnkeptChanges)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.builtInRootURL.path)
        try fm.removeItem(at: store.builtInRootURL)
        win.pendingErrorAlert = nil
        await win.saveLocalCopy(of: session, beforeLeaving: false)
        let name = try XCTUnwrap(store.rootLooseFiles(in: .local).map(\.name).first { $0.hasPrefix("甲 (未保存的更改 ") })
        XCTAssertEqual(win.toastMessage, "已将“\(name)”保存到“本地工作区”")
        XCTAssertEqual(win.currentDocument, "iCloud://甲.md")
        XCTAssertTrue(session.isFrozen)
        XCTAssertFalse(session.hasUnkeptChanges)
        XCTAssertTrue(session.document.isWriteBlocked)
        session.applyExternalBatchReplacement("不能继续写冻结稿")
        XCTAssertEqual(session.currentText, "本地输入。")
        XCTAssertTrue(win.existingSession(for: win.currentTab) === session)
        XCTAssertEqual(try String(contentsOf: store.documentsDirectoryURL.appending(path: name), encoding: .utf8), "本地输入。\n")
    }

    func testAccountChangeKeepsLiveDraftIfBackupFails() async throws {
        let d = try await makeDevice(files: ["甲.md": "旧稿"])
        let draft = try await open(["iCloud://甲.md"], in: d.window)[0]
        try Data([0]).write(to: d.backups)
        draft.applyExternalBatchReplacement("换号时磁盘满")
        switchAppleAccount(on: d)
        try await waitUntil { d.shared.currentNotice != nil }
        XCTAssertEqual(d.shared.currentNotice?.notice.title, "无法备份更改")
        XCTAssertNil(d.window.pendingErrorAlert, "后台出的错不弹框")
        XCTAssertTrue(d.window.existingSession(for: d.window.currentTab) === draft)
        XCTAssertTrue(draft.isFrozen && draft.hasUnkeptChanges)
        XCTAssertEqual(try String(contentsOf: draft.fileURL, encoding: .utf8), "旧稿")
        try FileManager.default.removeItem(at: d.backups)
        d.shared.sessions.backUpAll()
        await d.shared.sessions.backups?.drain()
        XCTAssertNil(d.shared.currentNotice, "备份写进去了，横幅自己收起")
        let restored = try await reopen(d, id: draft.id)
        XCTAssertEqual(restored.currentText, "换号时磁盘满")
    }

    // MARK: - 冻结后另存副本

    /// 冻结后另存副本成功，离开与关闭 iCloud 云盘不再阻拦；另存后字又变（非键盘路径）重新阻拦。
    func testFrozenDocumentClosesWithoutAskingOnceSavedAsACopy() async throws {
        let device = try await makeDevice(files: [
            "笔记/甲.md": "甲的原文\n", "笔记/乙.md": "乙的原文\n", "笔记/丙.md": "丙的原文\n",
        ])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let cleanPath: WorkspacePath = "iCloud://笔记/丙.md"
        let keptPath: WorkspacePath = "iCloud://笔记/甲.md"
        let retypedPath: WorkspacePath = "iCloud://笔记/乙.md"
        let keptURL = try XCTUnwrap(store.url(for: keptPath))
        let retypedURL = try XCTUnwrap(store.url(for: retypedPath))
        let sessions = try await open([cleanPath, keptPath, retypedPath], in: win)
        let (clean, kept, retyped) = (sessions[0], sessions[1], sessions[2])
        let keptTab = try tabID(showing: keptPath, in: win)
        let retypedTab = try tabID(showing: retypedPath, in: win)
        kept.applyExternalBatchReplacement("甲没存的字。")
        retyped.applyExternalBatchReplacement("乙没存的字。")
        makeICloudUnavailable(on: device)
        try await waitUntil { kept.isFrozen && retyped.isFrozen && clean.isFrozen }

        // 甲：另存副本以后从标签栏关它，不问，直接关掉，不进「最近关闭」
        let keptCopy = await kept.saveCopyOfCurrentText(into: store.builtInRootURL)
        XCTAssertNotNil(keptCopy)
        win.closeTab(keptTab)
        try await waitUntil { !win.tabs.contains { $0.id == keptTab } || win.pendingUnsavedClose != nil }
        XCTAssertNil(win.pendingUnsavedClose?.path, "另存以后关它不再问")
        XCTAssertFalse(win.tabs.contains { $0.id == keptTab })
        XCTAssertFalse(win.recentlyClosed.contains { $0.documentPath == keptPath })
        try await waitUntil { shared.sessions.session(id: kept.id) == nil }
        XCTAssertTrue(kept.isClosed)
        XCTAssertEqual(unsavedCopies(of: "甲", in: store).count, 1)

        // 乙：另存以后字又变了（不经过键盘），关它又问；再另存一次，关它不问
        let firstCopy = await retyped.saveCopyOfCurrentText(into: store.builtInRootURL)
        XCTAssertNotNil(firstCopy)
        appendTextWithoutKeyboard("又改的字。", to: retyped, in: win)
        win.closeTab(retypedTab)
        try await waitUntil { win.pendingUnsavedClose != nil }
        XCTAssertEqual(win.pendingUnsavedClose?.path, retypedPath)
        XCTAssertEqual(win.pendingUnsavedClose?.reason, .iCloudFrozen)
        win.cancelUnsavedClose()
        try await waitUntil { !win.isSavingBeforeClose }
        XCTAssertTrue(win.tabs.contains { $0.id == retypedTab })
        XCTAssertFalse(retyped.isClosed)
        let secondCopy = await retyped.saveCopyOfCurrentText(into: store.builtInRootURL)
        XCTAssertNotNil(secondCopy)
        win.closeTab(retypedTab)
        try await waitUntil { !win.tabs.contains { $0.id == retypedTab } || win.pendingUnsavedClose != nil }
        XCTAssertNil(win.pendingUnsavedClose?.path)
        try await waitUntil { shared.sessions.session(id: retyped.id) == nil }
        XCTAssertTrue(retyped.isClosed)
        XCTAssertEqual(unsavedCopies(of: "乙", in: store).count, 2)

        XCTAssertEqual(try String(contentsOf: keptURL, encoding: .utf8), "甲的原文\n")
        XCTAssertEqual(try String(contentsOf: retypedURL, encoding: .utf8), "乙的原文\n")
    }
}

/// 盯着冻结文稿的横幅标题，验证状态改变时横幅自动重画。
@MainActor
private final class FrozenBannerWatcher {
    private let model: WindowModel
    private let session: DocumentSession
    private(set) var titles: [String?] = []

    init(_ model: WindowModel, session: DocumentSession) {
        self.model = model
        self.session = session
        record()
        watch()
    }

    private var title: String? {
        guard session.isFrozen else { return nil }
        return DocumentBannerWording.frozen(
            hasUnsavedChanges: session.hasUnsavedChanges,
            isRecovered: model.shared.isICloudRecoveredAwaitingReload,
            recoveryKind: model.shared.iCloudRecoveryKind,
            showsRecoveryNotice: session.showsRecoveryNotice
        ).title
    }

    private func watch() {
        withObservationTracking {
            _ = title
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.record()
                self.watch()
            }
        }
    }

    private func record() {
        titles.append(title)
    }
}

extension ICloudUnsavedChangesTests {
    /// 旧保护映射第 2 项：两篇脏稿在换号时即使本机副本目录被协调卡住，也必须同步锁写并写私有备份，不丢字不卡死。
    func testReviewTwoDirty() async throws {
        let device = try await makeDevice(files: ["甲.md": "甲的原文\n", "乙.md": "乙的原文\n"])
        let drafts = try await open(["iCloud://甲.md", "iCloud://乙.md"], in: device.window)
        let originals = drafts.map(\.fileURL)
        let lock = try await holdCopyDirectory(device.store.localCopyDestination.folder)
        defer { lock.signal() }
        for (draft, name) in zip(drafts, ["甲", "乙"]) {
            draft.applyExternalBatchReplacement(name + "的输入")
        }
        switchAppleAccount(on: device)
        XCTAssertTrue(drafts.allSatisfy { $0.isFrozen && $0.document.isWriteBlocked })
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(drafts.allSatisfy { device.shared.sessions.session(id: $0.id) === $0 && !$0.isClosed })
        lock.signal()
        await device.shared.sessions.backups?.drain()
        for (i, name) in ["甲", "乙"].enumerated() {
            XCTAssertEqual(try String(contentsOf: originals[i], encoding: .utf8), name + "的原文\n")
            XCTAssertTrue(unsavedCopies(of: name, in: device.store).isEmpty)
            let restored = try await reopen(device, id: drafts[i].id)
            XCTAssertEqual(restored.currentText, name + "的输入")
        }
    }
}

extension ICloudUnsavedChangesTests {
    /// 旧保护映射第 3 项：窗口注销不能丢掉冻结脏稿，交接给同进程存活窗口或下一窗口。
    func testReviewUnregister() async throws {
        let d = try await makeDevice(files: ["甲.md": "原本的字\n"])
        let extra = WindowModel(shared: d.shared, isPrimaryWindow: false)
        let path: WorkspacePath = "iCloud://甲.md"
        let draft = try await open([path], in: extra)[0]
        let original = draft.fileURL
        draft.applyExternalBatchReplacement("没存的字")
        makeICloudUnavailable(on: d)
        try await waitUntil { draft.isFrozen && !d.store.isFile(path) }
        d.window.activeSheet = .stats(path)
        d.shared.unregisterWindow(extra.windowID)
        XCTAssertEqual(d.window.activeSheet, .stats(path), "旧稿交过来，这个窗口里开着的表单不动")
        d.shared.handleMemoryWarning()
        await d.shared.sessions.backups?.drain()
        XCTAssertTrue(d.shared.sessions.session(id: draft.id) === draft)
        XCTAssertTrue(d.window.tabs.contains { d.window.existingSession(for: $0) === draft })
        XCTAssertFalse(draft.isClosed)
        let reopened = try await reopen(d, id: draft.id, expectFrozen: true)
        XCTAssertTrue(unsavedCopies(of: "甲", in: d.store).isEmpty)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "原本的字\n")
        XCTAssertEqual(reopened.currentText, "没存的字")
    }

    func testUnregisterWithoutSpaceLeavesDraftInNextWindow() async throws {
        let d = try await makeDevice(files: ["甲.md": "原文\n"])
        let draft = try await open(["iCloud://甲.md"], in: d.window)[0]
        draft.applyExternalBatchReplacement("写不下的字")
        makeICloudUnavailable(on: d)
        try await waitUntil { draft.isFrozen && !d.store.isFile("iCloud://甲.md") }
        await d.shared.sessions.backups?.drain()
        let root = d.backups.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root) }
        d.shared.unregisterWindow(d.window.windowID)
        try await Task.sleep(for: .milliseconds(200))
        let successor = WindowModel(shared: d.shared, isPrimaryWindow: true)
        try await waitUntil { successor.existingSession(for: successor.currentTab) === draft }
        XCTAssertEqual(successor.openText(of: "iCloud://甲.md"), "写不下的字")
        XCTAssertEqual(d.shared.currentNotice?.notice.title, "无法备份更改", "没有窗口的时候出的错，留给下一个窗口")
        XCTAssertTrue(draft.hasUnkeptChanges)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root)
        await successor.saveLocalCopy(of: draft, beforeLeaving: false)
        let copy = try XCTUnwrap(unsavedCopies(of: "甲", in: d.store).first)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "写不下的字\n")
    }

    func testUnregisterSkipsStillVisibleAndExplicitlyDiscardedDrafts() async throws {
        let d = try await makeDevice(files: ["甲.md": "甲\n", "乙.md": "乙\n"])
        let extra = WindowModel(shared: d.shared, isPrimaryWindow: false)
        let drafts = try await open(["iCloud://甲.md", "iCloud://乙.md"], in: extra)
        _ = try await open(["iCloud://甲.md"], in: d.window)
        for draft in drafts { draft.applyExternalBatchReplacement("没存的字") }
        makeICloudUnavailable(on: d)
        try await waitUntil { drafts.allSatisfy(\.isFrozen) }
        // 明确放弃乙
        await d.shared.sessions.discardAndWait(id: drafts[1].id, revision: drafts[1].mutationRevision)
        d.shared.unregisterWindow(extra.windowID)
        try await waitUntil { drafts[1].isClosed }
        XCTAssertTrue(d.window.existingSession(for: d.window.currentTab) === drafts[0])
        XCTAssertTrue(drafts[0].hasUnkeptChanges)
        XCTAssertTrue(unsavedCopies(of: "甲", in: d.store).isEmpty)
        XCTAssertTrue(unsavedCopies(of: "乙", in: d.store).isEmpty)
    }
}

extension ICloudUnsavedChangesTests {
    /// 冻结期间重连中（.loading）仍算不正常，横幅与补救框标题不在中途来回跳变（决定二12、二13）。
    func testFrozenTitlesStayUnavailableWhileSameAccountReconnects() async throws {
        let d = try await makeDevice(files: ["甲.md": "原文\n"])
        let draft = try await open(["iCloud://甲.md"], in: d.window)[0]
        draft.applyExternalBatchReplacement("没有写回的字")
        makeICloudUnavailable(on: d)
        try await waitUntil { draft.isFrozen && !d.store.isFile("iCloud://甲.md") }
        let banner = FrozenBannerWatcher(d.window, session: draft)
        d.iCloudSync.onStateChanged?(.loading)
        try await waitUntil { d.window.iCloudState.isLoading }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(d.shared.isICloudAbnormalIncludingConnecting)
        XCTAssertTrue(banner.titles.allSatisfy { $0 == "iCloud不可用，无法保存更改" })
        d.iCloudSync.onStateChanged?(.unavailable(.containerUnavailable))
        try await waitUntil { !d.window.iCloudState.isLoading }
        XCTAssertTrue(banner.titles.allSatisfy { $0 == "iCloud不可用，无法保存更改" })
        XCTAssertTrue(draft.document.isWriteBlocked)
        switchAppleAccount(on: d)
        XCTAssertTrue(d.shared.isICloudAbnormalIncludingConnecting)
        XCTAssertTrue(draft.document.isWriteBlocked)
    }
}

extension ICloudUnsavedChangesTests {
    func testFailedRecoveryDoesNotReuseAStartPageThatIsClosing() async throws {
        let d = try await makeDevice(files: ["甲.md": "甲\n"])
        let extra = WindowModel(shared: d.shared, isPrimaryWindow: false)
        let draft = try await open(["iCloud://甲.md"], in: extra)[0]
        draft.applyExternalBatchReplacement("窗口断开前")
        makeICloudUnavailable(on: d)
        try await waitUntil { draft.isFrozen && !d.store.isFile("iCloud://甲.md") }
        let start = d.window.selectedID
        d.window.beginSettlingTabs([start])
        defer { d.window.endSettlingTabs([start]) }
        await d.shared.sessions.backups?.drain()
        let root = d.backups.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root) }
        d.shared.unregisterWindow(extra.windowID)
        try await waitUntil { d.shared.currentNotice != nil }
        XCTAssertNotEqual(d.window.selectedID, start)
        XCTAssertTrue(d.window.existingSession(for: d.window.currentTab) === draft)
        XCTAssertEqual(draft.currentText, "窗口断开前")
    }
}

extension ICloudUnsavedChangesTests {
    func testColdCloudBackupWaitsForIndexAndMatchesGeneration() async throws {
        for switched in [false, true] {
            let d = try await makeDevice(files: ["甲.md": "原文\n"])
            let session = try await open(["iCloud://甲.md"], in: d.window)[0]
            session.applyExternalBatchReplacement("留给原账号")
            _ = await session.backUpNow()?.value
            await session.discardAndCloseDocument()
            let defaults = d.store.defaults
            let nextStore = WorkspaceStore(defaults: defaults, documentsDirectoryURL: d.store.documentsDirectoryURL,
                                           initialICloudState: .loading)
            let box = d.containerBox, token = d.token
            let cloud = ICloudSyncService(startsMetadataQuery: false, defaults: defaults,
                                          identityTokenData: { token.value }, containerResolver: { _ in box.value })
            let next = SharedAppStore(store: nextStore, defaults: defaults, iCloudSync: cloud, backupDirectory: d.backups)
            if switched { next.advanceBackupGeneration() }
            let window = WindowModel(shared: next)
            try await waitUntil { next.sessions.session(id: session.id)?.isLoaded == true }
            let restored = try XCTUnwrap(window.existingSession(for: window.currentTab))
            XCTAssertEqual(restored.currentText, "留给原账号")
            XCTAssertEqual(restored.isDetached, switched)
            let saved = await restored.flushSaveIfNeeded()
            XCTAssertEqual(saved, !switched)
            XCTAssertEqual(try String(contentsOf: session.fileURL, encoding: .utf8), switched ? "原文\n" : "留给原账号\n")
            await restored.discardAndCloseDocument()
        }
    }
}

extension ICloudUnsavedChangesTests {
    // MARK: - 补回旧用例对照（5 个独立场景按 R11 规则核对）

    /// 旧用例 1：本机默认目录已删且默认新建位置为 iCloud 时换号，只写私有备份、不擅自重建本机默认目录或往云端写；用户主动另存才落本机根目录。
    func testAccountChangeSkipsLocalRootWithoutDefaultFolderEvenWhenCreatingInCloud() async throws {
        let device = try await makeDevice(files: ["斟酌笔记/甲.md": "原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        shared.defaultCreateLocation = .iCloud
        try FileManager.default.removeItem(at: store.builtInRootURL)
        // 本机还有别的文稿：全空的话，再打开 App 时会重新建默认文件夹
        try Data("别的\n".utf8).write(to: store.documentsDirectoryURL.appending(path: "别的.md"))
        await store.rescanAllWorkspacesAsync()
        XCTAssertFalse(store.hasDefaultWorkspace)

        let dirty = try await open(["iCloud://斟酌笔记/甲.md"], in: win)[0]
        dirty.applyExternalBatchReplacement("只在本地。")

        switchAppleAccount(on: device)
        XCTAssertTrue(dirty.isFrozen && dirty.document.isWriteBlocked)
        try await waitUntil { shared.isICloudRecoveredAwaitingReload }

        // 换号只写私有备份，既不重建本机默认文件夹也不往本机根目录或云端写副本
        let localItems = try FileManager.default.contentsOfDirectory(at: store.documentsDirectoryURL, includingPropertiesForKeys: nil)
        XCTAssertFalse(localItems.contains { $0.lastPathComponent.hasPrefix("甲 (未保存的更改 ") })
        XCTAssertFalse(store.hasDefaultWorkspace)
        let cloudFolder = device.containerURL.appending(path: "Documents/斟酌笔记")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cloudFolder.path), ["甲.md"])
        XCTAssertEqual(try String(contentsOf: cloudFolder.appending(path: "甲.md"), encoding: .utf8), "原文\n")

        let restored = try await reopen(device, id: dirty.id)
        XCTAssertEqual(restored.currentText, "只在本地。")

        // 用户主动另存才回落到本机根目录，不放云端也不重建已删的默认文件夹
        await win.saveLocalCopy(of: dirty, beforeLeaving: false)
        let copyName = try XCTUnwrap(store.rootLooseFiles(in: .local).map(\.name).first { $0.hasPrefix("甲 (未保存的更改 ") })
        XCTAssertEqual(win.toastMessage, "已将“\(copyName)”保存到“本地工作区”")
        XCTAssertEqual(try String(contentsOf: store.documentsDirectoryURL.appending(path: copyName), encoding: .utf8), "只在本地。\n")
        XCTAssertFalse(store.hasDefaultWorkspace)
    }

    /// 旧用例 2：本机副本目录只读不影响换号私有备份、原件不动且活稿可找回；用户主动另存失败时按现行文案提示。
    func testAccountChangePreservesLiveDraftWhenLocalCopyDirectoryReadOnly() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let dirtyPath: WorkspacePath = "iCloud://笔记/甲.md"
        let dirtyURL = try XCTUnwrap(store.url(for: dirtyPath))
        let dirty = try await open([dirtyPath], in: win)[0]
        dirty.applyExternalBatchReplacement("副本目录只读时的字。")

        let folder = store.builtInRootURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        switchAppleAccount(on: device)
        XCTAssertTrue(dirty.isFrozen && dirty.document.isWriteBlocked)
        try await waitUntil { shared.isICloudRecoveredAwaitingReload }

        XCTAssertTrue(shared.sessions.session(id: dirty.id) === dirty)
        XCTAssertFalse(dirty.isClosed)
        XCTAssertTrue(unsavedCopies(of: "甲", in: store).isEmpty)
        XCTAssertEqual(try String(contentsOf: dirtyURL, encoding: .utf8), "甲的原文\n")

        // 私有备份不受本机副本目录只读影响，重启可完整找回
        let restored = try await reopen(device, id: dirty.id)
        XCTAssertEqual(restored.currentText, "副本目录只读时的字。")

        // 用户主动另存副本时按现行规则提示且保住原稿
        await win.saveLocalCopy(of: dirty, beforeLeaving: false)
        XCTAssertEqual(win.pendingErrorAlert?.message, "无法将副本保存到“斟酌笔记”，请检查磁盘空间或权限后重试。")
        XCTAssertTrue(dirty.hasUnkeptChanges)
        XCTAssertEqual(try String(contentsOf: dirtyURL, encoding: .utf8), "甲的原文\n")
    }

    /// 旧用例 3：两篇冻结稿都已另存，仅乙另存后又输入，随后换号：副本数不变、乙最新字在备份可找回、甲已按版本清理备份不重复恢复。
    func testAccountChangeAfterSaveCopyBacksUpOnlyRetypedDocument() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n", "笔记/乙.md": "乙的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let keptPath: WorkspacePath = "iCloud://笔记/甲.md"
        let retypedPath: WorkspacePath = "iCloud://笔记/乙.md"
        let keptURL = try XCTUnwrap(store.url(for: keptPath))
        let retypedURL = try XCTUnwrap(store.url(for: retypedPath))
        let sessions = try await open([keptPath, retypedPath], in: win)
        let (kept, retyped) = (sessions[0], sessions[1])
        kept.applyExternalBatchReplacement("甲没存的字。")
        retyped.applyExternalBatchReplacement("乙没存的字。")

        makeICloudUnavailable(on: device)
        try await waitUntil { kept.isFrozen && retyped.isFrozen }

        // 甲、乙都先另存副本；甲不动，乙再通过非键盘路径输入新字
        let keptCopy = await kept.saveCopyOfCurrentText(into: store.builtInRootURL)
        let retypedCopy = await retyped.saveCopyOfCurrentText(into: store.builtInRootURL)
        XCTAssertNotNil(keptCopy)
        XCTAssertNotNil(retypedCopy)
        appendTextWithoutKeyboard("又改的字。", to: retyped, in: win)

        // 随后换号
        device.containerBox.value = device.containerURL
        switchAppleAccount(on: device)
        XCTAssertTrue(kept.isFrozen && retyped.isFrozen)
        try await waitUntil { shared.isICloudRecoveredAwaitingReload }
        await shared.sessions.backups?.drain()

        // 两篇均未生成多余副本，原件均不动
        XCTAssertEqual(unsavedCopies(of: "甲", in: store).count, 1)
        let retypedCopies = unsavedCopies(of: "乙", in: store)
        XCTAssertEqual(retypedCopies.count, 1)
        XCTAssertEqual(try String(contentsOf: retypedCopies[0], encoding: .utf8), "乙没存的字。\n")
        XCTAssertEqual(try String(contentsOf: keptURL, encoding: .utf8), "甲的原文\n")
        XCTAssertEqual(try String(contentsOf: retypedURL, encoding: .utf8), "乙的原文\n")

        // 按版本清理：甲已同版另存不再有备份，乙的新版本写入备份且重启恢复最新全文
        let backups = try XCTUnwrap(shared.sessions.backups)
        let listed = await backups.list()
        XCTAssertNil(listed.first(where: { $0.id == kept.id }), "甲已同版另存，换号后不应再留重复备份")
        XCTAssertEqual(listed.first(where: { $0.id == retyped.id })?.text, "乙没存的字。又改的字。")
        let restored = try await reopen(device, id: retyped.id)
        XCTAssertEqual(restored.currentText, "乙没存的字。又改的字。")
    }

    /// 旧用例 4：原件只读、连接中已另存同版，随后换号：连接中副本不算数（仍拦离开且留备份），换号冻结/重载后按 ADR-007 断开只读不写原件，关页免问并清理备份。
    func testAccountChangeBacksUpUndetachedReadOnlyDocumentWithCopy() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let path: WorkspacePath = "iCloud://笔记/甲.md"
        let originalURL = try XCTUnwrap(store.url(for: path))
        let session = try await open([path], in: win)[0]
        let tab = try tabID(showing: path, in: win)

        // 原件只读：连接中另存同版副本，但仍连着原件时副本不算离开依据且保留私有备份
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: originalURL.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: originalURL.path)
        }
        session.applyExternalBatchReplacement("甲存不进的字。")
        _ = await session.backUpNow()?.value
        let copyName = await session.saveCopyOfCurrentText(into: store.builtInRootURL)
        XCTAssertNotNil(copyName)
        XCTAssertFalse(session.isDetached)
        XCTAssertFalse(session.isFrozen)
        XCTAssertTrue(session.needsAttentionBeforeLeaving, "仍连着原件时副本不算数")
        let backupsBeforeSwitch = await shared.sessions.backups?.list() ?? []
        XCTAssertEqual(backupsBeforeSwitch.first(where: { $0.id == session.id })?.text, "甲存不进的字。")

        // 换号冻结：原件不动，不额外写副本，冻结后已有同版副本不再挡离开
        switchAppleAccount(on: device)
        XCTAssertTrue(session.isFrozen && session.document.isWriteBlocked)
        XCTAssertFalse(session.needsAttentionBeforeLeaving, "冻结后同版副本可作为离开依据")
        try await waitUntil { shared.isICloudRecoveredAwaitingReload }

        // 重新载入：因换号且有未保存改动，转为只读断开页，绝不写新账号原件
        await shared.reloadFrozenICloudSessions()
        XCTAssertTrue(session.isDetached)
        XCTAssertEqual(session.currentText, "甲存不进的字。")
        XCTAssertEqual(unsavedCopies(of: "甲", in: store).count, 1)
        XCTAssertEqual(try String(contentsOf: originalURL, encoding: .utf8), "甲的原文\n")

        // 关页直接关闭且按 ADR-007 清理连接期留下的同版备份
        win.closeTab(tab)
        try await waitUntil { !win.tabs.contains { $0.id == tab } && session.isClosed }
        XCTAssertNil(win.pendingUnsavedClose)
        await shared.sessions.backups?.drain()
        let backupsAfterClose = await shared.sessions.backups?.list() ?? []
        XCTAssertNil(backupsAfterClose.first(where: { $0.id == session.id }), "关闭后须清理连接期另存过同版的备份")
    }

    /// 旧用例 5：冻结脏稿另存副本成功后仍留在标签页，冻结期间普通云端文件操作仍不可用，但此时主动关闭「使用iCloud云盘」不再被它挡下。
    func testFrozenDocumentStopsBlockingDisableICloudDriveOnceSavedAsACopy() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let path: WorkspacePath = "iCloud://笔记/甲.md"
        let originalURL = try XCTUnwrap(store.url(for: path))
        let frozen = try await open([path], in: win)[0]
        frozen.applyExternalBatchReplacement("冻结前未保存的字。")

        makeICloudUnavailable(on: device)
        try await waitUntil { frozen.isFrozen && !store.isFile(path) }

        // 另存同版副本但故意保持标签页打开
        let copyName = await frozen.saveCopyOfCurrentText(into: store.builtInRootURL)
        XCTAssertNotNil(copyName)
        XCTAssertFalse(frozen.isClosed)
        XCTAssertTrue(win.tabs.contains { win.existingSession(for: $0) === frozen })
        XCTAssertFalse(frozen.needsAttentionBeforeLeaving)

        // 冻结态普通云端文件操作依然不可用
        do {
            _ = try await store.createDocument(in: WorkspacePath(.iCloud), named: "冻结禁止新建")
            XCTFail("冻结期间普通云端文件操作必须仍不可用")
        } catch {}

        // 另存同版后主动关闭 iCloud 云盘可直接完成，不再被该冻结页拦下
        let disableError = await shared.disableICloudDrive()
        XCTAssertNil(disableError, "已另存同版副本的冻结稿不应再挡住关闭iCloud云盘")
        XCTAssertEqual(store.iCloudState, .disabledByUser)
        XCTAssertFalse(shared.isICloudFrozen)
        XCTAssertTrue(frozen.isClosed)
        XCTAssertNil(shared.sessions.session(id: frozen.id))
        XCTAssertEqual(try String(contentsOf: originalURL, encoding: .utf8), "甲的原文\n")
        XCTAssertEqual(unsavedCopies(of: "甲", in: store).count, 1)
    }
}
