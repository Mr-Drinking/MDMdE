// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 系统共享表单辅助（不探测私有视图类名；文件夹与文件导入已改用 SwiftUI 原生 .fileImporter）。

import SwiftUI
import UIKit

/// 菜单项在弹出时才创建。用按钮或行背后的视图定位，避免锚到正在退场的菜单。
struct ShareAnchor: UIViewRepresentable {
    private final class Reference {
        weak var view: UIView?
    }
    private let reference = Reference()
    var view: UIView? { reference.view }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        reference.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        reference.view = uiView
    }
}

private struct AnchoredContextMenu<Items: View>: ViewModifier {
    @State private var anchor = ShareAnchor()
    let items: (ShareAnchor) -> Items

    func body(content: Content) -> some View {
        content
            .background(anchor)
            .contextMenu { items(anchor) }
    }
}

extension View {
    func anchoredContextMenu<Items: View>(@ViewBuilder items: @escaping (ShareAnchor) -> Items) -> some View {
        modifier(AnchoredContextMenu(items: items))
    }
}

@MainActor
enum ShareSheetPresenter {
    /// 长按菜单退场可能跨帧。只等发起操作的窗口，不把文稿交给另一个活跃窗口。
    static func readyPresenter(in scene: UIWindowScene?) async -> UIViewController? {
        guard let scene else { return nil }
        for _ in 0..<20 {
            guard !Task.isCancelled, scene.activationState == .foregroundActive else { return nil }
            if let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first,
               var top = window.rootViewController
            {
                while let next = top.presentedViewController, !next.isBeingDismissed {
                    top = next
                }
                if canPresent(from: top) { return top }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    private static func canPresent(from controller: UIViewController) -> Bool {
        controller.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive
            && !controller.isBeingPresented && !controller.isBeingDismissed
            && controller.presentedViewController == nil
            && !(controller is UIAlertController) && !(controller is UIActivityViewController)
    }

    /// 交互关闭、活动完成和宿主被撤掉都要解锁面板，迟到的回调不能干扰下一次共享。
    final class Completion: NSObject, UIAdaptivePresentationControllerDelegate {
        private var onDismiss: (@MainActor () -> Void)?

        init(_ onDismiss: @escaping @MainActor () -> Void) {
            self.onDismiss = onDismiss
        }

        func finish() {
            let callback = onDismiss
            onDismiss = nil
            callback?()
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            finish()
        }

        isolated deinit { onDismiss?() }
    }

    static func present(
        url: URL, from presenter: UIViewController, sourceView: UIView?,
        onDismiss: @escaping @MainActor () -> Void
    ) {
        guard canPresent(from: presenter) else {
            onDismiss()
            return
        }
        let completion = Completion(onDismiss)
        let access = SecurityScopedFileAccess(url)
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        activity.completionWithItemsHandler = { _, _, _, _ in
            withExtendedLifetime(access) {}
            Task { @MainActor in completion.finish() }
        }
        if let popover = activity.popoverPresentationController {
            if let sourceView, sourceView.window === presenter.view.window, !sourceView.bounds.isEmpty {
                popover.sourceView = sourceView
                popover.sourceRect = sourceView.bounds
            } else {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
        }
        activity.presentationController?.delegate = completion
        presenter.present(activity, animated: true)
    }
}
