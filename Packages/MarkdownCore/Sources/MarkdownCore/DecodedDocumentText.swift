// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 一篇文稿的字节怎么变成文字（ADR-007「编码」）。打开、重新载入、冲突版本、全文搜索、反向链接都走这里，口径只有一份。

import Foundation

/// 原件的字节是什么编码，决定能不能编辑、能不能转换。
public enum DocumentEncoding: Equatable, Sendable {
    case utf8
    /// 完好的旧编码：认得准的，或者用户选定的。存 `LegacyEncoding.id`。先只读，用户确认转换以后才能写。
    case legacy(String)
    /// 有损坏：读不出的字节显示成 U+FFFD。写回去，那些字节就没了，所以一直只读，不能转换。
    case damaged
    /// 分不清是有损坏还是旧编码，显示的字不一定对。`guess` 是现在按哪种编码显示，没有一种像样时为空。
    /// 用户看过、确认了才能转换，App 自己不拿它当完好的。
    case undetermined(guess: String?)

    public var isReadOnly: Bool { self != .utf8 }

    /// 文字和原来的字节对得上。不完好的，文字一样不等于内容一样，也不能拿它写回去。
    var isIntact: Bool { self == .utf8 || legacyName != nil }

    /// 认得准的或选定的那种旧编码。
    public var legacyName: String? {
        if case .legacy(let name) = self { return name }
        return nil
    }

    /// 现在按哪种旧编码显示，猜的也算。有它才能「转为UTF-8并编辑」。
    public var shownAs: String? {
        switch self {
        case .legacy(let name): name
        case .undetermined(let guess): guess
        case .utf8, .damaged: nil
        }
    }

    /// 文字不对时能不能换一种编码。UTF-8 坏了几个字节的不能：编码是知道的，换了只会全是乱码。
    public var isSelectable: Bool { self != .utf8 && self != .damaged }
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
    /// 能换编码的留着原始字节，换的时候照它重读。
    public let original: Data?

    /// `preferring`：用户给这篇选过的编码。选过的照它读，字节换了、照它读不通时重新认。
    public init(decoding data: Data, preferring chosen: String? = nil) {
        if let chosen, let decoded = Self(decoding: data, as: chosen) { self = decoded; return }
        if let utf8 = TextNormalizer.decodeUTF8(data) {
            self.init(data, utf8, .utf8)
        } else {
            let (text, encoding) = LegacyTextReading.read(data)
            self.init(data, Self.normalized(text), encoding)
        }
    }

    /// 照用户选的编码读。整篇读得通才有结果；是 UTF-8、或者是坏了几个字节的 UTF-8 时没有。
    public init?(decoding data: Data, as chosen: String) {
        guard TextNormalizer.decodeUTF8(data) == nil, !LegacyTextReading.isDamagedUTF8(data),
              let text = LegacyEncoding.named(chosen)?.read(data) else { return nil }
        self.init(data, Self.normalized(text), .legacy(chosen))
    }

    private init(_ data: Data, _ content: (text: String, report: NormalizationReport), _ encoding: DocumentEncoding) {
        (text, report) = content
        self.encoding = encoding
        fingerprint = SessionBackup.digest(data)
        original = encoding.isSelectable ? data : nil
    }

    /// 换行和 BOM 照 UTF-8 的办法归一化。
    private static func normalized(_ text: String) -> (text: String, report: NormalizationReport) {
        TextNormalizer.decodeUTF8(Data(text.utf8)) ?? (text, NormalizationReport())
    }
}
