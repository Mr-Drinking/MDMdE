// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import Observation
import XCTest
@testable import MDMdE

/// iCloud 中途用不了、换 Apple 账号时，保住云端文稿里没存进去的字（修复重构计划 3E-6 第 1 件）。
/// 锁住以后另存了副本、字没再变的，不再挡、不再问，换账号时也不再另存一份（3E-6 补）。
///
/// 测试里没有真的 iCloud：容器是临时目录，「用不了」是让容器解析不出来再重新连接一次，
/// 「换账号」是直接调同步服务交给上层的回调，和 `ICloudSyncService.handleUbiquityIdentityDidChange` 里一样，先回调、再重新连接容器。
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
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        addTeardownBlock {
            // 「斟酌笔记」可能被改成了只读（另存失败那条），先改回来才删得掉
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: localDocs.appending(path: WorkspaceStore.defaultWorkspaceName).path
            )
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        let box = ContainerBox(containerURL)
        let store = WorkspaceStore(
            defaults: defaults,
            documentsDirectoryURL: localDocs,
            initialICloudState: .loading,
            evictICloudDirectory: { _ in }
        )
        let iCloudSync = ICloudSyncService(
            startsMetadataQuery: false,
            defaults: defaults,
            hasIdentityToken: { true },
            containerResolver: { _ in box.value }
        )
        let shared = SharedAppStore(store: store, defaults: defaults, iCloudSync: iCloudSync,
                                    backupDirectory: root.appending(path: "Backups"))
        let window = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { files.keys.allSatisfy { store.isFile("iCloud:\($0)") } }
        return Device(containerURL: containerURL, containerBox: box, store: store, iCloudSync: iCloudSync, shared: shared, window: window)
    }

    private func reopen(_ device: Device, id: SessionID) async throws -> DocumentSession {
        await device.shared.sessions.backups?.drain()
        let next = SharedAppStore(store: device.store, defaults: device.store.defaults, backupDirectory: device.backups)
        let window = WindowModel(shared: next, isPrimaryWindow: true)
        try await waitUntil { next.sessions.session(id: id)?.isLoaded == true }
        let restored = try XCTUnwrap(next.sessions.session(id: id))
        XCTAssertTrue(window.tabs.contains { window.existingSession(for: $0) === restored })
        XCTAssertTrue(restored.isDetached && restored.document.isWriteBlocked)
        XCTAssertTrue(restored.showsRecoveryNotice)
        return restored
    }

    /// 在这个窗口里打开这几篇（第一篇在当前标签页，其余各开一个新标签页），等全部载入完，按顺序返回会话。
    private func open(_ paths: [String], in window: WindowModel) async throws -> [DocumentSession] {
        var opened: [DocumentSession] = []
        for (index, path) in paths.enumerated() {
            window.openFile(path, inNewTab: index > 0)
            opened.append(try XCTUnwrap(window.documentSession(for: path)))
        }
        try await waitUntil { opened.allSatisfy(\.isLoaded) }
        return opened
    }

    private func tabID(showing path: String, in window: WindowModel) throws -> UUID {
        try XCTUnwrap(window.tabs.first { $0.documentPath == path }?.id)
    }

    /// 「斟酌笔记」里另存的「原名 (未保存的更改 时间)」。
    private func unsavedCopies(of stem: String, in store: WorkspaceStore) -> [URL] {
        let folder = store.builtInRootURL
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.lastPathComponent.hasPrefix("\(stem) (未保存的更改 ") }
    }

    func testIdentityChangeLocksCleanAndMovingSessionsBeforeAwaitAndRejectsReopen() async throws {
        let device = try await makeDevice(files: ["甲.md": "旧账号甲。\n", "乙.md": "旧账号乙。\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let (a, b) = ("iCloud:甲.md", "iCloud:乙.md")
        let cloud = try await open([a, b], in: win)
        let (dirty, clean) = (cloud[0], cloud[1])
        let cleanURL = clean.fileURL
        dirty.applyExternalBatchReplacement("要抢救的输入")
        let local = try await store.createDocument(in: WorkspaceStore.defaultWorkspaceName, named: "移进云盘")
        let original = try await open([local], in: win)[0]
        original.applyExternalBatchReplacement("移动中的稿")
        let dest = try XCTUnwrap(store.iCloudDocumentsDirectoryURL).appending(path: "移进云盘.md")
        // 模拟文件已移进旧容器，但处理迁移的主线程任务尚未提交路径。以 fileURL 而非逻辑名判定。
        let originalURL = original.fileURL
        try FileManager.default.moveItem(at: originalURL, to: dest)
        original.document.presentedItemDidMove(to: dest)
        let other = WindowModel(shared: shared, isPrimaryWindow: false)

        device.iCloudSync.onIdentityDidChange?()
        XCTAssertTrue(clean.document.isWriteBlocked, "通知返回前，干净的原件也必须永久锁写")
        XCTAssertTrue(dirty.document.isWriteBlocked)
        XCTAssertTrue(original.document.isWriteBlocked, "仍是本地逻辑名但实际已在旧容器")
        XCTAssertTrue(shared.sessions.isBusy(a))
        other.openFile(a)
        XCTAssertNil(other.documentSession(for: a), "旧索引还在也不能新开文稿")
        clean.applyExternalBatchReplacement("不能写进旧容器")
        device.iCloudSync.refreshContainer()
        try await waitUntil { !shared.sessions.isBusy(a) && store.isFile(a) }
        XCTAssertNil(shared.sessions.session(id: clean.id))
        XCTAssertTrue(shared.sessions.session(id: original.id) === original)
        XCTAssertTrue(original.isDetached && original.hasUnkeptChanges)
        XCTAssertEqual(try String(contentsOf: cleanURL, encoding: .utf8), "旧账号乙。\n")
        XCTAssertTrue(unsavedCopies(of: "甲", in: store).isEmpty)
        XCTAssertTrue(unsavedCopies(of: "移进云盘", in: store).isEmpty)
    }

    func testIdentityChangeEndsItsFenceEvenIfCloudStaysDisabled() async throws {
        let device = try await makeDevice(files: ["甲.md": "旧账号甲。\n"])
        device.iCloudSync.setUserEnabled(false)
        try await waitUntil { device.store.iCloudState == .disabledByUser }
        device.iCloudSync.onIdentityDidChange?()
        XCTAssertTrue(device.shared.sessions.isBusy("iCloud:甲.md"))
        device.iCloudSync.refreshContainer(reportUnchanged: true)
        try await waitUntil { !device.shared.sessions.isBusy("iCloud:甲.md") }
        XCTAssertEqual(device.store.iCloudState, .disabledByUser)
    }

    func testUnscannedCloudPlaceholderAtOldAddressIsNotBorrowedFromMovingSession() async throws {
        let device = try await makeDevice(files: ["甲.md": "旧稿。\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let path = "iCloud:甲.md"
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

    /// 让容器解析不出来，再重新连接一次：iCloud 落定成用不了。
    private func makeICloudUnavailable(on device: Device) {
        device.containerBox.value = nil
        device.iCloudSync.refreshContainer()
    }

    /// 系统报 Apple 账号变了：同步服务先回调上层，再重新连接容器（这里容器还在原来的路径上）。
    private func switchAppleAccount(on device: Device) {
        device.iCloudSync.onIdentityDidChange?()
        device.iCloudSync.refreshContainer()
    }

    /// 往这个窗口的编辑器里加一段字，不经过键盘：直接改文本存储，写作工具、拖放、撤销改的也是这一层（规则 15）。
    /// 和原件断开以后编辑区不能打字，这一层照样改得动。
    private func appendTextWithoutKeyboard(_ text: String, to session: DocumentSession, in win: WindowModel) {
        let editor = session.editorController(for: win.windowID, preferences: EditorPreferences())
        let storage = editor.textView.textStorage
        storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: text)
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

    // MARK: - iCloud 用不了

    /// iCloud 在 App 运行中用不了了：有没存改动的云端文稿锁住，标签页留着、会话没关、不再自动保存，
    /// 关标签页时弹补救框（原因是 iCloud 用不了），存一份以后「斟酌笔记」里有这段文字；没有改动的照旧换成起始页。
    func testUnsavedCloudDocumentIsLockedInsteadOfDroppedWhenICloudBecomesUnavailable() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n", "笔记/乙.md": "乙的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let dirtyPath = "iCloud:笔记/甲.md"
        let cleanPath = "iCloud:笔记/乙.md"
        let dirtyURL = try XCTUnwrap(store.url(for: dirtyPath))
        let sessions = try await open([cleanPath, dirtyPath], in: win)
        let (clean, dirty) = (sessions[0], sessions[1])
        let dirtyTab = try tabID(showing: dirtyPath, in: win)
        let cleanTab = try tabID(showing: cleanPath, in: win)
        dirty.applyExternalBatchReplacement("iCloud断开前没存的字。")

        makeICloudUnavailable(on: device)
        // 没有改动的那一页换成起始页，就是状态落定以后清理过一遍了
        try await waitUntil { win.tabs.first { $0.id == cleanTab }?.currentPage == .startPage }
        XCTAssertEqual(store.iCloudState, .unavailable(.containerUnavailable))

        // 有改动的：标签页还在、会话没关，写盘锁住
        XCTAssertEqual(win.tabs.first { $0.id == dirtyTab }?.documentPath, dirtyPath, "有没存改动的标签页留着")
        XCTAssertTrue(win.documentSession(for: dirtyPath) === dirty, "文件列表里没有它了，标签页照样取得到这个会话")
        XCTAssertFalse(dirty.isClosed)
        XCTAssertEqual(dirty.detachment, .iCloudUnavailable)
        XCTAssertTrue(dirty.document.isWriteBlocked)
        XCTAssertEqual(dirty.currentText, "iCloud断开前没存的字。")
        // 没有改动的：照旧只换成起始页，不锁（会话和原来一样留在非活跃的缓存里，等修剪时再关）
        XCTAssertNil(clean.detachment)
        XCTAssertFalse(win.tabs.contains { $0.documentPath == cleanPath })

        // 不再自动保存：等过自动保存的那 2 秒，原件还是原来的；直接存也存不进
        try await Task.sleep(for: .milliseconds(2500))
        XCTAssertEqual(try String(contentsOf: dirtyURL, encoding: .utf8), "甲的原文\n")
        let flushed = await dirty.flushSaveIfNeeded()
        XCTAssertFalse(flushed)
        XCTAssertNil(win.pendingErrorAlert, "锁住以后不往原件存，不报保存失败")

        // 关标签页：弹补救框，原因是 iCloud 用不了
        win.closeTab(dirtyTab)
        try await waitUntil { win.pendingUnsavedClose != nil }
        XCTAssertEqual(win.pendingUnsavedClose?.path, dirtyPath)
        XCTAssertEqual(win.pendingUnsavedClose?.reason, .iCloudUnavailable)
        XCTAssertTrue(win.tabs.contains { $0.id == dirtyTab })
        XCTAssertFalse(dirty.isClosed)

        // 另存副本（补救框上四种原因都叫「另存副本」）：改动进「斟酌笔记」，标签页关掉，会话拿掉，原件没动
        let request = try XCTUnwrap(win.pendingUnsavedClose)
        win.resolveUnsavedClose(request, keepCopy: true)
        try await waitUntil { !win.tabs.contains { $0.id == dirtyTab } }
        XCTAssertTrue(dirty.isClosed)
        let copy = try XCTUnwrap(unsavedCopies(of: "甲", in: store).first)
        XCTAssertEqual(win.toastMessage, "已将“\(copy.lastPathComponent)”保存到“斟酌笔记”。")
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "iCloud断开前没存的字。\n")
        XCTAssertEqual(try String(contentsOf: dirtyURL, encoding: .utf8), "甲的原文\n")
        try await waitUntil { shared.sessions.session(id: dirty.id) == nil }
    }

    /// 容器连同本机的副本一起没了，往原件存不进去：原来这一篇被换成起始页，存不进去的会话留在池里、没有标签页指着，
    /// 用户看不到也取不回，还报一次保存失败。现在锁住，标签页留着，横幅上的「另存副本」照样存得下来。
    func testUnsavedCloudDocumentStaysReachableWhenItsContainerIsGone() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n", "笔记/乙.md": "乙的原文\n"])
        let (store, win) = (device.store, device.window)
        let dirtyPath = "iCloud:笔记/甲.md"
        let cleanPath = "iCloud:笔记/乙.md"
        let sessions = try await open([cleanPath, dirtyPath], in: win)
        let dirty = sessions[1]
        let dirtyTab = try tabID(showing: dirtyPath, in: win)
        let cleanTab = try tabID(showing: cleanPath, in: win)
        dirty.applyExternalBatchReplacement("容器没了之前没存的字。")

        // 本机的副本跟着没了（没经过文件协调，文稿收不到删除的通知），之后往原路径存不进去
        try FileManager.default.removeItem(at: device.containerURL)
        makeICloudUnavailable(on: device)
        try await waitUntil { win.tabs.first { $0.id == cleanTab }?.currentPage == .startPage }

        XCTAssertEqual(win.tabs.first { $0.id == dirtyTab }?.documentPath, dirtyPath, "有没存改动的标签页留着")
        XCTAssertTrue(win.documentSession(for: dirtyPath) === dirty)
        XCTAssertFalse(dirty.isClosed)
        XCTAssertEqual(dirty.detachment, .iCloudUnavailable)
        XCTAssertNil(win.pendingErrorAlert, "锁住以后不往原件存，不报保存失败")

        // 横幅上的「另存副本」（`DocumentTabView`）调的就是这一句
        let name = await dirty.saveCopyOfCurrentText(into: store.builtInRootURL)
        let copyName = try XCTUnwrap(name)
        let copied = try String(contentsOf: store.builtInRootURL.appending(path: copyName), encoding: .utf8)
        XCTAssertEqual(copied, "容器没了之前没存的字。\n")
    }

    /// iCloud 用不了时锁住的文稿挡住文件操作（修复重构计划 3E-6 第 2 件）：iCloud 恢复以后它照旧锁着，删它所在的文件夹、
    /// 关 iCloud 云盘都被挡下，原因是 iCloud 用不了，带着这一篇的路径；提示框的说明里有它的名字和 iCloud。
    /// 在设置页里关 iCloud 云盘被挡下时，「打开文稿」先收起设置，再切到开着它的标签页。
    func testDocumentLockedWhileICloudWasUnavailableBlocksFileOperationsWithThatReason() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let path = "iCloud:笔记/甲.md"
        let dirty = try await open([path], in: win)[0]
        let dirtyTab = try tabID(showing: path, in: win)
        dirty.applyExternalBatchReplacement("iCloud断开前没存的字。")

        makeICloudUnavailable(on: device)
        try await waitUntil { dirty.detachment == .iCloudUnavailable && !store.isFile(path) }
        // iCloud 恢复：文件列表里又有它了，这一篇照旧锁着（一旦断开就不再接上）
        device.containerBox.value = device.containerURL
        device.iCloudSync.refreshContainer()
        try await waitUntil { store.isFile(path) }
        XCTAssertEqual(dirty.detachment, .iCloudUnavailable)

        // 删它所在的文件夹：挡下
        win.newTab(animated: false)
        win.pendingDeleteRequest = win.makeDeleteRequest(["iCloud:笔记"], permanently: false)
        win.confirmDelete(try XCTUnwrap(win.pendingDeleteRequest))
        try await waitUntil { win.pendingErrorAlert?.title == "删除失败" }
        let alert = try XCTUnwrap(win.pendingErrorAlert)
        XCTAssertEqual(alert.blockingDocument, path)
        XCTAssertTrue(alert.message.contains("“甲.md”"), alert.message)
        XCTAssertTrue(alert.message.contains("iCloud不可用"), alert.message)
        XCTAssertTrue(store.isFile(path), "被挡下时还没动文件")
        win.pendingErrorAlert = nil

        // 在设置页里关 iCloud 云盘：同样挡下，带着这一篇和原因
        win.activeSheet = .settings
        let error = await shared.disableICloudDrive()
        let blocked = try XCTUnwrap(error as? FileOperationBlocked)
        XCTAssertEqual(blocked.blockedBy?.path, path)
        XCTAssertEqual(blocked.blockedBy?.reason, .iCloudUnavailable)
        XCTAssertTrue(store.isICloudContainerAvailable)
        // 设置页提示框上的「打开文稿」：先收起设置，再切到开着它的标签页
        win.openBlockingDocument(path, sessionID: alert.blockingSessionID)
        XCTAssertNil(win.activeSheet, "设置页先收起")
        XCTAssertEqual(win.selectedID, dirtyTab)
        XCTAssertTrue(win.documentSession(for: path) === dirty)
        XCTAssertEqual(dirty.currentText, "iCloud断开前没存的字。")
        XCTAssertFalse(dirty.isClosed)
    }

    /// iCloud 不可用时锁住的文稿，横幅和补救框的标题跟着 App 此刻的 iCloud 状态（作者 2026-12-17 定）：不可用时带「iCloud不可用，」；
    /// iCloud 恢复以后这一篇照旧锁着、不写回，标题去掉前半句，横幅开着时跟着重画；又不可用了再带上。各种状态取什么字见
    /// `UnsavedChangesWordingTests`。
    func testLockedDocumentTitlesFollowTheCurrentICloudState() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n"])
        let (store, win) = (device.store, device.window)
        let path = "iCloud:笔记/甲.md"
        let locked = try await open([path], in: win)[0]
        let docTab = try tabID(showing: path, in: win)
        locked.applyExternalBatchReplacement("iCloud断开前没存的字。")
        makeICloudUnavailable(on: device)
        try await waitUntil { locked.detachment == .iCloudUnavailable && !store.isFile(path) }
        XCTAssertEqual(win.tabs.first { $0.id == docTab }?.documentPath, path, "这一页留在原页，横幅开着")

        // 照横幅的做法盯着它的标题
        let banner = DetachedBannerWatcher(win, session: locked)
        XCTAssertEqual(banner.titles, ["iCloud不可用，无法保存更改"])

        // iCloud 恢复：这一篇照旧锁着，横幅跟着重画，标题去掉前半句
        device.containerBox.value = device.containerURL
        device.iCloudSync.refreshContainer()
        try await waitUntil { store.isFile(path) }
        XCTAssertTrue(win.iCloudState.isAvailable)
        XCTAssertEqual(locked.detachment, .iCloudUnavailable)
        XCTAssertEqual(banner.titles.last, "无法保存更改", "横幅读到过的标题：\(banner.titles)")
        XCTAssertFalse(banner.titles.contains(nil), "横幅一直开着：\(banner.titles)")

        // 这时关标签页：补救框的标题同样不带
        win.closeTab(docTab)
        try await waitUntil { win.pendingUnsavedClose != nil }
        let request = try XCTUnwrap(win.pendingUnsavedClose)
        XCTAssertEqual(request.reason, .iCloudUnavailable)
        XCTAssertEqual(UnsavedCloseWording(request: request, iCloudState: win.shared.documentTitleCloudState, copyLocation: store.localCopyDestination.name).title, "无法保存“甲.md”")
        // 取消，留在原页
        win.pendingUnsavedClose = nil
        try await waitUntil { !win.isSavingBeforeClose }
        XCTAssertTrue(win.tabs.contains { $0.id == docTab })

        // 又不可用了：标题再带上
        makeICloudUnavailable(on: device)
        try await waitUntil { !store.isFile(path) }
        XCTAssertEqual(win.iCloudState, .unavailable(.containerUnavailable))
        XCTAssertEqual(banner.titles.last, "iCloud不可用，无法保存更改", "横幅读到过的标题：\(banner.titles)")
        XCTAssertEqual(UnsavedCloseWording(request: request, iCloudState: win.shared.documentTitleCloudState, copyLocation: store.localCopyDestination.name).title, "iCloud不可用，无法保存“甲.md”")
    }

    // MARK: - 换 Apple 账号

    /// 换号后只恢复有更改的文稿，原路径上的文件不动。
    func testAccountChangeBacksUpWithoutWritingBack() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n", "笔记/乙.md": "乙的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let dirtyPath = "iCloud:笔记/甲.md"
        let cleanPath = "iCloud:笔记/乙.md"
        let dirtyURL = try XCTUnwrap(store.url(for: dirtyPath))
        let sessions = try await open([cleanPath, dirtyPath], in: win)
        let (clean, dirty) = (sessions[0], sessions[1])
        dirty.applyExternalBatchReplacement("换账号前没存的字。")

        switchAppleAccount(on: device)
        try await waitUntil {
            win.pendingErrorAlert != nil && shared.sessions.session(id: clean.id) == nil
        }

        XCTAssertTrue(shared.sessions.session(id: dirty.id) === dirty)
        XCTAssertFalse(dirty.isClosed)
        XCTAssertTrue(clean.isClosed)
        // 必须在等待备份之前断开全部旧原件。
        XCTAssertEqual(dirty.detachment, .iCloudUnavailable)
        XCTAssertEqual(clean.detachment, .iCloudUnavailable)
        XCTAssertTrue(win.tabs.contains { win.existingSession(for: $0) === dirty })
        XCTAssertFalse(win.tabs.contains { $0.documentPath == cleanPath })
        let copies = unsavedCopies(of: "甲", in: store)
        XCTAssertTrue(copies.isEmpty)
        let reopened = try await reopen(device, id: dirty.id)
        XCTAssertEqual(reopened.currentText, "换账号前没存的字。")
        XCTAssertEqual(try String(contentsOf: dirtyURL, encoding: .utf8), "甲的原文\n", "不按原路径写盘")
        XCTAssertTrue(unsavedCopies(of: "乙", in: store).isEmpty, "没有改动的不另存")

        // 提示一次，只写需要备份的文稿。
        try await waitUntil { win.pendingErrorAlert != nil }
        let notice = try XCTUnwrap(win.pendingErrorAlert)
        XCTAssertTrue(notice.message.contains("“甲.md”"), notice.message)
        XCTAssertFalse(notice.message.contains("乙.md"), notice.message)
        XCTAssertTrue(notice.message.contains("本机"), notice.message)
    }

    func testDetachedCopyReportsLocationAndKeepsOriginalLocked() async throws {
        let device = try await makeDevice(files: ["甲.md": "原文\n"])
        let (store, win) = (device.store, device.window)
        let session = try await open(["iCloud:甲.md"], in: win)[0]
        session.applyExternalBatchReplacement("本地输入。")
        makeICloudUnavailable(on: device)
        try await waitUntil { session.isDetached && !store.isFile("iCloud:甲.md") }
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: store.builtInRootURL.path)
        await win.saveLocalCopy(of: session, beforeLeaving: false)
        XCTAssertEqual(win.pendingErrorAlert?.message, "无法将副本保存到“斟酌笔记”，请检查可用空间后重试。")
        win.pendingErrorAlert = nil
        await win.saveLocalCopy(of: session, beforeLeaving: true)
        XCTAssertEqual(win.pendingErrorAlert?.message, "无法将副本保存到“斟酌笔记”。标签页仍然打开，请检查可用空间后重试。")
        XCTAssertTrue(session.hasUnkeptChanges)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.builtInRootURL.path)
        try fm.removeItem(at: store.builtInRootURL)
        win.pendingErrorAlert = nil
        await win.saveLocalCopy(of: session, beforeLeaving: false)
        let name = try XCTUnwrap(store.rootLooseFiles(in: .workspace).first { $0.hasPrefix("甲 (未保存的更改 ") })
        XCTAssertEqual(win.toastMessage, "已将“\(name)”保存到“本地工作区”。")
        XCTAssertEqual(win.currentDocument, "iCloud:甲.md")
        XCTAssertTrue(session.isDetached)
        XCTAssertFalse(session.hasUnkeptChanges)
        XCTAssertTrue(session.document.isWriteBlocked)
        session.applyExternalBatchReplacement("不能继续写旧稿")
        XCTAssertEqual(session.currentText, "本地输入。")
        XCTAssertTrue(win.existingSession(for: win.currentTab) === session)
        XCTAssertEqual(try String(contentsOf: store.documentsDirectoryURL.appending(path: name), encoding: .utf8), "本地输入。\n")
    }

    func testAccountChangeSkipsLocalRootWithoutDefaultFolderEvenWhenCreatingInCloud() async throws {
        let device = try await makeDevice(files: ["斟酌笔记/甲.md": "原文\n"])
        let (store, win) = (device.store, device.window)
        device.shared.defaultCreateLocation = .iCloud
        try FileManager.default.removeItem(at: store.builtInRootURL)
        let dirty = try await open(["iCloud:斟酌笔记/甲.md"], in: win)[0]
        dirty.applyExternalBatchReplacement("只在本地。")
        switchAppleAccount(on: device)
        try await waitUntil { win.pendingErrorAlert != nil }
        XCTAssertEqual(win.pendingErrorAlert?.title, "Apple账号已切换")
        let copies = try FileManager.default.contentsOfDirectory(at: store.documentsDirectoryURL, includingPropertiesForKeys: nil)
        XCTAssertFalse(copies.contains { $0.lastPathComponent.hasPrefix("甲 (未保存的更改 ") })
        let restored = try await reopen(device, id: dirty.id)
        XCTAssertEqual(restored.currentText, "只在本地。")
        XCTAssertFalse(store.hasDefaultWorkspace)
        let cloud = device.containerURL.appending(path: "Documents/斟酌笔记")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cloud.path), ["甲.md"])
    }

    /// 手动副本目录只读也能备份。若连私有备份目录也写不进，旧会话仍可达。
    func testAccountChangeNamesDocumentsWhoseCopyFailed() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let dirtyPath = "iCloud:笔记/甲.md"
        let dirtyURL = try XCTUnwrap(store.url(for: dirtyPath))
        let dirty = try await open([dirtyPath], in: win)[0]
        dirty.applyExternalBatchReplacement("没能另存的字。")
        let folder = store.builtInRootURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)

        switchAppleAccount(on: device)
        try await waitUntil { win.pendingErrorAlert != nil }

        XCTAssertTrue(shared.sessions.session(id: dirty.id) === dirty)
        XCTAssertFalse(dirty.isClosed)
        XCTAssertTrue(unsavedCopies(of: "甲", in: store).isEmpty)
        XCTAssertEqual(try String(contentsOf: dirtyURL, encoding: .utf8), "甲的原文\n", "另存失败也不按原路径写盘")
        try await waitUntil { win.pendingErrorAlert != nil }
        let notice = try XCTUnwrap(win.pendingErrorAlert)
        XCTAssertEqual(notice.title, "Apple账号已切换")
        XCTAssertTrue(notice.message.contains("“甲.md”"), notice.message)
        let restored = try await reopen(device, id: dirty.id)
        XCTAssertEqual(restored.currentText, "没能另存的字。")
    }

    func testAccountChangeKeepsLiveDraftIfBackupFails() async throws {
        let d = try await makeDevice(files: ["甲.md": "旧稿"])
        let draft = try await open(["iCloud:甲.md"], in: d.window)[0]
        try Data([0]).write(to: d.backups)
        draft.applyExternalBatchReplacement("换号时磁盘满")
        switchAppleAccount(on: d)
        try await waitUntil { d.window.pendingErrorAlert != nil }
        XCTAssertEqual(d.window.pendingErrorAlert?.title, "部分更改无法备份")
        XCTAssertTrue(d.window.existingSession(for: d.window.currentTab) === draft)
        XCTAssertTrue(draft.isDetached && draft.hasUnkeptChanges)
        XCTAssertEqual(try String(contentsOf: draft.fileURL, encoding: .utf8), "旧稿")
        try FileManager.default.removeItem(at: d.backups)
        d.shared.sessions.backUpAll()
        let restored = try await reopen(d, id: draft.id)
        XCTAssertEqual(restored.currentText, "换号时磁盘满")
    }

    /// 手动另存后又输入的部分仍要备份，未变的那篇不重复保存。
    func testAccountChangeDoesNotCopyAgainWhatWasAlreadySavedAsACopy() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n", "笔记/乙.md": "乙的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let keptPath = "iCloud:笔记/甲.md"
        let retypedPath = "iCloud:笔记/乙.md"
        let keptURL = try XCTUnwrap(store.url(for: keptPath))
        let retypedURL = try XCTUnwrap(store.url(for: retypedPath))
        let sessions = try await open([keptPath, retypedPath], in: win)
        let (kept, retyped) = (sessions[0], sessions[1])
        kept.applyExternalBatchReplacement("甲没存的字。")
        retyped.applyExternalBatchReplacement("乙没存的字。")
        makeICloudUnavailable(on: device)
        try await waitUntil { kept.detachment == .iCloudUnavailable && retyped.detachment == .iCloudUnavailable }

        // 甲另存过、字没再变；乙另存以后字又变了（不经过键盘）
        let keptCopy = await kept.saveCopyOfCurrentText(into: store.builtInRootURL)
        XCTAssertNotNil(keptCopy)
        let retypedCopy = await retyped.saveCopyOfCurrentText(into: store.builtInRootURL)
        XCTAssertNotNil(retypedCopy)
        appendTextWithoutKeyboard("又改的字。", to: retyped, in: win)

        switchAppleAccount(on: device)
        try await waitUntil {
            shared.sessions.session(id: kept.id) == nil && win.pendingErrorAlert != nil
        }
        XCTAssertTrue(kept.isClosed)
        XCTAssertTrue(shared.sessions.session(id: retyped.id) === retyped)
        XCTAssertFalse(retyped.isClosed)
        XCTAssertEqual(unsavedCopies(of: "甲", in: store).count, 1, "另存过、字没再变的不再另存一份")
        let retypedCopies = unsavedCopies(of: "乙", in: store)
        XCTAssertEqual(retypedCopies.count, 1)
        let contents = Set(retypedCopies.compactMap { try? String(contentsOf: $0, encoding: .utf8) })
        XCTAssertEqual(contents, ["乙没存的字。\n"])
        let restored = try await reopen(device, id: retyped.id)
        XCTAssertEqual(restored.currentText, "乙没存的字。又改的字。")
        XCTAssertEqual(try String(contentsOf: keptURL, encoding: .utf8), "甲的原文\n", "不按原路径写盘")
        XCTAssertEqual(try String(contentsOf: retypedURL, encoding: .utf8), "乙的原文\n", "不按原路径写盘")

        // 提示只写这次备份的那一篇
        try await waitUntil { win.pendingErrorAlert != nil }
        let notice = try XCTUnwrap(win.pendingErrorAlert)
        XCTAssertTrue(notice.message.contains("“乙.md”"), notice.message)
        XCTAssertFalse(notice.message.contains("甲.md"), notice.message)
    }

    /// 副本只对和原件断开了的会话算数（修复重构计划 3E-6 补）。没断开的会话另存过副本（补救框里点「另存副本」时
    /// 另一个窗口恰好也开着它，会话就留着），换号时仍需备份，不按原路径存。
    func testAccountChangeBacksUpAnUndetachedDocumentThatHasACopy() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let path = "iCloud:笔记/甲.md"
        let originalURL = try XCTUnwrap(store.url(for: path))
        let session = try await open([path], in: win)[0]
        // 原件存不进（只读）：改动一直留在编辑器里，补救框问的就是这种
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: originalURL.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: originalURL.path)
        }
        session.applyExternalBatchReplacement("甲存不进的字。")
        let copyName = await session.saveCopyOfCurrentText(into: store.builtInRootURL)
        XCTAssertNotNil(copyName)
        XCTAssertNil(session.detachment)
        XCTAssertTrue(session.needsAttentionBeforeLeaving, "没断开的会话，副本不算数")

        switchAppleAccount(on: device)
        try await waitUntil { shared.sessions.session(id: session.id) == nil }
        XCTAssertTrue(session.isClosed)
        XCTAssertEqual(session.detachment, .iCloudUnavailable, "先断开再备份")
        let copies = unsavedCopies(of: "甲", in: store)
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(
            Set(copies.compactMap { try? String(contentsOf: $0, encoding: .utf8) }),
            ["甲存不进的字。\n"]
        )
        XCTAssertEqual(try String(contentsOf: originalURL, encoding: .utf8), "甲的原文\n", "不按原路径写盘")
        try await waitUntil { win.pendingErrorAlert?.title == "Apple账号已切换" }
        let notice = try XCTUnwrap(win.pendingErrorAlert)
        XCTAssertTrue(notice.message.contains("“甲.md”"), notice.message)
    }

    // MARK: - 另存副本以后（修复重构计划 3E-6 补）

    /// iCloud 用不了时锁住、还有没存的字：横幅上的「另存副本」成功以后，改动算已经留下了（作者 2026-12-16 定）。
    /// iCloud 恢复以后，拷贝、共享前的存盘和删它所在的文件夹都不再被它挡下，删文件夹时这一篇直接放弃。
    /// 另存以后字又变了（不经过键盘）又算没留下：又挡下，原因是 iCloud 用不了，提示让用户到那一页点「另存副本」或「关闭标签页」。
    /// 原件始终没有被写过。
    func testLockedDocumentStopsBlockingFileOperationsOnceSavedAsACopy() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let path = "iCloud:笔记/甲.md"
        let folderPath = "iCloud:笔记"
        let originalURL = try XCTUnwrap(store.url(for: path))
        let copies = store.builtInRootURL
        let locked = try await open([path], in: win)[0]
        let docTab = try tabID(showing: path, in: win)
        locked.applyExternalBatchReplacement("iCloud断开前没存的字。")
        makeICloudUnavailable(on: device)
        try await waitUntil { locked.detachment == .iCloudUnavailable && !store.isFile(path) }

        // 横幅上的「另存副本」（`DocumentTabView`）调的就是这一句
        let firstName = await locked.saveCopyOfCurrentText(into: copies)
        let firstCopy = try XCTUnwrap(firstName)
        XCTAssertEqual(try String(contentsOf: copies.appending(path: firstCopy), encoding: .utf8), "iCloud断开前没存的字。\n")
        XCTAssertFalse(locked.needsAttentionBeforeLeaving, "另存以后改动算已经留下了，离开不再问")

        // iCloud 恢复：它所在的文件夹回到文件列表里，这一篇照旧锁着；拷贝、共享前的存盘不再被它挡下
        device.containerBox.value = device.containerURL
        device.iCloudSync.refreshContainer()
        try await waitUntil { store.isFile(path) }
        XCTAssertEqual(locked.detachment, .iCloudUnavailable)
        do {
            try await shared.sessions.flushSaves(under: folderPath)
        } catch {
            XCTFail("另存以后拷贝、共享前的存盘不再被它挡下：\(error)")
        }

        // 字又变了（不经过键盘）：又算没留下，又挡下
        appendTextWithoutKeyboard("又改的字。", to: locked, in: win)
        XCTAssertEqual(locked.currentText, "iCloud断开前没存的字。又改的字。")
        XCTAssertTrue(locked.needsAttentionBeforeLeaving, "另存以后字又变了，离开又要问")
        do {
            try await shared.sessions.flushSaves(under: folderPath)
            XCTFail("另存以后字又变了，拷贝、共享前的存盘又被它挡下")
        } catch let error as FileOperationBlocked {
            XCTAssertEqual(error.blockedBy?.path, path)
            XCTAssertEqual(error.blockedBy?.reason, .iCloudUnavailable)
        }
        win.newTab(animated: false)
        win.pendingDeleteRequest = win.makeDeleteRequest([folderPath], permanently: true)
        win.confirmDelete(try XCTUnwrap(win.pendingDeleteRequest))
        try await waitUntil { win.pendingErrorAlert?.title == "删除失败" }
        let alert = try XCTUnwrap(win.pendingErrorAlert)
        XCTAssertEqual(alert.blockingDocument, path)
        XCTAssertTrue(alert.message.contains("“甲.md”"), alert.message)
        XCTAssertTrue(alert.message.contains("iCloud不可用"), alert.message)
        XCTAssertTrue(alert.message.contains("“另存副本”"), "提示让用户到那一页点横幅上的按钮：\(alert.message)")
        XCTAssertTrue(alert.message.contains("“关闭标签页”"), alert.message)
        XCTAssertTrue(store.isFolder(folderPath), "被挡下时还没动文件")
        win.pendingErrorAlert = nil
        // 没有排出往原件写的自动保存：等过自动保存的那 2 秒，原件还是原来的
        try await Task.sleep(for: .milliseconds(2500))
        XCTAssertEqual(try String(contentsOf: originalURL, encoding: .utf8), "甲的原文\n")

        // 再另存一次：又不挡了，删它所在的文件夹时这一篇直接放弃，两份副本都在
        let secondName = await locked.saveCopyOfCurrentText(into: copies)
        let secondCopy = try XCTUnwrap(secondName)
        XCTAssertEqual(
            try String(contentsOf: copies.appending(path: secondCopy), encoding: .utf8),
            "iCloud断开前没存的字。又改的字。\n"
        )
        XCTAssertFalse(locked.needsAttentionBeforeLeaving)
        win.pendingDeleteRequest = win.makeDeleteRequest([folderPath], permanently: true)
        win.confirmDelete(try XCTUnwrap(win.pendingDeleteRequest))
        try await waitUntil { !store.isFolder(folderPath) || win.pendingErrorAlert != nil }
        XCTAssertNil(win.pendingErrorAlert?.message, "另存以后删它所在的文件夹不再被它挡下")
        XCTAssertFalse(store.isFolder(folderPath))
        XCTAssertTrue(locked.isClosed, "这一篇直接放弃了")
        XCTAssertNil(shared.sessions.session(id: locked.id))
        XCTAssertNil(win.tabs.first { $0.id == docTab }?.documentPath)
        XCTAssertEqual(unsavedCopies(of: "甲", in: store).count, 2)
    }

    /// iCloud 用不了时锁住的文稿另存副本以后，从标签栏关它（标签页总览也是 `closeTab`）不再弹补救框，直接放弃，
    /// 不进「最近关闭」。另存以后字又变了：关它又问（原因是 iCloud 用不了）；再另存一次又不问了。原件都没有被写过。
    func testLockedDocumentClosesWithoutAskingOnceSavedAsACopy() async throws {
        let device = try await makeDevice(files: [
            "笔记/甲.md": "甲的原文\n", "笔记/乙.md": "乙的原文\n", "笔记/丙.md": "丙的原文\n",
        ])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let cleanPath = "iCloud:笔记/丙.md"
        let keptPath = "iCloud:笔记/甲.md"
        let retypedPath = "iCloud:笔记/乙.md"
        let keptURL = try XCTUnwrap(store.url(for: keptPath))
        let retypedURL = try XCTUnwrap(store.url(for: retypedPath))
        let sessions = try await open([cleanPath, keptPath, retypedPath], in: win)
        let (kept, retyped) = (sessions[1], sessions[2])
        let cleanTab = try tabID(showing: cleanPath, in: win)
        let keptTab = try tabID(showing: keptPath, in: win)
        let retypedTab = try tabID(showing: retypedPath, in: win)
        kept.applyExternalBatchReplacement("甲没存的字。")
        retyped.applyExternalBatchReplacement("乙没存的字。")
        makeICloudUnavailable(on: device)
        // 没有改动的那一页换成起始页，就是状态落定以后清理过一遍了
        try await waitUntil { win.tabs.first { $0.id == cleanTab }?.currentPage == .startPage }
        XCTAssertEqual(kept.detachment, .iCloudUnavailable)
        XCTAssertEqual(retyped.detachment, .iCloudUnavailable)

        // 甲：另存以后从标签栏关它，不问，直接放弃，不进「最近关闭」，关的时候也不再另存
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
        XCTAssertEqual(win.pendingUnsavedClose?.reason, .iCloudUnavailable)
        win.pendingUnsavedClose = nil
        try await waitUntil { !win.isSavingBeforeClose }
        XCTAssertTrue(win.tabs.contains { $0.id == retypedTab })
        XCTAssertFalse(retyped.isClosed)
        let secondCopy = await retyped.saveCopyOfCurrentText(into: store.builtInRootURL)
        XCTAssertNotNil(secondCopy)
        win.closeTab(retypedTab)
        try await waitUntil { !win.tabs.contains { $0.id == retypedTab } || win.pendingUnsavedClose != nil }
        XCTAssertNil(win.pendingUnsavedClose?.path, "再另存一次以后关它不再问")
        try await waitUntil { shared.sessions.session(id: retyped.id) == nil }
        XCTAssertTrue(retyped.isClosed)
        XCTAssertEqual(unsavedCopies(of: "乙", in: store).count, 2)

        // 原件都没有被写过
        XCTAssertEqual(try String(contentsOf: keptURL, encoding: .utf8), "甲的原文\n")
        XCTAssertEqual(try String(contentsOf: retypedURL, encoding: .utf8), "乙的原文\n")
    }
}

