// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WorkspaceStore 的只读查询（从 WorkspaceStore.swift 拆出，修复重构计划 3D）：
//   · 按逻辑路径查地址、所在的工作区、是文件还是文件夹、子项，在后台读已经落盘的文字；
//   · 给界面展示用的路径、位置和名字，旧版本存下来的路径怎么迁到现在的写法。
// 这里不改任何状态。iCloud 同步状态的查询在 WorkspaceStore+ICloud.swift。

import Foundation
import MarkdownCore

extension WorkspaceStore {
    // MARK: - 查询辅助

    func url(for logicalPath: String) -> URL? {
        urlByLogicalPath[logicalPath]
    }

    /// 移动通知可能早于目录重扫。这里只为会话匹配和文件操作保护推算地址，打开文件仍须查索引。
    func candidateFileAddress(for path: String) -> URL? {
        guard !path.isEmpty else { return nil }
        if let indexed = url(for: path) { return indexed }
        guard let place = diskPlace(of: path) else { return nil }
        return place.parts.isEmpty ? place.root : place.root.appending(path: place.parts.joined(separator: "/"))
    }

    /// 逻辑路径在哪个根目录下面、往下各段叫什么。只推算，不看磁盘。
    private func diskPlace(of path: String) -> (root: URL, parts: [String])? {
        if let folder = workspace(named: WorkspacePath.workspace(of: path))?.rootURL {
            return (folder, WorkspacePath.relative(path).split(separator: "/").map(String.init))
        }
        // 根散文件、新出现的整个文件夹还不在工作区表里。失效的外部挂载不能回落到本地同名目录。
        guard !WorkspacePath.isDeviceScopePath(path) else { return nil }
        let root = WorkspacePath.isICloudContainerPath(path) ? iCloudDocumentsDirectoryURL : documentsDirectoryURL
        return root.map { ($0, WorkspacePath.stripScopePrefix(path).split(separator: "/").map(String.init)) }
    }

    /// 重扫前也要识别原址上的新文件，包括尚未下载的云端占位符。
    func hasPhysicalEntry(at path: String) -> Bool {
        guard let url = candidateFileAddress(for: path) else { return false }
        if FileManager.default.fileExists(atPath: url.path) { return true }
        guard WorkspacePath.isICloudContainerPath(path) else { return false }
        let placeholder = placeholderURL(for: path) ?? ICloudPlaceholder.placeholderURL(forRealURL: url)
        return FileManager.default.fileExists(atPath: placeholder.path)
    }

    func workspace(named name: String) -> WorkspaceRecord? {
        workspaces.first { $0.name == name }
    }

    /// 外部文件夹在列表里的名字会变：重新选了，或者前面的同名文件夹移除了。改磁盘的操作要等扫描，动手以前记下各叫什么，
    /// 做完交回去的路径换成现在的名字（`currentPath`）。不然标签页、收藏会改到顶了旧名字的另一个文件夹头上。
    func folderNames() -> FolderNames {
        FolderNames(ids: Dictionary(workspaces.filter(\.isExternalBookmark).map { ($0.name, $0.id) }) { first, _ in first })
    }

    func currentPath(_ path: String, since names: FolderNames) -> String { listedPath(path, since: names) ?? path }

    /// 同上，那个文件夹已经移除了为 nil：旧名字可能已经归了别的文件夹，不能照着去找。
    func listedPath(_ path: String, since names: FolderNames) -> String? {
        guard let id = names.ids[WorkspacePath.workspace(of: path)] else { return path }
        guard let name = workspaces.first(where: { $0.id == id })?.name else { return nil }
        let relative = WorkspacePath.relative(path)
        return relative.isEmpty ? name : "\(name)/\(relative)"
    }

    func workspaceRootURL(forDocumentPath path: String) -> URL? {
        if WorkspacePath.parent(of: path).isEmpty {
            return WorkspacePath.isICloudContainerPath(path) ? iCloudDocumentsDirectoryURL : documentsDirectoryURL
        }
        let wsName = WorkspacePath.workspace(of: path)
        return workspace(named: wsName)?.rootURL
    }

    func workspaceNeedsReauth(forPath path: String) -> Bool {
        let wsName = WorkspacePath.workspace(of: path)
        return workspace(named: wsName)?.bookmarkNeedsReauth == true
    }

    // MARK: - 各份数据齐不齐（重构 R9，`MarkdownCore.DataStage`）
    // 索引里查不到，不等于没有了。清理记录、恢复备份、打开、新建以前问这里，不拿别的状态去拼。

