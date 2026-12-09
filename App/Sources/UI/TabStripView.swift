// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 宽屏 / 横屏液态玻璃标签条（docs/safari-tabs.md，纯 SwiftUI + Liquid Glass + matchedGeometryEffect + .reorderable()）。

import MarkdownCore
import SwiftUI

struct TabStripView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @Namespace private var stripNamespace

    private var barHeight: CGFloat {
        verticalSizeClass == .compact ? 32 : 36
    }

    var body: some View {
        let segmentHeight = barHeight - 4

        GeometryReader { geometry in
            let tabs = model.tabs
            let count = max(tabs.count, 1)
            // ForEach 必须直接遍历 [BrowserTab]：reorderContainer(for: BrowserTab.self) 按元素类型认条目，
            // 遍历 enumerated() 出来的元组时拖动重排不起作用（docs/audit-v0.1.3.md 第十节）。下标另查。
            let indexByID = Dictionary(
                tabs.enumerated().map { pair in (pair.element.id, pair.offset) },
                uniquingKeysWith: { first, _ in first }
            )
            let selectedIndex = indexByID[model.selectedID]
            // 与 WideTopBar 的 .padding(.horizontal, 14) 严格左右对齐
            let available = max(0, geometry.size.width - 28)
            let innerWidth = max(0, available - 4)
            let equalWidth = innerWidth / CGFloat(count)
            let itemWidth = max(min(148, innerWidth), equalWidth)

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(tabs) { tab in
                            let index = indexByID[tab.id] ?? 0
                            let isSelected = tab.id == model.selectedID
                            let nextSelected = selectedIndex == index + 1
                            let showsDivider = (index + 1 < tabs.count) && !isSelected && !nextSelected

                            TabStripSegment(
                                tab: tab,
                                isSelected: isSelected,
                                showsTrailingDivider: showsDivider,
                                compact: verticalSizeClass == .compact,
                                namespace: stripNamespace
                            )
                            .frame(width: itemWidth, height: segmentHeight)
                            .id(tab.id)
                        }
                        .reorderable()
                    }
                    .padding(2)
                    .frame(minWidth: available, alignment: .leading)
                    .reorderContainer(for: BrowserTab.self) { difference in
                        let target: UUID? = switch difference.destination.position {
                        case .before(let id): id
                        case .end: nil
                        }
                        withAnimation(.snappy(duration: 0.22)) {
                            model.reorderTabs(sources: difference.sources, before: target)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .frame(width: available, height: barHeight)
                .clipShape(Capsule())
                .glassEffect(.regular.interactive(), in: Capsule())
                .padding(.horizontal, 14)
                .onChange(of: model.selectedID, initial: true) { _, selected in
                    withAnimation(.snappy(duration: 0.22)) {
                        proxy.scrollTo(selected, anchor: .center)
                    }
                }
                .onChange(of: model.tabs.count) { _, _ in
                    DispatchQueue.main.async {
                        withAnimation(.snappy(duration: 0.22)) {
                            proxy.scrollTo(model.selectedID, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(height: barHeight)
        .opacity(appearsActive ? 1.0 : 0.65)
    }
}

private struct TabStripSegment: View {
    let tab: BrowserTab
    let isSelected: Bool
    let showsTrailingDivider: Bool
    let compact: Bool
    let namespace: Namespace.ID

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Capsule().fill(Color.primary.opacity(0.001))

            if isSelected {
                Capsule()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.20) : Color(.systemBackground).opacity(0.92))
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.06),
                                lineWidth: 0.5
                            )
                    }
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.18 : 0.08), radius: 2, y: 0.5)
                    .matchedGeometryEffect(id: "activeTabCapsule", in: namespace)
            }

            HStack(spacing: 5) {
                Image(systemName: model.kind(of: tab).symbol)
                    .font(.system(size: compact ? 11 : 12, weight: .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .accessibilityHidden(true)
                Text(model.title(of: tab))
                    .font(.system(size: compact ? 12.5 : 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, isSelected ? 32 : 10)
            // 整格靠 onTapGesture 响应，VoiceOver 不知道它能点、也读不出选中：补上按钮与选中特征和默认操作
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction { model.selectTab(tab.id) }

            if isSelected {
                HStack {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { model.closeTab(tab.id) }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: compact ? 14.5 : 16))
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(.primary.opacity(colorScheme == .dark ? 0.85 : 0.72))
                            .frame(width: compact ? 28 : 32, height: compact ? 28 : 32)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭标签页")
                    Spacer(minLength: 0)
                }
                .padding(.leading, 1)
            }

            if showsTrailingDivider {
                HStack {
                    Spacer(minLength: 0)
                    Rectangle()
                        .fill(Color(.separator).opacity(0.5))
                        .frame(width: 0.5, height: compact ? 14 : 16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Capsule())
        .contentShape(.contextMenuPreview, Capsule())
        .onTapGesture { model.selectTab(tab.id) }
        .contextMenu {
            if let doc = tab.documentPath {
                Button("文稿统计", systemImage: "chart.bar.doc.horizontal") {
                    model.activeSheet = .stats(doc)
                }
                Button("共享/导出", systemImage: "square.and.arrow.up") {
                    model.activeSheet = .exportDoc(doc)
                }
                Button("拷贝路径", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = WorkspacePath.relative(doc)
                    model.showToast("已拷贝路径")
                }
                Divider()
            }
            Button("新建标签页", systemImage: "plus") {
                withAnimation(.snappy(duration: 0.22)) { model.newTab() }
            }
            if model.tabs.count > 1 {
                Button("关闭其他标签页", systemImage: "xmark.circle") {
                    withAnimation(.snappy(duration: 0.22)) { model.closeOtherTabs(except: tab.id) }
                }
            }
            Divider()
            Button("关闭标签页", systemImage: "xmark", role: .destructive) {
                withAnimation(.snappy(duration: 0.22)) { model.closeTab(tab.id) }
            }
            Button("关闭所有标签页", systemImage: "trash", role: .destructive) {
                withAnimation(.snappy(duration: 0.22)) { model.closeAllTabs() }
            }
        }
    }
}
