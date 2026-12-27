// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

final class PageSwipeRulesTests: XCTestCase {

    private func begins(_ start: PageSwipeRules.Start, v: (Double, Double) = (0, 0), t: (Double, Double) = (0, 0)) -> Bool {
        PageSwipeRules.begins(from: start, .init(velocityX: v.0, velocityY: v.1, translationX: t.0, translationY: t.1))
    }

    /// 横屏时手指刚落在边缘、还没动就来问：要接，不然左缘滑出来的是边栏，右缘不前进。
    func testEdgesAcceptAFingerThatHasNotMovedYet() {
        XCTAssertTrue(begins(.leftEdge))
        XCTAssertTrue(begins(.rightEdge))
    }

    func testEdgesFollowTheirOwnDirection() {
        XCTAssertTrue(begins(.leftEdge, v: (656, 0)))
        XCTAssertFalse(begins(.leftEdge, v: (-300, 0)))
        XCTAssertTrue(begins(.rightEdge, v: (-654, 0)))
        XCTAssertFalse(begins(.rightEdge, v: (300, 0)))
    }

    /// 贴着边缘上下滚，不能当成返回。
    func testScrollingAlongAnEdgeIsNotASwipe() {
        XCTAssertFalse(begins(.leftEdge, v: (40, 500)))
        XCTAssertFalse(begins(.rightEdge, v: (-40, -500)))
    }

    /// 内容区往右横着拖才返回；没动、往左、上下滚都不算。
    func testContentNeedsARightwardDrag() {
        XCTAssertTrue(begins(.content, v: (600, 0)))
        XCTAssertTrue(begins(.content, v: (30, 4)), "慢慢拖也算")
        XCTAssertFalse(begins(.content), "还没动不能接，点按会被它吃掉")
        XCTAssertFalse(begins(.content, v: (-600, 0)), "往左滑不前进，前进只在右边缘")
        XCTAssertFalse(begins(.content, v: (50, 600)))
    }

    /// 系统的整页返回在不能滚的页面上 40 度还算、50 度不算。
    func testContentAngleMatchesTheSystem() {
        XCTAssertTrue(begins(.content, v: (400, 336)))
        XCTAssertFalse(begins(.content, v: (320, 381)))
    }

    func testAreasThatScrollSidewaysKeepTheDrag() {
        XCTAssertTrue(PageSwipeRules.scrollsHorizontally(contentWidth: 1600, visibleWidth: 375, alwaysBounces: false))
        XCTAssertTrue(PageSwipeRules.scrollsHorizontally(contentWidth: 200, visibleWidth: 375, alwaysBounces: true))
        XCTAssertFalse(PageSwipeRules.scrollsHorizontally(contentWidth: 375, visibleWidth: 375, alwaysBounces: false))
        XCTAssertFalse(PageSwipeRules.scrollsHorizontally(contentWidth: 375.4, visibleWidth: 375, alwaysBounces: false), "取整误差不算能滚")
    }

    // MARK: 滑着的时候

    /// 预期是逐帧读到的系统导航：当前页在哪儿、底下那一页错开多少、压暗多少。横屏那几帧没有压暗的读数。
    func testRevealedPageMatchesTheSystem() {
        let frames: [(width: Double, page: Double, revealed: Double, dimming: Double?)] = [
            (375, 195.54, -53.60, 0.048), (375, 144.58, -68.82, 0.061), (375, 89.92, -85.14, 0.076), (375, 22.64, -105.24, 0.094),
            (812, 182.39, -189.19, nil), (812, 103.99, -212.75, nil), (812, 30.07, -234.96, nil),
        ]
        for frame in frames {
            let look = PageSwipeRules.revealed(progress: frame.page / frame.width)
            XCTAssertEqual(-look.shift * frame.width, frame.revealed, accuracy: 0.8, "\(frame)")
            if let dimming = frame.dimming { XCTAssertEqual(look.dimming, dimming, accuracy: 0.001, "\(frame)") }
        }
        XCTAssertEqual(PageSwipeRules.revealed(progress: 1.03).shift, 0, "弹簧冲过头时不往另一边错")
    }

    // MARK: 点一下就走

    /// 预期是逐帧读到的系统导航（iOS 27.3 模拟器）：起步以后过了多少秒，上面那一页离终点还剩几成。
    func testPushMatchesTheSystem() {
        let forward = [(0.0226, 0.79421), (0.0726, 0.41172), (0.1226, 0.19115), (0.1726, 0.08346), (0.2226, 0.03504), (0.3226, 0.00573)]
        let back = [(0.0191, 0.82668), (0.0690, 0.43342), (0.1191, 0.20239), (0.1690, 0.08867), (0.2191, 0.03731), (0.3190, 0.00612)]
        for (time, expected) in forward + back {
            XCTAssertEqual(rest(PageSwipeRules.push, at: time), expected, accuracy: 0.001, "\(time)秒")
        }
    }

    // MARK: 放手以后

