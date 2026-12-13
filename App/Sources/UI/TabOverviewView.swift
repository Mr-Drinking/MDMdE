// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// Safari 式标签页总览（不含标签页分组，docs/safari-tabs.md）：
//   · 总览是不带系统动画弹出的透明全屏层（WorkspaceShell.WindowModals），开合动画由 TabOverviewHost 自己做：
//     当前页截图在整页与卡片之间放大缩小，背景和其余卡片同时淡入淡出。
//     不用 .navigationTransition(.zoom)：zoom 的起点只能在呈现方，那样总览只能从按钮里长出来、缩回按钮里，
//     做不出 Safari 那样「页面缩进自己的卡片、点哪张卡片哪张放大成页面」；
//     不用同层覆盖层：窄屏的常驻文件面板是 sheet，同层的东西盖不住它；
//   · 自定义 Layout 一次排好全部卡片，交给 SwiftUI 的 .reorderable() 处理让位和落位。
//     用 LazyVGrid 从前往后拖，松手时卡片会短暂消失（iOS 27.2 模拟器，见 docs/decisions.md）。
//     长按和拖动只抬起圆角缩略图，不带底部标题；
//   · 严格固定卡片比例（竖屏 0.74 竖卡、横屏 1.65 宽卡），横屏下切为紧凑单顶栏 + 3 列横卡；
//   · 卡片只放纯内容区截图或轻量矢量预览，不出现顶栏、底栏套娃；
//   · 没有搜索（作者定，2026-12-09）。

import MarkdownCore
import SwiftUI
import UIKit

// MARK: - 开合编排

/// 总览网格的位置查询：开合过渡要知道某张卡片的缩略图此刻在窗口里的哪里。
@MainActor
final class OverviewGridRegistry {
    var viewportFrameInWindow: CGRect = .zero
    var gridFrameInWindow: CGRect = .zero
    private var framesInGrid: [UUID: CGRect] = [:]

    func setThumbnailFrame(_ frame: CGRect, for id: UUID) {
        framesInGrid[id] = frame
    }

    func prune(keeping validIDs: Set<UUID>) {
        framesInGrid = framesInGrid.filter { validIDs.contains($0.key) }
    }

    func thumbnailFrameInWindow(for id: UUID) -> CGRect? {
        guard !gridFrameInWindow.isEmpty, let frame = framesInGrid[id], !frame.isEmpty else { return nil }
        return frame.offsetBy(dx: gridFrameInWindow.minX, dy: gridFrameInWindow.minY)
    }

    func isCardVisible(_ id: UUID) -> Bool {
        guard let frame = thumbnailFrameInWindow(for: id), !viewportFrameInWindow.isEmpty else {
            return false
        }
        return viewportFrameInWindow.intersects(frame)
    }
}

