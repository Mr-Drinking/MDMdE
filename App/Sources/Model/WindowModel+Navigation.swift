// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WindowModel 的导航：后退、前进、历史跳转、打开文稿和链接，以及离开文稿、关标签页之前先把文稿安顿好的那一套事务。
// 这些事务绑定的是「发起时的那个标签页上的那篇文稿」（修复重构计划 1B）；存盘期间哪些标签页不接新的导航和关闭，
// 由核心文件记（`beginSettlingTabs` / `endSettlingTabs`）。

import Foundation
import MarkdownCore
import SwiftUI
import UIKit

extension WindowModel {
    // MARK: 后退 / 前进与边缘侧滑「来时路」

    var canTapBack: Bool {
        switch navBehavior {
        case .parentPath: return currentDocument != nil
        case .previousFile: return currentTab.canGoBackInHistory
        case .switchTab: return currentIndex > 0
        }
    }

    var forwardActsAsNewTab: Bool {
        navBehavior == .switchTab && currentIndex >= tabs.count - 1
    }

    var canTapForward: Bool {
        switch navBehavior {
        case .parentPath: return !currentTab.pathForwardStack.isEmpty
        case .previousFile: return currentTab.canGoForwardInHistory
        case .switchTab: return true
        }
    }

    func tapBack(usesSidebar: Bool) {
        dismissKeyboard()
        switch navBehavior {
        case .parentPath:
            guard let doc = currentDocument else { return }
            let parent = WorkspacePath.parent(of: doc)
            if tabs.indices.contains(currentIndex) {
                tabs[currentIndex].pathForwardStack.append(doc)
            }
            revealInFileTree(parent.isEmpty ? doc : parent, usesSidebar: usesSidebar)
        case .previousFile:
            guard tabs.indices.contains(currentIndex) else { return }
            var h = tabs[currentIndex].history
            guard h.goBack() else { return }
            leaveCurrentDocumentIfNeeded { tabIndex in
                var liveHistory = self.tabs[tabIndex].history
                if liveHistory.goBack() {
                    // 存盘期间可能已经切到别的标签页：这时不拍照，拍到的会是别的页面
                    if self.tabs[tabIndex].id == self.selectedID { self.captureCurrentTabSnapshot() }
                    withAnimation(.snappy(duration: 0.22)) {
                        self.tabs[tabIndex].history = liveHistory
                    }
                    self.shared.pruneAllUnusedSessions()
                }
            }
        case .switchTab:
            guard currentIndex > 0 else { return }
            selectTab(tabs[currentIndex - 1].id)
        }
    }

    func tapForward(usesSidebar: Bool) {
        dismissKeyboard()
        switch navBehavior {
        case .parentPath:
            guard tabs.indices.contains(currentIndex),
                  let nextPath = tabs[currentIndex].pathForwardStack.popLast()
            else { return }
            if store.isFile(nextPath) {
                openFile(nextPath)
            } else if store.isFolder(nextPath) {
                revealInFileTree(nextPath, usesSidebar: usesSidebar)
            }
        case .previousFile:
            guard tabs.indices.contains(currentIndex) else { return }
            var h = tabs[currentIndex].history
            guard h.goForward() else { return }
            leaveCurrentDocumentIfNeeded { tabIndex in
                var liveHistory = self.tabs[tabIndex].history
                if liveHistory.goForward() {
                    if self.tabs[tabIndex].id == self.selectedID { self.captureCurrentTabSnapshot() }
                    withAnimation(.snappy(duration: 0.22)) {
                        self.tabs[tabIndex].history = liveHistory
                    }
                    self.shared.pruneAllUnusedSessions()
                }
            }
        case .switchTab:
            if currentIndex + 1 < tabs.count {
                selectTab(tabs[currentIndex + 1].id)
            } else {
                newTab()
            }
        }
    }

    func upLevelsForCurrentDocument() -> [UpLevel] {
        guard let doc = currentDocument else { return [] }
        return WorkspacePath.ancestors(of: doc).map { UpLevel(title: WorkspacePath.name(of: $0), folder: $0) }
    }

