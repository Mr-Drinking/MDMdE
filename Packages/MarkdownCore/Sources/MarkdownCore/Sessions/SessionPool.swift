// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import Observation

/// 池只读取工作区的路径映射。文件索引、占位符和下载仍归工作区管理。
@MainActor
public protocol SessionWorkspace: AnyObject {
    /// 外部文件夹各叫什么，写报错用。
    var externalNames: ExternalFolderNames { get }
    func url(for path: WorkspacePath) -> URL?
    func candidateFileAddress(for path: WorkspacePath) -> URL?
    func hasPhysicalEntry(at path: WorkspacePath) -> Bool
    func existingLogicalPath(forFileURL url: URL, incoming: Bool) -> WorkspacePath?
}

/// 删除、移动、改名等文件操作被打开着的文稿挡住。抛出时还没动任何文件。
public enum FileOperationBlocked: LocalizedError {
    /// 同一项目正在进行另一项文件操作。
    case busy(String)
    /// 文稿关不掉：有改动存不进去，有冲突没处理（哪怕没有改动也算），或者和原件断开了（在别处被删、iCloud 用不了）
    /// 还有没留下的改动（`DocumentSessionCore.hasUnkeptChanges`：另存成副本以后字没再变的不算）。
    /// 带着挡住的那一篇在哪（操作的是文件夹时，是里面的那一篇）和原因（`DocumentSessionCore.unsavedCloseReason`）：
    /// 提示按原因各说一句，提示框上能直接打开它（修复重构计划 3E-6 第 2 件）。
    case unsaved(path: WorkspacePath, reason: UnsavedCloseReason, sessionID: SessionID)
    case changed(String)

    /// 挡住这次操作的那篇文稿和原因；不是被文稿挡住的为 nil。
    public var blockedBy: (path: WorkspacePath, reason: UnsavedCloseReason, sessionID: SessionID)? {
        guard case .unsaved(let path, let reason, let id) = self else { return nil }
        return (path, reason, id)
    }

    public var errorDescription: String? {
        switch self {
        case .busy(let name):
            "“\(name)”正在进行另一项文件操作，请稍后再试。"
        case .changed(let name):
            "“\(name)”的位置已改变，请刷新文件列表后再试。"
        case .unsaved(let path, let reason, _):
            Self.unsavedMessage(name: path.name, reason: reason)
        }
    }

    /// 按原因各说一句。单纯的冲突不说成存不进去；iCloud 冻结时让用户打开文稿另存副本、放弃或等待恢复后重新载入。
    /// 和原件断开的让用户到那一页用横幅上的两个按钮：另存副本成功以后这一篇就不再挡，关闭标签页直接放弃。
    private static func unsavedMessage(name: String, reason: UnsavedCloseReason) -> String {
        switch reason {
        case .saveFailed:
            "“\(name)”中有无法保存的更改，原文件可能暂时不可用或没有写入权限。请打开文稿处理这些更改。"
        case .conflict:
            "“\(name)”已在别处被修改，冲突尚未解决。请打开文稿解决冲突。"
        case .deletedRemotely:
            "“\(name)”已在别处被删除，但仍有未保存的更改。请打开文稿，轻点“另存副本”或“关闭标签页”。"
        case .iCloudFrozen:
            "“\(name)”中有iCloud不可用时未保存的更改。请打开文稿处理这些更改。"
        }
    }
}

/// 路径是打开原件的入口，不是已经打开的会话的身份。
@available(macOS 14, iOS 17, *)
@MainActor
@Observable
open class SessionPool<Session: DocumentSessionCore> {
    @ObservationIgnored private var sessions: [SessionID: Session] = [:]
    @ObservationIgnored private var sessionIDByPath: [WorkspacePath: SessionID] = [:]
    @ObservationIgnored private var snapshots: PathRecords<SavedViewportSnapshot>
    /// 单独设过显不显示行号的文稿。没和原件断开的会话，它的`showsLineNumbers`总和这里记的一样。
    private var lineNumbers: PathRecords<Bool>
    @ObservationIgnored private var accessOrder: [SessionID] = []
    @ObservationIgnored private var closingInactiveIDs: Set<SessionID> = []
    /// 每借出一次加一。修剪关到一半时比一下，就知道期间有没有被借走。
    @ObservationIgnored private var borrowMarks: [SessionID: Int] = [:]
    private var closedSessionRevision = 0
    /// 新建过几次会话。只给要等「这一篇打开了」的地方看（「链接与引用」面板），界面不要读：求值时也会新建会话，读了就跟着重画。
    public private(set) var openedSessionRevision = 0
    private var maxCachedInactiveSessions: Int { 6 }
    private let store: (any SessionWorkspace)?
    private let files: any SessionFileSystem
    public let backups: SessionBackups?
    public let fileChanges: FileChangeChannel
    @ObservationIgnored private var fileChangeSubscription: UUID?
    @ObservationIgnored public var backupOrigin: ((WorkspacePath, URL) -> BackupOrigin?)?
    @ObservationIgnored public var backupTabIDs: ((SessionID) -> [UUID])?
    @ObservationIgnored public var isCloudUnavailableForSession: ((WorkspacePath) -> Bool)?
    @ObservationIgnored public var isWorkspaceInaccessible: ((WorkspacePath) -> Bool)?
    private let persist: ([WorkspacePath: SavedViewportSnapshot]) -> Void
    private let persistLineNumbers: ([WorkspacePath: Bool]) -> Void

