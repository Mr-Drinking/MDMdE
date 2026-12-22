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
        backups.onIssue = { [weak self] issue in
            guard let self else { return }
            let notice = Self.backupNotice(issue)
            if issue == .unreadable { unreadableBackupNoticeID = notice.id }
            enqueueBackupNotice(notice)
        }
        do {
            _ = try FileManager.default.attributesOfItem(atPath: folder.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return
        } catch {
            enqueueBackupNotice(Self.backupNotice(.unreadable))
            return
        }
        scanningBackups = true
        Task { [weak self] in
            let drafts = await backups.list()
            guard let self else { return }
            waitingBackups = drafts
            restoreWaitingBackups()
            scanningBackups = false
        }
    }

    var backupWindow: WindowModel? {
        let ready = registeredWindows.filter(\.acceptsBackups)
        return ready.first(where: \.isPrimaryTabPersistence) ?? ready.first
    }

    func waitingForBackup(of path: String) -> Bool {
        scanningBackups || waitingBackups.contains { $0.logicalPath == path }
    }

    /// 本机文稿不等云盘和外部文件夹。没有窗口时不消费清单，容器尚未接好、文件夹还没扫到时不借旧索引。
    func restoreWaitingBackups() {
        guard !waitingBackups.isEmpty, let win = backupWindow else { return }
        let pending = waitingBackups
        waitingBackups = []
        for saved in pending {
            let path = saved.logicalPath
            if WorkspacePath.isICloudContainerPath(path),
               isICloudColdStartConnecting || store.isAwaitingICloudIndex || isReloadingFrozenICloud {
                waitingBackups.append(saved)
                continue
            }
            // 外部文件夹还没扫到，不知道原件在不在
            if store.isAwaitingFirstScan(path) {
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
                onSaveError: { [weak win] in win?.showError(title: "保存失败", message: $0.message) },
                assetFolderSetting: { [store] in store.assetFolderSetting(forDocument: $0) },
                imagePasteFormat: { [weak self] in self?.imagePasteFormat ?? .original },
                onFilesChanged: { [store] in store.requestRescan() }
            ) else { continue }
            win.bindRecoveredSession(session, originalTabs: draft.tabIDs)
        }
    }

    static func backupNotice(_ issue: SessionBackups.Issue) -> PendingErrorAlert {
        switch issue {
        case .writeFailed:
            PendingErrorAlert(title: "无法备份更改", message: "请检查本机可用空间。退出斟酌前，请保存文稿或另存副本。")
        case .unreadable:
            PendingErrorAlert(title: "无法读取备份", message: "部分未保存的更改无法恢复。原备份已保留在本机。")
        case .removalFailed:
            PendingErrorAlert(title: "无法移除备份", message: "下次打开斟酌时，可能会再次显示这份备份。")
        }
    }

    /// 窗口真正处理了提示才出队，未显示就注销时仍可交给别的窗口。
    func enqueueBackupNotice(_ notice: PendingErrorAlert) {
        backupNotices.append(notice)
        deliverBackupNotice()
    }

    func deliverBackupNotice() {
        guard let notice = backupNotices.first,
              !registeredWindows.contains(where: { $0.pendingErrorAlert?.id == notice.id }),
              let win = registeredWindows.first(where: { $0.acceptsBackups && $0.windowScene?.activationState == .foregroundActive }) ?? backupWindow,
              win.pendingErrorAlert == nil else { return }
        win.pendingErrorAlert = notice
    }

    func didDismissAlert(_ alert: PendingErrorAlert) {
        if alert.id == unreadableBackupNoticeID, let backups = sessions.backups {
            // 用户看过了：这几份以后不再提示，除非内容变了或又多了认不出的。
            unreadableBackupNoticeID = nil
            backups.acknowledgedUnreadable.formUnion(backups.unreadable)
            defaults.set(backups.acknowledgedUnreadable.sorted(), forKey: Self.acknowledgedUnreadableKey)
        }
        if alert.id == backupNotices.first?.id { backupNotices.removeFirst() }
        if !backupNotices.isEmpty { Task { [weak self] in self?.deliverBackupNotice() } }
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
                  tab.documentPath == path || tab.documentPath == nil,
                  sessionIDByTab[tab.id].flatMap({ sessions.session(id: $0) }) == nil else { continue }
            if tab.documentPath == nil { tabs[index].navigate(to: .document(path), display: .edit) }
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
