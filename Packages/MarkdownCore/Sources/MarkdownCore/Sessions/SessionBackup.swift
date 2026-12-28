// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// 账号和代次在打开原件时确定。换号后不能用新账号给旧稿补签身份。
/// 地址是绝对地址，自家数据容器里的只在写它的那次安装里有效，读回来先换成现在的（`SessionBackup.relocated`）。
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
        guard let other, PathIdentity.equalsDiskURL(url, other.url, caseSensitive: true), generation == other.generation else { return false }
        if generation == nil { return account == nil && other.account == nil }
        guard let account, !account.isEmpty, let current = other.account, !current.isEmpty else { return false }
        return SyncAccountIdentity.isSame(account, current)
    }

    /// 打开它的 Apple 账号和 `current` 的不是同一个：同一条路径，现在放着的是别的账号的东西。
    /// 现在是哪个账号读不出的不算（iCloud 用不了，本来就打不开）；当初没读出来的，容器代次也换过了才算。
    func isFromAnotherAccount(than current: Self?) -> Bool {
        guard generation != nil, let current, let account = current.account, !account.isEmpty else { return false }
        guard let own = self.account, !own.isEmpty else { return generation != current.generation }
        return !SyncAccountIdentity.isSame(own, account)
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
    public private(set) var logicalPath: WorkspacePath
    public private(set) var origin: BackupOrigin
    public let fingerprint: Data
    public let legacyEncoding: String?
    public let detached: Bool
    public let tabIDs: [UUID]
    /// 冲突还没处理，不能仅凭磁盘字节相同恢复写入。这一项和下一项只记真的，没有就空着、不编码：校验和按重新编码的结果算，
    /// 改成必有的，已经存下的备份就全读不出，没存的字也没了。
    var unresolvedConflict: Bool? = nil
    /// `legacyEncoding` 是用户看过、确认了的，恢复时照它读原件。没有这一项的是 App 自己认的，可能认错，仍要和现在认出来的对得上。
    var isEncodingConfirmed: Bool? = nil

    var confirmedEncoding: String? { isEncodingConfirmed == true ? legacyEncoding : nil }

    public static func digest(_ bytes: Data) -> Data {
        #if canImport(CryptoKit)
        Data(SHA256.hash(data: bytes))
        #else
        Data(SHA256Digest.hash(Array(bytes)))
        #endif
    }

    /// 重启后恢复以前先调。App更新、重装以后，系统会给数据容器换一个目录名，里面的文件原样搬过去：本机文稿按逻辑路径认，
    /// 地址换成这条路径现在的。文件标识不换，同一个位置成了另一个文件的照旧进冲突。
    /// 外部文件夹、iCloud里的不换，地址对不上就是换了地方。
    public func relocated(to address: URL?) -> SessionBackup {
        guard let address, logicalPath.scope == .local,
              origin.account == nil, origin.generation == nil else { return self }
        var copy = self
        copy.origin = BackupOrigin(url: address, fileID: origin.fileID)
        return copy
    }

    /// 所在的外部文件夹在列表里换了名字。原件的地址不变。
    public func renamed(to path: WorkspacePath) -> SessionBackup {
        var copy = self
        copy.logicalPath = path
        return copy
    }

    enum Recovery { case readOnly, alreadySaved, conflict, resume }

    /// 重启恢复和冻结重载共用。正文没变、文件标识却换了：可能是系统重新下载的同一篇，也可能是后来占了同名位置的另一份，
    /// 分不出来，交给用户在冲突里选，不悄悄写进去。
    @available(macOS 14, iOS 17, *)
    @MainActor
    func recovery(fingerprint current: Data?, encoding: DocumentEncoding, at location: BackupOrigin?) -> Recovery {
        let decision = recovery(fingerprint: current)
        // 指纹一样就是同一串字节，认出来的编码却和写备份时不同：备份里的字是照错的编码读的，接着存就盖掉了原件
        let isSameReading = encoding.isIntact && encoding.legacyName == legacyEncoding
        return decision == .resume && !(isSameReading && origin.matches(location)) ? .conflict : decision
    }

    @available(macOS 14, iOS 17, *)
    @MainActor
    func recovery(fingerprint current: Data?) -> Recovery {
        guard !detached, let current else { return .readOnly }
        if unresolvedConflict == true { return .conflict }
        if current == Self.digest(Data(text.utf8)) { return .alreadySaved }
        // 原件仍是旧版时，单独增加的尾空行也属于未存输入。
        if current == fingerprint { return .resume }
        let written = DocumentSaveSnapshot(editorText: text, isMarkdown: logicalPath.isMarkdown)
        return current == Self.digest(Data(written.diskText.utf8)) ? .alreadySaved : .conflict
    }
}

public struct BackupInventory: Sendable {
    var drafts: [SessionBackup] = []
    /// 认不出的记录，按文件名和内容摘要区分：同一份不重复提示，换了内容或新出现的另算。
    var unreadable: Set<String> = []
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
    /// 目录建好并标了排除系统备份以后，后续写入不再重复设置；写入失败时下次重新检查。
    private var prepared = false
    /// 本进程写过或读到的正式记录版本。每次停笔都写，不为比较版本重读、重解码整份旧记录。
    /// 列举时认不出的那份不进这里，写同一ID时仍去读它，读不出就不覆盖。
    private var revisions: [UUID: Int] = [:]

