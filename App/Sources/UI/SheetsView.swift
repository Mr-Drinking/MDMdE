// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 辅助面板集合：设置、文稿大纲（真跳转）、文稿统计面板（字数/字符/段落/阅读时长/结构明细）、
// 共享/导出（含干净富文本 HTML 拷贝）、目标文件夹选择、系统文件夹选择器与 QuickLook 预览。

import MarkdownCore
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SheetRouter: View {
    let sheet: ActiveSheet
    @Environment(AppModel.self) private var model

    var body: some View {
        switch sheet {
        case .settings:
            SettingsSheet()
        case .outline(let path):
            OutlineSheet(documentPath: path)
        case .stats(let path):
            DocumentStatsSheet(documentPath: path)
        case .exportDoc(let path):
            ExportSheet(documentPath: path)
        case .folderPicker(let mode, let paths):
            FolderPickerSheet(mode: mode, sourcePaths: paths)
        case .quickLook(let url):
            QuickLookSheet(fileURL: url)
        }
    }
}

// MARK: - 文稿统计面板（参考 Bear / iA Writer / Ulysses 风格）

struct DocumentStatsSheet: View {
    let documentPath: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let text = model.sessions.existingSession(for: documentPath)?.currentText
            ?? model.store.readTextFromDisk(at: documentPath)
            ?? ""
        let stats = WordCounter.count(text)
        let headingCount = OutlineScanner.headings(in: text).count
        let codeBlockCount = CodeBlockMap(text: text).ranges.count
        let fileURL = model.store.url(for: documentPath)
        let fileSize = fileSizeText(for: fileURL)
        let modifiedAt = modifiedDateText(for: fileURL)

        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                        spacing: 12
                    ) {
                        statCard(
                            title: "字数",
                            value: formattedCount(stats.words),
                            footnote: "中文逐字，西文按词",
                            symbol: "character.textbox",
                            tint: .blue
                        )
                        statCard(
                            title: "字符数",
                            value: formattedCount(stats.characters),
                            footnote: "含空白\(formattedCount(stats.charactersIncludingSpaces))",
                            symbol: "textformat.123",
                            tint: .indigo
                        )
                        statCard(
                            title: "段落与行",
                            value: "\(formattedCount(stats.paragraphs))段",
                            footnote: "共\(formattedCount(stats.lines))行",
                            symbol: "text.alignleft",
                            tint: .teal
                        )
                        statCard(
                            title: "预计阅读",
                            value: readingTimeText(seconds: stats.estimatedReadingSeconds),
                            footnote: "按每分钟400字估算",
                            symbol: "clock",
                            tint: .orange
                        )
                    }

                    detailSection(title: "构成明细") {
                        detailRow("中日韩文字", value: "\(formattedCount(stats.cjkCharacters))字")
                        Divider().padding(.leading, 14)
                        detailRow("西文词数", value: "\(formattedCount(stats.latinWords))词")
                        Divider().padding(.leading, 14)
                        detailRow("标题数", value: "\(headingCount)个")
                        Divider().padding(.leading, 14)
                        detailRow("代码块", value: "\(codeBlockCount)段")
                    }

                    detailSection(title: "文件信息") {
                        detailRow("文件名", value: WorkspacePath.name(of: documentPath))
                        Divider().padding(.leading, 14)
                        detailRow("路径", value: WorkspacePath.relative(documentPath))
                        if let fileSize {
                            Divider().padding(.leading, 14)
                            detailRow("大小", value: fileSize)
                        }
                        if let modifiedAt {
                            Divider().padding(.leading, 14)
                            detailRow("修改时间", value: modifiedAt)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("文稿统计")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func statCard(title: String, value: String, footnote: String, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(footnote)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func detailSection<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 6)
            VStack(spacing: 0) {
                content()
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func detailRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer(minLength: 12)
            Text(value)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func formattedCount(_ n: Int) -> String {
        n.formatted(.number)
    }

    private func readingTimeText(seconds: Int) -> String {
        if seconds <= 0 { return "0秒" }
        if seconds < 60 { return "约\(seconds)秒" }
        let minutes = Int((Double(seconds) / 60.0).rounded())
        if minutes < 60 { return "约\(minutes)分钟" }
        let hours = minutes / 60
        let rem = minutes % 60
        return rem == 0 ? "约\(hours)小时" : "约\(hours)小时\(rem)分"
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
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

// MARK: - 设置面板

struct SettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model

        NavigationStack {
            Form {
                Section {
                    Toggle("显示行号", isOn: $model.editorPreferences.showsLineNumbers)

                    Picker("行高倍数", selection: $model.editorPreferences.lineHeightMultiple) {
                        ForEach(SemanticStyle.lineHeightChoices, id: \.self) { choice in
                            Text(String(format: "%.1f倍", choice)).tag(choice)
                        }
                    }

                    Stepper(
                        "字号微调：\(model.editorPreferences.fontSizeOffset >= 0 ? "+" : "")\(Int(model.editorPreferences.fontSizeOffset))pt",
                        value: $model.editorPreferences.fontSizeOffset,
                        in: -4...8,
                        step: 1
                    )

                    Picker("宽屏正文行宽上限", selection: $model.editorPreferences.maxLineWidth) {
                        Text("紧凑（600pt）").tag(600.0)
                        Text("舒适（700pt）").tag(700.0)
                        Text("宽松（820pt）").tag(820.0)
                        Text("满宽").tag(2000.0)
                    }
                } header: {
                    Text("编辑器排版")
                } footer: {
                    Text("关闭行号时默认拷贝富文本；开启行号时标题不放大字号并默认拷贝Markdown源码。中文始终保持直立不做斜体。")
                }

                Section("外观") {
                    Picker("主题", selection: $model.editorPreferences.theme) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.rawValue).tag(theme)
                        }
                    }
                    Toggle("深色模式下使用OLED纯黑背景", isOn: $model.editorPreferences.usesOLEDBlack)
                }

                Section {
                    Picker("前进/后退按钮行为", selection: $model.navBehavior) {
                        ForEach(NavButtonBehavior.allCases) { behavior in
                            Text(behavior.rawValue).tag(behavior)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("</>按钮行为")
                } footer: {
                    Text(model.navBehavior.descriptionText)
                }

                Section {
                    Picker("默认预览方式", selection: $model.previewMode) {
                        ForEach(PreviewMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("预览方式")
                } footer: {
                    Text("默认在宽屏并排预览、窄屏页内切换；长按预览按钮可临时改用其他方式。")
                }

                Section("标签页") {
                    Toggle("单标签页时也显示宽屏标签条", isOn: $model.alwaysShowTabStripOnWide)
                }

                Section("关于斟酌（MDMdE）") {
                    LabeledContent("版本", value: AppVersion.displayString)
                    LabeledContent("编辑器内核", value: "UITextView + TextKit 2")
                    LabeledContent("开源许可证", value: "GPL-3.0-only")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 文稿大纲面板（基于 MarkdownCore.OutlineScanner，点击精准跳到对应源码行）

struct OutlineSheet: View {
    let documentPath: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var headings: [MarkdownCore.Heading] {
        let text = model.sessions.existingSession(for: documentPath)?.currentText
            ?? model.store.readTextFromDisk(at: documentPath)
            ?? ""
        return OutlineScanner.headings(in: text)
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
            .navigationTitle("文稿大纲")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 共享与导出面板（含 ADR-007 干净富文本 HTML 拷贝）

struct ExportSheet: View {
    let documentPath: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let text = model.sessions.existingSession(for: documentPath)?.currentText
            ?? model.store.readTextFromDisk(at: documentPath)
            ?? ""
        let stats = WordCounter.count(text)
        let name = WorkspacePath.name(of: documentPath)
        let fileURL = model.store.url(for: documentPath)

        NavigationStack {
            List {
                Section("文稿概览") {
                    LabeledContent("文件名", value: name)
                    LabeledContent("相对路径", value: WorkspacePath.relative(documentPath))
                    LabeledContent("字数（中文逐字/西文按词）", value: "\(stats.words)字")
                    LabeledContent("字符数（不含空白/全部）", value: "\(stats.characters) / \(stats.charactersIncludingSpaces)")
                }

                Section("共享与复制") {
                    if let fileURL {
                        ShareLink(item: fileURL) {
                            Label("通过系统共享表单分享文件", systemImage: "square.and.arrow.up")
                        }
                    }

                    Button {
                        UIPasteboard.general.setItems([
                            [UTType.utf8PlainText.identifier: text],
                        ], options: [:])
                        model.showToast("已拷贝Markdown源码")
                        dismiss()
                    } label: {
                        Label("拷贝Markdown纯文本", systemImage: "doc.on.doc")
                    }

                    Button {
                        copyAsRichTextHTML(markdown: text)
                    } label: {
                        Label("复制为富文本（兼容备忘录与邮件）", systemImage: "doc.richtext")
                    }
                }
            }
            .navigationTitle("共享/导出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func copyAsRichTextHTML(markdown: String) {
        let fullHTML = RichTextHTMLRenderer.renderDocument(markdown)
        var item: [String: Any] = [
            UTType.utf8PlainText.identifier: markdown,
        ]
        if let htmlData = fullHTML.data(using: .utf8) {
            item[UTType.html.identifier] = htmlData
        }
        UIPasteboard.general.setItems([item], options: [:])
        model.showToast("已复制为富文本，可直接粘贴到邮件或备忘录")
        dismiss()
    }
}

// MARK: - 移动 / 拷贝目标文件夹选择器

struct FolderPickerSheet: View {
    let mode: FolderPickerMode
    let sourcePaths: [String]
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("已选\(sourcePaths.count)项") {
                    ForEach(sourcePaths.prefix(5), id: \.self) { path in
                        Label(WorkspacePath.name(of: path), systemImage: model.store.isFolder(path) ? "folder" : "doc.text")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("选择目标文件夹") {
                    ForEach(model.store.allFoldersSorted, id: \.self) { folder in
                        let depth = max(0, folder.split(separator: "/").count - 1)
                        Button {
                            if mode == .move {
                                model.move(paths: sourcePaths, toFolder: folder)
                            } else {
                                model.copy(paths: sourcePaths, toFolder: folder)
                            }
                            model.isSelectingFiles = false
                            model.selectedFilePaths.removeAll()
                            dismiss()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: depth == 0 ? "externaldrive" : "folder.fill")
                                    .foregroundStyle(.tint)
                                Text(WorkspacePath.name(of: folder)).foregroundStyle(.primary)
                                Spacer()
                                if depth > 0 {
                                    Text(WorkspacePath.parent(of: folder))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.leading, CGFloat(depth) * 14)
                        }
                    }
                }
            }
            .navigationTitle(mode.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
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
