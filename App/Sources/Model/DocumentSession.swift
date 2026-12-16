// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文稿会话（ADR-007 / ADR-012）：
//   · 每个打开的文件唯一对应一个 DocumentSession，持有单个 UIDocument；
//   · 按 windowID 维护各自独立的保活 EditorViewController（彻底杜绝多窗口互抢子控制器与键盘）；
//   · 仅在保存有变化的 Markdown 时归一化磁盘上的尾空行；
//   · 非 UTF-8 / 有损解码文件默认只读，需用户确认转为 UTF-8 后才允许写盘；
//   · 外部冲突期间锁死写盘并支持 NSFileVersion 版本选择与冲突副本留存。
//
// 会话的状态（存储属性）全部在这个文件里；除了冲突标记 `hasExternalConflict`，也只在这个文件里改。另外两个文件：
//   · DocumentSession+Conflict.swift：三个冲突处理入口的流程和冲突副本的读写；
//   · DocumentSessionPool.swift：按路径索引会话的保活池。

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

    /// 这个会话打开的是不是 `url` 那个文件（会话池用：同一个逻辑路径后来指向了别的原件时，旧会话不能借出去）。
    func matchesFile(at url: URL) -> Bool {
        if fileURL == url { return true }
        return WorkspaceStore.sameFile(fileURL, url)
    }

    /// 会话池按逻辑路径找会话时认不认 `url`：打开的就是那个文件（`matchesFile(at:)`）；或者它刚在「文件」App 里被改名、
    /// 移走，还没迁到新路径，`url` 是它搬走之前的地址（`addressBeforeExternalMove`，修复重构计划 3E-6 第 3 件）。
    /// 这一小段里旧路径又被别的文件占了也认，不专门处理。
    func matchesFileOrAddressBeforeMove(at url: URL) -> Bool {
        if matchesFile(at: url) { return true }
        guard let before = addressBeforeExternalMove else { return false }
        return before == url || WorkspaceStore.sameFile(before, url)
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
    /// 会话和原件断开的原因：原件写不回去了，会话只留着给用户另存一份或放弃（修复重构计划 1B、3E-6 第 1 件）。
    enum Detachment: Equatable {
        /// 原件在别处被删除（例如另一台设备删除了云端文稿），或者被移出了工作区。
        case deletedRemotely
        /// 有没存的改动时 iCloud 用不了了（容器连不上）；换了 Apple 账号、另存一份之前也先这样锁上。
        /// 之后 iCloud 恢复也不再接上：这期间原件可能已经被别的设备改过，接上就要和磁盘上的版本另判一次。
        case iCloudUnavailable
    }
    /// 和原件断开的原因，没有断开为 nil。一旦断开就不再接上：写盘永久锁住、不再自动保存，
    /// 编辑器停在用户最后看到的样子，离开时没存的改动由用户选另存或放弃（`detach(_:)`）。
    private(set) var detachment: Detachment? {
        didSet { updateWriteGateAndEditableState() }
    }
    /// 和原件断开了（原件在别处被删、iCloud 用不了），见 `detachment`。
    var isDetached: Bool { detachment != nil }
    /// 在「文件」App 里（或另一台设备上）被改名、移走以后、迁到新路径之前，它搬走之前的地址；别的时候为 nil。
    /// 迁移要等重新扫描完工作区（`SharedAppStore.handleExternalDocumentMove`），这一小段里标签页还按旧路径找会话：
    /// 会话池按这个地址接着认它（`matchesFileOrAddressBeforeMove(at:)`），重新扫描完、索引里已经没有旧路径时窗口也照样取回它
    /// （`WindowModel.documentSession(for:)`），文稿页不闪、预览不重建（修复重构计划 3E-6 第 3 件）。
    /// 重新扫描完、文件列表里已经有新路径时，按新路径找也借出它（索引里新路径对着的就是它现在打开的文件），
    /// 不另开一个会话（`DocumentSessionPool.existingSession(for:)`，3E-6 补）。
    /// 这次移动处理完（迁到新路径、还在原路径、判成删除，`finishExternalMove()`）、和原件断开、关掉时清掉。
    /// 迁完之前又搬了一次的，留最早的那个：迁完之前逻辑路径一直是旧的，旧路径在索引里对着的就是它。
    /// 这时前一次的处理交给后一次，不清，到后一次处理完才清（3E-6 补）。
    private(set) var addressBeforeExternalMove: URL?
    /// 最近一次另存成副本的字（`saveCopyOfCurrentText(into:)` 存下了才记），没另存过为 nil。和原件断开了的会话
    /// 拿它判断改动留没留下（`hasUnkeptChanges`，修复重构计划 3E-6 补）。
    @ObservationIgnored private var latestCopy: DocumentSaveSnapshot?
    private(set) var conflictVersions: [NSFileVersion] = []
    /// 当前文稿是否允许预览加载远程媒体（默认禁止）。
    var allowRemoteMedia = false
    var remoteMediaCount = 0
    var lastSaveError: String?

    /// 链接、提示、保存失败交给哪个窗口处理（多窗口同开同一文稿时，关闭先开的窗口不影响其余窗口的链接、提示与保存错误通知）。
    private struct WindowCallbacks {
        let onOpenLink: (String, String, Bool?) -> Void
        let onShowToast: (String) -> Void
        let onSaveError: (String) -> Void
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
        /// 截这个窗口的预览画面；预览接上才有。
        var previewSnapshotProvider: ((TabSnapshotQuality) -> TabContentSnapshot?)?
        /// 并排时编辑区和预览谁带谁滚。
        var scrollSync = ScrollSyncLogic()
        /// 编辑区最近的顶行（0 基源码行号，带小数）。
        var liveTopLine: Double = 0
        /// 仅预览时预览自己滚到的行；没有为 nil。
        var previewScrolledLine: Double?
        /// 文稿载入完、编辑器接上以后要跳到的行，用过就清。
        var pendingJumpLine: Int?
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

    /// 预览新建或换到这篇文稿时从哪一行开始（修复重构计划 2B）：这个窗口刚才在仅预览里滚到的那一行；没有就按这个窗口
    /// 编辑区此刻的顶行，编辑区还没建好或没排版时用它最近报过的顶行。只读：不新建编辑器、不改窗口的访问顺序。
    func previewStartLine(for windowID: UUID) -> Double {
        guard let window = windows[windowID] else { return 0 }
        if let line = window.previewScrolledLine { return line }
        if let controller = window.editor, controller.isViewLoaded, window.editorHasText {
            return controller.currentTopLine
        }
        return window.liveTopLine
    }

    func setPreviewScrolledLine(_ line: Double?, for windowID: UUID) {
        if let line {
            windows[windowID, default: WindowState()].previewScrolledLine = line
        } else {
            windows[windowID]?.previewScrolledLine = nil
        }
    }

    func setPreviewSnapshotProvider(
        _ provider: ((TabSnapshotQuality) -> TabContentSnapshot?)?,
        for windowID: UUID
    ) {
        if let provider {
            windows[windowID, default: WindowState()].previewSnapshotProvider = provider
        } else {
            windows[windowID]?.previewSnapshotProvider = nil
        }
    }

    func setPreviewScrollHandler(_ handler: ((Double) -> Void)?, for windowID: UUID) {
        if let handler {
            windows[windowID, default: WindowState()].previewScrollHandler = handler
        } else {
            windows[windowID]?.previewScrollHandler = nil
        }
    }

    func registerWindowHandlers(
        for windowID: UUID,
        onOpenLink: @escaping (String, String, Bool?) -> Void,
        onShowToast: @escaping (String) -> Void,
        onSaveError: @escaping (String) -> Void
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

    private func notifySaveError(_ message: String) {
        if let callbacks = callbacks(preferring: nil) {
            callbacks.onSaveError(message)
        } else {
            onSaveError(message)
        }
    }

    @ObservationIgnored private var activeText: String = ""
    @ObservationIgnored private var isSyncingPeerController = false
    @ObservationIgnored private var knownDiskModificationDate: Date?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored private var openingTask: Task<Void, Never>?
    @ObservationIgnored private var downloadTask: Task<URL, Error>?
    /// 在途的异步任务和它的身份：任务收尾时只清自己登记的那一笔，不会把后来登记的清掉。
    private struct InFlightTask<Value: Sendable> {
        let id: UUID
        let task: Task<Value, Never>
    }
    /// 正在进行的那一笔保存。同一时刻最多一笔（`flushSaveIfNeeded`）。
    @ObservationIgnored private var savingTask: InFlightTask<Bool>?
    /// 正在进行的那一轮磁盘比对。同一时刻最多一轮（`checkDiskForChanges`）。
    @ObservationIgnored private var diskCheckTask: InFlightTask<Void>?
    /// 文字每被改一次就同步加一（键入、整篇换文字、确认转成 UTF-8）。读盘、revert 这些异步操作回来后靠它看期间有没有新输入；
    /// 不能用 `textRevision`：键入时它要等 260 毫秒防抖才变，这段时间里的输入会漏掉。
    @ObservationIgnored private(set) var mutationRevision = 0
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
    @ObservationIgnored let onFilesChanged: () -> Void
    /// 动态读取当前磁盘上可能存在的 `.文件名.icloud` 占位符 URL（支持外部移动后仍按最新逻辑路径查询）。
    @ObservationIgnored private let currentPlaceholderURL: (String) -> URL?
    /// 工作区索引层面是否判定该文件当前缺少本地内容（含实时 `NSMetadataQuery` 状态）。
    @ObservationIgnored private let isCloudOnlyInStore: (String) -> Bool
    /// 触发并等待 iCloud 按需下载到位（默认接入 `WorkspaceStore.ensureDownloaded` 以与文件树进度同步并去重）。
    @ObservationIgnored private let downloadCloudFile: ((String) async throws -> URL)?
    /// 串行化同一会话内的并发附件落盘（如同时粘贴多张截屏），避免同秒内竞态生成相同文件名或重复建目录。
    @ObservationIgnored private var pendingAttachmentSave: Task<Void, Never>?
    /// 防止连点冲突横幅按钮并发重入冲突解决流程；解决期间保持编辑器禁编，避免写盘中途被重锁或夹杂新输入。
    @ObservationIgnored private var isResolvingConflict = false {
        didSet { updateWriteGateAndEditableState() }
    }
    /// 冲突处理里调用 revert 期间为 true：UIDocument 重读到的内容记进 `revertReadContents`，由冲突处理自己决定怎么用。
    /// 这时冲突标记还没清，照常交给 `handleExternalReload` 会被它的守卫挡掉（修复重构计划 2B）。
    @ObservationIgnored private var isCapturingRevertRead = false
    @ObservationIgnored private var revertReadContents: MarkdownDocument.DecodedTextResult?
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
            // 正在执行冲突解决写盘期间（旧 NSFileVersion 尚未移除）忽略 .inConflict 状态抖动，防止中途重锁写盘闸门
            if state.contains(.inConflict), !self.isResolvingConflict {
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

        self.document.onPresentedItemDidMove = { [weak self] oldURL, newURL in
            guard let self else { return }
            let pathComponents = newURL.pathComponents
            if pathComponents.contains(".Trash")
                || pathComponents.contains(".Trashes")
                || pathComponents.contains("Recently Deleted")
            {
                // 「文件」App 删文件经常走移入废纸篓（presentedItemDidMove）而非删除回调，按远端删除锁死写盘
                self.markDeletedRemotely()
                self.onFilesChanged()
                return
            }
            self.fileAccess = SecurityScopedFileAccess(newURL)
            self.knownDiskModificationDate = self.currentDiskModificationDate()
            if let handler = self.onDidMoveExternally {
                // 上层要等重新扫描完工作区才迁到新路径，这之前按旧路径也要找得到这个会话（修复重构计划 3E-6 第 3 件）
                self.noteMovedExternally(from: oldURL)
                handler(self.logicalPath, newURL)
            } else {
                self.onFilesChanged()
            }
        }

        self.document.onPresentedItemWillBeDeleted = { [weak self] in
            guard let self else { return }
            self.markDeletedRemotely()
            self.onFilesChanged()
        }

        self.document.onEditingDisabledChanged = { [weak self] disabled in
            self?.isSystemEditingDisabled = disabled
        }

        self.document.onDidSaveToDisk = { [weak self] in
            self?.noteDocumentDidSave()
        }
    }

    var currentText: String {
        isLoaded ? latestTextSnapshot() : document.text
    }

    /// 编辑器里此刻的文字：最近用过的那个窗口的编辑器建好了就从它那里取，顺手记进 `activeText`。
    func latestTextSnapshot() -> String {
        if let topID = mostRecentEditorWindowID(),
           let window = windows[topID],
           let top = window.editor,
           window.editorHasText,
           top.isViewLoaded
        {
            activeText = top.currentText
        }
        return activeText
    }

    // MARK: - 各窗口的编辑器

    /// 为指定窗口获取或创建独立保活的 EditorViewController（杜绝跨窗口争抢父控制器）。
    func editorController(
        for windowID: UUID,
        preferences: EditorPreferences,
        onScrollChromeUpdate: ((ScrollChromeSample) -> Void)? = nil
    ) -> EditorViewController {
        defaultPreferences = preferences
        noteEditorAccess(by: windowID)

        if let existing = existingEditorController(for: windowID) {
            existing.updatePreferences(preferences)
            if let onScrollChromeUpdate {
                existing.onScrollChromeUpdate = onScrollChromeUpdate
            }
            if isLoaded {
                if windows[windowID]?.editorHasText != true {
                    existing.loadDocumentText(
                        activeText,
                        restoreCaret: pendingSnapshot?.caretOffset,
                        restoreScrollY: pendingSnapshot.map { CGFloat($0.scrollY) }
                    )
                    existing.setEditable(canEdit)
                    windows[windowID]?.editorHasText = true
                }
                if let jumpLine = takePendingJumpLine(for: windowID) {
                    existing.scrollToZeroBasedLine(jumpLine, animated: false)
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
        controller.attachmentBlockedMessage = { [weak self] in
            self?.attachmentBlockedMessage
        }
        controller.imagePasteFormat = { [weak self] in
            self?.imagePasteFormat() ?? .original
        }
        controller.onTopLineChanged = { [weak self] line in
            guard let self else { return }
            self.windows[windowID]?.liveTopLine = line
            // 编辑区领头时带预览走；编辑区是被预览带着滚的时候，这里不回传
            if let target = self.windows[windowID]?.scrollSync.topLineDidChange(line, on: .editor) {
                self.scrollPreview(toLine: target, windowID: windowID)
            }
        }
        controller.onScrollChromeUpdate = onScrollChromeUpdate

        windows[windowID, default: WindowState()].editor = controller
        if isLoaded {
            controller.loadDocumentText(
                activeText,
                restoreCaret: pendingSnapshot?.caretOffset,
                restoreScrollY: pendingSnapshot.map { CGFloat($0.scrollY) }
            )
            controller.setEditable(canEdit)
            windows[windowID]?.editorHasText = true
            if let jumpLine = takePendingJumpLine(for: windowID) {
                controller.scrollToZeroBasedLine(jumpLine, animated: false)
            }
        }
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
        for (_, controller) in windowEditors {
            controller.updatePreferences(preferences)
        }
    }

    /// 这个窗口不再展示这篇文稿：拆掉它的编辑器，它在这篇文稿上记的东西整份丢掉。
    func releaseEditorController(for windowID: UUID) {
        // 先只摘下编辑器再拆，拆完才丢其余的：和收成一个结构体之前的先后一样
        if let controller = windows[windowID]?.editor {
            windows[windowID]?.editor = nil
            controller.teardown()
        }
        windows.removeValue(forKey: windowID)
    }

    /// 只留还开着的窗口，其余窗口在这篇文稿上的状态全部释放。
    func releaseEditorControllers(notIn activeWindowIDs: Set<UUID>) {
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

    // MARK: - 写盘闸门与能否编辑

    /// 和原件断开：永久锁死写盘、停掉排着的自动保存，保留横幅与「另存副本」（见 `detachment`）。
    /// 已经断开的不改原因，先到的为准。
    func detach(_ reason: Detachment) {
        guard detachment == nil else { return }
        document.lockWritesPermanently()
        detachment = reason
        autosaveTask?.cancel()
        // 断开了的会话按旧路径本来就认（`WindowModel.documentSession(for:)`），不再记着搬走之前的地址
        finishExternalMove()
    }

    /// 远端或外部把文稿删除、移出工作区时调用。
    func markDeletedRemotely() {
        detach(.deletedRemotely)
    }

    // MARK: - 在「文件」App 里被改名、移走

    /// 记下搬走之前的地址（见 `addressBeforeExternalMove`）。已经关掉、和原件断开了的不记：关掉的会话池不再借出去，
    /// 断开了的按旧路径本来就认。迁完之前又搬了一次的，留着最早的那个。
    private func noteMovedExternally(from oldURL: URL) {
        guard !isClosed, !isDetached, addressBeforeExternalMove == nil else { return }
        addressBeforeExternalMove = oldURL
    }

    /// 这次改名、移动处理完了（迁到了新路径、还在原路径，或者判成了删除；`SharedAppStore.handleExternalDocumentMove`）：
    /// 不再按搬走之前的地址认旧路径（修复重构计划 3E-6 第 3 件）。迁完之前又搬过一次、交给后一次处理的那一次不调（3E-6 补）。
    func finishExternalMove() {
        if addressBeforeExternalMove != nil { addressBeforeExternalMove = nil }
    }

    private var canEdit: Bool {
        !isClosed && closingTask == nil && !requiresUTF8Conversion && !hasExternalConflict
            && !isSystemEditingDisabled && !isDetached && !isResolvingConflict
    }

    private func updateWriteGateAndEditableState() {
        document.isWriteBlocked = isClosed || hasExternalConflict || requiresUTF8Conversion || isDetached
        let resignKeyboard = isClosed || hasExternalConflict || requiresUTF8Conversion || isDetached || closingTask != nil || isResolvingConflict
        for (_, controller) in windowEditors {
            controller.setEditable(canEdit, resignsFirstResponderIfDisabled: resignKeyboard)
        }
    }

    // MARK: - 打开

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
        guard !isClosed, closingTask == nil else { return }
        if success {
            let loaded = document.text
            activeText = loaded
            legacyEncodingName = document.detectedLegacyEncodingName
            requiresUTF8Conversion = document.isLossyOrLegacy

            for (windowID, controller) in windowEditors {
                controller.loadDocumentText(
                    loaded,
                    restoreCaret: snapshot?.caretOffset,
                    restoreScrollY: snapshot.map { CGFloat($0.scrollY) }
                )
                controller.setEditable(canEdit)
                windows[windowID]?.editorHasText = true
                if let jumpLine = takePendingJumpLine(for: windowID) {
                    controller.scrollToZeroBasedLine(jumpLine, animated: false)
                    scrollPreview(toLine: Double(jumpLine), windowID: windowID)
                }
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

    // MARK: - 非 UTF-8 文稿确认转换

    func confirmConvertToUTF8AndEdit() {
        // 和原件断开（在别处被删或移走、iCloud 用不了）的会话停在用户最后看到的样子：这时放开编辑只会多出一笔存不进去的改动
        guard isLoaded, !isClosed, !isDetached, requiresUTF8Conversion, !hasExternalConflict, closingTask == nil
        else { return }
        mutationRevision += 1
        requiresUTF8Conversion = false
        legacyEncodingName = nil
        document.noteUserEdit()
        textRevision += 1
    }

    // MARK: - 保存（同一时刻只有一笔）

    /// 显式落盘保存（写到 `document.fileURL`）。返回 true 表示离开这篇文稿是安全的：没有要存的改动，或者已经存好。
    ///
    /// 有冲突没处理、和原件断开了（在别处被删、iCloud 用不了）时一律返回 false，哪怕本机没有未保存的改动：关页、切文稿、文件操作据此拦下，
    /// 不会当成「没什么要存的」悄悄放过（作者定，2026-12-15）。未确认转换的非 UTF-8 文稿写盘一直是锁着的，
    /// 但没有改动时照常返回 true，所以这里不能把「写盘是否锁着」提到「有没有改动」前面去判断。
    ///
    /// 同一时刻只有一笔保存：后来的调用者先等在途的那一笔，等完如果期间又有新输入，由其中一个再补存一笔，
    /// 切后台或关页不漏最后几秒的输入。
    @discardableResult
    func flushSaveIfNeeded() async -> Bool {
        var startedSaves = 0
        while true {
            // 等在途的保存。等别人的不算进自己发起的笔数：不能出现还有保存在途、这里却因为到了上限先返回的情况
            while let inFlight = savingTask {
                let saved = await inFlight.task.value
                if savingTask?.id == inFlight.id { savingTask = nil }
                guard saved else { return false }
            }
            // 从这里到登记 savingTask 之间不能有 await：几个等同一笔保存的调用者恢复后，
            // 只有第一个走到这里的会发起下一笔，其余的回到上面那个循环去等它
            guard !isClosed else { return true }
            guard !hasExternalConflict, !isDetached else { return false }
            guard isLoaded, hasPendingChanges else { return true }
            guard !document.isWriteBlocked else { return false }
            // 一直有新输入时不无休止地补存下去，剩下的留给下一次自动保存
            guard startedSaves < Self.maxFollowUpSaves else { return false }
            startedSaves += 1
            let id = UUID()
            let task = Task { await self.performSave(id: id) }
            savingTask = InFlightTask(id: id, task: task)
            guard await task.value else { return false }
        }
    }

    private static let maxFollowUpSaves = 8

    private func performSave(id: UUID) async -> Bool {
        // 等这笔保存的调用者恢复执行时，必须已经能发起下一笔：在任务里收尾，并且只清自己登记的那一笔
        defer {
            if savingTask?.id == id { savingTask = nil }
        }
        await checkDiskForChanges()
        guard !isClosed, !hasExternalConflict, !isDetached, !document.isWriteBlocked else { return false }
        guard hasPendingChanges else { return true }
        let saved = await document.save(to: fileURL, for: .forOverwriting)
        if saved {
            noteDocumentDidSave()
        } else if !document.isWriteBlocked {
            reportSaveError()
        }
        return saved
    }

    /// 每次落盘（这里发起的保存和 UIDocument 自己的自动保存）之后记下这次写出的修改时间。
    /// 时间是写盘队列上紧跟着写入读的（`MarkdownDocument.writeContents`），不在主线程另外读一次：
    /// 那样会把这期间别处的修改时间一起当成已知的。
    private func noteDocumentDidSave() {
        lastSaveError = nil
        if let written = document.lastWrittenModificationDate {
            knownDiskModificationDate = written
        }
    }

    /// 编辑器里的文字和上次存进磁盘的不一样，或者 UIDocument 标着有改动。不看会话载入完没有，所以只在这个文件里用：
    /// 别处一律问 `hasUnsavedChanges`，免得文稿还没打开就被当成有改动（修复重构计划 1B）。
    private var hasPendingChanges: Bool {
        document.lastSavedContents.text.hasUnsavedChanges(
            in: latestTextSnapshot(), documentIsDirty: document.hasUnsavedChanges
        )
    }

    /// 编辑器里有还没存进磁盘的改动（没载入完的会话不算，免得还没打开就弹补救框）。
    var hasUnsavedChanges: Bool {
        isLoaded && hasPendingChanges
    }

    /// 有没留下的改动：编辑器里的字既没存进原件，也没另存进副本（修复重构计划 3E-6 补，作者 2026-12-16 定）。
    ///
    /// 和原件断开了（在别处被删、iCloud 用不了）的会话写不回原件，横幅上的「另存副本」成功以后改动就算留下了：
    /// 编辑器里的字和最近一次另存进副本的一样，就没有没留下的改动，不再挡文件操作，离开时也不再问。
    /// 之后字又变了（打字、听写、粘贴、撤销，从哪里来的都一样），又算没留下：比的是字本身，不看改动是怎么来的。
    /// 没断开的会话就是 `hasUnsavedChanges`：原件还写得回去，改动该存进原件，副本不算数。
    var hasUnkeptChanges: Bool {
        guard hasUnsavedChanges else { return false }
        guard isDetached, let copy = latestCopy else { return true }
        // 副本没有改动标记，只比字（和比原件时一样按字节比）
        return copy.hasUnsavedChanges(in: latestTextSnapshot(), documentIsDirty: false)
    }

    /// 供关闭标签页或同标签切换前判断是否需要先保存/拦截（含非独立只读或冲突文稿）。
    var hasUnsavedEditsOrConflict: Bool {
        hasExternalConflict || savingTask != nil || hasUnsavedChanges
    }

    /// 关标签页或同标签离开这篇文稿之前，要不要先存盘或让用户拿主意。
    /// 和原件断开了（在别处被删、iCloud 用不了）时只有还有没留下的改动（`hasUnkeptChanges`）才需要：
    /// 没有改动、改动已经另存成副本（横幅上的「另存副本」）都直接放行，会话照常清掉。
    var needsAttentionBeforeLeaving: Bool {
        if isDetached { return hasUnkeptChanges }
        return hasUnsavedEditsOrConflict
    }

    /// `flushSaveIfNeeded()` 返回 false 时这篇文稿离不开的原因，关页、切文稿的补救框按它给文案。
    var unsavedCloseReason: PendingUnsavedClose.Reason {
        switch detachment {
        case .deletedRemotely: return .deletedRemotely
        case .iCloudUnavailable: return .iCloudUnavailable
        case nil: break
        }
        if hasExternalConflict { return .conflict(hasLocalChanges: hasUnsavedChanges) }
        return .saveFailed
    }

    /// 有一笔保存正在进行（单元测试用它确认在途的保存不会被别的调用者提前清掉）。
    var isSaving: Bool { savingTask != nil }

    private func reportSaveError() {
        guard lastSaveError == nil else { return }
        let message = "无法保存“\(WorkspacePath.name(of: logicalPath))”，请检查磁盘空间或权限。"
        lastSaveError = message
        notifySaveError(message)
    }

    // MARK: - 关闭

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
        // 兜底：等打开、等保存的这段时间里才到的冲突不能接着关掉（用户明确放弃走 discardAndCloseDocument，不经过这里）
        guard !hasExternalConflict else { return false }
        if !document.documentState.contains(.closed), !(await document.close()) {
            reportSaveError()
            return false
        }
        isClosed = true
        document.isWriteBlocked = true
        fileAccess = nil
        finishExternalMove()
        releaseAllEditorControllers()
        return true
    }

    /// 用户确认放弃未保存修改后关闭 UIDocument。
    func discardAndCloseDocument() async {
        if let closingTask { _ = await closingTask.value }
        guard !isClosed else { return }
        isClosed = true
        finishExternalMove()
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

    // MARK: - 截图与视口

    /// 抓取纯内容区域页面截图。
    func captureContentSnapshot(display: DocDisplay, windowID: UUID, quality: TabSnapshotQuality) -> TabContentSnapshot? {
        let controller = existingEditorController(for: windowID)
            ?? mostRecentEditorWindowID().flatMap { existingEditorController(for: $0) }
        let previewProvider = windows[windowID]?.previewSnapshotProvider
        switch display {
        case .preview:
            return previewProvider?(quality)
        case .edit:
            return controller?.capturePureContentSnapshot(quality)
        case .split:
            let editorShot = controller?.capturePureContentSnapshot(quality)
            let previewShot = previewProvider?(quality)
            guard let left = editorShot, let right = previewShot else {
                return editorShot ?? previewShot
            }
            return TabContentSnapshotter.sideBySide(left, right)
        }
    }

    func viewportSnapshot(for windowID: UUID? = nil) -> SavedViewportSnapshot {
        let targetID = windowID ?? mostRecentEditorWindowID()
        guard let id = targetID, let controller = existingEditorController(for: id) else {
            return pendingSnapshot ?? SavedViewportSnapshot(caretOffset: 0, scrollY: 0)
        }
        return SavedViewportSnapshot(
            caretOffset: controller.currentSelection.location,
            scrollY: Double(max(0, controller.currentScrollDistanceFromTop))
        )
    }

    // MARK: - 比对磁盘上的版本

    /// 回到前台或文件提供器变更后调用：比对磁盘修改时间检测外部改动（ADR-007）。
    func checkExternalModification() async {
        guard isLoaded, !isClosed, !isDetached, savingTask == nil, closingTask == nil else { return }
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

    /// 比对磁盘上的版本（ADR-007）。同一时刻只跑一轮：保存前的检查和回前台、文件提供器通知触发的检查不会交叠，
    /// 后来的调用先等在途的那一轮，再自己查一次。
    private func checkDiskForChanges() async {
        while let inFlight = diskCheckTask {
            await inFlight.task.value
            if diskCheckTask?.id == inFlight.id { diskCheckTask = nil }
        }
        // 从这里到登记 diskCheckTask 之间不能有 await
        let id = UUID()
        let task = Task { await self.performDiskCheck(id: id) }
        diskCheckTask = InFlightTask(id: id, task: task)
        await task.value
    }

    private func performDiskCheck(id: UUID) async {
        defer {
            if diskCheckTask?.id == id { diskCheckTask = nil }
        }
        guard isLoaded, !isClosed, !isDetached, !hasExternalConflict else { return }
        guard let statDate = currentDiskModificationDate() else { return }
        guard let known = knownDiskModificationDate else {
            knownDiskModificationDate = statDate
            return
        }
        guard statDate != known else { return }
        // 修改时间变了不等于内容变了，读出来比内容。内容和修改时间在同一次协调读取里拿：
        // 分两次的话，读完内容再看时间时文件可能又被改了一次，没读到的那一版就被当成已知的了
        guard let disk = await coordinatedReadDataWithModDate() else { return }
        // 读盘期间会话可能关了、和原件断开了，或者 UIDocument 自己先重读并报了冲突
        guard isLoaded, !isClosed, !isDetached, !hasExternalConflict else { return }
        let decoded = MarkdownDocument.decodeText(from: disk.data)
        let diskDate = disk.modDate ?? statDate
        // 判别用的是读完这一刻编辑器里的文字，读盘期间的新输入已经算在里面
        switch classifyDiskContents(decoded) {
        case .unchanged:
            // 只是修改时间变了：编辑器里的文字、没保存的输入、文末留着的空行都不动，不 revert 也不重载
            knownDiskModificationDate = diskDate
            // UIDocument 自己记的修改时间只在没有未保存改动时跟上；有改动时由接下来的保存更新
            if !hasPendingChanges, !document.documentState.contains(.closed) {
                document.fileModificationDate = diskDate
            }
        case .conflict:
            hasExternalConflict = true
            refreshConflictState()
        case .reloaded:
            // 判别和载入在同一拍里做完，中间没有 await，载入的一定是判别时看到的那个状态
            applyReloadedContents(decoded)
            knownDiskModificationDate = diskDate
            await refreshDocumentAfterReload(diskDate: diskDate)
        }
    }

    /// 载入磁盘版本之后让 UIDocument 也重读一次，刷新它自己记的修改时间和冲突状态，避免下次保存时拿陈旧的时间戳去比。
    ///
    /// revert 会重入 `load(fromContents:)` → `handleExternalReload`，那里按 UIDocument 当时读到的内容重新判别
    /// （这期间磁盘又变了就载入更新的那一版或报冲突）。所以 revert 回来以后不再拿这一轮读到的内容覆盖一遍：
    /// 系统放开编辑到这里恢复执行之间，用户可能已经又打了字。
    private func refreshDocumentAfterReload(diskDate: Date) async {
        guard !document.documentState.contains(.closed) else { return }
        let revision = mutationRevision
        let reverted = await document.revert(toContentsOf: document.fileURL)
        guard !isClosed, !isDetached, !hasExternalConflict else { return }
        if mutationRevision != revision {
            // revert 期间有新输入：revert 收尾时会清掉 UIDocument 的改动标记，这里补标一次，系统自己的自动保存才会带上这些字
            if hasPendingChanges { document.noteUserEdit() }
        } else if !reverted, !hasPendingChanges, !document.documentState.contains(.closed) {
            // UIDocument 没读成（文件一时读不了）：内容已经载入，只把它记的修改时间对上
            document.fileModificationDate = diskDate
        }
    }

    /// 读修改时间统一走 `MarkdownDocument.contentModificationDate(of:)`，和写盘、协调读取时读到的是同一个口径。
    private func currentDiskModificationDate() -> Date? {
        MarkdownDocument.contentModificationDate(of: fileURL)
    }

    // MARK: - 冲突处理用到的会话状态
    //
    // 三个冲突处理入口的流程在 DocumentSession+Conflict.swift 里。那边不直接改存储属性，只调这一节的方法，
    // 再加上 `refreshConflictState()`、`coordinatedReadDataWithModDate(at:)`、`flushSaveIfNeeded()` 和 `hasExternalConflict`：
    // 冲突标记、「正在处理冲突」、已知的磁盘修改时间怎么变，在这个文件里能看全。能把编辑器整篇换掉的
    // `applyReloadedContents(_:)` 和 `revertCapturingContents()` 不放给别的文件，经 `finishConflictResolutionAdoptingDisk` 用。

    /// 三种冲突处理的入口条件：在冲突里，没有别的冲突处理或保存在跑，会话没关、也没在关，没和原件断开（修复重构计划 2B）。
    /// 原件被删以后同一位置再出现的文件是另一个文件，和原件断开的会话只留着给用户另存或放弃（同 `handleExternalReload`）。
    var canStartConflictResolution: Bool {
        hasExternalConflict && !isResolvingConflict && savingTask == nil
            && !isClosed && closingTask == nil && !isDetached
    }

    /// 开始一次冲突处理：满足入口条件就记下「正在处理冲突」（期间编辑器禁编、冲突状态的抖动不重锁写盘），返回 true；
    /// 不满足返回 false，什么都不改。返回 true 以后必须配一次 `endConflictResolution()`（用 `defer`）。
    func beginConflictResolution() -> Bool {
        guard canStartConflictResolution else { return false }
        isResolvingConflict = true
        return true
    }

    func endConflictResolution() {
        isResolvingConflict = false
    }

    /// 冲突处理中途等过读写以后再看一次：会话关了、正在关或和原件断开了，就不再写盘、不再改编辑器。
    var isStillResolvable: Bool {
        !isClosed && closingTask == nil && !isDetached
    }

    /// 冲突处理定下以哪一版为准之后，记下这一版在磁盘上的修改时间，下次比对从它算起；没读到（nil）就现读一次。
    func noteKnownDiskModificationDate(_ date: Date?) {
        knownDiskModificationDate = date ?? currentDiskModificationDate()
    }

    /// 冲突处理写完以后让 UIDocument 重读原件（刷新它自己记的修改时间和冲突状态），返回它重读到的内容；没读成为 nil。
    ///
    /// revert 时冲突标记还没清（要到 `refreshRemainingConflictStateAfterResolution()`），读到的内容进不了
    /// `handleExternalReload`，所以在这里截下来交给调用方。调用方用它，不用写之前读到的那一版：这期间磁盘可能又变了。
    private func revertCapturingContents() async -> MarkdownDocument.DecodedTextResult? {
        isCapturingRevertRead = true
        revertReadContents = nil
        _ = await document.revert(toContentsOf: document.fileURL)
        let contents = revertReadContents
        isCapturingRevertRead = false
        revertReadContents = nil
        return contents
    }

    /// 本机还没存进磁盘的改动，按存盘时的写法编成数据，留冲突副本用；没有改动为 nil。
    var unsavedLocalDataForBackup: Data? {
        hasPendingChanges
            ? Data(DocumentSaveSnapshot(editorText: latestTextSnapshot(), isMarkdown: isMarkdown).diskText.utf8)
            : nil
    }

    /// 冲突处理已经让磁盘上的原件成了要留的那一版之后收尾（「重新载入磁盘版本」「选用某个冲突版本」共用）：
    /// 让 UIDocument 重读原件，编辑器换成它读到的那一版，没读成才用 `fallback`；再记下修改时间、看还剩不剩冲突版本、通知文件列表。
    /// 重读期间会话关了，或者和原件断开了，就什么都不改。
    /// - Parameter modDate: 记成已知的磁盘修改时间（调用方读到或写下原件的那一次）；nil 就现读一次。
    func finishConflictResolutionAdoptingDisk(fallback: MarkdownDocument.DecodedTextResult, modDate: Date?) async {
        let reread = await revertCapturingContents()
        guard !isClosed, !isDetached else { return }
        applyReloadedContents(reread ?? fallback)
        noteKnownDiskModificationDate(modDate)
        refreshRemainingConflictStateAfterResolution()
        onFilesChanged()
    }

    /// 一次冲突处理做完以后：还有没处理的冲突版本就留在冲突里，没有了才清掉冲突标记。
    func refreshRemainingConflictStateAfterResolution() {
        let remaining = document.unresolvedConflictVersions()
        conflictVersions = remaining
        hasExternalConflict = !remaining.isEmpty
    }

    // MARK: - 整篇换文字

    /// 把整篇文字换成新的：最近取过编辑器的那个窗口记进撤销栈，别的窗口跟着换；标脏，排 2 秒后自动保存。
    /// 原来给全局替换用，全局替换 2026-12-16 去掉了（作者定）；现在只有测试拿它模拟一次编辑。
    func applyExternalBatchReplacement(_ newText: String) {
        guard isLoaded, canEdit, newText != latestTextSnapshot() else { return }
        mutationRevision += 1
        activeText = newText
        let editors = windowEditors
        let primaryID = mostRecentEditorWindowID(havingEditor: true) ?? editors.first?.windowID
        for (windowID, controller) in editors {
            if windowID == primaryID {
                controller.applyBatchReplacementPreservingUndo(newText)
            } else {
                controller.syncTextFromPeerWindow(newText)
            }
        }
        document.noteUserEdit()
        textRevision += 1
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.canEdit else { return }
            _ = await self.flushSaveIfNeeded()
        }
    }

    // MARK: - 内部处理

    private func handleUserTextEdit(from windowID: UUID, controller: EditorViewController) {
        guard !isSyncingPeerController, !isClosed else { return }
        mutationRevision += 1
        let latest = controller.currentText
        activeText = latest
        document.noteUserEdit()

        // 同步到同一篇文稿在其他窗口里打开的编辑器
        let editors = windowEditors
        if editors.count > 1 {
            isSyncingPeerController = true
            for (peerID, peer) in editors where peerID != windowID {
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

    /// UIDocument 自己重读了文件（系统收到文件变化后发起的，或这里调用的 revert）：按读到的内容判别，不看修改时间。
    ///
    /// 和原件断开以后（在别处被删或移走、iCloud 用不了）不再跟着换内容：同一位置后来出现的文件是另一个文件，
    /// 或者是别的设备改过的版本，这个会话只留着给用户另存或放弃。
    private func handleExternalReload(_ decoded: MarkdownDocument.DecodedTextResult) {
        if isCapturingRevertRead {
            revertReadContents = decoded
            return
        }
        guard isLoaded, !isClosed, !isDetached, !hasExternalConflict else { return }
        switch classifyDiskContents(decoded) {
        case .unchanged:
            break
        case .conflict:
            hasExternalConflict = true
            refreshConflictState()
        case .reloaded:
            applyReloadedContents(decoded)
        }
    }

    /// 磁盘上读到的版本和会话此刻的状态比对（判定规则与单元测试在 `MarkdownCore.DiskReloadResult`）。只判定，不改任何状态。
    private func classifyDiskContents(_ decoded: MarkdownDocument.DecodedTextResult) -> DiskReloadResult {
        let persisted = document.lastSavedContents
        return DiskReloadResult.classify(
            diskText: decoded.text,
            diskEncodingName: decoded.legacyEncodingName,
            saved: persisted.text,
            savedEncodingName: persisted.legacyEncodingName,
            editorText: latestTextSnapshot(),
            documentIsDirty: document.hasUnsavedChanges
        )
    }

    /// 把磁盘上读到的这一版定为当前内容：UIDocument 记下它、清掉改动标记，各窗口的编辑器换成它。
    /// 编辑器里没保存的输入会被它盖掉，调之前必须已经判定过可以换（`DiskReloadResult.reloaded`，或用户在冲突处理里选了这一版）。
    private func applyReloadedContents(_ decoded: MarkdownDocument.DecodedTextResult) {
        let changed = decoded.text != latestTextSnapshot()
        document.acceptDiskContents(decoded)
        document.updateChangeCount(.cleared)
        activeText = decoded.text
        legacyEncodingName = decoded.legacyEncodingName
        requiresUTF8Conversion = decoded.isLossyOrLegacy
        guard changed else { return }
        isSyncingPeerController = true
        for (_, controller) in windowEditors {
            controller.reloadExternalText(decoded.text)
            controller.setEditable(canEdit)
        }
        isSyncingPeerController = false
        textRevision += 1
    }

    /// 重新取一次没处理的冲突版本；有，或者 UIDocument 标着冲突，就进冲突（只进不出，出冲突走
    /// `refreshRemainingConflictStateAfterResolution()`）。
    func refreshConflictState() {
        conflictVersions = document.unresolvedConflictVersions()
        if !conflictVersions.isEmpty || document.documentState.contains(.inConflict) {
            hasExternalConflict = true
        }
    }

    /// 读取冲突版本 URL 时不能用 .withoutChanges（非本地版本可能需要协调器拉取）；读取当前文稿本体用 .withoutChanges 避免反触发自身保存。
    func coordinatedReadDataWithModDate(at url: URL? = nil) async -> (data: Data, modDate: Date?)? {
        let target = url ?? document.fileURL
        let presenterBox = SendableBox(document)
        let options: NSFileCoordinator.ReadingOptions = (url == nil) ? .withoutChanges : []
        return await Task.detached(priority: .userInitiated) {
            var coordError: NSError?
            var data: Data?
            var modDate: Date?
            NSFileCoordinator(filePresenter: presenterBox.value).coordinate(readingItemAt: target, options: options, error: &coordError) { coordinated in
                data = try? Data(contentsOf: coordinated)
                modDate = MarkdownDocument.contentModificationDate(of: coordinated)
            }
            guard let data else { return nil }
            return (data, modDate)
        }.value
    }

    func coordinatedReadData(at url: URL? = nil) async -> Data? {
        await coordinatedReadDataWithModDate(at: url)?.data
    }

    // MARK: - 另存副本

    /// 把编辑器里现在的文字另存进 `folder`，返回存下的文件名，失败返回 nil。横幅上的「另存副本」、补救框里的
    /// 「存一份到斟酌里」、换 Apple 账号时都用它。存下了就记下另存的是哪些字（`latestCopy`）：和原件断开了的会话，
    /// 字没再变就算改动已经留下了（`hasUnkeptChanges`）。只记字，不动 UIDocument 的改动标记，不排自动保存。
    func saveCopyOfCurrentText(into folder: URL) async -> String? {
        let rawStem = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension.isEmpty ? "" : ".\(fileURL.pathExtension)"
        let stamp = FileNameTimestamp.compact(Date())
        let copy = DocumentSaveSnapshot(editorText: currentText, isMarkdown: isMarkdown)
        let data = Data(copy.diskText.utf8)
        let savedName: String? = await Task.detached(priority: .userInitiated) {
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
            let baseName = BackupFileName.unsavedCopy(stem: rawStem, stamp: stamp, ext: ext)
            let name = WorkspaceStore.uniqueFileName(in: folder, base: baseName, ext: ext)
            var coordError: NSError?
            var saved = false
            NSFileCoordinator().coordinate(writingItemAt: folder.appending(path: name), options: .forReplacing, error: &coordError) { url in
                saved = (try? data.write(to: url, options: .withoutOverwriting)) != nil
            }
            return saved && coordError == nil ? name : nil
        }.value
        // 副本里是开头那一刻的字：另存期间字又变了的话，后来的那些不在副本里，照样算没留下
        if savedName != nil { latestCopy = copy }
        return savedName
    }

    // MARK: - 附件

    /// 这篇文稿不能加图片和其他文件时的提示，能加时为 nil。外部文稿不属于任何根文件夹，没有地方放附件。
    private var attachmentBlockedMessage: String? {
        guard isStandaloneFile || assetFolderSetting(logicalPath) == nil else { return nil }
        return "外部文稿不能添加图片和其他文件。把文稿放进文件列表里的文件夹后再添加。"
    }

    /// 把粘贴或拖入的原件（粘贴模块拷在临时目录里的那份）挪进附件文件夹，返回插进文稿的相对路径和存下来的文件名。
    /// 有原文件名就沿用，重名时加序号（`MarkdownCore.AttachmentMarkup.fileName`）。附件文件夹的位置和名字按所在根文件夹的设置
    /// （`MarkdownCore.AssetFolderRules`）：逻辑路径少一段，磁盘上就往上一级。
    private func saveAttachment(
        fileAt source: URL,
        suggestedName: String?,
        kind: AttachmentMarkup.Kind,
        preferredWindowID: UUID? = nil
    ) async -> SavedAttachment? {
        guard canEdit else { return nil }
        if let message = attachmentBlockedMessage {
            notifyShowToast(message, preferredWindowID: preferredWindowID)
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
        let stamp = FileNameTimestamp.compact(Date())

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
            notifyShowToast("无法创建附件文件夹“\(folderName)”，同目录下已有同名文件。", preferredWindowID: preferredWindowID)
            return nil
        case .failed:
            notifyShowToast("无法存进附件文件夹，请检查它的权限和磁盘空间。", preferredWindowID: preferredWindowID)
            return nil
        }
    }
}

/// 把不是 Sendable 的引用（当文件协调者用的 `MarkdownDocument`、`NSFileVersion`）带进后台任务。只在后台读它、交给系统接口用。
nonisolated struct SendableBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
