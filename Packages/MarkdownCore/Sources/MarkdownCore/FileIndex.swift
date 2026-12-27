// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 扫描出来的文件索引：有哪些文件夹和文件、各在哪儿、每个文件夹里依次是什么。键都是逻辑路径（`斟酌笔记/稿.md`、`External:资料/稿.md`）。
/// 每一份各扫各的（`ScanScheduler`），列表和索引换上的时候再合成一份。
public struct FileIndex: Equatable, Sendable {
    public var folders: Set<String> = []
    public var files: Set<String> = []
    public var childPaths: [String: [String]] = [:]
    public var urls: [String: URL] = [:]

    public init() {}

    public mutating func merge(_ other: FileIndex) {
        folders.formUnion(other.folders)
        files.formUnion(other.files)
        childPaths.merge(other.childPaths) { _, new in new }
        urls.merge(other.urls) { _, new in new }
    }

    /// 根文件夹在列表里换了名字（前面的同名文件夹移除了，后面的顶上来）：里面的路径跟着改，不用重新扫描。
    public func renamed(from old: String, to new: String) -> FileIndex {
        guard !old.utf8.elementsEqual(new.utf8) else { return self }
        func next(_ path: String) -> String { WorkspacePathMigration.rewritten(path, from: old, to: new) ?? path }
        var result = FileIndex()
        result.folders = Set(folders.map(next))
        result.files = Set(files.map(next))
        result.childPaths = Dictionary(childPaths.map { (next($0.key), $0.value.map(next)) }) { first, _ in first }
        result.urls = Dictionary(urls.map { (next($0.key), $0.value) }) { first, _ in first }
        return result
    }
}
