// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 外部文件夹的挂载表（从 WorkspaceStore.swift 收出来，修复重构计划 3E-4）。
// 用户用「打开文件夹…」选的、App 自己目录以外的文件夹记在这里。一个文件夹有三样东西，原来是 WorkspaceStore 上
// 三份手工保持一致的记录，现在收在这个类型里一起变：
//   · 存进偏好的书签：下次启动靠它找回这个文件夹；
//   · 按书签解析出来的工作区记录：能用，或者书签失效、等用户重新授权；
//   · 正占着的安全作用域：解析出来的地址要一直开始访问着，里面的文件才读写得了。
// 这个类型不知道工作区列表和文件索引。`WorkspaceStore` 合成列表时读 `records`，挂载、卸载时调这里的方法改表，
// 然后自己去换列表、重新扫描。

import Foundation

final class ExternalFolderMounts {
    private struct SavedBookmark: Codable {
        let id: UUID
        var displayName: String
        var bookmarkData: Data
    }

    private static let bookmarksKey = "mdmde_mountedFolderBookmarks_v1"

    private let defaults: UserDefaults
    private let system: SecurityScopeSystem

    /// 存进偏好的书签，一个文件夹一份，按挂载的先后排。
    private var saved: [SavedBookmark]
    /// 解析出来的工作区记录，`WorkspaceStore.makeWorkspaceList` 按这个顺序放进列表。名字是文件夹的显示名，
    /// 去重和 `Device:` 前缀由那边加。书签失效、等用户重新选的那些没有地址（`bookmarkNeedsReauth`）。
    private(set) var records: [WorkspaceRecord] = []
    /// 正占着的安全作用域，按工作区 ID 记。只放开始成功了的访问。从这里取下（清空、换成另一份、整个对象释放）
    /// 就是结束访问：凭据释放的时候自己结束（`SecurityScopedFileAccess`），不用另外配对。
    private var scopes: [UUID: SecurityScopedFileAccess] = [:]

