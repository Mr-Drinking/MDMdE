// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 格式栏加粗、斜体、划掉的正好是选中的字。对不对不问格式栏自己用的扫描器：插之前、插之后各拿预览的 markdown-it 渲染一遍，一个字一个字地比。
// 预览照 GitHub 的口径，再拿强调换回 markdown-it 原来那几条规则的（CommonMark 0.31）比一遍。
#if canImport(JavaScriptCore)
import XCTest
@testable import MarkdownCore

final class FormatBarParityTests: XCTestCase {
    /// 一篇文稿、选中的一截，和几种插法。
    private struct Press {
        var text: String, selected: NSRange, marker: InlineMarker
    }

    private struct Answer: Decodable {
        /// 每一种插法对不对：选中的字都有了这种样式，别的字、别的块、链接和原来一样。
        let right: [Bool]
        /// 放宽一点：原来失效的标记可以跟着生效，原来有的样式、块、链接还是不能少。
        let loose: [Bool]
        /// 选中的字本来就都是这种样式（GitHub 的口径）。
        let already: Bool
    }

    /// 文稿里不是 ASCII 的字每个只出现一次，渲染以后也认得出哪个是选中的。
    private static let compare = #"""
    (presses) => {
      const { md, createMarkdown } = MDLinks, styles = { strong: 1, b: 1, em: 2, i: 2, del: 4, s: 4, strike: 4 };
      const commonMark = createMarkdown(), original = new md.constructor().inline;
      commonMark.inline.State = original.State;
      for (const [key, names] of [['ruler', ['strikethrough', 'emphasis']], ['ruler2', ['balance_pairs', 'strikethrough', 'emphasis']]]) {
        for (const name of names) commonMark.inline[key].at(name, original[key].__rules__.find((rule) => rule.name === name).fn);
        commonMark.inline[key].enable(names);
      }
      if (commonMark.renderInline('甲**¥1**乙 ~丙~ ~~丁~~') !== '甲**¥1**乙 ~丙~ <s>丁</s>') throw new Error('没有换回 CommonMark 0.31');
      // 显示出来的样子：一个字一项，带着样式；别的块、链接也各占一项
      const shown = (parser, source) => parser.parse(source, {}).flatMap((token) => {
        if (token.type !== 'inline') return [[`${token.type} ${token.tag} ${token.content}`, 0]];
        const items = [], open = { 1: 0, 2: 0, 4: 0 };
        const add = (text, more = 0) => { for (const word of text) items.push([word, more + (open[1] && 1) + (open[2] && 2) + (open[4] && 4)]); };
        for (const child of token.children) {
          const tag = /^(?:strong|em|s)_/.test(child.type) ? child.tag : child.type === 'html_inline' && /^<\/?([a-z]+)>$/.exec(child.content)?.[1];
          if (styles[tag]) open[styles[tag]] += child.nesting < 0 || child.content.startsWith('</') ? -1 : 1;
          else if (child.type === 'text') add(child.content);
          else if (child.type === 'softbreak' || child.type === 'hardbreak') add('\n');
          else if (child.type === 'code_inline' || child.type.startsWith('math')) add(child.content, 8);
          else items.push([`${child.type} ${child.attrGet('href')} ${child.content}`, 0]);
          for (const bit in open) open[bit] = Math.max(0, open[bit]);
        }
        return items;
      });
      return JSON.stringify(presses.map(({ before, after, selected, bit }) => {
        const answers = [md, commonMark].map((parser) => {
          const isUnique = (word) => word.length === 1 && word > '\x7F';
          const old = shown(parser, before), chosen = old.filter(([word]) => isUnique(word) && selected.includes(word)), views = after.map((source) => shown(parser, source));
          const right = views.map((now) => chosen.length > 0 && now.length === old.length && old.every(([word, style], i) => {
            const styled = style | bit;
            if (now[i][0] !== word) return false;
            // 没生效的 `*` 这些认不出是哪一个，只看不出别的样式
            return isUnique(word) ? now[i][1] === (selected.includes(word) ? styled : style) : now[i][1] === style || now[i][1] === styled;
          }));
          const kept = (items) => items.filter(([word]) => word.length > 1 || isUnique(word)), oldKept = kept(old);
          const loose = views.map((view) => {
            const now = kept(view);
            // 不能多出字来，那是标签插进了代码里
            return chosen.length > 0 && view.length <= old.length && now.length === oldKept.length && oldKept.every(([word, style], i) => {
              const least = selected.includes(word) ? style | bit : style;
              return now[i][0] === word && (now[i][1] & least) === least;
            });
          });
          // 标签圈着的正好是选中的，所以标签对的时候，前一个（标记）要和它显示得一样，没生效的 `*` 也不能差
          return {
            loose,
            right: right.map((isRight, i) => isRight && (i % 2 === 1 || !right[i + 1] || JSON.stringify(views[i]) === JSON.stringify(views[i + 1]))),
            already: chosen.length > 0 && chosen.every(([, style]) => style & bit),
          };
        });
        const both = (key) => after.map((_, i) => answers.every((answer) => answer[key][i]));
        return { right: both('right'), loose: both('loose'), already: answers[0].already };
      }));
    }
    """#

    private func ask(_ questions: [(before: String, after: [String], selected: String, marker: InlineMarker)]) throws -> [Answer] {
        let answers: [Answer] = try PreviewParser.run(Self.compare, questions.map { question in
            let bit = switch question.marker { case .strong: 1; case .emphasis: 2; case .strikethrough: 4 }
            return ["before": question.before, "after": question.after, "selected": question.selected, "bit": bit] as [String: Any]
        })
        for (question, answer) in zip(questions, answers) {
            try PreviewParser.checkCount(answer.right.count, expected: question.after.count)
            try PreviewParser.checkCount(answer.loose.count, expected: question.after.count)
        }
        return answers
    }

    /// 随机的文稿、随机的选区，点一次：变样的正好是选中的字。能用 `**` 就用 `**`，不行才换标签；没有办法才不动；加上的再点一次还原。
    /// 重放一次：MDMDE_FORMAT_SEED=种子；改次数：MDMDE_FORMAT_SEQUENCES=n。
    func testRandomSelections() throws {
        let seeds = SequenceRun.seeds("FORMAT")
        var tries: [Try] = seeds.compactMap { seed in
            var random = SeededGenerator(seed: seed)
            return Try(seed, Self.press(using: &random))
        }
        let answers = try ask(tries.map { ($0.before, [$0.plain, $0.tagged, $0.after ?? $0.before], $0.selected, $0.press.marker) })
        for (index, answer) in answers.enumerated() { tries[index].judge(answer) }
        // 不动的，把插得进去的地方都试一遍
        let still = tries.indices.filter { tries[$0].after == nil && !tries[$0].hasLooseMarkers }
        for (index, answer) in zip(still, try ask(still.map { (tries[$0].before, tries[$0].everyWrap, tries[$0].selected, tries[$0].press.marker) })) {
            if let way = zip(tries[index].everyWrap, answer.loose).first(where: { $0.1 })?.0 { tries[index].problems.append("没有动，其实可以是 \(way.debugDescription)") }
        }

        let wrong = tries.filter { !$0.problems.isEmpty }.map { "种子 \($0.seed) \($0.press.marker.rawValue) \(FormatBar.write($0.press.text, $0.press.selected).debugDescription)\n  \($0.problems.joined(separator: "\n  "))" }
        XCTAssertEqual(wrong.count, 0, "\(tries.count)次里有\(wrong.count)次不对：\n" + wrong.sorted { $0.count < $1.count }.prefix(8).joined(separator: "\n"))
        // 刨去选区里没有可比较的字的用例后，仍须有足够多的样本检查四种结果。
        if seeds.count >= 1200 { XCTAssertGreaterThanOrEqual(tries.count, 1000) }
        let kinds = Dictionary(grouping: tries, by: \.kind).mapValues(\.count)
        if tries.count >= 1000 { for kind in ["标记", "标签", "去掉", "不动"] { XCTAssertGreaterThan(kinds[kind, default: 0] * 500, tries.count, kind) } }
    }

    // MARK: 选中几行

    /// 每个字带着哪些样式，和别的块、链接。
    private struct Shown: Decodable, Equatable { let blocks: [String], letters: [String: Int] }

    private static let shown = #"""
    (texts) => JSON.stringify(texts.map((source) => {
      const styles = { strong: 1, b: 1, em: 2, i: 2, del: 4, s: 4, strike: 4 }, blocks = [], letters = {};
      for (const token of MDLinks.md.parse(source, {})) {
        if (token.type !== 'inline') { blocks.push(`${token.type} ${token.tag} ${token.content}`); continue; }
        const open = { 1: 0, 2: 0, 4: 0 };
        for (const child of token.children) {
          const tag = /^(?:strong|em|s)_/.test(child.type) ? child.tag : child.type === 'html_inline' && /^<\/?([a-z]+)>$/.exec(child.content)?.[1];
          if (styles[tag]) open[styles[tag]] = Math.max(0, open[styles[tag]] + (child.nesting < 0 || child.content.startsWith('</') ? -1 : 1));
          else if (child.type.startsWith('link')) blocks.push(`${child.type} ${child.attrGet('href')}`);
          else for (const word of child.content) if (word > '\x7F') letters[word] = (open[1] && 1) + (open[2] && 2) + (open[4] && 4);
        }
      }
      return { blocks, letters };
    }))
    """#

    /// 随机选中几行点一次。没选中的字、别的块和原来一样；选中的每一截，加得上的都加上了，一截都加不上才全部去掉。
    /// 重放一次：MDMDE_FORMAT_LINES_SEED=种子；改次数：MDMDE_FORMAT_LINES_SEQUENCES=n。
    func testRandomLines() throws {
        struct Try { let seed: UInt64, press: Press, after: String, selection: NSRange }
        let tries: [Try] = SequenceRun.seeds("FORMAT_LINES").compactMap { seed in
            var random = SeededGenerator(seed: seed)
            let isTidy = seed % 4 > 0, made = Self.press(using: &random, isTidy: isTidy).0, units = Array(made.text.utf16)
            // 多半不切在标记中间
            let places = (0...units.count).filter { place in !isTidy || !units[max(0, place - 1)..<min(units.count, place + 1)].contains { "*~`\\_<>[]()".utf16.contains($0) } }
            let ends = [places.randomElement(using: &random) ?? 0, places.randomElement(using: &random) ?? 0, 0, units.count].shuffled(using: &random)
            let press = Press(text: made.text, selected: NSRange(min(ends[0], ends[1])..<max(ends[0], ends[1])), marker: made.marker)
            guard ParagraphIndex(text: press.text).structure.words(in: press.selected).count > 1 else { return nil }
            return FormatBar.press(press.marker, on: press.text, selecting: press.selected).map { Try(seed: seed, press: press, after: $0.text, selection: $0.selection) }
        }
        XCTAssertGreaterThan(tries.count * 3, SequenceRun.seeds("FORMAT_LINES").count)
        let shown: [[Shown]] = try PreviewParser.run("(pairs) => JSON.stringify(pairs.map((pair) => JSON.parse((\(Self.shown))(pair))))", tries.map { [$0.press.text, $0.after] })
        var wrong: [String] = [], added = 0
        for (one, pair) in zip(tries, shown) {
            let source = one.press.text as NSString, bit = switch one.press.marker { case .strong: 1; case .emphasis: 2; case .strikethrough: 4 }
            let words = ParagraphIndex(text: one.press.text).structure.words(in: one.press.selected)
            // 切在一串标记中间的，说不准该怎样
            let isLoose = words.contains { word in
                [word.range.lowerBound - 1, word.range.lowerBound, word.range.upperBound - 1, word.range.upperBound].contains { source.length > $0 && $0 >= 0 && "*~`\\_<>".utf16.contains(source.character(at: $0)) }
            } || words.contains { word in
                let text = source.substring(with: NSRange(word.range))
                return ["**", "*", "~", "`", "<"].contains { text.components(separatedBy: $0).count % 2 == 0 }
            }
            let chosen = Set(words.flatMap { source.substring(with: NSRange($0.range)) }.map(String.init))
            var problems: [String] = []
            if pair[0].blocks != pair[1].blocks { problems.append("块、链接变了") }
            let now = ParagraphIndex(text: one.after).structure.words(in: one.selection)
            if now.count != words.count { problems.append("选中的截数变了") }
            if !isLoose {
                for (letter, style) in pair[0].letters where !chosen.contains(letter) && pair[1].letters[letter] != style { problems.append("没选中的「\(letter)」变了") }
                let isAdding = one.after.utf16.count > one.press.text.utf16.count
                added += isAdding ? 1 : 0
                for (letter, style) in pair[0].letters where chosen.contains(letter) && pair[1].letters[letter] != (isAdding ? style | bit : style & ~bit) {
                    // 单独选中这一截也加不上的，不算漏
                    let alone = now.first { (one.after as NSString).substring(with: NSRange($0.range)).contains(letter) }
                    if !isAdding || alone.map({ FormatBar.press(one.press.marker, on: one.after, selecting: NSRange($0.range)) != nil }) != false { problems.append("选中的「\(letter)」不对") }
                }
                if isAdding, chosen.allSatisfy({ (pair[0].letters[$0] ?? 0) & bit == 0 }), FormatBar.press(one.press.marker, on: one.after, selecting: one.selection)?.text != one.press.text { problems.append("再点一次没有还原") }
            }
            if !problems.isEmpty { wrong.append("种子 \(one.seed) \(one.press.marker.rawValue) \(FormatBar.write(one.press.text, one.press.selected).debugDescription)\n  \(FormatBar.write(one.after, one.selection).debugDescription)\n  \(problems.sorted().prefix(4).joined(separator: "，"))") }
        }
        XCTAssertEqual(wrong.count, 0, "\(tries.count)次里有\(wrong.count)次不对：\n" + wrong.sorted { $0.count < $1.count }.prefix(8).joined(separator: "\n"))
        XCTAssertGreaterThan(added * 4, tries.count)
    }

    /// 点一次，和点完的样子。没有选中的，前后都算上接下来打的那个「字」。
    private struct Try {
        let seed: UInt64, press: Press
        /// 点之前、点之后的全文，没有动是 nil；选中的字，在 `before` 里的位置。
        let before: String, after: String?, selected: String, range: NSRange
        var problems: [String] = []

        init?(_ seed: UInt64, _ made: (press: Press, words: NSRange)) {
            (self.seed, press) = (seed, made.press)
            let once = FormatBar.press(press.marker, on: press.text, selecting: press.selected)
            if press.selected.length == 0 {
                func typed(_ text: String, at caret: NSRange) -> String { (text as NSString).replacingCharacters(in: caret, with: "字") }
                (before, after) = (typed(press.text, at: press.selected), once.map { typed($0.text, at: $0.selection) })
                range = NSRange(location: press.selected.location, length: 1)
            } else {
                (before, after, range) = (press.text, once?.text, NSIntersectionRange(press.selected, made.words))
            }
            selected = (before as NSString).substring(with: range)
            // 没有选中看得见的字，不好比
            guard selected.unicodeScalars.contains(where: { !$0.isASCII }) else { return nil }
        }

        /// 选中的字里有标记，或者前后挨着：多半切在一串标记中间，或者和外面的交错，说不准该怎样。
        var hasLooseMarkers: Bool {
            let source = before as NSString, start = max(0, range.location - 1), end = min(source.length, NSMaxRange(range) + 1)
            return source.substring(with: NSRange(location: start, length: end - start)).contains { "*~`\\".contains($0) }
        }

        var kind: String {
            guard let after else { return "不动" }
            if after.utf16.count < before.utf16.count { return "去掉" }
            return after.contains("<\(press.marker.htmlTag)>") ? "标签" : "标记"
        }

        private func wrapped(_ range: NSRange, _ open: String, _ close: String) -> String {
            let source = before as NSString
            return source.replacingCharacters(in: range, with: open + source.substring(with: range) + close)
        }
        /// 紧挨着选中的字（两头的空格不算）插 `**`、插标签。
        private var tight: NSRange {
            let blanks = (selected.prefix { $0 == " " }.count, selected.reversed().prefix { $0 == " " }.count)
            return NSRange(location: range.location + blanks.0, length: range.length - blanks.0 - blanks.1)
        }
        var plain: String { wrapped(tight, press.marker.rawValue, press.marker.rawValue) }
        var tagged: String { wrapped(tight, "<\(press.marker.htmlTag)>", "</\(press.marker.htmlTag)>") }

        /// 标签插在选中的第一个字左边、末一个字右边，隔着的几处标记里外都插一遍。不插在一串 `*` 中间。
        var everyWrap: [String] {
            let source = before as NSString, letters = (range.location..<NSMaxRange(range)).filter { source.character(at: $0) > 0x7F }
            func reach(_ offset: Int, _ marks: [String], _ step: Int) -> [Int] {
                var found = [offset]
                while found.count < 5, let mark = marks.first(where: {
                    let next = NSRange(location: step < 0 ? found.last! - $0.utf16.count : found.last!, length: $0.utf16.count)
                    return next.location >= 0 && NSMaxRange(next) <= source.length && source.substring(with: next) == $0
                }) { found.append(found.last! + step * mark.utf16.count) }
                return found
            }
            return reach(letters[0], ["**", "~~", "~", "*", "`", "<b>", "</b>", "[", "\\"], -1).flatMap { start in
                reach(letters[letters.count - 1] + 1, ["**", "~~", "~", "*", "`", "<b>", "</b>", "](u)"], 1).map { end in
                    wrapped(NSRange(location: start, length: end - start), "<\(press.marker.htmlTag)>", "</\(press.marker.htmlTag)>")
                }
            }
        }

        mutating func judge(_ answer: Answer) {
            guard let after else { return }
            if kind == "去掉" {
                // 本来就是这种样式，或者光标挨着它
                if !answer.already, press.selected.length > 0 { problems.append("本来不是这种样式，却去掉了：\(after.debugDescription)") }
                return
            }
            // 旁边失效的标记跟着生效，只许在没有别的办法时
            if !answer.right[2], !answer.loose[2] || !hasLooseMarkers && (answer.right[0] || answer.right[1]) { problems.append("变样的不是选中的字：\(after.debugDescription)") }
            if kind == "标签", answer.right[0], !hasLooseMarkers, !selected.contains("<") { problems.append("用标记就行：\(plain.debugDescription)，却是 \(after.debugDescription)") }
            // 再点一次。和别的同一种标记搅在一起的，分不清哪一对是刚插的
            guard !selected.contains(press.marker.rawValue.first!), press.selected.length > 0 || !hasLooseMarkers, let once = FormatBar.press(press.marker, on: press.text, selecting: press.selected) else { return }
            if FormatBar.press(press.marker, on: once.text, selecting: once.selection)?.text != press.text { problems.append("再点一次没有还原：\(once.text.debugDescription)") }
        }
    }

    /// 拼一篇，挑一截选中。`words` 是选中的那一行里（表格是那一格里）行首标记后面的字。`isTidy` 的没有落单的标记。
    private static func press(using random: inout SeededGenerator, isTidy: Bool = false) -> (Press, words: NSRange) {
        // 不是 ASCII 的字每个只用一次
        var letters = (0x4E00..<0x4E90).compactMap(Unicode.Scalar.init).map(String.init)[...]
        var marks = "“”‘’「」『』《》，。；：？！、（）【】…—¥￥℃→±×€£°™★".map(String.init).shuffled(using: &random)[...]
        func piece() -> String {
            let letter = letters.popFirst() ?? "a", mark = marks.popFirst() ?? "."
            switch isTidy ? [0, 0, 0, 8, 8, 11, 11, 23, 24, 24, 25, 26, 27, 29].randomElement(using: &random)! : Int.random(in: 0..<30, using: &random) {
            case 0..<8: return letter
            case 8..<11: return letter + (letters.popFirst() ?? "a")
            case 11..<14: return mark
            case 14..<17: return "**"
            case 17, 18: return "*"
            case 19: return "~~"
            case 20: return "~"
            // 标点挨着标记，中间是字：最容易失效的写法
            case 21, 22: return ["**", "*", "~~", "~"].randomElement(using: &random).map { $0 + mark + letter + $0 }!
            case 23: return ["**", "*", "~~", "~", "`"].randomElement(using: &random).map { $0 + letter + $0 }!
            case 24: return " "
            case 25: return "a"
            case 26: return "[\(letter)](u)"
            case 27: return "<b>\(letter)</b>"
            case 28: return ["`", "$x$", "\\*", "\\|", "_"].randomElement(using: &random)!
            default: return letter + mark
            }
        }
        func phrase(_ count: ClosedRange<Int>) -> [String] { (0..<Int.random(in: count, using: &random)).map { _ in piece() } }

        /// 一行一项：行首的标记，和后面的字（表格一格一组），一小截一小截的。
        var lines: [(prefix: String, cells: [[String]])] = []
        let isTable = Int.random(in: 0..<5, using: &random) == 0, columns = Int.random(in: 2...3, using: &random)
        for index in 0..<Int.random(in: isTable ? 2...4 : 1...4, using: &random) {
            if isTable, index == 1 { lines.append((String(repeating: "|-", count: columns) + "|", [])) }
            if !isTable, index > 0, Int.random(in: 0..<4, using: &random) == 0 { lines.append(("", [])) }
            let prefix = isTable ? "|" : ["", "", "", "", "> ", "> ", "- ", "- [x] ", "1. ", "# ", "> - "].randomElement(using: &random)!
            var words = isTable ? (0..<columns).map { _ in phrase(1...4) } : [phrase(1...7)]
            // 碰巧拼成列表、围栏、分隔线的，前面垫一个字；三个以上的 `~` 两种口径本来就不一样，不拼
            if !isTable, words[0].joined().range(of: "^(\\s|\\*(\\s|$)|~~~|[*_\\s]+$)", options: .regularExpression) != nil { words[0].insert(letters.popFirst() ?? "a", at: 0) }
            lines.append((prefix, words))
        }
        if !isTable, Int.random(in: 0..<10, using: &random) == 0 { lines.append(("===", [])) }

        let newline = ["\n", "\n", "\r\n"].randomElement(using: &random)!, chosen = lines.indices.filter { !lines[$0].cells.isEmpty }.randomElement(using: &random)!
        var text = "", press = NSRange(), words = NSRange()
        for (index, line) in lines.enumerated() {
            if index > 0 { text += newline }
            let start = text.utf16.count, cell = Int.random(in: 0..<max(1, line.cells.count), using: &random)
            text += line.prefix
            for (number, pieces) in line.cells.enumerated() {
                let first = text.utf16.count
                // 多半从小截的边上选起，像真人那样；也有切在标记中间的
                var edges = [first]
                for piece in pieces { text += piece; edges.append(text.utf16.count) }
                if isTable { text += "|" }
                guard index == chosen, number == cell else { continue }
                words = NSRange(location: first, length: edges.last! - first)
                // 选中整行的，连行首的标记一起
                if !isTable, Int.random(in: 0..<6, using: &random) == 0 { edges[0] = start }
                if Int.random(in: 0..<4, using: &random) == 0 { edges = Array(first...edges.last!) }
                let from = edges.randomElement(using: &random)!, to = Int.random(in: 0..<5, using: &random) == 0 ? from : edges.randomElement(using: &random)!
                press = NSRange(location: min(from, to), length: abs(to - from))
            }
        }
        if text.contains("~~~") { return Self.press(using: &random, isTidy: isTidy) }
        return (Press(text: text, selected: press, marker: InlineMarker.allCases.randomElement(using: &random)!), words)
    }
}
#endif
