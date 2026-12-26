// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 「斟酌」起始页（欢迎页，docs/safari-tabs.md）：
//   · 通过 StartPageSnapshotHost 托管纯内容视图，使标签页总览展示起始页真实实时截图（无顶栏/底栏套娃）；
//   · 系统的分组列表：大标题和副标题下方放操作卡片，空分区不显示；行和长按菜单与搜索结果共用；
//   · 底部不放版本号页脚（版本信息在「设置」的「关于斟酌」里）。

import MarkdownCore
import SwiftUI
import UIKit

/// 托管 StartPageView 的轻量容器，专门注册纯内容截图钩子，供标签页总览展示真实起始页截图。
struct StartPageSnapshotHost: UIViewControllerRepresentable {
    let usesSidebar: Bool
    let cardMargins: EdgeInsets
    let chromeTopInset: CGFloat
    /// 横幅占掉多少，没有是 0。
    let noticeInset: CGFloat
    let chromeBottomInset: CGFloat
    let topSafeArea: CGFloat
    let bottomSafeArea: CGFloat
    @Environment(WindowModel.self) private var model

    private func makeRootView() -> AnyView {
        AnyView(
            StartPageView(
                usesSidebar: usesSidebar,
                cardMargins: cardMargins,
                chromeTopInset: chromeTopInset,
                noticeInset: noticeInset,
                chromeBottomInset: chromeBottomInset,
                topSafeArea: topSafeArea,
                bottomSafeArea: bottomSafeArea
            )
            .environment(model)
            .preferredColorScheme(model.editorPreferences.theme.colorScheme)
        )
    }

    func makeUIViewController(context: Context) -> UIHostingController<AnyView> {
        let controller = UIHostingController(rootView: makeRootView())
        // 上下的安全区由列表自己忽略，卡片离边多远从屏幕边算起（`cardMargins`）；留着左右的，横屏时系统才会让滚动条避开刘海
        controller.safeAreaRegions = .container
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
        model.screen.startPageView = { [weak controller] in controller?.view }
    }
}

/// 起始页：系统的分组列表（作者定），上面是大标题「斟酌」和两张启动卡片。
struct StartPageView: View {
    let usesSidebar: Bool
    /// 卡片离屏幕左右边多远，连同安全区。搜索结果用同一份，点顶栏前后卡片在同一处。
    let cardMargins: EdgeInsets
    let chromeTopInset: CGFloat
    /// 横幅占掉多少，没有是 0。
    let noticeInset: CGFloat
    let chromeBottomInset: CGFloat
    let topSafeArea: CGFloat
    let bottomSafeArea: CGFloat
    @Environment(WindowModel.self) private var model

    /// 自己画的卡片（总览里的替身、文稿统计）的圆角：和 iOS 27 分组列表的分区一样大，连续曲率。
    static let cardCornerRadius: CGFloat = 26

    /// 起始页、搜索结果的卡片怎么摆。`safeArea`：左右的安全区（横屏刘海、iPad 浮动边栏）；`width`：去掉它们以后的宽度。最宽 720pt，再宽就居中。
    static func cardMargins(in width: CGFloat, safeArea: EdgeInsets, isRegularWidth: Bool) -> EdgeInsets {
        let margin = max(isRegularWidth ? 28 : 16, (width - 720) / 2)
        return EdgeInsets(top: 0, leading: safeArea.leading + margin, bottom: 0, trailing: safeArea.trailing + margin)
    }

