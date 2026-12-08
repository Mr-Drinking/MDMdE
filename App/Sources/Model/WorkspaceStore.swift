// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 真实文件夹工作区存储（ADR-007）：
//   · 默认工作区放在 App 自己的文稿目录（Documents/斟酌笔记），在系统「文件」App 可直接看到；
//   · 外部文件夹通过系统选择器挂载并保存安全书签；
//   · 处理 iOS「我的 iPad / iPhone」上书签偶发失效的问题，标记需重新授权状态供界面引导；
//   · 回到前台时重新扫描目录并比对文件修改时间，配合 UIDocument 检测外部修改。

import Foundation
import MarkdownCore
import Observation

enum WorkspaceKind: String, CaseIterable, Identifiable, Codable, Hashable {
    case local = "本机"
    case git = "Git仓库"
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

enum WorkspaceOrigin: Equatable, Hashable, Sendable {
    /// 内置默认工作区（`Documents/斟酌笔记`）。
    case builtIn
    /// 用户直接拖进系统「文件」App「斟酌」根目录（`Documents/`）的文件夹。
    case appDocumentsFolder
    /// 用户直接放在「斟酌」根目录（`Documents/`）下的散落顶层文件（仅存在散落文件时显示）。
    case appDocumentsLooseFiles
    /// 通过系统文件夹选择器挂载的外部工作区（通过安全书签持久化）。
    case externalBookmark
}

struct WorkspaceRecord: Identifiable, Equatable, Hashable {
    let id: UUID
    var name: String
    var kind: WorkspaceKind
    var rootURL: URL?
    let origin: WorkspaceOrigin
    /// 外部书签失效时为 true，文件树会显示「重新授权文件夹」引导。
    var bookmarkNeedsReauth: Bool

    var isBuiltIn: Bool { origin == .builtIn }
    var isExternalBookmark: Bool { origin == .externalBookmark }
    var isAppDocumentsFolder: Bool { origin == .appDocumentsFolder }
}

private struct SavedBookmark: Codable {
    let id: UUID
    var displayName: String
    var bookmarkData: Data
}

@Observable
final class WorkspaceStore {
    private(set) var workspaces: [WorkspaceRecord] = []
    private(set) var folders: Set<String> = []
    private(set) var files: Set<String> = []
    private(set) var childPaths: [String: [String]] = [:]
    private(set) var urlByLogicalPath: [String: URL] = [:]
    private(set) var modificationDates: [String: Date] = [:]

    /// 正在保持安全作用域访问权限的外部工作区根目录，退出或移除工作区时配对释放。
    @ObservationIgnored private var scopedURLs: [UUID: URL] = [:]
    /// 已解析成功的外部工作区原始记录，供本地 Documents 目录热刷新时复用而不反复开关安全作用域。
    @ObservationIgnored private var externalWorkspaces: [WorkspaceRecord] = []
    @ObservationIgnored private var savedBookmarks: [SavedBookmark] = []
    /// 为「斟酌」根目录中自动发现的文件夹维持稳定的 UUID，避免重扫时折叠树状态抖动。
    @ObservationIgnored private var appDocumentsIDByName: [String: UUID] = [:]

    private static let bookmarksKey = "mdmde_mountedFolderBookmarks_v1"
    private static let seededKey = "mdmde_didSeedDefaultWorkspace_v1"
    private static let builtInWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    private static let looseFilesWorkspaceID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    static let defaultWorkspaceName = "斟酌笔记"
    static let looseFilesWorkspaceName = "斟酌（根目录）"

    /// 已知可直接当文本编辑的扩展名（其余文件仍显示在树里，可用快速查看或按纯文本打开）。
    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn"]
    static let plainTextExtensions: Set<String> = [
        "txt", "text", "json", "yaml", "yml", "toml", "xml", "html", "htm", "css", "js", "ts", "swift", "py", "sh", "csv",
    ]

    init() {
        loadSavedBookmarks()
        ensureDefaultWorkspaceSeeded()
        reloadWorkspaceList()
        rescanAllWorkspaces()
    }

