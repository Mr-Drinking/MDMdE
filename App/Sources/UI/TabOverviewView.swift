// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// Safari 式标签页总览（不含标签页分组，docs/safari-tabs.md）：
//   · 垫在详情列里、页面下面，进出的过渡见 TabOverviewTransition.swift；
//   · 自定义 Layout 一次排好全部卡片。拖动换次序见 TabOverviewDragging.swift；长按、拖动都只抬起圆角缩略图；
//   · 横屏、iPad 的卡片和内容区一个比例，整页等比缩小，不裁正文；竖屏手机固定 0.74，裁掉底部；
//   · 卡片只放纯内容区截图或轻量矢量预览，不出现顶栏、底栏套娃；
//   · 竖屏手机的「＋」「✓」在常驻面板的胶囊里（BottomActionBar.swift 的 OverviewControlBar），其余在这一层的顶栏里；
//   · 没有搜索（作者定，2026-12-09）。

import MarkdownCore
import SwiftUI
import UIKit

/// 一个标签页的画面，照它此刻的样子算好（`WindowModel.overviewPicture(of:isDark:)`）整个交给卡片。
/// 卡片不自己去模型里查：关掉的那一张还要淡出一会儿，那时截图和会话都清掉了，边淡边查会换成另一幅，两幅叠成重影。
struct OverviewPicture {
    enum Content {
        case shot(UIImage)
        /// 没有合用的截图，画个替身：起始页跟着 `StartPageView` 画，打开着的文稿画开头的字，没打开过的不去读盘、只写名字，设置也只写名字。
        case startPage(recent: [String])
        case text(String, isEditing: Bool)
        case name(String, symbol: String)
    }

    let background: Color
    let content: Content
}

/// 缩略图，和过渡时盖在页面上的那一张共用。
/// 截图和卡片一样宽、贴着顶（照 Safari）：比卡片长的裁掉下面，比卡片短的（转屏前拍的横屏截图）用页面底色补齐。
struct OverviewImage: View {
    let picture: OverviewPicture
    let virtualWidth: CGFloat

    var body: some View {
        picture.background
            .overlay(alignment: .top) {
                if case .shot(let image) = picture.content {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    TabThumbnailPreview(content: picture.content, virtualWidth: virtualWidth)
                }
            }
            .clipped()
    }
}

// MARK: - 总览

struct TabOverviewView: View {
    let overview: OverviewTransition
    let stage: OverviewStage
    let usesSidebar: Bool

