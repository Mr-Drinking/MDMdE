// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// Safari 式标签页总览（不含标签页分组，docs/safari-tabs.md）：
//   · 总览是放在 WorkspaceShell 最外层 ZStack 里的同层覆盖层（TabOverviewHost），开合时当前页截图在整页与卡片之间放大缩小；
//     不用 fullScreenCover＋zoom：zoom 的起点只能在呈现方，那样总览只能从按钮里长出来、缩回按钮里，
//     做不出 Safari 那样「页面缩进自己的卡片、点哪张卡片哪张放大成页面」；
//   · 严格固定卡片比例（竖屏 0.74 竖卡、横屏 1.65 宽卡），横屏下切为紧凑单顶栏 + 3 列横卡；
//   · 卡片仅展示纯内容区截图或轻量矢量预览，绝不出现顶栏/底栏套娃。

import MarkdownCore
import SwiftUI

// MARK: - 开合编排

/// 开合过渡里截图贴靠的位置：整页，或某张卡片的缩略图。
enum OverviewHeroAnchor: Hashable {
    case page
    case card(UUID)
}

/// 标签页总览的开合编排：
///   · 打开：当前页的全分辨率截图先原样盖在页面的位置上，再缩进它自己的卡片，其余卡片和工具栏同时淡入；
///   · 点卡片或「完成」：先在下面无动画切好标签页，再让那张卡片的图放大回整页，最后淡出覆盖层，露出真页面；
///   · 新建、恢复最近关闭的标签页，以及别处关掉总览（关掉最后一个标签页、关闭所有标签页）时直接淡出；
///   · 动的始终是截图，不是活的编辑器或 WKWebView。
struct TabOverviewHost: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Namespace private var heroNamespace

    @State private var phase: Phase = .hidden
    @State private var hero: Hero?
    /// 过渡图此刻贴在整页的位置（true）还是卡片的位置（false）。
    @State private var heroAtPage = true
    /// 网格与上下工具栏是否显示（背景始终不透明）。
    @State private var showsContent = false

    private enum Phase {
        case hidden, opening, open, closing
    }

    /// 正在做开合过渡的标签页和它用的画面。
    private struct Hero {
        let tabID: UUID
        /// 截图；没有可用的截图时为 nil，改用 `tab` 的矢量预览顶替。
        let image: UIImage?
        let tab: BrowserTab?
        /// 整页在窗口坐标里的位置；nil 或已失效（转过屏）时用整个窗口。
        let pageFrame: CGRect?
    }

    private static var heroAnimation: Animation {
        .spring(duration: 0.42, bounce: 0.12)
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = TabOverviewView.layoutMetrics(
                for: proxy.size,
                isRegular: sizeClass == .regular,
                isCompactHeight: verticalSizeClass == .compact
            )
            let cardCornerRadius = TabOverviewCard.cornerRadius(isLandscape: metrics.isLandscape)

            ZStack {
                if phase != .hidden {
                    ZStack {
                        // 挡住下面的工作区：总览没盖到的地方也点不穿
                        Color.clear
                            .contentShape(Rectangle())
                            .ignoresSafeArea()

                        TabOverviewView(
                            heroNamespace: heroNamespace,
                            transitioningTabID: hero?.tabID,
                            showsContent: showsContent,
                            onOpenTab: { id in
                                closeWithHero(showing: id, pageIsLandscape: metrics.isLandscape)
                            },
                            onDone: { currentCardIsLaidOut in
                                if currentCardIsLaidOut {
                                    closeWithHero(showing: model.selectedID, pageIsLandscape: metrics.isLandscape)
                                } else {
                                    closeWithoutHero {}
                                }
                            },
                            onNewTab: {
                                closeWithoutHero { model.newTab(animated: false) }
                            },
                            onReopenClosed: { id in
                                closeWithoutHero { model.reopenClosedTab(id, animated: false) }
                            }
                        )

                        if let hero {
                            heroLayer(hero, cornerRadius: cardCornerRadius, virtualWidth: metrics.virtualWidth)
                        }

                        if phase != .open {
                            // 开合过渡中不接受点按
                            Color.clear
                                .contentShape(Rectangle())
                                .ignoresSafeArea()
                        }
                    }
                    .transition(.opacity)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .allowsHitTesting(phase != .hidden)
        .onChange(of: model.showsOverview) { _, shows in
            handleShowsOverviewChange(shows)
        }
    }

    /// 过渡图所在的一层：铺满整个窗口，整页的贴靠位置也放在这一层。
    private func heroLayer(_ hero: Hero, cornerRadius: CGFloat, virtualWidth: CGFloat) -> some View {
        GeometryReader { layer in
            let layerFrame = layer.frame(in: .global)
            let page = Self.resolvedPageFrame(hero.pageFrame, in: layerFrame)
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(width: page.width, height: page.height)
                    .matchedGeometryEffect(id: OverviewHeroAnchor.page, in: heroNamespace, isSource: true)
                    .position(x: page.midX - layerFrame.minX, y: page.midY - layerFrame.minY)

                OverviewHeroImage(image: hero.image, tab: hero.tab, virtualWidth: virtualWidth)
                    .clipShape(RoundedRectangle(cornerRadius: heroAtPage ? 0 : cornerRadius, style: .continuous))
                    .matchedGeometryEffect(
                        id: heroAtPage ? OverviewHeroAnchor.page : OverviewHeroAnchor.card(hero.tabID),
                        in: heroNamespace,
                        isSource: false
                    )
            }
            .frame(width: layer.size.width, height: layer.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// 截图记下的整页位置还能不能用：转过屏、或位置超出窗口，就退回整个窗口。
    private static func resolvedPageFrame(_ stored: CGRect?, in window: CGRect) -> CGRect {
        guard let stored,
              stored.width > 40,
              stored.height > 40,
              (stored.width > stored.height) == (window.width > window.height),
              window.insetBy(dx: -1, dy: -1).contains(stored)
        else { return window }
        return stored
    }

    private func handleShowsOverviewChange(_ shows: Bool) {
        if shows {
            if phase == .hidden {
                open()
            }
        } else if phase == .opening || phase == .open {
            // 别处关掉了总览（关掉最后一个标签页、关闭所有标签页）：直接淡出
            fadeOut()
        }
    }

    private func open() {
        guard let source = model.overviewTransitionSnapshot, source.tabID == model.selectedID else {
            // 拍不到当前页（比如文稿还没载入完）：退回普通的淡入
            hero = nil
            heroAtPage = true
            showsContent = true
            withAnimation(.easeOut(duration: 0.2)) {
                phase = .open
            }
            return
        }
        // 第一帧：截图原样盖在页面原来的位置上，看起来和打开前一样；网格先透明，同时排好并滚到当前卡片
        hero = Hero(
            tabID: source.tabID,
            image: source.snapshot.image,
            tab: nil,
            pageFrame: source.snapshot.frameInWindow
        )
        heroAtPage = true
        showsContent = false
        phase = .opening
        Task { @MainActor in
            // 等网格排好、滚到当前卡片（LazyVGrid 建好这张卡片，它的贴靠位置才存在），再缩进去
            try? await Task.sleep(for: .milliseconds(40))
            guard phase == .opening else { return }
            withAnimation(Self.heroAnimation) {
                heroAtPage = false
                showsContent = true
            } completion: {
                guard phase == .opening else { return }
                phase = .open
                hero = nil
            }
        }
    }

    private func closeWithHero(showing tabID: UUID, pageIsLandscape: Bool) {
        guard phase == .open, let tab = model.tabs.first(where: { $0.id == tabID }) else { return }
        // 过渡图的方向要和现在的页面一致，否则放大到整页时会被拉伸裁切；对不上就改用矢量预览
        func matchesPage(_ image: UIImage) -> Bool {
            (image.size.width > image.size.height) == pageIsLandscape
        }
        let transition = model.overviewTransitionSnapshot
        var image: UIImage?
        if let transition, transition.tabID == tabID, matchesPage(transition.snapshot.image) {
            image = transition.snapshot.image
        } else if let thumbnail = model.tabSnapshots[tabID], matchesPage(thumbnail) {
            image = thumbnail
        }
        let pageFrame = transition?.snapshot.frameInWindow ?? model.lastContentFrameInWindow

        // 先在下面无动画切好标签页：最后淡出覆盖层时，露出来的就是它
        model.selectTab(tabID, animated: false)
        hero = Hero(tabID: tabID, image: image, tab: image == nil ? tab : nil, pageFrame: pageFrame)
        heroAtPage = false
        phase = .closing
        Task { @MainActor in
            // 先让过渡图在卡片的位置上落定一帧，再放大
            try? await Task.sleep(for: .milliseconds(16))
            guard phase == .closing else { return }
            withAnimation(Self.heroAnimation) {
                heroAtPage = true
                showsContent = false
            } completion: {
                finish()
            }
        }
    }

    private func closeWithoutHero(_ change: () -> Void) {
        guard phase == .open else { return }
        phase = .closing
        change()
        finish()
    }

    /// 淡出覆盖层，露出下面已经切好的页面。
    private func finish() {
        fadeOut()
        model.showsOverview = false
    }

    private func fadeOut() {
        model.overviewTransitionSnapshot = nil
        withAnimation(.easeOut(duration: 0.15)) {
            phase = .hidden
        } completion: {
            // 淡出期间过渡图还要显示，结束后再释放
            if phase == .hidden {
                hero = nil
            }
        }
    }
}

/// 过渡图：截图贴左上角铺满、超出部分由外面裁掉，和卡片缩略图的摆法一致；没有截图时用矢量预览。
private struct OverviewHeroImage: View {
    let image: UIImage?
    let tab: BrowserTab?
    let virtualWidth: CGFloat

    var body: some View {
        Color(.systemBackground)
            .overlay(alignment: .topLeading) {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else if let tab {
                    TabThumbnailPreview(tab: tab, virtualWidth: virtualWidth)
                }
            }
    }
}

// MARK: - 总览

struct TabOverviewView: View {
    /// 开合过渡用的命名空间：每张卡片的缩略图都登记为一个贴靠位置（TabOverviewHost）。
    let heroNamespace: Namespace.ID
    /// 正在做开合过渡的标签页：它的缩略图先藏起来，由过渡图顶替，免得叠出两张。
    let transitioningTabID: UUID?
    /// 网格与上下工具栏是否显示；开合时淡入淡出，背景始终不透明。
    let showsContent: Bool
    /// 点卡片：打开这个标签页。
    let onOpenTab: (UUID) -> Void
    /// 点「完成」：回到当前标签页。参数表示当前标签页的卡片此刻是否已由 LazyVGrid 建好
    /// （网格滚得很远时没有建，过渡图就没有位置可以贴靠，只能直接淡出）。
    let onDone: (_ currentCardIsLaidOut: Bool) -> Void
    let onNewTab: () -> Void
    let onReopenClosed: (UUID) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    @State private var showsSearch = false
    @State private var filter = ""
    /// LazyVGrid 此刻建好的卡片。
    @State private var laidOutCardIDs: Set<UUID> = []

    private var isRegular: Bool { sizeClass == .regular }

    private var visibleTabs: [BrowserTab] {
        let needle = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return model.tabs }
        return model.tabs.filter { tab in
            model.title(of: tab).localizedCaseInsensitiveContains(needle)
                || (model.subtitle(of: tab)?.localizedCaseInsensitiveContains(needle) ?? false)
        }
    }

    /// 像 Safari 一样根据实际容器比例固定卡片宽高比与列数，不读设备类型或 UIScreen.main。
    static func layoutMetrics(for containerSize: CGSize, isRegular: Bool, isCompactHeight: Bool) -> TabOverviewLayoutMetrics {
        let isLandscape = containerSize.width > containerSize.height
        let usesSingleTopBar = isRegular || isCompactHeight || isLandscape
        let columnCount: Int
        if isLandscape {
            columnCount = containerSize.width >= 560 ? 3 : 2
        } else {
            columnCount = containerSize.width >= 820 ? 3 : 2
        }
        // 对齐 iOS 27.2 Safari 比例：横屏 1.65 宽卡、竖屏 0.74 竖卡
        let aspect: CGFloat = isLandscape ? 1.65 : 0.74
        let virtualWidth: CGFloat = isLandscape
            ? (isRegular ? 760 : 620)
            : (isRegular ? 520 : 390)
        return TabOverviewLayoutMetrics(
            isLandscape: isLandscape,
            usesSingleTopBar: usesSingleTopBar,
            columnCount: columnCount,
            aspectRatio: aspect,
            virtualWidth: virtualWidth,
            horizontalPadding: isRegular ? 24 : 16,
            columnSpacing: isRegular ? 20 : 14,
            rowSpacing: isLandscape ? 16 : 20
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = Self.layoutMetrics(
                for: proxy.size,
                isRegular: isRegular,
                isCompactHeight: verticalSizeClass == .compact
            )
            let columns = Array(
                repeating: GridItem(.flexible(), spacing: metrics.columnSpacing, alignment: .top),
                count: metrics.columnCount
            )

            VStack(spacing: 0) {
                topBar(usesSingleTopBar: metrics.usesSingleTopBar)
                    .padding(.horizontal, isRegular ? 20 : 14)
                    .padding(.top, metrics.isLandscape ? 6 : 8)
                    .padding(.bottom, metrics.isLandscape ? 8 : 10)
                    .opacity(showsContent ? 1 : 0)

                if showsSearch {
                    searchField
                        .padding(.horizontal, metrics.horizontalPadding)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                ScrollViewReader { scrollProxy in
                    ScrollView {
                        if visibleTabs.isEmpty && !filter.isEmpty {
                            ContentUnavailableView.search(text: filter)
                                .padding(.top, metrics.isLandscape ? 32 : 80)
                        } else {
                            LazyVGrid(columns: columns, spacing: metrics.rowSpacing) {
                                ForEach(visibleTabs) { tab in
                                    TabOverviewCard(
                                        tab: tab,
                                        aspectRatio: metrics.aspectRatio,
                                        virtualWidth: metrics.virtualWidth,
                                        isLandscape: metrics.isLandscape,
                                        heroNamespace: heroNamespace,
                                        hidesThumbnail: transitioningTabID == tab.id,
                                        onSelect: { onOpenTab(tab.id) }
                                    )
                                    .id(tab.id)
                                    .onAppear { _ = laidOutCardIDs.insert(tab.id) }
                                    .onDisappear { _ = laidOutCardIDs.remove(tab.id) }
                                }
                                .reorderable()
                            }
                            .reorderContainer(for: BrowserTab.self, isEnabled: filter.isEmpty) { difference in
                                let target: UUID? = switch difference.destination.position {
                                case .before(let id): id
                                case .end: nil
                                }
                                withAnimation(.snappy(duration: 0.24)) {
                                    model.reorderTabs(sources: difference.sources, before: target)
                                }
                            }
                            .padding(.horizontal, metrics.horizontalPadding)
                            .padding(.top, 4)
                            .padding(.bottom, metrics.usesSingleTopBar ? 20 : 28)
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .scrollEdgeEffectHidden(true, for: .top)
                    .onAppear {
                        scrollProxy.scrollTo(model.selectedID, anchor: .center)
                    }
                }
                .opacity(showsContent ? 1 : 0)

                if !metrics.usesSingleTopBar {
                    compactBottomBar
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                        .opacity(showsContent ? 1 : 0)
                }
            }
            .background {
                Color(.systemGroupedBackground)
                    .ignoresSafeArea()
            }
            .animation(.snappy(duration: 0.22), value: showsSearch)
        }
        // 盖在工作区上面：整片都接住点按，读屏只读总览
        .contentShape(Rectangle())
        .accessibilityAddTraits(.isModal)
    }

    private func topBar(usesSingleTopBar: Bool) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if usesSingleTopBar {
                    moreMenuButton
                    Spacer()
                    Text("\(model.tabs.count)个标签页")
                        .font(.headline)
                        .monospacedDigit()
                    Spacer()
                    HStack(spacing: 2) {
                        Button {
                            onNewTab()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 19, weight: .semibold))
                                .frame(width: 42, height: 42)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("新建标签页")

                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                showsSearch.toggle()
                                if !showsSearch { filter = "" }
                            }
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 18, weight: .medium))
                                .frame(width: 42, height: 42)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("搜索标签页")
                    }
                    .padding(.horizontal, 4)
                    .glassEffect(.regular.interactive(), in: Capsule())

                    doneButton(compact: false)
                } else {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            showsSearch.toggle()
                            if !showsSearch { filter = "" }
                        }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 19, weight: .medium))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .accessibilityLabel("搜索标签页")

                    Spacer()
                    moreMenuButton
                }
            }
        }
    }

    private var compactBottomBar: some View {
        GlassEffectContainer(spacing: 12) {
            HStack {
                Button {
                    onNewTab()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 48, height: 48)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel("新建标签页")

                Spacer()

                Text("\(model.tabs.count)个标签页")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: Capsule())

                Spacer()
                doneButton(compact: true)
            }
        }
    }

    private var moreMenuButton: some View {
        Menu {
            if !model.recentlyClosed.isEmpty {
                Menu("最近关闭的标签页", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                    ForEach(model.recentlyClosed.prefix(6)) { closed in
                        Button(model.title(of: closed), systemImage: model.kind(of: closed).symbol) {
                            onReopenClosed(closed.id)
                        }
                    }
                }
                Divider()
            }
            Button("关闭所有标签页", systemImage: "trash", role: .destructive) {
                model.closeAllTabs()
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 42, height: 42)
        }
        .glassEffect(.regular.interactive(), in: Circle())
        .tint(.primary)
        .accessibilityLabel("更多标签页操作")
    }

    private func doneButton(compact: Bool) -> some View {
        let size: CGFloat = compact ? 48 : 42
        return Button {
            onDone(laidOutCardIDs.contains(model.selectedID))
        } label: {
            Image(systemName: "checkmark")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(.accentColor).interactive(), in: Circle())
        .accessibilityLabel("完成")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索打开的标签页", text: $filter)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !filter.isEmpty {
                Button { filter = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .glassEffect(.regular, in: Capsule())
    }
}