    public init(
        workspace: (any SessionWorkspace)? = nil, files: any SessionFileSystem,
        backups: SessionBackups? = nil, snapshots: [WorkspacePath: SavedViewportSnapshot] = [:],
        lineNumbers: [WorkspacePath: Bool] = [:],
        fileChanges: FileChangeChannel = FileChangeChannel(),
        persist: @escaping ([WorkspacePath: SavedViewportSnapshot]) -> Void = { _ in },
        persistLineNumbers: @escaping ([WorkspacePath: Bool]) -> Void = { _ in }
    ) {
        self.backups = backups
        self.fileChanges = fileChanges
        store = workspace
        self.files = files
        self.snapshots = PathRecords(snapshots)
        self.lineNumbers = PathRecords(lineNumbers)
        self.persist = persist
        self.persistLineNumbers = persistLineNumbers
        self.fileChangeSubscription = fileChanges.subscribe { [weak self] batch in
            self?.applyFileChanges(batch)
        }
    }

    isolated deinit {
        if let fileChangeSubscription {
            fileChanges.unsubscribe(fileChangeSubscription)
        }
    }

    private func saveSnapshots() { persist(snapshots.byPath) }
    private func saveLineNumbers() { persistLineNumbers(lineNumbers.byPath) }

    private func applyFileChanges(_ batch: FileChangeBatch) {
        // 先清理同一批次里的内部删除（例如同名替换时被盖掉的目标），再迁移改名/移动的快照，避免新快照被误清。
        for event in batch.changes where event.operationID != nil && event.kind == .deleted {
            if batch.internalRewrites[event.path] == nil {
                forgetRecords { $0.isSameOrDescendant(of: event.path) }
            }
        }
        if !batch.internalRewrites.isEmpty {
            if snapshots.follow(batch.internalRewrites, mergesIntoExisting: batch.mergesIntoExisting) { saveSnapshots() }
            if lineNumbers.follow(batch.internalRewrites, mergesIntoExisting: batch.mergesIntoExisting) { saveLineNumbers() }
        }
        if !batch.caseOrNFCRenames.isEmpty {
            for (oldPath, newPath) in batch.caseOrNFCRenames.sorted(by: { $0.key < $1.key }) {
                if let id = sessionIDByPath[oldPath], let session = sessions[id], !session.isClosed, !session.isDetached, !session.isFrozen {
                    guard !session.backing.isWriteLockedPermanently,
                          sessionIDByPath[newPath] == nil || sessionIDByPath[newPath] == id else { continue }
                    sessionIDByPath.removeValue(forKey: oldPath)
                    sessionIDByPath[newPath] = id
                    session.refreshPathSpelling(newPath)
                    closedSessionRevision += 1
                }
                snapshots.respell(oldPath, as: newPath)
                lineNumbers.respell(oldPath, as: newPath)
            }
            saveSnapshots()
            saveLineNumbers()
        }
        for event in batch.changes {
            if event.operationID != nil { continue }
            switch event.kind {
            case .added:
                if let id = sessionIDByPath[event.path] { sessions[id]?.retryRemovalCheck() }
            case .updated:
                if let sourceID = event.sourceSessionID, let session = sessions[sourceID], !session.isClosed, !session.isDetached, !session.isFrozen {
                    session.scheduleExternalModificationCheck(force: event.forceDiskCheck)
                } else if let id = sessionIDByPath[event.path], let session = sessions[id],
                          !session.isClosed, !session.isDetached, !session.isFrozen {
                    session.scheduleExternalModificationCheck(force: event.forceDiskCheck)
                }
            case .deleted:
                if let sourceID = event.sourceSessionID, let session = sessions[sourceID], !session.isClosed, !session.isFrozen {
                    session.detach(.deletedRemotely, movedToURL: event.movedToURL)
                } else {
                    for session in sessions.values where !session.isClosed && !session.isDetached && !session.isFrozen {
                        if event.isDirectory ? session.logicalPath.isSameOrDescendant(of: event.path) : session.logicalPath == event.path {
                            session.scheduleExternalAbsenceVerification()
                        }
                    }
                }
            }
        }
        if batch.isRescan {
            // 两次扫描之间的缺项可能已被过滤。仍连接的会话要能独立发现原件消失。
            for session in Array(sessions.values) where batch.rescannedPart?.contains(session.logicalPath) != false
                && session.isLoaded && !session.isClosed && !session.isDetached && !session.isFrozen
            {
                session.reconcilePresentation()
                let path = session.logicalPath
                if let store, store.url(for: path) == nil, !session.isCheckingExternalRemoval,
                   isWorkspaceInaccessible?(path) != true, isCloudUnavailableForSession?(path) != true,
                   !files.fileExists(at: session.originalURL), !files.isPlaceholder(at: session.originalURL) {
                    session.scheduleExternalAbsenceVerification()
                }
            }
            checkExternalModifications(in: batch.rescannedPart)
        }
    }

    public func forEachSession(_ action: (Session) -> Void) {
        for session in sessions.values { action(session) }
    }

    public func session(id: SessionID) -> Session? {
        _ = closedSessionRevision
        return sessions[id]
    }

    public func existingSession(for path: WorkspacePath) -> Session? {
        matches(path).first
    }

