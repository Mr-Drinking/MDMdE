// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 一个标签页：前进后退记录（每一条是停在哪种页上、哪一篇文稿）、路径「前进」栈、来源标签页。
// 存进偏好的就是这几个类型，改字段、改名字之前先看两处 `init(from:)` 兼容的旧格式（App 侧有用例钉着这个格式）。
// 文稿、文件夹被改名、移走、删掉以后，标签页里记的路径怎么跟着变，也在这里（修复重构计划 3C）。
// 关掉的标签页怎么记也在这里。同一篇开着几个标签页时去哪一个，在 DocumentTabRules.swift。

import Foundation

/// 一篇文稿在页面上怎么摆：只有编辑区，只有预览，左右并排。
public enum DocDisplay: String, Codable, Hashable, Sendable {
    case edit, preview, split

    /// 这篇文稿能不能预览：只有 Markdown 和 TextBundle 能（作者定）。别的纯文本照 Markdown 排，
    /// `#` 开头的注释会变成标题，换行也没了。
    public static func canPreview(_ path: String) -> Bool {
        WorkspacePath.isMarkdownFile(path) || (path as NSString).pathExtension.lowercased() == "textbundle"
    }

    /// 只显示预览：选了预览，或选了并排但放不下。
    public func showsPreviewOnly(allowsSplit: Bool) -> Bool {
        self == .preview || (self == .split && !allowsSplit)
    }
}

/// 标签页停在哪种页上。文稿页和并排预览是同一个标签页的两种样子，在原位互相换；预览标签页是另开出来的，关掉预览就回文稿页。
public enum TabPage: Hashable, Codable, Sendable {
    case startPage
    /// 设置，停在哪一级。能开几个标签页，也能和文稿记在同一个标签页里。0.5.4和更早的版本认不得它，读到了会把那个标签页的记录整条丢掉。
    case settings(SettingsPlace)
    /// 文稿页。编辑和预览在这一页里来回切（`TabHistoryEntry.display`）。
    case document(String)
    /// 另开的预览标签页。
    case preview(String)
    /// 并排预览：左边编辑区，右边预览。放不下时只有预览。
    case splitPreview(String)

    public var documentPath: String? {
        switch self {
        case .startPage, .settings: nil
        case .document(let path), .preview(let path), .splitPreview(let path): path
        }
    }

    public var isDocumentPage: Bool {
        if case .document = self { true } else { false }
    }

    /// 设置，不管停在哪一级。
    public var isSettings: Bool { settingsPlace != nil }

    public var settingsPlace: SettingsPlace? {
        if case .settings(let place) = self { place } else { nil }
    }

    /// 看着预览的那两种，和文稿页同名，列出来时要写明是哪一种。
    public var isPreviewTab: Bool { documentPath != nil && !isDocumentPage }

    /// 同一种页，换成另一篇文稿。起始页、设置不变。
    public func showing(_ path: String) -> TabPage {
        switch self {
        case .startPage, .settings: self
        case .document: .document(path)
        case .preview: .preview(path)
        case .splitPreview: .splitPreview(path)
        }
    }
}

public struct TabHistoryEntry: Hashable, Sendable {
    public private(set) var page: TabPage
    /// 文稿页在原位切到了预览。别的页一直为假。
    private var isPreviewing = false

    /// `display` 不给就照这种页自己的样子。
    public init(page: TabPage, display: DocDisplay? = nil) {
        self.page = page
        self.display = display ?? self.display
    }

    /// 此刻怎么摆。改它是在原位换：编辑、预览是文稿页，并排是并排预览；另开的预览标签页换成预览时不变。起始页、设置没有可换的。
    /// 不能预览的文稿（`DocDisplay.canPreview`）怎么换都是编辑着的文稿页，读进旧版本存下的、改名换了扩展名的也一样。
    public var display: DocDisplay {
        get {
            switch page {
            case .startPage, .settings: .edit
            case .document: isPreviewing ? .preview : .edit
            case .preview: .preview
            case .splitPreview: .split
            }
        }
        set {
            guard let path = page.documentPath else { return }
            let display = DocDisplay.canPreview(path) ? newValue : .edit
            switch display {
            case .edit: page = .document(path)
            case .preview: if page == .splitPreview(path) { page = .document(path) }
            case .split: page = .splitPreview(path)
            }
            isPreviewing = display == .preview && page.isDocumentPage
        }
    }

