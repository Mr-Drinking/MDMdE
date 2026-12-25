// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 工作区路径规范化、地址栏路径直达解析、逐标签页浏览历史栈、新建文件扩展名白名单与路径迁移规则
// （纯逻辑，配单元测试，AGENTS.md 第 1 条）。

import Foundation

/// 「拷贝路径」写入剪贴板的路径格式（作者定，2026-12-14）：
/// - `relative`：相对所属根文件夹内部的路径（不含根文件夹名，如 `写作/大纲.md`；根文件夹与根目录散文件本身返回名称）；
/// - `absolute`：带存储位置前缀的展示路径（如 `Workspace/斟酌笔记/写作/大纲.md`、`Workspace/草稿.md`、`iCloud/斟酌笔记/写作/大纲.md`、`iPhone/外部文件夹/大纲.md`）。
public enum CopyPathStyle: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case relative
    case absolute

    public var id: Self { self }

    public init(fromStored raw: String) {
        switch raw {
        case "relative", "相对路径": self = .relative
        case "absolute", "绝对路径": self = .absolute
        default: self = .relative
        }
    }
}

/// 界面展示路径与地址栏输入使用的存储位置前缀：
/// - `workspace`：App 内部本机工作区（`Workspace/`，含本机工作区里的 Git 仓库）；
/// - `iCloud`：专属 iCloud 容器工作区（`iCloud/`）；
/// - `device`：工作区外的本机文件夹（`iPhone/` 或 `iPad/`，含外部 Git 仓库）。
public enum WorkspaceDisplayScope: String, Equatable, Hashable, Sendable {
    case workspace
    case iCloud
    case device

    public func prefix(localDeviceName: String = "iPhone") -> String {
        switch self {
        case .workspace: return "Workspace"
        case .iCloud: return "iCloud"
        case .device: return localDeviceName
        }
    }

    /// 文件面板里这一节的标题（作者定，2026-12-14）：本地工作区、iCloud工作区、我的iPhone（iPad 上为我的iPad，和「文件」App 一致）。
    /// `localDeviceName` 是 `iPhone` 或 `iPad`（App 的 `WorkspaceStore.localDevicePrefix`）。
    /// 「我的」加设备名只在这里拼：用「打开文件夹…」挂整个「我的iPhone」时那一行也叫这个名字（`ExternalFolderNaming`）。
    public func sectionTitle(localDeviceName: String) -> String {
        switch self {
        case .workspace: return "本地工作区"
        case .iCloud: return "iCloud工作区"
        case .device: return "我的\(localDeviceName)"
        }
    }
}

/// 内部统一逻辑路径工具：
/// - 本地工作区（`Documents/`）：无前缀（根文件夹 `斟酌笔记`、子文稿 `斟酌笔记/a.md`、根目录散文件 `草稿.md`）；
/// - 专属 iCloud 容器（`iCloud/Documents/`）：`iCloud:` 前缀（根文件夹 `iCloud:斟酌笔记`、子文稿 `iCloud:斟酌笔记/a.md`、根目录散文件 `iCloud:草稿.md`）；
/// - 外部挂载目录（`我的iPhone` / `我的iPad`）：`Device:` 前缀（`Device:外部文件夹/a.md`）。
/// 三分区命名空间完全隔离、互不撞名也不漂移；界面展示统一通过 `name(of:)` / `displayPath(of:scopePrefix:)` 输出分区前缀。
public enum WorkspacePath {
    /// 专属 iCloud 容器的内部作用域前缀。
    public static let iCloudScopePrefix = "iCloud:"
    /// 外部挂载文件夹的内部作用域前缀。
    public static let deviceScopePrefix = "Device:"

    public static func iCloudLogicalRoot(forFolderName name: String) -> String {
        name.hasPrefix(iCloudScopePrefix) ? name : iCloudScopePrefix + name
    }

    public static func deviceLogicalRoot(forFolderName name: String) -> String {
        name.hasPrefix(deviceScopePrefix) ? name : deviceScopePrefix + name
    }

    public static func isICloudContainerPath(_ path: String) -> Bool {
        path.hasPrefix(iCloudScopePrefix)
    }

    public static func isDeviceScopePath(_ path: String) -> Bool {
        path.hasPrefix(deviceScopePrefix)
    }

    public static func displayScope(of path: String) -> WorkspaceDisplayScope {
        if isICloudContainerPath(path) { return .iCloud }
        if isDeviceScopePath(path) { return .device }
        return .workspace
    }

    public static func stripScopePrefix(_ segment: String) -> String {
        if segment.hasPrefix(iCloudScopePrefix) {
            return String(segment.dropFirst(iCloudScopePrefix.count))
        }
        if segment.hasPrefix(deviceScopePrefix) {
            return String(segment.dropFirst(deviceScopePrefix.count))
        }
        return segment
    }

    /// 旧设备分区里既有本机拷贝也有外部引用。只迁移本机确实存在的项目，缺失引用保留原路径。
    public static func migratingLegacyImportedPath(_ path: String, existsLocally: (String) -> Bool) -> String {
        guard workspace(of: path) == deviceScopePrefix + "外部文稿" else { return path }
        let local = String(path.dropFirst(deviceScopePrefix.count))
        return existsLocally(local) ? local : path
    }

    /// 迁移旧版「斟酌（根目录）」虚拟文件夹路径至平铺根路径（如 `斟酌（根目录）/a.md` → `a.md`，`iCloud:斟酌（根目录）/a.md` → `iCloud:a.md`）。
    /// 若输入本身就是已废弃的虚拟根文件夹名，返回空字符串。
    public static func migratingLegacyLooseRootPath(_ path: String) -> String {
        let legacyLocal = "斟酌（根目录）"
        let legacyICloud = iCloudScopePrefix + legacyLocal
        if path == legacyLocal || path == legacyICloud {
            return ""
        }
        if path.hasPrefix(legacyLocal + "/") {
            return String(path.dropFirst(legacyLocal.count + 1))
        }
        if path.hasPrefix(legacyICloud + "/") {
            return iCloudScopePrefix + String(path.dropFirst(legacyICloud.count + 1))
        }
        return path
    }

