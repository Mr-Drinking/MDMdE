// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 辅助面板集合：设置、大纲（标出当前位置，点按跳到对应行）、文稿统计、移动到文件夹；「链接」在 LinksSheet.swift。
// 非文本文件用系统的全屏快速查看（DialogPresenter）。
// 共享与导出不再有中间页：菜单里的「共享…」直接弹系统共享表单（审计第五节）。

import MarkdownCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SheetRouter: View {
    let sheet: ActiveSheet
    /// 窄屏上统计、大纲、链接先拉到半屏，还看得见正文；iPad 上半屏高的表单贴在窗口底下，只露出一小截内容，
    /// 和「设置」一样用系统居中的表单
    let startsAtHalfHeight: Bool
    @Environment(WindowModel.self) private var model

    var body: some View {
        switch sheet {
        case .settings:
            SettingsSheet()
        case .outline(let path):
            OutlineSheet(documentPath: path).presentationDetents(startsAtHalfHeight ? [.medium, .large] : [.large])
        case .stats(let path):
            DocumentStatsSheet(documentPath: path).presentationDetents(startsAtHalfHeight ? [.medium, .large] : [.large])
        case .links(let path):
            LinksSheet(path: path).presentationDetents(startsAtHalfHeight ? [.medium, .large] : [.large])
        case .references(let path):
            LinksSheet(path: path, onlyReferences: true).presentationDetents(startsAtHalfHeight ? [.medium, .large] : [.large])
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
                    Toggle("默认显示行号", isOn: $model.editorPreferences.showsLineNumbers)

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
                    Text("每篇文稿可以在“更多”菜单中单独显示或隐藏行号，之后不再跟随默认设置。显示行号时标题不放大，拷贝的是Markdown源码；不显示行号时拷贝带格式的文字。正文宽度只在宽屏上起作用。")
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
                                model.ask(.turnOffICloudDrive())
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
                            model.revealICloudContainerInFilesApp()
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
        }
    }

    private func fontSizeOffsetText(_ offset: Double) -> String {
        let value = Int(offset)
        if value == 0 { return "默认" }
        return value > 0 ? "大\(value)级" : "小\(-value)级"
    }
}

// MARK: - 文稿大纲面板（基于 MarkdownCore.OutlineScanner，点击精准跳到对应源码行）