    func stage(of part: IndexPart) -> DataStage {
        switch part {
        case .local:
            return unlistedFolders[.local] == nil ? .complete : .incomplete
        case .iCloud:
            return .iCloud(
                isFrozen: isICloudFrozen, isConnecting: iCloudState.isLoading || isChangingICloudState,
                isTurnedOff: iCloudState.isDisabledByUser, isAvailable: iCloudState.isAvailable,
                isIndexed: indexedICloudDocumentsURL == iCloudDocumentsDirectoryURL,
                isFullyListed: unlistedFolders[.iCloud] == nil
            )
        case .external(let id):
            return workspaces.first { $0.id == id }?.externalStage ?? .absent
        }
    }

    /// 哪几份没齐，各到了哪一步。里面的文稿没有都列出来，查的时候会漏。
    var unlistedStages: [IndexPart: DataStage] {
        Dictionary(uniqueKeysWithValues: indexParts.map { ($0, stage(of: $0)) }.filter { !$0.1.isConclusive })
    }

    /// 这条路径查不到的时候，是没有，还是不知道。只有一部分列不出的，列得出的那部分照常。
    func stage(ofPath path: String) -> DataStage {
        guard let part = listedPart(of: path) else { return .absent }
        let stage = stage(of: part)
        return stage == .incomplete && !isUnlisted(path, in: part) ? .complete : stage
    }

    /// 查不到也可能还在：它那一份没齐。清理找不到的最近项目、标签页以前先问它，要整份齐了才清。
    func mayStillExist(_ path: String) -> Bool {
        listedPart(of: path).map { !stage(of: $0).isConclusive } ?? false
    }

    /// 所在的外部文件夹还没扫到（刚打开 App）：可以先到那一页等着，扫到了接着打开。
    func opensAfterFirstScan(_ path: String) -> Bool {
        WorkspacePath.isDeviceScopePath(path) && stage(ofPath: path) == .waiting
    }

    /// 知道 iCloud 里有什么，可以往里面放新的。
    var acceptsNewICloudItems: Bool { stage(ofPath: Self.iCloudDefaultWorkspacePath) == .complete }

    /// 索引里没有的这些路径，磁盘上有没有。
    ///
    /// 索引齐了也不能凭它说没有：扫描不收隐藏的、指向文件夹的符号链接和文件包里面的，刚存下的也晚一拍才收。
    /// 不交回的就是不知道：它那一份没齐，根目录不在了（盘刚拔下），在没下载的文件包里面，或者到 `limit` 还没有回应。
    func presenceOnDisk(of paths: Set<String>, atMost limit: Duration) async -> [String: DiskPresence] {
        let account = cloudAccountCheck?()
        /// 冻结了、文件夹移除了，那里有什么就不知道了。账号退出或者换了，通知也许还没到，容器里却已经空了、是别人的：再核对一次实时身份。
        func conclusive(among paths: some Collection<String>) -> Set<String> {
            let known = paths.filter { stage(ofPath: $0) == .complete }
            guard known.contains(where: WorkspacePath.isICloudContainerPath), account?.isCurrent == false else { return Set(known) }
            return Set(known.filter { !WorkspacePath.isICloudContainerPath($0) })
        }
        let places = conclusive(among: paths).filter { !WorkspacePath.ancestors(of: $0).contains(where: isCloudOnlyFile) }
            .compactMap { path in diskPlace(of: path).map { (path, $0.root, $0.parts) } }
        let check = Task {
            await FileCoordination.offPool {
                places.reduce(into: [String: DiskPresence]()) { found, place in
                    let (path, root, parts) = place
                    let access = SecurityScopedFileAccess(root)
                    defer { withExtendedLifetime(access) {} }
                    guard (try? root.checkResourceIsReachable()) == true else { return }
                    found[path] = Self.presence(ofExactCasePath: parts, under: root, allowICloudPlaceholder: true)
                }
            }
        }
        let found = await check.value(atMost: limit) ?? [:]
        let valid = conclusive(among: found.keys)
        return found.filter { valid.contains($0.key) }
    }

    /// 等这一份有结果，最多等 `limit`。到时限、任务取消了也返回，返回这时的阶段。换了账号、重新连接的不用另外分辨：看的总是现在这一份。
    @discardableResult
    func waitForResult(of part: IndexPart, atMost limit: Duration) async -> DataStage {
        guard stage(of: part) == .waiting else { return stage(of: part) }
        let watch = Task { [weak self] in
            for await stage in Observations({ [weak self] in self?.stage(of: part) }) where stage != .waiting { return }
        }
        await withTaskCancellationHandler { _ = await watch.value(atMost: limit) } onCancel: { watch.cancel() }
        watch.cancel()
        return stage(of: part)
    }

