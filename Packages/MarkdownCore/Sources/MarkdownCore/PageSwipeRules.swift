// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 在页面上左右滑动返回、前进的规则（docs/safari-tabs.md「侧滑返回来时路」）。
///
/// 起手有三处：左右屏幕边缘，和整个内容区（只能往右滑返回）。内容区照系统导航的整页返回做
/// （`UINavigationController.interactiveContentPopGestureRecognizer`，WWDC25 第 284 场）：横着拖才算，
/// 能横着滚的区域让给它自己。各种内容上的表现是在 iOS 27.3 模拟器上对着系统导航量的。
public enum PageSwipeRules {
    public enum Start: Sendable {
        case leftEdge, rightEdge, content
    }

    /// 手势识别器来问「要不要开始」时，手指此刻的速度（pt/s）和位移（pt），往右、往下为正。
    public struct Motion: Sendable {
        public var velocityX, velocityY, translationX, translationY: Double

        public init(velocityX: Double, velocityY: Double, translationX: Double, translationY: Double) {
            self.velocityX = velocityX
            self.velocityY = velocityY
            self.translationX = translationX
            self.translationY = translationY
        }
    }

    /// 从这里起手、这样动，要不要接。
    ///
    /// 边缘上手指还没动也接：横屏时系统在手指刚落下就来问，速度和位移都是 0。这时不接，后面不会再问，
    /// 左缘会落到系统分栏手里，拉出边栏；右缘的前进不起作用（iOS 27.3 模拟器）。
    public static func begins(from start: Start, _ motion: Motion) -> Bool {
        let horizontal = max(abs(motion.velocityX), abs(motion.translationX))
        let vertical = max(abs(motion.velocityY), abs(motion.translationY))
        switch start {
        case .leftEdge:
            return horizontal >= vertical * 0.75 && motion.velocityX >= 0 && motion.translationX >= 0
        case .rightEdge:
            return horizontal >= vertical * 0.75 && motion.velocityX <= 0 && motion.translationX <= 0
        case .content:
            // 斜着滑、又能竖着滚的地方，滚动视图自己先开始，轮不到这里
            return horizontal > vertical && motion.velocityX >= 0 && motion.translationX >= 0
        }
    }

    /// 起手的地方能不能横着滚。能滚就整块让给它，滚到最左边也让：系统的整页返回就这样，
    /// 不然看宽表格、长代码时往回滚过了头，会突然离开这一页。
    public static func scrollsHorizontally(contentWidth: Double, visibleWidth: Double, alwaysBounces: Bool) -> Bool {
        // 竖着滚的视图内容宽度可能因为取整比自己宽出零点几
        alwaysBounces || contentWidth > visibleWidth + 1
    }

    // MARK: 滑着的时候

    /// 底下那一页的样子：往左错开多少（占页宽），压暗多少（黑色的不透明度）。`progress` 是上面那一页让出了几成，1 是整页出去了。
    ///
    /// 全程都是剩下那段路的 0.3 倍和 0.1 倍。在 iOS 27.3 模拟器、iPhone 13 mini 上逐帧读系统导航的图层量的：
    /// 错开的量竖屏 640 帧、横屏 252 帧，误差不到 0.002；压暗竖屏 640 帧，误差不到 0.001，横屏没量。
    public static func revealed(progress: Double) -> (shift: Double, dimming: Double) {
        let rest = 1 - min(1, max(0, progress))
        return (shift: 0.3 * rest, dimming: 0.1 * rest)
    }

    /// 上面那一页的投影：黑色的不透明度、半径、竖直偏移。读的是系统导航那一层的属性，全程不变。
    public static let shadow = (opacity: 0.04, radius: 12.0, y: -3.0)

    // MARK: 点一下就走

