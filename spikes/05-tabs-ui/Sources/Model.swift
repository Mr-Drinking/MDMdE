// 原型的数据与状态：假的工作区文件树和标签页模型。只为试主界面的交互，不读写真实文件。
// 设计见 docs/safari-tabs.md；这里的每条规则都对应那里的一句话。

import SwiftUI

/// 标签页里首页之下的一层。首页就是文件树（只有一页，文件夹就地展开），所以下面只有文稿。
enum Route: Hashable, Codable {
    case document(String)

    var path: String {
        switch self {
        case .document(let path): return path
        }
    }
}

/// 文稿页现在显示什么。
enum DocDisplay: String, Codable {
    case edit, preview, split
}

/// 设置里的「预览方式」。
enum PreviewMode: String, CaseIterable, Identifiable {
    case inPlace = "在当前标签页切换"
    case newTab = "在新标签页打开"
    case split = "并排（宽屏）"

    var id: Self { self }
}

enum QuickOpenMode {
    case files, text
}

enum SheetKind: String, Identifiable {
    /// iPhone 横屏时整页弹出的文件树，同 Safari 横屏时的书签按钮。
    case files, settings, outline
    var id: Self { self }
}

struct BrowserTab: Identifiable, Codable {
    var id = UUID()
    /// 空的是首页（文件树）；有一项就是打开的文稿。「<」回到首页并露出这篇文稿所在的位置。
    var stack: [Route] = []
    var display: DocDisplay = .edit
    /// 从哪个标签页里点链接打开的。关掉这个标签页时回到那里。
    var openerID: UUID?

    var location: Route? { stack.last }
}

/// 存下来的标签页，重开 App 时恢复。
private struct SavedTabs: Codable {
    let tabs: [BrowserTab]
    let selectedID: UUID?
}

struct Workspace: Identifiable {
    let name: String
    let kind: String
    var id: String { name }
}

/// 「<」长按列出的一级：文稿所在的各级文件夹，选了就回到文件树并露出它。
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

