// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 滚动锚定模块：往上滚到没排过的段落时，看着的那一段不自己跳开。补多少由 MarkdownCore.ScrollAnchor 算。
//
// 视口一排完就补，抢在文本视图前面：它接着也会自己补，补完清空视口、从头再排一遍，同一段又落到别处，正文就跳了；
// 看到已经对了，它就什么都不做（docs/pitfalls/editor-layout.md）。

import MarkdownCore
import UIKit

final class ScrollAnchorModule: EditorModule {
    private unowned let textView: EditorTextView
    private let isScrollingProgrammatically: () -> Bool
    private var anchor = ScrollAnchor()
    private var isTurnEndScheduled = false
    /// 上一轮画出来的各段，画在哪儿。
    private(set) var drawn: [ScrollAnchor.Paragraph] = []

    /// 正在补滚动位置：正文在屏幕上没动，不是人滚的。
    private(set) var isCorrecting = false

    init(textView: EditorTextView, isScrollingProgrammatically: @escaping () -> Bool) {
        self.textView = textView
        self.isScrollingProgrammatically = isScrollingProgrammatically
    }

    func install() { textView.scrollAnchor = self }
    func teardown() { textView.scrollAnchor = nil }
    func documentDidReload() {
        anchor.forget()
        drawn = []
    }

    func textDidChange() { anchor.forget() }

    /// 视口排完一轮。
    func viewportDidLayout() {
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager,
              let range = layout.textViewportLayoutController.viewportRange
        else { return }
        let textTop = Double(textView.textContainerInset.top), start = layout.documentRange.location
        var paragraphs: [ScrollAnchor.Paragraph] = []
        layout.enumerateTextLayoutFragments(from: range.location, options: []) { fragment in
            let location = fragment.rangeInElement.location, frame = fragment.layoutFragmentFrame
            guard location.compare(range.endLocation) == .orderedAscending else { return false }
            paragraphs.append(.init(start: content.offset(from: start, to: location), minY: Double(frame.minY) + textTop, height: Double(frame.height)))
            return true
        }
        drawn = paragraphs
        let contentHeight = Double(textView.contentSize.height)
        // 程序滚到别处时不补，由它自己停准：两边都补也停得准，但要多排一成
        guard !isScrollingProgrammatically() else { return anchor.remember(paragraphs, contentHeight: contentHeight) }
        let inset = textView.adjustedContentInset, top = Double(inset.top), height = Double(textView.bounds.height)
        let bottom = contentHeight + Double(inset.bottom) - height
        guard let target = anchor.didDraw(
            paragraphs, contentHeight: contentHeight, scrollY: Double(textView.contentOffset.y),
            visible: top..<max(top, height), limits: -top...max(-top, bottom)
        ) else { return }
        isCorrecting = true
        // 直接赋值，松手后的惯性接着走；`setContentOffset(_:animated:)` 会让它当场停住
        textView.contentOffset.y = target
        isCorrecting = false
        // 停不下来的时候界面一直卡在布局里，轮不到这一句，次数就不会重新数
        guard !isTurnEndScheduled else { return }
        isTurnEndScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.isTurnEndScheduled = false
            self?.anchor.turnDidEnd()
        }
    }
}
