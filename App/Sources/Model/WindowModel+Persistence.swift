// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WindowModel 里跟着路径走的引用，和上次的标签页的存取：
//   · 文稿、文件夹被改名、移走、删掉，或者 iCloud 云盘关掉以后，SharedAppStore 广播过来，
//     这里改本窗口的标签页、前进后退记录和各个等用户回答的请求；
//   · 主窗口的标签页存进偏好，下次启动时读出来（套到窗口上在核心文件的 `restoreTabs()`）。

import Foundation
import MarkdownCore

private struct SavedTabsPayload: Codable {
    let tabs: [BrowserTab]
    let selectedID: UUID?
    let recentlyClosed: [BrowserTab]?
}

extension WindowModel {
    // MARK: 跨窗口引用更新

    /// 文稿、文件夹被改名、移走以后（`SharedAppStore.broadcastPathRewrite`）改本窗口里记着的路径。
    func rewriteWindowReferences(from oldPrefix: String, to newPrefix: String) {
        // 补救框也在里面：它的重试按旧路径核对，对不上了。没保存的文字还在跟着换了路径的会话里，用户再关一次会按新路径重新问
        dismissRequests(about: { WorkspacePathMigration.matches($0, prefix: oldPrefix) })
        for i in tabs.indices {
            tabs[i].historyEntries = tabs[i].historyEntries.map { entry in
                if case .document(let p) = entry.page,
                   let next = WorkspacePathMigration.rewritten(p, from: oldPrefix, to: newPrefix)
                {
                    return TabHistoryEntry(page: .document(next), display: entry.display)
                }
                return entry
            }
            tabs[i].pathForwardStack = tabs[i].pathForwardStack.map { p in
                WorkspacePathMigration.rewritten(p, from: oldPrefix, to: newPrefix) ?? p
            }
        }
        for i in recentlyClosed.indices {
            recentlyClosed[i].historyEntries = recentlyClosed[i].historyEntries.map { entry in
                if case .document(let p) = entry.page,
                   let next = WorkspacePathMigration.rewritten(p, from: oldPrefix, to: newPrefix)
                {
                    return TabHistoryEntry(page: .document(next), display: entry.display)
                }
                return entry
            }
            recentlyClosed[i].pathForwardStack = recentlyClosed[i].pathForwardStack.map { p in
                WorkspacePathMigration.rewritten(p, from: oldPrefix, to: newPrefix) ?? p
            }
        }
        if let mappedLast = WorkspacePathMigration.rewritten(lastOpenedFolder, from: oldPrefix, to: newPrefix) {
            lastOpenedFolder = mappedLast
        }
        if let p = pendingConflictReloadPath,
           let next = WorkspacePathMigration.rewritten(p, from: oldPrefix, to: newPrefix)
        {
            pendingConflictReloadPath = next
        }
        if let p = pendingUTF8ConvertPath,
           let next = WorkspacePathMigration.rewritten(p, from: oldPrefix, to: newPrefix)
        {
            pendingUTF8ConvertPath = next
        }
        if let item = fileClipboard,
           let next = WorkspacePathMigration.rewritten(item.path, from: oldPrefix, to: newPrefix)
        {
            setFileClipboard(item.operation, path: next)
        }
        if let sheet = activeSheet {
            activeSheet = rewrittenSheet(sheet, from: oldPrefix, to: newPrefix)
        }
        if let sheet = pendingActiveSheet {
            pendingActiveSheet = rewrittenSheet(sheet, from: oldPrefix, to: newPrefix)
        }
    }

    private func rewrittenSheet(_ sheet: ActiveSheet, from oldPrefix: String, to newPrefix: String) -> ActiveSheet {
        switch sheet {
        case .settings:
            return .settings
        case .outline(let path):
            return .outline(WorkspacePathMigration.rewritten(path, from: oldPrefix, to: newPrefix) ?? path)
        case .stats(let path):
            return .stats(WorkspacePathMigration.rewritten(path, from: oldPrefix, to: newPrefix) ?? path)
        case .movePicker(let req):
            let mapped = req.paths.map { WorkspacePathMigration.rewritten($0, from: oldPrefix, to: newPrefix) ?? $0 }
            return mapped == req.paths ? sheet : .movePicker(MoveRequest(paths: mapped))
        }
    }

