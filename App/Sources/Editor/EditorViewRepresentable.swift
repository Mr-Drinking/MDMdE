// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// SwiftUI 承载保活 EditorViewController 的薄容器：
// 切换标签页时只切换子控制器挂接关系，绝不销毁 DocumentSession 持有的 EditorViewController，
// 因而光标位置、滚动位置、TextKit 2 排版状态与撤销栈全部原样保留。

import SwiftUI
import UIKit

struct EditorHostView: UIViewControllerRepresentable {
    let editorController: EditorViewController
    let preferences: EditorPreferences
    var chromeTopInset: CGFloat = 0
    var chromeBottomInset: CGFloat = 0
    var scrollIndicatorTopInset: CGFloat = 0
    var scrollIndicatorBottomInset: CGFloat = 0

    func makeUIViewController(context: Context) -> EditorContainerController {
        let container = EditorContainerController()
        container.show(editorController)
        editorController.updatePreferences(preferences)
        editorController.updateChromeInsets(
            top: chromeTopInset,
            bottom: chromeBottomInset,
            indicatorTop: scrollIndicatorTopInset,
            indicatorBottom: scrollIndicatorBottomInset
        )
        return container
    }

    func updateUIViewController(_ container: EditorContainerController, context: Context) {
        container.show(editorController)
        editorController.updatePreferences(preferences)
        editorController.updateChromeInsets(
            top: chromeTopInset,
            bottom: chromeBottomInset,
            indicatorTop: scrollIndicatorTopInset,
            indicatorBottom: scrollIndicatorBottomInset
        )
    }

    static func dismantleUIViewController(_ container: EditorContainerController, coordinator: ()) {
        // 仅解绑不销毁：DocumentSession 仍然持有 editorController 实例
        container.detachCurrentIfOwned()
    }
}

final class EditorContainerController: UIViewController {
    private weak var currentChild: EditorViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    func show(_ child: EditorViewController) {
        guard currentChild !== child else { return }
        detachCurrentIfOwned()

        // 如果该编辑器此前还挂在旧的容器上（例如快速切页过渡期间），先干净解绑
        if let previousParent = child.parent, previousParent !== self {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }

        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            child.view.topAnchor.constraint(equalTo: view.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        child.didMove(toParent: self)
        currentChild = child
    }

    func detachCurrentIfOwned() {
        guard let child = currentChild else { return }
        if child.parent === self {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        currentChild = nil
    }
}
