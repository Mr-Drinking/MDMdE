// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 每篇打开的文稿对应一个 UIDocument（ADR-007）：
//   · 自动保存、安全原子写入；
//   · 读入先按严格 UTF-8（去 BOM、统一 LF），失败再按非有损 GB 18030 / Big5 / UTF-16 探测；
//   · 非 UTF-8 或解码有损文件以只读态打开，需用户确认「转为 UTF-8 并编辑」后才允许写盘；
//   · 外部修改冲突期间严格锁死写盘（暂停 autosave 与保存），覆写 presentedItemDidChange 感知前台外部修改，
//     支持 NSFileVersion 冲突版本查看与解决，每次落盘同步回调更新修改时间。

import Foundation
import MarkdownCore
import Synchronization
import UIKit

private nonisolated final class DocumentWriteState: Sendable {
    private struct State: Sendable {
        var blocked = false
        var permanentlyLocked = false
        var cloudWriteGuard: (@Sendable () -> Bool)?
        var movedIdentity: ImportDiskIdentity?
        var lastReplacement: (before: ImportDiskIdentity, after: ImportDiskIdentity)?
        var eventSequence: UInt64 = 0
        var confirmedEvent: UInt64 = 0
        var completed: (sequence: UInt64, destination: URL?)?
        var saved = (text: DocumentSaveSnapshot(loadedText: ""), legacyEncodingName: String?.none)
        var writtenModificationDate: Date?
    }

    private let state = Mutex(State())

    func recordEvent() -> UInt64 {
        state.withLock {
            $0.eventSequence &+= 1
            return $0.eventSequence
        }
    }

    var movedIdentity: ImportDiskIdentity? {
        get { state.withLock { $0.movedIdentity } }
        set { state.withLock { $0.movedIdentity = newValue } }
    }

    func completePresentation(_ sequence: UInt64, destination: URL?) {
        state.withLock {
            if $0.eventSequence == sequence { $0.completed = (sequence, destination) }
        }
    }

    var completedPresentation: (sequence: UInt64, destination: URL?)? { state.withLock { $0.completed } }

    var latestEvent: UInt64 { state.withLock { $0.eventSequence } }

    func confirmEvent(_ sequence: UInt64) {
        state.withLock {
            if !$0.permanentlyLocked, $0.eventSequence == sequence {
                $0.confirmedEvent = sequence
            }
        }
    }

    var isPermanentlyLocked: Bool { state.withLock { $0.permanentlyLocked } }

    var isBlocked: Bool {
        state.withLock { $0.blocked || $0.permanentlyLocked || $0.eventSequence != $0.confirmedEvent }
    }

    var isBlockedOnlyByPause: Bool {
        state.withLock { !$0.blocked && !$0.permanentlyLocked && $0.eventSequence != $0.confirmedEvent }
    }

    func permitsConflictWrite(event: UInt64) -> Bool {
        // 冲突期间普通写盘本来就被禁用，仍须核对云端身份和呈现者序号。
        permitsCloudWrite && state.withLock { !$0.permanentlyLocked && $0.eventSequence == event && $0.confirmedEvent == event }
    }

    func setBlocked(_ value: Bool) { state.withLock { $0.blocked = value } }
    func lockPermanently() { state.withLock { $0.permanentlyLocked = true } }
    func setCloudWriteGuard(_ guardClosure: (@Sendable () -> Bool)?) {
        state.withLock { $0.cloudWriteGuard = guardClosure }
    }
    var permitsCloudWrite: Bool {
        let guardClosure = state.withLock { $0.cloudWriteGuard }
        return guardClosure?() ?? true
    }
    var permitsBackgroundWrite: Bool {
        let (blocked, guardClosure) = state.withLock {
            ($0.blocked || $0.permanentlyLocked || $0.eventSequence != $0.confirmedEvent, $0.cloudWriteGuard)
        }
        guard !blocked else { return false }
        return guardClosure?() ?? true
    }

    var lastSavedContents: (text: DocumentSaveSnapshot, legacyEncodingName: String?) {
        state.withLock { $0.saved }
    }

    func recordSavedSnapshot(_ snapshot: DocumentSaveSnapshot, legacyEncodingName: String?) {
        state.withLock {
            $0.saved = (snapshot, legacyEncodingName)
            $0.writtenModificationDate = nil
        }
    }

    func recordDiskFingerprint(_ fingerprint: Data?) {
        guard let fingerprint else { return }
        state.withLock {
            $0.saved.text = $0.saved.text.updatingFingerprint(fingerprint)
        }
    }

    var lastWrittenModificationDate: Date? { state.withLock { $0.writtenModificationDate } }

    func didReplace(_ before: ImportDiskIdentity, with after: ImportDiskIdentity) -> Bool {
        state.withLock { $0.lastReplacement?.before == before && $0.lastReplacement?.after == after }
    }

    func recordWrite(
        _ snapshot: DocumentSaveSnapshot, modificationDate: Date?,
        replacing before: ImportDiskIdentity?, with after: ImportDiskIdentity?
    ) {
        state.withLock {
            $0.saved = (snapshot, nil)
            $0.writtenModificationDate = modificationDate
            if let before, let after {
                $0.lastReplacement = (before, after)
            } else {
                $0.lastReplacement = nil
            }
        }
    }
}