    /// 同 `indexPart(of:)`，列表里没有它所在的外部文件夹为空。
    private func listedPart(of path: String) -> IndexPart? {
        guard WorkspacePath.isDeviceScopePath(path) else { return indexPart(of: path) }
        return workspace(named: WorkspacePath.workspace(of: path)).map { .external($0.id) }
    }

    func workspaces(in section: WorkspaceSection) -> [WorkspaceRecord] {
        workspaces.filter { $0.section == section }
    }

    /// 某分区根目录下的直接平铺散文件（仅 `.workspace` 与 `.iCloud` 可能有值）。
    func rootLooseFiles(in section: WorkspaceSection) -> [String] {
        rootLooseFilesBySection[section] ?? []
    }

    func isRootLooseFile(_ path: String) -> Bool {
        files.contains(path) && WorkspacePath.parent(of: path).isEmpty
    }

    func isFolder(_ path: String) -> Bool {
        folders.contains(path)
    }

    func isFile(_ path: String) -> Bool {
        files.contains(path)
    }

    func isRootWorkspace(_ path: String) -> Bool {
        workspaces.contains { $0.name == path }
    }

    func isEditableTextFile(_ path: String) -> Bool { Self.isEditableTextFile(path) }

    static func isEditableTextFile(_ path: String) -> Bool {
        let ext = (WorkspacePath.name(of: path) as NSString).pathExtension.lowercased()
        return ext.isEmpty || markdownExtensions.contains(ext) || plainTextExtensions.contains(ext)
    }

    func children(of folder: String) -> [String] {
        childPaths[folder] ?? []
    }

    /// 供文件树展示用：iCloud 冻结时返回灰显快照，正常时返回实时索引（实时索引仍不含任何冻结项）。
    func displayedWorkspaces(in section: WorkspaceSection) -> [WorkspaceRecord] {
        if section == .iCloud, isICloudFrozen {
            return frozenICloudTree?.workspaces ?? []
        }
        return workspaces(in: section)
    }

    func displayedRootLooseFiles(in section: WorkspaceSection) -> [String] {
        if section == .iCloud, isICloudFrozen {
            return frozenICloudTree?.rootLooseFiles ?? []
        }
        return rootLooseFiles(in: section)
    }

    func displayedChildren(of folder: String) -> [String] {
        if isICloudFrozen, WorkspacePath.isICloudContainerPath(folder) {
            return frozenICloudTree?.childPaths[folder] ?? []
        }
        return children(of: folder)
    }

    func isDisplayedFolder(_ path: String) -> Bool {
        if isICloudFrozen, WorkspacePath.isICloudContainerPath(path) {
            return frozenICloudTree?.folders.contains(path) ?? false
        }
        return isFolder(path)
    }