    deinit {
        for url in scopedURLs.values {
            url.stopAccessingSecurityScopedResource()
        }
    }

    // MARK: - 默认工作区与首次样例初始化

    var documentsDirectoryURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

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
        let didSeedBefore = UserDefaults.standard.bool(forKey: Self.seededKey)
        if fm.fileExists(atPath: root.path) || (didSeedBefore && !existingTopLevel.isEmpty) {
            UserDefaults.standard.set(true, forKey: Self.seededKey)
            return
        }

        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            UserDefaults.standard.set(true, forKey: Self.seededKey)
            // 写入一份中文欢迎文稿，方便打开即测试各项编辑与预览能力
            let welcome = """
            # 欢迎使用斟酌（MDMdE）

            这是保存在本机真实文件夹（`斟酌笔记`）里的第一篇Markdown文稿，由`UIDocument`自动保存，并在系统“文件”App中可见。

            ## 你可以立刻在真机上试这几件事

            1. **编辑与格式栏**：选中“重点”并包含引号，点击键盘上方玻璃格式条的加粗按钮，它会自动改插 <strong>“重点”</strong>；选中普通词语则会插入 **粗体**，再次点击即可取消。
            2. **中文不做斜体**：看看这一句里的 *中文强调* 与 *English emphasis* ——汉字保持直立，西文正常变斜。
            3. **链接菜单与提示**：点按或长按 [全特性样例](全特性样例.md) 不会误跳，方便直接修改；点开编辑菜单最前面就是“打开链接”。外部链接如 [GitHub](https://github.com) 在跳转前会弹出确认提示。
            4. **代码与圆角底色**：行内代码如 `TextKit 2` 与下面的代码块与正文同字号、同固定行高，增删围栏不会跳动。
            5. **标签页保活与截图**：打开多篇文稿来回切换标签页，光标位置、滚动位置和撤销记录都会保留，总览中展示实时页面截图。
            6. **挂载真实文件夹**：回到起始页点“打开文件夹”，或在文件树底部点“新建”菜单，即可直接打开“文件”App里的任意真实目录。

            > [!TIP]
            > 点底栏的 👁 可以切换真实GFM预览（含LaTeX公式、Mermaid图表与双向滚动同步）；长按 👁 可临时切换预览方式。

            ```swift
            // 试试在上面敲出或删掉围栏符号，或者输入列表回车续行
            let editor = "TextKit 2 + 旁路段落结构索引"
            ```

            - [x] 手写GFM行内扫描器（已与markdown-it对照测试）
            - [x] 旁路段落结构索引与模块化架构
            - [ ] 在真机上验收输入法、手势与视觉手感
            """
            try TextNormalizer.encode(welcome).write(to: root.appending(path: "欢迎使用斟酌.md"))

