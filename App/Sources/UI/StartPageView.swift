// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 「斟酌」起始页（欢迎页，docs/safari-tabs.md）：
//   · 通过 StartPageSnapshotHost 托管纯内容视图，使标签页总览展示起始页真实实时截图（无顶栏/底栏套娃）；
//   · 大标题和副标题下方放操作卡片，空分区不显示；
//   · 底部不放版本号页脚（版本信息在「设置」的「关于斟酌」里）。

import MarkdownCore
import SwiftUI
import UIKit

/// 托管 StartPageView 的轻量容器，专门注册纯内容截图钩子，供标签页总览展示真实起始页截图。
struct StartPageSnapshotHost: UIViewControllerRepresentable {
    let usesSidebar: Bool
    let isRegularWidth: Bool
    let chromeTopInset: CGFloat
    let chromeBottomInset: CGFloat
    let topSafeArea: CGFloat
    let bottomSafeArea: CGFloat
    /// 左右安全区（横屏刘海、iPad 浮动边栏）：起始页铺满宽度，内容往里缩这么多。
    var leadingSafeArea: CGFloat = 0
    var trailingSafeArea: CGFloat = 0
    @Environment(WindowModel.self) private var model

    private func makeRootView() -> AnyView {
        AnyView(
            StartPageView(
                usesSidebar: usesSidebar,
                isRegularWidth: isRegularWidth,
                chromeTopInset: chromeTopInset,
                chromeBottomInset: chromeBottomInset,
                topSafeArea: topSafeArea,
                bottomSafeArea: bottomSafeArea,
                leadingSafeArea: leadingSafeArea,
                trailingSafeArea: trailingSafeArea
            )
            .environment(model)
            .preferredColorScheme(model.editorPreferences.theme.colorScheme)
        )
    }

    func makeUIViewController(context: Context) -> UIHostingController<AnyView> {
        let controller = UIHostingController(rootView: makeRootView())
        controller.safeAreaRegions = []
        controller.overrideUserInterfaceStyle = model.editorPreferences.theme.uiStyle
        controller.view.backgroundColor = .systemGroupedBackground
        registerProvider(for: controller)
        return controller
    }

    func updateUIViewController(_ controller: UIHostingController<AnyView>, context: Context) {
        controller.overrideUserInterfaceStyle = model.editorPreferences.theme.uiStyle
        controller.rootView = makeRootView()
        registerProvider(for: controller)
    }

    private func registerProvider(for controller: UIHostingController<AnyView>) {
        // 和编辑器、预览一样裁掉顶栏后面的留白，三种卡片的内容都从顶栏下方开始
        let cropTop = topSafeArea + chromeTopInset
        let cropBottom = bottomSafeArea + chromeBottomInset
        model.startPageSnapshotProvider = { [weak controller] quality in
            guard let view = controller?.view else { return nil }
            return TabContentSnapshotter.capture(view, croppingTop: cropTop, bottom: cropBottom, quality: quality)
        }
    }
}

/// 起始页：v0.1.3 的卡片式样子（作者要求换回，2026-12-09），但标题层级沿用 0.1.4 的（大标题「斟酌」、加大的分区标题），
/// 文案用按 Apple 用词调整后的；圆角加大到和系统分组列表一样（Liquid Glass）。
struct StartPageView: View {
    let usesSidebar: Bool
    let isRegularWidth: Bool
    var chromeTopInset: CGFloat = 56
    var chromeBottomInset: CGFloat = 72
    var topSafeArea: CGFloat = 0
    var bottomSafeArea: CGFloat = 0
    var leadingSafeArea: CGFloat = 0
    var trailingSafeArea: CGFloat = 0
    @Environment(WindowModel.self) private var model

    /// 卡片圆角：和 iOS 27 分组列表的分区一样大，连续曲率。
    static let cardCornerRadius: CGFloat = 26

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if model.shared.currentNotice != nil || model.shared.isICloudRecoveredAwaitingReload {
                    VStack(spacing: 8) {
                        NoticeBanner()
                        if model.shared.isICloudRecoveredAwaitingReload { ICloudRecoveryBannerView() }
                    }
                    .padding(.top, 4)
                }

                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("斟酌")
                            .font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                            .padding(.leading, 4)
                        Text("字斟句酌，纯Markdown写作。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            // 同下方分区标题，从卡片左缘向内缩进 20pt。
                            .padding(.leading, 20)
                    }