    public init(_ directory: URL) { self.directory = directory }

    private func prepareOnce() throws {
        guard !prepared else { return }
        try prepare()
        prepared = true
    }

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

    /// 落盘的写法是第几版。改了里面任何一项的写法就加一，路径怎么写也算。退回旧版App时，旧版见它不是自己那一版就不动，只提示一次；
    /// 不加的话会照旧写法去认，接到别的位置，或者给同一个文件再开一个能写的会话。
    private static let version = 2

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
        guard record.version == Self.version, draft.id == id, draft.revision >= 0, draft.revision < Int.max,
              !draft.logicalPath.names.isEmpty, draft.origin.url.isFileURL, draft.fingerprint.count == 32,
              try checksum(draft) == record.checksum else { throw CocoaError(.fileReadCorruptFile) }
        return draft
    }

    public func list() throws -> BackupInventory {
        try prepare()
        prepared = true
        revisions = [:]
        var result = BackupInventory()
        for name in try manager.contentsOfDirectory(atPath: directory.path).sorted() {
            guard let id = UUID(uuidString: (name as NSString).deletingPathExtension) else {
                result.unreadable.insert(signature(of: name))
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
                revisions[id] = draft.revision
            } else {
                result.unreadable.insert(signature(of: name))
            }
        }
        return result
    }

    /// 读不出内容的（目录、没有权限）只按名字区分。
    private func signature(of name: String) -> String {
        let url = directory.appendingPathComponent(name)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let data = try? Data(contentsOf: url) else { return name }
        return name + ":" + SessionBackup.digest(data).map { String(format: "%02x", $0) }.joined()
    }

    private func existing(_ id: UUID) throws -> SessionBackup? {
        do { return try read(file(id), id: id) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
    }

    private func savedRevision(_ id: UUID) throws -> Int? {
        if let known = revisions[id] { return known }
        return try existing(id)?.revision
    }

    public func write(_ backup: SessionBackup) throws {
        do { try writeRecord(backup) } catch {
            prepared = false
            throw error
        }
        revisions[backup.id] = backup.revision
    }

    private func writeRecord(_ backup: SessionBackup) throws {
        try prepareOnce()
        if let old = try savedRevision(backup.id), old > backup.revision { throw CocoaError(.fileWriteUnknown) }
        let record = Record(version: Self.version, backup: backup, checksum: try checksum(backup))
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
        try prepareOnce()
        guard let saved = try savedRevision(id), saved <= revision else { return }
        do {
            try manager.removeItem(at: file(id))
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            // 记着的版本已经不在磁盘上，没有要删的。
        }
        revisions[id] = nil
    }
}

/// 在取得快照的同一次主线程调用中登记顺序。后台写完才确认，旧保存的回调不能删掉较新的备份。
@MainActor
public final class SessionBackups {
    public enum Issue: Hashable { case unreadable, writeFailed, removalFailed }
    /// 同一种问题报过就不再报，好了（`onRecovery`）以后又出才再报一次。
    public var onIssue: ((Issue) -> Void)?
    public var onRecovery: ((Issue) -> Void)?
    private var reported: Set<Issue> = []
    /// 写不进的那几份，记着是第几版。这一版以后的写进去了、不用再备份了才算好：一份大的写不进时，别的小的可能照样写得进。
    private var failing: [UUID: Int] = [:]
    private let storage: any SessionBackupStorage
    private var tail: Task<Void, Never>?

    public init(storage: any SessionBackupStorage) { self.storage = storage }

    private func report(_ issue: Issue) {
        if reported.insert(issue).inserted { onIssue?(issue) }
    }

    private func didSettle(_ id: UUID, through revision: Int) {
        guard let failed = failing[id], failed <= revision else { return }
        failing[id] = nil
        if failing.isEmpty, reported.remove(.writeFailed) != nil { onRecovery?(.writeFailed) }
    }

    /// 已经在窗口里提示过的认不出的记录（由App跨启动保存）。全在里面就不再提示。
    public var acknowledgedUnreadable: Set<String> = []
    /// 最近一次列举时认不出的记录。提示显示过以后，App把它存成新的已提示集合。
    public private(set) var unreadable: Set<String> = []

    public func list() async -> [SessionBackup] {
        await drain()
        do {
            let inventory = try await storage.list()
            unreadable = inventory.unreadable
            if !inventory.unreadable.isSubset(of: acknowledgedUnreadable) { report(.unreadable) }
            return inventory.drafts
        } catch {
            report(.unreadable)
            return []
        }
    }

    @discardableResult
    public func write(_ backup: SessionBackup, reporting: Bool = true) -> Task<Bool, Never> {
        let write = Task { [tail] in
            await tail?.value
            do {
                try await storage.write(backup)
                didSettle(backup.id, through: backup.revision)
                return true
            } catch {
                failing[backup.id] = backup.revision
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
            do {
                try await storage.remove(id, through: revision)
                didSettle(id, through: revision)
            } catch { report(.removalFailed) }
        }
        tail = task
        return task
    }

    public func drain() async { await tail?.value }
}
