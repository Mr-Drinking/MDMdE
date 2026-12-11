// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 粘贴、拖入的内容里同时有文字和图片时用哪个（作者定，2026-12-12：文字优先）。
// Numbers、Excel 拷单元格，备忘录拷图文时，剪贴板里除了文字还带一张图，这时要粘文字；
// 网页上拷图片时附带的文字只是图片的网址，这时要存图片。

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
