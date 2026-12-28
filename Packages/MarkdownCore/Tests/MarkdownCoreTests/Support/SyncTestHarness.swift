// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 同步的多设备假环境（R1b）：每个 Apple 账号一台「服务器」，每台设备一份 KVS 本机缓存加待上传队列。
// 能注入延迟和乱序（上传、下载、通知分开由测试驱动）、超限（服务器和本机缓存都按键数拒新增）、换账号、缓存未加载、存储不可用。
// 设备这一层照 App 的接线写（`SharedAppStore` 里同样调用 `FavoriteEntries` 的这几个函数）。

import Foundation
@testable import MarkdownCore

final class MemoryDefaults: SyncDefaultsStoring {
    var storage: [String: Any] = [:]
    func object(forKey defaultName: String) -> Any? { storage[defaultName] }
    func data(forKey defaultName: String) -> Data? { storage[defaultName] as? Data }
    func bool(forKey defaultName: String) -> Bool { storage[defaultName] as? Bool ?? false }
    func set(_ value: Any?, forKey defaultName: String) { storage[defaultName] = value }
    func removeObject(forKey defaultName: String) { storage[defaultName] = nil }
}

/// 一个 Apple 账号在 iCloud 上的 KVS。
final class FakeServer {
    let name: String
    let hardLimit: Int
    var values: [String: Any] = [:]

    init(name: String, hardLimit: Int) {
        self.name = name
        self.hardLimit = hardLimit
    }

    var favoritePaths: Set<String> {
        Set(values.compactMap { key, value in
            FavoriteSyncKey.isFavoriteKey(key) ? FavoriteSyncRecord(propertyList: value)?.path : nil
        })
    }

    var favoriteIdentities: Set<String> { Set(favoritePaths.map(FavoriteSyncKey.identity(ofCanonicalPath:))) }

    /// 模拟别的设备写进来的收藏。
    func putFavorites(_ paths: [String], newest: Double = 1_000) {
        for (i, path) in paths.enumerated() {
            let record = FavoriteSyncRecord(path: path, isFolder: false, addedAt: newest - Double(i))
            values[record.key] = record.propertyList
        }
    }
}

/// 一台设备上的 KVS：读写都在本机缓存上，写入另外排队等上传。
final class FakeKVS: KeyValueCloudStoring {
    var server: FakeServer
    var cache: [String: Any] = [:]
    var uploads: [(key: String, value: Any?)] = []
    /// 缓存还没从服务器加载过（新装、刚换账号）。
    var isLoaded = false
    /// 存储不可用：读不到任何东西，写入丢掉，`synchronize()` 失败。
    var isAvailable = true
    /// 本机缓存的键数上限（超过时 `set` 不加入存储，和头文件说的一样）。
    var localLimit: Int
    private(set) var refusedWrites = 0
    /// 这台设备自己的写入让缓存最多到过多少个键。
    private(set) var peakOwnKeyCount = 0
    private(set) var writtenKeys: [String] = []

    init(server: FakeServer, localLimit: Int) {
        self.server = server
        self.localLimit = localLimit
    }

    func bool(forKey key: String) -> Bool? { isAvailable ? cache[key] as? Bool : nil }
    func double(forKey key: String) -> Double? { isAvailable ? cache[key] as? Double : nil }
    func string(forKey key: String) -> String? { isAvailable ? cache[key] as? String : nil }
    func dictionary(forKey key: String) -> [String: Any]? { isAvailable ? cache[key] as? [String: Any] : nil }
    func set(_ value: Bool, forKey key: String) { write(value, key) }
    func set(_ value: Double, forKey key: String) { write(value, key) }
    func set(_ value: String, forKey key: String) { write(value, key) }
    func set(_ dictionary: [String: Any], forKey key: String) { write(dictionary, key) }
    func removeObject(forKey key: String) {
        guard isAvailable else { return }
        cache[key] = nil
        uploads.append((key, nil))
        writtenKeys.append(key)
    }
    var allKeys: [String] { isAvailable ? Array(cache.keys) : [] }
    func synchronize() -> Bool { isAvailable }
    var notificationObject: AnyObject? { nil }

    private func write(_ value: Any, _ key: String) {
        guard isAvailable else { return }
        if cache[key] == nil, cache.count >= localLimit {
            refusedWrites += 1
            return
        }
        cache[key] = value
        uploads.append((key, value))
        writtenKeys.append(key)
        peakOwnKeyCount = max(peakOwnKeyCount, cache.count)
    }

