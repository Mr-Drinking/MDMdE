// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WindowModel 的文件操作：打开外部文件夹和文稿、新建、导入、拷贝剪切粘贴、改名、移动、删除。
// 改名/移动/删除/卸载工作区前均先 await 会话保存与关闭，所有写盘走 NSFileCoordinator，绝不写回旧路径复活文件；
// 做完以后经 SharedAppStore 把路径的变化广播给所有窗口（各窗口怎么改自己的引用见 WindowModel+Persistence.swift）。

import Foundation
import MarkdownCore
import UIKit

extension WindowModel {
    // MARK: 真实文件操作（同步保障会话关闭/数据安全与多窗口广播）

    func requestOpenExternalFolder(reauthWorkspaceID: UUID? = nil) {
        dismissKeyboard()
        fileImporterRequest = .externalFolder(reauthWorkspaceID: reauthWorkspaceID)
    }

    /// 文件面板「＋」里的「打开文件…」：原地读写选中的文稿，列在「外部文稿」下。
    func requestOpenExternalFile() {
        dismissKeyboard()
        fileImporterRequest = .externalFile
    }

    /// 长按菜单「在此处…」「在此目录…」里的「导入文件…」：拷进目标目录。
    func requestImportFiles(into folder: String) {
        requestImportFiles(into: .folder(folder))
    }

    func requestImportFiles(into destination: CreateItemDestination) {
        dismissKeyboard()
        fileImporterRequest = .importFiles(destination: destination)
    }

    /// 长按菜单「在此处…」「在此目录…」里的「导入文件夹…」：整个拷进目标目录。
    func requestImportFolder(into folder: String) {
        requestImportFolder(into: .folder(folder))
    }

    func requestImportFolder(into destination: CreateItemDestination) {
        dismissKeyboard()
        fileImporterRequest = .importFolder(destination: destination)
    }

    /// 能不能在这个文件夹里新建、导入（长按菜单的「在此处…」「在此目录…」）。「外部文稿」只放外来的文稿。
    func canAddItems(in folder: String) -> Bool {
        store.isFolder(folder) && store.url(for: folder) != nil
            && !store.isInExternalDocuments(folder) && !store.workspaceNeedsReauth(forPath: folder)
    }

    /// 这个文件夹里能不能再放文件夹。
    func canAddFolders(in folder: String) -> Bool {
        canAddItems(in: folder)
    }

