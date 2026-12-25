// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 语义化显示样式模块（ADR-002 / ADR-012 / ADR-013）：
//   · 消费 DocumentStructureModule 提供的 ParsedParagraph，不再在显示路径重复跑正则；
//   · 严格遵守编辑器的四条铁律：样式只加在显示副本、不碰 textStorage、行号开启时标题不放大、中文不做斜体；
//   · 区分排版属性缓存（字体/固定行高）与颜色配置，切换深浅色/OLED 时结构不动、排版缓存不动；
//   · 代码的底色这里只标记哪些字要，画在 CodeBackgroundModule；
//   · 正确叠合嵌套的粗体 + 斜体（***粗斜体***、**a *b* c**）以及标题/引用/列表内的行内样式。

import MarkdownCore
import UIKit

final class StylingModule: EditorModule {
    private unowned let textView: EditorTextView
    private unowned let structure: DocumentStructureModule

    private var preferences: EditorPreferences
    private var typography: TypographyCache
    /// 列表悬挂缩进的段落样式，按缩进宽度（取到 0.5pt）缓存，长文里不必每段都新建。
    private var hangingIndentStyles: [Int: NSParagraphStyle] = [:]
    /// 列表前缀宽度，按前缀文字缓存（前缀种类有限）。
    private var prefixWidthCache: [String: CGFloat] = [:]

