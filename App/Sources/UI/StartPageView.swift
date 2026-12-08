// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 「斟酌」起始页（欢迎页，docs/safari-tabs.md）：
//   · 通过 StartPageSnapshotHost 托管纯内容视图，使标签页总览展示起始页真实实时截图（无顶栏/底栏套娃）；
//   · 底部不放版本号页脚（版本信息统一收在「设置 -> 关于斟酌」中）。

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
    @Environment(AppModel.self) private var model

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

struct StartPageView: View {
    let usesSidebar: Bool
    let isRegularWidth: Bool
    var chromeTopInset: CGFloat = 56
    var chromeBottomInset: CGFloat = 72
    var topSafeArea: CGFloat = 0
    var bottomSafeArea: CGFloat = 0
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("斟酌")
                        .font(.largeTitle.bold())
                    Text("字斟句酌，纯Markdown写作")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 8)

                // 启动
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("启动")
                    let columns = [GridItem(.adaptive(minimum: 205), spacing: 10)]
                    LazyVGrid(columns: columns, spacing: 10) {
                        startActionCard(
                            title: "新建文件",
                            subtitle: "在\(WorkspacePath.name(of: model.targetFolderForNewItem))中创建Markdown",
                            symbol: "square.and.pencil",
                            tint: .blue
                        ) {
                            model.requestCreateDocument()
                        }

                        startActionCard(
                            title: "打开文件夹",
                            subtitle: "从“文件”挂载真实文件夹工作区",
                            symbol: "folder.badge.plus",
                            tint: .indigo
                        ) {
                            model.requestOpenExternalFolder()
                        }
                    }
                }

                // 收藏
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("收藏")
                    if model.favorites.isEmpty {
                        emptyCard(text: "在文件树或文稿菜单中点击“收藏”，常用文稿会固定在这里。")
                    } else {
                        groupedCard {
                            ForEach(Array(model.favorites.enumerated()), id: \.element) { index, path in
                                HStack(spacing: 10) {
                                    DocumentRow(
                                        path: path,
                                        iconName: model.store.isFolder(path) ? "folder.fill" : "doc.text",
                                        iconColor: model.store.isFolder(path) ? .accentColor : .secondary
                                    ) {
                                        if model.store.isFolder(path) {
                                            model.revealInFileTree(path, usesSidebar: usesSidebar)
                                        } else {
                                            model.openFile(path)
                                        }
                                    }
                                    Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                                .contextMenu {
                                    if !model.store.isFolder(path) {
                                        Button("在新标签页中打开", systemImage: "plus.square.on.square") {
                                            model.openFile(path, inNewTab: true)
                                        }
                                    }
                                    Button("取消收藏", systemImage: "star.slash", role: .destructive) {
                                        model.toggleFavorite(path)
                                    }
                                }
                                if index + 1 < model.favorites.count {
                                    Divider().padding(.leading, 44)
                                }
                            }
                        }
                    }
                }

                // 最近
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        sectionHeader("最近")
                        Spacer()
                        if !model.recent.isEmpty {
                            Button("清空") {
                                withAnimation(.snappy(duration: 0.2)) { model.recent.removeAll() }
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                    }
                    if model.recent.isEmpty {
                        emptyCard(text: "最近打开过的文稿会显示在这里。")
                    } else {
                        groupedCard {
                            ForEach(Array(model.recent.enumerated()), id: \.element) { index, path in
                                DocumentRow(path: path) { model.openFile(path) }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                    .contextMenu {
                                        Button("在新标签页中打开", systemImage: "plus.square.on.square") {
                                            model.openFile(path, inNewTab: true)
                                        }
                                        Button("在文件树中显示", systemImage: usesSidebar ? "sidebar.left" : "folder") {
                                            model.revealInFileTree(path, usesSidebar: usesSidebar)
                                        }
                                        Button(
                                            model.isFavorite(path) ? "取消收藏" : "加入收藏",
                                            systemImage: model.isFavorite(path) ? "star.slash" : "star"
                                        ) {
                                            model.toggleFavorite(path)
                                        }
                                    }
                                if index + 1 < model.recent.count {
                                    Divider().padding(.leading, 44)
                                }
                            }
                        }
                    }
                }

                // 最近关闭的标签页
                if !model.recentlyClosed.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            sectionHeader("最近关闭的标签页")
                            Spacer()
                            Button("清除") {
                                withAnimation(.snappy(duration: 0.2)) { model.recentlyClosed.removeAll() }
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                        groupedCard {
                            ForEach(Array(model.recentlyClosed.prefix(5).enumerated()), id: \.element.id) { index, tab in
                                Button {
                                    withAnimation(.snappy(duration: 0.22)) { model.reopenClosedTab(tab.id) }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: model.kind(of: tab).symbol)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 20)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(model.title(of: tab))
                                                .font(.body)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            if let sub = model.subtitle(of: tab) {
                                                Text(sub)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                    .truncationMode(.head)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if index + 1 < min(model.recentlyClosed.count, 5) {
                                    Divider().padding(.leading, 44)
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
        }
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        .scrollEdgeEffectHidden(true, for: .top)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title).font(.headline).foregroundStyle(.primary).padding(.leading, 4)
    }

    private func startActionCard(title: String, subtitle: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 36, height: 36)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func groupedCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func emptyCard(text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct DocumentRow: View {
    let path: String
    var iconName: String = "doc.text"
    var iconColor: Color = .secondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .foregroundStyle(iconColor)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(WorkspacePath.name(of: path))
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    let folder = WorkspacePath.parent(of: path)
                    if !folder.isEmpty {
                        Text(folder)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
