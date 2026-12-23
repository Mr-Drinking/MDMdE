// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 工作区存储用到的值类型：分区、工作区记录、文件操作的结果和报给用户的错误（从 WorkspaceStore.swift 拆出，修复重构计划 3D）。

import Foundation
import Synchronization
import MarkdownCore

nonisolated enum WorkspaceSection: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    /// App 内部本机工作区（`Documents/` 下的文件夹与根目录散文件，含其中的本地 Git 仓库，前缀 `Workspace/`）。
    case workspace
    /// 专属 iCloud 云盘容器工作区（`iCloud云盘 › 斟酌`，前缀 `iCloud/`）。
    case iCloud
    /// 工作区外的本机文件夹（`打开文件夹…` 挂载的本机文件夹/外部 Git 仓库，前缀 `iPhone/` 或 `iPad/`）。
    case device

    var id: Self { self }

    /// 文件面板里这一节的标题：本地工作区、iCloud工作区、我的iPhone（iPad 上为我的iPad）。拼法在
    /// `MarkdownCore.WorkspaceDisplayScope.sectionTitle`，挂整个「我的iPhone」时那一行的名字也用它。
    func sectionTitle(localDeviceName: String) -> String {
        displayScope.sectionTitle(localDeviceName: localDeviceName)
    }

    /// 界面路径展示使用的位置作用域：`Workspace/`、`iCloud/` 与 `iPhone/`（iPad 上为 `iPad/`）。
    var displayScope: WorkspaceDisplayScope {
        switch self {
        case .workspace: return .workspace
        case .iCloud: return .iCloud
        case .device: return .device
        }
    }

    init?(fromStored raw: String) {
        switch raw {
        case "workspace", "工作区", "本地工作区", "local", "本机": self = .workspace
        case "iCloud", "iCloud工作区": self = .iCloud
        case "device", "外部", "我的iPhone", "我的iPad": self = .device
        default: return nil
        }
    }
}

nonisolated enum ExternalICloudNotAllowedError: LocalizedError, Equatable {
    case folder

    var errorDescription: String? {
        "不支持直接打开外部云盘文件夹。请将文件夹移入“iCloud云盘 › 斟酌”或本机后编辑。"
    }
}

nonisolated enum ICloudDriveDisabledError: LocalizedError, Equatable {
    case folder
    case file

    var errorDescription: String? {
        switch self {
        case .folder:
            "已在设置中关闭iCloud云盘。请先在“设置 › iCloud”中开启“使用iCloud云盘”后再打开此文件夹。"
        case .file:
            "已在设置中关闭iCloud云盘。请先在“设置 › iCloud”中开启“使用iCloud云盘”后再打开这篇文稿。"
        }
    }
}

/// 用户选的文件夹做不出书签，不挂（修复重构计划 3E-6 第 6 件）。书签存不下来，斟酌下次就找不回这个文件夹；
/// 原来这样的文件夹只在这次运行里挂着，之后会悄悄从列表里掉。文件夹读不了的不报这个，照旧报读不了。
nonisolated struct ExternalFolderNotRememberableError: LocalizedError, Equatable {
    /// 文件夹的显示名（和挂上以后列表里的名字同一个来源）。
    let folderName: String
    let keptExistingLocation: Bool

    var errorDescription: String? {
        "斟酌无法记住“\(folderName)”的位置。" + (keptExistingLocation ? "原有位置仍保留。" : "")
    }
}

nonisolated enum GitMoveIntoICloudNotAllowedError: LocalizedError, Equatable {
    case containsGitRepository(String)

    var errorDescription: String? {
        switch self {
        case .containsGitRepository(let name):
            "“\(name)”包含Git仓库，不能移入iCloud工作区，以防云端同步产生冲突副本损坏仓库。"
        }
    }
}

nonisolated enum IntraBatchCollisionError: LocalizedError, Equatable {
    case duplicateName(String)

    var errorDescription: String? {
        switch self {
        case .duplicateName(let name):
            "同一批项目中存在仅大小写不同或重名的“\(name)”，已取消操作以防互相覆盖。"
        }
    }
}

nonisolated enum BuiltInWorkspaceAlreadyManagedError: LocalizedError, Equatable {
    case localDocumentsRoot
    case iCloudDocumentsRoot

    var errorDescription: String? {
        switch self {
        case .localDocumentsRoot:
            "该目录已是斟酌的“本地工作区”，请直接在文件列表中查看或新建文稿。"
        case .iCloudDocumentsRoot:
            "该目录已是斟酌的“iCloud工作区”，请直接在文件列表中查看或新建文稿。"
        }
    }
}

nonisolated enum WorkspaceOrigin: Equatable, Hashable, Sendable {
    case builtIn
    case appDocumentsFolder
    case iCloudDocumentsFolder
    case externalBookmark
}

