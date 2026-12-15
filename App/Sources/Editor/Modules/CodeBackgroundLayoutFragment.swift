// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 代码圆角底色绘制片段（ADR-002）：
//   · 行内代码画一枚圆角底色胶囊；
//   · 代码块（含 YAML 头）按顶部/中间/底部拼成一整块通栏圆角卡片；
//   · 只画底色不改排版，段落在代码与正文之间切换时不产生行高或位置跳动；
//   · 兼容浅色、深色与 OLED 纯黑背景，将底色与背景预混合成不透明色以消除段落接缝。

import MarkdownCore
import UIKit

nonisolated extension NSAttributedString.Key {
    /// 代码块（含 YAML 头）段落边缘标记，值为 CodeBlockEdges.rawValue。
    static let mdCodeBlockEdges = NSAttributedString.Key("MDMdE.codeBlockEdges")
    /// 行内代码范围标记。
    static let mdInlineCode = NSAttributedString.Key("MDMdE.inlineCode")
    /// OLED 纯黑模式标记，便于预混合背景色时消除接缝。
    static let mdUsesOLEDBlack = NSAttributedString.Key("MDMdE.usesOLEDBlack")
}

nonisolated final class CodeBackgroundLayoutFragment: NSTextLayoutFragment {
    static let blockOutset: CGFloat = 8
    static let blockCornerRadius: CGFloat = 8
    static let inlinePadding = CGSize(width: 3, height: 1)
    static let inlineCornerRadius: CGFloat = 5

    static func isNeeded(for element: NSTextElement) -> Bool {
        guard let string = (element as? NSTextParagraph)?.attributedString, string.length > 0 else { return false }
        if string.attribute(.mdCodeBlockEdges, at: 0, effectiveRange: nil) != nil { return true }
        var found = false
        string.enumerateAttribute(.mdInlineCode, in: NSRange(location: 0, length: string.length)) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    private var paragraphString: NSAttributedString? {
        (textElement as? NSTextParagraph)?.attributedString
    }

    private var blockEdges: CodeBlockEdges? {
        guard let string = paragraphString, string.length > 0,
              let raw = string.attribute(.mdCodeBlockEdges, at: 0, effectiveRange: nil) as? Int
        else { return nil }
        return CodeBlockEdges(rawValue: raw)
    }

    private var usesOLEDBlack: Bool {
        guard let string = paragraphString, string.length > 0 else { return false }
        return (string.attribute(.mdUsesOLEDBlack, at: 0, effectiveRange: nil) as? Bool) ?? false
    }

    private var blockRect: CGRect? {
        guard let edges = blockEdges else { return nil }
        let frame = layoutFragmentFrame
        let width = textLayoutManager?.textContainer?.size.width ?? frame.width
        let overlap: CGFloat = edges.contains(.bottom) ? 0 : 1
        return CGRect(
            x: -Self.blockOutset - frame.minX,
            y: 0,
            width: width + 2 * Self.blockOutset,
            height: frame.height + overlap
        )
    }

    /// 预混合成不透明色，避免相邻代码块段落接缝出现叠深或浅色细线。
    private static func opaqueFillColor(for traits: UITraitCollection, usesOLEDBlack: Bool) -> UIColor {
        let isDark = traits.userInterfaceStyle == .dark
        let fill = UIColor.secondarySystemFill.resolvedColor(with: traits)
        let background: UIColor = (isDark && usesOLEDBlack)
            ? UIColor.black
            : UIColor.systemBackground.resolvedColor(with: traits)
        var f: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) = (0, 0, 0, 0)
        var b: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) = (0, 0, 0, 0)
        fill.getRed(&f.r, green: &f.g, blue: &f.b, alpha: &f.a)
        background.getRed(&b.r, green: &b.g, blue: &b.b, alpha: &b.a)
        return UIColor(
            red: f.r * f.a + b.r * (1 - f.a),
            green: f.g * f.a + b.g * (1 - f.a),
            blue: f.b * f.a + b.b * (1 - f.a),
            alpha: 1
        )
    }

    override var renderingSurfaceBounds: CGRect {
        if let block = blockRect {
            return super.renderingSurfaceBounds.union(block)
        }
        // 行内代码胶囊左右外扩 inlinePadding，避免行首/行尾胶囊圆角被渲染面裁掉
        return super.renderingSurfaceBounds.insetBy(dx: -Self.inlinePadding.width, dy: -Self.inlinePadding.height)
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        context.setFillColor(Self.opaqueFillColor(for: .current, usesOLEDBlack: usesOLEDBlack).cgColor)
        if let block = blockRect, let edges = blockEdges {
            var corners: UIRectCorner = []
            if edges.contains(.top) { corners.formUnion([.topLeft, .topRight]) }
            if edges.contains(.bottom) { corners.formUnion([.bottomLeft, .bottomRight]) }
            let radius = CGSize(width: Self.blockCornerRadius, height: Self.blockCornerRadius)
            let path = UIBezierPath(
                roundedRect: block.offsetBy(dx: point.x, dy: point.y),
                byRoundingCorners: corners,
                cornerRadii: radius
            )
            context.addPath(path.cgPath)
            context.fillPath()
        } else {
            for rect in inlineCodeRects() {
                let path = UIBezierPath(
                    roundedRect: rect.offsetBy(dx: point.x, dy: point.y),
                    cornerRadius: Self.inlineCornerRadius
                )
                context.addPath(path.cgPath)
                context.fillPath()
            }
        }
        context.restoreGState()
        super.draw(at: point, in: context)
    }

    private func inlineCodeRects() -> [CGRect] {
        guard let string = paragraphString else { return [] }
        var rects: [CGRect] = []
        string.enumerateAttribute(.mdInlineCode, in: NSRange(location: 0, length: string.length)) { value, range, _ in
            guard value != nil else { return }
            for line in textLineFragments {
                let overlap = NSIntersectionRange(range, line.characterRange)
                guard overlap.length > 0 else { continue }
                let startX = line.locationForCharacter(at: overlap.location).x
                var endX = line.locationForCharacter(at: NSMaxRange(overlap)).x
                if endX <= startX { endX = line.typographicBounds.width }
                let font = string.attribute(.font, at: overlap.location, effectiveRange: nil) as? UIFont
                    ?? .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize)
                let baseline = line.typographicBounds.minY + line.glyphOrigin.y
                rects.append(CGRect(
                    x: line.typographicBounds.minX + startX - Self.inlinePadding.width,
                    y: baseline - font.ascender - Self.inlinePadding.height,
                    width: endX - startX + 2 * Self.inlinePadding.width,
                    height: font.ascender - font.descender + 2 * Self.inlinePadding.height
                ))
            }
        }
        return rects
    }
}
