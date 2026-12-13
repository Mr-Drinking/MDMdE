// 标签页总览（照抄 Safari iOS / iPadOS 27.2，按要求不含标签页分组）：
//   · 实时 .ultraThinMaterial 全屏毛玻璃盖在当前工作区之上；
//   · 窄屏（Compact）：顶栏左「🔍」右「⋯」，底栏左「+」、中「N 个标签页」、右蓝色「✓」，两列竖卡；
//   · 宽屏（Regular）：无底栏，顶栏左「⋯」、中「N 个标签页」、右「+」「🔍」「✓」，横屏 3 列横卡、竖屏 2 列竖卡；
//   · 缩略图一眼区分起始页、文稿编辑、文稿预览、并排、Git 工作台与差异页；支持实时过滤与 iOS 27 .reorderable() 拖拽重排。

import SwiftUI
import UIKit

struct TabOverviewView: View {
    let onDismiss: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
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

    var body: some View {
        GeometryReader { proxy in
            let isLandscape = proxy.size.width > proxy.size.height
            let columnCount = isRegular ? (isLandscape ? 3 : 2) : 2
            let aspect: CGFloat = (isRegular && isLandscape) ? 1.28 : 0.72
            let virtualWidth: CGFloat = isRegular ? (isLandscape ? 700 : 520) : 390
            let hSpacing: CGFloat = isRegular ? 22 : 16
            let vSpacing: CGFloat = isRegular ? 24 : 20
            let columns = Array(repeating: GridItem(.flexible(), spacing: hSpacing), count: columnCount)

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, isRegular ? 20 : 14)
                    .padding(.top, 8)
                    .padding(.bottom, 10)

                if showsSearch {
                    searchField
                        .padding(.horizontal, isRegular ? 24 : 16)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                ScrollView {
                    if visibleTabs.isEmpty && !filter.isEmpty {
                        ContentUnavailableView.search(text: filter)
                            .padding(.top, 80)
                    } else {
                        overviewGrid(
                            columnCount: columnCount,
                            columns: columns,
                            hSpacing: hSpacing,
                            vSpacing: vSpacing,
                            aspect: aspect,
                            virtualWidth: virtualWidth
                        )
                        .padding(.horizontal, isRegular ? 24 : 16)
                        .padding(.top, 4)
                        .padding(.bottom, 28)
                    }
                }
                .scrollDismissesKeyboard(.interactively)

                if !isRegular {
                    compactBottomBar
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                }
            }
            .background {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(colorScheme == .dark ? Color.black.opacity(0.24) : Color.white.opacity(0.18))
                    .ignoresSafeArea()
            }
            .animation(.snappy(duration: 0.22), value: showsSearch)
        }
    }

    // MARK: 卡片网格（自定义非 Lazy Layout 与 LazyVGrid 对照）

    @ViewBuilder
    private func overviewGrid(
        columnCount: Int,
        columns: [GridItem],
        hSpacing: CGFloat,
        vSpacing: CGFloat,
        aspect: CGFloat,
        virtualWidth: CGFloat
    ) -> some View {
        let cards = ForEach(visibleTabs) { tab in
            TabOverviewCard(tab: tab, aspectRatio: aspect, virtualWidth: virtualWidth) {
                model.selectTab(tab.id)
                onDismiss()
            }
        }
        .reorderable()

        let handleMove: (ReorderDifference<UUID, ReorderableSingleCollectionIdentifier>) -> Void = { difference in
            let target: UUID? = switch difference.destination.position {
            case .before(let id): id
            case .end: nil
            }
            // 官方写法：直接改数组，落位动画交给 reorderContainer。
            model.reorderTabs(sources: difference.sources, before: target)
        }

        if model.usesEagerOverviewGrid {
            TabOverviewGridLayout(
                columns: columnCount,
                horizontalSpacing: hSpacing,
                verticalSpacing: vSpacing
            ) {
                cards
            }
            .reorderContainer(for: BrowserTab.self, isEnabled: filter.isEmpty, move: handleMove)
        } else {
            LazyVGrid(columns: columns, spacing: vSpacing) {
                cards
            }
            .reorderContainer(for: BrowserTab.self, isEnabled: filter.isEmpty, move: handleMove)
        }
    }

    // MARK: 顶栏（按 Safari 区分 Regular 与 Compact）

    private var topBar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if isRegular {
                    moreMenuButton
                    Spacer()
                    Text("\(model.tabs.count) 个标签页")
                        .font(.headline)
                    Spacer()
                    HStack(spacing: 2) {
                        Button {
                            withAnimation(.snappy(duration: 0.22)) {
                                model.newTab()
                            }
                            onDismiss()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 19, weight: .semibold))
                                .frame(width: 44, height: 44)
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
                                .font(.system(size: 19, weight: .medium))
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("搜索标签页")
                    }
                    .padding(.horizontal, 4)
                    .glassEffect(.regular.interactive(), in: Capsule())

                    doneButton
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
                    withAnimation(.snappy(duration: 0.22)) {
                        model.newTab()
                    }
                    onDismiss()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 48, height: 48)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel("新建标签页")

                Spacer()

                Text("\(model.tabs.count) 个标签页")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: Capsule())

                Spacer()

                doneButton
            }
        }
    }

    private var moreMenuButton: some View {
        Menu {
            if !model.recentlyClosed.isEmpty {
                Menu("最近关闭的标签页", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                    ForEach(model.recentlyClosed.prefix(6)) { closed in
                        Button(model.title(of: closed), systemImage: model.kind(of: closed).symbol) {
                            withAnimation(.snappy(duration: 0.22)) {
                                model.reopenClosedTab(closed.id)
                            }
                            onDismiss()
                        }
                    }
                }
                Divider()
            }
            Button("关闭所有标签页", systemImage: "trash", role: .destructive) {
                withAnimation(.snappy(duration: 0.22)) {
                    model.closeAllTabs()
                }
                onDismiss()
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
        }
        .glassEffect(.regular.interactive(), in: Circle())
        .tint(.primary)
        .accessibilityLabel("更多标签页操作")
    }

    private var doneButton: some View {
        Button {
            onDismiss()
        } label: {
            Image(systemName: "checkmark")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: isRegular ? 44 : 48, height: isRegular ? 44 : 48)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(.accentColor).interactive(), in: Circle())
        .accessibilityLabel("完成")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索打开的标签页", text: $filter)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !filter.isEmpty {
                Button {
                    filter = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .glassEffect(.regular, in: Capsule())
    }
}