/// 每次保存独有。系统取快照后，写盘队列只用这一笔核准的指纹，不能取后来才读到的版本。
private nonisolated final class WriteAttempt: Sendable {
    let expected: Data
    let cancelled = Mutex(false)
    let diskChanged = Mutex(false)
    init(expected: Data) { self.expected = expected }
}

private nonisolated struct DocumentWrite: Sendable {
    let snapshot: DocumentSaveSnapshot
    let attempt: WriteAttempt
}

/// 从后台回调回到主线程时用的弱引用盒子（只在主线程上解引用）。
private nonisolated final class WeakDocumentBox: @unchecked Sendable {
    weak var document: MarkdownDocument?

    init(_ document: MarkdownDocument) {
        self.document = document
    }
}

final class MarkdownDocument: UIDocument {
    private(set) var text = ""
    var isMarkdown = false

    /// 最近一次读入时的换行与 BOM 归一化报告。
    private(set) var lastNormalizationReport = NormalizationReport()

    /// 若读入时非 UTF-8 或解码存在替换字符，记录编码名称。
    private(set) var detectedLegacyEncodingName: String?

    /// 是否非 UTF-8 或存在有损解码（为 true 时禁止静默写盘，需用户明确确认转换）。
    private(set) var isLossyOrLegacy = false

    /// 是否已经完成首次打开。
    private(set) var hasOpened = false

    var lastSavedContents: (text: DocumentSaveSnapshot, legacyEncodingName: String?) { writeState.lastSavedContents }

    /// 最近一次写盘完成时文件的修改时间（写盘队列上当场读的）。保存一返回就能同步取到，不必等 `onDidSaveToDisk` 回主线程。
    var lastWrittenModificationDate: Date? { writeState.lastWrittenModificationDate }

