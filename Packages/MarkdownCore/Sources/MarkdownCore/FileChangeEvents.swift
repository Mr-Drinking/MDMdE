// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 统一文件变化事件通道与纯函数合并器（ADR-007 / R6）。
// 所有来源（UIDocument 回调、NSMetadataQuery、回前台重扫/差分、外部修改巡检、应用内文件操作）
// 统一转成 FileChangeBatch，经 FileChangeCoalescer 合并后再分发给会话池、收藏/最近/展开状态和各窗口。

import Foundation

public enum FileChangeKind: Equatable, Sendable {
    case added
    case updated
    case deleted
}

public struct FileChange: Equatable, Sendable {
    public let path: String
    public let kind: FileChangeKind
    public let isDirectory: Bool
    /// 应用内文件操作产生的变化带操作编号；外部变化为 nil。
    public let operationID: UUID?
    /// 外部移动通知给出的新地址（仅给旧会话横幅显示「打开新位置」，不让会话跟随）。
    public let movedToURL: URL?
    /// 会话自己的文件呈现者回调产生的事件，精确指明源会话，避免波及后来占址的新稿。
    public let sourceSessionID: SessionID?
    /// 是否强制重读内容（即使修改时间戳相同也比对字节）。
    public let forceDiskCheck: Bool

    public init(
        path: String,
        kind: FileChangeKind,
        isDirectory: Bool = false,
        operationID: UUID? = nil,
        movedToURL: URL? = nil,
        sourceSessionID: SessionID? = nil,
        forceDiskCheck: Bool = false
    ) {
        self.path = path
        self.kind = kind
        self.isDirectory = isDirectory
        self.operationID = operationID
        self.movedToURL = movedToURL
        self.sourceSessionID = sourceSessionID
        self.forceDiskCheck = forceDiskCheck
    }
}

/// 一次重新扫描扫的是哪一处。各处各扫各的，扫完只巡检里面的文稿。
public enum RescanScope: Equatable, Sendable {
    case everything
    case local
    case iCloud
    /// 一个外部文件夹，按它在列表里的名字。
    case externalFolder(String)

    public func contains(_ path: String) -> Bool {
        switch self {
        case .everything: true
        case .local: !WorkspacePath.isICloudContainerPath(path) && !WorkspacePath.isDeviceScopePath(path)
        case .iCloud: WorkspacePath.isICloudContainerPath(path)
        case .externalFolder(let name): PathIdentity.matches(path, prefix: name, caseSensitive: true)
        }
    }
}

public struct FileChangeBatch: Equatable, Sendable {
    public let changes: [FileChange]
    /// 仅应用内操作（改名、移动、外挂工作区重编号）填充；外部移动永远为空。
    public let internalRewrites: [String: String]
    /// 仅大小写或 NFC/NFD 写法变化（旧路径→新路径），不断开、不重建预览。
    public let caseOrNFCRenames: [String: String]
    public let operationID: UUID?
    public let isRescan: Bool
    public let rescanScope: RescanScope
    public let clearsICloudContainer: Bool

    public init(
        changes: [FileChange] = [],
        internalRewrites: [String: String] = [:],
        caseOrNFCRenames: [String: String] = [:],
        operationID: UUID? = nil,
        isRescan: Bool = false,
        rescanScope: RescanScope = .everything,
        clearsICloudContainer: Bool = false
    ) {
        self.changes = changes
        self.internalRewrites = internalRewrites
        self.caseOrNFCRenames = caseOrNFCRenames
        self.operationID = operationID
        self.isRescan = isRescan
        self.rescanScope = rescanScope
        self.clearsICloudContainer = clearsICloudContainer
    }

    public var isEmpty: Bool {
        changes.isEmpty && internalRewrites.isEmpty && caseOrNFCRenames.isEmpty
            && !isRescan && !clearsICloudContainer
    }
}

public enum FileChangeCoalescer {
    private struct Key: Hashable {
        let identity: PathIdentity
        let sessionID: SessionID?
        let isInternal: Bool
    }