struct TabOverviewLayoutMetrics: Equatable {
    let isLandscape: Bool
    let usesSingleTopBar: Bool
    let columnCount: Int
    let aspectRatio: CGFloat
    let virtualWidth: CGFloat
    let horizontalPadding: CGFloat
    let columnSpacing: CGFloat
    let rowSpacing: CGFloat
}

/// 选取与目标卡片方向兼容的纯内容截图：避免把横屏截图强行放大裁切到竖屏窄卡中。
func usableTabSnapshot(for tabID: UUID, snapshots: [UUID: UIImage], targetIsLandscape: Bool) -> UIImage? {
    guard let snapshot = snapshots[tabID],
          snapshot.size.width > 1,
          snapshot.size.height > 1
    else { return nil }
    let snapIsLandscape = snapshot.size.width > snapshot.size.height
    if snapIsLandscape && !targetIsLandscape {
        return nil
    }
    return snapshot
}

private struct TabOverviewCard: View {
    let tab: BrowserTab
    let aspectRatio: CGFloat
    let virtualWidth: CGFloat
    let isLandscape: Bool
    /// 开合过渡的命名空间：缩略图在这里登记为过渡图的贴靠位置（TabOverviewHost）。
    let heroNamespace: Namespace.ID
    /// 开合过渡时由过渡图顶替，缩略图自己先藏起来。
    let hidesThumbnail: Bool
    let onSelect: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    static func cornerRadius(isLandscape: Bool) -> CGFloat {
        isLandscape ? 16 : 22
    }

