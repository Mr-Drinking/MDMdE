// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 语义化显示样式模块（ADR-002 / ADR-012 / ADR-013）：
//   · 消费 DocumentStructureModule 提供的 ParsedParagraph，不再在显示路径重复跑正则；
//   · 严格遵守编辑器的四条铁律：样式只加在显示副本、不碰 textStorage、行号开启时标题不放大、中文不做斜体；
//   · 区分排版属性缓存（字体/固定行高）与颜色配置，切换深浅色/OLED 时结构不动、排版缓存不动；
//   · 代码、公式的内容换成等宽字体，标记和别的标记一样变淡；显示行号时全文都是等宽字体，不用换；
//   · 正确叠合嵌套的粗体 + 斜体（***粗斜体***、**a *b* c**）以及标题/引用/列表内的行内样式。

import MarkdownCore
import UIKit

final class StylingModule: EditorModule {
    private unowned let textView: EditorTextView
    private unowned let structure: DocumentStructureModule

    private var preferences: EditorPreferences
    private var typography: TypographyCache
    /// 列表里各种缩进的段落样式，长文里不必每段都新建。`first`、`rest` 是首行和折行以后从哪儿起，`tabs` 是制表位挪多少。
    private struct Indent: Hashable { let lineHeight, first, rest, tabs: CGFloat }
    private var indentStyles: [Indent: NSParagraphStyle] = [:]
    /// 列表前缀宽度，按前缀文字缓存（前缀种类有限）。
    private var prefixWidthCache: [String: CGFloat] = [:]

    /// 各种文字的颜色，照 VS Code 的默认主题（作者定）：浅色 Light 2026，深色 Dark 2026。
    /// 标记一律变灰，做完的待办、删掉的字也是灰的；正文、背景跟系统。
    enum Palette {
        /// 标题、行内代码
        static let blue = color(0x0550AE, dark: 0x79C0FF)
        /// 链接、图片
        static let navy = color(0x0A3069, dark: 0xA5D6FF)
        /// 引用
        static let green = color(0x116329, dark: 0x7EE787)
        /// 列表的标记
        static let orange = color(0x953800, dark: 0xFFA657)
        /// 主题里函数、关键字的颜色，提示块用
        static let purple = color(0x8250DF, dark: 0xD2A8FF)
        static let red = color(0xCF222E, dark: 0xFF7B72)

        private static func color(_ light: Int, dark: Int) -> UIColor {
            UIColor { @Sendable traits in
                let hex = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
            }
        }
    }

    /// 排版属性缓存（仅在字号、行号开关或动态字体变化时重建）。
    /// 字重照预览（作者定）：标题和加粗是半粗（600），提示块的标题是中等（500），别处是常规。
    private struct TypographyCache {
        let baseFont: UIFont
        /// 列表的编号：正文的字体，数字换成等宽的，位数一样的编号才一样宽。
        let numberFont: UIFont
        let boldFont: UIFont
        /// `> [!NOTE]` 这类提示块的标题
        let alertTitleFont: UIFont
        let italicFont: UIFont
        let boldItalicFont: UIFont
        /// 各种字体里的代码换成哪种：等宽的，大小、粗细、斜不斜都不变。显示行号时文字本来就是等宽的，不换，是空的。
        private let codeFonts: [UIFont: UIFont]
        /// 一个汉字排下来多宽。系统字体里的汉字用界面版苹方，做得比字号窄，17 号字是 16.85，不等于字号。
        let characterWidth: CGFloat
        /// 夹在汉字中间的逗号比汉字宽多少。句号、顿号、冒号这些都一样；引号、括号成对时反而窄。
        let punctuationExcess: CGFloat
        let headingFonts: [UIFont]
        let headingItalicFonts: [UIFont]
        let bodyParagraphStyle: NSParagraphStyle
        let headingParagraphStyles: [NSParagraphStyle]

