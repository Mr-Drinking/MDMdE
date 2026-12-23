// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Darwin
import Foundation
import MarkdownCore

struct PendingIncomingCopy {
    let sourceKey: String
    let sourceIdentity: ImportDiskIdentity?
    let inbox: InboxDelivery?
    let target: ImportDestinationSnapshot
    let diskItem: ImportedDiskItem

    func asReused() -> PendingIncomingCopy {
        PendingIncomingCopy(
            sourceKey: sourceKey,
            sourceIdentity: sourceIdentity,
            inbox: inbox,
            target: target,
            diskItem: ImportedDiskItem(
                url: diskItem.url,
                identity: diskItem.identity,
                sourceCloud: diskItem.sourceCloud,
                reused: true
            )
        )
    }
}

enum PreparedIncomingFile {
    case inPlace(path: String, cloud: ICloudImportPermit?)
    case copy(PendingIncomingCopy)
}

enum IncomingFileReady {
    case inPlace(String)
    case imported(String)
    case reused(String)

    var path: String {
        switch self {
        case .inPlace(let path), .imported(let path), .reused(let path): path
        }
    }
}

private struct InboxCopyMarker: Codable {
    let source: ImportDiskIdentity
    let digest: Data
    let copiedName: String
}

extension WorkspaceStore {
    /// 新建与自动导入共用落点，不会因导入而创建默认文件夹。还不知道 iCloud 里有什么的时候落本地。
    func toolbarDestination(for location: DefaultCreateLocation) -> CreateItemDestination {
        FileTreeCreateRules.toolbarDestination(
            defaultLocation: location,
            hasLocalDefaultWorkspace: hasDefaultWorkspace,
            hasICloudDefaultWorkspace: hasICloudDefaultWorkspace,
            isICloudAvailable: acceptsNewICloudItems,
            defaultWorkspaceName: Self.defaultWorkspaceName
        )
    }

    /// 收件箱的正文核对在后台完成，最后一次检查与打开在主线程连续执行。
    @discardableResult
    func receiveIncomingFile(
        url: URL, defaultLocation: DefaultCreateLocation = .local, inbox: InboxDelivery? = nil,
        fromPicker: Bool = false, pickerTarget: ImportDestinationSnapshot? = nil, onReady: (IncomingFileReady) -> Void = { _ in }
    ) async throws -> String {
        let prepared = try await prepareIncomingFile(
            url: url, defaultLocation: defaultLocation, inbox: inbox, fromPicker: fromPicker, pickerTarget: pickerTarget
        )
        return try await completeIncomingFile(prepared, onReady: onReady).path
    }

