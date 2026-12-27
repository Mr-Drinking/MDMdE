// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 每个窗口自己的状态与操作（ADR-006 / ADR-007）：标签页列表、选中项、最近关闭、快速打开与全文搜索、面板/弹窗与轻提示状态，
// 支持多窗口同时浏览不同文档。跨窗口共享的部分在 SharedAppStore.swift。
//
// 这个文件放存储属性、生命周期、当前标签页的派生属性、弹窗互斥和共享；其余操作按职责放在扩展里：
//   · WindowModel+Tabs.swift：选中、新建、复制、重排、重新打开标签页，总览的开合和卡片，预览与查找，标签页的标题；
//   · WindowModel+Pictures.swift：离开一页时拍一张，留给总览的卡片和侧滑垫底；
//   · WindowModel+Navigation.swift：后退前进、打开文稿和链接，离开文稿、关标签页之前先把文稿存好的事务；
//   · WindowModel+Search.swift：路径直达、全文搜索；
//   · WindowModel+FileOperations.swift：新建、导入、拷贝剪切粘贴、改名、移动、删除；
//   · WindowModel+Persistence.swift：路径变了以后改本窗口里的引用，存取上次的标签页；
//   · WindowModel+Dialogs.swift：提示框、文件选择器、快速查看排成一条队列，一次只出一个。
// 改名/移动/删除/卸载工作区前均先 await 会话保存与关闭，所有写盘走 NSFileCoordinator，绝不写回旧路径复活文件。

import Foundation
import MarkdownCore
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 按窗口独立的状态与操作模型

@Observable
final class WindowModel {
    /// 窄屏常驻文件面板最低一档的高度：只露出拖动条和底部的控制栏（实验 08，作者定 80pt）。
    static let collapsedFileSheetHeight: CGFloat = 80
    static let collapsedFileSheetDetent = PresentationDetent.height(collapsedFileSheetHeight)

    let windowID: UUID
    let shared: SharedAppStore
    private var persistsPrimaryTabs: Bool

    var isPrimaryTabPersistence: Bool { persistsPrimaryTabs }

    func promoteToPrimaryTabPersistence() {
        persistsPrimaryTabs = true
        saveTabs()
        shared.thumbnailDisk?.keepOnly(documentsByTab)
        for (tab, thumbnail) in tabSnapshots { shared.thumbnailDisk?.save(thumbnail, tab: tab) }
    }

    weak var windowScene: UIWindowScene? {
        didSet { dialogPresenter.advance() }
    }
    /// 窗口在前台、能操作。横幅据此判断有没有真的露出来过（`NoticeBanner`）。
    var isSceneActive = false

    var store: WorkspaceStore { shared.store }
    var sessions: DocumentSessionPool { shared.sessions }

    var editorPreferences: EditorPreferences {
        get { shared.editorPreferences }
        set { shared.editorPreferences = newValue }
    }
    var previewMode: PreviewMode {
        get { shared.previewMode }
        set { shared.previewMode = newValue }
    }
    var navBehavior: NavButtonBehavior {
        get { shared.navBehavior }
        set { shared.navBehavior = newValue }
    }
    var openPlacement: OpenPlacement {
        get { shared.openPlacement }
        set { shared.openPlacement = newValue }
    }

    var remoteMedia: RemoteMediaPolicy {
        get { shared.remoteMedia }
        set { shared.remoteMedia = newValue }
    }

    var alwaysShowTabStripOnWide: Bool {
        get { shared.alwaysShowTabStripOnWide }
        set { shared.alwaysShowTabStripOnWide = newValue }
    }
    var imagePasteFormat: ImagePasteFormat {
        get { shared.imagePasteFormat }
        set { shared.imagePasteFormat = newValue }
    }
    var defaultCreateLocation: DefaultCreateLocation {
        get { shared.defaultCreateLocation }
        set { shared.defaultCreateLocation = newValue }
    }
    /// 是否允许将默认新建位置设为 iCloud（仅在专属 iCloud 容器可用时开放）。
    var canCreateInICloud: Bool {
        store.isICloudContainerAvailable
    }
    /// 当前实际生效的默认新建位置：iCloud 不可用或已关闭时始终落回本地。
    var effectiveDefaultCreateLocation: DefaultCreateLocation {
        canCreateInICloud ? defaultCreateLocation : .local
    }
    var copyPathStyle: CopyPathStyle {
        get { shared.copyPathStyle }
        set { shared.copyPathStyle = newValue }
    }
    var syncsPreferencesWithICloud: Bool {
        get { shared.syncsPreferencesWithICloud }
        set { shared.syncsPreferencesWithICloud = newValue }
    }

    var isConfirmingPreferencesSync: Bool { shared.isConfirmingPreferencesSync }
    var isICloudDriveEnabled: Bool {
        shared.isICloudDriveEnabled
    }
    var isDisablingICloudDrive: Bool {
        shared.isDisablingICloudDrive
    }
    var iCloudState: ICloudAvailabilityState {
        shared.iCloudState
    }

    func enableICloudDrive() {
        shared.enableICloudDrive()
    }

    func displayPath(of path: String) -> String {
        WorkspacePath.displayPath(of: path)
    }

    func displayParent(of path: String) -> String {
        WorkspacePath.displayParent(of: path)
    }

    /// 「拷贝路径」。
    func copyPath(of path: String) {
        // 链接里的文件夹要用 `/` 收尾：旁边有同名的文稿时，不写就指到那一篇去了
        let address = LinkAddress.encoded(displayPath(of: path)) + (store.isFolder(path) ? "/" : "")
        CopiedPath.copy(WorkspacePath.copyablePath(of: path, style: copyPathStyle), address: address)
    }

