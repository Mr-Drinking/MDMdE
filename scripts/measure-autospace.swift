// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 编辑区的中西文间距是 CoreText 加的，这里问它哪儿加、加多少。由 gen-autospace-table.mjs 编译，在模拟器里跑。
// 量法：同一串字标成中文、标成英文各排一遍，差出来的就是间距（标成英文时系统不加）。
// 用法：measure-autospace <起> <止>，十六进制：每行一个字符，码位，再是「中X」「X中」「AX」「XA」四种各加不加；
//       measure-autospace <JSON 数组>：每行一句，这一句里的每一处，写成 [后面那个字的位置, 千分之几的字号]。
import CoreText
import UIKit

let font = UIFont.systemFont(ofSize: 100)

func line(_ text: String, language: String) -> CTLine {
    let attributes: [NSAttributedString.Key: Any] = [.font: font, NSAttributedString.Key(kCTLanguageAttributeName as String): language]
    return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
}

/// 整份是字号的八分之一。全角标点两种语言排出来本来就不一样宽，差的不是这个数。
func hasFullGap(_ text: String) -> Bool {
    let widths = ["zh-Hans", "en"].map { CTLineGetTypographicBounds(line(text, language: $0), nil, nil, nil) }
    return abs(widths[0] - widths[1] - 12.5) < 0.5
}

/// 每个字画在哪儿。光标的位置不行：间距有时算在后一个字的格子里。
func positions(_ text: String, language: String) -> [Int: CGFloat] {
    var found: [Int: CGFloat] = [:]
    for run in CTLineGetGlyphRuns(line(text, language: language)) as! [CTRun] {
        let count = CTRunGetGlyphCount(run)
        var points = [CGPoint](repeating: .zero, count: count), indices = [CFIndex](repeating: 0, count: count)
        CTRunGetPositions(run, CFRange(), &points)
        CTRunGetStringIndices(run, CFRange(), &indices)
        for (index, point) in zip(indices, points) { found[index] = min(found[index] ?? .infinity, point.x) }
    }
    return found
}

func gaps(in text: String) -> [[Int]] {
    let chinese = positions(text, language: "zh-Hans"), english = positions(text, language: "en")
    var last: CGFloat = 0
    return chinese.keys.sorted().compactMap { index in
        guard let other = english[index] else { return nil }
        let moved = chinese[index]! - other
        defer { last = moved }
        return abs(moved - last) < 0.5 ? nil : [index, Int(((moved - last) * 10).rounded())]
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.count == 1 {
    for text in try! JSONDecoder().decode([String].self, from: Data(arguments[0].utf8)) { print(gaps(in: text)) }
} else {
    for value in UInt32(arguments[0], radix: 16)!...UInt32(arguments[1], radix: 16)! {
        guard let scalar = Unicode.Scalar(value) else { continue }
        switch scalar.properties.generalCategory {
        case .unassigned, .privateUse, .surrogate, .control: continue
        default: break
        }
        let pairs = ["中\(scalar)", "\(scalar)中", "A\(scalar)", "\(scalar)A"]
        print(String(value, radix: 16), pairs.map { hasFullGap($0) ? "1" : "0" }.joined())
    }
}
