// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import SwiftUI
import UIKit
import XCTest
@testable import MDMdE

/// 手指按着、正在拖的手势。状态从外面改不了，换成这个类来装。
final class HeldPan: UIPanGestureRecognizer {
    override var state: UIGestureRecognizer.State {
        get { .began }
        set {}
    }

    @MainActor static func press(_ pan: UIPanGestureRecognizer, _ coordinator: PageSwipeInstaller.Coordinator) {
        object_setClass(pan, HeldPan.self)
        coordinator.perform(Selector(("handlePan:")), with: pan)
    }
}

/// 整个外壳挂进真窗口，按手势识别以后走的那一套滑起来。`PageSwipeTests`、`PagePictureTests` 共用。真的用手指滑由界面用例看。
@MainActor
class SwipeTestCase: XCTestCase {
    enum Layout: String, CaseIterable {
        case phone = "手机竖屏", landscape = "手机横屏", wide = "iPad 横屏"

        /// 横屏差 1pt：正好等于屏幕转 90 度的窗口会被系统改回去（docs/pitfalls/layout-and-sizing.md）
        var size: CGSize {
            switch self {
            case .phone: CGSize(width: 402, height: 874)
            case .landscape: CGSize(width: 873, height: 402)
            case .wide: CGSize(width: 1194, height: 834)
            }
        }
    }

    struct App {
        let win: WindowModel
        let window: UIWindow
        let docs: [String]

        /// 手势识别以后调的那几个。界面一更新就换一份，每次现取
        @MainActor var hand: PageSwipeInstaller { SwipeTestCase.contentSwipe(in: window)!.coordinator.parent }
        @MainActor var swipe: PageSwipe { win.screen.swipe }

        /// 一条用例里要开好几个窗口时，用完就关，不把机器拖慢
        @MainActor func close() {
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    private static var hasOpenedAWindow = false

    /// 整个外壳挂进真窗口，先后打开几篇，停在最后一篇上。`texts` 是各篇写什么，`displays` 是各篇怎么显示。
    func openInAWindow(
        _ layout: Layout, inNewTab: Bool = false, texts: [String?] = [nil, nil], displays: [DocDisplay] = [.edit, .edit]
    ) async throws -> App {
        // 进程里头一个显示文稿的测试窗口用不得，先开一个扔掉（docs/pitfalls/tabs-and-overview.md）
        if !Self.hasOpenedAWindow {
            Self.hasOpenedAWindow = true
            try await openInAWindow(layout, texts: ["热身"], displays: [.edit]).close()
        }
        let (win, docs) = try await openDocuments(count: texts.count, inNewTab: inNewTab)
        for (doc, text) in zip(docs, texts) {
            if let text { win.documentSession(for: doc)?.applyExternalBatchReplacement(text) }
        }
        for (doc, display) in zip(docs, displays) where display != .edit { setDisplay(display, of: doc, in: win) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        win.windowScene = scene
        let window = UIWindow(windowScene: scene), root = UIHostingController(rootView: WorkspaceShell().environment(win))
        window.rootViewController = root
        resize(window, to: layout)
        win.isSceneActive = true
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }
        // 刚挂上去时排的那几张拍照先过去
        try await waitUntil("开窗", timeout: 15) { win.isCurrentPageFinished && win.tabSnapshots[win.selectedID] != nil }
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(win.currentDocument, docs.last)
        return App(win: win, window: window, docs: docs)
    }

    func resize(_ window: UIWindow, to layout: Layout) {
        window.frame = CGRect(origin: .zero, size: layout.size)
        window.rootViewController?.traitOverrides.horizontalSizeClass = layout == .wide ? .regular : .compact
        window.rootViewController?.traitOverrides.verticalSizeClass = layout == .landscape ? .compact : .regular
    }

    /// 改历史里这一篇的显示方式。当前页的要到它那里去改。
    private func setDisplay(_ display: DocDisplay, of doc: String, in win: WindowModel) {
        for (index, tab) in win.tabs.enumerated() {
            var history = tab.history
            history.rewrite { $0.page == .document(doc) ? TabHistoryEntry(page: $0.page, display: display) : $0 }
            win.tabs[index].history = history
        }
    }

    func drag(_ hand: PageSwipeInstaller, to end: CGFloat) async throws {
        for step in 1...10 {
            hand.onChanged(end * CGFloat(step) / 10)
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    /// 从头滑到尾，等它收尾。往右是返回。
    func swipe(_ app: App, back: Bool = true) async throws {
        try await letGo(app, back: back)
        try await waitUntil { !app.swipe.isActive }
    }

    /// 滑过去、放手，不等它。
    func letGo(_ app: App, back: Bool = true) async throws {
        let sign: CGFloat = back ? 1 : -1
        app.hand.onBegan(back ? .content : .rightEdge)
        try await drag(app.hand, to: 250 * sign)
        app.hand.onEnded(900 * sign, 0)
    }

    func contentSwipe(in view: UIView) -> (coordinator: PageSwipeInstaller.Coordinator, pan: UIPanGestureRecognizer)? {
        Self.contentSwipe(in: view)
    }

    /// 内容区的那个手势，和管它的那一位。
    static func contentSwipe(in view: UIView) -> (coordinator: PageSwipeInstaller.Coordinator, pan: UIPanGestureRecognizer)? {
        for case let pan as UIPanGestureRecognizer in view.gestureRecognizers ?? [] where !(pan is UIScreenEdgePanGestureRecognizer) {
            if let coordinator = pan.delegate as? PageSwipeInstaller.Coordinator { return (coordinator, pan) }
        }
        for subview in view.subviews {
            if let found = contentSwipe(in: subview) { return found }
        }
        return nil
    }

    /// 手指按在内容区上开始拖：手势自己也记着，拆掉它时会当成打断。
    func touchDown(in app: App) throws {
        let (coordinator, pan) = try XCTUnwrap(contentSwipe(in: app.window))
        HeldPan.press(pan, coordinator)
    }

    func first<View: UIView>(_ type: View.Type, in view: UIView) -> View? {
        if let found = view as? View { return found }
        for subview in view.subviews {
            if let found = first(type, in: subview) { return found }
        }
        return nil
    }

    /// 先后打开两篇，停在后一篇。默认在同一个标签页里，`inNewTab` 时第二篇是从第一篇里开出来的标签页。
    func openTwoDocuments(inNewTab: Bool = false) async throws -> (WindowModel, [String]) {
        try await openDocuments(count: 2, inNewTab: inNewTab)
    }

    private func openDocuments(count: Int, inNewTab: Bool) async throws -> (WindowModel, [String]) {
        let suite = "mdmde.pageSwipe.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: root.appending(path: "Documents", directoryHint: .isDirectory))
        let win = WindowModel(shared: SharedAppStore(store: store, defaults: defaults), isPrimaryWindow: false)
        var docs: [String] = []
        for name in ["甲", "乙", "丙", "丁"].prefix(count) {
            docs.append(try await store.createDocument(in: WorkspaceStore.defaultWorkspaceName, named: name))
        }
        for (index, doc) in docs.enumerated() {
            win.openFile(doc, inNewTab: inNewTab && index > 0)
            try await waitUntil { win.documentSession(for: doc)?.isLoaded == true }
        }
        return (win, docs)
    }

    @nonobjc func waitUntil(_ what: String = "", timeout: TimeInterval = 5, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("等待超时 \(what)", line: line); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
