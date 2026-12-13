// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import XCTest
@testable import MarkdownCore

/// 顶栏收起进度的限速平滑与模型联动测试。
final class ScrollChromeDamperTests: XCTestCase {

    func testSlowDragTracksOneToOneWithoutAnimation() {
        var damper = ScrollChromeDamper(maxRate: 3.6, snapDuration: 0.28)
        let dt = 1.0 / 60.0
        var time = 10.0

        // 240pt/s（80pt 行程下 3.0/s < 3.6/s）：每帧变化 0.05，应全程直跟、不进入动画
        for step in 1...20 {
            time += dt
            let target = max(0, 1.0 - Double(step) * 0.05)
            damper.track(target: target, animated: false, at: time)
            XCTAssertFalse(damper.isAnimating(at: time))
            XCTAssertEqual(damper.presentedProgress(at: time), target, accuracy: 0.0001)
        }
    }

    func testSlowDragAt120HzAlsoTracksOneToOne() {
        var damper = ScrollChromeDamper(maxRate: 3.6, snapDuration: 0.28)
        let dt = 1.0 / 120.0
        var time = 10.0
        damper.track(target: 1.0, animated: false, at: time)

        // 120Hz 下 2.4/s（每帧 0.02 < 0.03 限值）：同样 1:1 直跟
        for step in 1...40 {
            time += dt
            let target = max(0, 1.0 - Double(step) * 0.02)
            damper.track(target: target, animated: false, at: time)
            XCTAssertFalse(damper.isAnimating(at: time))
            XCTAssertEqual(damper.presentedProgress(at: time), target, accuracy: 0.0001)
        }
    }

    func testSteadyDragRespectsMaxRateAcrossSamples() {
        // 上一帧的目标在两次回调之间就已追上，此时仍须把追赶的距离计入本帧。
        for fps in [60.0, 120.0] {
            for speed in [480.0, 540.0] {
                var damper = ScrollChromeDamper()
                damper.track(target: 1, animated: false, at: 0)
                var previous = 1.0
                var peak = 0.0
                for frame in 1...Int(fps / 2) {
                    let time = Double(frame) / fps
                    let target = max(0, 1 - time * speed / ScrollChromeModel.minimumCollapseDistance)
                    damper.track(target: target, animated: false, at: time)
                    let current = damper.presentedProgress(at: time)
                    peak = max(peak, (previous - current) * fps)
                    previous = current
                }
                XCTAssertEqual(previous, 0, accuracy: 1e-6)
                XCTAssertLessThanOrEqual(peak, damper.maxRate + 1e-6, "\(fps)Hz，\(speed)pt/s")
            }
        }
    }

    func testMultipleCallbacksWithinOneFrameShareTheSameLimit() {
        var damper = ScrollChromeDamper()
        damper.track(target: 1, animated: false, at: 0)
        damper.track(target: 0.99, animated: false, at: 0.005)
        damper.track(target: 0.98, animated: false, at: 0.005)
        XCTAssertEqual(damper.presentedProgress(at: 0.005), 0.99, accuracy: 1e-6)
        damper.track(target: 0, animated: false, at: 0.009)
        XCTAssertEqual(damper.presentedProgress(at: 0.009), 0.99 - 0.004 * damper.maxRate, accuracy: 1e-6)
    }

