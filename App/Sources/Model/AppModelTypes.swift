// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 状态模型用到的值类型：存进偏好里的枚举、各种等用户回答的请求。
// `SharedAppStore`、`WindowModel` 和界面共用。标签页和它的前进后退记录（`BrowserTab`）在 `MarkdownCore` 里。

import Foundation
import MarkdownCore

// MARK: - 稳定编码枚举（存储键与显示文案分离，避免改文案重置设置）

extension PreviewMode {
    var displayTitle: String {
        switch self {
        case .auto: return "自动（宽屏并排，窄屏页内）"
        case .inPlace: return "在当前标签页预览"
        case .split: return "并排预览（宽屏）"
        case .newTab: return "在新标签页预览"
        }
    }

    var symbol: String {
        switch self {
        case .auto: return "sparkles.rectangle.stack"
        case .inPlace: return "eye"
        case .split: return "rectangle.split.2x1"
        case .newTab: return "plus.square.on.square"
        }
    }
}

extension RemoteMediaPolicy {
    var displayTitle: String {
        switch self {
        case .blocked: "不加载"
        case .httpsOnly: "仅HTTPS"
        case .httpsAndHTTP: "HTTPS与HTTP"
        }
    }

    var descriptionText: String {
        switch self {
        case .blocked:
            "预览不显示来自网络的图片、音频和视频。一旦显示，存放它们的网站就会知道你打开了文稿。"
        case .httpsOnly:
            "预览直接显示来自网络的图片、音频和视频，使用HTTP的除外。存放它们的网站会知道你打开了文稿。"
        case .httpsAndHTTP:
            "预览直接显示来自网络的图片、音频和视频。存放它们的网站会知道你打开了文稿。HTTP没有加密，同一网络上的其他人可能看到或更改这些内容，文稿还可能借此访问局域网里的设备。"
        }
    }
}

enum NavButtonBehavior: String, CaseIterable, Identifiable, Codable, Sendable {
    case parentPath
    case previousFile
    case switchTab

    var id: Self { self }

    var displayTitle: String {
        switch self {
        case .parentPath: return "返回路径上一级"
        case .previousFile: return "返回上一页"
        case .switchTab: return "切换标签页"
        }
    }

    init(fromStored raw: String) {
        switch raw {
        case "parentPath", "返回路径上一级": self = .parentPath
        case "previousFile", "返回上一个文件": self = .previousFile
        case "switchTab", "切换标签页": self = .switchTab
        default: self = .parentPath
        }
    }

    var descriptionText: String {
        switch self {
        case .parentPath:
            return "轻点后退在文件树中返回并定位上一级目录，长按列出各级父文件夹；前进可回到刚退出的下一级，不可行时变灰。"
        case .previousFile:
            return "轻点返回或前进按钮在浏览历史中移动，长按可查看历史记录。没有可返回的记录时，新开的标签页会关闭，回到打开它的那一页。"
        case .switchTab:
            return "轻点返回或前进按钮在相邻标签页间切换，长按可查看标签页列表；在最后一个标签页时，前进按钮会变成新建标签页。"
        }
    }
}

/// 打开文稿、设置时新开标签页，还是替换当前的（作者定，一个选项管所有打开的地方）。
enum OpenPlacement: String, CaseIterable, Identifiable, Codable, Sendable {
    case newTab
    case replaceCurrent

    var id: Self { self }

    var displayTitle: String {
        switch self {
        case .newTab: return "新建标签页"
        case .replaceCurrent: return "替换当前标签页"
        }
    }

    init(fromStored raw: String) {
        switch raw {
        case "newTab", "新建标签页": self = .newTab
        case "replaceCurrent", "替换当前标签页": self = .replaceCurrent
        default: self = .newTab
        }
    }
}

enum QuickOpenMode: Equatable, Hashable, Sendable {
    case files, text
}

struct UpLevel: Identifiable {
    let title: String
    let folder: String
    var id: String { folder }
}

struct TabKind {
    let label: String
    let symbol: String
}

typealias TextHit = TextSearch.Hit

struct RenameRequest: Identifiable {
    let id = UUID()
    let path: String
    /// 问的是磁盘上的哪一个。读不出标识的（有的提供器不给）为 nil，只认路径。
    var target: DeleteTarget?
}

/// 从列表中移除外部文件夹。认ID，不认名字：前面的同名文件夹移除以后，后面的会顶上来用它的名字。
struct RemoveWorkspaceRequest: Identifiable {
    let id = UUID()
    let workspaceID: UUID
    let name: String
}

struct MoveRequest: Identifiable, Equatable {
    let id = UUID()
    let paths: [String]
}

struct PendingMoveConflict: Identifiable, Equatable {
    let id = UUID()
    let conflict: MoveConflict
    let remainingPaths: [String]
    /// 是拷贝过来（在此处粘贴拷贝的项目）而不是移动
    var isCopy = false
    /// 每一项各自核对，不能把第一项的同意用于后来才出现的同名文件。
    var replacementIdentities: [String: ImportDiskIdentity] = [:]
}

