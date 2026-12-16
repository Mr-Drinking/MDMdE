// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 状态模型用到的值类型：存进偏好里的枚举、标签页和它的前进后退记录、各种等用户回答的请求。
// `SharedAppStore`、`WindowModel` 和界面共用。

import Foundation
import MarkdownCore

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
