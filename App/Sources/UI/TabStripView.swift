// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 宽屏、横屏的标签条，照iPad上的Safari（docs/safari-tabs.md「宽屏与横屏布局」）。
// 尺寸、颜色、字号和曲线是对着它的截图、录屏逐像素、逐帧量出来的（iOS 27.3模拟器）。
//   · 轨道是平的实色，选中的一格是可交互的玻璃胶囊，按下去连字一起鼓起来；
//   · 开、关标签页时，每一格的胶囊、图标、字、「×」按这一格此刻的宽度一起排（TabStripCell），不各自飞向终点；
//   · 选中当场换过去，不滑动、不淡化。关掉的那一格留在原处，被两边让过来的收窄、盖掉。

import MarkdownCore
import SwiftUI

struct TabStripView: View {
    @Environment(WindowModel.self) private var model
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// 上一次排好时有几个标签页
    @State private var settledCount = 0
    /// 最后按下去的是哪一格
    @State private var lastPressed: UUID?

    var body: some View {
        let tabs = model.tabs
        let style = TabStripStyle(
            isCompact: verticalSizeClass == .compact, isDark: colorScheme == .dark, isHighContrast: contrast == .increased,
            page: model.pageBackground(of: model.currentTab)
        )

        GeometryReader { geometry in
            let available = max(0, geometry.size.width)
            let isGrowing = tabs.count > settledCount

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: TabStripStyle.gap) {
                        // 直接遍历[BrowserTab]，reorderContainer按元素类型认条目；用非惰性的HStack，往后拖松手时才不闪
                        ForEach(tabs) { TabStripItem(tab: $0, row: tabs, rowWidth: available, lastPressed: $lastPressed) }
                            .reorderable()
                            // 要写在.reorderable()外面，写在每一格上不起作用
                            .transition(TabStripTransition())
                    }
                    .transaction { if let animation = $0.tabAnimation { $0.animation = animation } }
                    .padding(.horizontal, TabStripStyle.inset)
                    .frame(minWidth: available, alignment: .leading)
                    .reorderContainer(for: BrowserTab.self, isEnabled: tabs.count > 1) { difference in
                        let target: UUID? = switch difference.destination.position {
                        case .before(let id): id
                        case .end: nil
                        }
                        model.reorderTabs(sources: difference.sources, before: target)
                    }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .scrollClipDisabled()
                // 点按区比轨道高，上下伸出去的不占版面
                .frame(width: available, height: TabStripStyle.touchHeight)
                .frame(height: style.barHeight)
                .background(TabTrack(shape: Capsule()))
                .clipShape(Capsule())
                // 增删标签页时换成标签条自己的曲线。模型里写的那一条是给页面换页用的，不动它；没带动画的（侧滑返回）照样不带。
                // 多出一格时，内容的宽度当场到位，只有里面的格子走动画：宽度跟着慢慢长的话，还不让滚到行尾新开的那一格
                .transaction(value: Set(tabs.map(\.id))) { transaction in
                    transaction.tabAnimation = transaction.animation.map { _ in .tabStrip }
                    transaction.animation = isGrowing ? nil : transaction.tabAnimation
                }
                .onChange(of: tabs.count, initial: true) { settledCount = $1 }
                // 选中的滚到中间。内容或窗口变宽、变窄以后再对一次
                .onChange(of: model.selectedID, initial: true) { old, new in
                    withAnimation(old == new ? nil : .tabStrip) { proxy.scrollTo(new, anchor: .center) }
                }
                .onScrollGeometryChange(for: [CGFloat].self) { [$0.containerSize.width, $0.contentSize.width] } action: { old, new in
                    withAnimation(old[0] == new[0] ? .tabStrip : nil) { proxy.scrollTo(model.selectedID, anchor: .center) }
                }
            }
        }
        .frame(height: style.barHeight)
        // 与WideTopBar的.padding(.horizontal, 14)左右对齐
        .padding(.horizontal, 14)
        // 先合成一整块再淡（这里、顶栏收起、整条收走）：一层层各淡各的话，每一格的底和轨道叠出一块深的
        .compositingGroup()
        .opacity(appearsActive ? 1.0 : 0.65)
        .environment(\.tabStrip, style)
    }
}

// MARK: - 尺寸、颜色和曲线

