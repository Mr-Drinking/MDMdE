// 行号栏：枚举 TextKit 2 当前视口里的排版片段，每个片段是一个逻辑行（段落），自动折行不重复编号。
// 【未编译验证】iOS 27 给 UITextView 开放了视口排版的官方扩展点（WWDC26 第 370 讲），
// 正式实现应优先评估那套接口；这里的写法不依赖它，在更早的系统上也能跑，用来做对比基线。

import UIKit

/// 行起始位置的索引：文本变化后重建一次，之后按偏移二分查找行号。
struct LineIndex {
    private var starts: [Int] = [0]

    init(text: String) {
        let content = text as NSString
        var location = 0
        while location < content.length {
            let range = content.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(range)
            if location < content.length || content.character(at: content.length - 1) == 0x0A { starts.append(location) }
        }
    }

    /// 从 1 数的行号
    func lineNumber(atUTF16Offset offset: Int) -> Int {
        var low = 0
        var high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low + 1
    }
}

final class LineNumberGutterView: UIView {
    weak var textView: UITextView?
    var lineIndex = LineIndex(text: "")

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        contentMode = .redraw
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("不从 nib 加载") }

    override func draw(_ rect: CGRect) {
        guard let textView,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: UIColor.tertiaryLabel,
        ]
        let insetTop = textView.textContainerInset.top
        let offsetY = textView.contentOffset.y
        let start = layoutManager.textViewportLayoutController.viewportRange?.location ?? layoutManager.documentRange.location

        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let y = fragment.layoutFragmentFrame.minY + insetTop - offsetY
            if y > self.bounds.height { return false }
            let offset = contentManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
            let label = String(self.lineIndex.lineNumber(atUTF16Offset: offset)) as NSString
            let size = label.size(withAttributes: attributes)
            // 与该行第一行文字的基线大致对齐
            let firstLineHeight = fragment.textLineFragments.first?.typographicBounds.height ?? size.height
            label.draw(at: CGPoint(x: self.bounds.width - size.width - 6, y: y + (firstLineHeight - size.height) / 2), withAttributes: attributes)
            return true
        }
    }
}