    /// 把排队的写入按先后送到服务器。服务器满了拒新增；交回有没有被拒。
    @discardableResult
    func upload() -> Bool {
        var refused = false
        for (key, value) in uploads {
            if let value {
                if server.values[key] == nil, server.values.count >= server.hardLimit {
                    refused = true
                    continue
                }
                server.values[key] = value
            } else {
                server.values[key] = nil
            }
        }
        uploads.removeAll()
        return refused
    }

    /// 缓存换成服务器此刻的内容（还没上传的本机写入保留在上面）。交回是不是第一次加载。
    @discardableResult
    func download() -> Bool {
        let first = !isLoaded
        var next = server.values
        for (key, value) in uploads { next[key] = value }
        cache = next
        isLoaded = true
        return first
    }

    /// 换账号：缓存清空、还没加载，排队的写入作废（系统换号时丢掉旧账号的本机缓存）。
    func switchAccount(to server: FakeServer) {
        self.server = server
        cache = [:]
        uploads = []
        isLoaded = false
    }
}

/// 一台设备：照 App 的接线把同步引擎接到本机的收藏条目和设置上。
final class FakeDevice {
    static let entriesKey = "test.favoriteEntries"
    static let unreadableKey = "test.localUnreadable"
    static let lastIdentityKey = "test.lastIdentity"

    let name: String
    /// 同一设备的文件系统和假时钟供跨服务时序测试使用，纯同步测试按需创建。
    @MainActor lazy var files = MemoryFileSystem()
    let defaults = MemoryDefaults()
    let kvs: FakeKVS
    let limits: PreferencesSyncEngine.Limits
    var identity: Data?
    private(set) var engine: PreferencesSyncEngine!
    private(set) var entries: [FavoriteEntry] = []
    var preferences = SyncedPreferencesPayload()
    private(set) var notices: [PreferencesSyncEngine.Notice] = []
    private var clock: Double = 10_000

    init(name: String, server: FakeServer, identity: Data?, limits: PreferencesSyncEngine.Limits, localLimit: Int) {
        self.name = name
        self.identity = identity
        self.limits = limits
        self.kvs = FakeKVS(server: server, localLimit: localLimit)
    }

    /// 当成一直在同步的设备，第一次 `launch()` 以前调。
    func startSyncing() { markAsSyncing(defaults, with: kvs.server, account: identity) }

    var isLocalUnreadable: Bool { defaults.bool(forKey: Self.unreadableKey) }

    /// 本机此刻能看到的 iCloud 收藏（属于此刻账号的）。
    var favoritePaths: Set<String> {
        Set(entries.filter { $0.belongs(to: identity) }.compactMap { $0.syncRecord?.path })
    }

    var favoriteIdentities: Set<String> { Set(favoritePaths.map(FavoriteSyncKey.identity(ofCanonicalPath:))) }

    /// 启动（或重启）：读本机条目，读不出另存并做标记；照 App 的顺序先清旧账号的条目，再开始合并。
    func launch() {
        switch FavoriteEntryStorage.decode(defaults.data(forKey: Self.entriesKey)) {
        case .absent: entries = []
        case .entries(let loaded), .withoutUnknownLocal(let loaded): entries = loaded
        case .unreadable(let recovered):
            entries = recovered
            defaults.set(true, forKey: Self.unreadableKey)
        }
        let engine = PreferencesSyncEngine(
            cloudStore: kvs, defaults: defaults, deviceFamily: .phone,
            accountIdentity: { [unowned self] in identity }, limits: limits,
            makeMarker: { [unowned self] in "\(name)-\(clock)" }
        )
        self.engine = engine
        engine.localSnapshotProvider = { [unowned self] in
            PreferencesSyncEngine.LocalSnapshot(
                preferences: preferences,
                favorites: FavoriteEntries.syncRecords(entries, account: identity),
                isReadable: !isLocalUnreadable
            )
        }
        engine.onApplyRemotePreferences = { [unowned self] in preferences = $0 }
        engine.onApplyRemoteFavorites = { [unowned self] changes in
            setEntries(FavoriteEntries.applying(changes, to: entries, account: identity))
        }
        engine.onAdoptCloudState = { [unowned self] cloudPreferences, records in
            preferences = cloudPreferences
            setEntries(FavoriteEntries.replacingICloudEntries(of: entries, with: records, account: identity))
        }
        engine.onAccountChanged = { [unowned self] in
            setEntries(FavoriteEntries.reconcilingAccount(entries, account: identity, accountChanged: true))
        }
        engine.onLocalStateConfirmed = { [unowned self] in
            guard isLocalUnreadable else { return }
            defaults.removeObject(forKey: Self.unreadableKey)
            persist()
        }
        engine.onNotice = { [unowned self] notice in
            notices.append(notice)
            self.engine.noticeWasShown(notice)
        }
        engine.checkAccountAtLaunch(previousIdentity: defaults.data(forKey: Self.lastIdentityKey))
        setEntries(FavoriteEntries.reconcilingAccount(
            entries, account: identity, accountChanged: engine.accountChangedAtLaunch
        ))
        rememberIdentity()
        engine.start()
    }

