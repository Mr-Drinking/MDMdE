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
        if batch.isRescan {
            // 同名替换可能没有任何路径差分。按钮执行时还要独立复核。
            for request in [pendingDeleteRequest, folderDeleteRequest].compactMap({ $0 }) where !request.stillMatches(store) {
                dismissDelete(request)
            }
        }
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
                dismissRequests(about: matches, preservesDetachedUnsavedClose: true)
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
        dismissRequests(about: { rewritten($0) != nil })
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
            searchHits = searchHits.map { TextHit(path: rewritten($0.path) ?? $0.path, lineNumber: $0.lineNumber, line: $0.line) }
        }
        if let highlight = fileTreeHighlight, let next = rewritten(highlight) { fileTreeHighlight = next }
        if let action = pendingConflictReload, let next = rewritten(action.path) {
            pendingConflictReload?.path = next
        }
        if let action = pendingUTF8Convert, let next = rewritten(action.path) {
            pendingUTF8Convert?.path = next
        }
        if let alert = pendingErrorAlert, let path = alert.blockingDocument, let next = rewritten(path) {
            pendingErrorAlert?.blockingDocument = next
        }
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
        case .movePicker(let req):
            let mapped = req.paths.map { rewritten($0) ?? $0 }
            return mapped.elementsEqual(req.paths, by: { $0.utf8.elementsEqual($1.utf8) }) ? sheet : .movePicker(MoveRequest(paths: mapped))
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
    /// - 新建、导入到某个文件夹，找不到的链接：回答的时候按当时的文件列表去找，文件夹没了就报错，不会动到别的项目；
    /// - 文件操作被挡下的提示框（修复重构计划 3E-6 第 2 件）：说的是已经发生的事，不收；「打开文稿」记着的那一篇
    ///   改名时跟着改，删除时不动，点的时候会话和文件都不在了就提示找不到（`openBlockingDocument`）；
    /// - `revealTarget`、`pendingFind`：只留一小会儿，用的时候核对过。
    private func dismissRequests(about isAffected: (String) -> Bool, preservesDetachedUnsavedClose: Bool = false) {
        if let pending = pendingUnsavedClose {
            let destinationAffected = pending.destination.map({ isAffected($0.path) }) == true
            let sourceAffected = !preservesDetachedUnsavedClose && isAffected(pending.path)
            if destinationAffected || sourceAffected {
                cancelUnsavedClose()
                if destinationAffected {
                    showToast("目标文稿已更改或移动，请重新打开。")
                }
            }
        }
        if let request = renameRequest, isAffected(request.path) { renameRequest = nil }
        if let request = pendingDeleteRequest, request.paths.contains(where: isAffected) { pendingDeleteRequest = nil }
        if let path = pendingDeleteAppFolder, isAffected(path) { pendingDeleteAppFolder = nil }
        if let name = pendingRemoveWorkspace, isAffected(name) { pendingRemoveWorkspace = nil }
        // 来源或目标目录变了就取消。仅同名项消失时撤销对它的替换许可，回答时若仍空缺就正常转移。
        if let pending = pendingMoveConflict,
           isAffected(pending.conflict.sourcePath) || isAffected(pending.conflict.destinationFolder)
            || pending.remainingPaths.contains(where: isAffected)
        {
            pendingMoveConflict = nil
        } else if let pending = pendingMoveConflict {
            for path in pending.replacementIdentities.keys where isAffected(path) {
                pendingMoveConflict?.replacementIdentities.removeValue(forKey: path)
            }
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

    /// 文稿、文件夹被删掉、被替换掉，或者外部文件夹被移除以后（`SharedAppStore.publishInternalDelete`）清掉本窗口里指着它的引用。
    /// 调用之前这些路径下的会话已经存好关掉（存不进的话那次文件操作会被挡住），所以补救框也没有对象了，一起收起。
    func cleanupWindowDeletedPrefix(_ prefix: String) {
        let matches: (String) -> Bool = { WorkspacePathMigration.matches($0, prefix: prefix) }
        dismissRequests(about: matches)
        // 整个外部文件夹移除了：没有要存的字的旧页也不留，它的名字马上可能归了后面的同名文件夹，留着就会变成那边的文稿
        let isWholeExternalFolder = WorkspacePath.isDeviceScopePath(prefix) && WorkspacePath.workspace(of: prefix) == prefix
        removeDocumentsFromTabs(keepingCleanOldPages: !isWholeExternalFolder, where: matches)
        recentlyClosed = Self.closedTabs(recentlyClosed, removingDocumentsWhere: matches)
        if let sheet = activeSheet, sheetMatches(sheet, predicate: matches) { activeSheet = nil }
        if let sheet = pendingActiveSheet, sheetMatches(sheet, predicate: matches) { pendingActiveSheet = nil }
        if let item = fileClipboard, matches(item.path) { clearFileClipboard() }
        if matches(lastOpenedFolder) { lastOpenedFolder = WorkspaceStore.defaultWorkspaceName }
        if searchHits.contains(where: { matches($0.path) }) { searchHits.removeAll { matches($0.path) } }
        if let p = pendingConflictReload?.path, matches(p) { pendingConflictReload = nil }
        if let p = pendingUTF8Convert?.path, matches(p) { pendingUTF8Convert = nil }
    }

    func cleanupClosedSessionTabs(_ ids: Set<SessionID>) {
        for index in tabs.indices {
            let tab = tabs[index]
            guard let path = tab.documentPath, let id = sessionIDByTab[tab.id], ids.contains(id) else { continue }
            tabs[index].replaceDocumentsWithStartPage { $0 == path }
            tabSnapshots.removeValue(forKey: tab.id)
        }
    }

    func clearSessionBindings(for ids: Set<SessionID>) {
        for tab in tabs where sessionIDByTab[tab.id].map(ids.contains) == true {
            sessionIDByTab.removeValue(forKey: tab.id)
            tabSnapshots.removeValue(forKey: tab.id)
        }
    }

    /// iCloud 冻结时仅撤下针对云端文件的写操作确认框与待下载任务，绝不关闭已打开的云端标签页或脏稿补救框。
    func dismissICloudEditingModalsOnFreeze() {
        pendingQuickLookTask?.cancel()
        let isICloud = WorkspacePath.isICloudContainerPath
        if let request = renameRequest, isICloud(request.path) { renameRequest = nil }
        if let request = pendingDeleteRequest, request.paths.contains(where: isICloud) { pendingDeleteRequest = nil }
        if let path = pendingDeleteAppFolder, isICloud(path) { pendingDeleteAppFolder = nil }
        if let pending = pendingMoveConflict,
           isICloud(pending.conflict.sourcePath) || isICloud(pending.conflict.destinationFolder)
            || pending.remainingPaths.contains(where: isICloud)
        {
            pendingMoveConflict = nil
        }
        if let item = fileClipboard, isICloud(item.path) { clearFileClipboard() }
        if let p = pendingConflictReload?.path, isICloud(p) { pendingConflictReload = nil }
        if let p = pendingUTF8Convert?.path, isICloud(p) { pendingUTF8Convert = nil }
        if pendingMissingLocalLink?.targetsICloud == true { pendingMissingLocalLink = nil }
        if fileImporterRequest?.targetsICloud == true { fileImporterRequest = nil }
        if createItemRequest?.targetsICloud == true { createItemRequest = nil }
        if case .movePicker(let req) = activeSheet, req.paths.contains(where: isICloud) { activeSheet = nil }
        if case .movePicker(let req) = pendingActiveSheet, req.paths.contains(where: isICloud) { pendingActiveSheet = nil }
    }

    /// iCloud 云盘关掉或者换了 Apple 账号以后清掉本窗口里指着云端项目的引用。云端文稿的会话这时已经关掉了。
    func cleanupICloudContainerPaths() {
        dismissICloudEditingModalsOnFreeze()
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
        if let p = pendingConflictReload?.path, WorkspacePath.isICloudContainerPath(p) {
            pendingConflictReload = nil
        }
        if let p = pendingUTF8Convert?.path, WorkspacePath.isICloudContainerPath(p) {
            pendingUTF8Convert = nil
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
        for i in tabs.indices {
            let previousPage = tabs[i].currentPage
            let detached = existingSession(for: tabs[i]).map {
                Self.holdsOldPage($0) && (keepingCleanOldPages || $0.hasUnkeptChanges)
            } == true
            tabs[i].removeDocuments(preservingCurrentPage: detached, where: isGone)
            if previousPage != tabs[i].currentPage {
                tabSnapshots.removeValue(forKey: tabs[i].id)
            }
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

    /// iCloud 状态落定后清理冷启动期间暂留的失效 `iCloud:` 标签页与历史记录。
    /// 冻结期间和冷启动连接中不清理；「重新载入」后若干净原件已消失，保留当前页路径以展示「找不到文稿」（决定五10）。
    func pruneStaleICloudTabs(preservingMissingCleanTabPaths: Bool = false) {
        guard !shared.isICloudFrozen, !shared.isICloudColdStartConnecting else { return }
        var changed = false
        for i in tabs.indices {
            let previousPage = tabs[i].currentPage
            // 「前进」栈里还有文件夹，条件和记录里的文稿不一样，所以分开做，不用 removeDocuments
            let keepCurrent = preservingMissingCleanTabPaths
                || existingSession(for: tabs[i]).map(Self.holdsOldPage) == true
            let replaced = tabs[i].replaceDocumentsWithStartPage(preservingCurrentPage: keepCurrent) { p in
                WorkspacePath.isICloudContainerPath(p) && !store.isFile(p)
            }
            if replaced { changed = true }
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
            return !(store.isFile(p) || store.mayStillExist(p))
        }
    }

    /// 启动时留着的标签页，所在的外部文件夹扫到了，里面却没有这一篇：换成起始页，说一声。
    /// 已经有会话的不动：从备份恢复的，页面自己会说原文件怎么了。
    func dropMissingDocuments(where isMissing: (String) -> Bool) {
        var missingNames: [String] = []
        var updated = tabs
        for i in updated.indices {
            updated[i].replaceDocumentsWithStartPage(preservingCurrentPage: existingSession(for: tabs[i]) != nil) { path in
                guard isMissing(path) else { return false }
                missingNames.append(WorkspacePath.name(of: path))
                return true
            }
        }
        if !missingNames.isEmpty { tabs = updated }
        if recentlyClosed.contains(where: { $0.documentPath.map(isMissing) == true }) {
            recentlyClosed.removeAll { $0.documentPath.map(isMissing) == true }
        }
        if let notice = Self.missingDocumentsNotice(missingNames) { showToast(notice) }
    }

    private static func missingDocumentsNotice(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        return "上次打开的文稿已移动或删除：\(Set(names).sorted().prefix(2).joined(separator: "、"))。"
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
            copy.removeDocuments(where: WorkspacePath.isICloudContainerPath)
            return copy
        }
        let scrubbedClosed = saved.recentlyClosed.map {
            closedTabs($0, removingDocumentsWhere: WorkspacePath.isICloudContainerPath)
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
        let cleaned = saved.tabs.map { tab -> BrowserTab in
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