    /// 设置的总是写全的：不写开头打不开。
    func copyPath(of place: SettingsPlace) {
        let path = settingsMap.path(to: place)
        CopiedPath.copy(path, address: LinkAddress.encoded(path))
    }
    var expanded: Set<String> {
        get { shared.expanded }
        set { shared.expanded = newValue }
    }
    var favorites: [String] { shared.favorites }
    var recent: [String] {
        get { shared.recent }
        set { shared.recent = newValue }
    }

    // MARK: 本窗口标签页与历史（独立状态，支持多窗口同时浏览不同文档）

    /// 仅在本次运行内绑定正在显示的那一页，不把会话ID写进标签页历史。
    @ObservationIgnored var sessionIDByTab: [UUID: SessionID] = [:]
    /// 已明确放弃的页仍在批量关闭事务时，渲染不能按路径给它换一个会话。
    var discardedCloseBindings: [UUID: SessionID] = [:]
    var tabs: [BrowserTab] = [] {
        didSet {
            // 要在下面改会话的绑定以前：离开的那一页还要按原来的绑定找会话
            if let old = oldValue.first(where: { $0.id == selectedID }), old.currentPage != currentPage { pageLeft(old) }
            let oldDocuments = Dictionary(oldValue.map { ($0.id, $0.documentPath) }, uniquingKeysWith: { first, _ in first })
            let live = Set(tabs.map(\.id))
            sessionIDByTab = sessionIDByTab.filter { live.contains($0.key) }
            if discardedCloseBindings.keys.contains(where: { !live.contains($0) }) {
                discardedCloseBindings = discardedCloseBindings.filter { live.contains($0.key) }
            }
            // 在原位换成同一篇的另一种页，会话还是那一个：按路径重新找，断开的旧页会换成后来占了这个路径的另一篇
            for tab in tabs where oldDocuments[tab.id] != .some(tab.documentPath) {
                discardedCloseBindings.removeValue(forKey: tab.id)
                sessionIDByTab[tab.id] = tab.documentPath.flatMap { sessions.existingSession(for: $0)?.id }
            }
            saveTabs()
            // 关掉的、换了页的，磁盘上的画面当场删，不管有没有取回来过
            if isPrimaryTabPersistence { shared.thumbnailDisk?.keepOnly(documentsByTab) }
            forgetClosedSettings()
            // 拿掉的是当前页时先不说，等选好接替的那一页一起说
            if live.contains(selectedID) { announceAgain(\.tabs) }
        }
    }

    var selectedID: UUID {
        didSet {
            if selectedID != oldValue {
                if let old = tabs.first(where: { $0.id == oldValue }) { pageLeft(old) }
                // 换到同一篇的另一种页，还是眼前这个编辑区：标签条出来、收走，再变窄、变宽，是先后两步，都要停在此刻这一行
                existingSession(for: currentTab)?.existingEditorController(for: windowID)?.holdTopLine()
            }
            overview.heroID = selectedID
            saveTabs()
            announceAgain(\.tabs)
            announceAgain(\.selectedID)
        }
    }

    /// 改完再通知一次界面。前面还有没画出来的更改（刚收起文件面板，接着就换页），SwiftUI会赶在新值写进去之前先重画，有时连着两遍：
    /// 界面读到的还是旧值，这一次的通知却已经用掉了，写进去以后没有人再告诉它，就一直停在旧的一页上（docs/pitfalls/tabs-and-overview.md）。
    /// 决定屏幕上是哪一页、上面盖着什么的几样都这样做。
    private func announceAgain<Value>(_ keyPath: KeyPath<WindowModel, Value>) {
        withMutation(keyPath: keyPath) {}
    }

    var recentlyClosed: [BrowserTab] = [] {
        didSet { saveTabs() }
    }

    var revealTarget: String?
    /// 文件列表里高亮的那一行（修复重构计划 2B，Q1）。外接键盘的上下方向键只移动它，按回车才打开；
    /// 点按某一行时跟到那一行，当前文稿变了（打开别的文稿、切标签页、改名、删除）时回到当前文稿（`FileTreePanel`）
    var fileTreeHighlight: String?
    var lastOpenedFolder: String = ""

    /// 焦点在文件列表里时按回车：打开高亮的那一篇（修复重构计划 2B，Q1）。没有高亮、高亮的已经不是文件时什么都不做，返回 false。
    @discardableResult
    func openFileTreeHighlight() -> Bool {
        guard let path = fileTreeHighlight, store.isFile(path) else { return false }
        openFile(path)
        return true
    }

    // MARK: 界面交互状态

    var quickOpenMode: QuickOpenMode = .files
    var isAddressEditing = false {
        didSet {
            announceAgain(\.isAddressEditing)
            if !isAddressEditing { isSearchPageShown = false }
        }
    }
    /// 编辑地址栏时的搜索页和键盘。比顶栏晚一步出来（`AddressCapsule`），一起收走。
    var isSearchPageShown = false {
        didSet {
            if isSearchPageShown { isCoveredBySearch = true }
            announceAgain(\.isSearchPageShown)
        }
    }
    /// 搜索页还盖在页面上，正在淡出的时候也算。
    @ObservationIgnored var isCoveredBySearch = false
    var pendingFind: (tabID: UUID, sessionID: SessionID)?
    var addressQuery = ""
    var addressOriginal = ""
    var searchHits: [TextHit] = []
    /// `searchHits` 里展开着的几篇。换了词都收起来。
    var expandedHits: Set<String> = []
    /// 没查成的有几篇：没下载、读不出。
    var searchUnread = 0
    /// `searchHits` 查的是哪个词。
    @ObservationIgnored var searchedText = ""
    /// 正在查的词，没在查为空。
    var searchingText: String?
    var isSearchingText: Bool { searchingText != nil }
    /// 找够 `TextSearch.limit` 篇就停了，后面的没有查。之后从列表里删掉几篇也还是这样，不能看还剩几篇。
    var didSearchStopEarly = false