    /// 旁白停在顶栏的标题上
    @AccessibilityFocusState private var isTitleFocused: Bool
    @Environment(WindowModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// 浅色和系统分组底色一样；深色比页面的黑底亮一点，黑页面缩成卡片时才看得出边（Safari 深色下的总览也不是纯黑）
    static let background = Color(.secondarySystemBackground)

    var body: some View {
        let isRegular = sizeClass == .regular
        let metrics = OverviewGridMetrics(stage: stage, isRegularWidth: isRegular, usesSidebar: usesSidebar)
        let center = CGPoint(x: stage.originInWindow.x + stage.center.x, y: stage.originInWindow.y + stage.center.y)
        TabOverviewGrid(metrics: metrics, overview: overview)
            .overviewReveal(overview, around: center)
            .allowsHitTesting(model.showsOverview)
            .safeAreaBar(edge: .top, spacing: 0) {
                // 竖屏手机用不着它：不占高度，停在屏幕上沿外面，转屏时自己滑进来、滑出去。再往上多挪一成，打开时整层从 0.9 倍放大，缩着的时候也不露出来。
                // 不能拿掉或设成透明：转屏的动画块里新建的图层会先实后淡，标题一下子冒出来，转完又闪一下
                topBar
                    .padding(.horizontal, 14)
                    .padding(.top, verticalSizeClass == .compact ? 10 : 0)
                    .padding(.bottom, 8)
                    .frame(height: metrics.usesTopBar ? nil : 0, alignment: .bottom)
                    .offset(y: metrics.usesTopBar ? 0 : -stage.safeOrigin.y - stage.size.height * 0.1)
                    // 只缩放栏里的东西，不套在整条栏外面：手指要先落进这条栏，才轮到里面的按钮
                    .overviewReveal(overview, around: center, hitsWhereDrawn: true)
                    .allowsHitTesting(metrics.usesTopBar)
                    .accessibilityHidden(true, isEnabled: !metrics.usesTopBar)
            }
            // 底色不接触摸：它从第一帧起就不透明，刚打开时网格还淡得几乎看不见，争不过它，点卡片就落空了
            .background(Self.background.ignoresSafeArea().allowsHitTesting(false))
            .accessibilityHidden(true, isEnabled: !model.showsOverview)
            // iPad 的边栏排在总览前面，画面一换旁白会先落到边栏上，要划过整个文件列表才到总览
            .onChange(of: overview.isLanded) { _, isLanded in
                if isLanded, metrics.usesTopBar { isTitleFocused = true }
            }
            // 旁白的双指擦除等于「完成」
            .accessibilityAction(.escape) { model.closeTabOverview() }
    }

    /// 宽屏、横屏：标签页数相对整条顶栏居中，右边是新建与完成。
    private var topBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Spacer()
                OverviewNewTabButton(size: .topBar).allowsHitTesting(model.showsOverview)
                // 返回途中也接：点中了就又打开
                OverviewDoneButton(size: .topBar)
            }
            .overlay { OverviewCountTitle(font: .headline).accessibilityFocused($isTitleFocused) }
        }
    }
}

/// 标签页数。两种布局显示出来一样大（审计第二节第 6 条），底栏里的字号要大一档，见 `OverviewControlBar`。
struct OverviewCountTitle: View {
    let font: Font
    @Environment(WindowModel.self) private var model
    var body: some View {
        Text("\(model.tabs.count)个标签页")
            .font(font)
            .monospacedDigit()
            .accessibilityAddTraits(.isHeader)
    }
}

/// 「＋」「✓」两个圆多大。用系统的玻璃按钮，圆是图标那一格加系统的留白（`.regular` 共 14pt，iOS 27.3 模拟器）。
/// 图标那一格要定死：不定的话 `.large` 的圆比边栏的「＋」大一圈，图标反而小一圈（`.extraLarge` 和它一样大）。
enum OverviewButtonSize {
    /// 横屏、iPad 的顶栏：圆 44pt，图标 22pt，和系统工具栏的按钮一模一样。iPad 上它和边栏的「＋」并排看得见
    case topBar
    /// 竖屏手机的胶囊：圆 52pt，图标 26pt。面板收起时整体缩小约 0.85，显示出来和顶栏的一样大。
    /// 再大就嫌挤，外面还套着一层胶囊（作者定，试过 60pt）
    case bottomBar

    /// 胶囊里按钮离边多远，四周一样，圆和胶囊的圆头同心：（胶囊高 80 − 圆 52）÷ 2
    static let bottomBarInset: CGFloat = 14

    var iconSlot: CGFloat { self == .topBar ? 30 : 38 }
    var iconSize: CGFloat { self == .topBar ? 22 : 26 }
}

/// 总览的圆按钮，长按出菜单。选了菜单里的一项要告诉 `pick`。
private struct OverviewMenuButton<Items: View>: View {
    let title: String
    let symbol: String
    let size: OverviewButtonSize
    let action: () -> Void
    @ViewBuilder let items: (_ pick: @escaping () -> Void) -> Items

    /// 菜单收回时系统要把它缩回按钮上，总览已经走了，按钮还停在新页面上半秒。选了一项就换一个新的按钮，菜单没有可缩回的，就地淡掉（iOS 27.3 模拟器）
    @State private var picks = 0

