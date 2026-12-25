// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 会话的系统与窗口接线。正文、保存、关闭、断开与冲突状态归MarkdownCore.DocumentSessionCore。
import Foundation
import MarkdownCore
import Observation
import UIKit
import UniformTypeIdentifiers

@Observable
final class DocumentSession: DocumentSessionCore {
    private(set) var document: MarkdownDocument
    private(set) var conflictVersions: [NSFileVersion] = []

    /// 链接、提示、保存失败交给哪个窗口处理（多窗口同开同一文稿时，关闭先开的窗口不影响其余窗口的链接、提示与保存错误通知）。
    struct SaveFailure {
        let path: String
        let sessionID: SessionID
        let message: String
    }

    private struct WindowCallbacks {
        let onOpenLink: (String, String, Bool?) -> Void
        let onShowToast: (String) -> Void
        let onSaveError: (SaveFailure) -> Void
    }

    /// 一个窗口在这篇文稿上的全部状态。同一篇文稿在几个窗口里开着时各记各的，互不抢占；
    /// 窗口关了或不再开着这篇文稿时整份一起丢掉（`releaseEditorController(for:)`），不会有哪一项漏清。
    /// 要新加按窗口记的东西就加在这里，不要另开一个按 `windowID` 索引的集合。
    ///
    /// 改这张表的那一句里不要调编辑器的方法或任何回调：它们会回来读写同一张表，而同一时刻只能有一处在改它。
    /// 要调就先把编辑器或回调取到局部变量里（`existingEditorController(for:)`、`scrollPreview(toLine:windowID:)` 都是先取再调）。
    private struct WindowState {
        /// 这个窗口自己保活的编辑器，取过（`editorController(for:preferences:onScrollChromeUpdate:)`）才有。
        var editor: EditorViewController?
        /// 编辑器已经载入过文稿的文字。文稿还没打开完就建好的编辑器，等打开完再载入。
        var editorHasText = false
        /// 这个窗口最近一次取编辑器是第几次；没取过为 nil。最大的那个窗口就是「最近用过的」（`mostRecentEditorWindowID`）。
        var editorAccessStamp: Int?
        /// 这个窗口登记的回调；没登记为 nil。
        var callbacks: WindowCallbacks?
        /// 让这个窗口的预览滚到某一行；预览接上才有。
        var previewScrollHandler: ((Double) -> Void)?
        /// 让这个窗口的预览里第几行的标题弹一下；预览接上才有。
        var previewFlashHandler: ((Int) -> Void)?
        /// 接上的预览和编辑区并排着。只看预览时编辑区藏在下面，停在它自己那一行，它报的位置不能带着预览走。
        var isSideBySide = false
        /// 这个窗口显示着这一篇的网页视图；预览接上才有。
        var previewView: (() -> UIView?)?
        /// 并排时编辑区和预览谁带谁滚。
        var scrollSync = ScrollSyncLogic()
        /// 编辑区最近的顶行（0 基源码行号，带小数）。
        var liveTopLine: Double = 0
        /// 仅预览时预览滚到、跳到的行；没有为 nil。
        var previewScrolledLine: Double?
        /// 同一刻预览里最先看到的那一段从哪一行开始（大纲标「当前位置」用），和上一项一起记、一起清。
        var previewReadingLine: Int?
        /// 文稿载入完、编辑器接上以后要跳到的行，用过就清。
        var pendingJumpLine: Int?
        /// 整篇换过文字，预览还没照新的画：画好以后停回原来看着的那一段，用过就清。
        var previewKeepsPlace = false
        /// 大纲里收起了哪几个标题（`OutlineNode.key`）。
        var collapsedHeadings: Set<String> = []
    }
    @ObservationIgnored private var windows: [UUID: WindowState] = [:]
    /// 发给 `WindowState.editorAccessStamp` 的最后一个号，只增不减。
    @ObservationIgnored private var lastEditorAccessStamp = 0

    func liveTopLine(for windowID: UUID) -> Double {
        windows[windowID]?.liveTopLine ?? 0
    }

    func setLiveTopLine(_ line: Double, for windowID: UUID) {
        windows[windowID, default: WindowState()].liveTopLine = line
    }

    func previewScrolledLine(for windowID: UUID) -> Double? {
        windows[windowID]?.previewScrolledLine
    }

    /// 预览新建或换到这篇文稿时从哪一行开始（修复重构计划 2B）：这个窗口刚才在仅预览里滚到、跳到的那一行；没有就按这个窗口
    /// 编辑区停的那一行，编辑区还没建好时用它最近报过的顶行。只读：不新建编辑器、不改窗口的访问顺序。
    func previewStartLine(for windowID: UUID) -> Double {
        guard let window = windows[windowID] else { return 0 }
        if let line = window.previewScrolledLine { return line }
        if let controller = window.editor, controller.isViewLoaded, window.editorHasText {
            return controller.place ?? controller.currentTopLine
        }
        return window.liveTopLine
    }