private struct TabStripStyle {
    /// 横屏手机，矮一档
    let isCompact: Bool
    let isDark: Bool
    /// 系统开着「增强对比度」
    var isHighContrast = false
    /// 当前页的底色
    let page: Color

    /// 标签最窄的宽度：再多就不压缩，改为横向滚动。
    static let minimumTabWidth: CGFloat = 148
    /// 选中的胶囊离轨道边2pt，两层圆角同心
    static let inset: CGFloat = 2
    /// 两格之间的缝，1pt的分割线画在正中
    static let gap: CGFloat = 3
    static let touchHeight: CGFloat = 44

    var barHeight: CGFloat { isCompact ? 32 : 36 }
    var font: Font { .system(size: isCompact ? 12 : 13, weight: .medium) }
    var closeFont: Font { .system(size: isCompact ? 12.5 : 13.5, weight: .medium) }

    /// 轨道是页面底色压深（深色时提亮）一层，不透明：顶栏悬在正文上面，透得过去的话字叠着字。「增强对比度」时再多压一点，同Safari。
    var track: Color {
        let amount = isHighContrast ? (isDark ? 0.18 : 0.15) : (isDark ? 0.12 : 0.09)
        return page.mix(with: .primary, by: amount, in: .device)
    }
    var pressed: Color { track.mix(with: .primary, by: isDark ? 0.06 : 0.09, in: .device) }
    /// 按住的灰底外圈的浅边，深色时没有
    var pressedEdge: Color { .white.opacity(isDark ? 0 : 0.28) }
    /// 不透明：两边的格子各画一条，叠在同一处不会变深
    var divider: Color { track.mix(with: Color(.systemGray), by: isDark ? 0.52 : 0.43, in: .device) }
    /// Safari的胶囊取的是整条栏底下的背景，这里取到的是灰的轨道，着一点色补回来。
    var glass: Glass { .regular.tint(isDark ? .black.opacity(0.2) : .white.opacity(0.25)).interactive() }

    func tabWidth(count: Int, in width: CGFloat) -> CGFloat {
        let count = CGFloat(max(count, 1))
        return max(Self.minimumTabWidth, (width - Self.inset * 2 - Self.gap * (count - 1)) / count)
    }

    func tabShape(leadingMargin: CGFloat = 0) -> TabCapsule {
        TabCapsule(height: barHeight - Self.inset * 2, leadingMargin: leadingMargin)
    }
}

/// 画在一格正中的胶囊。格子有44pt高，好点。
private nonisolated struct TabCapsule: Shape {
    let height: CGFloat
    let leadingMargin: CGFloat

    func path(in rect: CGRect) -> Path {
        Capsule().path(in: CGRect(x: rect.minX + leadingMargin, y: rect.midY - height / 2, width: max(0, rect.width - leadingMargin), height: height))
    }
}

private extension Animation {
    /// 开、关标签页：让位、收窄、淡入淡出都走这一条。量Safari得到响应0.345秒、阻尼比1.0。
    static let tabStrip = Animation.smooth(duration: 0.35)
}

private extension Transaction {
    /// 正在增删标签页时，格子让位的那条曲线；其余时候为nil。
    @Entry var tabAnimation: Animation?
}

private extension EnvironmentValues {
    /// 走环境值，不当参数传：关掉的那一格不再更新参数，页面底色跟着换了，它也要跟着变
    @Entry var tabStrip = TabStripStyle(isCompact: false, isDark: false, page: .clear)
    /// 这一格收走了多少：平时0，关掉以后走到1
    @Entry var tabLeaving: CGFloat = 0
}

// MARK: - 一格

/// 轨道的底色。轨道自己一块，每一格再垫一块：平时看不出来，长按、拖动时系统把这一格抬起来，没有底的话影子会从字后面透上来。
/// 换页时底色跟着变，两处都走这一条曲线，不跟着外面的：各走各的，中途颜色对不上，会露出一格一格的轮廓。
private struct TabTrack<S: Shape>: View {
    let shape: S
    @Environment(WindowModel.self) private var model
    @Environment(\.tabStrip) private var style

    var body: some View {
        // 盯着当前页，不盯颜色：跟着深浅色变的颜色每次都是新建的，两次的不相等
        shape.fill(style.track).animation(.easeInOut(duration: 0.2), value: model.currentPage)
    }
}

/// 新开的一格在停稳的位置原地淡入；关掉的边淡边收窄。
private struct TabStripTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .environment(\.tabLeaving, phase == .didDisappear ? 1 : 0)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}

