// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 响应式纯 SwiftUI 主外壳（ADR-006 / docs/safari-tabs.md）：
//   · 布局只看尺寸类和容器宽度，不看宽高比、设备类型或 UIScreen.main；外层量尺寸时忽略键盘，弹出键盘不会让布局换来换去（审计第一节第 2 条）；
//   · 所有尺寸都是同一棵视图树（`SidebarShell` 的 NavigationSplitView）：手机转屏、iPad 拉窄拉宽、折叠屏展开合上，变的只是参数，
//     编辑器和预览网页不重建。加跟着尺寸变的东西时也只换参数，不要用 if/else 给整页套两种结构，那样又会重建；
//   · 宽屏（常规宽度，以及横屏手机）用系统玻璃边栏，开合状态按窗口记住，不在选中文稿后强制收回；
//   · 窄屏的边栏一直收着，用常驻 sheet 作文件面板（作者定）：底部是 Safari 式控制栏（5 个按钮等分一整条玻璃胶囊），最低一档只露出它，
//     上拉到中等、全高显示文件列表、控制栏仍在底部，拖动条与跟手由系统提供；
//     编辑正文、编辑地址栏时暂时收起；设置、大纲由主界面弹出，提示框、选择器在自己的窗口里，不会互相顶掉；
//   · 标签页总览垫在详情列里、页面下面，进出时页面自己在整页与卡片之间缩放（TabOverviewTransition.swift）。iPad 的边栏在旁边照样能用；
//     转屏时还是同一个网格，卡片自己走到位。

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

            SidebarShell(
                isWide: usesSidebar,
                scrollChrome: scrollChrome,
                overview: model.overview,
                isSoftwareKeyboardShown: isSoftwareKeyboardShown,
                isPageKeyboardShown: isPageKeyboardShown,
                keyboardHeight: keyboardHeight
            )
            // 顶层表单（大纲、统计、链接、移动）始终由主界面弹出，不挂在常驻面板上，转屏切换布局时不会先消失再重现；
            // 提示框、文件选择器、快速查看在自己的窗口里（DialogPresenter）
            .modifier(ActiveSheetPresenter())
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
                        // 转屏或变宽切换成边栏时也要关掉系统退场动画：带动画关闭会被并进转屏动画，
                        // 胶囊会跟着整屏转完并在横屏底部残留约0.7秒才撤下。
                        if !sheetVisible { transaction.disablesAnimations = true }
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
                // 退回来的画面还盖着，已经点进来打字了：不撤就看不见光标和字
                model.screen.swipe.uncover(in: model)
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

    /// 窄屏常驻文件面板此刻是否显示：编辑正文、编辑地址栏或显示顶层表单（大纲/统计/链接/移动）时收起，
    /// 键盘和格式条完全退下后才出来；有共享表单、弹窗时保持它们出来那一刻的状态，只有收着的底栏照样让给弹窗的键盘。
    /// 往下滚时不收，只收顶栏（作者定，2026-12-10）。
    private func persistentSheetVisible(usesSidebar: Bool) -> Bool {
        guard !usesSidebar else { return false }
        // 顶层表单等面板收走才弹得出来，这时后到的弹窗不能把面板钉住
        guard model.activeSheet == nil, model.pendingActiveSheet == nil else { return false }
        // 总览开着时面板是它的底栏，不能钉在收起的样子上（正在打字时关标签页，存盘一直不回来，这时又打开总览）
        if let pinned = pinnedSheetVisibility, pinned || !model.showsOverview {
            // 新建文稿输名字时，收着的底栏和打字时一样让给键盘，收起键盘再回来（作者定，2026-12-24）。留着会被键盘整块盖住，
            // 量不出高度，盖上来之前闪出文件列表的标题。拉起来的面板不动；共享表单是从面板上弹的，也不能动
            return pinned && !(isSoftwareKeyboardShown && !model.isFileSheetExpanded && !model.isShareSheetOnScreen)
        }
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

// MARK: - 分栏：系统玻璃边栏 + 详情

/// 所有尺寸都是它。转屏、改窗口大小时留着不动，只换参数。
private struct SidebarShell: View {
    /// 用不用边栏（`WorkspaceShell` 的 usesSidebar）。为假时边栏一直收着，那一列是空的，文件列表在常驻面板里
    let isWide: Bool
    let scrollChrome: ScrollChromeState
    let overview: OverviewTransition
    let isSoftwareKeyboardShown: Bool
    let isPageKeyboardShown: Bool
    let keyboardHeight: CGFloat

    @Environment(WindowModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// 上一次用得着边栏时，它是不是浮层
    @State private var wasOverlay = true

    private var isCompactHeight: Bool { verticalSizeClass == .compact }

    /// 边栏盖在页面上，还是和页面并排。只看高度尺寸类：横屏手机是浮层（.prominentDetail），iPad 并排（.balanced），不随键盘或选中文稿变。
    /// 用不着边栏时哪种都看不出来，沿用上一次的：手机转屏就一次也不用换
    private var isOverlay: Bool { isCompactHeight || (!isWide && wasOverlay) }

    var body: some View {
        let realHorizontalSizeClass = horizontalSizeClass
        NavigationSplitView(columnVisibility: visibilityBinding) {
            Group {
                if isWide {
                    FileTreePanel(isSheet: false, clearsBackground: isOverlay)
                        .modifier(CompactHeightGlassSidebar(isActive: isOverlay))
                } else {
                    // 文件列表同时只有一份：面板里的那份也在的话，「在文件列表中显示」、点状态栏回到顶部会认错
                    Color.clear
                }
            }
            .navigationSplitViewColumnWidth(
                min: isOverlay ? 240 : 260,
                ideal: isOverlay ? 270 : 300,
                max: isOverlay ? 320 : 380
            )
            .toolbar(removing: .sidebarToggle)
        } detail: {
            TabDetailWorkspace(
                usesSidebar: isWide,
                isRegularWidth: realHorizontalSizeClass == .regular,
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
        }
        .navigationSplitViewStyle(SplitStyle(isOverlay: isOverlay))
        // 不管多宽都按常规宽度分栏：NavigationSplitView 在紧凑宽度会退化成单栏堆栈。横屏小屏手机（紧凑宽度）也要有边栏（v0.1.3 起的设计）；
        // 竖屏手机、窄窗口只是把边栏收着，和宽的时候是同一棵树
        .environment(\.horizontalSizeClass, .regular)
        .onChange(of: isOverlay, initial: true) { wasOverlay = $1 }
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
            get: { !isWide ? .detailOnly : isCompactHeight ? model.compactHeightSidebarVisibility : model.columnVisibility },
            set: { newValue in
                // 用不着边栏时系统自己改的不记，免得冲掉宽的时候的开合
                guard isWide else { return }
                if isCompactHeight {
                    model.compactHeightSidebarVisibility = newValue
                } else {
                    model.persistSidebarVisibility(newValue)
                }
            }
        )
    }

    private func setVisibility(_ visibility: NavigationSplitViewVisibility) {
        guard isWide else { return }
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

/// 浮层、并排两种系统样式就地换（折叠屏横着展开、合上）。两种各自排好，都包成 `AnyView`：它们的实际类型相同（iOS 27.3），
/// 系统认作同一棵树，只改参数。用 if/else 换 `.prominentDetail` 和 `.balanced`，或者在 `makeBody` 里分支，类型不一样，整棵都会重建。
/// 「类型相同」没有文档保证。哪天不同了，换样式时会重建一次，画面仍然是对的（编辑器由 `EditorContainerController` 的认领交接接住），
/// `testTurningAndResizingKeepsThePage` 会报出来。
private struct SplitStyle: NavigationSplitViewStyle {
    let isOverlay: Bool

    func makeBody(configuration: Configuration) -> some View {
        let overlay = ProminentDetailNavigationSplitViewStyle().makeBody(configuration: configuration)
        let beside = BalancedNavigationSplitViewStyle().makeBody(configuration: configuration)
        return isOverlay ? AnyView(overlay) : AnyView(beside)
    }
}

// MARK: - 窄屏常驻文件面板（底部是 Safari 式控制栏）

/// 系统把浮动面板斜着移向右下角。键盘弹出时直接关闭面板，只让原位置的画面竖直下滑。
/// 量圆角的视图铺满面板，转到窗口坐标就能得到系统缩放后玻璃的实际位置。
private final class FileSheetExit {
    weak var surface: UIView?
    private weak var snapshot: UIView?

    /// 系统包着面板内容、把它裁在圆角里的那一层
    private weak var clippingView: UIView?

    func cancel() {
        snapshot?.removeFromSuperview()
        snapshot = nil
    }

    /// 面板要不要把内容裁在自己的圆角里。总览的「＋」「✓」按住往外拖会鼓出胶囊，裁着的话顶上被切平一截；
    /// 那时面板里看得见的只有这条底栏，不裁也不会漏出别的。
    func clipsContent(_ clips: Bool) {
        if clippingView == nil {
            clippingView = sequence(first: surface?.superview, next: { $0?.superview }).lazy.compactMap { $0 }.first { $0.clipsToBounds }
        }
        clippingView?.clipsToBounds = clips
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
    /// 面板此刻在画面上多高。手指拖着、松手弹到某一档、点按钮拉开收起，都逐帧跟着变。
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
                    // 整块胶囊都接得住，从按钮、从边上起手都拖不动。点按区加在这一条上，不加在整块面板上：那样会把控制栏的旁白范围也撑大
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .contentShape(Rectangle())
                    .gesture(SheetDragBlocker(isActive: model.showsOverview))
                    .overviewControls(overview)
                    .allowsHitTesting(model.showsOverview)
                    .accessibilityHidden(true, isEnabled: !model.showsOverview)
            }
        }
        .onChange(of: overview.isLanded) { _, isLanded in exit.clipsContent(!isLanded) }
        .overlay(alignment: .top) {
            if let toast = model.toastMessage, model.fileTreeDetent == .large {
                ToastPill(message: toast)
                    .padding(.top, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.snappy(duration: 0.24), value: model.toastMessage)
        // 上限、下限都给，这一块多高就只由面板定，底栏撑不高它。键盘盖住收着的面板时，留给内容的地方比底栏还矮：
        // 撑得动的话，量到的高度变了，底栏离底边的距离（barInsets）跟着变，又撑出另一个高度，偶尔停不下来，整个App卡死
        .frame(minHeight: 0, maxHeight: .infinity)
        // 量忽略键盘安全区后的整块面板，避免弹窗输入改变列表显隐和底栏边距。
        .background { ShownHeightReader { liveHeight = $0 } }
        .ignoresSafeArea([.container, .keyboard], edges: .bottom)
        .background {
            ContainerCornerRadiusReader(onAttach: { exit.surface = $0 }) { cornerRadius = $0 }
                .ignoresSafeArea()
        }
        .presentationDetents([WindowModel.collapsedFileSheetDetent, .medium, .large], selection: $model.fileTreeDetent)
        // 手机转成横屏面板撤下前的首帧高度已变紧凑：系统默认把它当成盖住整屏的，也不再认「中等高度以下不压暗」，整屏会暗一下
        .presentationCompactAdaptation(.sheet)
        .presentationBackgroundInteraction(verticalSizeClass == .compact ? .enabled : .enabled(upThrough: .medium))
        .presentationDragIndicator(model.showsOverview ? .hidden : .visible)
        .interactiveDismissDisabled()
    }

    /// 底部控制栏，离面板两侧、底边的距离见 barInsets。
    private var controlBar: some View {
        let insets = barInsets
        return SheetControlBar(ownGlassAmount: reveal)
            .overviewChrome(overview, .blurs, holdsToggle: true)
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
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .sheet(item: $model.activeSheet) { sheet in
                SheetRouter(sheet: sheet, startsAtHalfHeight: horizontalSizeClass != .regular || verticalSizeClass != .regular)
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
    let onToggleSidebar: () -> Void
    let scrollChrome: ScrollChromeState
    let overview: OverviewTransition
    let isSoftwareKeyboardShown: Bool
    let isPageKeyboardShown: Bool
    let keyboardHeight: CGFloat

    @Environment(WindowModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// 等一会儿再拍的那一张
    @State private var snapshotRefresh: Task<Void, Never>?
    /// 等页面停稳，看收着的顶栏还收不收得住
    @State private var chromeSettling: Task<Void, Never>?
    /// 后台出错的横幅有多高，没有是 0。
    @State private var noticeHeight: CGFloat = 0
    /// 这一篇文稿自己的提示卡片（冲突、和原件断开、只读等）和「正在保存…」占了多高，没有是 0。
    @State private var pageCardInset: CGFloat = 0
    /// 缓存非键盘态的真实底部安全区高度，防止收起键盘过程中 safeAreaInsets.bottom 变动导致底栏跳动。
    @State private var stableBottomSafeArea: CGFloat = 0

    private var swipe: PageSwipe { model.screen.swipe }

    /// 标签条要不要出来，不管这会儿是宽是窄。
    private var wantsTabStrip: Bool { model.reservesTabStrip && !model.isAddressEditing }
    private var shouldShowTabStrip: Bool { usesSidebar && wantsTabStrip }

    /// 横屏手机（紧凑高度）打字时把顶栏收成小胶囊，多留几行正文（审计第四节 P1）。
    private var effectiveMinimized: Bool {
        if let forcedChromeProgress { return forcedChromeProgress == 0 }
        return scrollChrome.isCollapsed
    }

    /// 不跟着滚动走时顶栏固定在哪：编辑地址栏时展开，横屏手机改正文时收起，其余时候为 nil（跟着滚动）。
    private var forcedChromeProgress: CGFloat? {
        if model.isAddressEditing { return 1 }
        if verticalSizeClass == .compact && isPageKeyboardShown && model.currentDocument != nil { return 0 }
        return nil
    }

    /// 横屏手机正在打字：顶栏收成了小胶囊，下面一两行正文，再往下就是格式条和键盘。
    private var isTypingInCompactHeight: Bool { forcedChromeProgress == 0 }

    /// 顶栏完全展开占多高，不含安全区。
    private var expandedTopChromeInset: CGFloat { expandedTopChrome(hasTabStrip: model.reservesTabStrip) }

    private func expandedTopChrome(hasTabStrip: Bool) -> CGFloat {
        guard usesSidebar else { return 56 }
        return hasTabStrip ? 92 : verticalSizeClass == .compact ? 58 : 54
    }

    /// 页面顶上让出多少。顶栏跟着滚动收起时不变，正文不跟着跳。横屏手机打字时标签条固定收走了，不给它留地方：
    /// 照样留着的话，顶栏和格式条之间放不下一行，看得见的也被系统当成盖住了，自己滚走。
    private var pageTopInset: CGFloat {
        (isTypingInCompactHeight ? expandedTopChrome(hasTabStrip: false) : expandedTopChromeInset) + noticeInset
    }

    /// 有横幅时页面往下让多少：不盖住正文开头，别的提示卡片排在它下面隔 8pt。
    private var noticeInset: CGFloat { noticeHeight > 0 ? noticeHeight + 8 : 0 }

    /// 轻提示的顶边（`ToastPlacement`）。它那一层从状态栏下面开始，不再加安全区。
    /// 总览、快速打开盖着页面时看不见横幅和卡片，只看顶栏；竖屏手机的总览没有顶栏。
    private func toastTop(visibleBottom: CGFloat) -> CGFloat {
        let bar: CGFloat = if model.showsOverview {
            usesSidebar ? expandedTopChrome(hasTabStrip: false) : 0
        } else {
            effectiveMinimized ? 44 : expandedTopChrome(hasTabStrip: wantsTabStrip)
        }
        let hasCards = noticeInset + pageCardInset > 0 && !model.showsOverview && !model.isSearchPageShown
        return ToastPlacement.top(below: bar, cards: hasCards ? pageTopInset + pageCardInset : nil, visibleBottom: visibleBottom)
    }

    /// 窄屏底部是常驻文件面板的最低一档（80pt，缩小后显示约 68pt），正文能滚到它上方。
    private var expandedBottomChromeInset: CGFloat {
        usesSidebar ? 20 : 80
    }

    /// 根背景跟随当前页：起始页、设置用分组底色，横屏两侧不再露出白边（审计第二节第 2 条）。
    private var rootBackground: Color { model.pageBackground(of: model.currentTab) }

    var body: some View {
        GeometryReader { containerGeo in
            let isLandscape = containerGeo.size.width > containerGeo.size.height
            let topSafe = containerGeo.safeAreaInsets.top
            let bottomSafe = isSoftwareKeyboardShown ? stableBottomSafeArea : containerGeo.safeAreaInsets.bottom
            // 打字时顶栏和键盘之间放得下横幅（约 130pt）再加几行正文，横幅才出来。手机横屏、小的 iPad 横屏都放不下
            let typingHeight = containerGeo.size.height + containerGeo.safeAreaInsets.bottom - expandedTopChromeInset - keyboardHeight
            let hasRoomForNotice = !isPageKeyboardShown || typingHeight >= 240

            let scrollIndicatorBottom = bottomSafe + (usesSidebar ? 8 : expandedBottomChromeInset)

            let stage = OverviewStage(
                containerGeo, hasFloatingSidebar: verticalSizeClass != .compact, topChrome: expandedTopChromeInset
            )
            // 轻提示放在哪儿。没有轻提示时也算：平时不读`pageCardInset`的话，卡片出来不重算，头一回弹轻提示时用的是旧值
            // （docs/pitfalls/layout-and-sizing.md）。看得见的地方打字时到键盘为止，竖屏手机到文件面板为止：收着是底栏，拉到一半约占半屏，多算一点
            let panelHeight = usesSidebar ? 0 : model.fileTreeDetent == .medium
                ? stage.size.height * 0.55 - containerGeo.safeAreaInsets.bottom : expandedBottomChromeInset
            let pillTop = toastTop(visibleBottom: containerGeo.size.height
                - max(panelHeight, keyboardHeight - containerGeo.safeAreaInsets.bottom))
            let layout = PageLayout(
                whole: CGRect(origin: stage.originInWindow, size: stage.size),
                visible: stage.page.offsetBy(dx: stage.originInWindow.x, dy: stage.originInWindow.y),
                content: stage.contentInWindow, topInset: expandedTopChromeInset + noticeInset, isDark: colorScheme == .dark
            )
            let cardMargins = StartPageView.cardMargins(
                in: containerGeo.size.width, safeArea: containerGeo.safeAreaInsets, isRegularWidth: isRegularWidth
            )

            ZStack {
                if overview.isMounted {
                    TabOverviewView(overview: overview, stage: stage, usesSidebar: usesSidebar)
                    let metrics = OverviewGridMetrics(stage: stage, isRegularWidth: isRegularWidth, usesSidebar: usesSidebar)
                    ForEach(model.tabs) { tab in
                        OverviewFlightView(
                            overview: overview, tab: tab.id, flight: overview.flight(of: tab.id), stage: stage,
                            cardRadius: TabOverviewCard.cornerRadius(isLandscape: metrics.isLandscape), isClosable: model.tabs.count > 1
                        ) { OverviewImage(picture: model.overviewPicture(of: tab, isDark: colorScheme == .dark), virtualWidth: metrics.virtualWidth) }
                    }
                }
                OverviewPageLayer(
                    overview: overview, stage: stage, usesSidebar: usesSidebar, background: rootBackground,
                    tab: model.currentTab, isOverviewOpen: model.showsOverview
                ) {
            ZStack {
                // 底层全屏内容（不裁切顶部与底部，文字在顶栏柔和边缘虚化与液态玻璃下方平滑滚动）
                ZStack {
                    PagePushStage(push: model.screen.push, layout: layout, here: PageSwipe.Place(model), cornerRadius: overview.pageRadius) {
                    PageSwipeStage(swipe: swipe, layout: layout, here: PageSwipe.Place(model), cornerRadius: overview.pageRadius) {
                    // 当前页不强加销毁式 .id，交由 DocumentTabView + EditorHostView 切换保活子控制器
                    currentPageView(
                        for: model.currentPage,
                        tabID: model.selectedID,
                        topInset: pageTopInset,
                        bottomInset: expandedBottomChromeInset,
                        indicatorBottomInset: scrollIndicatorBottom,
                        topSafeArea: topSafe,
                        bottomSafeArea: bottomSafe,
                        cardMargins: cardMargins
                    )
                    .onPreferenceChange(PageCardInset.self) { pageCardInset = $0 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // 快速打开时背后的页面不给 VoiceOver 读、也不能被激活（审计第十节第 6 部分）
                    .accessibilityHidden(model.isAddressEditing)
                    } revealed: { destination in
                        if let page = destination.page {
                            trailPreviewView(
                                for: page,
                                topInset: expandedTopChromeInset + noticeInset,
                                bottomInset: expandedBottomChromeInset,
                                topSafeArea: topSafe,
                                bottomSafeArea: bottomSafe,
                                cardMargins: cardMargins
                            )
                        }
                    }
                    }

                    NoticeBanner(hasRoom: hasRoomForNotice)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { noticeHeight = $0 }
                        .padding(.horizontal, 12)
                        .padding(.top, topSafe + expandedTopChromeInset + 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .ignoresSafeArea(.container, edges: .top)

                    if model.isSearchPageShown {
                        QuickOpenOverlay(
                            usesSidebar: usesSidebar,
                            cardMargins: cardMargins,
                            bottomKeyboardInset: keyboardHeight
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                        // 不写的话，收走时它排到页面后面，看不到淡出，一下子就没了
                        .zIndex(1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            }
                } chrome: {
                    topChromeContainer
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            model.screen.topChromeHeight = height
                            model.moveScrollIndicators(below: topSafe + height + noticeInset)
                        }
                }

                // 画在页面和总览上面：总览开着时边栏照样能操作，它的结果也靠轻提示说
                if let toast = model.toastMessage, !(model.fileTreeDetent == .large && !usesSidebar) {
                    VStack {
                        ToastPill(message: toast)
                            .padding(.top, pillTop)
                        Spacer()
                    }
                    .animation(.snappy(duration: 0.24), value: pillTop)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .zIndex(80)
                }
            }
            .animation(.snappy(duration: 0.24), value: model.toastMessage)
            .background {
                PageSwipeInstaller(
                    canSwipeBack: model.canGoBackAlongTrail && !overview.isMounted && !model.isFileSheetExpanded,
                    canSwipeForward: model.currentTab.canGoForwardInHistory && !model.isAddressEditing && !overview.isMounted && !model.isFileSheetExpanded,
                    allowsContentSwipe: !model.isAddressEditing,
                    contentTop: topSafe + (effectiveMinimized ? 44 : expandedTopChromeInset),
                    // 竖屏手机、窄窗口也套着分栏，边栏是空的；横屏手机开着总览时，边栏不该盖到总览上
                    blocksSidebar: !usesSidebar || (verticalSizeClass == .compact && overview.isMounted),
                    isBusy: swipe.isTurning,
                    onBegan: { start in
                        model.screen.push.end()
                        // 从页面中间滑，打着字时容易碰到：先不收键盘，退回来还能接着写，真返回了再收。候选列表不跟着页面走，先收起
                        if start != .content { model.dismissKeyboard() }
                        model.existingSession(for: model.currentTab)?.existingEditorController(for: model.windowID)?.dismissLinkCompletion()
                        restoreChrome()
                        swipe.begin(back: start != .rightEdge, in: model)
                    },
                    onChanged: { swipe.move(to: $0) },
                    onEnded: { swipe.release(velocity: $0, acceleration: $1, pageWidth: layout.whole.width, in: model) },
                    onCancelled: { swipe.comeBack(in: model) }
                )
            }
            .animation(.addressBar, value: model.isAddressEditing)
            // 只管标签条自己冒出来、收走。转屏时它跟着换了布局才出现，不能算：那样整页会套上这条动画，编辑区一帧帧地改宽度、重排。
            // 总览开着时也不能：卡片的缩小、补位会换成这一条，关到一个都不剩时旧卡片还会淡着叠在放大的页面上
            .transaction(value: wantsTabStrip) { transaction in
                if usesSidebar, !overview.isMounted, !transaction.disablesAnimations { transaction.animation = .snappy(duration: 0.24) }
            }
            .onChange(of: layout, initial: true) { _, layout in model.screen.layout = layout }
            .onChange(of: [topSafe, noticeInset], initial: true) { _, _ in
                model.moveScrollIndicators(below: topSafe + model.screen.topChromeHeight + noticeInset)
            }
            .onChange(of: effectiveMinimized, initial: true) { _, isMinimized in model.screen.isTopChromeExpanded = !isMinimized }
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
                // 放开以后从固定着的样子接着来：横屏打字时收着的，收起键盘还收着
                if let forced { scrollChrome.hold(collapsed: forced == 0) } else { settleChrome() }
            }
            .onChange(of: ShownPage(tab: model.selectedID, entry: model.currentTab.currentEntry)) { old, new in
                if let document = new.entry.page.documentPath, old.entry.page.documentPath == document {
                    // 同一篇在编辑和预览之间切换（在原位，或者换到它的预览标签页）：顶栏收着的还收着，展开的还展开
                    scrollChrome.hold(collapsed: scrollChrome.isCollapsed)
                    settleChrome()
                } else {
                    restoreChrome()
                }
                scheduleSnapshotRefresh()
            }
            // 转屏、窗口拉窄拉宽：整页不重建，也就不会再来一次 onAppear
            .onChange(of: [isLandscape, usesSidebar]) { _, _ in
                stableBottomSafeArea = containerGeo.safeAreaInsets.bottom
                scheduleSnapshotRefresh()
            }
            .onChange(of: overview.isMounted) { _, _ in
                scheduleSnapshotRefresh()
            }
            .onChange(of: model.isCurrentPageDrawn) { _, isDrawn in
                // 网页画得慢，切过去时那一张没拍成，顶栏也还没看收不收得住
                if isDrawn {
                    settleChrome()
                    scheduleSnapshotRefresh()
                }
            }
            .onChange(of: swipe.isActive || model.screen.push.ride != nil) { _, isMoving in
                // 滑着的时候、过场的时候、画面还盖着的时候轮到的那一张没拍成
                if !isMoving { scheduleSnapshotRefresh() }
            }
            .onChange(of: model.screen.push.ride == nil) { _, isStill in if isStill { model.correctPreviewAccessibility() } }
            .onChange(of: colorScheme) { _, _ in
                // 旧截图不清：颜色对不上的不拿来用（TabThumbnail）
                scheduleSnapshotRefresh()
            }
        }
        // 整个详情工作区忽略键盘底部安全区，确保键盘收起瞬间底栏容器几何尺寸零抖动（编辑器自身监听键盘高度留白）
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    /// 屏幕上是哪一页。起始页、停在同一级的设置可以开几个标签页，只看是哪种页分不出换过。
    private struct ShownPage: Equatable {
        let tab: UUID, entry: TabHistoryEntry
    }

    private func handleScrollChromeUpdate(_ sample: ScrollChromeSample) {
        // 盖着的画面不动，手指一滚就撤，露出底下跟着滚的真页面。网页还没画出来的不撤，撤了是一片白
        if sample.phase == .dragBegan, model.isCurrentPageDrawn { swipe.uncover(in: model) }
        guard forcedChromeProgress == nil else { return }
        scrollChrome.handle(sample)
    }

    /// 从总览里放大出来时顶栏跟着页面一起缩放，自己再展开一遍会露出来，直接到位。
    private func restoreChrome() {
        scrollChrome.restore(animated: !overview.isMounted)
    }

    /// 页面换了样子，等它停稳再看：停在最顶上、短得滚不动的，收着的顶栏要展开。网页还没画出来时不算，画好了会再来。
    private func settleChrome() {
        chromeSettling?.cancel()
        chromeSettling = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, forcedChromeProgress == nil, model.isCurrentPageDrawn, let page = model.currentScrollView else { return }
            scrollChrome.settle(on: ScrollChromeSample(.scrolled, scrollView: page))
        }
    }

    /// 换一次页，标签页、页面、画好没有几处都来要，只拍最后一次。
    private func scheduleSnapshotRefresh() {
        snapshotRefresh?.cancel()
        snapshotRefresh = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            // 拍一张要占住主线程两三帧。滚动时主线程不走默认模式，排在这里就会等到停下来再拍
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated { model.captureCurrentTabSnapshot() }
            }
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
                if usesSidebar {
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
        indicatorBottomInset: CGFloat,
        topSafeArea: CGFloat,
        bottomSafeArea: CGFloat,
        cardMargins: EdgeInsets
    ) -> some View {
        let insets = ListPageInsets(
            cardMargins: cardMargins, chromeTop: topInset - noticeInset, notice: noticeInset, chromeBottom: bottomInset,
            topSafeArea: topSafeArea, bottomSafeArea: bottomSafeArea
        )
        switch page {
        // 起始页、设置铺满整个窗口，左右的浮动边栏、横屏刘海由它们自己往里缩（cardMargins）：
        // 只忽略上下两边时，横屏顶栏后面的边缘虚化在两侧断开（作者指出，对照「Claude」App的顶栏）；
        // 与.keyboard合并在同一次调用里，避免编辑地址栏弹键盘时底部退缩34pt（主屏指示条高度）。
        case .startPage:
            StartPageSnapshotHost(usesSidebar: usesSidebar, insets: insets, onScroll: handleScrollChromeUpdate)
                .ignoresSafeArea([.container, .keyboard])
        case .settings(let place):
            let id = SettingsPageID(tab: tabID, place: place)
            SettingsPageHost(id: id, insets: insets, onScroll: handleScrollChromeUpdate)
                .id(id)
                .ignoresSafeArea([.container, .keyboard])
        // 三种页写在一处：同一篇在它们之间切换时视图身份不变，编辑器和预览网页都不重建
        case .document(let path), .preview(let path), .splitPreview(let path):
            DocumentTabView(
                tabID: tabID,
                path: path,
                chromeTopInset: topInset,
                chromeBottomInset: bottomInset,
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
        topInset: CGFloat,
        bottomInset: CGFloat,
        topSafeArea: CGFloat,
        bottomSafeArea: CGFloat,
        cardMargins: EdgeInsets
    ) -> some View {
        let insets = ListPageInsets(
            cardMargins: cardMargins, chromeTop: topInset - noticeInset, notice: noticeInset, chromeBottom: bottomInset,
            topSafeArea: topSafeArea, bottomSafeArea: bottomSafeArea
        )
        switch page {
        case .startPage:
            StartPageView(usesSidebar: usesSidebar, insets: insets)
        case .settings(let place):
            // 就是那一级自己，停在离开时的地方
            let id = SettingsPageID(tab: model.selectedID, place: place)
            SettingsPageHost(id: id, insets: insets)
                .id(id)
                .ignoresSafeArea([.container, .keyboard])
        case .document(let path), .preview(let path), .splitPreview(let path):
            ScrollView {
                Text(model.trailSnippet(for: path))
                    .accessibilityHidden(true)
                    .font(.body)
                    .frame(maxWidth: 700, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.top, topSafeArea + topInset + 14)
                    .padding(.bottom, bottomSafeArea + bottomInset + 24)
                    .frame(maxWidth: .infinity)
            }
            .ignoresSafeArea([.container, .keyboard], edges: [.top, .bottom])
            .background(model.pageBackground(of: page).ignoresSafeArea())
        }
    }
}

private extension WindowModel {
    /// 宽屏顶栏下面要不要留标签条那一行（不随地址栏编辑态变化，避免点地址栏时底层编辑器跳动）。
    var reservesTabStrip: Bool { alwaysShowTabStripOnWide || tabs.count >= 2 }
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
            // 滚到中间时，预览的正文从这里开始（DocumentTabView 的 topContentInset），卡片从编辑区、预览都有内容的地方开始
            contentTop: safe.top + topChrome + 4
        )
    }
}

// MARK: - 页面这一层（总览开合时当卡片缩放的那一整块）

/// 顶栏在不在卡片里：横屏、iPad 整块一起缩；竖屏手机只缩页面，顶栏留在原地淡出（照 Safari）。
/// 卡片里外各有一条 `safeAreaBar`，都一直在，顶栏放进其中一条，另一条空着：转屏时搬的只是顶栏，页面不重建。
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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // 原生 iOS 26/27 顶栏安全区条：自动在顶部悬浮栏与标签条后方提供系统柔和边缘虚化，防止下方文字生硬映出
        page()
            .safeAreaBar(edge: .top, spacing: 0) {
                if usesSidebar { chrome().overviewChrome(overview, .fades) }
            }
            .background(background.ignoresSafeArea())
            .modifier(card)
            .safeAreaBar(edge: .top, spacing: 0) {
                if !usesSidebar { chrome().overviewChrome(overview, .drifts) }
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
            OverviewImage(picture: model.overviewPicture(of: tab, isDark: colorScheme == .dark), virtualWidth: metrics.virtualWidth)
        }
    }
}

struct ToastPill: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .glassEffect(.regular, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
            // 字多的时候也不顶到屏幕边，和横幅、卡片一样宽
            .padding(.horizontal, 12)
            // 两秒就收，旁白来不及点到它，出来就念
            .onChange(of: message, initial: true) { AccessibilityNotification.Announcement(message).post() }
    }
}