nonisolated struct WorkspaceRecord: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    var name: String
    var section: WorkspaceSection
    var rootURL: URL?
    let origin: WorkspaceOrigin
    var bookmarkNeedsReauth: Bool
    /// 该工作区是本地或外部本机 Git 仓库（目录内存在 `.git` 且不在 iCloud 内；文件树里用橙色齿轮实心文件夹图标区分）。
    var isGitRepository: Bool = false
    /// 该工作区位于 iCloud 且目录内存在 `.git`（iCloud 与 Git 互斥，需提示风险并禁用 Git 入口）。
    var hasGitInsideICloudWarning: Bool = false
    /// 这个外部文件夹齐不齐，和列表一起换上，经 `WorkspaceStore.stage(of:)` 问。刚打开 App、还没扫到的是「等着」：
    /// 先照上次的名字列着，没有地址。本机和 iCloud 里的文件夹不单独记，跟着各自的那一份。
    var externalStage: DataStage = .complete

    /// 界面展示名称：自动剥除内部 `iCloud:` / `Device:` 作用域前缀。
    var displayName: String { WorkspacePath.name(of: name) }
    var displayScope: WorkspaceDisplayScope { section.displayScope }
    var isICloud: Bool { section == .iCloud }
    var isBuiltIn: Bool { origin == .builtIn }
    var isExternalBookmark: Bool { origin == .externalBookmark }
    var isAppDocumentsFolder: Bool { origin == .appDocumentsFolder }
    var isICloudDocumentsFolder: Bool { origin == .iCloudDocumentsFolder }
    var isICloudContainerWorkspace: Bool { origin == .iCloudDocumentsFolder }
    /// 本机或专属 iCloud 容器里的顶级文件夹（均可重命名与删除）。
    var isManagedRootFolder: Bool { origin == .appDocumentsFolder || origin == .iCloudDocumentsFolder }
}

enum MoveConflictPolicy: Equatable, Sendable {
    case ask
    case replace
    case keepBoth
    case skip
}

struct MoveConflict: Identifiable, Equatable, Sendable {
    let id = UUID()
    let sourcePath: String
    let destinationFolder: String
    let existingPath: String
    /// 提问时见到的磁盘项。回答前换过原件或无法核实身份时不能沿用这次同意。
    var existingIdentity: ImportDiskIdentity? = nil
}

struct MoveResult: Sendable {
    var mapping: [String: String]
    var conflicts: [MoveConflict]
    var replacedPaths: [String]

    func mapPaths(_ transform: (String) -> String) -> MoveResult {
        MoveResult(
            mapping: Dictionary(mapping.map { (transform($0.key), transform($0.value)) }) { first, _ in first },
            conflicts: conflicts.map {
                MoveConflict(
                    sourcePath: transform($0.sourcePath), destinationFolder: transform($0.destinationFolder),
                    existingPath: transform($0.existingPath), existingIdentity: $0.existingIdentity
                )
            },
            replacedPaths: replacedPaths.map(transform)
        )
    }
}

/// 一批文件操作做到一半出错：已经做完的部分照常交回界面（改标签页路径、关掉被替换或删除的），再报这个错。
nonisolated struct PartialFileOperationError<Completed: Sendable>: LocalizedError {
    var completed: Completed
    var underlying: any Error

    var errorDescription: String? { underlying.localizedDescription }
}

struct DeleteResult: Sendable {
    var deletedPaths: [String]
    var needsPermanentConfirmation: [String]

    func mapPaths(_ transform: (String) -> String) -> DeleteResult {
        DeleteResult(deletedPaths: deletedPaths.map(transform), needsPermanentConfirmation: needsPermanentConfirmation.map(transform))
    }
}

/// 某一刻各外部文件夹在列表里叫什么（`WorkspaceStore.folderNames`）。
nonisolated struct FolderNames: Equatable, Sendable {
    var ids: [String: UUID] = [:]
}

/// 安全作用域和书签的四个系统调用。正式运行用 `live`；测试里换成记账的：系统的开始、结束访问从外面数不出来，
/// 配没配上看不到，也没法让书签按需要失效、过期、做不出来。
nonisolated struct SecurityScopeSystem: Sendable {
    /// 开始访问。返回 false 是这个地址不带安全作用域或者拿不到，这时不用、也不能配一次结束。
    var startAccessing: @Sendable (URL) -> Bool
    /// 结束访问，和成功的开始一一配对。
    var stopAccessing: @Sendable (URL) -> Void
    /// 给地址做书签，存下来下次启动接着用。要先开始访问。
    var makeBookmark: @Sendable (URL) throws -> Data
    /// 把书签解析回地址，不开始访问。`isStale` 是书签过期了，该重做一份存起来。
    var resolveBookmark: @Sendable (Data) throws -> (url: URL, isStale: Bool)

    static let live = SecurityScopeSystem(
        startAccessing: { $0.startAccessingSecurityScopedResource() },
        stopAccessing: { $0.stopAccessingSecurityScopedResource() },
        makeBookmark: { url in
            do {
                return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            } catch {
                return try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            }
        },
        resolveBookmark: { data in
            var isStale = false
            // 只解析。不带这个选项，系统会顺手开始一次访问，没有人替它结束
            let url = try URL(
                resolvingBookmarkData: data, options: .withoutImplicitStartAccessing, relativeTo: nil, bookmarkDataIsStale: &isStale
            )
            return (url, isStale)
        }
    )
}