    /// 读文件的修改时间。全工程统一走这里：先清掉 URL 上缓存的资源值再读 `contentModificationDateKey`，
    /// 免得一处用 `resourceValues`、一处用 `attributesOfItem`，同一个时间读出两个对不上的值。
    nonisolated static func contentModificationDate(of url: URL) -> Date? {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        return (try? fresh.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// 供外部查询/控制写盘锁定（冲突期间或未确认转换的非 UTF-8 文件期间禁止写盘）。
    private nonisolated let writeState = DocumentWriteState()
    private nonisolated let originalURL: URL
    nonisolated let cloudDocument: Bool
    var isWriteBlocked: Bool {
        get { writeState.isBlocked }
        set { writeState.setBlocked(newValue) }
    }
    var isWriteLockedPermanently: Bool { writeState.isPermanentlyLocked }
    var permitsAccountWrite: Bool { writeState.permitsCloudWrite }
    var backgroundWriteCheck: @Sendable () -> Bool {
        { [writeState] in writeState.permitsBackgroundWrite }
    }
    func setCloudWriteGuard(_ guardClosure: (@Sendable () -> Bool)?) {
        writeState.setCloudWriteGuard(guardClosure)
    }
    private var editingDisabled = false
    var isEditingDisabled: Bool { editingDisabled || documentState.contains(.editingDisabled) }

    /// 供 UIDocument 在保存时直接向保活的编辑器索取最新纯文本。
    var revisionProvider: (() -> Int)?
    var textProvider: (() -> String)?

    /// 先将读到的外部版本交给会话判断，再决定是否替换当前文本及保存基准。
    var onExternalReload: ((DecodedTextResult) -> Void)?

    /// UIDocument 状态变化（如冲突、保存失败）回调。
    var onStateChanged: ((UIDocument.State) -> Void)?

    /// 前台期间 NSFilePresenter 检测到外部改动时回调。
    var onPresentedItemDidChange: (() -> Void)?

    /// 另一台设备或「文件」App 移动/改名当前文稿时回调：旧地址、新地址与序号。
    var onPresentedItemDidMove: ((_ oldURL: URL, _ newURL: URL, _ sequence: UInt64) -> Void)?

    /// 另一台设备或「文件」App 即将删除当前文稿时回调（协调队列已暂停写盘，主线程等 100ms 核对防原子写入误报）。
    var onPresentedItemWillBeDeleted: ((_ sequence: UInt64) -> Void)?

    /// `UIDocument` 在 revert/close 等不安全窗口调用 `disableEditing()` / `enableEditing()` 时回调。
    var onEditingDisabledChanged: ((Bool) -> Void)?

    /// 每次 UIDocument 成功写盘（含自动保存）后回调。这次写出的修改时间从 `lastWrittenModificationDate` 取：
    /// 回调是另起任务回主线程的，可能比保存返回晚一拍，时间不随回调传，免得晚到的回调带着旧值。
    var onDidSaveToDisk: (() -> Void)?

    init(fileURL url: URL, cloudDocument: Bool = false) {
        self.originalURL = url
        self.cloudDocument = cloudDocument || FileManager.default.isUbiquitousItem(at: url)
        super.init(fileURL: url)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDocumentStateChanged(_:)),
            name: UIDocument.stateChangedNotification,
            object: self
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private var hadSavingError = false
    /// 上一次由本会话主动中止的写入（指纹变化或取消）可能让系统晚一拍发出 .savingError，不把它误报成权限错误。
    private var lastAttemptSuppressedError = false

    @objc private func handleDocumentStateChanged(_ notification: Notification) {
        // 其他状态改变时旧的savingError可能还在。一次拒写只交给那次保存处理。
        var state = documentState
        let newError = state.contains(.savingError)
        if hadSavingError || saving != nil || lastAttemptSuppressedError {
            state.remove(.savingError)
        }
        if !newError { lastAttemptSuppressedError = false }
        hadSavingError = newError
        onStateChanged?(state)
    }

    nonisolated override func presentedItemDidChange() {
        super.presentedItemDidChange()
        // 系统在文件协调队列上调用这里；回主线程时只带一个弱引用盒子，不把文稿对象本身跨隔离区传递
        let box = WeakDocumentBox(self)
        Task { @MainActor in
            box.document?.onPresentedItemDidChange?()
        }
    }

    /// 应用内移动先关稿。仍在呈现的文稿一律按外部变化处理，不能凭某次操作用过这个地址就放行。
    nonisolated override func presentedItemDidMove(to newURL: URL) {
        let oldURL = fileURL
        let sequence = issuePresentedEvent()
        let keepsSameIdentity = PathIdentity.isCaseOrNFCOnlyChange(from: originalURL, to: newURL)
            || (cloudDocument && PathIdentity.equalsDiskURL(newURL, ICloudPlaceholder.placeholderURL(forRealURL: originalURL)))
        // super.presentedItemDidMove 会直接改写 fileURL 且无公开接口还原；真实外部移动必须在此之前永久锁写。
        if !keepsSameIdentity || writeState.isPermanentlyLocked {
            writeState.lockPermanently()
            writeState.movedIdentity = ImportDiskIdentity(at: newURL)
        }
        super.presentedItemDidMove(to: newURL)
        writeState.completePresentation(sequence, destination: newURL)
        let box = WeakDocumentBox(self)
        Task { @MainActor in
            box.document?.deliverPresentedMove(from: oldURL, to: newURL, sequence: sequence)
        }
    }

    var movedIdentity: ImportDiskIdentity? { writeState.movedIdentity }

    var savedReplacement: @Sendable (ImportDiskIdentity, ImportDiskIdentity) -> Bool {
        { [writeState] before, after in writeState.didReplace(before, with: after) }
    }

    nonisolated var latestPresentedEvent: UInt64 { writeState.latestEvent }
    var lastCompletedPresentation: (sequence: UInt64, destination: URL?)? { writeState.completedPresentation }

    /// 解决冲突本身要求普通写盘被挡下，只能按这次获准的地址和呈现者序号检查。
    @MainActor func conflictWriteCheck(_ target: ConflictTarget) -> @Sendable (URL) -> Bool {
        let url = target.url
        let event = target.event
        return { [writeState] coordinated in
            PathIdentity.equalsDiskURL(url, coordinated, caseSensitive: true)
                && writeState.permitsConflictWrite(event: event)
        }
    }

    /// 在协调队列上编号，主线程任务可能乱序到达。
    nonisolated func issuePresentedEvent() -> UInt64 { writeState.recordEvent() }

    func deliverPresentedMove(from oldURL: URL, to newURL: URL, sequence: UInt64) {
        if let onPresentedItemDidMove {
            onPresentedItemDidMove(oldURL, newURL, sequence)
        } else {
            confirmTemporaryPause(sequence)
        }
    }

    func deliverPresentedDeletion(sequence: UInt64) {
        if let onPresentedItemWillBeDeleted {
            onPresentedItemWillBeDeleted(sequence)
        } else {
            confirmTemporaryPause(sequence)
        }
    }

    /// 确认临时暂停结束（原子写重建、iCloud 占位符、仅大小写/NFC 改名），恢复写盘并补记暂停期间的改动。
    /// 若已进入永久锁写（真实外部移动或已断开），绝不解锁。
    func confirmTemporaryPause(_ sequence: UInt64) {
        writeState.confirmEvent(sequence)
        if hasEditDeferredByPause, !isWriteBlocked {
            hasEditDeferredByPause = false
            updateChangeCount(.done)
        }
    }

    /// 临时暂停核对期间有过改动。这时不能交给 UIDocument 记改动（它会去存），核对确认原件还在以后才补记。
    private(set) var hasEditDeferredByPause = false

    nonisolated override func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        // 删除回调保留 fileURL == 原址：这里只暂停写盘等 100ms 核对，避免原子写入误触发永久断开。
        let sequence = issuePresentedEvent()
        writeState.completePresentation(sequence, destination: nil)
        let box = WeakDocumentBox(self)
        Task { @MainActor in
            box.document?.deliverPresentedDeletion(sequence: sequence)
        }
        super.accommodatePresentedItemDeletion(completionHandler: completionHandler)
    }

    /// 供会话层和原件断开时永久锁死写盘：检测到文稿被外部移进废纸篓（走 `presentedItemDidMove` 而非删除回调）、
    /// 移出了工作区，或者有没存的改动时 iCloud 用不了了（`DocumentSession.detach(_:)`）。
    func lockWritesPermanently() {
        writeState.lockPermanently()
    }

    override func disableEditing() {
        editingDisabled = true
        super.disableEditing()
        onEditingDisabledChanged?(true)
    }

    override func enableEditing() {
        editingDisabled = false
        super.enableEditing()
        onEditingDisabledChanged?(false)
    }

    /// 标记文稿已被用户修改，让 UIDocument 按系统节奏自动合并保存。
    func noteUserEdit() {
        guard !isWriteBlocked else {
            if writeState.isBlockedOnlyByPause { hasEditDeferredByPause = true }
            return
        }
        updateChangeCount(.done)
    }

    /// 存盘被拦下（原件不可写）时回调，会话据此报「保存失败」。
    var onSaveRefused: (() -> Void)?

    /// 原件还在却不让写（锁定、只读）。这时不交给 UIDocument 去存：iOS 26 起它会把只读的原件「导入」App 的 Documents
    /// 根目录、改存那一份（`UIDocument.didMoveToWritableLocationNotification`；系统日志「document is readonly and will be
    /// imported now」），改动从此写进 App 里的拷贝，原件不变，文件面板的「斟酌（根目录）」里还多出一篇同名文稿。
    /// 原件被锁定时拷贝做到一半失败，只留下一份锁定的旧稿（0.2.3 验收，iOS 27.2 模拟器）。
    nonisolated private static func isReadOnlyOriginal(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: false)
        return FileManager.default.fileExists(atPath: path) && !FileManager.default.isWritableFile(atPath: path)
    }

