// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 扫描磁盘。文件索引分成几份，各扫各的（`IndexPart`）；这里都是在后台线程上跑的纯函数，只看传进来的目录，
// 不读也不改 WorkspaceStore 的状态。只有刚打开 App 时，本机文稿目录在主线程上扫一次：它不经过文件提供器，不会等。
// 什么时候扫、扫完怎么合成列表和索引，在核心文件的「扫描与文件索引」一节。

import Foundation
import MarkdownCore

/// 文件索引的一份。一份卡在提供器上，别的照常。
nonisolated enum IndexPart: Hashable, Sendable {
    /// App 自己的文稿目录。
    case local
    /// 专属 iCloud 容器。
    case iCloud
    /// 挂着的一个外部文件夹，按工作区 ID。
    case external(UUID)

    /// 成批读这里的文稿排哪一队（`FileCoordination`）。外部文件夹不按名字：停住的那个移除以后，后来的可能还叫这个名字，不能排进占满的那一队。
    var readingLane: String {
        switch self {
        case .local: "local"
        case .iCloud: "iCloud"
        case .external(let id): id.uuidString
        }
    }
}

/// 一份扫出来是什么样。
nonisolated struct ScannedPart: Equatable, Sendable {
    /// 一个根文件夹。
    struct Root: Equatable, Sendable {
        /// 逻辑名字，里面的路径都以它开头。
        var name: String
        let url: URL
        /// 用来认是不是和别的根文件夹指着同一处。
        let place: FolderPlace
        let hasGit: Bool
    }

    /// 按列表里的先后。外部文件夹一份只有一个，等重新授权的没有。
    var roots: [Root] = []
    var index = FileIndex()
    /// 直接放在文稿目录、iCloud 容器根上的文件。
    var looseFiles: [String] = []
    /// 列不出来的文件夹，里面有什么不知道，不能当成空的。整份都列不出的记 `everything`。
    var unlisted: Set<String> = []
    static let everything = ""
    // 下面三张只有 iCloud 有，连同 `index.files` 交给同步状态表（`WorkspaceStore.iCloudItems`）
    var placeholderURLs: [String: URL] = [:]
    /// 磁盘属性给出的同步状态，只记不是「本机已是最新」的文件。
    var availability: [String: ICloudItemAvailability] = [:]
    /// 文件在实时元数据里的键（规范化的磁盘路径）。扫描时在后台算好，
    /// 免得文件树每一行渲染的时候在主线程调 `resolvingSymlinksInPath()`。
    var metadataKeys: [String: String] = [:]

    /// 外部文件夹在列表里换了名字。
    mutating func rename(to name: String) {
        guard let root = roots.first, !root.name.utf8.elementsEqual(name.utf8) else { return }
        index = index.renamed(from: root.name, to: name)
        unlisted = Set(unlisted.map { WorkspacePathMigration.rewritten($0, using: [root.name: name]) ?? $0 })
        roots[0].name = name
    }

    /// 这条路径在列不出来的地方里面。
    func isUnlisted(_ path: String) -> Bool {
        guard !unlisted.isEmpty else { return false }
        if unlisted.contains(Self.everything) { return true }
        var folder = path
        while !folder.isEmpty {
            if unlisted.contains(folder) { return true }
            folder = WorkspacePath.parent(of: folder)
        }
        return false
    }
}

/// 一份扫完，和上一次比。
nonisolated struct PartScan: Sendable {
    let part: ScannedPart
    /// 和上一次一模一样，列表和索引都不用动。
    let isUnchanged: Bool
    /// 多了、少了哪些文件。没有变化、上一次还没扫过的为空。
    let diff: FileChangeCoalescer.DiffResult?

    /// `reportsChanges` 为 false：换了一个文件夹，少了的不算删掉。列不出来的文件夹里少了的也不算。
    init(_ part: ScannedPart, since old: ScannedPart?, reportsChanges: Bool = true) {
        self.part = part
        isUnchanged = part == old
        diff = part == old || !reportsChanges ? nil : old.map { old in
            FileChangeCoalescer.diff(
                oldFiles: old.index.files, oldFolders: old.index.folders,
                newFiles: part.index.files, newFolders: part.index.folders,
                ignoringDeleted: part.isUnlisted
            )
        }
    }
}

