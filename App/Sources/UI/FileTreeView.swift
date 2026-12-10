// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文件面板（窄屏常驻文件面板与宽屏边栏共用，docs/safari-tabs.md）：
//   · 宽屏边栏的标题「文件」用系统导航栏标题，「＋」是工具栏里的系统菜单（审计第二节第 4、6 条，第三节）；
//     窄屏常驻面板的「文件」是大标题，「＋」放大到 0.1.3 的 44pt（作者定，2026-12-10），见 sheetHeader；
//   · Git 仓库的图标照 0.1.3：实心、带齿轮、橙色；
//   · 节标题用 Section(_:isExpanded:) 的系统样式；边栏不铺不透明底色，由系统画玻璃；
//   · 长按菜单整体照 0.1.3（顶行拷贝、剪切、共享；在此处粘贴；打开时间线），用词按 Apple 的叫法，用不了的项隐藏而不是变灰；
//   · 向右滑出「收藏」，向左滑出「删除」「重新命名」。

import MarkdownCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct FileTreePanel: View {
    let isSheet: Bool
    /// 列表不铺底色，由外面画玻璃（横屏手机的浮层边栏）
    var clearsBackground = false
    /// 窄屏面板顶上「文件」那一行占的高度（nil = 完整的 60pt）。面板收在最低一档时是 0：
    /// 这一行一直占满的话，它加上底部控制栏比最低一档（80pt）高，系统把控制栏往下挤（回归测试量出偏了约 24pt）
    var sheetHeaderLayoutHeight: CGFloat?

    @Environment(WindowModel.self) private var model
    /// 窄屏面板的大标题收起了多少：0 = 列表在最顶上，1 = 已经收成顶栏中间的小标题（照系统大标题的收起方式）
    @State private var titleCollapse: CGFloat = 0

    var body: some View {
        if isSheet {
            // 窄屏面板的导航栈和底部控制栏由 WorkspaceShell.PersistentFileSheet 提供，导航栏一直藏着。
            // 标题「文件」和「＋」是面板内容的一部分（同「查找」的「我」和「＋」）：面板拉起来的过程中跟着列表一起渐显，
            // 收起时一起渐隐。原先在某个高度把整条导航栏加上或拿掉，「＋」的玻璃圆圈一下子冒出来，
            // 收起时控制栏还会往上跳约 20pt 再落回（作者对照「查找」的录屏指出，2026-12-10）。
            fileList
                .safeAreaBar(edge: .top) { sheetHeader }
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
            // 窄屏面板：顶栏下面再留 10pt 才是列表（静止时列表仍从 70pt 处开始）。这 10pt 不算在顶栏里：
            // 往上滚时边缘虚化只盖顶栏那 60pt，滚过栏底的行是清楚的，同系统导航栏（作者给的截图，2026-12-10）
            .safeAreaPadding(.top, isSheet ? 10 : 0)
            // 列表往上滚过大标题那么高（约 40pt）时大标题收完。量化到 0.05，只在这 40pt 里更新，滚动时不每帧重算整个列表
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                guard isSheet else { return 0 }
                let offset = geometry.contentOffset.y + geometry.contentInsets.top
                return (min(1, max(0, offset / 40)) * 20).rounded() / 20
            } action: { _, collapse in
                titleCollapse = collapse
            }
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
                newItemMenuItems
            } label: {
                Label("新建", systemImage: "plus")
            }
        }
    }

    /// 窄屏面板顶上的一行：标题「文件」和「＋」。
    /// 窄屏的文件面板是常驻 sheet，往下拖就回到最低一档，不放关闭按钮（「查找」「地图」的面板也没有）。
    private var sheetHeader: some View {
        // 列表在最顶上时是大标题；往上滚，大标题收成顶栏中间的小标题，「＋」不动，后面的列表被边缘虚化盖住，
        // 照系统导航栏大标题的收起方式（作者给的截图，2026-12-10）。没直接用系统导航栏：常驻面板收起时导航栏
        // 整条出现、消失，「＋」的玻璃会一下子冒出来，控制栏还会跳（0.1.7 改掉的问题），所以在面板内容里照着做。
        // 「＋」放大到 0.1.3 的尺寸：44pt 见方的玻璃圆钮、21pt 的符号（0.1.7 是 36pt、17pt）
        HStack(spacing: 8) {
            Text("文件")
                .font(.largeTitle.bold())
                .lineLimit(1)
                .opacity(1 - titleCollapse)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Menu {
                newItemMenuItems
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("新建")
        }
        // 位置照原来系统导航栏里的（13 mini 模拟器量的）：标题在导航栏边距处（x=16，作者要求挪回这里，2026-12-10），
        // 「＋」离右边 20pt，两者的中线离面板顶 38pt。顶栏到 60pt 为止，列表从 70pt 处开始（中间 10pt 见 fileList）
        .padding(.leading, 16)
        .padding(.trailing, 20)
        // 收起后的小标题：系统导航栏行内标题的字号（17pt 半粗），在整条宽度里居中，和「＋」同一条中线
        .overlay {
            Text("文件")
                .font(.headline)
                .lineLimit(1)
                .opacity(titleCollapse)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(height: 44)
        .padding(.top, 16)
        // 面板很矮时只少占地方、不挪位置：字照样画在顶上（这时是透明的），超出的部分不裁
        .frame(height: sheetHeaderLayoutHeight, alignment: .top)
    }

    @ViewBuilder
    private var newItemMenuItems: some View {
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
                    // Git 仓库用 0.1.3 的图标：实心、带齿轮、橙色（作者要求恢复，2026-12-10）；普通文件夹不动
                    if workspace.kind == .git {
                        Image(systemName: "folder.fill.badge.gearshape")
                            .foregroundStyle(.orange)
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
        .contextMenu {
            FileContextMenuItems(path: path)
        }
    }
}

// MARK: - 文件夹长按菜单
// 整体照 0.1.3（作者要求换回，2026-12-10）：拷贝、剪切、共享并排 → 粘贴、复制、新建、在“文件”中显示、收藏 →
// 打开 Git（根文件夹）或打开时间线 → 拷贝路径 → 重新命名、删除。用词按 Apple 的叫法；用不了的项隐藏，不变灰（HIG）。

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
                Button("剪切", systemImage: "scissors") {
                    model.cutFileTreeItem(path)
                }
            }
            if !isLooseFiles, let url = model.fileURL(for: path) {
                ShareLink(item: url) {
                    Label("共享", systemImage: "square.and.arrow.up")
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
                Button("复制", systemImage: "plus.square.on.square") {
                    model.duplicate(path: path)
                }
            }
            Button("新建文稿", systemImage: "square.and.pencil") {
                model.requestCreateDocument(in: path)
            }
            if !isLooseFiles {
                Button("新建文件夹", systemImage: "folder.badge.plus") {
                    model.requestCreateFolder(in: path)
                }
            }
            Button("在“文件”中显示", systemImage: "folder") {
                model.revealInFilesApp(path)
            }
            FavoriteMenuButton(path: path)
        }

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

        Section {
            Button("拷贝路径", systemImage: "link") {
                UIPasteboard.general.string = isRoot ? path : WorkspacePath.relative(path)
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
}

// MARK: - 文件长按菜单
// 整体照 0.1.3（作者要求换回，2026-12-10），去掉「打开方式」「预览」，加上收藏：拷贝、剪切、共享并排 →
// 在“文件”中显示、收藏 → 粘贴、复制、新建 → 打开时间线 → 拷贝路径 → 重新命名、删除。

private struct FileContextMenuItems: View {
    let path: String
    @Environment(WindowModel.self) private var model

    private var parentFolder: String { WorkspacePath.parent(of: path) }
    private var parentIsLooseFiles: Bool {
        model.store.workspace(named: parentFolder)?.origin == .appDocumentsLooseFiles
    }

    var body: some View {
        ControlGroup {
            Button("拷贝", systemImage: "doc.on.doc") {
                model.copyFileTreeItem(path)
            }
            Button("剪切", systemImage: "scissors") {
                model.cutFileTreeItem(path)
            }
            if let url = model.fileURL(for: path) {
                ShareLink(item: url) {
                    Label("共享", systemImage: "square.and.arrow.up")
                }
            }
        }

        Section {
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
            Button("复制", systemImage: "plus.square.on.square") {
                model.duplicate(path: path)
            }
            Button("新建文稿", systemImage: "square.and.pencil") {
                model.requestCreateDocument(in: parentFolder)
            }
            if !parentIsLooseFiles {
                Button("新建文件夹", systemImage: "folder.badge.plus") {
                    model.requestCreateFolder(in: parentFolder)
                }
            }
        }

        Section {
            Button("打开时间线", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                model.openGitOrTimeline(for: path, isRoot: false)
            }
        }

        Section {
            Button("拷贝路径", systemImage: "link") {
                UIPasteboard.general.string = WorkspacePath.relative(path)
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
