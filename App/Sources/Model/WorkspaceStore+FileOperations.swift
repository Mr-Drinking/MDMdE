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

    func creationFolderURL(_ destination: CreateItemDestination) -> URL? {
        switch destination {
        case .appDocumentsRoot:
            return documentsDirectoryURL
        case .iCloudDocumentsRoot:
            return isICloudFrozen ? nil : iCloudDocumentsDirectoryURL
        case .builtIn:
            return hasDefaultWorkspace ? builtInRootURL : nil
        case .iCloudBuiltIn:
            return (!isICloudFrozen && hasICloudDefaultWorkspace) ? iCloudBuiltInRootURL : nil
        case .folder(let folder):
            guard isFolder(folder), !workspaceNeedsReauth(forPath: folder)
            else { return nil }
            return urlByLogicalPath[folder]
        }
    }

    nonisolated static let reservedRootFolderNames = FileTreeCreateRules.reservedRootNames

    private func validateRootFolderName(_ name: String, isICloudContainer: Bool = false, excludingWorkspaceID: UUID? = nil) throws {
        guard FileTreeCreateRules.isValidAppRootFolderName(
            name,
            reservedNames: Self.reservedRootFolderNames
        ) else { throw CocoaError(.fileWriteInvalidFileName) }
        if isICloudContainer {
            let iCloudNames = workspaces
                .filter { $0.id != excludingWorkspaceID && $0.isICloudDocumentsFolder }
                .map(\.displayName)
            if FileNameCollisionRules.containsCaseInsensitively(name, in: iCloudNames) {
                throw CocoaError(.fileWriteFileExists)
            }
        } else {
            // 本地工作区独立命名空间（外部工作区已用 Device: 隔离），仅检查本地根工作区与本地根散文件重名
            let localNames = workspaces
                .filter { $0.id != excludingWorkspaceID && $0.section == .workspace }
                .map(\.name)
                + rootLooseFiles(in: .workspace)
            if FileNameCollisionRules.containsCaseInsensitively(name, in: localNames) {
                throw CocoaError(.fileWriteFileExists)
            }
        }
    }

    /// 命名框里的建议名，照索引里现有的名字取，不碰磁盘。真正建的时候协调着再判重。
    func suggestedNewDocumentName(at destination: CreateItemDestination) -> String {
        suggestedName(base: "未命名", ext: ".md", at: destination)
    }

    func suggestedNewFolderName(at destination: CreateItemDestination) -> String {
        suggestedName(base: "未命名文件夹", ext: "", at: destination)
    }

    private func suggestedName(base: String, ext: String, at destination: CreateItemDestination) -> String {
        func names(in folder: String) -> [String] { children(of: folder).map(WorkspacePath.name(of:)) }
        let taken: [String] = switch destination {
        case .appDocumentsRoot:
            Self.reservedRootFolderNames + workspaces(in: .workspace).map(diskName) + rootLooseFiles(in: .workspace)
        case .iCloudDocumentsRoot:
            Self.reservedRootFolderNames + workspaces(in: .iCloud).map(diskName) + rootLooseFiles(in: .iCloud).map(WorkspacePath.name(of:))
        case .builtIn: names(in: Self.defaultWorkspaceName)
        case .iCloudBuiltIn: names(in: Self.iCloudDefaultWorkspacePath)
        case .folder(let folder): names(in: folder)
        }
        return Self.uniqueName(base: base, ext: ext) { FileNameCollisionRules.containsCaseInsensitively($0, in: taken) }
    }

    private func diskName(_ workspace: WorkspaceRecord) -> String { workspace.rootURL?.lastPathComponent ?? workspace.displayName }

    /// 用户起的名字。没起的，看磁盘取一个不重的。
    private func newItemName(
        _ raw: String?, in folder: URL, base: String, ext: String = "", excluding: Set<String> = []
    ) async throws -> String {
        let name = FileNameCollisionRules.normalizedNFC(raw ?? "")
        if name.isEmpty { return await Self.findUniqueFileName(in: folder, base: base, ext: ext, excluding: excluding) }
        guard FileTreeCreateRules.isValidItemName(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        return name
    }

    /// 新建的目标按用户点的那一刻认（`asked`）：命名框开着的时候，那个外部文件夹可能换了名字，旧名字归了别的文件夹。
    private func currentDestination(_ destination: CreateItemDestination, since names: FolderNames) throws -> CreateItemDestination {
        guard case .folder(let folder) = destination else { return destination }
        guard let folder = listedPath(folder, since: names) else { throw CocoaError(.fileNoSuchFile) }
        return .folder(folder)
    }

    func createDocument(
        at requested: CreateItemDestination,
        named customName: String? = nil,
        cloudPermit: ICloudImportPermit? = nil,
        asked: FolderNames? = nil
    ) async throws -> String {
        let names = folderNames()
        let destination = try currentDestination(requested, since: asked ?? names)
        let touched: Set<IndexPart> = [indexPart(of: destination)]
        let permit: ICloudImportPermit?
        if isICloudDestination(destination) {
            let resolved = try cloudPermit ?? iCloudImportPermit()
            guard resolved.isCurrent, canUseICloudImportGeneration(resolved.generation) else {
                throw FileImportIssue.iCloudUnavailable
            }
            permit = resolved
        } else {
            permit = nil
        }
        guard let folderURL = creationFolderURL(destination) else { throw CocoaError(.fileNoSuchFile) }
        let name = try await newItemName(customName, in: folderURL, base: "未命名", ext: ".md")
        let targetName = DocumentFileNaming.normalizedNewFileName(name)
        if destination == .appDocumentsRoot || destination == .iCloudDocumentsRoot {
            guard FileTreeCreateRules.isValidAppRootFolderName(targetName, reservedNames: Self.reservedRootFolderNames) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
        }
        let targetURL = folderURL.appending(path: targetName)
        let title = (targetName as NSString).deletingPathExtension
        try await Self.coordinatedCreateFile(TextNormalizer.encode("# \(title)\n\n"), to: targetURL) {
            permit?.isCurrent != false
        }
        let created = CreatedItem(at: targetURL)
        guard permit?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
        await rescan(touching: touched)
        let path: String
        switch destination {
        case .appDocumentsRoot:
            path = targetName
        case .iCloudDocumentsRoot:
            path = WorkspacePath.iCloudLogicalRoot(forFolderName: targetName)
        case .builtIn:
            path = "\(Self.defaultWorkspaceName)/\(targetName)"
        case .iCloudBuiltIn:
            path = "\(Self.iCloudDefaultWorkspacePath)/\(targetName)"
        case .folder(let folder):
            path = currentPath("\(folder)/\(targetName)", since: names)
        }
        guard permit?.isCurrent != false, url(for: path).map(created.isSame) == true else { throw CocoaError(.fileNoSuchFile) }
        return path
    }

    func createDocument(in folder: String, named customName: String? = nil) async throws -> String {
        try await createDocument(at: .folder(folder), named: customName)
    }

    func createDocumentAtFullLogicalPath(_ fullPath: String, cloudPermit: ICloudImportPermit? = nil) async throws -> String {
        let names = folderNames()
        let touched: Set<IndexPart> = [indexPart(of: fullPath)]
        let normalizedFull = WorkspacePath.migratingLegacyLooseRootPath(fullPath)
        guard !normalizedFull.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
        let isICloud = WorkspacePath.isICloudContainerPath(normalizedFull)
        if isICloud && isICloudFrozen { throw ICloudDriveDisabledError.file }
        let permit = isICloud ? try (cloudPermit ?? iCloudImportPermit()) : nil
        if let permit, !permit.isCurrent || !canUseICloudImportGeneration(permit.generation) {
            throw FileImportIssue.iCloudUnavailable
        }

        // 支持直接建在本地或 iCloud 根目录的单段平铺散文件（如 `草稿.md`、`iCloud:草稿.md`）
        if !normalizedFull.contains("/") {
            let rawFileName = WorkspacePath.stripScopePrefix(normalizedFull)
            let fileName = FileNameCollisionRules.normalizedNFC(rawFileName)
            guard FileTreeCreateRules.isValidAppRootFolderName(fileName, reservedNames: Self.reservedRootFolderNames) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            guard let rootDir = isICloud ? permit?.root : documentsDirectoryURL else {
                throw CocoaError(.fileNoSuchFile)
            }
            if let entry = await Self.findEntry(in: rootDir, matching: fileName) {
                guard !entry.isFolder else { throw CocoaError(.fileWriteFileExists) }
                await rescan(touching: touched)
                guard permit?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
                return isICloud ? WorkspacePath.iCloudLogicalRoot(forFolderName: entry.name) : entry.name
            }
            let fileURL = rootDir.appending(path: fileName)
            let title = fileURL.deletingPathExtension().lastPathComponent
            try await Self.coordinatedCreateFile(TextNormalizer.encode("# \(title)\n\n"), to: fileURL) {
                permit?.isCurrent != false
            }
            guard permit?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
            await rescan(touching: touched)
            guard permit?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
            return isICloud ? WorkspacePath.iCloudLogicalRoot(forFolderName: fileName) : fileName
        }

        let wsName = WorkspacePath.workspace(of: normalizedFull)
        guard let wsRoot = urlByLogicalPath[wsName] else {
            throw CocoaError(.fileNoSuchFile)
        }
        let rel = WorkspacePath.relative(normalizedFull)
        let parts = rel.components(separatedBy: "/").map(FileNameCollisionRules.normalizedNFC)
        guard !parts.isEmpty,
              parts.allSatisfy(FileTreeCreateRules.isValidItemName)
        else { throw CocoaError(.fileWriteInvalidFileName) }

        var currentDir = wsRoot
        var resolvedParts = [wsName]
        for segment in parts.dropLast() {
            guard permit?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
            if let entry = await Self.findEntry(in: currentDir, matching: segment) {
                guard entry.isFolder else { throw CocoaError(.fileWriteFileExists) }
                currentDir = currentDir.appending(path: entry.name)
                resolvedParts.append(entry.name)
            } else {
                let nextDir = currentDir.appending(path: segment, directoryHint: .isDirectory)
                try await Self.coordinatedCreateDirectory(at: nextDir) { permit?.isCurrent != false }
                currentDir = nextDir
                resolvedParts.append(segment)
            }
        }

        guard permit?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
        let fileName = parts.last!
        if let entry = await Self.findEntry(in: currentDir, matching: fileName) {
            guard !entry.isFolder else { throw CocoaError(.fileWriteFileExists) }
            await rescan(touching: touched)
            guard permit?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
            return currentPath((resolvedParts + [entry.name]).joined(separator: "/"), since: names)
        }

        let fileURL = currentDir.appending(path: fileName)
        let title = fileURL.deletingPathExtension().lastPathComponent
        try await Self.coordinatedCreateFile(TextNormalizer.encode("# \(title)\n\n"), to: fileURL) {
            permit?.isCurrent != false
        }
        guard permit?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
        await rescan(touching: touched)
        guard permit?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
        return currentPath((resolvedParts + [fileName]).joined(separator: "/"), since: names)
    }

    func createFolder(
        at requested: CreateItemDestination,
        named customName: String? = nil,
        cloudPermit: ICloudImportPermit? = nil,
        asked: FolderNames? = nil
    ) async throws -> String {
        let names = folderNames()
        let destination = try currentDestination(requested, since: asked ?? names)
        let touched: Set<IndexPart> = [indexPart(of: destination)]
        let permit: ICloudImportPermit?
        if isICloudDestination(destination) {
            let resolved = try cloudPermit ?? iCloudImportPermit()
            guard resolved.isCurrent, canUseICloudImportGeneration(resolved.generation) else {
                throw FileImportIssue.iCloudUnavailable
            }
            permit = resolved
        } else {
            permit = nil
        }
        guard let folderURL = creationFolderURL(destination) else { throw CocoaError(.fileNoSuchFile) }
        let atLocalRoot = Self.sameFile(folderURL, documentsDirectoryURL)
        let atICloudRoot = iCloudDocumentsDirectoryURL.map { Self.sameFile(folderURL, $0) } == true
        let targetName = try await newItemName(
            customName, in: folderURL, base: "未命名文件夹", excluding: atLocalRoot || atICloudRoot ? Self.reservedRootFolderNames : []
        )
        if atLocalRoot {
            try validateRootFolderName(targetName, isICloudContainer: false)
        } else if atICloudRoot {
            try validateRootFolderName(targetName, isICloudContainer: true)
        }
        let targetURL = folderURL.appending(path: targetName, directoryHint: .isDirectory)
        try await Self.coordinatedCreateDirectory(at: targetURL) { permit?.isCurrent != false }
        let created = CreatedItem(at: targetURL)
        guard permit?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
        await rescan(touching: touched)
        let path: String
        if atLocalRoot || atICloudRoot {
            guard let matched = workspaces.first(where: { $0.rootURL.map { Self.sameFile($0, targetURL) } == true })
            else { throw CocoaError(.fileNoSuchFile) }
            path = matched.name
        } else {
            switch destination {
            case .folder(let folder): path = currentPath("\(folder)/\(targetName)", since: names)
            case .builtIn: path = "\(Self.defaultWorkspaceName)/\(targetName)"
            case .iCloudBuiltIn: path = "\(Self.iCloudDefaultWorkspacePath)/\(targetName)"
            case .appDocumentsRoot, .iCloudDocumentsRoot: throw CocoaError(.fileNoSuchFile)
            }
        }
        guard permit?.isCurrent != false,
              isFolder(path), url(for: path).map(created.isSame) == true
        else { throw CocoaError(.fileNoSuchFile) }
        return path
    }

    func createFolder(in folder: String, named customName: String? = nil) async throws -> String {
        try await createFolder(at: .folder(folder), named: customName)
    }

    // MARK: - 重新命名

    func rename(path: String, to newNameRaw: String, cloudPermit: ICloudImportPermit? = nil) async throws -> String {
        let names = folderNames()
        let touched: Set<IndexPart> = [indexPart(of: path)]
        let newName = FileNameCollisionRules.normalizedNFC(newNameRaw)
        guard FileTreeCreateRules.isValidItemName(newName) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let permit: ICloudImportPermit?
        if isInICloudWorkspace(path) {
            let resolved = try cloudPermit ?? iCloudImportPermit()
            guard resolved.isCurrent, canUseICloudImportGeneration(resolved.generation) else {
                throw FileImportIssue.iCloudUnavailable
            }
            permit = resolved
        } else {
            permit = nil
        }
        if let ws = workspace(named: path), ws.isManagedRootFolder, let srcURL = ws.rootURL {
            if srcURL.lastPathComponent == newName { return path }
            try validateRootFolderName(newName, isICloudContainer: ws.isICloudDocumentsFolder, excludingWorkspaceID: ws.id)
            let parentDir = srcURL.deletingLastPathComponent()
            guard await !Self.hasConflictingEntry(in: parentDir, matching: newName, excludingExact: srcURL.lastPathComponent) else {
                throw CocoaError(.fileWriteFileExists)
            }
            let dstURL = parentDir.appending(path: newName)
            let newLogicalName = ws.isICloudDocumentsFolder ? WorkspacePath.iCloudLogicalRoot(forFolderName: newName) : newName
            return try await withSuppressedDiff(prefixes: [path, newLogicalName]) {
                do {
                    try await Self.coordinatedRenameItem(from: srcURL, to: dstURL) { permit?.isCurrent != false }
                } catch {
                    await rescan(touching: touched)
                    throw error
                }
                managedRootFolderDidRename(ws, from: srcURL.lastPathComponent, to: newName)
                await rescan(touching: touched)
                return workspaces.first(where: { $0.rootURL.map { Self.sameFile($0, dstURL) } == true })?.name ?? newName
            }
        }
        guard !isRootWorkspace(path) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        if WorkspacePath.parent(of: path).isEmpty {
            guard FileTreeCreateRules.isValidAppRootFolderName(newName, reservedNames: Self.reservedRootFolderNames) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
        }
        let srcURL: URL
        if isCloudOnlyFile(path) {
            srcURL = try await ensureDownloaded(path: path)
        } else {
            guard let url = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
            srcURL = url
        }
        guard permit?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }

        if srcURL.lastPathComponent == newName { return path }
        let parentDir = srcURL.deletingLastPathComponent()
        guard await !Self.hasConflictingEntry(in: parentDir, matching: newName, excludingExact: srcURL.lastPathComponent) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let dstURL = parentDir.appending(path: newName)
        let newPath: String
        let parent = WorkspacePath.parent(of: path)
        if parent.isEmpty {
            newPath = WorkspacePath.isICloudContainerPath(path)
                ? WorkspacePath.iCloudLogicalRoot(forFolderName: newName)
                : newName
        } else {
            newPath = "\(parent)/\(newName)"
        }
        return try await withSuppressedDiff(prefixes: [path, newPath]) {
            do {
                try await Self.coordinatedRenameItem(from: srcURL, to: dstURL) { permit?.isCurrent != false }
            } catch {
                await rescan(touching: touched)
                throw error
            }
            await rescan(touching: touched)
            return currentPath(newPath, since: names)
        }
    }

    // MARK: - 删除

    func deleteTarget(for path: String, document: MarkdownDocument? = nil) -> DeleteTarget? {
        guard let url = diskURL(for: path), let identity = ImportDiskIdentity(at: url) else { return nil }
        let cloud = WorkspacePath.isICloudContainerPath(path)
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

    func trashOrDelete(
        paths: [String], permanently: Bool = false, confirmed: [String: DeleteTarget]? = nil
    ) async throws -> DeleteResult {
        let names = folderNames()
        let touched: Set<IndexPart> = Set(paths.map(indexPart(of:)))
        var targets = confirmed ?? [:]
        if confirmed == nil {
            for path in paths { targets[path] = deleteTarget(for: path) }
        }
        var result = DeleteResult(deletedPaths: [], needsPermanentConfirmation: [])
        return try await withSuppressedDiff(prefixes: paths) {
            for path in paths {
                FileOperation.current?.beginItem()
                let rootWorkspace = workspace(named: path)
                let isManagedRoot = rootWorkspace?.isManagedRootFolder == true
                guard !isRootWorkspace(path) || isManagedRoot else { continue }
                do {
                    guard let url = diskURL(for: path), let target = targets[path], target.matches(url)
                    else { throw FileOperationBlocked.changed(WorkspacePath.name(of: path)) }
                    if permanently {
                        try await Self.deletePermanently(url, target: target)
                    } else {
                        do {
                            try await moveToTrash(url, target: target)
                        } catch let error as CancellationError {
                            throw error
                        } catch {
                            guard target.matches(url) else { throw FileOperationBlocked.changed(WorkspacePath.name(of: path)) }
                            result.needsPermanentConfirmation.append(path)
                            continue
                        }
                    }
                } catch {
                    if !result.deletedPaths.isEmpty { await rescan(touching: touched) }
                    throw PartialFileOperationError(completed: result.mapPaths { currentPath($0, since: names) }, underlying: error)
                }
                if let rootWorkspace, let target = targets[path] {
                    managedRootFolderWasDeleted(rootWorkspace, folderName: target.url.lastPathComponent)
                }
                result.deletedPaths.append(path)
            }
            if !result.deletedPaths.isEmpty {
                await rescan(touching: touched)
            }
            return result.mapPaths { currentPath($0, since: names) }
        }
    }
}
