// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 粘贴、拖入的内容里同时有文字和图片时用哪个（作者定，2026-12-12：文字优先）。
// Numbers、Excel 拷单元格，备忘录拷图文时，剪贴板里除了文字还带一张图，这时要粘文字；
// 网页上拷图片时附带的文字只是图片的网址，这时要存图片。
// 既不是图片也不是文字的文件（PDF 等）这一版不加进文稿：系统默认会插入本机的 file:// 路径（0.2.3 验收 2.11）。

import Foundation

public enum PasteContentRule {

    /// - Parameters:
    ///   - hasImage: 内容里有没有图片。
    ///   - plainText: 内容里的纯文字，没有就是 nil。
    public static func prefersImage(hasImage: Bool, plainText: String?) -> Bool {
        guard hasImage else { return false }
        guard let text = plainText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return true }
        return isBareWebAddress(text)
    }

    /// 粘贴、拖入的一项内容怎么处理。
    public enum ItemHandling: Equatable, Sendable {
        /// 存成图片，插入 `![](…)`
        case image
        /// 交给系统按文字插入
        case text
        /// 别的文件（PDF、视频、压缩包……）：这一版不加进文稿。系统默认会插入一长串本机的 `file://` 路径，不能放行。
        case unsupportedFile
    }

    /// - Parameters:
    ///   - hasImage: 这一项里有没有图片。
    ///   - plainText: 这一项里的纯文字，没有就是 nil。
    ///   - hasTextType: 这一项有没有文字类型（纯文字、富文本、HTML 等）。
    ///   - hasWebAddress: 这一项有没有网址类型（不算本机文件地址）。
    public static func handling(hasImage: Bool, plainText: String?, hasTextType: Bool, hasWebAddress: Bool) -> ItemHandling {
        if prefersImage(hasImage: hasImage, plainText: plainText) { return .image }
        if hasTextType || hasWebAddress || plainText != nil { return .text }
        return .unsupportedFile
    }

    /// 一次粘贴或拖入好几项时（比如在「文件」里多选几张图一起拖进来），每项各占一段，中间空一行。
    /// 系统默认只隔一个空格，几张图的链接会挤在同一行。
    public static func joinedItems(_ pieces: [String]) -> String {
        pieces.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// 整段文字只是一个网址（没有空白，`http`、`https` 开头，带主机名）。
    static func isBareWebAddress(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false
        else { return false }
        return true
    }
}