    public static func workspace(of path: String) -> String {
        path.split(separator: "/").first.map(String.init) ?? ""
    }

    /// Markdown 文稿的扩展名。
    public static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn"]

    public static func isMarkdownFile(_ path: String) -> Bool {
        markdownExtensions.contains((name(of: path) as NSString).pathExtension.lowercased())
    }

    /// 末段展示名：对根目录与根散文件自动剥离内部作用域前缀，子项直接返回最后一段。
    public static func name(of path: String) -> String {
        guard let last = path.split(separator: "/").last else {
            return stripScopePrefix(path)
        }
        let raw = String(last)
        return path.contains("/") ? raw : stripScopePrefix(raw)
    }

    /// 供副标题、统计页、搜索结果、地址栏编辑态展示的统一路径（如 `Workspace/斟酌笔记/a.md`、`Workspace/草稿.md`、`iCloud/草稿.md`、`iPhone/外部文件夹/a.md`）。
    public static func displayPath(of path: String, scopePrefix: String) -> String {
        guard !path.isEmpty else { return "" }
        let stripped = stripScopePrefix(path)
        guard !scopePrefix.isEmpty else { return stripped }
        return "\(scopePrefix)/\(stripped)"
    }

    /// 供副标题与「位置」展示的父路径：子项返回带分区前缀的父路径，根工作区本身返回分区前缀（如 `Workspace` / `iCloud` / `iPhone` / `iPad`）。
    public static func displayParent(of path: String, scopePrefix: String) -> String {
        let parentPath = parent(of: path)
        if parentPath.isEmpty {
            return scopePrefix
        }
        return displayPath(of: parentPath, scopePrefix: scopePrefix)
    }

    /// 按用户设置的拷贝格式返回写入剪贴板的路径字符串。
    public static func copyablePath(of path: String, scopePrefix: String, style: CopyPathStyle) -> String {
        switch style {
        case .relative:
            let rel = relative(path)
            return rel.isEmpty ? name(of: path) : rel
        case .absolute:
            return displayPath(of: path, scopePrefix: scopePrefix)
        }
    }

    public static func parent(of path: String) -> String {
        path.split(separator: "/").dropLast().joined(separator: "/")
    }

    /// 相对工作区根目录的路径（不含第一段工作区名；根工作区本身返回空字符串）。
    public static func relative(_ path: String) -> String {
        let parts = path.split(separator: "/")
        guard parts.count > 1 else { return "" }
        return parts.dropFirst().joined(separator: "/")
    }

    /// 各级父文件夹，从最近一级排到工作区根。
    public static func ancestors(of path: String) -> [String] {
        var result: [String] = []
        var current = parent(of: path)
        while !current.isEmpty {
            result.append(current)
            current = parent(of: current)
        }
        return result
    }

    /// 链接里写路径的那一截：`#`、`?` 前面的。
    private static func place(in link: String) -> String {
        link.split(atFirst: "#").before.split(atFirst: "?").before.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 链接写的是文件夹：以 `/`、`.`、`..` 收尾。
    public static func isFolderLink(_ link: String) -> Bool {
        let place = place(in: link), last = (place.removingPercentEncoding ?? place).split(separator: "/", omittingEmptySubsequences: false).last
        return !place.isEmpty && ["", ".", ".."].contains(last)
    }

    /// 把文稿内的相对链接解析为完整逻辑路径；锚点、外部协议或越出工作区边界时返回 nil。
    public static func resolveLink(_ link: String, from documentPath: String) -> String? {
        let trimmed = place(in: link)
        guard !trimmed.isEmpty else { return nil }

        // 拒绝带 scheme 的外部链接（如 https://、mailto:、tel:、sms:、javascript:）
        if Self.hasExternalURIScheme(trimmed) {
            return nil
        }

        let decoded = trimmed.removingPercentEncoding ?? trimmed
        guard !decoded.isEmpty else { return nil }
        // 解码后再校验一次协议头与非法冒号，防止 `iCloud%3A...` / `Device%3A...` 绕过跨作用域隔离
        if Self.hasExternalURIScheme(decoded) {
            return nil
        }

        let parentPath = parent(of: documentPath)
        if parentPath.isEmpty {
            // 根目录散文件（本地 `草稿.md` 或 iCloud `iCloud:草稿.md`）
            let scopePrefix = isICloudContainerPath(documentPath) ? iCloudScopePrefix : ""
            var parts: [String] = []
            for component in decoded.split(separator: "/") {
                switch component {
                case ".":
                    continue
                case "..":
                    guard !parts.isEmpty else { return nil }
                    parts.removeLast()
                default:
                    let seg = String(component)
                    guard !seg.contains(":") else { return nil }
                    parts.append(seg)
                }
            }
            guard !parts.isEmpty else { return nil }
            let joined = parts.joined(separator: "/")
            return scopePrefix.isEmpty ? joined : (scopePrefix + joined)
        }

        let parentParts = parentPath.split(separator: "/").map(String.init)
        guard let workspace = parentParts.first else { return nil }

        // 以 `/` 开头视为相对工作区根目录，否则相对当前文稿所在目录
        var parts = decoded.hasPrefix("/") ? [workspace] : parentParts
        for component in decoded.split(separator: "/") {
            switch component {
            case ".":
                continue
            case "..":
                guard parts.count > 1 else { return nil }
                parts.removeLast()
            default:
                let seg = String(component)
                guard !seg.contains(":") else { return nil }
                parts.append(seg)
            }
        }
        return parts.first == workspace ? parts.joined(separator: "/") : nil
    }

    static func hasExternalURIScheme(_ text: String) -> Bool {
        guard let colonIdx = text.firstIndex(of: ":") else { return false }
        let prefix = text[..<colonIdx]
        guard !prefix.isEmpty,
              !prefix.contains("/"),
              let first = prefix.unicodeScalars.first,
              (first.value >= 0x41 && first.value <= 0x5A) || (first.value >= 0x61 && first.value <= 0x7A)
        else { return false }
        return prefix.unicodeScalars.allSatisfy {
            ($0.value >= 0x41 && $0.value <= 0x5A)
                || ($0.value >= 0x61 && $0.value <= 0x7A)
                || ($0.value >= 0x30 && $0.value <= 0x39)
                || $0 == "+" || $0 == "." || $0 == "-"
        }
    }

    /// 把逻辑路径中已存在的各级父文件夹规范成索引里真实的大小写，避免新建文稿时造出仅大小写不同的平行目录。
    public static func canonicalizingExistingAncestors(of logicalPath: String, folders: Set<String>) -> String {
        let parts = logicalPath.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return logicalPath }
        let sortedFolders = folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let rootFolders = sortedFolders.filter { !$0.contains("/") }
        var resolved: [String] = [
            FileNameCollisionRules.conflictingName(for: parts[0], in: rootFolders) ?? parts[0],
        ]
        for segment in parts.dropFirst().dropLast() {
            let parentPrefix = resolved.joined(separator: "/") + "/"
            let directChildNames = sortedFolders.compactMap { folder -> String? in
                guard folder.hasPrefix(parentPrefix) else { return nil }
                let rest = folder.dropFirst(parentPrefix.count)
                return rest.contains("/") ? nil : String(rest)
            }
            let matched = FileNameCollisionRules.conflictingName(for: segment, in: directChildNames) ?? segment
            resolved.append(matched)
        }
        resolved.append(parts.last!)
        return resolved.joined(separator: "/")
    }
}

