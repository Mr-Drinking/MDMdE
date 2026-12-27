// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 地址栏、链接里写的一串字：开头是哪一处，后面是那里面的路径。只认`Local://`、`iCloud://`、`External://`、`Settings://`（作者定）。
public struct AddressInput: Equatable, Sendable {
    public enum Place: Equatable, Sendable {
        case files(WorkspaceDisplayScope)
        case settings
    }

    /// 没写开头的为空：文稿几处都找，设置一定要写。
    public let place: Place?
    public let path: String

    private static let prefixes = [WorkspaceDisplayScope.workspace, .iCloud, .external].map { ($0.prefix, Place.files($0)) } + [(SettingsMap.prefix, Place.settings)]
    /// 四种开头，`://` 前面的。
    static let schemes = prefixes.map { String($0.0.prefix { $0 != ":" }) }

    /// 地址栏里写的。开头不分大小写；中文键盘打出来的冒号是全角的，也认。
    public init(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for (prefix, place) in Self.prefixes {
            // 按 Unicode 标量数，理由见 `WorkspacePath.components`；全角的冒号、斜杠也是一个
            let length = prefix.unicodeScalars.count, head = String(text.unicodeScalars.prefix(length))
            guard head.compare(prefix, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame else { continue }
            self.place = place
            path = String(text.unicodeScalars.dropFirst(length)).trimmingCharacters(in: .whitespaces)
            return
        }
        place = nil
        path = text
    }

    /// 文稿里的链接写的，没有写这几种开头的为 nil。链接本来就分大小写（作者定）：开头要一字不差，写错的见 `corrected(_:)`。
    /// 路径只到 `#`、`?` 为止，百分号编码解开了。
    public init?(link: String) {
        let link = WorkspacePath.place(in: link)
        for (prefix, place) in Self.prefixes {
            guard let written = link.removing(prefix: prefix) else { continue }
            self.place = place
            path = LinkAddress.decoded(written)
            return
        }
        return nil
    }

    /// 链接写的是不是斟酌自己的地址，开头写得差一点的也算。
    public static func isAppAddress(_ link: String) -> Bool { AddressInput(link: link) != nil || corrected(link) != nil }

    /// 链接的开头写得差一点的：大小写不对，冒号、斜杠是全角的，少了斜杠。返回把开头改对的链接（`icloud://笔记` → `iCloud://笔记`），后面照原样；
    /// 写对了的、不是这几种开头的为 nil。
    ///
    /// 不认出来的话，`iCloud：//笔记/甲.md` 会当成一个叫「iCloud：」的文件夹，还建议去新建；`iCloud:/笔记/甲.md` 会说成不支持 `iCloud:` 开头的。
    static func corrected(_ link: String) -> String? {
        guard AddressInput(link: link) == nil else { return nil }
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        for (prefix, _) in prefixes {
            // 预览交来的已经是百分号编码。少斜杠的只认半角的冒号，那样本来就不是路径；全角的可以是文件夹的名字。
            // 两个冒号的是代码：正文里没加反引号的 `Vec<settings::Config>` 会当成 `<地址>`
            let slash = "(?:/|／|%2F|%EF%BC%8F)", head = "^\(prefix.prefix { $0 != ":" })(?:(?::|：|%3A|%EF%BC%9A)\(slash){2}|:(?!:)\(slash)?)"
            if let head = link.range(of: head, options: [.regularExpression, .caseInsensitive]) { return prefix + link[head.upperBound...] }
        }
        return nil
    }
}
