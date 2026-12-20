// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import Observation

/// 池只读取工作区的路径映射。文件索引、占位符和下载仍归工作区管理。
@MainActor
public protocol SessionWorkspace: AnyObject {
    func url(for path: String) -> URL?
    func candidateFileAddress(for path: String) -> URL?
    func hasPhysicalEntry(at path: String) -> Bool
    func existingLogicalPath(forFileURL url: URL, incoming: Bool) -> String?
}

/// 删除、移动、改名等文件操作被打开着的文稿挡住。抛出时还没动任何文件。
public enum FileOperationBlocked: LocalizedError {
    /// 同一项目正在进行另一项文件操作。
    case busy(String)
    /// 文稿关不掉：有改动存不进去，有冲突没处理（哪怕没有改动也算），或者和原件断开了（在别处被删、iCloud 用不了）
    /// 还有没留下的改动（`DocumentSessionCore.hasUnkeptChanges`：另存成副本以后字没再变的不算）。
    /// 带着挡住的那一篇的逻辑路径（操作的是文件夹时，是里面的那一篇）和原因（`DocumentSessionCore.unsavedCloseReason`）：
    /// 提示按原因各说一句，提示框上能直接打开它（修复重构计划 3E-6 第 2 件）。
    case unsaved(path: String, reason: UnsavedCloseReason, sessionID: SessionID)
    case changed(String)
    /// 文稿正在被「文件」App 或另一台设备移动，重新扫描完、确认新位置以前不写盘。不是存不进去，等一会儿就好。
    case moving(String)

    /// 挡住这次操作的那篇文稿和原因；不是被文稿挡住的为 nil。
    public var blockedBy: (path: String, reason: UnsavedCloseReason, sessionID: SessionID)? {
        guard case .unsaved(let path, let reason, let id) = self else { return nil }
        return (path, reason, id)
    }

    public var errorDescription: String? {
        switch self {
        case .busy(let name):
            "“\(name)”正在进行另一项文件操作，请稍后再试。"
        case .changed(let name):
            "“\(name)”的位置已改变，请刷新文件列表后再试。"
        case .moving(let name):
            Self.movingMessage(name: name)
        case .unsaved(let path, let reason, _):
            Self.unsavedMessage(name: WorkspacePath.name(of: path), reason: reason)
        }
    }

    /// 关页、离开文稿、共享时这篇正在移动：提示稍后再试，不当成保存失败问用户放弃。
    public static func movingMessage(name: String) -> String {
        "“\(name)”正在移动，请稍后再试。"
    }

    /// 按原因各说一句。单纯的冲突不说成存不进去（修复重构计划 1A 问题 3 改法第 3 条）；iCloud 用不了的那一种，
    /// 断开以后 iCloud 恢复了也不再写回原文件，所以说的是当时没存回去，不说现在用不了。
    /// 和原件断开的两种让用户到那一页用横幅上的两个按钮，和横幅说的一样（修复重构计划 3E-6 补）：
    /// 「另存副本」成功以后这一篇就不再挡，「关闭标签页」直接放弃。
    private static func unsavedMessage(name: String, reason: UnsavedCloseReason) -> String {
        switch reason {
        case .saveFailed:
            "“\(name)”中有无法保存的更改，原文件可能暂时不可用或没有写入权限。请打开文稿处理这些更改。"
        case .conflict:
            "“\(name)”已在别处被修改，冲突尚未解决。请打开文稿解决冲突。"
        case .deletedRemotely:
            "“\(name)”已在别处被删除，但仍有未保存的更改。请打开文稿，轻点“另存副本”或“关闭标签页”。"
        case .iCloudUnavailable:
            "“\(name)”中有iCloud不可用时未保存的更改。请打开文稿，轻点“另存副本”或“关闭标签页”。"
        }
    }
}