/// 同目录文件名大小写与 Unicode 规范化规则（ADR-007）：保留大小写、新建与改名统一 NFC、写操作按不区分大小写防撞名、允许纯大小写改名。
public enum FileNameCollisionRules {
    /// 去除首尾空白并规范化为 NFC，避免 macOS/iCloud（NFD）与真机 APFS/Git（NFC）混出肉眼同名双文件。
    public static func normalizedNFC(_ raw: String) -> String {
        PathIdentity.nfc(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func equalsCaseInsensitively(_ lhs: String, _ rhs: String) -> Bool {
        PathIdentity.equals(lhs, rhs, caseSensitive: false)
    }

    /// 文件名、附件文件夹名、备份文件名里不许出现的 Unicode 标量：Cc 类控制符（U+0000–001F、U+007F–009F）和各种换行。
    ///
    /// 不能用 `CharacterSet.controlCharacters` 来判断：Foundation 里它把 Cf 类（格式字符）也算在内，
    /// 组合表情用的零宽连接符 U+200D、波斯文和印地文用的 U+200C、软连字符 U+00AD 都会被一起拦掉。
    /// Cf 一律放行，和 APFS、Finder 一致；双向控制符、只由零宽字符组成的名字有意不另外拦（作者定，2026-12-15）。
    public static func isDisallowedControlScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar)
    }

    /// 仅大小写不同（不算完全相同的字符串）。
    public static func isCaseOnlyChange(from oldName: String, to newName: String) -> Bool {
        oldName != newName && equalsCaseInsensitively(oldName, newName)
    }

    /// 在现有条目中找与 `candidate` 冲突的真实名字：精确匹配优先，其次不区分大小写匹配。
    /// 外部目录若已同时存在 `README.md` 与 `readme.md`，精确项优先命中。
    public static func conflictingName<S: Sequence>(
        for candidate: String,
        in existingNames: S,
        excludingExact excludedName: String? = nil
    ) -> String? where S.Element == String {
        var caseInsensitiveMatches: [String] = []
        for entry in existingNames {
            if let excludedName, entry == excludedName { continue }
            if entry == candidate { return entry }
            if equalsCaseInsensitively(entry, candidate) {
                caseInsensitiveMatches.append(entry)
            }
        }
        return caseInsensitiveMatches.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.first
    }

    public static func containsCaseInsensitively<S: Sequence>(
        _ candidate: String,
        in existingNames: S
    ) -> Bool where S.Element == String {
        conflictingName(for: candidate, in: existingNames) != nil
    }

    /// 生成不与 `taken` 冲突（不区分大小写）的名称。
    public static func uniqueName<C: Collection>(
        base: String,
        ext: String,
        separator: String = " ",
        taken: C
    ) -> String where C.Element == String {
        var n = 1
        while true {
            let candidate = n == 1 ? "\(base)\(ext)" : "\(base)\(separator)\(n)\(ext)"
            if !containsCaseInsensitively(candidate, in: taken) {
                return candidate
            }
            n += 1
        }
    }
}

extension String {
    /// 在头一个 `mark` 处分成前后两截，没有它时后一截为空。
    ///
    /// 链接里的 `#`、`?` 要按 Unicode 标量找：「⚙️ 设置」的锚点是 `#`、变体选择符 U+FE0F、「-设置」，前两个凑成一个 `Character`，
    /// 按字符找不到 `#`。
    func split(atFirst mark: Unicode.Scalar) -> (before: String, after: String?) {
        guard let index = unicodeScalars.firstIndex(of: mark) else { return (self, nil) }
        return (String(unicodeScalars[..<index]), String(unicodeScalars[unicodeScalars.index(after: index)...]))
    }
}

