// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 文稿页：承载保活的模块化 TextKit 2 编辑器、真实 GFM 预览（字号一致）与并排。
//   · 并排的条件和边栏一样（WorkspaceShell 的 usesSidebar：常规宽度，或横屏且宽度够），小手机横屏也能并排（作者定，2026-12-10）；
//   · 并排时两边互相带着滚：开始拖动哪一边就由哪一边带另一边，两个方向同一套规则（MarkdownCore.ScrollSyncLogic）；
//     仅预览时记下预览滚到的行，回到编辑时编辑区跳过去；
//   · 编辑区在「仅编辑」「并排」「仅预览」三种方式里始终是同一个宿主、同一个视图身份，只在旁边增减预览
//     （仅预览时编辑器留在下面不显示）。不再随显示方式换分支，两个容器不会同时去认领同一个编辑器（审计第一节第 1 条）；
//   · 转屏、窗口拉窄拉宽时整页也不重建，编辑区和网页只是换了宽度，各自留在刚才那一行；变成并排时编辑区再照着预览对过去（`alignEditorToPreview`）；
//   · 每个窗口有自己的编辑器控制器（DocumentSession 按 windowID 分开），多窗口开同一篇不互相抢；
//   · 横幅：和原件断开（在别处被删、iCloud 用不了）、外部修改冲突（含 iCloud 冲突版本）、非 UTF-8 只读、预览多次意外退出；
//     后台出的错（NoticeBanner）排在它们上面，挂在外壳里，和这一页是哪篇文稿无关，它占的高度算在 chromeTopInset 里。

import MarkdownCore
import SwiftUI

struct DocumentTabView: View {
    let tabID: UUID
    let path: WorkspacePath
    let chromeTopInset: CGFloat
    let chromeBottomInset: CGFloat
    let scrollIndicatorBottomInset: CGFloat
    let topSafeArea: CGFloat
    let bottomSafeArea: CGFloat
    /// 能不能左右并排：和边栏同一个条件（WorkspaceShell 的 usesSidebar）
    let allowsSplit: Bool
    let onScrollChromeUpdate: (ScrollChromeSample) -> Void

