// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 响应式纯 SwiftUI 主外壳（ADR-006 / docs/safari-tabs.md）：
//   · 严格按 horizontalSizeClass / verticalSizeClass 与容器实际几何尺寸布局，不读取 userInterfaceIdiom 或 UIScreen.main；
//   · 全屏穿透滚动：正文、预览和起始页从屏幕顶边滚到底边，顶部地址栏与底部液态玻璃栏悬浮覆盖，文字可在两道玻璃下方平滑滚动；
//   · Safari 式自动收起：向下滚动时顶栏收成极简文件名小胶囊、底栏平滑下潜；向上滚动、回到顶部、点小胶囊或呼出键盘立刻恢复；
//   · 屏幕边缘跟手侧滑即时生效，切页/总览自动抓取真实页面截图。

import MarkdownCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct OverviewHeroPayload {
    let tab: BrowserTab
    let snapshot: UIImage?
    var cardRect: CGRect
    let cardCornerRadius: CGFloat
    let virtualWidth: CGFloat
}

struct WorkspaceShell: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var rootSize: CGSize = .zero
    @State private var detailFullFrame: CGRect = .zero

    // Safari 标签页总览缩放动画状态机
    @State private var isOverviewMounted = false
    @State private var overviewProgress: CGFloat = 0
    @State private var overviewHero: OverviewHeroPayload?
    @State private var heroAtCard = false
    @State private var heroOpacity: CGFloat = 1
    @State private var awaitingOpeningCardID: UUID?
    @State private var overviewCardFrames: [UUID: CGRect] = [:]
    @State private var overviewTransitionToken = 0

    private var usesSplitSidebar: Bool {
        horizontalSizeClass == .regular
    }

    private var isWideChrome: Bool {
        usesSplitSidebar || verticalSizeClass == .compact
    }

    private func prefersSideBySideSidebar(isLandscape: Bool) -> Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular && isLandscape
    }

    var body: some View {
        @Bindable var model = model

        GeometryReader { geometry in
            let isLandscape = geometry.size.width > geometry.size.height
            let sideBySide = prefersSideBySideSidebar(isLandscape: isLandscape)

            ZStack {
                Group {
                    if usesSplitSidebar {
                        regularSplitShell(sideBySide: sideBySide)
                    } else {
                        compactShell
                    }
                }
                .scaleEffect(1.0 - 0.055 * overviewProgress)
                .allowsHitTesting(!isOverviewMounted)

                if isOverviewMounted {
                    TabOverviewView(
                        hiddenCardID: overviewHero?.tab.id,
                        onSelectTab: { tabID, cardFrame in
                            dismissOverviewWithZoom(to: tabID, cardFrame: cardFrame)
                        },
                        onDismiss: { cardFrame in
                            dismissOverviewWithZoom(to: model.selectedID, cardFrame: cardFrame)
                        },
                        onNewTab: {
                            dismissOverviewWithAction {
                                model.newTab(animated: false)
                            }
                        },
                        onCloseAllTabs: {
                            dismissOverviewWithAction {
                                model.closeAllTabs()
                            }
                        },
                        onReopenClosedTab: { closedID in
                            dismissOverviewWithAction {
                                model.reopenClosedTab(closedID, animated: false)
                            }
                        },
                        onCardFrameChanged: { tabID, rect in
                            overviewCardFrames[tabID] = rect
                            handleReportedCardFrame(tabID: tabID, rect: rect)
                        }
                    )
                    .opacity(overviewProgress)
                    .scaleEffect(0.94 + 0.06 * overviewProgress)
                    .zIndex(50)
                }

                if let hero = overviewHero {
                    OverviewHeroOverlay(
                        hero: hero,
                        fullRect: effectiveFullRect(in: geometry.size),
                        isAtCard: heroAtCard,
                        heroOpacity: heroOpacity
                    )
                    .allowsHitTesting(false)
                    .zIndex(60)
                }

                if let toast = model.toastMessage, !model.showsFileTreeSheet {
                    VStack {
                        ToastPill(message: toast)
                            .padding(.top, isWideChrome ? 64 : 66)
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .zIndex(80)
                }
            }
            .coordinateSpace(name: "workspaceRoot")
            .onAppear {
                rootSize = geometry.size
            }
            .onChange(of: geometry.size) { _, newSize in
                rootSize = newSize
            }
            .onChange(of: model.showsOverview) { _, wantsOverview in
                if wantsOverview {
                    beginOverviewOpeningAnimation()
                } else if isOverviewMounted {
                    dismissOverviewWithAction {}
                }
            }
            .animation(.snappy(duration: 0.24), value: model.toastMessage)
            .onChange(of: sideBySide) { _, tile in
                guard usesSplitSidebar else { return }
                withAnimation(.snappy(duration: 0.25)) {
                    columnVisibility = tile ? .all : .detailOnly
                }
            }
            .task {
                guard usesSplitSidebar else { return }
                columnVisibility = sideBySide ? .all : .detailOnly
            }
            .onChange(of: model.revealSidebarRequestID) { _, _ in
                guard usesSplitSidebar else { return }
                if !sideBySide { model.dismissKeyboard() }
                withAnimation(.snappy(duration: 0.25)) {
                    columnVisibility = .all
                }
            }
            .onChange(of: model.overlayAutoDismissID) { _, _ in
                if usesSplitSidebar && !sideBySide && columnVisibility == .all {
                    withAnimation(.snappy(duration: 0.25)) {
                        columnVisibility = .detailOnly
                    }
                }
            }
        }
        .sheet(isPresented: $model.showsFileTreeSheet) {
            FileTreePanel(isSheet: true) {
                model.showsFileTreeSheet = false
            }
            .environment(model)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .background {
            Color.clear
                .sheet(item: Binding<ActiveSheet?>(
                    get: { model.showsFileTreeSheet ? nil : model.activeSheet },
                    set: { if !model.showsFileTreeSheet { model.activeSheet = $0 } }
                )) { sheet in
                    SheetRouter(sheet: sheet)
                        .environment(model)
                }
        }
        .background {
            Color.clear
                .fileImporter(
                    isPresented: Binding(
                        get: { !model.showsFileTreeSheet && model.isPresentingFolderImporter },
                        set: { newValue in
                            if !newValue && !model.showsFileTreeSheet {
                                model.isPresentingFolderImporter = false
                            }
                        }
                    ),
                    allowedContentTypes: [.folder],
                    allowsMultipleSelection: false,
                    onCompletion: { result in
                        model.handleFolderImporterResult(result)
                    },
                    onCancellation: {
                        model.handleFolderImporterCancelled()
                    }
                )
        }
        .alert(
            "即将打开外部链接",
            isPresented: Binding(
                get: { model.pendingExternalURL != nil },
                set: { if !$0 { model.pendingExternalURL = nil } }
            )
        ) {
            Button("取消", role: .cancel) {
                model.pendingExternalURL = nil
            }
            Button("打开链接") {
                if let url = model.pendingExternalURL {
                    model.pendingExternalURL = nil
                    model.confirmOpenExternalURL(url)
                }
            }
        } message: {
            if let url = model.pendingExternalURL {
                Text("将离开斟酌并在外部打开：\n\(url.absoluteString)")
            }
        }
        .alert(
            "找不到目标文稿",
            isPresented: Binding(
                get: { model.pendingMissingLocalLink != nil },
                set: { if !$0 { model.pendingMissingLocalLink = nil } }
            )
        ) {
            if let suggested = model.pendingMissingLocalLink?.suggestedPath {
                Button("新建并打开") {
                    model.pendingMissingLocalLink = nil
                    model.createDocumentAtFullPath(suggested)
                }
            }
            Button("好", role: .cancel) {
                model.pendingMissingLocalLink = nil
            }
        } message: {
            if let missing = model.pendingMissingLocalLink {
                Text("本地链接“\(missing.rawLink)”指向的文稿不存在或已被移动。")
            }
        }
    }

    @ViewBuilder
    private func regularSplitShell(sideBySide: Bool) -> some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            FileTreePanel(isSheet: false, onDismiss: nil)
                .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 350)
                .toolbar(.hidden, for: .navigationBar)
        } detail: {
            TabDetailWorkspace(
                isRegularWidth: true,
                isWideChrome: true,
                onToggleSidebar: { toggleRegularSidebar(sideBySide: sideBySide) },
                onDetailFrameChanged: { detailFullFrame = $0 }
            )
            .toolbar(.hidden, for: .navigationBar)
        }
        .modifier(AdaptiveSplitStyle(isSideBySide: sideBySide))
    }

    private func toggleRegularSidebar(sideBySide: Bool) {
        let opening = (columnVisibility == .detailOnly) || (!sideBySide && columnVisibility == .automatic)
        if opening && !sideBySide {
            model.dismissKeyboard()
        }
        withAnimation(.snappy(duration: 0.25)) {
            columnVisibility = opening ? .all : .detailOnly
        }
    }

    private var compactShell: some View {
        TabDetailWorkspace(
            isRegularWidth: usesSplitSidebar,
            isWideChrome: isWideChrome,
            onToggleSidebar: { model.showsFileTreeSheet = true },
            onDetailFrameChanged: { detailFullFrame = $0 }
        )
    }

    // MARK: - Safari 标签页总览缩放动画协调

    private func effectiveFullRect(in fallbackSize: CGSize) -> CGRect {
        if detailFullFrame.width > 40 && detailFullFrame.height > 40 {
            return detailFullFrame
        }
        return CGRect(origin: .zero, size: fallbackSize)
    }

    private func fallbackCenteredCardRect(in size: CGSize, aspect: CGFloat) -> CGRect {
        let w = max(120, min(size.width * 0.44, 240))
        let h = max(100, w / max(aspect, 0.4))
        return CGRect(
            x: (size.width - w) * 0.5,
            y: max(60, (size.height - h) * 0.44),
            width: w,
            height: h
        )
    }

    private func beginOverviewOpeningAnimation() {
        overviewTransitionToken += 1
        let token = overviewTransitionToken
        overviewCardFrames.removeAll()

        let activeTab = model.currentTab
        let metrics = TabOverviewView.layoutMetrics(
            for: rootSize,
            isRegular: usesSplitSidebar,
            isCompactHeight: verticalSizeClass == .compact
        )
        let snapshot = usableTabSnapshot(
            for: activeTab.id,
            snapshots: model.tabSnapshots,
            targetIsLandscape: metrics.isLandscape
        )
        let fallbackRect = fallbackCenteredCardRect(in: rootSize, aspect: metrics.aspectRatio)

        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            heroAtCard = false
            heroOpacity = 1
            overviewProgress = 0
            awaitingOpeningCardID = activeTab.id
            overviewHero = OverviewHeroPayload(
                tab: activeTab,
                snapshot: snapshot,
                cardRect: fallbackRect,
                cardCornerRadius: metrics.isLandscape ? 18 : 22,
                virtualWidth: metrics.virtualWidth
            )
            isOverviewMounted = true
        }

        // 若目标卡片在一帧内未在视口中回报精确坐标，按兜底位置立刻起飞避免卡顿
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) {
            guard overviewTransitionToken == token, awaitingOpeningCardID != nil else { return }
            awaitingOpeningCardID = nil
            launchOpeningHeroFlight(token: token)
        }
    }

    private func handleReportedCardFrame(tabID: UUID, rect: CGRect) {
        guard awaitingOpeningCardID == tabID else { return }
        let token = overviewTransitionToken
        awaitingOpeningCardID = nil

        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            overviewHero?.cardRect = rect
        }

        DispatchQueue.main.async {
            guard overviewTransitionToken == token else { return }
            launchOpeningHeroFlight(token: token)
        }
    }

    private func launchOpeningHeroFlight(token: Int) {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            heroAtCard = true
            overviewProgress = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
            guard overviewTransitionToken == token else { return }
            overviewHero = nil
        }
    }

    private func dismissOverviewWithZoom(to tabID: UUID, cardFrame: CGRect?) {
        overviewTransitionToken += 1
        let token = overviewTransitionToken
        awaitingOpeningCardID = nil

        let targetTab = model.tabs.first(where: { $0.id == tabID }) ?? model.currentTab
        let metrics = TabOverviewView.layoutMetrics(
            for: rootSize,
            isRegular: usesSplitSidebar,
            isCompactHeight: verticalSizeClass == .compact
        )
        let candidateRect = cardFrame ?? overviewCardFrames[targetTab.id]
        let isCardVisible = candidateRect.map {
            $0.width > 24 && $0.height > 24 && $0.maxY > -40 && $0.minY < rootSize.height + 40
        } ?? false

        model.selectTab(targetTab.id, animated: false)

        guard isCardVisible, let sourceRect = candidateRect else {
            dismissOverviewWithAction {}
            return
        }

        let snapshot = usableTabSnapshot(
            for: targetTab.id,
            snapshots: model.tabSnapshots,
            targetIsLandscape: metrics.isLandscape
        )

        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            heroAtCard = true
            heroOpacity = 1
            overviewHero = OverviewHeroPayload(
                tab: targetTab,
                snapshot: snapshot,
                cardRect: sourceRect,
                cardCornerRadius: metrics.isLandscape ? 18 : 22,
                virtualWidth: metrics.virtualWidth
            )
        }

        DispatchQueue.main.async {
            guard overviewTransitionToken == token else { return }
            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                heroAtCard = false
                overviewProgress = 0
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard overviewTransitionToken == token else { return }
            withAnimation(.easeOut(duration: 0.09)) {
                heroOpacity = 0
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard overviewTransitionToken == token else { return }
            overviewHero = nil
            isOverviewMounted = false
            if model.showsOverview {
                model.showsOverview = false
            }
        }
    }

    private func dismissOverviewWithAction(_ action: () -> Void) {
        overviewTransitionToken += 1
        let token = overviewTransitionToken
        awaitingOpeningCardID = nil
        overviewHero = nil
        action()

        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
            overviewProgress = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.29) {
            guard overviewTransitionToken == token else { return }
            isOverviewMounted = false
            if model.showsOverview {
                model.showsOverview = false
            }
        }
    }
}

