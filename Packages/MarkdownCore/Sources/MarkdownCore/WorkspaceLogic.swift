// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 链接和地址栏里写的路径怎么认、同名怎么判断、新建文件扩展名白名单、逐标签页浏览历史栈
// （纯逻辑，配单元测试，AGENTS.md 第 1 条）。路径本身在 WorkspacePath.swift。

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

/// 链接、地址栏里写的文字怎么认成路径。
extension WorkspacePath {
    /// 名字以点开头：隐藏的，或者 iCloud 的占位符。按字节看，理由同下：占位符 `.` 后面跟着零宽连接符时，`hasPrefix(".")` 认不出。
    public static func isDotName(_ name: String) -> Bool { name.utf8.first == UInt8(ascii: ".") }

    /// 一串写着斜杠的文字（链接、磁盘地址、设置的路径）切成各级名字，`joined(separator: "/")` 反过来。都用它切，不用 `split(separator: "/")`：
    /// 名字以单独的附标、零宽连接符开头的，和前面的 `/` 凑成一个 `Character`，按字符切不开。
    public static func components(of text: String, omittingEmpty: Bool = true) -> [Substring] {
        text.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: omittingEmpty).map(Substring.init)
    }

    /// Markdown 文稿的扩展名。
    public static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn"]

    public var isMarkdown: Bool { Self.isMarkdown(named: names.last ?? "") }

    static func isMarkdown(named name: String) -> Bool { markdownExtensions.contains((name as NSString).pathExtension.lowercased()) }

    /// 链接里写路径的那一截：`#`、`?` 前面的。
    static func place(in link: String) -> String {
        link.split(atFirst: "#").before.split(atFirst: "?").before.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 链接写的是文件夹：以 `/`、`.`、`..` 收尾。
    public static func isFolderLink(_ link: String) -> Bool {
        let place = place(in: link), last = components(of: LinkAddress.decoded(place), omittingEmpty: false).last
        return !place.isEmpty && ["", ".", ".."].contains(last)
    }

    /// 开头是不是网址的协议（`https:`、`mailto:`）：冒号前面字母打头，只有字母、数字和 `+`、`.`、`-`。`a:b.md` 是，`2026-12-27T12:12.md` 不是。
    static func hasExternalURIScheme(_ text: String) -> Bool {
        guard case (let scheme, _?) = text.split(atFirst: ":"), let first = scheme.unicodeScalars.first,
              (first.value >= 0x41 && first.value <= 0x5A) || (first.value >= 0x61 && first.value <= 0x7A)
        else { return false }
        return scheme.unicodeScalars.allSatisfy {
            ($0.value >= 0x41 && $0.value <= 0x5A)
                || ($0.value >= 0x61 && $0.value <= 0x7A)
                || ($0.value >= 0x30 && $0.value <= 0x39)
                || $0 == "+" || $0 == "." || $0 == "-"
        }
    }

    /// 已经有的各级所在文件夹换成索引里真实的大小写，避免新建文稿时造出仅大小写不同的平行目录。
    public func canonicalizingExistingAncestors(in folders: Set<WorkspacePath>) -> WorkspacePath {
        // 是哪一个外部文件夹已经定了，从它里面看起
        let start = isExternal ? root : WorkspacePath(scope)
        return names.indices.dropFirst(start.names.count).reduce(start) { place, level in
            guard level < names.count - 1 else { return place.appending(names[level]) }
            let siblings = folders.lazy.filter { $0.names.count == level + 1 && $0.isDescendant(of: place) }.map(\.name)
            return place.appending(FileNameCollisionRules.conflictingName(for: names[level], in: siblings) ?? names[level])
        }
    }
}

extension ShownPath {
    /// 链接指着哪个路径：相对文稿所在的文件夹；`/` 开头的从文稿所在的根文件夹算起；写全的（`iCloud://笔记/甲.md`）从那一处算起，哪一篇里写都一样。
    /// 锚点、网址、设置，和够不着的地方为 nil。交回的是照写法认的，外部文件夹列没列着这个名字，要去名字表里查。
    ///
    /// `../` 走得出根文件夹：同一处的根文件夹和散文件在磁盘上本来就挨着，别的编辑器也这样认。外部文件夹各在各的地方，出不去。
    /// - Parameter isMedia: 图片、音视频。只读得到自己根文件夹里的，也不能写全（ADR-003「对不可信文稿设防」）。
    public static func resolveLink(_ link: String, from document: ShownPath, isMedia: Bool = false) -> ShownPath? {
        target(of: link, from: document, isMedia: isMedia).flatMap { $0.names.isEmpty ? nil : $0 }
    }

