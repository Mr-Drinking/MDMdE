// 文件树面板（同时作为 iPhone 浮层 Sheet 与 iPad 左侧边栏）：
//   · 按工作区分节（本机 / Git / iCloud），可收起并记住状态；文件夹用系统 DisclosureGroup 就地展开。
//   · 顶右带关闭钮（浮层态，照草图 ⊗ -> 关闭）；底栏包含：
//     [Git（轻点选择各根文件夹/仓库）] [选择（多选模式）] [新建文件（最后打开处）| 新建文件夹]。
//   · 文件与文件夹长按菜单严格对照手绘草图，顶部使用原生 ControlGroup(.palette) 三图标行 [拷贝 | 移动 | 共享]。

import SwiftUI
import UIKit

struct FileTreePanel: View {
    let isSheet: Bool
    let onDismiss: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var renameText = ""

    private var isRegularWidth: Bool { sizeClass == .regular }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            ScrollViewReader { proxy in
                List {
                    ForEach(WorkspaceKind.allCases) { kind in
                        Section(isExpanded: Binding(
                            get: { model.isLocationSectionExpanded(kind) },
                            set: { model.setLocationSectionExpanded(kind, $0) }
                        )) {
                            let groupWorkspaces = model.workspaces(of: kind)
                            if groupWorkspaces.isEmpty {
                                emptyLocationRow(kind)
                            } else {
                                ForEach(groupWorkspaces) { workspace in
                                    RootWorkspaceRow(workspace: workspace)
                                }
                            }
                        } header: {
                            locationSectionHeader(kind)
                        }
                    }
                }
                .listStyle(.sidebar)
                .onChange(of: model.revealTarget, initial: true) { _, target in
                    guard let target else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        withAnimation(.snappy(duration: 0.25)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                        model.revealTarget = nil
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomToolbar
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 10)
                .background {
                    LinearGradient(
                        colors: [
                            Color(.systemGroupedBackground).opacity(0.0),
                            Color(.systemGroupedBackground).opacity(0.85),
                            Color(.systemGroupedBackground),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(edges: .bottom)
                }
        }
        .background(Color(.systemGroupedBackground))
        // 重命名与删除工作区弹窗直接挂在文件树面板内，在 iPhone 浮层或 iPad 侧边栏里触发时绝不收起文件树
        .alert(
            model.renameRequest?.isFolder == true ? "重命名文件夹" : "重命名文稿",
            isPresented: Binding(
                get: { model.renameRequest != nil },
                set: { if !$0 { model.renameRequest = nil } }
            )
        ) {
            TextField("新名称", text: $renameText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("取消", role: .cancel) {
                model.renameRequest = nil
            }
            Button("确定") {
                if let req = model.renameRequest {
                    model.rename(path: req.path, to: renameText)
                }
                model.renameRequest = nil
            }
        } message: {
            if let req = model.renameRequest {
                Text("将「\(Paths.name(of: req.path))」改名为：")
            }
        }
        .onChange(of: model.renameRequest) { _, req in
            if let req {
                renameText = Paths.name(of: req.path)
            }
        }
        .confirmationDialog(
            "确定要删除「\(model.pendingDeleteWorkspace ?? "")」？",
            isPresented: Binding(
                get: { model.pendingDeleteWorkspace != nil },
                set: { if !$0 { model.pendingDeleteWorkspace = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = model.pendingDeleteWorkspace {
                let isGit = model.workspaceKind(for: target) == .git
                Button(isGit ? "删除仓库及本地副本" : "删除工作区", role: .destructive) {
                    withAnimation(.snappy(duration: 0.22)) {
                        model.deleteWorkspace(named: target)
                    }
                    model.pendingDeleteWorkspace = nil
                }
            }
            Button("取消", role: .cancel) {
                model.pendingDeleteWorkspace = nil
            }
        } message: {
            Text("该操作会移除工作区及其内部文件，已打开的相关标签页会自动回到起始页。")
        }
        // iPhone 文件树浮层内触发移动/拷贝/引用/导出时，直接叠在文件树浮层之上，不强行收起文件树
        .sheet(item: Binding<ActiveSheet?>(
            get: { isSheet ? model.activeSheet : nil },
            set: { if isSheet { model.activeSheet = $0 } }
        )) { sheet in
            fileTreeNestedSheet(sheet)
                .environment(model)
        }
    }

    @ViewBuilder
    private func fileTreeNestedSheet(_ sheet: ActiveSheet) -> some View {
        switch sheet {
        case .folderPicker(let mode, let paths):
            FolderPickerSheet(mode: mode, sourcePaths: paths)
        case .references(let path):
            ReferencesSheet(targetPath: path)
        case .exportDoc(let path):
            ExportSheet(documentPath: path)
        case .cloneRepo:
            CloneRepoSheet()
        case .openFolder:
            OpenFolderSheet()
        case .settings:
            SettingsSheet()
        case .outline:
            OutlineSheet()
        }
    }

    // MARK: 顶栏

    private var headerBar: some View {
        HStack(spacing: 10) {
            if model.isSelectingFiles {
                Text("已选择 \(model.selectedFilePaths.count) 项")
                    .font(.headline)
            } else {
                Text("文件")
                    .font(.title3.bold())
            }

            Spacer()

            if model.isSelectingFiles {
                Button("完成") {
                    withAnimation(.snappy(duration: 0.2)) {
                        model.isSelectingFiles = false
                        model.selectedFilePaths.removeAll()
                    }
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassEffect(.regular.interactive(), in: Capsule())
            } else if isSheet, let onDismiss {
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel("关闭文件树")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, isSheet ? 14 : 10)
        .padding(.bottom, 8)
    }

    private func locationSectionHeader(_ kind: WorkspaceKind) -> some View {
        let items = model.workspaces(of: kind)
        let gitChanges = kind == .git
            ? items.reduce(0) { $0 + (model.gitRepos[$1.name]?.totalChangeCount ?? 0) }
            : 0

        return HStack(spacing: 6) {
            Image(systemName: kind.symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(kind == .git ? .orange : .secondary)
            Text(kind.rawValue)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
            if kind == .git && gitChanges > 0 {
                Text("\(gitChanges)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)
            }
            Text("\(items.count)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .textCase(nil)
    }

    private func emptyLocationRow(_ kind: WorkspaceKind) -> some View {
        Button {
            if isSheet { model.showsFileTreeSheet = false }
            model.activeSheet = (kind == .git) ? .cloneRepo : .openFolder
        } label: {
            Label(
                kind == .git ? "克隆或添加 Git 仓库…" : "打开\(kind.rawValue)文件夹…",
                systemImage: kind == .git ? "arrow.down.circle" : "folder.badge.plus"
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: 底栏（Git / 选择 / [新建文件 | 新建文件夹] 或 多选批处理栏）

    @ViewBuilder
    private var bottomToolbar: some View {
        if model.isSelectingFiles {
            selectionBatchBar
        } else {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    // 1. Git 按钮：轻点列出各 Git 根文件夹，点选打开对应 Git 独立标签页
                    gitRootMenuButton

                    // 2. 选择（多选模式）
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            model.isSelectingFiles = true
                            model.selectedFilePaths.removeAll()
                        }
                    } label: {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 20, weight: .medium))
                            .frame(width: 48, height: 48)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .accessibilityLabel("选择文件")

                    Spacer(minLength: 4)

                    // 3. 新建文件（最后打开处）+ 新建文件夹
                    HStack(spacing: 2) {
                        Button {
                            model.createDocument()
                        } label: {
                            Image(systemName: "doc.badge.plus")
                                .font(.system(size: 20, weight: .medium))
                                .frame(width: 48, height: 48)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("在最后打开处新建文件")

                        Button {
                            model.createFolder()
                        } label: {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 20, weight: .medium))
                                .frame(width: 48, height: 48)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("新建文件夹")
                    }
                    .padding(.horizontal, 4)
                    .glassEffect(.regular.interactive(), in: Capsule())
                }
            }
        }
    }

    private var gitRootMenuButton: some View {
        let totalPending = model.gitRepos.values.reduce(0) { $0 + $1.totalChangeCount }

        return Menu {
            Section("选择 Git 根文件夹") {
                ForEach(model.gitWorkspaces) { ws in
                    let repo = model.gitRepos[ws.name]
                    let branch = repo?.currentBranch ?? "main"
                    let count = repo?.totalChangeCount ?? 0
                    Button {
                        model.openGitTab(repo: ws.name)
                    } label: {
                        Label("\(ws.name)（\(branch) · \(count) 项更改）", systemImage: "folder.fill")
                    }
                }
            }
            Divider()
            Button("克隆 Git 仓库…", systemImage: "arrow.down.circle") {
                model.showsFileTreeSheet = false
                model.activeSheet = .cloneRepo
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 48, height: 48)
                if totalPending > 0 {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 8, height: 8)
                        .offset(x: -10, y: 10)
                }
            }
        }
        .glassEffect(.regular.interactive(), in: Circle())
        .tint(.primary)
        .accessibilityLabel("打开 Git")
    }

    private var selectionBatchBar: some View {
        let selected = Array(model.selectedFilePaths)
        let disabled = selected.isEmpty

        return HStack(spacing: 0) {
            batchButton("拷贝", symbol: "doc.on.doc", disabled: disabled) {
                model.activeSheet = .folderPicker(mode: .copy, paths: selected)
            }
            batchButton("移动", symbol: "folder", disabled: disabled) {
                model.activeSheet = .folderPicker(mode: .move, paths: selected)
            }
            batchButton("共享", symbol: "square.and.arrow.up", disabled: disabled) {
                model.showToast("已准备共享 \(selected.count) 项")
            }
            batchButton("删除", symbol: "trash", tint: .red, disabled: disabled) {
                withAnimation(.snappy(duration: 0.22)) {
                    model.delete(paths: selected)
                    model.isSelectingFiles = false
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 48)
        .glassEffect(.regular.interactive(), in: Capsule())
    }

    private func batchButton(
        _ title: String,
        symbol: String,
        tint: Color = .primary,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                Text(title)
                    .font(.caption2)
            }
            .foregroundStyle(disabled ? Color.secondary.opacity(0.45) : tint)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

// MARK: - 根工作区 / Git 仓库行（同位置分组下并列，可就地展开、重命名、删除）

private struct RootWorkspaceRow: View {
    let workspace: Workspace
    @Environment(AppModel.self) private var model

    var body: some View {
        let path = workspace.name
        let repo = model.gitRepos[path]
        let changeCount = repo?.totalChangeCount ?? 0

        DisclosureGroup(isExpanded: Binding(
            get: { model.expanded.contains(path) },
            set: { model.setExpanded(path, $0) }
        )) {
            TreeRowsView(paths: model.children(of: path))
        } label: {
            HStack(spacing: 8) {
                if model.isSelectingFiles {
                    let checked = model.selectedFilePaths.contains(path)
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(checked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .font(.body)
                }
                Label {
                    HStack(spacing: 6) {
                        Text(workspace.name)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if workspace.kind == .git, let repo {
                            Text(repo.currentBranch)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                            if changeCount > 0 {
                                Text("\(changeCount)")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.18), in: Capsule())
                                    .foregroundStyle(.orange)
                            }
                        } else {
                            Text("\(model.children(of: path).count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: workspace.kind == .git ? "folder.fill.badge.gearshape" : "folder.fill")
                        .foregroundStyle(workspace.kind == .git ? Color.orange : Color.accentColor)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if model.isSelectingFiles {
                    if model.selectedFilePaths.contains(path) {
                        model.selectedFilePaths.remove(path)
                    } else {
                        model.selectedFilePaths.insert(path)
                    }
                } else {
                    withAnimation(.snappy(duration: 0.2)) {
                        model.setExpanded(path, !model.expanded.contains(path))
                    }
                }
            }
        }
        .id(path)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(workspace.kind == .git ? "删除仓库" : "删除", role: .destructive) {
                model.pendingDeleteWorkspace = path
            }
        }
        .contextMenu {
            // 默认 ControlGroup 在上下文菜单里渲染为「文件」App 同款三列「图标在上、文字在下」按钮
            ControlGroup {
                Button("拷贝", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = path
                    model.showToast("已拷贝路径：\(path)")
                }
                Button("在「文件」中显示", systemImage: "folder") {
                    model.showToast("将在系统「文件」App 中定位「\(path)」")
                }
                Button("共享", systemImage: "square.and.arrow.up") {
                    model.showToast("原型演示：打包共享「\(path)」")
                }
            }

            Button("新建文件", systemImage: "doc.badge.plus") {
                model.createDocument(in: path)
            }
            Button("新建文件夹", systemImage: "folder.badge.plus") {
                model.createFolder(in: path)
            }

            Divider()

            if workspace.kind == .git {
                Button("Git（仓库管理）", systemImage: "arrow.triangle.branch") {
                    model.openGitTab(repo: path, section: .changes)
                }
                Button("打开时间线", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                    model.openGitTab(repo: path, section: .history)
                }
            } else if workspace.kind == .local {
                Button("初始化 Git 仓库", systemImage: "arrow.triangle.branch") {
                    model.initializeGitRepository(for: path)
                }
            }

            Divider()

            Button("拷贝路径", systemImage: "doc.on.clipboard") {
                UIPasteboard.general.string = path
                model.showToast("已拷贝路径：\(path)")
            }

            Divider()

            Button("重命名", systemImage: "pencil") {
                model.renameRequest = RenameRequest(path: path, isFolder: true)
            }

            Button(
                workspace.kind == .git ? "删除仓库" : "删除工作区",
                systemImage: "trash",
                role: .destructive
            ) {
                model.pendingDeleteWorkspace = path
            }
        }
    }
}

// MARK: - 递归树行（文件夹与文稿 + 完整长按上下文菜单）

private struct TreeRowsView: View {
    let paths: [String]
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var renameText = ""

    private var isRegularWidth: Bool { sizeClass == .regular }

    var body: some View {
        ForEach(paths, id: \.self) { path in
            if model.isFolder(path) {
                folderRow(path)
            } else {
                fileRow(path)
            }
        }
    }

    private func folderRow(_ path: String) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { model.expanded.contains(path) },
            set: { model.setExpanded(path, $0) }
        )) {
            TreeRowsView(paths: model.children(of: path))
        } label: {
            HStack(spacing: 8) {
                if model.isSelectingFiles {
                    selectionCheckbox(for: path)
                }
                Label {
                    HStack {
                        Text(Paths.name(of: path))
                            .lineLimit(1)
                        Spacer()
                        if let status = model.gitBadge(for: path) {
                            Circle()
                                .fill(status.tint)
                                .frame(width: 6, height: 6)
                        }
                        Text("\(model.children(of: path).count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if model.isSelectingFiles {
                    toggleSelection(path)
                } else {
                    withAnimation(.snappy(duration: 0.2)) {
                        model.setExpanded(path, !model.expanded.contains(path))
                    }
                }
            }
        }
        .id(path)
        .contextMenu {
            folderContextMenu(path)
        }
    }

    private func fileRow(_ path: String) -> some View {
        let isCurrent = model.currentDocument == path
        let isFav = model.isFavorite(path)
        let gitStatus = model.gitBadge(for: path)

        return Button {
            if model.isSelectingFiles {
                toggleSelection(path)
            } else {
                model.openDocument(path)
            }
        } label: {
            HStack(spacing: 8) {
                if model.isSelectingFiles {
                    selectionCheckbox(for: path)
                }
                Label {
                    HStack(spacing: 6) {
                        Text(Paths.name(of: path))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if isFav {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(.yellow)
                        }
                        if let gitStatus {
                            Text(gitStatus.rawValue)
                                .font(.caption2.weight(.bold).monospaced())
                                .foregroundStyle(gitStatus.tint)
                        }
                    }
                } icon: {
                    Image(systemName: "doc.text")
                }
            }
            .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .fontWeight(isCurrent ? .semibold : .regular)
        }
        .id(path)
        .contextMenu {
            fileContextMenu(path)
        }
    }

    private func selectionCheckbox(for path: String) -> some View {
        let checked = model.selectedFilePaths.contains(path)
        return Image(systemName: checked ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(checked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .font(.body)
    }

    private func toggleSelection(_ path: String) {
        if model.selectedFilePaths.contains(path) {
            model.selectedFilePaths.remove(path)
        } else {
            model.selectedFilePaths.insert(path)
        }
    }

    // MARK: 文件长按菜单（对照 03_filetree_overlay.png 顶部方框）

    @ViewBuilder
    private func fileContextMenu(_ path: String) -> some View {
        // 顶行三列「图标在上、文字在下」按钮，对齐系统「文件」App：拷贝 | 移动 | 共享
        ControlGroup {
            Button("拷贝", systemImage: "doc.on.doc") {
                model.activeSheet = .folderPicker(mode: .copy, paths: [path])
            }
            Button("移动", systemImage: "folder") {
                model.activeSheet = .folderPicker(mode: .move, paths: [path])
            }
            Button("共享", systemImage: "square.and.arrow.up") {
                model.activeSheet = .exportDoc(path)
            }
        }

        Button("打开预览", systemImage: "eye") {
            model.openDocument(path, display: .preview)
        }

        Menu("打开方式", systemImage: "arrow.up.right.square") {
            Button("在当前标签页编辑", systemImage: "doc.text") {
                model.openDocument(path, display: .edit)
            }
            Button("在新标签页中打开", systemImage: "plus.square.on.square") {
                model.openDocument(path, display: .edit, inNewTab: true)
            }
            if isRegularWidth {
                Button("并排编辑与预览", systemImage: "rectangle.split.2x1") {
                    model.openDocument(path, display: .split)
                }
            }
            Divider()
            Button("用其他 App 打开…", systemImage: "square.and.arrow.up") {
                model.activeSheet = .exportDoc(path)
            }
        }

        Button("在「文件」中显示", systemImage: "folder.badge.gearshape") {
            model.showToast("将在系统「文件」App 中定位：\(Paths.relative(path))")
        }

        Button("查找文件引用", systemImage: "link") {
            model.activeSheet = .references(path)
        }

        Button(
            model.isFavorite(path) ? "取消收藏" : "加入收藏",
            systemImage: model.isFavorite(path) ? "star.slash" : "star"
        ) {
            model.toggleFavorite(path)
        }

        Divider()

        Button("打开时间线", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
            model.openTimeline(for: path)
        }

        Divider()

        Button("拷贝路径", systemImage: "doc.on.clipboard") {
            UIPasteboard.general.string = Paths.relative(path)
            model.showToast("已拷贝路径：\(Paths.relative(path))")
        }

        Divider()

        Button("重命名", systemImage: "pencil") {
            model.renameRequest = RenameRequest(path: path, isFolder: false)
        }

        Button("删除", systemImage: "trash", role: .destructive) {
            withAnimation(.snappy(duration: 0.2)) {
                model.delete(paths: [path])
            }
        }
    }

    // MARK: 文件夹长按菜单（对照 03b_folder_menu.png）

    @ViewBuilder
    private func folderContextMenu(_ path: String) -> some View {
        // 顶行三列「图标在上、文字在下」按钮，对齐系统「文件」App：拷贝 | 移动 | 共享
        ControlGroup {
            Button("拷贝", systemImage: "doc.on.doc") {
                model.activeSheet = .folderPicker(mode: .copy, paths: [path])
            }
            Button("移动", systemImage: "folder") {
                model.activeSheet = .folderPicker(mode: .move, paths: [path])
            }
            Button("共享", systemImage: "square.and.arrow.up") {
                model.showToast("原型演示：打包共享「\(Paths.name(of: path))」")
            }
        }

        Button("复制", systemImage: "plus.square.on.square") {
            model.duplicate(path: path)
        }

        Button("新建文件", systemImage: "doc.badge.plus") {
            model.createDocument(in: path)
        }

        Button("新建文件夹", systemImage: "folder.badge.plus") {
            model.createFolder(in: path)
        }

        Button("在「文件」中显示", systemImage: "folder.badge.gearshape") {
            model.showToast("将在系统「文件」App 中打开文件夹：\(path)")
        }

        Divider()

        Button("打开时间线", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
            model.openTimeline(for: path)
        }

        if model.isRootWorkspace(path) && model.workspaceKind(for: path) == .git {
            Button("Git（仓库管理）", systemImage: "arrow.triangle.branch") {
                model.openGitTab(repo: path)
            }
        }

        Divider()

        Button("拷贝路径", systemImage: "doc.on.clipboard") {
            UIPasteboard.general.string = Paths.relative(path)
            model.showToast("已拷贝路径：\(Paths.relative(path))")
        }

        Divider()

        Button("重命名", systemImage: "pencil") {
            model.renameRequest = RenameRequest(path: path, isFolder: true)
        }

        Button("删除", systemImage: "trash", role: .destructive) {
            withAnimation(.snappy(duration: 0.2)) {
                model.delete(paths: [path])
            }
        }
    }
}
