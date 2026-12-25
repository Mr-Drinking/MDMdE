// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 「链接」面板：这一篇里断了的链接，和引用这一篇的文稿（ADR-004「界面」）。轻点一行就跳过去。
// 在文件列表里长按一个文件选「查找引用」，打开的也是它，只有后一节。

import MarkdownCore
import SwiftUI

struct LinksSheet: View {
    let path: String
    /// 从文件列表查的：不看这个文件里面写了什么，只找谁引用了它。
    var onlyReferences = false
    @Environment(WindowModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var panel = LinksPanel()

    var body: some View {
        // 和原件断开的、冻结的旧页：它的位置上现在也许是别的东西，两节都不看
        let page = onlyReferences ? nil : model.existingSession(for: model.currentTab)
        let isOldPage = page.map { $0.isDetached || $0.isFrozen } ?? false

        NavigationStack {
            List {
                if !isOldPage {
                    if !onlyReferences { brokenLinks }
                    if !showsNothing { referencingDocuments }
                }
            }
            .overlay {
                if isOldPage {
                    ContentUnavailableView("无法检查链接", systemImage: "link", description: Text("原文件不可用。"))
                } else if showsNothing {
                    let none = canSearch ? ["没有文稿引用“\(WorkspacePath.name(of: path))”。"] : []
                    ContentUnavailableView(
                        canSearch ? "没有引用" : "无法查找引用", systemImage: "doc.text.magnifyingglass",
                        description: Text((none + notSearched).joined(separator: "\n"))
                    )
                }
            }
            .navigationTitle(onlyReferences ? "引用" : "链接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                }
            }
        }
        .task(id: path) { if !onlyReferences { await panel.checkLinks(in: path, window: model) } }
        .task(id: path) { await panel.findReferences(to: path, in: model.shared) }
    }

    // MARK: - 断链

    private var brokenLinks: some View {
        Section {
            switch panel.check {
            case .running:
                waiting("正在检查…")
            case .unavailable:
                note("无法检查")
            case .done(let report):
                if report.broken.isEmpty { note("没有断链") }
                ForEach(Array(report.broken.enumerated()), id: \.offset) { _, item in
                    row(item.source, item.explanation(in: path), line: item.link.line) {
                        model.jumpToLink(item, inDocument: path)
                    }
                }
            }
        } header: {
            Text("断链")
        } footer: {
            if case .done(let report) = panel.check, report.unchecked > 0 {
                Text("另有\(report.unchecked)处指向尚未下载或无法访问的文件，没有检查。")
            }
        }
    }

    // MARK: - 引用

    private var referencingDocuments: some View {
        let links = panel.references.links
        let names = Dictionary(grouping: Set(links.map(\.path)), by: WorkspacePath.name(of:))
        return Section {
            ForEach(Array(links.enumerated()), id: \.offset) { _, item in
                let name = WorkspacePath.name(of: item.path)
                // 有几篇同名时写全路径，分得清是哪一篇
                row(item.excerpt, names[name]?.count == 1 ? name : model.displayPath(of: item.path), line: item.link.line) {
                    model.openFile(item.path, atOneBasedLine: item.link.line + 1)
                }
            }
            if panel.isSearching {
                // 盘一直不回应时会等很久，说清楚在等什么
                waiting(stage == .waiting ? "正在读取文件列表…" : "正在查找…")
            } else if links.isEmpty {
                note(canSearch ? "没有文稿引用这一篇" : "无法查找")
            }
        } header: {
            Text(onlyReferences ? "引用“\(WorkspacePath.name(of: path))”的文稿" : "引用这一篇的文稿")
        } footer: {
            if !panel.isSearching, !notSearched.isEmpty { Text(notSearched.joined(separator: "\n")) }
        }
    }

    /// 只查引用、又一处都没有：整页说明，不留一个空的节。
    private var showsNothing: Bool { onlyReferences && !panel.isSearching && panel.references.links.isEmpty }

    private var stage: DataStage { model.store.stage(of: model.store.indexPart(of: path)) }

    /// 看得到那里有哪些文稿。看不到时没有找到，不能说没有。
    private var canSearch: Bool { stage == .complete || stage == .incomplete }

    /// 哪些没查到，各一句。
    private var notSearched: [String] {
        let unread = panel.references.unread > 0 ? "有\(panel.references.unread)篇尚未下载或无法读取，没有查找。" : nil
        let unlisted: String? = switch stage {
        case .complete, .waiting: nil
        case .incomplete: "有的文件夹无法读取，里面的文稿没有查找。"
        case .unavailable, .absent: "暂时无法访问这个位置，没有查找。"
        }
        return [unread, unlisted].compactMap(\.self)
    }

    // MARK: - 各行

    private func row(_ title: String, _ detail: String, line: Int, jump: @escaping () -> Void) -> some View {
        Button {
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { jump() }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(2)
                Spacer()
                Text("第\(line + 1)行")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }

    private func waiting(_ text: String) -> some View {
        HStack {
            ProgressView()
            note(text)
        }
    }
}

extension LinkCheck.BrokenLink {
    /// 面板上写的原因。`documentPath`：写着这个链接的文稿。
    func explanation(in documentPath: String) -> String {
        let name = WorkspacePath.name(of: target)
        switch reason {
        case .noFile:
            // 云端来齐没有，App 无从知道，口径同 `WindowModel.missingMessage(for:)`
            return WorkspacePath.isICloudContainerPath(target) ? "找不到“\(name)”，可能尚未从iCloud同步" : "找不到“\(name)”"
        case .wrongCase(let actual):
            // 从写错的那一级起写全：也许错的是上面的文件夹
            let written = target.split(separator: "/"), found = actual.split(separator: "/")
            let start = zip(written, found).prefix { $0 == $1 }.count
            let expected = found.dropFirst(min(start, found.count - 1)).joined(separator: "/")
            return "大小写不一致，应为“\(WorkspacePath.stripScopePrefix(expected))”"
        case .noAnchor(let id):
            return target == documentPath ? "这一篇里没有标题“\(id)”" : "“\(name)”里没有标题“\(id)”"
        }
    }
}