extension PendingMoveConflict {
    init?(conflicts: [MoveConflict], isCopy: Bool) {
        guard let first = conflicts.first else { return nil }
        self.init(conflict: first, remainingPaths: conflicts.dropFirst().map(\.sourcePath), isCopy: isCopy)
        for item in conflicts { replacementIdentities[item.existingPath] = item.existingIdentity }
    }
}

/// 文件列表里「拷贝」「剪切」的项目，给「在此处粘贴」用（剪切只能在斟酌里粘贴，系统剪贴板表达不了剪切）。
struct FileClipboardItem: Equatable, Sendable {
    enum Operation: Sendable { case copy, cut }
    let operation: Operation
    let path: String
}

struct PendingDeleteRequest: Identifiable, Equatable {
    let id = UUID()
    let paths: [String]
    let isPermanentFallback: Bool
    let targets: [String: DeleteTarget]
    /// 删的是一整个根文件夹，问法不一样。
    var isRootFolder = false

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    func stillMatches(_ store: WorkspaceStore) -> Bool {
        paths.allSatisfy { path in
            guard let url = store.diskURL(for: path), let target = targets[path] else { return false }
            return target.matches(url)
        }
    }
}

enum CreateItemKind: Equatable, Sendable {
    case file
    case folder
}

struct CreateItemRequest: Identifiable, Equatable {
    let id = UUID()
    let kind: CreateItemKind
    let destination: CreateItemDestination
    let defaultName: String
    /// 由文件面板「＋」触发时在命名弹窗里提示长按文件夹可用「在此处…」。
    var showsLongPressHint: Bool = false
    /// 指向 iCloud 目录时在发起命名框时绑定的云端许可，冻结或换号后作废，不能重签给新账号。
    var cloudPermit: ICloudImportPermit? = nil
    /// 发起命名框时各外部文件夹的名字。回答的时候目标可能换了名字。
    var names = FolderNames()

    var targetsICloud: Bool {
        switch destination {
        case .iCloudDocumentsRoot, .iCloudBuiltIn: true
        case .folder(let path): WorkspacePath.isICloudContainerPath(path)
        case .appDocumentsRoot, .builtIn: false
        }
    }
}

struct PendingMissingLink: Identifiable, Equatable {
    let id = UUID()
    let rawLink: String
    let suggestedPath: String?
    /// 精确路径不存在，但工作区里有仅大小写不同的现有文稿或文件夹。
    var caseMismatchPath: String? = nil
    /// 链接自己说了怎么打开。没说的照设置
    var openInNewTab: Bool?
    var cloudPermit: ICloudImportPermit? = nil
    /// 提问时各外部文件夹的名字。回答的时候可能变了。
    var names = FolderNames()

    var targetsICloud: Bool {
        (suggestedPath ?? caseMismatchPath).map(WorkspacePath.isICloudContainerPath) == true
    }

    /// 给用户看的写法。预览交过来的是百分号编码的，中文会变成一长串 `%E6…`。
    var shownLink: String { rawLink.removingPercentEncoding ?? rawLink }
}

/// 关标签页或切走文稿时这一篇离不开（改动存不进原件、有冲突没处理、原件已在别处被删、iCloud 用不了）：
/// 问另存一份、放弃改动（没有改动时是直接离开）还是取消。补救框上的文字按原因取（`UnsavedCloseWording`）。
struct PendingUnsavedClose: Identifiable {
    typealias Reason = UnsavedCloseReason

    let id = UUID()
    let path: String
    let sessionID: SessionID
    let mutationRevision: Int
    let tabIDs: Set<UUID>
    var reason: Reason = .saveFailed
    /// 提问时编辑器里的正文。放弃时核对字节，编辑器里另有还没通知会话的字就不放弃。
    var editorText: String? = nil
    /// 同页打开另一篇时，放弃前也要确认要去的仍是原来的文稿。
    var destination: NavigationDestination? = nil
    let retry: () -> Void
}

/// 打开文稿的等待只跨一次导航，不能把同名新文件当成用户点过的那一篇。
struct NavigationDestination {
    let path: String
    let url: URL
    let identity: ImportDiskIdentity
    let cloudGeneration: UUID?
}

/// 弹窗出现后，文稿可能已经换了位置或被另一篇同名文稿取代。名称可变，身份与批准的版本不变。
struct PendingDocumentAction: Identifiable {
    let id = UUID()
    var path: String
    let sessionID: SessionID
    let revision: Int
    /// 转UTF-8：用户核对的是哪一份字（`textRevision`）。原件在别处换了会重新载入，编辑版本不变，只有它变。
    var shownText: Int?

    func target(in pool: DocumentSessionPool) -> DocumentSession? {
        // 外部移动在呈现者入口就永久锁写，主线程的断开晚一拍；冻结后同样失效。
        guard let session = pool.session(id: sessionID), !session.isClosed, !session.isDetached, !session.isFrozen,
              !session.backing.isWriteLockedPermanently, session.mutationRevision == revision,
              shownText == nil || session.textRevision == shownText else { return nil }
        return session
    }
}

