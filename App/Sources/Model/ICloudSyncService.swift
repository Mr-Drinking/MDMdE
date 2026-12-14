// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// iCloud 云盘容器解析、后台实时元数据监听（NSMetadataQuery）、按需下载与本机副本清理服务：
//   · 严格在后台解析 `url(forUbiquityContainerIdentifier:)`，不阻塞主线程启动；
//   · 支持 App 内「使用iCloud云盘」总开关（打开时自动建默认目录「斟酌笔记」，关闭前经确认对本机副本执行 evict）；
//   · `NSMetadataQuery` 运行在独立串行后台 `OperationQueue`，按增量变更区分「仅进度变化」与「需要磁盘重扫」；
//   · 兼容 File Provider dataless 文件与 `.文件名.icloud` 占位符，进度推进时自动续期下载超时；
//   · 监听 `NSUbiquityIdentityDidChange`，切换账号或系统开关时重启元数据查询并通知上层清理旧会话。

import Foundation
import MarkdownCore

enum ICloudUnavailableReason: Equatable, Sendable {
    /// 未登录 Apple 账号，或系统设置中未为斟酌开启 iCloud 云盘。
    case notSignedIn
    /// 当前构建未配置 iCloud 权限（例如免费个人团队自构建），或容器暂时不可用。
    case containerUnavailable

    var statusLabel: String {
        switch self {
        case .notSignedIn: "未开启"
        case .containerUnavailable: "不可用"
        }
    }

    var detailMessage: String {
        switch self {
        case .notSignedIn: "请在系统“设置”中登录Apple账号，并为“斟酌”打开iCloud云盘。"
        case .containerUnavailable: "当前构建未启用iCloud权限，或iCloud容器暂时不可用。"
        }
    }
}

enum ICloudAvailabilityState: Equatable, Sendable {
    case loading
    case available(documentsURL: URL)
    /// 用户在 App 内关闭了「使用iCloud云盘」开关（系统账号仍可用，可随时重新开启）。
    case disabledByUser
    case unavailable(ICloudUnavailableReason)

    var documentsURL: URL? {
        if case .available(let url) = self { return url }
        return nil
    }

    var isAvailable: Bool {
        documentsURL != nil
    }

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    var isDisabledByUser: Bool {
        if case .disabledByUser = self { return true }
        return false
    }

    var statusLabel: String {
        switch self {
        case .loading: "正在连接…"
        case .available: "已开启"
        case .disabledByUser: "已关闭"
        case .unavailable(let reason): reason.statusLabel
        }
    }
}

nonisolated enum ICloudDownloadError: LocalizedError, Sendable {
    case failed(String)
    case timedOut(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .failed(let message):
            return "无法从iCloud下载文稿：\(message)"
        case .timedOut(let name):
            return "从iCloud下载“\(name)”超时，请检查网络连接后重试。"
        case .cancelled:
            return "已取消下载。"
        }
    }
}

/// 包装 `NSMetadataQuery` 仅在专属串行 `OperationQueue` 上跨隔离区安全操作。
private nonisolated final class UncheckedQueryBox: @unchecked Sendable {
    let query: NSMetadataQuery
    init(_ query: NSMetadataQuery) { self.query = query }
}

private nonisolated final class IdentityTokenBox: @unchecked Sendable {
    let token: (any NSCoding & NSCopying & NSObjectProtocol)?
    init(_ token: (any NSCoding & NSCopying & NSObjectProtocol)?) { self.token = token }

    func isEqual(to other: IdentityTokenBox?) -> Bool {
        switch (token, other?.token) {
        case (nil, nil): return true
        case (let a?, let b?): return a.isEqual(b)
        default: return false
        }
    }
}

/// 管理专属 iCloud 容器的可用状态与后台 `NSMetadataQuery` 实时变化监听。
final class ICloudSyncService {
    static let officialContainerIdentifier = "iCloud.io.github.mr-drinking.mdmde"
    static let userEnabledDefaultsKey = "mdmde_iCloudDriveEnabled_v1"

