// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 响应式纯 SwiftUI 主外壳（ADR-006 / docs/safari-tabs.md）：
//   · 严格按 horizontalSizeClass / verticalSizeClass 与容器实际几何尺寸布局，不读取 userInterfaceIdiom 或 UIScreen.main；
//   · 横屏所有手机（含 compact × compact 小屏手机）均走原生 NavigationSplitView 浮层侧边栏，详情列还原真实 horizontalSizeClass 避免小屏强行并排预览；
//   · 窄屏竖屏顶栏由搜索栏占满，底栏支持类「地图」「查找」向上拖动调出原生液态玻璃文件浮层（并忽略键盘安全区杜绝收起键盘跳动）；
//   · 全屏穿透滚动：上下控制栏收起时同步拉长编辑区与预览区滚动条可移动区域；
//   · 标签页总览使用系统原生 .fullScreenCover + .navigationTransition(.zoom) 与纯内容截图（含起始页截图），零自绘过渡层。

import MarkdownCore
import SwiftUI
import UIKit

struct WorkspaceShell: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @Namespace private var overviewZoomNS
    @State private var columnVisibility: NavigationSplitViewVisibility = .detailOnly
    @State private var fileTreeDetent: PresentationDetent = .medium
    @State private var createNameText = ""

    private var isRealRegularWidth: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        @Bindable var model = model

        GeometryReader { geometry in
            let isLandscape = geometry.size.width > geometry.size.height
            let usesSplitSidebar = isRealRegularWidth || (verticalSizeClass == .compact && geometry.size.width >= 560)
            let isCompactLandscapeSidebar = !isRealRegularWidth && usesSplitSidebar
            let sideBySide = isRealRegularWidth && verticalSizeClass == .regular && isLandscape
            let isWideChrome = usesSplitSidebar || verticalSizeClass == .compact

            ZStack {
                if usesSplitSidebar {
                    regularSplitShell(
                        sideBySide: sideBySide,
                        isCompactLandscapeSidebar: isCompactLandscapeSidebar
                    )
                } else {
                    compactShell(isWideChrome: isWideChrome)
                }

                if let toast = model.toastMessage, !model.showsFileTreeSheet {
                    VStack {
                        ToastPill(message: toast)
                            .padding(.top, verticalSizeClass == .compact ? 66 : (isWideChrome ? 60 : 64))
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .zIndex(80)
                }
            }
            .animation(.snappy(duration: 0.24), value: model.toastMessage)
            .onChange(of: usesSplitSidebar) { _, splitEnabled in
                if splitEnabled {
                    model.showsFileTreeSheet = false
                    withAnimation(.snappy(duration: 0.25)) {
                        columnVisibility = sideBySide ? .all : .detailOnly
                    }
                } else {
                    columnVisibility = .detailOnly
                }
            }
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
            .onChange(of: model.revealImportedWorkspaceID) { _, _ in
                if usesSplitSidebar {
                    if !sideBySide { model.dismissKeyboard() }
                    withAnimation(.snappy(duration: 0.25)) {
                        columnVisibility = .all
                    }
                } else {
                    fileTreeDetent = .medium
                    model.showsFileTreeSheet = true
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
        .fullScreenCover(isPresented: $model.showsOverview) {
            TabOverviewView()
                .environment(model)
                .preferredColorScheme(model.editorPreferences.theme.colorScheme)
                .navigationTransition(.zoom(sourceID: "tabsOverviewSource", in: overviewZoomNS))
        }
        .sheet(isPresented: $model.showsFileTreeSheet) {
            FileTreePanel(isSheet: true, isRealRegularWidth: isRealRegularWidth) {
                model.showsFileTreeSheet = false
            }
            .environment(model)
            .preferredColorScheme(model.editorPreferences.theme.colorScheme)
            .presentationDetents([.medium, .large], selection: $fileTreeDetent)
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .background {
            Color.clear
                .sheet(item: Binding<ActiveSheet?>(
                    get: { model.showsFileTreeSheet ? nil : model.activeSheet },
                    set: { if !model.showsFileTreeSheet { model.activeSheet = $0 } }
                )) { sheet in
                    SheetRouter(sheet: sheet)
                        .environment(model)
                        .preferredColorScheme(model.editorPreferences.theme.colorScheme)
                }
        }
        .alert(
            model.createItemRequest?.kind == .folder ? "新建文件夹" : "新建文件",
            isPresented: Binding(
                get: { !model.showsFileTreeSheet && model.createItemRequest != nil },
                set: { if !$0 && !model.showsFileTreeSheet { model.createItemRequest = nil } }
            )
        ) {
            TextField(model.createItemRequest?.defaultName ?? "名称", text: $createNameText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("取消", role: .cancel) { model.createItemRequest = nil }
            Button("创建") {
                if let req = model.createItemRequest {
                    model.createItemRequest = nil
                    model.confirmCreateItem(req, inputName: createNameText)
                }
            }
        } message: {
            if let req = model.createItemRequest {
                Text("在“\(WorkspacePath.name(of: req.folder))”中创建，留空将使用“\(req.defaultName)”。")
            }
        }
        .onChange(of: model.createItemRequest) { _, req in
            if req != nil { createNameText = "" }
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
    private func regularSplitShell(sideBySide: Bool, isCompactLandscapeSidebar: Bool) -> some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            FileTreePanel(isSheet: false, isRealRegularWidth: isRealRegularWidth, onDismiss: nil)
                .navigationSplitViewColumnWidth(
                    min: isCompactLandscapeSidebar ? 230 : 250,
                    ideal: isCompactLandscapeSidebar ? 260 : 290,
                    max: isCompactLandscapeSidebar ? 300 : 350
                )
                .toolbar(.hidden, for: .navigationBar)
        } detail: {
            TabDetailWorkspace(
                usesSidebar: true,
                isRegularWidth: isRealRegularWidth,
                isWideChrome: true,
                overviewZoomNS: overviewZoomNS,
                onToggleSidebar: { toggleRegularSidebar(sideBySide: sideBySide) },
                onPullUpFileTree: { _ in toggleRegularSidebar(sideBySide: sideBySide) }
            )
            .environment(\.horizontalSizeClass, horizontalSizeClass)
            .toolbar(.hidden, for: .navigationBar)
        }
        // 小屏手机横屏（compact × compact）强制保持原生 NavigationSplitView 不折叠，滑出与 Pro Max / iPad 一致的浮层侧边栏
        .environment(\.horizontalSizeClass, .regular)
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

    private func compactShell(isWideChrome: Bool) -> some View {
        TabDetailWorkspace(
            usesSidebar: false,
            isRegularWidth: false,
            isWideChrome: isWideChrome,
            overviewZoomNS: overviewZoomNS,
            onToggleSidebar: {
                fileTreeDetent = .medium
                model.showsFileTreeSheet = true
            },
            onPullUpFileTree: { preferLarge in
                fileTreeDetent = preferLarge ? .large : .medium
                model.showsFileTreeSheet = true
            }
        )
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

// MARK: - 详情工作区（全屏穿透滚动 + 原生 .safeAreaBar 柔和边缘虚化 + Safari 自动收起）

private struct TabDetailWorkspace: View {
    let usesSidebar: Bool
    let isRegularWidth: Bool
    let isWideChrome: Bool
    let overviewZoomNS: Namespace.ID
    let onToggleSidebar: () -> Void
    let onPullUpFileTree: (_ preferLarge: Bool) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var edgeDragOffset: CGFloat = 0
    @State private var isEdgeDragging = false
    @State private var isKeyboardVisible = false
    @State private var isChromeMinimized = false
    @State private var scrollAccumulator: CGFloat = 0
    /// 缓存非键盘态的真实底部安全区高度，防止收起键盘过程中 safeAreaInsets.bottom 变动导致底栏跳动。
    @State private var stableBottomSafeArea: CGFloat = 0

    /// 用于计算顶部内容留白（不随地址栏编辑态变化，避免点地址栏时底层编辑器跳动）。
    private var shouldReserveTabStripSpace: Bool {
        guard isWideChrome else { return false }
        return model.alwaysShowTabStripOnWide || model.tabs.count >= 2
    }

    private var shouldShowTabStrip: Bool {
        shouldReserveTabStripSpace && !model.isAddressEditing
    }

    private var effectiveMinimized: Bool {
        isChromeMinimized && !model.isAddressEditing && !isKeyboardVisible && model.currentDocument != nil
    }

    private var isBottomBarHidden: Bool {
        model.isAddressEditing || isKeyboardVisible || effectiveMinimized
    }

    private var expandedTopChromeInset: CGFloat {
        if isWideChrome {
            if verticalSizeClass == .compact {
                return shouldReserveTabStripSpace ? 92 : 58
            }
            return shouldReserveTabStripSpace ? 92 : 54
        }
        return 56
    }

    private var expandedBottomChromeInset: CGFloat {
        isWideChrome ? 20 : 80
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
            let bottomSafe = isKeyboardVisible ? stableBottomSafeArea : containerGeo.safeAreaInsets.bottom
            let progress = min(1, abs(edgeDragOffset) / width)

            // 上下控制栏收起后，滚动条可移动区域随之拉长（内容 contentInset 保持稳定不跳动）
            let scrollIndicatorTop = effectiveMinimized ? (topSafe + 8) : (topSafe + expandedTopChromeInset)
            let scrollIndicatorBottom = (effectiveMinimized || isWideChrome)
                ? (bottomSafe + 8)
                : (bottomSafe + expandedBottomChromeInset)

            ZStack {
                // 底层全屏内容（不裁切顶部与底部，文字在顶栏柔和边缘虚化与液态玻璃下方平滑滚动）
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
                        indicatorTopInset: scrollIndicatorTop,
                        indicatorBottomInset: scrollIndicatorBottom,
                        topSafeArea: topSafe,
                        bottomSafeArea: bottomSafe
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(x: edgeDragOffset)
                    .shadow(
                        color: .black.opacity(edgeDragOffset == 0 ? 0 : 0.16 * (1 - progress * 0.5)),
                        radius: 14,
                        x: edgeDragOffset > 0 ? -4 : 4
                    )

                    if model.isAddressEditing {
                        QuickOpenOverlay(
                            usesSidebar: usesSidebar,
                            topChromeInset: expandedTopChromeInset
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // 底部悬浮 Safari 式液态玻璃栏（支持上拉呼出文件浮层；同时忽略容器与键盘底安全区，杜绝收起键盘跳动）
                if !isWideChrome {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        BottomActionBar(
                            usesSidebar: usesSidebar,
                            isRegularWidth: isRegularWidth,
                            overviewZoomNS: overviewZoomNS,
                            onPullUpFileTree: onPullUpFileTree
                        )
                        .frame(maxWidth: 316)
                        .padding(.horizontal, 24)
                        .padding(.bottom, max(12, bottomSafe - 16))
                        .offset(y: isBottomBarHidden ? 104 : 0)
                        .opacity(isBottomBarHidden ? 0 : 1)
                        .allowsHitTesting(!isBottomBarHidden)
                    }
                    .ignoresSafeArea(.all, edges: .bottom)
                    .zIndex(20)
                }
            }
            // 原生 iOS 26/27 顶栏安全区条：自动在顶部悬浮栏与标签条后方提供系统柔和边缘虚化，防止下方文字生硬映出
            .safeAreaBar(edge: .top, spacing: 0) {
                topChromeContainer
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
            .animation(.easeOut(duration: 0.22), value: isBottomBarHidden)
            .animation(.snappy(duration: 0.24), value: effectiveMinimized)
            .onAppear {
                if !isKeyboardVisible {
                    stableBottomSafeArea = containerGeo.safeAreaInsets.bottom
                }
                scheduleSnapshotRefresh()
            }
            .onChange(of: containerGeo.safeAreaInsets.bottom) { _, newBottom in
                if !isKeyboardVisible {
                    stableBottomSafeArea = newBottom
                }
            }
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
            .onChange(of: colorScheme) { _, _ in
                // 深浅色切换时立刻清除旧色调缓存截图并重拍当前页，避免总览卡片残留反色旧图
                model.tabSnapshots.removeAll()
                scheduleSnapshotRefresh()
            }
        }
        // 整个详情工作区忽略键盘底部安全区，确保键盘收起瞬间底栏容器几何尺寸零抖动（编辑器自身监听键盘高度留白）
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private func handleScrollChromeUpdate(deltaY: CGFloat, isAtTop: Bool) {
        guard !model.isAddressEditing, !isKeyboardVisible, model.currentDocument != nil else { return }
        if isAtTop {
            scrollAccumulator = 0
            if isChromeMinimized {
                withAnimation(.snappy(duration: 0.24)) { isChromeMinimized = false }
            }
            return
        }
        // 反向滚动时重置累计量
        if (deltaY > 0 && scrollAccumulator < 0) || (deltaY < 0 && scrollAccumulator > 0) {
            scrollAccumulator = 0
        }
        scrollAccumulator += deltaY

        // 向下滚动 12pt 即及时收起顶栏与标签条，避免滚动正文长时间与顶栏/标签条重叠
        if !isChromeMinimized && scrollAccumulator > 12 {
            scrollAccumulator = 0
            withAnimation(.snappy(duration: 0.24)) { isChromeMinimized = true }
        } else if isChromeMinimized && scrollAccumulator < -12 {
            scrollAccumulator = 0
            withAnimation(.snappy(duration: 0.22)) { isChromeMinimized = false }
        }
    }

    private func restoreChrome() {
        scrollAccumulator = 0
        if isChromeMinimized {
            withAnimation(.snappy(duration: 0.22)) { isChromeMinimized = false }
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
                .padding(.top, verticalSizeClass == .compact ? 8 : 2)
                .padding(.bottom, 4)
                .transition(.move(edge: .top).combined(with: .opacity))
        } else {
            VStack(spacing: verticalSizeClass == .compact ? 6 : 6) {
                if isWideChrome {
                    WideTopBar(
                        usesSidebar: usesSidebar,
                        isRegularWidth: isRegularWidth,
                        overviewZoomNS: overviewZoomNS,
                        onToggleSidebar: onToggleSidebar
                    )
                } else {
                    CompactTopBar(usesSidebar: usesSidebar)
                }

                if shouldShowTabStrip {
                    TabStripView()
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            // 横屏无顶部状态栏安全区，增加顶部呼吸间距避免控制栏贴顶偏上
            .padding(.top, verticalSizeClass == .compact ? 10 : 4)
            .padding(.bottom, verticalSizeClass == .compact ? 6 : 4)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func currentPageView(
        for page: TabPage,
        tabID: UUID,
        topInset: CGFloat,
        bottomInset: CGFloat,
        indicatorTopInset: CGFloat,
        indicatorBottomInset: CGFloat,
        topSafeArea: CGFloat,
        bottomSafeArea: CGFloat
    ) -> some View {
        switch page {
        case .startPage:
            StartPageSnapshotHost(
                usesSidebar: usesSidebar,
                isRegularWidth: isRegularWidth,
                chromeTopInset: topInset,
                chromeBottomInset: bottomInset,
                topSafeArea: topSafeArea,
                bottomSafeArea: bottomSafeArea
            )
            .ignoresSafeArea(.container, edges: [.top, .bottom])
        case .document(let path):
            DocumentTabView(
                tabID: tabID,
                path: path,
                chromeTopInset: topInset,
                chromeBottomInset: bottomInset,
                scrollIndicatorTopInset: indicatorTopInset,
                scrollIndicatorBottomInset: indicatorBottomInset,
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
                usesSidebar: usesSidebar,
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
