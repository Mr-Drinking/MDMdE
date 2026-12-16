// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// iCloud 文件的同步状态表（修复重构计划 3E-3，从 App 的 WorkspaceStore 里收出来）。
// 原来是 WorkspaceStore 上七个各自存着的属性，文件夹的汇总靠各处记得在改完以后重算。现在收在一个值里：
// 只能经下面几个方法改，每个方法改完都在同一步里把汇总重算好。

import Foundation

/// 工作区里各个文件现在同步到哪一步、哪些文件夹里还有没下完的，合在一个值里。
///
/// 消息从三处来：
///   · 扫描磁盘得到的（`replaceScanResults`）：有哪些文件，哪些在磁盘上只是 `.名字.icloud` 占位，磁盘属性给出的状态；
///   · 系统的实时元数据查询报上来的（`replaceMetadata`、`removeAllMetadata`）；
///   · App 自己发起的下载的经过（`downloadDidStart`，`downloadDidSucceed` 或 `downloadDidFail`，`downloadDidEnd`）。
///
/// 文件的状态是查的时候现合的（`fileAvailability`）；文件夹的汇总存着（`folderAvailability`），上面任何一样变了都重算，
/// 所以读到的汇总总是等于这时它下面各个文件的状态合起来。
///
/// 路径都是工作区的逻辑路径（`iCloud:随笔/甲.md`）。实时元数据按另一种键记（规范化的磁盘路径），
/// 逻辑路径和这种键的对应由扫描给出。
public struct ICloudItemStatusTable: Equatable, Sendable {
    // 扫描结果，整份换上
    private var files: Set<String> = []
    private var placeholderURLByLogicalPath: [String: URL] = [:]
    /// 只记不是「本机已是最新」的文件；下载成功、失败和收到元数据时逐条改。
    private var diskAvailabilityByLogicalPath: [String: ICloudItemAvailability] = [:]
    private var metadataKeyByLogicalPath: [String: String] = [:]
    // 实时元数据，按元数据的键记
    private var metadataAvailabilityByKey: [String: ICloudItemAvailability] = [:]
    // App 发起、还没撤下的下载
    private var activeDownloadPaths: Set<String> = []
    // 文件夹的汇总，由 `rebuildFolderSummary` 整份重算
    private var folderSyncStatusByPath: [String: ICloudItemSyncStatus] = [:]
    private var foldersWithDownloadableItems: Set<String> = []

    public init() {}

    // MARK: - 扫描

    /// 换上一次扫描的结果。正在进行的下载和实时元数据不动：它们不是扫出来的。
    /// - Parameters:
    ///   - files: 索引里所有文件的逻辑路径。汇总只算这里面有的。
    ///   - placeholderURLs: 在磁盘上还是占位文件的那些，逻辑路径对占位文件的地址。
    ///   - diskAvailability: 磁盘属性给出的状态，只含不是「本机已是最新」的文件。
    ///   - metadataKeys: 逻辑路径对实时元数据的键。只有 iCloud 容器里的文件有。
    public mutating func replaceScanResults(
        files: Set<String>,
        placeholderURLs: [String: URL],
        diskAvailability: [String: ICloudItemAvailability],
        metadataKeys: [String: String]
    ) {
        self.files = files
        placeholderURLByLogicalPath = placeholderURLs
        diskAvailabilityByLogicalPath = diskAvailability
        metadataKeyByLogicalPath = metadataKeys
        rebuildFolderSummary()
    }

    // MARK: - 实时元数据

