// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 扫描出来的文件索引：有哪些文件夹和文件、各在哪儿、每个文件夹里依次是什么。
/// 每一份各扫各的（`ScanScheduler`），列表和索引换上的时候再合成一份。
public struct FileIndex: Equatable, Sendable {
    public var folders: Set<WorkspacePath> = []
    public var files: Set<WorkspacePath> = []
    public var childPaths: [WorkspacePath: [WorkspacePath]] = [:]
    public var urls: [WorkspacePath: URL] = [:]

    public init() {}

    public mutating func merge(_ other: FileIndex) {
        folders.formUnion(other.folders)
        files.formUnion(other.files)
        childPaths.merge(other.childPaths) { _, new in new }
        urls.merge(other.urls) { _, new in new }
    }
}