/// 照文稿页横幅的做法（`DocumentTabView` 里的 `detachedBanner`）盯着一篇文稿：和原件断开了就有横幅，标题按断开的原因和
/// App 此刻的 iCloud 状态取（`DocumentBannerWording`）。取的时候读到的被观察属性（会话断没断开、iCloud 状态）一变，
/// 等改它的那段代码让出主线程就再取一遍，记下来；横幅就是在这些时候重画的。没有横幅记 nil。
@MainActor
private final class DetachedBannerWatcher {
    private let model: WindowModel
    private let session: DocumentSession
    /// 依次取到的标题，第一个是开始盯着时的。
    private(set) var titles: [String?] = []

    init(_ model: WindowModel, session: DocumentSession) {
        self.model = model
        self.session = session
        record()
        watch()
    }

    private var title: String? {
        session.detachment.map { DocumentBannerWording.detached($0, iCloudState: model.shared.documentTitleCloudState).title }
    }

    private func watch() {
        withObservationTracking {
            _ = title
        } onChange: { [weak self] in
            // 这里是在属性改之前调的，新的值要等这一段同步代码跑完才读得到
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
    func testReviewTwoDirty() async throws {
        let device = try await makeDevice(files: ["甲.md": "甲的原文\n", "乙.md": "乙的原文\n"])
        let drafts = try await open(["iCloud:甲.md", "iCloud:乙.md"], in: device.window)
        let originals = drafts.map(\.fileURL)
        let lock = try await holdCopyDirectory(device.store.localCopyDestination.folder)
        defer { lock.signal() }
        for (draft, name) in zip(drafts, ["甲", "乙"]) {
            draft.applyExternalBatchReplacement(name + "的输入")
        }
        switchAppleAccount(on: device)
        XCTAssertTrue(drafts.allSatisfy { $0.isDetached && $0.document.isWriteBlocked })
        try await Task.sleep(for: .milliseconds(2400))
        XCTAssertTrue(drafts.allSatisfy { device.shared.sessions.session(id: $0.id) === $0 && !$0.isClosed })
        XCTAssertNotNil(device.window.pendingErrorAlert, "不等待副本目录的协调")
        lock.signal()
        try await waitUntil { device.window.pendingErrorAlert != nil }
        for (i, name) in ["甲", "乙"].enumerated() {
            XCTAssertEqual(try String(contentsOf: originals[i], encoding: .utf8), name + "的原文\n")
            XCTAssertTrue(unsavedCopies(of: name, in: device.store).isEmpty)
            let restored = try await reopen(device, id: drafts[i].id)
            XCTAssertEqual(restored.currentText, name + "的输入")
            XCTAssertTrue(device.window.pendingErrorAlert?.message.contains("“\(name).md”") == true)
        }
    }
}

extension ICloudUnsavedChangesTests {
    func testReviewUnregister() async throws {
        let d = try await makeDevice(files: ["甲.md": "原本的字\n"])
        let extra = WindowModel(shared: d.shared, isPrimaryWindow: false)
        let path = "iCloud:甲.md"
        let draft = try await open([path], in: extra)[0]
        let original = draft.fileURL
        draft.applyExternalBatchReplacement("没存的字")
        makeICloudUnavailable(on: d)
        try await waitUntil { draft.isDetached && !d.store.isFile(path) }
        d.shared.unregisterWindow(extra.windowID)
        d.shared.handleMemoryWarning()
        await d.shared.sessions.backups?.drain()
        XCTAssertTrue(d.shared.sessions.session(id: draft.id) === draft)
        XCTAssertTrue(d.window.tabs.contains { d.window.existingSession(for: $0) === draft })
        XCTAssertFalse(draft.isClosed)
        let reopened = try await reopen(d, id: draft.id)
        XCTAssertTrue(unsavedCopies(of: "甲", in: d.store).isEmpty)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "原本的字\n")
        XCTAssertEqual(reopened.currentText, "没存的字")
    }

    func testUnregisterWithoutSpaceLeavesDraftInNextWindow() async throws {
        let d = try await makeDevice(files: ["甲.md": "原文\n"])
        let draft = try await open(["iCloud:甲.md"], in: d.window)[0]
        draft.applyExternalBatchReplacement("写不下的字")
        makeICloudUnavailable(on: d)
        try await waitUntil { draft.isDetached && !d.store.isFile("iCloud:甲.md") }
        await d.shared.sessions.backups?.drain()
        let root = d.backups.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root) }
        d.shared.unregisterWindow(d.window.windowID)
        try await Task.sleep(for: .milliseconds(200))
        let successor = WindowModel(shared: d.shared, isPrimaryWindow: true)
        try await waitUntil { successor.existingSession(for: successor.currentTab) === draft }
        XCTAssertEqual(successor.currentText(of: "iCloud:甲.md"), "写不下的字")
        XCTAssertEqual(successor.pendingErrorAlert?.title, "无法备份更改")
        XCTAssertTrue(draft.hasUnkeptChanges)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root)
        await successor.saveLocalCopy(of: draft, beforeLeaving: false)
        let copy = try XCTUnwrap(unsavedCopies(of: "甲", in: d.store).first)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "写不下的字\n")
    }

    func testUnregisterSkipsStillVisibleAndExplicitlyDiscardedDrafts() async throws {
        let d = try await makeDevice(files: ["甲.md": "甲\n", "乙.md": "乙\n"])
        let extra = WindowModel(shared: d.shared, isPrimaryWindow: false)
        let drafts = try await open(["iCloud:甲.md", "iCloud:乙.md"], in: extra)
        _ = try await open(["iCloud:甲.md"], in: d.window)
        for draft in drafts { draft.applyExternalBatchReplacement("没存的字") }
        makeICloudUnavailable(on: d)
        try await waitUntil { drafts.allSatisfy(\.isDetached) }
        extra.closeDetachedDocumentTab(extra.selectedID, sessionID: drafts[1].id)
        d.shared.unregisterWindow(extra.windowID)
        try await waitUntil { drafts[1].isClosed }
        XCTAssertTrue(d.window.existingSession(for: d.window.currentTab) === drafts[0])
        XCTAssertTrue(drafts[0].hasUnkeptChanges)
        XCTAssertTrue(unsavedCopies(of: "甲", in: d.store).isEmpty)
        XCTAssertTrue(unsavedCopies(of: "乙", in: d.store).isEmpty)
    }
}

