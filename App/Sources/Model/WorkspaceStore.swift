// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 真实文件夹工作区存储（ADR-007）：
//   · 默认工作区放在 App 自己的文稿目录（Documents/斟酌笔记），在系统「文件」App 可直接看到；
//   · 外部文件夹用安全书签原地挂载，工作区以外的单个文件导入默认新建位置；
//   · 新建、改名、移动、拷贝和永久删除经 NSFileCoordinator；移入「最近删除」由系统自行协调；
//   · 枚举与旧中文设置兼容迁移，且书签暂时失效时保留用户收藏/最近/标签页并引导重新授权。
//
// 这个文件放存储属性、生命周期，和所有会改这些状态的操作：扫描结果的套用、工作区列表的合成、外部文件夹的挂载与卸载、
// 附件设置与根文件夹的身份、iCloud 容器状态与按需下载。其余按职责放在扩展里（修复重构计划 3D）：
//   · WorkspaceStoreTypes.swift：分区、工作区记录、文件操作的结果和报给用户的错误；
//   · WorkspaceStore+Queries.swift：按逻辑路径查地址、类型、子项，展示用的路径和名字；
//   · WorkspaceStore+ExternalFiles.swift：单文件导入与工作区内文件识别；
//   · WorkspaceStore+ICloud.swift：专属 iCloud 容器的地址判断、首次初始化，同步状态的查询，批量下载；
//   · WorkspaceStore+Scanning.swift：把磁盘扫成一份快照（后台线程上跑的纯函数）；
//   · WorkspaceStore+FileOperations.swift：新建、重新命名、删除；
//   · WorkspaceStore+MoveCopy.swift：导入、移动、拷贝、同名替换；
//   · WorkspaceStore+Coordinator.swift：地址与目录的比较，NSFileCoordinator 底层封装，起不重名的名字。
// 扩展放在别的文件里，这里的存储属性它们只能读（`private(set)`）或者根本看不到（`private`）；要改就调这个文件里的方法。
// 所以每组状态怎么变，在这个文件对应的一节里能看全。
//
// 有三组状态收成了自己的类型，各自保证内部对得上，这里只持有（修复重构计划 3E-3、3E-4）：
//   · iCloud 文件的同步状态和文件夹的汇总：`MarkdownCore.ICloudItemStatusTable`（值类型，`iCloudItems`）；
//   · 同一路径的并发下载去重：InFlightDownloads.swift（`inFlightDownloads`）；
//   · 外部文件夹的挂载表（书签、解析出来的记录、占着的安全作用域）：ExternalFolderMounts.swift（`externalMounts`）。

import Foundation
import MarkdownCore
import Observation
import UIKit

@Observable
final class WorkspaceStore {
    /// 存书签、附件设置和「建过默认文件夹」标记的偏好。各个键留在用它的代码旁边，都是私有的。
    let defaults: UserDefaults
    private(set) var workspaces: [WorkspaceRecord] = []
    /// 列表和索引刚一起换上。共享层在这一刻把外部文件夹的名字变化套给会话、标签页和收藏，再给收藏补记类型，
    /// 不在视图求值时写偏好。
    @ObservationIgnored var onIndexApplied: (() -> Void)?
    /// 统一文件变化通道出口：每次 `applyScanSnapshot` 计算差分后上报（内部操作通过 `withSuppressedDiff` 过滤自己覆盖的路径）。
    @ObservationIgnored var onFileChanges: ((FileChangeBatch) -> Void)?
    @ObservationIgnored private var suppressedDiffTokens: [UUID: Set<String>] = [:]
    @ObservationIgnored private var suppressesAllICloudDiffTokens: Set<UUID> = []
    /// 会话池里还有未保存更改的文稿的逻辑路径，由共享状态接线。导入不复用这些文稿：
    /// 磁盘上的字节虽与来源一致，打开时借出的却是带更改的会话。
    @ObservationIgnored var unsavedDocumentPaths: () -> Set<String> = { [] }
    private(set) var folders: Set<String> = []
    private(set) var files: Set<String> = []
    private(set) var childPaths: [String: [String]] = [:]
    /// 直接位于本地 `Documents/` 或专属 `iCloud/Documents/` 根目录下的平铺散文件（不包假文件夹，作者定 2026-12-14）。
    private(set) var rootLooseFilesBySection: [WorkspaceSection: [String]] = [:]
    private(set) var urlByLogicalPath: [String: URL] = [:]
    /// iCloud 文件的同步状态：磁盘扫到的（含 `.名字.icloud` 占位）、实时元数据报的、正在进行的下载，和文件夹的汇总。
    /// 汇总由它自己跟着重算。只在 `applyScanSnapshot` 和「iCloud 容器状态与按需下载」一节里改，别处只读。
    private(set) var iCloudItems = ICloudItemStatusTable()
    private(set) var iCloudState: ICloudAvailabilityState = .unavailable(.notSignedIn)
    let iCloudImportFence = ICloudImportFence()
    @ObservationIgnored var cloudAccountCheck: (() -> ICloudAccountCheck)?
    @ObservationIgnored private var pendingICloudImportGeneration: UUID?
    @ObservationIgnored private var iCloudImportsSuspended = false
    // 已复制但未确认打开的单文件。只在同一个源文件实例上复用，不与刻意重复导入混淆。
    @ObservationIgnored var pendingIncomingCopies: [String: PendingIncomingCopy] = [:]
    /// 文件索引里的 iCloud 部分是按哪个容器地址扫的（扫的时候 iCloud 不可用为 nil），在 `applyScanSnapshot` 里和索引一起换上。
    /// 容器刚接好、接好以后的第一轮扫描还没套上时，它和 `iCloudState` 里的地址对不上（`isAwaitingICloudIndex`）。
    private(set) var indexedICloudDocumentsURL: URL?
    /// 同一路径的并发下载去重：共用底层的下载任务，等待的人全部取消了才取消它。
    private let inFlightDownloads = InFlightDownloads()

