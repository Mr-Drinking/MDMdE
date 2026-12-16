// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WindowModel 的地址栏：路径直达、文件名模糊匹配、异步防抖的全文搜索，以及先统计、确认后才动手的全局替换。

import Foundation
import MarkdownCore
import SwiftUI

extension WindowModel {
    // MARK: 路径直达、异步防抖全文搜索与带确认的安全全局替换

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
        cancelGlobalReplacePreparation()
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

            let hits = await Task.detached(priority: .userInitiated) { () -> [TextHit] in
                var diskTexts: [String: String] = [:]
                for item in candidates {
                    if Task.isCancelled { return [] }
                    if let data = WorkspaceStore.readData(from: item.url) {
                        diskTexts[item.path] = MarkdownDocument.decodeText(from: data).text
                    }
                }
                var collected: [TextHit] = []
                for path in orderedPaths {
                    if Task.isCancelled { return [] }
                    guard let content = openSnapshot[path] ?? diskTexts[path] else { continue }
                    let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                    for (idx, line) in lines.enumerated() where line.localizedCaseInsensitiveContains(needle) {
                        collected.append(TextHit(path: path, lineNumber: idx + 1, line: String(line)))
                        if collected.count >= 200 { return collected }
                    }
                }
                return collected
            }.value

            guard !Task.isCancelled, let self else { return }
            self.searchHits = hits
            self.isSearchingText = false
        }
    }

    func prepareGlobalReplace(needle: String, replacement: String) {
        let trimmed = needle.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !isPreparingGlobalReplace else { return }
        var openTexts: [String: String] = [:]
        var diskURLs: [String: URL] = [:]
        let paths = store.allFilesSorted.filter { store.isEditableTextFile($0) }

        for path in paths {
            if let session = sessions.existingSession(for: path), session.isLoaded {
                guard !session.requiresUTF8Conversion, !session.hasExternalConflict, !session.wasDeletedRemotely else { continue }
                openTexts[path] = session.currentText
            } else if !store.isCloudOnlyFile(path) {
                diskURLs[path] = store.url(for: path)
            }
        }

        isPreparingGlobalReplace = true
        let worker = Task.detached(priority: .userInitiated) { [openTexts, diskURLs] in
            var filePaths: [String] = []
            var matchCount = 0
            for path in paths {
                if Task.isCancelled { break }
                let text = openTexts[path] ?? diskURLs[path]
                    .flatMap { WorkspaceStore.readData(from: $0) }
                    .flatMap { TextNormalizer.decodeUTF8($0)?.text }
                guard let text else { continue }
                let count = Self.countCaseInsensitiveMatches(of: trimmed, in: text)
                if count > 0 {
                    filePaths.append(path)
                    matchCount += count
                }
            }
            return (filePaths, matchCount)
        }
        globalReplaceTask = Task { [weak self] in
            let (filePaths, matchCount) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            self.isPreparingGlobalReplace = false
            self.globalReplaceTask = nil
            guard matchCount > 0 else {
                self.showToast("没有找到可替换的UTF-8文稿内容")
                return
            }
            self.pendingGlobalReplace = PendingGlobalReplace(
                needle: trimmed, replacement: replacement, filePaths: filePaths, matchCount: matchCount
            )
        }
    }

    func cancelGlobalReplacePreparation() {
        globalReplaceTask?.cancel()
        globalReplaceTask = nil
        isPreparingGlobalReplace = false
    }

    func confirmGlobalReplace(_ pending: PendingGlobalReplace) {
        pendingGlobalReplace = nil
        var diskTargets: [(path: String, url: URL, isMarkdown: Bool)] = []
        var memoryReplacedFiles = 0
        var memoryReplacedMatches = 0

        for path in pending.filePaths {
            if let session = sessions.rawSession(for: path) {
                guard session.isLoaded, !session.requiresUTF8Conversion, !session.hasExternalConflict, !session.wasDeletedRemotely else {
                    continue
                }
                let matches = Self.countCaseInsensitiveMatches(of: pending.needle, in: session.currentText)
                guard matches > 0 else { continue }
                let updated = session.currentText.replacingOccurrences(
                    of: pending.needle,
                    with: pending.replacement,
                    options: .caseInsensitive
                )
                if updated != session.currentText {
                    session.applyExternalBatchReplacement(updated)
                    memoryReplacedFiles += 1
                    memoryReplacedMatches += matches
                }
            } else if !store.isCloudOnlyFile(path), let url = store.url(for: path) {
                diskTargets.append((path, url, store.isMarkdownFile(path)))
            }
        }

        let needle = pending.needle
        let replacement = pending.replacement
        let targets = diskTargets
        Task { [weak self] in
            guard let self else { return }
            let diskResult: (failed: [String], files: Int, matches: Int) = await self.sessions.withBusyPaths(targets.map(\.path)) {
                await Task.detached(priority: .userInitiated) { () -> ([String], Int, Int) in
                    var failed: [String] = []
                    var replacedFiles = 0
                    var replacedMatches = 0
                    for item in targets {
                        let access = SecurityScopedFileAccess(item.url)
                        defer { withExtendedLifetime(access) {} }
                        var coordError: NSError?
                        var opError: Error?
                        var didReplace = false
                        var itemMatches = 0
                        NSFileCoordinator().coordinate(writingItemAt: item.url, options: .forReplacing, error: &coordError) { coord in
                            do {
                                let data = try Data(contentsOf: coord)
                                guard let decoded = TextNormalizer.decodeUTF8(data) else { return }
                                let count = Self.countCaseInsensitiveMatches(of: needle, in: decoded.text)
                                guard count > 0 else { return }
                                let updated = decoded.text.replacingOccurrences(
                                    of: needle,
                                    with: replacement,
                                    options: .caseInsensitive
                                )
                                if updated != decoded.text {
                                    let snapshot = DocumentSaveSnapshot(editorText: updated, isMarkdown: item.isMarkdown)
                                    try Data(snapshot.diskText.utf8).write(to: coord, options: .atomic)
                                    didReplace = true
                                    itemMatches = count
                                }
                            } catch {
                                opError = error
                            }
                        }
                        if coordError != nil || opError != nil {
                            failed.append(item.path)
                        } else if didReplace {
                            replacedFiles += 1
                            replacedMatches += itemMatches
                        }
                    }
                    return (failed, replacedFiles, replacedMatches)
                }.value
            }

            if self.isAddressEditing {
                self.updateTextSearchQuery(pending.needle)
            }
            let totalFiles = memoryReplacedFiles + diskResult.files
            let totalMatches = memoryReplacedMatches + diskResult.matches
            if diskResult.failed.isEmpty {
                self.showToast("已替换\(totalMatches)处（共\(totalFiles)个文件）")
            } else {
                self.showError(
                    title: "部分文件替换失败",
                    message: "以下\(diskResult.failed.count)个文件未能写入：\(diskResult.failed.map(WorkspacePath.name).joined(separator: "、"))"
                )
            }
        }
    }

    private nonisolated static func countCaseInsensitiveMatches(of needle: String, in text: String) -> Int {
        var count = 0
        var searchStart = text.startIndex
        while let range = text.range(of: needle, options: .caseInsensitive, range: searchStart..<text.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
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
        cancelGlobalReplacePreparation()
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
