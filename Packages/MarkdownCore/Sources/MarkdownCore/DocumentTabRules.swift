// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 一个窗口里，同一篇文稿开着几个标签页时去哪一个：从文件列表、链接、搜索打开它，开、关预览（docs/safari-tabs.md「核心模型」）。
/// 每种页最多开一个：已经开着就切过去，不改别的标签页是哪种页。这里只算去哪里，切换、新开、关闭由 `WindowModel` 做。
///
/// 传进来的 `tabs` 是显示着同一份文稿的标签页，按标签条的顺序。同一个路径上可能开着两份（原件在别处换过，旧页还留着原来的字），
/// 调用方先分开。`allowsSplit`：此刻放不放得下左右并排。
public enum DocumentTabRules {
    /// 打开这篇文稿、看到 `display` 的样子，切到哪个标签页。返回的那一页还不是这个样子的（`shows`），由调用方改它的 `display`；
    /// 没有合适的返回 nil，由调用方另开。
    ///
    /// 已经是那个样子的优先，先是当前页，再是文稿页。要编辑时，看得到编辑区就算。都不是就用文稿页，编辑和预览在它那一页里切。
    /// 开着的预览标签页、并排预览标签页不拿来改，除非正看着的就是它，又没有文稿页可去。
    public static func tab(showing display: DocDisplay, among tabs: [BrowserTab], selected: UUID, allowsSplit: Bool) -> BrowserTab? {
        let showing = tabs.filter { shows(display, $0, allowsSplit: allowsSplit) }
        if let found = showing.first(where: { $0.id == selected }) ?? showing.first(where: \.currentPage.isDocumentPage) ?? showing.first {
            return found
        }
        return display == .split ? nil : tabs.first(where: \.currentPage.isDocumentPage) ?? tabs.first { $0.id == selected }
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
        /// 关掉当前这个预览标签页，回到文稿页接着编辑。
        case close(returningTo: UUID)
    }

    /// 轻点「预览」：编辑着就按 `mode` 打开预览，看着预览就回去编辑。
    public static func togglingPreview(of current: BrowserTab, among tabs: [BrowserTab], mode: PreviewMode, allowsSplit: Bool) -> PreviewStep? {
        guard current.display == .edit else { return leavingPreview(of: current, among: tabs) }
        return showingPreview(mode, of: current, among: tabs, allowsSplit: allowsSplit)
    }

    /// 回去编辑。文稿页在原位切回来；预览标签页、并排预览标签页关掉自己，回到打开它的文稿页。
    /// 那一页关掉了、换了文稿就找别的文稿页，一个都没有就在原位变回文稿页。
    private static func leavingPreview(of current: BrowserTab, among tabs: [BrowserTab]) -> PreviewStep {
        guard !current.currentPage.isDocumentPage else { return .change(.edit) }
        let documents = tabs.filter { $0.id != current.id && $0.currentPage.isDocumentPage }
        guard let home = documents.first(where: { $0.id == current.openerID }) ?? documents.first else { return .change(.edit) }
        return .close(returningTo: home.id)
    }

    /// 指定一种方式打开预览。已经是那个样子的、这篇不能预览的返回 nil。
    public static func showingPreview(_ mode: PreviewMode, of current: BrowserTab, among tabs: [BrowserTab], allowsSplit: Bool) -> PreviewStep? {
        guard let path = current.documentPath, DocDisplay.canPreview(path) else { return nil }
        func go(to page: TabPage, otherwise step: PreviewStep) -> PreviewStep? {
            guard current.currentPage != page else { return nil }
            return tabs.first { $0.id != current.id && $0.currentPage == page }.map { .select($0.id) } ?? step
        }
        switch mode.resolved(allowsSplit: allowsSplit) {
        case .auto, .inPlace:
            guard current.currentPage.isDocumentPage else { return go(to: .preview(path), otherwise: .change(.preview)) }
            return current.display == .preview ? nil : .change(.preview)
        case .newTab: return go(to: .preview(path), otherwise: .open(.preview(path)))
        case .split: return go(to: .splitPreview(path), otherwise: .open(.splitPreview(path)))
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
            // 放不下并排时，并排预览标签页看上去已经是预览了
            case .inPlace where shows(.preview, current, allowsSplit: allowsSplit): false
            case .split where !allowsSplit: false
            default: showingPreview(choice, of: current, among: tabs, allowsSplit: allowsSplit) != nil
            }
        }
    }
}