/// 标签页总览的开合编排：
///   · 打开：当前页的全分辨率截图先原样盖在页面的位置上，再缩进它自己的卡片，背景、其余卡片和工具栏同时淡入；
///   · 点卡片或「完成」：先在下面无动画切好标签页，再让那张卡片的图放大回整页、背景淡出，最后收起全屏层，露出真页面；
///   · 新建、恢复最近关闭的标签页，以及别处关掉总览（关掉最后一个标签页、关闭所有标签页）时直接淡出；
///   · 动的始终是截图，不是活的编辑器或 WKWebView。
struct TabOverviewHost: View {
    @Environment(WindowModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var registry = OverviewGridRegistry()
    @State private var phase: Phase = .opening
    @State private var hero: Hero?
    /// 过渡图此刻贴在整页的位置（true）还是卡片的位置（false）。
    @State private var heroAtPage = true
    /// 背景、网格与工具栏是否显示。全屏层本身透明，背景淡出时露出下面的真页面。
    @State private var showsContent = false
    @State private var didStart = false

    private enum Phase {
        case opening, open, closing, closed
    }

    /// 正在做开合过渡的标签页和它用的画面。
    private struct Hero {
        let tabID: UUID
        /// 截图；没有可用的截图时为 nil，改用 `tab` 的矢量预览顶替。
        let image: UIImage?
        let tab: BrowserTab?
        /// 整页在窗口坐标里的位置；nil 或已失效（转过屏）时用整个窗口。
        let pageFrame: CGRect?
        /// 卡片缩略图在窗口坐标里的位置（开始过渡时量好）。
        let cardFrame: CGRect?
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
                TabOverviewView(
                    registry: registry,
                    transitioningTabID: hero?.tabID,
                    showsContent: showsContent,
                    onOpenTab: { id in
                        closeWithHero(showing: id, pageIsLandscape: metrics.isLandscape)
                    },
                    onDone: {
                        if registry.isCardVisible(model.selectedID) {
                            closeWithHero(showing: model.selectedID, pageIsLandscape: metrics.isLandscape)
                        } else {
                            // 网格滚得很远，当前卡片不在屏幕上：没有位置可以贴靠，直接淡出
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
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .onAppear {
            guard !didStart else { return }
            didStart = true
            open()
        }
        .onChange(of: model.overviewDismissRequestID) { _, _ in
            // 别处关掉了总览（关掉最后一个标签页、关闭所有标签页）：直接淡出
            fadeOutAndFinish()
        }
    }

    /// 过渡图所在的一层：铺满整个窗口，按窗口坐标摆放。
    private func heroLayer(_ hero: Hero, cornerRadius: CGFloat, virtualWidth: CGFloat) -> some View {
        GeometryReader { layer in
            let layerFrame = layer.frame(in: .global)
            let page = Self.resolvedPageFrame(hero.pageFrame, in: layerFrame)
            let rect = heroAtPage ? page : (hero.cardFrame ?? page)
            OverviewImage(image: hero.image, tab: hero.tab, virtualWidth: virtualWidth)
                .frame(width: rect.width, height: rect.height)
                .clipShape(RoundedRectangle(cornerRadius: heroAtPage ? 0 : cornerRadius, style: .continuous))
                .position(x: rect.midX - layerFrame.minX, y: rect.midY - layerFrame.minY)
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

    private func open() {
        guard let source = model.overviewTransitionSnapshot, source.tabID == model.selectedID else {
            // 拍不到当前页（比如文稿还没载入完）：退回普通的淡入
            hero = nil
            heroAtPage = true
            withAnimation(.easeOut(duration: 0.2)) {
                showsContent = true
            } completion: {
                if phase == .opening { phase = .open }
            }
            return
        }
        // 第一帧：截图原样盖在页面原来的位置上，看起来和打开前一样；网格先透明，同时排好并滚到当前卡片
        hero = Hero(
            tabID: source.tabID,
            image: source.snapshot.image,
            tab: nil,
            pageFrame: source.snapshot.frameInWindow,
            cardFrame: nil
        )
        heroAtPage = true
        showsContent = false
        phase = .opening
        Task { @MainActor in
            // 等网格排好、滚到当前卡片，量出卡片的位置再缩进去。一帧就够
            try? await Task.sleep(for: .milliseconds(16))
            guard phase == .opening, let current = hero else { return }
            hero = Hero(
                tabID: current.tabID,
                image: current.image,
                tab: current.tab,
                pageFrame: current.pageFrame,
                cardFrame: registry.thumbnailFrameInWindow(for: current.tabID)
            )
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
        let cardFrame = registry.thumbnailFrameInWindow(for: tabID)

        // 先在下面无动画切好标签页：背景淡出时，露出来的就是它
        model.selectTab(tabID, animated: false)
        hero = Hero(tabID: tabID, image: image, tab: image == nil ? tab : nil, pageFrame: pageFrame, cardFrame: cardFrame)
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
        change()
        fadeOutAndFinish()
    }

    /// 淡出背景和网格，露出下面已经切好的页面，再收起全屏层。
    private func fadeOutAndFinish() {
        guard phase == .open || phase == .opening else { return }
        phase = .closing
        hero = nil
        withAnimation(.easeOut(duration: 0.18)) {
            showsContent = false
        } completion: {
            finish()
        }
    }

    private func finish() {
        guard phase != .closed else { return }
        phase = .closed
        model.finishClosingOverview()
    }
}

/// 缩略图和过渡图共用。截图贴左上角铺满，超出部分裁掉，保留行首。没有截图时用矢量预览。
private struct OverviewImage: View {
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
            .clipped()
    }
}

// MARK: - 总览

struct TabOverviewView: View {
    let registry: OverviewGridRegistry
    /// 正在做开合过渡的标签页：它的缩略图先藏起来，由过渡图顶替，免得叠出两张。
    let transitioningTabID: UUID?
    /// 背景、网格与工具栏是否显示；开合时淡入淡出。
    let showsContent: Bool
    /// 点卡片：打开这个标签页。
    let onOpenTab: (UUID) -> Void
    /// 点「完成」：回到当前标签页。
    let onDone: () -> Void
    let onNewTab: () -> Void
    let onReopenClosed: (UUID) -> Void

    @Environment(WindowModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isRegular: Bool { sizeClass == .regular }

    /// 像 Safari 一样根据实际容器比例固定卡片宽高比与列数，不读设备类型或 UIScreen.main。
    static func layoutMetrics(for containerSize: CGSize, isRegular: Bool, isCompactHeight: Bool) -> TabOverviewLayoutMetrics {
        let isLandscape = containerSize.width > containerSize.height
        let usesSingleTopBar = isRegular || isCompactHeight || isLandscape
        // 竖屏一律 2 列（设计稿；审计第十节第 3 部分：iPad 竖屏原来是 3 列），横屏 3 列
        let columnCount = isLandscape && containerSize.width >= 560 ? 3 : 2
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

            VStack(spacing: 0) {
                if metrics.usesSingleTopBar {
                    singleTopBar
                        .padding(.horizontal, isRegular ? 20 : 14)
                        .padding(.top, metrics.isLandscape ? 6 : 8)
                        .padding(.bottom, metrics.isLandscape ? 8 : 10)
                }

                TabOverviewGrid(
                    metrics: metrics,
                    hiddenThumbnailID: transitioningTabID,
                    registry: registry,
                    onSelect: onOpenTab
                )

                if !metrics.usesSingleTopBar {
                    compactBottomBar
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                }
            }
            .opacity(showsContent ? 1 : 0)
            .background {
                // 全屏层本身透明：背景跟着网格一起淡入淡出，开合时下面的真页面若隐若现（同 Safari）
                Color(.systemGroupedBackground)
                    .ignoresSafeArea()
                    .opacity(showsContent ? 1 : 0)
            }
        }
        .accessibilityAddTraits(.isModal)
    }

    /// 宽屏、横屏：一行顶栏，左边「更多」，中间标签页数，右边新建与完成。
    private var singleTopBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                moreMenuButton
                Spacer()
                tabCountTitle
                Spacer()
                newTabButton
                doneButton
            }
        }
    }

    /// 竖屏窄屏：底部一行，左边新建，中间标签页数，右边「更多」与完成（同 Safari 的底栏）。
    private var compactBottomBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                newTabButton
                Spacer()
                tabCountTitle
                Spacer()
                moreMenuButton
                doneButton
            }
        }
    }