    /// 窄屏常驻文件底栏 sheet 及其当前高度档位；宽屏侧边栏可见性。
    var showsOverview = false {
        didSet {
            guard showsOverview != oldValue else { return }
            if showsOverview { dismissKeyboard() }
            overview.heroID = selectedID
            overview.scalesChrome = usesSidebarLayout
            overview.follow(isOpen: showsOverview, isPageDrawn: canUncoverPage)
            announceAgain(\.showsOverview)
        }
    }
    /// 进出总览走到哪一步。
    @ObservationIgnored let overview = OverviewTransition()
    /// 页面在屏幕上摆成什么样。
    @ObservationIgnored let screen = WorkspaceScreen()
    var fileTreeDetent: PresentationDetent = WindowModel.collapsedFileSheetDetent
    var columnVisibility: NavigationSplitViewVisibility
    /// 横屏手机（紧凑高度）的浮层边栏开合，默认收起，不写进 iPad 的记忆。
    var compactHeightSidebarVisibility: NavigationSplitViewVisibility = .detailOnly

    /// 边栏此刻是否展开（顶栏边栏按钮的朗读用）：紧凑高度看浮层边栏，否则看 iPad 记住的状态。
    func isSidebarShown(compactHeight: Bool) -> Bool {
        (compactHeight ? compactHeightSidebarVisibility : columnVisibility) != .detailOnly
    }

    var activeSheet: ActiveSheet?
    /// 窄屏常驻文件面板退场后再弹出的顶层表单（设置、大纲、统计、移动）：不挂在常驻面板上，转屏时不消失重现。
    var pendingActiveSheet: ActiveSheet?
    /// 窄屏常驻文件面板当前是否挂载在视图层级中（由 WorkspaceShell 维护）。
    @ObservationIgnored var isPersistentSheetMounted = false
    /// 等着的、正在显示的弹窗。加新的只经 `ask`（WindowModel+Dialogs.swift）。
    var dialogs = DialogQueue<WindowDialog>() {
        didSet { dialogPresenter.advance() }
    }
    @ObservationIgnored private(set) lazy var dialogPresenter = DialogPresenter(self)
    /// 窗口已经关了。它发起的操作可能还没做完，出了错不能再往这里弹。
    @ObservationIgnored var isRetired = false
    @ObservationIgnored private var dialogWatch: Task<Void, Never>?
    /// 关文稿的标签页前正在存盘：存不进时紧接着要弹补救框（「无法保存“X”」），这段时间常驻文件面板不随键盘收起而弹出
    var isSavingBeforeClose: Bool { !pendingTabClosures.isEmpty }
    /// 系统共享表单正在准备或显示，不再发起第二次。准备可能要下载几分钟，那时弹窗、总览、设置都照常。
    private(set) var isPresentingShareSheet = false
    /// 共享表单真的在屏幕上了：钉住窄屏常驻文件面板，免得共享扩展里弹键盘把面板和共享表单一起带走。
    private(set) var isShareSheetOnScreen = false {
        didSet { dialogPresenter.advance() }
    }
    /// 文件列表里拷贝、剪切的项目（在此处粘贴）
    private(set) var fileClipboard: FileClipboardItem?
    /// 文件树「拷贝」要先等存盘、下载，这是等着的那个任务。只在 WindowModel+FileOperations.swift 里读写。
    @ObservationIgnored var pendingCopy: Task<Void, Never>?
    var toastMessage: String?

    /// 标签页总览的卡片缩略图（起始页、编辑器或预览的纯内容画面，裁掉了顶栏后面那一截，不含悬浮栏和总览本身）。
    /// 要用时经 `thumbnail(of:isDark:)`。主窗口的在磁盘上还有一份，改的时候跟不跟着改不一样，所以只经下面几个方法改。
    private(set) var tabSnapshots: [UUID: TabThumbnail] = [:]

    /// 拍到了新的；给 nil 是这一张作废。磁盘上的跟着改。
    func setThumbnail(_ thumbnail: TabThumbnail?, for tab: UUID) {
        tabSnapshots[tab] = thumbnail
        guard isPrimaryTabPersistence else { return }
        if let thumbnail { shared.thumbnailDisk?.save(thumbnail, tab: tab) } else { shared.thumbnailDisk?.remove(tab) }
    }

    /// 文稿改了名、移了位置，还是那一篇：画面照用，磁盘上的跟着换名，没取回来过的也一样。
    /// 要在 `tabs` 换成新路径之前调，不然会当成换了页清掉。
    func renameThumbnail(of tab: UUID, from old: TabPage, to new: TabPage) {
        if tabSnapshots[tab]?.page == old { tabSnapshots[tab]?.page = new }
        if isPrimaryTabPersistence { shared.thumbnailDisk?.rename(tab, from: old, to: new) }
    }

    /// 不用存盘的：从磁盘取回来的，刚拍好、马上要换成小的。
    func adoptStoredThumbnails(_ found: [UUID: TabThumbnail]) {
        tabSnapshots.merge(found) { _, stored in stored }
    }

    /// 内存吃紧：内存里的放掉，磁盘上的留着，下次打开总览再取。
    func releaseThumbnails() { tabSnapshots = [:] }

