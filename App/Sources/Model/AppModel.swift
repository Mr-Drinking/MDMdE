// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 正式工程主应用状态模型（ADR-006 / ADR-007）：
//   · 统一单一标签页体系（始终至少 1 个标签页，新建或关闭最后一个回到「斟酌」起始页）；
//   · 真实磁盘工作区由 WorkspaceStore 承载，已打开文稿由 DocumentSessionPool 保活；
//   · 路径解析与逐标签页历史委托给 MarkdownCore（WorkspaceLogic）纯逻辑并受单元测试保护；
//   · 预览默认方式：宽屏默认左右并排、窄屏页内切换（ADR-006，2026-12-08 定）。

import Foundation
import MarkdownCore
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum DocDisplay: String, Codable, Hashable, Sendable {
    case edit, preview, split
}

enum PreviewMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "自动（宽屏并排，窄屏页内）"
    case inPlace = "在当前标签页预览"
    case split = "并排预览（宽屏）"
    case newTab = "在新标签页预览"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .auto: return "sparkles.rectangle.stack"
        case .inPlace: return "eye"
        case .split: return "rectangle.split.2x1"
        case .newTab: return "plus.square.on.square"
        }
    }
}

enum NavButtonBehavior: String, CaseIterable, Identifiable, Codable, Sendable {
    case parentPath = "返回路径上一级"
    case previousFile = "返回上一个文件"
    case switchTab = "切换标签页"

    var id: Self { self }

    var descriptionText: String {
        switch self {
        case .parentPath:
            return "轻点<在文件树中返回并定位上一级目录，长按列出各级父文件夹；>可回到刚退出的下一级，不可行时变灰。"
        case .previousFile:
            return "轻点</>在当前标签页的浏览历史中后退或前进，长按显示历史记录，无记录时变灰。"
        case .switchTab:
            return "轻点</>切换左侧或右侧标签页，长按显示相邻标签页；处于最右侧标签页时>会自动变为“+”新建标签页。"
        }
    }
}

enum FileTreeOpenBehavior: String, CaseIterable, Identifiable, Codable, Sendable {
    case newTab = "新建标签页"
    case replaceCurrent = "替换当前标签页"

    var id: Self { self }
}

struct FileClipboardItem: Equatable, Sendable {
    enum Operation: Equatable, Sendable {
        case copy
        case cut
    }

    let operation: Operation
    let path: String
}

enum QuickOpenMode: Equatable {
    case files, text
}

nonisolated enum TabPage: Hashable, Codable, Sendable {
    case startPage
    case document(String)

    var documentPath: String? {
        if case .document(let path) = self { return path }
        return nil
    }
}

struct BrowserTab: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var historyEntries: [TabPage] = [.startPage]
    var historyIndex: Int = 0
    var display: DocDisplay = .edit
    var openerID: UUID?
    var pathForwardStack: [String] = []

    var history: TabHistory<TabPage> {
        get { TabHistory(entries: historyEntries, currentIndex: historyIndex, fallback: .startPage) }
        set {
            historyEntries = newValue.entries
            historyIndex = newValue.currentIndex
        }
    }

    var currentPage: TabPage { history.current }
    var documentPath: String? { currentPage.documentPath }
    var canGoBackInHistory: Bool { history.canGoBack }
    var canGoForwardInHistory: Bool { history.canGoForward }

    mutating func navigate(to page: TabPage) {
        var h = history
        h.navigate(to: page)
        history = h
    }
}

private struct SavedTabsPayload: Codable {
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

struct RenameRequest: Identifiable, Equatable {
    let id = UUID()
    let path: String
    let isFolder: Bool
}

enum CreateItemKind: Equatable, Sendable {
    case file
    case folder
}

struct CreateItemRequest: Identifiable, Equatable {
    let id = UUID()
    let kind: CreateItemKind
    let folder: String
    let defaultName: String
}

struct PendingMissingLink: Identifiable, Equatable {
    let id = UUID()
    let rawLink: String
    let suggestedPath: String?
}

enum AppVersion {
    static var marketing: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.3"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "4"
    }

    static var displayString: String {
        marketing
    }
}

enum ActiveSheet: Identifiable, Equatable {
    case settings
    case outline(String)
    case stats(String)
    case exportDoc(String)
    case quickLook(URL)

    var id: String {
        switch self {
        case .settings: return "settings"
        case .outline(let p): return "outline:\(p)"
        case .stats(let p): return "stats:\(p)"
        case .exportDoc(let p): return "export:\(p)"
        case .quickLook(let url): return "ql:\(url.path)"
        }
    }
}

@Observable
final class AppModel {
    let store = WorkspaceStore()
    let sessions = DocumentSessionPool()

    // MARK: 标签页状态（落盘持久化，划掉 App 重开仍恢复）

    var tabs: [BrowserTab] = [] {
        didSet { saveTabs() }
    }

    var selectedID: UUID {
        didSet { saveTabs() }
    }

    var recentlyClosed: [BrowserTab] = []

    // MARK: 文件树展开、收藏、最近

    var expanded: Set<String> {
        didSet { UserDefaults.standard.set(Array(expanded), forKey: Self.expandedKey) }
    }

    var collapsedSections: Set<String> {
        didSet { UserDefaults.standard.set(Array(collapsedSections), forKey: Self.collapsedSectionsKey) }
    }

    var favorites: [String] = [] {
        didSet { UserDefaults.standard.set(favorites, forKey: Self.favoritesKey) }
    }

    var recent: [String] = [] {
        didSet { UserDefaults.standard.set(recent, forKey: Self.recentKey) }
    }

    var revealTarget: String?
    var lastOpenedFolder: String = ""
    var fileClipboard: FileClipboardItem?

    // MARK: 偏好设置

    var editorPreferences: EditorPreferences {
        didSet {
            persistPreferences()
            if oldValue.theme != editorPreferences.theme {
                applyWindowInterfaceStyle()
            }
            sessions.updatePreferences(editorPreferences)
            if oldValue.theme != editorPreferences.theme || oldValue.usesOLEDBlack != editorPreferences.usesOLEDBlack {
                tabSnapshots.removeAll()
            }
        }
    }

    var previewMode: PreviewMode {
        didSet { UserDefaults.standard.set(previewMode.rawValue, forKey: Self.previewModeKey) }
    }

    var navBehavior: NavButtonBehavior {
        didSet { UserDefaults.standard.set(navBehavior.rawValue, forKey: Self.navBehaviorKey) }
    }

    var fileTreeOpenBehavior: FileTreeOpenBehavior {
        didSet { UserDefaults.standard.set(fileTreeOpenBehavior.rawValue, forKey: Self.fileTreeOpenBehaviorKey) }
    }

