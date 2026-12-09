// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 辅助面板集合：设置、大纲（点按跳到对应行）、文稿统计（系统分组列表）、移动到文件夹、QuickLook 预览。
// 共享与导出不再有中间页：菜单里的「共享…」直接弹系统共享表单（审计第五节）。

import MarkdownCore
import QuickLook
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
        case .quickLook(let url):
            QuickLookSheet(fileURL: url)
        case .movePicker(let request):
            MovePickerSheet(request: request)
        }
    }
}

// MARK: - 文稿统计（系统分组列表，口径写在节脚注里；审计第五节）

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
                    LabeledContent("字数", value: formatted(stats.words))
                    LabeledContent("字符数", value: formatted(stats.charactersIncludingSpaces))
                    LabeledContent("不含空格的字符数", value: formatted(stats.characters))
                    LabeledContent("段落", value: formatted(stats.paragraphs))
                    LabeledContent("行", value: formatted(stats.lines))
                    LabeledContent("预计阅读时间", value: readingTimeText(seconds: stats.estimatedReadingSeconds))
                } footer: {
                    Text("字数按中文一个字算一个、西文一个词算一个统计；阅读时间按每分钟400字估算。")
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

struct SettingsSheet: View {
    @Environment(WindowModel.self) private var model
    @Environment(\.dismiss) private var dismiss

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

                Section("外观") {
                    Picker("外观", selection: $model.editorPreferences.theme) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.displayTitle).tag(theme)
                        }
                    }
                    Toggle("深色模式下使用纯黑背景", isOn: $model.editorPreferences.usesOLEDBlack)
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
                } footer: {
                    Text("按住预览按钮可以临时换一种方式。")
                }

                Section {
                    Picker("从文件列表打开文稿时", selection: $model.fileTreeOpenBehavior) {
                        ForEach(FileTreeOpenBehavior.allCases) { behavior in
                            Text(behavior.displayTitle).tag(behavior)
                        }
                    }
                    Toggle("总是显示标签栏", isOn: $model.alwaysShowTabStripOnWide)
                } header: {
                    Text("标签页")
                } footer: {
                    Text("“总是显示标签栏”在宽屏上只有一个标签页时也显示标签栏。")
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

// MARK: - 非文本文件 QuickLook 预览（ADR-007）

struct QuickLookSheet: UIViewControllerRepresentable {
    let fileURL: URL

    func makeCoordinator() -> Coordinator { Coordinator(fileURL: fileURL) }

    func makeUIViewController(context: Context) -> UINavigationController {
        let ql = QLPreviewController()
        ql.dataSource = context.coordinator
        return UINavigationController(rootViewController: ql)
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let fileURL: URL
        init(fileURL: URL) { self.fileURL = fileURL }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            fileURL as NSURL
        }
    }
}
