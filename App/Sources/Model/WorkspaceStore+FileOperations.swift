// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文件列表里的新建、重新命名、删除（从 WorkspaceStore.swift 拆出，修复重构计划 3D）。全部走 NSFileCoordinator，
// 底层封装在 WorkspaceStore+Coordinator.swift；导入、移动、拷贝在 WorkspaceStore+MoveCopy.swift。
// 这里的操作改的是磁盘，做完重新扫描。要跟着改的存储状态（根文件夹的 ID 和附件设置）
// 调核心文件里的方法：`managedRootFolderDidRename`、`managedRootFolderWasDeleted`。

import Foundation
import MarkdownCore

/// 刚建好的一项。等扫描的时候它所在的文件夹可能在外面改了名，原来的地址上没有了，按文件标识还认得出。
private struct CreatedItem {
    private let url: URL
    private let id: NSObject?

    init(at url: URL) {
        self.url = url
        id = WorkspaceStore.freshFileResourceIdentifier(for: url)
    }

    func isSame(as candidate: URL) -> Bool {
        if WorkspaceStore.sameFile(candidate, url) { return true }
        return id.map { $0.isEqual(WorkspaceStore.freshFileResourceIdentifier(for: candidate)) } == true
    }
}

extension WorkspaceStore {
    // MARK: - 新建

    /// 新建、导入到 `folder`，是放进磁盘上的哪个文件夹。现在放不进去的为 nil。
    func creationFolderURL(_ folder: WorkspacePath) -> URL? {
        guard !folder.isInICloud || !isICloudFrozen else { return nil }
        switch folder {
        case WorkspacePath(.local): return documentsDirectoryURL
        case WorkspacePath(.iCloud): return iCloudDocumentsDirectoryURL
        case _ where isFolder(folder): return workspaceNeedsReauth(forPath: folder) ? nil : urlByLogicalPath[folder]
        // 「＋」的默认位置照磁盘定（`toolbarDestination(for:)`），索引里可能还没有它
        case Self.defaultWorkspacePath: return hasDefaultWorkspace ? builtInRootURL : nil
        case Self.iCloudDefaultWorkspacePath: return hasICloudDefaultWorkspace ? iCloudBuiltInRootURL : nil
        default: return nil
        }
    }

    nonisolated static let reservedRootFolderNames = FileTreeCreateRules.reservedRootNames

    private func validateRootFolderName(_ name: String) throws {
        guard FileTreeCreateRules.isValidAppRootFolderName(name, reservedNames: Self.reservedRootFolderNames) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
    }

    /// 命名框里的建议名，照索引里现有的名字取，不碰磁盘。真正建的时候协调着再判重。
    func suggestedNewDocumentName(in folder: WorkspacePath) -> String {
        suggestedName(base: "未命名", ext: ".md", in: folder)
    }

    func suggestedNewFolderName(in folder: WorkspacePath) -> String {
        suggestedName(base: "未命名文件夹", ext: "", in: folder)
    }

    private func suggestedName(base: String, ext: String, in folder: WorkspacePath) -> String {
        let taken = folder.names.isEmpty
            ? Self.reservedRootFolderNames + workspaces(in: folder.scope).map(\.displayName) + rootLooseFiles(in: folder.scope).map(\.name)
            : children(of: folder).map(\.name)
        return Self.uniqueName(base: base, ext: ext) { FileNameCollisionRules.containsCaseInsensitively($0, in: taken) }
    }