/// 对一个地址的一次安全作用域访问：建的时候开始，释放的时候结束，开始和结束一定配得上，不用手工记。
/// 临时用就留一个局部变量（`defer { withExtendedLifetime(access) {} }` 让它活到作用域末尾）；
/// 要一直占着就把它存起来：外部文件夹的挂载表按工作区 ID 存着，取下就是结束访问（ExternalFolderMounts.swift）。
nonisolated final class SecurityScopedFileAccess: Sendable {
    private let url: URL
    /// 开始成功了没有。没成功的（这个地址不带安全作用域，或者拿不到）释放时不去结束。
    let isActive: Bool
    private let stopAccessing: @Sendable (URL) -> Void

    convenience init(_ url: URL) {
        self.init(url, system: .live)
    }

    /// 系统调用可以换掉的那一个，挂载表用（测试里换成记账的）。
    init(_ url: URL, system: SecurityScopeSystem) {
        self.url = url
        isActive = system.startAccessing(url)
        stopAccessing = system.stopAccessing
    }

    deinit {
        if isActive { stopAccessing(url) }
    }
}

// MARK: - 导入事务

/// 文件的身份与版本。修改时间和大小用于快速发现原地改写，清理收件箱前还要核对正文。
nonisolated struct ImportDiskIdentity: Equatable, Codable, Sendable {
    private let device: UInt64
    private let inode: UInt64
    private let creationDate: Date?
    private let modified: Date?
    let size: UInt64?

    init?(at url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber, inode.uint64Value != 0
        else { return nil }
        self.device = device.uint64Value
        self.inode = inode.uint64Value
        // 有些提供器在目录成员变化时会更新返回的日期；不能让我们自己的复制使目录身份失效。
        let kind = attributes[.type] as? FileAttributeType
        self.creationDate = kind == .typeDirectory ? nil : attributes[.creationDate] as? Date
        self.modified = kind == .typeRegular ? attributes[.modificationDate] as? Date : nil
        self.size = kind == .typeRegular ? (attributes[.size] as? NSNumber)?.uint64Value : nil
    }

    /// 同一个文件，内容可以改过。存盘多半是写一份新的换上去，文件号会变，创建时间跟着原来的（`UIDocument`、`replaceItemAt`都这样，
    /// iOS 27.3 模拟器量过）；别的文件放到这里，两样都对不上。
    func isSameFile(as other: Self) -> Bool {
        device == other.device && (inode == other.inode || creationDate != nil && creationDate == other.creationDate)
    }
}

/// 确认框只授权提问时的那份原件（删除、改名）。存盘会原子替换文件，只有原会话在写协调里记录的那几次保存可以更新身份。
nonisolated struct DeleteTarget: Sendable {
    let url: URL
    let identity: ImportDiskIdentity
    let cloud: ICloudImportPermit?
    let savedByOriginal: SavedReplacement?

    /// 从前一份起，是不是只经过这篇自己存盘就到了后一份。第三个参数说两份怎样才算同一个。
    typealias SavedReplacement = @Sendable (
        ImportDiskIdentity, ImportDiskIdentity, (ImportDiskIdentity, ImportDiskIdentity) -> Bool
    ) -> Bool

    func matches(_ candidate: URL) -> Bool { isCurrent(candidate, isSame: ==) }

    /// 还是不是那一个，内容在别处改过也算。改名不丢东西，不用像删除那样连内容一起核对。
    func isSameItem(at candidate: URL) -> Bool { isCurrent(candidate) { $0.isSameFile(as: $1) } }

    private func isCurrent(_ candidate: URL, isSame: (ImportDiskIdentity, ImportDiskIdentity) -> Bool) -> Bool {
        guard PathIdentity.equalsDiskURL(candidate, url, caseSensitive: true), cloud?.isCurrent != false,
              let current = ImportDiskIdentity(at: candidate) else { return false }
        return isSame(identity, current) || savedByOriginal?(identity, current, isSame) == true
    }
}

