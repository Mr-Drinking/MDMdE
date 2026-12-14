// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 粘贴或拖入图片时的保存格式（作者定，2026-12-14）：可选原图、PNG 或 HEIF。
// 选 PNG 或 HEIF 时只转换静态位图；动图、矢量图以及本来就是目标格式的保留原件。

import Foundation

public enum ImagePasteFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    /// 保留原图，不转码。
    case original
    /// 转为 PNG。
    case png
    /// 转为 HEIF（`.heic`）。
    case heif

    public var id: Self { self }

    public init(fromStored raw: String) {
        switch raw {
        case "png", "PNG": self = .png
        case "heif", "heic", "HEIF", "HEIC": self = .heif
        default: self = .original
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(fromStored: (try? container.decode(String.self)) ?? "original")
    }

    /// 判断一张图片是否需要转码；需要时返回目标格式（`.png` 或 `.heif`），保留原件返回 `nil`。
    public func transcodeTarget(isAnimated: Bool, isVector: Bool, alreadyMatchesTarget: Bool) -> ImagePasteFormat? {
        guard self != .original, !isAnimated, !isVector, !alreadyMatchesTarget else { return nil }
        return self
    }
}
