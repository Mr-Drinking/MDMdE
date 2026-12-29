// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 列表模块（ADR-012）：在列表、引用里按回车、退格、Tab、Shift+Tab。规则照抄 VS Code，在 MarkdownCore.ListEditing。
// 前三个键都经 textView(_:shouldChangeTextInRanges:replacementText:) 进来，软键盘、外接键盘一样；Shift+Tab 没有对应的文字，
// 由 EditorTextView 的键盘命令转过来。替换走 UITextInput 协议，自然进入撤销栈。

import MarkdownCore
import UIKit

final class ListEditingModule: EditorModule {
    private unowned let textView: EditorTextView
    private unowned let structure: DocumentStructureModule
    private let onDidProgrammaticEdit: () -> Void
    private var listFormat: ListFormat

    init(textView: EditorTextView, structure: DocumentStructureModule, preferences: EditorPreferences, onDidProgrammaticEdit: @escaping () -> Void) {
        self.textView = textView
        self.structure = structure
        listFormat = preferences.listFormat
        self.onDidProgrammaticEdit = onDidProgrammaticEdit
    }

    func install() { textView.listModule = self }
    func teardown() { textView.listModule = nil }
    func preferencesDidChange(_ preferences: EditorPreferences) { listFormat = preferences.listFormat }

    /// 返回 false 是这里已经处理了，系统不用再改字。
    func shouldChangeText(in ranges: [NSValue], replacementText text: String) -> Bool {
        guard ranges.count == 1, let range = ranges.first?.rangeValue, !textView.isPerformingPaste else { return true }
        let selection = textView.primarySelectedRange
        switch text {
        case "\n" where range.length == 0:
            let code = structure.index.codeBlocks.entry(atCaret: range.location, in: textView.textStorage.mutableString)
            return !press(at: range.location, isCodeAllowed: true) { ListEditing.enter(in: $0, caret: range.location, codeQuoteDepth: code?.quoteDepth) }
        case "" where range.length == 1 && selection == NSRange(location: NSMaxRange(range), length: 0):
            return !press(at: range.location) { ListEditing.backspace(in: $0, caret: selection.location) }
        case "\t" where range == selection:
            return !press(at: range.location) { ListEditing.indent(in: $0, selection: selection, style: listFormat) }
        default:
            return true
        }
    }

    /// Shift+Tab 归不归这里管：光标在列表项上。
    var canStepOut: Bool {
        guard let content = editableText(at: textView.primarySelectedRange.location) else { return false }
        return ListEditing.outdent(in: content, selection: textView.primarySelectedRange) != .system
    }

    func stepOut() {
        let selection = textView.primarySelectedRange
        _ = press(at: selection.location) { ListEditing.outdent(in: $0, selection: selection) }
    }

    /// 返回 true 是这个键归这里管，已经处理了。
    private func press(at location: Int, isCodeAllowed: Bool = false, _ rule: (NSString) -> ListEditing.Outcome) -> Bool {
        textView.discardPrediction()
        guard let content = editableText(at: location, isCodeAllowed: isCodeAllowed) else { return false }
        switch rule(content) {
        case .system:
            return false
        case .nothing:
            return true
        case .edit(let edit):
            guard let start = textView.position(from: textView.beginningOfDocument, offset: edit.replaceRange.location),
                  let end = textView.position(from: start, offset: edit.replaceRange.length),
                  let range = textView.textRange(from: start, to: end)
            else { return false }
            textView.replace(range, withText: edit.replacement)
            textView.primarySelectedRange = edit.newSelection
            onDidProgrammaticEdit()
            return true
        }
    }

    /// 组着字、选了几段时不管。代码块和 YAML 头里的 `- `、`> `、`1. `（diff、命令行提示符）也不是列表。
    private func editableText(at location: Int, isCodeAllowed: Bool = false) -> NSString? {
        guard textView.isEditable, textView.composedRange == nil, textView.selectedRanges.count == 1 else { return nil }
        let content = textView.textStorage.string as NSString
        guard location <= content.length else { return nil }
        let line = content.lineRange(for: NSRange(location: location, length: 0))
        return !isCodeAllowed && line.location < content.length && structure.index.codeBlocks.isCode(at: line.location) ? nil : content
    }
}