                    // 两张卡片上下各占一行（作者定，2026-12-10）：并排时窄屏上「打开文件夹…」放不下
                    VStack(spacing: 12) {
                        startActionCard(title: "新建文稿", symbol: "square.and.pencil", tint: .blue) {
                            model.requestCreateDocument()
                        }
                        startActionCard(title: "打开文件夹…", symbol: "folder.badge.plus", tint: .indigo) {
                            model.requestOpenExternalFolder()
                        }
                    }
                }
                .padding(.top, 8)

                if !model.favorites.isEmpty {
                    section(title: "个人收藏") {
                        groupedCard {
                            ForEach(Array(model.favorites.enumerated()), id: \.element) { index, path in
                                // 找不到的、iCloud 用不了时的 iCloud 收藏灰着，点了轻提示；长按照常能移除（修复重构计划 3E-6 第 4 件）。
                                // 文件暂时不在索引里时仍按上次确认的类型画图标，点击行为照旧看可用性。
                                let status = model.favoriteStatus(of: path)
                                let isFolder = model.shared.isFavoriteFolder(path)
                                StartPageDocumentRow(
                                    path: path,
                                    iconName: isFolder ? "folder.fill" : "doc.text",
                                    iconColor: isFolder && !status.isDimmed ? .accentColor : .secondary,
                                    showsStar: true,
                                    isDimmed: status.isDimmed
                                ) {
                                    model.openFavorite(path, usesSidebar: usesSidebar)
                                }
                                .accessibilityValue(Self.favoriteAccessibilityValue(status))
                                .contextMenu {
                                    if !isFolder && !status.isDimmed {
                                        Button("在新标签页中打开", systemImage: "plus.square.on.square") {
                                            model.openFile(path, inNewTab: true)
                                        }
                                    }
                                    Button("从个人收藏中移除", systemImage: "star.slash") {
                                        model.toggleFavorite(path)
                                    }
                                }
                                if index + 1 < model.favorites.count {
                                    rowDivider
                                }
                            }
                        }
                    }
                }

                if !model.recent.isEmpty {
                    section(title: "最近项目", clear: {
                        withAnimation(.snappy(duration: 0.2)) { model.recent.removeAll() }
                    }) {
                        groupedCard {
                            ForEach(Array(model.recent.enumerated()), id: \.element) { index, path in
                                let isDimmed = model.isICloudItemDimmed(path)
                                StartPageDocumentRow(path: path, isDimmed: isDimmed) {
                                    if model.store.isPossiblyPendingICloudPath(path) {
                                        model.showToast("正在连接iCloud，请稍候…")
                                    } else {
                                        model.openFile(path)
                                    }
                                }
                                .accessibilityValue(isDimmed ? "iCloud不可用" : "")
                                .contextMenu {
                                    if !isDimmed {
                                        Button("在新标签页中打开", systemImage: "plus.square.on.square") {
                                            model.openFile(path, inNewTab: true)
                                        }
                                        Button("在文件列表中显示", systemImage: usesSidebar ? "sidebar.left" : "folder") {
                                            model.revealInFileTree(path, usesSidebar: usesSidebar)
                                        }
                                        Button(
                                            model.isFavorite(path) ? "从个人收藏中移除" : "添加到个人收藏",
                                            systemImage: model.isFavorite(path) ? "star.slash" : "star"
                                        ) {
                                            model.toggleFavorite(path)
                                        }
                                    } else if model.isFavorite(path) {
                                        Button("从个人收藏中移除", systemImage: "star.slash") {
                                            model.toggleFavorite(path)
                                        }
                                    }
                                }
                                if index + 1 < model.recent.count {
                                    rowDivider
                                }
                            }
                        }
                    }
                }

                if !model.recentlyClosed.isEmpty {
                    let closed = Array(model.recentlyClosed.prefix(5))
                    section(title: "最近关闭的标签页", clear: {
                        withAnimation(.snappy(duration: 0.2)) { model.recentlyClosed.removeAll() }
                    }) {
                        groupedCard {
                            ForEach(Array(closed.enumerated()), id: \.element.id) { index, tab in
                                let isDimmed = tab.documentPath.map(model.isICloudItemDimmed) == true
                                Button {
                                    withAnimation(.snappy(duration: 0.22)) { model.reopenClosedTab(tab.id) }
                                } label: {
                                    StartPageRowLabel(
                                        title: model.title(of: tab),
                                        subtitle: model.subtitle(of: tab),
                                        iconName: model.kind(of: tab).symbol,
                                        iconColor: .secondary,
                                        showsStar: false,
                                        isDimmed: isDimmed
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityValue(isDimmed ? "iCloud不可用" : "")
                                if index + 1 < closed.count {
                                    rowDivider
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, isRegularWidth ? 28 : 16)
            .padding(.top, topSafeArea + chromeTopInset)
            .padding(.bottom, bottomSafeArea + chromeBottomInset + 24)
            .frame(maxWidth: .infinity)
            // 滚动视图铺满整个宽度（顶栏后面的边缘虚化才不会在两侧断掉），内容在安全区里居中
            .padding(.leading, leadingSafeArea)
            .padding(.trailing, trailingSafeArea)
        }
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    /// 分区：标题沿用 0.1.4 加大后的层级（同系统分组列表的「加大」分区标题），右边可带「清除」。
    private func section<Content: View>(
        title: String,
        clear: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let clear {
                    // 点按区不小于 44pt（审计第四节 P2）
                    Button("清除", action: clear)
                        .font(.body)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel("清除\(title)")
                }
            }
            // 同「文件」浏览页的「位置」「标签」，标题从卡片左缘向内缩进。
            .padding(.leading, 20)
            .frame(minHeight: 44)
            content()
        }
    }

    private func startActionCard(title: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 34, height: 34)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func groupedCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous))
    }

    private var rowDivider: some View {
        Divider().padding(.leading, 48)
    }

    /// 灰着的那几行给旁白读出为什么。
    private static func favoriteAccessibilityValue(_ status: FavoriteStatus) -> String {
        switch status {
        case .missing: "找不到"
        case .iCloudUnavailable: "iCloud不可用"
        case .available, .connectingICloud: ""
        }
    }
}

