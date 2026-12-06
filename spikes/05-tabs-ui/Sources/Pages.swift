// 标签页里的两种页面：首页（文件树）和文稿页。页面只管内容，栏上的按钮在 Chrome.swift。

import SwiftUI

/// 首页就是文件树：只有一页，没有多层级，文件夹同「文件」App 那样就地展开，展开状态记在 AppModel.expanded 里。
struct HomePage: View {
    var body: some View {
        FileTree()
            .navigationTitle("文件")
            .pageChrome(.home)
    }
}

/// 文件树。按工作区分节（本机、iCloud、各个 Git 仓库），首页、iPhone 横屏时的文件树面板都用它；
/// iPad 侧边栏用同一套行（TreeRows），展开状态也共用。
struct FileTree: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollViewReader { proxy in
            List {
                // 整节可以收起，用系统列表自带的可收起分节（iOS 17 起）；收起状态要记住，和 iPad 侧边栏共用。
                ForEach(model.workspaces) { workspace in
                    Section(isExpanded: Binding(
                        get: { model.isWorkspaceExpanded(workspace.name) },
                        set: { model.setWorkspaceExpanded(workspace.name, $0) }
                    )) {
                        TreeRows(paths: model.children(of: workspace.name))
                    } header: {
                        HStack {
                            Text(workspace.name)
                            Spacer()
                            Text(workspace.kind).foregroundStyle(.secondary)
                        }
                        .id(workspace.name)
                    }
                }
            }
            // 用侧边栏样式：可收起分节的折叠箭头和点节标题收起，系统只在这种样式里给（insetGrouped 下点了没反应，模拟器上试过）。
            .listStyle(.sidebar)
            .onChange(of: model.revealTarget, initial: true) { _, target in
                guard let target else { return }
                // 等展开的行排好再滚。
                DispatchQueue.main.async {
                    withAnimation { proxy.scrollTo(target, anchor: .center) }
                    model.revealTarget = nil
                }
            }
        }
    }
}

/// 一层文件夹里的行。文件夹用系统的 DisclosureGroup 就地展开，里面再套一层 TreeRows。
struct TreeRows: View {
    let paths: [String]
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(paths, id: \.self) { path in
            if model.isFolder(path) {
                DisclosureGroup(isExpanded: Binding(
                    get: { model.expanded.contains(path) },
                    set: { model.setExpanded(path, $0) }
                )) {
                    TreeRows(paths: model.children(of: path))
                } label: {
                    FolderLabel(path: path)
                }
                .id(path)
                .contextMenu {
                    Button("在这里新建文稿", systemImage: "square.and.pencil") { model.createDocument(in: path) }
                    Button("在这里新建文件夹", systemImage: "folder.badge.plus") { model.createFolder(in: path) }
                }
            } else {
                FileRow(path: path)
                    .id(path)
            }
        }
    }
}

struct FolderLabel: View {
    let path: String
    @Environment(AppModel.self) private var model

    var body: some View {
        Label {
            HStack {
                Text(Paths.name(of: path))
                Spacer()
                Text("\(model.children(of: path).count)").foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "folder").foregroundStyle(.tint)
        }
    }
}

/// 一篇文稿的一行，照 VS Code 快速打开的排法：文档名在前，所在文件夹变淡跟在后面。
/// 快速打开的结果、iPad 空白页的最近打开都用它。
struct DocumentRow: View {
    let path: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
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
}

struct FileRow: View {
    let path: String
    @Environment(AppModel.self) private var model

    var body: some View {
        let isCurrent = model.currentDocument == path
        Button {
            model.open(path)
        } label: {
            Label(Paths.name(of: path), systemImage: "doc.text")
        }
        .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .fontWeight(isCurrent ? .semibold : .regular)
        .contextMenu {
            Button("在新标签页中打开", systemImage: "plus.square.on.square") { model.openInNewTab(path) }
        }
    }
}

struct DocumentPage: View {
    let path: String
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showsFind = false

