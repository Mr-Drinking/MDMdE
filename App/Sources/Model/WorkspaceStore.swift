// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 真实文件夹工作区存储（ADR-007）：
//   · 默认工作区放在 App 自己的文稿目录（Documents/斟酌笔记），在系统「文件」App 可直接看到；
//   · 外部文件夹用安全书签原地挂载，工作区以外的单个文件导入默认新建位置；
//   · 新建、改名、移动、拷贝和永久删除经 NSFileCoordinator；移入「最近删除」由系统自行协调；
//   · 书签暂时失效时保留用户收藏/最近/标签页并引导重新授权。
//
// 这个文件放存储属性、生命周期，和所有会改这些状态的操作：扫描结果的套用、工作区列表的合成、外部文件夹的挂载与卸载、
// 附件设置与根文件夹的身份、iCloud 容器状态与按需下载。其余按职责放在扩展里（修复重构计划 3D）：
//   · WorkspaceStoreTypes.swift：分区、工作区记录、文件操作的结果和报给用户的错误；
//   · WorkspaceStore+Queries.swift：按逻辑路径查地址、类型、子项，重新命名、拷贝替换时用的名字；
//   · WorkspaceStore+ExternalFiles.swift：单文件导入与工作区内文件识别；
//   · WorkspaceStore+ICloud.swift：专属 iCloud 容器的地址判断、首次初始化，同步状态的查询，批量下载；
//   · WorkspaceStore+Scanning.swift：扫描磁盘（后台线程上跑的纯函数）；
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
    /// 列表和索引换过几次。什么都没变的扫描不换。照索引算出来的东西（「链接与引用」面板）盯着它重算。
    private(set) var indexRevision = 0
    /// 统一文件变化通道出口：每扫完一份，连同多了少了哪些文件上报（内部操作通过 `withSuppressedDiff` 过滤自己覆盖的路径）。
    @ObservationIgnored var onFileChanges: ((FileChangeBatch) -> Void)?
    @ObservationIgnored private var suppressedDiffTokens: [UUID: Set<WorkspacePath>] = [:]
    @ObservationIgnored private var suppressesAllICloudDiffTokens: Set<UUID> = []
    /// 会话池里还有未保存更改的是哪几篇，由共享状态接线。导入不复用这些文稿：
    /// 磁盘上的字节虽与来源一致，打开时借出的却是带更改的会话。
    @ObservationIgnored var unsavedDocumentPaths: () -> Set<WorkspacePath> = { [] }
    private(set) var folders: Set<WorkspacePath> = []
    private(set) var files: Set<WorkspacePath> = []
    private(set) var childPaths: [WorkspacePath: [WorkspacePath]] = [:]
    /// 列着的外部文件夹各叫什么，和列表一起换上。给人看的、写进链接的都查它（`shown(_:)`）。
    private(set) var externalNames = ExternalFolderNames([:])
    /// 直接位于本地 `Documents/` 或专属 `iCloud/Documents/` 根目录下的平铺散文件（不包假文件夹，作者定 2026-12-14）。
    private(set) var rootLooseFilesBySection: [WorkspaceSection: [WorkspacePath]] = [:]
    private(set) var urlByLogicalPath: [WorkspacePath: URL] = [:]
    /// iCloud 文件的同步状态：磁盘扫到的（含 `.名字.icloud` 占位）、实时元数据报的、正在进行的下载，和文件夹的汇总。
    /// 汇总由它自己跟着重算。只在扫完 iCloud 那一份和「iCloud 容器状态与按需下载」一节里改，别处只读。
    private(set) var iCloudItems = ICloudItemStatusTable()
    private(set) var iCloudState: ICloudAvailabilityState = .unavailable(.notSignedIn)
    let iCloudImportFence = ICloudImportFence()
    @ObservationIgnored var cloudAccountCheck: (() -> ICloudAccountCheck)?
    /// iCloud 报了新状态，还没换上。
    private var pendingICloudImportGeneration: UUID?
    var isChangingICloudState: Bool { pendingICloudImportGeneration != nil }
    @ObservationIgnored private var iCloudImportsSuspended = false
    // 已复制但未确认打开的单文件。只在同一个源文件实例上复用，不与刻意重复导入混淆。
    @ObservationIgnored var pendingIncomingCopies: [String: PendingIncomingCopy] = [:]
    /// 文件索引里的 iCloud 部分是按哪个容器地址扫的（扫的时候 iCloud 不可用为 nil），和索引一起换上。
    /// 容器刚接好、接好以后的第一轮扫描还没套上时，它和 `iCloudState` 里的地址对不上，iCloud 那一份还算「等着」（`stage(of:)`）。
    private(set) var indexedICloudDocumentsURL: URL?
    /// 哪一份里有列不出来的文件夹，和索引一起换上。都列得出的不在里面。
    private(set) var unlistedFolders: [IndexPart: Set<WorkspacePath>] = [:]
    /// 同一路径的并发下载去重：共用底层的下载任务，等待的人全部取消了才取消它。
    private let inFlightDownloads = InFlightDownloads<WorkspacePath>()

    // 文件索引分成几份，各扫各的（`IndexPart`）。下面三个是各份最近一次扫出来的样子，列表和索引由 `composeIndex` 从它们合成
    @ObservationIgnored private var localPart = ScannedPart()
    @ObservationIgnored private var iCloudPart: ScannedPart?
    /// 外部文件夹各一份，按工作区 ID。刚挂上、刚打开 App 还没扫到的没有。
    @ObservationIgnored private var externalParts: [UUID: ExternalPart] = [:]
    @ObservationIgnored private var scans: ScanScheduler<IndexPart, ScanBasis, ScanOutput>!

    private struct ExternalPart {
        /// 去重以前的名字。
        let displayName: String
        var scan: ScannedPart
    }

    /// 一次扫描按什么扫。扫着的时候变了，这一次就不作数。
    private nonisolated enum ScanBasis: Equatable {
        case local
        /// 冻结、换了代或者换了地址，都要重扫；不能用的时候地址为空。
        case iCloud(generation: UUID, documents: URL?)
        case external(ExternalFolderMounts.Basis)
    }

    private nonisolated enum ScanOutput: Sendable {
        case local(PartScan)
        case iCloud(PartScan?, documents: URL?)
        case external(PartScan, ExternalFolderMounts.Opened, displayName: String)
        /// 扫之前就没有这一份了。
        case gone
    }

    /// 外部文件夹的挂载表：存下来的书签、打开着的地址和占着的访问。
    /// 只在「扫描与文件索引」「外部文件夹的挂载与卸载」两节里用。
    private let externalMounts: ExternalFolderMounts
    /// 外部文件夹的书签和安全作用域，后台打开时用。
    private let securityScope: SecurityScopeSystem
    /// 标签页、会话、收藏已经跟上的外部文件夹名字，按工作区 ID 记（`consumeExternalNameChanges`）。存进偏好：
    /// 重开 App 还没扫到的行，先照这个名字列出来；上次名字刚变、收藏还没跟上就被关掉的，这次扫到了再跟。
    @ObservationIgnored private var followedExternalNames: [UUID: WorkspacePath]
    /// 重新授权时并进了另一行、上层还不知道的：原来那一行 → 并到哪一行。
    @ObservationIgnored private var mergedExternalRows: [UUID: UUID] = [:]
    /// 和别的文件夹指到了同一处、没列出来的行 → 列出来的是哪一行。
    @ObservationIgnored private var hiddenExternalRows: [UUID: UUID] = [:]
    @ObservationIgnored private var appDocumentsIDByName: [String: UUID] = [:]
    @ObservationIgnored private var iCloudDocumentsIDByName: [String: UUID] = [:]
    /// 各根文件夹与根目录散文件的附件设置，键见 `assetSettingsKey(for:)`。
    private var assetFolderSettings: [String: AssetFolderSetting] = [:]

    private static let assetFolderSettingsKey = "mdmde_assetFolderSettings_v1"
    private static let followedExternalNamesKey = "mdmde_followedExternalNames_v1"
    private static let seededKey = "mdmde_didSeedDefaultWorkspace_v1"
    private static let localRootAssetKey = "root:local"
    private static let iCloudRootAssetKey = "root:iCloud"
    private static let builtInWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    nonisolated static let defaultWorkspaceName = "斟酌笔记"
    nonisolated static let defaultWorkspacePath = WorkspacePath(.local, [defaultWorkspaceName])
    nonisolated static let iCloudDefaultWorkspacePath = WorkspacePath(.iCloud, [defaultWorkspaceName])

    /// 这台设备叫 `iPhone` 还是 `iPad`。「我的iPhone」分区的标题、挂整个「我的iPhone」时那一行的名字按它拼（`WorkspaceScope.sectionTitle`）。
    let localDeviceName: String

    struct FrozenICloudTreeSnapshot {
        let workspaces: [WorkspaceRecord]
        let folders: Set<WorkspacePath>
        let files: Set<WorkspacePath>
        let childPaths: [WorkspacePath: [WorkspacePath]]
        let rootLooseFiles: [WorkspacePath]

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

    static let markdownExtensions = WorkspacePath.markdownExtensions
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
        localDeviceName: String? = nil,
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
        let localDeviceName = localDeviceName ?? UIDevice.current.model
        self.localDeviceName = localDeviceName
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
        self.securityScope = securityScope
        let mounts = ExternalFolderMounts(defaults: defaults, system: securityScope, localDeviceName: localDeviceName)
        self.externalMounts = mounts
        self.followedExternalNames = Self.savedExternalNames(in: defaults, of: mounts.rows)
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
        scans = ScanScheduler(
            basis: { [weak self] in self?.scanBasis(of: $0) },
            scan: { [weak self] part, _ in
                guard let work = self?.scanWork(for: part) else { return .gone }
                return await FileCoordination.offPool { work() }
            },
            apply: { [weak self] in self?.apply($1, to: $0) }
        )
        // 自己的文稿目录当场扫。外部文件夹只按存下来的名字列出来，打开、核对和扫描都在后台：提供器不回应，也不挡着启动。
        // iCloud 容器正式启动时还没接上，这里没有它
        localPart = Self.scanDocuments(at: documentsDirectoryURL)
        if let iCloudDocuments = self.iCloudDocumentsDirectoryURL { applyICloudPart(Self.scanICloud(at: iCloudDocuments), documents: iCloudDocuments) }
        composeIndex()
        for row in mounts.rows { scans.request(.external(row.id)) }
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
            // 重新写一份，不拷贝：拷贝会把安装包里的修改日期一起带过来
            if let welcome = Bundle.main.url(forResource: "Welcome", withExtension: "md") {
                try Data(contentsOf: welcome).write(to: root.appending(path: "欢迎使用斟酌.md"))
            }

            #if DEBUG
            // 调试版保留测试样例复制到默认工作区，便于开发与模拟器验收；Release 构建不打包也不写入用户工作区
            if let samplesDir = Bundle.main.url(forResource: "samples", withExtension: nil) {
                let copyPairs: [(String, String)] = [
                    ("gfm-kitchen-sink.md", "全特性样例.md"),
                    ("cjk-emphasis-cases.md", "CJK强调测试.md"),
                    ("long-100k.md", "10万字长文.md"),
                    ("math-and-diagrams.md", "复杂公式与图表.md"),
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
    // 文件索引分成几份：本机文稿目录、iCloud 容器、每个外部文件夹（`IndexPart`）。各扫各的，先后由 `MarkdownCore.ScanScheduler` 管：
    // 哪个文件夹的提供器一直不回应，只有它自己停在原来的样子，别处照常。
    // 一份扫完（`apply`），工作区列表（`workspaces`）和文件索引（`folders`、`files`、`childPaths`、各张地址表）从各份重新合成，
    // 同一刻一起换上（`composeIndex`），界面不会读到只换了一边的时候。别处不给它们赋值。
    // 改了磁盘的操作做完调 `rescan(touching:)`：各份都重新扫，只等改到的那几份。

    var indexParts: [IndexPart] { [.local, .iCloud] + externalMounts.rows.map { .external($0.id) } }

    /// 这一份扫到过没有。
    func isIndexed(_ part: IndexPart) -> Bool {
        switch part {
        case .local: true
        case .iCloud: iCloudPart != nil
        case .external(let id): externalParts[id] != nil
        }
    }

    /// 这条路径在哪一份里。
    func indexPart(of path: WorkspacePath) -> IndexPart {
        switch path.scope {
        case .local: .local
        case .iCloud: .iCloud
        case .external: workspace(at: path.root).map { .external($0.id) } ?? .local
        }
    }

    /// 这个名字的外部文件夹刚挂上，头一次还没扫完，列表里还没有（`composeIndex`）：不能说没有打开。
    func isMountingExternalFolder(named name: String) -> Bool {
        externalMounts.rows.contains {
            externalParts[$0.id] == nil && followedExternalNames[$0.id] == nil
                && PathIdentity.equals(ExternalFolderNaming.listedName(for: $0.displayName), name, caseSensitive: false)
        }
    }

    func indexPart(of destination: CreateItemDestination) -> IndexPart {
        switch destination {
        case .appDocumentsRoot, .builtIn: .local
        case .iCloudDocumentsRoot, .iCloudBuiltIn: .iCloud
        case .folder(let folder): indexPart(of: folder)
        }
    }

    /// 磁盘上的这个文件可能在哪几份里。
    func indexParts(containing file: URL) async -> Set<IndexPart> {
        if Self.isSameOrDescendant(file, of: documentsDirectoryURL) { return [.local] }
        if let iCloudDocuments = iCloudDocumentsDirectoryURL, Self.isSameOrDescendant(file, of: iCloudDocuments) { return [.iCloud] }
        return Set(await externalMounts.rows(containing: file).map { .external($0) })
    }

    /// 重新扫描全部，等全部扫完。有一份卡住就一直等着，只给测试用。
    func rescanAllWorkspacesAsync() async { await scans.rescan(indexParts) }

    /// 重新扫描全部，不等。
    func requestRescan() { for part in indexParts { scans.request(part) } }

    /// 这条路径在这一份里列不出来的地方。
    func isUnlisted(_ path: WorkspacePath, in part: IndexPart) -> Bool {
        guard unlistedFolders[part] != nil else { return false }
        return switch part {
        case .local: localPart.isUnlisted(path)
        case .iCloud: iCloudPart?.isUnlisted(path) == true
        case .external(let id): externalParts[id]?.scan.isUnlisted(path) == true
        }
    }

    /// 只重新扫描这一份，等它换上。
    func rescan(_ part: IndexPart) async { await scans.rescan([part]) }

    /// 改过磁盘以后：全部重新扫描，等改到的这几份扫完、换上。别处的文件夹正卡着也不等它。
    /// `generation`：替 iCloud 的这一代次等的，代次一换马上返回。
    func rescan(touching parts: Set<IndexPart>, generation: UUID? = nil) async {
        let numbers = indexParts.map { ($0, scans.request($0)) }
        for (part, number) in numbers where parts.contains(part) {
            guard generation.map(isCurrentICloudImportGeneration) != false else { return }
            await scans.wait(for: part, until: number, ticket: generation)
        }
    }

    private func scanBasis(of part: IndexPart) -> ScanBasis? {
        switch part {
        case .local: .local
        case .iCloud: .iCloud(generation: iCloudImportFence.generation, documents: isICloudFrozen ? nil : iCloudDocumentsDirectoryURL)
        case .external(let id): externalMounts.basis(of: id).map { .external($0) }
        }
    }

    /// 这一份在后台要做的事。在主线程上取好要用的东西，后台那一段不碰这里的状态。
    private func scanWork(for part: IndexPart) -> (@Sendable () -> ScanOutput)? {
        switch part {
        case .local:
            let documents = documentsDirectoryURL, old = localPart
            return { .local(PartScan(Self.scanDocuments(at: documents), since: old)) }
        case .iCloud:
            // 短暂重新探测时，原来的先留着，免得界面闪一下
            if iCloudState.isLoading, iCloudPart != nil { return nil }
            guard !isICloudFrozen, let documents = iCloudDocumentsDirectoryURL else { return { .iCloud(nil, documents: nil) } }
            let old = iCloudPart
            return { .iCloud(PartScan(Self.scanICloud(at: documents), since: old), documents: documents) }
        case .external(let id):
            guard let request = externalMounts.openRequest(for: id) else { return nil }
            let old = externalParts[id]?.scan, system = securityScope
            // 和上次用同一个名字扫，好比较；换上的时候再跟着列表改
            let name = old?.roots.first?.path.names.first ?? ExternalFolderNaming.listedName(for: request.displayName)
            return {
                let opened = ExternalFolderMounts.open(request, system: system)
                let part = opened.folder.map { Self.scanExternal($0, named: name) } ?? ScannedPart()
                // 重新选了文件夹的、等过重新授权的，多了少了的都不算这个文件夹里的变化
                let isSameFolder = !request.isPicked && old?.roots.isEmpty == false && !part.roots.isEmpty
                let scan = PartScan(part, since: old, reportsChanges: isSameFolder)
                return .external(scan, opened, displayName: request.displayName)
            }
        }
    }

    /// 一份扫完，换上。
    private func apply(_ output: ScanOutput, to part: IndexPart) {
        var changes: FileChangeCoalescer.DiffResult?
        var scope = RescanScope.local
        var ignoresDeletions = false
        switch (part, output) {
        case (.local, .local(let scan)):
            changes = scan.diff
            localPart = scan.part
            if !scan.isUnchanged { composeIndex() }
        case (.iCloud, .iCloud(let scan, let documents)):
            scope = .iCloud
            changes = scan?.diff
            // 容器换了、正在接上或断开：里面少了的不算删掉
            ignoresDeletions = !suppressesAllICloudDiffTokens.isEmpty || isICloudFrozen || !iCloudState.isAvailable
                || indexedICloudDocumentsURL != documents || pendingICloudImportGeneration != nil
            if indexedICloudDocumentsURL != documents || !(scan?.isUnchanged ?? (iCloudPart == nil)) {
                applyICloudPart(scan?.part, documents: documents)
                composeIndex()
            }
        case (.external(let id), .external(let scan, let opened, let displayName)):
            let old = externalParts[id]
            let absorbed = externalMounts.adopt(opened, for: id)
            for row in absorbed {
                externalParts[row] = nil
                mergedExternalRows[row] = id
                scans.request(.external(row))
            }
            var fresh = scan.part
            // 扫的时候前面的同名文件夹移除了，名字已经顺移
            if let path = old?.scan.roots.first?.path { fresh.rename(to: path) }
            externalParts[id] = ExternalPart(displayName: displayName, scan: fresh)
            // 名字、是不是等重新授权变了，列表也要换
            if !scan.isUnchanged || old?.displayName != displayName || !absorbed.isEmpty { composeIndex() }
            guard let path = workspaces.first(where: { $0.id == id })?.path else {
                onIndexApplied?()
                return
            }
            scope = .externalFolder(path)
            changes = scan.diff?.renamed(from: scan.part.roots.first?.path ?? path, to: path)
        default:
            return
        }
        onIndexApplied?()
        guard let onFileChanges else { return }
        let suppressed = suppressedDiffTokens.values.reduce(into: Set<WorkspacePath>()) { $0.formUnion($1) }
        let reported = (changes?.changes ?? []).filter { change in
            change.kind != .deleted
                || !ignoresDeletions && !suppressed.contains(where: change.path.isSameOrDescendant)
        }
        onFileChanges(FileChangeBatch(
            changes: reported, caseOrNFCRenames: changes?.caseOrNFCRenames ?? [:], isRescan: true, rescanScope: scope
        ))
    }

    /// 应用内的操作自己会改会话、标签页和收藏，它动过的路径在这期间扫出来少了，不当成在外面删掉的。
    func withSuppressedDiff<T>(
        prefixes: [WorkspacePath],
        suppressICloud: Bool = false,
        _ body: () async throws -> T
    ) async rethrows -> T {
        let token = UUID()
        if !prefixes.isEmpty { suppressedDiffTokens[token] = Set(prefixes) }
        if suppressICloud { suppressesAllICloudDiffTokens.insert(token) }
        defer {
            suppressedDiffTokens.removeValue(forKey: token)
            suppressesAllICloudDiffTokens.remove(token)
        }
        return try await body()
    }

    private func applyICloudPart(_ part: ScannedPart?, documents: URL?) {
        iCloudPart = part
        indexedICloudDocumentsURL = documents
        // 同步状态表自己重算文件夹的汇总；正在进行的下载和实时元数据不是扫出来的，留着
        iCloudItems.replaceScanResults(
            files: part?.index.files ?? [],
            placeholderURLs: part?.placeholderURLs ?? [:],
            diskAvailability: part?.availability ?? [:],
            metadataKeys: part?.metadataKeys ?? [:]
        )
    }

    // MARK: - 工作区列表
    // 列表只在 `composeIndex` 里合成：文稿目录和 iCloud 容器里的顶级文件夹、挂载的外部文件夹，出自扫好的各份，不读磁盘。
    //
    // 文稿目录和容器里的文件夹没有存下来的 ID，按磁盘上的文件夹名记在 `appDocumentsIDByName`、`iCloudDocumentsIDByName` 里，
    // 第一次合成时分配，这次运行期间保持不变；改名、删除以后跟着改，见「附件位置与根文件夹的身份」一节。

    /// 从各份合成列表和索引，一起换上。
    private func composeIndex() {
        var list: [WorkspaceRecord] = []
        var index = FileIndex()
        for part in [localPart, iCloudPart ?? ScannedPart()] {
            index.merge(part.index)
            list += part.roots.map(managedRecord)
        }
        var listed = zip(list.map(\.id), (localPart.roots + (iCloudPart?.roots ?? [])).map(\.place)).map { (id: $0, place: $1) }

        hiddenExternalRows = [:]
        var unlistedParts: [IndexPart: Set<WorkspacePath>] = [.local: localPart.unlisted, .iCloud: iCloudPart?.unlisted ?? []].filter { !$0.value.isEmpty }
        var rows: [ExternalFolderNaming.Row] = []
        for row in externalMounts.rows {
            guard let part = externalParts[row.id] else {
                // 刚打开 App、还没扫到的，照上次的名字列出来；刚挂上的，扫完才列
                if let kept = followedExternalNames[row.id] {
                    rows.append(.init(id: row.id, displayName: row.displayName, keptName: kept.names.first))
                }
                continue
            }
            if let place = part.scan.roots.first?.place {
                // 指着同一处的只列一个
                if let twin = listed.first(where: { $0.place.isSame(as: place) }) {
                    hiddenExternalRows[row.id] = twin.id
                    continue
                }
                listed.append((row.id, place))
            }
            rows.append(.init(id: row.id, displayName: part.displayName))
        }
        let names = ExternalFolderNaming.listedNames(for: rows)
        for row in rows {
            guard let name = names[row.id] else { continue }
            let path = WorkspacePath(.external, [name])
            externalParts[row.id]?.scan.rename(to: path)
            let scan = externalParts[row.id]?.scan
            index.folders.insert(path)
            if let scan { index.merge(scan.index) }
            list.append(WorkspaceRecord(
                id: row.id, path: path, displayName: name, section: .external, rootURL: scan?.roots.first?.url, origin: .externalBookmark,
                bookmarkNeedsReauth: scan.map(\.roots.isEmpty) ?? false,
                isGitRepository: scan?.roots.first?.hasGit ?? false,
                externalStage: .folder(
                    isScanned: scan != nil, isReachable: scan?.roots.isEmpty == false, isFullyListed: scan?.unlisted.isEmpty != false
                )
            ))
            if let unlisted = scan?.unlisted, !unlisted.isEmpty { unlistedParts[.external(row.id)] = unlisted }
            // 新出现的外部文件夹从这个名字记起
            if followedExternalNames[row.id] == nil { followedExternalNames[row.id] = path }
        }

        indexRevision += 1
        workspaces = list
        externalNames = ExternalFolderNames(Dictionary(names.values.map { ($0, $0) }) { first, _ in first })
        unlistedFolders = unlistedParts
        folders = index.folders
        files = index.files
        childPaths = index.childPaths
        urlByLogicalPath = index.urls
        rootLooseFilesBySection = [.workspace: localPart.looseFiles, .iCloud: iCloudPart?.looseFiles ?? []].filter { !$0.value.isEmpty }
        guard !isICloudFrozen else { return }
        if iCloudState == .disabledByUser {
            lastNonEmptyICloudTree = nil
        } else if iCloudState.isAvailable, indexedICloudDocumentsURL != nil {
            let captured = captureLiveICloudTreeSnapshot()
            lastNonEmptyICloudTree = captured.isEmpty ? nil : captured
        }
    }

    /// 文稿目录、iCloud 容器里的一个顶级文件夹在列表里的那一行。
    private func managedRecord(_ root: ScannedPart.Root) -> WorkspaceRecord {
        let folderName = root.url.lastPathComponent
        func stableID(_ ids: inout [String: UUID]) -> UUID {
            let id = ids[folderName] ?? UUID()
            ids[folderName] = id
            return id
        }
        if root.path.isInICloud {
            return WorkspaceRecord(
                id: stableID(&iCloudDocumentsIDByName), path: root.path, displayName: root.path.name, section: .iCloud, rootURL: root.url,
                origin: .iCloudDocumentsFolder, bookmarkNeedsReauth: false, hasGitInsideICloudWarning: root.hasGit
            )
        }
        let isBuiltIn = folderName == Self.defaultWorkspaceName
        return WorkspaceRecord(
            id: isBuiltIn ? Self.builtInWorkspaceID : stableID(&appDocumentsIDByName), path: root.path, displayName: root.path.name,
            section: .workspace, rootURL: root.url, origin: isBuiltIn ? .builtIn : .appDocumentsFolder, bookmarkNeedsReauth: false,
            isGitRepository: root.hasGit
        )
    }

    // MARK: - 外部文件夹的挂载与卸载
    // 挂载表本身（存下来的书签、打开着的地址和占着的访问）在 `externalMounts` 里，由它保证一起变（ExternalFolderMounts.swift，
    // 修复重构计划 3E-4）。这一节是用它的地方：这个地址能不能挂，表改完以后工作区列表和文件索引怎么跟上，列表里的名字变了怎么报给上层。
    //   · 挂载、重新授权：表改完以后只扫描这一行，扫完列表、索引一起换上，新文件夹连同里面的文件一起出现；
    //   · 卸载：访问在改表时已经放掉，列表里不该还留着一行读不了的文件夹。列表马上换，索引在内存里跟着改名、去掉它，不等扫描。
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
            await rescan(touching: [.local])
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
            await rescan(touching: [.iCloud])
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
        let pick = await externalMounts.inspect(url, access: access, replacing: replacingWorkspaceID)
        // 做不出书签的在这里抛错（修复重构计划 3E-6 第 6 件）：挂载表、列表、文件索引都不动，开头那一次访问随函数返回结束
        let id = try externalMounts.mount(pick, replacing: replacingWorkspaceID)
        // 列表不先换，等扫描完和文件索引一起换上（作者 2026-12-16 定）。重新授权时并进了另一个工作区的那一行，这中间还在列表里
        await rescan(touching: [.external(id)])
        guard let record = workspaces.first(where: { $0.id == id || $0.id == hiddenExternalRows[id] }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return record
    }

    /// 移除一个外部文件夹：忘掉书签，放掉访问，原件不动。调用方先把里面打开的文稿存好关掉，随后重新扫描核对磁盘。
    /// 按 ID 认：等文稿关好的时候，别的同名文件夹可能先被移除，名字顺移了。
    func unmountExternalWorkspace(_ id: UUID) -> Bool {
        guard let ws = workspaces.first(where: { $0.id == id && $0.isExternalBookmark }) else { return false }
        // 指着同一处、没列出来的一起移除，不然这一行没了，它又冒出来
        let rows = [id] + hiddenExternalRows.filter { $0.value == id }.map(\.key)
        externalMounts.unmount(rows)
        for row in rows {
            externalParts[row] = nil
            scans.request(.external(row))
        }
        if assetFolderSettings.removeValue(forKey: assetSettingsKey(for: ws)) != nil {
            persistAssetFolderSettings()
        }
        composeIndex()
        onIndexApplied?()
        return true
    }

    /// 上次取过以后，外部文件夹移除了哪些、换了哪些名字。共享层在列表和索引刚换上的那一刻取（`onIndexApplied`），
    /// 先去掉移除的，再套改名（排在后面的同名文件夹会顶上移除的那个名字），都套好了再 `persistFollowedExternalNames`。
    /// 拿现在的列表和上层已经跟上的名字按 ID 比，不由每一笔挂载各记各的：各记各的会把同一次改名报两遍，也会盖掉别人还没取走的。
    func consumeExternalNameChanges() -> (removed: [WorkspacePath], renamed: [(old: WorkspacePath, new: WorkspacePath)]) {
        let current = Dictionary(workspaces.map { ($0.id, $0.path) }) { first, _ in first }
        var followed = Dictionary(workspaces.filter(\.isExternalBookmark).map { ($0.id, $0.path) }) { first, _ in first }
        var removed: [WorkspacePath] = [], renamed: [(old: WorkspacePath, new: WorkspacePath)] = []
        for (id, old) in followedExternalNames {
            var row = id
            while let next = mergedExternalRows[row] { row = next }
            // 还挂着，只是和别的文件夹指到了同一处，列表里只留了那一个：跟到那一个。留着旧名字，以后就会指到别人的文稿
            if let new = current[hiddenExternalRows[row] ?? row] {
                if new != old { renamed.append((old: old, new: new)) }
            } else if externalMounts.contains(row) {
                followed[id] = old
            } else {
                removed.append(old)
            }
        }
        followedExternalNames = followed
        mergedExternalRows = [:]
        return (removed, renamed)
    }

    /// 收藏、标签页、最近项目都跟上了，记下来。先改完它们再记：中间被关掉的，下次打开再跟一遍。
    func persistFollowedExternalNames() {
        let names = Dictionary(uniqueKeysWithValues: followedExternalNames.map { ($0.key.uuidString, $0.value.stored) })
        if names != defaults.dictionary(forKey: Self.followedExternalNamesKey) as? [String: String] {
            defaults.set(names, forKey: Self.followedExternalNamesKey)
        }
    }

    /// 上次各外部文件夹在列表里叫什么。记着、但认不出的，照挂载表里的名字列出来：提供器一直不回应，也看得到、移除得掉。
    private static func savedExternalNames(in defaults: UserDefaults, of rows: [(id: UUID, displayName: String)]) -> [UUID: WorkspacePath] {
        let saved = defaults.dictionary(forKey: followedExternalNamesKey) as? [String: String] ?? [:]
        let paths = Dictionary(saved.compactMap { id, address in UUID(uuidString: id).map { ($0, WorkspacePath(stored: address)) } }) { first, _ in first }
        let listed = rows.compactMap { row in
            paths[row.id].map { ExternalFolderNaming.Row(id: row.id, displayName: row.displayName, keptName: $0?.names.first) }
        }
        let names = ExternalFolderNaming.listedNames(for: listed).mapValues { WorkspacePath(.external, [$0]) }
        return paths.compactMapValues { $0 }.merging(names) { saved, _ in saved }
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

    /// 设置里这一行现在的附件位置；根文件夹已经不在了为 nil。
    func assetFolderSetting(for target: AssetFolderTarget) -> AssetFolderSetting? {
        switch target {
        case .folder(let id): workspaces.first { $0.id == id }.map { assetFolderSetting(for: $0) }
        case .localRoot: rootLooseAssetFolderSetting(isICloud: false)
        case .iCloudRoot: isICloudContainerAvailable ? rootLooseAssetFolderSetting(isICloud: true) : nil
        }
    }

    /// 根文件夹已经不在了的不存。
    func setAssetFolderSetting(_ setting: AssetFolderSetting, for target: AssetFolderTarget) {
        guard assetFolderSetting(for: target) != nil else { return }
        switch target {
        case .folder(let id):
            if let workspace = workspaces.first(where: { $0.id == id }) { setAssetFolderSetting(setting, for: workspace) }
        case .localRoot: setRootLooseAssetFolderSetting(setting, isICloud: false)
        case .iCloudRoot: setRootLooseAssetFolderSetting(setting, isICloud: true)
        }
    }

    /// 本地、iCloud 根目录下散着的文稿的附件设置。
    func rootLooseAssetFolderSetting(isICloud: Bool) -> AssetFolderSetting {
        assetFolderSettings[isICloud ? Self.iCloudRootAssetKey : Self.localRootAssetKey] ?? .standard
    }

    func setRootLooseAssetFolderSetting(_ setting: AssetFolderSetting, isICloud: Bool) {
        let key = isICloud ? Self.iCloudRootAssetKey : Self.localRootAssetKey
        assetFolderSettings[key] = setting
        persistAssetFolderSettings()
    }

    /// 文稿所在根文件夹或根目录的附件设置。
    func assetFolderSetting(forDocument path: WorkspacePath) -> AssetFolderSetting? {
        if path.parent == nil {
            return rootLooseAssetFolderSetting(isICloud: path.isInICloud)
        }
        guard let workspace = workspace(at: path.root) else { return nil }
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
    // 容器状态（`iCloudState`）在这里改。文件的同步状态都在 `iCloudItems` 里，三处来的消息交给它：
    // 实时元数据（`applyMetadataAvailability`，容器不可用时清空）、扫描结果（`applyICloudPart`）、
    // App 自己发起的下载的经过（`ensureDownloaded`）。文件夹的汇总由它自己重算，这里不用管。
    // 同步状态的只读查询在 WorkspaceStore+ICloud.swift。

    /// 必须在收到系统通知时同步作废，而不是等异步会话清理结束。
    @discardableResult
    func beginICloudImportTransition() -> UUID {
        let generation = advanceICloudImportGeneration()
        pendingICloudImportGeneration = generation
        // 即使换号前后容器 URL 相同，通知到达时也要切断旧下载。外部挂载不受影响。
        for path in inFlightDownloads.invalidate(where: \.isInICloud) {
            iCloudItems.downloadDidEnd(at: path)
        }
        iCloudItems.removeAllMetadata()
        return generation
    }

    /// 替旧代次等着扫描的马上放行。
    @discardableResult
    private func advanceICloudImportGeneration() -> UUID {
        let old = iCloudImportFence.generation
        let new = iCloudImportFence.advance()
        scans.giveUp(old)
        return new
    }

    func isCurrentICloudImportGeneration(_ generation: UUID) -> Bool {
        iCloudImportFence.generation == generation
    }

    func suspendICloudImports(_ suspended: Bool) {
        iCloudImportsSuspended = suspended
        if suspended { advanceICloudImportGeneration() }
    }

    func canUseICloudImportGeneration(_ generation: UUID) -> Bool {
        isICloudContainerAvailable && pendingICloudImportGeneration == nil
            && !iCloudImportsSuspended && iCloudImportFence.generation == generation
    }

    private func captureLiveICloudTreeSnapshot() -> FrozenICloudTreeSnapshot {
        FrozenICloudTreeSnapshot(
            workspaces: workspaces.filter(\.isICloud),
            folders: iCloudPart?.index.folders ?? [],
            files: iCloudPart?.index.files ?? [],
            childPaths: iCloudPart?.index.childPaths ?? [:],
            rootLooseFiles: iCloudPart?.looseFiles ?? []
        )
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
            // 从实时索引里拿掉；正在扫的那一次不作数，等着它的人放行
            applyICloudPart(nil, documents: nil)
            composeIndex()
            onIndexApplied?()
            scans.request(.iCloud)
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

    /// 换上新状态，等 iCloud 那一份按它扫完。等的时候又换了代次（换号、重新连接、开始关 iCloud 云盘）就不等了，
    /// 调用方自己看代次还对不对：扫描可能一直不回来，后面的状态不能跟着它停住。
    func updateICloudState(_ state: ICloudAvailabilityState, announcedGeneration: UUID? = nil) async {
        let changed = iCloudState != state
        let generation = announcedGeneration ?? (changed ? beginICloudImportTransition() : nil)
        let hadLiveICloud = iCloudPart.map { !$0.roots.isEmpty || !$0.looseFiles.isEmpty } ?? false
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
            await rescan(touching: [.iCloud], generation: generation ?? iCloudImportFence.generation)
        }
    }

    /// `availabilities` 按实时元数据的键（规范化的磁盘路径）。
    func applyMetadataAvailability(_ availabilities: [String: ICloudItemAvailability]) {
        guard !isICloudFrozen else { return }
        iCloudItems.replaceMetadata(availabilities)
    }

    /// 冻结恢复重载期间的占位符下载：统一接入 `inFlightDownloads` 去重表，再次冻结推进代次时立即取消底层下载并唤醒等待者。
    func downloadForFrozenReload(
        path: WorkspacePath,
        logicalURL: URL,
        placeholderURL: URL?,
        expectedGeneration: UUID
    ) async throws -> URL {
        guard !Task.isCancelled, isCurrentICloudImportGeneration(expectedGeneration) else {
            throw ICloudDownloadError.cancelled
        }
        let downloader = downloadUbiquitousItem
        let ready = try await inFlightDownloads.download(path: path) { try await downloader(logicalURL, placeholderURL, false) }
        guard !Task.isCancelled, isCurrentICloudImportGeneration(expectedGeneration) else {
            throw ICloudDownloadError.cancelled
        }
        return ready
    }

    /// 确保云端文件下载到位；同路径并发请求自动共享同一底层下载任务，单个调用取消不会误伤其他等待者。
    /// `waitForCurrent` 为 true 时（如用户显式点「立即下载」），即使已有旧版本地副本（`.outdated`）也等待最新版到位。
    @discardableResult
    func ensureDownloaded(
        path: WorkspacePath,
        waitForCurrent: Bool = false,
        rescanOnComplete: Bool = true
    ) async throws -> URL {
        guard let logicalURL = urlByLogicalPath[path] else {
            throw CocoaError(.fileNoSuchFile)
        }

        let generation = path.isInICloud ? iCloudImportFence.generation : nil
        if generation != nil, !isICloudContainerAvailable || stage(of: .iCloud) == .waiting {
            throw ICloudDownloadError.cancelled
        }
        let download: InFlightDownloads<WorkspacePath>.Download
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
                observer: InFlightDownloads<WorkspacePath>.Observer(
                    succeeded: { [weak self] in self?.iCloudItems.downloadDidSucceed(at: path) },
                    rescan: { [weak self] in await self?.rescan(touching: [.iCloud]) },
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

    private func downloadDidFail(at path: WorkspacePath, error: any Error) {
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