private struct OverviewHeroOverlay: View {
    let hero: OverviewHeroPayload
    let fullRect: CGRect
    let isAtCard: Bool
    let heroOpacity: CGFloat

    var body: some View {
        let rect = isAtCard ? hero.cardRect : fullRect
        let radius: CGFloat = isAtCard ? hero.cardCornerRadius : 0
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        Color.clear
            .overlay(alignment: .topLeading) {
                Color(.systemBackground)
                    .overlay(alignment: .top) {
                        if let image = hero.snapshot {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                        } else {
                            TabThumbnailPreview(tab: hero.tab, virtualWidth: hero.virtualWidth)
                        }
                    }
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(
                            Color.accentColor.opacity(isAtCard ? 0.9 : 0),
                            lineWidth: isAtCard ? 2 : 0
                        )
                    }
                    .shadow(
                        color: .black.opacity(isAtCard ? 0.22 : 0.08),
                        radius: isAtCard ? 14 : 6,
                        y: isAtCard ? 6 : 2
                    )
                    .frame(width: max(1, rect.width), height: max(1, rect.height))
                    .offset(x: rect.minX, y: rect.minY)
                    .opacity(heroOpacity)
            }
    }
}

private struct AdaptiveSplitStyle: ViewModifier {
    let isSideBySide: Bool

