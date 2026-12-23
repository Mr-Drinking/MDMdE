// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import SwiftUI
import UIKit

/// 离开一页时留下的画面，和当时的情形。侧滑时垫在底下，落地以后盖着真页面，等它画好（docs/safari-tabs.md「侧滑返回来时路」）。
/// 怎么拍在 `TabContentSnapshotter.shoot`，什么时候留、怎么取在 WindowModel+Pictures.swift。
struct PagePicture {
    let image: UIImage
    /// 在窗口里的位置
    let frame: CGRect
    /// 顶栏后面的虚化已经画在里面了，而且就是顶栏展开时的样子
    let hasEdgeEffect: Bool
    let facts: PageFacts

    var bytes: Int { image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0 }
}

/// 一页画出来是什么样，由这几样定。留画面时记一份，要用时照现状再读一份，有一样不同就不用，不靠谁记得去清。
struct PageFacts: Equatable {
    /// 同一个会话才有同一个编辑器、同一处滚动位置。关过再开的是另一个会话，当作没有画面
    var session: SessionID
    var textRevision: Int
    /// 编辑区、预览滚到哪儿（`DocumentSession.scrollPlace`）
    var scroll: [Double]
    var layout: PageLayout
    var preferences: EditorPreferences
    var bodySize: CGFloat
    var remoteMedia: RemoteMediaPolicy
}

/// 一个窗口里，同一篇文稿、同一种显示方式只有一处滚动位置，回去看到的总是最后一次的样子。
/// 所以按哪一页、怎么显示来认，不按它在前进后退记录里排第几。
struct PagePictureKey: Hashable {
    var window: UUID
    var entry: TabHistoryEntry
}

/// 把画面原样摆出来，一个像素对一个像素。
/// 画面里没有合用的虚化时，靠滚动视图让系统在顶栏后面现画一层，像对待真页面那样：顶栏收着时离开的，虚化的那一截矮一些；
/// 滑走的那一页，拍的时候虚化还在不在说不准（iOS 27.3 模拟器上停在屏幕外面两种都有）。多画一层只是淡一点，少了就露出清楚的字。
struct PagePictureView: UIViewRepresentable {
    let picture: PagePicture

    func makeCoordinator() -> UIImageView { UIImageView() }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsVerticalScrollIndicator = false
        scrollView.topEdgeEffect.style = .soft
        scrollView.addSubview(context.coordinator)
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        scrollView.topEdgeEffect.isHidden = picture.hasEdgeEffect
        context.coordinator.image = picture.image
        context.coordinator.frame = CGRect(origin: .zero, size: picture.image.size)
        scrollView.contentSize = picture.image.size
    }
}
