// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 标签页内容截图（总览卡片与总览开合过渡共用，docs/safari-tabs.md「标签页总览」）：
//   · 只截内容视图（起始页、编辑器、预览 WKWebView），不含悬浮的顶栏、标签条、底栏；
//   · 卡片缩略图按屏幕倍率的一半渲染；开合过渡用的那张按屏幕实际倍率渲染，总览关上就释放；
//   · 内容滚离顶部时，顶部边缘虚化下面有字，要先藏起虚化再同步渲染一帧，卡片顶部才不会出现雾带；
//     停在顶部时虚化下面没有内容，直接取最近画好的一帧，不强制同步渲染。

import UIKit

/// 截图用途。
enum TabSnapshotQuality: Sendable {
    /// 总览卡片：屏幕倍率的一半，不低于 1 倍。卡片宽约为屏宽的三到四成，这个精度够用，内存约为全倍率的四分之一。
    case thumbnail
    /// 总览开合过渡的起止画面：铺满整页，用屏幕实际倍率，否则开头和结尾那几帧会发虚。
    case full

    func renderScale(displayScale: CGFloat) -> CGFloat {
        let screenScale = max(displayScale, 1)
        switch self {
        case .thumbnail:
            return max(1, screenScale * 0.5)
        case .full:
            return screenScale
        }
    }
}

/// 一次截图的要求。
struct TabSnapshotRequest: Sendable {
    var quality: TabSnapshotQuality
    /// 是否允许为了去掉边缘虚化而同步渲染一帧。
    /// 后台延时补拍时不允许：用户正看着这一页，藏起虚化会闪一下；这时宁可不拍，保留上一张。
    var allowsSynchronousRender: Bool

    /// 离开当前页（切标签页、新建标签页、在历史里前进后退）之前拍的缩略图。页面马上要换掉，同步渲染的那一帧看不出来。
    static let leavingPage = TabSnapshotRequest(quality: .thumbnail, allowsSynchronousRender: true)
    /// 页面变化后延时补拍的缩略图。
    static let backgroundRefresh = TabSnapshotRequest(quality: .thumbnail, allowsSynchronousRender: false)
    /// 打开总览时拍的全分辨率图，给开合过渡用。
    static let overviewTransition = TabSnapshotRequest(quality: .full, allowsSynchronousRender: true)
}

/// 截图结果。
struct TabContentSnapshot {
    let image: UIImage
    /// 截图时内容视图在窗口坐标里的位置。总览开合过渡用它当整页的起点和终点
    /// （iPad 横屏侧边栏展开时，内容区只是详情列，不是整个窗口）。
    let frameInWindow: CGRect
}

/// 打开总览时拍下的当前页全分辨率截图，只给开合过渡用。
struct OverviewTransitionSnapshot {
    let tabID: UUID
    let snapshot: TabContentSnapshot
}

enum TabContentSnapshotter {
    /// 截取 `view` 当前的画面。`edgeScrollView` 是要去掉顶部边缘虚化的滚动视图（编辑器、预览），没有就传 nil。
    /// 返回 nil：视图不在屏幕上，或者需要同步渲染但请求不允许。
    static func capture(_ view: UIView, edgeScrollView: UIScrollView?, request: TabSnapshotRequest) -> TabContentSnapshot? {
        guard view.window != nil,
              !view.isHidden,
              view.bounds.width > 40,
              view.bounds.height > 40
        else { return nil }

        // 内容滚离顶部时，顶部边缘虚化下面才有字，才需要藏起虚化
        var edgeToHide: UIScrollView?
        if let scrollView = edgeScrollView,
           !scrollView.topEdgeEffect.isHidden,
           scrollView.contentOffset.y > -scrollView.adjustedContentInset.top + 1 {
            guard request.allowsSynchronousRender else { return nil }
            edgeToHide = scrollView
        }
        edgeToHide?.topEdgeEffect.isHidden = true
        defer { edgeToHide?.topEdgeEffect.isHidden = false }

        let format = UIGraphicsImageRendererFormat()
        format.scale = request.quality.renderScale(displayScale: view.traitCollection.displayScale)
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds, format: format)
        let image = renderer.image { _ in
            // 藏起虚化之后，要等这次改动画到屏幕上才截得到；没藏就直接取最近一帧，不强制同步渲染
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: edgeToHide != nil)
        }
        return TabContentSnapshot(image: image, frameInWindow: view.convert(view.bounds, to: nil))
    }

    /// 并排显示时，把编辑器和预览两张图左右拼起来。
    static func sideBySide(_ left: TabContentSnapshot, _ right: TabContentSnapshot) -> TabContentSnapshot {
        let leftSize = left.image.size
        let rightSize = right.image.size
        let totalSize = CGSize(width: leftSize.width + rightSize.width, height: max(leftSize.height, rightSize.height))
        guard totalSize.width > 1, totalSize.height > 1 else { return left }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(left.image.scale, 1)
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: totalSize, format: format).image { _ in
            left.image.draw(in: CGRect(x: 0, y: 0, width: leftSize.width, height: totalSize.height))
            right.image.draw(in: CGRect(x: leftSize.width, y: 0, width: rightSize.width, height: totalSize.height))
        }
        return TabContentSnapshot(image: image, frameInWindow: left.frameInWindow.union(right.frameInWindow))
    }

    /// 把全分辨率截图缩成存给卡片的缩略图。
    static func thumbnail(from snapshot: TabContentSnapshot) -> UIImage {
        let image = snapshot.image
        let scale = TabSnapshotQuality.thumbnail.renderScale(displayScale: image.scale)
        guard scale < image.scale else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}