/// 文稿内本地相对链接的匹配结果：严格按精确大小写命中（与 GitHub 及真机 APFS 对齐）；
/// 仅大小写不同时提示现有的，不静默跳转、也不引导新建撞名文件。以 `/`、`.`、`..` 收尾的只认文件夹。
public enum LocalLinkMatch: Equatable, Sendable {
    case exact(String)
    /// 指着一个文件夹。
    case folder(String)
    /// 真名是这个文件或者文件夹。
    case caseMismatch(actualPath: String)
    case missing(suggestedPath: String?)

    /// 索引里有的一项。
    enum Listed: Equatable { case file(String), folder(String) }

    /// 链接写的 `path`（`WorkspacePath.resolveLink` 认出来的）可能是哪几个：头一个就是它，再是省略了 `.md` 的。图片（`isMedia`）、写成文件夹的没有省。
    static func names(writtenAs path: String, in link: String, isMedia: Bool = false) -> [String] {
        isMedia || path.hasSuffix(".md") || WorkspacePath.isFolderLink(link) ? [path] : [path, path + ".md"]
    }

    /// 在索引里是哪个文件、哪个文件夹，都不是为空。点链接、断链检查、反向链接都照它认。
    /// `docs.md` 和 `docs` 文件夹都有时，`docs` 是省了 `.md` 的那一篇，`docs/` 才是文件夹。
    static func listed(_ names: [String], writtenAs link: String, files: Set<String>, folders: Set<String>) -> Listed? {
        let file = WorkspacePath.isFolderLink(link) ? nil : names.first(where: files.contains)
        return file.map(Listed.file) ?? (folders.contains(names[0]) ? .folder(names[0]) : nil)
    }

    /// 只差大小写时，真名是哪一个，先后同 `listed`。`files`、`folders` 是 `caseVariants` 查到的。
    static func caseVariant(of names: [String], writtenAs link: String, files: [String: String], folders: [String: String]) -> String? {
        let file = WorkspacePath.isFolderLink(link) ? nil : names.lazy.compactMap { files[$0] }.first
        return file ?? folders[names[0]]
    }

    /// 这些路径里，索引中有只差大小写的，各是哪个。索引只过一遍，一次可以查一批。有几个都对得上时取排在前面的。
    static func caseVariants(of paths: Set<String>, in names: Set<String>) -> [String: String] {
        let wanted = Dictionary(paths.map { (PathIdentity.canonicalKey(for: $0), [$0]) }, uniquingKeysWith: +)
        guard !wanted.isEmpty else { return [:] }
        var found: [String: String] = [:]
        for name in names {
            for path in wanted[PathIdentity.canonicalKey(for: name)] ?? [] {
                if let known = found[path], known.localizedStandardCompare(name) != .orderedDescending { continue }
                found[path] = name
            }
        }
        return found
    }

    public static func resolve(
        _ link: String,
        from sourcePath: String,
        files: Set<String>,
        folders: Set<String> = []
    ) -> LocalLinkMatch {
        guard let resolved = WorkspacePath.resolveLink(link, from: sourcePath) else {
            return .missing(suggestedPath: nil)
        }
        let candidates = names(writtenAs: resolved, in: link)
        switch listed(candidates, writtenAs: link, files: files, folders: folders) {
        case .file(let path): return .exact(path)
        case .folder(let path): return .folder(path)
        case nil: break
        }
        if let hit = caseVariant(
            of: candidates, writtenAs: link, files: caseVariants(of: Set(candidates), in: files), folders: caseVariants(of: [resolved], in: folders)
        ) {
            return .caseMismatch(actualPath: hit)
        }

        // 写成文件夹的不建议新建文稿；工作区根路径也不建议，新建必败
        if WorkspacePath.isFolderLink(link) || !WorkspacePath.parent(of: sourcePath).isEmpty && !resolved.contains("/") {
            return .missing(suggestedPath: nil)
        }
        // 只对首段剥离与源文稿一致的作用域前缀，其余段严禁包含 `:`
        let rawSegments = resolved.split(separator: "/").map(String.init)
        guard !rawSegments.isEmpty else {
            return .missing(suggestedPath: nil)
        }
        let sourceIsICloud = WorkspacePath.isICloudContainerPath(sourcePath)
        let sourceIsDevice = WorkspacePath.isDeviceScopePath(sourcePath)
        guard WorkspacePath.isICloudContainerPath(resolved) == sourceIsICloud,
              WorkspacePath.isDeviceScopePath(resolved) == sourceIsDevice
        else {
            return .missing(suggestedPath: nil)
        }
        let segments: [String] = rawSegments.enumerated().map { idx, seg in
            idx == 0 ? WorkspacePath.stripScopePrefix(seg) : seg
        }
        guard segments.allSatisfy({ FileTreeCreateRules.isValidItemName($0) }) else {
            return .missing(suggestedPath: nil)
        }
        let rawSuggested = (resolved as NSString).pathExtension.isEmpty ? "\(resolved).md" : resolved
        if FileNameCollisionRules.containsCaseInsensitively(rawSuggested, in: folders) {
            return .missing(suggestedPath: nil)
        }
        let suggested = WorkspacePath.canonicalizingExistingAncestors(of: rawSuggested, folders: folders)
        return .missing(suggestedPath: suggested)
    }
}

/// 新建文稿默认扩展名判断（白名单制，避免「版本1.2」因含点号被误认为已有扩展名）。
public enum DocumentFileNaming {
    public static let knownTextExtensions: Set<String> = [
        "md", "markdown", "mdown", "mkdn", "mkd",
        "txt", "text", "yaml", "yml", "json", "toml",
        "xml", "html", "htm", "css", "js", "ts", "swift",
        "py", "sh", "zsh", "csv", "tsv", "tex", "org", "rst",
    ]