extension ICloudUnsavedChangesTests {
    func testLockedTitlesStayUnavailableWhileSameAccountReconnects() async throws {
        let d = try await makeDevice(files: ["甲.md": "原文\n"])
        let draft = try await open(["iCloud:甲.md"], in: d.window)[0]
        draft.applyExternalBatchReplacement("没有写回的字")
        makeICloudUnavailable(on: d)
        try await waitUntil { draft.isDetached && !d.store.isFile("iCloud:甲.md") }
        let banner = DetachedBannerWatcher(d.window, session: draft)
        d.iCloudSync.onStateChanged?(.loading)
        try await waitUntil { d.window.iCloudState.isLoading }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(banner.titles.allSatisfy { $0 == "iCloud不可用，无法保存更改" })
        d.iCloudSync.onStateChanged?(.unavailable(.containerUnavailable))
        try await waitUntil { !d.window.iCloudState.isLoading }
        XCTAssertTrue(banner.titles.allSatisfy { $0 == "iCloud不可用，无法保存更改" })
        XCTAssertTrue(draft.document.isWriteBlocked)
        d.iCloudSync.onIdentityDidChange?()
        XCTAssertEqual(d.shared.documentTitleCloudState, .loading, "换号不能沿用上个账号的标题")
        XCTAssertTrue(draft.document.isWriteBlocked)
    }
}

