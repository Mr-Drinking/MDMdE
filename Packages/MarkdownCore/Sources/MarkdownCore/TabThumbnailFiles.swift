// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 标签页总览的缩略图在磁盘上怎么放（docs/safari-tabs.md「标签页总览」）。
///
/// 一个标签页一个文件，文件名写明是哪个标签页、拍的是哪一页、深色还是浅色。不另记清单：取的时候拿文件名和标签页此刻停的那一页比，
/// 对不上就不用。换了账号、文稿不在了、上次删到一半，都靠这一比挡住，不会把别的文稿的画面当成这一篇。
/// 丢了、读不出来只是少一张图，所以读写出错都不往外抛。
public struct TabThumbnailFiles: Sendable {
    public struct Item: Equatable, Sendable {
        public let url: URL
        public let isDark: Bool
    }

    private let folder: URL

    public init(folder: URL) { self.folder = folder }

    /// 存一张，替掉这个标签页原来的。先写好新的再删旧的，中途被结束也不会一张都不剩。
    public func save(_ data: Data, tab: UUID, page: TabPage, isDark: Bool) {
        let name = Self.name(tab: tab, page: page, isDark: isDark)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch { return }
        for old in names(of: tab) where old != name { remove(old) }
    }

    /// 这些标签页停在这一页时的缩略图，没有的不在结果里。
    public func items(for tabs: [UUID: TabPage]) -> [UUID: Item] {
        let names = Set(allNames())
        return tabs.reduce(into: [:]) { found, tab in
            for isDark in [false, true] {
                let name = Self.name(tab: tab.key, page: tab.value, isDark: isDark)
                if names.contains(name) { found[tab.key] = Item(url: folder.appendingPathComponent(name), isDark: isDark) }
            }
        }
    }

    public func remove(tab: UUID) {
        for name in names(of: tab) { remove(name) }
    }

    /// 文稿改了名、移了位置，还是那一篇：文件跟着换名。
    public func rename(tab: UUID, from old: TabPage, to new: TabPage) {
        for isDark in [false, true] {
            let source = folder.appendingPathComponent(Self.name(tab: tab, page: old, isDark: isDark))
            let target = folder.appendingPathComponent(Self.name(tab: tab, page: new, isDark: isDark))
            try? FileManager.default.moveItem(at: source, to: target)
        }
    }

    /// 只留这些标签页停在这一页时的，其余全删：关掉了的、换了页的、不认识的。
    public func keepOnly(_ tabs: [UUID: TabPage]) {
        let kept = Set(tabs.flatMap { tab in [false, true].map { Self.name(tab: tab.key, page: tab.value, isDark: $0) } })
        for name in allNames() where !kept.contains(name) { remove(name) }
    }

    // MARK: 文件名

    /// 路径可能很长，也不该从文件名里看出来，用摘要。文稿页只算路径，预览标签页前面多写是哪一种。
    private static func name(tab: UUID, page: TabPage, isDark: Bool) -> String {
        let path = page.documentPath?.address ?? ""
        let content = switch page {
        case .startPage, .document: path
        case .settings: "settings\n"
        case .preview: "preview\n\(path)"
        case .splitPreview: "splitPreview\n\(path)"
        }
        let digest = SessionBackup.digest(Data(content.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return "\(tab.uuidString)-\(digest)-\(isDark ? "dark" : "light").heic"
    }

    private func names(of tab: UUID) -> [String] {
        allNames().filter { $0.hasPrefix(tab.uuidString + "-") }
    }

    private func allNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    private func remove(_ name: String) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }
}
