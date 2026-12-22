// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 辅助面板集合：设置、大纲（点按跳到对应行）、文稿统计、移动到文件夹。非文本文件用系统的全屏快速查看（WorkspaceShell.WindowModals）。
// 共享与导出不再有中间页：菜单里的「共享…」直接弹系统共享表单（审计第五节）。

import MarkdownCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SheetRouter: View {
    let sheet: ActiveSheet
    @Environment(WindowModel.self) private var model

    var body: some View {
        switch sheet {
        case .settings:
            SettingsSheet()
        case .outline(let path):
            OutlineSheet(documentPath: path)
        case .stats(let path):
            DocumentStatsSheet(documentPath: path)
        case .movePicker(let request):
            MovePickerSheet(request: request)
        }
    }
}

// MARK: - 文稿统计（上面是 v0.1.3 的田字格四张卡片，下面是系统分组列表；作者要求两者结合，2026-12-09）

struct DocumentStatsSheet: View {
    let documentPath: String
    @Environment(WindowModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var textOnDisk: String?

    var body: some View {
        let text = model.openText(of: documentPath) ?? textOnDisk ?? ""
        let stats = WordCounter.count(text)
        let headingCount = OutlineScanner.headings(in: text).count
        let codeBlockCount = CodeBlockMap(text: text).ranges.count
        let fileURL = model.store.url(for: documentPath)

        NavigationStack {
            List {
                Section {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                        spacing: 12
                    ) {
                        statCard(
                            title: "字数",
                            value: formatted(stats.words),
                            footnote: "中文逐字，西文按词",
                            symbol: "character.textbox",
                            tint: .blue
                        )
                        statCard(
                            title: "字符数",
                            value: formatted(stats.characters),
                            footnote: "含空格\(formatted(stats.charactersIncludingSpaces))",
                            symbol: "textformat.123",
                            tint: .indigo
                        )
                        statCard(
                            title: "段落",
                            value: formatted(stats.paragraphs),
                            footnote: "共\(formatted(stats.lines))行",
                            symbol: "text.alignleft",
                            tint: .teal
                        )
                        statCard(
                            title: "预计阅读时间",
                            value: readingTimeText(seconds: stats.estimatedReadingSeconds),
                            footnote: "按每分钟400字估算",
                            symbol: "clock",
                            tint: .orange
                        )
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }

                Section("构成") {
                    LabeledContent("汉字和假名", value: formatted(stats.cjkCharacters))
                    LabeledContent("西文词", value: formatted(stats.latinWords))
                    LabeledContent("标题", value: formatted(headingCount))
                    LabeledContent("代码块", value: formatted(codeBlockCount))
                }

                Section("文件") {
                    LabeledContent("名称", value: WorkspacePath.name(of: documentPath))
                    LabeledContent("位置", value: model.displayParent(of: documentPath))
                    if let size = fileSizeText(for: fileURL) {
                        LabeledContent("大小", value: size)
                    }
                    if let modified = modifiedDateText(for: fileURL) {
                        LabeledContent("修改日期", value: modified)
                    }
                }
            }
            .listSectionSpacing(.compact)
            .navigationTitle("文稿统计")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: documentPath) {
            if model.openText(of: documentPath) == nil { textOnDisk = await model.store.loadText(at: documentPath) }
        }
    }

    /// 田字格里的一张卡片：圆角和下面系统分组列表的分区一样大。
    private func statCard(title: String, value: String, footnote: String, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .labelStyle(StatCardTitleStyle(tint: tint))
            Text(value)
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: StartPageView.cardCornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func formatted(_ n: Int) -> String {
        n.formatted(.number)
    }

    private func readingTimeText(seconds: Int) -> String {
        if seconds <= 0 { return "不到1分钟" }
        if seconds < 60 { return "不到1分钟" }
        let minutes = Int((Double(seconds) / 60.0).rounded())
        if minutes < 60 { return "约\(minutes)分钟" }
        let hours = minutes / 60
        let rem = minutes % 60
        return rem == 0 ? "约\(hours)小时" : "约\(hours)小时\(rem)分钟"
    }

    private func fileSizeText(for url: URL?) -> String? {
        guard let url,
              let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func modifiedDateText(for url: URL?) -> String? {
        guard let url,
              let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        else { return nil }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

/// 统计卡片左上角的小标题：彩色图标加灰色字。
private struct StatCardTitleStyle: LabelStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
                .foregroundStyle(tint)
            configuration.title
                .foregroundStyle(.secondary)
        }
        .font(.subheadline.weight(.semibold))
    }
}

// MARK: - 移动到文件夹（取代原来的「剪切」加「在此处粘贴」；审计第四节 P2）

struct MovePickerSheet: View {
    let request: MoveRequest
    @Environment(WindowModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var movingContainsGit = true

    private var candidateFolders: [String] {
        model.store.allFoldersSorted.filter { folder in
            // 等重新授权的、刚打开App还没扫到的，没有地址
            if model.store.url(for: folder) == nil { return false }
            if movingContainsGit && model.store.isInICloudWorkspace(folder) { return false }
            return !request.paths.contains { moving in
                folder == moving || folder.hasPrefix(moving + "/") || WorkspacePath.parent(of: moving) == folder
            }
        }
    }

    private var localFolders: [String] {
        candidateFolders.filter { folder in
            let root = WorkspacePath.workspace(of: folder)
            return model.store.workspace(named: root)?.section == .workspace
        }
    }

    private var iCloudFolders: [String] {
        candidateFolders.filter { model.store.isInICloudWorkspace($0) }
    }

    private var deviceFolders: [String] {
        candidateFolders.filter { folder in
            let root = WorkspacePath.workspace(of: folder)
            return model.store.workspace(named: root)?.section == .device
        }
    }

    private var canMoveToLocalRoot: Bool {
        !request.paths.contains { moving in
            !WorkspacePath.isICloudContainerPath(moving)
                && !WorkspacePath.isDeviceScopePath(moving)
                && WorkspacePath.parent(of: moving).isEmpty
        }
    }

    private var canMoveToICloudRoot: Bool {
        guard model.store.isICloudContainerAvailable, !movingContainsGit else { return false }
        return !request.paths.contains { moving in
            WorkspacePath.isICloudContainerPath(moving) && WorkspacePath.parent(of: moving).isEmpty
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if canMoveToLocalRoot || !localFolders.isEmpty {
                    Section("本地工作区") {
                        if canMoveToLocalRoot {
                            Button {
                                dismiss()
                                model.moveToLocalRoot(paths: request.paths)
                            } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("本地工作区（根目录）")
                                            .foregroundStyle(Color.primary)
                                        Text("移到本机斟酌根目录")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: "folder")
                                }
                            }
                        }
                        ForEach(localFolders, id: \.self) { folder in
                            folderRow(folder)
                        }
                    }
                }

                if canMoveToICloudRoot || !iCloudFolders.isEmpty {
                    Section("iCloud工作区") {
                        if canMoveToICloudRoot {
                            Button {
                                dismiss()
                                model.moveToICloudRoot(paths: request.paths)
                            } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("iCloud工作区（根目录）")
                                            .foregroundStyle(Color.primary)
                                        Text("移到iCloud根目录")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    ICloudFolderIcon()
                                }
                            }
                        }
                        ForEach(iCloudFolders, id: \.self) { folder in
                            folderRow(folder)
                        }
                    }
                }

