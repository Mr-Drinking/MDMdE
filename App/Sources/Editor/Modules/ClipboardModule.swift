// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 剪贴板复制模块（ADR-007 / ADR-012）：
//   · 默认写作模式（关闭行号）：直接接管系统「拷贝 / 剪切」，写入干净语义 HTML（public.html）与纯文本后备，
//     粘贴到系统备忘录、邮件、Pages、微信时呈现富文本，且公式保留干净源码不会出现 KaTeX 双重 DOM 炸裂；
//   · 源码模式（打开行号）：直接接管系统「拷贝 / 剪切」，仅写入纯 Markdown 源码；
//   · 不在编辑菜单里额外塞入「拷贝为富文本 / 拷贝Markdown源码」冗余按钮。

import MarkdownCore
import UIKit
import UniformTypeIdentifiers

final class ClipboardModule: EditorModule {
    private unowned let textView: EditorTextView
    private var showsLineNumbers: Bool
    private let onDidProgrammaticEdit: () -> Void
    private let onShowToast: ((String) -> Void)?

    init(
        textView: EditorTextView,
        preferences: EditorPreferences,
        onDidProgrammaticEdit: @escaping () -> Void,
        onShowToast: ((String) -> Void)?
    ) {
        self.textView = textView
        self.showsLineNumbers = preferences.showsLineNumbers
        self.onDidProgrammaticEdit = onDidProgrammaticEdit
        self.onShowToast = onShowToast
    }

    func install() {
        textView.onCustomCopy = { [weak self] in
            self?.handleCopy(isCut: false) ?? false
        }
        textView.onCustomCut = { [weak self] in
            self?.handleCopy(isCut: true) ?? false
        }
    }

    func teardown() {
        textView.onCustomCopy = nil
        textView.onCustomCut = nil
    }

    func preferencesDidChange(_ preferences: EditorPreferences) {
        showsLineNumbers = preferences.showsLineNumbers
    }

    // MARK: - 内部实现

    private func handleCopy(isCut: Bool) -> Bool {
        let sel = textView.primarySelectedRange
        guard sel.length > 0 else { return false }
        let ns = textView.textStorage.string as NSString
        guard NSMaxRange(sel) <= ns.length else { return false }
        let selected = ns.substring(with: sel)

        if showsLineNumbers {
            writePlainMarkdown(selected)
        } else {
            writeRichText(selected)
        }

        if isCut {
            if let start = textView.position(from: textView.beginningOfDocument, offset: sel.location),
               let end = textView.position(from: start, offset: sel.length),
               let textRange = textView.textRange(from: start, to: end)
            {
                textView.replace(textRange, withText: "")
                onDidProgrammaticEdit()
            }
        }
        return true
    }

    private func writeRichText(_ markdown: String) {
        let html = RichTextHTMLRenderer.renderDocument(markdown)
        var item: [String: Any] = [
            UTType.utf8PlainText.identifier: markdown,
        ]
        if let htmlData = html.data(using: .utf8) {
            item[UTType.html.identifier] = htmlData
        }
        UIPasteboard.general.setItems([item], options: [:])
    }

    private func writePlainMarkdown(_ markdown: String) {
        UIPasteboard.general.setItems([
            [UTType.utf8PlainText.identifier: markdown],
        ], options: [:])
    }

    private func selectedMarkdown(from ranges: [NSValue]) -> String? {
        let ns = textView.textStorage.string as NSString
        let pieces: [String] = ranges.compactMap { value in
            let r = value.rangeValue
            guard r.length > 0, r.location >= 0, NSMaxRange(r) <= ns.length else { return nil }
            return ns.substring(with: r)
        }
        return pieces.isEmpty ? nil : pieces.joined(separator: "\n")
    }
}
