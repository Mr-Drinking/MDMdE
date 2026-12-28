// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 「链接与引用」面板：一篇里断了的链接，和引用它的文稿（ADR-004「界面」）。轻点一行就跳过去。
// 从「更多」和文件列表的长按菜单打开的是同一个。图片、附件和别的纯文本里没有链接可查，只有后一节。

import MarkdownCore
import SwiftUI

struct LinksSheet: View {
    let path: WorkspacePath
    /// 在哪一页上打开的。从文件列表里打开的为空：那时当前页就算也叫这个名字，也可能是和原件断开的旧页，不看它
    let tabID: UUID?
    @Environment(WindowModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var panel = LinksPanel()

    var body: some View {
        // 和原件断开的、冻结的旧页：它的位置上现在也许是别的东西，两节都不看
        let page = model.tabs.first { $0.id == tabID }.flatMap(model.existingSession(for:))
        let isOldPage = page.map { $0.isDetached || $0.isFrozen } ?? false

        NavigationStack {
            List {
                if !isOldPage {
                    if checksLinks { brokenLinks }
                    if !showsNothing { referencingDocuments }
                }
            }
            .overlay {
                if isOldPage {
                    ContentUnavailableView("无法检查链接", systemImage: "link", description: Text("原文件不可用。"))
                } else if showsNothing {
                    let none = canSearch ? ["没有文稿引用“\(path.name)”。"] : []
                    ContentUnavailableView(
                        canSearch ? "没有引用" : "无法查找引用", systemImage: "doc.text.magnifyingglass",
                        description: Text((none + notSearched).joined(separator: "\n"))
                    )
                }
            }
            .navigationTitle("链接与引用")
            .navigationSubtitle(path.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                }
            }
        }
        .task(id: path) { if checksLinks { await panel.checkLinks(in: path, tab: tabID, window: model) } }
        .task(id: path) { await panel.findReferences(to: path, in: model.shared) }
    }

    // MARK: - 断链

    /// 预览里点得动的才算链接，不能预览的没有。
    private var checksLinks: Bool { path.isMarkdown }

    private var brokenLinks: some View {
        Section {
            switch panel.check {
            case .running:
                waiting("正在检查…")
            case .unavailable:
                note(model.store.isCloudOnlyFile(path) ? "尚未下载，无法检查" : "无法检查")
            case .done(let report):
                if report.broken.isEmpty { note("没有断链") }
                ForEach(Array(report.broken.enumerated()), id: \.offset) { _, item in
                    row(item.source, item.explanation(in: model.store.shown(path)), line: item.link.line) {
                        if tabID == nil { model.openLink(item, inDocument: path) } else { model.jumpToLink(item, inDocument: path) }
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
        let names = Dictionary(grouping: Set(links.map(\.path)), by: \.name)
        return Section {
            ForEach(Array(links.enumerated()), id: \.offset) { _, item in
                let name = item.path.name
                // 有几篇同名时写全路径，分得清是哪一篇
                row(item.excerpt, names[name]?.count == 1 ? name : model.store.shown(item.path).address, line: item.link.line) {
                    model.openFile(item.path, atOneBasedLine: item.link.line + 1)
                }
            }
            if panel.isSearching {
                // 盘一直不回应时会等很久，说清楚在等什么
                waiting(stage == .waiting ? "正在读取文件列表…" : "正在查找…")
            } else if links.isEmpty {
                note(canSearch ? "没有引用" : "无法查找")
            }
        } header: {
            Text("引用此文件的文稿")
        } footer: {
            if !panel.isSearching, !notSearched.isEmpty { Text(notSearched.joined(separator: "\n")) }
        }
    }

    /// 只有引用这一节、又一处都没有：整页说明，不留一个空的节。
    private var showsNothing: Bool { !checksLinks && !panel.isSearching && panel.references.links.isEmpty }

    private var stage: DataStage { model.store.stage(of: model.store.indexPart(of: path)) }

    /// 看得到那里有哪些文稿。看不到时没有找到，不能说没有。
    private var canSearch: Bool { stage == .complete || stage == .incomplete }

    /// 哪些没查到，各一句。写全的路径从哪一处都指得过来，别处看不到的也要说。
    private var notSearched: [String] {
        let unlisted = canSearch || stage == .waiting ? SearchGap.unlisted(in: model.store) : ["暂时无法访问这个位置，没有查找。"]
        return [SearchGap.unread(panel.references.unread)].compactMap(\.self) + unlisted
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
    func explanation(in documentPath: ShownPath) -> String {
        // 指着设置的没有路径
        let path: ShownPath?, name: String
        switch target {
        case .path(let target): (path, name) = (target, target.name)
        case .setting(let setting): (path, name) = (nil, setting)
        }
        switch reason {
        case .noFile:
            // 云端来齐没有，App 无从知道，口径同 `WindowModel.missingMessage(for:)`
            return path?.scope == .iCloud ? "找不到“\(name)”，可能尚未从iCloud同步" : "找不到“\(name)”"
        case .wrongCase(let actual): return "大小写不一致，应为“\(ShownPath.correctedPart(of: path ?? actual, as: actual))”"
        case .misspelled(let correct): return "链接写法有误，应为“\(LinkAddress.readable(correct))”"
        case .noSetting: return "设置里没有“\(name)”"
        case .ambiguousSetting(let titles): return "有\(titles.count)个同名的文件夹，应写成\(titles.map { "“\($0)”" }.joined(separator: "或"))"
        case .fullAddressInMedia: return "图片、音频和视频只能用所在根文件夹里的，应写相对路径"
        case .noAnchor(let id):
            return path == documentPath ? "此文件里没有标题“\(id)”" : "“\(name)”里没有标题“\(id)”"
        }
    }
}
