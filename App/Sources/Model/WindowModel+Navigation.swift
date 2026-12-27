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
    // MARK: 后退、前进与侧滑

    /// 设置里一直能退：退到头，回打开设置的那一页。「返回上一页」退到头，新开的标签页还能回来处（`returnToOpener`）。
    var canTapBack: Bool {
        switch navBehavior {
        case .parentPath: return currentDocument != nil || currentPage.isSettings
        case .previousFile: return currentTab.canGoBackInHistory || openerTab != nil || currentPage.isSettings
        case .switchTab: return currentIndex > 0
        }
    }

    var forwardActsAsNewTab: Bool {
        navBehavior == .switchTab && currentIndex >= tabs.count - 1
    }

    var canTapForward: Bool {
        switch navBehavior {
        case .parentPath: return currentPage.isSettings ? currentTab.canGoForwardInHistory : !currentTab.pathForwardStack.isEmpty
        case .previousFile: return currentTab.canGoForwardInHistory
        case .switchTab: return true
        }
    }

    func tapBack(usesSidebar: Bool) {
        dismissKeyboard()
        switch navBehavior {
        case .parentPath:
            if let place = currentPage.settingsPlace {
                if let parent = place.parent { goUpInSettings(to: parent) } else { leaveSettings() }
                return
            }
            guard let doc = currentDocument else { return }
            let parent = WorkspacePath.parent(of: doc)
            if tabs.indices.contains(currentIndex) {
                tabs[currentIndex].pathForwardStack.append(doc)
            }
            revealInFileTree(parent.isEmpty ? doc : parent, usesSidebar: usesSidebar)
        case .previousFile:
            if currentTab.canGoBackInHistory { stepInHistory { $0.goBack() } } else { returnToOpener() }
        case .switchTab:
            guard currentIndex > 0 else { return }
            selectTab(tabs[currentIndex - 1].id)
        }
    }

    func tapForward(usesSidebar: Bool) {
        dismissKeyboard()
        switch navBehavior {
        // 设置里刚退出来的那几级在访问记录里
        case .parentPath where currentPage.isSettings:
            stepInHistory { $0.goForward() }
        case .parentPath:
            guard tabs.indices.contains(currentIndex), let nextPath = tabs[currentIndex].pathForwardStack.last else { return }
            // 它那一份还没齐，不知道在不在：说一声，这一条留着
            if !store.isFolder(nextPath), explainsUnknown(nextPath) { return }
            tabs[currentIndex].pathForwardStack.removeLast()
            if store.isFolder(nextPath) {
                revealInFileTree(nextPath, usesSidebar: usesSidebar)
            } else if store.isFile(nextPath) || store.opensAfterFirstScan(nextPath) {
                // 「<」只是拉出文件列表，页面一直没离开过：还是原来那一页、原来的样子
                openFile(nextPath, display: currentDisplay, inNewTab: false)
            }
        case .previousFile:
            stepInHistory { $0.goForward() }
        case .switchTab:
            if currentIndex + 1 < tabs.count {
                selectTab(tabs[currentIndex + 1].id)
            } else {
                newTab()
            }
        }
    }

    /// 当前标签页在自己的访问记录里走一步。`<` `>` 设成「返回上一页」时、侧滑、菜单里的「返回」「前进」都走这里。
    /// 侧滑用 `animated: false`：旧页已经跟着手指滑出去了，再加动画会多动一次。
    private func stepInHistory(animated: Bool = true, _ step: @escaping (inout TabHistory<TabHistoryEntry>) -> Bool) {
        guard tabs.indices.contains(currentIndex) else { return }
        var h = tabs[currentIndex].history
        guard step(&h) else { return }
        let isForward = h.currentIndex > tabs[currentIndex].historyIndex
        leaveCurrentDocumentIfNeeded { tabIndex in
            var liveHistory = self.tabs[tabIndex].history
            guard step(&liveHistory) else { return }
            self.turn(to: liveHistory, !animated ? nil : isForward ? .forward : .back, inTabAt: tabIndex)
        }
    }

    /// 记录走到了另一处：换页，网页没画好以前用离开时的画面盖着。存盘回来时可能已经切到别的标签页，这一页看不见，不用盖。
    private func turn(to history: TabHistory<TabHistoryEntry>, _ motion: PageMotion?, inTabAt index: Int) {
        let picture = motion != nil && tabs[index].id == selectedID ? picture(of: history.current) : nil
        turnPage(motion) { tabs[index].history = history }
        if let picture { screen.swipe.cover(with: picture, in: self) }
        shared.pruneAllUnusedSessions()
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
        let motion: PageMotion = index > tabs[currentIndex].historyIndex ? .forward : .back
        leaveCurrentDocumentIfNeeded { tabIndex in
            var liveHistory = self.tabs[tabIndex].history
            if liveHistory.jump(to: index) { self.turn(to: liveHistory, motion, inTabAt: tabIndex) }
        }
    }

    /// 右滑、菜单命令「返回」只在这个标签页自己的记录里退，新开的标签页没有可退的（作者定）。编辑着地址栏时是结束编辑。
    var canGoBackAlongTrail: Bool { isAddressEditing || currentTab.canGoBackInHistory }

    var previousTrailPage: TabPage? { currentTab.history.previousPage?.page }

    /// 在记录里走一步，会停在哪一页上。
    func trailTab(back: Bool) -> BrowserTab {
        var tab = currentTab
        _ = back ? tab.history.goBack() : tab.history.goForward()
        return tab
    }

    /// 没有画面可用时，露出来的是那一页的开头几段字。侧滑一开始就去取：打开着的当场有；没打开的在后台读，读到再填上，先露出空白页。
    func beginTrailPreview() {
        cancelTrailLoads()
        for path in [previousTrailPage, nextTrailPage].compactMap({ $0?.documentPath }) {
            if let session = trailSession(for: path) {
                trailSnippets[path] = Self.trailSnippet(of: session.currentText)
            } else {
                trailLoads.append(Task { [weak self, store] in
                    guard let text = await store.loadText(at: path), !Task.isCancelled else { return }
                    self?.trailSnippets[path] = Self.trailSnippet(of: text)
                })
            }
        }
    }

    /// 用不着了：还没读到的不等了，读到的也不留。
    func endTrailPreview() {
        cancelTrailLoads()
        if !trailSnippets.isEmpty { trailSnippets = [:] }
    }

    private func cancelTrailLoads() {
        for load in trailLoads { load.cancel() }
        trailLoads = []
    }

    /// 露出来的那一页打开着的会话。
    private func trailSession(for path: String) -> DocumentSession? {
        sessions.existingSession(for: path).flatMap { $0.isLoaded ? $0 : nil }
    }

    func trailSnippet(for path: String) -> String { trailSnippets[path] ?? "" }

    private static func trailSnippet(of text: String) -> String { String(text.prefix(1800)) }

    /// 松手要过去了：趁页面还在滑，先把那一篇打开，落地以后早点画好。
    func openTrailDocument(_ page: TabPage?) {
        guard let path = page?.documentPath, trailSession(for: path) == nil else { return }
        _ = documentSession(for: path)
    }

    var nextTrailPage: TabPage? { currentTab.history.nextPage?.page }

    /// 在自己的记录里退一步。侧滑过来的不带动画，页面已经跟着手指滑出去了。
    func goBackAlongTrail(animated: Bool = true) {
        dismissKeyboard()
        if isAddressEditing { return endAddressEditing() }
        closeTabOverview()
        stepInHistory(animated: animated) { $0.goBack() }
    }

    func goForwardAlongTrail(animated: Bool = true) {
        dismissKeyboard()
        closeTabOverview()
        stepInHistory(animated: animated) { $0.goForward() }
    }

    /// 设置按「<」退到头，回打开它的那一页：就在这个标签页里打开的，是它前面那一页；新开的见 `returnToOpener`。
    private func leaveSettings() {
        if let index = currentTab.historyEntries[..<currentTab.historyIndex].lastIndex(where: { !$0.page.isSettings }) {
            jumpToHistory(index: index)
        } else {
            returnToOpener()
        }
    }

    /// 当前标签页是从哪个标签页里新开的。「＋」新建的没有，来源关掉了也没有。
    var openerTab: BrowserTab? { currentTab.openerID.flatMap { opener in tabs.first { $0.id == opener } } }

    /// 「<」退到头，从哪儿来就回哪儿去（作者定）：新开的标签页关掉自己，回来源。右滑做不到这一步，所以和关标签页一样淡入淡出，
    /// 不带退一页的动画（作者定）。没有来源的，设置在这个标签页里退到起始页，别的不动。
    func returnToOpener() {
        if openerTab != nil {
            // 关掉以后选中的就是来源（`TabListLogic.selectionAfterClosing`）
            closeTab(selectedID)
        } else if currentPage.isSettings {
            turnPage(.back) { tabs[currentIndex].history.prependAndJumpToRoot(.startPage) }
        }
    }

    // MARK: 打开文稿与链接

    /// `display` 不给就是为了编辑。正并排着的，打开的也并排：边改边看着预览，换一篇不该把预览弄没。
    /// 正并排着时，打开别的文稿也并排（作者定），不然就是编辑。新建的文稿用它，不看设置里的「默认打开方式」。
    var editingDisplay: DocDisplay { showsEditor && currentDisplay == .split ? .split : .edit }

    /// 打开文稿、设置要不要新开标签页，照设置里选的（作者定）。当前页是空的起始页就用掉它，不新开。
    var opensInNewTab: Bool { openPlacement == .newTab && !currentTab.isEmptyStartPage }

    /// `display`：看成什么样，不给就照设置里的「默认打开方式」。
    /// `inNewTab`：新开标签页还是替换当前的，不给就照设置（`opensInNewTab`）。
    func openFile(
        _ path: String, display asked: DocDisplay? = nil, inNewTab asksNewTab: Bool? = nil,
        onOpened: ((UUID) -> Void)? = nil
    ) {
        let usual = editingDisplay == .edit && editorPreferences.opensInPreview ? .preview : editingDisplay
        // 不能预览的（.txt、.json……）只有编辑
        let display = DocDisplay.canPreview(path) ? asked ?? usual : .edit
        if store.workspaceNeedsReauth(forPath: path),
           let ws = store.workspace(named: WorkspacePath.workspace(of: path))
        {
            requestOpenExternalFolder(reauthWorkspaceID: ws.id)
            return
        }
        // 所在的外部文件夹还没扫到（刚打开 App）：先到这一页等着，扫到了接着打开
        guard store.isFile(path) || store.opensAfterFirstScan(path) else {
            if !explainsUnknown(path) { showToast(Self.missingMessage(for: path)) }
            return
        }
        // iCloud 正在重新连接，没下载的这时下不来，打开了只会停在出错页
        if WorkspacePath.isICloudContainerPath(path), store.stage(ofPath: path) == .waiting, store.isCloudOnlyFile(path),
           sessions.existingSession(for: path) == nil {
            showToast("正在连接iCloud，请稍候…")
            return
        }
        guard !sessions.isBusy(path) else { return }
        if !store.isEditableTextFile(path) {
            guard let url = store.url(for: path) else { return }
            collapsePersistentFileSheet()
            pendingQuickLookTask?.cancel()
            if store.isCloudOnlyFile(path) {
                showToast("正在从iCloud下载“\(WorkspacePath.name(of: path))”…")
                shared.willDownload(path)
                pendingQuickLookTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let localURL = try await store.ensureDownloaded(path: path)
                        guard !Task.isCancelled else { return }
                        ask(.quickLook(QuickLookRequest(url: localURL)))
                    } catch {
                        guard !Task.isCancelled else { return }
                        if let dl = error as? ICloudDownloadError, case .cancelled = dl { return }
                        shared.reportDownloadFailure(of: path, error)
                    }
                }
                return
            }
            if store.canRequestDownload(for: path) {
                ICloudSyncService.triggerDownloadIfNeeded(at: url, placeholderURL: nil)
            }
            // 系统的全屏快速查看，自带「完成」；原来放在面板里，SVG 等文件看完关不掉（作者指出）
            ask(.quickLook(QuickLookRequest(url: url)))
            return
        }

        // 开着总览、正在搜索时从边栏、长按菜单、「文件」App 等处打开文稿：切好以后收起它们，直接到那一页
        defer {
            closeTabOverview()
            endAddressEditing()
        }
        collapsePersistentFileSheet()
        pendingQuickLookTask?.cancel()
        overlayAutoDismissID += 1
        lastOpenedFolder = WorkspacePath.parent(of: path)
        shared.noteRecent(path)

        // 默认先看预览的，已经开着的不改它的样子：正在写的，再点一次还在写
        let open = openTabs(on: path), keepsLook = asked == nil && display == .preview
        if let found = (keepsLook ? open.first { $0.id == selectedID } : nil) ?? DocumentTabRules.tab(
            showing: display, among: open, selected: selectedID, allowsSplit: usesSidebarLayout
        ), let index = tabs.firstIndex(where: { $0.id == found.id }) {
            if found.id == selectedID { tabs[index].pathForwardStack.removeAll() } else { selectTab(found.id) }
            if !keepsLook, !DocumentTabRules.shows(display, found, allowsSplit: usesSidebarLayout) { tabs[index].display = display }
            retrySessionIfFailed(path)
            onOpened?(found.id)
            return
        }

        // 当前页就在这个路径上却不在上面找到的里面：它是断开、冻结或者已经移走的旧页，这个路径现在是另一篇。两页应能并存。
        if asksNewTab ?? opensInNewTab || currentDocument == path {
            newTab(page: .document(path), display: display, openerID: selectedID)
            retrySessionIfFailed(path)
            onOpened?(selectedID)
            return
        }

        dismissKeyboard()
        leaveCurrentDocumentIfNeeded(opening: path) { tabIndex in
            self.turnPage(.forward) {
                self.tabs[tabIndex].navigate(to: .document(path), display: display)
                self.tabs[tabIndex].pathForwardStack.removeAll()
            }
            self.retrySessionIfFailed(path)
            onOpened?(self.tabs[tabIndex].id)
            self.shared.pruneAllUnusedSessions()
        }
    }

    /// 索引里查不到、又不知道在不在的（它那一份没齐）：说清楚怎么了，返回 true。找得到的、能先到那一页等着的、
    /// 确实没有的返回 false，由调用方接着做。
    func explainsUnknown(_ path: String) -> Bool {
        guard !store.isFile(path), !store.opensAfterFirstScan(path) else { return false }
        let name = WorkspacePath.name(of: path)
        let isInICloud = WorkspacePath.isICloudContainerPath(path)
        switch store.stage(ofPath: path) {
        case .complete, .absent: return false
        case .waiting: showToast("正在连接iCloud，请稍候…")
        case .unavailable where isInICloud: showToast("iCloud不可用，无法打开“\(name)”")
        case .unavailable, .incomplete: showToast("暂时无法访问“\(name)”所在的文件夹")
        }
        return true
    }

    static func missingMessage(for path: String) -> String {
        let name = WorkspacePath.name(of: path)
        return WorkspacePath.isICloudContainerPath(path)
            ? "找不到“\(name)”，可能尚未从iCloud同步，或已被删除"
            : "找不到“\(name)”，可能已被移动或删除"
    }

    /// 打开指定文稿并定位到 1 基行号（供全文搜索命中条目跳转使用）。
    func openFile(_ path: String, atOneBasedLine oneBasedLine: Int) {
        let zeroBased = max(0, oneBasedLine - 1)
        openFile(path) { [weak self] tabID in
            self?.jumpToHeading(line: zeroBased, inDocument: path, tabID: tabID)
        }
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
    /// 会话已经关掉就说明，不打开后来占了这个路径的同名文稿。应用内改名也先关掉会话：能改名说明字已经存好，没有要处理的了。
    func openBlockingDocument(_ id: SessionID) {
        let usesCurrentTab = currentTab.isEmptyStartPage && !isSettlingTabs([selectedID])
        guard let target = sessions.session(id: id), !target.isClosed else {
            showToast("挡住操作的文稿已关闭")
            return
        }
        defer { closeTabOverview() }
        collapsePersistentFileSheet()
        if existingSession(for: currentTab) === target { return }
        if let existing = tabs.first(where: { existingSession(for: $0) === target }) {
            selectTab(existing.id)
            return
        }
        if usesCurrentTab {
            leaveCurrentDocumentIfNeeded { tabIndex in
                self.turnPage(.forward) {
                    self.tabs[tabIndex].navigate(to: .document(target.logicalPath), display: .edit)
                    self.tabs[tabIndex].pathForwardStack.removeAll()
                    self.sessionIDByTab[self.tabs[tabIndex].id] = target.id
                }
            }
        } else {
            newTab(page: .document(target.logicalPath), display: .edit, openerID: selectedID)
            sessionIDByTab[selectedID] = target.id
        }
    }

    /// 预览从哪儿读这一页的图片、音视频：最多读到 `root`，相对地址从 `document` 算起。换了 Apple 账号以后留下的旧页都没有，理由同下。
    func mediaFolders(of page: DocumentSession) -> (root: URL?, document: URL?) {
        if page.isFromAnotherAccount { return (nil, nil) }
        return (store.workspaceRootURL(forDocumentPath: page.logicalPath), page.originalURL.deletingLastPathComponent())
    }

    /// 打开着的一页里点了链接。换了 Apple 账号以后留下的旧页，指到 iCloud 里的不能照路径去找：那里现在是新账号的，会打开、新建成别的文稿。
    func openMarkdownLink(_ rawLink: String, in page: DocumentSession, inNewTab: Bool?) {
        if page.isFromAnotherAccount, LinkDestination(href: rawLink, in: page.logicalPath).isInICloud {
            return showError(
                title: "无法打开链接",
                message: "这篇文稿来自另一个Apple账号，链接“\(LinkAddress.decoded(rawLink))”指向那个账号的iCloud云盘。"
            )
        }
        openMarkdownLink(rawLink, fromDocument: page.logicalPath, inNewTab: inNewTab)
    }

    /// 打开文稿里的链接，`rawLink` 是文稿里原样写的。指着哪儿都照 `LinkDestination` 认，和断链检查说的是同一回事。
    /// 指向别的文稿、设置的，按设置在新标签页或当前标签页打开；菜单里可以指定（`inNewTab`）。
    func openMarkdownLink(_ rawLink: String, fromDocument sourcePath: String, inNewTab: Bool? = nil) {
        let link = rawLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return }
        linkLookup?.cancel()
        func correct(to correction: String) {
            ask(.missingLink(PendingMissingLink(rawLink: link, suggestedPath: nil, correction: correction, openInNewTab: inNewTab)))
        }
        switch LinkDestination(href: link, in: sourcePath) {
        case .here: break // 本篇里的只在预览里跳，网页自己滚
        case .external: openExternalLink(link)
        case .misspelled(let correction):
            // 名字的大小写也不对的，一起说对，不让人改两次
            correct(to: LinkDestination.corrections(of: [correction], files: store.files, folders: store.folders, settings: settingsMap)[correction] ?? correction)
        case .settings(let path):
            let map = settingsMap
            switch map.match(path) {
            case .exact(let place): openSettings(at: place, inNewTab: inNewTab)
            case .caseMismatch(let place): correct(to: LinkAddress.encoded(map.path(to: place)))
            case .ambiguous(let places):
                let titles = places.map { "“\(map.title(of: $0))”" }.joined(separator: "或")
                showError(title: "找不到设置", message: "“附件”里有\(places.count)个同名的文件夹，链接“\(LinkAddress.decoded(link))”应写明是\(titles)。")
            case .missing:
                // 「附件」里列着根文件夹，各台设备上不一样
                let isFolder = WorkspacePath.workspace(of: path) == map.title(of: .attachments)
                showError(
                    title: "找不到设置",
                    message: "链接“\(LinkAddress.decoded(link))”指向的设置\(isFolder ? "不在这台设备上，或已改名" : "不存在或已改名")。"
                )
            case .unknown: showToast(store.stage(of: .iCloud) == .waiting ? "正在连接iCloud，请稍候…" : "iCloud不可用，无法打开链接")
            }
        case .section(let scope): openSection(scope)
        case .path(let path, _): openPathLink(link, to: path, from: sourcePath, inNewTab: inNewTab)
        case .unreachable:
            let shown = LinkAddress.decoded(link)
            let reason = if WorkspacePath.hasColonInName(link) {
                "里的名称带有冒号，无法打开"
            } else if WorkspacePath.isExternalScopePath(sourcePath), shown.contains("..") {
                "指向“\(WorkspacePath.name(of: WorkspacePath.workspace(of: sourcePath)))”文件夹外面，无法访问"
            } else {
                "指向的位置无法访问"
            }
            showError(title: "无法打开链接", message: "链接“\(shown)”\(reason)。")
        }
    }

    /// 网页、邮件、电话、短信先问，再交给系统。别的 App 的不支持。
    private func openExternalLink(_ link: String) {
        // `//` 开头的是没写协议的网址
        let address = link.hasPrefix("//") ? "https:" + link : link, scheme = String(address.prefix { $0 != ":" })
        guard ["http", "https", "mailto", "tel", "sms"].contains(scheme.lowercased()) else {
            return showError(title: "无法打开链接", message: "不支持以“\(scheme):”开头的链接。")
        }
        // 端口写成了字、主机名里有花括号
        guard let url = URL(string: address) else { return showError(title: "无法打开链接", message: "链接“\(link)”无效。") }
        ask(.externalURL(url))
    }

    /// 指着放根文件夹的那一层：在文件列表里展开那一节。列表里现在没有这一节的，说清楚怎么了。
    private func openSection(_ scope: WorkspaceDisplayScope) {
        guard let section = WorkspaceSection.allCases.first(where: { $0.displayScope == scope }) else { return }
        if store.listsSection(section) { return revealSection(section) }
        guard section == .iCloud else {
            return showError(title: "找不到文件夹", message: "这台设备上没有打开外部文件夹。请先轻点“打开文件夹…”选择一个。")
        }
        switch store.stage(of: .iCloud) {
        case .waiting: showToast("正在连接iCloud，请稍候…")
        case .absent: showFileOperationError(title: "无法打开文件夹", ICloudDriveDisabledError.folder)
        case .complete, .incomplete, .unavailable: showToast("iCloud不可用，无法打开链接")
        }
    }

    /// 指着斟酌里的一个文件、文件夹，`path` 是它的逻辑路径。
    /// - Parameter isOnDisk: 索引里没有、到磁盘上看过的，有没有；还没看过为 nil。
    private func openPathLink(_ link: String, to path: String, from sourcePath: String, inNewTab: Bool?, isOnDisk: Bool? = nil) {
        func open(_ path: String) {
            // 打开现有文稿由会话池按冻结状态把关，不需要云端许可。编辑着、看着预览、并排着，打开的也一样
            openFile(path, display: currentDisplay, inNewTab: inNewTab) { [weak self] tabID in
                self?.followFragment(of: link, inDocument: path, tabID: tabID)
            }
        }
        var request: PendingMissingLink
        switch LocalLinkMatch.resolve(link, from: sourcePath, files: store.files, folders: store.folders) {
        case .exact(let matched):
            return open(matched)
        case .folder(let folder):
            // GitHub 上点开的是那个文件夹，这里在文件列表里展开它
            return revealInFileTree(folder, usesSidebar: usesSidebarLayout)
        case .caseMismatch(let actualPath):
            request = PendingMissingLink(
                rawLink: link, source: sourcePath, target: path, suggestedPath: nil, caseMismatchPath: actualPath, openInNewTab: inNewTab
            )
        case .missing(let suggested):
            // 写着的那一处没齐、用不了、这台设备上没有，不能说文稿不存在，也不能建议在那里新建
            if explainsUnlisted(path, isFolder: WorkspacePath.isFolderLink(link), open: open) { return }
            // 索引齐着也不一定没有：在“文件”App 里刚放进来的还没扫到，隐藏的扫描不收。看过磁盘再说，和断链检查一样
            guard let isOnDisk else {
                return lookOnDisk(for: path, linkedAs: link) { [weak self] isThere in
                    self?.openPathLink(link, to: path, from: sourcePath, inNewTab: inNewTab, isOnDisk: isThere)
                }
            }
            guard !isOnDisk else {
                return showError(title: "无法打开链接", message: "链接“\(LinkAddress.decoded(link))”指向的项目存在，但斟酌不显示隐藏的文件和文件包里的内容。")
            }
            request = PendingMissingLink(rawLink: link, source: sourcePath, target: path, suggestedPath: suggested, openInNewTab: inNewTab)
        }
        // 询问里的按钮要在iCloud里新建或改开文稿：弹出时签发许可，换号以后按钮不改用新账号的位置。
        if request.targetsICloud {
            guard let permit = try? store.iCloudImportPermit() else {
                showToast("iCloud不可用，无法打开链接")
                return
            }
            request.cloudPermit = permit
        }
        request.names = store.folderNames()
        ask(.missingLink(request))
    }

    /// 链接指着的 `path` 磁盘上有没有。有的先把那一份重扫一遍，索引里就查得到了。
    private func lookOnDisk(for path: String, linkedAs link: String, then proceed: @escaping (_ isThere: Bool) -> Void) {
        let tabID = selectedID, names = Set(LocalLinkMatch.names(writtenAs: path, in: link))
        linkLookup = Task { [weak self, store] in
            let isThere = await store.presenceOnDisk(of: names, atMost: .seconds(2)).values.contains(.present)
            if isThere { await store.rescan(touching: [store.indexPart(of: path)]) }
            // 等的时候切到别的标签页去了，就不再跳过去、弹出来
            if !Task.isCancelled, self?.selectedID == tabID { proceed(isThere) }
        }
    }

    /// 链接指着的在索引里查不到，又不能说没有：说清楚怎么了，返回 true。那一处齐着、确实没有的返回 false。
    private func explainsUnlisted(_ path: String, isFolder: Bool, open: (String) -> Void) -> Bool {
        // 外部文件夹的名字只差大小写的，看真的那一个
        let path = store.withListedRoot(path)
        let isInICloud = WorkspacePath.isICloudContainerPath(path), folder = WorkspacePath.name(of: WorkspacePath.workspace(of: path))
        switch store.stage(ofPath: path) {
        case .complete: return false
        case .absent where isInICloud:
            showFileOperationError(title: isFolder ? "无法打开文件夹" : "无法打开文稿", isFolder ? ICloudDriveDisabledError.folder : .file)
        // 不先开一页等着：扫完也许没有这一篇，也许只差大小写，到那时再点说得清楚
        case .waiting where !isInICloud, .absent where store.isMountingExternalFolder(named: folder):
            showToast("正在读取“\(folder)”，请稍候…")
        case .absent:
            showError(title: "找不到文件夹", message: "这台设备上没有打开“\(folder)”文件夹。请先轻点“打开文件夹…”选择它，再打开这个链接。")
        // 和从别处打开一样：等重新授权的请用户重新选，其余说一声
        case .waiting, .incomplete, .unavailable: open(path)
        }
        return true
    }

    /// 链接带着 `#标题` 时，等那一篇载入完再跳到那里。没有这个标题就说一声，停在上次看的地方。
    private func followFragment(of link: String, inDocument path: String, tabID: UUID) {
        fragmentJump?.cancel()
        guard let fragment = LinkDestination.fragment(of: link) else { return }
        fragmentJump = Task { [weak self] in
            guard let self, let session = await openedSession(for: path, inTab: tabID),
                  let analysis = await shared.linkAnalyzer.analysis(of: session.currentText),
                  !Task.isCancelled, let tab = tabs.first(where: { $0.id == tabID }), existingSession(for: tab) === session
            else { return }
            guard let line = analysis.line(of: fragment) else {
                return showToast("“\(WorkspacePath.name(of: path))”里没有标题“\(fragment.removingPercentEncoding ?? fragment)”")
            }
            jumpToHeading(line: line, inDocument: path, tabID: tabID)
        }
    }

    /// 按钮保留弹出时的请求，换了账号也不改用新账号的位置。
    func confirmMissingLink(_ request: PendingMissingLink) {
        guard finishDialog(request.id) else { return }
        // 写全的地址，从哪一篇里打开都一样
        if let correction = request.correction { return openMarkdownLink(correction, fromDocument: "", inNewTab: request.openInNewTab) }
        if request.targetsICloud {
            guard let permit = request.cloudPermit, permit.isCurrent,
                  store.canUseICloudImportGeneration(permit.generation) else {
                showToast("iCloud不可用，无法打开链接")
                return
            }
        }
        guard let path = (request.caseMismatchPath ?? request.suggestedPath).flatMap({ store.listedPath($0, since: request.names) }) else {
            showToast("找不到“\(request.shownLink)”，可能已被移动或删除")
            return
        }
        if request.caseMismatchPath != nil {
            if store.isFolder(path) { return revealInFileTree(path, usesSidebar: usesSidebarLayout) }
            openFile(path, display: currentDisplay, inNewTab: request.openInNewTab) { [weak self] tabID in
                self?.followFragment(of: request.rawLink, inDocument: path, tabID: tabID)
            }
        } else {
            createDocumentAtFullPath(path, cloudPermit: request.cloudPermit, inNewTab: request.openInNewTab)
        }
    }

    func confirmOpenExternalURL(_ url: URL, id: UUID) {
        guard finishDialog(id) else { return }
        UIApplication.shared.open(url) { [weak self] ok in
            if !ok {
                MainActor.assumeIsolated {
                    self?.showError(title: "无法打开链接", message: url.absoluteString)
                }
            }
        }
    }

    // MARK: 离开文稿之前先安顿好

    private func isDocumentReferencedOutside(_ id: SessionID, excludingTabIDs: Set<UUID> = []) -> Bool {
        for win in shared.registeredWindows {
            for tab in win.tabs {
                if win === self, excludingTabIDs.contains(tab.id) { continue }
                if win.existingSession(for: tab)?.id == id { return true }
            }
        }
        return false
    }

    private func canContinueOpening(_ destination: NavigationDestination?) -> Bool {
        guard let destination else { return true }
        guard store.isFile(destination.path), store.diskURL(for: destination.path) == destination.url,
              !sessions.isBusy(destination.path),
              destination.cloudGeneration.map({ store.isCurrentICloudImportGeneration($0) }) ?? true,
              ImportDiskIdentity(at: destination.url) == destination.identity else {
            showToast("目标文稿已更改或移动，请重新打开")
            return false
        }
        return true
    }

    /// 同标签离开当前文稿（换文稿、前进、后退、回起始页）之前先把它安顿好：有改动先存盘，存不进、有冲突没处理、
    /// 原件已在别处被删时拦下来问用户。安顿好之后才调用 `navigate`，传给它来源标签页此刻的下标。
    ///
    /// 这笔导航绑定的是「发起时的那个标签页上的那篇文稿」。存盘是异步的，回来时用户可能已经新开或切到了别的标签页，
    /// 所以 `navigate` 里只能按传进去的下标改标签页，不能再读 `currentIndex`、`selectedID`。
    func leaveCurrentDocumentIfNeeded(opening path: String? = nil, before navigate: @escaping (_ tabIndex: Int) -> Void) {
        guard tabs.indices.contains(currentIndex) else { return }
        let source = currentTab
        let id = sessionIDByTab[source.id] ?? existingSession(for: source)?.id
        sessionIDByTab[source.id] = id
        var destination: NavigationDestination?
        if let path, let id, sessions.session(id: id)?.needsAttentionBeforeLeaving == true {
            guard let url = store.diskURL(for: path), let identity = ImportDiskIdentity(at: url) else {
                showToast("无法确认目标文稿的位置，请重新打开")
                return
            }
            destination = NavigationDestination(
                path: path, url: url, identity: identity,
                cloudGeneration: WorkspacePath.isICloudContainerPath(path) ? store.iCloudImportFence.generation : nil
            )
        }
        leaveDocument(source.documentPath, expectedSessionID: id, inTab: source.id, destination: destination, before: navigate)
    }

    /// - Parameters:
    ///   - expectedDocument: 发起导航时来源标签页显示的文稿（起始页为 nil）。到执行时标签页已经不在这一页，导航就作废。
    ///   - sourceTabID: 发起导航的标签页。重试（补救框处理完之后）原样带回这两个值，不重新读当前选中的标签页。
    private func leaveDocument(
        _ expectedDocument: String?,
        expectedSessionID: SessionID?,
        inTab sourceTabID: UUID,
        destination: NavigationDestination?,
        before navigate: @escaping (_ tabIndex: Int) -> Void
    ) {
        // 正在存盘或待关的标签页不接新的导航：否则它会先被改成别的文稿，再被当成原来那篇关掉
        guard !isSettlingTabs([sourceTabID]), canContinueOpening(destination) else { return }
        guard let tabIndex = tabs.firstIndex(where: { $0.id == sourceTabID }),
              tabs[tabIndex].documentPath == expectedDocument, sessionIDByTab[sourceTabID] == expectedSessionID
        else { return }
        guard let leavingDoc = expectedDocument,
              let id = expectedSessionID, let session = sessions.session(id: id),
              !isDocumentReferencedOutside(session.id, excludingTabIDs: [sourceTabID]),
              session.needsAttentionBeforeLeaving
        else {
            navigate(tabIndex)
            return
        }
        beginSettlingTabs([sourceTabID])
        dismissKeyboard()
        let retry: () -> Void = { [weak self] in
            self?.leaveDocument(expectedDocument, expectedSessionID: expectedSessionID, inTab: sourceTabID, destination: destination, before: navigate)
        }
        Task {
            defer { endSettlingTabs([sourceTabID]) }
            // 和原件断开了（原件已被删、iCloud 用不了）时 flushSaveIfNeeded 直接返回 false，不会往旧路径上写。
            // 返回 false 以后再问一遍还要不要拦：存盘刚落盘原件就被删了的话，已经没有没保存的改动，照常离开
            var blockedReason: PendingUnsavedClose.Reason?
            var attempts = 0
            while let liveSession = sessions.session(id: session.id),
                  !isDocumentReferencedOutside(session.id, excludingTabIDs: [sourceTabID]),
                  liveSession.needsAttentionBeforeLeaving
            {
                let saved = await liveSession.flushSaveIfNeeded()
                // 存盘期间标签页可能被关掉、挪了位置，或者已经不在那篇文稿上：按标识重新找，对不上就作废。
                guard let currentIndex = tabs.firstIndex(where: { $0.id == sourceTabID }),
                      tabs[currentIndex].documentPath == expectedDocument, sessionIDByTab[sourceTabID] == id
                else { return }
                guard !isDocumentReferencedOutside(session.id, excludingTabIDs: [sourceTabID]) else { break }
                if !liveSession.needsAttentionBeforeLeaving { break }
                if !saved || attempts >= 2 {
                    blockedReason = liveSession.unsavedCloseReason
                    break
                }
                attempts += 1
            }
            // 存盘期间标签页可能被关掉、挪了位置，或者已经不在那篇文稿上：按标识重新找，对不上就作废。
            // 补救框也一样：标签页已经不在那一页，它就没有对象了
            guard let liveIndex = tabs.firstIndex(where: { $0.id == sourceTabID }),
                  tabs[liveIndex].documentPath == expectedDocument, sessionIDByTab[sourceTabID] == id
            else { return }
            guard canContinueOpening(destination) else { return }
            if let blockedReason {
                // 已经有一个补救框在等用户回答：这笔导航作废，不顶掉它
                guard pendingUnsavedClose == nil else { return }
                if selectedID != sourceTabID { selectTab(sourceTabID) }
                closeTabOverview()
                ask(.unsavedClose(PendingUnsavedClose(
                    path: leavingDoc, sessionID: session.id, mutationRevision: session.mutationRevision,
                    tabIDs: [sourceTabID], reason: blockedReason, editorText: session.currentText,
                    destination: destination, retry: retry
                )))
                return
            }
            navigate(liveIndex)
        }
    }

    // MARK: 关标签页

    func closeTab(_ id: UUID) {
        closeAfterSavingTabs([id]) { outcome in
            guard outcome.tabIDs.contains(id), let tab = self.tabs.first(where: { $0.id == id }) else { return }
            self.finishClosingTab(id, recordInHistory: outcome.recordsInHistory(tab))
        }
    }

    /// 横幅上的「关闭标签页」：关掉和原件断开了的文稿（在别处被删、iCloud 用不了）的标签页，是用户明确放弃改动。
    /// 跳过存盘与历史记录。别的标签页还在用这篇时只关这一页，会话留给它们。
    /// 重启后恢复出来、还没另存的字可能是唯一一份，照关标签页的流程先弹补救框。
    func closeDetachedDocumentTab(_ id: UUID, sessionID: SessionID) {
        guard let tab = tabs.first(where: { $0.id == id }), let draft = existingSession(for: tab),
              draft.id == sessionID, draft.isDetached else { return }
        if draft.hasRecoveredChanges && draft.hasUnkeptChanges {
            closeTab(id)
            return
        }
        if pendingUnsavedClose?.sessionID == sessionID { cancelUnsavedClose() }
        if isDocumentReferencedOutside(sessionID, excludingTabIDs: [id]) {
            finishClosingTab(id, recordInHistory: false)
            return
        }
        // 放弃当场核准了才关页，不留下没有标签页的稿。还在恢复、别处正在关它或正在换号时不能当场放弃，
        // 改走关标签页的流程：等完再存，存不了就问。
        let approved = sessions.discardNow(id: sessionID, revision: draft.mutationRevision, text: draft.currentText) {
            finishClosingTab(id, recordInHistory: false)
        }
        if !approved { closeTab(id) }
    }

    /// 外部移动通知给出的新地址在当前工作区索引中的逻辑路径（只读查询，不在索引里或已消失时返回 nil）。
    func movedLocationPath(for session: DocumentSession) -> String? {
        guard session.detachment == .deletedRemotely, let url = session.movedToURL,
              let expected = session.document.movedIdentity,
              let path = store.existingLogicalPath(forFileURL: url), let indexed = store.url(for: path),
              PathIdentity.equalsDiskURL(indexed, url, caseSensitive: true),
              !sessions.isBusy(path), !store.isCloudOnlyFile(path),
              !WorkspacePath.isICloudContainerPath(path) || (store.stage(ofPath: path) == .complete && (try? store.iCloudImportPermit()) != nil),
              ImportDiskIdentity(at: indexed) == expected, FileManager.default.isReadableFile(atPath: indexed.path)
        else { return nil }
        return path
    }

    /// 横幅上的「打开新位置」：若新位置已打开（含仅预览标签页）直接切过去；
    /// 否则有未保留改动时新开标签页保护旧稿，无未保留改动时在当前标签页替换为新会话（预览按新会话重建一次）。
    func openMovedDocument(from tabID: UUID, sessionID: SessionID) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }),
              let session = existingSession(for: tabs[index]),
              session.id == sessionID,
              session.detachment == .deletedRemotely
        else { return }
        guard let newPath = movedLocationPath(for: session) else {
            showToast("找不到新位置的文稿，可能已被移动或删除")
            return
        }
        // 已有标签页开着新位置就直接切换过去，避免重复开两份。先找同一种页，没有的话仅预览的也算。
        func opened(like tab: BrowserTab) -> BrowserTab? {
            let open = openTabs(on: newPath)
            return open.first { $0.currentPage == tab.currentPage.showing(newPath) } ?? open.first
        }
        if let existing = opened(like: tabs[index]) {
            selectTab(existing.id)
            return
        }
        if session.hasUnkeptChanges {
            newTab(page: tabs[index].currentPage.showing(newPath), display: tabs[index].display, openerID: tabID)
            return
        }
        // 打开失败、换号或等待期间页面已改变时，仍保留旧稿和另存入口。
        guard let fresh = documentSession(for: newPath, preparingNewLocation: true), fresh !== session else { return }
        let generation = store.iCloudImportFence.generation
        Task {
            await fresh.waitForOpening()
            guard let tab = tabs.first(where: { $0.id == tabID }), existingSession(for: tab) === session,
                  selectedID == tabID, !isSettlingTabs([tabID]) else { return }
            guard fresh.isLoaded, !fresh.isDetached, !fresh.isFrozen, !fresh.isCheckingExternalRemoval,
                  !fresh.backing.isWriteLockedPermanently, sessions.existingSession(for: newPath) === fresh,
                  !WorkspacePath.isICloudContainerPath(newPath) || store.canUseICloudImportGeneration(generation),
                  movedLocationPath(for: session) == newPath else {
                showToast("无法打开新位置的文稿")
                return
            }
            if let existing = opened(like: tab) {
                selectTab(existing.id)
            } else if session.hasUnkeptChanges {
                newTab(page: tab.currentPage.showing(newPath), display: tab.display, openerID: tabID)
            } else {
                replaceMovedTab(tab, session: session, with: fresh)
            }
        }
    }

    private func replaceMovedTab(_ tab: BrowserTab, session: DocumentSession, with fresh: DocumentSession) {
        let tabID = tab.id, newPath = fresh.logicalPath, newPage = tab.currentPage.showing(newPath)
        let sessionID = session.id
        if pendingUnsavedClose?.sessionID == sessionID { cancelUnsavedClose() }
        let replaceInPlace: () -> Void = { [weak self] in
            guard let self, let liveIndex = self.tabs.firstIndex(where: { $0.id == tabID }) else { return }
            self.setThumbnail(nil, for: tabID)
            self.tabs[liveIndex].navigate(to: newPage, display: tab.display)
            self.tabs[liveIndex].pathForwardStack.removeAll()
            self.discardedCloseBindings.removeValue(forKey: tabID)
            self.sessionIDByTab[tabID] = fresh.id
            self.shared.noteRecent(newPath)
            self.shared.pruneAllUnusedSessions()
        }
        if isDocumentReferencedOutside(sessionID, excludingTabIDs: [tabID]) {
            replaceInPlace()
            return
        }
        let approved = sessions.discardNow(id: sessionID, revision: session.mutationRevision, text: session.currentText) {
            replaceInPlace()
        }
        if !approved {
            // 若旧会话正在恢复或忙，不冒险替换旧页，改为新开标签页打开新位置。
            newTab(page: newPage, display: tab.display, openerID: tabID)
        }
    }

    /// 关掉当前这个预览标签页，回到同一篇的文稿页 `home`，那一页换成 `display` 的样子。文稿还开在那一页上，不用先存盘。
    /// 再点一下「预览」就回来了，不记进「最近关闭」。
    func closePreviewTab(returningTo home: UUID, showing display: DocDisplay) {
        guard let homeIndex = tabs.firstIndex(where: { $0.id == home }) else { return }
        let closing = selectedID
        var updated = tabs
        updated[homeIndex].display = display
        // 从这个预览标签页打开的，来源改认文稿页：只是收起预览，那一篇一直开着，关掉还要回得去
        updated.replaceOpener(closing, with: home)
        recentlyClosed.replaceOpener(closing, with: home)
        tabs = updated
        finishClosingTab(closing, recordInHistory: false, returningTo: home)
    }

    /// `home`：关掉以后去哪一个，不收键盘。不给就按 `TabListLogic` 选。
    func finishClosingTab(_ id: UUID, recordInHistory: Bool = true, returningTo home: UUID? = nil) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if home == nil { dismissKeyboard() }
        let closing = tabs[index]
        withCloseAnimation(leavingNone: tabs.count == 1) {
            setThumbnail(nil, for: closing.id)
            if recordInHistory {
                recentlyClosed.recordClosed(closing)
            }

            if tabs.count == 1 {
                let fresh = BrowserTab()
                tabs = [fresh]
                selectedID = fresh.id
                closeTabOverview()
            } else {
                // 关掉后选哪个由 MarkdownCore.TabListLogic 决定（有单元测试）
                let next = home ?? TabListLogic.selectionAfterClosing(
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
        closeAfterSavingTabs(ids) { outcome in
            guard self.tabs.contains(where: { $0.id == keepID }) else { return }
            let closing = outcome.tabIDs
            self.withCloseAnimation {
                for tab in self.tabs where closing.contains(tab.id) {
                    self.setThumbnail(nil, for: tab.id)
                    if outcome.recordsInHistory(tab) { self.recentlyClosed.recordClosed(tab) }
                }
                self.tabs.removeAll { closing.contains($0.id) }
                self.selectedID = keepID
            }
            self.shared.pruneAllUnusedSessions()
        }
    }

    func closeAllTabs() {
        dismissKeyboard()
        let ids = Set(tabs.map(\.id))
        closeAfterSavingTabs(ids) { outcome in
            let closing = outcome.tabIDs
            let remaining = self.tabs.filter { !closing.contains($0.id) }
            self.withCloseAnimation(leavingNone: remaining.isEmpty) {
                for tab in self.tabs.reversed() where closing.contains(tab.id) {
                    if outcome.recordsInHistory(tab) { self.recentlyClosed.recordClosed(tab) }
                    self.setThumbnail(nil, for: tab.id)
                }
                self.tabs = remaining.isEmpty ? [BrowserTab()] : remaining
                if !self.tabs.contains(where: { $0.id == self.selectedID }) { self.selectedID = self.tabs[0].id }
                self.closeTabOverview()
            }
            self.shared.pruneAllUnusedSessions()
        }
    }

    /// 关一批标签页这笔事务核对过的结果，交给收尾的闭包。
    private struct TabCloseOutcome {
        /// 还停在发起时那一页上、可以关掉的标签页。存盘期间换了文稿的不在里面。
        let tabIDs: Set<UUID>
        /// 和原件断开了的文稿（在别处被删或移走、iCloud 用不了）：关掉时不记进「最近关闭」（重新打开也打不开）。
        let detachedTabs: Set<UUID>

        func recordsInHistory(_ tab: BrowserTab) -> Bool { !detachedTabs.contains(tab.id) }
    }

    private struct ClosingPage {
        let page: TabPage
        let sessionID: SessionID?
    }

    /// 绑定到发起时那一个标签页的那一个会话。两个页面的路径相同，不代表保存或放弃的是同一篇。
    private func closeAfterSavingTabs(_ ids: Set<UUID>, close: @escaping (TabCloseOutcome) -> Void) {
        var expected: [UUID: ClosingPage] = [:]
        for tab in tabs where ids.contains(tab.id) {
            let id = sessionIDByTab[tab.id] ?? existingSession(for: tab)?.id
            sessionIDByTab[tab.id] = id
            expected[tab.id] = ClosingPage(page: tab.currentPage, sessionID: id)
        }
        closeTabs(expecting: expected, detachedTabs: [], close: close)
    }

    private func closeTabs(
        expecting expectedPages: [UUID: ClosingPage],
        detachedTabs knownDetached: Set<UUID>,
        close: @escaping (TabCloseOutcome) -> Void
    ) {
        let ids = Set(expectedPages.keys)
        guard !isSettlingTabs(ids) else { return }
        func stillOnExpectedPage(_ tab: BrowserTab) -> Bool {
            guard let expected = expectedPages[tab.id] else { return false }
            // 发起时还没有会话的恢复页，等待中可能从另一窗口借到一篇。新会话不在原关闭范围。
            let currentID = sessionIDByTab[tab.id] ?? existingSession(for: tab)?.id
            // 有会话的只认会话：等待中外部文件夹可能换了名字，页面的路径跟着变，还是原来那一篇
            return expected.sessionID == currentID && (currentID != nil || expected.page == tab.currentPage)
        }
        // 一次收集整批要放掉和仍被引用的会话。只有真正移除标签页时，才需要分清最后一个引用。
        func plan() -> (outcome: TabCloseOutcome, pending: [DocumentSession]) {
            let current = tabs.filter(stillOnExpectedPage)
            let closing = Set(current.map(\.id))
            var detached = knownDetached
            var documents = Set<SessionID>()
            for tab in current {
                // 明确放弃过的页和断开稿一样不记进「最近关闭」。
                if discardedCloseBindings[tab.id] != nil { detached.insert(tab.id) }
                guard let session = existingSession(for: tab) else { continue }
                documents.insert(session.id)
                if session.isDetached || session.isFrozen || session.isPendingExternalMoveDetach { detached.insert(tab.id) }
            }
            let outcome = TabCloseOutcome(tabIDs: closing, detachedTabs: detached)
            guard !documents.isEmpty else { return (outcome, []) }
            var retained = Set<SessionID>()
            for win in shared.registeredWindows {
                for tab in win.tabs where win !== self || !closing.contains(tab.id) {
                    if let session = win.existingSession(for: tab) { retained.insert(session.id) }
                }
            }
            return (outcome, sessions.pendingRelease(documents, keeping: retained))
        }
        let initial = plan()
        guard !initial.pending.isEmpty else {
            close(initial.outcome)
            return
        }

        // 先把常驻文件面板钉在当前状态，再收键盘：收键盘会让面板弹出来，这时多半要弹补救框（「无法保存“X”」），
        // 面板不在它下面弹上弹下
        beginSettlingTabs(ids)
        dismissKeyboard()
        Task {
            var abandoned = false
            defer {
                endSettlingTabs(ids)
                // 这笔关闭作废时，这一批里此前已明确放弃的页照常关掉，只留下还没处理的
                if abandoned { finishDiscardedPages() }
            }
            var batch = initial
            while !batch.pending.isEmpty {
                let failed = await sessions.flushBeforeRelease(batch.pending)
                // 整批存完或有一篇存不进时才回到这里。检查和移除标签页之间不让出主线程。
                batch = plan()
                guard let session = failed, batch.pending.contains(where: { $0 === session }) else { continue }
                let current = batch.outcome
                let affected = current.tabIDs.filter { expectedPages[$0]?.sessionID == session.id }
                // 已经有一个补救框在等用户回答：这笔关闭作废，不顶掉它
                guard pendingUnsavedClose == nil else {
                    abandoned = true
                    return
                }
                guard let tab = tabs.first(where: { stillOnExpectedPage($0) && existingSession(for: $0) === session })
                else { continue }
                selectTab(tab.id)
                closeTabOverview()
                // 不再停在这里关不掉：问另存一份、放弃改动还是取消，处理完再接着关
                ask(.unsavedClose(PendingUnsavedClose(
                    path: session.logicalPath, sessionID: session.id, mutationRevision: session.mutationRevision,
                    tabIDs: affected, reason: session.unsavedCloseReason, editorText: session.currentText,
                    retry: retryClosingTabs(expecting: expectedPages, detachedTabs: current.detachedTabs, close: close)
                )))
                return
            }
            close(batch.outcome)
        }
    }

    /// 补救框处理完离不开的那一篇之后接着关。原样带回发起时的标签页和页面，不重新读一遍；
    /// 弱引用的闭包单独建，不和 Task 隐式持有的强引用混在一起。
    private func retryClosingTabs(
        expecting expectedPages: [UUID: ClosingPage],
        detachedTabs: Set<UUID>,
        close: @escaping (TabCloseOutcome) -> Void
    ) -> () -> Void {
        { [weak self] in
            self?.closeTabs(expecting: expectedPages, detachedTabs: detachedTabs, close: close)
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
        await store.rescan(touching: [.local])
        showToast("已将“\(name)”保存到“\(destination.name)”")
        return true
    }

    func cancelUnsavedClose() {
        if let id = pendingUnsavedClose?.id { cancelDialog(id) }
    }

    /// 补救框取消了、自动撤下了。
    func finishDiscardedPages() {
        // 一批里面已明确放弃的页不能复活；只取消尚未处理的部分。
        for id in Array(discardedCloseBindings.keys) where !isSettlingTabs([id]) {
            finishClosingTab(id, recordInHistory: false)
        }
    }

    /// 关标签页或切离文稿时这一篇离不开（改动存不进原件、有冲突没处理）：选择另存时先在本机保存副本，
    /// 然后放弃原件上的改动（本机没有改动的冲突文稿只是关掉会话，各个版本留在磁盘上），接着执行原操作。
    func resolveUnsavedClose(_ request: PendingUnsavedClose, keepCopy: Bool) {
        guard finishDialog(request.id) else { return }
        let ids = request.tabIDs
        guard !ids.isEmpty, !isSettlingTabs(ids) else { return }
        beginSettlingTabs(ids)
        Task {
            let id = request.sessionID
            // 先解除这几页的保护，再同步继续原操作。
            let retry: Bool
            if let session = sessions.session(id: id) {
                retry = await settleRemedy(request, session: session, keepCopy: keepCopy)
            } else if keepCopy {
                showError(
                    title: "无法另存",
                    message: "“\(WorkspacePath.name(of: request.path))”已经关闭，没有可以另存的更改。"
                )
                retry = false
            } else {
                retry = ids.contains { sessionIDByTab[$0] == id }
            }
            endSettlingTabs(ids)
            if retry { request.retry() } else { finishDiscardedPages() }
        }
    }

    private func settleRemedy(_ request: PendingUnsavedClose, session: DocumentSession, keepCopy: Bool) async -> Bool {
        let id = session.id
        return await sessions.settleRemedy(
            session, revision: request.mutationRevision, text: request.editorText, reason: request.reason, keepCopy: keepCopy,
            stillRequested: {
                canContinueOpening(request.destination) && tabs.contains {
                    request.tabIDs.contains($0.id) && sessionIDByTab[$0.id] == id
                }
            },
            saveCopy: { await saveLocalCopy(of: session, beforeLeaving: true) },
            referencedOutside: { isDocumentReferencedOutside(id, excludingTabIDs: request.tabIDs) },
            willDiscard: {
                for tabID in request.tabIDs where sessionIDByTab[tabID] == id {
                    discardedCloseBindings[tabID] = id
                }
            }
        )
    }
}