                if !deviceFolders.isEmpty {
                    Section(WorkspaceSection.device.sectionTitle(localDeviceName: model.store.localDevicePrefix)) {
                        ForEach(deviceFolders, id: \.self) { folder in
                            folderRow(folder)
                        }
                    }
                }
            }
            .task(id: request.id) {
                let folderURLs = request.paths.compactMap { path -> URL? in
                    guard model.store.isFolder(path) else { return nil }
                    return model.store.url(for: path)
                }
                guard !folderURLs.isEmpty else {
                    movingContainsGit = false
                    return
                }
                movingContainsGit = await FileCoordination.offPool {
                    folderURLs.contains { WorkspaceStore.containsGitDirectory(at: $0) }
                }
            }
            .overlay {
                if candidateFolders.isEmpty && !canMoveToLocalRoot && !canMoveToICloudRoot {
                    ContentUnavailableView("没有可移入的文件夹", systemImage: "folder")
                }
            }
            .navigationTitle(request.paths.count == 1 ? "移动“\(WorkspacePath.name(of: request.paths[0]))”" : "移动\(request.paths.count)个项目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() }
                }
            }
        }
    }

    private func folderRow(_ folder: String) -> some View {
        Button {
            dismiss()
            model.move(paths: request.paths, toFolder: folder)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(WorkspacePath.name(of: folder))
                        .foregroundStyle(Color.primary)
                    let parent = model.displayParent(of: folder)
                    if !parent.isEmpty {
                        Text(parent)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
            } icon: {
                if let rootWS = model.store.workspace(named: folder) {
                    WorkspaceFolderIcon(workspace: rootWS)
                } else {
                    Image(systemName: "folder")
                }
            }
        }
    }
}