    /// 两种布局里统一用同一个字号（审计第二节第 6 条）。
    private var tabCountTitle: some View {
        Text("\(model.tabs.count)个标签页")
            .font(.headline)
            .monospacedDigit()
            .accessibilityAddTraits(.isHeader)
    }

    // 三个圆形玻璃按钮用同一种写法：系统玻璃样式、圆形、大号控件，按钮和菜单一样大（作者指出原来「更多」偏大）

    private var newTabButton: some View {
        Button("新建标签页", systemImage: "plus") {
            onNewTab()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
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
            }
            if model.tabs.count > 1 {
                Section {
                    Button("关闭所有标签页", systemImage: "xmark.square", role: .destructive) {
                        model.closeAllTabs()
                    }
                }
            }
        } label: {
            Label("更多", systemImage: "ellipsis")
        }
        .labelStyle(.iconOnly)
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .tint(.primary)
    }

    private var doneButton: some View {
        Button(role: .confirm) {
            onDone()
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .controlSize(.large)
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

// MARK: - 卡片网格（自定义非 Lazy Layout + iOS 27 .reorderable）

private nonisolated enum OverviewSpace {
    case grid
}

private struct TabOverviewGrid: View {
    let metrics: TabOverviewLayoutMetrics
    let hiddenThumbnailID: UUID?
    let registry: OverviewGridRegistry
    let onSelect: (UUID) -> Void

    @Environment(WindowModel.self) private var model
    @State private var didInitialScroll = false

    var body: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                TabOverviewGridLayout(
                    columns: metrics.columnCount,
                    columnSpacing: metrics.columnSpacing,
                    rowSpacing: metrics.rowSpacing
                ) {
                    // 直接遍历 [BrowserTab]，reorderContainer 按元素类型认条目。
                    ForEach(model.tabs) { tab in
                        TabOverviewCard(
                            tab: tab,
                            aspectRatio: metrics.aspectRatio,
                            virtualWidth: metrics.virtualWidth,
                            isLandscape: metrics.isLandscape,
                            hidesThumbnail: hiddenThumbnailID == tab.id,
                            onSelect: { onSelect(tab.id) },
                            onThumbnailFrameChange: { registry.setThumbnailFrame($0, for: tab.id) }
                        )
                    }
                    .reorderable()
                }
                .reorderContainer(for: BrowserTab.self, isEnabled: model.tabs.count > 1) { difference in
                    let target: UUID? = switch difference.destination.position {
                    case .before(let id): id
                    case .end: nil
                    }
                    // 只提交新顺序，让位和落位的动画由系统负责。
                    model.reorderTabs(sources: difference.sources, before: target)
                }
                // 卡片只记录网格内的位置。滚动时只更新整个网格的窗口坐标。
                .coordinateSpace(.named(OverviewSpace.grid))
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { frame in
                    registry.gridFrameInWindow = frame
                }
                .padding(.top, metrics.usesSingleTopBar ? 4 : 12)
                .padding(.bottom, metrics.usesSingleTopBar ? 20 : 28)
                .padding(.horizontal, metrics.horizontalPadding)
            }
            .scrollBounceBehavior(.always, axes: .vertical)
            .scrollEdgeEffectHidden(true, for: .top)
            .clipped() // 竖屏窄屏没有顶栏，滚出网格的文字不能叠到状态栏上。
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                registry.viewportFrameInWindow = frame
            }
            .onAppear {
                guard !didInitialScroll else { return }
                didInitialScroll = true
                scrollProxy.scrollTo(model.selectedID, anchor: .center)
            }
            .onChange(of: model.tabs.map(\.id)) { _, ids in
                registry.prune(keeping: Set(ids))
            }
        }
    }
}

