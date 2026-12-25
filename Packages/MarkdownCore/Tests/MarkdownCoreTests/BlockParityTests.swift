// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 编辑区切的块和预览一样。答案当场跑预览的解析器取，不存成文件：`Web/Preview/dist/links.js` 和预览页用的是同一份 `src/markdown.mjs`，
// 升级 markdown-it、改了解析规则，重新生成产物以后这里就按新的比，不会因为忘了重新取答案而漏掉；随机文稿也不限于存下来的那几篇。
#if canImport(JavaScriptCore)
import JavaScriptCore
import XCTest
@testable import MarkdownCore

final class BlockParityTests: XCTestCase {
    private static let repository = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardizedFileURL

    /// 预览切成的块，一篇一组，一块一行：种类、套了几层、在几层引用里、起止行、里面的字。
    private static let listing = #"""
    (texts) => {
      const { md } = MDLinks;
      const names = {
        front_matter: 'frontMatter', table_open: 'table', tr_open: 'tableRow', code_block: 'code', fence: 'fence', blockquote_open: 'blockquote',
        math_block: 'math', hr: 'hr', ordered_list_open: 'ol', bullet_list_open: 'ul', list_item_open: 'li',
        footnote_reference_open: 'footnote', reference_definition: 'reference', html_block: 'html', paragraph_open: 'paragraph',
      };
      return JSON.stringify(texts.map((source) => {
        const text = source.replace(/\r\n?/g, '\n').replace(/\0/g, '\uFFFD'), tokens = [];
        md.block.parse(text, md, {}, tokens);
        let quotes = 0;
        return tokens.flatMap((token, i) => {
          if (token.type === 'blockquote_close') quotes -= 1;
          const name = token.type === 'heading_open' ? token.tag : names[token.type];
          if (!name) return [];
          let words = '', level = token.level;
          if (token.type === 'heading_open' || token.type === 'paragraph_open') words = tokens[i + 1].content;
          if (['fence', 'code_block', 'html_block'].includes(token.type)) words = token.content.replace(/\n+$/, '');
          if (token.type === 'math_block') words = token.content;
          if (token.type === 'front_matter') words = token.meta;
          if (token.type === 'footnote_reference_open') words = `[^${token.meta.label}]:`;
          if (token.type === 'ordered_list_open') words = String(token.attrGet('start') ?? 1);
          if (token.type === 'list_item_open') words = token.info + token.markup;
          if (token.type === 'tr_open') {
            const cells = [];
            for (let j = i + 1; tokens[j].type !== 'tr_close'; j++) if (tokens[j].type === 'inline') cells.push(tokens[j].content);
            words = cells.join('\u0001');
            level -= 1; // 中间多一层 thead、tbody
          }
          const line = `${name} ${level} ${quotes} ${token.map ? token.map.join('-') : '?'} ${words}`;
          if (token.type === 'blockquote_open') quotes += 1;
          return [line];
        });
      }));
    }
    """#

    /// 用预览的解析器跑 `script`，一篇交回一组字。
    private func preview(_ script: String, _ texts: [String]) throws -> [[String]] {
        let parser = Self.repository.appending(path: "Web/Preview/dist/links.js"), context = try XCTUnwrap(JSContext())
        context.evaluateScript(try String(contentsOf: parser, encoding: .utf8))
        let json = context.evaluateScript(script)?.call(withArguments: [texts]).toString()
        XCTAssertNil(context.exception, "\(context.exception!)")
        return try JSONDecoder().decode([[String]].self, from: Data(XCTUnwrap(json).utf8))
    }

    /// 编辑区切成的块，写法同上。
    private func editor(_ text: String) -> [String] {
        let units = text.utf16Units, document = BlockDocument(units: units)
        // 一项一个标记，次序和列表项一样
        var items = document.markers.filter { $0.kind == .list }[...], notes = document.markers.filter { $0.kind == .footnote }[...]
        func string(_ start: Int, _ end: Int) -> String { String(decoding: units[start..<end], as: UTF16.self).replacingOccurrences(of: "\0", with: "\u{FFFD}") }
        return document.blocks.map { block in
            let pieces = document.pieces[block.pieces].map { String(repeating: " ", count: $0.padding) + string($0.start, $0.end) }
            var name = "\(block.kind)", words = pieces.joined(separator: "\n"), lines = "\(block.start)-\(block.end)"
            switch block.kind {
            case .heading(let level), .underlinedHeading(let level): name = "h\(level)"
            case .tableRow: words = pieces.map { $0.replacingOccurrences(of: "\\|", with: "|") }.joined(separator: "\u{1}")
            // 末尾的空行两边都去掉：正好在文末时，预览交出来的少一个换行。有几行已经比过了
            case .codeBlock: (name, words) = ("code", Self.withoutTrailingNewlines(words))
            case .fence: (name, words) = ("fence", Self.withoutTrailingNewlines(words))
            case .html: words = Self.withoutTrailingNewlines(words)
            case .math(let hasDelimiters):
                name = "math"
                // 预览把头尾没有字的两截去掉
                if hasDelimiters, pieces.count > 1 {
                    let middle = pieces.count > 2 ? [pieces[1..<pieces.count - 1].joined(separator: "\n")] : []
                    words = ([pieces[0]] + middle + [pieces[pieces.count - 1]]).filter { !Self.trimmed($0).isEmpty }.joined(separator: "\n")
                }
                words = Self.trimmed(words)
            case .orderedList(let start): (name, words) = ("ol", "\(start)")
            case .bulletList: name = "ul"
            case .listItem:
                name = "li"
                words = items.popFirst().map { string($0.start, $0.end) } ?? "没有标记"
            case .footnote:
                words = notes.popFirst().map { string($0.start, $0.end) } ?? "没有标记"
                lines = "?" // 预览没有记脚注在哪几行
            case .reference: words = ""
            default: break
            }
            return "\(name) \(block.level) \(block.quotes) \(lines) \(words)"
        }
    }

    private static func withoutTrailingNewlines(_ text: String) -> String {
        var text = Substring(text)
        while text.last == "\n" { text.removeLast() }
        return String(text)
    }

    /// JavaScript 的 `trim()`。
    private static func trimmed(_ text: String) -> String {
        var scalars = Substring(text).unicodeScalars
        while let first = scalars.first, MathRules.isTrimmed(first) { scalars.removeFirst() }
        while let last = scalars.last, MathRules.isTrimmed(last) { scalars.removeLast() }
        return String(scalars)
    }

    private func check(_ texts: [(name: String, text: String)], against script: String = listing, _ editor: ((String) -> [String])? = nil) throws {
        let expected = try preview(script, texts.map(\.text)), editor = editor ?? self.editor
        var wrong: [(name: String, text: String, detail: String)] = []
        for ((name, text), expected) in zip(texts, expected) {
            let actual = editor(text)
            guard actual != expected else { continue }
            let at = zip(actual, expected).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(actual.count, expected.count)
            wrong.append((name, text, "第 \(at) 处\n  预览 \(expected.dropFirst(at).prefix(3))\n  这里 \(actual.dropFirst(at).prefix(3))"))
        }
        // 不能是两边都空着
        XCTAssertGreaterThan(expected.filter { !$0.isEmpty }.count * 3, texts.count)
        // 先看最短的
        let shown = wrong.sorted { $0.text.utf16.count < $1.text.utf16.count }.prefix(5).map { "\($0.name) \(String($0.text.prefix(400)).debugDescription) \($0.detail)" }
        XCTAssertEqual(wrong.count, 0, "\(texts.count) 篇里有 \(wrong.count) 篇不一样：\n" + shown.joined(separator: "\n"))
    }

    /// 仓库里的文稿，三种换行符各比一遍。
    func testDocumentsInThisRepository() throws {
        var texts: [(String, String)] = []
        for folder in ["samples", "docs", "Web/Preview", "."] {
            let root = Self.repository.appending(path: folder)
            let files = folder == "docs" ? FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
                : try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "md" {
                let text = try String(contentsOf: file, encoding: .utf8)
                for newline in ["\n", "\r\n", "\r"] { texts.append((file.lastPathComponent, text.replacingOccurrences(of: "\n", with: newline))) }
            }
        }
        XCTAssertGreaterThan(texts.count, 150)
        try check(texts)
    }

    /// 随机拼的文稿，专挑刁钻的写法。一个种子一篇。
    /// 重放一篇：MDMDE_BLOCKS_SEED=种子；改篇数：MDMDE_BLOCKS_SEQUENCES=n。
    func testRandomDocuments() throws {
        let environment = ["MDMDE_BLOCKS_SEQUENCES": "20000"].merging(ProcessInfo.processInfo.environment) { $1 }
        let seeds = SequenceRun.seeds("BLOCKS", environment: environment)
        // 分批交给脚本，篇数开得再多也不占内存
        for start in stride(from: seeds.lowerBound, through: seeds.upperBound, by: 20_000) {
            try check((start...min(start + 19_999, seeds.upperBound)).map { seed in
                var random = SeededGenerator(seed: seed)
                return ("种子 \(seed)", RandomMarkdown.document(using: &random))
            })
        }
    }

    // MARK: 块里面的强调

    /// 预览里加粗、斜体、划掉的字，和代码、公式，一处一行。
    private static let emphasis = #"""
    (texts) => JSON.stringify(texts.map((source) => {
      const found = [], open = [];
      const visit = (tokens) => {
        for (const token of tokens) {
          if (token.type === 'inline') { visit(token.children); continue; }
          const end = /^(strong|em|s)_close$/.exec(token.type);
          if (/^(strong|em|s)_open$/.test(token.type)) { found.push([token.tag, '']); open.push(found.at(-1)); continue; }
          if (end) { open.pop(); continue; }
          const words = ['softbreak', 'hardbreak'].includes(token.type) ? '\n' : token.type === 'html_inline' ? '' : token.content;
          if (token.type === 'code_inline') found.push(['code', words.replace(/\n/g, ' ')]);
          if (token.type.startsWith('math_inline')) found.push(['math', words]);
          for (const item of open) item[1] += words;
        }
      };
      visit(MDLinks.md.parse(source, {}).filter((token) => token.type === 'inline'));
      return found.map(([tag, words]) => `${tag} ${words.replace(/[\s\\]+/g, '')}`).sort();
    }))
    """#

    /// 编辑区里的，写法同上。像套样式时那样一段一段地问，跨行的再接起来。
    private func styled(_ text: String) -> [String] {
        var index = ParagraphIndex(text: text), found: [(tag: String, words: String)] = [], open: [Int] = [], start = 0
        let source = text as NSString
        while start < source.length {
            let range = source.paragraphRange(for: NSRange(location: start, length: 0)), line = source.substring(with: range) as NSString
            let parsed = index.parsedParagraph(text: line as String, at: start)
            // 接着上一行的几截，次序和上一行一样
            var continued = open[...], next: [Int] = []
            for span in parsed.spans {
                let tag: String
                switch span.kind {
                case .strong: tag = "strong"
                case .emphasis: tag = "em"
                case .strikethrough: tag = "s"
                case .codeSpan: tag = "code"
                case .mathSpan: tag = "math"
                default: continue
                }
                // 标记、标签、转义用的反斜杠不是字
                let marks = parsed.spans.filter { $0.kind != .codeSpan && $0.kind != .mathSpan || $0 != span }.filter {
                    span.kind != .codeSpan && span.kind != .mathSpan && NSIntersectionRange($0.wholeRange, span.contentRange).length > 0
                }.flatMap { [$0.openMarkerRange, $0.closeMarkerRange] + ($0.kind == .htmlTag ? [$0.wholeRange] : []) }
                var words = ""
                for offset in span.contentRange.location..<NSMaxRange(span.contentRange) where !marks.contains(where: { NSLocationInRange(offset, $0) }) {
                    words += String(decoding: [line.character(at: offset)], as: UTF16.self)
                }
                let item: Int
                if span.openMarkerRange.length == 0, let index = continued.popFirst() {
                    item = index
                    found[item].words += words
                } else {
                    item = found.count
                    found.append((tag, words))
                }
                if span.closeMarkerRange.length == 0 { next.append(item) }
            }
            open = next
            start = NSMaxRange(range)
        }
        let blanks = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\\"))
        return found.map { "\($0.tag) \($0.words.components(separatedBy: blanks).joined())" }.sorted()
    }

    /// 编辑区和预览强调的是同一些字：表格一格一格地看，引用里、列表里跨行的整段一起看，多少行都行。
    func testEmphasisCoversTheSameWords() throws {
        let long = "**从头" + (0..<60).map { "\n第\($0)行 *斜*" }.joined() + "\n到尾** 后面"
        try check([
            ("表格串格", "| 甲**“乙”**丙 | b | c |\n| - | - | - |\n| 甲**“乙”**丙 | d | e |\n| **f | g** | `h\\|i` |\n| *a\\|b* | $x$ | ~~y~~ | **多** |\n"),
            ("六十行", long), ("引用里", "> " + long.replacingOccurrences(of: "\n", with: "\n> ")), ("懒续行", "> **甲\n乙** 丙\n> 丁"),
            ("列表里", "- **甲\n  乙**\n\n  *丙\n  丁*\n1. ~~戊\n   己~~"), ("引用套列表", "> - **甲\n>   乙**\n> - `丙\n>   丁`"),
            ("分在两段", "**甲\n\n乙**"), ("隔着标题", "**甲\n# 乙**"), ("下划线式标题", "**甲\n乙**\n==="), ("HTML 块", "<div>\n**甲**\n</div>\n\n**乙**"),
            ("链接定义", "[a]: b \"**c**\"\n\n**乙**"), ("代码", "    **甲**\n\n> ```\n> **乙**\n> ```\n\n- 丙\n\n      **丁**"),
        ], against: Self.emphasis, styled)
    }

    /// 随机拼的，只用两边都认得一样的写法。重放一篇：MDMDE_EMPHASIS_SEED=种子；改篇数：MDMDE_EMPHASIS_SEQUENCES=n。
    func testRandomEmphasis() throws {
        let words = ["**", "**", "*", "~~", "`", "$x$", "甲", "乙", "“丙”", "a", " ", " ", "，", "\\*", "\\|", "|", "|"]
        let starts = ["", "", "", "> ", "> ", "- ", "  ", "| ", "# ", "    "], rows = ["|-|-|", "| - |", "===", "", "", "> "]
        let environment = ["MDMDE_EMPHASIS_SEQUENCES": "10000"].merging(ProcessInfo.processInfo.environment) { $1 }
        try check(SequenceRun.seeds("EMPHASIS", environment: environment).map { seed in
            var random = SeededGenerator(seed: seed)
            func phrase(_ words: [String], _ count: ClosedRange<Int>) -> String {
                (0..<Int.random(in: count, using: &random)).map { _ in words.randomElement(using: &random)! }.joined()
            }
            // 三篇里有一篇是表格，一格一格地拼，不然很难正好碰上
            let columns = Int.random(in: 2...3, using: &random), isTable = seed % 3 == 0
            let lines = (0..<Int.random(in: 1...7, using: &random)).map { index in
                if isTable { return index == 1 ? String(repeating: "|-", count: columns) + "|" : (0..<columns).map { _ in phrase(words.filter { $0 != "|" }, 1...4) }.joined(separator: "|") }
                if Int.random(in: 0..<5, using: &random) == 0 { return rows.randomElement(using: &random)! }
                return starts.randomElement(using: &random)! + phrase(words, 1...8)
            }
            return ("种子 \(seed)", lines.joined(separator: "\n"))
        }, against: Self.emphasis, styled)
    }

    /// 许多个不收尾的凑在一起，也不用每个都从头找到底。
    func testUnfinishedPiecesAreNotSlow() {
        for piece in ["\\[a\n", "$$a\n", "\\begin{align}\n", "\\begin{align}\n\n", "\\begin{align}\n\\begin{cases}\n", "<!--\n\n", "```\n~~~\n", "[a]: b \"\n", "[a\n", "> ", "- "] {
            let start = ContinuousClock.now
            _ = BlockDocument(units: String(repeating: piece, count: 20_000).utf16Units)
            XCTAssertLessThan(start.duration(to: .now), .seconds(1), piece.debugDescription)
        }
    }
}
#endif

/// 随机拼一篇文稿：行首、中间、行尾各挑一样。一篇只用几种，开头和收尾才碰得上。
enum RandomMarkdown {
    static let starts = [
        "", "", "", " ", "  ", "   ", "    ", "     ", "\t", "> ", ">", ">\t", "> > ", "- ", "-\t", "* ", "+ ", "1. ", "1) ", "2. ", "10. ", "-", "-     ", "  - ",
        "    - ", "> - ", "- > ", "[^a]: ",
    ]
    static let bodies = [
        "", "", "", "正文", "**粗", "体**", "a|b", "| a | b |", "| 甲 \\| 乙 | `c|d` |", "| **甲 | 乙** |", "|-|-|", "| :-: | --- |", "|---|", "-|-", "# 题", "## 题 ##", "#", "#无",
        "####### 七", "===", "---", "--", "- - -", "***", "___", "...", "```", "```js", "``` a`b", "````", "~~~", "~~~~ x",
        "$$", "$$ x $$", "$$a$$ 后", "\\[", "\\]", "\\[ x \\]", "\\begin{align}", "\\end{align}", "\\begin{align*}", "\\begin{align} x \\end{align} 后", "\\begin{foo}",
        "<!--", "-->", "<!-- x -->", "# 注释里", "<div>", "</div>", "<div", "<b>", "<a href=\"x\">", "<a b=c/>", "<b> 后", "<script>", "</script>", "<pre>x</pre>", "<?x", "?>",
        "<!DOCTYPE a>", "<![CDATA[", "]]>", "[a]: b", "[a]:", "b \"t\"", "[a]: <b c> \"t", "\"t\"", "[a]: b \"t\" x", "[a]: javascript:1", "[a\\]]: (x)", "[^b]: 注", "[^b]:", "[ ] 办",
        "1.", "甲  ", "\u{3000}字", "\\", "a\0b", "<b c=\0>", "😀 [!NOTE]", "字\u{2028}# 不分行", "字\u{85}字",
    ]
    static let ends = ["\n", "\n", "\n", "\n", "\n\n", "\r\n", "\r", " \n", "\t\n", ""]

    static func line(of palette: [String], using random: inout SeededGenerator) -> String {
        let prefix = starts.randomElement(using: &random)! + (Int.random(in: 0..<4, using: &random) == 0 ? starts.randomElement(using: &random)! : "")
        let body = (Int.random(in: 0..<3, using: &random) == 0 ? bodies : palette).randomElement(using: &random)!
        return prefix + body + ends.randomElement(using: &random)!
    }

    static func palette(using random: inout SeededGenerator) -> [String] { (0..<5).map { _ in bodies.randomElement(using: &random)! } }

    static func document(using random: inout SeededGenerator) -> String {
        let palette = palette(using: &random)
        let lines = (0..<Int.random(in: 1...12, using: &random)).map { _ in line(of: palette, using: &random) }.joined()
        return (Int.random(in: 0..<8, using: &random) == 0 ? "---\n" : "") + lines
    }
}
