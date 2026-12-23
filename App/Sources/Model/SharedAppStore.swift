// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 应用级共享状态（ADR-006 / ADR-007），所有窗口共用一份：真实磁盘工作区 WorkspaceStore、保活会话池 DocumentSessionPool、
// 偏好设置、收藏与最近项目，以及 iCloud 云盘和偏好同步的桥接。每个窗口自己的状态在 WindowModel.swift。

import Foundation
import MarkdownCore
import Observation
import UIKit

// MARK: - 应用级共享存储（跨所有窗口唯一）

@Observable
final class SharedAppStore {
    let store: WorkspaceStore
    let sessions: DocumentSessionPool
    let fileChanges = FileChangeChannel()
    /// 还没做完的文件操作，各窗口的文件列表共用。
    let fileActivities = FileActivities()
    @ObservationIgnored private var fileChangeSubscription: UUID?
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let iCloudSync: ICloudSyncService?
    @ObservationIgnored let preferencesSync: CloudPreferencesSync?
    /// 标签页缩略图在磁盘上的那一份，只存主窗口的。
    @ObservationIgnored let thumbnailDisk: TabThumbnailDisk?
    /// 离开各页时留下的画面，侧滑时垫底用，各窗口共用一个上限（50MB，和 WebKit 的一样大）。只放内存，不写盘
    @ObservationIgnored var pagePictures = ByteCappedCache<PagePictureKey, PagePicture>(capacity: 50 * 1024 * 1024)
    /// 按账号整理收藏时（去掉旧账号的 iCloud 条目）只改本机，这一下不触发同步合并（`reconcileFavoriteAccount`）。
    @ObservationIgnored private var isChangingFavoritesLocallyOnly = false
    /// 正在异步关闭 iCloud 云盘并驱逐本地副本，阻止并发重入与中途开关回弹。
    private(set) var isDisablingICloudDrive = false

    var iCloudState: ICloudAvailabilityState {
        store.iCloudState
    }

    /// R11 App 级 iCloud 冻结状态机：收拢「正常 / 不正常（含连接中）」、双换号信号去重、恢复待重载与待显示横幅。
    private(set) var iCloudFreeze: ICloudFreezeMachine
    /// 正在执行用户触发的「重新载入」（防止重复点击或中途关闭 iCloud 云盘）。
    private(set) var isReloadingFrozenICloud = false
    @ObservationIgnored private var activeReload: (id: UUID, task: Task<Void, Never>)?
    /// 重载时等云端文稿下载的总时限。到时限还没下来的那几篇留作冻结，其余照常放行；系统在后台接着下，可再点一次。
    @ObservationIgnored var reloadDownloadLimit: Duration = .seconds(30)
    /// 等 iCloud 有结果的时限。到时限还没有，就按没有 iCloud 接着做不需要它的事。
    @ObservationIgnored var iCloudResultLimit: Duration = .seconds(5)

    var isICloudFrozen: Bool { iCloudFreeze.isFrozen }
    var isICloudColdStartConnecting: Bool { iCloudFreeze.isColdStartConnecting }
    var isICloudRecoveredAwaitingReload: Bool { iCloudFreeze.canReload }
    var iCloudRecoveryKind: ICloudRecoveryKind? { iCloudFreeze.recoveryKind }
    var hasPendingICloudRecoveryBanner: Bool { iCloudFreeze.hasPendingRecoveryBanner }
    var isICloudAbnormalIncludingConnecting: Bool { iCloudFreeze.isAbnormalIncludingConnecting }
    var showsICloudRecoveryBanner: Bool { iCloudFreeze.showsRecoveryBanner }

    /// 「同步设置与个人收藏」开关显示的状态：通过 iCloud 键值存储同步通用偏好设置（按设备类别桶隔离）与专属 iCloud 文件夹中的个人收藏。
    /// 状态跟着同步对象的阶段走（`CloudPreferencesSync.Phase`）：等云端确认、等用户选以哪边为准的时候也显示成开着，
    /// 超时、取消、换了 Apple 账号时由同步对象退回关闭。这里只在用户拨动开关时转告它。
    var syncsPreferencesWithICloud: Bool {
        didSet {
            guard oldValue != syncsPreferencesWithICloud else { return }
            guard let preferencesSync else {
                defaults.set(syncsPreferencesWithICloud, forKey: CloudPreferencesSync.syncEnabledDefaultsKey)
                return
            }
            guard preferencesSync.isEnabled != syncsPreferencesWithICloud else { return }
            if syncsPreferencesWithICloud {
                preferencesSyncPrompt = nil
                preferencesSync.enable()
            } else {
                preferencesSync.disable()
            }
        }
    }

    /// 偏好同步等用户拿主意的事，界面按它弹框（同一时刻最多一件）。
    enum PreferencesSyncPrompt: Equatable {
        /// 云端已有的设置或收藏和这台设备不一样：以云端为准、以本机为准还是取消。
        case chooseSide
        /// 等了一阵没能确认云端状态，开关已经退回关闭：重试、直接以本机开始，或者算了。
        case timedOut
        /// 换了 Apple 账号，同步已经自动关闭：提示一次。
        case accountChanged
        /// 一次同步要删很多个人收藏，停下来问以哪边为准（决定第六节第 13 条）。按钮和 `chooseSide` 一样。
        case largeDifference
    }

    private(set) var preferencesSyncPrompt: PreferencesSyncPrompt? {
        didSet { if oldValue != preferencesSyncPrompt { preferencesSyncQuestionID = UUID() } }
    }
    @ObservationIgnored private var preferencesSyncQuestionID = UUID()
    /// 刚打开同步开关、正在确认云端已有的设置与收藏（设置页在开关旁边转圈）。
    private(set) var isConfirmingPreferencesSync = false

    /// 打开「使用iCloud云盘」以后容器里没有「斟酌笔记」，问用户怎么办（修复重构计划 3E-6 第 5 件）。
    enum ICloudDefaultFolderChoice {
        /// 等云端同步过来：开关开着，不建。别的设备上的「斟酌笔记」等它同步过来。
        case waitForCloud
        /// 新建「斟酌笔记」：没有同名的就建一个空文件夹，展开 iCloud 那一节。不动云端已有的东西。
        case createFolder
        /// 取消：开关退回关闭，走关闭「使用iCloud云盘」的那一套。
        case cancel
    }

    /// 正在问「斟酌笔记」怎么办（`ICloudDefaultFolderChoice`）。只由三个按钮回答（`answerICloudDefaultFolderQuestion`）；
    /// 没回答就退出 App，下次不再问。
    private(set) var defaultFolderQuestionID: UUID?
    var isAskingAboutICloudDefaultFolder: Bool { defaultFolderQuestionID != nil }

    /// 正在等用户回答的App级提问。每个窗口的弹窗队列里各排一份（`WindowModel.watchDialogs`），回答了、作废了就都撤下。
    var openQuestions: [SharedQuestion] {
        var questions: [SharedQuestion] = []
        if let prompt = preferencesSyncPrompt {
            questions.append(SharedQuestion(id: preferencesSyncQuestionID, subject: .preferencesSync(prompt)))
        }
        if let id = defaultFolderQuestionID {
            questions.append(SharedQuestion(id: id, subject: .iCloudDefaultFolder))
        }
        return questions
    }

    /// 后台出的错，排着队用横幅显示。只在 SharedAppStore+Notices.swift 里改。
    var notices = NoticeBoard<WindowNotice.Subject, WindowNotice>()
    /// 用户关掉了横幅、事情还没好的。
    @ObservationIgnored var dismissedNotices: [WindowNotice.Entry] = []

    private func invalidateDefaultFolderQuestion() {
        if defaultFolderQuestionID != nil {
            defaultFolderQuestionID = nil
            asksAboutDefaultFolderOnNextConnection = true
        }
    }

    /// 应用内 iCloud 云盘开关状态（关闭后回收本机已下载副本并隐藏 iCloud 容器工作区，不删云端原件）。
    var isICloudDriveEnabled: Bool {
        if let iCloudSync {
            return iCloudSync.isUserEnabled
        }
        if case .disabledByUser = store.iCloudState {
            return false
        }
        return store.isICloudContainerAvailable
    }

    var expanded: Set<String> {
        didSet { defaults.set(Array(expanded), forKey: Self.expandedKey) }
    }

    var collapsedSections: Set<String> {
        didSet { defaults.set(Array(collapsedSections), forKey: Self.collapsedSectionsKey) }
    }

    /// 个人收藏的条目（R1）：在哪（本机逻辑路径，或专属 iCloud 容器里的规范路径）、是不是文件夹、收藏时间，iCloud 条目另记账号（R1b）。
    /// 只在用户明确的操作里去掉：取消收藏，在 App 里删掉（`publishInternalDelete`），换 Apple 账号时去掉旧账号的 iCloud 条目；
    /// 在 App 里改名、移动跟着改（`publishInternalRewrites`）；同步合并得出的改动套上来。目标找不到（在别处删了、还没同步下来、
    /// iCloud 不可用）的照样留着，起始页上显示成灰色（修复重构计划 3E-6 第 4 件）。关「使用iCloud云盘」只是不显示 iCloud 条目，不改记录。
    /// 改了就合并一次（不等文件索引、不等容器接上），iCloud 不可用时移除的也照样合并上去。
    @ObservationIgnored private var favoriteEntries: [FavoriteEntry] = [] {
        didSet {
            guard favoriteEntries != oldValue else { return }
            persistFavoriteEntries()
            refreshFavoriteList()
            // 还没核对过账号（`preferencesSync.start()` 以前）时，同步对象自己不动
            if !isChangingFavoritesLocallyOnly { preferencesSync?.localStateDidChange() }
        }
    }

    /// 起始页上的个人收藏（逻辑路径，按收藏时间从新到旧），由条目换算（`FavoriteEntries.displayList`）。
    /// 条目、文件索引、iCloud 状态变了时重算（`refreshFavoriteList`）。
    private(set) var favorites: [String] = []
    /// 显示路径 → 条目。文件树的星标按路径查它，所以要可观察（审查 P2·7）。
    private var favoriteEntryByPath: [String: FavoriteEntry] = [:]

    /// 本机的收藏或设置读不出（决定第六节第 17 条）：原数据已另存，此刻的是空的或默认值，不能当成本机的真实状态推上去。
    /// 和云端对上以后（以云端为准套用过、比对一致、选完以哪边为准）清掉。存在本机，重启以后还在。
    private var isLocalSyncDataUnreadable: Bool {
        get { defaults.bool(forKey: Self.localSyncDataUnreadableKey) }
        set {
            if newValue { defaults.set(true, forKey: Self.localSyncDataUnreadableKey) }
            else { defaults.removeObject(forKey: Self.localSyncDataUnreadableKey) }
            hasToldUnreadablePreferences = false
        }
    }

