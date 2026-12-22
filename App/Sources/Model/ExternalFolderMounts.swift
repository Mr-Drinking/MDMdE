// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 外部文件夹的挂载表（从 WorkspaceStore.swift 收出来，修复重构计划 3E-4）。
// 用户用「打开文件夹…」选的、App 自己目录以外的文件夹记在这里。一个文件夹有三样东西，原来是 WorkspaceStore 上
// 三份手工保持一致的记录，现在收在这个类型里一起变：
//   · 存进偏好的书签：下次启动靠它找回这个文件夹；
//   · 按书签解析出来的工作区记录：能用，或者书签失效、等用户重新授权；
//   · 正占着的安全作用域：解析出来的地址要一直开始访问着，里面的文件才读写得了。
// 挂载、重新授权、卸载只动目标那一行：别的文件夹里可能正开着文稿，它们的访问不能停下又重新开始（重构 G3）。
// 这个类型不知道工作区列表和文件索引。`WorkspaceStore` 合成列表时读 `records`，挂载、卸载时调这里的方法改表，
// 然后自己去换列表、重新扫描。
// 做不出书签的文件夹不挂（修复重构计划 3E-6 第 6 件）：表里每个文件夹都有存下来的书签，重开 App 要么能用，
// 要么留一行等重新授权，不会悄悄没有。
// 列表里这一行的名字在挂上、重新选的那一下按 `MarkdownCore.ExternalFolderNaming` 取，和书签一起存进表里；重新解析用存下来的名字，
// 取法改了，已经挂着的也不改名（修复重构计划 3E-6 补）。

import Foundation
import MarkdownCore

final class ExternalFolderMounts {
    private struct SavedBookmark: Codable {
        let id: UUID
        /// 列表里这一行的名字，也是逻辑路径 `Device:<名字>/…` 的第一段（去重前的）。只在挂上、重新选的时候写。
        var displayName: String
        var bookmarkData: Data
    }

    private static let bookmarksKey = "mdmde_mountedFolderBookmarks_v1"

    private let defaults: UserDefaults
    private let system: SecurityScopeSystem
    /// 本机是 `iPhone` 还是 `iPad`（`WorkspaceStore.localDevicePrefix`），取名字用。
    private let localDeviceName: String

    /// 存进偏好的书签，一个文件夹一份，按挂载的先后排。
    private var saved: [SavedBookmark]
    /// 解析出来的工作区记录，`WorkspaceStore.makeWorkspaceList` 按这个顺序放进列表。名字是文件夹的显示名，
    /// 去重和 `Device:` 前缀由那边加。书签失效、等用户重新选的那些没有地址（`bookmarkNeedsReauth`）。
    private(set) var records: [WorkspaceRecord] = []
    /// 正占着的安全作用域，按工作区 ID 记。只放开始成功了的访问。从这里取下（清空、换成另一份、整个对象释放）
    /// 就是结束访问：凭据释放的时候自己结束（`SecurityScopedFileAccess`），不用另外配对。
    private var scopes: [UUID: SecurityScopedFileAccess] = [:]