/// 路径是打开原件的入口，不是已经打开的会话的身份。
@available(macOS 14, iOS 17, *)
@MainActor
@Observable
open class SessionPool<Session: DocumentSessionCore> {
    @ObservationIgnored private var sessions: [SessionID: Session] = [:]
    @ObservationIgnored private var sessionIDByPath: [String: SessionID] = [:]
    @ObservationIgnored private var snapshots: [String: SavedViewportSnapshot] = [:]
    @ObservationIgnored private var accessOrder: [SessionID] = []
    @ObservationIgnored private var closingInactiveIDs: Set<SessionID> = []
    /// 每借出一次加一。修剪关到一半时比一下，就知道期间有没有被借走。
    @ObservationIgnored private var borrowMarks: [SessionID: Int] = [:]
    private var closedSessionRevision = 0
    private var maxCachedInactiveSessions: Int { 6 }
    private let store: (any SessionWorkspace)?
    private let files: any SessionFileSystem
    public let backups: SessionBackups?
    @ObservationIgnored public var backupOrigin: ((String, URL) -> BackupOrigin?)?
    @ObservationIgnored public var backupTabIDs: ((SessionID) -> [UUID])?
    private let persist: ([String: SavedViewportSnapshot]) -> Void
    /// 文件操作若赶在移动通知的重扫之前，先走同一条迁移流程，避免关稿吞掉待更新的标签页。
    @ObservationIgnored public var settleExternalMove: ((ExternalDocumentMove) async -> Void)?

    public init(
        workspace: (any SessionWorkspace)? = nil, files: any SessionFileSystem,
        backups: SessionBackups? = nil, snapshots: [String: SavedViewportSnapshot] = [:],
        persist: @escaping ([String: SavedViewportSnapshot]) -> Void = { _ in }
    ) {
        self.backups = backups
        store = workspace
        self.files = files
        self.snapshots = snapshots
        self.persist = persist
    }

    private func saveSnapshots() { persist(snapshots) }

    public func forEachSession(_ action: (Session) -> Void) {
        for session in sessions.values { action(session) }
    }

    public func session(id: SessionID) -> Session? {
        _ = closedSessionRevision
        return sessions[id]
    }

    public func existingSession(for path: String) -> Session? {
        matches(path).first
    }

    /// 打开只借出一个仍连接原件的会话。文件操作则取全集，既保护旧逻辑路径上的改动，
    /// 也保护正在搬往目标文件或目录的会话。重扫尚未结束时，目标可用父目录推得。
    private func matches(_ path: String, underPrefix: Bool = false, fileURL: URL? = nil) -> [Session] {
        _ = closedSessionRevision
        let indexed = sessionIDByPath[path].flatMap { sessions[$0] }
        let url = fileURL ?? store?.url(for: path)
        if !underPrefix, let indexed, !indexed.isClosed, !indexed.isDetached, !indexed.isMovingExternally {
            if let url, !indexed.matchesFile(at: url) { return [] }
            return [indexed]
        }
        let target = url ?? store?.candidateFileAddress(for: path)
        if underPrefix {
            return sessions.values.filter { session in
                if WorkspacePathMigration.matches(session.logicalPath, prefix: path) {
                    // 有未保留的字仍须先补救。已经另存的旧页不能因为新原件改名、删除而被关掉。
                    if session.detachment == .deletedRemotely, !session.hasUnkeptChanges,
                       store?.hasPhysicalEntry(at: session.logicalPath) == true { return false }
                    return true
                }
                guard !session.isDetached, let target else { return false }
                return files.isSameOrDescendant(session.fileURL, of: target)
            }
        }
        if let target, let live = sessions.values.first(where: {
            $0.isMovingExternally && $0.matchesFile(at: target)
        }) { return [live] }
        // 搬离的旧路径在重扫前后都可用，但同名的新文件不能借走旧会话。
        if let indexed, indexed.isMovingExternally,
           !(store?.hasPhysicalEntry(at: path) ?? (target.map { files.fileExists(at: $0) } ?? false)) {
            return [indexed]
        }
        return []
    }

    public func allSessionPaths() -> [String] {
        sessions.values.map(\.logicalPath)
    }

    private func unbind(_ session: DocumentSessionCore) {
        guard sessionIDByPath[session.logicalPath] == session.id else { return }
        sessionIDByPath.removeValue(forKey: session.logicalPath)
        closedSessionRevision += 1
    }

    /// 查找、借用或登记在同一次主线程调用中完成。工厂只在确实要新建时执行。
    public func obtain(path: String, fileURL: URL, reuse: (Session) -> Void, create: () -> Session) -> Session? {
        guard !isBusy(path) else { return nil }
        if let existing = matches(path, fileURL: fileURL).first {
            touchSessionOrder(existing.id)
            reuse(existing)
            return existing
        }
        // 同名工作区已指向另一原件不能复用；只有正在搬离的会话可以让出旧路径。
        if let id = sessionIDByPath[path], sessions[id]?.isMovingExternally != true { return nil }
        let created = create()
        guard sessions[created.id] == nil, created.logicalPath == path else { return nil }
        register(created, path: path)
        return created
    }

