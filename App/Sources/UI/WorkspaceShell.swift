// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 响应式纯 SwiftUI 主外壳（ADR-006 / docs/safari-tabs.md）：
//   · 布局只看尺寸类和容器宽度，不看宽高比、设备类型或 UIScreen.main；外层量尺寸时忽略键盘，弹出键盘不会让布局换分支（审计第一节第 2 条）；
//   · 宽屏（常规宽度，以及横屏手机）用 NavigationSplitView 的系统玻璃边栏，开合状态按窗口记住，不在选中文稿后强制收回；
//     分栏样式不随键盘或方向在同一棵树里来回换类型；
//   · 窄屏用常驻 sheet 作文件面板（作者定）：底部是 Safari 式控制栏（5 个按钮等分一整条玻璃胶囊），最低一档只露出它，
//     上拉到中等、全高显示文件列表、控制栏仍在底部，拖动条与跟手由系统提供；
//     编辑正文、编辑地址栏时暂时收起；设置、大纲由主界面弹出，提示框、选择器在自己的窗口里，不会互相顶掉；
//   · 标签页总览垫在页面下面，进出时页面自己在整页与卡片之间缩放（TabOverviewTransition.swift）。iPad 挂在详情列里，边栏照样能用；
//     手机由外壳挂一份，横竖屏两套布局都盖在它上面，转屏时卡片自己走到位。

import MarkdownCore
import SwiftUI
import UIKit