    private(set) var state: ICloudAvailabilityState
    /// 用户在 App 设置中是否开启「使用iCloud云盘」（默认关闭）。
    private(set) var isUserEnabled: Bool
    /// 当前元数据查询是否已完成首次收集（用于区分「云端文件仍在同步中」与「外部已删除」）。
    private(set) var hasFinishedInitialGathering = false
    /// 按规范化逻辑文件路径索引的实时同步可用性（由 `NSMetadataQuery` 维护，含展示状态、本地缺失判定与下载进度）。
    private(set) var metadataAvailabilityByPath: [String: ICloudItemAvailability] = [:]

    var onStateChanged: ((ICloudAvailabilityState) -> Void)?
    /// 检测到 Apple 账号切换时在状态更新前回调，便于上层先关闭旧账号的打开会话并清空挂起状态。
    var onIdentityDidChange: (() -> Void)?
    /// 云端文件元数据变化时防抖触发；`needsDiskRescan` 为 false 时表示仅进度/上传态变化，无需重扫磁盘。
    var onMetadataDidUpdate: (([String: ICloudItemAvailability], _ needsDiskRescan: Bool) -> Void)?

    private let explicitContainerIdentifier: String?
    private let startsMetadataQuery: Bool
    private let defaults: UserDefaults
    private let containerResolver: (@Sendable (String?) -> URL?)?
    private let identityTokenProvider: @Sendable () -> IdentityTokenBox

    private var lastIdentityToken: IdentityTokenBox?
    private var resolveTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var pendingNeedsDiskRescan = false
    private var metadataQuery: UncheckedQueryBox?
    private var identityObserver: NSObjectProtocol?
    private var queryObservers: [NSObjectProtocol] = []
    private var isMonitoringPaused = false
    /// 记录是否已因后台暂停对当前 `metadataQuery` 调用过一次 `disableUpdates()`，确保与 `enableUpdates()` 严格配对。
    private var isQueryUpdatesDisabledForPause = false

