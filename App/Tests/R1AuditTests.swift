// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import Observation
import XCTest
@testable import MDMdE

// R1 审计（2026-12-19，基线 955c467）随附的用例，R1b 收进来作回归。改动只有两处：内存 KVS 不再标 `@MainActor`
// （协议搬进了 MarkdownCore，不带隔离）；两台设备同时用掉最后一个名额改按决定第六节第 7 条断言（800 是软上限，不删任何一方）。

/// 复用原有的内存KVS，额外模拟超过键数上限时拒绝新增。
private final class AuditStore: KeyValueCloudStoring {
    let kv = InMemoryCloudKVStore()
    var refused = 0
    var available = true
    var notificationObject: AnyObject? { nil }
    var allKeys: [String] { available ? kv.allKeys : [] }
    func bool(forKey key: String) -> Bool? { available ? kv.bool(forKey: key) : nil }
    func string(forKey key: String) -> String? { available ? kv.string(forKey: key) : nil }
    func double(forKey key: String) -> Double? { available ? kv.double(forKey: key) : nil }
    func dictionary(forKey key: String) -> [String: Any]? { available ? kv.dictionary(forKey: key) : nil }
    func set(_ value: Bool, forKey key: String) { if available { kv.set(value, forKey: key) } }
    func set(_ value: String, forKey key: String) { if available { kv.set(value, forKey: key) } }
    func set(_ value: Double, forKey key: String) { if available { kv.set(value, forKey: key) } }
    func set(_ value: [String: Any], forKey key: String) {
        guard available else { return }
        if kv.dictionaryStorage[key] == nil && kv.allKeys.count >= 1024 {
            refused += 1
            return
        }
        kv.set(value, forKey: key)
    }
    func removeObject(forKey key: String) { if available { kv.removeObject(forKey: key) } }
    func synchronize() -> Bool { available }
}

@MainActor
final class R1AuditTests: XCTestCase {
    @MainActor private final class Device {
        let defaults: UserDefaults
        let cloud = AuditStore()
        let docs: URL
        let accountA: Data
        let accountB: Data
        var changedIdentity: Data?
        init(test: XCTestCase) throws {
            let suite = "mdmde.audit.\(UUID().uuidString)"
            let url = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            docs = url
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            accountA = try NSKeyedArchiver.archivedData(withRootObject: "A" as NSString, requiringSecureCoding: true)
            accountB = try NSKeyedArchiver.archivedData(withRootObject: "mock-token" as NSString, requiringSecureCoding: true)
            test.addTeardownBlock {
                try? FileManager.default.removeItem(at: url)
                UserDefaults.standard.removePersistentDomain(forName: suite)
            }
        }
        func launch(identity: Data? = nil, drive: Bool = false) -> SharedAppStore {
            let sync = CloudPreferencesSync(cloudStore: cloud, defaults: defaults, deviceFamily: .phone, accountIdentity: { [weak self] in self?.changedIdentity ?? identity })
            let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: docs, initialICloudState: .loading)
            let service = drive ? ICloudSyncService(startsMetadataQuery: false, defaults: defaults, hasIdentityToken: { true }, containerResolver: { _ in nil }) : nil
            return SharedAppStore(store: store, defaults: defaults, iCloudSync: service, preferencesSync: sync)
        }
        func enable() {
            defaults.set(true, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
        }
    }

