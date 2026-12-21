// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WorkspaceStore 里和专属 iCloud 容器有关的部分（从 WorkspaceStore.swift 拆出，修复重构计划 3D）：
//   · 一个地址是不是自家容器里的、是不是别的云盘上的，容器里的默认文件夹「斟酌笔记」（用户选了才建），关掉开关前回收本机副本；
//   · 文件和文件夹的同步状态、能不能下载、是不是只在云端（只读查询）；
//   · 整个文件夹的批量下载。
// 容器状态（`iCloudState`）和文件的同步状态（`iCloudItems`，`MarkdownCore.ICloudItemStatusTable`）存在核心文件里，
// 由那边「iCloud 容器状态与按需下载」一节的方法改；这个文件只读它们。

import Foundation
import MarkdownCore

extension WorkspaceStore {
    // MARK: - 专属 iCloud 容器：地址判断、默认文件夹与回收

    /// 判断路径是否指向 App 自己的专属 iCloud 容器（即便当前未加载、冻结或关闭了开关也能准确识别）。
    func isOwnICloudContainerURL(_ url: URL) -> Bool {
        let logicalURL = ICloudPlaceholder.logicalURL(fromDiskURL: url)
        let canonical = canonicalURL(logicalURL)
        let containerID = Bundle.main.bundleIdentifier.map { "iCloud.\($0)" } ?? ICloudSyncService.officialContainerIdentifier
        let knownRoot = iCloudDocumentsDirectoryURL ?? lastKnownICloudDocumentsDirectoryURL
        let appRootCanonical = knownRoot.map { canonicalURL($0).path }
        return ICloudWorkspaceRules.isOwnICloudContainerPath(
            canonical.path,
            containerIdentifier: containerID,
            appICloudDocumentsPath: appRootCanonical
        ) || ICloudWorkspaceRules.isOwnICloudContainerPath(
            url.path,
            containerIdentifier: containerID,
            appICloudDocumentsPath: knownRoot?.path
        )
    }

