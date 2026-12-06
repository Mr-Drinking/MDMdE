// 「斟酌」起始页（欢迎页）：
//   · 照新版草图取代原有「只有文件树」模式，始终处于标签页体系内。
//   · 分组：标题「斟酌」→「启动（新建文件 / 打开文件夹 / 克隆 Git 仓库）」→「收藏」→「最近」→（如有）最近关闭的标签页。

import SwiftUI

struct StartPageView: View {
    let isRegularWidth: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                // 标题区：斟酌
                VStack(alignment: .leading, spacing: 4) {
                    Text("斟酌")
                        .font(.largeTitle.bold())
                    Text("Markdown 写作与版本管理工作区")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 8)

                // 一、启动（新建文件 / 打开文件夹 / 克隆 Git 仓库）
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("启动")

                    let columns = [GridItem(.adaptive(minimum: 205), spacing: 10)]

                    LazyVGrid(columns: columns, spacing: 10) {
                        startActionCard(
                            title: "新建文件",
                            subtitle: "在 \(Paths.name(of: model.targetFolderForNewItem)) 中创建 Markdown",
                            symbol: "square.and.pencil",
                            tint: .blue
                        ) {
                            model.createDocument()
                        }

                        startActionCard(
                            title: "打开文件夹",
                            subtitle: "挂载本机或 iCloud 工作区",
                            symbol: "folder.badge.plus",
                            tint: .indigo
                        ) {
                            model.activeSheet = .openFolder
                        }

                        startActionCard(
                            title: "克隆 Git 仓库",
                            subtitle: "通过 HTTPS 克隆并管理版本",
                            symbol: "arrow.triangle.branch",
                            tint: .orange
                        ) {
                            model.activeSheet = .cloneRepo
                        }
                    }
                }

                // 二、收藏
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("收藏")

                    if model.favorites.isEmpty {
                        emptyCard(text: "在文件树或文稿菜单中点击「收藏」，常用文稿会固定在这里。")
                    } else {
                        groupedCard {
                            ForEach(Array(model.favorites.enumerated()), id: \.element) { index, path in
                                HStack(spacing: 10) {
                                    DocumentRow(
                                        path: path,
                                        iconName: model.isFolder(path) ? "folder.fill" : "doc.text",
                                        iconColor: model.isFolder(path) ? .accentColor : .secondary
                                    ) {
                                        if model.isFolder(path) {
                                            model.revealInFileTree(path, isRegularWidth: isRegularWidth)
                                        } else {
                                            model.openDocument(path)
                                        }
                                    }

                                    Image(systemName: "star.fill")
                                        .font(.caption)
                                        .foregroundStyle(.yellow)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                                .contextMenu {
                                    if !model.isFolder(path) {
                                        Button("在新标签页中打开", systemImage: "plus.square.on.square") {
                                            model.openDocument(path, inNewTab: true)
                                        }
                                        Button("拷贝路径", systemImage: "doc.on.doc") {
                                            UIPasteboard.general.string = Paths.relative(path)
                                            model.showToast("已拷贝路径")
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

                // 三、最近
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        sectionHeader("最近")
                        Spacer()
                        if !model.recent.isEmpty {
                            Button("清空") {
                                withAnimation(.snappy(duration: 0.2)) {
                                    model.recent.removeAll()
                                }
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
                                DocumentRow(path: path) {
                                    model.openDocument(path)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                                .contextMenu {
                                    Button("在新标签页中打开", systemImage: "plus.square.on.square") {
                                        model.openDocument(path, inNewTab: true)
                                    }
                                    Button("在文件树中显示", systemImage: "sidebar.left") {
                                        model.revealInFileTree(path, isRegularWidth: isRegularWidth)
                                    }
                                    Button(
                                        model.isFavorite(path) ? "取消收藏" : "加入收藏",
                                        systemImage: model.isFavorite(path) ? "star.slash" : "star"
                                    ) {
                                        model.toggleFavorite(path)
                                    }
                                    Button("拷贝路径", systemImage: "doc.on.doc") {
                                        UIPasteboard.general.string = Paths.relative(path)
                                        model.showToast("已拷贝路径")
                                    }
                                }

                                if index + 1 < model.recent.count {
                                    Divider().padding(.leading, 44)
                                }
                            }
                        }
                    }
                }

                // 四、快捷进入 Git 仓库（与独立 Git 标签页呼应）
                if !model.gitWorkspaces.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeader("Git 仓库")
                        groupedCard {
                            ForEach(Array(model.gitWorkspaces.enumerated()), id: \.element.id) { index, ws in
                                let repo = model.gitRepos[ws.name]
                                Button {
                                    model.openGitTab(repo: ws.name)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "arrow.triangle.branch")
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.orange)
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(ws.name)
                                                .font(.body.weight(.medium))
                                                .foregroundStyle(.primary)
                                            Text("分支 \(repo?.currentBranch ?? "main") · \(repo?.totalChangeCount ?? 0) 项更改")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if let repo, repo.ahead > 0 || repo.behind > 0 {
                                            Text("↑\(repo.ahead) ↓\(repo.behind)")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if index + 1 < model.gitWorkspaces.count {
                                    Divider().padding(.leading, 50)
                                }
                            }
                        }
                    }
                }

                // 五、最近关闭的标签页
                if !model.recentlyClosed.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            sectionHeader("最近关闭的标签页")
                            Spacer()
                            Button("清除") {
                                withAnimation(.snappy(duration: 0.2)) {
                                    model.recentlyClosed.removeAll()
                                }
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }

                        groupedCard {
                            ForEach(Array(model.recentlyClosed.prefix(5).enumerated()), id: \.element.id) { index, tab in
                                Button {
                                    withAnimation(.snappy(duration: 0.22)) {
                                        model.reopenClosedTab(tab.id)
                                    }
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
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.primary)
            .padding(.leading, 4)
    }

    private func startActionCard(
        title: String,
        subtitle: String,
        symbol: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 36, height: 36)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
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
        VStack(spacing: 0) {
            content()
        }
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

/// 统一的文稿双行展示（主行文件名，副行所在目录头部截断），用于起始页、快速打开和引用列表。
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
                    Text(Paths.name(of: path))
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    let folder = Paths.parent(of: path)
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