    func testLocalChoiceBelowLimitDoesNotLoseAnyEntries() throws {
        let d = try Device(test: self)
        d.defaults.set((0..<600).map { "iCloud:新\($0).md" }, forKey: "mdmde_favorites_v1")
        d.cloud.kv.putFavorites((0..<600).map { "旧\($0).md" })
        let s = d.launch()
        s.syncsPreferencesWithICloud = true
        XCTAssertEqual(s.preferencesSyncPrompt, .chooseSide)
        s.resolvePreferencesSync(.useLocal)
        XCTAssertEqual(s.favorites.count, 600)
        XCTAssertEqual(d.cloud.refused, 0)
        s.preferencesSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreQuotaViolationChange, changedKeys: [])
        s.handleAppDidBecomeActive()
        XCTAssertEqual(s.favorites.count, 600)
        XCTAssertEqual(d.cloud.kv.favoritePaths.count, 600)
    }

    func testDriveIdentityNotificationBeforeKVS() throws {
        let d = try Device(test: self)
        d.enable()
        d.cloud.kv.putFavorites(["甲.md"])
        let s = d.launch(identity: d.accountB, drive: true)
        XCTAssertEqual(s.favorites, ["iCloud:甲.md"])
        d.changedIdentity = d.accountA
        s.iCloudSync?.onIdentityDidChange?()
        XCTAssertTrue(s.favorites.isEmpty)
        // KVS换号通知还没到，先切回前台。
        s.handleAppDidBecomeActive()
        XCTAssertTrue(s.favorites.isEmpty)
        // KVS已换成新账号的内容，但还没交付AccountChange回调。
        d.cloud.kv.dictionaryStorage.removeAll()
        d.cloud.kv.putFavorites(["乙.md"])
        d.cloud.kv.writtenKeys.removeAll()
        s.editorPreferences.showsLineNumbers = true
        XCTAssertTrue(d.cloud.kv.writtenKeys.isEmpty)
        s.preferencesSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
        XCTAssertFalse(s.syncsPreferencesWithICloud)
    }

    func testUpgradeWithDriveAccountChangeBeforeFirstMerge() throws {
        let d = try Device(test: self)
        d.enable()
        d.defaults.set(Data(), forKey: CloudPreferencesSync.confirmedAccountDefaultsKey)
        d.defaults.set(d.accountA, forKey: ICloudSyncService.lastIdentityTokenDefaultsKey)
        d.defaults.set(["iCloud:甲的项目.md"], forKey: "mdmde_favorites_v1")
        d.cloud.kv.putFavorites(["乙.md"])
        let s = d.launch(identity: d.accountB, drive: true)
        XCTAssertFalse(s.favorites.contains("iCloud:甲的项目.md"))
        XCTAssertEqual(d.cloud.kv.favoritePaths, ["乙.md"])
        XCTAssertTrue(d.cloud.kv.writtenKeys.isEmpty)
    }

    func testConfirmedAccountMismatchWithoutSavedDriveToken() throws {
        let d = try Device(test: self)
        d.enable()
        d.defaults.set(d.accountA, forKey: CloudPreferencesSync.confirmedAccountDefaultsKey)
        d.defaults.set(["iCloud:甲的项目.md", "本地.md"], forKey: "mdmde_favorites_v1")
        let s = d.launch(identity: d.accountB, drive: true)
        XCTAssertEqual(s.preferencesSyncPrompt, .accountChanged)
        XCTAssertEqual(s.favorites, ["本地.md"])
        s.acknowledgePreferencesSyncPrompt(.accountChanged)
        s.syncsPreferencesWithICloud = true
        s.preferencesSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [])
        XCTAssertTrue(d.cloud.kv.favoritePaths.isEmpty)
    }

    func testUnreadableEntriesAreNotUserDeletions() throws {
        let d = try Device(test: self)
        d.enable()
        d.cloud.kv.putFavorites(["甲.md","乙.md"])
        let s = d.launch()
        XCTAssertEqual(s.favorites.count, 2)
        d.defaults.set(Data("[{}]".utf8), forKey: "mdmde_favoriteEntries_v2")
        let next = d.launch()
        XCTAssertEqual(d.cloud.kv.favoritePaths.count, 2)
        XCTAssertEqual(next.favorites.count, 2)
    }

    /// R1b 核对代码时补的一项：编辑器设置解码失败不能退回默认值再推上去，改掉别的设备的设置。
    func testUnreadableEditorPreferencesDoNotOverwriteTheCloud() throws {
        let d = try Device(test: self)
        d.enable()
        let key = SyncedPreferenceField.showsLineNumbers.kvsKey(for: .phone)
        let s = d.launch()
        s.editorPreferences.showsLineNumbers = true
        XCTAssertEqual(d.cloud.kv.boolStorage[key], true)
        d.defaults.set(Data("坏了".utf8), forKey: "mdmde_editorPrefs_v1")
        d.cloud.kv.writtenKeys.removeAll()
        let next = d.launch()
        XCTAssertTrue(next.editorPreferences.showsLineNumbers, "以云端为准套用一次")
        XCTAssertEqual(d.cloud.kv.boolStorage[key], true)
        XCTAssertTrue(d.cloud.kv.writtenDataKeys.isEmpty)
        XCTAssertEqual((d.defaults.array(forKey: "mdmde_unreadableEditorPrefs_v1") as? [Data])?.first, Data("坏了".utf8))
    }

    func testUnavailableStoreIsNotRemoteDeletion() throws {
        let d = try Device(test: self)
        d.enable()
        d.cloud.kv.putFavorites(["甲.md"])
        let s = d.launch()
        s.editorPreferences.showsLineNumbers = true
        XCTAssertEqual(s.favorites.count, 1)
        d.cloud.available = false
        s.handleAppDidBecomeActive()
        XCTAssertTrue(s.editorPreferences.showsLineNumbers)
        XCTAssertEqual(s.favorites.count, 1)
    }

    func testUpgradeRespectsExplicitCloudDefault() throws {
        let d = try Device(test: self)
        let s = d.launch()
        s.editorPreferences.showsLineNumbers = true
        let key = SyncedPreferenceField.showsLineNumbers.kvsKey(for: .phone)
        d.cloud.kv.boolStorage[key] = false
        d.enable()
        XCTAssertNil(d.defaults.data(forKey: CloudPreferencesSync.preferencesBaselineDefaultsKey))
        let next = d.launch()
        XCTAssertFalse(next.editorPreferences.showsLineNumbers)
        XCTAssertEqual(d.cloud.kv.boolStorage[key], false)
    }

    func testFileRowObservesMembership() throws {
        let d = try Device(test: self)
        let s = d.launch()
        let w = WindowModel(shared: s, isPrimaryWindow: false)
        let change = expectation(description: "文件行的星标应能观察到收藏改变")
        withObservationTracking {
            XCTAssertFalse(w.isFavorite("本地.md"))
        } onChange: { change.fulfill() }
        w.toggleFavorite("本地.md")
        XCTAssertTrue(w.isFavorite("本地.md"))
        wait(for: [change], timeout: 0.1)
    }

    func testColdStartLimitNoticeReachesWindow() throws {
        let d = try Device(test: self)
        d.enable()
        d.defaults.set((0...800).map { "iCloud:甲\($0).md" }, forKey: "mdmde_favorites_v1")
        let s = d.launch()
        XCTAssertEqual(d.cloud.kv.favoritePaths.count, 800)
        XCTAssertEqual(s.favorites.count, 801)
        s.handleAppDidBecomeActive()
        XCTAssertTrue(s.currentNotice?.notice.message.contains("800") == true)
        // 没在窗口里露出来就结束了，不算提示过；露出来过，下次不再说
        let again = d.launch()
        XCTAssertTrue(again.currentNotice?.notice.message.contains("800") == true)
        again.noticeWasSeen(try XCTUnwrap(again.currentNotice?.id))
        XCTAssertNil(d.launch().currentNotice)
    }
}

