// 代码的圆角底色（参照 Craft）：行内代码在字后面画一块圆角底色，代码块画成一整块圆角卡片。
// TextKit 2 的背景色属性只能画直角，圆角要在排版片段里自己画：NSTextLayoutManagerDelegate 给代码段落返回这个子类。
// 只画底色，不改排版。段落变成代码或变回正文时，行高、折行都不变，下面的内容不会挪动。

import UIKit

extension NSAttributedString.Key {
    /// 代码块（含 YAML 头）里的段落。值是 CodeBlockEdges 的原始值，标明它是不是代码块的第一行、最后一行。
    static let codeBlockEdges = NSAttributedString.Key("MDMdE.codeBlockEdges")
    /// 行内代码的范围。
    static let inlineCode = NSAttributedString.Key("MDMdE.inlineCode")
}

/// 一个代码块段落是不是整块的上边、下边：上边画上面两个圆角，下边画下面两个，中间的段落画直角，接起来是一整块。
struct CodeBlockEdges: OptionSet {
    let rawValue: Int
    static let top = CodeBlockEdges(rawValue: 1 << 0)
    static let bottom = CodeBlockEdges(rawValue: 1 << 1)
}

final class CodeBackgroundLayoutFragment: NSTextLayoutFragment {
    /// 代码块底色伸出正文左右的宽度。落在文本视图的内边距里，不占排版的宽度。
    static let blockOutset: CGFloat = 8
    static let blockCornerRadius: CGFloat = 8
    /// 行内代码底色比字宽出、高出的量。
    static let inlinePadding = CGSize(width: 3, height: 1)
    static let inlineCornerRadius: CGFloat = 5

    /// 这个段落要不要用本类来画：有代码块标记或行内代码才用，其余段落用系统默认的片段。
    static func isNeeded(for element: NSTextElement) -> Bool {
        guard let string = (element as? NSTextParagraph)?.attributedString, string.length > 0 else { return false }
        if string.attribute(.codeBlockEdges, at: 0, effectiveRange: nil) != nil { return true }
        var found = false
        string.enumerateAttribute(.inlineCode, in: NSRange(location: 0, length: string.length)) { value, _, stop in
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
              let raw = string.attribute(.codeBlockEdges, at: 0, effectiveRange: nil) as? Int else { return nil }
        return CodeBlockEdges(rawValue: raw)
    }

    /// 代码块底色占满整个片段的高度（包括行距），上下相邻的段落接成一整块。坐标相对片段的左上角。
    /// 宽度取文本容器的宽度：片段自己的宽度只到这一段文字的末尾，每行底色会长短不一（2026-12-06 模拟器上看到）。
    /// 不是最后一行时向下多画 1 点，盖住与下一段交界处的抗锯齿细缝；下一段顶上是行距留白，不会盖到字。
    private var blockRect: CGRect? {
        guard let edges = blockEdges else { return nil }
        let frame = layoutFragmentFrame
        let width = textLayoutManager?.textContainer?.size.width ?? frame.width
        let overlap: CGFloat = edges.contains(.bottom) ? 0 : 1
        return CGRect(x: -Self.blockOutset - frame.minX, y: 0,
                      width: width + 2 * Self.blockOutset, height: frame.height + overlap)
    }

    /// 不透明的底色：半透明的颜色在相邻段落的交界处会叠深或留出浅线，所以先和背景色混成不透明的颜色。
    private static func fillColor(for traits: UITraitCollection) -> UIColor {
        let fill = UIColor.secondarySystemFill.resolvedColor(with: traits)
        let background = UIColor.systemBackground.resolvedColor(with: traits)
        var f: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) = (0, 0, 0, 0)
        var b: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) = (0, 0, 0, 0)
        fill.getRed(&f.r, green: &f.g, blue: &f.b, alpha: &f.a)
        background.getRed(&b.r, green: &b.g, blue: &b.b, alpha: &b.a)
        return UIColor(red: f.r * f.a + b.r * (1 - f.a), green: f.g * f.a + b.g * (1 - f.a),
                       blue: f.b * f.a + b.b * (1 - f.a), alpha: 1)
    }

    /// 底色伸到了片段外面，要告诉系统这块区域也要画，否则会被裁掉。
    override var renderingSurfaceBounds: CGRect {
        guard let block = blockRect else { return super.renderingSurfaceBounds }
        return super.renderingSurfaceBounds.union(block)
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        context.setFillColor(Self.fillColor(for: .current).cgColor)
        if let block = blockRect, let edges = blockEdges {
            var corners: UIRectCorner = []
            if edges.contains(.top) { corners.formUnion([.topLeft, .topRight]) }
            if edges.contains(.bottom) { corners.formUnion([.bottomLeft, .bottomRight]) }
            let radius = CGSize(width: Self.blockCornerRadius, height: Self.blockCornerRadius)
            context.addPath(UIBezierPath(roundedRect: block.offsetBy(dx: point.x, dy: point.y),
                                         byRoundingCorners: corners, cornerRadii: radius).cgPath)
            context.fillPath()
        } else {
            for rect in inlineCodeRects() {
                context.addPath(UIBezierPath(roundedRect: rect.offsetBy(dx: point.x, dy: point.y),
                                             cornerRadius: Self.inlineCornerRadius).cgPath)
                context.fillPath()
            }
        }
        context.restoreGState()
        super.draw(at: point, in: context)
    }

    /// 行内代码在各行里的矩形（片段坐标）。折到两行的行内代码，每行画一块。
    private func inlineCodeRects() -> [CGRect] {
        guard let string = paragraphString else { return [] }
        var rects: [CGRect] = []
        string.enumerateAttribute(.inlineCode, in: NSRange(location: 0, length: string.length)) { value, range, _ in
            guard value != nil else { return }
            for line in textLineFragments {
                let overlap = NSIntersectionRange(range, line.characterRange)
                guard overlap.length > 0 else { continue }
                let startX = line.locationForCharacter(at: overlap.location).x
                var endX = line.locationForCharacter(at: NSMaxRange(overlap)).x
                if endX <= startX { endX = line.typographicBounds.width }   // 到行尾时可能拿不到终点，按行宽算
                let font = string.attribute(.font, at: overlap.location, effectiveRange: nil) as? UIFont
                    ?? .preferredFont(forTextStyle: .body)
                let baseline = line.typographicBounds.minY + line.glyphOrigin.y
                rects.append(CGRect(x: line.typographicBounds.minX + startX - Self.inlinePadding.width,
                                    y: baseline - font.ascender - Self.inlinePadding.height,
                                    width: endX - startX + 2 * Self.inlinePadding.width,
                                    height: font.ascender - font.descender + 2 * Self.inlinePadding.height))
            }
        }
        return rects
    }
}
