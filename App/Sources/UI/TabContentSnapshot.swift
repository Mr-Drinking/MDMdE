// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 标签页内容截图（总览卡片与总览开合过渡共用，docs/safari-tabs.md「标签页总览」）：
//   · 只截内容视图（起始页、编辑器、预览 WKWebView），不含悬浮的顶栏、标签条、底栏；
//   · 顶栏后面那一截直接不截（底栏后面那一截也不截）：系统的顶部边缘虚化画在这一截里，裁掉它，卡片顶部就不会有雾带，
//     不用临时藏起虚化，也不用为此同步渲染，任何时候都直接取最近画好的一帧
//     （虚化的渐隐会不会越过这一截，未在真机验证）；
//   · 卡片缩略图按屏幕倍率的一半渲染；开合过渡用的那张按屏幕实际倍率渲染，总览关上就释放。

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

/// 截图结果。
struct TabContentSnapshot {
    let image: UIImage
    /// 截下的那块区域（已裁掉顶栏后面那一截）在窗口坐标里的位置。总览开合过渡用它当整页的起点和终点
    /// （iPad 横屏侧边栏展开时，内容区只是详情列，不是整个窗口）。
    let frameInWindow: CGRect
}

/// 打开总览时拍下的当前页全分辨率截图，只给开合过渡用。
struct OverviewTransitionSnapshot {
    let tabID: UUID
    let snapshot: TabContentSnapshot
}

enum TabContentSnapshotter {
    /// 截取 `view` 当前的画面，裁掉顶部 `topInset` 那一截（顶栏、标签条和状态栏后面的留白，边缘虚化就画在这里），
    /// 以及底部 `bottomInset` 那一截（窄屏底栏和主屏指示条后面）。底部也裁掉，是为了总览打开的头几帧
    /// 过渡图不盖住下面还没淡出的底栏（截图里没有底栏，盖上去底栏就像闪没了一下）。
    /// 返回 nil：视图不在屏幕上，或者裁完太小。
    static func capture(
        _ view: UIView,
        croppingTop topInset: CGFloat,
        bottom bottomInset: CGFloat = 0,
        quality: TabSnapshotQuality
    ) -> TabContentSnapshot? {
        let bounds = view.bounds
        let cropTop = min(max(0, topInset), bounds.height)
        let cropBottom = min(max(0, bottomInset), bounds.height - cropTop)
        let captureRect = CGRect(
            x: bounds.minX,
            y: bounds.minY + cropTop,
            width: bounds.width,
            height: bounds.height - cropTop - cropBottom
        )
        guard view.window != nil,
              !view.isHidden,
              captureRect.width > 40,
              captureRect.height > 40
        else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.scale = quality.renderScale(displayScale: view.traitCollection.displayScale)
        format.opaque = true
        // 画布只覆盖裁剪后的区域：整个视图照常画进去，顶上那一截落在画布外面
        let renderer = UIGraphicsImageRenderer(bounds: captureRect, format: format)
        let image = renderer.image { _ in
            view.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        return TabContentSnapshot(image: image, frameInWindow: view.convert(captureRect, to: nil))
    }

    /// 并排显示时，把编辑器和预览两张图按各自在窗口里的位置左右拼起来（两边裁掉的高度可能差几点，按实际位置对齐）。
    static func sideBySide(_ left: TabContentSnapshot, _ right: TabContentSnapshot) -> TabContentSnapshot {
        let union = left.frameInWindow.union(right.frameInWindow)
        let top = max(left.frameInWindow.minY, right.frameInWindow.minY)
        let bottom = min(left.frameInWindow.maxY, right.frameInWindow.maxY)
        let frame = CGRect(x: union.minX, y: top, width: union.width, height: bottom - top)
        guard frame.width > 1, frame.height > 1 else { return left }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(left.image.scale, 1)
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: frame.size, format: format).image { _ in
            for part in [left, right] {
                part.image.draw(in: CGRect(
                    x: part.frameInWindow.minX - frame.minX,
                    y: part.frameInWindow.minY - frame.minY,
                    width: part.frameInWindow.width,
                    height: part.frameInWindow.height
                ))
            }
        }
        return TabContentSnapshot(image: image, frameInWindow: frame)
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
