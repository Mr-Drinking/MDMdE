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

    /// 看不到里面有哪些文稿的地方，各一句。
    static func unlisted(in store: WorkspaceStore) -> [String] {
        let stages = store.unlistedStages
        // iCloud看冻没冻结：从没用过iCloud云盘的设备也答`unavailable`，不能每次搜索都提它
        let isFolderUnreadable = stages.contains { $0.value == .incomplete || $0.value == .unavailable && $0.key != .iCloud }
        return [
            store.isICloudFrozen ? "iCloud不可用，里面的文稿没有查找。" : nil,
            isFolderUnreadable ? "有的文件夹无法读取，里面的文稿没有查找。" : nil,
            stages.values.contains(.waiting) ? "有的文件夹正在读取，里面的文稿还没有查找。" : nil,
        ].compactMap(\.self)
    }
}

extension WindowModel {
    // MARK: 路径直达与异步防抖全文搜索

    func resolvePath(_ raw: String) -> PathResolution {
        PathResolver.resolve(
            raw,
            currentDocument: currentDocument,
            lastOpenedFolder: lastOpenedFolder,
            roots: store.workspaces.map(\.path),
            documents: store.files,
            folders: store.folders,
            names: store.externalNames,
            settings: settingsMap
        )
    }

    func suggestedNewDocumentPath(from raw: String) -> WorkspacePath? {
        PathResolver.suggestedNewDocumentPath(
            from: raw,
            currentDocument: currentDocument,
            defaultWorkspace: defaultWorkspace,
            roots: store.workspaces.map(\.path),
            documents: store.files,
            folders: store.folders,
            names: store.externalNames
        )
    }

    /// 文件名、路径对得上的文稿。开头写了哪一处的只找那一处，只写了开头的列出那一处的全部。
    func searchFiles(_ query: String) -> [WorkspacePath] {
        let input = AddressInput(query)
        let files: [WorkspacePath]
        switch input.place {
        case .files(let scope)?: files = store.allFilesSorted.filter { $0.scope == scope }
        case .settings?: return []
        case nil:
            guard !input.path.isEmpty else { return [] }
            files = store.allFilesSorted
        }
        return PathResolver.ranked(files, matching: input.path, name: \.name, path: { store.shown($0).inner })
    }

    /// 写了`Settings://`才找设置（作者定），没写的为 nil。
    func searchSettings(_ query: String) -> [SettingsPlace]? {
        let input = AddressInput(query)
        return input.place == .settings ? settingsMap.search(input.path) : nil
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
        for await report in TextSearch.reports(for: needle, in: texts.sources, names: store.externalNames, patience: shared.linkCheckLimit, reading: texts.read) {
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
        return [SearchGap.unread(searchUnread)].compactMap(\.self) + SearchGap.unlisted(in: store)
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
            case .settings(let place):
                presentSettings(at: place)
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
        } else if let place = searchSettings(trimmed)?.first {
            presentSettings(at: place)
            return true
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
        withAnimation(.addressBar) { isAddressEditing = false } completion: { [weak self] in
            if self?.isSearchPageShown == false { self?.isCoveredBySearch = false }
        }
    }
}
