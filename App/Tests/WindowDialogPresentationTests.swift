// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import QuickLook
import SwiftUI
import UIKit
import XCTest
@testable import MDMdE

/// 弹窗真的画出来：把整个外壳挂进一个真窗口，看系统弹出来的是哪一个。只看队列看不出系统有没有把后一个悄悄丢掉。
@MainActor
final class WindowDialogPresentationTests: XCTestCase {
    private var app: SharedAppStore!
    private var model: WindowModel!
    private var window: UIWindow!
    private var root: URL!

    // MARK: - 用例

    /// 显示着的自动撤下，后面排着的都出得来。撤下的时机从刚交给界面、系统还没动手，到完全停稳。
    func testNextOneAppearsWhereverTheFirstIsWithdrawn() async throws {
        try await launch()
        for (round, delay) in [0, 1, 2, 2, 2, 3, 3, 5, 10, 40, 90, 160, 240, 330, 450, 700].enumerated() {
            let first = ask("先问\(round)"), next = ask("后问\(round)")
            try await Task.sleep(for: .milliseconds(delay))
            model.cancelDialog(first)
            try await expect("后问\(round)", "第\(round)轮，\(delay)毫秒撤下")
            model.cancelDialog(next)
        }
        try await expectNothing()
    }

    /// 几种弹窗接连出来，一个都不丢，次序不乱。
    func testDifferentKindsFollowEachOther() async throws {
        try await launch()
        let legacy = try await openLegacyDocument()
        let first = ask("甲"), look = WindowDialog.quickLook(QuickLookRequest(url: image))
        model.ask(look)
        let second = ask("乙"), convert = PendingDocumentAction(path: legacy.logicalPath, sessionID: legacy.id, revision: legacy.mutationRevision)
        model.ask(.utf8Convert(convert))
        let picker = WindowDialog.fileImporter(.externalFolder(reauthWorkspaceID: nil))
        model.ask(picker)
        let last = ask("丙")

        try await expect("甲")
        model.cancelDialog(first)
        try await expect(QLPreviewController.self)
        model.cancelDialog(look.id)
        try await expect("乙")
        model.cancelDialog(second)
        try await expect("转为UTF-8并编辑？")
        model.cancelDialog(convert.id)
        try await expect(UIDocumentPickerViewController.self)
        model.cancelDialog(picker.id)
        try await expect("丙")
        model.cancelDialog(last)
        try await expectNothing()
    }

    /// 观察项P1-13：正在看快速查看、选文件的时候，后台出错不关掉它们，出在横幅上；这个窗口里别的操作没做成，排在后面。
    func testBackgroundErrorsLeaveQuickLookAndPickersOpen() async throws {
        try await launch()
        for (dialog, type) in [
            (WindowDialog.quickLook(QuickLookRequest(url: image)), QLPreviewController.self as UIViewController.Type),
            (.fileImporter(.externalFolder(reauthWorkspaceID: nil)), UIDocumentPickerViewController.self),
        ] {
            model.ask(dialog)
            let shown = try await expect(type)
            app.report(DocumentSession.SaveFailure(path: "笔记/甲.md", sessionID: UUID(), message: "无法保存“甲.md”。"))
            app.report(SessionBackups.Issue.writeFailed)
            let failed = ask("移动失败")
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertTrue(top === shown, "还是原来那一个，没有关掉重开")
            XCTAssertEqual(app.currentNotice?.notice.title, "无法备份更改")
            XCTAssertEqual(app.currentNotice?.isSeen, false, "还盖着，不算看过")
            model.cancelDialog(dialog.id)
            try await expect("移动失败")
            model.cancelDialog(failed)
            try await expectNothing()
            try await waitUntil("横幅露出来了") { self.app.currentNotice?.isSeen == true }
            app.backupRecovered(from: .writeFailed)
        }
    }