    /// 收起问的是这些路径的请求：改名、删除、移除外部文件夹、同名冲突的确认框，和离不开文稿时的补救框。
    ///
    /// 这几个问的都是一个现有的项目，标题或说明里写着它的名字。它被改名、移走、删掉以后，照旧路径做下去要么落空，
    /// 要么落到后来占了这个路径的另一个项目上（替换进来的同名文稿、顶了名字的另一个外部文件夹），所以这次提问作废，
    /// 用户在文件列表里看到变化以后再发起。
    ///
    /// 不在这里的（修复重构计划 3C 逐个定的）：
    /// - 「重新载入磁盘版本」「转成 UTF-8」、大纲、统计、移动面板、文件列表的剪贴板：标题里不带名字，换个路径照样成立，
    ///   改名时跟着改（`rewriteWindowReferences`），删除时各自收起；
    /// - 新建、导入到某个文件夹，找不到的链接，全局替换：回答的时候按当时的文件列表去找，文件夹没了就报错，文稿没了就跳过，
    ///   不会动到别的项目；
    /// - `revealTarget`、`pendingFindPath`：只留一小会儿，用的时候核对过。
    private func dismissRequests(about isAffected: (String) -> Bool) {
        if let pending = pendingUnsavedClose, isAffected(pending.path) { pendingUnsavedClose = nil }
        if let request = renameRequest, isAffected(request.path) { renameRequest = nil }
        if let request = pendingDeleteRequest, request.paths.contains(where: isAffected) { pendingDeleteRequest = nil }
        if let path = pendingDeleteAppFolder, isAffected(path) { pendingDeleteAppFolder = nil }
        if let name = pendingRemoveWorkspace, isAffected(name) { pendingRemoveWorkspace = nil }
        // 同名冲突：要移的项目、要移进去的文件夹变了才收。目标里那个同名的没了不收，回答时移动会按当时的情况重新判断
        if let pending = pendingMoveConflict,
           isAffected(pending.conflict.sourcePath) || isAffected(pending.conflict.destinationFolder)
            || pending.remainingPaths.contains(where: isAffected)
        {
            pendingMoveConflict = nil
        }
    }

    private func sheetMatches(_ sheet: ActiveSheet, predicate: (String) -> Bool) -> Bool {
        switch sheet {
        case .settings:
            return false
        case .outline(let path), .stats(let path):
            return predicate(path)
        case .movePicker(let req):
            return req.paths.contains(where: predicate)
        }
    }

