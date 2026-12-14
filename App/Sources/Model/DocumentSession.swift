// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文稿会话与保活池（ADR-007 / ADR-012）：
//   · 每个打开的文件唯一对应一个 DocumentSession，持有单个 UIDocument；
//   · 按 windowID 维护各自独立的保活 EditorViewController（彻底杜绝多窗口互抢子控制器与键盘）；
//   · 仅在保存有变化的 Markdown 时归一化磁盘上的尾空行；
//   · 非 UTF-8 / 有损解码文件默认只读，需用户确认转为 UTF-8 后才允许写盘；
//   · 外部冲突期间锁死写盘并支持 NSFileVersion 版本选择与冲突副本留存。

import Foundation
import MarkdownCore
import Observation
import UIKit
import UniformTypeIdentifiers

struct SavedViewportSnapshot: Codable, Equatable {
    var caretOffset: Int
    var scrollY: Double
}

@Observable
final class DocumentSession {
    private(set) var logicalPath: String
    private(set) var isMarkdown: Bool
    let isStandaloneFile: Bool
    let document: MarkdownDocument

    var fileURL: URL { document.fileURL }

    func updateLogicalPath(_ newPath: String) {
        logicalPath = newPath
        let markdown = WorkspaceStore.isMarkdownFile(newPath)
        isMarkdown = markdown
        document.isMarkdown = markdown
    }

    fileprivate func matchesFile(at url: URL) -> Bool {
        if fileURL == url { return true }
        return WorkspaceStore.sameFile(fileURL, url)
    }

    private(set) var isLoaded = false
    private(set) var isDownloadingFromICloud = false
    private(set) var loadError: String?
    /// 上一次打开失败是否源于 iCloud 按需下载失败（用于文件随后下载到位时自动恢复重开）。
    private(set) var failedDueToICloudDownload = false
    /// 供预览页、大纲、缩略图按需刷新，不把整篇大字符串塞进 SwiftUI 属性。
    private(set) var textRevision: Int = 0
    /// 非 UTF-8 或解码存在替换字节时默认只读，需用户确认「转为 UTF-8 并编辑」。
    var requiresUTF8Conversion = false {
        didSet { updateWriteGateAndEditableState() }
    }
    private(set) var legacyEncodingName: String?
    /// 外部磁盘已修改且本地存在未保存编辑时置为 true，由界面展示冲突横幅并禁止写盘。
    var hasExternalConflict = false {
        didSet { updateWriteGateAndEditableState() }
    }
    /// 系统 UIDocument 处于 revert/close 等临时禁编窗口。
    private var isSystemEditingDisabled = false {
        didSet { updateWriteGateAndEditableState() }
    }
    /// 当前打开的文稿在别处被删除（例如另一台设备删除了云端文稿）。
    private(set) var wasDeletedRemotely = false {
        didSet { updateWriteGateAndEditableState() }
    }
    private(set) var conflictVersions: [NSFileVersion] = []
    /// 当前文稿是否允许预览加载远程媒体（默认禁止）。
    var allowRemoteMedia = false
    var remoteMediaCount = 0
    var lastSaveError: String?

    /// 实时顶部源码行号（@ObservationIgnored 防止每帧滚动触发 SwiftUI 重算 body 导致长文掉帧）。
    @ObservationIgnored var liveTopLine: Double = 0
    /// 单独记录全屏预览滚动到的源码行号，退出预览回到编辑时精准跳回。
    @ObservationIgnored var previewScrolledLine: Double?
    /// 预览态时由 GFMPreviewWebView 注册的纯内容截图钩子（只截 WKWebView，绝不包含顶栏、底栏、总览）。
    @ObservationIgnored var previewSnapshotProvider: ((TabSnapshotQuality) -> TabContentSnapshot?)?
    /// 直接触发预览滚到指定源码行的轻量通道（绕开 SwiftUI 视图树 diff）。
    @ObservationIgnored var previewScrollHandler: ((Double) -> Void)?
    /// 并排时编辑区和预览谁带谁滚（两个方向同一套规则，见 MarkdownCore.ScrollSyncLogic）。
    @ObservationIgnored var scrollSync = ScrollSyncLogic()

    @ObservationIgnored private var editorControllers: [UUID: EditorViewController] = [:]
    @ObservationIgnored private var controllerAccessOrder: [UUID] = []
    @ObservationIgnored private var loadedControllerIDs: Set<UUID> = []
    @ObservationIgnored private var activeText: String = ""
    @ObservationIgnored private var isSyncingPeerController = false
    @ObservationIgnored private var knownDiskModificationDate: Date?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored private var openingTask: Task<Void, Never>?
    @ObservationIgnored private var downloadTask: Task<URL, Error>?
    @ObservationIgnored private var savingTask: Task<Bool, Never>?
    @ObservationIgnored private var closingTask: Task<Bool, Never>?
    @ObservationIgnored private var fileAccess: SecurityScopedFileAccess?
    /// 已经关闭的会话不再写盘，也不再接受编辑（改名、移动、删除前关闭，防止写回旧路径）。
    @ObservationIgnored private(set) var isClosed = false
    @ObservationIgnored private var pendingSnapshot: SavedViewportSnapshot?
    @ObservationIgnored private var defaultPreferences: EditorPreferences
    /// 打开链接：第二个参数是当前文稿最新逻辑路径，第三个参数指定在不在新标签页打开（nil 按设置）
    @ObservationIgnored private var onOpenLink: (String, String, Bool?) -> Void
    @ObservationIgnored private var onShowToast: (String) -> Void
    @ObservationIgnored private var onSaveError: (String) -> Void
    /// 所在根文件夹的附件设置（按当前逻辑路径动态查询）；外部文稿不加附件，给 nil。
    @ObservationIgnored private let assetFolderSetting: (String) -> AssetFolderSetting?
    /// 粘贴或拖入图片的保存格式（全局设置）。
    @ObservationIgnored private let imagePasteFormat: () -> ImagePasteFormat
    /// 往磁盘上加了文件（附件），文件列表要重新扫描。
    @ObservationIgnored private let onFilesChanged: () -> Void
    /// 动态读取当前磁盘上可能存在的 `.文件名.icloud` 占位符 URL（支持外部移动后仍按最新逻辑路径查询）。
    @ObservationIgnored private let currentPlaceholderURL: (String) -> URL?
    /// 工作区索引层面是否判定该文件当前缺少本地内容（含实时 `NSMetadataQuery` 状态）。
    @ObservationIgnored private let isCloudOnlyInStore: (String) -> Bool
    /// 触发并等待 iCloud 按需下载到位（默认接入 `WorkspaceStore.ensureDownloaded` 以与文件树进度同步并去重）。
    @ObservationIgnored private let downloadCloudFile: ((String) async throws -> URL)?
    /// 串行化同一会话内的并发附件落盘（如同时粘贴多张截屏），避免同秒内竞态生成相同文件名或重复建目录。
    @ObservationIgnored private var pendingAttachmentSave: Task<Void, Never>?
    /// 防止连点冲突横幅按钮并发重入冲突解决流程。
    @ObservationIgnored private var isResolvingConflict = false
    /// 文稿在外部（「文件」App 或另一台设备）被移动/改名时回调，供上层同步迁移会话键与标签页路径。
    @ObservationIgnored var onDidMoveExternally: ((_ oldPath: String, _ newURL: URL) -> Void)?