    nonisolated override func save(
        to url: URL,
        for saveOperation: UIDocument.SaveOperation,
        completionHandler: (@Sendable (Bool) -> Void)? = nil
    ) {
        if saveOperation == .forOverwriting, Self.isReadOnlyOriginal(url) {
            refuseSave(completionHandler: completionHandler)
            return
        }
        super.save(to: url, for: saveOperation, completionHandler: completionHandler)
    }

    var onAutosave: (@MainActor () async -> Bool)?
    private var closingOriginal = false

    override func autosave(completionHandler: (@Sendable (Bool) -> Void)? = nil) {
        // UIDocument关闭时也会来问。关稿已经存完，晚到的输入让关闭失败，不能等自己。
        guard hasUnsavedChanges else { completionHandler?(true); return }
        guard !writeState.isBlocked, !closingOriginal else { completionHandler?(false); return }
        if onAutosave != nil {
            let box = WeakDocumentBox(self)
            Task.detached {
                let saved = await Self.runAutosave(box)
                completionHandler?(saved)
            }
            return
        }
        // 独立使用、没有会话的系统文稿仍须拦住只读原件。
        if Self.isReadOnlyOriginal(fileURL) {
            refuseSave(completionHandler: completionHandler)
            return
        }
        super.autosave(completionHandler: completionHandler)
    }

