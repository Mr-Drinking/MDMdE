// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WindowModel 的标签页操作：选中、新建、复制、重排、重新打开，标签页总览用的截图，当前标签页的预览与查找，标签页的标题。
// 关标签页要先把里面的文稿存好，和离开文稿是同一套事务，在 WindowModel+Navigation.swift。

import Foundation
import MarkdownCore
import SwiftUI
import UIKit

extension WindowModel {
    // MARK: 选中、新建、复制与重排

    /// 换页的动画。总览开着时不带：页面要从卡片里放大出来，自己再淡入淡出会糊成一团。
    func withPageAnimation(_ animated: Bool = true, _ change: () -> Void) {
        withAnimation(animated && !showsOverview ? .snappy(duration: 0.22) : nil, change)
    }

    func selectTab(_ id: UUID, animated: Bool = true) {
        guard id != selectedID,
              tabs.contains(where: { $0.id == id })
        else { return }
        captureCurrentTabSnapshot()
        dismissKeyboard()
        endAddressEditing()
        sessions.snapshotAllAndPersist()
        withPageAnimation(animated) { selectedID = id }
    }

    func newTab(page: TabPage = .startPage, display: DocDisplay = .edit, openerID: UUID? = nil, animated: Bool = true) {
        captureCurrentTabSnapshot()
        dismissKeyboard()
        endAddressEditing()
        collapsePersistentFileSheet()
        let tab = BrowserTab(page: page, display: display, openerID: openerID)
        let insertAt = min(currentIndex + 1, tabs.count)
        withPageAnimation(animated) {
            tabs.insert(tab, at: insertAt)
            selectedID = tab.id
        }
        closeTabOverview()
    }

    /// 复制标签页：在原标签页右边插一个一模一样的（页面、显示方式、前进后退记录都带上），选中不变。
    func duplicateTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if id == selectedID {
            captureCurrentTabSnapshot()
        }
        var copy = tabs[index]
        copy.id = UUID()
        copy.openerID = id
        tabs.insert(copy, at: index + 1)
        sessionIDByTab[copy.id] = existingSession(for: tabs[index])?.id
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

    // MARK: 重新打开关掉的标签页

    func reopenClosedTab(_ id: UUID, animated: Bool = true) {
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
        if let path = restored.documentPath, let existing = tab(showingDocument: path) {
            selectTab(existing.id, animated: animated)
            closeTabOverview()
            return
        }
        captureCurrentTabSnapshot()
        var copy = restored
        copy.id = UUID()
        if let path = copy.documentPath, !store.isFile(path), !store.opensAfterFirstScan(path) {
            showToast("文稿“\(WorkspacePath.name(of: path))”已不存在")
            return
        }
        let insertAt = min(currentIndex + 1, tabs.count)
        withPageAnimation(animated) {
            tabs.insert(copy, at: insertAt)
            selectedID = copy.id
        }
        closeTabOverview()
    }

    func reopenMostRecentlyClosedTab() {
        guard let first = recentlyClosed.first else { return }
        reopenClosedTab(first.id)
    }

    /// 显示这篇文稿的标签页，有编辑、并排的优先，其次才是仅预览的。
    func tab(showingDocument path: String) -> BrowserTab? {
        let owner = sessions.existingSession(for: path)
        let matches = tabs.filter { tab in
            guard discardedCloseBindings[tab.id] == nil else { return false }
            guard tab.documentPath == path else { return false }
            guard let bound = existingSession(for: tab) else { return true }
            return !bound.isDetached && !bound.isFrozen && !bound.isPendingExternalMoveDetach && bound === owner
        }
        return matches.first { $0.display != .preview } ?? matches.first
    }

    // MARK: 标签页总览与截图

    /// 抓取当前页面的纯内容截图（起始页、编辑器或预览 WKWebView，裁掉顶栏后面那一截），存给标签页总览的卡片。
    /// 拍不到（视图不在屏幕上）时保留上一张。
    func captureCurrentTabSnapshot() {
        // 进出总览的那半秒不拍：页面带着缩放，拍一张还要占住主线程几帧。没画好的也不拍：拍到的是白页，或者上一篇
        guard !overview.isMounted, isCurrentPageDrawn else { return }
        let shot: TabContentSnapshot?
        switch currentPage {
        case .startPage:
            shot = screen.startPageSnapshot?()
        case .document(let path):
            let session = existingSession(for: currentTab)
            guard let session, session.isLoaded else {
                // 打不开、找不到了，不再摆着原来的画面。还在等的（连 iCloud、下载）留着
                let isGone = session.map { $0.loadError != nil } ?? !(store.isFile(path) || store.mayStillExist(path))
                if isGone { setThumbnail(nil, for: selectedID) }
                return
            }
            // 选了并排、放不下时（竖屏手机），看得见的只有预览
            let isPreviewOnly = currentDisplay.showsPreviewOnly(allowsSplit: usesSidebarLayout)
            shot = session.captureContentSnapshot(display: isPreviewOnly ? .preview : currentDisplay, windowID: windowID)
        }
        if let shot {
            setThumbnail(TabContentSnapshotter.thumbnail(
                of: shot, page: currentPage, in: screen.contentRegion, background: pageBackgroundColor(of: currentTab)
            ), for: selectedID)
        }
    }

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

