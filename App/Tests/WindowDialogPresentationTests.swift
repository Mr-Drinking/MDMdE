// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import QuickLook
import SwiftUI
import UIKit
import WebKit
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

    /// 打字时键盘上面放不下（手机横屏只剩一两行正文）：横幅不出来，用轻提示说一声，收起键盘再出，那时才算看过。放得下就照常出。
    func testNoticesWaitWhileThereIsNoRoomToType() async throws {
        try await launch()
        _ = try await openPlainDocument()
        func showKeyboard(leaving visible: CGFloat) async throws {
            postKeyboard(height: window.bounds.height - window.safeAreaInsets.top - 56 - visible)
            try await Task.sleep(for: .milliseconds(300))
        }
        model.toastMessage = nil
        try await showKeyboard(leaving: 300)
        app.report(SessionBackups.Issue.writeFailed)
        try await waitUntil("放得下，横幅照常出") { self.app.currentNotice?.isSeen == true }
        XCTAssertNil(model.toastMessage)
        app.backupRecovered(from: .writeFailed)

        try await showKeyboard(leaving: 120)
        // 正好不在前台，轻提示没人看得见：回到前台再说
        model.isSceneActive = false
        app.report(SessionBackups.Issue.writeFailed)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(model.toastMessage)
        model.isSceneActive = true
        try await waitUntil("轻提示") { self.model.toastMessage == "无法备份更改" }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(app.currentNotice?.isSeen, false)
        hideKeyboard()
        try await waitUntil("横幅出来") { self.app.currentNotice?.isSeen == true }
        app.backupRecovered(from: .writeFailed)
    }

    /// 横幅占的地方算进正文顶上的留白，收起就还回去。文件面板拉到全高、整页都盖住时，换到面板里，也算露出来了。
    func testBannersMakeRoomAndFollowTheFullHeightPanel() async throws {
        try await launch()
        let session = try await openPlainDocument()
        let editor = session.editorController(for: model.windowID, preferences: model.editorPreferences).textView
        try await waitUntil("编辑器排好") { editor.contentInset.top > 50 }
        let before = editor.contentInset.top
        app.report(SessionBackups.Issue.writeFailed)
        try await waitUntil("让出地方") { editor.contentInset.top > before + 50 }
        app.backupRecovered(from: .writeFailed)
        try await waitUntil("还回去") { abs(editor.contentInset.top - before) < 1 }
        model.fileTreeDetent = .large
        app.report(SessionBackups.Issue.writeFailed)
        try await waitUntil("在面板里露出来") { self.app.currentNotice?.isSeen == true }
        app.backupRecovered(from: .writeFailed)
        model.fileTreeDetent = WindowModel.collapsedFileSheetDetent

        // 不在前台、快速打开盖着的时候不算看过
        for (hide, show) in [
            ({ self.model.handleSceneWillResignInactive() }, { self.model.handleSceneDidBecomeActive() }),
            ({ self.model.isAddressEditing = true }, { self.model.isAddressEditing = false }),
        ] {
            hide()
            app.report(SessionBackups.Issue.writeFailed)
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(app.currentNotice?.isSeen, false)
            show()
            try await waitUntil("露出来") { self.app.currentNotice?.isSeen == true }
            app.backupRecovered(from: .writeFailed)
        }
    }

    /// 横幅那一层铺在整个页面上，只有卡片本身接点按：没有横幅时、横幅下面，正文照样点得到。
    func testThePageStaysTappableUnderTheBannerLayer() async throws {
        try await launch()
        let session = try await openPlainDocument()
        let editor = session.editorController(for: model.windowID, preferences: model.editorPreferences).textView
        try await waitUntil("编辑器排好") { editor.window != nil && editor.contentInset.top > 50 }
        try await Task.sleep(for: .milliseconds(500))
        func isText(_ y: CGFloat) -> Bool { window.hitTest(CGPoint(x: window.bounds.midX, y: y), with: nil)?.isDescendant(of: editor) == true }
        let top = editor.contentInset.top
        XCTAssertTrue(isText(top + 20) && isText(window.bounds.midY))
        app.report(SessionBackups.Issue.writeFailed)
        try await waitUntil("让出地方") { editor.contentInset.top > top + 50 }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(isText(top + 20), "点到的是横幅")
        XCTAssertTrue(isText(window.bounds.midY))
        app.backupRecovered(from: .writeFailed)
    }

    /// 键盘盖住收着的文件面板时，留给内容的地方比底栏还矮。内容照样从面板上沿排起，不能被底栏撑得顶出去：
    /// 面板的高度就是在这一块上量的，底栏离底边多远又看量到的高度。撑得动它，就量一次改一次，偶尔停不下来，整个App卡死。
    func testTheControlBarCannotStretchThePanel() async throws {
        try await launch()
        let panel = try XCTUnwrap(chain.last)
        func probe(in view: UIView) -> UIView? {
            view is ContainerCornerRadiusReader.ProbeView ? view : view.subviews.lazy.compactMap(probe).first
        }
        let content = try XCTUnwrap(probe(in: panel.view))
        // 不真弹键盘，直接加安全区：没盖住，盖住一截，整块盖住
        for covered in [0, 30, 60, 250] as [CGFloat] {
            panel.additionalSafeAreaInsets.bottom = covered
            panel.view.layoutIfNeeded()
            XCTAssertEqual(content.convert(content.bounds, to: panel.view).minY, 0, accuracy: 0.5, "盖住\(covered)点")
        }
    }

    /// 弹窗、关页前存盘（多半接着就要问）的时候，文件面板保持原样：拉起来的，弹窗自己的键盘出来也不收走；存盘时收了键盘，面板不弹上来。
    /// 只有收着的底栏和打字时一样让给弹窗的键盘，键盘一收起就回来，不用等弹窗答完。
    func testThePanelStaysPutUnderADialog() async throws {
        try await launch()
        let session = try await openPlainDocument()
        for detent in [PresentationDetent.medium, WindowModel.collapsedFileSheetDetent] {
            model.fileTreeDetent = detent
            let id = ask("还没答")
            try await expect("还没答")
            postKeyboard(height: 300)
            if detent == .medium {
                try await Task.sleep(for: .milliseconds(600))
                XCTAssertEqual(chain.count, restingCount, "拉起来的面板还在")
            } else {
                try await waitUntil("收着的底栏让给键盘") { self.chain.count == self.restingCount - 1 }
            }
            hideKeyboard()
            try await waitUntil("面板在，\(situation)") { self.chain.count == self.restingCount && self.isMainSettled }
            try await expect("还没答", "弹窗没有跟着没")
            model.cancelDialog(id)
            try await expectNothing()
        }

        session.applyExternalBatchReplacement("还没存\n")
        let release = try await holdReading(session)
        defer { release.signal() }
        postKeyboard(height: 300)
        try await waitUntil("打字时面板收走") { self.chain.count == 1 }
        model.closeTab(model.selectedID)
        XCTAssertTrue(model.isSavingBeforeClose)
        hideKeyboard()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(chain.count, 1, "面板没有弹上来")
        release.signal()
        try await waitUntil("关掉") { !self.model.isSavingBeforeClose && self.model.currentDocument == nil }
        try await expectNothing("面板回来")
    }

    /// 起始页滚到中间时横幅出来、收起，内容不跳；停在最顶的跟着让位。
    func testStartPageOnlyMovesWhenItIsAtTheTop() async throws {
        try await launch()
        for index in 0..<14 { model.toggleFavorite(try await app.store.createDocument(in: "笔记", named: "收藏\(index)")) }
        window.frame.size.height = 460
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        let page = try XCTUnwrap(window.rootViewController?.view)
        try await waitUntil("起始页排好") { all(page).contains { ($0 as? UIScrollView)?.contentSize.height ?? 0 > 700 } }
        try await Task.sleep(for: .milliseconds(400))
        let scroll = try XCTUnwrap(
            all(page).compactMap { $0 as? UICollectionView }.max { $0.contentSize.height < $1.contentSize.height }
        )
        // 拿屏幕上的一行当记号，看它挪没挪。按行号找，不拿单元格当记号：滚出去的单元格会换给别的行用
        var mark = IndexPath()
        func top() -> CGFloat { (scroll.layoutAttributesForItem(at: mark)?.frame.minY ?? .nan) - scroll.contentOffset.y }
        func move(_ change: () -> Void) async throws -> CGFloat {
            let before = top()
            change()
            try await Task.sleep(for: .milliseconds(600))
            return top() - before
        }
        for (note, offset) in [("最顶", -scroll.adjustedContentInset.top), ("中间", 180)] as [(String, CGFloat)] {
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            try await Task.sleep(for: .milliseconds(200))
            let visible = scroll.indexPathsForVisibleItems.sorted()
            mark = try XCTUnwrap(visible.isEmpty ? nil : visible[visible.count / 2])
            let shown = try await move { app.report(SessionBackups.Issue.writeFailed) }
            let hidden = try await move { app.backupRecovered(from: .writeFailed) }
            if note == "最顶" {
                XCTAssertGreaterThan(shown, 50, note)
                XCTAssertEqual(shown, -hidden, accuracy: 1, note)
            } else {
                XCTAssertEqual(shown, 0, accuracy: 1, note)
                XCTAssertEqual(hidden, 0, accuracy: 1, note)
            }
        }
    }

    private func openPlainDocument() async throws -> DocumentSession {
        model.openFile("笔记/甲.md")
        let session = try XCTUnwrap(model.documentSession(for: "笔记/甲.md"))
        try await waitUntil("打开") { session.isLoaded }
        return session
    }

    /// 链接写错了，在提示框里点「打开」：那个框还没收完，照样打开对的那一级设置、那一篇文稿。
    func testOpeningTheCorrectLinkFromItsDialog() async throws {
        try await launch()
        _ = try await openPlainDocument()
        model.openPlacement = .replaceCurrent
        for (link, page) in [("settings://附件", TabPage.settings(.attachments)), ("local://笔记/甲.md", .document("笔记/甲.md"))] {
            model.openMarkdownLink(link, fromDocument: "笔记/甲.md")
            try await expect("链接写法有误")
            model.confirmMissingLink(try XCTUnwrap(model.pendingMissingLocalLink))
            XCTAssertFalse(model.dialogs.isAtRest, "框已经收完了，这一条就没测到")
            try await waitUntil(link) { self.model.currentPage == page }
            try await expectNothing()
        }
    }

    /// 用户自己关掉快速查看、选择器（系统收起控制器）：当作看完了、取消了，不再弹出来，下一个接着出。
    func testClosingItYourselfIsTheAnswer() async throws {
        try await launch()
        for (dialog, type) in [
            (WindowDialog.quickLook(QuickLookRequest(url: image)), QLPreviewController.self as UIViewController.Type),
            (.fileImporter(.externalFolder(reauthWorkspaceID: nil)), UIDocumentPickerViewController.self),
        ] {
            model.ask(dialog)
            let next = ask("下一个")
            let shown = try await expect(type)
            shown.presentingViewController?.dismiss(animated: true)
            try await expect("下一个", "\(type)")
            XCTAssertEqual(model.dialogs.all.map(\.id), [next])
            model.cancelDialog(next)
            try await expectNothing()
        }
    }

    /// 提示框没有回答就被系统收走了：还没有结果，再弹一次，是新的一个。
    func testAnAlertTakenAwayComesBack() async throws {
        try await launch()
        let id = ask("还没答")
        let first = try await expect("还没答")
        first.presentingViewController?.dismiss(animated: true)
        try await waitUntil("再弹一次") { self.top is UIAlertController && self.top !== first }
        try await expect("还没答")
        XCTAssertEqual(model.dialogs.all.map(\.id), [id])
        model.cancelDialog(id)
        try await expectNothing()
    }

    /// 补救框写着副本会存到哪里。弹着的时候那个文件夹没了，说法跟着变，还是原来那一个，没有重弹。
    func testARemedyKeepsItsWordsUpToDate() async throws {
        try await launch()
        let store = app.store, original = store.localCopyDestination.name
        let session = try await openPlainDocument()
        session.applyExternalBatchReplacement("没存的字\n")
        session.hasExternalConflict = true
        let defaultFolder = root.appending(path: "Documents/\(WorkspaceStore.defaultWorkspaceName)", directoryHint: .isDirectory)
        if original == "本地工作区" { try FileManager.default.createDirectory(at: defaultFolder, withIntermediateDirectories: true) }
        model.closeTab(model.selectedID)
        let shown = try await expect(UIAlertController.self)
        let alert = try XCTUnwrap(shown as? UIAlertController)
        XCTAssertTrue(alert.message?.contains(WorkspaceStore.defaultWorkspaceName) == true, alert.message ?? "")
        try FileManager.default.removeItem(at: defaultFolder)
        try await waitUntil("说法跟着变：\(alert.message ?? "")") { alert.message?.contains("本地工作区") == true }
        XCTAssertTrue(top === alert)
        model.dismissFirstDialog()
        try await expectNothing()
        await session.discardAndCloseDocument()
    }

    /// 弹窗里正打着名字，慢的操作做完了要收主界面的键盘：弹窗的键盘不动。
    func testDismissingTheKeyboardLeavesTheDialogAlone() async throws {
        try await launch()
        model.requestCreateDocument()
        let alert = try await expect("新建文稿")
        let field = try XCTUnwrap((alert as? UIAlertController)?.textFields?.first)
        try await waitUntil("光标在输入框里") { field.isFirstResponder }
        model.dismissKeyboard()
        XCTAssertTrue(field.isFirstResponder)
        model.dismissFirstDialog()
        try await expectNothing()
        // 主界面自己的照常收掉
        let session = try await openPlainDocument()
        let editor = session.editorController(for: model.windowID, preferences: model.editorPreferences).textView
        try await waitUntil("编辑器排好") { editor.window != nil }
        XCTAssertTrue(editor.becomeFirstResponder())
        model.dismissKeyboard()
        XCTAssertFalse(editor.isFirstResponder)
    }

    /// 窗口关了（场景断开）：弹着的马上跟着没有，没看过的出错提示进横幅。
    func testAWindowThatIsGoneTakesItsDialogWithIt() async throws {
        try await launch()
        let id = ask("还没看")
        try await expect("还没看")
        app.unregisterWindow(model.windowID)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(dialogWindows.isEmpty, "不等收起的动画")
        XCTAssertEqual(app.currentNotice?.subject, .operation(id))
    }

    /// 弹的时候认不出主界面是哪个窗口（刚启动就要问，本场景还没有键窗口）：答完以后键盘照样交给主界面。
    func testTheMainWindowGetsTheKeyboardEvenIfItWasNotKey() async throws {
        try await launch()
        let scene = try XCTUnwrap(window.windowScene)
        let other = DialogWindow(windowScene: scene)
        other.rootViewController = UIViewController()
        other.makeKeyAndVisible()
        let id = ask("启动时问的")
        try await waitUntil("弹出来") { self.top is UIAlertController }
        other.isHidden = true
        try await expect("启动时问的")
        model.cancelDialog(id)
        try await waitUntil("收完") { self.model.dialogs.isAtRest && self.dialogWindows.isEmpty }
        let key = try XCTUnwrap(scene.keyWindow, "没有键窗口")
        XCTAssertFalse(key is DialogWindow)
        XCTAssertTrue(key.isKeyWindow)
    }

    /// 共享要先下载、存盘，能等上几分钟：这时弹窗、总览、设置、文件面板都照常。准备好时有别的东西盖着，说一声没共享成。
    func testEverythingElseWorksWhileSharingIsBeingPrepared() async throws {
        try await launch()
        let session = try await openPlainDocument(), path = session.logicalPath
        let release = try await startSharing(session)
        defer { release.signal() }
        XCTAssertTrue(model.isPresentingShareSheet)
        XCTAssertFalse(model.isShareSheetOnScreen)

        let id = ask("准备时出的错")
        try await expect("准备时出的错")
        model.cancelDialog(id)
        try await expectNothing()
        let editor = session.editorController(for: model.windowID, preferences: model.editorPreferences).textView
        NotificationCenter.default.post(name: UITextView.textDidBeginEditingNotification, object: editor)
        try await waitUntil("打字时文件面板收走") { self.chain.count == 1 }
        NotificationCenter.default.post(name: UITextView.textDidEndEditingNotification, object: editor)
        try await expectNothing("面板回来")
        model.openTabOverview()
        XCTAssertTrue(model.showsOverview)
        try await closeOverview()
        try await expectNothing()
        model.presentSettings()
        XCTAssertEqual(model.currentPage, .settings(.main))
        try await expectNothing("设置是一页，面板还在")
        model.presentSheet(.stats("笔记/旧编码.md"))
        try await waitUntil("表单") { self.model.activeSheet != nil && self.chain.count == 2 && self.isMainSettled }

        XCTAssertTrue(model.isPresentingShareSheet, "还在准备")
        model.shareFileTreeItem("笔记/旧编码.md")
        XCTAssertEqual(model.toastMessage, "正在准备上一次共享，请稍候…")
        release.signal()
        try await expect("无法共享")
        XCTAssertFalse(model.isPresentingShareSheet)
        model.dismissFirstDialog()
        closeSheet()
        try await expectNothing()

        // 没有东西盖着，共享表单出得来；它开着的时候弹窗先等着
        model.shareFileTreeItem(path)
        try await waitUntil("共享表单") { self.chain.last is UIActivityViewController && self.isMainSettled }
        XCTAssertTrue(model.isShareSheetOnScreen)
        // 共享表单里打字：面板收着也不能收走，不然把表单一起带走
        postKeyboard(height: 300)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(chain.last is UIActivityViewController && isMainSettled, situation)
        hideKeyboard()
        let last = ask("共享表单收了以后")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(top)
        chain.last?.presentingViewController?.dismiss(animated: true)
        try await expect("共享表单收了以后")
        model.cancelDialog(last)
        try await expectNothing()
    }

    /// 还在准备就关了窗口：没有地方出共享表单，准备好了也不用在别的窗口说「无法共享」。
    func testClosingTheWindowWhileSharingIsBeingPreparedSaysNothing() async throws {
        try await launch()
        let release = try await startSharing(try await openPlainDocument())
        model.windowScene = nil
        app.unregisterWindow(model.windowID)
        release.signal()
        try await waitUntil("准备好了") { !self.model.isPresentingShareSheet }
        XCTAssertNil(app.currentNotice)
    }

    /// 共享一篇有没存的字的文稿，停在存盘那一步。
    private func startSharing(_ session: DocumentSession) async throws -> DispatchSemaphore {
        session.applyExternalBatchReplacement("还没存\n")
        let release = try await holdReading(session)
        model.shareFileTreeItem(session.logicalPath)
        return release
    }

    /// 别的程序正在读这一篇：存盘要等读完，放开（`signal`）才往下走。
    private func holdReading(_ session: DocumentSession) async throws -> DispatchSemaphore {
        let url = try XCTUnwrap(app.store.url(for: session.logicalPath))
        let release = DispatchSemaphore(value: 0)
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            Thread.detachNewThread {
                NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: nil) { _ in
                    ready.resume()
                    _ = release.wait(timeout: .now() + 120)
                }
            }
        }
        return release
    }

    /// 在选择器里选好了：文件交回来，照发起时的目标导入。
    func testPickedFilesAreImported() async throws {
        try await launch()
        let outside = root.appending(path: "外来.md")
        try Data("外面的字\n".utf8).write(to: outside)
        model.requestImportFiles(into: .folder("笔记"))
        let shown = try await expect(UIDocumentPickerViewController.self)
        let picker = try XCTUnwrap(shown as? UIDocumentPickerViewController)
        XCTAssertTrue(picker.allowsMultipleSelection)
        picker.delegate?.documentPicker?(picker, didPickDocumentsAt: [outside])
        try await waitUntil("导入") { self.app.store.isFile("笔记/外来.md") }
        XCTAssertTrue(model.dialogs.all.isEmpty)
        try await expectNothing()
    }

    /// 总览和页面在同一层，开着的时候来的弹窗照样出得来，收起总览也不碍着它；有弹窗的时候开不了总览。
    func testDialogsAppearOverTheOverview() async throws {
        try await launch()
        for delay in [0, 60, 300, 900] {
            model.openTabOverview()
            try await Task.sleep(for: .milliseconds(delay))
            let id = ask("总览里出的错")
            let shown = try await expect("总览里出的错", "总览打开\(delay)毫秒")
            XCTAssertTrue(model.showsOverview)
            try await closeOverview()
            XCTAssertTrue(top === shown, "还是原来那一个")
            model.openTabOverview()
            XCTAssertFalse(model.showsOverview, "弹窗还没答，总览不开")
            model.cancelDialog(id)
            try await expectNothing()
        }
    }

    /// 弹窗自动撤下、还在收起的时候开总览：弹窗在自己的窗口里，碍不着总览。
    func testOverviewOpensWhileADialogIsLeaving() async throws {
        try await launch()
        for delay in [0, 30, 120, 250] {
            let id = ask("要撤下的")
            try await expect("要撤下的")
            model.cancelDialog(id)
            try await Task.sleep(for: .milliseconds(delay))
            model.openTabOverview()
            XCTAssertTrue(model.showsOverview)
            try await closeOverview()
            try await expectNothing("\(delay)毫秒")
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

    /// 弹窗、撤下、总览、表单、转屏随机交错。每一段都放开以后，剩下的一个个都出得来，窗口回到能操作的样子。
    /// 重放一段：TEST_RUNNER_MDMDE_DIALOG_UI_SEED=种子；多跑几段：TEST_RUNNER_MDMDE_DIALOG_UI_SEQUENCES=n，从给的种子（默认1）往后。
    func testRandomPresentations() async throws {
        try await launch()
        let environment = ProcessInfo.processInfo.environment
        let first = UInt64(environment["MDMDE_DIALOG_UI_SEED"] ?? "")
        let count = UInt64(environment["MDMDE_DIALOG_UI_SEQUENCES"] ?? "") ?? (first == nil ? 12 : 1)
        var turns = 0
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
                    steps.append(isOpen ? "收表单" : "开表单")
                    if isOpen { closeSheet() } else { model.presentSheet(.stats("笔记/旧编码.md")) }
                default:
                    let regular = !model.usesSidebarLayout
                    if !model.dialogs.isAtRest { turns += 1 }
                    steps.append(regular ? "变宽" : "变窄")
                    setWidth(regular: regular)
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
        if first == nil { XCTAssertGreaterThan(turns, 0, "这几段里没有一次是弹窗开着时转屏") }
    }

    /// 收起总览，等它从页面下面拿掉。
    private func closeOverview() async throws {
        guard model.showsOverview else { return }
        model.closeTabOverview()
        try await waitUntil("总览没收完：\(situation)") { !self.model.overview.isMounted }
    }

    /// 还等着面板收走的也算：文件被删掉、iCloud不可用时，App也是两处一起清。
    private func closeSheet() {
        model.pendingActiveSheet = nil
        model.activeSheet = nil
    }

    /// 表单开着、正要弹出来、正要收起来的时候都能问，表单不受影响。
    func testDialogsAppearOverSheets() async throws {
        try await launch()
        let panel = chain.last
        model.presentSheet(.stats("笔记/旧编码.md"))
        let early = ask("表单还没出来")
        try await expect("表单还没出来")
        model.cancelDialog(early)
        try await waitUntil("表单") { self.chain.count == 2 && self.chain.last !== panel && self.isMainSettled }
        let sheet = chain.last
        let first = ask("开着表单出的错"), next = ask("后面一个")
        try await expect("开着表单出的错")
        model.cancelDialog(first)
        try await expect("后面一个")
        XCTAssertTrue(chain.last === sheet)
        // 「打开文稿」：答了提示框，表单跟着收起，后来的照样出得来
        model.cancelDialog(next)
        model.activeSheet = nil
        let last = ask("表单收了以后")
        try await expect("表单收了以后")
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

    /// 窄屏切成边栏（转屏、窗口拉宽）时，常驻文件面板必须不带系统退场动画直接撤下：
    /// 带动画关闭会被并进转屏动画，在横屏底部残留约0.7秒；切回窄屏时面板照常回来并复位到最低档。
    func testPersistentSheetDismissesWithoutAnimationWhenSwitchingToSidebar() async throws {
        try await launch()
        for (name, detent) in [
            ("收起", WindowModel.collapsedFileSheetDetent),
            ("中等", PresentationDetent.medium),
            ("全高", PresentationDetent.large),
        ] {
            setWidth(regular: false)
            try await waitUntil("\(name)：窄屏面板回来") {
                self.chain.count == 2 && self.model.isPersistentSheetMounted && self.isMainSettled
            }
            model.fileTreeDetent = detent
            try await Task.sleep(for: .milliseconds(300))

            var sawAnimatedDismiss = false
            setWidth(regular: true)
            try await waitUntil("\(name)：切到边栏后常驻面板撤下") {
                if let presented = self.window.rootViewController?.presentedViewController,
                   presented.transitionCoordinator?.isAnimated == true
                {
                    sawAnimatedDismiss = true
                }
                return self.chain.count == 1 && !self.model.isPersistentSheetMounted
            }
            XCTAssertFalse(sawAnimatedDismiss, "\(name)：切到边栏时常驻面板不应带系统动画关闭")
            XCTAssertEqual(model.fileTreeDetent, WindowModel.collapsedFileSheetDetent, "\(name)：撤下后档位复位")
        }

        // 放行方向：切回窄屏时面板正常回来，档位为收起态
        setWidth(regular: false)
        try await waitUntil("切回窄屏面板回来") {
            self.chain.count == 2 && self.model.isPersistentSheetMounted && self.isMainSettled
        }
        XCTAssertEqual(model.fileTreeDetent, WindowModel.collapsedFileSheetDetent)
    }

    /// 键盘弹起期间，起始页、设置、编辑区、预览页与并排双栏都必须保持铺满整个窗口高度：
    /// 只忽略`.container`或分两次忽略`.container`和`.keyboard`时，底部会退缩一个主屏指示条的高度（34pt），
    /// 导致收起键盘瞬间底端文字被齐齐截断。
    func testPagesKeepFullHeightWhileKeyboardIsShown() async throws {
        guard try await systemFieldBringsUpTheKeyboard() else {
            throw XCTSkip("模拟器不出软键盘，先在Device Hub里打开（docs/pitfalls/keyboard.md）")
        }
        try await launch()
        guard window.safeAreaInsets.bottom > 0 else {
            throw XCTSkip("当前设备底部无安全区，无法检测底部安全区退缩")
        }
        func allViews(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(allViews) }
        func heightInWindow(_ view: UIView) -> CGFloat { view.convert(view.bounds, to: window).height }
        let fullHeight = window.bounds.height

        var kbShowCount = 0
        var kbHideCount = 0
        let showObs = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [window] note in
            let rect = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
            MainActor.assumeIsolated {
                guard let window, let rect else { return }
                if window.bounds.intersection(window.convert(rect, from: nil)).height > SoftwareKeyboard.minimumCoveredHeight {
                    kbShowCount += 1
                }
            }
        }
        let hideObs = NotificationCenter.default.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { kbHideCount += 1 }
        }
        defer {
            NotificationCenter.default.removeObserver(showObs)
            NotificationCenter.default.removeObserver(hideObs)
        }

        /// 弹出键盘并等界面稳住，核对后收起并等`keyboardDidHide`（docs/pitfalls/keyboard.md）。
        func whileKeyboardShown(
            _ label: String,
            open: () -> Void,
            check: () -> Void,
            close: () -> Void
        ) async throws {
            let showsBefore = kbShowCount
            let hidesBefore = kbHideCount
            open()
            try await waitUntil("\(label)：键盘弹起") { kbShowCount > showsBefore }
            try await Task.sleep(for: .milliseconds(300))
            check()
            close()
            try await waitUntil("\(label)：键盘完全收起") { kbHideCount > hidesBefore }
            try await Task.sleep(for: .milliseconds(200))
        }

        // 1. 起始页：编辑地址栏弹出键盘
        try await waitUntil("起始页就绪") { self.model.screen.startPage?() != nil }
        let startHost = try XCTUnwrap(model.screen.startPage?()?.view)
        let startScroll = try XCTUnwrap(allViews(startHost).compactMap { $0 as? UIScrollView }.first)
        XCTAssertEqual(heightInWindow(startHost), fullHeight, accuracy: 0.5, "起始页静止态")
        try await whileKeyboardShown("起始页编辑地址栏", open: {
            model.beginAddressEditing()
        }, check: {
            XCTAssertEqual(heightInWindow(startHost), fullHeight, accuracy: 0.5, "起始页宿主不应退缩")
            XCTAssertEqual(heightInWindow(startScroll), fullHeight, accuracy: 0.5, "起始页滚动视图不应退缩")
        }, close: {
            model.endAddressEditing()
        })

        // 设置：同样
        model.presentSettings()
        func settingsView() -> UIView? { model.screen.settingsPages[SettingsPageID(tab: model.selectedID, place: .main)]?()?.view }
        try await waitUntil("设置就绪") { settingsView()?.window != nil }
        let settingsHost = try XCTUnwrap(settingsView())
        try await whileKeyboardShown("设置编辑地址栏", open: {
            model.beginAddressEditing()
        }, check: {
            XCTAssertEqual(heightInWindow(settingsHost), fullHeight, accuracy: 0.5, "设置页不应退缩")
        }, close: {
            model.endAddressEditing()
        })
        model.closeCurrentTab()

        // 2. 编辑区：正文打字
        let session = try await openPlainDocument()
        let editorVC = session.editorController(for: model.windowID, preferences: model.editorPreferences)
        try await waitUntil("编辑器排好") { editorVC.view.window != nil && abs(heightInWindow(editorVC.view) - fullHeight) < 0.5 }
        try await whileKeyboardShown("编辑区打字", open: {
            XCTAssertTrue(editorVC.textView.becomeFirstResponder())
        }, check: {
            XCTAssertEqual(heightInWindow(editorVC.view), fullHeight, accuracy: 0.5, "编辑区控制器视图不应退缩")
            XCTAssertEqual(heightInWindow(editorVC.textView), fullHeight, accuracy: 0.5, "文本视图不应退缩")
        }, close: {
            editorVC.textView.resignFirstResponder()
        })
        try await waitUntil("收键盘后底栏回来") { self.chain.count == 2 && self.isMainSettled }

        // 3. 仅预览：编辑地址栏弹出键盘
        model.tabs[model.currentIndex].display = .preview
        try await waitUntil("预览就绪") { allViews(self.window).contains { $0 is WKWebView } }
        let previewOnlyWeb = try XCTUnwrap(allViews(window).compactMap { $0 as? WKWebView }.first)
        try await waitUntil("预览铺满") { abs(heightInWindow(previewOnlyWeb) - fullHeight) < 0.5 }
        try await whileKeyboardShown("预览页编辑地址栏", open: {
            model.beginAddressEditing()
        }, check: {
            XCTAssertEqual(heightInWindow(previewOnlyWeb), fullHeight, accuracy: 0.5, "预览网页不应退缩")
        }, close: {
            model.endAddressEditing()
        })

        // 4. 并排模式：编辑区打字时编辑区和预览都不退缩
        setWidth(regular: true)
        model.tabs[model.currentIndex].display = .split
        try await waitUntil("并排就绪") {
            self.model.usesSidebarLayout && editorVC.view.window != nil && allViews(self.window).contains { $0 is WKWebView }
        }
        let splitWeb = try XCTUnwrap(allViews(window).compactMap { $0 as? WKWebView }.first)
        try await waitUntil("并排双栏铺满") {
            abs(heightInWindow(editorVC.view) - fullHeight) < 0.5 && abs(heightInWindow(splitWeb) - fullHeight) < 0.5
        }
        try await whileKeyboardShown("并排打字", open: {
            XCTAssertTrue(editorVC.textView.becomeFirstResponder())
        }, check: {
            XCTAssertEqual(heightInWindow(editorVC.view), fullHeight, accuracy: 0.5, "并排编辑区不应退缩")
            XCTAssertEqual(heightInWindow(splitWeb), fullHeight, accuracy: 0.5, "并排预览不应退缩")
        }, close: {
            editorVC.textView.resignFirstResponder()
        })
    }

    // MARK: - 工具

    /// 系统自己的输入框弹不弹得出软键盘。它也弹不出来是模拟器的事（按接着实体键盘处理，这时`GCKeyboard.coalesced`可能是空的，不能拿来判断）；
    /// 它弹得出来，页面里却不出来，就是斟酌的问题。
    private func systemFieldBringsUpTheKeyboard() async throws -> Bool {
        let probe = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        let field = UITextField(frame: CGRect(x: 20, y: 100, width: 200, height: 40))
        probe.addSubview(field)
        probe.makeKeyAndVisible()
        defer { probe.isHidden = true }
        var isShown = false, isHidden = false
        let center = NotificationCenter.default
        let observers = [
            center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { note in
                let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
                MainActor.assumeIsolated {
                    if let end, probe.bounds.intersection(probe.convert(end, from: nil)).height > SoftwareKeyboard.minimumCoveredHeight { isShown = true }
                }
            },
            center.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { isHidden = true }
            },
        ]
        defer { observers.forEach(center.removeObserver) }
        XCTAssertTrue(field.becomeFirstResponder())
        let deadline = Date(timeIntervalSinceNow: 8)
        while !isShown, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        field.resignFirstResponder()
        // 键盘收完才关窗口（docs/pitfalls/keyboard.md）
        if isShown { try await waitUntil("试出来的键盘收起") { isHidden } }
        return isShown
    }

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
        let defaults = MemoryDefaults()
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
        // 窄屏、常驻面板在。高度也定下来：模拟器正横着的话手机会换成边栏，和面板有关的就都没测到
        window.rootViewController?.traitOverrides.verticalSizeClass = .regular
        setWidth(regular: false)
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor [window, model, root] in
            _ = model?.dialogs.withdraw { _ in true }
            window?.rootViewController?.dismiss(animated: false)
            window?.isHidden = true
            window?.rootViewController = nil
            if let root { try? FileManager.default.removeItem(at: root) }
        }
        try await waitUntil("常驻面板") { self.chain.count == 2 && self.isMainSettled }
    }

    /// 窄屏用常驻面板，宽屏用边栏。
    private func setWidth(regular: Bool) {
        window.rootViewController?.traitOverrides.horizontalSizeClass = regular ? .regular : .compact
    }

    private func openLegacyDocument() async throws -> DocumentSession {
        model.openFile("笔记/旧编码.md")
        let session = try XCTUnwrap(model.documentSession(for: "笔记/旧编码.md"))
        try await waitUntil("打开旧编码") { session.isLoaded }
        XCTAssertNotNil(session.encoding.shownAs)
        return session
    }

    /// 只发键盘的通知，不真弹：外壳按通知算键盘有多高。
    private func postKeyboard(height: CGFloat) {
        NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [
            UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: CGRect(x: 0, y: window.bounds.height - height, width: window.bounds.width, height: height)),
        ])
    }

    private func hideKeyboard() {
        for name in [UIResponder.keyboardWillHideNotification, UIResponder.keyboardDidHideNotification] {
            NotificationCenter.default.post(name: name, object: nil)
        }
    }

    private func ask(_ title: String) -> UUID {
        let alert = PendingErrorAlert(title: title, message: "说明")
        model.ask(.error(alert))
        return alert.id
    }

    /// 主窗口里一层层弹着的：常驻面板、设置。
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

    private static let gb18030 = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
    )
}
