// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 「斟酌」起始页（欢迎页，docs/safari-tabs.md）：
//   · 通过 StartPageSnapshotHost 托管纯内容视图，使标签页总览展示起始页真实实时截图（无顶栏/底栏套娃）；
//   · 系统 insetGrouped 列表，没有口号、没有解释性副标题，空分区不显示（审计第五节）；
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
    @Environment(WindowModel.self) private var model

    private func makeRootView() -> AnyView {
        AnyView(
            StartPageView(
                usesSidebar: usesSidebar,
                isRegularWidth: isRegularWidth,
                chromeTopInset: chromeTopInset,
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
        model.startPageSnapshotProvider = { [weak controller] in
            guard let view = controller?.view,
                  view.window != nil,
                  !view.isHidden,
                  view.bounds.width > 40,
                  view.bounds.height > 40
            else { return nil }
            let format = UIGraphicsImageRendererFormat()
            format.scale = min(max(view.traitCollection.displayScale, 1.0), 2.0)
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(bounds: view.bounds, format: format)
            return renderer.image { _ in
                view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
            }
        }
    }
}

/// 起始页：系统 insetGrouped 列表（审计第二节第 6 条、第五节）。单色符号，行标题用正文字号，没有内容的分区不显示。
struct StartPageView: View {
    let usesSidebar: Bool
    let isRegularWidth: Bool
    var chromeTopInset: CGFloat = 56
    var chromeBottomInset: CGFloat = 72
    var topSafeArea: CGFloat = 0
    var bottomSafeArea: CGFloat = 0
    @Environment(WindowModel.self) private var model

    var body: some View {
        GeometryReader { geometry in
            // 宽屏上正文列不超过 720pt，左右留白均分
            let sideMargin = max(0, (geometry.size.width - 720) / 2)
            List {
                Section {
                    Button {
                        model.requestCreateDocument()
                    } label: {
                        Label("新建文稿", systemImage: "square.and.pencil")
                    }
                    Button {
                        model.requestOpenExternalFolder()
                    } label: {
                        Label("打开文件夹…", systemImage: "folder")
                    }
                } header: {
                    Text("斟酌")
                        .font(.largeTitle.bold())
                        .foregroundStyle(.primary)
                        .textCase(nil)
                        .padding(.bottom, 6)
                        .accessibilityAddTraits(.isHeader)
                }

                if !model.favorites.isEmpty {
                    Section("个人收藏") {
                        ForEach(model.favorites, id: \.self) { path in
                            let isFolder = model.store.isFolder(path)
                            DocumentRow(path: path, iconName: isFolder ? "folder" : "doc.text") {
                                if isFolder {
                                    model.revealInFileTree(path, usesSidebar: usesSidebar)
                                } else {
                                    model.openFile(path)
                                }
                            }
                            .font(.headline)
                            .contextMenu {
                                if !isFolder {
                                    Button("在新标签页中打开", systemImage: "plus.square.on.square") {
                                        model.openFile(path, inNewTab: true)
                                    }
                                }
                                Button("从个人收藏中移除", systemImage: "star.slash") {
                                    model.toggleFavorite(path)
                                }
                            }
                        }
                    }
                }

                if !model.recent.isEmpty {
                    Section {
                        ForEach(model.recent, id: \.self) { path in
                            DocumentRow(path: path) { model.openFile(path) }
                                .font(.headline)
                                .contextMenu {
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
                                }
                        }
                    } header: {
                        sectionHeaderWithClear("最近项目") {
                            withAnimation(.snappy(duration: 0.2)) { model.recent.removeAll() }
                        }
                    }
                }

                if !model.recentlyClosed.isEmpty {
                    Section {
                        ForEach(model.recentlyClosed.prefix(5)) { tab in
                            Button {
                                withAnimation(.snappy(duration: 0.22)) { model.reopenClosedTab(tab.id) }
                            } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(model.title(of: tab))
                                            .font(.headline)
                                            .foregroundStyle(Color.primary)
                                            .lineLimit(1)
                                        if let sub = model.subtitle(of: tab) {
                                            Text(sub)
                                                .font(.subheadline)
                                                .foregroundStyle(Color.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.head)
                                        }
                                    }
                                } icon: {
                                    Image(systemName: model.kind(of: tab).symbol)
                                }
                            }
                        }
                    } header: {
                        sectionHeaderWithClear("最近关闭的标签页") {
                            withAnimation(.snappy(duration: 0.2)) { model.recentlyClosed.removeAll() }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .headerProminence(.increased)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .contentMargins(.top, topSafeArea + chromeTopInset, for: .scrollContent)
            .contentMargins(.bottom, bottomSafeArea + chromeBottomInset + 24, for: .scrollContent)
            // 窄屏用系统默认边距，分组才是带圆角的卡片（像「备忘录」）；设成 0 会让分组铺满整行、圆角消失
            .contentMargins(.horizontal, sideMargin > 0 ? sideMargin : nil, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
        }
        .ignoresSafeArea(.container, edges: [.top, .bottom])
    }

    /// 分区标题右侧的「清除」，点按区不小于 44pt（审计第四节 P2）。
    private func sectionHeaderWithClear(_ title: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button("清除", action: action)
                .font(.body)
                .textCase(nil)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityLabel("清除\(title)")
        }
    }
}

struct DocumentRow: View {
    let path: String
    var iconName: String = "doc.text"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    // 用 Color.primary 而不是 .primary：按钮里的 .primary 跟着按钮的强调色走，文件名会变成蓝色
                    Text(WorkspacePath.name(of: path))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    let folder = WorkspacePath.parent(of: path)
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
