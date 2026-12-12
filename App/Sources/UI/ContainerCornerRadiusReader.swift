// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import SwiftUI
import UIKit

/// 读出所在容器（常驻文件面板这个 sheet）此刻底下两个角的圆角半径，用的是布局坐标（面板被系统整体缩小显示时，读数是缩小前的）。
///
/// 系统没有直接给 sheet 圆角的接口：放一块看不见的 UIView，圆角设成「与容器同心」（iOS 26 的 `cornerConfiguration`），
/// 它铺满容器时的实际圆角（`effectiveRadius(corner:)`）就是容器的圆角。在 `layoutSubviews` 里读，圆角变了 UIKit 会自己再排一次（UIView.h 的说明）。
/// 用的时候要 `.ignoresSafeArea()`：只铺到安全区时它比面板矮一截（底部主屏指示条那 34pt），读出来的是缩进去那一块的同心圆角，偏小。
/// 试过不行的：`containerCornerOffset(_:sizeToFit:)` 对面板里的底栏没有作用（iOS 27.2 模拟器）。
struct ContainerCornerRadiusReader: UIViewRepresentable {
    let onAttach: (UIView) -> Void
    let onChange: (CGFloat) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onChange = onChange
        onAttach(view)
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.onChange = onChange
    }

    final class ProbeView: UIView {
        var onChange: ((CGFloat) -> Void)?
        private var reportedRadius: CGFloat = -1

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
            backgroundColor = .clear
            cornerConfiguration = .corners(radius: .containerConcentric())
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // 控制栏贴着底边，看底下两个角
            let radius = effectiveRadius(corner: [.bottomLeft, .bottomRight])
            guard abs(radius - reportedRadius) >= 0.25 else { return }
            reportedRadius = radius
            // 不在 UIKit 排版的过程中改 SwiftUI 的状态
            Task { @MainActor [weak self] in
                self?.onChange?(radius)
            }
        }
    }
}
