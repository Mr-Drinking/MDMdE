// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WorkspaceStore 里不碰存储状态的磁盘辅助（从 WorkspaceStore.swift 拆出，修复重构计划 3D）：
//   · 两个地址是不是同一个文件、在不在某个目录底下，目录里有没有重名的（不区分大小写，认得 iCloud 占位符）；
//   · 协调着新建、改名、移动、拷贝、永久删除，等访问的时候不占线程（`MarkdownCore.FileCoordination`，重构 G2）；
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

    /// 目录里的名字。直接列不出时协调着再列一次，提供器不回应就一直等，所以只在后台用；主线程上用下面几个 `find…`。
    nonisolated static func directoryEntryNames(at directory: URL) -> [String]? {
        assert(!Thread.isMainThread, "列目录可能要等提供器")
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

    /// 目录里已有的一项。
    nonisolated struct ExistingEntry: Sendable {
        let name: String
        /// 没下载的是占位符的地址，移到「最近删除」、比对身份都用它。
        let url: URL
        let isFolder: Bool
        let identity: ImportDiskIdentity?
        /// 就是要移动、拷贝的那一项自己。
        let isSource: Bool
    }

    /// 在后台查 `directory` 里和 `name` 重名的（规则同 `conflictingEntryName`）。`source`：要移动、拷贝过来的那一项。
    nonisolated static func findEntry(in directory: URL, matching name: String, source: URL? = nil) async -> ExistingEntry? {
        await FileCoordination.offPool {
            let existing = conflictingEntryName(in: directory, matching: name)
            let target = directory.appending(path: existing ?? name)
            let isSource = source.map { sameFile($0, target) } ?? false
            guard existing != nil || isSource else { return nil }
            let placeholder = ICloudPlaceholder.placeholderURL(forRealURL: target)
            let fm = FileManager.default
            let url = !fm.fileExists(atPath: target.path) && fm.fileExists(atPath: placeholder.path) ? placeholder : target
            let values = try? target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            return ExistingEntry(
                name: existing ?? name, url: url, isFolder: values?.isDirectory == true && values?.isPackage != true,
                identity: ImportDiskIdentity(at: url), isSource: isSource
            )
        }
    }

    /// 在后台查改名以后会不会重名，不算它自己。
    nonisolated static func hasConflictingEntry(in directory: URL, matching name: String, excludingExact excludedName: String) async -> Bool {
        await FileCoordination.offPool {
            conflictingEntryName(in: directory, matching: name, excludingExact: excludedName) != nil
        }
    }

    /// 在后台起一个 `directory` 里没有的名字。
    nonisolated static func findUniqueFileName(in directory: URL, base: String, ext: String, excluding: Set<String> = []) async -> String {
        await FileCoordination.offPool { uniqueFileName(in: directory, base: base, ext: ext, excluding: excluding) }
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
        presence(ofExactCasePath: relativeComponents, under: root, allowICloudPlaceholder: allowICloudPlaceholder) == .present
    }

    /// 同上，另外分清确实没有和读不出。会读盘，放后台。
    nonisolated static func presence(
        ofExactCasePath components: [String], under root: URL, allowICloudPlaceholder: Bool = false
    ) -> DiskPresence {
        func look(for name: String, in folder: URL) -> DiskPresence {
            do {
                return try folder.appending(path: name).resourceValues(forKeys: [.nameKey]).name == name ? .present : .absent
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return .absent
            } catch {
                return .unknown
            }
        }
        var current = root
        for (index, component) in components.enumerated() {
            var found = look(for: component, in: current)
            if found == .absent, allowICloudPlaceholder, index == components.count - 1 {
                found = look(for: ICloudPlaceholder.placeholderName(forRealFileName: component), in: current)
            }
            guard found == .present else { return found }
            current = current.appending(path: component)
        }
        return .present
    }

    /// 这个目录本身是不是 Git 仓库（里面直接有 `.git`）。合成工作区列表时用。
    nonisolated static func hasGitDirectory(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appending(path: ".git").path)
    }

    /// 移进、拷进 iCloud 工作区以前，在后台找这些文件夹里有没有 Git 仓库，有就报错。大文件夹要找一会儿，一个文件夹只找一遍。
    nonisolated static func rejectGitRepositories(in folders: [URL]) async throws {
        let repository = await FileCoordination.offPool { folders.first(where: containsGitDirectory) }
        if let repository { throw GitMoveIntoICloudNotAllowedError.containsGitRepository(repository.lastPathComponent) }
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

    // MARK: - 协调着改磁盘
    // 都经 `FileCoordination`：等访问的时候不占协作线程，还没开始做时取消了就马上返回、磁盘不变，已经在做的做完。
    // 移到「最近删除」、本机和 iCloud 之间移动是系统自己协调（`offPoolUnlessCancelled`），调了就取消不了，等提供器也算在做。
    // `isCurrent`：现在还能不能写。碰到 iCloud 的交许可的核对，等协调前后各看一次，不作数了报 iCloud 不可用。
    // 协调块里不要再协调（会互相等待），也不要用 `Task.checkCancellation()`（那里不在任务里），用访问上的 `checkCancellation()`。
    // 上面那几个只读的查询在读不出目录时会同步协调着再读一次，在后台用要包在 `FileCoordination.offPool` 里。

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
        isCurrent: @escaping @Sendable () -> Bool
    ) async throws {
        try await coordinatedCreateEntry(at: url, isCurrent: isCurrent) { target in
            let item = UnfinishedItem(in: target.deletingLastPathComponent())
            defer { item.discard() }
            try data.write(to: item.url)
            try item.finish(as: target.lastPathComponent)
        }
    }

    @concurrent
    static func coordinatedCreateDirectory(
        at url: URL, isCurrent: @escaping @Sendable () -> Bool
    ) async throws {
        try await coordinatedCreateEntry(at: url, isCurrent: isCurrent) { target in
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent().appending(path: target.lastPathComponent, directoryHint: .isDirectory),
                withIntermediateDirectories: false
            )
        }
    }

    /// 改一个现有的文件：读出来、改、写回去都在同一次写协调里，中间没有别人插得进来。`change` 从现在的字节算出要写的，nil 是不用改。
    /// 写一份新的换上去，写到一半断了原件不变；创建时间、标记跟着原来的。只读的、替身、有冲突版本的不改。返回改了没有。
    @concurrent
    static func coordinatedRewrite(
        of url: URL, isCurrent: @escaping @Sendable () -> Bool, _ change: @escaping @Sendable (Data) throws -> Data?
    ) async throws -> Bool {
        guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
        let access = SecurityScopedFileAccess(url)
        defer { withExtendedLifetime(access) {} }
        // 正开着它的别的App先把没存的存好
        return try await FileCoordination.coordinate([.writing(url, .forMerging)]) { grant in
            let target = grant.urls[0], manager = FileManager.default
            guard try target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw FormatSkip.link }
            guard manager.isWritableFile(atPath: target.path) else { throw CocoaError(.fileWriteNoPermission) }
            guard NSFileVersion.unresolvedConflictVersionsOfItem(at: target)?.isEmpty != false else { throw FormatSkip.conflict }
            let old = try Data(contentsOf: target)
            guard let new = try change(old), new != old else { return false }
            guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
            let item = UnfinishedItem(in: target.deletingLastPathComponent())
            defer { item.discard() }
            try new.write(to: item.url)
            _ = try manager.replaceItemAt(target, withItemAt: item.url)
            return true
        }
    }

    /// 协调父目录而非目标自身：跨进程同时创建只差大小写的条目也能严格互斥，拿到访问以后查重名。
    @concurrent
    private static func coordinatedCreateEntry(
        at url: URL, isCurrent: @escaping @Sendable () -> Bool, create: @escaping @Sendable (URL) throws -> Void
    ) async throws {
        guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
        let parentURL = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        try await FileCoordination.coordinate([.writing(parentURL, .forMerging)]) { grant in
            let parent = grant.urls[0]
            guard uncoordinatedConflictingEntryName(in: parent, matching: name) == nil else {
                throw CocoaError(.fileWriteFileExists)
            }
            guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
            try create(parent.appending(path: name))
        }
    }

    /// 重命名：优先原地移动；若外接盘或第三方提供器拒绝仅改大小写的原地移动（Cocoa / POSIX / FileProvider 冲突错），经临时名两步改名并失败回滚。
    @concurrent
    static func coordinatedRenameItem(
        from srcURL: URL,
        to dstURL: URL,
        isCurrent: @escaping @Sendable () -> Bool
    ) async throws {
        guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
        let isCaseOnly = FileNameCollisionRules.isCaseOnlyChange(
            from: srcURL.lastPathComponent,
            to: dstURL.lastPathComponent
        )
        do {
            try await coordinatedMoveItem(from: srcURL, to: dstURL, isCaseOnlyRename: isCaseOnly, isCurrent: isCurrent)
        } catch {
            guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
            let srcName = srcURL.lastPathComponent
            let dstName = dstURL.lastPathComponent
            let parent = srcURL.deletingLastPathComponent()
            guard isCaseOnly, isCaseOnlyRenameCollisionError(error) else { throw error }
            // 使用短临时名避免超长中文文件名触及 255 字节 NAME_MAX 限制
            let tempName = await FileCoordination.offPool { () -> String? in
                guard conflictingEntryName(in: parent, matching: dstName, excludingExact: srcName) == nil else { return nil }
                return uniqueFileName(in: parent, base: "mdmde-tmp-\(UUID().uuidString.prefix(8))", ext: "")
            }
            guard let tempName else { throw error }
            try await renameInTwoSteps(from: srcURL, through: tempName, to: dstURL, isCurrent: isCurrent)
        }
    }

    /// 经临时名改名。两步在同一次协调里连着做：中间不等、不能取消，也不会遇上冻结，文件不会停在临时名上。
    @concurrent
    static func renameInTwoSteps(
        from srcURL: URL, through tempName: String, to dstURL: URL, isCurrent: @escaping @Sendable () -> Bool
    ) async throws {
        guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
        let access = SecurityScopedFileAccess(srcURL)
        defer { withExtendedLifetime(access) {} }
        try await FileCoordination.coordinate([.writing(srcURL, .forMoving), .writing(dstURL, .forMoving)]) { grant in
            guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
            try grant.moveItem(from: grant.urls[0], through: tempName, to: grant.urls[1])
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
        isCaseOnlyRename: Bool = false,
        isCurrent: @escaping @Sendable () -> Bool
    ) async throws {
        guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
        let access = SecurityScopedFileAccess(srcURL)
        defer { withExtendedLifetime(access) {} }
        // 跨本地 ↔ iCloud 移动优先使用 Apple 推荐的 setUbiquitous（内部自带文件协调，不得包在外层协调块内）
        let movesIntoCloud = await FileCoordination.offPool { () -> Bool? in
            let fm = FileManager.default
            let destination = fm.isUbiquitousItem(at: dstURL.deletingLastPathComponent())
            return fm.isUbiquitousItem(at: srcURL) == destination ? nil : destination
        }
        if let movesIntoCloud {
            return try await FileCoordination.offPoolUnlessCancelled {
                if !movesIntoCloud { try requireDownloaded(srcURL) }
                guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
                try FileManager.default.setUbiquitous(movesIntoCloud, itemAt: srcURL, destinationURL: dstURL)
            }
        }
        // 纯大小写改名不传 .forReplacing，避免在不区分大小写卷/提供器上向 NSFilePresenter 发出替换/删除信号
        try await FileCoordination.coordinate(
            [.writing(srcURL, .forMoving), .writing(dstURL, isCaseOnlyRename ? .forMoving : .forReplacing)]
        ) { grant in
            guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
            try grant.moveItem(from: grant.urls[0], to: grant.urls[1])
        }
    }

    /// 拷一份，拷齐了才改成正式名字（`UnfinishedItem`）。来源默认不另外请求保存：文件树拷贝前已等会话存好。
    /// `requiringDownloads`：来源是 iCloud 里的文件夹。轮到以后再看一遍，等的时候又同步来没下载的，就一个都不拷，
    /// 抛 `CloudContentPending`，由调用方下载齐了再来。
    @concurrent
    static func copySavedItem(
        from source: URL,
        to destination: URL,
        readingOptions: NSFileCoordinator.ReadingOptions = .withoutChanges,
        requiringDownloads: Bool = false,
        isCurrent: @escaping @Sendable () -> Bool
    ) async throws {
        guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
        let access = SecurityScopedFileAccess(source)
        defer { withExtendedLifetime(access) {} }
        try await FileCoordination.coordinate(
            [.reading(source, readingOptions), .writing(destination, .forReplacing)]
        ) { grant in
            guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
            if requiringDownloads { try requireDownloaded(grant.urls[0]) }
            let target = grant.urls[1]
            let item = UnfinishedItem(in: target.deletingLastPathComponent())
            defer { item.discard() }
            try FileManager.default.copyItem(at: grant.urls[0], to: item.url)
            // 大文件夹拷得久，这中间可能换了号
            guard isCurrent() else { throw FileImportIssue.iCloudUnavailable }
            try item.finish(as: target.lastPathComponent)
        }
    }

    /// 已经轮到了才调：文件夹里有没下载的 iCloud 文件就抛 `CloudContentPending`。
    nonisolated private static func requireDownloaded(_ directory: URL) throws {
        let pending = collectCloudOnlyFiles(in: directory, isCoordinated: true)
        guard pending.isEmpty else { throw CloudContentPending(files: pending) }
    }

    /// 在目标目录的协调写入中复制并取名。只有明确撞名才换个名字再放，不覆盖、不重复复制。
    /// `allowReuseExisting` 为真时，若目标目录已有同名（或编号）且内容完全一致的普通文件，则直接复用不复制；
    /// `skippingReuseOf` 里的文件（有未保存更改的文稿）不参与复用。
    @concurrent
    static func coordinatedImportCopy(
        from source: URL, sourceCloud: ICloudImportPermit?, named preferredName: String, isDirectory: Bool,
        into target: ImportDestinationSnapshot, inbox: InboxDelivery?, allowReuseExisting: Bool = false,
        skippingReuseOf unsavedNames: Set<String> = []
    ) async throws -> ImportedDiskItem {
        guard sourceCloud?.isCurrent != false, target.cloud?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
        guard target.permitsWrite(at: target.folder) else { throw FileImportIssue.destinationChanged }
        let access = SecurityScopedFileAccess(source)
        defer { withExtendedLifetime(access) {} }
        return try await FileCoordination.coordinate(
            [.reading(source), .writing(target.folder, .forMerging)]
        ) { grant in
            let fm = FileManager.default
            let coordinatedSource = grant.urls[0], coordinatedFolder = grant.urls[1]
            func checkConditions() throws {
                guard inbox?.isCurrent != false else { throw FileImportIssue.inboxReplaced }
                guard sourceCloud?.isCurrent != false, target.cloud?.isCurrent != false else { throw FileImportIssue.iCloudUnavailable }
                guard target.permitsWrite(at: coordinatedFolder) else { throw FileImportIssue.destinationChanged }
            }
            // 等待下载、文件协调期间，系统可能已换号、来了一份同名的新交付，或者又同步来没下载的
            if isDirectory { try requireDownloaded(coordinatedSource) }
            if let inbox {
                let digest = try Self.importDigest(at: coordinatedSource, checkingCancellation: grant.checkCancellation)
                guard ImportDiskIdentity(at: coordinatedSource) == inbox.identity, digest == inbox.digest
                else { throw FileImportIssue.inboxReplaced }
            }
            try checkConditions()
            if !isDirectory, allowReuseExisting,
               let reused = try Self.findIdenticalExistingCopy(
                   for: coordinatedSource,
                   preferredName: preferredName,
                   in: coordinatedFolder,
                   existingNames: fm.contentsOfDirectory(atPath: coordinatedFolder.path),
                   excludedNames: target.excludedNames.union(unsavedNames),
                   sourceCloud: sourceCloud,
                   target: target,
                   inbox: inbox,
                   knownSourceDigest: inbox?.digest,
                   checkingCancellation: grant.checkCancellation
               )
            {
                return reused
            }
            // 先拷齐，再取名放进去：拷贝可能很久，取名和核对条件都留到最后
            let item = UnfinishedItem(in: coordinatedFolder)
            defer { item.discard() }
            try fm.copyItem(at: coordinatedSource, to: item.url)
            var rejectedNames = target.excludedNames
            for _ in 0..<5 {
                let names = try fm.contentsOfDirectory(atPath: coordinatedFolder.path)
                let taken = rejectedNames.union(names).union(names.compactMap { ICloudPlaceholder.realFileName(fromPlaceholderName: $0) })
                let name = ExternalDocumentRules.uniqueName(for: preferredName, taken: taken, isDirectory: isDirectory)
                try checkConditions()
                do {
                    let copy = try item.finish(as: name)
                    return ImportedDiskItem(url: copy, identity: ImportDiskIdentity(at: copy), sourceCloud: sourceCloud)
                } catch where Self.isImportNameConflict(error) {
                    rejectedNames.insert(name)
                }
            }
            throw CocoaError(.fileWriteUnknown)
        }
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
        knownSourceDigest: Data?,
        checkingCancellation: () throws -> Void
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
                candidateDigest = try Self.importDigest(at: candidate, checkingCancellation: checkingCancellation)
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
                    digest = try Self.importDigest(at: source, checkingCancellation: checkingCancellation)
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
    /// 在协调块里跑，不在任务里，中途取消要问那次访问（`checkingCancellation`）。
    nonisolated private static func importDigest(at url: URL, checkingCancellation: () throws -> Void) throws -> Data {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hash = SHA256()
        while let data = try input.read(upToCount: 256 * 1024), !data.isEmpty {
            try checkingCancellation()
            hash.update(data: data)
        }
        return Data(hash.finalize())
    }

    @concurrent
    static func readInboxDelivery(at url: URL) async throws -> InboxDelivery {
        try await FileCoordination.coordinate([.reading(url)]) { grant in
            let source = grant.urls[0]
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let identity = ImportDiskIdentity(at: source)
            else { throw CocoaError(.fileReadUnknown) }
            let digest = try Self.importDigest(at: source, checkingCancellation: grant.checkCancellation)
            return InboxDelivery(url: url, identity: identity, digest: digest)
        }
    }

    /// 副本和交付一起协调。若同路径已换稿，只核验旧副本，下一份留给收件箱循环。
    @concurrent
    static func verifyInboxCopy(
        _ item: ImportedDiskItem, from delivery: InboxDelivery, in target: ImportDestinationSnapshot
    ) async -> Bool {
        @Sendable func matchesCopy(_ url: URL, _ grant: FileCoordination.Grant) -> Bool {
            guard let identity = item.identity, ImportDiskIdentity(at: url) == identity,
                  (try? Self.importDigest(at: url, checkingCancellation: grant.checkCancellation)) == delivery.digest
            else { return false }
            return ImportDiskIdentity(at: item.url) == identity && target.permitsWrite(at: target.folder)
        }
        let verified: Bool?
        if !delivery.isCurrent {
            verified = try? await FileCoordination.coordinate([.reading(item.url)]) { matchesCopy($0.urls[0], $0) }
        } else {
            verified = try? await FileCoordination.coordinate(
                [.reading(item.url), .writing(delivery.url, .forDeleting)]
            ) { grant in
                let source = grant.urls[1]
                let sameSource = ImportDiskIdentity(at: source) == delivery.identity
                    && (try? Self.importDigest(at: source, checkingCancellation: grant.checkCancellation)) == delivery.digest
                let verified = matchesCopy(grant.urls[0], grant)
                guard verified, sameSource, delivery.isCurrent,
                      ImportDiskIdentity(at: source) == delivery.identity, target.cloud?.isCurrent != false
                else { return verified }
                // 只移除核对过的这一篇，不递归删除后来占用该路径的目录。
                source.withUnsafeFileSystemRepresentation { path in
                    if let path { _ = unlink(path) }
                }
                return verified
            }
        }
        return verified == true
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
        try await FileCoordination.coordinate([.writing(url, .forDeleting)]) { grant in
            guard target.matches(grant.urls[0]) else { throw FileOperationBlocked.changed(url.lastPathComponent) }
            try FileManager.default.removeItem(at: grant.urls[0])
        }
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
        let realNames = rawEntries.compactMap { ICloudPlaceholder.realFileName(fromPlaceholderName: $0) }
        return uniqueName(base: base, ext: ext, separator: separator) { name in
            FileNameCollisionRules.containsCaseInsensitively(name, in: Set(rawEntries).union(realNames).union(excluding))
                || FileManager.default.fileExists(atPath: directory.appending(path: name).path)
        }
    }

    /// 从「未命名.md」起，重了就「未命名 2.md」「未命名 3.md」。
    nonisolated static func uniqueName(base: String, ext: String, separator: String = " ", isTaken: (String) -> Bool) -> String {
        var name = "\(base)\(ext)", number = 1
        while isTaken(name) {
            number += 1
            name = "\(base)\(separator)\(number)\(ext)"
        }
        return name
    }
}