    /// 停在文稿上的标签页，各停在哪一页。
    var documentsByTab: [UUID: TabPage] {
        tabs.reduce(into: [:]) { if $1.documentPath != nil { $0[$1.id] = $1.currentPage } }
    }
    /// 页面的底色：起始页、设置用分组底色，编辑区、预览跟着外观设置。
    func pageBackground(of tab: BrowserTab) -> Color { pageBackground(of: tab.currentPage) }
    func pageBackground(of page: TabPage) -> Color { Color(pageBackgroundColor(of: page)) }
    func pageBackgroundColor(of tab: BrowserTab) -> UIColor { pageBackgroundColor(of: tab.currentPage) }

    private func pageBackgroundColor(of page: TabPage) -> UIColor {
        page.documentPath == nil
            ? .systemGroupedBackground
            : EditorPreferences.editorBackgroundColor(usesOLEDBlack: editorPreferences.usesOLEDBlack)
    }

    /// 侧滑时，底下露出来的那一页的开头，按路径记（`beginTrailPreview`）。
    var trailSnippets: [String: String] = [:]
    @ObservationIgnored var trailLoads: [Task<Void, Never>] = []

    var revealImportedWorkspaceID = 0
    var revealSidebarRequestID = 0
    var overlayAutoDismissID = 0
    /// 外壳当前是否用边栏布局（宽屏）；窄屏用常驻文件面板。由 WorkspaceShell 按尺寸类更新。
    var usesSidebarLayout = false

    @ObservationIgnored private var toastTask: Task<Void, Never>?
    // 下面两个和上面的 `pendingCopy` 是后台任务的句柄：只能取消或换成新任务，没有要守的不变量。
    // 用到它们的操作在扩展文件里，所以不是私有的（修复重构计划 3B）。
    /// 全文搜索的后台任务。只在 WindowModel+Search.swift 里读写。
    @ObservationIgnored var textSearchTask: Task<Void, Never>?
    /// 仅在云端的文件要下载完再用快速查看打开，这是等着的那个任务。打开别的、弹别的之前取消。
    @ObservationIgnored var pendingQuickLookTask: Task<Void, Never>?
    /// 点了带 `#标题` 的链接，等那一篇载入完再跳。又点了别的链接就取消。
    @ObservationIgnored var fragmentJump: Task<Void, Never>?
    /// 链接指着的索引里没有，正到磁盘上看。再点一个链接就换成那一个。
    @ObservationIgnored var linkLookup: Task<Void, Never>?
    private var pendingTabClosures: Set<UUID> = []
    @ObservationIgnored private var fileChangeSubscription: UUID?

    private static let sidebarKey = "mdmde_sidebarExpanded_v1"

    private(set) var acceptsBackups = false

    init(shared: SharedAppStore, isPrimaryWindow: Bool? = nil, waitsForPresentation: Bool = false) {
        self.windowID = UUID()
        self.shared = shared
        let claimPrimary = isPrimaryWindow ?? shared.isPrimaryWindowUnclaimed
        self.persistsPrimaryTabs = claimPrimary

        let initialTab = BrowserTab()
        self.selectedID = initialTab.id
        self.tabs = [initialTab]
        self.lastOpenedFolder = shared.recent.first.map(WorkspacePath.parent) ?? WorkspaceStore.defaultWorkspaceName

        let savedSidebarOpen = shared.defaults.object(forKey: Self.sidebarKey) as? Bool ?? true
        self.columnVisibility = savedSidebarOpen ? .all : .detailOnly

        shared.registerWindow(self)
        fileChangeSubscription = shared.fileChanges.subscribe { [weak self] batch in
            self?.applyFileChanges(batch)
        }
        if claimPrimary {
            restoreTabs()
            adoptLeftoverInboxCopies()
        }
        if !waitsForPresentation { presentRecoveredDrafts() }
        dialogWatch = watchDialogs()
    }

    /// SwiftUI可能先建出未挂到场景的窗口模型，它不能领走启动时的恢复稿和错误提示。
    func presentRecoveredDrafts() {
        acceptsBackups = true
        shared.restoreUncopiedDrafts(in: self)
        shared.restoreWaitingBackups()
    }

    isolated deinit {
        if let fileChangeSubscription {
            shared.fileChanges.unsubscribe(fileChangeSubscription)
        }
        dialogWatch?.cancel()
        textSearchTask?.cancel()
        pendingQuickLookTask?.cancel()
        toastTask?.cancel()
    }

    /// 上次退出时存下的标签页，只有主窗口恢复。读取和清理在 `savedTabs(in:store:)`（WindowModel+Persistence.swift），
    /// 这里把结果套到窗口上。
    private func restoreTabs() {
        guard let saved = Self.savedTabs(in: shared.defaults, store: store) else { return }
        tabs = saved.tabs
        selectedID = saved.selectedID
        recentlyClosed = saved.recentlyClosed
        if let notice = saved.notice { showToast(notice) }
    }

    // MARK: 生命周期钩子

    func applyWindowInterfaceStyle() {
        shared.applyAllWindowsInterfaceStyle()
    }

    func handleSceneDidBecomeActive() {
        isSceneActive = true
        shared.handleAppDidBecomeActive()
        Task {
            await shared.rescanAndCheckExternalModifications()
        }
    }

    func handleSceneWillResignInactive() {
        isSceneActive = false
        saveTabs()
        shared.flushAllSessionsWithBackgroundTask()
    }

    func handleSceneDidEnterBackground() {
        isSceneActive = false
        saveTabs()
        shared.handleSceneDidEnterBackground(leavingScene: windowScene)
        shared.flushAllSessionsWithBackgroundTask()
    }

    func persistSidebarVisibility(_ visibility: NavigationSplitViewVisibility) {
        columnVisibility = visibility
        shared.defaults.set(visibility == .all, forKey: Self.sidebarKey)
    }

