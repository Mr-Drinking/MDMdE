// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文稿会话与保活池（ADR-007 / ADR-012）：
//   · 每个打开的文件唯一对应一个 DocumentSession，持有单个 UIDocument；
//   · 按 windowID 维护各自独立的保活 EditorViewController（彻底杜绝多窗口互抢子控制器与键盘）；
//   · 仅对本次确实编辑过的 Markdown 做尾空行归一化（不误改未改动文稿）；
//   · 非 UTF-8 / 有损解码文件默认只读，需用户确认转为 UTF-8 后才允许写盘；
//   · 外部冲突期间锁死写盘并支持 NSFileVersion 版本选择与冲突副本留存。

import Foundation
import MarkdownCore
import Observation
import UIKit

struct SavedViewportSnapshot: Codable, Equatable {
    var caretOffset: Int
    var scrollY: Double
}

@Observable
final class DocumentSession {
    let logicalPath: String
    let isMarkdown: Bool
    let document: MarkdownDocument

    var fileURL: URL { document.fileURL }

    private(set) var isLoaded = false
    private(set) var loadError: String?
    /// 供预览页、大纲、缩略图按需刷新，不把整篇大字符串塞进 SwiftUI 属性。
    private(set) var textRevision: Int = 0
    /// 本次会话是否由用户（或明确替换）真正修改过，用于保护未改动文稿不被尾空行归一化改写。
    private(set) var hasUserEdited = false
    /// 非 UTF-8 或解码存在替换字节时默认只读，需用户确认「转为 UTF-8 并编辑」。
    var requiresUTF8Conversion = false {
        didSet { updateWriteGateAndEditableState() }
    }
    private(set) var legacyEncodingName: String?
    /// 外部磁盘已修改且本地存在未保存编辑时置为 true，由界面展示冲突横幅并禁止写盘。
    var hasExternalConflict = false {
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
    /// 已经关闭的会话不再写盘，也不再接受编辑（改名、移动、删除前关闭，防止写回旧路径）。
    @ObservationIgnored private(set) var isClosed = false
    @ObservationIgnored private var isSavingExplicitly = false
    @ObservationIgnored private var pendingSnapshot: SavedViewportSnapshot?
    @ObservationIgnored private var defaultPreferences: EditorPreferences
    /// 打开链接：第二个参数指定在不在新标签页打开，nil 按设置
    @ObservationIgnored private var onOpenLink: (String, Bool?) -> Void
    @ObservationIgnored private var onShowToast: (String) -> Void
    @ObservationIgnored private var onSaveError: (String) -> Void

    init(
        logicalPath: String,
        fileURL: URL,
        preferences: EditorPreferences,
        onOpenLink: @escaping (String, Bool?) -> Void,
        onShowToast: @escaping (String) -> Void,
        onSaveError: @escaping (String) -> Void
    ) {
        self.logicalPath = logicalPath
        self.isMarkdown = WorkspaceStore.isMarkdownFile(logicalPath)
        self.document = MarkdownDocument(fileURL: fileURL)
        self.defaultPreferences = preferences
        self.onOpenLink = onOpenLink
        self.onShowToast = onShowToast
        self.onSaveError = onSaveError

        self.document.textProvider = { [weak self] in
            self?.latestTextSnapshot() ?? ""
        }

        self.document.onExternalReload = { [weak self] newText in
            self?.handleUIDocumentExternalReload(newText)
        }

        self.document.onStateChanged = { [weak self] state in
            guard let self else { return }
            if state.contains(.inConflict) {
                self.refreshConflictState()
            }
        }

        self.document.onPresentedItemDidChange = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.checkExternalModification()
            }
        }

