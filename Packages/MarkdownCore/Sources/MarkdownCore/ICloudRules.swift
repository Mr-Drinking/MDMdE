// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// iCloud 云盘同步相关的纯逻辑规则（无 UIKit 依赖，配单元测试，AGENTS.md 第 1 条）：
//   · 云端未下载占位符（`.文件名.icloud`）的解析、还原与反向构造；
//   · 单个条目的云端同步状态与下载触发判断；
//   · 平铺 iCloud 容器工作区下，逻辑路径与跨设备规范相对路径的双向映射；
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

    /// 是否需要或允许通过 `startDownloadingUbiquitousItem` 触发/重试下载。
    public var needsDownload: Bool {
        self == .notDownloaded || self == .outdated || self == .error
    }

    /// 仅从展示状态判断本地是否无可用文件内容；精确判断请使用 `ICloudItemAvailability.isMissingLocalContent`。
    public var isCloudOnly: Bool {
        self == .notDownloaded
    }

    /// 合并磁盘属性与实时元数据查询给出的两个状态，保留更紧急/明确的提示。
    public static func merged(_ lhs: ICloudItemSyncStatus, _ rhs: ICloudItemSyncStatus) -> ICloudItemSyncStatus {
        lhs.priority >= rhs.priority ? lhs : rhs
    }

    /// 汇总文件夹内全部子文件的同步状态（供文件树文件夹行展示云端徽标）。
    public static func folderSummary<S: Sequence>(of childStatuses: S) -> ICloudItemSyncStatus where S.Element == ICloudItemSyncStatus {
        childStatuses.reduce(.current, merged)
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

/// iCloud 文件在本地的下载阶段（对应系统 `URLUbiquitousItemDownloadingStatus` / `NSMetadataUbiquitousItemDownloadingStatusKey`）。
public enum ICloudDownloadStage: Equatable, Hashable, Sendable {
    /// 非 iCloud 文件，或系统未提供下载阶段。
    case unknown
    /// 仅存于云端，本地没有文件内容（`.notDownloaded`）。
    case notDownloaded
    /// 本地已有旧副本，云端存在更新版本（`.downloaded`）。
    case downloaded
    /// 本地已是云端已知最新版本（`.current`）。
    case current
}

/// 单个 iCloud 条目的精确同步状态与本地内容可用性。
/// 将界面展示徽标（`syncStatus`）与本地是否缺失实体内容（`isMissingLocalContent`）分开，
/// 避免 File Provider dataless 文件在下载中或残留上次下载错误时被误判为本地可读。
public struct ICloudItemAvailability: Equatable, Hashable, Sendable {
    public let syncStatus: ICloudItemSyncStatus
    /// 本地尚无可读内容（`.icloud` 占位符存在、真实文件不存在，或 `downloadStage == .notDownloaded`）。
    public let isMissingLocalContent: Bool
    /// 是否允许用户发起或重试「立即下载」（未下载、云端有更新或上次下载出错，且当前不在正常下载中）。
    public let canRequestDownload: Bool
    /// 下载进度（0...1），仅在正在下载且系统上报有效百分比时非 nil。
    public let downloadProgress: Double?

    public init(
        syncStatus: ICloudItemSyncStatus,
        isMissingLocalContent: Bool,
        canRequestDownload: Bool,
        downloadProgress: Double? = nil
    ) {
        self.syncStatus = syncStatus
        self.isMissingLocalContent = isMissingLocalContent
        self.canRequestDownload = canRequestDownload
        self.downloadProgress = downloadProgress
    }

    public static let localCurrent = ICloudItemAvailability(
        syncStatus: .current,
        isMissingLocalContent: false,
        canRequestDownload: false,
        downloadProgress: nil
    )

    /// 从底层磁盘/元数据字段推导展示徽标与本地可用性。
    public static func evaluate(
        realFileExists: Bool,
        placeholderExists: Bool,
        downloadStage: ICloudDownloadStage,
        isDownloading: Bool,
        hasDownloadingError: Bool,
        isUploading: Bool,
        hasUploadingError: Bool,
        hasUnresolvedConflicts: Bool,
        percentDownloaded: Double? = nil
    ) -> ICloudItemAvailability {
        let isMissingLocalContent = placeholderExists || !realFileExists || downloadStage == .notDownloaded

        let syncStatus: ICloudItemSyncStatus
        if hasUnresolvedConflicts {
            syncStatus = .hasConflict
        } else if isDownloading {
            // 正在下载优先于旧的下载出错标记，避免重试下载期间仍一直显示红色错误图标
            syncStatus = .downloading
        } else if hasDownloadingError || hasUploadingError {
            syncStatus = .error
        } else if isMissingLocalContent {
            syncStatus = .notDownloaded
        } else if downloadStage == .downloaded {
            syncStatus = .outdated
        } else if isUploading {
            syncStatus = .uploading
        } else {
            syncStatus = .current
        }

        let canRequestDownload: Bool
        if isDownloading {
            canRequestDownload = false
        } else {
            canRequestDownload = isMissingLocalContent || downloadStage == .downloaded || hasDownloadingError
        }

        let normalizedProgress: Double?
        if syncStatus == .downloading,
           let percentDownloaded,
           percentDownloaded.isFinite,
           percentDownloaded > 0,
           percentDownloaded < 100
        {
            normalizedProgress = percentDownloaded / 100.0
        } else {
            normalizedProgress = nil
        }

        return ICloudItemAvailability(
            syncStatus: syncStatus,
            isMissingLocalContent: isMissingLocalContent,
            canRequestDownload: canRequestDownload,
            downloadProgress: normalizedProgress
        )
    }

    /// 合并磁盘扫描与实时 `NSMetadataQuery` 给出的两条可用性记录。
    public static func merged(_ disk: ICloudItemAvailability, _ metadata: ICloudItemAvailability) -> ICloudItemAvailability {
        // 与 evaluate 一致：实时元数据明确正在下载时，除非存在冲突，否则压过陈旧的磁盘 `.error` 标记，
        // 保留下载进度并防止菜单仍误判为可重复触发下载
        let mergedStatus: ICloudItemSyncStatus
        if metadata.syncStatus == .downloading && disk.syncStatus != .hasConflict {
            mergedStatus = .downloading
        } else {
            mergedStatus = ICloudItemSyncStatus.merged(disk.syncStatus, metadata.syncStatus)
        }
        let missingLocal = disk.isMissingLocalContent || metadata.isMissingLocalContent
        let canDownload: Bool
        if mergedStatus == .downloading {
            canDownload = false
        } else {
            // 不再凭 `mergedStatus.needsDownload` 放行，避免纯上传失败（`hasUploadingError`）被误判成可「立即下载」
            canDownload = disk.canRequestDownload || metadata.canRequestDownload
        }
        let progress: Double? = mergedStatus == .downloading
            ? (metadata.downloadProgress ?? disk.downloadProgress)
            : nil
        return ICloudItemAvailability(
            syncStatus: mergedStatus,
            isMissingLocalContent: missingLocal,
            canRequestDownload: canDownload,
            downloadProgress: progress
        )
    }
}

/// 轮询 iCloud 按需下载状态时，过滤重试启动前尚未被系统清除的陈旧 `ubiquitousItemDownloadingError`。
public enum ICloudPollingErrorFilter {
    /// 当系统正在下载，或在宽限期内仍只读到启动前完全相同的残留错误时，暂不判败。
    public static func shouldIgnoreError(
        currentErrorSignature: String,
        initialErrorSignature: String?,
        isDownloading: Bool,
        elapsedSinceStart: TimeInterval,
        gracePeriod: TimeInterval = 2.0
    ) -> Bool {
        if isDownloading {
            return true
        }
        guard let initialErrorSignature, currentErrorSignature == initialErrorSignature else {
            return false
        }
        return elapsedSinceStart < gracePeriod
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

/// 平铺 iCloud 容器工作区下，收藏的逻辑路径与容器规范相对路径之间的换算。
///
/// 在平铺模式下，容器里的顶级文件夹 `Documents/笔记` 在设备 A（本机也有 `笔记`）上逻辑名是 `笔记 2`，
/// 在设备 B 上逻辑名是 `笔记`。收藏的 iCloud 条目存容器 `Documents/` 下的规范相对路径
/// （如 `笔记/日记.md`、顶级散文件 `草稿.md`），显示时再按这台设备的平铺映射还原为逻辑路径（`FavoriteEntries`）。
///
/// 收藏不因为找不到目标而去掉（修复重构计划 3E-6 第 4 件）：这台设备上还没有那个文件（还没同步下来，或者已经在别处删掉）
/// 的条目也换算成逻辑路径放进列表，起始页上显示成灰色，由用户自己移除。所以两个方向的换算都不看这台设备上有没有那个顶级文件夹。
public enum ICloudFavoriteCodec {
    /// 把本机逻辑路径转为 iCloud 容器规范相对路径；不属于专属容器的路径（本机、外部书签）返回 nil。
    /// 顶级文件夹在映射表里就按表换算（本机的名字可能带序号）；不在表里的 `iCloud:` 路径（文件夹还没同步下来、
    /// iCloud 用不了）直接去掉前缀，和它同步下来以后的逻辑名对得上。
    public static func canonicalPath(forLogicalPath logicalPath: String, roots: [ICloudRootMapping]) -> String? {
        let wsName = WorkspacePath.workspace(of: logicalPath)
        guard !wsName.isEmpty else { return nil }
        if let root = roots.first(where: { $0.workspaceName == wsName }) {
            let rel = WorkspacePath.relative(logicalPath)
            if let containerFolder = root.relativeRoot {
                return rel.isEmpty ? containerFolder : "\(containerFolder)/\(rel)"
            } else {
                // 兼容历史虚拟根组：组本身不可收藏，组下文件直接取相对名
                guard !rel.isEmpty else { return nil }
                return rel
            }
        }
        // 容器根目录的散文件（如 `iCloud:草稿.md`），或者顶级文件夹不在映射表里：直接剥去 `iCloud:` 即为规范相对路径
        if WorkspacePath.isICloudContainerPath(logicalPath) {
            let stripped = WorkspacePath.stripScopePrefix(logicalPath)
            guard !stripped.isEmpty else { return nil }
            return stripped
        }
        return nil
    }

    /// 把云端规范相对路径还原为本机的逻辑路径。顶级文件夹在映射表里就按表换算（不区分大小写地认文件夹名，用本机的写法）；
    /// 不在表里（这台设备上还没有它）就按它同步下来以后会有的逻辑名 `iCloud:<文件夹名>` 换算。
    /// 空的、带 `.`、`..` 或冒号的路径返回 nil。
    public static func logicalPath(forCanonicalPath canonicalPath: String, roots: [ICloudRootMapping]) -> String? {
        let trimmed = canonicalPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "/").map(String.init)
        guard let first = parts.first,
              parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.contains(":") })
        else { return nil }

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

        // 单段路径：兼容旧版散文件虚拟组映射；平铺模式下直接还原为 `iCloud:<文件名>`
        if parts.count == 1 {
            if let looseRoot = roots.first(where: { $0.relativeRoot == nil }) {
                return "\(looseRoot.workspaceName)/\(first)"
            }
            return WorkspacePath.iCloudLogicalRoot(forFolderName: first)
        }
        // 顶级文件夹这台设备上还没有：按它同步下来以后的逻辑名换算
        return "\(WorkspacePath.iCloudLogicalRoot(forFolderName: first))/\(parts.dropFirst().joined(separator: "/"))"
    }

    // R1 施工中暂留：App 还在用旧的整份收藏记录，切到条目以后删掉下面三个函数。

    /// 提取当前收藏列表中属于 iCloud 专属容器的规范相对路径（去重保序），供写入 KVS。
    /// 这台设备上还没有那个文件的收藏（还没同步下来、已经在别处删掉）也在列表里，照样换算、带上。
    public static func extractCanonicalFavorites(from localFavorites: [String], roots: [ICloudRootMapping]) -> [String] {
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

    /// iCloud 用不了的时候（容器接不上，映射表是空的），把这台设备上对 iCloud 收藏的一次改动套到云端此刻的记录上，
    /// 交回要写上去的记录（修复重构计划 3E-6 补，作者 2026-12-17 定）。
    ///
    /// 用不了的时候本机列表里的 iCloud 收藏不和云端记录并（`mergeFavorites` 只在容器接好以后做），别的设备这期间收藏的、
    /// 取消收藏的都只在云端记录里，整份换成本机的列表会把它们盖掉。所以只动从 `previousLocalFavorites` 到 `localFavorites`
    /// 这一次改了的那几条：
    ///   · 本机列表里去掉了的（用户移除）从云端记录里去掉。大小写不一样的也算同一条：iCloud 按不区分大小写判重，
    ///     合并时也是不区分大小写地认本机的文件，本机列表里的那一条可能已经换成了本机文件的写法；
    ///   · 本机列表里新加的（用户收藏）插到云端记录最前面（和新收藏置顶一致），云端记录里已经有的（不区分大小写）不重复加；
    ///   · 云端记录里别的条目和它们的先后都不动。本机工作区、外部文件夹的收藏不在云端记录里，只改了它们不算改动。
    /// 换算和平时推云端一样（`canonicalPath(forLogicalPath:roots:)`：不在映射表里的 `iCloud:` 路径去掉前缀）。
    /// 云端记录不用改时交回 nil；云端还没有记录、套完也是空的，同样交回 nil（不写空数组）。
    public static func canonicalFavorites(
        applyingLocalChangesFrom previousLocalFavorites: [String],
        to localFavorites: [String],
        onto remoteCanonicalFavorites: [String]?,
        roots: [ICloudRootMapping]
    ) -> [String]? {
        let before = extractCanonicalFavorites(from: previousLocalFavorites, roots: roots)
        let after = extractCanonicalFavorites(from: localFavorites, roots: roots)
        let removed = before.filter { !after.contains($0) }
        let added = after.filter { !before.contains($0) }
        guard !removed.isEmpty || !added.isEmpty else { return nil }

        let current = remoteCanonicalFavorites ?? []
        let isSameEntry = FileNameCollisionRules.equalsCaseInsensitively
        var updated = current.filter { entry in !removed.contains { isSameEntry($0, entry) } }
        let inserted = added.filter { entry in !updated.contains { isSameEntry($0, entry) } }
        updated.insert(contentsOf: inserted, at: 0)
        return updated == current ? nil : updated
    }

    /// 把云端的收藏记录并进本机的收藏列表，云端记录是 iCloud 收藏的准：
    ///   · iCloud 容器还在连接时原样交回本机的列表；
    ///   · 本机的收藏（本机工作区、外部文件夹）都留着；iCloud 收藏只留云端记录里还有的（别的设备上取消了收藏、
    ///     在 App 里删掉了，这里跟着去掉），都按本机原来的先后；
    ///   · 云端记录里有、本机列表里没有的插到最前面（和本机新收藏的置顶一致），这台设备上有没有那个文件都一样；
    ///   · 这台设备上已经有那个文件、只是大小写和云端的写法不一样时，用本机的写法（`resolveExistingLocalPath`，
    ///     不区分大小写地在文件索引里找）。文件还没到时只能按云端的写法换算，到了以后再并一次就换成本机的写法。
    public static func mergeFavorites(
        localFavorites: [String],
        remoteCanonicalFavorites: [String],
        roots: [ICloudRootMapping],
        isPendingICloudLoad: Bool,
        resolveExistingLocalPath: (String) -> String? = { _ in nil }
    ) -> [String] {
        guard !isPendingICloudLoad else { return localFavorites }

        let rootNames = Set(roots.map(\.workspaceName))
        var remotePaths: [String] = []
        var remoteSet: Set<String> = []
        for canonical in remoteCanonicalFavorites {
            let trimmed = canonical.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmed.isEmpty, let mapped = logicalPath(forCanonicalPath: trimmed, roots: roots) else { continue }
            let path = resolveExistingLocalPath(mapped) ?? mapped
            if remoteSet.insert(path).inserted {
                remotePaths.append(path)
            }
        }

        var merged: [String] = []
        var seen: Set<String> = []
        // 1. 按本机现有顺序留下本机的收藏和云端记录里还有的 iCloud 收藏，不打乱用户排序
        for path in localFavorites {
            let isContainerItem = rootNames.contains(WorkspacePath.workspace(of: path))
                || WorkspacePath.isICloudContainerPath(path)
            if isContainerItem, !remoteSet.contains(path) { continue }
            if seen.insert(path).inserted {
                merged.append(path)
            }
        }
        // 2. 本机列表里还没有的云端收藏插到前面
        merged.insert(contentsOf: remotePaths.filter { !seen.contains($0) }, at: 0)
        return merged
    }
}

/// 偏好设置同步的设备类别桶（作者定，2026-12-14）：iPhone 设置只与 iPhone 同步，iPad 设置只与 iPad 同步。
public enum SyncDeviceFamily: String, CaseIterable, Equatable, Hashable, Sendable {
    case phone
    case pad
}

/// 跨设备同步的单个偏好字段（逐字段独立写入 KVS，避免两台设备改不同设置互相覆盖）。
public enum SyncedPreferenceField: String, CaseIterable, Equatable, Hashable, Sendable {
    case showsLineNumbers
    case lineHeightMultiple
    case fontSizeOffset
    case maxLineWidth
    case usesOLEDBlack
    case themeRaw
    case previewModeRaw
    case navBehaviorRaw
    case fileTreeOpenBehaviorRaw
    case opensFileLinksInNewTab
    case alwaysShowTabStripOnWide
    case imagePasteFormatRaw
    case defaultCreateLocationRaw
    case copyPathStyleRaw

    /// 按设备类别隔离的 KVS 键名（长度均远小于 64 字节上限）。
    public func kvsKey(for family: SyncDeviceFamily) -> String {
        "mdmde_p_\(family.rawValue)_\(rawValue)"
    }
}

/// 单个同步偏好字段的类型安全值（用于 Swift 6 严格并发隔离下的 KVS 读写与差分）。
public enum SyncedPreferenceValue: Equatable, Codable, Sendable {
    case bool(Bool)
    case double(Double)
    case string(String)
}

/// 通过 `NSUbiquitousKeyValueStore` 同类设备间同步的通用偏好设置（不含设备专属书签、标签页和窗口布局）。
public struct SyncedPreferencesPayload: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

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
    public var defaultCreateLocationRaw: String
    public var copyPathStyleRaw: String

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
        imagePasteFormatRaw: String = "original",
        defaultCreateLocationRaw: String = "local",
        copyPathStyleRaw: String = "relative"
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
        self.defaultCreateLocationRaw = defaultCreateLocationRaw
        self.copyPathStyleRaw = copyPathStyleRaw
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
        let rawTheme = (try? c.decode(String.self, forKey: .themeRaw)) ?? defaults.themeRaw
        themeRaw = Self.canonicalThemeRaw(rawTheme) ?? defaults.themeRaw
        let rawPreviewMode = (try? c.decode(String.self, forKey: .previewModeRaw)) ?? defaults.previewModeRaw
        previewModeRaw = Self.canonicalPreviewModeRaw(rawPreviewMode) ?? defaults.previewModeRaw
        let rawNavBehavior = (try? c.decode(String.self, forKey: .navBehaviorRaw)) ?? defaults.navBehaviorRaw
        navBehaviorRaw = Self.canonicalNavBehaviorRaw(rawNavBehavior) ?? defaults.navBehaviorRaw
        let rawFileTreeOpen = (try? c.decode(String.self, forKey: .fileTreeOpenBehaviorRaw)) ?? defaults.fileTreeOpenBehaviorRaw
        fileTreeOpenBehaviorRaw = Self.canonicalFileTreeOpenBehaviorRaw(rawFileTreeOpen) ?? defaults.fileTreeOpenBehaviorRaw
        opensFileLinksInNewTab = (try? c.decode(Bool.self, forKey: .opensFileLinksInNewTab)) ?? defaults.opensFileLinksInNewTab
        alwaysShowTabStripOnWide = (try? c.decode(Bool.self, forKey: .alwaysShowTabStripOnWide)) ?? defaults.alwaysShowTabStripOnWide
        let rawImageFormat = (try? c.decode(String.self, forKey: .imagePasteFormatRaw)) ?? defaults.imagePasteFormatRaw
        imagePasteFormatRaw = Self.canonicalImagePasteFormatRaw(rawImageFormat) ?? defaults.imagePasteFormatRaw
        let rawDefaultCreate = (try? c.decode(String.self, forKey: .defaultCreateLocationRaw)) ?? defaults.defaultCreateLocationRaw
        defaultCreateLocationRaw = DefaultCreateLocation(fromStored: rawDefaultCreate).rawValue
        let rawCopyPathStyle = (try? c.decode(String.self, forKey: .copyPathStyleRaw)) ?? defaults.copyPathStyleRaw
        copyPathStyleRaw = CopyPathStyle(fromStored: rawCopyPathStyle).rawValue
    }

    public func value(for field: SyncedPreferenceField) -> SyncedPreferenceValue {
        switch field {
        case .showsLineNumbers: .bool(showsLineNumbers)
        case .lineHeightMultiple: .double(lineHeightMultiple)
        case .fontSizeOffset: .double(fontSizeOffset)
        case .maxLineWidth: .double(maxLineWidth)
        case .usesOLEDBlack: .bool(usesOLEDBlack)
        case .themeRaw: .string(themeRaw)
        case .previewModeRaw: .string(previewModeRaw)
        case .navBehaviorRaw: .string(navBehaviorRaw)
        case .fileTreeOpenBehaviorRaw: .string(fileTreeOpenBehaviorRaw)
        case .opensFileLinksInNewTab: .bool(opensFileLinksInNewTab)
        case .alwaysShowTabStripOnWide: .bool(alwaysShowTabStripOnWide)
        case .imagePasteFormatRaw: .string(imagePasteFormatRaw)
        case .defaultCreateLocationRaw: .string(defaultCreateLocationRaw)
        case .copyPathStyleRaw: .string(copyPathStyleRaw)
        }
    }

    /// 把从 KVS 读到的部分字段安全合入当前本机偏好（越界数值与未知未来枚举均忽略，避免旧版 App 污染基线并覆写新版 KVS 键）。
    public func applying(_ overrides: [SyncedPreferenceField: SyncedPreferenceValue]) -> SyncedPreferencesPayload {
        var copy = self
        for (field, raw) in overrides {
            guard let value = Self.normalizedValue(raw, for: field) else { continue }
            switch (field, value) {
            case (.showsLineNumbers, .bool(let v)): copy.showsLineNumbers = v
            case (.lineHeightMultiple, .double(let v)): copy.lineHeightMultiple = v
            case (.fontSizeOffset, .double(let v)): copy.fontSizeOffset = v
            case (.maxLineWidth, .double(let v)): copy.maxLineWidth = v
            case (.usesOLEDBlack, .bool(let v)): copy.usesOLEDBlack = v
            case (.themeRaw, .string(let v)): copy.themeRaw = v
            case (.previewModeRaw, .string(let v)): copy.previewModeRaw = v
            case (.navBehaviorRaw, .string(let v)): copy.navBehaviorRaw = v
            case (.fileTreeOpenBehaviorRaw, .string(let v)): copy.fileTreeOpenBehaviorRaw = v
            case (.opensFileLinksInNewTab, .bool(let v)): copy.opensFileLinksInNewTab = v
            case (.alwaysShowTabStripOnWide, .bool(let v)): copy.alwaysShowTabStripOnWide = v
            case (.imagePasteFormatRaw, .string(let v)): copy.imagePasteFormatRaw = v
            case (.defaultCreateLocationRaw, .string(let v)): copy.defaultCreateLocationRaw = v
            case (.copyPathStyleRaw, .string(let v)): copy.copyPathStyleRaw = v
            default: break
            }
        }
        return copy
    }

    /// 一个字段读到的值换成本机认得的写法：旧的中文写法换成现在的，字号取整并夹在范围内；
    /// 类型不对、越界的数值、认不出的枚举（比如更新的版本写的）为 nil。
    public static func normalizedValue(_ value: SyncedPreferenceValue, for field: SyncedPreferenceField) -> SyncedPreferenceValue? {
        switch (field, value) {
        case (.showsLineNumbers, .bool), (.usesOLEDBlack, .bool), (.opensFileLinksInNewTab, .bool), (.alwaysShowTabStripOnWide, .bool):
            return value
        case (.lineHeightMultiple, .double(let v)):
            return SemanticStyle.lineHeightChoices.contains(v) ? value : nil
        case (.fontSizeOffset, .double(let v)):
            return v.isFinite ? .double(min(8, max(-4, v.rounded()))) : nil
        case (.maxLineWidth, .double(let v)):
            return [600.0, 700.0, 820.0, 2000.0].contains(v) ? value : nil
        case (.themeRaw, .string(let v)):
            return canonicalThemeRaw(v).map(SyncedPreferenceValue.string)
        case (.previewModeRaw, .string(let v)):
            return canonicalPreviewModeRaw(v).map(SyncedPreferenceValue.string)
        case (.navBehaviorRaw, .string(let v)):
            return canonicalNavBehaviorRaw(v).map(SyncedPreferenceValue.string)
        case (.fileTreeOpenBehaviorRaw, .string(let v)):
            return canonicalFileTreeOpenBehaviorRaw(v).map(SyncedPreferenceValue.string)
        case (.imagePasteFormatRaw, .string(let v)):
            return canonicalImagePasteFormatRaw(v).map(SyncedPreferenceValue.string)
        case (.defaultCreateLocationRaw, .string(let v)):
            return canonicalDefaultCreateLocationRaw(v).map(SyncedPreferenceValue.string)
        case (.copyPathStyleRaw, .string(let v)):
            return canonicalCopyPathStyleRaw(v).map(SyncedPreferenceValue.string)
        default:
            return nil
        }
    }

    // MARK: 三方合并用的「键→值」（R1）

    /// 同步时比的那一份：和默认值不一样的字段。云端没有的键按默认值算，所以和默认值一样的不列出来，
    /// 两边、基线都用这个口径，「没有」和「默认值」不会被当成两样。
    public var syncMap: [SyncedPreferenceField: SyncedPreferenceValue] {
        let defaults = SyncedPreferencesPayload()
        var map: [SyncedPreferenceField: SyncedPreferenceValue] = [:]
        for field in SyncedPreferenceField.allCases where value(for: field) != defaults.value(for: field) {
            map[field] = value(for: field)
        }
        return map
    }

    /// 由同步用的那一份还原整套设置：没列出的字段是默认值。
    public init(syncMap: [SyncedPreferenceField: SyncedPreferenceValue]) {
        self = SyncedPreferencesPayload().applying(syncMap)
    }

    /// 云端读到的键换成同步比较用的那一份：值换成认得的写法，和默认值一样的不列；
    /// 认不出的值（更新的版本写的）当作没变，取基线里的，免得本机被改回默认值。
    public static func syncMap(
        fromRemote raw: [SyncedPreferenceField: SyncedPreferenceValue],
        baseline: [SyncedPreferenceField: SyncedPreferenceValue]?
    ) -> [SyncedPreferenceField: SyncedPreferenceValue] {
        let defaults = SyncedPreferencesPayload()
        var map: [SyncedPreferenceField: SyncedPreferenceValue] = [:]
        for (field, value) in raw {
            if let normalized = normalizedValue(value, for: field) {
                if normalized != defaults.value(for: field) { map[field] = normalized }
            } else if let kept = baseline?[field] {
                map[field] = kept
            }
        }
        return map
    }

    /// 返回相对默认值被用户显式修改过的字段集合（用于首次开启 KVS 同步时补种云端缺失的键）。
    public func nonDefaultFields(comparedTo defaults: SyncedPreferencesPayload = SyncedPreferencesPayload()) -> [SyncedPreferenceField] {
        SyncedPreferenceField.allCases.filter { field in
            value(for: field) != defaults.value(for: field)
        }
    }

    private static func canonicalThemeRaw(_ raw: String) -> String? {
        switch raw {
        case "system", "跟随系统": "system"
        case "light", "浅色": "light"
        case "dark", "深色": "dark"
        default: nil
        }
    }

    private static func canonicalPreviewModeRaw(_ raw: String) -> String? {
        switch raw {
        case "auto", "自动": "auto"
        case "inPlace", "在当前标签页预览": "inPlace"
        case "split", "并排预览（宽屏）": "split"
        case "newTab", "在新标签页预览": "newTab"
        default: nil
        }
    }

    private static func canonicalNavBehaviorRaw(_ raw: String) -> String? {
        switch raw {
        case "parentPath", "返回路径上一级": "parentPath"
        case "previousFile", "返回上一个文件": "previousFile"
        case "switchTab", "切换标签页": "switchTab"
        default: nil
        }
    }

    private static func canonicalFileTreeOpenBehaviorRaw(_ raw: String) -> String? {
        switch raw {
        case "newTab", "新建标签页": "newTab"
        case "replaceCurrent", "替换当前标签页": "replaceCurrent"
        default: nil
        }
    }

    private static func canonicalImagePasteFormatRaw(_ raw: String) -> String? {
        switch raw {
        case "original", "原图": "original"
        case "png", "PNG": "png"
        case "heif", "heic", "HEIF", "HEIC": "heif"
        default: nil
        }
    }

    private static func canonicalDefaultCreateLocationRaw(_ raw: String) -> String? {
        switch raw {
        case "local", "本地": "local"
        case "iCloud", "icloud": "iCloud"
        default: nil
        }
    }

    private static func canonicalCopyPathStyleRaw(_ raw: String) -> String? {
        switch raw {
        case "relative", "相对路径": "relative"
        case "absolute", "绝对路径": "absolute"
        default: nil
        }
    }

    public func encodedData() -> Data? {
        try? JSONEncoder().encode(self)
    }

    public static func decode(from data: Data) -> SyncedPreferencesPayload? {
        try? JSONDecoder().decode(SyncedPreferencesPayload.self, from: data)
    }
}