struct WorkspaceShell: View {
    @Environment(WindowModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    @State private var scrollChrome = ScrollChromeState()
    @State private var sheetExit = FileSheetExit()
    /// 本窗口的编辑器正在输入（按对象标识追踪，避免切换/关页摘除视图后因 window 为 nil 卡死在 focused）。
    @State private var focusedEditor: ObjectIdentifier?
    /// 焦点从正文交给系统查找框后，实体键盘下也要保持文件面板收起。
    @State private var findingEditor: ObjectIdentifier?
    /// 共享表单、弹窗开着的时候冻结常驻面板的显隐。共享表单是从它上面弹的，它收起来会把表单一起带走；
    /// 弹窗在自己的窗口里，只是不让面板在下面弹上弹下。
    @State private var pinnedSheetVisibility: Bool?
    /// 屏幕键盘从开始弹出到完全收起（keyboardDidHide）。键盘还在往下收时就让面板弹回来，系统会先让面板躲着键盘往上顶，
    /// 键盘没了再落回去，底栏按钮看起来跳一下才归位（作者指出，模拟器录屏里升高约 20pt 再落回）。等键盘完全收起再出来。
    @State private var isSoftwareKeyboardShown = false
    /// 屏幕键盘为页面弹出（编辑地址栏时弹出的不算），从开始弹出到开始往下收（keyboardWillHide）。横屏手机据此把顶栏固定收起。
    /// 地址栏的不算：结束编辑地址栏后键盘还要约 0.3 秒才收完，算进来的话顶栏会先收成小胶囊再展开
    @State private var isPageKeyboardShown = false
    @State private var keyboardHeight: CGFloat = 0
    /// 编辑器的格式条还在屏幕上（按对象标识追踪，避免切页摘除视图时漏清导致底部面板永久消失）。
    @State private var formatBarEditor: ObjectIdentifier?

    var body: some View {
        GeometryReader { geometry in
            let usesSidebar = horizontalSizeClass == .regular
                || (verticalSizeClass == .compact && geometry.size.width >= 560)
            let sheetVisible = persistentSheetVisible(usesSidebar: usesSidebar)
            let isOverviewInDetailColumn = horizontalSizeClass == .regular && verticalSizeClass == .regular

            ZStack {
                // 手机横竖屏的两套布局都是透明地盖在它上面，转屏时换的只是上面那一层
                if model.overview.isMounted, !isOverviewInDetailColumn {
                    TabOverviewView(
                        overview: model.overview,
                        stage: OverviewStage(
                            geometry, hasFloatingSidebar: false,
                            topChrome: model.expandedTopChrome(isWide: usesSidebar, isCompactHeight: verticalSizeClass == .compact)
                        ),
                        usesSidebar: usesSidebar, isInDetailColumn: false
                    )
                }
                Group {
                    if usesSidebar {
                        SidebarShell(
                            scrollChrome: scrollChrome,
                            overview: model.overview,
                            isSoftwareKeyboardShown: isSoftwareKeyboardShown,
                            isPageKeyboardShown: isPageKeyboardShown,
                            keyboardHeight: keyboardHeight
                        )
                    } else {
                        TabDetailWorkspace(
                            usesSidebar: false,
                            isRegularWidth: false,
                            isWideChrome: false,
                            onToggleSidebar: { model.toggleSidebarFromCommand() },
                            scrollChrome: scrollChrome,
                            overview: model.overview,
                            isSoftwareKeyboardShown: isSoftwareKeyboardShown,
                            isPageKeyboardShown: isPageKeyboardShown,
                            keyboardHeight: keyboardHeight
                        )
                    }
                }
                // 手机上总览开好以后，这一层除了轻提示没有要看的，整个藏起来：转屏时新建的分栏一开始是不透明的白底，
                // 跟着转屏动画才慢慢变透明
                .opacity(model.overview.isLanded && !isOverviewInDetailColumn && model.toastMessage == nil ? 0 : 1)
            }
            // 顶层表单（设置、大纲、统计、移动）始终由主界面弹出，不挂在常驻面板上，转屏切换布局时不会先消失再重现；
            // 提示框、文件选择器、快速查看在自己的窗口里（DialogPresenter）
            .modifier(ActiveSheetPresenter())
            .background {
                // 转屏时新布局先按新宽度摆好，窗口还在变，边上会露出窗口的底色
                if model.overview.isMounted { TabOverviewView.background.ignoresSafeArea() }
            }
            .background {
                // 量整个窗口的圆角：页面刚开始缩的时候和屏幕的圆角一样
                ContainerCornerRadiusReader(onAttach: { _ in }) { model.overview.pageRadius = $0 }
                    .ignoresSafeArea()
            }
            // 单独挂在背景上，只关面板的退场动画，不影响地址栏、正文或其他弹窗。
            .background {
                Color.clear
                    .sheet(isPresented: .constant(sheetVisible), onDismiss: {
                        model.isPersistentSheetMounted = false
                        sheetExit.slideDown()
                        model.presentPendingFind()
                        model.presentPendingSheet()
                    }) {
                        PersistentFileSheet(
                            windowHeight: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom,
                            exit: sheetExit,
                            overview: model.overview
                        )
                        .environment(model)
                        .scrollEdgeEffectStyle(.soft, for: .vertical)
                        .preferredColorScheme(model.editorPreferences.theme.colorScheme)
                        .onAppear { model.isPersistentSheetMounted = true }
                    }
                    .transaction(value: sheetVisible) { transaction in
                        if !sheetVisible && !usesSidebar { transaction.disablesAnimations = true }
                    }
            }
            .onChange(of: sheetVisible) { _, visible in
                sheetExit.cancel()
                if !visible && !usesSidebar { sheetExit.prepare() }
            }
            .onDisappear { sheetExit.cancel() }
            .onChange(of: isOverviewInDetailColumn, initial: true) { _, isInDetailColumn in
                model.overview.isInDetailColumn = isInDetailColumn
            }
            .onAppear {
                model.usesSidebarLayout = usesSidebar
            }
            .onChange(of: usesSidebar) { _, newValue in
                scrollChrome.restore(animated: false)
                model.usesSidebarLayout = newValue
                if newValue {
                    model.collapsePersistentFileSheet()
                }
            }
            .onChange(of: model.pinsPersistentSheetVisibility) { _, presented in
                // 钉住弹窗发起那一刻面板真实挂载状态，避免本轮刚重算出的 sheetVisible 反向钉错状态
                pinnedSheetVisibility = presented ? model.isPersistentSheetMounted : nil
            }
        }
        // 外层量到的尺寸不受键盘影响（审计第一节第 2 条的根因之一）
        .ignoresSafeArea(.keyboard)
        // 所有顶栏下的滚动边缘效果统一用柔和样式（作者定，2026-12-09）
        .scrollEdgeEffectStyle(.soft, for: .top)
        // 进后台时展开顶栏（Chromium 的 applicationDidEnterBackground），回来时已经是展开的。
        // 只拉下控制中心、通知中心或弹出系统提示（非活跃）时不动；回前台也要先经过非活跃，所以不在变回活跃时判断
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { scrollChrome.restore(animated: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { note in
            if let editor = note.object as? EditorTextView, isOwnEditor(editor) {
                focusedEditor = ObjectIdentifier(editor)
                // 面板在中等高度时直接点背后的正文：结束编辑后面板应回到最低一档，不要又弹回半屏
                if model.isFileSheetExpanded { model.collapsePersistentFileSheet() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidEndEditingNotification)) { note in
            if let editor = note.object as? EditorTextView, focusedEditor == ObjectIdentifier(editor) {
                focusedEditor = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: FindModule.sessionDidChange)) { note in
            guard let editor = note.object as? EditorTextView else { return }
            if note.userInfo?["active"] as? Bool == true {
                if isOwnEditor(editor) { findingEditor = ObjectIdentifier(editor) }
            } else if findingEditor == ObjectIdentifier(editor) {
                findingEditor = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .editorFormatBarDidChangeVisibility)) { note in
            guard let editor = note.object as? EditorTextView else { return }
            if note.userInfo?["onScreen"] as? Bool == true {
                if isOwnEditor(editor) { formatBarEditor = ObjectIdentifier(editor) }
            } else if formatBarEditor == ObjectIdentifier(editor) {
                formatBarEditor = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            // 弹出、换高度时更新；往下收（结束位置在屏幕外）时不在这里清，等 keyboardWillHide、keyboardDidHide。
            // 不看编辑器有没有焦点：UITextView 可能先发键盘通知、后发开始编辑的通知（未验证），按焦点过滤会漏掉第一次弹出
            guard let window = ownWindow, window.isKeyWindow,
                  let covered = SoftwareKeyboard.coveredHeight(note, in: window), covered > 0
            else { return }
            keyboardHeight = covered
            isSoftwareKeyboardShown = covered > SoftwareKeyboard.minimumCoveredHeight
            if !model.isAddressEditing { isPageKeyboardShown = isSoftwareKeyboardShown }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardHeight = 0
            isPageKeyboardShown = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            isSoftwareKeyboardShown = false
        }
    }

    /// 窄屏常驻文件面板此刻是否显示：编辑正文、编辑地址栏或显示顶层表单（设置/大纲/统计/移动）时收起，
    /// 键盘和格式条完全退下后才出来；有共享表单、弹窗时保持它们出来那一刻的状态。
    /// 往下滚时不收，只收顶栏（作者定，2026-12-10）。
    private func persistentSheetVisible(usesSidebar: Bool) -> Bool {
        guard !usesSidebar else { return false }
        // 顶层表单等面板收走才弹得出来，这时后到的弹窗不能把面板钉住
        guard model.activeSheet == nil, model.pendingActiveSheet == nil else { return false }
        // 总览开着时面板是它的底栏，不能钉在收起的样子上（正在打字时关标签页，存盘一直不回来，这时又打开总览）
        if let pinned = pinnedSheetVisibility, pinned || !model.showsOverview { return pinned }
        return model.pendingFind == nil && findingEditor == nil
            && focusedEditor == nil && formatBarEditor == nil && !model.isAddressEditing
            && !isSoftwareKeyboardShown
    }

    /// 本窗口（多窗口时每个窗口各算各的键盘遮挡）。
    private var ownWindow: UIWindow? {
        model.windowScene?.keyWindow ?? model.windowScene?.windows.first
    }

    /// 只认本窗口里斟酌自己的编辑器（多窗口时另一个窗口的输入不影响这里）。
    private func isOwnEditor(_ object: Any?) -> Bool {
        guard let textView = object as? EditorTextView else { return false }
        guard let scene = model.windowScene else { return true }
        return textView.window?.windowScene === scene
    }
}

// MARK: - 宽屏：系统玻璃边栏 + 详情

private struct SidebarShell: View {
    let scrollChrome: ScrollChromeState
    let overview: OverviewTransition
    let isSoftwareKeyboardShown: Bool
    let isPageKeyboardShown: Bool
    let keyboardHeight: CGFloat

    @Environment(WindowModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isCompactHeight: Bool { verticalSizeClass == .compact }

    var body: some View {
        let realHorizontalSizeClass = horizontalSizeClass
        NavigationSplitView(columnVisibility: visibilityBinding) {
            FileTreePanel(isSheet: false, clearsBackground: isCompactHeight)
                .modifier(CompactHeightGlassSidebar(isActive: isCompactHeight))
                .navigationSplitViewColumnWidth(
                    min: isCompactHeight ? 240 : 260,
                    ideal: isCompactHeight ? 270 : 300,
                    max: isCompactHeight ? 320 : 380
                )
                .toolbar(removing: .sidebarToggle)
        } detail: {
            TabDetailWorkspace(
                usesSidebar: true,
                isRegularWidth: realHorizontalSizeClass == .regular,
                isWideChrome: true,
                onToggleSidebar: toggleSidebar,
                scrollChrome: scrollChrome,
                overview: overview,
                isSoftwareKeyboardShown: isSoftwareKeyboardShown,
                isPageKeyboardShown: isPageKeyboardShown,
                keyboardHeight: keyboardHeight
            )
            // 详情列还原真实的尺寸类：起始页边距、顶栏间距等仍按真实宽窄排。
            // 并排预览不看尺寸类，和边栏同一个条件（TabDetailWorkspace 的 usesSidebar），小手机横屏也能并排
            .environment(\.horizontalSizeClass, realHorizontalSizeClass)
            .toolbar(.hidden, for: .navigationBar)
            // 横屏手机的总览垫在整个分栏下面（WorkspaceShell）。页面自己有底色，分栏的平时看不见
            .modifier(ClearDetailBackground(isActive: isCompactHeight))
        }
        .modifier(SplitStyleForHeight(isCompactHeight: isCompactHeight))
        .allowsHitTesting(!isCompactHeight || !model.showsOverview)
        // 横屏小屏手机（紧凑宽度）也保留边栏（v0.1.3 起的设计）：NavigationSplitView 在紧凑宽度会退化成单栏堆栈
        .environment(\.horizontalSizeClass, .regular)
        .onChange(of: model.revealSidebarRequestID) { _, _ in
            setVisibility(.all)
        }
        .onChange(of: model.revealImportedWorkspaceID) { _, _ in
            setVisibility(.all)
        }
        .onChange(of: model.overlayAutoDismissID) { _, _ in
            // 只有浮层边栏（横屏手机）在打开文稿后收起；iPad 并排的边栏保持用户的选择
            if isCompactHeight, model.compactHeightSidebarVisibility != .detailOnly {
                withAnimation(.snappy(duration: 0.25)) { model.compactHeightSidebarVisibility = .detailOnly }
            }
        }
    }

    private var visibilityBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { isCompactHeight ? model.compactHeightSidebarVisibility : model.columnVisibility },
            set: { newValue in
                if isCompactHeight {
                    model.compactHeightSidebarVisibility = newValue
                } else {
                    model.persistSidebarVisibility(newValue)
                }
            }
        )
    }

    private func setVisibility(_ visibility: NavigationSplitViewVisibility) {
        if isCompactHeight { model.dismissKeyboard() }
        withAnimation(.snappy(duration: 0.25)) {
            visibilityBinding.wrappedValue = visibility
        }
    }

    private func toggleSidebar() {
        let current = visibilityBinding.wrappedValue
        setVisibility(current == .detailOnly ? .all : .detailOnly)
    }
}

/// 横屏手机的浮层边栏：系统给的是不透明的整块白板，这里把列表和分栏容器的底色去掉，铺一层系统玻璃（作者要求，审计第三节）。
/// iPad 的边栏照 Safari 用系统默认样式，不加这层。
private struct CompactHeightGlassSidebar: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        if isActive {
            content
                .containerBackground(.clear, for: .navigation)
                .background {
                    Color.clear
                        .glassEffect(.regular, in: .rect)
                        .ignoresSafeArea()
                }
        } else {
            content
        }
    }
}

private struct ClearDetailBackground: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        if isActive {
            content
                .containerBackground(.clear, for: .navigation)
                .containerBackground(.clear, for: .navigationSplitView)
        } else {
            content
        }
    }
}

