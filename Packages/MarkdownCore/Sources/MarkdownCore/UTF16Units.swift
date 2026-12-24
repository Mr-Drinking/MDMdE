// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

extension String {
    /// 全部 UTF-16 码元，整块取出来。
    ///
    /// 文本存储交出来的是系统字符串，Swift 逐个去取（遍历、`Array(utf16)`、逐字节比较）每个都要问它一次：108 万字取一遍 7 毫秒，
    /// 按字节比一遍 100 毫秒，整块取不到 0.1 毫秒。要看全文的地方一律先取成数组再看。
    var utf16Units: [UInt16] {
        let text = self as NSString, length = text.length
        guard length > 0 else { return [] }
        return [UInt16](unsafeUninitializedCapacity: length) { buffer, count in
            text.getCharacters(buffer.baseAddress!, range: NSRange(location: 0, length: length))
            count = length
        }
    }
}