/// 标签条的一格：点按、长按菜单、旁白，关掉时怎么收走。
private struct TabStripItem: View {
    let tab: BrowserTab
    /// 排这一格时的全部标签页，和这一行有多宽。关掉的那一格不再更新，这里留着的是关掉以前的。
    let row: [BrowserTab]
    let rowWidth: CGFloat
    @Binding var lastPressed: UUID?

    @Environment(WindowModel.self) private var model
    @Environment(\.tabStrip) private var style
    @Environment(\.tabLeaving) private var leaving

    private var index: Int { row.firstIndex { $0.id == tab.id } ?? 0 }
    private var width: CGFloat { style.tabWidth(count: row.count, in: rowWidth) }
    /// 直接问模型，不当参数传：选中一交给别人，关掉的那一格当场就没有胶囊和「×」
    private var isSelected: Bool { tab.id == model.selectedID }
    private var isClosable: Bool {
        model.tabs.count > 1 || tab.currentPage != .startPage
    }

    var body: some View {
        let before = index > 0 ? row[index - 1].id : nil, after = index + 1 < row.count ? row[index + 1].id : nil

        TabStripCell(
            width: width, position: CGFloat(index), index: index, title: model.title(of: tab), symbol: model.kind(of: tab).symbol,
            isSelected: isSelected, showsCloseButton: isSelected && isClosable,
            // 后面的一格总画在前面的上面：左边选中的那一格按下去会鼓过来，让开3pt。自己被按住、抬起来时要铺满
            baseMargin: before == model.selectedID && lastPressed != tab.id ? 3 : 0,
            // 分割线只画在两个没选中的之间。左右两格各画一条，按住一格时系统把它整个抬起来，旁边那条还在（同Safari）
            dividers: isSelected ? [] : [before, after].map { $0 != nil && $0 != model.selectedID },
            press: { lastPressed = tab.id }, select: { model.selectTab(tab.id) }, close: { model.closeTab(tab.id) }
        )
        .frame(width: width, height: TabStripStyle.touchHeight, alignment: .leading)
        // 整格一起挪。途中换上来的（接替的那一格的玻璃和「×」）也落在此刻的位置，不直接出现在终点
        .geometryGroup()
        .clipShape(TabLeavingClip(progress: leaving, point: leaving > 0 ? meetingPoint : 0))
        .contentShape([.contextMenuPreview, .dragPreview], style.tabShape())
        // 长按菜单：只有「关闭标签页」「关闭其他标签页」（作者定，2026-12-09）
        .contextMenu {
            if isClosable {
                Button("关闭标签页", systemImage: "xmark", role: .destructive) {
                    model.closeTab(tab.id)
                }
            }
            if model.tabs.count > 1 {
                Button("关闭其他标签页", systemImage: "xmark", role: .destructive) {
                    model.closeOtherTabs(except: tab.id)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.title(of: tab))
        .accessibilityValue(model.kind(of: tab).label)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction(.default) {
            model.selectTab(tab.id)
        }
        .accessibilityActions {
            if isClosable {
                Button("关闭标签页") {
                    model.closeTab(tab.id)
                }
            }
        }
    }

    /// 关掉以后，左右两边的在哪儿碰头，从这一格原来的左边算起。按剩下的标签页算，一次关几个也对。
    private var meetingPoint: CGFloat {
        let remaining = Set(model.tabs.map(\.id))
        let before = row.prefix(index).count { remaining.contains($0.id) }
        let widthAfter = style.tabWidth(count: remaining.count, in: rowWidth)
        return CGFloat(before) * (widthAfter + TabStripStyle.gap) - CGFloat(index) * (width + TabStripStyle.gap) - TabStripStyle.gap / 2
    }
}

/// 关掉的一格留在原处，看得见的部分从两边往`point`收。和邻居让过来走的是同一条曲线，边缘正好对得上。
private nonisolated struct TabLeavingClip: Shape {
    var progress: CGFloat
    let point: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        // 平时不裁：按下去鼓起来的玻璃、胶囊的影子都画在格子外面
        guard progress > 0 else { return Path(rect.insetBy(dx: -100, dy: -100)) }
        let left = point * progress, right = rect.width + (point - rect.width) * progress
        return Path(CGRect(x: rect.minX + left, y: rect.minY, width: max(0, right - left), height: rect.height))
    }
}

/// 一格的画面。开、关标签页时每一帧都按此刻的`width`排：只写`.geometryGroup()`带得动位置，带不动宽度，
/// 新换上来的玻璃和字会照停稳的宽度排，和旧的错开。
private struct TabStripCell: View, Animatable {
    var width: CGFloat
    /// 此刻走到第几格，挪位的途中是小数；`index`是要去的那一格
    var position: CGFloat
    let index: Int
    let title: String
    let symbol: String
    let isSelected: Bool
    let showsCloseButton: Bool
    /// 垫底的一块左边让开多少
    let baseMargin: CGFloat
    /// 左边、右边画不画分割线
    let dividers: [Bool]
    let press: () -> Void
    let select: () -> Void
    let close: () -> Void

