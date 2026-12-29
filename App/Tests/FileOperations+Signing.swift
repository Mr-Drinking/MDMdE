// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import MarkdownCore
@testable import MDMdE

// 用例不经界面、直接调文件操作时，许可在调用的这一刻签，删除认的也是这一刻的那一个，和 App 里点按时一样。
// 签不出来的不带，由操作自己拦下。要测「点按以后才变」的，自己签好再传。

extension WorkspaceStore {
    private func sign(_ paths: [WorkspacePath]) -> ICloudImportPermit? { try? iCloudImportPermit(touching: paths) }

    func createDocument(in folder: WorkspacePath, named name: String? = nil) async throws -> WorkspacePath {
        try await createDocument(in: folder, named: name, cloudPermit: sign([folder]))
    }

    func createDocumentAtFullLogicalPath(_ path: WorkspacePath) async throws -> WorkspacePath {
        try await createDocumentAtFullLogicalPath(path, cloudPermit: sign([path]))
    }

    func createFolder(in folder: WorkspacePath, named name: String? = nil) async throws -> WorkspacePath {
        try await createFolder(in: folder, named: name, cloudPermit: sign([folder]))
    }

    func rename(path: WorkspacePath, to name: String) async throws -> WorkspacePath {
        try await rename(path: path, to: name, cloudPermit: sign([path]))
    }

    func duplicate(path: WorkspacePath) async throws -> WorkspacePath {
        try await duplicate(path: path, cloudPermit: sign([path]))
    }

    func move(
        paths: [WorkspacePath], toFolder folder: WorkspacePath, conflictPolicy: MoveConflictPolicy = .ask,
        confirmedTargets: [WorkspacePath: ImportDiskIdentity]? = nil
    ) async throws -> MoveResult {
        try await move(
            paths: paths, toFolder: folder, conflictPolicy: conflictPolicy, confirmedTargets: confirmedTargets, cloudPermit: sign(paths + [folder])
        )
    }

    func move(paths: [WorkspacePath], toRootOf section: WorkspaceScope) async throws -> MoveResult {
        try await move(paths: paths, toRootOf: section, cloudPermit: sign(paths + [WorkspacePath(section)]))
    }

    func copy(
        paths: [WorkspacePath], toFolder folder: WorkspacePath, conflictPolicy: MoveConflictPolicy,
        confirmedTargets: [WorkspacePath: ImportDiskIdentity]? = nil
    ) async throws -> MoveResult {
        try await copy(
            paths: paths, toFolder: folder, conflictPolicy: conflictPolicy, confirmedTargets: confirmedTargets, cloudPermit: sign(paths + [folder])
        )
    }

    func importItems(from urls: [URL], into target: ImportDestinationSnapshot) async throws -> [WorkspacePath] {
        try await importItems(from: importSources(urls), into: target)
    }

    func trashOrDelete(paths: [WorkspacePath], permanently: Bool = false) async throws -> DeleteResult {
        var targets: [WorkspacePath: DeleteTarget] = [:]
        for path in paths { targets[path] = deleteTarget(for: path) }
        return try await trashOrDelete(paths: paths, permanently: permanently, confirmed: targets)
    }
}

extension WindowModel {
    func createDocument(in folder: WorkspacePath, named name: String? = nil) {
        createDocument(in: folder, named: name, cloudPermit: try? store.iCloudImportPermit(touching: [folder]))
    }

    func createFolder(in folder: WorkspacePath, named name: String? = nil) {
        createFolder(in: folder, named: name, cloudPermit: try? store.iCloudImportPermit(touching: [folder]))
    }
}
