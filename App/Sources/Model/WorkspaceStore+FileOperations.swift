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

    /// 目标文件夹里和 `name` 冲突（精确或仅大小写不同）的磁盘真实名字；无冲突返回 nil。
    func conflictingChildName(for name: String, inFolder destFolder: String) -> String? {
        guard let destURL = urlByLogicalPath[destFolder] else { return nil }
        return Self.conflictingEntryName(in: destURL, matching: name)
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

    func suggestedNewDocumentName(at destination: CreateItemDestination) -> String {
        guard let url = creationFolderURL(destination) else { return "未命名.md" }
        return Self.uniqueFileName(in: url, base: "未命名", ext: ".md")
    }

    func suggestedNewFolderName(at destination: CreateItemDestination) -> String {
        guard let url = creationFolderURL(destination) else { return "未命名文件夹" }
        let isLocalRoot = Self.sameFile(url, documentsDirectoryURL)
        let isICloudRoot = iCloudDocumentsDirectoryURL.map { Self.sameFile(url, $0) } == true
        let taken: Set<String>
        if isLocalRoot {
            taken = Self.reservedRootFolderNames.union(workspaces.filter { $0.section == .workspace }.map(\.name))
        } else if isICloudRoot {
            taken = Self.reservedRootFolderNames.union(workspaces.filter(\.isICloudDocumentsFolder).map(\.displayName))
        } else {
            taken = []
        }
        return Self.uniqueFileName(in: url, base: "未命名文件夹", ext: "", excluding: taken)
    }

    private func newItemName(_ raw: String?, fallback: @autoclosure () -> String) throws -> String {
        let name = FileNameCollisionRules.normalizedNFC(raw ?? "")
        if name.isEmpty { return fallback() }
        guard FileTreeCreateRules.isValidItemName(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        return name
    }

    func createDocument(
        at destination: CreateItemDestination,
        named customName: String? = nil,
        cloudPermit: ICloudImportPermit? = nil
    ) async throws -> String {
        let names = folderNames()
        let touched: Set<IndexPart> = [indexPart(of: destination)]
        let permit: ICloudImportPermit?
        if isICloudDestination(destination) {
            let resolved = try cloudPermit ?? iCloudImportPermit()
            guard resolved.isCurrent, canUseICloudImportGeneration(resolved.generation) else {
                throw FileImportIssue.destinationChanged
            }
            permit = resolved
        } else {
            permit = nil
        }
        guard let folderURL = creationFolderURL(destination) else { throw CocoaError(.fileNoSuchFile) }
        let name = try newItemName(customName, fallback: suggestedNewDocumentName(at: destination))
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
        guard permit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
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
            throw FileImportIssue.destinationChanged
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
            if let existing = Self.conflictingEntryName(in: rootDir, matching: fileName) {
                let existingURL = rootDir.appending(path: existing)
                let values = try? existingURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                guard values?.isDirectory != true || values?.isPackage == true else {
                    throw CocoaError(.fileWriteFileExists)
                }
                await rescan(touching: touched)
                guard permit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
                return isICloud ? WorkspacePath.iCloudLogicalRoot(forFolderName: existing) : existing
            }
            let fileURL = rootDir.appending(path: fileName)
            let title = fileURL.deletingPathExtension().lastPathComponent
            try await Self.coordinatedCreateFile(TextNormalizer.encode("# \(title)\n\n"), to: fileURL) {
                permit?.isCurrent != false
            }
            guard permit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
            await rescan(touching: touched)
            guard permit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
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
            guard permit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
            if let existing = Self.conflictingEntryName(in: currentDir, matching: segment) {
                let existingURL = currentDir.appending(path: existing)
                let values = try? existingURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                guard values?.isDirectory == true, values?.isPackage != true else {
                    throw CocoaError(.fileWriteFileExists)
                }
                currentDir = existingURL
                resolvedParts.append(existing)
            } else {
                let nextDir = currentDir.appending(path: segment, directoryHint: .isDirectory)
                try await Self.coordinatedCreateDirectory(at: nextDir) { permit?.isCurrent != false }
                currentDir = nextDir
                resolvedParts.append(segment)
            }
        }

        guard permit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
        let fileName = parts.last!
        if let existing = Self.conflictingEntryName(in: currentDir, matching: fileName) {
            let existingURL = currentDir.appending(path: existing)
            let values = try? existingURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            guard values?.isDirectory != true || values?.isPackage == true else {
                throw CocoaError(.fileWriteFileExists)
            }
            await rescan(touching: touched)
            guard permit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
            return currentPath((resolvedParts + [existing]).joined(separator: "/"), since: names)
        }

        let fileURL = currentDir.appending(path: fileName)
        let title = fileURL.deletingPathExtension().lastPathComponent
        try await Self.coordinatedCreateFile(TextNormalizer.encode("# \(title)\n\n"), to: fileURL) {
            permit?.isCurrent != false
        }
        guard permit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
        await rescan(touching: touched)
        guard permit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
        return currentPath((resolvedParts + [fileName]).joined(separator: "/"), since: names)
    }

    func createFolder(
        at destination: CreateItemDestination,
        named customName: String? = nil,
        cloudPermit: ICloudImportPermit? = nil
    ) async throws -> String {
        let names = folderNames()
        let touched: Set<IndexPart> = [indexPart(of: destination)]
        let permit: ICloudImportPermit?
        if isICloudDestination(destination) {
            let resolved = try cloudPermit ?? iCloudImportPermit()
            guard resolved.isCurrent, canUseICloudImportGeneration(resolved.generation) else {
                throw FileImportIssue.destinationChanged
            }
            permit = resolved
        } else {
            permit = nil
        }
        guard let folderURL = creationFolderURL(destination) else { throw CocoaError(.fileNoSuchFile) }
        let targetName = try newItemName(customName, fallback: suggestedNewFolderName(at: destination))
        let atLocalRoot = Self.sameFile(folderURL, documentsDirectoryURL)
        let atICloudRoot = iCloudDocumentsDirectoryURL.map { Self.sameFile(folderURL, $0) } == true
        if atLocalRoot {
            try validateRootFolderName(targetName, isICloudContainer: false)
        } else if atICloudRoot {
            try validateRootFolderName(targetName, isICloudContainer: true)
        }
        let targetURL = folderURL.appending(path: targetName, directoryHint: .isDirectory)
        try await Self.coordinatedCreateDirectory(at: targetURL) { permit?.isCurrent != false }
        let created = CreatedItem(at: targetURL)
        guard permit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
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
                throw FileImportIssue.destinationChanged
            }
            permit = resolved
        } else {
            permit = nil
        }
        if let ws = workspace(named: path), ws.isManagedRootFolder, let srcURL = ws.rootURL {
            if srcURL.lastPathComponent == newName { return path }
            try validateRootFolderName(newName, isICloudContainer: ws.isICloudDocumentsFolder, excludingWorkspaceID: ws.id)
            let parentDir = srcURL.deletingLastPathComponent()
            guard Self.conflictingEntryName(in: parentDir, matching: newName, excludingExact: srcURL.lastPathComponent) == nil else {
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
        guard permit?.isCurrent != false else { throw FileImportIssue.destinationChanged }

        if srcURL.lastPathComponent == newName { return path }
        let parentDir = srcURL.deletingLastPathComponent()
        guard Self.conflictingEntryName(in: parentDir, matching: newName, excludingExact: srcURL.lastPathComponent) == nil else {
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
        guard !cloud || (permit != nil && !isAwaitingICloudIndex) else { return nil }
        return DeleteTarget(url: url, identity: identity, cloud: permit, savedByOriginal: document?.savedReplacement)
    }

    func moveToTrash(_ url: URL, target: DeleteTarget) async throws {
        // iOS 的 trashItem 会在另一条队列上协调移动。外层再占用 .forDeleting 会互相等待。
        try await FileCoordination.offPool { [trashItem] in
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
