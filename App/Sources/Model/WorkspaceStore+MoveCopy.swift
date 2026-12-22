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
                if !collectCloudOnlyFiles(in: sourceURL).isEmpty {
                    return true
                }
            } else if ICloudSyncService.diskAvailability(forLogicalURL: sourceURL).isMissingLocalContent {
                return true
            }
        }
        return false
    }

    /// `isCoordinated`：已经在协调块里，读不出目录时不能再协调着重读。
    nonisolated static func collectCloudOnlyFiles(
        in directory: URL, isCoordinated: Bool = false
    ) -> [CloudContentPending.File] {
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
        if contents == nil, !isCoordinated {
            var coordError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: directory, options: [], error: &coordError) { coordinated in
                contents = try? fm.contentsOfDirectory(at: coordinated, includingPropertiesForKeys: keys, options: [])
            }
        }
        guard let contents else { return [] }

        var pending: [CloudContentPending.File] = []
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
                pending.append(contentsOf: collectCloudOnlyFiles(in: item, isCoordinated: isCoordinated))
            } else if ICloudSyncService.availability(forDiskURL: item, isPlaceholder: false, useCachedValues: true).isMissingLocalContent {
                pending.append(.init(logicalURL: item, placeholderURL: nil))
            }
        }
        for entry in placeholders where !realNames.contains(entry.name) {
            pending.append(.init(logicalURL: entry.logicalURL, placeholderURL: entry.placeholderURL))
        }
        return pending
    }

    /// 来源和目标分别记录。即使要导入到本地，下载中的自家云盘原稿也不能跨账号继续读取。
    func iCloudImportPermit() throws -> ICloudImportPermit {
        let generation = iCloudImportFence.generation
        guard canUseICloudImportGeneration(generation), let root = iCloudDocumentsDirectoryURL,
              let identity = ImportDiskIdentity(at: root)
        else { throw FileImportIssue.destinationChanged }
        let account = cloudAccountCheck?()
        guard account?.isCurrent != false else { throw FileImportIssue.destinationChanged }
        return ICloudImportPermit(account: account, fence: iCloudImportFence, generation: generation, root: root, rootIdentity: identity)
    }

    func importDestinationSnapshot(_ destination: CreateItemDestination) throws -> ImportDestinationSnapshot {
        guard let folder = creationFolderURL(destination) else { throw CocoaError(.fileNoSuchFile) }
        let isCloud = isICloudDestination(destination)
        let folderIdentity = ImportDiskIdentity(at: folder)
        let cloud = isCloud ? try iCloudImportPermit() : nil
        if let cloud {
            guard !isAwaitingICloudIndex, folderIdentity != nil, Self.isSameOrDescendant(folder, of: cloud.root)
            else { throw FileImportIssue.destinationChanged }
        }
        let excludedNames: Set<String> = switch destination {
        case .appDocumentsRoot, .iCloudDocumentsRoot: Self.reservedRootFolderNames
        default: []
        }
        return ImportDestinationSnapshot(
            destination: destination, folder: folder, folderIdentity: folderIdentity,
            cloud: cloud, excludedNames: excludedNames, names: folderNames()
        )
    }

    /// 可等待下载，但不能在等待后改用另一套目标，也不跟随被替换的收件箱路径。
    func copyItemForImport(
        from source: URL, sourceCloud: ICloudImportPermit?, into target: ImportDestinationSnapshot,
        inbox: InboxDelivery? = nil, allowReuseExisting: Bool = false
    ) async throws -> ImportedDiskItem {
        guard sourceCloud?.isCurrent != false, target.cloud?.isCurrent != false else { throw FileImportIssue.destinationChanged }
        let access = SecurityScopedFileAccess(source)
        defer { withExtendedLifetime(access) {} }
        let isPlaceholder = ICloudPlaceholder.realFileName(fromPlaceholderName: source.lastPathComponent) != nil
        let logicalSource = ICloudPlaceholder.logicalURL(fromDiskURL: source)
        let values = isPlaceholder ? nil : (try? source.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]))
        let isDirectory = !isPlaceholder && values?.isDirectory == true && values?.isPackage != true
        if isDirectory && Self.isSameOrDescendant(target.folder, of: source) {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        if isDirectory && target.cloud != nil && Self.containsGitDirectory(at: source) {
            throw GitMoveIntoICloudNotAllowedError.containsGitRepository(logicalSource.lastPathComponent)
        }
        var copySource = source
        if isPlaceholder || (!isDirectory && ICloudSyncService.diskAvailability(forLogicalURL: logicalSource).isMissingLocalContent) {
            copySource = try await downloadUbiquitousItem(logicalSource, isPlaceholder ? source : nil, false)
        }
        var downloaded: Set<URL> = []
        while true {
            guard sourceCloud?.isCurrent != false, target.cloud?.isCurrent != false else { throw FileImportIssue.destinationChanged }
            // 等完下载再取，尽量贴近协调复制时的会话状态。
            let unsavedNames: Set<String> = allowReuseExisting
                ? Set(unsavedDocumentPaths().compactMap { path in
                    let name = WorkspacePath.name(of: path)
                    return target.destination.logicalPath(for: name) == path ? name : nil
                })
                : []
            do {
                return try await Self.coordinatedImportCopy(
                    from: copySource, sourceCloud: sourceCloud, named: logicalSource.lastPathComponent,
                    isDirectory: isDirectory, into: target, inbox: inbox, allowReuseExisting: allowReuseExisting,
                    skippingReuseOf: unsavedNames
                )
            } catch let pending as CloudContentPending {
                // 文件夹里有没下载的：下载了再来。下载的时候又同步来的，下一轮接着下载
                for file in pending.files {
                    guard sourceCloud?.isCurrent != false, target.cloud?.isCurrent != false else { throw FileImportIssue.destinationChanged }
                    guard downloaded.insert(file.logicalURL).inserted else { throw pending.stillMissing(file) }
                    _ = try await downloadUbiquitousItem(file.logicalURL, file.placeholderURL, false)
                }
            }
        }
    }

    /// 查到同名索引还不够：必须是这次协调复制实际创建的文件。绝不使用换号后另一个容器的同名稿。
    func verifiedImportedPath(_ item: ImportedDiskItem, in target: ImportDestinationSnapshot) -> String? {
        guard item.sourceCloud?.isCurrent != false else { return nil }
        if let permit = target.cloud {
            guard canUseICloudImportGeneration(permit.generation), permit.isCurrent,
                  indexedICloudDocumentsURL == permit.root else { return nil }
        }
        let path = currentPath(target.destination.logicalPath(for: item.url.lastPathComponent), since: target.names)
        guard let indexedURL = url(for: path), let identity = item.identity,
              ICloudSyncService.normalizedPathKey(for: indexedURL) == ICloudSyncService.normalizedPathKey(for: item.url),
              ImportDiskIdentity(at: indexedURL) == identity
        else { return nil }
        return path
    }

    /// 显式指定目录的批量导入仍保留先前成功的项目。只返回能与落盘副本核对一致的项目。
    func importItems(from sourceURLs: [URL], into destination: CreateItemDestination) async throws -> [String] {
        try await importItems(from: sourceURLs, into: try importDestinationSnapshot(destination))
    }

    /// 使用发起选择时已经绑定好目标身份与代次许可的快照执行批量导入，绝不给失效的旧请求重签新账号许可。
    func importItems(from sourceURLs: [URL], into target: ImportDestinationSnapshot) async throws -> [String] {
        let touched: Set<IndexPart> = [indexPart(of: target.destination)]
        if let permit = target.cloud {
            guard canUseICloudImportGeneration(permit.generation), permit.isCurrent else {
                throw FileImportIssue.destinationChanged
            }
        }
        guard target.permitsWrite(at: target.folder) else {
            throw FileImportIssue.destinationChanged
        }
        // 先固定整批来源，不能在等待第一项下载后才把第二项绑定到新账号。
        let sources = try sourceURLs.map { url in
            (url, isOwnICloudContainerURL(url) ? try iCloudImportPermit() : nil)
        }
        var copied: [ImportedDiskItem] = []
        var failure: (any Error)?
        for (source, sourceCloud) in sources {
            do {
                copied.append(try await copyItemForImport(from: source, sourceCloud: sourceCloud, into: target))
            } catch {
                failure = error
                break
            }
        }
        if !copied.isEmpty { await rescan(touching: touched) }
        if let failure { throw failure }
        return try copied.map { item in
            guard let path = verifiedImportedPath(item, in: target) else {
                throw FileImportIssue.copiedButNotOpened(item.url.lastPathComponent)
            }
            return path
        }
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

    /// 等完关稿、下载和同批前几项后逐个核对。目标已空缺时调用方直接走普通移动或拷贝。
    private static func recheckedPolicy(
        _ policy: MoveConflictPolicy, for path: String, at url: URL, confirmed: [String: ImportDiskIdentity]?
    ) -> MoveConflictPolicy {
        guard policy == .replace, let confirmed else { return policy }
        guard let expected = confirmed[path], ImportDiskIdentity(at: url) == expected else { return .ask }
        return .replace
    }

    func replacementTargets(_ paths: [String], in dest: String, policy: MoveConflictPolicy) -> [String] {
        guard policy == .replace else { return [] }
        return paths.map { path in
            let name = diskName(for: path)
            let existingName = conflictingChildName(for: name, inFolder: dest) ?? name
            return "\(dest)/\(existingName)"
        }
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

    func move(
        paths: [String], toFolder destFolder: String, conflictPolicy: MoveConflictPolicy = .ask,
        confirmedTargets: [String: ImportDiskIdentity]? = nil,
        cloudPermit: ICloudImportPermit? = nil
    ) async throws -> MoveResult {
        let names = folderNames()
        let touched: Set<IndexPart> = Set((paths + [destFolder]).map(indexPart(of:)))
        let targetIsICloud = isInICloudWorkspace(destFolder)
        let sourceHasICloud = paths.contains { isInICloudWorkspace($0) }
        let activeCloudPermit: ICloudImportPermit?
        if targetIsICloud || sourceHasICloud {
            let resolved = try cloudPermit ?? iCloudImportPermit()
            guard resolved.isCurrent, canUseICloudImportGeneration(resolved.generation) else {
                throw FileImportIssue.destinationChanged
            }
            activeCloudPermit = resolved
        } else {
            activeCloudPermit = nil
        }
        guard let destURL = urlByLogicalPath[destFolder] else {
            throw CocoaError(.fileNoSuchFile)
        }
        try validateNoIntraBatchCollisions(in: paths, conflictPolicy: conflictPolicy)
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
        let suppressedPrefixes = paths + replacementTargets(paths, in: destFolder, policy: conflictPolicy)
        let permitsTransfer: @Sendable () -> Bool = { activeCloudPermit?.isCurrent != false }
        let moveTransfer: (String, URL, URL) async throws -> Void = { [self] path, src, dst in
            try await downloadingLateArrivals(in: path) {
                guard permitsTransfer() else { throw FileImportIssue.destinationChanged }
                try await sessionFiles.move(from: src, to: dst, isCurrent: permitsTransfer)
            }
        }

        return try await withSuppressedDiff(prefixes: suppressedPrefixes) {
            for path in paths {
                guard !isRootWorkspace(path),
                      destFolder != path,
                      !destFolder.hasPrefix(path + "/"),
                      urlByLogicalPath[path] != nil
                else { continue }
                let srcURL: URL
                do {
                    guard permitsTransfer() else { throw FileImportIssue.destinationChanged }
                    try await ensureSubtreeDownloaded(under: path)
                    guard permitsTransfer() else { throw FileImportIssue.destinationChanged }
                    guard let resolved = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
                    if targetIsICloud, isFolder(path), Self.containsGitDirectory(at: resolved) {
                        throw GitMoveIntoICloudNotAllowedError.containsGitRepository(resolved.lastPathComponent)
                    }
                    srcURL = resolved
                } catch {
                    throw await stopBatch(
                        after: error, mapping: mapping, replacedPaths: replacedPaths, target: "\(destFolder)/\(WorkspacePath.name(of: path))",
                        touched: touched, names: names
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
                    guard permitsTransfer() else { throw FileImportIssue.destinationChanged }
                    if let existingURL, let existingName {
                        let policy = Self.recheckedPolicy(conflictPolicy, for: conflictTargetPath, at: existingURL, confirmed: confirmedTargets)
                        switch policy {
                        case .ask:
                            conflicts.append(MoveConflict(
                                sourcePath: path,
                                destinationFolder: destFolder,
                                existingPath: conflictTargetPath, existingIdentity: ImportDiskIdentity(at: existingURL)
                            ))
                            continue
                        case .skip:
                            continue
                        case .replace:
                            try await replaceItem(
                                existing: existingURL, confirmed: confirmedTargets?[conflictTargetPath],
                                existingDisplayName: existingName,
                                destination: targetURL,
                                from: srcURL,
                                isCurrent: permitsTransfer
                            ) { try await moveTransfer(path, $0, $1) }
                            replacedPaths.append(conflictTargetPath)
                            mapping[path] = "\(destFolder)/\(name)"
                        case .keepBoth:
                            let isDir = isFolder(path)
                            let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
                            let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
                            let uniqueName = Self.uniqueFileName(in: destURL, base: stem, ext: ext)
                            let uniqueTarget = destURL.appending(path: uniqueName)
                            try await moveTransfer(path, srcURL, uniqueTarget)
                            mapping[path] = "\(destFolder)/\(uniqueName)"
                        }
                    } else {
                        try await moveTransfer(path, srcURL, targetURL)
                        mapping[path] = "\(destFolder)/\(name)"
                    }
                } catch {
                    throw await stopBatch(
                        after: error, mapping: mapping, replacedPaths: replacedPaths, target: conflictTargetPath, touched: touched, names: names
                    )
                }
            }
            if !mapping.isEmpty {
                await rescan(touching: touched)
            }
            return MoveResult(mapping: mapping, conflicts: conflicts, replacedPaths: replacedPaths)
                .mapPaths { currentPath($0, since: names) }
        }
    }

    /// 一批移动或拷贝中途出错：重新扫描，把做完的部分随错误交回。没交回的同名冲突不再询问，整批到此为止。
    /// 原件已移到「最近删除」、新的却没放进去时，原件也算被替换掉了，它的标签页要关。
    private func stopBatch(
        after error: Error, mapping: [String: String], replacedPaths: [String], target: String, touched: Set<IndexPart>, names: FolderNames
    ) async -> PartialFileOperationError<MoveResult> {
        var replaced = replacedPaths
        if let replacement = error as? ReplacementError, case .transferFailed = replacement {
            replaced.append(target)
        }
        await rescan(touching: touched)
        return PartialFileOperationError(
            completed: MoveResult(mapping: mapping, conflicts: [], replacedPaths: replaced).mapPaths { currentPath($0, since: names) },
            underlying: error
        )
    }

    /// 「在此处粘贴」拷贝过来的项目：同名时和移动一样先问（替换、保留两者、跳过），不再一律自动改名。
    /// 返回的 mapping 是原路径到新路径；粘贴回原文件夹时按「复制」处理，自动起一个不重名的名字。
    func copy(
        paths: [String], toFolder destFolder: String, conflictPolicy: MoveConflictPolicy,
        confirmedTargets: [String: ImportDiskIdentity]? = nil,
        cloudPermit: ICloudImportPermit? = nil
    ) async throws -> MoveResult {
        let names = folderNames()
        let touched: Set<IndexPart> = Set((paths + [destFolder]).map(indexPart(of:)))
        let targetIsICloud = isInICloudWorkspace(destFolder)
        let sourceHasICloud = paths.contains { isInICloudWorkspace($0) }
        let activeCloudPermit: ICloudImportPermit?
        if targetIsICloud || sourceHasICloud {
            let resolved = try cloudPermit ?? iCloudImportPermit()
            guard resolved.isCurrent, canUseICloudImportGeneration(resolved.generation) else {
                throw FileImportIssue.destinationChanged
            }
            activeCloudPermit = resolved
        } else {
            activeCloudPermit = nil
        }
        guard let destURL = urlByLogicalPath[destFolder] else {
            throw CocoaError(.fileNoSuchFile)
        }
        try validateNoIntraBatchCollisions(in: paths, conflictPolicy: conflictPolicy)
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
        let targets = replacementTargets(paths, in: destFolder, policy: conflictPolicy)
        let permitsTransfer: @Sendable () -> Bool = { activeCloudPermit?.isCurrent != false }
        let copyTransfer: (String, URL, URL) async throws -> Void = { [self] path, src, dst in
            try await copyDownloaded(path, from: src, to: dst, isCurrent: permitsTransfer)
        }
        return try await withSuppressedDiff(prefixes: targets) {
            for path in paths {
                guard destFolder != path,
                      !destFolder.hasPrefix(path + "/"),
                      urlByLogicalPath[path] != nil
                else { continue }
                let srcURL: URL
                do {
                    guard permitsTransfer() else { throw FileImportIssue.destinationChanged }
                    try await ensureSubtreeDownloaded(under: path)
                    guard permitsTransfer() else { throw FileImportIssue.destinationChanged }
                    guard let resolved = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
                    if targetIsICloud, isFolder(path), Self.containsGitDirectory(at: resolved) {
                        throw GitMoveIntoICloudNotAllowedError.containsGitRepository(resolved.lastPathComponent)
                    }
                    srcURL = resolved
                } catch {
                    throw await stopBatch(
                        after: error, mapping: mapping, replacedPaths: replacedPaths, target: "\(destFolder)/\(WorkspacePath.name(of: path))",
                        touched: touched, names: names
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
                    guard permitsTransfer() else { throw FileImportIssue.destinationChanged }
                    if let existingURL, let existingName {
                        let sameItem = Self.sameFile(srcURL, existingURL)
                        let policy = Self.recheckedPolicy(conflictPolicy, for: conflictTargetPath, at: existingURL, confirmed: confirmedTargets)
                        switch sameItem ? .keepBoth : policy {
                        case .ask:
                            conflicts.append(MoveConflict(
                                sourcePath: path,
                                destinationFolder: destFolder,
                                existingPath: conflictTargetPath, existingIdentity: ImportDiskIdentity(at: existingURL)
                            ))
                            continue
                        case .skip:
                            continue
                        case .replace:
                            try await replaceItem(
                                existing: existingURL, confirmed: confirmedTargets?[conflictTargetPath],
                                existingDisplayName: existingName,
                                destination: targetURL,
                                from: srcURL,
                                isCurrent: permitsTransfer
                            ) { try await copyTransfer(path, $0, $1) }
                            replacedPaths.append(conflictTargetPath)
                            mapping[path] = "\(destFolder)/\(name)"
                            continue
                        case .keepBoth:
                            targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext)
                            targetURL = destURL.appending(path: targetName)
                        }
                    }
                    try await copyTransfer(path, srcURL, targetURL)
                    mapping[path] = "\(destFolder)/\(targetName)"
                } catch {
                    throw await stopBatch(
                        after: error, mapping: mapping, replacedPaths: replacedPaths, target: conflictTargetPath, touched: touched, names: names
                    )
                }
            }
            if !mapping.isEmpty {
                await rescan(touching: touched)
            }
            return MoveResult(mapping: mapping, conflicts: conflicts, replacedPaths: replacedPaths)
                .mapPaths { currentPath($0, since: names) }
        }
    }

    func copy(paths: [String], toFolder destFolder: String) async throws -> [String] {
        let names = folderNames()
        let touched: Set<IndexPart> = [indexPart(of: destFolder)]
        let targetIsICloud = isInICloudWorkspace(destFolder)
        let sourceHasICloud = paths.contains { isInICloudWorkspace($0) }
        let activeCloudPermit = (targetIsICloud || sourceHasICloud) ? try iCloudImportPermit() : nil
        guard let destURL = urlByLogicalPath[destFolder] else {
            throw CocoaError(.fileNoSuchFile)
        }
        var created: [String] = []
        for path in paths {
            guard destFolder != path,
                  !destFolder.hasPrefix(path + "/"),
                  urlByLogicalPath[path] != nil
            else { continue }
            guard activeCloudPermit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
            try await ensureSubtreeDownloaded(under: path)
            guard activeCloudPermit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
            guard let srcURL = urlByLogicalPath[path] else { continue }
            let isDir = isFolder(path)
            if targetIsICloud, isDir, Self.containsGitDirectory(at: srcURL) {
                throw GitMoveIntoICloudNotAllowedError.containsGitRepository(srcURL.lastPathComponent)
            }
            let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
            let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
            let targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext)
            let targetURL = destURL.appending(path: targetName)
            try await copyDownloaded(path, from: srcURL, to: targetURL) { activeCloudPermit?.isCurrent != false }
            created.append("\(destFolder)/\(targetName)")
        }
        await rescan(touching: touched)
        return created.map { currentPath($0, since: names) }
    }

    private func copyDownloaded(
        _ path: String, from source: URL, to destination: URL,
        readingOptions: NSFileCoordinator.ReadingOptions = .withoutChanges, isCurrent: @escaping @Sendable () -> Bool
    ) async throws {
        let isCloudFolder = isFolder(path) && isInICloudWorkspace(path)
        try await downloadingLateArrivals(in: path) {
            guard isCurrent() else { throw FileImportIssue.destinationChanged }
            try await Self.copySavedItem(
                from: source, to: destination, readingOptions: readingOptions, requiringDownloads: isCloudFolder, isCurrent: isCurrent
            )
        }
    }

    /// 事先下载齐了，轮到的时候 iCloud 文件夹里又同步来没下载的：下载了再做一遍，不把占位符当成文稿带走。
    private func downloadingLateArrivals(in path: String, _ transfer: () async throws -> Void) async throws {
        var seen: Set<URL> = []
        while true {
            do {
                return try await transfer()
            } catch let pending as CloudContentPending {
                for file in pending.files {
                    guard seen.insert(file.logicalURL).inserted else { throw pending.stillMissing(file) }
                }
                await rescan(touching: [.iCloud])
                try await ensureSubtreeDownloaded(under: path)
            }
        }
    }

    /// 同名替换只允许移到「最近删除」。原件还在时绝不能继续移动或拷贝。
    private func replaceItem(
        existing: URL, confirmed: ImportDiskIdentity?,
        existingDisplayName: String,
        destination: URL,
        from source: URL,
        isCurrent: @Sendable () -> Bool = { true },
        transfer: @escaping (URL, URL) async throws -> Void
    ) async throws {
        // 例如把 A/A 或 A/a 移到 A 的上一级，不能连来源一起移走。
        guard !Self.isSameOrDescendant(source, of: existing),
              !Self.isSameOrDescendant(source, of: destination)
        else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        guard isCurrent() else { throw FileImportIssue.destinationChanged }
        do {
            guard let identity = confirmed ?? ImportDiskIdentity(at: existing) else {
                throw ReplacementError.cannotTrash(existingDisplayName)
            }
            let permit = isOwnICloudContainerURL(existing) ? try iCloudImportPermit() : nil
            try await moveToTrash(existing, target: DeleteTarget(
                url: existing, identity: identity, cloud: permit, savedByOriginal: nil
            ))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ReplacementError.cannotTrash(existingDisplayName)
        }
        guard isCurrent() else {
            throw ReplacementError.transferFailed(existingDisplayName, FileImportIssue.destinationChanged)
        }
        do {
            // 原件已经在「最近删除」里了：这一步不跟着外层任务取消，不然原件没了，新的也没来
            try await Task { try await transfer(source, destination) }.value
        } catch {
            // 调用方（stopBatch）会重新扫描，并把原件当作已被替换交回界面。
            throw ReplacementError.transferFailed(existingDisplayName, error)
        }
    }

    func duplicate(path: String, cloudPermit: ICloudImportPermit? = nil) async throws -> String {
        let names = folderNames()
        let touched: Set<IndexPart> = [indexPart(of: path)]
        guard !isRootWorkspace(path) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let activeCloudPermit: ICloudImportPermit?
        if isInICloudWorkspace(path) {
            let resolved = try cloudPermit ?? iCloudImportPermit()
            guard resolved.isCurrent, canUseICloudImportGeneration(resolved.generation) else {
                throw FileImportIssue.destinationChanged
            }
            activeCloudPermit = resolved
        } else {
            activeCloudPermit = nil
        }
        try await ensureSubtreeDownloaded(under: path)
        guard activeCloudPermit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
        guard let srcURL = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
        let parentURL = srcURL.deletingLastPathComponent()
        let isDir = isFolder(path)
        let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
        let base = isDir ? "\(srcURL.lastPathComponent)副本" : "\(srcURL.deletingPathExtension().lastPathComponent)副本"
        let dstName = Self.uniqueFileName(in: parentURL, base: base, ext: ext)
        let dstURL = parentURL.appending(path: dstName)
        try await copyDownloaded(path, from: srcURL, to: dstURL, readingOptions: []) { activeCloudPermit?.isCurrent != false }
        await rescan(touching: touched)
        let parent = WorkspacePath.parent(of: path)
        if parent.isEmpty {
            return WorkspacePath.isICloudContainerPath(path)
                ? WorkspacePath.iCloudLogicalRoot(forFolderName: dstName)
                : dstName
        }
        return currentPath("\(parent)/\(dstName)", since: names)
    }

    // MARK: - 移到本地或 iCloud 的根目录

    /// 将文稿或子文件夹移动到专属 iCloud 容器根目录（平铺模式：文稿直接生成 `iCloud:<文件名>`，禁止移入含 `.git` 的文件夹）。
    func moveToICloudDocumentsRoot(paths: [String], cloudPermit: ICloudImportPermit? = nil) async throws -> MoveResult {
        let names = folderNames()
        let touched: Set<IndexPart> = Set(paths.map(indexPart(of:)) + [.iCloud])
        let permit = try cloudPermit ?? iCloudImportPermit()
        guard permit.isCurrent, canUseICloudImportGeneration(permit.generation) else {
            throw FileImportIssue.destinationChanged
        }
        let destURL = permit.root
        for path in paths where isFolder(path) {
            if let url = urlByLogicalPath[path], Self.containsGitDirectory(at: url) {
                throw GitMoveIntoICloudNotAllowedError.containsGitRepository(url.lastPathComponent)
            }
        }
        var movedURLs: [(oldPath: String, targetURL: URL, isDir: Bool)] = []
        var failure: Error?
        let excludedDirNames = Self.reservedRootFolderNames
        let permitsMove: @Sendable () -> Bool = { permit.isCurrent }

        return try await withSuppressedDiff(prefixes: paths) {
            for path in paths {
                guard !isRootWorkspace(path), urlByLogicalPath[path] != nil else { continue }
                let isDir = isFolder(path)
                do {
                    guard permitsMove() else { throw FileImportIssue.destinationChanged }
                    try await ensureSubtreeDownloaded(under: path)
                    guard permitsMove() else { throw FileImportIssue.destinationChanged }
                    guard let srcURL = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
                    if isDir, Self.containsGitDirectory(at: srcURL) {
                        throw GitMoveIntoICloudNotAllowedError.containsGitRepository(srcURL.lastPathComponent)
                    }
                    let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
                    let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
                    let targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext, excluding: excludedDirNames)
                    let targetURL = destURL.appending(path: targetName)
                    try await downloadingLateArrivals(in: path) {
                        try await sessionFiles.move(from: srcURL, to: targetURL, isCurrent: permitsMove)
                    }
                    movedURLs.append((path, targetURL, isDir))
                } catch {
                    failure = error
                    break
                }
            }

            var mapping: [String: String] = [:]
            if !movedURLs.isEmpty {
                await rescan(touching: touched)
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
            let result = MoveResult(mapping: mapping, conflicts: [], replacedPaths: []).mapPaths { currentPath($0, since: names) }
            if let failure {
                if !mapping.isEmpty {
                    throw PartialFileOperationError(completed: result, underlying: failure)
                }
                throw failure
            }
            return result
        }
    }

    /// 将文稿或子文件夹移动到本地工作区根目录（`Documents/`）。
    func moveToLocalDocumentsRoot(paths: [String], cloudPermit: ICloudImportPermit? = nil) async throws -> MoveResult {
        let names = folderNames()
        let touched: Set<IndexPart> = Set(paths.map(indexPart(of:)) + [.local])
        let sourceHasICloud = paths.contains { isInICloudWorkspace($0) }
        let activeCloudPermit: ICloudImportPermit?
        if sourceHasICloud {
            let resolved = try cloudPermit ?? iCloudImportPermit()
            guard resolved.isCurrent, canUseICloudImportGeneration(resolved.generation) else {
                throw FileImportIssue.destinationChanged
            }
            activeCloudPermit = resolved
        } else {
            activeCloudPermit = nil
        }
        let destURL = documentsDirectoryURL
        var movedURLs: [(oldPath: String, targetURL: URL, isDir: Bool)] = []
        var failure: Error?
        let excludedDirNames = Self.reservedRootFolderNames
        let permitsMove: @Sendable () -> Bool = { activeCloudPermit?.isCurrent != false }

        return try await withSuppressedDiff(prefixes: paths) {
            for path in paths {
                guard !isRootWorkspace(path), urlByLogicalPath[path] != nil else { continue }
                let isDir = isFolder(path)
                do {
                    guard permitsMove() else { throw FileImportIssue.destinationChanged }
                    try await ensureSubtreeDownloaded(under: path)
                    guard permitsMove() else { throw FileImportIssue.destinationChanged }
                    guard let srcURL = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
                    let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
                    let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
                    let targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext, excluding: excludedDirNames)
                    let targetURL = destURL.appending(path: targetName)
                    try await downloadingLateArrivals(in: path) {
                        try await sessionFiles.move(from: srcURL, to: targetURL, isCurrent: permitsMove)
                    }
                    movedURLs.append((path, targetURL, isDir))
                } catch {
                    failure = error
                    break
                }
            }

            var mapping: [String: String] = [:]
            if !movedURLs.isEmpty {
                await rescan(touching: touched)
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
            let result = MoveResult(mapping: mapping, conflicts: [], replacedPaths: []).mapPaths { currentPath($0, since: names) }
            if let failure {
                if !mapping.isEmpty {
                    throw PartialFileOperationError(completed: result, underlying: failure)
                }
                throw failure
            }
            return result
        }
    }
}