    init(
        logicalPath: String,
        fileURL: URL,
        placeholderURL: URL? = nil,
        placeholderURLProvider: ((String) -> URL?)? = nil,
        isCloudOnlyProvider: ((String) -> Bool)? = nil,
        downloadCloudFile: ((String) async throws -> URL)? = nil,
        isStandaloneFile: Bool,
        preferences: EditorPreferences,
        onOpenLink: @escaping (String, String, Bool?) -> Void,
        onShowToast: @escaping (String) -> Void,
        onSaveError: @escaping (String) -> Void,
        assetFolderSetting: @escaping (String) -> AssetFolderSetting?,
        imagePasteFormat: @escaping () -> ImagePasteFormat = { .original },
        onFilesChanged: @escaping () -> Void,
        onDidMoveExternally: ((_ oldPath: String, _ newURL: URL) -> Void)? = nil
    ) {
        self.logicalPath = logicalPath
        self.isMarkdown = WorkspaceStore.isMarkdownFile(logicalPath)
        self.isStandaloneFile = isStandaloneFile
        self.document = MarkdownDocument(fileURL: fileURL)
        self.currentPlaceholderURL = placeholderURLProvider ?? { _ in placeholderURL }
        self.isCloudOnlyInStore = isCloudOnlyProvider ?? { _ in false }
        self.downloadCloudFile = downloadCloudFile
        self.defaultPreferences = preferences
        self.onOpenLink = onOpenLink
        self.onShowToast = onShowToast
        self.onSaveError = onSaveError
        self.assetFolderSetting = assetFolderSetting
        self.imagePasteFormat = imagePasteFormat
        self.onFilesChanged = onFilesChanged
        self.onDidMoveExternally = onDidMoveExternally
        self.fileAccess = SecurityScopedFileAccess(fileURL)
        self.document.isMarkdown = isMarkdown

        self.document.textProvider = { [weak self] in
            self?.latestTextSnapshot() ?? ""
        }

        self.document.onExternalReload = { [weak self] decoded in
            self?.handleExternalReload(decoded)
        }

        self.document.onSaveRefused = { [weak self] in
            guard let self, !self.document.isWriteBlocked else { return }
            self.reportSaveError()
        }
        self.document.onStateChanged = { [weak self] state in
            guard let self else { return }
            if state.contains(.inConflict) {
                self.refreshConflictState()
            }
            if state.contains(.savingError), !self.document.isWriteBlocked, self.savingTask == nil {
                self.reportSaveError()
            }
        }

        self.document.onPresentedItemDidChange = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.checkExternalModification()
            }
        }

        self.document.onPresentedItemDidMove = { [weak self] newURL in
            guard let self else { return }
            let pathComponents = newURL.pathComponents
            if pathComponents.contains(".Trash") || pathComponents.contains("Recently Deleted") {
                // 「文件」App 删文件经常走移入废纸篓（presentedItemDidMove）而非删除回调，按远端删除锁死写盘
                self.document.markDeletedRemotely()
                self.wasDeletedRemotely = true
                self.autosaveTask?.cancel()
                self.onFilesChanged()
                return
            }
            self.fileAccess = SecurityScopedFileAccess(newURL)
            self.knownDiskModificationDate = self.currentDiskModificationDate()
            if let handler = self.onDidMoveExternally {
                handler(self.logicalPath, newURL)
            } else {
                self.onFilesChanged()
            }
        }

        self.document.onPresentedItemWillBeDeleted = { [weak self] in
            guard let self else { return }
            self.document.markDeletedRemotely()
            self.wasDeletedRemotely = true
            self.autosaveTask?.cancel()
            self.onFilesChanged()
        }

        self.document.onEditingDisabledChanged = { [weak self] disabled in
            self?.isSystemEditingDisabled = disabled
        }

        self.document.onDidSaveToDisk = { [weak self] savedModDate in
            guard let self else { return }
            self.lastSaveError = nil
            // 优先采用写盘队列同步读取到的修改时间，避免主线程异步 stat 吸收并发外部修改的时间戳
            self.knownDiskModificationDate = savedModDate ?? self.currentDiskModificationDate()
        }
    }

    var currentText: String {
        isLoaded ? latestTextSnapshot() : document.text
    }

    private func latestTextSnapshot() -> String {
        if let topID = controllerAccessOrder.last,
           let top = editorControllers[topID],
           loadedControllerIDs.contains(topID),
           top.isViewLoaded
        {
            activeText = top.currentText
        }
        return activeText
    }

    /// 为指定窗口获取或创建独立保活的 EditorViewController（杜绝跨窗口争抢父控制器）。
    func editorController(
        for windowID: UUID,
        preferences: EditorPreferences,
        onScrollChromeUpdate: ((ScrollChromeSample) -> Void)? = nil
    ) -> EditorViewController {
        defaultPreferences = preferences
        touchWindowAccess(windowID)

        if let existing = editorControllers[windowID] {
            existing.updatePreferences(preferences)
            if let onScrollChromeUpdate {
                existing.onScrollChromeUpdate = onScrollChromeUpdate
            }
            if isLoaded && !loadedControllerIDs.contains(windowID) {
                existing.loadDocumentText(
                    activeText,
                    restoreCaret: pendingSnapshot?.caretOffset,
                    restoreScrollY: pendingSnapshot.map { CGFloat($0.scrollY) }
                )
                existing.setEditable(canEdit)
                loadedControllerIDs.insert(windowID)
            }
            return existing
        }

        let controller = EditorViewController(preferences: preferences)
        controller.onUserTextEdit = { [weak self, weak controller] in
            guard let self, let controller else { return }
            // 在编辑区打字：由编辑区带预览滚
            self.scrollSync.userDidInteract(with: .editor)
            self.handleUserTextEdit(from: windowID, controller: controller)
        }
        controller.onUserInteraction = { [weak self] in
            self?.scrollSync.userDidInteract(with: .editor)
        }
        controller.onOpenLink = { [weak self] raw, inNewTab in
            guard let self else { return }
            self.onOpenLink(raw, self.logicalPath, inNewTab)
        }
        controller.onShowToast = { [weak self] msg in
            self?.onShowToast(msg)
        }
        controller.onSaveAttachment = { [weak self] source, suggestedName, kind in
            await self?.saveAttachment(fileAt: source, suggestedName: suggestedName, kind: kind)
        }
        controller.attachmentBlockedMessage = { [weak self] in
            self?.attachmentBlockedMessage
        }
        controller.imagePasteFormat = { [weak self] in
            self?.imagePasteFormat() ?? .original
        }
        controller.onTopLineChanged = { [weak self] line in
            guard let self else { return }
            self.liveTopLine = line
            // 编辑区领头时带预览走；编辑区是被预览带着滚的时候，这里不回传
            if let target = self.scrollSync.topLineDidChange(line, on: .editor) {
                self.previewScrollHandler?(target)
            }
        }
        controller.onScrollChromeUpdate = onScrollChromeUpdate

        editorControllers[windowID] = controller
        if isLoaded {
            controller.loadDocumentText(
                activeText,
                restoreCaret: pendingSnapshot?.caretOffset,
                restoreScrollY: pendingSnapshot.map { CGFloat($0.scrollY) }
            )
            controller.setEditable(canEdit)
            loadedControllerIDs.insert(windowID)
        }
        return controller
    }

    func existingEditorController(for windowID: UUID) -> EditorViewController? {
        editorControllers[windowID]
    }

    // MARK: 并排时的双向滚动（和编辑区那一头对称：开始拖动的一边领头，被带着走的一边不回传）

    /// 用户开始拖动预览：从这时起由预览带编辑区滚。
    func previewUserDidInteract() {
        scrollSync.userDidInteract(with: .preview)
    }

    /// 并排时预览报来它顶端的源码行号：预览领头就让这个窗口的编辑区跟过去。
    func previewTopLineDidChange(_ line: Double, windowID: UUID) {
        guard let target = scrollSync.topLineDidChange(line, on: .preview) else { return }
        liveTopLine = target
        editorControllers[windowID]?.syncScroll(toTopLine: target)
    }

    /// 进入并排时由编辑区领头（人是从编辑区点开预览的）。
    func resetScrollSync() {
        scrollSync = ScrollSyncLogic()
    }

    func updatePreferences(_ preferences: EditorPreferences) {
        defaultPreferences = preferences
        for controller in editorControllers.values {
            controller.updatePreferences(preferences)
        }
    }

    func releaseEditorController(for windowID: UUID) {
        if let controller = editorControllers.removeValue(forKey: windowID) {
            controller.teardown()
        }
        loadedControllerIDs.remove(windowID)
        controllerAccessOrder.removeAll { $0 == windowID }
    }

    func releaseEditorControllers(notIn activeWindowIDs: Set<UUID>) {
        let stale = editorControllers.keys.filter { !activeWindowIDs.contains($0) }
        for id in stale {
            releaseEditorController(for: id)
        }
    }

    func releaseAllEditorControllers() {
        for controller in editorControllers.values {
            controller.teardown()
        }
        editorControllers.removeAll()
        loadedControllerIDs.removeAll()
        controllerAccessOrder.removeAll()
    }

    private func touchWindowAccess(_ windowID: UUID) {
        controllerAccessOrder.removeAll { $0 == windowID }
        controllerAccessOrder.append(windowID)
    }

    private var canEdit: Bool {
        !isClosed && closingTask == nil && !requiresUTF8Conversion && !hasExternalConflict
            && !isSystemEditingDisabled && !wasDeletedRemotely
    }

    private func updateWriteGateAndEditableState() {
        document.isWriteBlocked = isClosed || hasExternalConflict || requiresUTF8Conversion || wasDeletedRemotely
        let resignKeyboard = isClosed || hasExternalConflict || requiresUTF8Conversion || wasDeletedRemotely || closingTask != nil
        for controller in editorControllers.values {
            controller.setEditable(canEdit, resignsFirstResponderIfDisabled: resignKeyboard)
        }
    }

    /// 异步打开 UIDocument 并加载至所有已挂接的编辑器，恢复上次光标与滚动位置。
    @discardableResult
    func startOpening(snapshot: SavedViewportSnapshot?) -> Task<Void, Never> {
        let task = Task { [weak self] in
            await self?.openDocument(snapshot: snapshot)
            return
        }
        openingTask = task
        return task
    }

    /// 打开或下载失败后重新发起按需下载与打开（供文稿页「重试」按钮、再次点击该文稿或云端文件就位后自动恢复）。
    @discardableResult
    func retryOpening() -> Task<Void, Never>? {
        guard !isClosed, closingTask == nil, !isLoaded else { return nil }
        if let openingTask { return openingTask }
        return startOpening(snapshot: pendingSnapshot)
    }

    private func openDocument(snapshot: SavedViewportSnapshot?) async {
        defer { openingTask = nil }
        pendingSnapshot = snapshot
        loadError = nil
        failedDueToICloudDownload = false

        let currentPath = logicalPath
        let placeholder = currentPlaceholderURL(currentPath)
        let diskAvailability = ICloudSyncService.diskAvailability(forLogicalURL: fileURL, placeholderURL: placeholder)
        let needsICloudDownload = placeholder != nil
            || diskAvailability.isMissingLocalContent
            || isCloudOnlyInStore(currentPath)
        if needsICloudDownload {
            isDownloadingFromICloud = true
            let task = Task { [fileURL, placeholder, downloadCloudFile, currentPath] in
                if let downloadCloudFile {
                    return try await downloadCloudFile(currentPath)
                }
                return try await ICloudSyncService.ensureDownloaded(at: fileURL, placeholderURL: placeholder)
            }
            downloadTask = task
            do {
                _ = try await task.value
                downloadTask = nil
                isDownloadingFromICloud = false
                if downloadCloudFile == nil {
                    onFilesChanged()
                }
            } catch {
                downloadTask = nil
                isDownloadingFromICloud = false
                let isCancelled: Bool = {
                    if error is CancellationError { return true }
                    if let dl = error as? ICloudDownloadError, case .cancelled = dl { return true }
                    return false
                }()
                if !(isCancelled && (isClosed || closingTask != nil)) {
                    loadError = error.localizedDescription
                    failedDueToICloudDownload = true
                }
                return
            }
            guard !isClosed, closingTask == nil else { return }
        } else if diskAvailability.canRequestDownload {
            // 若本地是旧版缓存（.downloaded），非阻塞催促系统拉取云端更新
            ICloudSyncService.triggerDownloadIfNeeded(at: fileURL, placeholderURL: nil)
        }

        knownDiskModificationDate = currentDiskModificationDate()

        let success = await document.open()
        if success {
            let loaded = document.text
            activeText = loaded
            legacyEncodingName = document.detectedLegacyEncodingName
            requiresUTF8Conversion = document.isLossyOrLegacy

            for (windowID, controller) in editorControllers {
                controller.loadDocumentText(
                    loaded,
                    restoreCaret: snapshot?.caretOffset,
                    restoreScrollY: snapshot.map { CGFloat($0.scrollY) }
                )
                controller.setEditable(canEdit)
                loadedControllerIDs.insert(windowID)
            }
            isLoaded = true
            loadError = nil
            failedDueToICloudDownload = false
            textRevision += 1
            knownDiskModificationDate = currentDiskModificationDate()
            if document.documentState.contains(.inConflict) || !document.unresolvedConflictVersions().isEmpty {
                refreshConflictState()
            }
        } else {
            loadError = "无法打开文稿：\(WorkspacePath.name(of: logicalPath))"
        }
    }

    func confirmConvertToUTF8AndEdit() {
        guard isLoaded, requiresUTF8Conversion, !hasExternalConflict, closingTask == nil else { return }
        requiresUTF8Conversion = false
        legacyEncodingName = nil
        document.noteUserEdit()
        textRevision += 1
    }

    /// 显式落盘保存（使用 document.fileURL，远端已删除、冲突或未确认转换的非 UTF-8 文件期间严禁写盘）。
    @discardableResult
    func flushSaveIfNeeded() async -> Bool {
        if let savingTask { return await savingTask.value }
        guard !wasDeletedRemotely else { return false }
        guard isLoaded, !isClosed, hasPendingChanges else { return true }
        guard !document.isWriteBlocked else { return false }

        let task = Task {
            // 等待同一笔保存的调用者恢复时，必须已经能发起下一笔保存。
            defer { self.savingTask = nil }
            await self.checkDiskForChanges()
            guard !self.document.isWriteBlocked else { return false }
            guard self.hasPendingChanges else { return true }
            let saved = await self.document.save(to: self.fileURL, for: .forOverwriting)
            if saved {
                self.knownDiskModificationDate = self.currentDiskModificationDate()
            } else if !self.document.isWriteBlocked {
                self.reportSaveError()
            }
            return saved
        }
        savingTask = task
        return await task.value
    }

    fileprivate var hasPendingChanges: Bool {
        document.lastSavedContents.text.hasUnsavedChanges(
            in: latestTextSnapshot(), documentIsDirty: document.hasUnsavedChanges
        )
    }

    private func reportSaveError() {
        guard lastSaveError == nil else { return }
        let message = "无法保存“\(WorkspacePath.name(of: logicalPath))”，请检查磁盘空间或权限。"
        lastSaveError = message
        onSaveError(message)
    }

    /// 保存或关闭失败时保留会话和访问权限，供用户解决冲突或重试。
    @discardableResult
    func closeDocument() async -> Bool {
        if let closingTask { return await closingTask.value }
        guard !isClosed else { return true }
        let task = Task { await self.saveAndCloseDocument() }
        closingTask = task
        updateWriteGateAndEditableState()
        defer {
            closingTask = nil
            updateWriteGateAndEditableState()
        }
        return await task.value
    }

    private func saveAndCloseDocument() async -> Bool {
        downloadTask?.cancel()
        await openingTask?.value
        await pendingAttachmentSave?.value
        debounceTask?.cancel()
        autosaveTask?.cancel()
        // 若等到的是关页前已经发起的保存，其快照可能还没有包含最后一次输入。
        guard await flushSaveIfNeeded() else { return false }
        if hasPendingChanges, !(await flushSaveIfNeeded()) { return false }
        if !document.documentState.contains(.closed), !(await document.close()) {
            reportSaveError()
            return false
        }
        isClosed = true
        document.isWriteBlocked = true
        fileAccess = nil
        releaseAllEditorControllers()
        return true
    }

    /// 用户确认放弃未保存修改后关闭 UIDocument。
    func discardAndCloseDocument() async {
        if let closingTask { _ = await closingTask.value }
        guard !isClosed else { return }
        isClosed = true
        downloadTask?.cancel()
        await openingTask?.value
        await pendingAttachmentSave?.value
        debounceTask?.cancel()
        autosaveTask?.cancel()
        document.isWriteBlocked = true
        document.updateChangeCount(.cleared)
        if !document.documentState.contains(.closed) { _ = await document.close() }
        fileAccess = nil
        releaseAllEditorControllers()
    }

    /// 抓取纯内容区域页面截图。
    func captureContentSnapshot(display: DocDisplay, windowID: UUID, quality: TabSnapshotQuality) -> TabContentSnapshot? {
        let controller = editorControllers[windowID] ?? controllerAccessOrder.last.flatMap { editorControllers[$0] }
        switch display {
        case .preview:
            return previewSnapshotProvider?(quality)
        case .edit:
            return controller?.capturePureContentSnapshot(quality)
        case .split:
            let editorShot = controller?.capturePureContentSnapshot(quality)
            let previewShot = previewSnapshotProvider?(quality)
            guard let left = editorShot, let right = previewShot else {
                return editorShot ?? previewShot
            }
            return TabContentSnapshotter.sideBySide(left, right)
        }
    }

    func viewportSnapshot(for windowID: UUID? = nil) -> SavedViewportSnapshot {
        let targetID = windowID ?? controllerAccessOrder.last
        guard let id = targetID, let controller = editorControllers[id] else {
            return pendingSnapshot ?? SavedViewportSnapshot(caretOffset: 0, scrollY: 0)
        }
        return SavedViewportSnapshot(
            caretOffset: controller.currentSelection.location,
            scrollY: Double(max(0, controller.currentScrollDistanceFromTop))
        )
    }

    /// 回到前台或文件提供器变更后调用：比对磁盘修改时间检测外部改动（ADR-007）。
    func checkExternalModification() async {
        guard isLoaded, !isClosed, !wasDeletedRemotely, savingTask == nil, closingTask == nil else { return }
        let url = fileURL
        Task.detached(priority: .utility) {
            ICloudSyncService.triggerDownloadIfNeeded(at: url, placeholderURL: nil)
        }
        if document.documentState.contains(.inConflict) || !document.unresolvedConflictVersions().isEmpty {
            refreshConflictState()
            return
        }
        await checkDiskForChanges()
    }

    private func checkDiskForChanges() async {
        guard let diskDate = currentDiskModificationDate() else { return }
        guard let known = knownDiskModificationDate else {
            knownDiskModificationDate = diskDate
            return
        }
        guard diskDate != known, let decoded = await coordinatedDecodeDisk() else { return }
        handleExternalReload(decoded)
        if !hasExternalConflict { knownDiskModificationDate = diskDate }
    }

    /// 冲突处理：放弃当前未保存改动，先将内容不同的全部冲突版本另存为冲突副本，再重新载入磁盘版本并清理本次已备份的旧版本。
    func resolveConflictByReloadingDisk() async {
        guard hasExternalConflict, !isResolvingConflict else { return }
        isResolvingConflict = true
        defer { isResolvingConflict = false }

        guard let diskResult = await coordinatedReadDataWithModDate() else {
            onShowToast("无法读取磁盘上的版本，请稍后重试。")
            return
        }
        let decoded = MarkdownDocument.decodeText(from: diskResult.data)
        let snapshotVersions = document.unresolvedConflictVersions()
        let localUnsavedData: Data? = hasPendingChanges
            ? Data(DocumentSaveSnapshot(editorText: latestTextSnapshot(), isMarkdown: isMarkdown).diskText.utf8)
            : nil
        guard await saveConflictBackups(
            for: snapshotVersions,
            excludingContents: [decoded.text],
            extraDiskData: nil,
            extraLocalData: localUnsavedData
        ) else {
            onShowToast("无法保存冲突副本，请检查磁盘空间或权限后重试。")
            return
        }
        await removeConflictVersionsOnBackground(snapshotVersions)
        applyReloadedContents(decoded)
        knownDiskModificationDate = diskResult.modDate ?? currentDiskModificationDate()
        refreshRemainingConflictStateAfterResolution()
        onFilesChanged()
    }

    /// 冲突处理：先将磁盘正本（若与本地不同）以及所有内容不同的 `NSFileVersion` 冲突版本逐一另存为冲突副本，
    /// 再保留本地编辑并落盘、清理本次已备份的旧冲突版本（作者定，2026-12-14）。
    func resolveConflictByKeepingLocal() async {
        guard hasExternalConflict, !isResolvingConflict, savingTask == nil else { return }
        if requiresUTF8Conversion {
            onShowToast("非UTF-8文稿在冲突期间不能直接覆盖，请先“重新载入”或选择其他版本。")
            return
        }
        isResolvingConflict = true
        defer { isResolvingConflict = false }

        let localText = latestTextSnapshot()
        let diskResult = await coordinatedReadDataWithModDate()
        let snapshotVersions = document.unresolvedConflictVersions()
        guard await saveConflictBackups(
            for: snapshotVersions,
            excludingContents: [localText],
            extraDiskData: diskResult?.data
        ) else {
            onShowToast("无法保存冲突副本，请检查磁盘空间或权限后重试。")
            return
        }
        knownDiskModificationDate = diskResult?.modDate ?? currentDiskModificationDate()
        hasExternalConflict = false
        document.noteUserEdit()
        if await flushSaveIfNeeded() {
            await removeConflictVersionsOnBackground(snapshotVersions)
            refreshRemainingConflictStateAfterResolution()
            onFilesChanged()
        } else {
            hasExternalConflict = true
            refreshConflictState()
        }
    }

    /// 冲突处理：选用某个 `NSFileVersion` 冲突版本前，先把与所选版本不同的磁盘正本、本地未保存编辑及其他冲突版本另存为冲突副本，
    /// 写回磁盘原件后同步刷新 `UIDocument` 状态并清理本次已处理的冲突版本。
    func resolveConflict(using version: NSFileVersion) async {
        guard hasExternalConflict, !isResolvingConflict else { return }
        isResolvingConflict = true
        defer { isResolvingConflict = false }

        guard let data = await coordinatedReadData(at: version.url) else {
            onShowToast("无法读取所选冲突版本，请稍后重试。")
            return
        }
        let chosenDecoded = MarkdownDocument.decodeText(from: data)
        let snapshotVersions = document.unresolvedConflictVersions()
        let otherVersions = snapshotVersions.filter { $0.url.standardizedFileURL != version.url.standardizedFileURL }
        let diskResult = await coordinatedReadDataWithModDate()
        let localUnsavedData: Data? = hasPendingChanges
            ? Data(DocumentSaveSnapshot(editorText: latestTextSnapshot(), isMarkdown: isMarkdown).diskText.utf8)
            : nil

        guard await saveConflictBackups(
            for: otherVersions,
            excludingContents: [chosenDecoded.text],
            extraDiskData: diskResult?.data,
            extraLocalData: localUnsavedData
        ) else {
            onShowToast("无法保存冲突副本，请检查磁盘空间或权限后重试。")
            return
        }

        let targetURL = document.fileURL
        let presenterBox = SendableBox(document)
        let versionBox = SendableBox(version)
        let versionsBox = SendableBox(snapshotVersions)
        let replaceOutcome: (replaced: Bool, modDate: Date?) = await Task.detached(priority: .userInitiated) {
            var coordError: NSError?
            var wrote = false
            var modDate: Date?
            NSFileCoordinator(filePresenter: presenterBox.value).coordinate(
                writingItemAt: targetURL,
                options: .forReplacing,
                error: &coordError
            ) { coordinated in
                if (try? versionBox.value.replaceItem(at: coordinated, options: [])) != nil {
                    wrote = true
                } else if (try? data.write(to: coordinated, options: .atomic)) != nil {
                    wrote = true
                }
                if wrote {
                    MarkdownDocument.markAndRemoveVersions(versionsBox.value, at: coordinated)
                    var fresh = coordinated
                    fresh.removeAllCachedResourceValues()
                    modDate = (try? fresh.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                }
            }
            return (wrote && coordError == nil, modDate)
        }.value

        guard replaceOutcome.replaced else {
            onShowToast("无法写入所选版本，请检查文件权限后重试。")
            return
        }

        // 通过 UIDocument.revert 同步刷新内部 fileModificationDate，避免下次编辑触发陈旧时间戳冲突
        _ = await document.revert(toContentsOf: targetURL)
        applyReloadedContents(chosenDecoded)
        knownDiskModificationDate = replaceOutcome.modDate ?? currentDiskModificationDate()
        refreshRemainingConflictStateAfterResolution()
        onFilesChanged()
    }

    private func refreshRemainingConflictStateAfterResolution() {
        let remaining = document.unresolvedConflictVersions()
        conflictVersions = remaining
        hasExternalConflict = !remaining.isEmpty
    }

    private func removeConflictVersionsOnBackground(_ versions: [NSFileVersion]) async {
        guard !versions.isEmpty else { return }
        let targetURL = document.fileURL
        let presenterBox = SendableBox(document)
        let versionsBox = SendableBox(versions)
        await Task.detached(priority: .userInitiated) {
            var coordError: NSError?
            NSFileCoordinator(filePresenter: presenterBox.value).coordinate(
                writingItemAt: targetURL,
                options: .forReplacing,
                error: &coordError
            ) { coordinated in
                MarkdownDocument.markAndRemoveVersions(versionsBox.value, at: coordinated)
            }
        }.value
    }

    /// 应用全局替换后的新文本（保留撤销栈并标脏）。
    func applyExternalBatchReplacement(_ newText: String) {
        guard isLoaded, canEdit, newText != latestTextSnapshot() else { return }
        activeText = newText
        for (idx, controller) in editorControllers.enumerated() {
            if idx == 0 {
                controller.value.applyBatchReplacementPreservingUndo(newText)
            } else {
                controller.value.syncTextFromPeerWindow(newText)
            }
        }
        document.noteUserEdit()
        textRevision += 1
    }

    // MARK: - 内部处理

    private func handleUserTextEdit(from windowID: UUID, controller: EditorViewController) {
        guard !isSyncingPeerController, !isClosed else { return }
        let latest = controller.currentText
        activeText = latest
        document.noteUserEdit()

        // 同步到同一篇文稿在其他窗口里打开的编辑器
        if editorControllers.count > 1 {
            isSyncingPeerController = true
            for (peerID, peer) in editorControllers where peerID != windowID {
                peer.syncTextFromPeerWindow(latest)
            }
            isSyncingPeerController = false
        }

        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled, let self else { return }
            self.textRevision += 1
        }

        // UIDocument 自己的自动保存间隔可能超过 10 秒；停笔两秒就存一次，切走或关窗口时丢字的窗口更小
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.canEdit else { return }
            _ = await self.flushSaveIfNeeded()
        }
    }

    private func handleExternalReload(_ decoded: MarkdownDocument.DecodedTextResult) {
        guard isLoaded, !isClosed, !hasExternalConflict else { return }
        let persisted = document.lastSavedContents
        let sameEncoding = decoded.legacyEncodingName == persisted.legacyEncodingName
        guard decoded.text != persisted.text.diskText || !sameEncoding else { return }

        let latest = latestTextSnapshot()
        if (decoded.text != latest || !sameEncoding),
           persisted.text.hasUnsavedChanges(in: latest, documentIsDirty: document.hasUnsavedChanges)
        {
            hasExternalConflict = true
            refreshConflictState()
        } else {
            applyReloadedContents(decoded)
        }
    }

    private func applyReloadedContents(_ decoded: MarkdownDocument.DecodedTextResult) {
        let changed = decoded.text != latestTextSnapshot()
        document.acceptDiskContents(decoded)
        document.updateChangeCount(.cleared)
        activeText = decoded.text
        legacyEncodingName = decoded.legacyEncodingName
        requiresUTF8Conversion = decoded.isLossyOrLegacy
        guard changed else { return }
        isSyncingPeerController = true
        for controller in editorControllers.values {
            controller.reloadExternalText(decoded.text)
            controller.setEditable(canEdit)
        }
        isSyncingPeerController = false
        textRevision += 1
    }

    private func refreshConflictState() {
        conflictVersions = document.unresolvedConflictVersions()
        if !conflictVersions.isEmpty || document.documentState.contains(.inConflict) {
            hasExternalConflict = true
        }
    }

    /// 读取冲突版本 URL 时不能用 .withoutChanges（非本地版本可能需要协调器拉取）；读取当前文稿本体用 .withoutChanges 避免反触发自身保存。
    private func coordinatedReadDataWithModDate(at url: URL? = nil) async -> (data: Data, modDate: Date?)? {
        let target = url ?? document.fileURL
        let presenterBox = SendableBox(document)
        let options: NSFileCoordinator.ReadingOptions = (url == nil) ? .withoutChanges : []
        return await Task.detached(priority: .userInitiated) {
            var coordError: NSError?
            var data: Data?
            var modDate: Date?
            NSFileCoordinator(filePresenter: presenterBox.value).coordinate(readingItemAt: target, options: options, error: &coordError) { coordinated in
                data = try? Data(contentsOf: coordinated)
                var fresh = coordinated
                fresh.removeAllCachedResourceValues()
                modDate = (try? fresh.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            }
            guard let data else { return nil }
            return (data, modDate)
        }.value
    }

    private func coordinatedReadData(at url: URL? = nil) async -> Data? {
        await coordinatedReadDataWithModDate(at: url)?.data
    }

    private func coordinatedDecodeDisk() async -> MarkdownDocument.DecodedTextResult? {
        guard let data = await coordinatedReadData() else { return nil }
        return MarkdownDocument.decodeText(from: data)
    }

    /// 删除任何冲突版本前，将与最终内容不同的磁盘正本、本地未保存版本及全部 `NSFileVersion` 逐个另存为冲突副本（同内容自动去重）。
    private func saveConflictBackups(
        for versions: [NSFileVersion],
        excludingContents winningTexts: Set<String>,
        extraDiskData: Data?,
        extraLocalData: Data? = nil
    ) async -> Bool {
        struct BackupPayload: Sendable {
            let label: String
            let data: Data
        }
        var seenTexts = winningTexts
        var payloads: [BackupPayload] = []

        func appendIfDistinct(data: Data, label: String) {
            let decodedText = MarkdownDocument.decodeText(from: data).text
            guard seenTexts.insert(decodedText).inserted else { return }
            payloads.append(BackupPayload(label: label, data: data))
        }

        if let extraDiskData {
            appendIfDistinct(data: extraDiskData, label: "磁盘版本")
        }
        if let extraLocalData {
            appendIfDistinct(data: extraLocalData, label: "本机未保存")
        }
        for version in versions {
            guard let data = await coordinatedReadData(at: version.url) else {
                return false
            }
            let device = version.localizedNameOfSavingComputer?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = (device?.isEmpty == false) ? device! : "冲突版本"
            appendIfDistinct(data: data, label: label)
        }

        guard !payloads.isEmpty else { return true }

        let items = payloads.map { (label: $0.label, data: $0.data) }
        let url = document.fileURL
        let isStandalone = isStandaloneFile
        return await Task.detached(priority: .userInitiated) { [items, url, isStandalone] in
            let dir: URL
            if isStandalone {
                // 原地打开的原件没有所在文件夹的权限：副本放进「外部文稿」的真文件夹，和原件的引用列在一起（作者定，2026-12-12）
                dir = URL.documentsDirectory.appending(path: WorkspaceStore.standaloneFolderName, directoryHint: .isDirectory)
                guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return false }
            } else {
                dir = url.deletingLastPathComponent()
            }
            let stem = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)"
            let stamp = ISO8601DateFormatter.compactTimestamp(Date())
            for item in items {
                let sanitizedLabel = item.label.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                let baseName = "\(stem) (冲突副本 \(sanitizedLabel) \(stamp))"
                let backupURL = dir.appending(path: WorkspaceStore.uniqueFileName(in: dir, base: baseName, ext: ext))
                var coordError: NSError?
                var saved = false
                NSFileCoordinator().coordinate(writingItemAt: backupURL, options: .forReplacing, error: &coordError) { coordinated in
                    saved = (try? item.data.write(to: coordinated, options: .withoutOverwriting)) != nil
                }
                guard saved && coordError == nil else { return false }
            }
            return true
        }.value
    }

    /// 关标签页时改动存不进原件：把编辑器里现在的文字另存进 `folder`，返回存下的文件名，失败返回 nil。
    func saveCopyOfCurrentText(into folder: URL) async -> String? {
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension.isEmpty ? "" : ".\(fileURL.pathExtension)"
        let stamp = ISO8601DateFormatter.compactTimestamp(Date())
        let data = Data(DocumentSaveSnapshot(editorText: currentText, isMarkdown: isMarkdown).diskText.utf8)
        return await Task.detached(priority: .userInitiated) {
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
            let name = WorkspaceStore.uniqueFileName(in: folder, base: "\(stem) (未保存的改动 \(stamp))", ext: ext)
            var coordError: NSError?
            var saved = false
            NSFileCoordinator().coordinate(writingItemAt: folder.appending(path: name), options: .forReplacing, error: &coordError) { url in
                saved = (try? data.write(to: url, options: .withoutOverwriting)) != nil
            }
            return saved && coordError == nil ? name : nil
        }.value
    }

    /// 这篇文稿不能加图片和其他文件时的提示，能加时为 nil。外部文稿不属于任何根文件夹，没有地方放附件。
    private var attachmentBlockedMessage: String? {
        guard isStandaloneFile || assetFolderSetting(logicalPath) == nil else { return nil }
        return "外部文稿不能添加图片和其他文件。把文稿放进文件列表里的文件夹后再添加。"
    }

    /// 把粘贴或拖入的原件（粘贴模块拷在临时目录里的那份）挪进附件文件夹，返回插进文稿的相对路径和存下来的文件名。
    /// 有原文件名就沿用，重名时加序号（`MarkdownCore.AttachmentMarkup.fileName`）。附件文件夹的位置和名字按所在根文件夹的设置
    /// （`MarkdownCore.AssetFolderRules`）：逻辑路径少一段，磁盘上就往上一级。
    private func saveAttachment(fileAt source: URL, suggestedName: String?, kind: AttachmentMarkup.Kind) async -> SavedAttachment? {
        guard canEdit else { return nil }
        if let message = attachmentBlockedMessage {
            onShowToast(message)
            return nil
        }
        guard let setting = assetFolderSetting(logicalPath) else { return nil }
        let isRootLooseDoc = WorkspacePath.parent(of: self.logicalPath).isEmpty
        let preferredFolderName = AssetFolderRules.validatedFolderName(
            setting.folderName,
            forbiddingReservedRootNames: isRootLooseDoc
        ) ?? AssetFolderRules.defaultFolderName
        let documentFolder = fileURL.deletingLastPathComponent()
        let logicalPath = self.logicalPath
        let stamp = ISO8601DateFormatter.compactTimestamp(Date())

        // 原名的扩展名和内容是同一种类型（`photo.jpg` 与 `jpeg`）时沿用原名的写法，免得存成 `photo.jpg.jpeg`；
        // 图片转码后（例如 `IMG_0001.HEIC` 转为 `png`）先裁剪空白再剥掉旧的图片扩展名（含常见动态扩展名如 `.jfif`）。
        var fileExtension = source.pathExtension
        var replacingExtension: String?
        let trimmedSuggested = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedSuggested, !trimmedSuggested.isEmpty, let contentType = UTType(filenameExtension: fileExtension) {
            let originalExtension = (trimmedSuggested as NSString).pathExtension
            if !originalExtension.isEmpty {
                let knownExtraImageExtensions: Set<String> = ["jfif", "jpe", "pjpeg", "heif", "avif", "webp"]
                if let originalType = UTType(filenameExtension: originalExtension), !originalType.isDynamic {
                    if originalType.conforms(to: contentType) {
                        fileExtension = originalExtension
                    } else if kind == .image, originalType.conforms(to: .image) {
                        replacingExtension = originalExtension
                    }
                } else if kind == .image, knownExtraImageExtensions.contains(originalExtension.lowercased()) {
                    replacingExtension = originalExtension
                }
            }
        }
        let name = AttachmentMarkup.fileName(
            suggestedName: trimmedSuggested,
            fileExtension: fileExtension,
            replacingExtension: replacingExtension,
            kind: kind,
            stamp: stamp
        )

        enum AttachmentSaveOutcome: Sendable {
            case saved(SavedAttachment)
            case blockedBySameNameFile(String)
            case failed
        }

        let previousSave = pendingAttachmentSave
        let saveTask = Task<AttachmentSaveOutcome, Never> {
            await previousSave?.value
            guard self.canEdit else { return .failed }
            return await Task.detached(priority: .userInitiated) {
                func ancestorDirectory(levelsUp: Int) -> URL {
                    var folder = documentFolder
                    for _ in 0..<levelsUp { folder = folder.deletingLastPathComponent() }
                    return folder
                }
                let choice = AssetFolderRules.chooseFolder(
                    documentPath: logicalPath,
                    placement: setting.placement,
                    preferredName: preferredFolderName
                ) { level in
                    WorkspaceStore.existingSubdirectoryName(in: ancestorDirectory(levelsUp: level), matching: preferredFolderName)
                }
                let parentDir = ancestorDirectory(levelsUp: choice.levelsUp)
                var saved: SavedAttachment?
                var blockedName: String?
                var coordError: NSError?
                // 统一在单次 NSFileCoordinator 写块内（协调父目录）完成大小写判重、建目录与落盘，彻底消除 APFS 大小写 TOCTOU 与嵌套死锁
                NSFileCoordinator().coordinate(writingItemAt: parentDir, options: .forMerging, error: &coordError) { coordinatedParent in
                    let fm = FileManager.default
                    let targetFolderName: String
                    if let existing = WorkspaceStore.uncoordinatedConflictingEntryName(in: coordinatedParent, matching: choice.folderName) {
                        let existingURL = coordinatedParent.appending(path: existing)
                        var isDir: ObjCBool = false
                        guard fm.fileExists(atPath: existingURL.path, isDirectory: &isDir), isDir.boolValue else {
                            blockedName = existing
                            return
                        }
                        targetFolderName = existing
                    } else {
                        targetFolderName = choice.folderName
                        let newDir = coordinatedParent.appending(path: targetFolderName, directoryHint: .isDirectory)
                        guard (try? fm.createDirectory(at: newDir, withIntermediateDirectories: true)) != nil else { return }
                    }
                    let directory = coordinatedParent.appending(path: targetFolderName, directoryHint: .isDirectory)
                    let fileName = WorkspaceStore.uniqueFileNameUnCoordinated(
                        in: directory, base: name.base, ext: name.ext.isEmpty ? "" : ".\(name.ext)", separator: "-"
                    )
                    let destination = directory.appending(path: fileName)
                    // 优先直接挪过去（视频可能很大）；跨卷、外接盘或第三方 FileProvider 拒绝 moveItem 时回退 copyItem
                    let transferred: Bool
                    if (try? fm.moveItem(at: source, to: destination)) != nil {
                        transferred = true
                    } else if (try? fm.copyItem(at: source, to: destination)) != nil {
                        transferred = true
                    } else {
                        transferred = false
                    }
                    if transferred {
                        saved = SavedAttachment(
                            linkPath: AssetFolderRules.linkPath(levelsUp: choice.levelsUp, folderName: targetFolderName, fileName: fileName),
                            fileName: fileName
                        )
                    }
                }
                if let blockedName {
                    return .blockedBySameNameFile(blockedName)
                }
                if coordError == nil, let saved {
                    return .saved(saved)
                }
                return .failed
            }.value
        }
        pendingAttachmentSave = Task { _ = await saveTask.value }
        let outcome = await saveTask.value

        switch outcome {
        case .saved(let saved):
            onFilesChanged()
            return saved
        case .blockedBySameNameFile(let folderName):
            onShowToast("无法创建附件文件夹“\(folderName)”，同目录下已有同名文件。")
            return nil
        case .failed:
            onShowToast("无法存进附件文件夹，请检查它的权限和磁盘空间。")
            return nil
        }
    }

    private func currentDiskModificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.modificationDate]) as? Date
    }
}