    private static func runAutosave(_ box: WeakDocumentBox) async -> Bool {
        await box.document?.onAutosave?() ?? false
    }

    nonisolated private func refuseSave(completionHandler: (@Sendable (Bool) -> Void)?) {
        let box = WeakDocumentBox(self)
        Task { @MainActor in
            box.document?.onSaveRefused?()
            completionHandler?(false)
        }
    }

    private var saving: WriteAttempt?

    override func contents(forType typeName: String) throws -> Any {
        if writeState.isBlocked {
            throw CocoaError(.fileWriteNoPermission)
        }
        let attempt = saving ?? WriteAttempt(expected: lastSavedContents.text.fingerprint)
        let snapshot = DocumentSaveSnapshot(isMarkdown: isMarkdown, revisionProvider: revisionProvider) {
            textProvider?() ?? text
        }
        return DocumentWrite(snapshot: snapshot, attempt: attempt)
    }

    nonisolated override func writeContents(
        _ contents: Any,
        andAttributes additionalFileAttributes: [AnyHashable: Any]?,
        safelyTo url: URL,
        for saveOperation: UIDocument.SaveOperation
    ) throws {
        if writeState.isBlocked {
            throw CocoaError(.fileWriteNoPermission)
        }
        guard let write = contents as? DocumentWrite else { throw CocoaError(.fileWriteUnknown) }
        let snapshot = write.snapshot
        let data = Data(snapshot.diskText.utf8)
        // 这里已经持有UIDocument的写协调。原件读不出就让保存失败，不能把它当空文件。
        if saveOperation == .forOverwriting {
            let original = try Data(contentsOf: url)
            guard SessionBackup.digest(original) == write.attempt.expected else {
                write.attempt.diskChanged.withLock { $0 = true }
                throw CocoaError(.fileWriteFileExists)
            }
        }
        guard !writeState.isBlocked, writeState.permitsCloudWrite, !write.attempt.cancelled.withLock({ $0 }) else {
            throw CocoaError(.userCancelled)
        }
        let before = ImportDiskIdentity(at: url)
        try super.writeContents(data, andAttributes: additionalFileAttributes, safelyTo: url, for: saveOperation)
        // 在写盘的队列上记录真正写入的版本，并当场读取修改时间，避免回主线程异步 stat 吞掉并发外部修改的时间戳
        writeState.recordWrite(
            snapshot, modificationDate: Self.contentModificationDate(of: url),
            replacing: before, with: ImportDiskIdentity(at: url)
        )
        let box = WeakDocumentBox(self)
        Task { @MainActor in
            box.document?.onDidSaveToDisk?()
        }
    }