/// 每张卡片都给标题和副标题各留一行。用实测高度统一行高，拖动让位时各行不会跟着换高。
private nonisolated struct TabOverviewGridLayout: Layout {
    let columns: Int
    let columnSpacing: CGFloat
    let rowSpacing: CGFloat

    private func columnWidth(in width: CGFloat) -> CGFloat {
        max(0, (width - columnSpacing * CGFloat(columns - 1)) / CGFloat(columns))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let width = proposal.width, width.isFinite, !subviews.isEmpty else { return .zero }
        let item = ProposedViewSize(width: columnWidth(in: width), height: nil)
        let height = subviews.reduce(CGFloat.zero) { max($0, $1.sizeThatFits(item).height) }
        let rows = (subviews.count + columns - 1) / columns
        return CGSize(width: width, height: CGFloat(rows) * height + CGFloat(rows - 1) * rowSpacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let rows = (subviews.count + columns - 1) / columns
        let width = columnWidth(in: bounds.width)
        let height = max(0, (bounds.height - CGFloat(rows - 1) * rowSpacing) / CGFloat(rows))
        let item = ProposedViewSize(width: width, height: height)
        for index in subviews.indices {
            let x = bounds.minX + CGFloat(index % columns) * (width + columnSpacing)
            let y = bounds.minY + CGFloat(index / columns) * (height + rowSpacing)
            subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: item)
        }
    }
}

/// 仅包住卡片顶部圆角缩略图的预览形状：长按菜单和拖拽只抬起缩略图，不把底部标题和透明边缘框进矩形阴影（同 Safari）。
private nonisolated struct TabThumbnailPreviewShape: Shape {
    let aspectRatio: CGFloat
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let thumbHeight = min(rect.height, rect.width / max(aspectRatio, 0.01))
        let thumbRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: thumbHeight)
        return Path(roundedRect: thumbRect, cornerRadius: cornerRadius, style: .continuous)
    }
}

/// 一张卡片：缩略图（右上角关闭按钮）加两行字；长按菜单与拖拽只抬起顶部圆角缩略图。
struct TabOverviewCard: View {
    let tab: BrowserTab
    let aspectRatio: CGFloat
    let virtualWidth: CGFloat
    let isLandscape: Bool
    /// 开合过渡时由过渡图顶替，缩略图自己先藏起来。
    let hidesThumbnail: Bool
    let onSelect: () -> Void
    let onThumbnailFrameChange: (CGRect) -> Void

