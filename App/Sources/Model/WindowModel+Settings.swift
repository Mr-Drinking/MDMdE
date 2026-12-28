// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 设置是一个标签页，里面分几级（`SettingsPlace`）：打开它，往里、往上走，各级叫什么、路径怎么写（`SettingsMap`）。
// 「<」「>」、侧滑和文稿走同一套，在 WindowModel+Navigation.swift；页面在 SettingsPage.swift。

import MarkdownCore
import SwiftUI

extension WindowModel {
    /// 打开设置。新开标签页还是替换当前的，和打开文稿照同一个选项（`opensInNewTab`，作者定）；能同时开几个，各停在各自那一级。
    /// `place`：点了里面的一行、在地址栏里写明了哪一级。正看着设置的，总在这个标签页里走。
    /// 有弹窗没答、共享表单开着时不开，同 `presentSheet`；开着的表单收起来，它盖着页面。
    func presentSettings(at place: SettingsPlace? = nil) {
        if !pinsPersistentSheetVisibility { openSettings(at: place) }
    }

    /// 不管有没有弹窗。文稿里的链接直接走这里，和打开文稿一样：在提示框里点「打开」时，那个框还没收完。
    /// `inNewTab`：菜单里指定了的，不给就照选项。
    func openSettings(at place: SettingsPlace?, inNewTab asksNewTab: Bool? = nil) {
        pendingQuickLookTask?.cancel()
        activeSheet = nil
        pendingActiveSheet = nil
        let page = TabPage.settings(place ?? .main), staysInside = place != nil && currentPage.isSettings
        if asksNewTab ?? opensInNewTab, !staysInside { return newTab(page: page, openerID: selectedID) }
        dismissKeyboard()
        leaveCurrentDocumentIfNeeded { tabIndex in
            self.turnPage(.forward) { self.tabs[tabIndex].navigate(to: page) }
            self.shared.pruneAllUnusedSessions()
        }
        endAddressEditing()
        collapsePersistentFileSheet()
        closeTabOverview()
    }

    /// 往上走到 `place`，「>」再回到刚退出来的那一级。
    func goUpInSettings(to place: SettingsPlace) {
        dismissKeyboard()
        turnPage(.back) { tabs[currentIndex].goUpInSettings(to: place) }
    }

    /// 这一级没有了（根文件夹移除了）：停在它上面的退回上一级，往前也不再走进去，几个设置标签页一起改。
    func dropSettings(_ place: SettingsPlace) {
        var updated = tabs
        for index in updated.indices { updated[index].removeSettings(place) }
        if updated != tabs { turnPage { tabs = updated } }
    }

    // MARK: 翻到了哪里

    /// 各个设置标签页里退得回去、还能往前走进去的各级，连「最近关闭」里的：重新打开还停在原处。
    private var openSettings: Set<SettingsPageID> {
        Set((tabs + recentlyClosed).flatMap { tab in tab.historyEntries.compactMap(\.page.settingsPlace).map { SettingsPageID(tab: tab.id, place: $0) } })
    }

    /// 页面收走时记下。再也回不去的不记。
    func keepSettingsPosition(_ position: ListPageController.Position?, at id: SettingsPageID) {
        if openSettings.contains(id) { screen.settingsPositions[id] = position }
    }

    /// 复制标签页、重新打开关掉的：各级翻到了哪里、筛着的字也一样。正看着的那一级还没记下，现问它。
    func copySettingsState(from old: BrowserTab, to new: UUID) {
        guard let place = old.currentPage.settingsPlace else { return }
        for (id, position) in screen.settingsPositions where id.tab == old.id { screen.settingsPositions[SettingsPageID(tab: new, place: id.place)] = position }
        if let page = screen.settingsPages[SettingsPageID(tab: old.id, place: place)]?() {
            screen.settingsPositions[SettingsPageID(tab: new, place: place)] = page.currentPosition
        }
        screen.componentQueries[new] = screen.componentQueries[old.id]
    }

    /// 标签页变了以后，回不去的各级都放掉。
    func forgetClosedSettings() {
        guard !screen.settingsPages.isEmpty else { return }
        let open = openSettings
        screen.settingsPages = screen.settingsPages.filter { open.contains($0.key) }
        screen.settingsPositions = screen.settingsPositions.filter { open.contains($0.key) }
        let queries = screen.componentQueries.filter { open.contains(SettingsPageID(tab: $0.key, place: .thirdParty)) }
        if queries.count != screen.componentQueries.count { screen.componentQueries = queries }
    }

    // MARK: 名字和路径

    /// 设置现在有哪些级，用的时候现拼。
    var settingsMap: SettingsMap { store.settingsMap }

    /// 这一级的名字，地址栏、标签条、菜单、路径里都用它；第一级也是页面顶上的大标题。文件夹已经不在了为空。
    func title(of place: SettingsPlace) -> String { place.fixedTitle ?? settingsMap.title(of: place) }

    /// 文件夹已经不在了的，轮到它显示时会退回上一级（`dropSettings`）。没轮到的列在标签条、「最近关闭」里，先照上一级写。
    func remaining(_ place: SettingsPlace) -> SettingsPlace { title(of: place).isEmpty ? place.parent ?? place : place }

    /// 地址栏平时的写法：「附件/斟酌笔记」，第一级写「设置」。点开、拷贝的是写全的（`SettingsMap.path(to:)`）。
    func settingsAddress(of place: SettingsPlace) -> String {
        place == .main ? title(of: place) : place.trail.dropFirst().map { title(of: $0) }.joined(separator: "/")
    }
}

extension WorkspaceStore {
    /// 「附件」里这一节列着的根文件夹，分节和文件面板一样（作者定）。根目录下散着文稿的先列根目录。
    func settingsFolders(in section: WorkspaceScope) -> [SettingsMap.Folder] {
        func folder(_ target: AssetFolderTarget, _ name: String) -> SettingsMap.Folder {
            SettingsMap.Folder(target: target, name: name, section: section.sectionTitle(localDeviceName: localDeviceName))
        }
        let root: AssetFolderTarget? = switch section {
        case .local: .localRoot
        case .iCloud: isICloudContainerAvailable ? .iCloudRoot : nil
        case .external: nil
        }
        let folders = workspaces(in: section).map { folder(.folder($0.id), $0.displayName) }
        guard let root, !rootLooseFiles(in: section).isEmpty else { return folders }
        return [folder(root, "根目录")] + folders
    }

    var settingsMap: SettingsMap {
        // 外部文件夹没扫到也列着，只有 iCloud 的要等。从没用过 iCloud 云盘的设备答 `unavailable`，不会再有
        let cloud = stage(of: .iCloud)
        return SettingsMap(
            folders: WorkspaceScope.allCases.flatMap(settingsFolders), areFoldersListed: cloud.isConclusive || cloud == .unavailable && !isICloudFrozen,
            components: LegalResources.thirdPartyNotices?.components.map { ($0.id, $0.name) } ?? []
        )
    }
}