    /// 只有已经打开的页可以继续读到断开的会话。文件列表、链接和搜索只查池的原件索引。
    func existingSession(for tab: BrowserTab) -> DocumentSession? {
        guard let path = tab.documentPath else { return nil }
        if let id = sessionIDByTab[tab.id] { return sessions.session(id: id) }
        return sessions.existingSession(for: path)
    }

    func documentSession(for path: String, tabID: UUID? = nil, preparingNewLocation: Bool = false) -> DocumentSession? {
        guard !shared.waitingForBackup(of: path) else { return nil }
        if let tabID, !tabs.contains(where: { $0.id == tabID && $0.documentPath == path }) { return nil }
        let source = preparingNewLocation ? nil : tabID ?? (currentDocument == path ? selectedID : tabs.first { $0.documentPath == path }?.id)
        let boundID = source.flatMap { sessionIDByTab[$0] }
        if let source, discardedCloseBindings[source] != nil { return nil }
        let bound = boundID.flatMap { sessions.session(id: $0) }
        if let source, isSettlingTabs([source]), bound == nil || bound?.isClosed == true { return nil }
        let boundIsHoldingOldSession = bound.map {
            $0.isDetached || $0.isFrozen || $0.isPendingExternalMoveDetach || $0.isCheckingExternalRemoval || $0.backing.isWriteLockedPermanently
        } == true
        guard boundIsHoldingOldSession || !sessions.isBusy(path) else { return nil }
        // 会话里点的链接、出的提示交给这个窗口，保存失败进横幅。下面两种取法都把这三个回调登记到会话上（修复重构计划 3E-5）
        let onOpenLink: (String, String, Bool?) -> Void = { [weak self] rawLink, fromPath, inNewTab in
            self?.openMarkdownLink(rawLink, fromDocument: fromPath, inNewTab: inNewTab)
        }
        let onShowToast: (String) -> Void = { [weak self] msg in
            self?.showToast(msg)
        }
        let onSaveError: (DocumentSession.SaveFailure) -> Void = { [weak shared] in shared?.report($0) }
        // 已断开、已冻结或正处于外部移动/删除 100ms 核对期的旧会话仍留给原标签页，绝不新建幽灵会话或顶替绑定。
        if let existing = bound ?? sessions.existingSession(for: path),
           existing.isDetached || existing.isFrozen || existing.isPendingExternalMoveDetach || existing.isCheckingExternalRemoval
               || existing.backing.isWriteLockedPermanently
        {
            if let source { sessionIDByTab[source] = existing.id }
            existing.registerWindowHandlers(
                for: windowID,
                onOpenLink: onOpenLink,
                onShowToast: onShowToast,
                onSaveError: onSaveError
            )
            return existing
        }
        guard let url = store.url(for: path) else { return nil }
        let session = sessions.session(
            for: path,
            windowID: windowID,
            fileURL: url,
            preferences: editorPreferences,
            onOpenLink: onOpenLink,
            onShowToast: onShowToast,
            onSaveError: onSaveError,
            assetFolderSetting: { [store] currentPath in
                store.assetFolderSetting(forDocument: currentPath)
            },
            imagePasteFormat: { [weak shared] in
                shared?.imagePasteFormat ?? .original
            },
            onFilesChanged: { [store] in store.requestRescan() }
        )
        if let session, bound !== session {
            if let source { sessionIDByTab[source] = session.id }
            // 同一路径在别的窗口也可能已有未显示的标签页，如冷启动恢复的后台页。
            // 文件操作先关稿时（复制、失败的改名），开着这篇的其他页还记着已关掉的会话，也一起改认新会话。
            // 用户已放弃、正在关的页不动。
            for win in shared.registeredWindows {
                for tab in win.tabs where tab.documentPath == path && win.discardedCloseBindings[tab.id] == nil
                    && !win.isSettlingTabs([tab.id])
                {
                    if let id = win.sessionIDByTab[tab.id], sessions.session(id: id) != nil { continue }
                    win.sessionIDByTab[tab.id] = session.id
                }
            }
        }
        return session
    }

    // MARK: 当前标签页派生属性

    var defaultWorkspace: String {
        if defaultCreateLocation == .iCloud, store.isICloudContainerAvailable {
            if store.hasICloudDefaultWorkspace {
                return WorkspaceStore.iCloudDefaultWorkspacePath
            }
            if let firstICloud = store.workspaces.first(where: \.isICloudContainerWorkspace) {
                return firstICloud.name
            }
        }
        return store.workspaces.first(where: { $0.section == .workspace })?.name
            ?? store.workspaces.first?.name
            ?? WorkspaceStore.defaultWorkspaceName
    }
    var currentIndex: Int { tabs.firstIndex { $0.id == selectedID } ?? 0 }
    var currentTab: BrowserTab { tabs.indices.contains(currentIndex) ? tabs[currentIndex] : BrowserTab() }
    var currentPage: TabPage { currentTab.currentPage }
    var currentDocument: String? { currentPage.documentPath }
    var currentDisplay: DocDisplay { currentTab.display }
    /// 当前页看得到编辑区。并排预览放不下时只有预览。
    var showsEditor: Bool { currentDocument != nil && !currentDisplay.showsPreviewOnly(allowsSplit: usesSidebarLayout) }

    var isFileSheetExpanded: Bool {
        fileTreeDetent != Self.collapsedFileSheetDetent
    }

    var defaultToolbarDestination: CreateItemDestination {
        store.toolbarDestination(for: defaultCreateLocation)
    }

    var targetDestinationForNewItem: CreateItemDestination {
        if let doc = currentDocument {
            let parent = WorkspacePath.parent(of: doc)
            if !parent.isEmpty && canAddItems(in: parent) {
                return .folder(parent)
            }
            if parent.isEmpty && store.isRootLooseFile(doc) {
                if WorkspacePath.isICloudContainerPath(doc) {
                    if store.isICloudContainerAvailable { return .iCloudDocumentsRoot }
                } else {
                    return .appDocumentsRoot
                }
            }
        }
        return defaultToolbarDestination
    }