    /// 总览开着的时候来的弹窗，等它收掉再出；有弹窗的时候开不了总览。
    func testDialogsWaitForTheOverview() async throws {
        try await launch()
        for delay in [0, 60, 300] {
            model.openTabOverview()
            try await waitUntil("总览") { self.chain.count > self.restingCount }
            let id = ask("总览里出的错")
            try await Task.sleep(for: .milliseconds(delay))
            XCTAssertNil(top)
            model.finishClosingOverview()
            try await expect("总览里出的错")
            model.openTabOverview()
            XCTAssertFalse(model.showsOverview, "弹窗还没答，总览不开")
            model.cancelDialog(id)
            try await expectNothing()
        }
    }

    /// 弹窗开着、还没真的弹出来的时候转屏，常驻面板收走又回来：弹窗不受影响，已经弹出来的还是原来那一个；面板也照样回来。
    func testTurningDoesNotDisturbDialogs() async throws {
        try await launch()
        for (dialog, type) in [
            (WindowDialog.error(PendingErrorAlert(title: "出错", message: "说明")), UIAlertController.self as UIViewController.Type),
            (.quickLook(QuickLookRequest(url: image)), QLPreviewController.self),
            (.fileImporter(.externalFolder(reauthWorkspaceID: nil)), UIDocumentPickerViewController.self),
        ] {
            for delay in [0, 20, 60, 150, 700] {
                model.ask(dialog)
                try await Task.sleep(for: .milliseconds(delay))
                let before = top
                setWidth(regular: true)
                try await Task.sleep(for: .milliseconds(delay))
                setWidth(regular: false)
                let after = try await expect(type, "\(delay)毫秒")
                if let before { XCTAssertTrue(before === after, "还是原来那一个，没有重新弹") }
                model.cancelDialog(dialog.id)
                try await expectNothing("\(type) \(delay)毫秒")
            }
        }
    }

    /// 弹窗、撤下、总览、设置、转屏随机交错。每一段都放开以后，剩下的一个个都出得来，窗口回到能操作的样子。
    /// 重放一段：TEST_RUNNER_MDMDE_DIALOG_UI_SEED=种子；多跑几段：TEST_RUNNER_MDMDE_DIALOG_UI_SEQUENCES=n，从给的种子（默认1）往后。
    func testRandomPresentations() async throws {
        try await launch()
        let environment = ProcessInfo.processInfo.environment
        let first = UInt64(environment["MDMDE_DIALOG_UI_SEED"] ?? "")
        let count = UInt64(environment["MDMDE_DIALOG_UI_SEQUENCES"] ?? "") ?? (first == nil ? 12 : 1)
        for seed in (first ?? 1)..<((first ?? 1) + count) {
            var random = SplitMix(state: seed)
            var steps: [String] = []
            for _ in 0..<Int.random(in: 3...8, using: &random) {
                switch Int.random(in: 0..<12, using: &random) {
                case 0...3:
                    steps.append("弹")
                    _ = ask("随机\(UUID().uuidString.prefix(4))")
                case 4:
                    steps.append("快速查看")
                    model.ask(.quickLook(QuickLookRequest(url: image)))
                case 5...7:
                    guard let dialog = model.dialogs.all.randomElement(using: &random) else { continue }
                    steps.append("撤第\((model.dialogs.all.firstIndex { $0.id == dialog.id } ?? 0) + 1)个")
                    model.cancelDialog(dialog.id)
                case 8:
                    steps.append(model.showsOverview ? "收总览" : "开总览")
                    if model.showsOverview { try await closeOverview() } else { model.openTabOverview() }
                case 9:
                    let isOpen = model.activeSheet != nil || model.pendingActiveSheet != nil
                    steps.append(isOpen ? "收设置" : "开设置")
                    if isOpen { closeSheet() } else { model.presentSettings() }
                case 10:
                    let regular = Bool.random(using: &random)
                    steps.append(regular ? "变宽" : "变窄")
                    setWidth(regular: regular)
                default: break
                }
                let pause = [0, 0, 3, 20, 80, 200, 450].randomElement(using: &random) ?? 0
                steps.append("\(pause)")
                if pause > 0 { try await Task.sleep(for: .milliseconds(pause)) }
            }
            try await closeOverview()
            closeSheet()
            let note = "种子\(seed)：\(steps.joined(separator: " "))"
            while let next = model.dialogs.all.first {
                if case .error(let alert) = next { try await expect(alert.title, note) } else { try await expect(QLPreviewController.self, note) }
                model.cancelDialog(next.id)
            }
            setWidth(regular: false)
            try await expectNothing(note)
        }
    }

