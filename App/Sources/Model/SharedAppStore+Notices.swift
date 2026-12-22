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
}

extension SharedAppStore {
    /// 每个窗口现在该显示哪一条。存不进的那篇后来存进去了、关掉了，或者页面上已经有别的横幅在说它，就不用再说。
    var currentNotice: NoticeBoard<WindowNotice.Subject, WindowNotice>.Entry? {
        notices.entries.first { isOpen($0.subject) }
    }

    private func isOpen(_ subject: WindowNotice.Subject) -> Bool {
        guard case .saveFailed(let id) = subject else { return true }
        guard let session = sessions.session(id: id), session.lastSaveError != nil else { return false }
        return !session.isClosed && !session.isDetached && !session.isFrozen && !session.hasExternalConflict
    }

    private func post(_ notice: WindowNotice, about subject: WindowNotice.Subject) {
        notices.resolve { !isOpen($0) }
        notices.post(notice, about: subject)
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

    func reportDownloadFailure(of path: String, title: String, _ error: Error) {
        post(WindowNotice(title: title, message: error.localizedDescription), about: .download(path))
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

    /// 横幅真的在窗口里露出来了，才告诉同步那一边「提示过了」。
    func noticeWasSeen(_ id: UUID) {
        if case .sync(let notice) = notices.markSeen(id)?.subject { preferencesSync?.noticeWasShown(notice) }
    }

    /// 用户关掉了横幅。
    func dismissNotice(_ id: UUID) {
        if notices.dismiss(id)?.subject == .backup(.unreadable) { acknowledgeUnreadableBackups() }
    }
}