private extension ISO8601DateFormatter {
    nonisolated static func compactTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }
}

/// 删除、移动、改名等文件操作被打开着的文稿挡住。抛出时还没动任何文件。
nonisolated enum FileOperationBlocked: LocalizedError {
    /// 同一项目正在进行另一项文件操作。
    case busy(String)
    /// 文稿有改动存不进去（比如外部修改冲突期间），不能关掉它。
    case unsaved(String)
    case changed(String)

    var errorDescription: String? {
        switch self {
        case .busy(let name):
            "“\(name)”正在进行另一项文件操作，请稍后再试。"
        case .changed(let name):
            "“\(name)”的位置已改变，请刷新文件列表后再试。"
        case .unsaved(let name):
            "“\(name)”有改动存不进去。请先处理好这篇文稿再试。"
        }
    }
}

/// 管理所有已打开文稿的保活会话池，按文件路径唯一索引。
@Observable
final class DocumentSessionPool {
    @ObservationIgnored private var sessions: [String: DocumentSession] = [:]
    @ObservationIgnored private var snapshots: [String: SavedViewportSnapshot] = [:]
    @ObservationIgnored private var accessOrder: [String] = []
    @ObservationIgnored private var closingInactivePaths: Set<String> = []
    private var closedSessionRevision = 0
    private static let snapshotsKey = "mdmde_viewportSnapshots_v1"
    private static let maxCachedInactiveSessions = 6