    var allFilesSorted: [String] {
        files.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var allFoldersSorted: [String] {
        folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// 没打开的文稿，读它已经落盘的正文。只在云端、尚未下载的不读，不把 `.icloud` 占位符当成正文。读不出、不等了为 nil。
    func loadText(at path: String) async -> String? {
        guard !isCloudOnlyFile(path), let url = urlByLogicalPath[path] else { return nil }
        return try? await Self.loadText(from: url)
    }

    /// 等访问时不占线程，任务取消了马上返回。读不出时返回 nil。
    @concurrent
    static func loadText(from url: URL) async throws(CancellationError) -> String? {
        let access = SecurityScopedFileAccess(url)
        defer { withExtendedLifetime(access) {} }
        do {
            let data = try await FileCoordination.coordinate([.reading(url)]) { try Data(contentsOf: $0.urls[0]) }
            return DecodedDocumentText(decoding: data).text
        } catch let error as CancellationError {
            throw error
        } catch {
            return nil
        }
    }

    // MARK: - 展示用的路径与名字

    /// 重命名输入框的默认展示名：托管根文件夹（含因与本机同名自动加序号的 iCloud 目录）返回磁盘真实文件夹名，
    /// 避免用户未改名直接确认时把云端文件夹真实改名成带序号的名称。
    func editableNameForRename(of logicalPath: String) -> String {
        if let ws = workspace(named: logicalPath), ws.isManagedRootFolder, let rootURL = ws.rootURL {
            return rootURL.lastPathComponent
        }
        return WorkspacePath.name(of: logicalPath)
    }

    /// 供界面展示的路径位置作用域：
    /// - App 内部本机工作区（含其中的本地 Git）归属 `Workspace/`；
    /// - 专属 iCloud 工作区归属 `iCloud/`；
    /// - 工作区外的本机文件夹（含外部 Git）归属 `iPhone/`（iPad 上为 `iPad/`）。
    func displayScope(for logicalPath: String) -> WorkspaceDisplayScope {
        if WorkspacePath.isICloudContainerPath(logicalPath) { return .iCloud }
        if WorkspacePath.isDeviceScopePath(logicalPath) { return .device }
        let wsName = WorkspacePath.workspace(of: logicalPath)
        if let ws = workspace(named: wsName) { return ws.displayScope }
        return .workspace
    }

    func displayScopePrefix(for logicalPath: String) -> String {
        displayScope(for: logicalPath).prefix(localDeviceName: localDevicePrefix)
    }

    /// 供副标题、搜索结果、文稿统计与地址栏编辑态使用的统一展示路径（如 `Workspace/斟酌笔记/a.md`、`Workspace/草稿.md`、`iCloud/草稿.md`、`iPhone/外部文件夹/a.md`）。
    func displayPath(of logicalPath: String) -> String {
        WorkspacePath.displayPath(of: logicalPath, scopePrefix: displayScopePrefix(for: logicalPath))
    }

    /// 供副标题与文稿统计「位置」使用的父路径（根文件夹与根目录散文件本身返回 `Workspace` / `iCloud` / `iPhone` / `iPad`）。
    func displayParent(of logicalPath: String) -> String {
        WorkspacePath.displayParent(of: logicalPath, scopePrefix: displayScopePrefix(for: logicalPath))
    }

    func workspaceDisplayScopes() -> [String: WorkspaceDisplayScope] {
        Dictionary(workspaces.map { ($0.name, $0.displayScope) }, uniquingKeysWith: { first, _ in first })
    }

    /// 磁盘真实文件名（用于拷贝替换时按磁盘名准确关闭目标目录会话，避免外部去重目录 `笔记 2` 与磁盘名 `笔记` 错位）。
    func diskName(for logicalPath: String) -> String {
        urlByLogicalPath[logicalPath]?.lastPathComponent ?? WorkspacePath.name(of: logicalPath)
    }

    /// 在当前索引中按不区分大小写（精确优先）查找已存在的文件或文件夹路径，供远端 iCloud 收藏解析大小写有差异的子路径。
    /// 同时对上好几个时取文件、按名字排在最前的那个。云端来的收藏找不到时每次重新扫描完都要查一遍
    /// （修复重构计划 3E-6 第 4 件），所以只给对得上的那几个比先后，不把整个索引排一遍。
    func existingPathMatchingCaseInsensitively(_ logicalPath: String) -> String? {
        if isFile(logicalPath) || isFolder(logicalPath) {
            return logicalPath
        }
        let inNameOrder: (String, String) -> Bool = { $0.localizedStandardCompare($1) == .orderedAscending }
        if let hit = files.filter({ FileNameCollisionRules.equalsCaseInsensitively($0, logicalPath) }).min(by: inNameOrder) {
            return hit
        }
        return folders.filter { FileNameCollisionRules.equalsCaseInsensitively($0, logicalPath) }.min(by: inNameOrder)
    }

    /// 供旧持久化路径（旧导入目录、外部工作区和虚拟根目录）无缝迁入当前命名空间。
    func migrateLegacyLogicalPath(_ rawPath: String) -> String {
        let path = WorkspacePath.migratingLegacyLooseRootPath(rawPath)
        // 已挂载的外部根保留自己的作用域，即使子项暂时未索引（例如书签失效）。
        if workspace(named: WorkspacePath.workspace(of: path))?.origin == .externalBookmark
            || isFile(path) || isFolder(path) { return path }
        let looseMigrated = WorkspacePath.migratingLegacyImportedPath(path) { isFile($0) || isFolder($0) }
        guard !looseMigrated.isEmpty else { return "" }
        if WorkspacePath.isICloudContainerPath(looseMigrated) || WorkspacePath.isDeviceScopePath(looseMigrated) {
            return looseMigrated
        }
        let wsName = WorkspacePath.workspace(of: looseMigrated)
        // 若本地无该同名根工作区，而外部分区（Device:）存在同名工作区，迁为 Device: 前缀
        if workspace(named: wsName) == nil, !isFile(looseMigrated) {
            let deviceCandidate = WorkspacePath.deviceScopePrefix + looseMigrated
            if workspace(named: WorkspacePath.workspace(of: deviceCandidate)) != nil {
                return deviceCandidate
            }
        }
        return looseMigrated
    }
}
