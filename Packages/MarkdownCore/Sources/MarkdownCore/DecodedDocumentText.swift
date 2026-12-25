// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 一篇文稿的字节怎么变成文字（ADR-007「编码」）。打开、重新载入、冲突版本、全文搜索、反向链接都走这里，口径只有一份。

import Foundation

/// 原件的字节是什么编码，决定能不能编辑、能不能转换。
public enum DocumentEncoding: Equatable, Sendable {
    case utf8
    /// 完好的旧编码（GB 18030、Big5、UTF-16）。先只读，用户确认转换以后才能写。
    case legacy(String)
    /// 有损坏：读不出的字节显示成 U+FFFD。写回去，那些字节就没了，所以一直只读，不能转换。
    case damaged
    /// 分不清是有损坏还是旧编码，显示的字不一定对。同样一直只读，不能转换。
    case undetermined

    public var isReadOnly: Bool { self != .utf8 }

    /// 文字和原来的字节对得上。不完好的，文字一样不等于内容一样，也不能拿它写回去。
    var isIntact: Bool { self == .utf8 || canConvertToUTF8 }

    public var canConvertToUTF8: Bool { legacyName != nil }

    public var legacyName: String? {
        if case .legacy(let name) = self { return name }
        return nil
    }
}

/// 两份内容算不算同一份。完好的比正文（按 UTF-8 字节），只换了编码、BOM、换行符的算同一份。
/// 有损坏的、分不清的比原始字节：不同的坏字节都显示成 U+FFFD，正文一样不等于内容一样。
public struct ConflictContent: Hashable, Sendable {
    private let isIntact: Bool
    private let digest: Data

    public init(_ decoded: DecodedDocumentText) {
        isIntact = decoded.encoding.isIntact
        digest = isIntact ? SessionBackup.digest(Data(decoded.text.utf8)) : decoded.fingerprint
    }

    /// 编辑器里的正文。
    public init(editorText: String) {
        isIntact = true
        digest = SessionBackup.digest(Data(editorText.utf8))
    }
}

public struct DecodedDocumentText: Sendable {
    public let text: String
    public let report: NormalizationReport
    public let encoding: DocumentEncoding
    /// 原始字节的 SHA-256。
    public let fingerprint: Data

    public init(decoding data: Data) {
        fingerprint = SessionBackup.digest(data)
        if let utf8 = TextNormalizer.decodeUTF8(data) {
            (text, report) = utf8
            encoding = .utf8
            return
        }
        let raw: String
        (raw, encoding) = LegacyTextReading.read(data)
        // 换行和 BOM 照 UTF-8 的办法归一化
        (text, report) = TextNormalizer.decodeUTF8(Data(raw.utf8)) ?? (raw, NormalizationReport())
    }
}