    /// 外部文件夹的挂载表：存下来的书签、解析出来的工作区记录、正占着的安全作用域。
    /// 只在「外部文件夹的挂载与卸载」一节里改；合成工作区列表时读它的 `records`。
    private let externalMounts: ExternalFolderMounts
    /// 标签页、会话、收藏已经跟上的外部文件夹名字，按工作区 ID 记（`consumeExternalNameChanges`）。
    @ObservationIgnored private var followedExternalNames: [UUID: String] = [:]
    /// 重新授权时并进了另一行、上层还不知道的：原来那一行 → 并到哪一行。
    @ObservationIgnored private var mergedExternalRows: [UUID: UUID] = [:]
    @ObservationIgnored private var appDocumentsIDByName: [String: UUID] = [:]
    @ObservationIgnored private var iCloudDocumentsIDByName: [String: UUID] = [:]
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var needsScan = false
    /// 各根文件夹与根目录散文件的附件设置，键见 `assetSettingsKey(for:)`。
    private var assetFolderSettings: [String: AssetFolderSetting] = [:]

    private static let assetFolderSettingsKey = "mdmde_assetFolderSettings_v1"
    private static let seededKey = "mdmde_didSeedDefaultWorkspace_v1"
    private static let localRootAssetKey = "root:local"
    private static let iCloudRootAssetKey = "root:iCloud"
    private static let builtInWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    private static let legacyLooseFilesWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    private static let legacyICloudLooseFilesWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000004")!
    nonisolated static let defaultWorkspaceName = "斟酌笔记"
    nonisolated static let iCloudDefaultWorkspacePath = WorkspacePath.iCloudLogicalRoot(forFolderName: defaultWorkspaceName)

    /// 本机路径展示前缀（iPhone 上为 `iPhone`，iPad 上为 `iPad`）。「我的iPhone」分区的标题、挂整个「我的iPhone」时
    /// 那一行的名字也按它拼（`WorkspaceDisplayScope.sectionTitle`）。
    let localDevicePrefix: String

    struct FrozenICloudTreeSnapshot {
        let workspaces: [WorkspaceRecord]
        let folders: Set<String>
        let files: Set<String>
        let childPaths: [String: [String]]
        let rootLooseFiles: [String]

        var isEmpty: Bool {
            workspaces.isEmpty && rootLooseFiles.isEmpty && files.isEmpty && folders.isEmpty
        }
    }

    /// R11 整块冻结态：冻结时实时索引中移除全部 iCloud 项（阻断读写、搜索与文件操作），
    /// 另存一份只读快照供文件树灰显。
    private(set) var isICloudFrozen = false
    private(set) var frozenICloudTree: FrozenICloudTreeSnapshot?
    @ObservationIgnored private var lastNonEmptyICloudTree: FrozenICloudTreeSnapshot?
    var hasFrozenICloudTree: Bool { frozenICloudTree.map { !$0.isEmpty } ?? false }

    /// 最近一次接上过的专属 iCloud 容器 Documents 地址：冻结或不可用期间 `iCloudState` 变为 `.unavailable` 时
    /// 仍据此识别来自自家容器的文件并报错，避免静默拷贝到本地工作区。
    @ObservationIgnored private(set) var lastKnownICloudDocumentsDirectoryURL: URL?

    var iCloudDocumentsDirectoryURL: URL? { iCloudState.documentsURL }
    var isICloudContainerAvailable: Bool { !isICloudFrozen && iCloudState.isAvailable }
    var isICloudContainerLoading: Bool { !isICloudFrozen && iCloudState.isLoading }

    static let markdownExtensions = DocumentSessionCore.markdownExtensions
    static let plainTextExtensions: Set<String> = [
        "txt", "text", "json", "yaml", "yml", "toml", "xml", "html", "htm", "css", "js", "ts",
        "swift", "py", "sh", "zsh", "csv", "tsv", "tex", "org", "rst",
    ]