    var alwaysShowTabStripOnWide: Bool {
        didSet { UserDefaults.standard.set(alwaysShowTabStripOnWide, forKey: Self.alwaysShowStripKey) }
    }

    // MARK: 界面交互状态

    var quickOpenMode: QuickOpenMode = .files
    var isAddressEditing = false
    var addressQuery = ""
    var addressOriginal = ""

    var showsFileTreeSheet = false {
        didSet { if showsFileTreeSheet { dismissKeyboard() } }
    }
    var showsOverview = false {
        didSet { if showsOverview { dismissKeyboard() } }
    }
    var activeSheet: ActiveSheet?
    var createItemRequest: CreateItemRequest?
    var renameRequest: RenameRequest?
    var pendingRemoveWorkspace: String?
    var pendingDeleteAppFolder: String?
    var pendingExternalURL: URL?
    var pendingMissingLocalLink: PendingMissingLink?
    var toastMessage: String?

    /// 标签页总览纯内容页面截图缓存（缩略图；起始页、编辑器或预览 WKWebView，绝不包含悬浮栏或总览本身）。
    var tabSnapshots: [UUID: UIImage] = [:]
    /// 起始页纯内容截图钩子（由 StartPageSnapshotHost 注册）。
    @ObservationIgnored var startPageSnapshotProvider: ((TabSnapshotRequest) -> TabContentSnapshot?)?
    /// 打开总览时拍下的当前页全分辨率截图，只给总览的开合过渡用；总览关上后释放（TabOverviewHost）。
    @ObservationIgnored var overviewTransitionSnapshot: OverviewTransitionSnapshot?
    /// 最近一次截图时内容区在窗口里的位置，没有过渡截图时拿它当整页的位置。
    @ObservationIgnored var lastContentFrameInWindow: CGRect?

    /// 导入外部文件夹后请求自动展开文件树（iPhone 弹 Sheet，iPad 展开侧边栏）。
    var revealImportedWorkspaceID = 0
    var revealSidebarRequestID = 0
    var overlayAutoDismissID = 0

    @ObservationIgnored private var folderPickerPresenter: FolderPickerPresenter?

    // MARK: UserDefaults 键

    private static let expandedKey = "mdmde_expandedFolders_v1"
    private static let collapsedSectionsKey = "mdmde_collapsedSections_v1"
    private static let tabsKey = "mdmde_openTabs_v1"
    private static let recentKey = "mdmde_recentDocuments_v1"
    private static let favoritesKey = "mdmde_favorites_v1"
    private static let previewModeKey = "mdmde_previewMode_v1"
    private static let navBehaviorKey = "mdmde_navBehavior_v1"
    private static let fileTreeOpenBehaviorKey = "mdmde_fileTreeOpenBehavior_v1"
    private static let alwaysShowStripKey = "mdmde_alwaysShowTabStrip_v1"
    private static let editorPrefsKey = "mdmde_editorPrefs_v1"

    init() {
        let defaults = UserDefaults.standard
        let initialTab = BrowserTab()
        selectedID = initialTab.id
        tabs = [initialTab]

        expanded = Set(defaults.stringArray(forKey: Self.expandedKey) ?? [WorkspaceStore.defaultWorkspaceName])
        collapsedSections = Set(defaults.stringArray(forKey: Self.collapsedSectionsKey) ?? [])
        previewMode = defaults.string(forKey: Self.previewModeKey).flatMap(PreviewMode.init(rawValue:)) ?? .auto
        navBehavior = defaults.string(forKey: Self.navBehaviorKey).flatMap(NavButtonBehavior.init(rawValue:)) ?? .parentPath
        fileTreeOpenBehavior = defaults.string(forKey: Self.fileTreeOpenBehaviorKey)
            .flatMap(FileTreeOpenBehavior.init(rawValue:)) ?? .newTab
        alwaysShowTabStripOnWide = defaults.object(forKey: Self.alwaysShowStripKey) as? Bool ?? false

        if let data = defaults.data(forKey: Self.editorPrefsKey),
           let decoded = try? JSONDecoder().decode(EditorPreferencesCodable.self, from: data)
        {
            editorPreferences = decoded.toPreferences()
        } else {
            editorPreferences = EditorPreferences()
        }

        favorites = (defaults.stringArray(forKey: Self.favoritesKey) ?? [])
            .filter { store.isFile($0) || store.isFolder($0) }
        recent = (defaults.stringArray(forKey: Self.recentKey) ?? [])
            .filter { store.isFile($0) }
        lastOpenedFolder = recent.first.map(WorkspacePath.parent) ?? WorkspaceStore.defaultWorkspaceName

        restoreTabs()
        // 首次启动还没有任何已打开标签页时，自动把欢迎文档放进「最近」方便一点就开
        if recent.isEmpty {
            let welcome = "\(WorkspaceStore.defaultWorkspaceName)/欢迎使用斟酌.md"
            if store.isFile(welcome) {
                recent = [welcome]
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleSceneDidEnterBackground()
            }
        }
    }

    // MARK: 生命周期钩子（回前台重扫 + 退后台归一化尾空行并落盘 + 窗口外观同步）