    /// 文稿、文件夹被删掉、被替换掉，或者外部文件夹被移除以后（`SharedAppStore.broadcastDeletedPrefix`）清掉本窗口里指着它的引用。
    /// 调用之前这些路径下的会话已经存好关掉（存不进的话那次文件操作会被挡住），所以补救框也没有对象了，一起收起。
    func cleanupWindowDeletedPrefix(_ prefix: String) {
        let matches: (String) -> Bool = { WorkspacePathMigration.matches($0, prefix: prefix) }
        dismissRequests(about: matches)
        for i in tabs.indices {
            let previousPage = tabs[i].currentPage
            tabs[i].historyEntries = tabs[i].historyEntries.map { entry in
                if case .document(let p) = entry.page, matches(p) {
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            tabs[i].pathForwardStack.removeAll(where: matches)
            if previousPage != tabs[i].currentPage {
                tabSnapshots.removeValue(forKey: tabs[i].id)
            }
        }
        recentlyClosed.removeAll { tab in
            if let p = tab.documentPath, matches(p) { return true }
            return false
        }
        for i in recentlyClosed.indices {
            recentlyClosed[i].historyEntries = recentlyClosed[i].historyEntries.map { entry in
                if case .document(let p) = entry.page, matches(p) {
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            recentlyClosed[i].pathForwardStack.removeAll(where: matches)
        }
        if let sheet = activeSheet, sheetMatches(sheet, predicate: matches) { activeSheet = nil }
        if let sheet = pendingActiveSheet, sheetMatches(sheet, predicate: matches) { pendingActiveSheet = nil }
        if let item = fileClipboard, matches(item.path) { clearFileClipboard() }
        if matches(lastOpenedFolder) { lastOpenedFolder = WorkspaceStore.defaultWorkspaceName }
        if let p = pendingConflictReloadPath, matches(p) { pendingConflictReloadPath = nil }
        if let p = pendingUTF8ConvertPath, matches(p) { pendingUTF8ConvertPath = nil }
    }

    /// iCloud 云盘关掉或者换了 Apple 账号以后清掉本窗口里指着云端项目的引用。云端文稿的会话这时已经关掉了。
    func cleanupICloudContainerPaths() {
        pendingQuickLookTask?.cancel()
        dismissRequests(about: WorkspacePath.isICloudContainerPath)
        if let sheet = activeSheet, sheetReferencesICloud(sheet) {
            activeSheet = nil
        }
        if let sheet = pendingActiveSheet, sheetReferencesICloud(sheet) {
            pendingActiveSheet = nil
        }
        if let item = fileClipboard, WorkspacePath.isICloudContainerPath(item.path) {
            clearFileClipboard()
        }
        if let p = pendingConflictReloadPath, WorkspacePath.isICloudContainerPath(p) {
            pendingConflictReloadPath = nil
        }
        if let p = pendingUTF8ConvertPath, WorkspacePath.isICloudContainerPath(p) {
            pendingUTF8ConvertPath = nil
        }
        for i in tabs.indices {
            let previousPage = tabs[i].currentPage
            tabs[i].historyEntries = tabs[i].historyEntries.map { entry in
                if case .document(let p) = entry.page, WorkspacePath.isICloudContainerPath(p) {
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            tabs[i].pathForwardStack.removeAll(where: WorkspacePath.isICloudContainerPath)
            if previousPage != tabs[i].currentPage {
                tabSnapshots.removeValue(forKey: tabs[i].id)
            }
        }
        recentlyClosed.removeAll { tab in
            if let p = tab.documentPath, WorkspacePath.isICloudContainerPath(p) { return true }
            return false
        }
        for i in recentlyClosed.indices {
            recentlyClosed[i].historyEntries = recentlyClosed[i].historyEntries.map { entry in
                if case .document(let p) = entry.page, WorkspacePath.isICloudContainerPath(p) {
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            recentlyClosed[i].pathForwardStack.removeAll(where: WorkspacePath.isICloudContainerPath)
        }
        if WorkspacePath.isICloudContainerPath(lastOpenedFolder) {
            lastOpenedFolder = WorkspaceStore.defaultWorkspaceName
        }
    }

    private func sheetReferencesICloud(_ sheet: ActiveSheet) -> Bool {
        sheetMatches(sheet, predicate: WorkspacePath.isICloudContainerPath)
    }

    /// iCloud 状态落定后清理冷启动期间暂留的失效 `iCloud:` 标签页与历史记录。
    func pruneStaleICloudTabs() {
        var changed = false
        for i in tabs.indices {
            let previousPage = tabs[i].currentPage
            let nextEntries = tabs[i].historyEntries.map { entry -> TabHistoryEntry in
                if case .document(let p) = entry.page,
                   WorkspacePath.isICloudContainerPath(p),
                   !store.isFile(p),
                   sessions.existingSession(for: p)?.wasDeletedRemotely != true
                {
                    changed = true
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            tabs[i].historyEntries = nextEntries
            tabs[i].pathForwardStack.removeAll { p in
                WorkspacePath.isICloudContainerPath(p) && !store.isFile(p) && !store.isFolder(p)
            }
            if previousPage != tabs[i].currentPage {
                tabSnapshots.removeValue(forKey: tabs[i].id)
            }
        }
        recentlyClosed.removeAll { tab in
            guard let p = tab.documentPath, WorkspacePath.isICloudContainerPath(p) else { return false }
            return !store.isFile(p)
        }
        if WorkspacePath.isICloudContainerPath(lastOpenedFolder), !store.isFolder(lastOpenedFolder) {
            lastOpenedFolder = WorkspaceStore.defaultWorkspaceName
        }
        if changed {
            shared.pruneAllUnusedSessions()
        }
    }

    func pruneStaleRecentlyClosed() {
        recentlyClosed.removeAll { tab in
            guard let p = tab.documentPath else { return true }
            return !(store.isFile(p) || store.workspaceNeedsReauth(forPath: p) || store.standaloneFileNeedsReauth(at: p))
        }
    }

    // MARK: 存取上次的标签页

    private static let tabsKey = "mdmde_openTabs_v1"

    /// 供冷启动尚未创建 WindowModel 时（如切换 Apple ID）直接清洗持久化的旧账号 iCloud 标签页与最近关闭记录。
    static func scrubPersistedICloudTabs(in defaults: UserDefaults) {
        guard let data = defaults.data(forKey: tabsKey),
              let saved = try? JSONDecoder().decode(SavedTabsPayload.self, from: data)
        else { return }
        let scrubbedTabs = saved.tabs.map { tab -> BrowserTab in
            var copy = tab
            copy.historyEntries = copy.historyEntries.map { entry in
                if case .document(let p) = entry.page, WorkspacePath.isICloudContainerPath(p) {
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            copy.pathForwardStack.removeAll(where: WorkspacePath.isICloudContainerPath)
            return copy
        }
        let scrubbedClosed = saved.recentlyClosed?.compactMap { tab -> BrowserTab? in
            if let p = tab.documentPath, WorkspacePath.isICloudContainerPath(p) { return nil }
            var copy = tab
            copy.historyEntries = copy.historyEntries.map { entry in
                if case .document(let p) = entry.page, WorkspacePath.isICloudContainerPath(p) {
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            copy.pathForwardStack.removeAll(where: WorkspacePath.isICloudContainerPath)
            return copy
        }
        let payload = SavedTabsPayload(tabs: scrubbedTabs, selectedID: saved.selectedID, recentlyClosed: scrubbedClosed)
        if let encoded = try? JSONEncoder().encode(payload) {
            defaults.set(encoded, forKey: tabsKey)
        }
    }

    func saveTabs() {
        guard isPrimaryTabPersistence else { return }
        let payload = SavedTabsPayload(tabs: tabs, selectedID: selectedID, recentlyClosed: recentlyClosed)
        if let data = try? JSONEncoder().encode(payload) {
            shared.defaults.set(data, forKey: Self.tabsKey)
        }
    }

    /// 上次存下的标签页整理好以后的样子，由核心文件的 `restoreTabs()` 套到主窗口上。
    struct SavedTabs {
        let tabs: [BrowserTab]
        let selectedID: UUID
        /// nil：存下来的记录里没有这一项（旧版本存的），窗口里的「最近关闭」不动。
        let recentlyClosed: [BrowserTab]?
        /// 有文稿找不到了、有外部文稿要重新授权时给用户看的提示。
        let notice: String?
    }

    /// 读出上次存下的标签页：旧版本的路径换成现在的，找不到的文稿换成起始页，「最近关闭」里失效的去掉。
    /// 只读偏好和工作区，不改窗口的状态；没存过、存下来的一个标签页都没有时返回 nil。
    static func savedTabs(in defaults: UserDefaults, store: WorkspaceStore) -> SavedTabs? {
        guard let data = defaults.data(forKey: Self.tabsKey),
              let saved = try? JSONDecoder().decode(SavedTabsPayload.self, from: data),
              !saved.tabs.isEmpty
        else { return nil }

        var missingNames: [String] = []
        var standaloneReauthNames: Set<String> = []
        let cleaned = saved.tabs.map { tab -> BrowserTab in
            var copy = tab
            copy.historyEntries = copy.historyEntries.map { entry in
                if case .document(let rawPath) = entry.page {
                    let p = store.migrateLegacyLogicalPath(rawPath)
                    let migratedEntry = TabHistoryEntry(page: .document(p), display: entry.display)
                    if store.standaloneFileNeedsReauth(at: p) {
                        standaloneReauthNames.insert(WorkspacePath.name(of: p))
                        return migratedEntry
                    }
                    if store.isFile(p) || store.workspaceNeedsReauth(forPath: p) || store.isPossiblyPendingICloudPath(p) {
                        return migratedEntry
                    }
                    missingNames.append(WorkspacePath.name(of: p))
                    return TabHistoryEntry(page: .startPage, display: .edit)
                }
                return entry
            }
            copy.pathForwardStack = copy.pathForwardStack.map { store.migrateLegacyLogicalPath($0) }
            if copy.historyEntries.isEmpty {
                copy.historyEntries = [TabHistoryEntry(page: .startPage, display: .edit)]
            }
            copy.historyIndex = min(max(0, copy.historyIndex), copy.historyEntries.count - 1)
            return copy
        }

        let selectedID: UUID
        if let id = saved.selectedID, cleaned.contains(where: { $0.id == id }) {
            selectedID = id
        } else {
            selectedID = cleaned[0].id
        }

        var recentlyClosed: [BrowserTab]?
        if let closed = saved.recentlyClosed {
            recentlyClosed = closed.compactMap { tab -> BrowserTab? in
                var copy = tab
                copy.historyEntries = copy.historyEntries.map { entry in
                    if case .document(let rawPath) = entry.page {
                        return TabHistoryEntry(page: .document(store.migrateLegacyLogicalPath(rawPath)), display: entry.display)
                    }
                    return entry
                }
                copy.pathForwardStack = copy.pathForwardStack.map { store.migrateLegacyLogicalPath($0) }
                guard let p = copy.documentPath else { return nil }
                let valid = store.isFile(p)
                    || store.workspaceNeedsReauth(forPath: p)
                    || store.standaloneFileNeedsReauth(at: p)
                    || store.isPossiblyPendingICloudPath(p)
                return valid ? copy : nil
            }
        }

        var messages: [String] = []
        if !missingNames.isEmpty {
            let uniqueMissing = Array(Set(missingNames)).sorted()
            messages.append("上次打开的文稿已移动或删除：\(uniqueMissing.prefix(2).joined(separator: "、"))。")
        }
        if !standaloneReauthNames.isEmpty {
            let names = standaloneReauthNames.sorted().prefix(2).joined(separator: "、")
            messages.append("请从“文件”App重新打开外部文稿：\(names)。")
        }
        return SavedTabs(
            tabs: cleaned,
            selectedID: selectedID,
            recentlyClosed: recentlyClosed,
            notice: messages.isEmpty ? nil : messages.joined(separator: "\n")
        )
    }
}
