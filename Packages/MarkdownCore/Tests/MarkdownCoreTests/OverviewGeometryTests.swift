// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import MarkdownCore
import XCTest

final class OverviewGeometryTests: XCTestCase {
    private func stage(_ width: CGFloat, _ height: CGFloat, top: CGFloat = 0, sidebar: CGFloat = 0) -> OverviewStage {
        OverviewStage(
            originInWindow: .zero, size: CGSize(width: width, height: height), safeOrigin: .zero,
            sidebarWidth: sidebar, contentTop: top
        )
    }

    // MARK: 和 Safari 对

    /// 从 iOS 27.3 的 Safari 录屏里逐帧量出来的四条边（放慢 10 倍录）。和公式比，iPhone 上最多差 0.9pt，iPad 上 1.4pt。
    /// `q`、`s` 是那一刻主卡片和网格各走到哪儿，由弹簧公式算出。
    private struct Frame {
        let q, s, left, top, right, bottom: CGFloat
        init(_ q: CGFloat, _ s: CGFloat, _ left: CGFloat, _ top: CGFloat, _ right: CGFloat, _ bottom: CGFloat) {
            (self.q, self.s, self.left, self.top, self.right, self.bottom) = (q, s, left, top, right, bottom)
        }
    }

    private func check(
        _ frames: [Frame], page: CGSize, card: CGRect, accuracy: CGFloat = 1, file: StaticString = #filePath, line: UInt = #line
    ) {
        let stage = stage(page.width, page.height)
        for frame in frames {
            let clip = OverviewCardPlacement(
                progress: frame.q, stage: stage, card: stage.landing(on: card, gridScale: frame.s), pageRadius: 62, cardRadius: 15
            ).clip
            for (edge, ours, safari) in [
                ("左", clip.minX, frame.left), ("上", clip.minY, frame.top),
                ("右", clip.maxX, frame.right), ("下", clip.maxY, frame.bottom),
            ] {
                XCTAssertEqual(ours, safari, accuracy: accuracy, "走到\(frame.q)时\(edge)边", file: file, line: line)
            }
        }
    }

    func testOpeningFollowsSafariOnAPortraitPhone() {
        check([
            Frame(0.1665, 0.9064, 5.14, 42.49, 403.68, 884.92),
            Frame(0.3564, 0.9153, 8.80, 89.69, 362.02, 803.34),
            Frame(0.5482, 0.9265, 13.49, 137.31, 319.35, 720.67),
            Frame(0.8178, 0.9487, 17.40, 203.31, 258.02, 603.34),
            Frame(0.9830, 0.9766, 18.03, 242.11, 218.34, 529.50),
            Frame(1.0038, 0.9940, 16.68, 245.32, 211.68, 518.68),
        ], page: CGSize(width: 440, height: 956), card: CGRect(x: 16, y: 244, width: 196, height: 276))
    }

    func testOpeningFollowsSafariOnALandscapePhone() {
        check([
            Frame(0.0875, 0.9031, 30.82, 24.65, 925.35, 434.01),
            Frame(0.4874, 0.9222, 170.66, 138.32, 785.35, 407.01),
            Frame(0.8772, 0.9552, 306.98, 252.63, 648.99, 384.01),
            Frame(1.0036, 0.9898, 351.46, 292.97, 604.83, 379.68),
        ], page: CGSize(width: 956, height: 440), card: CGRect(x: 350, y: 292.67, width: 256.17, height: 88.33))
    }

    func testOpeningFollowsSafariOnAPad() {
        check([
            Frame(0.3003, 0.9124, 12.93, 35.97, 672.53, 983.02),
            Frame(0.4885, 0.9225, 17.74, 57.49, 570.43, 838.84),
            Frame(0.8741, 0.9550, 24.75, 93.47, 354.07, 536.55),
            Frame(1.0040, 0.9898, 19.51, 95.89, 273.04, 424.25),
        ], page: CGSize(width: 834, height: 1210), card: CGRect(x: 16.5, y: 92.69, width: 256, height: 331.81), accuracy: 1.5)
    }

    func testReturningFollowsSafari() {
        // 返回时落点不跟着网格走
        check([
            Frame(0.9592, 1, 218.78, 233.97, 424.68, 537.75),
            Frame(0.5628, 1, 128.33, 137.35, 431.02, 711.00),
            Frame(0.2232, 1, 50.99, 54.35, 436.35, 858.68),
        ], page: CGSize(width: 440, height: 956), card: CGRect(x: 228, y: 244, width: 196, height: 276))
    }