    var body: some View {
        List {
            if model.shared.isICloudRecoveredAwaitingReload {
                Section { ICloudRecoveryBannerView().modifier(BareRow()) }
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("斟酌")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                        .padding(.leading, 4)
                    Text("字斟句酌，纯Markdown写作。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        // 和分区标题对齐
                        .padding(.leading, 20)
                }
                .padding(.top, 8)
                .modifier(BareRow())
            }
            .listSectionSpacing(14)

            // 两张卡片上下各占一行（作者定，2026-12-10）：并排时窄屏上「打开文件夹…」放不下
            Section {
                startAction("新建文稿", symbol: "square.and.pencil", tint: .blue) { model.requestCreateDocument() }
            }
            .listSectionSpacing(12)
            Section {
                startAction("打开文件夹…", symbol: "folder.badge.plus", tint: .indigo) { model.requestOpenExternalFolder() }
            }

            if !model.favorites.isEmpty {
                Section {
                    ForEach(model.favorites, id: \.self) { path in
                        // 找不到的、iCloud 用不了时的 iCloud 收藏灰着，点了轻提示；长按照常能移除（修复重构计划 3E-6 第 4 件）。
                        // 文件暂时不在索引里时仍按上次确认的类型画图标，点击行为照旧看可用性。
                        let status = model.favoriteStatus(of: path)
                        DocumentRow(
                            path: path, isFolder: model.shared.isFavoriteFolder(path), showsStar: true, isDimmed: status.isDimmed
                        ) {
                            model.openFavorite(path, usesSidebar: usesSidebar)
                        }
                        .accessibilityValue(Self.favoriteAccessibilityValue(status))
                    }
                } header: {
                    header("个人收藏")
                }
            }

            if !model.recent.isEmpty {
                Section {
                    ForEach(model.recent, id: \.self) { path in
                        let isDimmed = model.isICloudItemDimmed(path)
                        DocumentRow(path: path, isDimmed: isDimmed) { model.openFile(path) }
                            .accessibilityValue(isDimmed ? "iCloud不可用" : "")
                    }
                } header: {
                    header("最近项目") { model.recent.removeAll() }
                }
            }

            if !model.recentlyClosed.isEmpty {
                Section {
                    ForEach(model.recentlyClosed.prefix(5)) { tab in
                        let isDimmed = tab.documentPath.map(model.isICloudItemDimmed) == true
                        Button {
                            withAnimation(.snappy(duration: 0.22)) { model.reopenClosedTab(tab.id) }
                        } label: {
                            PageListLabel(
                                title: model.title(of: tab), folder: model.subtitle(of: tab),
                                symbol: model.kind(of: tab).symbol, isDimmed: isDimmed
                            )
                        }
                        .accessibilityValue(
                            isDimmed ? "iCloud不可用" : tab.currentPage.isPreviewTab ? model.kind(of: tab).label : ""
                        )
                    }
                } header: {
                    header("最近关闭的标签页") { model.recentlyClosed.removeAll() }
                }
            }
        }
        .listStyle(.insetGrouped)
        .headerProminence(.increased)
        // 界面用例按它区分这里和搜索结果里的同一篇
        .accessibilityIdentifier("startPage")
        // 顶栏和横幅分开让：顶栏用安全区，写进内容边距的话，停在最顶时系统也当成滚到了顶栏底下，大标题的字顶被虚化糊掉；
        // 横幅用内容边距，写进安全区的话，它出来、收起时，滚到中间的内容会跟着跳
        .safeAreaPadding(.top, topSafeArea + chromeTopInset)
        .contentMargins(.top, noticeInset, for: .scrollContent)
        .contentMargins(.bottom, bottomSafeArea + chromeBottomInset + 24, for: .scrollContent)
        .contentMargins(.horizontal, cardMargins, for: .scrollContent)
        .ignoresSafeArea([.container, .keyboard], edges: [.top, .bottom])
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    /// 分区标题，右边可带「清除」。
    private func header(_ title: String, clear: (() -> Void)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).accessibilityAddTraits(.isHeader)
            Spacer()
            if let clear {
                // 点按区不小于 44pt（审计第四节 P2）
                Button("清除") { withAnimation(.snappy(duration: 0.2), clear) }
                    .font(.body)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("清除\(title)")
            }
        }
        // 没有「清除」的也一样高
        .frame(minHeight: 44)
    }

    private func startAction(_ title: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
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
            }
        }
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

/// 列表里不要卡片底色、不留边距的一行：大标题、横幅。
private struct BareRow: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// 起始页、搜索结果里的一篇文稿或一个文件夹。长按菜单就是文件面板里的那一份（作者定），要加减菜单项改那里。
struct DocumentRow: View {
    let path: String
    var isFolder = false
    var showsStar = false
    /// 名称、图标和星标都用次要颜色（找不到的、iCloud 用不了的）。
    var isDimmed = false
    let action: () -> Void
    @Environment(WindowModel.self) private var model

    var body: some View {
        Button(action: action) {
            PageListLabel(
                title: WorkspacePath.name(of: path), folder: model.displayParent(of: path),
                symbol: isFolder ? "folder.fill" : "doc.text", isFolder: isFolder, showsStar: showsStar, isDimmed: isDimmed
            )
        }
        .anchoredContextMenu { anchor in
            if isFolder {
                FolderContextMenuItems(path: path, workspace: model.store.workspace(named: path), anchor: anchor)
            } else {
                FileContextMenuItems(path: path, anchor: anchor)
            }
        }
    }
}

/// 一行的样子：图标、名称，下面一行灰色的文件夹图标加所在文件夹（照「备忘录」列表）。
private struct PageListLabel: View {
    let title: String
    let folder: String?
    let symbol: String
    var isFolder = false
    var showsStar = false
    var isDimmed = false

    var body: some View {
        Label {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    // 用 Color.primary 而不是 .primary：按钮里的 .primary 跟着按钮的强调色走，文件名会变成蓝色
                    Text(title)
                        .foregroundStyle(isDimmed ? Color.secondary : Color.primary)
                        .lineLimit(1)
                    if let folder, !folder.isEmpty {
                        Label(folder, systemImage: "folder")
                            .labelStyle(InlineFolderLabelStyle())
                            .font(.subheadline)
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
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(isFolder && !isDimmed ? Color.accentColor : Color.secondary)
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