/// 打开「同步设置与个人收藏」时，把云端已有的状态和本机此刻的状态放在一起比（作者定，2026-12-15）。
///
/// 只判定，不带副作用。两边一样就直接开始同步；不一样时由用户选以云端为准还是以本机为准，
/// 不再像以前那样自动合并（云端已有的键悄悄盖过本机、收藏取并集）。
///
/// - 设置：按「云端这一类设备已有的键盖在默认值上」得到云端这边的整套设置，再和本机整套设置比。
///   云端没有的键按默认值算，所以选以云端为准时，本机上云端没有的那些改动也会回到默认值。
/// - 收藏：只看有哪些，不看先后和收藏时间；按 KVS 键比，大小写不同的算同一条。云端没有收藏按空的算。
///   R1 起本机的 iCloud 收藏存的就是规范路径，不等容器接上也算得出来；传 nil 表示不比收藏。
public struct InitialSyncComparison: Equatable, Sendable {
    public let localPreferences: SyncedPreferencesPayload
    /// 本机的 iCloud 个人收藏（容器规范相对路径）；为 nil 时不比收藏。
    public let localCanonicalFavorites: [String]?
    /// 云端这边的整套设置：已有的键盖在默认值上。越界的数值、认不出的枚举当作没有。
    public let cloudPreferences: SyncedPreferencesPayload
    /// 云端的收藏记录；没有记录时为 nil。
    public let cloudCanonicalFavorites: [String]?

