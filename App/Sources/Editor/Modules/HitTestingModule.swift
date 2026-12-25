// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 按坐标找字模块：点哪儿，选中的就是画面上那儿画着的字。
//
// 没排过版的段落高度是估的。谁碰了屏幕外的段落，TextKit 就现去排、重新估高，后面各段的坐标都跟着变，画面却要等下一轮视口排版才跟上；
// 这中间拿手指的位置去问，答的是几段到上千段以外的字（docs/pitfalls/editor-layout.md）。画面才是准的，所以：
//   · 先看这一点落在画面上哪一段，再按那一段此刻的坐标去问；屏幕外的按屏幕边上算，不为它去排别的段落；
//   · 拖选择柄时，系统把刚报给它的选区两头又拿回来问是哪个字，照报的时候答。

import MarkdownCore
import UIKit

final class HitTestingModule: EditorModule {
    private unowned let textView: EditorTextView
    /// 上一轮画出来的各段，画在哪儿。
    private let drawn: () -> [ScrollAnchor.Paragraph]
    /// 最近一次报给系统的选区，两头画在哪儿。
    private var reported: (range: UITextRange, start: CGPoint, end: CGPoint)?

    init(textView: EditorTextView, drawn: @escaping () -> [ScrollAnchor.Paragraph]) {
        self.textView = textView
        self.drawn = drawn
    }

    func install() {
        textView.hitTesting = self
        guard let layout = textView.textLayoutManager else { return }
        layout.textSelectionNavigation = Navigation(dataSource: layout, module: self)
    }

    func teardown() { textView.hitTesting = nil }

    func didReport(_ rects: [UITextSelectionRect], of range: UITextRange) {
        // 没选中东西就没有两头
        guard !range.isEmpty, let first = rects.first(where: \.containsStart), let last = rects.first(where: \.containsEnd) else { return }
        // 和系统取的是同一处：开头那一行的左边、末尾那一行的右边，正中间；从右往左写的反过来，而且往里收一点
        // （`UITextSelection updateBaseAndInitialExtent`，iOS 27.3 反汇编）
        let start = first.writingDirection == .rightToLeft ? first.rect.maxX - 1 : first.rect.minX
        let end = last.writingDirection == .rightToLeft ? last.rect.minX + 1 : last.rect.maxX
        reported = (range, CGPoint(x: start, y: first.rect.midY), CGPoint(x: end, y: last.rect.midY))
    }

    /// 问的正是刚报出去的选区那一头，就答那一头。
    ///
    /// 不能照坐标再找一遍：那一头常在好几屏以外，找到的是屏幕边上的字，选区就被截短了。
    func reportedEnd(at point: CGPoint) -> UITextPosition? {
        guard let reported, reported.range == textView.selectedTextRange else { return nil }
        func isAsked(_ end: CGPoint) -> Bool { abs(end.x - point.x) < 0.5 && abs(end.y - point.y) < 0.5 }
        if isAsked(reported.start) { return reported.range.start }
        guard isAsked(reported.end) else { return nil }
        // 选到了换行后面，末尾那一行画的还是换行前的那一行，系统照坐标找也停在换行前。答成换行后面，它再算选区时会少选几个字
        let end = textView.offset(from: textView.beginningOfDocument, to: reported.range.end)
        var contentsEnd = 0
        textView.textStorage.mutableString.getParagraphStart(nil, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: end - 1, length: 0))
        return textView.position(from: textView.beginningOfDocument, offset: min(end, contentsEnd))
    }

    /// 画面上的这一点，在 TextKit 此刻的坐标里是哪儿。两头都是文字容器里的坐标。
    private func layoutPoint(for point: CGPoint) -> CGPoint {
        let textTop = textView.textContainerInset.top, bounds = textView.bounds
        // 正好压在下沿上的也算屏幕外
        let y = max(bounds.minY, min(point.y + textTop, bounds.maxY - 1))
        // 段与段的空隙归下一段，最后一段底下的空白归最后一段。刚改了字、还没重画的，段首对不上号，不换算
        let drawn = drawn()
        guard let paragraph = drawn.first(where: { y < $0.minY + $0.height }) ?? drawn.last, let layout = textView.textLayoutManager,
              let start = layout.location(layout.documentRange.location, offsetBy: paragraph.start),
              let fragment = layout.textLayoutFragment(for: start), fragment.rangeInElement.location.compare(start) == .orderedSame
        else { return CGPoint(x: point.x, y: y - textTop) }
        return CGPoint(x: point.x, y: y - paragraph.minY + fragment.layoutFragmentFrame.minY)
    }

    /// `UITextView` 按坐标找字，点按、拖选择柄、按住空格移光标，最后都问这一个方法。
    private nonisolated final class Navigation: NSTextSelectionNavigation {
        private weak let module: HitTestingModule?

        init(dataSource: any NSTextSelectionDataSource, module: HitTestingModule) {
            self.module = module
            super.init(dataSource: dataSource)
        }

        override func textSelections(
            interactingAt point: CGPoint, inContainerAt containerLocation: any NSTextLocation, anchors: [NSTextSelection],
            modifiers: NSTextSelectionNavigation.Modifier, selecting: Bool, bounds: CGRect
        ) -> [NSTextSelection] {
            let module = module
            return super.textSelections(
                interactingAt: MainActor.assumeIsolated { module?.layoutPoint(for: point) ?? point }, inContainerAt: containerLocation,
                anchors: anchors, modifiers: modifiers, selecting: selecting, bounds: bounds
            )
        }
    }
}
