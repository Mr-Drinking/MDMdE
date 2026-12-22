// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 粘贴图片和文件的地方：粘贴那一刻选中的那一段，没选就是光标。图片要先存进附件文件夹，链接晚一会儿才插进来，
/// 这时用户可能还在写，它跟着前后的增删走。位置都是 UTF-16 的。
public struct PastePlace: Equatable, Sendable {
    public private(set) var range: NSRange

    public init(_ selection: NSRange) { range = selection }

    /// `old` 这一段换成了 `newLength` 长的文字。
    ///   · 在前面改的：跟着移动；在后面改的：不动。正好在光标处接着写的字算在后面，链接插在它们前面；
    ///   · 选中的字自己被改过：不再指着它们，缩到改过的那一段后面，免得把新写的字换掉。
    /// `isEarlierPaste`：同一处先粘贴的那一个刚插进来，要排在它后面。
    public mutating func textDidChange(replacing old: NSRange, with newLength: Int, isEarlierPaste: Bool = false) {
        let startsAtInsertion = range.length == 0 && old.length == 0 && range.location == old.location
        if startsAtInsertion ? !isEarlierPaste : NSMaxRange(range) <= old.location { return }
        range = range.location >= NSMaxRange(old)
            ? NSRange(location: range.location + newLength - old.length, length: range.length)
            : NSRange(location: old.location + newLength, length: 0)
    }
}