        self.document.onDidSaveToDisk = { [weak self] in
            guard let self else { return }
            self.knownDiskModificationDate = self.currentDiskModificationDate()
        }
    }

    var currentText: String {
        isLoaded ? latestTextSnapshot() : document.text
    }

    private func latestTextSnapshot() -> String {
        if let topID = controllerAccessOrder.last,
           let top = editorControllers[topID],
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
                existing.setEditable(!requiresUTF8Conversion)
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
            self?.onOpenLink(raw, inNewTab)
        }
        controller.onShowToast = { [weak self] msg in
            self?.onShowToast(msg)
        }
        controller.onSavePastedImage = { [weak self] image in
            self?.savePastedImage(image)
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
            controller.setEditable(!requiresUTF8Conversion)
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

    private func updateWriteGateAndEditableState() {
        document.isWriteBlocked = hasExternalConflict || requiresUTF8Conversion
        for controller in editorControllers.values {
            controller.setEditable(!requiresUTF8Conversion)
        }
    }

    /// 异步打开 UIDocument 并加载至所有已挂接的编辑器，恢复上次光标与滚动位置。
    func openIfNeeded(snapshot: SavedViewportSnapshot?) async {
        guard !isLoaded else { return }
        pendingSnapshot = snapshot
        knownDiskModificationDate = currentDiskModificationDate()

        let success = await document.open()
        if success {
            let loaded = document.text
            activeText = loaded
            legacyEncodingName = document.detectedLegacyEncodingName
            requiresUTF8Conversion = document.isLossyOrLegacy
            hasUserEdited = false

            for (windowID, controller) in editorControllers {
                controller.loadDocumentText(
                    loaded,
                    restoreCaret: snapshot?.caretOffset,
                    restoreScrollY: snapshot.map { CGFloat($0.scrollY) }
                )
                controller.setEditable(!requiresUTF8Conversion)
                loadedControllerIDs.insert(windowID)
            }
            isLoaded = true
            textRevision += 1
            knownDiskModificationDate = currentDiskModificationDate()
            if document.documentState.contains(.inConflict) {
                refreshConflictState()
            }
        } else {
            loadError = "无法打开文稿：\(WorkspacePath.name(of: logicalPath))"
        }
    }

    func confirmConvertToUTF8AndEdit() {
        guard isLoaded, requiresUTF8Conversion else { return }
        requiresUTF8Conversion = false
        legacyEncodingName = nil
        hasUserEdited = true
        document.noteUserEdit()
        textRevision += 1
    }

    /// 显式落盘保存（使用 document.fileURL，冲突或未确认转换的非 UTF-8 文件期间严禁写盘）。
    @discardableResult
    func flushSaveIfNeeded() async -> Bool {
        guard isLoaded, !isSavingExplicitly else { return true }
        guard !hasExternalConflict, !requiresUTF8Conversion else { return false }

        let latest = latestTextSnapshot()
        guard document.hasUnsavedChanges || latest != document.text else { return true }

        // 写盘前再次比对磁盘修改时间，若已被外部改动则立即拦截为冲突，防止静默覆盖
        if let diskDate = currentDiskModificationDate(),
           let known = knownDiskModificationDate,
           abs(diskDate.timeIntervalSince(known)) > 0.5,
           let diskText = coordinatedReadText(),
           diskText != document.lastPersistedText
        {
            hasExternalConflict = true
            refreshConflictState()
            return false
        }

        isSavingExplicitly = true
        defer { isSavingExplicitly = false }
        document.text = latest
        let saved = await document.save(to: document.fileURL, for: .forOverwriting)
        if saved {
            knownDiskModificationDate = currentDiskModificationDate()
            lastSaveError = nil
            return true
        } else {
            let message = "无法保存“\(WorkspacePath.name(of: logicalPath))”，请检查磁盘空间或权限。"
            lastSaveError = message
            onSaveError(message)
            return false
        }
    }

    /// 退出或关闭 Markdown 文稿时，仅当本次真正编辑过才执行尾空行归一化（不改动未编辑文稿、保留撤销栈）。
    func normalizeMarkdownTrailingNewlineIfNeeded() {
        guard isLoaded, isMarkdown, hasUserEdited, !hasExternalConflict, !requiresUTF8Conversion else { return }
        let current = latestTextSnapshot()
        let normalized = TextNormalizer.normalizeMarkdownTrailingNewline(current)
        guard normalized != current else { return }

        activeText = normalized
        for controller in editorControllers.values {
            controller.applyTrailingNewlineNormalization(normalized)
        }
        document.text = normalized
        document.noteUserEdit()
        textRevision += 1
    }

    /// 关闭并清理 UIDocument（从会话池移除时调用）。
    func closeDocument() async {
        guard !isClosed else { return }
        debounceTask?.cancel()
        autosaveTask?.cancel()
        normalizeMarkdownTrailingNewlineIfNeeded()
        // 关闭期间不再接受输入：改名、移动时界面上还显示着这个编辑器，打进去的字会写回旧路径
        for controller in editorControllers.values {
            controller.setEditable(false)
        }
        _ = await flushSaveIfNeeded()
        isClosed = true
        _ = await document.close()
        document.isWriteBlocked = true
        releaseAllEditorControllers()
    }

    /// 放弃未保存修改并关闭 UIDocument（删除磁盘文件前调用，避免 UIDocument 自动保存复活已删文件）。
    func discardAndCloseDocument() async {
        guard !isClosed else { return }
        isClosed = true
        debounceTask?.cancel()
        autosaveTask?.cancel()
        document.isWriteBlocked = true
        document.updateChangeCount(.cleared)
        _ = await document.close()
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
        guard isLoaded, !isSavingExplicitly else { return }
        if document.documentState.contains(.inConflict) {
            refreshConflictState()
            return
        }
        guard let diskDate = currentDiskModificationDate() else { return }
        guard let known = knownDiskModificationDate else {
            knownDiskModificationDate = diskDate
            return
        }
        guard abs(diskDate.timeIntervalSince(known)) > 0.5 else { return }
        guard let diskText = coordinatedReadText() else { return }
        if diskText == latestTextSnapshot() || diskText == document.lastPersistedText {
            knownDiskModificationDate = diskDate
            return
        }

        if hasUserEdited || document.hasUnsavedChanges {
            // 有未保存内容：锁死写盘并展示冲突横幅，绝不静默覆盖（保持 knownDiskModificationDate 以反映真实差异）
            hasExternalConflict = true
            refreshConflictState()
        } else {
            knownDiskModificationDate = diskDate
            applyReloadedText(diskText, clearDirty: true)
        }
    }

    /// 冲突处理：放弃当前未保存改动，走文件协调重新载入磁盘版本并清除脏标记。
    func resolveConflictByReloadingDisk() {
        guard let decoded = coordinatedDecodeDisk() else {
            hasExternalConflict = false
            conflictVersions = []
            return
        }
        document.markAllConflictsResolved()
        document.updateChangeCount(.cleared)
        hasExternalConflict = false
        conflictVersions = []
        hasUserEdited = false
        legacyEncodingName = decoded.legacyEncodingName
        requiresUTF8Conversion = decoded.isLossyOrLegacy
        applyReloadedText(decoded.text, clearDirty: true)
        knownDiskModificationDate = currentDiskModificationDate()
    }

    /// 冲突处理：覆盖磁盘前先把外部磁盘版本另存为冲突副本，再保留本地编辑并落盘。
    func resolveConflictByKeepingLocal() async {
        saveConflictBackupCopy()
        document.markAllConflictsResolved()
        conflictVersions = []
        hasExternalConflict = false
        if !requiresUTF8Conversion {
            hasUserEdited = true
            document.noteUserEdit()
            _ = await flushSaveIfNeeded()
        }
    }

    /// 冲突处理：选用某个 NSFileVersion 冲突版本。
    func resolveConflict(using version: NSFileVersion) {
        guard let data = coordinatedReadData(at: version.url) else { return }
        let decoded = MarkdownDocument.decodeText(from: data)
        document.markAllConflictsResolved()
        document.updateChangeCount(.cleared)
        hasExternalConflict = false
        conflictVersions = []
        hasUserEdited = false
        legacyEncodingName = decoded.legacyEncodingName
        requiresUTF8Conversion = decoded.isLossyOrLegacy
        applyReloadedText(decoded.text, clearDirty: true)
        knownDiskModificationDate = currentDiskModificationDate()
    }

    /// 应用全局替换后的新文本（保留撤销栈并标脏）。
    func applyExternalBatchReplacement(_ newText: String) {
        guard isLoaded, !requiresUTF8Conversion, newText != latestTextSnapshot() else { return }
        activeText = newText
        for (idx, controller) in editorControllers.enumerated() {
            if idx == 0 {
                controller.value.applyBatchReplacementPreservingUndo(newText)
            } else {
                controller.value.syncTextFromPeerWindow(newText)
            }
        }
        hasUserEdited = true
        document.text = newText
        document.noteUserEdit()
        textRevision += 1
    }

    // MARK: - 内部处理

    private func handleUserTextEdit(from windowID: UUID, controller: EditorViewController) {
        guard !isSyncingPeerController, !isClosed else { return }
        let latest = controller.currentText
        activeText = latest
        hasUserEdited = true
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
            let snapshot = self.latestTextSnapshot()
            self.document.text = snapshot
            self.textRevision += 1
        }

        // UIDocument 自己的自动保存间隔可能超过 10 秒；停笔两秒就存一次，切走或关窗口时丢字的窗口更小
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, !self.isClosed, !self.document.isWriteBlocked else { return }
            self.document.text = self.latestTextSnapshot()
            if self.document.hasUnsavedChanges {
                self.document.autosave(completionHandler: nil)
            }
        }
    }

    private func handleUIDocumentExternalReload(_ newText: String) {
        guard isLoaded, newText != latestTextSnapshot() else { return }
        if hasUserEdited || document.hasUnsavedChanges {
            hasExternalConflict = true
            refreshConflictState()
        } else {
            applyReloadedText(newText, clearDirty: false)
            knownDiskModificationDate = currentDiskModificationDate()
        }
    }

    private func applyReloadedText(_ newText: String, clearDirty: Bool) {
        activeText = newText
        document.text = newText
        if clearDirty {
            document.updateChangeCount(.cleared)
        }
        isSyncingPeerController = true
        for controller in editorControllers.values {
            controller.reloadExternalText(newText)
            controller.setEditable(!requiresUTF8Conversion)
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

    private func coordinatedReadData(at url: URL? = nil) -> Data? {
        let target = url ?? document.fileURL
        var coordError: NSError?
        var data: Data?
        NSFileCoordinator().coordinate(readingItemAt: target, options: [], error: &coordError) { coordinated in
            data = try? Data(contentsOf: coordinated)
        }
        return data
    }

    private func coordinatedDecodeDisk() -> MarkdownDocument.DecodedTextResult? {
        guard let data = coordinatedReadData() else { return nil }
        return MarkdownDocument.decodeText(from: data)
    }

    private func coordinatedReadText() -> String? {
        coordinatedDecodeDisk()?.text
    }

    private func saveConflictBackupCopy() {
        guard let diskData = coordinatedReadData() else { return }
        let url = document.fileURL
        let dir = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)"
        let stamp = ISO8601DateFormatter.compactTimestamp(Date())
        let backupURL = dir.appending(path: "\(stem) (冲突副本 \(stamp))\(ext)")
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: backupURL, options: .forReplacing, error: &coordError) { coordinated in
            try? diskData.write(to: coordinated, options: .atomic)
        }
    }

    /// 粘贴图片自动存进文稿同级 `assets/` 文件夹并返回相对链接。
    private func savePastedImage(_ image: UIImage) -> String? {
        guard let data = image.pngData() else { return nil }
        let assetsDir = document.fileURL.deletingLastPathComponent().appending(path: "assets", directoryHint: .isDirectory)
        let stamp = ISO8601DateFormatter.compactTimestamp(Date())
        let fileName = "img-\(stamp).png"
        let target = assetsDir.appending(path: fileName)
        do {
            try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
            var coordError: NSError?
            var writeError: Error?
            NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordError) { coordinated in
                do {
                    try data.write(to: coordinated, options: .atomic)
                } catch {
                    writeError = error
                }
            }
            if writeError != nil || coordError != nil { return nil }
            return "assets/\(fileName)"
        } catch {
            return nil
        }
    }

    private func currentDiskModificationDate() -> Date? {
        (try? document.fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}

private extension ISO8601DateFormatter {
    static func compactTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }
}