    var body: some View {
        let isSelected = tab.id == model.selectedID
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius(isLandscape: isLandscape), style: .continuous)
        let snapshot = usableTabSnapshot(
            for: tab.id,
            snapshots: model.tabSnapshots,
            targetIsLandscape: isLandscape
        )

        VStack(spacing: isLandscape ? 6 : 8) {
            ZStack(alignment: .topTrailing) {
                // 使用布局中性的固定比例底板 + overlay(alignment: .topLeading)，严格锁住 Safari 卡片比例；
                // 贴左上角裁切：横屏截图放进卡片时切掉的是右边，不切行首
                Color(.systemBackground)
                    .aspectRatio(aspectRatio, contentMode: .fit)
                    .overlay(alignment: .topLeading) {
                        if let snapshot {
                            Image(uiImage: snapshot)
                                .resizable()
                                .scaledToFill()
                        } else {
                            TabThumbnailPreview(tab: tab, virtualWidth: virtualWidth)
                        }
                    }
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(
                            isSelected ? Color.accentColor.opacity(0.95) : Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.08),
                            lineWidth: isSelected ? 2 : 0.6
                        )
                    }
                    .shadow(color: .black.opacity(isSelected ? 0.18 : 0.10), radius: isSelected ? 12 : 7, y: isSelected ? 5 : 2)
                    .contentShape(shape)
                    .onTapGesture(perform: onSelect)
                    // 长按只抬起缩略图（和 Safari 一样），不带下面的标题
                    .contentShape(.contextMenuPreview, shape)
                    .contextMenu { cardMenu }
                    .matchedGeometryEffect(id: OverviewHeroAnchor.card(tab.id), in: heroNamespace, isSource: true)
                    .opacity(hidesThumbnail ? 0 : 1)

