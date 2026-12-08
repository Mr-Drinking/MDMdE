// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 顶栏、液态玻璃地址/搜索胶囊与快速打开/路径直达/全局替换浮层（docs/safari-tabs.md）。

import MarkdownCore
import SwiftUI
import UIKit

struct MinimizedAddressPill: View {
    let onRestore: () -> Void
    @Environment(AppModel.self) private var model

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
            .frame(height: 28)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Capsule())
        .accessibilityLabel("展开地址栏与工具栏")
    }
}

struct CompactTopBar: View {
    let isRegularWidth: Bool
    let onOpenFileTree: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            if !model.isAddressEditing {
                Button(action: onOpenFileTree) {
                    Image(systemName: isRegularWidth ? "sidebar.left" : "folder")
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel(isRegularWidth ? "切换侧边栏" : "显示文件树")
                .transition(.opacity)
            }

            AddressCapsule(isRegularWidth: isRegularWidth)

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
    let isRegularWidth: Bool
    let overviewZoomNS: Namespace.ID
    let onToggleSidebar: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var barHeight: CGFloat {
        verticalSizeClass == .compact ? 40 : 44
    }

    var body: some View {
        let iconSize: CGFloat = verticalSizeClass == .compact ? 17 : 19

        HStack(spacing: verticalSizeClass == .compact ? 8 : 10) {
            if !model.isAddressEditing {
                Button(action: onToggleSidebar) {
                    Image(systemName: isRegularWidth ? "sidebar.left" : "folder")
                        .font(.system(size: iconSize, weight: .medium))
                        .frame(width: barHeight, height: barHeight)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel(isRegularWidth ? "切换侧边栏" : "显示文件树")
                .transition(.opacity)

                NavHistoryCapsule(isRegularWidth: isRegularWidth, compactHeight: barHeight)
                    .transition(.opacity)

                if isRegularWidth { Spacer(minLength: 4) }
            }

            AddressCapsule(isRegularWidth: isRegularWidth, height: barHeight)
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
                    isRegularWidth: isRegularWidth,
                    overviewZoomNS: overviewZoomNS,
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
    let isRegularWidth: Bool
    var height: CGFloat = 44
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
                        placeholder: model.quickOpenMode == .text ? "全局搜索正文…" : "搜索文件或输入路径",
                        onSubmit: {
                            _ = model.submitAddress(model.addressQuery, isRegularWidth: isRegularWidth)
                        }
                    )
                    .frame(maxWidth: .infinity, minHeight: 38)

                    if !model.addressQuery.isEmpty {
                        Button { model.addressQuery = "" } label: {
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
                    Capsule().fill(Color.primary.opacity(0.001))
                    idleAddressLabel.padding(.horizontal, 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Capsule())
                .contentShape(.contextMenuPreview, Capsule())
                .onTapGesture { model.beginAddressEditing() }
                .contextMenu { addressContextMenu }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(model.currentAddressDisplayText.isEmpty ? "搜索或输入路径" : model.currentAddressDisplayText)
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
            Button("文稿统计", systemImage: "chart.bar.doc.horizontal") {
                model.activeSheet = .stats(doc)
            }
            Button("共享/导出", systemImage: "square.and.arrow.up") {
                model.activeSheet = .exportDoc(doc)
            }
            Button("拷贝路径", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = WorkspacePath.relative(doc)
                model.showToast("已拷贝路径：\(WorkspacePath.relative(doc))")
            }
            Button(
                model.isFavorite(doc) ? "取消收藏" : "加入收藏",
                systemImage: model.isFavorite(doc) ? "star.slash" : "star"
            ) {
                model.toggleFavorite(doc)
            }
            Divider()
        }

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

        Button("显示全部标签页", systemImage: "square.on.square") {
            model.openTabOverview()
        }
        Button("新建标签页", systemImage: "plus") {
            withAnimation(.snappy(duration: 0.22)) { model.newTab() }
        }

        Divider()

        Button("关闭所有标签页", systemImage: "trash", role: .destructive) {
            withAnimation(.snappy(duration: 0.22)) { model.closeAllTabs() }
        }
        Button("关闭标签页", systemImage: "xmark", role: .destructive) {
            withAnimation(.snappy(duration: 0.22)) { model.closeCurrentTab() }
        }
    }
}

// MARK: - 自动聚焦并全选的轻量输入框（不打断中文输入法组字）

private struct AutoSelectTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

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

// MARK: - 快速打开、路径直达与全局搜索替换浮层

struct QuickOpenOverlay: View {
    let isRegularWidth: Bool
    var topChromeInset: CGFloat = 56
    @Environment(AppModel.self) private var model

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
                        model.revealInFileTree(folder, isRegularWidth: isRegularWidth)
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
                Section("搜索模式") {
                    modeRow(title: "转到文件或路径", hint: "输入文件名或完整/相对路径", symbol: "doc.text.magnifyingglass", value: .files)
                    modeRow(title: "全局搜索正文", hint: "外接键盘可加%前缀", symbol: "text.magnifyingglass", value: .text)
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
                let hits = model.searchText(searchNeedle)
                Section {
                    HStack {
                        Text("找到\(hits.count)处匹配")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(showsReplaceBar ? "收起替换" : "全局替换") {
                            withAnimation(.snappy(duration: 0.2)) { showsReplaceBar.toggle() }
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
                        Text("全工作区没有找到“\(searchNeedle)”")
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
        .contentMargins(.top, topChromeInset, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private func modeRow(title: String, hint: String, symbol: String, value: QuickOpenMode) -> some View {
        Button { model.quickOpenMode = value } label: {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                Text(hint).font(.caption).foregroundStyle(.secondary)
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
                    .opacity(activeMode == value ? 1 : 0)
            }
        }
        .foregroundStyle(.primary)
    }
}
