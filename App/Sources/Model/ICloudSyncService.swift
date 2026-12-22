// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// iCloud 云盘容器解析、后台实时元数据监听（NSMetadataQuery）、按需下载与本机副本清理服务：
//   · 严格在后台解析 `url(forUbiquityContainerIdentifier:)`，不阻塞主线程启动；
//   · 支持 App 内「使用iCloud云盘」总开关（关闭前经确认对本机副本执行 evict；打开以后要不要建「斟酌笔记」由上层问用户）；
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
    static let lastIdentityTokenDefaultsKey = "mdmde_lastUbiquityIdentityToken_v1"

    private(set) var state: ICloudAvailabilityState
    /// 用户在 App 设置中是否开启「使用iCloud云盘」（未手动配置过时按容器是否存在非空 `Documents/` 自动开启；手动关闭后持久记住）。
    private(set) var isUserEnabled: Bool
    /// 是否已有明确的用户选择（开启或关闭）；为 false 时首次启动会只读探测已有容器目录，绝不主动建空目录。
    private(set) var hasExplicitUserPreference: Bool
    /// 当前元数据查询是否已完成首次收集（用于区分「云端文件仍在同步中」与「外部已删除」）。
    private(set) var hasFinishedInitialGathering = false
    /// 是否启用了后台 `NSMetadataQuery`（单测里可关闭以同步驱动）。
    var monitorsMetadataQuery: Bool { startsMetadataQuery }
    /// 按规范化逻辑文件路径索引的实时同步可用性（由 `NSMetadataQuery` 维护，含展示状态、本地缺失判定与下载进度）。
    private(set) var metadataAvailabilityByPath: [String: ICloudItemAvailability] = [:]

    var onStateChanged: ((ICloudAvailabilityState) -> Void)?
    /// 检测到 Apple 账号切换或账号标识不可读时在状态更新前回调，便于上层同步冻结。
    var onIdentityDidChange: (() -> Void)?
    /// 冷启动时即发现与上次持久化的 Apple 账号不一致，用于清洗旧账号残留记录。
    var onColdStartAccountSwitch: ((_ previousAccount: Data, _ newAccount: Data) -> Void)?
    /// `NSMetadataQuery` 首次收集完成后回调。修复重构计划 3E-6 第 5 件以后没有人接：原来用来等初扫完成再自动补建「斟酌笔记」，
    /// 现在改成打开开关时问用户。
    var onInitialGatheringFinished: (() -> Void)?
    /// 云端文件元数据变化时防抖触发；`needsDiskRescan` 为 false 时表示仅进度/上传态变化，无需重扫磁盘。
    var onMetadataDidUpdate: (([String: ICloudItemAvailability], _ needsDiskRescan: Bool) -> Void)?

    private let explicitContainerIdentifier: String?
    private let startsMetadataQuery: Bool
    private let defaults: UserDefaults
    private let containerResolver: (@Sendable (String?) -> URL?)?
    private let identityTokenProvider: @Sendable () -> IdentityTokenBox
    private let identityDataProvider: @Sendable () -> Data?

    /// 最近一次真正读到的身份标识（读不出时为 nil）。
    private var lastIdentityData: Data?
    /// 最近一次已确认的非空身份标识：读不出期间绝不清空，供读回时分辨同一账号恢复还是换号（决定五7）。
    private var confirmedIdentityData: Data?
    private var resolveTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var pendingNeedsDiskRescan = false
    /// 锁存「首次元数据收集已完成」事件，避免 250ms 防抖被后续 DidUpdate 取消或后台暂停时吞掉 `onInitialGatheringFinished`。
    private var pendingInitialGatheringFinished = false
    private var deferredMetadataSnapshot: [String: ICloudItemAvailability]?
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
        identityTokenData: (@Sendable () -> Data?)? = nil,
        containerResolver: (@Sendable (String?) -> URL?)? = nil
    ) {
        self.explicitContainerIdentifier = containerIdentifier
        self.startsMetadataQuery = startsMetadataQuery
        self.defaults = defaults
        let storedPreference = defaults.object(forKey: Self.userEnabledDefaultsKey) as? Bool
        self.hasExplicitUserPreference = (storedPreference != nil)
        self.isUserEnabled = storedPreference ?? false
        // 未手动关闭时启动先进入 `.loading`：已显式开启则连接容器，未配置则只读探测是否已有非空 iCloud 文件夹
        self.state = (storedPreference == false) ? .disabledByUser : .loading
        let persisted = defaults.data(forKey: Self.lastIdentityTokenDefaultsKey)
        self.confirmedIdentityData = (persisted?.isEmpty == false) ? persisted : nil
        if let identityTokenData {
            self.identityDataProvider = {
                guard let data = identityTokenData(), !data.isEmpty else { return nil }
                return data
            }
            self.identityTokenProvider = {
                guard let data = identityTokenData(), !data.isEmpty else { return IdentityTokenBox(nil) }
                return IdentityTokenBox(data as NSData)
            }
        } else if let hasIdentityToken {
            let mockData = try? NSKeyedArchiver.archivedData(withRootObject: NSString(string: "mock-token"), requiringSecureCoding: true)
            self.identityDataProvider = {
                hasIdentityToken() ? mockData : nil
            }
            self.identityTokenProvider = {
                IdentityTokenBox(hasIdentityToken() ? NSString(string: "mock-token") : nil)
            }
        } else {
            self.identityDataProvider = {
                guard let token = FileManager.default.ubiquityIdentityToken else { return nil }
                return try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
            }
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

    func currentIdentityTokenData() -> Data? {
        identityDataProvider()
    }

    /// 供文档写盘协调区在后台线程复核实时 Apple 账号身份（不经过主线程通知队列）。
    var liveIdentityDataProvider: @Sendable () -> Data? {
        identityDataProvider
    }

    func start() {
        let liveData = identityDataProvider()
        let persistedData = confirmedIdentityData
        var changedSinceLastLaunch = false
        if let liveData, !liveData.isEmpty {
            recordConfirmedIdentity(liveData)
            if let persistedData, !persistedData.isEmpty, !SyncAccountIdentity.isSame(persistedData, liveData) {
                changedSinceLastLaunch = true
                onColdStartAccountSwitch?(persistedData, liveData)
            }
        }
        lastIdentityData = liveData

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
        refreshContainer(reportUnchanged: changedSinceLastLaunch)
    }

    func setUserEnabled(_ enabled: Bool) {
        hasExplicitUserPreference = true
        isUserEnabled = enabled
        defaults.set(enabled, forKey: Self.userEnabledDefaultsKey)
        refreshContainer()
    }

    /// 在驱逐本地副本前立即取消容器探测并停止后台元数据查询，避免关闭过程中继续触发重扫或转成 `.available`。
    func stopMetadataQueryImmediately() {
        resolveTask?.cancel()
        resolveTask = nil
        stopMetadataQuery()
    }

    /// `stopMetadataQueryImmediately()` 以后没有关成：接回被取消的探测，已经接上的只重新监听元数据。
    func resumeInterruptedConnection() {
        guard state.isAvailable else { return refreshContainer(reportUnchanged: true) }
        if startsMetadataQuery, !isMonitoringPaused { startMetadataQueryIfNeeded() }
    }

    /// 仅只读解析容器 `Documents/` 地址（不创建目录，供 `.loading` 期关闭驱逐或冷启动打开自家容器文件使用）。
    func resolveExistingContainerDocumentsURLReadOnly() async -> URL? {
        if let current = state.documentsURL {
            return current
        }
        let targetID = explicitContainerIdentifier ?? Self.defaultContainerIdentifier()
        let customResolver = containerResolver
        return await Task.detached(priority: .userInitiated) {
            let containerURL: URL?
            if let customResolver {
                containerURL = customResolver(targetID)
            } else {
                containerURL = FileManager.default.url(forUbiquityContainerIdentifier: targetID)
                    ?? FileManager.default.url(forUbiquityContainerIdentifier: nil)
            }
            guard let containerURL else { return nil }
            let docsURL = containerURL.appending(path: "Documents", directoryHint: .isDirectory)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: docsURL.path, isDirectory: &isDir), isDir.boolValue else {
                return nil
            }
            return docsURL
        }.value
    }

    /// 判断目录是否存在且至少含有一个可见项或合法 `.icloud` 占位符（只读探测，绝不建目录）。
    nonisolated static func hasNonEmptyICloudDocuments(at docsURL: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: docsURL.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        guard let entries = try? fm.contentsOfDirectory(
            at: docsURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return false
        }
        for item in entries {
            let name = item.lastPathComponent
            if name.hasPrefix(".") {
                let values = try? item.resourceValues(forKeys: [.isSymbolicLinkKey])
                if values?.isSymbolicLink != true,
                   ICloudPlaceholder.realFileName(fromPlaceholderName: name) != nil
                {
                    return true
                }
                continue
            }
            return true
        }
        return false
    }

    private func handleUbiquityIdentityDidChange() {
        let liveData = identityDataProvider()
        guard let liveData, !liveData.isEmpty else {
            // 读不出账号标识期间绝不清空已确认账号（决定五7），通知上层按不正常冻结。
            lastIdentityData = nil
            onIdentityDidChange?()
            refreshContainer(reportUnchanged: true)
            return
        }
        if let confirmed = confirmedIdentityData, !SyncAccountIdentity.isSame(confirmed, liveData) {
            // 确知切换到另一个 Apple 账号。
            lastIdentityData = liveData
            recordConfirmedIdentity(liveData)
            onIdentityDidChange?()
            refreshContainer(reportUnchanged: true)
            return
        }
        let wasUnreadable = (lastIdentityData == nil)
        lastIdentityData = liveData
        if confirmedIdentityData == nil {
            recordConfirmedIdentity(liveData)
        }
        refreshContainer(reportUnchanged: wasUnreadable)
    }

    /// KVS 报换号时核对一次云盘账号。冻不冻结只看实际读到的标识：没变就什么都不做，通知来几条、早到晚到都一样。
    /// 标识晚一步才变也不会写错：写入点核对实时账号，原件内容和上次读入的一样才写，变了以后另有身份通知。
    func recheckIdentity() {
        if let live = identityDataProvider(), !live.isEmpty,
           let last = lastIdentityData, SyncAccountIdentity.isSame(live, last),
           let confirmed = confirmedIdentityData, SyncAccountIdentity.isSame(live, confirmed) { return }
        handleUbiquityIdentityDidChange()
    }

    /// 恢复备份与重载核对须同时认得当前账号和已连接的账号，不能仅凭上次存下的标识。
    var connectedAccount: Data? {
        guard let live = identityDataProvider(), !live.isEmpty else { return nil }
        guard let last = lastIdentityData, SyncAccountIdentity.isSame(live, last) else { return nil }
        return live
    }

    /// 仅在读到非空身份标识时更新并持久化；读不出时保留旧记录（决定五7）。
    private func recordConfirmedIdentity(_ data: Data) {
        guard !data.isEmpty else { return }
        confirmedIdentityData = data
        defaults.set(data, forKey: Self.lastIdentityTokenDefaultsKey)
    }

    func refreshContainer(reportUnchanged: Bool = false) {
        resolveTask?.cancel()
        // 切换账号或重新连接时先彻底停掉旧 NSMetadataQuery，避免继续监听旧账号容器
        stopMetadataQuery()
        metadataAvailabilityByPath = [:]

        let liveData = identityDataProvider()
        if let liveData, !liveData.isEmpty {
            let switchedFromConfirmed = confirmedIdentityData.map { !SyncAccountIdentity.isSame($0, liveData) } ?? false
            lastIdentityData = liveData
            if confirmedIdentityData == nil || switchedFromConfirmed {
                recordConfirmedIdentity(liveData)
            }
        } else {
            lastIdentityData = nil
            updateState(.unavailable(.notSignedIn), reportUnchanged: reportUnchanged)
            return
        }

        // 换号后即使仍是未登录或手动关闭，也要通知上层这次容器切换已经落定。
        // 不自动打开，也不触碰容器。
        if hasExplicitUserPreference && !isUserEnabled {
            updateState(.disabledByUser, reportUnchanged: reportUnchanged)
            return
        }

        let isAutoDetectProbe = !hasExplicitUserPreference
        updateState(.loading)
        let targetID = explicitContainerIdentifier ?? Self.defaultContainerIdentifier()
        let customResolver = containerResolver

        resolveTask = Task { [weak self] in
            enum ProbeResult: Sendable {
                case available(URL)
                case noExistingFolder
                case containerUnavailable
            }

            // 取容器地址和协调着建目录都可能等很久
            let probeResult = await FileCoordination.offPool { () -> ProbeResult in
                let containerURL: URL?
                if let customResolver {
                    containerURL = customResolver(targetID)
                } else {
                    containerURL = FileManager.default.url(forUbiquityContainerIdentifier: targetID)
                        ?? FileManager.default.url(forUbiquityContainerIdentifier: nil)
                }
                guard let containerURL else { return .containerUnavailable }
                let docsURL = containerURL.appending(path: "Documents", directoryHint: .isDirectory)
                if isAutoDetectProbe {
                    // 未手动配置过时仅只读探测：已有非空 iCloud 文件夹才自动开启，绝不提前创建空目录污染「文件」App
                    return Self.hasNonEmptyICloudDocuments(at: docsURL) ? .available(docsURL) : .noExistingFolder
                }
                if !FileManager.default.fileExists(atPath: docsURL.path) {
                    var coordError: NSError?
                    NSFileCoordinator().coordinate(writingItemAt: docsURL, options: .forMerging, error: &coordError) { coordinated in
                        try? FileManager.default.createDirectory(at: coordinated, withIntermediateDirectories: true)
                    }
                }
                return .available(docsURL)
            }

            guard !Task.isCancelled, let self else { return }
            if self.hasExplicitUserPreference && !self.isUserEnabled {
                self.updateState(.disabledByUser)
                return
            }
            switch probeResult {
            case .available(let docsURL):
                if isAutoDetectProbe {
                    // 探测到已有非空 iCloud 文件夹：自动开启并记住（用户日后可随时手动关闭）
                    self.isUserEnabled = true
                    self.hasExplicitUserPreference = true
                    self.defaults.set(true, forKey: Self.userEnabledDefaultsKey)
                }
                self.updateState(.available(documentsURL: docsURL))
                if self.startsMetadataQuery && !self.isMonitoringPaused {
                    self.startMetadataQueryIfNeeded()
                }
            case .noExistingFolder:
                self.isUserEnabled = false
                self.updateState(.disabledByUser)
            case .containerUnavailable:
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
            let liveData = identityDataProvider()
            if liveData == nil
                || (confirmedIdentityData != nil && !SyncAccountIdentity.isSame(confirmedIdentityData!, liveData!))
            {
                handleUbiquityIdentityDidChange()
                return
            }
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
            if let deferred = deferredMetadataSnapshot {
                deferredMetadataSnapshot = nil
                let shouldRescan = pendingNeedsDiskRescan
                pendingNeedsDiskRescan = false
                let fireInitialGather = pendingInitialGatheringFinished
                pendingInitialGatheringFinished = false
                metadataAvailabilityByPath = deferred
                if fireInitialGather {
                    hasFinishedInitialGathering = true
                    onInitialGatheringFinished?()
                }
                onMetadataDidUpdate?(deferred, shouldRescan)
            } else if pendingInitialGatheringFinished {
                pendingInitialGatheringFinished = false
                hasFinishedInitialGathering = true
                onInitialGatheringFinished?()
            }
        } else if !state.isLoading && (!state.isDisabledByUser || !hasExplicitUserPreference) {
            // 用户可能刚去系统设置里打开了 iCloud 开关，或在别的设备/「文件」App 新建了 iCloud 文件夹，回到前台再探一次
            refreshContainer()
        } else if state.isDisabledByUser && identityTokenProvider().token == nil {
            // 后台退出 Apple 账号且未收到通知时，及时反映为未登录
            updateState(.unavailable(.notSignedIn))
        }
    }

    private func updateState(_ newState: ICloudAvailabilityState, reportUnchanged: Bool = false) {
        guard state != newState || reportUnchanged else { return }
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
        // 仅监听专属容器 Documents 作用域（外部云盘已明确禁止直接接入）
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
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
                self.scheduleMetadataDelivery(computed, needsDiskRescan: true, marksInitialGatheringFinished: true)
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
                self.scheduleMetadataDelivery(computed, needsDiskRescan: needsRescan, marksInitialGatheringFinished: false)
            }
        }
        queryObservers = [finishObs, updateObs]
        metadataQuery = box
        queryQueue.addOperation { [weak self] in
            let started = box.query.start()
            if !started {
                Task { @MainActor [weak self] in
                    guard let self, self.metadataQuery === box else { return }
                    self.stopMetadataQuery()
                }
            }
        }
    }

    private func stopMetadataQuery() {
        debounceTask?.cancel()
        debounceTask = nil
        pendingNeedsDiskRescan = false
        pendingInitialGatheringFinished = false
        deferredMetadataSnapshot = nil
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

    /// 也供测试直接交付（模拟器里没有真的元数据查询结果）。
    func scheduleMetadataDelivery(
        _ computed: [String: ICloudItemAvailability],
        needsDiskRescan: Bool,
        marksInitialGatheringFinished: Bool
    ) {
        let structuralOrCompletionChanged: Bool = {
            if needsDiskRescan { return true }
            if computed.count != metadataAvailabilityByPath.count { return true }
            for (key, next) in computed {
                guard let old = metadataAvailabilityByPath[key] else { return true }
                // 任何影响磁盘缓存合并的终态或关键状态跳变（上传完成、下载完成、错误恢复、冲突变化、本地缺失翻转）都触发重扫，
                // 避免旧的 diskAvailability 压过最新元数据造成徽标卡死；纯百分比推进仍不触发全盘重扫
                if old.isMissingLocalContent != next.isMissingLocalContent
                    || (old.syncStatus == .hasConflict) != (next.syncStatus == .hasConflict)
                    || (old.syncStatus != next.syncStatus && (next.syncStatus == .current || old.syncStatus == .error || next.syncStatus == .error || old.syncStatus == .outdated || next.syncStatus == .outdated))
                {
                    return true
                }
            }
            return false
        }()

        if structuralOrCompletionChanged {
            pendingNeedsDiskRescan = true
        }
        if marksInitialGatheringFinished {
            pendingInitialGatheringFinished = true
        }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            if self.isMonitoringPaused {
                self.deferredMetadataSnapshot = computed
                return
            }
            let shouldRescan = self.pendingNeedsDiskRescan
            self.pendingNeedsDiskRescan = false
            let fireInitialGather = self.pendingInitialGatheringFinished
            self.pendingInitialGatheringFinished = false
            self.deferredMetadataSnapshot = nil
            self.metadataAvailabilityByPath = computed
            if fireInitialGather {
                self.hasFinishedInitialGathering = true
                self.onInitialGatheringFinished?()
            }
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
        // 统一剥离 Darwin `/private/var` 前缀：对尚未落盘的 `.icloud` 占位符，`resolvingSymlinksInPath()` 会保留 `/private/var`，
        // 而已落盘文件会剥成 `/var`，必须归一化保证真机上的字典键始终一致
        ICloudWorkspaceRules.normalizeFilePath(
            url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        )
    }

    /// 仅清理已上传至云端的本机下载副本（`evictUbiquitousItem`），绝不删除云端文件，也不驱逐尚未上传完成、有冲突或上传出错的改动。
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
            .ubiquitousItemHasUnresolvedConflictsKey,
            .ubiquitousItemUploadingErrorKey,
        ]
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return }

        var targets: [URL] = []
        for case let itemURL as URL in enumerator {
            guard let values = try? freshURL(itemURL).resourceValues(forKeys: Set(keys)) else { continue }
            if values.isSymbolicLink == true { continue }
            if values.isPackage == true {
                enumerator.skipDescendants()
            } else if values.isDirectory == true {
                continue
            }
            // 仅在明确确认已安全上传、未在上传、无冲突且无上传错时才驱逐本地副本（绝不把 nil 当成已上传）
            guard values.ubiquitousItemIsUploaded == true else { continue }
            if values.ubiquitousItemIsUploading == true { continue }
            if values.ubiquitousItemHasUnresolvedConflicts == true { continue }
            if values.ubiquitousItemUploadingError != nil { continue }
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

    nonisolated private static func isNonSymlinkExistingFile(_ url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return false }
        let values = try? freshURL(url).resourceValues(forKeys: [.isSymbolicLinkKey])
        return values?.isSymbolicLink != true
    }

    /// 实时查询某个逻辑文件在磁盘上的可用性（同时检查真实路径与同目录 `.文件名.icloud` 非符号链接占位符）。
    nonisolated static func diskAvailability(
        forLogicalURL logicalURL: URL,
        placeholderURL: URL? = nil,
        useCachedValues: Bool = false
    ) -> ICloudItemAvailability {
        let fm = FileManager.default
        if fm.fileExists(atPath: logicalURL.path) {
            return availability(forDiskURL: logicalURL, isPlaceholder: false, useCachedValues: useCachedValues)
        }
        if let placeholderURL, isNonSymlinkExistingFile(placeholderURL) {
            return availability(forDiskURL: placeholderURL, isPlaceholder: true, useCachedValues: false)
        }
        let candidatePlaceholder = ICloudPlaceholder.placeholderURL(forRealURL: logicalURL)
        if isNonSymlinkExistingFile(candidatePlaceholder) {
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

    /// 非阻塞触发下载（用于打开 `.downloaded` 过期文件、重试出错项或回到前台催促系统拉取云端更新）。
    nonisolated static func triggerDownloadIfNeeded(at logicalURL: URL, placeholderURL: URL? = nil) {
        let fm = FileManager.default
        if let placeholderURL, isNonSymlinkExistingFile(placeholderURL) {
            try? fm.startDownloadingUbiquitousItem(at: placeholderURL)
            return
        }
        let detectedPlaceholder = ICloudPlaceholder.placeholderURL(forRealURL: logicalURL)
        if !fm.fileExists(atPath: logicalURL.path), isNonSymlinkExistingFile(detectedPlaceholder) {
            try? fm.startDownloadingUbiquitousItem(at: detectedPlaceholder)
            return
        }
        guard fm.fileExists(atPath: logicalURL.path) else { return }
        let availability = availability(forDiskURL: logicalURL, isPlaceholder: false)
        if availability.canRequestDownload {
            try? fm.startDownloadingUbiquitousItem(at: logicalURL)
        }
    }

    nonisolated private static func isStaleDownloadedCopy(at url: URL) -> Bool {
        let values = try? freshURL(url).resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        return values?.ubiquitousItemDownloadingStatus == .downloaded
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
                if let placeholderURL, isNonSymlinkExistingFile(placeholderURL) {
                    return placeholderURL
                }
                let candidate = ICloudPlaceholder.placeholderURL(forRealURL: logicalURL)
                return isNonSymlinkExistingFile(candidate) ? candidate : nil
            }()

            let initialAvailability = diskAvailability(forLogicalURL: logicalURL, placeholderURL: detectedPlaceholder)
            let isStaleCopy = fm.fileExists(atPath: logicalURL.path) && isStaleDownloadedCopy(at: logicalURL)
            if !initialAvailability.isMissingLocalContent {
                if isStaleCopy || (waitForCurrent && initialAvailability.canRequestDownload) {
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
                    // 若正好在触发瞬间已完成替换且本地已有实体最新内容，继续核对真实文件
                    let recheck = diskAvailability(forLogicalURL: logicalURL, placeholderURL: detectedPlaceholder)
                    let recheckStale = fm.fileExists(atPath: logicalURL.path) && isStaleDownloadedCopy(at: logicalURL)
                    if recheck.isMissingLocalContent || (waitForCurrent && (recheckStale || recheck.canRequestDownload)) {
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
            var missingOnDiskSince: Date?

            while Date() < min(inactivityDeadline, hardDeadline) {
                if Task.isCancelled {
                    throw ICloudDownloadError.cancelled
                }
                let now = Date()
                let elapsed = now.timeIntervalSince(startDate)
                if fm.fileExists(atPath: logicalURL.path) {
                    missingOnDiskSince = nil
                    // 每次轮询必须清除 URL 缓存；仅当 resourceValues 实际成功返回时才判断完成，避免瞬时 IPC 失败误判为已下载
                    if let values = try? freshURL(logicalURL).resourceValues(forKeys: pollKeys) {
                        let isDownloading = values.ubiquitousItemIsDownloading == true
                        if let size = values.fileSize, size != lastObservedSize {
                            lastObservedSize = size
                            inactivityDeadline = now.addingTimeInterval(timeoutSeconds)
                        }
                        if isDownloading {
                            initialErrorSignature = nil
                            // `.icloud` 占位符与 dataless 文件下载期间 fileSize 往往不变，系统报告仍在下载时按活跃窗口续期（受 hardDeadline 封顶）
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
                } else if let detectedPlaceholder, isNonSymlinkExistingFile(detectedPlaceholder) {
                    missingOnDiskSince = nil
                    if let values = try? freshURL(detectedPlaceholder).resourceValues(forKeys: pollKeys) {
                        let isDownloading = values.ubiquitousItemIsDownloading == true
                        if let size = values.fileSize, size != lastObservedSize {
                            lastObservedSize = size
                            inactivityDeadline = now.addingTimeInterval(timeoutSeconds)
                        }
                        if isDownloading {
                            initialErrorSignature = nil
                            // `.icloud` 占位符与 dataless 文件下载期间 fileSize 往往不变，系统报告仍在下载时按活跃窗口续期（受 hardDeadline 封顶）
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
                } else {
                    // 占位符与真实文件均不在磁盘上：给原子替换留 1.5 秒宽限，超时即快速报缺失不再空等 30 秒
                    if let since = missingOnDiskSince {
                        if now.timeIntervalSince(since) >= 1.5 {
                            throw ICloudDownloadError.failed("文件在云端已被移动或删除")
                        }
                    } else {
                        missingOnDiskSince = now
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