/// 路径的小工具。路径的第一段是工作区名。
enum Paths {
    static func name(of path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    static func parent(of path: String) -> String {
        path.split(separator: "/").dropLast().joined(separator: "/")
    }

    /// 相对工作区根目录的路径。地址栏显示的、「拷贝路径」拷的都是它。
    static func relative(_ path: String) -> String {
        path.split(separator: "/").dropFirst().joined(separator: "/")
    }

    /// 各级上层文件夹，从最近的一级排到工作区的根。
    static func ancestors(of path: String) -> [String] {
        var result: [String] = []
        var current = parent(of: path)
        while !current.isEmpty {
            result.append(current)
            current = parent(of: current)
        }
        return result
    }

    /// 把文稿里的相对链接解析成完整路径；跑出工作区就返回 nil。
    static func resolve(_ link: String, from documentPath: String) -> String? {
        let decoded = link.removingPercentEncoding ?? link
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
    // MARK: 文件树（假的）

    let workspaces: [Workspace]
    private(set) var folders: Set<String> = []
    private var childPaths: [String: [String]] = [:]
    var texts: [String: String] = [:]

    /// 文件树里展开了哪些文件夹，同「文件」App 的就地展开。要记住：下次打开 App 还是这样展开着。
    var expanded: Set<String> {
        didSet { UserDefaults.standard.set(Array(expanded), forKey: Self.expandedKey) }
    }

    /// 收起了整节的工作区。和文件夹的展开状态一样要记住。
    var collapsedWorkspaces: Set<String> {
        didSet { UserDefaults.standard.set(Array(collapsedWorkspaces), forKey: Self.collapsedKey) }
    }

    /// 回到文件树时要露出来的那一行：它的各级上层都展开，并滚到它。
    var revealTarget: String?

    // MARK: 标签页与界面状态

    /// 可以是空的：没有打开的文稿时只显示文件树（照备忘录），见 docs/safari-tabs.md。
    /// 重开 App 时照 Safari 恢复，所以标签页存在 App 自己的存储里（原型用 UserDefaults）。不用 SceneStorage：
    /// 用户在多任务里划掉 App 时，系统连场景的存储一起丢掉（SceneStorage 文档原话），Safari 划掉后标签页还在。
    var tabs: [BrowserTab] = [] {
        didSet {
            // 从只有文件树推进来的那个标签页回到了首页（或被关掉），就是普通的标签页了。
            if let id = notesRootTabID, tabs.first(where: { $0.id == id })?.stack.isEmpty ?? true {
                notesRootTabID = nil
            }
            saveTabs()
        }
    }
    var selectedID: UUID? {
        didSet { saveTabs() }
    }
    var recent: [String] = [] {
        didSet { UserDefaults.standard.set(recent, forKey: Self.recentKey) }
    }

    /// 标签页里导航栈的身份（`.id`）。切换标签页时换一个，整个导航栈直接换掉。
    /// 从只有文件树打开第一篇时不换：还是同一个导航栈，文稿推进来，系统配上推入的动画；关掉最后一个标签页时也不换，文稿退回去。
    private(set) var stackKey = UUID()

    /// 从只有文件树推进来的那个标签页。它的文稿还盖在首页上面时，底下的首页先保持备忘录的栏，
    /// 这样推入时栏从备忘录的样子过渡到 Safari 的样子，不会在推之前先跳一下。
    private var notesRootTabID: UUID?

    /// 首页用哪种栏：没有标签页时照备忘录，有了照 Safari。
    var homeChromeStyle: ChromeStyle {
        if tabs.isEmpty { return .notes }
        if let id = notesRootTabID, id == selectedID, !currentStack.isEmpty { return .notes }
        return .safari
    }
    var previewMode: PreviewMode = .inPlace
    var sheet: SheetKind?
    var showsOverview = false

    // MARK: 地址栏的编辑（照 Safari：轻点就地变成输入框，填好完整的相对路径）

    var addressEditing = false
    var addressText = ""
    /// 开始编辑时填进去的路径。文字没改过时，下面列模式和最近打开，不拿路径去搜。
    private(set) var addressOriginal = ""
    var quickOpenMode: QuickOpenMode = .files

    private static let expandedKey = "expandedFolders"
    private static let collapsedKey = "collapsedWorkspaces"
    private static let tabsKey = "openTabs"
    private static let recentKey = "recentDocuments"

    init() {
        let defaults = UserDefaults.standard
        // 测试用：启动参数 -spikeResetState 清掉记住的标签页、最近打开、展开与收起，回到第一次打开的样子。
        if ProcessInfo.processInfo.arguments.contains("-spikeResetState") {
            for key in [Self.expandedKey, Self.collapsedKey, Self.tabsKey, Self.recentKey] {
                defaults.removeObject(forKey: key)
            }
        }
        workspaces = SampleData.workspaces
        expanded = Set(defaults.stringArray(forKey: Self.expandedKey) ?? [])
        collapsedWorkspaces = Set(defaults.stringArray(forKey: Self.collapsedKey) ?? [])
        for workspace in workspaces { folders.insert(workspace.name) }
        for (path, text) in SampleData.files {
            insert(path, isFolder: false)
            texts[path] = text
        }
        // 原型里新建的文稿只在内存里，重开后就没了：最近打开和标签页里都去掉它们。
        recent = (defaults.stringArray(forKey: Self.recentKey) ?? SampleData.recent).filter { texts[$0] != nil }
        restoreTabs()
    }

    // MARK: 当前标签页

    var currentIndex: Int? { tabs.firstIndex { $0.id == selectedID } }
    var current: BrowserTab? { currentIndex.map { tabs[$0] } }

    /// 绑给标签页里 NavigationStack 的路径。
    var currentStack: [Route] {
        get { current?.stack ?? [] }
        set { if let index = currentIndex { tabs[index].stack = newValue } }
    }

    var currentDisplay: DocDisplay { current?.display ?? .edit }

    var currentDocument: String? { current?.location?.path }

    /// 新建文稿、文件夹时放在哪：当前文稿所在的文件夹，首页时放进第一个工作区。
    var currentFolder: String {
        currentDocument.map(Paths.parent) ?? workspaces[0].name
    }

    /// 当前文稿相对工作区根目录的路径；首页是空的。
    var currentRelativePath: String {
        currentDocument.map(Paths.relative) ?? ""
    }

    // MARK: 文件树

    func isFolder(_ path: String) -> Bool { folders.contains(path) }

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

    func setExpanded(_ folder: String, _ isExpanded: Bool) {
        if isExpanded { expanded.insert(folder) } else { expanded.remove(folder) }
    }

    func isWorkspaceExpanded(_ workspace: String) -> Bool {
        !collapsedWorkspaces.contains(workspace)
    }

    func setWorkspaceExpanded(_ workspace: String, _ isExpanded: Bool) {
        if isExpanded { collapsedWorkspaces.remove(workspace) } else { collapsedWorkspaces.insert(workspace) }
    }

    /// 回到文件树（当前标签页回首页），展开到这一行并滚过去。
    func reveal(_ path: String) {
        addressEditing = false
        if let workspace = path.split(separator: "/").first.map(String.init), !isWorkspaceExpanded(workspace) {
            setWorkspaceExpanded(workspace, true)
        }
        var opened = expanded
        for folder in Paths.ancestors(of: path) { opened.insert(folder) }
        if folders.contains(path) { opened.insert(path) }
        if opened != expanded { expanded = opened }
        if let index = currentIndex { tabs[index].stack = [] }
        if sheet == .files { sheet = nil }
        revealTarget = path
    }

    // MARK: 标签页的操作

    func select(_ id: UUID) {
        addressEditing = false
        guard id != selectedID else { return }
        notesRootTabID = nil
        stackKey = UUID()
        selectedID = id
    }

    /// 「+」：新开一个标签页，停在首页。
    func newTab() {
        insertTab(BrowserTab())
    }

    /// 关掉标签页。关的是从链接打开的标签页时，回到打开它的那个；关掉最后一个，回到只有文件树的样子。
    func close(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        addressEditing = false
        let closing = tabs.remove(at: index)
        if tabs.isEmpty {
            // 导航栈不换：上面的文稿退回首页，系统配上返回的动画，首页换回备忘录的栏。
            selectedID = nil
            return
        }
        guard closing.id == selectedID else { return }
        notesRootTabID = nil
        stackKey = UUID()
        if let opener = closing.openerID, tabs.contains(where: { $0.id == opener }) {
            selectedID = opener
        } else {
            selectedID = tabs[min(index, tabs.count - 1)].id
        }
    }

    func closeCurrent() {
        if let id = selectedID { close(id) }
    }

    func closeAll() {
        addressEditing = false
        tabs.removeAll()
        selectedID = nil
    }

    /// 在当前标签页里打开文稿；已经开在别的标签页里就切过去（一个文件一个 UIDocument）。
    /// 只有文件树时还没有标签页，就新开一个。
    func open(_ path: String) {
        if sheet == .files { sheet = nil }
        if let other = tab(showing: path), other.id != selectedID {
            select(other.id)
        } else if let index = currentIndex {
            tabs[index].stack = [.document(path)]
            tabs[index].display = .edit
        } else {
            insertTab(BrowserTab(stack: [.document(path)]))
        }
        noteRecent(path)
    }

    /// 文件长按菜单里的「在新标签页中打开」。
    func openInNewTab(_ path: String) {
        if sheet == .files { sheet = nil }
        if let other = tab(showing: path) {
            select(other.id)
            return
        }
        insertTab(BrowserTab(stack: [.document(path)]))
        noteRecent(path)
    }

    /// 文稿里的链接：在新标签页里打开，记下来源。
    func openLink(_ path: String) {
        guard texts[path] != nil else { return }
        if let other = tab(showing: path) {
            select(other.id)
            return
        }
        var tab = BrowserTab(stack: [.document(path)])
        tab.display = currentDisplay
        tab.openerID = selectedID
        insertTab(tab)
        noteRecent(path)
    }

    /// 「<」：上一级就是文件树，回去时露出这篇文稿。
    func up() {
        guard let document = currentDocument else { return }
        reveal(document)
    }

    /// 「<」的长按菜单：文稿所在的各级文件夹，从最近的一级排到工作区的根。
    var upLevels: [UpLevel] {
        guard let document = currentDocument else { return [] }
        return Paths.ancestors(of: document).map { UpLevel(title: Paths.name(of: $0), folder: $0) }
    }

    // MARK: 预览

    /// 「预览」按钮的轻点：正在预览就回到编辑，否则按设置里的方式打开预览。
    func tapPreview(regularWidth: Bool) {
        guard currentDocument != nil, let index = currentIndex else { return }
        if tabs[index].display != .edit {
            tabs[index].display = .edit
        } else {
            showPreview(previewMode, regularWidth: regularWidth)
        }
    }

    /// 长按菜单里临时选的方式也走这里。
    func showPreview(_ mode: PreviewMode, regularWidth: Bool) {
        guard currentDocument != nil, let index = currentIndex else { return }
        switch mode {
        case .inPlace:
            tabs[index].display = .preview
        case .split:
            // 窄屏没有并排，按「在当前标签页切换」处理。
            tabs[index].display = regularWidth ? .split : .preview
        case .newTab:
            // 同一篇文稿开第二个标签页的唯一例外：预览标签页与编辑标签页共用一个 UIDocument。
            var tab = BrowserTab(stack: tabs[index].stack)
            tab.display = .preview
            tab.openerID = selectedID
            insertTab(tab)
        }
    }

    // MARK: 新建

    func createDocument(in folder: String) {
        let path = uniquePath(in: folder, base: "未命名", suffix: ".md")
        insert(path, isFolder: false)
        texts[path] = "# 未命名\n\n"
        if isFolder(folder) { setExpanded(folder, true) }
        open(path)
    }

    func createFolder(in folder: String) {
        let path = uniquePath(in: folder, base: "新建文件夹", suffix: "")
        insert(path, isFolder: true)
        reveal(path)
    }

    // MARK: 地址栏

    func beginAddressEditing() {
        addressOriginal = currentRelativePath
        addressText = addressOriginal
        quickOpenMode = .files
        addressEditing = true
    }

    func endAddressEditing() {
        addressEditing = false
    }

    /// 拿去搜的文字：路径没改过就是空的。
    var addressQuery: String { addressText == addressOriginal ? "" : addressText }

    /// 回车：先当成路径找（相对当前工作区，或带工作区名的完整路径），是文稿就打开，是文件夹就在文件树里露出它；
    /// 都不是就打开搜索结果的第一项。
    func submitAddress() {
        let typed = addressText.trimmingCharacters(in: .whitespaces)
        let path = typed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let workspace = currentDocument.map { String($0.split(separator: "/")[0]) } ?? workspaces[0].name
        defer { endAddressEditing() }
        if !path.isEmpty {
            for candidate in [workspace + "/" + path, path] {
                if texts[candidate] != nil { open(candidate); return }
                if folders.contains(candidate) { reveal(candidate); return }
            }
        }
        if typed.hasPrefix("%") || quickOpenMode == .text {
            let needle = typed.hasPrefix("%") ? String(typed.dropFirst()) : typed
            if let hit = searchText(needle).first { open(hit.path) }
        } else if let first = searchFiles(typed).first {
            open(first)
        }
    }

    // MARK: 快速打开

    /// 转到文件：文件名上的子序列模糊匹配，文件名不中再试整条路径。
    func searchFiles(_ query: String) -> [String] {
        let needle = query.lowercased().filter { !$0.isWhitespace }
        guard !needle.isEmpty else { return [] }
        let scored: [(String, Int)] = allDocuments.compactMap { path in
            if let score = Self.fuzzyScore(needle, in: Paths.name(of: path).lowercased()) { return (path, score) }
            if let score = Self.fuzzyScore(needle, in: path.lowercased()) { return (path, score + 1000) }
            return nil
        }
        return scored.sorted { $0.1 < $1.1 }.map(\.0)
    }

    /// 全局搜索：逐行找正文。
    func searchText(_ query: String) -> [TextHit] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return [] }
        var hits: [TextHit] = []
        for path in allDocuments {
            let lines = (texts[path] ?? "").split(separator: "\n", omittingEmptySubsequences: false)
            for (number, line) in lines.enumerated() where line.localizedCaseInsensitiveContains(needle) {
                hits.append(TextHit(path: path, lineNumber: number + 1, line: String(line)))
            }
        }
        return hits
    }

