// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文件面板（窄屏常驻文件面板与宽屏边栏共用，docs/safari-tabs.md）：
//   · 标题「文件」用系统导航栏标题，「＋」是工具栏里的系统菜单（审计第二节第 4、6 条，第三节），含新建文稿/文件夹与打开文件/文件夹；
//     「＋」新建时若「斟酌笔记」存在就建在其下，否则建在根目录，弹窗提示长按文件夹可用「在此处…」；
//     指定文件夹的新建与导入仍在长按菜单的「在此处…」（文件夹）、「在此目录…」（文件）里。打开是原地读写，导入是拷进 App；
//     窄屏常驻面板的标题是行内大标题，往下翻列表时整条导航栏收起、一往回翻就恢复（同「查找」，作者定，2026-12-10）；
//   · 窄屏分组列表的行分隔线按相邻两行里较浅的层级对齐（MarkdownCore.FileTreeSeparatorRules）；
//   · Git 仓库的图标照 0.1.3：实心、带齿轮、橙色；
//   · 节标题用 Section(_:isExpanded:) 的系统样式；边栏不铺不透明底色，由系统画玻璃；
//   · 长按菜单整体照 0.1.3（顶行拷贝、剪切、共享；在此处粘贴；打开时间线），用词按 Apple 的叫法，用不了的项隐藏而不是变灰；
//   · 向右滑出「收藏」，向左滑出「删除」「重新命名」。

import MarkdownCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct FileTreePanel: View {
    /// iOS `List(.sidebar)` 里 `DisclosureGroup` 每嵌套一层增加的缩进宽度（20pt，模拟器逐行实测）。
    nonisolated static let disclosureIndentStep: CGFloat = 20

    let isSheet: Bool
    /// 列表不铺底色，由外面画玻璃（横屏手机的浮层边栏）
    var clearsBackground = false

    @Environment(WindowModel.self) private var model

    var body: some View {
        if isSheet {
            // 窄屏常驻面板也用系统导航栏：「文件」是行内大标题（在导航栏边距处，和「＋」同一行），「＋」是工具栏里的系统按钮。
            // 往下翻列表时整条导航栏收起，一往回翻就恢复，不用回到顶（iOS 27 的 toolbarMinimizationBehavior，「查找」的效果）。
            // 大标题不再收成顶栏中间的小标题（0.1.8 照 0.1.3 截图做的）。面板拉起、收起时导航栏不加上、拿掉，
            // 整块导航栈跟着面板高度边淡出边变糊（WorkspaceShell.PersistentFileSheet）
            fileList
                .navigationTitle("文件")
                .toolbarTitleDisplayMode(.inlineLarge)
                .toolbar { toolbarContent }
                .toolbarMinimizationBehavior(.onScrollDown, for: .navigationBar)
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
                    let showsEmptyICloudSection = (kind == .iCloud && model.store.isICloudContainerAvailable)
                    if kind == .local || !groupWorkspaces.isEmpty || showsEmptyICloudSection {
                        Section(sectionTitle(kind), isExpanded: Binding(
                            get: { model.isLocationSectionExpanded(kind) },
                            set: { model.setLocationSectionExpanded(kind, $0) }
                        )) {
                            if groupWorkspaces.isEmpty {
                                if kind == .iCloud {
                                    Button {
                                        model.requestCreateInICloud(.folder)
                                    } label: {
                                        Label("新建文件夹", systemImage: "folder.badge.plus")
                                    }
                                    Button {
                                        model.requestCreateInICloud(.file)
                                    } label: {
                                        Label("新建文稿", systemImage: "square.and.pencil")
                                    }
                                } else {
                                    Button {
                                        model.requestOpenExternalFolder()
                                    } label: {
                                        Label("打开文件夹…", systemImage: "folder")
                                    }
                                }
                            } else {
                                let separatorOutdents = separatorOffsets(in: kind, workspaces: groupWorkspaces)
                                ForEach(groupWorkspaces) { ws in
                                    RootWorkspaceRow(workspace: ws, separatorOutdents: separatorOutdents)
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

    private func separatorOffsets(in kind: WorkspaceKind, workspaces: [WorkspaceRecord]) -> [String: Int] {
        guard isSheet, model.isLocationSectionExpanded(kind) else { return [:] }
        let reauthNames = Set(workspaces.filter(\.bookmarkNeedsReauth).map(\.name))
        return FileTreeSeparatorRules.outdentLevelsByPath(
            roots: workspaces.map(\.name),
            expanded: model.expanded,
            isFolder: { model.store.isFolder($0) },
            children: { model.store.children(of: $0) },
            canExpandRoot: { !reauthNames.contains($0) }
        )
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Section {
                    Button("新建文稿", systemImage: "square.and.pencil") {
                        model.requestCreateFromFileTreeToolbar(.file)
                    }
                    Button("新建文件夹", systemImage: "folder.badge.plus") {
                        model.requestCreateFromFileTreeToolbar(.folder)
                    }
                    if model.store.isICloudContainerAvailable {
                        Button("在iCloud新建文件夹", systemImage: "icloud") {
                            model.requestCreateInICloud(.folder)
                        }
                    }
                }
                Section {
                    // 打开：原地读写原件，不拷进 App。打开的文稿列在「外部文稿」下
                    Button("打开文件…", systemImage: "doc") {
                        model.requestOpenExternalFile()
                    }
                    Button("打开文件夹…", systemImage: "folder") {
                        model.requestOpenExternalFolder()
                    }
                }
            } label: {
                Label("添加", systemImage: "plus")
            }
        }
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
    let separatorOutdents: [String: Int]
    @Environment(WindowModel.self) private var model

    var body: some View {
        let path = workspace.name

        if workspace.bookmarkNeedsReauth {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(workspace.displayName).lineLimit(1)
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
                TreeRowsView(paths: model.store.children(of: path), separatorOutdents: separatorOutdents)
            } label: {
                Label {
                    HStack(spacing: 6) {
                        Text(workspace.displayName).lineLimit(1)
                        Spacer(minLength: 4)
                        ICloudStatusBadgeView(status: model.store.syncStatus(for: path))
                        if workspace.hasGitInsideICloudWarning {
                            Image(systemName: "exclamationmark.icloud")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .accessibilityLabel("包含Git仓库，在iCloud中同步可能导致损坏")
                        }
                    }
                } icon: {
                    // Git 仓库用 0.1.3 的图标：实心、带齿轮、橙色（作者要求恢复，2026-12-10）；普通文件夹不动
                    if workspace.kind == .git {
                        Image(systemName: "folder.fill.badge.gearshape")
                            .foregroundStyle(.orange)
                    } else if workspace.isExternalSingleFiles {
                        // 「外部文稿」不是一个真实的文件夹（原地打开的原件散在别处），不用文件夹图标（作者定，2026-12-12）
                        Image(systemName: "tray.full")
                    } else {
                        Image(systemName: "folder")
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.snappy(duration: 0.2)) {
                        model.setExpanded(path, !model.expanded.contains(path))
                    }
                }
                .anchoredContextMenu { anchor in
                    FolderContextMenuItems(path: path, workspace: workspace, anchor: anchor)
                }
            }
            .id(path)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if workspace.isExternalBookmark {
                    Button("移除", systemImage: "minus.circle", role: .destructive) {
                        model.pendingRemoveWorkspace = path
                    }
                } else if workspace.isManagedRootFolder {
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
    let separatorOutdents: [String: Int]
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
        let outdent = separatorOutdents[path] ?? 0
        return DisclosureGroup(isExpanded: Binding(
            get: { model.expanded.contains(path) },
            set: { model.setExpanded(path, $0) }
        )) {
            TreeRowsView(paths: model.store.children(of: path), separatorOutdents: separatorOutdents)
        } label: {
            Label {
                HStack(spacing: 6) {
                    Text(WorkspacePath.name(of: path)).lineLimit(1)
                    Spacer(minLength: 4)
                    ICloudStatusBadgeView(status: model.store.syncStatus(for: path))
                }
            } icon: {
                Image(systemName: "folder")
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.snappy(duration: 0.2)) {
                    model.setExpanded(path, !model.expanded.contains(path))
                }
            }
            .anchoredContextMenu { anchor in
                FolderContextMenuItems(path: path, workspace: nil, anchor: anchor)
            }
            .alignmentGuide(.listRowSeparatorLeading) { dimensions in
                dimensions[.listRowSeparatorLeading] - CGFloat(outdent) * FileTreePanel.disclosureIndentStep
            }
        }
        .id(path)
        .swipeActions(edge: .leading) {
            FavoriteSwipeButton(path: path)
        }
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
        let syncStatus = model.store.syncStatus(for: path)
        let outdent = separatorOutdents[path] ?? 0

        return Button {
            model.openFileFromFileTree(path)
        } label: {
            Label {
                HStack(spacing: 6) {
                    Text(WorkspacePath.name(of: path)).lineLimit(1)
                    Spacer(minLength: 4)
                    ICloudStatusBadgeView(status: syncStatus)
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
        .alignmentGuide(.listRowSeparatorLeading) { dimensions in
            dimensions[.listRowSeparatorLeading] - CGFloat(outdent) * FileTreePanel.disclosureIndentStep
        }
        // 选择绑定是 String?，标签也要是可选类型才对得上（系统边栏的选中高亮）
        .tag(Optional(path))
        .id(path)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .swipeActions(edge: .leading) {
            FavoriteSwipeButton(path: path)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", systemImage: "trash", role: .destructive) {
                model.requestDelete([path])
            }
            Button("重新命名", systemImage: "pencil") {
                model.renameRequest = RenameRequest(path: path, isFolder: false)
            }
            .tint(.orange)
        }
        .anchoredContextMenu { anchor in
            FileContextMenuItems(path: path, anchor: anchor)
        }
    }

}

private struct ICloudStatusBadgeView: View {
    let status: ICloudItemSyncStatus

    var body: some View {
        switch status {
        case .current:
            EmptyView()
        case .notDownloaded:
            Image(systemName: "icloud.and.arrow.down")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("尚未下载")
        case .outdated:
            Image(systemName: "icloud.and.arrow.down")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("云端有更新")
        case .downloading:
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel("正在下载")
        case .uploading:
            Image(systemName: "icloud.and.arrow.up")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("正在上传")
        case .hasConflict:
            Image(systemName: "exclamationmark.icloud.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .accessibilityLabel("存在冲突")
        case .error:
            Image(systemName: "icloud.slash")
                .font(.caption)
                .foregroundStyle(.red)
                .accessibilityLabel("同步出错")
        }
    }
}

// MARK: - 文件夹长按菜单
// 整体照 0.1.3（作者要求换回，2026-12-10）：拷贝、剪切、共享并排 → 粘贴、复制、在此处…、在“文件”中显示、收藏 →
// 打开 Git（根文件夹）或打开时间线 → 拷贝路径 → 重新命名、删除。用词按 Apple 的叫法；用不了的项隐藏，不变灰（HIG）。

private struct FolderContextMenuItems: View {
    let path: String
    let workspace: WorkspaceRecord?
    let anchor: ShareAnchor
    @Environment(WindowModel.self) private var model

    private var isRoot: Bool { workspace != nil }
    private var canTransfer: Bool { model.store.transferURL(for: path) != nil }
    private var canRename: Bool { workspace == nil || workspace?.isManagedRootFolder == true }
    private var isInICloud: Bool { model.store.isInICloudWorkspace(path) }

    var body: some View {
        ControlGroup {
            if canTransfer {
                Button("拷贝", systemImage: "doc.on.doc") {
                    model.copyFileTreeItem(path)
                }
            }
            if !isRoot {
                Button("剪切", systemImage: "scissors") {
                    model.cutFileTreeItem(path)
                }
            }
            if canTransfer {
                Button("共享", systemImage: "square.and.arrow.up") {
                    model.shareFileTreeItem(path, sourceView: anchor.view)
                }
            }
        }

        Section {
            if model.canPasteFileTreeItem(intoFolder: path) {
                Button("在此处粘贴", systemImage: "doc.on.clipboard") {
                    model.pasteFileTreeItem(intoFolder: path)
                }
            }
            if !isRoot {
                Button("移动到…", systemImage: "folder") {
                    model.requestMove([path])
                }
                Button("复制", systemImage: "plus.square.on.square") {
                    model.duplicate(path: path)
                }
            }
            AddItemsMenu(title: "在此处…", folder: path)
            if model.store.canRequestDownload(for: path) {
                Button("立即下载", systemImage: "icloud.and.arrow.down") {
                    model.requestDownloadICloudItem(path)
                }
            }
            Button("在“文件”中显示", systemImage: "folder") {
                model.revealInFilesApp(path)
            }
            FavoriteMenuButton(path: path)
        }

        if !isInICloud {
            Section {
                if isRoot {
                    Button("打开Git", systemImage: "arrow.triangle.branch") {
                        model.openGitOrTimeline(for: path, isRoot: true)
                    }
                } else {
                    Button("打开时间线", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                        model.openGitOrTimeline(for: path, isRoot: false)
                    }
                }
            }
        } else if workspace?.hasGitInsideICloudWarning == true {
            Section {
                Button("为何不提供Git", systemImage: "exclamationmark.icloud") {
                    model.openGitOrTimeline(for: path, isRoot: true)
                }
            }
        }

        Section {
            Button("拷贝路径", systemImage: "link") {
                UIPasteboard.general.string = model.copyablePath(of: path)
            }
        }

        Section {
            if canRename {
                Button("重新命名", systemImage: "pencil") {
                    model.renameRequest = RenameRequest(path: path, isFolder: true)
                }
            }
            if let workspace {
                if workspace.isExternalBookmark {
                    Button("从列表中移除", systemImage: "minus.circle", role: .destructive) {
                        model.pendingRemoveWorkspace = path
                    }
                } else if workspace.isManagedRootFolder {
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
}

// MARK: - 文件长按菜单
// 整体照 0.1.3（作者要求换回，2026-12-10），去掉「打开方式」「预览」，加上收藏：拷贝、剪切、共享并排 →
// 在“文件”中显示、收藏 → 粘贴、复制、在此目录… → 打开时间线 → 拷贝路径 → 重新命名、删除。

private struct FileContextMenuItems: View {
    let path: String
    let anchor: ShareAnchor
    @Environment(WindowModel.self) private var model

    private var parentFolder: String { WorkspacePath.parent(of: path) }
    private var isStandalone: Bool { model.store.isStandaloneFile(at: path) }

    var body: some View {
        ControlGroup {
            Button("拷贝", systemImage: "doc.on.doc") {
                model.copyFileTreeItem(path)
            }
            if !isStandalone {
                Button("剪切", systemImage: "scissors") {
                    model.cutFileTreeItem(path)
                }
            }
            if model.fileURL(for: path) != nil {
                Button("共享", systemImage: "square.and.arrow.up") {
                    model.shareFileTreeItem(path, sourceView: anchor.view)
                }
            }
        }

        Section {
            if model.store.canRequestDownload(for: path) {
                Button("立即下载", systemImage: "icloud.and.arrow.down") {
                    model.requestDownloadICloudItem(path)
                }
            }
            Button("在“文件”中显示", systemImage: "folder") {
                model.revealInFilesApp(path)
            }
            FavoriteMenuButton(path: path)
        }

        Section {
            if model.canPasteFileTreeItem(intoFolder: parentFolder) {
                Button("在此处粘贴", systemImage: "doc.on.clipboard") {
                    model.pasteFileTreeItem(intoFolder: parentFolder)
                }
            }
            if !isStandalone {
                Button("移动到…", systemImage: "folder") {
                    model.requestMove([path])
                }
            }
            Button("复制", systemImage: "plus.square.on.square") {
                model.duplicate(path: path)
            }
            AddItemsMenu(title: "在此目录…", folder: parentFolder)
        }

        if !model.store.isInICloudWorkspace(path) {
            Section {
                Button("打开时间线", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                    model.openGitOrTimeline(for: path, isRoot: false)
                }
            }
        }

        Section {
            Button("拷贝路径", systemImage: "link") {
                UIPasteboard.general.string = model.copyablePath(of: path)
            }
        }

        Section {
            Button("重新命名", systemImage: "pencil") {
                model.renameRequest = RenameRequest(path: path, isFolder: false)
            }
            Button("删除", systemImage: "trash", role: .destructive) {
                model.requestDelete([path])
            }
        }
    }
}

/// 长按菜单里的「在此处…」（文件夹）、「在此目录…」（文件所在的文件夹）：点进去新建或导入（作者定，2026-12-12）。
/// 导入是拷进这个文件夹，原件不动。「外部文稿」里不显示；「斟酌（根目录）」下不建、不导入文件夹。
private struct AddItemsMenu: View {
    let title: String
    let folder: String
    @Environment(WindowModel.self) private var model

    var body: some View {
        if model.canAddItems(in: folder) {
            let allowsFolders = model.canAddFolders(in: folder)
            Menu {
                Section {
                    Button("新建文稿", systemImage: "square.and.pencil") {
                        model.requestCreateDocument(in: folder)
                    }
                    if allowsFolders {
                        Button("新建文件夹", systemImage: "folder.badge.plus") {
                            model.requestCreateFolder(in: folder)
                        }
                    }
                }
                Section {
                    Button("导入文件…", systemImage: "square.and.arrow.down") {
                        model.requestImportFiles(into: folder)
                    }
                    if allowsFolders {
                        Button("导入文件夹…", systemImage: "square.and.arrow.down.on.square") {
                            model.requestImportFolder(into: folder)
                        }
                    }
                }
            } label: {
                Label(title, systemImage: "plus.circle")
            }
        }
    }
}

/// 添加到个人收藏 / 从个人收藏中移除。
private struct FavoriteMenuButton: View {
    let path: String
    @Environment(WindowModel.self) private var model

    var body: some View {
        let isFavorite = model.isFavorite(path)
        Button(
            isFavorite ? "从个人收藏中移除" : "添加到个人收藏",
            systemImage: isFavorite ? "star.slash" : "star"
        ) {
            model.toggleFavorite(path)
        }
    }
}

/// 向右滑出「收藏」（作者定：右滑收藏，左滑删除、重新命名，2026-12-10）。
private struct FavoriteSwipeButton: View {
    let path: String
    @Environment(WindowModel.self) private var model

    var body: some View {
        let isFavorite = model.isFavorite(path)
        Button(isFavorite ? "取消收藏" : "收藏", systemImage: isFavorite ? "star.slash.fill" : "star.fill") {
            model.toggleFavorite(path)
        }
        .tint(.yellow)
    }
}
