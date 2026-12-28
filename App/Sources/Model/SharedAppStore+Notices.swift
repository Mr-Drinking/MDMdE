// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 后台出的错：文稿存不进、备份、同步、下载，还有窗口关了以后才出的错。不弹框，在每个窗口的页面顶上用横幅显示，
// 不打断打字，也不关掉正在看的快速查看、文件选择器（ADR-007「弹窗和横幅」）。同一件事合成一条由 `MarkdownCore.NoticeBoard` 管，先显示哪一条看 `urgency`。

import Foundation
import MarkdownCore

/// 横幅上的一条。
struct WindowNotice: Equatable {
    /// 说的是哪件事，同一件事只有一条。
    enum Subject: Hashable {
        case saveFailed(SessionID)
        case backup(SessionBackups.Issue)
        case sync(CloudPreferencesSync.Notice)
        /// 个人收藏或设置读不出来。
        case unreadablePreferences
        /// 外部文件夹的挂载表读不出来，有的文件夹没有列出。
        case unreadableFolders
        case download(WorkspacePath)
        /// 窗口关了以后，它发起的操作才出错。
        case operation(UUID)
    }

    var title: String?
    let message: String
    /// 横幅显示不出来时，轻提示里的那一句：短，不带句号；和哪一篇有关的要看得出是哪一篇。
    let brief: String
    /// 能直接打开的那一篇。
    var sessionID: SessionID?

    typealias Entry = NoticeBoard<Subject, WindowNotice>.Entry
}

extension WindowNotice.Subject {
    /// 越小越要紧。备份写不进的排最前：存不进还有备份接着，备份也写不进，退出就丢字了。然后是存不进的，正在看的那一篇在前。
    /// 早就在那儿没人理的旧提示不能压在它们前面。
    fileprivate func urgency(on current: SessionID?) -> Int {
        switch self {
        case .backup(.writeFailed): 0
        case .saveFailed(let id): id == current ? 1 : 2
        case .operation: 3
        case .backup, .download: 4
        case .sync, .unreadablePreferences, .unreadableFolders: 5
        }
    }

    /// 关掉横幅只是嫌它挡着，字还是没存住。
    fileprivate var outlivesDismissal: Bool { urgency(on: nil) < 3 }
}

extension SharedAppStore {
    /// 一个窗口现在该显示哪一条。`current`：当前页的会话。
    func notice(on current: SessionID?) -> WindowNotice.Entry? {
        // 一样要紧的，先来的在前（`min` 取头一个最小的）
        notices.entries.filter { isOpen($0.subject, on: current) }.min { $0.subject.urgency(on: current) < $1.subject.urgency(on: current) }
    }

    /// 刚来、还没人看过，这个窗口现在又显示不出来的那一条：排在 `shown` 后面，或者打字时没有地方放（`shown` 是 nil）。用轻提示说一声。
    func waitingNotice(on current: SessionID?, behind shown: UUID?) -> WindowNotice.Entry? {
        notices.entries.last { $0.id != shown && !$0.isSeen && isOpen($0.subject, on: current) }
    }

    /// 眼下用不用说。每次现看，不等通知。
    private func isOpen(_ subject: WindowNotice.Subject, on current: SessionID?) -> Bool {
        guard !isSettled(subject) else { return false }
        guard case .saveFailed(let id) = subject, let session = sessions.session(id: id) else { return true }
        // 断开以后另存过副本了，没有要保住的字
        guard session.needsAttentionBeforeLeaving else { return false }
        // 当前页上已经有别的横幅在说这一篇，不重复。停在别的页的接着说：那篇进了冲突、被删了，字还是没存住
        return id != current || !(session.isDetached || session.isFrozen || session.hasExternalConflict)
    }

    /// 已经了结：存进去了、文稿关了，下载下来了（文件夹看里面各级文件）。
    private func isSettled(_ subject: WindowNotice.Subject) -> Bool {
        switch subject {
        case .saveFailed(let id): sessions.session(id: id)?.lastSaveError == nil
        // 已经不在列表里的不算，不然「已被移动或删除」那一句，重扫一次就没了
        case .download(let path):
            (store.isFile(path) || store.isFolder(path)) && !store.isCloudOnlyFile(path) && !store.canRequestDownload(for: path)
        case .backup, .sync, .unreadablePreferences, .unreadableFolders, .operation: false
        }
    }

    /// 了结了的真的去掉，不只是藏着：那个文件后来改了名、删掉了，横幅会再冒出来。
    var hasSettledNotices: Bool { notices.entries.contains { isSettled($0.subject) } }
    func dropSettledNotices() { notices.resolve(where: isSettled) }

