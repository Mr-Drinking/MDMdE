// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// iCloud 云盘同步相关的纯逻辑规则（无 UIKit 依赖，配单元测试，AGENTS.md 第 1 条）：
//   · 云端未下载占位符（`.文件名.icloud`）的解析、还原与反向构造；
//   · 单个条目的云端同步状态与下载触发判断；
//   · 平铺 iCloud 容器工作区下，逻辑路径与跨设备规范相对路径的双向映射与收藏合并；
//   · 跨设备同步的通用偏好载荷编解码（容错兼容）；
//   · iCloud 与 Git 互斥判定规则（docs/scope.md、ADR-005）。

import Foundation

/// iCloud 未下载占位符文件名（`.文件名.icloud`）解析与构造工具。
public enum ICloudPlaceholder {
    public static let suffix = ".icloud"

    /// 若 `name` 是合法的非隐藏文件 iCloud 占位符（形如 `.笔记.md.icloud`），返回真实文件名（`笔记.md`）；否则返回 nil。
    /// 隐藏文件的占位符（形如 `..DS_Store.icloud`）、裸 `.icloud` 及非法文件名一律返回 nil。
    public static func realFileName(fromPlaceholderName name: String) -> String? {
        guard name.hasPrefix("."),
              name.hasSuffix(suffix),
              name.count > 1 + suffix.count
        else { return nil }

        let start = name.index(after: name.startIndex)
        let end = name.index(name.endIndex, offsetBy: -suffix.count)
        let inner = String(name[start..<end])
        guard !inner.isEmpty,
              !inner.hasPrefix("."),
              !inner.contains("/"),
              !inner.contains("\0")
        else { return nil }
        return inner
    }

    /// 根据真实文件名构造对应的 iCloud 占位符文件名（如 `笔记.md` → `.笔记.md.icloud`）。
    public static func placeholderName(forRealFileName realName: String) -> String {
        ".\(realName)\(suffix)"
    }

    /// 把磁盘上的占位符 URL 还原为同目录下的逻辑真实 URL；若本来就不是占位符则原样返回。
    public static func logicalURL(fromDiskURL url: URL) -> URL {
        guard let realName = realFileName(fromPlaceholderName: url.lastPathComponent) else {
            return url
        }
        return url.deletingLastPathComponent().appendingPathComponent(realName)
    }

    /// 根据真实文件 URL 构造同目录下的占位符 URL。
    public static func placeholderURL(forRealURL url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(placeholderName(forRealFileName: url.lastPathComponent))
    }
}

/// 单个 iCloud 文件或文件夹的同步状态。
public enum ICloudItemSyncStatus: String, Equatable, Hashable, Sendable {
    /// 本地已是云端已知最新版本（或普通本地文件）。
    case current
    /// 仅存于云端，尚未下载到本地。
    case notDownloaded
    /// 正在从 iCloud 下载。
    case downloading
    /// 本地已有旧副本，云端存在更新版本（对应 `downloaded` 但非 `current`）。
    case outdated
    /// 本地改动正在上传至 iCloud。
    case uploading
    /// 存在未解决的 iCloud 冲突版本。
    case hasConflict
    /// 上传或下载出错。
    case error

    /// 是否需要调用 `startDownloadingUbiquitousItem` 触发或刷新下载。
    public var needsDownload: Bool {
        self == .notDownloaded || self == .outdated
    }

    /// 本地是否尚无可用文件内容（需要等待下载完成后才能读取）。
    public var isCloudOnly: Bool {
        self == .notDownloaded
    }

    /// 合并磁盘属性与实时元数据查询给出的两个状态，保留更紧急/明确的提示。
    public static func merged(_ lhs: ICloudItemSyncStatus, _ rhs: ICloudItemSyncStatus) -> ICloudItemSyncStatus {
        lhs.priority >= rhs.priority ? lhs : rhs
    }

    private var priority: Int {
        switch self {
        case .current: 0
        case .uploading: 1
        case .outdated: 2
        case .notDownloaded: 3
        case .downloading: 4
        case .error: 5
        case .hasConflict: 6
        }
    }
}

/// 专属 iCloud 容器中单个平铺根工作区在本机上的显示名与容器内真实相对根的对应关系。
public struct ICloudRootMapping: Equatable, Hashable, Sendable {
    /// 本机文件树里分配的顶层逻辑名称（与本机同名文件夹冲突时可能带序号，如 `笔记 2`）。
    public let workspaceName: String
    /// 容器 `Documents/` 下的真实顶级目录名（如 `笔记`）；容器根目录散文件虚拟组为 `nil`。
    public let relativeRoot: String?

    public init(workspaceName: String, relativeRoot: String?) {
        self.workspaceName = workspaceName
        self.relativeRoot = relativeRoot
    }
}

