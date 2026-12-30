// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
@testable import MarkdownCore

/// 代替系统文稿，只实现读写、改动标记、呈现者回调。协调等待期间允许新的输入。
@MainActor
final class MemoryDocument: SessionDocument {
    private static var nextInstanceID = 0
    let instanceID: Int
    let files: MemoryFileSystem
    private(set) var fileURL: URL
    var text = ""
    var isMarkdown = false
    var isOriginalClosed = true
    var isEditingDisabled = false
    var hasConflictVersions = false
    var encoding = DocumentEncoding.utf8
    private(set) var originalBytes: Data?
    var chosenEncoding: String?
    var fileModificationDate: Date?
    var lastWrittenModificationDate: Date?
    var lastSavedContents = (text: DocumentSaveSnapshot(loadedText: ""), encoding: DocumentEncoding.utf8)
    var revisionProvider: (() -> Int)?
    var textProvider: (() -> String?)?
    var onExternalReload: ((DecodedDocumentText) -> Void)?
    var onSaveRefused: (() -> Void)?
    var onEditingDisabledChanged: ((Bool) -> Void)?
    var onDidSaveToDisk: (() -> Void)?
    var onPresentedItemDidChange: (() -> Void)?
    var onPresentedItemDidMove: ((URL, URL, UInt64) -> Void)?
    var onPresentedItemWillBeDeleted: ((UInt64) -> Void)?
    var latestPresentedEvent: UInt64 = 0
    var lastCompletedPresentation: (sequence: UInt64, destination: URL?)?
    private var confirmed: UInt64 = 0
    private var permanent = false
    private var blocked = false
    private var edits = 0
    private var savedEdits = 0
    var hasUnsavedChanges: Bool { edits != savedEdits }
    var isWriteBlocked: Bool {
        get { permanent || blocked || latestPresentedEvent != confirmed }
        set { blocked = newValue }
    }
    var isWriteLockedPermanently: Bool { permanent }
    /// 代替App在写入协调区里核对的实时账号。
    var accountGuard: (() -> Bool)?
    var permitsAccountWrite: Bool { accountGuard?() ?? true }

    init(fileURL: URL, files: MemoryFileSystem) {
        Self.nextInstanceID += 1
        self.instanceID = Self.nextInstanceID
        self.fileURL = fileURL
        self.files = files
        files.moveObservers.append { [weak self] source, target in
            guard let self, !isOriginalClosed, self.files.sameFile(self.fileURL, source) else { return }
            let oldURL = self.fileURL
            latestPresentedEvent += 1
            let sequence = latestPresentedEvent
            let isCaseOrNFC = PathIdentity.isCaseOrNFCOnlyChange(from: oldURL, to: target)
            if !isCaseOrNFC {
                lockWritesPermanently()
            }
            self.fileURL = target
            lastCompletedPresentation = (sequence, target)
            self.files.enqueueEvent { [weak self] in
                guard let self, self.latestPresentedEvent == sequence else { return }
                self.onPresentedItemDidMove?(oldURL, target, sequence)
            }
        }
        files.deletionObservers.append { [weak self] url in
            guard let self, !isOriginalClosed, self.files.sameFile(self.fileURL, url) else { return }
            latestPresentedEvent += 1
            let sequence = latestPresentedEvent
            lastCompletedPresentation = (sequence, nil)
            self.files.enqueueEvent { [weak self] in self?.onPresentedItemWillBeDeleted?(sequence) }
        }
        files.changeObservers.append { [weak self] url in
            guard let self, !isOriginalClosed, self.files.sameFile(self.fileURL, url) else { return }
            self.files.enqueueEvent { [weak self] in self?.onPresentedItemDidChange?() }
        }
    }

    func confirmTemporaryPause(_ sequence: UInt64) {
        guard !permanent else { return }
        if sequence == latestPresentedEvent { confirmed = sequence }
    }

    func noteUserEdit() {
        if !isWriteBlocked { edits += 1 }
    }

    func lockWritesPermanently() { permanent = true }
    func clearChanges() { savedEdits = edits }

    func acceptDiskContents(_ decoded: DecodedDocumentText) {
        text = decoded.text
        encoding = decoded.encoding
        originalBytes = decoded.original
        lastSavedContents = (DocumentSaveSnapshot(loadedText: decoded.text, fingerprint: decoded.fingerprint), decoded.encoding)
        files.noteAdopted(decoded.text, at: fileURL)
    }