    func backHistoryEntries() -> [(index: Int, page: TabPage)] {
        currentTab.history.backEntries.map { ($0.index, $0.page.page) }
    }

    func forwardHistoryEntries() -> [(index: Int, page: TabPage)] {
        currentTab.history.forwardEntries.map { ($0.index, $0.page.page) }
    }

    func jumpToHistory(index: Int) {
        guard tabs.indices.contains(currentIndex) else { return }
        dismissKeyboard()
        var h = tabs[currentIndex].history
        guard h.jump(to: index) else { return }
        leaveCurrentDocumentIfNeeded { tabIndex in
            var liveHistory = self.tabs[tabIndex].history
            if liveHistory.jump(to: index) {
                withAnimation(.snappy(duration: 0.2)) { self.tabs[tabIndex].history = liveHistory }
                self.shared.pruneAllUnusedSessions()
            }
        }
    }

    var canGoBackAlongTrail: Bool {
        if isAddressEditing { return true }
        if currentTab.canGoBackInHistory { return true }
        if let opener = currentTab.openerID, tabs.contains(where: { $0.id == opener }) { return true }
        return currentPage != .startPage
    }

    var previousTrailPage: TabPage? {
        if let prev = currentTab.history.previousPage { return prev.page }
        if let opener = currentTab.openerID, let openerTab = tabs.first(where: { $0.id == opener }) {
            return openerTab.currentPage
        }
        return currentPage != .startPage ? .startPage : nil
    }

    var nextTrailPage: TabPage? {
        currentTab.history.nextPage?.page
    }

    func goBackAlongTrail() {
        dismissKeyboard()
        if isAddressEditing { endAddressEditing(); return }
        if tabs.indices.contains(currentIndex) {
            var h = tabs[currentIndex].history
            if h.goBack() {
                leaveCurrentDocumentIfNeeded { tabIndex in
                    var liveHistory = self.tabs[tabIndex].history
                    if liveHistory.goBack() {
                        self.tabs[tabIndex].history = liveHistory
                        self.shared.pruneAllUnusedSessions()
                    }
                }
                return
            }
        }
        if let opener = currentTab.openerID, tabs.contains(where: { $0.id == opener }) {
            selectedID = opener
            return
        }
        if tabs.indices.contains(currentIndex), currentPage != .startPage {
            leaveCurrentDocumentIfNeeded { tabIndex in
                guard self.tabs[tabIndex].currentPage != .startPage else { return }
                var liveHistory = self.tabs[tabIndex].history
                liveHistory.prependAndJumpToRoot(TabHistoryEntry(page: .startPage, display: .edit))
                self.tabs[tabIndex].history = liveHistory
                self.shared.pruneAllUnusedSessions()
            }
        }
    }

    func goForwardAlongTrail() {
        guard tabs.indices.contains(currentIndex) else { return }
        dismissKeyboard()
        var h = tabs[currentIndex].history
        guard h.goForward() else { return }
        leaveCurrentDocumentIfNeeded { tabIndex in
            var liveHistory = self.tabs[tabIndex].history
            if liveHistory.goForward() {
                self.tabs[tabIndex].history = liveHistory
                self.shared.pruneAllUnusedSessions()
            }
        }
    }

    // MARK: 打开文稿与链接

    func openFileFromFileTree(_ path: String) {
        switch fileTreeOpenBehavior {
        case .newTab:
            // 当前页是空的起始页就用掉它（「打开文稿」也用这一条判断）
            openFile(path, display: .edit, inNewTab: !currentTab.isEmptyStartPage)
        case .replaceCurrent:
            openFile(path, display: .edit, inNewTab: false)
        }
    }

