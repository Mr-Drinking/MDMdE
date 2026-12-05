// 原型用的简化高亮：逐段落用正则套样式，标记字符保留但变淡。
// 它不是最终的扫描器，只用来验证「段落级、只影响显示」这条技术路线和性能量级。
// 加粗 / 斜体 / 删除线会先用 MarkdownCore 的定界规则判断：GitHub 不会渲染的，这里也不显示成粗体。
// 反过来，<strong>、<em>、<del> 这类 GitHub 会渲染的 HTML 标签，这里也显示出对应的样式，标签本身变淡。

import UIKit
import MarkdownCore

/// 整篇文档里「不做行内解析」的区间：围栏代码块和开头的 YAML 头。每次文本变化后重新扫描（O(n)）。
struct BlockMap {
    private(set) var codeRanges: [NSRange] = []

    init(text: String) {
        let content = text as NSString
        var location = 0
        var lineNumber = 0
        var fenceStart: Int?
        var fenceMarker = ""
        var inFrontMatter = false

        while location < content.length {
            let lineRange = content.lineRange(for: NSRange(location: location, length: 0))
            let line = content.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)

            if lineNumber == 0, line == "---" {
                inFrontMatter = true
                fenceStart = 0
            } else if inFrontMatter {
                if line == "---" || line == "..." {
                    codeRanges.append(NSRange(location: 0, length: NSMaxRange(lineRange)))
                    inFrontMatter = false
                    fenceStart = nil
                }
            } else if let start = fenceStart {
                if line.hasPrefix(fenceMarker), line.allSatisfy({ $0 == fenceMarker.first }) {
                    codeRanges.append(NSRange(location: start, length: NSMaxRange(lineRange) - start))
                    fenceStart = nil
                }
            } else if line.hasPrefix("```") || line.hasPrefix("~~~") {
                let marker = line.first!
                fenceMarker = String(line.prefix(while: { $0 == marker }))
                fenceStart = lineRange.location
            }
            location = NSMaxRange(lineRange)
            lineNumber += 1
        }
        // 没有闭合的围栏一直延伸到文末
        if let start = fenceStart { codeRanges.append(NSRange(location: start, length: content.length - start)) }
    }

    func isCode(at location: Int) -> Bool {
        // 区间按位置有序，二分查找
        var low = 0
        var high = codeRanges.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = codeRanges[mid]
            if location < range.location { high = mid - 1 } else if location >= NSMaxRange(range) { low = mid + 1 } else { return true }
        }
        return false
    }
}

struct MarkdownStyler {
    let style: SemanticStyle
    let baseFont: UIFont

    // 字体对象在这里建一次，之后每次套样式都复用。每次击键都重新创建字体，是可以省掉的开销。
    private let codeFont: UIFont
    private let boldFont: UIFont
    private let italicFont: UIFont
    private let headingFonts: [UIFont]   // 一到六级
    private let markupColor = UIColor.tertiaryLabel

    init(style: SemanticStyle, baseFont: UIFont = .preferredFont(forTextStyle: .body)) {
        self.style = style
        self.baseFont = baseFont
        codeFont = .monospacedSystemFont(ofSize: baseFont.pointSize * 0.94, weight: .regular)
        boldFont = Self.font(baseFont, adding: .traitBold)
        // 中文不做斜体（ADR-013）：苹方没有斜体字形，汉字会落到正体上，这正是想要的效果。
        // 不要为了让汉字变斜去加倾斜矩阵；倾斜属性（obliqueness）在 TextKit 2 下本来也不受支持。
        italicFont = Self.font(baseFont, adding: .traitItalic)
        headingFonts = (1...6).map { level in
            let size = baseFont.pointSize * CGFloat(style.headingScale(level: level))
            return style.showsLineNumbers
                ? .monospacedSystemFont(ofSize: size, weight: .bold)
                : .systemFont(ofSize: size, weight: .bold)
        }
    }

