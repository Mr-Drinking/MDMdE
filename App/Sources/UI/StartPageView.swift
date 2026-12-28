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
    let insets: ListPageInsets
    let onScroll: (ScrollChromeSample) -> Void
    @Environment(WindowModel.self) private var model

    private var page: StartPageView { StartPageView(usesSidebar: usesSidebar, insets: insets) }

    func makeUIViewController(context: Context) -> ListPageController {
        let controller = ListPageController(page, in: model)
        register(controller)
        return controller
    }

    func updateUIViewController(_ controller: ListPageController, context: Context) {
        controller.display(page, in: model)
        register(controller)
    }

    private func register(_ controller: ListPageController) {
        controller.onScroll = onScroll
        model.screen.startPage = { [weak controller] in controller }
    }
}

/// 起始页：系统的分组列表（作者定），上面是大标题「斟酌」和两张启动卡片。
struct StartPageView: View {
    let usesSidebar: Bool
    let insets: ListPageInsets
    @Environment(WindowModel.self) private var model

    /// 自己画的卡片（总览里的替身、文稿统计）的圆角：和 iOS 27 分组列表的分区一样大，连续曲率。
    static let cardCornerRadius: CGFloat = 26

    /// 大标题、标语和各分区的标题离卡片边多远，搜索页也用。都用这一个，左边对齐成一条线（作者定）。
    static let headingIndent: CGFloat = 4

    /// 起始页、搜索结果的卡片怎么摆。`safeArea`：左右的安全区（横屏刘海、iPad 浮动边栏）；`width`：去掉它们以后的宽度。最宽 720pt，再宽就居中。
    static func cardMargins(in width: CGFloat, safeArea: EdgeInsets, isRegularWidth: Bool) -> EdgeInsets {
        let margin = max(isRegularWidth ? 28 : 16, (width - 720) / 2)
        return EdgeInsets(top: 0, leading: safeArea.leading + margin, bottom: 0, trailing: safeArea.trailing + margin)
    }

    var body: some View {
        List {
            ICloudRecoverySection()

            // 大标题和标语放在标题区，不当成一行：列表的行都照圆角卡片裁，没有底色也裁，标语第一个字的左下角会被切掉
            // 两张卡片上下各占一行（作者定，2026-12-10）：并排时窄屏上「打开文件夹…」放不下
            Section {
                startAction("新建文稿", symbol: "square.and.pencil", tint: .blue) { model.requestCreateDocument() }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("斟酌")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("字斟句酌，纯Markdown写作。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .listRowInsets(EdgeInsets(top: 8, leading: Self.headingIndent, bottom: 13, trailing: 0))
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
                        .documentRowInsets()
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
        .listPage(insets)
    }

    /// 分区标题，右边可带「清除」。连上系统给的上下留白，正常字号下高 44pt，和系统 App 的一样；字调小了也不矮于 44pt，「清除」才好点。
    private func header(_ title: String, clear: (() -> Void)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).accessibilityAddTraits(.isHeader)
            Spacer()
            if let clear {
                // 点按区盖满标题这一条，不小于 44pt（审计第四节 P2）。多出来的伸进留白里，不把标题撑高；
                // 字比点按区窄，要靠右放，居中的话离卡片右边就比标题离左边远
                Button("清除") { withAnimation(.snappy(duration: 0.2), clear) }
                    .font(.body)
                    .frame(minWidth: 44, minHeight: 48, alignment: .trailing)
                    .contentShape(Rectangle())
                    .padding(.vertical, -14)
                    .accessibilityLabel("清除\(title)")
            }
        }
        .frame(minHeight: 24)
        // 系统默认两边都往里缩 20pt
        .listRowInsets(.horizontal, Self.headingIndent)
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

/// 起始页、搜索结果里的一篇文稿或一个文件夹。长按菜单就是文件面板里的那一份（作者定），要加减菜单项改那里。
struct DocumentRow: View {
    let path: WorkspacePath
    var isFolder = false
    var showsStar = false
    /// 名称、图标和星标都用次要颜色（找不到的、iCloud 用不了的）。
    var isDimmed = false
    /// 搜到的那一截正文，写在名称下面。
    var excerpt: TextSearch.Excerpt?
    let action: () -> Void
    @Environment(WindowModel.self) private var model

    var body: some View {
        Button(action: action) {
            PageListLabel(
                title: model.store.shown(path).name, folder: model.store.shown(path).parentAddress,
                symbol: isFolder ? "folder.fill" : "doc.text", isFolder: isFolder, showsStar: showsStar, isDimmed: isDimmed, excerpt: excerpt
            )
        }
        .anchoredContextMenu { anchor in
            if isFolder {
                FolderContextMenuItems(path: path, workspace: model.store.workspace(at: path), anchor: anchor)
            } else {
                FileContextMenuItems(path: path, anchor: anchor)
            }
        }
        .documentRowInsets()
    }
}

extension View {
    /// 文稿那一行上下各留 10pt，两行字高 60pt、带正文的三行高 80pt，照「备忘录」（作者定）。系统默认各留 15pt。
    func documentRowInsets() -> some View { listRowInsets(.vertical, 10) }
}

/// 一行的样子：图标、名称，下面一行灰色的文件夹图标加所在文件夹，搜正文时中间再有一行命中的字（照「备忘录」列表、搜索结果）。
struct PageListLabel: View {
    let title: String
    let folder: String?
    let symbol: String
    var isFolder = false
    var showsStar = false
    var isDimmed = false
    var excerpt: TextSearch.Excerpt?

    var body: some View {
        Label {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    // 用 Color.primary 而不是 .primary：按钮里的 .primary 跟着按钮的强调色走，文件名会变成蓝色
                    // 带正文的三层，文件名加粗、正文黑、文件夹灰（作者定）
                    Text(title)
                        .fontWeight(excerpt == nil ? nil : .semibold)
                        .foregroundStyle(isDimmed ? Color.secondary : Color.primary)
                        .lineLimit(1)
                    if let excerpt { ExcerptText(excerpt: excerpt) }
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

/// 搜到的那一截正文，命中的字加粗、用强调色。
struct ExcerptText: View {
    let excerpt: TextSearch.Excerpt
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Text(highlighted)
            .font(.subheadline)
            .foregroundStyle(Color.primary)
            // 字调到辅助功能那几档，一行放不下几个字，命中的字会露不出来
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
    }

    private var highlighted: AttributedString {
        var text = AttributedString(), end = excerpt.text.startIndex
        for match in excerpt.matches {
            var found = AttributedString(excerpt.text[match])
            found.font = .subheadline.weight(.semibold)
            found.foregroundColor = .accentColor
            text += AttributedString(excerpt.text[end..<match.lowerBound]) + found
            end = match.upperBound
        }
        return text + AttributedString(excerpt.text[end...])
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