    /// 链接正好指着放根文件夹的那一层时，是哪一处的：只写了开头（`iCloud://`），或者 `../` 走到了头。
    static func section(of link: String, from document: ShownPath) -> WorkspaceScope? {
        target(of: link, from: document, isMedia: false).flatMap { $0.names.isEmpty ? $0.scope : nil }
    }

    /// 上面两个合起来：指着的也许是一个文件、文件夹，也许是放着根文件夹的那一节自己。
    private static func target(of link: String, from document: ShownPath, isMedia: Bool) -> ShownPath? {
        let written = WorkspacePath.place(in: link), scope: WorkspaceScope, path: String
        var names: [String] = []
        /// 往上最多走到只剩几级
        var top = 0
        if let address = AddressInput(link: link) {
            guard !isMedia, case .files(let place)? = address.place else { return nil }
            (scope, path) = (place, address.path)
        } else {
            guard !written.isEmpty, !WorkspacePath.hasExternalURIScheme(written) else { return nil }
            path = LinkAddress.decoded(written)
            scope = document.scope
            names = document.container.names
            if isMedia || scope == .external { top = min(1, names.count) }
            if path.utf8.first == UInt8(ascii: "/") { names = Array(names.prefix(1)) }
        }
        for component in WorkspacePath.components(of: path) where component != "." {
            if component == ".." {
                guard names.count > top else { return nil }
                names.removeLast()
            } else {
                names.append(String(component))
            }
        }
        return ShownPath(scope, names)
    }

