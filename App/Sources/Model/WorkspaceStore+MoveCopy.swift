// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文件列表里的导入、移动、拷贝和同名替换（从 WorkspaceStore.swift 拆出，修复重构计划 3D）。全部走 NSFileCoordinator，
// 底层封装在 WorkspaceStore+Coordinator.swift；新建、重新命名、删除在 WorkspaceStore+FileOperations.swift。
// 这里的操作改的是磁盘，做完重新扫描，不直接改存储的状态。

import Foundation
import MarkdownCore

private nonisolated enum ReplacementError: LocalizedError {
    case cannotTrash(String)
    case transferFailed(String, Error)

    var errorDescription: String? {
        switch self {
        case .cannotTrash(let name):
            "无法将“\(name)”移到“最近删除”，已停止替换。可以选择“保留两者”。"
        case .transferFailed(let name, let error):
            "原有的“\(name)”已移到“最近删除”，可以在“文件”App中恢复。\n\(error.localizedDescription)"
        }
    }
}

extension WorkspaceStore {
    // MARK: - 导入

    /// 判断导入来源列表中是否包含尚未下载到本地的 iCloud 文件（含文件夹内未下载项，供界面先给下载提示）。
    nonisolated static func containsCloudOnlySource(in sourceURLs: [URL]) -> Bool {
        for sourceURL in sourceURLs {
            let access = SecurityScopedFileAccess(sourceURL)
            defer { withExtendedLifetime(access) {} }
            if ICloudPlaceholder.realFileName(fromPlaceholderName: sourceURL.lastPathComponent) != nil {
                return true
            }
            let values = try? sourceURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let isDir = values?.isDirectory == true && values?.isPackage != true
            if isDir {
                if !collectCloudOnlyFiles(inExternalDirectory: sourceURL).isEmpty {
                    return true
                }
            } else if ICloudSyncService.diskAvailability(forLogicalURL: sourceURL).isMissingLocalContent {
                return true
            }
        }
        return false
    }

