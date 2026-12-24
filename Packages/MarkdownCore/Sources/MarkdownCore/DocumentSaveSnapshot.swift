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
    ///
    /// 整块比，不逐字节取：编辑器交出来的是系统字符串，每取一个字节都要问它一次，百万字比一遍近 100 毫秒。
    /// 两边都有现成的 UTF-8 就比字节，否则比码元。写出来的字节相同，码元一定一样多、逐个对得上，码元可以不同的只有一种：
    /// 半个代理项写出来是 U+FFFD。磁盘上读回来的是 U+FFFD，编辑器里还是半个代理项，不能当成有改动或者冲突。
    public static func sameText(_ lhs: String, _ rhs: String) -> Bool {
        let sameBytes = lhs.utf8.withContiguousStorageIfAvailable { left in
            rhs.utf8.withContiguousStorageIfAvailable { right in
                // 空的没有地址，不能交给 memcmp
                left.count == right.count && (left.isEmpty || memcmp(left.baseAddress!, right.baseAddress!, left.count) == 0)
            }
        }
        if let same = sameBytes ?? nil { return same }
        let left = lhs.utf16Units, right = rhs.utf16Units
        guard left.count == right.count else { return false }
        return memcmp(left, right, left.count * 2) == 0 || left.indices.allSatisfy {
            left[$0] == right[$0] || (isWrittenAsReplacement(left, $0) && isWrittenAsReplacement(right, $0))
        }
    }

    /// 写出来是 U+FFFD 的码元：U+FFFD 自己，或者半个代理项。高位后面紧跟低位才是一对，看左右各一个码元就能定。
    private static func isWrittenAsReplacement(_ units: [UInt16], _ index: Int) -> Bool {
        let unit = units[index]
        if UTF16.isLeadSurrogate(unit) { return index + 1 == units.count || !UTF16.isTrailSurrogate(units[index + 1]) }
        if UTF16.isTrailSurrogate(unit) { return index == 0 || !UTF16.isLeadSurrogate(units[index - 1]) }
        return unit == 0xFFFD
    }

    /// 尾空行只在磁盘上归一化。有无未保存的输入要拿编辑器里保存时的原文来比较。
    public func hasUnsavedChanges(in text: String, documentIsDirty: Bool) -> Bool {
        documentIsDirty || !Self.sameText(text, editorText)
    }
}
