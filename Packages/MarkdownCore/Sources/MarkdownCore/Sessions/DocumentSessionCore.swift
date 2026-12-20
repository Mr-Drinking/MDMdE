// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import Observation

/// 同一会话只持有一份正文、编辑版本和在途任务。系统文稿和窗口由App接入。
@available(macOS 14, iOS 17, *)
@MainActor
@Observable
open class DocumentSessionCore {
    public let backing: any SessionDocument
    public let files: any SessionFileSystem
    public let clock: any SessionClock
    public let onFilesChanged: () -> Void
    public static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn"]

    public static func isMarkdownFile(_ path: String) -> Bool {
        markdownExtensions.contains((WorkspacePath.name(of: path) as NSString).pathExtension.lowercased())
    }

    public let id: SessionID
    public private(set) var logicalPath: String
    public private(set) var isMarkdown: Bool

    public var fileURL: URL { backing.fileURL }

    public func updateLogicalPath(_ newPath: String) {
        logicalPath = newPath
        let markdown = Self.isMarkdownFile(newPath)
        isMarkdown = markdown
        backing.isMarkdown = markdown
        backupOrigin = currentOrigin?()
        backUpNow()
    }

    /// 这个会话打开的是不是 `url` 那个文件（会话池用：同一个逻辑路径后来指向了别的原件时，旧会话不能借出去）。
    public func matchesFile(at url: URL) -> Bool {
        if fileURL == url { return true }
        return files.sameFile(fileURL, url)
    }

    public private(set) var isLoaded = false
    public private(set) var isDownloadingFromICloud = false
    public private(set) var loadError: String?
    /// 上一次打开失败是否源于 iCloud 按需下载失败（用于文件随后下载到位时自动恢复重开）。
    public private(set) var failedDueToICloudDownload = false
    /// 供预览页、大纲、缩略图按需刷新，不把整篇大字符串塞进 SwiftUI 属性。
    public private(set) var textRevision: Int = 0
    /// 非 UTF-8 或解码存在替换字节时默认只读，需用户确认「转为 UTF-8 并编辑」。
    public var requiresUTF8Conversion = false {
        didSet { updateWriteGateAndEditableState() }
    }
    public private(set) var legacyEncodingName: String?
    /// 外部磁盘已修改且本地存在未保存编辑时置为 true，由界面展示冲突横幅并禁止写盘。
    public var hasExternalConflict = false {
        didSet { updateWriteGateAndEditableState() }
    }
    /// 系统 UIDocument 处于 revert/close 等临时禁编窗口。
    private var isSystemEditingDisabled = false {
        didSet { updateWriteGateAndEditableState() }
    }
    /// 会话和原件断开的原因：原件写不回去了，会话只留着给用户另存一份或放弃（修复重构计划 1B、3E-6 第 1 件）。
    public enum Detachment: Equatable {
        /// 原件在别处被删除（例如另一台设备删除了云端文稿），或者被移出了工作区。
        case deletedRemotely
        /// 有没存的改动时 iCloud 用不了了（容器连不上）；换号时在备份前也先这样锁上。
        /// 之后 iCloud 恢复也不再接上：这期间原件可能已经被别的设备改过，接上就要和磁盘上的版本另判一次。
        case iCloudUnavailable
    }
    /// 和原件断开的原因，没有断开为 nil。一旦断开就不再接上：写盘永久锁住、不再自动保存，
    /// 编辑器停在用户最后看到的样子，离开时没存的改动由用户选另存或放弃（`detach(_:)`）。
    public private(set) var detachment: Detachment? {
        didSet { updateWriteGateAndEditableState() }
    }
    /// 和原件断开了（原件在别处被删、iCloud 用不了），见 `detachment`。
    public var isDetached: Bool { detachment != nil }
    /// 只用这次通知的身份和实际打开的地址，不用搬走前的地址当作会话身份。
    public private(set) var pendingExternalMove: ExternalDocumentMove?
    @ObservationIgnored private var handledMoveSequence: UInt64 = 0

    /// 系统先更新fileURL，再把通知交回主线程。间隔内原页和新地址也须共用同一会话。
    public var isMovingExternally: Bool {
        !isClosed && !isDetached && (pendingExternalMove != nil || handledMoveSequence != backing.latestPresentedMove)
    }

