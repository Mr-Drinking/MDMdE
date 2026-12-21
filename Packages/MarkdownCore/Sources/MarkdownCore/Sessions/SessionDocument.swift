// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

public typealias SessionID = UUID

public struct SavedViewportSnapshot: Codable, Equatable, Sendable {
    public var caretOffset: Int
    public var scrollY: Double

    public init(caretOffset: Int, scrollY: Double) {
        self.caretOffset = caretOffset
        self.scrollY = scrollY
    }
}

public struct DecodedDocumentText: Sendable {
    public let text: String
    public let report: NormalizationReport
    public let legacyEncodingName: String?
    public let isLossyOrLegacy: Bool
    public let fingerprint: Data?

    public init(text: String, report: NormalizationReport, legacyEncodingName: String?, isLossyOrLegacy: Bool, fingerprint: Data? = nil) {
        self.fingerprint = fingerprint
        self.text = text
        self.report = report
        self.legacyEncodingName = legacyEncodingName
        self.isLossyOrLegacy = isLossyOrLegacy
    }
}

public enum UnsavedCloseReason: Equatable, Sendable {
    /// 改动存不进原件（原件暂时用不了、没有权限、磁盘满）。
    case saveFailed
    /// 这篇文稿有冲突还没处理。`hasLocalChanges` 为假时本机没有要保住的改动，可以直接离开，各个版本都留在磁盘上。
    case conflict(hasLocalChanges: Bool)
    /// 原件已在别处被删除或移出了工作区，改动存不回去。
    case deletedRemotely
    /// iCloud 处于冻结状态，更改暂无法写回原件。
    case iCloudFrozen
}

/// 协调区里的原件已经变了要回到冲突处理，不能当作普通写入错误。
public enum SessionSaveResult: Sendable {
    case saved, diskChanged, failed
}

/// 每篇原件独有的读写、改动标记和呈现者回调。保存仍由系统文稿控制快照和落盘时机。
@MainActor
public protocol SessionDocument: SessionFileEvents {
    var fileURL: URL { get }
    var text: String { get }
    var isMarkdown: Bool { get set }
    var isWriteBlocked: Bool { get set }
    /// 协调队列已收到真实外部移动或已与原件断开，写盘被永久锁住（即使主线程通知尚未到达）。
    var isWriteLockedPermanently: Bool { get }
    var permitsAccountWrite: Bool { get }
    var hasEditDeferredByPause: Bool { get }
    var hasUnsavedChanges: Bool { get }
    var isEditingDisabled: Bool { get }
    var isOriginalClosed: Bool { get }
    var inConflict: Bool { get }
    var hasConflictVersions: Bool { get }
    var isLossyOrLegacy: Bool { get }
    var detectedLegacyEncodingName: String? { get }
    var fileModificationDate: Date? { get set }
    var lastWrittenModificationDate: Date? { get }
    var lastSavedContents: (text: DocumentSaveSnapshot, legacyEncodingName: String?) { get }
    var revisionProvider: (() -> Int)? { get set }
    var textProvider: (() -> String)? { get set }
    var onExternalReload: ((DecodedDocumentText) -> Void)? { get set }
    var onSaveRefused: (() -> Void)? { get set }
    var onEditingDisabledChanged: ((Bool) -> Void)? { get set }
    var onDidSaveToDisk: (() -> Void)? { get set }
    func noteUserEdit()
    func lockWritesPermanently()
    func clearChanges()
    func decode(_ data: Data) -> DecodedDocumentText
    func acceptDiskContents(_ decoded: DecodedDocumentText)
    func recordSavedSnapshot(_ snapshot: DocumentSaveSnapshot, legacyEncodingName: String?)
    func recordDiskFingerprint(_ fingerprint: Data?)
    func openOriginal() async -> Bool
    func saveOriginal(overwriting fingerprint: Data) async -> SessionSaveResult
    func revertOriginal() async -> Bool
    func closeOriginal() async -> Bool
}

public extension SessionDocument {
    var isEditingDisabled: Bool { false }
    var permitsAccountWrite: Bool { true }
}
