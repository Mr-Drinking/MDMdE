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

nonisolated enum WorkspaceKind: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case local
    case git
    case iCloud

    var id: Self { self }

    var displayTitle: String {
        switch self {
        case .local: return "本机"
        case .git: return "Git仓库"
        case .iCloud: return "iCloud"
        }
    }

    init?(fromStored raw: String) {
        switch raw {
        case "local", "本机": self = .local
        case "git", "Git仓库": self = .git
        case "iCloud": self = .iCloud
        default: return nil
        }
    }

    var symbol: String {
        switch self {
        case .local: return "iphone"
        case .git: return "arrow.triangle.branch"
        case .iCloud: return "icloud"
        }
    }
}

nonisolated enum WorkspaceOrigin: Equatable, Hashable, Sendable {
    case builtIn
    case appDocumentsFolder
    case appDocumentsLooseFiles
    case iCloudDocumentsFolder
    case iCloudDocumentsLooseFiles
    case externalBookmark
    case externalSingleFiles
}

nonisolated struct WorkspaceRecord: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    var name: String
    var kind: WorkspaceKind
    var rootURL: URL?
    let origin: WorkspaceOrigin
    var bookmarkNeedsReauth: Bool
    /// 该工作区位于 iCloud 且目录内存在 `.git`（iCloud 与 Git 互斥，需提示风险并禁用 Git 入口）。
    var hasGitInsideICloudWarning: Bool = false

    var isBuiltIn: Bool { origin == .builtIn }
    var isExternalBookmark: Bool { origin == .externalBookmark }
    var isAppDocumentsFolder: Bool { origin == .appDocumentsFolder }
    var isICloudDocumentsFolder: Bool { origin == .iCloudDocumentsFolder }
    var isICloudContainerWorkspace: Bool { origin == .iCloudDocumentsFolder || origin == .iCloudDocumentsLooseFiles }
    var isLooseFilesGroup: Bool { origin == .appDocumentsLooseFiles || origin == .iCloudDocumentsLooseFiles }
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
    var urlByLogicalPath: [String: URL] = [:]
    var placeholderURLByLogicalPath: [String: URL] = [:]
    var syncStatusByLogicalPath: [String: ICloudItemSyncStatus] = [:]
}

@Observable
final class WorkspaceStore {
    private let defaults: UserDefaults
    private(set) var workspaces: [WorkspaceRecord] = []
    private(set) var folders: Set<String> = []
    private(set) var files: Set<String> = []
    private(set) var childPaths: [String: [String]] = [:]
    private(set) var urlByLogicalPath: [String: URL] = [:]
    private(set) var placeholderURLByLogicalPath: [String: URL] = [:]
    private(set) var diskSyncStatusByLogicalPath: [String: ICloudItemSyncStatus] = [:]
    private(set) var metadataSyncStatusByPath: [String: ICloudItemSyncStatus] = [:]
    private(set) var iCloudState: ICloudAvailabilityState = .unavailable(.notSignedIn)

    /// 正在保持安全作用域访问权限的外部工作区根目录。
    @ObservationIgnored private var scopedURLs: [UUID: URL] = [:]
    /// 通过系统「文件」App 直接打开的独立外部单文件（按逻辑路径索引）。
    @ObservationIgnored private var standaloneFileURLs: [String: URL] = [:]
    @ObservationIgnored private var standaloneBookmarks: [String: SavedStandaloneFile] = [:]
    private var unavailableStandaloneFiles: Set<String> = []
    @ObservationIgnored private var externalWorkspaces: [WorkspaceRecord] = []
    @ObservationIgnored private var savedBookmarks: [SavedBookmark] = []
    @ObservationIgnored private var appDocumentsIDByName: [String: UUID] = [:]
    @ObservationIgnored private var iCloudDocumentsIDByName: [String: UUID] = [:]
    @ObservationIgnored private var lastKnownICloudWorkspaceNames: Set<String> = []
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var needsScan = false
    /// 各根文件夹的附件设置，键见 `assetSettingsKey(for:)`。
    private var assetFolderSettings: [String: AssetFolderSetting] = [:]

    private static let bookmarksKey = "mdmde_mountedFolderBookmarks_v1"
    private static let standaloneBookmarksKey = "mdmde_standaloneFileBookmarks_v1"
    private static let assetFolderSettingsKey = "mdmde_assetFolderSettings_v1"
    private static let lastKnownICloudWorkspacesKey = "mdmde_lastKnownICloudWorkspaces_v1"
    private static let seededKey = "mdmde_didSeedDefaultWorkspace_v1"
    private static let builtInWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    private static let looseFilesWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    private static let standaloneWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000003")!
    private static let iCloudLooseFilesWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000004")!
    static let defaultWorkspaceName = "斟酌笔记"
    static let looseFilesWorkspaceName = "斟酌（根目录）"
    static let iCloudLooseFilesWorkspaceName = "斟酌（iCloud根目录）"
    static let standaloneWorkspaceName = "外部文稿"

    var iCloudDocumentsDirectoryURL: URL? { iCloudState.documentsURL }
    var isICloudContainerAvailable: Bool { iCloudState.isAvailable }
    var isICloudContainerLoading: Bool { iCloudState.isLoading }

    /// 「外部文稿」的真文件夹：别的 App 交来的拷贝挪到这里，「文件」App 里也看得到。
    var externalDocumentsFolderURL: URL {
        documentsDirectoryURL.appending(path: Self.standaloneWorkspaceName, directoryHint: .isDirectory)
    }

    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn"]
    static let plainTextExtensions: Set<String> = [
        "txt", "text", "json", "yaml", "yml", "toml", "xml", "html", "htm", "css", "js", "ts", "swift", "py", "sh", "csv",
    ]

    private let trashItem: @Sendable (URL) throws -> Void

