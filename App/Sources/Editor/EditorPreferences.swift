// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import MarkdownCore
import SwiftUI
import UIKit

enum AppTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case light
    case dark

    var id: Self { self }

    var displayTitle: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    init(fromStored raw: String) {
        switch raw {
        case "system", "跟随系统": self = .system
        case "light", "浅色": self = .light
        case "dark", "深色": self = .dark
        default: self = .system
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "system"
        self = AppTheme(fromStored: raw)
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var uiStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// 编辑器外观与排版参数。变更时由各模块按代价分层更新（换色不动排版，换字号不动结构）。
struct EditorPreferences: Equatable, Sendable {
    var showsLineNumbers: Bool = false
    var lineHeightMultiple: Double = SemanticStyle().lineHeightMultiple
    /// 相对系统正文字号的微调（点，范围 -4 ... +8）。
    var fontSizeOffset: Double = 0
    /// 宽屏正文行宽上限（点），参考 Paper 的排版规则，多余宽度平分到两侧。
    var maxLineWidth: Double = 700
    /// 深色模式下使用 OLED 纯黑背景。
    var usesOLEDBlack: Bool = false
    var theme: AppTheme = .system

    var semanticStyle: SemanticStyle {
        SemanticStyle(showsLineNumbers: showsLineNumbers, lineHeightMultiple: lineHeightMultiple)
    }

    /// 决定是否需要重新排版（字体/行高/行号改变）；否则只需刷新颜色。
    func requiresLayoutRebuild(comparedTo other: EditorPreferences) -> Bool {
        showsLineNumbers != other.showsLineNumbers
            || lineHeightMultiple != other.lineHeightMultiple
            || fontSizeOffset != other.fontSizeOffset
    }

    /// 编辑器与预览页共用的正文实际字号（点），确保编辑与预览切换时字号完全一致。
    @MainActor
    var resolvedBodyPointSize: CGFloat {
        let systemBodySize = UIFont.preferredFont(forTextStyle: .body).pointSize
        return max(12, min(32, systemBodySize + CGFloat(fontSizeOffset)))
    }

    /// 动态主背景色：系统深浅切换或后台快照时自动按 trait 解析，杜绝静态 .black 卡死成浅色黑屏。
    static func editorBackgroundColor(usesOLEDBlack: Bool) -> UIColor {
        UIColor { traits in
            if traits.userInterfaceStyle == .dark && usesOLEDBlack {
                return .black
            }
            return UIColor.systemBackground.resolvedColor(with: traits)
        }
    }

    /// 动态行号栏背景色：深色 OLED 时纯黑，其他场景跟随次级背景色，切换 App 回来不再卡死变灰。
    static func gutterBackgroundColor(usesOLEDBlack: Bool) -> UIColor {
        UIColor { traits in
            if traits.userInterfaceStyle == .dark && usesOLEDBlack {
                return .black
            }
            return UIColor.secondarySystemBackground.resolvedColor(with: traits)
        }
    }

    /// 预览页底层背景色：与编辑器背景及 OLED 纯黑设置严格一致，消除横屏两侧色差。
    static func previewBackgroundColor(usesOLEDBlack: Bool) -> UIColor {
        editorBackgroundColor(usesOLEDBlack: usesOLEDBlack)
    }
}