// MARK: - 自定义非 Lazy 多列网格 Layout（绕开 iOS 27 Lazy* 容器前向拖拽落位动画缺陷）

private struct TabOverviewGridLayout: Layout {
    let columns: Int
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = max(0, proposal.width ?? 0)
        guard !subviews.isEmpty else { return CGSize(width: width, height: 0) }
        let colCount = max(1, columns)
        let itemWidth = max(0, (width - horizontalSpacing * CGFloat(colCount - 1)) / CGFloat(colCount))
        let rowHeights = computeRowHeights(subviews: subviews, colCount: colCount, itemWidth: itemWidth)
        let totalHeight = rowHeights.reduce(0, +) + verticalSpacing * CGFloat(max(0, rowHeights.count - 1))
        return CGSize(width: width, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let colCount = max(1, columns)
        let itemWidth = max(0, (bounds.width - horizontalSpacing * CGFloat(colCount - 1)) / CGFloat(colCount))
        let rowHeights = computeRowHeights(subviews: subviews, colCount: colCount, itemWidth: itemWidth)

        var y = bounds.minY
        for row in 0..<rowHeights.count {
            let rowHeight = rowHeights[row]
            let rowStart = row * colCount
            let rowEnd = min(rowStart + colCount, subviews.count)
            for index in rowStart..<rowEnd {
                let col = index - rowStart
                let x = bounds.minX + CGFloat(col) * (itemWidth + horizontalSpacing)
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: itemWidth, height: rowHeight)
                )
            }
            y += rowHeight + verticalSpacing
        }
    }

    private func computeRowHeights(subviews: Subviews, colCount: Int, itemWidth: CGFloat) -> [CGFloat] {
        let rowCount = (subviews.count + colCount - 1) / colCount
        let itemProposal = ProposedViewSize(width: itemWidth, height: nil)
        var heights = [CGFloat]()
        heights.reserveCapacity(rowCount)
        for row in 0..<rowCount {
            let start = row * colCount
            let end = min(start + colCount, subviews.count)
            var maxH: CGFloat = 0
            for index in start..<end {
                let measured = subviews[index].sizeThatFits(itemProposal).height
                if measured.isFinite {
                    maxH = max(maxH, measured)
                }
            }
            heights.append(maxH)
        }
        return heights
    }
}

// MARK: - 单个标签页卡片与多类型缩略图