    /// `reading` 不给就是 `line` 那一行：跳转时这一行正好在顶端。
    func setPreviewScrolledLine(_ line: Double?, reading: Int? = nil, for windowID: UUID) {
        if let line {
            windows[windowID, default: WindowState()].previewScrolledLine = line
            windows[windowID]?.previewReadingLine = reading ?? Int(line)
        } else {
            windows[windowID]?.previewScrolledLine = nil
            windows[windowID]?.previewReadingLine = nil
        }
    }

    /// 大纲里「当前位置」对应的 0 基源码行号。只显示预览时按预览滚到、跳到的地方，还没动过就和预览一样从编辑区接着算；
    /// 显示着编辑区时（并排也是，它和预览对着同一处）问编辑区；编辑区还没载入时用它最近报过的顶行。只读：不新建编辑器。
    /// 显示的是什么由标签页说了算：同一篇可以在一个标签页里编辑、另一个里预览，记过预览的行不等于正在看预览。
    func readingLine(for windowID: UUID, previewOnly: Bool) -> Int {
        guard let window = windows[windowID] else { return 0 }
        if previewOnly, let line = window.previewReadingLine { return line }
        if let controller = window.editor, controller.isViewLoaded, window.editorHasText { return controller.readingLine }
        return Int(window.liveTopLine)
    }

    func collapsedHeadings(for windowID: UUID) -> Set<String> {
        windows[windowID]?.collapsedHeadings ?? []
    }

    func setCollapsedHeadings(_ keys: Set<String>, for windowID: UUID) {
        windows[windowID, default: WindowState()].collapsedHeadings = keys
    }

    func setPreviewView(_ provider: (() -> UIView?)?, for windowID: UUID) {
        if let provider {
            windows[windowID, default: WindowState()].previewView = provider
        } else {
            windows[windowID]?.previewView = nil
        }
    }

    /// `isSideBySide`：预览此刻和编辑区并排着，编辑区滚时带它一起滚；只看预览时为假，只有跳转才滚它。
    func setPreviewScrollHandler(_ handler: ((Double) -> Void)?, isSideBySide: Bool, for windowID: UUID) {
        if let handler {
            windows[windowID, default: WindowState()].previewScrollHandler = handler
            windows[windowID]?.isSideBySide = isSideBySide
        } else {
            windows[windowID]?.previewScrollHandler = nil
        }
    }

    func setPreviewFlashHandler(_ handler: @escaping (Int) -> Void, for windowID: UUID) {
        windows[windowID, default: WindowState()].previewFlashHandler = handler
    }

    func registerWindowHandlers(
        for windowID: UUID,
        onOpenLink: @escaping (String, String, Bool?) -> Void,
        onShowToast: @escaping (String) -> Void,
        onSaveError: @escaping (SaveFailure) -> Void
    ) {
        windows[windowID, default: WindowState()].callbacks = WindowCallbacks(
            onOpenLink: onOpenLink,
            onShowToast: onShowToast,
            onSaveError: onSaveError
        )
    }

    /// 链接、提示、保存失败交给哪个窗口：指名的窗口登记过回调就给它；否则给最近取过编辑器的窗口；它也没登记，就随便给一个登记过的。
    /// 一个都没有返回 nil，调用方改用建会话时给的那几个回调。
    private func callbacks(preferring preferredWindowID: UUID?) -> WindowCallbacks? {
        if let preferredWindowID, let callbacks = windows[preferredWindowID]?.callbacks { return callbacks }
        if let topID = mostRecentEditorWindowID(), let callbacks = windows[topID]?.callbacks { return callbacks }
        return windows.values.lazy.compactMap(\.callbacks).first
    }

    private func notifyOpenLink(_ raw: String, from path: String, inNewTab: Bool?, preferredWindowID: UUID? = nil) {
        if let callbacks = callbacks(preferring: preferredWindowID) {
            callbacks.onOpenLink(raw, path, inNewTab)
        } else {
            onOpenLink(raw, path, inNewTab)
        }
    }

    func notifyShowToast(_ message: String, preferredWindowID: UUID? = nil) {
        if let callbacks = callbacks(preferring: preferredWindowID) {
            callbacks.onShowToast(message)
        } else {
            onShowToast(message)
        }
    }

    override func notifySaveError(_ message: String) {
        let failure = SaveFailure(path: logicalPath, sessionID: id, message: message)
        (callbacks(preferring: nil)?.onSaveError ?? onSaveError)(failure)
    }