    /// 地址栏写的是哪一页。平常就是当前这一页；滑着返回、前进，手一松就写要去的那一页，页面还在滑（照 Safari）。
    var addressTab: BrowserTab { screen.swipe.heading ?? currentTab }

    var currentAddressDisplayText: String {
        if let place = addressTab.currentPage.settingsPlace { return settingsAddress(of: place) }
        guard let path = addressTab.documentPath else { return "" }
        let rel = WorkspacePath.relative(path)
        return rel.isEmpty ? WorkspacePath.name(of: path) : rel
    }

    /// 地址栏点开以后写的，写全的路径。起始页是空的。
    var currentEditableAddress: String {
        currentDocument.map(displayPath) ?? currentPage.settingsPlace.map { settingsMap.path(to: $0) } ?? ""
    }

    func dismissKeyboard() {
        guard let windowScene else {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            return
        }
        // 只收这个窗口主界面的：慢的操作做完时，用户可能正在弹窗里打名字，或者在另一个窗口里打字。
        // 查找框在系统自己的窗口里，排在后面，要先收它；次序反了，焦点又落回正文（iOS 27.3 模拟器）
        for window in windowScene.windows.reversed() where !(window is DialogWindow) { window.endEditing(true) }
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.snappy(duration: 0.22)) {
            toastMessage = message
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                self.toastMessage = nil
            }
        }
    }

    /// 用户在这个窗口里做的事没做成。后台出的错（存不进、备份、同步、下载）不弹框，用横幅（`SharedAppStore.report`）。
    func showError(title: String, message: String) {
        ask(.error(PendingErrorAlert(title: title, message: message)))
    }

    /// 文件操作出错时提示。被打开着的文稿挡下的（`FileOperationBlocked.unsaved`），说明按原因写，
    /// 提示框记着挡住它的那一篇，多一个「打开文稿」（`openBlockingDocument`，修复重构计划 3E-6 第 2 件）。
    func showFileOperationError(title: String, _ error: Error) {
        ask(.error(PendingErrorAlert(title: title, fileOperationError: error)))
    }

    // MARK: 文件夹与收藏

    func isLocationSectionExpanded(_ section: WorkspaceSection) -> Bool {
        shared.isLocationSectionExpanded(section)
    }

    func setLocationSectionExpanded(_ section: WorkspaceSection, _ isExpanded: Bool) {
        shared.setLocationSectionExpanded(section, isExpanded)
    }

    func setExpanded(_ folder: String, _ isExpanded: Bool) {
        shared.setExpanded(folder, isExpanded)
    }

    func isFavorite(_ path: String) -> Bool { shared.isFavorite(path) }

    func toggleFavorite(_ path: String) { shared.toggleFavorite(path) }

    /// 起始页上这一条收藏现在该怎么显示（修复重构计划 3E-6 第 4 件）：找不到的、iCloud 用不了时的 iCloud 收藏显示成灰色；
    /// iCloud 还在连接、刚接好而文件索引还没跟上时照常显示，不先闪一下灰。收藏只在起始页上成列显示，
    /// 文件列表（iPad 边栏、文件面板）只在找得到的那一行上画星标。
    /// 起始页与文件树里的 iCloud 项目是否处于冻结灰显态（R11）。
    func isICloudItemDimmed(_ path: String) -> Bool {
        WorkspacePath.isICloudContainerPath(path) && shared.isICloudFrozen
    }

    func favoriteStatus(of path: String) -> FavoriteStatus {
        FavoriteStatus.evaluate(
            exists: store.isFile(path) || store.isFolder(path),
            isInICloud: WorkspacePath.isICloudContainerPath(path),
            stage: store.stage(ofPath: path)
        )
    }

    /// 点起始页上的一条收藏：文件夹在文件列表里显示出来，文稿打开（等重新授权的照 `openFile` 请用户授权）；
    /// iCloud 还在连接、iCloud 用不了、找不到时轻提示，不动当前页。
    func openFavorite(_ path: String, usesSidebar: Bool) {
        let name = WorkspacePath.name(of: path)
        switch favoriteStatus(of: path) {
        case .available:
            if store.stage(ofPath: path) == .incomplete, !store.isFolder(path), explainsUnknown(path) { return }
            if shared.isFavoriteFolder(path) {
                revealInFileTree(path, usesSidebar: usesSidebar)
            } else {
                openFile(path)
            }
        case .connectingICloud:
            showToast("正在连接iCloud，请稍候…")
        case .iCloudUnavailable:
            showToast("iCloud不可用，无法打开“\(name)”")
        case .missing:
            showToast(Self.missingMessage(for: path))
        }
    }

    func revealInFileTree(_ path: String, usesSidebar: Bool) {
        let ws = WorkspacePath.workspace(of: path)
        if let section = store.workspace(named: ws)?.section {
            setLocationSectionExpanded(section, true)
        } else if store.isRootLooseFile(path) {
            setLocationSectionExpanded(WorkspacePath.isICloudContainerPath(path) ? .iCloud : .workspace, true)
        }
        var next = expanded
        if !ws.isEmpty && store.isFolder(ws) { next.insert(ws) }
        for ancestor in WorkspacePath.ancestors(of: path) { next.insert(ancestor) }
        if store.isFolder(path) { next.insert(path) }
        if next != expanded { expanded = next }
        revealTarget = path
        showFileTree(usesSidebar: usesSidebar)
    }

    /// 展开这一节，滚到它的第一行：本来就展开着的，不滚过去看不出点了有反应。
    func revealSection(_ section: WorkspaceSection) {
        setLocationSectionExpanded(section, true)
        revealTarget = store.displayedWorkspaces(in: section).first?.name ?? store.displayedRootLooseFiles(in: section).first
        showFileTree(usesSidebar: usesSidebarLayout)
    }

    private func showFileTree(usesSidebar: Bool) {
        if usesSidebar {
            revealSidebarRequestID += 1
        } else {
            // 开着总览时面板是它的底栏，先回到页面
            closeTabOverview()
            dismissKeyboard()
            moveFileSheet(to: .medium)
        }
    }

    func collapsePersistentFileSheet() { moveFileSheet(to: Self.collapsedFileSheetDetent) }

    /// 点按钮、菜单命令拉开收起文件面板都走这里，和手指拖着走是同一个样子（`ShownHeightReader`）。
    private func moveFileSheet(to detent: PresentationDetent) {
        withAnimation(.snappy(duration: 0.25)) { fileTreeDetent = detent }
    }

    // MARK: 给扩展文件用的窗口状态
    // 扩展放在别的文件里，改不了上面的私有属性。带不变量的状态怎么变都写在这一节，扩展只调这里的方法（修复重构计划 3B）。

    /// 这些标签页里有没有正在安顿的（见 `beginSettlingTabs`）。
    func isSettlingTabs(_ ids: Set<UUID>) -> Bool {
        !pendingTabClosures.isDisjoint(with: ids)
    }

    /// 离开或关掉这些标签页之前要先把里面的文稿存好：登记下来，存盘期间它们不接新的导航和关闭，
    /// 常驻文件面板也钉在当前状态（`isSavingBeforeClose`）。只给 WindowModel+Navigation.swift 的离开、关闭事务用，
    /// 和 `endSettlingTabs` 成对调用。
    func beginSettlingTabs(_ ids: Set<UUID>) {
        pendingTabClosures.formUnion(ids)
    }

    /// 这些标签页安顿完了：存好了、弹了补救框，或者这笔事务作废。
    func endSettlingTabs(_ ids: Set<UUID>) {
        pendingTabClosures.subtract(ids)
    }

    /// 文件列表的剪贴板记下这一项：拷贝、剪切，或者它被改名、移走以后换成新路径。
    func setFileClipboard(_ operation: FileClipboardItem.Operation, path: String) {
        fileClipboard = FileClipboardItem(operation: operation, path: path)
    }

    /// 清掉文件列表的剪贴板：剪切的项目粘贴完了，或者它已经被删掉、所在的位置用不了了。
    func clearFileClipboard() {
        fileClipboard = nil
    }
}

