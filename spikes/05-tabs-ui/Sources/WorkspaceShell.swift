// 响应式纯 SwiftUI 主外壳：
//   · 宽屏（horizontalSizeClass == .regular，iPad / 展开后的 iPhone Duo）：
//     单实例 NavigationSplitView，横屏并排（.balanced）、竖屏浮层（.prominentDetail）；
//     TabStrip 位于 detail 栏内部，侧边栏开关时自动跟随 detail 实际宽度流畅缩放，彻底避免定宽溢出。
//   · 窄屏（Compact，iPhone 竖屏/横屏、iPad 窄分屏）：
//     单列视图，文件树以 .sheet(.fraction(0.92), .large) 顶部微露浮层弹出；
//     竖屏为「顶部搜索栏 + 独立文件树按钮」+「底部 5 键玻璃胶囊」，横屏全部收拢至顶栏一行 + 可选标签条。
//   · 全程只依据尺寸类与容器 GeometryProxy 尺寸判断布局，不读取 userInterfaceIdiom 或 UIScreen.main。

import SwiftUI
import UIKit

struct WorkspaceShell: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    /// 所有水平宽屏（horizontalSizeClass == .regular）均启用 NavigationSplitView 侧边栏：
    ///   · regular × regular 横屏（iPad / 展开后的 Duo）：.balanced 并排侧边栏，默认展开；
    ///   · regular × regular 竖屏（iPad 竖屏）与 regular × compact（大屏 iPhone 如 18 Pro Max 横屏）：
    ///     .prominentDetail 浮层侧边栏，默认收起，点左上角 ◫ 滑出，选完文稿自动收回。
    private var usesSplitSidebar: Bool {
        horizontalSizeClass == .regular
    }

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular
    }

    private var isWideChrome: Bool {
        isRegularWidth || verticalSizeClass == .compact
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
                if usesSplitSidebar {
                    regularSplitShell(sideBySide: sideBySide)
                } else {
                    compactShell
                }

                // Safari 风格标签页总览：覆盖在实时内容之上，保留实时毛玻璃背景与弹性缩放过渡
                if model.showsOverview {
                    TabOverviewView {
                        withAnimation(.snappy(duration: 0.28)) {
                            model.showsOverview = false
                        }
                    }
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 1.03)),
                        removal: .opacity.combined(with: .scale(scale: 0.96))
                    ))
                    .zIndex(50)
                }

                // 轻提示胶囊（拷贝路径、提交成功、同步完成等）
                if let toast = model.toastMessage {
                    VStack {
                        ToastPill(message: toast)
                            .padding(.top, isWideChrome ? 64 : 68)
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .zIndex(80)
                }
            }
            .animation(.snappy(duration: 0.28), value: model.showsOverview)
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
                // 仅在浮层侧边栏中主动打开文稿或 Git 标签页时自动收起（重命名、删除、新建文件夹均不收起）
                if usesSplitSidebar && !sideBySide && columnVisibility == .all {
                    withAnimation(.snappy(duration: 0.25)) {
                        columnVisibility = .detailOnly
                    }
                }
            }
        }
        // iPhone / 窄屏文件树浮层（92% 高度露出顶部原界面，可拖至全屏，照草图「被盖住部分」）
        .sheet(isPresented: $model.showsFileTreeSheet) {
            FileTreePanel(isSheet: true) {
                model.showsFileTreeSheet = false
            }
            .environment(model)
            .presentationDetents([.fraction(0.92), .large])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(28)
        }
        // 各类业务 Sheet（仅在文件树浮层未打开时由主壳承载，避免与文件树浮层内部叠层 Sheet 冲突）
        .sheet(item: Binding<ActiveSheet?>(
            get: { model.showsFileTreeSheet ? nil : model.activeSheet },
            set: { if !model.showsFileTreeSheet { model.activeSheet = $0 } }
        )) { sheet in
            sheetDestination(sheet)
                .environment(model)
        }
    }

    // MARK: 宽屏分栏外壳（iPad / 展开后的 iPhone Duo / 大屏 iPhone 横屏浮层）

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
                onToggleSidebar: { toggleRegularSidebar(sideBySide: sideBySide) }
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

    // MARK: 窄屏单列外壳（iPhone 竖屏 / 横屏、iPad 窄分屏）

    private var compactShell: some View {
        TabDetailWorkspace(
            isRegularWidth: usesSplitSidebar,
            isWideChrome: isWideChrome,
            onToggleSidebar: { model.showsFileTreeSheet = true }
        )
    }

    @ViewBuilder
    private func sheetDestination(_ sheet: ActiveSheet) -> some View {
        switch sheet {
        case .settings:
            SettingsSheet()
        case .outline:
            OutlineSheet()
        case .references(let path):
            ReferencesSheet(targetPath: path)
        case .cloneRepo:
            CloneRepoSheet()
        case .openFolder:
            OpenFolderSheet()
        case .exportDoc(let path):
            ExportSheet(documentPath: path)
        case .folderPicker(let mode, let paths):
            FolderPickerSheet(mode: mode, sourcePaths: paths)
        }
    }
}

