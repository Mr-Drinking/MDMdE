// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 光标模块：正在写的那一行始终露在顶栏和键盘之间。
//
// 让不让、滚多少是系统定的：点按、打字、出键盘时 `UITextView` 自己调 `scrollRectToVisible`，拿 `contentInset` 当盖住的地方
// （`EditorViewController.updateBottomInset`），露着就不动。这里只补它做不好的四处（docs/pitfalls/keyboard.md）：
//   · 改字的同一刻就滚，长文会跑到几百段以外：等这次改动排完，改的那一段放回原来的高度，光标要被盖住了才让；
//   · 在文末要连底下的留白一起露，放不下时来回跳：放不下就只露光标，再放不下就贴着键盘；
//   · 选中的比看得见的地方还高，它要露整块，跳回选区开头：不滚；
//   · 接着实体键盘、只出来格式条时，它收不到键盘通知：替它让一次。

import MarkdownCore
import UIKit

final class CaretModule: EditorModule {
    private unowned let textView: EditorTextView
    /// 上一轮画出来的各段，画在哪儿。
    private let drawn: () -> [ScrollAnchor.Paragraph]
    /// 把正文里这个位置所在的段落放到离屏幕顶这么高，排好、停准。
    private let place: (Int, CGFloat) -> Void
    /// 把正文里的这个位置挪进视口、当场排好。已经排过的不动。
    private let bringIntoLayout: (Int) -> Void
    /// 在里面怎么滚都不往外报，滚完报一次停在哪儿。
    private let scroll: (() -> Void) -> Void

    /// 这一次改字还没排完版。
    private var isEditSettling = false
    /// 改的那一段从哪儿开始、改之前画在屏幕上多高。
    private var edited: (start: Int, top: CGFloat)?
    /// 改字时系统要把光标露出来，连它下面这么多一起。
    private var heldRoom: CGFloat?

    init(
        textView: EditorTextView, drawn: @escaping () -> [ScrollAnchor.Paragraph], place: @escaping (Int, CGFloat) -> Void,
        bringIntoLayout: @escaping (Int) -> Void, scroll: @escaping (() -> Void) -> Void
    ) {
        self.textView = textView
        self.drawn = drawn
        self.place = place
        self.bringIntoLayout = bringIntoLayout
        self.scroll = scroll
    }

    func install() { textView.caretModule = self }

    func teardown() {
        textView.caretModule = nil
        documentDidReload()
    }

    func documentDidReload() { (edited, heldRoom) = (nil, nil) }

    /// `location` 处刚改了字，还没排版。
    func textDidChange(at location: Int) {
        guard !isEditSettling else {
            // 同一轮里又改了更前面的，记下的那一段对不上号了
            if let edited, location < edited.start { self.edited = nil }
            return
        }
        isEditSettling = true
        edited = drawn().last { $0.start <= location }.map { ($0.start, CGFloat($0.minY) - textView.contentOffset.y) }
        DispatchQueue.main.async { [weak self] in self?.editDidSettle() }
    }

    /// 系统要把 `rect` 滚出来。返回 true 是不用它滚了：等这次改动排完再说，或者这里已经滚好，或者选中的太高、放不下。
    func handlesScroll(to rect: CGRect, animated: Bool) -> Bool {
        guard let selection = textView.selectedTextRange else { return false }
        guard selection.isEmpty else { return !fits(rect.height) }
        let caret = textView.caretRect(for: selection.end)
        guard caret.midY > rect.minY, caret.midY < rect.maxY else { return false }
        let room = max(0, rect.maxY - caret.maxY)
        if isEditSettling {
            heldRoom = room
            return true
        }
        guard !fits(rect.height) else { return false }
        let y = offset(showing: caret, room: room)
        if abs(y - textView.contentOffset.y) > 0.5 {
            textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: y), animated: animated)
        }
        return true
    }

    private func fits(_ height: CGFloat) -> Bool {
        height <= textView.bounds.height - textView.adjustedContentInset.top - textView.adjustedContentInset.bottom
    }

    /// 滚到哪儿，光标正好露在顶栏和键盘之间，底下再带上 `room` 这么多；已经露着就是现在的位置。
    /// 放不下时先不管底下那些；连光标都放不下（字号很大的横屏手机），露下沿：键盘盖得严实，顶栏打字时是收起的。
    private func offset(showing caret: CGRect, room: CGFloat) -> CGFloat {
        let inset = textView.adjustedContentInset
        let bottom = caret.maxY + (fits(caret.height + room) ? room : 0)
        return max(-inset.top, bottom + inset.bottom - textView.bounds.height, min(textView.contentOffset.y, caret.minY - inset.top))
    }

    /// 不带动画：带着动画的话，下一个字又和它撞在一起。
    private func editDidSettle() {
        isEditSettling = false
        var edited = edited
        let room = heldRoom
        (self.edited, heldRoom) = (nil, nil)
        guard let room, let end = textView.selectedTextRange?.end, !textView.isTracking else { return }
        scroll {
            // 前面没排过的段落高度是估的，一排版又会变，对到不动为止
            for _ in 0..<4 {
                textView.layoutIfNeeded()
                let start = textView.contentOffset.y
                if let edited { place(edited.start, edited.top) }
                bringIntoLayout(NSMaxRange(textView.primarySelectedRange))
                let y = textView.contentOffset.y, target = offset(showing: textView.caretRect(for: end), room: room)
                if abs(target - y) > 0.5 {
                    textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: target), animated: false)
                    edited?.top -= textView.contentOffset.y - y
                }
                if abs(textView.contentOffset.y - start) < 0.5 { return }
            }
        }
    }

    /// 只出来格式条，它盖住了光标就让出来，露着的不动。手指正拖着时不管。
    func formatBarDidCover() {
        guard textView.isFirstResponder, !textView.isTracking, let end = textView.selectedTextRange?.end else { return }
        textView.scrollRectToVisible(textView.caretRect(for: end), animated: true)
    }
}