extension WorkspaceStore {
    // MARK: - 目录树扫描

    /// 本机文稿目录：默认工作区排在最前，别的文件夹按名字排，加上直接放在根上的散文件。
    nonisolated static func scanDocuments(at documents: URL) -> ScannedPart {
        let builtIn = documents.appending(path: defaultWorkspaceName, directoryHint: .isDirectory)
        let listed = topLevelFolders(in: documents, options: [.skipsHiddenFiles])
        var folders = (listed ?? []).filter { url in
            url.lastPathComponent != "Inbox" && !sameFile(url, builtIn)
        }
        // 与其他根文件夹一样跳过符号链接，避免把本地救稿写到链接指向的云盘
        let values = try? builtIn.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if values?.isDirectory == true, values?.isSymbolicLink != true { folders.insert(builtIn, at: 0) }
        // 三个分区各自维护独立的逻辑命名空间（本地无前缀、iCloud 带 `iCloud:`、外部带 `External:`），互不撞名也不漂移
        var used = reservedRootFolderNames.union(folders.first == builtIn ? [defaultWorkspaceName] : [])
        var part = scan(folders.map { url in
            (url, url == builtIn ? defaultWorkspaceName : ExternalFolderNaming.unique(url.lastPathComponent, among: &used))
        }, looseFilesAt: documents, isICloud: false)
        if listed == nil { part.unlisted.insert(ScannedPart.everything) }
        return part
    }

    /// 专属 iCloud 容器：平铺顶级文件夹，散文件直接放在分区根下。
    nonisolated static func scanICloud(at documents: URL) -> ScannedPart {
        var used: Set<String> = []
        return scan(topLevelFolders(in: documents, options: [])?.map { url in
            (url, WorkspacePath.iCloudLogicalRoot(forFolderName: ExternalFolderNaming.unique(url.lastPathComponent, among: &used)))
        }, looseFilesAt: documents, isICloud: true)
    }

    /// 一个外部文件夹。
    nonisolated static func scanExternal(_ folder: OpenFolder, named name: String) -> ScannedPart {
        withExtendedLifetime(folder.access) {
            var part = scan([(folder.url, name)], looseFilesAt: nil, isICloud: false)
            // 地址上没有东西了：多半是盘拔了，不是里面空了
            if !FileManager.default.fileExists(atPath: folder.url.path) { part.unlisted.insert(name) }
            return part
        }
    }

    private nonisolated static func scan(
        _ folders: [(url: URL, name: String)]?, looseFilesAt root: URL?, isICloud: Bool
    ) -> ScannedPart {
        var part = ScannedPart()
        if folders == nil { part.unlisted.insert(ScannedPart.everything) }
        for (url, name) in folders ?? [] {
            part.roots.append(.init(name: name, url: url, place: FolderPlace(at: url), hasGit: hasGitDirectory(at: url)))
            part.index.folders.insert(name)
            part.index.urls[name] = url
            scanLevel(at: url, folder: name, isICloud: isICloud, into: &part)
        }
        if let root { scanLevel(at: root, folder: nil, isICloud: isICloud, into: &part) }
        return part
    }

