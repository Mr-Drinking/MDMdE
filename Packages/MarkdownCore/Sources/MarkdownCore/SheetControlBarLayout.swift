// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 窄屏常驻文件面板底部的控制栏离面板两侧、底边多远（docs/safari-tabs.md）。
///
/// 控制栏是一条胶囊，两端是半圆。面板（sheet）的圆角比「胶囊半径 + 离边距离」大得多时（大屏 iPhone），
/// 胶囊两端挤进面板的圆角里，两条弧线不同心（作者看 iPhone 18 Pro Max 模拟器的录屏时指出，2026-12-10）。
/// 这时把离边距离加大，让胶囊两端接近和面板圆角同心：同心时离边距离 = 面板圆角 − 胶囊半径。
///
/// 留 6pt 余量，不强求完全同心：13 mini 全高时面板圆角就是屏幕圆角 44pt，胶囊半径 26pt，
/// 两侧离边 12pt，本来就比同心少 6pt，作者看过说没问题。这样 13 mini 上各档位都不变，
/// 只有圆角更大的机型把控制栏往里收。离边距离不小于原来的值，面板圆角连续变化时结果也连续变化，拖动面板时不跳。
public enum SheetControlBarLayout {
    /// 允许比同心少的距离，见类型说明。
    public static let concentricSlack: Double = 6

    /// - Parameters:
    ///   - cornerRadius: 面板此刻的圆角半径（和控制栏同一个坐标系）。
    ///   - barHeight: 控制栏的高度，胶囊半径是它的一半。
    ///   - baseHorizontal: 原来离两侧的距离。
    ///   - baseBottom: 原来离底边的距离。
    /// - Returns: 离两侧、离底边的距离。
    public static func insets(
        cornerRadius: Double,
        barHeight: Double,
        baseHorizontal: Double,
        baseBottom: Double
    ) -> (horizontal: Double, bottom: Double) {
        let nearlyConcentric = cornerRadius - barHeight / 2 - concentricSlack
        return (max(baseHorizontal, nearlyConcentric), max(baseBottom, nearlyConcentric))
    }
}