/// 列表照文件面板：标题按级别套着，有下级的右边有系统的收起箭头，前面的图标是 H1 到 H6。
/// 和文件夹行不同，点标题是跳过去，只有点箭头才收起、展开。长按出菜单：拷贝、删掉这一节，连不连下级各一项，写明有几行。
struct OutlineSheet: View {
    let documentPath: String
    @Environment(WindowModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var textOnDisk: String?
    /// 这次打开以后收起、展开过的，和那时的正文是第几版。没动过、正文换过以后用这个窗口记着的：删掉一节时它跟着换
    @State private var changedCollapsed: (keys: Set<String>, revision: Int?)?

    var body: some View {
        // 正文改了（在这里删掉一节、另一个窗口在写）就重新列
        let revision = textRevision
        let text = model.openText(of: documentPath) ?? textOnDisk ?? ""
        let headings = OutlineScanner.headings(in: text)
        let tree = OutlineTree(headings)
        let collapsed = collapsed(at: revision)
        // 正看着的那一节，收起来了就标收着它的那一行；在第一个标题之前时哪一行都不标。表单开着时正文滚不动，不用跟着更新
        let current = model.readingLine(inDocument: documentPath)
            .flatMap { OutlineScanner.headingIndex(atLine: $0, in: headings) }
            .map { tree.keys[tree.visibleIndex(of: $0, collapsed: collapsed)] }

        NavigationStack {
            ScrollViewReader { proxy in
                // 选中底色交给系统画（同文件列表）。选择只用来标当前位置，点按由按钮处理
                List(selection: .constant(current)) {
                    OutlineRows(
                        nodes: tree.roots, current: current, collapsed: collapsed,
                        separatorOutdents: tree.separatorOutdents(collapsed: collapsed),
                        setCollapsed: setCollapsed, open: open
                    ) { node in
                        OutlineRowMenu(documentPath: documentPath, text: text, tree: tree, node: node)
                    }
                }
                .animation(.snappy(duration: 0.25), value: tree.keys)
                .onAppear {
                    guard let current else { return }
                    // iPad 上这时列表还是整个窗口那么高，随后才缩到面板大小，当场滚会丢，等下一轮再滚
                    DispatchQueue.main.async { proxy.scrollTo(current, anchor: .center) }
                }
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
        .task(id: documentPath) {
            if model.openText(of: documentPath) == nil { textOnDisk = await model.store.loadText(at: documentPath) }
        }
    }

    private func setCollapsed(_ key: String, _ isCollapsed: Bool) {
        var keys = collapsed(at: textRevision)
        if isCollapsed { keys.insert(key) } else { keys.remove(key) }
        changedCollapsed = (keys, textRevision)
        model.setCollapsedHeadings(keys, inDocument: documentPath)
    }

    private var textRevision: Int? { model.existingSession(for: model.currentTab)?.textRevision }

    private func collapsed(at revision: Int?) -> Set<String> {
        if let changedCollapsed, changedCollapsed.revision == revision { return changedCollapsed.keys }
        return model.collapsedHeadings(inDocument: documentPath)
    }

    private func open(_ heading: MarkdownCore.Heading) {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            model.jumpToHeading(line: heading.line, inDocument: documentPath)
            // 不用等面板收完：拉到全高时，它一开始收就让开标题了
            model.flashHeading(heading, inDocument: documentPath)
        }
    }
}

private struct OutlineRows: View {
    let nodes: [OutlineNode]
    let current: String?
    let collapsed: Set<String>
    let separatorOutdents: [Int: Int]
    let setCollapsed: (String, Bool) -> Void
    let open: (MarkdownCore.Heading) -> Void
    let menu: (OutlineNode) -> OutlineRowMenu

    var body: some View {
        ForEach(nodes) { node in
            if node.children.isEmpty {
                row(node)
            } else {
                DisclosureGroup(isExpanded: Binding(
                    get: { !collapsed.contains(node.key) },
                    set: { setCollapsed(node.key, !$0) }
                )) {
                    OutlineRows(
                        nodes: node.children, current: current, collapsed: collapsed,
                        separatorOutdents: separatorOutdents, setCollapsed: setCollapsed, open: open, menu: menu
                    )
                } label: {
                    row(node)
                }
            }
        }
    }

    private func row(_ node: OutlineNode) -> some View {
        Button {
            open(node.heading)
        } label: {
            Label {
                HStack {
                    Text(node.heading.title)
                        .font(node.heading.level == 1 ? .headline : .body)
                        .foregroundStyle(Color.primary)
                    Spacer()
                    Text("第\(node.heading.line + 1)行")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            } icon: {
                // 系统图标里没有 H1 到 H6。颜色同文稿行的图标，不用强调色（作者定）
                Text("H\(node.heading.level)")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.primary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .alignmentGuide(.listRowSeparatorLeading) { dimensions in
            dimensions[.listRowSeparatorLeading] - CGFloat(separatorOutdents[node.index] ?? 0) * FileTreePanel.disclosureIndentStep
        }
        .contextMenu { menu(node) }
        .tag(Optional(node.key))
        .id(node.key)
        .accessibilityValue("\(node.heading.level)级标题")
        .accessibilityAddTraits(node.key == current ? .isSelected : [])
    }
}

/// 长按大纲里的一行。没有下级的只有「这一节」。
private struct OutlineRowMenu: View {
    let documentPath: String
    let text: String
    let tree: OutlineTree
    let node: OutlineNode
    @Environment(WindowModel.self) private var model

    var body: some View {
        let lineCount = OutlineSection.lineCount(of: text)
        let own = tree.lines(of: node.index, withSubsections: false, lineCount: lineCount)
        let all = node.children.isEmpty ? nil : tree.lines(of: node.index, withSubsections: true, lineCount: lineCount)
        Section {
            item("拷贝这一节", "doc.on.doc", own) { copy(own) }
            if let all { item("拷贝这一节及下级", "doc.on.doc", all) { copy(all) } }
        }
        if model.canDeleteFromOutline(ofDocument: documentPath) {
            Section {
                item("删除这一节", "trash", own, role: .destructive) { delete(own, withSubsections: false) }
                if let all { item("删除这一节及下级", "trash", all, role: .destructive) { delete(all, withSubsections: true) } }
            }
        }
    }

    private func item(
        _ title: String, _ symbol: String, _ lines: Range<Int>, role: ButtonRole? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(role: role, action: action) {
            Text(title)
            Text("共\(lines.count)行")
            Image(systemName: symbol)
        }
    }

    private func copy(_ lines: Range<Int>) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: OutlineSection.source(of: lines, in: text)]], options: [:])
    }

    private func delete(_ lines: Range<Int>, withSubsections: Bool) {
        Task {
            await model.requestDeleteFromOutline(
                node.heading, lines, includesSubsections: withSubsections, of: text, inDocument: documentPath
            )
        }
    }
}