    /// 只读出存下来的书签，不解析。调用方接着调一次 `openSaved()`。
    init(defaults: UserDefaults, system: SecurityScopeSystem, localDeviceName: String) {
        self.defaults = defaults
        self.system = system
        self.localDeviceName = localDeviceName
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

    /// 启动时逐个解析存下来的书签。表里每个文件夹都有存下来的书签（做不出书签的不挂，见 `mount`），所以不会让哪一个从
    /// 列表里掉：解析不回来、读不了的留成一行等重新授权。名字用存下来的，不按现在的取法重取：旧版存成「本地文件」的
    /// 照旧叫「本地文件」。
    func openSaved() {
        var renewedAny = false
        for id in saved.map(\.id) where open(id) {
            renewedAny = true
        }
        if renewedAny { persist() }
    }

    /// 解析这一行的书签，开始访问，换上新的记录；别的行不动。`picked` 是用户刚选的地址和对它已经开始的访问：
    /// 刚做的书签解析不回来、或者解析出来读不了，而这个地址读得了的，这次运行直接用它。
    /// 返回有没有把过期的书签重做了一份，由调用方存下来。
    private func open(_ id: UUID, picked: (url: URL, access: SecurityScopedFileAccess)? = nil) -> Bool {
        guard let idx = saved.firstIndex(where: { $0.id == id }) else { return false }
        var opened: (url: URL, access: SecurityScopedFileAccess)?
        var isRenewed = false
        if let (url, isStale) = try? system.resolveBookmark(saved[idx].bookmarkData) {
            let access = currentAccess(of: id, at: url) ?? SecurityScopedFileAccess(url, system: system)
            // 系统说这份书签过期了：趁现在访问得了，重做一份存起来
            if access.isActive, isStale, let renewed = try? system.makeBookmark(url) {
                saved[idx].bookmarkData = renewed
                isRenewed = true
            }
            if Self.isDirectoryReadable(at: url, hasSecurityScope: access.isActive) { opened = (url, access) }
        }
        if opened == nil, let picked, Self.isDirectoryReadable(at: picked.url, hasSecurityScope: picked.access.isActive) {
            opened = (picked.url, currentAccess(of: id, at: picked.url) ?? picked.access)
        }
        // 新的访问已经开始了才换下旧的，中间不断
        scopes[id] = opened.flatMap { $0.access.isActive ? $0.access : nil }
        let record = Self.record(id: id, name: saved[idx].displayName, usableAt: opened?.url)
        if let row = records.firstIndex(where: { $0.id == id }) {
            records[row] = record
        } else {
            records.append(record)
        }
        return isRenewed
    }

    /// 这一行已经在访问这个地址：接着用，不停下又重新开始。
    private func currentAccess(of id: UUID, at url: URL) -> SecurityScopedFileAccess? {
        guard records.first(where: { $0.id == id })?.rootURL?.path == url.path else { return nil }
        return scopes[id]
    }

    /// 表里已经指着这个目录的那一行。先看记着的地址；都对不上再看书签现在指到哪：文件夹在外面改了名、挪了地方，
    /// 记着的还是旧地址，书签跟得过去。只解析，不开始访问，也不改那一行。
    private func row(pointingTo canonical: URL, except skipped: UUID?) -> UUID? {
        let others = records.filter { $0.id != skipped }
        if let row = others.first(where: { $0.rootURL.map { WorkspaceStore.sameFile($0, canonical) } == true }) {
            return row.id
        }
        return others.first { row in
            guard let bookmark = saved.first(where: { $0.id == row.id })?.bookmarkData,
                  let resolved = try? system.resolveBookmark(bookmark)
            else { return false }
            return WorkspaceStore.sameFile(resolved.url, canonical)
        }?.id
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
    /// 做不出书签就不挂（修复重构计划 3E-6 第 6 件）：表不变（新挂的不进表，已经挂着的照旧，等重新授权的那一行
    /// 仍然等着），抛错。文件夹读不了的报读不了，读得了的报斟酌记不住这个位置（`ExternalFolderNotRememberableError`）。
    func mount(
        _ url: URL, canonical: URL, access: SecurityScopedFileAccess, replacing replacingID: UUID?
    ) throws -> UUID {
        let displayName = self.displayName(for: url)
        let mountedID = row(pointingTo: canonical, except: replacingID)
        guard let bookmark = try? system.makeBookmark(url) else {
            guard Self.isDirectoryReadable(at: url, hasSecurityScope: access.isActive) else {
                throw CocoaError(.fileReadNoPermission)
            }
            let kept = mountedID != nil || records.contains { $0.id == replacingID }
            throw ExternalFolderNotRememberableError(folderName: displayName, keptExistingLocation: kept)
        }

        // 这个目录已经挂着（重复挂，或者重新授权时选中了另一个已经挂着的目录）：续上它的书签，不挂第二份；
        // 等重新授权的那一个取下。重新授权的书签换成新的，还是原来那个工作区。都不是就是新挂的
        if mountedID != nil, let replacingID { remove(replacingID) }
        var targetID = mountedID ?? replacingID ?? UUID()
        if let idx = saved.firstIndex(where: { $0.id == targetID }) {
            // 名字照现在的取法重取（文件夹在外面改了名、取法改了，都在这时跟上），变了由 `WorkspaceStore` 报给上层，
            // 标签页、收藏跟着改
            saved[idx].displayName = displayName
            saved[idx].bookmarkData = bookmark
        } else {
            // 等重新授权的那一行这期间已经移除了，也按新挂的算
            targetID = UUID()
            saved.append(SavedBookmark(id: targetID, displayName: displayName, bookmarkData: bookmark))
        }
        _ = open(targetID, picked: (url, access))
        persist()
        return targetID
    }

    /// 从表里取下一个工作区：忘掉书签，结束访问，原件不动。调用方随后换列表、重新扫描。
    func unmount(_ id: UUID) {
        remove(id)
        persist()
    }

    /// 一行的三样东西一起取下。
    private func remove(_ id: UUID) {
        saved.removeAll { $0.id == id }
        records.removeAll { $0.id == id }
        scopes[id] = nil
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

    /// 用户选的文件夹在列表里叫什么，取法在 `MarkdownCore.ExternalFolderNaming`。只在挂上、重新选的时候取（`mount`），
    /// 启动时解析（`openSaved`）用存下来的名字。
    private func displayName(for url: URL) -> String {
        ExternalFolderNaming.displayName(
            localizedName: (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName,
            lastPathComponent: url.lastPathComponent,
            localDeviceName: localDeviceName
        )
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
