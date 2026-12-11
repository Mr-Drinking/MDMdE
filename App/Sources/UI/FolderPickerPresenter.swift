// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 系统共享表单辅助（不探测私有视图类名；文件夹与文件导入已改用 SwiftUI 原生 .fileImporter）。

import UIKit

@MainActor
enum ShareSheetPresenter {
    /// 弹出系统共享表单（在当前活跃场景最前端控制器呈现，iPad 上自动锚定 sourceRect）。
    static func present(items: [Any], in windowScene: UIWindowScene?, sourceView: UIView? = nil) {
        let targetScene = windowScene ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard let window = targetScene?.windows.first(where: \.isKeyWindow) ?? targetScene?.windows.first,
              let root = window.rootViewController
        else { return }

        var top = root
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }

        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        let scopedFiles = items.compactMap { ($0 as? URL).map(SecurityScopedFileAccess.init) }
        activity.completionWithItemsHandler = { _, _, _, _ in withExtendedLifetime(scopedFiles) {} }
        if let popover = activity.popoverPresentationController {
            if let sourceView, sourceView.window != nil {
                popover.sourceView = sourceView
                popover.sourceRect = sourceView.bounds
            } else {
                popover.sourceView = top.view
                popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
        }
        top.present(activity, animated: true)
    }
}