    /// 打开只借出一个仍连接原件的会话；外部移动不跟随，不再按新旧双地址匹配。
    private func matches(_ path: WorkspacePath, underPrefix: Bool = false, fileURL: URL? = nil) -> [Session] {
        _ = closedSessionRevision
        let indexed = sessionIDByPath[path].flatMap { sessions[$0] }
        let url = fileURL ?? store?.url(for: path)
        if !underPrefix {
            guard let indexed, !indexed.isClosed, !indexed.isDetached, !indexed.isFrozen else { return [] }
            if let url, !indexed.matchesFile(at: url) { return [] }
            return [indexed]
        }
        return sessions.values.filter { session in
            guard session.logicalPath.isSameOrDescendant(of: path) else { return false }
            // 有未保留的字仍须先补救。已经另存的旧页不能因为新原件改名、删除而被关掉。
            if session.detachment == .deletedRemotely, !session.hasUnkeptChanges,
               store?.hasPhysicalEntry(at: session.logicalPath) == true { return false }
            return true
        }
    }

    public func allSessionPaths() -> [WorkspacePath] {
        sessions.values.map(\.logicalPath)
    }

    private func unbind(_ session: DocumentSessionCore) {
        guard sessionIDByPath[session.logicalPath] == session.id else { return }
        sessionIDByPath.removeValue(forKey: session.logicalPath)
        closedSessionRevision += 1
    }

    /// 查找、借用或登记在同一次主线程调用中完成。工厂只在确实要新建时执行。
    public func obtain(path: WorkspacePath, fileURL: URL, reuse: (Session) -> Void, create: () -> Session) -> Session? {
        guard !isBusy(path) else { return nil }
        // 物理地址先变、主线程通知后到。只核对同一名称的呈现者，避免在新名下借出第二个写入者。
        if let indexed = sessionIDByPath[path].flatMap({ sessions[$0] }) {
            indexed.reconcilePresentation()
        } else {
            for session in Array(sessions.values) where !session.isClosed && !session.isDetached && !session.isFrozen
                && path.folded == session.logicalPath.folded {
                session.reconcilePresentation()
            }
        }
        if let existing = matches(path, fileURL: fileURL).first {
            touchSessionOrder(existing.id)
            reuse(existing)
            return existing
        }
        // 同名槽位仍被另一份活会话或尚未重载完成的冻结会话占用时不能复用或覆盖；已断开/外移的会话已解绑槽位。
        if sessionIDByPath[path] != nil { return nil }
        if sessions.values.contains(where: { !$0.isClosed && $0.isFrozen && $0.logicalPath == path }) {
            return nil
        }
        let created = create()
        guard sessions[created.id] == nil, created.logicalPath == path else { return nil }
        register(created, path: path)
        return created
    }

    /// 已经打开的会话优先。断开或冻结的旧稿只进ID表，绝不抢同一路径的新稿。
    public func restore(_ draft: SessionBackup, at url: URL?, create: () -> Session) -> Session? {
        guard sessions[draft.id] == nil else { return nil }
        let path = draft.logicalPath
        let shouldRestoreFrozen = !draft.detached && path.isInICloud && isICloudFrozen
        let current = url.flatMap { backupOrigin?(path, $0) }
        let attach = !shouldRestoreFrozen && !draft.detached && draft.origin.sameLocation(current)
            && !isBusy(path) && sessionIDByPath[path] == nil && existingSession(for: path) == nil
        let created = create()
        guard created.id == draft.id, created.logicalPath == path else { return nil }
        created.pendingRecovery = draft
        created.backing.chosenEncoding = draft.confirmedEncoding
        if shouldRestoreFrozen {
            created.freeze(generation: max(freezeGeneration, 1))
        } else if !attach {
            created.detach(.deletedRemotely)
        }
        register(created, path: path)
        return created
    }

    private func register(_ created: Session, path: WorkspacePath) {
        openedSessionRevision += 1
        created.backups = backups
        created.currentOrigin = { [weak self, weak created] in
            guard let created else { return nil }
            return self?.backupOrigin?(created.logicalPath, created.originalURL)
        }
        created.backupOrigin = created.pendingRecovery?.origin ?? created.currentOrigin?()
        let id = created.id
        created.backupTabs = { [weak self] in self?.backupTabIDs?(id) ?? [] }
        created.onDetach = { [weak self] session in self?.unbind(session) }
        created.onWillUnbindPath = { [weak self] session in self?.unbind(session) }
        created.onSpellingChange = { [weak self, weak created] newPath in
            guard let self, let created, sessionIDByPath[created.logicalPath] == id,
                  sessionIDByPath[newPath] == nil || sessionIDByPath[newPath] == id
            else { return false }
            if !created.logicalPath.isSpelledLike(newPath) {
                fileChanges.publish(FileChangeBatch(caseOrNFCRenames: [created.logicalPath: newPath]))
            }
            return sessionIDByPath[newPath] == id
        }
        created.onFileChange = { [weak self] event in
            self?.fileChanges.publish(FileChangeBatch(changes: [event]))
        }
        created.isCloudUnavailableForSession = { [weak self, weak created] in
            guard let self, let created else { return false }
            return self.isCloudUnavailableForSession?(created.logicalPath) ?? false
        }
        created.isWorkspaceInaccessible = { [weak self] targetPath in
            self?.isWorkspaceInaccessible?(targetPath) ?? false
        }
        sessions[created.id] = created
        if !created.isDetached && !created.isFrozen { sessionIDByPath[path] = created.id }
        touchSessionOrder(created.id)
        created.showsLineNumbers = lineNumbers[path]
        created.startOpening(snapshot: snapshots[path])
    }

    public func backUpAll() {
        for session in sessions.values { session.backUpNow() }
    }

