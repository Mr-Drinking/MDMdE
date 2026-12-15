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

import Foundation
import MarkdownCore
import Observation
import UIKit

nonisolated enum WorkspaceSection: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    /// App 内部本机工作区（`Documents/` 下的文件夹与根目录散文件，含其中的本地 Git 仓库，前缀 `Workspace/`）。
    case workspace
    /// 专属 iCloud 云盘容器工作区（`iCloud云盘 › 斟酌`，前缀 `iCloud/`）。
    case iCloud
    /// 工作区外的本机文件夹与外部文稿（`打开文件夹…` 挂载的本机文件夹/外部 Git 仓库与 `外部文稿`，前缀 `iPhone/` 或 `iPad/`）。
    case device

    var id: Self { self }

    func sectionTitle(localDeviceName: String) -> String {
        switch self {
        case .workspace: return "本地工作区"
        case .iCloud: return "iCloud工作区"
        case .device: return "我的\(localDeviceName)"
        }
    }

    /// 界面路径展示使用的位置作用域：`Workspace/`、`iCloud/` 与 `iPhone/`（iPad 上为 `iPad/`）。
    var displayScope: WorkspaceDisplayScope {
        switch self {
        case .workspace: return .workspace
        case .iCloud: return .iCloud
        case .device: return .device
        }
    }

    init?(fromStored raw: String) {
        switch raw {
        case "workspace", "工作区", "本地工作区", "local", "本机": self = .workspace
        case "iCloud", "iCloud工作区": self = .iCloud
        case "device", "外部", "我的iPhone", "我的iPad": self = .device
        default: return nil
        }
    }
}

nonisolated enum ExternalICloudNotAllowedError: LocalizedError, Equatable {
    case folder
    case file

    var errorDescription: String? {
        switch self {
        case .folder:
            "不支持直接打开外部云盘文件夹。请将文件夹移入“iCloud云盘 › 斟酌”或本机后编辑。"
        case .file:
            "不支持直接打开外部云盘文稿。请将文稿移入“iCloud云盘 › 斟酌”或本机后编辑。"
        }
    }
}

nonisolated enum ICloudDriveDisabledError: LocalizedError, Equatable {
    case folder
    case file

    var errorDescription: String? {
        switch self {
        case .folder:
            "已在设置中关闭iCloud云盘。请先在“设置 › iCloud”中开启“使用iCloud云盘”后再打开此文件夹。"
        case .file:
            "已在设置中关闭iCloud云盘。请先在“设置 › iCloud”中开启“使用iCloud云盘”后再打开这篇文稿。"
        }
    }
}

nonisolated enum GitMoveIntoICloudNotAllowedError: LocalizedError, Equatable {
    case containsGitRepository(String)

    var errorDescription: String? {
        switch self {
        case .containsGitRepository(let name):
            "“\(name)”包含Git仓库，不能移入iCloud工作区，以防云端同步产生冲突副本损坏仓库。"
        }
    }
}

nonisolated enum IntraBatchCollisionError: LocalizedError, Equatable {
    case duplicateName(String)

    var errorDescription: String? {
        switch self {
        case .duplicateName(let name):
            "同一批项目中存在仅大小写不同或重名的“\(name)”，已取消操作以防互相覆盖。"
        }
    }
}

nonisolated enum BuiltInWorkspaceAlreadyManagedError: LocalizedError, Equatable {
    case localDocumentsRoot
    case iCloudDocumentsRoot

    var errorDescription: String? {
        switch self {
        case .localDocumentsRoot:
            "该目录已是斟酌的“本地工作区”，请直接在文件列表中查看或新建文稿。"
        case .iCloudDocumentsRoot:
            "该目录已是斟酌的“iCloud工作区”，请直接在文件列表中查看或新建文稿。"
        }
    }
}

nonisolated enum WorkspaceOrigin: Equatable, Hashable, Sendable {
    case builtIn
    case appDocumentsFolder
    case iCloudDocumentsFolder
    case externalBookmark
    case externalSingleFiles
}

nonisolated struct WorkspaceRecord: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    var name: String
    var section: WorkspaceSection
    var rootURL: URL?
    let origin: WorkspaceOrigin
    var bookmarkNeedsReauth: Bool
    /// 该工作区是本地或外部本机 Git 仓库（目录内存在 `.git` 且不在 iCloud 内；文件树里用橙色齿轮实心文件夹图标区分）。
    var isGitRepository: Bool = false
    /// 该工作区位于 iCloud 且目录内存在 `.git`（iCloud 与 Git 互斥，需提示风险并禁用 Git 入口）。
    var hasGitInsideICloudWarning: Bool = false

    /// 界面展示名称：自动剥除内部 `iCloud:` / `Device:` 作用域前缀。
    var displayName: String { WorkspacePath.name(of: name) }
    var displayScope: WorkspaceDisplayScope { section.displayScope }
    var isICloud: Bool { section == .iCloud }
    var isBuiltIn: Bool { origin == .builtIn }
    var isExternalBookmark: Bool { origin == .externalBookmark }
    var isAppDocumentsFolder: Bool { origin == .appDocumentsFolder }
    var isICloudDocumentsFolder: Bool { origin == .iCloudDocumentsFolder }
    var isICloudContainerWorkspace: Bool { origin == .iCloudDocumentsFolder }
    /// 本机或专属 iCloud 容器里的顶级文件夹（均可重命名与删除）。
    var isManagedRootFolder: Bool { origin == .appDocumentsFolder || origin == .iCloudDocumentsFolder }
    var isExternalSingleFiles: Bool { origin == .externalSingleFiles }
}

enum MoveConflictPolicy: Equatable, Sendable {
    case ask
    case replace
    case keepBoth
    case skip
}

struct MoveConflict: Identifiable, Equatable, Sendable {
    let id = UUID()
    let sourcePath: String
    let destinationFolder: String
    let existingPath: String
}

struct MoveResult: Sendable {
    var mapping: [String: String]
    var conflicts: [MoveConflict]
    var replacedPaths: [String]
}

/// 一批文件操作做到一半出错：已经做完的部分照常交回界面（改标签页路径、关掉被替换或删除的），再报这个错。
nonisolated struct PartialFileOperationError<Completed: Sendable>: LocalizedError {
    var completed: Completed
    var underlying: any Error

    var errorDescription: String? { underlying.localizedDescription }
}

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

struct DeleteResult: Sendable {
    var deletedPaths: [String]
    var needsPermanentConfirmation: [String]
}

private struct SavedBookmark: Codable {
    let id: UUID
    var displayName: String
    var bookmarkData: Data
}

private struct SavedStandaloneFile: Codable {
    var lastKnownPath: String
    var bookmarkData: Data?
}

nonisolated final class SecurityScopedFileAccess: Sendable {
    private let url: URL
    private let didStart: Bool

    init(_ url: URL) {
        self.url = url
        didStart = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if didStart { url.stopAccessingSecurityScopedResource() }
    }
}