    // MARK: 两头

    func testPageStartsWhereItIs() {
        let stage = stage(1210, 834, top: 116, sidebar: 320)
        let place = OverviewCardPlacement(
            progress: 0, stage: stage, card: CGRect(x: 344, y: 120, width: 260, height: 200), pageRadius: 30, cardRadius: 16
        )
        XCTAssertEqual(place.scale, 1)
        XCTAssertEqual(place.offset, .zero)
        XCTAssertEqual(place.clip, CGRect(x: 320, y: 0, width: 890, height: 834), "边栏那一截不在里面")
        XCTAssertEqual(place.radius, 30)
    }

    /// 落定以后，内容区的左上角正好是卡片的左上角，边栏和顶栏都在卡片外面。
    func testPageLandsWithItsContentInTheCard() {
        for (stage, card) in [
            (stage(402, 874, top: 122), CGRect(x: 16, y: 130, width: 178, height: 240)),
            (stage(1210, 834, top: 116, sidebar: 320), CGRect(x: 344, y: 120, width: 260, height: 210)),
        ] {
            let place = OverviewCardPlacement(progress: 1, stage: stage, card: card, pageRadius: 30, cardRadius: 16)
            XCTAssertEqual(place.scale, card.width / stage.page.width, accuracy: 0.0001)
            XCTAssertEqual(place.clip, card)
            XCTAssertEqual(stage.content.minX * place.scale + place.offset.width, card.minX, accuracy: 0.001)
            XCTAssertEqual(stage.content.minY * place.scale + place.offset.height, card.minY, accuracy: 0.001)
            XCTAssertEqual(place.radius, 16)
        }
    }

    /// 弹簧冲过头时照样算得出来，圆角不为负。
    func testOvershootIsAllowed() {
        let stage = stage(402, 874, top: 122)
        let place = OverviewCardPlacement(
            progress: 1.02, stage: stage, card: CGRect(x: 16, y: 130, width: 178, height: 240), pageRadius: 900, cardRadius: 0
        )
        XCTAssertLessThan(place.clip.width, 178)
        XCTAssertEqual(place.radius, 0)
    }

    func testPageStaysWithoutACard() {
        let stage = stage(402, 874, top: 122)
        let place = OverviewCardPlacement(progress: 0.7, stage: stage, card: nil, pageRadius: 44, cardRadius: 44)
        XCTAssertEqual(place.scale, 1)
        XCTAssertEqual(place.offset, .zero)
        XCTAssertEqual(place.clip, stage.page)
    }

    // MARK: 网格

    private func metrics(_ stage: OverviewStage, regular: Bool = true, sidebar: Bool = true) -> OverviewGridMetrics {
        OverviewGridMetrics(stage: stage, isRegularWidth: regular, usesSidebar: sidebar)
    }

    func testColumnsFollowTheWidth() {
        XCTAssertEqual(metrics(stage(375, 812, top: 110), regular: false, sidebar: false).columnCount, 2, "13 mini竖屏")
        XCTAssertEqual(metrics(stage(440, 956, top: 122), regular: false, sidebar: false).columnCount, 2, "18 Pro Max竖屏")
        XCTAssertEqual(metrics(stage(812, 375, top: 96), regular: false).columnCount, 3, "13 mini横屏")
        XCTAssertEqual(metrics(stage(834, 1210, top: 120)).columnCount, 3, "iPad竖屏")
        XCTAssertEqual(metrics(stage(1024, 1366, top: 120, sidebar: 320)).columnCount, 3, "大iPad竖屏，展开边栏")
        XCTAssertEqual(metrics(stage(834, 1210, top: 120, sidebar: 300)).columnCount, 2, "11英寸竖屏展开边栏，剩得窄")
        XCTAssertEqual(metrics(stage(1210, 834, top: 120, sidebar: 300)).columnCount, 3, "iPad横屏")
    }

    /// 横屏、iPad 的卡片和顶栏以下那一整块一个比例，落定时整页都在卡片里，不裁也不留边。
    func testCardsMatchTheContentRegion() {
        for stage in [stage(812, 375, top: 96), stage(956, 440, top: 96), stage(834, 1210, top: 120), stage(1210, 834, top: 120, sidebar: 300)] {
            let ratio = metrics(stage).aspectRatio
            XCTAssertEqual(ratio, stage.page.width / (stage.size.height - stage.contentTop), accuracy: 0.0001)
        }
        // iPad 上和 Safari 量出来的一样：竖屏 0.77，横屏带边栏 1.27
        XCTAssertEqual(metrics(stage(834, 1210, top: 120)).aspectRatio, 0.77, accuracy: 0.01)
        XCTAssertEqual(metrics(stage(1210, 834, top: 120, sidebar: 300)).aspectRatio, 1.27, accuracy: 0.01)
    }