    /// 只差大小写的，从写错的那一级起应该是什么：也许错的是上面的文件夹。
    public static func correctedPart(of written: ShownPath, as actual: ShownPath) -> String {
        let start = zip(written.names, actual.names).prefix { $0 == $1 }.count
        return actual.names.dropFirst(min(start, actual.names.count - 1)).joined(separator: "/")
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

    /// 同上，比的是整条路径：各级名字都不分大小写，在哪一处、哪一个外部文件夹要一样。
    public static func conflictingPath(for candidate: WorkspacePath, in existing: some Sequence<WorkspacePath>) -> WorkspacePath? {
        let wanted = candidate.folded
        var matches: [WorkspacePath] = []
        for path in existing where path.scope == candidate.scope && path.names.count == candidate.names.count {
            if path == candidate { return path }
            if path.folded == wanted { matches.append(path) }
        }
        func text(_ path: WorkspacePath) -> String { path.names.joined(separator: "/") }
        return matches.min { text($0).localizedStandardCompare(text($1)) == .orderedAscending }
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
    /// 去掉开头的 `prefix`，不是这样开头的为 nil。按字节比，理由同上：`hasPrefix("iCloud://")` 认不出附标开头的名字。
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
    case exact(WorkspacePath)
    /// 指着一个文件夹。
    case folder(WorkspacePath)
    /// 真名是这个文件或者文件夹。
    case caseMismatch(actualPath: WorkspacePath)
    case missing(suggestedPath: WorkspacePath?)

    /// 索引里有的一项。
    enum Listed: Equatable { case file(WorkspacePath), folder(WorkspacePath) }

    /// 链接写的 `path`（`ShownPath.resolveLink` 认出来的）可能是哪几个：头一个就是它，再是省略了 `.md` 的。图片（`isMedia`）、写成文件夹的没有省；
    /// 指着整个外部文件夹的（`External://资料`）也没有，外部文件夹外面放不了文件。
    public static func names(writtenAs path: ShownPath, in link: String, isMedia: Bool = false) -> [ShownPath] {
        let isWhole = isMedia || path.name.hasSuffix(".md") || WorkspacePath.isFolderLink(link) || path.isExternal && path.names.count == 1
        return isWhole ? [path] : [path, path.appendingToName(".md")]
    }

    /// 在索引里是哪个文件、哪个文件夹，都不是为空。点链接、断链检查、反向链接都照它认。
    /// `docs.md` 和 `docs` 文件夹都有时，`docs` 是省了 `.md` 的那一篇，`docs/` 才是文件夹。
    static func listed(
        _ written: [ShownPath], writtenAs link: String, files: Set<WorkspacePath>, folders: Set<WorkspacePath>, names: ExternalFolderNames
    ) -> Listed? {
        let file = WorkspacePath.isFolderLink(link) ? nil : written.lazy.compactMap(names.path(of:)).first(where: files.contains)
        return file.map(Listed.file) ?? names.path(of: written[0]).flatMap { folders.contains($0) ? .folder($0) : nil }
    }

    /// 只差大小写时，真名是哪一个，先后同 `listed`。`files`、`folders` 是 `caseVariants` 查到的。
    static func caseVariant(
        of written: [ShownPath], writtenAs link: String, files: [ShownPath: WorkspacePath], folders: [ShownPath: WorkspacePath]
    ) -> WorkspacePath? {
        let file = WorkspacePath.isFolderLink(link) ? nil : written.lazy.compactMap { files[$0] }.first
        return file ?? folders[written[0]]
    }

    /// 这些写法里，索引中有只差大小写的，各是哪个。索引只过一遍，一次可以查一批。有几个都对得上时取排在前面的。
    static func caseVariants(of written: Set<ShownPath>, in index: Set<WorkspacePath>, names: ExternalFolderNames) -> [ShownPath: WorkspacePath] {
        let wanted = Dictionary(grouping: written, by: \.folded)
        guard !wanted.isEmpty else { return [:] }
        var found: [ShownPath: (path: WorkspacePath, shown: ShownPath)] = [:]
        for path in index {
            let shown = names.shown(path)
            for link in wanted[shown.folded] ?? [] {
                if let known = found[link], !shown.isListed(before: known.shown) { continue }
                found[link] = (path, shown)
            }
        }
        return found.mapValues(\.path)
    }

    public static func resolve(
        _ link: String,
        from source: WorkspacePath,
        files: Set<WorkspacePath>,
        folders: Set<WorkspacePath> = [],
        names: ExternalFolderNames
    ) -> LocalLinkMatch {
        guard let resolved = ShownPath.resolveLink(link, from: names.shown(source)) else {
            return .missing(suggestedPath: nil)
        }
        let candidates = self.names(writtenAs: resolved, in: link)
        switch listed(candidates, writtenAs: link, files: files, folders: folders, names: names) {
        case .file(let path): return .exact(path)
        case .folder(let path): return .folder(path)
        case nil: break
        }
        if let hit = caseVariant(
            of: candidates, writtenAs: link,
            files: caseVariants(of: Set(candidates), in: files, names: names), folders: caseVariants(of: [resolved], in: folders, names: names)
        ) {
            return .caseMismatch(actualPath: hit)
        }

        // 写成文件夹的不建议新建文稿
        guard !WorkspacePath.isFolderLink(link), resolved.names.allSatisfy(FileTreeCreateRules.isValidItemName),
              let name = DocumentFileNaming.newDocument(linkedAs: resolved.name),
              // 外部文件夹的名字只差大小写的，建在真的那个里
              let written = names.path(closestTo: resolved.container.appending(contentsOf: [name])),
              FileNameCollisionRules.conflictingPath(for: written, in: folders) == nil else { return .missing(suggestedPath: nil) }
        let suggested = written.canonicalizingExistingAncestors(in: folders)
        // 没有这个根文件夹的，建不出来；外部文件夹外面没有地方放。规矩同地址栏（`PathResolver.suggestedNewDocumentPath`）
        let isPlaceKnown = suggested.parent == nil ? !suggested.isExternal : folders.contains(suggested.root)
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

    /// 链接里写的名字是 `name`，还没有这个文件，新建的话叫什么：`2026.12.26`、`版本1.2` 里的不是扩展名，省了的 `.md` 补上。
    /// 图片、PDF 这些系统认得、斟酌又不能编辑的为 nil：建出来的只会是一篇叫这个名字的文字。
    static func newDocument(linkedAs name: String) -> String? {
        let ext = (name as NSString).pathExtension
        if knownTextExtensions.contains(ext.lowercased()) { return name }
        return !ext.isEmpty && UTType(filenameExtension: ext)?.isDynamic == false ? nil : name + ".md"
    }
}

/// 地址栏路径直达解析结果。
public enum PathResolution: Equatable, Sendable {
    case document(WorkspacePath)
    case folder(WorkspacePath)
    case settings(SettingsPlace)
    case notFound
}

/// 地址栏路径直达解析器与模糊文件搜索（纯函数，无 UIKit/文件系统依赖）。
public enum PathResolver {
    /// 可以省掉的扩展名。
    private static let optionalExtensions = [".md", ".markdown"]

    /// 索引里的一批，按列给人看的先后排好；`text` 是写给人看的、小写的，不分大小写地找时用。
    private struct Listing {
        let paths: Set<WorkspacePath>
        let sorted: [(path: WorkspacePath, text: String)]

        init(_ paths: Set<WorkspacePath>, _ names: ExternalFolderNames) {
            self.paths = paths
            sorted = paths.sortedForListing(names).map { ($0, names.shown($0).inner.lowercased()) }
        }
    }

    private static func resolveCandidates(
        _ candidates: [ShownPath], documents: Listing, folders: Listing, names: ExternalFolderNames
    ) -> PathResolution {
        // 1. 精确匹配（含省略 .md / .markdown 扩展名）
        for candidate in candidates {
            let written = [candidate] + optionalExtensions.filter { !candidate.name.hasSuffix($0) }.map(candidate.appendingToName)
            if let path = written.lazy.compactMap(names.path(of:)).first(where: documents.paths.contains) { return .document(path) }
            if let path = names.path(of: candidate), folders.paths.contains(path) { return .folder(path) }
        }

        // 2. 大小写不敏感精确匹配
        for candidate in candidates {
            let text = candidate.inner.lowercased(), texts = [text] + optionalExtensions.filter { !text.hasSuffix($0) }.map { text + $0 }
            if let hit = documents.sorted.first(where: { $0.path.scope == candidate.scope && texts.contains($0.text) }) { return .document(hit.path) }
            if let hit = folders.sorted.first(where: { $0.path.scope == candidate.scope && $0.text == text }) { return .folder(hit.path) }
        }

        return .notFound
    }

    public static func resolve(
        _ raw: String,
        currentDocument: WorkspacePath?,
        lastOpenedFolder: WorkspacePath?,
        roots: [WorkspacePath],
        documents: Set<WorkspacePath>,
        folders: Set<WorkspacePath>,
        names: ExternalFolderNames,
        settings: @autoclosure () -> SettingsMap = SettingsMap()
    ) -> PathResolution {
        func resolve(_ input: AddressInput) -> PathResolution {
            self.resolve(
                input, currentDocument: currentDocument, lastOpenedFolder: lastOpenedFolder, roots: roots,
                documents: documents, folders: folders, names: names, settings: settings()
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
        currentDocument: WorkspacePath?,
        lastOpenedFolder: WorkspacePath?,
        roots: [WorkspacePath],
        documents: Set<WorkspacePath>,
        folders: Set<WorkspacePath>,
        names: ExternalFolderNames,
        settings: @autoclosure () -> SettingsMap
    ) -> PathResolution {
        if input.place == .settings { return settings().place(at: input.path).map(PathResolution.settings) ?? .notFound }
        var cleaned = input.path
        while let rest = cleaned.removing(prefix: "~/") { cleaned = rest }
        while let rest = cleaned.removing(prefix: "./") { cleaned = rest }
        let typed = WorkspacePath.components(of: cleaned).map(String.init)
        guard !typed.isEmpty else { return .notFound }
        func find(under places: [ShownPath], beside: [ShownPath] = [], documents: Listing, folders: Listing) -> PathResolution {
            resolveCandidates(beside + places.map { $0.appending(contentsOf: typed) }, documents: documents, folders: folders, names: names)
        }
        // 写了开头的只在那一处找，没有就是没有
        if case .files(let scope)? = input.place {
            return find(
                under: [ShownPath(scope)] + roots.filter { $0.scope == scope }.map(names.shown),
                documents: Listing(documents.filter { $0.scope == scope }, names), folders: Listing(folders.filter { $0.scope == scope }, names)
            )
        }

        let documents = Listing(documents, names), folders = Listing(folders, names)
        // 1. 先尝试当前文稿相对路径与当前工作区字面路径。名字里真有 `#`、`%20` 的先照原样找，再当链接解开
        if let document = currentDocument {
            let beside = [LinkAddress.relative(typed), typed.joined(separator: "/")].compactMap { ShownPath.resolveLink($0, from: names.shown(document)) }
            let hit = find(under: document.parent == nil ? [] : [names.shown(document.root)], beside: beside, documents: documents, folders: folders)
            if hit != .notFound { return hit }
        }

        // 不写开头的，几处都找（如 `日记/a.md`、`草稿.md`）
        let last = lastOpenedFolder.map(\.root).flatMap { $0.names.isEmpty ? nil : names.shown($0) }
        let direct = find(
            under: [last].compactMap(\.self) + WorkspaceScope.allCases.map { ShownPath($0) } + roots.map(names.shown), documents: documents, folders: folders
        )
        if direct != .notFound { return direct }

        // 2. 跨工作区后缀路径匹配（如在起始页输入 `docs/scope.md`）
        let text = typed.joined(separator: "/").lowercased()
        let endings = ([text] + optionalExtensions.filter { !text.hasSuffix($0) }.map { text + $0 }).map { "/" + $0 }
        if let hit = documents.sorted.first(where: { document in endings.contains(where: document.text.hasSuffix) }) { return .document(hit.path) }
        if let hit = folders.sorted.first(where: { $0.text.hasSuffix("/" + text) }) { return .folder(hit.path) }
        return .notFound
    }

    /// 当用户输入了一个不存在但形态有效的路径时，建议新建并打开的完整路径。写了开头的只建在那一处，那里没有这个根文件夹就不建议；
    /// 设置里不能新建；写得像网址的（`https:`、写错的 `Local:/`）也不建议，名字真是这样的要写上开头。头一级就是列着的根文件夹的
    /// （`Q4:计划/新稿.md`）不是网址。
    public static func suggestedNewDocumentPath(
        from raw: String,
        currentDocument: WorkspacePath?,
        defaultWorkspace: WorkspacePath?,
        roots: [WorkspacePath],
        documents: Set<WorkspacePath>,
        folders: Set<WorkspacePath>,
        names: ExternalFolderNames
    ) -> WorkspacePath? {
        let input = AddressInput(raw)
        var cleaned = input.path
        guard input.place != .settings,
              !cleaned.isEmpty,
              !cleaned.hasPrefix("~/"),
              !cleaned.hasSuffix("/"),
              !cleaned.contains("//")
        else { return nil }
        let looksLikeURL = input.place == nil && WorkspacePath.hasExternalURIScheme(cleaned)

        while let rest = cleaned.removing(prefix: "/") ?? cleaned.removing(prefix: "./") { cleaned = rest }
        var typed = WorkspacePath.components(of: cleaned, omittingEmpty: false).map(String.init)
        guard !typed.isEmpty, typed.allSatisfy(FileTreeCreateRules.isValidItemName) else { return nil }
        let hasExtension = optionalExtensions.contains(where: cleaned.lowercased().hasSuffix)
        guard input.place != nil || typed.count > 1 || hasExtension else { return nil }

        // 打的头一级是哪个根文件夹。没写开头的几处依次找，先后同文件面板
        let scopes = if case .files(let scope)? = input.place { [scope] } else { WorkspaceScope.allCases }
        let root = typed.count == 1 ? nil : scopes.lazy.compactMap { scope in
            names.path(closestTo: ShownPath(scope, [typed[0]])).flatMap { FileNameCollisionRules.conflictingPath(for: $0, in: roots) }
        }.first
        guard root != nil || !looksLikeURL else { return nil }

        guard resolve(
            raw, currentDocument: currentDocument, lastOpenedFolder: nil, roots: roots, documents: documents, folders: folders, names: names
        ) == .notFound else { return nil }

        if !hasExtension { typed[typed.count - 1] += ".md" }
        let candidate: WorkspacePath
        if let root {
            candidate = root.appending(contentsOf: typed.dropFirst())
        } else if case .files(let scope)? = input.place {
            // 直接放在根目录下。外部文件夹外面没有地方放；iCloud 用不了时也不建议
            guard typed.count == 1, scope == .local || scope == .iCloud && roots.contains(where: \.isInICloud) else { return nil }
            candidate = WorkspacePath(scope, typed)
        } else if let document = currentDocument {
            // 当前文稿散在根目录里的，建在它旁边；别的建在它的根文件夹里
            candidate = (document.parent == nil ? document.container : document.root).appending(contentsOf: typed)
        } else {
            guard let defaultWorkspace else { return nil }
            candidate = defaultWorkspace.appending(contentsOf: typed)
        }

        return candidate.canonicalizingExistingAncestors(in: folders)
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
