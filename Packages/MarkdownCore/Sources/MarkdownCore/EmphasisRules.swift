// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 格式栏的核心判断：给选区两侧加上 ** / * / ~~ 之后，CommonMark 会不会把它解析成强调？
// 不会的话（典型情况：定界符紧邻中文标点），改用 <strong> / <em> / <del>。
//
// 规则出处：CommonMark 规范「Emphasis and strong emphasis」一节的 left-flanking / right-flanking 定义。
// 哪些字算标点有两种口径，见 PunctuationRule。编辑区（InlineParser）和预览（Web/Preview/src/emphasis.mjs）都照 GitHub 的那种，
// 单元测试拿 GitHub 的真实渲染结果做对照（scripts/gen-github-fixtures.mjs 生成的 Tests/.../Fixtures/*.json）。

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

/// 判断开合的两种口径，主要差在哪些字算标点。
public enum PunctuationRule: Sendable {
    /// CommonMark 0.31：Unicode 一般类别 P 与 S，¥、℃ 这类符号也算。只有格式栏用，别的 Markdown 软件里也要生效
    case spec031
    /// GitHub 的实际判定（cmark-gfm，照 CommonMark 0.29）：标点是写死的一张表，¥、℃ 不算；扫 `*`、`_` 时当 `~` 不存在
    case spec029
}

public enum EmphasisRules {

    /// GitHub 当标点的字，十六进制区间。和预览的 `Web/Preview/src/emphasis.mjs` 里一字不差，两边的测试都拿 GitHub 的真实结果核对。
    /// GitHub 的表停在旧版 Unicode，不能换成系统的一般类别 P：新加的标点它不认，系统升级还会再变。
    private static let githubPunctuation: Set<UInt32> = {
        let table = """
            21-2F 3A-40 5B-60 7B-7E A1 A7 AB B6-B7 BB BF 37E 387 55A-55F 589-58A 5BE 5C0 5C3 5C6 5F3-5F4 609-60A 60C-60D 61B
            61E-61F 66A-66D 6D4 700-70D 7F7-7F9 830-83E 85E 964-965 970 AF0 DF4 E4F E5A-E5B F04-F12 F14 F3A-F3D F85 FD0-FD4
            FD9-FDA 104A-104F 10FB 1360-1368 1400 166D-166E 169B-169C 16EB-16ED 1735-1736 17D4-17D6 17D8-17DA 1800-180A 1944-1945
            1A1E-1A1F 1AA0-1AA6 1AA8-1AAD 1B5A-1B60 1BFC-1BFF 1C3B-1C3F 1C7E-1C7F 1CC0-1CC7 1CD3 2010-2027 2030-2043 2045-2051
            2053-205E 207D-207E 208D-208E 2308-230B 2329-232A 2768-2775 27C5-27C6 27E6-27EF 2983-2998 29D8-29DB 29FC-29FD
            2CF9-2CFC 2CFE-2CFF 2D70 2E00-2E2E 2E30-2E42 3001-3003 3008-3011 3014-301F 3030 303D 30A0 30FB A4FE-A4FF A60D-A60F
            A673 A67E A6F2-A6F7 A874-A877 A8CE-A8CF A8F8-A8FA A92E-A92F A95F A9C1-A9CD A9DE-A9DF AA5C-AA5F AADE-AADF AAF0-AAF1
            ABEB FD3E-FD3F FE10-FE19 FE30-FE52 FE54-FE61 FE63 FE68 FE6A-FE6B FF01-FF03 FF05-FF0A FF0C-FF0F FF1A-FF1B FF1F-FF20
            FF3B-FF3D FF3F FF5B FF5D FF5F-FF65 10100-10102 1039F 103D0 1056F 10857 1091F 1093F 10A50-10A58 10A7F 10AF0-10AF6
            10B39-10B3F 10B99-10B9C 11047-1104D 110BB-110BC 110BE-110C1 11140-11143 11174-11175 111C5-111C8 111CD 11238-1123D
            114C6 115C1-115C9 11641-11643 12470-12474 16A6E-16A6F 16AF5 16B37-16B3B 16B44 1BC9F
            """
        var all: Set<UInt32> = []
        for range in table.split(whereSeparator: \.isWhitespace) {
            let ends = range.split(separator: "-").compactMap { UInt32($0, radix: 16) }
            all.formUnion(ends[0]...ends[ends.count - 1])
        }
        return all
    }()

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
        guard rule == .spec031 else { return githubPunctuation.contains(scalar.value) }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }

    /// 判断一串定界符的开合时，看不看得见旁边这个字；看不见的跳过，再往外看一个。
    /// GitHub 扫 `*`、`_` 时当 `~` 不存在，扫 `~~` 时照常看。
    static func sees(_ scalar: Unicode.Scalar, from marker: Unicode.Scalar, rule: PunctuationRule) -> Bool {
        rule == .spec031 || marker == "~" || scalar != "~"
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

        let outside = (before: scalars[..<start], after: scalars[end...])
        let inside = scalars[start..<end]

        // 紧邻同种定界符时，定界符串会合并，规则复杂得多；保守地判为不可靠。
        let markerScalar = marker.rawValue.unicodeScalars.first!
        if outside.before.last == markerScalar || outside.after.first == markerScalar { return false }
        if inside.first == markerScalar || inside.last == markerScalar { return false }

        let sees = { Self.sees($0, from: markerScalar, rule: rule) }
        let outerBefore = outside.before.last(where: sees)
        let innerFirst = inside.first(where: sees)
        let innerLast = inside.last(where: sees)
        let outerAfter = outside.after.first(where: sees)

        // 换行在定界规则里算空白
        let before = outerBefore.flatMap { $0.properties.generalCategory == .control ? nil : $0 }
        let after = outerAfter.flatMap { $0.properties.generalCategory == .control ? nil : $0 }

        let canOpen = isLeftFlanking(before: before, after: innerFirst, rule: rule)
        let canClose = isRightFlanking(before: innerLast, after: after, rule: rule)
        return canOpen && canClose
    }

    /// 格式栏调用的入口。默认要求两种口径下都成立，才使用 Markdown 定界符：插出来的在 GitHub 和别的 Markdown 软件里都生效。
    public static func decision(for marker: InlineMarker, in text: String,
                                selection: Range<String.Index>,
                                rules: [PunctuationRule] = [.spec031, .spec029]) -> WrapDecision {
        let range = trimmed(selection, in: text)
        let ok = rules.allSatisfy { wrapsCorrectly(marker, in: text, selection: range, rule: $0) }
        return ok ? .markdown(marker.rawValue) : .html(tag: marker.htmlTag)
    }
}