    func openFile(_ path: String, display: DocDisplay = .edit, inNewTab: Bool = false, forcePlainText: Bool = false) {
        if store.standaloneFileNeedsReauth(at: path) {
            showToast("请从“文件”App重新打开“\(WorkspacePath.name(of: path))”以恢复访问权限。")
            return
        }
        if store.workspaceNeedsReauth(forPath: path),
           let ws = store.workspace(named: WorkspacePath.workspace(of: path))
        {
            requestOpenExternalFolder(reauthWorkspaceID: ws.id)
            return
        }
        guard store.isFile(path), let url = store.url(for: path) else { return }
        if !forcePlainText && !store.isEditableTextFile(path) {
            collapsePersistentFileSheet()
            pendingQuickLookTask?.cancel()
            if store.isCloudOnlyFile(path) {
                showToast("正在从iCloud下载“\(WorkspacePath.name(of: path))”…")
                pendingQuickLookTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let localURL = try await store.ensureDownloaded(path: path)
                        guard !Task.isCancelled else { return }
                        quickLookURL = localURL
                    } catch {
                        guard !Task.isCancelled else { return }
                        if let dl = error as? ICloudDownloadError, case .cancelled = dl { return }
                        showError(title: "无法下载文件", message: error.localizedDescription)
                    }
                }
                return
            }
            if store.canRequestDownload(for: path) {
                ICloudSyncService.triggerDownloadIfNeeded(at: url, placeholderURL: nil)
            }
            // 系统的全屏快速查看，自带「完成」；原来放在面板里，SVG 等文件看完关不掉（作者指出）
            quickLookURL = url
            return
        }

        collapsePersistentFileSheet()
        pendingQuickLookTask?.cancel()
        overlayAutoDismissID += 1
        lastOpenedFolder = WorkspacePath.parent(of: path)
        shared.noteRecent(path)

        if !inNewTab, let other = tab(showingDocument: path), other.id != selectedID {
            selectTab(other.id)
            if display != .edit, let idx = tabs.firstIndex(where: { $0.id == other.id }) {
                tabs[idx].display = display
            }
            retrySessionIfFailed(path)
            return
        }

        if inNewTab {
            if display != .preview, let existing = tab(showingDocument: path) {
                selectTab(existing.id)
                if let idx = tabs.firstIndex(where: { $0.id == existing.id }) {
                    tabs[idx].display = display
                }
                retrySessionIfFailed(path)
            } else {
                withAnimation(.snappy(duration: 0.22)) {
                    newTab(page: .document(path), display: display, openerID: selectedID)
                }
                retrySessionIfFailed(path)
            }
            return
        }

        if currentDocument == path {
            if tabs.indices.contains(currentIndex) {
                tabs[currentIndex].display = display
                tabs[currentIndex].pathForwardStack.removeAll()
            }
            retrySessionIfFailed(path)
            return
        }

        leaveCurrentDocumentIfNeeded { tabIndex in
            withAnimation(.snappy(duration: 0.22)) {
                self.tabs[tabIndex].navigate(to: .document(path), display: display)
                self.tabs[tabIndex].pathForwardStack.removeAll()
            }
            self.retrySessionIfFailed(path)
            self.shared.pruneAllUnusedSessions()
        }
    }

    /// 打开指定文稿并定位到 1 基行号（供全文搜索命中条目跳转使用）。
    func openFile(_ path: String, atOneBasedLine oneBasedLine: Int) {
        let zeroBased = max(0, oneBasedLine - 1)
        openFile(path)
        jumpToHeading(line: zeroBased, inDocument: path)
    }

    private func retrySessionIfFailed(_ path: String) {
        if let existing = sessions.existingSession(for: path), existing.loadError != nil {
            existing.retryOpening()
        }
    }

    /// 文件操作被这篇文稿挡下以后，提示框上的「打开文稿」（修复重构计划 3E-6 第 2 件）：本窗口已经有标签页开着它
    /// 就切过去（它就在当前页就留在这里）。没有的话，当前页是一张空的起始页就在这一页打开，和从文件列表打开时用掉它
    /// 是同一条判断（`BrowserTab.isEmptyStartPage`，3E-6 补，作者 2026-12-17 定）；不是就新开一个标签页，原来的当前页不动。
    ///
    /// 挡住的会话可能开在别的窗口里，也可能已经不在任何标签页上、只是还留在会话池里（关不掉的会话不会被修剪掉）。
    /// 打开的都是池里那个会话，带着没存的字、横幅和冲突提示，不从磁盘重新读一份（`documentSession(for:)` 取的就是它）。
    /// 和原件断开了的（在别处被删、iCloud 用不了），文件列表里可能已经没有它，也照样打开，所以不走 `openFile` 的那些检查。
    /// 会话已经不在了（这期间在别处处理掉了）就按平常的打开走，文件也不在了就提示找不到。
    /// 在设置页里关 iCloud 云盘被挡下时，提示框挂在设置页上：先收起设置再打开。
    func openBlockingDocument(_ path: String) {
        if activeSheet == .settings { activeSheet = nil }
        if currentDocument == path {
            collapsePersistentFileSheet()
            return
        }
        if let existing = tab(showingDocument: path) {
            collapsePersistentFileSheet()
            selectTab(existing.id)
            return
        }
        let usesCurrentTab = currentTab.isEmptyStartPage
        guard sessions.existingSession(for: path) != nil else {
            if store.isFile(path) {
                openFile(path, inNewTab: !usesCurrentTab)
            } else {
                showToast("找不到“\(WorkspacePath.name(of: path))”。它可能已被移动或删除。")
            }
            return
        }
        if usesCurrentTab {
            // 和从文件列表在空的起始页上打开走同一笔导航：起始页上没有要先安顿的文稿，当场换页
            collapsePersistentFileSheet()
            leaveCurrentDocumentIfNeeded { tabIndex in
                withAnimation(.snappy(duration: 0.22)) {
                    self.tabs[tabIndex].navigate(to: .document(path), display: .edit)
                    self.tabs[tabIndex].pathForwardStack.removeAll()
                }
            }
            return
        }
        withAnimation(.snappy(duration: 0.22)) {
            newTab(page: .document(path), display: .edit, openerID: selectedID)
        }
    }

    /// 打开文稿里的链接。指向别的文稿时按设置在新标签页或当前标签页打开；长按菜单里可以指定（inNewTab）。
    func openMarkdownLink(_ rawLink: String, fromDocument sourcePath: String, inNewTab: Bool? = nil) {
        let newTab = inNewTab ?? opensFileLinksInNewTab
        var trimmed = rawLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return }

        // 预览页长按链接给出的是按 <base> 解析后的绝对地址（mdmde-asset://ws/…），换回相对工作区根目录的路径
        let assetOrigin = WorkspaceAssetSchemeHandler.origin
        if trimmed.lowercased().hasPrefix(assetOrigin) {
            trimmed = "/" + trimmed.dropFirst(assetOrigin.count)
            // 页内 #锚点 被 WebKit 按 <base href="mdmde-asset://ws/目录/"> 解析成了 "/目录/#锚点" 或 "/#锚点"，不误当外部文稿
            if let hashIdx = trimmed.firstIndex(of: "#") {
                let beforeHash = String(trimmed[..<hashIdx])
                if beforeHash.hasSuffix("/") {
                    return
                }
            }
        } else if trimmed.lowercased().hasPrefix(PreviewSchemeHandler.origin) {
            return
        }

        let lowered = trimmed.lowercased()
        if (lowered.hasPrefix("http://") || lowered.hasPrefix("https://")
            || lowered.hasPrefix("mailto:") || lowered.hasPrefix("tel:") || lowered.hasPrefix("sms:")),
           let url = URL(string: trimmed)
        {
            pendingExternalURL = url
            return
        }

        switch LocalLinkMatch.resolve(trimmed, from: sourcePath, files: store.files, folders: store.folders) {
        case .exact(let matched):
            openFile(matched, display: currentDisplay == .preview ? .preview : .edit, inNewTab: newTab)
        case .caseMismatch(let actualPath):
            pendingMissingLocalLink = PendingMissingLink(
                rawLink: trimmed,
                suggestedPath: nil,
                caseMismatchPath: actualPath,
                openInNewTab: newTab
            )
        case .missing(let suggested):
            pendingMissingLocalLink = PendingMissingLink(
                rawLink: trimmed,
                suggestedPath: suggested,
                caseMismatchPath: nil,
                openInNewTab: newTab
            )
        }
    }

    func confirmOpenExternalURL(_ url: URL) {
        UIApplication.shared.open(url) { [weak self] ok in
            if !ok {
                MainActor.assumeIsolated {
                    self?.showError(title: "无法打开链接", message: url.absoluteString)
                }
            }
        }
    }

    // MARK: 离开文稿之前先安顿好

    private func isDocumentReferencedOutside(_ path: String, excludingTabIDs: Set<UUID> = []) -> Bool {
        for win in shared.registeredWindows {
            for tab in win.tabs {
                if win === self, excludingTabIDs.contains(tab.id) { continue }
                if tab.documentPath == path { return true }
            }
        }
        return false
    }

    /// 同标签离开当前文稿（换文稿、前进、后退、回起始页）之前先把它安顿好：有改动先存盘，存不进、有冲突没处理、
    /// 原件已在别处被删时拦下来问用户。安顿好之后才调用 `navigate`，传给它来源标签页此刻的下标。
    ///
    /// 这笔导航绑定的是「发起时的那个标签页上的那篇文稿」。存盘是异步的，回来时用户可能已经新开或切到了别的标签页，
    /// 所以 `navigate` 里只能按传进去的下标改标签页，不能再读 `currentIndex`、`selectedID`。
    private func leaveCurrentDocumentIfNeeded(before navigate: @escaping (_ tabIndex: Int) -> Void) {
        guard tabs.indices.contains(currentIndex) else { return }
        leaveDocument(currentDocument, inTab: selectedID, before: navigate)
    }

    /// - Parameters:
    ///   - expectedDocument: 发起导航时来源标签页显示的文稿（起始页为 nil）。到执行时标签页已经不在这一页，导航就作废。
    ///   - sourceTabID: 发起导航的标签页。重试（补救框处理完之后）原样带回这两个值，不重新读当前选中的标签页。
    private func leaveDocument(
        _ expectedDocument: String?,
        inTab sourceTabID: UUID,
        before navigate: @escaping (_ tabIndex: Int) -> Void
    ) {
        // 正在存盘或待关的标签页不接新的导航：否则它会先被改成别的文稿，再被当成原来那篇关掉
        guard !isSettlingTabs([sourceTabID]) else { return }
        guard let tabIndex = tabs.firstIndex(where: { $0.id == sourceTabID }),
              tabs[tabIndex].documentPath == expectedDocument
        else { return }
        guard let leavingDoc = expectedDocument,
              !isDocumentReferencedOutside(leavingDoc, excludingTabIDs: [sourceTabID]),
              let session = sessions.existingSession(for: leavingDoc),
              session.needsAttentionBeforeLeaving
        else {
            navigate(tabIndex)
            return
        }
        beginSettlingTabs([sourceTabID])
        dismissKeyboard()
        let retry: () -> Void = { [weak self] in
            self?.leaveDocument(expectedDocument, inTab: sourceTabID, before: navigate)
        }
        Task {
            defer { endSettlingTabs([sourceTabID]) }
            // 和原件断开了（原件已被删、iCloud 用不了）时 flushSaveIfNeeded 直接返回 false，不会往旧路径上写。
            // 返回 false 以后再问一遍还要不要拦：存盘刚落盘原件就被删了的话，已经没有没保存的改动，照常离开
            var blockedReason: PendingUnsavedClose.Reason?
            if let liveSession = sessions.existingSession(for: leavingDoc),
               !(await liveSession.flushSaveIfNeeded()),
               liveSession.needsAttentionBeforeLeaving
            {
                blockedReason = liveSession.unsavedCloseReason
            }
            // 存盘期间标签页可能被关掉、挪了位置，或者已经不在那篇文稿上：按标识重新找，对不上就作废。
            // 补救框也一样：标签页已经不在那一页，它就没有对象了
            guard let liveIndex = tabs.firstIndex(where: { $0.id == sourceTabID }),
                  tabs[liveIndex].documentPath == expectedDocument
            else { return }
            if let blockedReason {
                // 已经有一个补救框在等用户回答：这笔导航作废，不顶掉它
                guard pendingUnsavedClose == nil else { return }
                if selectedID != sourceTabID { selectTab(sourceTabID) }
                requestOverviewDismiss()
                pendingUnsavedClose = PendingUnsavedClose(path: leavingDoc, reason: blockedReason, retry: retry)
                return
            }
            // 换页的是后台标签页：它的旧截图作废，免得标签页总览里还是原来那一页
            if sourceTabID != selectedID { tabSnapshots.removeValue(forKey: sourceTabID) }
            navigate(liveIndex)
        }
    }

    // MARK: 关标签页

    func closeTab(_ id: UUID) {
        closeAfterSavingStandaloneTabs([id]) { outcome in
            guard outcome.tabIDs.contains(id), let tab = self.tabs.first(where: { $0.id == id }) else { return }
            self.finishClosingTab(id, recordInHistory: outcome.recordsInHistory(tab))
        }
    }

    /// 横幅上的「关闭标签页」：关掉和原件断开了的文稿（在别处被删、iCloud 用不了）的标签页，是用户明确放弃改动。
    /// 跳过存盘与历史记录，由会话池按多窗口引用计数仅在无其他标签页引用时清理会话。
    func closeDetachedDocumentTab(_ id: UUID) {
        finishClosingTab(id, recordInHistory: false)
    }

    private func finishClosingTab(_ id: UUID, recordInHistory: Bool = true) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        dismissKeyboard()
        let closing = tabs[index]
        tabSnapshots.removeValue(forKey: closing.id)
        if recordInHistory {
            recordClosed(closing)
        }

        if tabs.count == 1 {
            let fresh = BrowserTab()
            tabs = [fresh]
            selectedID = fresh.id
            requestOverviewDismiss()
        } else {
            // 关掉后选哪个由 MarkdownCore.TabListLogic 决定（有单元测试）
            let next = TabListLogic.selectionAfterClosing(
                closing.id,
                in: tabs.map(\.id),
                selected: selectedID,
                opener: closing.openerID
            )
            tabs.remove(at: index)
            if let next, next != selectedID {
                selectedID = next
            }
        }
        shared.pruneAllUnusedSessions()
    }

    func closeCurrentTab() { closeTab(selectedID) }

    /// ⌘W 关闭语义：先关当前标签页；若是最后一个标签页且已停在起始页（且存在其他窗口或支持关闭场景），则关闭当前窗口。
    func performCloseCommand() {
        if tabs.count == 1 && currentPage == .startPage, let scene = windowScene {
            let options = UIWindowSceneDestructionRequestOptions()
            options.windowDismissalAnimation = .standard
            UIApplication.shared.requestSceneSessionDestruction(scene.session, options: options) { _ in }
        } else {
            closeCurrentTab()
        }
    }

    func closeOtherTabs(except keepID: UUID) {
        guard tabs.contains(where: { $0.id == keepID }) else { return }
        let ids = Set(tabs.map(\.id)).subtracting([keepID])
        closeAfterSavingStandaloneTabs(ids) { outcome in
            guard self.tabs.contains(where: { $0.id == keepID }) else { return }
            let closing = outcome.tabIDs
            for tab in self.tabs where closing.contains(tab.id) {
                self.tabSnapshots.removeValue(forKey: tab.id)
                if outcome.recordsInHistory(tab) { self.recordClosed(tab) }
            }
            self.tabs.removeAll { closing.contains($0.id) }
            self.selectedID = keepID
            self.shared.pruneAllUnusedSessions()
        }
    }

    func closeAllTabs() {
        dismissKeyboard()
        let ids = Set(tabs.map(\.id))
        closeAfterSavingStandaloneTabs(ids) { outcome in
            let closing = outcome.tabIDs
            for tab in self.tabs.reversed() where closing.contains(tab.id) {
                if outcome.recordsInHistory(tab) { self.recordClosed(tab) }
                self.tabSnapshots.removeValue(forKey: tab.id)
            }
            let remaining = self.tabs.filter { !closing.contains($0.id) }
            self.tabs = remaining.isEmpty ? [BrowserTab()] : remaining
            if !self.tabs.contains(where: { $0.id == self.selectedID }) { self.selectedID = self.tabs[0].id }
            self.requestOverviewDismiss()
            self.shared.pruneAllUnusedSessions()
        }
    }

    /// 关一批标签页这笔事务核对过的结果，交给收尾的闭包。
    private struct TabCloseOutcome {
        /// 还停在发起时那一页上、可以关掉的标签页。存盘期间换了文稿的不在里面。
        let tabIDs: Set<UUID>
        /// 和原件断开了的文稿（在别处被删或移走、iCloud 用不了）：关掉时不记进「最近关闭」（重新打开也打不开）。
        let deletedDocuments: Set<String>

        func recordsInHistory(_ tab: BrowserTab) -> Bool {
            guard let path = tab.documentPath else { return true }
            return !deletedDocuments.contains(path)
        }
    }

    /// 关标签页之前先把里面的文稿安顿好（见 `leaveDocument`），然后调用 `close`。
    private func closeAfterSavingStandaloneTabs(_ ids: Set<UUID>, close: @escaping (TabCloseOutcome) -> Void) {
        // 这笔关闭绑定的是「哪个标签页上的哪一页」：存盘期间标签页换了文稿，就不再关它
        let expectedPages = Dictionary(
            tabs.filter { ids.contains($0.id) }.map { ($0.id, $0.currentPage) },
            uniquingKeysWith: { first, _ in first }
        )
        closeTabs(expecting: expectedPages, deletedDocuments: [], close: close)
    }

    private func closeTabs(
        expecting expectedPages: [UUID: TabPage],
        deletedDocuments knownDeleted: Set<String>,
        close: @escaping (TabCloseOutcome) -> Void
    ) {
        let ids = Set(expectedPages.keys)
        guard !isSettlingTabs(ids) else { return }
        func stillOnExpectedPage(_ tab: BrowserTab) -> Bool { expectedPages[tab.id] == tab.currentPage }
        let documents = Set(tabs.filter(stillOnExpectedPage).compactMap(\.documentPath))
        // 会话一放弃就不在池子里了，所以哪些文稿和原件断开了（原件已被删、iCloud 用不了）要记下来，重试时接着带上。
        // 存前几篇的时候才被删的也要算上，所以不只在开头查一遍：弹框前、收尾时各再查一次
        func deletedDocumentsNow() -> Set<String> {
            knownDeleted.union(documents.filter { sessions.existingSession(for: $0)?.isDetached == true })
        }
        func outcome() -> TabCloseOutcome {
            TabCloseOutcome(tabIDs: Set(tabs.filter(stillOnExpectedPage).map(\.id)), deletedDocuments: deletedDocumentsNow())
        }
        let pathsToFlush = documents.filter { path in
            // 其他窗口或本窗口保留的标签页仍打开该文稿时，不提前关闭也不阻断当前标签关闭
            guard !isDocumentReferencedOutside(path, excludingTabIDs: ids) else { return false }
            guard let session = sessions.existingSession(for: path) else { return false }
            // 和原件断开了（原件已被删、iCloud 用不了）：没有改动、改动已经另存成副本的直接关；还有没留下的改动要拦下来问
            if session.isDetached { return session.needsAttentionBeforeLeaving }
            return store.isStandaloneFile(at: path) || session.needsAttentionBeforeLeaving
        }.sorted()
        guard !pathsToFlush.isEmpty else {
            close(outcome())
            return
        }

        // 先把常驻文件面板钉在当前状态，再收键盘：收键盘会让面板弹出来，这时要弹补救框（「无法保存“X”」），
        // 弹框会挂到正在弹出的面板上，弹不出来，面板也跟着不见（0.2.3 验收 4.6，iPhone 竖屏）
        beginSettlingTabs(ids)
        dismissKeyboard()
        Task {
            defer { endSettlingTabs(ids) }
            for path in pathsToFlush {
                guard let session = sessions.existingSession(for: path), !(await session.flushSaveIfNeeded()) else { continue }
                // 存盘刚落盘原件就被删了（或者这篇没有改动的外部文稿是存前几篇时才被删的）：没有没保存的改动，照常关
                guard session.needsAttentionBeforeLeaving else { continue }
                // 已经有一个补救框在等用户回答：这笔关闭作废，不顶掉它
                guard pendingUnsavedClose == nil else { return }
                if let tab = tab(showingDocument: path) { selectTab(tab.id) }
                requestOverviewDismiss()
                // 不再停在这里关不掉：问另存一份、放弃改动还是取消，处理完再接着关
                pendingUnsavedClose = PendingUnsavedClose(
                    path: path,
                    reason: session.unsavedCloseReason,
                    retry: retryClosingTabs(expecting: expectedPages, deletedDocuments: deletedDocumentsNow(), close: close)
                )
                return
            }
            close(outcome())
        }
    }

    /// 补救框处理完离不开的那一篇之后接着关。原样带回发起时的标签页和页面，不重新读一遍；
    /// 弱引用的闭包单独建，不和 Task 隐式持有的强引用混在一起。
    private func retryClosingTabs(
        expecting expectedPages: [UUID: TabPage],
        deletedDocuments: Set<String>,
        close: @escaping (TabCloseOutcome) -> Void
    ) -> () -> Void {
        { [weak self] in
            self?.closeTabs(expecting: expectedPages, deletedDocuments: deletedDocuments, close: close)
        }
    }

    /// 横幅和补救框都保留原来的页面选择，只有补救框保存成功后才继续离开。
    @discardableResult
    func saveLocalCopy(of session: DocumentSession, beforeLeaving: Bool) async -> Bool {
        let destination = store.localCopyDestination
        guard let name = await session.saveCopyOfCurrentText(into: destination.folder) else {
            let message = beforeLeaving
                ? "无法将副本保存到“\(destination.name)”。标签页仍然打开，请检查可用空间后重试。"
                : "无法将副本保存到“\(destination.name)”，请检查可用空间后重试。"
            showError(title: "无法另存", message: message)
            return false
        }
        await store.rescanAllWorkspacesAsync()
        showToast("已将“\(name)”保存到“\(destination.name)”。")
        return true
    }

    /// 关标签页或切离文稿时这一篇离不开（改动存不进原件、有冲突没处理）：选择另存时先在本机保存副本，
    /// 然后放弃原件上的改动（本机没有改动的冲突文稿只是关掉会话，各个版本留在磁盘上），接着执行原操作。
    func resolveUnsavedClose(_ request: PendingUnsavedClose, keepCopy: Bool) {
        pendingUnsavedClose = nil
        Task {
            if keepCopy {
                // 会话已经不在了（文稿在别处被删、被移走，会话存好关掉了）：没有东西可以另存。说清楚，不接着往下做，
                // 免得用户以为存下了。正常情况下走不到这里：这篇文稿被改名、删掉时补救框已经收起（WindowModel+Persistence.swift）
                guard let session = sessions.existingSession(for: request.path) else {
                    showError(
                        title: "无法另存",
                        message: "“\(WorkspacePath.name(of: request.path))”已经关闭，没有可以另存的更改。"
                    )
                    return
                }
                guard await saveLocalCopy(of: session, beforeLeaving: true) else { return }
            }
            let usedByOtherWindow = shared.registeredWindows.contains { win in
                win !== self && win.tabs.contains { $0.documentPath == request.path }
            }
            if !usedByOtherWindow {
                await sessions.discardAndRemove(prefix: request.path)
            }
            request.retry()
        }
    }

    private func recordClosed(_ tab: BrowserTab) {
        guard tab.currentPage != .startPage else { return }
        recentlyClosed.removeAll { $0.currentPage == tab.currentPage }
        recentlyClosed.insert(tab, at: 0)
        if recentlyClosed.count > 12 { recentlyClosed.removeLast() }
    }

    /// 别处要关掉总览：交给 TabOverviewHost 先淡出。
    private func requestOverviewDismiss() {
        guard showsOverview else { return }
        overviewDismissRequestID += 1
    }
}