        init(preferences: EditorPreferences) {
            let style = preferences.semanticStyle
            let pointSize = preferences.resolvedBodyPointSize

            // 排版使用不带文字样式的系统字体：preferredFont(forTextStyle: .body) 自带约 1.72pt 行距，
            // TextKit 2 会把它叠在固定行高之上，导致正文行比等宽代码行高（docs/pitfalls.md）。
            // 中文不做斜体（ADR-013）：系统斜体字体只影响西文，汉字落回苹方正体。
            var codeFonts: [UIFont: UIFont] = [:]
            func text(_ size: CGFloat, _ weight: UIFont.Weight, isItalic: Bool = false) -> UIFont {
                func slanted(_ font: UIFont) -> UIFont { isItalic ? Self.font(font, adding: .traitItalic) : font }
                if style.showsLineNumbers { return slanted(.monospacedSystemFont(ofSize: size, weight: weight)) }
                let font = slanted(.systemFont(ofSize: size, weight: weight))
                codeFonts[font] = slanted(.monospacedSystemFont(ofSize: size, weight: weight))
                return font
            }
            let base = text(pointSize, .regular)
            self.baseFont = base
            self.numberFont = style.showsLineNumbers ? base : .monospacedDigitSystemFont(ofSize: pointSize, weight: .regular)
            self.alertTitleFont = text(pointSize, .medium)
            func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: base]).width }
            self.characterWidth = width("国")
            // 标点单独量、放在末尾量都只有半个字宽，要夹在中间量
            self.punctuationExcess = width("国，国") - width("国国国")
            self.boldFont = text(pointSize, .semibold)
            self.italicFont = text(pointSize, .regular, isItalic: true)
            self.boldItalicFont = text(pointSize, .semibold, isItalic: true)

            let headings = (1...6).map { text(pointSize * CGFloat(style.headingScale(level: $0)), .semibold) }
            self.headingFonts = headings
            self.headingItalicFonts = headings.map { text($0.pointSize, .semibold, isItalic: true) }
            self.codeFonts = codeFonts

            self.bodyParagraphStyle = Self.fixedLineHeight(CGFloat(SemanticStyle.lineHeight(bodySize: Double(pointSize))))
            self.headingParagraphStyles = (1...6).map {
                Self.fixedLineHeight(CGFloat(style.headingLineHeight(level: $0, bodySize: Double(pointSize))))
            }
        }

        /// 用 `font` 的文字里，代码用什么字体。
        func codeFont(in font: UIFont) -> UIFont { codeFonts[font] ?? font }

        private static func fixedLineHeight(_ height: CGFloat) -> NSParagraphStyle {
            let para = NSMutableParagraphStyle()
            para.minimumLineHeight = height
            para.maximumLineHeight = height
            return para
        }

        private static func font(_ base: UIFont, adding traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
            let combined = base.fontDescriptor.symbolicTraits.union(traits)
            guard let desc = base.fontDescriptor.withSymbolicTraits(combined) else { return base }
            return UIFont(descriptor: desc, size: base.pointSize)
        }
    }

    init(textView: EditorTextView, structure: DocumentStructureModule, preferences: EditorPreferences) {
        self.textView = textView
        self.structure = structure
        self.preferences = preferences
        self.typography = TypographyCache(preferences: preferences)
    }

    /// 正文里一个汉字的宽度、夹在中间的标点比它宽多少，正文那一栏照着排成网格（`MarkdownCore.ReadingColumn`）。
    var characterWidth: CGFloat { typography.characterWidth }
    var punctuationExcess: CGFloat { typography.punctuationExcess }

    func install() {
        textView.markedTextColor = { [weak self] in self?.compositionColor(of: $0) }
        applyBaseTextViewProperties()
    }

    /// 组字串打进去以后是什么颜色；和正文一样时是 nil。系统组字时会覆盖段落副本的颜色，要另外给它着色。
    /// 只给临时的组字串着色，不改 typingAttributes，避免写进文本存储。
    private func compositionColor(of marked: String) -> UIColor? {
        guard let range = textView.markedTextRange ?? textView.selectedTextRange else { return nil }
        let start = textView.offset(from: textView.beginningOfDocument, to: range.start)
        // 借属性字符串来换，从头到尾都是系统字符串。用 `replacingCharacters` 会来回转码，百万字敲一个字母多花 9 毫秒，这样是 1 毫秒
        let text = NSMutableAttributedString(string: textView.textStorage.string)
        text.replaceCharacters(in: NSRange(location: start, length: textView.offset(from: range.start, to: range.end)), with: marked)
        let paragraph = text.mutableString.paragraphRange(for: NSRange(location: start, length: 0))
        let shown = NSMutableAttributedString(string: text.mutableString.substring(with: paragraph))
        var index = ParagraphIndex(text: text.mutableString as String)
        applyStyle(parsed: index.parsedParagraph(text: shown.string, at: paragraph.location), to: shown)
        let color = shown.attribute(.foregroundColor, at: start - paragraph.location, effectiveRange: nil) as? UIColor
        return color == .label ? nil : color
    }

    func teardown() {
        textView.markedTextColor = nil
    }

    func preferencesDidChange(_ newPreferences: EditorPreferences) {
        let old = preferences
        preferences = newPreferences
        let layoutChanged = newPreferences.requiresLayoutRebuild(comparedTo: old)
        if layoutChanged {
            typography = TypographyCache(preferences: newPreferences)
            indentStyles.removeAll()
            prefixWidthCache.removeAll()
        }
        applyBaseTextViewProperties(updatingFont: layoutChanged)
        if layoutChanged {
            // 字号或行号变了，整篇重套显示属性；结构缓存（ParagraphIndex）完全复用，只重新生成显示副本
            structure.restyleEntireDocument()
        } else if old.theme != newPreferences.theme {
            // 仅切换深浅色时颜色由系统动态解析，只重套视口附近，避免长文滚动位置乱跳（审计第十节第 4 部分）
            structure.restyleVisibleViewport()
        }
    }

    func contentSizeCategoryDidChange() {
        typography = TypographyCache(preferences: preferences)
        indentStyles.removeAll()
        prefixWidthCache.removeAll()
        applyBaseTextViewProperties(updatingFont: true)
        structure.restyleEntireDocument()
    }

    private func applyBaseTextViewProperties(updatingFont: Bool = true) {
        // 字体只在字号或行号变化时设置：每次设 textView.font 都会让整篇重新排版
        if updatingFont || textView.font != typography.baseFont {
            textView.font = typography.baseFont
        }
        textView.bodyLineHeight = typography.bodyParagraphStyle.minimumLineHeight
        textView.overrideUserInterfaceStyle = preferences.theme.uiStyle
        switch preferences.theme {
        case .system: textView.keyboardAppearance = .default
        case .light: textView.keyboardAppearance = .light
        case .dark: textView.keyboardAppearance = .dark
        }
        updateBackgroundColor()
    }

    func updateBackgroundColor() {
        textView.backgroundColor = EditorPreferences.editorBackgroundColor(usesOLEDBlack: preferences.usesOLEDBlack)
    }

    // MARK: - NSTextContentStorageDelegate 显示副本生成

    func makeDisplayParagraph(from storage: NSTextStorage, range: NSRange) -> NSTextParagraph? {
        guard range.length > 0 else { return nil }
        let raw = storage.attributedSubstring(from: range)
        let mutable = NSMutableAttributedString(attributedString: raw)
        let parsed = structure.parsedParagraph(text: mutable.string, at: range.location)
        applyStyle(parsed: parsed, to: mutable)
        return NSTextParagraph(attributedString: mutable)
    }

    private func applyStyle(parsed: ParsedParagraph, to paragraph: NSMutableAttributedString) {
        let full = NSRange(location: 0, length: paragraph.length)
        let markupColor = UIColor.tertiaryLabel

        // 1. 段落默认基线样式（固定行高必须加在整段上）
        paragraph.addAttributes([
            .font: typography.baseFont,
            .foregroundColor: UIColor.label,
            .paragraphStyle: typography.bodyParagraphStyle,
        ], range: full)

        // 2. 代码块（含 YAML 头、公式块）：不做行内解析
        if case .codeBlock(let markerRanges) = parsed.blockKind {
            paragraph.addAttribute(.font, value: typography.codeFont(in: typography.baseFont), range: full)
            for range in markerRanges { paragraph.addAttribute(.foregroundColor, value: markupColor, range: range) }
            styleLineStart(of: parsed, in: paragraph)
            return
        }

        // 3. 块级样式。引用里的字先都上引用的颜色，标题这些再盖上去
        if parsed.isQuoted { paragraph.addAttribute(.foregroundColor, value: Palette.green, range: full) }
        var headingLevel: Int?
        switch parsed.blockKind {
        case .paragraph, .codeBlock:
            break

        case .thematicBreak, .setextUnderline:
            // 分隔线、下划线式标题的 `===`、`---`：和其他标记一样变淡
            paragraph.addAttribute(.foregroundColor, value: markupColor, range: full)

        case .heading(let level, let markerRange, let closingRange):
            headingLevel = level
            let idx = min(max(1, level), 6) - 1
            paragraph.addAttribute(.font, value: typography.headingFonts[idx], range: full)
            paragraph.addAttribute(.paragraphStyle, value: typography.headingParagraphStyles[idx], range: full)
            paragraph.addAttribute(.foregroundColor, value: Palette.blue, range: full)
            paragraph.addAttribute(.foregroundColor, value: markupColor, range: markerRange)
            if let closingRange {
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: closingRange)
            }

        case .blockquote(_, _, let alert, let alertRange):
            if let alert, let alertRange {
                paragraph.addAttributes([
                    .font: typography.alertTitleFont,
                    .foregroundColor: alertColor(for: alert),
                ], range: alertRange)
            }

        case .listItem(_, let checkboxRange, let isChecked):
            // 做完的待办，方框连同后面的字都变灰
            if isChecked == true, let checkboxRange {
                paragraph.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: NSRange(location: checkboxRange.location, length: full.length - checkboxRange.location))
            }
        }
        styleLineStart(of: parsed, in: paragraph)

        guard !parsed.spans.isEmpty else { return }

        // 4. 颜色和划线逐个加，字体先记下范围：粗体、斜体、代码会互相嵌套（***粗斜体***），后者不能盖掉前者
        var boldRanges: [NSRange] = []
        var italicRanges: [NSRange] = []
        var codeRanges: [NSRange] = []

        for span in parsed.spans {
            switch span.kind {
            case .escape, .angledCode:
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)

            case .codeSpan, .mathSpan, .htmlCode, .htmlKeyboard:
                // 反引号、$ 跟着内容用等宽字体；<code>、<kbd> 的标签不跟。公式和代码块一样，不另上色
                codeRanges.append(span.kind == .codeSpan || span.kind == .mathSpan ? span.wholeRange : span.contentRange)
                if span.kind != .mathSpan { paragraph.addAttribute(.foregroundColor, value: Palette.blue, range: span.contentRange) }
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)

            case .strong, .htmlStrong:
                boldRanges.append(span.contentRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)

            case .emphasis, .htmlEmphasis:
                italicRanges.append(span.contentRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)

            case .strikethrough, .htmlStrikethrough:
                paragraph.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: span.contentRange)
                paragraph.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: span.contentRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)

            case .htmlTag:
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.wholeRange)

            case .htmlInsert:
                // <ins>：GitHub 显示为下划线
                paragraph.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: span.contentRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)

            case .link:
                // 链接属性不放进文本存储（ADR-002 / ADR-008）；编辑区点按/长按不误跳，编辑菜单里点「打开链接」
                paragraph.addAttribute(.foregroundColor, value: Palette.navy, range: span.contentRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)

            case .autolink:
                paragraph.addAttribute(.foregroundColor, value: Palette.navy, range: span.contentRange)
                if span.openMarkerRange.length > 0 {
                    paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                }
                if span.closeMarkerRange.length > 0 {
                    paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)
                }
            }
        }

        // 5. 字体。代码放在最后：把所在文字的字体换成等宽的，粗细、斜不斜就都跟着
        if let level = headingLevel {
            let idx = min(max(1, level), 6) - 1
            for r in italicRanges {
                paragraph.addAttribute(.font, value: typography.headingItalicFonts[idx], range: r)
            }
        } else {
            for r in boldRanges {
                paragraph.addAttribute(.font, value: typography.boldFont, range: r)
            }
            for r in italicRanges {
                paragraph.addAttribute(.font, value: typography.italicFont, range: r)
            }
            for b in boldRanges {
                for it in italicRanges {
                    paragraph.addAttribute(.font, value: typography.boldItalicFont, range: NSIntersectionRange(b, it))
                }
            }
        }
        for r in codeRanges {
            paragraph.enumerateAttribute(.font, in: r) { font, part, _ in
                if let font = font as? UIFont { paragraph.addAttribute(.font, value: typography.codeFont(in: font), range: part) }
            }
        }
    }

    /// 行首的标记和列表的缩进，整段的字体、行高定了以后再加。`>` 和别的标记一样变淡，列表的标记有自己的颜色。
    private func styleLineStart(of parsed: ParsedParagraph, in paragraph: NSMutableAttributedString) {
        for marker in parsed.containerMarkers {
            paragraph.addAttribute(.foregroundColor, value: marker.kind == .list ? Palette.orange : UIColor.tertiaryLabel, range: marker.range)
        }
        // 折行后的文字对齐到正文第一个字下方。编号比同一个列表里最宽的窄多少，这一项的每一行就往右挪多少，正文都从同一条竖线开始（ADR-002）
        let prefix = NSRange(location: 0, length: min(parsed.listContentStartUTF16 ?? 0, paragraph.length))
        let hanging = width(ofPrefix: (paragraph.string as NSString).substring(with: prefix))
        let quotes = parsed.containerMarkers.filter { $0.kind == .quote }
        /// 一共挪多少，其中整行一起挪的是多少，各个 `>` 后面空出多少
        var shift: CGFloat = 0, lineShift: CGFloat = 0, spaces: [NSRange: CGFloat] = [:]
        for gap in parsed.numberGaps {
            let own = width(ofPrefix: gap.prefix), extra = gap.widest.reduce(own) { max($0, width(ofPrefix: $1)) } - own
            shift += extra
            // 列表外面有引用的，那一层的 `>` 不动
            if let quote = quotes.prefix(gap.quotes).last { spaces[quote.range, default: 0] += extra } else { lineShift += extra }
        }
        guard hanging + shift > 0, let style = paragraph.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle else { return }
        paragraph.addAttribute(.font, value: typography.numberFont, range: prefix)
        for (range, space) in spaces { paragraph.addAttribute(.tracking, value: space, range: range) }
        paragraph.addAttribute(
            .paragraphStyle, value: indented(style, first: lineShift, rest: shift + hanging, tabs: shift), range: NSRange(location: 0, length: paragraph.length)
        )
    }

    /// 列表前缀（缩进、标记、复选框和其后的空白）的实际宽度。
    private func width(ofPrefix prefix: String) -> CGFloat {
        if let cached = prefixWidthCache[prefix] { return cached }
        let width = (prefix as NSString).size(withAttributes: [.font: typography.numberFont]).width
        if prefixWidthCache.count > 256 { prefixWidthCache.removeAll() }
        prefixWidthCache[prefix] = width
        return width
    }

    /// 换成首行从 `first`、折行以后从 `rest` 起，行高不变。
    private func indented(_ style: NSParagraphStyle, first: CGFloat, rest: CGFloat, tabs: CGFloat) -> NSParagraphStyle {
        // 过深的嵌套不再继续缩进，免得窄屏上正文被挤成一条（不按视图宽度算：离屏载入时宽度是 0）
        let indent = Indent(lineHeight: style.minimumLineHeight, first: min(first, 180), rest: min(rest, 180), tabs: min(tabs, 180))
        if let cached = indentStyles[indent] { return cached }
        let indented = NSMutableParagraphStyle()
        indented.setParagraphStyle(style)
        indented.firstLineHeadIndent = indent.first
        indented.headIndent = indent.rest
        // 制表位从栏的左边数，不会跟着首行缩进、字距走。不一起挪，用 Tab 缩进的那几行就留在原处
        indented.tabStops = style.tabStops.map { NSTextTab(textAlignment: $0.alignment, location: $0.location + indent.tabs) }
        if indentStyles.count > 256 { indentStyles.removeAll() }
        indentStyles[indent] = indented
        return indented
    }

    private func alertColor(for kind: GitHubAlertKind) -> UIColor {
        switch kind {
        case .note: return Palette.blue
        case .tip: return Palette.green
        case .important: return Palette.purple
        case .warning: return Palette.orange
        case .caution: return Palette.red
        }
    }
}