/// 管理所有已打开文稿的保活会话池，按文件路径唯一索引。
final class DocumentSessionPool {
    private var sessions: [String: DocumentSession] = [:]
    private var snapshots: [String: SavedViewportSnapshot] = [:]
    private var accessOrder: [String] = []
    private static let snapshotsKey = "mdmde_viewportSnapshots_v1"
    private static let maxCachedInactiveSessions = 6

    init() {
        loadSnapshots()
    }

    func existingSession(for path: String) -> DocumentSession? {
        sessions[path]
    }

    func allSessionPaths() -> [String] {
        Array(sessions.keys)
    }

    func session(
        for path: String,
        fileURL: URL,
        preferences: EditorPreferences,
        onOpenLink: @escaping (String, Bool?) -> Void,
        onShowToast: @escaping (String) -> Void,
        onSaveError: @escaping (String) -> Void
    ) -> DocumentSession {
        touchSessionOrder(path)
        // 正在关闭（改名、移动、删除）中的会话仍留在池里，界面这时取到的是它，不会另开一个写回旧路径
        if let existing = sessions[path] {
            existing.updatePreferences(preferences)
            return existing
        }
        let created = DocumentSession(
            logicalPath: path,
            fileURL: fileURL,
            preferences: preferences,
            onOpenLink: onOpenLink,
            onShowToast: onShowToast,
            onSaveError: onSaveError
        )
        sessions[path] = created
        let savedSnapshot = snapshots[path]
        Task {
            await created.openIfNeeded(snapshot: savedSnapshot)
        }
        return created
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

    func normalizeEditedMarkdownTrailingNewlines() {
        for session in sessions.values {
            session.normalizeMarkdownTrailingNewlineIfNeeded()
        }
    }

    func flushAllSaves(normalizeMarkdown: Bool = false) async {
        if normalizeMarkdown {
            normalizeEditedMarkdownTrailingNewlines()
        }
        snapshotAllAndPersist()
        for session in sessions.values {
            _ = await session.flushSaveIfNeeded()
        }
    }

    func checkExternalModifications() async {
        for session in sessions.values {
            await session.checkExternalModification()
        }
    }

    /// 改名、移动或取消挂载外部工作区前，必须先等待受影响会话保存并关闭，杜绝写回旧路径复活文件。
    func flushAndClose(prefix: String) async {
        let matching = sessions.keys.filter { WorkspacePathMigration.matches($0, prefix: prefix) }
        for path in matching {
            guard let session = sessions[path] else { continue }
            if session.isLoaded {
                snapshots[path] = session.viewportSnapshot()
            }
            await session.closeDocument()
        }
        // 全部关完再移出：关闭期间界面按旧路径取会话，拿到的仍是正在关闭的这一个，不会另开一个 UIDocument
        for path in matching {
            sessions.removeValue(forKey: path)
            accessOrder.removeAll { $0 == path }
        }
        if !matching.isEmpty {
            saveSnapshots()
        }
    }

    /// 删除磁盘文件或文件夹前等待放弃并关闭对应会话，防止 UIDocument 复活已删除文件。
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
    func pruneUnused(keeping activePaths: Set<String>, activeWindowIDs: Set<UUID>) {
        for session in sessions.values {
            session.releaseEditorControllers(notIn: activeWindowIDs)
        }

        let inactivePaths = accessOrder.filter { !activePaths.contains($0) && sessions[$0] != nil }
        if inactivePaths.count > Self.maxCachedInactiveSessions {
            let toDrop = inactivePaths.prefix(inactivePaths.count - Self.maxCachedInactiveSessions)
            for path in toDrop {
                closeAndRemove(path: path)
            }
        }
    }

    func releaseControllers(forClosedWindow windowID: UUID) {
        for session in sessions.values {
            session.releaseEditorController(for: windowID)
        }
    }

    func closeUnusedNow(keeping activePaths: Set<String>) {
        let unused = sessions.keys.filter { !activePaths.contains($0) }
        for path in unused {
            closeAndRemove(path: path)
        }
    }

    func closeAndRemove(path: String) {
        guard let session = sessions.removeValue(forKey: path) else { return }
        accessOrder.removeAll { $0 == path }
        if session.isLoaded {
            snapshots[path] = session.viewportSnapshot()
            saveSnapshots()
        }
        Task {
            await session.closeDocument()
        }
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
