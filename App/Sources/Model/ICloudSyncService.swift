// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// iCloud 云盘容器解析、实时元数据监听（NSMetadataQuery）与按需下载服务：
//   · 严格在后台解析 `url(forUbiquityContainerIdentifier:)`，不阻塞主线程启动；
//   · 同时监听专属容器与可访问的外部 iCloud 文件夹，汇总下载/上传/冲突状态；
//   · 兼容 File Provider dataless 文件与 `.文件名.icloud` 占位符，以及 iOS 18.4+ 已下载但滞后（`.downloaded`）的主动刷新；
//   · 监听 `NSUbiquityIdentityDidChange`，切换账号或系统开关时自动重连或降级。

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

    var statusLabel: String {
        switch self {
        case .loading: "正在连接…"
        case .available: "已开启"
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

/// 管理专属 iCloud 容器的可用状态与 `NSMetadataQuery` 实时变化监听。
final class ICloudSyncService {
    static let officialContainerIdentifier = "iCloud.io.github.mr-drinking.mdmde"

    private(set) var state: ICloudAvailabilityState = .loading
    /// 按规范化逻辑文件路径索引的实时同步状态（由 `NSMetadataQuery` 维护）。
    private(set) var metadataStatusByPath: [String: ICloudItemSyncStatus] = [:]

    var onStateChanged: ((ICloudAvailabilityState) -> Void)?
    /// 云端文件新增、删除、改名或下载/冲突状态变化时防抖触发。
    var onMetadataDidUpdate: (([String: ICloudItemSyncStatus]) -> Void)?

    private let explicitContainerIdentifier: String?
    private let startsMetadataQuery: Bool
    private let containerResolver: (@Sendable (String?) -> URL?)?
    private let hasIdentityToken: @Sendable () -> Bool

    private var resolveTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var metadataQuery: NSMetadataQuery?
    private var identityObserver: NSObjectProtocol?
    private var queryObservers: [NSObjectProtocol] = []
    private var isMonitoringPaused = false

    init(
        containerIdentifier: String? = nil,
        startsMetadataQuery: Bool = true,
        hasIdentityToken: @escaping @Sendable () -> Bool = { FileManager.default.ubiquityIdentityToken != nil },
        containerResolver: (@Sendable (String?) -> URL?)? = nil
    ) {
        self.explicitContainerIdentifier = containerIdentifier
        self.startsMetadataQuery = startsMetadataQuery
        self.hasIdentityToken = hasIdentityToken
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
        metadataQuery?.stop()
    }

    func start() {
        if identityObserver == nil {
            identityObserver = NotificationCenter.default.addObserver(
                forName: .NSUbiquityIdentityDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshContainer()
                }
            }
        }
        refreshContainer()
    }

    func refreshContainer() {
        resolveTask?.cancel()
        if !hasIdentityToken() {
            stopMetadataQuery()
            metadataStatusByPath = [:]
            updateState(.unavailable(.notSignedIn))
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
            if let docsURL = resolvedDocsURL {
                self.updateState(.available(documentsURL: docsURL))
                if self.startsMetadataQuery && !self.isMonitoringPaused {
                    self.startMetadataQueryIfNeeded()
                }
            } else {
                self.stopMetadataQuery()
                self.metadataStatusByPath = [:]
                self.updateState(.unavailable(.containerUnavailable))
            }
        }
    }

    func pauseMonitoring() {
        isMonitoringPaused = true
        metadataQuery?.disableUpdates()
    }

    func resumeMonitoring() {
        isMonitoringPaused = false
        if state.isAvailable {
            if let query = metadataQuery {
                query.enableUpdates()
            } else if startsMetadataQuery {
                startMetadataQueryIfNeeded()
            }
        } else if !state.isLoading {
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

    // MARK: - NSMetadataQuery 实时监控

    private func startMetadataQueryIfNeeded() {
        guard metadataQuery == nil else { return }
        let query = NSMetadataQuery()
        query.searchScopes = [
            NSMetadataQueryUbiquitousDocumentsScope,
            NSMetadataQueryAccessibleUbiquitousExternalDocumentsScope,
        ]
        query.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
        query.notificationBatchingInterval = 0.5

        let nc = NotificationCenter.default
        let finishObs = nc.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: query,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.processMetadataQueryResults()
            }
        }
        let updateObs = nc.addObserver(
            forName: .NSMetadataQueryDidUpdate,
            object: query,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.processMetadataQueryResults()
            }
        }
        queryObservers = [finishObs, updateObs]
        metadataQuery = query
        query.start()
    }

    private func stopMetadataQuery() {
        debounceTask?.cancel()
        debounceTask = nil
        for observer in queryObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        queryObservers.removeAll()
        metadataQuery?.stop()
        metadataQuery = nil
    }

    private func processMetadataQueryResults() {
        guard let query = metadataQuery else { return }
        query.disableUpdates()
        var nextStatus: [String: ICloudItemSyncStatus] = [:]
        if let items = query.results as? [NSMetadataItem] {
            nextStatus.reserveCapacity(items.count)
            for item in items {
                guard let rawURL = item.value(forAttribute: NSMetadataItemURLKey) as? URL else { continue }
                let logical = ICloudPlaceholder.logicalURL(fromDiskURL: rawURL)
                let key = Self.normalizedPathKey(for: logical)
                let status = Self.status(from: item)
                if let existing = nextStatus[key] {
                    nextStatus[key] = ICloudItemSyncStatus.merged(existing, status)
                } else {
                    nextStatus[key] = status
                }
            }
        }
        if !isMonitoringPaused {
            query.enableUpdates()
        }

        metadataStatusByPath = nextStatus
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.onMetadataDidUpdate?(self.metadataStatusByPath)
        }
    }

    private static func status(from item: NSMetadataItem) -> ICloudItemSyncStatus {
        if (item.value(forAttribute: NSMetadataUbiquitousItemHasUnresolvedConflictsKey) as? Bool) == true {
            return .hasConflict
        }
        if item.value(forAttribute: NSMetadataUbiquitousItemDownloadingErrorKey) != nil
            || item.value(forAttribute: NSMetadataUbiquitousItemUploadingErrorKey) != nil
        {
            return .error
        }
        if (item.value(forAttribute: NSMetadataUbiquitousItemIsDownloadingKey) as? Bool) == true {
            return .downloading
        }
        if let dlStatus = item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String {
            if dlStatus == NSMetadataUbiquitousItemDownloadingStatusNotDownloaded {
                return .notDownloaded
            }
            if dlStatus == NSMetadataUbiquitousItemDownloadingStatusDownloaded {
                return .outdated
            }
        }
        if (item.value(forAttribute: NSMetadataUbiquitousItemIsUploadingKey) as? Bool) == true {
            return .uploading
        }
        return .current
    }

    // MARK: - 磁盘状态读取与按需下载（任何线程可调用）

    nonisolated static func normalizedPathKey(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
    }

    nonisolated static func syncStatus(forDiskURL diskURL: URL, isPlaceholder: Bool) -> ICloudItemSyncStatus {
        let keys: Set<URLResourceKey> = [
            .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemIsDownloadingKey,
            .ubiquitousItemIsUploadingKey,
            .ubiquitousItemHasUnresolvedConflictsKey,
            .ubiquitousItemDownloadingErrorKey,
            .ubiquitousItemUploadingErrorKey,
        ]
        guard let values = try? diskURL.resourceValues(forKeys: keys) else {
            return isPlaceholder ? .notDownloaded : .current
        }
        if values.ubiquitousItemHasUnresolvedConflicts == true {
            return .hasConflict
        }
        if values.ubiquitousItemDownloadingError != nil || values.ubiquitousItemUploadingError != nil {
            return .error
        }
        if values.ubiquitousItemIsDownloading == true {
            return .downloading
        }
        if let dlStatus = values.ubiquitousItemDownloadingStatus {
            if dlStatus == .notDownloaded {
                return .notDownloaded
            }
            if dlStatus == .downloaded {
                return .outdated
            }
        } else if isPlaceholder {
            return .notDownloaded
        }
        if values.ubiquitousItemIsUploading == true {
            return .uploading
        }
        return .current
    }

    /// 非阻塞触发下载（用于打开 `.downloaded` 过期文件或回到前台催促系统拉取云端更新）。
    nonisolated static func triggerDownloadIfNeeded(at logicalURL: URL, placeholderURL: URL? = nil) {
        let fm = FileManager.default
        if let placeholderURL, fm.fileExists(atPath: placeholderURL.path) {
            try? fm.startDownloadingUbiquitousItem(at: placeholderURL)
            return
        }
        guard fm.fileExists(atPath: logicalURL.path) else { return }
        let status = syncStatus(forDiskURL: logicalURL, isPlaceholder: false)
        if status.needsDownload {
            try? fm.startDownloadingUbiquitousItem(at: logicalURL)
        }
    }

    /// 确保云端文件已下载到本地；如果本来已在本地且可读则直接返回。支持 Swift Task 取消与超时控制。
    nonisolated static func ensureDownloaded(
        at logicalURL: URL,
        placeholderURL: URL? = nil,
        timeoutSeconds: TimeInterval = 30
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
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

            let realExists = fm.fileExists(atPath: logicalURL.path)
            if realExists {
                let status = syncStatus(forDiskURL: logicalURL, isPlaceholder: false)
                if !status.isCloudOnly {
                    if status == .outdated {
                        try? fm.startDownloadingUbiquitousItem(at: logicalURL)
                    }
                    return logicalURL
                }
            }

            let downloadTarget = detectedPlaceholder ?? logicalURL
            do {
                try fm.startDownloadingUbiquitousItem(at: downloadTarget)
            } catch {
                // 若正好在触发瞬间已完成替换，继续核对真实文件
                if !fm.fileExists(atPath: logicalURL.path) {
                    throw ICloudDownloadError.failed(error.localizedDescription)
                }
            }

            let deadline = Date().addingTimeInterval(timeoutSeconds)
            let keys: Set<URLResourceKey> = [
                .ubiquitousItemDownloadingStatusKey,
                .ubiquitousItemDownloadingErrorKey,
            ]
            while Date() < deadline {
                if Task.isCancelled {
                    throw ICloudDownloadError.cancelled
                }
                if fm.fileExists(atPath: logicalURL.path) {
                    let values = try? logicalURL.resourceValues(forKeys: keys)
                    if let dlError = values?.ubiquitousItemDownloadingError {
                        throw ICloudDownloadError.failed(dlError.localizedDescription)
                    }
                    let status = values?.ubiquitousItemDownloadingStatus
                    if status == nil || status == .current || status == .downloaded {
                        return logicalURL
                    }
                } else if let detectedPlaceholder, fm.fileExists(atPath: detectedPlaceholder.path) {
                    let values = try? detectedPlaceholder.resourceValues(forKeys: keys)
                    if let dlError = values?.ubiquitousItemDownloadingError {
                        throw ICloudDownloadError.failed(dlError.localizedDescription)
                    }
                }
                try await Task.sleep(for: .milliseconds(120))
            }

            throw ICloudDownloadError.timedOut(logicalURL.lastPathComponent)
        }.value
    }
}
