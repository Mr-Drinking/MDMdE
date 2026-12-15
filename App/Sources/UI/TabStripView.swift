// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 宽屏、横屏的 Safari 式标签栏（docs/safari-tabs.md，纯 SwiftUI + 原生 Liquid Glass）。
//   · 外框用静态玻璃（.glassEffect(.regular, in: Capsule())），按下时不整条回弹（对照 Safari 单独标签栏）；
//   · 选中态白色胶囊与外框圆角同心，切换时原地交叉淡化，不滑槽（对照 Safari 60fps 实测）；
//   · 非惰性 HStack 配合 .reorderable() 与 .reorderContainer(for: BrowserTab.self) 处理拖拽让位与落位；
//   · 关闭按钮放在 overlay 里保留 44×44pt 点按区，不撑高 32/36pt 外框与选中胶囊；
//   · 标签少时等宽铺满，每个窄到 148pt 后不再压缩，改为横向滚动；
//   · 分割线只画在两个未选中的标签之间，选中标签两侧和最后一个后面不画。

import MarkdownCore
import SwiftUI

struct TabStripView: View {
    @Environment(WindowModel.self) private var model
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// 标签最窄的宽度：再多就不压缩，改为横向滚动。
    private static let minimumItemWidth: CGFloat = 148
    /// 选中胶囊与外面玻璃之间留的缝，两层圆角同心。
    private static let inset: CGFloat = 2

    private var barHeight: CGFloat {
        verticalSizeClass == .compact ? 32 : 36
    }

    var body: some View {
        let tabs = model.tabs
        let segmentHeight = barHeight - Self.inset * 2
        let nextTabByID = Dictionary(
            zip(tabs, tabs.dropFirst()).map { ($0.id, $1) },
            uniquingKeysWith: { first, _ in first }
        )

        GeometryReader { geometry in
            let available = max(0, geometry.size.width)
            let innerWidth = max(0, available - Self.inset * 2)
            let count = CGFloat(max(tabs.count, 1))
            let equalWidth = innerWidth / count
            let itemWidth = equalWidth >= Self.minimumItemWidth ? equalWidth : min(Self.minimumItemWidth, max(innerWidth, Self.minimumItemWidth))

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        // 直接遍历 [BrowserTab]，reorderContainer 按元素类型认条目；非惰性 HStack 前向拖拽不会闪烁。
                        ForEach(tabs) { tab in
                            let isSelected = tab.id == model.selectedID
                            let nextTab = nextTabByID[tab.id]
                            let nextIsSelected = nextTab?.id == model.selectedID
                            let showsDivider = nextTab != nil && !isSelected && !nextIsSelected

                            TabStripSegment(
                                tab: tab,
                                isSelected: isSelected,
                                showsDivider: showsDivider,
                                compact: verticalSizeClass == .compact,
                                width: itemWidth,
                                height: segmentHeight
                            )
                        }
                        .reorderable()
                    }
                    .padding(Self.inset)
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
                .frame(width: available, height: barHeight)
                .clipShape(Capsule())
                .glassEffect(.regular, in: Capsule())
                .onAppear {
                    proxy.scrollTo(model.selectedID, anchor: .center)
                }
                .onChange(of: model.selectedID) { _, selected in
                    DispatchQueue.main.async {
                        withAnimation(.snappy(duration: 0.22)) {
                            proxy.scrollTo(selected, anchor: .center)
                        }
                    }
                }
                .onChange(of: tabs.count) { _, _ in
                    DispatchQueue.main.async {
                        withAnimation(.snappy(duration: 0.22)) {
                            proxy.scrollTo(model.selectedID, anchor: .center)
                        }
                    }
                }
                .onChange(of: available) { _, _ in
                    DispatchQueue.main.async {
                        proxy.scrollTo(model.selectedID, anchor: .center)
                    }
                }
            }
        }
        .frame(height: barHeight)
        // 与 WideTopBar 的 .padding(.horizontal, 14) 左右对齐
        .padding(.horizontal, 14)
        .opacity(appearsActive ? 1.0 : 0.65)
    }
}

/// 标签栏的一格：图标和标题居中；选中时铺一块白色胶囊，左边有关闭按钮；右边是分割线。
private struct TabStripSegment: View {
    let tab: BrowserTab
    let isSelected: Bool
    let showsDivider: Bool
    let compact: Bool
    let width: CGFloat
    let height: CGFloat

    @Environment(WindowModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    private var isClosable: Bool {
        model.tabs.count > 1 || tab.currentPage != .startPage
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let showsCloseButton = isSelected && isClosable

        ZStack {
            // 透明占位保证整格可靠命中轻点、长按与拖动
            Capsule().fill(Color.primary.opacity(0.001))

            if isSelected {
                Capsule()
                    .fill(isDark ? Color.white.opacity(0.20) : Color(.systemBackground).opacity(0.92))
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.06),
                                lineWidth: 0.5
                            )
                    }
                    .shadow(color: .black.opacity(isDark ? 0.18 : 0.08), radius: 2, y: 0.5)
            }

            HStack(spacing: 5) {
                Image(systemName: model.kind(of: tab).symbol)
                    .font(.system(size: compact ? 11 : 12, weight: .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                Text(model.title(of: tab))
                    .font(.system(size: compact ? 12.5 : 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            // 选中且可关闭时给左边的关闭按钮让出完整 32pt 空间，避免重叠或偏心
            .padding(.horizontal, showsCloseButton ? 32 : 10)
        }
        .frame(width: width, height: height)
        .animation(.easeInOut(duration: 0.18), value: isSelected)
        .contentShape(Capsule())
        // 用 onTapGesture 而非 Button / simultaneousGesture，避免截断 .reorderable() 拖拽与 .contextMenu 长按
        .onTapGesture {
            model.selectTab(tab.id)
        }
        // 关闭按钮严格收在本格 [0, 32] 左侧内，不越界侵入前一个标签也不盖住自身图标
        .overlay(alignment: .leading) {
            if showsCloseButton {
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        model.closeTab(tab.id)
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: compact ? 10 : 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .trailing) {
            if showsDivider {
                Rectangle()
                    .fill(Color(.separator))
                    .frame(width: 1 / max(displayScale, 1), height: compact ? 14 : 16)
            }
        }
        .contentShape([.contextMenuPreview, .dragPreview], Capsule())
        // 长按菜单：只有「关闭标签页」「关闭其他标签页」（作者定，2026-12-09）
        .contextMenu {
            if isClosable {
                Button("关闭标签页", systemImage: "xmark", role: .destructive) {
                    withAnimation(.snappy(duration: 0.22)) {
                        model.closeTab(tab.id)
                    }
                }
            }
            if model.tabs.count > 1 {
                Button("关闭其他标签页", systemImage: "xmark.square", role: .destructive) {
                    withAnimation(.snappy(duration: 0.22)) {
                        model.closeOtherTabs(except: tab.id)
                    }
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
                    withAnimation(.snappy(duration: 0.22)) {
                        model.closeTab(tab.id)
                    }
                }
            }
        }
    }
}