    // MARK: 标签页的显示

    func title(of tab: BrowserTab) -> String {
        tab.location.map { Paths.name(of: $0.path) } ?? "首页"
    }

    /// 总览卡片上的路径：所在文件夹，含工作区名。
    func folderPath(of tab: BrowserTab) -> String? {
        guard let location = tab.location else { return nil }
        let parent = Paths.parent(of: location.path)
        return parent.isEmpty ? nil : parent
    }

    func kind(of tab: BrowserTab) -> TabKind {
        guard tab.location != nil else { return TabKind(label: "首页", symbol: "house") }
        switch tab.display {
        case .edit: return TabKind(label: "编辑", symbol: "doc.text")
        case .preview: return TabKind(label: "预览", symbol: "book")
        case .split: return TabKind(label: "并排", symbol: "rectangle.split.2x1")
        }
    }

    // MARK: 内部

    /// 新标签页插在当前标签页后面，并切过去。
    private func insertTab(_ tab: BrowserTab) {
        addressEditing = false
        let fromFileTreeOnly = tabs.isEmpty
        tabs.insert(tab, at: currentIndex.map { $0 + 1 } ?? tabs.count)
        if fromFileTreeOnly && !tab.stack.isEmpty {
            // 从只有文件树打开第一篇：导航栈不换，文稿推进来（备忘录点开笔记那样）。
            notesRootTabID = tab.id
        } else {
            notesRootTabID = nil
            stackKey = UUID()
        }
        selectedID = tab.id
    }

