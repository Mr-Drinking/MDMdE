// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 响应式纯 SwiftUI 主外壳（ADR-006 / docs/safari-tabs.md）：
//   · 布局只看尺寸类和容器宽度，不看宽高比、设备类型或 UIScreen.main；外层量尺寸时忽略键盘，弹出键盘不会让布局换分支（审计第一节第 2 条）；
//   · 宽屏（常规宽度，以及横屏手机）用 NavigationSplitView 的系统玻璃边栏，开合状态按窗口记住，不在选中文稿后强制收回；
//     分栏样式不随键盘或方向在同一棵树里来回换类型；
//   · 窄屏用常驻 sheet 作文件面板（作者定）：底部是 Safari 式控制栏（5 个按钮等分一整条玻璃胶囊），最低一档只露出它，
//     上拉到中等、全高显示文件列表、控制栏仍在底部，拖动条与跟手由系统提供；
//     编辑正文、编辑地址栏时暂时收起；设置、大纲、总览、提示框等从当前可见的那一层弹出，不会互相顶掉；
//   · 标签页总览是不带系统动画弹出的透明全屏层（TabOverviewHost），开合时当前页截图在整页与卡片之间放大缩小。

import MarkdownCore
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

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
    /// 有弹窗显示时冻结常驻面板的显隐，免得面板收起时把从它上面弹出的东西一起带走。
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

            ZStack {
                if usesSidebar {
                    SidebarShell(
                        scrollChrome: scrollChrome,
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
                        isSoftwareKeyboardShown: isSoftwareKeyboardShown,
                        isPageKeyboardShown: isPageKeyboardShown,
                        keyboardHeight: keyboardHeight
                    )
                }
            }
            // 顶层表单（设置、大纲、统计、移动）始终由主界面弹出，不挂在常驻面板上，转屏切换布局时不会先消失再重现；
            // 其余弹窗（提示框、文件选择器、总览、快速查看）挂在当前可见的那一层；若顶层表单正在展示则暂缓根层弹窗，待表单关上后呈现
            .modifier(WindowModals(
                isActive: !sheetVisible && model.activeSheet == nil && model.pendingActiveSheet == nil,
                handlesActiveSheet: true
            ))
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
                            exit: sheetExit
                        )
                        .environment(model)
                        .scrollEdgeEffectStyle(.soft, for: .vertical)
                        .preferredColorScheme(model.editorPreferences.theme.colorScheme)
                        .onAppear { model.isPersistentSheetMounted = true }
                        .modifier(WindowModals(isActive: sheetVisible, handlesActiveSheet: false))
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
    /// 键盘和格式条完全退下后才出来；有挂在面板上的弹窗时保持弹出那一刻的状态。
    /// 往下滚时不收，只收顶栏（作者定，2026-12-10）。
    private func persistentSheetVisible(usesSidebar: Bool) -> Bool {
        guard !usesSidebar else { return false }
        if let pinned = pinnedSheetVisibility { return pinned }
        guard model.activeSheet == nil, model.pendingActiveSheet == nil else { return false }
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
                isSoftwareKeyboardShown: isSoftwareKeyboardShown,
                isPageKeyboardShown: isPageKeyboardShown,
                keyboardHeight: keyboardHeight
            )
            // 详情列还原真实的尺寸类：起始页边距、顶栏间距等仍按真实宽窄排。
            // 并排预览不看尺寸类，和边栏同一个条件（TabDetailWorkspace 的 usesSidebar），小手机横屏也能并排
            .environment(\.horizontalSizeClass, realHorizontalSizeClass)
            .toolbar(.hidden, for: .navigationBar)
        }
        .modifier(SplitStyleForHeight(isCompactHeight: isCompactHeight))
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
    @Environment(WindowModel.self) private var model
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
            .allowsHitTesting(reveal > 0.5)
            .accessibilityHidden(reveal < 0.5)

            controlBar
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
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled()
    }

    /// 底部控制栏，离面板两侧、底边的距离见 barInsets。
    private var controlBar: some View {
        let insets = barInsets
        return SheetControlBar(ownGlassAmount: reveal)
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

// MARK: - 本窗口的弹窗、提示框、总览与文件选择器（挂在当前可见的那一层）

private struct ActiveSheetPresenter: ViewModifier {
    let isEnabled: Bool
    @Environment(WindowModel.self) private var model

    func body(content: Content) -> some View {
        if isEnabled {
            @Bindable var model = model
            content
                .sheet(item: $model.activeSheet) { sheet in
                    SheetRouter(sheet: sheet)
                        .environment(model)
                        .scrollEdgeEffectStyle(.soft, for: .top)
                        .preferredColorScheme(model.editorPreferences.theme.colorScheme)
                }
        } else {
            content
        }
    }
}

private struct WindowModals: ViewModifier {
    let isActive: Bool
    let handlesActiveSheet: Bool

    @Environment(WindowModel.self) private var model
    @State private var createNameText = ""
    @State private var renameText = ""
    @State private var importerRequest: FileImporterRequest?

    /// 单一互斥呈现槽：总览或共享表单展示时暂停一切弹窗/选择器，且同一时刻最多只呈一个弹窗，杜绝 UIKit 静默丢弃导致死锁。
    enum ActiveModalSlot: Equatable {
        case unsavedClose
        case conflictReload
        case utf8Convert
        case createItem
        case rename
        case delete
        case moveConflict
        case removeWorkspace
        case deleteAppFolder
        case externalURL
        case missingLink
        case error
        case preferencesSync
        case iCloudDefaultFolder
        case fileImporter
        case quickLook
    }

    private var activeModalSlot: ActiveModalSlot? {
        guard isActive, !model.showsOverview, !model.isPresentingShareSheet else { return nil }
        if model.pendingUnsavedClose != nil { return .unsavedClose }
        if model.pendingConflictReload != nil { return .conflictReload }
        if model.pendingUTF8Convert != nil { return .utf8Convert }
        if model.createItemRequest != nil { return .createItem }
        if model.renameRequest != nil { return .rename }
        if model.pendingDeleteRequest != nil { return .delete }
        if model.pendingMoveConflict != nil { return .moveConflict }
        if model.pendingRemoveWorkspace != nil { return .removeWorkspace }
        if model.pendingDeleteAppFolder != nil { return .deleteAppFolder }
        if model.pendingExternalURL != nil { return .externalURL }
        if model.pendingMissingLocalLink != nil { return .missingLink }
        if model.pendingErrorAlert != nil { return .error }
        if model.preferencesSyncPrompt != nil { return .preferencesSync }
        if model.isAskingAboutICloudDefaultFolder { return .iCloudDefaultFolder }
        if model.fileImporterRequest != nil { return .fileImporter }
        if model.quickLookURL != nil { return .quickLook }
        return nil
    }

    func body(content: Content) -> some View {
        @Bindable var model = model
        let slot = activeModalSlot
        // 按钮和系统收起回调都只回答当时展示的请求，不能读取下一张同名文稿的新问题。
        let remedy = model.pendingUnsavedClose
        let moveRequest = model.pendingMoveConflict
        let deletion = model.pendingDeleteRequest
        content
            .modifier(ActiveSheetPresenter(isEnabled: handlesActiveSheet))
            // 标签页总览：不带系统动画弹出的透明全屏层，开合动画（当前页截图缩进卡片、卡片放大成页面）由 TabOverviewHost 自己做。
            // 用全屏层而不是同层覆盖层：窄屏的常驻文件面板是 sheet，同层的东西盖不住它
            .fullScreenCover(isPresented: Binding(
                get: { isActive && model.showsOverview },
                set: { _ in }
            )) {
                TabOverviewHost()
                    .environment(model)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .preferredColorScheme(model.editorPreferences.theme.colorScheme)
                    .presentationBackground(.clear)
            }
            // 非文本文件（SVG、图片、PDF 等）：系统的全屏快速查看，自带「完成」（ADR-007）
            .quickLookPreview(Binding(
                get: { slot == .quickLook ? model.quickLookURL : nil },
                set: { if slot == .quickLook { model.quickLookURL = $0 } }
            ))
            .fileImporter(
                isPresented: Binding(
                    get: { slot == .fileImporter },
                    set: { if slot == .fileImporter && !$0 { model.fileImporterRequest = nil } }
                ),
                allowedContentTypes: importerContentTypes,
                allowsMultipleSelection: (importerRequest ?? model.fileImporterRequest)?.allowsMultipleSelection ?? false
            ) { result in
                guard let request = importerRequest else { return }
                importerRequest = nil
                switch result {
                case .success(let urls):
                    guard !urls.isEmpty else {
                        model.fileImporterRequest = nil
                        return
                    }
                    model.handleFileImporterResult(.success(urls), request: request)
                case .failure(let error):
                    // 用户取消不算错误，不弹提示框
                    if (error as? CocoaError)?.code == .userCancelled {
                        model.fileImporterRequest = nil
                        return
                    }
                    model.handleFileImporterResult(.failure(error), request: request)
                }
            }
            .onChange(of: model.fileImporterRequest) { _, request in
                if let request { importerRequest = request }
            }
            .alert(
                model.createItemRequest?.kind == .folder ? "新建文件夹" : "新建文稿",
                isPresented: Binding(
                    get: { slot == .createItem },
                    set: { if slot == .createItem && !$0 { model.createItemRequest = nil } }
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
                    Text(FileTreeCreateRules.promptMessage(
                        destination: req.destination,
                        defaultName: req.defaultName,
                        showsLongPressHint: req.showsLongPressHint
                    ))
                }
            }
            .onChange(of: model.createItemRequest) { _, req in
                if req != nil { createNameText = "" }
            }
            .alert(
                "重新命名",
                isPresented: Binding(
                    get: { slot == .rename },
                    set: { if slot == .rename && !$0 { model.renameRequest = nil } }
                )
            ) {
                TextField("名称", text: $renameText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("取消", role: .cancel) { model.renameRequest = nil }
                Button("好") {
                    if let req = model.renameRequest {
                        model.renameRequest = nil
                        model.rename(path: req.path, to: renameText)
                    }
                }
            } message: {
                if let req = model.renameRequest {
                    Text("为“\(WorkspacePath.name(of: req.path))”输入新名称。")
                }
            }
            .onChange(of: model.renameRequest) { _, req in
                if let req { renameText = model.store.editableNameForRename(of: req.path) }
            }
            .alert(
                deleteTitle,
                isPresented: Binding(
                    get: { slot == .delete },
                    set: { if slot == .delete && !$0 { model.dismissDelete(deletion) } }
                )
            ) {
                Button("取消", role: .cancel) { model.dismissDelete(deletion) }
                Button(deleteConfirmButtonTitle, role: .destructive) {
                    if let deletion {
                        model.confirmDelete(deletion)
                    }
                }
            } message: {
                let hasICloud = model.pendingDeleteRequest?.paths.contains(where: { model.store.isInICloudWorkspace($0) }) == true
                if model.pendingDeleteRequest?.isPermanentFallback == true {
                    Text(hasICloud
                        ? "无法移到“最近删除”。永久删除后会同时从iCloud云盘及所有设备移除，不能恢复。"
                        : "无法移到“最近删除”。永久删除后不能恢复。")
                } else {
                    Text(hasICloud
                        ? "项目会移到“最近删除”，并从iCloud云盘及所有设备移除，可以在“文件”App中恢复。"
                        : "项目会移到“最近删除”，可以在“文件”App中恢复。")
                }
            }
            .alert(
                moveConflictTitle,
                isPresented: Binding(
                    get: { slot == .moveConflict },
                    set: { presented in
                        if slot == .moveConflict, !presented, model.pendingMoveConflict?.id == moveRequest?.id {
                            model.pendingMoveConflict = nil
                        }
                    }
                )
            ) {
                Button("替换", role: .destructive) {
                    if let pending = moveRequest {
                        model.resolveMoveConflict(pending, policy: .replace)
                    }
                }
                Button("保留两者") {
                    if let pending = moveRequest {
                        model.resolveMoveConflict(pending, policy: .keepBoth)
                    }
                }
                Button("跳过", role: .cancel) {
                    if let pending = moveRequest {
                        model.resolveMoveConflict(pending, policy: .skip)
                    }
                }
            } message: {
                Text("目标文件夹里已有同名项目。替换会把原有项目移到“最近删除”。")
            }
            .alert(
                unsavedCloseWording.title,
                isPresented: Binding(
                    get: { slot == .unsavedClose },
                    set: { if !$0, slot == .unsavedClose, let remedy { model.cancelUnsavedClose(matching: remedy.id) } }
                )
            ) {
                let wording = unsavedCloseWording
                // 此设备上没有要保住的更改（没有更改的冲突）时没有另存的按钮
                if let keepCopyButton = wording.keepCopyButton {
                    Button(keepCopyButton) {
                        if let request = remedy {
                            model.resolveUnsavedClose(request, keepCopy: true)
                        }
                    }
                }
                // 不另存、直接离开：放弃更改；没有更改的冲突离开不丢东西，留到下次打开再解决
                Button(wording.leaveButton, role: wording.leaveDiscardsChanges ? .destructive : nil) {
                    if let request = remedy {
                        model.resolveUnsavedClose(request, keepCopy: false)
                    }
                }
                Button("取消", role: .cancel) {
                    if let remedy { model.cancelUnsavedClose(matching: remedy.id) }
                }
            } message: {
                Text(unsavedCloseWording.message)
            }
            .alert(
                model.pendingErrorAlert?.title ?? "",
                isPresented: Binding(
                    get: { slot == .error },
                    set: { if slot == .error && !$0 { model.pendingErrorAlert = nil } }
                )
            ) {
                // 文件操作被打开着的文稿挡下：直接打开挡住它的那一篇（修复重构计划 3E-6 第 2 件）
                if let alert = model.pendingErrorAlert, let path = alert.blockingDocument {
                    Button("打开文稿") {
                        model.pendingErrorAlert = nil
                        model.openBlockingDocument(path, sessionID: alert.blockingSessionID)
                    }
                }
                Button("好", role: .cancel) { model.pendingErrorAlert = nil }
            } message: {
                if let message = model.pendingErrorAlert?.message {
                    Text(message)
                }
            }
            .modifier(PreferencesSyncPromptAlert(isActive: slot == .preferencesSync))
            .modifier(ICloudDefaultFolderPromptAlert(
                isActive: slot == .iCloudDefaultFolder,
                onFailure: { model.showFileOperationError(title: $0, $1) }
            ))
            .modifier(WindowSecondaryModals(activeSlot: slot))
    }

    private var importerContentTypes: [UTType] {
        switch importerRequest ?? model.fileImporterRequest {
        case .externalFolder, .importFolder: [.folder]
        case .importDocument: [.data]
        // 导入：什么文件都能拷进来（图片、PDF 等给文稿引用）
        case .importFiles: [.item]
        case nil: [.folder]
        }
    }

    private var deleteConfirmButtonTitle: String {
        return model.pendingDeleteRequest?.isPermanentFallback == true ? "永久删除" : "删除"
    }

    private var deleteTitle: String {
        guard let req = model.pendingDeleteRequest else { return "" }
        let name = req.paths.count == 1 ? "“\(WorkspacePath.name(of: req.paths[0]))”" : "\(req.paths.count)个项目"
        return req.isPermanentFallback ? "永久删除\(name)？" : "删除\(name)？"
    }

    private var moveConflictTitle: String {
        guard let pending = model.pendingMoveConflict else { return "" }
        return "“\(WorkspacePath.name(of: pending.conflict.existingPath))”已存在"
    }

    /// 关标签页或切走文稿时这一篇离不开：标题、说明和按钮按原因取（`UnsavedCloseWording`，决定二12）。
    /// iCloud 冻结时按 iCloud 此刻是否仍不正常（含连接中）决定是否带「iCloud不可用，」。
    private var unsavedCloseWording: UnsavedCloseWording {
        UnsavedCloseWording(
            request: model.pendingUnsavedClose,
            iCloudIsAbnormal: model.shared.isICloudAbnormalIncludingConnecting,
            copyLocation: model.store.localCopyDestination.name
        )
    }
}

private struct WindowSecondaryModals: ViewModifier {
    let activeSlot: WindowModals.ActiveModalSlot?
    @Environment(WindowModel.self) private var model

    func body(content: Content) -> some View {
        let reload = model.pendingConflictReload
        let convert = model.pendingUTF8Convert
        let folderDeletion = model.folderDeleteRequest
        content
            .alert(
                "打开外部链接？",
                isPresented: Binding(
                    get: { activeSlot == .externalURL },
                    set: { if activeSlot == .externalURL && !$0 { model.pendingExternalURL = nil } }
                )
            ) {
                Button("取消", role: .cancel) { model.pendingExternalURL = nil }
                Button("打开") {
                    if let url = model.pendingExternalURL {
                        model.pendingExternalURL = nil
                        model.confirmOpenExternalURL(url)
                    }
                }
            } message: {
                if let url = model.pendingExternalURL {
                    Text(url.absoluteString)
                }
            }
            .alert(
                model.pendingMissingLocalLink?.caseMismatchPath != nil ? "链接大小写不一致" : "找不到文稿",
                isPresented: Binding(
                    get: { activeSlot == .missingLink },
                    set: { if activeSlot == .missingLink && !$0 { model.pendingMissingLocalLink = nil } }
                )
            ) {
                if let missing = model.pendingMissingLocalLink, let existing = missing.caseMismatchPath {
                    Button("打开“\(WorkspacePath.name(of: existing))”") {
                        model.pendingMissingLocalLink = nil
                        model.openFile(
                            existing,
                            display: model.currentDisplay == .preview ? .preview : .edit,
                            inNewTab: missing.openInNewTab
                        )
                    }
                } else if let suggested = model.pendingMissingLocalLink?.suggestedPath {
                    Button("新建并打开") {
                        model.pendingMissingLocalLink = nil
                        model.createDocumentAtFullPath(suggested)
                    }
                }
                Button("好", role: .cancel) { model.pendingMissingLocalLink = nil }
            } message: {
                if let missing = model.pendingMissingLocalLink {
                    if let existing = missing.caseMismatchPath {
                        let rel = WorkspacePath.relative(existing)
                        let shown = rel.isEmpty ? WorkspacePath.name(of: existing) : rel
                        Text("链接“\(missing.rawLink)”的大小写与文稿“\(shown)”不一致，在GitHub等区分大小写的环境中会失效。")
                    } else {
                        Text("链接“\(missing.rawLink)”指向的文稿不存在或已被移动。")
                    }
                }
            }
            .alert(
                "从列表中移除“\(WorkspacePath.name(of: model.pendingRemoveWorkspace ?? ""))”？",
                isPresented: Binding(
                    get: { activeSlot == .removeWorkspace },
                    set: { if activeSlot == .removeWorkspace && !$0 { model.pendingRemoveWorkspace = nil } }
                )
            ) {
                Button("取消", role: .cancel) { model.pendingRemoveWorkspace = nil }
                Button("移除", role: .destructive) {
                    if let target = model.pendingRemoveWorkspace {
                        model.pendingRemoveWorkspace = nil
                        model.removeWorkspace(named: target)
                    }
                }
            } message: {
                Text("只从斟酌的列表中移除，不会删除这个文件夹里的文件。")
            }
            .alert(
                "删除文件夹“\(WorkspacePath.name(of: model.pendingDeleteAppFolder ?? ""))”？",
                isPresented: Binding(
                    get: { activeSlot == .deleteAppFolder },
                    set: { if activeSlot == .deleteAppFolder && !$0 { model.dismissDelete(folderDeletion) } }
                )
            ) {
                Button("取消", role: .cancel) { model.dismissDelete(folderDeletion) }
                Button("删除", role: .destructive) {
                    if let folderDeletion { model.confirmDelete(folderDeletion) }
                }
            } message: {
                let isICloud = model.pendingDeleteAppFolder.map { model.store.isInICloudWorkspace($0) } == true
                Text(isICloud
                    ? "文件夹及其中的项目会移到“最近删除”，并从iCloud云盘及所有设备移除。"
                    : "文件夹及其中的项目会移到“最近删除”。")
            }
            .alert(
                "重新载入磁盘版本？",
                isPresented: Binding(
                    get: { activeSlot == .conflictReload },
                    set: { shown in
                        if !shown, activeSlot == .conflictReload, model.pendingConflictReload?.id == reload?.id {
                            model.pendingConflictReload = nil
                        }
                    }
                )
            ) {
                Button("取消", role: .cancel) {
                    if model.pendingConflictReload?.id == reload?.id { model.pendingConflictReload = nil }
                }
                Button("重新载入", role: .destructive) {
                    if let request = reload, model.pendingConflictReload?.id == request.id {
                        model.pendingConflictReload = nil
                        Task {
                            if let session = request.target(in: model.sessions) {
                                await session.resolveConflictByReloadingDisk()
                                await model.store.rescanAllWorkspacesAsync()
                            }
                        }
                    }
                }
            } message: {
                Text("这会切换为磁盘上的版本，当前未保存的更改会自动另存为“冲突副本”。")
            }
            .confirmationDialog(
                "转为UTF-8并编辑？",
                isPresented: Binding(
                    get: { activeSlot == .utf8Convert },
                    set: { shown in
                        if !shown, activeSlot == .utf8Convert, model.pendingUTF8Convert?.id == convert?.id {
                            model.pendingUTF8Convert = nil
                        }
                    }
                ),
                titleVisibility: .visible
            ) {
                Button("转为UTF-8并编辑") {
                    if let request = convert, model.pendingUTF8Convert?.id == request.id {
                        model.pendingUTF8Convert = nil
                        request.target(in: model.sessions)?.confirmConvertToUTF8AndEdit()
                    }
                }
                Button("取消", role: .cancel) {
                    if model.pendingUTF8Convert?.id == convert?.id { model.pendingUTF8Convert = nil }
                }
            } message: {
                Text("保存时会改用UTF-8编码写回这个文件。只用旧编码打开它的其他App可能显示乱码。")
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
    let isSoftwareKeyboardShown: Bool
    let isPageKeyboardShown: Bool
    let keyboardHeight: CGFloat

    @Environment(WindowModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var edgeDragOffset: CGFloat = 0
    @State private var isEdgeDragging = false
    /// 边缘拖动起手时一次性缓存前/后文稿摘要，避免 60–120fps 拖动期间逐帧在主线程读盘解码。
    @State private var cachedTrailSnippets: [String: String] = [:]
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

    private var expandedTopChromeInset: CGFloat {
        if isWideChrome {
            if verticalSizeClass == .compact {
                return shouldReserveTabStripSpace ? 92 : 58
            }
            return shouldReserveTabStripSpace ? 92 : 54
        }
        return 56
    }

    /// 窄屏底部是常驻文件面板的最低一档（80pt，缩小后显示约 68pt），正文能滚到它上方。
    private var expandedBottomChromeInset: CGFloat {
        isWideChrome ? 20 : 80
    }

    /// 根背景跟随当前页：起始页用分组底色，横屏两侧不再露出白边（审计第二节第 2 条）。
    private var rootBackground: Color {
        if model.currentPage == .startPage {
            return Color(.systemGroupedBackground)
        }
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
            let bottomSafe = isSoftwareKeyboardShown ? stableBottomSafeArea : containerGeo.safeAreaInsets.bottom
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
                            opener: model.previousTrailOpener,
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

                if showsWorkspaceICloudRecoveryBanner {
                    workspaceICloudRecoveryBanner(topPadding: topSafe + expandedTopChromeInset + 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .zIndex(70)
                }

                if let toast = model.toastMessage, !(model.fileTreeDetent == .large && !usesSidebar) {
                    VStack {
                        ToastPill(message: toast)
                            .padding(.top, topSafe + (verticalSizeClass == .compact ? 52 : 60))
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .zIndex(80)
                }
            }
            .animation(.snappy(duration: 0.24), value: model.toastMessage)
            .animation(.snappy(duration: 0.24), value: showsWorkspaceICloudRecoveryBanner)
            // 原生 iOS 26/27 顶栏安全区条：自动在顶部悬浮栏与标签条后方提供系统柔和边缘虚化，防止下方文字生硬映出
            .safeAreaBar(edge: .top, spacing: 0) {
                topChromeContainer
            }
            .background(rootBackground.ignoresSafeArea())
            .background {
                ScreenEdgeSwipeInstaller(
                    canSwipeBack: model.canGoBackAlongTrail && !model.showsOverview && !model.isFileSheetExpanded,
                    canSwipeForward: model.currentTab.canGoForwardInHistory && !model.isAddressEditing && !model.showsOverview && !model.isFileSheetExpanded,
                    isEdgeBusy: isEdgeDragging,
                    onBegan: {
                        model.dismissKeyboard()
                        restoreChrome()
                        prepareTrailSnippets()
                        isEdgeDragging = true
                    },
                    onChanged: { edgeDragOffset = $0 },
                    onEnded: { tx, vx in handleEdgeSwipeEnd(translationX: tx, velocityX: vx, width: width) }
                )
            }
            .animation(.easeInOut(duration: 0.22), value: model.isAddressEditing)
            .animation(.snappy(duration: 0.24), value: shouldShowTabStrip)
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
            .onChange(of: colorScheme) { _, _ in
                // 深浅色切换时立刻清除旧色调缓存截图并重拍当前页，避免总览卡片残留反色旧图
                model.tabSnapshots.removeAll()
                scheduleSnapshotRefresh()
            }
        }
        // 整个详情工作区忽略键盘底部安全区，确保键盘收起瞬间底栏容器几何尺寸零抖动（编辑器自身监听键盘高度留白）
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private var showsWorkspaceICloudRecoveryBanner: Bool {
        guard model.shared.isICloudRecoveredAwaitingReload else { return false }
        if let path = model.currentDocument, WorkspacePath.isICloudContainerPath(path) {
            return false
        }
        return true
    }

    private func workspaceICloudRecoveryBanner(topPadding: CGFloat) -> some View {
        let message = model.shared.iCloudRecoveryKind == .accountChanged
            ? "Apple账号已切换。轻点“重新载入”以更新iCloud文稿和文件列表。"
            : "轻点“重新载入”以恢复iCloud文稿和文件列表。"
        return VStack {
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
                .disabled(model.shared.isReloadingFrozenICloud)
            }
            .padding(.horizontal, 12)
            .padding(.top, topPadding)
            Spacer()
        }
        .onAppear { model.shared.markICloudRecoveryBannerDisplayed(in: model) }
    }

    private func handleScrollChromeUpdate(_ sample: ScrollChromeSample) {
        guard forcedChromeProgress == nil else { return }
        scrollChrome.handle(sample)
    }

    private func restoreChrome() {
        scrollChrome.restore()
    }

    private func scheduleSnapshotRefresh() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if !model.showsOverview {
                model.captureCurrentTabSnapshot()
            }
        }
    }

    private func prepareTrailSnippets() {
        var snippets: [String: String] = [:]
        let previousHistory = model.previousTrailOpener == nil ? model.previousTrailPage : nil
        for page in [previousHistory, model.nextTrailPage] {
            guard case .document(let path) = page, let text = model.trailDocumentText(path) else { continue }
            snippets[path] = String(text.prefix(1800))
        }
        cachedTrailSnippets = snippets
    }

    private func handleEdgeSwipeEnd(translationX: CGFloat, velocityX: CGFloat, width: CGFloat) {
        let shouldCommitBack = translationX > 0 && (translationX > width * 0.26 || velocityX > 420)
        let shouldCommitForward = translationX < 0 && (-translationX > width * 0.26 || velocityX < -420)

        if shouldCommitBack && model.canGoBackAlongTrail {
            if model.isAddressEditing {
                isEdgeDragging = false
                edgeDragOffset = 0
                cachedTrailSnippets.removeAll()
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
                    cachedTrailSnippets.removeAll()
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
                    cachedTrailSnippets.removeAll()
                }
            }
        } else {
            withAnimation(.snappy(duration: 0.24)) { edgeDragOffset = 0 }
            isEdgeDragging = false
            cachedTrailSnippets.removeAll()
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
            let snippet = if let opener {
                String((model.trailDocumentText(path, opener: opener) ?? "").prefix(1800))
            } else {
                cachedTrailSnippets[path] ?? model.sessions.existingSession(for: path).map { String($0.currentText.prefix(1800)) } ?? ""
            }
            ScrollView {
                Text(snippet)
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
    }
}