    /// 点进一页、按按钮退回来走的弹簧，来去都是它：响应 0.3 秒，不回弹，一起步就快。省掉起动速度的话，最多差出一成半页宽。
    /// 在 iOS 27.3 模拟器上逐帧读系统导航的图层量的：iPhone 18 Pro Max、iPad mini 横竖屏共 80 次，76 次误差不到 0.01pt，其余 4 次掉了帧。
    /// 错开、压暗和侧滑一样（`revealed`）。真机**未验证**。
    public static let push = Spring(duration: 0.3, bounce: 0, initialVelocity: 8.773)

    // MARK: 放手以后

    /// 放手时算不算返回、前进：照放手那一刻的快慢再走 0.35 秒，够半个页宽就算；页面宽的，够 187.5pt 就算。
    /// 位移（pt）、速度（pt/s）、快慢的变化（pt/s²，越滑越慢是负的）都以要去的方向为正：返回往右，前进往左。
    ///
    /// 系统导航就是这样判的。量法：iOS 27.3 模拟器、iPhone 13 mini，竖屏横屏共拖 165 次，从内容区和左边缘起手，
    /// 有匀速的、越滑越慢的、越滑越快的、停住再松手的、甩一下的，逐次比对系统返回还是弹回。匀速时界线夹在 3pt 以内。
    /// 系统怎么取「快慢的变化」量不出来，照 `Pace` 取。拿系统自己当时的进度算，11 次判得和系统不一样：3 次离界线不到 2pt，8 次快慢在变。
    /// 拿放手那一刻的位移算（这里就是这样），不一样的有 19 次，多出来的都是工具一步走 10pt、最后一步赶在放手前几毫秒，系统还没算进去。
    /// 187.5pt 的上限是定值：不跟着页宽走，把导航放进 1194×834 的容器也不变；也不是屏幕短边的一半，
    /// iPhone 17e 短边一半是 195pt，竖屏横屏匀速拖了 27 次，界线还在 187 到 190pt 之间。iPad 上没量过，真机上的手感也没试过，**未验证**。
    public static func turnsPage(offset: Double, velocity: Double, acceleration: Double, pageWidth: Double) -> Bool {
        let ahead = 0.35
        let reached = offset + velocity * ahead + acceleration * ahead * ahead / 2
        return offset > 0 && reached >= min(pageWidth / 2, 187.5)
    }

    /// 手指快慢的变化。每移动一次更新一次，旧的慢慢淡出：每 1/60 秒留七成。
    public struct Pace: Sendable {
        private var last: (time: Double, velocity: Double)?
        private var change: Double?

        public init() {}

        /// pt/s²，越滑越慢是负的。只动过一次的算匀速。
        public var acceleration: Double { change ?? 0 }

        public mutating func moved(at time: Double, velocity: Double) {
            defer { last = (time, velocity) }
            guard let last, time > last.time else { return }
            let now = (velocity - last.velocity) / (time - last.time), kept = pow(0.7, (time - last.time) * 60)
            change = change.map { $0 * kept + now * (1 - kept) } ?? now
        }
    }

    /// 一条弹簧。
    public struct Spring: Equatable, Sendable {
        public var duration, bounce: Double
        /// 起动时的速度，以「一秒走完剩下的路程」为 1。
        public var initialVelocity: Double
    }

    /// 放手后滑到头、弹回来用的弹簧，对着系统导航的返回逐帧量的（iOS 27.3 模拟器，竖屏横屏、返回弹回都一样，误差不到 0.1pt）：响应 0.3 秒，阻尼比 0.85。
    /// 滑出去时，起动的速度是手指速度除以响应时间，不是手指速度本身，所以甩一下走得很快；往回甩着松手，弹回原位（`target` 是 0）时就是手指速度，
    /// 除了会冲过头。手指往反方向动、要弹去另一边时从静止开始。
    public static func spring(from offset: Double, to target: Double, velocity: Double) -> Spring {
        let duration = 0.3, distance = target - offset
        let speed = target == 0 ? velocity : velocity / duration
        return Spring(duration: duration, bounce: 0.15, initialVelocity: abs(distance) < 1 ? 0 : max(0, speed / distance))
    }
}
