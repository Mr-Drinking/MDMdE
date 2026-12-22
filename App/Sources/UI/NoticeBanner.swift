// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 后台出的错，显示在每个窗口的页面顶上，不挡操作（SharedAppStore+Notices.swift）。
// 存不进的那篇存进去了、关掉了，横幅自己收起；别的留到用户关掉。

import MarkdownCore
import SwiftUI

struct NoticeBanner: View {
    @Environment(WindowModel.self) private var model

    /// 真的看得见：窗口在前台，上面没有盖着别的。看见了才算提示过。
    private var isInSight: Bool {
        model.isSceneActive && !model.hasAnyModalPresented && (model.usesSidebarLayout || model.fileTreeDetent != .large)
    }

    var body: some View {
        let entry = model.shared.currentNotice
        Group {
            if let entry { card(entry.notice, subject: entry.subject, id: entry.id) }
        }
        .animation(.snappy(duration: 0.24), value: entry?.id)
        .onChange(of: isInSight ? entry?.id : nil, initial: true) { _, id in
            guard let id, let entry, entry.id == id else { return }
            if !entry.isSeen {
                AccessibilityNotification.Announcement([entry.notice.title, entry.notice.message].compactMap(\.self).joined(separator: "。")).post()
            }
            model.shared.noticeWasSeen(id)
        }
    }

    @ViewBuilder
    private func card(_ notice: WindowNotice, subject: WindowNotice.Subject, id: UUID) -> some View {
        let close = { model.shared.dismissNotice(id) }
        if case .saveFailed(let sessionID) = subject, model.existingSession(for: model.currentTab)?.id == sessionID {
            card(notice, onClose: close) {
                Button("重试") {
                    Task { await model.sessions.session(id: sessionID)?.flushSaveIfNeeded() }
                }
                .buttonStyle(.bordered)
            }
        } else if let path = notice.document {
            card(notice, onClose: close) {
                Button("打开文稿") {
                    // 存不进的那一条留着，存进去了自己收起；别的看过就算
                    if case .saveFailed = subject {} else { close() }
                    model.openBlockingDocument(path, sessionID: notice.sessionID)
                }
                .buttonStyle(.bordered)
            }
        } else {
            card(notice, onClose: close) { EmptyView() }
        }
    }

    private func card(_ notice: WindowNotice, onClose: @escaping () -> Void, @ViewBuilder action: () -> some View) -> some View {
        BannerCard(tint: .orange, symbol: "exclamationmark.triangle.fill", onClose: onClose) {
            if let title = notice.title {
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            Text(notice.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } actions: {
            action()
        }
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
