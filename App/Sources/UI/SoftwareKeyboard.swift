// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 判断屏幕上有没有弹出屏幕键盘。键盘通知给的是整块键盘区域（屏幕键盘加上输入附件）的位置；
// 接了实体键盘时屏幕键盘不出来，只剩输入附件（编辑器的格式条），iPad 上别的输入框还有系统的输入助理栏。
// 只看盖住了窗口底部多高，不看有没有接键盘：iPad 接着实体键盘也能叫出屏幕键盘。

import UIKit

enum SoftwareKeyboard {
    /// 盖住窗口底部超过这么高才算弹出了屏幕键盘。格式条 60pt，加上系统的输入助理栏也不到 130pt；
    /// 屏幕键盘最矮的是 iPhone 横屏，连同格式条有 200pt 以上（只在 iPhone 13 mini 模拟器上看过）。
    static let minimumCoveredHeight: CGFloat = 150

    /// 键盘通知里的结束位置盖住窗口底部多高；收起（结束位置在屏幕外）时是 0。拿不到窗口时返回 nil。
    /// 键盘的位置是屏幕坐标：窗口没铺满屏幕（台前调度、窗口缩放）时要先换算成窗口坐标。
    static func coveredHeight(_ note: Notification, in window: UIWindow?) -> CGFloat? {
        guard let window,
              let endFrame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue,
              let screen = window.windowScene?.screen
        else { return nil }
        let frame = window.convert(endFrame, from: screen.coordinateSpace)
        guard frame.width > 0, frame.height > 0, frame.intersects(window.bounds) else { return 0 }
        return max(0, window.bounds.maxY - frame.minY)
    }
}
