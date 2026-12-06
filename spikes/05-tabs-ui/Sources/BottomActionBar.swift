// 底栏与顶栏共用的原子导航控件：
//   · NavHistoryControls（< / >）：支持设置里的三种行为（返回路径上一级 / 返回上一个文件 / 切换标签页），
//     轻点零延迟生效，长按列出各级父目录 / 浏览历史 / 相邻标签页；在「切换标签页」模式处于最右标签时，> 平滑变形为 + 新建标签页。
//   · MoreMenuButton（≡）：文稿查找、大纲、时间线、引用、收藏、共享/导出（起始页变灰）、新建标签页、Git、设置。
//   · PreviewToggleButton（👁）：轻点按设置预览，长按显示未选择的预览方式；非文稿页变灰。
//   · TabsOverviewButton（⧉）：轻点打开 Safari 式标签页总览，长按弹出新建/最近关闭/关闭/关闭全部（无标签页分组）。
//   · BottomActionBar（iPhone 竖屏）：5 键放进一整条连续 Liquid Glass 胶囊。

import SwiftUI

// MARK: - iPhone 竖屏底部 5 键玻璃胶囊

struct BottomActionBar: View {
    let isRegularWidth: Bool

    var body: some View {
        HStack(spacing: 0) {
            BackNavButton(isRegularWidth: isRegularWidth, iconSize: 21)
                .frame(maxWidth: .infinity, minHeight: 52)
            ForwardNavButton(isRegularWidth: isRegularWidth, iconSize: 21)
                .frame(maxWidth: .infinity, minHeight: 52)
            MoreMenuButton(iconSize: 21)
                .frame(maxWidth: .infinity, minHeight: 52)
            PreviewToggleButton(isRegularWidth: isRegularWidth, iconSize: 21)
                .frame(maxWidth: .infinity, minHeight: 52)
            TabsOverviewButton(iconSize: 21)
                .frame(maxWidth: .infinity, minHeight: 52)
        }
        .padding(.horizontal, 8)
        .frame(height: 52)
        .glassEffect(.regular.interactive(), in: Capsule())
    }
}

// MARK: - 宽屏顶栏左侧 < > 胶囊 & 右侧 [≡ 👁 ⧉] 胶囊

struct NavHistoryCapsule: View {
    let isRegularWidth: Bool
    var compactHeight: CGFloat = 44

    var body: some View {
        HStack(spacing: 2) {
            BackNavButton(isRegularWidth: isRegularWidth, iconSize: 20)
                .frame(width: 44, height: compactHeight)
            ForwardNavButton(isRegularWidth: isRegularWidth, iconSize: 20)
                .frame(width: 44, height: compactHeight)
        }
        .padding(.horizontal, 4)
        .frame(height: compactHeight)
        .glassEffect(.regular.interactive(), in: Capsule())
    }
}

struct WideTrailingToolsCapsule: View {
    let isRegularWidth: Bool

    var body: some View {
        HStack(spacing: 2) {
            MoreMenuButton(iconSize: 20)
                .frame(width: 44, height: 44)
            PreviewToggleButton(isRegularWidth: isRegularWidth, iconSize: 20)
                .frame(width: 44, height: 44)
            TabsOverviewButton(iconSize: 20)
                .frame(width: 44, height: 44)
        }
        .padding(.horizontal, 4)
        .frame(height: 44)
        .glassEffect(.regular.interactive(), in: Capsule())
    }
}

// MARK: - `<` 后退 / 上一级 / 左侧标签页

