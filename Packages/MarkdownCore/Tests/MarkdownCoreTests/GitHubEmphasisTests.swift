// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
import Foundation
@testable import MarkdownCore

/// 编辑区里哪些 `*`、`_`、`~` 生效、哪些 `www.` 是网址，要和 GitHub 一样。答案是 scripts/gen-github-fixtures.mjs 向 GitHub 取回来的，
/// 预览用同一份（Web/Preview/test/emphasis.test.mjs）。
final class GitHubEmphasisTests: XCTestCase {

    private func fixture<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    /// 编辑区认出来的样子，写法和生成脚本的 `styled()` 一样：有样式的字圈成 `[样式:字]`，没生效的标记留在字里。
    private func styled(_ text: String) -> String {
        let spans = InlineParser.parseInlineOnly(text)
        var hidden = IndexSet()
        var styles = [Set<String>](repeating: [], count: text.utf16.count)
        for span in spans {
            let style: String
            switch span.kind {
            case .strong: style = "strong"
            case .emphasis: style = "em"
            case .strikethrough: style = "del"
            case .escape:
                hidden.insert(integersIn: Range(span.openMarkerRange)!)
                continue
            default: continue
            }
            hidden.insert(integersIn: Range(span.openMarkerRange)!)
            hidden.insert(integersIn: Range(span.closeMarkerRange)!)
            for offset in Range(span.contentRange)! { styles[offset].insert(style) }
        }

        var runs: [(styles: String, units: [UInt16])] = []
        for (offset, unit) in text.utf16.enumerated() where !hidden.contains(offset) {
            let name = styles[offset].sorted().joined(separator: "+")
            if runs.last?.styles == name { runs[runs.count - 1].units.append(unit) } else { runs.append((name, [unit])) }
        }
        return runs.map { run in
            let text = String(decoding: run.units, as: UTF16.self)
            return run.styles.isEmpty ? text : "[\(run.styles):\(text)]"
        }.joined()
    }

    private func check(_ cases: [(input: String, expected: String)], _ name: String, line: UInt = #line) {
        XCTAssertFalse(cases.isEmpty, name, line: line)
        let wrong = cases.filter { styled($0.input) != $0.expected }
        XCTAssertTrue(wrong.isEmpty, "\(name)：\(cases.count)条里有\(wrong.count)条和GitHub不一致\n" + wrong.prefix(12).map {
            "「\($0.input)」应为\($0.expected)，现在\(styled($0.input))"
        }.joined(separator: "\n"), line: line)
    }

    /// 符号、`~` 和 `~~`、`*` 和 `**` 混写、换行、网址两头的标记、随机串
    func testStyledCases() throws {
        let groups = try fixture("styled-cases", as: [String: [[String]]].self)
        XCTAssertEqual(groups.keys.sorted(), ["addressEdges", "lineBreaks", "nested", "random", "randomAddresses", "symbols", "tildes"])
        for (name, cases) in groups { check(cases.map { ($0[0], $0[1]) }, name) }
    }

    /// `www.` 开头的在哪里是网址、到哪儿为止
    func testWWWAddresses() throws {
        struct Case: Decodable {
            let input: String, github: [String], ours: [String]?
            init(from decoder: Decoder) throws {
                var row = try decoder.unkeyedContainer()
                input = try row.decode(String.self)
                github = try row.decode([String].self)
                // 有意和 GitHub 不一样的，原因写在生成脚本里
                ours = try row.decodeIfPresent([String].self)
            }
        }
        /// 整篇切好块再认，表格、标题里的也看得到
        func addresses(_ text: String) -> [(shown: String, url: String)] {
            var index = ParagraphIndex(text: text)
            let ns = text as NSString
            var all: [(String, String)] = [], at = 0
            while at < ns.length {
                let range = ns.paragraphRange(for: NSRange(location: at, length: 0))
                for span in index.parsedParagraph(text: ns.substring(with: range), at: range.location).spans {
                    guard case .autolink(let url) = span.kind, url.hasPrefix("http://www") else { continue }
                    all.append(((ns.substring(with: range) as NSString).substring(with: span.contentRange), url))
                }
                at = NSMaxRange(range)
            }
            return all
        }
        let cases = try fixture("www-cases", as: [Case].self)
        XCTAssertGreaterThan(cases.count, 1000)
        let wrong = cases.filter { c in addresses(c.input).map(\.shown) != (c.ours ?? c.github).map { c.input.contains("\\|") ? $0.replacingOccurrences(of: "|", with: "\\|") : $0 } }
        XCTAssertTrue(wrong.isEmpty, "\(cases.count)条里有\(wrong.count)条不对\n" + wrong.prefix(12).map {
            "「\($0.input)」应为\($0.ours ?? $0.github)，现在\(addresses($0.input).map(\.shown))"
        }.joined(separator: "\n"))
        // 长按打开、拷贝的地址补上协议；表格里的竖线照格子里的写
        XCTAssertEqual(addresses("甲 www.a.com/b 乙").map(\.url), ["http://www.a.com/b"])
        XCTAssertEqual(addresses("| 甲 |\n| --- |\n| www.a.com/a\\|b |").map(\.url), ["http://www.a.com/a|b"])
        XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("看 **www.a.com**，~完~"), "看 <strong><a href=\"http://www.a.com\">www.a.com</a></strong>，<del>完</del>")
    }

    func testFormatBarCombinations() throws {
        let styles = ["**": "strong", "*": "em", "~~": "del"]
        let cases = try fixture("emphasis-cases", as: [EmphasisRulesTests.Case].self)
        check(cases.map { c in
            let source = c.before + c.marker + c.inner + c.marker + c.after
            return (source, c.github ? "\(c.before)[\(styles[c.marker]!):\(c.inner)]\(c.after)" : source)
        }, "格式栏的各种组合")
    }

    /// 逐个码位问过 GitHub：标点表不跟系统的 Unicode 版本走
    func testPunctuationAndWhitespace() throws {
        struct Answers: Decodable {
            let asked, punctuation, whitespace: String
        }
        func codePoints(_ table: String) -> Set<UInt32> {
            table.split(separator: " ").reduce(into: []) { all, range in
                let ends = range.split(separator: "-").map { UInt32($0, radix: 16)! }
                all.formUnion(ends[0]...ends.last!)
            }
        }
        let answers = try fixture("punctuation", as: Answers.self)
        let (punctuation, whitespace) = (codePoints(answers.punctuation), codePoints(answers.whitespace))
        let asked = codePoints(answers.asked)
        XCTAssertGreaterThan(asked.count, 9000)
        let wrong = asked.sorted().filter { code in
            let scalar = Unicode.Scalar(code)!
            return EmphasisRules.isPunctuation(scalar, rule: .spec029) != punctuation.contains(code)
                || EmphasisRules.isWhitespace(scalar) != whitespace.contains(code)
        }
        XCTAssertTrue(wrong.isEmpty, wrong.map { String($0, radix: 16) }.joined(separator: " "))
        // 这三个挨着标记时有别的意思，接口问不出来；照 GitHub 的规则，ASCII 标点全算
        for scalar in "*\\~".unicodeScalars { XCTAssertTrue(EmphasisRules.isPunctuation(scalar, rule: .spec029)) }
    }

    func testRichTextFollowsGitHub() {
        XCTAssertEqual(RichTextHTMLRenderer.renderBodyFragment("价格**¥100**元，折后**“八折”**起。"), "价格<strong>¥100</strong>元，折后**“八折”**起。")
    }
}
