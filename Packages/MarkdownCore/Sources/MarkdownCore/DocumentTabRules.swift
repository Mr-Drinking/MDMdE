// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 一个窗口里，同一篇文稿开着几个标签页时去哪一个：从文件列表、链接、搜索打开它，开、关预览（docs/safari-tabs.md「核心模型」）。
/// 编辑、在原位看预览、并排，是同一个标签页的三种样子，来回换不多出标签页；只有选了「在新标签页预览」才另开一个，已经开着就切过去。
/// 这里只算去哪里，切换、新开、关闭由 `WindowModel` 做。
///
/// 传进来的 `tabs` 是显示着同一份文稿的标签页，按标签条的顺序。同一个路径上可能开着两份（原件在别处换过，旧页还留着原来的字），
/// 调用方先分开。`allowsSplit`：此刻放不放得下左右并排。
public enum DocumentTabRules {
    /// 打开这篇文稿、看到 `display` 的样子，切到哪个标签页。返回的那一页还不是这个样子的（`shows`），由调用方改它的 `display`；
    /// 没有合适的返回 nil，由调用方另开。
    ///
    /// 已经是那个样子的优先，先是当前页，再是文稿页。要编辑时，看得到编辑区就算。都不是就在文稿页、并排着的那一页里换。
    /// 另开的预览标签页不拿来改，除非正看着的就是它，又没有别的可去。
    public static func tab(showing display: DocDisplay, among tabs: [BrowserTab], selected: UUID, allowsSplit: Bool) -> BrowserTab? {
        let showing = tabs.filter { shows(display, $0, allowsSplit: allowsSplit) }
        if let found = showing.first(where: { $0.id == selected }) ?? showing.first(where: \.currentPage.isDocumentPage) ?? showing.first {
            return found
        }
        return tabs.first(where: \.currentPage.isDocumentPage) ?? tabs.first { $0.display == .split } ?? tabs.first { $0.id == selected }
    }

    /// 这个标签页看上去是不是 `display` 的样子。
    public static func shows(_ display: DocDisplay, _ tab: BrowserTab, allowsSplit: Bool) -> Bool {
        switch display {
        case .edit: !tab.display.showsPreviewOnly(allowsSplit: allowsSplit)
        case .preview: tab.display.showsPreviewOnly(allowsSplit: allowsSplit)
        case .split: tab.display == .split
        }
    }

    /// 文稿没了，停在它上面的标签页都换成了起始页，留一张就够。返回跟着关掉的预览标签页，各自对应留下来的那一个：
    /// 先留文稿页的；没有文稿页就留一个预览标签页的。还能退回别的页的不关。`before`、`after` 是拿掉文稿前后的同一批标签页。
    public static func emptiedPreviewTabs(before: [BrowserTab], after: [BrowserTab]) -> [UUID: UUID] {
        let now = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let gone = before.filter { $0.documentPath != nil && now[$0.id]?.currentPage == .startPage }
        return gone.reduce(into: [:]) { closed, tab in
            guard tab.currentPage.isPreviewTab, now[tab.id]?.isEmptyStartPage == true else { return }
            let others = gone.filter { $0.id != tab.id && $0.documentPath == tab.documentPath && closed[$0.id] == nil }
            if let kept = others.first(where: \.currentPage.isDocumentPage) ?? others.first { closed[tab.id] = kept.id }
        }
    }

    // MARK: 开、关预览

    public enum PreviewStep: Equatable, Sendable {
        /// 当前这一页在原位换个样子。
        case change(DocDisplay)
        /// 已经开着，切过去。
        case select(UUID)
        /// 在当前标签页右边开一个。
        case open(TabPage)
        /// 关掉当前这个预览标签页，回到文稿页，那一页换成 `showing` 的样子。
        case close(returningTo: UUID, showing: DocDisplay)
    }

    /// 轻点「预览」：编辑着就按 `mode` 打开预览，看着预览就回去编辑。
    public static func togglingPreview(of current: BrowserTab, among tabs: [BrowserTab], mode: PreviewMode, allowsSplit: Bool) -> PreviewStep? {
        guard current.display == .edit else { return leavingPreview(of: current, among: tabs, allowsSplit: allowsSplit) }
        return showingPreview(mode, of: current, among: tabs, allowsSplit: allowsSplit)
    }

    /// 回去编辑。文稿页、并排着的在原位切回来；另开的预览标签页关掉自己，回到打开它的那一页，并排着的还并排。
    private static func leavingPreview(of current: BrowserTab, among tabs: [BrowserTab], allowsSplit: Bool) -> PreviewStep {
        guard let home = home(of: current, among: tabs) else { return .change(.edit) }
        return .close(returningTo: home.id, showing: shows(.edit, home, allowsSplit: allowsSplit) ? home.display : .edit)
    }

    /// 关掉当前页该回哪一页，不该关的为 nil。另开的预览标签页回打开它的那一页，那一页关掉了、换了文稿就找这一篇别的页。
    /// 并排的本来就是文稿页，不关；只有 0.5.1 以前从文稿页另开出来的，关掉回文稿页，不留下两个一样的。
    private static func home(of current: BrowserTab, among tabs: [BrowserTab]) -> BrowserTab? {
        let others = tabs.filter { $0.id != current.id }
        switch current.currentPage {
        case .startPage, .settings, .document: return nil
        case .splitPreview: return others.first { $0.id == current.openerID && $0.currentPage.isDocumentPage }
        case .preview:
            let homes = others.filter { $0.currentPage.isDocumentPage || $0.display == .split }
            return homes.first { $0.id == current.openerID } ?? homes.first
        }
    }

    /// 指定一种方式打开预览。已经是那个样子的、这篇不能预览的返回 nil。
    public static func showingPreview(_ mode: PreviewMode, of current: BrowserTab, among tabs: [BrowserTab], allowsSplit: Bool) -> PreviewStep? {
        guard let path = current.documentPath, DocDisplay.canPreview(path) else { return nil }
        let preview = TabPage.preview(path)
        switch mode.resolved(allowsSplit: allowsSplit) {
        case .auto, .inPlace: return current.display == .preview ? nil : .change(.preview)
        case .newTab:
            guard current.currentPage != preview else { return nil }
            return tabs.first { $0.currentPage == preview }.map { .select($0.id) } ?? .open(preview)
        case .split:
            guard current.display != .split else { return nil }
            // 从另开的预览标签页换成并排：回文稿页去并排，不留下两个能编辑同一篇的
            return home(of: current, among: tabs).map { .close(returningTo: $0.id, showing: .split) } ?? .change(.split)
        }
    }

    /// 长按「预览」列出的几种方式：轻点就会用的那种、此刻放不下的、选了没有变化的不列。
    public static func previewAlternatives(
        to mode: PreviewMode, of current: BrowserTab, among tabs: [BrowserTab], allowsSplit: Bool
    ) -> [PreviewMode] {
        let tapped = current.display == .edit ? mode.resolved(allowsSplit: allowsSplit) : nil
        return [.inPlace, .split, .newTab].filter { choice in
            switch choice {
            case tapped: false
            // 放不下并排时，并排着的看上去已经是预览了
            case .inPlace where shows(.preview, current, allowsSplit: allowsSplit): false
            case .split where !allowsSplit: false
            default: showingPreview(choice, of: current, among: tabs, allowsSplit: allowsSplit) != nil
            }
        }
    }
}
