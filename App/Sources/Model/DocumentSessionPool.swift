// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文稿会话的保活池（ADR-007 / ADR-012）：
//   · 按逻辑路径唯一索引打开着的 DocumentSession，多个窗口共用同一个会话；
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
    case unsaved(path: String, reason: PendingUnsavedClose.Reason)
    case changed(String)

    /// 挡住这次操作的那篇文稿和原因；不是被文稿挡住的为 nil。
    var blockedBy: (path: String, reason: PendingUnsavedClose.Reason)? {
        guard case .unsaved(let path, let reason) = self else { return nil }
        return (path, reason)
    }

    var errorDescription: String? {
        switch self {
        case .busy(let name):
            "“\(name)”正在进行另一项文件操作，请稍后再试。"
        case .changed(let name):
            "“\(name)”的位置已改变，请刷新文件列表后再试。"
        case .unsaved(let path, let reason):
            Self.unsavedMessage(name: WorkspacePath.name(of: path), reason: reason)
        }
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

/// 管理所有已打开文稿的保活会话池，按文件路径唯一索引。
@Observable
final class DocumentSessionPool {
    @ObservationIgnored private var sessions: [String: DocumentSession] = [:]
    @ObservationIgnored private var snapshots: [String: SavedViewportSnapshot] = [:]
    @ObservationIgnored private var accessOrder: [String] = []
    @ObservationIgnored private var closingInactivePaths: Set<String> = []
    private var closedSessionRevision = 0
    private static let snapshotsKey = "mdmde_viewportSnapshots_v1"
    private static let maxCachedInactiveSessions = 6

    private let store: WorkspaceStore?

    init(store: WorkspaceStore? = nil) {
        self.store = store
        loadSnapshots()
    }

    func existingSession(for path: String) -> DocumentSession? {
        // 池里没有这个路径：可能是正在搬的会话的新路径（修复重构计划 3E-6 补）
        guard let session = sessions[path] else { return movingSession(openingFileAt: path) }
        // 和原件断开以后（在别处被删、iCloud 用不了）索引可能已移除或指向别处，允许直接读取这样的会话。
        // 在「文件」App 里被改名、移走、还没迁到新路径的，按搬走之前的地址认（修复重构计划 3E-6 第 3 件）
        if !session.isDetached, let url = store?.url(for: path), !session.matchesFileOrAddressBeforeMove(at: url) {
            return nil
        }
        return session
    }

    /// 在「文件」App 里被改名、移走、还没迁到新路径的会话（记着搬走之前的地址，池里的键还是旧路径）里，
    /// 现在打开的就是 `path` 在索引里对着的那个文件的那一个；没有为 nil。
    ///
    /// 重新扫描完、迁移之前，文件列表里已经有了新路径。这时在新路径上又打开这篇（文件列表、链接、最近项目、另一个窗口），
    /// 借出的是这个会话，不另开一个：另开的话同一个文件有两个 UIDocument，迁移时新开的那个被放弃，里面打的字会丢
    /// （修复重构计划 3E-6 补，作者 2026-12-17 定）。迁完以后它就在新路径上，标签页都改到新路径，还是这一个会话。
    /// 只认它现在打开的那个文件，不认搬走之前的地址，也不认没在搬的会话：别的文件的路径借不到它。
    private func movingSession(openingFileAt path: String) -> DocumentSession? {
        guard let url = store?.url(for: path) else { return nil }
        return sessions.values.first { $0.addressBeforeExternalMove != nil && $0.matchesFile(at: url) }
    }

    /// 供外部改名/移动回调按旧键直接取回活跃会话（此时 `store.url(for: oldPath)` 可能已失效或指向旧位置）。
    func rawSession(for path: String) -> DocumentSession? {
        sessions[path]
    }

    func allSessionPaths() -> [String] {
        Array(sessions.keys)
    }

    func session(
        for path: String,
        windowID: UUID? = nil,
        fileURL: URL,
        preferences: EditorPreferences,
        onOpenLink: @escaping (String, String, Bool?) -> Void,
        onShowToast: @escaping (String) -> Void,
        onSaveError: @escaping (String) -> Void,
        assetFolderSetting: @escaping (String) -> AssetFolderSetting?,
        imagePasteFormat: @escaping () -> ImagePasteFormat = { .original },
        onFilesChanged: @escaping () -> Void,
        onDidMoveExternally: ((_ oldPath: String, _ newURL: URL) -> Void)? = nil
    ) -> DocumentSession? {
        // 关闭期间重新打开同一个文稿时，先用原来的会话，关闭完成后再重新加载。
        _ = closedSessionRevision
        touchSessionOrder(path)
        // 正在关闭（改名、移动、删除）中的会话仍留在池里，界面这时取到的是它，不会另开一个写回旧路径
        if let existing = sessions[path] {
            // 外部工作区被改名或重扫时，旧会话不能借给同逻辑路径的另一个原件。
            guard existing.matchesFile(at: fileURL) else { return nil }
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
            onDidMoveExternally: onDidMoveExternally
        )
        if let windowID {
            created.registerWindowHandlers(
                for: windowID,
                onOpenLink: onOpenLink,
                onShowToast: onShowToast,
                onSaveError: onSaveError
            )
        }
        sessions[path] = created
        created.startOpening(snapshot: snapshots[path])
        return created
    }

    /// 外部改名/移动时把仍在池里的活跃会话无损迁移到新逻辑路径，防止残留旧键和同文件双 `UIDocument`。
    func migrateActiveSession(from oldPath: String, to newPath: String) {
        guard oldPath != newPath, let session = sessions.removeValue(forKey: oldPath) else { return }
        // 收到移动通知以后在新路径上打开的借的就是这个会话（`existingSession(for:)`），新路径上不会另有一份同一个文件的会话
        // （修复重构计划 3E-6 补）；收到通知之前那一瞬另开的（会话还不知道自己被搬了）照旧放弃，没处理
        if let displaced = sessions.removeValue(forKey: newPath), displaced !== session {
            Task { await displaced.discardAndCloseDocument() }
        }
        session.updateLogicalPath(newPath)
        sessions[newPath] = session
        accessOrder.removeAll { $0 == newPath }
        accessOrder = accessOrder.map { $0 == oldPath ? newPath : $0 }
        if let snap = snapshots.removeValue(forKey: oldPath) {
            snapshots[newPath] = snap
            saveSnapshots()
        }
        closedSessionRevision += 1
    }

    private func touchSessionOrder(_ path: String) {
        accessOrder.removeAll { $0 == path }
        accessOrder.append(path)
    }

    func updatePreferences(_ preferences: EditorPreferences) {
        for session in sessions.values {
            session.updatePreferences(preferences)
        }
    }

    func snapshotAllAndPersist() {
        for (path, session) in sessions where session.isLoaded {
            snapshots[path] = session.viewportSnapshot()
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
            if busyPrefixes.contains(where: {
                WorkspacePathMigration.matches(prefix, prefix: $0) || WorkspacePathMigration.matches($0, prefix: prefix)
            }) { throw FileOperationBlocked.busy(WorkspacePath.name(of: prefix)) }
            return try sessions.compactMap { path, session in
                guard WorkspacePathMigration.matches(path, prefix: prefix) else { return nil }
                if session.isDetached, !session.hasUnkeptChanges { return nil }
                guard let url = store?.url(for: path), session.matchesFile(at: url) else {
                    throw FileOperationBlocked.changed(WorkspacePath.name(of: path))
                }
                return session
            }
        }

        for _ in 0..<2 {
            for session in try matchingSessions() {
                guard !session.hasExternalConflict, await session.flushSaveIfNeeded() else {
                    throw FileOperationBlocked.unsaved(path: session.logicalPath, reason: session.unsavedCloseReason)
                }
            }
            // 保存后面的文稿时，另一窗口仍可编辑前面的文稿。持续变动时宁可让用户重试。
            guard let dirty = try matchingSessions().first(where: {
                $0.hasExternalConflict || $0.hasUnsavedChanges
            }) else { return }
            if dirty.hasExternalConflict {
                throw FileOperationBlocked.unsaved(path: dirty.logicalPath, reason: dirty.unsavedCloseReason)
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
        for (path, session) in sessions {
            guard session.failedDueToICloudDownload,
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

    /// 文件操作等系统返回期间，其他窗口也不能按旧索引重新打开将要删除或替换的文稿。
    private var busyPrefixes: Set<String> = []

    func isBusy(_ path: String) -> Bool {
        busyPrefixes.contains { WorkspacePathMigration.matches(path, prefix: $0) }
    }

    /// 先保存并关闭这些路径下的文稿，再做文件操作。被挡住时抛 `FileOperationBlocked`，此时还没动任何文件；
    /// 被某一篇关不掉的文稿挡住时，错误带着这一篇的路径和原因（修复重构计划 3E-6 第 2 件）。
    func withClosedDocuments<T>(at paths: [String], perform: () async throws -> T) async throws -> T {
        if paths.isEmpty { return try await perform() }
        if let busy = paths.first(where: { path in
            isBusy(path) || busyPrefixes.contains { WorkspacePathMigration.matches($0, prefix: path) }
        }) {
            throw FileOperationBlocked.busy(WorkspacePath.name(of: busy))
        }
        busyPrefixes.formUnion(paths)
        defer { busyPrefixes.subtract(paths) }
        for path in paths {
            if let blocked = await closeSessions(under: path) {
                throw FileOperationBlocked.unsaved(path: blocked.path, reason: blocked.reason)
            }
        }
        return try await perform()
    }

    func forgetSnapshots(under prefix: String) {
        snapshots = snapshots.filter { !WorkspacePathMigration.matches($0.key, prefix: prefix) }
        saveSnapshots()
    }

    /// 改名、移动或取消挂载外部工作区前，必须先等待受影响会话保存并关闭，杜绝写回旧路径复活文件。
    /// 返回第一篇关不掉的文稿路径和原因（改动存不进去、有冲突没处理、和原件断开了但还有没留下的改动；
    /// 原因取 `DocumentSession.unsavedCloseReason`，同关页时的补救框），全部关好时返回 nil。
    /// 和原件断开了、改动已经另存成副本（横幅上的「另存副本」）而字没再变的，和没有改动的一样直接放弃（修复重构计划 3E-6 补）。
    private func closeSessions(under prefix: String) async -> (path: String, reason: PendingUnsavedClose.Reason)? {
        let matching = sessions.keys.filter { WorkspacePathMigration.matches($0, prefix: prefix) }
        var closed: [(String, DocumentSession)] = []
        defer {
            for (path, session) in closed { removeClosedSession(session, at: path) }
        }
        for path in matching {
            guard let session = sessions[path] else { continue }
            if session.isDetached {
                // 和原件断开了（原件没了、iCloud 用不了）但还有没留下的改动：不替用户放弃，挡住这次文件操作，让他先到那一页另存或放弃
                guard !session.hasUnkeptChanges else { return (path, session.unsavedCloseReason) }
                await session.discardAndCloseDocument()
                closed.append((path, session))
                continue
            }
            if session.isLoaded { snapshots[path] = session.viewportSnapshot() }
            if !(await session.closeDocument()) {
                // 关之前的那笔存盘刚落盘原件就被删了：没有剩下的改动，和上面一样直接放弃关闭，不挡这次文件操作
                guard session.isDetached, !session.hasUnkeptChanges else { return (path, session.unsavedCloseReason) }
                await session.discardAndCloseDocument()
            }
            closed.append((path, session))
        }
        return nil
    }

    /// iCloud 用不了以后（状态落定、不是可用），先把这些路径下还有没存改动的会话和原件断开（修复重构计划 3E-6 第 1 件）：
    /// 停掉自动保存、写盘永久锁住，标签页留着，离开时问用户另存一份还是放弃，另存成功之前会话一直留着。
    /// 随后换标签页、修剪会话时跳过它们。没有改动的、没载入完的不动，标签页照旧换成起始页；已经断开的不改原因。
    func detachUnsavedSessions(where matches: (String) -> Bool, because reason: DocumentSession.Detachment) {
        for (path, session) in sessions where matches(path) {
            guard !session.isClosed, !session.isDetached, session.hasUnsavedChanges else { continue }
            session.detach(reason)
        }
    }

    /// 换了 Apple 账号时另存一篇的结果（`forceCloseOrDiscard(at:keepingUnsavedCopiesIn:)`）。
    struct UnsavedCopyResult: Equatable {
        /// 原来的逻辑路径。
        let path: String
        /// 另存的文件名；另存失败、改动没保住为 nil。
        let copyName: String?
    }

    /// 换了 Apple 账号：旧账号的会话一个都不留，绝不让它们滞留池中、按同一个逻辑路径借给新账号的文件。
    ///
    /// 有没留下的改动的（包括原件已在别处被删、iCloud 用不了被锁住的）先把编辑器里的文字另存一份进 `folder`（本地工作区），
    /// 再放弃，不按原路径写盘：换号以后容器在本机的路径可能还是同一个，原路径上的可能已经是新账号的文件
    /// （修复重构计划 3E-6 第 1 件）。另存之前先和原件断开，排着的自动保存、系统的自动保存都不再往原路径上写。
    /// 没有改动的照旧存好关掉，关不掉就放弃。和原件断开以后已经另存过副本、字没再变的不再另存一份
    /// （`DocumentSession.hasUnkeptChanges`，修复重构计划 3E-6 补）：断开了的会话存不了盘，关不掉，直接放弃。
    /// 返回这次另存了（或者没能另存）的那几篇的结果，按路径排好。
    func forceCloseOrDiscard(at paths: [String], keepingUnsavedCopiesIn folder: URL) async -> [UnsavedCopyResult] {
        var results: [UnsavedCopyResult] = []
        for prefix in paths {
            let matching = sessions.keys.filter { WorkspacePathMigration.matches($0, prefix: prefix) }
            for path in matching {
                guard let session = sessions[path] else { continue }
                if !session.isClosed, session.hasUnkeptChanges {
                    session.detach(.iCloudUnavailable)
                    let copyName = await session.saveCopyOfCurrentText(into: folder)
                    results.append(UnsavedCopyResult(path: path, copyName: copyName))
                    await session.discardAndCloseDocument()
                } else if !(await session.closeDocument()) {
                    await session.discardAndCloseDocument()
                }
                removeClosedSession(session, at: path)
            }
        }
        return results.sorted { $0.path < $1.path }
    }

    /// 关页时用户明确放弃了改动，移除会话和快照。
    func discardAndRemove(prefix: String) async {
        let matching = sessions.keys.filter { WorkspacePathMigration.matches($0, prefix: prefix) }
        for path in matching {
            snapshots.removeValue(forKey: path)
            if let session = sessions[path] {
                await session.discardAndCloseDocument()
            }
        }
        for path in matching {
            sessions.removeValue(forKey: path)
            accessOrder.removeAll { $0 == path }
        }
        if !matching.isEmpty {
            saveSnapshots()
            closedSessionRevision += 1
        }
    }

    /// 迁移本地视口快照键（改名/移动之后）。
    func migrateSnapshots(from oldPrefix: String, to newPrefix: String) {
        var changed = false
        var updated = snapshots
        for (key, snap) in snapshots {
            if let nextKey = WorkspacePathMigration.rewritten(key, from: oldPrefix, to: newPrefix) {
                updated.removeValue(forKey: key)
                updated[nextKey] = snap
                changed = true
            }
        }
        if changed {
            snapshots = updated
            saveSnapshots()
        }
    }

    /// 导航或关标签页后修剪不再展示的会话与非活跃窗口编辑器，限制内存上限。
    func pruneUnused(keeping activePaths: Set<String>, activeWindowIDs: Set<UUID>, isStillUnused: @escaping (String) -> Bool) {
        for session in sessions.values {
            session.releaseEditorControllers(notIn: activeWindowIDs)
        }

        let inactive = accessOrder.filter { !activePaths.contains($0) && sessions[$0] != nil }
        // 和原件断开了的、以及加载失败或尚未完成加载的会话绝不留在非活跃缓存里
        let immediateClose = inactive.filter {
            guard let session = sessions[$0] else { return true }
            return session.isDetached || session.loadError != nil || !session.isLoaded
        }
        let cached = inactive.filter {
            guard let session = sessions[$0] else { return false }
            return !session.isDetached && session.loadError == nil && session.isLoaded
        }
        let toClose = immediateClose + cached.dropLast(Self.maxCachedInactiveSessions)
        for path in toClose where closingInactivePaths.insert(path).inserted {
            Task {
                defer { self.closingInactivePaths.remove(path) }
                if isStillUnused(path) { _ = await self.closeAndRemove(path: path) }
            }
        }
    }

    func releaseControllers(forClosedWindow windowID: UUID) {
        for session in sessions.values {
            session.releaseEditorController(for: windowID)
        }
    }

    private func closeAndRemove(path: String) async -> Bool {
        guard let session = sessions[path] else { return true }
        // 和原件断开了：写不回原件，没有标签页指着就直接放弃（关标签页、换文稿时有没留下的改动的已经问过用户）
        if session.isDetached {
            await session.discardAndCloseDocument()
            removeClosedSession(session, at: path)
            return true
        }
        if session.isLoaded { snapshots[path] = session.viewportSnapshot() }
        guard await session.closeDocument() else { return false }
        removeClosedSession(session, at: path)
        return true
    }

    private func removeClosedSession(_ session: DocumentSession, at path: String) {
        guard sessions[path] === session else { return }
        sessions.removeValue(forKey: path)
        accessOrder.removeAll { $0 == path }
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
