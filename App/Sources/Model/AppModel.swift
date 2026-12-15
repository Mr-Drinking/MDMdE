// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 正式工程状态模型（ADR-006 / ADR-007）：
//   · SharedAppStore（应用级共享）：真实磁盘工作区 WorkspaceStore、保活会话池 DocumentSessionPool、偏好设置、收藏与最近项目；
//   · WindowModel（每窗口独立）：标签页列表、选中项、最近关闭、快速打开与全文搜索、面板/弹窗与轻提示状态，彻底支持多窗口；
//   · 改名/移动/删除/卸载工作区前均先 await 会话保存与关闭，所有写盘走 NSFileCoordinator，绝不写回旧路径复活文件。

import Foundation
import MarkdownCore
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 稳定编码枚举（存储键与显示文案分离，避免改文案重置设置）

enum DocDisplay: String, Codable, Hashable, Sendable {
    case edit, preview, split
}

extension PreviewMode {
    var displayTitle: String {
        switch self {
        case .auto: return "自动（宽屏并排，窄屏页内）"
        case .inPlace: return "在当前标签页预览"
        case .split: return "并排预览（宽屏）"
        case .newTab: return "在新标签页预览"
        }
    }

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
    case parentPath
    case previousFile
    case switchTab

    var id: Self { self }

    var displayTitle: String {
        switch self {
        case .parentPath: return "返回路径上一级"
        case .previousFile: return "返回上一个文件"
        case .switchTab: return "切换标签页"
        }
    }

    init(fromStored raw: String) {
        switch raw {
        case "parentPath", "返回路径上一级": self = .parentPath
        case "previousFile", "返回上一个文件": self = .previousFile
        case "switchTab", "切换标签页": self = .switchTab
        default: self = .parentPath
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "parentPath"
        self = NavButtonBehavior(fromStored: raw)
    }

    var descriptionText: String {
        switch self {
        case .parentPath:
            return "轻点后退在文件树中返回并定位上一级目录，长按列出各级父文件夹；前进可回到刚退出的下一级，不可行时变灰。"
        case .previousFile:
            return "轻点返回或前进按钮在浏览历史中移动，长按可查看历史记录。"
        case .switchTab:
            return "轻点返回或前进按钮在相邻标签页间切换，长按可查看标签页列表；在最后一个标签页时，前进按钮会变成新建标签页。"
        }
    }
}

enum FileTreeOpenBehavior: String, CaseIterable, Identifiable, Codable, Sendable {
    case newTab
    case replaceCurrent

    var id: Self { self }

    var displayTitle: String {
        switch self {
        case .newTab: return "新建标签页"
        case .replaceCurrent: return "替换当前标签页"
        }
    }

    init(fromStored raw: String) {
        switch raw {
        case "newTab", "新建标签页": self = .newTab
        case "replaceCurrent", "替换当前标签页": self = .replaceCurrent
        default: self = .newTab
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "newTab"
        self = FileTreeOpenBehavior(fromStored: raw)
    }
}

enum QuickOpenMode: Equatable, Hashable, Sendable {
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

nonisolated struct TabHistoryEntry: Codable, Hashable, Sendable {
    var page: TabPage
    var display: DocDisplay
}

struct BrowserTab: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var historyEntries: [TabHistoryEntry]
    var historyIndex: Int
    var openerID: UUID?
    var pathForwardStack: [String]

    init(
        id: UUID = UUID(),
        historyEntries: [TabHistoryEntry] = [TabHistoryEntry(page: .startPage, display: .edit)],
        historyIndex: Int = 0,
        openerID: UUID? = nil,
        pathForwardStack: [String] = []
    ) {
        self.id = id
        self.historyEntries = historyEntries.isEmpty ? [TabHistoryEntry(page: .startPage, display: .edit)] : historyEntries
        self.historyIndex = min(max(0, historyIndex), self.historyEntries.count - 1)
        self.openerID = openerID
        self.pathForwardStack = pathForwardStack
    }

    init(page: TabPage, display: DocDisplay = .edit, openerID: UUID? = nil) {
        self.init(
            historyEntries: [TabHistoryEntry(page: page, display: display)],
            historyIndex: 0,
            openerID: openerID,
            pathForwardStack: []
        )
    }

    // 兼容旧版仅存 [TabPage] + display 的持久化格式
    private enum CodingKeys: String, CodingKey {
        case id, historyEntries, historyIndex, display, openerID, pathForwardStack
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let openerID = try c.decodeIfPresent(UUID.self, forKey: .openerID)
        let pathForwardStack = try c.decodeIfPresent([String].self, forKey: .pathForwardStack) ?? []
        let idx = try c.decodeIfPresent(Int.self, forKey: .historyIndex) ?? 0

        if let entries = try? c.decode([TabHistoryEntry].self, forKey: .historyEntries), !entries.isEmpty {
            self.init(id: id, historyEntries: entries, historyIndex: idx, openerID: openerID, pathForwardStack: pathForwardStack)
        } else if let legacyPages = try? c.decode([TabPage].self, forKey: .historyEntries), !legacyPages.isEmpty {
            let legacyDisplay = (try? c.decode(DocDisplay.self, forKey: .display)) ?? .edit
            let converted = legacyPages.enumerated().map { offset, page in
                TabHistoryEntry(page: page, display: offset == idx ? legacyDisplay : .edit)
            }
            self.init(id: id, historyEntries: converted, historyIndex: idx, openerID: openerID, pathForwardStack: pathForwardStack)
        } else {
            self.init(id: id)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(historyEntries, forKey: .historyEntries)
        try c.encode(historyIndex, forKey: .historyIndex)
        try c.encodeIfPresent(openerID, forKey: .openerID)
        try c.encode(pathForwardStack, forKey: .pathForwardStack)
    }

    var history: TabHistory<TabHistoryEntry> {
        get { TabHistory(entries: historyEntries, currentIndex: historyIndex, fallback: TabHistoryEntry(page: .startPage, display: .edit)) }
        set {
            historyEntries = newValue.entries
            historyIndex = newValue.currentIndex
        }
    }

    var currentEntry: TabHistoryEntry { history.current }
    var currentPage: TabPage { currentEntry.page }
    var display: DocDisplay {
        get { currentEntry.display }
        set {
            if historyEntries.indices.contains(historyIndex) {
                historyEntries[historyIndex].display = newValue
            }
        }
    }
    var documentPath: String? { currentPage.documentPath }
    var canGoBackInHistory: Bool { history.canGoBack }
    var canGoForwardInHistory: Bool { history.canGoForward }

    mutating func navigate(to page: TabPage, display: DocDisplay) {
        var h = history
        h.navigate(to: TabHistoryEntry(page: page, display: display))
        history = h
    }
}

private struct SavedTabsPayload: Codable {
    let tabs: [BrowserTab]
    let selectedID: UUID?
    let recentlyClosed: [BrowserTab]?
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

nonisolated struct TextHit: Identifiable, Sendable {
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

struct MoveRequest: Identifiable, Equatable {
    let id = UUID()
    let paths: [String]
}

struct PendingMoveConflict: Identifiable, Equatable {
    let id = UUID()
    let conflict: MoveConflict
    let remainingPaths: [String]
    /// 是拷贝过来（在此处粘贴拷贝的项目）而不是移动
    var isCopy = false
}

/// 文件列表里「拷贝」「剪切」的项目，给「在此处粘贴」用（剪切只能在斟酌里粘贴，系统剪贴板表达不了剪切）。
struct FileClipboardItem: Equatable, Sendable {
    enum Operation: Sendable { case copy, cut }
    let operation: Operation
    let path: String
}

struct PendingDeleteRequest: Identifiable, Equatable {
    let id = UUID()
    let paths: [String]
    let isPermanentFallback: Bool
}

struct PendingGlobalReplace: Identifiable, Equatable {
    let id = UUID()
    let needle: String
    let replacement: String
    let filePaths: [String]
    let matchCount: Int
}

enum CreateItemKind: Equatable, Sendable {
    case file
    case folder
}

struct CreateItemRequest: Identifiable, Equatable {
    let id = UUID()
    let kind: CreateItemKind
    let destination: CreateItemDestination
    let defaultName: String
    /// 由文件面板「＋」触发时在命名弹窗里提示长按文件夹可用「在此处…」。
    var showsLongPressHint: Bool = false
}

struct PendingMissingLink: Identifiable, Equatable {
    let id = UUID()
    let rawLink: String
    let suggestedPath: String?
    /// 精确路径不存在，但工作区里有仅大小写不同的现有文稿。
    var caseMismatchPath: String? = nil
    var openInNewTab: Bool = false
}

/// 关标签页或切走文稿时这一篇离不开（改动存不进原件、有冲突没处理、原件已在别处被删）：
/// 问另存一份、放弃改动（没有改动时是直接离开）还是取消。
struct PendingUnsavedClose: Identifiable {
    /// 离不开的原因，补救框按它给文案和按钮。
    enum Reason: Equatable {
        /// 改动存不进原件（原件暂时用不了、没有权限、磁盘满）。
        case saveFailed
        /// 这篇文稿有冲突还没处理。`hasLocalChanges` 为假时本机没有要保住的改动，可以直接离开，各个版本都留在磁盘上。
        case conflict(hasLocalChanges: Bool)
        /// 原件已在别处被删除或移出了工作区，改动存不回去。
        case deletedRemotely
    }

    let id = UUID()
    let path: String
    var reason: Reason = .saveFailed
    /// 这一篇处理完后接着关标签页
    let retry: () -> Void
}

struct PendingErrorAlert: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
}

/// 系统文件选择器的用途。打开是原地读写原件，导入是拷进 App（作者定，2026-12-12）。
enum FileImporterRequest: Identifiable, Equatable {
    /// 打开文件夹（原地读写，保存书签）
    case externalFolder(reauthWorkspaceID: UUID?)
    /// 打开文件（原地读写，列在「外部文稿」下）
    case externalFile
    /// 导入文件（拷进目标位置，可多选）
    case importFiles(destination: CreateItemDestination)
    /// 导入文件夹（整个拷进目标位置）
    case importFolder(destination: CreateItemDestination)

    var id: String {
        switch self {
        case .externalFolder(let w): return "folder:\(w?.uuidString ?? "new")"
        case .externalFile: return "open-file"
        case .importFiles(let d): return "import-files:\(d)"
        case .importFolder(let d): return "import-folder:\(d)"
        }
    }

    var allowsMultipleSelection: Bool {
        if case .importFiles = self { return true }
        return false
    }
}

enum AppVersion {
    static var marketing: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.3"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "4"
    }

    static var displayString: String { marketing }
}

enum ActiveSheet: Identifiable, Equatable {
    case settings
    case outline(String)
    case stats(String)
    case movePicker(MoveRequest)

    var id: String {
        switch self {
        case .settings: return "settings"
        case .outline(let p): return "outline:\(p)"
        case .stats(let p): return "stats:\(p)"
        case .movePicker(let req): return "move:\(req.id.uuidString)"
        }
    }
}

// MARK: - 应用级共享存储（跨所有窗口唯一）

@Observable
final class SharedAppStore {
    let store: WorkspaceStore
    let sessions: DocumentSessionPool
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let iCloudSync: ICloudSyncService?
    @ObservationIgnored let preferencesSync: CloudPreferencesSync?
    @ObservationIgnored private var isApplyingCloudChange = false
    /// 防止 `@Observable` 属性在 `init` 期间触发 `didSet` 误推变更。
    @ObservationIgnored private var isInitialized = false
    /// 尚未在本机磁盘出现的远端 iCloud 规范收藏路径：防止文件同步滞后期间在本机修改任意收藏时反推抹掉云端收藏。
    @ObservationIgnored private var unresolvedRemoteICloudFavorites: [String] = []
    /// 记录每条未在本机出现的远端收藏首次收到的时间，给初扫后新到的云端文件留 5 分钟同步宽限期避免误删。
    @ObservationIgnored private var unresolvedRemoteFirstSeen: [String: Date] = [:]
    /// 正在异步关闭 iCloud 云盘并驱逐本地副本，阻止并发重入与中途开关回弹。
    private(set) var isDisablingICloudDrive = false

    var iCloudState: ICloudAvailabilityState {
        store.iCloudState
    }

