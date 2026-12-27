// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 顶栏、液态玻璃地址/搜索胶囊与快速打开/路径直达/全文搜索浮层（docs/safari-tabs.md）。

import GameController
import MarkdownCore
import SwiftUI
import UIKit

extension Animation {
    /// 点开、退出地址栏（照 Safari「顶部」布局）：胶囊、「×」、文字都走这一条。
    /// 从 iOS 27.3 模拟器的 Safari 录屏逐帧量胶囊的右边缘再拟合出来的，一去一回都是它，误差约 1 点
    static let addressBar = Animation.smooth(duration: 0.34)
}

private extension AnyTransition {
    /// 「×」从屏幕边上滑进来，和变窄的胶囊之间一直隔那么宽
    static let addressCancel = AnyTransition.offset(x: 54).combined(with: .opacity)
}

private extension View {
    /// 第一行跟着窗口控制按钮让位，标签条仍用整行。避让区内侧留 12pt（同 Safari），
    /// 外侧再留 2pt，没遇到窗口按钮时两端仍是原来的 14pt。
    func topBarMargins() -> some View {
        padding(.horizontal, 12)
            .containerCornerOffset(.horizontal, sizeToFit: true)
            .padding(.horizontal, 2)
    }
}

struct CompactTopBar: View {
    let usesSidebar: Bool
    @Environment(WindowModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            AddressCapsule(usesSidebar: usesSidebar)

            if model.isAddressEditing {
                Button { model.endAddressEditing() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel("取消")
                .transition(.addressCancel)
            }
        }
        .topBarMargins()
        .animation(.addressBar, value: model.isAddressEditing)
    }
}

struct WideTopBar: View {
    let usesSidebar: Bool
    let isRegularWidth: Bool
    let onToggleSidebar: () -> Void
    @Environment(WindowModel.self) private var model
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var barHeight: CGFloat {
        verticalSizeClass == .compact ? 40 : 44
    }

    var body: some View {
        let iconSize: CGFloat = verticalSizeClass == .compact ? 17 : 19

        HStack(spacing: verticalSizeClass == .compact ? 8 : 10) {
            if !model.isAddressEditing {
                Button(action: onToggleSidebar) {
                    Image(systemName: usesSidebar ? "sidebar.left" : "folder")
                        .font(.system(size: iconSize, weight: .medium))
                        .frame(width: barHeight, height: barHeight)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel(model.isSidebarShown(compactHeight: verticalSizeClass == .compact) ? "隐藏边栏" : "显示边栏")
                .topChromeAccessory(anchor: .trailing)
                .transition(.opacity)

                NavHistoryCapsule(usesSidebar: usesSidebar, compactHeight: barHeight)
                    .topChromeAccessory(anchor: .trailing)
                    .transition(.opacity)

                if isRegularWidth { Spacer(minLength: 4) }
            }

            AddressCapsule(usesSidebar: usesSidebar, height: barHeight)
                .frame(maxWidth: model.isAddressEditing ? .infinity : 500)

            if model.isAddressEditing {
                Button { model.endAddressEditing() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: verticalSizeClass == .compact ? 15 : 17, weight: .semibold))
                        .frame(width: barHeight, height: barHeight)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel("取消")
                .transition(.addressCancel)
            } else {
                if isRegularWidth { Spacer(minLength: 4) }
                WideTrailingToolsCapsule(
                    // 宽顶栏只在用边栏的布局里出现，并排的条件和边栏一样
                    allowsSplit: usesSidebar,
                    compactHeight: barHeight
                )
                .topChromeAccessory(anchor: .leading)
                .transition(.opacity)
            }
        }
        .topBarMargins()
        .animation(.addressBar, value: model.isAddressEditing)
    }
}

/// 地址胶囊。顶栏收起时不换成另一颗胶囊，而是这一颗玻璃连续缩小、挪到顶上正中（照 Safari「底部」模式）：
/// 文件名一直留着、跟着缩小，前面的路径先淡出、收窄；收过一半后点它是展开顶栏。
/// 胶囊在 HStack 里占的位置不变，变的只是画出来的那一层，旁边的按钮不跟着挪。
///
/// 点开编辑照 Safari：文件名从正中滑到左边、边滑边淡掉，输入框沿同一条路滑进来；换完字再出搜索页，搜索页出来了再要键盘。
/// 后两样都要占住主线程，头一次弹键盘三四百毫秒。抢在前面的话，点下去顶栏半天没有反应；一起来，搜索页也要等它。
/// 正在改正文、接着实体键盘时例外，输入框当场接过键盘：晚一会儿的话，头几个字会打进正文，搜索页盖着还看不见。
private struct AddressCapsule: View {
    let usesSidebar: Bool
    var height: CGFloat = 44
    @Environment(WindowModel.self) private var model
    @Environment(\.topChromeMorph) private var morph
    /// 胶囊在顶栏里占的位置（展开时的样子）
    @State private var slot: CGRect = .zero
    /// 只有图标和文件名时，标签按展开时字号的宽度
    @State private var collapsedLabelWidth: CGFloat = 0
    @State private var labelWidth: CGFloat = 0
    /// 不在编辑时，标签居中离靠左排多远。输入框从这么远的地方滑到左边，收走时再滑回去
    @State private var labelShift: CGFloat = 0
    /// 编辑时标签淡掉了
    @State private var isLabelFaded = false
    /// 输入框可以要键盘了
    @State private var isFieldActive = false

