// 文稿页：编辑（支持系统查找与实时同步 Git 更改状态）、GFM 替身预览（点击相对链接在新标签页打开）、宽屏并排。

import SwiftUI

struct DocumentView: View {
    let tabID: UUID
    let path: String

    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showsFind = false

    private var display: DocDisplay {
        model.tabs.first(where: { $0.id == tabID })?.display ?? .edit
    }

    var body: some View {
        Group {
            switch display {
            case .edit:
                editorView
                    .transition(.opacity)
            case .preview:
                MarkdownPreviewView(text: model.texts[path] ?? "", documentPath: path)
                    .transition(.opacity)
            case .split:
                if sizeClass == .regular {
                    HStack(spacing: 0) {
                        editorView
                        Divider()
                        MarkdownPreviewView(text: model.texts[path] ?? "", documentPath: path)
                    }
                    .transition(.opacity)
                } else {
                    MarkdownPreviewView(text: model.texts[path] ?? "", documentPath: path)
                        .transition(.opacity)
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: display)
        .onChange(of: model.findRequestID) { _, _ in
            guard model.selectedID == tabID, display != .preview else { return }
            showsFind = true
        }
    }

    private var editorView: some View {
        TextEditor(text: Binding(
            get: { model.texts[path] ?? "" },
            set: { model.updateDocumentText(path: path, newText: $0) }
        ))
        .font(.body)
        .findNavigator(isPresented: $showsFind)
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .padding(.horizontal, sizeClass == .regular ? 28 : 14)
        .padding(.top, 8)
        .background(Color(.systemBackground).ignoresSafeArea())
    }
}

/// 预览替身（正式版由实验 02 的 WKWebView + markdown-it 承载）：点击相对链接在新标签页打开目标文稿。
struct MarkdownPreviewView: View {
    let text: String
    let documentPath: String
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            MarkdownBlocksView(text: text, documentPath: documentPath)
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity)
        }
        .background(Color(.systemBackground).ignoresSafeArea())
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

/// 轻量逐行 Markdown 渲染，同时复用于标签页总览缩略图。
struct MarkdownBlocksView: View {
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
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        switch block.kind {
        case .heading(let level):
            Text(block.text)
                .font(level == 1 ? .title.bold() : level == 2 ? .title2.bold() : .title3.bold())
                .padding(.top, level == 1 ? 0 : 6)
        case .bullet:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundStyle(.secondary)
                Text(block.text)
            }
        case .task(let done):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: done ? "checkmark.square.fill" : "square")
                    .foregroundStyle(done ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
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
