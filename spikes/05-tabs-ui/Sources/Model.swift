// 纯 SwiftUI 原型的核心状态模型（AppModel）：
//   · 始终处于标签页体系：新建标签页或关闭最后一个标签页均回到「斟酌」起始页（不再有独立的备忘录模式）。
//   · 支持四类标签页内容：起始页、文稿（编辑/预览/并排）、Git 独立工作台（含单文件时间线）、独立差异页。
//   · < / > 按钮支持三种可配置模式（返回路径上一级 / 返回上一个文件 / 切换标签页），在切换标签页模式最右侧时 > 变形为 +。
//   · 路径解析支持完整路径、相对路径、跨工作区后缀、省略 .md 扩展名与文件夹定位。

import Foundation
import SwiftUI
import UIKit

enum WorkspaceKind: String, CaseIterable, Identifiable, Codable, Hashable {
    case local = "本机"
    case git = "Git 仓库"
    case iCloud = "iCloud"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .local: return "iphone"
        case .git: return "arrow.triangle.branch"
        case .iCloud: return "icloud"
        }
    }
}

struct Workspace: Identifiable, Codable, Hashable {
    let name: String
    var kind: WorkspaceKind
    var id: String { name }
}

/// 文稿页显示状态。
enum DocDisplay: String, Codable, Hashable {
    case edit, preview, split
}

/// 设置里的「预览方式」。
enum PreviewMode: String, CaseIterable, Identifiable, Codable {
    case inPlace = "在当前标签页预览"
    case newTab = "在新标签页预览"
    case split = "并排预览（宽屏）"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .inPlace: return "eye"
        case .newTab: return "plus.square.on.square"
        case .split: return "rectangle.split.2x1"
        }
    }
}

/// 设置里的 `<` `>` 按钮行为。
enum NavButtonBehavior: String, CaseIterable, Identifiable, Codable {
    case parentPath = "返回路径上一级"
    case previousFile = "返回上一个文件"
    case switchTab = "切换标签页"

    var id: Self { self }

    var descriptionText: String {
        switch self {
        case .parentPath:
            return "轻点 < 在文件树中返回并定位上一级目录，长按列出各级父文件夹；> 可回到刚退出的下一级，不可行时变灰。"
        case .previousFile:
            return "轻点 < / > 在当前标签页的浏览历史中后退或前进，长按显示历史记录，无记录时变灰。"
        case .switchTab:
            return "轻点 < / > 切换左侧或右侧标签页，长按显示相邻标签页；处于最右侧标签页时 > 会自动变为「+」新建标签页。"
        }
    }
}

enum QuickOpenMode: Equatable {
    case files, text
}

/// 标签页内当前承载的页面类型。
enum TabPage: Hashable, Codable {
    case startPage
    case document(String)
    case git(repo: String, section: GitSection, filterPath: String?)
    case diff(repo: String, title: String, path: String, oldText: String, newText: String, subtitle: String)

    var documentPath: String? {
        if case .document(let path) = self { return path }
        return nil
    }

    var gitRepo: String? {
        switch self {
        case .git(let repo, _, _), .diff(let repo, _, _, _, _, _): return repo
        default: return nil
        }
    }
}

struct BrowserTab: Identifiable, Codable, Equatable {
    var id = UUID()
    /// 当前标签页内的访问历史栈（供「返回上一个文件」模式使用），始终非空。
    var history: [TabPage] = [.startPage]
    var historyIndex: Int = 0
    var display: DocDisplay = .edit
    /// 通过文稿内链接打开时记住来源标签页，关闭时自动回到来源。
    var openerID: UUID?
    /// 在「返回路径上一级」模式下记录退出的路径，供 `>` 前进恢复。
    var pathForwardStack: [String] = []

    var currentPage: TabPage {
        guard history.indices.contains(historyIndex) else { return .startPage }
        return history[historyIndex]
    }

    var documentPath: String? {
        currentPage.documentPath
    }

    var canGoBackInHistory: Bool {
        historyIndex > 0
    }

    var canGoForwardInHistory: Bool {
        historyIndex + 1 < history.count
    }

    mutating func navigate(to page: TabPage) {
        if currentPage == page { return }
        if historyIndex + 1 < history.count {
            history.removeSubrange((historyIndex + 1)..<history.count)
        }
        history.append(page)
        historyIndex = history.count - 1
        if history.count > 40 {
            let overflow = history.count - 40
            history.removeFirst(overflow)
            historyIndex = max(0, historyIndex - overflow)
        }
    }
}

private struct SavedTabs: Codable {
    let tabs: [BrowserTab]
    let selectedID: UUID?
}

struct UpLevel: Identifiable {
    let title: String
    let folder: String
    var id: String { folder }
}

struct TabKind {
    let label: String
    let symbol: String
}

struct TextHit: Identifiable {
    let path: String
    let lineNumber: Int
    let line: String
    var id: String { "\(path)#\(lineNumber)" }
}

struct FileReference: Identifiable {
    let sourcePath: String
    let lineNumber: Int
    let excerpt: String
    var id: String { "\(sourcePath)#\(lineNumber)" }
}

enum PathResolution: Equatable {
    case document(String)
    case folder(String)
    case notFound
}

enum ActiveSheet: Identifiable, Equatable {
    case settings
    case outline
    case references(String)
    case cloneRepo
    case openFolder
    case exportDoc(String)
    case folderPicker(mode: FolderPickerMode, paths: [String])

    var id: String {
        switch self {
        case .settings: return "settings"
        case .outline: return "outline"
        case .references(let path): return "refs:\(path)"
        case .cloneRepo: return "clone"
        case .openFolder: return "openFolder"
        case .exportDoc(let path): return "export:\(path)"
        case .folderPicker(let mode, let paths): return "picker:\(mode.rawValue):\(paths.joined(separator: ","))"
        }
    }
}

enum FolderPickerMode: String, Equatable {
    case move = "移动到"
    case copy = "拷贝到"
}

struct RenameRequest: Identifiable, Equatable {
    let id = UUID()
    let path: String
    let isFolder: Bool
}

/// 路径工具。所有内部完整路径均以「工作区名/…」开头。
enum Paths {
    static func workspace(of path: String) -> String {
        path.split(separator: "/").first.map(String.init) ?? ""
    }

    static func name(of path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    static func parent(of path: String) -> String {
        path.split(separator: "/").dropLast().joined(separator: "/")
    }

    /// 相对工作区根目录的路径（不含第一段工作区名）。
    static func relative(_ path: String) -> String {
        let parts = path.split(separator: "/")
        guard parts.count > 1 else { return path }
        return parts.dropFirst().joined(separator: "/")
    }

    /// 各级父文件夹，从最近一级排到工作区根。
    static func ancestors(of path: String) -> [String] {
        var result: [String] = []
        var current = parent(of: path)
        while !current.isEmpty {
            result.append(current)
            current = parent(of: current)
        }
        return result
    }

    /// 把文稿内的相对链接解析为完整路径；越出工作区边界时返回 nil。
    static func resolve(_ link: String, from documentPath: String) -> String? {
        let cleaned = link.split(separator: "#", maxSplits: 1).first.map(String.init) ?? link
        let decoded = cleaned.removingPercentEncoding ?? cleaned
        guard !decoded.isEmpty else { return nil }
        var parts = parent(of: documentPath).split(separator: "/").map(String.init)
        guard let workspace = parts.first else { return nil }
        for component in decoded.split(separator: "/") {
            switch component {
            case ".": continue
            case "..":
                guard parts.count > 1 else { return nil }
                parts.removeLast()
            default:
                parts.append(String(component))
            }
        }
        return parts.first == workspace ? parts.joined(separator: "/") : nil
    }
}

@MainActor
@Observable
final class AppModel {
    // MARK: 文件树与工作区

    var workspaces: [Workspace] = []
    private(set) var folders: Set<String> = []
    private var childPaths: [String: [String]] = [:]
    var texts: [String: String] = [:]

    var expanded: Set<String> {
        didSet { UserDefaults.standard.set(Array(expanded), forKey: Self.expandedKey) }
    }

    var collapsedWorkspaces: Set<String> {
        didSet { UserDefaults.standard.set(Array(collapsedWorkspaces), forKey: Self.collapsedKey) }
    }

    var favorites: [String] = [] {
        didSet { UserDefaults.standard.set(favorites, forKey: Self.favoritesKey) }
    }

    var recent: [String] = [] {
        didSet { UserDefaults.standard.set(recent, forKey: Self.recentKey) }
    }

    /// 文件树定位目标（展开并平滑滚动到该项）。
    var revealTarget: String?

    /// 记录最近一次打开文稿所在的目录，供文件树底栏「新建文件（最后打开处）」使用。
    var lastOpenedFolder: String = ""

    /// 文件树多选模式状态。
    var isSelectingFiles = false
    var selectedFilePaths: Set<String> = []

    // MARK: 标签页与全局界面状态

    var tabs: [BrowserTab] = [] {
        didSet { saveTabs() }
    }

    var selectedID: UUID {
        didSet { saveTabs() }
    }

    var recentlyClosed: [BrowserTab] = []

    /// 设置项
    var previewMode: PreviewMode {
        didSet { UserDefaults.standard.set(previewMode.rawValue, forKey: Self.previewModeKey) }
    }

    var navBehavior: NavButtonBehavior {
        didSet { UserDefaults.standard.set(navBehavior.rawValue, forKey: Self.navBehaviorKey) }
    }

    var alwaysShowTabStripOnWide: Bool {
        didSet { UserDefaults.standard.set(alwaysShowTabStripOnWide, forKey: Self.alwaysShowStripKey) }
    }

    /// 实验：给拖拽排序的标签/卡片挂不挂长按菜单。
    /// 2026-12-12 复测确认「松手时缩成一个点」与菜单无关；开关留着，方便以后系统版本再对比。
    var showsReorderContextMenus: Bool {
        didSet { UserDefaults.standard.set(showsReorderContextMenus, forKey: Self.reorderContextMenusKey) }
    }

