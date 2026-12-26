// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import MarkdownCore

extension SharedAppStore {
    /// 导入所用的代次每次启动都不同。备份的代次须跨启动保留，换号、断连或根目录改变才作废。
    private static let generationKey = "mdmde_backupContainerGeneration_v1"
    /// 已在窗口里提示过、用户点掉了的认不出的备份（文件名和内容摘要）。记录本身留在备份目录里。
    private static let acknowledgedUnreadableKey = "mdmde_acknowledgedUnreadableBackups_v1"

    func advanceBackupGeneration() {
        backupGeneration = UUID()
        defaults.set(backupGeneration.uuidString, forKey: Self.generationKey)
    }

    func configureSessionOrigins() {
        if let value = defaults.string(forKey: Self.generationKey), let generation = UUID(uuidString: value) {
            backupGeneration = generation
        } else {
            advanceBackupGeneration()
        }
        sessions.backupOrigin = { [weak self] path, url in
            guard let self else { return nil }
            let info = try? FileManager.default.attributesOfItem(atPath: url.path)
            let fileID = (info?[.systemFileNumber] as? NSNumber)?.stringValue
            let cloud = WorkspacePath.isICloudContainerPath(path) || store.isOwnICloudContainerURL(url)
            let hasCloudAccount = cloud && iCloudSync != nil
            return BackupOrigin(url: url, fileID: fileID,
                                account: hasCloudAccount ? iCloudSync?.connectedAccount : nil,
                                generation: hasCloudAccount ? backupGeneration : nil)
        }
        sessions.backupTabIDs = { [weak self] id in
            self?.registeredWindows.flatMap { win in
                win.tabs.filter { win.existingSession(for: $0)?.id == id }.map(\.id)
            } ?? []
        }
        if let live = iCloudSync?.liveIdentityDataProvider {
            store.cloudAccountCheck = { [weak self] in
                let confirmed = self?.iCloudFreeze.confirmedAccount
                let connected = self?.iCloudSync?.connectedAccount
                let matches = confirmed.flatMap { account in
                    connected.map { SyncAccountIdentity.isSame(account, $0) }
                } == true
                return ICloudAccountCheck(expected: matches ? confirmed : nil, live: live)
            }
        }
    }

    func configureBackups(in folder: URL) {
        guard let backups = sessions.backups else { return }
        backups.acknowledgedUnreadable = Set(defaults.stringArray(forKey: Self.acknowledgedUnreadableKey) ?? [])
        backups.onIssue = { [weak self] in self?.report($0) }
        backups.onRecovery = { [weak self] in self?.backupRecovered(from: $0) }
        do {
            _ = try FileManager.default.attributesOfItem(atPath: folder.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return
        } catch {
            report(.unreadable)
            return
        }
        scanningBackups = true
        Task { [weak self] in
            let drafts = await backups.list()
            guard let self else { return }
            waitingBackups = drafts
            restoreWaitingBackups()
            scanningBackups = false
            dropMissingRecords()
        }
    }

    var backupWindow: WindowModel? {
        let ready = registeredWindows.filter(\.acceptsBackups)
        return ready.first(where: \.isPrimaryTabPersistence) ?? ready.first
    }

    func waitingForBackup(of path: String) -> Bool {
        scanningBackups || waitingBackups.contains { $0.logicalPath == path }
    }

    /// 各等各的那一份：没有结果的、读不出的先留着，不知道原件在不在；本机文稿不等云盘和外部文件夹。没有窗口时不消费清单。
    func restoreWaitingBackups() {
        guard !waitingBackups.isEmpty, let win = backupWindow else { return }
        let pending = waitingBackups
        waitingBackups = []
        for saved in pending {
            let path = saved.logicalPath
            let stage = store.stage(ofPath: path)
            if stage == .waiting || stage == .incomplete || (isReloadingFrozenICloud && WorkspacePath.isICloudContainerPath(path)) {
                waitingBackups.append(saved)
                continue
            }
            guard sessions.session(id: saved.id) == nil else { continue }
            let draft = saved.relocated(to: store.candidateFileAddress(for: path))
            let url = store.url(for: path) ?? draft.origin.url
            guard let session = sessions.session(
                for: path, restoring: draft, fileURL: url, preferences: editorPreferences,
                onOpenLink: { [weak win] in win?.openMarkdownLink($0, fromDocument: $1, inNewTab: $2) },
                onShowToast: { [weak win] in win?.showToast($0) },
                onSaveError: { [weak self] in self?.report($0) },
                assetFolderSetting: { [store] in store.assetFolderSetting(forDocument: $0) },
                imagePasteFormat: { [weak self] in self?.imagePasteFormat ?? .original },
                onFilesChanged: { [store] in store.requestRescan() }
            ) else { continue }
            win.bindRecoveredSession(session, originalTabs: draft.tabIDs)
        }
    }

    /// 所在的外部文件夹换了名字，还等着的备份跟着换，不然按旧名字就找不到了。磁盘上的也当场换：没等到就退出的，下次启动还认得。
    func renameWaitingBackups(using mappings: [String: String]) {
        for index in waitingBackups.indices {
            guard let path = WorkspacePathMigration.rewritten(waitingBackups[index].logicalPath, using: mappings) else { continue }
            waitingBackups[index] = waitingBackups[index].renamed(to: path)
            sessions.backups?.write(waitingBackups[index])
        }
    }

    /// 用户看过了：这几份以后不再提示，除非内容变了或又多了认不出的。
    func acknowledgeUnreadableBackups() {
        guard let backups = sessions.backups else { return }
        backups.acknowledgedUnreadable.formUnion(backups.unreadable)
        defaults.set(backups.acknowledgedUnreadable.sorted(), forKey: Self.acknowledgedUnreadableKey)
    }
}

extension WindowModel {
    /// 优先原标签页。原页已换成另一篇时另开一页，不能按路径合并同名的两个会话。
    func bindRecoveredSession(_ session: DocumentSession, originalTabs: [UUID]) {
        let path = session.logicalPath
        var found = false
        for index in tabs.indices {
            let tab = tabs[index]
            guard originalTabs.contains(tab.id), !isSettlingTabs([tab.id]),
                  tab.documentPath == path || tab.currentPage == .startPage,
                  sessionIDByTab[tab.id].flatMap({ sessions.session(id: $0) }) == nil else { continue }
            if tab.currentPage == .startPage { tabs[index].navigate(to: .document(path), display: .edit) }
            sessionIDByTab[tab.id] = session.id
            found = true
        }
        if found { return }
        var tab = BrowserTab(page: .document(path))
        if let id = originalTabs.first(where: { id in !tabs.contains { $0.id == id } }) { tab.id = id }
        let replace = tabs.count == 1 && currentTab.isEmptyStartPage && !isSettlingTabs([selectedID])
        if replace { tabs = [tab] } else { tabs.append(tab) }
        sessionIDByTab[tab.id] = session.id
        if replace || currentTab.isEmptyStartPage { selectedID = tab.id }
    }
}