    nonisolated private static func collectCloudOnlyFiles(inExternalDirectory directory: URL) -> [(logicalURL: URL, placeholderURL: URL?)] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isPackageKey,
            .isSymbolicLinkKey,
            .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemIsDownloadingKey,
            .ubiquitousItemDownloadingErrorKey,
        ]
        var contents = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: [])
        if contents == nil {
            var coordError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: directory, options: [], error: &coordError) { coordinated in
                contents = try? fm.contentsOfDirectory(at: coordinated, includingPropertiesForKeys: keys, options: [])
            }
        }
        guard let contents else { return [] }

        var pending: [(logicalURL: URL, placeholderURL: URL?)] = []
        var realNames: Set<String> = []
        var placeholders: [(name: String, logicalURL: URL, placeholderURL: URL)] = []

        for item in contents {
            let name = item.lastPathComponent
            if name.hasPrefix(".") {
                let values = try? item.resourceValues(forKeys: [.isSymbolicLinkKey])
                if values?.isSymbolicLink != true,
                   let realName = ICloudPlaceholder.realFileName(fromPlaceholderName: name)
                {
                    let logical = item.deletingLastPathComponent().appending(path: realName)
                    placeholders.append((realName, logical, item))
                }
                continue
            }
            realNames.insert(name)
            let values = try? item.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true {
                var targetIsDir: ObjCBool = false
                if fm.fileExists(atPath: item.resolvingSymlinksInPath().path, isDirectory: &targetIsDir), targetIsDir.boolValue {
                    // 目录符号链接（常见于 Git 仓库）不归类为可编辑普通文件，直接跳过避免点开报错
                    continue
                }
            }
            let isDir = values?.isDirectory == true && values?.isPackage != true && values?.isSymbolicLink != true
            if isDir {
                pending.append(contentsOf: collectCloudOnlyFiles(inExternalDirectory: item))
            } else if ICloudSyncService.availability(forDiskURL: item, isPlaceholder: false, useCachedValues: true).isMissingLocalContent {
                pending.append((item, nil))
            }
        }
        for entry in placeholders where !realNames.contains(entry.name) {
            pending.append((entry.logicalURL, entry.placeholderURL))
        }
        return pending
    }

    /// 导入：把选中的文件或文件夹拷进目标位置（原件不动），同名时自动改名，NFC 规范化并去除前导点避免导入后消失。
    /// 若来源是尚未下载的 iCloud 文件或包含未下载云端文件的文件夹，先按需下载到位再拷贝。返回拷过来之后的逻辑路径。
    func importItems(from sourceURLs: [URL], into destination: CreateItemDestination) async throws -> [String] {
        guard let destURL = creationFolderURL(destination) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let isDestinationICloud: Bool = {
            switch destination {
            case .iCloudDocumentsRoot, .iCloudBuiltIn: return true
            case .folder(let f): return isInICloudWorkspace(f)
            default: return false
            }
        }()
        var imported: [String] = []
        var failure: Error?
        for sourceURL in sourceURLs {
            let access = SecurityScopedFileAccess(sourceURL)
            defer { withExtendedLifetime(access) {} }
            let isPlaceholder = ICloudPlaceholder.realFileName(fromPlaceholderName: sourceURL.lastPathComponent) != nil
            let logicalSource = ICloudPlaceholder.logicalURL(fromDiskURL: sourceURL)
            let values = isPlaceholder ? nil : (try? sourceURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]))
            let isDir = !isPlaceholder && values?.isDirectory == true && values?.isPackage != true
            // 不能把文件夹导入它自己或它的子文件夹
            if isDir && Self.isSameOrDescendant(destURL, of: sourceURL) {
                failure = CocoaError(.fileWriteInvalidFileName)
                break
            }
            if isDir && isDestinationICloud && Self.containsGitDirectory(at: sourceURL) {
                failure = GitMoveIntoICloudNotAllowedError.containsGitRepository(logicalSource.lastPathComponent)
                break
            }
            let ext = isDir || logicalSource.pathExtension.isEmpty ? "" : ".\(FileNameCollisionRules.normalizedNFC(logicalSource.pathExtension))"
            var stem = FileNameCollisionRules.normalizedNFC(
                isDir ? logicalSource.lastPathComponent : logicalSource.deletingPathExtension().lastPathComponent
            )
            while stem.hasPrefix(".") { stem.removeFirst() }
            stem = FileNameCollisionRules.normalizedNFC(stem)
            let base = stem.isEmpty ? (isDir ? "导入的文件夹" : "导入的文件") : stem
            let excluding: Set<String>
            switch destination {
            case .appDocumentsRoot, .iCloudDocumentsRoot:
                excluding = Self.reservedRootFolderNames
            default:
                excluding = []
            }
            let targetName = Self.uniqueFileName(in: destURL, base: base, ext: ext, excluding: excluding)
            do {
                let copySource: URL
                if isDir {
                    let cloudChildren = await Task.detached(priority: .userInitiated) {
                        Self.collectCloudOnlyFiles(inExternalDirectory: sourceURL)
                    }.value
                    for child in cloudChildren {
                        _ = try await downloadUbiquitousItem(child.logicalURL, child.placeholderURL, false)
                    }
                    copySource = sourceURL
                } else if isPlaceholder || ICloudSyncService.diskAvailability(forLogicalURL: logicalSource).isMissingLocalContent {
                    copySource = try await downloadUbiquitousItem(logicalSource, isPlaceholder ? sourceURL : nil, false)
                } else {
                    copySource = sourceURL
                }
                try await Self.coordinatedCopyItem(from: copySource, to: destURL.appending(path: targetName))
                switch destination {
                case .appDocumentsRoot:
                    imported.append(targetName)
                case .iCloudDocumentsRoot:
                    imported.append(WorkspacePath.iCloudLogicalRoot(forFolderName: targetName))
                case .builtIn:
                    imported.append("\(Self.defaultWorkspaceName)/\(targetName)")
                case .iCloudBuiltIn:
                    imported.append("\(Self.iCloudDefaultWorkspacePath)/\(targetName)")
                case .folder(let destFolder):
                    imported.append("\(destFolder)/\(targetName)")
                }
            } catch {
                failure = error
                break
            }
        }
        if !imported.isEmpty {
            await rescanAllWorkspacesAsync()
        }
        if let failure { throw failure }
        return imported
    }

    func importItems(from sourceURLs: [URL], intoFolder destFolder: String) async throws -> [String] {
        try await importItems(from: sourceURLs, into: .folder(destFolder))
    }

    // MARK: - 移动与拷贝

    /// 冲突条目对应的实际磁盘 URL（若磁盘上是未下载的 `.文件名.icloud` 占位符，返回该占位符 URL 以便正常移入废纸篓）。
    nonisolated private static func resolveDiskConflictURL(in directory: URL, existingName: String) -> URL {
        let candidate = directory.appending(path: existingName)
        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        let placeholder = ICloudPlaceholder.placeholderURL(forRealURL: candidate)
        if FileManager.default.fileExists(atPath: placeholder.path) {
            return placeholder
        }
        return candidate
    }

    /// 批量移入/拷入前的同批重名预检（不区分大小写），防止 `[A/readme.md, B/README.md]` 选「替换」时连锁把同批前一项移进废纸篓。
    private func validateNoIntraBatchCollisions(in paths: [String], conflictPolicy: MoveConflictPolicy) throws {
        guard conflictPolicy != .keepBoth else { return }
        var seenNames: [String] = []
        for path in paths {
            guard let srcURL = urlByLogicalPath[path] else { continue }
            let diskName = srcURL.lastPathComponent
            if FileNameCollisionRules.containsCaseInsensitively(diskName, in: seenNames) {
                throw IntraBatchCollisionError.duplicateName(diskName)
            }
            seenNames.append(diskName)
        }
    }

    func move(paths: [String], toFolder destFolder: String, conflictPolicy: MoveConflictPolicy = .ask) async throws -> MoveResult {
        guard let destURL = urlByLogicalPath[destFolder], !isInExternalDocuments(destFolder) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try validateNoIntraBatchCollisions(in: paths, conflictPolicy: conflictPolicy)
        let targetIsICloud = isInICloudWorkspace(destFolder)
        if targetIsICloud {
            for path in paths where isFolder(path) {
                if let url = urlByLogicalPath[path], Self.containsGitDirectory(at: url) {
                    throw GitMoveIntoICloudNotAllowedError.containsGitRepository(url.lastPathComponent)
                }
            }
        }
        var mapping: [String: String] = [:]
        var conflicts: [MoveConflict] = []
        var replacedPaths: [String] = []

        for path in paths {
            guard !isRootWorkspace(path),
                  destFolder != path,
                  !destFolder.hasPrefix(path + "/"),
                  urlByLogicalPath[path] != nil
            else { continue }
            let srcURL: URL
            do {
                try await ensureSubtreeDownloaded(under: path)
                guard let resolved = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
                if targetIsICloud, isFolder(path), Self.containsGitDirectory(at: resolved) {
                    throw GitMoveIntoICloudNotAllowedError.containsGitRepository(resolved.lastPathComponent)
                }
                srcURL = resolved
            } catch {
                throw await stopBatch(
                    after: error, mapping: mapping, replacedPaths: replacedPaths, target: "\(destFolder)/\(WorkspacePath.name(of: path))"
                )
            }
            let name = srcURL.lastPathComponent
            let targetURL = destURL.appending(path: name)
            let existingName = Self.conflictingEntryName(in: destURL, matching: name)
            let existingURL = existingName.map { Self.resolveDiskConflictURL(in: destURL, existingName: $0) }
            if let existingURL, Self.sameFile(srcURL, existingURL) { continue }
            if existingURL == nil, Self.sameFile(srcURL, targetURL) { continue }

            let conflictTargetPath = existingName.map { "\(destFolder)/\($0)" } ?? "\(destFolder)/\(name)"
            do {
                if let existingURL, let existingName {
                    switch conflictPolicy {
                    case .ask:
                        conflicts.append(MoveConflict(
                            sourcePath: path,
                            destinationFolder: destFolder,
                            existingPath: conflictTargetPath
                        ))
                        continue
                    case .skip:
                        continue
                    case .replace:
                        try await replaceItem(
                            existing: existingURL,
                            existingDisplayName: existingName,
                            destination: targetURL,
                            from: srcURL,
                            transfer: Self.coordinatedMoveItem
                        )
                        replacedPaths.append(conflictTargetPath)
                        mapping[path] = "\(destFolder)/\(name)"
                    case .keepBoth:
                        let isDir = isFolder(path)
                        let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
                        let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
                        let uniqueName = Self.uniqueFileName(in: destURL, base: stem, ext: ext)
                        let uniqueTarget = destURL.appending(path: uniqueName)
                        try await Self.coordinatedMoveItem(from: srcURL, to: uniqueTarget)
                        mapping[path] = "\(destFolder)/\(uniqueName)"
                    }
                } else {
                    try await Self.coordinatedMoveItem(from: srcURL, to: targetURL)
                    mapping[path] = "\(destFolder)/\(name)"
                }
            } catch {
                throw await stopBatch(
                    after: error, mapping: mapping, replacedPaths: replacedPaths, target: conflictTargetPath
                )
            }
        }
        if !mapping.isEmpty {
            await rescanAllWorkspacesAsync()
        }
        return MoveResult(mapping: mapping, conflicts: conflicts, replacedPaths: replacedPaths)
    }

    /// 一批移动或拷贝中途出错：重新扫描，把做完的部分随错误交回。没交回的同名冲突不再询问，整批到此为止。
    /// 原件已移到「最近删除」、新的却没放进去时，原件也算被替换掉了，它的标签页要关。
    private func stopBatch(
        after error: Error, mapping: [String: String], replacedPaths: [String], target: String
    ) async -> PartialFileOperationError<MoveResult> {
        var replaced = replacedPaths
        if let replacement = error as? ReplacementError, case .transferFailed = replacement {
            replaced.append(target)
        }
        await rescanAllWorkspacesAsync()
        return PartialFileOperationError(
            completed: MoveResult(mapping: mapping, conflicts: [], replacedPaths: replaced),
            underlying: error
        )
    }

    /// 「在此处粘贴」拷贝过来的项目：同名时和移动一样先问（替换、保留两者、跳过），不再一律自动改名。
    /// 返回的 mapping 是原路径到新路径；粘贴回原文件夹时按「复制」处理，自动起一个不重名的名字。
    func copy(paths: [String], toFolder destFolder: String, conflictPolicy: MoveConflictPolicy) async throws -> MoveResult {
        guard let destURL = urlByLogicalPath[destFolder], !isInExternalDocuments(destFolder) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try validateNoIntraBatchCollisions(in: paths, conflictPolicy: conflictPolicy)
        let targetIsICloud = isInICloudWorkspace(destFolder)
        if targetIsICloud {
            for path in paths where isFolder(path) {
                if let url = urlByLogicalPath[path], Self.containsGitDirectory(at: url) {
                    throw GitMoveIntoICloudNotAllowedError.containsGitRepository(url.lastPathComponent)
                }
            }
        }
        var mapping: [String: String] = [:]
        var conflicts: [MoveConflict] = []
        var replacedPaths: [String] = []
        for path in paths {
            guard destFolder != path,
                  !destFolder.hasPrefix(path + "/"),
                  urlByLogicalPath[path] != nil
            else { continue }
            let srcURL: URL
            do {
                try await ensureSubtreeDownloaded(under: path)
                guard let resolved = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
                if targetIsICloud, isFolder(path), Self.containsGitDirectory(at: resolved) {
                    throw GitMoveIntoICloudNotAllowedError.containsGitRepository(resolved.lastPathComponent)
                }
                srcURL = resolved
            } catch {
                throw await stopBatch(
                    after: error, mapping: mapping, replacedPaths: replacedPaths, target: "\(destFolder)/\(WorkspacePath.name(of: path))"
                )
            }
            let isDir = isFolder(path)
            let name = srcURL.lastPathComponent
            let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
            let stem = isDir ? name : srcURL.deletingPathExtension().lastPathComponent
            var targetURL = destURL.appending(path: name)
            var targetName = name
            let existingName = Self.conflictingEntryName(in: destURL, matching: name)
            let existingURL = existingName.map { Self.resolveDiskConflictURL(in: destURL, existingName: $0) }
            let conflictTargetPath = existingName.map { "\(destFolder)/\($0)" } ?? "\(destFolder)/\(name)"
            do {
                if let existingURL, let existingName {
                    let sameItem = Self.sameFile(srcURL, existingURL)
                    switch sameItem ? .keepBoth : conflictPolicy {
                    case .ask:
                        conflicts.append(MoveConflict(
                            sourcePath: path,
                            destinationFolder: destFolder,
                            existingPath: conflictTargetPath
                        ))
                        continue
                    case .skip:
                        continue
                    case .replace:
                        try await replaceItem(
                            existing: existingURL,
                            existingDisplayName: existingName,
                            destination: targetURL,
                            from: srcURL,
                            transfer: Self.copySavedItem
                        )
                        replacedPaths.append(conflictTargetPath)
                        mapping[path] = "\(destFolder)/\(name)"
                        continue
                    case .keepBoth:
                        targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext)
                        targetURL = destURL.appending(path: targetName)
                    }
                }
                try await Self.copySavedItem(from: srcURL, to: targetURL)
                mapping[path] = "\(destFolder)/\(targetName)"
            } catch {
                throw await stopBatch(
                    after: error, mapping: mapping, replacedPaths: replacedPaths, target: conflictTargetPath
                )
            }
        }
        if !mapping.isEmpty {
            await rescanAllWorkspacesAsync()
        }
        return MoveResult(mapping: mapping, conflicts: conflicts, replacedPaths: replacedPaths)
    }

    func copy(paths: [String], toFolder destFolder: String) async throws -> [String] {
        guard let destURL = urlByLogicalPath[destFolder], !isInExternalDocuments(destFolder) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let targetIsICloud = isInICloudWorkspace(destFolder)
        var created: [String] = []
        for path in paths {
            guard destFolder != path,
                  !destFolder.hasPrefix(path + "/"),
                  urlByLogicalPath[path] != nil
            else { continue }
            try await ensureSubtreeDownloaded(under: path)
            guard let srcURL = urlByLogicalPath[path] else { continue }
            let isDir = isFolder(path)
            if targetIsICloud, isDir, Self.containsGitDirectory(at: srcURL) {
                throw GitMoveIntoICloudNotAllowedError.containsGitRepository(srcURL.lastPathComponent)
            }
            let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
            let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
            let targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext)
            let targetURL = destURL.appending(path: targetName)
            try await Self.copySavedItem(from: srcURL, to: targetURL)
            created.append("\(destFolder)/\(targetName)")
        }
        await rescanAllWorkspacesAsync()
        return created
    }

    /// 同名替换只允许移到「最近删除」。原件还在时绝不能继续移动或拷贝。
    private func replaceItem(
        existing: URL,
        existingDisplayName: String,
        destination: URL,
        from source: URL,
        transfer: (URL, URL) async throws -> Void
    ) async throws {
        // 例如把 A/A 或 A/a 移到 A 的上一级，不能连来源一起移走。
        guard !Self.isSameOrDescendant(source, of: existing),
              !Self.isSameOrDescendant(source, of: destination)
        else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        do {
            try await moveToTrash(existing)
        } catch {
            throw ReplacementError.cannotTrash(existingDisplayName)
        }
        do {
            try await transfer(source, destination)
        } catch {
            // 调用方（stopBatch）会重新扫描，并把原件当作已被替换交回界面。
            throw ReplacementError.transferFailed(existingDisplayName, error)
        }
    }

    func duplicate(path: String) async throws -> String {
        guard !isRootWorkspace(path), !isStandaloneFile(at: path) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try await ensureSubtreeDownloaded(under: path)
        guard let srcURL = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
        let parentURL = srcURL.deletingLastPathComponent()
        let isDir = isFolder(path)
        let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
        let base = isDir ? "\(srcURL.lastPathComponent)副本" : "\(srcURL.deletingPathExtension().lastPathComponent)副本"
        let dstName = Self.uniqueFileName(in: parentURL, base: base, ext: ext)
        let dstURL = parentURL.appending(path: dstName)
        try await Self.coordinatedCopyItem(from: srcURL, to: dstURL)
        await rescanAllWorkspacesAsync()
        let parent = WorkspacePath.parent(of: path)
        if parent.isEmpty {
            return WorkspacePath.isICloudContainerPath(path)
                ? WorkspacePath.iCloudLogicalRoot(forFolderName: dstName)
                : dstName
        }
        return "\(parent)/\(dstName)"
    }

    // MARK: - 移到本地或 iCloud 的根目录

    /// 将文稿或子文件夹移动到专属 iCloud 容器根目录（平铺模式：文稿直接生成 `iCloud:<文件名>`，禁止移入含 `.git` 的文件夹）。
    func moveToICloudDocumentsRoot(paths: [String]) async throws -> MoveResult {
        guard let destURL = iCloudDocumentsDirectoryURL else {
            throw CocoaError(.fileNoSuchFile)
        }
        for path in paths where isFolder(path) {
            if let url = urlByLogicalPath[path], Self.containsGitDirectory(at: url) {
                throw GitMoveIntoICloudNotAllowedError.containsGitRepository(url.lastPathComponent)
            }
        }
        var movedURLs: [(oldPath: String, targetURL: URL, isDir: Bool)] = []
        var failure: Error?
        let excludedDirNames = Self.reservedRootFolderNames

        for path in paths {
            guard !isRootWorkspace(path), urlByLogicalPath[path] != nil else { continue }
            let isDir = isFolder(path)
            do {
                try await ensureSubtreeDownloaded(under: path)
                guard let srcURL = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
                if isDir, Self.containsGitDirectory(at: srcURL) {
                    throw GitMoveIntoICloudNotAllowedError.containsGitRepository(srcURL.lastPathComponent)
                }
                let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
                let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
                let targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext, excluding: excludedDirNames)
                let targetURL = destURL.appending(path: targetName)
                try await Self.coordinatedMoveItem(from: srcURL, to: targetURL)
                movedURLs.append((path, targetURL, isDir))
            } catch {
                failure = error
                break
            }
        }

        var mapping: [String: String] = [:]
        if !movedURLs.isEmpty {
            await rescanAllWorkspacesAsync()
            for moved in movedURLs {
                if moved.isDir {
                    if let ws = workspaces.first(where: { $0.rootURL.map { Self.sameFile($0, moved.targetURL) } == true }) {
                        mapping[moved.oldPath] = ws.name
                    }
                } else {
                    mapping[moved.oldPath] = WorkspacePath.iCloudLogicalRoot(forFolderName: moved.targetURL.lastPathComponent)
                }
            }
        }
        let result = MoveResult(mapping: mapping, conflicts: [], replacedPaths: [])
        if let failure {
            if !mapping.isEmpty {
                throw PartialFileOperationError(completed: result, underlying: failure)
            }
            throw failure
        }
        return result
    }

    /// 将文稿或子文件夹移动到本地工作区根目录（`Documents/`）。
    func moveToLocalDocumentsRoot(paths: [String]) async throws -> MoveResult {
        let destURL = documentsDirectoryURL
        var movedURLs: [(oldPath: String, targetURL: URL, isDir: Bool)] = []
        var failure: Error?
        let excludedDirNames = Self.reservedRootFolderNames

        for path in paths {
            guard !isRootWorkspace(path), urlByLogicalPath[path] != nil else { continue }
            let isDir = isFolder(path)
            do {
                try await ensureSubtreeDownloaded(under: path)
                guard let srcURL = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
                let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
                let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
                let targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext, excluding: excludedDirNames)
                let targetURL = destURL.appending(path: targetName)
                try await Self.coordinatedMoveItem(from: srcURL, to: targetURL)
                movedURLs.append((path, targetURL, isDir))
            } catch {
                failure = error
                break
            }
        }

        var mapping: [String: String] = [:]
        if !movedURLs.isEmpty {
            await rescanAllWorkspacesAsync()
            for moved in movedURLs {
                if moved.isDir {
                    if let ws = workspaces.first(where: { $0.rootURL.map { Self.sameFile($0, moved.targetURL) } == true }) {
                        mapping[moved.oldPath] = ws.name
                    }
                } else {
                    mapping[moved.oldPath] = moved.targetURL.lastPathComponent
                }
            }
        }
        let result = MoveResult(mapping: mapping, conflicts: [], replacedPaths: [])
        if let failure {
            if !mapping.isEmpty {
                throw PartialFileOperationError(completed: result, underlying: failure)
            }
            throw failure
        }
        return result
    }
}
