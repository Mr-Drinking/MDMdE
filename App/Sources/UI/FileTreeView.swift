// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 真实文件夹树面板（iPhone 浮层 Sheet 与 iPad 左侧边栏共用，docs/safari-tabs.md）。

import MarkdownCore
import SwiftUI
import UniformTypeIdentifiers

struct FileTreePanel: View {
    let isSheet: Bool
    let onDismiss: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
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
                                        RootWorkspaceRow(workspace: ws)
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
                .contentMargins(.top, isSheet ? 0 : 4, for: .scrollContent)
                .contentMargins(.bottom, 76, for: .scrollContent)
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
        .overlay(alignment: .bottom) {
            bottomToolbar
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        }
        .overlay(alignment: .top) {
            if isSheet, let toast = model.toastMessage {
                ToastPill(message: toast)
                    .padding(.top, 28)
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

    @ViewBuilder
    private var headerBar: some View {
        // 手机上拉浮层默认不显示「文件」标题，只保留紧凑关闭按钮；多选态或宽屏侧边栏正常展示标题。
        if !isSheet || model.isSelectingFiles || onDismiss != nil {
            HStack(spacing: 10) {
                if model.isSelectingFiles {
                    Text("已选择\(model.selectedFilePaths.count)项").font(.headline)
                } else if !isSheet {
                    Text("文件").font(.title3.bold())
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
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .accessibilityLabel("关闭文件树")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, isSheet ? 10 : 10)
            .padding(.bottom, isSheet && !model.isSelectingFiles ? 2 : 8)
        }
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

    @ViewBuilder
    private var bottomToolbar: some View {
        if model.isSelectingFiles {
            selectionBatchBar
        } else {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            model.isSelectingFiles = true
                            model.selectedFilePaths.removeAll()
                        }
                    } label: {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 19, weight: .medium))
                            .frame(width: 46, height: 46)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .accessibilityLabel("选择文件")

                    Spacer(minLength: 4)

                    // 统一“新建”入口：点一下弹出新建文件、新建文件夹、打开外部文件夹
                    Menu {
                        Button("新建文件", systemImage: "doc.badge.plus") {
                            model.requestCreateDocument()
                        }
                        Button("新建文件夹", systemImage: "folder.badge.plus") {
                            model.requestCreateFolder()
                        }
                        Divider()
                        Button("打开外部文件夹…", systemImage: "folder.badge.gearshape") {
                            model.requestOpenExternalFolder()
                        }
                    } label: {
                        Label("新建", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .frame(height: 46)
                            .contentShape(Capsule())
                    }
                    .tint(.primary)
                    .glassEffect(.regular.interactive(), in: Capsule())
                    .accessibilityLabel("新建")
                }
            }
        }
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

    private func batchButton(_ title: String, symbol: String, tint: Color = .primary, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                Text(title).font(.caption2)
            }
            .foregroundStyle(disabled ? Color.secondary.opacity(0.45) : tint)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

private struct RootWorkspaceRow: View {
    let workspace: WorkspaceRecord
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
                TreeRowsView(paths: model.store.children(of: path))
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
            .contextMenu {
                Button("新建文件", systemImage: "doc.badge.plus") { model.requestCreateDocument(in: path) }
                if workspace.origin != .appDocumentsLooseFiles {
                    Button("新建文件夹", systemImage: "folder.badge.plus") { model.requestCreateFolder(in: path) }
                }
                Button("刷新目录", systemImage: "arrow.clockwise") {
                    _ = model.store.rescanAllWorkspaces()
                    model.showToast("已刷新“\(path)”")
                }
                if workspace.isAppDocumentsFolder {
                    Divider()
                    Button("重命名", systemImage: "pencil") {
                        model.renameRequest = RenameRequest(path: path, isFolder: true)
                    }
                    Button("删除文件夹", systemImage: "trash", role: .destructive) {
                        model.pendingDeleteAppFolder = path
                    }
                } else if workspace.isExternalBookmark {
                    Divider()
                    Button("移除工作区", systemImage: "trash", role: .destructive) {
                        model.pendingRemoveWorkspace = path
                    }
                }
            }
        }
    }
}

