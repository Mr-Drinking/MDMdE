// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 设置：和文稿一样是标签页里的一页，能同时开几个（docs/safari-tabs.md「核心模型」）。照系统的「设置」分级：第一级每类一行，点了进下一级，
// 每一级和起始页一样是铺成一整页的分组列表（ListPage.swift）。法律信息那几级在 LegalInfoView.swift。
// 只留用户能理解的选项，说明写效果不写实现（审计第五节）。
// 不套导航栈：它自己的右滑返回会和整页右滑返回抢，停在哪一级也进不了地址栏。

import MarkdownCore
import SwiftUI
import UIKit

// MARK: - 装进标签页

struct SettingsPageHost: UIViewControllerRepresentable {
    let id: SettingsPageID
    let insets: ListPageInsets
    var onScroll: ((ScrollChromeSample) -> Void)?
    @Environment(WindowModel.self) private var model

    private var page: SettingsPage { SettingsPage(id: id, insets: insets) }

    func makeUIViewController(context: Context) -> ListPageController {
        let controller = ListPageController(page, in: model, avoidsKeyboard: id.place.hasTextField), id = id
        controller.position = model.screen.settingsPositions[id]
        controller.onLeave = { [weak model] in model?.keepSettingsPosition($0, at: id) }
        controller.onScroll = onScroll
        model.screen.settingsPages[id] = { [weak controller] in controller }
        return controller
    }

    func updateUIViewController(_ controller: ListPageController, context: Context) {
        controller.onScroll = onScroll
        controller.display(page, in: model)
    }
}

private extension SettingsPlace {
    /// 有输入框的几级，列表要让开键盘。
    var hasTextField: Bool {
        switch self {
        case .assetFolder, .thirdParty: true
        default: false
        }
    }
}

// MARK: - 一级一页

struct SettingsPage: View {
    let id: SettingsPageID
    let insets: ListPageInsets
    @Environment(WindowModel.self) private var model

    var body: some View {
        let place = id.place, title = model.title(of: place)
        Form {
            ICloudRecoverySection()

            if place == .main {
                // 只有第一级顶上放「设置」大标题（和起始页的「斟酌」一样放在标题区，当成一行的话会照圆角卡片裁）；内页不放大标题，由地址栏标明当前在哪一级（作者定）
                Section {} header: {
                    Text(title)
                        .font(.largeTitle.bold())
                        .foregroundStyle(Color.primary)
                        .textCase(nil)
                        .accessibilityAddTraits(.isHeader)
                        .listRowInsets(EdgeInsets(top: 8, leading: StartPageView.headingIndent, bottom: 0, trailing: 0))
                }
                .listSectionSpacing(12)
            }

            switch place {
            case .main: SettingsCategories()
            case .iCloud: ICloudSettings()
            case .appearance: AppearanceSettings()
            case .editor: EditorSettings()
            case .preview: PreviewSettings()
            case .tabs: TabSettings()
            case .navigationButtons: NavigationButtonSettings()
            case .files: FileSettings()
            case .attachments: AttachmentSettings()
            case .assetFolder(let target): AssetFolderSettings(target: target)
            case .about: AboutSettings()
            case .legal: LegalInfoSections()
            case .legalText(let text): LegalTextSection(text: text)
            case .thirdParty: ThirdPartySections(tab: id.tab)
            case .component(let id): ComponentSections(id: id)
            }
        }
        .accessibilityIdentifier("settingsPage")
        .listPage(insets, avoidsKeyboard: place.hasTextField)
        // 根文件夹移除了，它这一级也就没有了
        .onChange(of: title.isEmpty, initial: true) { _, isGone in
            if isGone { model.dropSettings(place) }
        }
    }
}

/// 点了进下一级的一行，右边写现在的值。不在导航栈里，系统的 `NavigationLink` 用不了，箭头自己画。
struct SettingsLink<Label: View>: View {
    let place: SettingsPlace
    var value = ""
    @ViewBuilder let label: Label
    @Environment(WindowModel.self) private var model