    /// 合并规则：
    /// 1. 同一路径先删后加（或先删后改）→ 修改（并强制比对字节）；
    /// 2. 同一路径先加后删 → 忽略；
    /// 3. 文件夹被删 → 折叠其子路径事件，只留文件夹这一条（若之后重建该文件夹，新建子项保留）；
    /// 4. 带 `sourceSessionID` 的呈现者事件只与同一会话合并，不与路径级同名新稿事件抵消。
    public static func coalesce(_ events: [FileChange], caseSensitive: Bool = true) -> [FileChange] {
        var order: [Key] = []
        var byKey: [Key: FileChange] = [:]

        func removePathDescendants(of folderPath: String, matchingInternal isInternal: Bool) {
            let dead = order.filter { key in
                guard key.sessionID == nil, key.isInternal == isInternal, let event = byKey[key] else { return false }
                return PathIdentity.isStrictDescendant(event.path, of: folderPath, caseSensitive: caseSensitive)
            }
            if !dead.isEmpty {
                let deadSet = Set(dead)
                order.removeAll { deadSet.contains($0) }
                for key in dead { byKey.removeValue(forKey: key) }
            }
        }

        for event in events {
            let key = Key(
                identity: PathIdentity(event.path, caseSensitive: caseSensitive),
                sessionID: event.sourceSessionID,
                isInternal: event.operationID != nil
            )
            if let existing = byKey[key] {
                if let merged = merge(existing, with: event) {
                    byKey[key] = merged
                    if event.sessionID == nil, merged.kind == .deleted, merged.isDirectory {
                        removePathDescendants(of: merged.path, matchingInternal: key.isInternal)
                    }
                } else {
                    byKey.removeValue(forKey: key)
                    order.removeAll { $0 == key }
                }
            } else {
                order.append(key)
                byKey[key] = event
                if event.sessionID == nil, event.kind == .deleted, event.isDirectory {
                    removePathDescendants(of: event.path, matchingInternal: key.isInternal)
                }
            }
        }

        // 收尾再折叠一次：应对乱序到达的「文件夹已删」后面的子路径事件。
        let deletedFolders = order.compactMap { key -> (path: String, isInternal: Bool)? in
            guard key.sessionID == nil, let event = byKey[key], event.kind == .deleted, event.isDirectory else { return nil }
            return (event.path, key.isInternal)
        }
        if !deletedFolders.isEmpty {
            order.removeAll { key in
                guard key.sessionID == nil, let event = byKey[key] else { return false }
                let drop = deletedFolders.contains { folder in
                    folder.isInternal == key.isInternal
                        && PathIdentity.isStrictDescendant(event.path, of: folder.path, caseSensitive: caseSensitive)
                }
                if drop { byKey.removeValue(forKey: key) }
                return drop
            }
        }

        return order.compactMap { byKey[$0] }
    }

    private static func merge(_ existing: FileChange, with incoming: FileChange) -> FileChange? {
        let isDir = existing.isDirectory || incoming.isDirectory
        let opID = incoming.operationID ?? existing.operationID
        let movedURL = incoming.movedToURL ?? existing.movedToURL
        let force = existing.forceDiskCheck || incoming.forceDiskCheck

        switch (existing.kind, incoming.kind) {
        case (.added, .deleted):
            return nil
        case (.added, .added), (.added, .updated):
            return FileChange(
                path: incoming.path, kind: .added, isDirectory: isDir,
                operationID: opID, movedToURL: movedURL,
                sourceSessionID: incoming.sourceSessionID, forceDiskCheck: force
            )
        case (.deleted, .added), (.deleted, .updated):
            return FileChange(
                path: incoming.path, kind: .updated, isDirectory: isDir,
                operationID: opID, movedToURL: nil,
                sourceSessionID: incoming.sourceSessionID, forceDiskCheck: true
            )
        case (.deleted, .deleted):
            return FileChange(
                path: incoming.path, kind: .deleted, isDirectory: isDir,
                operationID: opID, movedToURL: movedURL,
                sourceSessionID: incoming.sourceSessionID, forceDiskCheck: false
            )
        case (.updated, .added), (.updated, .updated):
            return FileChange(
                path: incoming.path, kind: .updated, isDirectory: isDir,
                operationID: opID, movedToURL: movedURL,
                sourceSessionID: incoming.sourceSessionID, forceDiskCheck: force
            )
        case (.updated, .deleted):
            return FileChange(
                path: incoming.path, kind: .deleted, isDirectory: isDir,
                operationID: opID, movedToURL: movedURL,
                sourceSessionID: incoming.sourceSessionID, forceDiskCheck: false
            )
        }
    }

    public struct DiffResult: Equatable, Sendable {
        public let changes: [FileChange]
        public let caseOrNFCRenames: [String: String]

        /// 比较的时候根文件夹叫 `old`，现在列表里叫 `new`。
        public func renamed(from old: String, to new: String) -> DiffResult {
            func next(_ path: String) -> String { WorkspacePathMigration.rewritten(path, from: old, to: new) ?? path }
            return DiffResult(
                changes: changes.map {
                    FileChange(path: next($0.path), kind: $0.kind, isDirectory: $0.isDirectory, forceDiskCheck: $0.forceDiskCheck)
                },
                caseOrNFCRenames: Dictionary(caseOrNFCRenames.map { (next($0.key), next($0.value)) }) { first, _ in first }
            )
        }
    }

