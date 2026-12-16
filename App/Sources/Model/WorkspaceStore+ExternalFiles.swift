// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 系统交来的单个文稿怎么接（从 WorkspaceStore.swift 拆出，修复重构计划 3D；规则见那边开头的说明和 ADR-007）：
//   · 已经在某个工作区里的直接打开；
//   · 别的 App 交来的拷贝（导入）挪进真文件夹 `Documents/外部文稿`；
//   · 「文件」App 里的原件（打开）原地登记引用，原件在外面被改名、移走以后跟着迁。
// 原地打开的文稿的登记表存在核心文件里，由那边「原地打开的外部文稿的登记表」一节的方法改；这个文件只读它。
// 外部文件夹的挂载、卸载也在核心文件里（「外部文件夹的挂载与卸载」一节），挂载表本身在 ExternalFolderMounts.swift。

import Foundation
import MarkdownCore

extension WorkspaceStore {
    // MARK: - 独立外部单文件接入（从「文件」App 用斟酌打开单个文稿）

    /// 系统交来的单个文稿（`onOpenURL`）：已在某个工作区里的直接打开；系统转交的拷贝（别的 App「用斟酌打开」，放在
    /// `Documents/Inbox` 或临时目录）是导入，挪进「外部文稿」文件夹；其余的原件（从「文件」App 打开、沙盒里别的目录）是打开，
    /// 只登记引用（外部云盘单文件拒绝）。返回逻辑路径。
    func receiveIncomingFile(url: URL) async throws -> String {
        let access = SecurityScopedFileAccess(url)
        defer { withExtendedLifetime(access) {} }
        let logicalURL = ICloudPlaceholder.logicalURL(fromDiskURL: url)
        if let existing = existingLogicalPath(forFileURL: logicalURL) {
            return existing
        }
        let canonical = canonicalURL(logicalURL)
        // 若文件落在本地 Documents/、自家 iCloud 容器或任一已挂载工作区，先重扫再查，防止索引滞后时把工作区里的文件误抢进「外部文稿」
        let isInsideKnownWorkspace = Self.isSameOrDescendant(canonical, of: documentsDirectoryURL)
            || (iCloudDocumentsDirectoryURL.map { Self.isSameOrDescendant(canonical, of: $0) } ?? false)
            || workspaces.contains(where: { $0.rootURL.map { Self.isSameOrDescendant(canonical, of: $0) } == true })
        if isInsideKnownWorkspace {
            let isInInbox = inboxURL.map { Self.isSameOrDescendant(canonical, of: $0) } ?? false
            if !isInInbox {
                await rescanAllWorkspacesAsync()
                if let existing = existingLogicalPath(forFileURL: logicalURL) {
                    return existing
                }
            }
        }
        if isOwnICloudContainerURL(url), !isICloudContainerAvailable {
            throw ICloudDriveDisabledError.file
        }
        if isExternalICloudURL(url) {
            throw ExternalICloudNotAllowedError.file
        }
        // 只把系统转交的拷贝（`Documents/Inbox`、临时目录）挪进「外部文稿」（修复重构计划 2B，规则与单元测试在
        // `ExternalDocumentRules.isHandedOverCopy`）。沙盒里别的目录（`Library/Caches` 等）和落在用户 Documents/ 下
        // 但未被文件树索引的文件（如 .gitignore、.git/config、包内文件）原地打开，不挪走，免得破坏原目录结构。
        let temporaryURL = canonicalURL(URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory))
        if ExternalDocumentRules.isHandedOverCopy(
            filePath: canonicalURL(url).path,
            inboxPath: inboxURL.map { canonicalURL($0).path },
            temporaryPath: temporaryURL.path,
            isInsideKnownWorkspace: isInsideKnownWorkspace
        ) {
            return try await adoptHandedOverCopy(at: url)
        }
        return try await registerExternalSingleFile(url: url)
    }

    /// 已经在某个工作区里（不算原地打开的外部文稿引用）的文件的逻辑路径（供外部移动/改名映射复用）。
    func existingLogicalPath(forFileURL url: URL) -> String? {
        let standardized = url.standardizedFileURL.path
        if let hit = urlByLogicalPath.first(where: {
            !isStandaloneFile(at: $0.key) && $0.value.standardizedFileURL.path == standardized
        }) {
            return hit.key
        }
        // 路径写法不同（`/private/var` 与 `/var`、符号链接）时再逐个解析比较；入参规范路径与文件标识提到循环外只查一次
        let target = canonicalURL(url).path
        let targetID = Self.freshFileResourceIdentifier(for: url)
        return urlByLogicalPath.first(where: {
            guard !isStandaloneFile(at: $0.key), isFile($0.key) else { return false }
            if canonicalURL($0.value).path == target { return true }
            if let targetID, let entryID = Self.freshFileResourceIdentifier(for: $0.value) {
                return entryID.isEqual(targetID)
            }
            return false
        })?.key
    }

    /// 「外部文稿」下已经用掉的名字：真文件夹里的项目加上原地打开的引用。
    private func takenExternalDocumentNames() -> Set<String> {
        var taken = Set(
            standaloneBookmarks.keys
                .filter { WorkspacePath.parent(of: $0) == Self.standaloneWorkspaceName }
                .map(WorkspacePath.name)
        )
        let onDisk = (try? FileManager.default.contentsOfDirectory(atPath: externalDocumentsFolderURL.path)) ?? []
        taken.formUnion(onDisk)
        return taken
    }

    /// 别的 App 交来的拷贝挪进「外部文稿」文件夹（挪不走就拷一份），返回逻辑路径。
    private func adoptHandedOverCopy(at url: URL) async throws -> String {
        let name = try moveCopyIntoExternalDocumentsFolder(url)
        await rescanAllWorkspacesAsync()
        return "\(Self.standaloneWorkspaceName)/\(name)"
    }

    private func moveCopyIntoExternalDocumentsFolder(_ url: URL) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: externalDocumentsFolderURL, withIntermediateDirectories: true)
        let name = ExternalDocumentRules.uniqueName(for: url.lastPathComponent, taken: takenExternalDocumentNames())
        let destination = externalDocumentsFolderURL.appending(path: name)
        do {
            try Self.coordinatedMoveItemSync(from: url, to: destination)
        } catch {
            try Self.coordinatedCopyItemSync(from: url, to: destination)
            try? fm.removeItem(at: url)
        }
        removeInboxIfEmpty()
        return name
    }

    /// 只接管磁盘上确实叫 Inbox 的系统目录。旧版本可能创建过大小写不同的用户目录。
    private var inboxURL: URL? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let items = try? FileManager.default.contentsOfDirectory(
            at: documentsDirectoryURL, includingPropertiesForKeys: Array(keys)
        )
        guard let inbox = items?.first(where: { $0.lastPathComponent == "Inbox" }),
              let values = try? inbox.resourceValues(forKeys: keys),
              values.isDirectory == true, values.isSymbolicLink != true else { return nil }
        return inbox
    }

    /// 拷贝挪走后留下的空 Inbox 文件夹删掉，免得「文件」App 里多一个空文件夹（系统下次交来文件时会重建）。
    private func removeInboxIfEmpty() {
        let fm = FileManager.default
        guard let inboxURL, let rest = try? fm.contentsOfDirectory(atPath: inboxURL.path), rest.isEmpty else { return }
        try? fm.removeItem(at: inboxURL)
    }

    /// 上次没来得及处理的拷贝（App 收到文件后被关掉）：启动时一并挪进「外部文稿」，`Documents/Inbox` 不再作为文件夹出现。
    /// 只挪磁盘上的文件，不改存储的状态；由 `init` 在第一次扫描之前调用。
    func adoptLeftoverInboxCopies() {
        guard let inboxURL else { return }
        let items = (try? FileManager.default.contentsOfDirectory(
            at: inboxURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        for item in items {
            _ = try? moveCopyIntoExternalDocumentsFolder(item)
        }
        removeInboxIfEmpty()
    }

    /// 原地打开一个外部文稿（「文件」App 里的原件、文件面板「打开文件…」）：只登记引用，列在「外部文稿」下；
    /// 位于专属 iCloud 容器外的外部云盘单文件一律拒绝。
    func registerExternalSingleFile(url: URL) async throws -> String {
        let access = SecurityScopedFileAccess(url)
        defer { withExtendedLifetime(access) {} }
        let logicalURL = ICloudPlaceholder.logicalURL(fromDiskURL: url)
        let canonical = canonicalURL(logicalURL)
        let canonicalPath = canonical.path
        if let existing = existingLogicalPath(forFileURL: logicalURL) {
            return existing
        }
        let isInsideKnownWorkspace = Self.isSameOrDescendant(canonical, of: documentsDirectoryURL)
            || (iCloudDocumentsDirectoryURL.map { Self.isSameOrDescendant(canonical, of: $0) } ?? false)
            || workspaces.contains(where: { $0.rootURL.map { Self.isSameOrDescendant(canonical, of: $0) } == true })
        if isInsideKnownWorkspace {
            await rescanAllWorkspacesAsync()
            if let existing = existingLogicalPath(forFileURL: logicalURL) {
                return existing
            }
        }
        if isOwnICloudContainerURL(url), !isICloudContainerAvailable {
            throw ICloudDriveDisabledError.file
        }
        if isExternalICloudURL(url) {
            throw ExternalICloudNotAllowedError.file
        }
        let knownPath = standaloneBookmarks.first(where: {
            $0.value.lastKnownPath == canonicalPath
                || standaloneFileURLs[$0.key].map { Self.sameFile($0, logicalURL) } == true
        })?.key
        let name = ExternalDocumentRules.uniqueName(for: logicalURL.lastPathComponent, taken: takenExternalDocumentNames())
        let candidate = knownPath ?? "\(Self.standaloneWorkspaceName)/\(name)"
        registerStandaloneFile(
            at: candidate,
            url: logicalURL,
            lastKnownPath: canonicalPath,
            bookmarkData: (try? url.bookmarkData(options: .minimalBookmark)) ?? standaloneBookmarks[candidate]?.bookmarkData
        )
        await rescanAllWorkspacesAsync()
        return candidate
    }

    func isStandaloneFile(at path: String) -> Bool {
        standaloneBookmarks[path] != nil
    }

    func standaloneFileNeedsReauth(at path: String) -> Bool {
        if unavailableStandaloneFiles.contains(path) { return true }
        if standaloneBookmarks[path] != nil && !isFile(path) { return true }
        // 兼容旧版未迁移的 `外部文稿/...` 标签路径；已导入到 `Documents/外部文稿/` 后在外部被删的普通拷贝不算失效书签
        let parent = WorkspacePath.parent(of: path)
        return parent == Self.standaloneFolderName && !isFile(path)
    }

    /// 原地打开的独立外部文稿在外部（「文件」App 等）被移动或改名时，同步迁移其 URL、书签与逻辑路径。
    func migrateStandaloneExternalMove(from oldPath: String, to newURL: URL) async -> String? {
        guard let oldRecord = standaloneBookmarks[oldPath] else { return nil }

        // 旧的那一条到最后和新的一起换（`registerStandaloneFile(…replacing:)`），起名字时先不算它
        var taken = takenExternalDocumentNames()
        taken.remove(WorkspacePath.name(of: oldPath))
        let nextFileName = ExternalDocumentRules.uniqueName(for: newURL.lastPathComponent, taken: taken)
        let newPath = "\(Self.standaloneWorkspaceName)/\(nextFileName)"

        // 优先重解析旧书签以保留安全作用域权限（iOS 书签跟踪 inode/文件标识），否则退回传入的新 URL
        var resolvedURL = newURL
        if let oldData = oldRecord.bookmarkData {
            var isStale = false
            if let restored = try? URL(
                resolvingBookmarkData: oldData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ), Self.sameFile(restored, newURL) {
                resolvedURL = restored
            }
        }
        let access = SecurityScopedFileAccess(resolvedURL)
        defer { withExtendedLifetime(access) {} }
        let renewedBookmark = (try? resolvedURL.bookmarkData(options: .minimalBookmark)) ?? oldRecord.bookmarkData
        registerStandaloneFile(
            at: newPath,
            url: resolvedURL,
            lastKnownPath: canonicalURL(resolvedURL).path,
            bookmarkData: renewedBookmark,
            replacing: oldPath
        )
        await rescanAllWorkspacesAsync()
        return newPath
    }
}