    /// 已经打开的会话优先。断开的旧稿只进ID表，绝不抢同一路径的新稿。
    public func restore(_ draft: SessionBackup, at url: URL?, create: () -> Session) -> Session? {
        guard sessions[draft.id] == nil else { return nil }
        let path = draft.logicalPath
        let current = url.flatMap { backupOrigin?(path, $0) }
        let attach = !draft.detached && draft.origin.sameLocation(current)
            && !isBusy(path) && sessionIDByPath[path] == nil && existingSession(for: path) == nil
        let created = create()
        guard created.id == draft.id, created.logicalPath == path else { return nil }
        created.pendingRecovery = draft
        if !attach { created.detach(.deletedRemotely) }
        register(created, path: path)
        return created
    }

    private func register(_ created: Session, path: String) {
        created.backups = backups
        created.currentOrigin = { [weak self, weak created] in
            guard let created else { return nil }
            return self?.backupOrigin?(created.logicalPath, created.fileURL)
        }
        created.backupOrigin = created.pendingRecovery?.origin ?? created.currentOrigin?()
        let id = created.id
        created.backupTabs = { [weak self] in self?.backupTabIDs?(id) ?? [] }
        created.onDetach = { [weak self] session in self?.unbind(session) }
        created.canSaveDuringMove = { [weak self] move in
            guard let self, let path = store?.existingLogicalPath(forFileURL: move.newURL, incoming: false),
                  let owner = existingSession(for: path) else { return false }
            return owner.id == move.sessionID && owner.matchesFile(at: move.newURL)
        }
        sessions[created.id] = created
        if !created.isDetached { sessionIDByPath[path] = created.id }
        touchSessionOrder(created.id)
        created.startOpening(snapshot: snapshots[path])
    }

    public func backUpAll() {
        for session in sessions.values { session.backUpNow() }
    }

    /// 迁移只换路径索引。若通知到达前目标已另开，不放弃任何一方的编辑内容：
    /// 让冲突的旧页进入只读补救状态，绝不从池里删除另一个会话。
    @discardableResult
    public func migrateActiveSession(id: SessionID, to newPath: String) -> Bool {
        guard let session = sessions[id], !session.isClosed, !session.isDetached else { return false }
        let oldPath = session.logicalPath
        if newPath == oldPath, sessionIDByPath[newPath] == id { return true }
        if let otherID = sessionIDByPath[newPath], otherID != id, let other = sessions[otherID],
           !other.isMovingExternally || other.matchesFile(at: session.fileURL) {
            session.markDeletedRemotely()
            return false
        }
        if oldPath != newPath, sessionIDByPath[oldPath] == id, let snap = snapshots.removeValue(forKey: oldPath) {
            snapshots[newPath] = snap
            saveSnapshots()
        }
        unbind(session)
        sessionIDByPath[newPath] = id
        session.updateLogicalPath(newPath)
        closedSessionRevision += 1
        return true
    }

    /// 外部工作区可能一批顺移。先一次性腾出参与者自己占的槽，再按原映射分配，不在遍历中级联。
    public func migrateActiveSessions(using mappings: [String: String]) {
        let moves = sessions.values.compactMap { session -> (Session, String)? in
            guard !session.isClosed, !session.isDetached,
                  let next = WorkspacePathMigration.rewritten(session.logicalPath, using: mappings)
            else { return nil }
            return (session, next)
        }.sorted { $0.0.logicalPath < $1.0.logicalPath }
        for (session, _) in moves { unbind(session) }
        for (session, next) in moves {
            guard sessionIDByPath[next] == nil,
                  let target = store?.url(for: next), session.matchesFile(at: target) else {
                session.markDeletedRemotely()
                continue
            }
            sessionIDByPath[next] = session.id
            session.updateLogicalPath(next)
        }
        if !moves.isEmpty { closedSessionRevision += 1 }
    }

    private func touchSessionOrder(_ id: SessionID) {
        closingInactiveIDs.remove(id)
        borrowMarks[id, default: 0] += 1
        accessOrder.removeAll { $0 == id }
        accessOrder.append(id)
    }