    /// 只读出存下来的书签，不解析。调用方接着调 `reload()`。
    init(defaults: UserDefaults, system: SecurityScopeSystem) {
        self.defaults = defaults
        self.system = system
        if let data = defaults.data(forKey: Self.bookmarksKey),
           let decoded = try? JSONDecoder().decode([SavedBookmark].self, from: data)
        {
            saved = decoded
        } else {
            saved = []
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: Self.bookmarksKey)
        }
    }

    // MARK: - 解析

    /// 把存下来的书签重新解析一遍：原来占着的安全作用域全部放掉，记录和作用域按解析的结果重建。
    /// 做不出书签、只在这次运行里挂着的文件夹（见 `mountWithoutBookmark`）不在存下来的书签里，这一步以后就没有了。
    func reload() {
        scopes.removeAll()

        var resolved: [WorkspaceRecord] = []
        var renewedAny = false
        for idx in saved.indices {
            let item = saved[idx]
            guard let (url, isStale) = try? system.resolveBookmark(item.bookmarkData) else {
                resolved.append(Self.record(id: item.id, name: item.displayName, usableAt: nil))
                continue
            }
            let access = SecurityScopedFileAccess(url, system: system)
            let readable = Self.isDirectoryReadable(at: url, hasSecurityScope: access.isActive)
            if access.isActive {
                scopes[item.id] = access
                // 系统说这份书签过期了：趁现在访问得了，重做一份存起来
                if isStale, let renewed = try? system.makeBookmark(url) {
                    saved[idx].bookmarkData = renewed
                    renewedAny = true
                }
            }
            resolved.append(Self.record(id: item.id, name: item.displayName, usableAt: readable ? url : nil))
        }

        if renewedAny {
            persist()
        }
        records = resolved
    }

    // MARK: - 挂载、卸载

    /// 开始访问用户选的地址。挂载之前先调：看这个地址、给它做书签都要先开始访问。
    /// 返回的凭据由调用方拿着，活到挂载做完；表里要直接用这个地址的时候（`mount`）自己会留一份。
    func beginAccess(to url: URL) -> SecurityScopedFileAccess {
        SecurityScopedFileAccess(url, system: system)
    }

    /// 把用户选的文件夹记进表里，返回它的工作区 ID。调用方随后重新扫描。
    ///   · `canonical`：`url` 解开符号链接以后的地址，用来认出表里已经指着同一个目录的工作区；
    ///   · `access`：调用方对 `url` 已经开始的那一次访问（`beginAccess(to:)`）；
    ///   · `replacingID`：重新授权，用户是替表里这个工作区重新选的。
    /// 做不出书签、文件夹又读不了的时候抛错，表不变。
    func mount(
        _ url: URL, canonical: URL, access: SecurityScopedFileAccess, replacing replacingID: UUID?
    ) throws -> UUID {
        let displayName = Self.friendlyFolderName(for: url)
        let pointsHere: (WorkspaceRecord) -> Bool = { record in
            record.rootURL.map { WorkspaceStore.sameFile($0, canonical) } == true
        }
        guard let bookmark = try? system.makeBookmark(url) else {
            return try mountWithoutBookmark(
                url, displayName: displayName, pointsHere: pointsHere, access: access, replacing: replacingID
            )
        }

        let targetID: UUID
        if let mounted = records.first(where: { $0.id != replacingID && pointsHere($0) }),
           let idx = saved.firstIndex(where: { $0.id == mounted.id })
        {
            // 这个目录已经挂着（重复挂，或者重新授权时选中了另一个已经挂着的目录）：续上它的书签，不挂第二份；
            // 等重新授权的那一个取下
            saved[idx].displayName = displayName
            saved[idx].bookmarkData = bookmark
            if let replacingID {
                saved.removeAll { $0.id == replacingID }
            }
            targetID = mounted.id
        } else if let replacingID, let idx = saved.firstIndex(where: { $0.id == replacingID }) {
            // 重新授权：书签换成新的，还是原来那个工作区
            saved[idx].displayName = displayName
            saved[idx].bookmarkData = bookmark
            targetID = replacingID
        } else {
            targetID = UUID()
            saved.append(SavedBookmark(id: targetID, displayName: displayName, bookmarkData: bookmark))
        }
        persist()
        // 整张表重新解析：占着的作用域全部放掉重来，取下的那一个不用单独放
        reload()

        // 刚做的书签解析不回来（或者解析出来读不了），而用户选的这个地址读得了：这次运行直接用它
        if let idx = records.firstIndex(where: { $0.id == targetID }),
           records[idx].bookmarkNeedsReauth,
           Self.isDirectoryReadable(at: url, hasSecurityScope: access.isActive)
        {
            if access.isActive {
                scopes[targetID] = access
            }
            records[idx] = Self.record(id: targetID, name: records[idx].name, usableAt: url)
        }
        return targetID
    }

    /// 做不出书签：这次运行里直接用用户选的地址，存不下来，下次启动（和下一次 `reload()`）就没有它。
    private func mountWithoutBookmark(
        _ url: URL,
        displayName: String,
        pointsHere: (WorkspaceRecord) -> Bool,
        access: SecurityScopedFileAccess,
        replacing replacingID: UUID?
    ) throws -> UUID {
        guard Self.isDirectoryReadable(at: url, hasSecurityScope: access.isActive) else {
            throw CocoaError(.fileReadNoPermission)
        }

        let targetID: UUID
        // 表里已经指着这个目录的工作区：先找别的，没有再看是不是要重新授权的那一个自己
        if let idx = records.firstIndex(where: { $0.id != replacingID && pointsHere($0) })
            ?? records.firstIndex(where: pointsHere)
        {
            targetID = records[idx].id
            records[idx] = Self.record(id: targetID, name: displayName, usableAt: url)
            if let replacingID, replacingID != targetID {
                // 重新授权时选中了另一个已经挂着的目录：等重新授权的那一个连书签一起取下
                scopes[replacingID] = nil
                records.removeAll { $0.id == replacingID }
                saved.removeAll { $0.id == replacingID }
                persist()
            }
        } else {
            // 新挂的，或者替等重新授权的那一个选了新地址（它存下来的旧书签不动，记录排到最后）
            targetID = replacingID ?? UUID()
            records.removeAll { $0.id == targetID }
            records.append(Self.record(id: targetID, name: displayName, usableAt: url))
        }
        if access.isActive {
            scopes[targetID] = access
        }
        return targetID
    }

    /// 从表里取下一个工作区：忘掉书签，结束访问，原件不动。调用方随后换列表、重新扫描。
    func unmount(_ id: UUID) {
        saved.removeAll { $0.id == id }
        persist()
        // 整张表重新解析：占着的作用域全部放掉重来，这一个没有书签了，不会再占上
        reload()
    }

    // MARK: - 辅助

    /// 表里的一条记录：`url` 有值是能用的，为空是书签失效、等用户重新授权的。
    private static func record(id: UUID, name: String, usableAt url: URL?) -> WorkspaceRecord {
        WorkspaceRecord(
            id: id,
            name: name,
            section: .device,
            rootURL: url,
            origin: .externalBookmark,
            bookmarkNeedsReauth: url == nil,
            isGitRepository: url.map { WorkspaceStore.hasGitDirectory(at: $0) } ?? false
        )
    }

    private static func friendlyFolderName(for url: URL) -> String {
        if let localized = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName,
           !localized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            if localized == "File Provider Storage" { return "本地文件" }
            if localized == "com~apple~CloudDocs" { return "iCloud云盘" }
            return localized
        }
        let raw = url.lastPathComponent
        if raw == "File Provider Storage" { return "本地文件" }
        if raw == "com~apple~CloudDocs" { return "iCloud云盘" }
        return raw.isEmpty ? "外部文件夹" : raw
    }

    private static func isDirectoryReadable(at url: URL, hasSecurityScope: Bool) -> Bool {
        let fm = FileManager.default
        if fm.isReadableFile(atPath: url.path) { return true }
        if hasSecurityScope && fm.fileExists(atPath: url.path) { return true }
        if (try? fm.contentsOfDirectory(atPath: url.path)) != nil { return true }
        var coordError: NSError?
        var readable = false
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { coordinated in
            readable = (try? fm.contentsOfDirectory(atPath: coordinated.path)) != nil || fm.fileExists(atPath: coordinated.path)
        }
        return readable
    }
}
