// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 工作区路径规范化、地址栏路径直达解析、逐标签页浏览历史栈（纯逻辑，配单元测试，AGENTS.md 第 1 条）。

import Foundation

/// 内部统一逻辑路径工具（形式：`工作区名/子目录/文件名.md`）。
public enum WorkspacePath {

    public static func workspace(of path: String) -> String {
        path.split(separator: "/").first.map(String.init) ?? ""
    }

    public static func name(of path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    public static func parent(of path: String) -> String {
        path.split(separator: "/").dropLast().joined(separator: "/")
    }

    /// 相对工作区根目录的路径（不含第一段工作区名）。
    public static func relative(_ path: String) -> String {
        let parts = path.split(separator: "/")
        guard parts.count > 1 else { return path }
        return parts.dropFirst().joined(separator: "/")
    }

    /// 各级父文件夹，从最近一级排到工作区根。
    public static func ancestors(of path: String) -> [String] {
        var result: [String] = []
        var current = parent(of: path)
        while !current.isEmpty {
            result.append(current)
            current = parent(of: current)
        }
        return result
    }

    /// 把文稿内的相对链接解析为完整逻辑路径；越出工作区边界时返回 nil。
    public static func resolveLink(_ link: String, from documentPath: String) -> String? {
        let cleaned = link.split(separator: "#", maxSplits: 1).first.map(String.init) ?? link
        let decoded = cleaned.removingPercentEncoding ?? cleaned
        guard !decoded.isEmpty else { return nil }
        var parts = parent(of: documentPath).split(separator: "/").map(String.init)
        guard let workspace = parts.first else { return nil }
        for component in decoded.split(separator: "/") {
            switch component {
            case ".":
                continue
            case "..":
                guard parts.count > 1 else { return nil }
                parts.removeLast()
            default:
                parts.append(String(component))
            }
        }
        return parts.first == workspace ? parts.joined(separator: "/") : nil
    }
}

/// 地址栏路径直达解析结果。
public enum PathResolution: Equatable, Sendable {
    case document(String)
    case folder(String)
    case notFound
}

/// 地址栏路径直达解析器与模糊文件搜索（纯函数，无 UIKit/文件系统依赖）。
public enum PathResolver {

    public static func resolve(
        _ raw: String,
        currentDocument: String?,
        lastOpenedFolder: String?,
        workspaceNames: [String],
        documents: Set<String>,
        folders: Set<String>
    ) -> PathResolution {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("~/") { cleaned.removeFirst(2) }
        while cleaned.hasPrefix("./") { cleaned.removeFirst(2) }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        while cleaned.contains("//") { cleaned = cleaned.replacingOccurrences(of: "//", with: "/") }
        guard !cleaned.isEmpty else { return .notFound }

        var candidates: [String] = []
        if let doc = currentDocument, let rel = WorkspacePath.resolveLink(cleaned, from: doc) {
            candidates.append(rel)
        }
        if let doc = currentDocument {
            let ws = WorkspacePath.workspace(of: doc)
            if !ws.isEmpty { candidates.append("\(ws)/\(cleaned)") }
        }
        if let last = lastOpenedFolder, !last.isEmpty {
            let ws = WorkspacePath.workspace(of: last)
            if !ws.isEmpty { candidates.append("\(ws)/\(cleaned)") }
        }
        candidates.append(cleaned)
        for ws in workspaceNames {
            candidates.append("\(ws)/\(cleaned)")
        }

        // 1. 精确匹配（含省略 .md / .markdown 扩展名）
        for candidate in candidates {
            if documents.contains(candidate) { return .document(candidate) }
            if !candidate.hasSuffix(".md"), documents.contains(candidate + ".md") {
                return .document(candidate + ".md")
            }
            if !candidate.hasSuffix(".markdown"), documents.contains(candidate + ".markdown") {
                return .document(candidate + ".markdown")
            }
            if folders.contains(candidate) { return .folder(candidate) }
        }

        // 2. 大小写不敏感精确匹配
        let sortedDocs = documents.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let sortedFolders = folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let lowerCandidates = candidates.map { $0.lowercased() }
        for lc in lowerCandidates {
            if let hit = sortedDocs.first(where: {
                let k = $0.lowercased()
                return k == lc || (!lc.hasSuffix(".md") && k == lc + ".md")
            }) {
                return .document(hit)
            }
            if let hit = sortedFolders.first(where: { $0.lowercased() == lc }) {
                return .folder(hit)
            }
        }

        // 3. 跨工作区后缀路径匹配（如在起始页输入 `docs/scope.md`）
        let suffixNeedle = "/" + cleaned.lowercased()
        let suffixNeedleMd = cleaned.lowercased().hasSuffix(".md") ? suffixNeedle : suffixNeedle + ".md"
        if let hit = sortedDocs.first(where: {
            let low = $0.lowercased()
            return low.hasSuffix(suffixNeedle) || low.hasSuffix(suffixNeedleMd)
        }) {
            return .document(hit)
        }
        if let hit = sortedFolders.first(where: { $0.lowercased().hasSuffix(suffixNeedle) }) {
            return .folder(hit)
        }

        return .notFound
    }