    func handleFileImporterResult(_ result: Result<[URL], Error>, request: FileImporterRequest) {
        fileImporterRequest = nil
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            switch request {
            case .externalFolder(let reauthID):
                mountFolder(url: url, replacingWorkspaceID: reauthID, revealAfterMount: true)
            case .externalFile:
                openExternalFile(url)
            case .importFiles(let destination), .importFolder(let destination):
                importItems(from: urls, into: destination)
            }
        case .failure(let error):
            showError(title: "无法打开项目", message: error.localizedDescription)
        }
    }

    /// 原地打开一个外部文稿（文件面板「打开文件…」）。已经在某个工作区里的直接打开；外部云盘单文件拒绝并提示。
    private func openExternalFile(_ url: URL) {
        Task {
            do {
                if store.isICloudContainerLoading && store.isOwnICloudContainerURL(url) {
                    await shared.waitForICloudStateResolution()
                }
                let path = try await store.registerExternalSingleFile(url: url)
                revealExternalDocument(path)
                openFile(path, inNewTab: currentPage != .startPage && currentDocument != path)
            } catch {
                showError(title: "无法打开文稿", message: error.localizedDescription)
            }
        }
    }

    /// 系统交来的文稿（从「文件」App 或别的 App「用斟酌打开」）：拷贝挪进「外部文稿」文件夹，原件原地打开。
    func openIncomingFile(_ url: URL) {
        Task {
            do {
                if store.isICloudContainerLoading && store.isOwnICloudContainerURL(url) {
                    await shared.waitForICloudStateResolution()
                }
                let path = try await store.receiveIncomingFile(url: url)
                revealExternalDocument(path)
                openFile(path, inNewTab: currentPage != .startPage && currentDocument != path)
            } catch {
                showError(title: "无法打开文稿", message: error.localizedDescription)
            }
        }
    }

    /// 打开的是外部文稿时，文件面板里展开「外部文稿」，下次拉起面板就能看到它。
    private func revealExternalDocument(_ path: String) {
        guard store.isInExternalDocuments(path) else { return }
        let root = WorkspacePath.workspace(of: path)
        setExpanded(root, true)
        if let section = store.workspace(named: root)?.section {
            setLocationSectionExpanded(section, true)
        }
    }

    private func applyShiftedExternalWorkspaceNames() {
        let shifted = store.consumeShiftedWorkspaceNames()
        for pair in shifted {
            for sessionPath in sessions.allSessionPaths() where WorkspacePathMigration.matches(sessionPath, prefix: pair.old) {
                if let nextPath = WorkspacePathMigration.rewritten(sessionPath, from: pair.old, to: pair.new) {
                    sessions.migrateActiveSession(from: sessionPath, to: nextPath)
                }
            }
            shared.broadcastPathRewrite(from: pair.old, to: pair.new)
        }
    }

    func mountFolder(url: URL, replacingWorkspaceID: UUID?, revealAfterMount: Bool = false) {
        Task {
            do {
                if store.isICloudContainerLoading && store.isOwnICloudContainerURL(url) {
                    await shared.waitForICloudStateResolution()
                }
                let ws = try await store.mountExternalFolder(url: url, replacingWorkspaceID: replacingWorkspaceID)
                applyShiftedExternalWorkspaceNames()
                setExpanded(ws.name, true)
                setLocationSectionExpanded(ws.section, true)
                revealTarget = ws.name
                if revealAfterMount && !isFileSheetExpanded {
                    revealImportedWorkspaceID += 1
                }
            } catch {
                showError(title: "无法打开文件夹", message: error.localizedDescription)
            }
        }
    }

    func removeWorkspace(named name: String) {
        Task {
            // 先保存并关闭该工作区下全部打开会话，再释放安全作用域
            let unmounted: Bool
            do {
                unmounted = try await sessions.withClosedDocuments(at: [name]) {
                    await store.unmountExternalWorkspace(named: name)
                }
            } catch {
                showError(title: "无法移除工作区", message: error.localizedDescription)
                return
            }
            guard unmounted else {
                showError(title: "无法移除工作区", message: "“\(name)”当前不可移除。")
                return
            }
            shared.broadcastDeletedPrefix(name)
            applyShiftedExternalWorkspaceNames()
        }
    }

    /// 文件面板「＋」新建文稿/文件夹：遵循「默认新建位置」（本地 / iCloud），对应位置存在「斟酌笔记」就建在其下，否则建在根目录；弹窗附带长按「在此处…」提示。
    func requestCreateFromFileTreeToolbar(_ kind: CreateItemKind) {
        dismissKeyboard()
        let destination = defaultToolbarDestination
        let suggestion: String
        switch kind {
        case .file:
            suggestion = store.suggestedNewDocumentName(at: destination)
        case .folder:
            suggestion = store.suggestedNewFolderName(at: destination)
        }
        createItemRequest = CreateItemRequest(
            kind: kind,
            destination: destination,
            defaultName: suggestion,
            showsLongPressHint: true
        )
    }

    /// 在本机工作区根目录创建顶级文件夹或文稿（用于空「本地工作区」分区入口）。
    func requestCreateInLocalWorkspaceRoot(_ kind: CreateItemKind) {
        dismissKeyboard()
        let destination: CreateItemDestination = .appDocumentsRoot
        let suggestion: String
        switch kind {
        case .file:
            suggestion = store.suggestedNewDocumentName(at: destination)
        case .folder:
            suggestion = store.suggestedNewFolderName(at: destination)
        }
        createItemRequest = CreateItemRequest(kind: kind, destination: destination, defaultName: suggestion)
    }

    /// 在专属 iCloud 容器根目录创建顶级文件夹或文稿（用于空「iCloud工作区」分区入口）。
    func requestCreateInICloud(_ kind: CreateItemKind) {
        guard store.isICloudContainerAvailable else { return }
        dismissKeyboard()
        let destination: CreateItemDestination = .iCloudDocumentsRoot
        let suggestion: String
        switch kind {
        case .file:
            suggestion = store.suggestedNewDocumentName(at: destination)
        case .folder:
            suggestion = store.suggestedNewFolderName(at: destination)
        }
        createItemRequest = CreateItemRequest(kind: kind, destination: destination, defaultName: suggestion)
    }

    /// 触发下载云端未下载的文件或文件夹（照搬系统「文件」App「立即下载」行为）。
    func requestDownloadICloudItem(_ path: String) {
        let isFolder = store.isFolder(path)
        if isFolder {
            showToast("正在从iCloud下载“\(WorkspacePath.name(of: path))”…")
        }
        Task {
            do {
                if isFolder {
                    _ = try await store.downloadICloudItems(under: path)
                } else {
                    _ = try await store.ensureDownloaded(path: path, waitForCurrent: true)
                }
                sessions.retryRecoveredCloudSessions()
            } catch {
                if error is CancellationError { return }
                if let dl = error as? ICloudDownloadError, case .cancelled = dl { return }
                showError(title: "下载失败", message: error.localizedDescription)
            }
        }
    }

    /// 在系统「文件」App 中打开专属 iCloud 容器目录；在设置页内调用可传入局部失败回调避免弹窗被表单遮挡。
    func revealICloudContainerInFilesApp(onFailure: (() -> Void)? = nil) {
        guard let url = store.iCloudDocumentsDirectoryURL,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else {
            if let onFailure {
                onFailure()
            } else {
                showError(title: "无法在“文件”中显示", message: "“文件”App打不开这个位置。")
            }
            return
        }
        components.scheme = "shareddocuments"
        guard let filesURL = components.url else {
            if let onFailure {
                onFailure()
            } else {
                showError(title: "无法在“文件”中显示", message: "“文件”App打不开这个位置。")
            }
            return
        }
        UIApplication.shared.open(filesURL) { [weak self] opened in
            guard !opened else { return }
            MainActor.assumeIsolated {
                if let onFailure {
                    onFailure()
                } else {
                    self?.showError(title: "无法在“文件”中显示", message: "“文件”App打不开这个位置。")
                }
            }
        }
    }

    func requestCreateDocument(in folder: String? = nil) {
        dismissKeyboard()
        let destination: CreateItemDestination = (folder?.isEmpty == false) ? .folder(folder!) : targetDestinationForNewItem
        let suggestion = store.suggestedNewDocumentName(at: destination)
        createItemRequest = CreateItemRequest(kind: .file, destination: destination, defaultName: suggestion)
    }

    func requestCreateFolder(in folder: String? = nil) {
        dismissKeyboard()
        let destination: CreateItemDestination = (folder?.isEmpty == false) ? .folder(folder!) : targetDestinationForNewItem
        let suggestion = store.suggestedNewFolderName(at: destination)
        createItemRequest = CreateItemRequest(kind: .folder, destination: destination, defaultName: suggestion)
    }

    func confirmCreateItem(_ request: CreateItemRequest, inputName: String) {
        let trimmed = inputName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName = trimmed.isEmpty ? nil : trimmed
        switch request.kind {
        case .file:
            createDocument(at: request.destination, named: effectiveName)
        case .folder:
            createFolder(at: request.destination, named: effectiveName)
        }
    }

    /// 导入：拷进 `destination`，原件不动。只导入了一篇文稿时直接打开它，其余情况在文件面板里展开并滚到第一项。
    private func importItems(from sourceURLs: [URL], into destination: CreateItemDestination) {
        Task {
            do {
                let hasCloudOnly = await Task.detached(priority: .userInitiated) {
                    WorkspaceStore.containsCloudOnlySource(in: sourceURLs)
                }.value
                if hasCloudOnly {
                    showToast("正在从iCloud下载所选项目…")
                }
                let imported = try await store.importItems(from: sourceURLs, into: destination)
                guard let first = imported.first else { return }
                switch destination {
                case .folder(let folder):
                    setExpanded(folder, true)
                case .builtIn(let name):
                    setLocationSectionExpanded(.workspace, true)
                    setExpanded(name, true)
                case .iCloudBuiltIn(let name):
                    setLocationSectionExpanded(.iCloud, true)
                    setExpanded(WorkspacePath.iCloudLogicalRoot(forFolderName: name), true)
                case .appDocumentsRoot:
                    setLocationSectionExpanded(.workspace, true)
                case .iCloudDocumentsRoot:
                    setLocationSectionExpanded(.iCloud, true)
                }
                if imported.count == 1, store.isFile(first), store.isEditableTextFile(first) {
                    openFileFromFileTree(first)
                } else {
                    revealTarget = first
                }
            } catch {
                showError(title: "导入失败", message: error.localizedDescription)
            }
        }
    }

    func createDocument(in folder: String? = nil, named customName: String? = nil) {
        let destination: CreateItemDestination = (folder?.isEmpty == false) ? .folder(folder!) : targetDestinationForNewItem
        createDocument(at: destination, named: customName)
    }

    func createDocument(at destination: CreateItemDestination, named customName: String? = nil) {
        Task {
            do {
                let created = try await store.createDocument(at: destination, named: customName)
                let parent = WorkspacePath.parent(of: created)
                let root = WorkspacePath.workspace(of: created)
                if let section = store.workspace(named: root)?.section {
                    setLocationSectionExpanded(section, true)
                } else if store.isRootLooseFile(created) {
                    setLocationSectionExpanded(WorkspacePath.isICloudContainerPath(created) ? .iCloud : .workspace, true)
                }
                if !parent.isEmpty { setExpanded(parent, true) }
                openFileFromFileTree(created)
            } catch {
                showError(title: "新建文稿失败", message: error.localizedDescription)
            }
        }
    }

    func createDocumentAtFullPath(_ fullPath: String) {
        Task {
            do {
                let created = try await store.createDocumentAtFullLogicalPath(fullPath)
                openFile(created)
            } catch {
                showError(title: "新建文稿失败", message: error.localizedDescription)
            }
        }
    }

    func createFolder(in folder: String? = nil, named customName: String? = nil) {
        let destination: CreateItemDestination = (folder?.isEmpty == false) ? .folder(folder!) : targetDestinationForNewItem
        createFolder(at: destination, named: customName)
    }

    func createFolder(at destination: CreateItemDestination, named customName: String? = nil) {
        Task {
            do {
                let created = try await store.createFolder(at: destination, named: customName)
                let parent = WorkspacePath.parent(of: created)
                let root = WorkspacePath.workspace(of: created)
                if let section = store.workspace(named: root)?.section {
                    setLocationSectionExpanded(section, true)
                }
                if !parent.isEmpty { setExpanded(parent, true) }
                setExpanded(created, true)
                revealTarget = created
            } catch {
                showError(title: "新建文件夹失败", message: error.localizedDescription)
            }
        }
    }

    /// 文件树「拷贝」：先确保已打开会话内容落盘，再按系统「文件」习惯把文件 URL 写入剪贴板；同时记下来给「在此处粘贴」用。
    func copyFileTreeItem(_ path: String) {
        pendingCopy?.cancel()
        guard let url = store.transferURL(for: path) else { return }
        pendingCopy = Task {
            do {
                try await prepareForTransfer(path, expectedURL: url)
                guard !Task.isCancelled else { return }
                setFileClipboard(.copy, path: path)
                UIPasteboard.general.url = url
            } catch {
                if !Task.isCancelled && pendingErrorAlert == nil {
                    showError(title: "拷贝失败", message: error.localizedDescription)
                }
            }
        }
    }

    /// 文件树「剪切」：记下来，在别的文件夹「在此处粘贴」时移过去。根文件夹不能剪切。
    func cutFileTreeItem(_ path: String) {
        guard !store.isRootWorkspace(path) else { return }
        pendingCopy?.cancel()
        setFileClipboard(.cut, path: path)
    }

    /// 能不能把拷贝或剪切的项目粘贴到这个文件夹（不能粘进自己或自己的子文件夹；剪切的粘回原处没有意义）。
    func canPasteFileTreeItem(intoFolder destFolder: String) -> Bool {
        guard let item = fileClipboard,
              store.isFolder(destFolder),
              store.isFile(item.path) || store.isFolder(item.path)
        else { return false }
        if item.operation == .cut && store.isRootWorkspace(item.path) { return false }
        // 「外部文稿」只放外来的文稿
        if store.isInExternalDocuments(destFolder) { return false }
        if store.isFolder(item.path), destFolder == item.path || destFolder.hasPrefix(item.path + "/") {
            return false
        }
        if item.operation == .cut && WorkspacePath.parent(of: item.path) == destFolder { return false }
        return true
    }

    /// 能不能把拷贝或剪切的项目粘贴到本机或 iCloud 工作区根目录（用于根目录散文稿的「在此处粘贴」）。
    func canPasteFileTreeItem(intoRootICloud isICloud: Bool) -> Bool {
        guard let item = fileClipboard,
              store.isFile(item.path) || store.isFolder(item.path)
        else { return false }
        if isICloud && !store.isICloudContainerAvailable { return false }
        if item.operation == .cut {
            if store.isRootWorkspace(item.path) { return false }
            let alreadyInTargetRoot = WorkspacePath.parent(of: item.path).isEmpty
                && WorkspacePath.isICloudContainerPath(item.path) == isICloud
                && !WorkspacePath.isDeviceScopePath(item.path)
            if alreadyInTargetRoot { return false }
        }
        return true
    }

    func pasteFileTreeItem(intoRootICloud isICloud: Bool) {
        guard let item = fileClipboard, canPasteFileTreeItem(intoRootICloud: isICloud) else { return }
        switch item.operation {
        case .cut:
            clearFileClipboard()
            if isICloud {
                moveToICloudRoot(paths: [item.path])
            } else {
                moveToLocalRoot(paths: [item.path])
            }
        case .copy:
            guard let url = store.transferURL(for: item.path) else { return }
            let destination: CreateItemDestination = isICloud ? .iCloudDocumentsRoot : .appDocumentsRoot
            Task {
                do {
                    try await prepareForTransfer(item.path, expectedURL: url)
                    let created = try await store.importItems(from: [url], into: destination)
                    if let first = created.first {
                        setLocationSectionExpanded(isICloud ? .iCloud : .workspace, true)
                        revealTarget = first
                    }
                } catch {
                    showError(title: "粘贴失败", message: error.localizedDescription)
                }
            }
        }
    }

    /// 在此处粘贴：剪切的移过来，拷贝的拷过来；同名时都先问（替换、保留两者、跳过，作者定）。
    func pasteFileTreeItem(intoFolder destFolder: String) {
        guard let item = fileClipboard, canPasteFileTreeItem(intoFolder: destFolder) else { return }
        switch item.operation {
        case .cut:
            clearFileClipboard()
            move(paths: [item.path], toFolder: destFolder)
        case .copy:
            copyItems([item.path], toFolder: destFolder, policy: .ask)
        }
    }

    private func replacementTargets(_ paths: [String], in dest: String, policy: MoveConflictPolicy) -> [String] {
        guard policy == .replace else { return [] }
        return paths.map { path in
            let name = store.diskName(for: path)
            let existingName = store.conflictingChildName(for: name, inFolder: dest) ?? name
            return "\(dest)/\(existingName)"
        }
    }

    private func copyItems(_ paths: [String], toFolder dest: String, policy: MoveConflictPolicy) {
        Task {
            let targets = replacementTargets(paths, in: dest, policy: policy)
            do {
                for path in paths {
                    guard let url = store.transferURL(for: path) else { throw CocoaError(.fileNoSuchFile) }
                    try await prepareForTransfer(path, expectedURL: url)
                }
                let result = try await sessions.withClosedDocuments(at: targets) {
                    try await store.copy(paths: paths, toFolder: dest, conflictPolicy: policy)
                }
                applyCopied(result, into: dest)
            } catch let error as PartialFileOperationError<MoveResult> {
                applyCopied(error.completed, into: dest)
                showError(title: "粘贴失败", message: error.localizedDescription)
            } catch {
                showError(title: "粘贴失败", message: error.localizedDescription)
            }
        }
    }

    private func applyCopied(_ result: MoveResult, into dest: String) {
        for path in result.replacedPaths { shared.broadcastDeletedPrefix(path) }
        if let created = result.mapping.values.first {
            setExpanded(dest, true)
            revealTarget = created
        }
        if let firstConflict = result.conflicts.first {
            let rest = Array(result.conflicts.dropFirst().map(\.sourcePath))
            pendingMoveConflict = PendingMoveConflict(conflict: firstConflict, remainingPaths: rest, isCopy: true)
        }
    }

    /// 在“文件”中显示：用系统「文件」App 打开这个文件夹，或文件所在的文件夹（不调用已弃用的 canOpenURL，打不开再提示）。
    func revealInFilesApp(_ path: String) {
        guard let url = store.url(for: path) else { return }
        let folder = store.isFolder(path) ? url : url.deletingLastPathComponent()
        guard var components = URLComponents(url: folder, resolvingAgainstBaseURL: false) else { return }
        components.scheme = "shareddocuments"
        guard let filesURL = components.url else { return }
        UIApplication.shared.open(filesURL) { [weak self] opened in
            guard !opened else { return }
            MainActor.assumeIsolated {
                self?.showError(title: "无法在“文件”中显示", message: "“文件”App打不开这个位置。")
            }
        }
    }

    /// 打开时间线、打开 Git：iCloud 工作区与 Git 互斥；其余阶段 2 随 Git 工作台（libgit2）一起接入。
    func openGitOrTimeline(for path: String, isRoot: Bool) {
        if store.isInICloudWorkspace(path) {
            showToast("iCloud工作区不支持Git，同步.git可能导致仓库损坏")
            return
        }
        showToast(isRoot ? "Git工作台尚未推出" : "时间线尚未推出")
    }

    func rename(path: String, to newName: String) {
        Task {
            // P0：改名前必须先保存并关闭路径及其全部子路径下的会话，再走 NSFileCoordinator 移动
            do {
                let updated = try await sessions.withClosedDocuments(at: [path]) {
                    try await store.rename(path: path, to: newName)
                }
                shared.broadcastPathRewrite(from: path, to: updated)
            } catch {
                showError(title: "重新命名失败", message: error.localizedDescription)
            }
        }
    }

    func duplicate(path: String) {
        Task {
            do {
                let created = try await sessions.withClosedDocuments(at: [path]) {
                    try await store.duplicate(path: path)
                }
                revealTarget = created
            } catch {
                showError(title: "复制失败", message: error.localizedDescription)
            }
        }
    }

    func requestMove(_ paths: [String]) {
        presentSheet(.movePicker(MoveRequest(paths: paths)))
    }

    func moveToICloudRoot(paths: [String]) {
        Task {
            do {
                let result = try await sessions.withClosedDocuments(at: paths) {
                    try await store.moveToICloudDocumentsRoot(paths: paths)
                }
                applyMovedToICloudRoot(result)
            } catch let error as PartialFileOperationError<MoveResult> {
                applyMovedToICloudRoot(error.completed)
                showError(title: "移动失败", message: error.localizedDescription)
            } catch {
                showError(title: "移动失败", message: error.localizedDescription)
            }
        }
    }

    private func applyMovedToICloudRoot(_ result: MoveResult) {
        for (old, new) in result.mapping {
            shared.broadcastPathRewrite(from: old, to: new)
        }
        if !result.mapping.isEmpty {
            setLocationSectionExpanded(.iCloud, true)
        }
        if let first = result.mapping.values.first {
            let root = WorkspacePath.workspace(of: first)
            if !root.isEmpty && store.isFolder(root) { setExpanded(root, true) }
            revealTarget = first
        }
    }

    func moveToLocalRoot(paths: [String]) {
        Task {
            do {
                let result = try await sessions.withClosedDocuments(at: paths) {
                    try await store.moveToLocalDocumentsRoot(paths: paths)
                }
                applyMovedToLocalRoot(result)
            } catch let error as PartialFileOperationError<MoveResult> {
                applyMovedToLocalRoot(error.completed)
                showError(title: "移动失败", message: error.localizedDescription)
            } catch {
                showError(title: "移动失败", message: error.localizedDescription)
            }
        }
    }

    private func applyMovedToLocalRoot(_ result: MoveResult) {
        for (old, new) in result.mapping {
            shared.broadcastPathRewrite(from: old, to: new)
        }
        if !result.mapping.isEmpty {
            setLocationSectionExpanded(.workspace, true)
        }
        if let first = result.mapping.values.first {
            let root = WorkspacePath.workspace(of: first)
            if !root.isEmpty && store.isFolder(root) { setExpanded(root, true) }
            revealTarget = first
        }
    }

    func move(paths: [String], toFolder dest: String, policy: MoveConflictPolicy = .ask) {
        Task {
            let targets = replacementTargets(paths, in: dest, policy: policy)
            do {
                let result = try await sessions.withClosedDocuments(at: paths + targets) {
                    try await store.move(paths: paths, toFolder: dest, conflictPolicy: policy)
                }
                applyMoved(result, into: dest)
            } catch let error as PartialFileOperationError<MoveResult> {
                applyMoved(error.completed, into: dest)
                showError(title: "移动失败", message: error.localizedDescription)
            } catch {
                showError(title: "移动失败", message: error.localizedDescription)
            }
        }
    }

    /// 先关掉被替换的，再把移走的标签页、收藏改到新路径。
    private func applyMoved(_ result: MoveResult, into dest: String) {
        for path in result.replacedPaths { shared.broadcastDeletedPrefix(path) }
        for (old, new) in result.mapping {
            shared.broadcastPathRewrite(from: old, to: new)
        }
        if !result.mapping.isEmpty {
            setExpanded(dest, true)
        }
        if let firstConflict = result.conflicts.first {
            let rest = Array(result.conflicts.dropFirst().map(\.sourcePath))
            pendingMoveConflict = PendingMoveConflict(conflict: firstConflict, remainingPaths: rest)
        }
    }

    func resolveMoveConflict(_ pending: PendingMoveConflict, policy: MoveConflictPolicy) {
        pendingMoveConflict = nil
        let targets = [pending.conflict.sourcePath] + pending.remainingPaths
        if pending.isCopy {
            copyItems(targets, toFolder: pending.conflict.destinationFolder, policy: policy)
        } else {
            move(paths: targets, toFolder: pending.conflict.destinationFolder, policy: policy)
        }
    }

    func requestDelete(_ paths: [String]) {
        pendingDeleteRequest = PendingDeleteRequest(paths: paths, isPermanentFallback: false)
    }

    func confirmDelete(_ req: PendingDeleteRequest) {
        pendingDeleteRequest = nil
        Task {
            do {
                let result = try await sessions.withClosedDocuments(at: req.paths) {
                    try await store.trashOrDelete(paths: req.paths, permanently: req.isPermanentFallback)
                }
                for p in result.deletedPaths {
                    shared.broadcastDeletedPrefix(p)
                }
                if !result.needsPermanentConfirmation.isEmpty {
                    pendingDeleteRequest = PendingDeleteRequest(
                        paths: result.needsPermanentConfirmation,
                        isPermanentFallback: true
                    )
                }
            } catch let error as PartialFileOperationError<DeleteResult> {
                for p in error.completed.deletedPaths {
                    shared.broadcastDeletedPrefix(p)
                }
                showError(title: "删除失败", message: error.localizedDescription)
            } catch {
                showError(title: "删除失败", message: error.localizedDescription)
            }
        }
    }
}
