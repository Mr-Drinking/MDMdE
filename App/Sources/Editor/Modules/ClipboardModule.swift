// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 剪贴板复制模块（ADR-007 / ADR-012）：
//   · 默认写作模式（关闭行号）：系统「拷贝 / 剪切」同时写入干净语义 HTML（public.html）与纯文本后备，
//     粘贴到系统备忘录、邮件、Pages、微信时呈现富文本，且公式保留干净源码不会出现 KaTeX 双重 DOM 炸裂；
//   · 源码模式（打开行号）：系统「拷贝 / 剪切」仅写入纯 Markdown 源码；
//   · 在系统编辑菜单中提供另一模式的显式入口（「拷贝Markdown源码」或「拷贝为富文本」）。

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

    /// 供编辑菜单在非空选区时补充与当前默认模式相反的显式拷贝动作。
    func alternateCopyActions(for ranges: [NSValue]) -> [UIMenuElement] {
        guard let selected = selectedMarkdown(from: ranges), !selected.isEmpty else { return [] }
        if showsLineNumbers {
            let copyRich = UIAction(title: "拷贝为富文本", image: UIImage(systemName: "doc.richtext")) { [weak self] _ in
                self?.writeRichText(selected)
                self?.onShowToast?("已拷贝为富文本")
            }
            return [copyRich]
        } else {
            let copyRaw = UIAction(title: "拷贝Markdown源码", image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { [weak self] _ in
                self?.writePlainMarkdown(selected)
                self?.onShowToast?("已拷贝Markdown源码")
            }
            return [copyRaw]
        }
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
