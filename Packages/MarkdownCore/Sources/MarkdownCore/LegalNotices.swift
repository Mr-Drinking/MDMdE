// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 「法律信息」页用到的纯逻辑：把按固定列宽硬折行的许可证全文还原成自然段；把仓库里的 Markdown 法律文本
// （LINKING-EXCEPTION.md、TRADEMARKS.md）切成标题、段落、列表项；解码构建脚本（scripts/third-party-notices.mjs）
// 生成的第三方声明清单。

import Foundation

/// 许可证全文多半在 70～80 列处硬折行，原样放进窄屏会折成一长一短。这里把段内的折行接回去，交给界面按屏幕宽度重新折行。
/// 只改空白，不改任何文字。
public enum HardWrapText {

    /// 还原自然段。
    /// - 换行符统一成 LF（按 Unicode 标量处理：Swift 里 "\r\n" 是一个字符）；
    /// - 空行分段，连续的空行算一个；
    /// - 段内一行接到上一行后面，当且仅当上一行够长（不短于折行宽度的 75%），这一行不是新的列表项，
    ///   且两行都不是版权行（以 Copyright、COPYRIGHT、© 开头；句中折到行首的小写 copyright 不算）。长度含行首缩进。
    ///   以「- 」「* 」「• 」开头的行总是新的列表项；以「1. 」「(a) 」「b) 」之类开头的行，上一行以句末标点结束时才算，
    ///   因为句中折行也可能恰好以「7.  This requirement」开头（GPLv3 第 5 条）；
    ///   折行宽度取段内各行（后面还有下一行的那些）里 100 列以内最长的一行；不到 40 列，当作没有硬折行，只分段、不接行。
    ///   不用「下一行的首词放不放得下」来判断：Apache-2.0 的原文在 70～77 列之间参差折行，那样判断会漏接；
    /// - 接行时去掉行首空白，用一个空格连接（任一边是中日韩文字或全角标点时不加空格，中西文间距交给系统排版）；
    ///   不接的行保留换行，同样去掉行首空白。
    public static func unwrap(_ text: String) -> String {
        let lines = splitLines(text).map(trimmingTrailingWhitespace)
        let width = wrapWidth(of: lines)
        var paragraphs: [String] = []
        var current = ""
        var previous: String?
        for line in lines {
            let content = trimmingLeadingWhitespace(line)
            if content.isEmpty {
                if !current.isEmpty { paragraphs.append(current) }
                current = ""
                previous = nil
                continue
            }
            if let previous {
                let startsItem = startsWithBullet(content) || (startsWithEnumerator(content) && endsClause(previous))
                if let width, previous.count * 4 >= width * 3, !startsItem, !isCopyrightLine(content),
                   !isCopyrightLine(trimmingLeadingWhitespace(previous)) {
                    current += joiner(after: current, before: content) + content
                } else {
                    current += "\n" + content
                }
            } else {
                current = content
            }
            previous = line
        }
        if !current.isEmpty { paragraphs.append(current) }
        return paragraphs.joined(separator: "\n\n")
    }

    /// 段内各行（后面紧跟非空行的那些）里 100 列以内最长的一行；不到 40 列返回 nil（没有硬折行）。
    static func wrapWidth(of lines: [String]) -> Int? {
        var width = 0
        for (i, line) in lines.enumerated() where i + 1 < lines.count {
            guard !isBlank(line), !isBlank(lines[i + 1]) else { continue }
            let n = line.count
            if n <= 100, n > width { width = n }
        }
        return width >= 40 ? width : nil
    }

    /// 「- 」「* 」「• 」「+ 」
    static func startsWithBullet(_ s: String) -> Bool {
        let c = Array(s.prefix(2))
        return c.count == 2 && "-*•+".contains(c[0]) && c[1].isWhitespace
    }

    /// 「1. 」「12) 」「(a) 」「(iv) 」「a) 」「b. 」
    static func startsWithEnumerator(_ s: String) -> Bool {
        let c = Array(s.prefix(8))
        guard let first = c.first else { return false }
        func spaceAt(_ i: Int) -> Bool { i < c.count && c[i].isWhitespace }
        var i = 0
        while i < c.count, i < 3, c[i].isASCII, c[i].isNumber { i += 1 }
        if i > 0 { return i < c.count && (c[i] == "." || c[i] == ")") && spaceAt(i + 1) }
        if first == "(" {
            var j = 1
            while j < c.count, j <= 4, c[j].isASCII, c[j].isLetter || c[j].isNumber { j += 1 }
            return j > 1 && j < c.count && c[j] == ")" && spaceAt(j + 1)
        }
        if first.isASCII, first.isLetter, c.count > 1, c[1] == "." || c[1] == ")" { return spaceAt(2) }
        return false
    }

    /// 以句末或分句的标点结束
    static func endsClause(_ s: String) -> Bool {
        guard let last = s.last else { return false }
        return ".:;!?。：；！？".contains(last)
    }

    static func isCopyrightLine(_ s: String) -> Bool {
        s.hasPrefix("Copyright") || s.hasPrefix("COPYRIGHT") || s.hasPrefix("©")
    }

