// 各类辅助面板：设置（含 < > 三模式与预览方式）、文稿大纲、文件引用（反向链接）、
// 目标文件夹选择器（移动/拷贝）、克隆 Git 仓库、打开文件夹、共享与导出。

import SwiftUI
import UIKit

// MARK: - 设置面板

struct SettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model

        NavigationStack {
            Form {
                Section {
                    Picker("前进 / 后退按钮行为", selection: $model.navBehavior) {
                        ForEach(NavButtonBehavior.allCases) { behavior in
                            Text(behavior.rawValue).tag(behavior)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("< 与 > 按钮行为")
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
                    Text("轻点「预览」按这里的方式打开；长按会显示当前未选择的其他方式临时使用。「并排预览」只在宽屏生效。")
                }

                Section {
                    Toggle("单标签页时也显示宽屏标签条", isOn: $model.alwaysShowTabStripOnWide)
                } header: {
                    Text("标签页")
                } footer: {
                    Text("关闭时照 Safari 规则：宽屏与横屏在打开 2 个及以上标签页时自动浮现标签条。")
                }

                Section {
                    Toggle("总览用自定义非 Lazy 网格", isOn: $model.usesEagerOverviewGrid)
                    Toggle("拖拽排序时显示长按菜单", isOn: $model.showsReorderContextMenus)
                } header: {
                    Text("实验：拖拽重排")
                } footer: {
                    Text("打开第一个开关时，总览用自定义非 Lazy Layout 替代 LazyVGrid，可对比两者的落位动画；关闭第二个开关可去掉标签条与总览卡片的长按菜单。")
                }

                Section("原型说明") {
                    LabeledContent("最低系统要求", value: "iOS / iPadOS 27.2")
                    LabeledContent("界面架构", value: "纯 SwiftUI + Liquid Glass")
                    LabeledContent("标签页分组", value: "不做（照需求精简）")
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

// MARK: - 大纲面板

struct OutlineSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private struct Heading: Identifiable {
        let id: Int
        let level: Int
        let title: String
    }

    private var headings: [Heading] {
        guard let path = model.currentDocument, let text = model.texts[path] else { return [] }
        var result: [Heading] = []
        for (index, line) in text.split(separator: "\n").enumerated() {
            let level = line.prefix { $0 == "#" }.count
            guard (1...6).contains(level), line.dropFirst(level).hasPrefix(" ") else { continue }
            result.append(Heading(id: index, level: level, title: String(line.dropFirst(level + 1))))
        }
        return result
    }

    var body: some View {
        NavigationStack {
            List(headings) { heading in
                Button {
                    model.showToast("已跳转至「\(heading.title)」")
                    dismiss()
                } label: {
                    Text(heading.title)
                        .font(heading.level == 1 ? .headline : .body)
                        .foregroundStyle(.primary)
                        .padding(.leading, CGFloat(heading.level - 1) * 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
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

// MARK: - 查找文件引用（反向链接）面板

struct ReferencesSheet: View {
    let targetPath: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let refs = model.findReferences(to: targetPath)

        NavigationStack {
            List {
                Section("目标文稿") {
                    LabeledContent("文件名", value: Paths.name(of: targetPath))
                    LabeledContent("路径", value: targetPath)
                }

                Section("引用此文件的文稿（\(refs.count)）") {
                    if refs.isEmpty {
                        ContentUnavailableView(
                            "暂无其他文稿引用此文件",
                            systemImage: "link",
                            description: Text("当其他 Markdown 文稿用相对链接指向这里时，会出现在此列表中。")
                        )
                    } else {
                        ForEach(refs) { ref in
                            Button {
                                dismiss()
                                model.openDocument(ref.sourcePath)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(Paths.name(of: ref.sourcePath))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text("第 \(ref.lineNumber) 行")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(ref.excerpt)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                .padding(.vertical, 2)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("查找文件引用")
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

// MARK: - 移动 / 拷贝目标文件夹选择面板

struct FolderPickerSheet: View {
    let mode: FolderPickerMode
    let sourcePaths: [String]
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("已选 \(sourcePaths.count) 项") {
                    ForEach(sourcePaths.prefix(5), id: \.self) { path in
                        Label(Paths.name(of: path), systemImage: model.isFolder(path) ? "folder" : "doc.text")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if sourcePaths.count > 5 {
                        Text("以及另外 \(sourcePaths.count - 5) 项…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("选择目标文件夹") {
                    ForEach(model.allFoldersSorted, id: \.self) { folder in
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
                                Text(Paths.name(of: folder))
                                    .foregroundStyle(.primary)
                                Spacer()
                                if depth > 0 {
                                    Text(Paths.parent(of: folder))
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

// MARK: - 克隆 Git 仓库面板（模拟 HTTPS 克隆进度）

struct CloneRepoSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = "https://github.com/mr-drinking/writing-notes.git"
    @State private var folderName = ""
    @State private var branch = "main"
    @State private var isCloning = false
    @State private var progress: Double = 0

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://github.com/user/repo.git", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("本地工作区名（留空自动推导）", text: $folderName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("默认分支", text: $branch)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("HTTPS 仓库地址")
                } footer: {
                    Text("首版通过 libgit2 + HTTPS 克隆，支持个人访问令牌或网页认证。")
                }

                if isCloning {
                    Section("正在克隆…") {
                        ProgressView(value: progress) {
                            Text("正在接收对象（\(Int(progress * 100))%）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("克隆 Git 仓库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isCloning)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("克隆") {
                        startClone()
                    }
                    .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCloning)
                }
            }
        }
    }

    private func startClone() {
        isCloning = true
        Task {
            for step in 1...5 {
                try? await Task.sleep(for: .milliseconds(120))
                withAnimation(.easeInOut(duration: 0.12)) {
                    progress = Double(step) / 5.0
                }
            }
            model.cloneGitRepository(url: urlText, folderName: folderName, branch: branch)
            dismiss()
        }
    }
}

// MARK: - 打开文件夹面板

struct OpenFolderSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var folderName = "研究笔记"
    @State private var kind: WorkspaceKind = .local

    var body: some View {
        NavigationStack {
            Form {
                Section("模拟从系统「文件」选择文件夹") {
                    TextField("文件夹名称", text: $folderName)
                    Picker("位置类型", selection: $kind) {
                        Text("本机").tag(WorkspaceKind.local)
                        Text("iCloud").tag(WorkspaceKind.iCloud)
                        Text("Git 仓库").tag(WorkspaceKind.git)
                    }
                    .pickerStyle(.segmented)
                }
            }
            .navigationTitle("打开文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("打开") {
                        model.addOpenedFolderWorkspace(name: folderName, kind: kind)
                        dismiss()
                    }
                    .disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - 共享与导出面板

struct ExportSheet: View {
    let documentPath: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let text = model.texts[documentPath] ?? ""
        let name = Paths.name(of: documentPath)

        NavigationStack {
            List {
                Section("文稿信息") {
                    LabeledContent("名称", value: name)
                    LabeledContent("相对路径", value: Paths.relative(documentPath))
                    LabeledContent("字符数", value: "\(text.count)")
                }

                Section("共享与导出") {
                    ShareLink(item: text, subject: Text(name)) {
                        Label("通过系统共享表单分享 Markdown", systemImage: "square.and.arrow.up")
                    }

                    Button {
                        UIPasteboard.general.string = text
                        model.showToast("已拷贝 Markdown 源码")
                        dismiss()
                    } label: {
                        Label("拷贝 Markdown 纯文本", systemImage: "doc.on.doc")
                    }

                    Button {
                        model.showToast("原型演示：已导出 HTML（复用预览管线）")
                        dismiss()
                    } label: {
                        Label("导出为 HTML（含样式）", systemImage: "chevron.left.forwardslash.chevron.right")
                    }

                    Button {
                        model.showToast("原型演示：已导出 PDF")
                        dismiss()
                    } label: {
                        Label("导出为 PDF", systemImage: "doc.richtext")
                    }
                }
            }
            .navigationTitle("共享 / 导出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