    /// 当用户输入了一个不存在但形态有效的路径时，建议新建并打开的完整路径。
    public static func suggestedNewDocumentPath(
        from raw: String,
        currentDocument: String?,
        defaultWorkspace: String?,
        workspaceNames: [String],
        documents: Set<String>,
        folders: Set<String>
    ) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("/") || cleaned.hasPrefix("./") {
            cleaned = cleaned.hasPrefix("./") ? String(cleaned.dropFirst(2)) : String(cleaned.dropFirst())
        }
        guard !cleaned.isEmpty, cleaned.contains("/") || cleaned.hasSuffix(".md") else { return nil }
        guard resolve(
            cleaned,
            currentDocument: currentDocument,
            lastOpenedFolder: nil,
            workspaceNames: workspaceNames,
            documents: documents,
            folders: folders
        ) == .notFound else { return nil }

        let finalName = (cleaned.hasSuffix(".md") || cleaned.hasSuffix(".markdown")) ? cleaned : cleaned + ".md"
        let firstSeg = WorkspacePath.workspace(of: finalName)
        if workspaceNames.contains(firstSeg) {
            return finalName
        }
        guard let base = currentDocument.map(WorkspacePath.workspace(of:)) ?? defaultWorkspace, !base.isEmpty else {
            return nil
        }
        return "\(base)/\(finalName)"
    }

    /// 子序列模糊打分（分值越小越靠前；不匹配返回 nil）。
    public static func fuzzyScore(query: String, candidate: String) -> Int? {
        let needle = query.lowercased().filter { !$0.isWhitespace }
        guard !needle.isEmpty else { return nil }
        let target = candidate.lowercased()
        var score = 0
        var searchStart = target.startIndex
        var prevMatch: String.Index?
        for ch in needle {
            guard let found = target[searchStart...].firstIndex(of: ch) else { return nil }
            let gap = target.distance(from: searchStart, to: found)
            score += gap * 3
            if let prev = prevMatch, target.index(after: prev) == found {
                score -= 2
            }
            prevMatch = found
            searchStart = target.index(after: found)
        }
        score += target.count / 12
        return score
    }
}

/// 逐标签页访问历史栈（供「返回上一个文件」模式及边缘跟手侧滑「来时路」共用）。
public struct TabHistory<Page: Equatable & Sendable>: Equatable, Sendable {
    public private(set) var entries: [Page]
    public private(set) var currentIndex: Int
    public let capacity: Int

    public init(initial: Page, capacity: Int = 40) {
        self.entries = [initial]
        self.currentIndex = 0
        self.capacity = max(2, capacity)
    }

    public init(entries: [Page], currentIndex: Int, fallback: Page, capacity: Int = 40) {
        self.capacity = max(2, capacity)
        if entries.isEmpty {
            self.entries = [fallback]
            self.currentIndex = 0
        } else {
            self.entries = entries
            self.currentIndex = min(max(0, currentIndex), entries.count - 1)
        }
    }

    public var current: Page { entries[currentIndex] }
    public var canGoBack: Bool { currentIndex > 0 }
    public var canGoForward: Bool { currentIndex + 1 < entries.count }

    public var previousPage: Page? {
        canGoBack ? entries[currentIndex - 1] : nil
    }

    public var nextPage: Page? {
        canGoForward ? entries[currentIndex + 1] : nil
    }

    public var backEntries: [(index: Int, page: Page)] {
        guard currentIndex > 0 else { return [] }
        return (0..<currentIndex).reversed().map { ($0, entries[$0]) }
    }

    public var forwardEntries: [(index: Int, page: Page)] {
        guard currentIndex + 1 < entries.count else { return [] }
        return ((currentIndex + 1)..<entries.count).map { ($0, entries[$0]) }
    }

    public mutating func navigate(to page: Page) {
        guard current != page else { return }
        if currentIndex + 1 < entries.count {
            entries.removeSubrange((currentIndex + 1)..<entries.count)
        }
        entries.append(page)
        currentIndex = entries.count - 1
        if entries.count > capacity {
            let overflow = entries.count - capacity
            entries.removeFirst(overflow)
            currentIndex = max(0, currentIndex - overflow)
        }
    }

    @discardableResult
    public mutating func goBack() -> Bool {
        guard canGoBack else { return false }
        currentIndex -= 1
        return true
    }

    @discardableResult
    public mutating func goForward() -> Bool {
        guard canGoForward else { return false }
        currentIndex += 1
        return true
    }

    @discardableResult
    public mutating func jump(to index: Int) -> Bool {
        guard entries.indices.contains(index) else { return false }
        currentIndex = index
        return true
    }

    /// 当处于孤立页需要退回起始页时，在栈底插入起始页并回退。
    public mutating func prependAndJumpToRoot(_ root: Page) {
        entries.insert(root, at: 0)
        currentIndex = 0
    }
}