    public func snapshotAllAndPersist() {
        for session in sessions.values where session.isLoaded && sessionIDByPath[session.logicalPath] == session.id {
            snapshots[session.logicalPath] = session.viewportSnapshot()
        }
        saveSnapshots()
    }

    public func flushAllSaves() async {
        snapshotAllAndPersist()
        let tasks = sessions.values.map { session in
            Task { _ = await session.flushSaveIfNeeded() }
        }
        for task in tasks {
            await task.value
        }
    }

    public func forgetSnapshots(matching predicate: (String) -> Bool) {
        let next = snapshots.filter { !predicate($0.key) }
        if next.count != snapshots.count {
            snapshots = next
            saveSnapshots()
        }
    }

    /// 共享与拷贝都要覆盖子文稿。之前的保存可能已取过旧快照，等待后再补存一次。
    /// 和原件断开了、没有没留下的改动的会话（改动已经另存成副本，或者本来就没有改动）不管：原件上没有要存的，
    /// 也不挡这次拷贝、共享（修复重构计划 3E-6 补）。
    public func flushSaves(under prefix: String) async throws {
        func matchingSessions() throws -> [Session] {
            if isBusy(prefix, includingAncestors: true) { throw FileOperationBlocked.busy(WorkspacePath.name(of: prefix)) }
            return try matches(prefix, underPrefix: true).filter { session in
                if session.isDetached { return session.hasUnkeptChanges }
                if session.isMovingExternally { return true }
                guard let url = store?.url(for: session.logicalPath), session.matchesFile(at: url) else {
                    throw FileOperationBlocked.changed(WorkspacePath.name(of: session.logicalPath))
                }
                return true
            }
        }

        for _ in 0..<2 {
            for session in try matchingSessions() {
                if session.isClosed {
                    if isBusy(prefix, includingAncestors: true) {
                        throw FileOperationBlocked.busy(WorkspacePath.name(of: session.logicalPath))
                    }
                    continue
                }
                guard !session.hasExternalConflict, await session.flushSaveIfNeeded() else {
                    if session.isClosed {
                        if isBusy(prefix, includingAncestors: true) {
                            throw FileOperationBlocked.busy(WorkspacePath.name(of: session.logicalPath))
                        }
                        continue
                    }
                    if !session.hasExternalConflict, session.isMovingExternally {
                        throw FileOperationBlocked.moving(WorkspacePath.name(of: session.logicalPath))
                    }
                    throw FileOperationBlocked.unsaved(path: session.logicalPath, reason: session.unsavedCloseReason, sessionID: session.id)
                }
            }
            // 保存后面的文稿时，另一窗口仍可编辑前面的文稿。持续变动时宁可让用户重试。
            guard let dirty = try matchingSessions().first(where: {
                $0.hasExternalConflict || $0.hasUnsavedChanges
            }) else { return }
            if dirty.hasExternalConflict {
                throw FileOperationBlocked.unsaved(path: dirty.logicalPath, reason: dirty.unsavedCloseReason, sessionID: dirty.id)
            }
        }
        throw FileOperationBlocked.busy(WorkspacePath.name(of: prefix))
    }

    /// 回前台、重扫后巡检所有会话。只排进各篇自己的队列，发起方不等：一篇停在协调上，不能拖住重扫、下拉刷新和iCloud状态处理。
    /// 返回的任务在这一轮全部检查做完时结束，供测试等待。
    @discardableResult
    public func checkExternalModifications() -> Task<Void, Never> {
        let checks = sessions.values.map { $0.scheduleExternalModificationCheck() }
        return Task {
            for check in checks { await check.value }
        }
    }

    /// 同时锁逻辑路径和物理地址，后者即使索引尚未扫描也能挡下。会话再次移动时追加当前地址。
    private struct FileOperationProtection {
        let paths: Set<String>
        var addresses: Set<URL>
        let ids: Set<SessionID>
    }

    private var fileOperations: [UUID: FileOperationProtection] = [:]
    public private(set) var iCloudAccountFence: UUID?
    private var oldICloudRoot: URL?
    @ObservationIgnored private var sessionsInAccountRescue: Set<SessionID> = []