    private func post(_ notice: WindowNotice, about subject: WindowNotice.Subject) {
        dropSettledNotices()
        dismissedNotices.removeAll { $0.subject == subject }
        notices.post(notice, about: subject)
    }

    /// 关掉过、还没好的，窗口都离开前台以后放回来，下次打开又看得到。
    func restoreDismissedNotices() {
        for entry in dismissedNotices where isOpen(entry.subject, on: nil) { post(entry.notice, about: entry.subject) }
        dismissedNotices = []
    }

    func report(_ failure: DocumentSession.SaveFailure) {
        post(WindowNotice(title: "保存失败", message: failure.message, brief: "无法保存“\(failure.path.name)”",
                          sessionID: failure.sessionID),
             about: .saveFailed(failure.sessionID))
    }

    func report(_ alert: PendingErrorAlert) {
        let blocker = alert.blockingDocument.map { "，请先处理“\($0.name)”" }
        post(WindowNotice(title: alert.title, message: alert.message, brief: alert.title + (blocker ?? ""),
                          sessionID: alert.blockingSessionID),
             about: .operation(alert.id))
    }

    func report(_ issue: SessionBackups.Issue) {
        post(Self.notice(of: issue), about: .backup(issue))
    }

    /// 备份又写得进了：「退出前请保存」不用再说。
    func backupRecovered(from issue: SessionBackups.Issue) {
        notices.resolve { $0 == .backup(issue) }
        dismissedNotices.removeAll { $0.subject == .backup(issue) }
    }

    func report(_ notice: CloudPreferencesSync.Notice) {
        let text = switch notice {
        case .favoriteLimit: "iCloud个人收藏最多同步800条，超出的只保存在此设备上"
        case .quotaExceeded: "iCloud设置与个人收藏同步空间已满，请精简个人收藏后重试"
        }
        post(WindowNotice(message: text + "。", brief: text), about: .sync(notice))
    }

    func reportUnreadablePreferences(restoredFromCloud: Bool) {
        post(WindowNotice(message: restoredFromCloud
            ? "个人收藏或设置无法读取，已按iCloud里的内容恢复。原有数据已另外保存。"
            : "个人收藏或设置无法读取，原有数据已另外保存。", brief: "无法读取个人收藏或设置"), about: .unreadablePreferences)
    }

    /// 重新打开的是新的一行，原来那几行里的收藏、标签页接不回来，要说清楚。
    func reportUnreadableFolders() {
        post(WindowNotice(message: "部分外部文件夹无法读取，请重新打开，并重新收藏其中的文稿。原有数据已另外保存。", brief: "无法读取部分外部文件夹"),
             about: .unreadableFolders)
    }

    func reportDownloadFailure(of path: WorkspacePath, _ error: Error) {
        let title = "无法下载“\(path.name)”"
        post(WindowNotice(title: title, message: error.localizedDescription, brief: title), about: .download(path))
    }

    /// 重新下载了，上次的错不用再说。
    func willDownload(_ path: WorkspacePath) {
        notices.resolve { $0 == .download(path) }
    }

    /// iCloud 用不了了、关掉了、换了账号：里面的文件下载失败不用再说。
    func dismissICloudDownloadNotices() {
        notices.resolve { if case .download(let path) = $0 { path.isInICloud } else { false } }
    }

    static func notice(of issue: SessionBackups.Issue) -> WindowNotice {
        switch issue {
        case .writeFailed:
            WindowNotice(title: "无法备份更改", message: "请检查本机可用空间。退出斟酌前，请保存文稿或另存副本。", brief: "无法备份更改")
        case .unreadable:
            WindowNotice(title: "无法读取备份", message: "部分未保存的更改无法恢复。原备份已保留在本机。", brief: "无法读取备份")
        case .removalFailed:
            WindowNotice(title: "无法移除备份", message: "下次打开斟酌时，可能会再次显示这份备份。", brief: "无法移除备份")
        }
    }

    /// 横幅真的在窗口里露出来了，才记下「提示过了」。
    func noticeWasSeen(_ id: UUID) {
        switch notices.markSeen(id)?.subject {
        case .sync(let notice): preferencesSync?.noticeWasShown(notice)
        case .unreadablePreferences: hasToldUnreadablePreferences = true
        case .unreadableFolders: toldUnreadableFolderTables = store.unreadableFolderTableCount
        case .saveFailed, .backup, .download, .operation, nil: break
        }
    }

    /// 用户关掉了横幅。
    func dismissNotice(_ id: UUID) {
        guard let entry = notices.dismiss(id) else { return }
        if entry.subject == .backup(.unreadable) { acknowledgeUnreadableBackups() }
        if entry.subject.outlivesDismissal { dismissedNotices.append(entry) }
    }
}