    /// 实验：标签页总览用自定义非 Lazy 网格 Layout，对比系统 LazyVGrid 的落位动画。
    /// 2026-12-13 模拟器对照确认「松手缩小消失约 0.5 秒」只发生在 Lazy* 容器，非 Lazy Layout 正常；
    /// 默认开启，关掉可切回 LazyVGrid 对比手感。
    var usesEagerOverviewGrid: Bool {
        didSet { UserDefaults.standard.set(usesEagerOverviewGrid, forKey: Self.eagerOverviewGridKey) }
    }

    /// 界面交互状态
    var quickOpenMode: QuickOpenMode = .files
    var isAddressEditing = false
    var addressQuery = ""
    var addressOriginal = ""

    var showsFileTreeSheet = false {
        didSet {
            if showsFileTreeSheet { dismissKeyboard() }
        }
    }
    var showsOverview = false {
        didSet {
            if showsOverview { dismissKeyboard() }
        }
    }
    var activeSheet: ActiveSheet?
    var renameRequest: RenameRequest?
    /// 删除整个工作区/Git 仓库时的二次确认目标。
    var pendingDeleteWorkspace: String?
    var findRequestID = 0
    var toastMessage: String?

    /// 触发 iPad 宽屏展开侧边栏的递增信号。
    var revealSidebarRequestID = 0
    /// 仅在用户主动打开文稿或 Git 标签页时递增，供浮层侧边栏决定是否自动收回（重命名不会触发）。
    var overlayAutoDismissID = 0

    // MARK: Git 仓库状态

    var gitRepos: [String: GitRepositoryState] = [:]
    var gitSyncInProgress: Set<String> = []

    private static let expandedKey = "v4_expandedFolders"
    private static let collapsedKey = "v4_collapsedWorkspaces"
    private static let tabsKey = "v4_openTabs"
    private static let recentKey = "v4_recentDocuments"
    private static let favoritesKey = "v4_favorites"
    private static let previewModeKey = "v4_previewMode"
    private static let navBehaviorKey = "v4_navBehavior"
    private static let alwaysShowStripKey = "v4_alwaysShowTabStrip"
    private static let reorderContextMenusKey = "v4_reorderContextMenus"
    private static let eagerOverviewGridKey = "v4_eagerOverviewGrid"

    init() {
        let defaults = UserDefaults.standard
        if ProcessInfo.processInfo.arguments.contains("-spikeResetState") {
            for key in [
                Self.expandedKey, Self.collapsedKey, Self.tabsKey, Self.recentKey,
                Self.favoritesKey, Self.previewModeKey, Self.navBehaviorKey, Self.alwaysShowStripKey,
                Self.reorderContextMenusKey, Self.eagerOverviewGridKey,
            ] {
                defaults.removeObject(forKey: key)
            }
        }

        let initialTab = BrowserTab()
        selectedID = initialTab.id
        tabs = [initialTab]
        workspaces = SampleData.workspaces
        expanded = Set(defaults.stringArray(forKey: Self.expandedKey) ?? ["我的小说", "我的小说/资料", "MDMdE", "MDMdE/docs"])
        collapsedWorkspaces = Set(defaults.stringArray(forKey: Self.collapsedKey) ?? [])
        previewMode = defaults.string(forKey: Self.previewModeKey).flatMap(PreviewMode.init(rawValue:)) ?? .inPlace
        navBehavior = defaults.string(forKey: Self.navBehaviorKey).flatMap(NavButtonBehavior.init(rawValue:)) ?? .parentPath
        alwaysShowTabStripOnWide = defaults.object(forKey: Self.alwaysShowStripKey) as? Bool ?? false
        showsReorderContextMenus = defaults.object(forKey: Self.reorderContextMenusKey) as? Bool ?? true
        usesEagerOverviewGrid = defaults.object(forKey: Self.eagerOverviewGridKey) as? Bool ?? true

        for workspace in workspaces {
            folders.insert(workspace.name)
        }
        for (path, text) in SampleData.files {
            insertPath(path, isFolder: false)
            texts[path] = text
        }

        favorites = (defaults.stringArray(forKey: Self.favoritesKey) ?? SampleData.initialFavorites)
            .filter { texts[$0] != nil || folders.contains($0) }
        recent = (defaults.stringArray(forKey: Self.recentKey) ?? SampleData.initialRecent)
            .filter { texts[$0] != nil }
        lastOpenedFolder = recent.first.map(Paths.parent) ?? (workspaces.first?.name ?? "")

        restoreTabs()

        gitRepos = SampleGitData.makeInitialRepos(files: texts)
    }

    // MARK: 当前标签页派生属性

    var defaultWorkspace: String { workspaces.first?.name ?? "" }
    var currentIndex: Int { tabs.firstIndex { $0.id == selectedID } ?? 0 }
    var currentTab: BrowserTab { tabs.indices.contains(currentIndex) ? tabs[currentIndex] : BrowserTab() }
    var currentPage: TabPage { currentTab.currentPage }
    var currentDocument: String? { currentPage.documentPath }
    var currentDisplay: DocDisplay { currentTab.display }

    var gitWorkspaces: [Workspace] {
        workspaces.filter { $0.kind == .git }
    }

    func workspaces(of kind: WorkspaceKind) -> [Workspace] {
        workspaces.filter { $0.kind == kind }
    }

    func isLocationSectionExpanded(_ kind: WorkspaceKind) -> Bool {
        !collapsedWorkspaces.contains("loc:\(kind.rawValue)")
    }

    func setLocationSectionExpanded(_ kind: WorkspaceKind, _ isExpanded: Bool) {
        let key = "loc:\(kind.rawValue)"
        if isExpanded { collapsedWorkspaces.remove(key) } else { collapsedWorkspaces.insert(key) }
    }

    /// 新建文稿/文件夹的默认落点：优先最后打开文稿所在目录，其次当前文稿目录，否则首个工作区。
    var targetFolderForNewItem: String {
        if let doc = currentDocument {
            let folder = Paths.parent(of: doc)
            if folders.contains(folder) { return folder }
        }
        if !lastOpenedFolder.isEmpty && folders.contains(lastOpenedFolder) {
            return lastOpenedFolder
        }
        return defaultWorkspace
    }

    var currentAddressDisplayText: String {
        switch currentPage {
        case .startPage:
            return ""
        case .document(let path):
            return Paths.relative(path)
        case .git(let repo, let section, let filterPath):
            if let filterPath, !filterPath.isEmpty {
                return "\(repo) · 时间线：\(Paths.name(of: filterPath))"
            }
            let branch = gitRepos[repo]?.currentBranch ?? "main"
            return "\(repo) (\(branch)) · \(section.rawValue)"
        case .diff(let repo, let title, _, _, _, _):
            return "\(repo) · 差异：\(title)"
        }
    }

    /// 地址栏点击进入编辑态时的预填内容（文稿页填完整工作区相对路径，起始页留空）。
    var currentEditableAddress: String {
        switch currentPage {
        case .document(let path):
            return path
        case .git(let repo, _, let filterPath):
            if let filterPath, !filterPath.isEmpty { return "\(repo)/\(filterPath)" }
            return repo
        case .diff(let repo, _, let path, _, _, _):
            return path.hasPrefix(repo + "/") ? path : "\(repo)/\(path)"
        case .startPage:
            return ""
        }
    }

    /// 主动收起当前软键盘（用于切换/新建/关闭标签页、打开总览、呼出文件树或切到预览时）。
    func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    // MARK: Toast 轻提示

    func showToast(_ message: String) {
        withAnimation(.snappy(duration: 0.22)) {
            toastMessage = message
        }
        let expected = message
        Task {
            try? await Task.sleep(for: .seconds(2.1))
            if toastMessage == expected {
                withAnimation(.easeOut(duration: 0.22)) {
                    toastMessage = nil
                }
            }
        }
    }

    // MARK: 文件树查询与展开

    func isFolder(_ path: String) -> Bool { folders.contains(path) }

    func isRootWorkspace(_ path: String) -> Bool {
        workspaces.contains { $0.name == path }
    }

    func workspaceKind(for path: String) -> WorkspaceKind? {
        let ws = Paths.workspace(of: path)
        return workspaces.first { $0.name == ws }?.kind
    }

