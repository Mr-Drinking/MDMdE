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

    func selectTab(_ id: UUID, animated: Bool = true) {
        guard id != selectedID,
              tabs.contains(where: { $0.id == id })
        else { return }
        captureCurrentTabSnapshot()
        dismissKeyboard()
        endAddressEditing()
        sessions.snapshotAllAndPersist()
        if animated {
            withAnimation(.snappy(duration: 0.22)) {
                selectedID = id
            }
        } else {
            selectedID = id
        }
    }

    func newTab(page: TabPage = .startPage, display: DocDisplay = .edit, openerID: UUID? = nil, animated: Bool = true) {
        captureCurrentTabSnapshot()
        dismissKeyboard()
        endAddressEditing()
        collapsePersistentFileSheet()
        let tab = BrowserTab(page: page, display: display, openerID: openerID)
        let insertAt = min(currentIndex + 1, tabs.count)
        if animated {
            withAnimation(.snappy(duration: 0.22)) {
                tabs.insert(tab, at: insertAt)
                selectedID = tab.id
            }
        } else {
            tabs.insert(tab, at: insertAt)
            selectedID = tab.id
        }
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
        if let snapshot = tabSnapshots[id] {
            tabSnapshots[copy.id] = snapshot
        }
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
        if animated {
            withAnimation(.snappy(duration: 0.22)) {
                tabs.insert(copy, at: insertAt)
                selectedID = copy.id
            }
        } else {
            tabs.insert(copy, at: insertAt)
            selectedID = copy.id
        }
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

    /// 抓取当前页面的纯内容截图（起始页、编辑器或预览 WKWebView，裁掉顶栏后面那一截）：缩略图存给标签页总览的卡片，
    /// 截到的原图返回给调用方。拍不到（视图不在屏幕上）时保留上一张缩略图，返回 nil。
    @discardableResult
    func captureCurrentTabSnapshot(_ quality: TabSnapshotQuality = .thumbnail) -> TabContentSnapshot? {
        guard !showsOverview else { return nil }
        let shot: TabContentSnapshot?
        switch currentPage {
        case .startPage:
            shot = startPageSnapshotProvider?(quality)
        case .document:
            guard let session = existingSession(for: currentTab), session.isLoaded else {
                tabSnapshots.removeValue(forKey: selectedID)
                return nil
            }
            shot = session.captureContentSnapshot(display: currentDisplay, windowID: windowID, quality: quality)
        }
        guard let shot else { return nil }
        tabSnapshots[selectedID] = quality == .full ? TabContentSnapshotter.thumbnail(from: shot) : shot.image
        lastContentFrameInWindow = shot.frameInWindow
        return shot
    }

    /// 打开标签页总览。先拍一张当前页的全分辨率截图，总览打开时由它从整页缩进自己的卡片（TabOverviewHost）。
    /// 总览是不带系统动画弹出的全屏层：开合动画全由 TabOverviewHost 自己做。
    /// 总览开着的时候来的弹窗，等它收掉再出。
    func openTabOverview() {
        // 菜单命令、快捷键什么时候都按得到：有弹窗先答弹窗；开着表单、共享表单时总览弹不出来，全屏层还会卡在屏幕上。
        // 弹窗正在收起时照开，它在自己的窗口里，碍不着总览
        guard !showsOverview, !isShareSheetOnScreen, activeSheet == nil, pendingActiveSheet == nil, dialogs.all.isEmpty else { return }
        pendingQuickLookTask?.cancel()
        pendingQuickLookTask = nil
        endAddressEditing()
        let shot = captureCurrentTabSnapshot(.full)
        overviewTransitionSnapshot = shot.map { OverviewTransitionSnapshot(tabID: selectedID, snapshot: $0) }
        dismissKeyboard()
        collapsePersistentFileSheet()
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            showsOverview = true
        }
    }

    /// 收起总览（由 TabOverviewHost 在开合动画做完后调用）：不带系统动画，下面已经是切好的页面。
    func finishClosingOverview() {
        overviewTransitionSnapshot = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            showsOverview = false
        }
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
