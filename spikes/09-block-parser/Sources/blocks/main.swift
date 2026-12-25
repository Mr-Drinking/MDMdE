// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.

// blocks < 文稿数组.json：每篇列出各块，给 test/compare.mjs 比。blocks --bench 文件 倍数…：量耗时。
import BlockParser
import Foundation

func dump(_ text: String) -> [String] {
    let units = Array(text.utf16), document = BlockDocument(units: units)
    return document.blocks.map { block in
        let words = document.pieces[block.pieces].map { piece in
            String(repeating: " ", count: piece.padding) + String(decoding: units[piece.start..<piece.end], as: UTF16.self)
        }
        let name = if case .heading(let level) = block.kind { "h\(level)" } else { "\(block.kind)" }
        let text = block.kind == .tableRow
            ? words.map { $0.replacingOccurrences(of: "\\|", with: "|") }.joined(separator: "\u{1}") : words.joined(separator: "\n")
        return "\(name) \(block.start)-\(block.end) \(text)"
    }
}

let arguments = CommandLine.arguments
if arguments.count > 2, arguments[1] == "--bench" {
    let text = try String(contentsOfFile: arguments[2], encoding: .utf8)
    for times in arguments.dropFirst(3).compactMap({ Int($0) }) {
        let units = Array(String(repeating: text + "\n", count: times).utf16)
        var spent: [Double] = [], count = 0
        for _ in 0..<40 {
            let start = ContinuousClock.now
            count = BlockDocument(units: units).blocks.count
            spent.append(Double(start.duration(to: .now).components.attoseconds) / 1e15)
        }
        spent.sort()
        print(String(format: "%d 码元，%d 块：中位 %.2f 毫秒，最快 %.2f，最慢 %.2f", units.count, count, spent[20], spent[0], spent[39]))
    }
} else {
    let texts = try JSONDecoder().decode([String].self, from: FileHandle.standardInput.readDataToEndOfFile())
    FileHandle.standardOutput.write(try JSONEncoder().encode(texts.map(dump)))
}
