// 编辑器的文本视图。只改一件事：光标的高度。

import UIKit

/// 行高加大（NSParagraphStyle.lineHeightMultiple）之后，系统画的光标和整行一样高，看起来过长（2026-12-06 真机上发现）。
/// 这里把光标缩回字本身的高度：整行高度除以行高倍数。多出来的行距在字的上方，所以光标贴着这一行的底部。
final class EditorTextView: UITextView {
    var lineHeightMultiple: CGFloat = 1

    override func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        guard lineHeightMultiple > 1, rect.height > 0 else { return rect }
        let height = (rect.height / lineHeightMultiple).rounded()
        rect.origin.y += rect.height - height
        rect.size.height = height
        return rect
    }
}
