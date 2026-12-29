// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 「统一所有文稿的格式」以前的原件，一篇一份，存在 App 自己的目录里，在设置里恢复或者删除。
///
/// 不放在文稿旁边：几百个副本会进文件列表、搜索和 iCloud，下次统一格式又被改一遍。
/// 只有用户在设置里恢复、删除才拿掉，App 不自己清。
public struct KeptOriginals: Sendable {
    public struct Record: Equatable, Sendable {
        public let path: WorkspacePath
        /// 原件的字节，一个不差。
        public let original: Data
        /// 改完写进去的那些字节的指纹。文稿现在还是它，说明以后没有再改过，才能换回原件。
        public let rewritten: Data
    }

    private struct Stored: Codable {
        var version = 1
        let path: String
        let original: Data
        let rewritten: Data
    }

    private let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// 改 `path` 以前先留一份，写盘、读回核对都成了才返回。上次统一以后没有再改过的，留着更早的那一份。
    public func keep(_ original: Data, of path: WorkspacePath, rewrittenAs written: Data) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory, flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)

        let target = file(for: path), older = read(target)
        // 认不出的不盖掉，挪到一边
        if older == nil, FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.moveItem(at: target, to: target.appendingPathExtension(UUID().uuidString))
        }
        let isUntouched = older?.rewritten == SessionBackup.digest(original)
        let stored = Stored(path: path.stored, original: isUntouched ? older!.original : original, rewritten: SessionBackup.digest(written))
        let data = try JSONEncoder().encode(stored), temporary = directory.appendingPathComponent(UUID().uuidString + ".tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary, options: .withoutOverwriting)
        guard try Data(contentsOf: temporary) == data else { throw CocoaError(.fileWriteUnknown) }
        guard rename(temporary.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// 留着的都有哪些，认不出的不在里面。
    public func all() -> [Record] { files.compactMap(read) }

    public var count: Int { files.count }

    public func remove(_ path: WorkspacePath) throws {
        do { try FileManager.default.removeItem(at: file(for: path)) } catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }

    /// 连同认不出、挪到一边的。
    public func removeAll() throws {
        do { try FileManager.default.removeItem(at: directory) } catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }

    private var files: [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.sorted().map { directory.appendingPathComponent($0) }
    }

    /// 名字从路径算，一篇只有一份；路径里什么字都有，不直接拿来当文件名。
    private func file(for path: WorkspacePath) -> URL {
        let name = SessionBackup.digest(Data(path.stored.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".json")
    }

    private func read(_ file: URL) -> Record? {
        guard let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == 1,
              let path = WorkspacePath(stored: stored.path), self.file(for: path).lastPathComponent == file.lastPathComponent else { return nil }
        return Record(path: path, original: stored.original, rewritten: stored.rewritten)
    }
}
