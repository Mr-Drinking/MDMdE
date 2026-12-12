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

    var body: some View {
        let text = model.currentText(of: documentPath)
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
                    LabeledContent("位置", value: WorkspacePath.parent(of: documentPath))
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

    private var candidateFolders: [String] {
        model.store.allFoldersSorted.filter { folder in
            if let ws = model.store.workspace(named: folder), ws.origin == .appDocumentsLooseFiles || ws.isExternalSingleFiles {
                return false
            }
            if model.store.workspaceNeedsReauth(forPath: folder) { return false }
            return !request.paths.contains { moving in
                folder == moving || folder.hasPrefix(moving + "/") || WorkspacePath.parent(of: moving) == folder
            }
        }
    }

    var body: some View {
        NavigationStack {
            List(candidateFolders, id: \.self) { folder in
                Button {
                    dismiss()
                    model.move(paths: request.paths, toFolder: folder)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(WorkspacePath.name(of: folder))
                                .foregroundStyle(.primary)
                            let parent = WorkspacePath.parent(of: folder)
                            if !parent.isEmpty {
                                Text(parent)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                        }
                    } icon: {
                        Image(systemName: "folder")
                    }
                }
            }
            .overlay {
                if candidateFolders.isEmpty {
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
}

// MARK: - 设置（只留用户能理解的选项，说明写效果不写实现；审计第五节）

// MARK: - 附件位置（每个根文件夹一页：位置和文件夹名，规则见 MarkdownCore.AssetFolderRules）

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

struct AssetFolderSettingView: View {
    @Environment(WindowModel.self) private var model
    let workspace: WorkspaceRecord
    @State private var folderName = ""

    var body: some View {
        let setting = model.store.assetFolderSetting(for: workspace)
        Form {
            Section {
                Picker("位置", selection: Binding(
                    get: { setting.placement },
                    set: { placement in
                        var updated = model.store.assetFolderSetting(for: workspace)
                        updated.placement = placement
                        model.store.setAssetFolderSetting(updated, for: workspace)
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
                if AssetFolderRules.validatedFolderName(folderName) == nil {
                    Text("文件夹名不能是空的，不能带“/”或“:”，也不能以“.”开头。")
                        .foregroundStyle(.red)
                } else {
                    Text("路径上已经有同名的文件夹时，直接放进去。")
                }
            }
        }
        .navigationTitle(workspace.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { folderName = setting.folderName }
        .onChange(of: folderName) { _, newName in
            // 只存合规的名字；改到一半的空名字等不存，离开时仍是上次合规的那个
            guard let valid = AssetFolderRules.validatedFolderName(newName) else { return }
            var updated = model.store.assetFolderSetting(for: workspace)
            guard updated.folderName != valid else { return }
            updated.folderName = valid
            model.store.setAssetFolderSetting(updated, for: workspace)
        }
    }
}

/// App 图标：默认一直是黑色的（`AppIcon`），可以换成跟随深浅外观切换的备选图标（`AppIcon-Adaptive`）。
/// 两套都是本机的品牌素材（`Config/Branding`），公开仓库的构建里没有备选图标，设置里就不显示这一项。
enum AppIconChoice {
    static let adaptiveName = "AppIcon-Adaptive"

    static var isAvailable: Bool {
        guard UIApplication.shared.supportsAlternateIcons else { return false }
        return ["CFBundleIcons", "CFBundleIcons~ipad"].contains { key in
            let icons = Bundle.main.object(forInfoDictionaryKey: key) as? [String: Any]
            let alternates = icons?["CFBundleAlternateIcons"] as? [String: Any]
            return alternates?[adaptiveName] != nil
        }
    }

    static var followsAppearance: Bool {
        UIApplication.shared.alternateIconName == adaptiveName
    }
}

struct SettingsSheet: View {
    @Environment(WindowModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var iconFollowsAppearance = AppIconChoice.followsAppearance
    @State private var iconChangeError: String?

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
                    if AppIconChoice.isAvailable {
                        Toggle("图标随深浅外观切换", isOn: $iconFollowsAppearance)
                    }
                } header: {
                    Text("外观")
                } footer: {
                    if AppIconChoice.isAvailable {
                        Text("关闭时，主屏幕上的图标一直是黑色的。")
                    }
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
                    ForEach(model.store.workspaces.filter { !$0.isExternalSingleFiles }) { workspace in
                        let setting = model.store.assetFolderSetting(for: workspace)
                        NavigationLink {
                            AssetFolderSettingView(workspace: workspace)
                        } label: {
                            LabeledContent(workspace.name, value: "\(setting.placement.displayTitle) · \(setting.folderName)")
                        }
                    }
                } header: {
                    Text("附件")
                } footer: {
                    Text("粘贴或拖进文稿的图片、视频和其他文件存放的位置，每个根文件夹各自设置。外部文稿不能添加这些文件。")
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
            .onChange(of: iconFollowsAppearance) { _, follows in
                guard follows != AppIconChoice.followsAppearance else { return }
                Task {
                    do {
                        // 换好后系统自己会弹一个「已更改图标」的提示
                        try await UIApplication.shared.setAlternateIconName(follows ? AppIconChoice.adaptiveName : nil)
                    } catch {
                        iconFollowsAppearance = AppIconChoice.followsAppearance
                        iconChangeError = error.localizedDescription
                    }
                }
            }
            .alert(
                "无法更换图标",
                isPresented: Binding(get: { iconChangeError != nil }, set: { if !$0 { iconChangeError = nil } })
            ) {
                Button("好", role: .cancel) {}
            } message: {
                Text(iconChangeError ?? "")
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

struct OutlineSheet: View {
    let documentPath: String
    @Environment(WindowModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var headings: [MarkdownCore.Heading] {
        OutlineScanner.headings(in: model.currentText(of: documentPath))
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
    }
}