extension R1AuditTests {
    /// 和WindowModel一致，先等实际文件操作完成，然后把结果通知所有窗口。
    private func fileOperation(remoteName: String, rename: Bool) async throws {
        let d = try Device(test: self)
        let dir = d.docs.appending(path: "Container/Documents", directoryHint: .isDirectory)
        let local = d.docs.appending(path: "Local", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appending(path: "笔记"), withIntermediateDirectories: true)
        try Data("正文".utf8).write(to: dir.appending(path: "笔记/README.md"))
        d.enable()
        d.cloud.kv.putFavorites(["笔记/" + remoteName])
        let sync = CloudPreferencesSync(cloudStore: d.cloud, defaults: d.defaults, deviceFamily: .phone, accountIdentity: { nil })
        let store = WorkspaceStore(defaults: d.defaults, documentsDirectoryURL: local, iCloudDocumentsDirectoryURL: dir)
        let s = SharedAppStore(store: store, defaults: d.defaults, preferencesSync: sync)
        let old = "iCloud:笔记/README.md"
        XCTAssertEqual(s.favorites, [old])
        XCTAssertTrue(store.isFile(old))
        if rename {
            let new = try await s.sessions.withClosedDocuments(at: [old]) {
                try await store.rename(path: old, to: "新版.md")
            }
            s.publishInternalRewrites([old: new])
            XCTAssertTrue(store.isFile(new))
            XCTAssertEqual(s.favorites, [new])
            XCTAssertEqual(d.cloud.kv.favoritePaths, ["笔记/新版.md"])
        } else {
            let result = try await s.sessions.withClosedDocuments(at: [old]) {
                try await store.trashOrDelete(paths: [old], permanently: true)
            }
            for path in result.deletedPaths { s.publishInternalDelete(path) }
            XCTAssertFalse(store.isFile(old))
            XCTAssertEqual(s.favorites, [])
            XCTAssertEqual(d.cloud.kv.favoritePaths, [])
        }
    }

