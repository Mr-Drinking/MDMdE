// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import MarkdownCore

extension WorkspaceStore: SessionWorkspace {}

/// App提供会话工厂、窗口回调、工作区查询和视口的持久化。
final class DocumentSessionPool: SessionPool<DocumentSession> {
    private let store: WorkspaceStore?
    private static let snapshotsKey = "mdmde_viewportSnapshots_v1"
    /// 实时读取 Apple 账号标识（后台写盘前复核身份用）。
    @ObservationIgnored var cloudIdentityProvider: (@Sendable () -> Data?)?
    /// 读取当前已确认连接的 Apple 账号（与实时身份独立，避免将已漂移的新账号误当成原账号）。
    @ObservationIgnored var expectedCloudAccountProvider: (() -> Data?)?
    /// 附件落盘前签发云端写入许可。
    @ObservationIgnored var cloudAttachmentPermitProvider: (() -> ICloudImportPermit?)?

    init(store: WorkspaceStore? = nil, backups: SessionBackups? = nil, fileChanges: FileChangeChannel = FileChangeChannel()) {
        self.store = store
        let defaults = store?.defaults ?? .standard
        let key = Self.snapshotsKey
        func save(_ snapshots: [String: SavedViewportSnapshot]) {
            if let data = try? JSONEncoder().encode(snapshots) { defaults.set(data, forKey: key) }
        }
        var snapshots: [String: SavedViewportSnapshot] = [:]
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: SavedViewportSnapshot].self, from: data) {
            snapshots = decoded
            if let store {
                for (path, value) in decoded {
                    let migrated = store.migrateLegacyLogicalPath(path)
                    guard migrated != path else { continue }
                    snapshots.removeValue(forKey: path)
                    // 新旧记录并存时保留已经按新路径保存的光标位置。
                    if !migrated.isEmpty, snapshots[migrated] == nil { snapshots[migrated] = value }
                }
                if snapshots != decoded { save(snapshots) }
            }
        }
        super.init(
            workspace: store,
            files: store?.sessionFiles ?? CoordinatedSessionFiles(),
            backups: backups,
            snapshots: snapshots,
            fileChanges: fileChanges,
            persist: save
        )
    }

    func session(
        for path: String,
        restoring draft: SessionBackup? = nil,
        windowID: UUID? = nil,
        fileURL: URL,
        preferences: EditorPreferences,
        onOpenLink: @escaping (String, String, Bool?) -> Void,
        onShowToast: @escaping (String) -> Void,
        onSaveError: @escaping (DocumentSession.SaveFailure) -> Void,
        assetFolderSetting: @escaping (String) -> AssetFolderSetting?,
        imagePasteFormat: @escaping () -> ImagePasteFormat = { .original },
        onFilesChanged: @escaping () -> Void
    ) -> DocumentSession? {
        func register(_ session: DocumentSession) {
            if let windowID {
                session.registerWindowHandlers(
                    for: windowID,
                    onOpenLink: onOpenLink,
                    onShowToast: onShowToast,
                    onSaveError: onSaveError
                )
            }
        }
        func create() -> DocumentSession {
            let created = DocumentSession(
                id: draft?.id ?? SessionID(),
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
                cloudIdentityProvider: cloudIdentityProvider,
                expectedCloudAccountProvider: expectedCloudAccountProvider,
                cloudAttachmentPermitProvider: cloudAttachmentPermitProvider,
                preferences: preferences,
                onOpenLink: onOpenLink,
                onShowToast: onShowToast,
                onSaveError: onSaveError,
                assetFolderSetting: assetFolderSetting,
                imagePasteFormat: imagePasteFormat,
                onFilesChanged: onFilesChanged
            )
            register(created)
            return created
        }
        if let draft { return restore(draft, at: store?.url(for: path), create: create) }
        return obtain(path: path, fileURL: fileURL, reuse: { existing in
            existing.updatePreferences(preferences)
            register(existing)
        }, create: create)
    }

    func updatePreferences(_ preferences: EditorPreferences) {
        forEachSession { $0.updatePreferences(preferences) }
    }

    /// 此前因 iCloud 下载失败停在错误页的会话，若文件现已下载到位，自动重新打开。
    func retryRecoveredCloudSessions() {
        guard !isICloudFrozen else { return }
        forEachSession { session in
            let path = session.logicalPath
            guard !session.isDetached, !session.isFrozen, session.failedDueToICloudDownload,
                  session.loadError != nil,
                  !session.isClosed,
                  !session.isLoaded
            else { return }
            if let store, store.isCloudOnlyFile(path) { return }
            let diskAvail = ICloudSyncService.diskAvailability(
                forLogicalURL: session.fileURL,
                placeholderURL: store?.placeholderURL(for: path)
            )
            if !diskAvail.isMissingLocalContent {
                session.retryOpening()
            }
        }
    }
}
