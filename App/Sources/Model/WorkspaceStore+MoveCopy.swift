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
            if WorkspacePath.isDotName(name) {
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
        else { throw FileImportIssue.iCloudUnavailable }
        let account = cloudAccountCheck?()
        guard account?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
        return ICloudImportPermit(account: account, fence: iCloudImportFence, generation: generation, root: root, rootIdentity: identity)
    }

    /// 文件操作碰到 iCloud 时凭的许可，点按的时候签。不碰 iCloud 的为 nil，碰到又签不出的抛错。
    func iCloudImportPermit(touching paths: [WorkspacePath]) throws -> ICloudImportPermit? {
        paths.contains(where: \.isInICloud) ? try iCloudImportPermit() : nil
    }

    /// 碰到 iCloud 的操作要带着点按时签的许可来，还作数才往下做。没带的不在这里补签：补签认的是此刻的账号，旧请求就写进新账号了。
    static func checkPermit(_ permit: ICloudImportPermit?, touching paths: [WorkspacePath]) throws {
        guard permit?.isCurrent ?? !paths.contains(where: \.isInICloud) else { throw FileImportIssue.iCloudUnavailable }
    }

    /// 做一步要等的事。等的时候冻结、换了号，索引会空掉，下载会报成取消：不管这一步报了什么，都说是 iCloud 的缘故。
    /// 只包还没改磁盘的步骤：改完了再说不行，做成的那一项就没人知道了。
    static func whilePermitted<T>(_ permit: ICloudImportPermit?, _ step: () async throws -> T) async throws -> T {
        do {
            let result = try await step()
            guard permit?.isCurrent == false else { return result }
        } catch {
            guard permit?.isCurrent == false else { throw error }
        }
        throw FileImportIssue.iCloudUnavailable
    }

    func importDestinationSnapshot(_ destination: WorkspacePath) throws -> ImportDestinationSnapshot {
        guard let folder = creationFolderURL(destination) else { throw CocoaError(.fileNoSuchFile) }
        let folderIdentity = ImportDiskIdentity(at: folder)
        let cloud = try iCloudImportPermit(touching: [destination])
        if let cloud {
            guard stage(of: .iCloud) != .waiting, folderIdentity != nil, Self.isSameOrDescendant(folder, of: cloud.root)
            else { throw FileImportIssue.iCloudUnavailable }
        }
        return ImportDestinationSnapshot(
            destination: destination, folder: folder, folderIdentity: folderIdentity,
            cloud: cloud, excludedNames: destination.names.isEmpty ? Self.reservedRootFolderNames : []
        )
    }

    /// 可等待下载，但不能在等待后改用另一套目标，也不跟随被替换的收件箱路径。
    func copyItemForImport(
        from source: URL, sourceCloud: ICloudImportPermit?, into target: ImportDestinationSnapshot,
        inbox: InboxDelivery? = nil, allowReuseExisting: Bool = false
    ) async throws -> ImportedDiskItem {
        guard sourceCloud?.isCurrent != false, target.cloud?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
        let access = SecurityScopedFileAccess(source)
        defer { withExtendedLifetime(access) {} }
        let isPlaceholder = ICloudPlaceholder.realFileName(fromPlaceholderName: source.lastPathComponent) != nil
        let logicalSource = ICloudPlaceholder.logicalURL(fromDiskURL: source)
        let values = isPlaceholder ? nil : (try? source.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]))
        let isDirectory = !isPlaceholder && values?.isDirectory == true && values?.isPackage != true
        if isDirectory && Self.isSameOrDescendant(target.folder, of: source) {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        if isDirectory && target.cloud != nil { try await Self.rejectGitRepositories(in: [source]) }
        var copySource = source
        if isPlaceholder || (!isDirectory && ICloudSyncService.diskAvailability(forLogicalURL: logicalSource).isMissingLocalContent) {
            copySource = try await downloadUbiquitousItem(logicalSource, isPlaceholder ? source : nil, false)
        }
        var downloaded: Set<URL> = []
        while true {
            // 等完下载再取，尽量贴近协调复制时的会话状态。
            let unsavedNames: Set<String> = allowReuseExisting
                ? Set(unsavedDocumentPaths().compactMap { path in
                    let name = path.name
                    return target.destination == path.container ? name : nil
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
                    guard sourceCloud?.isCurrent != false, target.cloud?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
                    guard downloaded.insert(file.logicalURL).inserted else { throw pending.stillMissing(file) }
                    _ = try await downloadUbiquitousItem(file.logicalURL, file.placeholderURL, false)
                }
            }
        }
    }

    /// 查到同名索引还不够：必须是这次协调复制实际创建的文件。绝不使用换号后另一个容器的同名稿。
    func verifiedImportedPath(_ item: ImportedDiskItem, in target: ImportDestinationSnapshot) -> WorkspacePath? {
        guard item.sourceCloud?.isCurrent != false, target.cloud?.isCurrent != false else { return nil }
        if let permit = target.cloud, indexedICloudDocumentsURL != permit.root { return nil }
        let path = target.destination.appending(item.url.lastPathComponent)
        guard let indexedURL = url(for: path), let identity = item.identity,
              ICloudSyncService.normalizedPathKey(for: indexedURL) == ICloudSyncService.normalizedPathKey(for: item.url),
              ImportDiskIdentity(at: indexedURL) == identity
        else { return nil }
        return path
    }

    /// 选好的几项。来自自家容器的，选中时就签好许可：等的时候换了号，不能接着读新账号里同名的。
    func importSources(_ urls: [URL]) throws -> [(url: URL, cloud: ICloudImportPermit?)] {
        try urls.map { ($0, isOwnICloudContainerURL($0) ? try iCloudImportPermit() : nil) }
    }

    /// 来源（`importSources`）和目标（`importDestinationSnapshot`）都是选的时候定下的，许可带在里面，不重签。
    func importItems(
        from sources: [(url: URL, cloud: ICloudImportPermit?)], into target: ImportDestinationSnapshot
    ) async throws -> [WorkspacePath] {
        try Self.checkPermit(target.cloud, touching: [target.destination])
        let touched: Set<IndexPart> = [indexPart(of: target.destination)]
        guard target.permitsWrite(at: target.folder) else {
            throw FileImportIssue.destinationChanged
        }
        var copied: [ImportedDiskItem] = []
        var failure: (any Error)?
        for (source, sourceCloud) in sources {
            FileOperation.current?.beginItem()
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

    // MARK: - 移动与拷贝

    /// 等完关稿、下载和同批前几项后逐个核对。目标已空缺时调用方直接走普通移动或拷贝。
    private static func recheckedPolicy(
        _ policy: MoveConflictPolicy, for path: WorkspacePath, existing: ExistingEntry, confirmed: [WorkspacePath: ImportDiskIdentity]?
    ) -> MoveConflictPolicy {
        guard policy == .replace, let confirmed else { return policy }
        guard let expected = confirmed[path], existing.identity == expected else { return .ask }
        return .replace
    }

    /// 选了「替换」时会被换掉的那几项，动手以前要先关掉它们的文稿。
    func replacementTargets(_ paths: [WorkspacePath], in dest: WorkspacePath, policy: MoveConflictPolicy) async -> [WorkspacePath] {
        guard policy == .replace, let folder = urlByLogicalPath[dest] else { return [] }
        let names = paths.map { diskName(for: $0) }
        return await FileCoordination.offPool {
            names.map { name in dest.appending(Self.conflictingEntryName(in: folder, matching: name) ?? name) }
        }
    }

    private func rejectGitRepositories(in paths: [WorkspacePath]) async throws {
        try await Self.rejectGitRepositories(in: paths.filter(isFolder).compactMap { urlByLogicalPath[$0] })
    }

    /// 批量移入/拷入前的同批重名预检（不区分大小写），防止 `[A/readme.md, B/README.md]` 选「替换」时连锁把同批前一项移进废纸篓。
    private func validateNoIntraBatchCollisions(in paths: [WorkspacePath], conflictPolicy: MoveConflictPolicy) throws {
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

    /// 动手以前把内容下载齐，交回它的地址。索引里没有的为 nil。
    private func downloadedURL(of path: WorkspacePath) async throws -> URL? {
        guard urlByLogicalPath[path] != nil else { return nil }
        try await ensureSubtreeDownloaded(under: path)
        guard let url = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
        return url
    }

    /// 移动、拷贝里的一项：下载齐，看目标文件夹里有没有重名的。索引里没有的为 nil，跳过去。
    private func prepareTransfer(
        of path: WorkspacePath, into folder: URL, cloudPermit: ICloudImportPermit?
    ) async throws -> (source: URL, existing: ExistingEntry?)? {
        try await Self.whilePermitted(cloudPermit) {
            guard let source = try await downloadedURL(of: path) else { return nil }
            return (source, await Self.findEntry(in: folder, matching: source.lastPathComponent, source: source))
        }
    }

    func move(
        paths: [WorkspacePath], toFolder destFolder: WorkspacePath, conflictPolicy: MoveConflictPolicy = .ask,
        confirmedTargets: [WorkspacePath: ImportDiskIdentity]? = nil, cloudPermit: ICloudImportPermit?
    ) async throws -> MoveResult {
        try Self.checkPermit(cloudPermit, touching: paths + [destFolder])
        let touched: Set<IndexPart> = Set((paths + [destFolder]).map(indexPart(of:)))
        guard let destURL = urlByLogicalPath[destFolder] else {
            throw CocoaError(.fileNoSuchFile)
        }
        try validateNoIntraBatchCollisions(in: paths, conflictPolicy: conflictPolicy)
        if destFolder.isInICloud { try await rejectGitRepositories(in: paths) }
        var mapping: [WorkspacePath: WorkspacePath] = [:]
        var conflicts: [MoveConflict] = []
        var replacedPaths: [WorkspacePath] = []
        let replaced = await replacementTargets(paths, in: destFolder, policy: conflictPolicy)
        let moveTransfer: (WorkspacePath, URL, URL) async throws -> Void = { [self] path, src, dst in
            try await downloadingLateArrivals(in: path, cloudPermit: cloudPermit) {
                try await sessionFiles.move(from: src, to: dst) { cloudPermit?.isCurrent != false }
            }
        }

        return try await withSuppressedDiff(prefixes: paths + replaced) {
            for path in paths {
                FileOperation.current?.beginItem()
                guard !isRootWorkspace(path), destFolder != path, !destFolder.isDescendant(of: path) else { continue }
                let item: (source: URL, existing: ExistingEntry?)?
                do {
                    item = try await prepareTransfer(of: path, into: destURL, cloudPermit: cloudPermit)
                } catch {
                    throw await stopBatch(after: error, mapping: mapping, replacedPaths: replacedPaths, touched: touched)
                }
                guard let (srcURL, existing) = item, existing?.isSource != true else { continue }
                let name = srcURL.lastPathComponent
                let targetURL = destURL.appending(path: name)
                let conflictTargetPath = destFolder.appending(existing?.name ?? name)
                do {
                    if let existing {
                        let policy = Self.recheckedPolicy(conflictPolicy, for: conflictTargetPath, existing: existing, confirmed: confirmedTargets)
                        switch policy {
                        case .ask:
                            conflicts.append(MoveConflict(
                                sourcePath: path,
                                destinationFolder: destFolder,
                                existingPath: conflictTargetPath, existingIdentity: existing.identity
                            ))
                            continue
                        case .skip:
                            continue
                        case .replace:
                            try await replaceItem(
                                existing: existing.url, confirmed: confirmedTargets?[conflictTargetPath],
                                existingDisplayName: existing.name,
                                destination: targetURL,
                                from: srcURL,
                                cloudPermit: cloudPermit
                            ) { try await moveTransfer(path, $0, $1) }
                            replacedPaths.append(conflictTargetPath)
                            mapping[path] = destFolder.appending(name)
                        case .keepBoth:
                            let isDir = isFolder(path)
                            let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
                            let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
                            let uniqueName = await Self.findUniqueFileName(in: destURL, base: stem, ext: ext)
                            let uniqueTarget = destURL.appending(path: uniqueName)
                            try await moveTransfer(path, srcURL, uniqueTarget)
                            mapping[path] = destFolder.appending(uniqueName)
                        }
                    } else {
                        try await moveTransfer(path, srcURL, targetURL)
                        mapping[path] = destFolder.appending(name)
                    }
                } catch {
                    throw await stopBatch(
                        after: error, mapping: mapping, replacedPaths: replacedPaths, target: conflictTargetPath, touched: touched
                    )
                }
            }
            return try await finishBatch(
                MoveResult(mapping: mapping, conflicts: conflicts, replacedPaths: replacedPaths), touched: touched, cloudPermit: cloudPermit
            )
        }
    }

    /// 一批做完了，重新扫描。剩下的同名冲突交回去问；扫的时候冻结、换了号的不问了：回答的时候，签的已经是另一个账号的许可。
    private func finishBatch(_ result: MoveResult, touched: Set<IndexPart>, cloudPermit: ICloudImportPermit?) async throws -> MoveResult {
        if !result.mapping.isEmpty { await rescan(touching: touched) }
        guard !result.conflicts.isEmpty, cloudPermit?.isCurrent == false else { return result }
        throw PartialFileOperationError(
            completed: MoveResult(mapping: result.mapping, conflicts: [], replacedPaths: result.replacedPaths), underlying: FileImportIssue.iCloudUnavailable
        )
    }

    /// 一批移动或拷贝中途出错：重新扫描，把做完的部分随错误交回。没交回的同名冲突不再询问，整批到此为止。
    /// 原件已移到「最近删除」、新的却没放进去时，原件也算被替换掉了，它的标签页要关。
    private func stopBatch(
        after error: Error, mapping: [WorkspacePath: WorkspacePath], replacedPaths: [WorkspacePath], target: WorkspacePath? = nil, touched: Set<IndexPart>
    ) async -> PartialFileOperationError<MoveResult> {
        var replaced = replacedPaths
        if let target, let replacement = error as? ReplacementError, case .transferFailed = replacement {
            replaced.append(target)
        }
        await rescan(touching: touched)
        return PartialFileOperationError(
            completed: MoveResult(mapping: mapping, conflicts: [], replacedPaths: replaced),
            underlying: error
        )
    }

    /// 「在此处粘贴」拷贝过来的项目：同名时和移动一样先问（替换、保留两者、跳过），不再一律自动改名。
    /// 返回的 mapping 是原路径到新路径；粘贴回原文件夹时按「复制」处理，自动起一个不重名的名字。
    func copy(
        paths: [WorkspacePath], toFolder destFolder: WorkspacePath, conflictPolicy: MoveConflictPolicy,
        confirmedTargets: [WorkspacePath: ImportDiskIdentity]? = nil, cloudPermit: ICloudImportPermit?
    ) async throws -> MoveResult {
        try Self.checkPermit(cloudPermit, touching: paths + [destFolder])
        let touched: Set<IndexPart> = Set((paths + [destFolder]).map(indexPart(of:)))
        guard let destURL = urlByLogicalPath[destFolder] else {
            throw CocoaError(.fileNoSuchFile)
        }
        try validateNoIntraBatchCollisions(in: paths, conflictPolicy: conflictPolicy)
        if destFolder.isInICloud { try await rejectGitRepositories(in: paths) }
        var mapping: [WorkspacePath: WorkspacePath] = [:]
        var conflicts: [MoveConflict] = []
        var replacedPaths: [WorkspacePath] = []
        let targets = await replacementTargets(paths, in: destFolder, policy: conflictPolicy)
        return try await withSuppressedDiff(prefixes: targets) {
            for path in paths {
                FileOperation.current?.beginItem()
                guard destFolder != path, !destFolder.isDescendant(of: path) else { continue }
                let item: (source: URL, existing: ExistingEntry?)?
                do {
                    item = try await prepareTransfer(of: path, into: destURL, cloudPermit: cloudPermit)
                } catch {
                    throw await stopBatch(after: error, mapping: mapping, replacedPaths: replacedPaths, touched: touched)
                }
                guard let (srcURL, existing) = item else { continue }
                let isDir = isFolder(path)
                let name = srcURL.lastPathComponent
                let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
                let stem = isDir ? name : srcURL.deletingPathExtension().lastPathComponent
                var targetURL = destURL.appending(path: name)
                var targetName = name
                let conflictTargetPath = destFolder.appending(existing?.name ?? name)
                do {
                    if let existing {
                        let policy = Self.recheckedPolicy(conflictPolicy, for: conflictTargetPath, existing: existing, confirmed: confirmedTargets)
                        switch existing.isSource ? .keepBoth : policy {
                        case .ask:
                            conflicts.append(MoveConflict(
                                sourcePath: path,
                                destinationFolder: destFolder,
                                existingPath: conflictTargetPath, existingIdentity: existing.identity
                            ))
                            continue
                        case .skip:
                            continue
                        case .replace:
                            try await replaceItem(
                                existing: existing.url, confirmed: confirmedTargets?[conflictTargetPath],
                                existingDisplayName: existing.name,
                                destination: targetURL,
                                from: srcURL,
                                cloudPermit: cloudPermit
                            ) { [self] in try await copyDownloaded(path, from: $0, to: $1, cloudPermit: cloudPermit) }
                            replacedPaths.append(conflictTargetPath)
                            mapping[path] = destFolder.appending(name)
                            continue
                        case .keepBoth:
                            targetName = await Self.findUniqueFileName(in: destURL, base: stem, ext: ext)
                            targetURL = destURL.appending(path: targetName)
                        }
                    }
                    try await copyDownloaded(path, from: srcURL, to: targetURL, cloudPermit: cloudPermit)
                    mapping[path] = destFolder.appending(targetName)
                } catch {
                    throw await stopBatch(
                        after: error, mapping: mapping, replacedPaths: replacedPaths, target: conflictTargetPath, touched: touched
                    )
                }
            }
            return try await finishBatch(
                MoveResult(mapping: mapping, conflicts: conflicts, replacedPaths: replacedPaths), touched: touched, cloudPermit: cloudPermit
            )
        }
    }

    private func copyDownloaded(
        _ path: WorkspacePath, from source: URL, to destination: URL,
        readingOptions: NSFileCoordinator.ReadingOptions = .withoutChanges, cloudPermit: ICloudImportPermit?
    ) async throws {
        let isCloudFolder = isFolder(path) && path.isInICloud
        try await downloadingLateArrivals(in: path, cloudPermit: cloudPermit) {
            try await Self.copySavedItem(
                from: source, to: destination, readingOptions: readingOptions, requiringDownloads: isCloudFolder
            ) { cloudPermit?.isCurrent != false }
        }
    }

    /// 事先下载齐了，轮到的时候 iCloud 文件夹里又同步来没下载的：下载了再做一遍，不把占位符当成文稿带走。
    private func downloadingLateArrivals(
        in path: WorkspacePath, cloudPermit: ICloudImportPermit?, _ transfer: () async throws -> Void
    ) async throws {
        var seen: Set<URL> = []
        while true {
            do {
                return try await transfer()
            } catch let pending as CloudContentPending {
                for file in pending.files {
                    guard seen.insert(file.logicalURL).inserted else { throw pending.stillMissing(file) }
                }
                try await Self.whilePermitted(cloudPermit) {
                    await rescan(touching: [.iCloud])
                    try await ensureSubtreeDownloaded(under: path)
                }
            }
        }
    }

    /// 同名替换只允许移到「最近删除」。原件还在时绝不能继续移动或拷贝。
    private func replaceItem(
        existing: URL, confirmed: ImportDiskIdentity?,
        existingDisplayName: String,
        destination: URL,
        from source: URL,
        cloudPermit: ICloudImportPermit?,
        transfer: @escaping (URL, URL) async throws -> Void
    ) async throws {
        // 例如把 A/A 或 A/a 移到 A 的上一级，不能连来源一起移走。
        guard !Self.isSameOrDescendant(source, of: existing),
              !Self.isSameOrDescendant(source, of: destination)
        else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        // 新的放不进去，就不能先把原件移走
        guard cloudPermit?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
        do {
            guard let identity = confirmed ?? ImportDiskIdentity(at: existing) else {
                throw ReplacementError.cannotTrash(existingDisplayName)
            }
            try await moveToTrash(existing, target: DeleteTarget(
                url: existing, identity: identity, cloud: cloudPermit, savedByOriginal: nil
            ))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ReplacementError.cannotTrash(existingDisplayName)
        }
        do {
            // 原件已经在「最近删除」里了：这一步不跟着外层任务取消，不然原件没了，新的也没来
            try await Task { try await transfer(source, destination) }.value
        } catch {
            // 调用方（stopBatch）会重新扫描，并把原件当作已被替换交回界面。
            throw ReplacementError.transferFailed(existingDisplayName, error)
        }
    }

    func duplicate(path: WorkspacePath, cloudPermit: ICloudImportPermit?) async throws -> WorkspacePath {
        try Self.checkPermit(cloudPermit, touching: [path])
        let touched: Set<IndexPart> = [indexPart(of: path)]
        guard !isRootWorkspace(path) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        guard let srcURL = try await Self.whilePermitted(cloudPermit, { try await downloadedURL(of: path) }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let parentURL = srcURL.deletingLastPathComponent()
        let isDir = isFolder(path)
        let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
        let base = isDir ? "\(srcURL.lastPathComponent)副本" : "\(srcURL.deletingPathExtension().lastPathComponent)副本"
        let dstName = await Self.findUniqueFileName(in: parentURL, base: base, ext: ext)
        let dstURL = parentURL.appending(path: dstName)
        try await copyDownloaded(path, from: srcURL, to: dstURL, readingOptions: [], cloudPermit: cloudPermit)
        await rescan(touching: touched)
        return path.container.appending(dstName)
    }

    // MARK: - 移到本地或 iCloud 的根目录

    /// 将文稿或子文件夹移到 `section` 这一节的根目录，重名的取一个不重的。文稿直接放在根上，文件夹成了根文件夹；含 `.git` 的不能移进 iCloud。
    func move(
        paths: [WorkspacePath], toRootOf section: WorkspaceScope, cloudPermit: ICloudImportPermit?
    ) async throws -> MoveResult {
        try Self.checkPermit(cloudPermit, touching: paths + [WorkspacePath(section)])
        let touched: Set<IndexPart> = Set((paths + [WorkspacePath(section)]).map(indexPart(of:)))
        let destURL: URL
        switch section {
        case .local: destURL = documentsDirectoryURL
        case .iCloud:
            guard let root = cloudPermit?.root else { throw FileImportIssue.iCloudUnavailable }
            destURL = root
            try await rejectGitRepositories(in: paths)
        // 外部文件夹外面没有地方放
        case .external: throw CocoaError(.fileNoSuchFile)
        }
        var mapping: [WorkspacePath: WorkspacePath] = [:]
        var failure: Error?
        let excludedDirNames = Self.reservedRootFolderNames

        return try await withSuppressedDiff(prefixes: paths) {
            for path in paths {
                FileOperation.current?.beginItem()
                guard !isRootWorkspace(path) else { continue }
                let isDir = isFolder(path)
                do {
                    guard let srcURL = try await Self.whilePermitted(cloudPermit, { try await downloadedURL(of: path) }) else { continue }
                    let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
                    let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
                    let targetName = await Self.findUniqueFileName(in: destURL, base: stem, ext: ext, excluding: excludedDirNames)
                    let targetURL = destURL.appending(path: targetName)
                    try await downloadingLateArrivals(in: path, cloudPermit: cloudPermit) {
                        try await sessionFiles.move(from: srcURL, to: targetURL) { cloudPermit?.isCurrent != false }
                    }
                    mapping[path] = WorkspacePath(section, [targetName])
                } catch {
                    failure = error
                    break
                }
            }

            if !mapping.isEmpty { await rescan(touching: touched) }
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
}
