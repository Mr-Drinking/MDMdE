// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Darwin
import Foundation
import MarkdownCore

extension WorkspaceStore {
    /// 新建与自动导入共用落点，不会因导入而创建默认文件夹。
    func toolbarDestination(for location: DefaultCreateLocation) -> CreateItemDestination {
        FileTreeCreateRules.toolbarDestination(
            defaultLocation: location,
            hasLocalDefaultWorkspace: hasDefaultWorkspace,
            hasICloudDefaultWorkspace: hasICloudDefaultWorkspace,
            isICloudAvailable: isICloudContainerAvailable,
            defaultWorkspaceName: Self.defaultWorkspaceName
        )
    }

    /// 文件面板和系统交来的单个文件走同一入口。保留选择器的授权直到下载、拷贝完成。
    func receiveIncomingFile(url: URL, defaultLocation: DefaultCreateLocation = .local) async throws -> String {
        let access = SecurityScopedFileAccess(url)
        defer { withExtendedLifetime(access) {} }
        let ownCloud = isOwnICloudContainerURL(url)
        await rescanAllWorkspacesAsync()
        if ownCloud && !isICloudContainerAvailable {
            throw ICloudDriveDisabledError.file
        }
        let logicalURL = ICloudPlaceholder.logicalURL(fromDiskURL: url)
        if let existing = existingLogicalPath(forFileURL: logicalURL) { return existing }
        let destination = toolbarDestination(for: defaultLocation)
        // 只有系统 Inbox 的直属拷贝在成功导入后才清理。临时目录、缓存等来源一律保留原件。
        let isInboxCopy = inboxURL.map { Self.sameFile(url.deletingLastPathComponent(), $0) } == true
        let inboxID = isInboxCopy ? Self.freshFileResourceIdentifier(for: url) : nil
        // 直接复制符号链接会让导入的稿件仍指向原件。只取它指向的普通文件，不通过链接导入目录。
        let source: URL
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            source = url.resolvingSymlinksInPath()
            guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw CocoaError(.fileReadUnknown)
            }
        } else {
            source = url
        }
        guard let path = try await importItems(from: [source], into: destination).first, isFile(path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        // 等待下载、拷贝和重扫期间可能又收到了同名文件，只清理刚刚导入的那一份。
        if let inboxID, let current = Self.freshFileResourceIdentifier(for: url), inboxID.isEqual(current) {
            try? FileManager.default.removeItem(at: url)
            removeInboxIfEmpty()
        }
        return path
    }

    /// 已在工作区索引中的文件，系统打开与文稿外部移动都用这个查询。
    func existingLogicalPath(forFileURL url: URL) -> String? {
        let standardized = url.standardizedFileURL.path
        if let hit = urlByLogicalPath.first(where: {
            isFile($0.key) && $0.value.standardizedFileURL.path == standardized
        }) {
            return hit.key
        }
        // 路径写法不同（`/private/var` 与 `/var`、符号链接）时再逐个解析比较；入参规范路径与文件标识提到循环外只查一次
        let target = canonicalURL(url).path
        let targetID = Self.freshFileResourceIdentifier(for: url)
        return urlByLogicalPath.first(where: {
            guard isFile($0.key) else { return false }
            if canonicalURL($0.value).path == target { return true }
            if let targetID, let entryID = Self.freshFileResourceIdentifier(for: $0.value) {
                return entryID.isEqual(targetID)
            }
            return false
        })?.key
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

    /// 启动接管已经清理了收件箱，迟到的系统回调不用再导入。新交来的同名文件仍然处理。
    func isConsumedInboxCopy(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent()
        guard parent.lastPathComponent == "Inbox" else { return false }
        let inbox = documentsDirectoryURL.appending(path: "Inbox", directoryHint: .isDirectory)
        return ICloudWorkspaceRules.normalizeFilePath(parent.standardizedFileURL.path)
            == ICloudWorkspaceRules.normalizeFilePath(inbox.standardizedFileURL.path)
            && !FileManager.default.fileExists(atPath: url.path)
    }

    /// 只删除空目录。若另一份拷贝恰好在此时到达，rmdir 会保留整个目录。
    private func removeInboxIfEmpty() {
        guard let inboxURL else { return }
        inboxURL.withUnsafeFileSystemRepresentation { path in
            if let path { _ = rmdir(path) }
        }
    }

    /// 冷启动时由主窗口接手，等默认位置的偏好和云盘状态就绪后逐篇导入、打开。
    func leftoverInboxCopies() -> [URL] {
        guard let inboxURL else { return [] }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        let items = (try? FileManager.default.contentsOfDirectory(
            at: inboxURL, includingPropertiesForKeys: Array(keys)
        )) ?? []
        if items.isEmpty { removeInboxIfEmpty() }
        return items.filter {
            let values = try? $0.resourceValues(forKeys: keys)
            return values?.isRegularFile == true && values?.isSymbolicLink != true
        }
    }
}