    func children(of folder: String) -> [String] {
        (childPaths[folder] ?? []).sorted { a, b in
            let aIsFolder = folders.contains(a), bIsFolder = folders.contains(b)
            if aIsFolder != bIsFolder { return aIsFolder }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    var allDocuments: [String] {
        texts.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var allFoldersSorted: [String] {
        folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func setExpanded(_ folder: String, _ isExpanded: Bool) {
        if isExpanded { expanded.insert(folder) } else { expanded.remove(folder) }
    }

    func isWorkspaceExpanded(_ workspace: String) -> Bool {
        !collapsedWorkspaces.contains(workspace)
    }

    func setWorkspaceExpanded(_ workspace: String, _ isExpanded: Bool) {
        if isExpanded { collapsedWorkspaces.remove(workspace) } else { collapsedWorkspaces.insert(workspace) }
    }

    func gitBadge(for path: String) -> GitFileStatus? {
        let ws = Paths.workspace(of: path)
        guard let repo = gitRepos[ws] else { return nil }
        let rel = Paths.relative(path)
        if let direct = repo.status(forRelativePath: rel) {
            return direct
        }
        if isFolder(path) {
            let prefix = path == ws ? "" : rel + "/"
            if repo.changes.contains(where: { prefix.isEmpty || $0.relativePath.hasPrefix(prefix) }) {
                return .modified
            }
        }
        return nil
    }

    func isFavorite(_ path: String) -> Bool {
        favorites.contains(path)
    }

    func toggleFavorite(_ path: String) {
        if let idx = favorites.firstIndex(of: path) {
            favorites.remove(at: idx)
            showToast("已取消收藏")
        } else {
            favorites.insert(path, at: 0)
            showToast("已加入收藏")
        }
    }

    /// 展开所有父目录并定位文件树到指定路径（窄屏弹浮层，宽屏展开侧边栏）。
    func revealInFileTree(_ path: String, isRegularWidth: Bool) {
        let ws = Paths.workspace(of: path)
        if let kind = workspaces.first(where: { $0.name == ws })?.kind {
            setLocationSectionExpanded(kind, true)
        }
        var next = expanded
        if !ws.isEmpty { next.insert(ws) }
        for ancestor in Paths.ancestors(of: path) { next.insert(ancestor) }
        if folders.contains(path) { next.insert(path) }
        if next != expanded { expanded = next }
        revealTarget = path

        if isRegularWidth {
            revealSidebarRequestID += 1
        } else {
            showsFileTreeSheet = true
        }
    }

    // MARK: 地址栏路径解析（修复「输入路径进入文档不可用」）

    /// 将用户输入解析为精确文稿路径或文件夹路径：
    /// 1) 去除首尾空白、前导 `/`、`./`、`~/` 与重复斜杠；
    /// 2) 依次尝试：相对当前文稿目录（支持 `..`）、相对当前工作区、完整工作区路径、跨工作区后缀唯一匹配；
    /// 3) 自动补全 `.md` 扩展名与大小写不敏感兜底。
    func resolvePath(_ raw: String) -> PathResolution {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("~/") { cleaned.removeFirst(2) }
        while cleaned.hasPrefix("./") { cleaned.removeFirst(2) }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        while cleaned.contains("//") { cleaned = cleaned.replacingOccurrences(of: "//", with: "/") }
        guard !cleaned.isEmpty else { return .notFound }

        var candidates: [String] = []
        if let doc = currentDocument, let relResolved = Paths.resolve(cleaned, from: doc) {
            candidates.append(relResolved)
        }
        if let doc = currentDocument {
            let ws = Paths.workspace(of: doc)
            if !ws.isEmpty { candidates.append("\(ws)/\(cleaned)") }
        }
        if !lastOpenedFolder.isEmpty {
            let ws = Paths.workspace(of: lastOpenedFolder)
            if !ws.isEmpty { candidates.append("\(ws)/\(cleaned)") }
        }
        candidates.append(cleaned)
        for ws in workspaces {
            candidates.append("\(ws.name)/\(cleaned)")
        }

        // 1. 精确匹配（含自动补 .md）
        for candidate in candidates {
            if texts[candidate] != nil { return .document(candidate) }
            if !candidate.hasSuffix(".md"), texts[candidate + ".md"] != nil {
                return .document(candidate + ".md")
            }
            if folders.contains(candidate) { return .folder(candidate) }
        }

        // 2. 大小写不敏感精确匹配
        let lowerCandidates = candidates.map { $0.lowercased() }
        for lc in lowerCandidates {
            if let matchedDoc = texts.keys.first(where: {
                let k = $0.lowercased()
                return k == lc || (!lc.hasSuffix(".md") && k == lc + ".md")
            }) {
                return .document(matchedDoc)
            }
            if let matchedFolder = folders.first(where: { $0.lowercased() == lc }) {
                return .folder(matchedFolder)
            }
        }

        // 3. 跨工作区后缀路径匹配（如在欢迎页直接输入 `docs/scope.md` 或 `地图/北平.md`）
        let suffixNeedle = "/" + cleaned.lowercased()
        let suffixNeedleMd = cleaned.lowercased().hasSuffix(".md") ? suffixNeedle : suffixNeedle + ".md"
        let docMatches = allDocuments.filter {
            let low = $0.lowercased()
            return low.hasSuffix(suffixNeedle) || low.hasSuffix(suffixNeedleMd)
        }
        if let first = docMatches.first {
            return .document(first)
        }
        let folderMatches = allFoldersSorted.filter { $0.lowercased().hasSuffix(suffixNeedle) }
        if let first = folderMatches.first {
            return .folder(first)
        }

        return .notFound
    }

    /// 当用户输入了一个不存在但像有效路径的 `.md` 路径时，给出可一键新建的规范路径。
    func suggestedNewDocumentPath(from raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("/") || cleaned.hasPrefix("./") {
            cleaned = cleaned.hasPrefix("./") ? String(cleaned.dropFirst(2)) : String(cleaned.dropFirst())
        }
        guard !cleaned.isEmpty, cleaned.contains("/") || cleaned.hasSuffix(".md") else { return nil }
        guard resolvePath(cleaned) == .notFound else { return nil }
        let finalName = cleaned.hasSuffix(".md") ? cleaned : cleaned + ".md"
        let firstSeg = Paths.workspace(of: finalName)
        if workspaces.contains(where: { $0.name == firstSeg }) {
            return finalName
        }
        let baseWS = currentDocument.map(Paths.workspace(of:)) ?? defaultWorkspace
        guard !baseWS.isEmpty else { return nil }
        return "\(baseWS)/\(finalName)"
    }

    /// 地址栏回车提交：优先路径直达（文稿直接打开，文件夹在文件树定位展开），未命中再取当前模式首条搜索结果。
    @discardableResult
    func submitAddress(_ raw: String, isRegularWidth: Bool) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            endAddressEditing()
            return false
        }

        // `%` 强制走正文全局搜索
        if !trimmed.hasPrefix("%") {
            switch resolvePath(trimmed) {
            case .document(let path):
                endAddressEditing()
                openDocument(path)
                return true
            case .folder(let folder):
                endAddressEditing()
                revealInFileTree(folder, isRegularWidth: isRegularWidth)
                return true
            case .notFound:
                break
            }
        }

        if trimmed.hasPrefix("%") || quickOpenMode == .text {
            let needle = trimmed.hasPrefix("%") ? String(trimmed.dropFirst()) : trimmed
            if let hit = searchText(needle).first {
                endAddressEditing()
                openDocument(hit.path)
                return true
            }
        } else if let first = searchFiles(trimmed).first {
            endAddressEditing()
            openDocument(first)
            return true
        }
        return false
    }

    func beginAddressEditing(mode: QuickOpenMode? = nil) {
        if let mode { quickOpenMode = mode }
        let editable = currentEditableAddress
        addressOriginal = editable
        addressQuery = editable
        withAnimation(.easeInOut(duration: 0.22)) {
            isAddressEditing = true
        }
    }

    func endAddressEditing() {
        guard isAddressEditing else { return }
        dismissKeyboard()
        withAnimation(.easeInOut(duration: 0.2)) {
            isAddressEditing = false
            addressQuery = ""
            addressOriginal = ""
        }
    }

    // MARK: 搜索与全局替换

    func searchFiles(_ query: String) -> [String] {
        let needle = query.lowercased().filter { !$0.isWhitespace }
        guard !needle.isEmpty else { return [] }
        let scored: [(String, Int)] = allDocuments.compactMap { path in
            if let score = Self.fuzzyScore(needle, in: Paths.name(of: path).lowercased()) {
                return (path, score)
            }
            if let score = Self.fuzzyScore(needle, in: path.lowercased()) {
                return (path, score + 1000)
            }
            return nil
        }
        return scored.sorted { $0.1 < $1.1 }.map(\.0)
    }

    func searchText(_ query: String) -> [TextHit] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return [] }
        var hits: [TextHit] = []
        for path in allDocuments {
            let lines = (texts[path] ?? "").split(separator: "\n", omittingEmptySubsequences: false)
            for (index, line) in lines.enumerated() where line.localizedCaseInsensitiveContains(needle) {
                hits.append(TextHit(path: path, lineNumber: index + 1, line: String(line)))
            }
        }
        return hits
    }

    func replaceAllOccurrences(of needle: String, with replacement: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var total = 0
        for path in allDocuments {
            guard let text = texts[path], text.localizedCaseInsensitiveContains(needle) else { continue }
            let count = text.components(separatedBy: needle).count - 1
            let updated = text.replacingOccurrences(of: needle, with: replacement, options: .caseInsensitive)
            if updated != text {
                updateDocumentText(path: path, newText: updated)
                total += max(count, 1)
            }
        }
        showToast("已全局替换 \(total) 处")
        return total
    }

    // MARK: `<` 与 `>` 三种可配置导航行为

    var canTapBack: Bool {
        switch navBehavior {
        case .parentPath:
            return currentDocument != nil
        case .previousFile:
            return currentTab.canGoBackInHistory
        case .switchTab:
            return currentIndex > 0
        }
    }

    /// 当处于「切换标签页」模式且在最右标签时，`>` 变形为 `+`（新建标签页）。
    var forwardActsAsNewTab: Bool {
        navBehavior == .switchTab && currentIndex >= tabs.count - 1
    }

    var canTapForward: Bool {
        switch navBehavior {
        case .parentPath:
            return !currentTab.pathForwardStack.isEmpty
        case .previousFile:
            return currentTab.canGoForwardInHistory
        case .switchTab:
            return true // 要么右切，要么变 `+` 新建标签页
        }
    }

    func tapBack(isRegularWidth: Bool) {
        dismissKeyboard()
        switch navBehavior {
        case .parentPath:
            guard let doc = currentDocument else { return }
            let parent = Paths.parent(of: doc)
            if tabs.indices.contains(currentIndex) {
                tabs[currentIndex].pathForwardStack.append(doc)
            }
            revealInFileTree(parent.isEmpty ? doc : parent, isRegularWidth: isRegularWidth)
        case .previousFile:
            guard tabs.indices.contains(currentIndex), tabs[currentIndex].canGoBackInHistory else { return }
            withAnimation(.snappy(duration: 0.2)) {
                tabs[currentIndex].historyIndex -= 1
            }
        case .switchTab:
            guard currentIndex > 0 else { return }
            withAnimation(.snappy(duration: 0.2)) {
                selectedID = tabs[currentIndex - 1].id
            }
        }
    }

    func tapForward(isRegularWidth: Bool) {
        dismissKeyboard()
        switch navBehavior {
        case .parentPath:
            guard tabs.indices.contains(currentIndex),
                  let nextDoc = tabs[currentIndex].pathForwardStack.popLast() else { return }
            if texts[nextDoc] != nil {
                openDocument(nextDoc)
            } else if folders.contains(nextDoc) {
                revealInFileTree(nextDoc, isRegularWidth: isRegularWidth)
            }
        case .previousFile:
            guard tabs.indices.contains(currentIndex), tabs[currentIndex].canGoForwardInHistory else { return }
            withAnimation(.snappy(duration: 0.2)) {
                tabs[currentIndex].historyIndex += 1
            }
        case .switchTab:
            if currentIndex + 1 < tabs.count {
                withAnimation(.snappy(duration: 0.2)) {
                    selectedID = tabs[currentIndex + 1].id
                }
            } else {
                withAnimation(.snappy(duration: 0.22)) {
                    newTab()
                }
            }
        }
    }