// MARK: - 设置（只留用户能理解的选项，说明写效果不写实现；审计第五节）

// MARK: - 附件位置（每个根文件夹一页：位置和文件夹名，规则见 MarkdownCore.AssetFolderRules）

extension ImagePasteFormat {
    var displayTitle: String {
        switch self {
        case .original: "原图"
        case .png: "PNG"
        case .heif: "HEIF"
        }
    }
}

extension DefaultCreateLocation {
    var displayTitle: String {
        switch self {
        case .local: "本地"
        case .iCloud: "iCloud"
        }
    }
}

extension CopyPathStyle {
    var displayTitle: String {
        switch self {
        case .relative: "相对路径"
        case .absolute: "绝对路径"
        }
    }
}

extension AssetPlacement {
    var displayTitle: String {
        switch self {
        case .nearest: "就近"
        case .topmost: "统一"
        }
    }

    var descriptionText: String {
        switch self {
        case .nearest: "用离文稿最近的附件文件夹，没有就建在文稿旁边。"
        case .topmost: "用最上层的附件文件夹，没有就建在根文件夹里。"
        }
    }
}

enum AssetFolderSettingTarget: Hashable {
    case workspace(WorkspaceRecord)
    case localDocumentsRoot
    case iCloudDocumentsRoot

    var title: String {
        switch self {
        case .workspace(let ws): ws.displayName
        case .localDocumentsRoot: "本地工作区根目录"
        case .iCloudDocumentsRoot: "iCloud工作区根目录"
        }
    }

    var forbidsReservedRootNames: Bool {
        switch self {
        case .workspace: false
        case .localDocumentsRoot, .iCloudDocumentsRoot: true
        }
    }
}

struct AssetFolderSettingView: View {
    @Environment(WindowModel.self) private var model
    let target: AssetFolderSettingTarget
    @State private var folderName = ""

    private var currentSetting: AssetFolderSetting {
        switch target {
        case .workspace(let workspace):
            model.store.assetFolderSetting(for: workspace)
        case .localDocumentsRoot:
            model.store.rootLooseAssetFolderSetting(isICloud: false)
        case .iCloudDocumentsRoot:
            model.store.rootLooseAssetFolderSetting(isICloud: true)
        }
    }

    private func saveSetting(_ setting: AssetFolderSetting) {
        switch target {
        case .workspace(let workspace):
            model.store.setAssetFolderSetting(setting, for: workspace)
        case .localDocumentsRoot:
            model.store.setRootLooseAssetFolderSetting(setting, isICloud: false)
        case .iCloudDocumentsRoot:
            model.store.setRootLooseAssetFolderSetting(setting, isICloud: true)
        }
    }