    /// 外部文件夹的列表和索引刚换上。里面开着、还连着原件的，都拿现在的地址核对一次：路径认的是列表里的哪一行，那一行重新选了别的
    /// 文件夹、挪了地方又按书签接回来，路径都不变。不核对的话，旧会话接着往老地方写，又占着路径，从列表打开的说找不到。
    ///
    /// `merged`：并进了别处、不再单独列着的（没有了的 → 留下的）：重新授权选中了另一个已经挂着的，或者几行指到了同一处。
    /// 里面的会话跟过去。先一次性腾出参与者自己占的槽，再按原映射分配，不在遍历中级联；两边开着同一篇的，只留一个能写。
    /// 和原件断开的旧页也跟过去：标签页都换了路径，旧页不换，那一页就取不到它、显示成另一篇了。它们只换路径，不占槽。
    public func externalFoldersDidChange(merged mappings: [WorkspacePath: WorkspacePath] = [:]) {
        let next: (Session) -> WorkspacePath? = { $0.logicalPath.rewritten(using: mappings) }
        // 移动通知可能已经到了还没处理。先处理，才分得清哪些已经移走、不能占留下的那一行里的槽
        for session in Array(sessions.values) where session.logicalPath.isExternal && !session.isClosed { session.reconcilePresentation() }
        let moves = sessions.values.compactMap { session in next(session).map { (session, $0) } }
            .sorted { $0.0.logicalPath < $1.0.logicalPath }
        // 已经放弃、系统文稿还没关完的也占着槽：一起让开，跟着自己的文件夹走
        let holding = Set(moves.map(\.0).filter { sessionIDByPath[$0.logicalPath] == $0.id }.map(\.id))
        for (session, _) in moves { unbind(session) }
        // 路径没变的先核对，对不上的让出槽
        for session in Array(sessions.values) where session.logicalPath.isExternal && next(session) == nil
            && !session.isClosed && !session.isDetached && !session.isFrozen && isElsewhere(session) {
            letGo(session)
        }
        for (session, path) in moves where !session.isClosed {
            session.detachIfMoved()
            session.updateLogicalPath(path)
            guard !session.isDetached, !session.isFrozen else { continue }
            guard !session.backing.isWriteLockedPermanently, sessionIDByPath[path] == nil, !isElsewhere(session) else {
                letGo(session)
                continue
            }
            sessionIDByPath[path] = session.id
            // 索引里没有的核对一次，真删了的由它断开
            if store?.url(for: path) == nil { session.scheduleExternalAbsenceVerification() }
        }
        for (session, path) in moves where session.isClosed && sessions[session.id] === session {
            session.followClosedPath(path)
            if holding.contains(session.id), sessionIDByPath[path] == nil { sessionIDByPath[path] = session.id }
        }
        if !moves.isEmpty { closedSessionRevision += 1 }
    }

    /// 这条路径现在的地址，不要求文件此刻在索引里：盘拔着的地址还在，等重新授权的没有。
    private func currentAddress(of path: WorkspacePath) -> URL? { store?.url(for: path) ?? store?.candidateFileAddress(for: path) }

    /// 会话连着的不是这条路径现在的地方。没有地址的不算，页面照旧留着核对，不当成删了。
    /// 锁了写盘的是原件移走了，拿原来的地址比：文件夹还在原处的是它自己挪的，不算，照自己的核对走；文件夹也换了地方的才算。
    private func isElsewhere(_ session: Session) -> Bool {
        guard let address = currentAddress(of: session.logicalPath) else { return false }
        return session.backing.isWriteLockedPermanently
            ? !PathIdentity.equalsDiskURL(address, session.originalURL) : !session.matchesFile(at: address)
    }

    /// 不再占着路径。没打开成功过的页放掉会话，按新地址重新打开；留着的话，它认着旧地址，点「重试」也没有反应。
    /// 已经知道移去了哪的，断开时一起说。
    private func letGo(_ session: Session) {
        if session.closeIfNeverOpened() { removeClosedSession(session) } else if !session.detachIfMoved() {
            session.detachFromOldAddress(expecting: currentAddress(of: session.logicalPath))
        }
    }