extension ICloudUnsavedChangesTests {
    func testFailedRecoveryDoesNotReuseAStartPageThatIsClosing() async throws {
        let d = try await makeDevice(files: ["甲.md": "甲\n"])
        let extra = WindowModel(shared: d.shared, isPrimaryWindow: false)
        let draft = try await open(["iCloud:甲.md"], in: extra)[0]
        draft.applyExternalBatchReplacement("窗口断开前")
        makeICloudUnavailable(on: d)
        try await waitUntil { draft.isDetached && !d.store.isFile("iCloud:甲.md") }
        let start = d.window.selectedID
        d.window.beginSettlingTabs([start])
        defer { d.window.endSettlingTabs([start]) }
        await d.shared.sessions.backups?.drain()
        let root = d.backups.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root) }
        d.shared.unregisterWindow(extra.windowID)
        try await waitUntil { d.window.pendingErrorAlert != nil }
        XCTAssertNotEqual(d.window.selectedID, start)
        XCTAssertTrue(d.window.existingSession(for: d.window.currentTab) === draft)
        XCTAssertEqual(draft.currentText, "窗口断开前")
    }
}

extension ICloudUnsavedChangesTests {
    func testColdCloudBackupWaitsForIndexAndMatchesGeneration() async throws {
        for switched in [false, true] {
            let d = try await makeDevice(files: ["甲.md": "原文\n"])
            let session = try await open(["iCloud:甲.md"], in: d.window)[0]
            session.applyExternalBatchReplacement("留给原账号")
            _ = await session.backUpNow()?.value
            await session.discardAndCloseDocument()
            let defaults = d.store.defaults
            let nextStore = WorkspaceStore(defaults: defaults, documentsDirectoryURL: d.store.documentsDirectoryURL,
                                           initialICloudState: .loading)
            let box = d.containerBox
            let cloud = ICloudSyncService(startsMetadataQuery: false, defaults: defaults,
                                          hasIdentityToken: { true }, containerResolver: { _ in box.value })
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