    private let store: WorkspaceStore?

    init(store: WorkspaceStore? = nil) {
        self.store = store
        loadSnapshots()
    }

    func existingSession(for path: String) -> DocumentSession? {
        guard let session = sessions[path] else { return nil }
        // 搜索、全局替换和导出也不能取到另一个同名文件的正文。
        if let url = store?.url(for: path), !session.matchesFile(at: url) { return nil }
        return session
    }

    func allSessionPaths() -> [String] {
        Array(sessions.keys)
    }

    func session(
        for path: String,
        fileURL: URL,
        isStandaloneFile: Bool,
        preferences: EditorPreferences,
        onOpenLink: @escaping (String, String, Bool?) -> Void,
        onShowToast: @escaping (String) -> Void,
        onSaveError: @escaping (String) -> Void,
        assetFolderSetting: @escaping (String) -> AssetFolderSetting?,
        imagePasteFormat: @escaping () -> ImagePasteFormat = { .original },
        onFilesChanged: @escaping () -> Void,
        onDidMoveExternally: ((_ oldPath: String, _ newURL: URL) -> Void)? = nil
    ) -> DocumentSession? {
        // 关闭期间重新打开同一个文稿时，先用原来的会话，关闭完成后再重新加载。
        _ = closedSessionRevision
        touchSessionOrder(path)
        // 正在关闭（改名、移动、删除）中的会话仍留在池里，界面这时取到的是它，不会另开一个写回旧路径
        if let existing = sessions[path] {
            // 外部工作区被改名或重扫时，旧会话不能借给同逻辑路径的另一个原件。
            guard existing.matchesFile(at: fileURL) else { return nil }
            existing.updatePreferences(preferences)
            return existing
        }
        let created = DocumentSession(
            logicalPath: path,
            fileURL: fileURL,
            placeholderURL: store?.placeholderURL(for: path),
            placeholderURLProvider: { [weak store] currentPath in
                store?.placeholderURL(for: currentPath)
            },
            isCloudOnlyProvider: { [weak store] currentPath in
                store?.isCloudOnlyFile(currentPath) ?? false
            },
            downloadCloudFile: store.map { store in
                { [weak store] currentPath in
                    guard let store else { throw ICloudDownloadError.cancelled }
                    return try await store.ensureDownloaded(path: currentPath)
                }
            },
            isStandaloneFile: isStandaloneFile,
            preferences: preferences,
            onOpenLink: onOpenLink,
            onShowToast: onShowToast,
            onSaveError: onSaveError,
            assetFolderSetting: assetFolderSetting,
            imagePasteFormat: imagePasteFormat,
            onFilesChanged: onFilesChanged,
            onDidMoveExternally: onDidMoveExternally
        )
        sessions[path] = created
        created.startOpening(snapshot: snapshots[path])
        return created
    }

