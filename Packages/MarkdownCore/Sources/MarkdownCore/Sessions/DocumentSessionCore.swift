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
    public private(set) var backing: any SessionDocument
    public private(set) var files: any SessionFileSystem
    public let clock: any SessionClock
    public let onFilesChanged: () -> Void

    public let id: SessionID
    public private(set) var logicalPath: WorkspacePath
    public private(set) var isMarkdown: Bool

    public var fileURL: URL { backing.fileURL }

    /// 更新仅大小写或 NFC/NFD 写法变化后的显示路径（不断开、不重建预览）。
    public func refreshPathSpelling(_ newPath: WorkspacePath) {
        guard !isClosed, !newPath.isSpelledLike(logicalPath) else { return }
        logicalPath = newPath
        isMarkdown = newPath.isMarkdown
        backing.isMarkdown = newPath.isMarkdown
        backupOrigin = currentOrigin?()
        backUpNow()
    }

    /// 所在的外部文件夹并到了别处，跟过去。
    public func updateLogicalPath(_ newPath: WorkspacePath) {
        logicalPath = newPath
        isMarkdown = newPath.isMarkdown
        backing.isMarkdown = newPath.isMarkdown
        // 断开的旧页只换路径：原址上后来可能是别人的文件，备份记着的原件不能重取。
        if !isDetached { backupOrigin = currentOrigin?() }
        backUpNow()
    }

    /// 已经核准关闭、系统文稿还没关完的：只换路径，不再写备份。
    func followClosedPath(_ newPath: WorkspacePath) { logicalPath = newPath }

    /// 这个会话打开的是不是 `url` 那个文件（会话池用：同一个逻辑路径后来指向了别的原件时，旧会话不能借出去）。
    public func matchesFile(at url: URL) -> Bool {
        if fileURL == url { return true }
        return files.sameFile(fileURL, url)
    }

    private var state = State()
    public var phase: Phase { state.phase(dirty: hasUnsavedChanges) }
    public var isLoaded: Bool {
        if case .loaded = state.load { return true }
        return false
    }
    public private(set) var isDownloadingFromICloud = false
    public var loadError: String? {
        if case .failed(let message, _) = state.load { return message }
        return nil
    }
    public var failedDueToICloudDownload: Bool {
        if case .failed(_, let download) = state.load { return download }
        return false
    }
    /// 供预览页、大纲、缩略图按需刷新，不把整篇大字符串塞进 SwiftUI 属性。
    public private(set) var textRevision: Int = 0
    /// 原件的编码。不是 UTF-8 的只读：旧编码由用户核对文字、确认「转为 UTF-8 并编辑」后才能写，有损坏的不能转换。
    public var encoding = DocumentEncoding.utf8 {
        didSet { updateWriteGateAndEditableState() }
    }
    /// 外部磁盘已修改且本地存在未保存编辑时置为 true，由界面展示冲突横幅并禁止写盘。
    public var hasExternalConflict: Bool {
        get { state.connection == .conflict }
        set {
            if state.changeConnection(to: newValue ? .conflict : .attached) {
                updateWriteGateAndEditableState()
            }
        }
    }
    /// 系统 UIDocument 处于 revert/close 等临时禁编窗口。
    private var isSystemEditingDisabled = false {
        didSet { updateWriteGateAndEditableState() }
    }
    /// 会话和原件断开的原因：原件写不回去了，会话只留着给用户另存一份或放弃（修复重构计划 1B、R6）。
    /// iCloud 异常不再算断开，改为冻结态（`isFrozen`），恢复后由用户点「重新载入」核对（R11）。
    public enum Detachment: Equatable {
        /// 原件在别处被删除（例如另一台设备删除了云端文稿），或者被移出了工作区。
        case deletedRemotely
    }
    /// 和原件断开的原因，没有断开为 nil。一旦断开就不再接上：写盘永久锁住、不再自动保存，
    /// 编辑器停在用户最后看到的样子，离开时没存的改动由用户选另存或放弃（`detach(_:)`）。
    public var detachment: Detachment? { state.detachment }
    /// 和原件断开了（原件在别处被删或移走），见 `detachment`。
    public var isDetached: Bool { detachment != nil }
    public var isFrozen: Bool {
        if case .frozen = state.connection { return true }
        return false
    }
    /// 换了 Apple 账号以后留下的旧页：路径没变，可是照着这条路径、照里面的相对链接去找，找到的是新账号里同名的。
    public var isFromAnotherAccount: Bool {
        (isDetached || isFrozen) && backupOrigin?.isFromAnotherAccount(than: currentOrigin?()) == true
    }
    public var frozenGeneration: UInt64? {
        if case .frozen(let generation) = state.connection { return generation }
        return nil
    }

    public enum FrozenReloadTarget: Equatable, Sendable {
        /// 原件在磁盘上且已就位，可打开核对。
        case ready(URL)
        /// 确认原件不存在（既无正文也无合法占位符）。
        case confirmedMissing
        /// 占位符下载失败/超时或文件暂时读不到，保留原冻结会话与备份待重试。
        case temporarilyUnavailable
        /// 本次重载的容器代次已过期或被取消。
        case stale
    }

    public enum ReloadFrozenOutcome: Equatable, Sendable {
        /// 重新载入时 iCloud 又不正常或代次已变：保持冻结。
        case stayedFrozen
        /// 这一篇暂时载入不了（下载失败、读不到、停在文件协调上，或有未存改动而云端还没有原件）：
        /// 保持冻结与备份，可再试，不阻断其余正常文稿。
        case temporarilyUnavailable
        /// 无未存改动且原件存在：已换用全新 UIDocument 重新载入。
        case reloadedClean
        /// 有未存改动、账号一致且原件指纹未变：接回编辑并恢复自动保存。
        case resumedDirty
        /// 有未存改动且原件在别处改过、整份换过文件（文件标识变了），或存在系统冲突版本：进入冲突状态。
        case enteredConflict
        /// 有未存改动且磁盘内容已与本机一致：静默标为已保存并清理备份。
        case alreadySaved
        /// 有未存改动但账号或容器代次不符：转为 R6 只读断开页。
        case detachedReadOnly
        /// 无未存改动且原件不在：已关闭会话，界面按「找不到」处理。
        case cleanOriginalMissing
        /// 会话已关闭或不在冻结态。
        case skipped
    }

    /// 暂存期只收变化信号，不让新文稿写盘或替换编辑器。最终决议使用整批核对后的正文和身份。
    @MainActor
    private final class StagedFrozenReload {
        enum Target {
            case missing
            case detach
            case opened(URL, any SessionDocument, any SessionFileSystem)
        }

        let generation: UInt64
        let target: Target
        let initialRevision: Int
        let initialText: String
        var changedDuringRead = false
        var readDate: Date?

        init(_ generation: UInt64, _ target: Target, revision: Int, text: String) {
            self.generation = generation
            self.target = target
            self.initialRevision = revision
            self.initialText = text
            if case .opened(_, let doc, _) = target {
                doc.onPresentedItemDidChange = { [weak self] in self?.changedDuringRead = true }
                doc.onExternalReload = { [weak self] _ in self?.changedDuringRead = true }
            }
        }

        var freshDoc: (any SessionDocument)? {
            if case .opened(_, let doc, _) = target { return doc }
            return nil
        }
    }

    @ObservationIgnored private var unresolvedFrozenConflict = false
    @ObservationIgnored private var frozenHadUnsavedChanges = false
    @ObservationIgnored private var frozenBaselineFingerprint: Data?
    @ObservationIgnored private var frozenLegacyEncoding: String?
    @ObservationIgnored private var stagedReload: StagedFrozenReload?

    private func discardStagedReloadSynchronously() {
        guard let staged = stagedReload else { return }
        stagedReload = nil
        if let doc = staged.freshDoc { closeStagedDocument(doc) }
    }

    /// 暂存的文稿先锁死，再在后台关，谁都不等它。
    private func closeStagedDocument(_ doc: any SessionDocument) {
        unwireBackingCallbacks(doc)
        doc.lockWritesPermanently()
        doc.clearChanges()
        if !doc.isOriginalClosed {
            Task { _ = await doc.closeOriginal() }
        }
    }

    /// iCloud 异常时同步冻结：在任何 await 之前永久锁死旧 UIDocument 写盘、停自动保存与下载、保留编辑器内容并写本地备份。
    /// 已经永久断开（原件被删或移走）或已关闭的会话保持原状；已收到真实外部移动锁写的直接落定为断开。
    @discardableResult
    public func freeze(generation: UInt64) -> Bool {
        guard !isClosed, !isDetached else { return false }
        discardStagedReloadSynchronously()
        if state.pendingMoveSequence != nil {
            detachIfMoved()
            return false
        }
        if !isFrozen {
            frozenHadUnsavedChanges = hasUnsavedChanges
            // 冲突时新文稿持有远端版本，不能拿它覆盖用户编辑时的原始基线。
            unresolvedFrozenConflict = hasExternalConflict || state.resolving
            if frozenBaselineFingerprint == nil { (frozenBaselineFingerprint, frozenLegacyEncoding) = baseline }
            if backupOrigin == nil {
                backupOrigin = currentOrigin?()
            }
        } else if hasUnsavedChanges {
            frozenHadUnsavedChanges = true
        }
        guard state.changeConnection(to: .frozen(generation: generation)) else { return false }
        externalCheckTimer?.cancel()
        externalCheckTimer = nil
        state.checkingRemoval = false
        autosaveTask?.cancel()
        autosaveTask = nil
        downloadTask?.cancel()
        downloadTask = nil
        isDownloadingFromICloud = false
        abandonReads()
        // 容器断开过，旧 UIDocument 永久锁死，绝不再用它写盘；后续解冻必须重新打开全新 UIDocument。
        backing.lockWritesPermanently()
        updateWriteGateAndEditableState()
        backUpNow()
        return true
    }

    private enum UnfreezeAccountCheck {
        case matches(BackupOrigin)
        /// 身份暂时读不出或尚未确认：保留冻结和备份，不能接回也不能轻率判为换号断开。
        case uncertain
        /// 明确换号或容器代次不符：转只读断开。
        case mismatch
    }

    private static func checkAccountForUnfreeze(
        saved: BackupOrigin?,
        current: BackupOrigin?,
        accountChanged: Bool
    ) -> UnfreezeAccountCheck {
        guard !accountChanged, let saved else { return .mismatch }
        guard let current else { return .uncertain }
        guard saved.generation == current.generation else { return .mismatch }
        if saved.generation != nil || saved.account != nil || current.account != nil {
            guard let savedAccount = saved.account, !savedAccount.isEmpty else { return .mismatch }
            guard let currentAccount = current.account, !currentAccount.isEmpty else { return .uncertain }
            guard SyncAccountIdentity.isSame(savedAccount, currentAccount) else { return .mismatch }
        }
        guard PathIdentity.equalsDiskURL(saved.url, current.url, caseSensitive: true) else { return .mismatch }
        return .matches(current)
    }

    /// 第一阶段只打开文稿。返回nil表示已暂存，整批就绪后再决定是否接回。
    func prepareUnfreezeAndReload(
        expectedGeneration: UInt64,
        target: FrozenReloadTarget,
        sampleCurrentOrigin: (URL) -> BackupOrigin?,
        accountChanged: Bool,
        step: FrozenReloadStep,
        makeFreshDocument: ((URL) -> (document: any SessionDocument, files: any SessionFileSystem))?
    ) async -> ReloadFrozenOutcome? {
        await waitForOpening()
        return await operations.run(rejectingWith: .stayedFrozen) {
            guard !isClosed, isFrozen else { return .skipped }
            guard frozenGeneration == expectedGeneration, step.isCurrent else { return .stayedFrozen }
            discardStagedReloadSynchronously()
            let revision = mutationRevision
            let text = latestTextSnapshot()
            @MainActor func stage(_ target: StagedFrozenReload.Target) -> ReloadFrozenOutcome? {
                stagedReload = StagedFrozenReload(expectedGeneration, target, revision: revision, text: text)
                return nil
            }
            let url: URL
            switch target {
            case .stale: return .stayedFrozen
            case .temporarilyUnavailable:
                if hasUnsavedChanges && accountChanged { return stage(.detach) }
                return .temporarilyUnavailable
            case .confirmedMissing: return stage(.missing)
            case .ready(let ready): url = ready
            }

            if hasUnsavedChanges {
                switch Self.checkAccountForUnfreeze(
                    saved: recoveryBase?.origin ?? backupOrigin, current: sampleCurrentOrigin(url), accountChanged: accountChanged
                ) {
                case .uncertain: return .stayedFrozen
                case .mismatch: return stage(.detach)
                case .matches: break
                }
            }
            unwireBackingCallbacks(backing)
            backing.lockWritesPermanently()
            backing.clearChanges()
            if !backing.isOriginalClosed {
                let old = backing
                guard await step.waiting(for: { await old.closeOriginal() }) == true else { return .temporarilyUnavailable }
            }
            guard !isClosed, frozenGeneration == expectedGeneration, step.isCurrent else {
                return isClosed ? .skipped : .stayedFrozen
            }
            guard let (doc, newFiles) = makeFreshDocument?(url) ?? self.makeFreshDocument(at: url) else {
                return .stayedFrozen
            }
            doc.isMarkdown = isMarkdown
            doc.isWriteBlocked = true
            doc.chosenEncoding = backing.chosenEncoding
            guard let opened = await step.waiting(
                for: { await doc.openOriginal() }, late: { [weak self] _ in self?.closeStagedDocument(doc) }
            ) else { return isClosed ? .skipped : .stayedFrozen }
            guard !isClosed, frozenGeneration == expectedGeneration, step.isCurrent else {
                closeStagedDocument(doc)
                return isClosed ? .skipped : .stayedFrozen
            }
            guard opened else {
                closeStagedDocument(doc)
                if newFiles.fileExists(at: url) || newFiles.isPlaceholder(at: url) || !newFiles.isParentAccessible(for: url) {
                    return .temporarilyUnavailable
                }
                return stage(.missing)
            }
            return stage(.opened(url, doc, newFiles))
        }
    }

    /// 其他文稿打开时原件可能又改过。正文和时间来自同一次协调读取，不能把旧正文配上最新修改时间。
    func verifyStagedReload(expectedGeneration: UInt64, step: FrozenReloadStep) async -> ReloadFrozenOutcome? {
        await operations.run(rejectingWith: .stayedFrozen) {
            guard let staged = stagedReload, staged.generation == expectedGeneration, step.isCurrent else {
                return isClosed ? .skipped : .stayedFrozen
            }
            guard case .opened(let url, let doc, let newFiles) = staged.target else { return nil }
            staged.changedDuringRead = false
            let disk = await step.waiting { try? await newFiles.read(at: url, version: false) } ?? nil
            guard staged === stagedReload, frozenGeneration == expectedGeneration, step.isCurrent else {
                return isClosed ? .skipped : .stayedFrozen
            }
            guard let disk, !staged.changedDuringRead, !doc.isWriteLockedPermanently,
                  doc.latestPresentedEvent == 0, doc.fileURL == url else {
                discardStagedReloadSynchronously()
                return .temporarilyUnavailable
            }
            if SessionBackup.digest(disk.data) != doc.lastSavedContents.text.fingerprint {
                doc.acceptDiskContents(DecodedDocumentText(decoding: disk.data, preferring: doc.chosenEncoding))
            }
            staged.readDate = disk.modDate
            return nil
        }
    }

    /// 第二阶段不再让出主线程。重读期间又有变化的文稿保留冻结，等待下一次重试。
    func commitStagedReload(
        expectedGeneration: UInt64, accountChanged: Bool, sampleCurrentOrigin: (URL) -> BackupOrigin?
    ) -> ReloadFrozenOutcome {
        guard let staged = stagedReload, staged.generation == expectedGeneration,
              frozenGeneration == expectedGeneration else { return isClosed ? .skipped : .stayedFrozen }
        guard !operations.isBusy else {
            discardStagedReloadSynchronously()
            return .temporarilyUnavailable
        }
        let latest = latestTextSnapshot()
        if isLoaded && (mutationRevision != staged.initialRevision || !DocumentSaveSnapshot.sameText(latest, staged.initialText)) {
            if mutationRevision == staged.initialRevision { mutationRevision += 1 }
            frozenHadUnsavedChanges = true
            backUpNow()
        }
        func disconnect() -> ReloadFrozenOutcome {
            discardStagedReloadSynchronously()
            detach(.deletedRemotely, backupImmediately: true)
            return .detachedReadOnly
        }
        let saved = recoveryBase?.origin ?? backupOrigin
        let url: URL
        let freshDoc: any SessionDocument
        let freshFiles: any SessionFileSystem
        switch staged.target {
        case .detach: return disconnect()
        case .missing:
            guard hasUnsavedChanges else { return finish(.automatic) ? .cleanOriginalMissing : .stayedFrozen }
            // 重新登录后云端文稿是陆续回来的，这时没有不等于被删了。同一账号的先留着，等用户再点一次或另存。
            switch Self.checkAccountForUnfreeze(
                saved: saved, current: sampleCurrentOrigin(originalURL), accountChanged: accountChanged
            ) {
            case .mismatch: return disconnect()
            case .uncertain:
                discardStagedReloadSynchronously()
                return .stayedFrozen
            case .matches:
                discardStagedReloadSynchronously()
                return .temporarilyUnavailable
            }
        case .opened(let targetURL, let doc, let newFiles):
            url = targetURL
            freshDoc = doc
            freshFiles = newFiles
        }
        guard !staged.changedDuringRead, freshDoc.latestPresentedEvent == 0, !freshDoc.isWriteLockedPermanently,
              freshFiles.modificationDate(at: url) == staged.readDate else {
            discardStagedReloadSynchronously()
            return .temporarilyUnavailable
        }

        let live = sampleCurrentOrigin(url)
        let outcome: ReloadFrozenOutcome
        if hasUnsavedChanges {
            switch Self.checkAccountForUnfreeze(saved: saved, current: live, accountChanged: accountChanged) {
            case .uncertain:
                discardStagedReloadSynchronously()
                return .stayedFrozen
            case .mismatch: return disconnect()
            case .matches(let origin):
                let base = baseline
                let draft = SessionBackup(
                    id: id, revision: mutationRevision, text: latest, logicalPath: logicalPath,
                    origin: saved ?? origin, fingerprint: base.fingerprint, legacyEncoding: base.legacyEncoding, detached: false, tabIDs: savedTabIDs,
                    unresolvedConflict: unresolvedFrozenConflict ? true : nil,
                    isEncodingConfirmed: isConfirmed(base.legacyEncoding)
                )
                let decision = draft.recovery(
                    fingerprint: freshDoc.lastSavedContents.text.fingerprint, encoding: freshDoc.encoding, at: origin
                )
                if decision == .readOnly { return disconnect() }
                if freshDoc.hasConflictVersions || decision == .conflict {
                    outcome = .enteredConflict
                } else {
                    outcome = decision == .alreadySaved ? .alreadySaved : .resumedDirty
                }
            }
        } else {
            if saved?.generation != nil || saved?.account != nil {
                guard live?.account?.isEmpty == false else {
                    discardStagedReloadSynchronously()
                    return .stayedFrozen
                }
            }
            outcome = .reloadedClean
        }
        stagedReload = nil
        installBacking(freshDoc, files: freshFiles, originalURL: url)
        backupOrigin = live ?? currentOrigin?()
        knownDiskModificationDate = staged.readDate
        let diskFingerprint = freshDoc.lastSavedContents.text.fingerprint
        let rev = mutationRevision
        switch outcome {
        case .alreadySaved:
            // 同时记下编辑器原文（保留尾空行）与磁盘版本及指纹，避免已确认保存后仍误报脏并重复写盘。
            freshDoc.recordSavedSnapshot(
                DocumentSaveSnapshot.alreadySaved(
                    editorText: latest,
                    diskText: freshDoc.text,
                    fingerprint: diskFingerprint,
                    revision: rev
                ),
                encoding: freshDoc.encoding
            )
            freshDoc.clearChanges()
            encoding = freshDoc.encoding
            _ = state.changeConnection(to: .attached, allowingExitFromFrozen: true)
            unresolvedFrozenConflict = false
            frozenHadUnsavedChanges = false
            frozenBaselineFingerprint = nil
            frozenLegacyEncoding = nil
            recoveredChanges = false
            recoveryBase = nil
            lastSaveError = nil
            state.copy = nil
            retireBackup(through: rev)
            updateWriteGateAndEditableState()
            return .alreadySaved
        case .resumedDirty:
            _ = state.changeConnection(to: .attached, allowingExitFromFrozen: true)
            unresolvedFrozenConflict = false
            frozenHadUnsavedChanges = false
            frozenBaselineFingerprint = nil
            frozenLegacyEncoding = nil
            recoveryBase = nil
            lastSaveError = nil
            state.copy = nil
            updateWriteGateAndEditableState()
            freshDoc.noteUserEdit()
            backUpNow()
            scheduleAutosave()
            return .resumedDirty
        case .enteredConflict:
            _ = state.changeConnection(to: .conflict, allowingExitFromFrozen: true)
            unresolvedFrozenConflict = true
            frozenHadUnsavedChanges = false
            refreshConflictState()
            updateWriteGateAndEditableState()
            backUpNow()
            return .enteredConflict
        case .reloadedClean:
            let wasLoaded = isLoaded
            let loaded = freshDoc.text
            let textChanged = !wasLoaded || !DocumentSaveSnapshot.sameText(loaded, latestTextSnapshot())
            unresolvedFrozenConflict = false
            frozenHadUnsavedChanges = false
            frozenBaselineFingerprint = nil
            frozenLegacyEncoding = nil
            recoveredChanges = false
            recoveryBase = nil
            lastSaveError = nil
            state.copy = nil
            activeText = loaded
            encoding = freshDoc.encoding
            state.load = .loaded
            let hasConflict = freshDoc.hasConflictVersions
            _ = state.changeConnection(to: hasConflict ? .conflict : .attached, allowingExitFromFrozen: true)
            updateWriteGateAndEditableState()
            if !wasLoaded {
                loadEditors(loaded, snapshot: pendingSnapshot)
            } else if textChanged {
                reloadEditors(loaded)
            }
            textRevision += 1
            if hasConflict {
                refreshConflictState()
                return .enteredConflict
            }
            return .reloadedClean
        default: preconditionFailure("不能安装未通过核对的文稿")
        }
    }

    /// 阶段 2（作废）：整批中途再次异常，关闭暂存的全新 UIDocument 并保持原冻结态。
    func abortStagedReload(expectedGeneration: UInt64) {
        guard stagedReload?.generation == expectedGeneration else { return }
        discardStagedReloadSynchronously()
    }

    private func installBacking(_ freshDoc: any SessionDocument, files freshFiles: any SessionFileSystem, originalURL newURL: URL) {
        backing = freshDoc
        files = freshFiles
        originalURL = newURL
        latestHandledEventSequence = freshDoc.latestPresentedEvent
        // 临时禁编状态跟随具体底层文稿，安装时采用新文稿自身状态，绝不把旧文稿的禁编带过来。
        isSystemEditingDisabled = freshDoc.isEditingDisabled
        didReplaceDocumentBacking(freshDoc)
        wireBackingCallbacks(freshDoc)
    }

    private func unwireBackingCallbacks(_ doc: any SessionDocument) {
        doc.revisionProvider = nil
        doc.textProvider = nil
        doc.onExternalReload = nil
        doc.onSaveRefused = nil
        doc.onPresentedItemDidChange = nil
        doc.onPresentedItemDidMove = nil
        doc.onPresentedItemWillBeDeleted = nil
        doc.onEditingDisabledChanged = nil
        doc.onDidSaveToDisk = nil
    }

    private func wireBackingCallbacks(_ doc: any SessionDocument) {
        let docID = ObjectIdentifier(doc as AnyObject)
        doc.isMarkdown = isMarkdown
        doc.revisionProvider = { [weak self] in self?.mutationRevision ?? 0 }
        doc.textProvider = { [weak self] in self?.latestTextSnapshot() }
        doc.onExternalReload = { [weak self] decoded in
            guard let self, ObjectIdentifier(self.backing as AnyObject) == docID else { return }
            // 没有操作在途就当场换上：系统这时还没放开编辑，用户不会在旧文上接着写。还没载入的没有字可比，修剪占着队列也收下。
            if readingOriginal || !isLoaded || !operations.isBusy { handleExternalReload(decoded) }
            // 系统自行重读和我们的检查谁先读完没有定数，交来的可能已经过期：再排一次检查，最后以磁盘为准。
            if !readingOriginal { scheduleExternalModificationCheck(force: true) }
        }
        doc.onSaveRefused = { [weak self] in
            guard let self, ObjectIdentifier(self.backing as AnyObject) == docID, !self.backing.isWriteBlocked else { return }
            self.reportSaveError()
        }
        doc.onPresentedItemDidChange = { [weak self] in
            guard let self, ObjectIdentifier(self.backing as AnyObject) == docID else { return }
            self.emitFileChange(FileChange(path: self.logicalPath, kind: .updated, sourceSessionID: self.id, forceDiskCheck: true))
        }
        doc.onPresentedItemDidMove = { [weak self] _, newURL, sequence in
            guard let self, ObjectIdentifier(self.backing as AnyObject) == docID else { return }
            self.handlePresentedMove(to: newURL, sequence: sequence)
        }
        doc.onPresentedItemWillBeDeleted = { [weak self] sequence in
            guard let self, ObjectIdentifier(self.backing as AnyObject) == docID else { return }
            self.handlePresentedDeletion(sequence: sequence)
        }
        doc.onEditingDisabledChanged = { [weak self] disabled in
            guard let self, ObjectIdentifier(self.backing as AnyObject) == docID else { return }
            self.isSystemEditingDisabled = disabled
            // 系统自己重读完，先清掉改动标记再放开编辑。编辑器里还有没存的字就补标，系统的自动保存才带得上
            if !disabled, !backing.hasUnsavedChanges, hasUnsavedChanges { backing.noteUserEdit() }
        }
        doc.onDidSaveToDisk = { [weak self] in
            guard let self, ObjectIdentifier(self.backing as AnyObject) == docID else { return }
            self.noteDocumentDidSave()
        }
    }
    /// 判定外部删除/移动前等待一小段（与 VS Code 一致，100ms），防止原子写入误报。
    public static let externalRemovalCheckDelay = 100

    /// 外部移动通知给出的新地址（仅用于横幅「打开新位置」，绝不往此地址写旧会话内容）。
    public var movedToURL: URL? { state.movedToURL }
    /// 是否正在 100ms 核对外部删除或移动。
    public var isCheckingExternalRemoval: Bool { state.checkingRemoval }
    /// 已收到真实外部移动回调、已永久锁写、正等 100ms 完成断开。
    public var isPendingExternalMoveDetach: Bool { state.pendingMoveSequence != nil && !isDetached }

    @ObservationIgnored private var latestHandledEventSequence: UInt64 = 0
    @ObservationIgnored private var removalGeneration: UInt64 = 0
    /// 旧稿的相对链接、预览与备份不能随呈现者的物理地址漂移。
    @ObservationIgnored public private(set) var originalURL: URL
    @ObservationIgnored var onSpellingChange: ((WorkspacePath) -> Bool)?
    @ObservationIgnored private var pendingMovedToURL: URL?
    /// 所在的外部文件夹换了地方时断开的，照新地址算它应该移去了哪。只是推断，等移动通知证实（`handlePresentedMove`）。
    @ObservationIgnored private var expectedMove: URL?
    @ObservationIgnored private var externalCheckTimer: SessionTimer?
    @ObservationIgnored var onDetach: ((DocumentSessionCore) -> Void)?
    @ObservationIgnored var onWillUnbindPath: ((DocumentSessionCore) -> Void)?
    /// 统一文件变化通道出口（由会话池接入；独立使用会话时为空，直接落到本会话处理）。
    @ObservationIgnored var onFileChange: ((FileChange) -> Void)?
    @ObservationIgnored var isCloudUnavailableForSession: (() -> Bool)?
    @ObservationIgnored var isWorkspaceInaccessible: ((WorkspacePath) -> Bool)?
    public var lastSaveError: String? {
        get { state.saveError }
        set { state.saveError = newValue }
    }
    @ObservationIgnored public private(set) var activeText: String = ""
    @ObservationIgnored private var knownDiskModificationDate: Date?
    @ObservationIgnored private var debounceTask: SessionTimer?
    @ObservationIgnored private var autosaveTask: SessionTimer?
    @ObservationIgnored private var openingTask: Task<Void, Never>?
    @ObservationIgnored private var downloadTask: Task<URL, Error>?
    @ObservationIgnored private let operations = SessionOperationQueue()
    @ObservationIgnored private var readingOriginal = false
    /// 文字每被改一次就同步加一（键入、整篇换文字、确认转成 UTF-8）。读盘这些异步操作回来后靠它看期间有没有新输入；
    /// 不能用 `textRevision`：键入时它要等 260 毫秒防抖才变，这段时间里的输入会漏掉。
    @ObservationIgnored public private(set) var mutationRevision = 0
    public var isClosed: Bool { state.exit != nil }
    @ObservationIgnored public private(set) var pendingSnapshot: SavedViewportSnapshot?
    /// 这一篇单独设的显不显示行号；没设过为 nil，照设置里的来。用户改它走 `SessionPool.setShowsLineNumbers`，那里会记下来。
    public internal(set) var showsLineNumbers: Bool? {
        didSet { if showsLineNumbers != oldValue { lineNumbersDidChange() } }
    }
    public init(
        id: SessionID = SessionID(),
        logicalPath: WorkspacePath,
        document: any SessionDocument,
        files: any SessionFileSystem,
        clock: any SessionClock = SystemSessionClock(),
        onFilesChanged: @escaping () -> Void = {}
    ) {
        self.id = id
        self.logicalPath = logicalPath
        self.isMarkdown = logicalPath.isMarkdown
        self.backing = document
        self.originalURL = document.fileURL
        self.files = files
        self.clock = clock
        self.onFilesChanged = onFilesChanged
        self.isSystemEditingDisabled = document.isEditingDisabled
        wireBackingCallbacks(self.backing)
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
    @ObservationIgnored private var lastRecordedWriteID: UUID?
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
        let base = baseline
        let draft = SessionBackup(
            id: id, revision: mutationRevision, text: latestTextSnapshot(), logicalPath: logicalPath,
            origin: origin, fingerprint: base.fingerprint, legacyEncoding: base.legacyEncoding,
            detached: isDetached || state.pendingMoveSequence != nil || (!isFrozen && (state.checkingRemoval || backing.isWriteLockedPermanently)),
            tabIDs: savedTabIDs,
            unresolvedConflict: (hasExternalConflict || unresolvedFrozenConflict) ? true : nil,
            isEncodingConfirmed: isConfirmed(base.legacyEncoding)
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

    /// 本机的字是照着哪一版原件写的。指纹和编码要取自同一版，恢复时靠这两样认原件。
    private var baseline: (fingerprint: Data, legacyEncoding: String?) {
        if let recoveryBase { return (recoveryBase.fingerprint, recoveryBase.legacyEncoding) }
        if let frozenBaselineFingerprint { return (frozenBaselineFingerprint, frozenLegacyEncoding) }
        let saved = backing.lastSavedContents
        return (saved.text.fingerprint, saved.encoding.legacyName)
    }

    /// 备份里只记真的，没有就空着（`SessionBackup.isEncodingConfirmed`）。
    private func isConfirmed(_ legacyEncoding: String?) -> Bool? {
        legacyEncoding != nil && legacyEncoding == backing.chosenEncoding ? true : nil
    }

    private func finishRecovery(_ draft: SessionBackup) {
        pendingRecovery = nil
        savedTabIDs = draft.tabIDs
        mutationRevision = draft.revision
        backupRequested = true
        if isFrozen {
            recoveryBase = draft
            unresolvedFrozenConflict = draft.unresolvedConflict == true
            frozenBaselineFingerprint = draft.fingerprint
            frozenLegacyEncoding = draft.legacyEncoding
            frozenHadUnsavedChanges = true
            backupOrigin = draft.origin
            activeText = draft.text
            recoveredChanges = true
            encoding = .utf8
            state.load = .loaded
            showsRecoveryNotice = true
            updateWriteGateAndEditableState()
            loadEditors(activeText, snapshot: pendingSnapshot)
            textRevision += 1
            return
        }
        let current = currentOrigin?()
        var decision: SessionBackup.Recovery = .readOnly
        // 正在核对原件还在不在的，此刻在原来的地址上看得到才接着恢复（多半是被整份换过）；看不到的照没了算，备份留着。
        if isLoaded, !isDetached, !state.checkingRemoval || isOriginalInPlace, draft.origin.sameLocation(current) {
            decision = draft.recovery(
                fingerprint: backing.lastSavedContents.text.fingerprint, encoding: backing.encoding, at: current
            )
        }
        if decision == .alreadySaved {
            refreshFileIdentity()
            retireBackup(through: draft.revision)
        } else {
            if decision == .readOnly { detach(.deletedRemotely, backupImmediately: false) }
            if decision == .conflict { hasExternalConflict = true }
            if decision == .readOnly || decision == .conflict { recoveryBase = draft }
            activeText = draft.text
            recoveredChanges = true
            encoding = .utf8
            state.load = .loaded
            showsRecoveryNotice = true
            if !isDetached && !hasExternalConflict {
                backing.noteUserEdit()
                scheduleAutosave()
            }
        }
        loadEditors(activeText, snapshot: pendingSnapshot)
        textRevision += 1
        // 恢复途中所在的外部文件夹并到了别处，那时还不能写备份，这里补上
        if draft.logicalPath != logicalPath { backUpNow() }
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
    open func replaceInEditors(_ text: String, edit: TextEdit?) {}
    open func reloadEditors(_ text: String) {}
    open func updateEditors(resignKeyboard: Bool) {}
    open func lineNumbersDidChange() {}
    open func notifySaveError(_ message: String) {}
    open func releaseEditorControllers(notIn activeWindowIDs: Set<UUID>) {}
    open func releaseEditorController(for windowID: UUID) {}
    open func releaseResources() {}
    /// 粘贴、拖进来的附件开始存了，链接还没进正文。
    open var hasPendingAttachments: Bool { false }
    open func waitForAttachments() async {}
    open func moveAccess(to url: URL) {}
    open func makeFreshDocument(at url: URL) -> (document: any SessionDocument, files: any SessionFileSystem)? { nil }
    open func didReplaceDocumentBacking(_ newDocument: any SessionDocument) {}
    open func requestCloudUpdate() {}
    open func downloadBeforeOpening() -> Task<URL, Error>? { nil }
    open func isCancelledDownload(_ error: Error) -> Bool { error is CancellationError }
    open func readConflictVersions() -> Bool { backing.hasConflictVersions }
    open func viewportSnapshot(for windowID: UUID? = nil) -> SavedViewportSnapshot {
        pendingSnapshot ?? SavedViewportSnapshot(caretOffset: 0)
    }

    /// 编辑器要拆了，把它停的地方记回会话。之后再存位置、再在别的窗口打开都从这里接着，不会退回当初打开时的那一份：
    /// 划掉 App 时先断开窗口、拆编辑器，随后又存一次位置，那时已经没有编辑器可问。
    public func keepPlace(_ snapshot: SavedViewportSnapshot) { pendingSnapshot = snapshot }

    public func documentStateChanged(inConflict: Bool, savingError: Bool) {
        guard !isClosed, !isDetached, !isFrozen else { return }
        if inConflict, !state.resolving { refreshConflictState() }
        if savingError, !backing.isWriteBlocked, !state.writingOriginal { reportSaveError() }
    }

    // MARK: - 写盘闸门与能否编辑

    /// 和原件断开：永久锁死写盘、停掉排着的自动保存，保留横幅与「另存副本」（见 `detachment`）。
    /// 已经断开的不改原因，先到的为准。
    public func detach(_ reason: Detachment, movedToURL: URL? = nil) {
        detach(reason, movedToURL: movedToURL, backupImmediately: true)
    }

    func detach(_ reason: Detachment, movedToURL: URL? = nil, backupImmediately: Bool) {
        guard !isClosed, !isDetached else { return }
        externalCheckTimer?.cancel()
        externalCheckTimer = nil
        state.checkingRemoval = false
        state.pendingMoveSequence = nil
        state.movedToURL = (reason == .deletedRemotely ? movedToURL : nil)
        pendingMovedToURL = nil
        backing.lockWritesPermanently()
        guard state.changeConnection(to: .detached(reason)) else { return }
        abandonReads()
        updateWriteGateAndEditableState()
        autosaveTask?.cancel()
        onDetach?(self)
        // 断开时的提前补写可能失败，原定的一秒备份仍要执行。
        if backupImmediately { backUpNow() }
    }

    /// 已收到真实外部移动、还没核对完的，当场落定为断开。冻结、所在的外部文件夹换了地方时用：
    /// 接着等核对的话，页面会一直锁着、没有横幅，要到下一次巡检才有结论。返回有没有断开。
    @discardableResult
    func detachIfMoved() -> Bool {
        guard state.pendingMoveSequence != nil, !isClosed, !isDetached else { return false }
        detach(.deletedRemotely, movedToURL: pendingMovedToURL)
        return isDetached
    }

    // MARK: - 外部移动与删除（R6：不跟随，先等 100ms 核对）

    private func emitFileChange(_ event: FileChange) {
        if let onFileChange {
            onFileChange(event)
            return
        }
        switch event.kind {
        case .added:
            break
        case .updated:
            scheduleExternalModificationCheck(force: event.forceDiskCheck)
        case .deleted:
            detach(.deletedRemotely, movedToURL: event.movedToURL)
            onFilesChanged()
        }
    }

    private static func isTrashURL(_ url: URL) -> Bool {
        let components = url.pathComponents
        return components.contains(".Trash")
            || components.contains(".Trashes")
            || components.contains("Recently Deleted")
    }

    /// 呈现者编号只由协调队列发放。扫描和定时器另用自己的代次，不能消耗、确认尚未投递的通知。
    private func acceptPresentedEvent(_ sequence: UInt64) -> Bool {
        guard !isClosed, !isDetached, !isFrozen, sequence > latestHandledEventSequence,
              sequence == backing.latestPresentedEvent else { return false }
        latestHandledEventSequence = sequence
        return true
    }

    func reconcilePresentation() {
        guard let event = backing.lastCompletedPresentation, event.sequence > latestHandledEventSequence else { return }
        if let destination = event.destination {
            handlePresentedMove(to: destination, sequence: event.sequence)
        } else {
            handlePresentedDeletion(sequence: event.sequence)
        }
    }

    /// 所在的外部文件夹换了地方，原来的地址对不上了：断开。移动通知可能还没到，记下它应该在哪。
    func detachFromOldAddress(expecting url: URL?) {
        detach(.deletedRemotely)
        expectedMove = url
    }

    private func handlePresentedMove(to newURL: URL, sequence: UInt64) {
        // 断开以后移动通知才到，说的正是推断的那个地方：横幅补上「打开新位置」。别的地址不认，可能是后来占用旧名的另一个文件
        if isDetached, state.movedToURL == nil, let expectedMove, PathIdentity.equalsDiskURL(newURL, expectedMove) {
            state.movedToURL = newURL
        }
        guard acceptPresentedEvent(sequence) else { return }
        if Self.isTrashURL(newURL) {
            finishRemoval(movedTo: nil)
            return
        }

        if !backing.isWriteLockedPermanently, state.pendingMoveSequence == nil {
            // 回收时呈现者地址可能指向隐藏文件。只有回到正文地址才允许再存。
            if logicalPath.isInICloud || files.isPlaceholder(at: originalURL),
               PathIdentity.equalsDiskURL(newURL, ICloudPlaceholder.placeholderURL(forRealURL: originalURL)) {
                beginRemovalCheck()
                requestCloudUpdate()
                return
            }
            if PathIdentity.isCaseOrNFCOnlyChange(from: originalURL, to: newURL), adoptSpelling(of: newURL) {
                resumeAfterVerification()
                onFilesChanged()
                return
            }
        }

        backing.lockWritesPermanently()
        state.pendingMoveSequence = sequence
        pendingMovedToURL = newURL
        onWillUnbindPath?(self)
        beginRemovalCheck()
    }

    /// 仅大小写或NFC/NFD写法变化：先让池按原ID核准新槽位，一次改完索引、快照和窗口。新槽位已有另一篇时绝不覆盖，返回false。
    private func adoptSpelling(of newURL: URL) -> Bool {
        let updatedPath = logicalPath.container.appending(newURL.lastPathComponent)
        guard onSpellingChange?(updatedPath) != false else { return false }
        originalURL = newURL
        moveAccess(to: newURL)
        refreshPathSpelling(updatedPath)
        return true
    }

    private func handlePresentedDeletion(sequence: UInt64) {
        guard acceptPresentedEvent(sequence) else { return }
        if backing.isWriteLockedPermanently {
            state.pendingMoveSequence = sequence
            pendingMovedToURL = nil
            onWillUnbindPath?(self)
        }
        beginRemovalCheck()
    }

    public func scheduleExternalAbsenceVerification() {
        guard !isClosed, !isDetached, !isFrozen, !state.checkingRemoval else { return }
        beginRemovalCheck()
    }

    private func beginRemovalCheck() {
        state.checkingRemoval = true
        autosaveTask?.cancel()
        updateWriteGateAndEditableState()
        backUpNow()
        externalCheckTimer?.cancel()
        removalGeneration &+= 1
        let generation = removalGeneration
        externalCheckTimer = clock.schedule(afterMilliseconds: Self.externalRemovalCheckDelay) { [weak self] in
            guard let self, generation == removalGeneration else { return }
            externalCheckTimer = nil
            retryRemovalCheck()
        }
    }

    /// 首次核对后仍不可达，保留暂停和原事件。再收到变化或全局巡检时重试，不忙等。
    func retryRemovalCheck() {
        guard state.checkingRemoval, externalCheckTimer == nil, !isClosed, !isDetached, !isFrozen,
              latestHandledEventSequence == backing.latestPresentedEvent,
              isCloudUnavailableForSession?() != true else { return }
        // 说原件没了、移走了，要等文件夹扫到、列得出。原件就在原来的地址上是当场看到的，不用等：
        // 够不够得到看的是上一次扫描，文件夹恢复以后不一定再扫，一直等着就什么通知都不读，也存不进。
        guard isWorkspaceInaccessible?(logicalPath) != true || isOriginalInPlace else { return }
        // 只改写法的移动通知可能被随后的删除通知盖过（只处理最新一条）。呈现者已在新写法上，这里补上，
        // 否则下面按原地址核对永远对不上，会话一直停在核对中、不能保存也没有横幅。
        if state.pendingMoveSequence == nil, !backing.isWriteLockedPermanently,
           !PathIdentity.equalsDiskURL(originalURL, fileURL, caseSensitive: true),
           PathIdentity.isCaseOrNFCOnlyChange(from: originalURL, to: fileURL) {
            let respelled = fileURL
            if adoptSpelling(of: respelled) {
                onFilesChanged()
            } else {
                backing.lockWritesPermanently()
                state.pendingMoveSequence = latestHandledEventSequence
                pendingMovedToURL = respelled
                onWillUnbindPath?(self)
            }
        }
        if state.pendingMoveSequence != nil {
            let target = pendingMovedToURL
            let vanished = target.map { !files.fileExists(at: $0) && files.fileExists(at: originalURL) } ?? false
            finishRemoval(movedTo: vanished ? nil : target)
            return
        }
        guard !backing.isWriteLockedPermanently, files.isParentAccessible(for: originalURL) else { return }
        guard PathIdentity.equalsDiskURL(originalURL, fileURL, caseSensitive: true) else {
            requestCloudUpdate()
            return
        }
        if files.isPlaceholder(at: originalURL) {
            requestCloudUpdate()
            resumeAfterVerification(checkDisk: false)
        } else if files.fileExists(at: originalURL) {
            resumeAfterVerification()
        } else {
            finishRemoval(movedTo: nil)
        }
    }

    /// 没有移动过，原来的地址上看得到正文。
    private var isOriginalInPlace: Bool {
        state.pendingMoveSequence == nil && !backing.isWriteLockedPermanently
            && PathIdentity.equalsDiskURL(originalURL, fileURL, caseSensitive: true)
            && files.isParentAccessible(for: originalURL) && files.fileExists(at: originalURL) && !files.isPlaceholder(at: originalURL)
    }

    private func resumeAfterVerification(checkDisk: Bool = true) {
        externalCheckTimer?.cancel()
        externalCheckTimer = nil
        state.checkingRemoval = false
        // 先解除会话的暂停，再让呈现者补记这段时间的输入。
        updateWriteGateAndEditableState()
        backing.confirmTemporaryPause(latestHandledEventSequence)
        if isLoaded, hasPendingChanges {
            // 核对期间照常输入，但写盘闸门关着，这些字只在编辑器和备份里。确认原件还在以后补记一次。
            backing.noteUserEdit()
            refreshFileIdentity()
            backUpNow()
            scheduleAutosave()
        }
        if checkDisk {
            emitFileChange(FileChange(path: logicalPath, kind: .updated, sourceSessionID: id, forceDiskCheck: true))
        }
    }

    private func finishRemoval(movedTo url: URL?) {
        backing.lockWritesPermanently()
        onWillUnbindPath?(self)
        emitFileChange(FileChange(path: logicalPath, kind: .deleted, movedToURL: url, sourceSessionID: id))
        if onFileChange != nil { onFilesChanged() }
    }

    public var canEdit: Bool {
        !isClosed && !state.closing && !encoding.isReadOnly && !hasExternalConflict
            && !isSystemEditingDisabled && !isDetached && !isFrozen && !state.resolving
            && !backing.isWriteLockedPermanently
    }

    private func updateWriteGateAndEditableState() {
        backing.isWriteBlocked = isClosed || hasExternalConflict || encoding.isReadOnly || isDetached || isFrozen || state.checkingRemoval
        let resignKeyboard = isClosed || hasExternalConflict || encoding.isReadOnly || isDetached || isFrozen || state.closing || state.resolving || state.pendingMoveSequence != nil
        updateEditors(resignKeyboard: resignKeyboard)
    }

    public func waitForOpening() async { await openingTask?.value }

    // MARK: - 打开

    /// 异步打开 UIDocument 并加载至所有已挂接的编辑器，恢复上次光标与滚动位置。
    @discardableResult
    public func startOpening(snapshot: SavedViewportSnapshot?) -> Task<Void, Never> {
        if let openingTask { return openingTask }
        guard !isClosed, !isLoaded, (!isDetached && !isFrozen) || pendingRecovery != nil else { return Task {} }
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
        guard !isClosed, !isDetached, !isFrozen, !state.closing, !isLoaded else { return nil }
        if let openingTask { return openingTask }
        return startOpening(snapshot: pendingSnapshot)
    }

    /// 等的时候情况变了，还要不要接着打开。正在关的不用载入了；还没恢复完的例外：里面有没存的字，载入了才存得进去、关得掉。
    private var shouldKeepOpening: Bool { !isClosed && !isFrozen && (!state.closing || pendingRecovery != nil) }

    private func openDocument(snapshot: SavedViewportSnapshot?) async {
        // 关稿取消了下载：读不读得出还不知道，恢复留着，由关稿重新发起（`closeInQueue`）。当成读不出就误断开了。
        var wasInterrupted = false
        defer {
            openingTask = nil
            if let recovery = pendingRecovery, !isClosed, !wasInterrupted {
                finishRecovery(recovery)
            }
        }
        pendingSnapshot = snapshot
        state.load = .opening

        if pendingRecovery != nil && (isDetached || isFrozen) { return }
        if let task = downloadBeforeOpening() {
            isDownloadingFromICloud = true
            downloadTask = task
            do {
                _ = try await task.value
                downloadTask = nil
                isDownloadingFromICloud = false
            } catch {
                downloadTask = nil
                isDownloadingFromICloud = false
                // 取消了的不看报的是什么错：下载那边可能晚一步，报成下载失败
                wasInterrupted = state.closing && !isFrozen && (task.isCancelled || isCancelledDownload(error))
                if !isClosed, !isFrozen, !wasInterrupted {
                    state.load = .failed(error.localizedDescription, download: true)
                }
                return
            }
            guard shouldKeepOpening else { return }
        }

        // 上次打开到一半离开过，系统文稿可能已经开着，不能再打开一次：撞上它自己重读，App就退出（见`noteAdoptedDiskDate`）。
        var success = true
        if backing.isOriginalClosed { success = await backing.openOriginal() }
        guard shouldKeepOpening else { return }
        if success {
            let loaded = backing.text
            activeText = loaded
            encoding = backing.encoding

            if pendingRecovery == nil {
                refreshFileIdentity()
                loadEditors(loaded, snapshot: snapshot)
            }
            state.load = .loaded
            textRevision += 1
            noteOriginalOpened()
            if backing.hasConflictVersions {
                refreshConflictState()
            }
        } else {
            state.load = .failed("无法读取“\(logicalPath.name)”，请检查文件是否存在或具有访问权限。", download: false)
        }
    }

    /// 系统文稿打开了，手上是它读到的那一版，记下和那一版一起读的修改时间。读完到这里别处可能又存过，补查一次：
    /// 途中来过通知的强制读盘（`runScheduledCheck`），没有通知的看时间变没变。
    private func noteOriginalOpened() {
        knownDiskModificationDate = backing.fileModificationDate
        scheduleExternalModificationCheck()
    }

    // MARK: - 非 UTF-8 文稿：换编码、转成 UTF-8

    /// 原件的字节怎么读成文字：选过编码的照选的读。会话里读到的原件都走这里，不然同样的字节两处读出两样，会误报冲突。
    public func decode(_ data: Data) -> DecodedDocumentText {
        DecodedDocumentText(decoding: data, preferring: backing.chosenEncoding)
    }

    /// 能不能换编码、转成 UTF-8。和原件断开或处于 iCloud 冻结态的会话停在用户最后看到的样子：这时放开编辑只会多出一笔存不进去的改动。
    public var canChooseEncoding: Bool {
        isLoaded && !isClosed && !isDetached && !isFrozen && !backing.isWriteLockedPermanently && encoding.isSelectable
            && !hasExternalConflict && !state.closing && !state.converting && !state.checkingRemoval && state.pendingMoveSequence == nil
            && !hasUnsavedChanges
    }

    public var isConvertingToUTF8: Bool { state.converting }

    /// 能换编码的只读稿的原始字节，编码菜单照它列。换了内容，`textRevision`跟着变，界面靠它知道要重新取。
    public var originalBytes: Data? {
        _ = textRevision
        return backing.originalBytes
    }

    /// 换一种编码显示，只换显示，不动原件。照手上的字节重读，读不通的不换。
    @discardableResult
    public func chooseEncoding(_ id: String) -> Bool {
        guard canChooseEncoding, let bytes = backing.originalBytes,
              let decoded = DecodedDocumentText(decoding: bytes, as: id) else { return false }
        backing.chosenEncoding = id
        // 换了以后，照着原来的字问的「转为 UTF-8」作废
        mutationRevision += 1
        applyReloadedContents(decoded)
        return true
    }

    public enum ConversionOutcome: Equatable, Sendable {
        case converted
        /// 等的时候文稿变了、关了，或者原件已经不是用户看到的那些字。
        case outdated
        case unreadable
        /// 原件没能另存，没有转换。
        case copyFailed
    }

    /// 把现在按 `id` 显示的字转成 UTF-8，放开编辑。先把原件的字节原样另存在旁边，存不下就不转：编码选错了、
    /// 有几个字节其实是坏的，都还找得回来。
    /// `shown` 是用户核对文字时的 `textRevision`：弹窗开着、或者在队列里等的时候原件在别处换了，正文跟着换，那些字没人看过，不能转。
    @discardableResult
    public func convertToUTF8AndEdit(from id: String, showing shown: Int? = nil) async -> ConversionOutcome {
        let shown = shown ?? textRevision
        return await operations.run(cancellable: true, rejectingWith: .outdated) {
            var isCurrent: Bool { !Task.isCancelled && canChooseEncoding && encoding.shownAs == id && textRevision == shown }
            guard isCurrent else { return .outdated }
            // 从这里起不能再换编码，也不能再发起一次
            let revision = mutationRevision
            state.converting = true
            let outcome = await copyOriginal(shownAs: id)
            state.converting = false
            guard case .success(let (decoded, date)) = outcome else {
                if case .failure(let reason) = outcome, reason != .outdated, isCurrent { return reason == .unreadable ? .unreadable : .copyFailed }
                // 原件变了：照平常的办法载入新的
                _ = await checkDiskForChanges(force: true)
                return .outdated
            }
            // 另存期间原件又在别处改了的，系统重读排在这次操作后面，到时按有未保存的更改处理，进冲突
            guard isCurrent, mutationRevision == revision else { return .outdated }
            backing.chosenEncoding = id
            backing.acceptDiskContents(decoded)
            noteAdoptedDiskDate(date)
            mutationRevision += 1
            encoding = .utf8
            backing.noteUserEdit()
            scheduleBackup()
            scheduleAutosave()
            textRevision += 1
            onFilesChanged()
            return .converted
        }
    }

    private enum CopyFailure: Error { case outdated, unreadable, copyFailed }

    /// 重新读一遍原件，确认读出来还是屏幕上那些字，再原样另存。返回读到的这一版。
    private func copyOriginal(shownAs id: String) async -> Result<(DecodedDocumentText, Date?), CopyFailure> {
        let target = ConflictTarget(self)
        guard let disk = await coordinatedReadDataWithModDate() else { return .failure(target.isCurrent ? .unreadable : .outdated) }
        guard target.isCurrent, let decoded = DecodedDocumentText(decoding: disk.data, as: id),
              DocumentSaveSnapshot.sameText(decoded.text, latestTextSnapshot()) else { return .failure(.outdated) }
        let ext = target.url.pathExtension.isEmpty ? "" : ".\(target.url.pathExtension)"
        let base = BackupFileName.originalBeforeConversion(
            stem: target.url.deletingPathExtension().lastPathComponent, stamp: FileNameTimestamp.compact(clock.now), ext: ext
        )
        do {
            _ = try await files.writeCopy(
                disk.data, in: target.url.deletingLastPathComponent(), base: base, ext: ext, createDirectory: false, guarding: target
            )
        } catch { return .failure(target.isCurrent ? .copyFailed : .outdated) }
        return .success((decoded, disk.modDate))
    }

    // MARK: - 成批改写

    public enum RewriteOutcome: Equatable, Sendable {
        case rewritten
        /// 本来就不用改。
        case unchanged
        /// 此刻改不了：没载入、只读、有冲突、断开了，或者等的时候一直在变。一个字没动。
        case refused
        /// 原件没能留一份，没有改。
        case copyFailed
        /// 改了，没存进去：字在编辑器和备份里，照平常存不进的提示。
        case notSaved
    }

    /// 成批改写轮到打开着的这一篇：没存的字先存好，原件的字节交给 `keep` 留一份，留住了才换上 `change` 交回的正文、存盘。
    /// `change` 交回 nil 是不用改。`keep` 另收到将要写进去的字节，以后凭它认出有没有再改过。编辑器里能撤销。
    public func rewrite(
        _ change: @MainActor (String) -> String?, keeping keep: @MainActor (_ original: Data, _ written: Data) async -> Bool
    ) async -> RewriteOutcome {
        await operations.run(cancellable: true, rejectingWith: .refused) {
            var canRewrite: Bool { isLoaded && canEdit && !state.checkingRemoval && !Task.isCancelled }
            // 等着读原件、留原件的时候又打了字，或者原件在别处改了，照新的重来
            for _ in 0..<3 {
                guard canRewrite else { return .refused }
                guard change(latestTextSnapshot()) != nil else { return .unchanged }
                guard await flushInQueueResult() == .saved, canRewrite else { return .refused }
                let target = ConflictTarget(self)
                guard let disk = await coordinatedReadDataWithModDate(), canRewrite else { return .refused }
                guard SessionBackup.digest(disk.data) == backing.lastSavedContents.text.fingerprint else {
                    _ = await checkDiskForChanges(force: true)
                    continue
                }
                guard let new = change(latestTextSnapshot()) else { continue }
                let written = Data(DocumentSaveSnapshot(editorText: new, isMarkdown: backing.isMarkdown).diskText.utf8)
                guard await keep(disk.data, written) else { return .copyFailed }
                guard target.isCurrent, canRewrite else { continue }
                applyExternalBatchReplacement(new)
                return await flushInQueueResult() == .saved ? .rewritten : .notSaved
            }
            return .refused
        }
    }

    // MARK: - 保存（同一时刻只有一笔）

    /// 显式落盘保存（写到 `backing.fileURL`）。返回 true 表示离开这篇文稿是安全的：没有要存的改动，或者已经存好。
    ///
    /// 有冲突没处理、和原件断开了（在别处被删、iCloud 用不了）时一律返回 false，哪怕本机没有未保存的改动：关页、切文稿、文件操作据此拦下，
    /// 不会当成「没什么要存的」悄悄放过（作者定，2026-12-15）。未确认转换的非 UTF-8 文稿写盘一直是锁着的，
    /// 但没有改动时照常返回 true，所以这里不能把「写盘是否锁着」提到「有没有改动」前面去判断。
    ///
    /// 轮到时才取编辑器全文。已经排队的连续请求合并，保存途中有新输入则在本次操作内补存。
    @discardableResult
    public func flushSaveIfNeeded() async -> Bool {
        if isClosed { return true }
        guard !operations.isReentrant, !Task.isCancelled else { return false }
        let countsAsSaving = !isDetached && !isFrozen && !hasExternalConflict
            && (pendingRecovery != nil || hasUnsavedChanges || state.writingOriginal)
        if countsAsSaving { state.saveRequests += 1 }
        defer { if countsAsSaving { state.saveRequests -= 1 } }
        return await operations.save { await flushInQueue() }
    }

    /// 关闭、保留本机版本已经占有队列，必须直接调用这里，不能排在自己后面。
    private func flushInQueue(overwriting backedUp: Data? = nil) async -> Bool {
        await flushInQueueResult(overwriting: backedUp) == .saved
    }

    private func flushInQueueResult(overwriting backedUp: Data? = nil) async -> SessionSaveResult {
        if pendingRecovery != nil { await waitForOpening() }
        var startedSaves = 0
        while true {
            // 正在核对原件还在不在、又没有要存的字（没载入成的页也算）：没有什么会丢，不算存不进。
            // 不然它们会挡住关闭、改名和移除文件夹。没恢复完的稿前面已经等过，关闭时还会再核一次。
            if state.checkingRemoval, !isClosed, !isDetached, !isFrozen, !hasExternalConflict, !hasUnsavedChanges,
               !Task.isCancelled { return .saved }
            guard !isClosed, !isDetached, !isFrozen, !backing.isWriteLockedPermanently, state.pendingMoveSequence == nil, !state.checkingRemoval, !Task.isCancelled else {
                if state.pendingMoveSequence != nil || state.checkingRemoval || isFrozen { backUpNow() }
                return .failed
            }
            guard !hasExternalConflict else {
                backUpNow()
                return .failed
            }
            guard isLoaded, hasPendingChanges else { return .saved }
            guard !backing.isWriteBlocked, startedSaves < Self.maxFollowUpSaves else {
                backUpNow()
                return .failed
            }
            startedSaves += 1
            let result = await performSave(backedUp: startedSaves == 1 ? backedUp : nil)
            if result != .saved { return result }
        }
    }

    private static let maxFollowUpSaves = 8

    private func performSave(backedUp: Data?) async -> SessionSaveResult {
        state.writingOriginal = true
        state.saveRequests += 1
        defer {
            state.writingOriginal = false
            state.saveRequests -= 1
        }
        _ = await checkDiskForChanges()
        guard !isClosed, !isDetached, !isFrozen, resolvingTarget?.isCurrent != false, !Task.isCancelled else { return .failed }
        guard !hasExternalConflict, !backing.isWriteBlocked else {
            backUpNow()
            return .failed
        }
        guard hasPendingChanges else { return .saved }
        // 云端文稿实际写盘前复核实时账号、容器代次与目标地址，防止通知尚未投递时写错账号。
        if let savedOrigin = backupOrigin, savedOrigin.generation != nil || savedOrigin.account != nil,
           let sampleOrigin = currentOrigin
        {
            guard savedOrigin.sameLocation(sampleOrigin()) else {
                backUpNow()
                return .failed
            }
        }
        // 总闸：原件有读不出的字节时，只有冲突处理先把原始字节另存过了才能覆盖
        guard backedUp != nil || backing.lastSavedContents.encoding.isIntact else {
            hasExternalConflict = true
            backUpNow()
            return .failed
        }
        var retriedUnchanged = false
        while true {
            let expected = backedUp ?? backing.lastSavedContents.text.fingerprint
            switch await backing.saveOriginal(overwriting: expected) {
            case .saved:
                guard !isClosed, !isDetached, !isFrozen else {
                    backUpNow()
                    return .failed
                }
                noteDocumentDidSave()
                return .saved
            case .diskChanged:
                // 协调区内读到的字节已不是核准覆盖的版本。即使时间戳相同也要重新读取。
                let check = await checkDiskForChanges(force: true)
                // 外部仅改了BOM或换行符但归一化后正文一致：基线指纹刚已同步，普通保存重试一次，不误进冲突。
                if backedUp == nil, !retriedUnchanged, check == .unchanged,
                   !isClosed, !isDetached, !isFrozen, !Task.isCancelled, !hasExternalConflict, !backing.isWriteBlocked,
                   backing.lastSavedContents.text.fingerprint != expected
                {
                    retriedUnchanged = true
                    guard hasPendingChanges else { return .saved }
                    continue
                }
                if !isClosed, !isDetached, !isFrozen, hasPendingChanges {
                    hasExternalConflict = true
                    backUpNow()
                }
                return .diskChanged
            case .failed:
                if !backing.isWriteBlocked, !isFrozen, !Task.isCancelled { reportSaveError() }
                return .failed
            }
        }
    }

    /// 每次落盘（这里发起的保存和 UIDocument 自己的自动保存）之后记下这次写出的修改时间。
    /// 时间是写盘队列上紧跟着写入读的（`MarkdownDocument.writeContents`），不在主线程另外读一次：
    /// 那样会把这期间别处的修改时间一起当成已知的。
    private func noteDocumentDidSave() {
        guard !isClosed, !isDetached, !isFrozen else { return }
        lastSaveError = nil
        let saved = backing.lastSavedContents.text
        if let version = saved.revision,
           saved.writeID != nil ? saved.writeID != lastRecordedWriteID : version > lastRecordedSave
        {
            lastRecordedWriteID = saved.writeID
            lastRecordedSave = max(lastRecordedSave, version)
            if !hasExternalConflict {
                recoveryBase = nil
                frozenBaselineFingerprint = nil
                frozenLegacyEncoding = nil
                unresolvedFrozenConflict = false
                frozenHadUnsavedChanges = false
            }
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
        // 原件已经是 UTF-8 了，选过的编码用完了
        if backing.lastSavedContents.encoding == .utf8 { backing.chosenEncoding = nil }
    }

    /// 编辑器里的文字和上次存进磁盘的不一样，或者 UIDocument 标着有改动。不看会话载入完没有，所以只在这个文件里用：
    /// 别处一律问 `hasUnsavedChanges`，免得文稿还没打开就被当成有改动（修复重构计划 1B）。
    private var hasPendingChanges: Bool {
        recoveredChanges || (isFrozen && frozenHadUnsavedChanges) || backing.lastSavedContents.text.hasUnsavedChanges(
            in: latestTextSnapshot(), documentIsDirty: documentIsDirty
        )
    }

    /// 系统的改动标记，或者已经确认转成 UTF-8、原件还是旧编码。转换不动正文，而标记会被系统自己的重读清掉，所以另看两边的编码。
    private var documentIsDirty: Bool {
        backing.hasUnsavedChanges || (encoding == .utf8 && backing.lastSavedContents.encoding.legacyName != nil)
    }

    /// 编辑器里有还没存进磁盘的改动（没载入完的会话不算，免得还没打开就弹补救框）。
    public var hasUnsavedChanges: Bool {
        isLoaded && hasPendingChanges
    }

    /// 保留依据必须对应当前版本和全文。编辑器的正文可能先于变化通知到达。
    private var hasCurrentCopy: Bool {
        state.hasCopy(revision: mutationRevision, text: latestTextSnapshot())
    }

    /// 未恢复完的稿不能当作空稿。仍连接原件时，只有本次补救明确选择另存才允许用副本结束会话。
    private var automaticExit: State.Exit? {
        guard pendingRecovery == nil else { return nil }
        if !hasUnsavedChanges { return .saved }
        return (isDetached || isFrozen) && hasCurrentCopy ? .copied : nil
    }

    public var hasUnkeptChanges: Bool { automaticExit == nil }

    /// 修剪不能促成保存、跳过恢复、打断冲突处理、另存或外部删除/移动核对，也不占着队列等附件。
    var canPrune: Bool {
        !isClosed && !state.closing && !state.resolving && !isSaving && !isSavingCopy && !state.checkingRemoval
            && !hasExternalConflict && !hasPendingAttachments && !hasUnkeptChanges
    }

    /// 断开或冻结后只需补救未留下的更改。打开失败时不把空白错误页当成改动。
    public var needsAttentionBeforeLeaving: Bool {
        switch phase {
        case .closed: return false
        case .modified, .saving, .conflict: return true
        case .opening, .saved: return pendingRecovery != nil
        case .failed, .detached, .frozen: return hasUnkeptChanges
        }
    }

    /// `flushSaveIfNeeded()` 返回 false 时这篇文稿离不开的原因，关页、切文稿的补救框按它给文案。
    public var unsavedCloseReason: UnsavedCloseReason {
        if isFrozen { return .iCloudFrozen }
        switch detachment {
        case .deletedRemotely: return .deletedRemotely
        case nil: break
        }
        if state.pendingMoveSequence != nil { return .deletedRemotely }
        if hasExternalConflict { return .conflict(hasLocalChanges: hasUnsavedChanges) }
        return .saveFailed
    }

    /// 保存排队和执行期间均为真，供文稿页显示进度。
    public var isSaving: Bool { state.writingOriginal || state.saveRequests > 0 }
    public var isSavingCopy: Bool { state.copyRequests > 0 }

    private func reportSaveError() {
        backUpNow()
        guard lastSaveError == nil else { return }
        let message = "无法保存“\(logicalPath.name)”，请检查磁盘空间或权限。"
        lastSaveError = message
        notifySaveError(message)
    }

    // MARK: - 关闭

    @ObservationIgnored private var didReleaseResources = false

    /// 保存或关闭失败时保留会话和访问权限，供用户解决冲突或重试。
    @discardableResult
    public func closeDocument() async -> Bool {
        await closeDocument(pruning: false)
    }

    /// `stillUnused`：修剪用，会话又被窗口借走时为false。
    func closeDocument(pruning: Bool, stillUnused: @escaping () -> Bool = { true }) async -> Bool {
        // 要写的话保存自己会核对磁盘，前面的巡检不用等：原件停在协调上，要移除它所在的文件夹也得关得掉。
        if !pruning { stopChecks() }
        let closed = await closeInQueue(pruning: pruning, stillUnused: stillUnused)
        if !pruning, !closed { scheduleExternalModificationCheck(force: true) }
        return closed
    }

    private func closeInQueue(pruning: Bool, stillUnused: @escaping () -> Bool) async -> Bool {
        await operations.run(cancellable: true, rejectingWith: false) {
            // 正在存的附件连同链接都进了正文再锁编辑器：先锁的话，图片存下了，链接插不进去。等的时候照常能写。
            if !pruning, !isClosed { await waitForAttachments() }
            if isClosed {
                await closeOriginalWithoutSaving()
                return true
            }
            guard !Task.isCancelled, !pruning || (stillUnused() && canPrune) else { return false }
            state.closing = true
            updateWriteGateAndEditableState()
            let closed = await saveAndCloseDocument(pruning: pruning, stillUnused: stillUnused)
            state.closing = false
            updateWriteGateAndEditableState()
            guard !closed else { return true }
            if !isLoaded, openingTask == nil, !isClosed {
                if let recovery = pendingRecovery, isDetached || isFrozen {
                    // 取消下载以后又断开、冻结了，不会再打开：当场恢复成只读页，排在后面的操作才看得到没存的字。
                    finishRecovery(recovery)
                } else if !isDetached, !isFrozen, loadError == nil {
                    // 取消了下载，却没关成（修剪时又被借走、还有没恢复完的字）：重新打开。
                    startOpening(snapshot: pendingSnapshot)
                }
            }
            // 操作取消了，没存的字接着自动保存：前面停掉的那次可能就是它。
            if Task.isCancelled, hasUnsavedChanges { scheduleAutosave() }
            return false
        }
    }

    /// 不关了：发起关稿的文件操作停住了。存盘还停着的，当场放开编辑器接着写，没存进去的字由随后的自动保存存。
    /// 那次存盘回来也不往下关（`flushInQueueResult`看到取消就停）。系统文稿已经在关的来不及了，关完由页面重新打开。
    func stopClosing() {
        guard state.closing, state.writingOriginal else { return }
        state.closing = false
        updateWriteGateAndEditableState()
        scheduleAutosave()
    }

    private func saveAndCloseDocument(pruning: Bool, stillUnused: () -> Bool) async -> Bool {
        downloadTask?.cancel()
        await openingTask?.value
        await waitForAttachments()
        // 等待附件时可能又插入了链接，或者又被窗口借走。修剪到此为止，保留新输入排好的备份和自动保存。
        if pruning && (needsAttentionBeforeLeaving || state.checkingRemoval || !stillUnused()) { return false }
        debounceTask?.cancel()
        autosaveTask?.cancel()
        // 文件操作要主动存好再关。保存循环已经等完在途保存、补存新输入并核对冲突。
        if !pruning, !(await flushInQueue()) { return false }
        if !backing.isOriginalClosed, !(await backing.closeOriginal()) {
            // 系统关闭途中若有晚到输入（听写、写作工具），autosave被拦下返回false；
            // 若系统文稿已被关上须重开并补备份，且不把晚到输入误报成磁盘权限或空间错。
            await reopenOriginalAfterRefusedClose()
            if hasPendingChanges {
                backUpNow()
            } else {
                reportSaveError()
            }
            return false
        }
        // 系统关闭本身也会让出主线程。晚到的输入必须留给用户补救，修剪期间又被借走的也留下：
        // 这两种都要重新打开原件，之后照常保存。
        guard !pruning || stillUnused(), finish(.automatic) else {
            await reopenOriginalAfterRefusedClose()
            backUpNow()
            return false
        }
        releaseResources()
        didReleaseResources = true
        return true
    }

    /// 系统文稿已经关上、会话却留下了。重开时UIDocument把读到的内容交给 `handleExternalReload` 判别：
    /// 原件没变就留着本机的字，在别处改过就进冲突。打不开时系统文稿保持关闭，之后保存失败会提示，字仍在会话和备份里。
    private func reopenOriginalAfterRefusedClose() async {
        guard backing.isOriginalClosed, !isClosed, !isDetached, !isFrozen, isLoaded else { return }
        readingOriginal = true
        defer { readingOriginal = false }
        guard await backing.openOriginal(), !isClosed, !isDetached, !isFrozen else { return }
        noteOriginalOpened()
        if hasPendingChanges, !hasExternalConflict {
            backing.noteUserEdit()
            scheduleAutosave()
        }
    }

    enum Release {
        case automatic
        case copy(revision: Int)
        /// `text`：用户回答时看到的正文，nil 表示不核对（只有测试和直接调用的放弃这样用）。
        case discard(revision: Int, text: String?)
    }

    /// 在同一拍检查依据并停止收取输入。所有关闭路径都在这里决定能否离池。
    private func finish(_ release: Release) -> Bool {
        guard !isClosed, pendingRecovery == nil else { return false }
        switch release {
        case .automatic:
            guard !hasExternalConflict, let automaticExit else { return false }
            state.finish(automaticExit)
        case .copy(let revision):
            guard mutationRevision == revision, hasCurrentCopy else { return false }
            state.finish(.copied)
        case .discard(let revision, let text):
            // 放弃的是用户回答时看到的那一版：版本对上，编辑器里也没有还没通知会话的字。
            guard mutationRevision == revision,
                  text.map({ DocumentSaveSnapshot.sameText($0, latestTextSnapshot()) }) ?? true else { return false }
            state.finish(.discarded)
        }
        externalCheckTimer?.cancel()
        externalCheckTimer = nil
        state.checkingRemoval = false
        state.pendingMoveSequence = nil
        backupTimer?.cancel()
        abandonReads()
        discardStagedReloadSynchronously()
        // 自动关闭的依据成立，备份就没用了（含连着原件时另存、之后断开再关掉的那份）。
        // 另存和放弃由会话池在用户回答以后清理；直接调用的放弃（测试模拟进程结束）不清理。
        if case .automatic = release { retireBackup(through: mutationRevision) }
        updateWriteGateAndEditableState()
        return true
    }

    /// 用户确认放弃后关闭系统文稿。备份清理由会话池负责。
    public func discardAndCloseDocument() async {
        guard beginClosingWithoutSaving(.discard(revision: mutationRevision, text: nil), onClosing: {}) else { return }
        await completeClosingWithoutSaving()
    }

    /// 断开后的自动关闭。换号时已知有未留下的字，不等停在协调上的保存或副本，保留原会话。
    func closeIfKept(stillAllowed: () -> Bool = { true }) async -> Bool {
        guard isClosed || !hasUnkeptChanges else { return false }
        return await operations.run(rejectingWith: false) {
            if !isClosed {
                await waitForAttachments()
                guard isClosed || (stillAllowed() && finish(.automatic)) else { return false }
            }
            await closeOriginalWithoutSaving()
            return true
        }
    }

    /// 同一拍核准并停止收取输入，核准了才调用 `onClosing`。返回true以后必须接着 `completeClosingWithoutSaving()`。
    func beginClosingWithoutSaving(_ release: Release, onClosing: () -> Void) -> Bool {
        guard !operations.isReentrant, !state.closing, !state.resolving, finish(release) else { return false }
        onClosing()
        return true
    }

    /// 从没打开成功，也没有备份等着恢复：里面什么都没有，当场算关掉。系统文稿在后台收尾，打开停在协调上的也不等。
    func closeIfNeverOpened() -> Bool {
        guard !isClosed, !isLoaded, pendingRecovery == nil,
              beginClosingWithoutSaving(.automatic, onClosing: {}) else { return false }
        Task { await completeClosingWithoutSaving() }
        return true
    }

    func completeClosingWithoutSaving() async {
        await operations.run(rejectingWith: ()) { await closeOriginalWithoutSaving() }
    }

    /// 放弃是同步核准的，已经排队的关稿和放弃后的收尾，谁先轮到谁负责关系统文稿。
    private func closeOriginalWithoutSaving() async {
        guard !didReleaseResources else { return }
        downloadTask?.cancel()
        await openingTask?.value
        await waitForAttachments()
        debounceTask?.cancel()
        autosaveTask?.cancel()
        backing.clearChanges()
        if !backing.isOriginalClosed { _ = await backing.closeOriginal() }
        releaseResources()
        didReleaseResources = true
    }

    // MARK: - 比对磁盘上的版本

    private enum DiskCheckOutcome {
        case skipped, readFailed, unchanged, conflict, reloaded
    }

    /// 排进本篇队列、不等它轮到。最多排一轮还没开始的检查，后到的并进去，要强制读盘的把那一轮升成强制。
    @ObservationIgnored private var scheduledCheck: Task<Void, Never>?
    @ObservationIgnored private var scheduledCheckForces = false

    /// 文件通知和全局巡检用：发起方不等。本篇停在协调上时，重扫、iCloud状态处理和别的文稿照常往下走。
    /// 返回的任务在这一轮检查做完时结束，供测试等待。
    @discardableResult
    public func scheduleExternalModificationCheck(force: Bool = false) -> Task<Void, Never> {
        if force { scheduledCheckForces = true }
        if let scheduledCheck { return scheduledCheck }
        // 脱离发起方的任务局部值：即使从保存回调发出，也作为独立操作排在后面。
        let task = Task<Void, Never>.detached { [weak self] in
            await self?.runScheduledCheck()
        }
        scheduledCheck = task
        return task
    }

    private func runScheduledCheck() async {
        await operations.run(cancellable: true, rejectingWith: ()) {
            guard !Task.isCancelled else { return }
            // 开始以后到的请求要另排一轮：这一轮可能已经读过盘。
            scheduledCheck = nil
            let force = scheduledCheckForces
            // 还没载入的查不了，要强制读盘的留到载入以后（`noteOriginalOpened`）
            if isLoaded { scheduledCheckForces = false }
            await checkInQueue(force: force)
        }
    }

    private func checkInQueue(force: Bool) async {
        retryRemovalCheck()
        guard isLoaded, !isClosed, !isDetached, !isFrozen, !backing.isWriteLockedPermanently,
              state.pendingMoveSequence == nil, !state.checkingRemoval, !Task.isCancelled else { return }
        requestCloudUpdate()
        if backing.hasConflictVersions {
            refreshConflictState()
            return
        }
        // 文件变化通知可能晚到或碰上同一时间戳，强制协调读取；常规巡检先按修改时间短路，写入前仍有指纹核对兜底。
        _ = await checkDiskForChanges(force: force)
    }

    /// 外部只改了换行符或BOM，正文判为没变：基线换成磁盘当前的字节，返回指纹变没变。
    /// 变了的话调用方要补写备份：重启恢复按原始字节比，备份里还记着旧指纹就会误进冲突（备份没什么要留时不写）。
    private func adoptDiskFingerprint(_ fingerprint: Data) -> Bool {
        guard fingerprint != backing.lastSavedContents.text.fingerprint else { return false }
        backing.recordDiskFingerprint(fingerprint)
        return true
    }

    @discardableResult
    private func checkDiskForChanges(force: Bool = false) async -> DiskCheckOutcome {
        guard isLoaded, !isClosed, !isDetached, !isFrozen, !backing.isWriteLockedPermanently,
              state.pendingMoveSequence == nil, !state.checkingRemoval, !hasExternalConflict else { return .skipped }
        let statDate = currentDiskModificationDate()
        guard force || statDate != knownDiskModificationDate else { return .skipped }
        // 修改时间变了不等于内容变了，读出来比内容。内容和修改时间在同一次协调读取里拿：
        // 分两次的话，读完内容再看时间时文件可能又被改了一次，没读到的那一版就被当成已知的了
        let address = fileURL
        guard let disk = await coordinatedReadDataWithModDate() else { return .readFailed }
        // 读的时候原件在外面只改了大小写，会话跟着换了地址，旧名字上也许又放了另一个文件，读到的是那一份：不算数，按现在的地址再读
        guard PathIdentity.equalsDiskURL(address, fileURL, caseSensitive: true) else {
            scheduleExternalModificationCheck(force: true)
            return .skipped
        }
        // 读盘期间会话可能关了、和原件断开了，或者 UIDocument 自己先重读并报了冲突
        guard isLoaded, !isClosed, !isDetached, !isFrozen, !backing.isWriteLockedPermanently,
              state.pendingMoveSequence == nil, !state.checkingRemoval, !hasExternalConflict else { return .skipped }
        let decoded = decode(disk.data)
        let diskDate = disk.modDate
        // 判别用的是读完这一刻编辑器里的文字，读盘期间的新输入已经算在里面
        switch classifyDiskContents(decoded) {
        case .unchanged:
            // 只是修改时间变了（或仅BOM/换行符差异）：编辑器里的文字、没保存的输入、文末留着的空行都不动，不重载，
            // 但须同步当前磁盘的原始字节指纹，免得下次保存协调核对误判外部修改。
            let fingerprintChanged = adoptDiskFingerprint(decoded.fingerprint)
            knownDiskModificationDate = diskDate
            // 同样的内容可能被整份换过（iCloud 重新下载、别的 App 原样写回），备份跟上现在的文件标识
            refreshFileIdentity()
            if fingerprintChanged { backUpNow() }
            // UIDocument 自己记的修改时间只在没有未保存改动时跟上；有改动时由接下来的保存更新
            if !hasPendingChanges, !backing.isOriginalClosed {
                backing.fileModificationDate = diskDate
            }
            return .unchanged
        case .conflict:
            hasExternalConflict = true
            refreshConflictState()
            return .conflict
        case .reloaded:
            // 判别和载入在同一拍里做完，中间没有 await，载入的一定是判别时看到的那个状态
            applyReloadedContents(decoded)
            noteAdoptedDiskDate(diskDate)
            return .reloaded
        }
    }

    /// 编辑器换成了磁盘上的这一版：会话和系统文稿都记下它的修改时间。系统文稿回到前台时拿自己记的和磁盘比，不一样就再重读一遍。
    ///
    /// 不叫系统文稿重读（`UIDocument.revert`）：文件在别处改了以后它会自己读，什么时候开始由它定，
    /// 而同一篇不许同时有两次打开或重读，撞上就抛异常、进程退出（TestFlight 构建 50～52）。
    private func noteAdoptedDiskDate(_ date: Date?) {
        knownDiskModificationDate = date
        if let date, !backing.isOriginalClosed { backing.fileModificationDate = date }
    }

    /// 读修改时间统一走 `MarkdownDocument.contentModificationDate(of:)`，和写盘、协调读取时读到的是同一个口径。
    private func currentDiskModificationDate() -> Date? {
        files.modificationDate(at: fileURL)
    }

    // MARK: - 冲突处理

    @ObservationIgnored private var resolvingTarget: ConflictTarget?

    /// 三种冲突处理的入口条件：在冲突里，没有别的冲突处理在跑，会话没关、也没在关，没和原件断开。
    /// 保存与冲突处理已共用同一条会话队列，等待中的保存不再阻拦发起冲突处理。
    public var canStartConflictResolution: Bool {
        hasExternalConflict && !state.resolving && isStillResolvable
    }

    /// 备份、替换、重载或保留本机版本是一次操作，不能让另一次保存或关闭插在中间。
    public func resolveConflictInQueue(_ action: @MainActor () async -> Void) async {
        guard canStartConflictResolution else { return }
        let target = ConflictTarget(self)
        await operations.run(cancellable: true, rejectingWith: ()) {
            guard !Task.isCancelled, target.isCurrent, beginConflictResolution() else { return }
            resolvingTarget = target
            defer {
                resolvingTarget = nil
                endConflictResolution()
            }
            await action()
        }
    }

    public var conflictTarget: ConflictTarget? { resolvingTarget }

    public func saveLocalConflictVersion(overwriting fingerprint: Data) async -> SessionSaveResult {
        guard state.resolving, operations.isReentrant, isStillResolvable else { return .failed }
        let startingBacking = backing
        let target = resolvingTarget
        hasExternalConflict = false
        backing.noteUserEdit()
        let result = await flushInQueueResult(overwriting: fingerprint)
        // 失败收尾只恢复仍属于当次冲突操作的会话，绝不覆盖中途发生的冻结或断开。
        if result != .saved,
           !isClosed, !isDetached, !isFrozen,
           backing as AnyObject === startingBacking as AnyObject,
           target?.isCurrent != false
        {
            hasExternalConflict = true
        }
        return result
    }

    /// 开始一次冲突处理：满足入口条件就记下「正在处理冲突」（期间编辑器禁编、冲突状态的抖动不重锁写盘），返回 true；
    /// 不满足返回 false，什么都不改。返回 true 以后必须配一次 `endConflictResolution()`（用 `defer`）。
    func beginConflictResolution() -> Bool {
        guard canStartConflictResolution, !state.writingOriginal else { return false }
        state.resolving = true
        updateWriteGateAndEditableState()
        return true
    }

    func endConflictResolution() {
        state.resolving = false
        updateWriteGateAndEditableState()
    }

    /// 冲突处理中途等过读写以后再看一次：会话关了、正在关、冻结了或和原件断开了，就不再写盘、不再改编辑器。
    public var isStillResolvable: Bool {
        !isClosed && !state.closing && !isDetached && !isFrozen && !state.checkingRemoval && !backing.isWriteLockedPermanently
            && backing.permitsAccountWrite
            && latestHandledEventSequence == backing.latestPresentedEvent && resolvingTarget?.isCurrent != false
    }

    /// 冲突处理定下以哪一版为准之后，记下这一版在磁盘上的修改时间，下次比对从它算起；没读到（nil）就现读一次。
    public func noteKnownDiskModificationDate(_ date: Date?) {
        knownDiskModificationDate = date ?? currentDiskModificationDate()
    }

    /// 本机还没存进磁盘的改动，按存盘时的写法编成数据，留冲突副本用；没有改动为 nil。
    public var unsavedLocalDataForBackup: Data? {
        hasPendingChanges
            ? Data(DocumentSaveSnapshot(editorText: latestTextSnapshot(), isMarkdown: isMarkdown).diskText.utf8)
            : nil
    }

    /// 冲突处理已经让磁盘上的原件成了要留的那一版之后收尾（「重新载入磁盘版本」「选用某个冲突版本」共用）：
    /// 再读一遍原件，编辑器换成读到的那一版（备份之后磁盘可能又变了），没读成才用 `fallback`；再记下修改时间、看还剩不剩冲突版本、
    /// 通知文件列表。读盘期间会话关了，或者和原件断开了，就什么都不改。
    /// - Parameter modDate: `fallback` 那一版的修改时间，没读成时用；也没有的话留空，下次比对一定会去读。
    public func finishConflictResolutionAdoptingDisk(fallback: DecodedDocumentText, modDate: Date?) async {
        guard isStillResolvable else { return }
        let target = ConflictTarget(self)
        let reread = await coordinatedReadDataWithModDate()
        guard isStillResolvable, target.isCurrent else { return }
        retireBackup(through: mutationRevision)
        applyReloadedContents(reread.map { decode($0.data) } ?? fallback)
        noteAdoptedDiskDate(reread.map(\.modDate) ?? modDate)
        refreshRemainingConflictStateAfterResolution()
        onFilesChanged()
    }

    /// 一次冲突处理做完以后：还有没处理的冲突版本就留在冲突里，没有了才清掉冲突标记。
    public func refreshRemainingConflictStateAfterResolution() {
        guard !isClosed, !isDetached, !isFrozen else { return }
        hasExternalConflict = readConflictVersions()
        if !hasExternalConflict {
            recoveryBase = nil
            frozenBaselineFingerprint = nil
            frozenLegacyEncoding = nil
            unresolvedFrozenConflict = false
            frozenHadUnsavedChanges = false
        }
    }

    // MARK: - 整篇换文字

    /// 把整篇文字换成新的：最近取过编辑器的那个窗口记进撤销栈，别的窗口跟着换；标脏，排 2 秒后自动保存。
    /// 从大纲里删掉一节、在预览里点待办走这里，`edit` 是改的那一段；测试也拿它模拟一次编辑。
    public func applyExternalBatchReplacement(_ newText: String, edit: TextEdit? = nil) {
        guard isLoaded, canEdit, !DocumentSaveSnapshot.sameText(newText, latestTextSnapshot()) else { return }
        mutationRevision += 1
        activeText = newText
        replaceInEditors(newText, edit: edit)
        backing.noteUserEdit()
        textRevision += 1
        scheduleBackup()
        if !isFrozen && !isDetached {
            scheduleAutosave()
        }
    }

    /// 在预览里点了待办的方框，改源码里那一个字。`shown` 是预览上画着的正文：和此刻的不一样，行号就对不上，会改到别的地方，不改。
    /// 交回改好的正文和它的 `textRevision`。没改成为 nil，方框留在原来的样子。
    public func setTask(_ isDone: Bool, onLine line: Int, of shown: String) -> (text: String, revision: Int)? {
        guard isLoaded, canEdit, DocumentSaveSnapshot.sameText(shown, latestTextSnapshot()),
              let change = TaskList.setting(isDone, onLine: line, of: shown) else { return nil }
        applyExternalBatchReplacement(change.text, edit: change.edit)
        return (change.text, textRevision)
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
        if !isFrozen && !isDetached {
            scheduleAutosave()
        }
    }

    /// 两秒后存一次，期间再有输入就重新计时。
    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = clock.schedule(afterMilliseconds: 2000) { [weak self] in
            guard let self, self.canEdit else { return }
            self.autosaveTask = nil
            _ = await self.flushSaveIfNeeded()
        }
    }

    /// UIDocument 重读了文件（系统收到文件变化后自己发起的，或关稿没关成又重新打开）：按读到的内容判别，不看修改时间。
    ///
    /// 和原件断开以后（在别处被删或移走、iCloud 用不了）不再跟着换内容：同一位置后来出现的文件是另一个文件，
    /// 或者是别的设备改过的版本，这个会话只留着给用户另存或放弃。
    private func handleExternalReload(_ decoded: DecodedDocumentText) {
        guard !isClosed, !isDetached, !isFrozen, !backing.isWriteLockedPermanently, state.pendingMoveSequence == nil else { return }
        // 还没载入，编辑器里没有字：文稿手上的换成新读到的，载入时用它。修改时间系统文稿自己跟着换了，正文不换就对不上
        guard isLoaded else { return backing.acceptDiskContents(decoded) }
        guard !state.checkingRemoval, !hasExternalConflict else { return }
        switch classifyDiskContents(decoded) {
        case .unchanged:
            if adoptDiskFingerprint(decoded.fingerprint) { backUpNow() }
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
        if decoded.fingerprint == persisted.text.fingerprint { return .unchanged }
        return DiskReloadResult.classify(
            diskText: decoded.text,
            diskEncoding: decoded.encoding,
            saved: persisted.text,
            savedEncoding: persisted.encoding,
            editorText: latestTextSnapshot(),
            documentIsDirty: documentIsDirty
        )
    }

    /// 把磁盘上读到的这一版定为当前内容：UIDocument 记下它、清掉改动标记，各窗口的编辑器换成它。
    /// 编辑器里没保存的输入会被它盖掉，调之前必须已经判定过可以换（`DiskReloadResult.reloaded`，或用户在冲突处理里选了这一版）。
    private func applyReloadedContents(_ decoded: DecodedDocumentText) {
        let changed = !DocumentSaveSnapshot.sameText(decoded.text, latestTextSnapshot())
        recoveredChanges = false
        recoveryBase = nil
        frozenBaselineFingerprint = nil
        frozenLegacyEncoding = nil
        unresolvedFrozenConflict = false
        frozenHadUnsavedChanges = false
        lastSaveError = nil
        backing.acceptDiskContents(decoded)
        refreshFileIdentity()
        backing.clearChanges()
        activeText = decoded.text
        encoding = decoded.encoding
        if encoding == .utf8 { backing.chosenEncoding = nil }
        guard changed else { return }
        reloadEditors(decoded.text)
        textRevision += 1
    }

    /// 重新取一次没处理的冲突版本，有就进冲突（只进不出，出冲突走 `refreshRemainingConflictStateAfterResolution()`）。
    /// 不看 UIDocument 的 `.inConflict`：它就是这次查询的结果，但晚一拍才更新，版本刚清完时照它判会又被拉回冲突里。
    public func refreshConflictState() {
        guard !isClosed, !isDetached, !isFrozen else { return }
        if readConflictVersions() { hasExternalConflict = true }
    }

    // MARK: - 读盘

    /// 正在等的读盘。每次读自成一个任务：发起它的那个任务取消了照样读完，不把没读完当成读不出。
    /// 会话自己冻结、断开、关闭了，读回来也没有用，当场取消（`abandonReads`）：没人要的一次读盘停在协调上，
    /// 会占着队列，后面的另存副本、关稿都得等它。
    @ObservationIgnored private var reads: Set<Task<SessionFileContents, any Error>> = []

    public func coordinatedReadDataWithModDate(at url: URL? = nil) async -> SessionFileContents? {
        let read = Task { [files, address = url ?? fileURL] in try await files.read(at: address, version: url != nil) }
        reads.insert(read)
        defer { reads.remove(read) }
        return try? await read.value
    }

    private func abandonReads() { for read in reads { read.cancel() } }

    /// 正在做和排着的巡检都不做了。队列里要读盘的只有巡检和冲突处理，冲突处理的不动。
    private func stopChecks() {
        scheduledCheck?.cancel()
        scheduledCheck = nil
        if !state.resolving { abandonReads() }
    }

    public func coordinatedReadData(at url: URL? = nil) async -> Data? {
        await coordinatedReadDataWithModDate(at: url)?.data
    }

    // MARK: - 另存副本

    /// 把编辑器里现在的文字另存进 `folder`，返回存下的文件名，失败返回 nil。横幅和补救框上的「另存副本」都用它。
    /// 副本一定是开始时的版本。旧回调不能顶掉后一次另存，也不能清理更新的备份。
    public func saveCopyOfCurrentText(into folder: URL) async -> String? {
        guard isLoaded, !isClosed, !Task.isCancelled, !operations.isReentrant else { return nil }
        // 用户指定的是点按时那一版。即便前面还有任务，副本也不能换成排队期间的新输入。
        let copy = DocumentSaveSnapshot(editorText: currentText, isMarkdown: isMarkdown, revision: mutationRevision)
        state.copyRequests += 1
        defer { state.copyRequests -= 1 }
        return await operations.run(cancellable: true, rejectingWith: nil) {
            guard !isClosed, !Task.isCancelled else { return nil }
            return await saveCopyInQueue(copy, into: folder)
        }
    }

    private func saveCopyInQueue(_ copy: DocumentSaveSnapshot, into folder: URL) async -> String? {
        let rawStem = originalURL.deletingPathExtension().lastPathComponent
        let ext = originalURL.pathExtension.isEmpty ? "" : ".\(originalURL.pathExtension)"
        let stamp = FileNameTimestamp.compact(clock.now)
        let data = Data(copy.diskText.utf8)
        let base = BackupFileName.unsavedCopy(stem: rawStem, stamp: stamp, ext: ext)
        let savedName = try? await files.writeCopy(data, in: folder, base: base, ext: ext, createDirectory: true, guarding: nil)
        // 副本里是开头那一刻的字：另存期间字又变了的话，后来的那些不在副本里，照样算没留下。
        // 与 ADR-007 一致：断开或冻结稿同版另存成功且正文未变时，不等关闭先清理该版本的私有备份。
        if savedName != nil, !isClosed, mutationRevision == copy.revision,
           DocumentSaveSnapshot.sameText(copy.editorText, latestTextSnapshot()) {
            state.copy = copy
            if isDetached || isFrozen { retireBackup(through: copy.revision ?? mutationRevision) }
        }
        return savedName
    }
}
