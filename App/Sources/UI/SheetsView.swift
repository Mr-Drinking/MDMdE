// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 辅助面板集合：大纲（标出当前位置，点按跳到对应行）、文稿统计、移动到文件夹；
// 「链接与引用」在 LinksSheet.swift。设置是标签页，在 SettingsPage.swift。
// 非文本文件用系统的全屏快速查看（DialogPresenter）。
// 共享与导出不再有中间页：菜单里的「共享…」直接弹系统共享表单（审计第五节）。

import MarkdownCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SheetRouter: View {
    let sheet: ActiveSheet
    /// 窄屏上统计、大纲、链接先拉到半屏，还看得见正文；iPad 上半屏高的表单贴在窗口底下，只露出一小截内容，
    /// 用系统居中的表单
    let startsAtHalfHeight: Bool
    @Environment(WindowModel.self) private var model

    var body: some View {
        switch sheet {
        case .outline(let path):
            OutlineSheet(documentPath: path).presentationDetents(startsAtHalfHeight ? [.medium, .large] : [.large])
        case .stats(let path):
            DocumentStatsSheet(documentPath: path).presentationDetents(startsAtHalfHeight ? [.medium, .large] : [.large])
        case .links(let path, let tab):
            LinksSheet(path: path, tabID: tab).presentationDetents(startsAtHalfHeight ? [.medium, .large] : [.large])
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
                folder == moving || PathIdentity.isStrictDescendant(folder, of: moving) || WorkspacePath.parent(of: moving) == folder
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

    private var externalFolders: [String] {
        candidateFolders.filter { folder in
            let root = WorkspacePath.workspace(of: folder)
            return model.store.workspace(named: root)?.section == .external
        }
    }

    private var canMoveToLocalRoot: Bool {
        !request.paths.contains { moving in
            !WorkspacePath.isICloudContainerPath(moving)
                && !WorkspacePath.isExternalScopePath(moving)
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

                if !externalFolders.isEmpty {
                    Section(WorkspaceSection.external.sectionTitle(localDeviceName: model.store.localDeviceName)) {
                        ForEach(externalFolders, id: \.self) { folder in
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

// MARK: - 文稿大纲面板（基于 MarkdownCore.OutlineScanner，点击精准跳到对应源码行）

/// 列表照文件面板：标题按级别套着，有下级的右边有系统的收起箭头，前面的图标是 H1 到 H6。
/// 和文件夹行不同，点标题是跳过去，只有点箭头才收起、展开。长按出菜单：在第几行，拷贝、删掉这一节，连不连下级各一项，写明有几行。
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
                Text(node.heading.title)
                    .font(node.heading.level == 1 ? .headline : .body)
                    .foregroundStyle(Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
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

/// 长按大纲里的一行。没有下级的不列「及其子章节」。用词照系统 App：「提醒事项」里是「删除提醒事项及其子任务」。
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
        Section("第\(node.heading.line + 1)行") {
            item("拷贝章节", "doc.on.doc", own) { copy(own) }
            if let all { item("拷贝章节及其子章节", "doc.on.doc", all) { copy(all) } }
        }
        if model.canDeleteFromOutline(ofDocument: documentPath) {
            Section {
                item("删除章节", "trash", own, role: .destructive) { delete(own, withSubsections: false) }
                if let all { item("删除章节及其子章节", "trash", all, role: .destructive) { delete(all, withSubsections: true) } }
            }
        }
    }

    private func item(
        _ title: String, _ symbol: String, _ lines: Range<Int>, role: ButtonRole? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(role: role, action: action) {
            Text(title)
            Text("\(lines.count)行")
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
