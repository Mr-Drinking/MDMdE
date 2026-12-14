// 原型用的简化高亮：逐段落用正则套样式，标记字符保留但变淡。
// 它不是最终的扫描器，只用来验证「段落级、只影响显示」这条技术路线和性能量级。
// 加粗 / 斜体 / 删除线会先用 MarkdownCore 的定界规则判断：GitHub 不会渲染的，这里也不显示成粗体。
// 反过来，<strong>、<em>、<del> 这类 GitHub 会渲染的 HTML 标签，这里也显示出对应的样式，标签本身变淡。

import UIKit
import MarkdownCore

// 代码块区间（CodeBlockMap）在 MarkdownCore 里，有单元测试。

struct MarkdownStyler {
    let style: SemanticStyle
    let baseFont: UIFont

    // 字体对象在这里建一次，之后每次套样式都复用。每次击键都重新创建字体，是可以省掉的开销。
    private let codeFont: UIFont
    private let boldFont: UIFont
    private let italicFont: UIFont
    private let headingFonts: [UIFont]   // 一到六级
    private let markupColor = UIColor.tertiaryLabel
    /// 行高。段落只认第一个字符上的段落样式，所以加在整段上（见 docs/pitfalls.md）。
    /// 用固定行高（最小、最大行高相等），不用行高倍数：倍数乘的是每行自己的自然高度，等宽字体比正文矮约 7%，
    /// 段落一变成代码就整体变矮，下面的内容跟着挪（2026-12-06 模拟器上量到 24.3 点对 26.1 点）。
    /// 正文字体也不能带文字样式，原因见 systemBodyLineHeight(scaledTo:)。
    private let paragraphStyle: NSParagraphStyle
    /// 各级标题的行高。字号比正文大的标题行要更高，不能用正文的固定行高（会叠字）。
    private let headingParagraphStyles: [NSParagraphStyle]

    /// 实验用的开关（第 11、14 题），见 SpikeExperiments.swift。
    let options: SpikeOptions

    init(style: SemanticStyle, baseFont: UIFont = .preferredFont(forTextStyle: .body), options: SpikeOptions = SpikeOptions()) {
        self.style = style
        self.options = options
        // 第 11 题的试验代码：选了「回退列表首位放苹方简体」时，每个字体都换成带回退列表的版本
        let fallback = { (font: UIFont) in Self.applying(options.cjkFallback, to: font) }
        self.baseFont = fallback(baseFont)
        // 代码与正文同一字号（SemanticStyle.codeFontScale），否则段落变成代码时行高变化，下面的内容会挪动
        codeFont = fallback(.monospacedSystemFont(ofSize: baseFont.pointSize * CGFloat(style.codeFontScale), weight: .regular))
        boldFont = fallback(Self.font(baseFont, adding: .traitBold))
        // 中文不做斜体（ADR-013）：苹方没有斜体字形，汉字会落到正体上，这正是想要的效果。
        // 不要为了让汉字变斜去加倾斜矩阵；倾斜属性（obliqueness）在 TextKit 2 下本来也不受支持。
        italicFont = fallback(Self.font(baseFont, adding: .traitItalic))
        headingFonts = (1...6).map { level in
            let size = baseFont.pointSize * CGFloat(style.headingScale(level: level))
            return fallback(style.showsLineNumbers
                ? .monospacedSystemFont(ofSize: size, weight: .bold)
                : .systemFont(ofSize: size, weight: .bold))
        }
        // 正文、行内代码、代码块都用同一个固定行高 = 系统正文的标准行高 × 行高倍数；标题按字号等比放大。
        let multiple = CGFloat(style.lineHeightMultiple)
        let bodyLineHeight = (Self.systemBodyLineHeight(scaledTo: baseFont.pointSize) * multiple).rounded()
        paragraphStyle = Self.fixedLineHeight(bodyLineHeight)
        headingParagraphStyles = headingFonts.map { font in
            let height = (Self.systemBodyLineHeight(scaledTo: font.pointSize) * multiple).rounded()
            return Self.fixedLineHeight(max(bodyLineHeight, height))
        }
    }

    /// 系统正文的标准行高：正文文字样式字体的行高加上它自带的行距（默认字号下约 22 点），按字号等比换算。
    /// 行高倍数 1.0 就是这个高度。
    ///
    /// 排版本身要用不带文字样式的字体（由控制器传进来）：带文字样式的正文字体（preferredFont）自带约 1.72 点行距，
    /// TextKit 2 会把它加在固定行高之上，而等宽的代码字体没有，正文行就比代码行高（2026-12-06 量到 27.72 点对 26 点）。
    private static func systemBodyLineHeight(scaledTo pointSize: CGFloat) -> CGFloat {
        let body = UIFont.preferredFont(forTextStyle: .body)
        return (body.lineHeight + body.leading) * pointSize / body.pointSize
    }