    public static func normalizedNewFileName(_ raw: String, knownExtensions: Set<String> = knownTextExtensions) -> String {
        let trimmed = FileNameCollisionRules.normalizedNFC(raw)
        guard !trimmed.isEmpty else { return "未命名.md" }
        let ext = (trimmed as NSString).pathExtension.lowercased()
        if !ext.isEmpty && knownExtensions.contains(ext) {
            return trimmed
        }
        return trimmed + ".md"
    }
}

/// 改名、移动与路径迁移规则（供工作区改名/移动前映射并更新全部会话与引用，保证父目录改名不遗漏子文稿）。
public enum WorkspacePathMigration {

    /// 判断 `candidate` 是否等于 `prefix` 或位于 `prefix/` 之下。
    public static func matches(_ candidate: String, prefix: String) -> Bool {
        PathIdentity.matches(candidate, prefix: prefix, caseSensitive: true)
    }

    /// 将 `candidate` 中的 `oldPrefix` 迁移为 `newPrefix`；不匹配时原样返回 nil。
    public static func rewritten(_ candidate: String, from oldPrefix: String, to newPrefix: String) -> String? {
        PathIdentity.rewritten(candidate, from: oldPrefix, to: newPrefix, caseSensitive: true)
    }

    /// 按原路径中的最长匹配前缀只改一次：A→B、B→C 时，A 不能因中间名又变成 C。
    public static func rewritten(_ candidate: String, using mappings: [String: String]) -> String? {
        PathIdentity.rewritten(candidate, using: mappings, caseSensitive: true)
    }
}

/// 地址栏路径直达解析结果。
public enum PathResolution: Equatable, Sendable {
    case document(String)
    case folder(String)
    case notFound
}

/// 地址栏路径直达解析器与模糊文件搜索（纯函数，无 UIKit/文件系统依赖）。
public enum PathResolver {

    /// 解析用户输入的路径前缀（`Workspace/`、`工作区/`、`本地工作区/`、`iCloud/`、`iCloud工作区/`、`iPhone/`、`iPad/`、`本机/`、`我的iPhone/`、`我的iPad/`、`外部/`）。
    private static func parseScopePrefix(_ cleaned: String) -> (scope: WorkspaceDisplayScope, rest: String, allowsWorkspaceFallback: Bool)? {
        guard let slash = cleaned.firstIndex(of: "/") else { return nil }
        let prefix = String(cleaned[..<slash]).lowercased()
        let rest = String(cleaned[cleaned.index(after: slash)...])
        guard !rest.isEmpty else { return nil }
        switch prefix {
        case "workspace", "工作区", "本地工作区":
            return (.workspace, rest, false)
        case "icloud", "icloud工作区":
            return (.iCloud, rest, false)
        case "本机":
            // 历史语义兼容：先查本地工作区，未命中再查外部分区
            return (.workspace, rest, true)
        case "iphone", "ipad", "我的iphone", "我的ipad":
            // 0.3.0 曾把本地工作区也展示为 iPhone/iPad 前缀，未命中外部时回退本地工作区
            return (.device, rest, true)
        case "外部":
            return (.device, rest, false)
        default:
            return nil
        }
    }

    private static func matchesScope(
        _ logicalPath: String,
        scope: WorkspaceDisplayScope,
        workspaceScopes: [String: WorkspaceDisplayScope]
    ) -> Bool {
        let ws = WorkspacePath.workspace(of: logicalPath)
        if let known = workspaceScopes[ws] {
            return known == scope
        }
        if WorkspacePath.isICloudContainerPath(logicalPath) {
            return scope == .iCloud
        }
        if WorkspacePath.isDeviceScopePath(logicalPath) {
            return scope == .device
        }
        // 兼容未传 `workspaceScopes` 且尚未加 `Device:` 前缀的纯逻辑单测场景
        return scope == .workspace || (workspaceScopes.isEmpty && scope == .device)
    }

    private static func resolveCandidates(
        _ candidates: [String],
        documents: Set<String>,
        folders: Set<String>,
        sortedDocs: [String],
        sortedFolders: [String]
    ) -> PathResolution {
        // 1. 精确匹配（含省略 .md / .markdown 扩展名）
        for candidate in candidates {
            if documents.contains(candidate) { return .document(candidate) }
            if !candidate.hasSuffix(".md"), documents.contains(candidate + ".md") {
                return .document(candidate + ".md")
            }
            if !candidate.hasSuffix(".markdown"), documents.contains(candidate + ".markdown") {
                return .document(candidate + ".markdown")
            }
            if folders.contains(candidate) { return .folder(candidate) }
        }

        // 2. 大小写不敏感精确匹配
        let lowerCandidates = candidates.map { $0.lowercased() }
        for lc in lowerCandidates {
            if let hit = sortedDocs.first(where: {
                let k = $0.lowercased()
                return k == lc
                    || (!lc.hasSuffix(".md") && k == lc + ".md")
                    || (!lc.hasSuffix(".markdown") && k == lc + ".markdown")
            }) {
                return .document(hit)
            }
            if let hit = sortedFolders.first(where: { $0.lowercased() == lc }) {
                return .folder(hit)
            }
        }

        return .notFound
    }

