// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 段落结构索引模块（ADR-002 / ADR-012）：
// 持有纯 Swift 旁路结构（MarkdownCore.ParagraphIndex），监听 NSTextStorage 的真实改动，
// 负责在输入法组字结束后，按 CodeBlockMap.restyleRange 做最小范围样式刷新，防止长文滚动乱跳。

import MarkdownCore
import UIKit

final class DocumentStructureModule: EditorModule {
    private unowned let textView: EditorTextView

    /// 旁路结构索引：跨段代码块区间 + UTF-16 行号索引 + 按段缓存的 ParsedParagraph。
    private(set) var index = ParagraphIndex(text: "")

    /// 上一次已经完成套样式的代码块区间快照，用于与最新 index.codeBlocks 对比。
    private var styledCodeBlocks = CodeBlockMap(text: "")

    /// 输入法组字期间攒下的改动，等 markedTextRange == nil 时再合并判断是否重套。
    private var pendingEdit: TextEdit?

    /// 供重套样式时只触发最小范围的段落重建，避免整篇重排。
    private var contentStorage: NSTextContentStorage? {
        textView.textLayoutManager?.textContentManager as? NSTextContentStorage
    }

    init(textView: EditorTextView) {
        self.textView = textView
    }

    func install() {
        documentDidReload()
    }

    func teardown() {
        pendingEdit = nil
    }

    func documentDidReload() {
        resetIndex(for: textView.text ?? "")
    }

    /// 在写入 textView.text 之前预先重建跨段索引，确保首屏 YAML 头、代码块与 $$ 公式块首次渲染就是代码的样式。
    func resetIndex(for text: String) {
        index.reset(text: text)
        styledCodeBlocks = index.codeBlocks
        pendingEdit = nil
    }

    // MARK: - NSTextStorageDelegate 转发入口

    /// 文本存储处理完文字改动、内容存储重建段落之前调用。
    func textStorageDidProcessEditing(editedMask: NSTextStorage.EditActions, range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        let edit = TextEdit(range: editedRange, changeInLength: delta)
        index.update(after: edit, newText: textView.textStorage.string)
        pendingEdit = pendingEdit.map { $0.followed(by: edit) } ?? edit
    }

    /// UITextViewDelegate.textViewDidChange 转发入口：组字结束时只重套真正发生代码块状态切换的最小范围。
    func flushPendingRestyleIfNeeded() {
        guard textView.markedTextRange == nil, let edit = pendingEdit else { return }
        pendingEdit = nil
        // 除代码块切换外，还包括跨行强调与 Setext 标题所在的整段（ParagraphIndex.restyleRange）
        if let dirtyRange = index.restyleRange(comparedTo: styledCodeBlocks, edit: edit) {
            restyle(dirtyRange)
        }
        index.clearPendingRestyleHint()
        styledCodeBlocks = index.codeBlocks
    }

    /// 让内容存储丢弃指定范围内已生成的段落副本，重新向代理索取。
    /// 只调用 invalidateLayout 不够，必须在编辑事务中标记 .editedAttributes（docs/pitfalls.md）。
    func restyle(_ range: NSRange) {
        guard let storage = contentStorage, let textStorage = storage.textStorage else { return }
        let clipped = NSIntersectionRange(range, NSRange(location: 0, length: textStorage.length))
        guard clipped.length > 0 else { return }
        storage.performEditingTransaction {
            textStorage.edited(.editedAttributes, range: clipped, changeInLength: 0)
        }
    }

    func restyleEntireDocument() {
        restyle(NSRange(location: 0, length: textView.textStorage.length))
    }

    /// 仅重套当前视口附近的段落，用于前后台切换或深浅模式切换时刷新缓存渲染面，避免长文滚动跳动。
    func restyleVisibleViewport() {
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager
        else { return }
        let total = textView.textStorage.length
        guard total > 0 else { return }
        if let viewportRange = layoutManager.textViewportLayoutController.viewportRange {
            let start = contentManager.offset(from: layoutManager.documentRange.location, to: viewportRange.location)
            let end = contentManager.offset(from: layoutManager.documentRange.location, to: viewportRange.endLocation)
            let expandedStart = max(0, start - 2000)
            let expandedEnd = min(total, end + 2000)
            if expandedEnd > expandedStart {
                restyle(NSRange(location: expandedStart, length: expandedEnd - expandedStart))
                return
            }
        }
        restyle(NSRange(location: 0, length: min(total, 6000)))
    }

    // MARK: - 结构查询（供 StylingModule / LinkActionModule / FormatBarModule 共用）

    func parsedParagraph(text: String, at location: Int) -> ParsedParagraph {
        index.parsedParagraph(text: text, at: location)
    }

    func parsedParagraph(containingDocumentLocation location: Int) -> (paragraphRange: NSRange, text: String, parsed: ParsedParagraph)? {
        let ns = textView.textStorage.string as NSString
        guard ns.length > 0 else { return nil }
        let clamped = min(max(0, location), ns.length)
        let probe = clamped == ns.length && ns.length > 0 ? ns.length - 1 : clamped
        let paraRange = ns.paragraphRange(for: NSRange(location: probe, length: 0))
        let paraText = ns.substring(with: paraRange)
        let parsed = index.parsedParagraph(text: paraText, at: paraRange.location)
        return (paraRange, paraText, parsed)
    }

    var codeBlockRanges: [NSRange] {
        index.codeBlocks.ranges
    }

    var lineIndex: LineIndex {
        index.lineIndex
    }
}