    func applyWindowInterfaceStyle() {
        let style = editorPreferences.theme.uiStyle
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if window.overrideUserInterfaceStyle != style {
                    window.overrideUserInterfaceStyle = style
                }
                var cursor = window.rootViewController
                while let vc = cursor {
                    if vc.overrideUserInterfaceStyle != style {
                        vc.overrideUserInterfaceStyle = style
                    }
                    cursor = vc.presentedViewController
                }
            }
        }
    }

    func handleSceneDidBecomeActive() {
        let oldWorkspaces = Set(store.workspaces.map(\.name))
        _ = store.rescanAllWorkspaces()
        let newWorkspaces = store.workspaces.filter { !oldWorkspaces.contains($0.name) }
        for ws in newWorkspaces {
            setLocationSectionExpanded(ws.kind, true)
        }
        Task {
            await sessions.checkExternalModifications()
        }
    }

    func handleSceneWillResignInactive() {
        saveTabs()
        Task {
            await sessions.flushAllSaves(normalizeMarkdown: false)
        }
    }

    func handleSceneDidEnterBackground() {
        saveTabs()
        sessions.normalizeAllMarkdownTrailingNewlines()
        Task {
            await sessions.flushAllSaves(normalizeMarkdown: true)
        }
    }

    private func normalizeCurrentDocumentOnExit() {
        guard let doc = currentDocument, let session = sessions.existingSession(for: doc) else { return }
        session.normalizeMarkdownTrailingNewlineIfNeeded()
    }

    /// 获取或创建并保活指定路径的 DocumentSession。
    func documentSession(for path: String) -> DocumentSession? {
        guard let url = store.url(for: path) else { return nil }
        return sessions.session(
            for: path,
            fileURL: url,
            preferences: editorPreferences,
            onOpenLink: { [weak self] rawLink in
                self?.openMarkdownLink(rawLink, fromDocument: path)
            },
            onShowToast: { [weak self] msg in
                self?.showToast(msg)
            }
        )
    }

    // MARK: 当前标签页派生属性

    var defaultWorkspace: String { store.workspaces.first?.name ?? WorkspaceStore.defaultWorkspaceName }
    var currentIndex: Int { tabs.firstIndex { $0.id == selectedID } ?? 0 }
    var currentTab: BrowserTab { tabs.indices.contains(currentIndex) ? tabs[currentIndex] : BrowserTab() }
    var currentPage: TabPage { currentTab.currentPage }
    var currentDocument: String? { currentPage.documentPath }
    var currentDisplay: DocDisplay { currentTab.display }

    var targetFolderForNewItem: String {
        if let doc = currentDocument {
            let folder = WorkspacePath.parent(of: doc)
            if store.isFolder(folder) { return folder }
        }
        if !lastOpenedFolder.isEmpty && store.isFolder(lastOpenedFolder) {
            return lastOpenedFolder
        }
        return defaultWorkspace
    }

    var currentAddressDisplayText: String {
        switch currentPage {
        case .startPage: return ""
        case .document(let path): return WorkspacePath.relative(path)
        }
    }

    var currentEditableAddress: String {
        switch currentPage {
        case .startPage: return ""
        case .document(let path): return path
        }
    }

    func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    func showToast(_ message: String) {
        withAnimation(.snappy(duration: 0.22)) {
            toastMessage = message
        }
        let expected = message
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            if toastMessage == expected {
                withAnimation(.easeOut(duration: 0.22)) {
                    toastMessage = nil
                }
            }
        }
    }

    // MARK: 文件夹与收藏

    func isLocationSectionExpanded(_ kind: WorkspaceKind) -> Bool {
        !collapsedSections.contains("loc:\(kind.rawValue)")
    }

    func setLocationSectionExpanded(_ kind: WorkspaceKind, _ isExpanded: Bool) {
        let key = "loc:\(kind.rawValue)"
        if isExpanded { collapsedSections.remove(key) } else { collapsedSections.insert(key) }
    }

    func setExpanded(_ folder: String, _ isExpanded: Bool) {
        if isExpanded { expanded.insert(folder) } else { expanded.remove(folder) }
    }

    func isFavorite(_ path: String) -> Bool { favorites.contains(path) }

    func toggleFavorite(_ path: String) {
        if let idx = favorites.firstIndex(of: path) {
            favorites.remove(at: idx)
            showToast("已取消收藏")
        } else {
            favorites.insert(path, at: 0)
            showToast("已加入收藏")
        }
    }

    func revealInFileTree(_ path: String, usesSidebar: Bool) {
        let ws = WorkspacePath.workspace(of: path)
        if let kind = store.workspace(named: ws)?.kind {
            setLocationSectionExpanded(kind, true)
        }
        var next = expanded
        if !ws.isEmpty { next.insert(ws) }
        for ancestor in WorkspacePath.ancestors(of: path) { next.insert(ancestor) }
        if store.isFolder(path) { next.insert(path) }
        if next != expanded { expanded = next }
        revealTarget = path

        if usesSidebar {
            revealSidebarRequestID += 1
        } else {
            showsFileTreeSheet = true
        }
    }

    // MARK: 路径直达与搜索（委托给 MarkdownCore.PathResolver）

    func resolvePath(_ raw: String) -> PathResolution {
        PathResolver.resolve(
            raw,
            currentDocument: currentDocument,
            lastOpenedFolder: lastOpenedFolder,
            workspaceNames: store.workspaces.map(\.name),
            documents: store.files,
            folders: store.folders
        )
    }

    func suggestedNewDocumentPath(from raw: String) -> String? {
        PathResolver.suggestedNewDocumentPath(
            from: raw,
            currentDocument: currentDocument,
            defaultWorkspace: defaultWorkspace,
            workspaceNames: store.workspaces.map(\.name),
            documents: store.files,
            folders: store.folders
        )
    }

    func searchFiles(_ query: String) -> [String] {
        let needle = query.lowercased().filter { !$0.isWhitespace }
        guard !needle.isEmpty else { return [] }
        let scored: [(String, Int)] = store.allFilesSorted.compactMap { path in
            if let s = PathResolver.fuzzyScore(query: needle, candidate: WorkspacePath.name(of: path)) {
                return (path, s)
            }
            if let s = PathResolver.fuzzyScore(query: needle, candidate: path) {
                return (path, s + 1000)
            }
            return nil
        }
        return scored.sorted { $0.1 < $1.1 }.map(\.0)
    }

    func searchText(_ query: String) -> [TextHit] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return [] }
        var hits: [TextHit] = []
        for path in store.allFilesSorted where store.isEditableTextFile(path) {
            let text = sessions.existingSession(for: path)?.currentText ?? store.readTextFromDisk(at: path) ?? ""
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            for (idx, line) in lines.enumerated() where line.localizedCaseInsensitiveContains(needle) {
                hits.append(TextHit(path: path, lineNumber: idx + 1, line: String(line)))
                if hits.count >= 200 { return hits }
            }
        }
        return hits
    }

    func replaceAllOccurrences(of needle: String, with replacement: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var total = 0
        for path in store.allFilesSorted where store.isEditableTextFile(path) {
            guard let url = store.url(for: path) else { continue }
            let session = sessions.existingSession(for: path)
            let original = session?.currentText ?? store.readTextFromDisk(at: path) ?? ""
            guard original.localizedCaseInsensitiveContains(needle) else { continue }
            let updated = original.replacingOccurrences(of: needle, with: replacement, options: .caseInsensitive)
            guard updated != original else { continue }
            let diffCount = max(1, original.components(separatedBy: needle).count - 1)
            if let session {
                session.applyExternalBatchReplacement(updated)
            } else {
                try? TextNormalizer.encode(updated).write(to: url, options: .atomic)
            }
            total += diffCount
        }
        showToast("已全局替换\(total)处")
        return total
    }

    @discardableResult
    func submitAddress(_ raw: String, usesSidebar: Bool) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            endAddressEditing()
            return false
        }
        if !trimmed.hasPrefix("%") {
            switch resolvePath(trimmed) {
            case .document(let path):
                endAddressEditing()
                openFile(path)
                return true
            case .folder(let folder):
                endAddressEditing()
                revealInFileTree(folder, usesSidebar: usesSidebar)
                return true
            case .notFound:
                break
            }
        }
        if trimmed.hasPrefix("%") || quickOpenMode == .text {
            let needle = trimmed.hasPrefix("%") ? String(trimmed.dropFirst()) : trimmed
            if let hit = searchText(needle).first {
                endAddressEditing()
                openFile(hit.path)
                return true
            }
        } else if let first = searchFiles(trimmed).first {
            endAddressEditing()
            openFile(first)
            return true
        }
        return false
    }

    func beginAddressEditing(mode: QuickOpenMode? = nil) {
        showsFileTreeSheet = false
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

    // MARK: `<` `>` 导航与边缘侧滑「来时路」

    var canTapBack: Bool {
        switch navBehavior {
        case .parentPath: return currentDocument != nil
        case .previousFile: return currentTab.canGoBackInHistory
        case .switchTab: return currentIndex > 0
        }
    }

    var forwardActsAsNewTab: Bool {
        navBehavior == .switchTab && currentIndex >= tabs.count - 1
    }

    var canTapForward: Bool {
        switch navBehavior {
        case .parentPath: return !currentTab.pathForwardStack.isEmpty
        case .previousFile: return currentTab.canGoForwardInHistory
        case .switchTab: return true
        }
    }

    func tapBack(usesSidebar: Bool) {
        dismissKeyboard()
        switch navBehavior {
        case .parentPath:
            guard let doc = currentDocument else { return }
            let parent = WorkspacePath.parent(of: doc)
            if tabs.indices.contains(currentIndex) {
                tabs[currentIndex].pathForwardStack.append(doc)
            }
            revealInFileTree(parent.isEmpty ? doc : parent, usesSidebar: usesSidebar)
        case .previousFile:
            guard tabs.indices.contains(currentIndex) else { return }
            var h = tabs[currentIndex].history
            if h.goBack() {
                normalizeCurrentDocumentOnExit()
                captureCurrentTabSnapshot()
                withAnimation(.snappy(duration: 0.22)) {
                    tabs[currentIndex].history = h
                }
            }
        case .switchTab:
            guard currentIndex > 0 else { return }
            selectTab(tabs[currentIndex - 1].id)
        }
    }

    func tapForward(usesSidebar: Bool) {
        dismissKeyboard()
        switch navBehavior {
        case .parentPath:
            guard tabs.indices.contains(currentIndex),
                  let nextPath = tabs[currentIndex].pathForwardStack.popLast()
            else { return }
            if store.isFile(nextPath) {
                openFile(nextPath)
            } else if store.isFolder(nextPath) {
                revealInFileTree(nextPath, usesSidebar: usesSidebar)
            }
        case .previousFile:
            guard tabs.indices.contains(currentIndex) else { return }
            var h = tabs[currentIndex].history
            if h.goForward() {
                normalizeCurrentDocumentOnExit()
                captureCurrentTabSnapshot()
                withAnimation(.snappy(duration: 0.22)) {
                    tabs[currentIndex].history = h
                }
            }
        case .switchTab:
            if currentIndex + 1 < tabs.count {
                selectTab(tabs[currentIndex + 1].id)
            } else {
                newTab()
            }
        }
    }

    func upLevelsForCurrentDocument() -> [UpLevel] {
        guard let doc = currentDocument else { return [] }
        return WorkspacePath.ancestors(of: doc).map { UpLevel(title: WorkspacePath.name(of: $0), folder: $0) }
    }

    func backHistoryEntries() -> [(index: Int, page: TabPage)] {
        currentTab.history.backEntries
    }

    func forwardHistoryEntries() -> [(index: Int, page: TabPage)] {
        currentTab.history.forwardEntries
    }

    func jumpToHistory(index: Int) {
        guard tabs.indices.contains(currentIndex) else { return }
        dismissKeyboard()
        normalizeCurrentDocumentOnExit()
        var h = tabs[currentIndex].history
        if h.jump(to: index) {
            withAnimation(.snappy(duration: 0.2)) { tabs[currentIndex].history = h }
        }
    }

    var canGoBackAlongTrail: Bool {
        if isAddressEditing { return true }
        if currentTab.canGoBackInHistory { return true }
        if let opener = currentTab.openerID, tabs.contains(where: { $0.id == opener }) { return true }
        return currentPage != .startPage
    }

    var previousTrailPage: TabPage? {
        if let prev = currentTab.history.previousPage { return prev }
        if let opener = currentTab.openerID, let openerTab = tabs.first(where: { $0.id == opener }) {
            return openerTab.currentPage
        }
        return currentPage != .startPage ? .startPage : nil
    }

    var nextTrailPage: TabPage? {
        currentTab.history.nextPage
    }

    func goBackAlongTrail() {
        dismissKeyboard()
        if isAddressEditing { endAddressEditing(); return }
        normalizeCurrentDocumentOnExit()
        if tabs.indices.contains(currentIndex) {
            var h = tabs[currentIndex].history
            if h.goBack() {
                tabs[currentIndex].history = h
                return
            }
        }
        if let opener = currentTab.openerID, tabs.contains(where: { $0.id == opener }) {
            selectedID = opener
            return
        }
        if tabs.indices.contains(currentIndex), currentPage != .startPage {
            var h = tabs[currentIndex].history
            h.prependAndJumpToRoot(.startPage)
            tabs[currentIndex].history = h
        }
    }

    func goForwardAlongTrail() {
        guard tabs.indices.contains(currentIndex) else { return }
        dismissKeyboard()
        normalizeCurrentDocumentOnExit()
        var h = tabs[currentIndex].history
        if h.goForward() { tabs[currentIndex].history = h }
    }

    /// 抓取当前页面的纯内容视图截图（起始页、编辑器或预览 WKWebView）：缩略图存给标签页总览的卡片，
    /// 截到的原图返回给调用方。拍不到（视图不在屏幕上，或后台补拍不许同步渲染）时保留上一张缩略图，返回 nil。
    @discardableResult
    func captureCurrentTabSnapshot(_ request: TabSnapshotRequest = .leavingPage) -> TabContentSnapshot? {
        guard !showsOverview else { return nil }
        let shot: TabContentSnapshot?
        switch currentPage {
        case .startPage:
            shot = startPageSnapshotProvider?(request)
        case .document(let doc):
            guard let session = sessions.existingSession(for: doc), session.isLoaded else {
                tabSnapshots.removeValue(forKey: selectedID)
                return nil
            }
            shot = session.captureContentSnapshot(display: currentDisplay, request: request)
        }
        guard let shot else { return nil }
        tabSnapshots[selectedID] = request.quality == .full ? TabContentSnapshotter.thumbnail(from: shot) : shot.image
        lastContentFrameInWindow = shot.frameInWindow
        return shot
    }

    /// 打开标签页总览。先拍一张当前页的全分辨率截图，总览打开时由它从整页缩进自己的卡片（TabOverviewHost）。
    func openTabOverview() {
        guard !showsOverview else { return }
        let shot = captureCurrentTabSnapshot(.overviewTransition)
        overviewTransitionSnapshot = shot.map { OverviewTransitionSnapshot(tabID: selectedID, snapshot: $0) }
        // 总览是同层覆盖层，盖不住 sheet：停在半高的文件面板先收起，免得浮在总览上面
        if showsFileTreeSheet {
            showsFileTreeSheet = false
        }
        dismissKeyboard()
        showsOverview = true
    }

    // MARK: 标签页生命周期

    func selectTab(_ id: UUID, animated: Bool = true) {
        guard id != selectedID,
              tabs.contains(where: { $0.id == id })
        else { return }
        normalizeCurrentDocumentOnExit()
        captureCurrentTabSnapshot()
        dismissKeyboard()
        endAddressEditing()
        sessions.snapshotAllAndPersist()
        if animated {
            withAnimation(.snappy(duration: 0.22)) {
                selectedID = id
            }
        } else {
            selectedID = id
        }
    }

    func newTab(page: TabPage = .startPage, display: DocDisplay = .edit, openerID: UUID? = nil, animated: Bool = true) {
        normalizeCurrentDocumentOnExit()
        captureCurrentTabSnapshot()
        dismissKeyboard()
        endAddressEditing()
        let tab = BrowserTab(historyEntries: [page], historyIndex: 0, display: display, openerID: openerID)
        let insertAt = min(currentIndex + 1, tabs.count)
        if animated {
            withAnimation(.snappy(duration: 0.22)) {
                tabs.insert(tab, at: insertAt)
                selectedID = tab.id
            }
        } else {
            tabs.insert(tab, at: insertAt)
            selectedID = tab.id
        }
    }

    func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        dismissKeyboard()
        let closing = tabs[index]
        tabSnapshots.removeValue(forKey: closing.id)
        recordClosed(closing)

        if tabs.count == 1 {
            let fresh = BrowserTab()
            tabs = [fresh]
            selectedID = fresh.id
            // 最后一个标签页被关掉时回到干净起始页并自动退出总览，避免留下点不掉的空起始页卡片
            if showsOverview {
                showsOverview = false
            }
        } else {
            // 关掉后选哪个由 MarkdownCore.TabListLogic 决定（有单元测试）
            let next = TabListLogic.selectionAfterClosing(
                closing.id,
                in: tabs.map(\.id),
                selected: selectedID,
                opener: closing.openerID
            )
            tabs.remove(at: index)
            if let next, next != selectedID {
                selectedID = next
            }
        }
        pruneUnusedSessions()
    }

    func closeCurrentTab() { closeTab(selectedID) }

    func closeOtherTabs(except keepID: UUID) {
        guard let kept = tabs.first(where: { $0.id == keepID }) else { return }
        for tab in tabs where tab.id != keepID {
            tabSnapshots.removeValue(forKey: tab.id)
            recordClosed(tab)
        }
        tabs = [kept]
        selectedID = kept.id
        pruneUnusedSessions()
    }

    func closeAllTabs() {
        dismissKeyboard()
        for tab in tabs.reversed() { recordClosed(tab) }
        tabSnapshots.removeAll()
        let fresh = BrowserTab()
        tabs = [fresh]
        selectedID = fresh.id
        if showsOverview {
            showsOverview = false
        }
        pruneUnusedSessions()
    }

    func reopenClosedTab(_ id: UUID, animated: Bool = true) {
        guard let index = recentlyClosed.firstIndex(where: { $0.id == id }) else { return }
        dismissKeyboard()
        let restored = recentlyClosed.remove(at: index)
        if let path = restored.documentPath, let existing = tab(showingDocument: path) {
            selectTab(existing.id, animated: animated)
            return
        }
        captureCurrentTabSnapshot()
        var copy = restored
        copy.id = UUID()
        if let path = copy.documentPath, !store.isFile(path) {
            copy = BrowserTab()
        }
        let insertAt = min(currentIndex + 1, tabs.count)
        if animated {
            withAnimation(.snappy(duration: 0.22)) {
                tabs.insert(copy, at: insertAt)
                selectedID = copy.id
            }
        } else {
            tabs.insert(copy, at: insertAt)
            selectedID = copy.id
        }
    }

    /// 拖动重排（标签条与总览共用）。新顺序由 MarkdownCore.TabListLogic 算出（有单元测试）。
    func reorderTabs(sources: [UUID], before targetID: UUID?) {
        let currentOrder = tabs.map(\.id)
        let newOrder = TabListLogic.reordered(currentOrder, moving: sources, before: targetID)
        guard newOrder != currentOrder else { return }
        let tabByID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        tabs = newOrder.compactMap { tabByID[$0] }
    }

    private func recordClosed(_ tab: BrowserTab) {
        guard tab.currentPage != .startPage else { return }
        recentlyClosed.removeAll { $0.currentPage == tab.currentPage }
        recentlyClosed.insert(tab, at: 0)
        if recentlyClosed.count > 12 { recentlyClosed.removeLast() }
    }

    private func pruneUnusedSessions() {
        let activeDocs = Set(tabs.compactMap(\.documentPath))
        sessions.closeUnused(keeping: activeDocs)
    }

    private func tab(showingDocument path: String) -> BrowserTab? {
        tabs.first { $0.documentPath == path && $0.display != .preview } ?? tabs.first { $0.documentPath == path }
    }

    // MARK: 打开文稿 / 链接 / 预览

    /// 按设置决定在文件栏点击文件时的默认打开方式（默认新建标签页；若当前为空白起始页则直接复用当前标签页）。
    func openFileFromFileTree(_ path: String) {
        switch fileTreeOpenBehavior {
        case .newTab:
            let canReuseEmptyStartPage = (currentPage == .startPage && !currentTab.canGoBackInHistory)
            openFile(path, display: .edit, inNewTab: !canReuseEmptyStartPage)
        case .replaceCurrent:
            openFile(path, display: .edit, inNewTab: false)
        }
    }

    func openFile(_ path: String, display: DocDisplay = .edit, inNewTab: Bool = false, forcePlainText: Bool = false) {
        guard store.isFile(path), let url = store.url(for: path) else { return }
        if !forcePlainText && !store.isEditableTextFile(path) {
            // 非文本文件走系统 QuickLook（ADR-007）
            showsFileTreeSheet = false
            activeSheet = .quickLook(url)
            return
        }

        if currentDocument != path {
            normalizeCurrentDocumentOnExit()
        }
        showsFileTreeSheet = false
        overlayAutoDismissID += 1
        lastOpenedFolder = WorkspacePath.parent(of: path)
        noteRecent(path)

        if !inNewTab, let other = tab(showingDocument: path), other.id != selectedID {
            selectTab(other.id)
            if display != .edit, let idx = tabs.firstIndex(where: { $0.id == other.id }) {
                tabs[idx].display = display
            }
            return
        }

        if inNewTab {
            if display != .preview, let existing = tab(showingDocument: path) {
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

    /// 处理编辑器“打开链接”或预览页点击链接：外部网址先弹窗确认，工作区内相对链接存在则打开、不存在则弹窗提示（可一键新建）。
    func openMarkdownLink(_ rawLink: String, fromDocument sourcePath: String) {
        let trimmed = rawLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") || trimmed.hasPrefix("mailto:"),
           let url = URL(string: trimmed)
        {
            pendingExternalURL = url
            return
        }

        if let resolved = WorkspacePath.resolveLink(trimmed, from: sourcePath) {
            if store.isFile(resolved) {
                openFile(resolved, display: currentDisplay == .preview ? .preview : .edit, inNewTab: true)
                return
            }
            if !resolved.hasSuffix(".md"), store.isFile(resolved + ".md") {
                openFile(resolved + ".md", display: currentDisplay == .preview ? .preview : .edit, inNewTab: true)
                return
            }
            let suggested = (resolved as NSString).pathExtension.isEmpty ? "\(resolved).md" : resolved
            pendingMissingLocalLink = PendingMissingLink(rawLink: trimmed, suggestedPath: suggested)
            return
        }
        pendingMissingLocalLink = PendingMissingLink(rawLink: trimmed, suggestedPath: nil)
    }

    /// 用户确认后真正调用系统打开外部链接（iOS 27 弃用 canOpenURL，直接 open 并处理失败）。
    func confirmOpenExternalURL(_ url: URL) {
        UIApplication.shared.open(url) { [weak self] ok in
            if !ok {
                MainActor.assumeIsolated {
                    self?.showToast("无法打开链接：\(url.absoluteString)")
                }
            }
        }
    }

    /// 预览按钮点击：默认遵循 ADR-006（宽屏并排、窄屏页内切换）。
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
        let effectiveSplit = (mode == .split || (mode == .auto && regularWidth)) && regularWidth
        if !effectiveSplit { dismissKeyboard() }
        withAnimation(.snappy(duration: 0.22)) {
            switch mode {
            case .auto:
                tabs[currentIndex].display = regularWidth ? .split : .preview
            case .inPlace:
                tabs[currentIndex].display = .preview
            case .split:
                tabs[currentIndex].display = regularWidth ? .split : .preview
            case .newTab:
                newTab(page: .document(doc), display: .preview, openerID: selectedID)
            }
        }
    }

    func triggerFindInCurrentDocument() {
        guard let doc = currentDocument, let session = documentSession(for: doc) else { return }
        session.editorController.presentFindNavigator()
    }

    func jumpToHeading(line: Int, inDocument path: String) {
        guard let session = documentSession(for: path) else { return }
        session.liveTopLine = Double(line)
        session.editorController.scrollToZeroBasedLine(line, animated: false)
    }

    // MARK: 真实文件操作（封装 WorkspaceStore 并同步标签页/收藏/最近）

    func requestOpenExternalFolder(reauthWorkspaceID: UUID? = nil) {
        dismissKeyboard()
        let presenter = FolderPickerPresenter()
        folderPickerPresenter = presenter
        presenter.present(
            onPick: { [weak self] url in
                guard let self else { return }
                self.folderPickerPresenter = nil
                self.mountFolder(url: url, replacingWorkspaceID: reauthWorkspaceID, revealAfterMount: true)
            },
            onCancel: { [weak self] in
                self?.folderPickerPresenter = nil
            }
        )
    }

    func mountFolder(url: URL, replacingWorkspaceID: UUID?, revealAfterMount: Bool = false) {
        do {
            let ws = try store.mountExternalFolder(url: url, replacingWorkspaceID: replacingWorkspaceID)
            setExpanded(ws.name, true)
            setLocationSectionExpanded(ws.kind, true)
            revealTarget = ws.name
            if revealAfterMount && !showsFileTreeSheet {
                revealImportedWorkspaceID += 1
            }
            showToast("已打开文件夹“\(ws.name)”")
        } catch {
            showToast("无法挂载文件夹：\(error.localizedDescription)")
        }
    }

    func removeWorkspace(named name: String) {
        guard store.unmountExternalWorkspace(named: name) else {
            showToast("工作区“\(name)”不可取消挂载")
            return
        }
        cleanupDeletedPrefix(name)
        showToast("已移除工作区“\(name)”（原文件夹未删除）")
    }

    func deleteAppDocumentsWorkspace(named name: String) {
        do {
            sessions.discardAndRemove(prefix: name)
            let deleted = try store.deleteAppDocumentsWorkspace(named: name)
            if deleted {
                cleanupDeletedPrefix(name)
                showToast("已删除文件夹“\(name)”")
            }
        } catch {
            showToast("删除文件夹失败：\(error.localizedDescription)")
        }
    }

    func requestCreateDocument(in folder: String? = nil) {
        dismissKeyboard()
        let target = (folder?.isEmpty == false) ? folder! : targetFolderForNewItem
        let suggestion = store.suggestedNewDocumentName(in: target)
        createItemRequest = CreateItemRequest(kind: .file, folder: target, defaultName: suggestion)
    }

    func requestCreateFolder(in folder: String? = nil) {
        dismissKeyboard()
        let target = (folder?.isEmpty == false) ? folder! : targetFolderForNewItem
        let suggestion = store.suggestedNewFolderName(in: target)
        createItemRequest = CreateItemRequest(kind: .folder, folder: target, defaultName: suggestion)
    }

    func confirmCreateItem(_ request: CreateItemRequest, inputName: String) {
        let trimmed = inputName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName = trimmed.isEmpty ? nil : trimmed
        switch request.kind {
        case .file:
            createDocument(in: request.folder, named: effectiveName)
        case .folder:
            createFolder(in: request.folder, named: effectiveName)
        }
    }

    func requestImportSingleFile(into folder: String? = nil) {
        dismissKeyboard()
        let target = (folder?.isEmpty == false) ? folder! : targetFolderForNewItem
        let presenter = FolderPickerPresenter()
        folderPickerPresenter = presenter
        presenter.presentSingleFileImport(
            onPick: { [weak self] url in
                guard let self else { return }
                self.folderPickerPresenter = nil
                self.importSingleFile(from: url, into: target)
            },
            onCancel: { [weak self] in
                self?.folderPickerPresenter = nil
            }
        )
    }

    private func importSingleFile(from sourceURL: URL, into folder: String) {
        do {
            let importedPath = try store.importFile(from: sourceURL, intoFolder: folder)
            setExpanded(folder, true)
            revealTarget = importedPath
            if store.isEditableTextFile(importedPath) {
                openFileFromFileTree(importedPath)
            } else {
                showToast("已导入“\(WorkspacePath.name(of: importedPath))”")
            }
        } catch {
            showToast("导入文件失败：\(error.localizedDescription)")
        }
    }

    func createDocument(in folder: String? = nil, named customName: String? = nil) {
        let target = (folder?.isEmpty == false) ? folder! : targetFolderForNewItem
        do {
            let created = try store.createDocument(in: target, named: customName)
            setExpanded(target, true)
            openFileFromFileTree(created)
        } catch {
            showToast("新建文稿失败：\(error.localizedDescription)")
        }
    }

    func createDocumentAtFullPath(_ fullPath: String) {
        do {
            let created = try store.createDocumentAtFullLogicalPath(fullPath)
            openFile(created)
        } catch {
            showToast("新建文稿失败：\(error.localizedDescription)")
        }
    }

    func createFolder(in folder: String? = nil, named customName: String? = nil) {
        let target = (folder?.isEmpty == false) ? folder! : targetFolderForNewItem
        do {
            let created = try store.createFolder(in: target, named: customName)
            setExpanded(target, true)
            setExpanded(created, true)
            revealTarget = created
        } catch {
            showToast("新建文件夹失败：\(error.localizedDescription)")
        }
    }

    // MARK: 文件树长按菜单操作（拷贝/剪切/粘贴、共享、在「文件」中显示、时间线/Git）

    /// 文件树拷贝：记录内部文件剪贴板供「在此处粘贴」使用；若是文稿，同时按当前编辑模式（写作=富文本 / 行号=源码）写入系统剪贴板。
    func copyFileTreeItem(_ path: String) {
        let isFolder = store.isFolder(path)
        let name = WorkspacePath.name(of: path)
        if store.workspace(named: path)?.origin != .appDocumentsLooseFiles {
            fileClipboard = FileClipboardItem(operation: .copy, path: path)
        }
        if !isFolder {
            if store.isEditableTextFile(path) {
                let text = sessions.existingSession(for: path)?.currentText
                    ?? store.readTextFromDisk(at: path)
                    ?? ""
                if editorPreferences.showsLineNumbers {
                    UIPasteboard.general.setItems([
                        [UTType.utf8PlainText.identifier: text],
                    ], options: [:])
                    showToast("已拷贝“\(name)”（Markdown源码）")
                } else {
                    let html = RichTextHTMLRenderer.renderDocument(text)
                    var item: [String: Any] = [
                        UTType.utf8PlainText.identifier: text,
                    ]
                    if let htmlData = html.data(using: .utf8) {
                        item[UTType.html.identifier] = htmlData
                    }
                    UIPasteboard.general.setItems([item], options: [:])
                    showToast("已拷贝“\(name)”（富文本）")
                }
            } else if let url = store.url(for: path) {
                UIPasteboard.general.url = url
                showToast("已拷贝“\(name)”")
            }
        } else {
            showToast("已拷贝文件夹“\(name)”")
        }
    }

    func cutFileTreeItem(_ path: String) {
        guard !store.isRootWorkspace(path) else {
            showToast("根文件夹不支持剪切")
            return
        }
        fileClipboard = FileClipboardItem(operation: .cut, path: path)
        showToast("已剪切“\(WorkspacePath.name(of: path))”")
    }

    func canPasteFileTreeItem(intoFolder destFolder: String) -> Bool {
        guard let item = fileClipboard,
              store.isFolder(destFolder),
              (store.isFile(item.path) || store.isFolder(item.path))
        else { return false }
        if item.operation == .cut && store.isRootWorkspace(item.path) {
            return false
        }
        if store.workspace(named: item.path)?.origin == .appDocumentsLooseFiles {
            return false
        }
        if let ws = store.workspace(named: destFolder), ws.origin == .appDocumentsLooseFiles, store.isFolder(item.path) {
            return false
        }
        if store.isFolder(item.path) {
            if destFolder == item.path || destFolder.hasPrefix(item.path + "/") {
                return false
            }
        }
        if item.operation == .cut && WorkspacePath.parent(of: item.path) == destFolder {
            return false
        }
        return true
    }

    func pasteFileTreeItem(intoFolder destFolder: String) {
        guard let item = fileClipboard, canPasteFileTreeItem(intoFolder: destFolder) else { return }
        switch item.operation {
        case .copy:
            copy(paths: [item.path], toFolder: destFolder)
        case .cut:
            move(paths: [item.path], toFolder: destFolder)
            fileClipboard = nil
        }
    }

    func shareFileTreeItem(_ path: String) {
        guard let url = store.url(for: path) else {
            showToast("找不到可共享的项目")
            return
        }
        FolderPickerPresenter.presentShareSheet(for: [url])
    }

    /// 跳转到系统「文件」App 并定位到该文件夹或文件所在目录（不调用已弃用的 canOpenURL）。
    func revealInFilesApp(_ path: String) {
        guard let url = store.url(for: path) else {
            showToast("找不到磁盘位置")
            return
        }
        let targetDir = store.isFolder(path) ? url : url.deletingLastPathComponent()
        guard var components = URLComponents(url: targetDir, resolvingAgainstBaseURL: false) else {
            showToast("无法构造「文件」路径")
            return
        }
        components.scheme = "shareddocuments"
        guard let filesURL = components.url else {
            showToast("无法打开「文件」App")
            return
        }
        UIApplication.shared.open(filesURL) { [weak self] ok in
            if !ok {
                MainActor.assumeIsolated {
                    self?.showToast("无法在「文件」中打开该位置")
                }
            }
        }
    }

    /// Git / 时间线入口（阶段 2 接入 libgit2 工作台与单文件/文件夹时间线）。
    func openGitOrTimeline(for path: String, isRoot: Bool) {
        let wsName = WorkspacePath.workspace(of: path)
        let isGitRepo = store.workspace(named: wsName)?.kind == .git
        if isRoot {
            if isGitRepo {
                showToast("Git 工作台将于阶段 2 接入（libgit2）")
            } else {
                showToast("“\(wsName)”尚未初始化 Git 仓库")
            }
        } else {
            if isGitRepo {
                showToast("时间线视图将于阶段 2 随 Git 工作台一起接入")
            } else {
                showToast("当前工作区不是 Git 仓库，暂无时间线")
            }
        }
    }

    func rename(path: String, to newName: String) {
        do {
            let updated = try store.rename(path: path, to: newName)
            rewriteReferences(from: path, to: updated)
            showToast("已重命名为“\(WorkspacePath.name(of: updated))”")
        } catch {
            showToast("重命名失败：\(error.localizedDescription)")
        }
    }

    func duplicate(path: String) {
        do {
            let created = try store.duplicate(path: path)
            revealTarget = created
            showToast("已复制“\(WorkspacePath.name(of: created))”")
        } catch {
            showToast("复制失败：\(error.localizedDescription)")
        }
    }

    func move(paths: [String], toFolder dest: String) {
        do {
            let mapping = try store.move(paths: paths, toFolder: dest)
            for (old, new) in mapping { rewriteReferences(from: old, to: new) }
            setExpanded(dest, true)
            showToast("已移动\(mapping.count)项")
        } catch {
            showToast("移动失败：\(error.localizedDescription)")
        }
    }

    func copy(paths: [String], toFolder dest: String) {
        do {
            let created = try store.copy(paths: paths, toFolder: dest)
            setExpanded(dest, true)
            showToast("已拷贝\(created.count)项")
        } catch {
            showToast("拷贝失败：\(error.localizedDescription)")
        }
    }

    func delete(paths: [String]) {
        do {
            // 先丢弃并关闭对应 UIDocument，防止磁盘删除后被自动保存复活
            for p in paths { sessions.discardAndRemove(prefix: p) }
            try store.delete(paths: paths)
            for p in paths { cleanupDeletedPrefix(p) }
            if let clip = fileClipboard, paths.contains(where: { clip.path == $0 || clip.path.hasPrefix($0 + "/") }) {
                fileClipboard = nil
            }
            showToast("已删除\(paths.count)项")
        } catch {
            showToast("删除失败：\(error.localizedDescription)")
        }
    }

    // MARK: 标题与元信息

    func title(of page: TabPage) -> String {
        switch page {
        case .startPage: return "起始页"
        case .document(let path): return WorkspacePath.name(of: path)
        }
    }

    func title(of tab: BrowserTab) -> String { title(of: tab.currentPage) }

    func subtitle(of tab: BrowserTab) -> String? {
        switch tab.currentPage {
        case .startPage: return nil
        case .document(let path):
            let parent = WorkspacePath.parent(of: path)
            return parent.isEmpty ? nil : parent
        }
    }

    func kind(of page: TabPage) -> TabKind {
        switch page {
        case .startPage: return TabKind(label: "起始页", symbol: "house")
        case .document: return TabKind(label: "文稿", symbol: "doc.text")
        }
    }

    func kind(of tab: BrowserTab) -> TabKind {
        if case .document = tab.currentPage {
            switch tab.display {
            case .edit: return TabKind(label: "编辑", symbol: "doc.text")
            case .preview: return TabKind(label: "预览", symbol: "eye")
            case .split: return TabKind(label: "并排", symbol: "rectangle.split.2x1")
            }
        }
        return kind(of: tab.currentPage)
    }

    // MARK: 内部持久化与引用更新

    private func noteRecent(_ path: String) {
        recent.removeAll { $0 == path }
        recent.insert(path, at: 0)
        if recent.count > 12 { recent.removeLast() }
    }

    private func rewriteReferences(from oldPrefix: String, to newPrefix: String) {
        func map(_ p: String) -> String {
            if p == oldPrefix { return newPrefix }
            if p.hasPrefix(oldPrefix + "/") { return newPrefix + p.dropFirst(oldPrefix.count) }
            return p
        }
        sessions.closeAndRemove(path: oldPrefix)
        favorites = favorites.map(map)
        recent = recent.map(map)
        for i in tabs.indices {
            tabs[i].historyEntries = tabs[i].historyEntries.map { page in
                if case .document(let p) = page { return .document(map(p)) }
                return page
            }
        }
    }

    private func cleanupDeletedPrefix(_ prefix: String) {
        func matches(_ p: String) -> Bool { p == prefix || p.hasPrefix(prefix + "/") }
        favorites.removeAll(where: matches)
        recent.removeAll(where: matches)
        for i in tabs.indices {
            tabs[i].historyEntries = tabs[i].historyEntries.map { page in
                if case .document(let p) = page, matches(p) { return .startPage }
                return page
            }
        }
        pruneUnusedSessions()
    }

    private func saveTabs() {
        let payload = SavedTabsPayload(tabs: tabs, selectedID: selectedID)
        if let data = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(data, forKey: Self.tabsKey)
        }
    }

    private func restoreTabs() {
        guard let data = UserDefaults.standard.data(forKey: Self.tabsKey),
              let saved = try? JSONDecoder().decode(SavedTabsPayload.self, from: data),
              !saved.tabs.isEmpty
        else { return }
        let cleaned = saved.tabs.map { tab -> BrowserTab in
            var copy = tab
            copy.historyEntries = copy.historyEntries.map { page in
                if case .document(let p) = page, !store.isFile(p) { return .startPage }
                return page
            }
            if copy.historyEntries.isEmpty { copy.historyEntries = [.startPage] }
            copy.historyIndex = min(max(0, copy.historyIndex), copy.historyEntries.count - 1)
            return copy
        }
        tabs = cleaned
        if let id = saved.selectedID, cleaned.contains(where: { $0.id == id }) {
            selectedID = id
        } else {
            selectedID = cleaned[0].id
        }
    }

    private func persistPreferences() {
        let box = EditorPreferencesCodable(from: editorPreferences)
        if let data = try? JSONEncoder().encode(box) {
            UserDefaults.standard.set(data, forKey: Self.editorPrefsKey)
        }
    }
}

private struct EditorPreferencesCodable: Codable {
    var showsLineNumbers: Bool
    var lineHeightMultiple: Double
    var fontSizeOffset: Double
    var maxLineWidth: Double
    var usesOLEDBlack: Bool
    var theme: AppTheme

    init(from prefs: EditorPreferences) {
        self.showsLineNumbers = prefs.showsLineNumbers
        self.lineHeightMultiple = prefs.lineHeightMultiple
        self.fontSizeOffset = prefs.fontSizeOffset
        self.maxLineWidth = prefs.maxLineWidth
        self.usesOLEDBlack = prefs.usesOLEDBlack
        self.theme = prefs.theme
    }

    func toPreferences() -> EditorPreferences {
        EditorPreferences(
            showsLineNumbers: showsLineNumbers,
            lineHeightMultiple: lineHeightMultiple,
            fontSizeOffset: fontSizeOffset,
            maxLineWidth: maxLineWidth,
            usesOLEDBlack: usesOLEDBlack,
            theme: theme
        )
    }
}
