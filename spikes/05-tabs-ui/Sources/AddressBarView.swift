// 顶部栏与搜索/路径地址栏：
//   · 窄屏（iPhone 竖屏）：独立的液态玻璃「显示文件树」圆形按钮 + 液态玻璃地址/搜索胶囊（按钮独立出来避免输入手势冲突）。
//   · 宽屏（iPad / iPhone 横屏，按草图下方带标签条那张）：
//     [侧边栏] [< >] [地址/搜索胶囊] [≡ 👁 ⧉]。
//   · 轻点地址栏原地展开编辑并自动全选；支持完整路径、相对路径、跨工作区后缀与文件夹路径回车直达；
//     下方盖一层 QuickOpenOverlay（实时路径直达项、新建路径项、转到文件、全局搜索与批量替换）。
//   · 长按地址栏弹出菜单：共享/导出、拷贝路径、切换标签页（无标签页分组）、新建标签页、关闭标签页（红）、关闭所有标签页（红）。

import SwiftUI
import UIKit

// MARK: - 窄屏顶栏（iPhone 竖屏）

struct CompactTopBar: View {
    let isRegularWidth: Bool
    let onOpenFileTree: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            if !model.isAddressEditing {
                Button {
                    onOpenFileTree()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 20, weight: .medium))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel("显示文件树")
                .transition(.opacity)
            }

            AddressCapsule(isRegularWidth: isRegularWidth)

            if model.isAddressEditing {
                Button {
                    model.endAddressEditing()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel("取消")
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .animation(.easeInOut(duration: 0.22), value: model.isAddressEditing)
    }
}

// MARK: - 宽屏顶栏（iPad / iPhone 横屏，严格对齐草图带标签条版）