    /// 外部改名/移动时把仍在池里的活跃会话无损迁移到新逻辑路径，防止残留旧键和同文件双 `UIDocument`。
    func migrateActiveSession(from oldPath: String, to newPath: String) {
        guard oldPath != newPath, let session = sessions.removeValue(forKey: oldPath) else { return }
        session.updateLogicalPath(newPath)
        sessions[newPath] = session
        accessOrder = accessOrder.map { $0 == oldPath ? newPath : $0 }
        if let snap = snapshots.removeValue(forKey: oldPath) {
            snapshots[newPath] = snap
            saveSnapshots()
        }
        closedSessionRevision += 1
    }

    private func touchSessionOrder(_ path: String) {
        accessOrder.removeAll { $0 == path }
        accessOrder.append(path)
    }

    func updatePreferences(_ preferences: EditorPreferences) {
        for session in sessions.values {
            session.updatePreferences(preferences)
        }
    }

    func snapshotAllAndPersist() {
        for (path, session) in sessions where session.isLoaded {
            snapshots[path] = session.viewportSnapshot()
        }
        saveSnapshots()
    }

    func flushAllSaves() async {
        snapshotAllAndPersist()
        for session in sessions.values {
            _ = await session.flushSaveIfNeeded()
        }
    }

    /// 共享与拷贝都要覆盖子文稿。之前的保存可能已取过旧快照，等待后再补存一次。
    func flushSaves(under prefix: String) async throws {
        func matchingSessions() throws -> [DocumentSession] {
            if busyPrefixes.contains(where: {
                WorkspacePathMigration.matches(prefix, prefix: $0) || WorkspacePathMigration.matches($0, prefix: prefix)
            }) { throw FileOperationBlocked.busy(WorkspacePath.name(of: prefix)) }
            return try sessions.compactMap { path, session in
                guard WorkspacePathMigration.matches(path, prefix: prefix) else { return nil }
                guard let url = store?.url(for: path), session.matchesFile(at: url) else {
                    throw FileOperationBlocked.changed(WorkspacePath.name(of: path))
                }
                return session
            }
        }

        for _ in 0..<2 {
            for session in try matchingSessions() {
                guard !session.hasExternalConflict, await session.flushSaveIfNeeded() else {
                    throw FileOperationBlocked.unsaved(WorkspacePath.name(of: session.logicalPath))
                }
            }
            // 保存后面的文稿时，另一窗口仍可编辑前面的文稿。持续变动时宁可让用户重试。
            guard let dirty = try matchingSessions().first(where: {
                $0.hasExternalConflict || ($0.isLoaded && $0.hasPendingChanges)
            }) else { return }
            if dirty.hasExternalConflict { throw FileOperationBlocked.unsaved(WorkspacePath.name(of: dirty.logicalPath)) }
        }
        throw FileOperationBlocked.busy(WorkspacePath.name(of: prefix))
    }