struct BackNavButton: View {
    let isRegularWidth: Bool
    var iconSize: CGFloat = 20
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            backLongPressMenu
        } label: {
            Image(systemName: "chevron.backward")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(model.canTapBack ? .primary : .tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        } primaryAction: {
            model.tapBack(isRegularWidth: isRegularWidth)
        }
        .disabled(!model.canTapBack)
        .tint(.primary)
        .accessibilityLabel(backAccessibilityLabel)
    }

    private var backAccessibilityLabel: String {
        switch model.navBehavior {
        case .parentPath: return "返回路径上一级"
        case .previousFile: return "返回上一个文件"
        case .switchTab: return "切换到左侧标签页"
        }
    }

    @ViewBuilder
    private var backLongPressMenu: some View {
        switch model.navBehavior {
        case .parentPath:
            let levels = model.upLevelsForCurrentDocument()
            Section("当前文稿的各级目录") {
                ForEach(levels) { level in
                    Button(level.title, systemImage: "folder") {
                        model.revealInFileTree(level.folder, isRegularWidth: isRegularWidth)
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
        behaviorQuickSwitchSection
    }

    private var behaviorQuickSwitchSection: some View {
        Menu("按钮行为（当前：\(model.navBehavior.rawValue)）", systemImage: "slider.horizontal.3") {
            ForEach(NavButtonBehavior.allCases) { behavior in
                Button {
                    model.navBehavior = behavior
                } label: {
                    if model.navBehavior == behavior {
                        Label(behavior.rawValue, systemImage: "checkmark")
                    } else {
                        Text(behavior.rawValue)
                    }
                }
            }
        }
    }
}

// MARK: - `>` 前进 / 下一级 / 右侧标签页（最右侧自动变形为 `+` 新建标签页）

struct ForwardNavButton: View {
    let isRegularWidth: Bool
    var iconSize: CGFloat = 20
    @Environment(AppModel.self) private var model

    var body: some View {
        let actsAsPlus = model.forwardActsAsNewTab
        let enabled = model.canTapForward

        Menu {
            forwardLongPressMenu(actsAsPlus: actsAsPlus)
        } label: {
            Image(systemName: actsAsPlus ? "plus" : "chevron.forward")
                .font(.system(size: iconSize, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(enabled ? .primary : .tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        } primaryAction: {
            model.tapForward(isRegularWidth: isRegularWidth)
        }
        .disabled(!enabled)
        .tint(.primary)
        .accessibilityLabel(forwardAccessibilityLabel(actsAsPlus: actsAsPlus))
    }

    private func forwardAccessibilityLabel(actsAsPlus: Bool) -> String {
        if actsAsPlus { return "新建标签页" }
        switch model.navBehavior {
        case .parentPath: return "前进到下一级"
        case .previousFile: return "前进到下一个文件"
        case .switchTab: return "切换到右侧标签页"
        }
    }

    @ViewBuilder
    private func forwardLongPressMenu(actsAsPlus: Bool) -> some View {
        if actsAsPlus {
            if !model.recentlyClosed.isEmpty {
                Section("最近关闭的标签页") {
                    ForEach(model.recentlyClosed.prefix(6)) { closed in
                        Button(model.title(of: closed), systemImage: model.kind(of: closed).symbol) {
                            withAnimation(.snappy(duration: 0.22)) {
                                model.reopenClosedTab(closed.id)
                            }
                        }
                    }
                }
            }
            Button("新建标签页", systemImage: "plus") {
                withAnimation(.snappy(duration: 0.22)) {
                    model.newTab()
                }
            }
        } else {
            switch model.navBehavior {
            case .parentPath:
                let stack = Array(model.currentTab.pathForwardStack.reversed())
                Section("返回之前的路径") {
                    ForEach(stack, id: \.self) { path in
                        Button(Paths.name(of: path), systemImage: model.isFolder(path) ? "folder" : "doc.text") {
                            if model.isFolder(path) {
                                model.revealInFileTree(path, isRegularWidth: isRegularWidth)
                            } else {
                                model.openDocument(path)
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
    }
}

// MARK: - `≡` 菜单（搜索/查找替换、大纲、历史版本、收藏、共享/导出、设置）

struct MoreMenuButton: View {
    var iconSize: CGFloat = 20
    @Environment(AppModel.self) private var model

    var body: some View {
        let doc = model.currentDocument

        Menu {
            Section {
                Button("在文稿中查找与替换", systemImage: "magnifyingglass") {
                    model.triggerFindInDocument()
                }
                .disabled(doc == nil || model.currentDisplay == .preview)

                Button("文稿大纲", systemImage: "list.bullet.indent") {
                    model.activeSheet = .outline
                }
                .disabled(doc == nil)

                Button("历史版本 / 时间线", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                    if let doc { model.openTimeline(for: doc) }
                }
                .disabled(doc == nil)

                Button("查找文件引用", systemImage: "link") {
                    if let doc { model.activeSheet = .references(doc) }
                }
                .disabled(doc == nil)
            }

            Section {
                Button(
                    doc.map(model.isFavorite) == true ? "取消收藏" : "收藏当前文稿",
                    systemImage: doc.map(model.isFavorite) == true ? "star.slash" : "star"
                ) {
                    if let doc { model.toggleFavorite(doc) }
                }
                .disabled(doc == nil)

                Button("共享 / 导出", systemImage: "square.and.arrow.up") {
                    if let doc { model.activeSheet = .exportDoc(doc) }
                }
                .disabled(doc == nil)
            }

            Section {
                Button("新建标签页", systemImage: "plus") {
                    withAnimation(.snappy(duration: 0.22)) {
                        model.newTab()
                    }
                }

                if !model.gitWorkspaces.isEmpty {
                    Menu("打开 Git 工作台", systemImage: "arrow.triangle.branch") {
                        ForEach(model.gitWorkspaces) { ws in
                            Button(ws.name, systemImage: "folder") {
                                model.openGitTab(repo: ws.name)
                            }
                        }
                    }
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

// MARK: - `👁` 预览按钮（轻点按设置预览，长按显示未选择的预览方式，非文稿页变灰）

struct PreviewToggleButton: View {
    let isRegularWidth: Bool
    var iconSize: CGFloat = 20
    @Environment(AppModel.self) private var model

    var body: some View {
        let isDoc = model.currentDocument != nil
        let isPreviewing = isDoc && model.currentDisplay != .edit
        let otherModes = PreviewMode.allCases.filter {
            $0 != model.previewMode && (isRegularWidth || $0 != .split)
        }

        Menu {
            Section("临时使用其他预览方式") {
                ForEach(otherModes) { mode in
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

// MARK: - `⧉` 标签页总览按钮（长按新建/最近关闭/关闭/关闭全部，不含标签页分组）

struct TabsOverviewButton: View {
    var iconSize: CGFloat = 20
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Button("新建标签页", systemImage: "plus") {
                withAnimation(.snappy(duration: 0.22)) {
                    model.newTab()
                }
            }

            if !model.recentlyClosed.isEmpty {
                Menu("最近关闭的标签页", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                    ForEach(model.recentlyClosed.prefix(6)) { closed in
                        Button(model.title(of: closed), systemImage: model.kind(of: closed).symbol) {
                            withAnimation(.snappy(duration: 0.22)) {
                                model.reopenClosedTab(closed.id)
                            }
                        }
                    }
                }
            }

            Divider()

            Button("关闭标签页", systemImage: "xmark", role: .destructive) {
                withAnimation(.snappy(duration: 0.22)) {
                    model.closeCurrentTab()
                }
            }
            Button("关闭所有标签页", systemImage: "trash", role: .destructive) {
                withAnimation(.snappy(duration: 0.22)) {
                    model.closeAllTabs()
                }
            }
        } label: {
            ZStack {
                Image(systemName: "square.on.square")
                    .font(.system(size: iconSize, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        } primaryAction: {
            withAnimation(.snappy(duration: 0.28)) {
                model.showsOverview = true
            }
        }
        .tint(.primary)
        .accessibilityLabel("切换标签页（当前 \(model.tabs.count) 个）")
    }
}