    @ObservationIgnored private var isSyncingPeerController = false
    @ObservationIgnored private var fileAccess: SecurityScopedFileAccess?
    @ObservationIgnored private var defaultPreferences: EditorPreferences
    /// 打开链接：第二个参数是当前文稿最新逻辑路径，第三个参数指定在不在新标签页打开（nil 按设置）
    @ObservationIgnored private var onOpenLink: (String, String, Bool?) -> Void
    @ObservationIgnored private var onShowToast: (String) -> Void
    @ObservationIgnored private var onSaveError: (SaveFailure) -> Void
    /// 所在根文件夹的附件设置（按当前逻辑路径动态查询）。
    @ObservationIgnored private let assetFolderSetting: (String) -> AssetFolderSetting?
    /// 粘贴或拖入图片的保存格式（全局设置）。
    @ObservationIgnored private let imagePasteFormat: () -> ImagePasteFormat
    /// 动态读取当前磁盘上可能存在的 `.文件名.icloud` 占位符 URL（按当前逻辑路径查询）。
    @ObservationIgnored private let currentPlaceholderURL: (String) -> URL?
    /// 工作区索引层面是否判定该文件当前缺少本地内容（含实时 `NSMetadataQuery` 状态）。
    @ObservationIgnored private let isCloudOnlyInStore: (String) -> Bool
    /// 触发并等待 iCloud 按需下载到位（默认接入 `WorkspaceStore.ensureDownloaded` 以与文件树进度同步并去重）。
    @ObservationIgnored private let downloadCloudFile: ((String) async throws -> URL)?
    /// 串行化同一会话内的并发附件落盘（如同时粘贴多张截屏），避免同秒内竞态生成相同文件名或重复建目录。
    @ObservationIgnored private var pendingAttachmentSave: Task<Void, Never>?
    @ObservationIgnored private let cloudAccountCheck: (() -> ICloudAccountCheck)?
    /// 附件落盘前签发云端写入许可（冻结或换号时同步失效）。
    @ObservationIgnored private let cloudAttachmentPermitProvider: (() -> ICloudImportPermit?)?

    init(
        id: SessionID = SessionID(),
        logicalPath: String,
        fileURL: URL,
        placeholderURLProvider: ((String) -> URL?)? = nil,
        isCloudOnlyProvider: ((String) -> Bool)? = nil,
        downloadCloudFile: ((String) async throws -> URL)? = nil,
        cloudAccountCheck: (() -> ICloudAccountCheck)? = nil,
        cloudAttachmentPermitProvider: (() -> ICloudImportPermit?)? = nil,
        preferences: EditorPreferences,
        onOpenLink: @escaping (String, String, Bool?) -> Void,
        onShowToast: @escaping (String) -> Void,
        onSaveError: @escaping (SaveFailure) -> Void,
        assetFolderSetting: @escaping (String) -> AssetFolderSetting?,
        imagePasteFormat: @escaping () -> ImagePasteFormat = { .original },
        onFilesChanged: @escaping () -> Void
    ) {
        let initialDocument = MarkdownDocument(fileURL: fileURL, cloudDocument: WorkspacePath.isICloudContainerPath(logicalPath))
        self.document = initialDocument
        self.currentPlaceholderURL = placeholderURLProvider ?? { _ in nil }
        self.isCloudOnlyInStore = isCloudOnlyProvider ?? { _ in false }
        self.downloadCloudFile = downloadCloudFile
        self.cloudAccountCheck = cloudAccountCheck
        self.cloudAttachmentPermitProvider = cloudAttachmentPermitProvider
        self.defaultPreferences = preferences
        self.onOpenLink = onOpenLink
        self.onShowToast = onShowToast
        self.onSaveError = onSaveError
        self.assetFolderSetting = assetFolderSetting
        self.imagePasteFormat = imagePasteFormat
        self.fileAccess = SecurityScopedFileAccess(fileURL)
        super.init(
            id: id, logicalPath: logicalPath, document: initialDocument, files: CoordinatedSessionFiles(presenter: initialDocument),
            onFilesChanged: onFilesChanged
        )
        wireDocumentCallbacks(initialDocument)
        refreshCloudWriteGuard(on: initialDocument)
    }

    private func wireDocumentCallbacks(_ doc: MarkdownDocument) {
        doc.onAutosave = { [weak self, weak doc] in
            guard let self, let doc, self.document === doc, !isClosed, !isFrozen else { return false }
            return await flushSaveIfNeeded()
        }
        doc.onStateChanged = { [weak self, weak doc] state in
            guard let self, let doc, self.document === doc else { return }
            self.documentStateChanged(inConflict: state.contains(.inConflict), savingError: state.contains(.savingError))
        }
    }

    private func refreshCloudWriteGuard(on doc: MarkdownDocument) {
        guard doc.cloudDocument || WorkspacePath.isICloudContainerPath(logicalPath),
              let check = cloudAccountCheck?() else { return }
        doc.setCloudWriteGuard { check.isCurrent }
    }

    override func makeFreshDocument(at url: URL) -> (document: any SessionDocument, files: any SessionFileSystem)? {
        let fresh = MarkdownDocument(fileURL: url, cloudDocument: WorkspacePath.isICloudContainerPath(logicalPath))
        wireDocumentCallbacks(fresh)
        refreshCloudWriteGuard(on: fresh)
        return (fresh, CoordinatedSessionFiles(presenter: fresh))
    }

