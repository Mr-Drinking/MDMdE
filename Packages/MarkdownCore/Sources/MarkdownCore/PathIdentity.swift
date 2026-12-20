// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 全工程唯一的路径 NFC 与大小写身份规则（ADR-007 / R6）。
// 保留磁盘精确大小写；写操作判重、收藏 KVS 键、仅大小写/NFC 外部改动识别等统一经过这里。

import Foundation

public struct PathIdentity: Hashable, Codable, Sendable {
    public let key: String
    public let caseSensitive: Bool

    public init(_ rawPath: String, caseSensitive: Bool = true) {
        self.caseSensitive = caseSensitive
        self.key = Self.canonicalKey(for: rawPath, caseSensitive: caseSensitive)
    }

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

    public static func diskIdentity(forFilePath path: String, caseSensitive: Bool = false) -> PathIdentity {
        PathIdentity(normalizeFilePath(path), caseSensitive: caseSensitive)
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

    /// `candidate` 是否等于 `prefix` 或位于 `prefix/` 之下。
    public static func matches(_ candidate: String, prefix: String, caseSensitive: Bool = true) -> Bool {
        let c = canonicalKey(for: candidate, caseSensitive: caseSensitive)
        let p = canonicalKey(for: prefix, caseSensitive: caseSensitive)
        guard !p.isEmpty else { return false }
        if p == "/" { return c.hasPrefix("/") }
        return c == p || c.hasPrefix(p + "/")
    }

    /// `candidate` 是否严格位于 `ancestor/` 之下（不包含 `ancestor` 自身）。
    public static func isStrictDescendant(_ candidate: String, of ancestor: String, caseSensitive: Bool = true) -> Bool {
        let c = canonicalKey(for: candidate, caseSensitive: caseSensitive)
        let a = canonicalKey(for: ancestor, caseSensitive: caseSensitive)
        guard !a.isEmpty else { return false }
        if a == "/" { return c != "/" && c.hasPrefix("/") }
        return c.hasPrefix(a + "/")
    }

    /// 按路径段将 `candidate` 中的 `oldPrefix` 替换为 `newPrefix`，保留后续各段原写法；不匹配返回 nil。
    public static func rewritten(
        _ candidate: String,
        from oldPrefix: String,
        to newPrefix: String,
        caseSensitive: Bool = true
    ) -> String? {
        guard !oldPrefix.isEmpty else { return nil }
        let cParts = candidate.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let pParts = oldPrefix.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !pParts.isEmpty, cParts.count >= pParts.count else { return nil }
        for (a, b) in zip(cParts, pParts) {
            if !equals(a, b, caseSensitive: caseSensitive) { return nil }
        }
        let rest = cParts.dropFirst(pParts.count)
        if rest.isEmpty { return newPrefix }
        return newPrefix + "/" + rest.joined(separator: "/")
    }

    /// 按原路径最长前缀只替换一次（防止 A→B、B→C 级联改写）。
    public static func rewritten(
        _ candidate: String,
        using mappings: [String: String],
        caseSensitive: Bool = true
    ) -> String? {
        let indexed = Dictionary(
            mappings.map { (PathIdentity($0.key, caseSensitive: caseSensitive), $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        for prefix in [candidate] + WorkspacePath.ancestors(of: candidate) {
            if let target = indexed[PathIdentity(prefix, caseSensitive: caseSensitive)] {
                return rewritten(candidate, from: prefix, to: target, caseSensitive: caseSensitive)
            }
        }
        return nil
    }
}
