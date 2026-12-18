// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文稿会话的保活池（ADR-007 / ADR-012）：
//   · 按不变的会话ID保活，只有仍连接原件的会话占用路径，多个窗口共用同一个会话；
//   · 改名、移动、删除等文件操作之前先把受影响的会话存好关掉，关不掉就挡住这次操作（FileOperationBlocked）；
//   · 不再展示的会话留几个在缓存里，其余的存好关掉；切后台时各会话并发落盘；
//   · 光标与滚动位置按路径存进 UserDefaults，重新打开时恢复。

import Foundation
import MarkdownCore
import Observation

/// 删除、移动、改名等文件操作被打开着的文稿挡住。抛出时还没动任何文件。
nonisolated enum FileOperationBlocked: LocalizedError {
    /// 同一项目正在进行另一项文件操作。
    case busy(String)
    /// 文稿关不掉：有改动存不进去，有冲突没处理（哪怕没有改动也算），或者和原件断开了（在别处被删、iCloud 用不了）
    /// 还有没留下的改动（`DocumentSession.hasUnkeptChanges`：另存成副本以后字没再变的不算）。
    /// 带着挡住的那一篇的逻辑路径（操作的是文件夹时，是里面的那一篇）和原因（`DocumentSession.unsavedCloseReason`）：
    /// 提示按原因各说一句，提示框上能直接打开它（修复重构计划 3E-6 第 2 件）。
    case unsaved(path: String, reason: PendingUnsavedClose.Reason, sessionID: SessionID)
    case changed(String)
    /// 文稿正在被「文件」App 或另一台设备移动，重新扫描完、确认新位置以前不写盘。不是存不进去，等一会儿就好。
    case moving(String)

    /// 挡住这次操作的那篇文稿和原因；不是被文稿挡住的为 nil。
    var blockedBy: (path: String, reason: PendingUnsavedClose.Reason, sessionID: SessionID)? {
        guard case .unsaved(let path, let reason, let id) = self else { return nil }
        return (path, reason, id)
    }

    var errorDescription: String? {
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
    static func movingMessage(name: String) -> String {
        "“\(name)”正在移动，请稍后再试。"
    }

    /// 按原因各说一句。单纯的冲突不说成存不进去（修复重构计划 1A 问题 3 改法第 3 条）；iCloud 用不了的那一种，
    /// 断开以后 iCloud 恢复了也不再写回原文件，所以说的是当时没存回去，不说现在用不了。
    /// 和原件断开的两种让用户到那一页用横幅上的两个按钮，和横幅说的一样（修复重构计划 3E-6 补）：
    /// 「另存副本」成功以后这一篇就不再挡，「关闭标签页」直接放弃。
    private static func unsavedMessage(name: String, reason: PendingUnsavedClose.Reason) -> String {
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
@Observable
final class DocumentSessionPool {
    @ObservationIgnored private var sessions: [SessionID: DocumentSession] = [:]
    @ObservationIgnored private var sessionIDByPath: [String: SessionID] = [:]
    @ObservationIgnored private var snapshots: [String: SavedViewportSnapshot] = [:]
    @ObservationIgnored private var accessOrder: [SessionID] = []
    @ObservationIgnored private var closingInactiveIDs: Set<SessionID> = []
    private var closedSessionRevision = 0
    private static let snapshotsKey = "mdmde_viewportSnapshots_v1"
    private static let maxCachedInactiveSessions = 6

    private let store: WorkspaceStore?
    /// 文件操作若赶在移动通知的重扫之前，先走同一条迁移流程，避免关稿吞掉待更新的标签页。
    @ObservationIgnored var settleExternalMove: ((ExternalDocumentMove) async -> Void)?

    init(store: WorkspaceStore? = nil) {
        self.store = store
        loadSnapshots()
    }

    func session(id: SessionID) -> DocumentSession? {
        _ = closedSessionRevision
        return sessions[id]
    }

    func existingSession(for path: String) -> DocumentSession? {
        matches(path).first
    }

    /// 打开只借出一个仍连接原件的会话。文件操作则取全集，既保护旧逻辑路径上的改动，
    /// 也保护正在搬往目标文件或目录的会话。重扫尚未结束时，目标可用父目录推得。
    private func matches(_ path: String, underPrefix: Bool = false, fileURL: URL? = nil) -> [DocumentSession] {
        _ = closedSessionRevision
        let indexed = sessionIDByPath[path].flatMap { sessions[$0] }
        let url = fileURL ?? store?.url(for: path)
        if !underPrefix, let indexed, !indexed.isDetached, !indexed.isMovingExternally {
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
                return WorkspaceStore.isSameOrDescendant(session.fileURL, of: target)
            }
        }
        if let target, let live = sessions.values.first(where: {
            $0.isMovingExternally && $0.matchesFile(at: target)
        }) { return [live] }
        // 搬离的旧路径在重扫前后都可用，但同名的新文件不能借走旧会话。
        if let indexed, indexed.isMovingExternally,
           !(store?.hasPhysicalEntry(at: path) ?? (target.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)) {
            return [indexed]
        }
        return []
    }

    func allSessionPaths() -> [String] {
        sessions.values.map(\.logicalPath)
    }

    private func unbind(_ session: DocumentSession) {
        guard sessionIDByPath[session.logicalPath] == session.id else { return }
        sessionIDByPath.removeValue(forKey: session.logicalPath)
        closedSessionRevision += 1
    }

    func session(
        for path: String,
        windowID: UUID? = nil,
        fileURL: URL,
        preferences: EditorPreferences,
        onOpenLink: @escaping (String, String, Bool?) -> Void,
        onShowToast: @escaping (String) -> Void,
        onSaveError: @escaping (DocumentSession.SaveFailure) -> Void,
        assetFolderSetting: @escaping (String) -> AssetFolderSetting?,
        imagePasteFormat: @escaping () -> ImagePasteFormat = { .original },
        onFilesChanged: @escaping () -> Void,
        onDidMoveExternally: ((ExternalDocumentMove) -> Void)? = nil
    ) -> DocumentSession? {
        guard !isBusy(path) else { return nil }
        if let existing = matches(path, fileURL: fileURL).first {
            touchSessionOrder(existing.id)
            existing.updatePreferences(preferences)
            if let windowID {
                existing.registerWindowHandlers(
                    for: windowID,
                    onOpenLink: onOpenLink,
                    onShowToast: onShowToast,
                    onSaveError: onSaveError
                )
            }
            return existing
        }
        // 同名工作区已指向另一原件不能复用；只有正在搬离的会话可以让出旧路径。
        if let id = sessionIDByPath[path], sessions[id]?.isMovingExternally != true { return nil }
        let created = DocumentSession(
            logicalPath: path,
            fileURL: fileURL,
            placeholderURL: store?.placeholderURL(for: path),
            placeholderURLProvider: { [weak store] currentPath in
                store?.placeholderURL(for: currentPath)
            },
            isCloudOnlyProvider: { [weak store] currentPath in
                store?.isCloudOnlyFile(currentPath) ?? false
            },
            downloadCloudFile: store.map { store in
                { [weak store] currentPath in
                    guard let store else { throw ICloudDownloadError.cancelled }
                    return try await store.ensureDownloaded(path: currentPath)
                }
            },
            preferences: preferences,
            onOpenLink: onOpenLink,
            onShowToast: onShowToast,
            onSaveError: onSaveError,
            assetFolderSetting: assetFolderSetting,
            imagePasteFormat: imagePasteFormat,
            onFilesChanged: onFilesChanged,
            onDidMoveExternally: onDidMoveExternally ?? { [weak self] move in
                Task { await self?.settleExternalMove?(move) }
            }
        )
        if let windowID {
            created.registerWindowHandlers(
                for: windowID,
                onOpenLink: onOpenLink,
                onShowToast: onShowToast,
                onSaveError: onSaveError
            )
        }
        created.onDetach = { [weak self] session in self?.unbind(session) }
        created.canSaveDuringMove = { [weak self] move in
            guard let self, let path = store?.existingLogicalPath(forFileURL: move.newURL),
                  let owner = existingSession(for: path) else { return false }
            return owner.id == move.sessionID && owner.matchesFile(at: move.newURL)
        }
        sessions[created.id] = created
        sessionIDByPath[path] = created.id
        touchSessionOrder(created.id)
        created.startOpening(snapshot: snapshots[path])
        return created
    }

    /// 迁移只换路径索引。若通知到达前目标已另开，不放弃任何一方的编辑内容：
    /// 让冲突的旧页进入只读补救状态，绝不从池里删除另一个会话。
    @discardableResult
    func migrateActiveSession(id: SessionID, to newPath: String) -> Bool {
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
    func migrateActiveSessions(using mappings: [String: String]) {
        let moves = sessions.values.compactMap { session -> (DocumentSession, String)? in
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
        accessOrder.removeAll { $0 == id }
        accessOrder.append(id)
    }

    func updatePreferences(_ preferences: EditorPreferences) {
        for session in sessions.values {
            session.updatePreferences(preferences)
        }
    }

    func snapshotAllAndPersist() {
        for session in sessions.values where session.isLoaded && sessionIDByPath[session.logicalPath] == session.id {
            snapshots[session.logicalPath] = session.viewportSnapshot()
        }
        saveSnapshots()
    }

    func flushAllSaves() async {
        snapshotAllAndPersist()
        let tasks = sessions.values.map { session in
            Task { _ = await session.flushSaveIfNeeded() }
        }
        for task in tasks {
            await task.value
        }
    }

    func forgetSnapshots(matching predicate: (String) -> Bool) {
        let next = snapshots.filter { !predicate($0.key) }
        if next.count != snapshots.count {
            snapshots = next
            saveSnapshots()
        }
    }

    /// 共享与拷贝都要覆盖子文稿。之前的保存可能已取过旧快照，等待后再补存一次。
    /// 和原件断开了、没有没留下的改动的会话（改动已经另存成副本，或者本来就没有改动）不管：原件上没有要存的，
    /// 也不挡这次拷贝、共享（修复重构计划 3E-6 补）。
    func flushSaves(under prefix: String) async throws {
        func matchingSessions() throws -> [DocumentSession] {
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
                guard !session.hasExternalConflict, await session.flushSaveIfNeeded() else {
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

    func checkExternalModifications() async {
        for session in sessions.values {
            await session.checkExternalModification()
        }
    }

    /// 此前因 iCloud 下载失败停在错误页的会话，若文件现已下载到位，自动重新打开。
    func retryRecoveredCloudSessions() {
        for session in sessions.values {
            let path = session.logicalPath
            guard !session.isDetached, session.failedDueToICloudDownload,
                  session.loadError != nil,
                  !session.isClosed,
                  !session.isLoaded
            else { continue }
            if let store, store.isCloudOnlyFile(path) { continue }
            let diskAvail = ICloudSyncService.diskAvailability(
                forLogicalURL: session.fileURL,
                placeholderURL: store?.placeholderURL(for: path)
            )
            if !diskAvail.isMissingLocalContent {
                session.retryOpening()
            }
        }
    }

    /// 同时锁逻辑路径和物理地址，后者即使索引尚未扫描也能挡下。会话再次移动时追加当前地址。
    private struct FileOperationProtection {
        let paths: Set<String>
        var addresses: Set<URL>
        let ids: Set<SessionID>
    }

    private var fileOperations: [UUID: FileOperationProtection] = [:]
    private(set) var iCloudAccountFence: UUID?
    private var oldICloudRoot: URL?
    @ObservationIgnored private var sessionsInAccountRescue: Set<SessionID> = []

    func isBusy(_ path: String, includingAncestors: Bool = false) -> Bool {
        if iCloudAccountFence != nil {
            if WorkspacePath.isICloudContainerPath(path) { return true }
            if let oldICloudRoot, let target = store?.candidateFileAddress(for: path),
               WorkspaceStore.isSameOrDescendant(target, of: oldICloudRoot) { return true }
        }
        guard !fileOperations.isEmpty else { return false }
        let target = store?.candidateFileAddress(for: path)
        return fileOperations.values.contains { operation in
            if operation.paths.contains(where: {
                WorkspacePathMigration.matches(path, prefix: $0)
                    || (includingAncestors && WorkspacePathMigration.matches($0, prefix: path))
            }) { return true }
            guard let target else { return false }
            let addresses = operation.addresses.union(operation.ids.compactMap { sessions[$0].flatMap { $0.isDetached ? nil : $0.fileURL } })
            return addresses.contains {
                WorkspaceStore.isSameOrDescendant(target, of: $0)
                    || (includingAncestors && WorkspaceStore.isSameOrDescendant($0, of: target))
            }
        }
    }

    /// 先存好关掉受影响的文稿。已打开的会话、要操作的位置与文稿的实际地址一直保护到事务返回。
    func withClosedDocuments<T>(at paths: [String], perform: () async throws -> T) async throws -> T {
        if paths.isEmpty { return try await perform() }
        var protected = Set(paths)
        let affected = Set(paths.flatMap { matches($0, underPrefix: true).map(\.id) })
        var addresses = Set(paths.compactMap { store?.candidateFileAddress(for: $0) })
        for id in affected {
            guard let session = sessions[id] else { continue }
            protected.insert(session.logicalPath)
            if !session.isDetached { addresses.insert(session.fileURL) }
            if let target = store?.existingLogicalPath(forFileURL: session.fileURL) { protected.insert(target) }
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

    func forgetSnapshots(under prefix: String) {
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
            // 正在关闭时原件也可能被删除。只放弃不再有改动要保留的断开会话。
            guard session.isDetached, !session.hasUnkeptChanges else {
                throw FileOperationBlocked.unsaved(
                    path: session.logicalPath, reason: session.unsavedCloseReason, sessionID: id
                )
            }
            await session.discardAndCloseDocument()
            removeClosedSession(session)
        }
    }

    /// iCloud 用不了以后（状态落定、不是可用），先把这些路径下还有没存改动的会话和原件断开（修复重构计划 3E-6 第 1 件）：
    /// 停掉自动保存、写盘永久锁住，标签页留着，离开时问用户另存一份还是放弃，另存成功之前会话一直留着。
    /// 随后换标签页、修剪会话时跳过它们。没有改动的、没载入完的不动，标签页照旧换成起始页；已经断开的不改原因。
    func detachUnsavedSessions(_ ids: Set<SessionID>, because reason: DocumentSession.Detachment) {
        for id in ids {
            guard let session = sessions[id] else { continue }
            guard !session.isClosed, !session.isDetached, session.hasUnsavedChanges else { continue }
            session.detach(reason)
        }
    }

    struct UnsavedCopyResult: Equatable {
        let path: String
        /// 另存失败、改动没保住为 nil。
        let copyName: String?
    }

    struct ICloudAccountRescue {
        let ids: Set<SessionID>
        let copyIDs: Set<SessionID>
    }

    /// 在收到换号通知时同步建屏障、记下哪些文稿需要另存，再永久锁住所有旧账号会话。
    /// 已经搬进旧容器的会话，即使重扫前仍是本地逻辑路径，也要被纳入。
    func beginICloudAccountTransition(oldRoot: URL?) -> ICloudAccountRescue {
        iCloudAccountFence = UUID()
        oldICloudRoot = oldRoot
        let originals = sessions.values.filter { session in
            guard !session.isClosed, !sessionsInAccountRescue.contains(session.id) else { return false }
            return WorkspacePath.isICloudContainerPath(session.logicalPath)
                || oldRoot.map { WorkspaceStore.isSameOrDescendant(session.fileURL, of: $0) } == true
        }
        let ids = Set(originals.map(\.id))
        let copyIDs = Set(originals.filter(\.hasUnkeptChanges).map(\.id))
        sessionsInAccountRescue.formUnion(ids)
        // 锁写前取 copyIDs：已另存一份的文稿在断开前后对此的定义不同。
        for session in originals { session.detach(.iCloudUnavailable) }
        return ICloudAccountRescue(ids: ids, copyIDs: copyIDs)
    }

    /// 保持屏障直到与这次换号相对应的容器索引落定。过期扫描不能替更新的换号解锁。
    func finishICloudAccountTransition(_ fence: UUID) {
        guard iCloudAccountFence == fence else { return }
        oldICloudRoot = nil
        iCloudAccountFence = nil
    }

    func forceCloseOrDiscard(_ rescue: ICloudAccountRescue, keepingUnsavedCopiesIn folder: URL) async -> [UnsavedCopyResult] {
        var results: [UnsavedCopyResult] = []
        defer { sessionsInAccountRescue.subtract(rescue.ids) }
        for id in rescue.ids {
            guard let session = sessions[id] else { continue }
            if !session.isClosed, rescue.copyIDs.contains(id) || session.hasUnkeptChanges {
                let copyName = await session.saveCopyOfCurrentText(into: folder)
                results.append(UnsavedCopyResult(path: session.logicalPath, copyName: copyName))
            }
            // 干净旧稿也不走可能触发写盘的保存再关闭入口。
            await session.discardAndCloseDocument()
            removeClosedSession(session)
        }
        return results.sorted { $0.path < $1.path }
    }

    /// 用户明确放弃的只有这一份，不能影响后来占用同名路径的会话和快照。
    func discardAndRemove(id: SessionID) async {
        guard !sessionsInAccountRescue.contains(id), let session = sessions[id] else { return }
        if sessionIDByPath[session.logicalPath] == id {
            snapshots.removeValue(forKey: session.logicalPath)
        }
        await session.discardAndCloseDocument()
        removeClosedSession(session)
    }

    /// 迁移本地视口快照键（改名/移动之后）。
    func migrateSnapshots(using mappings: [String: String]) {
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

    /// 导航或关标签页后修剪不再展示的会话与非活跃窗口编辑器，限制内存上限。
    func pruneUnused(keeping activeIDs: Set<SessionID>, activeWindowIDs: Set<UUID>, isStillUnused: @escaping (SessionID) -> Bool) {
        for session in sessions.values {
            session.releaseEditorControllers(notIn: activeWindowIDs)
        }

        let inactive = accessOrder.filter {
            !activeIDs.contains($0) && !sessionsInAccountRescue.contains($0) && sessions[$0] != nil
        }
        // 断开稿不占非活跃缓存名额。有未留下的文字时只能由补救、抢救或用户明确放弃来结束。
        let immediateClose = inactive.filter {
            guard let session = sessions[$0] else { return true }
            return session.isDetached || session.loadError != nil || !session.isLoaded
        }
        let cached = inactive.filter {
            guard let session = sessions[$0] else { return false }
            return !session.isDetached && session.loadError == nil && session.isLoaded
        }
        let toClose = immediateClose + cached.dropLast(Self.maxCachedInactiveSessions)
        for id in toClose where closingInactiveIDs.insert(id).inserted {
            Task {
                defer { self.closingInactiveIDs.remove(id) }
                guard !self.sessionsInAccountRescue.contains(id), isStillUnused(id),
                      let session = self.sessions[id] else { return }
                if session.isDetached {
                    guard !session.hasUnkeptChanges else { return }
                    await self.discardAndRemove(id: id)
                } else {
                    if session.isLoaded, self.sessionIDByPath[session.logicalPath] == id {
                        self.snapshots[session.logicalPath] = session.viewportSnapshot()
                    }
                    if await session.closeDocument() { self.removeClosedSession(session) }
                }
            }
        }
    }

    /// 换号已经接手的旧稿，由换号流程统一抢救和提示。
    func detachedDraftNeedingCopy(_ id: SessionID) -> DocumentSession? {
        guard !sessionsInAccountRescue.contains(id), let session = sessions[id],
              !session.isClosed, session.isDetached, session.hasUnkeptChanges else { return nil }
        return session
    }

    func releaseControllers(forClosedWindow windowID: UUID) {
        for session in sessions.values {
            session.releaseEditorController(for: windowID)
        }
    }

    private func removeClosedSession(_ session: DocumentSession) {
        guard sessions.removeValue(forKey: session.id) != nil else { return }
        for operation in Array(fileOperations.keys) where fileOperations[operation]?.ids.contains(session.id) == true {
            if !session.isDetached { fileOperations[operation]?.addresses.insert(session.fileURL) }
        }
        unbind(session)
        accessOrder.removeAll { $0 == session.id }
        saveSnapshots()
        closedSessionRevision += 1
    }

    private func loadSnapshots() {
        guard let data = (store?.defaults ?? .standard).data(forKey: Self.snapshotsKey),
              let decoded = try? JSONDecoder().decode([String: SavedViewportSnapshot].self, from: data)
        else { return }
        snapshots = decoded
        guard let store else { return }
        for (path, value) in decoded {
            let migrated = store.migrateLegacyLogicalPath(path)
            guard migrated != path else { continue }
            snapshots.removeValue(forKey: path)
            // 新旧记录并存时保留已经按新路径保存的光标位置。
            if !migrated.isEmpty, snapshots[migrated] == nil { snapshots[migrated] = value }
        }
        if snapshots != decoded { saveSnapshots() }
    }

    private func saveSnapshots() {
        if let data = try? JSONEncoder().encode(snapshots) {
            (store?.defaults ?? .standard).set(data, forKey: Self.snapshotsKey)
        }
    }
}