    public static func resolve(
        _ raw: String,
        currentDocument: String?,
        lastOpenedFolder: String?,
        workspaceNames: [String],
        documents: Set<String>,
        folders: Set<String>,
        workspaceScopes: [String: WorkspaceDisplayScope] = [:]
    ) -> PathResolution {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("~/") { cleaned.removeFirst(2) }
        while cleaned.hasPrefix("./") { cleaned.removeFirst(2) }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        while cleaned.contains("//") { cleaned = cleaned.replacingOccurrences(of: "//", with: "/") }
        guard !cleaned.isEmpty else { return .notFound }

        let sortedDocs = documents.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let sortedFolders = folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        // 1. 先尝试当前文稿相对路径与当前工作区字面路径，防止同名子目录（如 `斟酌笔记/iCloud/x.md`）被分区前缀劫持
        var contextCandidates: [String] = []
        if let doc = currentDocument, let rel = WorkspacePath.resolveLink(cleaned, from: doc) {
            contextCandidates.append(rel)
        }
        if let doc = currentDocument {
            let parent = WorkspacePath.parent(of: doc)
            let ws = parent.isEmpty ? "" : WorkspacePath.workspace(of: doc)
            if !ws.isEmpty { contextCandidates.append("\(ws)/\(cleaned)") }
        }
        if !contextCandidates.isEmpty {
            let contextHit = resolveCandidates(
                contextCandidates,
                documents: documents,
                folders: folders,
                sortedDocs: sortedDocs,
                sortedFolders: sortedFolders
            )
            if contextHit != .notFound {
                return contextHit
            }
        }

        // 2. 带分区前缀时（如 `Workspace/斟酌笔记/a.md`、`Workspace/草稿.md`、`iCloud/草稿.md`、`iPhone/外部文件夹/README.md`），在对应分区内匹配
        if let (scope, rest, allowsCrossFallback) = parseScopePrefix(cleaned) {
            func resolveInScope(_ targetScope: WorkspaceDisplayScope) -> PathResolution {
                let scopedDocs = documents.filter { matchesScope($0, scope: targetScope, workspaceScopes: workspaceScopes) }
                let scopedFolders = folders.filter { matchesScope($0, scope: targetScope, workspaceScopes: workspaceScopes) }
                let scopedWorkspaces = workspaceNames.filter { matchesScope($0, scope: targetScope, workspaceScopes: workspaceScopes) }
                var scopedCandidates: [String] = []
                switch targetScope {
                case .iCloud:
                    if !WorkspacePath.isICloudContainerPath(rest) {
                        scopedCandidates.append(WorkspacePath.iCloudScopePrefix + rest)
                    }
                    scopedCandidates.append(rest)
                case .device:
                    if !WorkspacePath.isDeviceScopePath(rest) {
                        scopedCandidates.append(WorkspacePath.deviceScopePrefix + rest)
                    }
                    scopedCandidates.append(rest)
                case .workspace:
                    scopedCandidates.append(rest)
                }
                for ws in scopedWorkspaces {
                    scopedCandidates.append("\(ws)/\(rest)")
                }
                let sortedScopedDocs = scopedDocs.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                let sortedScopedFolders = scopedFolders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                return resolveCandidates(
                    scopedCandidates,
                    documents: scopedDocs,
                    folders: scopedFolders,
                    sortedDocs: sortedScopedDocs,
                    sortedFolders: sortedScopedFolders
                )
            }
            let primaryHit = resolveInScope(scope)
            if primaryHit != .notFound {
                return primaryHit
            }
            if allowsCrossFallback {
                let fallbackScope: WorkspaceDisplayScope = (scope == .device) ? .workspace : .device
                let fallbackHit = resolveInScope(fallbackScope)
                if fallbackHit != .notFound {
                    return fallbackHit
                }
            }
        }

        var candidates: [String] = []
        if let last = lastOpenedFolder, !last.isEmpty {
            let ws = WorkspacePath.workspace(of: last)
            if !ws.isEmpty { candidates.append("\(ws)/\(cleaned)") }
        }
        candidates.append(cleaned)
        // 支持省略前缀输入展示路径（如 `日记/a.md`、`草稿.md`）命中 `iCloud:` 与 `Device:` 路径
        if !WorkspacePath.isICloudContainerPath(cleaned) && !WorkspacePath.isDeviceScopePath(cleaned) {
            candidates.append(WorkspacePath.iCloudScopePrefix + cleaned)
            candidates.append(WorkspacePath.deviceScopePrefix + cleaned)
        }
        for ws in workspaceNames {
            candidates.append("\(ws)/\(cleaned)")
        }

        let direct = resolveCandidates(
            candidates,
            documents: documents,
            folders: folders,
            sortedDocs: sortedDocs,
            sortedFolders: sortedFolders
        )
        if direct != .notFound {
            return direct
        }

        // 3. 跨工作区后缀路径匹配（如在起始页输入 `docs/scope.md`）
        let lowCleaned = cleaned.lowercased()
        let suffixNeedle = "/" + lowCleaned
        let suffixNeedleMd = lowCleaned.hasSuffix(".md") ? suffixNeedle : suffixNeedle + ".md"
        let suffixNeedleMarkdown = lowCleaned.hasSuffix(".markdown") ? suffixNeedle : suffixNeedle + ".markdown"
        if let hit = sortedDocs.first(where: {
            let low = $0.lowercased()
            return low.hasSuffix(suffixNeedle) || low.hasSuffix(suffixNeedleMd) || low.hasSuffix(suffixNeedleMarkdown)
        }) {
            return .document(hit)
        }
        if let hit = sortedFolders.first(where: { $0.lowercased().hasSuffix(suffixNeedle) }) {
            return .folder(hit)
        }

        return .notFound
    }

    /// 当用户输入了一个不存在但形态有效的路径时，建议新建并打开的完整路径。
    public static func suggestedNewDocumentPath(
        from raw: String,
        currentDocument: String?,
        defaultWorkspace: String?,
        workspaceNames: [String],
        documents: Set<String>,
        folders: Set<String>,
        workspaceScopes: [String: WorkspaceDisplayScope] = [:]
    ) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              !cleaned.hasPrefix("~/"),
              !cleaned.hasSuffix("/"),
              !cleaned.contains("//")
        else { return nil }

