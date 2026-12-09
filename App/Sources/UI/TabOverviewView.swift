// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// Safari 式标签页总览（不含标签页分组，docs/safari-tabs.md）：
//   · 总览是不带系统动画弹出的透明全屏层（WorkspaceShell.WindowModals），开合动画由 TabOverviewHost 自己做：
//     当前页截图在整页与卡片之间放大缩小，背景和其余卡片同时淡入淡出。
//     不用 .navigationTransition(.zoom)：zoom 的起点只能在呈现方，那样总览只能从按钮里长出来、缩回按钮里，
//     做不出 Safari 那样「页面缩进自己的卡片、点哪张卡片哪张放大成页面」；
//     不用同层覆盖层：窄屏的常驻文件面板是 sheet，同层的东西盖不住它；
//   · 卡片网格是 UICollectionView（TabOverviewGridView）：长按菜单、拖动时其他卡片让位、松手后落回空位都由系统做。
//     SwiftUI 的 .reorderable() 加上 .contextMenu 时，松手那一下拖着的卡片会缩成一个点再冒出来（模拟器录屏，2026-12-10）；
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
    weak var gridView: TabOverviewGridView?

    func thumbnailFrameInWindow(for id: UUID) -> CGRect? {
        gridView?.thumbnailFrameInWindow(for: id)
    }

    func isCardVisible(_ id: UUID) -> Bool {
        gridView?.isCardVisible(id) ?? false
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
            OverviewHeroImage(image: hero.image, tab: hero.tab, virtualWidth: virtualWidth)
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
                    tabs: model.tabs,
                    selectedID: model.selectedID,
                    metrics: metrics,
                    hiddenThumbnailID: transitioningTabID,
                    model: model,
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

// MARK: - 卡片网格（UICollectionView）

private struct TabOverviewGrid: UIViewRepresentable {
    let tabs: [BrowserTab]
    let selectedID: UUID
    let metrics: TabOverviewLayoutMetrics
    let hiddenThumbnailID: UUID?
    let model: WindowModel
    let registry: OverviewGridRegistry
    let onSelect: (UUID) -> Void

    func makeUIView(context: Context) -> TabOverviewGridView {
        let view = TabOverviewGridView()
        registry.gridView = view
        return view
    }

    func updateUIView(_ view: TabOverviewGridView, context: Context) {
        registry.gridView = view
        view.onSelect = onSelect
        view.update(model: model, tabs: tabs, selectedID: selectedID, metrics: metrics, hiddenThumbnailID: hiddenThumbnailID)
    }
}

final class TabOverviewGridView: UIView, UICollectionViewDelegate, UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    var onSelect: (UUID) -> Void = { _ in }

    private weak var model: WindowModel?
    private var metrics: TabOverviewLayoutMetrics?
    private var tabsByID: [UUID: BrowserTab] = [:]
    private var order: [UUID] = []
    private var selectedID: UUID?
    private var hiddenThumbnailID: UUID?
    private var didInitialScroll = false
    private var lastLaidOutSize: CGSize = .zero

    private let layout = UICollectionViewFlowLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private var dataSource: UICollectionViewDiffableDataSource<Int, UUID>!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.reorderingCadence = .immediate
        collectionView.topEdgeEffect.isHidden = true
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        let registration = UICollectionView.CellRegistration<UICollectionViewCell, UUID> { [weak self] cell, _, id in
            self?.configure(cell, id: id)
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastLaidOutSize {
            lastLaidOutSize = bounds.size
            updateItemSize()
        }
        if !didInitialScroll, bounds.height > 0, !order.isEmpty {
            didInitialScroll = true
            collectionView.layoutIfNeeded()
            scrollToSelected()
        }
    }

    func update(model: WindowModel, tabs: [BrowserTab], selectedID: UUID, metrics: TabOverviewLayoutMetrics, hiddenThumbnailID: UUID?) {
        self.model = model
        let newOrder = tabs.map(\.id)
        let newTabs = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let metricsChanged = metrics != self.metrics
        let contentChanged = newTabs != tabsByID || selectedID != self.selectedID || hiddenThumbnailID != self.hiddenThumbnailID

        tabsByID = newTabs
        self.selectedID = selectedID
        self.hiddenThumbnailID = hiddenThumbnailID
        self.metrics = metrics

        if metricsChanged {
            updateItemSize()
        }
        if newOrder != order {
            let isFirst = order.isEmpty
            order = newOrder
            var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
            snapshot.appendSections([0])
            snapshot.appendItems(newOrder)
            dataSource.apply(snapshot, animatingDifferences: !isFirst && window != nil)
        }
        if contentChanged || metricsChanged {
            var snapshot = dataSource.snapshot()
            snapshot.reconfigureItems(snapshot.itemIdentifiers)
            dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    private func configure(_ cell: UICollectionViewCell, id: UUID) {
        guard let model, let metrics, let tab = tabsByID[id] else { return }
        cell.contentConfiguration = UIHostingConfiguration {
            TabOverviewCard(
                tab: tab,
                aspectRatio: metrics.aspectRatio,
                virtualWidth: metrics.virtualWidth,
                isLandscape: metrics.isLandscape,
                hidesThumbnail: hiddenThumbnailID == id,
                onSelect: { [weak self] in self?.onSelect(id) }
            )
            .environment(model)
        }
        .margins(.all, 0)
    }

    /// 卡片尺寸：宽按列数均分，高是缩略图（按固定比例）加下面两行字。
    private func updateItemSize() {
        guard let metrics, bounds.width > 0 else { return }
        let columns = CGFloat(metrics.columnCount)
        let available = bounds.width - metrics.horizontalPadding * 2 - metrics.columnSpacing * (columns - 1)
        let width = floor(max(40, available / columns))
        let textHeight = (metrics.isLandscape ? 6 : 8)
            + UIFont.preferredFont(forTextStyle: .subheadline).lineHeight
            + 2
            + UIFont.preferredFont(forTextStyle: .caption2).lineHeight
        layout.itemSize = CGSize(width: width, height: ceil(width / metrics.aspectRatio + textHeight + 2))
        layout.minimumInteritemSpacing = metrics.columnSpacing
        layout.minimumLineSpacing = metrics.rowSpacing
        layout.sectionInset = UIEdgeInsets(
            top: metrics.usesSingleTopBar ? 4 : 12,
            left: metrics.horizontalPadding,
            bottom: metrics.usesSingleTopBar ? 20 : 28,
            right: metrics.horizontalPadding
        )
        layout.invalidateLayout()
    }

    private func scrollToSelected() {
        guard let selectedID, let indexPath = dataSource.indexPath(for: selectedID) else { return }
        guard collectionView.contentSize.height > collectionView.bounds.height else { return }
        collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
    }

    // MARK: 给开合过渡用的位置

    private func thumbnailRect(for indexPath: IndexPath) -> CGRect? {
        guard let metrics, let attributes = collectionView.layoutAttributesForItem(at: indexPath) else { return nil }
        let frame = attributes.frame
        return CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.width / metrics.aspectRatio)
    }

    func thumbnailFrameInWindow(for id: UUID) -> CGRect? {
        collectionView.layoutIfNeeded()
        guard let indexPath = dataSource.indexPath(for: id), let rect = thumbnailRect(for: indexPath) else { return nil }
        return collectionView.convert(rect, to: nil)
    }

    func isCardVisible(_ id: UUID) -> Bool {
        guard let indexPath = dataSource.indexPath(for: id), let rect = thumbnailRect(for: indexPath) else { return false }
        return collectionView.bounds.intersects(rect)
    }

    // MARK: 点按

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
        onSelect(id)
    }

    // MARK: 长按菜单：拷贝路径、复制标签页，再是两个红色的关闭项（作者定，2026-12-09）

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1,
              let indexPath = indexPaths.first,
              let id = dataSource.itemIdentifier(for: indexPath),
              let tab = tabsByID[id]
        else { return nil }
        return UIContextMenuConfiguration(identifier: id as NSUUID, previewProvider: nil) { [weak self] _ in
            guard let model = self?.model else { return nil }
            var top: [UIMenuElement] = []
            if let doc = tab.documentPath {
                top.append(UIAction(title: "拷贝路径", image: UIImage(systemName: "link")) { _ in
                    UIPasteboard.general.string = WorkspacePath.relative(doc)
                })
            }
            top.append(UIAction(title: "复制标签页", image: UIImage(systemName: "plus.square.on.square")) { _ in
                model.duplicateTab(id)
            })
            var closing: [UIMenuElement] = []
            if model.tabs.count > 1 || tab.currentPage != .startPage {
                closing.append(UIAction(title: "关闭标签页", image: UIImage(systemName: "xmark"), attributes: .destructive) { _ in
                    model.closeTab(id)
                })
            }
            if model.tabs.count > 1 {
                closing.append(UIAction(title: "关闭其他标签页", image: UIImage(systemName: "xmark.square"), attributes: .destructive) { _ in
                    model.closeOtherTabs(except: id)
                })
            }
            return UIMenu(children: [
                UIMenu(options: .displayInline, children: top),
                UIMenu(options: .displayInline, children: closing),
            ])
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        thumbnailPreview(at: indexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        thumbnailPreview(at: indexPath)
    }

    /// 长按、拖动只抬起缩略图（和 Safari 一样），不带下面的标题。
    private func thumbnailPreviewParameters(for cell: UICollectionViewCell) -> UIDragPreviewParameters {
        let parameters = UIDragPreviewParameters()
        if let metrics {
            let rect = CGRect(x: 0, y: 0, width: cell.bounds.width, height: cell.bounds.width / metrics.aspectRatio)
            parameters.visiblePath = UIBezierPath(
                roundedRect: rect,
                cornerRadius: TabOverviewCard.cornerRadius(isLandscape: metrics.isLandscape)
            )
        }
        parameters.backgroundColor = .clear
        return parameters
    }

    private func thumbnailPreview(at indexPath: IndexPath) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }
        return UITargetedPreview(view: cell, parameters: thumbnailPreviewParameters(for: cell))
    }

    // MARK: 拖动重排（其他卡片让位、松手落回空位都由系统做）

    func collectionView(
        _ collectionView: UICollectionView,
        itemsForBeginning session: UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = id
        return [item]
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool {
        true
    }

    func collectionView(_ collectionView: UICollectionView, dragPreviewParametersForItemAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }
        return thumbnailPreviewParameters(for: cell)
    }

    func collectionView(_ collectionView: UICollectionView, dropPreviewParametersForItemAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }
        return thumbnailPreviewParameters(for: cell)
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        session.localDragSession != nil
    }

    func collectionView(
        _ collectionView: UICollectionView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard session.localDragSession != nil, collectionView.hasActiveDrag else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard let dropItem = coordinator.items.first,
              let sourceIndexPath = dropItem.sourceIndexPath,
              let id = dropItem.dragItem.localObject as? UUID,
              let destination = coordinator.destinationIndexPath
        else { return }
        var newOrder = order
        newOrder.remove(at: sourceIndexPath.item)
        let target = min(destination.item, newOrder.count)
        newOrder.insert(id, at: target)
        order = newOrder

        var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
        snapshot.appendSections([0])
        snapshot.appendItems(newOrder)
        dataSource.apply(snapshot, animatingDifferences: false)
        coordinator.drop(dropItem.dragItem, toItemAt: IndexPath(item: target, section: 0))

        let before = target + 1 < newOrder.count ? newOrder[target + 1] : nil
        model?.reorderTabs(sources: [id], before: before)
    }
}

