// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

public struct DocumentSaveSnapshot: Sendable {
    public let editorText: String
    public let diskText: String

    public init(loadedText: String) {
        editorText = loadedText
        diskText = loadedText
    }

    public init(editorText: String, isMarkdown: Bool) {
        self.editorText = editorText
        if isMarkdown {
            diskText = TextNormalizer.normalizeMarkdownTrailingNewline(editorText)
        } else {
            diskText = String(decoding: TextNormalizer.encode(editorText), as: UTF8.self)
        }
    }

    /// 尾空行只在磁盘上归一化。有无未保存的输入要拿编辑器里保存时的原文来比较。
    public func hasUnsavedChanges(in text: String, documentIsDirty: Bool) -> Bool {
        documentIsDirty || !text.utf8.elementsEqual(editorText.utf8)
    }
}