    @ObservationIgnored var onDetach: ((DocumentSessionCore) -> Void)?
    @ObservationIgnored var canSaveDuringMove: ((ExternalDocumentMove) -> Bool)?
    /// 最近一次另存成副本的字（`saveCopyOfCurrentText(into:)` 存下了才记），没另存过为 nil。和原件断开了的会话
    /// 拿它判断改动留没留下（`hasUnkeptChanges`，修复重构计划 3E-6 补）。
    @ObservationIgnored private var latestCopy: DocumentSaveSnapshot?
    public var lastSaveError: String?
    @ObservationIgnored public private(set) var activeText: String = ""
    @ObservationIgnored private var knownDiskModificationDate: Date?
    @ObservationIgnored private var debounceTask: SessionTimer?
    @ObservationIgnored private var autosaveTask: SessionTimer?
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
    @ObservationIgnored public private(set) var mutationRevision = 0
    @ObservationIgnored private var closingTask: Task<Bool, Never>?
    /// 已经关闭的会话不再写盘，也不再接受编辑（改名、移动、删除前关闭，防止写回旧路径）。
    @ObservationIgnored public private(set) var isClosed = false
    @ObservationIgnored public private(set) var pendingSnapshot: SavedViewportSnapshot?
    /// 防止连点冲突横幅按钮并发重入冲突解决流程；解决期间保持编辑器禁编，避免写盘中途被重锁或夹杂新输入。
    @ObservationIgnored private var isResolvingConflict = false {
        didSet { updateWriteGateAndEditableState() }
    }
    /// 冲突处理里调用 revert 期间为 true：UIDocument 重读到的内容记进 `revertReadContents`，由冲突处理自己决定怎么用。
    /// 这时冲突标记还没清，照常交给 `handleExternalReload` 会被它的守卫挡掉（修复重构计划 2B）。
    @ObservationIgnored private var isCapturingRevertRead = false
    @ObservationIgnored private var revertReadContents: DecodedDocumentText?
    /// 文稿在外部（「文件」App 或另一台设备）被移动/改名时回调，供上层同步迁移路径索引与标签页。
    @ObservationIgnored public var onDidMoveExternally: ((ExternalDocumentMove) -> Void)?