    func upLevelsForCurrentDocument() -> [UpLevel] {
        guard let doc = currentDocument else { return [] }
        return Paths.ancestors(of: doc).map { UpLevel(title: Paths.name(of: $0), folder: $0) }
    }

    func backHistoryEntries() -> [(index: Int, page: TabPage)] {
        let tab = currentTab
        guard tab.historyIndex > 0 else { return [] }
        return (0..<tab.historyIndex).reversed().map { ($0, tab.history[$0]) }
    }

    func forwardHistoryEntries() -> [(index: Int, page: TabPage)] {
        let tab = currentTab
        guard tab.historyIndex + 1 < tab.history.count else { return [] }
        return ((tab.historyIndex + 1)..<tab.history.count).map { ($0, tab.history[$0]) }
    }

    func jumpToHistory(index: Int) {
        guard tabs.indices.contains(currentIndex),
              tabs[currentIndex].history.indices.contains(index) else { return }
        dismissKeyboard()
        withAnimation(.snappy(duration: 0.2)) {
            tabs[currentIndex].historyIndex = index
        }
    }

    // MARK: 边缘侧滑「返回来时路」（不受 < > 按钮模式设置影响）

    /// 是否存在可沿「来时路」返回的上一站：
    /// 1) 当前标签页历史栈有上一页；
    /// 2) 否则若是通过链接/新标签打开且来源标签页仍在，返回来源标签页；
    /// 3) 否则若当前停在非起始页（例如重开 App 恢复的孤立文稿），退回起始页。
    var canGoBackAlongTrail: Bool {
        if isAddressEditing { return true }
        if currentTab.canGoBackInHistory { return true }
        if let opener = currentTab.openerID, tabs.contains(where: { $0.id == opener }) { return true }
        return currentPage != .startPage
    }

    /// 供左边缘跟手拖拽时在底层露出的「来时路」预览页。
    var previousTrailPage: TabPage? {
        if currentTab.canGoBackInHistory {
            return currentTab.history[currentTab.historyIndex - 1]
        }
        if let opener = currentTab.openerID, let openerTab = tabs.first(where: { $0.id == opener }) {
            return openerTab.currentPage
        }
        if currentPage != .startPage {
            return .startPage
        }
        return nil
    }

    var nextTrailPage: TabPage? {
        guard currentTab.canGoForwardInHistory else { return nil }
        return currentTab.history[currentTab.historyIndex + 1]
    }

    /// 无论 < > 按钮设为何种模式，边缘返回始终沿来时路后退一步。
    func goBackAlongTrail() {
        dismissKeyboard()
        if isAddressEditing {
            endAddressEditing()
            return
        }
        if tabs.indices.contains(currentIndex), tabs[currentIndex].canGoBackInHistory {
            tabs[currentIndex].historyIndex -= 1
            return
        }
        if let opener = currentTab.openerID, tabs.contains(where: { $0.id == opener }) {
            selectedID = opener
            return
        }
        if tabs.indices.contains(currentIndex), currentPage != .startPage {
            tabs[currentIndex].history.insert(.startPage, at: 0)
            tabs[currentIndex].historyIndex = 0
        }
    }

    /// 右边缘侧滑沿来时路前进一步（若存在前进历史）。
    func goForwardAlongTrail() {
        guard tabs.indices.contains(currentIndex), tabs[currentIndex].canGoForwardInHistory else { return }
        dismissKeyboard()
        tabs[currentIndex].historyIndex += 1
    }

    // MARK: 标签页生命周期（始终保持 ≥ 1 个标签页）

    func selectTab(_ id: UUID) {
        guard id != selectedID, tabs.contains(where: { $0.id == id }) else { return }
        dismissKeyboard()
        endAddressEditing()
        withAnimation(.snappy(duration: 0.22)) {
            selectedID = id
        }
    }

    func selectAdjacentTab(delta: Int) {
        guard tabs.count > 1 else { return }
        let next = (currentIndex + delta + tabs.count) % tabs.count
        selectTab(tabs[next].id)
    }

    func newTab(page: TabPage = .startPage, display: DocDisplay = .edit, openerID: UUID? = nil) {
        dismissKeyboard()
        endAddressEditing()
        var tab = BrowserTab(history: [page], historyIndex: 0, display: display, openerID: openerID)
        if page == .startPage {
            tab.history = [.startPage]
        }
        let insertAt = min(currentIndex + 1, tabs.count)
        tabs.insert(tab, at: insertAt)
        selectedID = tab.id
    }

    func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        dismissKeyboard()
        let closing = tabs[index]
        recordClosed(closing)

        // 若这是最后一个标签页：按 A1 重置为一个干净的「斟酌」起始页标签
        if tabs.count == 1 {
            let fresh = BrowserTab()
            tabs = [fresh]
            selectedID = fresh.id
            return
        }

        tabs.remove(at: index)
        guard closing.id == selectedID else { return }
        if let opener = closing.openerID, tabs.contains(where: { $0.id == opener }) {
            selectedID = opener
        } else {
            selectedID = tabs[min(index, tabs.count - 1)].id
        }
    }

    func closeCurrentTab() {
        closeTab(selectedID)
    }

    func closeOtherTabs(except keepID: UUID) {
        guard let kept = tabs.first(where: { $0.id == keepID }) else { return }
        for tab in tabs where tab.id != keepID { recordClosed(tab) }
        tabs = [kept]
        selectedID = kept.id
    }

    func closeAllTabs() {
        dismissKeyboard()
        for tab in tabs.reversed() { recordClosed(tab) }
        let fresh = BrowserTab()
        tabs = [fresh]
        selectedID = fresh.id
    }

    func reopenClosedTab(_ id: UUID) {
        guard let index = recentlyClosed.firstIndex(where: { $0.id == id }) else { return }
        dismissKeyboard()
        let restored = recentlyClosed.remove(at: index)
        if let path = restored.documentPath, let existing = tab(showingDocument: path) {
            selectTab(existing.id)
            return
        }
        var copy = restored
        copy.id = UUID()
        if let path = copy.documentPath, texts[path] == nil {
            copy = BrowserTab()
        }
        let insertAt = min(currentIndex + 1, tabs.count)
        tabs.insert(copy, at: insertAt)
        selectedID = copy.id
    }

    func reorderTabs(sources: [UUID], before targetID: UUID?) {
        guard !sources.isEmpty else { return }
        let sourceSet = Set(sources)
        let moving = tabs.filter { sourceSet.contains($0.id) }
        var remaining = tabs.filter { !sourceSet.contains($0.id) }
        if let targetID, let dest = remaining.firstIndex(where: { $0.id == targetID }) {
            remaining.insert(contentsOf: moving, at: dest)
        } else {
            remaining.append(contentsOf: moving)
        }
        tabs = remaining
    }

    // MARK: 打开文稿 / Git / 时间线 / 预览

    func openDocument(_ path: String, display: DocDisplay = .edit, inNewTab: Bool = false) {
        guard texts[path] != nil else { return }
        showsFileTreeSheet = false
        overlayAutoDismissID += 1
        lastOpenedFolder = Paths.parent(of: path)
        noteRecent(path)

        if !inNewTab, let other = tab(showingDocument: path), other.id != selectedID {
            selectTab(other.id)
            if display != .edit, let idx = tabs.firstIndex(where: { $0.id == other.id }) {
                tabs[idx].display = display
            }
            return
        }

        if inNewTab {
            if let existing = tab(showingDocument: path) {
                selectTab(existing.id)
                if let idx = tabs.firstIndex(where: { $0.id == existing.id }) {
                    tabs[idx].display = display
                }
            } else {
                withAnimation(.snappy(duration: 0.22)) {
                    newTab(page: .document(path), display: display, openerID: selectedID)
                }
            }
            return
        }

        withAnimation(.snappy(duration: 0.22)) {
            if tabs.indices.contains(currentIndex) {
                tabs[currentIndex].navigate(to: .document(path))
                tabs[currentIndex].display = display
                tabs[currentIndex].pathForwardStack.removeAll()
            }
        }
    }

    func openLink(_ path: String) {
        guard texts[path] != nil else {
            showToast("目标文稿不存在：\(Paths.name(of: path))")
            return
        }
        openDocument(path, display: currentDisplay, inNewTab: true)
    }

    /// 打开指定仓库的 Git 独立标签页（同一仓库去重，已打开则切过去并更新目标子分区/时间线筛选）。
    func openGitTab(repo: String, section: GitSection = .changes, filterPath: String? = nil) {
        guard gitRepos[repo] != nil else {
            showToast("「\(repo)」不是 Git 仓库")
            return
        }
        showsFileTreeSheet = false
        overlayAutoDismissID += 1
        let targetPage = TabPage.git(repo: repo, section: section, filterPath: filterPath)

        if let existingIdx = tabs.firstIndex(where: {
            if case .git(let r, _, _) = $0.currentPage { return r == repo }
            return false
        }) {
            tabs[existingIdx].navigate(to: targetPage)
            selectTab(tabs[existingIdx].id)
            return
        }

        withAnimation(.snappy(duration: 0.22)) {
            if currentPage == .startPage && tabs.indices.contains(currentIndex) {
                tabs[currentIndex].navigate(to: targetPage)
            } else {
                newTab(page: targetPage, openerID: selectedID)
            }
        }
    }

    /// 打开某个文件或文件夹的 Git 时间线。
    func openTimeline(for path: String) {
        let ws = Paths.workspace(of: path)
        guard gitRepos[ws] != nil else {
            showToast("「\(ws)」未启用 Git，暂无时间线记录")
            return
        }
        let rel = path == ws ? nil : Paths.relative(path)
        openGitTab(repo: ws, section: .history, filterPath: rel)
    }

