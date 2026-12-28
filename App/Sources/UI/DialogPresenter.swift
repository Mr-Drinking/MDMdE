// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 把弹窗队列（WindowModel+Dialogs.swift）里轮到的那一个弹出来：提示框、文件选择器、快速查看，都是系统的控制器。
//   · 每个弹窗放在自己的一个窗口里，盖在本场景最上面，收完就没有了；
//   · 直接用 UIKit 弹，每次现看控制器在不在屏幕上、是不是正在弹出收起，再问队列下一步做什么（`DialogQueue.step`），不靠通知配对；
//   · 用户的回答只认系统的回调。按钮、选好的文件、关掉快速查看，都在控制器从屏幕上消失的那一刻送到（iOS 27.3 模拟器量过）。
//
// 不挂在主界面上（SwiftUI 的 `.alert`、`.fileImporter`，或者从主窗口的控制器弹）：那里的常驻文件面板、设置随时会弹出收起，转屏时面板收走又回来。
// 撞上的时候，后一个悄悄丢掉、撤下的过一会儿又冒出来收不掉、常驻面板再也不回来，这几样都在 iOS 27.3 模拟器上见过。

import MarkdownCore
import QuickLook
import UIKit
import UniformTypeIdentifiers

@MainActor
final class DialogPresenter {
    private weak var model: WindowModel?
    private var shown: PresentedDialog?
    /// 弹窗收完以后，键盘、快捷键交还给它。
    private weak var mainWindow: UIWindow?
    private var task: Task<Void, Never>?
    private var isStepping = false

    init(_ model: WindowModel) { self.model = model }

    isolated deinit {
        task?.cancel()
        shown?.remove()
    }

    /// 队列变了，能不能弹变了，马上看一眼。
    func advance() {
        guard !isStepping else { return }
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled, let pause = self?.step() { try? await Task.sleep(for: pause) }
        }
    }

    /// 走一步。返回过多久再来看，没有要等的为 nil。
    private func step() -> Duration? {
        guard let model else { return nil }
        isStepping = true
        defer { isStepping = false }
        if model.isRetired {
            // 窗口关了，弹着的直接扔掉：场景已经断开，收起的动画不一定走得完
            shown?.remove()
            shown = nil
            return nil
        }
        let scene = model.dialogScene, presence = shown?.presence
        var ended: PresentedDialog?
        if let shown, presence == .gone {
            // 没有回答就关掉了：快速查看看完了，选择器取消了
            if shown.isClosedByUser { model.cancelDialog(shown.id) }
            ended = shown
            self.shown = nil
        }
        // 排着的时候它问的东西可能已经变了，没有通知也再看一眼
        if shown == nil, scene != nil { model.withdrawStaleDialogs(checkingDisk: true) }
        var pause: Duration? = .milliseconds(30)
        switch model.dialogs.step(canShow: scene != nil, presence: presence) {
        case .idle:
            shown?.refresh()
            // 正显示着的隔一会儿也看一眼：万一它自己不见了，后面的不至于一直等下去
            pause = shown == nil ? nil : .seconds(1)
        case .wait: break
        case .hide: shown?.hide()
        case .show(let dialog):
            guard let scene else { break }
            if let key = scene.keyWindow, !(key is DialogWindow) { mainWindow = key }
            shown = PresentedDialog(dialog, in: scene, model: model)
        }
        ended?.remove()
        if ended != nil, shown == nil { mainWindow?.makeKey() }
        return pause
    }
}

final class DialogWindow: UIWindow {
    /// 还没弹出来的时候，照样点得到下面。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        return view === rootViewController?.view ? nil : view
    }
}

/// 弹出来的那一个，连同它的窗口。
@MainActor
private final class PresentedDialog: NSObject {
    private let dialog: WindowDialog
    private let controller: UIViewController
    private let window: DialogWindow
    private weak var model: WindowModel?
    private var didAppear = false
    private var isDiscarded = false
    private let start = ContinuousClock.now

    var id: UUID { dialog.id }