struct WideTopBar: View {
    let isRegularWidth: Bool
    let onToggleSidebar: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            if !model.isAddressEditing {
                // 1. 侧边栏 / 文件树按钮
                Button {
                    onToggleSidebar()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel(isRegularWidth ? "切换侧边栏" : "显示文件树")
                .transition(.opacity)

                // 2. < > 导航胶囊
                NavHistoryCapsule(isRegularWidth: isRegularWidth, compactHeight: 44)
                    .transition(.opacity)

                if isRegularWidth {
                    Spacer(minLength: 4)
                }
            }

            // 3. 中央搜索/路径地址胶囊（单一常驻玻璃容器，原地平滑拓宽）
            AddressCapsule(isRegularWidth: isRegularWidth)
                .frame(maxWidth: model.isAddressEditing ? .infinity : 500)

            if model.isAddressEditing {
                Button {
                    model.endAddressEditing()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel("取消")
                .transition(.opacity)
            } else {
                if isRegularWidth {
                    Spacer(minLength: 4)
                }
                // 4. 右侧工具胶囊 [≡ 👁 ⧉]
                WideTrailingToolsCapsule(isRegularWidth: isRegularWidth)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .animation(.easeInOut(duration: 0.22), value: model.isAddressEditing)
    }
}

// MARK: - 地址/搜索胶囊（单一常驻玻璃容器：静止态整条可短按与长按，编辑态原地切换为输入框）

private struct AddressCapsule: View {
    let isRegularWidth: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        ZStack {
            if model.isAddressEditing {
                HStack(spacing: 8) {
                    Image(systemName: model.quickOpenMode == .text ? "text.magnifyingglass" : "magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)

                    AutoSelectTextField(
                        text: $model.addressQuery,
                        placeholder: model.quickOpenMode == .text ? "全局搜索正文…" : "搜索文件或输入路径（如 docs/scope.md）",
                        onSubmit: {
                            _ = model.submitAddress(model.addressQuery, isRegularWidth: isRegularWidth)
                        }
                    )
                    .frame(maxWidth: .infinity, minHeight: 38)

                    if !model.addressQuery.isEmpty {
                        Button {
                            model.addressQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 17))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空")
                    }
                }
                .padding(.horizontal, 14)
                .transition(.opacity)
            } else {
                ZStack {
                    // 非零透明度填满整条胶囊，确保短按与长按在任意空白处 100% 命中
                    Capsule()
                        .fill(Color.primary.opacity(0.001))
                    idleAddressLabel
                        .padding(.horizontal, 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Capsule())
                .contentShape(.contextMenuPreview, Capsule())
                .onTapGesture {
                    model.beginAddressEditing()
                }
                .contextMenu {
                    addressContextMenu
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(idleAccessibilityText)
                .accessibilityHint("轻点搜索或输入路径，长按打开标签页与路径菜单")
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .glassEffect(.regular.interactive(), in: Capsule())
    }

    @ViewBuilder
    private var idleAddressLabel: some View {
        switch model.currentPage {
        case .startPage:
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(.secondary)
                Text("搜索或输入路径")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

        case .document(let path):
            let rel = Paths.relative(path)
            let folder = Paths.parent(of: rel)
            let fileName = Paths.name(of: rel)
            HStack(spacing: 6) {
                Image(systemName: model.currentDisplay == .preview ? "eye" : "doc.text")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)

                Group {
                    if folder.isEmpty {
                        Text(fileName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    } else {
                        Text("\(Text("\(folder)/").font(.subheadline).foregroundStyle(.secondary))\(Text(fileName).font(.subheadline.weight(.semibold)).foregroundStyle(.primary))")
                    }
                }
                .lineLimit(1)
                .truncationMode(.head)
            }

        case .git(let repo, let section, let filterPath):
            HStack(spacing: 6) {
                Image(systemName: filterPath == nil ? "arrow.triangle.branch" : "clock.arrow.trianglehead.counterclockwise.rotate.90")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.tint)
                Text(model.currentAddressDisplayText)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                let _ = (repo, section)
            }

        case .diff:
            HStack(spacing: 6) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.orange)
                Text(model.currentAddressDisplayText)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private var idleAccessibilityText: String {
        model.currentAddressDisplayText.isEmpty ? "搜索或输入路径" : model.currentAddressDisplayText
    }

    @ViewBuilder
    private var addressContextMenu: some View {
        if let doc = model.currentDocument {
            Button("共享 / 导出", systemImage: "square.and.arrow.up") {
                model.activeSheet = .exportDoc(doc)
            }
            Button("拷贝路径", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = Paths.relative(doc)
                model.showToast("已拷贝路径：\(Paths.relative(doc))")
            }
            Button(
                model.isFavorite(doc) ? "取消收藏" : "加入收藏",
                systemImage: model.isFavorite(doc) ? "star.slash" : "star"
            ) {
                model.toggleFavorite(doc)
            }
            Divider()
        }

        // 切换标签页（照草图列出打开的标签页，按要求不做标签页分组）
        Menu("切换标签页", systemImage: "arrow.left.arrow.right") {
            ForEach(model.tabs) { tab in
                Button {
                    model.selectTab(tab.id)
                } label: {
                    if tab.id == model.selectedID {
                        Label(model.title(of: tab), systemImage: "checkmark")
                    } else {
                        Label(model.title(of: tab), systemImage: model.kind(of: tab).symbol)
                    }
                }
            }
        }

        Button("显示全部标签页", systemImage: "square.on.square") {
            withAnimation(.snappy(duration: 0.28)) {
                model.showsOverview = true
            }
        }

        Button("新建标签页", systemImage: "plus") {
            withAnimation(.snappy(duration: 0.22)) {
                model.newTab()
            }
        }

        Divider()

        Button("关闭所有标签页", systemImage: "trash", role: .destructive) {
            withAnimation(.snappy(duration: 0.22)) {
                model.closeAllTabs()
            }
        }
        Button("关闭标签页", systemImage: "xmark", role: .destructive) {
            withAnimation(.snappy(duration: 0.22)) {
                model.closeCurrentTab()
            }
        }
    }
}

// MARK: - 自动聚焦并全选的轻量输入框（保证键盘回车与中文输入法稳定）

private struct AutoSelectTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField(frame: .zero)
        field.delegate = context.coordinator
        field.font = .preferredFont(forTextStyle: .subheadline)
        field.adjustsFontForContentSizeCategory = true
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.returnKeyType = .go
        field.placeholder = placeholder
        field.text = text
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if field.placeholder != placeholder {
            field.placeholder = placeholder
        }
        // 避免打断中文输入法组字（markedTextRange != nil 时绝不覆写 text）
        if field.markedTextRange == nil && field.text != text {
            field.text = text
        }
        if !context.coordinator.didFocus && field.window != nil {
            context.coordinator.didFocus = true
            DispatchQueue.main.async {
                field.becomeFirstResponder()
                if !(field.text ?? "").isEmpty {
                    field.selectAll(nil)
                }
            }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: AutoSelectTextField
        var didFocus = false

        init(_ parent: AutoSelectTextField) {
            self.parent = parent
        }

        @objc func editingChanged(_ sender: UITextField) {
            let value = sender.text ?? ""
            if parent.text != value {
                parent.text = value
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.text = textField.text ?? ""
            parent.onSubmit()
            return false
        }
    }
}

// MARK: - 快速打开、路径直达与全局搜索/替换浮层

struct QuickOpenOverlay: View {
    let isRegularWidth: Bool
    @Environment(AppModel.self) private var model

    @State private var showsReplaceBar = false
    @State private var replacementText = ""

    private var rawQuery: String { model.addressQuery }
    private var isUneditedOriginal: Bool {
        !model.addressOriginal.isEmpty && rawQuery == model.addressOriginal
    }
    private var effectiveInput: String {
        isUneditedOriginal ? "" : rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var typedTextPrefix: Bool { effectiveInput.hasPrefix("%") }
    private var activeMode: QuickOpenMode { typedTextPrefix ? .text : model.quickOpenMode }
    private var searchNeedle: String {
        (typedTextPrefix ? String(effectiveInput.dropFirst()) : effectiveInput)
            .trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        let resolution: PathResolution = (!typedTextPrefix && !effectiveInput.isEmpty)
            ? model.resolvePath(effectiveInput)
            : .notFound
        let suggestedNew = (!typedTextPrefix && resolution == .notFound)
            ? model.suggestedNewDocumentPath(from: effectiveInput)
            : nil

        List {
            // 1. 路径精确直达（最高优先级，回车同样执行这一项）
            switch resolution {
            case .document(let path):
                Section("路径直达") {
                    Button {
                        model.endAddressEditing()
                        model.openDocument(path)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.right.doc.on.clipboard")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("打开文稿：\(Paths.name(of: path))")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(path)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                            Spacer()
                            Text("回车")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(.tint)
                        }
                    }
                    .buttonStyle(.plain)
                }

            case .folder(let folder):
                Section("路径直达") {
                    Button {
                        model.endAddressEditing()
                        model.revealInFileTree(folder, isRegularWidth: isRegularWidth)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("在文件树中定位：\(Paths.name(of: folder))")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(folder)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("回车")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(.tint)
                        }
                    }
                    .buttonStyle(.plain)
                }

            case .notFound:
                if let newPath = suggestedNew {
                    Section("路径不存在") {
                        Button {
                            model.endAddressEditing()
                            model.createDocumentAtFullPath(newPath)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("新建并打开「\(Paths.name(of: newPath))」")
                                        .font(.body.weight(.medium))
                                    Text(newPath)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "doc.badge.plus")
                                    .foregroundStyle(.tint)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 2. 模式切换（未输入关键词时展示模式与最近打开）
            if searchNeedle.isEmpty {
                Section("搜索模式") {
                    modeRow(
                        title: "转到文件或路径",
                        hint: "输入文件名或完整/相对路径",
                        symbol: "doc.text.magnifyingglass",
                        value: .files
                    )
                    modeRow(
                        title: "全局搜索正文",
                        hint: "外接键盘可加 % 前缀",
                        symbol: "text.magnifyingglass",
                        value: .text
                    )
                }

                if !model.recent.isEmpty {
                    Section("最近打开") {
                        ForEach(model.recent, id: \.self) { path in
                            DocumentRow(path: path) {
                                model.endAddressEditing()
                                model.openDocument(path)
                            }
                        }
                    }
                }
            } else if activeMode == .files {
                let matches = model.searchFiles(searchNeedle)
                Section("匹配文件（\(matches.count)）") {
                    if matches.isEmpty {
                        Text("没有匹配的文件，可输入完整路径如 MDMdE/docs/scope.md")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(matches, id: \.self) { path in
                            DocumentRow(path: path) {
                                model.endAddressEditing()
                                model.openDocument(path)
                            }
                        }
                    }
                }
            } else {
                // 全局搜索结果 + 顶部全局替换栏
                let hits = model.searchText(searchNeedle)
                Section {
                    HStack {
                        Text("找到 \(hits.count) 处匹配")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(showsReplaceBar ? "收起替换" : "全局替换") {
                            withAnimation(.snappy(duration: 0.2)) {
                                showsReplaceBar.toggle()
                            }
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    if showsReplaceBar {
                        HStack(spacing: 8) {
                            TextField("替换为…", text: $replacementText)
                                .textFieldStyle(.roundedBorder)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("全部替换") {
                                _ = model.replaceAllOccurrences(of: searchNeedle, with: replacementText)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(hits.isEmpty)
                        }
                    }
                }

                Section("正文匹配") {
                    if hits.isEmpty {
                        Text("全工作区没有找到「\(searchNeedle)」")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(hits) { hit in
                            Button {
                                model.endAddressEditing()
                                model.openDocument(hit.path)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(hit.line)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                    Text("\(hit.path) · 第 \(hit.lineNumber) 行")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private func modeRow(title: String, hint: String, symbol: String, value: QuickOpenMode) -> some View {
        Button {
            model.quickOpenMode = value
        } label: {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                    .opacity(activeMode == value ? 1 : 0)
            }
        }
        .foregroundStyle(.primary)
    }
}
