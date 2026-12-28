// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import MarkdownCore

extension WorkspaceStore: SessionWorkspace {}

/// App提供会话工厂、窗口回调、工作区查询，存下每篇看到哪儿、显不显示行号。
final class DocumentSessionPool: SessionPool<DocumentSession> {
    private let store: WorkspaceStore?
    private static let snapshotsKey = "mdmde_viewportSnapshots_v1"
    /// 只记单独设过的，只存本机：设置里的那一项随iCloud同步，管没设过的。
    private static let lineNumbersKey = "mdmde_documentLineNumbers_v1"

    /// 认不出的写法跳过。
    private static func savedLineNumbers(in defaults: UserDefaults) -> [WorkspacePath: Bool] {
        (defaults.dictionary(forKey: lineNumbersKey) ?? [:]).reduce(into: [:]) {
            if let path = WorkspacePath(address: $1.key) { $0[path] = $1.value as? Bool }
        }
    }

    init(store: WorkspaceStore? = nil, backups: SessionBackups? = nil, fileChanges: FileChangeChannel = FileChangeChannel()) {
        self.store = store
        let defaults = store?.defaults ?? .standard
        let key = Self.snapshotsKey
        func save(_ snapshots: [WorkspacePath: SavedViewportSnapshot]) {
            if let data = try? JSONEncoder().encode(snapshots) { defaults.set(data, forKey: key) }
        }
        let snapshots = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([WorkspacePath: SavedViewportSnapshot].self, from: $0) } ?? [:]
        super.init(
            workspace: store,
            files: store?.sessionFiles ?? CoordinatedSessionFiles(),
            backups: backups,
            snapshots: snapshots,
            lineNumbers: Self.savedLineNumbers(in: defaults),
            fileChanges: fileChanges,
            persist: save,
            persistLineNumbers: { lineNumbers in
                defaults.set(Dictionary(lineNumbers.map { ($0.key.address, $0.value) }) { first, _ in first }, forKey: Self.lineNumbersKey)
            }
        )
    }

    func session(
        for path: WorkspacePath,
        restoring draft: SessionBackup? = nil,
        windowID: UUID? = nil,
        fileURL: URL,
        preferences: EditorPreferences,
        onOpenLink: @escaping DocumentSession.OpenLink,
        onShowToast: @escaping (String) -> Void,
        onSaveError: @escaping (DocumentSession.SaveFailure) -> Void,
        assetFolderSetting: @escaping (WorkspacePath) -> AssetFolderSetting?,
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
                cloudAccountCheck: store?.cloudAccountCheck,
                cloudAttachmentPermitProvider: store.map { store in
                    { [weak store] in try? store?.iCloudImportPermit() }
                },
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