/// 一张卡片：缩略图（右上角关闭按钮）加两行字。点按、长按、拖动由外面的 UICollectionView 处理。
struct TabOverviewCard: View {
    let tab: BrowserTab
    let aspectRatio: CGFloat
    let virtualWidth: CGFloat
    let isLandscape: Bool
    /// 开合过渡时由过渡图顶替，缩略图自己先藏起来。
    let hidesThumbnail: Bool
    let onSelect: () -> Void

    @Environment(WindowModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    static func cornerRadius(isLandscape: Bool) -> CGFloat {
        isLandscape ? 16 : 22
    }

    /// 只剩一个起始页标签时没有可关闭的东西（审计第四节 P3）。
    private var isClosable: Bool {
        model.tabs.count > 1 || tab.currentPage != .startPage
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
                // 固定比例的底板 + overlay(alignment: .topLeading)，锁住 Safari 的卡片比例；
                // 贴左上角裁切：横屏截图放进卡片时切掉的是右边，不切行首（审计第四节 P2）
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
                    .opacity(hidesThumbnail ? 0 : 1)

                if isClosable {
                    Button {
                        model.closeTab(tab.id)
                    } label: {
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
        }
        .frame(maxHeight: .infinity, alignment: .top)
        // 缩略图、标题、所在文件夹合成一个元素；关闭做成自定义操作（审计第十节第 6 部分）
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.title(of: tab))
        .accessibilityValue([model.kind(of: tab).label, model.subtitle(of: tab)].compactMap { $0 }.joined(separator: "，"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default) { onSelect() }
        .accessibilityAction(named: "关闭标签页") {
            if isClosable {
                model.closeTab(tab.id)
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