    public init(
        id: SessionID = SessionID(),
        logicalPath: String,
        document: any SessionDocument,
        files: any SessionFileSystem,
        clock: any SessionClock = SystemSessionClock(),
        onFilesChanged: @escaping () -> Void = {},
        onDidMoveExternally: ((ExternalDocumentMove) -> Void)? = nil
    ) {
        self.id = id
        self.logicalPath = logicalPath
        self.isMarkdown = Self.isMarkdownFile(logicalPath)
        self.backing = document
        self.files = files
        self.clock = clock
        self.onFilesChanged = onFilesChanged
        self.onDidMoveExternally = onDidMoveExternally
        self.backing.isMarkdown = isMarkdown

        self.backing.revisionProvider = { [weak self] in self?.mutationRevision ?? 0 }
        self.backing.textProvider = { [weak self] in
            self?.latestTextSnapshot() ?? ""
        }

        self.backing.onExternalReload = { [weak self] decoded in
            self?.handleExternalReload(decoded)
        }

        self.backing.onSaveRefused = { [weak self] in
            guard let self, !self.backing.isWriteBlocked else { return }
            self.reportSaveError()
        }
        self.backing.onPresentedItemDidChange = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.checkExternalModification()
            }
        }

        self.backing.onPresentedItemDidMove = { [weak self] newURL, sequence in
            guard let self, !self.isClosed, !self.isDetached else { return }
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
            self.moveAccess(to: newURL)
            self.knownDiskModificationDate = self.currentDiskModificationDate()
            if let handler = self.onDidMoveExternally {
                let move = ExternalDocumentMove(sessionID: self.id, newURL: newURL, sequence: sequence)
                self.pendingExternalMove = move
                handler(move)
            } else {
                self.handledMoveSequence = sequence
                self.resumeSavingAfterMove(sequence)
                self.onFilesChanged()
            }
        }

        self.backing.onPresentedItemWillBeDeleted = { [weak self] in
            guard let self else { return }
            self.markDeletedRemotely()
            self.onFilesChanged()
        }

        self.backing.onEditingDisabledChanged = { [weak self] disabled in
            self?.isSystemEditingDisabled = disabled
        }

        self.backing.onDidSaveToDisk = { [weak self] in
            self?.noteDocumentDidSave()
        }
    }

    // MARK: 本地备份

    @ObservationIgnored var backups: SessionBackups?
    @ObservationIgnored var backupOrigin: BackupOrigin?
    @ObservationIgnored var currentOrigin: (() -> BackupOrigin?)?
    @ObservationIgnored var backupTabs: (() -> [UUID])?
    @ObservationIgnored var pendingRecovery: SessionBackup?
    @ObservationIgnored private var backupTimer: SessionTimer?
    /// 第一笔还没备份的输入之后，最迟这时补一次：一直输入不停笔也不会无限往后推。
    @ObservationIgnored private var backupDeadline: Date?
    static let backupDelay = 1000
    static let backupMaxWait = 10_000
    @ObservationIgnored private var lastRecordedSave = -1
    @ObservationIgnored private var recoveredChanges = false
    @ObservationIgnored private var backupRequested = false
    @ObservationIgnored private var savedTabIDs: [UUID] = []
    public private(set) var showsRecoveryNotice = false
    public func dismissRecoveryNotice() { showsRecoveryNotice = false }
    /// 编辑器里是重启后恢复出来、还没存进原件的字。断开的页上它可能是唯一一份，关页前要先问。
    public var hasRecoveredChanges: Bool { recoveredChanges }

    private func refreshFileIdentity() {
        guard let original = backupOrigin, let current = currentOrigin?(), original.sameLocation(current) else { return }
        backupOrigin = current
    }

    private func scheduleBackup() {
        guard backups != nil else { return }
        backupTimer?.cancel()
        let now = clock.now
        let deadline = backupDeadline ?? now.addingTimeInterval(Double(Self.backupMaxWait) / 1000)
        backupDeadline = deadline
        let remaining = Int((deadline.timeIntervalSince(now) * 1000).rounded(.down))
        backupTimer = clock.schedule(afterMilliseconds: max(0, min(Self.backupDelay, remaining))) { [weak self] in
            _ = await self?.backUpNow()?.value
        }
    }

    /// 立即取全文和版本，之后的异步写入不再从编辑器取字。
    @discardableResult
    public func backUpNow() -> Task<Bool, Never>? {
        backUpNow(forAccountChange: false)
    }

    func backUpNow(forAccountChange: Bool) -> Task<Bool, Never>? {
        // 这一刻的全文已经取走，或者没什么要备份的：之后的输入重新计最迟期限。
        backupDeadline = nil
        guard let backups, let origin = backupOrigin, !isClosed, pendingRecovery == nil,
              forAccountChange ? hasUnsavedChanges : hasUnkeptChanges else { return nil }
        let ids = backupTabs?() ?? []
        if !ids.isEmpty { savedTabIDs = ids }
        let base = backing.lastSavedContents
        let draft = SessionBackup(
            id: id, revision: mutationRevision, text: latestTextSnapshot(), logicalPath: logicalPath,
            origin: origin, fingerprint: recoveryBase?.fingerprint ?? base.text.fingerprint,
            legacyEncoding: recoveryBase?.legacyEncoding ?? base.legacyEncodingName,
            detached: isDetached || isMovingExternally, tabIDs: savedTabIDs
        )
        backupRequested = true
        return backups.write(draft, reporting: !forAccountChange)
    }

    func retireBackup(through version: Int) {
        backupTimer?.cancel()
        backupDeadline = nil
        recoveryBase = nil
        guard backupRequested else { return }
        backupRequested = false
        backups?.remove(id, through: version)
    }

    // 冲突、只读稿再次退出时保留原指纹和编码，不能把外部版本或空文稿当成本机基线。
    @ObservationIgnored private var recoveryBase: SessionBackup?

    private func finishRecovery(_ draft: SessionBackup) {
        pendingRecovery = nil
        savedTabIDs = draft.tabIDs
        mutationRevision = draft.revision
        backupRequested = true
        let current = currentOrigin?()
        var decision: SessionBackup.Recovery = .readOnly
        if isLoaded, !isDetached, !isMovingExternally, draft.origin.sameLocation(current) {
            decision = draft.recovery(fingerprint: backing.lastSavedContents.text.fingerprint)
            if decision == .resume && !draft.origin.matches(current) { decision = .readOnly }
        }
        if decision == .alreadySaved {
            refreshFileIdentity()
            retireBackup(through: draft.revision)
        } else {
            if decision == .readOnly { detach(.deletedRemotely) }
            if decision == .conflict { hasExternalConflict = true }
            if decision == .readOnly || decision == .conflict { recoveryBase = draft }
            activeText = draft.text
            recoveredChanges = true
            requiresUTF8Conversion = false
            legacyEncodingName = nil
            loadError = nil
            failedDueToICloudDownload = false
            isLoaded = true
            showsRecoveryNotice = true
            if !isDetached && !hasExternalConflict {
                backing.noteUserEdit()
                scheduleAutosave()
            }
        }
        loadEditors(activeText, snapshot: pendingSnapshot)
        textRevision += 1
    }

    public var currentText: String {
        isLoaded ? latestTextSnapshot() : backing.text
    }

    /// 只有窗口接线可以提供比最近一次文本通知更新的内容。
    public func latestTextSnapshot() -> String {
        if let text = editorText() { activeText = text }
        return activeText
    }

    open func editorText() -> String? { nil }
    open func loadEditors(_ text: String, snapshot: SavedViewportSnapshot?) {}
    open func replaceInEditors(_ text: String) {}
    open func reloadEditors(_ text: String) {}
    open func updateEditors(resignKeyboard: Bool) {}
    open func notifySaveError(_ message: String) {}
    open func releaseEditorControllers(notIn activeWindowIDs: Set<UUID>) {}
    open func releaseEditorController(for windowID: UUID) {}
    open func releaseResources() {}
    open func waitForAttachments() async {}
    open func moveAccess(to url: URL) {}
    open func requestCloudUpdate() {}
    open func downloadBeforeOpening() -> Task<URL, Error>? { nil }
    open func downloadDidFinish() {}
    open func isCancelledDownload(_ error: Error) -> Bool { error is CancellationError }
    open func readConflictVersions() -> Bool { backing.hasConflictVersions }
    open func viewportSnapshot(for windowID: UUID? = nil) -> SavedViewportSnapshot {
        pendingSnapshot ?? SavedViewportSnapshot(caretOffset: 0, scrollY: 0)
    }

    public func documentStateChanged(inConflict: Bool, savingError: Bool) {
        if inConflict, !isResolvingConflict { refreshConflictState() }
        if savingError, !backing.isWriteBlocked, savingTask == nil { reportSaveError() }
    }

    // MARK: - 写盘闸门与能否编辑

    /// 和原件断开：永久锁死写盘、停掉排着的自动保存，保留横幅与「另存副本」（见 `detachment`）。
    /// 已经断开的不改原因，先到的为准。
    public func detach(_ reason: Detachment) {
        detach(reason, backupImmediately: true)
    }

    func detach(_ reason: Detachment, backupImmediately: Bool) {
        guard detachment == nil else { return }
        backing.lockWritesPermanently()
        detachment = reason
        autosaveTask?.cancel()
        onDetach?(self)
        finishExternalMove()
        // 断开时的提前补写可能失败，原定的一秒备份仍要执行。
        if backupImmediately { backUpNow() }
    }

    /// 远端或外部把文稿删除、移出工作区时调用。
    public func markDeletedRemotely() {
        detach(.deletedRemotely)
    }

    // MARK: - 在「文件」App 里被改名、移走

    public func finishExternalMove() {
        guard let move = pendingExternalMove else { return }
        handledMoveSequence = move.sequence
        pendingExternalMove = nil
        if !isDetached, !isClosed { resumeSavingAfterMove(move.sequence) }
    }

    /// 移动确认以后恢复写盘。移动期间的输入当时排的自动保存已经因为写盘暂停落空，这里重排一次，
    /// 不等下一次输入、切后台或关页（转为UTF-8这种字没变的改动也一样，见 `MarkdownDocument.confirmMove`）。
    private func resumeSavingAfterMove(_ sequence: UInt64) {
        backing.confirmMove(sequence)
        if isLoaded, hasPendingChanges {
            backUpNow()
            scheduleAutosave()
        }
    }

    public var canEdit: Bool {
        !isClosed && closingTask == nil && !requiresUTF8Conversion && !hasExternalConflict
            && !isSystemEditingDisabled && !isDetached && !isResolvingConflict
    }

    private func updateWriteGateAndEditableState() {
        backing.isWriteBlocked = isClosed || hasExternalConflict || requiresUTF8Conversion || isDetached
        let resignKeyboard = isClosed || hasExternalConflict || requiresUTF8Conversion || isDetached || closingTask != nil || isResolvingConflict
        updateEditors(resignKeyboard: resignKeyboard)
    }

    public func waitForOpening() async { await openingTask?.value }

    // MARK: - 打开

    /// 异步打开 UIDocument 并加载至所有已挂接的编辑器，恢复上次光标与滚动位置。
    @discardableResult
    public func startOpening(snapshot: SavedViewportSnapshot?) -> Task<Void, Never> {
        let task = Task { [weak self] in
            await self?.openDocument(snapshot: snapshot)
            return
        }
        openingTask = task
        return task
    }

    /// 打开或下载失败后重新发起按需下载与打开（供文稿页「重试」按钮、再次点击该文稿或云端文件就位后自动恢复）。
    @discardableResult
    public func retryOpening() -> Task<Void, Never>? {
        guard !isClosed, closingTask == nil, !isLoaded else { return nil }
        if let openingTask { return openingTask }
        return startOpening(snapshot: pendingSnapshot)
    }

    private func openDocument(snapshot: SavedViewportSnapshot?) async {
        defer {
            openingTask = nil
            if let recovery = pendingRecovery, !isClosed {
                finishRecovery(recovery)
            }
        }
        pendingSnapshot = snapshot
        loadError = nil
        failedDueToICloudDownload = false

        if pendingRecovery != nil && isDetached { return }
        if let task = downloadBeforeOpening() {
            isDownloadingFromICloud = true
            downloadTask = task
            do {
                _ = try await task.value
                downloadTask = nil
                isDownloadingFromICloud = false
                downloadDidFinish()
            } catch {
                downloadTask = nil
                isDownloadingFromICloud = false
                let isCancelled = isCancelledDownload(error)
                if !(isCancelled && (isClosed || closingTask != nil)) {
                    loadError = error.localizedDescription
                    failedDueToICloudDownload = true
                }
                return
            }
            guard !isClosed, closingTask == nil else { return }
        }

        knownDiskModificationDate = currentDiskModificationDate()

        let success = await backing.openOriginal()
        guard !isClosed, closingTask == nil else { return }
        if success {
            let loaded = backing.text
            activeText = loaded
            legacyEncodingName = backing.detectedLegacyEncodingName
            requiresUTF8Conversion = backing.isLossyOrLegacy

            if pendingRecovery == nil {
                refreshFileIdentity()
                loadEditors(loaded, snapshot: snapshot)
            }
            isLoaded = true
            loadError = nil
            failedDueToICloudDownload = false
            textRevision += 1
            knownDiskModificationDate = currentDiskModificationDate()
            if backing.inConflict || backing.hasConflictVersions {
                refreshConflictState()
            }
        } else {
            loadError = "无法打开文稿：\(WorkspacePath.name(of: logicalPath))"
        }
    }

    // MARK: - 非 UTF-8 文稿确认转换

    public func confirmConvertToUTF8AndEdit() {
        // 和原件断开（在别处被删或移走、iCloud 用不了）的会话停在用户最后看到的样子：这时放开编辑只会多出一笔存不进去的改动
        guard isLoaded, !isClosed, !isDetached, requiresUTF8Conversion, !hasExternalConflict, closingTask == nil
        else { return }
        mutationRevision += 1
        requiresUTF8Conversion = false
        legacyEncodingName = nil
        backing.noteUserEdit()
        scheduleBackup()
        textRevision += 1
    }

    // MARK: - 保存（同一时刻只有一笔）

    /// 显式落盘保存（写到 `backing.fileURL`）。返回 true 表示离开这篇文稿是安全的：没有要存的改动，或者已经存好。
    ///
    /// 有冲突没处理、和原件断开了（在别处被删、iCloud 用不了）时一律返回 false，哪怕本机没有未保存的改动：关页、切文稿、文件操作据此拦下，
    /// 不会当成「没什么要存的」悄悄放过（作者定，2026-12-15）。未确认转换的非 UTF-8 文稿写盘一直是锁着的，
    /// 但没有改动时照常返回 true，所以这里不能把「写盘是否锁着」提到「有没有改动」前面去判断。
    ///
    /// 同一时刻只有一笔保存：后来的调用者先等在途的那一笔，等完如果期间又有新输入，由其中一个再补存一笔，
    /// 切后台或关页不漏最后几秒的输入。
    @discardableResult
    public func flushSaveIfNeeded() async -> Bool {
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
            // 重扫完成到标签页迁移之间，可以在已确认归这个会话的新址落盘。
            if let move = pendingExternalMove, canSaveDuringMove?(move) == true {
                backing.confirmMove(move.sequence)
            }
            guard !backing.isWriteBlocked else { return false }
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
        guard !isClosed, !hasExternalConflict, !isDetached, !backing.isWriteBlocked else { return false }
        guard hasPendingChanges else { return true }
        let saved = await backing.saveOriginal()
        if saved {
            noteDocumentDidSave()
        } else if !backing.isWriteBlocked {
            reportSaveError()
        }
        return saved
    }

    /// 每次落盘（这里发起的保存和 UIDocument 自己的自动保存）之后记下这次写出的修改时间。
    /// 时间是写盘队列上紧跟着写入读的（`MarkdownDocument.writeContents`），不在主线程另外读一次：
    /// 那样会把这期间别处的修改时间一起当成已知的。
    private func noteDocumentDidSave() {
        lastSaveError = nil
        let saved = backing.lastSavedContents.text
        if !isClosed, !isDetached, let version = saved.revision, version > lastRecordedSave {
            lastRecordedSave = version
            recoveryBase = nil
            recoveredChanges = false
            refreshFileIdentity()
            if version == mutationRevision, DocumentSaveSnapshot.sameText(saved.editorText, latestTextSnapshot()) {
                retireBackup(through: version)
            } else if version < mutationRevision {
                // 较早的写入刚刚落盘，新稿要以这版原件为基线。替换失败仍能从旧备份进入冲突。
                backUpNow()
            }
        }
        if let written = backing.lastWrittenModificationDate {
            knownDiskModificationDate = written
        }
    }

    /// 编辑器里的文字和上次存进磁盘的不一样，或者 UIDocument 标着有改动。不看会话载入完没有，所以只在这个文件里用：
    /// 别处一律问 `hasUnsavedChanges`，免得文稿还没打开就被当成有改动（修复重构计划 1B）。
    private var hasPendingChanges: Bool {
        recoveredChanges || backing.lastSavedContents.text.hasUnsavedChanges(
            in: latestTextSnapshot(), documentIsDirty: backing.hasUnsavedChanges || backing.hasEditDeferredByMove
        )
    }

    /// 编辑器里有还没存进磁盘的改动（没载入完的会话不算，免得还没打开就弹补救框）。
    public var hasUnsavedChanges: Bool {
        isLoaded && hasPendingChanges
    }

    /// 有没留下的改动：编辑器里的字既没存进原件，也没另存进副本（修复重构计划 3E-6 补，作者 2026-12-16 定）。
    ///
    /// 和原件断开了（在别处被删、iCloud 用不了）的会话写不回原件，横幅上的「另存副本」成功以后改动就算留下了：
    /// 编辑器里的字和最近一次另存进副本的一样，就没有没留下的改动，不再挡文件操作，离开时也不再问。
    /// 之后字又变了（打字、听写、粘贴、撤销，从哪里来的都一样），又算没留下：比的是字本身，不看改动是怎么来的。
    /// 没断开的会话就是 `hasUnsavedChanges`：原件还写得回去，改动该存进原件，副本不算数。
    public var hasUnkeptChanges: Bool {
        guard hasUnsavedChanges else { return false }
        guard isDetached, let copy = latestCopy else { return true }
        // 副本没有改动标记，只比字（和比原件时一样按字节比）
        return copy.hasUnsavedChanges(in: latestTextSnapshot(), documentIsDirty: false)
    }

    /// 供关闭标签页或同标签切换前判断是否需要先保存/拦截（含非独立只读或冲突文稿）。
    public var hasUnsavedEditsOrConflict: Bool {
        hasExternalConflict || savingTask != nil || hasUnsavedChanges
    }

    /// 关标签页或同标签离开这篇文稿之前，要不要先存盘或让用户拿主意。
    /// 和原件断开了（在别处被删、iCloud 用不了）时只有还有没留下的改动（`hasUnkeptChanges`）才需要：
    /// 没有改动、改动已经另存成副本（横幅上的「另存副本」）都直接放行，会话照常清掉。
    public var needsAttentionBeforeLeaving: Bool {
        if isDetached { return hasUnkeptChanges }
        return hasUnsavedEditsOrConflict
    }

    /// `flushSaveIfNeeded()` 返回 false 时这篇文稿离不开的原因，关页、切文稿的补救框按它给文案。
    public var unsavedCloseReason: UnsavedCloseReason {
        switch detachment {
        case .deletedRemotely: return .deletedRemotely
        case .iCloudUnavailable: return .iCloudUnavailable
        case nil: break
        }
        if hasExternalConflict { return .conflict(hasLocalChanges: hasUnsavedChanges) }
        return .saveFailed
    }

    /// 有一笔保存正在进行（单元测试用它确认在途的保存不会被别的调用者提前清掉）。
    public var isSaving: Bool { savingTask != nil }

    private func reportSaveError() {
        guard lastSaveError == nil else { return }
        let message = "无法保存“\(WorkspacePath.name(of: logicalPath))”，请检查磁盘空间或权限。"
        lastSaveError = message
        notifySaveError(message)
    }

    // MARK: - 关闭

    /// 保存或关闭失败时保留会话和访问权限，供用户解决冲突或重试。
    @discardableResult
    public func closeDocument() async -> Bool {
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
        await waitForAttachments()
        debounceTask?.cancel()
        autosaveTask?.cancel()
        // 若等到的是关页前已经发起的保存，其快照可能还没有包含最后一次输入。
        guard await flushSaveIfNeeded() else { return false }
        if hasPendingChanges, !(await flushSaveIfNeeded()) { return false }
        // 兜底：等打开、等保存的这段时间里才到的冲突不能接着关掉（用户明确放弃走 discardAndCloseDocument，不经过这里）
        guard !hasExternalConflict else { return false }
        if !backing.isOriginalClosed, !(await backing.closeOriginal()) {
            reportSaveError()
            return false
        }
        backupTimer?.cancel()
        isClosed = true
        backing.isWriteBlocked = true
        finishExternalMove()
        releaseResources()
        return true
    }

    /// 用户确认放弃未保存修改后关闭 UIDocument。
    public func discardAndCloseDocument() async {
        if let closingTask { _ = await closingTask.value }
        guard !isClosed else { return }
        backupTimer?.cancel()
        isClosed = true
        finishExternalMove()
        downloadTask?.cancel()
        await openingTask?.value
        await waitForAttachments()
        debounceTask?.cancel()
        autosaveTask?.cancel()
        backing.isWriteBlocked = true
        backing.clearChanges()
        if !backing.isOriginalClosed { _ = await backing.closeOriginal() }
        releaseResources()
    }

    // MARK: - 比对磁盘上的版本

    /// 回到前台或文件提供器变更后调用：比对磁盘修改时间检测外部改动（ADR-007）。
    public func checkExternalModification() async {
        guard isLoaded, !isClosed, !isDetached, savingTask == nil, closingTask == nil else { return }
        requestCloudUpdate()
        if backing.inConflict || backing.hasConflictVersions {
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
        let decoded = backing.decode(disk.data)
        let diskDate = disk.modDate ?? statDate
        // 判别用的是读完这一刻编辑器里的文字，读盘期间的新输入已经算在里面
        switch classifyDiskContents(decoded) {
        case .unchanged:
            // 只是修改时间变了：编辑器里的文字、没保存的输入、文末留着的空行都不动，不 revert 也不重载
            knownDiskModificationDate = diskDate
            // 同样的内容可能被整份换过（iCloud 重新下载、别的 App 原样写回），备份跟上现在的文件标识
            refreshFileIdentity()
            // UIDocument 自己记的修改时间只在没有未保存改动时跟上；有改动时由接下来的保存更新
            if !hasPendingChanges, !backing.isOriginalClosed {
                backing.fileModificationDate = diskDate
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
        guard !backing.isOriginalClosed else { return }
        let revision = mutationRevision
        let reverted = await backing.revertOriginal()
        guard !isClosed, !isDetached, !hasExternalConflict else { return }
        if mutationRevision != revision {
            // revert 期间有新输入：revert 收尾时会清掉 UIDocument 的改动标记，这里补标一次，系统自己的自动保存才会带上这些字
            if hasPendingChanges { backing.noteUserEdit() }
        } else if !reverted, !hasPendingChanges, !backing.isOriginalClosed {
            // UIDocument 没读成（文件一时读不了）：内容已经载入，只把它记的修改时间对上
            backing.fileModificationDate = diskDate
        }
    }

    /// 读修改时间统一走 `MarkdownDocument.contentModificationDate(of:)`，和写盘、协调读取时读到的是同一个口径。
    private func currentDiskModificationDate() -> Date? {
        files.modificationDate(at: fileURL)
    }

    // MARK: - 冲突处理

    /// 三种冲突处理的入口条件：在冲突里，没有别的冲突处理或保存在跑，会话没关、也没在关，没和原件断开（修复重构计划 2B）。
    /// 原件被删以后同一位置再出现的文件是另一个文件，和原件断开的会话只留着给用户另存或放弃（同 `handleExternalReload`）。
    public var canStartConflictResolution: Bool {
        hasExternalConflict && !isResolvingConflict && savingTask == nil
            && isStillResolvable
    }

    /// 开始一次冲突处理：满足入口条件就记下「正在处理冲突」（期间编辑器禁编、冲突状态的抖动不重锁写盘），返回 true；
    /// 不满足返回 false，什么都不改。返回 true 以后必须配一次 `endConflictResolution()`（用 `defer`）。
    public func beginConflictResolution() -> Bool {
        guard canStartConflictResolution else { return false }
        isResolvingConflict = true
        return true
    }

    public func endConflictResolution() {
        isResolvingConflict = false
    }

    /// 冲突处理中途等过读写以后再看一次：会话关了、正在关或和原件断开了，就不再写盘、不再改编辑器。
    public var isStillResolvable: Bool {
        !isClosed && closingTask == nil && !isDetached && !isMovingExternally
    }

    /// 冲突处理定下以哪一版为准之后，记下这一版在磁盘上的修改时间，下次比对从它算起；没读到（nil）就现读一次。
    public func noteKnownDiskModificationDate(_ date: Date?) {
        knownDiskModificationDate = date ?? currentDiskModificationDate()
    }

    /// 冲突处理写完以后让 UIDocument 重读原件（刷新它自己记的修改时间和冲突状态），返回它重读到的内容；没读成为 nil。
    ///
    /// revert 时冲突标记还没清（要到 `refreshRemainingConflictStateAfterResolution()`），读到的内容进不了
    /// `handleExternalReload`，所以在这里截下来交给调用方。调用方用它，不用写之前读到的那一版：这期间磁盘可能又变了。
    private func revertCapturingContents() async -> DecodedDocumentText? {
        isCapturingRevertRead = true
        revertReadContents = nil
        _ = await backing.revertOriginal()
        let contents = revertReadContents
        isCapturingRevertRead = false
        revertReadContents = nil
        return contents
    }

    /// 本机还没存进磁盘的改动，按存盘时的写法编成数据，留冲突副本用；没有改动为 nil。
    public var unsavedLocalDataForBackup: Data? {
        hasPendingChanges
            ? Data(DocumentSaveSnapshot(editorText: latestTextSnapshot(), isMarkdown: isMarkdown).diskText.utf8)
            : nil
    }

    /// 冲突处理已经让磁盘上的原件成了要留的那一版之后收尾（「重新载入磁盘版本」「选用某个冲突版本」共用）：
    /// 让 UIDocument 重读原件，编辑器换成它读到的那一版，没读成才用 `fallback`；再记下修改时间、看还剩不剩冲突版本、通知文件列表。
    /// 重读期间会话关了，或者和原件断开了，就什么都不改。
    /// - Parameter modDate: 记成已知的磁盘修改时间（调用方读到或写下原件的那一次）；nil 就现读一次。
    public func finishConflictResolutionAdoptingDisk(fallback: DecodedDocumentText, modDate: Date?) async {
        let reread = await revertCapturingContents()
        guard !isClosed, !isDetached else { return }
        retireBackup(through: mutationRevision)
        applyReloadedContents(reread ?? fallback)
        noteKnownDiskModificationDate(modDate)
        refreshRemainingConflictStateAfterResolution()
        onFilesChanged()
    }

    /// 一次冲突处理做完以后：还有没处理的冲突版本就留在冲突里，没有了才清掉冲突标记。
    public func refreshRemainingConflictStateAfterResolution() {
        hasExternalConflict = readConflictVersions()
    }

    // MARK: - 整篇换文字

    /// 把整篇文字换成新的：最近取过编辑器的那个窗口记进撤销栈，别的窗口跟着换；标脏，排 2 秒后自动保存。
    /// 原来给全局替换用，全局替换 2026-12-16 去掉了（作者定）；现在只有测试拿它模拟一次编辑。
    public func applyExternalBatchReplacement(_ newText: String) {
        guard isLoaded, canEdit, !DocumentSaveSnapshot.sameText(newText, latestTextSnapshot()) else { return }
        mutationRevision += 1
        activeText = newText
        replaceInEditors(newText)
        backing.noteUserEdit()
        textRevision += 1
        scheduleBackup()
        scheduleAutosave()
    }

    /// 所有输入来源在文本变化时调用；先同步记版本，预览刷新和保存各自防抖。
    public func userEdited(_ latest: String, synchronizeEditors: () -> Void) {
        guard !isClosed else { return }
        mutationRevision += 1
        activeText = latest
        backing.noteUserEdit()
        synchronizeEditors()
        scheduleBackup()
        debounceTask?.cancel()
        debounceTask = clock.schedule(afterMilliseconds: 260) { [weak self] in
            self?.textRevision += 1
        }
        scheduleAutosave()
    }

    /// 两秒后存一次，期间再有输入就重新计时。
    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = clock.schedule(afterMilliseconds: 2000) { [weak self] in
            guard let self, self.canEdit else { return }
            _ = await self.flushSaveIfNeeded()
        }
    }

    /// UIDocument 自己重读了文件（系统收到文件变化后发起的，或这里调用的 revert）：按读到的内容判别，不看修改时间。
    ///
    /// 和原件断开以后（在别处被删或移走、iCloud 用不了）不再跟着换内容：同一位置后来出现的文件是另一个文件，
    /// 或者是别的设备改过的版本，这个会话只留着给用户另存或放弃。
    private func handleExternalReload(_ decoded: DecodedDocumentText) {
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
    private func classifyDiskContents(_ decoded: DecodedDocumentText) -> DiskReloadResult {
        let persisted = backing.lastSavedContents
        return DiskReloadResult.classify(
            diskText: decoded.text,
            diskEncodingName: decoded.legacyEncodingName,
            saved: persisted.text,
            savedEncodingName: persisted.legacyEncodingName,
            editorText: latestTextSnapshot(),
            documentIsDirty: backing.hasUnsavedChanges
        )
    }

    /// 把磁盘上读到的这一版定为当前内容：UIDocument 记下它、清掉改动标记，各窗口的编辑器换成它。
    /// 编辑器里没保存的输入会被它盖掉，调之前必须已经判定过可以换（`DiskReloadResult.reloaded`，或用户在冲突处理里选了这一版）。
    private func applyReloadedContents(_ decoded: DecodedDocumentText) {
        let changed = !DocumentSaveSnapshot.sameText(decoded.text, latestTextSnapshot())
        recoveredChanges = false
        backing.acceptDiskContents(decoded)
        refreshFileIdentity()
        backing.clearChanges()
        activeText = decoded.text
        legacyEncodingName = decoded.legacyEncodingName
        requiresUTF8Conversion = decoded.isLossyOrLegacy
        guard changed else { return }
        reloadEditors(decoded.text)
        textRevision += 1
    }

    /// 重新取一次没处理的冲突版本；有，或者 UIDocument 标着冲突，就进冲突（只进不出，出冲突走
    /// `refreshRemainingConflictStateAfterResolution()`）。
    public func refreshConflictState() {
        if readConflictVersions() || backing.inConflict { hasExternalConflict = true }
    }

    public func coordinatedReadDataWithModDate(at url: URL? = nil) async -> SessionFileContents? {
        try? await files.read(at: url ?? fileURL, version: url != nil)
    }

    public func coordinatedReadData(at url: URL? = nil) async -> Data? {
        await coordinatedReadDataWithModDate(at: url)?.data
    }

    // MARK: - 另存副本

    /// 把编辑器里现在的文字另存进 `folder`，返回存下的文件名，失败返回 nil。横幅和补救框上的「另存副本」都用它。
    /// 存下了就记下另存的是哪些字（`latestCopy`）：和原件断开了的会话，
    /// 字没再变就算改动已经留下了（`hasUnkeptChanges`）。只记字，不动 UIDocument 的改动标记，不排自动保存。
    public func saveCopyOfCurrentText(into folder: URL) async -> String? {
        let rawStem = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension.isEmpty ? "" : ".\(fileURL.pathExtension)"
        let stamp = FileNameTimestamp.compact(clock.now)
        let copy = DocumentSaveSnapshot(editorText: currentText, isMarkdown: isMarkdown, revision: mutationRevision)
        let data = Data(copy.diskText.utf8)
        let base = BackupFileName.unsavedCopy(stem: rawStem, stamp: stamp, ext: ext)
        let savedName = try? await files.writeCopy(data, in: folder, base: base, ext: ext, createDirectory: true)
        // 副本里是开头那一刻的字：另存期间字又变了的话，后来的那些不在副本里，照样算没留下
        if savedName != nil {
            latestCopy = copy
            if isDetached, mutationRevision == copy.revision, !hasUnkeptChanges { retireBackup(through: mutationRevision) }
        }
        return savedName
    }
}
