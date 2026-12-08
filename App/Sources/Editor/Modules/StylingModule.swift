// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 语义化显示样式模块（ADR-002 / ADR-012 / ADR-013）：
//   · 消费 DocumentStructureModule 提供的 ParsedParagraph，不再在显示路径重复跑正则；
//   · 严格遵守编辑器的四条铁律：样式只加在显示副本、不碰 textStorage、行号开启时标题不放大、中文不做斜体；
//   · 区分排版属性缓存（字体/固定行高）与颜色配置，切换深浅色/OLED 时结构不动、排版缓存不动；
//   · 正确叠合嵌套的粗体 + 斜体（***粗斜体***、**a *b* c**）以及标题/引用/列表内的行内样式。

import MarkdownCore
import UIKit

final class StylingModule: EditorModule {
    private unowned let textView: EditorTextView
    private unowned let structure: DocumentStructureModule

    private var preferences: EditorPreferences
    private var typography: TypographyCache
    private var fragmentProvider: LayoutFragmentProvider?
    private var originalLayoutDelegate: NSTextLayoutManagerDelegate?

    /// 排版属性缓存（仅在字号、行高倍数、行号开关或动态字体变化时重建）。
    private struct TypographyCache {
        let baseFont: UIFont
        let boldFont: UIFont
        let italicFont: UIFont
        let boldItalicFont: UIFont
        let codeFont: UIFont
        let headingFonts: [UIFont]
        let headingItalicFonts: [UIFont]
        let bodyParagraphStyle: NSParagraphStyle
        let headingParagraphStyles: [NSParagraphStyle]

        init(preferences: EditorPreferences) {
            let style = preferences.semanticStyle
            let pointSize = preferences.resolvedBodyPointSize

            // 排版使用不带文字样式的系统字体：preferredFont(forTextStyle: .body) 自带约 1.72pt 行距，
            // TextKit 2 会把它叠在固定行高之上，导致正文行比等宽代码行高（AGENTS.md 已知的坑）。
            let base: UIFont = style.showsLineNumbers
                ? .monospacedSystemFont(ofSize: pointSize, weight: .regular)
                : .systemFont(ofSize: pointSize, weight: .regular)
            self.baseFont = base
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

    func install() {
        if let layoutManager = textView.textLayoutManager {
            originalLayoutDelegate = layoutManager.delegate
            let provider = LayoutFragmentProvider(original: originalLayoutDelegate)
            fragmentProvider = provider
            layoutManager.delegate = provider
        }
        applyBaseTextViewProperties()
    }

    func teardown() {
        if let layoutManager = textView.textLayoutManager, fragmentProvider != nil {
            layoutManager.delegate = originalLayoutDelegate
        }
        fragmentProvider = nil
        originalLayoutDelegate = nil
    }

    func preferencesDidChange(_ newPreferences: EditorPreferences) {
        let old = preferences
        preferences = newPreferences
        let layoutChanged = newPreferences.requiresLayoutRebuild(comparedTo: old)
        if layoutChanged {
            typography = TypographyCache(preferences: newPreferences)
        }
        applyBaseTextViewProperties()
        if layoutChanged || old.usesOLEDBlack != newPreferences.usesOLEDBlack || old.theme != newPreferences.theme {
            // 结构缓存（ParagraphIndex）完全复用，仅重新生成显示副本
            structure.restyleEntireDocument()
        }
    }

    func contentSizeCategoryDidChange() {
        typography = TypographyCache(preferences: preferences)
        applyBaseTextViewProperties()
        structure.restyleEntireDocument()
    }

    private func applyBaseTextViewProperties() {
        textView.font = typography.baseFont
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

    var bodyPointSize: CGFloat {
        typography.baseFont.pointSize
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

        if preferences.usesOLEDBlack {
            paragraph.addAttribute(.mdUsesOLEDBlack, value: true, range: full)
        }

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
                paragraph.addAttributes([
                    .font: typography.codeFont,
                    .mdInlineCode: true,
                ], range: span.wholeRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.openMarkerRange)
                paragraph.addAttribute(.foregroundColor, value: markupColor, range: span.closeMarkerRange)

            case .mathSpan:
                paragraph.addAttributes([
                    .font: typography.codeFont,
                    .foregroundColor: UIColor.secondaryLabel,
                    .mdInlineCode: true,
                ], range: span.wholeRange)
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
        let codeRanges = parsed.spans.filter { $0.kind == .codeSpan || $0.kind == .mathSpan }.map(\.wholeRange)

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