// MARK: - 菜单命令、导出与界面状态辅助

extension WindowModel {
    /// 有弹窗、表单、文件选择器或共享表单盖在页面上。
    var hasAnyModalPresented: Bool {
        isShareSheetOnScreen || activeSheet != nil || pendingActiveSheet != nil || hasSheetPinnedModal
    }

    /// 需要把常驻文件面板钉在当前显隐态的弹窗（提示框、文件选择器、快速查看、共享）：
    /// 不含 `activeSheet` / `pendingActiveSheet`，因为顶层表单始终由主界面弹出、会先收起常驻面板，转屏时不重现。
    /// 排着还没出来的弹窗也算：收了键盘、弹窗正要出来的时候，面板不跟着弹上弹下。
    var pinsPersistentSheetVisibility: Bool { isShareSheetOnScreen || hasSheetPinnedModal }

    private var hasSheetPinnedModal: Bool {
        !dialogs.isAtRest || isSavingBeforeClose
    }

    func presentSheet(_ sheet: ActiveSheet) {
        guard !pinsPersistentSheetVisibility else { return }
        pendingQuickLookTask?.cancel()
        dismissKeyboard()
        if isPersistentSheetMounted {
            pendingActiveSheet = sheet
        } else {
            pendingActiveSheet = nil
            activeSheet = sheet
        }
    }

    func presentPendingSheet() {
        guard let sheet = pendingActiveSheet else { return }
        pendingActiveSheet = nil
        activeSheet = sheet
    }

    /// 宽屏开合边栏（顶栏的边栏按钮）；窄屏展开或收起文件面板（菜单「显示文件」）。宽屏的 ⌃⌘S 由系统分栏自己处理。
    func toggleSidebarFromCommand() {
        if usesSidebarLayout {
            persistSidebarVisibility(columnVisibility == .detailOnly ? .all : .detailOnly)
        } else if isFileSheetExpanded {
            collapsePersistentFileSheet()
        } else {
            closeTabOverview()
            dismissKeyboard()
            moveFileSheet(to: .medium)
        }
    }

    // MARK: 共享与导出

    func fileURL(for path: String) -> URL? {
        store.url(for: path)
    }

    /// 打开着的文稿，编辑器里的最新文字。没打开的为 nil，要读盘用 `store.loadText`。
    func openText(of path: String) -> String? {
        let session = currentDocument == path ? existingSession(for: currentTab) : sessions.existingSession(for: path)
        return session?.currentText
    }

    /// 这一页的会话，等它载入完。打不开、途中关掉了为空。
    func openedSession(for path: String, inTab tabID: UUID) async -> DocumentSession? {
        guard let session = menuSession(for: path, inTab: tabID) else { return nil }
        for await isSettled in Observations({ session.isLoaded || session.loadError != nil || session.isClosed }) where isSettled { break }
        return session.isLoaded && !session.isClosed ? session : nil
    }