    var body: some View {
        Menu {
            items { picks += 1 }
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: size.iconSize))
                .frame(width: size.iconSlot, height: size.iconSlot)
                // 胶囊里点按区铺到四边：「标签页」的图标比「✓」偏左 16pt，在同一处连点，两个都要点得中
                .contentShape(Rectangle().inset(by: size == .bottomBar ? -(OverviewButtonSize.bottomBarInset + 7) : 0))
        } primaryAction: {
            action()
        }
        .id(picks)
        .menuStyle(.button)
        .buttonBorderShape(.circle)
        .controlSize(.regular)
    }
}

/// 长按列出最近关闭的标签页（照 Safari，作者定）。一个都没有就没有菜单。
struct OverviewNewTabButton: View {
    let size: OverviewButtonSize
    @Environment(WindowModel.self) private var model
    var body: some View {
        OverviewMenuButton(title: "新建标签页", symbol: "plus", size: size) {
            model.newTab()
        } items: { pick in
            if !model.recentlyClosed.isEmpty {
                Section("最近关闭的标签页") { RecentlyClosedTabButtons(onPick: pick) }
            }
        }
        .buttonStyle(.glass)
    }
}

/// 长按可以关掉全部标签页，写明有几个（照 Safari，作者定）。
struct OverviewDoneButton: View {
    let size: OverviewButtonSize
    @Environment(WindowModel.self) private var model
    var body: some View {
        OverviewMenuButton(title: "完成", symbol: "checkmark", size: size) {
            // 同「标签页」：点得很快时总览已经收了，这一下是要再打开
            model.toggleTabOverview()
        } items: { pick in
            if model.hasClosableTab {
                Button(model.closeAllTabsTitle, systemImage: "xmark", role: .destructive) {
                    pick()
                    model.closeAllTabs()
                }
            }
        }
        .buttonStyle(.glassProminent)
        // `Menu` 不接快捷键，Esc 由后面这个看不见的按钮接。正在收的时候它还在，只管收，不能又打开
        .background {
            Button("完成") { model.closeTabOverview() }
                .keyboardShortcut(model.showsOverview ? .cancelAction : nil)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - 卡片网格

private nonisolated enum OverviewSpace {
    case grid
}

private struct TabOverviewGrid: View {
    let metrics: OverviewGridMetrics
    let overview: OverviewTransition

    @Environment(WindowModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var didInitialScroll = false
    @State private var drag: OverviewDrag?

    private var cells: OverviewGridCells {
        OverviewGridCells(columns: metrics.columnCount, columnSpacing: metrics.columnSpacing, rowSpacing: metrics.rowSpacing)
    }

    /// 拖着的那张占住手指底下那一格以后的次序
    private var arrangedTabs: [BrowserTab] {
        guard let drag else { return model.tabs }
        let tabs = Dictionary(model.tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return TabListLogic.placing(drag.tab, at: drag.slot, in: model.tabs.map(\.id)).compactMap { tabs[$0] }
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                TabOverviewGridLayout(cells: cells) {
                    ForEach(arrangedTabs) { tab in
                        TabOverviewCard(
                            tab: tab,
                            picture: model.overviewPicture(of: tab, isDark: colorScheme == .dark),
                            isSelected: tab.id == model.selectedID,
                            // 只剩一个起始页标签时没有可关闭的东西（审计第四节 P3）
                            isClosable: model.tabs.count > 1 || tab.currentPage != .startPage,
                            aspectRatio: metrics.aspectRatio,
                            virtualWidth: metrics.virtualWidth,
                            isLandscape: metrics.isLandscape,
                            overview: overview,
                            drag: drag?.tab == tab.id ? drag : nil,
                            onSelect: { model.closeTabOverview(selecting: tab.id) }
                        )
                        // 被关的那张在原地缩小、淡出，压在滑过来补位的下面（照 Safari，曲线见 `Animation.overviewClose`）
                        .transition(.scale(0.85).combined(with: .opacity))
                    }
                }
                .background {
                    OverviewDragAndDrop(
                        card: card, accepts: { id in model.tabs.contains { $0.id == id } }, moved: move, left: putBack, dropped: land,
                        // 当场换成网格里真正的那一张
                        finished: { drag = nil }
                    )
                }
                // 卡片只记录网格内的位置。滚动时只更新整个网格的窗口坐标。
                .coordinateSpace(.named(OverviewSpace.grid))
                .onGeometryChange(for: CGPoint.self) { proxy in
                    proxy.frame(in: .global).origin
                } action: { overview.cards.gridMoved(to: $0) }
                .padding(.top, metrics.usesTopBar ? 4 : 12)
                // 竖屏手机：最后一行要能滚到底栏上面
                .padding(.bottom, metrics.usesTopBar ? 20 : WindowModel.collapsedFileSheetHeight + 20)
                .padding(.horizontal, metrics.horizontalPadding)
            }
            .scrollBounceBehavior(.always, axes: .vertical)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .onAppear {
                guard !didInitialScroll else { return }
                didInitialScroll = true
                scrollProxy.scrollTo(model.selectedID, anchor: .center)
            }
            .onChange(of: model.tabs.map(\.id)) { _, ids in
                overview.keep(Set(ids))
            }
        }
    }

    /// 手指按着的那张。按在名称上也拿得起来，按在卡片之间的空处不算
    private func card(at point: CGPoint, in size: CGSize) -> OverviewDragCard? {
        let count = model.tabs.count
        guard count > 1, overview.isLanded, let index = cells.index(at: point, count: count, in: size) else { return nil }
        var frame = cells.frame(at: index, count: count, in: size)
        guard frame.contains(point) else { return nil }
        frame.size.height = frame.width / metrics.aspectRatio
        let tab = model.tabs[index], cornerRadius = TabOverviewCard.cornerRadius(isLandscape: metrics.isLandscape)
        let renderer = ImageRenderer(content: OverviewImage(
            picture: model.overviewPicture(of: tab, isDark: colorScheme == .dark), virtualWidth: metrics.virtualWidth
        )
        .overlay(alignment: .topTrailing) { OverviewCloseBadge() }
        .overlay { OverviewCardBorder(isSelected: tab.id == model.selectedID, cornerRadius: cornerRadius) }
        .frame(width: frame.width, height: frame.height)
        .environment(\.colorScheme, colorScheme))
        renderer.scale = displayScale
        return renderer.uiImage.map { OverviewDragCard(tab: tab.id, frame: frame, cornerRadius: cornerRadius, picture: $0) }
    }

    private func move(_ tab: UUID, to point: CGPoint, in size: CGSize) {
        guard let slot = cells.index(at: point, count: model.tabs.count, in: size) else { return }
        let next = OverviewDrag(tab: tab, slot: slot)
        guard drag != next else { return }
        withAnimation(.overviewClose) { drag = next }
    }

    /// 松手：新次序交给模型。画面上早就排成这样了，不用再动，只有名称要淡入。返回缩略图的中心
    private func land(in size: CGSize) -> CGPoint? {
        guard let drag else { return nil }
        model.placeTab(drag.tab, at: drag.slot)
        withAnimation(.overviewClose) { self.drag?.isLanding = true }
        let cell = cells.frame(at: drag.slot, count: model.tabs.count, in: size)
        return CGPoint(x: cell.midX, y: cell.minY + cell.width / metrics.aspectRatio / 2)
    }

    /// 拖到外面去了，或者取消了：空着的那一格回到原来的地方，等抬着的飞回来
    private func putBack() {
        guard let drag, let home = model.tabs.firstIndex(where: { $0.id == drag.tab }) else { return }
        withAnimation(.overviewClose) { self.drag?.slot = home }
    }
}

/// 每张卡片都给标题和副标题各留一行。用实测高度统一行高，拖动让位时各行不会跟着换高。
private nonisolated struct TabOverviewGridLayout: Layout {
    let cells: OverviewGridCells

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let width = proposal.width, width.isFinite, !subviews.isEmpty else { return .zero }
        let item = ProposedViewSize(width: cells.cellWidth(in: width), height: nil)
        let height = subviews.reduce(CGFloat.zero) { max($0, $1.sizeThatFits(item).height) }
        let rows = CGFloat(cells.rows(count: subviews.count))
        return CGSize(width: width, height: rows * height + (rows - 1) * cells.rowSpacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, subview) in subviews.enumerated() {
            let cell = cells.frame(at: index, count: subviews.count, in: bounds.size).offsetBy(dx: bounds.minX, dy: bounds.minY)
            subview.place(at: cell.origin, anchor: .topLeading, proposal: ProposedViewSize(cell.size))
        }
    }
}

/// 长按、拖动时抬起来的只有缩略图：影子照这个轮廓投，带上没有底的名称，名称后面就透出一块灰。
private nonisolated struct TabOverviewLiftShape: Shape {
    let aspectRatio: CGFloat
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let height = min(rect.height, rect.width / max(aspectRatio, 0.01))
        return Path(
            roundedRect: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height), cornerRadius: cornerRadius, style: .continuous
        )
    }
}

