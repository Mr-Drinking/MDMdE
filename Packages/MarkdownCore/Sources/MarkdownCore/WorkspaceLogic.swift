// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 工作区路径规范化、地址栏路径直达解析、逐标签页浏览历史栈、新建文件扩展名白名单与路径迁移规则
// （纯逻辑，配单元测试，AGENTS.md 第 1 条）。

import Foundation
import UniformTypeIdentifiers

/// 「拷贝路径」拷哪一种（作者定）：
/// - `long`：写全的，如 `Local://斟酌笔记/写作/大纲.md`，地址栏和文稿的链接里都打得开；
/// - `short`：从根文件夹里面写起，如 `写作/大纲.md`。根文件夹和散文件只有名字。
public enum CopyPathStyle: String, CaseIterable, Identifiable, Hashable, Sendable {
    case long
    case short

    public var id: Self { self }
}

/// 文稿存在哪一处：App 自己的本机工作区、专属 iCloud 容器、用「打开文件夹…」挂进来的本机文件夹，都含里面的 Git 仓库。
public enum WorkspaceDisplayScope: String, Equatable, Hashable, Sendable {
    case workspace
    case iCloud
    case external

    /// 路径写全时的开头（作者定）。写法照网址，只写一段的`iCloud/…`会和同名的文件夹分不清。地址栏里照它认，见 `AddressInput`。
    public var prefix: String {
        switch self {
        case .workspace: "Local://"
        case .iCloud: "iCloud://"
        case .external: "External://"
        }
    }

    /// 文件面板里这一节的标题（作者定，2026-12-14）：本地工作区、iCloud工作区、我的iPhone（iPad 上为我的iPad，和「文件」App 一致）。
    /// `localDeviceName` 是 `iPhone` 或 `iPad`（App 的 `WorkspaceStore.localDeviceName`）。
    /// 「我的」加设备名只在这里拼：用「打开文件夹…」挂整个「我的iPhone」时那一行也叫这个名字（`ExternalFolderNaming`）。
    public func sectionTitle(localDeviceName: String) -> String {
        switch self {
        case .workspace: return "本地工作区"
        case .iCloud: return "iCloud工作区"
        case .external: return "我的\(localDeviceName)"
        }
    }
}

/// 内部统一逻辑路径工具：
/// - 本地工作区（`Documents/`）：无前缀（根文件夹 `斟酌笔记`、子文稿 `斟酌笔记/a.md`、根目录散文件 `草稿.md`）；
/// - 专属 iCloud 容器（`iCloud/Documents/`）：`iCloud:` 前缀（根文件夹 `iCloud:斟酌笔记`、子文稿 `iCloud:斟酌笔记/a.md`、根目录散文件 `iCloud:草稿.md`）；
/// - 外部挂载目录（`我的iPhone` / `我的iPad`）：`External:` 前缀（`External:外部文件夹/a.md`）。
/// 三分区命名空间完全隔离、互不撞名也不漂移；界面展示统一通过 `name(of:)` / `displayPath(of:)` 输出分区前缀。
public enum WorkspacePath {
    /// 专属 iCloud 容器的内部作用域前缀。
    public static let iCloudScopePrefix = "iCloud:"
    /// 外部挂载文件夹的内部作用域前缀。
    public static let externalScopePrefix = "External:"

    public static func iCloudLogicalRoot(forFolderName name: String) -> String {
        isICloudContainerPath(name) ? name : iCloudScopePrefix + name
    }

    public static func externalLogicalRoot(forFolderName name: String) -> String {
        isExternalScopePath(name) ? name : externalScopePrefix + name
    }

    public static func isICloudContainerPath(_ path: String) -> Bool {
        path.utf8.starts(with: iCloudScopePrefix.utf8)
    }

    public static func isExternalScopePath(_ path: String) -> Bool {
        path.utf8.starts(with: externalScopePrefix.utf8)
    }