/// 从大纲里删掉一节，已经核对过、算好了，等用户确认。正文在这以后变了就作废。
struct PendingSectionDeletion: Identifiable {
    var document: PendingDocumentAction
    let heading: String
    let lineCount: Int
    /// 连同下级标题
    let includesSubsections: Bool
    /// 要删的那几行，按 `text` 数
    let lines: Range<Int>
    let text: String
    let removal: OutlineSection.Removal

    var id: UUID { document.id }

    func target(in pool: DocumentSessionPool) -> DocumentSession? {
        document.target(in: pool).flatMap { $0.canEdit ? $0 : nil }
    }
}

struct PendingErrorAlert: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
    /// 文件操作被打开着的文稿挡下时，挡住它的那一篇（`FileOperationBlocked.unsaved`）：提示框上多一个「打开文稿」
    /// （`WindowModel.openBlockingDocument`，修复重构计划 3E-6 第 2 件），按会话找。
    var blockingDocument: String? = nil
    var blockingSessionID: SessionID? = nil

    /// 和这一条说的是同一件事。
    func repeats(_ other: PendingErrorAlert) -> Bool {
        title == other.title && message == other.message && blockingSessionID == other.blockingSessionID
    }
}

extension PendingErrorAlert {
    /// 文件操作出错的提示框，说明用错误自己的文字。被打开着的文稿挡下的（`FileOperationBlocked.unsaved`）说明按原因写，
    /// 还记着挡住它的那一篇（修复重构计划 3E-6 第 2 件）。
    init(title: String, fileOperationError error: Error) {
        let blocker = (error as? FileOperationBlocked)?.blockedBy
        self.init(
            title: title,
            message: error.localizedDescription,
            blockingDocument: blocker?.path,
            blockingSessionID: blocker?.sessionID
        )
    }
}

/// 用系统快速查看打开的非文本文件（SVG、图片、PDF等）。看的时候拿着访问权。
struct QuickLookRequest: Identifiable {
    let id = UUID()
    let url: URL
    private let access: SecurityScopedFileAccess

    init(url: URL) {
        self.url = url
        access = SecurityScopedFileAccess(url)
    }
}

/// App级的提问：不属于哪个窗口，每个窗口各排一份，在哪个窗口回答都算，别的窗口随即撤下。
/// 每次提问一个编号：换了账号、换了容器以后，旧弹窗的回答不能落到新的提问上。
struct SharedQuestion: Identifiable, Equatable {
    enum Subject: Equatable {
        case preferencesSync(SharedAppStore.PreferencesSyncPrompt)
        case iCloudDefaultFolder
    }
    let id: UUID
    let subject: Subject
}

/// 系统文件选择器的用途。打开是原地读写原件，导入是拷进 App（作者定，2026-12-12）。
enum FileImporterRequest: Identifiable, Equatable {
    /// 打开文件夹（原地读写，保存书签）
    case externalFolder(reauthWorkspaceID: UUID?)
    /// 单文件导入并打开，已在工作区中的直接打开
    /// `target` 是发起时按默认位置定下的落点；iCloud 还在连接时为 nil，交回后再定。
    case importDocument(target: ImportDestinationSnapshot?)
    /// 导入文件（拷进目标位置，可多选）。发起选择时就定下是哪个文件夹，云端的连许可一起定。
    case importFiles(into: ImportDestinationSnapshot)
    /// 导入文件夹（整个拷进目标位置），同上。
    case importFolder(into: ImportDestinationSnapshot)

    var id: String {
        switch self {
        case .externalFolder(let w): return "folder:\(w?.uuidString ?? "new")"
        case .importDocument(let target): return "import-document:\(target?.cloud?.generation.uuidString ?? "local")"
        case .importFiles(let target): return "import-files:\(target.destination):\(target.cloud?.generation.uuidString ?? "local")"
        case .importFolder(let target): return "import-folder:\(target.destination):\(target.cloud?.generation.uuidString ?? "local")"
        }
    }

    var targetsICloud: Bool {
        switch self {
        case .externalFolder: return false
        case .importDocument(let target): return target?.cloud != nil
        case .importFiles(let target), .importFolder(let target): return target.cloud != nil
        }
    }

    var allowsMultipleSelection: Bool {
        if case .importFiles = self { return true }
        return false
    }
}

enum AppVersion {
    static var marketing: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.3"
    }

    static var displayString: String { marketing }
}

enum ActiveSheet: Identifiable, Equatable {
    case outline(String)
    case stats(String)
    /// 一篇文稿里的断链，和引用它的文稿；图片、附件只有后一样。`tab` 是在哪一页上打开的，从文件列表里打开的为空。
    case links(String, tab: UUID?)
    case movePicker(MoveRequest)

    var id: String {
        switch self {
        case .outline(let p): return "outline:\(p)"
        case .stats(let p): return "stats:\(p)"
        case .links(let p, _): return "links:\(p)"
        case .movePicker(let req): return "move:\(req.id.uuidString)"
        }
    }
}
