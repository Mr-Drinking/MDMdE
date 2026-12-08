// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 真实文件夹树面板（窄屏底栏上拉浮层与宽屏/横屏侧边栏共用，docs/safari-tabs.md）：
//   · 参考系统「查找」布局：顶栏左侧「文件」标题、右侧放大的纯图标圆形液态玻璃「+」菜单（含新建文件、新建文件夹、导入单个文件、打开外部文件夹）；
//   · 取消多选模式与底栏，长按文件/文件夹菜单顶部提供原生并排「拷贝 | 剪切 | 共享」。

import MarkdownCore
import SwiftUI
import UniformTypeIdentifiers

struct FileTreePanel: View {
    let isSheet: Bool
    let isRealRegularWidth: Bool
    let onDismiss: (() -> Void)?

    @Environment(AppModel.self) private var model
    @State private var renameText = ""
    @State private var createNameText = ""

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            ScrollViewReader { proxy in
                List {
                    ForEach(WorkspaceKind.allCases) { kind in
                        let groupWorkspaces = model.store.workspaces(of: kind)
                        if kind == .local || !groupWorkspaces.isEmpty {
                            Section(isExpanded: Binding(
                                get: { model.isLocationSectionExpanded(kind) },
                                set: { model.setLocationSectionExpanded(kind, $0) }
                            )) {
                                if groupWorkspaces.isEmpty {
                                    emptyLocationRow(kind)
                                } else {
                                    ForEach(groupWorkspaces) { ws in
                                        RootWorkspaceRow(
                                            workspace: ws,
                                            isRealRegularWidth: isRealRegularWidth
                                        )
                                    }
                                }
                            } header: {
                                locationSectionHeader(kind, count: groupWorkspaces.count)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(isSheet ? .hidden : .automatic)
                .contentMargins(.top, 4, for: .scrollContent)
                .contentMargins(.bottom, 20, for: .scrollContent)
                .refreshable {
                    _ = model.store.rescanAllWorkspaces()
                    await model.sessions.checkExternalModifications()
                }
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
        .overlay(alignment: .top) {
            if isSheet, let toast = model.toastMessage {
                ToastPill(message: toast)
                    .padding(.top, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            _ = model.store.rescanAllWorkspaces()
        }
        .animation(.snappy(duration: 0.24), value: model.toastMessage)
        .onDrop(of: [.folder, .fileURL], isTargeted: nil) { providers in
            handleDroppedFolders(providers)
        }
        .background {
            if !isSheet {
                Color(.systemGroupedBackground).ignoresSafeArea()
            }
        }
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
            Button("取消", role: .cancel) { model.renameRequest = nil }
            Button("确定") {
                if let req = model.renameRequest {
                    model.rename(path: req.path, to: renameText)
                }
                model.renameRequest = nil
            }
        } message: {
            if let req = model.renameRequest {
                Text("将“\(WorkspacePath.name(of: req.path))”改名为：")
            }
        }
        .onChange(of: model.renameRequest) { _, req in
            if let req { renameText = WorkspacePath.name(of: req.path) }
        }
        .alert(
            model.createItemRequest?.kind == .folder ? "新建文件夹" : "新建文件",
            isPresented: Binding(
                get: { isSheet && model.createItemRequest != nil },
                set: { if !$0 && isSheet { model.createItemRequest = nil } }
            )
        ) {
            TextField(model.createItemRequest?.defaultName ?? "名称", text: $createNameText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("取消", role: .cancel) { model.createItemRequest = nil }
            Button("创建") {
                if let req = model.createItemRequest {
                    model.createItemRequest = nil
                    model.confirmCreateItem(req, inputName: createNameText)
                }
            }
        } message: {
            if let req = model.createItemRequest {
                Text("在“\(WorkspacePath.name(of: req.folder))”中创建，留空将使用“\(req.defaultName)”。")
            }
        }
        .onChange(of: model.createItemRequest) { _, req in
            if req != nil { createNameText = "" }
        }
        .confirmationDialog(
            "从列表移除“\(model.pendingRemoveWorkspace ?? "")”？",
            isPresented: Binding(
                get: { model.pendingRemoveWorkspace != nil },
                set: { if !$0 { model.pendingRemoveWorkspace = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = model.pendingRemoveWorkspace {
                Button("移除工作区（保留磁盘原文件）", role: .destructive) {
                    withAnimation(.snappy(duration: 0.22)) {
                        model.removeWorkspace(named: target)
                    }
                    model.pendingRemoveWorkspace = nil
                }
            }
            Button("取消", role: .cancel) { model.pendingRemoveWorkspace = nil }
        } message: {
            Text("仅取消挂载该外部文件夹，不会删除磁盘上的原始文件。")
        }
        .confirmationDialog(
            "永久删除文件夹“\(model.pendingDeleteAppFolder ?? "")”？",
            isPresented: Binding(
                get: { model.pendingDeleteAppFolder != nil },
                set: { if !$0 { model.pendingDeleteAppFolder = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = model.pendingDeleteAppFolder {
                Button("删除文件夹及其全部内容", role: .destructive) {
                    withAnimation(.snappy(duration: 0.22)) {
                        model.deleteAppDocumentsWorkspace(named: target)
                    }
                    model.pendingDeleteAppFolder = nil
                }
            }
            Button("取消", role: .cancel) { model.pendingDeleteAppFolder = nil }
        } message: {
            Text("该文件夹位于“斟酌”根目录内，删除后无法恢复。")
        }
        .background {
            Color.clear
                .sheet(item: Binding<ActiveSheet?>(
                    get: { isSheet ? model.activeSheet : nil },
                    set: { if isSheet { model.activeSheet = $0 } }
                )) { sheet in
                    SheetRouter(sheet: sheet)
                        .environment(model)
                        .preferredColorScheme(model.editorPreferences.theme.colorScheme)
                }
        }
    }

    private func handleDroppedFolders(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.folder.identifier) {
                accepted = true
                provider.loadInPlaceFileRepresentation(forTypeIdentifier: UTType.folder.identifier) { url, _, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        model.mountFolder(url: url, replacingWorkspaceID: nil)
                    }
                }
            } else if provider.canLoadObject(ofClass: URL.self) {
                accepted = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        let accessed = url.startAccessingSecurityScopedResource()
                        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                        if accessed { url.stopAccessingSecurityScopedResource() }
                        if isDir {
                            model.mountFolder(url: url, replacingWorkspaceID: nil)
                        }
                    }
                }
            }
        }
        return accepted
    }

    /// 顶部栏：参考系统「查找」，左侧醒目标题、右侧放大的纯加号圆形玻璃按钮（无文字）。
    private var headerBar: some View {
        HStack(spacing: 12) {
            Text("文件")
                .font(.title2.bold())
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            Menu {
                Button("新建文件", systemImage: "doc.badge.plus") {
                    model.requestCreateDocument()
                }
                Button("新建文件夹", systemImage: "folder.badge.plus") {
                    model.requestCreateFolder()
                }
                Divider()
                Button("导入文件…", systemImage: "square.and.arrow.down") {
                    model.requestImportSingleFile()
                }
                Button("打开外部文件夹…", systemImage: "folder.badge.gearshape") {
                    model.requestOpenExternalFolder()
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .tint(.primary)
            .glassEffect(.regular.interactive(), in: Circle())
            .accessibilityLabel("新建")
        }
        .padding(.horizontal, 18)
        .padding(.top, isSheet ? 18 : 12)
        .padding(.bottom, 6)
    }

    private func locationSectionHeader(_ kind: WorkspaceKind, count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: kind.symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(kind == .git ? .orange : .secondary)
            Text(kind.rawValue)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
            Text("\(count)").font(.caption).foregroundStyle(.secondary)
        }
        .textCase(nil)
    }

    private func emptyLocationRow(_ kind: WorkspaceKind) -> some View {
        Button {
            model.requestOpenExternalFolder()
        } label: {
            Label("打开\(kind.rawValue)文件夹…", systemImage: "folder.badge.plus")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

private struct RootWorkspaceRow: View {
    let workspace: WorkspaceRecord
    let isRealRegularWidth: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        let path = workspace.name

        if workspace.bookmarkNeedsReauth {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(workspace.name).font(.body.weight(.medium))
                    Text("文件夹访问权限已失效，点此重新选择授权")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("重新授权") {
                    model.requestOpenExternalFolder(reauthWorkspaceID: workspace.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .swipeActions(edge: .trailing) {
                if workspace.isExternalBookmark {
                    Button("移除", role: .destructive) {
                        model.pendingRemoveWorkspace = path
                    }
                }
            }
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { model.expanded.contains(path) },
                set: { model.setExpanded(path, $0) }
            )) {
                TreeRowsView(
                    paths: model.store.children(of: path),
                    isRealRegularWidth: isRealRegularWidth
                )
            } label: {
                Label {
                    HStack(spacing: 6) {
                        Text(workspace.name)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("\(model.store.children(of: path).count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: workspace.kind == .git ? "folder.fill.badge.gearshape" : "folder.fill")
                        .foregroundStyle(workspace.kind == .git ? Color.orange : Color.accentColor)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.snappy(duration: 0.2)) {
                        model.setExpanded(path, !model.expanded.contains(path))
                    }
                }
                .contextMenu {
                    FolderContextMenuItems(path: path, workspace: workspace)
                }
            }
            .id(path)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if workspace.isExternalBookmark {
                    Button("移除", role: .destructive) {
                        model.pendingRemoveWorkspace = path
                    }
                } else if workspace.isAppDocumentsFolder {
                    Button("删除", role: .destructive) {
                        model.pendingDeleteAppFolder = path
                    }
                }
            }
        }
    }
}

private struct TreeRowsView: View {
    let paths: [String]
    let isRealRegularWidth: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(paths, id: \.self) { path in
            if model.store.isFolder(path) {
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
            TreeRowsView(
                paths: model.store.children(of: path),
                isRealRegularWidth: isRealRegularWidth
            )
        } label: {
            Label {
                HStack {
                    Text(WorkspacePath.name(of: path)).lineLimit(1)
                    Spacer()
                    Text("\(model.store.children(of: path).count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "folder.fill").foregroundStyle(.tint)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.snappy(duration: 0.2)) {
                    model.setExpanded(path, !model.expanded.contains(path))
                }
            }
            .contextMenu {
                FolderContextMenuItems(path: path, workspace: nil)
            }
        }
        .id(path)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", systemImage: "trash", role: .destructive) {
                withAnimation(.snappy(duration: 0.2)) { model.delete(paths: [path]) }
            }
            Button("重命名", systemImage: "pencil") {
                model.renameRequest = RenameRequest(path: path, isFolder: true)
            }
            .tint(.orange)
        }
    }

    private func fileRow(_ path: String) -> some View {
        let isCurrent = model.currentDocument == path
        let isFav = model.isFavorite(path)
        let isEditable = model.store.isEditableTextFile(path)

        return Button {
            model.openFileFromFileTree(path)
        } label: {
            Label {
                HStack(spacing: 6) {
                    Text(WorkspacePath.name(of: path)).lineLimit(1)
                    Spacer(minLength: 4)
                    if isFav {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                    }
                }
            } icon: {
                Image(systemName: isEditable ? "doc.text" : "doc")
            }
            .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .fontWeight(isCurrent ? .semibold : .regular)
        }
        .id(path)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", systemImage: "trash", role: .destructive) {
                withAnimation(.snappy(duration: 0.2)) { model.delete(paths: [path]) }
            }
            Button("重命名", systemImage: "pencil") {
                model.renameRequest = RenameRequest(path: path, isFolder: false)
            }
            .tint(.orange)
        }
        .contextMenu {
            FileContextMenuItems(path: path, isRealRegularWidth: isRealRegularWidth)
        }
    }
}

// MARK: - 文件夹长按菜单（拷贝/剪切/共享并排 → 粘贴/复制/新建/文件显示 → Git或时间线 → 拷贝路径 → 重命名/删除）

private struct FolderContextMenuItems: View {
    let path: String
    let workspace: WorkspaceRecord?
    @Environment(AppModel.self) private var model

    private var isRoot: Bool { workspace != nil }
    private var isLooseFiles: Bool { workspace?.origin == .appDocumentsLooseFiles }
    private var canRename: Bool { workspace == nil || workspace?.isAppDocumentsFolder == true }
    private var canDeleteOrRemove: Bool {
        workspace == nil || workspace?.isAppDocumentsFolder == true || workspace?.isExternalBookmark == true
    }

    var body: some View {
        ControlGroup {
            Button("拷贝", systemImage: "doc.on.doc") {
                model.copyFileTreeItem(path)
            }
            .disabled(isLooseFiles)

            Button("剪切", systemImage: "scissors") {
                model.cutFileTreeItem(path)
            }
            .disabled(isRoot)

            Button("共享", systemImage: "square.and.arrow.up") {
                model.shareFileTreeItem(path)
            }
            .disabled(isLooseFiles)
        }

        Divider()

        Button("在此处粘贴", systemImage: "doc.on.clipboard") {
            model.pasteFileTreeItem(intoFolder: path)
        }
        .disabled(!model.canPasteFileTreeItem(intoFolder: path))

        Button("复制", systemImage: "plus.square.on.square") {
            model.duplicate(path: path)
        }
        .disabled(isRoot)

        Button("新建文件", systemImage: "doc.badge.plus") {
            model.requestCreateDocument(in: path)
        }

        Button("新建文件夹", systemImage: "folder.badge.plus") {
            model.requestCreateFolder(in: path)
        }
        .disabled(isLooseFiles)

        Button("在「文件」中显示", systemImage: "folder") {
            model.revealInFilesApp(path)
        }

        Divider()

        if isRoot {
            Button("打开 Git", systemImage: "arrow.triangle.branch") {
                model.openGitOrTimeline(for: path, isRoot: true)
            }
        } else {
            Button("打开时间线", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                model.openGitOrTimeline(for: path, isRoot: false)
            }
        }

        Divider()

        Button("拷贝路径", systemImage: "link") {
            let displayPath = isRoot ? path : WorkspacePath.relative(path)
            UIPasteboard.general.string = displayPath
            model.showToast("已拷贝路径：\(displayPath)")
        }

        Divider()

        Button("重命名", systemImage: "pencil") {
            model.renameRequest = RenameRequest(path: path, isFolder: true)
        }
        .disabled(!canRename)

        Button(
            workspace?.isExternalBookmark == true ? "移除工作区" : "删除",
            systemImage: "trash",
            role: .destructive
        ) {
            if let workspace {
                if workspace.isExternalBookmark {
                    model.pendingRemoveWorkspace = path
                } else if workspace.isAppDocumentsFolder {
                    model.pendingDeleteAppFolder = path
                }
            } else {
                withAnimation(.snappy(duration: 0.2)) { model.delete(paths: [path]) }
            }
        }
        .disabled(!canDeleteOrRemove)
    }
}

// MARK: - 文件长按菜单（按模式拷贝/剪切/共享并排 → 预览/打开方式/文件显示 → 粘贴/复制/新建 → 时间线 → 拷贝路径 → 重命名/删除）

private struct FileContextMenuItems: View {
    let path: String
    let isRealRegularWidth: Bool
    @Environment(AppModel.self) private var model

    private var parentFolder: String { WorkspacePath.parent(of: path) }
    private var parentIsLooseFiles: Bool {
        model.store.workspace(named: parentFolder)?.origin == .appDocumentsLooseFiles
    }
    private var isEditable: Bool { model.store.isEditableTextFile(path) }

    var body: some View {
        ControlGroup {
            Button("拷贝", systemImage: "doc.on.doc") {
                model.copyFileTreeItem(path)
            }
            Button("剪切", systemImage: "scissors") {
                model.cutFileTreeItem(path)
            }
            Button("共享", systemImage: "square.and.arrow.up") {
                model.shareFileTreeItem(path)
            }
        }

        Divider()

        Button("打开「预览」", systemImage: "eye") {
            if isEditable {
                model.openFile(path, display: .preview)
            } else {
                model.openFile(path)
            }
        }

        Menu("打开方式", systemImage: "arrow.up.right.square") {
            if isEditable {
                Button("在当前标签页编辑", systemImage: "doc.text") {
                    model.openFile(path, display: .edit, inNewTab: false)
                }
                Button("在新标签页中打开", systemImage: "plus.square.on.square") {
                    model.openFile(path, display: .edit, inNewTab: true)
                }
                if isRealRegularWidth {
                    Button("并排编辑与预览", systemImage: "rectangle.split.2x1") {
                        model.openFile(path, display: .split, inNewTab: false)
                    }
                }
            } else {
                Button("快速查看", systemImage: "eye") {
                    model.openFile(path)
                }
                Button("按纯文本打开", systemImage: "doc.plaintext") {
                    model.openFile(path, forcePlainText: true)
                }
            }
            Divider()
            Button("用其他 App 打开", systemImage: "square.and.arrow.up.on.square") {
                model.shareFileTreeItem(path)
            }
        }

        Button("在「文件」中显示", systemImage: "folder") {
            model.revealInFilesApp(path)
        }

        Divider()

        Button("在此处粘贴", systemImage: "doc.on.clipboard") {
            model.pasteFileTreeItem(intoFolder: parentFolder)
        }
        .disabled(!model.canPasteFileTreeItem(intoFolder: parentFolder))

        Button("复制", systemImage: "plus.square.on.square") {
            model.duplicate(path: path)
        }

        Button("新建文件", systemImage: "doc.badge.plus") {
            model.requestCreateDocument(in: parentFolder)
        }

        Button("新建文件夹", systemImage: "folder.badge.plus") {
            model.requestCreateFolder(in: parentFolder)
        }
        .disabled(parentIsLooseFiles)

        Divider()

        Button("打开时间线", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
            model.openGitOrTimeline(for: path, isRoot: false)
        }

        Divider()

        Button("拷贝路径", systemImage: "link") {
            let rel = WorkspacePath.relative(path)
            UIPasteboard.general.string = rel
            model.showToast("已拷贝路径：\(rel)")
        }

        Divider()

        Button("重命名", systemImage: "pencil") {
            model.renameRequest = RenameRequest(path: path, isFolder: false)
        }

        Button("删除", systemImage: "trash", role: .destructive) {
            withAnimation(.snappy(duration: 0.2)) { model.delete(paths: [path]) }
        }
    }
}
