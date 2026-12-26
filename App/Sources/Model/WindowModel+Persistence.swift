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
    // MARK: 跨窗口引用更新（统一经 SharedAppStore.fileChanges 订阅）

    func applyFileChanges(_ batch: FileChangeBatch) {
        // 同名替换可能没有任何路径差分，每次重扫都看一眼磁盘。按钮执行时还要独立复核。
        withdrawStaleDialogs(checkingDisk: batch.isRescan)
        if !batch.internalRewrites.isEmpty {
            rewriteWindowReferences(using: batch.internalRewrites)
        }
        if !batch.caseOrNFCRenames.isEmpty {
            rewriteWindowReferences(using: batch.caseOrNFCRenames)
        }
        for event in batch.changes where event.kind == .deleted {
            if event.operationID != nil {
                if batch.internalRewrites[event.path] == nil { cleanupWindowDeletedPrefix(event.path) }
            } else {
                // 外部删除/移走不关闭已打开的文稿标签页，也不抹掉旧会话的补救框；仅收起指向该路径的待确认弹窗。
                let matches: (String) -> Bool = {
                    event.isDirectory
                        ? PathIdentity.matches($0, prefix: event.path, caseSensitive: true)
                        : PathIdentity($0, caseSensitive: true) == PathIdentity(event.path, caseSensitive: true)
                }
                dismissDialogs(about: matches, keepsUnsavedClose: true)
                // 没打开过的，页面上已经是「找不到文稿」，卡片不能还摆着它的内容。打开着的内容还在，画面留着
                discardThumbnails(where: matches, onlyUnopened: true)
            }
        }
    }

    /// 这一页显示的是和原件断开、冻结或已经移走的旧会话，不占路径，只靠标签页的绑定找得到。
    private static func holdsOldPage(_ session: DocumentSession) -> Bool {
        session.isDetached || session.isFrozen || session.isPendingExternalMoveDetach
    }

    /// 文稿、文件夹在应用内改名、移走或仅大小写/NFC 变化后，更新本窗口里记着的路径。
    func rewriteWindowReferences(using mappings: [String: String]) {
        let rewritten: (String) -> String? = { WorkspacePathMigration.rewritten($0, using: mappings) }
        dismissDialogs(about: { rewritten($0) != nil })
        var updated = tabs
        for i in updated.indices {
            let tab = updated[i]
            let id = sessionIDByTab[tab.id]
            let current: String?
            if let id, let session = sessions.session(id: id), Self.holdsOldPage(session) {
                // 旧页的名字以会话为准：应用内改名不动它，所在的外部文件夹换了名字时会话池已经换好
                current = session.logicalPath
            } else {
                current = nil
            }
            updated[i].rewriteDocumentPaths(currentDocument: current, rewritten)
        }
        // 规范等价的路径也要把新的UTF-8写法写回历史。
        let bindings = sessionIDByTab
        for (old, new) in zip(tabs, updated) {
            // 按字节比：只换了 Unicode 写法的，字符串比较当成一样，磁盘上的文件名却对不上了
            if let from = old.documentPath, let to = new.documentPath, !from.utf8.elementsEqual(to.utf8) {
                renameThumbnail(of: old.id, from: old.currentPage, to: new.currentPage)
            }
        }
        tabs = updated
        // 旧页跟着外部文件夹换了名字，页面换了路径就按路径重新绑定。旧会话不占路径，要按原来的绑定接回去，
        // 不然这一页会换成同名的另一篇，没存的字也没了入口。
        for tab in tabs {
            guard let id = bindings[tab.id], let session = sessions.session(id: id), Self.holdsOldPage(session) else { continue }
            sessionIDByTab[tab.id] = id
        }
        for i in recentlyClosed.indices { recentlyClosed[i].rewriteDocumentPaths(rewritten) }
        if let mappedLast = rewritten(lastOpenedFolder) { lastOpenedFolder = mappedLast }
        if searchHits.contains(where: { rewritten($0.path) != nil }) {
            searchHits = searchHits.map { $0.moved(to: rewritten($0.path) ?? $0.path) }
            expandedHits = Set(expandedHits.map { rewritten($0) ?? $0 })
        }
        restartTextSearchIfRunning()
        if let highlight = fileTreeHighlight, let next = rewritten(highlight) { fileTreeHighlight = next }
        rewriteDialogs(rewritten)
        if let item = fileClipboard, let next = rewritten(item.path) {
            setFileClipboard(item.operation, path: next)
        }
        if let sheet = activeSheet {
            activeSheet = rewrittenSheet(sheet, rewritten: rewritten)
        }
        if let sheet = pendingActiveSheet {
            pendingActiveSheet = rewrittenSheet(sheet, rewritten: rewritten)
        }
    }

    private func rewrittenSheet(_ sheet: ActiveSheet, rewritten: (String) -> String?) -> ActiveSheet? {
        switch sheet {
        case .settings:
            return .settings
        case .outline(let path):
            return .outline(rewritten(path) ?? path)
        case .stats(let path):
            return .stats(rewritten(path) ?? path)
        case .links(let path, let tab):
            return .links(rewritten(path) ?? path, tab: tab)
        case .movePicker(let req):
            let mapped = req.paths.map { rewritten($0) ?? $0 }
            return mapped.elementsEqual(req.paths, by: { $0.utf8.elementsEqual($1.utf8) }) ? sheet : .movePicker(MoveRequest(paths: mapped))
        }
    }

    private func sheetMatches(_ sheet: ActiveSheet, predicate: (String) -> Bool) -> Bool {
        switch sheet {
        case .settings:
            return false
        case .outline(let path), .stats(let path), .links(let path, _):
            return predicate(path)
        case .movePicker(let req):
            return req.paths.contains(where: predicate)
        }
    }

    /// 文稿、文件夹被删掉、被替换掉，或者外部文件夹被移除以后（`SharedAppStore.publishInternalDelete`）清掉本窗口里指着它的引用。
    /// 调用之前这些路径下的会话已经存好关掉（存不进的话那次文件操作会被挡住），所以补救框也没有对象了，一起收起。
    func cleanupWindowDeletedPrefix(_ prefix: String) {
        let matches: (String) -> Bool = { WorkspacePathMigration.matches($0, prefix: prefix) }
        dismissDialogs(about: matches)
        dismissDocumentDialogs(where: matches)
        // 整个外部文件夹移除了：没有要存的字的旧页也不留，它的名字马上可能归了后面的同名文件夹，留着就会变成那边的文稿
        let isWholeExternalFolder = WorkspacePath.isDeviceScopePath(prefix) && WorkspacePath.workspace(of: prefix) == prefix
        removeDocumentsFromTabs(keepingCleanOldPages: !isWholeExternalFolder, where: matches)
        recentlyClosed = Self.closedTabs(recentlyClosed, removingDocumentsWhere: matches)
        if let sheet = activeSheet, sheetMatches(sheet, predicate: matches) { activeSheet = nil }
        if let sheet = pendingActiveSheet, sheetMatches(sheet, predicate: matches) { pendingActiveSheet = nil }
        if let item = fileClipboard, matches(item.path) { clearFileClipboard() }
        if matches(lastOpenedFolder) { lastOpenedFolder = WorkspaceStore.defaultWorkspaceName }
        if searchHits.contains(where: { matches($0.path) }) { searchHits.removeAll { matches($0.path) } }
        restartTextSearchIfRunning()
    }

    func clearSessionBindings(for ids: Set<SessionID>) {
        for tab in tabs where sessionIDByTab[tab.id].map(ids.contains) == true {
            sessionIDByTab.removeValue(forKey: tab.id)
            setThumbnail(nil, for: tab.id)
        }
    }

    /// iCloud 冻结时仅撤下针对云端文件的写操作确认框与待下载任务，绝不关闭已打开的云端标签页或脏稿补救框。
    func dismissICloudEditingModalsOnFreeze() {
        pendingQuickLookTask?.cancel()
        dismissICloudDialogs()
        let isICloud = WorkspacePath.isICloudContainerPath
        if let item = fileClipboard, isICloud(item.path) { clearFileClipboard() }
        if case .movePicker(let req) = activeSheet, req.paths.contains(where: isICloud) { activeSheet = nil }
        if case .movePicker(let req) = pendingActiveSheet, req.paths.contains(where: isICloud) { pendingActiveSheet = nil }
    }

    /// iCloud 云盘关掉或者换了 Apple 账号以后清掉本窗口里指着云端项目的引用。云端文稿的会话这时已经关掉了。
    func cleanupICloudContainerPaths() {
        dismissICloudEditingModalsOnFreeze()
        dismissDialogs(about: WorkspacePath.isICloudContainerPath)
        if let sheet = activeSheet, sheetReferencesICloud(sheet) {
            activeSheet = nil
        }
        if let sheet = pendingActiveSheet, sheetReferencesICloud(sheet) {
            pendingActiveSheet = nil
        }
        removeDocumentsFromTabs(where: WorkspacePath.isICloudContainerPath)
        recentlyClosed = Self.closedTabs(recentlyClosed, removingDocumentsWhere: WorkspacePath.isICloudContainerPath)
        if WorkspacePath.isICloudContainerPath(lastOpenedFolder) {
            lastOpenedFolder = WorkspaceStore.defaultWorkspaceName
        }
    }

    private func sheetReferencesICloud(_ sheet: ActiveSheet) -> Bool {
        sheetMatches(sheet, predicate: WorkspacePath.isICloudContainerPath)
    }

    /// 把本窗口各标签页里的这些文稿拿掉（`BrowserTab.removeDocuments`）。当前页因此换成了起始页的标签页，旧截图作废。
    private func removeDocumentsFromTabs(keepingCleanOldPages: Bool = true, where isGone: (String) -> Bool) {
        let before = tabs
        for i in tabs.indices {
            let previousPage = tabs[i].currentPage
            let detached = existingSession(for: tabs[i]).map {
                Self.holdsOldPage($0) && (keepingCleanOldPages || $0.hasUnkeptChanges)
            } == true
            tabs[i].removeDocuments(preservingCurrentPage: detached, where: isGone)
            if previousPage != tabs[i].currentPage {
                setThumbnail(nil, for: tabs[i].id)
            }
        }
        closeEmptiedPreviewTabs(before: before)
    }

    /// 文稿没了，它的文稿页、预览标签页都换成了起始页：多出来的关掉。关的不是当前页时哪儿也不去，别处正在打的字不打断。
    private func closeEmptiedPreviewTabs(before: [BrowserTab]) {
        for (id, kept) in DocumentTabRules.emptiedPreviewTabs(before: before, after: tabs) {
            finishClosingTab(id, recordInHistory: false, returningTo: id == selectedID ? kept : selectedID)
        }
    }

    /// 「最近关闭」里停在这些文稿上的整条去掉（重新打开也打不开），其余的把记录里的这些文稿拿掉。
    private static func closedTabs(_ closed: [BrowserTab], removingDocumentsWhere isGone: (String) -> Bool) -> [BrowserTab] {
        closed.compactMap { tab in
            if let path = tab.documentPath, isGone(path) { return nil }
            var copy = tab
            copy.removeDocuments(where: isGone)
            return copy
        }
    }

    /// 留着的标签页，它那一份齐了，里面却没有这一篇（`SharedAppStore.dropMissingRecords`）：换成起始页，前进后退、最近关闭里的
    /// 也去掉。外部文件夹里的说一声；iCloud 里的不说，可能是还没同步下来，也可能是用户把 iCloud 云盘关了。
    /// 已经有会话的那一页不动：从备份恢复的、和原件断开的，页面自己会说原文件怎么了。
    /// `keepsCurrentPage`：当前页停在这一篇上的，留着原来的路径，显示「找不到文稿」。
    func dropMissingDocuments(keepsCurrentPage: (String) -> Bool = { _ in false }, where isMissing: (String) -> Bool) {
        var missingNames: [String] = []
        var updated = tabs
        for i in updated.indices {
            let keepsPage = existingSession(for: tabs[i]) != nil || tabs[i].documentPath.map(keepsCurrentPage) == true
            updated[i].replaceDocumentsWithStartPage(preservingCurrentPage: keepsPage) { path in
                guard isMissing(path) else { return false }
                if WorkspacePath.isDeviceScopePath(path) { missingNames.append(WorkspacePath.name(of: path)) }
                return true
            }
            // 「前进」栈里还有文件夹
            updated[i].pathForwardStack.removeAll { isMissing($0) && !store.isFolder($0) }
            if updated[i].currentPage != tabs[i].currentPage { setThumbnail(nil, for: tabs[i].id) }
        }
        if updated != tabs {
            let before = tabs
            tabs = updated
            closeEmptiedPreviewTabs(before: before)
            shared.pruneAllUnusedSessions()
        }
        if recentlyClosed.contains(where: { $0.documentPath.map(isMissing) == true }) {
            recentlyClosed.removeAll { $0.documentPath.map(isMissing) == true }
        }
        if isMissing(lastOpenedFolder), !store.isFolder(lastOpenedFolder) { lastOpenedFolder = WorkspaceStore.defaultWorkspaceName }
        if let notice = Self.missingDocumentsNotice(missingNames) { showToast(notice) }
    }

    /// 这一页还没有会话时显示什么。
    enum PagePlaceholder {
        case working, connectingICloud, openingFolder
        case iCloudUnavailable, iCloudRecovered
        /// 所在的文件夹列不出，不知道还在不在。
        case unreadable
        case missing
    }

    func placeholder(for path: String) -> PagePlaceholder {
        if shared.isReloadingFrozenICloud, WorkspacePath.isICloudContainerPath(path) { return .working }
        if store.isFrozenICloudPath(path) { return shared.isICloudRecoveredAwaitingReload ? .iCloudRecovered : .iCloudUnavailable }
        let stage = store.stage(ofPath: path)
        if stage == .waiting { return WorkspacePath.isICloudContainerPath(path) ? .connectingICloud : .openingFolder }
        if shared.scanningBackups || sessions.isBusy(path) { return .working }
        if stage == .incomplete, !store.isFile(path) { return .unreadable }
        return shared.waitingForBackup(of: path) ? .working : .missing
    }

    private static func missingDocumentsNotice(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        return "上次打开的文稿已移动或删除：\(Set(names).sorted().prefix(2).joined(separator: "、"))。"
    }

    // MARK: 存取上次的标签页

    private static let tabsKey = "mdmde_openTabs_v1"

    /// 和 `closeEmptiedPreviewTabs` 一样，用在还没套到窗口上的时候。选中的正好关掉了，就选留下来的那一个：
    /// 没存的字恢复出来时，接在它上面（`bindRecoveredSession`），要在眼前。
    private static func droppingEmptiedPreviewTabs(
        _ tabs: [BrowserTab], from saved: SavedTabsPayload
    ) -> (tabs: [BrowserTab], selectedID: UUID?) {
        let emptied = DocumentTabRules.emptiedPreviewTabs(before: saved.tabs, after: tabs)
        return (tabs.filter { emptied[$0.id] == nil }, saved.selectedID.map { emptied[$0] ?? $0 })
    }

    /// 供冷启动尚未创建 WindowModel 时（如切换 Apple ID）直接清洗持久化的旧账号 iCloud 标签页与最近关闭记录。
    static func scrubPersistedICloudTabs(in defaults: UserDefaults) {
        guard let data = defaults.data(forKey: tabsKey),
              let saved = try? JSONDecoder().decode(SavedTabsPayload.self, from: data)
        else { return }
        let scrubbedTabs = saved.tabs.map { tab -> BrowserTab in
            var copy = tab
            copy.removeDocuments(where: WorkspacePath.isICloudContainerPath)
            return copy
        }
        let scrubbedClosed = saved.recentlyClosed.map {
            closedTabs($0, removingDocumentsWhere: WorkspacePath.isICloudContainerPath)
        }
        let kept = droppingEmptiedPreviewTabs(scrubbedTabs, from: saved)
        let payload = SavedTabsPayload(tabs: kept.tabs, selectedID: kept.selectedID, recentlyClosed: scrubbedClosed)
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
        /// 找不到文稿时给用户看的提示。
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
        let rewritten = saved.tabs.map { tab -> BrowserTab in
            var copy = tab
            copy.rewriteDocumentPaths { store.migrateLegacyLogicalPath($0) }
            // 「前进」栈只换写法，里面找不到的路径留着，到用的时候再看（`tapForward`）
            copy.replaceDocumentsWithStartPage { p in
                if store.isFile(p) || store.mayStillExist(p) { return false }
                missingNames.append(WorkspacePath.name(of: p))
                return true
            }
            return copy
        }
        let (cleaned, savedSelection) = droppingEmptiedPreviewTabs(rewritten, from: saved)

        let selectedID: UUID
        if let id = savedSelection, cleaned.contains(where: { $0.id == id }) {
            selectedID = id
        } else {
            selectedID = cleaned[0].id
        }

        var recentlyClosed: [BrowserTab]?
        if let closed = saved.recentlyClosed {
            recentlyClosed = closed.compactMap { tab -> BrowserTab? in
                var copy = tab
                copy.rewriteDocumentPaths { store.migrateLegacyLogicalPath($0) }
                guard let p = copy.documentPath else { return nil }
                return store.isFile(p) || store.mayStillExist(p) ? copy : nil
            }
        }

        return SavedTabs(
            tabs: cleaned,
            selectedID: selectedID,
            recentlyClosed: recentlyClosed,
            notice: missingDocumentsNotice(missingNames)
        )
    }
}
