// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WindowModel 的标签页操作：选中、新建、复制、重排、重新打开，标签页总览的开合和卡片，当前标签页的预览与查找，标签页的标题。
// 关标签页要先把里面的文稿存好，和离开文稿是同一套事务，在 WindowModel+Navigation.swift。

import Foundation
import MarkdownCore
import SwiftUI
import UIKit

extension WindowModel {
    // MARK: 选中、新建、复制与重排

    /// 换页时画面怎么动。
    enum PageMotion {
        /// 原地淡入淡出：切标签页、新开和关掉标签页。
        case fade
        /// 在当前标签页里往前走，新的一页从右边压上来；往回退，眼前这一页往右让开（`PagePush`）。
        /// 和右滑同进同退（作者定）：右滑回得来的才这样动，新开的标签页两样都没有。
        case forward, back
    }

    /// 换页。`motion` 为空是当场换，侧滑过来的用：页面已经跟着手指滑出去了。
    /// 总览开着时一律当场换：页面要从卡片里放大出来，自己再动会糊成一团。
    func turnPage(_ motion: PageMotion? = .fade, _ change: () -> Void) {
        screen.push.end()
        guard let motion, !showsOverview else { return withAnimation(nil, change) }
        let start = PageSwipe.Place(self)
        // 总览还没收完的，页面带着缩放，不走过场。搜索页还盖着的，旧的一页本来就看不见，淡出来就是新的一页。没在前台的没人看
        // 照系统导航：只开了「减弱动态效果」照样走，再开「首选交叉淡出过渡」才换成淡入淡出
        if motion != .fade, !overview.isMounted, isSceneActive, !isCoveredBySearch, !UIAccessibility.prefersCrossFadeTransitions,
           let old = snapshotOfCurrentPage() {
            screen.push.begin(forward: motion == .forward, over: old, in: screen.layout)
        }
        withAnimation(.snappy(duration: 0.22), change)
        let place = PageSwipe.Place(self)
        if place == start { screen.push.end() } else { screen.push.arrive(at: place) }
    }

    /// 从列表里拿掉标签页时的动画，总览里照 Safari。没存的字要先存盘，存好才拿掉，那时已经出了按钮的动作，
    /// 所以动画写在拿掉的这一步，不由按钮包在外面。
    /// `leavingNone`：一个都不剩，换上一个起始页。总览里这时不带动画，起始页在原处换上、直接放大出来；旧的边缩边淡，会和放大着的叠在一起。
    func withCloseAnimation(leavingNone: Bool = false, _ change: () -> Void) {
        if showsOverview, !leavingNone { withAnimation(.overviewClose, change) } else { turnPage(.fade, change) }
    }

    /// `keepsKeyboard`：不收键盘，开关预览时用（`takePreviewStep`）。
    func selectTab(_ id: UUID, animated: Bool = true, keepsKeyboard: Bool = false) {
        guard id != selectedID,
              tabs.contains(where: { $0.id == id })
        else { return }
        if !keepsKeyboard { dismissKeyboard() }
        endAddressEditing()
        sessions.snapshotAllAndPersist()
        turnPage(animated ? .fade : nil) { selectedID = id }
    }

    func newTab(
        page: TabPage = .startPage, display: DocDisplay? = nil, openerID: UUID? = nil, animated: Bool = true, keepsKeyboard: Bool = false
    ) {
        if !keepsKeyboard { dismissKeyboard() }
        endAddressEditing()
        collapsePersistentFileSheet()
        let tab = BrowserTab(page: page, display: display, openerID: openerID)
        let insertAt = min(currentIndex + 1, tabs.count)
        turnPage(animated ? .fade : nil) {
            tabs.insert(tab, at: insertAt)
            selectedID = tab.id
        }
        closeTabOverview()
    }