    /// 在新标签页打开差异视图。
    func openDiffTab(repo: String, title: String, path: String, oldText: String, newText: String, subtitle: String) {
        let page = TabPage.diff(repo: repo, title: title, path: path, oldText: oldText, newText: newText, subtitle: subtitle)
        withAnimation(.snappy(duration: 0.22)) {
            newTab(page: page, openerID: selectedID)
        }
    }

    // MARK: 预览切换

    func tapPreview(regularWidth: Bool) {
        guard currentDocument != nil, tabs.indices.contains(currentIndex) else { return }
        withAnimation(.snappy(duration: 0.22)) {
            if tabs[currentIndex].display != .edit {
                tabs[currentIndex].display = .edit
            } else {
                showPreview(previewMode, regularWidth: regularWidth)
            }
        }
    }

    func showPreview(_ mode: PreviewMode, regularWidth: Bool) {
        guard let doc = currentDocument, tabs.indices.contains(currentIndex) else { return }
        if mode != .split { dismissKeyboard() }
        withAnimation(.snappy(duration: 0.22)) {
            switch mode {
            case .inPlace:
                tabs[currentIndex].display = .preview
            case .split:
                tabs[currentIndex].display = regularWidth ? .split : .preview
            case .newTab:
                newTab(page: .document(doc), display: .preview, openerID: selectedID)
            }
        }
    }

    // MARK: 文稿编辑与 Git 联动

    func updateDocumentText(path: String, newText: String) {
        let oldText = texts[path] ?? ""
        guard oldText != newText else { return }
        texts[path] = newText

        let ws = Paths.workspace(of: path)
        guard var repo = gitRepos[ws] else { return }
        let rel = Paths.relative(path)
        if let idx = repo.changes.firstIndex(where: { $0.relativePath == rel && !$0.staged }) {
            repo.changes[idx].modifiedText = newText
        } else {
            let baseline = repo.changes.first(where: { $0.relativePath == rel })?.originalText ?? oldText
            repo.changes.insert(
                GitFileChange(
                    relativePath: rel,
                    status: .modified,
                    staged: false,
                    originalText: baseline,
                    modifiedText: newText
                ),
                at: 0
            )
        }
        gitRepos[ws] = repo
    }

    // MARK: 文件与文件夹 CRUD

    @discardableResult
    func createDocument(in folder: String? = nil, named customName: String? = nil) -> String? {
        let targetFolder = (folder?.isEmpty == false ? folder! : targetFolderForNewItem)
        guard !targetFolder.isEmpty else { return nil }
        let path: String
        if let customName, !customName.isEmpty {
            let fileName = customName.hasSuffix(".md") ? customName : customName + ".md"
            path = "\(targetFolder)/\(fileName)"
        } else {
            path = uniquePath(in: targetFolder, base: "未命名", suffix: ".md")
        }
        let title = Paths.name(of: path).replacingOccurrences(of: ".md", with: "")
        let initialBody = "# \(title)\n\n"
        insertPath(path, isFolder: false)
        texts[path] = initialBody
        setExpanded(targetFolder, true)
        trackUntrackedInGitIfNeeded(path: path, content: initialBody)
        openDocument(path)
        showToast("已新建「\(Paths.name(of: path))」")
        return path
    }

    func createDocumentAtFullPath(_ fullPath: String) {
        let parent = Paths.parent(of: fullPath)
        let name = Paths.name(of: fullPath)
        if !parent.isEmpty { insertPath(parent, isFolder: true) }
        _ = createDocument(in: parent, named: name)
    }

    @discardableResult
    func createFolder(in folder: String? = nil, named customName: String? = nil) -> String? {
        let targetFolder = (folder?.isEmpty == false ? folder! : targetFolderForNewItem)
        guard !targetFolder.isEmpty else { return nil }
        let path: String
        if let customName, !customName.isEmpty {
            path = "\(targetFolder)/\(customName)"
        } else {
            path = uniquePath(in: targetFolder, base: "新建文件夹", suffix: "")
        }
        insertPath(path, isFolder: true)
        setExpanded(targetFolder, true)
        setExpanded(path, true)
        revealTarget = path
        showToast("已新建文件夹「\(Paths.name(of: path))」")
        return path
    }

    func rename(path: String, to newNameRaw: String) {
        let newName = newNameRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, !newName.contains("/") else { return }

        // 支持重命名根工作区 / Git 仓库
        if isRootWorkspace(path) {
            guard newName != path else { return }
            guard !workspaces.contains(where: { $0.name == newName }) else {
                showToast("同名工作区或仓库已存在")
                return
            }
            renameRootWorkspace(from: path, to: newName)
            showToast("已重命名为「\(newName)」")
            return
        }

        let parent = Paths.parent(of: path)
        guard !parent.isEmpty else { return }
        let destination = "\(parent)/\(newName)"
        guard destination != path else { return }
        guard texts[destination] == nil && !folders.contains(destination) else {
            showToast("同名项已存在")
            return
        }

        if isFolder(path) {
            moveSubtree(from: path, to: destination)
        } else {
            moveSingleFile(from: path, to: destination)
        }
        showToast("已重命名为「\(newName)」")
    }

    func duplicate(path: String) {
        let parent = Paths.parent(of: path)
        guard !parent.isEmpty else { return }
        if isFolder(path) {
            let base = Paths.name(of: path) + " 副本"
            let dest = uniquePath(in: parent, base: base, suffix: "")
            copySubtree(from: path, to: dest)
            revealTarget = dest
            showToast("已复制文件夹")
        } else {
            let rawName = Paths.name(of: path)
            let isMd = rawName.hasSuffix(".md")
            let base = (isMd ? String(rawName.dropLast(3)) : rawName) + " 副本"
            let dest = uniquePath(in: parent, base: base, suffix: isMd ? ".md" : "")
            insertPath(dest, isFolder: false)
            texts[dest] = texts[path] ?? ""
            trackUntrackedInGitIfNeeded(path: dest, content: texts[dest] ?? "")
            revealTarget = dest
            showToast("已复制「\(Paths.name(of: dest))」")
        }
    }

    func move(paths: [String], toFolder destinationFolder: String) {
        guard folders.contains(destinationFolder) else { return }
        var moved = 0
        for path in paths {
            guard !isRootWorkspace(path) else { continue }
            guard destinationFolder != path, !destinationFolder.hasPrefix(path + "/") else { continue }
            let name = Paths.name(of: path)
            let dest = "\(destinationFolder)/\(name)"
            guard dest != path, texts[dest] == nil, !folders.contains(dest) else { continue }
            if isFolder(path) {
                moveSubtree(from: path, to: dest)
            } else {
                moveSingleFile(from: path, to: dest)
            }
            moved += 1
        }
        setExpanded(destinationFolder, true)
        if moved > 0 { showToast("已移动 \(moved) 项到「\(Paths.name(of: destinationFolder))」") }
    }

    func copy(paths: [String], toFolder destinationFolder: String) {
        guard folders.contains(destinationFolder) else { return }
        var copied = 0
        for path in paths {
            guard !isRootWorkspace(path) else { continue }
            let rawName = Paths.name(of: path)
            if isFolder(path) {
                let dest = uniquePath(in: destinationFolder, base: rawName, suffix: "")
                copySubtree(from: path, to: dest)
            } else {
                let isMd = rawName.hasSuffix(".md")
                let base = isMd ? String(rawName.dropLast(3)) : rawName
                let dest = uniquePath(in: destinationFolder, base: base, suffix: isMd ? ".md" : "")
                insertPath(dest, isFolder: false)
                texts[dest] = texts[path] ?? ""
                trackUntrackedInGitIfNeeded(path: dest, content: texts[dest] ?? "")
            }
            copied += 1
        }
        setExpanded(destinationFolder, true)
        if copied > 0 { showToast("已拷贝 \(copied) 项到「\(Paths.name(of: destinationFolder))」") }
    }

    func delete(paths: [String]) {
        var removedCount = 0
        for path in paths {
            if isRootWorkspace(path) {
                deleteWorkspace(named: path, silent: true)
                removedCount += 1
                continue
            }
            if isFolder(path) {
                let descendantDocs = texts.keys.filter { $0.hasPrefix(path + "/") }
                for doc in descendantDocs { removeSingleFile(doc) }
                let descendantFolders = folders.filter { $0 == path || $0.hasPrefix(path + "/") }
                for f in descendantFolders {
                    folders.remove(f)
                    childPaths.removeValue(forKey: f)
                    expanded.remove(f)
                }
                let parent = Paths.parent(of: path)
                childPaths[parent]?.removeAll { $0 == path }
                favorites.removeAll { $0 == path || $0.hasPrefix(path + "/") }
                removedCount += 1
            } else if texts[path] != nil {
                removeSingleFile(path)
                removedCount += 1
            }
        }
        selectedFilePaths.subtract(paths)
        if removedCount > 0 { showToast("已删除 \(removedCount) 项") }
    }