    var body: some View {
        Button { model.presentSettings(at: place) } label: {
            HStack(spacing: 8) {
                // 颜色都写明：按钮里的 .primary、.secondary 跟着强调色走。图标要别的颜色的，在标签里自己写
                Group {
                    if value.isEmpty { label } else { LabeledContent { Text(value).foregroundStyle(Color.secondary) } label: { label } }
                }
                .foregroundStyle(Color.primary)
                .multilineTextAlignment(.leading)
                // 撑满：名字折了行的只占字那么宽，箭头会跟着缩进来
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
                    .accessibilityHidden(true)
            }
        }
    }
}

/// 单选里带一句说明的一项。
private struct OptionLabel: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 第一级

private struct SettingsCategories: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        // 先后同 `SettingsMap.children(of:)`
        Section {
            row(.iCloud, "icloud", .cyan, value: model.iCloudStatusText)
        }
        Section {
            row(.appearance, "circle.lefthalf.filled", .indigo)
            row(.editor, "pencil.line", .orange)
            row(.preview, "eye", .green)
        }
        Section {
            row(.tabs, "square.on.square", .purple)
            row(.navigationButtons, "arrow.left.arrow.right", .teal)
        }
        Section {
            row(.files, "folder", .blue)
            row(.attachments, "paperclip", .pink)
        }
        Section {
            row(.about, "info.circle", .gray)
        }
    }

    /// 图标是线条的，各有各的颜色，只有「关于斟酌」是灰的（作者定）。
    private func row(_ place: SettingsPlace, _ symbol: String, _ color: Color, value: String = "") -> some View {
        SettingsLink(place: place, value: value) {
            Label { Text(model.title(of: place)) } icon: { Image(systemName: symbol).foregroundStyle(color) }
        }
    }
}

// MARK: - iCloud

private extension WindowModel {
    var iCloudStatusText: String {
        if isDisablingICloudDrive { return "正在移除本地副本…" }
        if shared.isReloadingFrozenICloud { return "正在重新载入…" }
        if shared.isICloudRecoveredAwaitingReload { return "已恢复，待重新载入" }
        return shared.isICloudFrozen ? "不可用（已暂停）" : iCloudState.statusLabel
    }
}

private struct ICloudSettings: View {
    @Environment(WindowModel.self) private var model

    private var isUnavailable: Bool { if case .unavailable = model.iCloudState { true } else { false } }

    /// iCloud用不了时不能打开，但开着的照样能关：退出账号以后不打算再用的，关掉就不再显示「iCloud不可用」。
    private var canToggleICloudDrive: Bool { !isUnavailable || model.isICloudDriveEnabled }

