// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// Safari 式标签页总览（不含标签页分组，docs/safari-tabs.md）：
//   · 垫在详情列里、页面下面，进出的过渡见 TabOverviewTransition.swift；
//   · 自定义 Layout 一次排好全部卡片，交给 SwiftUI 的 .reorderable() 处理让位和落位。
//     用 LazyVGrid 从前往后拖，松手时卡片会短暂消失（iOS 27.2 模拟器，见 ADR-006）。
//     长按预览保留名称和文件夹，拖动时只抬起圆角缩略图；
//   · 横屏、iPad 的卡片和内容区一个比例，整页等比缩小，不裁正文；竖屏手机固定 0.74，裁掉底部；
//   · 卡片只放纯内容区截图或轻量矢量预览，不出现顶栏、底栏套娃；
//   · 竖屏手机的「＋」「✓」在常驻面板的胶囊里（BottomActionBar.swift 的 OverviewControlBar），其余在这一层的顶栏里；
//   · 没有搜索（作者定，2026-12-09）。

import MarkdownCore
import SwiftUI
import UIKit

/// 缩略图，和过渡时盖在页面上的那一张共用。
/// 截图和卡片一样宽、贴着顶（照 Safari）：比卡片长的裁掉下面，比卡片短的（转屏前拍的横屏截图）用页面底色补齐。
/// 没有合用的截图时用矢量预览（`TabThumbnailPreview`）。
struct OverviewImage: View {
    let tab: BrowserTab
    let virtualWidth: CGFloat
    @Environment(WindowModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        model.pageBackground(of: tab)
            .overlay(alignment: .top) {
                if let shot = model.thumbnail(of: tab, isDark: colorScheme == .dark) {
                    Image(uiImage: shot.image)
                        .resizable()
                        .scaledToFit()
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    TabThumbnailPreview(tab: tab, virtualWidth: virtualWidth)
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

private struct OverviewButtonLabel: View {
    let title: String
    let symbol: String
    let size: OverviewButtonSize

    var body: some View {
        Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .font(.system(size: size.iconSize))
            .frame(width: size.iconSlot, height: size.iconSlot)
            // 胶囊里点按区铺到四边：「标签页」的图标比「✓」偏左 16pt，在同一处连点，两个都要点得中
            .contentShape(Rectangle().inset(by: size == .bottomBar ? -(OverviewButtonSize.bottomBarInset + 7) : 0))
    }
}

struct OverviewNewTabButton: View {
    let size: OverviewButtonSize
    @Environment(WindowModel.self) private var model
    var body: some View {
        Button {
            model.newTab()
        } label: {
            OverviewButtonLabel(title: "新建标签页", symbol: "plus", size: size)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.regular)
    }
}

struct OverviewDoneButton: View {
    let size: OverviewButtonSize
    @Environment(WindowModel.self) private var model
    var body: some View {
        Button(role: .confirm) {
            // 同「标签页」：点得很快时总览已经收了，这一下是要再打开
            model.toggleTabOverview()
        } label: {
            OverviewButtonLabel(title: "完成", symbol: "checkmark", size: size)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .controlSize(.regular)
        // 正在收的时候按钮还在，Esc 只管收，不能又打开
        .keyboardShortcut(model.showsOverview ? .cancelAction : nil)
    }
}

// MARK: - 卡片网格（自定义非 Lazy Layout + iOS 27 .reorderable）

private nonisolated enum OverviewSpace {
    case grid, card
}

private struct TabOverviewGrid: View {
    let metrics: OverviewGridMetrics
    let overview: OverviewTransition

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
                            overview: overview,
                            onSelect: { model.closeTabOverview(selecting: tab.id) }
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

/// 长按轮廓分开包住缩略图和文字，避免给两者之间的透明部分投影。拖动只用缩略图。
private nonisolated struct TabOverviewPreviewShape: Shape {
    let aspectRatio: CGFloat
    let cornerRadius: CGFloat
    var caption: CGRect = .zero

    func path(in rect: CGRect) -> Path {
        let thumbHeight = min(rect.height, rect.width / max(aspectRatio, 0.01))
        let thumbRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: thumbHeight)
        var path = Path(roundedRect: thumbRect, cornerRadius: cornerRadius, style: .continuous)
        if !caption.isEmpty {
            let label = caption.offsetBy(dx: rect.minX, dy: rect.minY).insetBy(dx: -4, dy: -2)
            if rect.intersects(label) {
                path.addRoundedRect(in: label.intersection(rect), cornerSize: CGSize(width: 6, height: 6))
            }
        }
        return path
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
    let aspectRatio: CGFloat
    let virtualWidth: CGFloat
    let isLandscape: Bool
    let overview: OverviewTransition
    let onSelect: () -> Void

    @Environment(WindowModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    @State private var captionFrame: CGRect = .zero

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
        let dragShape = TabOverviewPreviewShape(aspectRatio: aspectRatio, cornerRadius: cornerRadius)

        VStack(spacing: isLandscape ? 6 : 8) {
            ZStack(alignment: .topTrailing) {
                OverviewImage(tab: tab, virtualWidth: virtualWidth)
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

            let subtitle = model.subtitle(of: tab)
            // 只量可见的文字，起始页为第二行预留的空白不进入长按预览。
            VStack(spacing: 2) {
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
                    if let sub = subtitle {
                        Text(sub)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named(OverviewSpace.card))
                } action: { frame in
                    captionFrame = frame
                }
                if subtitle == nil {
                    Text(" ").font(.caption2).hidden()
                }
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .coordinateSpace(.named(OverviewSpace.card))
        .contentShape(.contextMenuPreview, TabOverviewPreviewShape(
            aspectRatio: aspectRatio, cornerRadius: cornerRadius, caption: captionFrame
        ))
        .contentShape(.dragPreview, dragShape)
        // 长按菜单：拷贝路径、复制标签页，再是两个红色的关闭项（作者定，2026-12-09）
        .contextMenu {
            Section {
                if let doc = tab.documentPath {
                    Button("拷贝路径", systemImage: "link") {
                        UIPasteboard.general.string = model.copyablePath(of: doc)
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

        case .document(let path), .preview(let path), .splitPreview(let path):
            // 只用已打开文稿内存里的文字；没打开的不去读盘，只显示名称
            let snippet = model.existingSession(for: tab).map { String($0.currentText.prefix(1200)) }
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