    @Environment(WindowModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    private var display: DocDisplay {
        model.tabs.first(where: { $0.id == tabID })?.display ?? .edit
    }

    private var surfaceBackground: Color {
        if colorScheme == .dark && model.editorPreferences.usesOLEDBlack {
            return .black
        }
        return Color(.systemBackground)
    }

    var body: some View {
        if let session = model.documentSession(for: path, tabID: tabID) {
            DocumentSessionContentView(
                tabID: tabID,
                session: session,
                path: path,
                display: display,
                allowsSplit: allowsSplit,
                surfaceBackground: surfaceBackground,
                chromeTopInset: chromeTopInset,
                chromeBottomInset: chromeBottomInset,
                scrollIndicatorBottomInset: scrollIndicatorBottomInset,
                topSafeArea: topSafeArea,
                bottomSafeArea: bottomSafeArea,
                onScrollChromeUpdate: onScrollChromeUpdate
            )
        } else {
            Group {
                switch model.placeholder(for: path) {
                case .working:
                    ProgressView("正在处理文稿…")
                case .connectingICloud:
                    ProgressView("正在连接iCloud…")
                case .openingFolder:
                    ProgressView("正在打开…")
                case .iCloudRecovered:
                    ContentUnavailableView {
                        Label("iCloud已恢复", systemImage: "arrow.clockwise.icloud")
                    } description: {
                        Text(
                            model.shared.iCloudRecoveryKind == .accountChanged
                                ? "Apple账户已切换。轻点“重新载入”以打开当前账户的文稿。"
                                : "轻点“重新载入”以打开这篇文稿。"
                        )
                    } actions: {
                        Button("重新载入") {
                            Task { await model.shared.reloadFrozenICloudSessions() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.shared.isICloudReloadDisabled)
                    }
                case .iCloudUnavailable:
                    ContentUnavailableView(
                        "iCloud不可用",
                        systemImage: "icloud.slash",
                        description: Text("当前无法访问iCloud文稿。等待iCloud恢复后可重新载入。")
                    )
                case .unreadable:
                    ContentUnavailableView(
                        "暂时无法访问文稿",
                        systemImage: "folder.badge.questionmark",
                        description: Text(
                            model.shared.waitingForBackup(of: path)
                                ? "无法读取文稿所在的文件夹。未保存的更改已保留，可以访问后会自动恢复。"
                                : "无法读取文稿所在的文件夹。可以访问后会自动打开。"
                        )
                    )
                case .missing:
                    ContentUnavailableView(
                        "找不到文稿",
                        systemImage: "doc.questionmark",
                        description: Text("文稿可能已被移动或删除，或者需要重新选择它所在的文件夹。")
                    )
                }
            }
            .background(surfaceBackground.ignoresSafeArea())
        }
    }
}

private struct DocumentSessionContentView: View {
    let tabID: UUID
    let session: DocumentSession
    let path: WorkspacePath
    let display: DocDisplay
    let allowsSplit: Bool
    let surfaceBackground: Color
    let chromeTopInset: CGFloat
    let chromeBottomInset: CGFloat
    let scrollIndicatorBottomInset: CGFloat
    let topSafeArea: CGFloat
    let bottomSafeArea: CGFloat
    let onScrollChromeUpdate: (ScrollChromeSample) -> Void

    @Environment(WindowModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    @State private var bannerHeight: CGFloat = 0
    /// 连「正在保存…」在内占了多高，没有是 0。正文只给卡片让位，轻提示连它也让开。
    @State private var noticesHeight: CGFloat = 0
    @State private var slowSaveID: SessionID?

    private var savingID: SessionID? {
        !session.isClosed && (session.isSaving || session.isSavingCopy) ? session.id : nil
    }

    private var showsProgress: Bool { slowSaveID != nil && slowSaveID == savingID }

    /// 哪一篇、用哪种方式显示着。
    private struct Shown: Equatable {
        var session: SessionID, display: DocDisplay
    }

    /// 键盘、格式条盖住编辑区多高。并排时预览的文末和滚动条照着让，两边一样高。
    @State private var coveredHeight: CGFloat = 0
    @State private var previewActions = PreviewActions()

    // 网页视图建立时注册重载、读顶行两个动作，注册本身无需触发页面更新。
    private final class PreviewActions {
        var reload: (() -> Void)?
        var topLine: (() async -> Double?)?
    }

    private var editorController: EditorViewController {
        session.editorController(for: model.windowID, preferences: model.editorPreferences) { sample in
            onScrollChromeUpdate(sample)
        }
    }

    /// 放得下就并排；放不下时选了并排也按仅预览处理。
    private var showsSplit: Bool { display == .split && allowsSplit }
    private var showsPreviewOnly: Bool { display.showsPreviewOnly(allowsSplit: allowsSplit) }
    private var showsPreview: Bool { showsSplit || showsPreviewOnly }

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if let error = session.loadError {
                    ContentUnavailableView {
                        Label("无法打开", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("重试") {
                            session.retryOpening()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if session.isDownloadingFromICloud {
                    Group {
                        if let progress = model.store.downloadProgress(for: path) {
                            ProgressView("正在从iCloud下载…", value: progress, total: 1.0)
                                .frame(maxWidth: 220)
                        } else {
                            ProgressView("正在从iCloud下载…")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !session.isLoaded {
                    ProgressView("正在打开…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    contentBody
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 8) {
                VStack(spacing: 8) {
                    if session.isFrozen {
                        frozenBanner
                    } else {
                        if model.shared.isICloudRecoveredAwaitingReload {
                            ICloudRecoveryBannerView()
                        }
                        if let detachment = session.detachment {
                            detachedBanner(detachment)
                        } else if session.hasExternalConflict {
                            externalConflictBanner
                        } else if session.encoding.isReadOnly {
                            readOnlyBanner
                        } else if session.showsRecoveryNotice {
                            recoveryBanner
                        }
                    }
                    if showsPreview, model.screen.stoppedPreview == ObjectIdentifier(session) {
                        previewCrashedBanner
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bannerHeight = $0 }
                // 浮层显示，不挤开正文和预览；已有横幅时排在下方，不拦截点按。
                if showsProgress {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在保存…").font(.footnote)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glassEffect(.regular, in: Capsule())
                    .accessibilityElement(children: .combine)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .allowsHitTesting(false)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { noticesHeight = $0 }
            .padding(.horizontal, 12)
            .padding(.top, topSafeArea + chromeTopInset + 6)
            .preference(key: PageCardInset.self, value: noticesHeight > 0 ? noticesHeight + 8 : 0)
            .animation(.snappy(duration: 0.24), value: session.hasExternalConflict)
            .animation(.snappy(duration: 0.24), value: session.detachment)
            .animation(.snappy(duration: 0.24), value: session.isFrozen)
            .animation(.snappy(duration: 0.24), value: model.shared.isICloudRecoveredAwaitingReload)
        }
        .background(surfaceBackground.ignoresSafeArea())
        // 快速保存不闪提示。延时只影响显示，不能取消正在协调的保存。
        .task(id: savingID) {
            slowSaveID = nil
            guard let savingID else { return }
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { slowSaveID = savingID }
        }
        .onAppear {
            wireEditor()
            if showsSplit { alignForSplit() }
        }
        // 重开 App：上面那时文稿还没载入，载入以后才知道上次在预览里看到哪儿
        .onChange(of: session.isLoaded) { _, isLoaded in
            if isLoaded, showsSplit { alignForSplit() }
        }
        // 转屏、窗口拉宽，从只看预览变成放得下并排
        .onChange(of: allowsSplit) { _, _ in
            if showsSplit { alignEditorToPreview() }
        }
        // 换了文稿看会话身份，不看路径：打开新位置或切到新原件时会话身份改变。
        .onChange(of: ObjectIdentifier(session)) { _, _ in
            wireEditor()
        }
        .onChange(of: Shown(session: session.id, display: display)) { old, new in
            // 换了文稿，显示方式跟着那一页走，不是在这一篇里切换：编辑区、预览都停在离开时的地方，不互相对。
            // 切到并排的那一页要对：它上次可能只看着预览（转成竖屏）滚过，编辑区还停在自己那一行
            guard old.session == new.session else {
                if showsSplit { alignForSplit() }
                return
            }
            let oldDisplay = old.display, newDisplay = new.display
            if oldDisplay == .edit && (newDisplay == .preview || newDisplay == .split) {
                let currentLine = editorController.place
                session.setLiveTopLine(currentLine, for: model.windowID)
                session.setPreviewScrolledLine(nil, for: model.windowID)
                // 从编辑区点开并排：由编辑区领头
                session.resetScrollSync(for: model.windowID)
            } else if oldDisplay == .preview && newDisplay == .split && allowsSplit {
                // 仅预览时长按改成并排：两边对到预览正看着的地方
                alignForSplit()
            } else if oldDisplay != .edit && newDisplay == .edit {
                if let line = session.previewScrolledLine(for: model.windowID) {
                    // 标题上方只剩空白时停到标题那一行，不停在它前面的空行上，切过来以后大纲标的还是这一节
                    let readingLine = session.readingLine(for: model.windowID, previewOnly: true)
                    editorController.scrollToZeroBasedLine(max(Int(line.rounded(.down)), readingLine))
                    session.setPreviewScrolledLine(nil, for: model.windowID)
                }
            }
        }
    }

    /// 进入并排：由编辑区领头；刚才在仅预览里滚过的话（长按改成并排、切到并排着的标签页），两边都对到预览正看着的那一行。
    /// 等这一轮布局和换宽的动画过去再对：编辑区和预览都变成半宽，按旧宽度算的位置换行一变就不准了。
    private func alignForSplit() {
        let winID = model.windowID
        session.resetScrollSync(for: winID)
        guard let line = session.previewScrolledLine(for: winID) else { return }
        session.setLiveTopLine(line, for: winID)
        let controller = editorController
        let session = session
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            // 等的这会儿又跳去了别处（带 `#标题` 的链接、搜索结果）：记下的已经清掉，不再拉回来
            guard session.previewScrolledLine(for: winID) == line else { return }
            session.setPreviewScrolledLine(nil, for: winID)
            controller.syncScroll(toTopLine: line)
            session.scrollPreview(toLine: line, windowID: winID)
        }
    }

    /// 刚才只看着预览，转屏、拉宽以后并排了。编辑区和预览各自留在原来那一行，不是同一处，编辑区照着预览对过去。
    private func alignEditorToPreview() {
        let winID = model.windowID, controller = editorController, session = session, actions = previewActions
        // 对好以前由预览领头：编辑区还停在它自己那一行，不能把预览带走
        session.previewUserDidInteract(windowID: winID)
        Task {
            // 等这一轮布局和换宽的动画过去
            try? await Task.sleep(for: .milliseconds(300))
            guard let line = await actions.topLine?() else { return }
            controller.syncScroll(toTopLine: line)
            // 滚过去的那一带排了版，下一轮布局还会再估一次高，位置又会动：和大纲跳转一样，隔一轮再对一次
            try? await Task.sleep(for: .milliseconds(50))
            controller.syncScroll(toTopLine: line)
            session.setPreviewScrolledLine(nil, for: winID)
            session.setLiveTopLine(line, for: winID)
            session.resetScrollSync(for: winID)
        }
    }

    /// 编辑器要告诉这一页的、要问这一页的。不抓住窗口、会话，窗口关闭后不留引用环。
    private func wireEditor() {
        let window = model, editor = editorController, session = session, covered = $coveredHeight
        // ⌘W 交给本窗口：关当前标签页，最后一个标签页才关窗口
        editor.onPerformClose = { [weak window] in
            window?.performCloseCommand()
        }
        editor.linkCompletionItems = { [weak window, weak session] place in
            guard let window, let session else { return .ready([]) }
            return window.shared.linkCompletionItems(at: place, in: session)
        }
        editor.shownPath = { [weak window, weak session] in session.flatMap { window?.store.shown($0.logicalPath) } }
        coveredHeight = editor.coveredHeight
        // 编辑器正在布局，等这一轮过了再改状态。到那时可能已经换了文稿，前一篇收键盘不算
        editor.onCoveredHeightChanged = { [weak window, weak session] height in
            Task { @MainActor in
                guard let window, let session, window.existingSession(for: window.currentTab) === session else { return }
                covered.wrappedValue = height
            }
        }
    }

    // MARK: 编辑区与预览（编辑区始终在同一位置，预览只在旁边增减）

    /// 编辑器和预览铺满整个宽度（左右安全区也铺），文字往里缩安全区那么多：
    /// 顶栏后面的系统边缘虚化画在滚动视图上，视图让开刘海的话，横屏时虚化在两侧就断了（作者指出）。
    private var contentBody: some View {
        GeometryReader { geometry in
            let leading = geometry.safeAreaInsets.leading
            let trailing = geometry.safeAreaInsets.trailing
            // 量到的宽度是去掉左右安全区后看得见的那一段；下面的 ZStack 忽略左右安全区，实际铺满左右安全区加这一段。
            // iPad 的边栏浮在正文上面，左边的安全区就是边栏那么宽：并排时按看得见的宽度对半分，
            // 按量到的宽度直接排的话编辑区几乎全在边栏底下、右边空出一截（模拟器截图和元素位置，2026-12-10）
            let visibleWidth = max(1, geometry.size.width)
            let width = leading + visibleWidth + trailing
            let editorWidth = showsSplit ? leading + floor(visibleWidth / 2) : width
            ZStack(alignment: .topLeading) {
                editorSurface(leading: leading, trailing: showsSplit ? 0 : trailing)
                    .frame(width: editorWidth)
                    .opacity(showsPreviewOnly ? 0 : 1)
                    .allowsHitTesting(!showsPreviewOnly)
                    .accessibilityHidden(showsPreviewOnly)

                if showsPreview {
                    previewSurface(leading: showsSplit ? 0 : leading, trailing: trailing)
                        .frame(width: showsSplit ? width - editorWidth : width)
                        .offset(x: showsSplit ? editorWidth : 0)
                        .transition(.opacity)
                }

                if showsSplit {
                    Rectangle()
                        .fill(Color(.separator))
                        .frame(width: 1 / max(1, displayScale))
                        .offset(x: editorWidth)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea(.container, edges: .horizontal)
        }
    }

    /// 哪一种横幅出来都让位，只看它们实际占了多高：按种类列条件，添一种就会漏一种，正文开头几行一直压在底下。
    private var bannerInset: CGFloat { bannerHeight > 0 ? bannerHeight + 8 : 0 }

    private func editorSurface(leading: CGFloat, trailing: CGFloat) -> some View {
        EditorHostView(
            editorController: editorController,
            chromeTopInset: topSafeArea + chromeTopInset + bannerInset,
            chromeBottomInset: bottomSafeArea + chromeBottomInset,
            // 顶栏收到哪儿滚动条就跟到哪儿，不经这里逐帧更新（`WindowModel.moveScrollIndicators`），取用时现读
            scrollIndicatorTopInset: model.screen.indicatorTop,
            scrollIndicatorBottomInset: scrollIndicatorBottomInset,
            leadingInset: leading,
            trailingInset: trailing
        )
        // 容器与键盘安全区必须在同一次调用里一起忽略：分开写两次或只写.container，
        // 键盘弹出时底部主屏指示条那34pt会退缩，收键盘时底端正文被齐齐截断约0.25秒。
        .ignoresSafeArea([.container, .keyboard])
    }

    private func previewSurface(leading: CGFloat, trailing: CGFloat) -> some View {
        let windowID = model.windowID, media = model.mediaFolders(of: session)
        var preview = GFMPreviewWebView(
            documentIdentity: ObjectIdentifier(session),
            markdown: { [session] in session.currentText },
            revision: session.textRevision,
            workspaceRootURL: media.root,
            documentDirectoryURL: media.document,
            isICloudWorkspace: path.isInICloud,
            initialLine: { [session] in session.previewStartLine(for: windowID) },
            remoteMedia: model.remoteMedia,
            bodyFontSize: model.editorPreferences.resolvedBodyPointSize,
            maxTextWidth: model.editorPreferences.maxTextWidth,
            topContentInset: topSafeArea + chromeTopInset + bannerInset + 4,
            // 顶栏后面的虚化往下渐隐约20点，网页停在最顶也画着（留白在网页里，系统不知道底下是空的），第一行要在它下面。
            // 编辑区同样另外空着（`EditorViewController.spaceAboveText`），两边的第一行一样高
            spaceAboveText: 12,
            bottomContentInset: bottomSafeArea + chromeBottomInset,
            spaceAfterEnd: showsSplit
                ? ReadingColumn.spaceAfterEnd(chrome: bottomSafeArea + chromeBottomInset, covered: coveredHeight) : nil,
            leadingContentInset: leading,
            trailingContentInset: trailing,
            scrollIndicatorTopInset: model.screen.indicatorTop,
            scrollIndicatorBottomInset: showsSplit ? max(scrollIndicatorBottomInset, coveredHeight) : scrollIndicatorBottomInset,
            usesOLEDBlack: model.editorPreferences.usesOLEDBlack,
            theme: model.editorPreferences.theme,
            onOpenLink: { href, inNewTab in
                model.openMarkdownLink(href, in: session, inNewTab: inNewTab)
            },
            onScrollToLine: { line, readingLine in
                if showsSplit {
                    session.previewTopLineDidChange(line, windowID: model.windowID)
                } else if showsPreviewOnly {
                    session.setPreviewScrolledLine(line, reading: readingLine, for: model.windowID)
                }
            }
        )
        // 看横幅说的那几种，不看 `canEdit`：它在系统重读文件时会断一下，方框会跟着灰一下。那一下点了不改
        preview.allowsTasks = !(session.isFrozen || session.isDetached || session.hasExternalConflict || session.encoding.isReadOnly)
        preview.onSetTask = { line, isDone, shown in
            // 撤销记在这个窗口的编辑区里
            _ = editorController
            // 退回来的画面还盖着，点到的是底下的网页：不撤就看不出点上了
            model.screen.swipe.uncover(in: model)
            return session.setTask(isDone, onLine: line, of: shown)
        }
        preview.lineAfterReplacement = { session.takePreviewLineAfterReplacement(for: windowID) }
        preview.onUserBeganScrolling = {
            session.previewUserDidInteract(windowID: model.windowID)
        }
        preview.onScrollChromeUpdate = { sample in
            onScrollChromeUpdate(sample)
        }
        preview.onCrashLimitReached = { [weak model, document = ObjectIdentifier(session)] hasStopped in
            model?.screen.previewStopped(hasStopped ? document : nil)
        }
        preview.onRegisterScrollToLineHandler = { handler in
            // 编辑器滚动、大纲跳转时直接调用预览滚动，不经 SwiftUI 重算（审计第十节第 5 部分第 1 条）
            session.setPreviewScrollHandler(handler, isSideBySide: showsSplit, for: model.windowID)
        }
        preview.onRegisterFlashHandler = { handler in
            session.setPreviewFlashHandler(handler, for: model.windowID)
        }
        preview.onRegisterReloadHandler = { handler in
            previewActions.reload = handler
        }
        preview.onRegisterTopLineReader = { reader in
            previewActions.topLine = reader
        }
        preview.onRendered = { [weak model] document, view in model?.screen.previewRendered(document, in: view) }
        preview.onTypeset = { [weak model] isTypeset in model?.screen.isPreviewTypeset = isTypeset }
        preview.onRegisterView = { provider in
            session.setPreviewView(provider, for: model.windowID)
        }
        return preview
            .overlay {
                // 切到另一篇，同一个网页要重新画，画好以前上面还是前一篇的字。盖上底色，画好了再露出来
                if model.screen.renderedPreview?.document != ObjectIdentifier(session) {
                    surfaceBackground.transition(.identity).allowsHitTesting(false)
                }
            }
            // 与编辑区一致，合并忽略容器与键盘安全区，避免编辑地址栏或并排打字时底部退缩34pt。
            .ignoresSafeArea([.container, .keyboard])
    }

    // MARK: 横幅

    private var recoveryBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.counterclockwise.circle.fill")
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("恢复了未保存的更改")
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 0)
            Button("关闭提示", systemImage: "xmark") { session.dismissRecoveryNotice() }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 640)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// iCloud 整块冻结横幅（R11 拟稿，待作者按九1确认）：
    /// 不正常时提示 iCloud 不可用（有改动可另存副本）；恢复后切换为「iCloud已恢复」并提供「重新载入」。
    private var frozenBanner: some View {
        let isRecovered = model.shared.isICloudRecoveredAwaitingReload || model.shared.iCloudFreeze.isUsable
        let isReloading = model.shared.isReloadingFrozenICloud
        let wording = DocumentBannerWording.frozen(
            hasUnsavedChanges: session.hasUnsavedChanges,
            isRecovered: isRecovered,
            recoveryKind: model.shared.iCloudRecoveryKind,
            showsRecoveryNotice: session.showsRecoveryNotice
        )
        let tint: Color = isRecovered ? .blue : .orange
        let symbol = isRecovered ? "arrow.clockwise.icloud.fill" : "icloud.slash.fill"
        return BannerCard(tint: tint, symbol: symbol) {
            Text(wording.title)
                .font(.subheadline.weight(.semibold))
            Text(wording.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } actions: {
            if session.hasUnsavedChanges {
                Button("另存副本") {
                    Task { await model.saveLocalCopy(of: session, beforeLeaving: false) }
                }
                .buttonStyle(.bordered)
            }
            if isRecovered {
                Button {
                    Task { await model.shared.reloadFrozenICloudSessions() }
                } label: {
                    if isReloading {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("重新载入")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.shared.isICloudReloadDisabled)
            }
        }
    }

    /// 和原件断开了（修复重构计划 1B、R6）：标题和说明按原因取（`DocumentBannerWording`）。
    /// 若外部移动给出且在工作区索引内仍可找到新位置，额外显示「打开新位置」。
    private func detachedBanner(_ detachment: DocumentSession.Detachment) -> some View {
        let isMoved = detachment == .deletedRemotely && session.movedToURL != nil
        let canOpenNew = isMoved && model.movedLocationPath(for: session) != nil
        let wording = DocumentBannerWording.detached(
            detachment,
            movedToNewLocation: isMoved,
            canOpenNewLocation: canOpenNew
        )
        let symbol = isMoved ? "folder.badge.questionmark" : "doc.badge.ellipsis"
        return BannerCard(tint: .red, symbol: symbol) {
            Text(session.showsRecoveryNotice ? "恢复了未保存的更改" : wording.title)
                .font(.subheadline.weight(.semibold))
            Text(session.showsRecoveryNotice ? "原文件不可用。请另存副本，或关闭标签页放弃更改。" : wording.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } actions: {
            if canOpenNew {
                Button("打开新位置") {
                    model.openMovedDocument(from: tabID, sessionID: session.id)
                }
                .buttonStyle(.bordered)
            }
            Button("另存副本") {
                Task { await model.saveLocalCopy(of: session, beforeLeaving: false) }
            }
            .buttonStyle(.bordered)
            Button("关闭标签页", role: .destructive) {
                model.closeDetachedDocumentTab(tabID, sessionID: session.id)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var externalConflictBanner: some View {
        let wording = DocumentBannerWording.externalConflict
        return BannerCard(tint: .orange, symbol: "exclamationmark.triangle.fill", hasMenu: !session.conflictVersions.isEmpty) {
            Text(session.showsRecoveryNotice ? "恢复了未保存的更改" : wording.title)
                .font(.subheadline.weight(.semibold))
            Text(session.showsRecoveryNotice ? "原文件已在别处更改。解决冲突后可继续编辑。" : wording.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } actions: {
            if !session.conflictVersions.isEmpty {
                Menu("选择版本") {
                    ForEach(session.conflictVersions, id: \.url) { version in
                        Button(versionTitle(version)) {
                            Task {
                                await session.resolveConflict(using: version)
                                model.store.requestRescan()
                            }
                        }
                    }
                }
                .buttonStyle(.bordered)
            }
            Button("重新载入…") {
                model.ask(.conflictReload(PendingDocumentAction(
                    path: path, sessionID: session.id, revision: session.mutationRevision
                )))
            }
            .buttonStyle(.bordered)
            Button("保留我的版本") {
                Task {
                    await session.resolveConflictByKeepingLocal()
                    // 冲突副本是新文件，重新扫描后才出现在文件列表里
                    model.store.requestRescan()
                }
            }
            .buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    private var readOnlyBanner: some View {
        let wording = DocumentBannerWording.readOnly(session.encoding)
        let text = Group {
            Text(wording.title)
                .font(.subheadline.weight(.semibold))
            Text(wording.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if session.encoding.isSelectable {
            let isSure = session.encoding.legacyName != nil
            BannerCard(tint: isSure ? .blue : .orange, symbol: isSure ? "lock.fill" : "exclamationmark.triangle.fill", hasMenu: true) { text } actions: {
                EncodingMenu(session: session)
                if session.encoding.shownAs != nil {
                    Button("转为UTF-8并编辑…") {
                        model.ask(.utf8Convert(PendingDocumentAction(
                            path: path, sessionID: session.id, revision: session.mutationRevision, shownText: session.textRevision
                        )))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!session.canChooseEncoding)
                }
            }
        } else {
            BannerCard(tint: .orange, symbol: "exclamationmark.triangle.fill") { text } actions: { EmptyView() }
        }
    }

    private var previewCrashedBanner: some View {
        BannerCard(tint: .red, symbol: "exclamationmark.octagon.fill") {
            Text("预览多次意外退出")
                .font(.subheadline.weight(.semibold))
            Text("这篇文稿可能太大或包含无法显示的内容。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } actions: {
            Button("重新载入") {
                previewActions.reload?()
            }
            .buttonStyle(.bordered)
        }
    }

    private func versionTitle(_ version: NSFileVersion) -> String {
        let device = version.localizedNameOfSavingComputer ?? "另一台设备"
        if let date = version.modificationDate {
            return "\(device)：\(date.formatted(date: .abbreviated, time: .shortened))"
        }
        return device
    }
}

/// 非冻结页（起始页或本地文稿）上的应用级 iCloud 恢复横幅，带一键「重新载入」。
struct ICloudRecoveryBannerView: View {
    @Environment(WindowModel.self) private var model

    private var message: String {
        model.shared.iCloudRecoveryKind == .accountChanged
            ? "Apple账户已切换。轻点“重新载入”以更新iCloud文稿和文件列表。"
            : "轻点“重新载入”以恢复iCloud文稿和文件列表。"
    }

    var body: some View {
        BannerCard(tint: .blue, symbol: "arrow.clockwise.icloud.fill") {
            Text("iCloud已恢复")
                .font(.subheadline.weight(.semibold))
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } actions: {
            Button {
                Task { await model.shared.reloadFrozenICloudSessions() }
            } label: {
                if model.shared.isReloadingFrozenICloud {
                    ProgressView().controlSize(.mini)
                } else {
                    Text("重新载入")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.shared.isICloudReloadDisabled)
        }
    }
}

/// 文稿页自己的提示卡片和「正在保存…」占了多高（连下面的空隙），报给外壳：轻提示排在它们下面。这一页不在了，自己变回 0。
nonisolated struct PageCardInset: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// 文稿页顶部的提示卡片：标题、说明、操作按钮。`onClose` 给了就在右上角放关闭按钮。
struct BannerCard<Content: View, Actions: View>: View {
    let tint: Color
    let symbol: String
    /// 卡片上有菜单。菜单弹出来盖着卡片的那一截，在可交互的玻璃上点不中，所以这种卡片按下去没有响应
    var hasMenu = false
    var onClose: (() -> Void)?
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    content
                }
                Spacer(minLength: 0)
                if let onClose {
                    Button("关闭提示", systemImage: "xmark", action: onClose)
                        .labelStyle(.iconOnly)
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.circle)
                        .tint(.secondary)
                        .controlSize(.small)
                }
            }
            if Actions.self != EmptyView.self {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        actions
                    }
                    VStack(alignment: .trailing, spacing: 8) {
                        actions
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .controlSize(.small)
            }
        }
        // 和顶栏封顶在同一档：再大，横屏手机上一张卡片比屏幕还高，按钮够不着
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(14)
        .frame(maxWidth: 640)
        .glassEffect(hasMenu ? .regular : .regular.interactive(), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}