    @Environment(\.tabStrip) private var style
    @Environment(\.tabLeaving) private var leaving

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(width, position) }
        set { (width, position) = (newValue.first, newValue.second) }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Button(action: select) {
                // 选没选中都这样排，切换时字不挪：放得下就居中，放不下时左边留出「×」的位置
                HStack(spacing: 0) {
                    Spacer(minLength: 32)
                    HStack(spacing: 8) {
                        Image(systemName: symbol).frame(width: 16)
                        Text(title).lineLimit(1)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 12)
                }
                .font(style.font)
                .foregroundStyle(Color.primary)
                .frame(maxHeight: .infinity)
            }
            .buttonStyle(TabPressStyle(isSelected: isSelected, press: press))

            Button(action: close) {
                Image(systemName: "xmark.circle.fill")
                    .font(style.closeFont)
                    .foregroundStyle(Color.primary)
                    .frame(width: 32)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(showsCloseButton ? 1 : 0)
            .allowsHitTesting(showsCloseButton)
            // 切换时旧的先淡出，新的再淡入；新开标签页时旧的慢一点淡出。关标签页时当场就在接替的那一格上
            .transaction(value: showsCloseButton) { transaction in
                let isRowChanging = transaction.tabAnimation != nil
                transaction.animation = showsCloseButton ? (isRowChanging ? nil : .easeOut(duration: 0.2).delay(0.1))
                    : leaving > 0 ? nil : .easeOut(duration: isRowChanging ? 0.2 : 0.1)
            }
        }
        .frame(width: width)
        // 菜单挂在玻璃外面（TabStripItem），抬起来的才是整枚胶囊
        .glassEffect(isSelected ? style.glass : .identity, in: style.tabShape())
        .transaction(value: isSelected) { $0.animation = nil }
        .background {
            // 挪位的途中先撤掉，不然右边那一格的会盖住刚插进来的胶囊
            TabTrack(shape: style.tabShape(leadingMargin: baseMargin))
                .opacity(position == CGFloat(index) ? 1 : 0)
                .transaction { $0.animation = nil }
        }
        .overlay(alignment: .leading) { divider(isShown: dividers.first == true).offset(x: -(TabStripStyle.gap + 1) / 2) }
        .overlay(alignment: .trailing) { divider(isShown: dividers.last == true).offset(x: (TabStripStyle.gap + 1) / 2) }
    }

    private func divider(isShown: Bool) -> some View {
        Rectangle()
            .fill(style.divider)
            .frame(width: 1, height: style.barHeight * 0.75)
            .opacity(isShown ? 1 : 0)
            .transaction(value: isShown) { if $0.tabAnimation != nil { $0.animation = nil } }
    }
}

/// 按住没选中的一格，垫一块深一点的胶囊，外圈有一道细的浅边。选中的那一格有玻璃自己的响应。
private struct TabPressStyle: ButtonStyle {
    let isSelected: Bool
    let press: () -> Void
    @Environment(\.tabStrip) private var style
    @Environment(\.displayScale) private var displayScale

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                // 松手选中了就整块拿掉。只变透明的话，点得快时正在淡入的那条动画还会走完，白胶囊上蒙一层灰
                if !isSelected {
                    Capsule().fill(style.pressed).strokeBorder(style.pressedEdge, lineWidth: 1 / displayScale)
                        .frame(height: style.barHeight - TabStripStyle.inset * 2)
                        .opacity(configuration.isPressed ? 1 : 0)
                        .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                }
            }
            .contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { if $1 { press() } }
    }
}