    fileprivate mutating func moveDocument(to path: String) { self = TabHistoryEntry(page: page.showing(path), display: display) }

    /// 文稿不在了的时候拿它顶替。
    public static let startPage = TabHistoryEntry(page: .startPage)
}

extension TabHistoryEntry: Codable {
    private enum CodingKeys: String, CodingKey { case page, display }

    /// 0.3.10 以前没有 `splitPreview`，并排存成 `document` 配 `split`，读进来换成 `splitPreview`。
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(page: try c.decode(TabPage.self, forKey: .page), display: try c.decode(DocDisplay.self, forKey: .display))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(page, forKey: .page)
        try c.encode(display, forKey: .display)
    }
}

public struct BrowserTab: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID()
    /// 前进后退记录，至少有一页；`historyIndex` 总在范围里。只能经初始化器和下面的方法改。
    public private(set) var historyEntries: [TabHistoryEntry]
    public private(set) var historyIndex: Int
    public var openerID: UUID?
    /// 导航按钮设成「返回路径上一级」时，退出来的那几级，给「前进」用。里面是文稿或文件夹的路径。
    public var pathForwardStack: [String]

    public init(
        id: UUID = UUID(),
        historyEntries: [TabHistoryEntry] = [.startPage],
        historyIndex: Int = 0,
        openerID: UUID? = nil,
        pathForwardStack: [String] = []
    ) {
        self.id = id
        self.historyEntries = historyEntries.isEmpty ? [.startPage] : historyEntries
        self.historyIndex = min(max(0, historyIndex), self.historyEntries.count - 1)
        self.openerID = openerID
        self.pathForwardStack = pathForwardStack
    }

    public init(page: TabPage, display: DocDisplay? = nil, openerID: UUID? = nil) {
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

    public init(from decoder: any Decoder) throws {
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

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        // 设置只存第一级（`SettingsPlace`），挨着的几级并成一条，不然读回来是几个一样的
        let stored = replacingSettings { _ in .main }
        try c.encode(stored.entries, forKey: .historyEntries)
        try c.encode(stored.index, forKey: .historyIndex)
        try c.encodeIfPresent(openerID, forKey: .openerID)
        try c.encode(pathForwardStack, forKey: .pathForwardStack)
    }

    public var history: TabHistory<TabHistoryEntry> {
        get { TabHistory(entries: historyEntries, currentIndex: historyIndex, fallback: .startPage) }
        set {
            historyEntries = newValue.entries
            historyIndex = newValue.currentIndex
        }
    }

    public var currentEntry: TabHistoryEntry { history.current }
    public var currentPage: TabPage { currentEntry.page }
    /// 当前这一页此刻怎么摆。改它是在原位换（`TabHistoryEntry.display`），前进后退记录的位置不动。
    public var display: DocDisplay {
        get { currentEntry.display }
        set { historyEntries[historyIndex].display = newValue }
    }
    public var documentPath: String? { currentPage.documentPath }
    public var canGoBackInHistory: Bool { history.canGoBack }
    public var canGoForwardInHistory: Bool { history.canGoForward }

    /// 一张空的起始页：停在起始页，没有可以后退的记录（前进的记录不算）。从文件列表打开文稿（设成「新建标签页」时）、
    /// 文件操作被挡下以后的「打开文稿」都用掉它，就在这一页打开，不另开新标签页（修复重构计划 3E-6 补）。
    public var isEmptyStartPage: Bool { currentPage == .startPage && !canGoBackInHistory }

    public mutating func navigate(to page: TabPage, display: DocDisplay? = nil) {
        var h = history
        h.navigate(to: TabHistoryEntry(page: page, display: display))
        history = h
    }

    // MARK: 跟着路径变

    /// 按 `transform` 改这个标签页里记的路径：前进后退记录里的文稿和路径「前进」栈都改，停在哪种页上、当前位置不动。
    /// `transform` 返回 nil 表示这个路径不用改。文稿、文件夹改名或移走以后用，把旧版本存下的路径换成现在的写法也用它。
    /// 当前页已绑定会话时，调用方可直接指定它随会话去往的路径，历史中同名条目仍按路径处理。
    public mutating func rewriteDocumentPaths(currentDocument: String? = nil, _ transform: (String) -> String?) {
        for index in historyEntries.indices {
            guard let path = historyEntries[index].page.documentPath else { continue }
            let next = index == historyIndex ? currentDocument ?? transform(path) : transform(path)
            if let next { historyEntries[index].moveDocument(to: next) }
        }
        pathForwardStack = pathForwardStack.map { transform($0) ?? $0 }
    }

    /// 把前进后退记录里符合条件的文稿换成起始页，当前位置不动。
    /// 路径「前进」栈不动。
    public mutating func replaceDocumentsWithStartPage(
        preservingCurrentPage: Bool = false, where isGone: (String) -> Bool
    ) {
        for index in historyEntries.indices where !preservingCurrentPage || index != historyIndex {
            if let path = historyEntries[index].page.documentPath, isGone(path) {
                historyEntries[index] = .startPage
            }
        }
    }

    /// 这些文稿、文件夹不在了（被删，或者所在的位置用不了了）：前进后退记录里的换成起始页，路径「前进」栈里的去掉。
    public mutating func removeDocuments(preservingCurrentPage: Bool = false, where isGone: (String) -> Bool) {
        pathForwardStack.removeAll(where: isGone)
        replaceDocumentsWithStartPage(preservingCurrentPage: preservingCurrentPage, where: isGone)
    }

    /// 设置里往上走到 `place`，要是当前这一级的上级。隔着几级的一级一级走，往前也一级一级回到刚退出来的。
    public mutating func goUpInSettings(to place: SettingsPlace) {
        guard let levels = currentPage.settingsPlace?.trail.dropLast(), let target = levels.firstIndex(of: place) else { return }
        for level in levels[target...].reversed() { history.goUp(to: TabHistoryEntry(page: .settings(level))) }
    }

    /// 设置里的这一级没有了：记录里都换成它的上一级，挨着的并成一条。
    public mutating func removeSettings(_ place: SettingsPlace) {
        guard let parent = place.parent, historyEntries.contains(where: { $0.page == .settings(place) }) else { return }
        let kept = replacingSettings { $0 == place ? parent : $0 }
        history = TabHistory(entries: kept.entries, currentIndex: kept.index, fallback: .startPage)
    }

    /// 记录里的设置各换成哪一级。换完挨着的一样了就并成一条，停在的还是那一条。文稿不动。
    private func replacingSettings(_ replacement: (SettingsPlace) -> SettingsPlace) -> (entries: [TabHistoryEntry], index: Int) {
        var kept: [TabHistoryEntry] = [], index = 0
        for (offset, entry) in historyEntries.enumerated() {
            let entry = entry.page.settingsPlace.map { TabHistoryEntry(page: .settings(replacement($0))) } ?? entry
            if !entry.page.isSettings || kept.last != entry { kept.append(entry) }
            if offset == historyIndex { index = kept.count - 1 }
        }
        return (kept, index)
    }
}

extension [BrowserTab] {
    /// 记进「最近关闭的标签页」：关的时候停在哪一页就记哪一页，设置也算；被替换掉的不算，只跟着这个标签页的前进后退走（作者定）。
    /// 起始页不记，随时能再开。新的在前，同一页只留最近一次，最多 12 个。
    public mutating func recordClosed(_ tab: BrowserTab) {
        guard tab.currentPage != .startPage else { return }
        self = Array(([tab] + filter { $0.currentPage != tab.currentPage }).prefix(12))
    }

    /// 来源标签页换了标识（关掉又重新打开），或者由另一个顶替（收起预览标签页）：从它里面新开的跟着改认，「<」还回得去。
    public mutating func replaceOpener(_ old: UUID, with new: UUID) {
        for index in indices where self[index].openerID == old { self[index].openerID = self[index].id == new ? nil : new }
    }
}