    override func didReplaceDocumentBacking(_ newDocument: any SessionDocument) {
        guard let fresh = newDocument as? MarkdownDocument else { return }
        document.onAutosave = nil
        document.onStateChanged = nil
        document = fresh
        fileAccess = SecurityScopedFileAccess(fresh.fileURL)
        conflictVersions = []
        refreshCloudWriteGuard(on: fresh)
    }

    override func moveAccess(to url: URL) {
        fileAccess = SecurityScopedFileAccess(url)
    }

    override func releaseResources() {
        fileAccess = nil
        releaseAllEditorControllers()
    }

    override var hasPendingAttachments: Bool { windowEditors.contains { $0.editor.hasPendingAttachments } }

    /// 等到链接也进了正文，不只是文件存好。
    override func waitForAttachments() async {
        repeat {
            await pendingAttachmentSave?.value
            for (_, editor) in windowEditors { await editor.waitForPendingAttachments() }
        } while hasPendingAttachments
    }

    override func readConflictVersions() -> Bool {
        conflictVersions = document.unresolvedConflictVersions()
        return !conflictVersions.isEmpty
    }

    override func requestCloudUpdate() {
        let url = originalURL
        Task.detached(priority: .utility) {
            ICloudSyncService.triggerDownloadIfNeeded(at: url, placeholderURL: nil)
        }
    }

    override func downloadBeforeOpening() -> Task<URL, Error>? {
        let currentPath = logicalPath
        let placeholder = currentPlaceholderURL(currentPath)
        let diskAvailability = ICloudSyncService.diskAvailability(forLogicalURL: fileURL, placeholderURL: placeholder)
        let needsICloudDownload = placeholder != nil
            || diskAvailability.isMissingLocalContent
            || isCloudOnlyInStore(currentPath)
        if needsICloudDownload {
            return Task { [fileURL, placeholder, downloadCloudFile, currentPath] in
                if let downloadCloudFile {
                    return try await downloadCloudFile(currentPath)
                }
                return try await ICloudSyncService.ensureDownloaded(at: fileURL, placeholderURL: placeholder)
            }
        } else if diskAvailability.canRequestDownload {
            // 若本地是旧版缓存（.downloaded），非阻塞催促系统拉取云端更新
            ICloudSyncService.triggerDownloadIfNeeded(at: fileURL, placeholderURL: nil)
        }
        return nil
    }

    override func isCancelledDownload(_ error: Error) -> Bool {
        if let dl = error as? ICloudDownloadError, case .cancelled = dl { return true }
        return error is CancellationError
    }

    override func editorText() -> String? {
        if let topID = mostRecentEditorWindowID(),
           let window = windows[topID],
           let top = window.editor,
           window.editorHasText,
           top.isViewLoaded
        {
            return top.currentText
        }
        return nil
    }

    override func updateEditors(resignKeyboard: Bool) {
        for (_, controller) in windowEditors {
            controller.setEditable(canEdit, resignsFirstResponderIfDisabled: resignKeyboard)
        }
    }

    override func loadEditors(_ loaded: String, snapshot: SavedViewportSnapshot?) {
        for (windowID, controller) in windowEditors {
            if let jumpLine = load(loaded, into: controller, windowID: windowID, snapshot: snapshot) {
                scrollPreview(toLine: Double(jumpLine), windowID: windowID)
            }
        }
    }

    /// 给编辑器装上正文，停到 `snapshot` 记的地方。有等着跳去的行（从搜索结果打开）就去那一行，并返回它。
    @discardableResult
    private func load(_ text: String, into controller: EditorViewController, windowID: UUID, snapshot: SavedViewportSnapshot?) -> Int? {
        controller.loadDocumentText(
            text,
            restoreCaret: snapshot?.caretOffset,
            restoreScrollY: snapshot.map { CGFloat($0.scrollY) },
            restoreTopLine: snapshot?.topLine
        )
        controller.setEditable(canEdit)
        windows[windowID]?.editorHasText = true
        guard let jumpLine = takePendingJumpLine(for: windowID) else {
            if previewScrolledLine(for: windowID) == nil, let line = snapshot?.previewLine {
                let reading = LineIndex(text: text).firstLineWithText(from: Int(line), in: text as NSString)
                setPreviewScrolledLine(line, reading: reading, for: windowID)
            }
            return nil
        }
        controller.scrollToZeroBasedLine(jumpLine)
        return jumpLine
    }