    /// 删除单个工作区或 Git 仓库，并同步清理其全部文稿、收藏、最近记录与打开的标签页。
    func deleteWorkspace(named name: String, silent: Bool = false) {
        let wasGit = workspaces.first(where: { $0.name == name })?.kind == .git
        workspaces.removeAll { $0.name == name }
        gitRepos.removeValue(forKey: name)
        gitSyncInProgress.remove(name)

        let prefix = name + "/"
        let docs = texts.keys.filter { $0.hasPrefix(prefix) }
        for doc in docs { texts.removeValue(forKey: doc) }

        let subFolders = folders.filter { $0 == name || $0.hasPrefix(prefix) }
        for f in subFolders {
            folders.remove(f)
            childPaths.removeValue(forKey: f)
            expanded.remove(f)
        }
        favorites.removeAll { $0 == name || $0.hasPrefix(prefix) }
        recent.removeAll { $0.hasPrefix(prefix) }
        selectedFilePaths = selectedFilePaths.filter { $0 != name && !$0.hasPrefix(prefix) }

        if lastOpenedFolder == name || lastOpenedFolder.hasPrefix(prefix) {
            lastOpenedFolder = defaultWorkspace
        }

        // 清理打开着该仓库文稿、Git 页或差异页的标签页
        for idx in tabs.indices {
            let page = tabs[idx].currentPage
            let belongsToDeleted: Bool = switch page {
            case .startPage: false
            case .document(let p): p.hasPrefix(prefix)
            case .git(let repo, _, _): repo == name
            case .diff(let repo, _, _, _, _, _): repo == name
            }
            if belongsToDeleted {
                tabs[idx].history.removeAll { entry in
                    switch entry {
                    case .startPage: return false
                    case .document(let p): return p.hasPrefix(prefix)
                    case .git(let repo, _, _): return repo == name
                    case .diff(let repo, _, _, _, _, _): return repo == name
                    }
                }
                if tabs[idx].history.isEmpty { tabs[idx].history = [.startPage] }
                tabs[idx].historyIndex = max(0, tabs[idx].history.count - 1)
            }
        }
        recentlyClosed.removeAll { tab in
            switch tab.currentPage {
            case .startPage: return false
            case .document(let p): return p.hasPrefix(prefix)
            case .git(let repo, _, _): return repo == name
            case .diff(let repo, _, _, _, _, _): return repo == name
            }
        }

        if !silent {
            showToast(wasGit ? "已删除 Git 仓库「\(name)」" : "已移除工作区「\(name)」")
        }
    }

    private func renameRootWorkspace(from oldName: String, to newName: String) {
        guard let idx = workspaces.firstIndex(where: { $0.name == oldName }) else { return }
        let kind = workspaces[idx].kind
        workspaces[idx] = Workspace(name: newName, kind: kind)

        if let repo = gitRepos.removeValue(forKey: oldName) {
            gitRepos[newName] = GitRepositoryState(
                rootFolder: newName,
                currentBranch: repo.currentBranch,
                ahead: repo.ahead,
                behind: repo.behind,
                changes: repo.changes,
                commits: repo.commits,
                branches: repo.branches,
                remotes: repo.remotes,
                tags: repo.tags,
                stashes: repo.stashes,
                sshSigningEnabled: repo.sshSigningEnabled,
                sshKeyFingerprint: repo.sshKeyFingerprint,
                authorName: repo.authorName,
                authorEmail: repo.authorEmail,
                commitMessage: repo.commitMessage,
                amendLastCommit: repo.amendLastCommit
            )
        }

        let oldPrefix = oldName + "/"
        let newPrefix = newName + "/"
        let wasExpanded = expanded.contains(oldName)

        let subDocs = texts.keys.filter { $0.hasPrefix(oldPrefix) }
        let subFolders = folders.filter { $0.hasPrefix(oldPrefix) }.sorted { $0.count < $1.count }

        folders.insert(newName)
        for f in subFolders {
            let newFolder = newPrefix + f.dropFirst(oldPrefix.count)
            insertPath(newFolder, isFolder: true)
            if expanded.contains(f) { expanded.insert(newFolder) }
        }
        for d in subDocs {
            let newDoc = newPrefix + d.dropFirst(oldPrefix.count)
            let content = texts.removeValue(forKey: d) ?? ""
            insertPath(newDoc, isFolder: false)
            texts[newDoc] = content
        }
        for f in subFolders {
            folders.remove(f)
            childPaths.removeValue(forKey: f)
            expanded.remove(f)
        }
        folders.remove(oldName)
        childPaths.removeValue(forKey: oldName)
        expanded.remove(oldName)
        if wasExpanded { expanded.insert(newName) }

        favorites = favorites.map { $0 == oldName ? newName : ($0.hasPrefix(oldPrefix) ? newPrefix + $0.dropFirst(oldPrefix.count) : $0) }
        recent = recent.map { $0.hasPrefix(oldPrefix) ? newPrefix + $0.dropFirst(oldPrefix.count) : $0 }
        if lastOpenedFolder == oldName {
            lastOpenedFolder = newName
        } else if lastOpenedFolder.hasPrefix(oldPrefix) {
            lastOpenedFolder = newPrefix + lastOpenedFolder.dropFirst(oldPrefix.count)
        }

        for tIdx in tabs.indices {
            tabs[tIdx].history = tabs[tIdx].history.map { page in
                switch page {
                case .startPage:
                    return .startPage
                case .document(let p) where p.hasPrefix(oldPrefix):
                    return .document(newPrefix + p.dropFirst(oldPrefix.count))
                case .git(let repo, let sec, let filter) where repo == oldName:
                    return .git(repo: newName, section: sec, filterPath: filter)
                case .diff(let repo, let title, let path, let oldT, let newT, let sub) where repo == oldName:
                    return .diff(repo: newName, title: title, path: path, oldText: oldT, newText: newT, subtitle: sub)
                default:
                    return page
                }
            }
        }
    }

    /// 查找全工作区中引用到某文稿的所有 Markdown 链接（反向链接）。
    func findReferences(to targetPath: String) -> [FileReference] {
        let pattern = try? Regex(#"\]\(([^)\s]+)\)"#)
        var refs: [FileReference] = []
        for source in allDocuments where source != targetPath {
            let lines = (texts[source] ?? "").split(separator: "\n", omittingEmptySubsequences: false)
            for (idx, lineSub) in lines.enumerated() {
                let line = String(lineSub)
                guard let pattern else { continue }
                for match in line.matches(of: pattern) {
                    let link = match.output[1].substring.map(String.init) ?? ""
                    if !link.contains("://"), Paths.resolve(link, from: source) == targetPath {
                        refs.append(FileReference(sourcePath: source, lineNumber: idx + 1, excerpt: line.trimmingCharacters(in: .whitespaces)))
                        break
                    }
                }
            }
        }
        return refs
    }

    // MARK: 欢迎页操作（打开文件夹 / 克隆 Git 仓库）

    func addOpenedFolderWorkspace(name rawName: String, kind: WorkspaceKind) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !workspaces.contains(where: { $0.name == name }) else {
            showToast("工作区名称无效或已存在")
            return
        }
        workspaces.append(Workspace(name: name, kind: kind))
        folders.insert(name)
        let readme = "\(name)/README.md"
        insertPath(readme, isFolder: false)
        texts[readme] = "# \(name)\n\n从「文件」打开的工作区。\n"
        if kind == .git {
            gitRepos[name] = makeFreshGitRepo(name: name, remoteURL: nil, branch: "main", readmeText: texts[readme] ?? "")
        }
        openDocument(readme)
        showToast("已打开工作区「\(name)」")
    }

    func cloneGitRepository(url rawURL: String, folderName rawName: String, branch: String) {
        let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let inferred = url.split(separator: "/").last
            .map(String.init)?
            .replacingOccurrences(of: ".git", with: "") ?? "新仓库"
        let baseName = rawName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? inferred : rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        var name = baseName
        var n = 2
        while workspaces.contains(where: { $0.name == name }) {
            name = "\(baseName)-\(n)"
            n += 1
        }
        workspaces.append(Workspace(name: name, kind: .git))
        folders.insert(name)
        let readme = "\(name)/README.md"
        let body = "# \(name)\n\n从 `\(url.isEmpty ? "https://github.com/example/\(name).git" : url)` 克隆（分支 `\(branch)`）。\n"
        insertPath(readme, isFolder: false)
        texts[readme] = body
        gitRepos[name] = makeFreshGitRepo(
            name: name,
            remoteURL: url.isEmpty ? "https://github.com/example/\(name).git" : url,
            branch: branch.isEmpty ? "main" : branch,
            readmeText: body
        )
        openGitTab(repo: name, section: .changes)
        showToast("已克隆仓库「\(name)」")
    }

    func initializeGitRepository(for workspaceName: String) {
        guard let idx = workspaces.firstIndex(where: { $0.name == workspaceName }) else { return }
        workspaces[idx].kind = .git
        let readme = texts["\(workspaceName)/README.md"] ?? "# \(workspaceName)\n"
        gitRepos[workspaceName] = makeFreshGitRepo(name: workspaceName, remoteURL: nil, branch: "main", readmeText: readme)
        openGitTab(repo: workspaceName, section: .changes)
        showToast("已为「\(workspaceName)」初始化 Git 仓库")
    }

    // MARK: Git 操作（供 Git 独立标签页调用）

    func gitStage(repo name: String, relativePath: String) {
        guard var repo = gitRepos[name],
              let idx = repo.changes.firstIndex(where: { $0.relativePath == relativePath && !$0.staged }) else { return }
        var item = repo.changes.remove(at: idx)
        item.staged = true
        if item.status == .untracked { item.status = .added }
        repo.changes.insert(item, at: 0)
        gitRepos[name] = repo
    }

    func gitUnstage(repo name: String, relativePath: String) {
        guard var repo = gitRepos[name],
              let idx = repo.changes.firstIndex(where: { $0.relativePath == relativePath && $0.staged }) else { return }
        var item = repo.changes.remove(at: idx)
        item.staged = false
        if item.status == .added && item.originalText.isEmpty { item.status = .untracked }
        repo.changes.append(item)
        gitRepos[name] = repo
    }

    func gitStageAll(repo name: String) {
        guard var repo = gitRepos[name] else { return }
        for idx in repo.changes.indices where repo.changes[idx].status != .conflicted {
            repo.changes[idx].staged = true
            if repo.changes[idx].status == .untracked { repo.changes[idx].status = .added }
        }
        gitRepos[name] = repo
        showToast("已暂存全部更改")
    }

    func gitUnstageAll(repo name: String) {
        guard var repo = gitRepos[name] else { return }
        for idx in repo.changes.indices where repo.changes[idx].staged {
            repo.changes[idx].staged = false
            if repo.changes[idx].status == .added && repo.changes[idx].originalText.isEmpty {
                repo.changes[idx].status = .untracked
            }
        }
        gitRepos[name] = repo
        showToast("已取消全部暂存")
    }

