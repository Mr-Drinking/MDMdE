// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 还没做完的文件操作，给文件列表看：做得慢时它那一行转圈，长按菜单第一项是「取消…」（ADR-007「进度和取消」）。
// 停不停得下来由 `MarkdownCore.FileOperation` 定，这里只管哪一行、什么时候显示。几个窗口共用一份。

import MarkdownCore
import Observation

/// 一笔还没做完的文件操作。
@MainActor
@Observable
final class FileActivity: Identifiable {
    enum Kind {
        case create, importing, paste, rename, duplicate, move, delete, remove
    }

    /// 转圈的地方。
    enum Row: Equatable {
        case item(String)
        /// 根目录没有自己的行，转在分区标题上。
        case section(WorkspaceSection)
    }

    let kind: Kind
    /// 要改的项目。新建、导入、粘贴还没有自己的行，是目标文件夹。
    let rows: [Row]
    /// 发起时各外部文件夹的名字：等的时候名字变了，转圈跟着那一行走。
    let names: FolderNames
    /// 现在取消还来不来得及。正在改磁盘的那一步停不下来。
    private(set) var canCancel = true

    @ObservationIgnored
    fileprivate lazy var operation = FileOperation { [weak self] in
        Task { @MainActor in self?.update() }
    }

    fileprivate init(_ kind: Kind, rows: [Row], names: FolderNames) {
        self.kind = kind
        self.rows = rows
        self.names = names
    }

    private func update() {
        let now = operation.canCancel
        if canCancel != now { canCancel = now }
    }
}

@MainActor
@Observable
final class FileActivities {
    /// 等了半秒还没做完的。平时一眨眼就好，列表不跟着闪一下。
    private(set) var slow: [FileActivity] = []
    @ObservationIgnored private let delay: Duration

    init(delay: Duration = .milliseconds(500)) { self.delay = delay }

    @discardableResult
    func start(
        _ kind: FileActivity.Kind, on rows: [FileActivity.Row], names: FolderNames, _ work: @escaping @MainActor () async -> Void
    ) -> FileActivity {
        let activity = FileActivity(kind, rows: rows, names: names)
        let appearing = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, !activity.operation.isCancelled else { return }
            self?.slow.append(activity)
        }
        activity.operation.start { [weak self] in
            await work()
            appearing.cancel()
            self?.slow.removeAll { $0 === activity }
        }
        return activity
    }

    /// 取消。来不及了的照常做完，接着转圈。
    func cancel(_ activity: FileActivity) {
        guard activity.operation.cancel() else { return }
        slow.removeAll { $0 === activity }
    }
}

extension CreateItemDestination {
    /// 往这里放东西的时候，转圈的那一行。
    var activityRow: FileActivity.Row {
        switch self {
        case .folder(let path): .item(path)
        case .builtIn(let name): .item(name)
        case .iCloudBuiltIn(let name): .item(WorkspacePath.iCloudLogicalRoot(forFolderName: name))
        case .appDocumentsRoot: .section(.workspace)
        case .iCloudDocumentsRoot: .section(.iCloud)
        }
    }
}

extension WorkspaceStore {
    /// 按完整路径新建时转圈的那一行：路径上已经有的最里面的那个文件夹，一个都没有就是分区标题。
    func nearestFolderRow(of fullPath: String) -> FileActivity.Row {
        let path = WorkspacePath.migratingLegacyLooseRootPath(fullPath)
        var folder = WorkspacePath.parent(of: path)
        while !folder.isEmpty, !isFolder(folder) { folder = WorkspacePath.parent(of: folder) }
        return folder.isEmpty ? .section(WorkspacePath.isICloudContainerPath(path) ? .iCloud : .workspace) : .item(folder)
    }
}