/// 分栏样式只按高度尺寸类定：iPad 一直是并排（.balanced），横屏手机一直是浮层（.prominentDetail）。
/// 两者只在旋转手机、整个布局本来就要重建时才会切换，不会因键盘或选中文稿在同一棵树里换类型。
private struct SplitStyleForHeight: ViewModifier {
    let isCompactHeight: Bool

    func body(content: Content) -> some View {
        if isCompactHeight {
            content.navigationSplitViewStyle(.prominentDetail)
        } else {
            content.navigationSplitViewStyle(.balanced)
        }
    }
}

// MARK: - 窄屏常驻文件面板（底部是 Safari 式控制栏）

/// 系统把浮动面板斜着移向右下角。键盘弹出时直接关闭面板，只让原位置的画面竖直下滑。
/// 量圆角的视图铺满面板，转到窗口坐标就能得到系统缩放后玻璃的实际位置。
private final class FileSheetExit {
    weak var surface: UIView?
    private weak var snapshot: UIView?

    func cancel() {
        snapshot?.removeFromSuperview()
        snapshot = nil
    }

    /// 先盖在原位。首次弹键盘时系统可能晚几帧才撤掉面板，提前移动会露出两条底栏。
    func prepare() {
        guard !UIAccessibility.isReduceMotionEnabled, let surface, let window = surface.window else { return }
        let frame = surface.convert(surface.bounds, to: window)
        guard !frame.isEmpty, frame.intersects(window.bounds),
              let snapshot = window.resizableSnapshotView(from: frame, afterScreenUpdates: false, withCapInsets: .zero)
        else { return }
        snapshot.frame = frame
        snapshot.isUserInteractionEnabled = false
        snapshot.accessibilityElementsHidden = true
        let scale = frame.height / surface.bounds.height
        snapshot.layer.cornerRadius = surface.effectiveRadius(corner: [.bottomLeft, .bottomRight]) * scale
        snapshot.clipsToBounds = true
        window.addSubview(snapshot)
        self.snapshot = snapshot
    }

