// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 列表怎么写（设置 › 编辑器）：项目符号用哪个字符，下一级缩进多少。
// 接着写时先照文稿里已有的写法，没有先例可照才用设置（作者定）；「统一格式」把整篇改成设置的写法。

import Foundation

public struct ListFormat: Equatable, Hashable, Sendable {
    public enum Bullet: String, CaseIterable, Identifiable, Hashable, Sendable {
        case dash = "-", asterisk = "*", plus = "+"

        public var id: Self { self }

        var unit: UInt16 { rawValue.utf16.first! }

        /// 两个项目符号列表紧挨着，全靠符号不一样才分得开，后一个用这个。
        var alternative: Bullet { self == .dash ? .asterisk : .dash }
    }

    public enum Indentation: String, CaseIterable, Identifiable, Hashable, Sendable {
        /// 和上一级的正文对齐：`- ` 底下两格，`1. ` 底下三格。
        case content
        case fourSpaces
        case tab

        public var id: Self { self }
    }

    public var bullet: Bullet
    public var indentation: Indentation

    public init(bullet: Bullet = .dash, indentation: Indentation = .content) {
        self.bullet = bullet
        self.indentation = indentation
    }
}

/// 下一级从第几列开始。编号的标记宽，照着缩还够不到正文底下的，缩到正文底下：少一格都不算下一级。
enum ListStep: Equatable {
    case content
    case columns(Int)
    case tab

    init(_ indentation: ListFormat.Indentation) {
        self = switch indentation {
        case .content: .content
        case .fourSpaces: .columns(4)
        case .tab: .tab
        }
    }

    /// 上一级的标记在 `column` 列、正文在 `contentColumn` 列时。
    func column(under column: Int, contentColumn: Int) -> Int {
        switch self {
        case .content: contentColumn
        case .columns(let count): max(column + count, contentColumn)
        case .tab: (contentColumn + 3) / 4 * 4
        }
    }
}

// MARK: - 统一格式

extension ListFormat {
    /// 整篇的列表都改成这种写法，交回改好的全文；本来就是的交回 nil。只动行首的空白和项目符号，一行不多一行不少。
    ///
    /// 改完重新解析一遍，切出来的块、每一块里的字都和原来一样才算数：不一样的那个列表不动，别的照改。
    /// 紧挨着的两个项目符号列表，全靠符号不同才分得开，后一个换另一个符号。
    public func unified(_ text: String) -> String? {
        let units = text.utf16Units, document = BlockDocument(units: units)
        guard document.markers.contains(where: { $0.kind == .list }) else { return nil }
        let layout = ListLayout(document, units: units)
        func rewritten(_ changes: [ListLayout.Change]) -> [UInt16]? {
            let new = ListLayout.applying(changes, to: units)
            return Self.showsTheSame(document, units, BlockDocument(units: new), new) ? new : nil
        }
        /// 改不了的列表，挨着它的照它现在的样子挑符号
        var unfit: Set<Int> = []
        while true {
            let changes = layout.changes(to: self, except: unfit)
            guard !changes.isEmpty else { return nil }
            if let new = rewritten(changes) { return String(decoding: new, as: UTF16.self) }
            let failed = Dictionary(grouping: changes, by: \.root).filter { rewritten($0.value) == nil }.keys
            guard !failed.isEmpty else { return nil }
            unfit.formUnion(failed)
        }
    }

    /// 两份切出来的块一样，里面的字也一样。接着上一行写的那几行，行首的空白一般显示不出来，不比。
    private static func showsTheSame(_ old: BlockDocument, _ oldUnits: [UInt16], _ new: BlockDocument, _ newUnits: [UInt16]) -> Bool {
        guard old.blocks == new.blocks, old.pieces.count == new.pieces.count else { return false }
        return old.blocks.allSatisfy { block in
            block.pieces.allSatisfy { index in
                func words(_ piece: Piece, _ units: [UInt16]) -> [UInt16] {
                    let words = units[piece.start..<piece.end], isPlain = block.kind == .paragraph || block.kind.headingLevel != nil
                    if isPlain, !old.keepsLineStarts(block, oldUnits) { return Array(words.drop { $0 == 0x20 || $0 == 0x09 }) }
                    return [UInt16](repeating: 0x20, count: piece.padding) + words
                }
                return words(old.pieces[index], oldUnits) == words(new.pieces[index], newUnits)
            }
        }
    }
}

extension BlockDocument {
    /// 这一段折下来的几行，行首的空白可能也是字：行内代码、公式、标签、链接的标题都可以跨行。
    func keepsLineStarts(_ block: Block, _ units: [UInt16]) -> Bool {
        block.pieces.count > 1 && pieces[block.pieces].contains { units[$0.start..<$0.end].contains { "`$<\\[".utf16.contains($0) } }
    }
}
