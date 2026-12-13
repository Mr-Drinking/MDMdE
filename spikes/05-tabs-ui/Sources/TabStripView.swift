// 宽屏 / 横屏极简标签条（纯 SwiftUI Liquid Glass + matchedGeometryEffect）：
//   · 位于 NavigationSplitView 的 detail 列内部，打开/收起 iPad 侧边栏时自动跟随实际剩余宽度缩放，绝不超出或保持旧宽。
//   · 当前选中标签使用 matchedGeometryEffect 平滑滑动胶囊，左侧带关闭按钮「×」；
//     相邻未选中标签之间画发丝分隔线；支持长按上下文菜单（同地址栏菜单，无标签页分组）与 iOS 27 .reorderable() 拖拽重排。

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
            let available = max(0, geometry.size.width - 24) // 扣除左右 12pt 外边距
            let innerWidth = max(0, available - 4)           // 扣除轨道 2pt 内边距
            let equalWidth = innerWidth / CGFloat(count)
            // 标签少时均匀撑满当前 detail 实际宽度，标签很多时保留最小可读宽度并允许横向平滑滚动
            let itemWidth = max(min(148, innerWidth), equalWidth)

            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        // .reorderable() 所在的 ForEach 必须直接遍历 [BrowserTab]，
                        // 否则 reorderContainer 按元素类型认不出条目。
                        let nextTabByID = Dictionary(
                            uniqueKeysWithValues: zip(tabs, tabs.dropFirst()).map { ($0.id, $1) }
                        )
                        ForEach(tabs) { tab in
                            let isSelected = tab.id == model.selectedID
                            let nextTab = nextTabByID[tab.id]
                            let nextSelected = nextTab?.id == model.selectedID
                            let showsDivider = nextTab != nil && !isSelected && !nextSelected

                            TabStripSegment(
                                tab: tab,
                                isSelected: isSelected,
                                showsTrailingDivider: showsDivider,
                                namespace: stripNamespace
                            )
                            .frame(width: itemWidth, height: 34)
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
                        // 官方写法：直接改数组，落位动画交给 reorderContainer。
                        model.reorderTabs(sources: difference.sources, before: target)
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
        colorScheme == .dark
            ? Color.white.opacity(0.10)
            : Color(.tertiarySystemFill)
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
            // 非零透明度占满整个标签格，确保未选中标签页的空白区也能可靠响应短按与长按
            Capsule()
                .fill(Color.primary.opacity(0.001))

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
                    .shadow(
                        color: .black.opacity(colorScheme == .dark ? 0.20 : 0.08),
                        radius: 2.5,
                        y: 0.5
                    )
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
                        withAnimation(.snappy(duration: 0.2)) {
                            model.closeTab(tab.id)
                        }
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
        .contentShape([.contextMenuPreview, .dragPreview], Capsule())
        .onTapGesture {
            model.selectTab(tab.id)
        }
        .modifier(ReorderContextMenu(isEnabled: model.showsReorderContextMenus) {
            if let doc = tab.documentPath {
                Button("共享 / 导出", systemImage: "square.and.arrow.up") {
                    model.activeSheet = .exportDoc(doc)
                }
                Button("拷贝路径", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = Paths.relative(doc)
                    model.showToast("已拷贝路径")
                }
                Divider()
            }

            Button("新建标签页", systemImage: "plus") {
                withAnimation(.snappy(duration: 0.22)) {
                    model.newTab()
                }
            }

            if model.tabs.count > 1 {
                Button("关闭其他标签页", systemImage: "xmark.circle") {
                    withAnimation(.snappy(duration: 0.22)) {
                        model.closeOtherTabs(except: tab.id)
                    }
                }
            }

            Divider()

            Button("关闭标签页", systemImage: "xmark", role: .destructive) {
                withAnimation(.snappy(duration: 0.22)) {
                    model.closeTab(tab.id)
                }
            }
            Button("关闭所有标签页", systemImage: "trash", role: .destructive) {
                withAnimation(.snappy(duration: 0.22)) {
                    model.closeAllTabs()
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