    /// 接行用的分隔：任一边是中日韩文字或全角标点时不加空格（中西文间距交给系统排版），否则一个空格
    static func joiner(after left: String, before right: String) -> String {
        guard let a = left.unicodeScalars.last, let b = right.unicodeScalars.first else { return "" }
        return isCJKOrFullwidth(a) || isCJKOrFullwidth(b) ? "" : " "
    }

    static func isCJKOrFullwidth(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x303F, 0xFF00...0xFFEF: return true // 中日韩标点、全角字符
        default: return WordCounter.isCJK(scalar)
        }
    }

    static func isBlank(_ s: String) -> Bool {
        s.unicodeScalars.allSatisfy { $0.properties.isWhitespace }
    }

    static func trimmingLeadingWhitespace(_ s: String) -> String {
        String(s.unicodeScalars.drop { $0.properties.isWhitespace })
    }

    static func trimmingTrailingWhitespace(_ s: String) -> String {
        var scalars = Substring(s).unicodeScalars
        while let last = scalars.last, last.properties.isWhitespace { scalars.removeLast() }
        return String(scalars)
    }

    /// 按 LF、CRLF、CR 分行。
    static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var line = String.UnicodeScalarView()
        var afterCR = false
        for scalar in text.unicodeScalars {
            if afterCR {
                afterCR = false
                if scalar == "\n" { continue }
            }
            if scalar == "\n" || scalar == "\r" {
                lines.append(String(line))
                line = String.UnicodeScalarView()
                afterCR = scalar == "\r"
            } else {
                line.append(scalar)
            }
        }
        lines.append(String(line))
        return lines
    }
}

/// 仓库里的 Markdown 法律文本切成块，交给界面逐块显示。只认这几份文本用到的写法：
/// `#` 标题、`- ` / `* ` 列表项、空行分段、`---` 分隔线（丢掉）；段内折行接回去（规则同 `HardWrapText.joiner`）。
/// 行内写法（加粗、代码、链接）原样留在 `text` 里，由界面用系统的行内 Markdown 解析。
public enum LegalMarkdown {

    public struct Block: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case heading(level: Int)
            case paragraph
            case bullet
        }

        public var kind: Kind
        public var text: String
    }

    public static func blocks(_ markdown: String) -> [Block] {
        var blocks: [Block] = []
        var current: Block?
        func flush() {
            if let block = current, !block.text.isEmpty { blocks.append(block) }
            current = nil
        }
        for raw in HardWrapText.splitLines(markdown) {
            let line = HardWrapText.trimmingTrailingWhitespace(raw)
            let content = HardWrapText.trimmingLeadingWhitespace(line)
            let indent = line.count - content.count
            if content.isEmpty || isThematicBreak(content) {
                flush()
                continue
            }
            if indent < 4, let level = headingLevel(content) {
                flush()
                let title = HardWrapText.trimmingLeadingWhitespace(String(content.dropFirst(level)))
                blocks.append(Block(kind: .heading(level: level), text: title))
                continue
            }
            if indent < 4, HardWrapText.startsWithBullet(content), content.first != "•" {
                flush()
                current = Block(kind: .bullet, text: HardWrapText.trimmingLeadingWhitespace(String(content.dropFirst(2))))
                continue
            }
            if var block = current {
                block.text += HardWrapText.joiner(after: block.text, before: content) + content
                current = block
            } else {
                current = Block(kind: .paragraph, text: content)
            }
        }
        flush()
        return blocks
    }

    /// 「# 」到「###### 」
    static func headingLevel(_ s: String) -> Int? {
        let hashes = s.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = s.dropFirst(hashes)
        return rest.isEmpty || rest.first == " " ? hashes : nil
    }

    /// 「---」「***」「___」（可以夹空格）
    static func isThematicBreak(_ s: String) -> Bool {
        let marks = s.filter { $0 != " " }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }
}

/// 第三方声明清单（`dist/third-party-notices.json`）。字段与 scripts/third-party-notices.mjs 的输出一一对应。
public struct ThirdPartyNotices: Decodable, Equatable, Sendable {

    public struct Component: Decodable, Equatable, Sendable, Identifiable {
        /// 包里的一份许可证文本：文件名（从上游补的会注明出处）和全文
        public struct LicenseText: Decodable, Equatable, Sendable {
            public let file: String
            public let text: String
        }

        public let name: String
        public let version: String
        /// 选用的许可证（SPDX 标识）；双许可时是选中的那一项
        public let license: String
        /// package.json 里写的原文，比如「(MPL-2.0 OR Apache-2.0)」
        public let licenseExpression: String
        /// 来源网址，可能为空
        public let homepage: String
        /// 出现在产物的哪些文件里
        public let files: [String]
        public let texts: [LicenseText]

        public var id: String { "\(name)@\(version)" }

        /// 双许可时注明原文
        public var licenseDescription: String {
            license == licenseExpression ? license : "\(license)（原文 \(licenseExpression)，选用 \(license)）"
        }
    }

    /// 生成它的构建脚本
    public let generator: String
    public let components: [Component]

    public static func decode(_ data: Data) throws -> ThirdPartyNotices {
        try JSONDecoder().decode(ThirdPartyNotices.self, from: data)
    }
}
