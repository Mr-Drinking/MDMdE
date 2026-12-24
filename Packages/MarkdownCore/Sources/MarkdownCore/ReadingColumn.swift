// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 编辑区里正文那一栏摆在哪。
///
/// - 有上限：宽屏上保持合适的行长，多出来的平分到两侧（docs/paper-lessons.md）。显示行号时一样，行号挂在正文左边的空白里，放不下才把正文往右推。
/// - 栏宽是整数个汉字。左对齐的中文每行排到放不下为止，栏宽不是字宽的整数倍时，剩下那不到一个字全落在右边，左右两边的空白就不一样宽。
///   这里把它也平分到两侧，每行的字数不变。
public struct ReadingColumn: Equatable, Sendable {
    /// 看得见的那一段（去掉左右安全区）的左边、右边，到文字容器各空多少。
    public let leading: Double
    public let trailing: Double
    /// 左边的空白是行号撑出来的，行号栏贴着边；不是的话，行号挂在正文旁边的空白里。
    public let isGutterAtEdge: Bool

    /// - Parameters:
    ///   - width: 看得见的宽度。
    ///   - maxWidth: 文字容器最宽多少。
    ///   - margin: 两侧至少空多少。
    ///   - gutter: 行号栏连同它和正文之间的空，不显示行号时为 0。
    ///   - padding: 文字容器里左右各再让出多少（`lineFragmentPadding`）。
    ///   - characterWidth: 一个汉字排下来多宽。
    ///   - scale: 屏幕倍率。两侧按像素取整，不然字的边缘发虚。
    public init(width: Double, maxWidth: Double, margin: Double, gutter: Double, padding: Double, characterWidth: Double, scale: Double) {
        let side = max(margin, (width - maxWidth) / 2)
        var leading = max(side, gutter)
        var trailing = max(margin, min(side, width - leading - maxWidth))
        isGutterAtEdge = gutter > side
        let line = width - leading - trailing - 2 * padding
        // 刚好排得下时留一点余量：差在浮点误差上，最后一个字会被挤到下一行
        let characters = characterWidth > 0 ? ((line - 0.01) / characterWidth).rounded(.down) : 0
        if characters >= 1 {
            let share = ((line - characters * characterWidth) / 2 * scale).rounded(.down) / scale
            leading += share
            trailing += share
        }
        self.leading = (leading * scale).rounded(.down) / scale
        self.trailing = (trailing * scale).rounded(.down) / scale
    }

    /// 文末到页面底边留多少空。`chrome`：底栏连同安全区。`covered`：键盘、格式条盖住的，没有就是 0。
    /// 并排时编辑区和预览用同一个数，一边滚到底，另一边也到底，两条滚动条才对得上。
    public static func spaceAfterEnd(chrome: Double, covered: Double) -> Double { max(140, chrome + 28, covered + 56) }
}
