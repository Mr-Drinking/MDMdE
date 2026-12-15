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

/// 平铺 iCloud 容器工作区下，跨设备收藏路径的规范化编解码与合并规则。
///
/// 在平铺模式下，容器里的顶级文件夹 `Documents/笔记` 在设备 A（本机也有 `笔记`）上逻辑名是 `笔记 2`，
/// 在设备 B 上逻辑名是 `笔记`。跨设备同步收藏时统一存储容器 `Documents/` 下的规范相对路径
/// （如 `笔记/日记.md`、顶级散文件 `草稿.md`），到达各设备后再按该设备的平铺映射还原为逻辑路径。
public enum ICloudFavoriteCodec {
    /// 把本机逻辑路径转为 iCloud 容器规范相对路径；不属于专属容器的路径（本机、外部书签）返回 nil。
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
        // 平铺模式下的容器根目录散文件（如 `iCloud:草稿.md`）直接剥去 `iCloud:` 即为规范相对路径
        if WorkspacePath.isICloudContainerPath(logicalPath), !logicalPath.contains("/") {
            let stripped = WorkspacePath.stripScopePrefix(logicalPath)
            guard !stripped.isEmpty else { return nil }
            return stripped
        }
        return nil
    }

    /// 把云端规范相对路径还原为本机当前文件树里的逻辑路径；若对应顶层目录在本机尚未出现则返回 nil。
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
        return nil
    }

    /// 合并云端收藏与本机收藏的完整结果：
    /// 除本机应展示的收藏列表外，还保留尚未在本机磁盘出现的云端规范路径（当 `preservesUnresolved` 为 true 时），
    /// 防止文件同步滞后期间在本机改动收藏时把云端未到达的收藏反推抹掉；当元数据初扫完成后可传 `false` 清理外部已删僵尸项。
    public struct FavoriteMergeResult: Equatable, Sendable {
        public let mergedFavorites: [String]
        public let unresolvedRemoteCanonicalFavorites: [String]

        public init(mergedFavorites: [String], unresolvedRemoteCanonicalFavorites: [String]) {
            self.mergedFavorites = mergedFavorites
            self.unresolvedRemoteCanonicalFavorites = unresolvedRemoteCanonicalFavorites
        }
    }

    /// 提取当前收藏列表中属于 iCloud 专属容器的规范相对路径（去重保序），供写入 KVS。
    /// `preservingUnresolved` 可传入尚未同步到本机磁盘的远端规范收藏路径，避免在文件到达前误删它们。
    public static func extractCanonicalFavorites(
        from localFavorites: [String],
        roots: [ICloudRootMapping],
        preservingUnresolved unresolved: [String] = []
    ) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for path in localFavorites {
            guard let canonical = canonicalPath(forLogicalPath: path, roots: roots) else { continue }
            if seen.insert(canonical).inserted {
                result.append(canonical)
            }
        }
        for canonical in unresolved {
            let trimmed = canonical.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    /// 将云端权威的 iCloud 容器收藏合并进本机收藏列表，同时返回尚未在本机磁盘出现的远端项：
    ///   · iCloud 容器尚未完成异步加载时原样保留本地列表，避免误删；
    ///   · 保留所有非专属容器（本机/外部书签）与已有云端收藏的相对顺序，不每次强制把云端项顶到最前；
    ///   · 专属容器内的收藏以云端 `remoteCanonicalFavorites` 为准映射回本机逻辑路径（支持子路径大小写变更后的精确路径回填）；
    ///   · `preservesUnresolved` 为 true 时把尚未同步到的远端项暂存为挂起态，为 false 时丢弃已确认删除的僵尸项。
    public static func mergeFavoritesDetailed(
        localFavorites: [String],
        remoteCanonicalFavorites: [String],
        roots: [ICloudRootMapping],
        isPendingICloudLoad: Bool,
        preservesUnresolved: Bool = true,
        resolveExistingLocalPath: (String) -> String?
    ) -> FavoriteMergeResult {
        guard !isPendingICloudLoad else {
            return FavoriteMergeResult(
                mergedFavorites: localFavorites,
                unresolvedRemoteCanonicalFavorites: remoteCanonicalFavorites
            )
        }

        let rootNames = Set(roots.map(\.workspaceName))
        var resolvedRemotePaths: [String] = []
        var resolvedRemoteSet: Set<String> = []
        var unresolved: [String] = []
        var seenUnresolved: Set<String> = []

        for canonical in remoteCanonicalFavorites {
            let trimmed = canonical.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmed.isEmpty else { continue }
            if let mapped = logicalPath(forCanonicalPath: trimmed, roots: roots),
               let actual = resolveExistingLocalPath(mapped)
            {
                if resolvedRemoteSet.insert(actual).inserted {
                    resolvedRemotePaths.append(actual)
                }
            } else if preservesUnresolved, seenUnresolved.insert(trimmed).inserted {
                unresolved.append(trimmed)
            }
        }

        var merged: [String] = []
        var seen: Set<String> = []

        // 1. 先按本机现有顺序保留「非专属容器收藏」和「仍在云端清单里的专属容器收藏」，不打乱用户排序
        for path in localFavorites {
            let isContainerItem = rootNames.contains(WorkspacePath.workspace(of: path))
                || WorkspacePath.isICloudContainerPath(path)
            if isContainerItem {
                if resolvedRemoteSet.contains(path), seen.insert(path).inserted {
                    merged.append(path)
                }
            } else if seen.insert(path).inserted {
                merged.append(path)
            }
        }

        // 2. 新到达的云端收藏插入到前面（与本机收藏置顶语义一致）
        let newlyArrived = resolvedRemotePaths.filter { !seen.contains($0) }
        if !newlyArrived.isEmpty {
            merged.insert(contentsOf: newlyArrived, at: 0)
        }

        return FavoriteMergeResult(
            mergedFavorites: merged,
            unresolvedRemoteCanonicalFavorites: unresolved
        )
    }

    public static func mergeFavoritesDetailed(
        localFavorites: [String],
        remoteCanonicalFavorites: [String],
        roots: [ICloudRootMapping],
        isPendingICloudLoad: Bool,
        preservesUnresolved: Bool = true,
        isExistingLocalPath: (String) -> Bool
    ) -> FavoriteMergeResult {
        mergeFavoritesDetailed(
            localFavorites: localFavorites,
            remoteCanonicalFavorites: remoteCanonicalFavorites,
            roots: roots,
            isPendingICloudLoad: isPendingICloudLoad,
            preservesUnresolved: preservesUnresolved,
            resolveExistingLocalPath: { isExistingLocalPath($0) ? $0 : nil }
        )
    }

    /// 首次开启 KVS 同步时的并集合并（本机 iCloud 收藏 ∪ 云端收藏），避免第二台设备开启同步瞬间丢失本机独有的 iCloud 收藏。
    public static func unionFavoritesForInitialEnable(
        localFavorites: [String],
        remoteCanonicalFavorites: [String],
        roots: [ICloudRootMapping],
        isPendingICloudLoad: Bool,
        resolveExistingLocalPath: (String) -> String?
    ) -> (mergedFavorites: [String], mergedCanonicalFavorites: [String], unresolvedRemoteCanonicalFavorites: [String]) {
        guard !isPendingICloudLoad else {
            let localCanonical = extractCanonicalFavorites(from: localFavorites, roots: roots)
            var unionCanonical: [String] = []
            var seen: Set<String> = []
            for item in localCanonical + remoteCanonicalFavorites {
                let trimmed = item.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                guard !trimmed.isEmpty else { continue }
                if seen.insert(trimmed).inserted {
                    unionCanonical.append(trimmed)
                }
            }
            return (localFavorites, unionCanonical, remoteCanonicalFavorites)
        }

        var merged = localFavorites
        var seenLocal = Set(localFavorites)
        var newlyArrived: [String] = []
        var unresolved: [String] = []
        var seenUnresolved: Set<String> = []

        for canonical in remoteCanonicalFavorites {
            let trimmed = canonical.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !trimmed.isEmpty else { continue }
            if let mapped = logicalPath(forCanonicalPath: trimmed, roots: roots),
               let actual = resolveExistingLocalPath(mapped)
            {
                if seenLocal.insert(actual).inserted {
                    newlyArrived.append(actual)
                }
            } else if seenUnresolved.insert(trimmed).inserted {
                unresolved.append(trimmed)
            }
        }
        if !newlyArrived.isEmpty {
            merged.insert(contentsOf: newlyArrived, at: 0)
        }
        let mergedCanonical = extractCanonicalFavorites(
            from: merged,
            roots: roots,
            preservingUnresolved: unresolved
        )
        return (merged, mergedCanonical, unresolved)
    }

    /// 将云端权威的 iCloud 容器收藏合并进本机收藏列表（简化版，仅返回合并后的展示列表）。
    public static func mergeFavorites(
        localFavorites: [String],
        remoteCanonicalFavorites: [String],
        roots: [ICloudRootMapping],
        isPendingICloudLoad: Bool,
        preservesUnresolved: Bool = true,
        isExistingLocalPath: (String) -> Bool
    ) -> [String] {
        mergeFavoritesDetailed(
            localFavorites: localFavorites,
            remoteCanonicalFavorites: remoteCanonicalFavorites,
            roots: roots,
            isPendingICloudLoad: isPendingICloudLoad,
            preservesUnresolved: preservesUnresolved,
            isExistingLocalPath: isExistingLocalPath
        ).mergedFavorites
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
public enum SyncedPreferenceValue: Equatable, Sendable {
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
        for (field, val) in overrides {
            switch (field, val) {
            case (.showsLineNumbers, .bool(let v)):
                copy.showsLineNumbers = v
            case (.lineHeightMultiple, .double(let v)):
                if SemanticStyle.lineHeightChoices.contains(v) { copy.lineHeightMultiple = v }
            case (.fontSizeOffset, .double(let v)):
                if v.isFinite { copy.fontSizeOffset = min(8, max(-4, v.rounded())) }
            case (.maxLineWidth, .double(let v)):
                if [600.0, 700.0, 820.0, 2000.0].contains(v) { copy.maxLineWidth = v }
            case (.usesOLEDBlack, .bool(let v)):
                copy.usesOLEDBlack = v
            case (.themeRaw, .string(let v)):
                if let normalized = Self.canonicalThemeRaw(v) { copy.themeRaw = normalized }
            case (.previewModeRaw, .string(let v)):
                if let normalized = Self.canonicalPreviewModeRaw(v) { copy.previewModeRaw = normalized }
            case (.navBehaviorRaw, .string(let v)):
                if let normalized = Self.canonicalNavBehaviorRaw(v) { copy.navBehaviorRaw = normalized }
            case (.fileTreeOpenBehaviorRaw, .string(let v)):
                if let normalized = Self.canonicalFileTreeOpenBehaviorRaw(v) { copy.fileTreeOpenBehaviorRaw = normalized }
            case (.opensFileLinksInNewTab, .bool(let v)):
                copy.opensFileLinksInNewTab = v
            case (.alwaysShowTabStripOnWide, .bool(let v)):
                copy.alwaysShowTabStripOnWide = v
            case (.imagePasteFormatRaw, .string(let v)):
                if let normalized = Self.canonicalImagePasteFormatRaw(v) { copy.imagePasteFormatRaw = normalized }
            case (.defaultCreateLocationRaw, .string(let v)):
                if let normalized = Self.canonicalDefaultCreateLocationRaw(v) { copy.defaultCreateLocationRaw = normalized }
            case (.copyPathStyleRaw, .string(let v)):
                if let normalized = Self.canonicalCopyPathStyleRaw(v) { copy.copyPathStyleRaw = normalized }
            default:
                break
            }
        }
        return copy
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
