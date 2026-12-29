// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 「统一格式」：「更多」菜单里只改当前这一篇，设置里改所有文稿。怎么改在包里（`ListFormat.unified`），一篇篇做在 `FormatUnifier`。

import MarkdownCore
import UIKit

/// 要不要把已有的文稿也改成现在的写法。
struct PendingFormatUnification: Identifiable {
    let id = UUID()
    let style: ListFormat
    /// 刚在设置里换了写法才有，取消时换回去。
    let previous: ListFormat?
    /// 要改的，和没下载、此刻读不出，轮到时才知道要不要改的。
    let paths: [WorkspacePath], unchecked: [WorkspacePath]
}

extension WindowModel {
    // MARK: 当前这一篇

    var canUnifyCurrentDocument: Bool { currentDocument?.isMarkdown == true }

    /// 能在编辑区里撤销。
    func unifyCurrentDocument() {
        guard let path = currentDocument, let session = menuSession(for: path, inTab: selectedID) else { return }
        guard session.isLoaded, session.canEdit, !session.hasPendingAttachments else { return showToast("现在无法更改这篇文稿") }
        guard let text = editorPreferences.listFormat.unified(session.currentText) else { return showToast("格式已经统一") }
        // 撤销记在这个窗口的编辑器里。只看过预览的还没有编辑器，先建好
        _ = session.editorController(for: windowID, preferences: editorPreferences)
        session.applyExternalBatchReplacement(text)
        showToast("已统一格式")
    }

    // MARK: 所有文稿

    /// 设置里换了写法：马上记下，以后写的照它；已有的文稿要改的，问一声。
    func changeListFormat(to style: ListFormat) {
        let old = editorPreferences.listFormat
        guard style != old, !shared.formats.isWorking else { return }
        editorPreferences.listFormat = style
        // 接连换了两样，上一次还没问出来：取消时一起换回去
        askToUnify(replacing: checkingFormats?.previous ?? old)
    }

    /// 设置里的「统一所有文稿的格式…」。
    func requestUnifyAll() {
        guard shared.formats.work == nil else { return }
        askToUnify(replacing: nil)
    }

    private func askToUnify(replacing previous: ListFormat?) {
        checkingFormats?.task.cancel()
        let style = editorPreferences.listFormat
        let task = Task {
            let found = await shared.formats.candidates(for: style)
            guard !Task.isCancelled else { return }
            checkingFormats = nil
            // 只有还不知道的、又不是用户自己要统一的，不打扰
            if found.toChange.isEmpty, found.unchecked.isEmpty || previous != nil {
                if previous == nil { showToast("所有文稿的格式已经统一") }
                return
            }
            ask(.unifyFormats(PendingFormatUnification(style: style, previous: previous, paths: found.toChange, unchecked: found.unchecked)))
        }
        checkingFormats = (previous, task)
    }

    /// 「取消」：刚换的写法换回去。
    func cancelUnify(_ request: PendingFormatUnification) {
        guard finishDialog(request.id) else { return }
        if let previous = request.previous, editorPreferences.listFormat == request.style { editorPreferences.listFormat = previous }
    }

    func confirmUnify(_ request: PendingFormatUnification) {
        guard finishDialog(request.id) else { return }
        let paths = request.paths + request.unchecked
        // 签不出的只跳过云端的，本机和外部文件夹照改
        let permit = try? store.iCloudImportPermit(touching: paths)
        runFormats(on: paths) { [self] in
            guard let report = await shared.formats.unify(paths, as: request.style, permit: permit) else { return }
            show(report, "统一", done: "已统一\(report.changed)篇文稿的格式", stopped: "已停止，统一了\(report.changed)篇文稿")
        }
    }

    func requestRestoreFormats() {
        guard shared.formats.work == nil, shared.formats.originalCount > 0 else { return }
        ask(.restoreFormats())
    }

    func confirmRestoreFormats(_ id: UUID) {
        guard finishDialog(id) else { return }
        let paths = shared.formats.originals.all().map(\.path), permit = try? store.iCloudImportPermit(touching: paths)
        runFormats(on: paths) { [self] in
            guard let report = await shared.formats.restore(permit: permit) else { return }
            show(report, "恢复", done: "已恢复\(report.changed)篇文稿", stopped: "已停止，恢复了\(report.changed)篇文稿")
        }
    }

    func confirmDeleteOriginals(_ id: UUID) {
        guard finishDialog(id), !shared.formats.isWorking else { return }
        shared.formats.deleteOriginals()
    }

    /// 文件列表里各分区标题也转圈，能停。
    private func runFormats(on paths: [WorkspacePath], _ work: @escaping @MainActor () async -> Void) {
        let sections = Set(paths.map { WorkspacePath($0.scope) })
        shared.fileActivities.start(.unify, on: Array(sections), stopping: { [formats = shared.formats] in formats.stop() }, work)
    }

    private func show(_ report: FormatReport, _ action: String, done: String, stopped: String) {
        guard !report.skipped.isEmpty else { return showToast(report.isStopped ? stopped : done) }
        let reasons = FormatSkip.allCases.compactMap { reason -> String? in
            let names = report.skipped.filter { $0.reason == reason }.map { store.shown($0.path).name }
            return QuotedListFormatting.documents(names).map { "\($0)：\(reason.message)。" }
        }
        showError(title: "\(report.skipped.count)篇文稿未\(action)", message: ([report.isStopped ? stopped : done].map { $0 + "。" } + reasons).joined(separator: "\n"))
    }
}