    /// 判断路径是否指向 App 专属 iCloud 容器之外的外部云盘文件夹或文件（含外部 iCloud、Dropbox、OneDrive 等）。
    func isExternalICloudURL(_ url: URL) -> Bool {
        if isOwnICloudContainerURL(url) {
            return false
        }
        let logicalURL = ICloudPlaceholder.logicalURL(fromDiskURL: url)
        let canonical = canonicalURL(logicalURL)
        if ICloudPlaceholder.realFileName(fromPlaceholderName: url.lastPathComponent) != nil {
            return true
        }
        let fm = FileManager.default
        let isUbiquitous = fm.isUbiquitousItem(at: url)
            || fm.isUbiquitousItem(at: logicalURL)
            || ((try? url.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true)
            || ((try? logicalURL.resourceValues(forKeys: [.isUbiquitousItemKey]))?.isUbiquitousItem == true)
        let containerID = Bundle.main.bundleIdentifier.map { "iCloud.\($0)" } ?? ICloudSyncService.officialContainerIdentifier
        let knownRoot = iCloudDocumentsDirectoryURL ?? lastKnownICloudDocumentsDirectoryURL
        let appRootCanonical = knownRoot.map { canonicalURL($0).path }
        return ICloudWorkspaceRules.isExternalICloudPath(
            canonical.path,
            isUbiquitous: isUbiquitous,
            appICloudDocumentsPath: appRootCanonical,
            ownContainerIdentifier: containerID
        )
            || ICloudWorkspaceRules.isExternalICloudPath(
                url.path,
                isUbiquitous: isUbiquitous,
                appICloudDocumentsPath: knownRoot?.path,
                ownContainerIdentifier: containerID
            )
    }

    var iCloudBuiltInRootURL: URL? {
        iCloudDocumentsDirectoryURL?.appending(path: Self.defaultWorkspaceName, directoryHint: .isDirectory)
    }

    /// 专属 iCloud 容器里的默认工作区「斟酌笔记」（`iCloud Documents/斟酌笔记`）当前在磁盘上存在。
    var hasICloudDefaultWorkspace: Bool {
        guard let root = iCloudBuiltInRootURL else { return false }
        let values = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    /// 容器的 `Documents/` 里已经有叫「斟酌笔记」的项目：和新建时一样判重（不区分大小写，算上没下载的 `.icloud` 占位符）。
    /// 打开「使用iCloud云盘」以后据此决定问不问（修复重构计划 3E-6 第 5 件）。在后台线程上看磁盘。
    func hasICloudDefaultWorkspaceEntry(in iCloudDocs: URL) async -> Bool {
        let defaultName = Self.defaultWorkspaceName
        return await Task.detached(priority: .userInitiated) {
            Self.conflictingEntryName(in: iCloudDocs, matching: defaultName) != nil
        }.value
    }

    /// 在容器里新建默认文件夹「斟酌笔记」：只在用户打开「使用iCloud云盘」时、提示框里选了「新建“斟酌笔记”」才调
    /// （修复重构计划 3E-6 第 5 件，作者 2026-12-16 定；原来是容器接好时 App 自己猜着建）。
    /// 已同步到本机的文件夹直接使用。同名文件、占位符及协调失败要交回界面，不能静默吞掉。
    func ensureICloudDefaultWorkspaceSeeded(at iCloudDocs: URL, generation: UUID) async throws {
        let fence = iCloudImportFence
        let account = cloudAccountCheck?()
        let isCurrent: @Sendable () -> Bool = { account?.isCurrent != false && fence.generation == generation }
        let target = iCloudDocs.appending(path: Self.defaultWorkspaceName, directoryHint: .isDirectory)
        do {
            try await Task.detached(priority: .userInitiated) {
                guard isCurrent() else { throw CancellationError() }
                try FileManager.default.createDirectory(at: iCloudDocs, withIntermediateDirectories: true)
            }.value
            try await Self.coordinatedCreateDirectory(at: target, isCurrent: isCurrent)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            if hasICloudDefaultWorkspace { return }
            throw DefaultFolderError.occupied
        } catch {
            throw DefaultFolderError.creationFailed
        }
    }

    private nonisolated enum DefaultFolderError: LocalizedError {
        case occupied, creationFailed

        var errorDescription: String? {
            switch self {
            case .occupied: "iCloud云盘中已有名为“斟酌笔记”的项目，请检查该项目后重试。"
            case .creationFailed: "无法在iCloud云盘中新建“斟酌笔记”，请检查网络连接、写入权限和可用空间后重试。"
            }
        }
    }

    func evictLocalICloudCopies(explicitDirectory: URL? = nil) async {
        guard let iCloudDocs = explicitDirectory ?? iCloudDocumentsDirectoryURL else { return }
        let evictor = evictICloudDirectory
        await Task.detached(priority: .userInitiated) {
            evictor(iCloudDocs)
        }.value
    }

    // MARK: - 同步状态的查询

    /// 合并磁盘扫描、实时元数据查询与活跃下载任务得出的完整可用性（普通本地文件直接 O(1) 返回 `.localCurrent`）。
    /// 文件夹给的是它下面各级文件的汇总。
    func availability(for logicalPath: String) -> ICloudItemAvailability {
        if isFolder(logicalPath) {
            return iCloudItems.folderAvailability(for: logicalPath)
        }
        return fileAvailability(for: logicalPath)
    }

    /// 同上，已经知道是文件的时候用，省掉一次「是不是文件夹」。
    func fileAvailability(for logicalPath: String) -> ICloudItemAvailability {
        iCloudItems.fileAvailability(for: logicalPath)
    }

    /// 合并磁盘扫描、实时元数据与活跃下载得出的展示状态（支持文件与文件夹，O(1) 查询）。
    func syncStatus(for logicalPath: String) -> ICloudItemSyncStatus {
        availability(for: logicalPath).syncStatus
    }

    /// 该文件或文件夹是否支持长按「立即下载」（含未下载、云端有更新、上次下载出错或文件夹含未下载子项）。
    func canRequestDownload(for logicalPath: String) -> Bool {
        availability(for: logicalPath).canRequestDownload
    }

    /// 若文件正在下载且系统上报了有效进度（0...1），返回进度值；否则返回 nil。
    func downloadProgress(for logicalPath: String) -> Double? {
        guard !isFolder(logicalPath) else { return nil }
        return fileAvailability(for: logicalPath).downloadProgress
    }

    /// 若文件在磁盘上仍是 `.文件名.icloud` 占位符，返回该占位符 URL；否则返回 nil。
    func placeholderURL(for logicalPath: String) -> URL? {
        iCloudItems.placeholderURL(for: logicalPath)
    }

    /// 磁盘上实际存在的 URL（未下载占位符文件优先返回 `.icloud` 占位符 URL，供直接删除等操作）。
    func diskURL(for logicalPath: String) -> URL? {
        iCloudItems.placeholderURL(for: logicalPath) ?? urlByLogicalPath[logicalPath]
    }

    /// 该文件当前是否仅存在于云端（含正在下载中或上次下载出错但仍缺本地内容的 dataless / `.icloud` 文件）。
    func isCloudOnlyFile(_ logicalPath: String) -> Bool {
        guard !isFolder(logicalPath) else { return false }
        if iCloudItems.placeholderURL(for: logicalPath) != nil { return true }
        return fileAvailability(for: logicalPath).isMissingLocalContent
    }

    /// 判断路径是否位于专属 iCloud 工作区。
    func isInICloudWorkspace(_ logicalPath: String) -> Bool {
        if WorkspacePath.isICloudContainerPath(logicalPath) { return true }
        let wsName = WorkspacePath.workspace(of: logicalPath)
        return workspace(named: wsName)?.isICloud == true
    }

    /// 启动阶段专属 iCloud 容器仍在异步解析时，判断某条历史路径是否属于专属 iCloud 容器（防止过早清理最近项目、标签页）。
    func isPossiblyPendingICloudPath(_ logicalPath: String) -> Bool {
        isICloudContainerLoading && !isICloudFrozen && WorkspacePath.isICloudContainerPath(logicalPath)
    }

    /// iCloud 处于整块冻结态时，保留并灰显历史 iCloud 路径（不清空最近项目、个人收藏和标签页）。
    func isFrozenICloudPath(_ logicalPath: String) -> Bool {
        isICloudFrozen && WorkspacePath.isICloudContainerPath(logicalPath)
    }

    /// 判断新建或导入目的地是否指向专属 iCloud 容器。
    func isICloudDestination(_ destination: CreateItemDestination) -> Bool {
        switch destination {
        case .iCloudDocumentsRoot, .iCloudBuiltIn: true
        case .folder(let path): isInICloudWorkspace(path)
        case .appDocumentsRoot, .builtIn: false
        }
    }

    /// 重载冻结的 iCloud 会话时，在已恢复的容器目录里解析该逻辑路径对应的真实文件状态：
    /// 区分已就位、确认缺失、占位符下载失败/暂不可读与代次过期，下载经 `inFlightDownloads` 随代次取消。
    func resolveReloadTarget(
        for logicalPath: String,
        in iCloudDocs: URL,
        expectedGeneration: UUID
    ) async -> DocumentSessionCore.FrozenReloadTarget {
        guard !Task.isCancelled, isCurrentICloudImportGeneration(expectedGeneration) else { return .stale }
        guard WorkspacePath.isICloudContainerPath(logicalPath) else { return .confirmedMissing }
        let relative = WorkspacePath.stripScopePrefix(logicalPath)
        guard !relative.isEmpty else { return .confirmedMissing }
        let candidate = iCloudDocs.appending(path: relative)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: candidate.path, isDirectory: &isDir) {
            if isDir.boolValue { return .confirmedMissing }
            if !ICloudSyncService.diskAvailability(forLogicalURL: candidate).isMissingLocalContent {
                return .ready(candidate)
            }
            // dataless 文件：走统一去重下载，失败或超时不得当成已删。
            do {
                _ = try await downloadForFrozenReload(
                    path: logicalPath, logicalURL: candidate, placeholderURL: nil, expectedGeneration: expectedGeneration
                )
            } catch {
                if Task.isCancelled || !isCurrentICloudImportGeneration(expectedGeneration) { return .stale }
                if let dl = error as? ICloudDownloadError, case .cancelled = dl { return .stale }
                return .temporarilyUnavailable
            }
            guard !Task.isCancelled, isCurrentICloudImportGeneration(expectedGeneration) else { return .stale }
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue {
                return .ready(candidate)
            }
            return .temporarilyUnavailable
        }
        let placeholder = ICloudPlaceholder.placeholderURL(forRealURL: candidate)
        if fm.fileExists(atPath: placeholder.path),
           (try? ICloudSyncService.freshURL(placeholder).resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true
        {
            do {
                _ = try await downloadForFrozenReload(
                    path: logicalPath, logicalURL: candidate, placeholderURL: placeholder, expectedGeneration: expectedGeneration
                )
            } catch {
                if Task.isCancelled || !isCurrentICloudImportGeneration(expectedGeneration) { return .stale }
                if let dl = error as? ICloudDownloadError, case .cancelled = dl { return .stale }
                return .temporarilyUnavailable
            }
            guard !Task.isCancelled, isCurrentICloudImportGeneration(expectedGeneration) else { return .stale }
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue {
                return .ready(candidate)
            }
            return .temporarilyUnavailable
        }
        guard isCurrentICloudImportGeneration(expectedGeneration) else { return .stale }
        var rootIsDir: ObjCBool = false
        guard fm.fileExists(atPath: iCloudDocs.path, isDirectory: &rootIsDir), rootIsDir.boolValue else {
            return .temporarilyUnavailable
        }
        // fileExists为false也可能是子目录没有访问权。正文和占位符都明确不存在才按删除处理。
        for item in [candidate, placeholder] {
            do {
                _ = try fm.attributesOfItem(atPath: item.path)
                return .temporarilyUnavailable
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                continue
            } catch let error as POSIXError where error.code == .ENOENT {
                continue
            } catch {
                return .temporarilyUnavailable
            }
        }
        return .confirmedMissing
    }

    /// iCloud 容器接好了，文件索引里却还没有它的内容：`updateICloudState` 先换状态、再等扫描，接好以后的第一轮扫描还没套上。
    /// 这一小段里容器里的文件在索引里都查不到，不能当成找不到（起始页的收藏不先闪一下灰，修复重构计划 3E-6 第 4 件）。
    var isAwaitingICloudIndex: Bool {
        guard !isICloudFrozen, let docs = iCloudDocumentsDirectoryURL else { return false }
        return indexedICloudDocumentsURL != docs
    }

    /// 专属 iCloud 容器当前平铺根工作区的名称映射表（供跨设备同步个人收藏；根散文件由 `ICloudFavoriteCodec` 直接按 `iCloud:<文件名>` 编解码）。
    func iCloudRootMappings() -> [ICloudRootMapping] {
        workspaces.compactMap { ws in
            guard ws.origin == .iCloudDocumentsFolder, let url = ws.rootURL else { return nil }
            return ICloudRootMapping(workspaceName: ws.name, relativeRoot: url.lastPathComponent)
        }
    }

    // MARK: - 批量下载

    /// 返回指定路径（文件或文件夹）下所有可发起「立即下载」的文件列表。
    func downloadableFiles(under path: String) -> [String] {
        if isFolder(path) {
            let prefix = path + "/"
            return files.filter { child in
                guard child.hasPrefix(prefix) else { return false }
                let avail = fileAvailability(for: child)
                return avail.canRequestDownload || avail.isMissingLocalContent
            }.sorted()
        }
        let avail = fileAvailability(for: path)
        if avail.canRequestDownload || avail.isMissingLocalContent {
            return [path]
        }
        return []
    }

    /// 供「立即下载」菜单项调用：支持单个文件或整个文件夹有限并发下载未下载与有更新的子项，全部完成后统一重扫一次。
    @discardableResult
    func downloadICloudItems(under path: String) async throws -> Int {
        let targets = downloadableFiles(under: path)
        guard !targets.isEmpty else { return 0 }
        try await downloadPathsConcurrently(targets, waitForCurrent: true)
        await rescanAllWorkspacesAsync()
        return targets.count
    }

    /// 若 `path` 是文件夹且内部含未下载的云端文件，先按需并发下载到位（防止移动/拷贝文件夹把 `.icloud` 占位符当隐藏文件带走）。
    func ensureSubtreeDownloaded(under path: String) async throws {
        if isFolder(path) {
            let prefix = path + "/"
            let cloudDescendants = files.filter { $0.hasPrefix(prefix) && isCloudOnlyFile($0) }.sorted()
            guard !cloudDescendants.isEmpty else { return }
            try await downloadPathsConcurrently(cloudDescendants, waitForCurrent: false)
            await rescanAllWorkspacesAsync()
        } else if isCloudOnlyFile(path) {
            _ = try await ensureDownloaded(path: path)
        }
    }

    private func downloadPathsConcurrently(_ paths: [String], waitForCurrent: Bool, maxConcurrency: Int = 4) async throws {
        let store = self
        try await withThrowingTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            let initial = min(maxConcurrency, paths.count)
            for _ in 0..<initial {
                let target = paths[nextIndex]
                nextIndex += 1
                group.addTask {
                    _ = try await store.ensureDownloaded(path: target, waitForCurrent: waitForCurrent, rescanOnComplete: false)
                }
            }
            while try await group.next() != nil {
                if nextIndex < paths.count {
                    let target = paths[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        _ = try await store.ensureDownloaded(path: target, waitForCurrent: waitForCurrent, rescanOnComplete: false)
                    }
                }
            }
        }
    }
}
