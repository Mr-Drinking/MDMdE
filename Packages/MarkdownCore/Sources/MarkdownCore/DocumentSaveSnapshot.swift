// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

public struct DocumentSaveSnapshot: Sendable {
    public let editorText: String
    public let diskText: String

    public let revision: Int?
    private let loadedFingerprint: Data?
    public var fingerprint: Data { loadedFingerprint ?? SessionBackup.digest(Data(diskText.utf8)) }

    public init(loadedText: String, fingerprint: Data? = nil) {
        loadedFingerprint = fingerprint
        revision = nil
        editorText = loadedText
        diskText = loadedText
    }

    /// 先取版本号，避免取正文的同步回调带来新输入，把旧正文误记成新版本。
    public init(isMarkdown: Bool, revisionProvider: (() -> Int)?, textProvider: () -> String) {
        self = SessionOperationQueue.inSynchronousCallback {
            let revision = revisionProvider?()
            return DocumentSaveSnapshot(editorText: textProvider(), isMarkdown: isMarkdown, revision: revision)
        }
    }

    public init(editorText: String, isMarkdown: Bool, revision: Int? = nil) {
        self.revision = revision
        loadedFingerprint = nil
        self.editorText = editorText
        if isMarkdown {
            diskText = TextNormalizer.normalizeMarkdownTrailingNewline(editorText)
        } else {
            diskText = String(decoding: TextNormalizer.encode(editorText), as: UTF8.self)
        }
    }

    /// 比较原文用同一套字节规则。Swift 的字符串相等还包括规范等价但编码不同的写法。
    public static func sameText(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }

    /// 尾空行只在磁盘上归一化。有无未保存的输入要拿编辑器里保存时的原文来比较。
    public func hasUnsavedChanges(in text: String, documentIsDirty: Bool) -> Bool {
        documentIsDirty || !Self.sameText(text, editorText)
    }
}