    func slideDown() {
        guard let snapshot, let window = snapshot.window else { return }
        let distance = window.bounds.maxY - snapshot.frame.minY
        UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseIn) {
            snapshot.transform = CGAffineTransform(translationX: 0, y: distance)
        } completion: { _ in
            snapshot.removeFromSuperview()
        }
    }
}

private struct PersistentFileSheet: View {
    /// 整个窗口的高度（含安全区），用来估算面板此刻离中等、全高两档有多远。
    let windowHeight: CGFloat
    let exit: FileSheetExit
    let overview: OverviewTransition
    @Environment(WindowModel.self) private var model
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// 面板此刻的实际高度。拖动时系统一帧帧改面板的高度，这里跟着变，不等松手后档位改了才变。
    @State private var liveHeight: CGFloat = WindowModel.collapsedFileSheetHeight
    /// 面板此刻底下两个角的圆角半径（布局坐标，ContainerCornerRadiusReader 读出来的）。收起时面板是胶囊，圆角是高度的一半
    @State private var cornerRadius: CGFloat = WindowModel.collapsedFileSheetHeight / 2

    /// 0 = 收在最低一档，1 = 拉高了约 110pt：文件列表和标题栏跟着手指逐渐显出来（同「查找」，作者指出原来要松手才跳出来）。
    private var reveal: CGFloat {
        min(1, max(0, (liveHeight - WindowModel.collapsedFileSheetHeight - 6) / 110))
    }

    /// 0 = 中等高度，1 = 全高。全高时系统把面板换成不透明的白底，展开的文件夹那一组的白色圆角底就看不出来了；
    /// 越往全高拉，越在列表后面铺系统的分组灰底（同「设置」「查找」全高时的样子，作者指出圆角分隔没了）。
    private var largeness: CGFloat {
        guard windowHeight > 0 else { return 0 }
        return min(1, max(0, (liveHeight - windowHeight * 0.55) / (windowHeight * 0.3)))
    }