    override func replaceInEditors(_ newText: String, edit: TextEdit?) {
        let editors = windowEditors, oldText = editors.first?.editor.currentText
        // 预览此刻停在哪儿，要赶在编辑器换掉文字之前记
        let previews = windows.keys.filter { windows[$0]?.previewScrollHandler != nil }.map { (id: $0, line: previewStartLine(for: $0)) }
        let primaryID = mostRecentEditorWindowID(havingEditor: true) ?? editors.first?.windowID
        // 别的窗口正在组字的话，换文字前要先提交，那一下会报成它在打字，把还没换的全文又交回来，盖掉已经换好的
        isSyncingPeerController = true
        editors.first { $0.windowID == primaryID }?.editor.applyBatchReplacementPreservingUndo(newText, edit: edit)
        for (windowID, controller) in editors where windowID != primaryID {
            controller.syncTextFromPeerWindow(newText, edit: edit)
        }
        isSyncingPeerController = false

        guard let oldText else { return }
        let follower = PlaceFollower(from: oldText, to: newText, edit: edit)
        for id in Array(windows.keys) {
            guard let line = windows[id]?.previewScrolledLine else { continue }
            let reading = windows[id]?.previewReadingLine ?? Int(line)
            setPreviewScrolledLine(follower.line(line), reading: Int(follower.line(Double(reading))), for: id)
        }
        // 网页重画以后按像素停着，上面少了几段就会落到别的段落，等它画好再滚过去。改在下面的不用动
        for (id, line) in previews where follower.line(line) != line { windows[id]?.previewKeepsPlace = true }
    }

    /// 预览照新的文字重画时问一次：要停在哪一行。平时为 nil，网页自己停在原处。
    func takePreviewLineAfterReplacement(for windowID: UUID) -> Double? {
        guard windows[windowID]?.previewKeepsPlace == true else { return nil }
        windows[windowID]?.previewKeepsPlace = false
        return previewStartLine(for: windowID)
    }

    override func reloadEditors(_ text: String) {
        isSyncingPeerController = true
        for (_, controller) in windowEditors {
            controller.reloadExternalText(text)
            controller.setEditable(canEdit)
        }
        isSyncingPeerController = false
    }

    private func handleUserTextEdit(from windowID: UUID, controller: EditorViewController) {
        guard !isSyncingPeerController, !isClosed else { return }
        let latest = controller.currentText
        userEdited(latest) {
            // 同步到同一篇文稿在其他窗口里打开的编辑器
            let editors = windowEditors
            if editors.count > 1 {
                isSyncingPeerController = true
                for (peerID, peer) in editors where peerID != windowID {
                    peer.syncTextFromPeerWindow(latest)
                }
                isSyncingPeerController = false
            }
        }
    }

    // MARK: - 各窗口的编辑器

    /// 这一篇的编辑器用的偏好：行号单独设过就照这一篇的，别的照设置。
    func editorPreferences(basedOn settings: EditorPreferences) -> EditorPreferences {
        var own = settings
        own.showsLineNumbers = showsLineNumbers ?? settings.showsLineNumbers
        return own
    }

    /// 为指定窗口获取或创建独立保活的 EditorViewController（杜绝跨窗口争抢父控制器）。`preferences`传设置里的那一份。
    func editorController(
        for windowID: UUID,
        preferences: EditorPreferences,
        onScrollChromeUpdate: ((ScrollChromeSample) -> Void)? = nil
    ) -> EditorViewController {
        defaultPreferences = preferences
        let preferences = editorPreferences(basedOn: preferences)
        noteEditorAccess(by: windowID)

        if let existing = existingEditorController(for: windowID) {
            existing.updatePreferences(preferences)
            if let onScrollChromeUpdate {
                existing.onScrollChromeUpdate = onScrollChromeUpdate
            }
            if isLoaded {
                if windows[windowID]?.editorHasText != true {
                    load(activeText, into: existing, windowID: windowID, snapshot: pendingSnapshot)
                }
                if let jumpLine = takePendingJumpLine(for: windowID) {
                    existing.scrollToZeroBasedLine(jumpLine)
                }
            }
            return existing
        }

        let controller = EditorViewController(preferences: preferences)
        controller.onUserTextEdit = { [weak self, weak controller] in
            guard let self, let controller else { return }
            // 在编辑区打字：由编辑区带预览滚
            self.windows[windowID]?.scrollSync.userDidInteract(with: .editor)
            self.handleUserTextEdit(from: windowID, controller: controller)
        }
        controller.onUserInteraction = { [weak self] in
            self?.windows[windowID]?.scrollSync.userDidInteract(with: .editor)
        }
        controller.onOpenLink = { [weak self] raw, inNewTab in
            guard let self else { return }
            self.notifyOpenLink(raw, from: self.logicalPath, inNewTab: inNewTab, preferredWindowID: windowID)
        }
        controller.onShowToast = { [weak self] msg in
            self?.notifyShowToast(msg, preferredWindowID: windowID)
        }
        controller.onSaveAttachment = { [weak self] source, suggestedName, kind in
            await self?.saveAttachment(fileAt: source, suggestedName: suggestedName, kind: kind, preferredWindowID: windowID)
        }
        controller.imagePasteFormat = { [weak self] in
            self?.imagePasteFormat() ?? .original
        }
        controller.onTopLineChanged = { [weak self] line in
            guard let self else { return }
            self.windows[windowID]?.liveTopLine = line
            // 并排、编辑区领头时带预览走；编辑区是被预览带着滚的时候，这里不回传
            if self.windows[windowID]?.isSideBySide == true,
               let target = self.windows[windowID]?.scrollSync.topLineDidChange(line, on: .editor) {
                self.scrollPreview(toLine: target, windowID: windowID)
            }
        }
        controller.onScrollChromeUpdate = onScrollChromeUpdate

        windows[windowID, default: WindowState()].editor = controller
        if isLoaded { load(activeText, into: controller, windowID: windowID, snapshot: pendingSnapshot) }
        return controller
    }

