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
//   · 标签页总览使用系统原生 .fullScreenCover + .navigationTransition(.zoom) 与纯内容截图。

import MarkdownCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct WorkspaceShell: View {
    @Environment(WindowModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @Namespace private var overviewZoomNS
    /// 本窗口的编辑器正在输入（只认斟酌自己的文本视图，提示框里的输入框不算）。
    @State private var isEditorFocused = false
    /// 有弹窗显示时冻结常驻面板的显隐，免得面板收起时把从它上面弹出的东西一起带走。
    @State private var pinnedSheetVisibility: Bool?

    var body: some View {
        GeometryReader { geometry in
            let usesSidebar = horizontalSizeClass == .regular
                || (verticalSizeClass == .compact && geometry.size.width >= 560)
            let sheetVisible = persistentSheetVisible(usesSidebar: usesSidebar)

            ZStack {
                if usesSidebar {
                    SidebarShell(overviewZoomNS: overviewZoomNS)
                } else {
                    TabDetailWorkspace(
                        usesSidebar: false,
                        isRegularWidth: false,
                        isWideChrome: false,
                        overviewZoomNS: overviewZoomNS,
                        onToggleSidebar: { model.toggleSidebarFromCommand() }
                    )
                }
            }
            // 弹窗挂在当前可见的那一层：常驻面板在显示时从面板上弹出，否则从主界面弹出
            .modifier(WindowModals(isActive: !sheetVisible, overviewZoomNS: overviewZoomNS))
            .sheet(isPresented: Binding(
                get: { sheetVisible },
                set: { _ in }
            )) {
                PersistentFileSheet(overviewZoomNS: overviewZoomNS)
                    .environment(model)
                    // 顶上的「文件」标题栏、底部的控制栏下都用柔和的滚动边缘效果
                    .scrollEdgeEffectStyle(.soft, for: .vertical)
                    .preferredColorScheme(model.editorPreferences.theme.colorScheme)
                    .modifier(WindowModals(isActive: sheetVisible, overviewZoomNS: overviewZoomNS))
            }
            .onAppear {
                model.usesSidebarLayout = usesSidebar
            }
            .onChange(of: usesSidebar) { _, newValue in
                model.usesSidebarLayout = newValue
                if newValue {
                    model.collapsePersistentFileSheet()
                }
            }
            .onChange(of: model.hasAnyModalPresented) { _, presented in
                pinnedSheetVisibility = presented ? sheetVisible : nil
            }
        }
        // 外层量到的尺寸不受键盘影响（审计第一节第 2 条的根因之一）
        .ignoresSafeArea(.keyboard)
        // 所有顶栏下的滚动边缘效果统一用柔和样式（作者定，2026-12-09）
        .scrollEdgeEffectStyle(.soft, for: .top)
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { note in
            if isOwnEditor(note.object) {
                isEditorFocused = true
                // 面板在中等高度时直接点背后的正文：结束编辑后面板应回到最低一档，不要又弹回半屏
                if model.isFileSheetExpanded { model.collapsePersistentFileSheet() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidEndEditingNotification)) { note in
            if isOwnEditor(note.object) { isEditorFocused = false }
        }
    }

    /// 窄屏常驻文件面板此刻是否显示：编辑正文、编辑地址栏时收起；有弹窗时保持弹出那一刻的状态。
    private func persistentSheetVisible(usesSidebar: Bool) -> Bool {
        guard !usesSidebar else { return false }
        if let pinned = pinnedSheetVisibility { return pinned }
        return !isEditorFocused && !model.isAddressEditing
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
    let overviewZoomNS: Namespace.ID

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
                overviewZoomNS: overviewZoomNS,
                onToggleSidebar: toggleSidebar
            )
            // 详情列还原真实的尺寸类：横屏小屏手机不会因此被当成宽屏去并排预览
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

private struct PersistentFileSheet: View {
    let overviewZoomNS: Namespace.ID
    @Environment(WindowModel.self) private var model

    var body: some View {
        @Bindable var model = model
        // 控制栏用 safeAreaBar 放在面板底部（实验 08 的方案 B，作者定）。收在最低一档时面板本身就是一块胶囊：
        // 拖动条在顶上，5 个按钮在胶囊里上下居中，控制栏不垫自己的玻璃（同「查找」收起时）；
        // 上拉到中等、全高后控制栏才垫上玻璃胶囊，贴近面板底边（同「查找」），文件列表从它下面滚过。
        // 最低一档 80pt（作者定），控制栏 52pt，收起时上下各留 14pt。原先是上 20、下 8，按钮偏下（作者指出）。
        // 系统把收起的面板整体缩小约 0.85 显示（13 mini 上 375pt 宽的内容缩进 319pt 宽的玻璃），80pt 显示出来约 68pt。
        NavigationStack {
            FileTreePanel(isSheet: true)
                // 收在最低一档时只露出控制栏：列表淡出，标题栏藏起来（不藏的话「文件」和「＋」会叠在控制栏上）
                .opacity(model.isFileSheetExpanded ? 1 : 0)
                .accessibilityHidden(!model.isFileSheetExpanded)
                .toolbar(model.isFileSheetExpanded ? .visible : .hidden, for: .navigationBar)
                // safeAreaBar 挂在导航栈里面的列表上：挂在导航栈外面时列表留的底部空白不够，
                // 滚到底最后一行仍压在控制栏下面（iPhone 13 mini 模拟器实测）
                .safeAreaBar(edge: .bottom) {
                    SheetControlBar(overviewZoomNS: overviewZoomNS, showsOwnGlass: model.isFileSheetExpanded)
                        .padding(.horizontal, 12)
                        .padding(.bottom, Self.barBottomInset(for: model.fileTreeDetent))
                }
                // 面板里不给主屏指示条留安全区，控制栏离面板底边多远全由 barBottomInset 定。
                // 留着的话中等高度时控制栏离面板底边约 40pt，比「查找」高出一截（作者要求调低）。
                // 要挂在导航栈里面、safeAreaBar 之后：挂在导航栈外面不起作用，导航栈照样把安全区传给里面（模拟器实测）
                .ignoresSafeArea(.container, edges: .bottom)
        }
        .overlay(alignment: .top) {
            if model.fileTreeDetent == .large, let toast = model.toastMessage {
                ToastPill(message: toast)
                    .padding(.top, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.snappy(duration: 0.24), value: model.toastMessage)
        .animation(.easeInOut(duration: 0.2), value: model.isFileSheetExpanded)
        .presentationDetents([WindowModel.collapsedFileSheetDetent, .medium, .large], selection: $model.fileTreeDetent)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled()
    }

    /// 控制栏离面板底边的距离。
    /// 收起：上下留白相等，按钮在胶囊里上下居中。
    /// 中等高度：面板浮在屏幕底边上方约 8pt，离面板底边 12pt，和两侧一样，也正好让开主屏指示条（同「查找」）。
    /// 全高：面板一直到屏幕底边，留 20pt 让开主屏指示条，和中等高度时离屏幕底边的距离差不多。
    private static func barBottomInset(for detent: PresentationDetent) -> CGFloat {
        if detent == WindowModel.collapsedFileSheetDetent {
            return (WindowModel.collapsedFileSheetHeight - SheetControlBar.height) / 2
        }
        return detent == .large ? 20 : 12
    }
}

// MARK: - 本窗口的弹窗、提示框、总览与文件选择器（挂在当前可见的那一层）

private struct WindowModals: ViewModifier {
    let isActive: Bool
    let overviewZoomNS: Namespace.ID

    @Environment(WindowModel.self) private var model
    @State private var createNameText = ""
    @State private var renameText = ""
    @State private var importerRequest: FileImporterRequest?

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .sheet(item: Binding<ActiveSheet?>(
                get: { isActive ? model.activeSheet : nil },
                set: { if isActive { model.activeSheet = $0 } }
            )) { sheet in
                SheetRouter(sheet: sheet)
                    .environment(model)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .preferredColorScheme(model.editorPreferences.theme.colorScheme)
            }
            .fullScreenCover(isPresented: Binding(
                get: { isActive && model.showsOverview },
                set: { if isActive { model.showsOverview = $0 } }
            )) {
                TabOverviewView()
                    .environment(model)
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .preferredColorScheme(model.editorPreferences.theme.colorScheme)
                    .navigationTransition(.zoom(sourceID: "tabsOverviewSource", in: overviewZoomNS))
            }
            .fileImporter(
                isPresented: Binding(
                    get: { isActive && model.fileImporterRequest != nil },
                    set: { if isActive && !$0 { model.fileImporterRequest = nil } }
                ),
                allowedContentTypes: importerContentTypes,
                allowsMultipleSelection: false
            ) { result in
                guard let request = importerRequest else { return }
                importerRequest = nil
                switch result {
                case .success(let urls):
                    guard let url = urls.first else {
                        model.fileImporterRequest = nil
                        return
                    }
                    model.handleFileImporterResult(.success(url), request: request)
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
                    get: { isActive && model.createItemRequest != nil },
                    set: { if isActive && !$0 { model.createItemRequest = nil } }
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
                    Text("在“\(WorkspacePath.name(of: req.folder))”中创建。不填名称则使用“\(req.defaultName)”。")
                }
            }
            .onChange(of: model.createItemRequest) { _, req in
                if req != nil { createNameText = "" }
            }
            .alert(
                "重新命名",
                isPresented: Binding(
                    get: { isActive && model.renameRequest != nil },
                    set: { if isActive && !$0 { model.renameRequest = nil } }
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
                if let req { renameText = WorkspacePath.name(of: req.path) }
            }
            .alert(
                deleteTitle,
                isPresented: Binding(
                    get: { isActive && model.pendingDeleteRequest != nil },
                    set: { if isActive && !$0 { model.pendingDeleteRequest = nil } }
                )
            ) {
                Button("取消", role: .cancel) { model.pendingDeleteRequest = nil }
                Button(model.pendingDeleteRequest?.isPermanentFallback == true ? "永久删除" : "删除", role: .destructive) {
                    if let req = model.pendingDeleteRequest {
                        model.confirmDelete(req)
                    }
                }
            } message: {
                if model.pendingDeleteRequest?.isPermanentFallback == true {
                    Text("这个位置不支持“最近删除”。永久删除后不能恢复。")
                } else {
                    Text("项目会移到“最近删除”，可以在“文件”App中恢复。")
                }
            }
            .alert(
                moveConflictTitle,
                isPresented: Binding(
                    get: { isActive && model.pendingMoveConflict != nil },
                    set: { if isActive && !$0 { model.pendingMoveConflict = nil } }
                )
            ) {
                Button("替换", role: .destructive) {
                    if let pending = model.pendingMoveConflict {
                        model.resolveMoveConflict(pending, policy: .replace)
                    }
                }
                Button("保留两者") {
                    if let pending = model.pendingMoveConflict {
                        model.resolveMoveConflict(pending, policy: .keepBoth)
                    }
                }
                Button("跳过", role: .cancel) {
                    if let pending = model.pendingMoveConflict {
                        model.resolveMoveConflict(pending, policy: .skip)
                    }
                }
            } message: {
                Text("目标文件夹里已有同名项目。替换会把原有项目移到“最近删除”。")
            }
            .alert(
                globalReplaceTitle,
                isPresented: Binding(
                    get: { isActive && model.pendingGlobalReplace != nil },
                    set: { if isActive && !$0 { model.pendingGlobalReplace = nil } }
                )
            ) {
                Button("取消", role: .cancel) { model.pendingGlobalReplace = nil }
                Button("全部替换", role: .destructive) {
                    if let pending = model.pendingGlobalReplace {
                        model.confirmGlobalReplace(pending)
                    }
                }
            } message: {
                if let pending = model.pendingGlobalReplace {
                    Text("在\(pending.filePaths.count)个文稿中把“\(pending.needle)”替换为“\(pending.replacement)”。已打开的文稿可以撤销，其余文稿会直接保存。只处理UTF-8文稿。")
                }
            }
            .alert(
                model.pendingErrorAlert?.title ?? "",
                isPresented: Binding(
                    get: { isActive && model.pendingErrorAlert != nil },
                    set: { if isActive && !$0 { model.pendingErrorAlert = nil } }
                )
            ) {
                Button("好", role: .cancel) { model.pendingErrorAlert = nil }
            } message: {
                if let message = model.pendingErrorAlert?.message {
                    Text(message)
                }
            }
            .alert(
                "打开外部链接？",
                isPresented: Binding(
                    get: { isActive && model.pendingExternalURL != nil },
                    set: { if isActive && !$0 { model.pendingExternalURL = nil } }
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
                "找不到文稿",
                isPresented: Binding(
                    get: { isActive && model.pendingMissingLocalLink != nil },
                    set: { if isActive && !$0 { model.pendingMissingLocalLink = nil } }
                )
            ) {
                if let suggested = model.pendingMissingLocalLink?.suggestedPath {
                    Button("新建并打开") {
                        model.pendingMissingLocalLink = nil
                        model.createDocumentAtFullPath(suggested)
                    }
                }
                Button("好", role: .cancel) { model.pendingMissingLocalLink = nil }
            } message: {
                if let missing = model.pendingMissingLocalLink {
                    Text("链接“\(missing.rawLink)”指向的文稿不存在或已被移动。")
                }
            }
            .alert(
                "从列表中移除“\(model.pendingRemoveWorkspace ?? "")”？",
                isPresented: Binding(
                    get: { isActive && model.pendingRemoveWorkspace != nil },
                    set: { if isActive && !$0 { model.pendingRemoveWorkspace = nil } }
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
                "删除文件夹“\(model.pendingDeleteAppFolder ?? "")”？",
                isPresented: Binding(
                    get: { isActive && model.pendingDeleteAppFolder != nil },
                    set: { if isActive && !$0 { model.pendingDeleteAppFolder = nil } }
                )
            ) {
                Button("取消", role: .cancel) { model.pendingDeleteAppFolder = nil }
                Button("删除", role: .destructive) {
                    if let target = model.pendingDeleteAppFolder {
                        model.pendingDeleteAppFolder = nil
                        model.deleteAppDocumentsWorkspace(named: target)
                    }
                }
            } message: {
                Text("文件夹及其中的项目会移到“最近删除”。")
            }
    }

    private var importerContentTypes: [UTType] {
        switch importerRequest ?? model.fileImporterRequest {
        case .externalFolder: [.folder]
        case .singleFile: [.item]
        case nil: [.folder]
        }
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

    private var globalReplaceTitle: String {
        guard let pending = model.pendingGlobalReplace else { return "" }
        return "替换\(pending.matchCount)处？"
    }
}

// MARK: - 详情工作区（全屏穿透滚动 + 原生 .safeAreaBar 柔和边缘虚化 + Safari 自动收起）

private struct TabDetailWorkspace: View {
    let usesSidebar: Bool
    let isRegularWidth: Bool
    let isWideChrome: Bool
    let overviewZoomNS: Namespace.ID
    let onToggleSidebar: () -> Void

    @Environment(WindowModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @State private var edgeDragOffset: CGFloat = 0
    @State private var isEdgeDragging = false
    @State private var isKeyboardVisible = false
    @State private var keyboardHeight: CGFloat = 0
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

    /// 横屏手机（紧凑高度）打字时把顶栏收成小胶囊，多留几行正文（审计第四节 P1）。
    private var effectiveMinimized: Bool {
        guard !model.isAddressEditing, model.currentDocument != nil else { return false }
        if isKeyboardVisible {
            return verticalSizeClass == .compact
        }
        return isChromeMinimized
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
            // 原生 iOS 26/27 顶栏安全区条：自动在顶部悬浮栏与标签条后方提供系统柔和边缘虚化，防止下方文字生硬映出
            .safeAreaBar(edge: .top, spacing: 0) {
                topChromeContainer
            }
            .background(rootBackground.ignoresSafeArea())
            .background {
                ScreenEdgeSwipeInstaller(
                    canSwipeBack: model.canGoBackAlongTrail && !model.showsOverview && !model.isFileSheetExpanded,
                    canSwipeForward: model.currentTab.canGoForwardInHistory && !model.isAddressEditing && !model.showsOverview && !model.isFileSheetExpanded,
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
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
                keyboardHeight = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.height ?? 0
                if !model.isAddressEditing {
                    isKeyboardVisible = true
                    if verticalSizeClass != .compact {
                        restoreChrome()
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                isKeyboardVisible = false
                keyboardHeight = 0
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
            // 常规高度时不额外下移：顶栏按钮与边栏导航栏里的「文件」「＋」中线对齐（照 Safari，iPad 13 英寸上都在 y=54）
            .padding(.top, verticalSizeClass == .compact ? 10 : 0)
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
            // 只忽略上下两边：左右要留出 iPad 浮动边栏和横屏刘海，否则内容会铺到边栏底下。
            // 横屏两侧的灰底由外层的 rootBackground 铺满（审计第二节第 2 条）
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