    private static func fixedLineHeight(_ height: CGFloat) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = height
        paragraph.maximumLineHeight = height
        return paragraph
    }

    private static func font(_ base: UIFont, adding trait: UIFontDescriptor.SymbolicTraits) -> UIFont {
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(trait) else { return base }
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }

    /// 第 11 题的试验代码：给字体指定回退列表，汉字固定落到苹方简体上（README 里原来那段代码）。
    /// 回退描述符只写字体族名就够了：CoreText 会按原字体配粗细，加粗和标题落在 PingFangSC-Semibold（2026-12-06 模拟器上记录）。
    /// 结论是不采用这个做法，改为给显示副本标语言，见 README 第 11 题。
    private static func applying(_ fallback: CJKFallback, to font: UIFont) -> UIFont {
        guard fallback == .pingFangSC else { return font }
        let cjk = UIFontDescriptor(fontAttributes: [.family: "PingFang SC"])
        let descriptor = font.fontDescriptor.addingAttributes([.cascadeList: [cjk]])
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    /// 实验记录用：各个字体（第 11、15 题看汉字落在哪个回退字体上）。
    var probeFonts: [(name: String, font: UIFont)] {
        [("正文", baseFont), ("加粗", boldFont), ("斜体", italicFont), ("一级标题", headingFonts[0]), ("代码", codeFont)]
    }

    /// 第 14 题的试验代码：找出 Markdown 链接，返回链接文字的范围、整个链接的范围和网址。
    static func links(in string: String, range: NSRange? = nil) -> [(text: NSRange, whole: NSRange, url: URL)] {
        let ns = string as NSString
        let searchRange = range ?? NSRange(location: 0, length: ns.length)
        return link.matches(in: string, range: searchRange).compactMap { match in
            guard let url = URL(string: ns.substring(with: match.range(at: 4))) else { return nil }
            return (match.range(at: 2), match.range, url)
        }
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
    func apply(to paragraph: NSMutableAttributedString, at location: Int, blocks: CodeBlockMap) {
        let full = NSRange(location: 0, length: paragraph.length)
        paragraph.addAttributes([.font: baseFont, .foregroundColor: UIColor.label, .paragraphStyle: paragraphStyle], range: full)
        // 第 11 题的试验代码：字体不变，只标上语言，看 CoreText 会不会按语言挑回退字体
        if options.cjkFallback == .language {
            paragraph.addAttribute(.languageIdentifier, value: "zh-Hans", range: full)
        }

        if let block = blocks.range(containing: location) {
            // 圆角卡片由 CodeBackgroundLayoutFragment 画，这里只标明段落在卡片的上边、下边还是中间
            var edges: CodeBlockEdges = []
            if location == block.location { edges.insert(.top) }
            if location + paragraph.length >= NSMaxRange(block) { edges.insert(.bottom) }
            paragraph.addAttributes([.font: codeFont, .foregroundColor: UIColor.secondaryLabel,
                                     .codeBlockEdges: edges.rawValue], range: full)
            return
        }
        let string = paragraph.string

        if let match = Self.heading.firstMatch(in: string, range: full) {
            let level = match.range(at: 1).length
            paragraph.addAttribute(.font, value: headingFonts[min(level, 6) - 1], range: full)
            paragraph.addAttribute(.paragraphStyle, value: headingParagraphStyles[min(level, 6) - 1], range: full)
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
            // 圆角底色由 CodeBackgroundLayoutFragment 画；系统的背景色属性只能画直角
            paragraph.addAttributes([.font: codeFont, .inlineCode: true], range: match.range)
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
            // 第 14 题的试验代码：只在显示副本上加链接属性，文本存储不动（ADR-002）
            if options.linkMode == .display, let url = URL(string: ns.substring(with: match.range(at: 4))) {
                paragraph.addAttribute(.link, value: url, range: match.range(at: 2))
            }
            for index in [1, 3, 4, 5] {
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: match.range(at: index))
            }
        }
        for match in Self.htmlTag.matches(in: string, range: full) where !insideCode(match.range) {
            paragraph.addAttribute(.foregroundColor, value: markupColor, range: match.range)
        }
    }
}