    func testFastFlickIsRateLimitedAndFinishesEvenIfFingerHoldsStill() {
        var damper = ScrollChromeDamper(maxRate: 3.6, snapDuration: 0.28)
        let dt = 1.0 / 60.0
        let t0 = 100.0
        damper.track(target: 1.0, animated: false, at: t0)

        // 模拟高速拨动：一帧之内目标直接归零
        let t1 = t0 + dt
        damper.track(target: 0.0, animated: false, at: t1)
        XCTAssertTrue(damper.isAnimating(at: t1))
        // 第一帧立刻推进 1 帧允许的上限（0.06），避免起手空帧
        XCTAssertEqual(damper.presentedProgress(at: t1), 1.0 - dt * 3.6, accuracy: 0.0001)

        // 即使手指按住不动、不再有滚动回调，按时间采样仍匀速滑向 0，约 1/3.6 秒收完
        let mid = t1 + 0.12
        XCTAssertEqual(damper.presentedProgress(at: mid), 1.0 - (dt + 0.12) * 3.6, accuracy: 0.001)
        XCTAssertGreaterThan(damper.presentedProgress(at: mid), 0.45)

        let finish = t0 + 1.0 / 3.6 + 0.001
        XCTAssertEqual(damper.presentedProgress(at: finish), 0.0, accuracy: 0.0001)
        XCTAssertFalse(damper.isAnimating(at: finish))
        XCTAssertTrue(damper.settle(at: finish))
    }

    func testExtendingSlewInSameDirectionKeepsConstantSlope() {
        var damper = ScrollChromeDamper(maxRate: 3.6, snapDuration: 0.28)
        let dt = 1.0 / 60.0
        let t0 = 50.0
        damper.track(target: 1.0, animated: false, at: t0)

        damper.track(target: 0.6, animated: false, at: t0 + dt)
        let p1 = damper.presentedProgress(at: t0 + dt)
        damper.track(target: 0.2, animated: false, at: t0 + 2 * dt)
        let p2 = damper.presentedProgress(at: t0 + 2 * dt)
        damper.track(target: 0.0, animated: false, at: t0 + 3 * dt)
        let p3 = damper.presentedProgress(at: t0 + 3 * dt)

        XCTAssertEqual(1.0 - p1, dt * 3.6, accuracy: 0.0001)
        XCTAssertEqual(p1 - p2, dt * 3.6, accuracy: 0.0001)
        XCTAssertEqual(p2 - p3, dt * 3.6, accuracy: 0.0001)
    }

    func testSnapAfterSlewMatchesVelocityAndCapsDuration() {
        var damper = ScrollChromeDamper(maxRate: 3.6, snapDuration: 0.28)
        let t0 = 20.0
        damper.track(target: 1.0, animated: false, at: t0)
        damper.track(target: 0.0, animated: false, at: t0 + 1.0 / 60.0)

        // 追赶到只剩约 0.22 时松手停稳（同方向吸附）：收尾时长应短于 0.28s，不拖尾
        let tSnap = t0 + 0.215
        let remainingBeforeSnap = damper.presentedProgress(at: tSnap)
        XCTAssertGreaterThan(remainingBeforeSnap, 0.15)
        XCTAssertLessThan(remainingBeforeSnap, 0.30)

        damper.track(target: 0.0, animated: true, at: tSnap)
        let snapRemaining = damper.remainingDuration(at: tSnap)
        XCTAssertGreaterThan(snapRemaining, 0.05)
        XCTAssertLessThan(snapRemaining, 0.18)
        XCTAssertEqual(damper.presentedProgress(at: tSnap), remainingBeforeSnap, accuracy: 0.0001)
        XCTAssertEqual(damper.presentedProgress(at: tSnap + snapRemaining), 0.0, accuracy: 0.0001)
    }

    func testTakeOverIfAnimatingStopsTransitionAtCurrentPosition() {
        var damper = ScrollChromeDamper(maxRate: 3.6, snapDuration: 0.28)
        damper.track(target: 0.0, animated: true, at: 10.0)
        XCTAssertTrue(damper.isAnimating(at: 10.1))

        let taken = damper.takeOverIfAnimating(at: 10.14)
        XCTAssertNotNil(taken)
        // easeOut 在中点约走过 68%，进度应落在 0.25...0.40 之间
        XCTAssertGreaterThan(taken ?? 0, 0.25)
        XCTAssertLessThan(taken ?? 1, 0.40)
        XCTAssertFalse(damper.isAnimating(at: 10.14))
        XCTAssertEqual(damper.target, taken ?? -1, accuracy: 0.0001)
    }