    public func isBusy(_ path: String, includingAncestors: Bool = false) -> Bool {
        // 明确放弃在主线程当场核准。等旧UIDocument真正关闭前，既不借出它也不新开同址原件。
        _ = closedSessionRevision
        let target = store?.candidateFileAddress(for: path)
        if let id = sessionIDByPath[path], sessions[id]?.isClosed == true { return true }
        if includingAncestors, hasClosingBoundSession(matching: path, target: target) { return true }
        if iCloudAccountFence != nil {
            if WorkspacePath.isICloudContainerPath(path) { return true }
            if let oldICloudRoot, let target,
               files.isSameOrDescendant(target, of: oldICloudRoot) { return true }
        }
        guard !fileOperations.isEmpty else { return false }
        return fileOperations.values.contains { operation in
            if operation.paths.contains(where: {
                WorkspacePathMigration.matches(path, prefix: $0)
                    || (includingAncestors && WorkspacePathMigration.matches($0, prefix: path))
            }) { return true }
            guard let target else { return false }
            let addresses = operation.addresses.union(operation.ids.compactMap { sessions[$0].flatMap { $0.isDetached ? nil : $0.fileURL } })
            return addresses.contains {
                files.isSameOrDescendant(target, of: $0)
                    || (includingAncestors && files.isSameOrDescendant($0, of: target))
            }
        }
    }

    private func hasClosingBoundSession(matching path: String, target: URL?) -> Bool {
        sessionIDByPath.contains { boundPath, id in
            guard let session = sessions[id], session.isClosed else { return false }
            if WorkspacePathMigration.matches(boundPath, prefix: path)
                || WorkspacePathMigration.matches(path, prefix: boundPath) { return true }
            guard let target, !session.isDetached else { return false }
            return files.isSameOrDescendant(session.fileURL, of: target)
                || files.isSameOrDescendant(target, of: session.fileURL)
        }
    }

    /// 先存好关掉受影响的文稿。已打开的会话、要操作的位置与文稿的实际地址一直保护到事务返回。
    public func withClosedDocuments<T>(at paths: [String], perform: @MainActor () async throws -> T) async throws -> T {
        if paths.isEmpty { return try await perform() }
        var protected = Set(paths)
        let affected = Set(paths.flatMap { matches($0, underPrefix: true).map(\.id) })
        var addresses = Set(paths.compactMap { store?.candidateFileAddress(for: $0) })
        for id in affected {
            guard let session = sessions[id] else { continue }
            protected.insert(session.logicalPath)
            if !session.isDetached { addresses.insert(session.fileURL) }
            if let target = store?.existingLogicalPath(forFileURL: session.fileURL, incoming: false) { protected.insert(target) }
        }
        if let busy = protected.first(where: { isBusy($0, includingAncestors: true) }) {
            throw FileOperationBlocked.busy(WorkspacePath.name(of: busy))
        }
        let operation = UUID()
        fileOperations[operation] = FileOperationProtection(paths: protected, addresses: addresses, ids: affected)
        defer { fileOperations.removeValue(forKey: operation) }
        try await closeSessions(affected)
        // 等待期间如又有文稿搬进，不能在它仍打开时执行操作。
        if let path = paths.first(where: { !matches($0, underPrefix: true).isEmpty }) {
            throw FileOperationBlocked.busy(WorkspacePath.name(of: path))
        }
        return try await perform()
    }

    public func forgetSnapshots(under prefix: String) {
        snapshots = snapshots.filter { !WorkspacePathMigration.matches($0.key, prefix: prefix) }
        saveSnapshots()
    }

