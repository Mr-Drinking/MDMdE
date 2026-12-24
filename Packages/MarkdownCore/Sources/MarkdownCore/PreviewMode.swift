// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 「预览」用哪种方式打开。每一种具体做什么在 `DocumentTabRules`。
public enum PreviewMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case inPlace
    case split
    case newTab

    public var id: Self { self }

    public init(fromStored raw: String) {
        switch raw {
        case "inPlace", "在当前标签页预览": self = .inPlace
        case "split", "并排预览（宽屏）": self = .split
        case "newTab", "在新标签页预览": self = .newTab
        default: self = .auto
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(fromStored: (try? container.decode(String.self)) ?? "auto")
    }

    /// 「自动」是哪一种；放不下并排时，「并排」换成页内。
    public func resolved(allowsSplit: Bool) -> Self {
        switch self {
        case .auto, .split: allowsSplit ? .split : .inPlace
        case .inPlace, .newTab: self
        }
    }
}
