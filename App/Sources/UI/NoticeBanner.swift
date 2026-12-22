// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 后台出的错，显示在每个窗口的页面顶上，不挡操作（SharedAppStore+Notices.swift）。
// 窗口里只挂一份（WorkspaceShell 的详情区），在所有页面上面，页面按它的高度往下让；窄屏文件面板拉到全高、整页都盖住时换到面板里。
// 解决了自己收起，别的留到用户关掉。横屏手机打字时不出来，先用轻提示说一声，收起键盘再出。

import MarkdownCore
import SwiftUI

struct NoticeBanner: View {
    /// 放在文件面板里的那一份。
    var isInFilePanel = false
    /// 横屏手机打字时，键盘上面只剩一两行正文，横幅放进来就一行都看不见了。
    var hasRoom = true
    @Environment(WindowModel.self) private var model

    /// 真的看得见：窗口在前台，上面没有盖着别的。看见了才算提示过。
    private var isInSight: Bool {
        guard model.isSceneActive, !model.hasAnyModalPresented else { return false }
        let isCoveredByPanel = !model.usesSidebarLayout && model.fileTreeDetent == .large
        return isInFilePanel ? isCoveredByPanel : !isCoveredByPanel && !model.isAddressEditing
    }

    var body: some View {
        let latest = model.notice, entry = hasRoom ? latest : nil
        // 没有横幅时也留着，外面才量得到高度变回 0
        VStack(spacing: 0) {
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
        .onChange(of: hasRoom ? nil : latest?.id) { _, id in
            if id != nil, let latest, !latest.isSeen { model.showToast(latest.notice.brief) }
        }
    }

    @ViewBuilder
    private func card(_ notice: WindowNotice, subject: WindowNotice.Subject, id: UUID) -> some View {
        let close = { model.shared.dismissNotice(id) }
        if case .saveFailed(let sessionID) = subject, model.existingSession(for: model.currentTab)?.id == sessionID {
            card(notice, onClose: close) {
                Button("重试") {
                    Task {
                        guard let session = model.sessions.session(id: sessionID), await !session.flushSaveIfNeeded() else { return }
                        // 横幅还是那一条，一个字不变：不说一声分不清是没点上还是又失败了
                        if session.lastSaveError != nil { model.showToast("仍然无法保存，请检查磁盘空间或权限。") }
                    }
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
