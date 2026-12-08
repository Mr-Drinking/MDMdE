// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 列表与引用自动续行模块（ADR-012）：
// 响应 iOS 26+ 多段选区代理 textView(_:shouldChangeTextInRanges:replacementText:)，
// 调用 MarkdownCore.ListContinuation 决定续行或结束空列表项；替换走 UITextInput 协议以自然进入撤销栈。

import MarkdownCore
import UIKit

final class ListContinuationModule: EditorModule {
    private unowned let textView: EditorTextView
    private let onDidProgrammaticEdit: () -> Void

    init(textView: EditorTextView, onDidProgrammaticEdit: @escaping () -> Void) {
        self.textView = textView
        self.onDidProgrammaticEdit = onDidProgrammaticEdit
    }

    func install() {}
    func teardown() {}

    /// 返回 false 表示已由本模块消费换行操作；返回 true 交由系统默认处理。
    func shouldChangeText(in ranges: [NSValue], replacementText text: String) -> Bool {
        // 仅在单光标、无输入法组字、且输入为单个换行符时触发
        guard ranges.count == 1,
              let range = ranges.first?.rangeValue,
              text == "\n",
              range.length == 0,
              textView.markedTextRange == nil
        else { return true }

        let content = (textView.text ?? "") as NSString
        guard range.location <= content.length else { return true }
        let lineRange = content.lineRange(for: NSRange(location: range.location, length: 0))
        var line = content.substring(with: lineRange)
        if line.hasSuffix("\n") { line.removeLast() }
        if line.hasSuffix("\r") { line.removeLast() }

        // 只在光标位于行尾时续行，避免在行中按回车破坏文本
        guard range.location == lineRange.location + (line as NSString).length else { return true }

        switch ListContinuation.action(forLine: line) {
        case .none:
            return true
        case .insert(let insertion):
            textView.insertText(insertion)
            onDidProgrammaticEdit()
            return false
        case .endList:
            let lineOnly = NSRange(location: lineRange.location, length: (line as NSString).length)
            replaceTextViaTextInput(lineOnly, with: "")
            onDidProgrammaticEdit()
            return false
        }
    }

    private func replaceTextViaTextInput(_ range: NSRange, with string: String) {
        guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length),
              let textRange = textView.textRange(from: start, to: end)
        else { return }
        textView.replace(textRange, withText: string)
    }
}
