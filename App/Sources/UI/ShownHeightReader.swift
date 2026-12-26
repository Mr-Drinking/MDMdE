// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import SwiftUI
import UIKit

/// 逐帧报出自己此刻在画面上有多高。常驻文件面板用它决定列表显出多少。
///
/// 手指拖着面板时，系统一帧帧改高度，量排版的高度就够。松手弹到某一档、点按钮拉开或收起时，系统一次改到终点，再让图层动过去：
/// 排版的高度（`onGeometryChange`、`GeometryReader`，套了 `.geometryGroup()` 也一样）一开始就是终点，列表会一下子全显出来、一下子没了。
/// 所以在动的时候读图层此刻的画面（`presentation()`），停稳为止。
struct ShownHeightReader: UIViewRepresentable {
    let onChange: (CGFloat) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.onChange = onChange
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) { view.onChange = onChange }

    static func dismantleUIView(_ view: ProbeView, coordinator: ()) { view.stop() }

    final class ProbeView: UIView {
        var onChange: ((CGFloat) -> Void)?
        private var reported: CGFloat?
        private var link: CADisplayLink?

        override func layoutSubviews() {
            super.layoutSubviews()
            guard link == nil, let window else { return }
            // 动画这时可能还没加到图层上，下一帧再看走到了哪儿
            let link = window.windowScene?.displayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
            self.link = link
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { stop() }
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        @objc private func tick() {
            let shown = layer.presentation()?.bounds.height ?? bounds.height
            if shown != reported {
                reported = shown
                onChange?(shown)
            } else if shown == bounds.height {
                stop()
            }
        }
    }
}
