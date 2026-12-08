// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 格式栏的核心判断：给选区两侧加上 ** / * / ~~ 之后，CommonMark 会不会把它解析成强调？
// 不会的话（典型情况：定界符紧邻中文标点），改用 <strong> / <em> / <del>。
//
// 规则出处：CommonMark 规范「Emphasis and strong emphasis」一节的 left-flanking / right-flanking 定义。
// 单元测试用 markdown-it 的实际渲染结果做对照（Tests/.../Fixtures/emphasis-cases.json）。

public enum InlineMarker: String, CaseIterable, Sendable {
    case strong = "**"
    case emphasis = "*"
    case strikethrough = "~~"

    public var htmlTag: String {
        switch self {
        case .strong: return "strong"
        case .emphasis: return "em"
        case .strikethrough: return "del"
        }
    }
}

public enum WrapDecision: Equatable, Sendable {
    /// 用 Markdown 定界符包裹
    case markdown(String)
    /// 定界符会失效，改用这个 HTML 标签
    case html(tag: String)
}

/// 「标点」的两种口径。
public enum PunctuationRule: Sendable {
    /// CommonMark 0.31：Unicode 一般类别 P 与 S（markdown-it 14 及以后）
    case spec031
    /// CommonMark 0.29 / cmark-gfm：ASCII 标点，加 Unicode 一般类别 P
    case spec029
}

public enum EmphasisRules {

    /// 行首、行尾（nil）按空白处理。
    static func isWhitespace(_ scalar: Unicode.Scalar?) -> Bool {
        guard let scalar else { return true }
        switch scalar.value {
        case 0x09, 0x0A, 0x0C, 0x0D: return true
        default: return scalar.properties.generalCategory == .spaceSeparator
        }
    }

    static func isPunctuation(_ scalar: Unicode.Scalar?, rule: PunctuationRule) -> Bool {
        guard let scalar else { return false }
        let category = scalar.properties.generalCategory
        switch category {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation:
            return true
        case .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            // 0.29 只把 ASCII 范围内的符号（$ + < = > ^ ` | ~）算作标点
            return rule == .spec031 || scalar.isASCII
        default:
            return false
        }
    }

    public static func isLeftFlanking(before: Unicode.Scalar?, after: Unicode.Scalar?,
                                      rule: PunctuationRule = .spec031) -> Bool {
        if isWhitespace(after) { return false }
        if !isPunctuation(after, rule: rule) { return true }
        return isWhitespace(before) || isPunctuation(before, rule: rule)
    }

    public static func isRightFlanking(before: Unicode.Scalar?, after: Unicode.Scalar?,
                                       rule: PunctuationRule = .spec031) -> Bool {
        if isWhitespace(before) { return false }
        if !isPunctuation(before, rule: rule) { return true }
        return isWhitespace(after) || isPunctuation(after, rule: rule)
    }

    /// 选区两端如果带空白，先收缩掉：定界符贴着空白一定失效。
    public static func trimmed(_ selection: Range<String.Index>, in text: String) -> Range<String.Index> {
        var lower = selection.lowerBound
        var upper = selection.upperBound
        while lower < upper, text[lower].isWhitespace { lower = text.index(after: lower) }
        while lower < upper, text[text.index(before: upper)].isWhitespace { upper = text.index(before: upper) }
        return lower..<upper
    }

    /// 包裹之后能否被解析成强调。selection 应当已经收缩过空白，且在同一个段落内。
    public static func wrapsCorrectly(_ marker: InlineMarker, in text: String,
                                      selection: Range<String.Index>, rule: PunctuationRule) -> Bool {
        guard !selection.isEmpty else { return true }
        let scalars = text.unicodeScalars
        let start = selection.lowerBound.samePosition(in: scalars) ?? selection.lowerBound
        let end = selection.upperBound.samePosition(in: scalars) ?? selection.upperBound

        let outerBefore: Unicode.Scalar? = start > scalars.startIndex ? scalars[scalars.index(before: start)] : nil
        let innerFirst: Unicode.Scalar? = scalars[start]
        let innerLast: Unicode.Scalar? = scalars[scalars.index(before: end)]
        let outerAfter: Unicode.Scalar? = end < scalars.endIndex ? scalars[end] : nil

        // 紧邻同种定界符时，定界符串会合并，规则复杂得多；保守地判为不可靠。
        let markerScalar = marker.rawValue.unicodeScalars.first!
        if outerBefore == markerScalar || outerAfter == markerScalar { return false }
        if innerFirst == markerScalar || innerLast == markerScalar { return false }

        // 换行在定界规则里算空白
        let before = outerBefore.flatMap { $0.properties.generalCategory == .control ? nil : $0 }
        let after = outerAfter.flatMap { $0.properties.generalCategory == .control ? nil : $0 }

        let canOpen = isLeftFlanking(before: before, after: innerFirst, rule: rule)
        let canClose = isRightFlanking(before: innerLast, after: after, rule: rule)
        return canOpen && canClose
    }

    /// 格式栏调用的入口。默认要求两种标点口径下都成立，才使用 Markdown 定界符。
    public static func decision(for marker: InlineMarker, in text: String,
                                selection: Range<String.Index>,
                                rules: [PunctuationRule] = [.spec031, .spec029]) -> WrapDecision {
        let range = trimmed(selection, in: text)
        let ok = rules.allSatisfy { wrapsCorrectly(marker, in: text, selection: range, rule: $0) }
        return ok ? .markdown(marker.rawValue) : .html(tag: marker.htmlTag)
    }

    /// 直接给出替换后的文本，便于测试和简单调用。
    public static func wrap(_ marker: InlineMarker, in text: String, selection: Range<String.Index>) -> String {
        let range = trimmed(selection, in: text)
        let inner = text[range]
        let wrapped: String
        switch decision(for: marker, in: text, selection: range) {
        case .markdown(let delimiter): wrapped = delimiter + inner + delimiter
        case .html(let tag): wrapped = "<\(tag)>" + inner + "</\(tag)>"
        }
        return text.replacingCharacters(in: range, with: wrapped)
    }
}

extension String {
    fileprivate func replacingCharacters(in range: Range<String.Index>, with replacement: String) -> String {
        var copy = self
        copy.replaceSubrange(range, with: replacement)
        return copy
    }
}
