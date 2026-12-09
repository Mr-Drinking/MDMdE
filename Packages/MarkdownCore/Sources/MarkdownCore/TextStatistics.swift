// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// CJK 字数统计：汉字、假名、谚文逐字计数，其余文字按词计数。

public struct TextStatistics: Equatable, Sendable {
    /// 汉字、假名、谚文、注音的个数
    public var cjkCharacters = 0
    /// 非 CJK 的词数（连续的字母或数字算一个词）
    public var latinWords = 0
    /// 不含空白的字符数
    public var characters = 0
    /// 含空白的字符数
    public var charactersIncludingSpaces = 0
    /// 总行数（按 `\n` 计数，空文本为 0）
    public var lines = 0
    /// 非空段落数
    public var paragraphs = 0

    public init(
        cjkCharacters: Int = 0,
        latinWords: Int = 0,
        characters: Int = 0,
        charactersIncludingSpaces: Int = 0,
        lines: Int = 0,
        paragraphs: Int = 0
    ) {
        self.cjkCharacters = cjkCharacters
        self.latinWords = latinWords
        self.characters = characters
        self.charactersIncludingSpaces = charactersIncludingSpaces
        self.lines = lines
        self.paragraphs = paragraphs
    }

    /// 中文写作习惯的「字数」：CJK 字符数加西文词数
    public var words: Int { cjkCharacters + latinWords }

    /// 预计阅读时间（秒）：按中文约 400 字/分钟、西文约 220 词/分钟估算。
    public var estimatedReadingSeconds: Int {
        guard words > 0 else { return 0 }
        let minutes = Double(cjkCharacters) / 400.0 + Double(latinWords) / 220.0
        return max(1, Int((minutes * 60.0).rounded()))
    }
}

public enum WordCounter {

    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: return true // 汉字
        case 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return true    // 假名
        case 0xAC00...0xD7A3, 0x1100...0x11FF: return true                                      // 谚文
        case 0x3100...0x312F: return true                                                       // 注音
        default: return false
        }
    }

    static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        if isCJK(scalar) { return false }
        let p = scalar.properties
        return p.isAlphabetic || p.generalCategory == .decimalNumber
    }

    public static func count(_ text: String) -> TextStatistics {
        var stats = TextStatistics()
        var inWord = false
        var previous: Unicode.Scalar?
        let scalars = Array(text.unicodeScalars)

        for (i, scalar) in scalars.enumerated() {
            if isCJK(scalar) {
                stats.cjkCharacters += 1
                inWord = false
            } else if isWordScalar(scalar) {
                if !inWord { stats.latinWords += 1; inWord = true }
            } else if inWord, i + 1 < scalars.count, isWordScalar(scalars[i + 1]) {
                // 词内部的连接符：don't、state-of-the-art、3.14、1,000
                let isDigitPair = previous?.properties.generalCategory == .decimalNumber
                    && scalars[i + 1].properties.generalCategory == .decimalNumber
                let joinsLetters = scalar == "'" || scalar == "\u{2019}" || scalar == "-" || scalar == "_"
                let joinsDigits = (scalar == "." || scalar == ",") && isDigitPair
                if !(joinsLetters || joinsDigits) { inWord = false }
            } else {
                inWord = false
            }
            previous = scalar
        }
        for ch in text {
            stats.charactersIncludingSpaces += 1
            if !ch.isWhitespace { stats.characters += 1 }
        }
        if !text.isEmpty {
            var lineCount = 1
            var currentLineHasNonWhitespace = false
            var inParagraph = false
            var idx = 0
            while idx < scalars.count {
                let scalar = scalars[idx]
                if scalar == "\n" || scalar == "\r" {
                    if scalar == "\r", idx + 1 < scalars.count, scalars[idx + 1] == "\n" {
                        idx += 1
                    }
                    lineCount += 1
                    if !currentLineHasNonWhitespace {
                        inParagraph = false
                    }
                    currentLineHasNonWhitespace = false
                } else if !scalar.properties.isWhitespace {
                    if !inParagraph {
                        stats.paragraphs += 1
                        inParagraph = true
                    }
                    currentLineHasNonWhitespace = true
                }
                idx += 1
            }
            stats.lines = lineCount
        }
        return stats
    }
}
