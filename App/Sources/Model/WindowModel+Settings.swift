// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 设置是一个标签页，里面分几级（`SettingsPlace`）：打开它，往里、往上走，各级叫什么、路径怎么写（`SettingsMap`）。
// 「<」「>」、侧滑和文稿走同一套，在 WindowModel+Navigation.swift；页面在 SettingsPage.swift。

import MarkdownCore
import SwiftUI

extension WindowModel {
    /// 打开设置。一个窗口只开一个：已经开着就切过去，停在上次那一级，这次从哪一页来的，关掉就回哪一页；正看着它里面的哪一级，就回第一级。
    /// `place`：点了里面的一行、在地址栏里写明了哪一级，到那一级去，前进后退记录里多一条。
    /// 有弹窗没答、共享表单开着时不开，同 `presentSheet`；开着的表单收起来，它盖着页面。
    func presentSettings(at place: SettingsPlace? = nil) {
        guard !pinsPersistentSheetVisibility else { return }
        pendingQuickLookTask?.cancel()
        activeSheet = nil
        pendingActiveSheet = nil
        guard let index = tabs.firstIndex(where: \.currentPage.isSettings) else {
            newTab(page: .settings(place ?? .main), openerID: selectedID)
            return
        }
        dismissKeyboard()
        let id = tabs[index].id, isShown = id == selectedID
        withPageAnimation(isShown) {
            if !isShown { tabs[index].openerID = selectedID }
            if let place { tabs[index].navigate(to: .settings(place)) } else if isShown { tabs[index].goUpInSettings(to: .main) }
        }
        endAddressEditing()
        collapsePersistentFileSheet()
        if showsOverview { closeTabOverview(selecting: id) } else { selectTab(id) }
    }

    /// 往上走到 `place`，「>」再回到刚退出来的那一级。
    func goUpInSettings(to place: SettingsPlace) {
        dismissKeyboard()
        withPageAnimation { tabs[currentIndex].goUpInSettings(to: place) }
    }

    /// 这一级没有了（根文件夹移除了）：退回上一级，往前也不再走进去。
    func leaveSettings(_ place: SettingsPlace) {
        guard let index = tabs.firstIndex(where: \.currentPage.isSettings) else { return }
        withPageAnimation { tabs[index].removeSettings(place) }
    }

    // MARK: 翻到了哪里

    /// 设置里退得回去、还能往前走进去的各级。
    private var openSettings: Set<SettingsPlace> { Set(tabs.flatMap(\.historyEntries).compactMap(\.page.settingsPlace)) }

    /// 页面收走时记下。设置已经关掉了的不记，下次打开从头开始。
    func keepSettingsPosition(_ position: ListPageController.Position?, at place: SettingsPlace) {
        if openSettings.contains(place) { screen.settingsPositions[place] = position }
    }

    /// 标签页变了以后，回不去的各级都放掉。
    func forgetClosedSettings() {
        guard !screen.settingsPageViews.isEmpty else { return }
        let places = openSettings
        screen.settingsPageViews = screen.settingsPageViews.filter { places.contains($0.key) }
        screen.settingsPositions = screen.settingsPositions.filter { places.contains($0.key) }
        if !places.contains(.thirdParty), !screen.componentQuery.isEmpty { screen.componentQuery = "" }
    }

    // MARK: 名字和路径

    /// 「附件」里列着的根文件夹，根目录下散着文稿的先列根目录。
    var settingsFolders: [SettingsMap.Folder] {
        func folder(_ target: AssetFolderTarget, _ name: String, in section: WorkspaceSection) -> SettingsMap.Folder {
            SettingsMap.Folder(target: target, name: name, section: section.sectionTitle(localDeviceName: store.localDevicePrefix))
        }
        var folders: [SettingsMap.Folder] = []
        if !store.rootLooseFiles(in: .workspace).isEmpty { folders.append(folder(.localRoot, "本地工作区根目录", in: .workspace)) }
        if store.isICloudContainerAvailable, !store.rootLooseFiles(in: .iCloud).isEmpty {
            folders.append(folder(.iCloudRoot, "iCloud工作区根目录", in: .iCloud))
        }
        return folders + store.workspaces.map { folder(.folder($0.id), $0.displayName, in: $0.section) }
    }

    /// 设置现在有哪些级，用的时候现拼。
    var settingsMap: SettingsMap {
        SettingsMap(folders: settingsFolders, components: LegalResources.thirdPartyNotices?.components.map { ($0.id, $0.name) } ?? [])
    }

    /// 页面上的大标题，标签条、菜单、路径里也是它。文件夹已经不在了为空。
    func title(of place: SettingsPlace) -> String { place.fixedTitle ?? settingsMap.title(of: place) }

    /// 地址栏平时的写法：「设置/附件/斟酌笔记」。点开、拷贝的是写全的（`SettingsMap.path(to:)`）。
    func settingsAddress(of place: SettingsPlace) -> String { place.trail.map { title(of: $0) }.joined(separator: "/") }
}