        while cleaned.hasPrefix("/") || cleaned.hasPrefix("./") {
            cleaned = cleaned.hasPrefix("./") ? String(cleaned.dropFirst(2)) : String(cleaned.dropFirst())
        }
        guard !cleaned.isEmpty, !cleaned.hasPrefix("/") else { return nil }
        let segments = cleaned.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        let segmentStrings = segments.map(String.init)
        guard segmentStrings.allSatisfy({ FileTreeCreateRules.isValidItemName($0) }) else { return nil }
        let lowerCleaned = cleaned.lowercased()
        guard cleaned.contains("/") || lowerCleaned.hasSuffix(".md") || lowerCleaned.hasSuffix(".markdown") else { return nil }

        guard resolve(
            cleaned,
            currentDocument: currentDocument,
            lastOpenedFolder: nil,
            workspaceNames: workspaceNames,
            documents: documents,
            folders: folders,
            workspaceScopes: workspaceScopes
        ) == .notFound else { return nil }

        let finalName = (lowerCleaned.hasSuffix(".md") || lowerCleaned.hasSuffix(".markdown")) ? cleaned : cleaned + ".md"
        let firstSeg = WorkspacePath.workspace(of: finalName)

        var resolvedCandidate: String?
        if let (scope, rest, _) = parseScopePrefix(finalName) {
            let restFirst = WorkspacePath.workspace(of: rest)
            let suffix = WorkspacePath.relative(rest)
            let scopedWorkspaces = workspaceNames.filter { matchesScope($0, scope: scope, workspaceScopes: workspaceScopes) }
            if suffix.isEmpty {
                // `Workspace/草稿.md` 或 `iCloud/草稿.md` 直接建在对应根目录（仅当该分区允许根散文件）
                if scope == .workspace {
                    resolvedCandidate = restFirst
                } else if scope == .iCloud, !scopedWorkspaces.isEmpty || workspaceScopes.values.contains(.iCloud) {
                    resolvedCandidate = WorkspacePath.iCloudLogicalRoot(forFolderName: restFirst)
                }
            } else {
                let matchedWorkspace: String?
                switch scope {
                case .iCloud:
                    let iCloudTarget = WorkspacePath.iCloudLogicalRoot(forFolderName: restFirst)
                    matchedWorkspace = FileNameCollisionRules.conflictingName(for: iCloudTarget, in: scopedWorkspaces)
                        ?? FileNameCollisionRules.conflictingName(for: restFirst, in: scopedWorkspaces)
                case .device:
                    let deviceTarget = WorkspacePath.deviceLogicalRoot(forFolderName: restFirst)
                    matchedWorkspace = FileNameCollisionRules.conflictingName(for: deviceTarget, in: scopedWorkspaces)
                        ?? FileNameCollisionRules.conflictingName(for: restFirst, in: scopedWorkspaces)
                case .workspace:
                    matchedWorkspace = FileNameCollisionRules.conflictingName(for: restFirst, in: scopedWorkspaces)
                }
                if let matchedWorkspace {
                    resolvedCandidate = "\(matchedWorkspace)/\(suffix)"
                }
            }
        }

        let candidatePath: String
        if let resolvedCandidate {
            candidatePath = resolvedCandidate
        } else if let matchedWorkspace = FileNameCollisionRules.conflictingName(for: firstSeg, in: workspaceNames)
            ?? FileNameCollisionRules.conflictingName(for: WorkspacePath.iCloudLogicalRoot(forFolderName: firstSeg), in: workspaceNames)
            ?? FileNameCollisionRules.conflictingName(for: WorkspacePath.deviceLogicalRoot(forFolderName: firstSeg), in: workspaceNames),
            !WorkspacePath.relative(finalName).isEmpty
        {
            candidatePath = "\(matchedWorkspace)/\(WorkspacePath.relative(finalName))"
        } else if let doc = currentDocument {
            let parent = WorkspacePath.parent(of: doc)
            if parent.isEmpty {
                // 当前文稿在根目录（本地或 iCloud），同级相对建在根目录
                candidatePath = WorkspacePath.isICloudContainerPath(doc)
                    ? WorkspacePath.iCloudScopePrefix + finalName
                    : finalName
            } else {
                let base = WorkspacePath.workspace(of: doc)
                guard !base.isEmpty else { return nil }
                candidatePath = "\(base)/\(finalName)"
            }
        } else {
            guard let base = defaultWorkspace, !base.isEmpty else { return nil }
            candidatePath = "\(base)/\(finalName)"
        }

        return WorkspacePath.canonicalizingExistingAncestors(of: candidatePath, folders: folders)
    }

    /// 子序列模糊打分（分值越小越靠前；不匹配返回 nil）。
    public static func fuzzyScore(query: String, candidate: String) -> Int? {
        let needle = query.lowercased().filter { !$0.isWhitespace }
        guard !needle.isEmpty else { return nil }
        let target = candidate.lowercased()
        var score = 0
        var searchStart = target.startIndex
        var prevMatch: String.Index?
        for ch in needle {
            guard let found = target[searchStart...].firstIndex(of: ch) else { return nil }
            let gap = target.distance(from: searchStart, to: found)
            score += gap * 3
            if let prev = prevMatch, target.index(after: prev) == found {
                score -= 2
            }
            prevMatch = found
            searchStart = target.index(after: found)
        }
        score += target.count / 12
        return score
    }
}

/// 逐标签页访问历史栈（供「返回上一个文件」模式及边缘跟手侧滑「来时路」共用）。
public struct TabHistory<Page: Equatable & Sendable>: Equatable, Sendable {
    public private(set) var entries: [Page]
    public private(set) var currentIndex: Int
    public let capacity: Int

    public init(initial: Page, capacity: Int = 40) {
        self.entries = [initial]
        self.currentIndex = 0
        self.capacity = max(2, capacity)
    }