    var body: some View {
        let setting = currentSetting
        Form {
            Section {
                Picker("位置", selection: Binding(
                    get: { setting.placement },
                    set: { placement in
                        var updated = currentSetting
                        updated.placement = placement
                        saveSetting(updated)
                    }
                )) {
                    ForEach(AssetPlacement.allCases, id: \.self) { placement in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(placement.displayTitle)
                            Text(placement.descriptionText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .tag(placement)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("位置")
            }

            Section {
                TextField(AssetFolderRules.defaultFolderName, text: $folderName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("文件夹名")
            } footer: {
                if AssetFolderRules.validatedFolderName(
                    folderName,
                    forbiddingReservedRootNames: target.forbidsReservedRootNames
                ) == nil {
                    Text(target.forbidsReservedRootNames
                        ? "文件夹名不能是空的，不能带“/”或“:”，不能以“.”开头，也不能使用系统保留名“Inbox”。"
                        : "文件夹名不能是空的，不能带“/”或“:”，也不能以“.”开头。")
                        .foregroundStyle(.red)
                } else {
                    Text("路径上已经有同名的文件夹时，直接放进去。")
                }
            }
        }
        .navigationTitle(target.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { folderName = setting.folderName }
        .onChange(of: folderName) { _, newName in
            // 只存合规的名字；改到一半的空名字等不存，离开时仍是上次合规的那个
            guard let valid = AssetFolderRules.validatedFolderName(
                newName,
                forbiddingReservedRootNames: target.forbidsReservedRootNames
            ) else { return }
            var updated = currentSetting
            guard updated.folderName != valid else { return }
            updated.folderName = valid
            saveSetting(updated)
        }
    }
}

struct SettingsSheet: View {
    @Environment(WindowModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var showsRevealICloudError = false
    @State private var showsDisableICloudConfirmation = false
    /// 关 iCloud 云盘没关成。被打开着的文稿挡下时记着那一篇，提示框上能直接打开它（修复重构计划 3E-6 第 2 件）。
    @State private var iCloudOperationError: PendingErrorAlert?
    @State private var isSheetVisible = true

    /// iCloud用不了时不能打开，但开着的照样能关：退出账号以后不打算再用的，关掉就不再显示「iCloud不可用」。
    private var canToggleICloudDrive: Bool {
        if case .unavailable = model.iCloudState {
            return model.isICloudDriveEnabled
        }
        return true
    }

    private var canToggleICloudPreferencesSync: Bool {
        if case .unavailable = model.iCloudState {
            return false
        }
        return true
    }

    var body: some View {
        @Bindable var model = model

        NavigationStack {
            Form {
                Section {
                    Toggle("显示行号", isOn: $model.editorPreferences.showsLineNumbers)

                    Picker("行距", selection: $model.editorPreferences.lineHeightMultiple) {
                        ForEach(SemanticStyle.lineHeightChoices, id: \.self) { choice in
                            Text(choice.formatted(.number.precision(.fractionLength(1)))).tag(choice)
                        }
                    }

                    Stepper(value: $model.editorPreferences.fontSizeOffset, in: -4...8, step: 1) {
                        LabeledContent("字号", value: fontSizeOffsetText(model.editorPreferences.fontSizeOffset))
                    }
                    .accessibilityValue(fontSizeOffsetText(model.editorPreferences.fontSizeOffset))

                    Picker("正文宽度", selection: $model.editorPreferences.maxLineWidth) {
                        Text("窄").tag(600.0)
                        Text("适中").tag(700.0)
                        Text("宽").tag(820.0)
                        Text("铺满").tag(2000.0)
                    }
                } header: {
                    Text("编辑器")
                } footer: {
                    Text("显示行号时标题不放大，拷贝的是Markdown源码；不显示行号时拷贝带格式的文字。正文宽度只在宽屏上起作用。")
                }

                Section {
                    Picker("外观", selection: $model.editorPreferences.theme) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.displayTitle).tag(theme)
                        }
                    }
                    Toggle("深色模式下使用纯黑背景", isOn: $model.editorPreferences.usesOLEDBlack)
                } header: {
                    Text("外观")
                }

                Section {
                    Picker("返回和前进按钮", selection: $model.navBehavior) {
                        ForEach(NavButtonBehavior.allCases) { behavior in
                            Text(behavior.displayTitle).tag(behavior)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("返回和前进按钮")
                } footer: {
                    Text(model.navBehavior.descriptionText)
                }

                Section {
                    Picker("预览方式", selection: $model.previewMode) {
                        ForEach(PreviewMode.allCases) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("预览方式")
                }

                Section {
                    Picker("远程图片和媒体", selection: $model.remoteMedia) {
                        ForEach(RemoteMediaPolicy.allCases) { policy in
                            Text(policy.displayTitle).tag(policy)
                        }
                    }
                } footer: {
                    Text(model.remoteMedia.descriptionText)
                }

                Section {
                    Picker("从文件列表打开文稿时", selection: $model.fileTreeOpenBehavior) {
                        ForEach(FileTreeOpenBehavior.allCases) { behavior in
                            Text(behavior.displayTitle).tag(behavior)
                        }
                    }
                    Toggle("在新标签页中打开文稿链接", isOn: $model.opensFileLinksInNewTab)
                    Toggle("总是显示标签栏", isOn: $model.alwaysShowTabStripOnWide)
                } header: {
                    Text("标签页")
                } footer: {
                    Text("“总是显示标签栏”在宽屏上只有一个标签页时也显示标签栏。")
                }

                Section {
                    Picker("默认新建位置", selection: Binding(
                        get: { model.effectiveDefaultCreateLocation },
                        set: { location in
                            guard location != .iCloud || model.canCreateInICloud else { return }
                            model.defaultCreateLocation = location
                        }
                    )) {
                        ForEach(DefaultCreateLocation.allCases) { location in
                            Text(location.displayTitle).tag(location)
                        }
                    }
                    .disabled(!model.canCreateInICloud)
                    Picker("拷贝路径", selection: $model.copyPathStyle) {
                        ForEach(CopyPathStyle.allCases) { style in
                            Text(style.displayTitle).tag(style)
                        }
                    }
                } header: {
                    Text("文件")
                } footer: {
                    Text("默认新建位置决定文件面板“＋”与起始页的新建落点，开启iCloud云盘后可选iCloud。拷贝路径选相对路径时为所属根文件夹内的相对路径（不含根文件夹名），选绝对路径时为带存储位置前缀的应用内显示路径（如Workspace/、iCloud/或\(model.store.localDevicePrefix)/）。")
                }

                Section {
                    LabeledContent("状态") {
                        HStack(spacing: 6) {
                            if model.isDisablingICloudDrive {
                                ProgressView()
                                    .controlSize(.small)
                                Text("正在移除本地副本…")
                                    .foregroundStyle(.secondary)
                            } else if model.shared.isReloadingFrozenICloud {
                                ProgressView()
                                    .controlSize(.small)
                                Text("正在重新载入…")
                                    .foregroundStyle(.secondary)
                            } else if model.shared.isICloudRecoveredAwaitingReload {
                                Text("已恢复，待重新载入")
                                    .foregroundStyle(.secondary)
                            } else if model.shared.isICloudFrozen {
                                Text("不可用（已冻结）")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(model.iCloudState.statusLabel)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if model.shared.isICloudRecoveredAwaitingReload {
                        Button("重新载入iCloud") {
                            Task { await model.shared.reloadFrozenICloudSessions() }
                        }
                        .disabled(model.shared.isReloadingFrozenICloud)
                    }
                    Toggle("使用iCloud云盘", isOn: Binding(
                        get: { model.isICloudDriveEnabled && canToggleICloudDrive },
                        set: { enabled in
                            if enabled {
                                model.enableICloudDrive()
                            } else {
                                showsDisableICloudConfirmation = true
                            }
                        }
                    ))
                    .disabled(!canToggleICloudDrive || model.isDisablingICloudDrive || model.shared.isReloadingFrozenICloud)
                    Toggle(isOn: $model.syncsPreferencesWithICloud) {
                        HStack(spacing: 8) {
                            Text("同步设置与个人收藏")
                            // 刚打开时要先确认云端已有的内容，最多等几秒
                            if model.isConfirmingPreferencesSync {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(!canToggleICloudPreferencesSync)
                    if model.store.isICloudContainerAvailable {
                        Button("在“文件”中打开iCloud文件夹") {
                            model.revealICloudContainerInFilesApp {
                                showsRevealICloudError = true
                            }
                        }
                    }
                } header: {
                    Text("iCloud")
                } footer: {
                    if case .unavailable(let reason) = model.iCloudState {
                        Text(reason.detailMessage)
                    } else if case .disabledByUser = model.iCloudState {
                        Text("已在这台设备上关闭iCloud云盘，云端和其他设备上的文件不受影响。重新开启后会自动连接“iCloud云盘 › 斟酌”。")
                    } else {
                        Text("文稿保存在“文件”App的“iCloud云盘 › 斟酌”中；首次安装时若云端已有文稿会自动开启。开启“同步设置与个人收藏”后，iPhone与iPad的界面设置各自同步，iCloud个人收藏在所有设备间同步；开启时如果云端已有的内容和这台设备不一样，会先问以哪一边为准。iCloud工作区不提供Git。")
                    }
                }

                Section {
                    Picker("图片格式", selection: $model.imagePasteFormat) {
                        ForEach(ImagePasteFormat.allCases) { format in
                            Text(format.displayTitle).tag(format)
                        }
                    }

                    if !model.store.rootLooseFiles(in: .workspace).isEmpty {
                        let setting = model.store.rootLooseAssetFolderSetting(isICloud: false)
                        NavigationLink {
                            AssetFolderSettingView(target: .localDocumentsRoot)
                        } label: {
                            LabeledContent {
                                Text("\(setting.placement.displayTitle) · \(setting.folderName)")
                            } label: {
                                Label("本地工作区根目录", systemImage: "folder")
                            }
                        }
                    }

                    if model.store.isICloudContainerAvailable,
                       !model.store.rootLooseFiles(in: .iCloud).isEmpty
                    {
                        let setting = model.store.rootLooseAssetFolderSetting(isICloud: true)
                        NavigationLink {
                            AssetFolderSettingView(target: .iCloudDocumentsRoot)
                        } label: {
                            LabeledContent {
                                Text("\(setting.placement.displayTitle) · \(setting.folderName)")
                            } label: {
                                Label {
                                    Text("iCloud工作区根目录")
                                } icon: {
                                    ICloudFolderIcon()
                                }
                            }
                        }
                    }

                    ForEach(model.store.workspaces) { workspace in
                        let setting = model.store.assetFolderSetting(for: workspace)
                        let scopeTitle = workspace.section.sectionTitle(localDeviceName: model.store.localDevicePrefix)
                        NavigationLink {
                            AssetFolderSettingView(target: .workspace(workspace))
                        } label: {
                            LabeledContent {
                                Text("\(setting.placement.displayTitle) · \(setting.folderName)")
                            } label: {
                                Label {
                                    Text(workspace.displayName)
                                } icon: {
                                    WorkspaceFolderIcon(workspace: workspace)
                                }
                            }
                        }
                        .accessibilityLabel("\(workspace.displayName)，\(scopeTitle)，\(setting.placement.displayTitle)，\(setting.folderName)")
                    }
                } header: {
                    Text("附件")
                } footer: {
                    Text("粘贴或拖进文稿的图片按所选格式保存；动图、多帧图片和SVG保留原图。“原图”完整保留包括HDR增益图与人像深度在内的全部信息；“PNG”无损保存并自动转正方向，保留EXIF、GPS与色域（不含HDR增益图）；“HEIF”采用系统默认高质量有损压缩并保留HDR增益图与元数据，但部分浏览器与GitHub网页无法显示。附件存放位置按根文件夹各自设置。")
                }

                Section("关于斟酌") {
                    LabeledContent("版本", value: AppVersion.displayString)
                    // GPLv3 第 5(d) 条的法律声明、源代码地址、附加条款和第三方许可证（LegalInfoView.swift）
                    NavigationLink("法律信息") {
                        LegalInfoView()
                    }
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                }
            }
            .alert("无法在“文件”中显示", isPresented: $showsRevealICloudError) {
                Button("好", role: .cancel) {}
            } message: {
                Text("“文件”App打不开这个位置。")
            }
            .alert("关闭iCloud云盘？", isPresented: $showsDisableICloudConfirmation) {
                Button("取消", role: .cancel) {}
                Button("关闭并移除本地副本", role: .destructive) {
                    Task {
                        if let error = await model.disableICloudDrive() {
                            if isSheetVisible {
                                iCloudOperationError = PendingErrorAlert(title: "无法关闭iCloud云盘", fileOperationError: error)
                            } else {
                                model.showFileOperationError(title: "无法关闭iCloud云盘", error)
                            }
                        }
                    }
                }
            } message: {
                Text("关闭后，已下载到这台设备上的iCloud文稿将被移除。云端和其他设备上的文件不会受到影响，你仍可在“文件”App中查看，随时可以重新打开。")
            }
            .alert(
                iCloudOperationError?.title ?? "无法关闭iCloud云盘",
                isPresented: Binding(
                    get: { iCloudOperationError != nil },
                    set: { if !$0 { iCloudOperationError = nil } }
                )
            ) {
                // 被打开着的文稿挡下：收起设置，打开挡住它的那一篇（`WindowModel.openBlockingDocument` 先收起设置）
                if let alert = iCloudOperationError, let path = alert.blockingDocument {
                    Button("打开文稿") {
                        iCloudOperationError = nil
                        model.openBlockingDocument(path, sessionID: alert.blockingSessionID)
                    }
                }
                Button("好", role: .cancel) { iCloudOperationError = nil }
            } message: {
                if let error = iCloudOperationError {
                    Text(error.message)
                }
            }
            // 设置面板开着时，同步的差异选择、超时和换号提示弹在面板上（主界面的弹窗槽这时是停用的）
            .modifier(PreferencesSyncPromptAlert(isActive: isSheetVisible))
            // 打开「使用iCloud云盘」以后问「斟酌笔记」（修复重构计划 3E-6 第 5 件）：同样弹在面板上。面板上别的提示框开着时先等它收起，
            // 同一时刻只弹一个（同时要弹两个时，后一个会被系统丢掉）
            .modifier(ICloudDefaultFolderPromptAlert(
                isActive: isSheetVisible
                    && model.preferencesSyncPrompt == nil
                    && !showsDisableICloudConfirmation
                    && iCloudOperationError == nil
                    && !showsRevealICloudError,
                onFailure: { title, error in
                    if isSheetVisible {
                        iCloudOperationError = PendingErrorAlert(title: title, fileOperationError: error)
                    } else {
                        model.showFileOperationError(title: title, error)
                    }
                }
            ))
        }
        .onAppear { isSheetVisible = true }
        .onDisappear { isSheetVisible = false }
    }

    private func fontSizeOffsetText(_ offset: Double) -> String {
        let value = Int(offset)
        if value == 0 { return "默认" }
        return value > 0 ? "大\(value)级" : "小\(-value)级"
    }
}

// MARK: - 文稿大纲面板（基于 MarkdownCore.OutlineScanner，点击精准跳到对应源码行）

/// 「同步设置与个人收藏」等用户拿主意的弹框：云端和这台设备不一样时选以哪边为准、没能确认云端状态、换了 Apple 账号。
/// 设置面板开着时挂在面板上，否则挂在主界面的弹窗槽上，同一时刻只有一处在显示。
struct PreferencesSyncPromptAlert: ViewModifier {
    let isActive: Bool
    @Environment(WindowModel.self) private var model

    func body(content: Content) -> some View {
        let prompt = isActive ? model.preferencesSyncPrompt : nil
        content
            .alert(
                title(for: prompt),
                isPresented: Binding(
                    get: { prompt != nil },
                    set: { presented in
                        // 差异选择只由按钮回答；另外两种提示收起时只收自己这一种
                        if !presented, let prompt { model.acknowledgePreferencesSyncPrompt(prompt) }
                    }
                )
            ) {
                switch prompt {
                case .chooseSide, .largeDifference:
                    Button("以云端为准") { model.resolvePreferencesSync(.useCloud) }
                    Button("以本机为准") { model.resolvePreferencesSync(.useLocal) }
                    Button("取消", role: .cancel) { model.resolvePreferencesSync(.cancel) }
                case .timedOut:
                    Button("重试") { model.retryPreferencesSync() }
                    Button("以本机开始同步") { model.startPreferencesSyncFromLocal() }
                    Button("取消", role: .cancel) { model.acknowledgePreferencesSyncPrompt(.timedOut) }
                case .accountChanged:
                    Button("好", role: .cancel) { model.acknowledgePreferencesSyncPrompt(.accountChanged) }
                case nil:
                    Button("好", role: .cancel) {}
                }
            } message: {
                Text(message(for: prompt))
            }
    }

    private func title(for prompt: SharedAppStore.PreferencesSyncPrompt?) -> String {
        switch prompt {
        case .chooseSide: "以哪一边的设置与收藏为准？"
        case .largeDifference: "iCloud上的个人收藏和这台设备差别很大"
        case .timedOut: "无法确认iCloud里的设置与收藏"
        case .accountChanged: "已关闭设置与收藏同步"
        case nil: ""
        }
    }

    private func message(for prompt: SharedAppStore.PreferencesSyncPrompt?) -> String {
        switch prompt {
        case .chooseSide:
            "iCloud里已有的设置或个人收藏和这台设备上的不一样。选“以云端为准”，这台设备改用云端的；选“以本机为准”，云端改成这台设备的，其他设备也会跟着变。"
        case .largeDifference:
            "这次同步会删除较多的个人收藏，已暂停同步。选“以云端为准”，这台设备改用云端的；选“以本机为准”，云端改成这台设备的，其他设备也会跟着变。"
        case .timedOut:
            "没能确认云端已有的内容，同步没有打开。可能是网络不通，也可能云端还没有数据。可以检查网络后重试；确定云端没有要保留的设置与收藏时，也可以直接以这台设备的开始同步。"
        case .accountChanged:
            "检测到Apple账号已切换，已自动关闭设置与个人收藏同步。"
        case nil:
            ""
        }
    }
}

/// 打开「使用iCloud云盘」、容器接好以后容器里没有「斟酌笔记」，问一次怎么办（修复重构计划 3E-6 第 5 件，作者 2026-12-16 定）。
/// 照上面偏好同步提示框的挂法：设置面板开着时挂在面板上，否则挂在主界面的弹窗槽上，同一时刻只有一处在显示。
/// 按钮直接写会发生的事；只由按钮回答。选「取消」时开关退回关闭，关不掉（被打开着的文稿挡下）时和新建失败一样交给 `onFailure` 提示。
struct ICloudDefaultFolderPromptAlert: ViewModifier {
    let isActive: Bool
    let onFailure: (String, Error) -> Void
    @Environment(WindowModel.self) private var model

    func body(content: Content) -> some View {
        let id = model.shared.defaultFolderQuestionID
        func answer(_ choice: SharedAppStore.ICloudDefaultFolderChoice, title: String) {
            guard let result = model.answerICloudDefaultFolderQuestion(choice, id: id) else { return }
            Task {
                if let error = await result.value { onFailure(title, error) }
            }
        }
        return content
            .alert(
                "iCloud云盘中尚无“斟酌笔记”",
                isPresented: Binding(
                    get: { isActive && id != nil && model.shared.defaultFolderQuestionID == id },
                    // 收起只经下面三个按钮：按钮的动作同步收起这个提示，这里不用再管
                    set: { _ in }
                )
            ) {
                Button("等待同步") { model.answerICloudDefaultFolderQuestion(.waitForCloud, id: id) }
                Button("新建“斟酌笔记”") { answer(.createFolder, title: "无法新建文件夹") }
                Button("取消", role: .cancel) { answer(.cancel, title: "无法关闭iCloud云盘") }
            } message: {
                Text("如果在其他设备上使用过斟酌，可等待文稿同步；首次使用可新建此文件夹。")
            }
    }
}

struct OutlineSheet: View {
    let documentPath: String
    @Environment(WindowModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var textOnDisk: String?

    private var headings: [MarkdownCore.Heading] {
        OutlineScanner.headings(in: model.openText(of: documentPath) ?? textOnDisk ?? "")
    }

    var body: some View {
        NavigationStack {
            List(Array(headings.enumerated()), id: \.offset) { _, heading in
                Button {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                        model.jumpToHeading(line: heading.line, inDocument: documentPath)
                    }
                } label: {
                    HStack {
                        Text(heading.title)
                            .font(heading.level == 1 ? .headline : .body)
                            .foregroundStyle(.primary)
                            .padding(.leading, CGFloat(max(0, heading.level - 1)) * 16)
                        Spacer()
                        Text("第\(heading.line + 1)行")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .overlay {
                if headings.isEmpty {
                    ContentUnavailableView("没有标题", systemImage: "list.bullet.indent")
                }
            }
            .navigationTitle("大纲")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: documentPath) {
            if model.openText(of: documentPath) == nil { textOnDisk = await model.store.loadText(at: documentPath) }
        }
    }
}
