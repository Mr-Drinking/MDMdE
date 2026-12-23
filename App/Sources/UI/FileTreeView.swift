// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文件面板（窄屏常驻文件面板与宽屏边栏共用，docs/safari-tabs.md）：
//   · 标题「文件」用系统导航栏标题，「＋」是工具栏里的系统菜单（审计第二节第 4、6 条，第三节），含新建文稿/文件夹（随默认新建位置设置变化）、导入文件与打开文件夹；
//     「＋」新建时若对应位置的「斟酌笔记」存在就建在其下，否则建在根目录，弹窗提示长按文件夹可用「在此处…」；
//     指定文件夹的新建与导入仍在长按菜单的「在此处…」（文件夹）、「在此目录…」（文件）里，拷入选定的目录；
//     窄屏常驻面板的标题是行内大标题，往下翻列表时整条导航栏收起、一往回翻就恢复（同「查找」，作者定，2026-12-10）；
//   · 三个分区：本地工作区（Workspace/，含其中的本地 Git 仓库与根目录散文稿）、iCloud工作区（iCloud/，含根目录散文稿）、我的iPhone/我的iPad（iPhone/或iPad/，外部文件夹、外部 Git）；；
//   · 窄屏分组列表的行分隔线按相邻两行里较浅的层级对齐（MarkdownCore.FileTreeSeparatorRules）；
//   · 根文件夹图标：Git 仓库用橙色实心带齿轮文件夹，iCloud 用天蓝色实心带等距镂空云朵角标文件夹，普通文件夹用 folder；
//   · 当前打开的文稿行不加粗图标和文件名，仅靠系统原生单行选中颜色区分；文件夹行不可选，文稿行要显式打开（见 FileTreeFileRow）；
//     外接键盘的上下方向键只移动这个高亮，按回车才打开（修复重构计划 2B，Q1），平时高亮就在当前文稿上；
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
            // 列表的选中就是高亮（修复重构计划 2B，Q1）：外接键盘的上下方向键移动选中时只移动高亮，按回车才打开，
            // 不再一按方向键就打开（连开标签页、误弹图片和 PDF 的全屏预览）。点按一行照旧由行里的按钮打开
            List(selection: Binding<String?>(
                get: { model.fileTreeHighlight },
                // 列表自己清空选中（比如高亮的那一行被删掉）时不跟着清：同改前，高亮等当前文稿变了再回来
                set: { newPath in
                    guard let newPath else { return }
                    model.fileTreeHighlight = newPath
                }
            )) {
                ForEach(WorkspaceSection.allCases) { section in
                    let isFrozenICloudSection = (section == .iCloud && model.shared.isICloudFrozen)
                    let groupWorkspaces = model.store.displayedWorkspaces(in: section)
                    let looseFiles = model.store.displayedRootLooseFiles(in: section)
                    let isSectionEmpty = groupWorkspaces.isEmpty && looseFiles.isEmpty
                    let showsEmptySection = section == .workspace
                        || (section == .iCloud && (model.store.isICloudContainerAvailable || isFrozenICloudSection))
                    if !isSectionEmpty || showsEmptySection {
                        Section(isExpanded: Binding(
                            get: { model.isLocationSectionExpanded(section) },
                            set: { model.setLocationSectionExpanded(section, $0) }
                        )) {
                            if isFrozenICloudSection {
                                frozenICloudStatusRow
                            }
                            if isSectionEmpty {
                                if section == .iCloud && !isFrozenICloudSection && !model.store.acceptsNewICloudItems {
                                    // 还没扫完、列不出，不能当成空的
                                    Text(model.store.stage(of: .iCloud) == .waiting ? "正在连接iCloud…" : "暂时无法访问")
                                        .foregroundStyle(.secondary)
                                        .selectionDisabled(true)
                                } else if section == .iCloud && !isFrozenICloudSection {
                                    Button {
                                        model.requestCreateInICloud(.folder)
                                    } label: {
                                        Label("新建文件夹", systemImage: "folder.badge.plus")
                                    }
                                    .selectionDisabled(true)
                                    Button {
                                        model.requestCreateInICloud(.file)
                                    } label: {
                                        Label("新建文稿", systemImage: "square.and.pencil")
                                    }
                                    .selectionDisabled(true)
                                } else if section == .workspace {
                                    Button {
                                        model.requestCreateInLocalWorkspaceRoot(.folder)
                                    } label: {
                                        Label("新建文件夹", systemImage: "folder.badge.plus")
                                    }
                                    .selectionDisabled(true)
                                    Button {
                                        model.requestCreateInLocalWorkspaceRoot(.file)
                                    } label: {
                                        Label("新建文稿", systemImage: "square.and.pencil")
                                    }
                                    .selectionDisabled(true)
                                }
                            } else {
                                let separatorOutdents = separatorOffsets(
                                    in: section,
                                    workspaces: groupWorkspaces,
                                    looseFiles: looseFiles
                                )
                                ForEach(groupWorkspaces) { ws in
                                    RootWorkspaceRow(
                                        workspace: ws,
                                        separatorOutdents: separatorOutdents
                                    )
                                }
                                ForEach(looseFiles, id: \.self) { path in
                                    FileTreeFileRow(
                                        path: path,
                                        separatorOutdents: separatorOutdents
                                    )
                                }
                            }
                        } header: {
                            SectionHeader(
                                title: sectionTitle(section),
                                activities: model.shared.fileActivities.slow.filter { $0.rows.contains(.section(section)) }
                            )
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(isSheet || clearsBackground ? .hidden : .automatic)
            // 焦点在列表里时（外接键盘按 Tab 移进来）回车打开高亮的那一篇。命名弹窗、地址栏的输入框不在列表里，回车到不了这里
            .onKeyPress(.return) {
                model.openFileTreeHighlight() ? .handled : .ignored
            }
            // 当前文稿变了（打开别的文稿、切标签页、改名、删除）高亮回到当前文稿。方向键移开以后焦点离开列表，高亮留在原处，
            // 和「文件」App 的边栏一样；下次当前文稿变了再回来
            .onChange(of: model.currentDocument, initial: true) { _, current in
                model.fileTreeHighlight = current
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
                    if model.revealTarget == target {
                        model.revealTarget = nil
                    }
                }
            }
        }
        .onDrop(of: [.folder, .fileURL], isTargeted: nil) { providers in
            handleDroppedFolders(providers)
        }
    }

    @ViewBuilder
    private var frozenICloudStatusRow: some View {
        if model.shared.isICloudRecoveredAwaitingReload {
            HStack(spacing: 10) {
                Image(systemName: "arrow.clockwise.icloud.fill")
                    .foregroundStyle(.blue)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("iCloud已恢复")
                        .font(.subheadline.weight(.semibold))
                    Text(
                        model.shared.iCloudRecoveryKind == .accountChanged
                            ? "Apple账号已切换"
                            : "轻点重新载入以继续使用"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button {
                    Task { await model.shared.reloadFrozenICloudSessions() }
                } label: {
                    if model.shared.isReloadingFrozenICloud {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("重新载入")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(model.shared.isReloadingFrozenICloud)
            }
            .selectionDisabled(true)
            .onAppear { model.shared.markICloudRecoveryBannerDisplayed(in: model) }
        } else {
            HStack(spacing: 10) {
                Image(systemName: "icloud.slash.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("iCloud不可用")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("已暂停访问iCloud文稿，恢复后可重新载入")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .selectionDisabled(true)
        }
    }

    private func separatorOffsets(
        in section: WorkspaceSection,
        workspaces: [WorkspaceRecord],
        looseFiles: [String]
    ) -> [String: Int] {
        guard isSheet, model.isLocationSectionExpanded(section) else { return [:] }
        let reauthNames = Set(workspaces.filter(\.bookmarkNeedsReauth).map(\.name))
        return FileTreeSeparatorRules.outdentLevelsByPath(
            roots: workspaces.map(\.name) + looseFiles,
            expanded: model.expanded,
            isFolder: { model.store.isDisplayedFolder($0) },
            children: { model.store.displayedChildren(of: $0) },
            canExpandRoot: { model.store.isDisplayedFolder($0) && !reauthNames.contains($0) }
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
                }
                Section {
                    Button("导入文件…", systemImage: "square.and.arrow.down") {
                        model.requestImportDocument()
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

    /// 三个分区标题：本地工作区、iCloud工作区、我的iPhone / 我的iPad（作者定，2026-12-14）。
    private func sectionTitle(_ section: WorkspaceSection) -> String {
        section.sectionTitle(localDeviceName: model.store.localDevicePrefix)
    }

    private func handleDroppedFolders(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.folder.identifier) {
                accepted = true
                provider.loadInPlaceFileRepresentation(forTypeIdentifier: UTType.folder.identifier) { url, inPlace, _ in
                    // 只挂载系统原地授权的真实文件夹；非 inPlace 临时副本在回调结束后即销毁
                    guard let url, inPlace else { return }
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
        let isDimmed = model.isICloudItemDimmed(path)
        let syncStatus = isDimmed ? .current : model.store.syncStatus(for: path)
        let activity = model.fileActivities(on: path).first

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
            .id(path)
            .selectionDisabled(true)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if workspace.isExternalBookmark {
                    ConfirmedDeleteSwipeButton("移除", systemImage: "minus.circle") {
                        model.requestRemoveWorkspace(named: path)
                    }
                }
            }
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { model.expanded.contains(path) },
                set: { model.setExpanded(path, $0) }
            )) {
                TreeRowsView(
                    paths: model.store.displayedChildren(of: path),
                    separatorOutdents: separatorOutdents
                )
            } label: {
                Label {
                    HStack(spacing: 6) {
                        Text(workspace.displayName)
                            .foregroundStyle(isDimmed ? Color.secondary : Color.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        RowStatusView(activity: activity, isOpening: workspace.externalStage == .waiting, syncStatus: syncStatus)
                        if !isDimmed && workspace.hasGitInsideICloudWarning && syncStatus != .hasConflict {
                            Image(systemName: "exclamationmark.icloud")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .accessibilityLabel("包含Git仓库，在iCloud中同步可能导致损坏")
                        }
                    }
                } icon: {
                    WorkspaceFolderIcon(workspace: workspace)
                        .opacity(isDimmed ? 0.45 : 1)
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
                // 滑动按钮挂在标签上，不挂在DisclosureGroup上：挂在外面会原样加给展开出来的每一行，
                // 左滑一篇文稿会露出上级文件夹的「删除」（docs/pitfalls/navigation-lists-menus-glass.md）
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if !isDimmed {
                        if workspace.isExternalBookmark {
                            ConfirmedDeleteSwipeButton("移除", systemImage: "minus.circle") {
                                model.requestRemoveWorkspace(named: path)
                            }
                        } else if workspace.isManagedRootFolder {
                            ConfirmedDeleteSwipeButton("删除", systemImage: "trash") {
                                model.requestDeleteRootFolder(path)
                            }
                        }
                    }
                }
            }
            .id(path)
            .selectionDisabled(true)
            .accessibilityValue(isDimmed ? "iCloud不可用" : "")
        }
    }
}

/// 分区标题。往根目录里新建、导入做得慢时，没有哪一行能转圈，转在标题上。标题长按不出菜单（系统当成点按，把分区收起来），
/// 所以轻点转圈出「取消…」。
private struct SectionHeader: View {
    let title: String
    let activities: [FileActivity]

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            if let activity = activities.first {
                if activities.contains(where: \.canCancel) {
                    Menu {
                        CancelActivityButtons(activities: activities)
                    } label: {
                        ActivityIndicator(kind: activity.kind)
                            .contentShape(Rectangle().inset(by: -14))
                    }
                } else {
                    ActivityIndicator(kind: activity.kind)
                }
            }
        }
    }
}

/// 行尾的状态。这一行有文件操作没做完，或者文件夹还没打开，就转圈，不再另外显示 iCloud 的状态：一行只转一个。
private struct RowStatusView: View {
    let activity: FileActivity?
    var isOpening = false
    let syncStatus: ICloudItemSyncStatus

    var body: some View {
        if let activity {
            ActivityIndicator(kind: activity.kind)
        } else if isOpening {
            FolderLoadingIndicator()
        } else {
            ICloudStatusBadgeView(status: syncStatus)
        }
    }
}

private struct ActivityIndicator: View {
    let kind: FileActivity.Kind

    var body: some View {
        ProgressView()
            .controlSize(.mini)
            .accessibilityLabel(kind.progressText)
    }
}

/// 长按菜单的第一项：取消这一行上还没做完的文件操作。停不下来的不列。同一种有几笔（往一个文件夹里导入了两回），一起取消。
private struct CancelActivityButtons: View {
    let activities: [FileActivity]
    @Environment(WindowModel.self) private var model

    var body: some View {
        let stoppable = activities.filter(\.canCancel)
        let kinds = stoppable.map(\.kind).reduce(into: [FileActivity.Kind]()) { if !$0.contains($1) { $0.append($1) } }
        if !kinds.isEmpty {
            Section {
                ForEach(kinds, id: \.self) { kind in
                    Button(kind.cancelTitle, systemImage: "xmark.circle") {
                        for activity in stoppable where activity.kind == kind { model.shared.fileActivities.cancel(activity) }
                    }
                }
            }
        }
    }
}

private extension FileActivity.Kind {
    var progressText: String {
        switch self {
        case .create: "正在新建"
        case .importing: "正在导入"
        case .paste: "正在粘贴"
        case .rename: "正在重新命名"
        case .duplicate: "正在复制"
        case .move: "正在移动"
        case .delete: "正在删除"
        case .remove: "正在移除"
        }
    }

    var cancelTitle: String {
        switch self {
        case .create: "取消新建"
        case .importing: "取消导入"
        case .paste: "取消粘贴"
        case .rename: "取消重新命名"
        case .duplicate: "取消复制"
        case .move: "取消移动"
        case .delete: "取消删除"
        case .remove: "取消移除"
        }
    }
}

/// 刚打开 App，外部文件夹还没打开：转圈。多半一眨眼就好，半秒还没好才出来，不闪一下。
private struct FolderLoadingIndicator: View {
    @State private var isShown = false

    var body: some View {
        ProgressView()
            .controlSize(.mini)
            .opacity(isShown ? 1 : 0)
            .accessibilityLabel("正在打开")
            .accessibilityHidden(!isShown)
            .task {
                try? await Task.sleep(for: .milliseconds(500))
                isShown = true
            }
    }
}

private struct TreeRowsView: View {
    let paths: [String]
    let separatorOutdents: [String: Int]
    @Environment(WindowModel.self) private var model

    var body: some View {
        ForEach(paths, id: \.self) { path in
            if model.store.isDisplayedFolder(path) {
                folderRow(path)
            } else {
                FileTreeFileRow(
                    path: path,
                    separatorOutdents: separatorOutdents
                )
            }
        }
    }

    private func folderRow(_ path: String) -> some View {
        let outdent = separatorOutdents[path] ?? 0
        let isDimmed = model.isICloudItemDimmed(path)
        let activity = model.fileActivities(on: path).first
        return DisclosureGroup(isExpanded: Binding(
            get: { model.expanded.contains(path) },
            set: { model.setExpanded(path, $0) }
        )) {
            TreeRowsView(
                paths: model.store.displayedChildren(of: path),
                separatorOutdents: separatorOutdents
            )
        } label: {
            Label {
                HStack(spacing: 6) {
                    Text(WorkspacePath.name(of: path))
                        .foregroundStyle(isDimmed ? Color.secondary : Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    RowStatusView(activity: activity, syncStatus: isDimmed ? .current : model.store.syncStatus(for: path))
                }
            } icon: {
                Image(systemName: "folder")
                    .foregroundStyle(isDimmed ? Color.secondary : Color.accentColor)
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
            // 挂在标签上，原因同根文件夹行
            .swipeActions(edge: .leading) {
                if !isDimmed {
                    FavoriteSwipeButton(path: path)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if !isDimmed {
                    ConfirmedDeleteSwipeButton("删除", systemImage: "trash") {
                        model.requestDelete([path])
                    }
                    Button("重新命名", systemImage: "pencil") {
                        model.requestRename(path)
                    }
                    .tint(.orange)
                }
            }
        }
        .id(path)
        .selectionDisabled(true)
        .accessibilityValue(isDimmed ? "iCloud不可用" : "")
    }
}

private struct FileTreeFileRow: View {
    let path: String
    let separatorOutdents: [String: Int]
    @Environment(WindowModel.self) private var model

    var body: some View {
        let isDimmed = model.isICloudItemDimmed(path)
        let isHighlighted = !isDimmed && model.fileTreeHighlight == path
        let isFavorite = model.isFavorite(path)
        let isEditable = model.store.isEditableTextFile(path)
        let syncStatus = isDimmed ? .current : model.store.syncStatus(for: path)
        let activity = model.fileActivities(on: path).first
        let outdent = separatorOutdents[path] ?? 0

        Button {
            if !isDimmed {
                // 图片、PDF 用快速查看打开，当前文稿不变：高亮要自己跟过来
                model.fileTreeHighlight = path
            }
            model.openFileFromFileTree(path)
        } label: {
            Label {
                HStack(spacing: 6) {
                    Text(WorkspacePath.name(of: path))
                        .foregroundStyle(isDimmed ? Color.secondary : Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    RowStatusView(activity: activity, syncStatus: syncStatus)
                    if isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(isDimmed ? Color.secondary : Color.yellow)
                            .accessibilityLabel("个人收藏")
                    }
                }
            } icon: {
                Image(systemName: isEditable ? "doc.text" : "doc")
                    .foregroundStyle(isDimmed ? Color.secondary : Color.primary)
            }
            .opacity(isDimmed ? 0.65 : 1)
        }
        .alignmentGuide(.listRowSeparatorLeading) { dimensions in
            dimensions[.listRowSeparatorLeading] - CGFloat(outdent) * FileTreePanel.disclosureIndentStep
        }
        // 选择绑定是 String?，标签也要是可选类型才对得上（系统边栏的选中高亮）
        .tag(Optional(path))
        // 文件夹行（DisclosureGroup）上的 .selectionDisabled(true) 会连带它展开出来的子行：集合视图里选不中，
        // 系统的选中底色画不出来，外接键盘的方向键也停不上去（iOS 27.3 模拟器实测）。文稿行在这里再打开，里层的生效
        .selectionDisabled(isDimmed)
        .id(path)
        // 选中状态跟着高亮走（平时就是当前文稿）：方向键移开高亮时，不会有两行同时读成「已选中」
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
        .accessibilityValue(isDimmed ? "iCloud不可用" : "")
        .swipeActions(edge: .leading) {
            if !isDimmed {
                FavoriteSwipeButton(path: path)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isDimmed {
                ConfirmedDeleteSwipeButton("删除", systemImage: "trash") {
                    model.requestDelete([path])
                }
                Button("重新命名", systemImage: "pencil") {
                    model.requestRename(path)
                }
                .tint(.orange)
            }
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
    private var canTransfer: Bool { model.store.url(for: path) != nil }
    private var canRename: Bool { workspace == nil || workspace?.isManagedRootFolder == true }
    private var isInICloud: Bool { model.store.isInICloudWorkspace(path) }

    private var isDimmed: Bool { model.isICloudItemDimmed(path) }

    var body: some View {
        CancelActivityButtons(activities: model.fileActivities(on: path))
        if isDimmed {
            if model.isFavorite(path) {
                FavoriteMenuButton(path: path)
            }
            Button("拷贝路径", systemImage: "link") {
                UIPasteboard.general.string = model.copyablePath(of: path)
            }
        } else {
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
                AddItemsMenu(title: "在此处…", destination: .folder(path))
                if model.store.canRequestDownload(for: path) {
                    Button("立即下载", systemImage: "icloud.and.arrow.down") {
                        model.requestDownloadICloudItem(path)
                    }
                }
                if model.store.url(for: path) != nil {
                    Button("在“文件”中显示", systemImage: "folder") {
                        model.revealInFilesApp(path)
                    }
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
                        model.requestRename(path)
                    }
                }
                if let workspace {
                    if workspace.isExternalBookmark {
                        Button("从列表中移除", systemImage: "minus.circle", role: .destructive) {
                            model.requestRemoveWorkspace(named: path)
                        }
                    } else if workspace.isManagedRootFolder {
                        Button("删除", systemImage: "trash", role: .destructive) {
                            model.requestDeleteRootFolder(path)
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
}

// MARK: - 文件长按菜单
// 整体照 0.1.3（作者要求换回，2026-12-10），去掉「打开方式」「预览」，加上收藏：拷贝、剪切、共享并排 →
// 在“文件”中显示、收藏 → 粘贴、复制、在此目录… → 打开时间线 → 拷贝路径 → 重新命名、删除。

private struct FileContextMenuItems: View {
    let path: String
    let anchor: ShareAnchor
    @Environment(WindowModel.self) private var model

    private var parentFolder: String { WorkspacePath.parent(of: path) }
    private var addDestination: CreateItemDestination? {
        if !parentFolder.isEmpty {
            return .folder(parentFolder)
        }
        guard model.store.isRootLooseFile(path) else { return nil }
        return WorkspacePath.isICloudContainerPath(path) ? .iCloudDocumentsRoot : .appDocumentsRoot
    }

    private var isDimmed: Bool { model.isICloudItemDimmed(path) }

    var body: some View {
        CancelActivityButtons(activities: model.fileActivities(on: path))
        if isDimmed {
            if model.isFavorite(path) {
                FavoriteMenuButton(path: path)
            }
            Button("拷贝路径", systemImage: "link") {
                UIPasteboard.general.string = model.copyablePath(of: path)
            }
        } else {
            ControlGroup {
                Button("拷贝", systemImage: "doc.on.doc") {
                    model.copyFileTreeItem(path)
                }
                Button("剪切", systemImage: "scissors") {
                    model.cutFileTreeItem(path)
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
                if model.store.url(for: path) != nil {
                    Button("在“文件”中显示", systemImage: "folder") {
                        model.revealInFilesApp(path)
                    }
                }
                FavoriteMenuButton(path: path)
            }

            Section {
                if !parentFolder.isEmpty, model.canPasteFileTreeItem(intoFolder: parentFolder) {
                    Button("在此处粘贴", systemImage: "doc.on.clipboard") {
                        model.pasteFileTreeItem(intoFolder: parentFolder)
                    }
                } else if parentFolder.isEmpty,
                          model.store.isRootLooseFile(path),
                          model.canPasteFileTreeItem(intoRootICloud: WorkspacePath.isICloudContainerPath(path))
                {
                    Button("在此处粘贴", systemImage: "doc.on.clipboard") {
                        model.pasteFileTreeItem(intoRootICloud: WorkspacePath.isICloudContainerPath(path))
                    }
                }
                Button("移动到…", systemImage: "folder") {
                    model.requestMove([path])
                }
                Button("复制", systemImage: "plus.square.on.square") {
                    model.duplicate(path: path)
                }
                if let addDestination {
                    AddItemsMenu(title: "在此目录…", destination: addDestination)
                }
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
                    model.requestRename(path)
                }
                Button("删除", systemImage: "trash", role: .destructive) {
                    model.requestDelete([path])
                }
            }
        }
    }
}

/// 长按菜单里的「在此处…」（文件夹）、「在此目录…」（文件所在的文件夹或工作区根目录）：点进去新建或导入（作者定，2026-12-12）。
/// 导入是拷进目标位置，原件不动。
private struct AddItemsMenu: View {
    let title: String
    let destination: CreateItemDestination
    @Environment(WindowModel.self) private var model

    private var canAdd: Bool {
        switch destination {
        case .folder(let folder):
            return model.canAddItems(in: folder)
        case .builtIn(let name):
            return model.canAddItems(in: name)
        case .iCloudBuiltIn(let name):
            return model.canAddItems(in: WorkspacePath.iCloudLogicalRoot(forFolderName: name))
        case .appDocumentsRoot:
            return true
        case .iCloudDocumentsRoot:
            return model.store.isICloudContainerAvailable
        }
    }

    var body: some View {
        if canAdd {
            Menu {
                Section {
                    Button("新建文稿", systemImage: "square.and.pencil") {
                        switch destination {
                        case .folder(let folder):
                            model.requestCreateDocument(in: folder)
                        case .builtIn(let name):
                            model.requestCreateDocument(in: name)
                        case .iCloudBuiltIn(let name):
                            model.requestCreateDocument(in: WorkspacePath.iCloudLogicalRoot(forFolderName: name))
                        case .appDocumentsRoot:
                            model.requestCreateInLocalWorkspaceRoot(.file)
                        case .iCloudDocumentsRoot:
                            model.requestCreateInICloud(.file)
                        }
                    }
                    Button("新建文件夹", systemImage: "folder.badge.plus") {
                        switch destination {
                        case .folder(let folder):
                            model.requestCreateFolder(in: folder)
                        case .builtIn(let name):
                            model.requestCreateFolder(in: name)
                        case .iCloudBuiltIn(let name):
                            model.requestCreateFolder(in: WorkspacePath.iCloudLogicalRoot(forFolderName: name))
                        case .appDocumentsRoot:
                            model.requestCreateInLocalWorkspaceRoot(.folder)
                        case .iCloudDocumentsRoot:
                            model.requestCreateInICloud(.folder)
                        }
                    }
                }
                Section {
                    Button("导入文件…", systemImage: "square.and.arrow.down") {
                        model.requestImportFiles(into: destination)
                    }
                    Button("导入文件夹…", systemImage: "square.and.arrow.down.on.square") {
                        model.requestImportFolder(into: destination)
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

/// 向左滑出的「删除」「移除」。点了以后先弹确认框，删不删要等用户回答，所以**不给 `role: .destructive`**：
/// 带这个角色时，SwiftUI 在调用按钮的动作之前先把这一行从列表里删掉（它认定动作会当场删数据），而数据这时没变，
/// 列表和它底下的 `UICollectionView` 从此差一行：确认框开着的时候同一节末尾那一行看不见，确认后真的删掉这一行，
/// 就崩在 `Invalid_Number_Of_Items_In_Section`（docs/pitfalls.md「导航栏、列表、菜单与玻璃」）。
/// 红色改用 `.tint(.red)` 给，样子和带角色时一样。长按菜单里的删除项照旧用 `.destructive`：那里只管颜色。
private struct ConfirmedDeleteSwipeButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void

    init(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(title, systemImage: systemImage, action: action)
            .tint(.red)
    }
}

/// iCloud 文件夹组合图标：实心文件夹叠加右下角等距镂空云朵角标（iCloud 天蓝色，12 方向各向同性径向扩展保证四周拼接间距严格一致）。
struct ICloudFolderIcon: View {
    /// 适配深浅色的 iCloud 云盘天蓝色（浅色 `#2B9BF0` / 深色 `#4AB3FF`）。
    static let defaultTint = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x4A / 255.0, green: 0xB3 / 255.0, blue: 1.0, alpha: 1.0)
            : UIColor(red: 0x2B / 255.0, green: 0x9B / 255.0, blue: 0xF0 / 255.0, alpha: 1.0)
    })

    private static let cutoutDirections: [(cos: CGFloat, sin: CGFloat)] = (0..<12).map { index in
        let angle = CGFloat(index) * (.pi * 2 / 12)
        return (cos(angle), sin(angle))
    }

    var tint: Color = Self.defaultTint
    @ScaledMetric(relativeTo: .body) private var canvasPadding: CGFloat = 8

    var body: some View {
        Image(systemName: "folder.fill")
            .overlay {
                GeometryReader { proxy in
                    let dx = proxy.size.width * 0.22
                    let dy = proxy.size.height * 0.18
                    let gap = max(1.3, min(proxy.size.width, proxy.size.height) * 0.088)
                    ZStack {
                        Image(systemName: "icloud.fill")
                            .scaleEffect(0.46)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                            .offset(x: dx, y: dy)
                        ForEach(0..<Self.cutoutDirections.count, id: \.self) { index in
                            let dir = Self.cutoutDirections[index]
                            Image(systemName: "icloud.fill")
                                .scaleEffect(0.46)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                .offset(x: dx + dir.cos * gap, y: dy + dir.sin * gap)
                        }
                    }
                    .blendMode(.destinationOut)
                }
            }
            .compositingGroup()
            .overlay {
                GeometryReader { proxy in
                    let dx = proxy.size.width * 0.22
                    let dy = proxy.size.height * 0.18
                    Image(systemName: "icloud.fill")
                        .scaleEffect(0.46)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .offset(x: dx, y: dy)
                }
            }
            .foregroundStyle(tint)
            // 先离屏栅格化再交给侧边栏液态玻璃着色，确保等距镂空缝隙在侧边栏也清晰可见；留白随动态字体缩放，大字号不裁切
            .padding(canvasPadding)
            .drawingGroup()
            .padding(-canvasPadding)
            .accessibilityHidden(true)
    }
}

/// 根工作区文件夹图标：Git 仓库用橙色实心带齿轮文件夹，iCloud 用天蓝色实心带云朵角标文件夹，其余用普通空心文件夹。
struct WorkspaceFolderIcon: View {
    let workspace: WorkspaceRecord

    var body: some View {
        if workspace.isGitRepository {
            Image(systemName: "folder.fill.badge.gearshape")
                .foregroundStyle(.orange)
        } else if workspace.isICloud {
            ICloudFolderIcon()
        } else {
            Image(systemName: "folder")
        }
    }
}