    /// 预期是系统导航当时的判决：iOS 27.3 模拟器、iPhone 13 mini 上量的，离界线太近的没有收。
    func testLettingGoAgreesWithTheSystem() {
        let measured: [(width: Double, offset: Double, velocity: Double, acceleration: Double, turns: Bool)] = [
            // 竖屏弹回的：滑到四分之一停住、慢慢停、快到一半时急停、甩过了半屏又急刹
            (375, 91, 12, -2608, false), (375, 131, 88, -1131, false), (375, 185, 278, -3120, false), (375, 232, 658, -5839, false),
            // 竖屏返回的：慢慢拖过半屏、匀速推得到半屏、甩一下
            (375, 201, 116, -454, true), (375, 161, 201, 15, true), (375, 90, 406, 150, true),
            (375, 40, 496, 44, true), (375, 99, 964, -1232, true),
            // 从左边缘起手一样
            (375, 165, 98, -26, true),
            // 横屏不用滑过半屏，界线和竖屏差不多远；急刹的滑过了半屏也弹回
            (812, 31, 171, -256, false), (812, 160, 416, -4750, false), (812, 411, 764, -9436, false),
            (812, 230, 167, -1187, true), (812, 19, 259, 2075, true), (812, 375, 1944, -7228, true),
            // 导航放进别的大小的容器：窄的按半个页宽，再宽也是那么远
            (300, 34, 303, -10, false), (300, 63, 298, -25, true), (1194, 100, 300, -48, true), (1194, 170, 293, -119, true),
        ]
        for m in measured {
            XCTAssertEqual(
                PageSwipeRules.turnsPage(offset: m.offset, velocity: m.velocity, acceleration: m.acceleration, pageWidth: m.width),
                m.turns, "\(m)"
            )
        }
    }

    func testAPageThatHasNotMovedIsNotTurned() {
        XCTAssertFalse(PageSwipeRules.turnsPage(offset: 0, velocity: 900, acceleration: 0, pageWidth: 375))
        XCTAssertFalse(PageSwipeRules.turnsPage(offset: -30, velocity: 900, acceleration: 0, pageWidth: 375))
    }

    /// 看的是最后那一小段：早先忽快忽慢都淡掉了，停得多急才算。屏幕每秒报 60 次还是 120 次，结果差不多。
    func testPaceLooksAtTheLastMoment() {
        var pace = PageSwipeRules.Pace()
        XCTAssertEqual(pace.acceleration, 0)
        pace.moved(at: 10, velocity: 900)
        XCTAssertEqual(pace.acceleration, 0, "只动过一次，算匀速")
        for step in 1...20 { pace.moved(at: 10 + Double(step) / 60, velocity: 300) }
        XCTAssertEqual(pace.acceleration, 0, accuracy: 50, "早先的快慢淡掉了")

        var stops: [Double] = []
        for rate in [60.0, 120] {
            var pace = PageSwipeRules.Pace()
            for step in 0...Int(rate / 2) { pace.moved(at: Double(step) / rate, velocity: 600) }
            for step in 1...Int(rate / 15) { pace.moved(at: 0.5 + Double(step) / rate, velocity: 600 - 3000 * Double(step) / rate) }
            stops.append(pace.acceleration)
        }
        XCTAssertLessThan(stops[0], -2000, "每秒慢 3000，刹了 1/15 秒")
        XCTAssertEqual(stops[0], stops[1], accuracy: 60)
    }

    /// 放手以后接着手指的速度走，去哪边都从手指那一刻的位置开始。
    func testSpringPicksUpTheFingerSpeed() {
        let slow = PageSwipeRules.spring(from: 200, to: 375, velocity: 0)
        XCTAssertEqual(slow, .init(duration: 0.3, bounce: 0.15, initialVelocity: 0))
        let flick = PageSwipeRules.spring(from: 75, to: 375, velocity: 900)
        XCTAssertEqual(flick.initialVelocity, 10, accuracy: 0.001, "900 ÷ 0.3 ÷ 剩下的 300")
        let forward = PageSwipeRules.spring(from: -75, to: -375, velocity: -900)
        XCTAssertEqual(forward.initialVelocity, 10, accuracy: 0.001, "前进是往左，算法一样")
    }

    /// 往回甩着松手，弹回原位时就是手指的速度，不除以响应时间：除了会冲过头，另一边露出底下的页面。
    /// 系统导航在 36.7pt 处以 684pt/s 往回甩，只冲过 1.7pt。
    func testSpringComesHomeAtTheFingersOwnSpeed() {
        XCTAssertEqual(PageSwipeRules.spring(from: 60, to: 0, velocity: -300).initialVelocity, 5, accuracy: 0.001)
        XCTAssertEqual(PageSwipeRules.spring(from: -60, to: 0, velocity: 300).initialVelocity, 5, accuracy: 0.001, "前进弹回来是往右")
        let spring = PageSwipeRules.spring(from: 36.7, to: 0, velocity: -684)
        XCTAssertGreaterThan(furthestPast(spring, from: 36.7), -2)
    }

    /// 弹簧从 `start` 走到 0，最多冲过多远。
    private func furthestPast(_ spring: PageSwipeRules.Spring, from start: Double) -> Double {
        (0...400).map { start * rest(spring, at: Double($0) / 1000) }.min()!
    }

    /// 弹簧起步 `time` 秒以后，离终点还剩几成。
    private func rest(_ spring: PageSwipeRules.Spring, at time: Double) -> Double {
        let omega = 2 * Double.pi / spring.duration, damping = 1 - spring.bounce, speed = -spring.initialVelocity
        guard damping < 1 else { return exp(-omega * time) * (1 + (speed + omega) * time) }
        let wave = omega * (1 - damping * damping).squareRoot()
        return exp(-damping * omega * time) * (cos(wave * time) + (speed + damping * omega) / wave * sin(wave * time))
    }

    func testSpringStartsAtRestWhenTheFingerWasGoingTheOtherWay() {
        XCTAssertEqual(PageSwipeRules.spring(from: 60, to: 0, velocity: 300).initialVelocity, 0, "往右滑了一点又弹回去")
        XCTAssertEqual(PageSwipeRules.spring(from: 374.8, to: 375, velocity: 900).initialVelocity, 0, "已经到头，不能除出天大的数")
    }
}