    /// 这一份读不出的已经提示过了。设置读不出时原数据留在原处，每次启动都会再读不出一次，所以另存了新的一份才重新算（`backUpUnreadable`）。
    var hasToldUnreadablePreferences: Bool {
        get { defaults.bool(forKey: Self.toldUnreadablePreferencesKey) }
        set { defaults.set(newValue, forKey: Self.toldUnreadablePreferencesKey) }
    }

    var recent: [String] = [] {
        didSet { defaults.set(recent, forKey: Self.recentKey) }
    }

    var editorPreferences: EditorPreferences {
        didSet {
            persistPreferences()
            if oldValue.theme != editorPreferences.theme {
                applyAllWindowsInterfaceStyle()
            }
            sessions.updatePreferences(editorPreferences)
            // 换深浅色不用清：缩略图记着自己是深是浅
            if oldValue.usesOLEDBlack != editorPreferences.usesOLEDBlack {
                for win in registeredWindows { win.discardDarkThumbnailsOfOpenDocuments() }
            }
            pushPreferencesToCloudIfNeeded()
        }
    }

    var previewMode: PreviewMode {
        didSet {
            defaults.set(previewMode.rawValue, forKey: Self.previewModeKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    var navBehavior: NavButtonBehavior {
        didSet {
            defaults.set(navBehavior.rawValue, forKey: Self.navBehaviorKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    var fileTreeOpenBehavior: FileTreeOpenBehavior {
        didSet {
            defaults.set(fileTreeOpenBehavior.rawValue, forKey: Self.fileTreeOpenBehaviorKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    var alwaysShowTabStripOnWide: Bool {
        didSet {
            defaults.set(alwaysShowTabStripOnWide, forKey: Self.alwaysShowStripKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    /// 点文稿里指向别的文稿的链接时在新标签页中打开（作者要求加的设置，2026-12-10；默认开，和原来的行为一样）
    var opensFileLinksInNewTab: Bool {
        didSet {
            defaults.set(opensFileLinksInNewTab, forKey: Self.fileLinksNewTabKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    /// 预览加载哪些远程图片和音视频（作者定的三档，默认不加载）。
    /// 只存本机，不随「同步设置与个人收藏」走：放宽的是这台设备的网络安全，每台各自决定。
    var remoteMedia: RemoteMediaPolicy {
        didSet { defaults.set(remoteMedia.rawValue, forKey: Self.remoteMediaKey) }
    }

    /// 粘贴或拖入图片时保存的格式（作者定，2026-12-14：原图 / PNG / HEIF，默认原图）。
    var imagePasteFormat: ImagePasteFormat {
        didSet {
            defaults.set(imagePasteFormat.rawValue, forKey: Self.imagePasteFormatKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    /// 工具栏「＋」与起始页新建文稿/文件夹的默认位置（作者定，2026-12-14：本地 / iCloud，默认本地）。
    var defaultCreateLocation: DefaultCreateLocation {
        didSet {
            defaults.set(defaultCreateLocation.rawValue, forKey: Self.defaultCreateLocationKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    /// 「拷贝路径」写入剪贴板的格式（作者定，2026-12-14：相对路径 / 绝对路径，默认相对路径）。
    var copyPathStyle: CopyPathStyle {
        didSet {
            defaults.set(copyPathStyle.rawValue, forKey: Self.copyPathStyleKey)
            pushPreferencesToCloudIfNeeded()
        }
    }

    private struct WeakWindow {
        weak var value: WindowModel?
    }
    @ObservationIgnored private var windows: [UUID: WeakWindow] = [:]
    @ObservationIgnored var backupGeneration = UUID()
    var waitingBackups: [SessionBackup] = []
    var scanningBackups = false
    @ObservationIgnored private var draftsWaitingForWindow: Set<SessionID> = []
    /// 一份的记录为什么要和磁盘对。
    private enum RecordCheck {
        /// 上次运行留下来的。
        case leftFromLastRun
        /// 换了 Apple 账号，是旧账号的。当前页留着原来的路径，显示「找不到文稿」（决定五10）。
        case accountChanged
    }
    /// 哪几份的最近项目、标签页、最近关闭还没和磁盘对过：启动时没齐的，刚打开、关掉 iCloud 云盘的，换了账号的。
    /// 一份齐了才对它自己的（`dropMissingRecords`），对过就取下；没齐就一直留着。同一账号重新连接的不用再对。
    @ObservationIgnored private var uncheckedParts: [IndexPart: RecordCheck] = [:]
    @ObservationIgnored private var favoriteIndexRevision: Int?
    @ObservationIgnored private var iCloudStateTask: Task<Void, Never>?
    /// 用户刚打开「使用iCloud云盘」，还没问「斟酌笔记」：下一次容器接好时用掉（容器里没有就问），容器一时接不上就留着。
    /// 只在内存里，App 不再自己建「斟酌笔记」（修复重构计划 3E-6 第 5 件）。
    @ObservationIgnored private var asksAboutDefaultFolderOnNextConnection = false
    @ObservationIgnored private var notificationObservers: [NSObjectProtocol] = []

    private static let expandedKey = "mdmde_expandedFolders_v1"
    private static let collapsedSectionsKey = "mdmde_collapsedSections_v1"
    private static let recentKey = "mdmde_recentDocuments_v1"
    /// 收藏条目（R1）。
    private static let favoriteEntriesKey = "mdmde_favoriteEntries_v2"
    /// 读不出的本机数据另存在这里（每次读不出追加一份，不删）。
    private static let unreadableFavoriteEntriesKey = "mdmde_unreadableFavoriteEntries_v1"
    private static let unreadableEditorPrefsKey = "mdmde_unreadableEditorPrefs_v1"
    private static let localSyncDataUnreadableKey = "mdmde_localSyncDataUnreadable_v1"
    private static let toldUnreadablePreferencesKey = "mdmde_toldUnreadablePreferences_v1"
    /// 旧版的本机收藏：路径数组和文件夹类型表。启动时转成条目一次，转完删掉。
    private static let legacyFavoritesKey = "mdmde_favorites_v1"
    private static let legacyFavoriteFoldersKey = "mdmde_favorite_folders_v1"
    private static let previewModeKey = "mdmde_previewMode_v1"
    private static let navBehaviorKey = "mdmde_navBehavior_v1"
    private static let fileTreeOpenBehaviorKey = "mdmde_fileTreeOpenBehavior_v1"
    private static let alwaysShowStripKey = "mdmde_alwaysShowTabStrip_v1"
    private static let fileLinksNewTabKey = "mdmde_fileLinksNewTab_v1"
    private static let remoteMediaKey = "mdmde_remoteMedia_v1"
    private static let imagePasteFormatKey = "mdmde_imagePasteFormat_v1"
    private static let defaultCreateLocationKey = "mdmde_defaultCreateLocation_v1"
    private static let copyPathStyleKey = "mdmde_copyPathStyle_v1"

    /// 文稿链接默认在新标签页中打开（编辑器、预览的链接长按菜单据此给出另一种打开方式）。
    static var opensFileLinksInNewTabSetting: Bool {
        UserDefaults.standard.object(forKey: fileLinksNewTabKey) as? Bool ?? true
    }
    private static let editorPrefsKey = "mdmde_editorPrefs_v1"

    init(
        store: WorkspaceStore? = nil,
        defaults: UserDefaults = .standard,
        iCloudSync: ICloudSyncService? = nil,
        preferencesSync: CloudPreferencesSync? = nil,
        backupDirectory: URL? = nil,
        thumbnailDirectory: URL? = nil
    ) {
        self.defaults = defaults
        let isDefaultProductionSetup = (store == nil && iCloudSync == nil && preferencesSync == nil)
        let storedICloudEnabled = defaults.object(forKey: ICloudSyncService.userEnabledDefaultsKey) as? Bool
        let resolvedStore = store ?? WorkspaceStore(
            defaults: defaults,
            initialICloudState: isDefaultProductionSetup ? (storedICloudEnabled == false ? .disabledByUser : .loading) : nil
        )
        self.store = resolvedStore
        let folder = backupDirectory ?? (isDefaultProductionSetup ? URL.applicationSupportDirectory.appending(path: "Backups") : nil)
        self.sessions = DocumentSessionPool(
            store: resolvedStore,
            backups: folder.map { SessionBackups(storage: BackupDirectory($0)) },
            fileChanges: fileChanges
        )
        let resolvedICloudSync = iCloudSync ?? (isDefaultProductionSetup ? ICloudSyncService(defaults: defaults) : nil)
        let resolvedPrefSync = preferencesSync ?? (isDefaultProductionSetup ? CloudPreferencesSync(defaults: defaults) : nil)
        self.iCloudSync = resolvedICloudSync
        self.preferencesSync = resolvedPrefSync
        self.thumbnailDisk = (thumbnailDirectory ?? (isDefaultProductionSetup ? URL.cachesDirectory.appending(path: "TabThumbnails") : nil))
            .map(TabThumbnailDisk.init)
        let persistedAccount = defaults.data(forKey: ICloudSyncService.lastIdentityTokenDefaultsKey)
        let isExplicitlyDisabled = (resolvedStore.iCloudState == .disabledByUser)
            && (resolvedICloudSync?.hasExplicitUserPreference != false)
        var initialFreeze = ICloudFreezeMachine(
            initiallyDisabledByUser: isExplicitlyDisabled,
            initiallyNormal: resolvedStore.iCloudState.isAvailable,
            confirmedAccount: persistedAccount,
            lastContainerPath: resolvedStore.iCloudDocumentsDirectoryURL?.path,
            requiresReadableIdentity: resolvedICloudSync != nil
        )
        if resolvedStore.iCloudState == .disabledByUser && !isExplicitlyDisabled {
            _ = initialFreeze.apply(.unconfiguredStandby)
        }
        if case .unavailable = resolvedStore.iCloudState, resolvedICloudSync?.hasExplicitUserPreference == false {
            _ = initialFreeze.apply(.unconfiguredStandby)
        } else if case .unavailable(let reason) = resolvedStore.iCloudState {
            let mapped: ICloudAbnormalReason = (reason == .notSignedIn) ? .notSignedIn : .containerUnavailable
            _ = initialFreeze.apply(.unavailable(mapped), hasFrozenItems: false)
            resolvedStore.setICloudFrozen(true)
            self.sessions.freezeICloudSessions(
                generation: initialFreeze.freezeGeneration, oldRoot: nil, activeTabSessionIDs: []
            )
        } else {
            self.sessions.setICloudColdStartConnecting(initialFreeze.isColdStartConnecting)
        }
        self.iCloudFreeze = initialFreeze
        self.syncsPreferencesWithICloud = resolvedPrefSync?.isEnabled
            ?? (defaults.object(forKey: CloudPreferencesSync.syncEnabledDefaultsKey) as? Bool ?? false)

        let rawExpanded = defaults.stringArray(forKey: Self.expandedKey) ?? [WorkspaceStore.defaultWorkspaceName]
        expanded = Set(rawExpanded.map(resolvedStore.migrateLegacyLogicalPath).filter { !$0.isEmpty })

        // 迁移旧版分区折叠键（例如 loc:本机 / loc:local -> loc:workspace；移除已合并的 loc:git）
        let rawCollapsed = defaults.stringArray(forKey: Self.collapsedSectionsKey) ?? []
        collapsedSections = Set(rawCollapsed.compactMap { entry -> String? in
            guard entry.hasPrefix("loc:") else { return entry }
            let raw = String(entry.dropFirst(4))
            if raw == "git" || raw == "Git仓库" { return nil }
            if let section = WorkspaceSection(fromStored: raw) {
                return "loc:\(section.rawValue)"
            }
            return entry
        })

        previewMode = defaults.string(forKey: Self.previewModeKey).map(PreviewMode.init(fromStored:)) ?? .auto
        navBehavior = defaults.string(forKey: Self.navBehaviorKey).map(NavButtonBehavior.init(fromStored:)) ?? .parentPath
        fileTreeOpenBehavior = defaults.string(forKey: Self.fileTreeOpenBehaviorKey)
            .map(FileTreeOpenBehavior.init(fromStored:)) ?? .newTab
        alwaysShowTabStripOnWide = defaults.object(forKey: Self.alwaysShowStripKey) as? Bool ?? false
        opensFileLinksInNewTab = defaults.object(forKey: Self.fileLinksNewTabKey) as? Bool ?? true
        remoteMedia = RemoteMediaPolicy(fromStored: defaults.string(forKey: Self.remoteMediaKey))
        imagePasteFormat = defaults.string(forKey: Self.imagePasteFormatKey).map(ImagePasteFormat.init(fromStored:)) ?? .original
        defaultCreateLocation = defaults.string(forKey: Self.defaultCreateLocationKey)
            .map(DefaultCreateLocation.init(fromStored:)) ?? .local
        copyPathStyle = defaults.string(forKey: Self.copyPathStyleKey)
            .map(CopyPathStyle.init(fromStored:)) ?? .relative

        let editorPrefsData = defaults.data(forKey: Self.editorPrefsKey)
        if let editorPrefsData, let decoded = try? JSONDecoder().decode(EditorPreferencesCodable.self, from: editorPrefsData) {
            editorPreferences = decoded.toPreferences()
        } else {
            editorPreferences = EditorPreferences()
            if let editorPrefsData {
                // 读不出不等于默认值：原数据另存，标记为读不出，同步不把默认值推上去
                Self.backUpUnreadable(editorPrefsData, key: Self.unreadableEditorPrefsKey, defaults: defaults)
                defaults.set(true, forKey: Self.localSyncDataUnreadableKey)
            }
        }

        favoriteEntries = Self.loadFavoriteEntries(defaults: defaults, store: resolvedStore)
        // 没齐的那几份里的先留着，齐了再对（`dropMissingRecords`）
        let migratedRecent = (defaults.stringArray(forKey: Self.recentKey) ?? [])
            .map(resolvedStore.migrateLegacyLogicalPath)
            .filter { !$0.isEmpty }
        var seenRecent: Set<String> = []
        recent = migratedRecent.filter { path in
            guard seenRecent.insert(path).inserted else { return false }
            return resolvedStore.isFile(path) || resolvedStore.mayStillExist(path)
        }

        if recent.isEmpty {
            let welcome = "\(WorkspaceStore.defaultWorkspaceName)/欢迎使用斟酌.md"
            if resolvedStore.isFile(welcome) {
                recent = [welcome]
            }
        }

        if let saved = defaults.stringArray(forKey: Self.recentKey), saved != recent {
            defaults.set(recent, forKey: Self.recentKey)
        }
        persistFavoriteEntries()
        refreshFavoriteList()
        for part in resolvedStore.indexParts where !resolvedStore.stage(of: part).isConclusive { uncheckedParts[part] = .leftFromLastRun }
        resolvedStore.onIndexApplied = { [weak self] in self?.indexDidApply() }
        resolvedStore.onFileChanges = { [weak self] batch in self?.fileChanges.publish(batch) }
        resolvedStore.unsavedDocumentPaths = { [weak self] in
            var paths: Set<String> = []
            self?.sessions.forEachSession { if $0.hasUnsavedChanges { paths.insert($0.logicalPath) } }
            return paths
        }
        sessions.isCloudUnavailableForSession = { [weak resolvedStore] path in
            guard WorkspacePath.isICloudContainerPath(path) else { return false }
            return resolvedStore?.stage(ofPath: path) != .complete
        }
        sessions.isWorkspaceInaccessible = { [weak resolvedStore] path in
            guard let resolvedStore else { return false }
            guard resolvedStore.stage(ofPath: path) == .complete else { return true }
            // 盘刚拔、还没重新扫描的，看磁盘
            let workspace = resolvedStore.workspace(named: WorkspacePath.workspace(of: path))
            guard let workspace, workspace.isExternalBookmark, let root = workspace.rootURL else { return false }
            return !FileManager.default.fileExists(atPath: root.path)
        }
        fileChangeSubscription = fileChanges.subscribe { [weak self] batch in
            self?.applySharedFileChanges(batch)
        }
        configureSessionOrigins()
        if let folder { configureBackups(in: folder) }
        wireCloudServices()

        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushAllSessionsWithBackgroundTask()
            }
        })

        notificationObservers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleMemoryWarning()
            }
        })
    }

    isolated deinit {
        if let fileChangeSubscription {
            fileChanges.unsubscribe(fileChangeSubscription)
        }
        for token in notificationObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func wireCloudServices() {
        if let engine = preferencesSync?.engine {
            engine.onApplyRemotePreferences = { [weak self] payload in
                self?.applySyncedPreferences(payload)
            }
            engine.onApplyRemoteFavorites = { [weak self] changes in
                guard let self else { return }
                favoriteEntries = FavoriteEntries.applying(changes, to: favoriteEntries, account: favoriteAccount)
            }
            engine.localSnapshotProvider = { [weak self] in
                self?.makePreferencesSyncLocalSnapshot()
                    ?? CloudPreferencesSync.LocalSnapshot(preferences: SyncedPreferencesPayload(), favorites: [:], isReadable: false)
            }
            engine.onAccountChanged = { [weak self] in
                self?.reconcileFavoriteAccount(accountChanged: true)
            }
            engine.onAdoptCloudState = { [weak self] cloudPreferences, cloudFavorites in
                self?.adoptCloudPreferencesAndFavorites(cloudPreferences, cloudFavorites)
            }
            engine.onLocalStateConfirmed = { [weak self] in
                guard let self, isLocalSyncDataUnreadable else { return }
                isLocalSyncDataUnreadable = false
                persistFavoriteEntries()
                persistPreferences()
            }
            engine.onInitialSyncTimedOut = { [weak self] in
                self?.preferencesSyncPrompt = .timedOut
            }
            engine.onNotice = { [weak self] notice in self?.report(notice) }
        }
        preferencesSync?.onPhaseChanged = { [weak self] in
            self?.preferencesSyncPhaseDidChange()
        }
        // KVS 报换号只提醒去核对云盘账号。真的变了或读不出时，由下面的 `onIdentityDidChange` 冻结。
        preferencesSync?.onKVSAccountChange = { [weak self] in
            self?.iCloudSync?.recheckIdentity()
        }
        // 先认账号再允许第一次读写：App 没在运行时换了号，旧账号的条目在第一次合并前就去掉（决定第六节第 3、6 条）
        preferencesSync?.checkAccountAtLaunch(
            previousIdentity: defaults.data(forKey: ICloudSyncService.lastIdentityTokenDefaultsKey)
        )
        reconcileFavoriteAccount(accountChanged: preferencesSync?.accountChangedAtLaunch ?? false)
        let wasUnreadable = isLocalSyncDataUnreadable
        preferencesSync?.start()
        // App 没在运行时换了 Apple 账号（或上次换号后没来得及提示）：这次打开提示一次
        if preferencesSync?.hasPendingAccountChangedNotice == true {
            preferencesSyncPrompt = .accountChanged
        }
        // 没开同步时「读不出」的标记一直在，提示过就不再每次启动都说
        if wasUnreadable, !hasToldUnreadablePreferences { reportUnreadablePreferences(restoredFromCloud: !isLocalSyncDataUnreadable) }

        iCloudSync?.onColdStartAccountSwitch = { [weak self] _, _ in
            guard let self else { return }
            self.advanceBackupGeneration()
            self.clearLocalICloudContainerReferences(roots: [])
            self.reconcileFavoriteAccount(accountChanged: true)
        }
        iCloudSync?.onStateChanged = { [weak self] state in
            guard let self else { return }
            // 任何推进提问凭据的连接切换都必须先撤下已失效的「斟酌笔记」询问，待新容器就绪后按需重问。
            if case .disabledByUser = state {
                self.defaultFolderQuestionID = nil
            } else {
                self.invalidateDefaultFolderQuestion()
            }
            let signal = self.freezeSignal(for: state)
            let transition = self.applyICloudFreezeSignal(signal)
            // 同步冻结本身已作废扫描和下载。同一个状态变化只分配一次导入代次。
            let generation = transition.shouldFreezeNow
                ? self.store.iCloudImportFence.generation : self.store.beginICloudImportTransition()
            let previous = self.iCloudStateTask
            self.iCloudStateTask = Task { @MainActor [weak self] in
                await previous?.value
                guard let self else { return }
                await self.handleICloudStateChange(state, announcedGeneration: generation)
                if self.store.isCurrentICloudImportGeneration(generation) {
                    self.restoreWaitingBackups()
                }
            }
        }
        iCloudSync?.onIdentityDidChange = { [weak self] in
            self?.handleIdentityChange()
        }
        iCloudSync?.onMetadataDidUpdate = { [weak self] availabilities, needsDiskRescan in
            guard let self, !self.isICloudFrozen else { return }
            self.store.applyMetadataAvailability(availabilities)
            guard needsDiskRescan else { return }
            Task { @MainActor [weak self] in await self?.rescanAndExpandNewFolders(.iCloud) }
        }
        iCloudSync?.start()
    }

    private var hasFrozenICloudItems: Bool {
        if sessions.hasFrozenSessions { return true }
        if store.hasFrozenICloudTree { return true }
        if registeredWindows.contains(where: { win in
            win.tabs.contains { $0.documentPath.map(WorkspacePath.isICloudContainerPath) == true }
        }) { return true }
        return false
    }

    private func activeTabSessionIDs() -> Set<SessionID> {
        var ids: Set<SessionID> = []
        for win in registeredWindows {
            for tab in win.tabs {
                if let session = win.existingSession(for: tab) {
                    ids.insert(session.id)
                }
            }
        }
        return ids
    }

    private func freezeSignal(for state: ICloudAvailabilityState) -> ICloudFreezeSignal {
        let neverChosen = iCloudSync?.hasExplicitUserPreference == false
        return switch state {
        case .loading:
            .connecting
        case .disabledByUser where neverChosen, .unavailable where neverChosen:
            // 从没用过iCloud云盘的设备（没做过选择，也没探测到云端文稿）静默待命：没登录也不冻结，不显示「iCloud不可用」。
            // 以后自动开启时直接进入正常态，再照常响应冻结和换号。
            .unconfiguredStandby
        case .disabledByUser:
            .disabledByUser
        case .unavailable(let reason):
            .unavailable(reason == .notSignedIn ? .notSignedIn : .containerUnavailable)
        case .available(let docsURL):
            .connected(account: iCloudSync?.currentIdentityTokenData(), containerPath: docsURL.path)
        }
    }

    /// 云盘账号换了或读不出（在任何 await 之前同步冻结）。账号没变的通知不会走到这里（`ICloudSyncService.recheckIdentity`）。
    private func handleIdentityChange() {
        let transition = applyICloudFreezeSignal(.identityChanged(currentAccount: iCloudSync?.currentIdentityTokenData()))
        if let preferencesSync {
            preferencesSync.identityDidChange()
            reconcileFavoriteAccount(accountChanged: false)
        } else if transition.accountOrContainerChanged {
            reconcileFavoriteAccount(accountChanged: true)
        }
    }

    /// 同步套用状态机指令（零 await）：立即锁写 iCloud 会话、冻结文件树并撤下「斟酌笔记」询问。
    @discardableResult
    private func applyICloudFreezeSignal(_ signal: ICloudFreezeSignal) -> ICloudFreezeTransition {
        let hasItems = hasFrozenICloudItems
            || !store.workspaces.filter(\.isICloud).isEmpty
            || !store.rootLooseFiles(in: .iCloud).isEmpty
        let previousAccount = iCloudFreeze.confirmedAccount
        let transition = iCloudFreeze.apply(signal, hasFrozenItems: hasItems)
        if transition.accountOrContainerChanged {
            advanceBackupGeneration()
        }
        if transition.shouldFreezeNow {
            // 同一账号接回来，云端文稿是陆续回来的，没有不等于没了：上次留下来的这次运行不对了，下次启动再说
            if uncheckedParts[.iCloud] == .leftFromLastRun { uncheckedParts[.iCloud] = nil }
            abandonActiveReload()
            invalidateDefaultFolderQuestion()
            // 先冻结会话再换索引：索引一换，等着 iCloud 的备份马上会接回来，那时会话池要已经知道是冻结，不然就恢复成和原件断开的了
            sessions.freezeICloudSessions(
                generation: transition.generation,
                oldRoot: store.iCloudDocumentsDirectoryURL,
                activeTabSessionIDs: activeTabSessionIDs()
            )
            store.setICloudFrozen(true)
            for win in registeredWindows {
                win.dismissICloudEditingModalsOnFreeze()
            }
            dismissICloudDownloadNotices()
            refreshFavoriteList()
        }
        if let previousAccount, let account = iCloudFreeze.confirmedAccount, !SyncAccountIdentity.isSame(previousAccount, account) {
            uncheckedParts[.iCloud] = .accountChanged
            discardICloudThumbnails()
        }
        // 空容器换址时同一信号需要先锁旧容器，再启用新容器。
        if transition.didBecomeUsable {
            sessions.setICloudColdStartConnecting(false)
            sessions.clearICloudFreezeIfNoFrozenSessions()
            if store.isICloudFrozen {
                store.setICloudFrozen(false)
            }
        } else if case .disabledByUser = signal {
            abandonActiveReload()
            sessions.setICloudColdStartConnecting(false)
            sessions.clearICloudFreezeIfNoFrozenSessions()
        } else if case .unconfiguredStandby = signal {
            sessions.setICloudColdStartConnecting(false)
            sessions.clearICloudFreezeIfNoFrozenSessions()
            if store.isICloudFrozen { store.setICloudFrozen(false) }
        }
        return transition
    }

    /// 恢复横幅已在呈现的窗口里展示过以后才清掉待显示队列（决定一6）。
    func markICloudRecoveryBannerDisplayed(in window: WindowModel) {
        guard window.acceptsBackups, iCloudFreeze.hasPendingRecoveryBanner else { return }
        iCloudFreeze.markRecoveryBannerDisplayed()
    }

    /// 再次冻结或关掉iCloud云盘时，正在进行的重载当场作废。按钮马上让出来，不等停在协调或下载上的那几篇。
    private func abandonActiveReload() {
        activeReload?.task.cancel()
        activeReload = nil
        isReloadingFrozenICloud = false
    }

    /// 用户点「重新载入」后一次性重载所有窗口中冻结的 iCloud 会话并解除整块冻结。
    /// 多窗口同时点击共用同一次重载；若重载前或途中 iCloud 再次不正常，保持冻结；
    /// 个别文稿暂时载入不了（没下载完、停在文件协调上、云端还没有）时，保留该会话与备份待重试，其余文稿先行恢复可用。
    func reloadFrozenICloudSessions() async {
        if let activeReload {
            await activeReload.task.value
            return
        }
        let ticket: ICloudFreezeMachine.ReloadTicket
        let isRetryOnly: Bool
        if let beginTicket = iCloudFreeze.beginReload() {
            ticket = beginTicket
            isRetryOnly = false
        } else if iCloudFreeze.isUsable, sessions.hasFrozenSessions {
            ticket = ICloudFreezeMachine.ReloadTicket(
                generation: sessions.freezeGeneration,
                account: iCloudFreeze.confirmedAccount,
                accountChanged: false
            )
            isRetryOnly = true
        } else {
            return
        }
        guard let docsURL = store.iCloudDocumentsDirectoryURL else { return }
        let id = UUID()
        isReloadingFrozenICloud = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await performFrozenReload(id, ticket: ticket, isRetryOnly: isRetryOnly, docsURL: docsURL)
            endReload(id)
            // 窗口可能在读盘途中才出现；正常、单篇重试和中止都要在清标志后重查。
            restoreWaitingBackups()
        }
        activeReload = (id, task)
        await task.value
    }

    /// 各篇都处理完了，按钮让出来：留作冻结的那几篇马上能再点一次。
    private func endReload(_ id: UUID) {
        guard activeReload?.id == id else { return }
        activeReload = nil
        isReloadingFrozenICloud = false
    }

    private func performFrozenReload(_ id: UUID, ticket: ICloudFreezeMachine.ReloadTicket, isRetryOnly: Bool, docsURL: URL) async {
        let importGeneration = store.iCloudImportFence.generation
        let isStillNormal: () -> Bool = { [weak self] in
            guard let self, !Task.isCancelled else { return false }
            let stateReady = isRetryOnly ? self.iCloudFreeze.isUsable : self.iCloudFreeze.canReload
            guard stateReady,
                  self.iCloudFreeze.freezeGeneration == ticket.generation,
                  self.store.iCloudDocumentsDirectoryURL == docsURL,
                  self.store.isCurrentICloudImportGeneration(importGeneration)
            else { return false }
            if let sync = self.iCloudSync {
                guard let connected = sync.connectedAccount else { return false }
                if let expectedAccount = ticket.account, !SyncAccountIdentity.isSame(expectedAccount, connected) {
                    return false
                }
            }
            return true
        }
        guard isStillNormal() else { return }

        let frozen = sessions.frozenSessionIDs().compactMap { sessions.session(id: $0) }
        let targets = await resolveReloadTargets(frozen, accountChanged: ticket.accountChanged, in: docsURL, generation: importGeneration)
        guard isStillNormal() else { return }

        let outcomes = await sessions.reloadFrozenICloudSessions(
            expectedGeneration: ticket.generation,
            accountChanged: ticket.accountChanged,
            resolveTargetResult: { targets[$0.id] ?? .temporarilyUnavailable },
            isStillNormal: isStillNormal
        )
        // 冻结期间还看得到旧稿，可能又拍了一张
        if ticket.accountChanged { discardICloudThumbnails() }
        let onlyTemporarilyUnavailableRemain = sessions.frozenSessionIDs().allSatisfy { outcomes[$0] == .temporarilyUnavailable }
        guard isStillNormal(), onlyTemporarilyUnavailableRemain else { return }

        let missingCleanIDs = Set(outcomes.compactMap { $0.value == .cleanOriginalMissing ? $0.key : nil })
        if !missingCleanIDs.isEmpty {
            for win in registeredWindows {
                win.clearSessionBindings(for: missingCleanIDs)
            }
        }
        reportUnavailableAfterReload()

        // 后面只剩重新扫描，它可能一直不回来，不算在重载里：iCloud 那一份自己是「等着」
        if isRetryOnly {
            endReload(id)
            // 下载成功或占位符被原件取代后，删除、改名与分享都要看到同一份新索引。
            await store.rescan(touching: [.iCloud], generation: importGeneration)
            guard isStillNormal() else { return }
            refreshFavoriteList()
            sessions.retryRecoveredCloudSessions()
            return
        }

        guard iCloudFreeze.finishReload(ticket: ticket) else { return }
        endReload(id)

        let generation = store.beginICloudImportTransition()
        let oldNames = Set(store.workspaces.map(\.name))
        store.setICloudFrozen(false)
        await store.updateICloudState(.available(documentsURL: docsURL), announcedGeneration: generation)
        guard !isICloudFrozen, store.isCurrentICloudImportGeneration(generation) else { return }
        applyLatestICloudMetadata()

        let newICloudWorkspaces = store.workspaces.filter { $0.isICloud && !oldNames.contains($0.name) }
        if !newICloudWorkspaces.isEmpty {
            setLocationSectionExpanded(.iCloud, true)
            if newICloudWorkspaces.contains(where: { $0.name == WorkspaceStore.iCloudDefaultWorkspacePath }) {
                setExpanded(WorkspaceStore.iCloudDefaultWorkspacePath, true)
            }
        }
        refreshFavoriteList()
        sessions.retryRecoveredCloudSessions()
    }

    /// 各篇同时去找原件、按需下载，总共只等 `reloadDownloadLimit`。没有结果的那几篇由调用方按「暂时不可用」处理。
    private func resolveReloadTargets(
        _ frozen: [DocumentSession], accountChanged: Bool, in docsURL: URL, generation: UUID
    ) async -> [SessionID: DocumentSessionCore.FrozenReloadTarget] {
        var targets: [SessionID: DocumentSessionCore.FrozenReloadTarget] = [:]
        let lookups = frozen.compactMap { session -> Task<Void, Never>? in
            if accountChanged, session.isLoaded, session.hasUnsavedChanges {
                // 旧账号的字不进新账号，不用找原件，直接转只读。
                targets[session.id] = .confirmedMissing
                return nil
            }
            return Task { @MainActor [store] in
                let target = await store.resolveReloadTarget(
                    for: session.logicalPath, in: docsURL, expectedGeneration: generation
                )
                if target != .stale { targets[session.id] = target }
            }
        }
        let limit = reloadDownloadLimit
        let deadline = Task {
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled else { return }
            for lookup in lookups { lookup.cancel() }
        }
        await withTaskCancellationHandler {
            for lookup in lookups { await lookup.value }
        } onCancel: {
            for lookup in lookups { lookup.cancel() }
        }
        deadline.cancel()
        return targets
    }

    /// 重载以后还有载入不了的：说一声，免得点了「重新载入」看不出动静。
    private func reportUnavailableAfterReload() {
        let names = sessions.frozenSessionIDs().compactMap { sessions.session(id: $0).map { WorkspacePath.name(of: $0.logicalPath) } }
        guard let first = names.first, let win = activeWindowForIncomingURL() else { return }
        win.showToast(names.count == 1
            ? "暂时无法从iCloud载入“\(first)”，请稍后重试。"
            : "暂时无法从iCloud载入\(names.count)篇文稿，请稍后重试。")
    }

    /// 冻结期间到的同步状态没有套上，解冻后补一次。同步服务里存的总是这次连接的最新一份。
    private func applyLatestICloudMetadata() {
        guard let latest = iCloudSync?.metadataAvailabilityByPath, !latest.isEmpty else { return }
        store.applyMetadataAvailability(latest)
    }

    /// 打开应用内 iCloud 云盘开关：连接容器，接好以后容器里没有「斟酌笔记」就问用户一次（修复重构计划 3E-6 第 5 件）。
    /// 正在关闭云盘时不算数，也不留下要问的标记。
    func enableICloudDrive() {
        guard !isDisablingICloudDrive else { return }
        asksAboutDefaultFolderOnNextConnection = true
        uncheckedParts[.iCloud] = .leftFromLastRun
        _ = iCloudFreeze.apply(.enabledByUser)
        store.setICloudFrozen(false)
        sessions.setICloudColdStartConnecting(true)
        if let iCloudSync {
            iCloudSync.setUserEnabled(true)
        }
    }

    /// 用户回答了「iCloud云盘里还没有“斟酌笔记”」（修复重构计划 3E-6 第 5 件）。提问马上作废（这一步是同步的，
    /// 别的窗口跟着撤下），新建、关闭接着在后台做；返回做完的那一步，没有要等的返回 nil。
    /// 选「取消」时开关退回关闭，走关闭「使用iCloud云盘」的那一套，关不掉（被打开着的文稿挡下）时交回错误，由界面提示。
    @discardableResult
    func answerICloudDefaultFolderQuestion(_ choice: ICloudDefaultFolderChoice, id: UUID?) -> Task<Error?, Never>? {
        guard let id, id == defaultFolderQuestionID, store.isCurrentICloudImportGeneration(id),
              let directory = store.iCloudDocumentsDirectoryURL else { return nil }
        defaultFolderQuestionID = nil
        switch choice {
        case .waitForCloud:
            return nil
        case .createFolder:
            // 等容器接好再建，但后面的状态处理、关闭云盘不等它：iCloud不回应时新建一直停着。
            // 那时晚到的新建按代次作废（`ensureICloudDefaultWorkspaceSeeded`在协调区里核对）。
            let previous = iCloudStateTask
            return Task { @MainActor [weak self] in
                await previous?.value
                guard let self, store.isCurrentICloudImportGeneration(id) else { return nil }
                do {
                    try await store.ensureICloudDefaultWorkspaceSeeded(at: directory, generation: id)
                } catch {
                    guard store.isCurrentICloudImportGeneration(id) else { return nil }
                    return error
                }
                await store.rescan(.iCloud)
                if store.isCurrentICloudImportGeneration(id), store.hasICloudDefaultWorkspace {
                    setLocationSectionExpanded(.iCloud, true)
                    setExpanded(WorkspaceStore.iCloudDefaultWorkspacePath, true)
                }
                return nil
            }
        case .cancel:
            return Task { @MainActor [weak self] in
                guard let self, store.isCurrentICloudImportGeneration(id) else { return nil }
                return await disableICloudDrive()
            }
        }
    }

    /// 关闭应用内 iCloud 云盘开关：先保存并关闭全部已打开的云端容器文稿（若有未保存或冲突则中止并返回错误），
    /// 停掉后台元数据查询后回收本机已下载的云端副本、清理本机界面中的云端标签页与记录，但不修改云端收藏与文件。
    func disableICloudDrive() async -> Error? {
        guard !isDisablingICloudDrive, !isReloadingFrozenICloud, !sessions.isReloadingFrozenICloud else {
            return FileOperationBlocked.busy("iCloud云盘")
        }
        isDisablingICloudDrive = true
        store.suspendICloudImports(true)
        invalidateDefaultFolderQuestion()
        let closingGeneration = store.iCloudImportFence.generation
        defer {
            store.suspendICloudImports(false)
            isDisablingICloudDrive = false
        }

        let wasSyncRunning = iCloudSync?.isUserEnabled == true
        // 先停掉启动/后台容器探测与元数据查询并等在途状态切换落定，防止关闭中途并发切回 `.available` 并打开云端会话
        iCloudSync?.stopMetadataQueryImmediately()
        await iCloudStateTask?.value

        guard store.isCurrentICloudImportGeneration(closingGeneration) else { return nil }
        var evictTargetURL = store.iCloudDocumentsDirectoryURL
        if evictTargetURL == nil, let iCloudSync {
            // 还没接上过。取容器地址可能一直不回来，到时限就先关；以后取到了、那时还关着，再回收本机副本
            let lookup = Task { await iCloudSync.resolveExistingContainerDocumentsURLReadOnly() }
            if let found = await lookup.value(atMost: iCloudResultLimit) {
                evictTargetURL = found
            } else {
                Task { [weak self] in
                    guard let late = await lookup.value, let self, !isICloudDriveEnabled else { return }
                    await store.evictLocalICloudCopies(explicitDirectory: late)
                }
            }
            guard store.isCurrentICloudImportGeneration(closingGeneration) else { return nil }
        }

        let iCloudRoots = store.workspaces.filter(\.isICloudContainerWorkspace).map(\.name)
            + store.rootLooseFiles(in: .iCloud)
            + (store.frozenICloudTree?.workspaces.map(\.name) ?? [])
            + (store.frozenICloudTree?.rootLooseFiles ?? [])
        let activeICloudSessions = sessions.allSessionPaths().filter { WorkspacePath.isICloudContainerPath($0) }
        let pathsToClose = Array(Set(iCloudRoots + activeICloudSessions))

        do {
            try await sessions.withClosedDocuments(at: pathsToClose, allowingFrozenICloud: isICloudFrozen) {
                await store.withSuppressedDiff(prefixes: pathsToClose, suppressICloud: true) {
                    guard store.isCurrentICloudImportGeneration(closingGeneration) else { return }
                    iCloudSync?.stopMetadataQueryImmediately()
                    // 开关关掉了：还没问的、正在问的「斟酌笔记」都不用问了（修复重构计划 3E-6 第 5 件）
                    asksAboutDefaultFolderOnNextConnection = false
                    defaultFolderQuestionID = nil
                    _ = iCloudFreeze.apply(.disabledByUser)
                    store.setICloudFrozen(false)
                    sessions.clearICloudFreezeIfNoFrozenSessions()
                    sessions.setICloudColdStartConnecting(false)
                    await store.evictLocalICloudCopies(explicitDirectory: evictTargetURL)
                    guard store.isCurrentICloudImportGeneration(closingGeneration) else { return }
                    clearLocalICloudContainerReferences(roots: pathsToClose)
                    if let iCloudSync {
                        iCloudSync.setUserEnabled(false)
                        await iCloudStateTask?.value
                    } else {
                        await store.updateICloudState(.disabledByUser)
                    }
                }
            }
            return nil
        } catch {
            // 开头停掉的探测和元数据监听要接回来。冻结中已经接上的只补监听，不重新探测，免得「重新载入」又退回「iCloud不可用」。
            if wasSyncRunning {
                if isICloudFrozen { iCloudSync?.resumeInterruptedConnection() } else { iCloudSync?.refreshContainer() }
            }
            return error
        }
    }

    /// 换了 Apple 账号：同一个路径在新账号里是另一篇，画面只按路径认，旧账号的不能留着给它用。
    private func discardICloudThumbnails() {
        for win in registeredWindows { win.discardThumbnails(where: WorkspacePath.isICloudContainerPath) }
        pagePictures.removeAll { $0.entry.page.documentPath.map(WorkspacePath.isICloudContainerPath) == true }
    }

    /// 关 iCloud 云盘、换账号时清掉本机记着的 iCloud 路径（快照、最近项目、展开状态、标签页）。
    /// 收藏不在这里清：关 iCloud 云盘只是不显示（R1），换账号另由 `reconcileFavoriteAccount` 清。
    private func clearLocalICloudContainerReferences(roots: [String]) {
        let matchesICloud: (String) -> Bool = { path in
            WorkspacePath.isICloudContainerPath(path)
                || roots.contains(where: { WorkspacePathMigration.matches(path, prefix: $0) })
        }
        sessions.forgetSnapshots(matching: matchesICloud)

        recent.removeAll(where: matchesICloud)
        expanded = Set(expanded.filter { !matchesICloud($0) })
        if registeredWindows.isEmpty {
            // 冷启动即发生 Apple ID 切换时，WindowModel 尚未挂载，需直接清理持久化的旧账号 iCloud 标签页
            WindowModel.scrubPersistedICloudTabs(in: defaults)
        } else {
            for win in registeredWindows {
                for root in roots {
                    win.cleanupWindowDeletedPrefix(root)
                }
                win.cleanupICloudContainerPaths()
            }
        }
        dismissICloudDownloadNotices()
        pruneAllUnusedSessions()
    }

    private func handleICloudStateChange(
        _ state: ICloudAvailabilityState,
        announcedGeneration: UUID
    ) async {
        // 整块冻结期间绝不把恢复后的容器静默扫进实时索引，也不清理最近项目和标签页，等用户点「重新载入」（决定五9、五10）。
        if isICloudFrozen {
            store.setICloudStateWhileFrozen(state, announcedGeneration: announcedGeneration)
            refreshFavoriteList()
            return
        }
        if case .disabledByUser = state {
            await store.updateICloudState(.disabledByUser, announcedGeneration: announcedGeneration)
            uncheckedParts[.iCloud] = .leftFromLastRun
            dropMissingRecords()
            refreshFavoriteList()
            return
        }
        let oldNames = Set(store.workspaces.map(\.name))
        await store.updateICloudState(state, announcedGeneration: announcedGeneration)
        // 冻结了，或者又换了代次：第一次扫描可能还没回来，剩下的由后一次状态变化接着做
        guard !isICloudFrozen, store.isCurrentICloudImportGeneration(announcedGeneration) else {
            refreshFavoriteList()
            return
        }
        let newICloudWorkspaces = store.workspaces.filter { $0.isICloud && !oldNames.contains($0.name) }
        if !newICloudWorkspaces.isEmpty {
            setLocationSectionExpanded(.iCloud, true)
            if newICloudWorkspaces.contains(where: { $0.name == WorkspaceStore.iCloudDefaultWorkspacePath }) {
                setExpanded(WorkspaceStore.iCloudDefaultWorkspacePath, true)
            }
        }
        // 映射表、「使用iCloud云盘」开关可能变了：收藏重新换算显示路径（不改条目，不合并）
        refreshFavoriteList()
        sessions.retryRecoveredCloudSessions()
    }

    /// 用户打开开关以后容器头一回接好、扫完：里面没有「斟酌笔记」就问（修复重构计划 3E-6 第 5 件）。已经有同名的项目就不问：
    /// 和新建时一样判重（不区分大小写，算上没下载的占位符），问了点「新建」也不会建。列不出来的先不问，列得出了再说。
    /// 这台设备多半还看不到别的设备建的「斟酌笔记」，正因为看不到才问，不猜。
    /// App 不自己建：自动接上的容器（同步服务探测到容器里本来就有东西）、以前就开着的，都不问也不建。
    private func askAboutDefaultFolderIfMissing() {
        let path = WorkspaceStore.iCloudDefaultWorkspacePath
        let generation = store.iCloudImportFence.generation
        guard asksAboutDefaultFolderOnNextConnection, !isDisablingICloudDrive, store.canUseICloudImportGeneration(generation),
              store.stage(ofPath: path) == .complete else { return }
        asksAboutDefaultFolderOnNextConnection = false
        if store.existingPathMatchingCaseInsensitively(path) == nil { defaultFolderQuestionID = generation }
    }

    /// 留着的最近项目、标签页、最近关闭，等它们那一份齐了再和磁盘对：里面没有的去掉。收藏不在这里去掉。
    /// 只对齐了的那几份。冻结的、等重新授权的、有文件夹列不出的，都不能凭「没看到」去掉。
    func dropMissingRecords() {
        // 有没存的字的那一页要留给它，先等备份列出来
        guard !scanningBackups else { return }
        let ready = uncheckedParts.filter { canCheckRecords(of: $0.key) }
        guard !ready.isEmpty else { return }
        for part in ready.keys { uncheckedParts[part] = nil }
        let isMissing: (String) -> Bool = { [self] path in
            !store.isFile(path) && ready[store.indexPart(of: path)] != nil && !waitingForBackup(of: path)
        }
        if recent.contains(where: isMissing) { recent.removeAll(where: isMissing) }
        for win in registeredWindows {
            win.dropMissingDocuments(keepsCurrentPage: { [store] in ready[store.indexPart(of: $0)] == .accountChanged }, where: isMissing)
        }
    }

    /// iCloud 的还要核对实时账号：账号刚退出、通知还没到的时候，容器可能已经空了。
    private func canCheckRecords(of part: IndexPart) -> Bool {
        let stage = store.stage(of: part)
        guard part == .iCloud, stage == .complete else { return stage.isConclusive }
        return store.cloudAccountCheck?().isCurrent != false
    }

    /// 用户给等重新授权的那一行重新选了文件夹。选的可能不是原来那个，里面没有不能说明原来的没了，这次运行不再凭它清记录。
    /// 没换成的照旧等着。
    func keepRecords(ofFolder id: UUID, _ keeps: Bool = true) {
        uncheckedParts[.external(id)] = keeps ? nil : .leftFromLastRun
    }

    func makeSyncedPreferencesPayload() -> SyncedPreferencesPayload {
        SyncedPreferencesPayload(
            showsLineNumbers: editorPreferences.showsLineNumbers,
            lineHeightMultiple: editorPreferences.lineHeightMultiple,
            fontSizeOffset: editorPreferences.fontSizeOffset,
            maxLineWidth: editorPreferences.maxLineWidth,
            usesOLEDBlack: editorPreferences.usesOLEDBlack,
            themeRaw: editorPreferences.theme.rawValue,
            previewModeRaw: previewMode.rawValue,
            navBehaviorRaw: navBehavior.rawValue,
            fileTreeOpenBehaviorRaw: fileTreeOpenBehavior.rawValue,
            opensFileLinksInNewTab: opensFileLinksInNewTab,
            alwaysShowTabStripOnWide: alwaysShowTabStripOnWide,
            imagePasteFormatRaw: imagePasteFormat.rawValue,
            defaultCreateLocationRaw: defaultCreateLocation.rawValue,
            copyPathStyleRaw: copyPathStyle.rawValue
        )
    }

    /// 套用同步来的整套设置。只在同步的回调里调用：同步对象这时不让本机的改动再触发合并。
    private func applySyncedPreferences(_ payload: SyncedPreferencesPayload) {
        do {
            let nextEditor = EditorPreferences(
                showsLineNumbers: payload.showsLineNumbers,
                lineHeightMultiple: payload.lineHeightMultiple,
                fontSizeOffset: payload.fontSizeOffset,
                maxLineWidth: payload.maxLineWidth,
                usesOLEDBlack: payload.usesOLEDBlack,
                theme: AppTheme(fromStored: payload.themeRaw)
            )
            if editorPreferences != nextEditor { editorPreferences = nextEditor }

            let nextPreview = PreviewMode(fromStored: payload.previewModeRaw)
            if previewMode != nextPreview { previewMode = nextPreview }

            let nextNav = NavButtonBehavior(fromStored: payload.navBehaviorRaw)
            if navBehavior != nextNav { navBehavior = nextNav }

            let nextOpenBehavior = FileTreeOpenBehavior(fromStored: payload.fileTreeOpenBehaviorRaw)
            if fileTreeOpenBehavior != nextOpenBehavior { fileTreeOpenBehavior = nextOpenBehavior }

            if opensFileLinksInNewTab != payload.opensFileLinksInNewTab {
                opensFileLinksInNewTab = payload.opensFileLinksInNewTab
            }
            if alwaysShowTabStripOnWide != payload.alwaysShowTabStripOnWide {
                alwaysShowTabStripOnWide = payload.alwaysShowTabStripOnWide
            }

            let nextPasteFormat = ImagePasteFormat(fromStored: payload.imagePasteFormatRaw)
            if imagePasteFormat != nextPasteFormat { imagePasteFormat = nextPasteFormat }

            let nextCreateLocation = DefaultCreateLocation(fromStored: payload.defaultCreateLocationRaw)
            if defaultCreateLocation != nextCreateLocation { defaultCreateLocation = nextCreateLocation }

            let nextCopyStyle = CopyPathStyle(fromStored: payload.copyPathStyleRaw)
            if copyPathStyle != nextCopyStyle { copyPathStyle = nextCopyStyle }
        }
    }

    /// 本机此刻的设置与 iCloud 个人收藏，给同步合并、比对用（每次现取，不缓存）。iCloud 收藏直接取条目里的规范路径：
    /// 这台设备上还没有文件的、关了「使用iCloud云盘」不显示的也算，不等容器接上。
    private func makePreferencesSyncLocalSnapshot() -> CloudPreferencesSync.LocalSnapshot {
        CloudPreferencesSync.LocalSnapshot(
            preferences: makeSyncedPreferencesPayload(),
            favorites: FavoriteEntries.syncRecords(favoriteEntries, account: favoriteAccount),
            isReadable: !isLocalSyncDataUnreadable
        )
    }

    /// 同步对象换了阶段：开关的显示状态和要不要弹框都跟着它走。
    private func preferencesSyncPhaseDidChange() {
        guard let preferencesSync else { return }
        if syncsPreferencesWithICloud != preferencesSync.isEnabled {
            syncsPreferencesWithICloud = preferencesSync.isEnabled
        }
        if isConfirmingPreferencesSync != preferencesSync.isAwaitingInitialSync {
            isConfirmingPreferencesSync = preferencesSync.isAwaitingInitialSync
        }
        switch preferencesSync.phase {
        case .awaitingResolution:
            preferencesSyncPrompt = preferencesSync.resolutionReason == .largeDifference ? .largeDifference : .chooseSide
        case .awaitingInitialSync, .active:
            preferencesSyncPrompt = nil
        case .disabled:
            if preferencesSyncPrompt == .chooseSide || preferencesSyncPrompt == .largeDifference { preferencesSyncPrompt = nil }
            if preferencesSyncPrompt == nil, preferencesSync.hasPendingAccountChangedNotice {
                preferencesSyncPrompt = .accountChanged
            }
        }
    }

    /// 用户选了以云端为准：云端的整套设置套到本机，云端的收藏换掉本机的 iCloud 收藏（本机工作区、外部文件夹里的收藏不动）。
    private func adoptCloudPreferencesAndFavorites(
        _ cloudPreferences: SyncedPreferencesPayload, _ cloudFavorites: [String: FavoriteSyncRecord]
    ) {
        applySyncedPreferences(cloudPreferences)
        favoriteEntries = FavoriteEntries.replacingICloudEntries(of: favoriteEntries, with: cloudFavorites, account: favoriteAccount)
    }

    /// 差异选择弹框里的选择。
    func resolvePreferencesSync(_ choice: CloudPreferencesSync.InitialSyncChoice) {
        preferencesSync?.resolveInitialSync(choice)
    }

    /// 超时弹框里的「重试」。
    func retryPreferencesSync() {
        preferencesSyncPrompt = nil
        syncsPreferencesWithICloud = true
    }

    /// 超时弹框里的「以本机开始同步」：云端状态没确认到，用户确定云端没有要留的东西。
    func startPreferencesSyncFromLocal() {
        preferencesSyncPrompt = nil
        preferencesSync?.startFromLocalWithoutConfirmation()
    }

    /// 超时提示、换号提示看过了。只作废正在问的那一种，紧接着换成的另一种不受影响。
    /// 差异选择不能这样收起，只能由它的三个按钮回答（`resolvePreferencesSync`）。
    func acknowledgePreferencesSyncPrompt(_ prompt: PreferencesSyncPrompt) {
        guard preferencesSyncPrompt == prompt else { return }
        switch prompt {
        case .chooseSide, .largeDifference:
            return
        case .accountChanged:
            preferencesSync?.clearAccountChangedNotice()
        case .timedOut:
            break
        }
        preferencesSyncPrompt = nil
    }

    /// 本机改了设置：合并一次。同步关着、正在套用同步来的设置时，同步对象自己不动。
    private func pushPreferencesToCloudIfNeeded() { preferencesSync?.localStateDidChange() }

    func handleAppDidBecomeActive() {
        iCloudSync?.resumeMonitoring()
        if isICloudFrozen && iCloudFreeze.health.isAbnormal {
            iCloudSync?.refreshContainer(reportUnchanged: true)
        }
        if syncsPreferencesWithICloud {
            preferencesSync?.pullFromCloud()
        }
    }

    func handleSceneDidEnterBackground(leavingScene: UIWindowScene?) {
        // iPad 多窗口下只有所有窗口都离开前台时才暂停全局 iCloud 监听，避免关闭一个窗口停掉另一前台窗口的更新
        let hasOtherForegroundScene = UIApplication.shared.connectedScenes.contains { scene in
            guard let windowScene = scene as? UIWindowScene else { return false }
            if let leavingScene, windowScene === leavingScene { return false }
            return windowScene.activationState == .foregroundActive || windowScene.activationState == .foregroundInactive
        }
        guard !hasOtherForegroundScene else { return }
        restoreDismissedNotices()
        iCloudSync?.pauseMonitoring()
    }

    var registeredWindows: [WindowModel] {
        windows.values.compactMap(\.value)
    }

    var isPrimaryWindowUnclaimed: Bool {
        registeredWindows.isEmpty
    }

    /// 同一路径只由一个工作循环处理。循环用磁盘身份区分同一交付与等待期间新到的交付。
    @ObservationIgnored private var runningInboxPaths: Set<String> = []

    func claimInboxPath(_ url: URL) -> Bool {
        runningInboxPaths.insert(WorkspaceStore.incomingPathKey(url)).inserted
    }

    func finishInboxPath(_ url: URL) {
        runningInboxPaths.remove(WorkspaceStore.incomingPathKey(url))
    }

    func registerWindow(_ win: WindowModel) {
        windows = windows.filter { $0.value.value != nil }
        windows[win.windowID] = WeakWindow(value: win)
    }

    func unregisterWindow(_ id: UUID) {
        let closingWindow = windows[id]?.value
        closingWindow?.retire()
        let wasPrimary = closingWindow?.isPrimaryTabPersistence == true
        let leaving = closingWindow.map { win in
            Set(win.tabs.compactMap { win.existingSession(for: $0)?.id })
        } ?? []
        // 先取编辑器全文和原标签页ID，再拆窗口。写盘不等工作区的协调器。
        for id in leaving { sessions.session(id: id)?.backUpNow() }
        windows.removeValue(forKey: id)
        pagePictures.removeAll { $0.window == id }
        sessions.snapshotAllAndPersist()
        sessions.releaseControllers(forClosedWindow: id)
        if wasPrimary, let successor = registeredWindows.first {
            successor.promoteToPrimaryTabPersistence()
        }
        for id in leaving where sessions.detachedDraft(id) != nil && !isShowingDraft(id) {
            draftsWaitingForWindow.insert(id)
        }
        if let win = backupWindow { restoreUncopiedDrafts(in: win) }
        pruneAllUnusedSessions()
    }

    private func isShowingDraft(_ id: SessionID) -> Bool {
        registeredWindows.contains { win in win.tabs.contains { win.existingSession(for: $0)?.id == id } }
    }

    /// 同一进程内优先把原会话交给仍在的窗口，或下一个注册的窗口。
    func restoreUncopiedDrafts(in win: WindowModel) {
        for id in draftsWaitingForWindow {
            guard let draft = sessions.detachedDraft(id), !isShowingDraft(id) else { continue }
            win.openBlockingDocument(draft.logicalPath, sessionID: id)
        }
        draftsWaitingForWindow.removeAll()
    }

    func activeWindowForIncomingURL() -> WindowModel? {
        let list = registeredWindows
        if let keyWin = list.first(where: { $0.windowScene?.activationState == .foregroundActive }) {
            return keyWin
        }
        return list.first
    }

    func applyAllWindowsInterfaceStyle() {
        let style = editorPreferences.theme.uiStyle
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if window.overrideUserInterfaceStyle != style {
                    window.overrideUserInterfaceStyle = style
                }
                var cursor = window.rootViewController
                while let vc = cursor {
                    if vc.overrideUserInterfaceStyle != style {
                        vc.overrideUserInterfaceStyle = style
                    }
                    cursor = vc.presentedViewController
                }
            }
        }
    }

    func handleMemoryWarning() {
        for win in registeredWindows { win.releaseThumbnails() }
        pagePictures.removeAll()
        pruneAllUnusedSessions()
    }

    func flushAllSessionsWithBackgroundTask() {
        sessions.backUpAll()
        for win in registeredWindows {
            win.saveTabs()
        }
        var bgTaskID: UIBackgroundTaskIdentifier = .invalid
        bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "MDMdESaveAll") {
            if bgTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(bgTaskID)
                bgTaskID = .invalid
            }
        }
        Task { @MainActor [weak self] in
            if let self {
                await self.sessions.flushAllSaves()
                await self.sessions.backups?.drain()
            }
            if bgTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(bgTaskID)
                bgTaskID = .invalid
            }
        }
    }

    /// 列表和索引刚换上：名字变了的先跟上，再看收藏、等着的备份、启动时留着的标签页。
    private func indexDidApply() {
        applyExternalNameChanges()
        if iCloudSync == nil, isICloudColdStartConnecting, !store.iCloudState.isLoading {
            _ = applyICloudFreezeSignal(freezeSignal(for: store.iCloudState))
        }
        if favoriteIndexRevision != store.indexRevision {
            favoriteIndexRevision = store.indexRevision
            favoriteIndexDidChange()
        }
        restoreWaitingBackups()
        askAboutDefaultFolderIfMissing()
        dropMissingRecords()
    }

    /// 回前台、下拉刷新：全部重新扫描，等全部扫完。各处各扫各的，哪一处先扫完就先换上，一处卡住不影响别处。
    func rescanAndCheckExternalModifications() async {
        await withTaskGroup(of: Void.self) { group in
            for part in store.indexParts { group.addTask { await self.rescanAndExpandNewFolders(part) } }
        }
    }

    /// 重新扫描这一份。在外面新建的根文件夹，展开它所在的那一节，看得到。
    private func rescanAndExpandNewFolders(_ part: IndexPart) async {
        let known = store.isIndexed(part) ? Set(store.workspaces.map(\.id)) : nil
        await store.rescan(part)
        if let known {
            for ws in store.workspaces where !known.contains(ws.id) && store.indexPart(of: ws.name) == part {
                setLocationSectionExpanded(ws.section, true)
            }
        }
        if part == .iCloud { sessions.retryRecoveredCloudSessions() }
    }

    func pruneAllUnusedSessions() {
        var activeIDs: Set<SessionID> = []
        var activeWindows: Set<UUID> = []
        for win in registeredWindows {
            activeWindows.insert(win.windowID)
            for tab in win.tabs {
                if let session = win.existingSession(for: tab) { activeIDs.insert(session.id) }
            }
        }
        // 关到一半时窗口又显示了它（不经借出直接绑定的也算），这次修剪作废。
        sessions.pruneUnused(keeping: activeIDs, activeWindowIDs: activeWindows) { [weak self] id in
            guard let self else { return false }
            return !registeredWindows.contains { win in win.tabs.contains { win.existingSession(for: $0)?.id == id } }
        }
        if iCloudFreeze.canReload && !hasFrozenICloudItems && !isReloadingFrozenICloud {
            if iCloudFreeze.liftFreezeIfEmpty(hasFrozenItems: false) {
                store.setICloudFrozen(false)
                sessions.clearICloudFreezeIfNoFrozenSessions()
                Task { @MainActor [weak self] in
                    await self?.store.rescan(.iCloud)
                    self?.applyLatestICloudMetadata()
                    self?.refreshFavoriteList()
                }
            }
        }
    }

    func isLocationSectionExpanded(_ section: WorkspaceSection) -> Bool {
        !collapsedSections.contains("loc:\(section.rawValue)")
    }

    func setLocationSectionExpanded(_ section: WorkspaceSection, _ isExpanded: Bool) {
        let key = "loc:\(section.rawValue)"
        if isExpanded { collapsedSections.remove(key) } else { collapsedSections.insert(key) }
    }

    func setExpanded(_ folder: String, _ isExpanded: Bool) {
        if isExpanded { expanded.insert(folder) } else { expanded.remove(folder) }
    }

    // MARK: - 个人收藏（R1：条目）

    /// 读出收藏条目（决定第六节第 8、17 条，第一节第 5、10 条）：没有、读得出、读不出分开。
    /// - 读得出：旧版留下的路径数组和文件夹类型表可以删了。
    /// - 读不出：原数据另存一份不删，能逐条认出的留着，标记为读不出（同步不把它当成本机的真实状态推上去）。
    /// - 没有：旧版的路径数组和文件夹类型表转成条目（按原先后补收藏时间，类型以索引为准），新数据写好并读回核对以后才删旧键。
    ///   旧版条目不知道属于哪个 Apple 账号，账号留空，启动时按此刻的账号整理（`reconcileFavoriteAccount`）。
    private static func loadFavoriteEntries(defaults: UserDefaults, store: WorkspaceStore) -> [FavoriteEntry] {
        let stored = defaults.data(forKey: favoriteEntriesKey)
        switch FavoriteEntryStorage.decode(stored) {
        case .entries(let entries):
            defaults.removeObject(forKey: legacyFavoritesKey)
            defaults.removeObject(forKey: legacyFavoriteFoldersKey)
            return entries
        case .unreadable(let recovered):
            if let stored { backUpUnreadable(stored, key: unreadableFavoriteEntriesKey, defaults: defaults) }
            defaults.set(true, forKey: localSyncDataUnreadableKey)
            return recovered
        case .absent:
            let legacyPaths = defaults.stringArray(forKey: legacyFavoritesKey)
            let legacyFolders = defaults.stringArray(forKey: legacyFavoriteFoldersKey)
            guard legacyPaths != nil || legacyFolders != nil else { return [] }
            let converted = FavoriteEntries.convertingLegacy(
                paths: (legacyPaths ?? []).map(store.migrateLegacyLogicalPath),
                folders: Set((legacyFolders ?? []).map(store.migrateLegacyLogicalPath)),
                roots: store.iCloudRootMappings(),
                now: Date().timeIntervalSince1970,
                indexedIsFolder: { path in store.isFolder(path) ? true : store.isFile(path) ? false : nil }
            )
            if let data = FavoriteEntryStorage.encode(converted) {
                defaults.set(data, forKey: favoriteEntriesKey)
                if FavoriteEntryStorage.decode(defaults.data(forKey: favoriteEntriesKey)) == .entries(converted) {
                    defaults.removeObject(forKey: legacyFavoritesKey)
                    defaults.removeObject(forKey: legacyFavoriteFoldersKey)
                }
            }
            return converted
        }
    }

    /// 读不出的本机数据另存一份（追加，不覆盖以前另存的）。
    private static func backUpUnreadable(_ data: Data, key: String, defaults: UserDefaults) {
        var backups = defaults.array(forKey: key) as? [Data] ?? []
        guard !backups.contains(data) else { return }
        backups.append(data)
        defaults.set(backups, forKey: key)
        defaults.removeObject(forKey: toldUnreadablePreferencesKey)
    }

    private func persistFavoriteEntries() {
        if let data = FavoriteEntryStorage.encode(favoriteEntries) {
            defaults.set(data, forKey: Self.favoriteEntriesKey)
        }
    }

    /// iCloud 收藏记在哪个 Apple 账号名下：此刻的账号；认不出时为 nil（不按账号区分）。
    private var favoriteAccount: Data? { preferencesSync?.currentAccountIdentity() }

    /// 关了「使用iCloud云盘」时 iCloud 收藏不显示（记录不动）。只看用户明确关掉的状态：没开过、不可用、连接中照常显示（灰着或连接中）。
    private var showsICloudFavorites: Bool {
        store.iCloudState != .disabledByUser
    }

    /// 由条目重算起始页上的列表：iCloud 条目按此刻的映射表换算，这台设备上已有、只是大小写不同的用本机的写法。
    private func refreshFavoriteList() {
        let items = FavoriteEntries.displayList(
            favoriteEntries,
            roots: store.iCloudRootMappings(),
            showsICloud: showsICloudFavorites,
            resolveExistingLocalPath: { [store] path in store.existingPathMatchingCaseInsensitively(path) }
        )
        var byPath: [String: FavoriteEntry] = [:]
        for item in items { byPath[item.path] = item.entry }
        if byPath != favoriteEntryByPath { favoriteEntryByPath = byPath }
        let paths = items.map(\.path)
        if paths != favorites { favorites = paths }
    }

    /// 文件索引换了：重算显示路径；看得到的收藏按索引记下是不是文件夹（变了就合并上去）。
    private func favoriteIndexDidChange() {
        refreshFavoriteList()
        let items = favorites.compactMap { path in favoriteEntryByPath[path].map { FavoriteListItem(path: path, entry: $0) } }
        let updated = FavoriteEntries.updatingFolderFlags(favoriteEntries, listed: items) { [store] path in
            store.isFolder(path) ? true : store.isFile(path) ? false : nil
        }
        if updated != favoriteEntries { favoriteEntries = updated }
    }

    /// 按此刻的 Apple 账号整理 iCloud 收藏（决定第六节第 3 条，`FavoriteEntries.reconcilingAccount`）：别的账号的去掉，
    /// 确知换了号时记不清账号的也去掉。只改本机，不往云端写；同步对象这时已经关掉同步、清了基线，或者合并时按账号过滤。
    private func reconcileFavoriteAccount(accountChanged: Bool) {
        let next = FavoriteEntries.reconcilingAccount(
            favoriteEntries, account: preferencesSync == nil ? nil : favoriteAccount, accountChanged: accountChanged
        )
        guard next != favoriteEntries else { return }
        isChangingFavoritesLocallyOnly = true
        defer { isChangingFavoritesLocallyOnly = false }
        favoriteEntries = next
    }

    func isFavoriteFolder(_ path: String) -> Bool {
        store.isFolder(path) || (!store.isFile(path) && favoriteEntryByPath[path]?.isFolder == true)
    }

    func isFavorite(_ path: String) -> Bool { favoriteEntryByPath[path] != nil }

    /// 收藏或取消收藏。新收藏、重新收藏排在最前面；专属 iCloud 容器里的存规范路径。
    func toggleFavorite(_ path: String) {
        if let entry = favoriteEntryByPath[path] {
            favoriteEntries = FavoriteEntries.removing(entry.location, from: favoriteEntries)
            return
        }
        let entry = FavoriteEntry(
            location: FavoriteLocation.forLogicalPath(path, roots: store.iCloudRootMappings()),
            isFolder: store.isFolder(path),
            addedAt: FavoriteEntries.nextAddedAt(now: Date().timeIntervalSince1970, entries: favoriteEntries),
            account: favoriteAccount
        )
        favoriteEntries = FavoriteEntries.adding(entry, to: favoriteEntries)
    }

    /// 在 App 里改名、移动：条目换到新位置，收藏时间和类型不变。iCloud 条目按规范身份比（决定第六节第 18 条），
    /// 云端记的大小写和磁盘的不同也对得上。iCloud 里改名换了键，合并时删旧键、写新键。
    private func rewriteFavorites(using mappings: [String: String]) {
        let result = FavoriteEntries.rewriting(
            favoriteEntries, mappings: mappings, roots: store.iCloudRootMappings(), account: favoriteAccount
        )
        if result != favoriteEntries { favoriteEntries = result }
    }

    /// 在 App 里删掉：这一项和下面的收藏去掉，iCloud 条目同样按规范身份比。
    private func removeFavorites(under prefix: String) {
        let remaining = FavoriteEntries.removing(under: [prefix], from: favoriteEntries, roots: store.iCloudRootMappings())
        if remaining != favoriteEntries { favoriteEntries = remaining }
    }

    func noteRecent(_ path: String) {
        recent.removeAll { $0 == path }
        recent.insert(path, at: 0)
        if recent.count > 12 { recent.removeLast() }
    }

    /// 统一文件变化通道的共享层订阅：只对应用内操作改写或移除收藏、最近与展开状态；外部删除不删收藏（R1）。
    private func applySharedFileChanges(_ batch: FileChangeBatch) {
        let rewrites = batch.internalRewrites
        let spellingRenames = batch.caseOrNFCRenames
        if !rewrites.isEmpty || !spellingRenames.isEmpty {
            let combined = spellingRenames.merging(rewrites) { _, internalNew in internalNew }
            func rewrite(_ path: String) -> String { WorkspacePathMigration.rewritten(path, using: combined) ?? path }
            func rewriteList(_ paths: [String]) -> [String] {
                var seen: Set<String> = []
                return paths.map(rewrite).filter { seen.insert($0).inserted }
            }
            if !rewrites.isEmpty {
                rewriteFavorites(using: rewrites)
            }
            let nextRecent = rewriteList(recent)
            // Swift字符串相等会忽略NFC/NFD写法。重写时保留磁盘实际字节。
            recent = nextRecent
            expanded = Set(expanded.map(rewrite))
        }
        var hadInternalDelete = false
        for event in batch.changes where event.kind == .deleted && event.operationID != nil && rewrites[event.path] == nil {
            hadInternalDelete = true
            let matches: (String) -> Bool = { WorkspacePathMigration.matches($0, prefix: event.path) }
            removeFavorites(under: event.path)
            let nextRecent = recent.filter { !matches($0) }
            if nextRecent != recent { recent = nextRecent }
            let nextExpanded = Set(expanded.filter { !matches($0) })
            if nextExpanded != expanded { expanded = nextExpanded }
        }
        if hadInternalDelete {
            pruneAllUnusedSessions()
        }
    }

    /// 外部文件夹移除了、换了名字：列表和索引换上的同一刻，会话、标签页、收藏一起跟着改，中间没有两边对不上的时候。
    /// 名字都没变也再核对一次停在核对里的页：它所在的文件夹可能刚接回来。
    private func applyExternalNameChanges() {
        let changes = store.consumeExternalNameChanges()
        for name in changes.removed { publishInternalDelete(name) }
        let mappings = Dictionary(changes.renamed.map { ($0.old, $0.new) }, uniquingKeysWith: { first, _ in first })
        renameWaitingBackups(using: mappings)
        sessions.migrateActiveSessions(using: mappings)
        publishInternalRewrites(mappings)
        store.persistFollowedExternalNames()
        sessions.retryRemovalChecks()
    }

    func publishInternalRewrites(_ mappings: [String: String]) {
        guard !mappings.isEmpty else { return }
        let opID = UUID()
        // 映射已经完整描述迁移。把来源再广播成删除会误删大小写等价的云端收藏和重编号后的新条目。
        fileChanges.publish(FileChangeBatch(internalRewrites: mappings, operationID: opID))
    }

    func publishInternalDelete(_ prefix: String) {
        let opID = UUID()
        fileChanges.publish(FileChangeBatch(
            changes: [FileChange(path: prefix, kind: .deleted, isDirectory: true, operationID: opID)],
            operationID: opID
        ))
    }

    private func persistPreferences() {
        let box = EditorPreferencesCodable(from: editorPreferences)
        if let data = try? JSONEncoder().encode(box) {
            defaults.set(data, forKey: Self.editorPrefsKey)
        }
    }
}

private struct EditorPreferencesCodable: Codable {
    var showsLineNumbers: Bool
    var lineHeightMultiple: Double
    var fontSizeOffset: Double
    var maxLineWidth: Double
    var usesOLEDBlack: Bool
    var theme: AppTheme

    init(from prefs: EditorPreferences) {
        self.showsLineNumbers = prefs.showsLineNumbers
        self.lineHeightMultiple = prefs.lineHeightMultiple
        self.fontSizeOffset = prefs.fontSizeOffset
        self.maxLineWidth = prefs.maxLineWidth
        self.usesOLEDBlack = prefs.usesOLEDBlack
        self.theme = prefs.theme
    }

    func toPreferences() -> EditorPreferences {
        EditorPreferences(
            showsLineNumbers: showsLineNumbers,
            lineHeightMultiple: lineHeightMultiple,
            fontSizeOffset: fontSizeOffset,
            maxLineWidth: maxLineWidth,
            usesOLEDBlack: usesOLEDBlack,
            theme: theme
        )
    }
}
