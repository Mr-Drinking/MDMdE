// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 排版管理器代理转发层（docs/pitfalls.md）：
// UITextView 自己已经是 NSTextLayoutManager 的代理（UIKit 内部类），绝不能直接覆盖。
// 这里插一层转发：只在原代理返回普通 NSTextLayoutFragment 且段落含代码时替换为 CodeBackgroundLayoutFragment。

import UIKit

nonisolated final class LayoutFragmentProvider: NSObject, NSTextLayoutManagerDelegate {
    private nonisolated(unsafe) weak var original: NSTextLayoutManagerDelegate?

    init(original: NSTextLayoutManagerDelegate?) {
        self.original = original
        super.init()
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || original?.responds(to: aSelector) == true
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        original?.responds(to: aSelector) == true ? original : nil
    }

    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        let fragment = original?.textLayoutManager?(textLayoutManager, textLayoutFragmentFor: location, in: textElement)
            ?? NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
        guard type(of: fragment) == NSTextLayoutFragment.self,
              CodeBackgroundLayoutFragment.isNeeded(for: textElement)
        else {
            return fragment
        }
        return CodeBackgroundLayoutFragment(textElement: textElement, range: fragment.rangeInElement)
    }
}
