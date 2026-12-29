// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 返回、前进、更多、预览、标签页 5 个按钮（docs/safari-tabs.md）：
// 窄屏是常驻文件面板底部的 Safari 式控制栏（SheetControlBar，叠在 WorkspaceShell.PersistentFileSheet 的底部），
// 宽屏放在顶栏的两个玻璃胶囊里。

import MarkdownCore
import SwiftUI

/// 窄屏的 Safari 式控制栏：5 个按钮等分一整条玻璃胶囊，撑满整行、间距相等（实验 08 的方案 B，作者定）。
/// 不用系统底部工具栏：那样胶囊多宽、按钮怎么分布由系统决定，放进 sheet 里还会被拖动条压住（实验 08）。
/// 玻璃是系统材质，interactive 让整条胶囊按下时有形变反馈。
struct SheetControlBar: View {
    /// 控制栏自己的玻璃胶囊显出多少：0 = 不画，1 = 完整。收在最低一档时面板本身就是那块胶囊，拖动条和按钮都在它里面，
    /// 不再套一层：套一层时两层圆角对不齐（作者定，同「查找」收起时的样子）。
    /// 面板上拉的过程中跟着高度一点点显出来，不在某个高度一下子冒出来（同「查找」，作者对照录屏指出，2026-12-10）。
    let ownGlassAmount: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            // 每个按钮平分一格，整格都能点
            BackNavButton(usesSidebar: false, iconSize: Self.iconSize)
                .frame(maxWidth: .infinity, minHeight: 44)
            ForwardNavButton(usesSidebar: false, iconSize: Self.iconSize)
                .frame(maxWidth: .infinity, minHeight: 44)
            MoreMenuButton(iconSize: Self.iconSize)
                .frame(maxWidth: .infinity, minHeight: 44)
            PreviewToggleButton(allowsSplit: false, iconSize: Self.iconSize)
                .frame(maxWidth: .infinity, minHeight: 44)
            TabsOverviewButton(iconSize: Self.iconSize)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .padding(.horizontal, 6)
        .frame(height: Self.height)
        // 系统的玻璃没有「显出一半」的接口：玻璃单独画在按钮后面一层，调这一层的透明度。
        // 收起时也留一点，看不出来：全透明的系统不画，拉开的途中才新建，会从面板底下滑上来，那几帧按钮和文件名叠在一起（iOS 27.3 模拟器）
        .background {
            Color.clear
                .glassEffect(.regular.interactive(), in: .capsule)
                .opacity(max(ownGlassAmount, 0.01))
        }
        // UI 测试按这个标识找胶囊，量按钮是否居中、拖动条是否压住
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheetControlBar")
    }

    /// 胶囊高度。面板收起时整体缩小约 0.85，显示出来约 44pt
    static let height: CGFloat = 52
    /// 收起时显示出来约 20pt，接近系统工具栏的图标（0.1.4 作者要求加大）
    static let iconSize: CGFloat = 24
}