    func body(content: Content) -> some View {
        if isSideBySide {
            content.navigationSplitViewStyle(.balanced)
        } else {
            content.navigationSplitViewStyle(.prominentDetail)
        }
    }
}

// MARK: - 详情工作区（全屏穿透滚动 + Safari 自动收起悬浮玻璃栏）

private struct TabDetailWorkspace: View {
    let isRegularWidth: Bool
    let isWideChrome: Bool
    let onToggleSidebar: () -> Void
    let onDetailFrameChanged: (CGRect) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var edgeDragOffset: CGFloat = 0
    @State private var isEdgeDragging = false
    @State private var isKeyboardVisible = false
    @State private var isChromeMinimized = false
    @State private var scrollAccumulator: CGFloat = 0

    // 方向性标签页切换动画状态（不影响保活的 EditorViewController）
    @State private var switchOutgoingSnapshot: UIImage?
    @State private var switchProgress: CGFloat = 1
    @State private var switchDirection: CGFloat = 1
    @State private var switchAnimationToken = 0

    private var shouldShowTabStrip: Bool {
        guard isWideChrome, !model.isAddressEditing else { return false }
        return model.alwaysShowTabStripOnWide || model.tabs.count >= 2
    }

    private var shouldShowBottomBar: Bool {
        !isWideChrome && !model.isAddressEditing && !isKeyboardVisible
    }

