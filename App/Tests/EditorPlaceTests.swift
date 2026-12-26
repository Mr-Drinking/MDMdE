// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import UIKit
import XCTest
@testable import MDMdE

/// 编辑区停在哪儿：换宽、关掉再打开、正文在别处改过，看着的都还是原来那一段。
/// 滚动位置是点数，TextKit 2 里没排过版的段落高度是估的，所以一律按源码行号核对（docs/pitfalls/editor-layout.md）。
@MainActor
final class EditorPlaceTests: XCTestCase {
    /// 600 行：300 段，每段隔一个空行，换宽以后占的行数会变。
    private static let short = (1...300).map { "第\($0)段。" + String(repeating: "转屏以后换行会变，同一段在横屏、竖屏、并排时各占几行都不一样。", count: 3) }
        .joined(separator: "\n\n") + "\n"
    private static let long = try! String(
        contentsOf: Bundle.main.url(forResource: "samples", withExtension: nil)!.appending(path: "long-100k.md"), encoding: .utf8
    )

    /// 编辑区摆成的样子：大小，顶栏、底栏、刘海和边栏占掉的留白。
    private struct Shape {
        let name: String
        let width, height, top, bottom, leading, trailing: CGFloat

        static let portrait = Shape(name: "手机竖屏", width: 440, height: 955, top: 118, bottom: 114, leading: 0, trailing: 0)
        static let landscape = Shape(name: "手机横屏", width: 955, height: 440, top: 58, bottom: 41, leading: 62, trailing: 62)
        static let split = Shape(name: "手机横屏并排", width: 509, height: 440, top: 58, bottom: 41, leading: 62, trailing: 0)
        static let pad = Shape(name: "iPad横屏", width: 1210, height: 834, top: 86, bottom: 40, leading: 0, trailing: 0)
        static let padSidebar = Shape(name: "iPad横屏带边栏", width: 1210, height: 834, top: 86, bottom: 40, leading: 320, trailing: 0)
        static let padSplit = Shape(name: "iPad带边栏并排", width: 765, height: 834, top: 86, bottom: 40, leading: 320, trailing: 0)
        static let padTall = Shape(name: "iPad竖屏", width: 834, height: 1210, top: 88, bottom: 40, leading: 0, trailing: 0)
        static let padNarrow = Shape(name: "iPad窄窗口", width: 502, height: 1210, top: 88, bottom: 114, leading: 0, trailing: 0)
        static let all = [portrait, landscape, split, pad, padSidebar, padSplit, padTall, padNarrow]
    }

    /// 一个装着编辑器的页面。大小、留白分开改，先后次序由用例定。
    @MainActor
    private final class Page {
        let editor = EditorViewController(preferences: EditorPreferences())
        private let container = UIView(), root: UIViewController

        init(in window: UIWindow) { root = window.rootViewController! }

        func setInsets(_ shape: Shape) {
            editor.updateChromeInsets(top: shape.top, bottom: shape.bottom, leading: shape.leading, trailing: shape.trailing)
        }

        func resize(_ size: CGSize) { container.frame = CGRect(origin: .zero, size: size) }
        func layout() { container.layoutIfNeeded() }

        /// 留白和大小一起换，一步到位。
        func change(to shape: Shape) {
            setInsets(shape)
            resize(CGSize(width: shape.width, height: shape.height))
            layout()
        }

        /// 挂进窗口，摆成这个样子。
        func show(_ shape: Shape) {
            root.addChild(editor)
            resize(CGSize(width: shape.width, height: shape.height))
            editor.view.frame = container.bounds
            editor.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(editor.view)
            root.view.addSubview(container)
            editor.didMove(toParent: root)
            setInsets(shape)
            layout()
        }

        /// 大小还在动画里变。
        var isAnimating: Bool { container.layer.animationKeys()?.isEmpty == false }

        /// 从窗口摘下来（切到别的标签页）。
        func hide() {
            editor.willMove(toParent: nil)
            container.removeFromSuperview()
            editor.removeFromParent()
        }

        func close() {
            editor.teardown()
            hide()
        }

        /// 现在顶端是第几行。先排一次再读：没排过的视口照着要去的那一行答，和真停着的地方能差十几行。
        var topLine: Double {
            let view = editor.textView
            view.textViewportLayoutControllerReceivedSetNeedsLayout(view.textLayoutManager!.textViewportLayoutController)
            view.layoutIfNeeded()
            return editor.currentTopLine
        }

        /// 像人那样一段一段滚下去，过了第 line 行停下。
        func scroll(past line: Double) {
            let view = editor.textView
            while editor.currentTopLine < line {
                view.setContentOffset(CGPoint(x: 0, y: view.contentOffset.y + 400), animated: false)
                view.layoutIfNeeded()
            }
        }

        /// 滚到底。滚过去的那一带排了版，内容的总高会变，滚到不再动为止。
        func scrollToEnd() {
            let view = editor.textView
            for _ in 0..<400 {
                let end = view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom
                if abs(view.contentOffset.y - end) < 1 { return }
                view.setContentOffset(CGPoint(x: 0, y: min(end, view.contentOffset.y + 700)), animated: false)
                view.layoutIfNeeded()
            }
        }