    /// 重开 App 后还没去看过的、内存吃紧时放掉的，画面从磁盘取。等打开总览才取，不拖慢启动，也不白占内存。
    private func loadStoredThumbnails() {
        guard isPrimaryTabPersistence, let disk = shared.thumbnailDisk else { return }
        let missing = documentsByTab.filter { tabSnapshots[$0.key]?.page != .document($0.value) }
        guard !missing.isEmpty else { return }
        Task {
            // 取的时候标签页可能换了页、拍到了新的
            let found = await disk.load(missing).filter { tab, shot in
                documentsByTab[tab] == shot.page.documentPath && tabSnapshots[tab]?.page != shot.page
            }
            if !found.isEmpty { adoptStoredThumbnails(found) }
        }
    }

    /// 打开标签页总览；已经开着就收起（⇧⌘\）。总览垫在页面下面，页面自己缩进卡片（TabOverviewTransition.swift）。
    /// 菜单命令、快捷键：再按一次就收起。
    func toggleTabOverview() {
        if showsOverview { closeTabOverview() } else { openTabOverview() }
    }

    /// 已经开着就不理：连点两下「标签页」，第二下还是送到这个按钮上，不能又收起来。
    func openTabOverview() {
        // 菜单命令、快捷键什么时候都按得到：有弹窗先答弹窗；开着表单、共享表单时不理，总览在它们下面。
        // 弹窗正在收起时照开，它在自己的窗口里，碍不着总览
        guard !showsOverview, !isShareSheetOnScreen, activeSheet == nil, pendingActiveSheet == nil, dialogs.all.isEmpty else { return }
        pendingQuickLookTask?.cancel()
        pendingQuickLookTask = nil
        endAddressEditing()
        existingSession(for: currentTab)?.existingEditorController(for: windowID)?.dismissFindNavigatorIfActive()
        captureCurrentTabSnapshot()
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

    func tapPreview(allowsSplit: Bool) {
        guard currentDocument != nil, tabs.indices.contains(currentIndex) else { return }
        if let session = existingSession(for: currentTab) {
            session.existingEditorController(for: windowID)?.dismissFindNavigatorIfActive()
        }
        withAnimation(.snappy(duration: 0.22)) {
            if tabs[currentIndex].display != .edit {
                tabs[currentIndex].display = .edit
            } else {
                showPreview(previewMode, allowsSplit: allowsSplit)
            }
        }
    }

    /// allowsSplit：放不放得下左右并排，和边栏同一个条件（WorkspaceShell 的 usesSidebar），小手机横屏也算。
    func showPreview(_ mode: PreviewMode, allowsSplit: Bool) {
        guard let doc = currentDocument, tabs.indices.contains(currentIndex) else { return }
        let effectiveMode = mode.resolved(allowsSplit: allowsSplit)
        if let session = existingSession(for: currentTab) {
            session.existingEditorController(for: windowID)?.dismissFindNavigatorIfActive()
        }
        if effectiveMode != .split { dismissKeyboard() }
        withAnimation(.snappy(duration: 0.22)) {
            switch effectiveMode {
            case .auto, .inPlace:
                tabs[currentIndex].display = .preview
            case .split:
                tabs[currentIndex].display = .split
            case .newTab:
                let sourceID = existingSession(for: currentTab)?.id
                newTab(page: .document(doc), display: .preview, openerID: selectedID)
                sessionIDByTab[selectedID] = sourceID
            }
        }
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

    /// 跳到源码第 line 行（0 基）：大纲、锚点链接、搜索结果都走这里。写下的位置由 `readingLine(inDocument:)` 读。
    func jumpToHeading(line: Int, inDocument path: String, tabID: UUID? = nil) {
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
        }
        if tab.display == .preview {
            session.scrollPreview(toLine: Double(clamped), windowID: windowID)
        } else {
            session.editorController(for: windowID, preferences: editorPreferences).scrollToZeroBasedLine(clamped, animated: false)
            if tab.display == .split {
                session.scrollPreview(toLine: Double(clamped), windowID: windowID)
            }
        }
    }

    /// 大纲里标出的「当前位置」：这个窗口正看着第几行（0 基）。和 `jumpToHeading` 是一对，它写下的位置在这里读出来。
    /// 这篇文稿不在当前标签页、还没载入时为 nil。
    func readingLine(inDocument path: String) -> Int? {
        guard currentDocument == path, let session = existingSession(for: currentTab), session.isLoaded else { return nil }
        return session.readingLine(for: windowID, previewOnly: currentTab.display.showsPreviewOnly(allowsSplit: usesSidebarLayout))
    }

    // MARK: 标题与元信息

    func title(of page: TabPage) -> String {
        switch page {
        case .startPage: return "起始页"
        case .document(let path): return WorkspacePath.name(of: path)
        }
    }

    func title(of tab: BrowserTab) -> String { title(of: tab.currentPage) }

    func subtitle(of tab: BrowserTab) -> String? {
        switch tab.currentPage {
        case .startPage: return nil
        case .document(let path):
            let parent = displayParent(of: path)
            return parent.isEmpty ? nil : parent
        }
    }

    func kind(of page: TabPage) -> TabKind {
        switch page {
        case .startPage: return TabKind(label: "起始页", symbol: "house")
        case .document: return TabKind(label: "文稿", symbol: "doc.text")
        }
    }

    func kind(of tab: BrowserTab) -> TabKind {
        if case .document = tab.currentPage {
            switch tab.display {
            case .edit: return TabKind(label: "编辑", symbol: "doc.text")
            case .preview: return TabKind(label: "预览", symbol: "eye")
            case .split: return TabKind(label: "并排", symbol: "rectangle.split.2x1")
            }
        }
        return kind(of: tab.currentPage)
    }
}
