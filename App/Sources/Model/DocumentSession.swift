// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文稿会话与保活池（ADR-007 / ADR-012 / docs/roadmap.md）：
//   · 每个打开的文件唯一对应一个 DocumentSession，持有 UIDocument 与保活的 EditorViewController；
//   · 击键不向 SwiftUI 复制整篇文本，仅通知 UIDocument 标脏并做防抖字数/预览修订号递增；
//   · 持久化每个文件的光标偏移与滚动位置，重开 App 时精准恢复；
//   · 检测外部磁盘修改与冲突：无未保存改动时平滑重载，有未保存改动时弹出冲突条不静默覆盖。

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
    let fileURL: URL
    let isMarkdown: Bool
    let document: MarkdownDocument
    let editorController: EditorViewController

    private(set) var isLoaded = false
    private(set) var loadError: String?
    /// 供预览页、大纲、缩略图按需刷新，不把整篇大字符串塞进 SwiftUI 属性。
    private(set) var textRevision: Int = 0
    private(set) var wordStats = TextStatistics()
    /// 外部磁盘已修改且本地存在未保存编辑时置为 true，由界面展示冲突横幅。
    var hasExternalConflict = false
    /// 编码或换行归一化的一次性轻提示消息（例如非 UTF-8 探测、CRLF 归一化）。
    var normalizationNotice: String?
    /// 实时顶部源码行号（用于并排预览跟随滚动）。
    var liveTopLine: Double = 0
    /// 单独记录全屏预览滚动到的源码行号，退出预览回到编辑时精准跳回。
    @ObservationIgnored var previewScrolledLine: Double?
    /// 预览态时由 GFMPreviewWebView 注册的纯内容截图钩子（只截 WKWebView，绝不包含顶栏/底栏/总览）。
    @ObservationIgnored var previewSnapshotProvider: (() -> UIImage?)?

    @ObservationIgnored private var knownDiskModificationDate: Date?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var isSavingExplicitly = false

    init(
        logicalPath: String,
        fileURL: URL,
        preferences: EditorPreferences,
        onOpenLink: @escaping (String) -> Void,
        onShowToast: @escaping (String) -> Void
    ) {
        self.logicalPath = logicalPath
        self.fileURL = fileURL
        self.isMarkdown = WorkspaceStore.isMarkdownFile(logicalPath)
        self.document = MarkdownDocument(fileURL: fileURL)
        self.editorController = EditorViewController(preferences: preferences)

        // UIDocument 保存时直接从编辑器读最新纯文本
        self.document.textProvider = { [weak self] in
            self?.editorController.currentText ?? self?.document.text ?? ""
        }

        self.document.onExternalReload = { [weak self] newText in
            self?.handleUIDocumentExternalReload(newText)
        }

        self.document.onStateChanged = { [weak self] state in
            guard let self else { return }
            if state.contains(.inConflict) {
                self.hasExternalConflict = true
            }
        }

        self.editorController.onUserTextEdit = { [weak self] in
            self?.handleUserTextEdit()
        }
        self.editorController.onOpenLink = onOpenLink
        self.editorController.onShowToast = onShowToast
        self.editorController.onSavePastedImage = { [weak self] image in
            self?.savePastedImage(image)
        }
        self.editorController.onTopLineChanged = { [weak self] line in
            self?.liveTopLine = line
        }
    }

    var currentText: String {
        isLoaded ? editorController.currentText : document.text
    }

    /// 异步打开 UIDocument 并加载至编辑器，同时恢复上次光标和滚动位置。
    func openIfNeeded(snapshot: SavedViewportSnapshot?) async {
        guard !isLoaded else { return }
        knownDiskModificationDate = currentDiskModificationDate()

        let success = await document.open()
        if success {
            let loaded = document.text
            editorController.loadDocumentText(
                loaded,
                restoreCaret: snapshot?.caretOffset,
                restoreScrollY: snapshot.map { CGFloat($0.scrollY) }
            )
            wordStats = WordCounter.count(loaded)
            isLoaded = true
            textRevision += 1
            knownDiskModificationDate = currentDiskModificationDate()

            if let legacy = document.detectedLegacyEncodingName {
                normalizationNotice = "已按\(legacy)识别读入，保存时将统一为UTF-8（LF）"
            } else if document.lastNormalizationReport.changed {
                normalizationNotice = "已将换行/BOM归一化为UTF-8（LF）"
            }
        } else {
            loadError = "无法打开文稿：\(WorkspacePath.name(of: logicalPath))"
        }
    }

    /// 显式落盘保存（切后台、关闭标签页或用户触发时调用，平时由 UIDocument 自动保存）。
    func flushSaveIfNeeded() async {
        guard isLoaded, !isSavingExplicitly else { return }
        let latest = editorController.currentText
        guard document.hasUnsavedChanges || latest != document.text else { return }
        isSavingExplicitly = true
        defer { isSavingExplicitly = false }
        document.text = latest
        let saved = await document.save(to: fileURL, for: .forOverwriting)
        if saved {
            knownDiskModificationDate = currentDiskModificationDate()
        }
    }

    /// 退出或关闭 Markdown 文稿时，将末尾锁死在恰好一行空行（标准 LF 单尾换行）。
    func normalizeMarkdownTrailingNewlineIfNeeded() {
        guard isLoaded, isMarkdown else { return }
        let current = editorController.currentText
        let normalized = TextNormalizer.normalizeMarkdownTrailingNewline(current)
        guard normalized != current else { return }
        editorController.applyTrailingNewlineNormalization(normalized)
        document.text = normalized
        document.noteUserEdit()
        wordStats = WordCounter.count(normalized)
        textRevision += 1
    }

    /// 关闭并清理 UIDocument（从会话池移除时调用）。
    func closeDocument() async {
        debounceTask?.cancel()
        normalizeMarkdownTrailingNewlineIfNeeded()
        await flushSaveIfNeeded()
        _ = await document.close()
    }

    /// 放弃未保存修改并关闭 UIDocument（删除磁盘文件前调用，避免 UIDocument 自动保存把已删文件写回磁盘）。
    func discardAndCloseDocument() async {
        debounceTask?.cancel()
        document.updateChangeCount(.cleared)
        _ = await document.close()
    }

    /// 抓取纯内容区域页面截图（只截编辑器或预览 WKWebView，不包含悬浮顶栏、标签条、底栏、顶缘虚化遮罩或总览本身）。
    func captureContentSnapshot(display: DocDisplay) -> UIImage? {
        switch display {
        case .preview:
            return previewSnapshotProvider?()
        case .edit:
            return editorController.capturePureContentSnapshot()
        case .split:
            let editorShot = editorController.capturePureContentSnapshot()
            let previewShot = previewSnapshotProvider?()
            guard let left = editorShot, let right = previewShot else {
                return editorShot ?? previewShot
            }
            let totalSize = CGSize(width: left.size.width + right.size.width, height: max(left.size.height, right.size.height))
            guard totalSize.width > 1, totalSize.height > 1 else { return left }
            let format = UIGraphicsImageRendererFormat()
            format.scale = min(max(left.scale, 1.0), 2.0)
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: totalSize, format: format)
            return renderer.image { _ in
                left.draw(in: CGRect(x: 0, y: 0, width: left.size.width, height: totalSize.height))
                right.draw(in: CGRect(x: left.size.width, y: 0, width: right.size.width, height: totalSize.height))
            }
        }
    }

    func viewportSnapshot() -> SavedViewportSnapshot {
        SavedViewportSnapshot(
            caretOffset: editorController.currentSelection.location,
            scrollY: Double(max(0, editorController.currentScrollDistanceFromTop))
        )
    }

    /// 回到前台扫描目录后调用：比对磁盘修改时间检测外部改动（ADR-007）。
    func checkExternalModification() async {
        guard isLoaded, !isSavingExplicitly else { return }
        guard let diskDate = currentDiskModificationDate() else { return }
        guard let known = knownDiskModificationDate else {
            knownDiskModificationDate = diskDate
            return
        }
        guard abs(diskDate.timeIntervalSince(known)) > 0.5 else { return }
        knownDiskModificationDate = diskDate

        guard let data = try? Data(contentsOf: fileURL) else { return }
        let diskText = MarkdownDocument.decodeText(from: data).text
        if diskText == editorController.currentText { return }

        if document.hasUnsavedChanges {
            // 有未保存内容：展示冲突横幅，绝不静默覆盖
            hasExternalConflict = true
        } else {
            document.text = diskText
            editorController.reloadExternalText(diskText)
            wordStats = WordCounter.count(diskText)
            textRevision += 1
        }
    }

    /// 冲突处理：放弃当前未保存改动，重新载入磁盘版本。
    func resolveConflictByReloadingDisk() {
        guard let data = try? Data(contentsOf: fileURL) else {
            hasExternalConflict = false
            return
        }
        let diskText = MarkdownDocument.decodeText(from: data).text
        document.text = diskText
        editorController.reloadExternalText(diskText)
        wordStats = WordCounter.count(diskText)
        knownDiskModificationDate = currentDiskModificationDate()
        hasExternalConflict = false
        textRevision += 1
    }

    /// 冲突处理：保留当前编辑内容并立即覆写磁盘。
    func resolveConflictByKeepingLocal() async {
        hasExternalConflict = false
        document.noteUserEdit()
        await flushSaveIfNeeded()
    }

    /// 应用全局替换后的新文本。
    func applyExternalBatchReplacement(_ newText: String) {
        guard isLoaded, newText != editorController.currentText else { return }
        editorController.reloadExternalText(newText)
        document.text = newText
        document.noteUserEdit()
        wordStats = WordCounter.count(newText)
        textRevision += 1
    }

    // MARK: - 内部处理

    private func handleUserTextEdit() {
        document.noteUserEdit()
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled, let self else { return }
            let latest = self.editorController.currentText
            self.document.text = latest
            self.wordStats = WordCounter.count(latest)
            self.textRevision += 1
        }
    }

    private func handleUIDocumentExternalReload(_ newText: String) {
        guard isLoaded, newText != editorController.currentText else { return }
        if document.hasUnsavedChanges {
            hasExternalConflict = true
        } else {
            editorController.reloadExternalText(newText)
            wordStats = WordCounter.count(newText)
            textRevision += 1
            knownDiskModificationDate = currentDiskModificationDate()
        }
    }

    /// 粘贴图片自动存进文稿同级 `assets/` 文件夹并返回相对链接（feature-backlog 第一档）。
    private func savePastedImage(_ image: UIImage) -> String? {
        guard let data = image.pngData() else { return nil }
        let assetsDir = fileURL.deletingLastPathComponent().appending(path: "assets", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
            let stamp = ISO8601DateFormatter.compactTimestamp(Date())
            let fileName = "img-\(stamp).png"
            let target = assetsDir.appending(path: fileName)
            try data.write(to: target, options: .atomic)
            return "assets/\(fileName)"
        } catch {
            return nil
        }
    }

    private func currentDiskModificationDate() -> Date? {
        (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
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
    private static let snapshotsKey = "mdmde_viewportSnapshots_v1"

    init() {
        loadSnapshots()
    }

    func existingSession(for path: String) -> DocumentSession? {
        sessions[path]
    }

    func session(
        for path: String,
        fileURL: URL,
        preferences: EditorPreferences,
        onOpenLink: @escaping (String) -> Void,
        onShowToast: @escaping (String) -> Void
    ) -> DocumentSession {
        if let existing = sessions[path] {
            existing.editorController.updatePreferences(preferences)
            return existing
        }
        let created = DocumentSession(
            logicalPath: path,
            fileURL: fileURL,
            preferences: preferences,
            onOpenLink: onOpenLink,
            onShowToast: onShowToast
        )
        sessions[path] = created
        let savedSnapshot = snapshots[path]
        Task {
            await created.openIfNeeded(snapshot: savedSnapshot)
        }
        return created
    }

    func updatePreferences(_ preferences: EditorPreferences) {
        for session in sessions.values {
            session.editorController.updatePreferences(preferences)
        }
    }

    func snapshotAllAndPersist() {
        for (path, session) in sessions where session.isLoaded {
            snapshots[path] = session.viewportSnapshot()
        }
        saveSnapshots()
    }

    func normalizeAllMarkdownTrailingNewlines() {
        for session in sessions.values {
            session.normalizeMarkdownTrailingNewlineIfNeeded()
        }
    }

    func flushAllSaves(normalizeMarkdown: Bool = false) async {
        if normalizeMarkdown {
            normalizeAllMarkdownTrailingNewlines()
        }
        snapshotAllAndPersist()
        for session in sessions.values {
            await session.flushSaveIfNeeded()
        }
    }

    func checkExternalModifications() async {
        for session in sessions.values {
            await session.checkExternalModification()
        }
    }

    func closeAndRemove(path: String) {
        guard let session = sessions.removeValue(forKey: path) else { return }
        if session.isLoaded {
            snapshots[path] = session.viewportSnapshot()
            saveSnapshots()
        }
        Task {
            await session.closeDocument()
        }
    }

    /// 删除磁盘文件或文件夹前立即放弃并关闭对应会话，防止 UIDocument 复活已删除文件。
    func discardAndRemove(prefix: String) {
        let matching = sessions.keys.filter { $0 == prefix || $0.hasPrefix(prefix + "/") }
        for path in matching {
            snapshots.removeValue(forKey: path)
            if let session = sessions.removeValue(forKey: path) {
                Task {
                    await session.discardAndCloseDocument()
                }
            }
        }
        if !matching.isEmpty {
            saveSnapshots()
        }
    }

    func closeUnused(keeping activePaths: Set<String>) {
        let unused = sessions.keys.filter { !activePaths.contains($0) }
        for path in unused {
            closeAndRemove(path: path)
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