    func checkExternalModifications() async {
        for session in sessions.values {
            await session.checkExternalModification()
        }
    }

    /// 此前因 iCloud 下载失败停在错误页的会话，若文件现已下载到位，自动重新打开。
    func retryRecoveredCloudSessions() {
        for (path, session) in sessions {
            guard session.failedDueToICloudDownload,
                  session.loadError != nil,
                  !session.isClosed,
                  !session.isLoaded
            else { continue }
            if let store, store.isCloudOnlyFile(path) { continue }
            let diskAvail = ICloudSyncService.diskAvailability(
                forLogicalURL: session.fileURL,
                placeholderURL: store?.placeholderURL(for: path)
            )
            if !diskAvail.isMissingLocalContent {
                session.retryOpening()
            }
        }
    }

    /// 文件操作等系统返回期间，其他窗口也不能按旧索引重新打开将要删除或替换的文稿。
    private var busyPrefixes: Set<String> = []

    func isBusy(_ path: String) -> Bool {
        busyPrefixes.contains { WorkspacePathMigration.matches(path, prefix: $0) }
    }

    /// 先保存并关闭这些路径下的文稿，再做文件操作。被挡住时抛 `FileOperationBlocked`，此时还没动任何文件。
    func withClosedDocuments<T>(at paths: [String], perform: () async throws -> T) async throws -> T {
        if paths.isEmpty { return try await perform() }
        if let busy = paths.first(where: { path in
            isBusy(path) || busyPrefixes.contains { WorkspacePathMigration.matches($0, prefix: path) }
        }) {
            throw FileOperationBlocked.busy(WorkspacePath.name(of: busy))
        }
        busyPrefixes.formUnion(paths)
        defer { busyPrefixes.subtract(paths) }
        for path in paths {
            if let unsaved = await closeSessions(under: path) {
                throw FileOperationBlocked.unsaved(WorkspacePath.name(of: unsaved))
            }
        }
        return try await perform()
    }

