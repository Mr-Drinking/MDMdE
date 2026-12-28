// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 外部文件夹的挂载表里记着什么、怎么存（ADR-007「外部文件夹」）。打开、占着访问的那一半在 App 的 `ExternalFolderMounts`。

import Foundation

/// 用「打开文件夹…」挂上的文件夹，按挂上的先后。哪一个、叫什么、凭什么找回来，三样分开记。
public struct ExternalFolderTable: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        /// 哪一个。里面的路径从它起（`WorkspacePath.init(externalFolder:)`），标签页、收藏都认它：一直不变，移除以后也不给别的用。
        public let id: UUID
        /// 在列表里叫什么，写在链接里的也是它，各行不重。挂上、重新选的那一下定，别的文件夹改名、移除都不动它。
        public fileprivate(set) var name: String
        /// 定名字的时候文件夹自己叫什么。再选一次，它没有变的，名字也不变。
        fileprivate var folderName: String
        /// 下次启动凭它找回文件夹。
        public fileprivate(set) var bookmark: Data
    }

    public private(set) var rows: [Row] = []

    public init() {}

    public subscript(id: UUID) -> Row? { rows.first { $0.id == id } }

    /// 用户选了这个文件夹，它自己叫 `folderName`。没有这一行的添在最后。
    public mutating func pick(_ id: UUID, folderName: String, bookmark: Data) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else {
            rows.append(Row(id: id, name: unusedName(folderName), folderName: folderName, bookmark: bookmark))
            return
        }
        rows[index].bookmark = bookmark
        guard rows[index].folderName != folderName else { return }
        rows[index].folderName = folderName
        rows[index].name = unusedName(folderName, besides: id)
    }

    /// 书签重做了一份。
    public mutating func renew(_ bookmark: Data, for id: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].bookmark = bookmark
    }

    public mutating func remove(_ id: UUID) { rows.removeAll { $0.id == id } }

    private func unusedName(_ folderName: String, besides id: UUID? = nil) -> String {
        var used = Set(rows.filter { $0.id != id }.map(\.name))
        return ExternalFolderNaming.unique(folderName, among: &used)
    }

    // MARK: 存盘

    /// 键名从 0.6.2 沿用下来，已经挂着的文件夹升级后都还在。
    private struct SavedRow: Codable {
        let id: UUID
        let displayName: String
        /// 0.6.2 没有它：那时 `displayName` 存的就是文件夹自己叫什么，重了到列出来时才加序号，冒号还写成斜杠。
        let folderName: String?
        let bookmarkData: Data
    }

    /// 读回存下来的。0.6.2 存的名字在这里换成现在的写法。
    /// - Returns: `isComplete` 为 false 的有读不出的：不能当成没有挂过，原样要另存一份，指着外部文件夹的记录都不能清。
    public static func decode(_ data: Data?) -> (table: ExternalFolderTable, isComplete: Bool) {
        var table = ExternalFolderTable()
        guard let data else { return (table, true) }
        guard let saved = try? JSONDecoder().decode([Lossy<SavedRow>].self, from: data) else { return (table, false) }
        let rows = saved.compactMap(\.value)
        // 定过名字的先占着，再给没定过的定
        var used = Set(rows.filter { $0.folderName != nil }.map(\.displayName))
        table.rows = rows.map { row in
            let folderName = row.folderName ?? ExternalFolderNaming.nameOnDisk(row.displayName)
            let name = row.folderName == nil ? ExternalFolderNaming.unique(folderName, among: &used) : row.displayName
            return Row(id: row.id, name: name, folderName: folderName, bookmark: row.bookmarkData)
        }
        return (table, rows.count == saved.count)
    }

    public func encode() -> Data? {
        let encoder = JSONEncoder()
        // 没变的每次写出来都一样，好比较
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(rows.map { SavedRow(id: $0.id, displayName: $0.name, folderName: $0.folderName, bookmarkData: $0.bookmark) })
    }
}
