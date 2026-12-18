// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 个人收藏的存法与同步记录（R1，决定第六节第 3、7、8、10 条）。
//
// 本机的收藏是一条条条目：在哪（本机逻辑路径，或专属 iCloud 容器里的规范路径）、是不是文件夹、收藏时间。
// 界面列表由条目按收藏时间从新到旧排出；iCloud 条目显示时才换算成本机的逻辑路径，所以合并只看规范路径，
// 不等文件索引、不等容器接上。专属 iCloud 容器里的条目每条占一个 KVS 键，值是 `FavoriteSyncRecord`。

import Foundation

// MARK: - KVS 键

/// 同步收藏的 KVS 键：`mdmde_fav_v2_` 加规范路径身份的 SHA-256 前 16 字节（小写十六进制），共 45 个字符。
/// KVS 键名上限 128 个 UTF-16 字符，路径可能超长，所以用哈希；大小写、组合字符写法不同的同一条落在同一个键上。
public enum FavoriteSyncKey {
    public static let prefix = "mdmde_fav_v2_"

    /// 规范路径的身份：去掉首尾斜杠，NFC，再按不区分大小写归一（与 `FileNameCollisionRules.equalsCaseInsensitively`
    /// 同一口径）。归一会拆开部分预组合字符，最后再做一次 NFC。
    public static func identity(ofCanonicalPath path: String) -> String {
        path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
    }

    public static func key(forCanonicalPath path: String) -> String {
        let digest = SHA256Digest.hash(Array(identity(ofCanonicalPath: path).utf8))
        return prefix + SHA256Digest.hexString(digest.prefix(16))
    }

    public static func isFavoriteKey(_ key: String) -> Bool {
        key.hasPrefix(prefix)
    }
}

// MARK: - KVS 里的值

/// 一条同步收藏的值：规范路径（保留收藏时的大小写）、是不是文件夹、收藏时间（1970 年起的秒数）。
public struct FavoriteSyncRecord: Equatable, Codable, Sendable {
    public var path: String
    public var isFolder: Bool
    public var addedAt: Double

    public init(path: String, isFolder: Bool, addedAt: Double) {
        self.path = path
        self.isFolder = isFolder
        self.addedAt = addedAt
    }

    private enum CodingKeys: String, CodingKey {
        case path
        case isFolder = "folder"
        case addedAt
    }

    public var key: String { FavoriteSyncKey.key(forCanonicalPath: path) }

    /// 写进 KVS 的字典。
    public var propertyList: [String: Any] {
        ["path": path, "folder": isFolder, "addedAt": addedAt]
    }

    /// 从 KVS 读到的值还原。路径不合法（空的、带 `.`、`..` 或冒号）、缺字段、时间不是有限数时为 nil。
    public init?(propertyList: Any?) {
        guard let dict = propertyList as? [String: Any],
              let rawPath = dict["path"] as? String,
              let isFolder = Self.bool(dict["folder"]),
              let addedAt = Self.double(dict["addedAt"]), addedAt.isFinite
        else { return nil }
        let path = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard ICloudFavoriteCodec.logicalPath(forCanonicalPath: path, roots: []) != nil else { return nil }
        self.init(path: path, isFolder: isFolder, addedAt: addedAt)
    }

    private static func bool(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        return (value as? NSNumber)?.boolValue
    }

    private static func double(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        return (value as? NSNumber)?.doubleValue
    }
}

// MARK: - 本机条目

/// 一条收藏在哪。
public enum FavoriteLocation: Hashable, Sendable {
    /// 本机的逻辑路径：本地工作区、外部文件夹。
    case workspace(String)
    /// 专属 iCloud 容器 `Documents/` 下的规范路径。
    case iCloud(String)

    /// 判断是不是同一条：iCloud 的按 KVS 键（不区分大小写），本机的按路径原样。
    public var identity: String {
        switch self {
        case .workspace(let path): "w:" + path
        case .iCloud(let path): "c:" + FavoriteSyncKey.key(forCanonicalPath: path)
        }
    }

    /// 由本机逻辑路径得出：专属 iCloud 容器里的换成规范路径，其余原样。
    public static func forLogicalPath(_ path: String, roots: [ICloudRootMapping]) -> FavoriteLocation {
        if let canonical = ICloudFavoriteCodec.canonicalPath(forLogicalPath: path, roots: roots) {
            return .iCloud(canonical)
        }
        return .workspace(path)
    }
}

public struct FavoriteEntry: Equatable, Codable, Sendable {
    public var location: FavoriteLocation
    public var isFolder: Bool
    public var addedAt: Double