    private var effectiveMinimized: Bool {
        isChromeMinimized && !model.isAddressEditing && !isKeyboardVisible && model.currentDocument != nil
    }

    private var expandedTopChromeInset: CGFloat {
        if isWideChrome {
            return shouldShowTabStrip ? 98 : 54
        }
        return 56
    }

    private var expandedBottomChromeInset: CGFloat {
        isWideChrome ? 20 : 72
    }

    private var rootBackground: Color {
        if colorScheme == .dark && model.editorPreferences.usesOLEDBlack {
            return .black
        }
        return Color(.systemBackground)
    }

    var body: some View {
        GeometryReader { containerGeo in
            let width = max(containerGeo.size.width, 1)
            let isLandscape = containerGeo.size.width > containerGeo.size.height
            let topSafe = containerGeo.safeAreaInsets.top
            let bottomSafe = containerGeo.safeAreaInsets.bottom
            let progress = min(1, abs(edgeDragOffset) / width)

            ZStack {
                // 底层全屏内容（不裁切顶部与底部，文字流畅滚到两道液态玻璃下方）
                ZStack {
                    if edgeDragOffset > 0, let prevPage = model.previousTrailPage {
                        trailPreviewView(
                            for: prevPage,
                            topInset: expandedTopChromeInset,
                            bottomInset: expandedBottomChromeInset,
                            topSafeArea: topSafe,
                            bottomSafeArea: bottomSafe
                        )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .offset(x: -width * 0.25 * (1 - progress))
                            .overlay(Color.black.opacity(0.14 * (1 - progress)).allowsHitTesting(false))
                            .allowsHitTesting(false)
                    } else if edgeDragOffset < 0, let nextPage = model.nextTrailPage {
                        trailPreviewView(
                            for: nextPage,
                            topInset: expandedTopChromeInset,
                            bottomInset: expandedBottomChromeInset,
                            topSafeArea: topSafe,
                            bottomSafeArea: bottomSafe
                        )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .offset(x: width * 0.25 * (1 - progress))
                            .overlay(Color.black.opacity(0.14 * (1 - progress)).allowsHitTesting(false))
                            .allowsHitTesting(false)
                    }

                    // 当前页不强加销毁式 .id，交由 DocumentTabView + EditorHostView 切换保活子控制器
                    currentPageView(
                        for: model.currentPage,
                        tabID: model.selectedID,
                        topInset: expandedTopChromeInset,
                        bottomInset: expandedBottomChromeInset,
                        topSafeArea: topSafe,
                        bottomSafeArea: bottomSafe
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        TabSnapshotProbe { capture in
                            model.captureActiveTabSnapshotHandler = capture
                        }
                    }
                    .offset(x: edgeDragOffset + (switchOutgoingSnapshot != nil ? switchDirection * width * 0.16 * (1 - switchProgress) : 0))
                    .scaleEffect(switchOutgoingSnapshot != nil ? (0.985 + 0.015 * switchProgress) : 1.0)
                    .opacity(switchOutgoingSnapshot != nil ? (0.35 + 0.65 * switchProgress) : 1.0)
                    .shadow(
                        color: .black.opacity(edgeDragOffset == 0 ? 0 : 0.16 * (1 - progress * 0.5)),
                        radius: 14,
                        x: edgeDragOffset > 0 ? -4 : 4
                    )

                    if let outgoing = switchOutgoingSnapshot {
                        Color.clear
                            .ignoresSafeArea()
                            .overlay {
                                Image(uiImage: outgoing)
                                    .resizable()
                                    .scaledToFill()
                            }
                            .clipped()
                            .offset(x: -switchDirection * width * 0.22 * switchProgress)
                            .scaleEffect(1.0 - 0.03 * switchProgress)
                            .opacity(1.0 - switchProgress)
                            .allowsHitTesting(false)
                    }

                    if model.isAddressEditing {
                        QuickOpenOverlay(
                            isRegularWidth: isRegularWidth,
                            topChromeInset: expandedTopChromeInset
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    Color.clear
                        .ignoresSafeArea()
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .named("workspaceRoot"))
                        } action: { rect in
                            if rect.width > 40 && rect.height > 40 {
                                onDetailFrameChanged(rect)
                            }
                        }
                }

                // 顶部悬浮液态玻璃栏（Safari 式自动收起 / 展开）
                VStack(spacing: 0) {
                    topChromeContainer
                    Spacer(minLength: 0)
                }
                .zIndex(20)

                // 底部悬浮 Safari 式窄圆角液态玻璃栏（贴近屏幕底部指示条，文字从其下方穿透）
                if shouldShowBottomBar {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        BottomActionBar(isRegularWidth: isRegularWidth)
                            .frame(maxWidth: 312)
                            .padding(.horizontal, 26)
                            .padding(.bottom, max(12, bottomSafe - 18))
                            .offset(y: effectiveMinimized ? 96 : 0)
                            .opacity(effectiveMinimized ? 0 : 1)
                            .allowsHitTesting(!effectiveMinimized)
                    }
                    .ignoresSafeArea(.container, edges: .bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(20)
                }
            }
            .background(rootBackground.ignoresSafeArea())
            .background {
                ScreenEdgeSwipeInstaller(
                    canSwipeBack: model.canGoBackAlongTrail && !model.showsOverview && !model.showsFileTreeSheet,
                    canSwipeForward: model.currentTab.canGoForwardInHistory && !model.isAddressEditing && !model.showsOverview && !model.showsFileTreeSheet,
                    onBegan: {
                        model.dismissKeyboard()
                        restoreChrome()
                        isEdgeDragging = true
                    },
                    onChanged: { edgeDragOffset = $0 },
                    onEnded: { tx, vx in handleEdgeSwipeEnd(translationX: tx, velocityX: vx, width: width) }
                )
            }
            .animation(.easeInOut(duration: 0.22), value: model.isAddressEditing)
            .animation(.snappy(duration: 0.24), value: shouldShowTabStrip)
            .animation(.easeInOut(duration: 0.2), value: shouldShowBottomBar)
            .animation(.snappy(duration: 0.26), value: effectiveMinimized)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                if !model.isAddressEditing {
                    isKeyboardVisible = true
                    restoreChrome()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                isKeyboardVisible = false
            }
            .onChange(of: model.selectedID) { _, _ in
                restoreChrome()
                scheduleSnapshotRefresh()
            }
            .onChange(of: model.currentPage) { _, _ in
                restoreChrome()
                scheduleSnapshotRefresh()
            }
            .onChange(of: model.currentDisplay) { _, _ in
                restoreChrome()
                scheduleSnapshotRefresh()
            }
            .onChange(of: isLandscape) { _, _ in
                scheduleSnapshotRefresh()
            }
            .onChange(of: model.tabSwitchAnimation) { _, req in
                guard let req else { return }
                runTabSwitchAnimation(req)
            }
        }
    }

