// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文件面板（窄屏常驻文件面板与宽屏边栏共用，docs/safari-tabs.md）：
//   · 标题「文件」用系统导航栏标题，「＋」是工具栏里的系统菜单（审计第二节第 4、6 条，第三节）；
//   · 节标题用 Section(_:isExpanded:) 的系统样式；边栏不铺不透明底色，由系统画玻璃；
//   · 长按菜单照「文件」App：顶行拷贝、移动、共享，不可用的项隐藏而不是变灰。

import MarkdownCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct FileTreePanel: View {
    let isSheet: Bool
    /// 列表不铺底色，由外面画玻璃（横屏手机的浮层边栏）
    var clearsBackground = false

    @Environment(WindowModel.self) private var model

    var body: some View {
        if isSheet {
            // 窄屏面板的导航栈和底部控制栏由 WorkspaceShell.PersistentFileSheet 提供
            // 标题与节标题「我的iPhone」的字左边对齐（作者要求）。系统画的标题只能在导航栏的边距处（13 mini 上 x=16），
            // 节标题的字在 x=36（模拟器量得），所以不设系统标题，在左上角自己放一行同样字号的字、往右挪 20pt。
            // 试过的不行（模拟器实测）：放在 .title 位置会被居中，系统还另起一行画大标题；
            // 留着系统标题再用 .toolbar(removing: .title)，标题没去掉，左上角的字反被挤到右边。
            // 这个导航栈不推入别的页面，不设系统标题没有别的影响
            fileList
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Text("文件")
                            .font(.largeTitle.bold())
                            // 不加的话工具栏只给这一项约 36pt 宽，字被裁掉一半
                            .fixedSize()
                            .padding(.leading, 20)
                            .accessibilityAddTraits(.isHeader)
                    }
                    .sharedBackgroundVisibility(.hidden)
                    toolbarContent
                }
        } else {
            fileList
                .navigationTitle("文件")
                .toolbar { toolbarContent }
        }
    }

    private var fileList: some View {
        ScrollViewReader { proxy in
            List(selection: Binding<String?>(
                get: { model.currentDocument },
                set: { _ in }
            )) {
                ForEach(WorkspaceKind.allCases) { kind in
                    let groupWorkspaces = model.store.workspaces(of: kind)
                    if kind == .local || !groupWorkspaces.isEmpty {
                        Section(sectionTitle(kind), isExpanded: Binding(
                            get: { model.isLocationSectionExpanded(kind) },
                            set: { model.setLocationSectionExpanded(kind, $0) }
                        )) {
                            if groupWorkspaces.isEmpty {
                                Button {
                                    model.requestOpenExternalFolder()
                                } label: {
                                    Label("打开文件夹…", systemImage: "folder")
                                }
                            } else {
                                ForEach(groupWorkspaces) { ws in
                                    RootWorkspaceRow(workspace: ws)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(isSheet || clearsBackground ? .hidden : .automatic)
            .refreshable {
                await model.shared.rescanAndCheckExternalModifications()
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
        .onDrop(of: [.folder, .fileURL], isTargeted: nil) { providers in
            handleDroppedFolders(providers)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("新建文稿", systemImage: "square.and.pencil") {
                    model.requestCreateDocument()
                }
                Button("新建文件夹", systemImage: "folder.badge.plus") {
                    model.requestCreateFolder()
                }
                Divider()
                Button("导入文件…", systemImage: "square.and.arrow.down") {
                    model.requestImportSingleFile()
                }
                Button("打开文件夹…", systemImage: "folder") {
                    model.requestOpenExternalFolder()
                }
            } label: {
                Label("新建", systemImage: "plus")
            }
        }
        // 窄屏的文件面板是常驻 sheet，往下拖就回到最低一档，不放关闭按钮（「查找」「地图」的面板也没有）
    }

    /// 「本机」用 Apple 的叫法「我的iPhone」「我的iPad」（审计第五节用词表）。
    private func sectionTitle(_ kind: WorkspaceKind) -> String {
        kind == .local ? "我的\(UIDevice.current.model)" : kind.displayTitle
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
}

private struct RootWorkspaceRow: View {
    let workspace: WorkspaceRecord
    @Environment(WindowModel.self) private var model

    var body: some View {
        let path = workspace.name

        if workspace.bookmarkNeedsReauth {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(workspace.name).lineLimit(1)
                    Text("暂时无法访问这个文件夹")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button("重新选择…") {
                    model.requestOpenExternalFolder(reauthWorkspaceID: workspace.id)
                }
                .buttonStyle(.bordered)
            }
            .swipeActions(edge: .trailing) {
                if workspace.isExternalBookmark {
                    Button("移除", systemImage: "minus.circle", role: .destructive) {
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
                    Text(workspace.name).lineLimit(1)
                } icon: {
                    Image(systemName: workspace.kind == .git ? "folder.badge.gearshape" : "folder")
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
                    Button("移除", systemImage: "minus.circle", role: .destructive) {
                        model.pendingRemoveWorkspace = path
                    }
                } else if workspace.isAppDocumentsFolder {
                    Button("删除", systemImage: "trash", role: .destructive) {
                        model.pendingDeleteAppFolder = path
                    }
                }
            }
        }
    }
}

private struct TreeRowsView: View {
    let paths: [String]
    @Environment(WindowModel.self) private var model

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
            Label {
                Text(WorkspacePath.name(of: path)).lineLimit(1)
            } icon: {
                Image(systemName: "folder")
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
                model.requestDelete([path])
            }
            Button("重新命名", systemImage: "pencil") {
                model.renameRequest = RenameRequest(path: path, isFolder: true)
            }
            .tint(.orange)
        }
    }

    private func fileRow(_ path: String) -> some View {
        let isCurrent = model.currentDocument == path
        let isFavorite = model.isFavorite(path)
        let isEditable = model.store.isEditableTextFile(path)

        return Button {
            model.openFileFromFileTree(path)
        } label: {
            Label {
                HStack(spacing: 6) {
                    Text(WorkspacePath.name(of: path)).lineLimit(1)
                    Spacer(minLength: 4)
                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("个人收藏")
                    }
                }
            } icon: {
                Image(systemName: isEditable ? "doc.text" : "doc")
            }
            .foregroundStyle(.primary)
            .fontWeight(isCurrent ? .semibold : .regular)
        }
        // 选择绑定是 String?，标签也要是可选类型才对得上（系统边栏的选中高亮）
        .tag(Optional(path))
        .id(path)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", systemImage: "trash", role: .destructive) {
                model.requestDelete([path])
            }
            Button("重新命名", systemImage: "pencil") {
                model.renameRequest = RenameRequest(path: path, isFolder: false)
            }
            .tint(.orange)
        }
        .contextMenu {
            FileContextMenuItems(path: path)
        }
    }
}

// MARK: - 文件夹长按菜单

private struct FolderContextMenuItems: View {
    let path: String
    let workspace: WorkspaceRecord?
    @Environment(WindowModel.self) private var model

    private var isRoot: Bool { workspace != nil }
    private var isLooseFiles: Bool { workspace?.origin == .appDocumentsLooseFiles }
    private var canRename: Bool { workspace == nil || workspace?.isAppDocumentsFolder == true }

    var body: some View {
        ControlGroup {
            if !isLooseFiles {
                Button("拷贝", systemImage: "doc.on.doc") {
                    model.copyFileTreeItem(path)
                }
            }
            if !isRoot {
                Button("移动", systemImage: "folder") {
                    model.requestMove([path])
                }
            }
            if !isLooseFiles, let url = model.fileURL(for: path) {
                ShareLink(item: url) {
                    Label("共享", systemImage: "square.and.arrow.up")
                }
            }
        }

        Section {
            Button("新建文稿", systemImage: "square.and.pencil") {
                model.requestCreateDocument(in: path)
            }
            if !isLooseFiles {
                Button("新建文件夹", systemImage: "folder.badge.plus") {
                    model.requestCreateFolder(in: path)
                }
            }
        }

        Section {
            if !isRoot {
                Button("复制", systemImage: "plus.square.on.square") {
                    model.duplicate(path: path)
                }
            }
            if canRename {
                Button("重新命名", systemImage: "pencil") {
                    model.renameRequest = RenameRequest(path: path, isFolder: true)
                }
            }
            Button(
                model.isFavorite(path) ? "从个人收藏中移除" : "添加到个人收藏",
                systemImage: model.isFavorite(path) ? "star.slash" : "star"
            ) {
                model.toggleFavorite(path)
            }
            Button("拷贝路径", systemImage: "link") {
                UIPasteboard.general.string = isRoot ? path : WorkspacePath.relative(path)
                model.showToast("已拷贝路径")
            }
        }

        if let workspace {
            if workspace.isExternalBookmark {
                Button("从列表中移除", systemImage: "minus.circle", role: .destructive) {
                    model.pendingRemoveWorkspace = path
                }
            } else if workspace.isAppDocumentsFolder {
                Button("删除", systemImage: "trash", role: .destructive) {
                    model.pendingDeleteAppFolder = path
                }
            }
        } else {
            Button("删除", systemImage: "trash", role: .destructive) {
                model.requestDelete([path])
            }
        }
    }
}

// MARK: - 文件长按菜单

private struct FileContextMenuItems: View {
    let path: String
    @Environment(WindowModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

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
            Button("移动", systemImage: "folder") {
                model.requestMove([path])
            }
            if let url = model.fileURL(for: path) {
                ShareLink(item: url) {
                    Label("共享", systemImage: "square.and.arrow.up")
                }
            }
        }

        Section {
            if isEditable {
                Button("在新标签页中打开", systemImage: "plus.square.on.square") {
                    model.openFile(path, display: .edit, inNewTab: true)
                }
                Button("预览", systemImage: "eye") {
                    model.openFile(path, display: .preview)
                }
                if horizontalSizeClass == .regular {
                    Button("并排编辑和预览", systemImage: "rectangle.split.2x1") {
                        model.openFile(path, display: .split, inNewTab: false)
                    }
                }
            } else {
                Button("快速查看", systemImage: "eye") {
                    model.openFile(path)
                }
                Button("作为纯文本打开", systemImage: "doc.plaintext") {
                    model.openFile(path, forcePlainText: true)
                }
            }
        }

        Section {
            Button("复制", systemImage: "plus.square.on.square") {
                model.duplicate(path: path)
            }
            Button("重新命名", systemImage: "pencil") {
                model.renameRequest = RenameRequest(path: path, isFolder: false)
            }
            Button(
                model.isFavorite(path) ? "从个人收藏中移除" : "添加到个人收藏",
                systemImage: model.isFavorite(path) ? "star.slash" : "star"
            ) {
                model.toggleFavorite(path)
            }
            Button("拷贝路径", systemImage: "link") {
                UIPasteboard.general.string = WorkspacePath.relative(path)
                model.showToast("已拷贝路径")
            }
        }

        Button("删除", systemImage: "trash", role: .destructive) {
            model.requestDelete([path])
        }
    }
}