    /// 「共享…」「导出」所在的菜单可能在这一页的会话建好之前求值，建会话不会让菜单刷新。
    /// 所以菜单显示时只判断这一页能不能共享，轻点时再按标签页取会话。
    func menuSession(for path: String, inTab tabID: UUID) -> DocumentSession? {
        guard let tab = tabs.first(where: { $0.id == tabID && $0.documentPath == path }) else { return nil }
        return existingSession(for: tab) ?? documentSession(for: path, tabID: tabID)
    }

    /// 还没有会话的页打开的就是这个路径上的原件；已有会话的，断开稿等不能共享的按 `shareableDocumentURL` 判断。
    func canShareDocument(_ path: String, inTab tab: BrowserTab) -> Bool {
        guard let session = existingSession(for: tab) else { return fileURL(for: path) != nil }
        return shareableDocumentURL(for: path, tabID: tab.id, sessionID: session.id) != nil
    }

    func shareDocument(_ path: String, inTab tabID: UUID, sourceView: UIView? = nil) {
        guard let session = menuSession(for: path, inTab: tabID) else { return }
        shareCurrentDocument(path, tabID: tabID, sessionID: session.id, sourceView: sourceView)
    }

    func copyMarkdownSource(of path: String, inTab tabID: UUID) {
        guard let session = menuSession(for: path, inTab: tabID), session.isLoaded else { return }
        copyMarkdownSource(from: session.id)
    }

    func copyRichText(of path: String, inTab tabID: UUID) {
        guard let session = menuSession(for: path, inTab: tabID), session.isLoaded else { return }
        copyRichText(from: session.id)
    }

    func copyMarkdownSource(from sessionID: SessionID) {
        guard let text = sessions.session(id: sessionID)?.currentText else { return }
        UIPasteboard.general.setItems([
            [UTType.utf8PlainText.identifier: text],
        ], options: [:])
    }

    /// 拷贝为富文本：同时放 HTML 和纯文本，粘贴到「邮件」「备忘录」保留格式。
    func copyRichText(from sessionID: SessionID) {
        guard let markdown = sessions.session(id: sessionID)?.currentText else { return }
        var item: [String: Any] = [UTType.utf8PlainText.identifier: markdown]
        if let html = RichTextHTMLRenderer.renderDocument(markdown).data(using: .utf8) {
            item[UTType.html.identifier] = html
        }
        UIPasteboard.general.setItems([item], options: [:])
    }

    /// 文稿页只能共享原件。断开稿可以复制当前文字，但不能用自己的路径共享同名新文件。
    func shareableDocumentURL(for path: String, tabID: UUID, sessionID: SessionID) -> URL? {
        guard let tab = tabs.first(where: { $0.id == tabID && $0.documentPath == path }),
              let session = existingSession(for: tab), session.id == sessionID,
              !session.isDetached, !session.isFrozen, !session.isClosed,
              sessions.existingSession(for: path) === session,
              let url = store.url(for: path), session.matchesFile(at: url) else { return nil }
        return url
    }

    func shareCurrentDocument(_ path: String, tabID: UUID, sessionID: SessionID, sourceView: UIView? = nil) {
        shareFileTreeItem(path, sourceView: sourceView) { [weak self] in
            self?.shareableDocumentURL(for: path, tabID: tabID, sessionID: sessionID)
        }
    }

    func shareFileTreeItem(
        _ path: String, sourceView: UIView? = nil, documentURL: (() -> URL?)? = nil
    ) {
        guard !isPresentingShareSheet else {
            if !isShareSheetOnScreen { showToast("正在准备上一次共享，请稍候…") }
            return
        }
        guard !hasAnyModalPresented else { return }
        let selectedURL = if let documentURL { documentURL() } else { store.url(for: path) }
        guard let url = selectedURL else {
            showError(title: "无法共享", message: "找不到该项目的本地文件位置。")
            return
        }
        isPresentingShareSheet = true
        dismissKeyboard()
        Task { [self] in
            do {
                // 先下载与落盘再获取当前顶层 presenter，避免长时间下载后旧 presenter 失效导致共享表单静默失败
                try await prepareForTransfer(path, expectedURL: url)
                let presenter = await ShareSheetPresenter.readyPresenter(in: windowScene)
                // 窗口关了，没有地方出，也没有人在等，不算出错
                guard !isRetired else {
                    isPresentingShareSheet = false
                    return
                }
                if let documentURL, documentURL() != url {
                    throw FileOperationBlocked.changed(WorkspacePath.name(of: path))
                }
                // 准备的这一阵，用户可能打开了设置，或者有弹窗等着回答
                guard !hasAnyModalPresented, let presenter else {
                    isPresentingShareSheet = false
                    showError(title: "无法共享", message: "当前窗口暂时无法显示共享表单，请稍后再试。")
                    return
                }
                isShareSheetOnScreen = true
                ShareSheetPresenter.present(url: url, from: presenter, sourceView: sourceView) { [weak self] in
                    self?.isShareSheetOnScreen = false
                    self?.isPresentingShareSheet = false
                }
            } catch {
                isPresentingShareSheet = false
                showFileOperationError(title: "无法共享", error)
            }
        }
    }

    /// 等待保存期间，别的窗口可能已经改名、移走文件或换了同名工作区；若文件或文件夹含仅在云端的文件则先下载到位。
    func prepareForTransfer(_ path: String, expectedURL: URL) async throws {
        guard store.url(for: path) == expectedURL else {
            throw FileOperationBlocked.changed(WorkspacePath.name(of: path))
        }
        if store.isFolder(path) || store.isCloudOnlyFile(path) {
            try await store.ensureSubtreeDownloaded(under: path)
        }
        try await sessions.flushSaves(under: path)
        guard store.url(for: path) == expectedURL, FileManager.default.fileExists(atPath: expectedURL.path)
        else { throw FileOperationBlocked.changed(WorkspacePath.name(of: path)) }
    }
}