    /// App 里开合动画做完才收，那时总览一定已经弹出来了。
    private func closeOverview() async throws {
        guard model.showsOverview else { return }
        try await waitUntil("总览没弹出来：\(situation)") { self.chain.count > self.restingCount && self.isMainSettled }
        model.finishClosingOverview()
    }

    /// 还等着面板收走的也算：文件被删掉、iCloud不可用时，App也是两处一起清。
    private func closeSheet() {
        model.pendingActiveSheet = nil
        model.activeSheet = nil
    }

    /// 设置开着、正要弹出来、正要收起来的时候都能问，设置不受影响。
    func testDialogsAppearOverSheets() async throws {
        try await launch()
        let panel = chain.last
        model.presentSettings()
        let early = ask("设置还没出来")
        try await expect("设置还没出来")
        model.cancelDialog(early)
        try await waitUntil("设置") { self.chain.count == 2 && self.chain.last !== panel && self.isMainSettled }
        let settings = chain.last
        let first = ask("设置里出的错"), next = ask("后面一个")
        try await expect("设置里出的错")
        model.cancelDialog(first)
        try await expect("后面一个")
        XCTAssertTrue(chain.last === settings)
        // 「打开文稿」：答了提示框，设置跟着收起，后来的照样出得来
        model.cancelDialog(next)
        model.activeSheet = nil
        let last = ask("设置收了以后")
        try await expect("设置收了以后")
        model.cancelDialog(last)
        try await expectNothing()
    }

    /// 弹窗轮到的时候，它问的文件已经在外面换成了另一个，没有任何通知：不出了，直接下一个。
    func testStaleQuestionIsSkippedWhenItsTurnComes() async throws {
        try await launch()
        let path = "笔记/甲.md", url = try XCTUnwrap(app.store.url(for: path))
        let first = ask("先问")
        model.requestDelete([path])
        let last = ask("后问")
        try await expect("先问")
        try Data("换成了另一篇\n".utf8).write(to: url, options: .atomic)
        model.cancelDialog(first)
        try await expect("后问", "问的那一篇已经不是原来那篇")
        model.cancelDialog(last)
        // 没变的照常问
        model.requestDelete([path])
        try await expect("删除“甲.md”？")
        model.dismissFirstDialog()
        try await expectNothing()
    }

    // MARK: - 工具

    private var image: URL { root.appending(path: "图.png") }