    var body: some View {
        @Bindable var model = model
        // 控制栏是 Safari 式的 5 个按钮（实验 08 的方案 B，作者定），叠在面板底部。收在最低一档时面板本身就是一块胶囊：
        // 拖动条在顶上，5 个按钮在胶囊里上下居中，控制栏不垫自己的玻璃（同「查找」收起时）；
        // 往上拉的过程中控制栏自己的玻璃胶囊跟着面板高度一点点显出来，贴近面板底边（同「查找」），文件列表从它下面滚过。
        // 最低一档 80pt（作者定），控制栏 52pt，收起时上下各留 14pt。原先是上 20、下 8，按钮偏下（作者指出）。
        // 系统把收起的面板整体缩小约 0.85 显示（13 mini 上 375pt 宽的内容缩进 319pt 宽的玻璃），80pt 显示出来约 68pt。
        //
        // 顶上是系统导航栏（「文件」行内大标题、工具栏里的「＋」），往下翻列表时整条收起、一往回翻就恢复（FileTreePanel，同「查找」）。
        // 导航栏一直显示，拉起、收起面板时不加上、拿掉，整块导航栈跟着面板高度边淡出边变糊（同「查找」往下收面板时）：
        // 0.1.6 那样在某个高度加上、拿掉导航栏，「＋」的玻璃会一下子冒出来，列表和控制栏会跳。
        // 控制栏因此不能是列表的 safeAreaBar：收在最低一档时导航栏仍占着顶上的安全区，剩下的地方放不下控制栏，系统把它往下挤。
        // 它叠在导航栈外面；列表上另挂一个 safeAreaBar，放一份看不见的同款控制栏，只为给控制栏留出底部空白、让系统照常在那里画边缘虚化
        // （用 safeAreaPadding 或透明的 Color.clear 占位时都没有虚化，控制栏下面露出清楚的字，iPhone 18 Pro Max 模拟器对比）。
        // 这一份在最低一档被挤下去也看不见：那时整块导航栈是透明的。
        ZStack(alignment: .bottom) {
            NavigationStack {
                FileTreePanel(isSheet: true)
                    // 全高时整页都盖住了，横幅换到这里来
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if model.fileTreeDetent == .large {
                            NoticeBanner(isInFilePanel: true)
                                .padding(.horizontal, 16)
                                .padding(.bottom, model.notice == nil ? 0 : 8)
                        }
                    }
                    .background {
                        Color(.systemGroupedBackground)
                            .opacity(largeness)
                            .ignoresSafeArea()
                    }
                    .safeAreaBar(edge: .bottom) {
                        controlBar
                            .opacity(0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    // 面板里不给主屏指示条和键盘留安全区，控制栏离面板底边多远全由 barInsets 定；
                    // 弹窗里输名字弹键盘时不能把列表或底栏顶起来。要挂在导航栈里面、safeAreaBar 之后（模拟器实测）
                    .ignoresSafeArea([.container, .keyboard], edges: .bottom)
            }
            .opacity(reveal)
            .blur(radius: (1 - reveal) * 8)
            // 开着总览时和 5 个按钮一起让开，面板正从中等高度往下收也不露出来
            .overviewChrome(overview, .blurs)
            .allowsHitTesting(reveal > 0.5)
            .accessibilityHidden(reveal < 0.5)

            controlBar

            if overview.isMounted {
                OverviewControlBar()
                    .padding(.horizontal, barInsets.horizontal)
                    .padding(.bottom, barInsets.bottom)
                    // 整块胶囊都接得住，从按钮、从边上起手都拖不动。点按区加在这一条上，不加在整块面板上：那样会把控制栏的旁白范围也撑大
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .contentShape(Rectangle())
                    .gesture(SheetDragBlocker(isActive: model.showsOverview))
                    .overviewControls(overview)
                    .allowsHitTesting(model.showsOverview)
                    .accessibilityHidden(true, isEnabled: !model.showsOverview)
            }
        }
        .overlay(alignment: .top) {
            if let toast = model.toastMessage, model.fileTreeDetent == .large {
                ToastPill(message: toast)
                    .padding(.top, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.snappy(duration: 0.24), value: model.toastMessage)
        // 量忽略键盘安全区后的整块面板，避免弹窗输入改变列表显隐和底栏边距。
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            liveHeight = height
        }
        .ignoresSafeArea([.container, .keyboard], edges: .bottom)
        .background {
            ContainerCornerRadiusReader(onAttach: { exit.surface = $0 }) { cornerRadius = $0 }
                .ignoresSafeArea()
        }
        .presentationDetents([WindowModel.collapsedFileSheetDetent, .medium, .large], selection: $model.fileTreeDetent)
        // 手机转成横屏时面板跟着转出去。高度一变紧凑，系统默认把它当成盖住整屏的，也不再认「中等高度以下不压暗」，整屏会暗一下
        .presentationCompactAdaptation(.sheet)
        .presentationBackgroundInteraction(verticalSizeClass == .compact ? .enabled : .enabled(upThrough: .medium))
        .presentationDragIndicator(model.showsOverview ? .hidden : .visible)
        .interactiveDismissDisabled()
    }

    /// 底部控制栏，离面板两侧、底边的距离见 barInsets。
    private var controlBar: some View {
        let insets = barInsets
        return SheetControlBar(ownGlassAmount: reveal)
            .overviewChrome(overview, .blurs)
            .allowsHitTesting(!model.showsOverview)
            .accessibilityHidden(true, isEnabled: model.showsOverview)
            .padding(.horizontal, insets.horizontal)
            .padding(.bottom, insets.bottom)
    }

    /// 控制栏离面板两侧、底边的距离，跟着面板高度连续变化。
    /// 收起：两侧 12pt，上下留白相等，按钮在胶囊里上下居中。
    /// 中等高度：面板浮在屏幕底边上方约 8pt，离面板底边 12pt，和两侧一样，也正好让开主屏指示条（同「查找」）。
    /// 全高：面板一直到屏幕底边，离底边 20pt 让开主屏指示条，和中等高度时离屏幕底边的距离差不多。
    /// 面板圆角大的机型（18 Pro Max）再往里收，让胶囊两端接近和面板圆角同心；13 mini 上各档位不变（MarkdownCore.SheetControlBarLayout）。
    private var barInsets: (horizontal: CGFloat, bottom: CGFloat) {
        let collapsed = (WindowModel.collapsedFileSheetHeight - SheetControlBar.height) / 2
        let medium: CGFloat = 12
        let large: CGFloat = 20
        let baseBottom = largeness > 0
            ? medium + (large - medium) * largeness
            : collapsed + (medium - collapsed) * reveal
        let insets = SheetControlBarLayout.insets(
            cornerRadius: Double(cornerRadius),
            barHeight: Double(SheetControlBar.height),
            baseHorizontal: 12,
            baseBottom: Double(baseBottom)
        )
        return (CGFloat(insets.horizontal), CGFloat(insets.bottom))
    }
}

/// 开着总览时，常驻面板收在最低一档当总览的底栏，不能拖。系统没有「不让拖」的开关，只留这一档也照样能往上拽出一截。
/// 这里放一个什么都不做的拖动手势，面板自己的拖动要等它失败：它先认出来，面板就一动不动。
private struct SheetDragBlocker: UIGestureRecognizerRepresentable {
    let isActive: Bool

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.isEnabled = isActive
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        pan.isEnabled = isActive
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ blocker: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }
    }
}

// MARK: - 顶层表单（提示框、文件选择器、快速查看在 DialogPresenter.swift）

private struct ActiveSheetPresenter: ViewModifier {
    @Environment(WindowModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .sheet(item: $model.activeSheet) { sheet in
                SheetRouter(sheet: sheet)
                    .environment(model)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .preferredColorScheme(model.editorPreferences.theme.colorScheme)
            }
    }
}

// MARK: - 详情工作区（全屏穿透滚动 + 原生 .safeAreaBar 柔和边缘虚化 + Safari 自动收起）

private struct TabDetailWorkspace: View {
    let usesSidebar: Bool
    let isRegularWidth: Bool
    let isWideChrome: Bool
    let onToggleSidebar: () -> Void
    let scrollChrome: ScrollChromeState
    let overview: OverviewTransition
    let isSoftwareKeyboardShown: Bool
    let isPageKeyboardShown: Bool
    let keyboardHeight: CGFloat

