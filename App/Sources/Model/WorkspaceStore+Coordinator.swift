// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WorkspaceStore 里不碰存储状态的磁盘辅助（从 WorkspaceStore.swift 拆出，修复重构计划 3D）：
//   · 两个地址是不是同一个文件、在不在某个目录底下，目录里有没有重名的（不区分大小写，认得 iCloud 占位符）；
//   · NSFileCoordinator 的底层封装：协调着新建、改名、移动、拷贝、永久删除；
//   · 起一个目录里还没有的名字。
// 除了 `canonicalURL` 都是静态函数，只看传进来的地址和磁盘，哪个文件都可以直接用。

import CryptoKit
import Darwin
import Foundation
import MarkdownCore

extension WorkspaceStore {
    // MARK: - 地址与目录的比较

    func canonicalURL(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    /// 读取磁盘最新的底层文件标识（先清 URL 缓存，防止原子写更换 inode 后命中陈旧值）。
    nonisolated static func freshFileResourceIdentifier(for url: URL) -> NSObject? {
        (try? ICloudSyncService.freshURL(url).resourceValues(forKeys: [.fileResourceIdentifierKey]))?
            .fileResourceIdentifier as? NSObject
    }

    /// 查询某地址所在卷是否区分文件名大小写。iCloud 与第三方 File Provider 返回值须在真机核验（未验证）。
    nonisolated static func volumeSupportsCaseSensitiveNames(at url: URL) -> Bool? {
        let target = FileManager.default.fileExists(atPath: url.path) ? url : url.deletingLastPathComponent()
        return (try? ICloudSyncService.freshURL(target).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames
    }

    /// 跨大小写敏感/不敏感卷与符号链接判断两个地址是否指向同一个底层文件或目录。
    nonisolated static func sameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        let lhsID = freshFileResourceIdentifier(for: lhs)
        let rhsID = freshFileResourceIdentifier(for: rhs)
        if let lhsID, let rhsID {
            return lhsID.isEqual(rhsID)
        }
        let lhsNorm = ICloudWorkspaceRules.normalizeFilePath(lhs.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false))
        let rhsNorm = ICloudWorkspaceRules.normalizeFilePath(rhs.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false))
        return lhsNorm == rhsNorm
    }

    /// 判断 `candidate` 是否就是 `ancestor` 或位于其子树内（不依赖路径字符串大小写）。
    nonisolated static func isSameOrDescendant(_ candidate: URL, of ancestor: URL) -> Bool {
        let resolvedAncestor = ancestor.resolvingSymlinksInPath().standardizedFileURL
        var current = candidate.resolvingSymlinksInPath().standardizedFileURL
        while true {
            if sameFile(current, resolvedAncestor) { return true }
            if current.path == "/" || current.path.isEmpty { return false }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { return false }
            current = parent
        }
    }

    nonisolated static func directoryEntryNames(at directory: URL) -> [String]? {
        let fm = FileManager.default
        if let names = try? fm.contentsOfDirectory(atPath: directory.path) {
            return names
        }
        var coordError: NSError?
        var names: [String]?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: [], error: &coordError) { coordinated in
            names = try? fm.contentsOfDirectory(atPath: coordinated.path)
        }
        return names
    }

    /// 查找 `directory` 内与 `name` 冲突（精确优先，其次不区分大小写）的磁盘真实条目名（含 iCloud 未下载占位符还原名）；无冲突返回 nil。
    nonisolated static func conflictingEntryName(
        in directory: URL,
        matching name: String,
        excludingExact excludedName: String? = nil
    ) -> String? {
        if let rawEntries = directoryEntryNames(at: directory) {
            var logicalEntries: [String] = []
            logicalEntries.reserveCapacity(rawEntries.count)
            for entry in rawEntries {
                if let realName = ICloudPlaceholder.realFileName(fromPlaceholderName: entry) {
                    logicalEntries.append(realName)
                } else {
                    logicalEntries.append(entry)
                }
            }
            return FileNameCollisionRules.conflictingName(for: name, in: logicalEntries, excludingExact: excludedName)
        }
        let candidate = directory.appending(path: name)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return nil }
        if let excludedName, sameFile(candidate, directory.appending(path: excludedName)) {
            return nil
        }
        return (try? candidate.resourceValues(forKeys: [.nameKey]))?.name ?? name
    }

    /// 查找 `directory` 下名字匹配（精确优先，其次不区分大小写）的真实子目录名（排除文件与文件包）。
    nonisolated static func existingSubdirectoryName(in directory: URL, matching preferredName: String) -> String? {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        var items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )
        if items == nil {
            var coordError: NSError?
            NSFileCoordinator().coordinate(readingItemAt: directory, options: [], error: &coordError) { coordinated in
                items = try? fm.contentsOfDirectory(
                    at: coordinated,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles]
                )
            }
        }
        guard let items else { return nil }
        let directoryNames = items.compactMap { item -> String? in
            let values = try? item.resourceValues(forKeys: Set(keys))
            guard values?.isDirectory == true, values?.isPackage != true else { return nil }
            return item.lastPathComponent
        }
        return FileNameCollisionRules.conflictingName(for: preferredName, in: directoryNames)
    }

    /// 逐段核对相对路径各段是否与磁盘上的真实文件名大小写完全一致（在不区分大小写卷上也能对齐 GitHub 与真机 APFS）。
    /// `allowICloudPlaceholder` 为 true 时，末段允许匹配精确大小写的 `.文件名.icloud` 占位符。
    nonisolated static func hasExactCasePath(
        relativeComponents: [String],
        under root: URL,
        allowICloudPlaceholder: Bool = false
    ) -> Bool {
        var current = root
        for (index, component) in relativeComponents.enumerated() {
            let next = current.appending(path: component)
            if let actualName = (try? next.resourceValues(forKeys: [.nameKey]))?.name,
               actualName == component
            {
                current = next
                continue
            }
            if allowICloudPlaceholder, index == relativeComponents.count - 1 {
                let placeholderName = ICloudPlaceholder.placeholderName(forRealFileName: component)
                let placeholderURL = current.appending(path: placeholderName)
                if let actualName = (try? placeholderURL.resourceValues(forKeys: [.nameKey]))?.name,
                   actualName == placeholderName
                {
                    return true
                }
            }
            return false
        }
        return true
    }

    nonisolated static func listTopLevelItems(at directory: URL, keys: [URLResourceKey]) -> [URL] {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: []) {
            return items
        }
        var coordError: NSError?
        var items: [URL]?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: [], error: &coordError) { coordinated in
            items = try? fm.contentsOfDirectory(at: coordinated, includingPropertiesForKeys: keys, options: [])
        }
        return items ?? []
    }

    /// 这个目录本身是不是 Git 仓库（里面直接有 `.git`）。合成工作区列表和外部文件夹的挂载表都用它。
    nonisolated static func hasGitDirectory(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appending(path: ".git").path)
    }

    /// 递归检查目录本身或其子目录内是否包含 `.git`（用于拦截将含 Git 仓库的目录移入或拷入 iCloud 工作区）。
    nonisolated static func containsGitDirectory(at url: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return false }
        if fm.fileExists(atPath: url.appending(path: ".git").path) { return true }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]
        ) else { return false }
        for case let item as URL in enumerator {
            if item.lastPathComponent == ".git" { return true }
            let values = try? item.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                enumerator.skipDescendants()
            }
        }
        return false
    }

    // MARK: - NSFileCoordinator 底层封装（异步操作在后台协作队列执行，避免主线程与 iCloud / FileProvider 死锁）

    /// 供已持有 NSFileCoordinator 锁的块内使用：只调用非协调 `contentsOfDirectory(atPath:)` 避免递归死锁。
    nonisolated static func uncoordinatedConflictingEntryName(
        in directory: URL,
        matching name: String,
        excludingExact excludedName: String? = nil
    ) -> String? {
        guard let rawEntries = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return nil
        }
        var logicalEntries: [String] = []
        logicalEntries.reserveCapacity(rawEntries.count)
        for entry in rawEntries {
            if let realName = ICloudPlaceholder.realFileName(fromPlaceholderName: entry) {
                logicalEntries.append(realName)
            } else {
                logicalEntries.append(entry)
            }
        }
        return FileNameCollisionRules.conflictingName(for: name, in: logicalEntries, excludingExact: excludedName)
    }

    @concurrent
    static func coordinatedCreateFile(
        _ data: Data,
        to url: URL,
        isCurrent: @Sendable () -> Bool = { true }
    ) async throws {
        guard isCurrent() else { throw CancellationError() }
        let parentURL = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        guard conflictingEntryName(in: parentURL, matching: name) == nil,
              !FileManager.default.fileExists(atPath: url.path)
        else { throw CocoaError(.fileWriteFileExists) }
        var coordError: NSError?
        var writeError: Error?
        // 协调父目录而非目标文件自身，严格序列化跨进程不同大小写的并发创建
        NSFileCoordinator().coordinate(writingItemAt: parentURL, options: .forMerging, error: &coordError) { coordinatedParent in
            guard isCurrent() else {
                writeError = CancellationError()
                return
            }
            if uncoordinatedConflictingEntryName(in: coordinatedParent, matching: name) != nil {
                writeError = CocoaError(.fileWriteFileExists)
                return
            }
            do {
                try data.write(to: coordinatedParent.appending(path: name), options: .withoutOverwriting)
            } catch {
                writeError = error
            }
        }
        if let err = writeError ?? coordError { throw err }
    }

    /// 重命名：优先原地移动；若外接盘或第三方提供器拒绝仅改大小写的原地移动（Cocoa / POSIX / FileProvider 冲突错），经临时名两步改名并失败回滚。
    @concurrent
    static func coordinatedRenameItem(
        from srcURL: URL,
        to dstURL: URL,
        isCurrent: @Sendable () -> Bool = { true }
    ) async throws {
        guard isCurrent() else { throw CancellationError() }
        let isCaseOnly = FileNameCollisionRules.isCaseOnlyChange(
            from: srcURL.lastPathComponent,
            to: dstURL.lastPathComponent
        )
        do {
            try coordinatedMoveItemSync(from: srcURL, to: dstURL, isCaseOnlyRename: isCaseOnly, isCurrent: isCurrent)
        } catch {
            guard isCurrent() else { throw CancellationError() }
            let srcName = srcURL.lastPathComponent
            let dstName = dstURL.lastPathComponent
            let parent = srcURL.deletingLastPathComponent()
            guard isCaseOnly,
                  isCaseOnlyRenameCollisionError(error),
                  conflictingEntryName(in: parent, matching: dstName, excludingExact: srcName) == nil
            else {
                throw error
            }
            // 使用短临时名避免超长中文文件名触及 255 字节 NAME_MAX 限制
            let tempName = uniqueFileName(
                in: parent,
                base: "mdmde-tmp-\(UUID().uuidString.prefix(8))",
                ext: ""
            )
            let tempURL = parent.appending(path: tempName)
            try coordinatedMoveItemSync(from: srcURL, to: tempURL, isCurrent: isCurrent)
            do {
                try coordinatedMoveItemSync(from: tempURL, to: dstURL, isCurrent: isCurrent)
            } catch {
                if isCurrent() {
                    try? coordinatedMoveItemSync(from: tempURL, to: srcURL, isCurrent: isCurrent)
                }
                throw error
            }
        }
    }

    nonisolated private static func isCaseOnlyRenameCollisionError(_ error: Error) -> Bool {
        if let cocoa = error as? CocoaError, cocoa.code == .fileWriteFileExists {
            return true
        }
        if let posix = error as? POSIXError, posix.code == .EEXIST {
            return true
        }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(EEXIST) {
            return true
        }
        // NSFileProviderError.filenameCollision == -1001，避免把配额满/权限错误误当成大小写冲突
        if ns.domain == "NSFileProviderErrorDomain" && ns.code == -1001 {
            return true
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            return isCaseOnlyRenameCollisionError(underlying)
        }
        return false
    }

    @concurrent
    static func coordinatedMoveItem(
        from srcURL: URL,
        to dstURL: URL,
        isCurrent: @Sendable () -> Bool = { true }
    ) async throws {
        try coordinatedMoveItemSync(from: srcURL, to: dstURL, isCurrent: isCurrent)
    }

    nonisolated static func coordinatedMoveItemSync(
        from srcURL: URL,
        to dstURL: URL,
        isCaseOnlyRename: Bool = false,
        isCurrent: @Sendable () -> Bool = { true }
    ) throws {
        guard isCurrent() else { throw CancellationError() }
        let access = SecurityScopedFileAccess(srcURL)
        defer { withExtendedLifetime(access) {} }
        let fm = FileManager.default
        let dstParent = dstURL.deletingLastPathComponent()
        let srcIsUbiquitous = fm.isUbiquitousItem(at: srcURL)
        let dstIsUbiquitous = fm.isUbiquitousItem(at: dstParent)
        // 跨本地 ↔ iCloud 移动优先使用 Apple 推荐的 setUbiquitous（内部自带文件协调，不得包在外层协调块内）
        if !srcIsUbiquitous, dstIsUbiquitous {
            guard isCurrent() else { throw CancellationError() }
            try fm.setUbiquitous(true, itemAt: srcURL, destinationURL: dstURL)
            return
        }
        if srcIsUbiquitous, !dstIsUbiquitous {
            guard isCurrent() else { throw CancellationError() }
            try fm.setUbiquitous(false, itemAt: srcURL, destinationURL: dstURL)
            return
        }
        var coordError: NSError?
        var moveError: Error?
        let coordinator = NSFileCoordinator()
        // 纯大小写改名不传 .forReplacing，避免在不区分大小写卷/提供器上向 NSFilePresenter 发出替换/删除信号
        let dstOptions: NSFileCoordinator.WritingOptions = isCaseOnlyRename ? .forMoving : .forReplacing
        coordinator.coordinate(
            writingItemAt: srcURL,
            options: .forMoving,
            writingItemAt: dstURL,
            options: dstOptions,
            error: &coordError
        ) { coordSrc, coordDst in
            guard isCurrent() else {
                moveError = CancellationError()
                return
            }
            do {
                try fm.moveItem(at: coordSrc, to: coordDst)
                coordinator.item(at: coordSrc, didMoveTo: coordDst)
            } catch {
                moveError = error
            }
        }
        if let err = moveError ?? coordError { throw err }
    }

    /// 文件树拷贝前已等会话保存完毕，读取来源时不要再同步请求保存。外部导入仍用默认协调选项。
    @concurrent
    static func copySavedItem(
        from source: URL,
        to destination: URL,
        isCurrent: @Sendable () -> Bool = { true }
    ) async throws {
        try coordinatedCopyItemSync(from: source, to: destination, readingOptions: .withoutChanges, isCurrent: isCurrent)
    }

    @concurrent
    static func coordinatedCopyItem(
        from srcURL: URL,
        to dstURL: URL,
        readingOptions: NSFileCoordinator.ReadingOptions = [],
        isCurrent: @Sendable () -> Bool = { true }
    ) async throws {
        try coordinatedCopyItemSync(from: srcURL, to: dstURL, readingOptions: readingOptions, isCurrent: isCurrent)
    }

    nonisolated static func coordinatedCopyItemSync(
        from srcURL: URL,
        to dstURL: URL,
        readingOptions: NSFileCoordinator.ReadingOptions = [],
        isCurrent: @Sendable () -> Bool = { true }
    ) throws {
        guard isCurrent() else { throw CancellationError() }
        let access = SecurityScopedFileAccess(srcURL)
        defer { withExtendedLifetime(access) {} }
        var coordError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(
            readingItemAt: srcURL,
            options: readingOptions,
            writingItemAt: dstURL,
            options: .forReplacing,
            error: &coordError
        ) { coordSrc, coordDst in
            guard isCurrent() else {
                copyError = CancellationError()
                return
            }
            do {
                try FileManager.default.copyItem(at: coordSrc, to: coordDst)
            } catch {
                copyError = error
            }
        }
        if let err = copyError ?? coordError { throw err }
    }

    /// 在目标目录的协调写入中取名并复制。只有明确撞名才有限重试，不覆盖、不因别的 I/O 错误重复复制。
    /// `allowReuseExisting` 为真时，若目标目录已有同名（或编号）且内容完全一致的普通文件，则直接复用不复制；
    /// `skippingReuseOf` 里的文件（有未保存更改的文稿）不参与复用。
    @concurrent
    static func coordinatedImportCopy(
        from source: URL, sourceCloud: ICloudImportPermit?, named preferredName: String, isDirectory: Bool,
        into target: ImportDestinationSnapshot, inbox: InboxDelivery?, allowReuseExisting: Bool = false,
        skippingReuseOf unsavedNames: Set<String> = []
    ) async throws -> ImportedDiskItem {
        guard sourceCloud?.isCurrent != false, target.permitsWrite(at: target.folder) else { throw FileImportIssue.destinationChanged }
        let access = SecurityScopedFileAccess(source)
        defer { withExtendedLifetime(access) {} }
        let fm = FileManager.default
        var coordinationError: NSError?
        var copyError: (any Error)?
        var copied: ImportedDiskItem?
        NSFileCoordinator().coordinate(
            readingItemAt: source, options: [],
            writingItemAt: target.folder, options: .forMerging, error: &coordinationError
        ) { coordinatedSource, coordinatedFolder in
            var rejectedNames = target.excludedNames
            for attempt in 0..<5 {
                do {
                    let names = try fm.contentsOfDirectory(atPath: coordinatedFolder.path)
                    // 等待下载、文件协调和目录列举期间，系统可能已换号或来了一份同名的新交付。
                    var verifiedInboxDigest: Data?
                    if let inbox {
                        let digest = try Self.importDigest(at: coordinatedSource)
                        guard inbox.isCurrent, ImportDiskIdentity(at: coordinatedSource) == inbox.identity,
                              digest == inbox.digest, inbox.isCurrent
                        else { throw FileImportIssue.inboxReplaced }
                        verifiedInboxDigest = digest
                    }
                    guard target.permitsWrite(at: coordinatedFolder), sourceCloud?.isCurrent != false,
                          target.cloud?.isCurrent != false
                    else { throw FileImportIssue.destinationChanged }
                    if attempt == 0, !isDirectory, allowReuseExisting,
                       let reused = try Self.findIdenticalExistingCopy(
                           for: coordinatedSource,
                           preferredName: preferredName,
                           in: coordinatedFolder,
                           existingNames: names,
                           excludedNames: target.excludedNames.union(unsavedNames),
                           sourceCloud: sourceCloud,
                           target: target,
                           inbox: inbox,
                           knownSourceDigest: verifiedInboxDigest
                       )
                    {
                        copied = reused
                        return
                    }
                    let taken = rejectedNames.union(names).union(names.compactMap { ICloudPlaceholder.realFileName(fromPlaceholderName: $0) })
                    let name = ExternalDocumentRules.uniqueName(for: preferredName, taken: taken, isDirectory: isDirectory)
                    let copy = coordinatedFolder.appending(path: name)
                    guard target.permitsWrite(at: coordinatedFolder), sourceCloud?.isCurrent != false,
                          target.cloud?.isCurrent != false, inbox?.isCurrent != false
                    else {
                        throw inbox?.isCurrent == false ? FileImportIssue.inboxReplaced : FileImportIssue.destinationChanged
                    }
                    do {
                        try fm.copyItem(at: coordinatedSource, to: copy)
                    } catch where !isDirectory && attempt < 4 && Self.isImportNameConflict(error) {
                        rejectedNames.insert(name)
                        continue
                    }
                    copied = ImportedDiskItem(url: copy, identity: ImportDiskIdentity(at: copy), sourceCloud: sourceCloud)
                    return
                } catch {
                    copyError = error
                    return
                }
            }
        }
        // 已落盘时不能让协调结束的错误变成「可以再复制一次」。
        if let copied { return copied }
        if let error = copyError ?? coordinationError { throw error }
        throw CocoaError(.fileWriteUnknown)
    }

    /// 在目标目录协调区内寻找与来源字节完全一致的现有副本；读不出、占位符或符号链接一律跳过，绝不删改。
    /// 任务被取消时照常抛出，不当成「没找到」再去复制。
    nonisolated private static func findIdenticalExistingCopy(
        for source: URL,
        preferredName: String,
        in folder: URL,
        existingNames: [String],
        excludedNames: Set<String>,
        sourceCloud: ICloudImportPermit?,
        target: ImportDestinationSnapshot,
        inbox: InboxDelivery?,
        knownSourceDigest: Data?
    ) throws -> ImportedDiskItem? {
        guard let sourceValues = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              sourceValues.isRegularFile == true, sourceValues.isSymbolicLink != true,
              let sourceIdentity = ImportDiskIdentity(at: source),
              let sourceSize = sourceIdentity.size
        else { return nil }
        let candidates = ExternalDocumentRules.matchingCopyCandidates(for: preferredName, in: existingNames).filter { name in
            guard ICloudPlaceholder.realFileName(fromPlaceholderName: name) == nil else { return false }
            return !FileNameCollisionRules.containsCaseInsensitively(name, in: excludedNames)
        }
        guard !candidates.isEmpty else { return nil }
        var cachedSourceDigest = knownSourceDigest
        for name in candidates {
            let candidate = folder.appending(path: name)
            let candidateIdentity: ImportDiskIdentity
            let candidateDigest: Data
            do {
                let values = try candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      !ICloudSyncService.diskAvailability(forLogicalURL: candidate).isMissingLocalContent,
                      let identity = ImportDiskIdentity(at: candidate),
                      identity.size == sourceSize
                else { continue }
                candidateDigest = try Self.importDigest(at: candidate)
                guard ImportDiskIdentity(at: candidate) == identity else { continue }
                candidateIdentity = identity
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // 候选文件读不出、权限不足或中途消失时不当成内容相同，跳过并继续。
                continue
            }
            if cachedSourceDigest == nil {
                let digest: Data
                do {
                    digest = try Self.importDigest(at: source)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    return nil
                }
                guard ImportDiskIdentity(at: source) == sourceIdentity else { return nil }
                cachedSourceDigest = digest
            }
            guard candidateDigest == cachedSourceDigest else { continue }
            guard target.permitsWrite(at: folder), sourceCloud?.isCurrent != false,
                  target.cloud?.isCurrent != false, inbox?.isCurrent != false,
                  ImportDiskIdentity(at: source) == sourceIdentity
            else { return nil }
            return ImportedDiskItem(url: candidate, identity: candidateIdentity, sourceCloud: sourceCloud, reused: true)
        }
        return nil
    }

    /// 在后台分块核对收件箱正文。即使提供器保留了大小和修改日期，也不能误删原地改写的下一份交付。
    nonisolated private static func importDigest(at url: URL) throws -> Data {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hash = SHA256()
        while let data = try input.read(upToCount: 256 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return Data(hash.finalize())
    }

    @concurrent
    static func readInboxDelivery(at url: URL, key: String) async throws -> InboxDelivery {
        var error: NSError?
        var result: Result<InboxDelivery, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { source in
            result = Result {
                let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      let identity = ImportDiskIdentity(at: source)
                else { throw CocoaError(.fileReadUnknown) }
                return InboxDelivery(url: url, key: key, identity: identity, digest: try Self.importDigest(at: source))
            }
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    /// 副本和交付一起协调。若同路径已换稿，只核验旧副本，下一份留给收件箱循环。
    @concurrent
    static func verifyInboxCopy(
        _ item: ImportedDiskItem, from delivery: InboxDelivery, in target: ImportDestinationSnapshot
    ) async -> Bool {
        var error: NSError?
        var verified = false
        let coordinator = NSFileCoordinator()
        func matchesCopy(_ url: URL) -> Bool {
            guard let identity = item.identity, ImportDiskIdentity(at: url) == identity,
                  (try? Self.importDigest(at: url)) == delivery.digest
            else { return false }
            return ImportDiskIdentity(at: item.url) == identity && target.permitsWrite(at: target.folder)
        }
        if !delivery.isCurrent {
            coordinator.coordinate(readingItemAt: item.url, options: [], error: &error) { copy in
                verified = matchesCopy(copy)
            }
        } else {
            coordinator.coordinate(
                readingItemAt: item.url, options: [],
                writingItemAt: delivery.url, options: .forDeleting, error: &error
            ) { copy, source in
                let sameSource = ImportDiskIdentity(at: source) == delivery.identity
                    && (try? Self.importDigest(at: source)) == delivery.digest
                verified = matchesCopy(copy)
                guard verified, sameSource, delivery.isCurrent,
                      ImportDiskIdentity(at: source) == delivery.identity, target.cloud?.isCurrent != false
                else { return }
                // 只移除核对过的这一篇，不递归删除后来占用该路径的目录。
                source.withUnsafeFileSystemRepresentation { path in
                    if let path { _ = unlink(path) }
                }
            }
        }
        return verified && error == nil
    }

    nonisolated private static func isImportNameConflict(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if (nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileWriteFileExists.rawValue)
            || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EEXIST))
        {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(EEXIST)
        }
        return false
    }

    /// 仅供用户在第二次确认中明确选择「永久删除」后调用。
    @concurrent
    static func deletePermanently(_ url: URL, target: DeleteTarget) async throws {
        var coordError: NSError?
        var opError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordError) { coordinated in
            do {
                guard target.matches(coordinated) else { throw FileOperationBlocked.changed(url.lastPathComponent) }
                try FileManager.default.removeItem(at: coordinated)
            } catch {
                opError = error
            }
        }
        if let err = opError ?? coordError { throw err }
    }

    nonisolated static func uniqueFileName(
        in directory: URL, base: String, ext: String, separator: String = " ", excluding: Set<String> = []
    ) -> String {
        uniqueFileName(in: directory, rawEntries: directoryEntryNames(at: directory) ?? [], base: base, ext: ext, separator: separator, excluding: excluding)
    }

    /// 供已处于 NSFileCoordinator 写锁中的代码使用：不触发嵌套 NSFileCoordinator，避免死锁。
    nonisolated static func uniqueFileNameUnCoordinated(
        in directory: URL, base: String, ext: String, separator: String = " ", excluding: Set<String> = []
    ) -> String {
        let rawEntries = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return uniqueFileName(in: directory, rawEntries: rawEntries, base: base, ext: ext, separator: separator, excluding: excluding)
    }

    nonisolated private static func uniqueFileName(
        in directory: URL, rawEntries: [String], base: String, ext: String, separator: String, excluding: Set<String>
    ) -> String {
        var taken = Set(rawEntries).union(excluding)
        for entry in rawEntries {
            if let realName = ICloudPlaceholder.realFileName(fromPlaceholderName: entry) {
                taken.insert(realName)
            }
        }
        var n = 1
        while true {
            let name = n == 1 ? "\(base)\(ext)" : "\(base)\(separator)\(n)\(ext)"
            if !FileNameCollisionRules.containsCaseInsensitively(name, in: taken),
               !FileManager.default.fileExists(atPath: directory.appending(path: name).path)
            {
                return name
            }
            n += 1
        }
    }
}