private struct TabOverviewCard: View {
    let tab: BrowserTab
    let aspectRatio: CGFloat
    let virtualWidth: CGFloat
    let onSelect: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isSelected = tab.id == model.selectedID
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                TabThumbnailPreview(tab: tab, virtualWidth: virtualWidth)
                    .aspectRatio(aspectRatio, contentMode: .fit)
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(
                            isSelected
                                ? Color.accentColor.opacity(0.9)
                                : Color.primary.opacity(colorScheme == .dark ? 0.15 : 0.08),
                            lineWidth: isSelected ? 2 : 0.5
                        )
                    }
                    .shadow(
                        color: .black.opacity(isSelected ? 0.22 : 0.12),
                        radius: isSelected ? 14 : 8,
                        y: isSelected ? 6 : 3
                    )
                    .contentShape(shape)
                    .onTapGesture(perform: onSelect)

                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        model.closeTab(tab.id)
                    }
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
                    Text(" ")
                        .font(.caption2)
                        .hidden()
                }
            }
            .padding(.horizontal, 4)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        // 长按菜单与拖拽只抬起顶部的圆角缩略图，不把底部标题和外围透明区域框进矩形阴影（同 Safari）。
        .contentShape(
            [.contextMenuPreview, .dragPreview],
            TabThumbnailPreviewShape(aspectRatio: aspectRatio, cornerRadius: 22)
        )
        .modifier(ReorderContextMenu(isEnabled: model.showsReorderContextMenus) {
            if let doc = tab.documentPath {
                Button("拷贝路径", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = Paths.relative(doc)
                    model.showToast("已拷贝路径")
                }
            }
            if model.tabs.count > 1 {
                Button("关闭其他标签页", systemImage: "xmark.circle") {
                    withAnimation(.snappy(duration: 0.22)) {
                        model.closeOtherTabs(except: tab.id)
                    }
                }
            }
            Button("关闭标签页", systemImage: "xmark", role: .destructive) {
                withAnimation(.snappy(duration: 0.22)) {
                    model.closeTab(tab.id)
                }
            }
        })
        .accessibilityElement(children: .combine)
        .accessibilityLabel(model.title(of: tab))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "关闭标签页") {
            model.closeTab(tab.id)
        }
    }
}

/// 仅包住卡片顶部圆角缩略图的形状，供长按菜单与拖拽预览裁剪，避免系统按整个 VStack 画矩形底框和阴影。
private struct TabThumbnailPreviewShape: Shape {
    let aspectRatio: CGFloat
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let thumbHeight = min(rect.height, rect.width / max(aspectRatio, 0.01))
        let thumbRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: thumbHeight)
        return Path(roundedRect: thumbRect, cornerRadius: cornerRadius, style: .continuous)
    }
}

private struct TabThumbnailPreview: View {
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
        .background(Color(.systemBackground))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var thumbnailContent: some View {
        switch tab.currentPage {
        case .startPage:
            VStack(alignment: .leading, spacing: 14) {
                Text("斟酌").font(.largeTitle.bold())
                Text("启动").font(.headline).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Label("新建文件", systemImage: "square.and.pencil")
                    Label("打开文件夹", systemImage: "folder.badge.plus")
                }
                .font(.subheadline)
                .padding(10)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

                Text("收藏与最近").font(.headline).foregroundStyle(.secondary)
                ForEach(model.recent.prefix(4), id: \.self) { path in
                    Label(Paths.name(of: path), systemImage: "doc.text")
                        .font(.body)
                }
            }
            .padding(.leading, 22)
            .padding(.trailing, 56)
            .padding(.top, 24)
            .frame(maxWidth: .infinity, alignment: .leading)

        case .document(let path):
            if tab.display == .edit {
                Text(model.texts[path] ?? "")
                    .font(.body)
                    .padding(.leading, 20)
                    .padding(.trailing, 56)
                    .padding(.top, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                MarkdownBlocksView(text: model.texts[path] ?? "", documentPath: path)
                    .padding(.leading, 20)
                    .padding(.trailing, 56)
                    .padding(.top, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

        case .git(let repoName, let section, _):
            let repo = model.gitRepos[repoName]
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch")
                        .foregroundStyle(.orange)
                    Text(repoName).font(.title2.bold())
                    Text(repo?.currentBranch ?? "main")
                        .font(.subheadline.monospaced())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
                Text("Git · \(section.rawValue)")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                ForEach((repo?.changes ?? []).prefix(4)) { ch in
                    HStack {
                        Text(ch.status.rawValue)
                            .font(.caption.bold().monospaced())
                            .foregroundStyle(ch.status.tint)
                        Text(ch.fileName)
                    }
                    .font(.body)
                }
                ForEach((repo?.commits ?? []).prefix(2)) { c in
                    HStack {
                        Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                        Text(c.message).lineLimit(1)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 22)
            .padding(.trailing, 56)
            .padding(.top, 24)
            .frame(maxWidth: .infinity, alignment: .leading)

        case .diff(_, let title, _, let oldText, let newText, let subtitle):
            let lines = LineDiff.compute(old: oldText, new: newText)
            VStack(alignment: .leading, spacing: 6) {
                Text("差异 · \(title)").font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                ForEach(lines.prefix(12)) { line in
                    Text(line.text)
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            line.kind == .added ? Color.green.opacity(0.18)
                                : line.kind == .removed ? Color.red.opacity(0.18)
                                : Color.clear
                        )
                }
            }
            .padding(.leading, 20)
            .padding(.trailing, 56)
            .padding(.top, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