/// 卡片缩略图的边框。深色下页面和总览都是黑底，全靠这一圈细边分开。
struct OverviewCardBorder: View {
    let isSelected: Bool
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(
            isSelected ? Color.accentColor.opacity(0.95) : Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.08),
            lineWidth: isSelected ? 2 : 0.6
        )
    }
}

/// 卡片右上角的「×」，点按区 44pt。大小、位置、颜色照 Safari（iOS 27.3 模拟器截图逐像素量的，手机、iPad、横竖屏都一样）。
struct OverviewCloseBadge: View {
    var body: some View {
        Image(systemName: "xmark")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            // 圆底是平的，不是材质，要另外说一声，叉才会带一点底下页面的颜色
            .environment(\.backgroundMaterial, .regular)
            .frame(width: 22, height: 22)
            .background(Color(.secondarySystemBackground).opacity(0.85), in: Circle())
            .padding(4)
            .frame(width: 44, height: 44, alignment: .topTrailing)
            .contentShape(Rectangle())
    }
}

/// 一张卡片：缩略图（右上角关闭按钮）加两行字。
struct TabOverviewCard: View {
    let tab: BrowserTab
    let picture: OverviewPicture
    let isSelected: Bool
    let isClosable: Bool
    let aspectRatio: CGFloat
    let virtualWidth: CGFloat
    let isLandscape: Bool
    let overview: OverviewTransition
    /// 这一张正拖在手指底下，格子空着；松手后名称先出来，缩略图等它落稳
    let drag: OverviewDrag?
    let onSelect: () -> Void