    /// 用户起的名字。没起的，看磁盘取一个不重的。
    private func newItemName(
        _ raw: String?, in folder: URL, base: String, ext: String = "", excluding: Set<String> = []
    ) async throws -> String {
        let name = FileNameCollisionRules.normalizedNFC(raw ?? "")
        if name.isEmpty { return await Self.findUniqueFileName(in: folder, base: base, ext: ext, excluding: excluding) }
        guard FileTreeCreateRules.isValidItemName(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        return name
    }

    /// `cloudPermit`：建在 iCloud 里的，点按时签的许可（`iCloudImportPermit(touching:)`）。下面几个都一样。
    func createDocument(
        in folder: WorkspacePath, named customName: String?, cloudPermit: ICloudImportPermit?
    ) async throws -> WorkspacePath {
        try Self.checkPermit(cloudPermit, touching: [folder])
        let touched: Set<IndexPart> = [indexPart(of: folder)]
        guard let folderURL = creationFolderURL(folder) else { throw CocoaError(.fileNoSuchFile) }
        let name = try await newItemName(customName, in: folderURL, base: "未命名", ext: ".md")
        let targetName = DocumentFileNaming.normalizedNewFileName(name)
        if folder.names.isEmpty { try validateRootFolderName(targetName) }
        let targetURL = folderURL.appending(path: targetName)
        try await createEmptyDocument(at: targetURL, cloudPermit: cloudPermit)
        let created = CreatedItem(at: targetURL)
        let path = folder.appending(targetName)
        try await rescanBeforeOpening(in: touched, cloudPermit: cloudPermit)
        guard url(for: path).map(created.isSame) == true else { throw CocoaError(.fileNoSuchFile) }
        return path
    }

    /// 新文稿里先放一行标题，和文件名一样。
    private func createEmptyDocument(at url: URL, cloudPermit: ICloudImportPermit?) async throws {
        let title = url.deletingPathExtension().lastPathComponent
        try await Self.coordinatedCreateFile(TextNormalizer.encode("# \(title)\n\n"), to: url) { cloudPermit?.isCurrent != false }
    }

    /// 建好以后重新扫描，扫完就要打开。扫的时候换了号，同一个路径已经是新账号里的另一篇，不能打开。
    private func rescanBeforeOpening(in parts: Set<IndexPart>, cloudPermit: ICloudImportPermit?) async throws {
        try await Self.whilePermitted(cloudPermit) { await rescan(touching: parts) }
    }

    func createDocumentAtFullLogicalPath(_ fullPath: WorkspacePath, cloudPermit: ICloudImportPermit?) async throws -> WorkspacePath {
        try Self.checkPermit(cloudPermit, touching: [fullPath])
        let touched: Set<IndexPart> = [indexPart(of: fullPath)]
        let path = try await placeDocument(at: fullPath, cloudPermit: cloudPermit)
        try await rescanBeforeOpening(in: touched, cloudPermit: cloudPermit)
        return path
    }

    /// 已经有的交回磁盘上真实的写法，没有的连同中间的文件夹一起建出来。
    private func placeDocument(at fullPath: WorkspacePath, cloudPermit: ICloudImportPermit?) async throws -> WorkspacePath {
        // 外部文件夹外面没有地方放
        guard fullPath.parent != nil || !fullPath.isExternal else { throw CocoaError(.fileNoSuchFile) }
        let fileName = FileNameCollisionRules.normalizedNFC(fullPath.name)
        var folder: URL, path: WorkspacePath
        if fullPath.parent == nil {
            // 直接放在本地或 iCloud 根目录的散文件（如 `Local://草稿.md`、`iCloud://草稿.md`）
            try validateRootFolderName(fileName)
            guard let root = fullPath.isInICloud ? cloudPermit?.root : documentsDirectoryURL else { throw CocoaError(.fileNoSuchFile) }
            (folder, path) = (root, fullPath.container)
        } else {
            guard let root = urlByLogicalPath[fullPath.root] else { throw CocoaError(.fileNoSuchFile) }
            let parts = fullPath.names.dropFirst().map(FileNameCollisionRules.normalizedNFC)
            guard parts.allSatisfy(FileTreeCreateRules.isValidItemName) else { throw CocoaError(.fileWriteInvalidFileName) }
            (folder, path) = (root, fullPath.root)
            for segment in parts.dropLast() {
                if let entry = await Self.findEntry(in: folder, matching: segment) {
                    guard entry.isFolder else { throw CocoaError(.fileWriteFileExists) }
                    folder = folder.appending(path: entry.name)
                    path = path.appending(entry.name)
                } else {
                    folder = folder.appending(path: segment, directoryHint: .isDirectory)
                    path = path.appending(segment)
                    try await Self.coordinatedCreateDirectory(at: folder) { cloudPermit?.isCurrent != false }
                }
            }
        }
        if let entry = await Self.findEntry(in: folder, matching: fileName) {
            guard !entry.isFolder else { throw CocoaError(.fileWriteFileExists) }
            return path.appending(entry.name)
        }
        try await createEmptyDocument(at: folder.appending(path: fileName), cloudPermit: cloudPermit)
        return path.appending(fileName)
    }

    func createFolder(
        in folder: WorkspacePath, named customName: String?, cloudPermit: ICloudImportPermit?
    ) async throws -> WorkspacePath {
        try Self.checkPermit(cloudPermit, touching: [folder])
        let touched: Set<IndexPart> = [indexPart(of: folder)]
        guard let folderURL = creationFolderURL(folder) else { throw CocoaError(.fileNoSuchFile) }
        let targetName = try await newItemName(
            customName, in: folderURL, base: "未命名文件夹", excluding: folder.names.isEmpty ? Self.reservedRootFolderNames : []
        )
        if folder.names.isEmpty { try validateRootFolderName(targetName) }
        let targetURL = folderURL.appending(path: targetName, directoryHint: .isDirectory)
        try await Self.coordinatedCreateDirectory(at: targetURL) { cloudPermit?.isCurrent != false }
        let created = CreatedItem(at: targetURL)
        let path = folder.appending(targetName)
        try await rescanBeforeOpening(in: touched, cloudPermit: cloudPermit)
        guard isFolder(path), url(for: path).map(created.isSame) == true else { throw CocoaError(.fileNoSuchFile) }
        return path
    }

    // MARK: - 重新命名

    func rename(path: WorkspacePath, to newNameRaw: String, cloudPermit: ICloudImportPermit?) async throws -> WorkspacePath {
        try Self.checkPermit(cloudPermit, touching: [path])
        let touched: Set<IndexPart> = [indexPart(of: path)]
        let newName = FileNameCollisionRules.normalizedNFC(newNameRaw)
        guard FileTreeCreateRules.isValidItemName(newName) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let newPath = path.container.appending(newName)
        if let ws = workspace(at: path), ws.isManagedRootFolder, let srcURL = ws.rootURL {
            if srcURL.lastPathComponent == newName { return path }
            try validateRootFolderName(newName)
            let parentDir = srcURL.deletingLastPathComponent()
            guard await !Self.hasConflictingEntry(in: parentDir, matching: newName, excludingExact: srcURL.lastPathComponent) else {
                throw CocoaError(.fileWriteFileExists)
            }
            let dstURL = parentDir.appending(path: newName)
            return try await withSuppressedDiff(prefixes: [path, newPath]) {
                do {
                    try await Self.coordinatedRenameItem(from: srcURL, to: dstURL) { cloudPermit?.isCurrent != false }
                } catch {
                    await rescan(touching: touched)
                    throw error
                }
                managedRootFolderDidRename(from: path, to: newPath)
                await rescan(touching: touched)
                return newPath
            }
        }
        guard !isRootWorkspace(path) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        if path.parent == nil {
            guard FileTreeCreateRules.isValidAppRootFolderName(newName, reservedNames: Self.reservedRootFolderNames) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
        }
        let srcURL = try await Self.whilePermitted(cloudPermit) {
            if isCloudOnlyFile(path) { return try await ensureDownloaded(path: path) }
            guard let url = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
            return url
        }
        if srcURL.lastPathComponent == newName { return path }
        let parentDir = srcURL.deletingLastPathComponent()
        guard await !Self.hasConflictingEntry(in: parentDir, matching: newName, excludingExact: srcURL.lastPathComponent) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let dstURL = parentDir.appending(path: newName)
        return try await withSuppressedDiff(prefixes: [path, newPath]) {
            do {
                try await Self.coordinatedRenameItem(from: srcURL, to: dstURL) { cloudPermit?.isCurrent != false }
            } catch {
                await rescan(touching: touched)
                throw error
            }
            await rescan(touching: touched)
            return newPath
        }
    }

    // MARK: - 删除

    func deleteTarget(for path: WorkspacePath, document: MarkdownDocument? = nil) -> DeleteTarget? {
        guard let url = diskURL(for: path), let identity = ImportDiskIdentity(at: url) else { return nil }
        let cloud = path.isInICloud
        let permit = cloud ? try? iCloudImportPermit() : nil
        guard !cloud || (permit != nil && stage(of: .iCloud) != .waiting) else { return nil }
        return DeleteTarget(url: url, identity: identity, cloud: permit, savedByOriginal: document?.savedReplacement)
    }

    func moveToTrash(_ url: URL, target: DeleteTarget) async throws {
        // iOS 的 trashItem 会在另一条队列上协调移动。外层再占用 .forDeleting 会互相等待。
        try await FileCoordination.offPoolUnlessCancelled { [trashItem] in
            guard target.matches(url) else { throw FileOperationBlocked.changed(url.lastPathComponent) }
            try trashItem(url)
        }
    }

    /// `targets`：提问那一刻各是哪一个。没认下来的不删，不在这里现认：现认的可能已经换过了。
    func trashOrDelete(
        paths: [WorkspacePath], permanently: Bool, confirmed targets: [WorkspacePath: DeleteTarget]
    ) async throws -> DeleteResult {
        let touched: Set<IndexPart> = Set(paths.map(indexPart(of:)))
        var result = DeleteResult(deletedPaths: [], needsPermanentConfirmation: [])
        return try await withSuppressedDiff(prefixes: paths) {
            for path in paths {
                FileOperation.current?.beginItem()
                let isManagedRoot = workspace(at: path)?.isManagedRootFolder == true
                guard !isRootWorkspace(path) || isManagedRoot else { continue }
                do {
                    guard let url = diskURL(for: path), let target = targets[path], target.matches(url)
                    else { throw FileOperationBlocked.changed(path.name) }
                    if permanently {
                        try await Self.deletePermanently(url, target: target)
                    } else {
                        do {
                            try await moveToTrash(url, target: target)
                        } catch let error as CancellationError {
                            throw error
                        } catch {
                            guard target.matches(url) else { throw FileOperationBlocked.changed(path.name) }
                            result.needsPermanentConfirmation.append(path)
                            continue
                        }
                    }
                } catch {
                    let isCloudGone = targets[path]?.cloud?.isCurrent == false
                    if !result.deletedPaths.isEmpty { await rescan(touching: touched) }
                    throw PartialFileOperationError(completed: result, underlying: isCloudGone ? FileImportIssue.iCloudUnavailable : error)
                }
                if isManagedRoot { managedRootFolderWasDeleted(path) }
                result.deletedPaths.append(path)
            }
            if !result.deletedPaths.isEmpty {
                await rescan(touching: touched)
            }
            return result
        }
    }
}
