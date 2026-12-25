// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 编辑区里正文那一栏摆在哪。
///
/// - 有上限：宽屏上保持合适的行长，多出来的平分到两侧（docs/paper-lessons.md）。显示行号时一样，行号挂在正文左边的空白里，放不下才把正文往右推。
/// - 汉字排成网格：一行放得下几个就是几个，网格摆在正中，左对齐的中文两边都齐，也一样宽。
/// - 逗号、句号夹在汉字中间时比汉字宽一点（17 号字宽 0.23 点）。栏宽只给整数个汉字的话，有标点的行都会被挤掉一个字，
///   所以右边另留一点给标点。
public struct ReadingColumn: Equatable, Sendable {
    /// 看得见的那一段（去掉左右安全区）的左边、右边，到文字容器各空多少。右边已经让出了给标点的那一点。
    public let leading: Double
    public let trailing: Double
    /// 左边的空白是行号撑出来的，行号栏贴着边；不是的话，行号挂在正文旁边的空白里。
    public let isGutterAtEdge: Bool
    /// 汉字网格多宽。
    public let gridWidth: Double
    /// 代码块的灰底从网格的左右两边各往外多出多少。边上不够宽时少出一点，离屏幕边、行号栏都不少于 8 点。
    public let blockOutset: Double

    /// - Parameters:
    ///   - width: 看得见的宽度。
    ///   - maxWidth: 文字容器最宽多少。
    ///   - margin: 两侧到文字容器至少空多少。
    ///   - gutter: 行号栏连同它和正文之间的空，那个空和 `margin` 一样宽。不显示行号时为 0。
    ///   - padding: 文字容器里左右各再让出多少（`lineFragmentPadding`）。
    ///   - characterWidth: 一个汉字排下来多宽。
    ///   - punctuationExcess: 夹在汉字中间的逗号比汉字宽多少。
    ///   - scale: 屏幕倍率。左边按像素取整，不然字的边缘发虚。
    public init(
        width: Double, maxWidth: Double, margin: Double, gutter: Double, padding: Double,
        characterWidth: Double, punctuationExcess: Double, scale: Double
    ) {
        let side = max(margin, (width - maxWidth) / 2)
        let left = max(side, gutter), right = max(margin, min(side, width - left - maxWidth))
        isGutterAtEdge = gutter > side
        let line = max(0, width - left - right - 2 * padding)
        let characters = characterWidth > 0 ? (line / characterWidth).rounded(.down) : 0
        gridWidth = characters >= 1 ? characters * characterWidth : line
        leading = ((left + (line - gridWidth) / 2) * scale).rounded() / scale
        blockOutset = max(0, min(13, leading + padding - (isGutterAtEdge ? gutter - margin : 0) - 8))
        // 一行里的标点总共比汉字多占多少：按每四个字一个标点算，真实的文章里很少有这么密的。至少半点：差在浮点误差上，最后一个字也会被挤到下一行。
        // 代码也会用到这块地方，不能伸出灰底
        let room = max(0.5, min(blockOutset - 2, (characters / 4).rounded(.up) * punctuationExcess))
        trailing = ((width - leading - 2 * padding - gridWidth - room) * scale).rounded(.down) / scale
    }

    /// 文末到页面底边留多少空。`chrome`：底栏连同安全区。`covered`：键盘、格式条盖住的，没有就是 0。
    /// 并排时编辑区和预览用同一个数，一边滚到底，另一边也到底，两条滚动条才对得上。
    public static func spaceAfterEnd(chrome: Double, covered: Double) -> Double { max(140, chrome + 28, covered + 56) }
}
