// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 顶栏收起后小胶囊的点按区放在哪（修复重构计划 2B）。
///
/// 看得见的小胶囊只有 30pt 高（大字号最多 34pt），透明的点按区补到 44pt，按胶囊居中。顶栏外面点不到：
/// 底下是正文，伸出顶栏的那一截点了会穿到正文。iPhone 竖屏收起后顶栏 44pt、第一行中线在 22pt，正好放下；
/// 横屏中线在 30pt、顶栏 49pt，居中时点按区是 [8, 52]，下沿伸出 3pt。
/// 这里算点按区要上下挪多少才整个落在顶栏 [0, barHeight] 里：只挪透明的点按层，看得见的胶囊和顶栏高度都不变。
public enum TopChromeHitArea {
    /// - Parameters:
    ///   - center: 点按区按胶囊居中时的中线（顶栏坐标，往下为正）。
    ///   - height: 点按区的高度。
    ///   - barHeight: 顶栏此刻的高度（收起过渡的中途比收起后高）。
    /// - Returns: 点按区要往下挪的距离，负数是往上挪。顶栏比点按区还矮时贴着顶栏下沿（不穿到正文）。
    public static func verticalShift(center: Double, height: Double, barHeight: Double) -> Double {
        var shift = 0.0
        let top = center - height / 2
        if top < 0 { shift = -top }
        let bottom = center + shift + height / 2
        if bottom > barHeight { shift -= bottom - barHeight }
        return shift
    }
}
