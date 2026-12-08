// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 宽屏 / 横屏极简标签条（docs/safari-tabs.md，纯 SwiftUI + matchedGeometryEffect + .reorderable()）。

import MarkdownCore
import SwiftUI

struct TabStripView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appearsActive) private var appearsActive

    @Namespace private var stripNamespace

    var body: some View {
        GeometryReader { geometry in
            let tabs = model.tabs
            let count = max(tabs.count, 1)
            let available = max(0, geometry.size.width - 24)
            let innerWidth = max(0, available - 4)
            let equalWidth = innerWidth / CGFloat(count)
            let itemWidth = max(min(148, innerWidth), equalWidth)

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                            let isSelected = tab.id == model.selectedID
                            let nextSelected = (index + 1 < tabs.count) && (tabs[index + 1].id == model.selectedID)
                            let showsDivider = (index + 1 < tabs.count) && !isSelected && !nextSelected

                            TabStripSegment(
                                tab: tab,
                                isSelected: isSelected,
                                showsTrailingDivider: showsDivider,
                                namespace: stripNamespace
                            )
                            .frame(width: itemWidth, height: 34)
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
                .frame(width: available, height: 38)
                .background(trackBackground, in: Capsule())
                .clipShape(Capsule())
                .padding(.horizontal, 12)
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
        .frame(height: 38)
        .opacity(appearsActive ? 1.0 : 0.65)
    }

    private var trackBackground: Color {
        colorScheme == .dark ? Color.white.opacity(0.10) : Color(.tertiarySystemFill)
    }
}

private struct TabStripSegment: View {
    let tab: BrowserTab
    let isSelected: Bool
    let showsTrailingDivider: Bool
    let namespace: Namespace.ID

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Capsule().fill(Color.primary.opacity(0.001))

            if isSelected {
                Capsule()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.18) : Color(.systemBackground))
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.06),
                                lineWidth: 0.5
                            )
                    }
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.20 : 0.08), radius: 2.5, y: 0.5)
                    .matchedGeometryEffect(id: "activeTabCapsule", in: namespace)
            }

            HStack(spacing: 5) {
                Image(systemName: model.kind(of: tab).symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                Text(model.title(of: tab))
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, isSelected ? 36 : 12)

            if isSelected {
                HStack {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { model.closeTab(tab.id) }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(.primary.opacity(colorScheme == .dark ? 0.88 : 0.78))
                            .frame(width: 34, height: 34)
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
                        .fill(Color(.separator).opacity(0.55))
                        .frame(width: 0.5, height: 16)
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
