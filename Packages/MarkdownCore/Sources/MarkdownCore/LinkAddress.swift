// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 把文件的路径写成链接的地址，`WorkspacePath.resolveLink` 解得回来。写链接时的补全、粘贴和拖入的附件都用它。
public enum LinkAddress {
    /// 会把链接拆开的、会被当成别的意思的字换成百分号编码；汉字照原样写，GitHub 和预览都认。
    ///
    /// `|` 会切开表格的单元格；反引号、`$` 会和前面落单的配成代码、公式；全角空格、零宽空格这类在两头的，认链接时会被去掉。
    /// - Parameter encodesApostrophe: 单引号也换，写在单引号括着的 HTML 属性里时用。
    public static func encoded(_ path: String, encodesApostrophe: Bool = false) -> String {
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

    /// 预览交来的链接，汉字都成了百分号编码，换回看得懂的。`%20`、`%23` 这些留着：解开了，贴回文稿里就不是这个链接了。
    public static func readable(_ link: String) -> String {
        var result = "", rest = link[...]
        // 连着的一串非 ASCII 的字节一起解，解不成字的照原样
        while let range = rest.range(of: "(?:%[89A-Fa-f][0-9A-Fa-f])+", options: .regularExpression) {
            let bytes = String(rest[range])
            result += rest[..<range.lowerBound] + (bytes.removingPercentEncoding.map { encoded($0) } ?? bytes)
            rest = rest[range.upperBound...]
        }
        return result + rest
    }

    /// 从这一篇写到 `target` 的相对路径，没有编码。不在同一处的、别的外部文件夹里的、名字里带冒号的，相对路径指不到，为空（`WorkspacePath.resolveLink`）。
    static func relativePath(from document: String, to target: String) -> String? {
        let scope = WorkspacePath.displayScope(of: document)
        guard WorkspacePath.displayScope(of: target) == scope else { return nil }
        let folder = WorkspacePath.stripScopePrefix(WorkspacePath.parent(of: document)).split(separator: "/")
        let parts = WorkspacePath.stripScopePrefix(target).split(separator: "/")
        let shared = zip(folder, parts).prefix { $0 == $1 }.count, names = parts.dropFirst(shared)
        guard shared > 0 || scope != .external, !names.isEmpty, !names.contains(where: { $0.contains(":") }) else { return nil }
        return (Array(repeating: "..", count: folder.count - shared) + names).joined(separator: "/")
    }
}