    var body: some View {
        @Bindable var model = model

        Section {
            LabeledContent("状态") {
                HStack(spacing: 6) {
                    if model.isDisablingICloudDrive || model.shared.isReloadingFrozenICloud {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(model.iCloudStatusText)
                        .foregroundStyle(.secondary)
                }
            }
            if model.shared.isICloudRecoveredAwaitingReload {
                Button("重新载入iCloud") {
                    Task { await model.shared.reloadFrozenICloudSessions() }
                }
                .disabled(model.shared.isICloudReloadDisabled)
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
            if model.store.isICloudContainerAvailable {
                Button("在“文件”中打开iCloud文件夹") {
                    model.revealICloudContainerInFilesApp()
                }
            }
        } footer: {
            if case .unavailable(let reason) = model.iCloudState {
                Text(reason.detailMessage)
            } else if case .disabledByUser = model.iCloudState {
                Text("已在此设备上关闭iCloud云盘，云端和其他设备上的文件不受影响。重新打开后会自动连接“iCloud云盘 › 斟酌”。")
            } else {
                Text("文稿保存在“文件”App的“iCloud云盘 › 斟酌”中；首次安装时若云端已有文稿会自动打开。iCloud工作区不提供Git。")
            }
        }

        Section {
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
            .disabled(isUnavailable)
        } footer: {
            Text("iPhone与iPad的界面设置各自同步，iCloud个人收藏在所有设备间同步。打开时如果云端已有的内容与此设备不一致，会先询问以哪一边为准。")
        }
    }
}

// MARK: - 外观、编辑器、预览

private struct AppearanceSettings: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        @Bindable var model = model

        Section {
            Picker("外观", selection: $model.editorPreferences.theme) {
                ForEach(AppTheme.allCases) { theme in
                    Text(theme.displayTitle).tag(theme)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Section {
            Toggle("深色模式下使用纯黑背景", isOn: $model.editorPreferences.usesOLEDBlack)
        }
    }
}

private struct EditorSettings: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let size = fontSizeOffsetText(model.editorPreferences.fontSizeOffset)

        Section {
            Picker("默认打开方式", selection: $model.editorPreferences.defaultOpening) {
                ForEach(DefaultOpening.allCases) { opening in
                    Text(opening.displayTitle).tag(opening)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("默认打开方式")
        } footer: {
            Text("每篇文稿可以在“更多”菜单中单独显示或隐藏行号，之后不再跟随默认设置。显示行号时标题不放大，拷贝的是Markdown源码；不显示行号时拷贝带格式的文字。选择“预览”时，切到编辑后不显示行号，新建的文稿直接编辑。")
        }
        Section {
            Stepper(value: $model.editorPreferences.fontSizeOffset, in: -4...8, step: 1) {
                LabeledContent("字号", value: size)
            }
            .accessibilityValue(size)

            Picker("正文宽度", selection: $model.editorPreferences.maxLineWidth) {
                Text("窄").tag(600.0)
                Text("适中").tag(700.0)
                Text("宽").tag(820.0)
                Text("铺满").tag(2000.0)
            }
        } footer: {
            Text("正文宽度只在宽屏上起作用。")
        }
        ListFormatSettings()
        Section {
            Picker("标题循环到", selection: $model.editorPreferences.headingDepth) {
                ForEach(1...6, id: \.self) { Text("H\($0)").tag($0) }
            }
            Picker("项目符号循环到", selection: $model.editorPreferences.bulletDepth) {
                ForEach(1...4, id: \.self) { Text("\($0)级").tag($0) }
            }
        } header: {
            Text("格式栏")
        } footer: {
            Text("连续轻点“标题”或“项目符号列表”会逐级往下，到了这一级再点恢复成正文。")
        }
    }

    private func fontSizeOffsetText(_ offset: Double) -> String {
        let value = Int(offset)
        if value == 0 { return "默认" }
        return value > 0 ? "大\(value)级" : "小\(-value)级"
    }
}

private extension ListFormat.Bullet {
    /// 只写一个符号太小，认不出是哪个。
    var displayTitle: String {
        switch self {
        case .dash: "减号（-）"
        case .asterisk: "星号（*）"
        case .plus: "加号（+）"
        }
    }
}

private extension ListFormat.Indentation {
    var displayTitle: String {
        switch self {
        case .content: "对齐上一级的正文"
        case .fourSpaces: "4个空格"
        case .tab: "Tab"
        }
    }
}

/// 列表怎么写，和「统一所有文稿的格式」。
private struct ListFormatSettings: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        let formats = model.shared.formats
        Section {
            Picker("项目符号", selection: style(\.bullet)) {
                ForEach(ListFormat.Bullet.allCases) { Text($0.displayTitle).tag($0) }
            }
            .disabled(formats.isWorking)
            Picker("下一级缩进", selection: style(\.indentation)) {
                ForEach(ListFormat.Indentation.allCases) { Text($0.displayTitle).tag($0) }
            }
            .disabled(formats.isWorking)
            switch formats.work {
            case .unifying(let done, let total):
                progress("正在统一格式", done, total)
            case .restoring(let done, let total):
                progress("正在恢复", done, total)
            case .checking, nil:
                Button { model.requestUnifyAll() } label: {
                    HStack {
                        Text("统一所有文稿的格式…")
                        if formats.work == .checking {
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(formats.work != nil)
                if formats.originalCount > 0 {
                    Button("恢复统一格式前的文稿…") { model.requestRestoreFormats() }
                        .disabled(formats.work != nil)
                }
            }
        } header: {
            Text("列表")
        } footer: {
            Text("文稿里已有列表的，接着写时照原来的写法，没有的照这里。要把已有的列表也改过来，可以统一所有文稿的格式，或者打开一篇后在“更多”菜单中选择“统一格式”。")
        }
    }

    private func style<Value>(_ part: WritableKeyPath<ListFormat, Value>) -> Binding<Value> {
        Binding(
            get: { model.editorPreferences.listFormat[keyPath: part] },
            set: { value in
                var style = model.editorPreferences.listFormat
                style[keyPath: part] = value
                model.changeListFormat(to: style)
            }
        )
    }

    @ViewBuilder
    private func progress(_ title: String, _ done: Int, _ total: Int) -> some View {
        LabeledContent {
            Text(verbatim: "\(done)/\(total)").monospacedDigit()
        } label: {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(title)
            }
        }
        Button("停止") { model.shared.formats.stop() }
    }
}

private struct PreviewSettings: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        @Bindable var model = model

        Section("预览方式") {
            Picker("预览方式", selection: $model.previewMode) {
                ForEach(PreviewMode.allCases) { mode in
                    Text(mode.displayTitle).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Section {
            Picker("远程图片和媒体", selection: $model.remoteMedia) {
                ForEach(RemoteMediaPolicy.allCases) { policy in
                    Text(policy.displayTitle).tag(policy)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("远程图片和媒体")
        } footer: {
            Text(model.remoteMedia.descriptionText)
        }
    }
}

// MARK: - 标签页、返回和前进按钮

private struct TabSettings: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        @Bindable var model = model

        Section {
            Picker("打开文稿和设置时", selection: $model.openPlacement) {
                ForEach(OpenPlacement.allCases) { placement in
                    Text(placement.displayTitle).tag(placement)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("打开文稿和设置时")
        } footer: {
            Text("在起始页上总是就地打开。替换当前标签页时，向右滑动可以返回上一页。")
        }
        Section {
            Toggle("总是显示标签栏", isOn: $model.alwaysShowTabStripOnWide)
        } footer: {
            Text("在宽屏上只有一个标签页时也显示标签栏。")
        }
    }
}

private struct NavigationButtonSettings: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        @Bindable var model = model

        Section {
            Picker("返回和前进按钮", selection: $model.navBehavior) {
                ForEach(NavButtonBehavior.allCases) { behavior in
                    OptionLabel(title: behavior.displayTitle, detail: behavior.descriptionText).tag(behavior)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }
}

// MARK: - 文件、附件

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
        case .long: "长路径"
        case .short: "短路径"
        }
    }

    fileprivate var example: String {
        ShownPath(.local, [WorkspaceStore.defaultWorkspaceName, "写作", "大纲.md"]).copyable(self)
    }
}

private struct FileSettings: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        @Bindable var model = model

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
        } footer: {
            Text("决定文件面板“＋”与起始页的默认新建位置，打开iCloud云盘后可选iCloud。")
        }
        Section {
            Picker("拷贝路径", selection: $model.copyPathStyle) {
                ForEach(CopyPathStyle.allCases) { style in
                    OptionLabel(title: style.displayTitle, detail: style.example).tag(style)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("拷贝路径")
        } footer: {
            Text("长路径可以粘贴到地址栏或链接里打开。选择短路径时，粘贴到链接里的仍是长路径。要在链接里写相对路径，在括号里输入“./”，再从列出的文件中选择。")
        }
    }
}

extension ImagePasteFormat {
    var displayTitle: String {
        switch self {
        case .original: "原图"
        case .png: "PNG"
        case .heif: "HEIF"
        }
    }

    fileprivate var descriptionText: String {
        switch self {
        case .original: "完整保留包括HDR增益图与人像深度在内的全部信息。"
        case .png: "无损保存并自动转正方向，保留EXIF、GPS与色域，不含HDR增益图。"
        case .heif: "采用系统默认高质量有损压缩，保留HDR增益图与元数据，但部分浏览器与GitHub网页无法显示。"
        }
    }
}

private struct AttachmentSettings: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let sections = WorkspaceScope.allCases.filter { !model.store.settingsFolders(in: $0).isEmpty }

        Section {
            Picker("图片格式", selection: $model.imagePasteFormat) {
                ForEach(ImagePasteFormat.allCases) { format in
                    OptionLabel(title: format.displayTitle, detail: format.descriptionText).tag(format)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("图片格式")
        } footer: {
            Text("粘贴或拖进文稿的图片按所选格式保存；动图、多帧图片和SVG保留原图。")
        }
        // 存放在哪里，照文件面板分节（作者定）
        ForEach(sections) { section in
            Section {
                ForEach(model.store.settingsFolders(in: section), id: \.target) { AssetFolderRow(folder: $0) }
            } header: {
                Text(section.sectionTitle(localDeviceName: model.store.localDeviceName))
            } footer: {
                if section == sections.last { Text("附件的存放位置按根文件夹各自设置。") }
            }
        }
    }
}

private struct AssetFolderRow: View {
    let folder: SettingsMap.Folder
    @Environment(WindowModel.self) private var model

    var body: some View {
        let place = SettingsPlace.assetFolder(folder.target)
        let setting = model.store.assetFolderSetting(for: folder.target) ?? .standard
        let section = folder.scope.sectionTitle(localDeviceName: model.store.localDeviceName)
        SettingsLink(place: place, value: "\(setting.placement.displayTitle) · \(setting.folderName)") {
            Label { Text(folder.name) } icon: { icon.foregroundStyle(Color.accentColor) }
        }
        .accessibilityLabel("\(folder.name)，\(section)，\(setting.placement.displayTitle)，\(setting.folderName)")
    }

    @ViewBuilder
    private var icon: some View {
        switch folder.target {
        case .folder(let id):
            if let workspace = model.store.workspaces.first(where: { $0.id == id }) { WorkspaceFolderIcon(workspace: workspace) }
        case .localRoot: Image(systemName: "folder")
        case .iCloudRoot: ICloudFolderIcon()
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

    fileprivate var descriptionText: String {
        switch self {
        case .nearest: "用离文稿最近的附件文件夹，没有就建在文稿旁边。"
        case .topmost: "用最上层的附件文件夹，没有就建在根文件夹里。"
        }
    }
}

/// 一个根文件夹的附件放在哪里，规则见 `MarkdownCore.AssetFolderRules`。
private struct AssetFolderSettings: View {
    let target: AssetFolderTarget
    @Environment(WindowModel.self) private var model
    @State private var folderName = ""
    @FocusState private var isEditingName: Bool

    private var setting: AssetFolderSetting { model.store.assetFolderSetting(for: target) ?? .standard }

    private func change(_ edit: (inout AssetFolderSetting) -> Void) {
        guard var updated = model.store.assetFolderSetting(for: target) else { return }
        edit(&updated)
        model.store.setAssetFolderSetting(updated, for: target)
    }

    var body: some View {
        Section("位置") {
            Picker("位置", selection: Binding(get: { setting.placement }, set: { placement in change { $0.placement = placement } })) {
                ForEach(AssetPlacement.allCases, id: \.self) { placement in
                    OptionLabel(title: placement.displayTitle, detail: placement.descriptionText).tag(placement)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }

        Section {
            TextField(AssetFolderRules.defaultFolderName, text: $folderName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($isEditingName)
                .submitLabel(.done)
                // 边打边存，只存合规的
                .onChange(of: folderName) { _, name in
                    guard let valid = AssetFolderRules.validatedFolderName(name, forbiddingReservedRootNames: target.isRoot),
                          valid != setting.folderName else { return }
                    change { $0.folderName = valid }
                }
                // 打到一半不合规的没有存，放下键盘就写回存着的；别的窗口里改了也跟着换
                .onChange(of: isEditingName ? nil : setting.folderName, initial: true) { _, saved in
                    if let saved { folderName = saved }
                }
        } header: {
            Text("文件夹名")
        } footer: {
            // 根目录下的不能用系统的保留名
            if AssetFolderRules.validatedFolderName(folderName, forbiddingReservedRootNames: target.isRoot) == nil {
                Text(target.isRoot
                    ? "文件夹名不能为空，不能包含“/”，不能以“.”开头，也不能使用系统保留名“Inbox”。"
                    : "文件夹名不能为空，不能包含“/”，也不能以“.”开头。")
                    .foregroundStyle(.red)
            } else {
                Text("路径上已经有同名的文件夹时，直接放进去。")
            }
        }
    }
}

// MARK: - 关于斟酌

private struct AboutSettings: View {
    var body: some View {
        Section {
            LabeledContent("版本", value: AppVersion.displayString)
            // GPLv3 第 5(d) 条的法律声明、源代码地址、附加条款和第三方许可证（LegalInfoView.swift）
            SettingsLink(place: .legal) { Text("法律信息") }
        }
    }
}