    func testPortraitPhoneCardsAreFixed() {
        XCTAssertEqual(metrics(stage(375, 812, top: 110), regular: false, sidebar: false).aspectRatio, 0.74)
    }

    /// 「＋」「✓」只在一处：用边栏的在顶栏，不用的在常驻面板的胶囊里。宽大于高、却没有边栏的小窗口也一样，不能两处都有。
    func testControlsGoWhereTheShellHasRoom() {
        XCTAssertTrue(metrics(stage(812, 375, top: 96), regular: false).usesTopBar)
        XCTAssertTrue(metrics(stage(834, 1210, top: 120)).usesTopBar)
        XCTAssertFalse(metrics(stage(375, 812, top: 110), regular: false, sidebar: false).usesTopBar)
        let small = metrics(stage(590, 500, top: 80), regular: false, sidebar: false)
        XCTAssertFalse(small.usesTopBar)
        XCTAssertEqual(small.aspectRatio, 0.74)
    }

    func testExtremeWindowsKeepUsableCards() {
        XCTAssertEqual(metrics(stage(1366, 300, top: 120)).aspectRatio, 3.2)
        XCTAssertEqual(metrics(stage(400, 1300, top: 120)).aspectRatio, 0.6)
    }

    // MARK: 一格一格怎么排，拖动时手指在哪一格

    /// 横屏 iPhone 13 mini：三列，每格 217 × 114（缩略图 75，下面是名称），共 11 张
    private let landscapeCells = OverviewGridCells(columns: 3, columnSpacing: 14, rowSpacing: 16)
    private let landscapeSize = CGSize(width: 679, height: 114 * 4 + 16 * 3)

    func testCellsFillRowsLeftToRight() {
        let frames = (0..<11).map { landscapeCells.frame(at: $0, count: 11, in: landscapeSize) }
        XCTAssertEqual(frames[0], CGRect(x: 0, y: 0, width: 217, height: 114))
        XCTAssertEqual(frames[2].maxX, 679, accuracy: 0.01)
        XCTAssertEqual(frames[3], CGRect(x: 0, y: 130, width: 217, height: 114))
        XCTAssertEqual(frames[10].maxY, landscapeSize.height, accuracy: 0.01)
        for (index, frame) in frames.enumerated() {
            for other in frames[(index + 1)...] { XCTAssertFalse(frame.intersects(other)) }
        }
    }

    func testFingerIsOnTheCellItCovers() {
        func index(_ x: CGFloat, _ y: CGFloat, count: Int = 11) -> Int? { landscapeCells.index(at: CGPoint(x: x, y: y), count: count, in: landscapeSize) }
        for i in 0..<11 {
            let cell = landscapeCells.frame(at: i, count: 11, in: landscapeSize)
            for (dx, dy) in [(0.5, 0.5), (0.02, 0.5), (0.98, 0.5), (0.5, 0.02), (0.5, 0.98)] {
                XCTAssertEqual(index(cell.minX + cell.width * dx, cell.minY + cell.height * dy), i, "第\(i)格里的(\(dx),\(dy))")
            }
        }
        // 两格之间算近的那一格
        XCTAssertEqual(index(217 + 5, 50), 0)
        XCTAssertEqual(index(217 + 9, 50), 1)
        XCTAssertEqual(index(100, 114 + 6), 0)
        XCTAssertEqual(index(100, 114 + 10), 3)
        // 网格外面算靠边的，最后一行空着的地方算最后一张
        XCTAssertEqual(index(-40, -200), 0)
        XCTAssertEqual(index(900, 20), 2)
        XCTAssertEqual(index(600, 450), 10)
        XCTAssertEqual(index(100, 5000), 9)
        XCTAssertNil(landscapeCells.index(at: .zero, count: 0, in: .zero))
    }

    func testSingleColumnAndSingleCard() {
        let cells = OverviewGridCells(columns: 2, columnSpacing: 14, rowSpacing: 20)
        let size = CGSize(width: 334, height: 260)
        XCTAssertEqual(cells.frame(at: 0, count: 1, in: size), CGRect(x: 0, y: 0, width: 160, height: 260))
        XCTAssertEqual(cells.index(at: CGPoint(x: 300, y: 100), count: 1, in: size), 0)
    }
}
