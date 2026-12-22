// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 后台出的错：文稿存不进、备份、同步、下载，还有窗口关了以后才出的错。不弹框，在每个窗口的页面顶上用横幅显示，
// 不打断打字，也不关掉正在看的快速查看、文件选择器（ADR-007「弹窗和横幅」）。先后、合并由 `MarkdownCore.NoticeBoard` 管。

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
        case download(String)
        /// 窗口关了以后，它发起的操作才出错。
        case operation(UUID)
    }

    var title: String?
    let message: String
    /// 能直接打开的那一篇。
    var document: String?
    var sessionID: SessionID?

    /// 没有地方放横幅时，轻提示里的那一句：和哪一篇有关的说全，要看得出是哪一篇。
    var brief: String { document == nil ? title ?? message : message }

    typealias Entry = NoticeBoard<Subject, WindowNotice>.Entry
}

extension WindowNotice.Subject {
    /// 越小越要紧。字没存住的在前，早就在那儿没人理的旧提示不能压在它前面。
    fileprivate var urgency: Int {
        switch self {
        case .saveFailed: 0
        case .backup(.writeFailed): 1
        case .operation: 2
        case .backup, .download: 3
        case .sync, .unreadablePreferences: 4
        }
    }

    /// 关掉横幅只是嫌它挡着，字还是没存住。
    fileprivate var outlivesDismissal: Bool { urgency < 2 }
}

extension SharedAppStore {
    /// 一个窗口现在该显示哪一条。`current`：当前页的会话，它自己存不进的排在最前。
    func notice(on current: SessionID?) -> WindowNotice.Entry? {
        func rank(_ entry: WindowNotice.Entry) -> Int { entry.subject == current.map(WindowNotice.Subject.saveFailed) ? -1 : entry.subject.urgency }
        // 一样要紧的，先来的在前（`min` 取头一个最小的）
        return notices.entries.filter { isOpen($0.subject, on: current) }.min { rank($0) < rank($1) }
    }

    /// 还用不用说。每次现看，不等通知。
    private func isOpen(_ subject: WindowNotice.Subject, on current: SessionID?) -> Bool {
        switch subject {
        case .saveFailed(let id):
            // 存进去了、关掉了、断开以后另存过副本了，都不用再说
            guard let session = sessions.session(id: id), session.lastSaveError != nil, session.needsAttentionBeforeLeaving else { return false }
            // 当前页上已经有别的横幅在说这一篇，不重复。停在别的页的接着说：那篇进了冲突、被删了，字还是没存住
            return id != current || !(session.isDetached || session.isFrozen || session.hasExternalConflict)
        case .download(let path):
            // 下载下来了就不用再说。已经不在列表里的留着，不然「已被移动或删除」那一句，重扫一次就没了
            return !store.isFile(path) || store.isCloudOnlyFile(path) || store.fileAvailability(for: path).canRequestDownload
        case .backup, .sync, .unreadablePreferences, .operation: return true
        }
    }

    private func post(_ notice: WindowNotice, about subject: WindowNotice.Subject) {
        notices.resolve { !isOpen($0, on: nil) }
        dismissedNotices.removeAll { $0.subject == subject }
        notices.post(notice, about: subject)
    }

    /// 关掉过、还没好的，窗口都离开前台以后放回来，下次打开又看得到。
    func restoreDismissedNotices() {
        for entry in dismissedNotices where isOpen(entry.subject, on: nil) { post(entry.notice, about: entry.subject) }
        dismissedNotices = []
    }

    func report(_ failure: DocumentSession.SaveFailure) {
        post(WindowNotice(title: "保存失败", message: failure.message, document: failure.path, sessionID: failure.sessionID),
             about: .saveFailed(failure.sessionID))
    }

    func report(_ alert: PendingErrorAlert) {
        post(WindowNotice(title: alert.title, message: alert.message, document: alert.blockingDocument, sessionID: alert.blockingSessionID),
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
        case .favoriteLimit: "iCloud个人收藏最多同步800条，超出的只保存在这台设备上。"
        case .quotaExceeded: "iCloud设置与收藏同步空间已满，请精简个人收藏后重试。"
        }
        post(WindowNotice(message: text), about: .sync(notice))
    }

    func reportUnreadablePreferences(restoredFromCloud: Bool) {
        post(WindowNotice(message: restoredFromCloud
            ? "个人收藏或设置无法读取，已按iCloud里的内容恢复。原有数据已另外保存。"
            : "个人收藏或设置无法读取，原有数据已另外保存。"), about: .unreadablePreferences)
    }

    func reportDownloadFailure(of path: String, _ error: Error) {
        post(WindowNotice(title: "无法下载“\(WorkspacePath.name(of: path))”", message: error.localizedDescription), about: .download(path))
    }

    /// 重新下载了，上次的错不用再说。
    func willDownload(_ path: String) {
        notices.resolve { $0 == .download(path) }
    }

    static func notice(of issue: SessionBackups.Issue) -> WindowNotice {
        switch issue {
        case .writeFailed:
            WindowNotice(title: "无法备份更改", message: "请检查本机可用空间。退出斟酌前，请保存文稿或另存副本。")
        case .unreadable:
            WindowNotice(title: "无法读取备份", message: "部分未保存的更改无法恢复。原备份已保留在本机。")
        case .removalFailed:
            WindowNotice(title: "无法移除备份", message: "下次打开斟酌时，可能会再次显示这份备份。")
        }
    }

    /// 横幅真的在窗口里露出来了，才记下「提示过了」。
    func noticeWasSeen(_ id: UUID) {
        switch notices.markSeen(id)?.subject {
        case .sync(let notice): preferencesSync?.noticeWasShown(notice)
        case .unreadablePreferences: hasToldUnreadablePreferences = true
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