    /// 核对原件时文件夹不可访问，会停在那里等。外部文件夹接回来了，马上接着核对：
    /// 不然没移动过的一直不能保存，移走的一直锁着没有横幅，都要等到下一次巡检。
    public func retryRemovalChecks() {
        for session in sessions.values { session.retryRemovalCheck() }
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

    /// 按路径记着的都去掉：看到哪儿、显不显示行号。
    public func forgetRecords(matching isGone: (WorkspacePath) -> Bool) {
        if snapshots.remove(where: isGone) { saveSnapshots() }
        guard lineNumbers.remove(where: isGone) else { return }
        saveLineNumbers()
        for session in sessions.values where !session.isDetached && isGone(session.logicalPath) { session.showsLineNumbers = nil }
    }

    /// 这一篇单独设的显不显示行号；没设过为 nil。还没有会话时也答得出，菜单可能先于会话求值。
    public func showsLineNumbers(for path: WorkspacePath) -> Bool? { lineNumbers[path] }

    /// 这一篇显不显示行号，它开着的窗口一起变，以后再打开也是这样。
    public func setShowsLineNumbers(_ shows: Bool, for session: Session) {
        session.showsLineNumbers = shows
        // 和原件断开的旧页只改它自己：这个路径现在可能是另一篇的。冻结的还占着路径，照记
        guard session.isFrozen || sessionIDByPath[session.logicalPath] == session.id else { return }
        lineNumbers[session.logicalPath] = shows
        saveLineNumbers()
    }

    /// 共享与拷贝都要覆盖子文稿。之前的保存可能已取过旧快照，等待后再补存一次。
    /// 和原件断开了、没有没留下的改动的会话（改动已经另存成副本，或者本来就没有改动）不管：原件上没有要存的，
    /// 也不挡这次拷贝、共享（修复重构计划 3E-6 补）。
    public func flushSaves(under folder: WorkspacePath) async throws {
        func matchingSessions() throws -> [Session] {
            if isBusy(folder, includingAncestors: true) { throw FileOperationBlocked.busy(shownName(of: folder)) }
            return try matches(folder, underPrefix: true).filter { session in
                if session.isDetached || session.isFrozen { return session.hasUnkeptChanges }
                if session.isPendingExternalMoveDetach { return session.hasUnkeptChanges }
                guard let url = store?.url(for: session.logicalPath), session.matchesFile(at: url) else {
                    throw FileOperationBlocked.changed(session.logicalPath.name)
                }
                return true
            }
        }

        for _ in 0..<2 {
            for session in try matchingSessions() {
                if session.isClosed {
                    if isBusy(folder, includingAncestors: true) {
                        throw FileOperationBlocked.busy(session.logicalPath.name)
                    }
                    continue
                }
                guard !session.hasExternalConflict, await session.flushSaveIfNeeded() else {
                    if session.isClosed {
                        if isBusy(folder, includingAncestors: true) {
                            throw FileOperationBlocked.busy(session.logicalPath.name)
                        }
                        continue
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
        throw FileOperationBlocked.busy(shownName(of: folder))
    }

    /// 回前台、重扫后巡检所有会话。只排进各篇自己的队列，发起方不等：一篇停在协调上，不能拖住重扫、下拉刷新和iCloud状态处理。
    /// 返回的任务在这一轮全部检查做完时结束，供测试等待。
    @discardableResult
    public func checkExternalModifications(in part: IndexPart? = nil) -> Task<Void, Never> {
        // 冻结的页不读原件，也不能让空巡检占着队列，害重载放行时误以为这篇正忙。
        let checks = sessions.values.filter { !$0.isFrozen && part?.contains($0.logicalPath) != false }.map { $0.scheduleExternalModificationCheck() }
        return Task {
            for check in checks { await check.value }
        }
    }

    /// 同时锁逻辑路径和物理地址，后者即使索引尚未扫描也能挡下。会话再次移动时追加当前地址。
    private struct FileOperationProtection {
        let paths: Set<WorkspacePath>
        var addresses: Set<URL>
        let ids: Set<SessionID>
    }

    private var fileOperations: [UUID: FileOperationProtection] = [:]
    public private(set) var isICloudFrozen = false
    public private(set) var isICloudColdStartConnecting = false
    public private(set) var freezeGeneration: UInt64 = 0
    private var frozenICloudRoot: URL?
    @ObservationIgnored private var activeFrozenReload: (generation: UInt64, task: Task<[SessionID: DocumentSessionCore.ReloadFrozenOutcome], Never>)?
    public var isReloadingFrozenICloud: Bool { activeFrozenReload != nil }
    /// 重载里打开、复读各一步的时限。一篇停在文件协调上，到时限按「暂时不可用」留作冻结，其余照常放行。
    static var frozenReloadStepLimit: Int { 10_000 }
    @ObservationIgnored private var frozenReloadSteps: [FrozenReloadStep] = []
    public var hasFrozenSessions: Bool { sessions.values.contains { !$0.isClosed && $0.isFrozen } }
    public func frozenSessionIDs() -> Set<SessionID> { Set(sessions.values.filter { !$0.isClosed && $0.isFrozen }.map(\.id)) }

    public func setICloudColdStartConnecting(_ connecting: Bool) {
        isICloudColdStartConnecting = connecting
    }

    public func clearICloudFreezeIfNoFrozenSessions() {
        guard !hasFrozenSessions, activeFrozenReload == nil else { return }
        isICloudFrozen = false
        frozenICloudRoot = nil
    }

    /// 同步冻结全部 iCloud 会话：写盘立刻锁死、从路径槽位解绑、有改动者立即写本地备份；
    /// 没有标签页指着也没有改动的干净会话随后关闭，有改动的留在会话池里。
    @discardableResult
    public func freezeICloudSessions(
        generation: UInt64,
        oldRoot: URL?,
        activeTabSessionIDs: Set<SessionID> = []
    ) -> Set<SessionID> {
        isICloudFrozen = true
        isICloudColdStartConnecting = false
        if generation > freezeGeneration {
            freezeGeneration = generation
        }
        // 正在进行的重载当场作废，不等停在协调上的那篇：恢复以后马上能再点「重新载入」。
        activeFrozenReload = nil
        for step in frozenReloadSteps { step.finish(.stayedFrozen) }
        if let oldRoot {
            frozenICloudRoot = oldRoot
        }
        let effectiveGeneration = max(freezeGeneration, 1)
        var frozenIDs: Set<SessionID> = []
        var unreferencedCleanIDs: [SessionID] = []
        for session in Array(sessions.values) {
            guard !session.isClosed, !session.isDetached else { continue }
            let isICloud = session.logicalPath.isInICloud
                || oldRoot.map {
                    files.isSameOrDescendant(session.originalURL, of: $0)
                        || files.isSameOrDescendant(session.fileURL, of: $0)
                } == true
                || frozenICloudRoot.map {
                    files.isSameOrDescendant(session.originalURL, of: $0)
                        || files.isSameOrDescendant(session.fileURL, of: $0)
                } == true
            guard isICloud else { continue }
            let didFreeze = session.freeze(generation: effectiveGeneration)
            unbind(session)
            guard didFreeze else { continue }
            frozenIDs.insert(session.id)
            if !activeTabSessionIDs.contains(session.id), !session.hasUnkeptChanges, !session.hasUnsavedChanges, session.pendingRecovery == nil {
                unreferencedCleanIDs.append(session.id)
            }
        }
        for id in unreferencedCleanIDs {
            guard closingInactiveIDs.insert(id).inserted else { continue }
            Task {
                guard self.closingInactiveIDs.remove(id) != nil else { return }
                await self.closeUnusedSession(id)
            }
        }
        return frozenIDs
    }

    /// 带详细目标状态（就位 / 确认缺失 / 暂时不可用 / 过期）的整批重载：先逐篇核对并保持关写，全部通过后再统一放行。
    @discardableResult
    public func reloadFrozenICloudSessions(
        expectedGeneration: UInt64,
        accountChanged: Bool,
        resolveTargetResult: @escaping (Session) -> DocumentSessionCore.FrozenReloadTarget,
        isStillNormal: @escaping () -> Bool,
        makeFreshDocument: ((Session, URL) -> (document: any SessionDocument, files: any SessionFileSystem))? = nil
    ) async -> [SessionID: DocumentSessionCore.ReloadFrozenOutcome] {
        if let active = activeFrozenReload, active.generation == expectedGeneration {
            return await active.task.value
        }
        let task = Task<[SessionID: DocumentSessionCore.ReloadFrozenOutcome], Never> { [weak self] in
            guard let self else { return [:] }
            return await self.performReloadFrozenICloudSessions(
                expectedGeneration: expectedGeneration,
                accountChanged: accountChanged,
                resolveTargetResult: resolveTargetResult,
                isStillNormal: isStillNormal,
                makeFreshDocument: makeFreshDocument
            )
        }
        activeFrozenReload = (expectedGeneration, task)
        let result = await task.value
        if activeFrozenReload?.generation == expectedGeneration {
            activeFrozenReload = nil
        }
        return result
    }

    private func performReloadFrozenICloudSessions(
        expectedGeneration: UInt64,
        accountChanged: Bool,
        resolveTargetResult: @escaping (Session) -> DocumentSessionCore.FrozenReloadTarget,
        isStillNormal: @escaping () -> Bool,
        makeFreshDocument: ((Session, URL) -> (document: any SessionDocument, files: any SessionFileSystem))?
    ) async -> [SessionID: DocumentSessionCore.ReloadFrozenOutcome] {
        let frozenSessions = sessions.values
            .filter { !$0.isClosed && $0.isFrozen && $0.frozenGeneration == expectedGeneration }
            .sorted { $0.logicalPath < $1.logicalPath }
        let stillNormal: () -> Bool = { [weak self] in
            guard let self else { return false }
            return isStillNormal() && self.freezeGeneration == expectedGeneration
        }

        guard !frozenSessions.isEmpty else {
            liftFreezeAfterReload(outcomes: [:], stillNormal: stillNormal)
            return [:]
        }

        // 阶段 1：各篇一起打开、暂存，都不写盘。每篇有时限，互不等待。
        var preparedOutcomes = await runFrozenReloadStep(on: frozenSessions, stillNormal: stillNormal) { [weak self] session, step in
            await session.prepareUnfreezeAndReload(
                expectedGeneration: expectedGeneration,
                target: resolveTargetResult(session),
                sampleCurrentOrigin: { self?.backupOrigin?(session.logicalPath, $0) },
                accountChanged: accountChanged,
                step: step,
                makeFreshDocument: makeFreshDocument.map { factory in { url in factory(session, url) } }
            )
        }

        // 阶段 2：等待别的文稿打开时原件可能又改过，全部打开以后各篇重新协调读取。
        if !preparedOutcomes.values.contains(.stayedFrozen), stillNormal() {
            let staged = frozenSessions.filter { preparedOutcomes[$0.id] == nil }
            let verified = await runFrozenReloadStep(on: staged, stillNormal: stillNormal) { session, step in
                await session.verifyStagedReload(expectedGeneration: expectedGeneration, step: step)
            }
            preparedOutcomes.merge(verified) { _, new in new }
        }
        let batchAborted = preparedOutcomes.values.contains(.stayedFrozen)
        guard !batchAborted, stillNormal() else {
            for session in frozenSessions {
                session.abortStagedReload(expectedGeneration: expectedGeneration)
                preparedOutcomes[session.id] = session.isClosed ? .skipped : .stayedFrozen
            }
            return preparedOutcomes
        }

        // 到时限的那几篇，暂存的文稿当场作废。
        for session in frozenSessions where preparedOutcomes[session.id] == .temporarilyUnavailable {
            session.abortStagedReload(expectedGeneration: expectedGeneration)
        }

        // 不在逐篇放行之间等待文件系统或另一篇的队列。关闭缺失稿的收尾留到最后。
        var outcomes = preparedOutcomes
        var closing: [Session] = []
        for session in frozenSessions.reversed() where preparedOutcomes[session.id] == nil {
            let outcome = session.commitStagedReload(
                expectedGeneration: expectedGeneration, accountChanged: accountChanged,
                sampleCurrentOrigin: { self.backupOrigin?(session.logicalPath, $0) }
            )
            outcomes[session.id] = outcome
            switch outcome {
            case .resumedDirty, .alreadySaved, .reloadedClean, .enteredConflict:
                guard sessions[session.id] === session, !session.isClosed, !session.isDetached, !session.isFrozen else { continue }
                let path = session.logicalPath
                if sessionIDByPath[path] == nil || sessionIDByPath[path] == session.id {
                    sessionIDByPath[path] = session.id
                    closedSessionRevision += 1
                } else {
                    session.detach(.deletedRemotely)
                    outcomes[session.id] = .detachedReadOnly
                }
            case .detachedReadOnly:
                unbind(session)
                closedSessionRevision += 1
            case .cleanOriginalMissing:
                closing.append(session)
            case .stayedFrozen, .temporarilyUnavailable, .skipped:
                break
            }
        }

        // 会话已经核准关闭。旧系统文稿在后台关，它停在协调上也不拖住这次重载。
        for session in closing {
            removeClosedSession(session)
            Task { await session.completeClosingWithoutSaving() }
        }
        liftFreezeAfterReload(outcomes: outcomes, stillNormal: stillNormal)
        return outcomes
    }

    private func liftFreezeAfterReload(
        outcomes: [SessionID: DocumentSessionCore.ReloadFrozenOutcome], stillNormal: () -> Bool
    ) {
        guard stillNormal(), frozenSessionIDs().allSatisfy({ outcomes[$0] == .temporarilyUnavailable }) else { return }
        isICloudFrozen = false
        frozenICloudRoot = nil
    }

    /// 各篇同时做同一步，全部有了结果才返回。返回值里没有的那几篇已暂存好，等下一步。
    private func runFrozenReloadStep(
        on batch: [Session],
        stillNormal: @escaping () -> Bool,
        _ action: @escaping @MainActor (Session, FrozenReloadStep) async -> DocumentSessionCore.ReloadFrozenOutcome?
    ) async -> [SessionID: DocumentSessionCore.ReloadFrozenOutcome] {
        let steps = batch.map { session in
            let step = FrozenReloadStep(stillNormal: stillNormal)
            let timer = session.clock.schedule(afterMilliseconds: Self.frozenReloadStepLimit) {
                step.finish(.temporarilyUnavailable)
            }
            frozenReloadSteps.append(step)
            Task {
                step.finish(await action(session, step))
                timer.cancel()
            }
            return (session, step)
        }
        var outcomes: [SessionID: DocumentSessionCore.ReloadFrozenOutcome] = [:]
        for (session, step) in steps {
            if let outcome = await step.wait() { outcomes[session.id] = outcome }
        }
        frozenReloadSteps.removeAll { step in steps.contains { $0.1 === step } }
        return outcomes
    }

    public func isBusy(_ path: WorkspacePath, includingAncestors: Bool = false, allowingFrozenICloud: Bool = false) -> Bool {
        // 明确放弃在主线程当场核准。等旧UIDocument真正关闭前，既不借出它也不新开同址原件。
        _ = closedSessionRevision
        let target = store?.candidateFileAddress(for: path)
        if let id = sessionIDByPath[path], sessions[id]?.isClosed == true { return true }
        if includingAncestors, hasClosingBoundSession(matching: path, target: target) { return true }
        let blockICloud = isICloudColdStartConnecting || activeFrozenReload != nil || (isICloudFrozen && !allowingFrozenICloud)
        if blockICloud {
            if path.isInICloud { return true }
            if let frozenICloudRoot, let target,
               files.isSameOrDescendant(target, of: frozenICloudRoot) { return true }
        }
        guard !fileOperations.isEmpty else { return false }
        return fileOperations.values.contains { operation in
            if operation.paths.contains(where: {
                path.isSameOrDescendant(of: $0) || (includingAncestors && $0.isSameOrDescendant(of: path))
            }) { return true }
            guard let target else { return false }
            let addresses = operation.addresses.union(operation.ids.compactMap { sessions[$0].flatMap { ($0.isDetached || $0.isFrozen) ? nil : $0.fileURL } })
            return addresses.contains {
                files.isSameOrDescendant(target, of: $0)
                    || (includingAncestors && files.isSameOrDescendant($0, of: target))
            }
        }
    }

    private func hasClosingBoundSession(matching path: WorkspacePath, target: URL?) -> Bool {
        sessionIDByPath.values.contains { id in
            guard let session = sessions[id], session.isClosed else { return false }
            let boundPath = session.logicalPath
            if boundPath.isSameOrDescendant(of: path) || path.isSameOrDescendant(of: boundPath) { return true }
            guard let target, !session.isDetached else { return false }
            return files.isSameOrDescendant(session.fileURL, of: target)
                || files.isSameOrDescendant(target, of: session.fileURL)
        }
    }

    /// 先存好关掉受影响的文稿。已打开的会话、要操作的位置与文稿的实际地址一直保护到事务返回。
    public func withClosedDocuments<T>(
        at paths: [WorkspacePath],
        allowingFrozenICloud: Bool = false,
        perform: @MainActor () async throws -> T
    ) async throws -> T {
        if paths.isEmpty { return try await perform() }
        let requested = paths.map { ($0, store?.candidateFileAddress(for: $0)) }
        var protected = Set(paths)
        let affected = Set(paths.flatMap { matches($0, underPrefix: true).map(\.id) })
        var addresses = Set(paths.compactMap { store?.candidateFileAddress(for: $0) })
        for id in affected {
            guard let session = sessions[id] else { continue }
            protected.insert(session.logicalPath)
            if !session.isDetached && !session.isFrozen { addresses.insert(session.fileURL) }
            if let target = store?.existingLogicalPath(forFileURL: session.fileURL, incoming: false) { protected.insert(target) }
        }
        if let busy = protected.first(where: { isBusy($0, includingAncestors: true, allowingFrozenICloud: allowingFrozenICloud) }) {
            throw FileOperationBlocked.busy(shownName(of: busy))
        }
        let operation = UUID()
        fileOperations[operation] = FileOperationProtection(paths: protected, addresses: addresses, ids: affected)
        defer { fileOperations.removeValue(forKey: operation) }
        // 停住了就不会再动磁盘，占着的当场放开：页面马上回来，不用等停着的那一步
        if #available(macOS 15, iOS 18, *) {
            FileOperation.current?.whenCancelled { [weak self] in self?.fileOperations.removeValue(forKey: operation) }
        }
        try await closeSessions(affected)
        try Task.checkCancellation()
        // 等的时候外部文件夹那一行可能重新选了别的、换了地方，路径不变：不能做到它头上
        for (path, address) in requested where !Self.isSameAddress(address, store?.candidateFileAddress(for: path)) {
            throw FileOperationBlocked.changed(shownName(of: path))
        }
        // 等待期间如又有文稿搬进，不能在它仍打开时执行操作。
        if let path = paths.first(where: { !matches($0, underPrefix: true).isEmpty }) {
            throw FileOperationBlocked.busy(shownName(of: path))
        }
        return try await perform()
    }

    /// 操作的也许是整个外部文件夹。
    private func shownName(of path: WorkspacePath) -> String { store?.externalNames.shown(path).name ?? path.name }

    private static func isSameAddress(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return PathIdentity.equalsDiskURL(lhs, rhs)
    }

    /// 改名、移动或取消挂载外部工作区前，必须先等待受影响会话保存并关闭，杜绝写回旧路径复活文件。
    private func closeSessions(_ ids: Set<SessionID>) async throws {
        // 先保护不能写回的旧页、冻结中的脏页和已收到外部移动回调的稿，避免提前关闭同名新页。
        for id in ids {
            guard let session = sessions[id] else { continue }
            if (session.isDetached || session.isFrozen || session.isPendingExternalMoveDetach) && session.hasUnkeptChanges {
                throw FileOperationBlocked.unsaved(
                    path: session.logicalPath, reason: session.unsavedCloseReason, sessionID: id
                )
            }
        }
        for id in ids {
            try Task.checkCancellation()
            guard let session = sessions[id] else { continue }
            // 从没打开成功的没有要存的，不等：提供器不回应时，它一直停在打开上，要移除那个文件夹也得关得掉
            if session.closeIfNeverOpened() {
                removeClosedSession(session)
                continue
            }
            if session.isLoaded, sessionIDByPath[session.logicalPath] == id {
                snapshots[session.logicalPath] = session.viewportSnapshot()
            }
            if #available(macOS 15, iOS 18, *) {
                FileOperation.current?.whenCancelled { [weak session] in session?.stopClosing() }
            }
            if !session.isDetached && !session.isFrozen, await session.closeDocument() {
                removeClosedSession(session)
                continue
            }
            try Task.checkCancellation()
            // 正在关闭时原件也可能被删除或冻结。已断开/冻结的会话只凭无改动或同版本副本放行；
            // 等附件期间被修剪或用户放弃先关掉的，照常移除，不误报有未保存的更改。
            guard (session.isDetached || session.isFrozen), await session.closeIfKept() else {
                throw FileOperationBlocked.unsaved(
                    path: session.logicalPath, reason: session.unsavedCloseReason, sessionID: id
                )
            }
            removeClosedSession(session)
        }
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
        guard sessions[id] === session else { return false }
        return session.beginClosingWithoutSaving(decision) {
            willClose()
            if sessionIDByPath[session.logicalPath] == id {
                snapshots[session.logicalPath] = nil
            }
            session.retireBackup(through: session.mutationRevision)
        }
    }

    private func completeRelease(_ session: Session) async {
        await session.completeClosingWithoutSaving()
        removeClosedSession(session)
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
            guard !activeIDs.contains(id),
                  let session = sessions[id], session.canPrune else { return nil }
            return session
        }
        let immediate = inactive.filter { $0.isDetached || $0.isFrozen || !$0.isLoaded }
        let cached = inactive.filter { !$0.isDetached && !$0.isFrozen && $0.isLoaded }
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
        guard let session = sessions[id], session.canPrune,
              isStillUnused(id) else { return }
        let mark = borrowMarks[id]
        let stillUnused = { [weak self] () -> Bool in
            guard let self else { return false }
            return borrowMarks[id] == mark && isStillUnused(id)
        }
        if session.isLoaded, sessionIDByPath[session.logicalPath] == id {
            snapshots[session.logicalPath] = session.viewportSnapshot()
        }
        if session.isDetached || session.isFrozen {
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

    /// 窗口注销不能代替用户放弃。断开或冻结的原稿仍可从同进程的其他窗口找回。
    public func detachedDraft(_ id: SessionID) -> Session? {
        guard let session = sessions[id],
              !session.isClosed, (session.isDetached || session.isFrozen), session.hasUnkeptChanges else { return nil }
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
            if !session.isDetached && !session.isFrozen { fileOperations[operation]?.addresses.insert(session.fileURL) }
        }
        unbind(session)
        accessOrder.removeAll { $0 == session.id }
        saveSnapshots()
        closedSessionRevision += 1
    }

}