/// 并排挤压（.balanced，iPad 横屏），浮层覆盖（.prominentDetail，iPad 竖屏与大屏 iPhone 横屏）。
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

// MARK: - 详情工作区：承载顶栏、自适应标签条、当前标签页内容、底栏与快速打开浮层

private struct TabDetailWorkspace: View {
    let isRegularWidth: Bool
    let isWideChrome: Bool
    let onToggleSidebar: () -> Void

    @Environment(AppModel.self) private var model

    /// 左/右边缘跟手侧滑的实时位移（> 0 为左边缘向右返回来时路，< 0 为右边缘向左前进）。
    @State private var edgeDragOffset: CGFloat = 0
    @State private var isEdgeDragging = false

    private var shouldShowTabStrip: Bool {
        guard isWideChrome, !model.isAddressEditing else { return false }
        return model.alwaysShowTabStripOnWide || model.tabs.count >= 2
    }

    private var shouldShowBottomBar: Bool {
        !isWideChrome && !model.isAddressEditing
    }

    var body: some View {
        GeometryReader { containerGeo in
            let width = max(containerGeo.size.width, 1)
            let progress = min(1, abs(edgeDragOffset) / width)

            ZStack(alignment: .top) {
                // 主内容区（含底层跟手露出的「来时路」页面与快速打开覆盖层）：
                // 统一位于 safeAreaInset 内部，顶栏与底栏始终悬浮在最上方。
                ZStack {
                    // 1. 边缘拖拽进行中时，在底层露出真实的目标页（带系统同款 25% 视差与渐隐压暗遮罩）
                    if edgeDragOffset > 0, let prevPage = model.previousTrailPage {
                        pageView(for: prevPage, tabID: model.selectedID)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .offset(x: -width * 0.25 * (1 - progress))
                            .overlay(Color.black.opacity(0.14 * (1 - progress)).allowsHitTesting(false))
                            .allowsHitTesting(false)
                    } else if edgeDragOffset < 0, let nextPage = model.nextTrailPage {
                        pageView(for: nextPage, tabID: model.selectedID)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .offset(x: width * 0.25 * (1 - progress))
                            .overlay(Color.black.opacity(0.14 * (1 - progress)).allowsHitTesting(false))
                            .allowsHitTesting(false)
                    }

                    // 2. 当前页面：跟手平移并带边缘微影
                    pageView(for: model.currentPage, tabID: model.selectedID)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .id("\(model.selectedID.uuidString)-\(pageIdentity)")
                        .offset(x: edgeDragOffset)
                        .shadow(
                            color: .black.opacity(edgeDragOffset == 0 ? 0 : 0.16 * (1 - progress * 0.5)),
                            radius: 14,
                            x: edgeDragOffset > 0 ? -4 : 4
                        )
                        .transition(.opacity)
                        .animation(isEdgeDragging ? nil : .easeInOut(duration: 0.16), value: model.selectedID)

                    if model.isAddressEditing {
                        QuickOpenOverlay(isRegularWidth: isRegularWidth)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .transition(.opacity)
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    topChromeContainer
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if shouldShowBottomBar {
                        BottomActionBar(isRegularWidth: isRegularWidth)
                            .padding(.horizontal, 16)
                            .padding(.top, 6)
                            .padding(.bottom, 8)
                            .transition(.opacity)
                    }
                }
            }
            .background(Color(.systemBackground).ignoresSafeArea())
            // 系统级屏幕边缘侧滑手势：无论 < > 按钮设为何种模式，左边缘滑入始终沿来时路返回；
            // 不拦截点击、纵向滚动与正文内横向选字。
            .background {
                ScreenEdgeSwipeInstaller(
                    canSwipeBack: model.canGoBackAlongTrail && !model.showsOverview && !model.showsFileTreeSheet,
                    canSwipeForward: model.currentTab.canGoForwardInHistory && !model.isAddressEditing && !model.showsOverview && !model.showsFileTreeSheet,
                    onBegan: {
                        model.dismissKeyboard()
                        isEdgeDragging = true
                    },
                    onChanged: { translationX in
                        edgeDragOffset = translationX
                    },
                    onEnded: { translationX, velocityX in
                        handleEdgeSwipeEnd(translationX: translationX, velocityX: velocityX, width: width)
                    }
                )
            }
            .animation(.easeInOut(duration: 0.22), value: model.isAddressEditing)
            .animation(.snappy(duration: 0.24), value: shouldShowTabStrip)
            .animation(.easeInOut(duration: 0.2), value: shouldShowBottomBar)
        }
    }

    private func handleEdgeSwipeEnd(translationX: CGFloat, velocityX: CGFloat, width: CGFloat) {
        let shouldCommitBack = translationX > 0 && (translationX > width * 0.28 || velocityX > 480)
        let shouldCommitForward = translationX < 0 && (-translationX > width * 0.28 || velocityX < -480)

        if shouldCommitBack && model.canGoBackAlongTrail {
            if model.isAddressEditing {
                isEdgeDragging = false
                edgeDragOffset = 0
                model.endAddressEditing()
                return
            }
            withAnimation(.easeOut(duration: 0.18)) {
                edgeDragOffset = width
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    model.goBackAlongTrail()
                    edgeDragOffset = 0
                    isEdgeDragging = false
                }
            }
        } else if shouldCommitForward && model.currentTab.canGoForwardInHistory {
            withAnimation(.easeOut(duration: 0.18)) {
                edgeDragOffset = -width
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    model.goForwardAlongTrail()
                    edgeDragOffset = 0
                    isEdgeDragging = false
                }
            }
        } else {
            withAnimation(.snappy(duration: 0.24)) {
                edgeDragOffset = 0
            }
            isEdgeDragging = false
        }
    }

    private var pageIdentity: String {
        switch model.currentPage {
        case .startPage: return "start"
        case .document(let p): return "doc:\(p)"
        case .git(let repo, _, _): return "git:\(repo)"
        case .diff(let repo, let title, _, _, _, _): return "diff:\(repo):\(title)"
        }
    }

    private var topChromeContainer: some View {
        VStack(spacing: 6) {
            if isWideChrome {
                WideTopBar(
                    isRegularWidth: isRegularWidth,
                    onToggleSidebar: onToggleSidebar
                )
            } else {
                CompactTopBar(
                    isRegularWidth: isRegularWidth,
                    onOpenFileTree: onToggleSidebar
                )
            }

            if shouldShowTabStrip {
                TabStripView()
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.top, 6)
        .padding(.bottom, shouldShowTabStrip ? 6 : 4)
    }

    @ViewBuilder
    private func pageView(for page: TabPage, tabID: UUID) -> some View {
        switch page {
        case .startPage:
            StartPageView(isRegularWidth: isRegularWidth)
        case .document(let path):
            DocumentView(tabID: tabID, path: path)
        case .git(let repo, let section, let filterPath):
            GitTabView(repoName: repo, initialSection: section, filterPath: filterPath)
        case .diff(let repo, let title, let path, let oldText, let newText, let subtitle):
            StandaloneDiffView(
                repoName: repo,
                title: title,
                relativePath: path,
                oldText: oldText,
                newText: newText,
                subtitle: subtitle
            )
        }
    }
}

