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
    private unowned let structure: DocumentStructureModule
    private let onDidProgrammaticEdit: () -> Void

    init(textView: EditorTextView, structure: DocumentStructureModule, onDidProgrammaticEdit: @escaping () -> Void) {
        self.textView = textView
        self.structure = structure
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

        let content = textView.textStorage.string as NSString
        guard range.location <= content.length else { return true }
        let lineRange = content.lineRange(for: NSRange(location: range.location, length: 0))
        // 代码块和 YAML 头里的 `- `、`> `、`1. `（diff、命令行提示符）不续行，照常换行（审计第十节第 4 部分）
        if lineRange.location < content.length, structure.index.codeBlocks.isCode(at: lineRange.location) {
            return true
        }
        // 按 Unicode 标量去掉行尾换行：Swift 里 "\r\n" 是一个 Character，hasSuffix("\n") 认不出来
        var scalars = String.UnicodeScalarView(content.substring(with: lineRange).unicodeScalars)
        while let last = scalars.last, last == "\n" || last == "\r" {
            scalars.removeLast()
        }
        let line = String(scalars)

        // 只在光标位于行尾时续行，避免在行中按回车破坏文本
        guard range.location == lineRange.location + (line as NSString).length else { return true }

        switch ListContinuation.action(forLine: line) {
        case .none:
            return true
        case .insert(let insertion):
            replaceTextViaTextInput(range, with: insertion)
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