    public init(location: FavoriteLocation, isFolder: Bool, addedAt: Double) {
        self.location = location
        self.isFolder = isFolder
        self.addedAt = addedAt
    }

    public init(record: FavoriteSyncRecord) {
        self.init(location: .iCloud(record.path), isFolder: record.isFolder, addedAt: record.addedAt)
    }

    /// iCloud 条目的同步记录；本机条目为 nil。
    public var syncRecord: FavoriteSyncRecord? {
        guard case .iCloud(let path) = location else { return nil }
        return FavoriteSyncRecord(path: path, isFolder: isFolder, addedAt: addedAt)
    }

    private enum CodingKeys: String, CodingKey {
        case kind, path, isFolder = "folder", addedAt
    }

    private enum Kind: String, Codable {
        case workspace, iCloud
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let path = try c.decode(String.self, forKey: .path)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .workspace: location = .workspace(path)
        case .iCloud: location = .iCloud(path)
        }
        isFolder = try c.decode(Bool.self, forKey: .isFolder)
        addedAt = try c.decode(Double.self, forKey: .addedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch location {
        case .workspace(let path):
            try c.encode(Kind.workspace, forKey: .kind)
            try c.encode(path, forKey: .path)
        case .iCloud(let path):
            try c.encode(Kind.iCloud, forKey: .kind)
            try c.encode(path, forKey: .path)
        }
        try c.encode(isFolder, forKey: .isFolder)
        try c.encode(addedAt, forKey: .addedAt)
    }
}

/// 界面列表里的一条：显示用的逻辑路径和它来自哪个条目。
public struct FavoriteListItem: Equatable, Sendable {
    public let path: String
    public let entry: FavoriteEntry

    public init(path: String, entry: FavoriteEntry) {
        self.path = path
        self.entry = entry
    }
}

// MARK: - 条目的增删改与换算

public enum FavoriteEntries {
    /// 按收藏时间从新到旧；时间一样的保持原来的先后。
    public static func newestFirst(_ entries: [FavoriteEntry]) -> [FavoriteEntry] {
        entries.enumerated()
            .sorted { $0.element.addedAt != $1.element.addedAt ? $0.element.addedAt > $1.element.addedAt : $0.offset < $1.offset }
            .map(\.element)
    }

    /// 界面列表：按收藏时间从新到旧，换算成本机的逻辑路径。
    /// - iCloud 条目按映射表换算（顶级文件夹不在表里就按同步下来以后的名字），这台设备上已经有、只是大小写不同的，
    ///   用本机的写法（`resolveExistingLocalPath`）；`showsICloud` 为假（关了「使用iCloud云盘」）时不显示，记录不动。
    /// - 换算出同一个路径的只留最新的一条。
    public static func displayList(
        _ entries: [FavoriteEntry],
        roots: [ICloudRootMapping],
        showsICloud: Bool,
        resolveExistingLocalPath: (String) -> String? = { _ in nil }
    ) -> [FavoriteListItem] {
        var items: [FavoriteListItem] = []
        var seen: Set<String> = []
        for entry in newestFirst(entries) {
            let path: String
            switch entry.location {
            case .workspace(let logical):
                path = logical
            case .iCloud(let canonical):
                guard showsICloud, let logical = ICloudFavoriteCodec.logicalPath(forCanonicalPath: canonical, roots: roots)
                else { continue }
                path = resolveExistingLocalPath(logical) ?? logical
            }
            if seen.insert(path).inserted {
                items.append(FavoriteListItem(path: path, entry: entry))
            }
        }
        return items
    }

    /// 下一条收藏的时间：取现在，但比已有的都晚一点，保证新收藏、重新收藏排在最前面（别的设备时钟快了也一样）。
    public static func nextAddedAt(now: Double, entries: [FavoriteEntry]) -> Double {
        guard let newest = entries.map(\.addedAt).max(), newest >= now else { return now }
        return newest + 0.001
    }

    /// 收藏（或重新收藏）：去掉同一条，插入新条目。
    public static func adding(_ entry: FavoriteEntry, to entries: [FavoriteEntry]) -> [FavoriteEntry] {
        removing(entry.location, from: entries) + [entry]
    }

    public static func removing(_ location: FavoriteLocation, from entries: [FavoriteEntry]) -> [FavoriteEntry] {
        let identity = location.identity
        return entries.filter { $0.location.identity != identity }
    }

