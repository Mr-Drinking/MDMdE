// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import CoreGraphics

/// 轻提示的顶边放在哪儿。都从安全区的顶边（状态栏下面）往下量。
public enum ToastPlacement {
    /// 和上面的东西隔多远，横幅离顶栏也是这么多。
    public static let gap: CGFloat = 6
    /// 两行字的轻提示，连下面的空隙要占多高。
    static let room: CGFloat = 64

    /// - Parameters:
    ///   - bar: 顶栏此刻的下沿。没有顶栏（竖屏手机的总览）是 0。
    ///   - cards: 横幅、文稿的提示卡片下面，正文从哪儿开始。一张都没有、或者被盖着看不见，是 nil。
    ///   - visibleBottom: 到哪儿为止看得见：键盘、底栏的上沿。
    /// - Returns: 有卡片就排在它们下面，不盖住字和按钮。下面放不下（手机横屏叠着两张、开着键盘）就紧贴顶栏：盖住两秒，好过看不见。
    public static func top(below bar: CGFloat, cards: CGFloat?, visibleBottom: CGFloat) -> CGFloat {
        if let cards, cards + gap + room <= visibleBottom { return cards + gap }
        return bar + gap
    }
}