    func forgetSnapshots(under prefix: String) {
        snapshots = snapshots.filter { !WorkspacePathMigration.matches($0.key, prefix: prefix) }
        saveSnapshots()
    }

    /// 改名、移动或取消挂载外部工作区前，必须先等待受影响会话保存并关闭，杜绝写回旧路径复活文件。
    /// 返回第一篇存不进去的文稿路径（比如外部修改冲突期间还有改动），全部关好时返回 nil。
    private func closeSessions(under prefix: String) async -> String? {
        let matching = sessions.keys.filter { WorkspacePathMigration.matches($0, prefix: prefix) }
        var closed: [(String, DocumentSession)] = []
        defer {
            for (path, session) in closed { removeClosedSession(session, at: path) }
        }
        for path in matching {
            guard let session = sessions[path] else { continue }
            if session.wasDeletedRemotely {
                await session.discardAndCloseDocument()
                closed.append((path, session))
                continue
            }
            if session.isLoaded { snapshots[path] = session.viewportSnapshot() }
            guard await session.closeDocument() else { return path }
            closed.append((path, session))
        }
        return nil
    }

    /// 切换 Apple 账号等强制清理场景：先尽量保存关闭，保存失败时强制放弃并清理旧会话，绝不让已退出账号的旧会话滞留池中毒化新账号。
    func forceCloseOrDiscard(at paths: [String]) async {
        for prefix in paths {
            let matching = sessions.keys.filter { WorkspacePathMigration.matches($0, prefix: prefix) }
            for path in matching {
                guard let session = sessions[path] else { continue }
                let saved = await session.closeDocument()
                if !saved {
                    await session.discardAndCloseDocument()
                }
                removeClosedSession(session, at: path)
            }
        }
    }