    func gitDiscard(repo name: String, relativePath: String) {
        guard var repo = gitRepos[name],
              let idx = repo.changes.firstIndex(where: { $0.relativePath == relativePath && !$0.staged }) else { return }
        let removed = repo.changes.remove(at: idx)
        let fullPath = "\(name)/\(relativePath)"
        if removed.status == .untracked {
            removeSingleFile(fullPath)
        } else if texts[fullPath] != nil {
            texts[fullPath] = removed.originalText
        }
        gitRepos[name] = repo
        showToast("已放弃「\(Paths.name(of: relativePath))」的更改")
    }

    func gitResolveConflict(repo name: String, relativePath: String, choice: ConflictResolution) {
        guard var repo = gitRepos[name],
              let idx = repo.changes.firstIndex(where: { $0.relativePath == relativePath && $0.status == .conflicted }) else { return }
        var item = repo.changes[idx]
        let ours = item.conflictOurs ?? item.modifiedText
        let theirs = item.conflictTheirs ?? item.originalText
        let resolved: String
        switch choice {
        case .ours: resolved = ours
        case .theirs: resolved = theirs
        case .both: resolved = ours + "\n" + theirs
        }
        item.modifiedText = resolved
        item.status = .modified
        item.staged = true
        item.conflictOurs = nil
        item.conflictTheirs = nil
        repo.changes[idx] = item
        let fullPath = "\(name)/\(relativePath)"
        if texts[fullPath] != nil { texts[fullPath] = resolved }
        gitRepos[name] = repo
        showToast("冲突已解决并暂存")
    }

    func gitGenerateCommitMessage(repo name: String) {
        guard var repo = gitRepos[name] else { return }
        let targets = repo.stagedChanges.isEmpty ? repo.changes.filter { $0.status != .conflicted } : repo.stagedChanges
        guard !targets.isEmpty else {
            showToast("暂无可生成说明的更改")
            return
        }
        let names = targets.prefix(2).map(\.fileName).joined(separator: "、")
        let suffix = targets.count > 2 ? " 等 \(targets.count) 个文件" : ""
        repo.commitMessage = "更新 \(names)\(suffix)"
        gitRepos[name] = repo
    }

