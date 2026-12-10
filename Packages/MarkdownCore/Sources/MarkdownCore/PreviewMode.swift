// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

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

    public func resolved(allowsSplit: Bool) -> Self {
        switch self {
        case .auto, .split: allowsSplit ? .split : .inPlace
        case .inPlace, .newTab: self
        }
    }

    public func alternatives(allowsSplit: Bool) -> [Self] {
        let selectedMode = resolved(allowsSplit: allowsSplit)
        return Self.allCases.filter { $0 != .auto && $0 != selectedMode && (allowsSplit || $0 != .split) }
    }
}
