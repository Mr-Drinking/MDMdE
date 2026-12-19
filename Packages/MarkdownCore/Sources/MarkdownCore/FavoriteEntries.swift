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
    /// iCloud 条目所属的 Apple 账号（归档后的 `ubiquityIdentityToken`，决定第六节第 3 条）；收藏时认不出账号、旧版转来的为 nil。
    /// 本机条目不记。
    public var account: Data?

    public init(location: FavoriteLocation, isFolder: Bool, addedAt: Double, account: Data? = nil) {
        self.location = location
        self.isFolder = isFolder
        self.addedAt = addedAt
        if case .iCloud = location { self.account = account }
    }

    public init(record: FavoriteSyncRecord, account: Data? = nil) {
        self.init(location: .iCloud(record.path), isFolder: record.isFolder, addedAt: record.addedAt, account: account)
    }

    /// iCloud 条目的同步记录；本机条目为 nil。
    public var syncRecord: FavoriteSyncRecord? {
        guard case .iCloud(let path) = location else { return nil }
        return FavoriteSyncRecord(path: path, isFolder: isFolder, addedAt: addedAt)
    }

    private enum CodingKeys: String, CodingKey {
        case kind, path, isFolder = "folder", addedAt, account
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
        guard addedAt.isFinite else {
            throw DecodingError.dataCorruptedError(forKey: .addedAt, in: c, debugDescription: "收藏时间不是有限数")
        }
        if case .iCloud = location { account = try c.decodeIfPresent(Data.self, forKey: .account) }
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
        try c.encodeIfPresent(account, forKey: .account)
    }
}

extension FavoriteEntry {
    /// 是不是这个账号的条目：本机条目、记不清账号的、此刻认不出账号时都算。
    public func belongs(to account: Data?) -> Bool {
        guard let account, let owner = self.account else { return true }
        return SyncAccountIdentity.isSame(owner, account)
    }
}

// MARK: - 本机存储

/// 本机收藏条目的读写（决定第六节第 8、17 条，第一节第 5、10 条）：没有、读得出、读不出三种分开，读不出不当成空。
public enum FavoriteEntryStorage {
    public enum Loaded: Equatable, Sendable {
        /// 从没存过（新装，或者还是旧版的路径数组）。
        case absent
        case entries([FavoriteEntry])
        /// 存了但整份读不出：能逐条认出来的放在 `recovered` 里，原数据由调用方另存一份。
        case unreadable(recovered: [FavoriteEntry])
    }