        /// 手指走一步：往上翻是负的。
        func drag(_ distance: Int) {
            let view = editor.textView
            view.contentOffset.y += CGFloat(distance)
            view.layoutIfNeeded()
        }

        /// 正文那一栏此刻的样子。
        func picture() -> Picture {
            let view = editor.textView, height = Int(view.bounds.height), left = view.textContainerInset.left
            var cells = [UInt8](repeating: 255, count: Picture.columns * height)
            cells.withUnsafeMutableBytes { bytes in
                let context = CGContext(
                    data: bytes.baseAddress, width: Picture.columns, height: height, bitsPerComponent: 8, bytesPerRow: Picture.columns,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0
                )!
                context.translateBy(x: 0, y: CGFloat(height))
                context.scaleBy(x: CGFloat(Picture.columns) / (view.bounds.width - left - view.textContainerInset.right), y: -1)
                context.translateBy(x: -left, y: -view.contentOffset.y)
                view.layer.render(in: context)
            }
            return Picture(cells: cells)
        }

        /// 看得见的最后一段是不是文稿的最后一段。
        var showsTheEnd: Bool {
            let view = editor.textView, layout = view.textLayoutManager!
            view.layoutIfNeeded()
            return layout.textViewportLayoutController.viewportRange!.endLocation.compare(layout.documentRange.endLocation) != .orderedAscending
        }
    }

    /// 正文画成一张窄条，竖着一点一格，横着压成 24 格。跳没跳只看它：没排过的那一片，TextKit 报的坐标和画出来的不是一回事。
    private struct Picture {
        static let columns = 24
        let cells: [UInt8]

        /// 和 `old` 整个往下挪 `distance` 点比，平均每格差多少（0 到 255）。`rows`：只比最上面这么多点。
        func difference(from old: Picture, movedDown distance: Int = 0, rows: Int = .max) -> Double {
            let gap = distance * Self.columns, count = min(cells.count - gap, rows == .max ? .max : rows * Self.columns)
            return cells.withUnsafeBufferPointer { new in
                old.cells.withUnsafeBufferPointer { old in
                    var total = 0
                    for index in 0..<count { total += abs(Int(new[index + gap]) - Int(old[index])) }
                    return Double(total) / Double(count)
                }
            }
        }
    }

    private var window: UIWindow!

    override func setUp() async throws {
        window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
    }

    override func tearDown() async throws { window.isHidden = true }

    private func open(_ text: String, _ shape: Shape, topLine: Double? = nil, scrollY: CGFloat? = nil) async throws -> Page {
        let page = Page(in: window)
        // 文稿总是先载入、后上屏
        page.editor.loadDocumentText(text, restoreCaret: 0, restoreScrollY: scrollY, restoreTopLine: topLine)
        page.show(shape)
        try await settle()
        return page
    }

    /// 等几帧过去：大纲跳转隔两轮才对准，有的布局也排在下一轮。数帧不数毫秒，机器忙的时候跟着变长。
    private func settle() async throws {
        let frames = FrameCounter()
        defer { frames.stop() }
        try await waitUntil("过三帧") { frames.count >= 3 }
    }

    private final class FrameCounter: NSObject {
        private(set) var count = 0
        private var link: CADisplayLink?

        override init() {
            super.init()
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }

        @objc private func tick() { count += 1 }
        func stop() { link?.invalidate() }
    }

    // MARK: - 换宽

    /// 转屏、开关并排和边栏、拉窗口以后，顶端还是原来那一行。留白和宽度谁先到、带不带动画、一步到位还是一帧帧地变，次序都随机；
    /// 动画的最后几步常常先过头 1 点再回来，只差 1 点也算换宽。属性动画里约束算得晚一步，单算一种。
    func testChangingWidthKeepsTheTopLine() async throws {
        for (name, text) in [("600行", Self.short), ("10万字", Self.long)] {
            let lines = Double(text.split(separator: "\n", omittingEmptySubsequences: false).count)
            var random = SplitMix(state: 20_261_224)
            for round in 0..<8 {
                var shape = try XCTUnwrap(Shape.all.randomElement(using: &random))
                let page = try await open(text, shape), target = Double.random(in: lines * 0.2...lines * 0.75, using: &random)
                if round.isMultiple(of: 2) { page.scroll(past: target) } else {
                    page.editor.scrollToZeroBasedLine(Int(target))
                    try await settle()
                }
                let line = page.topLine
                var trail = "\(name)，停在第\(line)行，\(shape.name)"
                for _ in 0..<5 {
                    let from = shape
                    shape = try XCTUnwrap(Shape.all.filter { $0.name != from.name }.randomElement(using: &random))
                    trail += try await change(page, from: from, to: shape, using: &random)
                    XCTAssertEqual(page.topLine, line, accuracy: 1, trail)
                    XCTAssertGreaterThan(page.editor.textView.contentSize.height, 5000, "内容高度塌了：\(trail)")
                }
                page.close()
            }
        }
    }