/// 桥接公开的 UIScreenEdgePanGestureRecognizer（左右边缘）：
/// 只在屏幕最边缘起手且横向为主时接管，绝不阻挡点击、纵向滚动或 TextEditor 内部光标选字。
private struct ScreenEdgeSwipeInstaller: UIViewRepresentable {
    let canSwipeBack: Bool
    let canSwipeForward: Bool
    let onBegan: () -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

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
        context.coordinator.updateEnabledState()
    }

    static func dismantleUIView(_ uiView: EdgeHostProbeView, coordinator: Coordinator) {
        coordinator.uninstallRecognizers()
    }

    final class EdgeHostProbeView: UIView {
        var onAttachHost: ((UIView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            // 找到承载整个 TabDetailWorkspace 的宿主视图（通常是 UIHostingView）挂载边缘手势
            if let host = nearestHostingContainer() {
                onAttachHost?(host)
            }
        }

        private func nearestHostingContainer() -> UIView? {
            var cursor = superview
            var candidate: UIView?
            while let view = cursor {
                if view.bounds.width > 200 && view.bounds.height > 200 {
                    candidate = view
                    if String(describing: type(of: view)).contains("Hosting") {
                        return view
                    }
                }
                cursor = view.superview
            }
            return candidate
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: ScreenEdgeSwipeInstaller
        private weak var attachedView: UIView?
        private var leftEdge: UIScreenEdgePanGestureRecognizer?
        private var rightEdge: UIScreenEdgePanGestureRecognizer?
        /// iPad 侧边栏并排打开时，detail 栏左缘不在屏幕 x=0，补充 detail 左缘 32pt 内起手的侧滑返回。
        private var detailLeadingPan: UIPanGestureRecognizer?

        init(_ parent: ScreenEdgeSwipeInstaller) {
            self.parent = parent
        }

        func installRecognizers(on host: UIView) {
            if attachedView === host {
                updateEnabledState()
                return
            }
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
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else { return false }
            let v = pan.velocity(in: view)
            // 仅横向主导时触发，避免干扰纵向滚动
            guard abs(v.x) >= abs(v.y) * 1.1 else { return false }

            if pan === leftEdge {
                return parent.canSwipeBack && v.x > 0
            }
            if pan === detailLeadingPan {
                // 仅当 detail 栏左缘脱离屏幕左缘（如 iPad 侧边栏并排打开）且起手在 detail 左侧 32pt 内时接管
                let originInWindow = view.convert(CGPoint.zero, to: nil).x
                guard originInWindow > 20 else { return false }
                let startX = pan.location(in: view).x
                return parent.canSwipeBack && startX <= 32 && v.x > 0
            }
            if pan === rightEdge {
                return parent.canSwipeForward && v.x < 0
            }
            return false
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // 只让内层滚动/平移手势等待边缘侧滑，绝不拖慢任何轻点手势
            guard otherGestureRecognizer is UIPanGestureRecognizer else { return false }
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

private struct ToastPill: View {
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