    var body: some View {
        Group {
            switch model.currentDisplay {
            case .edit:
                editor
            case .preview:
                MarkdownPreview(text: model.texts[path] ?? "", documentPath: path)
            case .split:
                if sizeClass == .regular {
                    HStack(spacing: 0) {
                        editor
                        Divider()
                        MarkdownPreview(text: model.texts[path] ?? "", documentPath: path)
                    }
                } else {
                    MarkdownPreview(text: model.texts[path] ?? "", documentPath: path)
                }
            }
        }
        .navigationTitle(Paths.name(of: path))
        .pageChrome(.document(path), showsFind: $showsFind)
    }

    private var editor: some View {
        TextEditor(text: Binding(
            get: { model.texts[path] ?? "" },
            set: { model.texts[path] = $0 }
        ))
        .findNavigator(isPresented: $showsFind)
        .scrollContentBackground(.hidden)
        .padding(.horizontal, 12)
    }
}

/// 预览的替身，可以滚动；点链接在新标签页里打开。
/// 真正的预览是实验 02 的网页；这里只为试「预览按钮」和「链接开新标签页」。
struct MarkdownPreview: View {
    let text: String
    let documentPath: String
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            MarkdownBlocks(text: text, documentPath: documentPath)
                .frame(maxWidth: 680, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
        }
        .environment(\.openURL, OpenURLAction { url in
            let prefix = "mdmde-doc:"
            guard url.absoluteString.hasPrefix(prefix),
                  let target = String(url.absoluteString.dropFirst(prefix.count)).removingPercentEncoding
            else { return .systemAction }
            model.openLink(target)
            return .handled
        })
    }
}

/// 逐行认标题、列表、任务、引用，行内交给 AttributedString。标签页总览的缩略图也用它。
struct MarkdownBlocks: View {
    let text: String
    let documentPath: String

    private enum Kind {
        case heading(Int), bullet, task(Bool), quote, paragraph
    }

    private struct Block {
        let kind: Kind
        let text: AttributedString
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
    }

    @ViewBuilder
    private func view(for block: Block) -> some View {
        switch block.kind {
        case .heading(let level):
            Text(block.text)
                .font(level == 1 ? .title.bold() : level == 2 ? .title2.bold() : .title3.bold())
                .padding(.top, level == 1 ? 0 : 6)
        case .bullet:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•")
                Text(block.text)
            }
        case .task(let done):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: done ? "checkmark.square" : "square")
                Text(block.text)
            }
        case .quote:
            Text(block.text)
                .foregroundStyle(.secondary)
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.quaternary).frame(width: 3)
                }
        case .paragraph:
            Text(block.text)
        }
    }

    private var blocks: [Block] {
        text.split(separator: "\n").map { raw in
            let line = String(raw)
            for level in (1...3).reversed() where line.hasPrefix(String(repeating: "#", count: level) + " ") {
                return Block(kind: .heading(level), text: inline(String(line.dropFirst(level + 1))))
            }
            if line.hasPrefix("- [x] ") { return Block(kind: .task(true), text: inline(String(line.dropFirst(6)))) }
            if line.hasPrefix("- [ ] ") { return Block(kind: .task(false), text: inline(String(line.dropFirst(6)))) }
            if line.hasPrefix("- ") || line.hasPrefix("* ") { return Block(kind: .bullet, text: inline(String(line.dropFirst(2)))) }
            if line.hasPrefix("> ") { return Block(kind: .quote, text: inline(String(line.dropFirst(2)))) }
            return Block(kind: .paragraph, text: inline(line))
        }
    }

    /// 相对链接改写成 mdmde-doc: 开头的地址，点了由 openURL 接住，在新标签页里打开。
    private func inline(_ source: String) -> AttributedString {
        let pattern = try! Regex(#"\]\(([^)\s]+)\)"#)
        let rewritten = source.replacing(pattern) { match -> String in
            let target = match.output[1].substring.map(String.init) ?? ""
            guard !target.contains("://"),
                  let resolved = Paths.resolve(target, from: documentPath),
                  let encoded = resolved.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
            else { return "](\(target))" }
            return "](mdmde-doc:\(encoded))"
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: rewritten, options: options)) ?? AttributedString(source)
    }
}