    func existingEditorController(for windowID: UUID) -> EditorViewController? {
        windows[windowID]?.editor
    }

    // MARK: 并排时的双向滚动（按 windowID 隔离，避免多窗口同开一篇文稿互相抢滚）

    /// 用户开始拖动预览：从这时起由预览带编辑区滚。
    func previewUserDidInteract(windowID: UUID) {
        windows[windowID, default: WindowState()].scrollSync.userDidInteract(with: .preview)
    }

    /// 并排时预览报来它顶端的源码行号：预览领头就让这个窗口的编辑区跟过去。
    func previewTopLineDidChange(_ line: Double, windowID: UUID) {
        let target = windows[windowID, default: WindowState()].scrollSync.topLineDidChange(line, on: .preview)
        guard let target else { return }
        windows[windowID]?.liveTopLine = target
        existingEditorController(for: windowID)?.syncScroll(toTopLine: target)
    }

    /// 进入并排时由编辑区领头（人是从编辑区点开预览的）。
    func resetScrollSync(for windowID: UUID) {
        windows[windowID, default: WindowState()].scrollSync = ScrollSyncLogic()
    }

    /// 直接触发指定窗口的预览滚动（大纲跳转、并排对齐等）。
    func scrollPreview(toLine line: Double, windowID: UUID) {
        // 先取出来再调：预览滚动以后会回报位置，那时还要读写这个窗口的状态
        let handler = windows[windowID]?.previewScrollHandler
        handler?(line)
    }

    /// 从大纲跳到的标题在预览里弹一下。
    func flashPreviewHeading(atLine line: Int, windowID: UUID) {
        let handler = windows[windowID]?.previewFlashHandler
        handler?(line)
    }

    func setPendingJumpLine(_ zeroBasedLine: Int, windowID: UUID) {
        let line = max(0, zeroBasedLine)
        windows[windowID, default: WindowState()].pendingJumpLine = line
        windows[windowID]?.liveTopLine = Double(line)
    }

    /// 取走这个窗口要跳到的行（只用一次）。
    private func takePendingJumpLine(for windowID: UUID) -> Int? {
        guard let line = windows[windowID]?.pendingJumpLine else { return nil }
        windows[windowID]?.pendingJumpLine = nil
        return line
    }

    func updatePreferences(_ preferences: EditorPreferences) {
        defaultPreferences = preferences
        let own = editorPreferences(basedOn: preferences)
        for (_, controller) in windowEditors {
            controller.updatePreferences(own)
        }
    }

    override func lineNumbersDidChange() { updatePreferences(defaultPreferences) }

    /// 这个窗口不再展示这篇文稿：拆掉它的编辑器，它在这篇文稿上记的东西整份丢掉。
    override func releaseEditorController(for windowID: UUID) {
        if let controller = windows[windowID]?.editor {
            // 正文可能先于变化通知到达。拆之前先让这个编辑器把排着的变化交给会话（记版本、同步其他窗口），
            // 再取最后的输入；有新版本就立即补写备份，窗口注销前写下的那份可能还是旧文。
            if isLoaded, !isClosed {
                let revision = mutationRevision
                controller.flushPendingTextChange()
                _ = latestTextSnapshot()
                if mutationRevision != revision { backUpNow() }
                keepPlace(viewportSnapshot(for: windowID))
            }
            windows[windowID]?.editor = nil
            controller.teardown()
        }
        windows.removeValue(forKey: windowID)
    }

    /// 只留还开着的窗口，其余窗口在这篇文稿上的状态全部释放。
    override func releaseEditorControllers(notIn activeWindowIDs: Set<UUID>) {
        let stale = windows.keys.filter { !activeWindowIDs.contains($0) }
        for id in stale {
            releaseEditorController(for: id)
        }
    }

    func releaseAllEditorControllers() {
        for (_, controller) in windowEditors {
            controller.teardown()
        }
        // 先换成空表，旧表出了这个函数才销毁：编辑器和各个回调销毁的时候，这张表不在修改当中
        let released = windows
        windows = [:]
        withExtendedLifetime(released) {}
    }

    /// 记下这个窗口刚取了编辑器：它成为「最近用过的窗口」。
    private func noteEditorAccess(by windowID: UUID) {
        lastEditorAccessStamp += 1
        windows[windowID, default: WindowState()].editorAccessStamp = lastEditorAccessStamp
    }