    @Environment(WindowModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    static func cornerRadius(isLandscape: Bool) -> CGFloat {
        isLandscape ? 16 : 22
    }

    /// 只剩一个起始页标签时没有可关闭的东西（审计第四节 P3）。
    private var isClosable: Bool {
        model.tabs.count > 1 || tab.currentPage != .startPage
    }

    private func close() {
        withAnimation(.snappy(duration: 0.25)) {
            model.closeTab(tab.id)
        }
    }

    var body: some View {
        let isSelected = tab.id == model.selectedID
        let cornerRadius = Self.cornerRadius(isLandscape: isLandscape)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let previewShape = TabThumbnailPreviewShape(aspectRatio: aspectRatio, cornerRadius: cornerRadius)
        let snapshot = usableTabSnapshot(
            for: tab.id,
            snapshots: model.tabSnapshots,
            targetIsLandscape: isLandscape
        )

        VStack(spacing: isLandscape ? 6 : 8) {
            ZStack(alignment: .topTrailing) {
                OverviewImage(image: snapshot, tab: tab, virtualWidth: virtualWidth)
                    .aspectRatio(aspectRatio, contentMode: .fit)
                    .clipShape(shape)
                    .background {
                        // 只有圆角底板投影，截图和文字不再各自投影。
                        shape.fill(Color(.systemBackground))
                            .shadow(color: .black.opacity(isSelected ? 0.18 : 0.10), radius: isSelected ? 12 : 7, y: isSelected ? 5 : 2)
                    }
                    .overlay {
                        shape.strokeBorder(
                            isSelected ? Color.accentColor.opacity(0.95) : Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.08),
                            lineWidth: isSelected ? 2 : 0.6
                        )
                    }
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named(OverviewSpace.grid))
                    } action: { frame in
                        onThumbnailFrameChange(frame)
                    }
                    .opacity(hidesThumbnail ? 0 : 1)
                    .contentShape(shape)
                    .onTapGesture(perform: onSelect)

                if isClosable {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(colorScheme == .dark ? .white.opacity(0.9) : .secondary)
                            .frame(width: 24, height: 24)
                            .background(.regularMaterial, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHidden(true)
                    .opacity(hidesThumbnail ? 0 : 1)
                }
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
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .contentShape([.contextMenuPreview, .dragPreview], previewShape)
        // 长按菜单：拷贝路径、复制标签页，再是两个红色的关闭项（作者定，2026-12-09）
        .contextMenu {
            Section {
                if let doc = tab.documentPath {
                    Button("拷贝路径", systemImage: "link") {
                        UIPasteboard.general.string = WorkspacePath.relative(doc)
                    }
                }
                Button("复制标签页", systemImage: "plus.square.on.square") {
                    withAnimation(.snappy(duration: 0.25)) {
                        model.duplicateTab(tab.id)
                    }
                }
            }
            Section {
                if isClosable {
                    Button("关闭标签页", systemImage: "xmark", role: .destructive, action: close)
                }
                if model.tabs.count > 1 {
                    Button("关闭其他标签页", systemImage: "xmark.square", role: .destructive) {
                        withAnimation(.snappy(duration: 0.25)) {
                            model.closeOtherTabs(except: tab.id)
                        }
                    }
                }
            }
        }
        // 缩略图、标题、所在文件夹合成一个元素；关闭做成自定义操作（审计第十节第 6 部分）
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("overviewTab.\(tab.id)")
        .accessibilityLabel(model.title(of: tab))
        .accessibilityValue([model.kind(of: tab).label, model.subtitle(of: tab)].compactMap { $0 }.joined(separator: "，"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default) { onSelect() }
        .accessibilityActions {
            if isClosable {
                Button("关闭标签页", action: close)
            }
        }
    }
}

struct TabThumbnailPreview: View {
    let tab: BrowserTab
    let virtualWidth: CGFloat
    @Environment(WindowModel.self) private var model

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
            // 截不到起始页时的替身，样子跟着起始页走（StartPageView）
            VStack(alignment: .leading, spacing: 18) {
                Text("斟酌").font(.largeTitle.bold())
                VStack(spacing: 12) {
                    Label("新建文稿", systemImage: "square.and.pencil")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: StartPageView.cardCornerRadius, style: .continuous))
                    Label("打开文件夹…", systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: StartPageView.cardCornerRadius, style: .continuous))
                }
                .font(.subheadline.weight(.semibold))
                if !model.recent.isEmpty {
                    Text("最近项目").font(.title3.bold())
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.recent.prefix(4), id: \.self) { path in
                            Label(WorkspacePath.name(of: path), systemImage: "doc.text")
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: StartPageView.cardCornerRadius, style: .continuous))
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 26)
            .frame(maxWidth: .infinity, alignment: .leading)

        case .document(let path):
            // 只用已打开文稿内存里的文字；没打开的不去读盘，只显示名称
            let snippet = model.sessions.existingSession(for: path).map { String($0.currentText.prefix(1200)) }
            VStack(alignment: .leading, spacing: 8) {
                if let snippet {
                    Text(snippet)
                        .font(tab.display == .edit ? .body : .callout)
                        .foregroundStyle(.primary)
                } else {
                    Image(systemName: "doc.text")
                        .font(.system(size: 44))
                        .foregroundStyle(.tertiary)
                    Text(WorkspacePath.name(of: path))
                        .font(.title3.bold())
                }
            }
            .padding(.leading, 20)
            .padding(.trailing, 56)
            .padding(.top, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
