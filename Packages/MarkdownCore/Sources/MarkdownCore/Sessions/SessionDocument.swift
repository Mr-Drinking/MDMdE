// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

public typealias SessionID = UUID

/// 一篇文稿看到哪儿、光标在哪儿，关掉以后再打开时放回去。
public struct SavedViewportSnapshot: Codable, Equatable, Sendable {
    public var caretOffset: Int
    /// 编辑区顶端是第几行（0 基，带小数），没有就从文首开始。不记离文首多少点：长文里没排过版的段落高度是估的，
    /// 重开以后同一个点数对应的不是原来那一行。
    public var topLine: Double?
    /// 只看预览时，预览滚到、跳到的那一行；没有就从编辑区那里开始。
    public var previewLine: Double?

    public init(caretOffset: Int, topLine: Double? = nil, previewLine: Double? = nil) {
        self.caretOffset = caretOffset
        // JSON 存不了无穷和非数，有一条就整张表都存不下
        self.topLine = topLine.flatMap { $0.isFinite ? $0 : nil }
        self.previewLine = previewLine.flatMap { $0.isFinite ? $0 : nil }
    }
}

extension SavedViewportSnapshot {
    /// 存下的各篇看到哪儿，逐条读：认不出的那一条不连累别的。
    public static func records(from data: Data) -> [WorkspacePath: SavedViewportSnapshot] {
        let saved = (try? JSONDecoder().decode([String: Lossy<SavedViewportSnapshot>].self, from: data)) ?? [:]
        return saved.reduce(into: [:]) { records, entry in
            if let path = WorkspacePath(stored: entry.key), let snapshot = entry.value.value { records[path] = snapshot }
        }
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
    var hasUnsavedChanges: Bool { get }
    var isEditingDisabled: Bool { get }
    var isOriginalClosed: Bool { get }
    var hasConflictVersions: Bool { get }
    var encoding: DocumentEncoding { get }
    /// 能换编码的只读稿留着原始字节，别的为空。
    var originalBytes: Data? { get }
    /// 用户给这篇选定的编码。打开、系统自己重读都照它读（`DecodedDocumentText.init(decoding:preferring:)`）。
    var chosenEncoding: String? { get set }
    var fileModificationDate: Date? { get set }
    var lastWrittenModificationDate: Date? { get }
    var lastSavedContents: (text: DocumentSaveSnapshot, encoding: DocumentEncoding) { get }
    var revisionProvider: (() -> Int)? { get set }
    /// 编辑器里的正文。会话已经释放时返回空，这时不写盘。
    var textProvider: (() -> String?)? { get set }
    var onExternalReload: ((DecodedDocumentText) -> Void)? { get set }
    var onSaveRefused: (() -> Void)? { get set }
    var onEditingDisabledChanged: ((Bool) -> Void)? { get set }
    var onDidSaveToDisk: (() -> Void)? { get set }
    func noteUserEdit()
    func lockWritesPermanently()
    func clearChanges()
    func acceptDiskContents(_ decoded: DecodedDocumentText)
    func recordSavedSnapshot(_ snapshot: DocumentSaveSnapshot, encoding: DocumentEncoding)
    func recordDiskFingerprint(_ fingerprint: Data?)
    func openOriginal() async -> Bool
    func saveOriginal(overwriting fingerprint: Data) async -> SessionSaveResult
    func closeOriginal() async -> Bool
}
