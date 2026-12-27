// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import UIKit
import UniformTypeIdentifiers

/// 「拷贝路径」放进剪贴板的：给人看的文字，旁边另放一份写进链接里用的地址，粘进链接时用它（`FormatBarModule`）。
///
/// 文字照原样，名字里有空格、`#` 的写进链接会断、会指到别处；编过码的又不好认，在别的 App 里也没有用。别的 App 只看得到文字。
enum CopiedPath {
    /// 只有斟酌自己认，不用登记。
    private static let addressType = "io.github.mr-drinking.mdmde.link-address"

    /// `address` 是写全的，已经编过码。
    static func copy(_ text: String, address: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text, addressType: Data(address.utf8)]])
    }

    /// 剪贴板里是「拷贝路径」拷的：写进链接里用的地址。不是的为 nil。
    static var address: String? {
        let board = UIPasteboard.general
        guard board.contains(pasteboardTypes: [addressType]) else { return nil }
        return board.data(forPasteboardType: addressType).map { String(decoding: $0, as: UTF8.self) }
    }
}