    func recordSavedSnapshot(_ snapshot: DocumentSaveSnapshot, encoding: DocumentEncoding) {
        lastSavedContents = (snapshot, encoding)
    }

    func recordDiskFingerprint(_ fingerprint: Data?) {
        lastSavedContents.text = lastSavedContents.text.updatingFingerprint(fingerprint)
    }

    /// 和App的`MarkdownDocument.load`一样：第一次打开直接采用，关过再开把读到的内容交给会话判别。
    private var hasOpened = false

    func openOriginal() async -> Bool {
        if !isOriginalClosed { opensWhileOpen += 1 }
        guard await readForOpening() else { return false }
        onOpened?()
        await beforeOpenCompletes()
        return true
    }

    /// 真的`UIDocument`交完内容以后，打开的结果要再过几毫秒到半秒才回到会话。这一段里它已经开着：收得到通知，也会自己重读。
    var beforeOpenCompletes: () async -> Void = {}
    /// 已经开着又叫它打开的次数。平时会再读一遍，撞上它自己重读就抛异常，用例核对一次也没有。
    private(set) var opensWhileOpen = 0

    private func readForOpening() async -> Bool {
        guard beginReading() else { return false }
        defer { isReading = false }
        guard let disk = try? await files.read(at: fileURL) else { return false }
        isOriginalClosed = false
        fileModificationDate = disk.modDate
        if hasOpened {
            onExternalReload?(DecodedDocumentText(decoding: disk.data, preferring: chosenEncoding))
        } else {
            hasOpened = true
            acceptDiskContents(DecodedDocumentText(decoding: disk.data, preferring: chosenEncoding))
        }
        return true
    }

    func saveOriginal(overwriting fingerprint: Data) async -> SessionSaveResult {
        guard !isOriginalClosed, !isWriteBlocked else { return .failed }
        let revision = edits
        guard let copy = DocumentSaveSnapshot(isMarkdown: isMarkdown, revisionProvider: revisionProvider, textProvider: {
            if let textProvider { textProvider() } else { text }
        }) else { return .failed }
        do {
            try await files.replace(Data(copy.diskText.utf8), at: fileURL, expecting: fingerprint, writerID: instanceID) {
                !self.isWriteBlocked && !self.isOriginalClosed && self.permitsAccountWrite
            }
        } catch MemoryFileSystem.Failure.changed { return .diskChanged }
        catch { return .failed }
        savedEdits = revision
        lastSavedContents = (copy, .utf8)
        lastWrittenModificationDate = files.modificationDate(at: fileURL)
        onDidSaveToDisk?()
        return .saved
    }

    /// 同一篇不许同时有两次打开或重读：真的 `UIDocument` 撞上就抛异常、进程退出。这里记下来，用例核对一次也没有。
    private(set) var readCollisions = 0
    private var isReading = false

    private func beginReading() -> Bool {
        guard !isReading else { readCollisions += 1; return false }
        isReading = true
        return true
    }

    /// 文件在别处改了以后，`UIDocument` 会不问任何人就自己重读：途中禁编；读到的交给会话，再清掉改动标记、放开编辑（iOS 27.3 反汇编）。
    /// 不看有没有没存的字，已经在读就不重复发起。没读成的话文稿变成已关闭，也不放开编辑。
    /// `beforeDelivery`：已经读到、还没交出去的那一刻。
    func rereadBySystem(beforeDelivery: () async -> Void = {}) async {
        guard !isOriginalClosed, !isReading, beginReading() else { return }
        defer { isReading = false }
        setEditingDisabled(true)
        guard let disk = try? await files.read(at: fileURL) else { isOriginalClosed = true; return }
        defer { setEditingDisabled(false) }
        await beforeDelivery()
        guard !isOriginalClosed else { return }
        onExternalReload?(DecodedDocumentText(decoding: disk.data, preferring: chosenEncoding))
        fileModificationDate = disk.modDate
        await Task.yield()
        clearChanges()
    }

    private func setEditingDisabled(_ disabled: Bool) {
        isEditingDisabled = disabled
        onEditingDisabledChanged?(disabled)
    }

    var onOpened: (() -> Void)?
    var beforeClose: (() -> Void)?
    /// 关上要让出主线程，关上以前照样收得到通知。
    var beforeCloseCompletes: () async -> Void = {}
    var closeSucceeds = true

    func closeOriginal() async -> Bool {
        beforeClose?()
        await beforeCloseCompletes()
        isOriginalClosed = true
        return closeSucceeds
    }
}
