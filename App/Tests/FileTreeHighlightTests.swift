// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import SwiftUI
import UIKit
import XCTest
@testable import MDMdE

/// 修复重构计划 2B（Q1）：外接键盘在文件列表里按上下方向键只移动高亮，按回车才打开。
///
/// 方向键本身没法在测试里按：iPad 模拟器上的 UI 测试把键盘焦点移不进边栏（第一下 Tab 就进了编辑区，
/// Shift、Control、Option 加 Tab 和 Esc 都不行）；托管列表后手动调集合视图的 `didSelectItemAt`，SwiftUI 的选中绑定不跟，
/// 用 `UIFocusSystem.requestFocusUpdate(to:)` 在 iPad 上把焦点移到某一行，选中也不跟过去（iOS 27.3 模拟器）。
/// 这里测方向键要用到的两头：列表的选中由高亮驱动（方向键改选中就是改高亮），回车的动作打开高亮的那一篇。
/// 按键本身在真机清单里。
@MainActor
final class FileTreeHighlightTests: XCTestCase {

    func testListSelectionFollowsHighlightAndReturnOpensIt() async throws {
        let model = try makeWindow()
        let docA = try await model.store.createDocument(at: .appDocumentsRoot, named: "a")
        let docB = try await model.store.createDocument(at: .appDocumentsRoot, named: "b")
        model.openFile(docA)
        let window = try host(model)
        defer { window.isHidden = true }
        let collection = try await waitForList(in: window)
        try await waitUntil { model.fileTreeHighlight == docA }
        let rowA = try XCTUnwrap(collection.indexPathsForSelectedItems?.first, "当前文稿那一行是选中的")

        // 方向键往下：选中（高亮）移到 b，不打开、不开新标签页
        model.fileTreeHighlight = docB
        try await waitUntil { collection.indexPathsForSelectedItems?.first.map { $0 != rowA } == true }
        XCTAssertEqual(model.currentDocument, docA, "移动高亮不打开文稿")
        XCTAssertEqual(model.tabs.count, 1)

        // 回车：打开高亮的那一篇
        XCTAssertTrue(model.openFileTreeHighlight())
        XCTAssertEqual(model.currentDocument, docB)

        // 当前文稿变了，高亮回到当前文稿
        model.openFile(docA)
        try await waitUntil { model.fileTreeHighlight == docA }
        try await waitUntil { collection.indexPathsForSelectedItems?.first == rowA }

        // 没有高亮、高亮的不是文件：回车什么都不做
        model.fileTreeHighlight = nil
        XCTAssertFalse(model.openFileTreeHighlight())
        model.fileTreeHighlight = WorkspaceStore.defaultWorkspaceName
        XCTAssertFalse(model.openFileTreeHighlight())
        XCTAssertEqual(model.currentDocument, docA)
    }

    // MARK: - 工具

    private func makeWindow() throws -> WindowModel {
        let suite = "mdmde.fileTreeHighlight.\(UUID().uuidString)"
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let store = WorkspaceStore(defaults: defaults, documentsDirectoryURL: root.appending(path: "Documents", directoryHint: .isDirectory))
        return WindowModel(shared: SharedAppStore(store: store, defaults: defaults), isPrimaryWindow: false)
    }

    private func host(_ model: WindowModel) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: NavigationStack { FileTreePanel(isSheet: false) }.environment(model)
        )
        window.makeKeyAndVisible()
        return window
    }

    private func waitForList(in window: UIWindow) async throws -> UICollectionView {
        var found: UICollectionView?
        try await waitUntil {
            window.layoutIfNeeded()
            found = Self.collectionView(in: window)
            return found.map { $0.numberOfSections > 0 && $0.numberOfItems(inSection: 0) > 0 } ?? false
        }
        return try XCTUnwrap(found)
    }

    private static func collectionView(in view: UIView) -> UICollectionView? {
        if let collection = view as? UICollectionView { return collection }
        for sub in view.subviews {
            if let collection = collectionView(in: sub) { return collection }
        }
        return nil
    }

    private func waitUntil(
        timeout: TimeInterval = 5,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("等待超时", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
