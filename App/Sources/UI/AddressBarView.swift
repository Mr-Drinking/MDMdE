// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 顶栏、液态玻璃地址/搜索胶囊与快速打开/路径直达/全局替换浮层（docs/safari-tabs.md）。

import MarkdownCore
import SwiftUI
import UIKit

struct MinimizedAddressPill: View {
    /// 胶囊上方的留白，算在点按区里
    var topPadding: CGFloat = 0
    let onRestore: () -> Void
    @Environment(WindowModel.self) private var model
    @ScaledMetric(relativeTo: .caption) private var capsuleHeight: CGFloat = 28

    var body: some View {
        Button(action: onRestore) {
            HStack(spacing: 5) {
                if let doc = model.currentDocument {
                    Image(systemName: model.currentDisplay == .preview ? "eye" : "doc.text")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(WorkspacePath.name(of: doc))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                } else {
                    Text("斟酌")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: capsuleHeight)
            .glassEffect(.regular.interactive(), in: Capsule())
            // 点按区至少 44pt 高，胶囊上方的留白也算在里面，顶栏只比原来（留白 + 胶囊 + 4pt）多出凑够 44pt 的那一点。
            // 不能把点按区伸到顶栏外面：出了顶栏的触摸直接交给下面的正文（iOS 27.2 模拟器实测）
            .padding(.top, topPadding)
            .padding(.bottom, 4)
            .frame(minHeight: 44, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("展开地址栏与工具栏")
    }
}

struct CompactTopBar: View {
    let usesSidebar: Bool
    @Environment(WindowModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            AddressCapsule(usesSidebar: usesSidebar)

            if model.isAddressEditing {
                Button { model.endAddressEditing() } label: {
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

struct WideTopBar: View {
    let usesSidebar: Bool
    let isRegularWidth: Bool
    let onToggleSidebar: () -> Void
    @Environment(WindowModel.self) private var model
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var barHeight: CGFloat {
        verticalSizeClass == .compact ? 40 : 44
    }

    var body: some View {
        let iconSize: CGFloat = verticalSizeClass == .compact ? 17 : 19

        HStack(spacing: verticalSizeClass == .compact ? 8 : 10) {
            if !model.isAddressEditing {
                Button(action: onToggleSidebar) {
                    Image(systemName: usesSidebar ? "sidebar.left" : "folder")
                        .font(.system(size: iconSize, weight: .medium))
                        .frame(width: barHeight, height: barHeight)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel(model.isSidebarShown(compactHeight: verticalSizeClass == .compact) ? "隐藏边栏" : "显示边栏")
                .transition(.opacity)

                NavHistoryCapsule(usesSidebar: usesSidebar, compactHeight: barHeight)
                    .transition(.opacity)

                if isRegularWidth { Spacer(minLength: 4) }
            }

            AddressCapsule(usesSidebar: usesSidebar, height: barHeight)
                .frame(maxWidth: model.isAddressEditing ? .infinity : 500)

            if model.isAddressEditing {
                Button { model.endAddressEditing() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: verticalSizeClass == .compact ? 15 : 17, weight: .semibold))
                        .frame(width: barHeight, height: barHeight)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel("取消")
                .transition(.opacity)
            } else {
                if isRegularWidth { Spacer(minLength: 4) }
                WideTrailingToolsCapsule(
                    // 宽顶栏只在用边栏的布局里出现，并排的条件和边栏一样
                    allowsSplit: usesSidebar,
                    compactHeight: barHeight
                )
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .animation(.easeInOut(duration: 0.22), value: model.isAddressEditing)
    }
}

private struct AddressCapsule: View {
    let usesSidebar: Bool
    var height: CGFloat = 44
    @Environment(WindowModel.self) private var model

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
                        placeholder: model.quickOpenMode == .text ? "在全部文稿中查找" : "搜索文件或输入路径",
                        onSubmit: {
                            _ = model.submitAddress(model.addressQuery, usesSidebar: usesSidebar)
                        },
                        onEscape: {
                            model.endAddressEditing()
                        }
                    )
                    .frame(maxWidth: .infinity, minHeight: 38)

                    if !model.addressQuery.isEmpty {
                        Button { model.addressQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 17))
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除文本")
                    }
                }
                .padding(.horizontal, 14)
                .transition(.opacity)
            } else {
                ZStack {
                    Capsule().fill(Color.primary.opacity(0.001))
                    idleAddressLabel.padding(.horizontal, 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Capsule())
                .contentShape(.contextMenuPreview, Capsule())
                .onTapGesture { model.beginAddressEditing() }
                .contextMenu { addressContextMenu }
                // 图标和文字合成一个元素，VoiceOver 不再读两遍（审计第十节第 6 部分）
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(model.currentAddressDisplayText.isEmpty ? "搜索或输入路径" : model.currentAddressDisplayText)
                .accessibilityAction { model.beginAddressEditing() }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .glassEffect(.regular.interactive(), in: Capsule())
    }

    @ViewBuilder
    private var idleAddressLabel: some View {
        switch model.currentPage {
        case .startPage:
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                Text("搜索或输入路径")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        case .document(let path):
            let rel = WorkspacePath.relative(path)
            let folder = WorkspacePath.parent(of: rel)
            let fileName = WorkspacePath.name(of: rel)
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
        }
    }

    @ViewBuilder
    private var addressContextMenu: some View {
        if let doc = model.currentDocument {
            Section {
                Button("文稿统计", systemImage: "chart.bar.doc.horizontal") {
                    model.activeSheet = .stats(doc)
                }
                DocumentShareMenuItems(path: doc)
                Button("拷贝路径", systemImage: "link") {
                    UIPasteboard.general.string = WorkspacePath.relative(doc)
                }
                Button(
                    model.isFavorite(doc) ? "从个人收藏中移除" : "添加到个人收藏",
                    systemImage: model.isFavorite(doc) ? "star.slash" : "star"
                ) {
                    model.toggleFavorite(doc)
                }
            }
        }

        if model.tabs.count > 1 {
            Menu("切换标签页", systemImage: "arrow.left.arrow.right") {
                ForEach(model.tabs) { tab in
                    Button { model.selectTab(tab.id) } label: {
                        if tab.id == model.selectedID {
                            Label(model.title(of: tab), systemImage: "checkmark")
                        } else {
                            Label(model.title(of: tab), systemImage: model.kind(of: tab).symbol)
                        }
                    }
                }
            }
        }

        Button("显示标签页概览", systemImage: "square.on.square") {
            model.openTabOverview()
        }
        Button("新建标签页", systemImage: "plus") {
            withAnimation(.snappy(duration: 0.22)) { model.newTab() }
        }

        if model.tabs.count > 1 || model.currentPage != .startPage {
            Divider()
            Button("关闭标签页", systemImage: "xmark", role: .destructive) {
                withAnimation(.snappy(duration: 0.22)) { model.closeCurrentTab() }
            }
            if model.tabs.count > 1 {
                Button("关闭所有标签页", systemImage: "xmark.square", role: .destructive) {
                    withAnimation(.snappy(duration: 0.22)) { model.closeAllTabs() }
                }
            }
        }
    }
}

// MARK: - 自动聚焦并全选的轻量输入框（不打断中文输入法组字）

private struct AutoSelectTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void
    var onEscape: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> EscapableTextField {
        let field = EscapableTextField(frame: .zero)
        field.onEscape = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onEscape()
        }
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

    func updateUIView(_ field: EscapableTextField, context: Context) {
        context.coordinator.parent = self
        if field.placeholder != placeholder { field.placeholder = placeholder }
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

        init(_ parent: AutoSelectTextField) { self.parent = parent }

        @objc func editingChanged(_ sender: UITextField) {
            let value = sender.text ?? ""
            if parent.text != value { parent.text = value }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.text = textField.text ?? ""
            parent.onSubmit()
            return false
        }
    }
}

/// 外接键盘按 Esc 退出地址栏（审计第十节第 7 部分）。
final class EscapableTextField: UITextField {
    var onEscape: (() -> Void)?

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.key?.keyCode == .keyboardEscape }) {
            onEscape?()
            return
        }
        super.pressesBegan(presses, with: event)
    }
}

// MARK: - 快速打开、路径直达与全局搜索替换浮层

struct QuickOpenOverlay: View {
    let usesSidebar: Bool
    /// 键盘高度：结果列表底部留出这么多，横屏时不被键盘整块挡住（审计第四节 P1）。
    var bottomKeyboardInset: CGFloat = 0
    @Environment(WindowModel.self) private var model

    @State private var showsReplaceBar = false
    @State private var replacementText = ""

    private var rawQuery: String { model.addressQuery }
    private var isUneditedOriginal: Bool { !model.addressOriginal.isEmpty && rawQuery == model.addressOriginal }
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
            switch resolution {
            case .document(let path):
                Section("路径直达") {
                    Button {
                        model.endAddressEditing()
                        model.openFile(path)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.right.doc.on.clipboard")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("打开文稿：\(WorkspacePath.name(of: path))")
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
                        model.revealInFileTree(folder, usesSidebar: usesSidebar)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "folder.fill").foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("在文件树中定位：\(WorkspacePath.name(of: folder))")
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
                                    Text("新建并打开“\(WorkspacePath.name(of: newPath))”")
                                        .font(.body.weight(.medium))
                                    Text(newPath)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "doc.badge.plus").foregroundStyle(.tint)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if searchNeedle.isEmpty {
                Section {
                    Picker("搜索范围", selection: Binding(
                        get: { model.quickOpenMode },
                        set: { model.quickOpenMode = $0 }
                    )) {
                        Text("文件名或路径").tag(QuickOpenMode.files)
                        Text("全部正文").tag(QuickOpenMode.text)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }

                if !model.recent.isEmpty {
                    Section("最近打开") {
                        ForEach(model.recent, id: \.self) { path in
                            DocumentRow(path: path) {
                                model.endAddressEditing()
                                model.openFile(path)
                            }
                        }
                    }
                }
            } else if activeMode == .files {
                let matches = model.searchFiles(searchNeedle)
                Section("匹配文件（\(matches.count)）") {
                    if matches.isEmpty {
                        Text("没有匹配的文件")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(matches, id: \.self) { path in
                            DocumentRow(path: path) {
                                model.endAddressEditing()
                                model.openFile(path)
                            }
                        }
                    }
                }
            } else {
                let hits = model.searchHits
                Section {
                    HStack {
                        if model.isSearchingText {
                            ProgressView()
                            Text("正在查找…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(hits.count >= 200 ? "找到200处以上" : "找到\(hits.count)处")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(showsReplaceBar ? "完成" : "替换…") {
                            if showsReplaceBar { model.cancelGlobalReplacePreparation() }
                            withAnimation(.snappy(duration: 0.2)) { showsReplaceBar.toggle() }
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    if showsReplaceBar {
                        HStack(spacing: 8) {
                            TextField("替换为", text: $replacementText)
                                .textFieldStyle(.roundedBorder)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .disabled(model.isPreparingGlobalReplace)
                            // 先统计受影响的文稿和处数，确认后才替换（审计第十节第 3 部分）
                            Button("全部替换…") {
                                model.prepareGlobalReplace(needle: searchNeedle, replacement: replacementText)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(hits.isEmpty || model.isSearchingText || model.isPreparingGlobalReplace)
                        }
                        if model.isPreparingGlobalReplace {
                            ProgressView("正在统计替换范围…")
                        }
                    }
                }

                Section("正文") {
                    if hits.isEmpty && !model.isSearchingText {
                        Text("没有找到“\(searchNeedle)”")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(hits) { hit in
                            Button {
                                model.endAddressEditing()
                                model.openFile(hit.path)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(hit.line)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                    Text("\(hit.path) · 第\(hit.lineNumber)行")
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
        // 顶部安全区已经包含地址栏（safeAreaBar），不再额外加一层留白，结果紧贴搜索框（审计第四节 P1）
        .contentMargins(.top, 4, for: .scrollContent)
        .contentMargins(.bottom, bottomKeyboardInset + 12, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .task(id: activeMode == .text ? searchNeedle : "") {
            // 正文搜索：防抖、后台读盘、新输入取消旧任务（AppModel.updateTextSearchQuery）
            if activeMode == .text {
                model.updateTextSearchQuery(searchNeedle)
            } else {
                model.cancelGlobalReplacePreparation()
            }
        }
    }
}