    /// 复制标签页：在原标签页右边插一个一模一样的（停在哪种页上、前进后退记录都带上），选中不变。
    func duplicateTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        var copy = tabs[index]
        copy.id = UUID()
        copy.openerID = id
        tabs.insert(copy, at: index + 1)
        sessionIDByTab[copy.id] = existingSession(for: tabs[index])?.id
        copySettingsState(from: tabs[index], to: copy.id)
        if let thumbnail = tabSnapshots[id] { setThumbnail(thumbnail, for: copy.id) }
    }

    /// 拖动重排（标签条与总览共用）。新顺序由 MarkdownCore.TabListLogic 算出（有单元测试）。
    func reorderTabs(sources: [UUID], before targetID: UUID?) {
        let currentOrder = tabs.map(\.id)
        let newOrder = TabListLogic.reordered(currentOrder, moving: sources, before: targetID)
        guard newOrder != currentOrder else { return }
        let tabByID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        tabs = newOrder.compactMap { tabByID[$0] }
    }

    /// 挪到第 `index` 位（从 0 数），总览里拖动卡片用。
    func placeTab(_ id: UUID, at index: Int) {
        let tabByID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let order = TabListLogic.placing(id, at: index, in: tabs.map(\.id))
        guard order != tabs.map(\.id) else { return }
        tabs = order.compactMap { tabByID[$0] }
    }

    /// ⌃Tab、⌃⇧Tab：循环切换相邻标签页。
    func selectAdjacentTab(offset: Int) {
        guard tabs.count > 1 else { return }
        let next = ((currentIndex + offset) % tabs.count + tabs.count) % tabs.count
        selectTab(tabs[next].id)
    }

    /// ⌘1–⌘9：与 Safari 一致，⌘9 总是最后一个标签页。
    func selectTab(atPosition position: Int) {
        guard !tabs.isEmpty else { return }
        let index = position >= 9 ? tabs.count - 1 : position - 1
        guard tabs.indices.contains(index) else { return }
        selectTab(tabs[index].id)
    }

    /// 只剩一个起始页标签时没有可以关的，不给关闭的菜单项（审计第四节 P3）。
    var hasClosableTab: Bool { tabs.count > 1 || currentPage != .startPage }

    /// 写明有几个（照 Safari）。
    var closeAllTabsTitle: String { tabs.count > 1 ? "关闭所有\(tabs.count)个标签页" : "关闭标签页" }

    // MARK: 重新打开关掉的标签页

    func reopenClosedTab(_ id: UUID) {
        guard let index = recentlyClosed.firstIndex(where: { $0.id == id }) else { return }
        if let path = recentlyClosed[index].documentPath {
            // 等重新授权的，和从文件列表里点它一样：请用户重新选择。这一条留着
            if store.workspaceNeedsReauth(forPath: path), let ws = store.workspace(named: WorkspacePath.workspace(of: path)) {
                requestOpenExternalFolder(reauthWorkspaceID: ws.id)
                return
            }
            if explainsUnknown(path) { return }
        }
        dismissKeyboard()
        let restored = recentlyClosed.remove(at: index)
        // 同一篇的文稿页开着，不等于关掉的预览标签页还在：要同一种页才切过去。设置能同时开几个，总是另开
        if let path = restored.documentPath, let existing = openTabs(on: path).first(where: { $0.currentPage == restored.currentPage }) {
            replaceOpener(restored.id, with: existing.id)
            selectTab(existing.id)
            closeTabOverview()
            return
        }
        var copy = restored
        copy.id = UUID()
        if let path = copy.documentPath, !store.isFile(path), !store.opensAfterFirstScan(path) {
            showToast("文稿“\(WorkspacePath.name(of: path))”已不存在")
            return
        }
        copySettingsState(from: restored, to: copy.id)
        let insertAt = min(currentIndex + 1, tabs.count)
        turnPage {
            tabs.insert(copy, at: insertAt)
            selectedID = copy.id
        }
        // 要等它在标签页里了：改来源也算标签页变了，设置翻到哪里、筛着什么，不在标签页里的当场放掉
        replaceOpener(restored.id, with: copy.id)
        closeTabOverview()
    }

    /// 从它里面新开的，关掉了的也算，来源改认 `new`。
    private func replaceOpener(_ old: UUID, with new: UUID) {
        tabs.replaceOpener(old, with: new)
        recentlyClosed.replaceOpener(old, with: new)
    }

    func reopenMostRecentlyClosedTab() {
        guard let first = recentlyClosed.first else { return }
        reopenClosedTab(first.id)
    }

    // MARK: 同一篇文稿的几个标签页（去哪一个由 MarkdownCore.DocumentTabRules 定）

    /// 开着这个路径现在这一篇的标签页。和原件断开的、冻结的、已经移走的旧页不算。
    func openTabs(on path: String) -> [BrowserTab] {
        let owner = sessions.existingSession(for: path)
        return tabs.filter { tab in
            guard discardedCloseBindings[tab.id] == nil else { return false }
            guard tab.documentPath == path else { return false }
            guard let bound = existingSession(for: tab) else { return true }
            return !bound.isDetached && !bound.isFrozen && !bound.isPendingExternalMoveDetach && bound === owner
        }
    }

    /// 和当前页是同一份文稿的标签页，连它自己。当前页是断开的旧页时，找的是一样断开的那几页，不是后来占了这个路径的另一篇。
    private var tabsOnCurrentDocument: [BrowserTab] {
        let session = existingSession(for: currentTab)
        return tabs.filter { tab in
            guard tab.documentPath == currentDocument, discardedCloseBindings[tab.id] == nil, !isSettlingTabs([tab.id]) else { return false }
            guard let session, let bound = existingSession(for: tab) else { return true }
            return bound === session
        }
    }

    // MARK: 标签页总览

    /// 这些文稿的画面作废：文稿没了，或者同一个路径已经不是原来那一篇。
    func discardThumbnails(where matches: (String) -> Bool, onlyUnopened: Bool = false) {
        for tab in tabs where tab.documentPath.map(matches) == true && !(onlyUnopened && existingSession(for: tab) != nil) {
            setThumbnail(nil, for: tab.id)
        }
    }

    /// 「纯黑背景」开关变了：打开着的文稿，深色的画面底色对不上了，作废，用文字画。没打开过的照用。
    func discardDarkThumbnailsOfOpenDocuments() {
        for tab in tabs where tabSnapshots[tab.id]?.isDark == true && existingSession(for: tab)?.isLoaded == true {
            setThumbnail(nil, for: tab.id)
        }
    }

    /// 这个标签页的画面，没有合用的为 nil：拍的要是它此刻停的那一页。
    /// 深浅色对不上的，有字可画就用字画；重开 App 后还没打开过的照用，总比一张空卡片强。
    func thumbnail(of tab: BrowserTab, isDark: Bool) -> TabThumbnail? {
        guard let shot = tabSnapshots[tab.id], shot.page == tab.currentPage else { return nil }
        if shot.isDark == isDark { return shot }
        return tab.documentPath != nil && existingSession(for: tab)?.isLoaded != true ? shot : nil
    }

    /// 卡片上画什么。没有合用的截图就画个替身，只用打开着的文稿里的字，不为它读盘。
    func overviewPicture(of tab: BrowserTab, isDark: Bool) -> OverviewPicture {
        let content: OverviewPicture.Content = if let shot = thumbnail(of: tab, isDark: isDark) {
            .shot(shot.image)
        } else if let session = existingSession(for: tab) {
            .text(String(session.currentText.prefix(1200)), isEditing: tab.display == .edit)
        } else if let path = tab.documentPath {
            .name(WorkspacePath.name(of: path), symbol: "doc.text")
        } else if tab.currentPage.isSettings {
            .name(title(of: tab), symbol: kind(of: tab).symbol)
        } else {
            .startPage(recent: Array(recent.prefix(4)))
        }
        return OverviewPicture(background: pageBackground(of: tab), content: content)
    }

    /// 重开 App 后还没去看过的、内存吃紧时放掉的，画面从磁盘取。等打开总览才取，不拖慢启动，也不白占内存。
    private func loadStoredThumbnails() {
        guard isPrimaryTabPersistence, let disk = shared.thumbnailDisk else { return }
        let missing = documentsByTab.filter { tabSnapshots[$0.key]?.page != $0.value }
        guard !missing.isEmpty else { return }
        Task {
            // 取的时候标签页可能换了页、拍到了新的
            let found = await disk.load(missing).filter { tab, shot in
                documentsByTab[tab] == shot.page && tabSnapshots[tab]?.page != shot.page
            }
            if !found.isEmpty { adoptStoredThumbnails(found) }
        }
    }

    /// 打开标签页总览；已经开着就收起。总览垫在页面下面，页面自己缩进卡片（TabOverviewTransition.swift）。
    /// 「标签页」「✓」、菜单命令、快捷键（⇧⌘\）都走这里，动画走到一半也照样掉头。
    func toggleTabOverview() {
        if showsOverview { closeTabOverview() } else { openTabOverview() }
    }

    /// 已经开着就不理。
    func openTabOverview() {
        // 菜单命令、快捷键什么时候都按得到：有弹窗先答弹窗；开着表单、共享表单时不理，总览在它们下面。
        // 弹窗正在收起时照开，它在自己的窗口里，碍不着总览
        // 页面还在滑、还没换好的时候也不理
        guard !showsOverview, !isShareSheetOnScreen, activeSheet == nil, pendingActiveSheet == nil, dialogs.all.isEmpty,
              !screen.swipe.isTurning else { return }
        screen.push.end()
        pendingQuickLookTask?.cancel()
        pendingQuickLookTask = nil
        endAddressEditing()
        existingSession(for: currentTab)?.existingEditorController(for: windowID)?.dismissFindNavigatorIfActive()
        captureCurrentTabSnapshot(openingOverview: true)
        loadStoredThumbnails()
        dismissKeyboard()
        collapsePersistentFileSheet()
        // 横屏手机的浮层边栏在页面上面，不收的话会盖住总览
        compactHeightSidebarVisibility = .detailOnly
        showsOverview = true
    }

    /// 收起总览，回到 `id` 那一页（不给就是当前页）。先切好标签页，页面再从它的卡片里放大出来。
    /// 要到某一页上去做的事（新建标签页、打开文稿、地址栏、返回）都先经过这里，总览开着时快捷键照样按得到。
    func closeTabOverview(selecting id: UUID? = nil) {
        guard showsOverview else { return }
        if let id { selectTab(id, animated: false) }
        // 会话先取出来：页面画好没有按会话认。等页面自己去取就晚了一拍，缩略图会先撤掉，露出空白的页面
        if let document = currentDocument { _ = documentSession(for: document, tabID: selectedID) }
        showsOverview = false
    }

    // MARK: 预览与查找

    /// 轻点「预览」：编辑着就打开预览，看着预览就回去编辑。
    /// allowsSplit：放不放得下左右并排，和边栏同一个条件（WorkspaceShell 的 usesSidebar），小手机横屏也算。
    func tapPreview(allowsSplit: Bool) {
        takePreviewStep(DocumentTabRules.togglingPreview(
            of: currentTab, among: tabsOnCurrentDocument, mode: previewMode, allowsSplit: allowsSplit
        ))
    }

    func showPreview(_ mode: PreviewMode, allowsSplit: Bool) {
        takePreviewStep(DocumentTabRules.showingPreview(mode, of: currentTab, among: tabsOnCurrentDocument, allowsSplit: allowsSplit))
    }

    /// 当前这一篇能不能预览。
    var canPreview: Bool { currentDocument.map(DocDisplay.canPreview) ?? false }

    /// 长按「预览」列出的几种方式。
    func previewAlternatives(allowsSplit: Bool) -> [PreviewMode] {
        DocumentTabRules.previewAlternatives(to: previewMode, of: currentTab, among: tabsOnCurrentDocument, allowsSplit: allowsSplit)
    }

    private func takePreviewStep(_ step: DocumentTabRules.PreviewStep?) {
        guard let step, !isSettlingTabs([selectedID]) else { return }
        let session = existingSession(for: currentTab)
        session?.existingEditorController(for: windowID)?.dismissFindNavigatorIfActive()
        let next: DocDisplay = switch step {
        case .change(let display): display
        case .select(let id): tabs.first { $0.id == id }?.display ?? .edit
        case .open(let page): TabHistoryEntry(page: page).display
        case .close(_, let display): display
        }
        // 只剩预览才收键盘。还看得到编辑区的，是同一个编辑区，正在打的字接着打
        if next == .preview { dismissKeyboard() }
        withAnimation(.snappy(duration: 0.22)) {
            switch step {
            case .change(let display):
                tabs[currentIndex].display = display
            case .select(let id):
                selectTab(id, keepsKeyboard: true)
            case .open(let page):
                newTab(page: page, openerID: selectedID, keepsKeyboard: true)
                // 从断开的旧页开出来的，看的也是那一份
                sessionIDByTab[selectedID] = session?.id
            case .close(let home, let display):
                closePreviewTab(returningTo: home, showing: display)
            }
        }
    }

    /// 当前这一篇显不显示行号：单独设过就照它自己的，没设过照设置。会话还没建好时按记着的答（原因见`menuSession`）。
    var showsLineNumbers: Bool {
        guard let path = currentDocument else { return editorPreferences.showsLineNumbers }
        let own = existingSession(for: currentTab).map(\.showsLineNumbers) ?? sessions.showsLineNumbers(for: path)
        return own ?? editorPreferences.showsLineNumbers
    }

    /// 只改这一篇，设置和别的文稿不动。
    func toggleLineNumbers() {
        guard showsEditor, let path = currentDocument, let session = menuSession(for: path, inTab: selectedID) else { return }
        sessions.setShowsLineNumbers(!showsLineNumbers, for: session)
    }

    func triggerFindInCurrentDocument() {
        guard let doc = currentDocument, let session = documentSession(for: doc, tabID: selectedID) else { return }
        collapsePersistentFileSheet()
        // 窄屏的「更多」在常驻面板上。面板退场会结束输入，等它完全消失再交给系统查找框。
        pendingFind = (selectedID, session.id)
        if !isPersistentSheetMounted { presentPendingFind() }
    }

    func presentPendingFind() {
        guard let request = pendingFind else { return }
        pendingFind = nil
        guard selectedID == request.tabID, let session = existingSession(for: currentTab),
              session.id == request.sessionID, !session.isClosed else { return }
        session.editorController(for: windowID, preferences: editorPreferences).presentFindNavigator()
    }

    /// 跳到源码第 line 行（0 基）：大纲、「链接与引用」面板、带 `#标题` 的链接、搜索结果都走这里。写下的位置由 `readingLine(inDocument:)` 读。
    /// `range` 是这一行里要露出来的几个字：段落很长、对准段首还看不到它时，编辑区再往下滚一点。
    func jumpToHeading(line: Int, inDocument path: String, tabID: UUID? = nil, showing range: NSRange? = nil) {
        let id = tabID ?? selectedID
        guard let tab = tabs.first(where: { $0.id == id && $0.documentPath == path }),
              let session = documentSession(for: path, tabID: id) else { return }
        let clamped = max(0, line)
        session.setLiveTopLine(Double(clamped), for: windowID)
        if !session.isLoaded {
            session.setPendingJumpLine(clamped, windowID: windowID)
        }
        if tab.display.showsPreviewOnly(allowsSplit: usesSidebarLayout) {
            // 预览的程序滚动不回报位置，在这里替它记下：打开大纲、切回编辑区都按跳到的这一行
            session.setPreviewScrolledLine(Double(clamped), for: windowID)
        } else if tab.display == .split {
            // 并排着跳：以前在仅预览里看到的地方不算数了，刚切到这一页、正要照它对过去的（`alignForSplit`）也不再对
            session.setPreviewScrolledLine(nil, for: windowID)
        }
        if tab.display == .preview {
            session.scrollPreview(toLine: Double(clamped), windowID: windowID)
        } else {
            session.editorController(for: windowID, preferences: editorPreferences).scrollToZeroBasedLine(clamped, showing: range)
            if tab.display == .split {
                session.scrollPreview(toLine: Double(clamped), windowID: windowID)
            }
        }
    }

    /// 从大纲跳到的标题弹一下，和查找的「下一个结果」一样。跳转是一下子到的，靠它看出落在哪儿；并排时两边都弹。
    func flashHeading(_ heading: Heading, inDocument path: String) {
        guard currentDocument == path, let session = existingSession(for: currentTab) else { return }
        if !currentTab.display.showsPreviewOnly(allowsSplit: usesSidebarLayout) {
            session.existingEditorController(for: windowID)?.flashHeading(heading)
        }
        if currentTab.display != .edit { session.flashPreviewHeading(atLine: heading.line, windowID: windowID) }
    }

    /// 从文件列表打开的「链接与引用」面板里点一处断链。当前页就是这一篇的，在这一页上跳；别的先打开它，停在那一行。
    func openLink(_ item: LinkCheck.BrokenLink, inDocument path: String) {
        guard currentDocument == path, let session = existingSession(for: currentTab), session === sessions.existingSession(for: path) else {
            return openFile(path, atOneBasedLine: item.link.line + 1)
        }
        closeTabOverview()
        endAddressEditing()
        collapsePersistentFileSheet()
        jumpToLink(item, inDocument: path)
    }

    /// 从「链接与引用」面板跳到一处断链，编辑区里它也弹一下。预览里只滚过去。
    func jumpToLink(_ item: LinkCheck.BrokenLink, inDocument path: String) {
        guard currentDocument == path, let session = existingSession(for: currentTab) else { return }
        let link = item.link
        // 正文刚在别处改过、面板还没来得及重查：那里已经不是这个链接了，只跳到那一行
        let isThere = link.length > 0 && link.source(in: session.currentText as NSString) == item.source
        let range = isThere ? NSRange(location: link.start, length: link.length) : nil
        jumpToHeading(line: link.line, inDocument: path, showing: range)
        guard let range, !currentTab.display.showsPreviewOnly(allowsSplit: usesSidebarLayout) else { return }
        session.existingEditorController(for: windowID)?.flash(range)
    }

    /// 大纲里标出的「当前位置」：这个窗口正看着第几行（0 基）。和 `jumpToHeading` 是一对，它写下的位置在这里读出来。
    /// 这篇文稿不在当前标签页、还没载入时为 nil。
    func readingLine(inDocument path: String) -> Int? {
        guard currentDocument == path, let session = existingSession(for: currentTab), session.isLoaded else { return nil }
        return session.readingLine(for: windowID, previewOnly: currentTab.display.showsPreviewOnly(allowsSplit: usesSidebarLayout))
    }

    /// 大纲里收起了哪几个标题。这个窗口还开着这篇文稿就记着，下次打开大纲照旧；不存盘，
    /// 在App里改名、移动会换一个会话，从全部展开重新开始。
    func collapsedHeadings(inDocument path: String) -> Set<String> {
        guard currentDocument == path else { return [] }
        return existingSession(for: currentTab)?.collapsedHeadings(for: windowID) ?? []
    }

    func setCollapsedHeadings(_ keys: Set<String>, inDocument path: String) {
        guard currentDocument == path else { return }
        existingSession(for: currentTab)?.setCollapsedHeadings(keys, for: windowID)
    }

    /// 大纲的长按菜单里有没有「删除」。只读、冲突、断开了的没有。
    func canDeleteFromOutline(ofDocument path: String) -> Bool {
        guard currentDocument == path, let session = existingSession(for: currentTab) else { return false }
        return session.isLoaded && session.canEdit
    }

    /// 从大纲里删掉一节：先核对这一节到哪里为止，对得上再问，用户点了「删除」才删。不能删的说明原因。
    ///
    /// `text` 是列出大纲时的正文，`lines` 按它数。菜单弹着、核对的时候正文可能在另一个窗口、别的 App 里改了，行号就对不上。
    func requestDeleteFromOutline(
        _ heading: Heading, _ lines: Range<Int>, includesSubsections: Bool, of text: String, inDocument path: String
    ) async {
        guard canDeleteFromOutline(ofDocument: path), let session = existingSession(for: currentTab) else { return }
        let removal = await OutlineSection.checkedRemoval(of: lines, from: text) { [analyzer = shared.linkAnalyzer] in
            await analyzer.analysis(of: $0)?.headings
        }
        func refuse(_ reason: String) { showError(title: "无法删除章节", message: reason) }
        guard canDeleteFromOutline(ofDocument: path), existingSession(for: currentTab) === session,
              DocumentSaveSnapshot.sameText(session.currentText, text)
        else { return refuse("文稿刚刚更改过，请再试一次。") }
        // 存好以后链接要插回粘贴的地方，那里删掉了，会插到下一节的标题里
        guard !session.hasPendingAttachments else { return refuse("附件尚未保存，请稍后再试。") }
        guard let removal else { return refuse("无法确定此章节的范围，请在正文中删除。") }
        ask(.deleteSection(PendingSectionDeletion(
            document: PendingDocumentAction(path: path, sessionID: session.id, revision: session.mutationRevision),
            heading: heading.title, lineCount: lines.count, includesSubsections: includesSubsections,
            lines: lines, text: text, removal: removal
        )))
    }

    /// 点了「删除」。能在编辑区里撤销。
    func confirmDeleteFromOutline(_ request: PendingSectionDeletion) {
        guard finishDialog(request.id), let session = request.target(in: sessions), existingSession(for: currentTab) === session,
              !session.hasPendingAttachments, DocumentSaveSnapshot.sameText(session.currentText, request.text) else { return }
        let old = OutlineTree(OutlineScanner.headings(in: request.text)), new = OutlineTree(OutlineScanner.headings(in: request.removal.text))
        let collapsed = session.collapsedHeadings(for: windowID)
        session.setCollapsedHeadings(old.collapsed(collapsed, afterRemoving: request.lines, in: new), for: windowID)
        // 撤销记在这个窗口的编辑器里。只看过预览的还没有编辑器，先建好
        _ = session.editorController(for: windowID, preferences: editorPreferences)
        session.applyExternalBatchReplacement(request.removal.text, edit: request.removal.edit)
    }

    // MARK: 标题与元信息

    func title(of page: TabPage) -> String {
        switch page {
        case .startPage: return "起始页"
        case .settings(let place): return title(of: remaining(place))
        case .document(let path), .preview(let path), .splitPreview(let path): return WorkspacePath.name(of: path)
        }
    }

    func title(of tab: BrowserTab) -> String { title(of: tab.currentPage) }

    /// 名称下面写的：文稿写所在的文件夹，设置写上一级，都不写它自己这一级（作者定）。起始页、设置的第一级没有。
    func subtitle(of tab: BrowserTab) -> String? {
        if let place = tab.currentPage.settingsPlace { return remaining(place).parent.map { settingsMap.path(to: $0) } }
        guard let path = tab.documentPath else { return nil }
        let parent = displayParent(of: path)
        return parent.isEmpty ? nil : parent
    }

    func kind(of page: TabPage) -> TabKind {
        switch page {
        case .startPage: return TabKind(label: "起始页", symbol: "house")
        case .settings: return TabKind(label: "设置", symbol: "gearshape")
        case .document: return TabKind(label: "文稿", symbol: "doc.text")
        case .preview: return TabKind(label: "预览", symbol: "eye")
        case .splitPreview: return TabKind(label: "并排预览", symbol: "rectangle.split.2x1")
        }
    }

    /// 文稿页多分一层：在编辑，还是在原位看预览。
    func kind(of tab: BrowserTab) -> TabKind {
        switch tab.currentPage {
        case .document where tab.display == .edit: return TabKind(label: "编辑", symbol: "doc.text")
        case .document(let path): return kind(of: .preview(path))
        case let page: return kind(of: page)
        }
    }
}