    /// 改名、移动或取消挂载外部工作区前，必须先等待受影响会话保存并关闭，杜绝写回旧路径复活文件。
    private func closeSessions(_ ids: Set<SessionID>) async throws {
        // 先保护不能写回的旧页和还在移动的冲突稿，避免提前关闭同名新页或消费移动通知。
        // 原址上的普通文稿仍走异步关闭，在等完在途保存后复查冲突。
        for id in ids {
            guard let session = sessions[id] else { continue }
            if (session.isDetached && session.hasUnkeptChanges) || (session.isMovingExternally && session.hasExternalConflict) {
                throw FileOperationBlocked.unsaved(
                    path: session.logicalPath, reason: session.unsavedCloseReason, sessionID: id
                )
            }
        }
        for id in ids {
            guard let session = sessions[id] else { continue }
            if let move = session.pendingExternalMove {
                await settleExternalMove?(move)
                guard sessions[id] === session else { continue }
            }
            guard !session.isMovingExternally else {
                throw FileOperationBlocked.moving(WorkspacePath.name(of: session.logicalPath))
            }
            if session.isLoaded, sessionIDByPath[session.logicalPath] == id {
                snapshots[session.logicalPath] = session.viewportSnapshot()
            }
            if !session.isDetached, await session.closeDocument() {
                removeClosedSession(session)
                continue
            }
            // 正在关闭时原件也可能被删除。已断开的会话只凭保存或同版本副本放行；
            // 等附件期间被修剪或用户放弃先关掉的，照常移除，不误报有未保存的更改。
            guard session.isDetached, await session.closeIfKept() else {
                throw FileOperationBlocked.unsaved(
                    path: session.logicalPath, reason: session.unsavedCloseReason, sessionID: id
                )
            }
            removeClosedSession(session)
        }
    }

    /// iCloud 用不了以后（状态落定、不是可用），先把这些路径下还有没存改动的会话和原件断开（修复重构计划 3E-6 第 1 件）：
    /// 停掉自动保存、写盘永久锁住，标签页留着，离开时问用户另存一份还是放弃，另存成功之前会话一直留着。
    /// 随后换标签页、修剪会话时跳过它们。没有改动的、没载入完的不动，标签页照旧换成起始页；已经断开的不改原因。
    public func detachUnsavedSessions(_ ids: Set<SessionID>, because reason: DocumentSessionCore.Detachment) {
        for id in ids {
            guard let session = sessions[id] else { continue }
            guard !session.isClosed, !session.isDetached, session.hasUnsavedChanges else { continue }
            session.detach(reason)
        }
    }

    public struct AccountBackup: Sendable {
        public let id: SessionID
        public let path: String
        public let saved: Bool

        public init(id: SessionID, path: String, saved: Bool) {
            self.id = id
            self.path = path
            self.saved = saved
        }
    }

    public struct ICloudAccountRescue: Sendable {
        public let ids: Set<SessionID>
        let writes: [SessionID: (revision: Int, text: String, task: Task<Bool, Never>?)]
    }

    /// 换号通知返回前，先把所有旧原件锁住，再给需要保留的会话排入备份。
    public func beginICloudAccountTransition(oldRoot: URL?) -> ICloudAccountRescue {
        iCloudAccountFence = UUID()
        oldICloudRoot = oldRoot
        let originals = sessions.values.filter { session in
            guard !session.isClosed, !sessionsInAccountRescue.contains(session.id) else { return false }
            return WorkspacePath.isICloudContainerPath(session.logicalPath)
                || oldRoot.map { files.isSameOrDescendant(session.fileURL, of: $0) } == true
        }
        let ids = Set(originals.map(\.id))
        let unkept = originals.filter(\.hasUnkeptChanges)
        sessionsInAccountRescue.formUnion(ids)
        for session in originals { session.detach(.iCloudUnavailable, backupImmediately: false) }
        let writes = Dictionary(uniqueKeysWithValues: unkept.map {
            ($0.id, ($0.mutationRevision, $0.currentText, $0.backUpNow(forAccountChange: true)))
        })
        return ICloudAccountRescue(ids: ids, writes: writes)
    }

    /// 保持屏障直到与这次换号相对应的容器索引落定。过期扫描不能替更新的换号解锁。
    public func finishICloudAccountTransition(_ fence: UUID) {
        guard iCloudAccountFence == fence else { return }
        oldICloudRoot = nil
        iCloudAccountFence = nil
    }