/// 主线程收到切换通知时立即更新代号，协调复制在后台检查。锁只保护代号，不跨磁盘操作。
nonisolated final class ICloudImportFence: Sendable {
    private let value = Mutex(UUID())

    var generation: UUID { value.withLock { $0 } }

    @discardableResult
    func advance() -> UUID {
        value.withLock { current in
            current = UUID()
            return current
        }
    }
}

/// 只在签发时取已确认的账号。文件协调可能早于换号通知，实际读写前要再取实时身份。
nonisolated struct ICloudAccountCheck: Sendable {
    let expected: Data?
    let live: @Sendable () -> Data?

    var isCurrent: Bool {
        guard let expected, !expected.isEmpty, let current = live(), !current.isEmpty else { return false }
        return SyncAccountIdentity.isSame(expected, current)
    }
}

nonisolated struct ICloudImportPermit: Equatable, Sendable {
    let account: ICloudAccountCheck?
    let fence: ICloudImportFence
    let generation: UUID
    let root: URL
    let rootIdentity: ImportDiskIdentity

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.fence === rhs.fence && lhs.account?.expected == rhs.account?.expected
            && lhs.generation == rhs.generation
            && lhs.root == rhs.root
            && lhs.rootIdentity == rhs.rootIdentity
    }

    var isCurrent: Bool {
        account?.isCurrent != false && ImportDiskIdentity(at: root) == rootIdentity && fence.generation == generation
    }
}

nonisolated struct ImportDestinationSnapshot: Equatable, Sendable {
    let destination: CreateItemDestination
    let folder: URL
    let folderIdentity: ImportDiskIdentity?
    let cloud: ICloudImportPermit?
    let excludedNames: Set<String>
    /// 定下目标时各外部文件夹的名字。等导入的时候目标可能换了名字。
    var names = FolderNames()

    func permitsWrite(at coordinatedFolder: URL) -> Bool {
        guard cloud?.isCurrent != false else { return false }
        if let folderIdentity {
            return ImportDiskIdentity(at: folder) == folderIdentity
                && ImportDiskIdentity(at: coordinatedFolder) == folderIdentity
        }
        // 少数文件提供器不返回目录标识。非云端的指定目录仍可导入，但不跟随换址。
        return cloud == nil && ICloudSyncService.normalizedPathKey(for: folder)
            == ICloudSyncService.normalizedPathKey(for: coordinatedFolder)
    }
}

/// 协调器实际给出的写入地址及当时的新文件标识，不将预选名称当作落盘证据。
nonisolated struct ImportedDiskItem: Sendable {
    let url: URL
    let identity: ImportDiskIdentity?
    let sourceCloud: ICloudImportPermit?
    let reused: Bool

    init(url: URL, identity: ImportDiskIdentity?, sourceCloud: ICloudImportPermit?, reused: Bool = false) {
        self.url = url
        self.identity = identity
        self.sourceCloud = sourceCloud
        self.reused = reused
    }
}

/// 轮到要拷、要移出 iCloud 的时候，文件夹里还有没下载的文件：一个都没动，先下载这些再来。
nonisolated struct CloudContentPending: Error {
    struct File: Sendable {
        let logicalURL: URL
        let placeholderURL: URL?
    }

    let files: [File]

    /// 下载过了还说没有：不再转圈，报下载不下来。
    func stillMissing(_ file: File) -> ICloudDownloadError { .timedOut(file.logicalURL.lastPathComponent) }
}

nonisolated struct InboxDelivery: Equatable, Sendable {
    let url: URL
    let identity: ImportDiskIdentity
    let digest: Data

    var isCurrent: Bool { ImportDiskIdentity(at: url) == identity }
    /// 「已复制未确认」的标记按它记。标记要留到下次启动，不能用绝对地址：App更新、重装以后数据容器会换地址。
    var name: String { url.lastPathComponent }
}

nonisolated enum FileImportIssue: LocalizedError {
    case destinationChanged
    /// iCloud 的许可作废了：冻结、换了账号或容器、关掉了 iCloud 云盘。开始之前、几步之间、等文件协调的时候都一样。
    case iCloudUnavailable
    case inboxReplaced
    case copiedButNotOpened(String)
    /// 找到了内容一致的现有副本，但打开前核对不上。没有新建任何文件。
    case reusedButNotOpened(String)

    var errorDescription: String? {
        switch self {
        case .destinationChanged: "来源或导入位置已变更或暂不可用。请确认位置后重试。"
        case .iCloudUnavailable: "iCloud不可用，无法完成操作。请等待iCloud恢复后重试。"
        case .inboxReplaced: "收件箱中的文件已变更。"
        case .copiedButNotOpened(let name):
            "已复制“\(name)”，但无法确认副本的位置或内容，未打开文稿。请先在“文件”App检查副本。"
        case .reusedButNotOpened(let name):
            "无法确认现有副本“\(name)”的位置或内容，未打开文稿。没有新建副本，原文件未修改。"
        }
    }
}