    func prepareIncomingFile(
        url: URL, defaultLocation: DefaultCreateLocation = .local, inbox: InboxDelivery? = nil,
        fromPicker: Bool = false, pickerTarget: ImportDestinationSnapshot? = nil
    ) async throws -> PreparedIncomingFile {
        let access = SecurityScopedFileAccess(url)
        defer { withExtendedLifetime(access) {} }
        let ownCloud = isOwnICloudContainerURL(url)
        if ownCloud && !isICloudContainerAvailable { throw ICloudDriveDisabledError.file }
        let sourceCloud = ownCloud ? try iCloudImportPermit() : nil
        let startingCloudGeneration = pickerTarget == nil && defaultLocation == .iCloud && acceptsNewICloudItems
            ? iCloudImportFence.generation : nil
        let sourceKey = Self.incomingPathKey(url)
        var delivery = inbox
        if delivery == nil && isInboxItem(url) {
            delivery = try await Self.readInboxDelivery(at: url)
        }
        // 它可能已经在哪个工作区里。只等它可能在的那几份：别的文件夹正卡着，不能挡住打开这一篇
        await rescan(touching: await indexParts(containing: url))
        guard delivery?.isCurrent != false else { throw FileImportIssue.inboxReplaced }
        guard sourceCloud?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
        let logicalURL = ICloudPlaceholder.logicalURL(fromDiskURL: url)
        if delivery == nil, let path = existingLogicalPath(forFileURL: logicalURL, incoming: true) {
            if sourceCloud == nil && WorkspacePath.isICloudContainerPath(path) {
                return .inPlace(path: path, cloud: try iCloudImportPermit())
            }
            return .inPlace(path: path, cloud: sourceCloud)
        }

        if let generation = startingCloudGeneration, !canUseICloudImportGeneration(generation) {
            throw FileImportIssue.iCloudUnavailable
        }
        // 选择器发起时定下的云端落点：换号或冻结以后不再拷进去。已在工作区里的文稿上面已经原地打开。
        if let cloud = pickerTarget?.cloud, !cloud.isCurrent || !canUseICloudImportGeneration(cloud.generation) {
            throw FileImportIssue.iCloudUnavailable
        }
        let destination = pickerTarget?.destination ?? toolbarDestination(for: defaultLocation)
        let sourceIdentity = delivery?.identity ?? ImportDiskIdentity(at: url)
        if let pending = pendingIncomingCopies[sourceKey] {
            // 同一交付的回调可复用已复制的结果。选择器主动重试、来源改写或换了目标时重新导入。
            if let delivery, delivery == pending.inbox { return .copy(pending) }
            if delivery == nil, pending.inbox == nil, !fromPicker,
               let sourceIdentity, sourceIdentity == pending.sourceIdentity,
               pending.target.destination == destination, pending.target.cloud?.isCurrent != false,
               pending.diskItem.sourceCloud?.isCurrent != false {
                return .copy(pending.asReused())
            }
            pendingIncomingCopies.removeValue(forKey: sourceKey)
        }
        // 冷启动时不盲目重做上次已落盘但尚未确认打开的同一份 Inbox 交付。
        if let delivery, let marker = inboxCopyMarkers[delivery.name],
           marker.source == delivery.identity, marker.digest == delivery.digest {
            throw FileImportIssue.copiedButNotOpened(marker.copiedName)
        }
        let target = try pickerTarget ?? importDestinationSnapshot(destination)
        // 直接复制符号链接会使稿件仍指向原件。对未索引的文件链接只取所指向的普通文件。
        let source: URL
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            source = url.resolvingSymlinksInPath()
            guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw CocoaError(.fileReadUnknown)
            }
        } else {
            source = url
        }
        let copy = try await copyItemForImport(
            from: source, sourceCloud: sourceCloud, into: target, inbox: delivery, allowReuseExisting: !fromPicker
        )
        let pending = PendingIncomingCopy(
            sourceKey: sourceKey, sourceIdentity: sourceIdentity, inbox: delivery, target: target, diskItem: copy
        )
        pendingIncomingCopies[sourceKey] = pending
        // 复用时没有写入任何文件，重启后重新核对即可，不记成「已复制未确认」。
        if let delivery, !copy.reused {
            var markers = inboxCopyMarkers
            markers[delivery.name] = InboxCopyMarker(
                source: delivery.identity, digest: delivery.digest, copiedName: copy.url.lastPathComponent
            )
            inboxCopyMarkers = markers
        }
        await rescan(touching: [indexPart(of: destination)])
        return .copy(pending)
    }

    func completeIncomingFile(
        _ prepared: PreparedIncomingFile, onReady: (IncomingFileReady) -> Void = { _ in }
    ) async throws -> IncomingFileReady {
        let ready: IncomingFileReady
        switch prepared {
        case .inPlace(let path, let cloud):
            guard cloud?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
            guard isFile(path) else { throw CocoaError(.fileNoSuchFile) }
            ready = .inPlace(path)
        case .copy(let pending):
            let item = pending.diskItem
            let unconfirmed = item.reused
                ? FileImportIssue.reusedButNotOpened(item.url.lastPathComponent)
                : FileImportIssue.copiedButNotOpened(item.url.lastPathComponent)
            guard let path = verifiedImportedPath(item, in: pending.target), isFile(path) else { throw unconfirmed }
            if let delivery = pending.inbox {
                guard await Self.verifyInboxCopy(item, from: delivery, in: pending.target),
                      verifiedImportedPath(item, in: pending.target) == path, isFile(path)
                else { throw unconfirmed }
                if !delivery.isCurrent {
                    var markers = inboxCopyMarkers
                    if markers[delivery.name]?.source == delivery.identity, markers[delivery.name]?.digest == delivery.digest {
                        markers.removeValue(forKey: delivery.name)
                        inboxCopyMarkers = markers
                    }
                    removeInboxIfEmpty()
                }
            }
            // 不擦掉同路径上另一笔并发导入刚记下的副本。
            if pending.inbox?.isCurrent != true,
               let current = pendingIncomingCopies[pending.sourceKey],
               current.diskItem.url == pending.diskItem.url, current.diskItem.identity == pending.diskItem.identity
            {
                pendingIncomingCopies.removeValue(forKey: pending.sourceKey)
            }
            ready = item.reused ? .reused(path) : .imported(path)
        }
        onReady(ready)
        return ready
    }

    /// 已在工作区索引中的文件，系统打开与文稿外部移动都用这个查询。
    func existingLogicalPath(forFileURL url: URL, incoming: Bool = false) -> String? {
        let standardized = Self.incomingPathKey(url)
        if let hit = urlByLogicalPath.first(where: {
            isFile($0.key) && Self.incomingPathKey($0.value) == standardized
        }) {
            return hit.key
        }
        let canonical = canonicalURL(url)
        // 直接点选索引中的地址仍照常打开。只有通过别名或文件标识反查时，才限制实际源须在工作区内。
        if incoming {
            let roots = [documentsDirectoryURL] + workspaces.compactMap(\.rootURL)
                + [iCloudDocumentsDirectoryURL].compactMap { $0 }
            guard roots.contains(where: { Self.isSameOrDescendant(canonical, of: $0) }) else { return nil }
        }
        let target = ICloudSyncService.normalizedPathKey(for: canonical)
        let targetID = Self.freshFileResourceIdentifier(for: url)
        return urlByLogicalPath.first(where: {
            guard isFile($0.key) else { return false }
            if ICloudSyncService.normalizedPathKey(for: $0.value) == target { return true }
            if let targetID, let entryID = Self.freshFileResourceIdentifier(for: $0.value) {
                return entryID.isEqual(targetID)
            }
            return false
        })?.key
    }

    static func incomingPathKey(_ url: URL) -> String {
        ICloudWorkspaceRules.normalizeFilePath(url.standardizedFileURL.path)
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

    func isInboxItem(_ url: URL) -> Bool {
        inboxURL.map { Self.sameFile(url.deletingLastPathComponent(), $0) } == true
    }

    private static let inboxCopyMarkersKey = "mdmde_unconfirmedInboxCopies_v1"

    /// 按收件箱里的文件名记。旧版按绝对地址记，读出来也只取文件名。
    private var inboxCopyMarkers: [String: InboxCopyMarker] {
        get {
            guard let data = defaults.data(forKey: Self.inboxCopyMarkersKey),
                  let saved = try? JSONDecoder().decode([String: InboxCopyMarker].self, from: data) else { return [:] }
            return Dictionary(saved.map { (($0.key as NSString).lastPathComponent, $0.value) }) { first, _ in first }
        }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: Self.inboxCopyMarkersKey)
            } else if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Self.inboxCopyMarkersKey)
            }
        }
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
        guard let items = try? FileManager.default.contentsOfDirectory(at: inboxURL, includingPropertiesForKeys: Array(keys))
        else { return [] }
        if items.isEmpty { removeInboxIfEmpty() }
        let deliveries = items.filter { url in
            let values = try? url.resourceValues(forKeys: keys)
            return values?.isRegularFile == true && values?.isSymbolicLink != true
        }
        let namesOnDisk = Set(items.map(\.lastPathComponent))
        let markers = inboxCopyMarkers
        let kept = markers.filter { namesOnDisk.contains($0.key) }
        if kept.count != markers.count { inboxCopyMarkers = kept }
        return deliveries
    }
}