    /// 备份结果只用于提示。旧稿已解绑，仍有未留下的更改就保留原会话。
    public func closeAfterAccountChange(_ rescue: ICloudAccountRescue) async -> [AccountBackup] {
        var results: [AccountBackup] = []
        defer { sessionsInAccountRescue.subtract(rescue.ids) }
        for id in rescue.ids {
            guard let session = sessions[id] else { continue }
            if session.pendingRecovery != nil { await session.waitForOpening() }
            var write = rescue.writes[id]
            if write != nil || session.hasUnkeptChanges {
                func isCurrent() -> Bool {
                    guard let write else { return false }
                    return write.revision == session.mutationRevision
                        && DocumentSaveSnapshot.sameText(write.text, session.currentText)
                }
                var confirmed = await write?.task?.value == true
                // 编辑器的文本可能先于变化通知到达，恢复中的稿当时也排不进备份。仅补写一次，再有输入就把活会话留给用户。
                if write?.task == nil || !isCurrent() {
                    write = (session.mutationRevision, session.currentText, session.backUpNow(forAccountChange: true))
                    confirmed = await write?.task?.value == true
                }
                let saved = confirmed && isCurrent()
                results.append(AccountBackup(id: id, path: session.logicalPath, saved: saved))
            }
            if await session.closeIfKept() { removeClosedSession(session) }
        }
        return results.sorted { $0.path < $1.path }
    }

    /// 用户明确放弃的只有这一份，不能影响后来占用同名路径的会话和快照。
    /// `text` 是用户回答时看到的正文；编辑器里另有还没通知会话的字时不放弃。
    public func discardAndRemove(id: SessionID, revision: Int, text: String? = nil) async {
        guard let session = sessions[id] else { return }
        _ = await release(session, by: .discard(revision: revision, text: text), willClose: {})
    }

    /// 横幅上的「关闭标签页」：同一拍核准放弃，核准了才调用 `willClose` 并交回true，其余收尾在后台完成。
    /// 还在恢复、别处正在关闭或正在换号时交回false，什么都不动，调用方改走关页流程等完再问。
    @discardableResult
    public func discardNow(id: SessionID, revision: Int, text: String, willClose: () -> Void) -> Bool {
        guard let session = sessions[id],
              beginRelease(session, by: .discard(revision: revision, text: text), willClose: willClose) else { return false }
        Task { await self.completeRelease(session) }
        return true
    }

    private func release(
        _ session: Session, by decision: DocumentSessionCore.Release, willClose: () -> Void
    ) async -> Bool {
        guard beginRelease(session, by: decision, willClose: willClose) else { return false }
        await completeRelease(session)
        return true
    }

    private func beginRelease(
        _ session: Session, by decision: DocumentSessionCore.Release, willClose: () -> Void
    ) -> Bool {
        let id = session.id
        guard !sessionsInAccountRescue.contains(id), sessions[id] === session else { return false }
        return session.beginClosingWithoutSaving(decision) {
            willClose()
            if sessionIDByPath[session.logicalPath] == id {
                snapshots.removeValue(forKey: session.logicalPath)
            }
            session.retireBackup(through: session.mutationRevision)
        }
    }

    private func completeRelease(_ session: Session) async {
        await session.completeClosingWithoutSaving()
        removeClosedSession(session)
    }

    /// 迁移本地视口快照键（改名/移动之后）。
    public func migrateSnapshots(using mappings: [String: String]) {
        var next = snapshots.filter { WorkspacePathMigration.rewritten($0.key, using: mappings) == nil }
        for key in snapshots.keys.sorted() {
            if let target = WorkspacePathMigration.rewritten(key, using: mappings), next[target] == nil {
                next[target] = snapshots[key]
            }
        }
        if next != snapshots {
            snapshots = next
            saveSnapshots()
        }
    }

    /// 引用只决定哪些会话进入缓存。重新借出或再次显示时撤销尚未开始的清理；关到一半时又被借走或显示，
    /// 关闭作废（`isStillUnused` 由App按此刻各窗口的标签页回答，不经借出直接绑定的也算）。
    public func pruneUnused(
        keeping activeIDs: Set<SessionID>, activeWindowIDs: Set<UUID>,
        isStillUnused: @escaping (SessionID) -> Bool = { _ in true }
    ) {
        closingInactiveIDs.subtract(activeIDs)
        for session in sessions.values {
            session.releaseEditorControllers(notIn: activeWindowIDs)
        }

        let inactive = accessOrder.compactMap { id -> Session? in
            guard !activeIDs.contains(id), !sessionsInAccountRescue.contains(id),
                  let session = sessions[id], session.canPrune else { return nil }
            return session
        }
        let immediate = inactive.filter { $0.isDetached || !$0.isLoaded }
        let cached = inactive.filter { !$0.isDetached && $0.isLoaded }
        for session in immediate + cached.dropLast(maxCachedInactiveSessions) {
            let id = session.id
            guard closingInactiveIDs.insert(id).inserted else { continue }
            Task {
                guard self.closingInactiveIDs.remove(id) != nil else { return }
                await self.closeUnusedSession(id, isStillUnused: isStillUnused)
            }
        }
    }