    func testRenameWithDifferentCase() async throws {
        try await fileOperation(remoteName: "Readme.md", rename: true)
    }
    func testDeleteWithDifferentCase() async throws {
        try await fileOperation(remoteName: "Readme.md", rename: false)
    }
    func testControlSameCase() async throws {
        try await fileOperation(remoteName: "README.md", rename: true)
        try await fileOperation(remoteName: "README.md", rename: false)
    }
    func testControlIndependentEditsAndRelaunchAfterDeletion() throws {
        let a = try Device(test: self)
        let b = try Device(test: self)
        a.enable()
        b.enable()
        let s1 = a.launch()
        let s2 = b.launch()
        s1.toggleFavorite("iCloud:甲.md")
        s2.toggleFavorite("iCloud:乙.md")
        a.cloud.kv.dictionaryStorage.merge(b.cloud.kv.dictionaryStorage) { _, v in v }
        b.cloud.kv.dictionaryStorage = a.cloud.kv.dictionaryStorage
        s1.handleAppDidBecomeActive()
        s2.handleAppDidBecomeActive()
        XCTAssertEqual(Set(s1.favorites), ["iCloud:甲.md", "iCloud:乙.md"])
        XCTAssertEqual(Set(s2.favorites), Set(s1.favorites))
        s1.toggleFavorite("iCloud:甲.md")
        b.cloud.kv.dictionaryStorage = a.cloud.kv.dictionaryStorage
        let relaunched = b.launch()
        XCTAssertEqual(relaunched.favorites, ["iCloud:乙.md"])
    }
    func testTwoDevicesUseLastSlotConcurrently() throws {
        let a = try Device(test: self)
        let b = try Device(test: self)
        a.enable()
        b.enable()
        a.cloud.kv.putFavorites((1...799).map { "档案\($0).md" })
        b.cloud.kv.dictionaryStorage = a.cloud.kv.dictionaryStorage
        let s1 = a.launch()
        let s2 = b.launch()
        s1.toggleFavorite("iCloud:甲.md")
        s2.toggleFavorite("iCloud:乙.md")
        XCTAssertEqual(a.cloud.kv.dictionaryStorage.count, 800)
        XCTAssertEqual(b.cloud.kv.dictionaryStorage.count, 800)
        a.cloud.kv.dictionaryStorage.merge(b.cloud.kv.dictionaryStorage) { _, v in v }
        b.cloud.kv.dictionaryStorage = a.cloud.kv.dictionaryStorage
        s1.handleAppDidBecomeActive()
        s2.handleAppDidBecomeActive()
        // 决定第六节第 7 条：两台同时新增可以略超 800，不删任何一方；硬限制按全部键数核对
        XCTAssertEqual(s1.favorites.count, 801)
        XCTAssertEqual(s2.favorites.count, 801)
        XCTAssertEqual(a.cloud.kv.favoritePaths.count, 801)
        XCTAssertEqual(b.cloud.kv.favoritePaths.count, 801)
        XCTAssertLessThanOrEqual(a.cloud.kv.allKeys.count, 1000)
        XCTAssertLessThanOrEqual(b.cloud.kv.allKeys.count, 1000)
    }
}
