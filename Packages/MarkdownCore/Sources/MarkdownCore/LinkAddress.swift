// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 把文件的路径写成链接的地址，`WorkspacePath.resolveLink` 解得回来。写链接时的补全、粘贴和拖入的附件都用它。
enum LinkAddress {
    /// 会把链接拆开的、会被当成别的意思的字换成百分号编码；汉字照原样写，GitHub 和预览都认。
    ///
    /// `|` 会切开表格的单元格；反引号、`$` 会和前面落单的配成代码、公式；全角空格、零宽空格这类在两头的，认链接时会被去掉。
    /// - Parameter encodesApostrophe: 单引号也换，写在单引号括着的 HTML 属性里时用。
    static func encoded(_ path: String, encodesApostrophe: Bool = false) -> String {
        path.unicodeScalars.reduce(into: "") { result, scalar in
            let isUnsafe = switch scalar {
            case "'": encodesApostrophe
            case "%", "#", "?", "(", ")", "<", ">", "\"", "&", "\\", "|", "`", "$", "\u{200B}", "\u{FEFF}": true
            default: scalar.value < 0x20 || scalar.value == 0x7F || scalar.properties.isWhitespace
            }
            guard isUnsafe else { return result.unicodeScalars.append(scalar) }
            for byte in String(scalar).utf8 { result += "%" + (byte < 0x10 ? "0" : "") + String(byte, radix: 16, uppercase: true) }
        }
    }

    /// 从这一篇写到 `target` 的相对路径，没有编码。不在同一个根文件夹里的、名字里带冒号的指不到，为空（`WorkspacePath.resolveLink`）。
    static func relativePath(from document: String, to target: String) -> String? {
        let folder = WorkspacePath.parent(of: document).split(separator: "/")
        var parts = target.split(separator: "/")
        if let root = folder.first {
            guard parts.first == root else { return nil }
        } else {
            // 根目录下的散文件：同一分区的都够得着，写的时候不带分区的前缀
            guard WorkspacePath.displayScope(of: target) == WorkspacePath.displayScope(of: document) else { return nil }
            parts = WorkspacePath.stripScopePrefix(target).split(separator: "/")
        }
        let shared = zip(folder, parts).prefix { $0 == $1 }.count
        let names = parts.dropFirst(shared)
        guard !names.isEmpty, !names.contains(where: { $0.contains(":") }) else { return nil }
        return (Array(repeating: "..", count: folder.count - shared) + names).joined(separator: "/")
    }
}