    func closeUnusedSession(_ id: SessionID, isStillUnused: @escaping (SessionID) -> Bool = { _ in true }) async {
        guard !sessionsInAccountRescue.contains(id), let session = sessions[id], session.canPrune,
              isStillUnused(id) else { return }
        let mark = borrowMarks[id]
        let stillUnused = { [weak self] () -> Bool in
            guard let self else { return false }
            return borrowMarks[id] == mark && !sessionsInAccountRescue.contains(id) && isStillUnused(id)
        }
        if session.isLoaded, sessionIDByPath[session.logicalPath] == id {
            snapshots[session.logicalPath] = session.viewportSnapshot()
        }
        if session.isDetached {
            if await session.closeIfKept(stillAllowed: stillUnused) { removeClosedSession(session) }
        } else if await session.closeDocument(pruning: true, stillUnused: stillUnused) {
            removeClosedSession(session)
        }
    }

    /// 放掉这一批引用时还需要安顿哪些稿。只在实际关页前判断，空集才能同步移除标签页。
    public func pendingRelease(_ ids: Set<SessionID>, keeping retained: Set<SessionID>) -> [Session] {
        ids.subtracting(retained).compactMap { sessions[$0] }.filter {
            $0.needsAttentionBeforeLeaving
        }.sorted { $0.logicalPath < $1.logicalPath }
    }

    /// 一批只做保存，不移除会话。遇到失败先停下，是否仍需提问由释放时的引用和版本决定。
    public func flushBeforeRelease(_ batch: [Session]) async -> Session? {
        for session in batch {
            guard sessions[session.id] === session, session.needsAttentionBeforeLeaving else { continue }
            if !(await session.flushSaveIfNeeded()) { return session }
        }
        return nil
    }

    /// 只允许放弃提问时那一版。另存和重扫期间页面可能换了、别的窗口可能重新打开。
    /// `text` 是提问时编辑器里的正文，放弃时核对字节（另存由副本本身核对）。
    public func settleRemedy(
        _ session: Session, revision: Int, text: String? = nil, reason: UnsavedCloseReason, keepCopy: Bool,
        stillRequested: () -> Bool, saveCopy: () async -> Bool,
        referencedOutside: () -> Bool, willDiscard: () -> Void
    ) async -> Bool {
        func valid() -> Bool { sessions[session.id] === session && stillRequested() }
        guard valid() else { return false }
        guard session.mutationRevision == revision, session.needsAttentionBeforeLeaving,
              session.unsavedCloseReason == reason else { return true }
        if keepCopy, !(await saveCopy()) { return false }
        guard valid() else { return false }
        guard session.mutationRevision == revision else { return true }
        guard !referencedOutside() else { return true }
        let decision: DocumentSessionCore.Release = keepCopy
            ? .copy(revision: revision) : .discard(revision: revision, text: text)
        return await release(session, by: decision, willClose: willDiscard)
    }

    /// 窗口注销不能代替用户放弃。断开的原稿仍可从同进程的其他窗口找回。
    public func detachedDraft(_ id: SessionID) -> Session? {
        guard !sessionsInAccountRescue.contains(id), let session = sessions[id],
              !session.isClosed, session.isDetached, session.hasUnkeptChanges else { return nil }
        return session
    }

    public func releaseControllers(forClosedWindow windowID: UUID) {
        for session in sessions.values {
            session.releaseEditorController(for: windowID)
        }
    }

    private func removeClosedSession(_ session: Session) {
        // 只有会话核准关闭之后才能移除。旧任务不能清掉用同一备份ID重新恢复的会话。
        guard session.isClosed, sessions[session.id] === session else { return }
        sessions.removeValue(forKey: session.id)
        closingInactiveIDs.remove(session.id)
        borrowMarks.removeValue(forKey: session.id)
        for operation in Array(fileOperations.keys) where fileOperations[operation]?.ids.contains(session.id) == true {
            if !session.isDetached { fileOperations[operation]?.addresses.insert(session.fileURL) }
        }
        unbind(session)
        accessOrder.removeAll { $0 == session.id }
        saveSnapshots()
        closedSessionRevision += 1
    }

}