    /// 比较扫描前后的文件与文件夹集合，生成已合并的增量事件；唯一对应的仅大小写/NFC 变化归入 `caseOrNFCRenames`。
    public static func diff(
        oldFiles: Set<String>,
        oldFolders: Set<String>,
        newFiles: Set<String>,
        newFolders: Set<String>,
        caseSensitive: Bool = true,
        ignoringDeleted: (String) -> Bool = { _ in false }
    ) -> DiffResult {
        // Swift 的 String 比较会把 NFC 和 NFD 当成相等，必须按 UTF-8 字节差集才能识别纯 NFD/NFC 改写。
        func rawSubtract(_ lhs: Set<String>, _ rhs: Set<String>) -> [String] {
            let rhsBytes = Set(rhs.map { Data($0.utf8) })
            return lhs.filter { !rhsBytes.contains(Data($0.utf8)) }
        }
        let removedFiles = rawSubtract(oldFiles, newFiles)
        let addedFiles = rawSubtract(newFiles, oldFiles)
        let removedFolders = rawSubtract(oldFolders, newFolders)
        let addedFolders = rawSubtract(newFolders, oldFolders)

        var caseRenames: [String: String] = [:]
        var matchedRemoved: Set<Data> = []
        var matchedAdded: Set<Data> = []

        func matchCaseOrNFC(removed: [String], added: [String]) {
            guard !removed.isEmpty, !added.isEmpty else { return }
            let removedByLoose = Dictionary(grouping: removed) { PathIdentity($0, caseSensitive: false) }
            let addedByLoose = Dictionary(grouping: added) { PathIdentity($0, caseSensitive: false) }
            for (looseKey, oldMatches) in removedByLoose {
                guard oldMatches.count == 1, let newMatches = addedByLoose[looseKey], newMatches.count == 1 else { continue }
                let oldPath = oldMatches[0]
                let newPath = newMatches[0]
                let oldBytes = Data(oldPath.utf8)
                let newBytes = Data(newPath.utf8)
                guard oldBytes != newBytes else { continue }
                caseRenames[oldPath] = newPath
                matchedRemoved.insert(oldBytes)
                matchedAdded.insert(newBytes)
            }
        }

        matchCaseOrNFC(removed: removedFolders, added: addedFolders)
        matchCaseOrNFC(removed: removedFiles, added: addedFiles)

        var events: [FileChange] = []
        for folder in removedFolders.sorted() where !matchedRemoved.contains(Data(folder.utf8)) && !ignoringDeleted(folder) {
            events.append(FileChange(path: folder, kind: .deleted, isDirectory: true))
        }
        for file in removedFiles.sorted() where !matchedRemoved.contains(Data(file.utf8)) && !ignoringDeleted(file) {
            events.append(FileChange(path: file, kind: .deleted, isDirectory: false))
        }
        for folder in addedFolders.sorted() where !matchedAdded.contains(Data(folder.utf8)) {
            events.append(FileChange(path: folder, kind: .added, isDirectory: true))
        }
        for file in addedFiles.sorted() where !matchedAdded.contains(Data(file.utf8)) {
            events.append(FileChange(path: file, kind: .added, isDirectory: false))
        }
        for (_, newPath) in caseRenames.sorted(by: { $0.key < $1.key }) {
            let isDir = newFolders.contains(newPath)
            events.append(FileChange(path: newPath, kind: .updated, isDirectory: isDir, forceDiskCheck: false))
        }
        return DiffResult(
            changes: coalesce(events, caseSensitive: caseSensitive),
            caseOrNFCRenames: caseRenames
        )
    }
}

private extension FileChange {
    var sessionID: SessionID? { sourceSessionID }
}

/// 统一文件变化通道：先合并再按订阅顺序分发。
@available(macOS 14, iOS 17, *)
@MainActor
public final class FileChangeChannel {
    public typealias Listener = (FileChangeBatch) -> Void
    private var listeners: [(id: UUID, handler: Listener)] = []

    public init() {}

    @discardableResult
    public func subscribe(_ handler: @escaping Listener) -> UUID {
        let id = UUID()
        listeners.append((id, handler))
        return id
    }

    public func unsubscribe(_ id: UUID) {
        listeners.removeAll { $0.id == id }
    }

    public func publish(_ batch: FileChangeBatch, caseSensitive: Bool = true) {
        let coalesced = FileChangeCoalescer.coalesce(batch.changes, caseSensitive: caseSensitive)
        let normalized = FileChangeBatch(
            changes: coalesced,
            internalRewrites: batch.internalRewrites,
            caseOrNFCRenames: batch.caseOrNFCRenames,
            operationID: batch.operationID,
            isRescan: batch.isRescan,
            rescanScope: batch.rescanScope,
            clearsICloudContainer: batch.clearsICloudContainer
        )
        guard !normalized.isEmpty else { return }
        let snapshot = listeners
        for entry in snapshot {
            entry.handler(normalized)
        }
    }
}