    /// 重开 App：恢复上次的标签页和当前是哪一个。文稿已经不在的标签页回到首页。
    private func restoreTabs() {
        guard let data = UserDefaults.standard.data(forKey: Self.tabsKey),
              let saved = try? JSONDecoder().decode(SavedTabs.self, from: data) else { return }
        tabs = saved.tabs.map { tab in
            var tab = tab
            if let path = tab.location?.path, texts[path] == nil { tab.stack = [] }
            return tab
        }
        selectedID = tabs.contains { $0.id == saved.selectedID } ? saved.selectedID : tabs.first?.id
    }

    private func saveTabs() {
        guard let data = try? JSONEncoder().encode(SavedTabs(tabs: tabs, selectedID: selectedID)) else { return }
        UserDefaults.standard.set(data, forKey: Self.tabsKey)
    }

    private func tab(showing path: String) -> BrowserTab? {
        tabs.first { $0.location == .document(path) }
    }

    private func noteRecent(_ path: String) {
        recent.removeAll { $0 == path }
        recent.insert(path, at: 0)
        if recent.count > 8 { recent.removeLast() }
    }

    private func insert(_ path: String, isFolder: Bool) {
        let parts = path.split(separator: "/").map(String.init)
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

    private func uniquePath(in folder: String, base: String, suffix: String) -> String {
        var number = 1
        var path = "\(folder)/\(base)\(suffix)"
        while texts[path] != nil || folders.contains(path) {
            number += 1
            path = "\(folder)/\(base) \(number)\(suffix)"
        }
        return path
    }

    /// 子序列匹配的分数：跳过的字符越少越靠前。不匹配返回 nil。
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
