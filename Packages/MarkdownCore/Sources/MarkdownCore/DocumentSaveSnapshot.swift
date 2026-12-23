// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

public struct DocumentSaveSnapshot: Sendable {
    public let editorText: String
    public let diskText: String

    public let revision: Int?
    public let writeID: UUID?
    private let loadedFingerprint: Data?
    public var fingerprint: Data { loadedFingerprint ?? SessionBackup.digest(Data(diskText.utf8)) }

    public init(loadedText: String, fingerprint: Data? = nil) {
        loadedFingerprint = fingerprint
        revision = nil
        writeID = nil
        editorText = loadedText
        diskText = loadedText
    }

    /// 先取版本号，避免取正文的同步回调带来新输入，把旧正文误记成新版本。
    /// 正文取不到（会话已经释放）为空：没有东西可写，不能当成空文件写出去。
    public init?(isMarkdown: Bool, revisionProvider: (() -> Int)?, textProvider: () -> String?) {
        let snapshot: DocumentSaveSnapshot? = SessionOperationQueue.inSynchronousCallback {
            let revision = revisionProvider?()
            return textProvider().map { DocumentSaveSnapshot(editorText: $0, isMarkdown: isMarkdown, revision: revision) }
        }
        guard let snapshot else { return nil }
        self = snapshot
    }

    public init(editorText: String, isMarkdown: Bool, revision: Int? = nil) {
        self.revision = revision
        writeID = UUID()
        loadedFingerprint = nil
        self.editorText = editorText
        if isMarkdown {
            diskText = TextNormalizer.normalizeMarkdownTrailingNewline(editorText)
        } else {
            diskText = String(decoding: TextNormalizer.encode(editorText), as: UTF8.self)
        }
    }

    private init(editorText: String, diskText: String, revision: Int?, writeID: UUID?, loadedFingerprint: Data?) {
        self.editorText = editorText
        self.diskText = diskText
        self.revision = revision
        self.writeID = writeID
        self.loadedFingerprint = loadedFingerprint
    }

    /// 外部仅改了BOM或换行符但归一化后正文不变时，保留编辑器基线与版本，只同步原始字节指纹。
    public func updatingFingerprint(_ fingerprint: Data?) -> DocumentSaveSnapshot {
        guard let fingerprint else { return self }
        return DocumentSaveSnapshot(
            editorText: editorText, diskText: diskText, revision: revision,
            writeID: writeID, loadedFingerprint: fingerprint
        )
    }

    /// 已确认磁盘内容与编辑器正文按写出规则一致（如仅差 Markdown 尾空行）时，同时记下编辑器原文和磁盘版本及指纹。
    public static func alreadySaved(
        editorText: String,
        diskText: String,
        fingerprint: Data?,
        revision: Int? = nil
    ) -> DocumentSaveSnapshot {
        DocumentSaveSnapshot(
            editorText: editorText,
            diskText: diskText,
            revision: revision,
            writeID: nil,
            loadedFingerprint: fingerprint
        )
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