    public init(entries: [Page], currentIndex: Int, fallback: Page, capacity: Int = 40) {
        let cap = max(2, capacity)
        self.capacity = cap
        if entries.isEmpty {
            self.entries = [fallback]
            self.currentIndex = 0
        } else {
            var trimmed = entries
            var idx = min(max(0, currentIndex), trimmed.count - 1)
            if trimmed.count > cap {
                let overflow = trimmed.count - cap
                if idx >= overflow {
                    trimmed.removeFirst(overflow)
                    idx -= overflow
                } else {
                    trimmed = Array(trimmed.prefix(cap))
                    idx = min(idx, cap - 1)
                }
            }
            self.entries = trimmed
            self.currentIndex = idx
        }
    }

    public var current: Page { entries[currentIndex] }
    public var canGoBack: Bool { currentIndex > 0 }
    public var canGoForward: Bool { currentIndex + 1 < entries.count }

    public var previousPage: Page? {
        canGoBack ? entries[currentIndex - 1] : nil
    }

    public var nextPage: Page? {
        canGoForward ? entries[currentIndex + 1] : nil
    }

    public var backEntries: [(index: Int, page: Page)] {
        guard currentIndex > 0 else { return [] }
        return (0..<currentIndex).reversed().map { ($0, entries[$0]) }
    }

    public var forwardEntries: [(index: Int, page: Page)] {
        guard currentIndex + 1 < entries.count else { return [] }
        return ((currentIndex + 1)..<entries.count).map { ($0, entries[$0]) }
    }

    public mutating func navigate(to page: Page) {
        guard current != page else { return }
        if currentIndex + 1 < entries.count {
            entries.removeSubrange((currentIndex + 1)..<entries.count)
        }
        entries.append(page)
        currentIndex = entries.count - 1
        if entries.count > capacity {
            let overflow = entries.count - capacity
            entries.removeFirst(overflow)
            currentIndex = max(0, currentIndex - overflow)
        }
    }

    @discardableResult
    public mutating func goBack() -> Bool {
        guard canGoBack else { return false }
        currentIndex -= 1
        return true
    }

    @discardableResult
    public mutating func goForward() -> Bool {
        guard canGoForward else { return false }
        currentIndex += 1
        return true
    }

    @discardableResult
    public mutating func jump(to index: Int) -> Bool {
        guard entries.indices.contains(index) else { return false }
        currentIndex = index
        return true
    }

    /// 将当前历史里的页面按映射重写（用于文稿或文件夹改名/移动）。
    public mutating func rewrite(_ transform: (Page) -> Page) {
        entries = entries.map(transform)
    }

    /// 当处于孤立页需要退回起始页时，在栈底插入起始页并回退。
    public mutating func prependAndJumpToRoot(_ root: Page) {
        if entries.first == root {
            currentIndex = 0
            return
        }
        entries.insert(root, at: 0)
        if entries.count > capacity {
            entries.removeLast(entries.count - capacity)
        }
        currentIndex = 0
    }
}

/// 「导入」与「打开」的区分（作者定，2026-12-12）：导入是拷贝进 App，打开只是原地读写原件。
/// 所有导入入口用同一套可见文件名。文件夹名称中的点不分隔扩展名。
public enum ExternalDocumentRules {
    /// 规范化导入文件名（NFC、去掉前导点与首尾空白、空名回落）并拆成基名与带点扩展名。
    static func normalizedComponents(for name: String, isDirectory: Bool = false) -> (stem: String, ext: String) {
        let trimmed = FileNameCollisionRules.normalizedNFC(name)
        let visible = String(trimmed.drop(while: { $0 == "." || $0.isWhitespace }))
        let base = visible.isEmpty ? (isDirectory ? "导入的文件夹" : "导入的文件") : visible
        let ext = isDirectory ? "" : (base as NSString).pathExtension
        let stem = ext.isEmpty ? base : (base as NSString).deletingPathExtension
        return (stem, ext.isEmpty ? "" : ".\(ext)")
    }

    public static func uniqueName(for name: String, taken: Set<String>, isDirectory: Bool = false) -> String {
        let parts = normalizedComponents(for: name, isDirectory: isDirectory)
        return FileNameCollisionRules.uniqueName(base: parts.stem, ext: parts.ext, taken: taken)
    }

    /// 返回目录内符合单文件导入命名规则（`stem.ext` 及 `stem 2.ext`、`stem 3.ext`…，NFC 且不区分大小写）的候选，
    /// 按编号从小到大排列（无编号记作 1），同编号按 `localizedStandardCompare` 排序。
    public static func matchingCopyCandidates<S: Sequence>(
        for name: String,
        in existingNames: S
    ) -> [String] where S.Element == String {
        let parts = normalizedComponents(for: name, isDirectory: false)
        var matches: [(number: Int, name: String)] = []
        for entry in existingNames {
            let normalizedEntry = PathIdentity.nfc(entry)
            let entryStem: String
            if parts.ext.isEmpty {
                entryStem = normalizedEntry
            } else {
                guard let extRange = normalizedEntry.range(
                    of: parts.ext,
                    options: [.caseInsensitive, .anchored, .backwards]
                ) else { continue }
                entryStem = String(normalizedEntry[..<extRange.lowerBound])
            }
            if FileNameCollisionRules.equalsCaseInsensitively(entryStem, parts.stem) {
                matches.append((1, entry))
                continue
            }
            guard let spaceIndex = entryStem.lastIndex(of: " ") else { continue }
            let suffix = entryStem[entryStem.index(after: spaceIndex)...]
            guard !suffix.isEmpty, suffix.first != "0",
                  suffix.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = Int(suffix), number >= 2,
                  FileNameCollisionRules.equalsCaseInsensitively(String(entryStem[..<spaceIndex]), parts.stem)
            else { continue }
            matches.append((number, entry))
        }
        return matches.sorted {
            if $0.number != $1.number { return $0.number < $1.number }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }.map(\.name)
    }
}