    init(_ dialog: WindowDialog, in scene: UIWindowScene, model: WindowModel) {
        self.dialog = dialog
        self.model = model
        controller = switch dialog {
        case .fileImporter(let request, _): UIDocumentPickerViewController(forOpeningContentTypes: request.contentTypes)
        case .quickLook: QLPreviewController()
        default: Self.alert(for: dialog, model: model)
        }
        window = DialogWindow(windowScene: scene)
        super.init()
        if let picker = controller as? UIDocumentPickerViewController, case .fileImporter(let request, _) = dialog {
            picker.allowsMultipleSelection = request.allowsMultipleSelection
            picker.delegate = self
        } else if let preview = controller as? QLPreviewController {
            preview.dataSource = self
            preview.delegate = self
        }
        let root = UIViewController()
        window.rootViewController = root
        window.windowLevel = .normal + 1
        window.overrideUserInterfaceStyle = model.editorPreferences.theme.uiStyle
        window.makeKeyAndVisible()
        root.present(controller, animated: true) { [weak self] in self?.didAppear = true }
    }

    /// 按钮拿到的是弹出那一刻的那一份。之后换过名字的，由 `WindowModel` 按编号取队列里现在的那一份。
    private static func alert(for dialog: WindowDialog, model: WindowModel) -> UIAlertController {
        let alert = UIAlertController(title: dialog.title(in: model), message: dialog.message(in: model), preferredStyle: .alert)
        if let placeholder = dialog.inputPlaceholder {
            alert.addTextField { field in
                field.placeholder = placeholder
                field.text = dialog.initialInput(in: model)
                field.autocapitalizationType = .none
                field.autocorrectionType = .no
            }
        }
        for button in dialog.buttons(in: model) {
            alert.addAction(UIAlertAction(title: button.title, style: button.style) { [weak model, weak alert] _ in
                if let model { button.action(model, alert?.textFields?.first?.text ?? "") }
            })
        }
        return alert
    }

    var presence: DialogQueue<WindowDialog>.Presence {
        if controller.presentingViewController != nil {
            return controller.isBeingPresented || controller.isBeingDismissed ? .moving : .visible
        }
        // 选择器、快速查看要等另一个进程准备好才真的弹出来，头一次要两三秒。一直没有回音的不再等
        return didAppear || isDiscarded || isOverdue ? .gone : .arriving
    }

    private var isOverdue: Bool { ContinuousClock.now - start > .seconds(20) }

    /// 提示框只能用按钮收，没有回答就不见了是被系统收走的。选择器、快速查看不见了就是关掉了；一直弹不出来的也不再试。
    var isClosedByUser: Bool { !(controller is UIAlertController) }

    /// 屏幕上还没有的直接扔掉。
    func hide() {
        if let presenter = controller.presentingViewController { presenter.dismiss(animated: true) } else { isDiscarded = true }
    }

    func remove() { window.isHidden = true }

    /// 补救框的说法跟着 iCloud 的状态变。
    func refresh() {
        guard let alert = controller as? UIAlertController, let model else { return }
        let title = dialog.title(in: model), message = dialog.message(in: model)
        if alert.title != title { alert.title = title }
        if alert.message != message { alert.message = message }
    }
}

extension PresentedDialog: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if case .fileImporter(let request, let id) = dialog { model?.confirmFileImporter(request, id: id, urls) }
    }

    /// 点「取消」、往下划都会来。
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { model?.dialogPresenter.advance() }
}

extension PresentedDialog: QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
        guard case .quickLook(let request) = dialog else { return NSURL() }
        return request.url as NSURL
    }

    func previewControllerDidDismiss(_ controller: QLPreviewController) { model?.dialogPresenter.advance() }
}

extension FileImporterRequest {
    fileprivate var contentTypes: [UTType] {
        switch self {
        case .externalFolder, .importFolder: [.folder]
        case .importDocument: [.data]
        // 导入：什么文件都能拷进来（图片、PDF 等给文稿引用）
        case .importFiles: [.item]
        }
    }
}
