// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 标签页总览的几何（docs/safari-tabs.md「标签页总览」）：网格怎么摆，页面缩到某一步在哪儿、多大、露出哪一块。
// 动画的弹簧和视图在 App 的 TabOverviewTransition.swift、TabOverviewView.swift。

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// 「舞台」：详情列铺满安全区的那一块，左上角为原点。
public struct OverviewStage: Equatable, Sendable {
    /// 舞台的左上角在窗口里的位置
    public var originInWindow: CGPoint
    public var size: CGSize
    /// 去掉安全区以后，页面视图自己的左上角在舞台里的位置
    public var safeOrigin: CGPoint
    /// 被浮动边栏盖住的宽度（iPad）
    public var sidebarWidth: CGFloat
    /// 顶栏下沿。卡片里不带顶栏，从这里往下
    public var contentTop: CGFloat

    public init(originInWindow: CGPoint, size: CGSize, safeOrigin: CGPoint, sidebarWidth: CGFloat, contentTop: CGFloat) {
        self.originInWindow = originInWindow
        self.size = size
        self.safeOrigin = safeOrigin
        self.sidebarWidth = sidebarWidth
        self.contentTop = contentTop
    }

    /// 看得见的整页
    public var page: CGRect { CGRect(x: sidebarWidth, y: 0, width: max(1, size.width - sidebarWidth), height: size.height) }
    /// 内容区：顶栏下沿到屏幕底边。截图截的、缩略图盖住的都是这一块
    public var content: CGRect { CGRect(x: page.minX, y: contentTop, width: page.width, height: max(1, size.height - contentTop)) }
    public var contentInWindow: CGRect { content.offsetBy(dx: originInWindow.x, dy: originInWindow.y) }
    /// 总览绕这一点缩放
    public var center: CGPoint { CGPoint(x: page.midX, y: page.midY) }

    /// 网格还在放大、只有 `gridScale` 那么大时，页面该往哪儿落：中心跟着网格走，大小按卡片的原大（照 Safari 量出来的）
    public func landing(on card: CGRect, gridScale: CGFloat) -> CGRect {
        card.offsetBy(dx: (card.midX - center.x) * (gridScale - 1), dy: (card.midY - center.y) * (gridScale - 1))
    }
}

/// 总览的网格怎么摆。只看详情列实际的宽高和尺寸类，不看设备类型、屏幕方向。
public struct OverviewGridMetrics: Equatable, Sendable {
    /// 详情列宽大于高，卡片是横的
    public let isLandscape: Bool
    /// 标题、「＋」「✓」排在顶栏里，和用不用边栏同一个条件。不用边栏的有常驻面板，它们在面板的胶囊里
    public let usesTopBar: Bool
    public let columnCount: Int
    /// 卡片缩略图的宽高比
    public let aspectRatio: CGFloat
    /// 没有截图时画的替身按多宽排版，再缩到卡片那么宽
    public let virtualWidth: CGFloat
    public let horizontalPadding: CGFloat
    public let columnSpacing: CGFloat
    public let rowSpacing: CGFloat

    public init(stage: OverviewStage, isRegularWidth: Bool, usesSidebar: Bool) {
        let page = stage.page
        isLandscape = page.width > page.height
        usesTopBar = usesSidebar
        // 够宽就 3 列，横竖都一样（照 Safari，作者定）；手机竖屏、iPad 竖屏展开边栏后剩得窄的，2 列
        columnCount = page.width >= 560 ? 3 : 2
        // 横屏、iPad 的卡片和内容区一个比例，整页等比缩小，不裁正文；竖屏手机固定 0.74，裁掉下面
        aspectRatio = usesTopBar ? min(3.2, max(0.6, stage.content.width / stage.content.height)) : 0.74
        virtualWidth = isLandscape ? (isRegularWidth ? 760 : 620) : (isRegularWidth ? 520 : 390)
        horizontalPadding = isRegularWidth ? 24 : 16
        columnSpacing = isRegularWidth ? 20 : 14
        rowSpacing = isLandscape ? 16 : 20
    }
}

/// 页面缩到某一步的样子：缩多小、挪到哪儿、露出哪一块、圆角多大（都是舞台坐标）。
public struct OverviewCardPlacement: Equatable, Sendable {
    public let scale: CGFloat
    public let offset: CGSize
    public let clip: CGRect
    public let radius: CGFloat

    /// - Parameters:
    ///   - progress: 0 = 铺满，1 = 落在卡片上。弹簧会冲过头，可以略大于 1、略小于 0。
    ///   - card: 要落到哪儿（`OverviewStage.landing`）。为 nil 时停在整页。
    public init(progress: CGFloat, stage: OverviewStage, card: CGRect?, pageRadius: CGFloat, cardRadius: CGFloat) {
        let page = stage.page
        let target = card ?? page
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
        clip = CGRect(
            x: mix(page.minX, target.minX), y: mix(page.minY, target.minY),
            width: max(1, mix(page.width, target.width)), height: max(1, mix(page.height, target.height))
        )
        scale = clip.width / page.width
        // 顶栏后面那一截随进度裁掉：到卡片里正好从内容区顶上开始
        let cropTop = card == nil ? 0 : mix(0, stage.contentTop)
        offset = CGSize(width: clip.minX - page.minX * scale, height: clip.minY - cropTop * scale)
        radius = max(0, mix(pageRadius, cardRadius))
    }
}