    /// 收起后文字缩到多大：说明文字（12pt）比副标题（15pt）
    private static let collapsedLabelScale: CGFloat = 0.8
    private static let labelPadding: CGFloat = 14
    /// 收起后文字离胶囊左右边的留白：照 Safari 收起后的小地址栏，文字到边约 19～21pt（iPhone 13 mini 模拟器量的），
    /// 图标和文字自带约 0.5～1pt 字形边距
    private static let collapsedLabelPadding: CGFloat = 19

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TopChromeMorph.space)) } action: {
                slot = $0
                measureLabelShift()
            }
            // 收起后的小胶囊要和这一行（窗口按钮）对齐
            .preference(key: TopChromeFirstRowMidY.self, value: slot.midY)
            .background {
                // 量只剩图标和文件名时的宽度，算收起后的小胶囊有多宽
                idleAddressLabel(collapse: 1)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { collapsedLabelWidth = $0 }
            }
            .overlay { capsule }
            // 正在编辑时转屏，窄顶栏换成宽的，这颗是新建的：标签一开始就不显示，不然叠在输入的字上。键盘由旧的那个输入框交过来
            .onAppear { if model.isAddressEditing { isLabelFaded = true } }
            .onChange(of: model.isAddressEditing) { _, isEditing in
                if isEditing { openField() } else {
                    isFieldActive = false
                    withAnimation(.linear(duration: 0.25)) { isLabelFaded = false }
                }
            }
    }

    /// 展开时标签最多排多宽。
    private var expandedLabelWidth: CGFloat { max(0, slot.width - 2 * Self.labelPadding) }

    private func measureLabelShift() {
        if !model.isAddressEditing { labelShift = max(0, (slot.width - labelWidth) / 2 - Self.labelPadding) }
    }

    private func openField() {
        isFieldActive = model.isTypingInEditor || GCKeyboard.coalesced != nil
        withAnimation(.linear(duration: 0.17), completionCriteria: .logicallyComplete) {
            isLabelFaded = true
        } completion: {
            guard model.isAddressEditing else { return }
            withAnimation(.easeOut(duration: 0.15), completionCriteria: .logicallyComplete) {
                model.isSearchPageShown = true
            } completion: {
                if model.isAddressEditing { isFieldActive = true }
            }
        }
    }

    private var capsule: some View {
        let isEditing = model.isAddressEditing
        // 编辑地址栏时顶栏固定展开
        let collapse = isEditing ? 0 : (morph?.collapse ?? 0)
        let isCollapsed = !isEditing && (morph?.isCollapsed ?? false)
        let frame = visualFrame(collapse: collapse)
        let hitHeight = isCollapsed ? max(44, frame?.size.height ?? 44) : frame?.size.height

        return ZStack {
            // 视觉胶囊与展开态长按菜单：
            // · 长按菜单挂在玻璃外面，预览才包含整颗胶囊（贴顶时玻璃与文字不会分开）；
            // · 收起时把无障碍节点让给外层 44pt 点按层，避免玻璃/菜单容器残留展开时的宽度，导致无障碍框偏移。
            idleContent(collapse: collapse, frame: frame, isEditing: isEditing)
                .frame(width: frame?.size.width, height: frame?.size.height)
                .frame(maxWidth: frame == nil ? .infinity : nil, maxHeight: frame == nil ? .infinity : nil)
                .glassEffect(.regular.interactive(), in: Capsule())
                // 长按菜单挂在玻璃外面，预览是整颗胶囊。挂在里面时预览只有文字：贴着屏幕顶边的预览会被系统往下挪出边距，
                // 玻璃留在原地，文字掉到胶囊下沿（iOS 27.2 模拟器：iPhone 竖屏约 16pt，iPad 全屏约 22pt、窗口化约 44pt）。
                .contentShape(.contextMenuPreview, Capsule())
                .anchoredContextMenu { anchor in
                    if !isEditing && !isCollapsed { addressContextMenu(anchor) }
                }
                // 图标和文字合成一个元素，VoiceOver 不再读两遍（审计第十节第 6 部分）
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(accessibilityAddress)
                .accessibilityAction { model.beginAddressEditing() }
                // 编辑态交给输入框，收起态交给下面 44pt 的小胶囊点按层
                .accessibilityHidden(isEditing || isCollapsed)

            // 收起后的小胶囊只有 30pt 高，在玻璃与菜单容器外单独放一层 44pt 点按与无障碍热区，点胶囊上下的空白也能展开。
            // 按胶囊居中时，横屏（第一行中线 30pt、顶栏 49pt）下沿会伸出顶栏 3pt，点那一截穿到正文：
            // 只把这层透明热区挪进顶栏，看得见的胶囊不动（修复重构计划 2B）
            if isCollapsed {
                Color.primary.opacity(0.001)
                    .frame(width: frame?.size.width, height: hitHeight)
                    .contentShape(Rectangle())
                    .offset(y: hitAreaShift(height: hitHeight ?? 44, offsetY: frame?.offset.height ?? 0))
                    .onTapGesture { morph?.restore() }
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("展开地址栏与工具栏")
                    .accessibilityAction { morph?.restore() }
            }

            // 输入框叠在玻璃上面、不在长按菜单的范围里：包在里面时点输入框没反应，光标放不进去。
            // 外面这层一直在：直接把输入框放在这里的话，收走时它排到胶囊后面，字一下子就没了
            ZStack {
                if isEditing { editingContent.transition(.offset(x: labelShift).combined(with: .opacity)) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(Capsule())
            .allowsHitTesting(isEditing)
        }
        .offset(frame?.offset ?? .zero)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// 透明点按层要上下挪多少才整个落在顶栏里（规则与单元测试在 `MarkdownCore.TopChromeHitArea`）。
    /// 点按层按胶囊居中，中线在顶栏坐标里是占位的中线加上胶囊此刻的位移；过渡帧按顶栏此刻的高度算。
    private func hitAreaShift(height: CGFloat, offsetY: CGFloat) -> CGFloat {
        guard let morph, slot.height > 0 else { return 0 }
        return CGFloat(TopChromeHitArea.verticalShift(
            center: Double(slot.midY + offsetY),
            height: Double(height),
            barHeight: Double(morph.barHeight)
        ))
    }

    private struct VisualFrame {
        var size: CGSize
        var offset: CGSize
        var labelScale: CGFloat
        /// 标签按原字号排时可用的宽度（缩放前）
        var labelWidth: CGFloat
        /// 标签离胶囊左右边的留白，从展开时的 14pt 渐变到收起后的 19pt
        var labelPadding: CGFloat
    }

    /// 胶囊此刻画在哪：从占的位置连续变到顶上正中的小胶囊。完全展开时返回 nil，铺满占的位置：
    /// 量到的位置是动画的终点，开始编辑地址栏时胶囊以动画变宽，照量到的值画会一下子跳过去。
    private func visualFrame(collapse: CGFloat) -> VisualFrame? {
        guard collapse > 0, slot.width > 0, slot.height > 0, let morph,
              morph.collapsedLane.upperBound > morph.collapsedLane.lowerBound else { return nil }
        let lane = morph.collapsedLane
        let scale = 1 - (1 - Self.collapsedLabelScale) * collapse
        let padding = Self.labelPadding + (Self.collapsedLabelPadding - Self.labelPadding) * collapse
        // 名字长得放不下的，照展开时放得下的那几个字算：收起的途中字不增不减，只跟着缩小
        let collapsedLabel = min(collapsedLabelWidth, expandedLabelWidth)
        let collapsedWidth = min(
            max(morph.collapsedHeight, collapsedLabel * Self.collapsedLabelScale + 2 * Self.collapsedLabelPadding),
            slot.width,
            lane.upperBound - lane.lowerBound
        )
        let width = slot.width + (collapsedWidth - slot.width) * collapse
        let height = slot.height + (morph.collapsedHeight - slot.height) * collapse
        // 放在顶栏正中；会碰到窗口按钮时往旁边让，让到刚好不碰
        let centerX = min(max(morph.chromeWidth / 2, lane.lowerBound + collapsedWidth / 2), lane.upperBound - collapsedWidth / 2)
        let target = CGPoint(x: centerX, y: morph.collapsedTop + morph.collapsedHeight / 2)
        return VisualFrame(
            size: CGSize(width: width, height: height),
            offset: CGSize(width: (target.x - slot.midX) * collapse, height: (target.y - slot.midY) * collapse),
            labelScale: scale,
            labelWidth: max(0, (width - 2 * padding) / scale),
            labelPadding: padding
        )
    }

    private var editingContent: some View {
        @Bindable var model = model
        return HStack(spacing: 8) {
            Image(systemName: model.quickOpenMode == .text ? "text.magnifyingglass" : "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)

            AutoSelectTextField(
                text: $model.addressQuery,
                placeholder: model.quickOpenMode == .text ? "在全部文稿中查找" : "搜索文件或输入路径",
                isActive: isFieldActive,
                onSubmit: {
                    _ = model.submitAddress(model.addressQuery, usesSidebar: usesSidebar)
                },
                onEscape: {
                    model.endAddressEditing()
                }
            )
            .frame(maxWidth: .infinity, minHeight: 38)
        }
        .padding(.leading, Self.labelPadding)
        // 清空按钮是输入框自带的，图标离框边 5pt。这样离胶囊边 16pt，和左边的放大镜一样，也和 Safari 一样
        .padding(.trailing, 11)
    }

    private func idleContent(collapse: CGFloat, frame: VisualFrame?, isEditing: Bool) -> some View {
        ZStack {
            Capsule().fill(Color.primary.opacity(0.001))
            // 标签按原字号排、整体缩小；外面再按胶囊里实际可用的宽度占位，不撑大胶囊
            idleAddressLabel(collapse: collapse, expandedWidth: frame == nil ? nil : expandedLabelWidth)
                .frame(width: frame?.labelWidth)
                .scaleEffect(frame?.labelScale ?? 1)
                .frame(width: frame.map { max(0, $0.size.width - 2 * $0.labelPadding) })
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                    labelWidth = $0
                    measureLabelShift()
                }
                .padding(.horizontal, frame == nil ? Self.labelPadding : 0)
                // 编辑时靠左，让给上面那层输入框
                .frame(maxWidth: .infinity, alignment: isEditing ? .leading : .center)
                .opacity(isLabelFaded ? 0 : 1)
        }
        .contentShape(Capsule())
        .onTapGesture {
            // 收起后上面盖着小胶囊自己的点按层，点不到这里
            if !isEditing { model.beginAddressEditing() }
        }
    }

    /// 设置前面有个齿轮，旁白念不出来，写明是设置：几级的名字和底栏的按钮一样（「标签页」「预览」）。
    private var accessibilityAddress: String {
        let address = model.currentAddressDisplayText
        if let place = model.addressTab.currentPage.settingsPlace, place != .main { return "设置，\(address)" }
        return address.isEmpty ? "搜索或输入路径" : address
    }

    /// 前面的目录和最后的名字。设置照它的各级写，不写第一级「设置」，前面有齿轮（作者定）。
    private func addressParts(of page: TabPage) -> (folder: String, name: String) {
        if let place = page.settingsPlace {
            return (place.parent.map { $0 == .main ? "" : model.settingsAddress(of: $0) } ?? "", model.title(of: place))
        }
        guard let path = page.documentPath else { return ("", "") }
        let relative = WorkspacePath.relative(path)
        return (relative.isEmpty ? "" : WorkspacePath.parent(of: relative), WorkspacePath.name(of: path))
    }

    /// `collapse`：0 = 展开，1 = 收起。收起时目录先淡出、再收窄，文件名一直在。
    /// `expandedWidth`：展开时最多排多宽，收着、正在收时给（`AddressLabelLayout`）。
    @ViewBuilder
    private func idleAddressLabel(collapse: CGFloat, expandedWidth: CGFloat? = nil) -> some View {
        let tab = model.addressTab
        switch tab.currentPage {
        case .startPage:
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                Text("搜索或输入路径")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        case .settings, .document, .preview, .splitPreview:
            let (folder, fileName) = addressParts(of: tab.currentPage)
            // 收起时目录从左边收窄、同时淡出，图标和文件名之间不空出一截
            let remaining = max(0, 1 - collapse / 0.7)
            AddressLabelLayout(expandedWidth: expandedWidth, folderFraction: remaining) {
                Image(systemName: model.kind(of: tab).symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(fileName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.head)
                if !folder.isEmpty {
                    CollapsingWidth(fraction: remaining) {
                        Text("\(folder)/")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                    .clipped()
                    .opacity(Double(remaining * remaining))
                }
            }
        }
    }

    @ViewBuilder
    private func addressContextMenu(_ anchor: ShareAnchor) -> some View {
        if let doc = model.currentDocument {
            Section {
                Button("文稿统计", systemImage: "chart.bar.doc.horizontal") {
                    model.presentSheet(.stats(doc))
                }
                DocumentShareMenuItems(path: doc, anchor: anchor)
                Button("拷贝路径", systemImage: "link") {
                    model.copyPath(of: doc)
                }
                Button(
                    model.isFavorite(doc) ? "从个人收藏中移除" : "添加到个人收藏",
                    systemImage: model.isFavorite(doc) ? "star.slash" : "star"
                ) {
                    model.toggleFavorite(doc)
                }
            }
        } else if let place = model.currentPage.settingsPlace {
            Section {
                Button("拷贝路径", systemImage: "link") {
                    model.copyPath(of: place)
                }
            }
        }

        if model.tabs.count > 1 {
            Menu("切换标签页", systemImage: "arrow.left.arrow.right") {
                ForEach(model.tabs) { tab in
                    PageMenuButton(
                        page: tab.currentPage, symbol: tab.id == model.selectedID ? "checkmark" : model.kind(of: tab).symbol
                    ) {
                        model.selectTab(tab.id)
                    }
                }
            }
        }

        Button("显示标签页概览", systemImage: "square.on.square") {
            model.openTabOverview()
        }
        Button("新建标签页", systemImage: "plus") {
            withAnimation(.snappy(duration: 0.22)) { model.newTab() }
        }

        if model.hasClosableTab {
            Divider()
            Button("关闭标签页", systemImage: "xmark", role: .destructive) {
                model.closeCurrentTab()
            }
            if model.tabs.count > 1 {
                Button(model.closeAllTabsTitle, systemImage: "xmark.square", role: .destructive) {
                    model.closeAllTabs()
                }
            }
        }
    }
}

/// 地址胶囊里的一行：图标、目录、文件名。子视图的先后是图标、文件名、目录，没有目录就两个。
/// 文件名先排，剩下的给目录。放不下时省略开头，先省目录的；连「…」和两个字都放不下的，目录整个不写，硬塞进去只露出半个字。
private struct AddressLabelLayout: Layout {
    /// 展开时最多排多宽。目录写不写、写到哪个字都照它定，收起的途中不跟着胶囊的宽窄变。没在收时不给，照此刻的宽度。
    var expandedWidth: CGFloat?
    /// 目录留几成宽：1 = 展开，0 = 收起
    var folderFraction: CGFloat

    private struct Row {
        var icon: CGSize, folder = CGSize.zero, name: CGSize
        var nameX: CGFloat { icon.width + 6 + folder.width }
    }

    /// `width`：此刻最多排多宽
    private func row(in width: CGFloat, _ subviews: Subviews) -> Row {
        func size(_ index: Int, in width: CGFloat? = nil) -> CGSize { subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)) }
        var row = Row(icon: size(0), name: size(1))
        if subviews.count > 2, folderFraction > 0 {
            let whole = size(2).width / folderFraction, room = (expandedWidth ?? width) - row.nameX - row.name.width
            // 行高约是字号的一又三分之一倍：两倍多一点，正好是「…」、两个字和斜杠
            if room >= min(whole, row.name.height * 2.4) { row.folder = size(2, in: min(whole, room) * folderFraction) }
        }
        // 差不到半点的算放得下：给的宽度乘过比例又除回来，差一丝也会省略成「…」
        let left = max(0, width - row.nameX)
        if left < row.name.width - 0.5 { row.name = size(1, in: left) }
        return row
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let row = row(in: proposal.width ?? .infinity, subviews)
        return CGSize(width: row.nameX + row.name.width, height: max(row.icon.height, row.name.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let row = row(in: proposal.width ?? .infinity, subviews)
        func place(_ index: Int, _ size: CGSize, at x: CGFloat) {
            subviews[index].place(at: CGPoint(x: bounds.minX + x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
        }
        place(0, row.icon, at: 0)
        place(1, row.name, at: row.nameX)
        if subviews.count > 2 { place(2, row.folder, at: row.nameX - row.folder.width) }
    }
}

/// 按比例收窄子视图占的宽度：子视图仍按原来的宽度排，贴右边放，左边超出的部分由外面裁掉。
private struct CollapsingWidth: Layout {
    var fraction: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(childProposal(proposal))
        return CGSize(width: min(size.width * fraction, proposal.width ?? .infinity), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let size = child.sizeThatFits(childProposal(proposal))
        child.place(
            at: CGPoint(x: bounds.maxX, y: bounds.midY),
            anchor: .trailing,
            proposal: ProposedViewSize(width: size.width, height: bounds.height)
        )
    }

    /// 只能占比例宽度时，子视图可以按除回去的宽度排，不提前省略
    private func childProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        guard let width = proposal.width, fraction < 1 else { return proposal }
        // 多给半点，除回去差一丝也不会多省略一个字
        return ProposedViewSize(width: fraction > 0 ? width / fraction + 0.5 : .infinity, height: proposal.height)
    }
}

// MARK: - 自动聚焦并全选的轻量输入框（不打断中文输入法组字）

private struct AutoSelectTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    /// 可以要键盘了
    let isActive: Bool
    let onSubmit: () -> Void
    var onEscape: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> EscapableTextField {
        let field = EscapableTextField(frame: .zero)
        field.onEscape = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onEscape()
        }
        field.onMoveToWindow = { [weak coordinator = context.coordinator, weak field] in
            guard let coordinator, let field else { return }
            coordinator.focusIfNeeded(field)
        }
        field.delegate = context.coordinator
        field.font = .preferredFont(forTextStyle: .subheadline)
        field.adjustsFontForContentSizeCategory = true
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.returnKeyType = .go
        field.clearButtonMode = .always
        field.placeholder = placeholder
        field.text = text
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: EscapableTextField, context: Context) {
        context.coordinator.parent = self
        if field.placeholder != placeholder { field.placeholder = placeholder }
        context.coordinator.takeOutsideChange(field)
        context.coordinator.focusIfNeeded(field)
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: AutoSelectTextField
        private var didFocus = false
        /// 输入框上次交出去的、收进来的字。和外面的不一样，就是外面改过了
        private var known: String
        /// 正在写进外面改的字：上屏组字会报一次「改了」，那是旧的，不收
        private var isTakingChange = false

        init(_ parent: AutoSelectTextField) {
            self.parent = parent
            known = parent.text
        }

        /// 外面改的（搜索开着时又按 ⌘L、换范围时去掉 `%`）才写进输入框，正在组字也写，拼音不留着。自己打的字不写回去，不打断组字。
        func takeOutsideChange(_ field: UITextField) {
            guard parent.text != known else { return }
            known = parent.text
            isTakingChange = true
            if field.markedTextRange != nil { field.unmarkText() }
            field.text = known
            isTakingChange = false
        }

        func focusIfNeeded(_ field: UITextField) {
            // 退出后还在淡出时又点开，SwiftUI 接着用这一个输入框，不新建：这一次的键盘也要再要一次
            if !parent.isActive { didFocus = false }
            guard parent.isActive, !didFocus, field.window != nil else { return }
            didFocus = true
            DispatchQueue.main.async { [weak field] in
                guard let field, field.window != nil else { return }
                field.becomeFirstResponder()
                if !(field.text ?? "").isEmpty {
                    field.selectAll(nil)
                }
            }
        }

        @objc func editingChanged(_ sender: UITextField) {
            guard !isTakingChange else { return }
            let value = sender.text ?? ""
            known = value
            if parent.text != value { parent.text = value }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            known = textField.text ?? ""
            parent.text = known
            parent.onSubmit()
            return false
        }
    }
}

/// 外接键盘按 Esc 退出地址栏（审计第十节第 7 部分）。
/// 打着字转屏、拖窗口边，窄顶栏和宽顶栏互换，输入框也换了一个：旧的带着键盘离开窗口时，当场交给新的，键盘不掉，光标在字的后面。
/// 键盘已经收起来的不交。
final class EscapableTextField: UITextField {
    var onEscape: (() -> Void)?
    var onMoveToWindow: (() -> Void)?
    /// 刚在哪个窗口里失去焦点。系统先让它失去焦点，再把它移出窗口，中间不隔别的事
    private weak var windowLeftWithFocus: UIWindow?
    /// 旧的先走、新的还没进来：这个窗口的键盘等人接。新的在同一轮里进来（iOS 27.3 模拟器上隔约 1 毫秒），过了就不算
    private static weak var windowAwaitingField: UIWindow?

    override func resignFirstResponder() -> Bool {
        windowLeftWithFocus = isFirstResponder ? window : nil
        DispatchQueue.main.async { [weak self] in self?.windowLeftWithFocus = nil }
        return super.resignFirstResponder()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window {
            if window === Self.windowAwaitingField {
                Self.windowAwaitingField = nil
                becomeFirstResponder()
            }
            onMoveToWindow?()
        } else if let old = windowLeftWithFocus {
            if let next = old.firstInTree({ $0 as? EscapableTextField }) { next.becomeFirstResponder() } else {
                Self.windowAwaitingField = old
                DispatchQueue.main.async { Self.windowAwaitingField = nil }
            }
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.key?.keyCode == .keyboardEscape }) {
            onEscape?()
            return
        }
        super.pressesBegan(presses, with: event)
    }
}

// MARK: - 快速打开、路径直达与全局搜索浮层

struct QuickOpenOverlay: View {
    let usesSidebar: Bool
    /// 卡片离屏幕左右边多远，连同安全区。起始页用同一份，点顶栏前后卡片在同一处（`StartPageView.cardMargins`）。
    let cardMargins: EdgeInsets
    /// 键盘高度：结果列表底部留出这么多，横屏时不被键盘整块挡住（审计第四节 P1）。
    var bottomKeyboardInset: CGFloat = 0
    @Environment(WindowModel.self) private var model

    private var rawQuery: String { model.addressQuery }
    private var isUneditedOriginal: Bool { !model.addressOriginal.isEmpty && rawQuery == model.addressOriginal }
    private var effectiveInput: String {
        isUneditedOriginal ? "" : rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var typedTextPrefix: Bool { effectiveInput.hasPrefix("%") }
    private var activeMode: QuickOpenMode { typedTextPrefix ? .text : model.quickOpenMode }
    private var searchNeedle: String {
        (typedTextPrefix ? String(effectiveInput.dropFirst()) : effectiveInput)
            .trimmingCharacters(in: .whitespaces)
    }

    /// 打了 `%` 的一直搜正文，换成搜文件名要连它一起去掉。
    private func choose(_ mode: QuickOpenMode) {
        if mode == .files, typedTextPrefix { model.addressQuery = String(effectiveInput.drop { $0 == "%" || $0 == " " }) }
        model.quickOpenMode = mode
    }

    var body: some View {
        let resolution: PathResolution = (!typedTextPrefix && !effectiveInput.isEmpty)
            ? model.resolvePath(effectiveInput)
            : .notFound
        let suggestedNew = (!typedTextPrefix && resolution == .notFound)
            ? model.suggestedNewDocumentPath(from: effectiveInput)
            : nil

        List {
            // 一直在最上面，输入以后也不收：搜到一半可以换一种搜法（作者定）
            Section {
                Picker("搜索范围", selection: Binding(get: { activeMode }, set: choose)) {
                    Text("文件名或路径").tag(QuickOpenMode.files)
                    Text("全部正文").tag(QuickOpenMode.text)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            // 结果挨着它：横屏手机弹着键盘时，剩下的地方不高
            .listSectionSpacing(searchNeedle.isEmpty ? .default : .custom(0))

            switch resolution {
            case .document(let path):
                PathHitRow(title: "打开文稿：\(WorkspacePath.name(of: path))", folder: model.displayParent(of: path), symbol: "arrow.right.doc.on.clipboard") {
                    model.endAddressEditing()
                    model.openFile(path)
                }

            case .folder(let folder):
                PathHitRow(title: "在文件树中定位：\(WorkspacePath.name(of: folder))", folder: model.displayParent(of: folder), symbol: "folder.fill") {
                    model.endAddressEditing()
                    model.revealInFileTree(folder, usesSidebar: usesSidebar)
                }

            case .settings(let place):
                PathHitRow(title: place == .main ? "打开设置" : "打开设置：\(model.title(of: place))", folder: place.parent.map(model.settingsMap.path), symbol: "gearshape.fill") {
                    model.presentSettings(at: place)
                }

            case .notFound:
                if let newPath = suggestedNew {
                    Section {
                        Button {
                            model.endAddressEditing()
                            model.createDocumentAtFullPath(newPath)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("新建并打开“\(WorkspacePath.name(of: newPath))”")
                                        .font(.body.weight(.medium))
                                    Text(model.displayParent(of: newPath))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "doc.badge.plus").foregroundStyle(.tint)
                            }
                            .wholeRowTappable()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if searchNeedle.isEmpty {
                if !model.recent.isEmpty {
                    Section {
                        ForEach(model.recent, id: \.self) { path in
                            DocumentRow(path: path) {
                                model.endAddressEditing()
                                model.openFile(path)
                            }
                        }
                    } header: {
                        Text("最近打开")
                            .foregroundStyle(Color.primary)
                            .listRowInsets(.leading, StartPageView.headingIndent)
                    }
                }
            } else if activeMode == .files, let places = model.searchSettings(searchNeedle) {
                let map = model.settingsMap
                if !places.isEmpty || resolution == .notFound {
                    Section {
                        if places.isEmpty {
                            Text("没有匹配的设置")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(places, id: \.self) { place in
                                Button { model.presentSettings(at: place) } label: {
                                    PageListLabel(title: map.title(of: place), folder: place.parent.map(map.path), symbol: "gearshape")
                                }
                                .documentRowInsets()
                            }
                        }
                    } header: {
                        ResultsHeader(count: "已找到\(places.count)项")
                    }
                }
            } else if activeMode == .files {
                let matches = model.searchFiles(searchNeedle)
                // 最上面已经写着打开哪一个，就不再说一项都没有：从链接里拷来的地址编过码，按名字是找不到的
                if !matches.isEmpty || resolution == .notFound {
                    Section {
                        if matches.isEmpty {
                            Text("没有匹配的文件")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(matches, id: \.self) { path in
                                DocumentRow(path: path) {
                                    model.endAddressEditing()
                                    model.openFile(path)
                                }
                            }
                        }
                    } header: {
                        ResultsHeader(count: "已找到\(matches.count)项")
                    }
                }
            } else {
                let hits = model.searchHits
                Section {
                    if hits.isEmpty && !model.isSearchingText {
                        Text("没有找到“\(searchNeedle)”")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(hits) { SearchHitRow(hit: $0) }
                    }
                } header: {
                    ResultsHeader(
                        count: "已找到\(hits.count)项" + (model.didSearchStopEarly ? "以上" : ""),
                        isSearching: model.isSearchingText, gaps: model.textSearchGaps
                    )
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("searchResults")
        // 顶部安全区已经包含地址栏（safeAreaBar），不再额外加一层留白，结果紧贴搜索框（审计第四节 P1）
        .contentMargins(.top, 4, for: .scrollContent)
        // 要自己给：列表直接铺在页面上，系统不留左右边距，卡片会顶到屏幕边（docs/pitfalls/layout-and-sizing.md）
        .contentMargins(.horizontal, cardMargins, for: .scrollContent)
        .contentMargins(.bottom, bottomKeyboardInset + 12, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .task(id: activeMode == .text ? TextSearchKey(needle: searchNeedle, unlisted: model.store.unlistedStages) : nil) {
            // 正文搜索：防抖、后台读盘、新输入取消旧任务（`WindowModel.updateTextSearchQuery`）。
            // 文件夹读完了、访问不到了，也再查一遍
            if activeMode == .text {
                model.updateTextSearchQuery(searchNeedle)
            }
        }
    }
}

private extension View {
    /// 列表里的 `.plain` 按钮只有文字和图标处点得到，不加的话空白处没有反应。
    func wholeRowTappable() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

/// 输入的正好是一条路径：列表最上面的一行，回车就到。
private struct PathHitRow: View {
    let title: String
    /// 在哪个文件夹里，设置写上一级
    let folder: String?
    let symbol: String
    let action: () -> Void

    var body: some View {
        Section {
            Button(action: action) {
                HStack(spacing: 12) {
                    Image(systemName: symbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                        if let folder {
                            Text(folder)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    Spacer()
                    Text("回车")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(.tint)
                }
                .wholeRowTappable()
            }
            .buttonStyle(.plain)
        }
    }
}

/// 全文搜索里的一篇，和大纲一样（作者定）：点它跳到第一处，点右边的箭头才展开、收起后面的几处。只有一处的没有箭头。
private struct SearchHitRow: View {
    let hit: TextHit
    @Environment(WindowModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if hit.others.isEmpty {
            document
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { model.expandedHits.contains(hit.path) },
                set: { if $0 { model.expandedHits.insert(hit.path) } else { model.expandedHits.remove(hit.path) } }
            )) {
                Group {
                    ForEach(hit.others) { line in
                        Button { open(line) } label: { underTitle(ExcerptText(excerpt: line.excerpt)) }
                    }
                    if hit.isCutOff {
                        underTitle(Text("只列出前\(TextSearch.linesPerDocument)处").font(.subheadline).foregroundStyle(Color.secondary))
                    }
                }
                // 去掉系统给下一级加的缩进
                .listRowInsets(.leading, 0)
            } label: {
                document
            }
            // 写在标签里的不管用，要写在这儿
            .documentRowInsets()
        }
    }

    /// 展开出来的字和文件名、分隔线左边对齐，空出图标那么宽。字调到辅助功能那几档，系统让字绕着图标排，不空。
    @ViewBuilder
    private func underTitle(_ text: some View) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            text
        } else {
            Label { text } icon: { Image(systemName: "doc.text").hidden() }
        }
    }

    private var document: some View { DocumentRow(path: hit.path, excerpt: hit.first.excerpt) { open(hit.first) } }

    private func open(_ line: TextSearch.Line) {
        model.endAddressEditing()
        model.openFile(hit.path, atOneBasedLine: line.number)
    }
}

/// 结果上面那一条：右边写找到几项，左边不写名称（作者定）。
private struct ResultsHeader: View {
    let count: String
    var isSearching = false
    /// 哪些没查到，各一句。写在这里，排在结果后面要滚到底才看得见。
    var gaps: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                if isSearching { ProgressView().controlSize(.small) }
                Text(isSearching ? "正在查找…" : count)
                    .font(.subheadline)
            }
            if !gaps.isEmpty {
                Text(gaps.joined(separator: "\n"))
                    .font(.footnote)
            }
        }
        .fontWeight(.regular)
        .foregroundStyle(Color.secondary)
        .listRowInsets(.horizontal, StartPageView.headingIndent)
    }
}

/// 这几样变了就再查一遍正文。
private struct TextSearchKey: Equatable {
    let needle: String
    let unlisted: [IndexPart: DataStage]
}