    @discardableResult
    func gitCommit(repo name: String, andSync: Bool = false) -> Bool {
        guard var repo = gitRepos[name] else { return false }
        guard repo.conflictedChanges.isEmpty else {
            showToast("请先解决合并冲突")
            return false
        }
        var staged = repo.stagedChanges
        if staged.isEmpty {
            // VS Code 习惯：未手动暂存时自动暂存全部非冲突更改
            gitStageAll(repo: name)
            repo = gitRepos[name]!
            staged = repo.stagedChanges
        }
        guard !staged.isEmpty else {
            showToast("没有可提交的更改")
            return false
        }
        let msg = repo.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty else {
            showToast("请先填写提交说明")
            return false
        }

        let commitFiles = staged.map {
            GitCommitFile(relativePath: $0.relativePath, status: $0.status, oldText: $0.originalText, newText: $0.modifiedText)
        }
        let hash = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))
        let newCommit = GitCommit(
            id: hash,
            message: msg,
            body: repo.amendLastCommit ? "（修补上次提交）" : "",
            author: repo.authorName,
            relativeDate: "刚刚",
            lane: 0,
            refs: ["HEAD -> \(repo.currentBranch)"],
            isSigned: repo.sshSigningEnabled,
            files: commitFiles
        )

        // 把 HEAD 标记从旧提交上移到新提交
        for idx in repo.commits.indices {
            repo.commits[idx] = GitCommit(
                id: repo.commits[idx].id,
                message: repo.commits[idx].message,
                body: repo.commits[idx].body,
                author: repo.commits[idx].author,
                relativeDate: repo.commits[idx].relativeDate,
                lane: repo.commits[idx].lane,
                refs: repo.commits[idx].refs.filter { !$0.hasPrefix("HEAD ->") },
                isSigned: repo.commits[idx].isSigned,
                files: repo.commits[idx].files
            )
        }
        if repo.amendLastCommit && !repo.commits.isEmpty {
            repo.commits[0] = newCommit
        } else {
            repo.commits.insert(newCommit, at: 0)
            repo.ahead += 1
        }
        repo.changes.removeAll { $0.staged }
        repo.commitMessage = ""
        repo.amendLastCommit = false
        if let bIdx = repo.branches.firstIndex(where: { $0.isCurrent }) {
            repo.branches[bIdx].ahead = repo.ahead
            repo.branches[bIdx].lastCommitSummary = msg
        }
        gitRepos[name] = repo

        if andSync {
            gitPerformSyncAction(repo: name, kind: "同步")
        } else {
            showToast("已提交（\(newCommit.shortHash)）")
        }
        return true
    }

    func gitPerformSyncAction(repo name: String, kind: String) {
        guard gitRepos[name] != nil else { return }
        gitSyncInProgress.insert(name)
        Task {
            try? await Task.sleep(for: .milliseconds(650))
            guard var repo = gitRepos[name] else {
                gitSyncInProgress.remove(name)
                return
            }
            switch kind {
            case "拉取":
                repo.behind = 0
            case "推送":
                repo.ahead = 0
            case "同步":
                repo.ahead = 0
                repo.behind = 0
            default:
                break
            }
            if let bIdx = repo.branches.firstIndex(where: { $0.isCurrent }) {
                repo.branches[bIdx].ahead = repo.ahead
                repo.branches[bIdx].behind = repo.behind
            }
            gitRepos[name] = repo
            gitSyncInProgress.remove(name)
            showToast("「\(name)」\(kind)完成")
        }
    }

    func gitCheckoutBranch(repo name: String, branchName: String) {
        guard var repo = gitRepos[name],
              let targetIdx = repo.branches.firstIndex(where: { $0.name == branchName && !$0.isRemote }) else { return }
        for idx in repo.branches.indices { repo.branches[idx].isCurrent = (idx == targetIdx) }
        repo.currentBranch = branchName
        repo.ahead = repo.branches[targetIdx].ahead
        repo.behind = repo.branches[targetIdx].behind
        gitRepos[name] = repo
        showToast("已切换到分支 \(branchName)")
    }

    func gitCreateBranch(repo name: String, branchName raw: String, checkout: Bool) {
        let branchName = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branchName.isEmpty, var repo = gitRepos[name],
              !repo.branches.contains(where: { $0.name == branchName }) else {
            showToast("分支名无效或已存在")
            return
        }
        if checkout {
            for idx in repo.branches.indices { repo.branches[idx].isCurrent = false }
            repo.currentBranch = branchName
            repo.ahead = 0
            repo.behind = 0
        }
        let branch = GitBranch(
            name: branchName,
            isCurrent: checkout,
            isRemote: false,
            upstream: nil,
            ahead: 0,
            behind: 0,
            lastCommitSummary: repo.commits.first?.message ?? "新建分支"
        )
        repo.branches.insert(branch, at: 0)
        gitRepos[name] = repo
        showToast(checkout ? "已新建并切换到 \(branchName)" : "已新建分支 \(branchName)")
    }

    func gitMergeBranch(repo name: String, sourceBranch: String) {
        guard var repo = gitRepos[name], sourceBranch != repo.currentBranch else { return }
        let hash = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))
        let mergeCommit = GitCommit(
            id: hash,
            message: "合并分支 '\(sourceBranch)' 到 \(repo.currentBranch)",
            body: "",
            author: repo.authorName,
            relativeDate: "刚刚",
            lane: 0,
            refs: ["HEAD -> \(repo.currentBranch)"],
            isSigned: repo.sshSigningEnabled,
            files: []
        )
        repo.commits.insert(mergeCommit, at: 0)
        repo.ahead += 1
        gitRepos[name] = repo
        showToast("已将 \(sourceBranch) 合并到 \(repo.currentBranch)")
    }

    func gitDeleteBranch(repo name: String, branchName: String) {
        guard var repo = gitRepos[name], branchName != repo.currentBranch else { return }
        repo.branches.removeAll { $0.name == branchName && !$0.isRemote }
        gitRepos[name] = repo
        showToast("已删除分支 \(branchName)")
    }

    func gitCreateTag(repo name: String, tagName raw: String, commitHash: String, message: String) {
        let tagName = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tagName.isEmpty, var repo = gitRepos[name],
              !repo.tags.contains(where: { $0.name == tagName }) else { return }
        repo.tags.insert(GitTag(name: tagName, commitHash: commitHash, message: message), at: 0)
        gitRepos[name] = repo
        showToast("已创建标签 \(tagName)")
    }

    func gitStashPush(repo name: String, message raw: String, includeUntracked: Bool) {
        guard var repo = gitRepos[name] else { return }
        let targets = repo.changes.filter { $0.status != .conflicted && (includeUntracked || $0.status != .untracked) }
        guard !targets.isEmpty else {
            showToast("当前没有可储藏的更改")
            return
        }
        let msg = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = GitStashEntry(
            id: UUID(),
            message: msg.isEmpty ? "WIP on \(repo.currentBranch)" : msg,
            branch: repo.currentBranch,
            relativeDate: "刚刚",
            changes: targets
        )
        repo.stashes.insert(entry, at: 0)
        let ids = Set(targets.map(\.id))
        repo.changes.removeAll { ids.contains($0.id) }
        gitRepos[name] = repo
        showToast("已储藏 \(targets.count) 项更改")
    }

    func gitStashApply(repo name: String, stashID: UUID, drop: Bool) {
        guard var repo = gitRepos[name],
              let idx = repo.stashes.firstIndex(where: { $0.id == stashID }) else { return }
        let entry = repo.stashes[idx]
        for change in entry.changes {
            if !repo.changes.contains(where: { $0.relativePath == change.relativePath }) {
                repo.changes.append(change)
            }
        }
        if drop { repo.stashes.remove(at: idx) }
        gitRepos[name] = repo
        showToast(drop ? "已弹出储藏" : "已应用储藏")
    }

    func gitStashDrop(repo name: String, stashID: UUID) {
        guard var repo = gitRepos[name] else { return }
        repo.stashes.removeAll { $0.id == stashID }
        gitRepos[name] = repo
        showToast("已删除储藏")
    }

    func gitAddRemote(repo name: String, remoteName rawName: String, url rawURL: String) {
        let rName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let rURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rName.isEmpty, !rURL.isEmpty, var repo = gitRepos[name] else { return }
        repo.remotes.removeAll { $0.name == rName }
        repo.remotes.append(GitRemote(name: rName, url: rURL, authLabel: "HTTPS 个人令牌"))
        gitRepos[name] = repo
        showToast("已保存远程 \(rName)")
    }

    // MARK: 标签页展示元信息

    func title(of page: TabPage) -> String {
        switch page {
        case .startPage: return "起始页"
        case .document(let path): return Paths.name(of: path)
        case .git(let repo, _, let filterPath):
            if let filterPath, !filterPath.isEmpty {
                return "时间线 · \(Paths.name(of: filterPath))"
            }
            return "Git · \(repo)"
        case .diff(_, let title, _, _, _, _):
            return "差异 · \(title)"
        }
    }

    func title(of tab: BrowserTab) -> String {
        title(of: tab.currentPage)
    }

    func subtitle(of tab: BrowserTab) -> String? {
        switch tab.currentPage {
        case .startPage:
            return nil
        case .document(let path):
            let parent = Paths.parent(of: path)
            return parent.isEmpty ? nil : parent
        case .git(let repo, let section, let filterPath):
            let branch = gitRepos[repo]?.currentBranch ?? "main"
            if let filterPath, !filterPath.isEmpty {
                return "\(repo)/\(filterPath)"
            }
            return "\(branch) · \(section.rawValue)"
        case .diff(let repo, _, _, _, _, let subtitle):
            return "\(repo) · \(subtitle)"
        }
    }

    func kind(of page: TabPage, display: DocDisplay = .edit) -> TabKind {
        switch page {
        case .startPage:
            return TabKind(label: "起始页", symbol: "sparkles")
        case .document:
            switch display {
            case .edit: return TabKind(label: "编辑", symbol: "doc.text")
            case .preview: return TabKind(label: "预览", symbol: "eye")
            case .split: return TabKind(label: "并排", symbol: "rectangle.split.2x1")
            }
        case .git(_, let section, let filterPath):
            if filterPath != nil {
                return TabKind(label: "时间线", symbol: "clock.arrow.trianglehead.counterclockwise.rotate.90")
            }
            return TabKind(label: "Git · \(section.rawValue)", symbol: "arrow.triangle.branch")
        case .diff:
            return TabKind(label: "差异", symbol: "doc.text.magnifyingglass")
        }
    }

    func kind(of tab: BrowserTab) -> TabKind {
        kind(of: tab.currentPage, display: tab.display)
    }

    func triggerFindInDocument() {
        findRequestID += 1
    }

    // MARK: 内部工具

    private func tab(showingDocument path: String) -> BrowserTab? {
        tabs.first { $0.documentPath == path }
    }

    private func recordClosed(_ tab: BrowserTab) {
        guard tab.currentPage != .startPage else { return }
        recentlyClosed.removeAll { $0.currentPage == tab.currentPage }
        recentlyClosed.insert(tab, at: 0)
        if recentlyClosed.count > 10 { recentlyClosed.removeLast() }
    }

    private func noteRecent(_ path: String) {
        recent.removeAll { $0 == path }
        recent.insert(path, at: 0)
        if recent.count > 10 { recent.removeLast() }
    }

    private func restoreTabs() {
        guard let data = UserDefaults.standard.data(forKey: Self.tabsKey),
              let saved = try? JSONDecoder().decode(SavedTabs.self, from: data),
              !saved.tabs.isEmpty else { return }
        let cleaned = saved.tabs.map { rawTab -> BrowserTab in
            var t = rawTab
            if let path = t.documentPath, texts[path] == nil {
                t = BrowserTab()
            }
            return t
        }
        tabs = cleaned
        if let savedID = saved.selectedID, cleaned.contains(where: { $0.id == savedID }) {
            selectedID = savedID
        } else {
            selectedID = cleaned[0].id
        }
    }

    private func saveTabs() {
        guard let data = try? JSONEncoder().encode(SavedTabs(tabs: tabs, selectedID: selectedID)) else { return }
        UserDefaults.standard.set(data, forKey: Self.tabsKey)
    }

    private func insertPath(_ path: String, isFolder: Bool) {
        let parts = path.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return }
        var parent = parts[0]
        folders.insert(parent)
        for index in 1..<parts.count {
            let child = parent + "/" + parts[index]
            if !(childPaths[parent]?.contains(child) ?? false) {
                childPaths[parent, default: []].append(child)
            }
            if index < parts.count - 1 || isFolder { folders.insert(child) }
            parent = child
        }
    }

    private func removeSingleFile(_ path: String) {
        texts.removeValue(forKey: path)
        let parent = Paths.parent(of: path)
        childPaths[parent]?.removeAll { $0 == path }
        favorites.removeAll { $0 == path }
        recent.removeAll { $0 == path }
        for idx in tabs.indices where tabs[idx].documentPath == path {
            tabs[idx].navigate(to: .startPage)
        }
    }

    private func moveSingleFile(from oldPath: String, to newPath: String) {
        let content = texts.removeValue(forKey: oldPath) ?? ""
        let oldParent = Paths.parent(of: oldPath)
        childPaths[oldParent]?.removeAll { $0 == oldPath }
        insertPath(newPath, isFolder: false)
        texts[newPath] = content

        favorites = favorites.map { $0 == oldPath ? newPath : $0 }
        recent = recent.map { $0 == oldPath ? newPath : $0 }
        for idx in tabs.indices {
            tabs[idx].history = tabs[idx].history.map { page in
                if case .document(let p) = page, p == oldPath { return .document(newPath) }
                return page
            }
        }
    }

    private func moveSubtree(from oldFolder: String, to newFolder: String) {
        let prefix = oldFolder + "/"
        let subDocs = texts.keys.filter { $0.hasPrefix(prefix) }
        let subFolders = folders.filter { $0.hasPrefix(prefix) }.sorted { $0.count < $1.count }

        insertPath(newFolder, isFolder: true)
        for f in subFolders {
            let suffix = String(f.dropFirst(prefix.count))
            insertPath("\(newFolder)/\(suffix)", isFolder: true)
        }
        for d in subDocs {
            let suffix = String(d.dropFirst(prefix.count))
            moveSingleFile(from: d, to: "\(newFolder)/\(suffix)")
        }
        for f in subFolders {
            folders.remove(f)
            childPaths.removeValue(forKey: f)
            expanded.remove(f)
        }
        folders.remove(oldFolder)
        childPaths.removeValue(forKey: oldFolder)
        expanded.remove(oldFolder)
        let oldParent = Paths.parent(of: oldFolder)
        childPaths[oldParent]?.removeAll { $0 == oldFolder }
    }

    private func copySubtree(from sourceFolder: String, to destFolder: String) {
        let prefix = sourceFolder + "/"
        let subDocs = texts.keys.filter { $0.hasPrefix(prefix) }
        let subFolders = folders.filter { $0.hasPrefix(prefix) }.sorted { $0.count < $1.count }
        insertPath(destFolder, isFolder: true)
        for f in subFolders {
            let suffix = String(f.dropFirst(prefix.count))
            insertPath("\(destFolder)/\(suffix)", isFolder: true)
        }
        for d in subDocs {
            let suffix = String(d.dropFirst(prefix.count))
            let newPath = "\(destFolder)/\(suffix)"
            insertPath(newPath, isFolder: false)
            texts[newPath] = texts[d] ?? ""
            trackUntrackedInGitIfNeeded(path: newPath, content: texts[newPath] ?? "")
        }
    }

    private func trackUntrackedInGitIfNeeded(path: String, content: String) {
        let ws = Paths.workspace(of: path)
        guard var repo = gitRepos[ws] else { return }
        let rel = Paths.relative(path)
        guard !repo.changes.contains(where: { $0.relativePath == rel }) else { return }
        repo.changes.append(
            GitFileChange(relativePath: rel, status: .untracked, staged: false, originalText: "", modifiedText: content)
        )
        gitRepos[ws] = repo
    }

    private func makeFreshGitRepo(name: String, remoteURL: String?, branch: String, readmeText: String) -> GitRepositoryState {
        let hash = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))
        return GitRepositoryState(
            rootFolder: name,
            currentBranch: branch,
            ahead: 0,
            behind: 0,
            changes: [],
            commits: [
                GitCommit(
                    id: hash,
                    message: "初始提交",
                    body: "",
                    author: "Mr. Drinking",
                    relativeDate: "刚刚",
                    lane: 0,
                    refs: ["HEAD -> \(branch)"] + (remoteURL != nil ? ["origin/\(branch)"] : []),
                    isSigned: true,
                    files: [GitCommitFile(relativePath: "README.md", status: .added, oldText: "", newText: readmeText)]
                ),
            ],
            branches: [
                GitBranch(name: branch, isCurrent: true, isRemote: false, upstream: remoteURL != nil ? "origin/\(branch)" : nil, ahead: 0, behind: 0, lastCommitSummary: "初始提交"),
            ],
            remotes: remoteURL.map { [GitRemote(name: "origin", url: $0, authLabel: "HTTPS 个人令牌")] } ?? [],
            tags: [],
            stashes: [],
            sshSigningEnabled: true,
            sshKeyFingerprint: "SHA256:k9fV2mQ8pLx4R7nT0wYz3bC5eH1jD6gA",
            authorName: "Mr. Drinking",
            authorEmail: "mr-drinking@users.noreply.github.com"
        )
    }

    private func uniquePath(in folder: String, base: String, suffix: String) -> String {
        var number = 1
        var path = "\(folder)/\(base)\(suffix)"
        while texts[path] != nil || folders.contains(path) {
            number += 1
            path = "\(folder)/\(base) \(number)\(suffix)"
        }
        return path
    }

    private static func fuzzyScore(_ needle: String, in text: String) -> Int? {
        var score = 0
        var index = text.startIndex
        for (offset, character) in needle.enumerated() {
            guard let found = text[index...].firstIndex(of: character) else { return nil }
            score += text.distance(from: index, to: found) * (offset == 0 ? 1 : 3)
            index = text.index(after: found)
        }
        return score
    }
}