    /// 顶层的真文件夹（不算隐藏的、文件包、符号链接），按名字排。列不出为空。
    private nonisolated static func topLevelFolders(
        in directory: URL, options: FileManager.DirectoryEnumerationOptions
    ) -> [URL]? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isHiddenKey, .isPackageKey, .isSymbolicLinkKey]
        return contents(of: directory, keys: keys, options: options)?.filter { url in
            guard !WorkspacePath.isDotName(url.lastPathComponent) else { return false }
            let values = try? url.resourceValues(forKeys: Set(keys))
            return values?.isDirectory == true && values?.isPackage != true && values?.isSymbolicLink != true
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// 列一个目录。直接列不出时协调着再列一次，提供器不回应就一直等。还是列不出为空，和里面没有东西是两回事；
    /// 目录已经不在了的算里面没有东西。
    private nonisolated static func contents(
        of directory: URL, keys: [URLResourceKey], options: FileManager.DirectoryEnumerationOptions
    ) -> [URL]? {
        let fm = FileManager.default
        func list(_ url: URL) -> [URL]? {
            do {
                return try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: options)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return []
            } catch {
                return nil
            }
        }
        if let items = list(directory) { return items }
        var coordError: NSError?
        var items: [URL]?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: [], error: &coordError) { items = list($0) }
        return items
    }

    /// 一层目录：文件夹往下走，文件记进索引。`folder` 为空的是分区的根，那里的文件夹已经各是一个根文件夹，只要散文件。
    private nonisolated static func scanLevel(at url: URL, folder: String?, isICloud: Bool, into part: inout ScannedPart) {
        func logicalPath(_ name: String) -> String {
            if let folder { return "\(folder)/\(name)" }
            return isICloud ? WorkspacePath.iCloudLogicalRoot(forFolderName: name) : name
        }
        // iCloud 目录要保留 `.文件名.icloud` 占位符，不能让系统滤掉隐藏文件，还要看同步状态
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey] + (isICloud ? [
            .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemIsDownloadingKey,
            .ubiquitousItemIsUploadingKey,
            .ubiquitousItemHasUnresolvedConflictsKey,
            .ubiquitousItemDownloadingErrorKey,
            .ubiquitousItemUploadingErrorKey,
        ] : [])
        var children: [String] = []
        var placeholders: [(path: String, item: URL)] = []

        guard let items = contents(of: url, keys: keys, options: isICloud ? [] : [.skipsHiddenFiles]) else {
            part.unlisted.insert(folder ?? ScannedPart.everything)
            if let folder { part.index.childPaths[folder] = [] }
            return
        }
        for item in items {
            let name = item.lastPathComponent
            if WorkspacePath.isDotName(name) {
                if isICloud, let realName = ICloudPlaceholder.realFileName(fromPlaceholderName: name),
                   (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true
                {
                    placeholders.append((logicalPath(realName), item))
                }
                continue
            }
            let values = try? item.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true {
                // 指向目录的符号链接（常见于 Git 仓库）不当成可编辑的文件，跳过，免得点开报错
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: item.resolvingSymlinksInPath().path, isDirectory: &isDirectory),
                   isDirectory.boolValue { continue }
            }
            let path = logicalPath(name)
            if values?.isDirectory == true, values?.isPackage != true, values?.isSymbolicLink != true {
                guard folder != nil else { continue }
                children.append(path)
                part.index.folders.insert(path)
                part.index.urls[path] = item
                scanLevel(at: item, folder: path, isICloud: isICloud, into: &part)
            } else if !part.index.folders.contains(path) {
                children.append(path)
                part.index.files.insert(path)
                part.index.urls[path] = item
                if isICloud {
                    part.metadataKeys[path] = ICloudSyncService.normalizedPathKey(for: item)
                    let availability = ICloudSyncService.availability(forDiskURL: item, isPlaceholder: false, useCachedValues: true)
                    if availability != .localCurrent { part.availability[path] = availability }
                }
            }
        }

        // 同级已有真文件时（下载完成替换的过渡瞬间），忽略对应占位符
        for (path, item) in placeholders where part.index.urls[path] == nil {
            let realURL = item.deletingLastPathComponent()
                .appending(path: ICloudPlaceholder.realFileName(fromPlaceholderName: item.lastPathComponent) ?? "")
            children.append(path)
            part.index.files.insert(path)
            part.index.urls[path] = realURL
            part.placeholderURLs[path] = item
            part.availability[path] = ICloudSyncService.availability(forDiskURL: item, isPlaceholder: true, useCachedValues: true)
            part.metadataKeys[path] = ICloudSyncService.normalizedPathKey(for: realURL)
        }

        // 文件树和分隔线共用同一份排序结果，不在每次视图重算时重复排序
        children.sort { a, b in
            let aIsFolder = part.index.folders.contains(a), bIsFolder = part.index.folders.contains(b)
            if aIsFolder != bIsFolder { return aIsFolder }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        if let folder { part.index.childPaths[folder] = children } else { part.looseFiles = children }
    }
}
