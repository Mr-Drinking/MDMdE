// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 语义化样式的参数。关键规则：开启行号时标题不放大字号（只加粗、着色），关闭行号时才按级别放大。

public struct SemanticStyle: Equatable, Sendable {

    public var showsLineNumbers: Bool
    /// 关闭行号时各级标题的字号倍数（一到六级）
    public var headingScales: [Double]
    /// 行高倍数：每行的高度 = 正文一行的自然高度 × 这个数，1.0 是系统默认的行高。
    /// 界面层用固定行高实现（正文和代码一样高），不用 NSParagraphStyle.lineHeightMultiple，原因见 codeFontScale。
    /// 默认 1.2（已定，2026-12-06，对照「备忘录」在真机上挑的）。以后在设置里让用户在 1.0～1.5 之间调。
    public var lineHeightMultiple: Double

    /// 可选的行高倍数，设置项的范围。
    public static let lineHeightChoices: [Double] = [1.0, 1.1, 1.2, 1.3, 1.4, 1.5]

    /// 代码（行内代码和代码块）相对正文的字号倍数。必须是 1：字号不同，段落一变成代码或变回正文，
    /// 行高就跟着变，下面的内容整体挪动，看起来就是「跳」（2026-12-06 真机上发现）。代码靠等宽字体和圆角底色区分。
    public let codeFontScale: Double = 1.0

    public init(showsLineNumbers: Bool = false,
                headingScales: [Double] = [1.6, 1.4, 1.25, 1.1, 1.0, 1.0],
                lineHeightMultiple: Double = 1.2) {
        self.showsLineNumbers = showsLineNumbers
        self.headingScales = headingScales
        self.lineHeightMultiple = lineHeightMultiple
    }

    /// 某一级标题相对正文的字号倍数。
    public func headingScale(level: Int) -> Double {
        if showsLineNumbers { return 1.0 }
        guard level >= 1, !headingScales.isEmpty else { return 1.0 }
        return headingScales[min(level, headingScales.count) - 1]
    }

    /// 标题是否加粗：两种模式下都加粗，行号模式靠它与正文区分。
    public var headingIsBold: Bool { true }
}
