// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import UIKit

extension UIView {
    /// 头一个合意的视图：先看自己，再把里面的挨个找到底。
    /// 不要写成`subviews.lazy.compactMap(find).first`，套在递归里每深一层就多算一倍（docs/pitfalls/swift-and-system-apis.md）。
    func firstInTree<Found>(_ pick: (UIView) -> Found?) -> Found? {
        if let found = pick(self) { return found }
        for subview in subviews {
            if let found = subview.firstInTree(pick) { return found }
        }
        return nil
    }
}
