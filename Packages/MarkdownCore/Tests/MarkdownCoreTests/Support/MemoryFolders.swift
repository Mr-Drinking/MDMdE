// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
@testable import MarkdownCore

/// 列表里的外部文件夹：哪一行 → 所在目录。哪个变、什么时候变由用例定。
@available(macOS 14, iOS 17, *)
@MainActor
final class MemoryFolders: SessionWorkspace {
    let files: MemoryFileSystem
    var roots: [WorkspacePath: String] = [:]
    /// 盘拔着的目录：索引里是空的，根目录和里面的文件也看不见。
    var unplugged: Set<String> = [] {
        didSet { files.unpluggedFolders = unplugged }
    }

    init(files: MemoryFileSystem) { self.files = files }

    var iCloudFreeze: ICloudFreezeMachine { files.iCloudFreeze }
    var externalNames: ExternalFolderNames { ExternalFolderNames(listing: roots.keys) }

    func candidateFileAddress(for path: WorkspacePath) -> URL? {
        roots[path.root].map { URL(fileURLWithPath: $0 + "/" + path.pathInRoot) }
    }

    func url(for path: WorkspacePath) -> URL? {
        guard roots[path.root].map(unplugged.contains) == false else { return nil }
        return candidateFileAddress(for: path).flatMap { files.fileExists(at: $0) ? $0 : nil }
    }

    func hasPhysicalEntry(at path: WorkspacePath) -> Bool { url(for: path) != nil }

    func existingLogicalPath(forFileURL url: URL, incoming: Bool) -> WorkspacePath? {
        guard files.fileExists(at: url), let (root, folder) = roots.first(where: { url.path.hasPrefix($0.value + "/") }) else { return nil }
        return root.appending(contentsOf: WorkspacePath.components(of: String(url.path.dropFirst(folder.count))).map(String.init))
    }

    /// 它所在的文件夹此刻访问不到：不在列表里、盘拔着，或者里面什么都没有。
    func isInaccessible(_ path: WorkspacePath) -> Bool {
        guard let root = roots[path.root] else { return true }
        return unplugged.contains(root) || files.allURLs(under: URL(fileURLWithPath: root)).isEmpty
    }
}
