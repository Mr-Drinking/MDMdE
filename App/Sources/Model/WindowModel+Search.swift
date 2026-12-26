// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WindowModel 的地址栏：路径直达、文件名模糊匹配、异步防抖的全文搜索。

import Foundation
import MarkdownCore
import SwiftUI

/// 没查到的怎么说，全文搜索和「链接与引用」面板共用。
enum SearchGap {
    static func unread(_ count: Int) -> String? { count > 0 ? "有\(count)篇尚未下载或无法读取，没有查找。" : nil }
    static let unlistedFolders = "有的文件夹无法读取，里面的文稿没有查找。"
}

extension WindowModel {
    // MARK: 路径直达与异步防抖全文搜索

    func resolvePath(_ raw: String) -> PathResolution {
        PathResolver.resolve(
            raw,
            currentDocument: currentDocument,
            lastOpenedFolder: lastOpenedFolder,
            workspaceNames: store.workspaces.map(\.name),
            documents: store.files,
            folders: store.folders,
            workspaceScopes: store.workspaceDisplayScopes()
        )
    }

    func suggestedNewDocumentPath(from raw: String) -> String? {
        PathResolver.suggestedNewDocumentPath(
            from: raw,
            currentDocument: currentDocument,
            defaultWorkspace: defaultWorkspace,
            workspaceNames: store.workspaces.map(\.name),
            documents: store.files,
            folders: store.folders,
            workspaceScopes: store.workspaceDisplayScopes()
        )
    }

    func searchFiles(_ query: String) -> [String] {
        let needle = query.lowercased().filter { !$0.isWhitespace }
        guard !needle.isEmpty else { return [] }
        let scored: [(String, Int)] = store.allFilesSorted.compactMap { path in
            if let s = PathResolver.fuzzyScore(query: needle, candidate: WorkspacePath.name(of: path)) {
                return (path, s)
            }
            if let s = PathResolver.fuzzyScore(query: needle, candidate: displayPath(of: path)) {
                return (path, s + 1000)
            }
            return nil
        }
        return scored.sorted { $0.1 < $1.1 }.map(\.0)
    }

    /// 又输入了字就取消上一次。新结果出来以前，列表里还是上一个词的，不闪一下空白。
    func updateTextSearchQuery(_ query: String) {
        textSearchTask?.cancel()
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else {
            clearTextSearch()
            return
        }
        searchingText = needle
        textSearchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            await self?.searchText(needle)
        }
    }

    private func searchText(_ needle: String) async {
        let texts = shared.documentTexts(of: store.files.lazy.filter { [store] in store.isEditableTextFile($0) })
        // 查的时候文件夹可能换了名字
        let names = store.folderNames()
        for await report in TextSearch.reports(for: needle, in: texts.sources, reading: texts.read) {
            guard !Task.isCancelled else { return }
            if searchedText != needle { expandedHits = [] }
            searchedText = needle
            searchHits = report.hits.map { $0.moved(to: store.currentPath($0.path, since: names)) }
            searchUnread = report.unread + texts.skipped
            didSearchStopEarly = report.hits.count >= TextSearch.limit
        }
        if !Task.isCancelled { searchingText = nil }
    }

    /// 查到一半文稿改名、删掉了，重新查：下一次交出来的还是开始查时的名字，会把旧的几行放回来。
    func restartTextSearchIfRunning() {
        if let searchingText { updateTextSearchQuery(searchingText) }
    }

    /// 全文搜索哪些没查到，各一句。还在查的、找够数就停了的，数不全，不说。
    var textSearchGaps: [String] {
        guard !isSearchingText, !didSearchStopEarly else { return [] }
        let stages = store.unlistedStages
        // iCloud看冻没冻结：从没用过iCloud云盘的设备也答`unavailable`，不能每次搜索都提它
        let isFolderUnreadable = stages.contains { $0.value == .incomplete || $0.value == .unavailable && $0.key != .iCloud }
        return [
            SearchGap.unread(searchUnread),
            store.isICloudFrozen ? "iCloud不可用，里面的文稿没有查找。" : nil,
            isFolderUnreadable ? SearchGap.unlistedFolders : nil,
            stages.values.contains(.waiting) ? "有的文件夹正在读取，里面的文稿还没有查找。" : nil,
        ].compactMap(\.self)
    }

    private func clearTextSearch() {
        searchHits = []
        expandedHits = []
        searchUnread = 0
        searchedText = ""
        didSearchStopEarly = false
        searchingText = nil
    }

    @discardableResult
    func submitAddress(_ raw: String, usesSidebar: Bool) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            endAddressEditing()
            return false
        }
        if !trimmed.hasPrefix("%") {
            switch resolvePath(trimmed) {
            case .document(let path):
                endAddressEditing()
                openFile(path)
                return true
            case .folder(let folder):
                endAddressEditing()
                revealInFileTree(folder, usesSidebar: usesSidebar)
                return true
            case .notFound:
                break
            }
        }
        if trimmed.hasPrefix("%") || quickOpenMode == .text {
            // 列表里还是上一个词的结果时不算数，等新的出来
            let needle = trimmed.hasPrefix("%") ? trimmed.dropFirst().trimmingCharacters(in: .whitespaces) : trimmed
            if searchedText == needle, let hit = searchHits.first {
                endAddressEditing()
                openFile(hit.path, atOneBasedLine: hit.first.number)
                return true
            }
        } else if let first = searchFiles(trimmed).first {
            endAddressEditing()
            openFile(first)
            return true
        }
        return false
    }

    /// 光标在这一页的正文里，键盘打的字会进正文。
    var isTypingInEditor: Bool {
        existingSession(for: currentTab)?.existingEditorController(for: windowID)?.textView.isFirstResponder == true
    }

    func beginAddressEditing(mode: QuickOpenMode? = nil) {
        // 开着总览时按 ⌘L：地址栏在页面上，先回到页面
        closeTabOverview()
        collapsePersistentFileSheet()
        if let mode { quickOpenMode = mode }
        let editable = currentEditableAddress
        clearTextSearch()
        addressOriginal = editable
        addressQuery = editable
        withAnimation(.addressBar) {
            isAddressEditing = true
        }
    }

    func endAddressEditing() {
        guard isAddressEditing else { return }
        textSearchTask?.cancel()
        dismissKeyboard()
        // 查询词、查到的结果留到下次点开再换：搜索页和输入框还要淡一会儿，先清掉的话字会先没
        withAnimation(.addressBar) { isAddressEditing = false }
    }
}