    @Environment(WindowModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var edgeDragOffset: CGFloat = 0
    /// 后台出错的横幅有多高，没有是 0。
    @State private var noticeHeight: CGFloat = 0
    @State private var isEdgeDragging = false
    /// 边缘拖动起手时一次性缓存前/后文稿摘要，避免 60–120fps 拖动期间逐帧在主线程读盘解码。
    /// 缓存非键盘态的真实底部安全区高度，防止收起键盘过程中 safeAreaInsets.bottom 变动导致底栏跳动。
    @State private var stableBottomSafeArea: CGFloat = 0

    private var screen: WorkspaceScreen { model.screen(usesSidebar: usesSidebar) }

    private var shouldShowTabStrip: Bool {
        isWideChrome && model.reservesTabStrip && !model.isAddressEditing
    }

    /// 横屏手机（紧凑高度）打字时把顶栏收成小胶囊，多留几行正文（审计第四节 P1）。
    private var effectiveMinimized: Bool {
        if let forcedChromeProgress { return forcedChromeProgress == 0 }
        return scrollChrome.isCollapsed
    }

    /// 不跟着滚动走时顶栏固定在哪：编辑地址栏、起始页总是展开，横屏手机打字时收起，其余时候为 nil（跟着滚动）。
    private var forcedChromeProgress: CGFloat? {
        if model.isAddressEditing || model.currentDocument == nil { return 1 }
        if verticalSizeClass == .compact && isPageKeyboardShown { return 0 }
        return nil
    }

    /// 横屏手机正在打字：顶栏收成了小胶囊，下面一两行正文，再往下就是格式条和键盘。
    private var isTypingInCompactHeight: Bool { forcedChromeProgress == 0 }

    private var expandedTopChromeInset: CGFloat {
        model.expandedTopChrome(isWide: isWideChrome, isCompactHeight: verticalSizeClass == .compact)
    }

    /// 有横幅时页面往下让多少：不盖住正文开头，别的提示卡片排在它下面隔 8pt。
    private var noticeInset: CGFloat { noticeHeight > 0 ? noticeHeight + 8 : 0 }

    /// 窄屏底部是常驻文件面板的最低一档（80pt，缩小后显示约 68pt），正文能滚到它上方。
    private var expandedBottomChromeInset: CGFloat {
        isWideChrome ? 20 : 80
    }

    /// 根背景跟随当前页：起始页用分组底色，横屏两侧不再露出白边（审计第二节第 2 条）。
    private var rootBackground: Color { model.pageBackground(of: model.currentTab) }

    var body: some View {
        GeometryReader { containerGeo in
            let width = max(containerGeo.size.width, 1)
            let isLandscape = containerGeo.size.width > containerGeo.size.height
            let topSafe = containerGeo.safeAreaInsets.top
            let bottomSafe = isSoftwareKeyboardShown ? stableBottomSafeArea : containerGeo.safeAreaInsets.bottom
            let progress = min(1, abs(edgeDragOffset) / width)
            // 打字时顶栏和键盘之间放得下横幅（约 130pt）再加几行正文，横幅才出来。手机横屏、小的 iPad 横屏都放不下
            let typingHeight = containerGeo.size.height + containerGeo.safeAreaInsets.bottom - expandedTopChromeInset - keyboardHeight
            let hasRoomForNotice = !isPageKeyboardShown || typingHeight >= 240

            // 上下控制栏收起后，滚动条可移动区域随之拉长（内容 contentInset 保持稳定不跳动）。横幅不跟着顶栏收，有它时从它下面起
            let scrollIndicatorTop = effectiveMinimized && noticeHeight == 0 ? (topSafe + 8) : (topSafe + expandedTopChromeInset + noticeInset)
            let scrollIndicatorBottom = (effectiveMinimized || isWideChrome)
                ? (bottomSafe + 8)
                : (bottomSafe + expandedBottomChromeInset)

            let stage = OverviewStage(
                containerGeo, hasFloatingSidebar: verticalSizeClass != .compact, topChrome: expandedTopChromeInset
            )

            ZStack {
                if overview.isMounted, overview.isInDetailColumn, usesSidebar {
                    TabOverviewView(overview: overview, stage: stage, usesSidebar: true, isInDetailColumn: true)
                }
                OverviewPageLayer(
                    overview: overview, stage: stage, usesSidebar: usesSidebar, background: rootBackground,
                    tab: model.currentTab, isOverviewOpen: model.showsOverview
                ) {
            ZStack {
                // 底层全屏内容（不裁切顶部与底部，文字在顶栏柔和边缘虚化与液态玻璃下方平滑滚动）
                ZStack {
                    if edgeDragOffset > 0, let prevPage = model.previousTrailPage {
                        trailPreviewView(
                            for: prevPage,
                            opener: model.previousTrailOpener,
                            topInset: expandedTopChromeInset + noticeInset,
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
                            topInset: expandedTopChromeInset + noticeInset,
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
                        topInset: expandedTopChromeInset + noticeInset,
                        bottomInset: expandedBottomChromeInset,
                        indicatorTopInset: scrollIndicatorTop,
                        indicatorBottomInset: scrollIndicatorBottom,
                        topSafeArea: topSafe,
                        bottomSafeArea: bottomSafe,
                        leadingSafeArea: containerGeo.safeAreaInsets.leading,
                        trailingSafeArea: containerGeo.safeAreaInsets.trailing
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // 快速打开时背后的页面不给 VoiceOver 读、也不能被激活（审计第十节第 6 部分）
                    .accessibilityHidden(model.isAddressEditing)
                    .offset(x: edgeDragOffset)
                    .shadow(
                        color: .black.opacity(edgeDragOffset == 0 ? 0 : 0.16 * (1 - progress * 0.5)),
                        radius: 14,
                        x: edgeDragOffset > 0 ? -4 : 4
                    )

                    NoticeBanner(hasRoom: hasRoomForNotice)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { noticeHeight = $0 }
                        .padding(.horizontal, 12)
                        .padding(.top, topSafe + expandedTopChromeInset + 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .ignoresSafeArea(.container, edges: .top)

                    if model.isAddressEditing {
                        QuickOpenOverlay(
                            usesSidebar: usesSidebar,
                            bottomKeyboardInset: keyboardHeight
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            }
                } chrome: {
                    topChromeContainer
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { screen.topChromeHeight = $0 }
                }

                // 画在页面和总览上面：总览开着时边栏照样能操作，它的结果也靠轻提示说
                if let toast = model.toastMessage, !(model.fileTreeDetent == .large && !usesSidebar) {
                    VStack {
                        ToastPill(message: toast)
                            .padding(.top, screen.topChromeHeight
                                + (isTypingInCompactHeight ? 4 : topSafe + (verticalSizeClass == .compact ? 52 : 60) + noticeInset))
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .zIndex(80)
                }
            }
            .animation(.snappy(duration: 0.24), value: model.toastMessage)
            .background {
                ScreenEdgeSwipeInstaller(
                    canSwipeBack: model.canGoBackAlongTrail && !overview.isMounted && !model.isFileSheetExpanded,
                    canSwipeForward: model.currentTab.canGoForwardInHistory && !model.isAddressEditing && !overview.isMounted && !model.isFileSheetExpanded,
                    isEdgeBusy: isEdgeDragging,
                    onBegan: {
                        model.dismissKeyboard()
                        restoreChrome()
                        model.beginTrailPreview()
                        isEdgeDragging = true
                    },
                    onChanged: { edgeDragOffset = $0 },
                    onEnded: { tx, vx in handleEdgeSwipeEnd(translationX: tx, velocityX: vx, width: width) }
                )
            }
            .animation(.easeInOut(duration: 0.22), value: model.isAddressEditing)
            .animation(.snappy(duration: 0.24), value: shouldShowTabStrip)
            .environment(screen)
            .onChange(of: stage, initial: true) { _, stage in screen.contentRegion = stage.contentInWindow }
            .onAppear {
                if !isSoftwareKeyboardShown {
                    stableBottomSafeArea = containerGeo.safeAreaInsets.bottom
                }
                scheduleSnapshotRefresh()
            }
            .onChange(of: containerGeo.safeAreaInsets.bottom) { _, newBottom in
                if !isSoftwareKeyboardShown {
                    stableBottomSafeArea = newBottom
                }
            }
            .onChange(of: forcedChromeProgress) { _, forced in
                if forced != nil { scrollChrome.restore(animated: false) }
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
            .onChange(of: overview.isMounted) { _, _ in
                scheduleSnapshotRefresh()
            }
            .onChange(of: model.isCurrentPageDrawn) { _, isDrawn in
                // 网页画得慢，切过去时那一张没拍成
                if isDrawn { scheduleSnapshotRefresh() }
            }
            .onChange(of: colorScheme) { _, _ in
                // 旧截图不清：颜色对不上的不拿来用（TabThumbnail）
                scheduleSnapshotRefresh()
            }
        }
        // 整个详情工作区忽略键盘底部安全区，确保键盘收起瞬间底栏容器几何尺寸零抖动（编辑器自身监听键盘高度留白）
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private func handleScrollChromeUpdate(_ sample: ScrollChromeSample) {
        guard forcedChromeProgress == nil else { return }
        scrollChrome.handle(sample)
    }

    /// 从总览里放大出来时顶栏跟着页面一起缩放，自己再展开一遍会露出来，直接到位。
    private func restoreChrome() {
        scrollChrome.restore(animated: !overview.isMounted)
    }

    private func scheduleSnapshotRefresh() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            // 拍一张要占住主线程两三帧。滚动时主线程不走默认模式，排在这里就会等到停下来再拍。
            // 从屏幕边缘滑到一半时整页是挪开的，拍到的只有半截；没滑走的话，放手以后再拍
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated { if !isEdgeDragging { model.captureCurrentTabSnapshot() } }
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
                model.endTrailPreview()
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
                    model.endTrailPreview()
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
                    model.endTrailPreview()
                }
            }
        } else {
            withAnimation(.snappy(duration: 0.24)) { edgeDragOffset = 0 }
            isEdgeDragging = false
            model.endTrailPreview()
            scheduleSnapshotRefresh()
        }
    }

    private var topChromeContainer: some View {
        ProgressiveTopChrome(
            state: scrollChrome,
            forcedProgress: forcedChromeProgress,
            isCompactHeight: verticalSizeClass == .compact,
            onRestore: restoreChrome
        ) {
            VStack(spacing: 6) {
                if isWideChrome {
                    WideTopBar(
                        usesSidebar: usesSidebar,
                        isRegularWidth: isRegularWidth,
                        onToggleSidebar: onToggleSidebar
                    )
                } else {
                    CompactTopBar(usesSidebar: usesSidebar)
                }

                if shouldShowTabStrip {
                    TabStripView()
                        .topChromeAccessory(anchor: .top)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            // 横屏无顶部状态栏安全区，增加顶部呼吸间距避免控制栏贴顶偏上
            // 常规高度时不额外下移：顶栏按钮与边栏导航栏里的「文件」「＋」中线对齐（照 Safari，iPad 13 英寸上都在 y=54）
            .padding(.top, verticalSizeClass == .compact ? 10 : 0)
            .padding(.bottom, verticalSizeClass == .compact ? 6 : 4)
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
        bottomSafeArea: CGFloat,
        leadingSafeArea: CGFloat,
        trailingSafeArea: CGFloat
    ) -> some View {
        switch page {
        case .startPage:
            StartPageSnapshotHost(
                usesSidebar: usesSidebar,
                isRegularWidth: isRegularWidth,
                chromeTopInset: topInset,
                chromeBottomInset: bottomInset,
                topSafeArea: topSafeArea,
                bottomSafeArea: bottomSafeArea,
                leadingSafeArea: leadingSafeArea,
                trailingSafeArea: trailingSafeArea
            )
            // 铺满整个窗口，左右的浮动边栏、横屏刘海由起始页自己往里缩（leadingSafeArea、trailingSafeArea）：
            // 只忽略上下两边时，横屏顶栏后面的边缘虚化在两侧断开（作者指出，对照「Claude」App 的顶栏）
            .ignoresSafeArea(.container)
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
                // 并排的条件和边栏一样：用边栏的布局（常规宽度，或横屏且够宽）就能并排（作者定，2026-12-10）
                allowsSplit: usesSidebar,
                onScrollChromeUpdate: handleScrollChromeUpdate
            )
            // 正文用固定的顶部留白，顶栏的边缘虚化随手势改变高度时，正文的布局尺寸不跟着变。
            .ignoresSafeArea(.container, edges: .top)
        }
    }

    /// 边缘拖拽过程中底层的轻量预览（不抢占真实的保活 EditorViewController 视图层级）。
    @ViewBuilder
    private func trailPreviewView(
        for page: TabPage,
        opener: BrowserTab? = nil,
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
            ScrollView {
                Text(model.trailSnippet(for: path, opener: opener))
                    .accessibilityHidden(true)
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

private extension WindowModel {
    /// 宽屏顶栏下面要不要留标签条那一行（不随地址栏编辑态变化，避免点地址栏时底层编辑器跳动）。
    var reservesTabStrip: Bool { alwaysShowTabStripOnWide || tabs.count >= 2 }

    /// 顶栏完全展开时占多高，不含安全区。
    func expandedTopChrome(isWide: Bool, isCompactHeight: Bool) -> CGFloat {
        guard isWide else { return 56 }
        return reservesTabStrip ? 92 : isCompactHeight ? 58 : 54
    }
}

private extension OverviewStage {
    /// `geometry` 量的是去掉安全区以后的那一块。`hasFloatingSidebar`：左边的安全区是浮动边栏（iPad），不是刘海；
    /// 刘海那一截页面本来就铺过去。
    init(_ geometry: GeometryProxy, hasFloatingSidebar: Bool, topChrome: CGFloat) {
        let safe = geometry.safeAreaInsets, frame = geometry.frame(in: .global)
        self.init(
            originInWindow: CGPoint(x: frame.minX - safe.leading, y: frame.minY - safe.top),
            size: CGSize(
                width: safe.leading + geometry.size.width + safe.trailing, height: safe.top + geometry.size.height + safe.bottom
            ),
            safeOrigin: CGPoint(x: safe.leading, y: safe.top),
            sidebarWidth: hasFloatingSidebar ? safe.leading : 0,
            // 预览的正文比编辑区再低 4pt（DocumentTabView 的 topContentInset），卡片从两者都有内容的地方开始
            contentTop: safe.top + topChrome + 4
        )
    }
}

// MARK: - 页面这一层（总览开合时当卡片缩放的那一整块）

/// 顶栏在不在卡片里：横屏、iPad 整块一起缩；竖屏手机只缩页面，顶栏留在原地淡出（照 Safari）。
/// 每个 `TabDetailWorkspace` 只会是其中一种，不会在同一棵视图树里来回换。
private struct OverviewPageLayer<Page: View, Chrome: View>: View {
    let overview: OverviewTransition
    let stage: OverviewStage
    let usesSidebar: Bool
    let background: Color
    let tab: BrowserTab
    let isOverviewOpen: Bool
    @ViewBuilder let page: () -> Page
    @ViewBuilder let chrome: () -> Chrome

    @Environment(WindowModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        // 原生 iOS 26/27 顶栏安全区条：自动在顶部悬浮栏与标签条后方提供系统柔和边缘虚化，防止下方文字生硬映出
        Group {
            if usesSidebar {
                page()
                    .safeAreaBar(edge: .top, spacing: 0) { chrome().overviewChrome(overview, .fades) }
                    .background(background.ignoresSafeArea())
                    .modifier(card)
            } else {
                page()
                    .background(background.ignoresSafeArea())
                    .modifier(card)
                    .safeAreaBar(edge: .top, spacing: 0) { chrome().overviewChrome(overview, .drifts) }
            }
        }
        .allowsHitTesting(!isOverviewOpen)
        // 用 `isEnabled`，不写 `.accessibilityHidden(isOverviewOpen)`：值为假时那样写会把地址栏的玻璃底板露给旁白，多出一个没有名字的元素。
        // 也不能指望顶栏的不透明度是 0，旁白照样读得到（iPad）
        .accessibilityHidden(true, isEnabled: isOverviewOpen)
    }

    private var card: OverviewPageCard<OverviewImage> {
        let metrics = OverviewGridMetrics(stage: stage, isRegularWidth: sizeClass == .regular, usesSidebar: usesSidebar)
        return OverviewPageCard(
            overview: overview, stage: stage,
            cardRadius: TabOverviewCard.cornerRadius(isLandscape: metrics.isLandscape),
            isClosable: model.tabs.count > 1 || tab.currentPage != .startPage,
            isPageDrawn: model.canUncoverPage
        ) {
            OverviewImage(tab: tab, virtualWidth: metrics.virtualWidth)
        }
    }
}

// MARK: - 屏幕边缘跟手侧滑手势桥接（无延迟即时挂载）

private struct ScreenEdgeSwipeInstaller: UIViewRepresentable {
    let canSwipeBack: Bool
    let canSwipeForward: Bool
    let isEdgeBusy: Bool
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

        /// 沿响应链找最近的视图控制器，手势挂在它的根视图上（规则 4：不按类名识别系统私有视图）。
        private func nearestHostingContainer() -> UIView? {
            var responder: UIResponder? = next
            while let current = responder {
                if let controller = current as? UIViewController {
                    return controller.view
                }
                responder = current.next
            }
            return window?.rootViewController?.view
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
            guard !parent.isEdgeBusy else { return false }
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
            if gestureRecognizer === detailLeadingPan {
                // 只在详情列未贴屏幕左缘且起手落在最左侧 32pt 内才让其他滚动手势等待，避免全屏拖慢正常滚动
                guard parent.canSwipeBack, let pan = detailLeadingPan, let view = pan.view else { return false }
                let originInWindow = view.convert(CGPoint.zero, to: nil).x
                return originInWindow > 20 && pan.location(in: view).x <= 32
            }
            return (gestureRecognizer === leftEdge && parent.canSwipeBack)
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
            case .ended:
                parent.onEnded(clamped, vx)
            case .cancelled, .failed:
                parent.onEnded(0, 0)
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
            // 两秒就收，旁白来不及点到它，出来就念
            .onChange(of: message, initial: true) { AccessibilityNotification.Announcement(message).post() }
    }
}
