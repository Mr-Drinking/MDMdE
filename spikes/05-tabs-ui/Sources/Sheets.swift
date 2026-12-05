// 快速打开的内容，以及弹出的面板：标签页总览、iPhone 横屏的文件树、设置、大纲。

import SwiftUI

/// 快速打开的内容，照 VS Code 只留转到文件和全局搜索。编辑中的地址栏、只有文件树时底栏的搜索框，都把它盖在页面上。
struct QuickOpenList: View {
    let query: String
    @Binding var mode: QuickOpenMode
    let onDone: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        // `%` 开头时临时切到全局搜索，同 VS Code。触屏上点下面的模式行切换。
        let typedPrefix = query.hasPrefix("%")
        let activeMode: QuickOpenMode = typedPrefix ? .text : mode
        let text = (typedPrefix ? String(query.dropFirst()) : query).trimmingCharacters(in: .whitespaces)
        List {
            if text.isEmpty {
                Section {
                    modeRow("转到文件", hint: "按文件名或标题", symbol: "doc.text.magnifyingglass",
                            value: .files, active: activeMode)
                    modeRow("全局搜索", hint: "%", symbol: "text.magnifyingglass",
                            value: .text, active: activeMode)
                }
                if activeMode == .files && !model.recent.isEmpty {
                    Section("最近打开") {
                        ForEach(model.recent, id: \.self) { fileRow($0) }
                    }
                }
            } else if activeMode == .files {
                let results = model.searchFiles(text)
                if results.isEmpty {
                    Text("没有匹配的文件").foregroundStyle(.secondary)
                }
                ForEach(results, id: \.self) { fileRow($0) }
            } else {
                let hits = model.searchText(text)
                if hits.isEmpty {
                    Text("全工作区都没有找到").foregroundStyle(.secondary)
                }
                ForEach(hits) { hit in
                    Button {
                        pick(hit.path)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(hit.line).lineLimit(2)
                            Text("\(Paths.relative(hit.path))：第 \(hit.lineNumber) 行")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
    }

    private func modeRow(_ title: String, hint: String, symbol: String,
                         value: QuickOpenMode, active: QuickOpenMode) -> some View {
        Button {
            mode = value
        } label: {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                Text(hint).font(.footnote).foregroundStyle(.secondary)
                Image(systemName: "checkmark")
                    .foregroundStyle(.tint)
                    .opacity(active == value ? 1 : 0)
            }
        }
        .foregroundStyle(.primary)
    }

    /// 文件结果照 VS Code 的排法：文档名在前，路径变淡跟在后面。
    private func fileRow(_ path: String) -> some View {
        Button {
            pick(path)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.text").foregroundStyle(.secondary)
                Text(Paths.name(of: path)).layoutPriority(1)
                Text(Paths.parent(of: path))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .truncationMode(.head)
            }
            .lineLimit(1)
        }
        .foregroundStyle(.primary)
    }

    private func pick(_ path: String) {
        model.open(path)
        onDone()
    }
}

/// 标签页总览，照 Safari：整屏，两列缩略图卡片，卡片右上角关闭，下面是图标和标题；
/// 底栏左「+」、中间标签页数、右边蓝色的完成。
struct TabOverview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 18)], spacing: 22) {
                    ForEach(model.tabs) { tab in
                        TabCard(tab: tab) {
                            model.select(tab.id)
                            dismiss()
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background {
                LinearGradient(colors: [Color(.systemGray6), Color(.systemGray5)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
            // 关掉最后一个标签页就回到只有文件树的样子，总览也跟着收起。
            .onChange(of: model.tabs.isEmpty) { _, empty in
                if empty { dismiss() }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("关闭全部标签页", systemImage: "xmark", role: .destructive) { model.closeAll() }
                    } label: {
                        Label("更多", systemImage: "ellipsis")
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("新标签页", systemImage: "plus") {
                        model.newTab()
                        dismiss()
                    }
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    Text("\(model.tabs.count) 个标签页")
                        .font(.headline)
                        .padding(.horizontal, 14)
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    Button("完成", systemImage: "checkmark") { dismiss() }
                        .buttonStyle(.glassProminent)
                }
            }
        }
    }
}

struct TabCard: View {
    let tab: BrowserTab
    let onSelect: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let selected = tab.id == model.selectedID
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        VStack(spacing: 8) {
            TabThumbnail(tab: tab)
                .aspectRatio(0.72, contentMode: .fit)
                .clipShape(shape)
                .overlay(shape.strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.06),
                                            lineWidth: selected ? 3 : 1))
                .overlay(alignment: .topTrailing) {
                    Button {
                        model.close(tab.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(.regularMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .accessibilityLabel("关闭标签页")
                }
                .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                .contentShape(shape)
                .onTapGesture(perform: onSelect)
            HStack(spacing: 6) {
                Image(systemName: model.kind(of: tab).symbol)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(model.title(of: tab))
                    .lineLimit(1)
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 4)
        }
    }
}

/// 卡片里的缩略图：按 390 点宽排好页面内容，再整体缩小到卡片大小。只是画出来，不能点。
struct TabThumbnail: View {
    let tab: BrowserTab
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { geometry in
            let virtualWidth: CGFloat = 390
            let scale = geometry.size.width / virtualWidth
            content
                .frame(width: virtualWidth, height: geometry.size.height / max(scale, 0.01), alignment: .topLeading)
                .scaleEffect(scale, anchor: .topLeading)
        }
        .background(Color(.systemBackground))
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var content: some View {
        switch tab.location {
        case .document(let path)?:
            if tab.display == .edit {
                Text(model.texts[path] ?? "")
                    .font(.body)
                    .padding(.horizontal, 20)
                    .padding(.top, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                MarkdownBlocks(text: model.texts[path] ?? "", documentPath: path)
                    .padding(.horizontal, 20)
                    .padding(.top, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case nil:
            VStack(alignment: .leading, spacing: 10) {
                Text("文件").font(.largeTitle.bold()).padding(.bottom, 6)
                ForEach(model.workspaces) { workspace in
                    Text(workspace.name).font(.headline).foregroundStyle(.secondary)
                    ForEach(model.children(of: workspace.name).prefix(4), id: \.self) { path in
                        Label(Paths.name(of: path), systemImage: model.isFolder(path) ? "folder" : "doc.text")
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// iPhone 横屏时整页弹出的文件树，同 Safari 横屏时书签按钮弹出的面板。
struct FilesSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            FileTree()
                .navigationTitle("文件")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        SettingsButton()
                    }
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    // 同 Safari 横屏的书签面板：「⋯」旁边一个普通的关闭按钮，不用蓝色的完成。
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("关闭", systemImage: "xmark") { dismiss() }
                    }
                }
        }
    }
}

struct SettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("phoneOverlaySidebar") private var phoneOverlaySidebar = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section {
                    Picker("预览方式", selection: $model.previewMode) {
                        ForEach(PreviewMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("预览方式")
                } footer: {
                    Text("底栏的「预览」轻点时按这里的方式打开，长按可以临时换另外两种。「并排」只在宽屏上有，窄屏上按「在当前标签页切换」处理。")
                }
                Section {
                    Toggle("iPhone 上用盖上来的侧边栏", isOn: $phoneOverlaySidebar)
                } header: {
                    Text("实验")
                } footer: {
                    Text("把分栏视图的尺寸类改成宽屏，骗它在 iPhone 上不折叠成导航栈。只为看效果，不是定下来的做法。")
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

/// 「≡」里的大纲。正式实现用 MarkdownCore 的 OutlineScanner；原型里逐行认 `#`。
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
                Text(heading.title)
                    .font(heading.level == 1 ? .headline : .body)
                    .padding(.leading, CGFloat(heading.level - 1) * 16)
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
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