    override func load(fromContents contents: Any, ofType typeName: String?) throws {
        let rawData: Data
        if let data = contents as? Data {
            rawData = data
        } else if let wrapper = contents as? FileWrapper, let data = wrapper.regularFileContents {
            rawData = data
        } else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let decoded = Self.decodeText(from: rawData)
        if hasOpened {
            onExternalReload?(decoded)
        } else {
            hasOpened = true
            acceptDiskContents(decoded)
        }
    }

    func acceptDiskContents(_ decoded: DecodedTextResult) {
        lastNormalizationReport = decoded.report
        detectedLegacyEncodingName = decoded.legacyEncodingName
        isLossyOrLegacy = decoded.isLossyOrLegacy
        text = decoded.text
        writeState.recordSavedSnapshot(DocumentSaveSnapshot(loadedText: decoded.text, fingerprint: decoded.fingerprint), legacyEncodingName: decoded.legacyEncodingName)
    }

    func recordSavedSnapshot(_ snapshot: DocumentSaveSnapshot, legacyEncodingName: String?) {
        writeState.recordSavedSnapshot(snapshot, legacyEncodingName: legacyEncodingName)
    }

    func recordDiskFingerprint(_ fingerprint: Data?) {
        writeState.recordDiskFingerprint(fingerprint)
    }

    /// 返回当前未解决的 NSFileVersion 冲突版本列表。
    func unresolvedConflictVersions() -> [NSFileVersion] {
        NSFileVersion.unresolvedConflictVersionsOfItem(at: fileURL) ?? []
    }

    func markAllConflictsResolved() {
        for version in unresolvedConflictVersions() {
            version.isResolved = true
        }
    }

    /// 必须在 `NSFileCoordinator` 协调写块内调用：仅标记并移除本次已经过检查/备份的指定冲突版本，
    /// 避免误删用户在决策期间新到达的并发冲突版本。
    nonisolated static func markAndRemoveVersions(
        _ versions: [NSFileVersion], at coordinatedURL: URL, whileAllowed: (URL) -> Bool
    ) {
        let targetURLs = Set(versions.map { $0.url.standardizedFileURL })
        guard !targetURLs.isEmpty else { return }
        let currentUnresolved = NSFileVersion.unresolvedConflictVersionsOfItem(at: coordinatedURL) ?? []
        for version in currentUnresolved where targetURLs.contains(version.url.standardizedFileURL) {
            guard whileAllowed(coordinatedURL) else { return }
            version.isResolved = true
            try? version.remove()
        }
    }