            // 复制随包自带的 samples/ 样例，方便直接真机实测全特性、CJK 强调与 10 万字长文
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
            // 忽略首次初始化偶发失败，工作区仍可后续新建文件
        }
    }

    // MARK: - 安全书签加载与挂载外部文件夹

    private func loadSavedBookmarks() {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarksKey),
              let decoded = try? JSONDecoder().decode([SavedBookmark].self, from: data)
        else { return }
        savedBookmarks = decoded
    }

    private func persistBookmarks() {
        if let data = try? JSONEncoder().encode(savedBookmarks) {
            UserDefaults.standard.set(data, forKey: Self.bookmarksKey)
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
                let kind = readable ? classifyWorkspaceKind(at: url) : .local
                resolvedExternal.append(WorkspaceRecord(
                    id: item.id,
                    name: item.displayName,
                    kind: kind,
                    rootURL: readable ? url : nil,
                    origin: .externalBookmark,
                    bookmarkNeedsReauth: !readable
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
        // iOS 安全作用域文件夹优先使用完整书签（options: []）保留文件提供器元数据，失败再退回最小书签
        do {
            return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
    }

    /// 扫描 App 自身 `Documents/`（「文件」App 里的「斟酌」根目录），自动识别所有拖入的文件夹与散落顶层文件，
    /// 再与外部安全书签工作区合并去重。不会中断外部工作区正在持有的安全作用域访问权限。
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
        var knownURLs: Set<URL> = []

        // 1. 内置默认工作区「斟酌笔记」（若存在）优先排在最前面
        if fm.fileExists(atPath: builtInRootURL.path) {
            let stdBuiltIn = canonicalURL(builtInRootURL)
            list.append(WorkspaceRecord(
                id: Self.builtInWorkspaceID,
                name: Self.defaultWorkspaceName,
                kind: classifyWorkspaceKind(at: builtInRootURL),
                rootURL: builtInRootURL,
                origin: .builtIn,
                bookmarkNeedsReauth: false
            ))
            usedNames.insert(Self.defaultWorkspaceName)
            knownURLs.insert(stdBuiltIn)
        }

        // 2. 自动发现用户直接拖到「斟酌」根目录（Documents/）中的其他文件夹
        var extraDirs: [URL] = []
        var hasLooseFiles = false
        for item in topLevelItems {
            let name = item.lastPathComponent
            if name.hasPrefix(".") { continue }
            let values = try? item.resourceValues(forKeys: Set(keys))
            let isDir = (values?.isDirectory == true) && (values?.isPackage != true)
            if isDir {
                if canonicalURL(item) == canonicalURL(builtInRootURL) { continue }
                // 跳过系统「拷贝到斟酌」产生的空 Inbox 目录；若有文件则照常显示
                if name == "Inbox" {
                    let inboxCount = (try? fm.contentsOfDirectory(atPath: item.path).count) ?? 0
                    if inboxCount == 0 { continue }
                }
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
            list.append(WorkspaceRecord(
                id: stableID,
                name: uniqueName,
                kind: classifyWorkspaceKind(at: dirURL),
                rootURL: dirURL,
                origin: .appDocumentsFolder,
                bookmarkNeedsReauth: false
            ))
            knownURLs.insert(canonicalURL(dirURL))
        }

        // 3. 若用户直接把单文件放进了「斟酌」根目录，单独提供一个轻量根目录入口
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

        // 4. 追加外部安全书签工作区（自动过滤已作为 Documents/ 文件夹发现的重复项）
        for ext in externalWorkspaces {
            if let std = ext.rootURL.map(canonicalURL), knownURLs.contains(std) {
                continue
            }
            var copy = ext
            copy.name = makeUniqueWorkspaceName(ext.name, existing: &usedNames)
            list.append(copy)
            if let std = copy.rootURL.map(canonicalURL) {
                knownURLs.insert(std)
            }
        }

        workspaces = list
    }

    private func makeUniqueWorkspaceName(_ preferred: String, existing: inout Set<String>) -> String {
        let base = preferred.isEmpty ? "外部文件夹" : preferred
        if !existing.contains(base) {
            existing.insert(base)
            return base
        }
        var n = 2
        while existing.contains("\(base) \(n)") { n += 1 }
        let candidate = "\(base) \(n)"
        existing.insert(candidate)
        return candidate
    }

    private func classifyWorkspaceKind(at url: URL) -> WorkspaceKind {
        let fm = FileManager.default
        let gitMarker = url.appending(path: ".git")
        if fm.fileExists(atPath: gitMarker.path) {
            return .git
        }
        if fm.isUbiquitousItem(at: url) || url.path.contains("Mobile Documents") {
            return .iCloud
        }
        return .local
    }

    /// 挂载从系统文件夹选择器选中的外部目录（或刷新已失效的同名书签）。
    @discardableResult
    func mountExternalFolder(url: URL, replacingWorkspaceID: UUID? = nil) throws -> WorkspaceRecord {
        let accessed = url.startAccessingSecurityScopedResource()
        var transferredScopeToStore = false
        defer {
            if accessed && !transferredScopeToStore {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let canonical = canonicalURL(url)
        let docsCanonical = canonicalURL(documentsDirectoryURL)

        // 如果选中的就是「斟酌」根目录或根目录下的直接子文件夹，无需建冗余书签，直接刷新发现即可
        if canonical == docsCanonical {
            syncAppDocumentsAndCombineWorkspaces()
            rescanAllWorkspaces()
            if let first = workspaces.first { return first }
        }
        if canonical.path.hasPrefix(docsCanonical.path + "/") {
            let relative = String(canonical.path.dropFirst(docsCanonical.path.count + 1))
            if !relative.contains("/") {
                syncAppDocumentsAndCombineWorkspaces()
                rescanAllWorkspaces()
                if let matched = workspaces.first(where: { $0.rootURL.map(canonicalURL) == canonical }) {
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
            } else if let existing = externalWorkspaces.first(where: { $0.rootURL.map(canonicalURL) == canonical }),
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

            // 兜底：部分文件提供器刚创建书签立刻解析可能暂返不可读，若本次选择器传入的 URL 本身有效，本会话先沿用它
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
                externalWorkspaces[extIdx].kind = classifyWorkspaceKind(at: url)
                externalWorkspaces[extIdx].bookmarkNeedsReauth = false
                syncAppDocumentsAndCombineWorkspaces()
            }
        } else {
            // 少数第三方文件提供器不支持生成持久化书签但允许当前会话直接读写：直接挂入本会话而非报错丢弃
            guard isDirectoryReadable(at: url, hasSecurityScope: accessed) else {
                throw CocoaError(.fileReadNoPermission)
            }
            if let existingIdx = externalWorkspaces.firstIndex(where: { $0.rootURL.map(canonicalURL) == canonical }) {
                targetID = externalWorkspaces[existingIdx].id
                externalWorkspaces[existingIdx].name = displayName
                externalWorkspaces[existingIdx].rootURL = url
                externalWorkspaces[existingIdx].kind = classifyWorkspaceKind(at: url)
                externalWorkspaces[existingIdx].bookmarkNeedsReauth = false
            } else {
                targetID = replacingWorkspaceID ?? UUID()
                externalWorkspaces.removeAll { $0.id == targetID }
                externalWorkspaces.append(WorkspaceRecord(
                    id: targetID,
                    name: displayName,
                    kind: classifyWorkspaceKind(at: url),
                    rootURL: url,
                    origin: .externalBookmark,
                    bookmarkNeedsReauth: false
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

        rescanAllWorkspaces()

        if let record = workspaces.first(where: { $0.id == targetID })
            ?? workspaces.first(where: { $0.rootURL.map(canonicalURL) == canonical })
        {
            return record
        }
        return workspaces.last!
    }

    /// 移除已挂载的外部工作区（只解除挂载，绝不删用户外部磁盘里的原始文件夹）。
    func unmountExternalWorkspace(named name: String) -> Bool {
        guard let ws = workspaces.first(where: { $0.name == name && $0.isExternalBookmark }) else { return false }
        if let url = scopedURLs.removeValue(forKey: ws.id) {
            url.stopAccessingSecurityScopedResource()
        }
        savedBookmarks.removeAll { $0.id == ws.id }
        persistBookmarks()
        reloadWorkspaceList()
        rescanAllWorkspaces()
        return true
    }

    /// 删除用户放到「斟酌」根目录（`Documents/`）下的文件夹（会从磁盘删除，需界面二次确认后调用）。
    func deleteAppDocumentsWorkspace(named name: String) throws -> Bool {
        guard let ws = workspaces.first(where: { $0.name == name && $0.isAppDocumentsFolder }),
              let rootURL = ws.rootURL
        else { return false }
        try FileManager.default.removeItem(at: rootURL)
        appDocumentsIDByName.removeValue(forKey: rootURL.lastPathComponent)
        rescanAllWorkspaces()
        return true
    }

    // MARK: - 扫描目录树与修改时间比对（ADR-007）

    /// 重新扫描所有真实工作区（同步发现「斟酌」根目录的新增文件夹），返回相比上次扫描修改时间有变动的逻辑路径集合。
    @discardableResult
    func rescanAllWorkspaces() -> Set<String> {
        syncAppDocumentsAndCombineWorkspaces()

        let previousDates = modificationDates
        var newFolders: Set<String> = []
        var newFiles: Set<String> = []
        var newChildren: [String: [String]] = [:]
        var newURLs: [String: URL] = [:]
        var newDates: [String: Date] = [:]

        for ws in workspaces {
            newFolders.insert(ws.name)
            guard let rootURL = ws.rootURL, !ws.bookmarkNeedsReauth else { continue }
            newURLs[ws.name] = rootURL
            scanDirectory(
                at: rootURL,
                logicalFolder: ws.name,
                includeSubdirectories: ws.origin != .appDocumentsLooseFiles,
                folders: &newFolders,
                files: &newFiles,
                children: &newChildren,
                urls: &newURLs,
                dates: &newDates
            )
        }

        folders = newFolders
        files = newFiles
        childPaths = newChildren
        urlByLogicalPath = newURLs
        modificationDates = newDates

        var modifiedPaths: Set<String> = []
        for (path, newDate) in newDates {
            if let oldDate = previousDates[path], abs(newDate.timeIntervalSince(oldDate)) > 0.001 {
                modifiedPaths.insert(path)
            }
        }
        return modifiedPaths
    }

    private func scanDirectory(
        at url: URL,
        logicalFolder: String,
        includeSubdirectories: Bool = true,
        folders: inout Set<String>,
        files: inout Set<String>,
        children: inout [String: [String]],
        urls: inout [String: URL],
        dates: inout [String: Date]
    ) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isHiddenKey, .contentModificationDateKey, .isPackageKey]
        var contents = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )
        if contents == nil {
            // iCloud 云盘与第三方文件提供器在未本地枚举前可能需经 NSFileCoordinator 触发物化
            var coordError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { coordinated in
                contents = try? fm.contentsOfDirectory(
                    at: coordinated,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles]
                )
            }
        }
        guard let contents else { return }

        var directChildren: [String] = []
        for item in contents {
            let name = item.lastPathComponent
            if name.hasPrefix(".") { continue }
            let values = try? item.resourceValues(forKeys: Set(keys))
            let isDir = (values?.isDirectory == true) && (values?.isPackage != true)
            if isDir && !includeSubdirectories { continue }
            let logicalPath = "\(logicalFolder)/\(name)"
            directChildren.append(logicalPath)
            urls[logicalPath] = item

            if isDir {
                folders.insert(logicalPath)
                scanDirectory(
                    at: item,
                    logicalFolder: logicalPath,
                    includeSubdirectories: true,
                    folders: &folders,
                    files: &files,
                    children: &children,
                    urls: &urls,
                    dates: &dates
                )
            } else {
                files.insert(logicalPath)
                if let mdate = values?.contentModificationDate {
                    dates[logicalPath] = mdate
                }
            }
        }
        children[logicalFolder] = directChildren
    }

    // MARK: - 查询辅助

    func url(for logicalPath: String) -> URL? {
        urlByLogicalPath[logicalPath]
    }

    func workspace(named name: String) -> WorkspaceRecord? {
        workspaces.first { $0.name == name }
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
        (childPaths[folder] ?? []).sorted { a, b in
            let aDir = folders.contains(a)
            let bDir = folders.contains(b)
            if aDir != bDir { return aDir }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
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
        guard let url = urlByLogicalPath[path], let data = try? Data(contentsOf: url) else { return nil }
        return MarkdownDocument.decodeText(from: data).text
    }

    // MARK: - 真实磁盘文件操作

    func suggestedNewDocumentName(in folder: String) -> String {
        guard let folderURL = urlByLogicalPath[folder] else { return "未命名.md" }
        return uniqueFileName(in: folderURL, base: "未命名", ext: ".md")
    }

    func suggestedNewFolderName(in folder: String) -> String {
        guard let folderURL = urlByLogicalPath[folder] else { return "新建文件夹" }
        return uniqueFileName(in: folderURL, base: "新建文件夹", ext: "")
    }

    func createDocument(in folder: String, named customName: String? = nil) throws -> String {
        guard let folderURL = urlByLogicalPath[folder] else {
            throw CocoaError(.fileNoSuchFile)
        }
        let targetName: String
        if let customName, !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.contains("/") else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            let hasExtension = !(trimmed as NSString).pathExtension.isEmpty
            targetName = hasExtension ? trimmed : trimmed + ".md"
        } else {
            targetName = uniqueFileName(in: folderURL, base: "未命名", ext: ".md")
        }

        let targetURL = folderURL.appending(path: targetName)
        guard !FileManager.default.fileExists(atPath: targetURL.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        let title = (targetName as NSString).deletingPathExtension
        let content = "# \(title)\n\n"
        try TextNormalizer.encode(content).write(to: targetURL, options: .atomic)
        rescanAllWorkspaces()
        return "\(folder)/\(targetName)"
    }

    func createDocumentAtFullLogicalPath(_ fullPath: String) throws -> String {
        let wsName = WorkspacePath.workspace(of: fullPath)
        guard let wsRoot = urlByLogicalPath[wsName] else {
            throw CocoaError(.fileNoSuchFile)
        }
        let rel = WorkspacePath.relative(fullPath)
        let fileURL = wsRoot.appending(path: rel)
        let parentURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            let title = fileURL.deletingPathExtension().lastPathComponent
            try TextNormalizer.encode("# \(title)\n\n").write(to: fileURL, options: .atomic)
        }
        rescanAllWorkspaces()
        return fullPath
    }

    func createFolder(in folder: String, named customName: String? = nil) throws -> String {
        guard let folderURL = urlByLogicalPath[folder] else {
            throw CocoaError(.fileNoSuchFile)
        }
        let targetName: String
        if let customName, !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.contains("/") else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            targetName = trimmed
        } else {
            targetName = uniqueFileName(in: folderURL, base: "新建文件夹", ext: "")
        }
        let targetURL = folderURL.appending(path: targetName, directoryHint: .isDirectory)
        guard !FileManager.default.fileExists(atPath: targetURL.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
        rescanAllWorkspaces()
        return "\(folder)/\(targetName)"
    }

    /// 导入外部单个文件到指定工作区文件夹（自动去重命名）。
    func importFile(from sourceURL: URL, intoFolder destFolder: String) throws -> String {
        guard let destURL = urlByLogicalPath[destFolder] else {
            throw CocoaError(.fileNoSuchFile)
        }
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }
        let ext = sourceURL.pathExtension.isEmpty ? "" : ".\(sourceURL.pathExtension)"
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let base = stem.isEmpty ? "导入的文件" : stem
        let targetName = uniqueFileName(in: destURL, base: base, ext: ext)
        let targetURL = destURL.appending(path: targetName)
        try FileManager.default.copyItem(at: sourceURL, to: targetURL)
        rescanAllWorkspaces()
        return "\(destFolder)/\(targetName)"
    }

    func rename(path: String, to newNameRaw: String) throws -> String {
        let newName = newNameRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, !newName.contains("/") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        if let ws = workspace(named: path), ws.isAppDocumentsFolder, let srcURL = ws.rootURL {
            let dstURL = srcURL.deletingLastPathComponent().appending(path: newName)
            guard !FileManager.default.fileExists(atPath: dstURL.path) else {
                throw CocoaError(.fileWriteFileExists)
            }
            try FileManager.default.moveItem(at: srcURL, to: dstURL)
            if let existingID = appDocumentsIDByName.removeValue(forKey: srcURL.lastPathComponent) {
                appDocumentsIDByName[newName] = existingID
            }
            rescanAllWorkspaces()
            return newName
        }
        guard !isRootWorkspace(path),
              let srcURL = urlByLogicalPath[path]
        else { throw CocoaError(.fileNoSuchFile) }

        let dstURL = srcURL.deletingLastPathComponent().appending(path: newName)
        guard !FileManager.default.fileExists(atPath: dstURL.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        try FileManager.default.moveItem(at: srcURL, to: dstURL)
        rescanAllWorkspaces()
        let parent = WorkspacePath.parent(of: path)
        return "\(parent)/\(newName)"
    }

    func duplicate(path: String) throws -> String {
        guard !isRootWorkspace(path), let srcURL = urlByLogicalPath[path] else {
            throw CocoaError(.fileNoSuchFile)
        }
        let parentURL = srcURL.deletingLastPathComponent()
        let isDir = isFolder(path)
        let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
        let base = isDir ? "\(srcURL.lastPathComponent)副本" : "\(srcURL.deletingPathExtension().lastPathComponent)副本"
        let dstName = uniqueFileName(in: parentURL, base: base, ext: ext)
        let dstURL = parentURL.appending(path: dstName)
        try FileManager.default.copyItem(at: srcURL, to: dstURL)
        rescanAllWorkspaces()
        return "\(WorkspacePath.parent(of: path))/\(dstName)"
    }

    func move(paths: [String], toFolder destFolder: String) throws -> [String: String] {
        guard let destURL = urlByLogicalPath[destFolder] else {
            throw CocoaError(.fileNoSuchFile)
        }
        var mapping: [String: String] = [:]
        for path in paths {
            guard !isRootWorkspace(path),
                  destFolder != path,
                  !destFolder.hasPrefix(path + "/"),
                  let srcURL = urlByLogicalPath[path]
            else { continue }
            let name = srcURL.lastPathComponent
            let targetURL = destURL.appending(path: name)
            guard srcURL.standardizedFileURL != targetURL.standardizedFileURL,
                  !FileManager.default.fileExists(atPath: targetURL.path)
            else { continue }
            try FileManager.default.moveItem(at: srcURL, to: targetURL)
            mapping[path] = "\(destFolder)/\(name)"
        }
        rescanAllWorkspaces()
        return mapping
    }

    func copy(paths: [String], toFolder destFolder: String) throws -> [String] {
        guard let destURL = urlByLogicalPath[destFolder] else {
            throw CocoaError(.fileNoSuchFile)
        }
        var created: [String] = []
        for path in paths {
            if let ws = workspace(named: path), ws.origin == .appDocumentsLooseFiles { continue }
            guard destFolder != path,
                  !destFolder.hasPrefix(path + "/"),
                  let srcURL = urlByLogicalPath[path]
            else { continue }
            let isDir = isFolder(path)
            let ext = isDir ? "" : (srcURL.pathExtension.isEmpty ? "" : ".\(srcURL.pathExtension)")
            let stem = isDir ? srcURL.lastPathComponent : srcURL.deletingPathExtension().lastPathComponent
            let targetName = uniqueFileName(in: destURL, base: stem, ext: ext)
            let targetURL = destURL.appending(path: targetName)
            try FileManager.default.copyItem(at: srcURL, to: targetURL)
            created.append("\(destFolder)/\(targetName)")
        }
        rescanAllWorkspaces()
        return created
    }

    func delete(paths: [String]) throws {
        for path in paths {
            guard !isRootWorkspace(path), let url = urlByLogicalPath[path] else { continue }
            try FileManager.default.removeItem(at: url)
        }
        rescanAllWorkspaces()
    }

    private func uniqueFileName(in directory: URL, base: String, ext: String) -> String {
        let fm = FileManager.default
        let first = "\(base)\(ext)"
        if !fm.fileExists(atPath: directory.appending(path: first).path) {
            return first
        }
        var n = 2
        while fm.fileExists(atPath: directory.appending(path: "\(base) \(n)\(ext)").path) {
            n += 1
        }
        return "\(base) \(n)\(ext)"
    }
}