/// 平铺 iCloud 容器工作区下，跨设备收藏路径的规范化编解码与合并规则。
///
/// 在平铺模式下，容器里的顶级文件夹 `Documents/笔记` 在设备 A（本机也有 `笔记`）上逻辑名是 `笔记 2`，
/// 在设备 B 上逻辑名是 `笔记`。跨设备同步收藏时统一存储容器 `Documents/` 下的规范相对路径
/// （如 `笔记/日记.md`、顶级散文件 `草稿.md`），到达各设备后再按该设备的平铺映射还原为逻辑路径。
public enum ICloudFavoriteCodec {
    /// 把本机逻辑路径转为 iCloud 容器规范相对路径；不属于专属容器的路径（本机、外部书签）返回 nil。
    public static func canonicalPath(forLogicalPath logicalPath: String, roots: [ICloudRootMapping]) -> String? {
        let wsName = WorkspacePath.workspace(of: logicalPath)
        guard !wsName.isEmpty,
              let root = roots.first(where: { $0.workspaceName == wsName })
        else { return nil }

        let rel = WorkspacePath.relative(logicalPath)
        if let containerFolder = root.relativeRoot {
            return rel.isEmpty ? containerFolder : "\(containerFolder)/\(rel)"
        } else {
            // 散文件虚拟组本身不是磁盘上的可收藏文件夹；它下面的直接文件在容器根下即相对路径本身。
            guard !rel.isEmpty else { return nil }
            return rel
        }
    }

    /// 把云端规范相对路径还原为本机当前文件树里的逻辑路径；若对应顶层目录在本机尚未出现则返回 nil。
    public static func logicalPath(forCanonicalPath canonicalPath: String, roots: [ICloudRootMapping]) -> String? {
        let trimmed = canonicalPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "/").map(String.init)
        guard let first = parts.first else { return nil }

        // 先匹配容器内的顶级文件夹
        if let folderRoot = roots.first(where: {
            guard let relRoot = $0.relativeRoot else { return false }
            return FileNameCollisionRules.equalsCaseInsensitively(relRoot, first)
        }) {
            if parts.count == 1 {
                return folderRoot.workspaceName
            }
            return "\(folderRoot.workspaceName)/\(parts.dropFirst().joined(separator: "/"))"
        }

        // 单段路径匹配容器根目录散文件虚拟组
        if parts.count == 1, let looseRoot = roots.first(where: { $0.relativeRoot == nil }) {
            return "\(looseRoot.workspaceName)/\(first)"
        }
        return nil
    }

    /// 提取当前收藏列表中属于 iCloud 专属容器的规范相对路径（去重保序），供写入 KVS。
    public static func extractCanonicalFavorites(
        from localFavorites: [String],
        roots: [ICloudRootMapping]
    ) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for path in localFavorites {
            guard let canonical = canonicalPath(forLogicalPath: path, roots: roots) else { continue }
            if seen.insert(canonical).inserted {
                result.append(canonical)
            }
        }
        return result
    }

    /// 将云端权威的 iCloud 容器收藏合并进本机收藏列表：
    ///   · iCloud 容器尚未完成异步加载时原样保留本地列表，避免误删；
    ///   · 保留所有非专属容器（本机/外部书签）的本地收藏及其相对顺序；
    ///   · 专属容器内的收藏以云端 `remoteCanonicalFavorites` 为准映射回本机逻辑路径（仅保留当前仍存在或允许保留的项）。
    public static func mergeFavorites(
        localFavorites: [String],
        remoteCanonicalFavorites: [String],
        roots: [ICloudRootMapping],
        isPendingICloudLoad: Bool,
        isExistingLocalPath: (String) -> Bool
    ) -> [String] {
        guard !isPendingICloudLoad else { return localFavorites }

        let rootNames = Set(roots.map(\.workspaceName))
        let nonContainerLocals = localFavorites.filter { path in
            !rootNames.contains(WorkspacePath.workspace(of: path))
        }

        var merged: [String] = []
        var seen: Set<String> = []

        // 云端容器收藏映射回本机逻辑路径
        for canonical in remoteCanonicalFavorites {
            guard let mapped = logicalPath(forCanonicalPath: canonical, roots: roots),
                  isExistingLocalPath(mapped)
            else { continue }
            if seen.insert(mapped).inserted {
                merged.append(mapped)
            }
        }

        // 追加本机与其他外部工作区的收藏
        for path in nonContainerLocals {
            if seen.insert(path).inserted {
                merged.append(path)
            }
        }
        return merged
    }
}