    /// 排版属性缓存（仅在字号、行高倍数、行号开关或动态字体变化时重建）。
    private struct TypographyCache {
        let baseFont: UIFont
        let boldFont: UIFont
        let italicFont: UIFont
        let boldItalicFont: UIFont
        let codeFont: UIFont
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
            let base: UIFont = style.showsLineNumbers
                ? .monospacedSystemFont(ofSize: pointSize, weight: .regular)
                : .systemFont(ofSize: pointSize, weight: .regular)
            self.baseFont = base
            func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: base]).width }
            self.characterWidth = width("国")
            // 标点单独量、放在末尾量都只有半个字宽，要夹在中间量
            self.punctuationExcess = width("国，国") - width("国国国")
            self.boldFont = Self.font(base, adding: .traitBold)
            // 中文不做斜体（ADR-013）：系统斜体字体只影响西文，汉字落回苹方正体。
            self.italicFont = Self.font(base, adding: .traitItalic)
            self.boldItalicFont = Self.font(base, adding: [.traitBold, .traitItalic])
            self.codeFont = .monospacedSystemFont(ofSize: pointSize * CGFloat(style.codeFontScale), weight: .regular)

            let headings: [UIFont] = (1...6).map { level in
                let size = pointSize * CGFloat(style.headingScale(level: level))
                return style.showsLineNumbers
                    ? .monospacedSystemFont(ofSize: size, weight: .bold)
                    : .systemFont(ofSize: size, weight: .bold)
            }
            self.headingFonts = headings
            self.headingItalicFonts = headings.map { Self.font($0, adding: [.traitBold, .traitItalic]) }

            let multiple = CGFloat(style.lineHeightMultiple)
            let bodyHeight = (Self.systemBodyLineHeight(scaledTo: pointSize) * multiple).rounded()
            self.bodyParagraphStyle = Self.fixedLineHeight(bodyHeight)
            self.headingParagraphStyles = headings.map { font in
                let h = (Self.systemBodyLineHeight(scaledTo: font.pointSize) * multiple).rounded()
                return Self.fixedLineHeight(max(bodyHeight, h))
            }
        }

        private static func systemBodyLineHeight(scaledTo pointSize: CGFloat) -> CGFloat {
            let body = UIFont.preferredFont(forTextStyle: .body)
            return (body.lineHeight + body.leading) * pointSize / body.pointSize
        }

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
        textView.markedTextColor = { [weak self] in self?.compositionColor() }
        applyBaseTextViewProperties()
    }

    // 系统组字时会覆盖段落副本的颜色。只给临时的组字串着色，不改 typingAttributes，避免写进文本存储。
    private func compositionColor() -> UIColor? {
        guard let position = (textView.markedTextRange ?? textView.selectedTextRange)?.start else { return nil }
        let offset = textView.offset(from: textView.beginningOfDocument, to: position)
        guard let paragraph = structure.parsedParagraph(containingDocumentLocation: offset),
              case .blockquote(_, let marker, _, _) = paragraph.parsed.blockKind,
              offset >= paragraph.paragraphRange.location + NSMaxRange(marker),
              structure.lineIndex.zeroBasedLine(atUTF16Offset: offset)
                == structure.lineIndex.zeroBasedLine(atUTF16Offset: paragraph.paragraphRange.location)
        else { return nil }
        return .secondaryLabel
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
            hangingIndentStyles.removeAll()
            prefixWidthCache.removeAll()
        }
        applyBaseTextViewProperties(updatingFont: layoutChanged)
        if layoutChanged {
            // 字号、行高或行号变了，整篇重套显示属性；结构缓存（ParagraphIndex）完全复用，只重新生成显示副本
            structure.restyleEntireDocument()
        } else if old.theme != newPreferences.theme {
            // 仅切换深浅色时颜色由系统动态解析，只重套视口附近，避免长文滚动位置乱跳（审计第十节第 4 部分）
            structure.restyleVisibleViewport()
        }
    }

    func contentSizeCategoryDidChange() {
        typography = TypographyCache(preferences: preferences)
        hangingIndentStyles.removeAll()
        prefixWidthCache.removeAll()
        applyBaseTextViewProperties(updatingFont: true)
        structure.restyleEntireDocument()
    }

    private func applyBaseTextViewProperties(updatingFont: Bool = true) {
        // 字体只在字号或行号变化时设置：每次设 textView.font 都会让整篇重新排版
        if updatingFont || textView.font != typography.baseFont {
            textView.font = typography.baseFont
        }
        textView.lineHeightMultiple = CGFloat(preferences.lineHeightMultiple)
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

        // 2. 代码块（含 YAML 头）：整体圆角卡片，不做行内解析
        if case .codeBlock(let edges) = parsed.blockKind {
            paragraph.addAttributes([
                .font: typography.codeFont,
                .foregroundColor: UIColor.secondaryLabel,
                .mdCodeBlockEdges: edges.rawValue,
            ], range: full)
            return
        }

        // 3. 块级前缀样式
        var headingLevel: Int?
        switch parsed.blockKind {
        case .paragraph, .codeBlock:
            break

        case .thematicBreak:
            paragraph.addAttribute(.foregroundColor, value: markupColor, range: full)
            return

        case .setextUnderline:
            // Setext 标题的 `===` / `---` 下划线：和其他标记一样变淡
            paragraph.addAttribute(.foregroundColor, value: markupColor, range: full)
            return

        case .heading(let level, let markerRange, let closingRange):
            headingLevel = level
            let idx = min(max(1, level), 6) - 1
            paragraph.addAttribute(.font, value: typography.headingFonts[idx], range: full)
            paragraph.addAttribute(.paragraphStyle, value: typography.headingParagraphStyles[idx], range: full)
            // 行号模式下标题不放大，用主题色轻着色帮助区分层级
            if preferences.showsLineNumbers {
                paragraph.addAttribute(.foregroundColor, value: UIColor.tintColor, range: full)
            }
            paragraph.addAttribute(.foregroundColor, value: markupColor, range: markerRange)
            if let closingRange {
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: closingRange)
            }

        case .blockquote(_, let markerRange, let alert, let alertRange):
            paragraph.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: full)
            paragraph.addAttribute(.foregroundColor, value: markupColor, range: markerRange)
            if let alert, let alertRange {
                paragraph.addAttributes([
                    .font: typography.boldFont,
                    .foregroundColor: alertColor(for: alert),
                ], range: alertRange)
            }

        case .listItem(let markerRange, let checkboxRange, let isChecked):
            // 悬挂缩进：折行后的文字对齐到正文第一个字下方（段落样式加在整段上）
            if let contentStart = parsed.listContentStartUTF16, contentStart > 0, contentStart <= full.length {
                let prefix = (paragraph.string as NSString).substring(to: contentStart)
                paragraph.addAttribute(.paragraphStyle, value: hangingIndentStyle(forPrefix: prefix), range: full)
            }
            paragraph.addAttribute(.foregroundColor, value: UIColor.tintColor, range: markerRange)
            if let checkboxRange {
                paragraph.addAttribute(.foregroundColor, value: isChecked == true ? UIColor.systemGreen : UIColor.tintColor, range: checkboxRange)
                if isChecked == true {
                    let afterBox = NSMaxRange(checkboxRange)
                    if afterBox < full.length {
                        paragraph.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: NSRange(location: afterBox, length: full.length - afterBox))
                    }
                }
            }
        }

        guard !parsed.spans.isEmpty else { return }

        // 4. 叠合粗体与斜体标志（处理 ***粗斜体*** 和嵌套强调，避免后者覆盖前者）
        var boldRanges: [NSRange] = []
        var italicRanges: [NSRange] = []

        for span in parsed.spans {
            switch span.kind {
            case .escape:
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)

            case .codeSpan:
                paragraph.addAttribute(.font, value: typography.codeFont, range: span.wholeRange)
                paragraph.addAttribute(.mdInlineCode, value: true, range: span.contentRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)

            case .mathSpan:
                paragraph.addAttributes([
                    .font: typography.codeFont,
                    .foregroundColor: UIColor.secondaryLabel,
                ], range: span.wholeRange)
                paragraph.addAttribute(.mdInlineCode, value: true, range: span.contentRange)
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

            case .htmlCode, .htmlKeyboard:
                // <code>、<kbd>：内容用等宽字体和行内代码底色，标签本身变淡（规则 9）
                paragraph.addAttributes([
                    .font: typography.codeFont,
                    .mdInlineCode: true,
                ], range: span.contentRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)

            case .htmlInsert:
                // <ins>：GitHub 显示为下划线
                paragraph.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: span.contentRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)

            case .link(_, let isImage):
                // 链接属性不放进文本存储（ADR-002 / ADR-008）；编辑区点按/长按不误跳，编辑菜单里点「打开链接」
                paragraph.addAttribute(.foregroundColor, value: isImage ? UIColor.systemIndigo : UIColor.link, range: span.contentRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)

            case .autolink:
                paragraph.addAttribute(.foregroundColor, value: UIColor.link, range: span.contentRange)
                if span.openMarkerRange.length > 0 {
                    paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                }
                if span.closeMarkerRange.length > 0 {
                    paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)
                }
            }
        }

        // 5. 应用字体特征（保留代码段与公式段等宽字体不被强调覆盖）
        let codeRanges = parsed.spans.compactMap { span -> NSRange? in
            switch span.kind {
            case .codeSpan, .mathSpan: return span.wholeRange
            case .htmlCode, .htmlKeyboard: return span.contentRange
            default: return nil
            }
        }.sorted { $0.location < $1.location }

        // 灰底只垫内容，不垫标记（作者定）。它向两边各多出 CodeBackgroundModule.inlinePadding.width，给挨着的字（多半是标记）
        // 让出这点距离，灰底不压字。字距只加在显示副本上，文本里不插空格。用 tracking，不用 kern：标记前面是逗号、句号时，
        // 系统会把标点自带的半格空白挪到加了 kern 的标记后面，标记和灰底隔开一大截（iOS 27.3 模拟器）。
        // 前面是句末标点（字形靠左、右边本来就空着）、后面是开引号开括号（字形靠右、左边空着）时不用让
        let text = paragraph.string as NSString
        let padding = CodeBackgroundModule.inlinePadding.width
        let backgrounds = parsed.spans.compactMap { span -> NSRange? in
            switch span.kind {
            case .codeSpan, .mathSpan, .htmlCode, .htmlKeyboard: span.contentRange
            default: nil
            }
        }
        for code in backgrounds where code.length > 0 {
            if code.location > 0 {
                let before = text.rangeOfComposedCharacterSequence(at: code.location - 1)
                if !Self.isSpaceOrRoomyAfter(text.substring(with: before)) {
                    paragraph.addAttribute(.tracking, value: padding, range: before)
                }
            }
            let after = NSMaxRange(code)
            if after < text.length {
                let next = text.rangeOfComposedCharacterSequence(at: after)
                if !Self.isSpaceOrRoomyBefore(text.substring(with: next)) {
                    let last = text.rangeOfComposedCharacterSequence(at: after - 1)
                    paragraph.addAttribute(.tracking, value: padding, range: last)
                }
            }
        }

        func applyFont(_ font: UIFont, to range: NSRange) {
            guard range.length > 0 else { return }
            if codeRanges.isEmpty {
                paragraph.addAttribute(.font, value: font, range: range)
                return
            }
            // 按行内代码切分区间，避免覆盖代码字体
            var cursor = range.location
            let limit = NSMaxRange(range)
            for code in codeRanges where NSMaxRange(code) > cursor && code.location < limit {
                if code.location > cursor {
                    paragraph.addAttribute(.font, value: font, range: NSRange(location: cursor, length: code.location - cursor))
                }
                cursor = max(cursor, NSMaxRange(code))
            }
            if cursor < limit {
                paragraph.addAttribute(.font, value: font, range: NSRange(location: cursor, length: limit - cursor))
            }
        }

        if let level = headingLevel {
            let idx = min(max(1, level), 6) - 1
            for r in italicRanges {
                applyFont(typography.headingItalicFonts[idx], to: r)
            }
        } else {
            for r in boldRanges {
                applyFont(typography.boldFont, to: r)
            }
            for r in italicRanges {
                applyFont(typography.italicFont, to: r)
            }
            for b in boldRanges {
                for it in italicRanges {
                    let overlap = NSIntersectionRange(b, it)
                    if overlap.length > 0 {
                        applyFont(typography.boldItalicFont, to: overlap)
                    }
                }
            }
        }
    }

    /// 这个字后面本来就有空：空白、换行，或字形靠左的中文句末标点。
    private static func isSpaceOrRoomyAfter(_ character: String) -> Bool {
        character.allSatisfy(\.isWhitespace) || "，。、；：！？）」』》〉】〕".contains(character)
    }

    /// 这个字前面本来就有空：空白、换行，或字形靠右的中文开引号、开括号。
    private static func isSpaceOrRoomyBefore(_ character: String) -> Bool {
        character.allSatisfy(\.isWhitespace) || "（「『《〈【〔".contains(character)
    }

    /// 按列表前缀（缩进、标记、复选框和其后的空白）的实际宽度生成悬挂缩进样式，保留固定行高。
    private func hangingIndentStyle(forPrefix prefix: String) -> NSParagraphStyle {
        let width: CGFloat
        if let cached = prefixWidthCache[prefix] {
            width = cached
        } else {
            let measured = (prefix as NSString).size(withAttributes: [.font: typography.baseFont]).width
            width = measured
            if prefixWidthCache.count > 256 { prefixWidthCache.removeAll() }
            prefixWidthCache[prefix] = measured
        }
        // 过深的嵌套不再继续缩进，免得窄屏上正文被挤成一条（不按视图宽度算：离屏载入时宽度是 0）
        let clamped = min(width, 180)
        let key = Int((clamped * 2).rounded())
        if let style = hangingIndentStyles[key] { return style }
        let style = NSMutableParagraphStyle()
        style.setParagraphStyle(typography.bodyParagraphStyle)
        style.firstLineHeadIndent = 0
        style.headIndent = CGFloat(key) / 2
        hangingIndentStyles[key] = style
        return style
    }

    private func alertColor(for kind: GitHubAlertKind) -> UIColor {
        switch kind {
        case .note: return .systemBlue
        case .tip: return .systemGreen
        case .important: return .systemPurple
        case .warning: return .systemOrange
        case .caution: return .systemRed
        }
    }
}