    /// 最近取过编辑器的窗口：没指名时提示交给它，会话认的「此刻的文字」、默认的光标位置和截图也取它的编辑器。
    /// `havingEditor` 为真时只在编辑器还在的窗口里找（编辑器正在拆的那一刻，窗口还在、编辑器已经摘下）。
    private func mostRecentEditorWindowID(havingEditor: Bool = false) -> UUID? {
        var latest: (windowID: UUID, stamp: Int)?
        for (windowID, state) in windows {
            guard let stamp = state.editorAccessStamp, !havingEditor || state.editor != nil else { continue }
            if latest.map({ stamp > $0.stamp }) ?? true {
                latest = (windowID, stamp)
            }
        }
        return latest?.windowID
    }

    /// 各窗口现有的编辑器。返回的是这一刻的一份：遍历途中编辑器回报位置、改这些窗口的状态，不影响遍历。
    private var windowEditors: [(windowID: UUID, editor: EditorViewController)] {
        windows.compactMap { windowID, state in state.editor.map { (windowID, $0) } }
    }

    // MARK: - 画面与视口

    /// 这一页在这个窗口里的内容视图，从左到右。并排时少了哪一半都不算。
    func pageViews(display: DocDisplay, windowID: UUID) -> [UIView]? {
        let editor = existingEditorController(for: windowID)?.viewIfLoaded
        // 先取出来再调：回调会回来读这张表
        let previewView = windows[windowID]?.previewView
        switch display {
        case .edit: return editor.map { [$0] }
        case .preview: return previewView?().map { [$0] }
        case .split:
            guard let editor, let preview = previewView?() else { return nil }
            return [editor, preview]
        }
    }

    /// 这一页在这个窗口里滚到哪儿了。只读现成的数，不为它排版；两次读到的一样，画出来的位置就一样。
    /// 编辑区按行号记，不按点数：文稿页和它的并排预览标签页共用一个编辑区，变成半宽、标签条出来，点数就变了，停的还是那一行。
    /// 预览没滚过时从编辑区那里开始（`previewStartLine`），所以这时记编辑区的。
    func scrollPlace(display: DocDisplay, windowID: UUID) -> [Double] {
        let editor = existingEditorController(for: windowID).flatMap { $0.isViewLoaded ? $0.place : nil } ?? 0
        let line = previewScrolledLine(for: windowID)
        switch display {
        case .edit: return [editor]
        case .preview: return [line ?? editor]
        case .split: return [editor, line ?? -1]
        }
    }

    override func viewportSnapshot(for windowID: UUID? = nil) -> SavedViewportSnapshot {
        let targetID = windowID ?? mostRecentEditorWindowID()
        guard let id = targetID, windows[id]?.editorHasText == true, let controller = existingEditorController(for: id) else {
            return pendingSnapshot ?? SavedViewportSnapshot(caretOffset: 0, scrollY: 0)
        }
        return SavedViewportSnapshot(
            caretOffset: controller.currentSelection.location,
            scrollY: Double(controller.currentScrollDistanceFromTop),
            topLine: controller.place,
            previewLine: previewScrolledLine(for: id)
        )
    }

    // MARK: - 附件

    /// 把粘贴或拖入的原件（粘贴模块拷在临时目录里的那份）挪进附件文件夹，返回插进文稿的相对路径和存下来的文件名。
    /// 有原文件名就沿用，重名时加序号（`MarkdownCore.AttachmentMarkup.fileName`）。附件文件夹的位置和名字按所在根文件夹的设置
    /// （`MarkdownCore.AssetFolderRules`）：逻辑路径少一段，磁盘上就往上一级。没存成返回 nil，那时已经告诉用户原因。
    private func saveAttachment(
        fileAt source: URL,
        suggestedName: String?,
        kind: AttachmentMarkup.Kind,
        preferredWindowID: UUID? = nil
    ) async -> SavedAttachment? {
        let refusedMessage = ClipboardModule.refusedMessage(for: kind)
        // 核对原件在不在期间照常输入，但不往可能已被删掉的文件夹里新建附件文件夹。
        guard canEdit, !isCheckingExternalRemoval else {
            notifyShowToast(refusedMessage, preferredWindowID: preferredWindowID)
            return nil
        }
        let failureMessage = "无法将附件保存到文件夹，请检查写入权限和可用空间。"
        guard let setting = assetFolderSetting(logicalPath) else {
            notifyShowToast(failureMessage, preferredWindowID: preferredWindowID)
            return nil
        }
        let isRootLooseDoc = WorkspacePath.parent(of: self.logicalPath).isEmpty
        let preferredFolderName = AssetFolderRules.validatedFolderName(
            setting.folderName,
            forbiddingReservedRootNames: isRootLooseDoc
        ) ?? AssetFolderRules.defaultFolderName
        let documentFolder = originalURL.deletingLastPathComponent()
        let logicalPath = self.logicalPath
        let stamp = FileNameTimestamp.compact(clock.now)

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
            case cancelled
            case failed
        }