                Button {
                    withAnimation(.snappy(duration: 0.22)) { model.closeTab(tab.id) }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(colorScheme == .dark ? .white.opacity(0.9) : .secondary)
                        .frame(width: 24, height: 24)
                        .background(.regularMaterial, in: Circle())
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(4)
                .accessibilityLabel("关闭标签页")
            }

            VStack(spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: model.kind(of: tab).symbol)
                        .font(.caption)
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    Text(model.title(of: tab))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                if let sub = model.subtitle(of: tab) {
                    Text(sub)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                } else {
                    Text(" ").font(.caption2).hidden()
                }
            }
            .padding(.horizontal, 4)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var cardMenu: some View {
        if let doc = tab.documentPath {
            Button("拷贝路径", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = WorkspacePath.relative(doc)
                model.showToast("已拷贝路径")
            }
        }
        if model.tabs.count > 1 {
            Button("关闭其他标签页", systemImage: "xmark.circle") {
                withAnimation(.snappy(duration: 0.22)) { model.closeOtherTabs(except: tab.id) }
            }
        }
        Button("关闭标签页", systemImage: "xmark", role: .destructive) {
            withAnimation(.snappy(duration: 0.22)) { model.closeTab(tab.id) }
        }
    }
}

struct TabThumbnailPreview: View {
    let tab: BrowserTab
    let virtualWidth: CGFloat
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { geometry in
            let scale = geometry.size.width / max(virtualWidth, 1)
            thumbnailContent
                .frame(width: virtualWidth, height: geometry.size.height / max(scale, 0.01), alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
        }
        .background(tab.currentPage == .startPage ? Color(.systemGroupedBackground) : Color(.systemBackground))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var thumbnailContent: some View {
        switch tab.currentPage {
        case .startPage:
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("斟酌").font(.largeTitle.bold())
                    Text("字斟句酌，纯Markdown写作").font(.subheadline).foregroundStyle(.secondary)
                }
                Text("启动").font(.headline)
                HStack(spacing: 10) {
                    Label("新建文件", systemImage: "square.and.pencil")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    Label("打开文件夹", systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                }
                .font(.subheadline.weight(.medium))

                if !model.recent.isEmpty {
                    Text("最近").font(.headline)
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.recent.prefix(4), id: \.self) { path in
                            Label(WorkspacePath.name(of: path), systemImage: "doc.text")
                                .font(.body)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 26)
            .frame(maxWidth: .infinity, alignment: .leading)

        case .document(let path):
            let raw = model.sessions.existingSession(for: path)?.currentText ?? model.store.readTextFromDisk(at: path) ?? ""
            let previewSnippet = String(raw.prefix(1200))
            VStack(alignment: .leading, spacing: 8) {
                if tab.display != .edit {
                    Label(tab.display == .split ? "并排预览" : "GFM预览", systemImage: "eye")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                }
                Text(previewSnippet)
                    .font(tab.display == .edit ? .body : .callout)
                    .foregroundStyle(.primary)
            }
            .padding(.leading, 20)
            .padding(.trailing, 56)
            .padding(.top, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
