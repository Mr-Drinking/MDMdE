// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 语义化样式的参数。关键规则：开启行号时标题不放大字号（只加粗、着色），关闭行号时才按级别放大。
// 字号的倍数和行高都照预览（GitHub 的样式表），改一边就改另一边，`testLooksLikeThePreview` 拿预览页来核对。

public struct SemanticStyle: Equatable, Sendable {

    public var showsLineNumbers: Bool

    /// 关闭行号时各级标题的字号倍数（一到六级）。五、六级比正文小。
    private static let headingScales: [Double] = [2, 1.5, 1.25, 1, 0.875, 0.85]

    /// 正文一行多高：字号的几倍。固定的，没有设置项。
    /// 界面层用固定行高实现（正文和代码一样高），不用 NSParagraphStyle.lineHeightMultiple：它乘的是每行字体自己的高度，
    /// 段落一变成代码或变回正文，行高就跟着变，下面的内容会挪。
    public static let lineHeightScale = 1.5
    /// 标题一行多高：标题自己字号的几倍。
    public static let headingLineHeightScale = 1.25

    public init(showsLineNumbers: Bool = false) {
        self.showsLineNumbers = showsLineNumbers
    }

    /// 某一级标题相对正文的字号倍数。
    public func headingScale(level: Int) -> Double {
        if showsLineNumbers { return 1.0 }
        guard level >= 1 else { return 1.0 }
        return Self.headingScales[min(level, Self.headingScales.count) - 1]
    }

    /// 正文字号是 `bodySize` 时，正文一行多高。取整，字的边缘不发虚。
    public static func lineHeight(bodySize: Double) -> Double {
        (bodySize * lineHeightScale).rounded()
    }

    /// 正文字号是 `bodySize` 时，某一级标题一行多高。不比正文矮：小标题和正文一样高，敲 `#` 时下面的内容不挪。
    /// 比正文大的标题至少高1点：13、15号字时三级标题取整后和正文一样，光标靠行高认标题（`EditorTextView.caretRect`），就认不出来了。
    public func headingLineHeight(level: Int, bodySize: Double) -> Double {
        let body = Self.lineHeight(bodySize: bodySize), scale = headingScale(level: level)
        return max(scale > 1 ? body + 1 : body, (bodySize * scale * Self.headingLineHeightScale).rounded())
    }
}