    /// 换成另一个样子，返回怎么换的。
    private func change(_ page: Page, from: Shape, to: Shape, using random: inout SplitMix) async throws -> String {
        let order = Int.random(in: 0..<3, using: &random), way = Int.random(in: 0..<4, using: &random)
        func resize(_ part: CGFloat, extra: CGFloat = 0) {
            page.resize(CGSize(
                width: (from.width + (to.width - from.width) * part).rounded() + extra, height: (from.height + (to.height - from.height) * part).rounded()
            ))
            page.layout()
        }
        if order < 2 { page.setInsets(to) }
        if order == 0 {
            page.layout()
            await Task.yield()
        }
        let whole = { resize(1) }
        switch way {
        case 0: UIView.animate(withDuration: 0.06, animations: whole)
        case 1: UIViewPropertyAnimator(duration: 0.06, curve: .easeInOut, animations: whole).startAnimation()
        case 2: resize(1)
        default:
            for part in [0.3, 0.7, 0.95] as [CGFloat] {
                resize(part)
                await Task.yield()
            }
            resize(1, extra: 1)
            await Task.yield()
            resize(1)
        }
        if order == 2 {
            page.setInsets(to)
            page.layout()
        }
        try await waitUntil("动画完") { !page.isAnimating }
        try await settle()
        return " → \(to.name)（留白\(["先到", "一起到", "后到"][order])，\(["带动画", "带属性动画", "一步到位", "一帧帧"][way])）"
    }

    /// 停在文末，视图一样宽，只换左右留白（开关边栏、行号栏变宽）：全篇高度不能塌，还在文末附近。
    /// 以前文末那几段会从头排起，全篇高度只剩一屏多，画面跳回开头几行，还滚不下去；打着字碰上行号多一位就这样（作者报的，2026-12-25）。
    func testChangingTheSidesAtTheEndKeepsTheWholeText() async throws {
        func shape(_ leading: CGFloat) -> Shape {
            Shape(name: "左边让\(leading)", width: 375, height: 812, top: 106, bottom: 114, leading: leading, trailing: 0)
        }
        for (name, text) in [("600行", Self.short), ("10万字", Self.long)] {
            let count = text.split(separator: "\n", omittingEmptySubsequences: false).count
            for back in [2, 6, 14] {
                let page = try await open(text, shape(0)), view = page.editor.textView
                page.editor.scrollToZeroBasedLine(count - back)
                try await settle()
                let line = page.topLine
                XCTAssertGreaterThan(line, Double(count) * 0.9, name)
                for (step, leading) in [30, 0, 44, 0, 20, 0].enumerated() as EnumeratedSequence<[CGFloat]> {
                    let what = "\(name)，离文末\(back)行，第\(step + 1)次"
                    if step.isMultiple(of: 2) { view.insertText("\n") }
                    page.change(to: shape(leading))
                    try await settle()
                    // 每行至少一行高，比这还矮就是有几段叠到开头去了
                    XCTAssertGreaterThan(view.contentSize.height, CGFloat(count) * 13, what)
                    XCTAssertGreaterThan(view.contentOffset.y, CGFloat(count) * 13, what)
                    // 变宽了行数变少，会被底边截住，上面多露出几行
                    XCTAssertGreaterThan(page.topLine, line - 16, what)
                }
                page.close()
            }
        }
    }

    /// 停得再深，换宽也是直接到位。由着文本视图自己找的话，它从文首附近一屏一屏排过去，停在第1000行要挪六十来次，开关并排的动画只剩十几帧。
    func testChangingWidthDoesNotWalkFromTheTop() async throws {
        let page = try await open(Self.long, .padSidebar)
        page.editor.scrollToZeroBasedLine(1000)
        try await settle()
        for shape in [Shape.padSplit, .padSidebar, .padTall, .landscape] {
            var moves = 0
            let watch = page.editor.textView.observe(\.contentOffset, options: [.old, .new]) { _, change in
                if change.oldValue != change.newValue { MainActor.assumeIsolated { moves += 1 } }
            }
            page.change(to: shape)
            watch.invalidate()
            XCTAssertLessThan(moves, 20, shape.name)
            XCTAssertEqual(page.topLine, 1000, accuracy: 1, shape.name)
        }
        page.close()
    }

    /// 停在文末时，换成更高、更宽的样子会被底边截住，上面多露出几行；换回来还是文末，没有越换越往上。
    func testTurningAtTheEndComesBackToTheEnd() async throws {
        for (from, to) in [(Shape.landscape, Shape.portrait), (.pad, .padTall), (.split, .landscape)] {
            let page = try await open(Self.short, from)
            page.scrollToEnd()
            let line = page.topLine
            XCTAssertTrue(page.showsTheEnd, from.name)
            for _ in 0..<3 {
                for shape in [to, from] {
                    page.change(to: shape)
                    try await settle()
                }
                XCTAssertEqual(page.topLine, line, accuracy: 0.5, "\(from.name) → \(to.name) → 回来")
                XCTAssertTrue(page.showsTheEnd, "\(from.name) → \(to.name) → 回来")
            }
            page.close()
        }
    }