    func testDuplicateAnimatedSnapToSameTargetDoesNotRestart() {
        var damper = ScrollChromeDamper(initialProgress: 0, maxRate: 3.6, snapDuration: 0.28)
        damper.track(target: 1.0, animated: true, at: 10.0)
        let expectedEnd = damper.estimatedEndTime
        damper.track(target: 1.0, animated: true, at: 10.05)
        XCTAssertEqual(damper.estimatedEndTime, expectedEnd)
    }

    func testResetClearsAnimationImmediately() {
        var damper = ScrollChromeDamper(initialProgress: 0, maxRate: 3.6, snapDuration: 0.28)
        damper.track(target: 1.0, animated: true, at: 10.0)
        XCTAssertTrue(damper.isAnimating(at: 10.05))
        damper.reset(to: 1.0)
        XCTAssertFalse(damper.isAnimating(at: 10.05))
        XCTAssertEqual(damper.presentedProgress(at: 10.05), 1.0)
    }

    func testEaseOutCurveProperties() {
        XCTAssertEqual(ScrollChromeDamper.easeOut(0), 0, accuracy: 0.0001)
        XCTAssertEqual(ScrollChromeDamper.easeOut(1), 1, accuracy: 0.0001)
        // cubic-bezier(0, 0, 0.58, 1) 中点大于 0.5 且严格递增
        let q1 = ScrollChromeDamper.easeOut(0.25)
        let q2 = ScrollChromeDamper.easeOut(0.50)
        let q3 = ScrollChromeDamper.easeOut(0.75)
        XCTAssertGreaterThan(q1, 0.25)
        XCTAssertGreaterThan(q2, 0.65)
        XCTAssertLessThan(q2, 0.72)
        XCTAssertGreaterThan(q3, q2)
        XCTAssertLessThan(q3, 1.0)
    }

    private final class Editor {}

    private func sample(_ phase: ScrollChromeSample.Phase, _ offset: Double) -> ScrollChromeSample {
        ScrollChromeSample(
            phase,
            source: ObjectIdentifier(Editor.self),
            offsetY: offset,
            topInset: 103,
            contentHeight: 20_000,
            viewportHeight: 874
        )
    }

    func testModelAndDamperIntegrationOnFastSwipeAndImmediateReversal() {
        var model = ScrollChromeModel()
        var damper = ScrollChromeDamper()
        let dt = 1.0 / 60.0
        var time = 100.0

        func feed(_ phase: ScrollChromeSample.Phase, _ offset: Double) {
            let presented: Double?
            if phase == .dragBegan {
                presented = damper.takeOverIfAnimating(at: time)
            } else if phase == .scrolled, damper.isAnimating(at: time) {
                presented = damper.presentedProgress(at: time)
            } else {
                presented = nil
            }
            let animated = model.handle(sample(phase, offset), presentedProgress: presented)
            damper.track(target: model.progress, animated: animated, at: time)
        }

        feed(.dragBegan, 200)
        // 3 帧内急滑 150pt：模型立刻到 0，但屏幕画面受限于 3.6/s，只收到约 0.82
        for step in 1...3 {
            time += dt
            feed(.scrolled, 200 + Double(step * 50))
        }
        XCTAssertEqual(model.progress, 0)
        XCTAssertGreaterThan(damper.presentedProgress(at: time), 0.75)
        XCTAssertLessThan(damper.presentedProgress(at: time), 0.90)

        // 手指不抬起立刻往回拖：顶栏从反转这一刻的屏幕位置停住并往 1 展开，绝不能先掉下去
        time += dt
        let atReversal = damper.presentedProgress(at: time)
        feed(.scrolled, 340)
        let afterFirstUp = damper.presentedProgress(at: time)
        XCTAssertEqual(afterFirstUp, atReversal, accuracy: 0.0001)
        XCTAssertFalse(damper.isAnimating(at: time))

        time += dt
        feed(.scrolled, 336)
        XCTAssertGreaterThan(damper.presentedProgress(at: time), afterFirstUp)
    }
}