/// 通过 `NSUbiquitousKeyValueStore` 跨设备同步的通用偏好设置（不含设备专属书签、标签页和窗口布局）。
public struct SyncedPreferencesPayload: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var showsLineNumbers: Bool
    public var lineHeightMultiple: Double
    public var fontSizeOffset: Double
    public var maxLineWidth: Double
    public var usesOLEDBlack: Bool
    public var themeRaw: String
    public var previewModeRaw: String
    public var navBehaviorRaw: String
    public var fileTreeOpenBehaviorRaw: String
    public var opensFileLinksInNewTab: Bool
    public var alwaysShowTabStripOnWide: Bool
    public var imagePasteFormatRaw: String

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        showsLineNumbers: Bool = false,
        lineHeightMultiple: Double = SemanticStyle().lineHeightMultiple,
        fontSizeOffset: Double = 0,
        maxLineWidth: Double = 700,
        usesOLEDBlack: Bool = false,
        themeRaw: String = "system",
        previewModeRaw: String = "auto",
        navBehaviorRaw: String = "parentPath",
        fileTreeOpenBehaviorRaw: String = "newTab",
        opensFileLinksInNewTab: Bool = true,
        alwaysShowTabStripOnWide: Bool = false,
        imagePasteFormatRaw: String = "original"
    ) {
        self.schemaVersion = schemaVersion
        self.showsLineNumbers = showsLineNumbers
        self.lineHeightMultiple = lineHeightMultiple
        self.fontSizeOffset = fontSizeOffset
        self.maxLineWidth = maxLineWidth
        self.usesOLEDBlack = usesOLEDBlack
        self.themeRaw = themeRaw
        self.previewModeRaw = previewModeRaw
        self.navBehaviorRaw = navBehaviorRaw
        self.fileTreeOpenBehaviorRaw = fileTreeOpenBehaviorRaw
        self.opensFileLinksInNewTab = opensFileLinksInNewTab
        self.alwaysShowTabStripOnWide = alwaysShowTabStripOnWide
        self.imagePasteFormatRaw = imagePasteFormatRaw
    }

    public init(from decoder: Decoder) throws {
        let defaults = SyncedPreferencesPayload()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? Self.currentSchemaVersion
        showsLineNumbers = (try? c.decode(Bool.self, forKey: .showsLineNumbers)) ?? defaults.showsLineNumbers
        let rawLineHeight = (try? c.decode(Double.self, forKey: .lineHeightMultiple)) ?? defaults.lineHeightMultiple
        lineHeightMultiple = SemanticStyle.lineHeightChoices.contains(rawLineHeight) ? rawLineHeight : defaults.lineHeightMultiple
        let rawOffset = (try? c.decode(Double.self, forKey: .fontSizeOffset)) ?? defaults.fontSizeOffset
        fontSizeOffset = min(8, max(-4, rawOffset.rounded()))
        let rawMaxWidth = (try? c.decode(Double.self, forKey: .maxLineWidth)) ?? defaults.maxLineWidth
        maxLineWidth = [600.0, 700.0, 820.0, 2000.0].contains(rawMaxWidth) ? rawMaxWidth : defaults.maxLineWidth
        usesOLEDBlack = (try? c.decode(Bool.self, forKey: .usesOLEDBlack)) ?? defaults.usesOLEDBlack
        themeRaw = (try? c.decode(String.self, forKey: .themeRaw)) ?? defaults.themeRaw
        previewModeRaw = (try? c.decode(String.self, forKey: .previewModeRaw)) ?? defaults.previewModeRaw
        navBehaviorRaw = (try? c.decode(String.self, forKey: .navBehaviorRaw)) ?? defaults.navBehaviorRaw
        fileTreeOpenBehaviorRaw = (try? c.decode(String.self, forKey: .fileTreeOpenBehaviorRaw)) ?? defaults.fileTreeOpenBehaviorRaw
        opensFileLinksInNewTab = (try? c.decode(Bool.self, forKey: .opensFileLinksInNewTab)) ?? defaults.opensFileLinksInNewTab
        alwaysShowTabStripOnWide = (try? c.decode(Bool.self, forKey: .alwaysShowTabStripOnWide)) ?? defaults.alwaysShowTabStripOnWide
        imagePasteFormatRaw = (try? c.decode(String.self, forKey: .imagePasteFormatRaw)) ?? defaults.imagePasteFormatRaw
    }

    public func encodedData() -> Data? {
        try? JSONEncoder().encode(self)
    }

    public static func decode(from data: Data) -> SyncedPreferencesPayload? {
        try? JSONDecoder().decode(SyncedPreferencesPayload.self, from: data)
    }
}

/// iCloud 工作区规则（与 Git 互斥、路径归属分类）。
public enum ICloudWorkspaceRules {
    /// 当工作区位于 iCloud 且同时包含 `.git` 时，按约定视为 iCloud 工作区并禁止在此提供 Git，防止同步产生冲突副本损坏 `.git`。
    public static func isGitInsideICloud(hasGitDirectory: Bool, isInICloud: Bool) -> Bool {
        hasGitDirectory && isInICloud
    }

    /// 判断目录路径是否位于系统 iCloud 云盘路径（Mobile Documents）内。
    public static func isMobileDocumentsPath(_ path: String) -> Bool {
        path.contains("/Mobile Documents/") || path.hasSuffix("/Mobile Documents")
    }
}
