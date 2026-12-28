// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 把文件的路径写成链接的地址，`ShownPath.resolveLink` 解得回来。写链接时的补全、粘贴和拖入的附件都用它。
public enum LinkAddress {
    /// 会把链接拆开的、会被当成别的意思的字换成百分号编码；汉字照原样写，GitHub 和预览都认。
    ///
    /// `|` 会切开表格的单元格；反引号、`$` 会和前面落单的配成代码、公式；全角空格、零宽空格这类在两头的，认链接时会被去掉。
    /// - Parameters:
    ///   - encodesApostrophe: 单引号也换，写在单引号括着的 HTML 属性里时用。
    ///   - encodesColon: 冒号也换，写在相对地址头一级时用，见 `relative(_:)`。
    public static func encoded(_ path: String, encodesApostrophe: Bool = false, encodesColon: Bool = false) -> String {
        path.unicodeScalars.reduce(into: "") { result, scalar in
            let isUnsafe = switch scalar {
            case "'": encodesApostrophe
            case ":": encodesColon
            case "%", "#", "?", "(", ")", "<", ">", "\"", "&", "\\", "|", "`", "$", "\u{200B}", "\u{FEFF}": true
            default: scalar.value < 0x20 || scalar.value == 0x7F || scalar.properties.isWhitespace
            }
            guard isUnsafe else { return result.unicodeScalars.append(scalar) }
            for byte in String(scalar).utf8 { result += "%" + (byte < 0x10 ? "0" : "") + String(byte, radix: 16, uppercase: true) }
        }
    }

    /// 一级一级的名字写成相对的地址，前面可以有几个 `..`。
    ///
    /// 头一级里的冒号也要换：照原样写，`a:b.md` 是 `a:` 开头的网址，GitHub 上连 `12:30.md` 都不成链接。后面几级里的、写全的地址里的照原样。
    static func relative(_ names: some Sequence<String>, encodesApostrophe: Bool = false) -> String {
        names.enumerated().map { encoded($1, encodesApostrophe: encodesApostrophe, encodesColon: $0 == 0) }.joined(separator: "/")
    }

    /// 文稿里写的地址、图片说明，转义（`\(`）和 HTML 实体（`&amp;`、`&copy;`）解开以后是什么，同 markdown-it 的 `unescapeAll`。
    static func unescaped(_ text: String) -> String {
        guard text.utf8.contains(where: { $0 == UInt8(ascii: "\\") || $0 == UInt8(ascii: "&") }) else { return text }
        let scalars = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView(), index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            if scalar == "\\", index < scalars.count, scalars[index].isASCII, EmphasisRules.isPunctuation(scalars[index], rule: .spec031) {
                result.append(scalars[index])
                index += 1
            } else if scalar == "&", let end = scalars[index...].prefix(HTMLEntity.maxLength + 1).firstIndex(of: ";"),
                      let entity = HTMLEntity.text(named: String(String.UnicodeScalarView(scalars[index..<end]))) {
                result += entity.unicodeScalars
                index = end + 1
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }

    /// 解开百分号编码。落单的 `%`、成不了字的字节照原样留着，不连累别处的（markdown-it 也这样）：`涨价50%分析%20v2.md` 里的 `%20` 照样解。
    ///
    /// 编辑区交来的是文稿里原样写的，预览交来的已经编过码，两种解出来要一样，不能用 `removingPercentEncoding`：有一处不合法它就整串不解。
    public static func decoded(_ text: String) -> String {
        let percent = UInt8(ascii: "%")
        guard text.utf8.contains(percent) else { return text }
        let units = Array(text.utf8)
        func hex(_ index: Int) -> UInt8? { index < units.count ? Character(UnicodeScalar(units[index])).hexDigitValue.map(UInt8.init) : nil }
        // 每个字节，和它在原文里是哪一截
        var bytes: [UInt8] = [], sources: [Range<Int>] = [], index = 0
        while index < units.count {
            var byte = units[index], length = 1
            if byte == percent, let high = hex(index + 1), let low = hex(index + 2) { (byte, length) = (high << 4 | low, 3) }
            bytes.append(byte)
            sources.append(index..<index + length)
            index += length
        }
        var result: [UInt8] = [], parser = UTF8.ForwardParser(), rest = bytes.makeIterator(), position = 0
        while true {
            switch parser.parseScalar(from: &rest) {
            case .valid(let scalar):
                result += scalar
                position += scalar.count
            case .error(let length):
                for source in sources[position..<position + length] { result += units[source] }
                position += length
            case .emptyInput: return String(decoding: result, as: UTF8.self)
            }
        }
    }

    /// 拷贝一个链接该给什么：斟酌自己的、相对的，汉字看得懂；网址照原样。贴进 `[文字](…)` 还是这个链接。
    public static func copyable(_ link: String) -> String {
        LinkDestination(href: link) == .external ? pasteable(link) : readable(link)
    }

    /// 会把圆括号里的地址断开的换成编码：空白、尖括号、反斜杠，和配不上对的圆括号。
    private static func pasteable(_ link: String) -> String {
        var depth = 0, isPaired = true
        for scalar in link.unicodeScalars {
            depth += scalar == "(" ? 1 : scalar == ")" ? -1 : 0
            if depth < 0 { isPaired = false }
        }
        return link.unicodeScalars.reduce(into: "") { result, scalar in
            let isUnsafe = switch scalar {
            case "(", ")": !isPaired || depth != 0
            case "<", ">", "\\": true
            default: scalar.value < 0x20 || scalar.value == 0x7F || scalar.properties.isWhitespace
            }
            if isUnsafe { result += encoded(String(scalar)) } else { result.unicodeScalars.append(scalar) }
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
        return pasteable(result + rest)
    }

    /// 写全的地址，在 `document` 里放进图片、音视频时该写成什么：它们只认所在根文件夹里的，也不能写全，换成相对的。
    /// 不在那里面的怎么写都显示不出，照原样，断链检查会说为什么。
    static func forMedia(_ address: String, in document: ShownPath) -> String {
        guard let path = ShownPath.resolveLink(address, from: document), path.scope == document.scope,
              let relative = relativeNames(from: document.container.names, to: path.names, isExternal: document.isExternal).map({ relative($0) }),
              ShownPath.resolveLink(relative, from: document, isMedia: true) == path else { return address }
        return relative
    }

    /// 从这一篇走到 `target`，一级一级的：几个 `..`，再往下的各级名字。写进链接用 `relative(_:)`。
    /// 不在同一处的、别的外部文件夹里的，相对路径指不到，为空（`ShownPath.resolveLink`）。
    static func relativeNames(from document: WorkspacePath, to target: WorkspacePath) -> [String]? {
        guard target.scope == document.scope else { return nil }
        return relativeNames(from: document.container.names, to: target.names, isExternal: document.isExternal)
    }

    /// 从 `folder` 走到 `target`。外部文件夹走不出自己，所以里面不会有它的头一级。
    private static func relativeNames(from folder: [String], to target: [String], isExternal: Bool) -> [String]? {
        let shared = zip(folder, target).prefix { $0 == $1 }.count
        guard shared > 0 || !isExternal, target.count > shared else { return nil }
        return Array(repeating: "..", count: folder.count - shared) + target.dropFirst(shared)
    }
}
