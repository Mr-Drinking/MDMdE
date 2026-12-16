// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// iCloud 中途用不了、换 Apple 账号时，保住云端文稿里没存进去的字（修复重构计划 3E-6 第 1 件）。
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
            // 「外部文稿」可能被改成了只读（另存失败那条），先改回来才删得掉
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: localDocs.appending(path: WorkspaceStore.standaloneFolderName).path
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
        let shared = SharedAppStore(store: store, defaults: defaults, iCloudSync: iCloudSync)
        let window = WindowModel(shared: shared, isPrimaryWindow: false)
        try await waitUntil { files.keys.allSatisfy { store.isFile("iCloud:\($0)") } }
        return Device(containerURL: containerURL, containerBox: box, store: store, iCloudSync: iCloudSync, shared: shared, window: window)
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

    /// 「外部文稿」里另存的「原名 (未保存的改动 时间)」。
    private func unsavedCopies(of stem: String, in store: WorkspaceStore) -> [URL] {
        let folder = store.externalDocumentsFolderURL
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.lastPathComponent.hasPrefix("\(stem) (未保存的改动 ") }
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
    /// 关标签页时弹补救框（原因是 iCloud 用不了），存一份以后「外部文稿」里有这段文字；没有改动的照旧换成起始页。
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

        // 存一份到斟酌里：改动进「外部文稿」，标签页关掉，会话拿掉，原件没动
        let request = try XCTUnwrap(win.pendingUnsavedClose)
        win.resolveUnsavedClose(request, keepCopy: true)
        try await waitUntil { !win.tabs.contains { $0.id == dirtyTab } }
        XCTAssertTrue(dirty.isClosed)
        let copy = try XCTUnwrap(unsavedCopies(of: "甲", in: store).first)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "iCloud断开前没存的字。\n")
        XCTAssertEqual(try String(contentsOf: dirtyURL, encoding: .utf8), "甲的原文\n")
        try await waitUntil { shared.sessions.rawSession(for: dirtyPath) == nil }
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
        let name = await dirty.saveCopyOfCurrentText(into: store.externalDocumentsFolderURL)
        let copyName = try XCTUnwrap(name)
        let copied = try String(contentsOf: store.externalDocumentsFolderURL.appending(path: copyName), encoding: .utf8)
        XCTAssertEqual(copied, "容器没了之前没存的字。\n")
    }

    /// iCloud 用不了时锁住的文稿挡住文件操作（修复重构计划 3E-6 第 2 件）：iCloud 恢复以后它照旧锁着，删它所在的文件夹、
    /// 关 iCloud 云盘都被挡下，原因是 iCloud 用不了，带着这一篇的路径；提示框的说明里有它的名字和 iCloud。
    /// 在设置页里关 iCloud 云盘被挡下时，「打开这篇文稿」先收起设置，再切到开着它的标签页。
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
        win.confirmDelete(PendingDeleteRequest(paths: ["iCloud:笔记"], isPermanentFallback: false))
        try await waitUntil { win.pendingErrorAlert?.title == "删除失败" }
        let alert = try XCTUnwrap(win.pendingErrorAlert)
        XCTAssertEqual(alert.blockingDocument, path)
        XCTAssertTrue(alert.message.contains("“甲.md”"), alert.message)
        XCTAssertTrue(alert.message.contains("iCloud用不了"), alert.message)
        XCTAssertTrue(store.isFile(path), "被挡下时还没动文件")
        win.pendingErrorAlert = nil

        // 在设置页里关 iCloud 云盘：同样挡下，带着这一篇和原因
        win.activeSheet = .settings
        let error = await shared.disableICloudDrive()
        let blocked = try XCTUnwrap(error as? FileOperationBlocked)
        XCTAssertEqual(blocked.blockedBy?.path, path)
        XCTAssertEqual(blocked.blockedBy?.reason, .iCloudUnavailable)
        XCTAssertTrue(store.isICloudContainerAvailable)
        // 设置页提示框上的「打开这篇文稿」：先收起设置，再切到开着它的标签页
        win.openBlockingDocument(path)
        XCTAssertNil(win.activeSheet, "设置页先收起")
        XCTAssertEqual(win.selectedID, dirtyTab)
        XCTAssertTrue(win.documentSession(for: path) === dirty)
        XCTAssertEqual(dirty.currentText, "iCloud断开前没存的字。")
        XCTAssertFalse(dirty.isClosed)
    }

    // MARK: - 换 Apple 账号

    /// 换账号：旧账号的会话一个不留。有改动的另存一份到本机「外部文稿」再放弃，原路径上的文件不动，提示一次；
    /// 没有改动的照旧关掉，不另存。
    func testAccountChangeSavesUnsavedCloudDocumentsAsCopiesWithoutWritingBack() async throws {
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
            shared.sessions.rawSession(for: dirtyPath) == nil && shared.sessions.rawSession(for: cleanPath) == nil
        }

        XCTAssertTrue(dirty.isClosed)
        XCTAssertTrue(clean.isClosed)
        // 另存之前先和原件断开：另存要等写盘，这期间排着的自动保存不能往原路径上写
        XCTAssertEqual(dirty.detachment, .iCloudUnavailable)
        XCTAssertNil(clean.detachment)
        XCTAssertFalse(win.tabs.contains { $0.documentPath.map(WorkspacePath.isICloudContainerPath) == true })
        let copies = unsavedCopies(of: "甲", in: store)
        XCTAssertEqual(copies.count, 1, "有改动的另存一份到「外部文稿」")
        if let copy = copies.first {
            XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "换账号前没存的字。\n")
        }
        XCTAssertEqual(try String(contentsOf: dirtyURL, encoding: .utf8), "甲的原文\n", "不按原路径写盘")
        XCTAssertTrue(unsavedCopies(of: "乙", in: store).isEmpty, "没有改动的不另存")

        // 提示一次，写明哪几篇另存了
        try await waitUntil { win.pendingErrorAlert != nil }
        let notice = try XCTUnwrap(win.pendingErrorAlert)
        XCTAssertTrue(notice.message.contains("“甲.md”"), notice.message)
        XCTAssertFalse(notice.message.contains("乙.md"), notice.message)
        XCTAssertTrue(notice.message.contains("外部文稿"), notice.message)
        // 另存的那一份在文件列表里看得到
        let copyName = try XCTUnwrap(copies.first?.lastPathComponent)
        try await waitUntil { store.isFile("\(WorkspaceStore.standaloneWorkspaceName)/\(copyName)") }
    }

    /// 换账号时另存失败（「外部文稿」写不进去）：会话照样不留，原路径上的文件仍然不动，提示里写明是哪一篇没能另存。
    func testAccountChangeNamesDocumentsWhoseCopyFailed() async throws {
        let device = try await makeDevice(files: ["笔记/甲.md": "甲的原文\n"])
        let (store, shared, win) = (device.store, device.shared, device.window)
        let dirtyPath = "iCloud:笔记/甲.md"
        let dirtyURL = try XCTUnwrap(store.url(for: dirtyPath))
        let dirty = try await open([dirtyPath], in: win)[0]
        dirty.applyExternalBatchReplacement("没能另存的字。")
        let folder = store.externalDocumentsFolderURL
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)

        switchAppleAccount(on: device)
        try await waitUntil { shared.sessions.rawSession(for: dirtyPath) == nil }

        XCTAssertTrue(dirty.isClosed)
        XCTAssertTrue(unsavedCopies(of: "甲", in: store).isEmpty)
        XCTAssertEqual(try String(contentsOf: dirtyURL, encoding: .utf8), "甲的原文\n", "另存失败也不按原路径写盘")
        try await waitUntil { win.pendingErrorAlert != nil }
        let notice = try XCTUnwrap(win.pendingErrorAlert)
        XCTAssertTrue(notice.message.contains("“甲.md”"), notice.message)
        XCTAssertTrue(notice.message.contains("没能另存"), notice.message)
    }
}