    public static func decode(_ data: Data?) -> Loaded {
        guard let data else { return .absent }
        if let entries = try? JSONDecoder().decode([FavoriteEntry].self, from: data) { return .entries(entries) }
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return .unreadable(recovered: []) }
        var recovered: [FavoriteEntry] = []
        for element in array where JSONSerialization.isValidJSONObject(element) {
            if let elementData = try? JSONSerialization.data(withJSONObject: element),
               let entry = try? JSONDecoder().decode(FavoriteEntry.self, from: elementData)
            {
                recovered.append(entry)
            }
        }
        return .unreadable(recovered: recovered)
    }

    public static func encode(_ entries: [FavoriteEntry]) -> Data? {
        try? JSONEncoder().encode(entries)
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
    /// `account` 是此刻的 Apple 账号：记着别的账号的条目不参与合并（决定第六节第 3 条）；账号认不出（nil）时只看条目本身。
    public static func syncRecords(_ entries: [FavoriteEntry], account: Data? = nil) -> [String: FavoriteSyncRecord] {
        var records: [String: FavoriteSyncRecord] = [:]
        for entry in entries {
            guard let record = entry.syncRecord, entry.belongs(to: account) else { continue }
            let key = record.key
            if let existing = records[key], existing.addedAt >= record.addedAt { continue }
            records[key] = record
        }
        return records
    }

    /// 把合并得出的本机改动套到条目上：先去掉这些键的 iCloud 条目，再加上新值（记在 `account` 名下）。本机条目不动。
    public static func applying(
        _ changes: [String: ThreeWayMerge.Change<FavoriteSyncRecord>], to entries: [FavoriteEntry], account: Data? = nil
    ) -> [FavoriteEntry] {
        guard !changes.isEmpty else { return entries }
        var result = entries.filter { entry in
            guard let record = entry.syncRecord, entry.belongs(to: account) else { return true }
            return changes[record.key] == nil
        }
        for (_, change) in changes.sorted(by: { $0.key < $1.key }) {
            if case .set(let record) = change { result.append(FavoriteEntry(record: record, account: account)) }
        }
        return result
    }

    /// 以云端为准：这个账号的 iCloud 条目整个换成云端的记录，本机条目和别的账号的不动。
    public static func replacingICloudEntries(
        of entries: [FavoriteEntry], with records: [String: FavoriteSyncRecord], account: Data? = nil
    ) -> [FavoriteEntry] {
        entries.filter { $0.syncRecord == nil || !$0.belongs(to: account) }
            + records.sorted(by: { $0.key < $1.key }).map { FavoriteEntry(record: $0.value, account: account) }
    }

    // MARK: 账号

    /// 按此刻的 Apple 账号整理 iCloud 条目（决定第六节第 3 条）。
    /// - Parameters:
    ///   - account: 此刻的账号；认不出（nil）时：确知换了号就去掉全部 iCloud 条目，否则不动。
    ///   - accountChanged: 确知换了 Apple 账号（KVS 报了换号、记下的账号和现在的不一样）。这时记不清账号的条目也算旧账号的，一起去掉；
    ///     不确知时，记不清账号的条目归到此刻的账号名下。
    /// 记着别的账号的条目一律去掉：它们指向旧账号的容器，留着会被当成这个账号的收藏同步上去。
    public static func reconcilingAccount(
        _ entries: [FavoriteEntry], account: Data?, accountChanged: Bool
    ) -> [FavoriteEntry] {
        guard let account else {
            return accountChanged ? entries.filter { $0.syncRecord == nil } : entries
        }
        return entries.compactMap { entry in
            guard entry.syncRecord != nil else { return entry }
            guard let owner = entry.account else {
                if accountChanged { return nil }
                var adopted = entry
                adopted.account = account
                return adopted
            }
            return SyncAccountIdentity.isSame(owner, account) ? entry : nil
        }
    }

    // MARK: 应用内改名、移动、删除

    /// 在 App 里改名、移动以后改写收藏的位置。iCloud 条目按规范身份比（NFC 加不区分大小写，决定第六节第 18 条），
    /// 云端记的写法和磁盘的大小写不同也对得上；本机条目按逻辑路径原样比。收藏时间、类型不变；搬进 iCloud 的条目记在 `account` 名下。
    /// - Parameter mappings: 旧逻辑路径 → 新逻辑路径（文件或文件夹，文件夹下面的跟着改）。
    public static func rewriting(
        _ entries: [FavoriteEntry], mappings: [String: String], roots: [ICloudRootMapping], account: Data? = nil
    ) -> [FavoriteEntry] {
        guard !mappings.isEmpty else { return entries }
        // 长的前缀先比：A/B 和 A 都改了时，A/B 下面的按 A/B 的改
        let iCloudMappings: [(old: String, new: String)] = mappings.compactMap { old, new in
            guard let canonical = ICloudFavoriteCodec.canonicalPath(forLogicalPath: old, roots: roots) else { return nil }
            return (canonical, new)
        }.sorted { $0.old.count > $1.old.count }
        var result: [FavoriteEntry] = []
        var moved: [FavoriteEntry] = []
        for entry in entries {
            var newLogicalPath: String?
            switch entry.location {
            case .workspace(let path):
                newLogicalPath = WorkspacePathMigration.rewritten(path, using: mappings)
            case .iCloud(let path):
                for mapping in iCloudMappings {
                    guard let rest = canonicalRemainder(of: path, under: mapping.old) else { continue }
                    newLogicalPath = rest.isEmpty ? mapping.new : mapping.new + "/" + rest
                    break
                }
            }
            guard let newLogicalPath else {
                result.append(entry)
                continue
            }
            let location = FavoriteLocation.forLogicalPath(newLogicalPath, roots: roots)
            guard location != entry.location else {
                result.append(entry)
                continue
            }
            moved.append(FavoriteEntry(
                location: location, isFolder: entry.isFolder, addedAt: entry.addedAt, account: entry.account ?? account
            ))
        }
        for entry in moved { result = adding(entry, to: result) }
        return result
    }

    /// 在 App 里删掉文件或文件夹以后去掉收藏：iCloud 条目按规范身份比，本机条目按逻辑路径原样比。
    public static func removing(
        under deletedPaths: [String], from entries: [FavoriteEntry], roots: [ICloudRootMapping]
    ) -> [FavoriteEntry] {
        let canonicalPrefixes = deletedPaths.compactMap { ICloudFavoriteCodec.canonicalPath(forLogicalPath: $0, roots: roots) }
        return entries.filter { entry in
            switch entry.location {
            case .workspace(let path):
                return !deletedPaths.contains { WorkspacePathMigration.matches(path, prefix: $0) }
            case .iCloud(let path):
                return !canonicalPrefixes.contains { canonicalRemainder(of: path, under: $0) != nil }
            }
        }
    }

    /// `path` 等于 `prefix` 或在它下面时，交回下面那一截（等于时为空）；按规范身份比，交回的那一截保留 `path` 原来的写法。
    static func canonicalRemainder(of path: String, under prefix: String) -> String? {
        let pathParts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let prefixParts = prefix.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !prefixParts.isEmpty, pathParts.count >= prefixParts.count else { return nil }
        for (a, b) in zip(pathParts, prefixParts)
        where FavoriteSyncKey.identity(ofCanonicalPath: a) != FavoriteSyncKey.identity(ofCanonicalPath: b) {
            return nil
        }
        return pathParts.dropFirst(prefixParts.count).joined(separator: "/")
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