/// 起始页卡片里的一行文稿（v0.1.3 的样子）：图标、名称，下面一行灰色的所在文件夹。
private struct StartPageDocumentRow: View {
    let path: String
    var iconName: String = "doc.text"
    var iconColor: Color = .secondary
    var showsStar = false
    /// 名称和星标也用次要颜色（找不到的收藏）。
    var isDimmed = false
    let action: () -> Void
    @Environment(WindowModel.self) private var model

    var body: some View {
        Button(action: action) {
            StartPageRowLabel(
                title: WorkspacePath.name(of: path),
                subtitle: {
                    let folder = model.displayParent(of: path)
                    return folder.isEmpty ? nil : folder
                }(),
                iconName: iconName,
                iconColor: iconColor,
                showsStar: showsStar,
                isDimmed: isDimmed
            )
        }
        .buttonStyle(.plain)
    }
}

private struct StartPageRowLabel: View {
    let title: String
    let subtitle: String?
    let iconName: String
    let iconColor: Color
    let showsStar: Bool
    var isDimmed = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: iconName)
                .foregroundStyle(iconColor)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(isDimmed ? Color.secondary : Color.primary)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 0)
            if showsStar {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(isDimmed ? Color.secondary : Color.yellow)
                    .accessibilityLabel("个人收藏")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct DocumentRow: View {
    let path: String
    var iconName: String = "doc.text"
    let action: () -> Void
    @Environment(WindowModel.self) private var model

    var body: some View {
        Button(action: action) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    // 用 Color.primary 而不是 .primary：按钮里的 .primary 跟着按钮的强调色走，文件名会变成蓝色
                    Text(WorkspacePath.name(of: path))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    let folder = model.displayParent(of: path)
                    if !folder.isEmpty {
                        // 照「备忘录」列表：第二行是灰色的文件夹图标加所在文件夹
                        Label(folder, systemImage: "folder")
                            .labelStyle(InlineFolderLabelStyle())
                            .font(.subheadline)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
            } icon: {
                Image(systemName: iconName)
            }
        }
    }
}

/// 图标和文字紧挨着的一行小标签（列表行的副标题用），不走列表行的图标列。
private struct InlineFolderLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}