    @Environment(WindowModel.self) private var model

    static func cornerRadius(isLandscape: Bool) -> CGFloat {
        isLandscape ? 16 : 22
    }

    private var spacing: CGFloat { isLandscape ? 6 : 8 }

    private func close() { model.closeTab(tab.id) }

    var body: some View {
        let cornerRadius = Self.cornerRadius(isLandscape: isLandscape)
        let liftShape = TabOverviewLiftShape(aspectRatio: aspectRatio, cornerRadius: cornerRadius)
        // 名称画在长按菜单的外面，长按时留在原地（照 Safari）。里面留着它的空位，按在名称上也出菜单
        ZStack(alignment: .top) {
            VStack(spacing: spacing) {
                thumbnail(cornerRadius: cornerRadius)
                    .opacity(drag == nil ? 1 : 0)
                    // 抬着的画面就是它，当场换，不淡
                    .animation(nil, value: drag == nil)
                caption.hidden()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onSelect)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .contentShape(.contextMenuPreview, liftShape)
            .contextMenu { menu }

            VStack(spacing: spacing) {
                Color.clear.aspectRatio(aspectRatio, contentMode: .fit)
                caption
                    .opacity(drag == nil || drag?.isLanding == true ? 1 : 0)
            }
            .allowsHitTesting(false)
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
            // 旁白没法拖着找格子
            if model.tabs.first?.id != tab.id { Button("向前移动") { move(by: -1) } }
            if model.tabs.last?.id != tab.id { Button("向后移动") { move(by: 1) } }
        }
    }