        let previousSave = pendingAttachmentSave
        let saveTask = Task<AttachmentSaveOutcome, Never> {
            await previousSave?.value
            guard self.canEdit, !self.isCheckingExternalRemoval else { return .cancelled }
            let doc = self.document
            let isCloud = WorkspacePath.isICloudContainerPath(logicalPath) || doc.cloudDocument
            let cloudPermit: ICloudImportPermit?
            if isCloud, let permitProvider = self.cloudAttachmentPermitProvider {
                guard let permit = permitProvider() else { return .cancelled }
                cloudPermit = permit
            } else {
                cloudPermit = nil
            }
            let docWriteCheck = doc.backgroundWriteCheck
            let permitsWrite: @Sendable () -> Bool = {
                docWriteCheck() && cloudPermit?.isCurrent != false
            }
            guard permitsWrite() else { return .cancelled }
            @Sendable func ancestorDirectory(levelsUp: Int) -> URL {
                var folder = documentFolder
                for _ in 0..<levelsUp { folder = folder.deletingLastPathComponent() }
                return folder
            }
            let choice = await FileCoordination.offPool {
                AssetFolderRules.chooseFolder(
                    documentPath: logicalPath,
                    placement: setting.placement,
                    preferredName: preferredFolderName
                ) { level in
                    WorkspaceStore.existingSubdirectoryName(in: ancestorDirectory(levelsUp: level), matching: preferredFolderName)
                }
            }
            // 大小写判重、建目录和落盘在同一次协调（父目录）里做完，中间别的写入者进不来。
            let outcome = try? await FileCoordination.coordinate(
                [.writing(ancestorDirectory(levelsUp: choice.levelsUp), .forMerging)], cancellable: false
            ) { grant -> AttachmentSaveOutcome in
                // 等协调的时候可能已冻结、换号或断开：建目录和写文件前必须再次复核。
                guard permitsWrite() else { return .cancelled }
                let coordinatedParent = grant.urls[0]
                let fm = FileManager.default
                let targetFolderName: String
                if let existing = WorkspaceStore.uncoordinatedConflictingEntryName(in: coordinatedParent, matching: choice.folderName) {
                    let existingURL = coordinatedParent.appending(path: existing)
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: existingURL.path, isDirectory: &isDir), isDir.boolValue else {
                        return .blockedBySameNameFile(existing)
                    }
                    targetFolderName = existing
                } else {
                    guard permitsWrite() else { return .cancelled }
                    targetFolderName = choice.folderName
                    let newDir = coordinatedParent.appending(path: targetFolderName, directoryHint: .isDirectory)
                    // 不连上级一起建：等的时候整个文件夹被挪走了的话，会在原址又造一个只有附件的文件夹
                    guard (try? fm.createDirectory(at: newDir, withIntermediateDirectories: false)) != nil else { return .failed }
                }
                guard permitsWrite() else { return .cancelled }
                let directory = coordinatedParent.appending(path: targetFolderName, directoryHint: .isDirectory)
                let fileName = WorkspaceStore.uniqueFileNameUnCoordinated(
                    in: directory, base: name.base, ext: name.ext.isEmpty ? "" : ".\(name.ext)", separator: "-"
                )
                let item = UnfinishedItem(in: directory)
                defer { item.discard() }
                // 优先直接挪过去（视频可能很大）；跨卷、外接盘或第三方 FileProvider 拒绝 moveItem 时回退 copyItem
                guard (try? fm.moveItem(at: source, to: item.url)) != nil
                    || (try? fm.copyItem(at: source, to: item.url)) != nil,
                    (try? item.finish(as: fileName)) != nil
                else { return .failed }
                return .saved(SavedAttachment(
                    linkPath: AssetFolderRules.linkPath(levelsUp: choice.levelsUp, folderName: targetFolderName, fileName: fileName),
                    fileName: fileName
                ))
            }
            return outcome ?? .failed
        }
        pendingAttachmentSave = Task { _ = await saveTask.value }
        let outcome = await saveTask.value

        switch outcome {
        case .saved(let saved):
            // 这时不能编辑了也照实交回去，由粘贴模块告诉用户链接没插进去
            onFilesChanged()
            return saved
        case .blockedBySameNameFile(let folderName):
            notifyShowToast("无法创建附件文件夹“\(folderName)”，同目录下已有同名文件。", preferredWindowID: preferredWindowID)
            return nil
        case .cancelled:
            notifyShowToast(refusedMessage, preferredWindowID: preferredWindowID)
            return nil
        case .failed:
            notifyShowToast(failureMessage, preferredWindowID: preferredWindowID)
            return nil
        }
    }
}

/// 把不是 Sendable 的引用（当文件协调者用的 `MarkdownDocument`、`NSFileVersion`）带进后台任务。只在后台读它、交给系统接口用。
nonisolated struct SendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