    private static func font(_ base: UIFont, adding trait: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(trait) else { return base }
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // 模式都是写死的常量，构造失败说明代码写错了
        try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }
    private static let heading = regex(#"^ {0,3}(#{1,6})(?=[ \t]|$)"#)
    private static let listMarker = regex(#"^[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?"#)
    private static let quote = regex(#"^[ \t]*>+"#)
    private static let codeSpan = regex(#"(`+)([^`\n]+?)\1"#)
    private static let strong = regex(#"(\*\*)(?=\S)(.+?)(?<=\S)\1"#)
    private static let emphasis = regex(#"(?<!\*)(\*)(?=[^\s*])([^*\n]+?)(?<=[^\s*])\1(?!\*)"#)
    private static let strike = regex(#"(~~)(?=\S)(.+?)(?<=\S)\1"#)
    private static let link = regex(#"(!?\[)([^\]\n]*)(\]\()([^)\n]*)(\))"#)
    private static let htmlTag = regex(#"</?[A-Za-z][^>\n]*>"#)
    /// 行内 HTML 的强调标签：格式栏在中文标点旁插的就是这些，插完要看得出效果。
    /// 第 1 组是标签名，第 2 组是内容；标签名不分大小写，可以带属性。嵌套时只认最外层（原型）。
    private static let htmlEmphasis = try! NSRegularExpression(
        pattern: #"<(strong|b|em|i|del|s|strike)(?:\s[^>\n]*)?>(.+?)</\1\s*>"#,
        options: [.caseInsensitive])

    /// paragraph 是一个段落的可变副本；location 是它在整篇文档里的起始位置（UTF-16）。
    func apply(to paragraph: NSMutableAttributedString, at location: Int, blocks: BlockMap) {
        let full = NSRange(location: 0, length: paragraph.length)
        paragraph.addAttributes([.font: baseFont, .foregroundColor: UIColor.label], range: full)

        if blocks.isCode(at: location) {
            paragraph.addAttributes([.font: codeFont, .foregroundColor: UIColor.secondaryLabel], range: full)
            return
        }
        let string = paragraph.string

        if let match = Self.heading.firstMatch(in: string, range: full) {
            let level = match.range(at: 1).length
            paragraph.addAttribute(.font, value: headingFonts[min(level, 6) - 1], range: full)
            paragraph.addAttribute(.foregroundColor, value: markupColor, range: match.range(at: 1))
            return
        }
        if let match = Self.quote.firstMatch(in: string, range: full) {
            paragraph.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: full)
            paragraph.addAttribute(.foregroundColor, value: markupColor, range: match.range)
        }
        if let match = Self.listMarker.firstMatch(in: string, range: full) {
            paragraph.addAttribute(.foregroundColor, value: UIColor.tintColor, range: match.range)
        }

        // 行内代码先处理，并记下范围，后面的规则跳过这些范围
        var codeSpans: [NSRange] = []
        for match in Self.codeSpan.matches(in: string, range: full) {
            codeSpans.append(match.range)
            paragraph.addAttributes([.font: codeFont, .backgroundColor: UIColor.secondarySystemFill], range: match.range)
            paragraph.addAttribute(.foregroundColor, value: markupColor, range: match.range(at: 1))
            let closing = NSRange(location: NSMaxRange(match.range) - match.range(at: 1).length, length: match.range(at: 1).length)
            paragraph.addAttribute(.foregroundColor, value: markupColor, range: closing)
        }
        func insideCode(_ range: NSRange) -> Bool {
            codeSpans.contains { NSIntersectionRange($0, range).length > 0 }
        }

        // 与 GitHub 的渲染保持一致：定界规则不成立（典型情况是紧邻中文标点）就保持原样，不显示成粗体。
        let ns = string as NSString
        func scalarBefore(_ offset: Int) -> Unicode.Scalar? {
            guard offset > 0, offset <= ns.length else { return nil }
            return ns.substring(with: ns.rangeOfComposedCharacterSequence(at: offset - 1)).unicodeScalars.last
        }
        func scalarAt(_ offset: Int) -> Unicode.Scalar? {
            guard offset >= 0, offset < ns.length else { return nil }
            return ns.substring(with: ns.rangeOfComposedCharacterSequence(at: offset)).unicodeScalars.first
        }
        func delimitersWork(_ match: NSTextCheckingResult) -> Bool {
            let inner = match.range(at: 2)
            return EmphasisRules.isLeftFlanking(before: scalarBefore(match.range.location), after: scalarAt(inner.location), rule: .spec029)
                && EmphasisRules.isRightFlanking(before: scalarBefore(NSMaxRange(inner)), after: scalarAt(NSMaxRange(match.range)), rule: .spec029)
        }
        func styleDelimited(_ regex: NSRegularExpression, _ body: (NSRange) -> Void) {
            for match in regex.matches(in: string, range: full) where !insideCode(match.range) && delimitersWork(match) {
                body(match.range(at: 2))
                let length = match.range(at: 1).length
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: NSRange(location: match.range.location, length: length))
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: NSRange(location: NSMaxRange(match.range) - length, length: length))
            }
        }
        styleDelimited(Self.strong) { paragraph.addAttribute(.font, value: boldFont, range: $0) }
        styleDelimited(Self.emphasis) { paragraph.addAttribute(.font, value: italicFont, range: $0) }
        styleDelimited(Self.strike) {
            paragraph.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: $0)
        }
        // 行内 HTML 的强调标签：内容按对应样式显示，标签本身在后面统一变淡。
        // <em>、<i> 用的是同一个斜体字体，汉字照样保持直立（ADR-013）。
        for match in Self.htmlEmphasis.matches(in: string, range: full) where !insideCode(match.range) {
            let content = match.range(at: 2)
            switch ns.substring(with: match.range(at: 1)).lowercased() {
            case "strong", "b": paragraph.addAttribute(.font, value: boldFont, range: content)
            case "em", "i": paragraph.addAttribute(.font, value: italicFont, range: content)
            default: paragraph.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: content)
            }
        }

        for match in Self.link.matches(in: string, range: full) where !insideCode(match.range) {
            paragraph.addAttribute(.foregroundColor, value: UIColor.link, range: match.range(at: 2))
            for index in [1, 3, 4, 5] {
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: match.range(at: index))
            }
        }
        for match in Self.htmlTag.matches(in: string, range: full) where !insideCode(match.range) {
            paragraph.addAttribute(.foregroundColor, value: markupColor, range: match.range)
        }
    }
}