private nonisolated struct ScanSnapshot: Sendable {
    var folders: Set<String> = []
    var files: Set<String> = []
    var childPaths: [String: [String]] = [:]
    var rootLooseFilesBySection: [WorkspaceSection: [String]] = [:]
    var urlByLogicalPath: [String: URL] = [:]
    var placeholderURLByLogicalPath: [String: URL] = [:]
    var availabilityByLogicalPath: [String: ICloudItemAvailability] = [:]
    var normalizedKeyByLogicalPath: [String: String] = [:]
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

    private let defaults: UserDefaults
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
    /// 通过系统「文件」App 直接打开的独立外部单文件（按逻辑路径索引）。
    @ObservationIgnored private var standaloneFileURLs: [String: URL] = [:]
    @ObservationIgnored private var standaloneBookmarks: [String: SavedStandaloneFile] = [:]
    private var unavailableStandaloneFiles: Set<String> = []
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
    private static let iCloudSeededKey = "mdmde_didSeedICloudDefaultWorkspace_v1"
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

    private let trashItem: @Sendable (URL) throws -> Void
    private let downloadUbiquitousItem: @Sendable (URL, URL?, Bool) async throws -> URL
    private let evictICloudDirectory: @Sendable (URL) -> Void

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
        reloadWorkspaceList()
        applyScanSnapshot(
            Self.buildSnapshot(
                workspaces: workspaces,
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

    private var builtInRootURL: URL {
        documentsDirectoryURL.appending(path: Self.defaultWorkspaceName, directoryHint: .isDirectory)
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

    // MARK: - 独立外部单文件接入（从「文件」App 用斟酌打开单个文稿）

    /// 系统交来的单个文稿（`onOpenURL`）：已在某个工作区里的直接打开；App 沙盒里的拷贝（别的 App「用斟酌打开」）是导入，
    /// 挪进「外部文稿」文件夹；沙盒外的原件（从「文件」App 打开）是打开，只登记引用（外部云盘单文件拒绝）。返回逻辑路径。
    func receiveIncomingFile(url: URL) async throws -> String {
        let access = SecurityScopedFileAccess(url)
        defer { withExtendedLifetime(access) {} }
        let logicalURL = ICloudPlaceholder.logicalURL(fromDiskURL: url)
        if let existing = existingLogicalPath(forFileURL: logicalURL) {
            return existing
        }
        let canonical = canonicalURL(logicalURL)
        // 若文件落在本地 Documents/、自家 iCloud 容器或任一已挂载工作区，先重扫再查，防止索引滞后时把工作区里的文件误抢进「外部文稿」
        let isInsideKnownWorkspace = Self.isSameOrDescendant(canonical, of: documentsDirectoryURL)
            || (iCloudDocumentsDirectoryURL.map { Self.isSameOrDescendant(canonical, of: $0) } ?? false)
            || workspaces.contains(where: { $0.rootURL.map { Self.isSameOrDescendant(canonical, of: $0) } == true })
        if isInsideKnownWorkspace {
            let isInInbox = inboxURL.map { Self.isSameOrDescendant(canonical, of: $0) } ?? false
            if !isInInbox {
                await rescanAllWorkspacesAsync()
                if let existing = existingLogicalPath(forFileURL: logicalURL) {
                    return existing
                }
            }
        }
        if isOwnICloudContainerURL(url), !isICloudContainerAvailable {
            throw ICloudDriveDisabledError.file
        }
        if isExternalICloudURL(url) {
            throw ExternalICloudNotAllowedError.file
        }
        let containerPath = canonicalURL(URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)).path
        let canonicalIncoming = canonicalURL(url)
        let isInsideLocalDocuments = Self.isSameOrDescendant(canonicalIncoming, of: documentsDirectoryURL)
        let isInInbox = inboxURL.map { Self.isSameOrDescendant(canonicalIncoming, of: $0) } ?? false
        // 仅对系统转交拷贝（Documents/Inbox 或沙盒 Documents/ 以外的临时目录）执行挪入「外部文稿」；
        // 落在用户 Documents/ 下但未被文件树索引的文件（如 .gitignore、.git/config、包内文件）严禁挪走破坏原目录结构。
        if ExternalDocumentRules.isCopyInsideContainer(filePath: canonicalIncoming.path, containerPath: containerPath),
           (!isInsideLocalDocuments || isInInbox)
        {
            return try await adoptHandedOverCopy(at: url)
        }
        return try await registerExternalSingleFile(url: url)
    }

    /// 已经在某个工作区里（不算原地打开的外部文稿引用）的文件的逻辑路径（供外部移动/改名映射复用）。
    func existingLogicalPath(forFileURL url: URL) -> String? {
        let standardized = url.standardizedFileURL.path
        if let hit = urlByLogicalPath.first(where: {
            !isStandaloneFile(at: $0.key) && $0.value.standardizedFileURL.path == standardized
        }) {
            return hit.key
        }
        // 路径写法不同（`/private/var` 与 `/var`、符号链接）时再逐个解析比较；入参规范路径与文件标识提到循环外只查一次
        let target = canonicalURL(url).path
        let targetID = Self.freshFileResourceIdentifier(for: url)
        return urlByLogicalPath.first(where: {
            guard !isStandaloneFile(at: $0.key), isFile($0.key) else { return false }
            if canonicalURL($0.value).path == target { return true }
            if let targetID, let entryID = Self.freshFileResourceIdentifier(for: $0.value) {
                return entryID.isEqual(targetID)
            }
            return false
        })?.key
    }

    /// 「外部文稿」下已经用掉的名字：真文件夹里的项目加上原地打开的引用。
    private func takenExternalDocumentNames() -> Set<String> {
        var taken = Set(
            standaloneBookmarks.keys
                .filter { WorkspacePath.parent(of: $0) == Self.standaloneWorkspaceName }
                .map(WorkspacePath.name)
        )
        let onDisk = (try? FileManager.default.contentsOfDirectory(atPath: externalDocumentsFolderURL.path)) ?? []
        taken.formUnion(onDisk)
        return taken
    }

    /// 别的 App 交来的拷贝挪进「外部文稿」文件夹（挪不走就拷一份），返回逻辑路径。
    private func adoptHandedOverCopy(at url: URL) async throws -> String {
        let name = try moveCopyIntoExternalDocumentsFolder(url)
        await rescanAllWorkspacesAsync()
        return "\(Self.standaloneWorkspaceName)/\(name)"
    }

    private func moveCopyIntoExternalDocumentsFolder(_ url: URL) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: externalDocumentsFolderURL, withIntermediateDirectories: true)
        let name = ExternalDocumentRules.uniqueName(for: url.lastPathComponent, taken: takenExternalDocumentNames())
        let destination = externalDocumentsFolderURL.appending(path: name)
        do {
            try Self.coordinatedMoveItemSync(from: url, to: destination)
        } catch {
            try Self.coordinatedCopyItemSync(from: url, to: destination)
            try? fm.removeItem(at: url)
        }
        removeInboxIfEmpty()
        return name
    }

    /// 只接管磁盘上确实叫 Inbox 的系统目录。旧版本可能创建过大小写不同的用户目录。
    private var inboxURL: URL? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let items = try? FileManager.default.contentsOfDirectory(
            at: documentsDirectoryURL, includingPropertiesForKeys: Array(keys)
        )
        guard let inbox = items?.first(where: { $0.lastPathComponent == "Inbox" }),
              let values = try? inbox.resourceValues(forKeys: keys),
              values.isDirectory == true, values.isSymbolicLink != true else { return nil }
        return inbox
    }

    /// 拷贝挪走后留下的空 Inbox 文件夹删掉，免得「文件」App 里多一个空文件夹（系统下次交来文件时会重建）。
    private func removeInboxIfEmpty() {
        let fm = FileManager.default
        guard let inboxURL, let rest = try? fm.contentsOfDirectory(atPath: inboxURL.path), rest.isEmpty else { return }
        try? fm.removeItem(at: inboxURL)
    }

    /// 上次没来得及处理的拷贝（App 收到文件后被关掉）：启动时一并挪进「外部文稿」，`Documents/Inbox` 不再作为文件夹出现。
    private func adoptLeftoverInboxCopies() {
        guard let inboxURL else { return }
        let items = (try? FileManager.default.contentsOfDirectory(
            at: inboxURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        for item in items {
            _ = try? moveCopyIntoExternalDocumentsFolder(item)
        }
        removeInboxIfEmpty()
    }

    /// 原地打开一个外部文稿（「文件」App 里的原件、文件面板「打开文件…」）：只登记引用，列在「外部文稿」下；
    /// 位于专属 iCloud 容器外的外部云盘单文件一律拒绝。
    func registerExternalSingleFile(url: URL) async throws -> String {
        let access = SecurityScopedFileAccess(url)
        defer { withExtendedLifetime(access) {} }
        let logicalURL = ICloudPlaceholder.logicalURL(fromDiskURL: url)
        let canonical = canonicalURL(logicalURL)
        let canonicalPath = canonical.path
        if let existing = existingLogicalPath(forFileURL: logicalURL) {
            return existing
        }
        let isInsideKnownWorkspace = Self.isSameOrDescendant(canonical, of: documentsDirectoryURL)
            || (iCloudDocumentsDirectoryURL.map { Self.isSameOrDescendant(canonical, of: $0) } ?? false)
            || workspaces.contains(where: { $0.rootURL.map { Self.isSameOrDescendant(canonical, of: $0) } == true })
        if isInsideKnownWorkspace {
            await rescanAllWorkspacesAsync()
            if let existing = existingLogicalPath(forFileURL: logicalURL) {
                return existing
            }
        }
        if isOwnICloudContainerURL(url), !isICloudContainerAvailable {
            throw ICloudDriveDisabledError.file
        }
        if isExternalICloudURL(url) {
            throw ExternalICloudNotAllowedError.file
        }
        let knownPath = standaloneBookmarks.first(where: {
            $0.value.lastKnownPath == canonicalPath
                || standaloneFileURLs[$0.key].map { Self.sameFile($0, logicalURL) } == true
        })?.key
        let name = ExternalDocumentRules.uniqueName(for: logicalURL.lastPathComponent, taken: takenExternalDocumentNames())
        let candidate = knownPath ?? "\(Self.standaloneWorkspaceName)/\(name)"
        standaloneFileURLs[candidate] = logicalURL
        standaloneBookmarks[candidate] = SavedStandaloneFile(
            lastKnownPath: canonicalPath,
            bookmarkData: (try? url.bookmarkData(options: .minimalBookmark)) ?? standaloneBookmarks[candidate]?.bookmarkData
        )
        unavailableStandaloneFiles.remove(candidate)
        persistStandaloneBookmarks()
        await rescanAllWorkspacesAsync()
        return candidate
    }

    func isStandaloneFile(at path: String) -> Bool {
        standaloneBookmarks[path] != nil
    }

    func standaloneFileNeedsReauth(at path: String) -> Bool {
        if unavailableStandaloneFiles.contains(path) { return true }
        if standaloneBookmarks[path] != nil && !isFile(path) { return true }
        // 兼容旧版未迁移的 `外部文稿/...` 标签路径；已导入到 `Documents/外部文稿/` 后在外部被删的普通拷贝不算失效书签
        let parent = WorkspacePath.parent(of: path)
        return parent == Self.standaloneFolderName && !isFile(path)
    }

    /// 原地打开的独立外部文稿在外部（「文件」App 等）被移动或改名时，同步迁移其 URL、书签与逻辑路径。
    func migrateStandaloneExternalMove(from oldPath: String, to newURL: URL) async -> String? {
        guard isStandaloneFile(at: oldPath) else { return nil }
        let oldRecord = standaloneBookmarks.removeValue(forKey: oldPath)
        standaloneFileURLs.removeValue(forKey: oldPath)
        unavailableStandaloneFiles.remove(oldPath)

        var taken = takenExternalDocumentNames()
        taken.remove(WorkspacePath.name(of: oldPath))
        let nextFileName = ExternalDocumentRules.uniqueName(for: newURL.lastPathComponent, taken: taken)
        let newPath = "\(Self.standaloneWorkspaceName)/\(nextFileName)"

        // 优先重解析旧书签以保留安全作用域权限（iOS 书签跟踪 inode/文件标识），否则退回传入的新 URL
        var resolvedURL = newURL
        if let oldData = oldRecord?.bookmarkData {
            var isStale = false
            if let restored = try? URL(
                resolvingBookmarkData: oldData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ), Self.sameFile(restored, newURL) {
                resolvedURL = restored
            }
        }
        let access = SecurityScopedFileAccess(resolvedURL)
        defer { withExtendedLifetime(access) {} }
        let renewedBookmark = (try? resolvedURL.bookmarkData(options: .minimalBookmark)) ?? oldRecord?.bookmarkData
        standaloneFileURLs[newPath] = resolvedURL
        standaloneBookmarks[newPath] = SavedStandaloneFile(
            lastKnownPath: canonicalURL(resolvedURL).path,
            bookmarkData: renewedBookmark
        )
        persistStandaloneBookmarks()
        await rescanAllWorkspacesAsync()
        return newPath
    }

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

    // MARK: - 附件位置（每个根文件夹各自设置，MarkdownCore.AssetFolderRules）

    /// 文档目录与 iCloud 容器里的文件夹每次启动都拿到新的 ID，按各自前缀加文件夹名记；别的根文件夹按 ID 记。
    private func assetSettingsKey(for workspace: WorkspaceRecord) -> String {
        if workspace.isAppDocumentsFolder, let url = workspace.rootURL {
            return "folder:" + url.lastPathComponent
        }
        if workspace.isICloudDocumentsFolder, let url = workspace.rootURL {
            return "icloud-folder:" + url.lastPathComponent
        }
        return "id:" + workspace.id.uuidString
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

    // MARK: - 安全书签加载与挂载外部文件夹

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

    private func reloadWorkspaceList() {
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
        syncAppDocumentsAndCombineWorkspaces()
    }

    private func canonicalURL(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    /// 读取磁盘最新的底层文件标识（先清 URL 缓存，防止原子写更换 inode 后命中陈旧值）。
    nonisolated static func freshFileResourceIdentifier(for url: URL) -> NSObject? {
        (try? ICloudSyncService.freshURL(url).resourceValues(forKeys: [.fileResourceIdentifierKey]))?
            .fileResourceIdentifier as? NSObject
    }

    /// 跨大小写敏感/不敏感卷与符号链接判断两个地址是否指向同一个底层文件或目录。
    nonisolated static func sameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        let lhsID = freshFileResourceIdentifier(for: lhs)
        let rhsID = freshFileResourceIdentifier(for: rhs)
        if let lhsID, let rhsID {
            return lhsID.isEqual(rhsID)
        }
        let lhsNorm = ICloudWorkspaceRules.normalizeFilePath(lhs.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false))
        let rhsNorm = ICloudWorkspaceRules.normalizeFilePath(rhs.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false))
        return lhsNorm == rhsNorm
    }

    /// 判断 `candidate` 是否就是 `ancestor` 或位于其子树内（不依赖路径字符串大小写）。
    nonisolated static func isSameOrDescendant(_ candidate: URL, of ancestor: URL) -> Bool {
        let resolvedAncestor = ancestor.resolvingSymlinksInPath().standardizedFileURL
        var current = candidate.resolvingSymlinksInPath().standardizedFileURL
        while true {
            if sameFile(current, resolvedAncestor) { return true }
            if current.path == "/" || current.path.isEmpty { return false }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { return false }
            current = parent
        }
    }

    nonisolated static func directoryEntryNames(at directory: URL) -> [String]? {
        let fm = FileManager.default
        if let names = try? fm.contentsOfDirectory(atPath: directory.path) {
            return names
        }
        var coordError: NSError?
        var names: [String]?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: [], error: &coordError) { coordinated in
            names = try? fm.contentsOfDirectory(atPath: coordinated.path)
        }
        return names
    }

    /// 查找 `directory` 内与 `name` 冲突（精确优先，其次不区分大小写）的磁盘真实条目名（含 iCloud 未下载占位符还原名）；无冲突返回 nil。
    nonisolated static func conflictingEntryName(
        in directory: URL,
        matching name: String,
        excludingExact excludedName: String? = nil
    ) -> String? {
        if let rawEntries = directoryEntryNames(at: directory) {
            var logicalEntries: [String] = []
            logicalEntries.reserveCapacity(rawEntries.count)
            for entry in rawEntries {
                if let realName = ICloudPlaceholder.realFileName(fromPlaceholderName: entry) {
                    logicalEntries.append(realName)
                } else {
                    logicalEntries.append(entry)
                }
            }
            return FileNameCollisionRules.conflictingName(for: name, in: logicalEntries, excludingExact: excludedName)
        }
        let candidate = directory.appending(path: name)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return nil }
        if let excludedName, sameFile(candidate, directory.appending(path: excludedName)) {
            return nil
        }
        return (try? candidate.resourceValues(forKeys: [.nameKey]))?.name ?? name
    }

    /// 查找 `directory` 下名字匹配（精确优先，其次不区分大小写）的真实子目录名（排除文件与文件包）。
    nonisolated static func existingSubdirectoryName(in directory: URL, matching preferredName: String) -> String? {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        var items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )
        if items == nil {
            var coordError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: directory, options: [], error: &coordError) { coordinated in
                items = try? fm.contentsOfDirectory(
                    at: coordinated,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles]
                )
            }
        }
        guard let items else { return nil }
        let directoryNames = items.compactMap { item -> String? in
            let values = try? item.resourceValues(forKeys: Set(keys))
            guard values?.isDirectory == true, values?.isPackage != true else { return nil }
            return item.lastPathComponent
        }
        return FileNameCollisionRules.conflictingName(for: preferredName, in: directoryNames)
    }

    /// 逐段核对相对路径各段是否与磁盘上的真实文件名大小写完全一致（在不区分大小写卷上也能对齐 GitHub 与真机 APFS）。
    /// `allowICloudPlaceholder` 为 true 时，末段允许匹配精确大小写的 `.文件名.icloud` 占位符。
    nonisolated static func hasExactCasePath(
        relativeComponents: [String],
        under root: URL,
        allowICloudPlaceholder: Bool = false
    ) -> Bool {
        var current = root
        for (index, component) in relativeComponents.enumerated() {
            let next = current.appending(path: component)
            if let actualName = (try? next.resourceValues(forKeys: [.nameKey]))?.name,
               actualName == component
            {
                current = next
                continue
            }
            if allowICloudPlaceholder, index == relativeComponents.count - 1 {
                let placeholderName = ICloudPlaceholder.placeholderName(forRealFileName: component)
                let placeholderURL = current.appending(path: placeholderName)
                if let actualName = (try? placeholderURL.resourceValues(forKeys: [.nameKey]))?.name,
                   actualName == placeholderName
                {
                    return true
                }
            }
            return false
        }
        return true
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

    nonisolated private static func listTopLevelItems(at directory: URL, keys: [URLResourceKey]) -> [URL] {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: []) {
            return items
        }
        var coordError: NSError?
        var items: [URL]?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: [], error: &coordError) { coordinated in
            items = try? fm.contentsOfDirectory(at: coordinated, includingPropertiesForKeys: keys, options: [])
        }
        return items ?? []
    }

    private func syncAppDocumentsAndCombineWorkspaces(prefetchedICloudTopItems: [URL]? = nil) {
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

        workspaces = list
    }

    /// 供旧持久化路径（未带 `Device:` 前缀的外部工作区路径或已废弃的 `斟酌（根目录）` 路径）无缝迁入当前命名空间。
    func migrateLegacyLogicalPath(_ rawPath: String) -> String {
        let looseMigrated = WorkspacePath.migratingLegacyLooseRootPath(rawPath)
        guard !looseMigrated.isEmpty else { return "" }
        if WorkspacePath.isICloudContainerPath(looseMigrated) || WorkspacePath.isDeviceScopePath(looseMigrated) {
            return looseMigrated
        }
        let wsName = WorkspacePath.workspace(of: looseMigrated)
        if wsName == Self.standaloneFolderName {
            return WorkspacePath.deviceScopePrefix + looseMigrated
        }
        // 若本地无该同名根工作区，而外部分区（Device:）存在同名工作区，迁为 Device: 前缀
        if workspace(named: wsName) == nil, !isFile(looseMigrated) {
            let deviceCandidate = WorkspacePath.deviceScopePrefix + looseMigrated
            if workspace(named: WorkspacePath.workspace(of: deviceCandidate)) != nil {
                return deviceCandidate
            }
        }
        return looseMigrated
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

    /// 递归检查目录本身或其子目录内是否包含 `.git`（用于拦截将含 Git 仓库的目录移入或拷入 iCloud 工作区）。
    nonisolated static func containsGitDirectory(at url: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return false }
        if fm.fileExists(atPath: url.appending(path: ".git").path) { return true }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]
        ) else { return false }
        for case let item as URL in enumerator {
            if item.lastPathComponent == ".git" { return true }
            let values = try? item.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                enumerator.skipDescendants()
            }
        }
        return false
    }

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

    func resetICloudSeededFlag() {
        defaults.removeObject(forKey: Self.iCloudSeededKey)
    }

    // MARK: - iCloud 容器状态、首次初始化、回收与实时同步状态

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

    private func fileAvailability(for logicalPath: String) -> ICloudItemAvailability {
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

    /// 合并磁盘扫描、实时元数据查询与活跃下载任务得出的完整可用性（普通本地文件直接 O(1) 返回 `.localCurrent`）。
    func availability(for logicalPath: String) -> ICloudItemAvailability {
        if isFolder(logicalPath) {
            let status = folderSyncStatusByPath[logicalPath] ?? .current
            let canDownload = foldersWithDownloadableItems.contains(logicalPath)
            return ICloudItemAvailability(
                syncStatus: status,
                isMissingLocalContent: false,
                canRequestDownload: canDownload,
                downloadProgress: nil
            )
        }
        return fileAvailability(for: logicalPath)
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

    /// 重命名输入框的默认展示名：托管根文件夹（含因与本机同名自动加序号的 iCloud 目录）返回磁盘真实文件夹名，
    /// 避免用户未改名直接确认时把云端文件夹真实改名成带序号的名称。
    func editableNameForRename(of logicalPath: String) -> String {
        if let ws = workspace(named: logicalPath), ws.isManagedRootFolder, let rootURL = ws.rootURL {
            return rootURL.lastPathComponent
        }
        return WorkspacePath.name(of: logicalPath)
    }

    /// 若文件在磁盘上仍是 `.文件名.icloud` 占位符，返回该占位符 URL；否则返回 nil。
    func placeholderURL(for logicalPath: String) -> URL? {
        placeholderURLByLogicalPath[logicalPath]
    }

    /// 磁盘上实际存在的 URL（未下载占位符文件优先返回 `.icloud` 占位符 URL，供直接删除等操作）。
    func diskURL(for logicalPath: String) -> URL? {
        placeholderURLByLogicalPath[logicalPath] ?? urlByLogicalPath[logicalPath]
    }

    /// 该文件当前是否仅存在于云端（含正在下载中或上次下载出错但仍缺本地内容的 dataless / `.icloud` 文件）。
    func isCloudOnlyFile(_ logicalPath: String) -> Bool {
        guard !isFolder(logicalPath) else { return false }
        if placeholderURLByLogicalPath[logicalPath] != nil { return true }
        return fileAvailability(for: logicalPath).isMissingLocalContent
    }

    /// 判断路径是否位于专属 iCloud 工作区。
    func isInICloudWorkspace(_ logicalPath: String) -> Bool {
        if WorkspacePath.isICloudContainerPath(logicalPath) { return true }
        let wsName = WorkspacePath.workspace(of: logicalPath)
        return workspace(named: wsName)?.isICloud == true
    }

    /// 启动阶段专属 iCloud 容器仍在异步解析时，判断某条历史路径是否属于专属 iCloud 容器（防止过早清理收藏/最近/标签页）。
    func isPossiblyPendingICloudPath(_ logicalPath: String) -> Bool {
        isICloudContainerLoading && WorkspacePath.isICloudContainerPath(logicalPath)
    }

    /// 供界面展示的路径位置作用域：
    /// - App 内部本机工作区（含其中的本地 Git）归属 `Workspace/`；
    /// - 专属 iCloud 工作区归属 `iCloud/`；
    /// - 工作区外的本机文件夹（含外部 Git）与外部文稿归属 `iPhone/`（iPad 上为 `iPad/`）。
    func displayScope(for logicalPath: String) -> WorkspaceDisplayScope {
        if WorkspacePath.isICloudContainerPath(logicalPath) { return .iCloud }
        if WorkspacePath.isDeviceScopePath(logicalPath) { return .device }
        let wsName = WorkspacePath.workspace(of: logicalPath)
        if let ws = workspace(named: wsName) { return ws.displayScope }
        if wsName == Self.standaloneWorkspaceName || wsName == Self.standaloneFolderName { return .device }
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
    func existingPathMatchingCaseInsensitively(_ logicalPath: String) -> String? {
        if isFile(logicalPath) || isFolder(logicalPath) {
            return logicalPath
        }
        let sortedFiles = files.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if let hit = sortedFiles.first(where: { FileNameCollisionRules.equalsCaseInsensitively($0, logicalPath) }) {
            return hit
        }
        let sortedFolders = folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return sortedFolders.first(where: { FileNameCollisionRules.equalsCaseInsensitively($0, logicalPath) })
    }

    /// 专属 iCloud 容器当前平铺根工作区的名称映射表（供跨设备同步个人收藏；根散文件由 `ICloudFavoriteCodec` 直接按 `iCloud:<文件名>` 编解码）。
    func iCloudRootMappings() -> [ICloudRootMapping] {
        workspaces.compactMap { ws in
            guard ws.origin == .iCloudDocumentsFolder, let url = ws.rootURL else { return nil }
            return ICloudRootMapping(workspaceName: ws.name, relativeRoot: url.lastPathComponent)
        }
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
            reloadWorkspaceList()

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
                syncAppDocumentsAndCombineWorkspaces()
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
            syncAppDocumentsAndCombineWorkspaces()
        }

        await rescanAllWorkspacesAsync()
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
        reloadWorkspaceList()
        await rescanAllWorkspacesAsync()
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

    private func removeStandaloneSingleFile(at logicalPath: String) {
        standaloneBookmarks.removeValue(forKey: logicalPath)
        standaloneFileURLs.removeValue(forKey: logicalPath)
        unavailableStandaloneFiles.remove(logicalPath)
        persistStandaloneBookmarks()
    }

    // MARK: - 目录树扫描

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
            syncAppDocumentsAndCombineWorkspaces(prefetchedICloudTopItems: prefetchedICloudTopItems)
            let ws = workspaces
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

    private func applyScanSnapshot(_ snapshot: ScanSnapshot) {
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

    private nonisolated static func buildSnapshot(
        workspaces: [WorkspaceRecord],
        standaloneFiles: [String: URL],
        documentsDirectoryURL: URL,
        iCloudDocumentsDirectoryURL: URL?
    ) -> ScanSnapshot {
        var snap = ScanSnapshot()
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

    // MARK: - 查询辅助

    func url(for logicalPath: String) -> URL? {
        urlByLogicalPath[logicalPath]
    }

    /// 「外部文稿」里有原地打开的引用时，目录 URL 不代表全部内容，不提供整组共享和拷贝。
    func transferURL(for path: String) -> URL? {
        if let root = workspace(named: path),
           root.isExternalSingleFiles,
           children(of: path).contains(where: isStandaloneFile(at:))
        {
            return nil
        }
        return url(for: path)
    }

    func workspace(named name: String) -> WorkspaceRecord? {
        workspaces.first { $0.name == name }
    }

    func workspaceRootURL(forDocumentPath path: String) -> URL? {
        // 原地打开的外部文稿不在「外部文稿」文件夹里，预览按文稿自己所在的目录找图片
        if isStandaloneFile(at: path) { return nil }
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

    /// 在「外部文稿」里（它本身或它下面的项目）：这里只放外来的文稿，不在此新建、导入或粘贴。
    func isInExternalDocuments(_ path: String) -> Bool {
        workspace(named: WorkspacePath.workspace(of: path))?.isExternalSingleFiles == true
    }

    static func isMarkdownFile(_ path: String) -> Bool {
        let ext = (WorkspacePath.name(of: path) as NSString).pathExtension.lowercased()
        return markdownExtensions.contains(ext)
    }

    func isMarkdownFile(_ path: String) -> Bool {
        Self.isMarkdownFile(path)
    }

    func isEditableTextFile(_ path: String) -> Bool {
        let ext = (WorkspacePath.name(of: path) as NSString).pathExtension.lowercased()
        return ext.isEmpty || Self.markdownExtensions.contains(ext) || Self.plainTextExtensions.contains(ext)
    }

    func children(of folder: String) -> [String] {
        childPaths[folder] ?? []
    }

    var allFilesSorted: [String] {
        files.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var allFoldersSorted: [String] {
        folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func modificationDate(for path: String) -> Date? {
        guard let url = urlByLogicalPath[path] else { return nil }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    func readTextFromDisk(at path: String) -> String? {
        // 仅在云端尚未下载的文件不阻塞读取，也不尝试读取 `.icloud` 占位符内容
        guard !isCloudOnlyFile(path) else { return nil }
        // 只取已经落盘的版本。同步读取时让协调器再要求 UIDocument 回主线程保存会互相等待。
        guard let url = urlByLogicalPath[path], let data = Self.readData(from: url, options: .withoutChanges)
        else { return nil }
        return MarkdownDocument.decodeText(from: data).text
    }

    nonisolated static func readData(
        from url: URL, options: NSFileCoordinator.ReadingOptions = []
    ) -> Data? {
        let access = SecurityScopedFileAccess(url)
        defer { withExtendedLifetime(access) {} }
        var coordError: NSError?
        var data: Data?
        NSFileCoordinator().coordinate(readingItemAt: url, options: options, error: &coordError) { coordinated in
            data = try? Data(contentsOf: coordinated)
        }
        return data
    }

    // MARK: - 协调写盘与文件操作（全部走 NSFileCoordinator）

    /// 默认工作区「斟酌笔记」（`Documents/斟酌笔记`）当前在磁盘上存在。
    var hasDefaultWorkspace: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: builtInRootURL.path, isDirectory: &isDir) && isDir.boolValue
    }

    private var iCloudBuiltInRootURL: URL? {
        iCloudDocumentsDirectoryURL?.appending(path: Self.defaultWorkspaceName, directoryHint: .isDirectory)
    }

    /// 专属 iCloud 容器里的默认工作区「斟酌笔记」（`iCloud Documents/斟酌笔记`）当前在磁盘上存在。
    var hasICloudDefaultWorkspace: Bool {
        guard let root = iCloudBuiltInRootURL else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir) && isDir.boolValue
    }

    private func creationFolderURL(_ destination: CreateItemDestination) -> URL? {
        switch destination {
        case .appDocumentsRoot:
            return documentsDirectoryURL
        case .iCloudDocumentsRoot:
            return iCloudDocumentsDirectoryURL
        case .builtIn:
            return hasDefaultWorkspace ? builtInRootURL : nil
        case .iCloudBuiltIn:
            return hasICloudDefaultWorkspace ? iCloudBuiltInRootURL : nil
        case .folder(let folder):
            guard isFolder(folder), !isInExternalDocuments(folder), !workspaceNeedsReauth(forPath: folder)
            else { return nil }
            return urlByLogicalPath[folder]
        }
    }

    /// 目标文件夹里和 `name` 冲突（精确或仅大小写不同）的磁盘真实名字；无冲突返回 nil。
    func conflictingChildName(for name: String, inFolder destFolder: String) -> String? {
        guard let destURL = urlByLogicalPath[destFolder] else { return nil }
        return Self.conflictingEntryName(in: destURL, matching: name)
    }

    private static let reservedRootFolderNames: Set<String> = [
        "Inbox",
        standaloneFolderName,
    ]

    private func validateRootFolderName(_ name: String, isICloudContainer: Bool = false, excludingWorkspaceID: UUID? = nil) throws {
        guard FileTreeCreateRules.isValidAppRootFolderName(
            name,
            reservedNames: Self.reservedRootFolderNames
        ) else { throw CocoaError(.fileWriteInvalidFileName) }
        if isICloudContainer {
            let iCloudNames = workspaces
                .filter { $0.id != excludingWorkspaceID && $0.isICloudDocumentsFolder }
                .map(\.displayName)
            if FileNameCollisionRules.containsCaseInsensitively(name, in: iCloudNames) {
                throw CocoaError(.fileWriteFileExists)
            }
        } else {
            // 本地工作区独立命名空间（外部工作区已用 Device: 隔离），仅检查本地根工作区与本地根散文件重名
            let localNames = workspaces
                .filter { $0.id != excludingWorkspaceID && $0.section == .workspace }
                .map(\.name)
                + rootLooseFiles(in: .workspace)
            if FileNameCollisionRules.containsCaseInsensitively(name, in: localNames) {
                throw CocoaError(.fileWriteFileExists)
            }
        }
    }

    func suggestedNewDocumentName(at destination: CreateItemDestination) -> String {
        guard let url = creationFolderURL(destination) else { return "未命名.md" }
        return Self.uniqueFileName(in: url, base: "未命名", ext: ".md")
    }

    func suggestedNewFolderName(at destination: CreateItemDestination) -> String {
        guard let url = creationFolderURL(destination) else { return "未命名文件夹" }
        let isLocalRoot = Self.sameFile(url, documentsDirectoryURL)
        let isICloudRoot = iCloudDocumentsDirectoryURL.map { Self.sameFile(url, $0) } == true
        let taken: Set<String>
        if isLocalRoot {
            taken = Self.reservedRootFolderNames.union(workspaces.filter { $0.section == .workspace }.map(\.name))
        } else if isICloudRoot {
            taken = Self.reservedRootFolderNames.union(workspaces.filter(\.isICloudDocumentsFolder).map(\.displayName))
        } else {
            taken = []
        }
        return Self.uniqueFileName(in: url, base: "未命名文件夹", ext: "", excluding: taken)
    }

    private func newItemName(_ raw: String?, fallback: @autoclosure () -> String) throws -> String {
        let name = FileNameCollisionRules.normalizedNFC(raw ?? "")
        if name.isEmpty { return fallback() }
        guard FileTreeCreateRules.isValidItemName(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        return name
    }

    @concurrent
    private static func coordinatedCreateDirectory(at url: URL) async throws {
        let parentURL = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        guard conflictingEntryName(in: parentURL, matching: name) == nil,
              !FileManager.default.fileExists(atPath: url.path)
        else { throw CocoaError(.fileWriteFileExists) }
        var coordError: NSError?
        var createError: Error?
        // 协调父目录而非目标自身，跨进程同时创建仅大小写不同的条目也能严格互斥
        NSFileCoordinator().coordinate(writingItemAt: parentURL, options: .forMerging, error: &coordError) { coordinatedParent in
            if uncoordinatedConflictingEntryName(in: coordinatedParent, matching: name) != nil {
                createError = CocoaError(.fileWriteFileExists)
                return
            }
            do {
                try FileManager.default.createDirectory(
                    at: coordinatedParent.appending(path: name, directoryHint: .isDirectory),
                    withIntermediateDirectories: false
                )
            } catch {
                createError = error
            }
        }
        if let err = createError ?? coordError { throw err }
    }

    func createDocument(at destination: CreateItemDestination, named customName: String? = nil) async throws -> String {
        guard let folderURL = creationFolderURL(destination) else { throw CocoaError(.fileNoSuchFile) }
        let name = try newItemName(customName, fallback: suggestedNewDocumentName(at: destination))
        let targetName = DocumentFileNaming.normalizedNewFileName(name)
        if destination == .appDocumentsRoot || destination == .iCloudDocumentsRoot {
            guard FileTreeCreateRules.isValidAppRootFolderName(targetName, reservedNames: Self.reservedRootFolderNames) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
        }
        let targetURL = folderURL.appending(path: targetName)
        let title = (targetName as NSString).deletingPathExtension
        try await Self.coordinatedCreateFile(TextNormalizer.encode("# \(title)\n\n"), to: targetURL)
        await rescanAllWorkspacesAsync()
        let path: String
        switch destination {
        case .appDocumentsRoot:
            path = targetName
        case .iCloudDocumentsRoot:
            path = WorkspacePath.iCloudLogicalRoot(forFolderName: targetName)
        case .builtIn:
            path = "\(Self.defaultWorkspaceName)/\(targetName)"
        case .iCloudBuiltIn:
            path = "\(Self.iCloudDefaultWorkspacePath)/\(targetName)"
        case .folder(let folder):
            path = "\(folder)/\(targetName)"
        }
        guard url(for: path).map({ Self.sameFile($0, targetURL) }) == true else { throw CocoaError(.fileNoSuchFile) }
        return path
    }

    func createDocument(in folder: String, named customName: String? = nil) async throws -> String {
        try await createDocument(at: .folder(folder), named: customName)
    }

    func createDocumentAtFullLogicalPath(_ fullPath: String) async throws -> String {
        let normalizedFull = WorkspacePath.migratingLegacyLooseRootPath(fullPath)
        guard !normalizedFull.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }

        // 支持直接建在本地或 iCloud 根目录的单段平铺散文件（如 `草稿.md`、`iCloud:草稿.md`）
        if !normalizedFull.contains("/") {
            let isICloud = WorkspacePath.isICloudContainerPath(normalizedFull)
            let rawFileName = WorkspacePath.stripScopePrefix(normalizedFull)
            let fileName = FileNameCollisionRules.normalizedNFC(rawFileName)
            guard FileTreeCreateRules.isValidAppRootFolderName(fileName, reservedNames: Self.reservedRootFolderNames) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            guard let rootDir = isICloud ? iCloudDocumentsDirectoryURL : documentsDirectoryURL else {
                throw CocoaError(.fileNoSuchFile)
            }
            if let existing = Self.conflictingEntryName(in: rootDir, matching: fileName) {
                let existingURL = rootDir.appending(path: existing)
                let values = try? existingURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                guard values?.isDirectory != true || values?.isPackage == true else {
                    throw CocoaError(.fileWriteFileExists)
                }
                await rescanAllWorkspacesAsync()
                return isICloud ? WorkspacePath.iCloudLogicalRoot(forFolderName: existing) : existing
            }
            let fileURL = rootDir.appending(path: fileName)
            let title = fileURL.deletingPathExtension().lastPathComponent
            try await Self.coordinatedCreateFile(TextNormalizer.encode("# \(title)\n\n"), to: fileURL)
            await rescanAllWorkspacesAsync()
            return isICloud ? WorkspacePath.iCloudLogicalRoot(forFolderName: fileName) : fileName
        }

        let wsName = WorkspacePath.workspace(of: normalizedFull)
        guard let wsRoot = urlByLogicalPath[wsName] else {
            throw CocoaError(.fileNoSuchFile)
        }
        let rel = WorkspacePath.relative(normalizedFull)
        let parts = rel.components(separatedBy: "/").map(FileNameCollisionRules.normalizedNFC)
        guard !parts.isEmpty,
              parts.allSatisfy(FileTreeCreateRules.isValidItemName),
              !isInExternalDocuments(wsName)
        else { throw CocoaError(.fileWriteInvalidFileName) }

        var currentDir = wsRoot
        var resolvedParts = [wsName]
        for segment in parts.dropLast() {
            if let existing = Self.conflictingEntryName(in: currentDir, matching: segment) {
                let existingURL = currentDir.appending(path: existing)
                let values = try? existingURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                guard values?.isDirectory == true, values?.isPackage != true else {
                    throw CocoaError(.fileWriteFileExists)
                }
                currentDir = existingURL
                resolvedParts.append(existing)
            } else {
                let nextDir = currentDir.appending(path: segment, directoryHint: .isDirectory)
                try await Self.coordinatedCreateDirectory(at: nextDir)
                currentDir = nextDir
                resolvedParts.append(segment)
            }
        }

        let fileName = parts.last!
        if let existing = Self.conflictingEntryName(in: currentDir, matching: fileName) {
            let existingURL = currentDir.appending(path: existing)
            let values = try? existingURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            guard values?.isDirectory != true || values?.isPackage == true else {
                throw CocoaError(.fileWriteFileExists)
            }
            await rescanAllWorkspacesAsync()
            return (resolvedParts + [existing]).joined(separator: "/")
        }

        let fileURL = currentDir.appending(path: fileName)
        let title = fileURL.deletingPathExtension().lastPathComponent
        try await Self.coordinatedCreateFile(TextNormalizer.encode("# \(title)\n\n"), to: fileURL)
        await rescanAllWorkspacesAsync()
        return (resolvedParts + [fileName]).joined(separator: "/")
    }

    func createFolder(at destination: CreateItemDestination, named customName: String? = nil) async throws -> String {
        guard let folderURL = creationFolderURL(destination) else { throw CocoaError(.fileNoSuchFile) }
        let targetName = try newItemName(customName, fallback: suggestedNewFolderName(at: destination))
        let atLocalRoot = Self.sameFile(folderURL, documentsDirectoryURL)
        let atICloudRoot = iCloudDocumentsDirectoryURL.map { Self.sameFile(folderURL, $0) } == true
        if atLocalRoot {
            try validateRootFolderName(targetName, isICloudContainer: false)
        } else if atICloudRoot {
            try validateRootFolderName(targetName, isICloudContainer: true)
        }
        let targetURL = folderURL.appending(path: targetName, directoryHint: .isDirectory)
        try await Self.coordinatedCreateDirectory(at: targetURL)
        await rescanAllWorkspacesAsync()
        let path: String
        if atLocalRoot || atICloudRoot {
            guard let matched = workspaces.first(where: { $0.rootURL.map { Self.sameFile($0, targetURL) } == true })
            else { throw CocoaError(.fileNoSuchFile) }
            path = matched.name
        } else {
            switch destination {
            case .folder(let folder): path = "\(folder)/\(targetName)"
            case .builtIn: path = "\(Self.defaultWorkspaceName)/\(targetName)"
            case .iCloudBuiltIn: path = "\(Self.iCloudDefaultWorkspacePath)/\(targetName)"
            case .appDocumentsRoot, .iCloudDocumentsRoot: throw CocoaError(.fileNoSuchFile)
            }
        }
        guard isFolder(path), url(for: path).map({ Self.sameFile($0, targetURL) }) == true
        else { throw CocoaError(.fileNoSuchFile) }
        return path
    }

    func createFolder(in folder: String, named customName: String? = nil) async throws -> String {
        try await createFolder(at: .folder(folder), named: customName)
    }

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
                if !collectCloudOnlyFiles(inExternalDirectory: sourceURL).isEmpty {
                    return true
                }
            } else if ICloudSyncService.diskAvailability(forLogicalURL: sourceURL).isMissingLocalContent {
                return true
            }
        }
        return false
    }

    nonisolated private static func collectCloudOnlyFiles(inExternalDirectory directory: URL) -> [(logicalURL: URL, placeholderURL: URL?)] {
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
        if contents == nil {
            var coordError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: directory, options: [], error: &coordError) { coordinated in
                contents = try? fm.contentsOfDirectory(at: coordinated, includingPropertiesForKeys: keys, options: [])
            }
        }
        guard let contents else { return [] }

        var pending: [(logicalURL: URL, placeholderURL: URL?)] = []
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
                pending.append(contentsOf: collectCloudOnlyFiles(inExternalDirectory: item))
            } else if ICloudSyncService.availability(forDiskURL: item, isPlaceholder: false, useCachedValues: true).isMissingLocalContent {
                pending.append((item, nil))
            }
        }
        for entry in placeholders where !realNames.contains(entry.name) {
            pending.append((entry.logicalURL, entry.placeholderURL))
        }
        return pending
    }

    /// 导入：把选中的文件或文件夹拷进目标位置（原件不动），同名时自动改名，NFC 规范化并去除前导点避免导入后消失。
    /// 若来源是尚未下载的 iCloud 文件或包含未下载云端文件的文件夹，先按需下载到位再拷贝。返回拷过来之后的逻辑路径。
    func importItems(from sourceURLs: [URL], into destination: CreateItemDestination) async throws -> [String] {
        guard let destURL = creationFolderURL(destination) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let isDestinationICloud: Bool = {
            switch destination {
            case .iCloudDocumentsRoot, .iCloudBuiltIn: return true
            case .folder(let f): return isInICloudWorkspace(f)
            default: return false
            }
        }()
        var imported: [String] = []
        var failure: Error?
        for sourceURL in sourceURLs {
            let access = SecurityScopedFileAccess(sourceURL)
            defer { withExtendedLifetime(access) {} }
            let isPlaceholder = ICloudPlaceholder.realFileName(fromPlaceholderName: sourceURL.lastPathComponent) != nil
            let logicalSource = ICloudPlaceholder.logicalURL(fromDiskURL: sourceURL)
            let values = isPlaceholder ? nil : (try? sourceURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]))
            let isDir = !isPlaceholder && values?.isDirectory == true && values?.isPackage != true
            // 不能把文件夹导入它自己或它的子文件夹
            if isDir && Self.isSameOrDescendant(destURL, of: sourceURL) {
                failure = CocoaError(.fileWriteInvalidFileName)
                break
            }
            if isDir && isDestinationICloud && Self.containsGitDirectory(at: sourceURL) {
                failure = GitMoveIntoICloudNotAllowedError.containsGitRepository(logicalSource.lastPathComponent)
                break
            }
            let ext = isDir || logicalSource.pathExtension.isEmpty ? "" : ".\(FileNameCollisionRules.normalizedNFC(logicalSource.pathExtension))"
            var stem = FileNameCollisionRules.normalizedNFC(
                isDir ? logicalSource.lastPathComponent : logicalSource.deletingPathExtension().lastPathComponent
            )
            while stem.hasPrefix(".") { stem.removeFirst() }
            stem = FileNameCollisionRules.normalizedNFC(stem)
            let base = stem.isEmpty ? (isDir ? "导入的文件夹" : "导入的文件") : stem
            let excluding: Set<String>
            switch destination {
            case .appDocumentsRoot, .iCloudDocumentsRoot:
                excluding = Self.reservedRootFolderNames
            default:
                excluding = []
            }
            let targetName = Self.uniqueFileName(in: destURL, base: base, ext: ext, excluding: excluding)
            do {
                let copySource: URL
                if isDir {
                    let cloudChildren = await Task.detached(priority: .userInitiated) {
                        Self.collectCloudOnlyFiles(inExternalDirectory: sourceURL)
                    }.value
                    for child in cloudChildren {
                        _ = try await downloadUbiquitousItem(child.logicalURL, child.placeholderURL, false)
                    }
                    copySource = sourceURL
                } else if isPlaceholder || ICloudSyncService.diskAvailability(forLogicalURL: logicalSource).isMissingLocalContent {
                    copySource = try await downloadUbiquitousItem(logicalSource, isPlaceholder ? sourceURL : nil, false)
                } else {
                    copySource = sourceURL
                }
                try await Self.coordinatedCopyItem(from: copySource, to: destURL.appending(path: targetName))
                switch destination {
                case .appDocumentsRoot:
                    imported.append(targetName)
                case .iCloudDocumentsRoot:
                    imported.append(WorkspacePath.iCloudLogicalRoot(forFolderName: targetName))
                case .builtIn:
                    imported.append("\(Self.defaultWorkspaceName)/\(targetName)")
                case .iCloudBuiltIn:
                    imported.append("\(Self.iCloudDefaultWorkspacePath)/\(targetName)")
                case .folder(let destFolder):
                    imported.append("\(destFolder)/\(targetName)")
                }
            } catch {
                failure = error
                break
            }
        }
        if !imported.isEmpty {
            await rescanAllWorkspacesAsync()
        }
        if let failure { throw failure }
        return imported
    }

    func importItems(from sourceURLs: [URL], intoFolder destFolder: String) async throws -> [String] {
        try await importItems(from: sourceURLs, into: .folder(destFolder))
    }

    func rename(path: String, to newNameRaw: String) async throws -> String {
        let newName = FileNameCollisionRules.normalizedNFC(newNameRaw)
        guard FileTreeCreateRules.isValidItemName(newName) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        if let ws = workspace(named: path), ws.isManagedRootFolder, let srcURL = ws.rootURL {
            if srcURL.lastPathComponent == newName { return path }
            try validateRootFolderName(newName, isICloudContainer: ws.isICloudDocumentsFolder, excludingWorkspaceID: ws.id)
            let parentDir = srcURL.deletingLastPathComponent()
            guard Self.conflictingEntryName(in: parentDir, matching: newName, excludingExact: srcURL.lastPathComponent) == nil else {
                throw CocoaError(.fileWriteFileExists)
            }
            let dstURL = parentDir.appending(path: newName)
            do {
                try await Self.coordinatedRenameItem(from: srcURL, to: dstURL)
            } catch {
                await rescanAllWorkspacesAsync()
                throw error
            }
            if ws.isAppDocumentsFolder {
                if let existingID = appDocumentsIDByName.removeValue(forKey: srcURL.lastPathComponent) {
                    appDocumentsIDByName[newName] = existingID
                }
                if let setting = assetFolderSettings.removeValue(forKey: "folder:" + srcURL.lastPathComponent) {
                    // 若改名为内置默认名「斟酌笔记」，同步迁到 builtIn 的设置键，防止自定义附件目录丢失
                    let nextKey = (newName == Self.defaultWorkspaceName)
                        ? ("id:" + Self.builtInWorkspaceID.uuidString)
                        : ("folder:" + newName)
                    assetFolderSettings[nextKey] = setting
                    persistAssetFolderSettings()
                }
            } else if ws.isICloudDocumentsFolder {
                if let existingID = iCloudDocumentsIDByName.removeValue(forKey: srcURL.lastPathComponent) {
                    iCloudDocumentsIDByName[newName] = existingID
                }
                if let setting = assetFolderSettings.removeValue(forKey: "icloud-folder:" + srcURL.lastPathComponent) {
                    assetFolderSettings["icloud-folder:" + newName] = setting
                    persistAssetFolderSettings()
                }
            }
            await rescanAllWorkspacesAsync()
            return workspaces.first(where: { $0.rootURL.map { Self.sameFile($0, dstURL) } == true })?.name ?? newName
        }
        guard !isRootWorkspace(path), !isStandaloneFile(at: path) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        if WorkspacePath.parent(of: path).isEmpty {
            guard FileTreeCreateRules.isValidAppRootFolderName(newName, reservedNames: Self.reservedRootFolderNames) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
        }
        let srcURL: URL
        if isCloudOnlyFile(path) {
            srcURL = try await ensureDownloaded(path: path)
        } else {
            guard let url = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
            srcURL = url
        }

        if srcURL.lastPathComponent == newName { return path }
        let parentDir = srcURL.deletingLastPathComponent()
        guard Self.conflictingEntryName(in: parentDir, matching: newName, excludingExact: srcURL.lastPathComponent) == nil else {
            throw CocoaError(.fileWriteFileExists)
        }
        let dstURL = parentDir.appending(path: newName)
        do {
            try await Self.coordinatedRenameItem(from: srcURL, to: dstURL)
        } catch {
            await rescanAllWorkspacesAsync()
            throw error
        }

        let newPath: String
        let parent = WorkspacePath.parent(of: path)
        if parent.isEmpty {
            newPath = WorkspacePath.isICloudContainerPath(path)
                ? WorkspacePath.iCloudLogicalRoot(forFolderName: newName)
                : newName
        } else {
            newPath = "\(parent)/\(newName)"
        }

        await rescanAllWorkspacesAsync()
        return newPath
    }

    func duplicate(path: String) async throws -> String {
        guard !isRootWorkspace(path), !isStandaloneFile(at: path) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try await ensureSubtreeDownloaded(under: path)
        guard let srcURL = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
        let parentURL = srcURL.deletingLastPathComponent()
        let isDir = isFolder(path)
        let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
        let base = isDir ? "\(srcURL.lastPathComponent)副本" : "\(srcURL.deletingPathExtension().lastPathComponent)副本"
        let dstName = Self.uniqueFileName(in: parentURL, base: base, ext: ext)
        let dstURL = parentURL.appending(path: dstName)
        try await Self.coordinatedCopyItem(from: srcURL, to: dstURL)
        await rescanAllWorkspacesAsync()
        let parent = WorkspacePath.parent(of: path)
        if parent.isEmpty {
            return WorkspacePath.isICloudContainerPath(path)
                ? WorkspacePath.iCloudLogicalRoot(forFolderName: dstName)
                : dstName
        }
        return "\(parent)/\(dstName)"
    }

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

    func move(paths: [String], toFolder destFolder: String, conflictPolicy: MoveConflictPolicy = .ask) async throws -> MoveResult {
        guard let destURL = urlByLogicalPath[destFolder], !isInExternalDocuments(destFolder) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try validateNoIntraBatchCollisions(in: paths, conflictPolicy: conflictPolicy)
        let targetIsICloud = isInICloudWorkspace(destFolder)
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

        for path in paths {
            guard !isRootWorkspace(path),
                  destFolder != path,
                  !destFolder.hasPrefix(path + "/"),
                  urlByLogicalPath[path] != nil
            else { continue }
            let srcURL: URL
            do {
                try await ensureSubtreeDownloaded(under: path)
                guard let resolved = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
                if targetIsICloud, isFolder(path), Self.containsGitDirectory(at: resolved) {
                    throw GitMoveIntoICloudNotAllowedError.containsGitRepository(resolved.lastPathComponent)
                }
                srcURL = resolved
            } catch {
                throw await stopBatch(
                    after: error, mapping: mapping, replacedPaths: replacedPaths, target: "\(destFolder)/\(WorkspacePath.name(of: path))"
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
                if let existingURL, let existingName {
                    switch conflictPolicy {
                    case .ask:
                        conflicts.append(MoveConflict(
                            sourcePath: path,
                            destinationFolder: destFolder,
                            existingPath: conflictTargetPath
                        ))
                        continue
                    case .skip:
                        continue
                    case .replace:
                        try await replaceItem(
                            existing: existingURL,
                            existingDisplayName: existingName,
                            destination: targetURL,
                            from: srcURL,
                            transfer: Self.coordinatedMoveItem
                        )
                        replacedPaths.append(conflictTargetPath)
                        mapping[path] = "\(destFolder)/\(name)"
                    case .keepBoth:
                        let isDir = isFolder(path)
                        let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
                        let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
                        let uniqueName = Self.uniqueFileName(in: destURL, base: stem, ext: ext)
                        let uniqueTarget = destURL.appending(path: uniqueName)
                        try await Self.coordinatedMoveItem(from: srcURL, to: uniqueTarget)
                        mapping[path] = "\(destFolder)/\(uniqueName)"
                    }
                } else {
                    try await Self.coordinatedMoveItem(from: srcURL, to: targetURL)
                    mapping[path] = "\(destFolder)/\(name)"
                }
            } catch {
                throw await stopBatch(
                    after: error, mapping: mapping, replacedPaths: replacedPaths, target: conflictTargetPath
                )
            }
        }
        if !mapping.isEmpty {
            await rescanAllWorkspacesAsync()
        }
        return MoveResult(mapping: mapping, conflicts: conflicts, replacedPaths: replacedPaths)
    }

    /// 一批移动或拷贝中途出错：重新扫描，把做完的部分随错误交回。没交回的同名冲突不再询问，整批到此为止。
    /// 原件已移到「最近删除」、新的却没放进去时，原件也算被替换掉了，它的标签页要关。
    private func stopBatch(
        after error: Error, mapping: [String: String], replacedPaths: [String], target: String
    ) async -> PartialFileOperationError<MoveResult> {
        var replaced = replacedPaths
        if let replacement = error as? ReplacementError, case .transferFailed = replacement {
            replaced.append(target)
        }
        await rescanAllWorkspacesAsync()
        return PartialFileOperationError(
            completed: MoveResult(mapping: mapping, conflicts: [], replacedPaths: replaced),
            underlying: error
        )
    }

    /// 「在此处粘贴」拷贝过来的项目：同名时和移动一样先问（替换、保留两者、跳过），不再一律自动改名。
    /// 返回的 mapping 是原路径到新路径；粘贴回原文件夹时按「复制」处理，自动起一个不重名的名字。
    func copy(paths: [String], toFolder destFolder: String, conflictPolicy: MoveConflictPolicy) async throws -> MoveResult {
        guard let destURL = urlByLogicalPath[destFolder], !isInExternalDocuments(destFolder) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try validateNoIntraBatchCollisions(in: paths, conflictPolicy: conflictPolicy)
        let targetIsICloud = isInICloudWorkspace(destFolder)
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
        for path in paths {
            guard destFolder != path,
                  !destFolder.hasPrefix(path + "/"),
                  urlByLogicalPath[path] != nil
            else { continue }
            let srcURL: URL
            do {
                try await ensureSubtreeDownloaded(under: path)
                guard let resolved = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
                if targetIsICloud, isFolder(path), Self.containsGitDirectory(at: resolved) {
                    throw GitMoveIntoICloudNotAllowedError.containsGitRepository(resolved.lastPathComponent)
                }
                srcURL = resolved
            } catch {
                throw await stopBatch(
                    after: error, mapping: mapping, replacedPaths: replacedPaths, target: "\(destFolder)/\(WorkspacePath.name(of: path))"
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
                if let existingURL, let existingName {
                    let sameItem = Self.sameFile(srcURL, existingURL)
                    switch sameItem ? .keepBoth : conflictPolicy {
                    case .ask:
                        conflicts.append(MoveConflict(
                            sourcePath: path,
                            destinationFolder: destFolder,
                            existingPath: conflictTargetPath
                        ))
                        continue
                    case .skip:
                        continue
                    case .replace:
                        try await replaceItem(
                            existing: existingURL,
                            existingDisplayName: existingName,
                            destination: targetURL,
                            from: srcURL,
                            transfer: Self.copySavedItem
                        )
                        replacedPaths.append(conflictTargetPath)
                        mapping[path] = "\(destFolder)/\(name)"
                        continue
                    case .keepBoth:
                        targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext)
                        targetURL = destURL.appending(path: targetName)
                    }
                }
                try await Self.copySavedItem(from: srcURL, to: targetURL)
                mapping[path] = "\(destFolder)/\(targetName)"
            } catch {
                throw await stopBatch(
                    after: error, mapping: mapping, replacedPaths: replacedPaths, target: conflictTargetPath
                )
            }
        }
        if !mapping.isEmpty {
            await rescanAllWorkspacesAsync()
        }
        return MoveResult(mapping: mapping, conflicts: conflicts, replacedPaths: replacedPaths)
    }

    func copy(paths: [String], toFolder destFolder: String) async throws -> [String] {
        guard let destURL = urlByLogicalPath[destFolder], !isInExternalDocuments(destFolder) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let targetIsICloud = isInICloudWorkspace(destFolder)
        var created: [String] = []
        for path in paths {
            guard destFolder != path,
                  !destFolder.hasPrefix(path + "/"),
                  urlByLogicalPath[path] != nil
            else { continue }
            try await ensureSubtreeDownloaded(under: path)
            guard let srcURL = urlByLogicalPath[path] else { continue }
            let isDir = isFolder(path)
            if targetIsICloud, isDir, Self.containsGitDirectory(at: srcURL) {
                throw GitMoveIntoICloudNotAllowedError.containsGitRepository(srcURL.lastPathComponent)
            }
            let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
            let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
            let targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext)
            let targetURL = destURL.appending(path: targetName)
            try await Self.copySavedItem(from: srcURL, to: targetURL)
            created.append("\(destFolder)/\(targetName)")
        }
        await rescanAllWorkspacesAsync()
        return created
    }

    /// 同名替换只允许移到「最近删除」。原件还在时绝不能继续移动或拷贝。
    private func replaceItem(
        existing: URL,
        existingDisplayName: String,
        destination: URL,
        from source: URL,
        transfer: (URL, URL) async throws -> Void
    ) async throws {
        // 例如把 A/A 或 A/a 移到 A 的上一级，不能连来源一起移走。
        guard !Self.isSameOrDescendant(source, of: existing),
              !Self.isSameOrDescendant(source, of: destination)
        else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        do {
            try await moveToTrash(existing)
        } catch {
            throw ReplacementError.cannotTrash(existingDisplayName)
        }
        do {
            try await transfer(source, destination)
        } catch {
            // 调用方（stopBatch）会重新扫描，并把原件当作已被替换交回界面。
            throw ReplacementError.transferFailed(existingDisplayName, error)
        }
    }

    private func moveToTrash(_ url: URL) async throws {
        // iOS 的 trashItem 会在另一条队列上协调移动。外层再占用 .forDeleting 会互相等待。
        try await Task.detached(priority: .userInitiated) { [trashItem] in
            try trashItem(url)
        }.value
    }

    /// 将文稿或子文件夹移动到专属 iCloud 容器根目录（平铺模式：文稿直接生成 `iCloud:<文件名>`，禁止移入含 `.git` 的文件夹）。
    func moveToICloudDocumentsRoot(paths: [String]) async throws -> MoveResult {
        guard let destURL = iCloudDocumentsDirectoryURL else {
            throw CocoaError(.fileNoSuchFile)
        }
        for path in paths where isFolder(path) {
            if let url = urlByLogicalPath[path], Self.containsGitDirectory(at: url) {
                throw GitMoveIntoICloudNotAllowedError.containsGitRepository(url.lastPathComponent)
            }
        }
        var movedURLs: [(oldPath: String, targetURL: URL, isDir: Bool)] = []
        var failure: Error?
        let excludedDirNames = Self.reservedRootFolderNames

        for path in paths {
            guard !isRootWorkspace(path), urlByLogicalPath[path] != nil else { continue }
            let isDir = isFolder(path)
            do {
                try await ensureSubtreeDownloaded(under: path)
                guard let srcURL = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
                if isDir, Self.containsGitDirectory(at: srcURL) {
                    throw GitMoveIntoICloudNotAllowedError.containsGitRepository(srcURL.lastPathComponent)
                }
                let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
                let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
                let targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext, excluding: excludedDirNames)
                let targetURL = destURL.appending(path: targetName)
                try await Self.coordinatedMoveItem(from: srcURL, to: targetURL)
                movedURLs.append((path, targetURL, isDir))
            } catch {
                failure = error
                break
            }
        }

        var mapping: [String: String] = [:]
        if !movedURLs.isEmpty {
            await rescanAllWorkspacesAsync()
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
        let result = MoveResult(mapping: mapping, conflicts: [], replacedPaths: [])
        if let failure {
            if !mapping.isEmpty {
                throw PartialFileOperationError(completed: result, underlying: failure)
            }
            throw failure
        }
        return result
    }

    /// 将文稿或子文件夹移动到本地工作区根目录（`Documents/`）。
    func moveToLocalDocumentsRoot(paths: [String]) async throws -> MoveResult {
        let destURL = documentsDirectoryURL
        var movedURLs: [(oldPath: String, targetURL: URL, isDir: Bool)] = []
        var failure: Error?
        let excludedDirNames = Self.reservedRootFolderNames

        for path in paths {
            guard !isRootWorkspace(path), urlByLogicalPath[path] != nil else { continue }
            let isDir = isFolder(path)
            do {
                try await ensureSubtreeDownloaded(under: path)
                guard let srcURL = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
                let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
                let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
                let targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext, excluding: excludedDirNames)
                let targetURL = destURL.appending(path: targetName)
                try await Self.coordinatedMoveItem(from: srcURL, to: targetURL)
                movedURLs.append((path, targetURL, isDir))
            } catch {
                failure = error
                break
            }
        }

        var mapping: [String: String] = [:]
        if !movedURLs.isEmpty {
            await rescanAllWorkspacesAsync()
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
        let result = MoveResult(mapping: mapping, conflicts: [], replacedPaths: [])
        if let failure {
            if !mapping.isEmpty {
                throw PartialFileOperationError(completed: result, underlying: failure)
            }
            throw failure
        }
        return result
    }

    func trashOrDelete(paths: [String], permanently: Bool = false) async throws -> DeleteResult {
        var result = DeleteResult(deletedPaths: [], needsPermanentConfirmation: [])
        for path in paths {
            let rootWorkspace = workspace(named: path)
            let isManagedRoot = rootWorkspace?.isManagedRootFolder == true
            guard !isRootWorkspace(path) || isManagedRoot, let url = diskURL(for: path) else { continue }
            if isStandaloneFile(at: path) {
                // 原地打开的外部文稿只移除引用，永远不删原件。
                removeStandaloneSingleFile(at: path)
            } else if permanently {
                do {
                    try await Self.deletePermanently(url)
                } catch {
                    // 前面已经删掉的照常交回界面关标签页
                    if !result.deletedPaths.isEmpty { await rescanAllWorkspacesAsync() }
                    throw PartialFileOperationError(completed: result, underlying: error)
                }
            } else {
                do {
                    try await moveToTrash(url)
                } catch {
                    result.needsPermanentConfirmation.append(path)
                    continue
                }
            }
            if rootWorkspace?.isAppDocumentsFolder == true {
                appDocumentsIDByName.removeValue(forKey: url.lastPathComponent)
                if assetFolderSettings.removeValue(forKey: "folder:" + url.lastPathComponent) != nil {
                    persistAssetFolderSettings()
                }
            } else if rootWorkspace?.isICloudDocumentsFolder == true {
                iCloudDocumentsIDByName.removeValue(forKey: url.lastPathComponent)
                if assetFolderSettings.removeValue(forKey: "icloud-folder:" + url.lastPathComponent) != nil {
                    persistAssetFolderSettings()
                }
            }
            result.deletedPaths.append(path)
        }
        if !result.deletedPaths.isEmpty {
            await rescanAllWorkspacesAsync()
        }
        return result
    }

    // MARK: - NSFileCoordinator 底层封装（异步操作在后台协作队列执行，避免主线程与 iCloud / FileProvider 死锁）

    /// 供已持有 NSFileCoordinator 锁的块内使用：只调用非协调 `contentsOfDirectory(atPath:)` 避免递归死锁。
    nonisolated static func uncoordinatedConflictingEntryName(
        in directory: URL,
        matching name: String,
        excludingExact excludedName: String? = nil
    ) -> String? {
        guard let rawEntries = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return nil
        }
        var logicalEntries: [String] = []
        logicalEntries.reserveCapacity(rawEntries.count)
        for entry in rawEntries {
            if let realName = ICloudPlaceholder.realFileName(fromPlaceholderName: entry) {
                logicalEntries.append(realName)
            } else {
                logicalEntries.append(entry)
            }
        }
        return FileNameCollisionRules.conflictingName(for: name, in: logicalEntries, excludingExact: excludedName)
    }

    @concurrent
    private static func coordinatedCreateFile(_ data: Data, to url: URL) async throws {
        let parentURL = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        guard conflictingEntryName(in: parentURL, matching: name) == nil,
              !FileManager.default.fileExists(atPath: url.path)
        else { throw CocoaError(.fileWriteFileExists) }
        var coordError: NSError?
        var writeError: Error?
        // 协调父目录而非目标文件自身，严格序列化跨进程不同大小写的并发创建
        NSFileCoordinator().coordinate(writingItemAt: parentURL, options: .forMerging, error: &coordError) { coordinatedParent in
            if uncoordinatedConflictingEntryName(in: coordinatedParent, matching: name) != nil {
                writeError = CocoaError(.fileWriteFileExists)
                return
            }
            do {
                try data.write(to: coordinatedParent.appending(path: name), options: .withoutOverwriting)
            } catch {
                writeError = error
            }
        }
        if let err = writeError ?? coordError { throw err }
    }

    /// 重命名：优先原地移动；若外接盘或第三方提供器拒绝仅改大小写的原地移动（Cocoa / POSIX / FileProvider 冲突错），经临时名两步改名并失败回滚。
    @concurrent
    private static func coordinatedRenameItem(from srcURL: URL, to dstURL: URL) async throws {
        let isCaseOnly = FileNameCollisionRules.isCaseOnlyChange(
            from: srcURL.lastPathComponent,
            to: dstURL.lastPathComponent
        )
        do {
            try coordinatedMoveItemSync(from: srcURL, to: dstURL, isCaseOnlyRename: isCaseOnly)
        } catch {
            let srcName = srcURL.lastPathComponent
            let dstName = dstURL.lastPathComponent
            let parent = srcURL.deletingLastPathComponent()
            guard isCaseOnly,
                  isCaseOnlyRenameCollisionError(error),
                  conflictingEntryName(in: parent, matching: dstName, excludingExact: srcName) == nil
            else {
                throw error
            }
            // 使用短临时名避免超长中文文件名触及 255 字节 NAME_MAX 限制
            let tempName = uniqueFileName(
                in: parent,
                base: "mdmde-tmp-\(UUID().uuidString.prefix(8))",
                ext: ""
            )
            let tempURL = parent.appending(path: tempName)
            try coordinatedMoveItemSync(from: srcURL, to: tempURL)
            do {
                try coordinatedMoveItemSync(from: tempURL, to: dstURL)
            } catch {
                try? coordinatedMoveItemSync(from: tempURL, to: srcURL)
                throw error
            }
        }
    }

    nonisolated private static func isCaseOnlyRenameCollisionError(_ error: Error) -> Bool {
        if let cocoa = error as? CocoaError, cocoa.code == .fileWriteFileExists {
            return true
        }
        if let posix = error as? POSIXError, posix.code == .EEXIST {
            return true
        }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(EEXIST) {
            return true
        }
        // NSFileProviderError.filenameCollision == -1001，避免把配额满/权限错误误当成大小写冲突
        if ns.domain == "NSFileProviderErrorDomain" && ns.code == -1001 {
            return true
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            return isCaseOnlyRenameCollisionError(underlying)
        }
        return false
    }

    @concurrent
    private static func coordinatedMoveItem(from srcURL: URL, to dstURL: URL) async throws {
        try coordinatedMoveItemSync(from: srcURL, to: dstURL)
    }

    nonisolated private static func coordinatedMoveItemSync(
        from srcURL: URL,
        to dstURL: URL,
        isCaseOnlyRename: Bool = false
    ) throws {
        let access = SecurityScopedFileAccess(srcURL)
        defer { withExtendedLifetime(access) {} }
        let fm = FileManager.default
        let dstParent = dstURL.deletingLastPathComponent()
        let srcIsUbiquitous = fm.isUbiquitousItem(at: srcURL)
        let dstIsUbiquitous = fm.isUbiquitousItem(at: dstParent)
        // 跨本地 ↔ iCloud 移动优先使用 Apple 推荐的 setUbiquitous（内部自带文件协调，不得包在外层协调块内）
        if !srcIsUbiquitous, dstIsUbiquitous {
            try fm.setUbiquitous(true, itemAt: srcURL, destinationURL: dstURL)
            return
        }
        if srcIsUbiquitous, !dstIsUbiquitous {
            try fm.setUbiquitous(false, itemAt: srcURL, destinationURL: dstURL)
            return
        }
        var coordError: NSError?
        var moveError: Error?
        let coordinator = NSFileCoordinator()
        // 纯大小写改名不传 .forReplacing，避免在不区分大小写卷/提供器上向 NSFilePresenter 发出替换/删除信号
        let dstOptions: NSFileCoordinator.WritingOptions = isCaseOnlyRename ? .forMoving : .forReplacing
        coordinator.coordinate(
            writingItemAt: srcURL,
            options: .forMoving,
            writingItemAt: dstURL,
            options: dstOptions,
            error: &coordError
        ) { coordSrc, coordDst in
            do {
                try fm.moveItem(at: coordSrc, to: coordDst)
                coordinator.item(at: coordSrc, didMoveTo: coordDst)
            } catch {
                moveError = error
            }
        }
        if let err = moveError ?? coordError { throw err }
    }

    /// 文件树拷贝前已等会话保存完毕，读取来源时不要再同步请求保存。外部导入仍用默认协调选项。
    @concurrent
    private static func copySavedItem(from source: URL, to destination: URL) async throws {
        try coordinatedCopyItemSync(from: source, to: destination, readingOptions: .withoutChanges)
    }

    @concurrent
    private static func coordinatedCopyItem(
        from srcURL: URL, to dstURL: URL, readingOptions: NSFileCoordinator.ReadingOptions = []
    ) async throws {
        try coordinatedCopyItemSync(from: srcURL, to: dstURL, readingOptions: readingOptions)
    }

    nonisolated private static func coordinatedCopyItemSync(
        from srcURL: URL, to dstURL: URL, readingOptions: NSFileCoordinator.ReadingOptions = []
    ) throws {
        let access = SecurityScopedFileAccess(srcURL)
        defer { withExtendedLifetime(access) {} }
        var coordError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(
            readingItemAt: srcURL,
            options: readingOptions,
            writingItemAt: dstURL,
            options: .forReplacing,
            error: &coordError
        ) { coordSrc, coordDst in
            do {
                try FileManager.default.copyItem(at: coordSrc, to: coordDst)
            } catch {
                copyError = error
            }
        }
        if let err = copyError ?? coordError { throw err }
    }

    /// 仅供用户在第二次确认中明确选择「永久删除」后调用。
    @concurrent
    private static func deletePermanently(_ url: URL) async throws {
        var coordError: NSError?
        var opError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordError) { coordinated in
            do {
                try FileManager.default.removeItem(at: coordinated)
            } catch {
                opError = error
            }
        }
        if let err = opError ?? coordError { throw err }
    }

    nonisolated static func uniqueFileName(
        in directory: URL, base: String, ext: String, separator: String = " ", excluding: Set<String> = []
    ) -> String {
        uniqueFileName(in: directory, rawEntries: directoryEntryNames(at: directory) ?? [], base: base, ext: ext, separator: separator, excluding: excluding)
    }

    /// 供已处于 NSFileCoordinator 写锁中的代码使用：不触发嵌套 NSFileCoordinator，避免死锁。
    nonisolated static func uniqueFileNameUnCoordinated(
        in directory: URL, base: String, ext: String, separator: String = " ", excluding: Set<String> = []
    ) -> String {
        let rawEntries = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return uniqueFileName(in: directory, rawEntries: rawEntries, base: base, ext: ext, separator: separator, excluding: excluding)
    }

    nonisolated private static func uniqueFileName(
        in directory: URL, rawEntries: [String], base: String, ext: String, separator: String, excluding: Set<String>
    ) -> String {
        var taken = Set(rawEntries).union(excluding)
        for entry in rawEntries {
            if let realName = ICloudPlaceholder.realFileName(fromPlaceholderName: entry) {
                taken.insert(realName)
            }
        }
        var n = 1
        while true {
            let name = n == 1 ? "\(base)\(ext)" : "\(base)\(separator)\(n)\(ext)"
            if !FileNameCollisionRules.containsCaseInsensitively(name, in: taken),
               !FileManager.default.fileExists(atPath: directory.appending(path: name).path)
            {
                return name
            }
            n += 1
        }
    }
}
