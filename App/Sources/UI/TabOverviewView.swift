// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// Safari 式标签页总览（不含标签页分组，docs/safari-tabs.md）：
//   · 通过原生 .fullScreenCover + .navigationTransition(.zoom) 呈现与关闭，无自绘过渡层；
//   · 严格固定卡片比例（竖屏 0.74 竖卡、横屏 1.65 宽卡），横屏下切为紧凑单顶栏 + 3 列横卡；
//   · 卡片仅展示纯内容区截图或轻量矢量预览，绝不出现顶栏/底栏套娃。

import MarkdownCore
import SwiftUI

struct TabOverviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    @State private var showsSearch = false
    @State private var filter = ""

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
                                        onSelect: {
                                            model.selectTab(tab.id, animated: false)
                                            model.showsOverview = false
                                        }
                                    )
                                    .id(tab.id)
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

                if !metrics.usesSingleTopBar {
                    compactBottomBar
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                }
            }
            .background {
                Color(.systemGroupedBackground)
                    .ignoresSafeArea()
            }
            .animation(.snappy(duration: 0.22), value: showsSearch)
        }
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
                            model.newTab(animated: false)
                            model.showsOverview = false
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
                    model.newTab(animated: false)
                    model.showsOverview = false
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
                            model.reopenClosedTab(closed.id, animated: false)
                            model.showsOverview = false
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
            model.showsOverview = false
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
    let onSelect: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isSelected = tab.id == model.selectedID
        let cornerRadius: CGFloat = isLandscape ? 16 : 22
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let snapshot = usableTabSnapshot(
            for: tab.id,
            snapshots: model.tabSnapshots,
            targetIsLandscape: isLandscape
        )

        VStack(spacing: isLandscape ? 6 : 8) {
            ZStack(alignment: .topTrailing) {
                // 使用布局中性的固定比例底板 + overlay(alignment: .top)，严格锁住 Safari 卡片比例
                Color(.systemBackground)
                    .aspectRatio(aspectRatio, contentMode: .fit)
                    .overlay(alignment: .top) {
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
        .contextMenu {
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