    /// 换上实时元数据查询报来的整份状态（按元数据的键）。
    ///
    /// 元数据明确报了「已是最新、内容齐全」的文件，磁盘那边留着的「上传中」「云端有更新」「出错」是旧的，一并清掉，
    /// 不然徽标会卡在那里直到下一次扫描。磁盘那边记着缺内容的不清。
    public mutating func replaceMetadata(_ availabilities: [String: ICloudItemAvailability]) {
        metadataAvailabilityByKey = availabilities
        let stalePaths = diskAvailabilityByLogicalPath.compactMap { logicalPath, onDisk -> String? in
            guard onDisk.syncStatus == .uploading || onDisk.syncStatus == .outdated || onDisk.syncStatus == .error,
                  !onDisk.isMissingLocalContent,
                  let key = metadataKeyByLogicalPath[logicalPath],
                  let live = availabilities[key],
                  live.syncStatus == .current,
                  !live.isMissingLocalContent
            else { return nil }
            return logicalPath
        }
        for logicalPath in stalePaths {
            diskAvailabilityByLogicalPath.removeValue(forKey: logicalPath)
        }
        rebuildFolderSummary()
    }

    /// 容器不可用了：实时元数据全部作废，等查询重新报上来。
    public mutating func removeAllMetadata() {
        metadataAvailabilityByKey.removeAll()
        rebuildFolderSummary()
    }

    // MARK: - App 发起的下载

    /// 给这个文件发起了一次下载。从现在到 `downloadDidEnd`，它算在下载中，不管磁盘和元数据怎么说。
    public mutating func downloadDidStart(at logicalPath: String) {
        activeDownloadPaths.insert(logicalPath)
        rebuildFolderSummary()
    }

    /// 下载成功了。不等下一次扫描和元数据刷新：占位的记录、磁盘那边的旧状态马上取下，
    /// 元数据里还说它缺内容、下载中、出错或云端有更新的，先当成已是最新。别的状态（上传中、有冲突）留着。
    /// 这一步以后它仍然算在下载中，直到 `downloadDidEnd`（中间可能隔着一次重新扫描）。
    public mutating func downloadDidSucceed(at logicalPath: String) {
        diskAvailabilityByLogicalPath.removeValue(forKey: logicalPath)
        placeholderURLByLogicalPath.removeValue(forKey: logicalPath)
        if let key = metadataKeyByLogicalPath[logicalPath],
           let live = metadataAvailabilityByKey[key],
           live.isMissingLocalContent || live.syncStatus == .downloading || live.syncStatus == .error || live.syncStatus == .outdated
        {
            metadataAvailabilityByKey[key] = .localCurrent
        }
        rebuildFolderSummary()
    }

    /// 下载没成。在磁盘那边记下结果：
    ///   · 出错的记「出错」，可以重试；
    ///   · 被取消的不算出错，回到下载以前的样子：本机没有内容的是「未下载」，有旧的一份的是「云端有更新」，都可以再下；
    ///     本机那一份本来就是最新的，记「已是最新」。
    /// 这一步以后它仍然算在下载中，直到 `downloadDidEnd`。
    /// - Parameter availabilityOnDisk: 现在去磁盘上查这个文件的状态；索引里已经没有它的地址时交回 nil，当作本机没有内容。
    ///   表里记着它是占位文件时不调用（占位文件还在，本机就没有内容）。
    public mutating func downloadDidFail(
        at logicalPath: String,
        wasCancelled: Bool,
        availabilityOnDisk: () -> ICloudItemAvailability?
    ) {
        let missingLocally = ICloudItemAvailability(syncStatus: .notDownloaded, isMissingLocalContent: true, canRequestDownload: true)
        let onDisk = placeholderURLByLogicalPath[logicalPath] != nil ? missingLocally : (availabilityOnDisk() ?? missingLocally)
        let stillMissingLocally = onDisk.isMissingLocalContent
        let statusAfterCancel: ICloudItemSyncStatus = stillMissingLocally
            ? .notDownloaded
            : (onDisk.syncStatus == .outdated ? .outdated : .current)
        diskAvailabilityByLogicalPath[logicalPath] = ICloudItemAvailability(
            syncStatus: wasCancelled ? statusAfterCancel : .error,
            isMissingLocalContent: stillMissingLocally,
            canRequestDownload: !wasCancelled || stillMissingLocally || statusAfterCancel == .outdated,
            downloadProgress: nil
        )
        rebuildFolderSummary()
    }