    private func runTabSwitchAnimation(_ req: TabSwitchAnimationRequest) {
        guard let outgoing = req.outgoingSnapshot else { return }
        switchAnimationToken = req.token

        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            switchOutgoingSnapshot = outgoing
            switchDirection = req.direction
            switchProgress = 0
        }

        withAnimation(.spring(response: 0.30, dampingFraction: 0.90)) {
            switchProgress = 1
        }

        let token = req.token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
            guard switchAnimationToken == token else { return }
            switchOutgoingSnapshot = nil
        }
    }

    private func handleScrollChromeUpdate(deltaY: CGFloat, isAtTop: Bool) {
        guard !model.isAddressEditing, !isKeyboardVisible, model.currentDocument != nil else { return }
        if isAtTop {
            scrollAccumulator = 0
            if isChromeMinimized {
                withAnimation(.snappy(duration: 0.26)) { isChromeMinimized = false }
            }
            return
        }
        // 反向滚动时重置累计量
        if (deltaY > 0 && scrollAccumulator < 0) || (deltaY < 0 && scrollAccumulator > 0) {
            scrollAccumulator = 0
        }
        scrollAccumulator += deltaY

        if !isChromeMinimized && scrollAccumulator > 34 {
            scrollAccumulator = 0
            withAnimation(.snappy(duration: 0.26)) { isChromeMinimized = true }
        } else if isChromeMinimized && scrollAccumulator < -16 {
            scrollAccumulator = 0
            withAnimation(.snappy(duration: 0.24)) { isChromeMinimized = false }
        }
    }

    private func restoreChrome() {
        scrollAccumulator = 0
        if isChromeMinimized {
            withAnimation(.snappy(duration: 0.24)) { isChromeMinimized = false }
        }
    }

    private func scheduleSnapshotRefresh() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if !model.showsOverview {
                model.captureCurrentTabSnapshot()
            }
        }
    }

    private func handleEdgeSwipeEnd(translationX: CGFloat, velocityX: CGFloat, width: CGFloat) {
        let shouldCommitBack = translationX > 0 && (translationX > width * 0.26 || velocityX > 420)
        let shouldCommitForward = translationX < 0 && (-translationX > width * 0.26 || velocityX < -420)

        if shouldCommitBack && model.canGoBackAlongTrail {
            if model.isAddressEditing {
                isEdgeDragging = false
                edgeDragOffset = 0
                model.endAddressEditing()
                return
            }
            withAnimation(.easeOut(duration: 0.16)) { edgeDragOffset = width }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    model.goBackAlongTrail()
                    edgeDragOffset = 0
                    isEdgeDragging = false
                }
            }
        } else if shouldCommitForward && model.currentTab.canGoForwardInHistory {
            withAnimation(.easeOut(duration: 0.16)) { edgeDragOffset = -width }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    model.goForwardAlongTrail()
                    edgeDragOffset = 0
                    isEdgeDragging = false
                }
            }
        } else {
            withAnimation(.snappy(duration: 0.24)) { edgeDragOffset = 0 }
            isEdgeDragging = false
        }
    }

    @ViewBuilder
    private var topChromeContainer: some View {
        if effectiveMinimized {
            MinimizedAddressPill(onRestore: restoreChrome)
                .padding(.top, 2)
                .transition(.move(edge: .top).combined(with: .opacity))
        } else {
            VStack(spacing: 6) {
                if isWideChrome {
                    WideTopBar(isRegularWidth: isRegularWidth, onToggleSidebar: onToggleSidebar)
                } else {
                    CompactTopBar(isRegularWidth: isRegularWidth, onOpenFileTree: onToggleSidebar)
                }

                if shouldShowTabStrip {
                    TabStripView()
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 4)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func currentPageView(
        for page: TabPage,
        tabID: UUID,
        topInset: CGFloat,
        bottomInset: CGFloat,
        topSafeArea: CGFloat,
        bottomSafeArea: CGFloat
    ) -> some View {
        switch page {
        case .startPage:
            StartPageView(
                isRegularWidth: isRegularWidth,
                chromeTopInset: topInset,
                chromeBottomInset: bottomInset,
                topSafeArea: topSafeArea,
                bottomSafeArea: bottomSafeArea
            )
        case .document(let path):
            DocumentTabView(
                tabID: tabID,
                path: path,
                chromeTopInset: topInset,
                chromeBottomInset: bottomInset,
                topSafeArea: topSafeArea,
                bottomSafeArea: bottomSafeArea,
                onScrollChromeUpdate: handleScrollChromeUpdate
            )
        }
    }

    /// 边缘拖拽过程中底层的轻量预览（不抢占真实的保活 EditorViewController 视图层级）。
    @ViewBuilder
    private func trailPreviewView(
        for page: TabPage,
        topInset: CGFloat,
        bottomInset: CGFloat,
        topSafeArea: CGFloat,
        bottomSafeArea: CGFloat
    ) -> some View {
        switch page {
        case .startPage:
            StartPageView(
                isRegularWidth: isRegularWidth,
                chromeTopInset: topInset,
                chromeBottomInset: bottomInset,
                topSafeArea: topSafeArea,
                bottomSafeArea: bottomSafeArea
            )
        case .document(let path):
            let text = model.sessions.existingSession(for: path)?.currentText ?? model.store.readTextFromDisk(at: path) ?? ""
            ScrollView {
                Text(String(text.prefix(1800)))
                    .font(.body)
                    .frame(maxWidth: 700, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.top, topSafeArea + topInset + 14)
                    .padding(.bottom, bottomSafeArea + bottomInset + 24)
                    .frame(maxWidth: .infinity)
            }
            .ignoresSafeArea(.container, edges: [.top, .bottom])
            .background(rootBackground.ignoresSafeArea())
        }
    }
}

// MARK: - 实时标签页截图桥接（截取当前内容容器真实界面，供总览展示）

private struct TabSnapshotProbe: UIViewRepresentable {
    let onReady: (@escaping () -> UIImage?) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onReady = onReady
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onReady = onReady
        uiView.registerCaptureIfPossible()
    }

    final class ProbeView: UIView {
        var onReady: ((@escaping () -> UIImage?) -> Void)?
        private var didRegister = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            registerCaptureIfPossible()
        }

        func registerCaptureIfPossible() {
            guard !didRegister, window != nil else { return }
            didRegister = true
            onReady? { [weak self] in
                self?.captureSnapshot()
            }
        }

        private func captureSnapshot() -> UIImage? {
            guard let target = bestCaptureTarget(),
                  target.bounds.width > 80,
                  target.bounds.height > 80
            else { return nil }
            let format = UIGraphicsImageRendererFormat()
            format.scale = min(max(traitCollection.displayScale, 1.0), 2.0)
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(bounds: target.bounds, format: format)
            return renderer.image { _ in
                target.drawHierarchy(in: target.bounds, afterScreenUpdates: false)
            }
        }

        private func bestCaptureTarget() -> UIView? {
            // 往上找到当前内容页容器（与自身尺寸匹配的最近超视图）
            var cursor = superview
            var best: UIView?
            while let view = cursor {
                if view.bounds.width > 120 && view.bounds.height > 120 {
                    best = view
                    if String(describing: type(of: view)).contains("Hosting") {
                        return view
                    }
                }
                cursor = view.superview
            }
            return best ?? window?.rootViewController?.view
        }
    }
}