    /// 在屏幕上改字号、开行号：整篇重排，顶端还是原来那一行。
    func testChangingTextSizeKeepsTheTopLine() async throws {
        let steps: [(String, (inout EditorPreferences) -> Void)] = [
            ("放大字号", { $0.fontSizeOffset = 5 }), ("打开行号", { $0.showsLineNumbers = true }),
            ("缩回字号", { $0.fontSizeOffset = -2 }),
        ]
        for (name, text, line) in [("600行", Self.short, 300), ("10万字", Self.long, 800)] {
            let page = try await open(text, .portrait), view = page.editor.textView
            page.editor.scrollToZeroBasedLine(line)
            try await settle()
            let place = page.topLine
            func check(_ what: String, _ change: () -> Void) async throws {
                let height = view.contentSize.height
                change()
                page.layout()
                try await settle()
                XCTAssertNotEqual(view.contentSize.height, height, "\(name)，\(what)：没有重排，等于没测")
                XCTAssertEqual(page.topLine, place, accuracy: 1, "\(name)，\(what)")
                XCTAssertEqual(try XCTUnwrap(page.editor.place), page.topLine, accuracy: 1, "\(name)，\(what)：记着的和看着的对不上")
            }
            var preferences = EditorPreferences()
            for (what, change) in steps {
                change(&preferences)
                try await check(what) { page.editor.updatePreferences(preferences) }
            }
            page.close()
        }
    }

    /// 停在最顶的，换宽以后还贴着顶栏。
    func testTurningAtTheTopStaysAtTheTop() async throws {
        let page = try await open(Self.short, .portrait), view = page.editor.textView
        XCTAssertEqual(view.contentOffset.y, -Shape.portrait.top, accuracy: 0.5)
        for shape in [Shape.landscape, .portrait, .padSidebar] {
            page.change(to: shape)
            try await settle()
            XCTAssertEqual(view.contentOffset.y, -shape.top, accuracy: 0.5, shape.name)
        }
        page.close()
    }

    /// 跳到第一行就是停在最顶，连文首的留白一起露出来：预览滚回最顶再切回编辑、从大纲点第一个标题，走的都是这里。
    func testJumpingToTheFirstLineStopsAtTheVeryTop() async throws {
        let page = try await open(Self.short, .portrait), view = page.editor.textView
        for line in [300, 0, 1] {
            page.editor.scrollToZeroBasedLine(line)
            try await settle()
            if line == 0 {
                XCTAssertEqual(view.contentOffset.y, -Shape.portrait.top, accuracy: 0.5)
            } else {
                XCTAssertGreaterThan(view.contentOffset.y, -Shape.portrait.top + 1, "第\(line)行")
            }
        }
        page.close()
    }

    /// 从大纲跳过去，停在那一行，差不过一行；没排过版的地方也一样，跳完马上换宽也一样。
    func testJumpingLandsOnTheLine() async throws {
        var random = SplitMix(state: 3)
        for first in Shape.all {
            let page = try await open(Self.long, first)
            var shape = first
            for round in 0..<12 {
                let line = Int.random(in: 100...1400, using: &random)
                page.editor.scrollToZeroBasedLine(line)
                try await settle()
                if round.isMultiple(of: 2) {
                    shape = try XCTUnwrap(Shape.all.filter { $0.name != shape.name }.randomElement(using: &random))
                    page.change(to: shape)
                }
                XCTAssertEqual(page.topLine, Double(line), accuracy: 1, "\(shape.name)，\(round.isMultiple(of: 2) ? "跳完换了宽" : "跳完")")
            }
            page.close()
        }
    }