    func rememberIdentity() {
        if let identity { defaults.set(identity, forKey: Self.lastIdentityKey) } else { defaults.removeObject(forKey: Self.lastIdentityKey) }
    }

    private func setEntries(_ next: [FavoriteEntry]) {
        guard next != entries else { return }
        entries = next
        persist()
    }

    private func persist() {
        // 读不出的数据另存过以后，新写进去的是好的；标记留到和云端对上为止
        defaults.set(FavoriteEntryStorage.encode(entries), forKey: Self.entriesKey)
    }

    // MARK: 用户操作

    func toggleFavorite(_ path: String) {
        let path: WorkspacePath = "iCloud://\(path)"
        if let entry = entries.first(where: { $0.syncRecord?.key == FavoriteSyncKey.key(forCanonicalPath: path.inner) && $0.belongs(to: identity) }) {
            setEntries(FavoriteEntries.removing(entry, from: entries))
        } else {
            clock += 1
            let addedAt = FavoriteEntries.nextAddedAt(now: clock, entries: entries)
            setEntries(FavoriteEntries.adding(FavoriteEntry(path: path, isFolder: false, addedAt: addedAt, account: identity), to: entries))
        }
        engine.localStateDidChange()
    }

    /// 在 App 里改名：`from` 是磁盘上的写法（可能和收藏记的大小写不同）。
    func renameFavorite(from: String, to: String) {
        setEntries(FavoriteEntries.rewriting(
            entries, mappings: ["iCloud://\(from)": "iCloud://\(to)"], account: identity
        ))
        engine.localStateDidChange()
    }

    func deleteFile(_ path: String) {
        setEntries(FavoriteEntries.removing(under: ["iCloud://\(path)"], from: entries))
        engine.localStateDidChange()
    }

    func setShowsLineNumbers(_ value: Bool) {
        preferences.showsLineNumbers = value
        engine.localStateDidChange()
    }

    /// 把本机条目写坏：下次启动读不出。
    func corruptLocalEntries() {
        defaults.set(Data("[{}]".utf8), forKey: Self.entriesKey)
    }

    func enableSync() {
        if engine.hasPendingAccountChangedNotice { engine.clearAccountChangedNotice() }
        engine.enable()
    }

    // MARK: 网络

    /// 上传、下载各一次，并把相应的通知交给引擎。
    func syncNow() {
        let refused = kvs.upload()
        let first = kvs.download()
        if refused { engine.handleExternalChange(.quotaViolation) }
        engine.handleExternalChange(first ? .initialSync : .serverChange)
    }
}

/// 偏好里写成和 `server` 同步过的样子：开关开着，账号确认过，基线是空的（上次合并完两边都没有收藏，设置都是默认值）。
func markAsSyncing(_ defaults: MemoryDefaults, with server: FakeServer, account: Data?) {
    let marker = server.values[PreferencesSyncEngine.cloudMarkerKey] as? String ?? "上次的标记"
    server.values[PreferencesSyncEngine.cloudMarkerKey] = marker
    defaults.set(true, forKey: PreferencesSyncEngine.syncEnabledDefaultsKey)
    defaults.set(account ?? Data(), forKey: PreferencesSyncEngine.confirmedAccountDefaultsKey)
    defaults.set(Data(#"{"marker":"\#(marker)","values":{}}"#.utf8), forKey: PreferencesSyncEngine.preferencesBaselineDefaultsKey)
    defaults.set(Data(#"{"marker":"\#(marker)","records":{}}"#.utf8), forKey: PreferencesSyncEngine.favoritesBaselineDefaultsKey)
}

func archivedIdentity(_ name: String) -> Data {
    (try? NSKeyedArchiver.archivedData(withRootObject: name as NSString, requiringSecureCoding: true)) ?? Data()
}