    /// 名字以点开头：隐藏的，或者 iCloud 的占位符。按字节看，理由同下：占位符 `.` 后面跟着零宽连接符时，`hasPrefix(".")` 认不出。
    public static func isDotName(_ name: String) -> Bool { name.utf8.first == UInt8(ascii: ".") }

    /// 路径切成各级名字，`joined(separator: "/")` 反过来。切路径都用它，不用 `split(separator: "/")`：
    /// 名字以单独的附标、零宽连接符开头的，和前面的 `/` 凑成一个 `Character`，按字符切不开。
    public static func components(of path: String, omittingEmpty: Bool = true) -> [Substring] {
        path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: omittingEmpty).map(Substring.init)
    }

    public static func displayScope(of path: String) -> WorkspaceDisplayScope {
        if isICloudContainerPath(path) { return .iCloud }
        if isExternalScopePath(path) { return .external }
        return .workspace
    }

    /// 在哪一处：本机、iCloud，或者哪一个外部文件夹。相对路径走不到别处；一处不回应，别处的照常。
    public static func location(of path: String) -> String {
        isExternalScopePath(path) ? workspace(of: path) : displayScope(of: path).prefix
    }

    /// 这一处里面的 `path` 的逻辑路径，`stripScopePrefix` 反过来。
    static func logicalPath(_ path: String, in scope: WorkspaceDisplayScope) -> String {
        switch scope {
        case .workspace: path
        case .iCloud: iCloudScopePrefix + path
        case .external: externalScopePrefix + path
        }
    }

    public static func stripScopePrefix(_ segment: String) -> String {
        segment.removing(prefix: iCloudScopePrefix) ?? segment.removing(prefix: externalScopePrefix) ?? segment
    }

    public static func workspace(of path: String) -> String {
        components(of: path).first.map(String.init) ?? ""
    }

    /// Markdown 文稿的扩展名。
    public static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn"]

    public static func isMarkdownFile(_ path: String) -> Bool {
        markdownExtensions.contains((name(of: path) as NSString).pathExtension.lowercased())
    }

    /// 末段展示名：对根目录与根散文件自动剥离内部作用域前缀，子项直接返回最后一段。
    public static func name(of path: String) -> String {
        guard let last = components(of: path).last else {
            return stripScopePrefix(path)
        }
        let raw = String(last)
        return path.hasScalar("/") ? raw : stripScopePrefix(raw)
    }

    /// 副标题、统计页、搜索结果、地址栏点开时写的路径（如 `Local://斟酌笔记/a.md`、`iCloud://草稿.md`、`External://外部文件夹/a.md`）。
    public static func displayPath(of path: String) -> String {
        path.isEmpty ? "" : displayScope(of: path).prefix + stripScopePrefix(path)
    }

    /// 副标题与「位置」写的所在文件夹。根文件夹、根目录散文件只有开头（`Local://`）。
    public static func displayParent(of path: String) -> String {
        displayScope(of: path).prefix + stripScopePrefix(parent(of: path))
    }

    /// 「拷贝路径」拷出来的文字。
    public static func copyablePath(of path: String, style: CopyPathStyle) -> String {
        switch style {
        case .long: displayPath(of: path)
        case .short: relative(path).isEmpty ? name(of: path) : relative(path)
        }
    }

    public static func parent(of path: String) -> String {
        components(of: path).dropLast().joined(separator: "/")
    }

    /// 相对工作区根目录的路径（不含第一段工作区名；根工作区本身返回空字符串）。
    public static func relative(_ path: String) -> String {
        let parts = components(of: path)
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
    static func place(in link: String) -> String {
        link.split(atFirst: "#").before.split(atFirst: "?").before.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 链接写的是文件夹：以 `/`、`.`、`..` 收尾。
    public static func isFolderLink(_ link: String) -> Bool {
        let place = place(in: link), last = components(of: LinkAddress.decoded(place), omittingEmpty: false).last
        return !place.isEmpty && ["", ".", ".."].contains(last)
    }

    /// 链接指着哪个逻辑路径：相对文稿所在的文件夹；`/` 开头的从文稿所在的根文件夹算起；写全的（`iCloud://笔记/甲.md`）从那一处算起，哪一篇里写都一样。
    /// 锚点、网址、设置，和够不着的地方为 nil。
    ///
    /// `../` 走得出根文件夹：同一处的根文件夹和散文件在磁盘上本来就挨着，别的编辑器也这样认。外部文件夹各在各的地方，出不去。
    /// - Parameter isMedia: 图片、音视频。只读得到自己根文件夹里的，也不能写全（ADR-003「对不可信文稿设防」）。
    public static func resolveLink(_ link: String, from documentPath: String, isMedia: Bool = false) -> String? {
        let written = place(in: link), scope: WorkspaceDisplayScope, path: String
        var parts: [Substring] = []
        /// 往上最多走到只剩几级
        var top = 0
        if let address = AddressInput(link: link) {
            guard !isMedia, case .files(let place)? = address.place else { return nil }
            (scope, path) = (place, address.path)
        } else {
            guard !hasExternalURIScheme(written) else { return nil }
            path = LinkAddress.decoded(written)
            scope = displayScope(of: documentPath)
            parts = components(of: stripScopePrefix(parent(of: documentPath)))
            if isMedia || scope == .external { top = min(1, parts.count) }
            if path.utf8.first == UInt8(ascii: "/") { parts = Array(parts.prefix(1)) }
        }
        for component in components(of: path) where component != "." {
            if component == ".." {
                guard parts.count > top else { return nil }
                parts.removeLast()
            } else {
                // 带冒号的不认：`iCloud%3A笔记/甲.md` 解开以后会变成内部的写法，不声不响跑到另一处去
                guard !component.hasScalar(":") else { return nil }
                parts.append(component)
            }
        }
        return path.isEmpty || parts.isEmpty ? nil : logicalPath(parts.joined(separator: "/"), in: scope)
    }

    /// 链接里有哪一级的名字带冒号：文件在那里，也怎么写都指不到（`resolveLink`）。
    public static func hasColonInName(_ link: String) -> Bool {
        let place = place(in: link)
        return (AddressInput(link: link)?.path ?? LinkAddress.decoded(place)).hasScalar(":")
    }

    /// 链接正好指着放根文件夹的那一层时，是哪一处的：只写了开头（`iCloud://`），或者 `../` 走到了头。
    static func section(of link: String, from documentPath: String) -> WorkspaceDisplayScope? {
        let place = place(in: link)
        // 随便加个名字去认，看它是不是散在那一层的
        guard !place.isEmpty, let inside = resolveLink(place + "/a", from: documentPath), parent(of: inside).isEmpty else { return nil }
        return displayScope(of: inside)
    }

    /// 只差大小写的，从写错的那一级起应该是什么：也许错的是上面的文件夹。两个都是逻辑路径。
    public static func correctedPart(of written: String, as actual: String) -> String {
        let written = components(of: written), found = components(of: actual)
        let start = zip(written, found).prefix { $0 == $1 }.count
        return stripScopePrefix(found.dropFirst(min(start, found.count - 1)).joined(separator: "/"))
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
        let parts = components(of: logicalPath).map(String.init)
        guard parts.count >= 2 else { return logicalPath }
        let sortedFolders = folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let rootFolders = sortedFolders.filter { !$0.hasScalar("/") }
        var resolved: [String] = [
            FileNameCollisionRules.conflictingName(for: parts[0], in: rootFolders) ?? parts[0],
        ]
        for segment in parts.dropFirst().dropLast() {
            let parentPrefix = resolved.joined(separator: "/") + "/"
            let directChildNames = sortedFolders.compactMap { folder -> String? in
                folder.removing(prefix: parentPrefix).flatMap { $0.hasScalar("/") ? nil : $0 }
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

extension StringProtocol {
    /// 有没有 `/`、`:` 这样的字。按 Unicode 标量找：后面跟着单独的附标、零宽连接符的，按字符找不到（`WorkspacePath.components`）。
    func hasScalar(_ scalar: Unicode.Scalar) -> Bool { unicodeScalars.contains(scalar) }
}

extension String {
    /// 去掉开头的 `prefix`，不是这样开头的为 nil。按字节比，理由同上：`hasPrefix("iCloud:")` 认不出附标开头的名字。
    func removing(prefix: String) -> String? {
        utf8.starts(with: prefix.utf8) ? String(Substring(utf8.dropFirst(prefix.utf8.count))) : nil
    }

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

    /// 链接写的 `path`（`WorkspacePath.resolveLink` 认出来的）可能是哪几个：头一个就是它，再是省略了 `.md` 的。图片（`isMedia`）、写成文件夹的没有省；
    /// 指着整个外部文件夹的（`External://资料`）也没有，外部文件夹外面放不了文件。
    public static func names(writtenAs path: String, in link: String, isMedia: Bool = false) -> [String] {
        let isWhole = isMedia || path.hasSuffix(".md") || WorkspacePath.isFolderLink(link) || WorkspacePath.isExternalScopePath(path) && !path.hasScalar("/")
        return isWhole ? [path] : [path, path + ".md"]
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

        // 写成文件夹的不建议新建文稿
        let segments = WorkspacePath.components(of: WorkspacePath.stripScopePrefix(resolved)).map(String.init)
        guard !WorkspacePath.isFolderLink(link), segments.allSatisfy({ FileTreeCreateRules.isValidItemName($0) }) else {
            return .missing(suggestedPath: nil)
        }
        guard let rawSuggested = DocumentFileNaming.newDocument(linkedAs: resolved),
              !FileNameCollisionRules.containsCaseInsensitively(rawSuggested, in: folders) else { return .missing(suggestedPath: nil) }
        let suggested = WorkspacePath.canonicalizingExistingAncestors(of: rawSuggested, folders: folders)
        // 没有这个根文件夹的，建不出来；外部文件夹外面没有地方放。规矩同地址栏（`PathResolver.suggestedNewDocumentPath`）
        let isPlaceKnown = suggested.hasScalar("/") ? folders.contains(WorkspacePath.workspace(of: suggested)) : !WorkspacePath.isExternalScopePath(suggested)
        return .missing(suggestedPath: isPlaceKnown ? suggested : nil)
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

    /// 链接指着 `path`，还没有这个文件，新建的话叫什么：`2026.12.26`、`版本1.2` 里的不是扩展名，省了的 `.md` 补上。
    /// 图片、PDF 这些系统认得、斟酌又不能编辑的为 nil：建出来的只会是一篇叫这个名字的文字。
    static func newDocument(linkedAs path: String) -> String? {
        let ext = (path as NSString).pathExtension
        if knownTextExtensions.contains(ext.lowercased()) { return path }
        return !ext.isEmpty && UTType(filenameExtension: ext)?.isDynamic == false ? nil : path + ".md"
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
    case settings(SettingsPlace)
    case notFound
}

/// 地址栏路径直达解析器与模糊文件搜索（纯函数，无 UIKit/文件系统依赖）。
public enum PathResolver {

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
        settings: @autoclosure () -> SettingsMap = SettingsMap()
    ) -> PathResolution {
        func resolve(_ input: AddressInput) -> PathResolution {
            self.resolve(
                input, currentDocument: currentDocument, lastOpenedFolder: lastOpenedFolder, workspaceNames: workspaceNames,
                documents: documents, folders: folders, settings: settings()
            )
        }
        // 先照原样找，名字里真有 `%20`、`#`、`／` 的不会认错。再是从文稿的链接里拷来的：编过码，也许还带着 `#标题`；中文键盘打的斜杠是全角的
        var tried: [AddressInput] = []
        for input in [AddressInput(raw), AddressInput(link: raw), AddressInput(raw.replacingOccurrences(of: "／", with: "/"))] {
            // 多半几种读法是一样的，不用再找一遍
            guard let input, !tried.contains(input) else { continue }
            let found = resolve(input)
            if found != .notFound { return found }
            tried.append(input)
        }
        return .notFound
    }

    private static func resolve(
        _ input: AddressInput,
        currentDocument: String?,
        lastOpenedFolder: String?,
        workspaceNames: [String],
        documents: Set<String>,
        folders: Set<String>,
        settings: @autoclosure () -> SettingsMap
    ) -> PathResolution {
        if input.place == .settings { return settings().place(at: input.path).map(PathResolution.settings) ?? .notFound }
        var cleaned = input.path
        while let rest = cleaned.removing(prefix: "~/") { cleaned = rest }
        while let rest = cleaned.removing(prefix: "./") { cleaned = rest }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        while cleaned.contains("//") { cleaned = cleaned.replacingOccurrences(of: "//", with: "/") }
        guard !cleaned.isEmpty else { return .notFound }
        // 写了开头的只在那一处找，没有就是没有
        if case .files(let scope)? = input.place {
            return resolve(cleaned, in: scope, workspaceNames: workspaceNames, documents: documents, folders: folders)
        }

        let sortedDocs = documents.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let sortedFolders = folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        // 1. 先尝试当前文稿相对路径与当前工作区字面路径。名字里真有 `#`、`%20` 的先照原样找，再当链接解开
        var contextCandidates: [String] = []
        if let doc = currentDocument {
            contextCandidates += [LinkAddress.encoded(cleaned), cleaned].compactMap { WorkspacePath.resolveLink($0, from: doc) }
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

        var candidates: [String] = []
        if let last = lastOpenedFolder, !last.isEmpty {
            let ws = WorkspacePath.workspace(of: last)
            if !ws.isEmpty { candidates.append("\(ws)/\(cleaned)") }
        }
        candidates.append(cleaned)
        // 支持省略前缀输入展示路径（如 `日记/a.md`、`草稿.md`）命中 `iCloud:` 与 `External:` 路径
        if !WorkspacePath.isICloudContainerPath(cleaned) && !WorkspacePath.isExternalScopePath(cleaned) {
            candidates.append(WorkspacePath.iCloudScopePrefix + cleaned)
            candidates.append(WorkspacePath.externalScopePrefix + cleaned)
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

        // 2. 跨工作区后缀路径匹配（如在起始页输入 `docs/scope.md`）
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

    private static func resolve(
        _ path: String,
        in scope: WorkspaceDisplayScope,
        workspaceNames: [String],
        documents: Set<String>,
        folders: Set<String>
    ) -> PathResolution {
        let documents = documents.filter { WorkspacePath.displayScope(of: $0) == scope }
        let folders = folders.filter { WorkspacePath.displayScope(of: $0) == scope }
        let roots = workspaceNames.filter { WorkspacePath.displayScope(of: $0) == scope }
        return resolveCandidates(
            [WorkspacePath.logicalPath(path, in: scope)] + roots.map { "\($0)/\(path)" },
            documents: documents,
            folders: folders,
            sortedDocs: documents.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            sortedFolders: folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        )
    }

    /// 当用户输入了一个不存在但形态有效的路径时，建议新建并打开的完整路径。写了开头的只建在那一处，那里没有这个根文件夹就不建议；设置里不能新建。
    public static func suggestedNewDocumentPath(
        from raw: String,
        currentDocument: String?,
        defaultWorkspace: String?,
        workspaceNames: [String],
        documents: Set<String>,
        folders: Set<String>
    ) -> String? {
        let input = AddressInput(raw)
        var cleaned = input.path
        guard input.place != .settings,
              !cleaned.isEmpty,
              !cleaned.hasPrefix("~/"),
              !cleaned.hasSuffix("/"),
              !cleaned.contains("//")
        else { return nil }

        while let rest = cleaned.removing(prefix: "/") ?? cleaned.removing(prefix: "./") { cleaned = rest }
        guard !cleaned.isEmpty else { return nil }
        let segments = WorkspacePath.components(of: cleaned, omittingEmpty: false)
        guard !segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        let segmentStrings = segments.map(String.init)
        guard segmentStrings.allSatisfy({ FileTreeCreateRules.isValidItemName($0) }) else { return nil }
        let lowerCleaned = cleaned.lowercased()
        guard input.place != nil || cleaned.hasScalar("/") || lowerCleaned.hasSuffix(".md") || lowerCleaned.hasSuffix(".markdown")
        else { return nil }

        guard resolve(
            raw,
            currentDocument: currentDocument,
            lastOpenedFolder: nil,
            workspaceNames: workspaceNames,
            documents: documents,
            folders: folders
        ) == .notFound else { return nil }

        let finalName = (lowerCleaned.hasSuffix(".md") || lowerCleaned.hasSuffix(".markdown")) ? cleaned : cleaned + ".md"
        let firstSeg = WorkspacePath.workspace(of: finalName)

        let candidatePath: String
        if case .files(let scope)? = input.place {
            let suffix = WorkspacePath.relative(finalName)
            let roots = workspaceNames.filter { WorkspacePath.displayScope(of: $0) == scope }
            let root = WorkspacePath.logicalPath(firstSeg, in: scope)
            if !suffix.isEmpty {
                guard let known = FileNameCollisionRules.conflictingName(for: root, in: roots) else { return nil }
                candidatePath = "\(known)/\(suffix)"
            } else {
                // 直接放在根目录下。外部文件夹外面没有地方放；iCloud 用不了时也不建议
                guard scope == .workspace || scope == .iCloud && !roots.isEmpty else { return nil }
                candidatePath = root
            }
        } else if let matchedWorkspace = FileNameCollisionRules.conflictingName(for: firstSeg, in: workspaceNames)
            ?? FileNameCollisionRules.conflictingName(for: WorkspacePath.iCloudLogicalRoot(forFolderName: firstSeg), in: workspaceNames)
            ?? FileNameCollisionRules.conflictingName(for: WorkspacePath.externalLogicalRoot(forFolderName: firstSeg), in: workspaceNames),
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

    /// 打的字对得上哪几个：名字对得上的在前，再是路径对得上的。空着的全都要，先后不变。
    public static func ranked<Item>(
        _ items: [Item], matching needle: String, name: (Item) -> String, path: (Item) -> String
    ) -> [Item] {
        guard needle.contains(where: { !$0.isWhitespace }) else { return items }
        let scored: [(item: Item, score: Int)] = items.compactMap { item in
            if let score = fuzzyScore(query: needle, candidate: name(item)) { return (item, score) }
            return fuzzyScore(query: needle, candidate: path(item)).map { (item, $0 + 1000) }
        }
        return scored.sorted { $0.score < $1.score }.map(\.item)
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

/// 逐标签页访问历史栈（供「返回上一页」模式及边缘跟手侧滑「来时路」共用）。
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

    /// 往上走到 `page`：前一条就是它，退回去；不是（从别处直接跳进来的），插在当前这一条前面，停在它上面。往前走都回到刚才这一条。
    public mutating func goUp(to page: Page) {
        guard current != page else { return }
        if previousPage == page {
            currentIndex -= 1
            return
        }
        entries.insert(page, at: currentIndex)
        guard entries.count > capacity else { return }
        if currentIndex > 0 {
            entries.removeFirst()
            currentIndex -= 1
        } else {
            entries.removeLast()
        }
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
