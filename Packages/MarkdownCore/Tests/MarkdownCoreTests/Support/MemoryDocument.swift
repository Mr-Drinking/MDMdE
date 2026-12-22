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
    var inConflict = false
    var hasConflictVersions = false
    var isLossyOrLegacy = false
    var detectedLegacyEncodingName: String?
    var fileModificationDate: Date?
    var lastWrittenModificationDate: Date?
    var lastSavedContents = (text: DocumentSaveSnapshot(loadedText: ""), legacyEncodingName: String?.none)
    var revisionProvider: (() -> Int)?
    var textProvider: (() -> String)?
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
    var hasEditDeferredByPause = false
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
        if hasEditDeferredByPause && !isWriteBlocked {
            hasEditDeferredByPause = false
            noteUserEdit()
        }
    }

    func noteUserEdit() {
        if !isWriteBlocked { edits += 1 }
        else if !permanent && !blocked { hasEditDeferredByPause = true }
    }

    func lockWritesPermanently() { permanent = true }
    func clearChanges() { savedEdits = edits }

    func decode(_ data: Data) -> DecodedDocumentText {
        let value = TextNormalizer.decodeUTF8(data)
        return DecodedDocumentText(
            text: value?.text ?? String(decoding: data, as: UTF8.self), report: value?.report ?? NormalizationReport(),
            legacyEncodingName: value == nil ? "未知" : nil, isLossyOrLegacy: value == nil, fingerprint: SessionBackup.digest(data)
        )
    }

    func acceptDiskContents(_ decoded: DecodedDocumentText) {
        text = decoded.text
        isLossyOrLegacy = decoded.isLossyOrLegacy
        detectedLegacyEncodingName = decoded.legacyEncodingName
        lastSavedContents = (DocumentSaveSnapshot(loadedText: decoded.text, fingerprint: decoded.fingerprint), detectedLegacyEncodingName)
        files.noteAdopted(decoded.text, at: fileURL)
    }

    func recordSavedSnapshot(_ snapshot: DocumentSaveSnapshot, legacyEncodingName: String?) {
        lastSavedContents = (snapshot, legacyEncodingName)
    }

    func recordDiskFingerprint(_ fingerprint: Data?) {
        lastSavedContents.text = lastSavedContents.text.updatingFingerprint(fingerprint)
    }

    /// 和App的`MarkdownDocument.load`一样：第一次打开直接采用，关过再开把读到的内容交给会话判别。
    private var hasOpened = false

    func openOriginal() async -> Bool {
        guard let disk = try? await files.read(at: fileURL) else { return false }
        isOriginalClosed = false
        fileModificationDate = disk.modDate
        if hasOpened {
            onExternalReload?(decode(disk.data))
        } else {
            hasOpened = true
            acceptDiskContents(decode(disk.data))
        }
        onOpened?()
        return true
    }

    func saveOriginal(overwriting fingerprint: Data) async -> SessionSaveResult {
        guard !isOriginalClosed, !isWriteBlocked else { return .failed }
        let revision = edits
        let copy = DocumentSaveSnapshot(isMarkdown: isMarkdown, revisionProvider: revisionProvider) {
            textProvider?() ?? text
        }
        do {
            try await files.replace(Data(copy.diskText.utf8), at: fileURL, expecting: fingerprint, writerID: instanceID) {
                !self.isWriteBlocked && !self.isOriginalClosed && self.permitsAccountWrite
            }
        } catch MemoryFileSystem.Failure.changed { return .diskChanged }
        catch { return .failed }
        savedEdits = revision
        lastSavedContents = (copy, nil)
        lastWrittenModificationDate = files.modificationDate(at: fileURL)
        onDidSaveToDisk?()
        return .saved
    }

    func revertOriginal() async -> Bool {
        guard let disk = try? await files.read(at: fileURL) else { return false }
        onExternalReload?(decode(disk.data))
        return true
    }

    var onOpened: (() -> Void)?
    var beforeClose: (() -> Void)?
    var closeSucceeds = true

    func closeOriginal() async -> Bool {
        beforeClose?()
        isOriginalClosed = true
        return closeSucceeds
    }
}