private struct TreeRowsView: View {
    let paths: [String]
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var isRegularWidth: Bool { sizeClass == .regular }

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
            TreeRowsView(paths: model.store.children(of: path))
        } label: {
            HStack(spacing: 8) {
                if model.isSelectingFiles { selectionCheckbox(for: path) }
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
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", systemImage: "trash", role: .destructive) {
                withAnimation(.snappy(duration: 0.2)) { model.delete(paths: [path]) }
            }
            Button("重命名", systemImage: "pencil") {
                model.renameRequest = RenameRequest(path: path, isFolder: true)
            }
            .tint(.orange)
        }
        .contextMenu { folderContextMenu(path) }
    }

    private func fileRow(_ path: String) -> some View {
        let isCurrent = model.currentDocument == path
        let isFav = model.isFavorite(path)
        let isEditable = model.store.isEditableTextFile(path)

        return Button {
            if model.isSelectingFiles {
                toggleSelection(path)
            } else {
                model.openFile(path)
            }
        } label: {
            HStack(spacing: 8) {
                if model.isSelectingFiles { selectionCheckbox(for: path) }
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
        .contextMenu { fileContextMenu(path) }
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

    @ViewBuilder
    private func fileContextMenu(_ path: String) -> some View {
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

        if model.store.isEditableTextFile(path) {
            Button("打开预览", systemImage: "eye") {
                model.openFile(path, display: .preview)
            }
            Menu("打开方式", systemImage: "arrow.up.right.square") {
                Button("在当前标签页编辑", systemImage: "doc.text") { model.openFile(path, display: .edit) }
                Button("在新标签页中打开", systemImage: "plus.square.on.square") {
                    model.openFile(path, display: .edit, inNewTab: true)
                }
                if isRegularWidth {
                    Button("并排编辑与预览", systemImage: "rectangle.split.2x1") {
                        model.openFile(path, display: .split)
                    }
                }
            }
        } else {
            Button("按纯文本打开", systemImage: "doc.plaintext") {
                model.openFile(path, forcePlainText: true)
            }
        }

        Button(
            model.isFavorite(path) ? "取消收藏" : "加入收藏",
            systemImage: model.isFavorite(path) ? "star.slash" : "star"
        ) {
            model.toggleFavorite(path)
        }

        Divider()

        Button("拷贝路径", systemImage: "doc.on.clipboard") {
            UIPasteboard.general.string = WorkspacePath.relative(path)
            model.showToast("已拷贝路径：\(WorkspacePath.relative(path))")
        }

        Divider()

        Button("重命名", systemImage: "pencil") {
            model.renameRequest = RenameRequest(path: path, isFolder: false)
        }
        Button("删除", systemImage: "trash", role: .destructive) {
            withAnimation(.snappy(duration: 0.2)) { model.delete(paths: [path]) }
        }
    }

    @ViewBuilder
    private func folderContextMenu(_ path: String) -> some View {
        ControlGroup {
            Button("拷贝", systemImage: "doc.on.doc") {
                model.activeSheet = .folderPicker(mode: .copy, paths: [path])
            }
            Button("移动", systemImage: "folder") {
                model.activeSheet = .folderPicker(mode: .move, paths: [path])
            }
            Button("复制", systemImage: "plus.square.on.square") {
                model.duplicate(path: path)
            }
        }

        Button("新建文件", systemImage: "doc.badge.plus") { model.requestCreateDocument(in: path) }
        Button("新建文件夹", systemImage: "folder.badge.plus") { model.requestCreateFolder(in: path) }

        Divider()

        Button("拷贝路径", systemImage: "doc.on.clipboard") {
            UIPasteboard.general.string = WorkspacePath.relative(path)
            model.showToast("已拷贝路径：\(WorkspacePath.relative(path))")
        }

        Divider()

        Button("重命名", systemImage: "pencil") {
            model.renameRequest = RenameRequest(path: path, isFolder: true)
        }
        Button("删除", systemImage: "trash", role: .destructive) {
            withAnimation(.snappy(duration: 0.2)) { model.delete(paths: [path]) }
        }
    }
}