    /// 文件索引里看得到的，按索引改「是不是文件夹」；看不到的照旧，图标靠记下的类型。
    /// `indexedIsFolder` 交回索引里的类型（文件夹为真、文件为假），索引里没有为 nil。
    public static func updatingFolderFlags(
        _ entries: [FavoriteEntry], listed items: [FavoriteListItem], indexedIsFolder: (String) -> Bool?
    ) -> [FavoriteEntry] {
        var kinds: [String: Bool] = [:]
        for item in items {
            if let isFolder = indexedIsFolder(item.path) { kinds[item.entry.location.identity] = isFolder }
        }
        guard !kinds.isEmpty else { return entries }
        return entries.map { entry in
            guard let isFolder = kinds[entry.location.identity], isFolder != entry.isFolder else { return entry }
            var updated = entry
            updated.isFolder = isFolder
            return updated
        }
    }

    // MARK: 同步

    /// iCloud 条目的同步记录，按 KVS 键。同一个键有几条时取最新的。
    public static func syncRecords(_ entries: [FavoriteEntry]) -> [String: FavoriteSyncRecord] {
        var records: [String: FavoriteSyncRecord] = [:]
        for entry in entries {
            guard let record = entry.syncRecord else { continue }
            let key = record.key
            if let existing = records[key], existing.addedAt >= record.addedAt { continue }
            records[key] = record
        }
        return records
    }

    /// 把合并得出的本机改动套到条目上：先去掉这些键的 iCloud 条目，再加上新值。本机条目不动。
    public static func applying(
        _ changes: [String: ThreeWayMerge.Change<FavoriteSyncRecord>], to entries: [FavoriteEntry]
    ) -> [FavoriteEntry] {
        guard !changes.isEmpty else { return entries }
        var result = entries.filter { entry in
            guard let record = entry.syncRecord else { return true }
            return changes[record.key] == nil
        }
        for (_, change) in changes.sorted(by: { $0.key < $1.key }) {
            if case .set(let record) = change { result.append(FavoriteEntry(record: record)) }
        }
        return result
    }

    /// 以云端为准：iCloud 条目整个换成云端的记录，本机条目不动。
    public static func replacingICloudEntries(
        of entries: [FavoriteEntry], with records: [String: FavoriteSyncRecord]
    ) -> [FavoriteEntry] {
        entries.filter { $0.syncRecord == nil }
            + records.sorted(by: { $0.key < $1.key }).map { FavoriteEntry(record: $0.value) }
    }

    // MARK: 旧数据

    /// 旧版本机收藏（路径数组，新的在前）和文件夹类型表转成条目，只在启动时做一次。按原先后补收藏时间：
    /// 第一条是 `now`，往后每条早一秒。类型以索引为准（`indexedIsFolder`），索引里没有的看旧的类型表。重复的只留第一条。
    public static func convertingLegacy(
        paths: [String],
        folders: Set<String>,
        roots: [ICloudRootMapping],
        now: Double,
        indexedIsFolder: (String) -> Bool?
    ) -> [FavoriteEntry] {
        var entries: [FavoriteEntry] = []
        var seen: Set<String> = []
        for path in paths where !path.isEmpty {
            let location = FavoriteLocation.forLogicalPath(path, roots: roots)
            guard seen.insert(location.identity).inserted else { continue }
            let isFolder = indexedIsFolder(path) ?? folders.contains(path)
            entries.append(FavoriteEntry(location: location, isFolder: isFolder, addedAt: now - Double(entries.count)))
        }
        return entries
    }
}

// MARK: - 收藏同步的上限

public enum FavoriteSyncLimit {
    /// 同步的收藏最多 800 条（2026-12-18 定）：KVS 最多 1024 个键，设置约占 28 个（14 项 × 2 类设备）。
    public static let maximum = 800

    /// 合并后云端会超过上限时，本机新加、云端还没有的那几条只留本机：不写上云端，也不记进基线
    /// （下次合并照旧当作本机新加的，有空位了再写）。先留新的，从最早收藏的开始让出。
    /// - Returns: 调整后的结果；`isOverLimit` 表示合并后的收藏超过了上限（要提示）。
    public static func capping(
        _ result: ThreeWayMerge.Result<String, FavoriteSyncRecord>,
        remote: [String: FavoriteSyncRecord],
        maximum: Int = maximum
    ) -> (result: ThreeWayMerge.Result<String, FavoriteSyncRecord>, isOverLimit: Bool) {
        guard result.merged.count > maximum else { return (result, false) }
        var capped = result
        let additions = result.remote.compactMap { key, change -> FavoriteSyncRecord? in
            guard remote[key] == nil, case .set(let record) = change else { return nil }
            return record
        }.sorted { $0.addedAt != $1.addedAt ? $0.addedAt < $1.addedAt : $0.path < $1.path }
        for record in additions where capped.merged.count > maximum {
            capped.remote[record.key] = nil
            capped.merged[record.key] = nil
        }
        return (capped, true)
    }
}
