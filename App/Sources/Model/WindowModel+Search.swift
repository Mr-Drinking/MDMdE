// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WindowModel 的地址栏：路径直达、文件名模糊匹配、异步防抖的全文搜索。

import Foundation
import MarkdownCore
import SwiftUI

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
        isSearchingText = true
        textSearchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            await self?.searchText(needle)
        }
    }

    private func searchText(_ needle: String) async {
        // 尚未下载的云端文件跳过，不触发静默全量下载
        var urls: [String: URL] = [:]
        var sources: [TextSearch.Source] = []
        for path in store.files where store.isEditableTextFile(path) {
            if let session = sessions.existingSession(for: path), session.isLoaded {
                sources.append(.init(path: path, text: session.currentText))
            } else if !store.isCloudOnlyFile(path), let url = store.url(for: path) {
                urls[path] = url
                sources.append(.init(path: path, text: nil))
            }
        }
        // 查的时候文件夹可能换了名字
        let names = store.folderNames()
        let results = TextSearch.hits(for: needle, in: sources) { [urls] path in
            guard let url = urls[path] else { return nil }
            return try? await WorkspaceStore.loadText(from: url)
        }
        for await hits in results {
            guard !Task.isCancelled else { return }
            searchedText = needle
            searchHits = hits.map { TextHit(path: store.currentPath($0.path, since: names), lineNumber: $0.lineNumber, line: $0.line) }
        }
        if !Task.isCancelled { isSearchingText = false }
    }

    private func clearTextSearch() {
        searchHits = []
        searchedText = ""
        isSearchingText = false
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
                openFile(hit.path, atOneBasedLine: hit.lineNumber)
                return true
            }
        } else if let first = searchFiles(trimmed).first {
            endAddressEditing()
            openFile(first)
            return true
        }
        return false
    }

    func beginAddressEditing(mode: QuickOpenMode? = nil) {
        // 开着总览时按 ⌘L：地址栏在页面上，先回到页面
        closeTabOverview()
        collapsePersistentFileSheet()
        if let mode { quickOpenMode = mode }
        let editable = currentEditableAddress
        addressOriginal = editable
        addressQuery = editable
        withAnimation(.easeInOut(duration: 0.22)) {
            isAddressEditing = true
        }
    }

    func endAddressEditing() {
        guard isAddressEditing else { return }
        textSearchTask?.cancel()
        clearTextSearch()
        dismissKeyboard()
        withAnimation(.easeInOut(duration: 0.2)) {
            isAddressEditing = false
            addressQuery = ""
            addressOriginal = ""
        }
    }
}
