// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 后台出的错，显示在每个窗口的页面顶上，不挡操作（SharedAppStore+Notices.swift）。
// 窗口里只挂一份（WorkspaceShell 的详情区），在所有页面上面，页面按它的高度往下让；窄屏文件面板拉到全高、整页都盖住时换到面板里。
// 解决了自己收起，别的留到用户关掉。新来的排在别的后面，或者打字时键盘上面放不下，先用轻提示说一声，轮到它、收起键盘再出。

import MarkdownCore
import SwiftUI

struct NoticeBanner: View {
    /// 放在文件面板里的那一份。
    var isInFilePanel = false
    /// 打字时键盘上面可能只剩一两行正文（手机横屏），横幅放进来就一行都看不见了。
    var hasRoom = true
    @Environment(WindowModel.self) private var model

    /// 真的看得见：窗口在前台，上面没有盖着别的。看见了才算提示过。
    private var isInSight: Bool {
        guard model.isSceneActive, !model.hasAnyModalPresented, !model.showsOverview else { return false }
        let isCoveredByPanel = !model.usesSidebarLayout && model.fileTreeDetent == .large
        return isInFilePanel ? isCoveredByPanel : !isCoveredByPanel && !model.isAddressEditing
    }

    var body: some View {
        let entry = hasRoom ? model.notice : nil
        let waiting = model.waitingNotice(behind: entry?.id)
        // 没有横幅时也留着，外面才量得到高度变回 0
        VStack(spacing: 0) {
            if let entry {
                // 快速打开盖着时不给旁白读。只加在卡片上：加在外面铺满的那一层，辅助功能树里会多一个盖住整页的节点，手指摸不到正文
                card(entry.notice, subject: entry.subject, id: entry.id).accessibilityHidden(model.isAddressEditing)
            }
        }
        .animation(.snappy(duration: 0.24), value: entry?.id)
        .onChange(of: isInSight ? entry?.id : nil, initial: true) { _, id in
            guard let id, let entry, entry.id == id else { return }
            if !entry.isSeen {
                AccessibilityNotification.Announcement([entry.notice.title, entry.notice.message].compactMap(\.self).joined(separator: "。")).post()
            }
            model.shared.noticeWasSeen(id)
        }
        .onChange(of: isInSight ? waiting?.id : nil) { _, id in
            if id != nil, let waiting { model.showToast(waiting.notice.brief) }
        }
    }

    @ViewBuilder
    private func card(_ notice: WindowNotice, subject: WindowNotice.Subject, id: UUID) -> some View {
        let close = { model.shared.dismissNotice(id) }
        if case .saveFailed(let sessionID) = subject, model.existingSession(for: model.currentTab)?.id == sessionID {
            card(notice, onClose: close) {
                Button("重试") { Task { await model.retrySaving(sessionID, for: id) } }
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