// MARK: - 屏幕边缘跟手侧滑手势桥接（无延迟即时挂载）

private struct ScreenEdgeSwipeInstaller: UIViewRepresentable {
    let canSwipeBack: Bool
    let canSwipeForward: Bool
    let onBegan: () -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> EdgeHostProbeView {
        let view = EdgeHostProbeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onAttachHost = { [weak coordinator = context.coordinator] host in
            coordinator?.installRecognizers(on: host)
        }
        return view
    }

    func updateUIView(_ uiView: EdgeHostProbeView, context: Context) {
        context.coordinator.parent = self
        uiView.tryAttachNow()
        context.coordinator.updateEnabledState()
    }

    static func dismantleUIView(_ uiView: EdgeHostProbeView, coordinator: Coordinator) {
        coordinator.uninstallRecognizers()
    }

    final class EdgeHostProbeView: UIView {
        var onAttachHost: ((UIView) -> Void)?

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            tryAttachNow()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            tryAttachNow()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            tryAttachNow()
        }

        func tryAttachNow() {
            guard window != nil, let host = nearestHostingContainer() else { return }
            onAttachHost?(host)
        }

        private func nearestHostingContainer() -> UIView? {
            var cursor = superview
            var fallback: UIView?
            while let view = cursor {
                if String(describing: type(of: view)).contains("Hosting") {
                    return view
                }
                if view.bounds.width > 120 && view.bounds.height > 120 {
                    fallback = view
                }
                cursor = view.superview
            }
            return fallback ?? window?.rootViewController?.view
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: ScreenEdgeSwipeInstaller
        private weak var attachedView: UIView?
        private var leftEdge: UIScreenEdgePanGestureRecognizer?
        private var rightEdge: UIScreenEdgePanGestureRecognizer?
        private var detailLeadingPan: UIPanGestureRecognizer?

        init(_ parent: ScreenEdgeSwipeInstaller) {
            self.parent = parent
        }

        func installRecognizers(on host: UIView) {
            if attachedView === host { updateEnabledState(); return }
            uninstallRecognizers()

            let left = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
            left.edges = .left
            left.delegate = self

            let right = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
            right.edges = .right
            right.delegate = self

            let detailPan = UIPanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
            detailPan.delegate = self

            host.addGestureRecognizer(left)
            host.addGestureRecognizer(right)
            host.addGestureRecognizer(detailPan)
            attachedView = host
            leftEdge = left
            rightEdge = right
            detailLeadingPan = detailPan
            updateEnabledState()
        }

        func uninstallRecognizers() {
            if let host = attachedView {
                if let left = leftEdge { host.removeGestureRecognizer(left) }
                if let right = rightEdge { host.removeGestureRecognizer(right) }
                if let detailPan = detailLeadingPan { host.removeGestureRecognizer(detailPan) }
            }
            attachedView = nil
            leftEdge = nil
            rightEdge = nil
            detailLeadingPan = nil
        }

        func updateEnabledState() {
            leftEdge?.isEnabled = parent.canSwipeBack
            detailLeadingPan?.isEnabled = parent.canSwipeBack
            rightEdge?.isEnabled = parent.canSwipeForward
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let v = pan.velocity(in: view)
            let t = pan.translation(in: view)
            let horizontal = max(abs(v.x), abs(t.x))
            let vertical = max(abs(v.y), abs(t.y))
            guard horizontal >= vertical * 0.75 else { return false }

            if pan === leftEdge { return parent.canSwipeBack && (v.x > 0 || t.x > 0) }
            if pan === detailLeadingPan {
                let originInWindow = view.convert(CGPoint.zero, to: nil).x
                guard originInWindow > 20 else { return false }
                return parent.canSwipeBack && pan.location(in: view).x <= 32 && (v.x > 0 || t.x > 0)
            }
            if pan === rightEdge { return parent.canSwipeForward && (v.x < 0 || t.x < 0) }
            return false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if otherGestureRecognizer === leftEdge
                || otherGestureRecognizer === rightEdge
                || otherGestureRecognizer === detailLeadingPan
            {
                return false
            }
            guard otherGestureRecognizer is UIPanGestureRecognizer || otherGestureRecognizer is UISwipeGestureRecognizer else {
                return false
            }
            return (gestureRecognizer === leftEdge && parent.canSwipeBack)
                || (gestureRecognizer === detailLeadingPan && parent.canSwipeBack)
                || (gestureRecognizer === rightEdge && parent.canSwipeForward)
        }

        @objc private func handleEdgePan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            let tx = pan.translation(in: view).x
            let vx = pan.velocity(in: view).x
            let isBack = (pan === leftEdge || pan === detailLeadingPan)
            let clamped = isBack ? max(0, tx) : min(0, tx)

            switch pan.state {
            case .began:
                parent.onBegan()
                parent.onChanged(clamped)
            case .changed:
                parent.onChanged(clamped)
            case .ended, .cancelled, .failed:
                parent.onEnded(clamped, vx)
            default:
                break
            }
        }
    }
}

struct ToastPill: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .glassEffect(.regular, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }
}