    init(
        defaults: UserDefaults = .standard,
        documentsDirectoryURL: URL = .documentsDirectory,
        iCloudDocumentsDirectoryURL: URL? = nil,
        initialICloudState: ICloudAvailabilityState? = nil,
        trashItem: @escaping @Sendable (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    ) {
        self.trashItem = trashItem
        self.defaults = defaults
        self.documentsDirectoryURL = documentsDirectoryURL
        if let initialICloudState {
            self.iCloudState = initialICloudState
        } else if let iCloudDocumentsDirectoryURL {
            self.iCloudState = .available(documentsURL: iCloudDocumentsDirectoryURL)
        } else {
            self.iCloudState = .unavailable(.notSignedIn)
        }
        self.lastKnownICloudWorkspaceNames = Set(defaults.stringArray(forKey: Self.lastKnownICloudWorkspacesKey) ?? [])
        loadSavedBookmarks()
        loadStandaloneBookmarks()
        loadAssetFolderSettings()
        ensureDefaultWorkspaceSeeded()
        adoptLeftoverInboxCopies()
        reloadWorkspaceList()
        applyScanSnapshot(Self.buildSnapshot(workspaces: workspaces, standaloneFiles: standaloneFileURLs))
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

            // 保留测试样例复制到默认工作区，便于真机直接验收全特性、CJK 强调与长文性能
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
        } catch {
            // 忽略首次初始化偶发失败
        }
    }

    // MARK: - 独立外部单文件接入（从「文件」App 用斟酌打开单个文稿）

