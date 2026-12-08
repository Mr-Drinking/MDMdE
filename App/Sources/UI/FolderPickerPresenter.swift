// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 原生 UIKit 文件/文件夹选择器与系统共享表单呈现器：
//   · 直接挂载在当前窗口最顶层可见控制器上（无论是主界面还是文件树 Sheet），并自动等待 Menu 收起动画完成；
//   · 彻底避开 SwiftUI .fileImporter 在背景占位视图与 Menu 并发弹层时偶发无响应或布尔态锁死的问题；
//   · 统一承接「打开外部文件夹」「导入单个文件」与「系统共享表单（UIActivityViewController）」。

import UIKit
import UniformTypeIdentifiers

@MainActor
final class FolderPickerPresenter: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private enum Request {
        case folder
        case singleFile
    }

    private var request: Request = .folder
    private var onPick: ((URL) -> Void)?
    private var onCancel: (() -> Void)?
    private var isActive = false

    func present(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
        self.request = .folder
        self.onPick = onPick
        self.onCancel = onCancel
        self.isActive = true
        presentWhenReady(remainingRetries: 6)
    }

    func presentSingleFileImport(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
        self.request = .singleFile
        self.onPick = onPick
        self.onCancel = onCancel
        self.isActive = true
        presentWhenReady(remainingRetries: 6)
    }

    /// 在当前最顶层控制器上弹出系统原生共享表单（支持文件与文件夹 URL，iPad 自动配置 popover 锚点）。
    static func presentShareSheet(for urls: [URL], remainingRetries: Int = 6) {
        guard !urls.isEmpty else { return }
        guard let host = findTopmostPresenter() else { return }

        if let coordinator = host.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { _ in
                presentShareSheet(for: urls, remainingRetries: max(0, remainingRetries - 1))
            }
            return
        }
        if let presented = host.presentedViewController, presented.isBeingDismissed || presented.isBeingPresented {
            guard remainingRetries > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                presentShareSheet(for: urls, remainingRetries: remainingRetries - 1)
            }
            return
        }

        let activity = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = host.view
            popover.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        host.present(activity, animated: true)
    }

    private func presentWhenReady(remainingRetries: Int) {
        guard isActive else { return }
        guard let host = Self.findTopmostPresenter() else {
            finishCancelled()
            return
        }

        // 若当前顶层控制器正处于 Menu / Sheet 退场过渡期，等待过渡结束后再弹出，避免被 UIKit 拒绝
        if let coordinator = host.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                self?.presentWhenReady(remainingRetries: max(0, remainingRetries - 1))
            }
            return
        }
        if let presented = host.presentedViewController, presented.isBeingDismissed || presented.isBeingPresented {
            guard remainingRetries > 0 else {
                finishCancelled()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.presentWhenReady(remainingRetries: remainingRetries - 1)
            }
            return
        }

        let picker: UIDocumentPickerViewController
        switch request {
        case .folder:
            picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        case .singleFile:
            picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        }
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        picker.presentationController?.delegate = self
        host.present(picker, animated: true)
    }

    static func findTopmostPresenter() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        let window = scenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? scenes.first?.windows.first
        guard var current = window?.rootViewController else { return nil }
        while let next = current.presentedViewController, !next.isBeingDismissed {
            // 若顶层是即将消失的上下文菜单控制器，跳过它挂到其宿主控制器并等待它消失
            let typeName = String(describing: type(of: next))
            if typeName.contains("ContextMenu") {
                break
            }
            current = next
        }
        return current
    }

    private func finishPicked(_ url: URL) {
        guard isActive else { return }
        isActive = false
        let handler = onPick
        onPick = nil
        onCancel = nil
        handler?(url)
    }

    private func finishCancelled() {
        guard isActive else { return }
        isActive = false
        let handler = onCancel
        onPick = nil
        onCancel = nil
        handler?()
    }

    // MARK: - UIDocumentPickerDelegate

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let url = urls.first {
            finishPicked(url)
        } else {
            finishCancelled()
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finishCancelled()
    }

    // MARK: - UIAdaptivePresentationControllerDelegate

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        finishCancelled()
    }
}