    public init(
        localPreferences: SyncedPreferencesPayload,
        localCanonicalFavorites: [String]?,
        remotePreferences: [SyncedPreferenceField: SyncedPreferenceValue],
        remoteCanonicalFavorites: [String]?
    ) {
        self.localPreferences = localPreferences
        self.localCanonicalFavorites = localCanonicalFavorites
        self.cloudPreferences = SyncedPreferencesPayload().applying(remotePreferences)
        self.cloudCanonicalFavorites = remoteCanonicalFavorites
    }

    public var preferencesDiffer: Bool {
        SyncedPreferenceField.allCases.contains { localPreferences.value(for: $0) != cloudPreferences.value(for: $0) }
    }

    public var favoritesDiffer: Bool {
        guard let localCanonicalFavorites else { return false }
        return Self.normalizedSet(localCanonicalFavorites) != Self.normalizedSet(cloudCanonicalFavorites ?? [])
    }

    /// 两边完全一致：不用问，直接开始同步。
    public var isIdentical: Bool { !preferencesDiffer && !favoritesDiffer }

    /// 按 KVS 键比：大小写、组合字符写法不同的算同一条（R1）。
    private static func normalizedSet(_ favorites: [String]) -> Set<String> {
        Set(favorites.map(FavoriteSyncKey.identity(ofCanonicalPath:)).filter { !$0.isEmpty })
    }
}