    /// 这个文件的下载撤下了（成功、失败之后）。它不再算在下载中，状态回到磁盘和元数据说的。
    public mutating func downloadDidEnd(at logicalPath: String) {
        activeDownloadPaths.remove(logicalPath)
        rebuildFolderSummary()
    }

    // MARK: - 查询

    /// 一个文件现在的状态：磁盘扫到的和实时元数据报的合起来；App 正在下它的话一律是下载中，不能再点「立即下载」。
    /// 表里没有记录的文件（普通的本机文件）是 `.localCurrent`。
    public func fileAvailability(for logicalPath: String) -> ICloudItemAvailability {
        let onDisk = diskAvailabilityByLogicalPath[logicalPath] ?? .localCurrent
        let combined: ICloudItemAvailability
        if let key = metadataKeyByLogicalPath[logicalPath],
           let live = metadataAvailabilityByKey[key]
        {
            combined = ICloudItemAvailability.merged(onDisk, live)
        } else {
            combined = onDisk
        }
        if activeDownloadPaths.contains(logicalPath) {
            return ICloudItemAvailability(
                syncStatus: .downloading,
                isMissingLocalContent: combined.isMissingLocalContent || placeholderURLByLogicalPath[logicalPath] != nil,
                canRequestDownload: false,
                downloadProgress: combined.downloadProgress
            )
        }
        return combined
    }

    /// 一个文件夹的汇总：它下面（各级）文件的状态里最要紧的那一个，和里面有没有可以「立即下载」的文件。
    /// 文件夹自己没有「缺内容」和进度。
    public func folderAvailability(for logicalPath: String) -> ICloudItemAvailability {
        ICloudItemAvailability(
            syncStatus: folderSyncStatusByPath[logicalPath] ?? .current,
            isMissingLocalContent: false,
            canRequestDownload: foldersWithDownloadableItems.contains(logicalPath),
            downloadProgress: nil
        )
    }

    /// 这个文件在磁盘上还是占位文件的话，占位文件的地址。下载成功以后马上是 nil，不等下一次扫描。
    public func placeholderURL(for logicalPath: String) -> URL? {
        placeholderURLByLogicalPath[logicalPath]
    }

    // MARK: - 文件夹的汇总

    private mutating func rebuildFolderSummary() {
        var statusByFolder: [String: ICloudItemSyncStatus] = [:]
        var downloadableFolders: Set<String> = []

        // 只过可能不是「已是最新」的文件：普通的本机文件不在这几张表里，不用一个个看
        var candidatePaths = Set(diskAvailabilityByLogicalPath.keys)
        candidatePaths.formUnion(activeDownloadPaths)
        candidatePaths.formUnion(placeholderURLByLogicalPath.keys)
        if !metadataAvailabilityByKey.isEmpty {
            for (logicalPath, key) in metadataKeyByLogicalPath {
                if let live = metadataAvailabilityByKey[key],
                   live.syncStatus != .current || live.isMissingLocalContent || live.canRequestDownload
                {
                    candidatePaths.insert(logicalPath)
                }
            }
        }

        for path in candidatePaths where files.contains(path) {
            let availability = fileAvailability(for: path)
            let status = availability.syncStatus
            let canDownload = availability.canRequestDownload || availability.isMissingLocalContent
            guard status != .current || canDownload else { continue }
            for ancestor in WorkspacePath.ancestors(of: path) {
                if status != .current {
                    statusByFolder[ancestor] = statusByFolder[ancestor].map { ICloudItemSyncStatus.merged($0, status) } ?? status
                }
                // 正在下载的不算「可以立即下载」
                if canDownload && status != .downloading {
                    downloadableFolders.insert(ancestor)
                }
            }
        }

        folderSyncStatusByPath = statusByFolder
        foldersWithDownloadableItems = downloadableFolders
    }
}