    /// 系统交来的单个文稿（`onOpenURL`）：已在某个工作区里的直接打开；App 沙盒里的拷贝（别的 App「用斟酌打开」）是导入，
    /// 挪进「外部文稿」文件夹；沙盒外的原件（从「文件」App 打开）是打开，只登记引用。返回逻辑路径。
    func receiveIncomingFile(url: URL) async throws -> String {
        if let existing = existingLogicalPath(forFileURL: url) {
            return existing
        }
        let containerPath = canonicalURL(URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)).path
        if ExternalDocumentRules.isCopyInsideContainer(filePath: canonicalURL(url).path, containerPath: containerPath) {
            return try await adoptHandedOverCopy(at: url)
        }
        return await registerExternalSingleFile(url: url)
    }

    /// 已经在某个工作区里（不算原地打开的外部文稿引用）的文件的逻辑路径。
    private func existingLogicalPath(forFileURL url: URL) -> String? {
        let standardized = url.standardizedFileURL.path
        if let hit = urlByLogicalPath.first(where: {
            !isStandaloneFile(at: $0.key) && $0.value.standardizedFileURL.path == standardized
        }) {
            return hit.key
        }
        // 路径写法不同（`/private/var` 与 `/var`、符号链接）时再逐个解析比较
        let target = canonicalURL(url).path
        return urlByLogicalPath.first(where: {
            !isStandaloneFile(at: $0.key)
                && isFile($0.key)
                && (canonicalURL($0.value).path == target || Self.sameFile($0.value, url))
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
            try coordinatedMoveItem(from: url, to: destination)
        } catch {
            try coordinatedCopyItem(from: url, to: destination)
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

    /// 原地打开一个外部文稿（「文件」App 里的原件、文件面板「打开文件…」）：只登记引用，列在「外部文稿」下。
    func registerExternalSingleFile(url: URL) async -> String {
        let access = SecurityScopedFileAccess(url)
        defer { withExtendedLifetime(access) {} }
        let canonicalPath = canonicalURL(url).path
        if let existing = existingLogicalPath(forFileURL: url) {
            return existing
        }
        let knownPath = standaloneBookmarks.first(where: {
            $0.value.lastKnownPath == canonicalPath
                || standaloneFileURLs[$0.key].map { Self.sameFile($0, url) } == true
        })?.key
        let name = ExternalDocumentRules.uniqueName(for: url.lastPathComponent, taken: takenExternalDocumentNames())
        let candidate = knownPath ?? "\(Self.standaloneWorkspaceName)/\(name)"
        standaloneFileURLs[candidate] = url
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
        // 旧版只存了标签页里的路径，外部文稿还需要重新从「文件」打开一次。
        return WorkspacePath.parent(of: path) == Self.standaloneWorkspaceName && !isFile(path)
            && (workspace(named: Self.standaloneWorkspaceName)?.isExternalSingleFiles ?? true)
    }

    private func loadStandaloneBookmarks() {
        guard let data = defaults.data(forKey: Self.standaloneBookmarksKey),
              let saved = try? JSONDecoder().decode([String: SavedStandaloneFile].self, from: data)
        else { return }

        standaloneBookmarks = saved
        for (path, record) in saved {
            var isStale = false
            guard let bookmark = record.bookmarkData,
                  let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale)
            else {
                unavailableStandaloneFiles.insert(path)
                continue
            }
            let access = SecurityScopedFileAccess(url)
            defer { withExtendedLifetime(access) {} }
            standaloneBookmarks[path]?.lastKnownPath = canonicalURL(url).path
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                unavailableStandaloneFiles.insert(path)
                continue
            }
            standaloneFileURLs[path] = url
            if isStale, let renewed = try? url.bookmarkData(options: .minimalBookmark) {
                standaloneBookmarks[path]?.bookmarkData = renewed
            }
        }
        persistStandaloneBookmarks()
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

    /// 文稿所在根文件夹的附件设置。外部文稿（原地打开的原件和别的 App 交来的拷贝）不加附件，返回 nil。
    func assetFolderSetting(forDocument path: String) -> AssetFolderSetting? {
        guard let workspace = workspace(named: WorkspacePath.workspace(of: path)),
              !workspace.isExternalSingleFiles,
              !isStandaloneFile(at: path)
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
                let classified = readable ? classifyWorkspace(at: url) : (kind: WorkspaceKind.local, hasGitInsideICloudWarning: false)
                resolvedExternal.append(WorkspaceRecord(
                    id: item.id,
                    name: item.displayName,
                    kind: classified.kind,
                    rootURL: readable ? url : nil,
                    origin: .externalBookmark,
                    bookmarkNeedsReauth: !readable,
                    hasGitInsideICloudWarning: classified.hasGitInsideICloudWarning
                ))
            } catch {
                resolvedExternal.append(WorkspaceRecord(
                    id: item.id,
                    name: item.displayName,
                    kind: .local,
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

    /// 跨大小写敏感/不敏感卷与符号链接判断两个地址是否指向同一个底层文件或目录。
    nonisolated static func sameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        let lhsID = (try? lhs.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
        let rhsID = (try? rhs.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
        if let lhsID, let rhsID {
            return lhsID.isEqual(rhsID)
        }
        return lhs.resolvingSymlinksInPath().standardizedFileURL == rhs.resolvingSymlinksInPath().standardizedFileURL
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

    private func syncAppDocumentsAndCombineWorkspaces() {
        let fm = FileManager.default
        let docs = documentsDirectoryURL
        let keys: [URLResourceKey] = [.isDirectoryKey, .isHiddenKey, .isPackageKey]
        let topLevelItems = (try? fm.contentsOfDirectory(
            at: docs,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )) ?? []

        var list: [WorkspaceRecord] = []
        var usedNames: Set<String> = []
        // 「外部文稿」的名字留给外部文稿（真文件夹与原地打开的引用合在一起），别的工作区重名时改叫「外部文稿 2」
        usedNames.insert(Self.standaloneWorkspaceName)
        var knownURLs: [URL] = []

        if hasDefaultWorkspace {
            let stdBuiltIn = canonicalURL(builtInRootURL)
            let classified = classifyWorkspace(at: builtInRootURL)
            list.append(WorkspaceRecord(
                id: Self.builtInWorkspaceID,
                name: Self.defaultWorkspaceName,
                kind: classified.kind,
                rootURL: builtInRootURL,
                origin: .builtIn,
                bookmarkNeedsReauth: false,
                hasGitInsideICloudWarning: classified.hasGitInsideICloudWarning
            ))
            usedNames.insert(Self.defaultWorkspaceName)
            knownURLs.append(stdBuiltIn)
        }

        var extraDirs: [URL] = []
        var hasLooseFiles = false
        for item in topLevelItems {
            let name = item.lastPathComponent
            if name.hasPrefix(".") { continue }
            let values = try? item.resourceValues(forKeys: Set(keys))
            let isDir = (values?.isDirectory == true) && (values?.isPackage != true)
            if isDir {
                if Self.sameFile(item, builtInRootURL) { continue }
                // 别的 App 交来的拷贝已挪进「外部文稿」；「外部文稿」文件夹本身由下面的外部文稿工作区代表
                if name == "Inbox" || name == Self.standaloneWorkspaceName { continue }
                extraDirs.append(item)
            } else {
                hasLooseFiles = true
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
            let uniqueName = makeUniqueWorkspaceName(rawName, existing: &usedNames)
            let classified = classifyWorkspace(at: dirURL)
            list.append(WorkspaceRecord(
                id: stableID,
                name: uniqueName,
                kind: classified.kind,
                rootURL: dirURL,
                origin: .appDocumentsFolder,
                bookmarkNeedsReauth: false,
                hasGitInsideICloudWarning: classified.hasGitInsideICloudWarning
            ))
            knownURLs.append(canonicalURL(dirURL))
        }

        if hasLooseFiles {
            let uniqueName = makeUniqueWorkspaceName(Self.looseFilesWorkspaceName, existing: &usedNames)
            list.append(WorkspaceRecord(
                id: Self.looseFilesWorkspaceID,
                name: uniqueName,
                kind: .local,
                rootURL: docs,
                origin: .appDocumentsLooseFiles,
                bookmarkNeedsReauth: false
            ))
        }

        // 即使暂时没有散文件，也不能让外部或 iCloud 工作区占用散文件虚拟分组的名字。
        usedNames.insert(Self.looseFilesWorkspaceName)
        usedNames.insert(Self.iCloudLooseFilesWorkspaceName)

        // 专属 iCloud 容器（平铺容器 Documents/ 下的顶级文件夹；与本机重名时自动加序号）
        if let iCloudDocs = iCloudDocumentsDirectoryURL {
            var iCloudTopItems = try? fm.contentsOfDirectory(
                at: iCloudDocs,
                includingPropertiesForKeys: keys,
                options: []
            )
            if iCloudTopItems == nil {
                var coordError: NSError?
                NSFileCoordinator().coordinate(readingItemAt: iCloudDocs, options: [], error: &coordError) { coordinated in
                    iCloudTopItems = try? fm.contentsOfDirectory(
                        at: coordinated,
                        includingPropertiesForKeys: keys,
                        options: []
                    )
                }
            }

            var iCloudDirs: [URL] = []
            var hasICloudLooseFiles = false
            for item in iCloudTopItems ?? [] {
                let rawName = item.lastPathComponent
                if rawName.hasPrefix(".") {
                    if ICloudPlaceholder.realFileName(fromPlaceholderName: rawName) != nil {
                        hasICloudLooseFiles = true
                    }
                    continue
                }
                let values = try? item.resourceValues(forKeys: Set(keys))
                let isDir = (values?.isDirectory == true) && (values?.isPackage != true)
                if isDir {
                    iCloudDirs.append(item)
                } else {
                    hasICloudLooseFiles = true
                }
            }

            iCloudDirs.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            var currentICloudNames: Set<String> = []
            for dirURL in iCloudDirs {
                let rawName = dirURL.lastPathComponent
                let stableID = iCloudDocumentsIDByName[rawName] ?? {
                    let id = UUID()
                    iCloudDocumentsIDByName[rawName] = id
                    return id
                }()
                let uniqueName = makeUniqueWorkspaceName(rawName, existing: &usedNames)
                let hasGit = fm.fileExists(atPath: dirURL.appending(path: ".git").path)
                list.append(WorkspaceRecord(
                    id: stableID,
                    name: uniqueName,
                    kind: .iCloud,
                    rootURL: dirURL,
                    origin: .iCloudDocumentsFolder,
                    bookmarkNeedsReauth: false,
                    hasGitInsideICloudWarning: hasGit
                ))
                currentICloudNames.insert(uniqueName)
                knownURLs.append(canonicalURL(dirURL))
            }

            if hasICloudLooseFiles {
                list.append(WorkspaceRecord(
                    id: Self.iCloudLooseFilesWorkspaceID,
                    name: Self.iCloudLooseFilesWorkspaceName,
                    kind: .iCloud,
                    rootURL: iCloudDocs,
                    origin: .iCloudDocumentsLooseFiles,
                    bookmarkNeedsReauth: false
                ))
                currentICloudNames.insert(Self.iCloudLooseFilesWorkspaceName)
            }

            if currentICloudNames != lastKnownICloudWorkspaceNames {
                lastKnownICloudWorkspaceNames = currentICloudNames
                defaults.set(Array(currentICloudNames), forKey: Self.lastKnownICloudWorkspacesKey)
            }
        }

        for ext in externalWorkspaces {
            if let extRoot = ext.rootURL, knownURLs.contains(where: { Self.sameFile($0, extRoot) }) {
                continue
            }
            var copy = ext
            copy.name = makeUniqueWorkspaceName(ext.name, existing: &usedNames)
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
                kind: .local,
                rootURL: externalFolderItems.isEmpty ? nil : externalFolder,
                origin: .externalSingleFiles,
                bookmarkNeedsReauth: false
            ))
        }

        workspaces = list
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

    private func classifyWorkspace(at url: URL) -> (kind: WorkspaceKind, hasGitInsideICloudWarning: Bool) {
        let fm = FileManager.default
        let isInICloud: Bool = {
            if fm.isUbiquitousItem(at: url) || ICloudWorkspaceRules.isMobileDocumentsPath(url.path) {
                return true
            }
            if let iCloudDocs = iCloudDocumentsDirectoryURL, Self.isSameOrDescendant(url, of: iCloudDocs) {
                return true
            }
            return false
        }()
        let hasGit = fm.fileExists(atPath: url.appending(path: ".git").path)
        if isInICloud {
            // iCloud 与 Git 互斥（docs/scope.md、ADR-005）：位于 iCloud 内的目录始终归入 iCloud 分区并标记风险
            return (.iCloud, ICloudWorkspaceRules.isGitInsideICloud(hasGitDirectory: hasGit, isInICloud: true))
        }
        if hasGit {
            return (.git, false)
        }
        return (.local, false)
    }

    // MARK: - iCloud 容器状态、实时同步状态与跨设备收藏路径映射

    func updateICloudState(_ state: ICloudAvailabilityState) async {
        let changed = iCloudState != state
        iCloudState = state
        if changed || state.isAvailable {
            await rescanAllWorkspacesAsync()
        }
    }

    func applyMetadataSyncStatuses(_ statuses: [String: ICloudItemSyncStatus]) {
        metadataSyncStatusByPath = statuses
    }

    /// 合并磁盘扫描与实时元数据查询得出的同步状态（普通本地文件返回 `.current`）。
    func syncStatus(for logicalPath: String) -> ICloudItemSyncStatus {
        let diskStatus = diskSyncStatusByLogicalPath[logicalPath] ?? .current
        guard let url = urlByLogicalPath[logicalPath] else { return diskStatus }
        let key = ICloudSyncService.normalizedPathKey(for: url)
        guard let metaStatus = metadataSyncStatusByPath[key] else { return diskStatus }
        return ICloudItemSyncStatus.merged(diskStatus, metaStatus)
    }

    /// 若文件在磁盘上仍是 `.文件名.icloud` 占位符，返回该占位符 URL；否则返回 nil。
    func placeholderURL(for logicalPath: String) -> URL? {
        placeholderURLByLogicalPath[logicalPath]
    }

    /// 磁盘上实际存在的 URL（未下载占位符文件优先返回 `.icloud` 占位符 URL，供直接删除等操作）。
    func diskURL(for logicalPath: String) -> URL? {
        placeholderURLByLogicalPath[logicalPath] ?? urlByLogicalPath[logicalPath]
    }

    /// 该文件当前是否仅存在于云端、需要下载后才能读取。
    func isCloudOnlyFile(_ logicalPath: String) -> Bool {
        if placeholderURLByLogicalPath[logicalPath] != nil { return true }
        return syncStatus(for: logicalPath).isCloudOnly
    }

    /// 判断路径是否位于任意 iCloud 工作区（含专属容器与挂载的外部 iCloud 文件夹）。
    func isInICloudWorkspace(_ logicalPath: String) -> Bool {
        let wsName = WorkspacePath.workspace(of: logicalPath)
        return workspace(named: wsName)?.kind == .iCloud
    }

    /// 启动阶段专属 iCloud 容器仍在异步解析时，判断某条历史路径是否可能属于 iCloud 工作区（防止过早清理收藏/最近/标签页）。
    func isPossiblyPendingICloudPath(_ logicalPath: String) -> Bool {
        guard isICloudContainerLoading else { return false }
        let wsName = WorkspacePath.workspace(of: logicalPath)
        guard !wsName.isEmpty else { return false }
        if wsName == Self.iCloudLooseFilesWorkspaceName { return true }
        return lastKnownICloudWorkspaceNames.contains(wsName)
    }

    /// 专属 iCloud 容器当前平铺根工作区的名称映射表（供跨设备同步个人收藏）。
    func iCloudRootMappings() -> [ICloudRootMapping] {
        workspaces.compactMap { ws in
            switch ws.origin {
            case .iCloudDocumentsFolder:
                guard let url = ws.rootURL else { return nil }
                return ICloudRootMapping(workspaceName: ws.name, relativeRoot: url.lastPathComponent)
            case .iCloudDocumentsLooseFiles:
                return ICloudRootMapping(workspaceName: ws.name, relativeRoot: nil)
            default:
                return nil
            }
        }
    }

    /// 确保云端文件下载到位；下载完成后自动刷新本地索引，返回真实可读 URL。
    @discardableResult
    func ensureDownloaded(path: String) async throws -> URL {
        guard let logicalURL = urlByLogicalPath[path] else {
            throw CocoaError(.fileNoSuchFile)
        }
        let placeholder = placeholderURLByLogicalPath[path]
        let needsWait = placeholder != nil || syncStatus(for: path).isCloudOnly
        if !needsWait {
            if syncStatus(for: path) == .outdated {
                ICloudSyncService.triggerDownloadIfNeeded(at: logicalURL, placeholderURL: nil)
            }
            return logicalURL
        }

        diskSyncStatusByLogicalPath[path] = .downloading
        do {
            let readyURL = try await ICloudSyncService.ensureDownloaded(at: logicalURL, placeholderURL: placeholder)
            await rescanAllWorkspacesAsync()
            return readyURL
        } catch {
            diskSyncStatusByLogicalPath[path] = .error
            throw error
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

        if Self.sameFile(canonical, docsCanonical) {
            await rescanAllWorkspacesAsync()
            if let first = workspaces.first { return first }
        }
        if Self.sameFile(canonical.deletingLastPathComponent(), docsCanonical) {
            await rescanAllWorkspacesAsync()
            if let matched = workspaces.first(where: { $0.rootURL.map { Self.sameFile($0, canonical) } == true }) {
                return matched
            }
        }
        if let iCloudDocs = iCloudDocumentsDirectoryURL {
            if Self.sameFile(canonical, iCloudDocs) {
                await rescanAllWorkspacesAsync()
                if let firstICloud = workspaces.first(where: { $0.isICloudContainerWorkspace }) {
                    return firstICloud
                }
            }
            if Self.sameFile(canonical.deletingLastPathComponent(), iCloudDocs) {
                await rescanAllWorkspacesAsync()
                if let matched = workspaces.first(where: { $0.rootURL.map { Self.sameFile($0, canonical) } == true }) {
                    return matched
                }
            }
        }

        let displayName = friendlyFolderName(for: url)
        let bookmarkData = try? createBookmarkData(for: url)
        let targetID: UUID

        if let data = bookmarkData {
            if let replacingID = replacingWorkspaceID,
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
                let classified = classifyWorkspace(at: url)
                externalWorkspaces[extIdx].rootURL = url
                externalWorkspaces[extIdx].kind = classified.kind
                externalWorkspaces[extIdx].hasGitInsideICloudWarning = classified.hasGitInsideICloudWarning
                externalWorkspaces[extIdx].bookmarkNeedsReauth = false
                syncAppDocumentsAndCombineWorkspaces()
            }
        } else {
            guard isDirectoryReadable(at: url, hasSecurityScope: accessed) else {
                throw CocoaError(.fileReadNoPermission)
            }
            let classified = classifyWorkspace(at: url)
            if let existingIdx = externalWorkspaces.firstIndex(where: { $0.rootURL.map { Self.sameFile($0, canonical) } == true }) {
                targetID = externalWorkspaces[existingIdx].id
                externalWorkspaces[existingIdx].name = displayName
                externalWorkspaces[existingIdx].rootURL = url
                externalWorkspaces[existingIdx].kind = classified.kind
                externalWorkspaces[existingIdx].hasGitInsideICloudWarning = classified.hasGitInsideICloudWarning
                externalWorkspaces[existingIdx].bookmarkNeedsReauth = false
            } else {
                targetID = replacingWorkspaceID ?? UUID()
                externalWorkspaces.removeAll { $0.id == targetID }
                externalWorkspaces.append(WorkspaceRecord(
                    id: targetID,
                    name: displayName,
                    kind: classified.kind,
                    rootURL: url,
                    origin: .externalBookmark,
                    bookmarkNeedsReauth: false,
                    hasGitInsideICloudWarning: classified.hasGitInsideICloudWarning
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

        if let record = workspaces.first(where: { $0.id == targetID })
            ?? workspaces.first(where: { $0.rootURL.map { Self.sameFile($0, canonical) } == true })
        {
            return record
        }
        return workspaces.last!
    }

    /// 移除已挂载的外部工作区（调用方须先完成打开会话的保存与关闭，再调用本方法释放安全作用域）。
    func unmountExternalWorkspace(named name: String) async -> Bool {
        guard let ws = workspaces.first(where: { $0.name == name && $0.isExternalBookmark }) else { return false }
        if let url = scopedURLs.removeValue(forKey: ws.id) {
            url.stopAccessingSecurityScopedResource()
        }
        savedBookmarks.removeAll { $0.id == ws.id }
        persistBookmarks()
        reloadWorkspaceList()
        await rescanAllWorkspacesAsync()
        return true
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
            syncAppDocumentsAndCombineWorkspaces()
            let ws = workspaces
            let files = standaloneFileURLs
            let snapshot = await Task.detached(priority: .userInitiated) {
                Self.buildSnapshot(workspaces: ws, standaloneFiles: files)
            }.value
            if !needsScan { applyScanSnapshot(snapshot) }
        } while needsScan
    }

    private func applyScanSnapshot(_ snapshot: ScanSnapshot) {
        folders = snapshot.folders
        files = snapshot.files
        childPaths = snapshot.childPaths
        urlByLogicalPath = snapshot.urlByLogicalPath
        placeholderURLByLogicalPath = snapshot.placeholderURLByLogicalPath
        diskSyncStatusByLogicalPath = snapshot.syncStatusByLogicalPath
    }

    private nonisolated static func buildSnapshot(
        workspaces: [WorkspaceRecord],
        standaloneFiles: [String: URL]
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
                    let status = ICloudSyncService.syncStatus(forDiskURL: url, isPlaceholder: false)
                    if status != .current {
                        snap.syncStatusByLogicalPath[path] = status
                    }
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
                includeSubdirectories: !ws.isLooseFilesGroup,
                isICloud: ws.kind == .iCloud,
                into: &snap
            )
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
        var pendingPlaceholders: [(logicalPath: String, realURL: URL, placeholderURL: URL, status: ICloudItemSyncStatus)] = []

        for item in contents {
            let name = item.lastPathComponent
            if name.hasPrefix(".") {
                if isICloud, let realName = ICloudPlaceholder.realFileName(fromPlaceholderName: name) {
                    let logicalPath = "\(logicalFolder)/\(realName)"
                    let realURL = item.deletingLastPathComponent().appending(path: realName)
                    let status = ICloudSyncService.syncStatus(forDiskURL: item, isPlaceholder: true)
                    pendingPlaceholders.append((logicalPath, realURL, item, status))
                }
                continue
            }
            let values = try? item.resourceValues(forKeys: Set(keys))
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
                    let status = ICloudSyncService.syncStatus(forDiskURL: item, isPlaceholder: false)
                    if status != .current {
                        snap.syncStatusByLogicalPath[logicalPath] = status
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
            snap.syncStatusByLogicalPath[entry.logicalPath] = entry.status
        }
        snap.childPaths[logicalFolder] = directChildren
    }

    // MARK: - 查询辅助

    func url(for logicalPath: String) -> URL? {
        urlByLogicalPath[logicalPath]
    }

    /// 虚拟分组的目录 URL 不代表列表内容，不能把它当作整个分组拷贝或共享。
    func transferURL(for path: String) -> URL? {
        if let root = workspace(named: path) {
            if root.isLooseFilesGroup { return nil }
            if root.isExternalSingleFiles && children(of: path).contains(where: isStandaloneFile(at:)) { return nil }
        }
        return url(for: path)
    }

    func workspace(named name: String) -> WorkspaceRecord? {
        workspaces.first { $0.name == name }
    }

    func workspaceRootURL(forDocumentPath path: String) -> URL? {
        // 原地打开的外部文稿不在「外部文稿」文件夹里，预览按文稿自己所在的目录找图片
        if isStandaloneFile(at: path) { return nil }
        let wsName = WorkspacePath.workspace(of: path)
        return workspace(named: wsName)?.rootURL
    }

    func workspaceNeedsReauth(forPath path: String) -> Bool {
        let wsName = WorkspacePath.workspace(of: path)
        return workspace(named: wsName)?.bookmarkNeedsReauth == true
    }

    func workspaces(of kind: WorkspaceKind) -> [WorkspaceRecord] {
        workspaces.filter { $0.kind == kind }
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

    private func creationFolderURL(_ destination: CreateItemDestination) -> URL? {
        switch destination {
        case .appDocumentsRoot:
            return documentsDirectoryURL
        case .iCloudDocumentsRoot:
            return iCloudDocumentsDirectoryURL
        case .builtIn:
            return hasDefaultWorkspace ? builtInRootURL : nil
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

    private func validateRootFolderName(_ name: String, isICloudContainer: Bool = false, excludingWorkspaceID: UUID? = nil) throws {
        guard FileTreeCreateRules.isValidAppRootFolderName(
            name,
            reservedNames: ["Inbox", Self.standaloneWorkspaceName, Self.looseFilesWorkspaceName, Self.iCloudLooseFilesWorkspaceName]
        ) else { throw CocoaError(.fileWriteInvalidFileName) }
        if isICloudContainer {
            // iCloud 顶级文件夹允许与本机同名（平铺展示时自动加序号），只需防止挤占排在后面的外部书签工作区名。
            if workspaces.contains(where: {
                $0.id != excludingWorkspaceID
                    && $0.isExternalBookmark
                    && $0.name.caseInsensitiveCompare(name) == .orderedSame
            }) {
                throw CocoaError(.fileWriteFileExists)
            }
        } else {
            // 本地目录会排在 iCloud 和外部书签前面。挤占旧逻辑名会使打开的标签指向另一个文件。
            if workspaces.contains(where: {
                $0.id != excludingWorkspaceID && $0.name.caseInsensitiveCompare(name) == .orderedSame
            }) {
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
        let taken = isLocalRoot ? Set(workspaces.map(\.name)) : []
        return Self.uniqueFileName(in: url, base: "未命名文件夹", ext: "", excluding: taken)
    }

    private func newItemName(_ raw: String?, fallback: @autoclosure () -> String) throws -> String {
        let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty { return fallback() }
        guard FileTreeCreateRules.isValidItemName(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        return name
    }

    private func coordinatedCreateDirectory(at url: URL) throws {
        guard Self.conflictingEntryName(in: url.deletingLastPathComponent(), matching: url.lastPathComponent) == nil,
              !FileManager.default.fileExists(atPath: url.path)
        else { throw CocoaError(.fileWriteFileExists) }
        var coordError: NSError?
        var createError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &coordError) { coordinated in
            do {
                try FileManager.default.createDirectory(at: coordinated, withIntermediateDirectories: false)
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
        let targetURL = folderURL.appending(path: targetName)
        let title = (targetName as NSString).deletingPathExtension
        try coordinatedCreateFile(TextNormalizer.encode("# \(title)\n\n"), to: targetURL)
        await rescanAllWorkspacesAsync()
        let parent: String
        switch destination {
        case .appDocumentsRoot:
            guard let loose = workspaces.first(where: { $0.origin == .appDocumentsLooseFiles })
            else { throw CocoaError(.fileNoSuchFile) }
            parent = loose.name
        case .iCloudDocumentsRoot:
            guard let loose = workspaces.first(where: { $0.origin == .iCloudDocumentsLooseFiles })
            else { throw CocoaError(.fileNoSuchFile) }
            parent = loose.name
        case .builtIn:
            parent = Self.defaultWorkspaceName
        case .folder(let folder):
            parent = folder
        }
        let path = "\(parent)/\(targetName)"
        guard url(for: path).map({ Self.sameFile($0, targetURL) }) == true else { throw CocoaError(.fileNoSuchFile) }
        return path
    }

    func createDocument(in folder: String, named customName: String? = nil) async throws -> String {
        try await createDocument(at: .folder(folder), named: customName)
    }

    func createDocumentAtFullLogicalPath(_ fullPath: String) async throws -> String {
        let wsName = WorkspacePath.workspace(of: fullPath)
        guard let wsRoot = urlByLogicalPath[wsName] else {
            throw CocoaError(.fileNoSuchFile)
        }
        let rel = WorkspacePath.relative(fullPath)
        let parts = rel.components(separatedBy: "/")
        guard !parts.isEmpty,
              parts.allSatisfy(FileTreeCreateRules.isValidItemName),
              !isInExternalDocuments(wsName),
              parts.count == 1 || workspace(named: wsName)?.isLooseFilesGroup != true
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
                try coordinatedCreateDirectory(at: nextDir)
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
        try coordinatedCreateFile(TextNormalizer.encode("# \(title)\n\n"), to: fileURL)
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
        try coordinatedCreateDirectory(at: targetURL)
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

    /// 导入：把选中的文件或文件夹拷进 `destFolder`（原件不动），同名时自动改名。返回拷过来之后的逻辑路径。
    func importItems(from sourceURLs: [URL], intoFolder destFolder: String) async throws -> [String] {
        guard let destURL = urlByLogicalPath[destFolder] else {
            throw CocoaError(.fileNoSuchFile)
        }
        var imported: [String] = []
        var failure: Error?
        for sourceURL in sourceURLs {
            let access = SecurityScopedFileAccess(sourceURL)
            defer { withExtendedLifetime(access) {} }
            let values = try? sourceURL.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let isDir = values?.isDirectory == true && values?.isPackage != true
            // 不能把文件夹导入它自己或它的子文件夹
            if isDir && Self.isSameOrDescendant(destURL, of: sourceURL) {
                failure = CocoaError(.fileWriteInvalidFileName)
                break
            }
            let ext = isDir || sourceURL.pathExtension.isEmpty ? "" : ".\(sourceURL.pathExtension)"
            let stem = isDir ? sourceURL.lastPathComponent : sourceURL.deletingPathExtension().lastPathComponent
            let base = stem.isEmpty ? (isDir ? "导入的文件夹" : "导入的文件") : stem
            let targetName = Self.uniqueFileName(in: destURL, base: base, ext: ext)
            do {
                try coordinatedCopyItem(from: sourceURL, to: destURL.appending(path: targetName))
                imported.append("\(destFolder)/\(targetName)")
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

    func rename(path: String, to newNameRaw: String) async throws -> String {
        let newName = newNameRaw.trimmingCharacters(in: .whitespacesAndNewlines)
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
            try coordinatedRenameItem(from: srcURL, to: dstURL)
            if ws.isAppDocumentsFolder {
                if let existingID = appDocumentsIDByName.removeValue(forKey: srcURL.lastPathComponent) {
                    appDocumentsIDByName[newName] = existingID
                }
                if let setting = assetFolderSettings.removeValue(forKey: "folder:" + srcURL.lastPathComponent) {
                    assetFolderSettings["folder:" + newName] = setting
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
        guard !isRootWorkspace(path) else { throw CocoaError(.fileNoSuchFile) }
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
        try coordinatedRenameItem(from: srcURL, to: dstURL)
        await rescanAllWorkspacesAsync()
        let parent = WorkspacePath.parent(of: path)
        return "\(parent)/\(newName)"
    }

    func duplicate(path: String) async throws -> String {
        guard !isRootWorkspace(path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let srcURL: URL
        if isCloudOnlyFile(path) {
            srcURL = try await ensureDownloaded(path: path)
        } else {
            guard let url = urlByLogicalPath[path] else { throw CocoaError(.fileNoSuchFile) }
            srcURL = url
        }
        let parentURL = srcURL.deletingLastPathComponent()
        let isDir = isFolder(path)
        let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
        let base = isDir ? "\(srcURL.lastPathComponent)副本" : "\(srcURL.deletingPathExtension().lastPathComponent)副本"
        let dstName = Self.uniqueFileName(in: parentURL, base: base, ext: ext)
        let dstURL = parentURL.appending(path: dstName)
        try coordinatedCopyItem(from: srcURL, to: dstURL)
        await rescanAllWorkspacesAsync()
        return "\(WorkspacePath.parent(of: path))/\(dstName)"
    }

    func move(paths: [String], toFolder destFolder: String, conflictPolicy: MoveConflictPolicy = .ask) async throws -> MoveResult {
        guard let destURL = urlByLogicalPath[destFolder] else {
            throw CocoaError(.fileNoSuchFile)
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
                srcURL = isCloudOnlyFile(path) ? try await ensureDownloaded(path: path) : urlByLogicalPath[path]!
            } catch {
                throw await stopBatch(
                    after: error, mapping: mapping, replacedPaths: replacedPaths, target: "\(destFolder)/\(WorkspacePath.name(of: path))"
                )
            }
            let name = srcURL.lastPathComponent
            let targetURL = destURL.appending(path: name)
            let existingName = Self.conflictingEntryName(in: destURL, matching: name)
            let existingURL = existingName.map { destURL.appending(path: $0) }
            if let existingURL, Self.sameFile(srcURL, existingURL) { continue }
            if existingURL == nil, Self.sameFile(srcURL, targetURL) { continue }

            let conflictTargetPath = existingName.map { "\(destFolder)/\($0)" } ?? "\(destFolder)/\(name)"
            do {
                if let existingURL {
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
                        try await replaceItem(existing: existingURL, destination: targetURL, from: srcURL, transfer: coordinatedMoveItem)
                        replacedPaths.append(conflictTargetPath)
                        mapping[path] = "\(destFolder)/\(name)"
                    case .keepBoth:
                        let isDir = isFolder(path)
                        let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
                        let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
                        let uniqueName = Self.uniqueFileName(in: destURL, base: stem, ext: ext)
                        let uniqueTarget = destURL.appending(path: uniqueName)
                        try coordinatedMoveItem(from: srcURL, to: uniqueTarget)
                        mapping[path] = "\(destFolder)/\(uniqueName)"
                    }
                } else {
                    try coordinatedMoveItem(from: srcURL, to: targetURL)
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
        guard let destURL = urlByLogicalPath[destFolder] else {
            throw CocoaError(.fileNoSuchFile)
        }
        var mapping: [String: String] = [:]
        var conflicts: [MoveConflict] = []
        var replacedPaths: [String] = []
        for path in paths {
            if let ws = workspace(named: path), ws.isLooseFilesGroup { continue }
            guard destFolder != path,
                  !destFolder.hasPrefix(path + "/"),
                  urlByLogicalPath[path] != nil
            else { continue }
            let srcURL: URL
            do {
                srcURL = isCloudOnlyFile(path) ? try await ensureDownloaded(path: path) : urlByLogicalPath[path]!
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
            let existingURL = existingName.map { destURL.appending(path: $0) }
            let conflictTargetPath = existingName.map { "\(destFolder)/\($0)" } ?? "\(destFolder)/\(name)"
            do {
                if let existingURL {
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
                        try await replaceItem(existing: existingURL, destination: targetURL, from: srcURL, transfer: copySavedItem)
                        replacedPaths.append(conflictTargetPath)
                        mapping[path] = "\(destFolder)/\(name)"
                        continue
                    case .keepBoth:
                        targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext)
                        targetURL = destURL.appending(path: targetName)
                    }
                }
                try copySavedItem(from: srcURL, to: targetURL)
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
        guard let destURL = urlByLogicalPath[destFolder] else {
            throw CocoaError(.fileNoSuchFile)
        }
        var created: [String] = []
        for path in paths {
            if let ws = workspace(named: path), ws.isLooseFilesGroup { continue }
            guard destFolder != path,
                  !destFolder.hasPrefix(path + "/"),
                  urlByLogicalPath[path] != nil
            else { continue }
            let srcURL = isCloudOnlyFile(path) ? try await ensureDownloaded(path: path) : urlByLogicalPath[path]!
            let isDir = isFolder(path)
            let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
            let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
            let targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext)
            let targetURL = destURL.appending(path: targetName)
            try copySavedItem(from: srcURL, to: targetURL)
            created.append("\(destFolder)/\(targetName)")
        }
        await rescanAllWorkspacesAsync()
        return created
    }

    /// 同名替换只允许移到「最近删除」。原件还在时绝不能继续移动或拷贝。
    private func replaceItem(
        existing: URL,
        destination: URL,
        from source: URL,
        transfer: (URL, URL) throws -> Void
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
            throw ReplacementError.cannotTrash(existing.lastPathComponent)
        }
        do {
            try transfer(source, destination)
        } catch {
            // 调用方（stopBatch）会重新扫描，并把原件当作已被替换交回界面。
            throw ReplacementError.transferFailed(existing.lastPathComponent, error)
        }
    }

    private func moveToTrash(_ url: URL) async throws {
        // iOS 的 trashItem 会在另一条队列上协调移动。外层再占用 .forDeleting 会互相等待。
        try await Task.detached(priority: .userInitiated) { [trashItem] in
            try trashItem(url)
        }.value
    }

    /// 将文稿或子文件夹移动到专属 iCloud 容器根目录（用于空 iCloud 容器时把本机项目直接挪上云盘）。
    func moveToICloudDocumentsRoot(paths: [String]) async throws -> MoveResult {
        guard let destURL = iCloudDocumentsDirectoryURL else {
            throw CocoaError(.fileNoSuchFile)
        }
        var movedURLs: [(oldPath: String, targetURL: URL, isDir: Bool)] = []
        var mapping: [String: String] = [:]

        for path in paths {
            guard !isRootWorkspace(path), urlByLogicalPath[path] != nil else { continue }
            let isDir = isFolder(path)
            let srcURL = isCloudOnlyFile(path) ? try await ensureDownloaded(path: path) : urlByLogicalPath[path]!
            let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
            let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
            let targetName = Self.uniqueFileName(in: destURL, base: stem, ext: ext)
            let targetURL = destURL.appending(path: targetName)
            try coordinatedMoveItem(from: srcURL, to: targetURL)
            movedURLs.append((path, targetURL, isDir))
        }

        if !movedURLs.isEmpty {
            await rescanAllWorkspacesAsync()
            for moved in movedURLs {
                if moved.isDir {
                    if let ws = workspaces.first(where: { $0.rootURL.map { Self.sameFile($0, moved.targetURL) } == true }) {
                        mapping[moved.oldPath] = ws.name
                    }
                } else {
                    let loosePrefix = Self.iCloudLooseFilesWorkspaceName
                    mapping[moved.oldPath] = "\(loosePrefix)/\(moved.targetURL.lastPathComponent)"
                }
            }
        }
        return MoveResult(mapping: mapping, conflicts: [], replacedPaths: [])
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
            } else if rootWorkspace?.isICloudDocumentsFolder == true {
                iCloudDocumentsIDByName.removeValue(forKey: url.lastPathComponent)
            }
            result.deletedPaths.append(path)
        }
        if !result.deletedPaths.isEmpty {
            await rescanAllWorkspacesAsync()
        }
        return result
    }

    // MARK: - NSFileCoordinator 底层封装

    private func coordinatedCreateFile(_ data: Data, to url: URL) throws {
        guard Self.conflictingEntryName(in: url.deletingLastPathComponent(), matching: url.lastPathComponent) == nil,
              !FileManager.default.fileExists(atPath: url.path)
        else { throw CocoaError(.fileWriteFileExists) }
        var coordError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { coordinated in
            do {
                try data.write(to: coordinated, options: .withoutOverwriting)
            } catch {
                writeError = error
            }
        }
        if let err = writeError ?? coordError { throw err }
    }

    /// 重命名：优先原地移动；若外接盘或第三方提供器拒绝仅改大小写的原地移动，经临时名两步改名并失败回滚。
    private func coordinatedRenameItem(from srcURL: URL, to dstURL: URL) throws {
        do {
            try coordinatedMoveItem(from: srcURL, to: dstURL)
        } catch let error as CocoaError where error.code == .fileWriteFileExists
            && FileNameCollisionRules.isCaseOnlyChange(from: srcURL.lastPathComponent, to: dstURL.lastPathComponent)
        {
            let parent = srcURL.deletingLastPathComponent()
            let tempName = Self.uniqueFileName(
                in: parent,
                base: "\(dstURL.lastPathComponent)-rename-\(UUID().uuidString.prefix(8))",
                ext: ""
            )
            let tempURL = parent.appending(path: tempName)
            try coordinatedMoveItem(from: srcURL, to: tempURL)
            do {
                try coordinatedMoveItem(from: tempURL, to: dstURL)
            } catch {
                try? coordinatedMoveItem(from: tempURL, to: srcURL)
                throw error
            }
        }
    }

    private func coordinatedMoveItem(from srcURL: URL, to dstURL: URL) throws {
        let access = SecurityScopedFileAccess(srcURL)
        defer { withExtendedLifetime(access) {} }
        var coordError: NSError?
        var moveError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(
            writingItemAt: srcURL,
            options: .forMoving,
            writingItemAt: dstURL,
            options: .forReplacing,
            error: &coordError
        ) { coordSrc, coordDst in
            do {
                try FileManager.default.moveItem(at: coordSrc, to: coordDst)
                coordinator.item(at: coordSrc, didMoveTo: coordDst)
            } catch {
                moveError = error
            }
        }
        if let err = moveError ?? coordError { throw err }
    }

    /// 文件树拷贝前已等会话保存完毕，读取来源时不要再同步请求保存。外部导入仍用默认协调选项。
    private func copySavedItem(from source: URL, to destination: URL) throws {
        try coordinatedCopyItem(from: source, to: destination, readingOptions: .withoutChanges)
    }

    private func coordinatedCopyItem(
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
        let rawEntries = directoryEntryNames(at: directory) ?? []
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
