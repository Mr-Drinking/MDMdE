// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 代码底色模块（ADR-002 / ADR-012）：
//   · 行内代码、公式一枚圆角胶囊，只垫内容，不垫 ` 和 $；代码块（含 YAML 头）一整块通栏的圆角卡片；
//   · 哪些字要底色由 StylingModule 标在显示副本上，这里在每轮视口排好以后照着摆几块色块；
//   · 色块垫在文本视图的最下面。系统的选区画在文字下面、色块上面，选中代码照样看得见选区；
//     画在排版片段里的话，底色和文字是同一层，会把选区整个盖住。

import MarkdownCore
import UIKit

nonisolated extension NSAttributedString.Key {
    /// 代码块（含 YAML 头）段落边缘标记，值为 CodeBlockEdges.rawValue。
    static let mdCodeBlockEdges = NSAttributedString.Key("MDMdE.codeBlockEdges")
    /// 行内代码、公式的内容。
    static let mdInlineCode = NSAttributedString.Key("MDMdE.inlineCode")
}

final class CodeBackgroundModule: EditorModule {
    /// 胶囊比字多出多少。紧挨着的字由 StylingModule 让开这么宽。
    static let inlinePadding = CGSize(width: 3, height: 1)
    private static let inlineCornerRadius: CGFloat = 5
    private static let blockCornerRadius: CGFloat = 8

    private struct Patch: Equatable {
        var rect: CGRect
        var radius: CGFloat
        var corners: CACornerMask = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    }

    private unowned let textView: EditorTextView
    /// 色块都放在它里面，自己没有大小。
    private let canvas = UIView()
    private var patches: [Patch] = []
    /// 汉字网格多宽，代码块的灰底从它左右两边各往外多出多少（`MarkdownCore.ReadingColumn`）。
    private var gridWidth: CGFloat = 0, blockOutset: CGFloat = 0

    init(textView: EditorTextView) { self.textView = textView }

    func install() {
        canvas.isUserInteractionEnabled = false
        textView.insertSubview(canvas, at: 0)
        textView.codeBackground = self
    }

    func teardown() {
        textView.codeBackground = nil
        canvas.removeFromSuperview()
    }

    /// 换宽、换字号之前先给，接着排版时就照新的摆。
    func place(gridWidth: CGFloat, outset: CGFloat) { (self.gridWidth, blockOutset) = (gridWidth, outset) }

    /// 视口排完一轮：排好的各段都在手里，照它们的位置摆。
    func viewportDidLayout() {
        guard let layout = textView.textLayoutManager, let range = layout.textViewportLayoutController.viewportRange else { return show([]) }
        var found: [Patch] = [], isBlockOpen = false
        layout.enumerateTextLayoutFragments(from: range.location, options: []) { fragment in
            guard fragment.rangeInElement.location.compare(range.endLocation) == .orderedAscending else { return false }
            if let text = (fragment.textElement as? NSTextParagraph)?.attributedString, text.length > 0 {
                if let raw = text.attribute(.mdCodeBlockEdges, at: 0, effectiveRange: nil) as? Int {
                    var frame = fragment.layoutFragmentFrame
                    // 文末的空行合在末段里，不属于代码块
                    if let last = fragment.textLineFragments.last, last.characterRange.length == 0, fragment.textLineFragments.count > 1 {
                        frame.size.height = last.typographicBounds.minY
                    }
                    self.addBlock(CodeBlockEdges(rawValue: raw), frame: frame, continuing: isBlockOpen, to: &found)
                    isBlockOpen = !CodeBlockEdges(rawValue: raw).contains(.bottom)
                } else {
                    isBlockOpen = false
                    self.addInline(in: text, fragment: fragment, to: &found)
                }
            }
            return true
        }
        show(found)
    }

    /// 同一个代码块的各段连成一整块：一段一块的话，缩放时接缝处会露出细线。
    private func addBlock(_ edges: CodeBlockEdges, frame: CGRect, continuing: Bool, to patches: inout [Patch]) {
        if !continuing || edges.contains(.top) || patches.isEmpty {
            let rect = CGRect(
                x: textView.textContainer.lineFragmentPadding - blockOutset, y: frame.minY, width: gridWidth + 2 * blockOutset, height: 0
            )
            patches.append(Patch(rect: rect, radius: Self.blockCornerRadius, corners: edges.contains(.top) ? [.layerMinXMinYCorner, .layerMaxXMinYCorner] : []))
        }
        let last = patches.count - 1
        patches[last].rect.size.height = frame.maxY - patches[last].rect.minY
        if edges.contains(.bottom) { patches[last].corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
    }

    private func addInline(in text: NSAttributedString, fragment: NSTextLayoutFragment, to patches: inout [Patch]) {
        let origin = fragment.layoutFragmentFrame.origin, padding = Self.inlinePadding
        text.enumerateAttribute(.mdInlineCode, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard value != nil else { return }
            for line in fragment.textLineFragments {
                let overlap = NSIntersectionRange(range, line.characterRange)
                guard overlap.length > 0, let font = text.attribute(.font, at: overlap.location, effectiveRange: nil) as? UIFont else { continue }
                // 给胶囊让位加的字距，系统一半放在前一个字后面，一半放在后一个字前面，问到的位置在正中间（iOS 27.3 模拟器）：
                // 两头各去掉半份，才是字的边
                func room(after index: Int) -> CGFloat {
                    index < line.characterRange.location ? 0 : (text.attribute(.tracking, at: index, effectiveRange: nil) as? CGFloat ?? 0) / 2
                }
                var start = line.locationForCharacter(at: overlap.location).x
                var end = line.locationForCharacter(at: NSMaxRange(overlap)).x
                if end <= start { end = line.typographicBounds.width }
                start += room(after: overlap.location - 1)
                end -= room(after: NSMaxRange(overlap) - 1)
                let baseline = line.typographicBounds.minY + line.glyphOrigin.y
                patches.append(Patch(rect: CGRect(
                    x: origin.x + line.typographicBounds.minX + start - padding.width, y: origin.y + baseline - font.ascender - padding.height,
                    width: end - start + 2 * padding.width, height: font.ascender - font.descender + 2 * padding.height
                ), radius: Self.inlineCornerRadius))
            }
        }
    }

    private func show(_ found: [Patch]) {
        // 打字、键盘带着滚时，排版可能落在动画里，色块要和字一起一步到位
        UIView.performWithoutAnimation {
            let inset = textView.textContainerInset, origin = CGPoint(x: inset.left, y: inset.top)
            if canvas.frame.origin != origin { canvas.frame.origin = origin }
            for (index, patch) in found.enumerated() where index >= patches.count || patches[index] != patch {
                if index == canvas.subviews.count {
                    let block = UIView()
                    block.backgroundColor = .secondarySystemFill
                    canvas.addSubview(block)
                }
                let block = canvas.subviews[index]
                block.frame = patch.rect
                block.layer.cornerRadius = patch.radius
                block.layer.cornerCurve = .continuous
                block.layer.maskedCorners = patch.corners
            }
            for (index, block) in canvas.subviews.enumerated() { block.isHidden = index >= found.count }
        }
        patches = found
    }
}
