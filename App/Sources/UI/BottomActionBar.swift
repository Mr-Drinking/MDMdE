// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 底栏 5 键液态玻璃胶囊与宽屏顶栏工具胶囊（docs/safari-tabs.md）。

import MarkdownCore
import SwiftUI

struct BottomActionBar: View {
    let usesSidebar: Bool
    let isRegularWidth: Bool
    let overviewZoomNS: Namespace.ID
    let onPullUpFileTree: (_ preferLarge: Bool) -> Void

    @State private var pullOffset: CGFloat = 0
    @State private var didTriggerPull = false

    var body: some View {
        VStack(spacing: 0) {
            // 顶部细长拖动指示条（类系统「地图」「查找」底栏上拉呼出文件列表，轻点亦可直接打开）
            Button {
                onPullUpFileTree(false)
            } label: {
                Capsule()
                    .fill(Color.primary.opacity(0.28))
                    .frame(width: 34, height: 3.5)
                    .padding(.top, 5)
                    .padding(.bottom, 1)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("显示文件树")
            .accessibilityHint("向上拖动底栏或轻点打开文件列表")

            HStack(spacing: 0) {
                BackNavButton(usesSidebar: usesSidebar, iconSize: 19)
                    .frame(maxWidth: .infinity, minHeight: 44)
                ForwardNavButton(usesSidebar: usesSidebar, iconSize: 19)
                    .frame(maxWidth: .infinity, minHeight: 44)
                MoreMenuButton(iconSize: 19)
                    .frame(maxWidth: .infinity, minHeight: 44)
                PreviewToggleButton(isRegularWidth: isRegularWidth, iconSize: 19)
                    .frame(maxWidth: .infinity, minHeight: 44)
                TabsOverviewButton(iconSize: 19, overviewZoomNS: overviewZoomNS)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .padding(.horizontal, 6)
        }
        .frame(height: 54)
        .glassEffect(.regular.interactive(), in: Capsule())
        .offset(y: pullOffset)
        .simultaneousGesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged { value in
                    let dy = value.translation.height
                    let dx = value.translation.width
                    guard dy < 0, abs(dy) > abs(dx) * 1.1 else {
                        if pullOffset != 0 {
                            withAnimation(.snappy(duration: 0.18)) { pullOffset = 0 }
                        }
                        return
                    }
                    pullOffset = -min(26, (-dy) * 0.45)
                    if -dy >= 22 && !didTriggerPull {
                        didTriggerPull = true
                        let preferLarge = value.predictedEndTranslation.height < -150
                        withAnimation(.snappy(duration: 0.2)) { pullOffset = 0 }
                        onPullUpFileTree(preferLarge)
                    }
                }
                .onEnded { value in
                    if !didTriggerPull,
                       value.translation.height < -14,
                       abs(value.translation.height) > abs(value.translation.width) * 1.1,
                       value.predictedEndTranslation.height < -80
                    {
                        let preferLarge = value.predictedEndTranslation.height < -160
                        onPullUpFileTree(preferLarge)
                    }
                    didTriggerPull = false
                    withAnimation(.snappy(duration: 0.22)) { pullOffset = 0 }
                }
        )
    }
}

struct NavHistoryCapsule: View {
    let usesSidebar: Bool
    var compactHeight: CGFloat = 44

    var body: some View {
        let iconSize: CGFloat = compactHeight < 42 ? 18 : 20
        let buttonWidth: CGFloat = compactHeight < 42 ? 38 : 44

        HStack(spacing: 2) {
            BackNavButton(usesSidebar: usesSidebar, iconSize: iconSize)
                .frame(width: buttonWidth, height: compactHeight)
            ForwardNavButton(usesSidebar: usesSidebar, iconSize: iconSize)
                .frame(width: buttonWidth, height: compactHeight)
        }
        .padding(.horizontal, 4)
        .frame(height: compactHeight)
        .glassEffect(.regular.interactive(), in: Capsule())
    }
}

struct WideTrailingToolsCapsule: View {
    let isRegularWidth: Bool
    let overviewZoomNS: Namespace.ID
    var compactHeight: CGFloat = 44