    /// 兼容调用：清理全部已解析过的旧冲突版本。
    nonisolated static func markAndRemoveOtherVersions(at coordinatedURL: URL) {
        if let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: coordinatedURL) {
            for version in versions {
                version.isResolved = true
                try? version.remove()
            }
        }
    }

    // MARK: - 严格无损解码：严格 UTF-8 优先，失败再按非有损 GB 18030 / Big5 / UTF-16 探测（ADR-007）

    typealias DecodedTextResult = DecodedDocumentText

    /// 纯函数，任何线程都能调用（全文搜索在后台任务里用它解码磁盘上的文稿）。
    nonisolated static func decodeText(from data: Data) -> DecodedTextResult {
        if let utf8 = TextNormalizer.decodeUTF8(data) {
            return DecodedTextResult(text: utf8.text, report: utf8.report, legacyEncodingName: nil, isLossyOrLegacy: false, fingerprint: SessionBackup.digest(data))
        }

        // 非 UTF-8 候选编码（禁用有损转换，去掉无条件匹配任意字节的 ISO-8859-1）
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        let big5 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))
        let candidates: [(String.Encoding, String)] = [
            (String.Encoding(rawValue: gb18030), "GB18030"),
            (String.Encoding(rawValue: big5), "Big5"),
            (.utf16, "UTF-16"),
            (.utf16LittleEndian, "UTF-16 LE"),
            (.utf16BigEndian, "UTF-16 BE"),
        ]

        var converted: NSString?
        var usedLossy: ObjCBool = false
        let suggestedRaw = NSString.stringEncoding(
            for: data,
            encodingOptions: [
                .suggestedEncodingsKey: candidates.map { $0.0.rawValue },
                .useOnlySuggestedEncodingsKey: true,
                .allowLossyKey: false,
            ],
            convertedString: &converted,
            usedLossyConversion: &usedLossy
        )

        if let converted, !usedLossy.boolValue {
            let normalized = normalizeNewlinesOnly(converted as String)
            let name = candidates.first(where: { $0.0.rawValue == suggestedRaw })?.1 ?? "传统编码"
            return DecodedTextResult(text: normalized.text, report: normalized.report, legacyEncodingName: name, isLossyOrLegacy: true, fingerprint: SessionBackup.digest(data))
        }

        for (encoding, name) in candidates {
            if let str = String(data: data, encoding: encoding) {
                let normalized = normalizeNewlinesOnly(str)
                return DecodedTextResult(text: normalized.text, report: normalized.report, legacyEncodingName: name, isLossyOrLegacy: true, fingerprint: SessionBackup.digest(data))
            }
        }

        // 只读容错展示：包含无法识别字节时绝不静默写回磁盘
        let fallback = String(decoding: data, as: UTF8.self)
        let normalized = normalizeNewlinesOnly(fallback)
        return DecodedTextResult(
            text: normalized.text,
            report: normalized.report,
            legacyEncodingName: "包含无法识别字节的编码",
            isLossyOrLegacy: true, fingerprint: SessionBackup.digest(data)
        )
    }

    nonisolated private static func normalizeNewlinesOnly(_ raw: String) -> (text: String, report: NormalizationReport) {
        let data = Data(raw.utf8)
        if let result = TextNormalizer.decodeUTF8(data) {
            return result
        }
        return (raw, NormalizationReport())
    }
}

extension MarkdownDocument: SessionDocument {
    var isOriginalClosed: Bool { documentState.contains(.closed) }
    var inConflict: Bool { documentState.contains(.inConflict) }
    var hasConflictVersions: Bool { !unresolvedConflictVersions().isEmpty }
    func clearChanges() { updateChangeCount(.cleared) }
    func decode(_ data: Data) -> DecodedDocumentText { Self.decodeText(from: data) }
    func openOriginal() async -> Bool { await open() }
    func saveOriginal(overwriting fingerprint: Data) async -> SessionSaveResult {
        let attempt = WriteAttempt(expected: fingerprint)
        lastAttemptSuppressedError = false
        saving = attempt
        defer { saving = nil }
        let success = await withTaskCancellationHandler {
            await save(to: fileURL, for: .forOverwriting)
        } onCancel: {
            attempt.cancelled.withLock { $0 = true }
        }
        let diskChanged = attempt.diskChanged.withLock { $0 }
        let cancelled = attempt.cancelled.withLock { $0 }
        if diskChanged || (!success && cancelled) {
            lastAttemptSuppressedError = true
        }
        if diskChanged { return .diskChanged }
        return success ? .saved : .failed
    }
    func revertOriginal() async -> Bool { await revert(toContentsOf: fileURL) }
    func closeOriginal() async -> Bool {
        closingOriginal = true
        defer { closingOriginal = false }
        return await close()
    }
}