/// 竖屏手机开着总览时，常驻面板的胶囊里换成这三样：新建、标签页数、完成。胶囊自己留在原地（照 Safari，底栏不跟着页面走）。
struct OverviewControlBar: View {
    var body: some View {
        // 两边的按钮一样宽，标题就在正中；字大了先缩小，不压到按钮上。
        // 面板收起时整体缩小约 0.85，字用大一档的，显示出来和横屏顶栏的 .headline 一样大
        HStack(spacing: 8) {
            OverviewNewTabButton(size: .bottomBar)
            OverviewCountTitle(font: .title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity)
            OverviewDoneButton(size: .bottomBar)
        }
        .padding([.horizontal, .bottom], OverviewButtonSize.bottomBarInset)
        // 高度是定死的，和地址栏封在同一档
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

struct NavHistoryCapsule: View {
    let usesSidebar: Bool
    var compactHeight: CGFloat = 44

    var body: some View {
        let iconSize: CGFloat = compactHeight < 42 ? 18 : 20
        let buttonWidth: CGFloat = 44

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
    let allowsSplit: Bool
    var compactHeight: CGFloat = 44

    var body: some View {
        let iconSize: CGFloat = compactHeight < 42 ? 18 : 20
        let buttonWidth: CGFloat = 44

        HStack(spacing: 2) {
            MoreMenuButton(iconSize: iconSize)
                .frame(width: buttonWidth, height: compactHeight)
            PreviewToggleButton(allowsSplit: allowsSplit, iconSize: iconSize)
                .frame(width: buttonWidth, height: compactHeight)
            TabsOverviewButton(iconSize: iconSize)
                .frame(width: buttonWidth, height: compactHeight)
        }
        .padding(.horizontal, 4)
        .frame(height: compactHeight)
        .glassEffect(.regular.interactive(), in: Capsule())
    }
}

/// 菜单里点名一页的按钮：标签页，或者前进后退记录里的一条。预览标签页和它的文稿页同名，第二行写明是哪一种，旁白也念得出来。
struct PageMenuButton: View {
    let page: TabPage
    let symbol: String
    let action: () -> Void
    @Environment(WindowModel.self) private var model

    var body: some View {
        Button(action: action) {
            Text(model.title(of: page))
            if page.isPreviewTab { Text(model.kind(of: page).label) }
            Image(systemName: symbol)
        }
    }
}

/// 最近关闭的几个标签页，点一个就重新打开。几处长按菜单共用。
struct RecentlyClosedTabButtons: View {
    var onPick: () -> Void = {}
    @Environment(WindowModel.self) private var model

    var body: some View {
        ForEach(model.recentlyClosed.prefix(6)) { closed in
            PageMenuButton(page: closed.currentPage, symbol: model.kind(of: closed).symbol) {
                onPick()
                withAnimation(.snappy(duration: 0.22)) { model.reopenClosedTab(closed.id) }
            }
        }
    }
}

/// 返回按钮。轻点不可用时只把图标变灰，按住仍能打开菜单切换「返回和前进按钮」的行为（审计第十节第 3 部分）。
struct BackNavButton: View {
    let usesSidebar: Bool
    var iconSize: CGFloat = 20
    @Environment(WindowModel.self) private var model

    var body: some View {
        Menu {
            switch model.navBehavior {
            case .parentPath where model.currentPage.isSettings:
                let levels = Array(model.currentPage.settingsPlace?.trail.dropLast().reversed() ?? [])
                if !levels.isEmpty {
                    Section("上级页面") {
                        ForEach(levels, id: \.self) { level in
                            Button(model.title(of: level), systemImage: "gearshape") { model.goUpInSettings(to: level) }
                        }
                    }
                }
            case .parentPath:
                let levels = model.upLevelsForCurrentDocument()
                if !levels.isEmpty {
                    Section("上级文件夹") {
                        ForEach(levels) { level in
                            Button(level.title, systemImage: "folder") {
                                model.revealInFileTree(level.folder, usesSidebar: usesSidebar)
                            }
                        }
                    }
                }
            case .previousFile:
                let entries = model.backHistoryEntries(), opener = model.openerTab
                if !entries.isEmpty || opener != nil {
                    Section("返回记录") {
                        ForEach(entries, id: \.index) { entry in
                            PageMenuButton(page: entry.page, symbol: model.kind(of: entry.page).symbol) {
                                model.jumpToHistory(index: entry.index)
                            }
                        }
                        if let opener {
                            PageMenuButton(page: opener.currentPage, symbol: model.kind(of: opener).symbol) { model.returnToOpener() }
                        }
                    }
                }
            case .switchTab:
                let leftTabs = Array(model.tabs.prefix(model.currentIndex).reversed())
                if !leftTabs.isEmpty {
                    Section("左侧的标签页") {
                        ForEach(leftTabs) { tab in
                            PageMenuButton(page: tab.currentPage, symbol: model.kind(of: tab).symbol) {
                                model.selectTab(tab.id)
                            }
                        }
                    }
                }
            }
            NavBehaviorPicker()
        } label: {
            Image(systemName: "chevron.backward")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(model.canTapBack ? .primary : .tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        } primaryAction: {
            guard model.canTapBack else { return }
            model.tapBack(usesSidebar: usesSidebar)
        }
        .tint(.primary)
        .accessibilityLabel(model.navBehavior == .switchTab ? "上一个标签页" : "返回")
        .accessibilityValue(model.canTapBack ? "" : "不可用")
        .accessibilityHint("按住可查看记录或更改按钮行为")
    }
}

/// 「返回和前进按钮」行为选择，放在两个按钮的长按菜单底部。
private struct NavBehaviorPicker: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Menu("返回和前进按钮", systemImage: "slider.horizontal.3") {
            Picker("返回和前进按钮", selection: $model.navBehavior) {
                ForEach(NavButtonBehavior.allCases) { behavior in
                    Text(behavior.displayTitle).tag(behavior)
                }
            }
        }
    }
}

struct ForwardNavButton: View {
    let usesSidebar: Bool
    var iconSize: CGFloat = 20
    @Environment(WindowModel.self) private var model

    var body: some View {
        let actsAsPlus = model.forwardActsAsNewTab
        let enabled = model.canTapForward

        Menu {
            if actsAsPlus {
                if !model.recentlyClosed.isEmpty {
                    Section("最近关闭的标签页") { RecentlyClosedTabButtons() }
                }
                Button("新建标签页", systemImage: "plus") {
                    withAnimation(.snappy(duration: 0.22)) { model.newTab() }
                }
            } else {
                switch model.navBehavior {
                case .parentPath where !model.currentPage.isSettings:
                    let stack = Array(model.currentTab.pathForwardStack.reversed())
                    if !stack.isEmpty {
                        Section("刚才离开的位置") {
                            ForEach(stack, id: \.self) { path in
                                Button(model.store.shown(path).name, systemImage: model.store.isFolder(path) ? "folder" : "doc.text") {
                                    if model.store.isFolder(path) {
                                        model.revealInFileTree(path, usesSidebar: usesSidebar)
                                    } else {
                                        model.openFile(path, display: model.currentDisplay, inNewTab: false)
                                    }
                                }
                            }
                        }
                    }
                // 设置里刚退出来的那几级在访问记录里
                case .parentPath, .previousFile:
                    let entries = model.forwardHistoryEntries()
                    if !entries.isEmpty {
                        Section(model.navBehavior == .parentPath ? "刚才离开的位置" : "前进记录") {
                            ForEach(entries, id: \.index) { entry in
                                PageMenuButton(page: entry.page, symbol: model.kind(of: entry.page).symbol) {
                                    model.jumpToHistory(index: entry.index)
                                }
                            }
                        }
                    }
                case .switchTab:
                    let start = min(model.currentIndex + 1, model.tabs.count)
                    let rightTabs = Array(model.tabs[start...])
                    if !rightTabs.isEmpty {
                        Section("右侧的标签页") {
                            ForEach(rightTabs) { tab in
                                PageMenuButton(page: tab.currentPage, symbol: model.kind(of: tab).symbol) {
                                    model.selectTab(tab.id)
                                }
                            }
                        }
                    }
                }
            }
            NavBehaviorPicker()
        } label: {
            Image(systemName: actsAsPlus ? "plus" : "chevron.forward")
                .font(.system(size: iconSize, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(enabled ? .primary : .tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        } primaryAction: {
            guard enabled else { return }
            model.tapForward(usesSidebar: usesSidebar)
        }
        .tint(.primary)
        .accessibilityLabel(actsAsPlus ? "新建标签页" : (model.navBehavior == .switchTab ? "下一个标签页" : "前进"))
        .accessibilityValue(enabled ? "" : "不可用")
    }
}

/// 「更多」菜单：只放当前可用的项（不可用的隐藏，不是变灰），共享直接弹系统共享表单（审计第五节）。
struct MoreMenuButton: View {
    @State private var shareAnchor = ShareAnchor()
    var iconSize: CGFloat = 20
    @Environment(WindowModel.self) private var model

    var body: some View {
        let doc = model.currentDocument

        Menu {
            if let doc {
                Section {
                    if model.showsEditor {
                        Button("查找和替换", systemImage: "magnifyingglass") {
                            model.triggerFindInCurrentDocument()
                        }
                    }
                    Button("大纲", systemImage: "list.bullet.indent") {
                        model.presentSheet(.outline(doc))
                    }
                    Button("文稿统计", systemImage: "chart.bar.doc.horizontal") {
                        model.presentSheet(.stats(doc))
                    }
                    Button("链接与引用", systemImage: "link") {
                        model.presentSheet(.links(doc, tab: model.selectedID))
                    }
                    if model.showsEditor {
                        Button(model.showsLineNumbers ? "隐藏行号" : "显示行号", systemImage: "list.number") {
                            model.toggleLineNumbers()
                        }
                    }
                    if model.canUnifyCurrentDocument {
                        Button("统一格式", systemImage: "paintbrush") {
                            model.unifyCurrentDocument()
                        }
                    }
                }

                Section {
                    Button(
                        model.isFavorite(doc) ? "从个人收藏中移除" : "添加到个人收藏",
                        systemImage: model.isFavorite(doc) ? "star.slash" : "star"
                    ) {
                        model.toggleFavorite(doc)
                    }
                    DocumentShareMenuItems(path: doc, anchor: shareAnchor)
                }
            }

            Section {
                Button("新建标签页", systemImage: "plus") {
                    model.newTab()
                }
                Button("打开文件夹…", systemImage: "folder") {
                    model.requestOpenExternalFolder()
                }
                Button("设置", systemImage: "gearshape") {
                    model.presentSettings()
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .tint(.primary)
        .background(shareAnchor)
        .accessibilityLabel("更多")
    }
}

/// 共享与导出：「共享…」直接弹系统共享表单，「导出」子菜单放两种拷贝（取代原来的「共享/导出」中间页）。
struct DocumentShareMenuItems: View {
    let path: WorkspacePath
    let anchor: ShareAnchor
    @Environment(WindowModel.self) private var model

    var body: some View {
        // 菜单可能早于这一页的会话求值：显示只看能不能，轻点时再取会话（`WindowModel.menuSession`）
        let tab = model.currentTab
        if model.canShareDocument(path, inTab: tab) {
            Button("共享…", systemImage: "square.and.arrow.up") {
                model.shareDocument(path, inTab: tab.id, sourceView: anchor.view)
            }
        }
        Menu("导出", systemImage: "square.and.arrow.up.on.square") {
            Button("拷贝Markdown源码", systemImage: "doc.on.doc") {
                model.copyMarkdownSource(of: path, inTab: tab.id)
            }
            Button("拷贝为富文本", systemImage: "doc.richtext") {
                model.copyRichText(of: path, inTab: tab.id)
            }
        }
    }
}

struct PreviewToggleButton: View {
    /// 能不能左右并排：和边栏同一个条件（WorkspaceShell 的 usesSidebar），小手机横屏也算
    let allowsSplit: Bool
    var iconSize: CGFloat = 20
    @Environment(WindowModel.self) private var model

    var body: some View {
        if model.canPreview {
            let isPreviewing = model.currentDisplay != .edit
            let alternatives = model.previewAlternatives(allowsSplit: allowsSplit)
            Menu {
                if !alternatives.isEmpty {
                    Section("本次使用") {
                        ForEach(alternatives) { mode in
                            Button(mode.displayTitle, systemImage: mode.symbol) {
                                model.showPreview(mode, allowsSplit: allowsSplit)
                            }
                        }
                    }
                }
            } label: {
                icon(isPreviewing: isPreviewing)
                    .foregroundStyle(isPreviewing ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            } primaryAction: {
                model.tapPreview(allowsSplit: allowsSplit)
            }
            .tint(isPreviewing ? .accentColor : .primary)
            .accessibilityLabel(isPreviewing ? "退出预览" : "预览")
        } else {
            Button {} label: {
                icon(isPreviewing: false)
                    .foregroundStyle(.tertiary)
            }
            .tint(.primary)
            .disabled(true)
            .accessibilityLabel("预览")
        }
    }

    private func icon(isPreviewing: Bool) -> some View {
        Image(systemName: isPreviewing ? "eye.fill" : "eye")
            .font(.system(size: iconSize, weight: .medium))
            .contentTransition(.symbolEffect(.replace))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
    }
}

struct TabsOverviewButton: View {
    var iconSize: CGFloat = 20
    @Environment(WindowModel.self) private var model

    var body: some View {
        Menu {
            Button("新建标签页", systemImage: "plus") {
                withAnimation(.snappy(duration: 0.22)) { model.newTab() }
            }
            if !model.recentlyClosed.isEmpty {
                Menu("最近关闭的标签页", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                    RecentlyClosedTabButtons()
                }
            }
            if model.hasClosableTab {
                Divider()
                Button("关闭标签页", systemImage: "xmark", role: .destructive) {
                    model.closeCurrentTab()
                }
                if model.tabs.count > 1 {
                    Button(model.closeAllTabsTitle, systemImage: "xmark", role: .destructive) {
                        model.closeAllTabs()
                    }
                }
            }
        } label: {
            Image(systemName: "square.on.square")
                .font(.system(size: iconSize, weight: .medium))
                // 用 Color.primary 而不是在 Menu 上挂 .tint(.primary)：给 Menu 设着色会把里面红色删除项的图标染黑
                .foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        } primaryAction: {
            // 点得很快时，下一下会在画面更新前又送到这个按钮上，照样掉头
            model.toggleTabOverview()
        }
        .accessibilityLabel("标签页")
        .accessibilityValue("\(model.tabs.count)个")
        .accessibilityHint("显示标签页概览")
    }
}