    private let queryQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "mdmde.icloud.metadataQuery"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        return q
    }()

    init(
        containerIdentifier: String? = nil,
        startsMetadataQuery: Bool = true,
        defaults: UserDefaults = .standard,
        hasIdentityToken: (@Sendable () -> Bool)? = nil,
        containerResolver: (@Sendable (String?) -> URL?)? = nil
    ) {
        self.explicitContainerIdentifier = containerIdentifier
        self.startsMetadataQuery = startsMetadataQuery
        self.defaults = defaults
        let enabled = defaults.object(forKey: Self.userEnabledDefaultsKey) as? Bool ?? false
        self.isUserEnabled = enabled
        self.state = enabled ? .loading : .disabledByUser
        if let hasIdentityToken {
            self.identityTokenProvider = {
                IdentityTokenBox(hasIdentityToken() ? NSString(string: "mock-token") : nil)
            }
        } else {
            self.identityTokenProvider = {
                IdentityTokenBox(FileManager.default.ubiquityIdentityToken)
            }
        }
        self.containerResolver = containerResolver
    }

    isolated deinit {
        resolveTask?.cancel()
        debounceTask?.cancel()
        if let identityObserver {
            NotificationCenter.default.removeObserver(identityObserver)
        }
        for observer in queryObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        if let box = metadataQuery {
            queryQueue.addOperation {
                box.query.stop()
            }
        }
    }

    func start() {
        lastIdentityToken = identityTokenProvider()
        if identityObserver == nil {
            identityObserver = NotificationCenter.default.addObserver(
                forName: .NSUbiquityIdentityDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleUbiquityIdentityDidChange()
                }
            }
        }
        refreshContainer()
    }

    func setUserEnabled(_ enabled: Bool) {
        isUserEnabled = enabled
        defaults.set(enabled, forKey: Self.userEnabledDefaultsKey)
        refreshContainer()
    }

    private func handleUbiquityIdentityDidChange() {
        let current = identityTokenProvider()
        let changed = !(lastIdentityToken?.isEqual(to: current) ?? (current.token == nil))
        lastIdentityToken = current
        if changed {
            onIdentityDidChange?()
        }
        refreshContainer()
    }

    func refreshContainer() {
        resolveTask?.cancel()
        // 切换账号或重新连接时先彻底停掉旧 NSMetadataQuery，避免继续监听旧账号容器
        stopMetadataQuery()
        metadataAvailabilityByPath = [:]

        let currentToken = identityTokenProvider()
        if lastIdentityToken == nil {
            lastIdentityToken = currentToken
        }

        if currentToken.token == nil {
            updateState(.unavailable(.notSignedIn))
            return
        }

        if !isUserEnabled {
            updateState(.disabledByUser)
            return
        }

        updateState(.loading)
        let targetID = explicitContainerIdentifier ?? Self.defaultContainerIdentifier()
        let customResolver = containerResolver

        resolveTask = Task { [weak self] in
            let resolvedDocsURL: URL? = await Task.detached(priority: .userInitiated) {
                let containerURL: URL?
                if let customResolver {
                    containerURL = customResolver(targetID)
                } else {
                    containerURL = FileManager.default.url(forUbiquityContainerIdentifier: targetID)
                        ?? FileManager.default.url(forUbiquityContainerIdentifier: nil)
                }
                guard let containerURL else { return nil }
                let docsURL = containerURL.appending(path: "Documents", directoryHint: .isDirectory)
                if !FileManager.default.fileExists(atPath: docsURL.path) {
                    var coordError: NSError?
                    NSFileCoordinator().coordinate(writingItemAt: docsURL, options: .forMerging, error: &coordError) { coordinated in
                        try? FileManager.default.createDirectory(at: coordinated, withIntermediateDirectories: true)
                    }
                }
                return docsURL
            }.value

            guard !Task.isCancelled, let self else { return }
            guard self.isUserEnabled else {
                self.updateState(.disabledByUser)
                return
            }
            if let docsURL = resolvedDocsURL {
                self.updateState(.available(documentsURL: docsURL))
                if self.startsMetadataQuery && !self.isMonitoringPaused {
                    self.startMetadataQueryIfNeeded()
                }
            } else {
                self.updateState(.unavailable(.containerUnavailable))
            }
        }
    }

    func pauseMonitoring() {
        isMonitoringPaused = true
        if let box = metadataQuery, !isQueryUpdatesDisabledForPause {
            isQueryUpdatesDisabledForPause = true
            queryQueue.addOperation {
                box.query.disableUpdates()
            }
        }
    }

    func resumeMonitoring() {
        isMonitoringPaused = false
        if state.isAvailable {
            if let box = metadataQuery {
                if isQueryUpdatesDisabledForPause {
                    isQueryUpdatesDisabledForPause = false
                    queryQueue.addOperation {
                        box.query.enableUpdates()
                    }
                }
            } else if startsMetadataQuery {
                startMetadataQueryIfNeeded()
            }
        } else if !state.isLoading && !state.isDisabledByUser {
            // 用户可能刚去系统设置里打开了 iCloud 开关，回到前台再试一次
            refreshContainer()
        }
    }

    private func updateState(_ newState: ICloudAvailabilityState) {
        guard state != newState else { return }
        state = newState
        onStateChanged?(newState)
    }

    private static func defaultContainerIdentifier() -> String {
        if let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
            return "iCloud.\(bundleID)"
        }
        return officialContainerIdentifier
    }

    // MARK: - NSMetadataQuery 后台实时监控

    private func startMetadataQueryIfNeeded() {
        guard metadataQuery == nil else { return }
        hasFinishedInitialGathering = false
        let query = NSMetadataQuery()
        query.operationQueue = queryQueue
        query.searchScopes = [
            NSMetadataQueryUbiquitousDocumentsScope,
            NSMetadataQueryAccessibleUbiquitousExternalDocumentsScope,
        ]
        query.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
        query.notificationBatchingInterval = 0.6

        let box = UncheckedQueryBox(query)
        let nc = NotificationCenter.default
        let finishObs = nc.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: query,
            queue: queryQueue
        ) { [weak self] _ in
            let computed = Self.snapshotAvailabilityOnQueryQueue(from: box.query)
            Task { @MainActor [weak self] in
                guard let self, self.metadataQuery === box else { return }
                self.hasFinishedInitialGathering = true
                self.scheduleMetadataDelivery(computed, needsDiskRescan: true)
            }
        }
        let updateObs = nc.addObserver(
            forName: .NSMetadataQueryDidUpdate,
            object: query,
            queue: queryQueue
        ) { [weak self] notification in
            let needsRescan = Self.updateNeedsDiskRescan(notification.userInfo)
            let computed = Self.snapshotAvailabilityOnQueryQueue(from: box.query)
            Task { @MainActor [weak self] in
                guard let self, self.metadataQuery === box else { return }
                self.scheduleMetadataDelivery(computed, needsDiskRescan: needsRescan)
            }
        }
        queryObservers = [finishObs, updateObs]
        metadataQuery = box
        queryQueue.addOperation {
            box.query.start()
        }
    }

    private func stopMetadataQuery() {
        debounceTask?.cancel()
        debounceTask = nil
        pendingNeedsDiskRescan = false
        hasFinishedInitialGathering = false
        for observer in queryObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        queryObservers.removeAll()
        if let box = metadataQuery {
            metadataQuery = nil
            queryQueue.addOperation {
                box.query.stop()
            }
        }
        isQueryUpdatesDisabledForPause = false
    }

    private func scheduleMetadataDelivery(
        _ computed: [String: ICloudItemAvailability],
        needsDiskRescan: Bool
    ) {
        let structuralOrCompletionChanged: Bool = {
            if needsDiskRescan { return true }
            if computed.count != metadataAvailabilityByPath.count { return true }
            for (key, next) in computed {
                guard let old = metadataAvailabilityByPath[key] else { return true }
                // 当缺失本地内容状态、冲突状态或下载完成状态发生跳变时触发一次重扫；纯上传/下载百分比推进只更新徽标
                if old.isMissingLocalContent != next.isMissingLocalContent
                    || (old.syncStatus == .hasConflict) != (next.syncStatus == .hasConflict)
                    || (old.syncStatus == .downloading && next.syncStatus == .current)
                {
                    return true
                }
            }
            return false
        }()

        if structuralOrCompletionChanged {
            pendingNeedsDiskRescan = true
        }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, !self.isMonitoringPaused else { return }
            let shouldRescan = self.pendingNeedsDiskRescan
            self.pendingNeedsDiskRescan = false
            self.metadataAvailabilityByPath = computed
            self.onMetadataDidUpdate?(computed, shouldRescan)
        }
    }

    nonisolated private static func updateNeedsDiskRescan(_ userInfo: [AnyHashable: Any]?) -> Bool {
        guard let userInfo else { return true }
        if let added = userInfo[NSMetadataQueryUpdateAddedItemsKey] as? [Any], !added.isEmpty {
            return true
        }
        if let removed = userInfo[NSMetadataQueryUpdateRemovedItemsKey] as? [Any], !removed.isEmpty {
            return true
        }
        return false
    }

    /// 仅在 `queryQueue` 上调用：禁用更新、读取全量元数据并归一化路径键，全程不占用主线程。
    nonisolated private static func snapshotAvailabilityOnQueryQueue(
        from query: NSMetadataQuery
    ) -> [String: ICloudItemAvailability] {
        query.disableUpdates()
        defer { query.enableUpdates() }

        var nextAvailability: [String: ICloudItemAvailability] = [:]
        guard let items = query.results as? [NSMetadataItem] else { return nextAvailability }
        nextAvailability.reserveCapacity(items.count)
        for item in items {
            guard let rawURL = item.value(forAttribute: NSMetadataItemURLKey) as? URL else { continue }
            let avail = availability(from: item, rawURL: rawURL)
            let logical = ICloudPlaceholder.logicalURL(fromDiskURL: rawURL)
            let key = normalizedPathKey(for: logical)
            if let existing = nextAvailability[key] {
                nextAvailability[key] = ICloudItemAvailability.merged(existing, avail)
            } else {
                nextAvailability[key] = avail
            }
        }
        return nextAvailability
    }

    nonisolated private static func availability(from item: NSMetadataItem, rawURL: URL) -> ICloudItemAvailability {
        let isPlaceholder = ICloudPlaceholder.realFileName(fromPlaceholderName: rawURL.lastPathComponent) != nil
        let stage: ICloudDownloadStage = {
            guard let dlStatus = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String else {
                return .unknown
            }
            if dlStatus == NSMetadataUbiquitousItemDownloadingStatusNotDownloaded { return .notDownloaded }
            if dlStatus == NSMetadataUbiquitousItemDownloadingStatusDownloaded { return .downloaded }
            if dlStatus == NSMetadataUbiquitousItemDownloadingStatusCurrent { return .current }
            return .unknown
        }()
        let percent = (item.value(forAttribute: NSMetadataUbiquitousItemPercentDownloadedKey) as? NSNumber)?.doubleValue
        return ICloudItemAvailability.evaluate(
            realFileExists: !isPlaceholder,
            placeholderExists: isPlaceholder,
            downloadStage: stage,
            isDownloading: (item.value(forAttribute: NSMetadataUbiquitousItemIsDownloadingKey) as? Bool) == true,
            hasDownloadingError: item.value(forAttribute: NSMetadataUbiquitousItemDownloadingErrorKey) != nil,
            isUploading: (item.value(forAttribute: NSMetadataUbiquitousItemIsUploadingKey) as? Bool) == true,
            hasUploadingError: item.value(forAttribute: NSMetadataUbiquitousItemUploadingErrorKey) != nil,
            hasUnresolvedConflicts: (item.value(forAttribute: NSMetadataUbiquitousItemHasUnresolvedConflictsKey) as? Bool) == true,
            percentDownloaded: percent
        )
    }

    // MARK: - 磁盘状态读取、本机副本清理与按需下载（任何线程可调用）

    /// 清除 URL 上预填充或先前查询留下的 resourceValues 缓存（后台轮询与长生命周期 URL 必须清缓存才能读到磁盘最新状态）。
    nonisolated static func freshURL(_ url: URL) -> URL {
        var copy = url
        copy.removeAllCachedResourceValues()
        return copy
    }

    nonisolated static func normalizedPathKey(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
    }

    /// 仅清理已上传至云端的本机下载副本（`evictUbiquitousItem`），绝不删除云端文件，也不驱逐尚未上传完成的改动。
    /// 遵循苹果文档：调用 `evictUbiquitousItem` 不得包在外层 `NSFileCoordinator` 协调写块内。
    nonisolated static func evictDownloadedItems(in directory: URL) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isPackageKey,
            .isSymbolicLinkKey,
            .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemIsUploadedKey,
            .ubiquitousItemIsUploadingKey,
        ]
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return }

        var targets: [URL] = []
        for case let itemURL as URL in enumerator {
            guard let values = try? freshURL(itemURL).resourceValues(forKeys: Set(keys)) else { continue }
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true && values.isPackage != true { continue }
            // 仅驱逐已安全上传且当前未在上传中的本地副本
            if values.ubiquitousItemIsUploading == true { continue }
            if values.ubiquitousItemIsUploaded == false { continue }
            if values.ubiquitousItemDownloadingStatus == .notDownloaded { continue }
            targets.append(itemURL)
        }
        for url in targets {
            try? fm.evictUbiquitousItem(at: url)
        }
    }

    nonisolated private static let ubiquityResourceKeys: Set<URLResourceKey> = [
        .ubiquitousItemDownloadingStatusKey,
        .ubiquitousItemIsDownloadingKey,
        .ubiquitousItemIsUploadingKey,
        .ubiquitousItemHasUnresolvedConflictsKey,
        .ubiquitousItemDownloadingErrorKey,
        .ubiquitousItemUploadingErrorKey,
    ]

    nonisolated static func availability(
        forDiskURL diskURL: URL,
        isPlaceholder: Bool,
        useCachedValues: Bool = false
    ) -> ICloudItemAvailability {
        let queryURL = useCachedValues ? diskURL : freshURL(diskURL)
        guard let values = try? queryURL.resourceValues(forKeys: ubiquityResourceKeys) else {
            return ICloudItemAvailability.evaluate(
                realFileExists: !isPlaceholder,
                placeholderExists: isPlaceholder,
                downloadStage: .unknown,
                isDownloading: false,
                hasDownloadingError: false,
                isUploading: false,
                hasUploadingError: false,
                hasUnresolvedConflicts: false
            )
        }
        let stage: ICloudDownloadStage = {
            guard let dlStatus = values.ubiquitousItemDownloadingStatus else { return .unknown }
            if dlStatus == .notDownloaded { return .notDownloaded }
            if dlStatus == .downloaded { return .downloaded }
            if dlStatus == .current { return .current }
            return .unknown
        }()
        return ICloudItemAvailability.evaluate(
            realFileExists: !isPlaceholder,
            placeholderExists: isPlaceholder,
            downloadStage: stage,
            isDownloading: values.ubiquitousItemIsDownloading == true,
            hasDownloadingError: values.ubiquitousItemDownloadingError != nil,
            isUploading: values.ubiquitousItemIsUploading == true,
            hasUploadingError: values.ubiquitousItemUploadingError != nil,
            hasUnresolvedConflicts: values.ubiquitousItemHasUnresolvedConflicts == true
        )
    }

    /// 实时查询某个逻辑文件在磁盘上的可用性（同时检查真实路径与同目录 `.文件名.icloud` 占位符）。
    nonisolated static func diskAvailability(
        forLogicalURL logicalURL: URL,
        placeholderURL: URL? = nil,
        useCachedValues: Bool = false
    ) -> ICloudItemAvailability {
        let fm = FileManager.default
        if fm.fileExists(atPath: logicalURL.path) {
            return availability(forDiskURL: logicalURL, isPlaceholder: false, useCachedValues: useCachedValues)
        }
        if let placeholderURL, fm.fileExists(atPath: placeholderURL.path) {
            return availability(forDiskURL: placeholderURL, isPlaceholder: true, useCachedValues: false)
        }
        let candidatePlaceholder = ICloudPlaceholder.placeholderURL(forRealURL: logicalURL)
        if fm.fileExists(atPath: candidatePlaceholder.path) {
            return availability(forDiskURL: candidatePlaceholder, isPlaceholder: true, useCachedValues: false)
        }
        return ICloudItemAvailability.evaluate(
            realFileExists: false,
            placeholderExists: false,
            downloadStage: .unknown,
            isDownloading: false,
            hasDownloadingError: false,
            isUploading: false,
            hasUploadingError: false,
            hasUnresolvedConflicts: false
        )
    }

    nonisolated static func syncStatus(
        forDiskURL diskURL: URL,
        isPlaceholder: Bool,
        useCachedValues: Bool = false
    ) -> ICloudItemSyncStatus {
        availability(forDiskURL: diskURL, isPlaceholder: isPlaceholder, useCachedValues: useCachedValues).syncStatus
    }

    /// 判断书签还原的外部单文件是否虽未被本机缓存、但仍作为 iCloud 云端文件（dataless 或 `.icloud` 占位符）有效存在。
    nonisolated static func hasAccessibleCloudBacking(forLogicalURL logicalURL: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: logicalURL.path) {
            if fm.isUbiquitousItem(at: logicalURL) { return true }
            let values = try? freshURL(logicalURL).resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            if values?.ubiquitousItemDownloadingStatus != nil { return true }
        }
        let placeholder = ICloudPlaceholder.placeholderURL(forRealURL: logicalURL)
        return fm.fileExists(atPath: placeholder.path)
    }

    /// 非阻塞触发下载（用于打开 `.downloaded` 过期文件、重试出错项或回到前台催促系统拉取云端更新）。
    nonisolated static func triggerDownloadIfNeeded(at logicalURL: URL, placeholderURL: URL? = nil) {
        let fm = FileManager.default
        if let placeholderURL, fm.fileExists(atPath: placeholderURL.path) {
            try? fm.startDownloadingUbiquitousItem(at: placeholderURL)
            return
        }
        let detectedPlaceholder = ICloudPlaceholder.placeholderURL(forRealURL: logicalURL)
        if !fm.fileExists(atPath: logicalURL.path), fm.fileExists(atPath: detectedPlaceholder.path) {
            try? fm.startDownloadingUbiquitousItem(at: detectedPlaceholder)
            return
        }
        guard fm.fileExists(atPath: logicalURL.path) else { return }
        let availability = availability(forDiskURL: logicalURL, isPlaceholder: false)
        if availability.canRequestDownload {
            try? fm.startDownloadingUbiquitousItem(at: logicalURL)
        }
    }

    nonisolated private static func errorSignature(for error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain):\(ns.code):\(ns.localizedDescription)"
    }

    /// 确保云端文件已下载到本地；`waitForCurrent` 为 true 时也会等待 `.downloaded` 旧副本拉取到 `.current`。
    /// 支持 File Provider dataless 正在下载/上次出错状态、陈旧下载错误宽限过滤、下载活跃期动态续期超时与 Swift Task 取消透传。
    nonisolated static func ensureDownloaded(
        at logicalURL: URL,
        placeholderURL: URL? = nil,
        waitForCurrent: Bool = false,
        timeoutSeconds: TimeInterval = 30,
        maxTotalTimeoutSeconds: TimeInterval = 300
    ) async throws -> URL {
        let worker = Task.detached(priority: .userInitiated) { () throws -> URL in
            if Task.isCancelled {
                throw ICloudDownloadError.cancelled
            }
            let access = SecurityScopedFileAccess(logicalURL)
            let placeholderAccess = placeholderURL.map(SecurityScopedFileAccess.init)
            defer {
                withExtendedLifetime(access) {}
                withExtendedLifetime(placeholderAccess) {}
            }

            let fm = FileManager.default
            let detectedPlaceholder: URL? = {
                if let placeholderURL, fm.fileExists(atPath: placeholderURL.path) {
                    return placeholderURL
                }
                let candidate = ICloudPlaceholder.placeholderURL(forRealURL: logicalURL)
                return fm.fileExists(atPath: candidate.path) ? candidate : nil
            }()

            let initialAvailability = diskAvailability(forLogicalURL: logicalURL, placeholderURL: detectedPlaceholder)
            if !initialAvailability.isMissingLocalContent {
                if initialAvailability.syncStatus == .outdated {
                    if !waitForCurrent {
                        try? fm.startDownloadingUbiquitousItem(at: logicalURL)
                        return logicalURL
                    }
                } else {
                    return logicalURL
                }
            }

            let downloadTarget = detectedPlaceholder ?? logicalURL
            let pollKeys: Set<URLResourceKey> = [
                .ubiquitousItemDownloadingStatusKey,
                .ubiquitousItemIsDownloadingKey,
                .ubiquitousItemDownloadingErrorKey,
                .fileSizeKey,
            ]
            // 记录发起本次下载前文件上可能残留的旧下载错误，防止重启下载瞬间被陈旧错误误杀
            var initialErrorSignature: String? = (try? freshURL(downloadTarget).resourceValues(forKeys: [.ubiquitousItemDownloadingErrorKey]))?
                .ubiquitousItemDownloadingError
                .map(errorSignature(for:))
            let startDate = Date()

            if initialAvailability.syncStatus != .downloading {
                do {
                    try fm.startDownloadingUbiquitousItem(at: downloadTarget)
                } catch {
                    // 若正好在触发瞬间已完成替换且本地已有实体内容，继续核对真实文件
                    let recheck = diskAvailability(forLogicalURL: logicalURL, placeholderURL: detectedPlaceholder)
                    if recheck.isMissingLocalContent || (waitForCurrent && recheck.syncStatus == .outdated) {
                        throw ICloudDownloadError.failed(error.localizedDescription)
                    }
                    return logicalURL
                }
            } else {
                // 即使已在后台下载，也轻推系统提高当前文件下载优先级
                try? fm.startDownloadingUbiquitousItem(at: downloadTarget)
            }

            var inactivityDeadline = startDate.addingTimeInterval(timeoutSeconds)
            let hardDeadline = startDate.addingTimeInterval(max(timeoutSeconds, maxTotalTimeoutSeconds))
            var lastObservedSize: Int?

            while Date() < min(inactivityDeadline, hardDeadline) {
                if Task.isCancelled {
                    throw ICloudDownloadError.cancelled
                }
                let now = Date()
                let elapsed = now.timeIntervalSince(startDate)
                if fm.fileExists(atPath: logicalURL.path) {
                    // 每次轮询必须清除 URL 缓存；仅当 resourceValues 实际成功返回时才判断完成，避免瞬时 IPC 失败误判为已下载
                    if let values = try? freshURL(logicalURL).resourceValues(forKeys: pollKeys) {
                        let isDownloading = values.ubiquitousItemIsDownloading == true
                        if let size = values.fileSize, size != lastObservedSize {
                            lastObservedSize = size
                            inactivityDeadline = now.addingTimeInterval(timeoutSeconds)
                        }
                        if isDownloading {
                            initialErrorSignature = nil
                            inactivityDeadline = now.addingTimeInterval(timeoutSeconds)
                        }
                        if let dlError = values.ubiquitousItemDownloadingError {
                            let sig = errorSignature(for: dlError)
                            if !ICloudPollingErrorFilter.shouldIgnoreError(
                                currentErrorSignature: sig,
                                initialErrorSignature: initialErrorSignature,
                                isDownloading: isDownloading,
                                elapsedSinceStart: elapsed
                            ) {
                                throw ICloudDownloadError.failed(dlError.localizedDescription)
                            }
                        } else {
                            initialErrorSignature = nil
                        }
                        let status = values.ubiquitousItemDownloadingStatus
                        let ready = (status == nil)
                            || (status == .current)
                            || (!waitForCurrent && status == .downloaded)
                        if ready {
                            return logicalURL
                        }
                    }
                } else if let detectedPlaceholder, fm.fileExists(atPath: detectedPlaceholder.path) {
                    if let values = try? freshURL(detectedPlaceholder).resourceValues(forKeys: pollKeys) {
                        let isDownloading = values.ubiquitousItemIsDownloading == true
                        if isDownloading {
                            initialErrorSignature = nil
                            inactivityDeadline = now.addingTimeInterval(timeoutSeconds)
                        }
                        if let dlError = values.ubiquitousItemDownloadingError {
                            let sig = errorSignature(for: dlError)
                            if !ICloudPollingErrorFilter.shouldIgnoreError(
                                currentErrorSignature: sig,
                                initialErrorSignature: initialErrorSignature,
                                isDownloading: isDownloading,
                                elapsedSinceStart: elapsed
                            ) {
                                throw ICloudDownloadError.failed(dlError.localizedDescription)
                            }
                        } else {
                            initialErrorSignature = nil
                        }
                    }
                }
                do {
                    try await Task.sleep(for: .milliseconds(120))
                } catch is CancellationError {
                    throw ICloudDownloadError.cancelled
                }
            }

            throw ICloudDownloadError.timedOut(logicalURL.lastPathComponent)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
