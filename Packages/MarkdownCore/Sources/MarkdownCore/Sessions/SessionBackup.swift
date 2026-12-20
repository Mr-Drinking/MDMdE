// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// 账号和代次在打开原件时确定。换号后不能用新账号给旧稿补签身份。
public struct BackupOrigin: Codable, Sendable {
    public let url: URL
    public let fileID: String?
    public let account: Data?
    public let generation: UUID?

    public init(url: URL, fileID: String?, account: Data? = nil, generation: UUID? = nil) {
        self.url = url
        self.fileID = fileID
        self.account = account
        self.generation = generation
    }

    func sameLocation(_ other: Self?) -> Bool {
        guard let other, url == other.url, generation == other.generation else { return false }
        if generation == nil { return account == nil && other.account == nil }
        guard let account, !account.isEmpty, let current = other.account, !current.isEmpty else { return false }
        return SyncAccountIdentity.isSame(account, current)
    }

    func matches(_ other: Self?) -> Bool {
        fileID != nil && fileID == other?.fileID && sameLocation(other)
    }
}

/// text逐字节保留编辑器原文。只有判断是否已经保存时才按正常写盘规则处理尾空行。
public struct SessionBackup: Codable, Sendable {
    public let id: SessionID
    public let revision: Int
    public let text: String
    public let logicalPath: String
    public let origin: BackupOrigin
    public let fingerprint: Data
    public let legacyEncoding: String?
    public let detached: Bool
    public let tabIDs: [UUID]

    public static func digest(_ bytes: Data) -> Data {
        #if canImport(CryptoKit)
        Data(SHA256.hash(data: bytes))
        #else
        Data(SHA256Digest.hash(Array(bytes)))
        #endif
    }

    enum Recovery { case readOnly, alreadySaved, conflict, resume }

    @available(macOS 14, iOS 17, *)
    @MainActor
    func recovery(disk: Data?) -> Recovery {
        recovery(fingerprint: disk.map(Self.digest))
    }

    @available(macOS 14, iOS 17, *)
    @MainActor
    func recovery(fingerprint current: Data?) -> Recovery {
        guard !detached, let current else { return .readOnly }
        if current == Self.digest(Data(text.utf8)) { return .alreadySaved }
        // 原件仍是旧版时，单独增加的尾空行也属于未存输入。
        if current == fingerprint { return .resume }
        let written = DocumentSaveSnapshot(editorText: text, isMarkdown: DocumentSessionCore.isMarkdownFile(logicalPath))
        return current == Self.digest(Data(written.diskText.utf8)) ? .alreadySaved : .conflict
    }
}

public struct BackupInventory: Sendable {
    var drafts: [SessionBackup] = []
    var unreadable = false
}

public protocol SessionBackupStorage: Sendable {
    func list() async throws -> BackupInventory
    func write(_ backup: SessionBackup) async throws
    func remove(_ id: SessionID, through revision: Int) async throws
}

/// 单独的目录，不经过工作区的文件协调或索引。临时文件与正式文件在同一个卷上。
public actor BackupDirectory: SessionBackupStorage {
    private let directory: URL
    private let manager = FileManager.default

    public init(_ directory: URL) { self.directory = directory }

    private func prepare() throws {
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw CocoaError(.fileWriteNoPermission) }
        #if os(iOS) || os(macOS)
        var url = directory
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try url.setResourceValues(flags)
        #endif
    }

    private struct Record: Codable {
        let version: Int
        let backup: SessionBackup
        let checksum: Data
    }

    private func checksum(_ backup: SessionBackup) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return SessionBackup.digest(try encoder.encode(backup))
    }

    private func file(_ id: UUID, ext: String = "json") -> URL {
        directory.appendingPathComponent(id.uuidString + "." + ext)
    }

    private func read(_ url: URL, id: UUID) throws -> SessionBackup {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
        let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: url))
        let draft = record.backup
        guard record.version == 1, draft.id == id, draft.revision >= 0, draft.revision < Int.max,
              !draft.logicalPath.isEmpty, draft.origin.url.isFileURL, draft.fingerprint.count == 32,
              try checksum(draft) == record.checksum else { throw CocoaError(.fileReadCorruptFile) }
        return draft
    }

    public func list() throws -> BackupInventory {
        try prepare()
        var result = BackupInventory()
        for name in try manager.contentsOfDirectory(atPath: directory.path).sorted() {
            guard let id = UUID(uuidString: (name as NSString).deletingPathExtension) else {
                result.unreadable = true
                continue
            }
            if name == file(id, ext: "tmp").lastPathComponent {
                // 只清本目录中本格式留下的普通临时文件，不递归移除目录。
                let temp = file(id, ext: "tmp")
                if (try? temp.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    try? manager.removeItem(at: temp)
                }
            } else if name == file(id).lastPathComponent, let draft = try? read(file(id), id: id) {
                result.drafts.append(draft)
            } else {
                result.unreadable = true
            }
        }
        return result
    }

    private func existing(_ id: UUID) throws -> SessionBackup? {
        do { return try read(file(id), id: id) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
    }

    public func write(_ backup: SessionBackup) throws {
        try prepare()
        if let old = try existing(backup.id), old.revision > backup.revision { throw CocoaError(.fileWriteUnknown) }
        let record = Record(version: 1, backup: backup, checksum: try checksum(backup))
        let data = try JSONEncoder().encode(record)
        let temp = file(backup.id, ext: "tmp")
        let target = file(backup.id)
        defer {
            if (try? temp.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                try? manager.removeItem(at: temp)
            }
        }
        try data.write(to: temp, options: .withoutOverwriting)
        guard try Data(contentsOf: temp) == data else { throw CocoaError(.fileWriteUnknown) }
        guard rename(temp.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    public func remove(_ id: UUID, through revision: Int) throws {
        try prepare()
        guard let saved = try existing(id), saved.revision <= revision else { return }
        try manager.removeItem(at: file(id))
    }
}

/// 在取得快照的同一次主线程调用中登记顺序。后台写完才确认，旧保存的回调不能删掉较新的备份。
@MainActor
public final class SessionBackups {
    public enum Issue: Hashable { case unreadable, writeFailed, removalFailed }
    public var onIssue: ((Issue) -> Void)?
    private var reported: Set<Issue> = []
    private let storage: any SessionBackupStorage
    private var tail: Task<Void, Never>?

    public init(storage: any SessionBackupStorage) { self.storage = storage }

    private func report(_ issue: Issue) {
        if reported.insert(issue).inserted { onIssue?(issue) }
    }

    public func list() async -> [SessionBackup] {
        await drain()
        do {
            let inventory = try await storage.list()
            if inventory.unreadable { report(.unreadable) }
            return inventory.drafts
        } catch {
            report(.unreadable)
            return []
        }
    }

    @discardableResult
    func write(_ backup: SessionBackup, reporting: Bool = true) -> Task<Bool, Never> {
        let write = Task { [tail] in
            await tail?.value
            do {
                try await storage.write(backup)
                return true
            } catch {
                if reporting { report(.writeFailed) }
                return false
            }
        }
        tail = Task { _ = await write.value }
        return write
    }

    @discardableResult
    func remove(_ id: UUID, through revision: Int) -> Task<Void, Never> {
        let task = Task { [tail] in
            await tail?.value
            do { try await storage.remove(id, through: revision) }
            catch { report(.removalFailed) }
        }
        tail = task
        return task
    }

    public func drain() async { await tail?.value }
}