    /// 查找的下一处、上一处，不管多远，停下来匹配的字都露在屏幕上，报给预览的就是停下的那一行；本来就露着的不挪。
    /// 系统查找每到一处调的就是 `scrollRangeToVisible`。没排过版的地方坐标是估的，照着滚一次，屏幕上看不到那个字。
    func testFindingShowsTheMatchHoweverFar() async throws {
        var random = SplitMix(state: 20)
        let longer = String(repeating: Self.long, count: 10)
        for (name, text, query, shape) in [
            ("10万字", Self.long, "要点二", Shape.portrait), ("10万字", Self.long, "要点二", .split), ("10万字", Self.long, "要点二", .padSplit),
            ("108万字", longer, "-20-", .split),
        ] {
            let page = try await open(text, shape), view = page.editor.textView, string = text as NSString
            var matches: [NSRange] = [], from = 0
            while case let found = string.range(of: query, range: NSRange(location: from, length: string.length - from)), found.length > 0 {
                matches.append(found)
                from = NSMaxRange(found)
            }
            XCTAssertGreaterThanOrEqual(matches.count, 10)
            func range(_ range: NSRange) throws -> UITextRange {
                let start = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: range.location))
                return try XCTUnwrap(view.textRange(from: start, to: XCTUnwrap(view.position(from: start, offset: range.length))))
            }
            func top(_ match: UITextRange) -> CGFloat { view.firstRect(for: match).minY - view.contentOffset.y }
            var reported: Double?
            page.editor.onTopLineChanged = { reported = $0 }
            // 第一处，上一处绕到最后，再往回一处，下一处绕回开头，然后乱跳
            let last = matches.count - 1, order = [0, last, last - 1, last, 0, 1] + (0..<8).map { _ in Int.random(in: 0...last, using: &random) }
            for (step, index) in order.enumerated() {
                let what = "\(name)，\(shape.name)，第\(step)步到第\(index)处"
                reported = nil
                let match = try range(matches[index])
                view.scrollRangeToVisible(match, inDocument: nil as (any NSCopying & NSObjectProtocol)?)
                try await settle()
                let line = page.topLine, height = view.firstRect(for: match).height
                XCTAssertGreaterThanOrEqual(top(match), shape.top, what)
                XCTAssertLessThanOrEqual(top(match) + height, shape.height, what)
                if step > 0, order[step - 1] != index {
                    XCTAssertEqual(try XCTUnwrap(reported, what), line, accuracy: 0.5, "\(what)：预览跟到了别处")
                }
                // 屏幕当中的字，再找到它也不动
                let middle = CGPoint(x: view.textContainerInset.left + 40, y: view.contentOffset.y + (shape.top + shape.height) / 2)
                let near = try XCTUnwrap(view.closestPosition(to: middle)), offset = view.contentOffset.y
                view.scrollRangeToVisible(try XCTUnwrap(view.textRange(from: near, to: XCTUnwrap(view.position(from: near, offset: 1)))), inDocument: nil as (any NSCopying & NSObjectProtocol)?)
                try await settle()
                XCTAssertEqual(view.contentOffset.y, offset, accuracy: 0.5, "\(what)：本来就看得见，却挪了")
            }
            page.close()
        }
    }

    /// 文末换宽被底边截住时，记着的不是看着的那一行。这时跳到最后一屏里的一行，画面不用动，记着的也要跟着作废。
    func testJumpingWithoutScrollingForgetsTheOldLine() async throws {
        let page = try await open(Self.short, .padSplit)
        page.scrollToEnd()
        page.change(to: .pad)
        try await settle()
        let shown = page.topLine
        XCTAssertGreaterThan(try XCTUnwrap(page.editor.place), shown + 1, "前提：记着的和看着的不是同一行")
        page.editor.scrollToZeroBasedLine(596)
        try await settle()
        XCTAssertEqual(page.topLine, shown, accuracy: 0.1, "前提：已经到底，画面不动")
        XCTAssertEqual(try XCTUnwrap(page.editor.place), shown, accuracy: 0.1)
        page.close()
    }

    // MARK: - 关掉再打开

    /// 存下来的是第几行，再打开时宽度一样、不一样都停在那一行。以前存离文首多少点，长文宽度没变也会偏几百行。
    func testOpeningAgainGoesBackToTheSavedLine() async throws {
        for (name, text) in [("600行", Self.short), ("10万字", Self.long)] {
            let lines = Double(text.split(separator: "\n", omittingEmptySubsequences: false).count)
            for (index, part) in [0.3, 0.55, 0.75].enumerated() {
                let before = try await open(text, .portrait)
                if index == 1 {
                    before.editor.scrollToZeroBasedLine(Int(lines * part))
                    try await settle()
                } else { before.scroll(past: lines * part) }
                let line = before.topLine, scrollY = before.editor.currentScrollDistanceFromTop
                XCTAssertEqual(before.editor.place, line)
                before.close()
                for shape in [Shape.portrait, .landscape, .padSidebar] {
                    let after = try await open(text, shape, topLine: line, scrollY: scrollY)
                    XCTAssertEqual(after.topLine, line, accuracy: 0.1, "\(name)，\(shape.name)")
                    after.close()
                }
            }
        }
    }

    /// 停下来接着往上滚，手指走多少，正文就走多少，不自己跳开。从大纲跳过去、再打开、换了宽度停下的都一样：上面都是没排过的段落，高度是估的。
    /// 手机横屏并排那一栏又窄又矮，最容易跳。跟着滚动走的两样也看住：顶栏往上滚不缩回去，报给预览的行号不倒着走。
    func testScrollingUpFollowsTheFinger() async throws {
        var random = SplitMix(state: 30)
        for (name, text, shape, count) in [("10万字", Self.long, Shape.split, 6), ("10万字", Self.long, .padSplit, 3), ("600行", Self.short, .portrait, 3)] {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
            for round in 0..<count {
                let line = Int.random(in: lines / 4...lines - 100, using: &random), way = ["再打开", "跳过去", "换了宽"][round % 3]
                let page = try await open(text, way == "换了宽" ? .landscape : shape, topLine: way == "再打开" ? Double(line) : nil)
                if way != "再打开" { page.editor.scrollToZeroBasedLine(line) }
                if way == "换了宽" { page.change(to: shape) }
                try await settle()

                let chrome = Chrome()
                page.editor.onScrollChromeUpdate = { chrome.model.handle($0) }
                page.editor.onTopLineChanged = { chrome.lines.append($0) }
                page.editor.scrollViewWillBeginDragging(page.editor.textView)
                var before = page.picture()
                for step in 0..<24 {
                    let distance = Int.random(in: 20...90, using: &random), where_ = "\(name)，\(shape.name)，\(way)停在第\(line)行，往上第\(step)步"
                    page.drag(-distance)
                    // 对上了的差不过 4，跳了的都在 30 以上
                    let after = page.picture()
                    XCTAssertLessThan(after.difference(from: before, movedDown: distance), 8, where_)
                    XCTAssertEqual(chrome.model.progress, 1, "顶栏缩回去了：\(where_)")
                    before = after
                    // 真手指每走一步都隔着一轮运行循环
                    await Task.yield()
                }
                XCTAssertEqual(chrome.lines, chrome.lines.sorted(by: >), "\(name)，\(shape.name)，\(way)停在第\(line)行")
                page.close()
            }
        }
    }

    /// 从大纲跳到远处，往上滚一点，按回车、打字、删字：插入点上面的正文一点不动。打字也会让上面没排过的段落重新估高，
    /// 文本视图自己会补，我们再补一遍就跳了。停在哪几行、插入点多高，是挨个试出来的：只有刚好挨着没排过的那一片才碰得到。
    func testTypingFarDownLeavesTheTextAboveAlone() async throws {
        for (line, drags, height) in [(422, 5, 185), (1105, 4, 185), (801, 4, 225), (515, 5, 185), (1382, 3, 185)] {
            let page = try await open(Self.long, .split), view = page.editor.textView
            page.editor.scrollToZeroBasedLine(line)
            try await settle()
            for _ in 0..<drags { page.drag(-40) }
            view.becomeFirstResponder()
            let point = CGPoint(x: view.textContainerInset.left + 80, y: view.contentOffset.y + CGFloat(height))
            let caret = try XCTUnwrap(view.closestPosition(to: point))
            view.selectedTextRange = view.textRange(from: caret, to: caret)
            try await settle()
            for (step, text) in ["\n", "字", "\n", "", "一句话，"].enumerated() {
                let before = page.picture(), top = view.caretRect(for: try XCTUnwrap(view.selectedTextRange).start).minY - view.contentOffset.y
                if text.isEmpty { view.deleteBackward() } else { view.insertText(text) }
                view.layoutIfNeeded()
                try await settle()
                let difference = page.picture().difference(from: before, rows: Int(top) - 30)
                XCTAssertLessThan(difference, 6, "停在第\(line)行，第\(step)下\(text.isEmpty ? "删字" : "输入「\(text)」")")
            }
            view.resignFirstResponder()
            page.close()
        }
    }

    /// 在长列表末尾写出第 100 项：前面九十九项都往右让一位，屏幕上方有的多折了一行，正在写的这一行在屏幕上不动。
    func testReachingAHundredItemsKeepsTheLineBeingWritten() async throws {
        let items = (1...99).map { "\($0). " + String(repeating: "一项里写几个字，", count: 1 + $0 * 7 % 5) + String(repeating: "满", count: $0 % 9) }.joined(separator: "\n")
        for shape in [Shape.portrait, .split] {
            let page = try await open(items + "\n\n" + Self.short, shape), view = page.editor.textView
            page.editor.scrollToZeroBasedLine(96)
            view.becomeFirstResponder()
            let end = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: items.utf16.count))
            view.selectedTextRange = view.textRange(from: end, to: end)
            view.insertText("\n1")
            try await settle()
            /// 光标离屏幕顶多高
            func height() throws -> CGFloat { view.caretRect(for: try XCTUnwrap(view.selectedTextRange).end).minY - view.contentOffset.y }
            let before = try height()
            for key in ["0", "0", ".", " ", "字"] {
                view.insertText(key)
                view.layoutIfNeeded()
                try await settle()
                XCTAssertEqual(try height(), before, accuracy: 1, "\(shape.name)，打了「\(key)」")
            }
            view.resignFirstResponder()
            page.close()
        }
    }

    /// 紧挨着屏幕上沿的那一段多了一个字（查找替换、写作工具）：看着的正文一点不动。
    func testAddingACharacterJustAboveLeavesTheScreenAlone() async throws {
        let page = try await open(Self.long, .split), view = page.editor.textView
        let paragraphs = Self.long.components(separatedBy: "\n")
        for from in [420, 600, 780, 960, 1140] {
            // 上面隔一个空行就是一段长的
            let line = try XCTUnwrap((from...).first { paragraphs[$0 - 1].isEmpty && paragraphs[$0 - 2].count > 100 })
            page.editor.scrollToZeroBasedLine(line)
            try await settle()
            let offset = paragraphs.prefix(line - 2).reduce(0) { $0 + $1.utf16.count + 1 } + 12
            let start = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: offset)), before = page.picture()
            view.replace(try XCTUnwrap(view.textRange(from: start, to: start)), withText: "字")
            view.layoutIfNeeded()
            try await settle()
            XCTAssertLessThan(page.picture().difference(from: before), 6, "停在第\(line)行")
        }
        page.close()
    }

    /// 接在编辑器后面的：顶栏收起的进度，报给预览的行号。
    private final class Chrome {
        var model = ScrollChromeModel(), lines: [Double] = []
    }

    /// 点哪一段，光标就落在哪一段。正文总是在上屏以前、宽度还是 0 的时候载入的，容器的尺寸不对时点哪里都落到第一段。
    func testTappingLandsInTheParagraphUnderTheFinger() async throws {
        for (shape, line) in [(Shape.portrait, 0.0), (.portrait, 300), (.padSidebar, 420)] {
            let page = try await open(Self.short, shape, topLine: line), view = page.editor.textView, layout = view.textLayoutManager!
            for y in stride(from: shape.top + 20, to: shape.height - shape.bottom, by: 90) {
                let point = CGPoint(x: view.textContainerInset.left + 60, y: view.contentOffset.y + y)
                let offset = view.offset(from: view.beginningOfDocument, to: try XCTUnwrap(view.closestPosition(to: point)))
                let location = try XCTUnwrap(layout.location(layout.documentRange.location, offsetBy: offset))
                let paragraph = try XCTUnwrap(layout.textLayoutFragment(for: location)).layoutFragmentFrame
                XCTAssertEqual(
                    min(max(point.y - view.textContainerInset.top, paragraph.minY), paragraph.maxY), point.y - view.textContainerInset.top, accuracy: 1,
                    "\(shape.name)，停在第\(line)行，点在离屏幕顶\(y)处，落到第\(offset)个字"
                )
            }
            page.close()
        }
    }

    /// 还没上屏、还没排过版的时候又存了一次：存的是等着恢复的那一行，不是第 0 行。旧版留下的点数换不成行号，原样留着。
    func testSavingBeforeItIsShownKeepsTheSavedPlace() async throws {
        let page = Page(in: window)
        page.editor.loadDocumentText(Self.short, restoreCaret: 0, restoreScrollY: 900, restoreTopLine: 321.5)
        XCTAssertEqual(page.editor.place, 321.5)
        page.editor.loadDocumentText(Self.short, restoreCaret: 0, restoreScrollY: 900)
        XCTAssertNil(page.editor.place)
        XCTAssertEqual(page.editor.currentScrollDistanceFromTop, 900)
        page.editor.loadDocumentText(Self.short, restoreCaret: 0, restoreScrollY: nil)
        XCTAssertEqual(page.editor.place, 0)
        page.editor.teardown()
    }

    /// 从搜索结果打开一篇以前看过的文稿：去搜到的那一行，不回上次看的地方；停得和开着的时候跳过去一样，不贴着顶栏。
    func testJumpingBeforeItIsShownWinsOverTheSavedPlace() async throws {
        let page = Page(in: window)
        page.editor.loadDocumentText(Self.short, restoreCaret: 0, restoreScrollY: 9000, restoreTopLine: 450)
        page.editor.scrollToZeroBasedLine(200)
        XCTAssertEqual(page.editor.place, 200)
        // 载入完到上屏隔着好几轮
        try await settle()
        page.show(.portrait)
        try await settle()
        let line = page.topLine
        XCTAssertEqual(line, 200, accuracy: 1)
        page.scroll(past: 300)
        page.editor.scrollToZeroBasedLine(200)
        try await settle()
        XCTAssertEqual(page.topLine, line, accuracy: 0.02)
        page.close()
    }

    /// 文稿最后一段很长、文末没有换行：停在这一段中间，再打开也在中间，不回到段首。
    func testPlaceInsideALongLastParagraphIsKept() async throws {
        let text = "开头。\n" + String(repeating: "很长的一段，没有换行。", count: 1500)
        let before = try await open(text, .portrait)
        before.scroll(past: 1.4)
        let line = try XCTUnwrap(before.editor.place)
        XCTAssertGreaterThan(line, 1.4)
        before.close()
        let after = try await open(text, .portrait, topLine: line)
        // 这一段有七百多行，差 0.002 是一行半
        XCTAssertEqual(after.topLine, line, accuracy: 0.002)
        after.close()
    }

    /// 切到别的标签页以后改了字号，藏着的编辑器还没重排：存下的还是离开时那一行，回来也停在那一行。
    func testHiddenEditorRemembersItsLine() async throws {
        let page = try await open(Self.long, .portrait)
        page.scroll(past: 800)
        let line = page.topLine
        page.hide()
        var preferences = EditorPreferences()
        preferences.fontSizeOffset = 5
        page.editor.updatePreferences(preferences)
        XCTAssertEqual(page.editor.place, line)
        page.show(.landscape)
        try await settle()
        XCTAssertEqual(page.topLine, line, accuracy: 1)
        page.close()
    }

    /// 切到别的标签页以后，原件在别处改过、另一个窗口在前面加了几行：存下的跟着挪，回来还是那一段，换了方向回来也是。
    func testHiddenEditorFollowsTheText() async throws {
        let added = String(repeating: "新加的一行。\n", count: 20)
        for shape in [Shape.portrait, .landscape] {
            for isReload in [true, false] {
                let how = "\(isReload ? "原件改过" : "另一个窗口改的")，回来时\(shape.name)"
                let page = try await open(Self.short, .portrait)
                page.scroll(past: 300)
                let line = page.topLine
                page.hide()
                if isReload { page.editor.reloadExternalText(added + Self.short) } else { page.editor.syncTextFromPeerWindow(added + Self.short) }
                XCTAssertEqual(try XCTUnwrap(page.editor.place), line + 20, accuracy: 0.01, how)
                page.show(shape)
                try await settle()
                XCTAssertEqual(page.topLine, line + 20, accuracy: 1, how)
                page.close()
            }
        }
    }

    // MARK: - 正文在别处改过

    /// 原件在别处改短了，记着的那一行已经没有：停在文末，不回文首。
    func testShortenedDocumentStopsAtTheEnd() async throws {
        let half = Self.short.components(separatedBy: "\n").prefix(300).joined(separator: "\n") + "\n"
        let reopened = try await open(half, .portrait, topLine: 500)
        XCTAssertTrue(reopened.showsTheEnd, "关着的时候改短的")
        reopened.close()
        let page = try await open(Self.short, .portrait)
        page.scroll(past: 500)
        page.editor.reloadExternalText(half)
        try await settle()
        XCTAssertTrue(page.showsTheEnd, "开着的时候改短的")
        page.close()
    }

    /// 停在最顶上，别处在文首加了标题、往空文稿里写进一整篇：还在最顶上，从加的那里看起。
    func testStayingAtTheTopWhenTextIsAddedInFront() async throws {
        for old in ["", Self.short] {
            for isReload in [true, false] {
                let page = try await open(old, .portrait), editor = page.editor, new = "# 新标题\n\n" + Self.short
                if isReload { editor.reloadExternalText(new) } else { editor.syncTextFromPeerWindow(new) }
                try await settle()
                XCTAssertEqual(editor.textView.contentOffset.y, -Shape.portrait.top, accuracy: 0.5, "原来\(old.isEmpty ? "是空的" : "有字")，\(isReload ? "原件改过" : "另一个窗口改的")")
                page.close()
            }
        }
    }

    /// 原件在别处改过、自动换成新的：看着的还是那一段，光标也还在那个字前面。
    func testReloadingKeepsTheParagraphOnScreen() async throws {
        let page = try await open(Self.long, .portrait), editor = page.editor
        page.scroll(past: 800)
        let line = page.topLine, old = Self.long as NSString, caret = old.length / 2
        editor.textView.primarySelectedRange = NSRange(location: caret, length: 0)

        editor.reloadExternalText(Self.long + "\n文末新加的一段。\n")
        try await settle()
        XCTAssertEqual(page.topLine, line, accuracy: 0.5, "改在后面")
        XCTAssertEqual(editor.currentSelection.location, caret)

        editor.reloadExternalText(Self.long)
        let added = String(repeating: "新加的一行。\n", count: 20)
        editor.reloadExternalText(added + Self.long)
        try await settle()
        XCTAssertEqual(page.topLine, line + 20, accuracy: 0.5, "前面多了20行")
        XCTAssertEqual(editor.currentSelection.location, caret + (added as NSString).length)

        // 首尾都改过，看着的在中间
        let opening = "又在开头加了一行。\n"
        editor.reloadExternalText(opening + added + Self.long + "\n文末又加一段。\n")
        try await settle()
        XCTAssertEqual(page.topLine, line + 21, accuracy: 0.5, "首尾都改过")
        XCTAssertEqual(editor.currentSelection.location, caret + ((opening + added) as NSString).length)
        page.close()
    }

    /// 同一篇在另一个窗口里，前面增删了几行：这个窗口看着的那一段不动。
    func testEditingAboveInAnotherWindowKeepsTheParagraphOnScreen() async throws {
        let page = try await open(Self.short, .portrait), editor = page.editor
        page.scroll(past: 300)
        let line = page.topLine, offset = editor.textView.contentOffset.y
        editor.syncTextFromPeerWindow(Self.short + "文末")
        XCTAssertEqual(editor.textView.contentOffset.y, offset, "改在后面，一点都不动")
        editor.syncTextFromPeerWindow("新一\n新二\n新三\n" + Self.short + "文末")
        try await settle()
        XCTAssertEqual(page.topLine, line + 3, accuracy: 0.5)
        editor.syncTextFromPeerWindow(Self.short + "文末")
        try await settle()
        XCTAssertEqual(page.topLine, line, accuracy: 0.5)
        page.close()
    }
}