    /// 关页时用户明确放弃了改动，移除会话和快照。
    func discardAndRemove(prefix: String) async {
        let matching = sessions.keys.filter { WorkspacePathMigration.matches($0, prefix: prefix) }
        for path in matching {
            snapshots.removeValue(forKey: path)
            if let session = sessions[path] {
                await session.discardAndCloseDocument()
            }
        }
        for path in matching {
            sessions.removeValue(forKey: path)
            accessOrder.removeAll { $0 == path }
        }
        if !matching.isEmpty {
            saveSnapshots()
            closedSessionRevision += 1
        }
    }

    /// 迁移本地视口快照键（改名/移动之后）。
    func migrateSnapshots(from oldPrefix: String, to newPrefix: String) {
        var changed = false
        var updated = snapshots
        for (key, snap) in snapshots {
            if let nextKey = WorkspacePathMigration.rewritten(key, from: oldPrefix, to: newPrefix) {
                updated.removeValue(forKey: key)
                updated[nextKey] = snap
                changed = true
            }
        }
        if changed {
            snapshots = updated
            saveSnapshots()
        }
    }

    /// 导航或关标签页后修剪不再展示的会话与非活跃窗口编辑器，限制内存上限。
    func pruneUnused(keeping activePaths: Set<String>, activeWindowIDs: Set<UUID>, isStillUnused: @escaping (String) -> Bool) {
        for session in sessions.values {
            session.releaseEditorControllers(notIn: activeWindowIDs)
        }

        let inactive = accessOrder.filter { !activePaths.contains($0) && sessions[$0] != nil }
        // 独立外部单文件、已被远端删除、以及加载失败或尚未完成加载的会话绝不留在非活跃缓存里
        let immediateClose = inactive.filter {
            guard let session = sessions[$0] else { return true }
            return session.isStandaloneFile || session.wasDeletedRemotely || session.loadError != nil || !session.isLoaded
        }
        let cached = inactive.filter {
            guard let session = sessions[$0] else { return false }
            return !session.isStandaloneFile && !session.wasDeletedRemotely && session.loadError == nil && session.isLoaded
        }
        let toClose = immediateClose + cached.dropLast(Self.maxCachedInactiveSessions)
        for path in toClose where closingInactivePaths.insert(path).inserted {
            Task {
                defer { self.closingInactivePaths.remove(path) }
                if isStillUnused(path) { _ = await self.closeAndRemove(path: path) }
            }
        }
    }

    func releaseControllers(forClosedWindow windowID: UUID) {
        for session in sessions.values {
            session.releaseEditorController(for: windowID)
        }
    }

    private func closeAndRemove(path: String) async -> Bool {
        guard let session = sessions[path] else { return true }
        if session.wasDeletedRemotely {
            await session.discardAndCloseDocument()
            removeClosedSession(session, at: path)
            return true
        }
        if session.isLoaded { snapshots[path] = session.viewportSnapshot() }
        guard await session.closeDocument() else { return false }
        removeClosedSession(session, at: path)
        return true
    }

    private func removeClosedSession(_ session: DocumentSession, at path: String) {
        guard sessions[path] === session else { return }
        sessions.removeValue(forKey: path)
        accessOrder.removeAll { $0 == path }
        saveSnapshots()
        closedSessionRevision += 1
    }

    private func loadSnapshots() {
        guard let data = UserDefaults.standard.data(forKey: Self.snapshotsKey),
              let decoded = try? JSONDecoder().decode([String: SavedViewportSnapshot].self, from: data)
        else { return }
        snapshots = decoded
    }

    private func saveSnapshots() {
        if let data = try? JSONEncoder().encode(snapshots) {
            UserDefaults.standard.set(data, forKey: Self.snapshotsKey)
        }
    }
}

private nonisolated struct SendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
