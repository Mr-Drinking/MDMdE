// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 写链接时列候选的气泡摆在哪、多大。都是窗口的坐标。
///
/// 跟着光标走：贴着正在写的那一行，放得下就在下面，放不下才到上面去；左右照光标的位置，碰到边就停。放好以后尽量不换上下：
/// 边打边筛时行数一直在变，照着重新挑的话，贴近键盘时会上下来回跳（VS Code 就这样）。
public struct LinkCompletionBubblePlace: Equatable, Sendable {
    public let frame: CGRect
    /// 在那一行的上面。
    public let isAbove: Bool
    /// 里面四周的留白，也是选中的那一行离外框多远。
    public let padding: CGFloat

    static let usualPadding: CGFloat = 12
    /// 气泡和那一行隔开多少。
    static let gap: CGFloat = 6
    static let maxWidth: CGFloat = 360
    /// 窄的时候也不占满，两边一共留出这么多，左右才跟得动。
    static let slack: CGFloat = 40
    /// 最多露几行。还有更多的露半行，看得出能往下滚。
    static let maxRows: CGFloat = 6

    /// - Parameters:
    ///   - line: 正在写的那一行，不能盖住。它的左边是光标。
    ///   - titleInset: 名字离留白多远。名字从光标底下开始。
    ///   - area: 能摆的地方：安全区以内，键盘和格式条上面。
    ///   - chromeBottom: 顶栏的下沿。不到万不得已不盖顶栏。
    ///   - wasAbove: 现在在上面还是下面，还没摆过为空。
    public init(
        rows: Int, rowHeight: CGFloat, beside line: CGRect, titleInset: CGFloat, in area: CGRect, chromeBottom: CGFloat, wasAbove: Bool? = nil
    ) {
        func height(_ rows: CGFloat) -> CGFloat { rows * rowHeight + 2 * Self.usualPadding }
        let wanted = height(CGFloat(rows) > Self.maxRows ? Self.maxRows - 0.5 : CGFloat(rows)), enough = min(wanted, height(2.5))
        let below = area.maxY - line.maxY - Self.gap, above = line.minY - Self.gap - max(area.minY, chromeBottom)

        let room: CGFloat
        if let wasAbove, (wasAbove ? above : below) >= enough {
            (isAbove, room) = (wasAbove, wasAbove ? above : below)
        } else if below >= wanted || below >= max(above, enough) {
            (isAbove, room) = (false, below)
        } else if above >= enough {
            (isAbove, room) = (true, above)
        } else {
            // 横屏手机开着键盘，两边都只剩一两行：盖住顶栏也比看不全强
            let top = line.minY - Self.gap - area.minY
            (isAbove, room) = top > below ? (true, top) : (false, below)
        }

        var shown = wanted, padding = Self.usualPadding
        if wanted > room {
            let fits = (room - 2 * padding) / rowHeight
            if fits >= 1.5 {
                shown = height((fits - 0.5).rounded(.down) + 0.5)
            } else {
                // 只露得出一行。连留白都放不下时缩小留白，不去盖正在写的那一行
                padding = min(padding, max(4, (room - rowHeight) / 2))
                shown = rowHeight + 2 * padding
            }
        }
        self.padding = padding
        let width = min(Self.maxWidth, area.width - Self.slack)
        frame = CGRect(
            x: max(area.minX, min(line.minX - titleInset - padding, area.maxX - width)), y: isAbove ? line.minY - Self.gap - shown : line.maxY + Self.gap,
            width: width, height: shown
        )
    }
}