/// iCloud 工作区规则（与 Git 互斥、路径归属分类与外部 iCloud 禁止规则）。
public enum ICloudWorkspaceRules {
    /// 当工作区位于 iCloud 且同时包含 `.git` 时，按约定视为 iCloud 工作区并禁止在此提供 Git，防止同步产生冲突副本损坏 `.git`。
    public static func isGitInsideICloud(hasGitDirectory: Bool, isInICloud: Bool) -> Bool {
        hasGitDirectory && isInICloud
    }

    /// 判断目录路径是否位于系统 iCloud 云盘路径（Library/Mobile Documents）内。
    public static func isMobileDocumentsPath(_ path: String) -> Bool {
        path.contains("/Library/Mobile Documents/") || path.hasSuffix("/Library/Mobile Documents")
    }

    /// 判断磁盘路径是否位于 App 专属 iCloud 容器路径（即便容器 URL 尚未解析或用户关闭了开关，仍能按容器标识准确识别自家容器，
    /// 避免把自家 `iCloud云盘 › 斟酌` 误判为外部云盘）。
    public static func isOwnICloudContainerPath(
        _ candidatePath: String,
        containerIdentifier: String,
        appICloudDocumentsPath: String?
    ) -> Bool {
        let candidate = normalizeFilePath(candidatePath)
        if let appRoot = appICloudDocumentsPath.map(normalizeFilePath), !appRoot.isEmpty {
            if candidate == appRoot || candidate.hasPrefix(appRoot + "/") {
                return true
            }
        }
        let mangled = containerIdentifier.replacingOccurrences(of: ".", with: "~")
        let marker = "/Library/Mobile Documents/\(mangled)/Documents"
        return candidate.hasSuffix(marker) || candidate.contains(marker + "/")
    }

    /// 判断磁盘路径是否位于 App 专属 iCloud 容器之外的外部云盘位置（外部 iCloud、Dropbox、OneDrive 等均禁止直接接入）。
    public static func isExternalICloudPath(
        _ candidatePath: String,
        isUbiquitous: Bool,
        appICloudDocumentsPath: String?,
        ownContainerIdentifier: String = "iCloud.io.github.mr-drinking.mdmde"
    ) -> Bool {
        if isOwnICloudContainerPath(
            candidatePath,
            containerIdentifier: ownContainerIdentifier,
            appICloudDocumentsPath: appICloudDocumentsPath
        ) {
            return false
        }
        let candidate = normalizeFilePath(candidatePath)
        return isUbiquitous || isMobileDocumentsPath(candidate)
    }

    /// 规范化文件路径（剥离末尾斜杠与 Darwin `/private/var` 前缀，统一真机 `/var/mobile` 与 `/private/var/mobile` 键名）。
    public static func normalizeFilePath(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        if result.hasPrefix("/private/var/") || result == "/private/var" {
            result.removeFirst("/private".count)
        }
        return result
    }
}
