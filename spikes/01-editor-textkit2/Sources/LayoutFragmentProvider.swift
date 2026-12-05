// 给代码段落换上自己画圆角底色的排版片段（CodeBackgroundLayoutFragment）。
//
// UITextView 自己已经是排版管理器（NSTextLayoutManager）的代理，直接覆盖会丢掉 UIKit 的行为（2026-12-06 发现，断言拦下了）。
// 当时（iOS 27.2 模拟器）原来的代理是 UIKit 内部的 _UITextKit2LayoutController，给普通段落的片段就是 NSTextLayoutFragment 本身。
// 这里插在中间：「给段落选排版片段」先问原来的代理，只有它给的是最普通的 NSTextLayoutFragment、
// 而且段落里有代码时，才换成子类；其余的调用一律原样转给原来的代理。

import UIKit

final class LayoutFragmentProvider: NSObject, NSTextLayoutManagerDelegate {
    /// UIKit 原来的代理。排版管理器对代理是弱引用，这里也用弱引用；本对象由控制器持有。
    private weak var original: NSTextLayoutManagerDelegate?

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

    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: NSTextLocation,
                           in textElement: NSTextElement) -> NSTextLayoutFragment {
        let fragment = original?.textLayoutManager?(textLayoutManager, textLayoutFragmentFor: location, in: textElement)
            ?? NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
        guard type(of: fragment) == NSTextLayoutFragment.self, CodeBackgroundLayoutFragment.isNeeded(for: textElement) else {
            return fragment
        }
        return CodeBackgroundLayoutFragment(textElement: textElement, range: fragment.rangeInElement)
    }
}