    /// 「同步设置与个人收藏」开关显示的状态：通过 iCloud 键值存储同步通用偏好设置（按设备类别桶隔离）与专属 iCloud 文件夹中的个人收藏。
    /// 状态跟着同步对象的阶段走（`CloudPreferencesSync.Phase`）：等云端确认、等用户选以哪边为准的时候也显示成开着，
    /// 超时、取消、换了 Apple 账号时由同步对象退回关闭。这里只在用户拨动开关时转告它。
    var syncsPreferencesWithICloud: Bool {
        didSet {
            guard oldValue != syncsPreferencesWithICloud else { return }
            guard let preferencesSync else {
                defaults.set(syncsPreferencesWithICloud, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
                return
            }
            guard preferencesSync.isEnabled != syncsPreferencesWithICloud else { return }
            if syncsPreferencesWithICloud {
                preferencesSyncPrompt = nil
                preferencesSync.enable()
            } else {
                preferencesSync.disable()
            }
        }
    }

    /// 偏好同步等用户拿主意的事，界面按它弹框（同一时刻最多一件）。
    enum PreferencesSyncPrompt: Equatable {
        /// 云端已有的设置或收藏和这台设备不一样：以云端为准、以本机为准还是取消。
        case chooseSide
        /// 等了一阵没能确认云端状态，开关已经退回关闭：重试、直接以本机开始，或者算了。
        case timedOut
        /// 换了 Apple 账号，同步已经自动关闭：提示一次。
        case accountChanged
    }

    private(set) var preferencesSyncPrompt: PreferencesSyncPrompt?
    /// 刚打开同步开关、正在确认云端已有的设置与收藏（设置页在开关旁边转圈）。
    private(set) var isConfirmingPreferencesSync = false

    /// 应用内 iCloud 云盘开关状态（关闭后回收本机已下载副本并隐藏 iCloud 容器工作区，不删云端原件）。
    var isICloudDriveEnabled: Bool {
        if let iCloudSync {
            return iCloudSync.isUserEnabled
        }
        if case .disabledByUser = store.iCloudState {
            return false
        }
        return store.isICloudContainerAvailable
    }

    var expanded: Set<String> {
        didSet { defaults.set(Array(expanded), forKey: Self.expandedKey) }
    }

    var collapsedSections: Set<String> {
        didSet { defaults.set(Array(collapsedSections), forKey: Self.collapsedSectionsKey) }
    }

    var favorites: [String] = [] {
        didSet {
            defaults.set(favorites, forKey: Self.favoritesKey)
            pushICloudFavoritesToCloudIfReady()
        }
    }

    var recent: [String] = [] {
        didSet { defaults.set(recent, forKey: Self.recentKey) }
    }

    var editorPreferences: EditorPreferences {
        didSet {
            persistPreferences()
            if oldValue.theme != editorPreferences.theme {
                applyAllWindowsInterfaceStyle()
            }
            sessions.updatePreferences(editorPreferences)
            if oldValue.theme != editorPreferences.theme || oldValue.usesOLEDBlack != editorPreferences.usesOLEDBlack {
                for win in registeredWindows {
                    win.tabSnapshots.removeAll()
                }
            }
            pushPreferencesToCloudIfNeeded()
        }
    }

    var previewMode: PreviewMode {
        didSet {
            defaults.set(previewMode.rawValue, forKey: Self.previewModeKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    var navBehavior: NavButtonBehavior {
        didSet {
            defaults.set(navBehavior.rawValue, forKey: Self.navBehaviorKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    var fileTreeOpenBehavior: FileTreeOpenBehavior {
        didSet {
            defaults.set(fileTreeOpenBehavior.rawValue, forKey: Self.fileTreeOpenBehaviorKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    var alwaysShowTabStripOnWide: Bool {
        didSet {
            defaults.set(alwaysShowTabStripOnWide, forKey: Self.alwaysShowStripKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    /// 点文稿里指向别的文稿的链接时在新标签页中打开（作者要求加的设置，2026-12-10；默认开，和原来的行为一样）
    var opensFileLinksInNewTab: Bool {
        didSet {
            defaults.set(opensFileLinksInNewTab, forKey: Self.fileLinksNewTabKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    /// 粘贴或拖入图片时保存的格式（作者定，2026-12-14：原图 / PNG / HEIF，默认原图）。
    var imagePasteFormat: ImagePasteFormat {
        didSet {
            defaults.set(imagePasteFormat.rawValue, forKey: Self.imagePasteFormatKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    /// 工具栏「＋」与起始页新建文稿/文件夹的默认位置（作者定，2026-12-14：本地 / iCloud，默认本地）。
    var defaultCreateLocation: DefaultCreateLocation {
        didSet {
            defaults.set(defaultCreateLocation.rawValue, forKey: Self.defaultCreateLocationKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    /// 「拷贝路径」写入剪贴板的格式（作者定，2026-12-14：相对路径 / 绝对路径，默认相对路径）。
    var copyPathStyle: CopyPathStyle {
        didSet {
            defaults.set(copyPathStyle.rawValue, forKey: Self.copyPathStyleKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    private struct WeakWindow {
        weak var value: WindowModel?
    }
    @ObservationIgnored private var windows: [UUID: WeakWindow] = [:]
    @ObservationIgnored private var isRescanningAsync = false
    @ObservationIgnored private var needsRescanAsync = false
    @ObservationIgnored private var iCloudStateTask: Task<Void, Never>?
    /// 用户显式打开「使用iCloud云盘」后，在容器就绪且元数据初扫完成后若缺「斟酌笔记」则自动补建。
    @ObservationIgnored private var shouldForceSeedICloudDefault = false
    @ObservationIgnored private var pendingICloudSeedAfterGather: (docsURL: URL, forceIfMissing: Bool)?
    @ObservationIgnored private var notificationObservers: [NSObjectProtocol] = []

    private static let expandedKey = "mdmde_expandedFolders_v1"
    private static let collapsedSectionsKey = "mdmde_collapsedSections_v1"
    private static let recentKey = "mdmde_recentDocuments_v1"
    private static let favoritesKey = "mdmde_favorites_v1"
    private static let previewModeKey = "mdmde_previewMode_v1"
    private static let navBehaviorKey = "mdmde_navBehavior_v1"
    private static let fileTreeOpenBehaviorKey = "mdmde_fileTreeOpenBehavior_v1"
    private static let alwaysShowStripKey = "mdmde_alwaysShowTabStrip_v1"
    private static let fileLinksNewTabKey = "mdmde_fileLinksNewTab_v1"
    private static let imagePasteFormatKey = "mdmde_imagePasteFormat_v1"
    private static let defaultCreateLocationKey = "mdmde_defaultCreateLocation_v1"
    private static let copyPathStyleKey = "mdmde_copyPathStyle_v1"

    /// 文稿链接默认在新标签页中打开（编辑器、预览的链接长按菜单据此给出另一种打开方式）。
    static var opensFileLinksInNewTabSetting: Bool {
        UserDefaults.standard.object(forKey: fileLinksNewTabKey) as? Bool ?? true
    }
    private static let editorPrefsKey = "mdmde_editorPrefs_v1"

    init(
        store: WorkspaceStore? = nil,
        defaults: UserDefaults = .standard,
        iCloudSync: ICloudSyncService? = nil,
        preferencesSync: CloudPreferencesSync? = nil
    ) {
        self.defaults = defaults
        let isDefaultProductionSetup = (store == nil && iCloudSync == nil && preferencesSync == nil)
        let storedICloudEnabled = defaults.object(forKey: ICloudSyncService.userEnabledDefaultsKey) as? Bool
        let resolvedStore = store ?? WorkspaceStore(
            defaults: defaults,
            initialICloudState: isDefaultProductionSetup ? (storedICloudEnabled == false ? .disabledByUser : .loading) : nil
        )
        self.store = resolvedStore
        self.sessions = DocumentSessionPool(store: resolvedStore)
        let resolvedICloudSync = iCloudSync ?? (isDefaultProductionSetup ? ICloudSyncService(defaults: defaults) : nil)
        let resolvedPrefSync = preferencesSync ?? (isDefaultProductionSetup ? CloudPreferencesSync(defaults: defaults) : nil)
        self.iCloudSync = resolvedICloudSync
        self.preferencesSync = resolvedPrefSync
        self.syncsPreferencesWithICloud = resolvedPrefSync?.isEnabled
            ?? (defaults.object(forKey: CloudPreferencesSync.syncEnabledDefaultsKey) as? Bool ?? false)

        let rawExpanded = defaults.stringArray(forKey: Self.expandedKey) ?? [WorkspaceStore.defaultWorkspaceName]
        expanded = Set(rawExpanded.map(resolvedStore.migrateLegacyLogicalPath).filter { !$0.isEmpty })

        // 迁移旧版分区折叠键（例如 loc:本机 / loc:local -> loc:workspace；移除已合并的 loc:git）
        let rawCollapsed = defaults.stringArray(forKey: Self.collapsedSectionsKey) ?? []
        collapsedSections = Set(rawCollapsed.compactMap { entry -> String? in
            guard entry.hasPrefix("loc:") else { return entry }
            let raw = String(entry.dropFirst(4))
            if raw == "git" || raw == "Git仓库" { return nil }
            if let section = WorkspaceSection(fromStored: raw) {
                return "loc:\(section.rawValue)"
            }
            return entry
        })

        previewMode = defaults.string(forKey: Self.previewModeKey).map(PreviewMode.init(fromStored:)) ?? .auto
        navBehavior = defaults.string(forKey: Self.navBehaviorKey).map(NavButtonBehavior.init(fromStored:)) ?? .parentPath
        fileTreeOpenBehavior = defaults.string(forKey: Self.fileTreeOpenBehaviorKey)
            .map(FileTreeOpenBehavior.init(fromStored:)) ?? .newTab
        alwaysShowTabStripOnWide = defaults.object(forKey: Self.alwaysShowStripKey) as? Bool ?? false
        opensFileLinksInNewTab = defaults.object(forKey: Self.fileLinksNewTabKey) as? Bool ?? true
        imagePasteFormat = defaults.string(forKey: Self.imagePasteFormatKey).map(ImagePasteFormat.init(fromStored:)) ?? .original
        defaultCreateLocation = defaults.string(forKey: Self.defaultCreateLocationKey)
            .map(DefaultCreateLocation.init(fromStored:)) ?? .local
        copyPathStyle = defaults.string(forKey: Self.copyPathStyleKey)
            .map(CopyPathStyle.init(fromStored:)) ?? .relative

        if let data = defaults.data(forKey: Self.editorPrefsKey),
           let decoded = try? JSONDecoder().decode(EditorPreferencesCodable.self, from: data)
        {
            editorPreferences = decoded.toPreferences()
        } else {
            editorPreferences = EditorPreferences()
        }

        // 书签暂时失效或 iCloud 容器仍在异步解析时保留对应工作区里的收藏与最近记录，同时迁移旧版虚拟根与外部路径
        let migratedFavorites = (defaults.stringArray(forKey: Self.favoritesKey) ?? [])
            .map(resolvedStore.migrateLegacyLogicalPath)
            .filter { !$0.isEmpty }
        var seenFavs: Set<String> = []
        favorites = migratedFavorites.filter { path in
            guard seenFavs.insert(path).inserted else { return false }
            return resolvedStore.isFile(path)
                || resolvedStore.isFolder(path)
                || resolvedStore.workspaceNeedsReauth(forPath: path)
                || resolvedStore.standaloneFileNeedsReauth(at: path)
                || resolvedStore.isPossiblyPendingICloudPath(path)
        }
        let migratedRecent = (defaults.stringArray(forKey: Self.recentKey) ?? [])
            .map(resolvedStore.migrateLegacyLogicalPath)
            .filter { !$0.isEmpty }
        var seenRecent: Set<String> = []
        recent = migratedRecent.filter { path in
            guard seenRecent.insert(path).inserted else { return false }
            return resolvedStore.isFile(path)
                || resolvedStore.workspaceNeedsReauth(forPath: path)
                || resolvedStore.standaloneFileNeedsReauth(at: path)
                || resolvedStore.isPossiblyPendingICloudPath(path)
        }

        if recent.isEmpty {
            let welcome = "\(WorkspaceStore.defaultWorkspaceName)/欢迎使用斟酌.md"
            if resolvedStore.isFile(welcome) {
                recent = [welcome]
            }
        }

        isInitialized = true
        wireCloudServices()

        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushAllSessionsWithBackgroundTask()
            }
        })

        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleMemoryWarning()
            }
        })
    }

    isolated deinit {
        for token in notificationObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func wireCloudServices() {
        preferencesSync?.onRemotePreferenceOverridesReceived = { [weak self] overrides in
            self?.applySyncedPreferencesOverrides(overrides)
        }
        preferencesSync?.onRemoteFavoritesReceived = { [weak self] canonicalFavorites in
            self?.mergeRemoteICloudFavorites(canonicalFavorites)
        }
        preferencesSync?.localSnapshotProvider = { [weak self] in
            self?.makePreferencesSyncLocalSnapshot()
                ?? CloudPreferencesSync.LocalSnapshot(preferences: SyncedPreferencesPayload(), canonicalFavorites: nil)
        }
        preferencesSync?.onPhaseChanged = { [weak self] in
            self?.preferencesSyncPhaseDidChange()
        }
        preferencesSync?.onAdoptCloudState = { [weak self] cloudPreferences, cloudFavorites in
            self?.adoptCloudPreferencesAndFavorites(cloudPreferences, cloudFavorites)
        }
        preferencesSync?.onInitialSyncTimedOut = { [weak self] in
            self?.preferencesSyncPrompt = .timedOut
        }
        preferencesSync?.onAccountDidChange = { [weak self] in
            self?.unresolvedRemoteICloudFavorites.removeAll()
            self?.unresolvedRemoteFirstSeen.removeAll()
        }
        preferencesSync?.onQuotaViolation = { [weak self] in
            self?.registeredWindows.first?.showToast("iCloud设置与收藏同步空间已满，请精简个人收藏后重试。")
        }
        preferencesSync?.start(initialLocalPreferences: makeSyncedPreferencesPayload())
        // App 没在运行时换了 Apple 账号（或上次换号后没来得及提示）：这次打开提示一次
        if preferencesSync?.hasPendingAccountChangedNotice == true {
            preferencesSyncPrompt = .accountChanged
        }

        iCloudSync?.onStateChanged = { [weak self] state in
            guard let self else { return }
            let previous = self.iCloudStateTask
            self.iCloudStateTask = Task { @MainActor [weak self] in
                await previous?.value
                await self?.handleICloudStateChange(state)
            }
        }
        iCloudSync?.onIdentityDidChange = { [weak self] in
            guard let self else { return }
            // 严格串行排入 iCloudStateTask，保证旧账号清理一定先于新账号容器加载完成
            let previous = self.iCloudStateTask
            self.iCloudStateTask = Task { @MainActor [weak self] in
                await previous?.value
                await self?.handleICloudIdentityChange()
            }
        }
        iCloudSync?.onInitialGatheringFinished = { [weak self] in
            guard let self else { return }
            let previous = self.iCloudStateTask
            self.iCloudStateTask = Task { @MainActor [weak self] in
                await previous?.value
                await self?.seedICloudDefaultIfPendingAfterGather()
            }
        }
        iCloudSync?.onMetadataDidUpdate = { [weak self] availabilities, needsDiskRescan in
            guard let self else { return }
            self.store.applyMetadataAvailability(availabilities)
            guard needsDiskRescan else { return }
            Task { @MainActor [weak self] in
                await self?.rescanAndCheckExternalModifications()
            }
        }
        iCloudSync?.start()
    }

    /// 等待启动期 iCloud 容器异步探测/连接完成（供冷启动从「文件」App 打开自家 iCloud 文稿时使用）。
    func waitForICloudStateResolution() async {
        guard store.isICloudContainerLoading else { return }
        let deadline = Date().addingTimeInterval(5)
        while store.isICloudContainerLoading, Date() < deadline {
            if let task = iCloudStateTask {
                await task.value
            }
            if !store.isICloudContainerLoading { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// 打开应用内 iCloud 云盘开关：触发容器解析并在就绪后自动准备「斟酌笔记」（若不存在）。
    func enableICloudDrive() {
        guard !isDisablingICloudDrive else { return }
        shouldForceSeedICloudDefault = true
        if let iCloudSync {
            iCloudSync.setUserEnabled(true)
        }
    }

    /// 关闭应用内 iCloud 云盘开关：先保存并关闭全部已打开的云端容器文稿（若有未保存或冲突则中止并返回错误），
    /// 停掉后台元数据查询后回收本机已下载的云端副本、清理本机界面中的云端标签页与记录，但不修改云端收藏与文件。
    func disableICloudDrive() async -> Error? {
        guard !isDisablingICloudDrive else {
            return FileOperationBlocked.busy("iCloud云盘")
        }
        isDisablingICloudDrive = true
        defer { isDisablingICloudDrive = false }

        let wasSyncRunning = iCloudSync?.isUserEnabled == true
        // 先停掉启动/后台容器探测与元数据查询并等在途状态切换落定，防止关闭中途并发切回 `.available` 并打开云端会话
        iCloudSync?.stopMetadataQueryImmediately()
        await iCloudStateTask?.value

        let evictTargetURL: URL?
        if let current = store.iCloudDocumentsDirectoryURL {
            evictTargetURL = current
        } else if let iCloudSync {
            evictTargetURL = await iCloudSync.resolveExistingContainerDocumentsURLReadOnly()
        } else {
            evictTargetURL = nil
        }

        let iCloudRoots = store.workspaces.filter(\.isICloudContainerWorkspace).map(\.name)
            + store.rootLooseFiles(in: .iCloud)
        let activeICloudSessions = sessions.allSessionPaths().filter { WorkspacePath.isICloudContainerPath($0) }
        let pathsToClose = Array(Set(iCloudRoots + activeICloudSessions))

        do {
            try await sessions.withClosedDocuments(at: pathsToClose) {
                iCloudSync?.stopMetadataQueryImmediately()
                pendingICloudSeedAfterGather = nil
                await store.evictLocalICloudCopies(explicitDirectory: evictTargetURL)
                clearLocalICloudContainerReferencesWithoutPushingFavorites(roots: pathsToClose)
                if let iCloudSync {
                    iCloudSync.setUserEnabled(false)
                    await iCloudStateTask?.value
                } else {
                    await store.updateICloudState(.disabledByUser)
                }
            }
            return nil
        } catch {
            if wasSyncRunning {
                iCloudSync?.refreshContainer()
            }
            return error
        }
    }

    private func handleICloudIdentityChange() async {
        unresolvedRemoteICloudFavorites.removeAll()
        unresolvedRemoteFirstSeen.removeAll()
        pendingICloudSeedAfterGather = nil
        store.resetICloudSeededFlag()
        let iCloudRoots = store.workspaces.filter(\.isICloudContainerWorkspace).map(\.name)
            + store.rootLooseFiles(in: .iCloud)
        let activeICloudSessions = sessions.allSessionPaths().filter { WorkspacePath.isICloudContainerPath($0) }
        let pathsToClose = Array(Set(iCloudRoots + activeICloudSessions))
        // 换号后旧账号可能已无法写盘，强制关闭或放弃旧会话，绝不让旧会话滞留池中毒化新账号
        await sessions.forceCloseOrDiscard(at: pathsToClose)
        clearLocalICloudContainerReferencesWithoutPushingFavorites(roots: pathsToClose)
    }

    private func clearLocalICloudContainerReferencesWithoutPushingFavorites(roots: [String]) {
        unresolvedRemoteICloudFavorites.removeAll()
        unresolvedRemoteFirstSeen.removeAll()
        let matchesICloud: (String) -> Bool = { path in
            WorkspacePath.isICloudContainerPath(path)
                || roots.contains(where: { WorkspacePathMigration.matches(path, prefix: $0) })
        }
        sessions.forgetSnapshots(matching: matchesICloud)
        // 只清除本机展示列表里的云端收藏，绝不借此把空数组反推到 KVS 清空其他设备
        isApplyingCloudChange = true
        favorites.removeAll(where: matchesICloud)
        isApplyingCloudChange = false

        recent.removeAll(where: matchesICloud)
        expanded = Set(expanded.filter { !matchesICloud($0) })
        if registeredWindows.isEmpty {
            // 冷启动即发生 Apple ID 切换时，WindowModel 尚未挂载，需直接清理持久化的旧账号 iCloud 标签页
            WindowModel.scrubPersistedICloudTabs(in: defaults)
        } else {
            for win in registeredWindows {
                for root in roots {
                    win.cleanupWindowDeletedPrefix(root)
                }
                win.cleanupICloudContainerPaths()
            }
        }
        pruneAllUnusedSessions()
    }

    private func handleICloudStateChange(_ state: ICloudAvailabilityState) async {
        let oldNames = Set(store.workspaces.map(\.name))
        if case .available(let docsURL) = state {
            let forceSeed = shouldForceSeedICloudDefault
            shouldForceSeedICloudDefault = false
            // 若元数据查询已启用且尚未完成初扫，延后到初扫结束后再判是否新建「斟酌笔记」，避免二号设备抢建撞出「斟酌笔记 2」
            if let sync = iCloudSync, sync.monitorsMetadataQuery, !sync.hasFinishedInitialGathering {
                pendingICloudSeedAfterGather = (docsURL, forceSeed)
            } else {
                await store.ensureICloudDefaultWorkspaceSeeded(at: docsURL, forceIfMissing: forceSeed)
            }
        } else {
            pendingICloudSeedAfterGather = nil
        }
        await store.updateICloudState(state)
        let newICloudWorkspaces = store.workspaces.filter { $0.isICloud && !oldNames.contains($0.name) }
        if !newICloudWorkspaces.isEmpty {
            setLocationSectionExpanded(.iCloud, true)
            if newICloudWorkspaces.contains(where: { $0.name == WorkspaceStore.iCloudDefaultWorkspacePath }) {
                setExpanded(WorkspaceStore.iCloudDefaultWorkspacePath, true)
            }
        }
        if !state.isLoading {
            pruneStalePathsAfterICloudResolution()
        }
        if state.isAvailable {
            if let remoteFavs = preferencesSync?.remoteCanonicalFavorites {
                mergeRemoteICloudFavorites(remoteFavs)
            } else if preferencesSync?.hasReceivedInitialCloudState == true {
                pushICloudFavoritesToCloudIfReady()
            }
        }
        await sessions.checkExternalModifications()
        sessions.retryRecoveredCloudSessions()
    }

    private func seedICloudDefaultIfPendingAfterGather() async {
        guard let pending = pendingICloudSeedAfterGather, store.isICloudContainerAvailable else { return }
        pendingICloudSeedAfterGather = nil
        await store.ensureICloudDefaultWorkspaceSeeded(at: pending.docsURL, forceIfMissing: pending.forceIfMissing)
        await store.rescanAllWorkspacesAsync()
        if store.hasICloudDefaultWorkspace {
            setLocationSectionExpanded(.iCloud, true)
            setExpanded(WorkspaceStore.iCloudDefaultWorkspacePath, true)
        }
    }

    /// 另一台设备或「文件」App 在外部改名/移动已打开文稿时，重扫工作区并无损迁移会话、标签页与收藏路径，杜绝双 UIDocument 互写。
    func handleExternalDocumentMove(oldPath: String, newURL: URL) async {
        if store.isStandaloneFile(at: oldPath) {
            if let newPath = await store.migrateStandaloneExternalMove(from: oldPath, to: newURL) {
                if newPath != oldPath {
                    sessions.migrateActiveSession(from: oldPath, to: newPath)
                    broadcastPathRewrite(from: oldPath, to: newPath)
                }
            } else if let session = sessions.rawSession(for: oldPath) {
                session.markDeletedRemotely()
            }
            return
        }
        await store.rescanAllWorkspacesAsync()
        if let newPath = store.existingLogicalPath(forFileURL: newURL) {
            guard newPath != oldPath else { return }
            sessions.migrateActiveSession(from: oldPath, to: newPath)
            broadcastPathRewrite(from: oldPath, to: newPath)
        } else if let session = sessions.rawSession(for: oldPath) {
            session.markDeletedRemotely()
        }
    }

    /// iCloud 容器异步解析结束后，清理启动加载期暂保但实际已不存在（或 iCloud 不可用）的收藏、最近记录、打开标签页与最近关闭标签页。
    private func pruneStalePathsAfterICloudResolution() {
        let validFavorites = favorites.filter {
            store.isFile($0)
                || store.isFolder($0)
                || store.workspaceNeedsReauth(forPath: $0)
                || store.standaloneFileNeedsReauth(at: $0)
        }
        if validFavorites != favorites {
            isApplyingCloudChange = true
            favorites = validFavorites
            isApplyingCloudChange = false
        }
        let validRecent = recent.filter {
            store.isFile($0)
                || store.workspaceNeedsReauth(forPath: $0)
                || store.standaloneFileNeedsReauth(at: $0)
        }
        if validRecent != recent {
            recent = validRecent
        }
        for win in registeredWindows {
            win.pruneStaleICloudTabs()
            win.pruneStaleRecentlyClosed()
        }
    }

    func makeSyncedPreferencesPayload() -> SyncedPreferencesPayload {
        SyncedPreferencesPayload(
            showsLineNumbers: editorPreferences.showsLineNumbers,
            lineHeightMultiple: editorPreferences.lineHeightMultiple,
            fontSizeOffset: editorPreferences.fontSizeOffset,
            maxLineWidth: editorPreferences.maxLineWidth,
            usesOLEDBlack: editorPreferences.usesOLEDBlack,
            themeRaw: editorPreferences.theme.rawValue,
            previewModeRaw: previewMode.rawValue,
            navBehaviorRaw: navBehavior.rawValue,
            fileTreeOpenBehaviorRaw: fileTreeOpenBehavior.rawValue,
            opensFileLinksInNewTab: opensFileLinksInNewTab,
            alwaysShowTabStripOnWide: alwaysShowTabStripOnWide,
            imagePasteFormatRaw: imagePasteFormat.rawValue,
            defaultCreateLocationRaw: defaultCreateLocation.rawValue,
            copyPathStyleRaw: copyPathStyle.rawValue
        )
    }

    private func applySyncedPreferencesOverrides(_ overrides: [SyncedPreferenceField: SyncedPreferenceValue]) {
        let merged = makeSyncedPreferencesPayload().applying(overrides)
        applySyncedPreferences(merged)
    }

    private func applySyncedPreferences(_ payload: SyncedPreferencesPayload) {
        isApplyingCloudChange = true
        defer { isApplyingCloudChange = false }

        let nextEditor = EditorPreferences(
            showsLineNumbers: payload.showsLineNumbers,
            lineHeightMultiple: payload.lineHeightMultiple,
            fontSizeOffset: payload.fontSizeOffset,
            maxLineWidth: payload.maxLineWidth,
            usesOLEDBlack: payload.usesOLEDBlack,
            theme: AppTheme(fromStored: payload.themeRaw)
        )
        if editorPreferences != nextEditor { editorPreferences = nextEditor }

        let nextPreview = PreviewMode(fromStored: payload.previewModeRaw)
        if previewMode != nextPreview { previewMode = nextPreview }

        let nextNav = NavButtonBehavior(fromStored: payload.navBehaviorRaw)
        if navBehavior != nextNav { navBehavior = nextNav }

        let nextOpenBehavior = FileTreeOpenBehavior(fromStored: payload.fileTreeOpenBehaviorRaw)
        if fileTreeOpenBehavior != nextOpenBehavior { fileTreeOpenBehavior = nextOpenBehavior }

        if opensFileLinksInNewTab != payload.opensFileLinksInNewTab {
            opensFileLinksInNewTab = payload.opensFileLinksInNewTab
        }
        if alwaysShowTabStripOnWide != payload.alwaysShowTabStripOnWide {
            alwaysShowTabStripOnWide = payload.alwaysShowTabStripOnWide
        }

        let nextPasteFormat = ImagePasteFormat(fromStored: payload.imagePasteFormatRaw)
        if imagePasteFormat != nextPasteFormat { imagePasteFormat = nextPasteFormat }

        let nextCreateLocation = DefaultCreateLocation(fromStored: payload.defaultCreateLocationRaw)
        if defaultCreateLocation != nextCreateLocation { defaultCreateLocation = nextCreateLocation }

        let nextCopyStyle = CopyPathStyle(fromStored: payload.copyPathStyleRaw)
        if copyPathStyle != nextCopyStyle { copyPathStyle = nextCopyStyle }
    }

    /// 本机此刻的设置与 iCloud 个人收藏，给偏好同步在云端状态到达时拿来比（每次现取，不缓存）。
    private func makePreferencesSyncLocalSnapshot() -> CloudPreferencesSync.LocalSnapshot {
        let canonicalFavorites: [String]? = store.isICloudContainerAvailable
            ? ICloudFavoriteCodec.extractCanonicalFavorites(
                from: favorites,
                roots: store.iCloudRootMappings(),
                preservingUnresolved: unresolvedRemoteICloudFavorites
            )
            : nil
        return CloudPreferencesSync.LocalSnapshot(
            preferences: makeSyncedPreferencesPayload(),
            canonicalFavorites: canonicalFavorites
        )
    }

    /// 同步对象换了阶段：开关的显示状态和要不要弹框都跟着它走。
    private func preferencesSyncPhaseDidChange() {
        guard let preferencesSync else { return }
        if syncsPreferencesWithICloud != preferencesSync.isEnabled {
            syncsPreferencesWithICloud = preferencesSync.isEnabled
        }
        if isConfirmingPreferencesSync != preferencesSync.isAwaitingInitialSync {
            isConfirmingPreferencesSync = preferencesSync.isAwaitingInitialSync
        }
        switch preferencesSync.phase {
        case .awaitingResolution:
            preferencesSyncPrompt = .chooseSide
        case .awaitingInitialSync, .active:
            preferencesSyncPrompt = nil
        case .disabled:
            // 还没落到本机磁盘的云端收藏只在同步期间有意义
            unresolvedRemoteICloudFavorites.removeAll()
            unresolvedRemoteFirstSeen.removeAll()
            if preferencesSyncPrompt == .chooseSide { preferencesSyncPrompt = nil }
            if preferencesSyncPrompt == nil, preferencesSync.hasPendingAccountChangedNotice {
                preferencesSyncPrompt = .accountChanged
            }
        }
    }

    /// 用户选了以云端为准：云端的整套设置套到本机，云端的收藏换掉本机的 iCloud 收藏（本机工作区、外部文件夹里的收藏不动）。
    private func adoptCloudPreferencesAndFavorites(_ cloudPreferences: SyncedPreferencesPayload, _ cloudFavorites: [String]?) {
        applySyncedPreferences(cloudPreferences)
        mergeRemoteICloudFavorites(cloudFavorites ?? [])
    }

    /// 差异选择弹框里的选择。
    func resolvePreferencesSync(_ choice: CloudPreferencesSync.InitialSyncChoice) {
        preferencesSync?.resolveInitialSync(choice)
    }

    /// 超时弹框里的「重试」。
    func retryPreferencesSync() {
        preferencesSyncPrompt = nil
        syncsPreferencesWithICloud = true
    }

    /// 超时弹框里的「以本机开始同步」：云端状态没确认到，用户确定云端没有要留的东西。
    func startPreferencesSyncFromLocal() {
        preferencesSyncPrompt = nil
        preferencesSync?.startFromLocalWithoutConfirmation()
    }

    /// 超时提示、换号提示看过了。只收起正在显示的那一种：收起旧弹框的回调来得晚时，不会把紧接着出现的另一个弹框一起收掉。
    /// 差异选择不能这样收起，只能由它的三个按钮回答（`resolvePreferencesSync`）。
    func acknowledgePreferencesSyncPrompt(_ prompt: PreferencesSyncPrompt) {
        guard preferencesSyncPrompt == prompt else { return }
        switch prompt {
        case .chooseSide:
            return
        case .accountChanged:
            preferencesSync?.clearAccountChangedNotice()
        case .timedOut:
            break
        }
        preferencesSyncPrompt = nil
    }

    private func mergeRemoteICloudFavorites(_ remoteCanonicalFavorites: [String]) {
        guard syncsPreferencesWithICloud else { return }
        let finishedInitialGather = iCloudSync?.hasFinishedInitialGathering ?? false
        let now = Date()
        let result = ICloudFavoriteCodec.mergeFavoritesDetailed(
            localFavorites: favorites,
            remoteCanonicalFavorites: remoteCanonicalFavorites,
            roots: store.iCloudRootMappings(),
            isPendingICloudLoad: store.isICloudContainerLoading,
            preservesUnresolved: true,
            resolveExistingLocalPath: { [store] path in
                store.existingPathMatchingCaseInsensitively(path)
            }
        )
        let graceSeconds: TimeInterval = 300
        var keptUnresolved: [String] = []
        let activeUnresolvedSet = Set(result.unresolvedRemoteCanonicalFavorites)
        unresolvedRemoteFirstSeen = unresolvedRemoteFirstSeen.filter { activeUnresolvedSet.contains($0.key) }
        for item in result.unresolvedRemoteCanonicalFavorites {
            let firstSeen = unresolvedRemoteFirstSeen[item] ?? now
            unresolvedRemoteFirstSeen[item] = firstSeen
            if !finishedInitialGather || now.timeIntervalSince(firstSeen) < graceSeconds {
                keptUnresolved.append(item)
            }
        }
        unresolvedRemoteICloudFavorites = keptUnresolved
        guard result.mergedFavorites != favorites else { return }
        isApplyingCloudChange = true
        defer { isApplyingCloudChange = false }
        favorites = result.mergedFavorites
    }

    private func pushPreferencesToCloudIfNeeded() {
        guard isInitialized, syncsPreferencesWithICloud, !isApplyingCloudChange else { return }
        preferencesSync?.pushPreferencesIfNeeded(makeSyncedPreferencesPayload())
    }

    private func pushICloudFavoritesToCloudIfReady() {
        guard isInitialized,
              syncsPreferencesWithICloud,
              !isApplyingCloudChange,
              !store.isICloudContainerLoading,
              store.isICloudContainerAvailable
        else { return }
        let canonical = ICloudFavoriteCodec.extractCanonicalFavorites(
            from: favorites,
            roots: store.iCloudRootMappings(),
            preservingUnresolved: unresolvedRemoteICloudFavorites
        )
        // 云端尚未建立收藏记录时绝不把空数组推上去，防止新设备在首次拉取前或只改本机收藏时清空其他设备
        if canonical.isEmpty, preferencesSync?.remoteCanonicalFavorites == nil {
            return
        }
        preferencesSync?.pushICloudFavoritesIfNeeded(canonical)
    }

    func handleAppDidBecomeActive() {
        iCloudSync?.resumeMonitoring()
        if syncsPreferencesWithICloud {
            preferencesSync?.pullFromCloud()
        }
    }

    func handleSceneDidEnterBackground(leavingScene: UIWindowScene?) {
        // iPad 多窗口下只有所有窗口都离开前台时才暂停全局 iCloud 监听，避免关闭一个窗口停掉另一前台窗口的更新
        let hasOtherForegroundScene = UIApplication.shared.connectedScenes.contains { scene in
            guard let windowScene = scene as? UIWindowScene else { return false }
            if let leavingScene, windowScene === leavingScene { return false }
            return windowScene.activationState == .foregroundActive || windowScene.activationState == .foregroundInactive
        }
        guard !hasOtherForegroundScene else { return }
        iCloudSync?.pauseMonitoring()
    }

    var registeredWindows: [WindowModel] {
        windows.values.compactMap(\.value)
    }

    var isPrimaryWindowUnclaimed: Bool {
        registeredWindows.isEmpty
    }

    func registerWindow(_ win: WindowModel) {
        windows = windows.filter { $0.value.value != nil }
        windows[win.windowID] = WeakWindow(value: win)
    }

    func unregisterWindow(_ id: UUID) {
        let closingWindow = windows.removeValue(forKey: id)?.value
        let wasPrimary = closingWindow?.isPrimaryTabPersistence == true
        sessions.snapshotAllAndPersist()
        sessions.releaseControllers(forClosedWindow: id)
        if wasPrimary, let successor = registeredWindows.first {
            successor.promoteToPrimaryTabPersistence()
        }
        pruneAllUnusedSessions()
    }

    func activeWindowForIncomingURL() -> WindowModel? {
        let list = registeredWindows
        if let keyWin = list.first(where: { $0.windowScene?.activationState == .foregroundActive }) {
            return keyWin
        }
        return list.first
    }

    func applyAllWindowsInterfaceStyle() {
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

    func handleMemoryWarning() {
        for win in registeredWindows {
            win.tabSnapshots.removeAll()
        }
        pruneAllUnusedSessions()
    }

    func flushAllSessionsWithBackgroundTask() {
        for win in registeredWindows {
            win.saveTabs()
        }
        var bgTaskID: UIBackgroundTaskIdentifier = .invalid
        bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "MDMdESaveAll") {
            if bgTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(bgTaskID)
                bgTaskID = .invalid
            }
        }
        Task { @MainActor [weak self] in
            if let self {
                await self.sessions.flushAllSaves()
            }
            if bgTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(bgTaskID)
                bgTaskID = .invalid
            }
        }
    }

    func rescanAndCheckExternalModifications() async {
        needsRescanAsync = true
        guard !isRescanningAsync else { return }
        isRescanningAsync = true
        defer { isRescanningAsync = false }

        repeat {
            needsRescanAsync = false
            let oldWorkspaces = Set(store.workspaces.map(\.name))
            await store.rescanAllWorkspacesAsync()
            let newWorkspaces = store.workspaces.filter { !oldWorkspaces.contains($0.name) }
            for ws in newWorkspaces {
                setLocationSectionExpanded(ws.section, true)
            }
            // 新同步下来的云端文件就位或初扫完成时，重新合并并清理已不存在的远端收藏
            if syncsPreferencesWithICloud,
               store.isICloudContainerAvailable,
               let remoteFavs = preferencesSync?.remoteCanonicalFavorites,
               (!unresolvedRemoteICloudFavorites.isEmpty || (iCloudSync?.hasFinishedInitialGathering == true))
            {
                mergeRemoteICloudFavorites(remoteFavs)
            }
            await sessions.checkExternalModifications()
            sessions.retryRecoveredCloudSessions()
        } while needsRescanAsync
    }

    func pruneAllUnusedSessions() {
        var activePaths: Set<String> = []
        var activeWindows: Set<UUID> = []
        for win in registeredWindows {
            activeWindows.insert(win.windowID)
            for tab in win.tabs {
                if let p = tab.documentPath { activePaths.insert(p) }
            }
        }
        sessions.pruneUnused(keeping: activePaths, activeWindowIDs: activeWindows) { [weak self] path in
            guard let self else { return true }
            return !self.registeredWindows.contains { $0.tabs.contains { $0.documentPath == path } }
        }
    }

    func isLocationSectionExpanded(_ section: WorkspaceSection) -> Bool {
        !collapsedSections.contains("loc:\(section.rawValue)")
    }

    func setLocationSectionExpanded(_ section: WorkspaceSection, _ isExpanded: Bool) {
        let key = "loc:\(section.rawValue)"
        if isExpanded { collapsedSections.remove(key) } else { collapsedSections.insert(key) }
    }

    func setExpanded(_ folder: String, _ isExpanded: Bool) {
        if isExpanded { expanded.insert(folder) } else { expanded.remove(folder) }
    }

    func isFavorite(_ path: String) -> Bool { favorites.contains(path) }

    func noteRecent(_ path: String) {
        recent.removeAll { $0 == path }
        recent.insert(path, at: 0)
        if recent.count > 12 { recent.removeLast() }
    }

    func broadcastPathRewrite(from oldPrefix: String, to newPrefix: String) {
        let nextFavorites = WorkspacePathMigration.rewriteList(favorites, from: oldPrefix, to: newPrefix)
        if nextFavorites != favorites {
            favorites = nextFavorites
        }
        let nextRecent = WorkspacePathMigration.rewriteList(recent, from: oldPrefix, to: newPrefix)
        if nextRecent != recent {
            recent = nextRecent
        }
        let nextExpanded = WorkspacePathMigration.rewriteSet(expanded, from: oldPrefix, to: newPrefix)
        if nextExpanded != expanded {
            expanded = nextExpanded
        }
        sessions.migrateSnapshots(from: oldPrefix, to: newPrefix)
        for win in registeredWindows {
            win.rewriteWindowReferences(from: oldPrefix, to: newPrefix)
        }
    }

    func broadcastDeletedPrefix(_ prefix: String) {
        sessions.forgetSnapshots(under: prefix)
        let matches: (String) -> Bool = { WorkspacePathMigration.matches($0, prefix: prefix) }
        let nextFavorites = favorites.filter { !matches($0) }
        if nextFavorites != favorites {
            favorites = nextFavorites
        }
        let nextRecent = recent.filter { !matches($0) }
        if nextRecent != recent {
            recent = nextRecent
        }
        let nextExpanded = Set(expanded.filter { !matches($0) })
        if nextExpanded != expanded {
            expanded = nextExpanded
        }
        for win in registeredWindows {
            win.cleanupWindowDeletedPrefix(prefix)
        }
        pruneAllUnusedSessions()
    }

    private func persistPreferences() {
        let box = EditorPreferencesCodable(from: editorPreferences)
        if let data = try? JSONEncoder().encode(box) {
            defaults.set(data, forKey: Self.editorPrefsKey)
        }
    }
}

// MARK: - 按窗口独立的状态与操作模型

@Observable
final class WindowModel {
    /// 窄屏常驻文件面板最低一档的高度：只露出拖动条和底部的控制栏（实验 08，作者定 80pt）。
    static let collapsedFileSheetHeight: CGFloat = 80
    static let collapsedFileSheetDetent = PresentationDetent.height(collapsedFileSheetHeight)

    let windowID: UUID
    let shared: SharedAppStore
    private var persistsPrimaryTabs: Bool

    var isPrimaryTabPersistence: Bool { persistsPrimaryTabs }

    func promoteToPrimaryTabPersistence() {
        persistsPrimaryTabs = true
        saveTabs()
    }

    weak var windowScene: UIWindowScene?

    var store: WorkspaceStore { shared.store }
    var sessions: DocumentSessionPool { shared.sessions }

    var editorPreferences: EditorPreferences {
        get { shared.editorPreferences }
        set { shared.editorPreferences = newValue }
    }
    var previewMode: PreviewMode {
        get { shared.previewMode }
        set { shared.previewMode = newValue }
    }
    var navBehavior: NavButtonBehavior {
        get { shared.navBehavior }
        set { shared.navBehavior = newValue }
    }
    var fileTreeOpenBehavior: FileTreeOpenBehavior {
        get { shared.fileTreeOpenBehavior }
        set { shared.fileTreeOpenBehavior = newValue }
    }
    var opensFileLinksInNewTab: Bool {
        get { shared.opensFileLinksInNewTab }
        set { shared.opensFileLinksInNewTab = newValue }
    }

    var alwaysShowTabStripOnWide: Bool {
        get { shared.alwaysShowTabStripOnWide }
        set { shared.alwaysShowTabStripOnWide = newValue }
    }
    var imagePasteFormat: ImagePasteFormat {
        get { shared.imagePasteFormat }
        set { shared.imagePasteFormat = newValue }
    }
    var defaultCreateLocation: DefaultCreateLocation {
        get { shared.defaultCreateLocation }
        set { shared.defaultCreateLocation = newValue }
    }
    /// 是否允许将默认新建位置设为 iCloud（仅在专属 iCloud 容器可用时开放）。
    var canCreateInICloud: Bool {
        store.isICloudContainerAvailable
    }
    /// 当前实际生效的默认新建位置：iCloud 不可用或已关闭时始终落回本地。
    var effectiveDefaultCreateLocation: DefaultCreateLocation {
        canCreateInICloud ? defaultCreateLocation : .local
    }
    var copyPathStyle: CopyPathStyle {
        get { shared.copyPathStyle }
        set { shared.copyPathStyle = newValue }
    }
    var syncsPreferencesWithICloud: Bool {
        get { shared.syncsPreferencesWithICloud }
        set { shared.syncsPreferencesWithICloud = newValue }
    }

    /// 偏好同步等用户拿主意的事（差异选择、超时、换号提示）。设置面板开着时由它来弹，否则由主界面弹。
    var preferencesSyncPrompt: SharedAppStore.PreferencesSyncPrompt? { shared.preferencesSyncPrompt }
    var isConfirmingPreferencesSync: Bool { shared.isConfirmingPreferencesSync }
    func resolvePreferencesSync(_ choice: CloudPreferencesSync.InitialSyncChoice) { shared.resolvePreferencesSync(choice) }
    func retryPreferencesSync() { shared.retryPreferencesSync() }
    func startPreferencesSyncFromLocal() { shared.startPreferencesSyncFromLocal() }
    func acknowledgePreferencesSyncPrompt(_ prompt: SharedAppStore.PreferencesSyncPrompt) {
        shared.acknowledgePreferencesSyncPrompt(prompt)
    }
    var isICloudDriveEnabled: Bool {
        shared.isICloudDriveEnabled
    }
    var isDisablingICloudDrive: Bool {
        shared.isDisablingICloudDrive
    }
    var iCloudState: ICloudAvailabilityState {
        shared.iCloudState
    }

    func enableICloudDrive() {
        shared.enableICloudDrive()
    }

    func disableICloudDrive() async -> Error? {
        await shared.disableICloudDrive()
    }

    func displayPath(of path: String) -> String {
        store.displayPath(of: path)
    }

    func displayParent(of path: String) -> String {
        store.displayParent(of: path)
    }

    func copyablePath(of path: String) -> String {
        WorkspacePath.copyablePath(
            of: path,
            scopePrefix: store.displayScopePrefix(for: path),
            style: copyPathStyle
        )
    }
    var expanded: Set<String> {
        get { shared.expanded }
        set { shared.expanded = newValue }
    }
    var favorites: [String] {
        get { shared.favorites }
        set { shared.favorites = newValue }
    }
    var recent: [String] {
        get { shared.recent }
        set { shared.recent = newValue }
    }

    // MARK: 本窗口标签页与历史（独立状态，支持多窗口同时浏览不同文档）

    var tabs: [BrowserTab] = [] {
        didSet { saveTabs() }
    }

    var selectedID: UUID {
        didSet { saveTabs() }
    }

    var recentlyClosed: [BrowserTab] = [] {
        didSet { saveTabs() }
    }

    var revealTarget: String?
    /// 文件列表里高亮的那一行（修复重构计划 2B，Q1）。外接键盘的上下方向键只移动它，按回车才打开；
    /// 点按某一行时跟到那一行，当前文稿变了（打开别的文稿、切标签页、改名、删除）时回到当前文稿（`FileTreePanel`）
    var fileTreeHighlight: String?
    var lastOpenedFolder: String = ""

    /// 焦点在文件列表里时按回车：打开高亮的那一篇（修复重构计划 2B，Q1）。没有高亮、高亮的已经不是文件时什么都不做，返回 false。
    @discardableResult
    func openFileTreeHighlight() -> Bool {
        guard let path = fileTreeHighlight, store.isFile(path) else { return false }
        openFileFromFileTree(path)
        return true
    }

    // MARK: 界面交互状态

    var quickOpenMode: QuickOpenMode = .files
    var isAddressEditing = false
    var pendingFindPath: String?
    var addressQuery = ""
    var addressOriginal = ""
    var searchHits: [TextHit] = []
    var isSearchingText = false
    var isPreparingGlobalReplace = false

    /// 窄屏常驻文件底栏 sheet 及其当前高度档位；宽屏侧边栏可见性。
    var showsOverview = false {
        didSet { if showsOverview { dismissKeyboard() } }
    }
    var fileTreeDetent: PresentationDetent = WindowModel.collapsedFileSheetDetent
    var columnVisibility: NavigationSplitViewVisibility
    /// 横屏手机（紧凑高度）的浮层边栏开合，默认收起，不写进 iPad 的记忆。
    var compactHeightSidebarVisibility: NavigationSplitViewVisibility = .detailOnly

    /// 边栏此刻是否展开（顶栏边栏按钮的朗读用）：紧凑高度看浮层边栏，否则看 iPad 记住的状态。
    func isSidebarShown(compactHeight: Bool) -> Bool {
        (compactHeight ? compactHeightSidebarVisibility : columnVisibility) != .detailOnly
    }

    var activeSheet: ActiveSheet?
    /// 窄屏常驻文件面板退场后再弹出的顶层表单（设置、大纲、统计、移动）：不挂在常驻面板上，转屏时不消失重现。
    var pendingActiveSheet: ActiveSheet?
    /// 窄屏常驻文件面板当前是否挂载在视图层级中（由 WorkspaceShell 维护）。
    @ObservationIgnored var isPersistentSheetMounted = false
    var createItemRequest: CreateItemRequest?
    var renameRequest: RenameRequest?
    var pendingMoveConflict: PendingMoveConflict?
    var pendingDeleteRequest: PendingDeleteRequest?
    var pendingRemoveWorkspace: String?
    var pendingDeleteAppFolder: String?
    var pendingExternalURL: URL?
    var pendingMissingLocalLink: PendingMissingLink?
    var pendingGlobalReplace: PendingGlobalReplace?
    var pendingErrorAlert: PendingErrorAlert?
    var pendingUnsavedClose: PendingUnsavedClose?
    /// 文稿内冲突「重新载入磁盘版本」确认弹窗目标路径（挂在 WindowModals，避免和窄屏常驻文件面板抢呈现层级）。
    var pendingConflictReloadPath: String?
    /// 文稿内非 UTF-8「转为 UTF-8 并编辑」确认弹窗目标路径（挂在 WindowModals）。
    var pendingUTF8ConvertPath: String?
    /// 关外部文稿的标签页前正在存盘：存不进时紧接着要问「改动存不进」，这段时间常驻文件面板不随键盘收起而弹出
    private(set) var isSavingBeforeClose = false
    /// 系统共享表单正在准备或显示：钉住窄屏常驻文件面板，免得共享扩展里弹键盘把面板和共享表单一起带走。
    private(set) var isPresentingShareSheet = false
    var fileImporterRequest: FileImporterRequest?
    /// 用系统快速查看打开的非文本文件（SVG、图片、PDF 等）。
    var quickLookURL: URL? {
        didSet { quickLookAccess = quickLookURL.map(SecurityScopedFileAccess.init) }
    }
    @ObservationIgnored private var quickLookAccess: SecurityScopedFileAccess?
    /// 文件列表里拷贝、剪切的项目（在此处粘贴）
    private(set) var fileClipboard: FileClipboardItem?
    @ObservationIgnored private var pendingCopy: Task<Void, Never>?
    var toastMessage: String?

    /// 标签页总览的卡片缩略图（起始页、编辑器或预览的纯内容画面，裁掉了顶栏后面那一截，不含悬浮栏和总览本身）。
    var tabSnapshots: [UUID: UIImage] = [:]
    /// 起始页纯内容截图钩子（由 StartPageSnapshotHost 注册）。
    @ObservationIgnored var startPageSnapshotProvider: ((TabSnapshotQuality) -> TabContentSnapshot?)?
    /// 打开总览时拍下的当前页全分辨率截图，只给总览的开合过渡用；总览关上后释放（TabOverviewHost）。
    @ObservationIgnored var overviewTransitionSnapshot: OverviewTransitionSnapshot?
    /// 最近一次截图时内容区在窗口里的位置，没有过渡截图时拿它当整页的位置。
    @ObservationIgnored var lastContentFrameInWindow: CGRect?
    /// 别处要关掉总览（关掉最后一个标签页、关闭所有标签页）：总览先淡出再收起，不走系统的下滑动画。
    var overviewDismissRequestID = 0

    var revealImportedWorkspaceID = 0
    var revealSidebarRequestID = 0
    var overlayAutoDismissID = 0
    /// 外壳当前是否用边栏布局（宽屏）；窄屏用常驻文件面板。由 WorkspaceShell 按尺寸类更新。
    var usesSidebarLayout = false

    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var textSearchTask: Task<Void, Never>?
    @ObservationIgnored private var globalReplaceTask: Task<Void, Never>?
    @ObservationIgnored private var pendingQuickLookTask: Task<Void, Never>?
    @ObservationIgnored private var pendingTabClosures: Set<UUID> = []

    private static let tabsKey = "mdmde_openTabs_v1"
    private static let sidebarKey = "mdmde_sidebarExpanded_v1"

    init(shared: SharedAppStore, isPrimaryWindow: Bool? = nil) {
        self.windowID = UUID()
        self.shared = shared
        let claimPrimary = isPrimaryWindow ?? shared.isPrimaryWindowUnclaimed
        self.persistsPrimaryTabs = claimPrimary

        let initialTab = BrowserTab()
        self.selectedID = initialTab.id
        self.tabs = [initialTab]
        self.lastOpenedFolder = shared.recent.first.map(WorkspacePath.parent) ?? WorkspaceStore.defaultWorkspaceName

        let savedSidebarOpen = shared.defaults.object(forKey: Self.sidebarKey) as? Bool ?? true
        self.columnVisibility = savedSidebarOpen ? .all : .detailOnly

        shared.registerWindow(self)
        if claimPrimary {
            restoreTabs()
        }
    }

    deinit {
        textSearchTask?.cancel()
        globalReplaceTask?.cancel()
        pendingQuickLookTask?.cancel()
        toastTask?.cancel()
    }

    // MARK: 生命周期钩子

    func applyWindowInterfaceStyle() {
        shared.applyAllWindowsInterfaceStyle()
    }

    func handleSceneDidBecomeActive() {
        shared.handleAppDidBecomeActive()
        Task {
            await shared.rescanAndCheckExternalModifications()
        }
    }

    func handleSceneWillResignInactive() {
        saveTabs()
        shared.flushAllSessionsWithBackgroundTask()
    }

    func handleSceneDidEnterBackground() {
        saveTabs()
        shared.handleSceneDidEnterBackground(leavingScene: windowScene)
        shared.flushAllSessionsWithBackgroundTask()
    }

    func persistSidebarVisibility(_ visibility: NavigationSplitViewVisibility) {
        columnVisibility = visibility
        shared.defaults.set(visibility == .all, forKey: Self.sidebarKey)
    }

    func documentSession(for path: String) -> DocumentSession? {
        guard !sessions.isBusy(path) else { return nil }
        // 远端删除后索引已移除该路径，但仍保留带 wasDeletedRemotely 的活跃会话以继续呈现「已删除」横幅与「另存副本」
        if let existing = sessions.existingSession(for: path), existing.wasDeletedRemotely {
            existing.registerWindowHandlers(
                for: windowID,
                onOpenLink: { [weak self] rawLink, fromPath, inNewTab in
                    self?.openMarkdownLink(rawLink, fromDocument: fromPath, inNewTab: inNewTab)
                },
                onShowToast: { [weak self] msg in
                    self?.showToast(msg)
                },
                onSaveError: { [weak self] errMsg in
                    self?.pendingErrorAlert = PendingErrorAlert(title: "保存失败", message: errMsg)
                }
            )
            return existing
        }
        guard let url = store.url(for: path) else { return nil }
        return sessions.session(
            for: path,
            windowID: windowID,
            fileURL: url,
            isStandaloneFile: store.isStandaloneFile(at: path),
            preferences: editorPreferences,
            onOpenLink: { [weak self] rawLink, fromPath, inNewTab in
                self?.openMarkdownLink(rawLink, fromDocument: fromPath, inNewTab: inNewTab)
            },
            onShowToast: { [weak self] msg in
                self?.showToast(msg)
            },
            onSaveError: { [weak self] errMsg in
                self?.pendingErrorAlert = PendingErrorAlert(title: "保存失败", message: errMsg)
            },
            assetFolderSetting: { [store] currentPath in
                store.assetFolderSetting(forDocument: currentPath)
            },
            imagePasteFormat: { [weak shared] in
                shared?.imagePasteFormat ?? .original
            },
            onFilesChanged: { [store] in
                Task { await store.rescanAllWorkspacesAsync() }
            },
            onDidMoveExternally: { [weak shared] oldPath, newURL in
                Task { @MainActor in
                    await shared?.handleExternalDocumentMove(oldPath: oldPath, newURL: newURL)
                }
            }
        )
    }

    // MARK: 当前标签页派生属性

    var defaultWorkspace: String {
        if defaultCreateLocation == .iCloud, store.isICloudContainerAvailable {
            if store.hasICloudDefaultWorkspace {
                return WorkspaceStore.iCloudDefaultWorkspacePath
            }
            if let firstICloud = store.workspaces.first(where: \.isICloudContainerWorkspace) {
                return firstICloud.name
            }
        }
        return store.workspaces.first(where: { $0.section == .workspace })?.name
            ?? store.workspaces.first?.name
            ?? WorkspaceStore.defaultWorkspaceName
    }
    var currentIndex: Int { tabs.firstIndex { $0.id == selectedID } ?? 0 }
    var currentTab: BrowserTab { tabs.indices.contains(currentIndex) ? tabs[currentIndex] : BrowserTab() }
    var currentPage: TabPage { currentTab.currentPage }
    var currentDocument: String? { currentPage.documentPath }
    var currentDisplay: DocDisplay { currentTab.display }

    var isFileSheetExpanded: Bool {
        fileTreeDetent != Self.collapsedFileSheetDetent
    }

    var defaultToolbarDestination: CreateItemDestination {
        FileTreeCreateRules.toolbarDestination(
            defaultLocation: defaultCreateLocation,
            hasLocalDefaultWorkspace: store.hasDefaultWorkspace,
            hasICloudDefaultWorkspace: store.hasICloudDefaultWorkspace,
            isICloudAvailable: store.isICloudContainerAvailable,
            defaultWorkspaceName: WorkspaceStore.defaultWorkspaceName
        )
    }

    var targetDestinationForNewItem: CreateItemDestination {
        if let doc = currentDocument {
            let parent = WorkspacePath.parent(of: doc)
            if !parent.isEmpty && canAddItems(in: parent) {
                return .folder(parent)
            }
            if parent.isEmpty && store.isRootLooseFile(doc) {
                if WorkspacePath.isICloudContainerPath(doc) {
                    if store.isICloudContainerAvailable { return .iCloudDocumentsRoot }
                } else {
                    return .appDocumentsRoot
                }
            }
        }
        return defaultToolbarDestination
    }

    var currentAddressDisplayText: String {
        switch currentPage {
        case .startPage: return ""
        case .document(let path):
            let rel = WorkspacePath.relative(path)
            return rel.isEmpty ? WorkspacePath.name(of: path) : rel
        }
    }

    var currentEditableAddress: String {
        switch currentPage {
        case .startPage: return ""
        case .document(let path): return displayPath(of: path)
        }
    }

    func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.snappy(duration: 0.22)) {
            toastMessage = message
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                self.toastMessage = nil
            }
        }
    }

    func showError(title: String, message: String) {
        pendingErrorAlert = PendingErrorAlert(title: title, message: message)
    }

    // MARK: 文件夹与收藏

    func isLocationSectionExpanded(_ section: WorkspaceSection) -> Bool {
        shared.isLocationSectionExpanded(section)
    }

    func setLocationSectionExpanded(_ section: WorkspaceSection, _ isExpanded: Bool) {
        shared.setLocationSectionExpanded(section, isExpanded)
    }

    func setExpanded(_ folder: String, _ isExpanded: Bool) {
        shared.setExpanded(folder, isExpanded)
    }

    func isFavorite(_ path: String) -> Bool { shared.isFavorite(path) }

    func toggleFavorite(_ path: String) {
        if let idx = favorites.firstIndex(of: path) {
            favorites.remove(at: idx)
        } else {
            favorites.insert(path, at: 0)
        }
    }

    func revealInFileTree(_ path: String, usesSidebar: Bool, preferLarge: Bool = false) {
        let ws = WorkspacePath.workspace(of: path)
        if let section = store.workspace(named: ws)?.section {
            setLocationSectionExpanded(section, true)
        } else if store.isRootLooseFile(path) {
            setLocationSectionExpanded(WorkspacePath.isICloudContainerPath(path) ? .iCloud : .workspace, true)
        }
        var next = expanded
        if !ws.isEmpty && store.isFolder(ws) { next.insert(ws) }
        for ancestor in WorkspacePath.ancestors(of: path) { next.insert(ancestor) }
        if store.isFolder(path) { next.insert(path) }
        if next != expanded { expanded = next }
        revealTarget = path

        if usesSidebar {
            revealSidebarRequestID += 1
        } else {
            dismissKeyboard()
            withAnimation(.snappy(duration: 0.26)) {
                fileTreeDetent = preferLarge ? .large : .medium
            }
        }
    }

    func collapsePersistentFileSheet() {
        withAnimation(.snappy(duration: 0.24)) {
            fileTreeDetent = Self.collapsedFileSheetDetent
        }
    }

    // MARK: 路径直达、异步防抖全文搜索与带确认的安全全局替换

    func resolvePath(_ raw: String) -> PathResolution {
        PathResolver.resolve(
            raw,
            currentDocument: currentDocument,
            lastOpenedFolder: lastOpenedFolder,
            workspaceNames: store.workspaces.map(\.name),
            documents: store.files,
            folders: store.folders,
            workspaceScopes: store.workspaceDisplayScopes()
        )
    }

    func suggestedNewDocumentPath(from raw: String) -> String? {
        PathResolver.suggestedNewDocumentPath(
            from: raw,
            currentDocument: currentDocument,
            defaultWorkspace: defaultWorkspace,
            workspaceNames: store.workspaces.map(\.name),
            documents: store.files,
            folders: store.folders,
            workspaceScopes: store.workspaceDisplayScopes()
        )
    }

    func searchFiles(_ query: String) -> [String] {
        let needle = query.lowercased().filter { !$0.isWhitespace }
        guard !needle.isEmpty else { return [] }
        let scored: [(String, Int)] = store.allFilesSorted.compactMap { path in
            if let s = PathResolver.fuzzyScore(query: needle, candidate: WorkspacePath.name(of: path)) {
                return (path, s)
            }
            if let s = PathResolver.fuzzyScore(query: needle, candidate: displayPath(of: path)) {
                return (path, s + 1000)
            }
            return nil
        }
        return scored.sorted { $0.1 < $1.1 }.map(\.0)
    }

    func updateTextSearchQuery(_ query: String) {
        textSearchTask?.cancel()
        cancelGlobalReplacePreparation()
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else {
            searchHits = []
            isSearchingText = false
            return
        }
        isSearchingText = true

        // 收集主线程上已打开会话文本与待读磁盘文件 URL（跳过尚未下载的云端文件，不触发静默全量下载）
        var openTexts: [String: String] = [:]
        var diskCandidates: [(path: String, url: URL)] = []
        for path in store.allFilesSorted where store.isEditableTextFile(path) {
            if let session = sessions.existingSession(for: path), session.isLoaded {
                openTexts[path] = session.currentText
            } else if !store.isCloudOnlyFile(path), let url = store.url(for: path) {
                diskCandidates.append((path, url))
            }
        }
        let openSnapshot = openTexts
        let candidates = diskCandidates
        let orderedPaths = store.allFilesSorted.filter { store.isEditableTextFile($0) }

        textSearchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }

            let hits = await Task.detached(priority: .userInitiated) { () -> [TextHit] in
                var diskTexts: [String: String] = [:]
                for item in candidates {
                    if Task.isCancelled { return [] }
                    if let data = WorkspaceStore.readData(from: item.url) {
                        diskTexts[item.path] = MarkdownDocument.decodeText(from: data).text
                    }
                }
                var collected: [TextHit] = []
                for path in orderedPaths {
                    if Task.isCancelled { return [] }
                    guard let content = openSnapshot[path] ?? diskTexts[path] else { continue }
                    let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                    for (idx, line) in lines.enumerated() where line.localizedCaseInsensitiveContains(needle) {
                        collected.append(TextHit(path: path, lineNumber: idx + 1, line: String(line)))
                        if collected.count >= 200 { return collected }
                    }
                }
                return collected
            }.value

            guard !Task.isCancelled, let self else { return }
            self.searchHits = hits
            self.isSearchingText = false
        }
    }

    func prepareGlobalReplace(needle: String, replacement: String) {
        let trimmed = needle.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !isPreparingGlobalReplace else { return }
        var openTexts: [String: String] = [:]
        var diskURLs: [String: URL] = [:]
        let paths = store.allFilesSorted.filter { store.isEditableTextFile($0) }

        for path in paths {
            if let session = sessions.existingSession(for: path), session.isLoaded {
                guard !session.requiresUTF8Conversion, !session.hasExternalConflict, !session.wasDeletedRemotely else { continue }
                openTexts[path] = session.currentText
            } else if !store.isCloudOnlyFile(path) {
                diskURLs[path] = store.url(for: path)
            }
        }

        isPreparingGlobalReplace = true
        let worker = Task.detached(priority: .userInitiated) { [openTexts, diskURLs] in
            var filePaths: [String] = []
            var matchCount = 0
            for path in paths {
                if Task.isCancelled { break }
                let text = openTexts[path] ?? diskURLs[path]
                    .flatMap { WorkspaceStore.readData(from: $0) }
                    .flatMap { TextNormalizer.decodeUTF8($0)?.text }
                guard let text else { continue }
                let count = Self.countCaseInsensitiveMatches(of: trimmed, in: text)
                if count > 0 {
                    filePaths.append(path)
                    matchCount += count
                }
            }
            return (filePaths, matchCount)
        }
        globalReplaceTask = Task { [weak self] in
            let (filePaths, matchCount) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            self.isPreparingGlobalReplace = false
            self.globalReplaceTask = nil
            guard matchCount > 0 else {
                self.showToast("没有找到可替换的UTF-8文稿内容")
                return
            }
            self.pendingGlobalReplace = PendingGlobalReplace(
                needle: trimmed, replacement: replacement, filePaths: filePaths, matchCount: matchCount
            )
        }
    }

    func cancelGlobalReplacePreparation() {
        globalReplaceTask?.cancel()
        globalReplaceTask = nil
        isPreparingGlobalReplace = false
    }

    func confirmGlobalReplace(_ pending: PendingGlobalReplace) {
        pendingGlobalReplace = nil
        var diskTargets: [(path: String, url: URL, isMarkdown: Bool)] = []
        var memoryReplacedFiles = 0
        var memoryReplacedMatches = 0

        for path in pending.filePaths {
            if let session = sessions.rawSession(for: path) {
                guard session.isLoaded, !session.requiresUTF8Conversion, !session.hasExternalConflict, !session.wasDeletedRemotely else {
                    continue
                }
                let matches = Self.countCaseInsensitiveMatches(of: pending.needle, in: session.currentText)
                guard matches > 0 else { continue }
                let updated = session.currentText.replacingOccurrences(
                    of: pending.needle,
                    with: pending.replacement,
                    options: .caseInsensitive
                )
                if updated != session.currentText {
                    session.applyExternalBatchReplacement(updated)
                    memoryReplacedFiles += 1
                    memoryReplacedMatches += matches
                }
            } else if !store.isCloudOnlyFile(path), let url = store.url(for: path) {
                diskTargets.append((path, url, store.isMarkdownFile(path)))
            }
        }

        let needle = pending.needle
        let replacement = pending.replacement
        let targets = diskTargets
        Task { [weak self] in
            guard let self else { return }
            let diskResult: (failed: [String], files: Int, matches: Int) = await self.sessions.withBusyPaths(targets.map(\.path)) {
                await Task.detached(priority: .userInitiated) { () -> ([String], Int, Int) in
                    var failed: [String] = []
                    var replacedFiles = 0
                    var replacedMatches = 0
                    for item in targets {
                        let access = SecurityScopedFileAccess(item.url)
                        defer { withExtendedLifetime(access) {} }
                        var coordError: NSError?
                        var opError: Error?
                        var didReplace = false
                        var itemMatches = 0
                        NSFileCoordinator().coordinate(writingItemAt: item.url, options: .forReplacing, error: &coordError) { coord in
                            do {
                                let data = try Data(contentsOf: coord)
                                guard let decoded = TextNormalizer.decodeUTF8(data) else { return }
                                let count = Self.countCaseInsensitiveMatches(of: needle, in: decoded.text)
                                guard count > 0 else { return }
                                let updated = decoded.text.replacingOccurrences(
                                    of: needle,
                                    with: replacement,
                                    options: .caseInsensitive
                                )
                                if updated != decoded.text {
                                    let snapshot = DocumentSaveSnapshot(editorText: updated, isMarkdown: item.isMarkdown)
                                    try Data(snapshot.diskText.utf8).write(to: coord, options: .atomic)
                                    didReplace = true
                                    itemMatches = count
                                }
                            } catch {
                                opError = error
                            }
                        }
                        if coordError != nil || opError != nil {
                            failed.append(item.path)
                        } else if didReplace {
                            replacedFiles += 1
                            replacedMatches += itemMatches
                        }
                    }
                    return (failed, replacedFiles, replacedMatches)
                }.value
            }

            if self.isAddressEditing {
                self.updateTextSearchQuery(pending.needle)
            }
            let totalFiles = memoryReplacedFiles + diskResult.files
            let totalMatches = memoryReplacedMatches + diskResult.matches
            if diskResult.failed.isEmpty {
                self.showToast("已替换\(totalMatches)处（共\(totalFiles)个文件）")
            } else {
                self.showError(
                    title: "部分文件替换失败",
                    message: "以下\(diskResult.failed.count)个文件未能写入：\(diskResult.failed.map(WorkspacePath.name).joined(separator: "、"))"
                )
            }
        }
    }

    private nonisolated static func countCaseInsensitiveMatches(of needle: String, in text: String) -> Int {
        var count = 0
        var searchStart = text.startIndex
        while let range = text.range(of: needle, options: .caseInsensitive, range: searchStart..<text.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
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
            if let hit = searchHits.first {
                endAddressEditing()
                openFile(hit.path, atOneBasedLine: hit.lineNumber)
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
        collapsePersistentFileSheet()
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
        textSearchTask?.cancel()
        cancelGlobalReplacePreparation()
        searchHits = []
        isSearchingText = false
        dismissKeyboard()
        withAnimation(.easeInOut(duration: 0.2)) {
            isAddressEditing = false
            addressQuery = ""
            addressOriginal = ""
        }
    }

    // MARK: 后退 / 前进与边缘侧滑「来时路」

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
            guard h.goBack() else { return }
            leaveCurrentDocumentIfNeeded { tabIndex in
                var liveHistory = self.tabs[tabIndex].history
                if liveHistory.goBack() {
                    // 存盘期间可能已经切到别的标签页：这时不拍照，拍到的会是别的页面
                    if self.tabs[tabIndex].id == self.selectedID { self.captureCurrentTabSnapshot() }
                    withAnimation(.snappy(duration: 0.22)) {
                        self.tabs[tabIndex].history = liveHistory
                    }
                    self.shared.pruneAllUnusedSessions()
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
            guard h.goForward() else { return }
            leaveCurrentDocumentIfNeeded { tabIndex in
                var liveHistory = self.tabs[tabIndex].history
                if liveHistory.goForward() {
                    if self.tabs[tabIndex].id == self.selectedID { self.captureCurrentTabSnapshot() }
                    withAnimation(.snappy(duration: 0.22)) {
                        self.tabs[tabIndex].history = liveHistory
                    }
                    self.shared.pruneAllUnusedSessions()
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
        currentTab.history.backEntries.map { ($0.index, $0.page.page) }
    }

    func forwardHistoryEntries() -> [(index: Int, page: TabPage)] {
        currentTab.history.forwardEntries.map { ($0.index, $0.page.page) }
    }

    func jumpToHistory(index: Int) {
        guard tabs.indices.contains(currentIndex) else { return }
        dismissKeyboard()
        var h = tabs[currentIndex].history
        guard h.jump(to: index) else { return }
        leaveCurrentDocumentIfNeeded { tabIndex in
            var liveHistory = self.tabs[tabIndex].history
            if liveHistory.jump(to: index) {
                withAnimation(.snappy(duration: 0.2)) { self.tabs[tabIndex].history = liveHistory }
                self.shared.pruneAllUnusedSessions()
            }
        }
    }

    var canGoBackAlongTrail: Bool {
        if isAddressEditing { return true }
        if currentTab.canGoBackInHistory { return true }
        if let opener = currentTab.openerID, tabs.contains(where: { $0.id == opener }) { return true }
        return currentPage != .startPage
    }

    var previousTrailPage: TabPage? {
        if let prev = currentTab.history.previousPage { return prev.page }
        if let opener = currentTab.openerID, let openerTab = tabs.first(where: { $0.id == opener }) {
            return openerTab.currentPage
        }
        return currentPage != .startPage ? .startPage : nil
    }

    var nextTrailPage: TabPage? {
        currentTab.history.nextPage?.page
    }

    func goBackAlongTrail() {
        dismissKeyboard()
        if isAddressEditing { endAddressEditing(); return }
        if tabs.indices.contains(currentIndex) {
            var h = tabs[currentIndex].history
            if h.goBack() {
                leaveCurrentDocumentIfNeeded { tabIndex in
                    var liveHistory = self.tabs[tabIndex].history
                    if liveHistory.goBack() {
                        self.tabs[tabIndex].history = liveHistory
                        self.shared.pruneAllUnusedSessions()
                    }
                }
                return
            }
        }
        if let opener = currentTab.openerID, tabs.contains(where: { $0.id == opener }) {
            selectedID = opener
            return
        }
        if tabs.indices.contains(currentIndex), currentPage != .startPage {
            leaveCurrentDocumentIfNeeded { tabIndex in
                guard self.tabs[tabIndex].currentPage != .startPage else { return }
                var liveHistory = self.tabs[tabIndex].history
                liveHistory.prependAndJumpToRoot(TabHistoryEntry(page: .startPage, display: .edit))
                self.tabs[tabIndex].history = liveHistory
                self.shared.pruneAllUnusedSessions()
            }
        }
    }

    func goForwardAlongTrail() {
        guard tabs.indices.contains(currentIndex) else { return }
        dismissKeyboard()
        var h = tabs[currentIndex].history
        guard h.goForward() else { return }
        leaveCurrentDocumentIfNeeded { tabIndex in
            var liveHistory = self.tabs[tabIndex].history
            if liveHistory.goForward() {
                self.tabs[tabIndex].history = liveHistory
                self.shared.pruneAllUnusedSessions()
            }
        }
    }

    /// 抓取当前页面的纯内容截图（起始页、编辑器或预览 WKWebView，裁掉顶栏后面那一截）：缩略图存给标签页总览的卡片，
    /// 截到的原图返回给调用方。拍不到（视图不在屏幕上）时保留上一张缩略图，返回 nil。
    @discardableResult
    func captureCurrentTabSnapshot(_ quality: TabSnapshotQuality = .thumbnail) -> TabContentSnapshot? {
        guard !showsOverview else { return nil }
        let shot: TabContentSnapshot?
        switch currentPage {
        case .startPage:
            shot = startPageSnapshotProvider?(quality)
        case .document(let doc):
            guard let session = sessions.existingSession(for: doc), session.isLoaded else {
                tabSnapshots.removeValue(forKey: selectedID)
                return nil
            }
            shot = session.captureContentSnapshot(display: currentDisplay, windowID: windowID, quality: quality)
        }
        guard let shot else { return nil }
        tabSnapshots[selectedID] = quality == .full ? TabContentSnapshotter.thumbnail(from: shot) : shot.image
        lastContentFrameInWindow = shot.frameInWindow
        return shot
    }

    /// 打开标签页总览。先拍一张当前页的全分辨率截图，总览打开时由它从整页缩进自己的卡片（TabOverviewHost）。
    /// 总览是不带系统动画弹出的全屏层：开合动画全由 TabOverviewHost 自己做。
    func openTabOverview() {
        guard !showsOverview else { return }
        pendingQuickLookTask?.cancel()
        pendingQuickLookTask = nil
        endAddressEditing()
        let shot = captureCurrentTabSnapshot(.full)
        overviewTransitionSnapshot = shot.map { OverviewTransitionSnapshot(tabID: selectedID, snapshot: $0) }
        dismissKeyboard()
        collapsePersistentFileSheet()
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            showsOverview = true
        }
    }

    /// 收起总览（由 TabOverviewHost 在开合动画做完后调用）：不带系统动画，下面已经是切好的页面。
    func finishClosingOverview() {
        overviewTransitionSnapshot = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            showsOverview = false
        }
    }

    /// 别处要关掉总览：交给 TabOverviewHost 先淡出。
    private func requestOverviewDismiss() {
        guard showsOverview else { return }
        overviewDismissRequestID += 1
    }

    // MARK: 标签页生命周期

    func selectTab(_ id: UUID, animated: Bool = true) {
        guard id != selectedID,
              tabs.contains(where: { $0.id == id })
        else { return }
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
        captureCurrentTabSnapshot()
        dismissKeyboard()
        endAddressEditing()
        collapsePersistentFileSheet()
        let tab = BrowserTab(page: page, display: display, openerID: openerID)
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
        closeAfterSavingStandaloneTabs([id]) { outcome in
            guard outcome.tabIDs.contains(id), let tab = self.tabs.first(where: { $0.id == id }) else { return }
            self.finishClosingTab(id, recordInHistory: outcome.recordsInHistory(tab))
        }
    }

    /// 关闭已被远端删除的文稿标签页：跳过存盘与历史记录，由会话池按多窗口引用计数仅在无其他标签页引用时清理会话。
    func closeDeletedDocumentTab(_ id: UUID) {
        finishClosingTab(id, recordInHistory: false)
    }

    private func finishClosingTab(_ id: UUID, recordInHistory: Bool = true) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        dismissKeyboard()
        let closing = tabs[index]
        tabSnapshots.removeValue(forKey: closing.id)
        if recordInHistory {
            recordClosed(closing)
        }

        if tabs.count == 1 {
            let fresh = BrowserTab()
            tabs = [fresh]
            selectedID = fresh.id
            requestOverviewDismiss()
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
        shared.pruneAllUnusedSessions()
    }

    func closeCurrentTab() { closeTab(selectedID) }

    /// ⌘W 关闭语义：先关当前标签页；若是最后一个标签页且已停在起始页（且存在其他窗口或支持关闭场景），则关闭当前窗口。
    func performCloseCommand() {
        if tabs.count == 1 && currentPage == .startPage, let scene = windowScene {
            let options = UIWindowSceneDestructionRequestOptions()
            options.windowDismissalAnimation = .standard
            UIApplication.shared.requestSceneSessionDestruction(scene.session, options: options) { _ in }
        } else {
            closeCurrentTab()
        }
    }

    func closeOtherTabs(except keepID: UUID) {
        guard tabs.contains(where: { $0.id == keepID }) else { return }
        let ids = Set(tabs.map(\.id)).subtracting([keepID])
        closeAfterSavingStandaloneTabs(ids) { outcome in
            guard self.tabs.contains(where: { $0.id == keepID }) else { return }
            let closing = outcome.tabIDs
            for tab in self.tabs where closing.contains(tab.id) {
                self.tabSnapshots.removeValue(forKey: tab.id)
                if outcome.recordsInHistory(tab) { self.recordClosed(tab) }
            }
            self.tabs.removeAll { closing.contains($0.id) }
            self.selectedID = keepID
            self.shared.pruneAllUnusedSessions()
        }
    }

    func closeAllTabs() {
        dismissKeyboard()
        let ids = Set(tabs.map(\.id))
        closeAfterSavingStandaloneTabs(ids) { outcome in
            let closing = outcome.tabIDs
            for tab in self.tabs.reversed() where closing.contains(tab.id) {
                if outcome.recordsInHistory(tab) { self.recordClosed(tab) }
                self.tabSnapshots.removeValue(forKey: tab.id)
            }
            let remaining = self.tabs.filter { !closing.contains($0.id) }
            self.tabs = remaining.isEmpty ? [BrowserTab()] : remaining
            if !self.tabs.contains(where: { $0.id == self.selectedID }) { self.selectedID = self.tabs[0].id }
            self.requestOverviewDismiss()
            self.shared.pruneAllUnusedSessions()
        }
    }

    private func isDocumentReferencedOutside(_ path: String, excludingTabIDs: Set<UUID> = []) -> Bool {
        for win in shared.registeredWindows {
            for tab in win.tabs {
                if win === self, excludingTabIDs.contains(tab.id) { continue }
                if tab.documentPath == path { return true }
            }
        }
        return false
    }

    /// 同标签离开当前文稿（换文稿、前进、后退、回起始页）之前先把它安顿好：有改动先存盘，存不进、有冲突没处理、
    /// 原件已在别处被删时拦下来问用户。安顿好之后才调用 `navigate`，传给它来源标签页此刻的下标。
    ///
    /// 这笔导航绑定的是「发起时的那个标签页上的那篇文稿」。存盘是异步的，回来时用户可能已经新开或切到了别的标签页，
    /// 所以 `navigate` 里只能按传进去的下标改标签页，不能再读 `currentIndex`、`selectedID`。
    private func leaveCurrentDocumentIfNeeded(before navigate: @escaping (_ tabIndex: Int) -> Void) {
        guard tabs.indices.contains(currentIndex) else { return }
        leaveDocument(currentDocument, inTab: selectedID, before: navigate)
    }

    /// - Parameters:
    ///   - expectedDocument: 发起导航时来源标签页显示的文稿（起始页为 nil）。到执行时标签页已经不在这一页，导航就作废。
    ///   - sourceTabID: 发起导航的标签页。重试（补救框处理完之后）原样带回这两个值，不重新读当前选中的标签页。
    private func leaveDocument(
        _ expectedDocument: String?,
        inTab sourceTabID: UUID,
        before navigate: @escaping (_ tabIndex: Int) -> Void
    ) {
        // 正在存盘或待关的标签页不接新的导航：否则它会先被改成别的文稿，再被当成原来那篇关掉
        guard !pendingTabClosures.contains(sourceTabID) else { return }
        guard let tabIndex = tabs.firstIndex(where: { $0.id == sourceTabID }),
              tabs[tabIndex].documentPath == expectedDocument
        else { return }
        guard let leavingDoc = expectedDocument,
              !isDocumentReferencedOutside(leavingDoc, excludingTabIDs: [sourceTabID]),
              let session = sessions.existingSession(for: leavingDoc),
              session.needsAttentionBeforeLeaving
        else {
            navigate(tabIndex)
            return
        }
        pendingTabClosures.insert(sourceTabID)
        isSavingBeforeClose = true
        dismissKeyboard()
        let retry: () -> Void = { [weak self] in
            self?.leaveDocument(expectedDocument, inTab: sourceTabID, before: navigate)
        }
        Task {
            defer {
                pendingTabClosures.remove(sourceTabID)
                isSavingBeforeClose = !pendingTabClosures.isEmpty
            }
            // 原件已被删时 flushSaveIfNeeded 直接返回 false，不会往旧路径上写。
            // 返回 false 以后再问一遍还要不要拦：存盘刚落盘原件就被删了的话，已经没有没保存的改动，照常离开
            var blockedReason: PendingUnsavedClose.Reason?
            if let liveSession = sessions.existingSession(for: leavingDoc),
               !(await liveSession.flushSaveIfNeeded()),
               liveSession.needsAttentionBeforeLeaving
            {
                blockedReason = liveSession.unsavedCloseReason
            }
            // 存盘期间标签页可能被关掉、挪了位置，或者已经不在那篇文稿上：按标识重新找，对不上就作废。
            // 补救框也一样：标签页已经不在那一页，它就没有对象了
            guard let liveIndex = tabs.firstIndex(where: { $0.id == sourceTabID }),
                  tabs[liveIndex].documentPath == expectedDocument
            else { return }
            if let blockedReason {
                // 已经有一个补救框在等用户回答：这笔导航作废，不顶掉它
                guard pendingUnsavedClose == nil else { return }
                if selectedID != sourceTabID { selectTab(sourceTabID) }
                requestOverviewDismiss()
                pendingUnsavedClose = PendingUnsavedClose(path: leavingDoc, reason: blockedReason, retry: retry)
                return
            }
            // 换页的是后台标签页：它的旧截图作废，免得标签页总览里还是原来那一页
            if sourceTabID != selectedID { tabSnapshots.removeValue(forKey: sourceTabID) }
            navigate(liveIndex)
        }
    }

    /// 关一批标签页这笔事务核对过的结果，交给收尾的闭包。
    private struct TabCloseOutcome {
        /// 还停在发起时那一页上、可以关掉的标签页。存盘期间换了文稿的不在里面。
        let tabIDs: Set<UUID>
        /// 原件已在别处被删或移走的文稿：关掉时不记进「最近关闭」（重新打开也打不开）。
        let deletedDocuments: Set<String>

        func recordsInHistory(_ tab: BrowserTab) -> Bool {
            guard let path = tab.documentPath else { return true }
            return !deletedDocuments.contains(path)
        }
    }

    /// 关标签页之前先把里面的文稿安顿好（见 `leaveDocument`），然后调用 `close`。
    private func closeAfterSavingStandaloneTabs(_ ids: Set<UUID>, close: @escaping (TabCloseOutcome) -> Void) {
        // 这笔关闭绑定的是「哪个标签页上的哪一页」：存盘期间标签页换了文稿，就不再关它
        let expectedPages = Dictionary(
            tabs.filter { ids.contains($0.id) }.map { ($0.id, $0.currentPage) },
            uniquingKeysWith: { first, _ in first }
        )
        closeTabs(expecting: expectedPages, deletedDocuments: [], close: close)
    }

    private func closeTabs(
        expecting expectedPages: [UUID: TabPage],
        deletedDocuments knownDeleted: Set<String>,
        close: @escaping (TabCloseOutcome) -> Void
    ) {
        let ids = Set(expectedPages.keys)
        guard pendingTabClosures.isDisjoint(with: ids) else { return }
        func stillOnExpectedPage(_ tab: BrowserTab) -> Bool { expectedPages[tab.id] == tab.currentPage }
        let documents = Set(tabs.filter(stillOnExpectedPage).compactMap(\.documentPath))
        // 会话一放弃就不在池子里了，所以哪些文稿的原件已被删要记下来，重试时接着带上。
        // 存前几篇的时候才被删的也要算上，所以不只在开头查一遍：弹框前、收尾时各再查一次
        func deletedDocumentsNow() -> Set<String> {
            knownDeleted.union(documents.filter { sessions.existingSession(for: $0)?.wasDeletedRemotely == true })
        }
        func outcome() -> TabCloseOutcome {
            TabCloseOutcome(tabIDs: Set(tabs.filter(stillOnExpectedPage).map(\.id)), deletedDocuments: deletedDocumentsNow())
        }
        let pathsToFlush = documents.filter { path in
            // 其他窗口或本窗口保留的标签页仍打开该文稿时，不提前关闭也不阻断当前标签关闭
            guard !isDocumentReferencedOutside(path, excludingTabIDs: ids) else { return false }
            guard let session = sessions.existingSession(for: path) else { return false }
            // 原件已被删：没有改动就直接关；还有没保存的改动要拦下来问
            if session.wasDeletedRemotely { return session.needsAttentionBeforeLeaving }
            return store.isStandaloneFile(at: path) || session.needsAttentionBeforeLeaving
        }.sorted()
        guard !pathsToFlush.isEmpty else {
            close(outcome())
            return
        }

        pendingTabClosures.formUnion(ids)
        // 先把常驻文件面板钉在当前状态，再收键盘：收键盘会让面板弹出来，这时要问「改动存不进」，
        // 弹框会挂到正在弹出的面板上，弹不出来，面板也跟着不见（0.2.3 验收 4.6，iPhone 竖屏）
        isSavingBeforeClose = true
        dismissKeyboard()
        Task {
            defer {
                pendingTabClosures.subtract(ids)
                isSavingBeforeClose = !pendingTabClosures.isEmpty
            }
            for path in pathsToFlush {
                guard let session = sessions.existingSession(for: path), !(await session.flushSaveIfNeeded()) else { continue }
                // 存盘刚落盘原件就被删了（或者这篇没有改动的外部文稿是存前几篇时才被删的）：没有没保存的改动，照常关
                guard session.needsAttentionBeforeLeaving else { continue }
                // 已经有一个补救框在等用户回答：这笔关闭作废，不顶掉它
                guard pendingUnsavedClose == nil else { return }
                if let tab = tab(showingDocument: path) { selectTab(tab.id) }
                requestOverviewDismiss()
                // 不再停在这里关不掉：问另存一份、放弃改动还是取消，处理完再接着关
                pendingUnsavedClose = PendingUnsavedClose(
                    path: path,
                    reason: session.unsavedCloseReason,
                    retry: retryClosingTabs(expecting: expectedPages, deletedDocuments: deletedDocumentsNow(), close: close)
                )
                return
            }
            close(outcome())
        }
    }

    /// 补救框处理完离不开的那一篇之后接着关。原样带回发起时的标签页和页面，不重新读一遍；
    /// 弱引用的闭包单独建，不和 Task 隐式持有的强引用混在一起。
    private func retryClosingTabs(
        expecting expectedPages: [UUID: TabPage],
        deletedDocuments: Set<String>,
        close: @escaping (TabCloseOutcome) -> Void
    ) -> () -> Void {
        { [weak self] in
            self?.closeTabs(expecting: expectedPages, deletedDocuments: deletedDocuments, close: close)
        }
    }

    /// 关标签页或切离文稿时这一篇离不开（改动存不进原件、有冲突没处理）：`keepCopy` 为真时先把编辑器里的文字另存进「外部文稿」，
    /// 然后放弃原件上的改动（本机没有改动的冲突文稿只是关掉会话，各个版本留在磁盘上），接着执行原操作。
    func resolveUnsavedClose(_ request: PendingUnsavedClose, keepCopy: Bool) {
        pendingUnsavedClose = nil
        Task {
            if keepCopy, let session = sessions.existingSession(for: request.path) {
                guard let copyName = await session.saveCopyOfCurrentText(into: store.externalDocumentsFolderURL) else {
                    showError(title: "无法另存", message: "没能把改动存进“外部文稿”，请检查磁盘空间后再试。标签页没有关。")
                    return
                }
                await store.rescanAllWorkspacesAsync()
                showToast("改动已另存为“外部文稿”里的“\(copyName)”")
            }
            let usedByOtherWindow = shared.registeredWindows.contains { win in
                win !== self && win.tabs.contains { $0.documentPath == request.path }
            }
            if !usedByOtherWindow {
                await sessions.discardAndRemove(prefix: request.path)
            }
            request.retry()
        }
    }

    func reopenClosedTab(_ id: UUID, animated: Bool = true) {
        guard let index = recentlyClosed.firstIndex(where: { $0.id == id }) else { return }
        dismissKeyboard()
        if let path = recentlyClosed[index].documentPath, store.standaloneFileNeedsReauth(at: path) {
            showToast("请从“文件”App重新打开“\(WorkspacePath.name(of: path))”以恢复访问权限。")
            return
        }
        let restored = recentlyClosed.remove(at: index)
        if let path = restored.documentPath, let existing = tab(showingDocument: path) {
            selectTab(existing.id, animated: animated)
            return
        }
        captureCurrentTabSnapshot()
        var copy = restored
        copy.id = UUID()
        if let path = copy.documentPath, !store.isFile(path) {
            showToast("文稿“\(WorkspacePath.name(of: path))”已不存在")
            return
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

    /// 复制标签页：在原标签页右边插一个一模一样的（页面、显示方式、前进后退记录都带上），选中不变。
    func duplicateTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if id == selectedID {
            captureCurrentTabSnapshot()
        }
        var copy = tabs[index]
        copy.id = UUID()
        copy.openerID = id
        tabs.insert(copy, at: index + 1)
        if let snapshot = tabSnapshots[id] {
            tabSnapshots[copy.id] = snapshot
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

    private func tab(showingDocument path: String) -> BrowserTab? {
        tabs.first { $0.documentPath == path && $0.display != .preview } ?? tabs.first { $0.documentPath == path }
    }

    // MARK: 打开文稿 / 链接 / 预览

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
        if store.standaloneFileNeedsReauth(at: path) {
            showToast("请从“文件”App重新打开“\(WorkspacePath.name(of: path))”以恢复访问权限。")
            return
        }
        if store.workspaceNeedsReauth(forPath: path),
           let ws = store.workspace(named: WorkspacePath.workspace(of: path))
        {
            requestOpenExternalFolder(reauthWorkspaceID: ws.id)
            return
        }
        guard store.isFile(path), let url = store.url(for: path) else { return }
        if !forcePlainText && !store.isEditableTextFile(path) {
            collapsePersistentFileSheet()
            pendingQuickLookTask?.cancel()
            if store.isCloudOnlyFile(path) {
                showToast("正在从iCloud下载“\(WorkspacePath.name(of: path))”…")
                pendingQuickLookTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let localURL = try await store.ensureDownloaded(path: path)
                        guard !Task.isCancelled else { return }
                        quickLookURL = localURL
                    } catch {
                        guard !Task.isCancelled else { return }
                        if let dl = error as? ICloudDownloadError, case .cancelled = dl { return }
                        showError(title: "无法下载文件", message: error.localizedDescription)
                    }
                }
                return
            }
            if store.canRequestDownload(for: path) {
                ICloudSyncService.triggerDownloadIfNeeded(at: url, placeholderURL: nil)
            }
            // 系统的全屏快速查看，自带「完成」；原来放在面板里，SVG 等文件看完关不掉（作者指出）
            quickLookURL = url
            return
        }

        collapsePersistentFileSheet()
        pendingQuickLookTask?.cancel()
        overlayAutoDismissID += 1
        lastOpenedFolder = WorkspacePath.parent(of: path)
        shared.noteRecent(path)

        if !inNewTab, let other = tab(showingDocument: path), other.id != selectedID {
            selectTab(other.id)
            if display != .edit, let idx = tabs.firstIndex(where: { $0.id == other.id }) {
                tabs[idx].display = display
            }
            retrySessionIfFailed(path)
            return
        }

        if inNewTab {
            if display != .preview, let existing = tab(showingDocument: path) {
                selectTab(existing.id)
                if let idx = tabs.firstIndex(where: { $0.id == existing.id }) {
                    tabs[idx].display = display
                }
                retrySessionIfFailed(path)
            } else {
                withAnimation(.snappy(duration: 0.22)) {
                    newTab(page: .document(path), display: display, openerID: selectedID)
                }
                retrySessionIfFailed(path)
            }
            return
        }

        if currentDocument == path {
            if tabs.indices.contains(currentIndex) {
                tabs[currentIndex].display = display
                tabs[currentIndex].pathForwardStack.removeAll()
            }
            retrySessionIfFailed(path)
            return
        }

        leaveCurrentDocumentIfNeeded { tabIndex in
            withAnimation(.snappy(duration: 0.22)) {
                self.tabs[tabIndex].navigate(to: .document(path), display: display)
                self.tabs[tabIndex].pathForwardStack.removeAll()
            }
            self.retrySessionIfFailed(path)
            self.shared.pruneAllUnusedSessions()
        }
    }

    /// 打开指定文稿并定位到 1 基行号（供全文搜索命中条目跳转使用）。
    func openFile(_ path: String, atOneBasedLine oneBasedLine: Int) {
        let zeroBased = max(0, oneBasedLine - 1)
        openFile(path)
        jumpToHeading(line: zeroBased, inDocument: path)
    }

    private func retrySessionIfFailed(_ path: String) {
        if let existing = sessions.existingSession(for: path), existing.loadError != nil {
            existing.retryOpening()
        }
    }

    /// 打开文稿里的链接。指向别的文稿时按设置在新标签页或当前标签页打开；长按菜单里可以指定（inNewTab）。
    func openMarkdownLink(_ rawLink: String, fromDocument sourcePath: String, inNewTab: Bool? = nil) {
        let newTab = inNewTab ?? opensFileLinksInNewTab
        var trimmed = rawLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return }

        // 预览页长按链接给出的是按 <base> 解析后的绝对地址（mdmde-asset://ws/…），换回相对工作区根目录的路径
        let assetOrigin = WorkspaceAssetSchemeHandler.origin
        if trimmed.lowercased().hasPrefix(assetOrigin) {
            trimmed = "/" + trimmed.dropFirst(assetOrigin.count)
            // 页内 #锚点 被 WebKit 按 <base href="mdmde-asset://ws/目录/"> 解析成了 "/目录/#锚点" 或 "/#锚点"，不误当外部文稿
            if let hashIdx = trimmed.firstIndex(of: "#") {
                let beforeHash = String(trimmed[..<hashIdx])
                if beforeHash.hasSuffix("/") {
                    return
                }
            }
        } else if trimmed.lowercased().hasPrefix(PreviewSchemeHandler.origin) {
            return
        }

        let lowered = trimmed.lowercased()
        if (lowered.hasPrefix("http://") || lowered.hasPrefix("https://")
            || lowered.hasPrefix("mailto:") || lowered.hasPrefix("tel:") || lowered.hasPrefix("sms:")),
           let url = URL(string: trimmed)
        {
            pendingExternalURL = url
            return
        }

        switch LocalLinkMatch.resolve(trimmed, from: sourcePath, files: store.files, folders: store.folders) {
        case .exact(let matched):
            openFile(matched, display: currentDisplay == .preview ? .preview : .edit, inNewTab: newTab)
        case .caseMismatch(let actualPath):
            pendingMissingLocalLink = PendingMissingLink(
                rawLink: trimmed,
                suggestedPath: nil,
                caseMismatchPath: actualPath,
                openInNewTab: newTab
            )
        case .missing(let suggested):
            pendingMissingLocalLink = PendingMissingLink(
                rawLink: trimmed,
                suggestedPath: suggested,
                caseMismatchPath: nil,
                openInNewTab: newTab
            )
        }
    }

    func confirmOpenExternalURL(_ url: URL) {
        UIApplication.shared.open(url) { [weak self] ok in
            if !ok {
                MainActor.assumeIsolated {
                    self?.showError(title: "无法打开链接", message: url.absoluteString)
                }
            }
        }
    }

    func tapPreview(allowsSplit: Bool) {
        guard currentDocument != nil, tabs.indices.contains(currentIndex) else { return }
        if let doc = currentDocument, let session = sessions.existingSession(for: doc) {
            session.existingEditorController(for: windowID)?.dismissFindNavigatorIfActive()
        }
        withAnimation(.snappy(duration: 0.22)) {
            if tabs[currentIndex].display != .edit {
                tabs[currentIndex].display = .edit
            } else {
                showPreview(previewMode, allowsSplit: allowsSplit)
            }
        }
    }

    /// allowsSplit：放不放得下左右并排，和边栏同一个条件（WorkspaceShell 的 usesSidebar），小手机横屏也算。
    func showPreview(_ mode: PreviewMode, allowsSplit: Bool) {
        guard let doc = currentDocument, tabs.indices.contains(currentIndex) else { return }
        let effectiveMode = mode.resolved(allowsSplit: allowsSplit)
        if let session = sessions.existingSession(for: doc) {
            session.existingEditorController(for: windowID)?.dismissFindNavigatorIfActive()
        }
        if effectiveMode != .split { dismissKeyboard() }
        withAnimation(.snappy(duration: 0.22)) {
            switch effectiveMode {
            case .auto, .inPlace:
                tabs[currentIndex].display = .preview
            case .split:
                tabs[currentIndex].display = .split
            case .newTab:
                newTab(page: .document(doc), display: .preview, openerID: selectedID)
            }
        }
    }

    func triggerFindInCurrentDocument() {
        guard let doc = currentDocument else { return }
        collapsePersistentFileSheet()
        // 窄屏的「更多」在常驻面板上。面板退场会结束输入，等它完全消失再交给系统查找框。
        pendingFindPath = doc
        if !isPersistentSheetMounted { presentPendingFind() }
    }

    func presentPendingFind() {
        guard let doc = pendingFindPath else { return }
        pendingFindPath = nil
        guard currentDocument == doc, let session = documentSession(for: doc) else { return }
        session.editorController(for: windowID, preferences: editorPreferences).presentFindNavigator()
    }

    func jumpToHeading(line: Int, inDocument path: String) {
        guard let session = documentSession(for: path) else { return }
        let clamped = max(0, line)
        session.setLiveTopLine(Double(clamped), for: windowID)
        if !session.isLoaded {
            session.setPendingJumpLine(clamped, windowID: windowID)
        }
        if currentDisplay == .preview {
            session.scrollPreview(toLine: Double(clamped), windowID: windowID)
        } else {
            session.editorController(for: windowID, preferences: editorPreferences).scrollToZeroBasedLine(clamped, animated: false)
            if currentDisplay == .split {
                session.scrollPreview(toLine: Double(clamped), windowID: windowID)
            }
        }
    }

    // MARK: 真实文件操作（同步保障会话关闭/数据安全与多窗口广播）

    func requestOpenExternalFolder(reauthWorkspaceID: UUID? = nil) {
        dismissKeyboard()
        fileImporterRequest = .externalFolder(reauthWorkspaceID: reauthWorkspaceID)
    }

    /// 文件面板「＋」里的「打开文件…」：原地读写选中的文稿，列在「外部文稿」下。
    func requestOpenExternalFile() {
        dismissKeyboard()
        fileImporterRequest = .externalFile
    }

    /// 长按菜单「在此处…」「在此目录…」里的「导入文件…」：拷进目标目录。
    func requestImportFiles(into folder: String) {
        requestImportFiles(into: .folder(folder))
    }

    func requestImportFiles(into destination: CreateItemDestination) {
        dismissKeyboard()
        fileImporterRequest = .importFiles(destination: destination)
    }

    /// 长按菜单「在此处…」「在此目录…」里的「导入文件夹…」：整个拷进目标目录。
    func requestImportFolder(into folder: String) {
        requestImportFolder(into: .folder(folder))
    }

    func requestImportFolder(into destination: CreateItemDestination) {
        dismissKeyboard()
        fileImporterRequest = .importFolder(destination: destination)
    }

    /// 能不能在这个文件夹里新建、导入（长按菜单的「在此处…」「在此目录…」）。「外部文稿」只放外来的文稿。
    func canAddItems(in folder: String) -> Bool {
        store.isFolder(folder) && store.url(for: folder) != nil
            && !store.isInExternalDocuments(folder) && !store.workspaceNeedsReauth(forPath: folder)
    }

    /// 这个文件夹里能不能再放文件夹。
    func canAddFolders(in folder: String) -> Bool {
        canAddItems(in: folder)
    }

    func handleFileImporterResult(_ result: Result<[URL], Error>, request: FileImporterRequest) {
        fileImporterRequest = nil
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            switch request {
            case .externalFolder(let reauthID):
                mountFolder(url: url, replacingWorkspaceID: reauthID, revealAfterMount: true)
            case .externalFile:
                openExternalFile(url)
            case .importFiles(let destination), .importFolder(let destination):
                importItems(from: urls, into: destination)
            }
        case .failure(let error):
            showError(title: "无法打开项目", message: error.localizedDescription)
        }
    }

    /// 原地打开一个外部文稿（文件面板「打开文件…」）。已经在某个工作区里的直接打开；外部云盘单文件拒绝并提示。
    private func openExternalFile(_ url: URL) {
        Task {
            do {
                if store.isICloudContainerLoading && store.isOwnICloudContainerURL(url) {
                    await shared.waitForICloudStateResolution()
                }
                let path = try await store.registerExternalSingleFile(url: url)
                revealExternalDocument(path)
                openFile(path, inNewTab: currentPage != .startPage && currentDocument != path)
            } catch {
                showError(title: "无法打开文稿", message: error.localizedDescription)
            }
        }
    }

    /// 系统交来的文稿（从「文件」App 或别的 App「用斟酌打开」）：拷贝挪进「外部文稿」文件夹，原件原地打开。
    func openIncomingFile(_ url: URL) {
        Task {
            do {
                if store.isICloudContainerLoading && store.isOwnICloudContainerURL(url) {
                    await shared.waitForICloudStateResolution()
                }
                let path = try await store.receiveIncomingFile(url: url)
                revealExternalDocument(path)
                openFile(path, inNewTab: currentPage != .startPage && currentDocument != path)
            } catch {
                showError(title: "无法打开文稿", message: error.localizedDescription)
            }
        }
    }

    /// 打开的是外部文稿时，文件面板里展开「外部文稿」，下次拉起面板就能看到它。
    private func revealExternalDocument(_ path: String) {
        guard store.isInExternalDocuments(path) else { return }
        let root = WorkspacePath.workspace(of: path)
        setExpanded(root, true)
        if let section = store.workspace(named: root)?.section {
            setLocationSectionExpanded(section, true)
        }
    }

    private func applyShiftedExternalWorkspaceNames() {
        let shifted = store.consumeShiftedWorkspaceNames()
        for pair in shifted {
            for sessionPath in sessions.allSessionPaths() where WorkspacePathMigration.matches(sessionPath, prefix: pair.old) {
                if let nextPath = WorkspacePathMigration.rewritten(sessionPath, from: pair.old, to: pair.new) {
                    sessions.migrateActiveSession(from: sessionPath, to: nextPath)
                }
            }
            shared.broadcastPathRewrite(from: pair.old, to: pair.new)
        }
    }

    func mountFolder(url: URL, replacingWorkspaceID: UUID?, revealAfterMount: Bool = false) {
        Task {
            do {
                if store.isICloudContainerLoading && store.isOwnICloudContainerURL(url) {
                    await shared.waitForICloudStateResolution()
                }
                let ws = try await store.mountExternalFolder(url: url, replacingWorkspaceID: replacingWorkspaceID)
                applyShiftedExternalWorkspaceNames()
                setExpanded(ws.name, true)
                setLocationSectionExpanded(ws.section, true)
                revealTarget = ws.name
                if revealAfterMount && !isFileSheetExpanded {
                    revealImportedWorkspaceID += 1
                }
            } catch {
                showError(title: "无法打开文件夹", message: error.localizedDescription)
            }
        }
    }

    func removeWorkspace(named name: String) {
        Task {
            // 先保存并关闭该工作区下全部打开会话，再释放安全作用域
            let unmounted: Bool
            do {
                unmounted = try await sessions.withClosedDocuments(at: [name]) {
                    await store.unmountExternalWorkspace(named: name)
                }
            } catch {
                showError(title: "无法移除工作区", message: error.localizedDescription)
                return
            }
            guard unmounted else {
                showError(title: "无法移除工作区", message: "“\(name)”当前不可移除。")
                return
            }
            shared.broadcastDeletedPrefix(name)
            applyShiftedExternalWorkspaceNames()
        }
    }

    /// 文件面板「＋」新建文稿/文件夹：遵循「默认新建位置」（本地 / iCloud），对应位置存在「斟酌笔记」就建在其下，否则建在根目录；弹窗附带长按「在此处…」提示。
    func requestCreateFromFileTreeToolbar(_ kind: CreateItemKind) {
        dismissKeyboard()
        let destination = defaultToolbarDestination
        let suggestion: String
        switch kind {
        case .file:
            suggestion = store.suggestedNewDocumentName(at: destination)
        case .folder:
            suggestion = store.suggestedNewFolderName(at: destination)
        }
        createItemRequest = CreateItemRequest(
            kind: kind,
            destination: destination,
            defaultName: suggestion,
            showsLongPressHint: true
        )
    }

    /// 在本机工作区根目录创建顶级文件夹或文稿（用于空「本地工作区」分区入口）。
    func requestCreateInLocalWorkspaceRoot(_ kind: CreateItemKind) {
        dismissKeyboard()
        let destination: CreateItemDestination = .appDocumentsRoot
        let suggestion: String
        switch kind {
        case .file:
            suggestion = store.suggestedNewDocumentName(at: destination)
        case .folder:
            suggestion = store.suggestedNewFolderName(at: destination)
        }
        createItemRequest = CreateItemRequest(kind: kind, destination: destination, defaultName: suggestion)
    }

    /// 在专属 iCloud 容器根目录创建顶级文件夹或文稿（用于空「iCloud工作区」分区入口）。
    func requestCreateInICloud(_ kind: CreateItemKind) {
        guard store.isICloudContainerAvailable else { return }
        dismissKeyboard()
        let destination: CreateItemDestination = .iCloudDocumentsRoot
        let suggestion: String
        switch kind {
        case .file:
            suggestion = store.suggestedNewDocumentName(at: destination)
        case .folder:
            suggestion = store.suggestedNewFolderName(at: destination)
        }
        createItemRequest = CreateItemRequest(kind: kind, destination: destination, defaultName: suggestion)
    }

    /// 触发下载云端未下载的文件或文件夹（照搬系统「文件」App「立即下载」行为）。
    func requestDownloadICloudItem(_ path: String) {
        let isFolder = store.isFolder(path)
        if isFolder {
            showToast("正在从iCloud下载“\(WorkspacePath.name(of: path))”…")
        }
        Task {
            do {
                if isFolder {
                    _ = try await store.downloadICloudItems(under: path)
                } else {
                    _ = try await store.ensureDownloaded(path: path, waitForCurrent: true)
                }
                sessions.retryRecoveredCloudSessions()
            } catch {
                if error is CancellationError { return }
                if let dl = error as? ICloudDownloadError, case .cancelled = dl { return }
                showError(title: "下载失败", message: error.localizedDescription)
            }
        }
    }

    /// 在系统「文件」App 中打开专属 iCloud 容器目录；在设置页内调用可传入局部失败回调避免弹窗被表单遮挡。
    func revealICloudContainerInFilesApp(onFailure: (() -> Void)? = nil) {
        guard let url = store.iCloudDocumentsDirectoryURL,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else {
            if let onFailure {
                onFailure()
            } else {
                showError(title: "无法在“文件”中显示", message: "“文件”App打不开这个位置。")
            }
            return
        }
        components.scheme = "shareddocuments"
        guard let filesURL = components.url else {
            if let onFailure {
                onFailure()
            } else {
                showError(title: "无法在“文件”中显示", message: "“文件”App打不开这个位置。")
            }
            return
        }
        UIApplication.shared.open(filesURL) { [weak self] opened in
            guard !opened else { return }
            MainActor.assumeIsolated {
                if let onFailure {
                    onFailure()
                } else {
                    self?.showError(title: "无法在“文件”中显示", message: "“文件”App打不开这个位置。")
                }
            }
        }
    }

    func requestCreateDocument(in folder: String? = nil) {
        dismissKeyboard()
        let destination: CreateItemDestination = (folder?.isEmpty == false) ? .folder(folder!) : targetDestinationForNewItem
        let suggestion = store.suggestedNewDocumentName(at: destination)
        createItemRequest = CreateItemRequest(kind: .file, destination: destination, defaultName: suggestion)
    }

    func requestCreateFolder(in folder: String? = nil) {
        dismissKeyboard()
        let destination: CreateItemDestination = (folder?.isEmpty == false) ? .folder(folder!) : targetDestinationForNewItem
        let suggestion = store.suggestedNewFolderName(at: destination)
        createItemRequest = CreateItemRequest(kind: .folder, destination: destination, defaultName: suggestion)
    }

    func confirmCreateItem(_ request: CreateItemRequest, inputName: String) {
        let trimmed = inputName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName = trimmed.isEmpty ? nil : trimmed
        switch request.kind {
        case .file:
            createDocument(at: request.destination, named: effectiveName)
        case .folder:
            createFolder(at: request.destination, named: effectiveName)
        }
    }

    /// 导入：拷进 `destination`，原件不动。只导入了一篇文稿时直接打开它，其余情况在文件面板里展开并滚到第一项。
    private func importItems(from sourceURLs: [URL], into destination: CreateItemDestination) {
        Task {
            do {
                let hasCloudOnly = await Task.detached(priority: .userInitiated) {
                    WorkspaceStore.containsCloudOnlySource(in: sourceURLs)
                }.value
                if hasCloudOnly {
                    showToast("正在从iCloud下载所选项目…")
                }
                let imported = try await store.importItems(from: sourceURLs, into: destination)
                guard let first = imported.first else { return }
                switch destination {
                case .folder(let folder):
                    setExpanded(folder, true)
                case .builtIn(let name):
                    setLocationSectionExpanded(.workspace, true)
                    setExpanded(name, true)
                case .iCloudBuiltIn(let name):
                    setLocationSectionExpanded(.iCloud, true)
                    setExpanded(WorkspacePath.iCloudLogicalRoot(forFolderName: name), true)
                case .appDocumentsRoot:
                    setLocationSectionExpanded(.workspace, true)
                case .iCloudDocumentsRoot:
                    setLocationSectionExpanded(.iCloud, true)
                }
                if imported.count == 1, store.isFile(first), store.isEditableTextFile(first) {
                    openFileFromFileTree(first)
                } else {
                    revealTarget = first
                }
            } catch {
                showError(title: "导入失败", message: error.localizedDescription)
            }
        }
    }

    func createDocument(in folder: String? = nil, named customName: String? = nil) {
        let destination: CreateItemDestination = (folder?.isEmpty == false) ? .folder(folder!) : targetDestinationForNewItem
        createDocument(at: destination, named: customName)
    }

    func createDocument(at destination: CreateItemDestination, named customName: String? = nil) {
        Task {
            do {
                let created = try await store.createDocument(at: destination, named: customName)
                let parent = WorkspacePath.parent(of: created)
                let root = WorkspacePath.workspace(of: created)
                if let section = store.workspace(named: root)?.section {
                    setLocationSectionExpanded(section, true)
                } else if store.isRootLooseFile(created) {
                    setLocationSectionExpanded(WorkspacePath.isICloudContainerPath(created) ? .iCloud : .workspace, true)
                }
                if !parent.isEmpty { setExpanded(parent, true) }
                openFileFromFileTree(created)
            } catch {
                showError(title: "新建文稿失败", message: error.localizedDescription)
            }
        }
    }

    func createDocumentAtFullPath(_ fullPath: String) {
        Task {
            do {
                let created = try await store.createDocumentAtFullLogicalPath(fullPath)
                openFile(created)
            } catch {
                showError(title: "新建文稿失败", message: error.localizedDescription)
            }
        }
    }

    func createFolder(in folder: String? = nil, named customName: String? = nil) {
        let destination: CreateItemDestination = (folder?.isEmpty == false) ? .folder(folder!) : targetDestinationForNewItem
        createFolder(at: destination, named: customName)
    }

    func createFolder(at destination: CreateItemDestination, named customName: String? = nil) {
        Task {
            do {
                let created = try await store.createFolder(at: destination, named: customName)
                let parent = WorkspacePath.parent(of: created)
                let root = WorkspacePath.workspace(of: created)
                if let section = store.workspace(named: root)?.section {
                    setLocationSectionExpanded(section, true)
                }
                if !parent.isEmpty { setExpanded(parent, true) }
                setExpanded(created, true)
                revealTarget = created
            } catch {
                showError(title: "新建文件夹失败", message: error.localizedDescription)
            }
        }
    }

    /// 文件树「拷贝」：先确保已打开会话内容落盘，再按系统「文件」习惯把文件 URL 写入剪贴板；同时记下来给「在此处粘贴」用。
    func copyFileTreeItem(_ path: String) {
        pendingCopy?.cancel()
        guard let url = store.transferURL(for: path) else { return }
        pendingCopy = Task {
            do {
                try await prepareForTransfer(path, expectedURL: url)
                guard !Task.isCancelled else { return }
                fileClipboard = FileClipboardItem(operation: .copy, path: path)
                UIPasteboard.general.url = url
            } catch {
                if !Task.isCancelled && pendingErrorAlert == nil {
                    showError(title: "拷贝失败", message: error.localizedDescription)
                }
            }
        }
    }

    /// 文件树「剪切」：记下来，在别的文件夹「在此处粘贴」时移过去。根文件夹不能剪切。
    func cutFileTreeItem(_ path: String) {
        guard !store.isRootWorkspace(path) else { return }
        pendingCopy?.cancel()
        fileClipboard = FileClipboardItem(operation: .cut, path: path)
    }

    /// 能不能把拷贝或剪切的项目粘贴到这个文件夹（不能粘进自己或自己的子文件夹；剪切的粘回原处没有意义）。
    func canPasteFileTreeItem(intoFolder destFolder: String) -> Bool {
        guard let item = fileClipboard,
              store.isFolder(destFolder),
              store.isFile(item.path) || store.isFolder(item.path)
        else { return false }
        if item.operation == .cut && store.isRootWorkspace(item.path) { return false }
        // 「外部文稿」只放外来的文稿
        if store.isInExternalDocuments(destFolder) { return false }
        if store.isFolder(item.path), destFolder == item.path || destFolder.hasPrefix(item.path + "/") {
            return false
        }
        if item.operation == .cut && WorkspacePath.parent(of: item.path) == destFolder { return false }
        return true
    }

    /// 能不能把拷贝或剪切的项目粘贴到本机或 iCloud 工作区根目录（用于根目录散文稿的「在此处粘贴」）。
    func canPasteFileTreeItem(intoRootICloud isICloud: Bool) -> Bool {
        guard let item = fileClipboard,
              store.isFile(item.path) || store.isFolder(item.path)
        else { return false }
        if isICloud && !store.isICloudContainerAvailable { return false }
        if item.operation == .cut {
            if store.isRootWorkspace(item.path) { return false }
            let alreadyInTargetRoot = WorkspacePath.parent(of: item.path).isEmpty
                && WorkspacePath.isICloudContainerPath(item.path) == isICloud
                && !WorkspacePath.isDeviceScopePath(item.path)
            if alreadyInTargetRoot { return false }
        }
        return true
    }

    func pasteFileTreeItem(intoRootICloud isICloud: Bool) {
        guard let item = fileClipboard, canPasteFileTreeItem(intoRootICloud: isICloud) else { return }
        switch item.operation {
        case .cut:
            fileClipboard = nil
            if isICloud {
                moveToICloudRoot(paths: [item.path])
            } else {
                moveToLocalRoot(paths: [item.path])
            }
        case .copy:
            guard let url = store.transferURL(for: item.path) else { return }
            let destination: CreateItemDestination = isICloud ? .iCloudDocumentsRoot : .appDocumentsRoot
            Task {
                do {
                    try await prepareForTransfer(item.path, expectedURL: url)
                    let created = try await store.importItems(from: [url], into: destination)
                    if let first = created.first {
                        setLocationSectionExpanded(isICloud ? .iCloud : .workspace, true)
                        revealTarget = first
                    }
                } catch {
                    showError(title: "粘贴失败", message: error.localizedDescription)
                }
            }
        }
    }

    /// 在此处粘贴：剪切的移过来，拷贝的拷过来；同名时都先问（替换、保留两者、跳过，作者定）。
    func pasteFileTreeItem(intoFolder destFolder: String) {
        guard let item = fileClipboard, canPasteFileTreeItem(intoFolder: destFolder) else { return }
        switch item.operation {
        case .cut:
            fileClipboard = nil
            move(paths: [item.path], toFolder: destFolder)
        case .copy:
            copyItems([item.path], toFolder: destFolder, policy: .ask)
        }
    }

    private func replacementTargets(_ paths: [String], in dest: String, policy: MoveConflictPolicy) -> [String] {
        guard policy == .replace else { return [] }
        return paths.map { path in
            let name = store.diskName(for: path)
            let existingName = store.conflictingChildName(for: name, inFolder: dest) ?? name
            return "\(dest)/\(existingName)"
        }
    }

    private func copyItems(_ paths: [String], toFolder dest: String, policy: MoveConflictPolicy) {
        Task {
            let targets = replacementTargets(paths, in: dest, policy: policy)
            do {
                for path in paths {
                    guard let url = store.transferURL(for: path) else { throw CocoaError(.fileNoSuchFile) }
                    try await prepareForTransfer(path, expectedURL: url)
                }
                let result = try await sessions.withClosedDocuments(at: targets) {
                    try await store.copy(paths: paths, toFolder: dest, conflictPolicy: policy)
                }
                applyCopied(result, into: dest)
            } catch let error as PartialFileOperationError<MoveResult> {
                applyCopied(error.completed, into: dest)
                showError(title: "粘贴失败", message: error.localizedDescription)
            } catch {
                showError(title: "粘贴失败", message: error.localizedDescription)
            }
        }
    }

    private func applyCopied(_ result: MoveResult, into dest: String) {
        for path in result.replacedPaths { shared.broadcastDeletedPrefix(path) }
        if let created = result.mapping.values.first {
            setExpanded(dest, true)
            revealTarget = created
        }
        if let firstConflict = result.conflicts.first {
            let rest = Array(result.conflicts.dropFirst().map(\.sourcePath))
            pendingMoveConflict = PendingMoveConflict(conflict: firstConflict, remainingPaths: rest, isCopy: true)
        }
    }

    /// 在“文件”中显示：用系统「文件」App 打开这个文件夹，或文件所在的文件夹（不调用已弃用的 canOpenURL，打不开再提示）。
    func revealInFilesApp(_ path: String) {
        guard let url = store.url(for: path) else { return }
        let folder = store.isFolder(path) ? url : url.deletingLastPathComponent()
        guard var components = URLComponents(url: folder, resolvingAgainstBaseURL: false) else { return }
        components.scheme = "shareddocuments"
        guard let filesURL = components.url else { return }
        UIApplication.shared.open(filesURL) { [weak self] opened in
            guard !opened else { return }
            MainActor.assumeIsolated {
                self?.showError(title: "无法在“文件”中显示", message: "“文件”App打不开这个位置。")
            }
        }
    }

    /// 打开时间线、打开 Git：iCloud 工作区与 Git 互斥；其余阶段 2 随 Git 工作台（libgit2）一起接入。
    func openGitOrTimeline(for path: String, isRoot: Bool) {
        if store.isInICloudWorkspace(path) {
            showToast("iCloud工作区不支持Git，同步.git可能导致仓库损坏")
            return
        }
        showToast(isRoot ? "Git工作台尚未推出" : "时间线尚未推出")
    }

    func shareFileTreeItem(_ path: String, sourceView: UIView? = nil) {
        guard !hasAnyModalPresented else { return }
        guard let url = store.transferURL(for: path) else {
            showError(title: "无法共享", message: "找不到该项目的本地文件位置。")
            return
        }
        isPresentingShareSheet = true
        dismissKeyboard()
        Task { [self] in
            do {
                // 先下载与落盘再获取当前顶层 presenter，避免长时间下载后旧 presenter 失效导致共享表单静默失败
                try await prepareForTransfer(path, expectedURL: url)
                let presenter = await ShareSheetPresenter.readyPresenter(in: windowScene)
                guard !hasOtherModalPresented else {
                    isPresentingShareSheet = false
                    return
                }
                guard let presenter else {
                    isPresentingShareSheet = false
                    showError(title: "无法共享", message: "当前窗口暂时无法显示共享表单，请稍后再试。")
                    return
                }
                ShareSheetPresenter.present(url: url, from: presenter, sourceView: sourceView) { [weak self] in
                    self?.isPresentingShareSheet = false
                }
            } catch {
                isPresentingShareSheet = false
                if pendingErrorAlert == nil {
                    showError(title: "无法共享", message: error.localizedDescription)
                }
            }
        }
    }

    func rename(path: String, to newName: String) {
        Task {
            // P0：改名前必须先保存并关闭路径及其全部子路径下的会话，再走 NSFileCoordinator 移动
            do {
                let updated = try await sessions.withClosedDocuments(at: [path]) {
                    try await store.rename(path: path, to: newName)
                }
                shared.broadcastPathRewrite(from: path, to: updated)
            } catch {
                showError(title: "重新命名失败", message: error.localizedDescription)
            }
        }
    }

    func duplicate(path: String) {
        Task {
            do {
                let created = try await sessions.withClosedDocuments(at: [path]) {
                    try await store.duplicate(path: path)
                }
                revealTarget = created
            } catch {
                showError(title: "复制失败", message: error.localizedDescription)
            }
        }
    }

    func requestMove(_ paths: [String]) {
        presentSheet(.movePicker(MoveRequest(paths: paths)))
    }

    func moveToICloudRoot(paths: [String]) {
        Task {
            do {
                let result = try await sessions.withClosedDocuments(at: paths) {
                    try await store.moveToICloudDocumentsRoot(paths: paths)
                }
                applyMovedToICloudRoot(result)
            } catch let error as PartialFileOperationError<MoveResult> {
                applyMovedToICloudRoot(error.completed)
                showError(title: "移动失败", message: error.localizedDescription)
            } catch {
                showError(title: "移动失败", message: error.localizedDescription)
            }
        }
    }

    private func applyMovedToICloudRoot(_ result: MoveResult) {
        for (old, new) in result.mapping {
            shared.broadcastPathRewrite(from: old, to: new)
        }
        if !result.mapping.isEmpty {
            setLocationSectionExpanded(.iCloud, true)
        }
        if let first = result.mapping.values.first {
            let root = WorkspacePath.workspace(of: first)
            if !root.isEmpty && store.isFolder(root) { setExpanded(root, true) }
            revealTarget = first
        }
    }

    func moveToLocalRoot(paths: [String]) {
        Task {
            do {
                let result = try await sessions.withClosedDocuments(at: paths) {
                    try await store.moveToLocalDocumentsRoot(paths: paths)
                }
                applyMovedToLocalRoot(result)
            } catch let error as PartialFileOperationError<MoveResult> {
                applyMovedToLocalRoot(error.completed)
                showError(title: "移动失败", message: error.localizedDescription)
            } catch {
                showError(title: "移动失败", message: error.localizedDescription)
            }
        }
    }

    private func applyMovedToLocalRoot(_ result: MoveResult) {
        for (old, new) in result.mapping {
            shared.broadcastPathRewrite(from: old, to: new)
        }
        if !result.mapping.isEmpty {
            setLocationSectionExpanded(.workspace, true)
        }
        if let first = result.mapping.values.first {
            let root = WorkspacePath.workspace(of: first)
            if !root.isEmpty && store.isFolder(root) { setExpanded(root, true) }
            revealTarget = first
        }
    }

    func move(paths: [String], toFolder dest: String, policy: MoveConflictPolicy = .ask) {
        Task {
            let targets = replacementTargets(paths, in: dest, policy: policy)
            do {
                let result = try await sessions.withClosedDocuments(at: paths + targets) {
                    try await store.move(paths: paths, toFolder: dest, conflictPolicy: policy)
                }
                applyMoved(result, into: dest)
            } catch let error as PartialFileOperationError<MoveResult> {
                applyMoved(error.completed, into: dest)
                showError(title: "移动失败", message: error.localizedDescription)
            } catch {
                showError(title: "移动失败", message: error.localizedDescription)
            }
        }
    }

    /// 先关掉被替换的，再把移走的标签页、收藏改到新路径。
    private func applyMoved(_ result: MoveResult, into dest: String) {
        for path in result.replacedPaths { shared.broadcastDeletedPrefix(path) }
        for (old, new) in result.mapping {
            shared.broadcastPathRewrite(from: old, to: new)
        }
        if !result.mapping.isEmpty {
            setExpanded(dest, true)
        }
        if let firstConflict = result.conflicts.first {
            let rest = Array(result.conflicts.dropFirst().map(\.sourcePath))
            pendingMoveConflict = PendingMoveConflict(conflict: firstConflict, remainingPaths: rest)
        }
    }

    func resolveMoveConflict(_ pending: PendingMoveConflict, policy: MoveConflictPolicy) {
        pendingMoveConflict = nil
        let targets = [pending.conflict.sourcePath] + pending.remainingPaths
        if pending.isCopy {
            copyItems(targets, toFolder: pending.conflict.destinationFolder, policy: policy)
        } else {
            move(paths: targets, toFolder: pending.conflict.destinationFolder, policy: policy)
        }
    }

    func requestDelete(_ paths: [String]) {
        pendingDeleteRequest = PendingDeleteRequest(paths: paths, isPermanentFallback: false)
    }

    func confirmDelete(_ req: PendingDeleteRequest) {
        pendingDeleteRequest = nil
        Task {
            do {
                let result = try await sessions.withClosedDocuments(at: req.paths) {
                    try await store.trashOrDelete(paths: req.paths, permanently: req.isPermanentFallback)
                }
                for p in result.deletedPaths {
                    shared.broadcastDeletedPrefix(p)
                }
                if !result.needsPermanentConfirmation.isEmpty {
                    pendingDeleteRequest = PendingDeleteRequest(
                        paths: result.needsPermanentConfirmation,
                        isPermanentFallback: true
                    )
                }
            } catch let error as PartialFileOperationError<DeleteResult> {
                for p in error.completed.deletedPaths {
                    shared.broadcastDeletedPrefix(p)
                }
                showError(title: "删除失败", message: error.localizedDescription)
            } catch {
                showError(title: "删除失败", message: error.localizedDescription)
            }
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
            let parent = displayParent(of: path)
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

    // MARK: 跨窗口引用更新与持久化

    func rewriteWindowReferences(from oldPrefix: String, to newPrefix: String) {
        // 等用户回答的补救框绑着旧路径（重试也按旧路径核对）：文稿在别处被改名、挪了位置以后它就对不上了，收起来。
        // 没保存的文字还在跟着换了路径的会话里，用户再关一次会按新路径重新问
        if let pending = pendingUnsavedClose, WorkspacePathMigration.matches(pending.path, prefix: oldPrefix) {
            pendingUnsavedClose = nil
        }
        for i in tabs.indices {
            tabs[i].historyEntries = tabs[i].historyEntries.map { entry in
                if case .document(let p) = entry.page,
                   let next = WorkspacePathMigration.rewritten(p, from: oldPrefix, to: newPrefix)
                {
                    return TabHistoryEntry(page: .document(next), display: entry.display)
                }
                return entry
            }
            tabs[i].pathForwardStack = tabs[i].pathForwardStack.map { p in
                WorkspacePathMigration.rewritten(p, from: oldPrefix, to: newPrefix) ?? p
            }
        }
        for i in recentlyClosed.indices {
            recentlyClosed[i].historyEntries = recentlyClosed[i].historyEntries.map { entry in
                if case .document(let p) = entry.page,
                   let next = WorkspacePathMigration.rewritten(p, from: oldPrefix, to: newPrefix)
                {
                    return TabHistoryEntry(page: .document(next), display: entry.display)
                }
                return entry
            }
            recentlyClosed[i].pathForwardStack = recentlyClosed[i].pathForwardStack.map { p in
                WorkspacePathMigration.rewritten(p, from: oldPrefix, to: newPrefix) ?? p
            }
        }
        if let mappedLast = WorkspacePathMigration.rewritten(lastOpenedFolder, from: oldPrefix, to: newPrefix) {
            lastOpenedFolder = mappedLast
        }
        if let p = pendingConflictReloadPath,
           let next = WorkspacePathMigration.rewritten(p, from: oldPrefix, to: newPrefix)
        {
            pendingConflictReloadPath = next
        }
        if let p = pendingUTF8ConvertPath,
           let next = WorkspacePathMigration.rewritten(p, from: oldPrefix, to: newPrefix)
        {
            pendingUTF8ConvertPath = next
        }
        if let item = fileClipboard,
           let next = WorkspacePathMigration.rewritten(item.path, from: oldPrefix, to: newPrefix)
        {
            fileClipboard = FileClipboardItem(operation: item.operation, path: next)
        }
        if let sheet = activeSheet {
            activeSheet = rewrittenSheet(sheet, from: oldPrefix, to: newPrefix)
        }
        if let sheet = pendingActiveSheet {
            pendingActiveSheet = rewrittenSheet(sheet, from: oldPrefix, to: newPrefix)
        }
    }

    private func rewrittenSheet(_ sheet: ActiveSheet, from oldPrefix: String, to newPrefix: String) -> ActiveSheet {
        switch sheet {
        case .settings:
            return .settings
        case .outline(let path):
            return .outline(WorkspacePathMigration.rewritten(path, from: oldPrefix, to: newPrefix) ?? path)
        case .stats(let path):
            return .stats(WorkspacePathMigration.rewritten(path, from: oldPrefix, to: newPrefix) ?? path)
        case .movePicker(let req):
            let mapped = req.paths.map { WorkspacePathMigration.rewritten($0, from: oldPrefix, to: newPrefix) ?? $0 }
            return mapped == req.paths ? sheet : .movePicker(MoveRequest(paths: mapped))
        }
    }

    private func sheetMatches(_ sheet: ActiveSheet, predicate: (String) -> Bool) -> Bool {
        switch sheet {
        case .settings:
            return false
        case .outline(let path), .stats(let path):
            return predicate(path)
        case .movePicker(let req):
            return req.paths.contains(where: predicate)
        }
    }

    func cleanupWindowDeletedPrefix(_ prefix: String) {
        let matches: (String) -> Bool = { WorkspacePathMigration.matches($0, prefix: prefix) }
        for i in tabs.indices {
            let previousPage = tabs[i].currentPage
            tabs[i].historyEntries = tabs[i].historyEntries.map { entry in
                if case .document(let p) = entry.page, matches(p) {
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            tabs[i].pathForwardStack.removeAll(where: matches)
            if previousPage != tabs[i].currentPage {
                tabSnapshots.removeValue(forKey: tabs[i].id)
            }
        }
        recentlyClosed.removeAll { tab in
            if let p = tab.documentPath, matches(p) { return true }
            return false
        }
        for i in recentlyClosed.indices {
            recentlyClosed[i].historyEntries = recentlyClosed[i].historyEntries.map { entry in
                if case .document(let p) = entry.page, matches(p) {
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            recentlyClosed[i].pathForwardStack.removeAll(where: matches)
        }
        if let sheet = activeSheet, sheetMatches(sheet, predicate: matches) { activeSheet = nil }
        if let sheet = pendingActiveSheet, sheetMatches(sheet, predicate: matches) { pendingActiveSheet = nil }
        if let item = fileClipboard, matches(item.path) { fileClipboard = nil }
        if matches(lastOpenedFolder) { lastOpenedFolder = WorkspaceStore.defaultWorkspaceName }
        if let p = pendingConflictReloadPath, matches(p) { pendingConflictReloadPath = nil }
        if let p = pendingUTF8ConvertPath, matches(p) { pendingUTF8ConvertPath = nil }
    }

    func cleanupICloudContainerPaths() {
        pendingQuickLookTask?.cancel()
        if let sheet = activeSheet, sheetReferencesICloud(sheet) {
            activeSheet = nil
        }
        if let sheet = pendingActiveSheet, sheetReferencesICloud(sheet) {
            pendingActiveSheet = nil
        }
        if let item = fileClipboard, WorkspacePath.isICloudContainerPath(item.path) {
            fileClipboard = nil
        }
        if let p = pendingConflictReloadPath, WorkspacePath.isICloudContainerPath(p) {
            pendingConflictReloadPath = nil
        }
        if let p = pendingUTF8ConvertPath, WorkspacePath.isICloudContainerPath(p) {
            pendingUTF8ConvertPath = nil
        }
        for i in tabs.indices {
            let previousPage = tabs[i].currentPage
            tabs[i].historyEntries = tabs[i].historyEntries.map { entry in
                if case .document(let p) = entry.page, WorkspacePath.isICloudContainerPath(p) {
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            tabs[i].pathForwardStack.removeAll(where: WorkspacePath.isICloudContainerPath)
            if previousPage != tabs[i].currentPage {
                tabSnapshots.removeValue(forKey: tabs[i].id)
            }
        }
        recentlyClosed.removeAll { tab in
            if let p = tab.documentPath, WorkspacePath.isICloudContainerPath(p) { return true }
            return false
        }
        for i in recentlyClosed.indices {
            recentlyClosed[i].historyEntries = recentlyClosed[i].historyEntries.map { entry in
                if case .document(let p) = entry.page, WorkspacePath.isICloudContainerPath(p) {
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            recentlyClosed[i].pathForwardStack.removeAll(where: WorkspacePath.isICloudContainerPath)
        }
        if WorkspacePath.isICloudContainerPath(lastOpenedFolder) {
            lastOpenedFolder = WorkspaceStore.defaultWorkspaceName
        }
    }

    private func sheetReferencesICloud(_ sheet: ActiveSheet) -> Bool {
        sheetMatches(sheet, predicate: WorkspacePath.isICloudContainerPath)
    }

    /// iCloud 状态落定后清理冷启动期间暂留的失效 `iCloud:` 标签页与历史记录。
    func pruneStaleICloudTabs() {
        var changed = false
        for i in tabs.indices {
            let previousPage = tabs[i].currentPage
            let nextEntries = tabs[i].historyEntries.map { entry -> TabHistoryEntry in
                if case .document(let p) = entry.page,
                   WorkspacePath.isICloudContainerPath(p),
                   !store.isFile(p),
                   sessions.existingSession(for: p)?.wasDeletedRemotely != true
                {
                    changed = true
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            tabs[i].historyEntries = nextEntries
            tabs[i].pathForwardStack.removeAll { p in
                WorkspacePath.isICloudContainerPath(p) && !store.isFile(p) && !store.isFolder(p)
            }
            if previousPage != tabs[i].currentPage {
                tabSnapshots.removeValue(forKey: tabs[i].id)
            }
        }
        recentlyClosed.removeAll { tab in
            guard let p = tab.documentPath, WorkspacePath.isICloudContainerPath(p) else { return false }
            return !store.isFile(p)
        }
        if WorkspacePath.isICloudContainerPath(lastOpenedFolder), !store.isFolder(lastOpenedFolder) {
            lastOpenedFolder = WorkspaceStore.defaultWorkspaceName
        }
        if changed {
            shared.pruneAllUnusedSessions()
        }
    }

    func pruneStaleRecentlyClosed() {
        recentlyClosed.removeAll { tab in
            guard let p = tab.documentPath else { return true }
            return !(store.isFile(p) || store.workspaceNeedsReauth(forPath: p) || store.standaloneFileNeedsReauth(at: p))
        }
    }

    /// 供冷启动尚未创建 WindowModel 时（如切换 Apple ID）直接清洗持久化的旧账号 iCloud 标签页与最近关闭记录。
    static func scrubPersistedICloudTabs(in defaults: UserDefaults) {
        guard let data = defaults.data(forKey: tabsKey),
              let saved = try? JSONDecoder().decode(SavedTabsPayload.self, from: data)
        else { return }
        let scrubbedTabs = saved.tabs.map { tab -> BrowserTab in
            var copy = tab
            copy.historyEntries = copy.historyEntries.map { entry in
                if case .document(let p) = entry.page, WorkspacePath.isICloudContainerPath(p) {
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            copy.pathForwardStack.removeAll(where: WorkspacePath.isICloudContainerPath)
            return copy
        }
        let scrubbedClosed = saved.recentlyClosed?.compactMap { tab -> BrowserTab? in
            if let p = tab.documentPath, WorkspacePath.isICloudContainerPath(p) { return nil }
            var copy = tab
            copy.historyEntries = copy.historyEntries.map { entry in
                if case .document(let p) = entry.page, WorkspacePath.isICloudContainerPath(p) {
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            copy.pathForwardStack.removeAll(where: WorkspacePath.isICloudContainerPath)
            return copy
        }
        let payload = SavedTabsPayload(tabs: scrubbedTabs, selectedID: saved.selectedID, recentlyClosed: scrubbedClosed)
        if let encoded = try? JSONEncoder().encode(payload) {
            defaults.set(encoded, forKey: tabsKey)
        }
    }

    func saveTabs() {
        guard persistsPrimaryTabs else { return }
        let payload = SavedTabsPayload(tabs: tabs, selectedID: selectedID, recentlyClosed: recentlyClosed)
        if let data = try? JSONEncoder().encode(payload) {
            shared.defaults.set(data, forKey: Self.tabsKey)
        }
    }

    private func restoreTabs() {
        guard let data = shared.defaults.data(forKey: Self.tabsKey),
              let saved = try? JSONDecoder().decode(SavedTabsPayload.self, from: data),
              !saved.tabs.isEmpty
        else { return }

        var missingNames: [String] = []
        var standaloneReauthNames: Set<String> = []
        let cleaned = saved.tabs.map { tab -> BrowserTab in
            var copy = tab
            copy.historyEntries = copy.historyEntries.map { entry in
                if case .document(let rawPath) = entry.page {
                    let p = store.migrateLegacyLogicalPath(rawPath)
                    let migratedEntry = TabHistoryEntry(page: .document(p), display: entry.display)
                    if store.standaloneFileNeedsReauth(at: p) {
                        standaloneReauthNames.insert(WorkspacePath.name(of: p))
                        return migratedEntry
                    }
                    if store.isFile(p) || store.workspaceNeedsReauth(forPath: p) || store.isPossiblyPendingICloudPath(p) {
                        return migratedEntry
                    }
                    missingNames.append(WorkspacePath.name(of: p))
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            copy.pathForwardStack = copy.pathForwardStack.map { store.migrateLegacyLogicalPath($0) }
            if copy.historyEntries.isEmpty {
                copy.historyEntries = [TabHistoryEntry(page: .startPage, display: .edit)]
            }
            copy.historyIndex = min(max(0, copy.historyIndex), copy.historyEntries.count - 1)
            return copy
        }

        tabs = cleaned
        if let id = saved.selectedID, cleaned.contains(where: { $0.id == id }) {
            selectedID = id
        } else {
            selectedID = cleaned[0].id
        }

        if let closed = saved.recentlyClosed {
            recentlyClosed = closed.compactMap { tab -> BrowserTab? in
                var copy = tab
                copy.historyEntries = copy.historyEntries.map { entry in
                    if case .document(let rawPath) = entry.page {
                        return TabHistoryEntry(page: .document(store.migrateLegacyLogicalPath(rawPath)), display: entry.display)
                    }
                    return entry
                }
                copy.pathForwardStack = copy.pathForwardStack.map { store.migrateLegacyLogicalPath($0) }
                guard let p = copy.documentPath else { return nil }
                let valid = store.isFile(p)
                    || store.workspaceNeedsReauth(forPath: p)
                    || store.standaloneFileNeedsReauth(at: p)
                    || store.isPossiblyPendingICloudPath(p)
                return valid ? copy : nil
            }
        }

        var messages: [String] = []
        if !missingNames.isEmpty {
            let uniqueMissing = Array(Set(missingNames)).sorted()
            messages.append("上次打开的文稿已移动或删除：\(uniqueMissing.prefix(2).joined(separator: "、"))。")
        }
        if !standaloneReauthNames.isEmpty {
            let names = standaloneReauthNames.sorted().prefix(2).joined(separator: "、")
            messages.append("请从“文件”App重新打开外部文稿：\(names)。")
        }
        if !messages.isEmpty { showToast(messages.joined(separator: "\n")) }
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

// MARK: - 菜单命令、导出与界面状态辅助

extension WindowModel {
    /// 有弹窗、表单、全屏总览或文件选择器正在显示（用于防止共享表单冲突以及键盘态判断）。
    var hasAnyModalPresented: Bool { isPresentingShareSheet || hasOtherModalPresented }

    /// 需要把常驻文件面板钉在当前显隐态的弹窗（提示框、文件选择器、总览、快速查看、共享）：
    /// 不含 `activeSheet` / `pendingActiveSheet`，因为顶层表单始终由主界面弹出、会先收起常驻面板，转屏时不重现。
    var pinsPersistentSheetVisibility: Bool { isPresentingShareSheet || hasSheetPinnedModal }

    private var hasOtherModalPresented: Bool {
        activeSheet != nil
            || pendingActiveSheet != nil
            || hasSheetPinnedModal
    }

    private var hasSheetPinnedModal: Bool {
        showsOverview
            || createItemRequest != nil
            || renameRequest != nil
            || pendingMoveConflict != nil
            || pendingDeleteRequest != nil
            || pendingRemoveWorkspace != nil
            || pendingDeleteAppFolder != nil
            || pendingExternalURL != nil
            || pendingMissingLocalLink != nil
            || pendingGlobalReplace != nil
            || pendingErrorAlert != nil
            || preferencesSyncPrompt != nil
            || pendingUnsavedClose != nil
            || pendingConflictReloadPath != nil
            || pendingUTF8ConvertPath != nil
            || isSavingBeforeClose
            || fileImporterRequest != nil
            || quickLookURL != nil
    }

    func reopenMostRecentlyClosedTab() {
        guard let first = recentlyClosed.first else { return }
        reopenClosedTab(first.id)
    }

    func presentSheet(_ sheet: ActiveSheet) {
        guard !pinsPersistentSheetVisibility else { return }
        pendingQuickLookTask?.cancel()
        dismissKeyboard()
        if isPersistentSheetMounted {
            pendingActiveSheet = sheet
        } else {
            pendingActiveSheet = nil
            activeSheet = sheet
        }
    }

    func presentPendingSheet() {
        guard let sheet = pendingActiveSheet else { return }
        pendingActiveSheet = nil
        activeSheet = sheet
    }

    func presentSettings() {
        presentSheet(.settings)
    }

    /// ⌃Tab、⌃⇧Tab：循环切换相邻标签页。
    func selectAdjacentTab(offset: Int) {
        guard tabs.count > 1 else { return }
        let next = ((currentIndex + offset) % tabs.count + tabs.count) % tabs.count
        selectTab(tabs[next].id)
    }

    /// ⌘1–⌘9：与 Safari 一致，⌘9 总是最后一个标签页。
    func selectTab(atPosition position: Int) {
        guard !tabs.isEmpty else { return }
        let index = position >= 9 ? tabs.count - 1 : position - 1
        guard tabs.indices.contains(index) else { return }
        selectTab(tabs[index].id)
    }

    /// 宽屏开合边栏（顶栏的边栏按钮）；窄屏展开或收起文件面板（菜单「显示文件」）。宽屏的 ⌃⌘S 由系统分栏自己处理。
    func toggleSidebarFromCommand() {
        if usesSidebarLayout {
            persistSidebarVisibility(columnVisibility == .detailOnly ? .all : .detailOnly)
        } else if isFileSheetExpanded {
            collapsePersistentFileSheet()
        } else {
            dismissKeyboard()
            fileTreeDetent = .medium
        }
    }

    // MARK: 共享与导出

    func fileURL(for path: String) -> URL? {
        store.url(for: path)
    }

    /// 已打开文稿取编辑器里的最新文字，没打开的从磁盘读。
    func currentText(of path: String) -> String {
        sessions.existingSession(for: path)?.currentText ?? store.readTextFromDisk(at: path) ?? ""
    }

    func copyMarkdownSource(of path: String) {
        UIPasteboard.general.setItems([
            [UTType.utf8PlainText.identifier: currentText(of: path)],
        ], options: [:])
    }

    /// 拷贝为富文本：同时放 HTML 和纯文本，粘贴到「邮件」「备忘录」保留格式。
    func copyRichText(of path: String) {
        let markdown = currentText(of: path)
        var item: [String: Any] = [UTType.utf8PlainText.identifier: markdown]
        if let html = RichTextHTMLRenderer.renderDocument(markdown).data(using: .utf8) {
            item[UTType.html.identifier] = html
        }
        UIPasteboard.general.setItems([item], options: [:])
    }

    /// 等待保存期间，别的窗口可能已经改名、移走文件或换了同名工作区；若文件或文件夹含仅在云端的文件则先下载到位。
    func prepareForTransfer(_ path: String, expectedURL: URL) async throws {
        guard store.transferURL(for: path) == expectedURL else {
            throw FileOperationBlocked.changed(WorkspacePath.name(of: path))
        }
        if store.isFolder(path) || store.isCloudOnlyFile(path) {
            try await store.ensureSubtreeDownloaded(under: path)
        }
        try await sessions.flushSaves(under: path)
        guard store.transferURL(for: path) == expectedURL, FileManager.default.fileExists(atPath: expectedURL.path)
        else { throw FileOperationBlocked.changed(WorkspacePath.name(of: path)) }
    }
}
