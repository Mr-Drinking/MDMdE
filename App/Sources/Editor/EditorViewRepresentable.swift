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
    /// 左右安全区（横屏刘海、iPad 浮动边栏）：编辑器铺满宽度，文字往里缩这么多。
    var leadingInset: CGFloat = 0
    var trailingInset: CGFloat = 0

    func makeUIViewController(context: Context) -> EditorContainerController {
        let container = EditorContainerController()
        container.claim(editorController)
        editorController.updatePreferences(preferences)
        editorController.updateChromeInsets(
            top: chromeTopInset,
            bottom: chromeBottomInset,
            indicatorTop: scrollIndicatorTopInset,
            indicatorBottom: scrollIndicatorBottomInset,
            leading: leadingInset,
            trailing: trailingInset
        )
        return container
    }

    func updateUIViewController(_ container: EditorContainerController, context: Context) {
        container.claim(editorController)
        editorController.updatePreferences(preferences)
        editorController.updateChromeInsets(
            top: chromeTopInset,
            bottom: chromeBottomInset,
            indicatorTop: scrollIndicatorTopInset,
            indicatorBottom: scrollIndicatorBottomInset,
            leading: leadingInset,
            trailing: trailingInset
        )
    }

    static func dismantleUIViewController(_ container: EditorContainerController, coordinator: ()) {
        // 仅解绑不销毁：DocumentSession 仍然持有 editorController 实例；编辑器交给还活着的最新容器
        container.releaseClaim()
    }
}

final class EditorContainerController: UIViewController {
    private weak var currentChild: EditorViewController?
    /// 本容器认领的编辑器。认领了不一定挂着：同一个编辑器被更新的容器认领时，让给那个容器。
    private weak var claimedEditor: EditorViewController?

    /// 每个编辑器还活着的容器，按认领先后排列，最后一个是最新的。
    /// 换布局（转屏、宽窄切换、编辑与并排切换）时新旧两棵视图树会短暂并存，两边的 update 谁后到谁把编辑器抢走；
    /// 如果旧容器抢回去之后随即被拆除，编辑器就跟着被摘掉，新容器空着，整页只剩底色（0.1.4 真机：竖屏打字时转屏全黑）。
    /// 所以只让最新认领的容器挂编辑器；它被拆除时，编辑器交还给剩下的最新容器。
    private static var claims: [ObjectIdentifier: [WeakContainer]] = [:]

    private final class WeakContainer {
        weak var container: EditorContainerController?
        init(_ container: EditorContainerController) { self.container = container }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    /// 认领编辑器；自己是最新的认领者时才把它挂上来。
    func claim(_ editor: EditorViewController) {
        if claimedEditor !== editor {
            releaseClaim()
            claimedEditor = editor
            let key = ObjectIdentifier(editor)
            var list = Self.liveClaims(of: editor).filter { $0.container !== self }
            list.append(WeakContainer(self))
            Self.claims[key] = list
        }
        if Self.liveClaims(of: editor).last?.container === self {
            show(editor)
        }
    }

    /// 放弃认领（容器拆除，或改挂别的编辑器）。编辑器正挂在这里时摘下来，交给剩下的最新容器。
    func releaseClaim() {
        guard let editor = claimedEditor else {
            detachCurrentIfOwned()
            return
        }
        claimedEditor = nil
        let key = ObjectIdentifier(editor)
        let remaining = Self.liveClaims(of: editor).filter { $0.container !== self }
        Self.claims[key] = remaining.isEmpty ? nil : remaining
        let wasShownHere = editor.parent === self
        let wasEditing = wasShownHere && editor.textView.isFirstResponder
        detachCurrentIfOwned()
        if wasShownHere, let next = remaining.last?.container {
            next.show(editor, restoreFocus: wasEditing)
        }
    }

    /// 换容器会把文本视图移出窗口、丢掉第一响应者；换之前正在输入的话，挂好后接着输入（转屏时键盘不收起）。
    private func restoreFocusIfNeeded(_ child: EditorViewController, wasEditing: Bool) {
        guard wasEditing, !child.textView.isFirstResponder else { return }
        DispatchQueue.main.async { [weak child] in
            guard let child, child.textView.window != nil else { return }
            child.textView.becomeFirstResponder()
        }
    }

    /// 还活着、而且认领的仍是这个编辑器的容器（编辑器释放后地址可能被新编辑器复用，旧登记要排除）。
    private static func liveClaims(of editor: EditorViewController) -> [WeakContainer] {
        claims[ObjectIdentifier(editor), default: []].filter { $0.container?.claimedEditor === editor }
    }

    /// 同一时刻只让一个容器持有编辑器（审计第一节第 1 条）。UIKit 只在一种情况下抛
    /// UIViewControllerHierarchyInconsistency：子控制器没有父控制器，视图却还挂在别处。
    /// 所以清理按视图实际挂在哪里来做，不只看 parent。
    func show(_ child: EditorViewController, restoreFocus: Bool = false) {
        if currentChild === child, child.parent === self, child.viewIfLoaded?.superview === view {
            if restoreFocus {
                restoreFocusIfNeeded(child, wasEditing: true)
            }
            return
        }
        let wasEditing = restoreFocus || child.textView.isFirstResponder
        detachCurrentIfOwned()

        if let previousParent = child.parent, previousParent !== self {
            child.willMove(toParent: nil)
            child.viewIfLoaded?.removeFromSuperview()
            child.removeFromParent()
        } else if child.parent == nil, let superview = child.viewIfLoaded?.superview, superview !== view {
            child.view.removeFromSuperview()
        }

        if child.parent !== self {
            addChild(child)
        }
        if child.view.superview !== view {
            child.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child.view)
            NSLayoutConstraint.activate([
                child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                child.view.topAnchor.constraint(equalTo: view.topAnchor),
                child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
        }
        child.didMove(toParent: self)
        currentChild = child
        restoreFocusIfNeeded(child, wasEditing: wasEditing)
    }

    func detachCurrentIfOwned() {
        guard let child = currentChild else { return }
        if child.parent === self {
            child.willMove(toParent: nil)
            child.viewIfLoaded?.removeFromSuperview()
            child.removeFromParent()
        } else if child.viewIfLoaded?.superview === view {
            child.view.removeFromSuperview()
        }
        currentChild = nil
    }
}
