// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 大纲：扫描 ATX 标题（# 开头），跳过 YAML 头和围栏代码块。
// 这是不依赖解析库的轻量版本，够用来做大纲原型；正式实现以 cmark-gfm 或语言服务的结果为准（Setext 标题这里不识别）。

public struct Heading: Equatable, Sendable {
    public let level: Int
    public let title: String
    /// 从 0 数的行号
    public let line: Int
}

public struct OutlineNode: Equatable, Sendable {
    public let heading: Heading
    public var children: [OutlineNode] = []
}

public enum OutlineScanner {

    public static func headings(in text: String) -> [Heading] {
        var result: [Heading] = []
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var index = 0

        // YAML 头
        if let first = lines.first, first == "---" {
            index = 1
            while index < lines.count, lines[index] != "---", lines[index] != "..." { index += 1 }
            index += 1
        }

        var fence: (char: Character, length: Int)?
        while index < lines.count {
            let raw = lines[index]
            let indent = raw.prefix(while: { $0 == " " }).count
            let line = raw.dropFirst(indent)

            if let open = fence {
                let run = line.prefix(while: { $0 == open.char }).count
                if indent <= 3, run >= open.length, line.dropFirst(run).allSatisfy({ $0 == " " || $0 == "\t" }) { fence = nil }
            } else if indent <= 3, let c = line.first, c == "`" || c == "~" {
                let run = line.prefix(while: { $0 == c }).count
                if run >= 3, !(c == "`" && line.dropFirst(run).contains("`")) { fence = (c, run) }
            } else if indent <= 3, line.first == "#" {
                let level = line.prefix(while: { $0 == "#" }).count
                let rest = line.dropFirst(level)
                if level <= 6, rest.isEmpty || rest.first == " " || rest.first == "\t" {
                    var title = rest.trimmed()
                    // 去掉结尾的闭合井号：「## 标题 ##」
                    let closing = title.reversed().prefix(while: { $0 == "#" }).count
                    if closing > 0 {
                        let body = title.dropLast(closing)
                        if body.isEmpty || body.last == " " || body.last == "\t" { title = body.trimmed() }
                    }
                    result.append(Heading(level: level, title: String(title), line: index))
                }
            }
            index += 1
        }
        return result
    }

    /// 把标题列表组织成树。maxDepth 之外的层级仍保留在树里，是否展开由界面决定。
    public static func tree(from headings: [Heading]) -> [OutlineNode] {
        var roots: [OutlineNode] = []
        var path: [Int] = [] // 当前分支上每一层在其父节点 children 里的下标

        func append(_ node: OutlineNode, at path: ArraySlice<Int>, into nodes: inout [OutlineNode]) -> Int {
            if let first = path.first {
                return append(node, at: path.dropFirst(), into: &nodes[first].children)
            }
            nodes.append(node)
            return nodes.count - 1
        }
        func level(at path: ArraySlice<Int>, in nodes: [OutlineNode]) -> Int {
            let node = nodes[path.first!]
            return path.count == 1 ? node.heading.level : level(at: path.dropFirst(), in: node.children)
        }

        for heading in headings {
            while !path.isEmpty, level(at: path[...], in: roots) >= heading.level { path.removeLast() }
            let index = append(OutlineNode(heading: heading), at: path[...], into: &roots)
            path.append(index)
        }
        return roots
    }
}

extension Substring {
    fileprivate func trimmed() -> Substring {
        var s = self
        while let f = s.first, f == " " || f == "\t" { s = s.dropFirst() }
        while let l = s.last, l == " " || l == "\t" { s = s.dropLast() }
        return s
    }
}
