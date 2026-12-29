// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import Observation
import XCTest
@testable import MDMdE

// R1 审计（2026-12-19，基线 955c467）随附的用例，R1b 收进来作回归。留下的都是 App 接线：换号、设置增减、读不出。
// 只考合并规则的几条，包里 `PreferencesSyncEngineTests` 有同样的场景。

@MainActor
final class R1AuditTests: XCTestCase {
    @MainActor private final class Device {
        let defaults: UserDefaults
        let cloud = InMemoryCloudKVStore()
        let docs: URL
        let accountA: Data
        let accountB: Data
        var changedIdentity: Data?
        init(test: XCTestCase) throws {
            let suite = "mdmde.audit.\(UUID().uuidString)"
            let url = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            docs = url
            defaults = MemoryDefaults()
            accountA = try NSKeyedArchiver.archivedData(withRootObject: "A" as NSString, requiringSecureCoding: true)
            accountB = try NSKeyedArchiver.archivedData(withRootObject: "mock-token" as NSString, requiringSecureCoding: true)
            test.addTeardownBlock {
                try? FileManager.default.removeItem(at: url)
            }
        }
        func launch(identity: Data? = nil, drive: Bool = false) -> SharedAppStore {
            let sync = CloudPreferencesSync(cloudStore: cloud, defaults: defaults, deviceFamily: .phone, accountIdentity: { [weak self] in self?.changedIdentity ?? identity })
            let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: docs, initialICloudState: .loading)
            let service = drive ? ICloudSyncService(startsMetadataQuery: false, defaults: defaults, hasIdentityToken: { true }, containerResolver: { _ in nil }) : nil
            return SharedAppStore(store: store, defaults: defaults, iCloudSync: service, preferencesSync: sync)
        }
        /// 当成一直在同步的设备。
        func enable() { defaults.markAsSyncing(with: cloud) }
    }

    func testDriveIdentityNotificationBeforeKVS() throws {
        let d = try Device(test: self)
        d.enable()
        d.cloud.putFavorites(["甲.md"])
        let s = d.launch(identity: d.accountB, drive: true)
        XCTAssertEqual(s.favorites, ["iCloud://甲.md"])
        d.changedIdentity = d.accountA
        s.iCloudSync?.onIdentityDidChange?()
        XCTAssertTrue(s.favorites.isEmpty)
        // KVS换号通知还没到，先切回前台。
        s.handleAppDidBecomeActive()
        XCTAssertTrue(s.favorites.isEmpty)
        // KVS已换成新账号的内容，但还没交付AccountChange回调。
        d.cloud.dictionaryStorage.removeAll()
        d.cloud.putFavorites(["乙.md"])
        d.cloud.writtenKeys.removeAll()
        s.editorPreferences.showsLineNumbers = true
        XCTAssertTrue(d.cloud.writtenKeys.isEmpty)
        s.preferencesSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreAccountChange, changedKeys: [])
        XCTAssertFalse(s.syncsPreferencesWithICloud)
    }

    func testDriveAccountChangeBeforeFirstMerge() throws {
        let d = try Device(test: self)
        d.enable()
        d.defaults.set(d.accountA, forKey: ICloudSyncService.lastIdentityTokenDefaultsKey)
        d.defaults.saveFavorites(["iCloud://甲的项目.md"])
        d.cloud.putFavorites(["乙.md"])
        let s = d.launch(identity: d.accountB, drive: true)
        XCTAssertFalse(s.favorites.contains("iCloud://甲的项目.md"))
        XCTAssertEqual(d.cloud.favoritePaths, ["乙.md"])
        XCTAssertTrue(d.cloud.writtenKeys.isEmpty)
    }

    func testConfirmedAccountMismatchWithoutSavedDriveToken() throws {
        let d = try Device(test: self)
        d.enable()
        d.defaults.set(d.accountA, forKey: CloudPreferencesSync.confirmedAccountDefaultsKey)
        d.defaults.saveFavorites(["iCloud://甲的项目.md", "本地.md"])
        let s = d.launch(identity: d.accountB, drive: true)
        XCTAssertEqual(s.preferencesSyncPrompt, .accountChanged)
        XCTAssertEqual(s.favorites, ["本地.md"])
        s.acknowledgePreferencesSyncPrompt(.accountChanged)
        s.syncsPreferencesWithICloud = true
        s.preferencesSync?.handleExternalChange(reason: NSUbiquitousKeyValueStoreInitialSyncChange, changedKeys: [])
        XCTAssertTrue(d.cloud.favoritePaths.isEmpty)
    }

    func testUnreadableEntriesAreNotUserDeletions() throws {
        let d = try Device(test: self)
        d.enable()
        d.cloud.putFavorites(["甲.md","乙.md"])
        let s = d.launch()
        XCTAssertEqual(s.favorites.count, 2)
        d.defaults.set(Data("[{}]".utf8), forKey: "mdmde_favoriteEntries_v2")
        let next = d.launch()
        XCTAssertEqual(d.cloud.favoritePaths.count, 2)
        XCTAssertEqual(next.favorites.count, 2)
    }

    /// R1b 核对代码时补的一项：编辑器设置解码失败不能退回默认值再推上去，改掉别的设备的设置。
    func testUnreadableEditorPreferencesDoNotOverwriteTheCloud() throws {
        let d = try Device(test: self)
        d.enable()
        let key = SyncedPreferenceField.showsLineNumbers.kvsKey(for: .phone)
        let s = d.launch()
        s.editorPreferences.showsLineNumbers = true
        XCTAssertEqual(d.cloud.boolStorage[key], true)
        d.defaults.set(Data("坏了".utf8), forKey: "mdmde_editorPrefs_v1")
        d.cloud.writtenKeys.removeAll()
        let next = d.launch()
        XCTAssertTrue(next.editorPreferences.showsLineNumbers, "以云端为准套用一次")
        XCTAssertEqual(d.cloud.boolStorage[key], true)
        XCTAssertTrue(d.cloud.writtenDataKeys.isEmpty)
        XCTAssertEqual((d.defaults.array(forKey: "mdmde_unreadableEditorPrefs_v1") as? [Data])?.first, Data("坏了".utf8))
    }

    /// 去掉了的设置还留在本机、基线和云端里：别的设置照样读得出、接着同步，云端那个键不动，没更新的设备还在用。
    func testRemovedSettingsLeftInSavedDataAreIgnored() throws {
        let d = try Device(test: self)
        d.enable()
        let s = d.launch()
        s.editorPreferences.fontSizeOffset = 3
        s.editorPreferences.maxLineWidth = 820
        let removedKey = "mdmde_p_phone_opensFileLinksInNewTab"
        func edit(_ key: String, _ change: (inout [String: Any]) throws -> Void) throws {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(d.defaults.data(forKey: key), key)) as? [String: Any])
            try change(&object)
            d.defaults.set(try JSONSerialization.data(withJSONObject: object), forKey: key)
        }
        try edit("mdmde_editorPrefs_v1") { $0["opensFileLinksInNewTab"] = false }
        try edit(CloudPreferencesSync.preferencesBaselineDefaultsKey) {
            var values = try XCTUnwrap($0["values"] as? [String: Any])
            values["opensFileLinksInNewTab"] = ["bool": ["_0": false]]
            $0["values"] = values
        }
        d.cloud.boolStorage[removedKey] = false
        // 别的设备同时改了一项
        d.cloud.boolStorage[SyncedPreferenceField.usesOLEDBlack.kvsKey(for: .phone)] = true
        d.cloud.writtenKeys.removeAll()

        let next = d.launch()
        XCTAssertEqual(next.editorPreferences, EditorPreferences(fontSizeOffset: 3, maxLineWidth: 820, usesOLEDBlack: true))
        XCTAssertNil(d.defaults.array(forKey: "mdmde_unreadableEditorPrefs_v1"), "不能当成读不出")
        XCTAssertNil(next.preferencesSyncPrompt)
        XCTAssertTrue(d.cloud.writtenDataKeys.isEmpty, "没有要往云端写的")
        next.editorPreferences.fontSizeOffset = 1
        XCTAssertEqual(d.cloud.writtenDataKeys, [SyncedPreferenceField.fontSizeOffset.kvsKey(for: .phone)])
        XCTAssertEqual(d.cloud.boolStorage[removedKey], false, "没更新的设备还在用")
    }

    /// 存着的选项认不出：那一项用默认值，存在一起的字号、行号照旧，不当成整份读不出。
    func testUnknownOptionsFallBackWithoutLosingTheOthers() throws {
        let d = try Device(test: self)
        d.defaults.set("认不出", forKey: "mdmde_previewMode_v1")
        d.defaults.set(NavButtonBehavior.switchTab.rawValue, forKey: "mdmde_navBehavior_v1")
        let s = d.launch(), key = "mdmde_editorPrefs_v1"
        XCTAssertEqual(s.previewMode, .auto)
        XCTAssertEqual(s.navBehavior, .switchTab)
        s.editorPreferences = EditorPreferences(showsLineNumbers: true, fontSizeOffset: 3, theme: .dark)
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(d.defaults.data(forKey: key))) as? [String: Any])
        saved["theme"] = "认不出"
        d.defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: key)
        XCTAssertEqual(d.launch().editorPreferences, EditorPreferences(showsLineNumbers: true, fontSizeOffset: 3))
        XCTAssertNil(d.defaults.array(forKey: "mdmde_unreadableEditorPrefs_v1"), "不能当成读不出")
    }

    /// 同步认得 App 里的每一个选项。漏了哪个，别的设备选了它，这台收不到。
    func testSyncRecognizesEveryOption() {
        let options: [(SyncedPreferenceField, [String])] = [
            (.themeRaw, AppTheme.allCases.map(\.rawValue)), (.previewModeRaw, PreviewMode.allCases.map(\.rawValue)),
            (.navBehaviorRaw, NavButtonBehavior.allCases.map(\.rawValue)), (.fileTreeOpenBehaviorRaw, OpenPlacement.allCases.map(\.rawValue)),
            (.imagePasteFormatRaw, ImagePasteFormat.allCases.map(\.rawValue)),
            (.defaultCreateLocationRaw, DefaultCreateLocation.allCases.map(\.rawValue)),
            (.copyPathStyleRaw, CopyPathStyle.allCases.map(\.rawValue)),
            (.listBulletRaw, ListFormat.Bullet.allCases.map(\.rawValue)), (.listIndentationRaw, ListFormat.Indentation.allCases.map(\.rawValue)),
        ]
        for (field, values) in options {
            for value in values {
                XCTAssertEqual(SyncedPreferencesPayload.normalizedValue(.string(value), for: field), .string(value), "\(field)")
            }
            XCTAssertNil(SyncedPreferencesPayload.normalizedValue(.string("认不出"), for: field), "\(field)")
        }
    }

    /// 「默认打开方式」是 0.6.0 加的，存下的编辑器设置里可以没有这一项，别的照样读得出。选了预览，重开还在，也同步出去。
    func testEditorPreferencesSavedBeforeOpeningInPreviewStillLoad() throws {
        let d = try Device(test: self)
        d.enable()
        let s = d.launch(), key = "mdmde_editorPrefs_v1"
        s.editorPreferences.fontSizeOffset = 3
        s.editorPreferences.defaultOpening = .lineNumbers
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(d.defaults.data(forKey: key))) as? [String: Any])
        XCTAssertNotNil(saved.removeValue(forKey: "opensInPreview"))
        d.defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: key)

        let next = d.launch()
        XCTAssertEqual(next.editorPreferences, EditorPreferences(showsLineNumbers: true, fontSizeOffset: 3))
        XCTAssertNil(d.defaults.array(forKey: "mdmde_unreadableEditorPrefs_v1"), "不能当成读不出")
        next.editorPreferences.defaultOpening = .preview
        XCTAssertEqual(d.cloud.boolStorage[SyncedPreferenceField.opensInPreview.kvsKey(for: .phone)], true)
        XCTAssertEqual(d.cloud.boolStorage[SyncedPreferenceField.showsLineNumbers.kvsKey(for: .phone)], false)
        XCTAssertEqual(d.launch().editorPreferences.defaultOpening, .preview)
    }

    /// 列表的写法、格式栏循环到几级也是后来加的，同上。选了以后重开还在，也同步出去。
    func testEditorPreferencesSavedBeforeListFormatsStillLoad() throws {
        let d = try Device(test: self)
        d.enable()
        let s = d.launch(), key = "mdmde_editorPrefs_v1"
        s.editorPreferences.fontSizeOffset = 3
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(d.defaults.data(forKey: key))) as? [String: Any])
        for name in ["listBullet", "listIndentation", "headingDepth", "bulletDepth"] { XCTAssertNotNil(saved.removeValue(forKey: name), name) }
        d.defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: key)

        let next = d.launch()
        XCTAssertEqual(next.editorPreferences, EditorPreferences(fontSizeOffset: 3))
        XCTAssertNil(d.defaults.array(forKey: "mdmde_unreadableEditorPrefs_v1"), "不能当成读不出")
        next.editorPreferences.listFormat = ListFormat(bullet: .asterisk, indentation: .fourSpaces)
        next.editorPreferences.headingDepth = 6
        next.editorPreferences.bulletDepth = 3
        XCTAssertEqual(d.cloud.stringStorage[SyncedPreferenceField.listBulletRaw.kvsKey(for: .phone)], "*")
        XCTAssertEqual(d.cloud.stringStorage[SyncedPreferenceField.listIndentationRaw.kvsKey(for: .phone)], "fourSpaces")
        XCTAssertEqual(d.cloud.doubleStorage[SyncedPreferenceField.headingDepth.kvsKey(for: .phone)], 6)
        XCTAssertEqual(d.launch().editorPreferences, next.editorPreferences)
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
        d.defaults.saveFavorites((0...800).map { "iCloud://甲\($0).md" })
        let s = d.launch()
        XCTAssertEqual(d.cloud.favoritePaths.count, 800)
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
        d.cloud.putFavorites(["笔记/" + remoteName])
        let sync = CloudPreferencesSync(cloudStore: d.cloud, defaults: d.defaults, deviceFamily: .phone, accountIdentity: { nil })
        let store = WorkspaceStore(defaults: d.defaults, documentsDirectoryURL: local, iCloudDocumentsDirectoryURL: dir)
        let s = SharedAppStore(store: store, defaults: d.defaults, preferencesSync: sync)
        let old: WorkspacePath = "iCloud://笔记/README.md"
        XCTAssertEqual(s.favorites, [old])
        XCTAssertTrue(store.isFile(old))
        if rename {
            let new = try await s.sessions.withClosedDocuments(at: [old]) {
                try await store.rename(path: old, to: "新版.md")
            }
            s.publishInternalRewrites([old: new])
            XCTAssertTrue(store.isFile(new))
            XCTAssertEqual(s.favorites, [new])
            XCTAssertEqual(d.cloud.favoritePaths, ["笔记/新版.md"])
        } else {
            let result = try await s.sessions.withClosedDocuments(at: [old]) {
                try await store.trashOrDelete(paths: [old], permanently: true)
            }
            for path in result.deletedPaths { s.publishInternalDelete(path) }
            XCTAssertFalse(store.isFile(old))
            XCTAssertEqual(s.favorites, [])
            XCTAssertEqual(d.cloud.favoritePaths, [])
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
        s1.toggleFavorite("iCloud://甲.md")
        s2.toggleFavorite("iCloud://乙.md")
        a.cloud.dictionaryStorage.merge(b.cloud.dictionaryStorage) { _, v in v }
        b.cloud.dictionaryStorage = a.cloud.dictionaryStorage
        s1.handleAppDidBecomeActive()
        s2.handleAppDidBecomeActive()
        XCTAssertEqual(Set(s1.favorites), ["iCloud://甲.md", "iCloud://乙.md"])
        XCTAssertEqual(Set(s2.favorites), Set(s1.favorites))
        s1.toggleFavorite("iCloud://甲.md")
        b.cloud.dictionaryStorage = a.cloud.dictionaryStorage
        let relaunched = b.launch()
        XCTAssertEqual(relaunched.favorites, ["iCloud://乙.md"])
    }
}
