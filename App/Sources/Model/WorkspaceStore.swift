// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 真实文件夹工作区存储（ADR-007）：
//   · 默认工作区放在 App 自己的文稿目录（Documents/斟酌笔记），在系统「文件」App 可直接看到；
//   · 外部文件夹和独立打开的外部文稿保存安全书签；单文件的访问权限由各文稿会话持有；
//   · 「外部文稿」把两种外来的文稿放在一起（作者定，2026-12-12）：别的 App 交来的拷贝（导入）挪进真文件夹 `Documents/外部文稿`，
//     原地打开的原件（打开）只登记引用，两者列在同一个「外部文稿」下；
//   · 新建、改名、移动、拷贝和永久删除经 NSFileCoordinator；移入「最近删除」由系统自行协调；
//   · 枚举与旧中文设置兼容迁移，且书签暂时失效时保留用户收藏/最近/标签页并引导重新授权。
//
// 这个文件放存储属性、生命周期，和所有会改这些状态的操作：扫描结果的套用、工作区列表的合成、外部文件夹的挂载表、
// 原地打开的外部文稿的登记表、附件设置与根文件夹的身份、iCloud 容器状态与按需下载。其余按职责放在扩展里（修复重构计划 3D）：
//   · WorkspaceStoreTypes.swift：分区、工作区记录、文件操作的结果和报给用户的错误；
//   · WorkspaceStore+Queries.swift：按逻辑路径查地址、类型、子项，展示用的路径和名字；
//   · WorkspaceStore+ExternalFiles.swift：系统交来的单个文稿（拷贝挪进「外部文稿」，原件原地登记）；
//   · WorkspaceStore+ICloud.swift：专属 iCloud 容器的地址判断、首次初始化，同步状态的查询，批量下载；
//   · WorkspaceStore+Scanning.swift：把磁盘扫成一份快照（后台线程上跑的纯函数）；
//   · WorkspaceStore+FileOperations.swift：新建、重新命名、删除；
//   · WorkspaceStore+MoveCopy.swift：导入、移动、拷贝、同名替换；
//   · WorkspaceStore+Coordinator.swift：地址与目录的比较，NSFileCoordinator 底层封装，起不重名的名字。
// 扩展放在别的文件里，这里的存储属性它们只能读（`private(set)`）或者根本看不到（`private`）；要改就调这个文件里的方法。
// 所以每组状态怎么变，在这个文件对应的一节里能看全。

import Foundation
import MarkdownCore
import Observation
import UIKit

private struct SavedBookmark: Codable {
    let id: UUID
    var displayName: String
    var bookmarkData: Data
}

/// 原地打开的外部文稿在登记表里的一条。扩展文件只读（`WorkspaceStore.standaloneBookmarks`）。
struct SavedStandaloneFile: Codable {
    var lastKnownPath: String
    var bookmarkData: Data?
}

@Observable
final class WorkspaceStore {
    private final class InFlightDownload {
        let task: Task<URL, Error>
        let waitForCurrent: Bool
        var needsRescan: Bool
        var waiters: [UUID: CheckedContinuation<URL, Error>] = [:]
        var result: Result<URL, Error>?

        init(task: Task<URL, Error>, waitForCurrent: Bool, needsRescan: Bool) {
            self.task = task
            self.waitForCurrent = waitForCurrent
            self.needsRescan = needsRescan
        }
    }

    /// 存书签、附件设置和「建过默认文件夹」标记的偏好。各个键留在用它的代码旁边，都是私有的。
    let defaults: UserDefaults
    private(set) var workspaces: [WorkspaceRecord] = []
    private(set) var folders: Set<String> = []
    private(set) var files: Set<String> = []
    private(set) var childPaths: [String: [String]] = [:]
    /// 直接位于本地 `Documents/` 或专属 `iCloud/Documents/` 根目录下的平铺散文件（不包假文件夹，作者定 2026-12-14）。
    private(set) var rootLooseFilesBySection: [WorkspaceSection: [String]] = [:]
    private(set) var urlByLogicalPath: [String: URL] = [:]
    private(set) var placeholderURLByLogicalPath: [String: URL] = [:]
    private(set) var diskAvailabilityByLogicalPath: [String: ICloudItemAvailability] = [:]
    private(set) var metadataAvailabilityByPath: [String: ICloudItemAvailability] = [:]
    private(set) var activeDownloadPaths: Set<String> = []
    private(set) var folderSyncStatusByPath: [String: ICloudItemSyncStatus] = [:]
    private(set) var foldersWithDownloadableItems: Set<String> = []
    private(set) var iCloudState: ICloudAvailabilityState = .unavailable(.notSignedIn)
    /// iCloud 工作区与独立外部单文件预计算好的规范化路径键，避免文件树每行渲染在主线程调 `resolvingSymlinksInPath()`。
    @ObservationIgnored private var normalizedKeyByLogicalPath: [String: String] = [:]
    /// 同一路径的并发下载去重表：共享底层下载任务，并在全部等待者都取消时才取消底层下载。
    @ObservationIgnored private var inFlightDownloads: [String: InFlightDownload] = [:]

    /// 正在保持安全作用域访问权限的外部工作区根目录。
    @ObservationIgnored private var scopedURLs: [UUID: URL] = [:]
    /// 通过系统「文件」App 直接打开的独立外部单文件（按逻辑路径索引）。这三份记录一起变，见「原地打开的外部文稿的登记表」一节。
    @ObservationIgnored private(set) var standaloneFileURLs: [String: URL] = [:]
    @ObservationIgnored private(set) var standaloneBookmarks: [String: SavedStandaloneFile] = [:]
    private(set) var unavailableStandaloneFiles: Set<String> = []
    @ObservationIgnored private var externalWorkspaces: [WorkspaceRecord] = []
    @ObservationIgnored private var savedBookmarks: [SavedBookmark] = []
    @ObservationIgnored private var lastShiftedWorkspaceNames: [(old: String, new: String)] = []
    @ObservationIgnored private var appDocumentsIDByName: [String: UUID] = [:]
    @ObservationIgnored private var iCloudDocumentsIDByName: [String: UUID] = [:]
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var needsScan = false
    /// 各根文件夹与根目录散文件的附件设置，键见 `assetSettingsKey(for:)`。
    private var assetFolderSettings: [String: AssetFolderSetting] = [:]

    private static let bookmarksKey = "mdmde_mountedFolderBookmarks_v1"
    private static let standaloneBookmarksKey = "mdmde_standaloneFileBookmarks_v1"
    private static let assetFolderSettingsKey = "mdmde_assetFolderSettings_v1"
    private static let seededKey = "mdmde_didSeedDefaultWorkspace_v1"
    private static let localRootAssetKey = "root:local"
    private static let iCloudRootAssetKey = "root:iCloud"
    private static let builtInWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    private static let legacyLooseFilesWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    private static let standaloneWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000003")!
    private static let legacyICloudLooseFilesWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000004")!
    nonisolated static let defaultWorkspaceName = "斟酌笔记"
    nonisolated static let iCloudDefaultWorkspacePath = WorkspacePath.iCloudLogicalRoot(forFolderName: defaultWorkspaceName)
    /// 「外部文稿」在 App `Documents/` 下的真实文件夹名。
    nonisolated static let standaloneFolderName = "外部文稿"
    /// 「外部文稿」在内部逻辑路径中的带作用域名称（`Device:外部文稿`）。
    nonisolated static let standaloneWorkspaceName = WorkspacePath.deviceLogicalRoot(forFolderName: standaloneFolderName)

