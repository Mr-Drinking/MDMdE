// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 把磁盘扫成一份快照（从 WorkspaceStore.swift 拆出，修复重构计划 3D）。
// 这里都是在后台线程上跑的纯函数：只看传进来的工作区列表和目录，不读也不改 WorkspaceStore 的状态。
// 什么时候扫、扫完怎么套到对象上，在核心文件的「扫描与文件索引」一节（`rescanAllWorkspacesAsync`、`applyScanSnapshot`）。

import Foundation
import MarkdownCore

/// 一次扫描的结果，由 `WorkspaceStore.applyScanSnapshot` 整份套上。
nonisolated struct ScanSnapshot: Sendable {
    /// 这份快照是按哪份工作区列表扫的。带在快照里，和文件索引一起套上，不会拿错一份。
    var workspaces: [WorkspaceRecord] = []
    /// 扫的是哪个 iCloud 容器的 `Documents/`（iCloud 不可用为 nil）。套上以后记在 `WorkspaceStore.indexedICloudDocumentsURL`。
    var iCloudDocumentsDirectoryURL: URL?
    var folders: Set<String> = []
    var files: Set<String> = []
    var childPaths: [String: [String]] = [:]
    var rootLooseFilesBySection: [WorkspaceSection: [String]] = [:]
    var urlByLogicalPath: [String: URL] = [:]
    // 下面三张连同 `files` 交给同步状态表（`WorkspaceStore.iCloudItems`）
    var placeholderURLByLogicalPath: [String: URL] = [:]
    /// 磁盘属性给出的同步状态，只记不是「本机已是最新」的文件。
    var availabilityByLogicalPath: [String: ICloudItemAvailability] = [:]
    /// iCloud 容器里的文件在实时元数据里的键（规范化的磁盘路径）。扫描时在后台算好，
    /// 免得文件树每一行渲染的时候在主线程调 `resolvingSymlinksInPath()`。
    var normalizedKeyByLogicalPath: [String: String] = [:]
}

extension WorkspaceStore {
    // MARK: - 目录树扫描

    nonisolated static func buildSnapshot(
        workspaces: [WorkspaceRecord],
        standaloneFiles: [String: URL],
        documentsDirectoryURL: URL,
        iCloudDocumentsDirectoryURL: URL?
    ) -> ScanSnapshot {
        var snap = ScanSnapshot()
        snap.workspaces = workspaces
        snap.iCloudDocumentsDirectoryURL = iCloudDocumentsDirectoryURL
        for ws in workspaces {
            snap.folders.insert(ws.name)
            if ws.origin == .externalSingleFiles {
                // 真文件夹里的拷贝照常扫描，原地打开的引用并进同一层；同名时引用优先（登记引用时已避开重名）
                if let rootURL = ws.rootURL {
                    snap.urlByLogicalPath[ws.name] = rootURL
                    scanDirectory(at: rootURL, logicalFolder: ws.name, includeSubdirectories: true, isICloud: false, into: &snap)
                }
                var children = snap.childPaths[ws.name] ?? []
                for (path, url) in standaloneFiles.sorted(by: { $0.key < $1.key }) {
                    if !children.contains(path) { children.append(path) }
                    snap.folders.remove(path)
                    snap.files.insert(path)
                    snap.urlByLogicalPath[path] = url
                }
                snap.childPaths[ws.name] = children
                continue
            }
            guard let rootURL = ws.rootURL, !ws.bookmarkNeedsReauth else { continue }
            let access = SecurityScopedFileAccess(rootURL)
            defer { withExtendedLifetime(access) {} }
            snap.urlByLogicalPath[ws.name] = rootURL
            scanDirectory(
                at: rootURL,
                logicalFolder: ws.name,
                includeSubdirectories: true,
                isICloud: ws.isICloud,
                into: &snap
            )
        }

        // 平铺扫描本地 `Documents/` 与专属 `iCloud/Documents/` 根目录下的直接散文件（不包「斟酌（根目录）」假文件夹）
        scanRootLooseFiles(at: documentsDirectoryURL, section: .workspace, isICloud: false, into: &snap)
        if let iCloudDocs = iCloudDocumentsDirectoryURL {
            scanRootLooseFiles(at: iCloudDocs, section: .iCloud, isICloud: true, into: &snap)
        }

        // 文件树和分隔线共用同一份排序结果。不要在每次视图重算时重复排序。
        for (folder, children) in snap.childPaths {
            snap.childPaths[folder] = children.sorted { a, b in
                let aDir = snap.folders.contains(a)
                let bDir = snap.folders.contains(b)
                if aDir != bDir { return aDir }
                return a.localizedStandardCompare(b) == .orderedAscending
            }
        }
        return snap
    }