    var body: some View {
        let iconSize: CGFloat = compactHeight < 42 ? 18 : 20
        let buttonWidth: CGFloat = compactHeight < 42 ? 38 : 44

        HStack(spacing: 2) {
            MoreMenuButton(iconSize: iconSize)
                .frame(width: buttonWidth, height: compactHeight)
            PreviewToggleButton(isRegularWidth: isRegularWidth, iconSize: iconSize)
                .frame(width: buttonWidth, height: compactHeight)
            TabsOverviewButton(iconSize: iconSize, overviewZoomNS: overviewZoomNS)
                .frame(width: buttonWidth, height: compactHeight)
        }
        .padding(.horizontal, 4)
        .frame(height: compactHeight)
        .glassEffect(.regular.interactive(), in: Capsule())
    }
}

struct BackNavButton: View {
    let usesSidebar: Bool
    var iconSize: CGFloat = 20
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            switch model.navBehavior {
            case .parentPath:
                let levels = model.upLevelsForCurrentDocument()
                Section("当前文稿的各级目录") {
                    ForEach(levels) { level in
                        Button(level.title, systemImage: "folder") {
                            model.revealInFileTree(level.folder, usesSidebar: usesSidebar)
                        }
                    }
                }
            case .previousFile:
                let entries = model.backHistoryEntries()
                Section("返回历史") {
                    ForEach(entries, id: \.index) { entry in
                        Button(model.title(of: entry.page), systemImage: model.kind(of: entry.page).symbol) {
                            model.jumpToHistory(index: entry.index)
                        }
                    }
                }
            case .switchTab:
                let leftTabs = Array(model.tabs.prefix(model.currentIndex).reversed())
                Section("左侧标签页") {
                    ForEach(leftTabs) { tab in
                        Button(model.title(of: tab), systemImage: model.kind(of: tab).symbol) {
                            model.selectTab(tab.id)
                        }
                    }
                }
            }
            Menu("按钮行为（当前：\(model.navBehavior.rawValue)）", systemImage: "slider.horizontal.3") {
                ForEach(NavButtonBehavior.allCases) { behavior in
                    Button { model.navBehavior = behavior } label: {
                        if model.navBehavior == behavior {
                            Label(behavior.rawValue, systemImage: "checkmark")
                        } else {
                            Text(behavior.rawValue)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "chevron.backward")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(model.canTapBack ? .primary : .tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        } primaryAction: {
            model.tapBack(usesSidebar: usesSidebar)
        }
        .disabled(!model.canTapBack)
        .tint(.primary)
        .accessibilityLabel(model.navBehavior.rawValue)
    }
}

struct ForwardNavButton: View {
    let usesSidebar: Bool
    var iconSize: CGFloat = 20
    @Environment(AppModel.self) private var model

    var body: some View {
        let actsAsPlus = model.forwardActsAsNewTab
        let enabled = model.canTapForward

        Menu {
            if actsAsPlus {
                if !model.recentlyClosed.isEmpty {
                    Section("最近关闭的标签页") {
                        ForEach(model.recentlyClosed.prefix(6)) { closed in
                            Button(model.title(of: closed), systemImage: model.kind(of: closed).symbol) {
                                withAnimation(.snappy(duration: 0.22)) { model.reopenClosedTab(closed.id) }
                            }
                        }
                    }
                }
                Button("新建标签页", systemImage: "plus") {
                    withAnimation(.snappy(duration: 0.22)) { model.newTab() }
                }
            } else {
                switch model.navBehavior {
                case .parentPath:
                    let stack = Array(model.currentTab.pathForwardStack.reversed())
                    Section("返回之前的路径") {
                        ForEach(stack, id: \.self) { path in
                            Button(WorkspacePath.name(of: path), systemImage: model.store.isFolder(path) ? "folder" : "doc.text") {
                                if model.store.isFolder(path) {
                                    model.revealInFileTree(path, usesSidebar: usesSidebar)
                                } else {
                                    model.openFile(path)
                                }
                            }
                        }
                    }
                case .previousFile:
                    let entries = model.forwardHistoryEntries()
                    Section("前进历史") {
                        ForEach(entries, id: \.index) { entry in
                            Button(model.title(of: entry.page), systemImage: model.kind(of: entry.page).symbol) {
                                model.jumpToHistory(index: entry.index)
                            }
                        }
                    }
                case .switchTab:
                    let start = min(model.currentIndex + 1, model.tabs.count)
                    let rightTabs = Array(model.tabs[start...])
                    Section("右侧标签页") {
                        ForEach(rightTabs) { tab in
                            Button(model.title(of: tab), systemImage: model.kind(of: tab).symbol) {
                                model.selectTab(tab.id)
                            }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: actsAsPlus ? "plus" : "chevron.forward")
                .font(.system(size: iconSize, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(enabled ? .primary : .tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        } primaryAction: {
            model.tapForward(usesSidebar: usesSidebar)
        }
        .disabled(!enabled)
        .tint(.primary)
        .accessibilityLabel(actsAsPlus ? "新建标签页" : "前进")
    }
}

struct MoreMenuButton: View {
    var iconSize: CGFloat = 20
    @Environment(AppModel.self) private var model

    var body: some View {
        let doc = model.currentDocument

        Menu {
            Section {
                Button("在文稿中查找与替换", systemImage: "magnifyingglass") {
                    model.triggerFindInCurrentDocument()
                }
                .disabled(doc == nil || model.currentDisplay == .preview)

                Button("文稿大纲", systemImage: "list.bullet.indent") {
                    if let doc { model.activeSheet = .outline(doc) }
                }
                .disabled(doc == nil)

                Button("文稿统计", systemImage: "chart.bar.doc.horizontal") {
                    if let doc { model.activeSheet = .stats(doc) }
                }
                .disabled(doc == nil)

                Button(
                    model.editorPreferences.showsLineNumbers ? "隐藏行号" : "显示行号",
                    systemImage: "list.number"
                ) {
                    model.editorPreferences.showsLineNumbers.toggle()
                }
                .disabled(doc == nil || model.currentDisplay == .preview)
            }

            Section {
                Button(
                    doc.map(model.isFavorite) == true ? "取消收藏" : "收藏当前文稿",
                    systemImage: doc.map(model.isFavorite) == true ? "star.slash" : "star"
                ) {
                    if let doc { model.toggleFavorite(doc) }
                }
                .disabled(doc == nil)

                Button("共享/导出", systemImage: "square.and.arrow.up") {
                    if let doc { model.activeSheet = .exportDoc(doc) }
                }
                .disabled(doc == nil)
            }

            Section {
                Button("新建标签页", systemImage: "plus") {
                    model.newTab()
                }
                Button("打开文件夹…", systemImage: "folder.badge.plus") {
                    model.requestOpenExternalFolder()
                }
                Button("设置", systemImage: "gearshape") {
                    model.activeSheet = .settings
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .tint(.primary)
        .accessibilityLabel("更多菜单")
    }
}

struct PreviewToggleButton: View {
    let isRegularWidth: Bool
    var iconSize: CGFloat = 20
    @Environment(AppModel.self) private var model

    var body: some View {
        let isDoc = model.currentDocument != nil
        let isPreviewing = isDoc && model.currentDisplay != .edit
        let options = PreviewMode.allCases.filter { mode in
            mode != .auto && (isRegularWidth || mode != .split)
        }

        Menu {
            Section("临时切换预览方式") {
                ForEach(options) { mode in
                    Button(mode.rawValue, systemImage: mode.symbol) {
                        model.showPreview(mode, regularWidth: isRegularWidth)
                    }
                }
            }
            if isPreviewing {
                Divider()
                Button("返回编辑源码", systemImage: "pencil") {
                    model.tapPreview(regularWidth: isRegularWidth)
                }
            }
        } label: {
            Image(systemName: isPreviewing ? "eye.fill" : "eye")
                .font(.system(size: iconSize, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isDoc ? (isPreviewing ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary)) : AnyShapeStyle(.tertiary))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        } primaryAction: {
            model.tapPreview(regularWidth: isRegularWidth)
        }
        .disabled(!isDoc)
        .tint(isPreviewing ? .accentColor : .primary)
        .accessibilityLabel(isPreviewing ? "退出预览" : "预览")
    }
}

struct TabsOverviewButton: View {
    var iconSize: CGFloat = 20
    let overviewZoomNS: Namespace.ID
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Button("新建标签页", systemImage: "plus") {
                withAnimation(.snappy(duration: 0.22)) { model.newTab() }
            }
            if !model.recentlyClosed.isEmpty {
                Menu("最近关闭的标签页", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                    ForEach(model.recentlyClosed.prefix(6)) { closed in
                        Button(model.title(of: closed), systemImage: model.kind(of: closed).symbol) {
                            withAnimation(.snappy(duration: 0.22)) { model.reopenClosedTab(closed.id) }
                        }
                    }
                }
            }
            Divider()
            Button("关闭标签页", systemImage: "xmark", role: .destructive) {
                withAnimation(.snappy(duration: 0.22)) { model.closeCurrentTab() }
            }
            Button("关闭所有标签页", systemImage: "trash", role: .destructive) {
                withAnimation(.snappy(duration: 0.22)) { model.closeAllTabs() }
            }
        } label: {
            Image(systemName: "square.on.square")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        } primaryAction: {
            model.openTabOverview()
        }
        .tint(.primary)
        .matchedTransitionSource(id: "tabsOverviewSource", in: overviewZoomNS)
        .accessibilityLabel("切换标签页（当前\(model.tabs.count)个）")
    }
}