    private func launch() async throws {
        let suite = "mdmde.dialogs.\(UUID().uuidString)"
        root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        let folder = root.appending(path: "Documents/笔记", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("# 甲\n".utf8).write(to: folder.appending(path: "甲.md"))
        try XCTUnwrap("中文内容，转码前只读。\n".data(using: Self.gb18030)).write(to: folder.appending(path: "旧编码.md"))
        try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 60, height: 60)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 60, height: 60)) })
            .write(to: image)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        app = SharedAppStore(
            store: WorkspaceStore(defaults: defaults, documentsDirectoryURL: root.appending(path: "Documents", directoryHint: .isDirectory)),
            defaults: defaults
        )
        model = WindowModel(shared: app, isPrimaryWindow: false)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        model.windowScene = scene
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: WorkspaceShell().environment(model!))
        model.isSceneActive = true
        setWidth(regular: false)
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor [window, model, root] in
            _ = model?.dialogs.withdraw { _ in true }
            window?.rootViewController?.dismiss(animated: false)
            window?.isHidden = true
            window?.rootViewController = nil
            if let root { try? FileManager.default.removeItem(at: root) }
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        try await waitUntil("常驻面板") { self.chain.count == self.restingCount && self.isMainSettled }
    }

    /// 窄屏用常驻面板，宽屏用边栏。
    private func setWidth(regular: Bool) {
        window.rootViewController?.traitOverrides.horizontalSizeClass = regular ? .regular : .compact
    }

    private func openLegacyDocument() async throws -> DocumentSession {
        model.openFile("笔记/旧编码.md")
        let session = try XCTUnwrap(model.documentSession(for: "笔记/旧编码.md"))
        try await waitUntil("打开旧编码") { session.isLoaded }
        XCTAssertTrue(session.requiresUTF8Conversion)
        return session
    }

    private func ask(_ title: String) -> UUID {
        let alert = PendingErrorAlert(title: title, message: "说明")
        model.ask(.error(alert))
        return alert.id
    }

    /// 主窗口里一层层弹着的：常驻面板、设置、总览。
    private var chain: [UIViewController] {
        var all = [window.rootViewController].compactMap(\.self)
        while let next = all.last?.presentedViewController { all.append(next) }
        return all
    }

    private var isMainSettled: Bool { chain.last.map { !$0.isBeingPresented && !$0.isBeingDismissed } == true }
    /// 没有别的东西的时候有几层：窄屏多一块常驻面板。
    private var restingCount: Int { model.usesSidebarLayout ? 1 : 2 }

    /// 弹窗各在自己的窗口里。
    private var dialogWindows: [DialogWindow] {
        (window.windowScene?.windows ?? []).compactMap { $0 as? DialogWindow }.filter { !$0.isHidden }
    }

    private var top: UIViewController? { dialogWindows.last?.rootViewController?.presentedViewController }

    @discardableResult
    private func expect(_ title: String, _ note: String = "", line: UInt = #line) async throws -> UIViewController {
        try await expect(line: line, "\(title) \(note)") { ($0 as? UIAlertController)?.title == title || $0.title == title }
    }

    @discardableResult
    private func expect(_ type: UIViewController.Type, _ note: String = "", line: UInt = #line) async throws -> UIViewController {
        try await expect(line: line, "\(type) \(note)") { controller in controller.isKind(of: type) || controller.children.contains { $0.isKind(of: type) } }
    }

    private func expect(line: UInt, _ note: String, _ isExpected: (UIViewController) -> Bool) async throws -> UIViewController {
        try await waitUntil("没出来：\(note)，\(situation)", line: line) {
            guard self.dialogWindows.count == 1, let top = self.top, !top.isBeingPresented, !top.isBeingDismissed else { return false }
            return isExpected(top)
        }
        return try XCTUnwrap(top)
    }

    private func expectNothing(_ note: String = "", line: UInt = #line) async throws {
        try await waitUntil("没有都收起来 \(note)，\(situation)", line: line) {
            self.model.dialogs.isAtRest && self.dialogWindows.isEmpty && self.window.isKeyWindow
                && self.chain.count == self.restingCount && self.isMainSettled
        }
    }

    /// 卡住的时候看是谁在等谁。
    private var situation: String {
        "弹着\(dialogWindows.map { $0.rootViewController?.presentedViewController.map { "\(type(of: $0))“\($0.title ?? "")”" } ?? "空" })，"
            + "主窗口\(chain.map { "\(type(of: $0))".prefix(24) })\(window.isKeyWindow ? "" : "没拿回键盘")，"
            + "表单\(model.activeSheet.map { "\($0)" } ?? "没有")、等着的\(model.pendingActiveSheet.map { "\($0)" } ?? "没有")，"
            + "面板\(model.isPersistentSheetMounted ? "在" : "不在")，队列\(model.dialogs.all.count)个\(model.dialogs.isAtRest ? "" : "没收完")"
    }

    private func waitUntil(_ message: @autoclosure () -> String, line: UInt = #line, _ condition: () -> Bool) async throws {
        // 选择器、快速查看头一次弹出来，模拟器上要好几秒
        let deadline = Date().addingTimeInterval(12)
        while !condition() {
            guard Date() < deadline else {
                XCTFail(message(), line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static let gb18030 = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
    )
}