    /// 本机路径展示前缀（iPhone 上为 `iPhone`，iPad 上为 `iPad`）。
    let localDevicePrefix: String

    var iCloudDocumentsDirectoryURL: URL? { iCloudState.documentsURL }
    var isICloudContainerAvailable: Bool { iCloudState.isAvailable }
    var isICloudContainerLoading: Bool { iCloudState.isLoading }

    /// 「外部文稿」的真文件夹：别的 App 交来的拷贝挪到这里，「文件」App 里也看得到。
    var externalDocumentsFolderURL: URL {
        documentsDirectoryURL.appending(path: Self.standaloneFolderName, directoryHint: .isDirectory)
    }

    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn"]
    static let plainTextExtensions: Set<String> = [
        "txt", "text", "json", "yaml", "yml", "toml", "xml", "html", "htm", "css", "js", "ts",
        "swift", "py", "sh", "zsh", "csv", "tsv", "tex", "org", "rst",
    ]

    /// 注入的三个磁盘操作（移到「最近删除」、下载云端文件、回收本机副本），测试里换掉。
    let trashItem: @Sendable (URL) throws -> Void
    let downloadUbiquitousItem: @Sendable (URL, URL?, Bool) async throws -> URL
    let evictICloudDirectory: @Sendable (URL) -> Void

    init(
        defaults: UserDefaults = .standard,
        documentsDirectoryURL: URL = .documentsDirectory,
        iCloudDocumentsDirectoryURL: URL? = nil,
        initialICloudState: ICloudAvailabilityState? = nil,
        localDevicePrefix: String? = nil,
        trashItem: @escaping @Sendable (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        },
        downloadUbiquitousItem: (@Sendable (URL, URL?) async throws -> URL)? = nil,
        evictICloudDirectory: @escaping @Sendable (URL) -> Void = { directory in
            ICloudSyncService.evictDownloadedItems(in: directory)
        }
    ) {
        self.localDevicePrefix = localDevicePrefix ?? UIDevice.current.model
        self.trashItem = trashItem
        if let downloadUbiquitousItem {
            self.downloadUbiquitousItem = { logicalURL, placeholderURL, _ in
                try await downloadUbiquitousItem(logicalURL, placeholderURL)
            }
        } else {
            self.downloadUbiquitousItem = { logicalURL, placeholderURL, waitForCurrent in
                try await ICloudSyncService.ensureDownloaded(
                    at: logicalURL,
                    placeholderURL: placeholderURL,
                    waitForCurrent: waitForCurrent
                )
            }
        }
        self.evictICloudDirectory = evictICloudDirectory
        self.defaults = defaults
        self.documentsDirectoryURL = documentsDirectoryURL
        if let initialICloudState {
            self.iCloudState = initialICloudState
        } else if let iCloudDocumentsDirectoryURL {
            self.iCloudState = .available(documentsURL: iCloudDocumentsDirectoryURL)
        } else {
            self.iCloudState = .unavailable(.notSignedIn)
        }
        loadSavedBookmarks()
        loadStandaloneBookmarks()
        loadAssetFolderSettings()
        ensureDefaultWorkspaceSeeded()
        adoptLeftoverInboxCopies()
        reloadExternalWorkspaces()
        applyScanSnapshot(
            Self.buildSnapshot(
                workspaces: makeWorkspaceList(),
                standaloneFiles: standaloneFileURLs,
                documentsDirectoryURL: documentsDirectoryURL,
                iCloudDocumentsDirectoryURL: self.iCloudDocumentsDirectoryURL
            )
        )
    }

    deinit {
        for url in scopedURLs.values {
            url.stopAccessingSecurityScopedResource()
        }
    }

    // MARK: - 默认工作区与首次初始化

    let documentsDirectoryURL: URL

    var builtInRootURL: URL {
        documentsDirectoryURL.appending(path: Self.defaultWorkspaceName, directoryHint: .isDirectory)
    }

