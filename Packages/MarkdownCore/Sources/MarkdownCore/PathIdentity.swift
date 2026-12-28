// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 全工程唯一的 NFC 与大小写规则（ADR-007 / R6）：一级名字、磁盘地址、收藏的 KVS 键怎样算同一个。
// 保留磁盘精确大小写。工作区里的路径自己会比，见 `WorkspacePath`。

import Foundation

public enum PathIdentity {
    public static func nfc(_ raw: String) -> String {
        raw.precomposedStringWithCanonicalMapping
    }

    /// 规范化文件路径（剥离末尾斜杠与 Darwin `/private/var` 前缀，统一真机 `/var/mobile` 与 `/private/var/mobile` 键名）。
    public static func normalizeFilePath(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        if result.hasPrefix("/private/var/") || result == "/private/var" {
            result.removeFirst("/private".count)
        }
        return result
    }

    /// 统一规范化键：NFC；不区分大小写时先 NFC，再 caseInsensitive folding，再 NFC
    /// （部分预组合字符在折叠时会被拆开，末尾再做一次 NFC 保证键稳定）。
    public static func canonicalKey(for path: String, caseSensitive: Bool = false) -> String {
        let composed = nfc(path)
        guard !caseSensitive else { return composed }
        return composed
            .folding(options: [.caseInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
    }

    /// 去掉首尾斜杠后的不区分大小写 NFC 身份键（用于收藏 KVS 键等规范路径）。
    public static func canonicalKeyTrimmingSlashes(_ path: String) -> String {
        canonicalKey(for: path.trimmingCharacters(in: CharacterSet(charactersIn: "/")), caseSensitive: false)
    }

    public static func equals(_ lhs: String, _ rhs: String, caseSensitive: Bool = false) -> Bool {
        canonicalKey(for: lhs, caseSensitive: caseSensitive) == canonicalKey(for: rhs, caseSensitive: caseSensitive)
    }

    public static func equalsDiskURL(_ lhs: URL, _ rhs: URL, caseSensitive: Bool = false) -> Bool {
        let l = normalizeFilePath(lhs.standardizedFileURL.path)
        let r = normalizeFilePath(rhs.standardizedFileURL.path)
        return equals(l, r, caseSensitive: caseSensitive)
    }

    /// 两个磁盘地址之间是否仅差大小写或 NFC/NFD 写法（同一父目录、同一文件名）。
    public static func isCaseOrNFCOnlyChange(from oldURL: URL, to newURL: URL) -> Bool {
        equalsDiskURL(oldURL, newURL, caseSensitive: false)
    }

    /// 磁盘地址 `candidate` 就是 `folder`，或者在它里面。大小写要一样，写法是 NFC 还是 NFD 不管。
    public static func isSameOrDescendant(_ candidate: String, of folder: String) -> Bool {
        let candidate = nfc(candidate), folder = nfc(folder)
        guard !folder.isEmpty else { return false }
        // 都规范化过了，写法一样字节就一样。按字节比，理由见 `WorkspacePath.components(of:)`
        return candidate == folder || candidate.utf8.starts(with: (folder == "/" ? folder : folder + "/").utf8)
    }
}
