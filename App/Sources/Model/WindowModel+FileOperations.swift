// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// WindowModel 的文件操作：挂载外部文件夹、新建、导入、拷贝剪切粘贴、改名、移动、删除。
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

    /// 文件面板「＋」里的「导入文件…」：跟随默认新建位置。
    func requestImportDocument() {
        dismissKeyboard()
        // 在选择器出现前定下默认落点和账号。冻结时新发起的请求即使稍后恢复，也只导入本机。
        // iCloud 还在连接时定不下来，交回后等连接结果再定；签不出许可时同样留到交回再判断。
        let connecting = defaultCreateLocation == .iCloud
            && (shared.isICloudColdStartConnecting || store.isICloudContainerLoading)
        let target = connecting ? nil : try? store.importDestinationSnapshot(defaultToolbarDestination)
        fileImporterRequest = .importDocument(target: target)
    }

    /// 长按菜单「在此处…」「在此目录…」里的「导入文件…」：拷进目标目录。
    func requestImportFiles(into folder: String) {
        requestImportFiles(into: .folder(folder))
    }

    func requestImportFiles(into destination: CreateItemDestination) {
        dismissKeyboard()
        let snapshot: ImportDestinationSnapshot?
        if store.isICloudDestination(destination) {
            guard let bound = try? store.importDestinationSnapshot(destination) else {
                showError(title: "导入失败", message: FileImportIssue.destinationChanged.localizedDescription)
                return
            }
            snapshot = bound
        } else {
            snapshot = nil
        }
        fileImporterRequest = .importFiles(destination: destination, targetSnapshot: snapshot)
    }

    /// 长按菜单「在此处…」「在此目录…」里的「导入文件夹…」：整个拷进目标目录。
    func requestImportFolder(into folder: String) {
        requestImportFolder(into: .folder(folder))
    }

    func requestImportFolder(into destination: CreateItemDestination) {
        dismissKeyboard()
        let snapshot: ImportDestinationSnapshot?
        if store.isICloudDestination(destination) {
            guard let bound = try? store.importDestinationSnapshot(destination) else {
                showError(title: "导入失败", message: FileImportIssue.destinationChanged.localizedDescription)
                return
            }
            snapshot = bound
        } else {
            snapshot = nil
        }
        fileImporterRequest = .importFolder(destination: destination, targetSnapshot: snapshot)
    }

    /// 能不能在这个文件夹里新建、导入（长按菜单的「在此处…」「在此目录…」）。
    func canAddItems(in folder: String) -> Bool {
        store.isFolder(folder) && store.url(for: folder) != nil
            && !store.workspaceNeedsReauth(forPath: folder)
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
            case .importDocument(let target):
                // 选中的若已在工作区里就原地打开，只有需要拷贝时才核对发起时的落点。
                openIncomingFile(url, pickerTarget: target)
            case .importFiles(let destination, let targetSnapshot), .importFolder(let destination, let targetSnapshot):
                if store.isICloudDestination(destination) {
                    guard let snapshot = targetSnapshot,
                          let permit = snapshot.cloud,
                          permit.isCurrent,
                          store.canUseICloudImportGeneration(permit.generation)
                    else {
                        showError(title: "导入失败", message: FileImportIssue.destinationChanged.localizedDescription)
                        return
                    }
                    importItems(from: urls, into: snapshot)
                } else {
                    importItems(from: urls, into: destination)
                }
            }
        case .failure(let error):
            showError(title: "无法打开项目", message: error.localizedDescription)
        }
    }

    /// 冷启动先认领再异步处理；重复回调交给已经负责该路径的循环。
    func adoptLeftoverInboxCopies() {
        let urls = store.leftoverInboxCopies().filter { shared.claimInboxPath($0) }
        guard !urls.isEmpty else { return }
        Task {
            for url in urls { await processInbox(url) }
        }
    }

    func openIncomingFile(_ url: URL, pickerTarget: ImportDestinationSnapshot? = nil) {
        if store.isConsumedInboxCopy(url) { return }
        if store.isInboxItem(url) {
            guard shared.claimInboxPath(url) else { return }
            Task { await processInbox(url, pickerTarget: pickerTarget) }
        } else {
            Task { await importAndOpen(url, pickerTarget: pickerTarget) }
        }
    }

    private func processInbox(_ url: URL, pickerTarget: ImportDestinationSnapshot? = nil) async {
        defer { shared.finishInboxPath(url) }
        var previous: InboxDelivery?
        do {
            while store.isInboxItem(url), !store.isConsumedInboxCopy(url) {
                let current = try await WorkspaceStore.readInboxDelivery(at: url, key: WorkspaceStore.incomingPathKey(url))
                // 等待期间换了文件或正文就接着处理。同一份失败的交付不循环重试。
                guard current != previous else { break }
                previous = current
                await importAndOpen(url, inbox: current, pickerTarget: pickerTarget)
            }
        } catch {
            if !store.isConsumedInboxCopy(url) {
                showError(title: "无法导入文稿", message: error.localizedDescription)
            }
        }
    }

    private func importAndOpen(_ url: URL, inbox: InboxDelivery? = nil, pickerTarget: ImportDestinationSnapshot? = nil) async {
        do {
            if (shared.isICloudColdStartConnecting || store.isICloudContainerLoading)
                && ((pickerTarget == nil && defaultCreateLocation == .iCloud) || store.isOwnICloudContainerURL(url)) {
                await shared.waitForICloudStateResolution()
            }
            try await store.receiveIncomingFile(
                url: url, defaultLocation: defaultCreateLocation, inbox: inbox,
                fromPicker: pickerTarget != nil, pickerTarget: pickerTarget
            ) { ready in
                let path = ready.path
                let parent = WorkspacePath.parent(of: path)
                if !parent.isEmpty { setExpanded(parent, true) }
                let section = store.workspace(named: WorkspacePath.workspace(of: path))?.section
                    ?? (WorkspacePath.isICloudContainerPath(path) ? .iCloud : .workspace)
                setLocationSectionExpanded(section, true)
                openFile(path, inNewTab: currentPage != .startPage && currentDocument != path)
                if case .inPlace = ready { return }
                let root = section.sectionTitle(localDeviceName: store.localDevicePrefix)
                let folder = parent.isEmpty ? root : root + "/" + WorkspacePath.stripScopePrefix(parent)
                if case .reused = ready {
                    showToast("已打开“\(folder)”中的现有副本，原文件未修改。")
                } else {
                    showToast("已导入到“\(folder)”，打开的是副本，原文件未修改。")
                }
            }
        } catch let issue as FileImportIssue {
            switch issue {
            case .inboxReplaced: break // 同路径的新交付由负责这一路径的循环重新读取。
            case .destinationChanged:
                showError(title: "无法导入文稿", message: issue.localizedDescription)
            case .copiedButNotOpened:
                showError(title: "已导入，未打开", message: issue.localizedDescription)
            case .reusedButNotOpened:
                showError(title: "无法打开现有副本", message: issue.localizedDescription)
            }
        } catch {
            showError(title: "无法打开文稿", message: error.localizedDescription)
        }
    }

    func mountFolder(url: URL, replacingWorkspaceID: UUID?, revealAfterMount: Bool = false) {
        Task {
            do {
                if (shared.isICloudColdStartConnecting || store.isICloudContainerLoading) && store.isOwnICloudContainerURL(url) {
                    await shared.waitForICloudStateResolution()
                }
                let ws = try await store.mountExternalFolder(url: url, replacingWorkspaceID: replacingWorkspaceID)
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
        let id = store.workspace(named: name)?.id
        Task {
            // 先保存并关闭该工作区下全部打开会话，再释放安全作用域。关稿要等，等的时候前面的同名文件夹可能先被移除、名字顺移：
            // 按点「移除」那一刻的那一行认，名字变了就按新名字再关一遍，不移除错
            var unmounted = false
            do {
                while let id, let current = store.workspaces.first(where: { $0.id == id })?.name {
                    do {
                        unmounted = try await sessions.withClosedDocuments(at: [current]) { store.unmountExternalWorkspace(id) }
                        break
                    } catch FileOperationBlocked.changed where store.workspace(named: current)?.id != id {
                        continue
                    }
                }
            } catch {
                showFileOperationError(title: "无法移除工作区", error)
                return
            }
            guard unmounted else {
                showError(title: "无法移除工作区", message: "“\(name)”当前不可移除。")
                return
            }
            store.requestRescan()
        }
    }

    /// 文件面板「＋」新建文稿/文件夹：遵循「默认新建位置」（本地 / iCloud），对应位置存在「斟酌笔记」就建在其下，否则建在根目录；弹窗附带长按「在此处…」提示。
    func requestCreateFromFileTreeToolbar(_ kind: CreateItemKind) {
        requestCreate(kind, at: defaultToolbarDestination, showsLongPressHint: true)
    }

    /// 在本机工作区根目录创建顶级文件夹或文稿（用于空「本地工作区」分区入口）。
    func requestCreateInLocalWorkspaceRoot(_ kind: CreateItemKind) {
        requestCreate(kind, at: .appDocumentsRoot)
    }

    /// 在专属 iCloud 容器根目录创建顶级文件夹或文稿（用于空「iCloud工作区」分区入口）。
    func requestCreateInICloud(_ kind: CreateItemKind) {
        guard store.isICloudContainerAvailable else { return }
        requestCreate(kind, at: .iCloudDocumentsRoot)
    }

    /// 长按菜单「在此处…」「在此目录…」里的「新建文稿」；不给文件夹就按当前文稿和默认新建位置定（`targetDestinationForNewItem`）。
    func requestCreateDocument(in folder: String? = nil) {
        requestCreate(.file, at: (folder?.isEmpty == false) ? .folder(folder!) : targetDestinationForNewItem)
    }

    /// 长按菜单「在此处…」「在此目录…」里的「新建文件夹」；不给文件夹的时候同上。
    func requestCreateFolder(in folder: String? = nil) {
        requestCreate(.folder, at: (folder?.isEmpty == false) ? .folder(folder!) : targetDestinationForNewItem)
    }

    /// 弹出新建的命名框，名字按种类和目标位置里已有的项目给一个不重名的建议。上面五个入口只差目标位置和要不要提示长按
    /// （修复重构计划 3E-5）。
    private func requestCreate(_ kind: CreateItemKind, at destination: CreateItemDestination, showsLongPressHint: Bool = false) {
        dismissKeyboard()
        let suggestion = switch kind {
        case .file: store.suggestedNewDocumentName(at: destination)
        case .folder: store.suggestedNewFolderName(at: destination)
        }
        let permit = store.isICloudDestination(destination) ? (try? store.iCloudImportPermit()) : nil
        createItemRequest = CreateItemRequest(
            kind: kind,
            destination: destination,
            defaultName: suggestion,
            showsLongPressHint: showsLongPressHint,
            cloudPermit: permit
        )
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

    func confirmCreateItem(_ request: CreateItemRequest, inputName: String) {
        let trimmed = inputName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName = trimmed.isEmpty ? nil : trimmed
        if store.isICloudDestination(request.destination) {
            guard let permit = request.cloudPermit,
                  permit.isCurrent,
                  store.canUseICloudImportGeneration(permit.generation)
            else {
                showError(
                    title: request.kind == .folder ? "新建文件夹失败" : "新建文稿失败",
                    message: FileImportIssue.destinationChanged.localizedDescription
                )
                return
            }
            switch request.kind {
            case .file:
                createDocument(at: request.destination, named: effectiveName, cloudPermit: permit)
            case .folder:
                createFolder(at: request.destination, named: effectiveName, cloudPermit: permit)
            }
            return
        }
        switch request.kind {
        case .file:
            createDocument(at: request.destination, named: effectiveName)
        case .folder:
            createFolder(at: request.destination, named: effectiveName)
        }
    }

    /// 导入：拷进 `destination`，原件不动。只导入了一篇文稿时直接打开它，其余情况在文件面板里展开并滚到第一项。
    private func importItems(from sourceURLs: [URL], into destination: CreateItemDestination) {
        guard let target = try? store.importDestinationSnapshot(destination) else {
            showError(title: "导入失败", message: FileImportIssue.destinationChanged.localizedDescription)
            return
        }
        importItems(from: sourceURLs, into: target)
    }

    private func importItems(from sourceURLs: [URL], into target: ImportDestinationSnapshot) {
        Task {
            do {
                if let permit = target.cloud {
                    guard permit.isCurrent, store.canUseICloudImportGeneration(permit.generation) else {
                        throw FileImportIssue.destinationChanged
                    }
                }
                let hasCloudOnly = await FileCoordination.offPool {
                    WorkspaceStore.containsCloudOnlySource(in: sourceURLs)
                }
                if hasCloudOnly {
                    showToast("正在从iCloud下载所选项目…")
                }
                let imported = try await store.importItems(from: sourceURLs, into: target)
                guard let first = imported.first else { return }
                switch target.destination {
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

    func createDocument(
        at destination: CreateItemDestination,
        named customName: String? = nil,
        cloudPermit: ICloudImportPermit? = nil
    ) {
        let capturedPermit = cloudPermit ?? (store.isICloudDestination(destination) ? (try? store.iCloudImportPermit()) : nil)
        Task {
            do {
                if store.isICloudDestination(destination) {
                    guard let capturedPermit, capturedPermit.isCurrent, store.canUseICloudImportGeneration(capturedPermit.generation) else {
                        throw FileImportIssue.destinationChanged
                    }
                }
                let created = try await store.createDocument(at: destination, named: customName, cloudPermit: capturedPermit)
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

    func createDocumentAtFullPath(_ fullPath: String, cloudPermit: ICloudImportPermit? = nil) {
        let cloud = WorkspacePath.isICloudContainerPath(WorkspacePath.migratingLegacyLooseRootPath(fullPath))
        let permit = cloudPermit ?? (cloud ? try? store.iCloudImportPermit() : nil)
        Task {
            do {
                if cloud && permit?.isCurrent != true { throw FileImportIssue.destinationChanged }
                let created = try await store.createDocumentAtFullLogicalPath(fullPath, cloudPermit: permit)
                guard permit?.isCurrent != false else { throw FileImportIssue.destinationChanged }
                openFile(created)
            } catch {
                showError(title: "新建文稿失败", message: error.localizedDescription)
            }
        }
    }

    func createFolder(
        at destination: CreateItemDestination,
        named customName: String? = nil,
        cloudPermit: ICloudImportPermit? = nil
    ) {
        let capturedPermit = cloudPermit ?? (store.isICloudDestination(destination) ? (try? store.iCloudImportPermit()) : nil)
        Task {
            do {
                if store.isICloudDestination(destination) {
                    guard let capturedPermit, capturedPermit.isCurrent, store.canUseICloudImportGeneration(capturedPermit.generation) else {
                        throw FileImportIssue.destinationChanged
                    }
                }
                let created = try await store.createFolder(at: destination, named: customName, cloudPermit: capturedPermit)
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
        guard let url = store.url(for: path) else { return }
        pendingCopy = Task {
            do {
                try await prepareForTransfer(path, expectedURL: url)
                guard !Task.isCancelled else { return }
                setFileClipboard(.copy, path: path)
                UIPasteboard.general.url = url
            } catch {
                if !Task.isCancelled { showTransferError(title: "拷贝失败", error) }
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
              store.isFolder(destFolder), store.url(for: destFolder) != nil,
              store.isFile(item.path) || store.isFolder(item.path)
        else { return false }
        if item.operation == .cut && store.isRootWorkspace(item.path) { return false }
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
            guard let url = store.url(for: item.path) else { return }
            let destination: CreateItemDestination = isICloud ? .iCloudDocumentsRoot : .appDocumentsRoot
            let targetSnapshot = try? store.importDestinationSnapshot(destination)
            Task {
                do {
                    guard let targetSnapshot else { throw FileImportIssue.destinationChanged }
                    try await prepareForTransfer(item.path, expectedURL: url)
                    let created = try await store.importItems(from: [url], into: targetSnapshot)
                    if let first = created.first {
                        setLocationSectionExpanded(isICloud ? .iCloud : .workspace, true)
                        revealTarget = first
                    }
                } catch {
                    showFileOperationError(title: "粘贴失败", error)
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

    private func copyItems(
        _ paths: [String], toFolder dest: String, policy: MoveConflictPolicy,
        confirmedTargets: [String: ImportDiskIdentity]? = nil
    ) {
        let touchesICloud = store.isInICloudWorkspace(dest) || paths.contains { store.isInICloudWorkspace($0) }
        let cloudPermit = touchesICloud ? (try? store.iCloudImportPermit()) : nil
        let names = store.folderNames()
        Task {
            let targets = store.replacementTargets(paths, in: dest, policy: policy)
            do {
                if touchesICloud {
                    guard let cloudPermit, cloudPermit.isCurrent, store.canUseICloudImportGeneration(cloudPermit.generation) else {
                        throw FileImportIssue.destinationChanged
                    }
                }
                for path in paths {
                    guard let url = store.url(for: path) else { throw CocoaError(.fileNoSuchFile) }
                    try await prepareForTransfer(path, expectedURL: url)
                }
                let result = try await sessions.withClosedDocuments(at: targets) {
                    if touchesICloud {
                        guard let cloudPermit, cloudPermit.isCurrent, store.canUseICloudImportGeneration(cloudPermit.generation) else {
                            throw FileImportIssue.destinationChanged
                        }
                    }
                    return try await store.copy(
                        paths: paths, toFolder: dest, conflictPolicy: policy,
                        confirmedTargets: confirmedTargets, cloudPermit: cloudPermit
                    )
                }
                applyCopied(result, into: store.currentPath(dest, since: names))
            } catch let error as PartialFileOperationError<MoveResult> {
                applyCopied(error.completed, into: store.currentPath(dest, since: names))
                showError(title: "粘贴失败", message: error.localizedDescription)
            } catch {
                showFileOperationError(title: "粘贴失败", error)
            }
        }
    }

    private func applyCopied(_ result: MoveResult, into dest: String) {
        for path in result.replacedPaths { shared.publishInternalDelete(path) }
        if let created = result.mapping.values.first {
            setExpanded(dest, true)
            revealTarget = created
        }
        if let pending = PendingMoveConflict(conflicts: result.conflicts, isCopy: true) {
            pendingMoveConflict = pending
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
        let touchesICloud = store.isInICloudWorkspace(path)
        let cloudPermit = touchesICloud ? (try? store.iCloudImportPermit()) : nil
        let names = store.folderNames()
        Task {
            // P0：改名前必须先保存并关闭路径及其全部子路径下的会话，再走 NSFileCoordinator 移动
            do {
                if touchesICloud {
                    guard let cloudPermit, cloudPermit.isCurrent, store.canUseICloudImportGeneration(cloudPermit.generation) else {
                        throw FileImportIssue.destinationChanged
                    }
                }
                let updated = try await sessions.withClosedDocuments(at: [path]) {
                    try await store.rename(path: path, to: newName, cloudPermit: cloudPermit)
                }
                shared.publishInternalRewrites([store.currentPath(path, since: names): updated])
            } catch {
                showFileOperationError(title: "重新命名失败", error)
            }
        }
    }

    func duplicate(path: String) {
        let touchesICloud = store.isInICloudWorkspace(path)
        let cloudPermit = touchesICloud ? (try? store.iCloudImportPermit()) : nil
        Task {
            do {
                if touchesICloud {
                    guard let cloudPermit, cloudPermit.isCurrent, store.canUseICloudImportGeneration(cloudPermit.generation) else {
                        throw FileImportIssue.destinationChanged
                    }
                }
                let created = try await sessions.withClosedDocuments(at: [path]) {
                    try await store.duplicate(path: path, cloudPermit: cloudPermit)
                }
                revealTarget = created
            } catch {
                showFileOperationError(title: "复制失败", error)
            }
        }
    }

    func requestMove(_ paths: [String]) {
        presentSheet(.movePicker(MoveRequest(paths: paths)))
    }

    func moveToICloudRoot(paths: [String]) {
        // 发起操作时同步绑定当前 iCloud 容器许可：即使任务还没启动前就收到换号或冻结通知，也要立即中止。
        let cloudPermit = try? store.iCloudImportPermit()
        Task {
            do {
                guard let cloudPermit, cloudPermit.isCurrent, store.canUseICloudImportGeneration(cloudPermit.generation),
                      !store.isICloudFrozen, !sessions.isICloudFrozen
                else {
                    throw FileImportIssue.destinationChanged
                }
                let result = try await sessions.withClosedDocuments(at: paths) {
                    guard cloudPermit.isCurrent, store.canUseICloudImportGeneration(cloudPermit.generation),
                          !store.isICloudFrozen, !sessions.isICloudFrozen
                    else {
                        throw FileImportIssue.destinationChanged
                    }
                    return try await store.moveToICloudDocumentsRoot(paths: paths, cloudPermit: cloudPermit)
                }
                applyMovedToRoot(result, in: .iCloud)
            } catch let error as PartialFileOperationError<MoveResult> {
                applyMovedToRoot(error.completed, in: .iCloud)
                showError(title: "移动失败", message: error.localizedDescription)
            } catch {
                showFileOperationError(title: "移动失败", error)
            }
        }
    }

    func moveToLocalRoot(paths: [String]) {
        let touchesICloud = paths.contains { store.isInICloudWorkspace($0) }
        let cloudPermit = touchesICloud ? (try? store.iCloudImportPermit()) : nil
        Task {
            do {
                if touchesICloud {
                    guard let cloudPermit, cloudPermit.isCurrent, store.canUseICloudImportGeneration(cloudPermit.generation) else {
                        throw FileImportIssue.destinationChanged
                    }
                }
                let result = try await sessions.withClosedDocuments(at: paths) {
                    try await store.moveToLocalDocumentsRoot(paths: paths, cloudPermit: cloudPermit)
                }
                applyMovedToRoot(result, in: .workspace)
            } catch let error as PartialFileOperationError<MoveResult> {
                applyMovedToRoot(error.completed, in: .workspace)
                showError(title: "移动失败", message: error.localizedDescription)
            } catch {
                showFileOperationError(title: "移动失败", error)
            }
        }
    }

    /// 挪到 iCloud 或本机根目录以后（挪了一半出错时是挪过去的那些）：标签页、收藏改到新路径，展开目标那一个分区，
    /// 滚到挪过去的第一项，它是根文件夹就把它展开。两个方向只差展开哪个分区（修复重构计划 3E-5）。
    private func applyMovedToRoot(_ result: MoveResult, in section: WorkspaceSection) {
        shared.publishInternalRewrites(result.mapping)
        if !result.mapping.isEmpty {
            setLocationSectionExpanded(section, true)
        }
        if let first = result.mapping.values.first {
            let root = WorkspacePath.workspace(of: first)
            if !root.isEmpty && store.isFolder(root) { setExpanded(root, true) }
            revealTarget = first
        }
    }

    func move(
        paths: [String], toFolder dest: String, policy: MoveConflictPolicy = .ask,
        confirmedTargets: [String: ImportDiskIdentity]? = nil
    ) {
        let touchesICloud = store.isInICloudWorkspace(dest) || paths.contains { store.isInICloudWorkspace($0) }
        let cloudPermit = touchesICloud ? (try? store.iCloudImportPermit()) : nil
        let names = store.folderNames()
        Task {
            let targets = store.replacementTargets(paths, in: dest, policy: policy)
            do {
                if touchesICloud {
                    guard let cloudPermit, cloudPermit.isCurrent, store.canUseICloudImportGeneration(cloudPermit.generation) else {
                        throw FileImportIssue.destinationChanged
                    }
                }
                let result = try await sessions.withClosedDocuments(at: paths + targets) {
                    if touchesICloud {
                        guard let cloudPermit, cloudPermit.isCurrent, store.canUseICloudImportGeneration(cloudPermit.generation) else {
                            throw FileImportIssue.destinationChanged
                        }
                    }
                    return try await store.move(
                        paths: paths, toFolder: dest, conflictPolicy: policy,
                        confirmedTargets: confirmedTargets, cloudPermit: cloudPermit
                    )
                }
                applyMoved(result, into: store.currentPath(dest, since: names))
            } catch let error as PartialFileOperationError<MoveResult> {
                applyMoved(error.completed, into: store.currentPath(dest, since: names))
                showError(title: "移动失败", message: error.localizedDescription)
            } catch {
                showFileOperationError(title: "移动失败", error)
            }
        }
    }

    /// 先关掉被替换的，再把移走的标签页、收藏改到新路径。
    private func applyMoved(_ result: MoveResult, into dest: String) {
        for path in result.replacedPaths { shared.publishInternalDelete(path) }
        shared.publishInternalRewrites(result.mapping)
        if !result.mapping.isEmpty {
            setExpanded(dest, true)
        }
        if let pending = PendingMoveConflict(conflicts: result.conflicts, isCopy: false) {
            pendingMoveConflict = pending
        }
    }

    func resolveMoveConflict(_ request: PendingMoveConflict, policy: MoveConflictPolicy) {
        guard let pending = pendingMoveConflict, pending.id == request.id else { return }
        pendingMoveConflict = nil
        let targets = [pending.conflict.sourcePath] + pending.remainingPaths
        if pending.isCopy {
            copyItems(targets, toFolder: pending.conflict.destinationFolder, policy: policy, confirmedTargets: pending.replacementIdentities)
        } else {
            move(paths: targets, toFolder: pending.conflict.destinationFolder, policy: policy, confirmedTargets: pending.replacementIdentities)
        }
    }

    func makeDeleteRequest(_ paths: [String], permanently: Bool = false) -> PendingDeleteRequest {
        var targets: [String: DeleteTarget] = [:]
        for path in paths {
            targets[path] = store.deleteTarget(for: path, document: sessions.existingSession(for: path)?.document)
        }
        return PendingDeleteRequest(paths: paths, isPermanentFallback: permanently, targets: targets)
    }

    func requestDelete(_ paths: [String]) {
        pendingDeleteRequest = makeDeleteRequest(paths)
    }

    func dismissDelete(_ request: PendingDeleteRequest?) {
        guard let request else { return }
        if pendingDeleteRequest == request { pendingDeleteRequest = nil }
        if folderDeleteRequest == request { folderDeleteRequest = nil }
    }

    func confirmDelete(_ req: PendingDeleteRequest) {
        guard pendingDeleteRequest == req || folderDeleteRequest == req else { return }
        dismissDelete(req)
        Task {
            do {
                guard req.stillMatches(store) else { throw FileOperationBlocked.changed(WorkspacePath.name(of: req.paths.first ?? "")) }
                let result = try await sessions.withClosedDocuments(at: req.paths) {
                    try await store.trashOrDelete(paths: req.paths, permanently: req.isPermanentFallback, confirmed: req.targets)
                }
                for p in result.deletedPaths {
                    shared.publishInternalDelete(p)
                }
                if !result.needsPermanentConfirmation.isEmpty, pendingDeleteRequest == nil {
                    let fallback = PendingDeleteRequest(
                        paths: result.needsPermanentConfirmation, isPermanentFallback: true, targets: req.targets
                    )
                    if fallback.stillMatches(store) { pendingDeleteRequest = fallback }
                }
            } catch let error as PartialFileOperationError<DeleteResult> {
                for p in error.completed.deletedPaths {
                    shared.publishInternalDelete(p)
                }
                showError(title: "删除失败", message: error.localizedDescription)
            } catch {
                showFileOperationError(title: "删除失败", error)
            }
        }
    }
}