    private nonisolated static func scanRootLooseFiles(
        at rootURL: URL,
        section: WorkspaceSection,
        isICloud: Bool,
        into snap: inout ScanSnapshot
    ) {
        let fm = FileManager.default
        var keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        if isICloud {
            keys.append(contentsOf: [
                .ubiquitousItemDownloadingStatusKey,
                .ubiquitousItemIsDownloadingKey,
                .ubiquitousItemIsUploadingKey,
                .ubiquitousItemHasUnresolvedConflictsKey,
                .ubiquitousItemDownloadingErrorKey,
                .ubiquitousItemUploadingErrorKey,
            ])
        }
        let options: FileManager.DirectoryEnumerationOptions = isICloud ? [] : [.skipsHiddenFiles]
        var contents = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: keys, options: options)
        if contents == nil {
            var coordError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: rootURL, options: [], error: &coordError) { coordinated in
                contents = try? fm.contentsOfDirectory(at: coordinated, includingPropertiesForKeys: keys, options: options)
            }
        }
        guard let contents else { return }

        var realPaths: Set<String> = []
        var loosePaths: [String] = []
        var pendingPlaceholders: [(logicalPath: String, realURL: URL, placeholderURL: URL, availability: ICloudItemAvailability)] = []

        for item in contents {
            let name = item.lastPathComponent
            if name.hasPrefix(".") {
                let values = try? item.resourceValues(forKeys: [.isSymbolicLinkKey])
                if isICloud,
                   values?.isSymbolicLink != true,
                   let realName = ICloudPlaceholder.realFileName(fromPlaceholderName: name)
                {
                    let logicalPath = WorkspacePath.iCloudLogicalRoot(forFolderName: realName)
                    let realURL = item.deletingLastPathComponent().appending(path: realName)
                    let availability = ICloudSyncService.availability(forDiskURL: item, isPlaceholder: true, useCachedValues: true)
                    pendingPlaceholders.append((logicalPath, realURL, item, availability))
                }
                continue
            }
            let values = try? item.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true {
                var targetIsDir: ObjCBool = false
                if fm.fileExists(atPath: item.resolvingSymlinksInPath().path, isDirectory: &targetIsDir), targetIsDir.boolValue {
                    continue
                }
            }
            let isDir = values?.isDirectory == true && values?.isPackage != true && values?.isSymbolicLink != true
            if isDir { continue }

            let logicalPath = isICloud ? WorkspacePath.iCloudLogicalRoot(forFolderName: name) : name
            guard !snap.folders.contains(logicalPath) else { continue }
            realPaths.insert(logicalPath)
            loosePaths.append(logicalPath)
            snap.files.insert(logicalPath)
            snap.urlByLogicalPath[logicalPath] = item
            if isICloud {
                snap.normalizedKeyByLogicalPath[logicalPath] = ICloudSyncService.normalizedPathKey(for: item)
                let availability = ICloudSyncService.availability(forDiskURL: item, isPlaceholder: false, useCachedValues: true)
                if availability != .localCurrent {
                    snap.availabilityByLogicalPath[logicalPath] = availability
                }
            }
        }

        for entry in pendingPlaceholders where !realPaths.contains(entry.logicalPath) && !snap.folders.contains(entry.logicalPath) {
            loosePaths.append(entry.logicalPath)
            snap.files.insert(entry.logicalPath)
            snap.urlByLogicalPath[entry.logicalPath] = entry.realURL
            snap.placeholderURLByLogicalPath[entry.logicalPath] = entry.placeholderURL
            snap.availabilityByLogicalPath[entry.logicalPath] = entry.availability
            snap.normalizedKeyByLogicalPath[entry.logicalPath] = ICloudSyncService.normalizedPathKey(for: entry.realURL)
        }

        if !loosePaths.isEmpty {
            snap.rootLooseFilesBySection[section] = loosePaths.sorted {
                WorkspacePath.name(of: $0).localizedStandardCompare(WorkspacePath.name(of: $1)) == .orderedAscending
            }
        }
    }

    private nonisolated static func scanDirectory(
        at url: URL,
        logicalFolder: String,
        includeSubdirectories: Bool = true,
        isICloud: Bool = false,
        into snap: inout ScanSnapshot
    ) {
        let fm = FileManager.default
        var keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        if isICloud {
            keys.append(contentsOf: [
                .ubiquitousItemDownloadingStatusKey,
                .ubiquitousItemIsDownloadingKey,
                .ubiquitousItemIsUploadingKey,
                .ubiquitousItemHasUnresolvedConflictsKey,
                .ubiquitousItemDownloadingErrorKey,
                .ubiquitousItemUploadingErrorKey,
            ])
        }
        // iCloud 目录需要保留 `.文件名.icloud` 占位符，不能让系统用 skipsHiddenFiles 直接滤掉
        let options: FileManager.DirectoryEnumerationOptions = isICloud ? [] : [.skipsHiddenFiles]
        var contents = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: options
        )
        if contents == nil {
            var coordError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { coordinated in
                contents = try? fm.contentsOfDirectory(
                    at: coordinated,
                    includingPropertiesForKeys: keys,
                    options: options
                )
            }
        }
        guard let contents else { return }

        var realItemsByPath: Set<String> = []
        var directChildren: [String] = []
        var pendingPlaceholders: [(logicalPath: String, realURL: URL, placeholderURL: URL, availability: ICloudItemAvailability)] = []

        for item in contents {
            let name = item.lastPathComponent
            if name.hasPrefix(".") {
                let values = try? item.resourceValues(forKeys: [.isSymbolicLinkKey])
                if isICloud,
                   values?.isSymbolicLink != true,
                   let realName = ICloudPlaceholder.realFileName(fromPlaceholderName: name)
                {
                    let logicalPath = "\(logicalFolder)/\(realName)"
                    let realURL = item.deletingLastPathComponent().appending(path: realName)
                    let availability = ICloudSyncService.availability(forDiskURL: item, isPlaceholder: true, useCachedValues: true)
                    pendingPlaceholders.append((logicalPath, realURL, item, availability))
                }
                continue
            }
            let values = try? item.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true {
                var targetIsDir: ObjCBool = false
                if fm.fileExists(atPath: item.resolvingSymlinksInPath().path, isDirectory: &targetIsDir), targetIsDir.boolValue {
                    // 目录符号链接（常见于 Git 仓库）不归类为可编辑普通文件，直接跳过避免点开报错
                    continue
                }
            }
            let isDir = values?.isDirectory == true && values?.isPackage != true && values?.isSymbolicLink != true
            if isDir && !includeSubdirectories { continue }
            let logicalPath = "\(logicalFolder)/\(name)"
            realItemsByPath.insert(logicalPath)
            directChildren.append(logicalPath)
            snap.urlByLogicalPath[logicalPath] = item

            if isDir {
                snap.folders.insert(logicalPath)
                scanDirectory(at: item, logicalFolder: logicalPath, includeSubdirectories: true, isICloud: isICloud, into: &snap)
            } else {
                snap.files.insert(logicalPath)
                if isICloud {
                    snap.normalizedKeyByLogicalPath[logicalPath] = ICloudSyncService.normalizedPathKey(for: item)
                    let availability = ICloudSyncService.availability(forDiskURL: item, isPlaceholder: false, useCachedValues: true)
                    if availability != .localCurrent {
                        snap.availabilityByLogicalPath[logicalPath] = availability
                    }
                }
            }
        }

        // 同级已有真文件时（下载完成替换的过渡瞬间），忽略对应占位符
        for entry in pendingPlaceholders where !realItemsByPath.contains(entry.logicalPath) {
            directChildren.append(entry.logicalPath)
            snap.files.insert(entry.logicalPath)
            snap.urlByLogicalPath[entry.logicalPath] = entry.realURL
            snap.placeholderURLByLogicalPath[entry.logicalPath] = entry.placeholderURL
            snap.availabilityByLogicalPath[entry.logicalPath] = entry.availability
            snap.normalizedKeyByLogicalPath[entry.logicalPath] = ICloudSyncService.normalizedPathKey(for: entry.realURL)
        }
        snap.childPaths[logicalFolder] = directChildren
    }
}