    /// 注入的磁盘操作，测试里换掉。
    let sessionFiles: any SessionFileSystem
    let trashItem: @Sendable (URL) throws -> Void
    let downloadUbiquitousItem: @Sendable (URL, URL?, Bool) async throws -> URL
    let evictICloudDirectory: @Sendable (URL) -> Void

    /// `securityScope` 是挂载外部文件夹用的安全作用域和书签的系统调用，测试里换掉。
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
        },
        sessionFiles: any SessionFileSystem = CoordinatedSessionFiles(),
        securityScope: SecurityScopeSystem = .live
    ) {
        let localDeviceName = localDevicePrefix ?? UIDevice.current.model
        self.localDevicePrefix = localDeviceName
        self.sessionFiles = sessionFiles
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
        self.externalMounts = ExternalFolderMounts(
            defaults: defaults, system: securityScope, localDeviceName: localDeviceName
        )
        self.documentsDirectoryURL = documentsDirectoryURL
        if let initialICloudState {
            self.iCloudState = initialICloudState
        } else if let iCloudDocumentsDirectoryURL {
            self.iCloudState = .available(documentsURL: iCloudDocumentsDirectoryURL)
        } else {
            self.iCloudState = .unavailable(.notSignedIn)
        }
        self.lastKnownICloudDocumentsDirectoryURL = self.iCloudState.documentsURL
        loadAssetFolderSettings()
        ensureDefaultWorkspaceSeeded()
        externalMounts.openSaved()
        applyScanSnapshot(
            Self.buildSnapshot(
                workspaces: makeWorkspaceList(),
                documentsDirectoryURL: documentsDirectoryURL,
                iCloudDocumentsDirectoryURL: self.iCloudDocumentsDirectoryURL
            )
        )
    }

    // MARK: - 默认工作区与首次初始化

    let documentsDirectoryURL: URL

    var builtInRootURL: URL {
        documentsDirectoryURL.appending(path: Self.defaultWorkspaceName, directoryHint: .isDirectory)
    }

    /// 默认工作区「斟酌笔记」（`Documents/斟酌笔记`）当前在磁盘上存在。
    var hasDefaultWorkspace: Bool {
        // 与其他根文件夹一样跳过符号链接，避免把本地救稿写到链接指向的云盘。
        let values = try? builtInRootURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    /// 救稿始终写在本机。写入和成功提示使用同一次选择，避免等待期间目录变化造成误报。
    var localCopyDestination: (folder: URL, name: String) {
        hasDefaultWorkspace ? (builtInRootURL, Self.defaultWorkspaceName) : (documentsDirectoryURL, "本地工作区")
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
        // 若扫描时又发生文件操作、冻结或容器代次变更，作废旧快照重扫；旧快照不能把冻结前的 iCloud 项写回实时索引。
        repeat {
            needsScan = false
            let scanCloudFrozen = isICloudFrozen
            let scanCloudGeneration = iCloudImportFence.generation
            // iCloud 容器顶级列举在后台执行，避免主线程同步调 NSFileCoordinator 阻塞或死锁；冻结期间不扫描 iCloud 容器
            let iCloudDocs = scanCloudFrozen ? nil : iCloudDocumentsDirectoryURL
            let prefetchedICloudTopItems: [URL]?
            if let iCloudDocs {
                prefetchedICloudTopItems = await FileCoordination.offPool {
                    Self.listTopLevelItems(
                        at: iCloudDocs,
                        keys: [.isDirectoryKey, .isHiddenKey, .isPackageKey, .isSymbolicLinkKey]
                    )
                }
            } else {
                prefetchedICloudTopItems = nil
            }
            let cloudInvalidatedAfterList = isICloudFrozen != scanCloudFrozen
                || (iCloudDocs != nil && (!isCurrentICloudImportGeneration(scanCloudGeneration) || iCloudDocumentsDirectoryURL != iCloudDocs))
            if needsScan || cloudInvalidatedAfterList {
                needsScan = true
                continue
            }
            // 列表只算出来，不换上：`workspaces` 还是上一次套上的那份，和现在的文件索引对得上
            let ws = makeWorkspaceList(prefetchedICloudTopItems: prefetchedICloudTopItems)
            let docsDir = documentsDirectoryURL
            let snapshot = await FileCoordination.offPool {
                Self.buildSnapshot(
                    workspaces: ws,
                    documentsDirectoryURL: docsDir,
                    iCloudDocumentsDirectoryURL: iCloudDocs
                )
            }
            let cloudInvalidatedAfterScan = isICloudFrozen != scanCloudFrozen
                || (iCloudDocs != nil && (!isCurrentICloudImportGeneration(scanCloudGeneration) || iCloudDocumentsDirectoryURL != iCloudDocs))
            if cloudInvalidatedAfterScan {
                needsScan = true
                continue
            }
            if !needsScan { applyScanSnapshot(snapshot) }
        } while needsScan
    }

    /// 工作区列表和文件索引一起换上。两样出自同一份快照（快照带着它按着扫的那份列表），所以列表里有的工作区，
    /// 索引里一定有它的名字和内容；界面不会读到只换了一边的时候。
    func withSuppressedDiff<T>(
        prefixes: [String],
        suppressICloud: Bool = false,
        _ body: () async throws -> T
    ) async rethrows -> T {
        let token = UUID()
        let activePrefixes = Set(prefixes.filter { !$0.isEmpty })
        if !activePrefixes.isEmpty { suppressedDiffTokens[token] = activePrefixes }
        if suppressICloud { suppressesAllICloudDiffTokens.insert(token) }
        defer {
            suppressedDiffTokens.removeValue(forKey: token)
            suppressesAllICloudDiffTokens.remove(token)
        }
        return try await body()
    }

    private func applyScanSnapshot(_ snapshot: ScanSnapshot) {
        let oldWorkspaces = workspaces
        let oldIndexedICloud = indexedICloudDocumentsURL
        let oldFiles = files
        let oldFolders = folders
        let hadInitialIndex = !oldWorkspaces.isEmpty || !oldFiles.isEmpty || !oldFolders.isEmpty

        workspaces = snapshot.workspaces
        // 新出现的外部文件夹从这个名字记起
        for ws in workspaces where ws.isExternalBookmark && followedExternalNames[ws.id] == nil {
            followedExternalNames[ws.id] = ws.name
        }
        indexedICloudDocumentsURL = snapshot.iCloudDocumentsDirectoryURL
        folders = snapshot.folders
        files = snapshot.files
        childPaths = snapshot.childPaths
        rootLooseFilesBySection = snapshot.rootLooseFilesBySection
        urlByLogicalPath = snapshot.urlByLogicalPath
        // 同步状态表自己重算文件夹的汇总；正在进行的下载和实时元数据不是扫出来的，留着
        iCloudItems.replaceScanResults(
            files: snapshot.files,
            placeholderURLs: snapshot.placeholderURLByLogicalPath,
            diskAvailability: snapshot.availabilityByLogicalPath,
            metadataKeys: snapshot.normalizedKeyByLogicalPath
        )
        if !isICloudFrozen {
            if iCloudState == .disabledByUser {
                lastNonEmptyICloudTree = nil
            } else if iCloudState.isAvailable, snapshot.iCloudDocumentsDirectoryURL != nil {
                let captured = captureLiveICloudTreeSnapshot()
                lastNonEmptyICloudTree = captured.isEmpty ? nil : captured
            }
        }
        onIndexApplied?()

        guard hadInitialIndex, let onFileChanges else { return }
        var ignoredPrefixes = suppressedDiffTokens.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        let iCloudTransitioning = !suppressesAllICloudDiffTokens.isEmpty
            || isICloudFrozen
            || oldIndexedICloud != snapshot.iCloudDocumentsDirectoryURL
            || !iCloudState.isAvailable
            || pendingICloudImportGeneration != nil
            || isAwaitingICloudIndex
        if iCloudTransitioning {
            ignoredPrefixes.insert(WorkspacePath.iCloudScopePrefix)
        }
        for ws in oldWorkspaces {
            if ws.bookmarkNeedsReauth {
                ignoredPrefixes.insert(ws.name)
            } else if ws.isExternalBookmark, !snapshot.workspaces.contains(where: { $0.id == ws.id }) {
                ignoredPrefixes.insert(ws.name)
            }
        }
        for ws in snapshot.workspaces where ws.bookmarkNeedsReauth {
            ignoredPrefixes.insert(ws.name)
        }
        let diff = FileChangeCoalescer.diff(
            oldFiles: oldFiles,
            oldFolders: oldFolders,
            newFiles: snapshot.files,
            newFolders: snapshot.folders,
            ignoringDeleted: { path in
                if iCloudTransitioning && WorkspacePath.isICloudContainerPath(path) { return true }
                return ignoredPrefixes.contains { prefix in
                    prefix == WorkspacePath.iCloudScopePrefix
                        ? WorkspacePath.isICloudContainerPath(path)
                        : PathIdentity.matches(path, prefix: prefix, caseSensitive: true)
                }
            }
        )
        onFileChanges(FileChangeBatch(
            changes: diff.changes,
            caseOrNFCRenames: diff.caseOrNFCRenames,
            isRescan: true
        ))
    }

    // MARK: - 工作区列表
    // 列表只在 `makeWorkspaceList` 里合成：文稿目录和 iCloud 容器里的顶级文件夹、挂载的外部文件夹。
    // 合成和换上是两步（修复重构计划 3E-2）：`makeWorkspaceList` 只算、不改 `workspaces`；换上有两处，
    // `applyScanSnapshot`（和扫出来的文件索引一起）和 `unmountExternalWorkspace`（移除外部文件夹，索引在内存里一起改，不等扫描）。
    //
    // 文稿目录和容器里的文件夹没有存下来的 ID，按磁盘上的文件夹名记在 `appDocumentsIDByName`、`iCloudDocumentsIDByName` 里，
    // 这次运行期间保持不变；改名、删除以后跟着改，见「附件位置与根文件夹的身份」一节。
    // 没见过的文件夹名在合成的时候就记下 ID，不等换上：同一个文件夹不管算了几遍、最后换上的是哪一遍，ID 都是同一个。
    // 算出来又作废的那一遍只是把 ID 先占着，没有人看得到。

    /// 现在该有的工作区列表：读文稿目录和 iCloud 容器的顶层，加上挂载表。不改 `workspaces`。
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
        var localUsedNames: Set<String> = Self.reservedRootFolderNames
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
                isGitRepository: Self.hasGitDirectory(at: builtInRootURL)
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
                if name == "Inbox" { continue }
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
                isGitRepository: Self.hasGitDirectory(at: dirURL)
            ))
            knownURLs.append(canonicalURL(dirURL))
        }

        // 专属 iCloud 容器（平铺顶级文件夹；散文件直接平铺展示在分区根下，不再包「斟酌（根目录）」假文件夹）
        if !isICloudFrozen, let iCloudDocs = iCloudDocumentsDirectoryURL {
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
                let hasGit = Self.hasGitDirectory(at: dirURL)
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

        // 外部挂载工作区使用独立的 `Device:` 内部作用域前缀，增删同名本地目录不会导致外部路径漂移
        var deviceUsedNames: Set<String> = []
        for ext in externalMounts.records {
            if let extRoot = ext.rootURL, knownURLs.contains(where: { Self.sameFile($0, extRoot) }) {
                continue
            }
            var copy = ext
            // 和别的根文件夹一样每次扫描都看，挂上以后才 `git init` 的也认得出
            copy.isGitRepository = ext.rootURL.map { Self.hasGitDirectory(at: $0) } ?? false
            let uniqueDeviceName = makeUniqueWorkspaceName(WorkspacePath.stripScopePrefix(ext.name), existing: &deviceUsedNames)
            copy.name = WorkspacePath.deviceLogicalRoot(forFolderName: uniqueDeviceName)
            list.append(copy)
            if let std = copy.rootURL.map(canonicalURL) {
                knownURLs.append(std)
            }
        }

        return list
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

    // MARK: - 外部文件夹的挂载与卸载
    // 挂载表本身（存下来的书签、解析出来的记录、占着的安全作用域）在 `externalMounts` 里，三样由它保证一起变
    // （ExternalFolderMounts.swift，修复重构计划 3E-4）。这一节是用它的地方：这个地址能不能挂，表改完以后
    // 工作区列表和文件索引怎么跟上，列表里的名字变了怎么报给上层。
    //   · 挂载、重新授权：表改完以后只重新扫描，列表等扫描完和文件索引一起换上，新文件夹连同里面的文件一起出现；
    //   · 卸载：安全作用域在改表时已经放掉，列表里不该还留着一行读不了的文件夹。列表马上换，索引在内存里跟着改名、去掉它，
    //     不等扫描。
    // 两种都是列表、索引、名字同一刻换好（`onIndexApplied`）：中间没有空档，几笔挂载、卸载怎么交错，收藏和标签页都不会跟错。

    @discardableResult
    func mountExternalFolder(url: URL, replacingWorkspaceID: UUID? = nil) async throws -> WorkspaceRecord {
        // 先开始访问，再看这个地址、给它做书签。这一次访问活到函数返回；挂载表要直接用这个地址时自己留一份
        let access = externalMounts.beginAccess(to: url)
        defer { withExtendedLifetime(access) {} }

        let canonical = canonicalURL(url)
        let docsCanonical = canonicalURL(documentsDirectoryURL)

        // 绝不允许把 App 自身 Documents/（含空目录、Inbox 或任意多层子目录）挂载为外部书签，杜绝同文件双会话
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

        let previousExternalNames = workspaces.filter(\.isExternalBookmark).map(\.name)
        // 做不出书签的在这里抛错（修复重构计划 3E-6 第 6 件）：挂载表、列表、文件索引都不动，开头那一次访问随函数返回结束
        let targetID = try externalMounts.mount(
            url, canonical: canonical, access: access, replacing: replacingWorkspaceID
        )
        if let replacingWorkspaceID, replacingWorkspaceID != targetID { mergedExternalRows[replacingWorkspaceID] = targetID }

        // 列表不先换，等扫描完和文件索引一起换上（作者 2026-12-16 定）。重新授权时并进了另一个工作区的那一行，
        // 这中间还在列表里：它本来就是等重新授权的一行，没有占着安全作用域，多留一个扫描的时间没有妨碍
        await withSuppressedDiff(prefixes: previousExternalNames) {
            await rescanAllWorkspacesAsync()
        }

        if let record = workspaces.first(where: { $0.id == targetID })
            ?? workspaces.first(where: { $0.rootURL.map { Self.sameFile($0, canonical) } == true })
        {
            return record
        }
        throw CocoaError(.fileNoSuchFile)
    }

    /// 移除一个外部文件夹：忘掉书签，放掉访问，原件不动。调用方先把里面打开的文稿存好关掉，随后重新扫描核对磁盘。
    /// 按 ID 认：等文稿关好的时候，别的同名文件夹可能先被移除，名字顺移了。
    func unmountExternalWorkspace(_ id: UUID) -> Bool {
        guard let ws = workspaces.first(where: { $0.id == id && $0.isExternalBookmark }) else { return false }
        externalMounts.unmount(id)
        if assetFolderSettings.removeValue(forKey: assetSettingsKey(for: ws)) != nil {
            persistAssetFolderSettings()
        }
        // 正在跑的那一轮扫描是按旧列表扫的，作废
        needsScan = true
        let old = workspaces
        workspaces = makeWorkspaceList()
        renameIndexedExternalFolders(from: old)
        onIndexApplied?()
        return true
    }

    /// 坏掉的外部文件夹按书签再找一次（`ExternalFolderMounts.reopenBroken`）。回前台时调，调用方随后重新扫描。
    func reopenBrokenExternalFolders() {
        externalMounts.reopenBroken()
    }

    /// 移除一个外部文件夹以后，索引里去掉它的路径，顺移了名字的同名文件夹跟着改。只改内存，不读盘。
    private func renameIndexedExternalFolders(from old: [WorkspaceRecord]) {
        let current = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0.name) })
        var gone: Set<String> = [], renamed: [String: String] = [:]
        for row in old where row.isExternalBookmark {
            guard let name = current[row.id] else { gone.insert(row.name); continue }
            if name != row.name { renamed[row.name] = name }
        }
        func next(_ path: String) -> String? {
            guard WorkspacePath.isDeviceScopePath(path) else { return path }
            if gone.contains(WorkspacePath.workspace(of: path)) { return nil }
            return WorkspacePathMigration.rewritten(path, using: renamed) ?? path
        }
        folders = Set(folders.compactMap(next))
        files = Set(files.compactMap(next))
        childPaths = Dictionary(uniqueKeysWithValues: childPaths.compactMap { folder, children in
            next(folder).map { ($0, children.compactMap(next)) }
        })
        urlByLogicalPath = Dictionary(uniqueKeysWithValues: urlByLogicalPath.compactMap { path, url in next(path).map { ($0, url) } })
    }

    /// 上次取过以后，外部文件夹移除了哪些、换了哪些名字。共享层在列表和索引刚换上的那一刻取（`onIndexApplied`），
    /// 先去掉移除的，再套改名（排在后面的同名文件夹会顶上移除的那个名字）。
    /// 拿现在的列表和上层已经跟上的名字按 ID 比，不由每一笔挂载各记各的：各记各的会把同一次改名报两遍，也会盖掉别人还没取走的。
    func consumeExternalNameChanges() -> (removed: [String], renamed: [(old: String, new: String)]) {
        let current = Dictionary(uniqueKeysWithValues: workspaces.filter(\.isExternalBookmark).map { ($0.id, $0.name) })
        var followed = current
        var removed: [String] = [], renamed: [(old: String, new: String)] = []
        for (id, old) in followedExternalNames {
            var row = id
            while let next = mergedExternalRows[row] { row = next }
            if let new = current[row] {
                if new != old { renamed.append((old: old, new: new)) }
            } else if let mounted = externalMounts.records.first(where: { $0.id == row }) {
                // 还挂着，只是和别的文件夹指到了同一处，列表里只留了那一个：跟到那一个。留着旧名字，以后就会指到别人的文稿
                if let url = mounted.rootURL, let twin = workspaces.first(where: { $0.rootURL.map { Self.sameFile($0, url) } == true }) {
                    renamed.append((old: old, new: twin.name))
                } else {
                    followed[id] = old
                }
            } else {
                removed.append(old)
            }
        }
        followedExternalNames = followed
        mergedExternalRows = [:]
        return (removed, renamed)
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
        case .builtIn, .externalBookmark:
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

    /// 文稿所在根文件夹或根目录的附件设置。
    func assetFolderSetting(forDocument path: String) -> AssetFolderSetting? {
        if WorkspacePath.parent(of: path).isEmpty {
            return rootLooseAssetFolderSetting(isICloud: WorkspacePath.isICloudContainerPath(path))
        }
        guard let workspace = workspace(named: WorkspacePath.workspace(of: path)) else { return nil }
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
    // 容器状态（`iCloudState`）在这里改。文件的同步状态都在 `iCloudItems` 里，这一节把三处来的消息交给它：
    // 实时元数据（`applyMetadataAvailability`，容器不可用时清空）、扫描结果（`applyScanSnapshot`）、
    // App 自己发起的下载的经过（`ensureDownloaded`）。文件夹的汇总由它自己重算，这里不用管。
    // 同步状态的只读查询在 WorkspaceStore+ICloud.swift。

    /// 必须在收到系统通知时同步作废，而不是等异步会话清理结束。
    @discardableResult
    func beginICloudImportTransition() -> UUID {
        let generation = iCloudImportFence.advance()
        pendingICloudImportGeneration = generation
        // 即使换号前后容器 URL 相同，通知到达时也要切断旧下载。外部挂载不受影响。
        for path in inFlightDownloads.invalidate(where: WorkspacePath.isICloudContainerPath) {
            iCloudItems.downloadDidEnd(at: path)
        }
        iCloudItems.removeAllMetadata()
        return generation
    }

    func isCurrentICloudImportGeneration(_ generation: UUID) -> Bool {
        iCloudImportFence.generation == generation
    }

    func suspendICloudImports(_ suspended: Bool) {
        iCloudImportsSuspended = suspended
        if suspended { iCloudImportFence.advance() }
    }

    func canUseICloudImportGeneration(_ generation: UUID) -> Bool {
        isICloudContainerAvailable && pendingICloudImportGeneration == nil
            && !iCloudImportsSuspended && iCloudImportFence.generation == generation
    }

    private func captureLiveICloudTreeSnapshot() -> FrozenICloudTreeSnapshot {
        FrozenICloudTreeSnapshot(
            workspaces: workspaces.filter(\.isICloud),
            folders: folders.filter(WorkspacePath.isICloudContainerPath),
            files: files.filter(WorkspacePath.isICloudContainerPath),
            childPaths: childPaths.filter { WorkspacePath.isICloudContainerPath($0.key) },
            rootLooseFiles: rootLooseFilesBySection[.iCloud] ?? []
        )
    }

    private func stripLiveICloudIndex() {
        workspaces.removeAll(where: \.isICloud)
        indexedICloudDocumentsURL = nil
        folders = folders.filter { !WorkspacePath.isICloudContainerPath($0) }
        files = files.filter { !WorkspacePath.isICloudContainerPath($0) }
        childPaths = childPaths.filter { !WorkspacePath.isICloudContainerPath($0.key) }
        rootLooseFilesBySection[.iCloud] = nil
        urlByLogicalPath = urlByLogicalPath.filter { !WorkspacePath.isICloudContainerPath($0.key) }
        iCloudItems.replaceScanResults(files: files, placeholderURLs: [:], diskAvailability: [:], metadataKeys: [:])
        onIndexApplied?()
    }

    /// 同步切入或解除 R11 iCloud 冻结：冻结时立刻保留一份只读快照供灰显，并从实时索引移除全部 iCloud 项且作废在途下载与扫描。
    func setICloudFrozen(_ frozen: Bool) {
        if frozen {
            if !isICloudFrozen {
                let live = captureLiveICloudTreeSnapshot()
                let chosen = live.isEmpty ? lastNonEmptyICloudTree : live
                if let chosen, !chosen.isEmpty {
                    frozenICloudTree = chosen
                }
            }
            isICloudFrozen = true
            _ = beginICloudImportTransition()
            if scanTask != nil { needsScan = true }
            stripLiveICloudIndex()
        } else {
            isICloudFrozen = false
            frozenICloudTree = nil
        }
    }

    /// 冻结期间仅更新底层容器可用性（例如回到 `.available` 等待用户点「重新载入」），不解除冻结也不写进实时索引。
    func setICloudStateWhileFrozen(_ state: ICloudAvailabilityState, announcedGeneration: UUID? = nil) {
        iCloudState = state
        if let docsURL = state.documentsURL {
            lastKnownICloudDocumentsDirectoryURL = docsURL
        }
        if let announcedGeneration, pendingICloudImportGeneration == announcedGeneration {
            pendingICloudImportGeneration = nil
        }
    }

    func updateICloudState(_ state: ICloudAvailabilityState, announcedGeneration: UUID? = nil) async {
        let changed = iCloudState != state
        let generation = announcedGeneration ?? (changed ? beginICloudImportTransition() : nil)
        let hadLiveICloud = !workspaces.filter(\.isICloud).isEmpty || !(rootLooseFilesBySection[.iCloud] ?? []).isEmpty
        iCloudState = state
        if let docsURL = state.documentsURL {
            lastKnownICloudDocumentsDirectoryURL = docsURL
        }
        if state == .disabledByUser {
            lastNonEmptyICloudTree = nil
            frozenICloudTree = nil
            isICloudFrozen = false
        }
        // 状态已经换上。导入也会等同一轮扫描，不能依赖两个等待者恢复的次序。
        // 更新旧状态时仍要挡住已收到、尚未处理的新一代通知。
        if let generation, pendingICloudImportGeneration == generation {
            pendingICloudImportGeneration = nil
        }
        // 已有正常索引时短暂重新探测（.loading）不先清空索引，免得界面闪烁或丢掉冻结快照。
        if state.isLoading && hadLiveICloud { return }
        if !isICloudFrozen, changed || state.isAvailable {
            await rescanAllWorkspacesAsync()
        }
    }

    func applyMetadataAvailability(_ availabilities: [String: ICloudItemAvailability]) {
        guard !isICloudFrozen else { return }
        iCloudItems.replaceMetadata(availabilities)
    }

    /// 冻结恢复重载期间的占位符下载：统一接入 `inFlightDownloads` 去重表，再次冻结推进代次时立即取消底层下载并唤醒等待者。
    func downloadForFrozenReload(
        path: String,
        logicalURL: URL,
        placeholderURL: URL?,
        expectedGeneration: UUID
    ) async throws -> URL {
        guard !Task.isCancelled, isCurrentICloudImportGeneration(expectedGeneration) else {
            throw ICloudDownloadError.cancelled
        }
        let downloader = downloadUbiquitousItem
        let download: InFlightDownloads.Download
        if let joined = inFlightDownloads.join(path: path, waitForCurrent: false, rescanOnComplete: false) {
            download = joined
        } else {
            download = inFlightDownloads.start(
                path: path,
                waitForCurrent: false,
                rescanOnComplete: false,
                operation: { try await downloader(logicalURL, placeholderURL, false) },
                observer: InFlightDownloads.Observer(
                    succeeded: {},
                    rescan: {},
                    failed: { _ in },
                    ended: {}
                )
            )
        }
        let ready = try await download.wait()
        guard !Task.isCancelled, isCurrentICloudImportGeneration(expectedGeneration) else {
            throw ICloudDownloadError.cancelled
        }
        return ready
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

        let generation = WorkspacePath.isICloudContainerPath(path) ? iCloudImportFence.generation : nil
        if generation != nil, pendingICloudImportGeneration != nil || !isICloudContainerAvailable || isAwaitingICloudIndex {
            throw ICloudDownloadError.cancelled
        }
        let download: InFlightDownloads.Download
        if let joined = inFlightDownloads.join(path: path, waitForCurrent: waitForCurrent, rescanOnComplete: rescanOnComplete) {
            download = joined
        } else {
            let placeholder = iCloudItems.placeholderURL(for: path)
            let cachedAvail = iCloudItems.fileAvailability(for: path)
            let diskAvail = ICloudSyncService.diskAvailability(forLogicalURL: logicalURL, placeholderURL: placeholder)
            let isMissing = placeholder != nil || cachedAvail.isMissingLocalContent || diskAvail.isMissingLocalContent
            let needsUpdate = waitForCurrent && (cachedAvail.canRequestDownload || diskAvail.canRequestDownload)
            if !isMissing && !needsUpdate {
                if cachedAvail.canRequestDownload || diskAvail.canRequestDownload {
                    ICloudSyncService.triggerDownloadIfNeeded(at: logicalURL, placeholderURL: nil)
                }
                return logicalURL
            }

            // 这一次下载的经过由去重表按固定的先后报回来（见 `InFlightDownloads.Observer`），等待的人拿到结果之前这里已经改完。
            // 被后来的一次顶掉的下载不报，所以这几处不用再判断它还算不算数。
            let downloader = downloadUbiquitousItem
            download = inFlightDownloads.start(
                path: path,
                waitForCurrent: waitForCurrent,
                rescanOnComplete: rescanOnComplete,
                operation: { try await downloader(logicalURL, placeholder, waitForCurrent) },
                observer: InFlightDownloads.Observer(
                    succeeded: { [weak self] in self?.iCloudItems.downloadDidSucceed(at: path) },
                    rescan: { [weak self] in await self?.rescanAllWorkspacesAsync() },
                    failed: { [weak self] error in self?.downloadDidFail(at: path, error: error) },
                    ended: { [weak self] in self?.iCloudItems.downloadDidEnd(at: path) }
                )
            )
            iCloudItems.downloadDidStart(at: path)
        }
        let ready = try await download.wait()
        // 结果刚交给等待者、等待者尚未恢复时也可能换号。
        if let generation, !isCurrentICloudImportGeneration(generation) { throw ICloudDownloadError.cancelled }
        return ready
    }

    private func downloadDidFail(at path: String, error: any Error) {
        let wasCancelled: Bool = {
            if error is CancellationError { return true }
            if let dl = error as? ICloudDownloadError, case .cancelled = dl { return true }
            return false
        }()
        // 表里没记着占位文件的时候，它要现去磁盘上看一眼本机还有没有内容
        let logicalURL = urlByLogicalPath[path]
        iCloudItems.downloadDidFail(at: path, wasCancelled: wasCancelled) {
            logicalURL.map { ICloudSyncService.diskAvailability(forLogicalURL: $0) }
        }
    }
}