    /// 默认工作区「斟酌笔记」（`Documents/斟酌笔记`）当前在磁盘上存在。
    var hasDefaultWorkspace: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: builtInRootURL.path, isDirectory: &isDir) && isDir.boolValue
    }

    private func ensureDefaultWorkspaceSeeded() {
        let fm = FileManager.default
        let docs = documentsDirectoryURL
        let root = builtInRootURL
        try? fm.createDirectory(at: docs, withIntermediateDirectories: true)

        let existingTopLevel = (try? fm.contentsOfDirectory(
            at: docs,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        let didSeedBefore = defaults.bool(forKey: Self.seededKey)
        if fm.fileExists(atPath: root.path) || (didSeedBefore && !existingTopLevel.isEmpty) {
            defaults.set(true, forKey: Self.seededKey)
            return
        }

        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            defaults.set(true, forKey: Self.seededKey)
            let welcome = """
            # 欢迎使用斟酌

            斟酌是写Markdown的编辑器。文稿就是普通的文件，存在这台设备上或你选择的文件夹里，在“文件”App中也能看到。

            ## 从这里开始

            1. **写作**：键盘上方的格式栏可以加粗、改标题、加列表和链接。光标停在链接上时，编辑菜单里可以打开它。
            2. **预览**：轻点眼睛按钮查看排版效果。宽屏上可以左右并排，两边一起滚动；按住眼睛按钮可以换一种预览方式。
            3. **标签页**：每个标签页记得自己的位置和撤销记录。上拉底部的面板或打开边栏，可以浏览全部文件。
            4. **打开文件夹**：在起始页或文件面板里选“打开文件夹…”，就能直接编辑“文件”App中的其他文件夹。
            """
            try TextNormalizer.encode(welcome).write(to: root.appending(path: "欢迎使用斟酌.md"))

            #if DEBUG
            // 调试版保留测试样例复制到默认工作区，便于开发与模拟器验收；Release 构建不打包也不写入用户工作区
            if let samplesDir = Bundle.main.url(forResource: "samples", withExtension: nil) {
                let copyPairs: [(String, String)] = [
                    ("gfm-kitchen-sink.md", "全特性样例.md"),
                    ("cjk-emphasis-cases.md", "CJK强调测试.md"),
                    ("long-100k.md", "10万字长文.md"),
                ]
                for (srcName, dstName) in copyPairs {
                    let src = samplesDir.appending(path: srcName)
                    let dst = root.appending(path: dstName)
                    if fm.fileExists(atPath: src.path), !fm.fileExists(atPath: dst.path) {
                        try? fm.copyItem(at: src, to: dst)
                    }
                }
                let srcAssets = samplesDir.appending(path: "assets", directoryHint: .isDirectory)
                let dstAssets = root.appending(path: "assets", directoryHint: .isDirectory)
                if fm.fileExists(atPath: srcAssets.path), !fm.fileExists(atPath: dstAssets.path) {
                    try? fm.copyItem(at: srcAssets, to: dstAssets)
                }
            }
            #endif
        } catch {
            // 忽略首次初始化偶发失败
        }
    }

    // MARK: - 扫描与文件索引
    // 工作区列表（`workspaces`）和文件索引（`folders`、`files`、`childPaths`、各张地址表）在 `applyScanSnapshot` 里一起整份套上；
    // 改了磁盘的操作做完都调 `rescanAllWorkspacesAsync()`。一次扫描分三步：在主线程上算出现在该有的工作区列表
    // （`makeWorkspaceList`，不换上），在后台按这份列表扫出快照（WorkspaceStore+Scanning.swift，不碰这里的状态），
    // 回到主线程把两样一起套上。中间又来了改动，这一轮的列表和快照一起作废、重来。

    func rescanAllWorkspacesAsync() async {
        needsScan = true
        if let scanTask {
            await scanTask.value
            return
        }
        let task = Task { await self.refreshFileIndex() }
        scanTask = task
        await task.value
    }

    private func refreshFileIndex() async {
        defer { scanTask = nil }
        // 若扫描时又发生文件操作，等待新的扫描结果；旧快照会把已删除、改名的路径写回索引。
        repeat {
            needsScan = false
            // iCloud 容器顶级列举在后台执行，避免主线程同步调 NSFileCoordinator 阻塞或死锁
            let iCloudDocs = iCloudDocumentsDirectoryURL
            let prefetchedICloudTopItems: [URL]?
            if let iCloudDocs {
                prefetchedICloudTopItems = await Task.detached(priority: .userInitiated) {
                    Self.listTopLevelItems(
                        at: iCloudDocs,
                        keys: [.isDirectoryKey, .isHiddenKey, .isPackageKey, .isSymbolicLinkKey]
                    )
                }.value
            } else {
                prefetchedICloudTopItems = nil
            }
            // 列表只算出来，不换上：`workspaces` 还是上一次套上的那份，和现在的文件索引对得上
            let ws = makeWorkspaceList(prefetchedICloudTopItems: prefetchedICloudTopItems)
            let files = standaloneFileURLs
            let docsDir = documentsDirectoryURL
            let snapshot = await Task.detached(priority: .userInitiated) {
                Self.buildSnapshot(
                    workspaces: ws,
                    standaloneFiles: files,
                    documentsDirectoryURL: docsDir,
                    iCloudDocumentsDirectoryURL: iCloudDocs
                )
            }.value
            if !needsScan { applyScanSnapshot(snapshot) }
        } while needsScan
    }

    /// 工作区列表和文件索引一起换上。两样出自同一份快照（快照带着它按着扫的那份列表），所以列表里有的工作区，
    /// 索引里一定有它的名字和内容；界面不会读到只换了一边的时候。
    private func applyScanSnapshot(_ snapshot: ScanSnapshot) {
        workspaces = snapshot.workspaces
        folders = snapshot.folders
        files = snapshot.files
        childPaths = snapshot.childPaths
        rootLooseFilesBySection = snapshot.rootLooseFilesBySection
        urlByLogicalPath = snapshot.urlByLogicalPath
        placeholderURLByLogicalPath = snapshot.placeholderURLByLogicalPath
        diskAvailabilityByLogicalPath = snapshot.availabilityByLogicalPath
        normalizedKeyByLogicalPath = snapshot.normalizedKeyByLogicalPath
        rebuildFolderDownloadSummary()
    }

    // MARK: - 工作区列表
    // 列表只在 `makeWorkspaceList` 里合成：文稿目录和 iCloud 容器里的顶级文件夹、挂载的外部文件夹、「外部文稿」。
    // 合成和换上是两步（修复重构计划 3E-2）：`makeWorkspaceList` 只算、不改 `workspaces`；换上有两处，
    // `applyScanSnapshot`（和文件索引一起）和 `applyWorkspaceListThenRescan`（挂载表变了以后，先于文件索引）。
    //
    // 文稿目录和容器里的文件夹没有存下来的 ID，按磁盘上的文件夹名记在 `appDocumentsIDByName`、`iCloudDocumentsIDByName` 里，
    // 这次运行期间保持不变；改名、删除以后跟着改，见「附件位置与根文件夹的身份」一节。
    // 没见过的文件夹名在合成的时候就记下 ID，不等换上：同一个文件夹不管算了几遍、最后换上的是哪一遍，ID 都是同一个。
    // 算出来又作废的那一遍只是把 ID 先占着，没有人看得到。

    /// 现在该有的工作区列表：读文稿目录和 iCloud 容器的顶层，加上挂载表和「外部文稿」。不改 `workspaces`。
    /// 唯一的副作用是给没见过的文件夹名记下 ID（见上）。
    private func makeWorkspaceList(prefetchedICloudTopItems: [URL]? = nil) -> [WorkspaceRecord] {
        let fm = FileManager.default
        let docs = documentsDirectoryURL
        let keys: [URLResourceKey] = [.isDirectoryKey, .isHiddenKey, .isPackageKey, .isSymbolicLinkKey]
        let topLevelItems = (try? fm.contentsOfDirectory(
            at: docs,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )) ?? []

        var list: [WorkspaceRecord] = []
        // 三分区各自维护独立的逻辑命名空间（本地无前缀、iCloud 带 `iCloud:`、外部带 `Device:`），互不撞名也不漂移
        var localUsedNames: Set<String> = [Self.standaloneFolderName, "Inbox"]
        var knownURLs: [URL] = []

        if hasDefaultWorkspace {
            let stdBuiltIn = canonicalURL(builtInRootURL)
            list.append(WorkspaceRecord(
                id: Self.builtInWorkspaceID,
                name: Self.defaultWorkspaceName,
                section: .workspace,
                rootURL: builtInRootURL,
                origin: .builtIn,
                bookmarkNeedsReauth: false,
                isGitRepository: hasGitDirectory(at: builtInRootURL)
            ))
            localUsedNames.insert(Self.defaultWorkspaceName)
            knownURLs.append(stdBuiltIn)
        }

        var extraDirs: [URL] = []
        for item in topLevelItems {
            let name = item.lastPathComponent
            if name.hasPrefix(".") { continue }
            let values = try? item.resourceValues(forKeys: Set(keys))
            let isDir = (values?.isDirectory == true) && (values?.isPackage != true) && (values?.isSymbolicLink != true)
            if isDir {
                if Self.sameFile(item, builtInRootURL) { continue }
                if name == "Inbox" || name == Self.standaloneFolderName { continue }
                extraDirs.append(item)
            }
        }

        extraDirs.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        for dirURL in extraDirs {
            let rawName = dirURL.lastPathComponent
            let stableID = appDocumentsIDByName[rawName] ?? {
                let id = UUID()
                appDocumentsIDByName[rawName] = id
                return id
            }()
            let uniqueName = makeUniqueWorkspaceName(rawName, existing: &localUsedNames)
            list.append(WorkspaceRecord(
                id: stableID,
                name: uniqueName,
                section: .workspace,
                rootURL: dirURL,
                origin: .appDocumentsFolder,
                bookmarkNeedsReauth: false,
                isGitRepository: hasGitDirectory(at: dirURL)
            ))
            knownURLs.append(canonicalURL(dirURL))
        }

        // 专属 iCloud 容器（平铺顶级文件夹；散文件直接平铺展示在分区根下，不再包「斟酌（根目录）」假文件夹）
        if let iCloudDocs = iCloudDocumentsDirectoryURL {
            // 主线程同步路径绝不调 NSFileCoordinator；异步刷新已通过 prefetchedICloudTopItems 在后台协调列举
            let iCloudTopItems = prefetchedICloudTopItems
                ?? ((try? fm.contentsOfDirectory(at: iCloudDocs, includingPropertiesForKeys: keys, options: [])) ?? [])

            var iCloudDirs: [URL] = []
            for item in iCloudTopItems {
                let rawName = item.lastPathComponent
                if rawName.hasPrefix(".") { continue }
                let values = try? item.resourceValues(forKeys: Set(keys))
                let isDir = (values?.isDirectory == true) && (values?.isPackage != true) && (values?.isSymbolicLink != true)
                if isDir {
                    iCloudDirs.append(item)
                }
            }

            iCloudDirs.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            var iCloudUsedNames: Set<String> = []
            for dirURL in iCloudDirs {
                let rawName = dirURL.lastPathComponent
                let stableID = iCloudDocumentsIDByName[rawName] ?? {
                    let id = UUID()
                    iCloudDocumentsIDByName[rawName] = id
                    return id
                }()
                let uniqueFolderName = makeUniqueWorkspaceName(rawName, existing: &iCloudUsedNames)
                let logicalName = WorkspacePath.iCloudLogicalRoot(forFolderName: uniqueFolderName)
                let hasGit = hasGitDirectory(at: dirURL)
                list.append(WorkspaceRecord(
                    id: stableID,
                    name: logicalName,
                    section: .iCloud,
                    rootURL: dirURL,
                    origin: .iCloudDocumentsFolder,
                    bookmarkNeedsReauth: false,
                    hasGitInsideICloudWarning: hasGit
                ))
                knownURLs.append(canonicalURL(dirURL))
            }
        }

        // 外部挂载工作区与「外部文稿」使用独立的 `Device:` 内部作用域前缀，增删同名本地目录不会导致外部路径漂移
        var deviceUsedNames: Set<String> = [Self.standaloneFolderName]
        for ext in externalWorkspaces {
            if let extRoot = ext.rootURL, knownURLs.contains(where: { Self.sameFile($0, extRoot) }) {
                continue
            }
            var copy = ext
            let uniqueDeviceName = makeUniqueWorkspaceName(WorkspacePath.stripScopePrefix(ext.name), existing: &deviceUsedNames)
            copy.name = WorkspacePath.deviceLogicalRoot(forFolderName: uniqueDeviceName)
            list.append(copy)
            if let std = copy.rootURL.map(canonicalURL) {
                knownURLs.append(std)
            }
        }

        let externalFolder = externalDocumentsFolderURL
        let externalFolderItems = (try? fm.contentsOfDirectory(atPath: externalFolder.path))?
            .filter { !$0.hasPrefix(".") } ?? []
        if !standaloneFileURLs.isEmpty || !externalFolderItems.isEmpty {
            list.append(WorkspaceRecord(
                id: Self.standaloneWorkspaceID,
                name: Self.standaloneWorkspaceName,
                section: .device,
                rootURL: externalFolderItems.isEmpty ? nil : externalFolder,
                origin: .externalSingleFiles,
                bookmarkNeedsReauth: false
            ))
        }

        return list
    }

    /// 挂载表变了以后（挂载、重新授权、卸载）：列表马上换上，文件索引等随后的重新扫描。
    /// 这是 `workspaces` 唯一一处不跟文件索引一起换的地方，中间那一小段两边对不上：刚挂上的文件夹已经在列表里、
    /// 索引里还没有，刚卸掉的反过来。3E-2 没有动这个先后：卸载时安全作用域已经放掉了，列表里不该还留着它。
    private func applyWorkspaceListThenRescan() async {
        workspaces = makeWorkspaceList()
        await rescanAllWorkspacesAsync()
    }

    private func makeUniqueWorkspaceName(_ preferred: String, existing: inout Set<String>) -> String {
        let base = preferred.isEmpty ? "外部文件夹" : preferred
        if !FileNameCollisionRules.containsCaseInsensitively(base, in: existing) {
            existing.insert(base)
            return base
        }
        var n = 2
        while FileNameCollisionRules.containsCaseInsensitively("\(base) \(n)", in: existing) { n += 1 }
        let candidate = "\(base) \(n)"
        existing.insert(candidate)
        return candidate
    }

    private func hasGitDirectory(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appending(path: ".git").path)
    }

    // MARK: - 外部文件夹的挂载表
    // `savedBookmarks` 是存进偏好的书签，`externalWorkspaces` 是解析出来的工作区记录，`scopedURLs` 是正占着安全作用域的根目录：
    // 放进 `scopedURLs` 的地址都已经 `startAccessingSecurityScopedResource()` 成功，拿出来时一定配一次 stop。
    // 这三份只在这一节里改（加载、挂载、重新授权、卸载），所以挂载和卸载没有搬去扩展文件。
    // 改完以后调 `applyWorkspaceListThenRescan()`，工作区列表和文件索引才跟上。

    private func loadSavedBookmarks() {
        guard let data = defaults.data(forKey: Self.bookmarksKey),
              let decoded = try? JSONDecoder().decode([SavedBookmark].self, from: data)
        else { return }
        savedBookmarks = decoded
    }

    private func persistBookmarks() {
        if let data = try? JSONEncoder().encode(savedBookmarks) {
            defaults.set(data, forKey: Self.bookmarksKey)
        }
    }

    /// 把存下来的书签重新解析一遍：`scopedURLs` 整表放掉重建，`externalWorkspaces` 换成新解析出来的。
    /// 不动 `workspaces`，调用方接着合成列表（`init`）或者调 `applyWorkspaceListThenRescan()`（挂载、卸载）。
    private func reloadExternalWorkspaces() {
        for url in scopedURLs.values {
            url.stopAccessingSecurityScopedResource()
        }
        scopedURLs.removeAll()

        var resolvedExternal: [WorkspaceRecord] = []
        var updatedBookmarks = savedBookmarks
        var bookmarkDirty = false

        for idx in updatedBookmarks.indices {
            let item = updatedBookmarks[idx]
            var isStale = false
            do {
                let url = try URL(
                    resolvingBookmarkData: item.bookmarkData,
                    options: [],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                let accessed = url.startAccessingSecurityScopedResource()
                let readable = isDirectoryReadable(at: url, hasSecurityScope: accessed)
                if accessed {
                    scopedURLs[item.id] = url
                }
                if isStale && accessed {
                    if let refreshed = try? createBookmarkData(for: url) {
                        updatedBookmarks[idx].bookmarkData = refreshed
                        bookmarkDirty = true
                    }
                }
                let isGit = readable ? hasGitDirectory(at: url) : false
                resolvedExternal.append(WorkspaceRecord(
                    id: item.id,
                    name: item.displayName,
                    section: .device,
                    rootURL: readable ? url : nil,
                    origin: .externalBookmark,
                    bookmarkNeedsReauth: !readable,
                    isGitRepository: isGit
                ))
            } catch {
                resolvedExternal.append(WorkspaceRecord(
                    id: item.id,
                    name: item.displayName,
                    section: .device,
                    rootURL: nil,
                    origin: .externalBookmark,
                    bookmarkNeedsReauth: true
                ))
            }
        }

        if bookmarkDirty {
            savedBookmarks = updatedBookmarks
            persistBookmarks()
        }
        externalWorkspaces = resolvedExternal
    }

    private func friendlyFolderName(for url: URL) -> String {
        if let localized = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName,
           !localized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            if localized == "File Provider Storage" { return "本地文件" }
            if localized == "com~apple~CloudDocs" { return "iCloud云盘" }
            return localized
        }
        let raw = url.lastPathComponent
        if raw == "File Provider Storage" { return "本地文件" }
        if raw == "com~apple~CloudDocs" { return "iCloud云盘" }
        return raw.isEmpty ? "外部文件夹" : raw
    }

    private func isDirectoryReadable(at url: URL, hasSecurityScope: Bool) -> Bool {
        let fm = FileManager.default
        if fm.isReadableFile(atPath: url.path) { return true }
        if hasSecurityScope && fm.fileExists(atPath: url.path) { return true }
        if (try? fm.contentsOfDirectory(atPath: url.path)) != nil { return true }
        var coordError: NSError?
        var readable = false
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { coordinated in
            readable = (try? fm.contentsOfDirectory(atPath: coordinated.path)) != nil || fm.fileExists(atPath: coordinated.path)
        }
        return readable
    }

    private func createBookmarkData(for url: URL) throws -> Data {
        do {
            return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
    }

    @discardableResult
    func mountExternalFolder(url: URL, replacingWorkspaceID: UUID? = nil) async throws -> WorkspaceRecord {
        let accessed = url.startAccessingSecurityScopedResource()
        var transferredScopeToStore = false
        defer {
            if accessed && !transferredScopeToStore {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let canonical = canonicalURL(url)
        let docsCanonical = canonicalURL(documentsDirectoryURL)

        // 绝不允许把 App 自身 Documents/（含空目录、Inbox、外部文稿或任意多层子目录）挂载为外部书签，杜绝同文件双会话
        if Self.isSameOrDescendant(canonical, of: docsCanonical) {
            await rescanAllWorkspacesAsync()
            if let matched = workspaces.first(where: {
                !$0.isExternalBookmark && $0.rootURL.map { Self.isSameOrDescendant(canonical, of: $0) } == true
            }) {
                return matched
            }
            if let firstLocal = workspaces.first(where: { $0.section == .workspace }) {
                return firstLocal
            }
            throw BuiltInWorkspaceAlreadyManagedError.localDocumentsRoot
        }
        if let iCloudDocs = iCloudDocumentsDirectoryURL,
           Self.isSameOrDescendant(canonical, of: iCloudDocs)
        {
            await rescanAllWorkspacesAsync()
            if let matched = workspaces.first(where: {
                $0.isICloudContainerWorkspace && $0.rootURL.map { Self.isSameOrDescendant(canonical, of: $0) } == true
            }) {
                return matched
            }
            if let firstICloud = workspaces.first(where: { $0.isICloudContainerWorkspace }) {
                return firstICloud
            }
            // 空容器本身不挂载为外部书签
            throw BuiltInWorkspaceAlreadyManagedError.iCloudDocumentsRoot
        }
        if isOwnICloudContainerURL(url), !isICloudContainerAvailable {
            throw ICloudDriveDisabledError.folder
        }
        if isExternalICloudURL(url) {
            throw ExternalICloudNotAllowedError.folder
        }

        let previousExternalNamesByID = Dictionary(
            uniqueKeysWithValues: workspaces.filter(\.isExternalBookmark).map { ($0.id, $0.name) }
        )
        let displayName = friendlyFolderName(for: url)
        let bookmarkData = try? createBookmarkData(for: url)
        let targetID: UUID

        if let data = bookmarkData {
            if let existing = externalWorkspaces.first(where: {
                $0.id != replacingWorkspaceID && $0.rootURL.map { Self.sameFile($0, canonical) } == true
            }), let existingIdx = savedBookmarks.firstIndex(where: { $0.id == existing.id }) {
                // 重新授权时选中了另一已挂载的同目录：移除重复的失效书签，复用既有工作区 ID 避免双份挂载。
                savedBookmarks[existingIdx].displayName = displayName
                savedBookmarks[existingIdx].bookmarkData = data
                if let replacingID = replacingWorkspaceID {
                    if let old = scopedURLs.removeValue(forKey: replacingID) {
                        old.stopAccessingSecurityScopedResource()
                    }
                    savedBookmarks.removeAll { $0.id == replacingID }
                }
                targetID = existing.id
            } else if let replacingID = replacingWorkspaceID,
                      let idx = savedBookmarks.firstIndex(where: { $0.id == replacingID })
            {
                savedBookmarks[idx].displayName = displayName
                savedBookmarks[idx].bookmarkData = data
                targetID = replacingID
            } else if let existing = externalWorkspaces.first(where: { $0.rootURL.map { Self.sameFile($0, canonical) } == true }),
                      let idx = savedBookmarks.firstIndex(where: { $0.id == existing.id })
            {
                savedBookmarks[idx].displayName = displayName
                savedBookmarks[idx].bookmarkData = data
                targetID = existing.id
            } else {
                let newID = UUID()
                savedBookmarks.append(SavedBookmark(id: newID, displayName: displayName, bookmarkData: data))
                targetID = newID
            }

            persistBookmarks()
            reloadExternalWorkspaces()

            if let extIdx = externalWorkspaces.firstIndex(where: { $0.id == targetID }),
               externalWorkspaces[extIdx].bookmarkNeedsReauth,
               isDirectoryReadable(at: url, hasSecurityScope: accessed)
            {
                if accessed {
                    if let old = scopedURLs.removeValue(forKey: targetID) {
                        old.stopAccessingSecurityScopedResource()
                    }
                    scopedURLs[targetID] = url
                    transferredScopeToStore = true
                }
                externalWorkspaces[extIdx].rootURL = url
                externalWorkspaces[extIdx].section = .device
                externalWorkspaces[extIdx].isGitRepository = hasGitDirectory(at: url)
                externalWorkspaces[extIdx].hasGitInsideICloudWarning = false
                externalWorkspaces[extIdx].bookmarkNeedsReauth = false
            }
        } else {
            guard isDirectoryReadable(at: url, hasSecurityScope: accessed) else {
                throw CocoaError(.fileReadNoPermission)
            }
            let isGit = hasGitDirectory(at: url)
            if let existingIdx = externalWorkspaces.firstIndex(where: {
                $0.id != replacingWorkspaceID && $0.rootURL.map { Self.sameFile($0, canonical) } == true
            }) {
                targetID = externalWorkspaces[existingIdx].id
                externalWorkspaces[existingIdx].name = displayName
                externalWorkspaces[existingIdx].rootURL = url
                externalWorkspaces[existingIdx].section = .device
                externalWorkspaces[existingIdx].isGitRepository = isGit
                externalWorkspaces[existingIdx].hasGitInsideICloudWarning = false
                externalWorkspaces[existingIdx].bookmarkNeedsReauth = false
                if let replacingID = replacingWorkspaceID {
                    if let old = scopedURLs.removeValue(forKey: replacingID) {
                        old.stopAccessingSecurityScopedResource()
                    }
                    externalWorkspaces.removeAll { $0.id == replacingID }
                    savedBookmarks.removeAll { $0.id == replacingID }
                    persistBookmarks()
                }
            } else if let existingIdx = externalWorkspaces.firstIndex(where: { $0.rootURL.map { Self.sameFile($0, canonical) } == true }) {
                targetID = externalWorkspaces[existingIdx].id
                externalWorkspaces[existingIdx].name = displayName
                externalWorkspaces[existingIdx].rootURL = url
                externalWorkspaces[existingIdx].section = .device
                externalWorkspaces[existingIdx].isGitRepository = isGit
                externalWorkspaces[existingIdx].hasGitInsideICloudWarning = false
                externalWorkspaces[existingIdx].bookmarkNeedsReauth = false
            } else {
                targetID = replacingWorkspaceID ?? UUID()
                externalWorkspaces.removeAll { $0.id == targetID }
                externalWorkspaces.append(WorkspaceRecord(
                    id: targetID,
                    name: displayName,
                    section: .device,
                    rootURL: url,
                    origin: .externalBookmark,
                    bookmarkNeedsReauth: false,
                    isGitRepository: isGit
                ))
            }
            if accessed {
                if let old = scopedURLs.removeValue(forKey: targetID) {
                    old.stopAccessingSecurityScopedResource()
                }
                scopedURLs[targetID] = url
                transferredScopeToStore = true
            }
        }

        await applyWorkspaceListThenRescan()
        recordShiftedExternalWorkspaceNames(
            previousNamesByID: previousExternalNamesByID,
            mergedReplacedID: (replacingWorkspaceID != nil && replacingWorkspaceID != targetID) ? replacingWorkspaceID : nil,
            mergedIntoID: targetID
        )

        if let record = workspaces.first(where: { $0.id == targetID })
            ?? workspaces.first(where: { $0.rootURL.map { Self.sameFile($0, canonical) } == true })
        {
            return record
        }
        throw CocoaError(.fileNoSuchFile)
    }

    /// 移除已挂载的外部工作区（调用方须先完成打开会话的保存与关闭，再调用本方法释放安全作用域）。
    func unmountExternalWorkspace(named name: String) async -> Bool {
        guard let ws = workspaces.first(where: { $0.name == name && $0.isExternalBookmark }) else { return false }
        let previousExternalNamesByID = Dictionary(
            uniqueKeysWithValues: workspaces.filter(\.isExternalBookmark).map { ($0.id, $0.name) }
        )
        if let url = scopedURLs.removeValue(forKey: ws.id) {
            url.stopAccessingSecurityScopedResource()
        }
        savedBookmarks.removeAll { $0.id == ws.id }
        persistBookmarks()
        if assetFolderSettings.removeValue(forKey: assetSettingsKey(for: ws)) != nil {
            persistAssetFolderSettings()
        }
        reloadExternalWorkspaces()
        await applyWorkspaceListThenRescan()
        recordShiftedExternalWorkspaceNames(previousNamesByID: previousExternalNamesByID)
        return true
    }

    /// 取出最近一次挂载/重授权/卸载导致的外部工作区逻辑名变化，供上层同步迁移会话、标签页与收藏路径。
    func consumeShiftedWorkspaceNames() -> [(old: String, new: String)] {
        defer { lastShiftedWorkspaceNames.removeAll() }
        return lastShiftedWorkspaceNames
    }

    private func recordShiftedExternalWorkspaceNames(
        previousNamesByID: [UUID: String],
        mergedReplacedID: UUID? = nil,
        mergedIntoID: UUID? = nil
    ) {
        var shifted: [(old: String, new: String)] = []
        for ws in workspaces where ws.isExternalBookmark {
            if let oldName = previousNamesByID[ws.id], oldName != ws.name {
                shifted.append((old: oldName, new: ws.name))
            }
        }
        if let mergedReplacedID,
           let oldReplacedName = previousNamesByID[mergedReplacedID],
           let mergedIntoID,
           let target = workspaces.first(where: { $0.id == mergedIntoID }),
           oldReplacedName != target.name
        {
            shifted.append((old: oldReplacedName, new: target.name))
        }
        lastShiftedWorkspaceNames = shifted
    }

    // MARK: - 原地打开的外部文稿的登记表
    // `standaloneBookmarks` 是登记表本身（存进偏好），`standaloneFileURLs` 是其中现在打得开的，
    // `unavailableStandaloneFiles` 是其中打不开、等用户重新选的。三份一起变，只在这一节里改；
    // 接文稿的流程在 WorkspaceStore+ExternalFiles.swift，那边只读它们。

    private func loadStandaloneBookmarks() {
        guard let data = defaults.data(forKey: Self.standaloneBookmarksKey),
              let saved = try? JSONDecoder().decode([String: SavedStandaloneFile].self, from: data)
        else { return }

        var migrated: [String: SavedStandaloneFile] = [:]
        var changed = false
        for (rawPath, record) in saved {
            // 迁移旧版无前缀键 `外部文稿/...` → `Device:外部文稿/...`
            let path: String
            if rawPath.hasPrefix(Self.standaloneFolderName + "/") {
                path = Self.standaloneWorkspaceName + String(rawPath.dropFirst(Self.standaloneFolderName.count))
                changed = true
            } else {
                path = rawPath
            }
            migrated[path] = record
        }
        standaloneBookmarks = migrated
        for (path, record) in migrated {
            var isStale = false
            if let bookmark = record.bookmarkData,
               let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale)
            {
                let access = SecurityScopedFileAccess(url)
                defer { withExtendedLifetime(access) {} }
                let logicalURL = ICloudPlaceholder.logicalURL(fromDiskURL: url)
                standaloneBookmarks[path]?.lastKnownPath = canonicalURL(logicalURL).path
                let accessible = FileManager.default.isReadableFile(atPath: logicalURL.path)
                guard accessible else {
                    unavailableStandaloneFiles.insert(path)
                    continue
                }
                standaloneFileURLs[path] = logicalURL
                if isStale, let renewed = try? url.bookmarkData(options: .minimalBookmark) {
                    standaloneBookmarks[path]?.bookmarkData = renewed
                    changed = true
                }
                continue
            }
            unavailableStandaloneFiles.insert(path)
        }
        if changed {
            persistStandaloneBookmarks()
        }
    }

    private func persistStandaloneBookmarks() {
        if let data = try? JSONEncoder().encode(standaloneBookmarks) {
            defaults.set(data, forKey: Self.standaloneBookmarksKey)
        }
    }

    /// 登记一篇原地打开的外部文稿，或者更新已经登记的这一条（重新选了原件、续了书签），存进偏好。
    /// `oldPath` 是它原来登记的路径：原件在外面被改名、移走以后，旧的那一条在同一步里取下。调用方随后重新扫描。
    func registerStandaloneFile(
        at path: String, url: URL, lastKnownPath: String, bookmarkData: Data?, replacing oldPath: String? = nil
    ) {
        if let oldPath {
            standaloneBookmarks.removeValue(forKey: oldPath)
            standaloneFileURLs.removeValue(forKey: oldPath)
            unavailableStandaloneFiles.remove(oldPath)
        }
        standaloneFileURLs[path] = url
        standaloneBookmarks[path] = SavedStandaloneFile(lastKnownPath: lastKnownPath, bookmarkData: bookmarkData)
        unavailableStandaloneFiles.remove(path)
        persistStandaloneBookmarks()
    }

    /// 取下一条登记，存进偏好。只取下引用，原件不动。调用方随后重新扫描。
    func removeStandaloneSingleFile(at logicalPath: String) {
        standaloneBookmarks.removeValue(forKey: logicalPath)
        standaloneFileURLs.removeValue(forKey: logicalPath)
        unavailableStandaloneFiles.remove(logicalPath)
        persistStandaloneBookmarks()
    }

    // MARK: - 附件位置与根文件夹的身份（每个根文件夹各自设置，MarkdownCore.AssetFolderRules）

    /// 文档目录与 iCloud 容器里的文件夹每次启动都拿到新的 ID，按各自前缀加文件夹名记；别的根文件夹按 ID 记。
    private func assetSettingsKey(for workspace: WorkspaceRecord) -> String {
        Self.assetSettingsKey(origin: workspace.origin, folderName: workspace.rootURL?.lastPathComponent, id: workspace.id)
    }

    /// 同上，给手里没有现成记录的根文件夹用：改名以后的新名字、刚删掉的那一个。键的拼法只在这里。
    private static func assetSettingsKey(origin: WorkspaceOrigin, folderName: String?, id: UUID) -> String {
        switch origin {
        case .appDocumentsFolder:
            if let folderName { return "folder:" + folderName }
        case .iCloudDocumentsFolder:
            if let folderName { return "icloud-folder:" + folderName }
        case .builtIn, .externalBookmark, .externalSingleFiles:
            break
        }
        return "id:" + id.uuidString
    }

    /// 文稿目录或 iCloud 容器里的根文件夹在磁盘上改了名（`oldName`、`newName` 是磁盘上的文件夹名）：
    /// 它的 ID 和附件设置跟到新名字上。调用方已经改好磁盘，随后重新扫描。
    func managedRootFolderDidRename(_ workspace: WorkspaceRecord, from oldName: String, to newName: String) {
        let newKey: String
        if workspace.isAppDocumentsFolder {
            if let existingID = appDocumentsIDByName.removeValue(forKey: oldName) {
                appDocumentsIDByName[newName] = existingID
            }
            // 改成「斟酌笔记」以后它就是内置的默认工作区，设置的键跟着换成内置的那一个，防止自定义附件目录丢失
            newKey = newName == Self.defaultWorkspaceName
                ? Self.assetSettingsKey(origin: .builtIn, folderName: newName, id: Self.builtInWorkspaceID)
                : Self.assetSettingsKey(origin: .appDocumentsFolder, folderName: newName, id: workspace.id)
        } else if workspace.isICloudDocumentsFolder {
            if let existingID = iCloudDocumentsIDByName.removeValue(forKey: oldName) {
                iCloudDocumentsIDByName[newName] = existingID
            }
            newKey = Self.assetSettingsKey(origin: .iCloudDocumentsFolder, folderName: newName, id: workspace.id)
        } else {
            return
        }
        let oldKey = Self.assetSettingsKey(origin: workspace.origin, folderName: oldName, id: workspace.id)
        if let setting = assetFolderSettings.removeValue(forKey: oldKey) {
            assetFolderSettings[newKey] = setting
            persistAssetFolderSettings()
        }
    }

    /// 文稿目录或 iCloud 容器里的根文件夹删掉了（`folderName` 是磁盘上的文件夹名）：忘掉它的 ID 和附件设置，
    /// 以后再建的同名文件夹是新的。别的根文件夹不归这里管（外部文件夹卸载时清设置，见 `unmountExternalWorkspace`）。
    func managedRootFolderWasDeleted(_ workspace: WorkspaceRecord, folderName: String) {
        if workspace.isAppDocumentsFolder {
            appDocumentsIDByName.removeValue(forKey: folderName)
        } else if workspace.isICloudDocumentsFolder {
            iCloudDocumentsIDByName.removeValue(forKey: folderName)
        } else {
            return
        }
        let key = Self.assetSettingsKey(origin: workspace.origin, folderName: folderName, id: workspace.id)
        if assetFolderSettings.removeValue(forKey: key) != nil {
            persistAssetFolderSettings()
        }
    }

    func assetFolderSetting(for workspace: WorkspaceRecord) -> AssetFolderSetting {
        assetFolderSettings[assetSettingsKey(for: workspace)] ?? .standard
    }

    func setAssetFolderSetting(_ setting: AssetFolderSetting, for workspace: WorkspaceRecord) {
        assetFolderSettings[assetSettingsKey(for: workspace)] = setting
        persistAssetFolderSettings()
    }

    /// 本地/iCloud 根目录散文件的附件设置（去掉虚拟「斟酌（根目录）」后独立配置并禁用保留名）。
    func rootLooseAssetFolderSetting(isICloud: Bool) -> AssetFolderSetting {
        let key = isICloud ? Self.iCloudRootAssetKey : Self.localRootAssetKey
        if let setting = assetFolderSettings[key] {
            return setting
        }
        // 兼容迁移旧版 `斟酌（根目录）` 的附件设置
        let legacyKey = "id:" + (isICloud ? Self.legacyICloudLooseFilesWorkspaceID : Self.legacyLooseFilesWorkspaceID).uuidString
        return assetFolderSettings[legacyKey] ?? .standard
    }

    func setRootLooseAssetFolderSetting(_ setting: AssetFolderSetting, isICloud: Bool) {
        let key = isICloud ? Self.iCloudRootAssetKey : Self.localRootAssetKey
        assetFolderSettings[key] = setting
        persistAssetFolderSettings()
    }

    /// 文稿所在根文件夹或根目录的附件设置。外部文稿（原地打开的原件和别的 App 交来的拷贝）不加附件，返回 nil。
    func assetFolderSetting(forDocument path: String) -> AssetFolderSetting? {
        if isStandaloneFile(at: path) { return nil }
        if WorkspacePath.parent(of: path).isEmpty {
            return rootLooseAssetFolderSetting(isICloud: WorkspacePath.isICloudContainerPath(path))
        }
        guard let workspace = workspace(named: WorkspacePath.workspace(of: path)),
              !workspace.isExternalSingleFiles
        else { return nil }
        return assetFolderSetting(for: workspace)
    }

    private func loadAssetFolderSettings() {
        guard let data = defaults.data(forKey: Self.assetFolderSettingsKey),
              let saved = try? JSONDecoder().decode([String: AssetFolderSetting].self, from: data)
        else { return }
        assetFolderSettings = saved
    }

    private func persistAssetFolderSettings() {
        if let data = try? JSONEncoder().encode(assetFolderSettings) {
            defaults.set(data, forKey: Self.assetFolderSettingsKey)
        }
    }

    // MARK: - iCloud 容器状态与按需下载
    // 容器状态、实时元数据、正在进行的下载和文件夹的汇总都在这一节里改；同步状态的只读查询在 WorkspaceStore+ICloud.swift。
    // `activeDownloadPaths` 和 `inFlightDownloads` 一起增减，每次变了都重算文件夹的汇总（`rebuildFolderDownloadSummary`）。

    func updateICloudState(_ state: ICloudAvailabilityState) async {
        let changed = iCloudState != state
        iCloudState = state
        if !state.isAvailable {
            metadataAvailabilityByPath.removeAll()
        }
        if changed || state.isAvailable {
            await rescanAllWorkspacesAsync()
        }
    }

    func applyMetadataAvailability(_ availabilities: [String: ICloudItemAvailability]) {
        metadataAvailabilityByPath = availabilities
        // 若实时元数据已明确回报 `.current` 且本地内容齐备，清掉陈旧的磁盘 `.uploading`/`.outdated`/`.error` 缓存，防止徽标卡死
        for (logicalPath, diskAvail) in diskAvailabilityByLogicalPath {
            guard diskAvail.syncStatus == .uploading || diskAvail.syncStatus == .outdated || diskAvail.syncStatus == .error,
                  !diskAvail.isMissingLocalContent,
                  let key = normalizedKeyByLogicalPath[logicalPath],
                  let meta = availabilities[key],
                  meta.syncStatus == .current,
                  !meta.isMissingLocalContent
            else { continue }
            diskAvailabilityByLogicalPath.removeValue(forKey: logicalPath)
        }
        rebuildFolderDownloadSummary()
    }

    func fileAvailability(for logicalPath: String) -> ICloudItemAvailability {
        let disk = diskAvailabilityByLogicalPath[logicalPath] ?? .localCurrent
        var combined: ICloudItemAvailability
        if let key = normalizedKeyByLogicalPath[logicalPath],
           let meta = metadataAvailabilityByPath[key]
        {
            combined = ICloudItemAvailability.merged(disk, meta)
        } else {
            combined = disk
        }
        if activeDownloadPaths.contains(logicalPath) {
            return ICloudItemAvailability(
                syncStatus: .downloading,
                isMissingLocalContent: combined.isMissingLocalContent || placeholderURLByLogicalPath[logicalPath] != nil,
                canRequestDownload: false,
                downloadProgress: combined.downloadProgress
            )
        }
        return combined
    }

    private func rebuildFolderDownloadSummary() {
        var summaryByFolder: [String: ICloudItemSyncStatus] = [:]
        var downloadableFolders: Set<String> = []

        var candidatePaths = Set(diskAvailabilityByLogicalPath.keys)
        candidatePaths.formUnion(activeDownloadPaths)
        candidatePaths.formUnion(placeholderURLByLogicalPath.keys)
        if !metadataAvailabilityByPath.isEmpty {
            for (logicalPath, normalizedKey) in normalizedKeyByLogicalPath {
                if let meta = metadataAvailabilityByPath[normalizedKey],
                   meta.syncStatus != .current || meta.isMissingLocalContent || meta.canRequestDownload
                {
                    candidatePaths.insert(logicalPath)
                }
            }
        }

        for path in candidatePaths where files.contains(path) {
            let avail = fileAvailability(for: path)
            let status = avail.syncStatus
            let canDownload = avail.canRequestDownload || avail.isMissingLocalContent
            guard status != .current || canDownload else { continue }
            for ancestor in WorkspacePath.ancestors(of: path) {
                if status != .current {
                    if let existing = summaryByFolder[ancestor] {
                        summaryByFolder[ancestor] = ICloudItemSyncStatus.merged(existing, status)
                    } else {
                        summaryByFolder[ancestor] = status
                    }
                }
                if canDownload && status != .downloading {
                    downloadableFolders.insert(ancestor)
                }
            }
        }

        folderSyncStatusByPath = summaryByFolder
        foldersWithDownloadableItems = downloadableFolders
    }

    /// 确保云端文件下载到位；同路径并发请求自动共享同一底层下载任务，单个调用取消不会误伤其他等待者。
    /// `waitForCurrent` 为 true 时（如用户显式点「立即下载」），即使已有旧版本地副本（`.outdated`）也等待最新版到位。
    @discardableResult
    func ensureDownloaded(
        path: String,
        waitForCurrent: Bool = false,
        rescanOnComplete: Bool = true
    ) async throws -> URL {
        guard let logicalURL = urlByLogicalPath[path] else {
            throw CocoaError(.fileNoSuchFile)
        }

        let entry: InFlightDownload
        if let existing = inFlightDownloads[path],
           !existing.task.isCancelled,
           (!waitForCurrent || existing.waitForCurrent)
        {
            if rescanOnComplete {
                existing.needsRescan = true
            }
            entry = existing
        } else {
            let placeholder = placeholderURLByLogicalPath[path]
            let cachedAvail = fileAvailability(for: path)
            let diskAvail = ICloudSyncService.diskAvailability(forLogicalURL: logicalURL, placeholderURL: placeholder)
            let isMissing = placeholder != nil || cachedAvail.isMissingLocalContent || diskAvail.isMissingLocalContent
            let needsUpdate = waitForCurrent && (cachedAvail.canRequestDownload || diskAvail.canRequestDownload)
            if !isMissing && !needsUpdate {
                if cachedAvail.canRequestDownload || diskAvail.canRequestDownload {
                    ICloudSyncService.triggerDownloadIfNeeded(at: logicalURL, placeholderURL: nil)
                }
                return logicalURL
            }

            let downloader = downloadUbiquitousItem
            let sharedTask = Task { () throws -> URL in
                try await downloader(logicalURL, placeholder, waitForCurrent)
            }
            let created = InFlightDownload(task: sharedTask, waitForCurrent: waitForCurrent, needsRescan: rescanOnComplete)
            inFlightDownloads[path] = created
            activeDownloadPaths.insert(path)
            rebuildFolderDownloadSummary()
            entry = created

            Task { @MainActor [weak self] in
                let outcome: Result<URL, Error>
                do {
                    let readyURL = try await sharedTask.value
                    if let self, self.inFlightDownloads[path] === created {
                        self.markDownloadSucceeded(path: path)
                        if created.needsRescan {
                            await self.rescanAllWorkspacesAsync()
                        }
                    }
                    outcome = .success(readyURL)
                } catch {
                    if let self, self.inFlightDownloads[path] === created {
                        self.markDownloadFailed(path: path, error: error)
                    }
                    outcome = .failure(error)
                }
                if let self, self.inFlightDownloads[path] === created {
                    self.inFlightDownloads.removeValue(forKey: path)
                    self.activeDownloadPaths.remove(path)
                    self.rebuildFolderDownloadSummary()
                }
                created.result = outcome
                let pending = created.waiters
                created.waiters.removeAll()
                for continuation in pending.values {
                    continuation.resume(with: outcome)
                }
            }
        }

        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let settled = entry.result {
                    continuation.resume(with: settled)
                    return
                }
                if Task.isCancelled {
                    continuation.resume(throwing: ICloudDownloadError.cancelled)
                    cancelDownloadWaiter(path: path, entry: entry, waiterID: waiterID)
                    return
                }
                entry.waiters[waiterID] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelDownloadWaiter(path: path, entry: entry, waiterID: waiterID)
            }
        }
    }

    private func cancelDownloadWaiter(path: String, entry: InFlightDownload, waiterID: UUID) {
        if let continuation = entry.waiters.removeValue(forKey: waiterID) {
            continuation.resume(throwing: ICloudDownloadError.cancelled)
        }
        if entry.waiters.isEmpty, entry.result == nil {
            entry.task.cancel()
        }
    }

    private func markDownloadSucceeded(path: String) {
        diskAvailabilityByLogicalPath.removeValue(forKey: path)
        // 立刻移除旧 `.icloud` 占位符记录，避免合并下载完成前 `isCloudOnlyFile` 仍误判为云端文件
        placeholderURLByLogicalPath.removeValue(forKey: path)
        // 立刻清除 NSMetadataQuery 尚未刷新前的旧未下载/下载中/出错记录，避免下载完短暂误报未下载
        if let key = normalizedKeyByLogicalPath[path],
           let oldMeta = metadataAvailabilityByPath[key],
           oldMeta.isMissingLocalContent || oldMeta.syncStatus == .downloading || oldMeta.syncStatus == .error || oldMeta.syncStatus == .outdated
        {
            metadataAvailabilityByPath[key] = .localCurrent
        }
    }

    private func markDownloadFailed(path: String, error: Error) {
        let isCancelled: Bool = {
            if error is CancellationError { return true }
            if let dl = error as? ICloudDownloadError, case .cancelled = dl { return true }
            return false
        }()
        let diskAvail: ICloudItemAvailability = {
            if placeholderURLByLogicalPath[path] != nil {
                return ICloudItemAvailability(syncStatus: .notDownloaded, isMissingLocalContent: true, canRequestDownload: true)
            }
            if let logicalURL = urlByLogicalPath[path] {
                return ICloudSyncService.diskAvailability(forLogicalURL: logicalURL)
            }
            return ICloudItemAvailability(syncStatus: .notDownloaded, isMissingLocalContent: true, canRequestDownload: true)
        }()
        let stillMissingLocal = diskAvail.isMissingLocalContent
        let cancelledStatus: ICloudItemSyncStatus = stillMissingLocal
            ? .notDownloaded
            : (diskAvail.syncStatus == .outdated ? .outdated : .current)
        diskAvailabilityByLogicalPath[path] = ICloudItemAvailability(
            syncStatus: isCancelled ? cancelledStatus : .error,
            isMissingLocalContent: stillMissingLocal,
            canRequestDownload: !isCancelled || stillMissingLocal || cancelledStatus == .outdated,
            downloadProgress: nil
        )
    }
}
