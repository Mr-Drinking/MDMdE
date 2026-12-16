// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WorkspaceStore 里和专属 iCloud 容器有关的部分（从 WorkspaceStore.swift 拆出，修复重构计划 3D）：
//   · 一个地址是不是自家容器里的、是不是别的云盘上的，容器里的默认文件夹「斟酌笔记」的首次初始化，关掉开关前回收本机副本；
//   · 文件和文件夹的同步状态、能不能下载、是不是只在云端（只读查询）；
//   · 整个文件夹的批量下载。
// 容器状态（`iCloudState`）和文件的同步状态（`iCloudItems`，`MarkdownCore.ICloudItemStatusTable`）存在核心文件里，
// 由那边「iCloud 容器状态与按需下载」一节的方法改；这个文件只读它们。

import Foundation
import MarkdownCore

extension WorkspaceStore {
    private static let iCloudSeededKey = "mdmde_didSeedICloudDefaultWorkspace_v1"

    // MARK: - 专属 iCloud 容器：地址判断、首次初始化与回收

    /// 判断路径是否指向 App 自己的专属 iCloud 容器（即便当前未加载或关闭了开关也能准确识别）。
    func isOwnICloudContainerURL(_ url: URL) -> Bool {
        let logicalURL = ICloudPlaceholder.logicalURL(fromDiskURL: url)
        let canonical = canonicalURL(logicalURL)
        let containerID = Bundle.main.bundleIdentifier.map { "iCloud.\($0)" } ?? ICloudSyncService.officialContainerIdentifier
        let appRootCanonical = iCloudDocumentsDirectoryURL.map { canonicalURL($0).path }
        return ICloudWorkspaceRules.isOwnICloudContainerPath(
            canonical.path,
            containerIdentifier: containerID,
            appICloudDocumentsPath: appRootCanonical
        ) || ICloudWorkspaceRules.isOwnICloudContainerPath(
            url.path,
            containerIdentifier: containerID,
            appICloudDocumentsPath: iCloudDocumentsDirectoryURL?.path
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
        let appRootCanonical = iCloudDocumentsDirectoryURL.map { canonicalURL($0).path }
        return ICloudWorkspaceRules.isExternalICloudPath(
            canonical.path,
            isUbiquitous: isUbiquitous,
            appICloudDocumentsPath: appRootCanonical,
            ownContainerIdentifier: containerID
        )
            || ICloudWorkspaceRules.isExternalICloudPath(
                url.path,
                isUbiquitous: isUbiquitous,
                appICloudDocumentsPath: iCloudDocumentsDirectoryURL?.path,
                ownContainerIdentifier: containerID
            )
    }

    var iCloudBuiltInRootURL: URL? {
        iCloudDocumentsDirectoryURL?.appending(path: Self.defaultWorkspaceName, directoryHint: .isDirectory)
    }

    /// 专属 iCloud 容器里的默认工作区「斟酌笔记」（`iCloud Documents/斟酌笔记`）当前在磁盘上存在。
    var hasICloudDefaultWorkspace: Bool {
        guard let root = iCloudBuiltInRootURL else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir) && isDir.boolValue
    }

    func resetICloudSeededFlag() {
        defaults.removeObject(forKey: Self.iCloudSeededKey)
    }

    /// iCloud 容器可用时自动创建默认文件夹「斟酌笔记」（作者定，2026-12-14）：
    /// - 首次打开且容器为空，或用户在设置里显式打开「使用iCloud云盘」且尚无「斟酌笔记」时创建；
    /// - 若云端已有同名目录则不重复创建；若用户之后主动删掉且未重新开启开关，不再反复重建。
    func ensureICloudDefaultWorkspaceSeeded(at iCloudDocs: URL, forceIfMissing: Bool) async {
        let didSeedBefore = defaults.bool(forKey: Self.iCloudSeededKey)
        if !forceIfMissing && didSeedBefore {
            return
        }
        let defaultName = Self.defaultWorkspaceName
        let didMarkSeeded = await Task.detached(priority: .userInitiated) { () -> Bool in
            let fm = FileManager.default
            try? fm.createDirectory(at: iCloudDocs, withIntermediateDirectories: true)
            let existingTop = Self.listTopLevelItems(at: iCloudDocs, keys: [.isDirectoryKey, .isPackageKey])
                .filter { item in
                    let name = item.lastPathComponent
                    if !name.hasPrefix(".") { return true }
                    return ICloudPlaceholder.realFileName(fromPlaceholderName: name) != nil
                }
            if Self.conflictingEntryName(in: iCloudDocs, matching: defaultName) != nil {
                return true
            }
            if !forceIfMissing && !existingTop.isEmpty {
                return true
            }
            let targetURL = iCloudDocs.appending(path: defaultName, directoryHint: .isDirectory)
            var coordError: NSError?
            var created = false
            NSFileCoordinator().coordinate(writingItemAt: targetURL, options: .forMerging, error: &coordError) { coordinated in
                let parent = coordinated.deletingLastPathComponent()
                if Self.uncoordinatedConflictingEntryName(in: parent, matching: coordinated.lastPathComponent) != nil {
                    created = true
                    return
                }
                if (try? fm.createDirectory(at: coordinated, withIntermediateDirectories: true)) != nil {
                    created = true
                }
            }
            return created && coordError == nil
        }.value
        if didMarkSeeded {
            defaults.set(true, forKey: Self.iCloudSeededKey)
        }
    }

    /// 关闭应用内 iCloud 开关前回收本机已下载的云端副本（仅清除本机缓存，云端与其他设备保留；须先关闭所有已打开的云端文稿）。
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
        isICloudContainerLoading && WorkspacePath.isICloudContainerPath(logicalPath)
    }

    /// iCloud 容器接好了，文件索引里却还没有它的内容：`updateICloudState` 先换状态、再等扫描，接好以后的第一轮扫描还没套上。
    /// 这一小段里容器里的文件在索引里都查不到，不能当成找不到（起始页的收藏不先闪一下灰，修复重构计划 3E-6 第 4 件）。
    var isAwaitingICloudIndex: Bool {
        guard let docs = iCloudDocumentsDirectoryURL else { return false }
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
