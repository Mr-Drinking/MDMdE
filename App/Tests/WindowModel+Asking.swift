// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import MarkdownCore
@testable import MDMdE

extension SharedAppStore {
    /// 停在别的页（或者起始页）的窗口会看到的那一条横幅。
    var currentNotice: WindowNotice.Entry? { notice(on: nil) }
}

/// 用例按种类看窗口里在问什么。放进去和 App 里一样经 `ask` 排队；设成 nil 当作点了「好」或者「取消」。
extension WindowModel {
    private func first<Value>(_ pick: (WindowDialog) -> Value?) -> Value? {
        dialogs.all.lazy.compactMap(pick).first
    }

    private func replace(_ isSameKind: (WindowDialog) -> Bool, with dialog: WindowDialog?) {
        if let old = dialogs.all.first(where: isSameKind) { cancelDialog(old.id) }
        if let dialog { ask(dialog) }
    }

    var pendingErrorAlert: PendingErrorAlert? {
        get { first { if case .error(let alert) = $0 { alert } else { nil } } }
        set { replace({ if case .error = $0 { true } else { false } }, with: newValue.map(WindowDialog.error)) }
    }

    var createItemRequest: CreateItemRequest? {
        get { first { if case .create(let request) = $0 { request } else { nil } } }
        set { replace({ if case .create = $0 { true } else { false } }, with: newValue.map(WindowDialog.create)) }
    }

    var renameRequest: RenameRequest? {
        get { first { if case .rename(let request) = $0 { request } else { nil } } }
        set { replace({ if case .rename = $0 { true } else { false } }, with: newValue.map(WindowDialog.rename)) }
    }

    var pendingMoveConflict: PendingMoveConflict? {
        get { first { if case .moveConflict(let request) = $0 { request } else { nil } } }
        set { replace({ if case .moveConflict = $0 { true } else { false } }, with: newValue.map(WindowDialog.moveConflict)) }
    }

    /// 删文件、文件夹的，不含删整个根文件夹。
    var pendingDeleteRequest: PendingDeleteRequest? {
        get { first { if case .delete(let request) = $0, !request.isRootFolder { request } else { nil } } }
        set {
            replace({ if case .delete(let request) = $0 { !request.isRootFolder } else { false } }, with: newValue.map(WindowDialog.delete))
        }
    }

    var folderDeleteRequest: PendingDeleteRequest? {
        first { if case .delete(let request) = $0, request.isRootFolder { request } else { nil } }
    }

    var pendingRemoveWorkspace: RemoveWorkspaceRequest? {
        first { if case .removeWorkspace(let request) = $0 { request } else { nil } }
    }

    var pendingExternalURL: URL? {
        first { if case .externalURL(let url, _) = $0 { url } else { nil } }
    }

    var pendingMissingLocalLink: PendingMissingLink? {
        get { first { if case .missingLink(let request) = $0 { request } else { nil } } }
        set { replace({ if case .missingLink = $0 { true } else { false } }, with: newValue.map(WindowDialog.missingLink)) }
    }

    var pendingConflictReload: PendingDocumentAction? {
        get { first { if case .conflictReload(let request) = $0 { request } else { nil } } }
        set { replace({ if case .conflictReload = $0 { true } else { false } }, with: newValue.map(WindowDialog.conflictReload)) }
    }

    /// 从大纲里删掉一节的确认框。
    var pendingSectionDeletion: PendingSectionDeletion? {
        first { if case .deleteSection(let request) = $0 { request } else { nil } }
    }

    /// 在大纲里长按 `title`，点「删除章节」（`all`：及其子章节），再在确认框里点「删除」。没有问的返回 false。
    @discardableResult
    func deleteInOutline(_ title: String, all: Bool = false, in path: WorkspacePath, beforeConfirming: () -> Void = {}) async -> Bool {
        guard let text = openText(of: path) else { return false }
        let headings = OutlineScanner.headings(in: text)
        guard let index = headings.firstIndex(where: { $0.title == title }) else { return false }
        let lines = OutlineTree(headings).lines(of: index, withSubsections: all, lineCount: OutlineSection.lineCount(of: text))
        await requestDeleteFromOutline(headings[index], lines, includesSubsections: all, of: text, inDocument: path)
        guard let request = pendingSectionDeletion else { return false }
        beforeConfirming()
        confirmDeleteFromOutline(request)
        return true
    }

    var pendingUTF8Convert: PendingDocumentAction? {
        get { first { if case .utf8Convert(let request) = $0 { request } else { nil } } }
        set { replace({ if case .utf8Convert = $0 { true } else { false } }, with: newValue.map(WindowDialog.utf8Convert)) }
    }

    var fileImporterRequest: FileImporterRequest? {
        first { if case .fileImporter(let request, _) = $0 { request } else { nil } }
    }

    /// 在正问着的选择器里选好了这些。
    func pick(_ urls: [URL]) {
        for case .fileImporter(let request, let id) in dialogs.all { return confirmFileImporter(request, id: id, urls) }
    }

    var quickLookURL: URL? {
        first { if case .quickLook(let request) = $0 { request.url } else { nil } }
    }

    /// 按队列里第一个上面的按钮，和系统提示框按下去时做的一样。没有这个按钮返回 false。
    func press(_ title: String, input: String = "") -> Bool {
        guard let button = dialogs.all.first?.buttons(in: self).first(where: { $0.title == title }) else { return false }
        button.action(self, input)
        return true
    }

    /// 不问，直接从列表里移除。
    func removeWorkspace(at path: WorkspacePath) { removeWorkspace(RemoveWorkspaceRequest(path: path, name: store.shown(path).name)) }

    /// 队列里第一个答完、收起。
    func dismissFirstDialog() {
        if let id = dialogs.all.first?.id { cancelDialog(id) }
    }
}
