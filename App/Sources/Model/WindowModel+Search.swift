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

    func updateTextSearchQuery(_ query: String) {
        textSearchTask?.cancel()
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else {
            searchHits = []
            isSearchingText = false
            return
        }
        isSearchingText = true

        // 收集主线程上已打开会话文本与待读磁盘文件 URL（跳过尚未下载的云端文件，不触发静默全量下载）
        var openTexts: [String: String] = [:]
        var diskCandidates: [(path: String, url: URL)] = []
        for path in store.allFilesSorted where store.isEditableTextFile(path) {
            if let session = sessions.existingSession(for: path), session.isLoaded {
                openTexts[path] = session.currentText
            } else if !store.isCloudOnlyFile(path), let url = store.url(for: path) {
                diskCandidates.append((path, url))
            }
        }
        let openSnapshot = openTexts
        let candidates = diskCandidates
        let orderedPaths = store.allFilesSorted.filter { store.isEditableTextFile($0) }

        textSearchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }

            let hits = try? await Self.findText(needle, in: orderedPaths, openTexts: openSnapshot, reading: candidates)

            guard !Task.isCancelled, let self else { return }
            self.searchHits = hits ?? []
            self.isSearchingText = false
        }
    }

    /// 又输入了字就取消这一次，卡在一篇读不出来的云端文稿上也能马上停下。
    @concurrent
    private static func findText(
        _ needle: String, in orderedPaths: [String], openTexts: [String: String], reading candidates: [(path: String, url: URL)]
    ) async throws(CancellationError) -> [TextHit] {
        var diskTexts: [String: String] = [:]
        for item in candidates {
            if let data = try await WorkspaceStore.loadData(from: item.url) {
                diskTexts[item.path] = MarkdownDocument.decodeText(from: data).text
            }
        }
        var collected: [TextHit] = []
        for path in orderedPaths {
            if Task.isCancelled { throw CancellationError() }
            guard let content = openTexts[path] ?? diskTexts[path] else { continue }
            let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            for (idx, line) in lines.enumerated() where line.localizedCaseInsensitiveContains(needle) {
                collected.append(TextHit(path: path, lineNumber: idx + 1, line: String(line)))
                if collected.count >= 200 { return collected }
            }
        }
        return collected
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
            if let hit = searchHits.first {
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
        searchHits = []
        isSearchingText = false
        dismissKeyboard()
        withAnimation(.easeInOut(duration: 0.2)) {
            isAddressEditing = false
            addressQuery = ""
            addressOriginal = ""
        }
    }
}