    private func move(by offset: Int) {
        guard let index = model.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        withAnimation(.overviewClose) { model.placeTab(tab.id, at: index + offset) }
    }

    private func thumbnail(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return ZStack(alignment: .topTrailing) {
            OverviewImage(picture: picture, virtualWidth: virtualWidth)
                // 滑过去补位的途中读出了正文，换上来的字要跟着卡片走，不能先到终点等着
                .geometryGroup()
                .aspectRatio(aspectRatio, contentMode: .fit)
                .clipShape(shape)
                .background {
                    // 只有圆角底板投影，截图和文字不再各自投影。
                    shape.fill(Color(.systemBackground))
                        .overviewCardShadow(isSelected: isSelected)
                }
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named(OverviewSpace.grid))
                } action: { frame in
                    overview.cards.moved(tab.id, to: frame)
                }
                // 页面还没落进来时先空着
                .overviewSlot(overview, of: tab.id)
                .contentShape(shape)
                .onTapGesture(perform: onSelect)

            if isClosable {
                // 透明的只是里面的图案：页面还没落进来时，飞着的那一张上已经画出「×」了，点得到
                Button(action: close) {
                    OverviewCloseBadge().overviewSlot(overview, of: tab.id).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }
        }
        // 框画在「×」上面：「×」贴着角，压在上面会把选中的蓝框盖掉一截
        .overlay {
            OverviewCardBorder(isSelected: isSelected, cornerRadius: cornerRadius).overviewSlot(overview, of: tab.id).allowsHitTesting(false)
        }
    }

    /// 名称和所在文件夹。起始页没有第二行，也给它留着，每张卡片一样高。
    private var caption: some View {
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
            Text(model.subtitle(of: tab) ?? " ")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
    }

    /// 长按菜单：拷贝路径、复制标签页，再是两个红色的关闭项（作者定，2026-12-09）。
    /// 顶上写着名称：第一排的卡片抬起来时被系统往下挪，会把留在原地的名称盖住。
    @ViewBuilder
    private var menu: some View {
        Section(model.title(of: tab)) {
            if let doc = tab.documentPath {
                Button("拷贝路径", systemImage: "link") {
                    UIPasteboard.general.string = model.copyablePath(of: doc)
                }
            }
            if !tab.currentPage.isSettings {
                Button("复制标签页", systemImage: "plus.square.on.square") {
                    withAnimation(.snappy(duration: 0.25)) {
                        model.duplicateTab(tab.id)
                    }
                }
            }
        }
        Section {
            if isClosable {
                Button("关闭标签页", systemImage: "xmark", role: .destructive, action: close)
            }
            if model.tabs.count > 1 {
                Button("关闭其他标签页", systemImage: "xmark.square", role: .destructive) {
                    model.closeOtherTabs(except: tab.id)
                }
            }
        }
    }
}

struct TabThumbnailPreview: View {
    let content: OverviewPicture.Content
    let virtualWidth: CGFloat

    var body: some View {
        GeometryReader { geometry in
            let scale = geometry.size.width / max(virtualWidth, 1)
            thumbnailContent
                .frame(width: virtualWidth, height: geometry.size.height / max(scale, 0.01), alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var thumbnailContent: some View {
        switch content {
        case .shot: EmptyView()
        case .startPage(let recent):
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
                if !recent.isEmpty {
                    Text("最近项目").font(.title3.bold())
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(recent, id: \.self) { path in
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

        case .text(let text, let isEditing):
            document {
                Text(text)
                    .font(isEditing ? .body : .callout)
                    .foregroundStyle(.primary)
            }
        case .name(let name, let symbol):
            document {
                Image(systemName: symbol)
                    .font(.system(size: 44))
                    .foregroundStyle(.tertiary)
                Text(name)
                    .font(.title3.bold())
            }
        }
    }

    private func document(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(.leading, 20)
            .padding(.trailing, 56)
            .padding(.top, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
