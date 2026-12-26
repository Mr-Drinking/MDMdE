// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 正式编辑器主控制器（ADR-001 / ADR-012）：
// 只做三件事：
//   1. 装配并管理各独立模块的生命周期（install / teardown）；
//   2. 将 UITextViewDelegate / NSTextContentStorageDelegate / NSTextStorageDelegate 事件薄转发给对应模块；
//   3. 管理宽屏正文行宽上限、顶部/底部悬浮玻璃栏穿透留白、键盘底边距与 TextKit 2 精准跳转。
// 控制器本身由 DocumentSession 保活：切换标签页时不销毁重建，光标、滚动位置与撤销栈自然保留。

import MarkdownCore
import UIKit

final class EditorViewController: UIViewController,
    UITextViewDelegate,
    NSTextContentStorageDelegate,
    NSTextStorageDelegate
{
    let textView = EditorTextView(usingTextLayoutManager: true)

    private var preferences: EditorPreferences
    /// 正文那一栏是照多宽的行号栏摆的，不显示行号时是 0。
    private var gutterWidth: CGFloat = 0

    // 独立模块（依赖通过 init 显式注入，模块间直接调方法）
    private var structureModule: DocumentStructureModule!
    private var stylingModule: StylingModule!
    private var lineNumberModule: LineNumberModule!
    private var listModule: ListEditingModule!
    private var linkCompletionModule: LinkCompletionModule!
    private var formatBarModule: FormatBarModule!
    private var clipboardModule: ClipboardModule!
    private var linkActionModule: LinkActionModule!
    private var writingToolsModule: WritingToolsModule!
    private var findModule: FindModule!
    private var scrollAnchorModule: ScrollAnchorModule!
    private var hitTestingModule: HitTestingModule!
    private var caretModule: CaretModule!
    private var modules: [EditorModule] = []

    /// 避免重载文档文本时把初始化写入当成用户编辑。
    private var isProgrammaticReload = false
    /// 会话发起的局部替换（尾空行归一化、整篇换文字、另一窗口同步）：照常更新结构索引，但不回报为用户编辑。
    private var isApplyingSessionEdit = false
    private var isTornDown = false
    /// 文本存储有改动、还没走过 handleTextDidChange（规则 15：写作工具、拖放等不一定发 textViewDidChange）。
    private var changeNeedsHandling = false
    /// 排着的那次变化要不要通知会话（会话自己同步过来的不通知）。
    private var pendingChangeNotifiesSession = true
    /// 避免大纲跳转或状态恢复的编程滚动误触 Safari 收起逻辑。
    private var isProgrammaticScroll = false
    /// 若文档在零宽离屏状态载入（例如十万字长文还在加载页），首次获得真实宽度时同步 TextKit 2 布局。
    private var needsLayoutSyncAfterLoad = false
    /// 不在屏幕上的（刚载入、切到了别的标签页），等排好、上屏以后要停到哪里。这中间系统自己会挪滚动位置，正文也可能在别处改过，都不看滚动位置，只认它。
    private enum PendingPlace {
        /// 跳到第几行（从搜索结果打开）。
        case jump(Int)
        /// 上次停在第几行。
        case line(Double)
        /// 旧版只存了离文首多少点。
        case points(CGFloat)
    }
    private var pendingPlace: PendingPlace?
    /// 换宽前的那一行，一滚动、一改字、一跳转就作废，作废了就现读：停在文末的换宽以后会被底边截住，再换回来还要回到这一行。
    private var keptTopLine: Double?
    private var lastLayoutWidth: CGFloat = 0
    /// 留白或偏好变化后，延后到 viewDidLayoutSubviews 补刷一次行号位置（视图宽度未变时也能更新）。
    private var needsLineNumberRefreshAfterLayout = false
    private var lastForegroundInterfaceStyle: UIUserInterfaceStyle = .unspecified

    /// 编辑器换了容器以后，键盘通知可能只报格式条。按当前布局计算停靠键盘（含格式条、查找栏）实际盖住编辑器的部分。
    /// 问窗口的根视图，不问自己的 `keyboardLayoutGuide`：页面外面套着裁剪框，指南到里面就错开了，读出来一直是没盖住（docs/pitfalls/keyboard.md）。
    private var keyboardOverlapHeight: CGFloat {
        guard let root = view.window?.rootViewController?.view else { return 0 }
        return view.bounds.intersection(view.convert(root.keyboardLayoutGuide.layoutFrame, from: root)).height
    }
    /// 钉在键盘上沿的隐藏零尺寸视图：键盘、格式条或查找栏单独变高时也触发 viewDidLayoutSubviews，重算正文底部留白。
    private let keyboardGuideTracker = UIView()
    private var keyboardGuideConstraint: NSLayoutConstraint?
    /// 顶部与底部悬浮玻璃栏的额外留白（文字可流畅滚动到两道玻璃下方）。
    private var chromeTopInset: CGFloat = 0
    private var chromeBottomInset: CGFloat = 0
    /// 滚动条可移动区域的上下边距（上下控制栏收起后随之拉长）。
    private var scrollIndicatorTopInset: CGFloat = 0
    private var scrollIndicatorBottomInset: CGFloat = 0
    /// 横屏刘海、iPad 浮动边栏占掉的左右宽度。编辑器铺满整个宽度（顶栏后面的系统边缘虚化才不会在两侧断掉，作者指出），
    /// 文字和行号往里缩这么多。
    private var safeLeadingInset: CGFloat = 0
    private var safeTrailingInset: CGFloat = 0

    // 直接回调给 DocumentSession（不经通知中心）
    var onUserTextEdit: (() -> Void)?
    /// 打开链接：第二个参数指定在不在新标签页打开，nil 按设置
    var onOpenLink: ((String, Bool?) -> Void)?
    var onShowToast: ((String) -> Void)?
    /// 把粘贴或拖入的原件挪进附件文件夹（参数：临时目录里的原件、原文件名、种类）
    var onSaveAttachment: ((URL, String?, AttachmentMarkup.Kind) async -> SavedAttachment?)?
    /// 粘贴或拖入图片的保存格式（全局设置，默认原图）
    var imagePasteFormat: (() -> ImagePasteFormat)?
    /// 写链接写到这里时，该列出哪些文件、标题
    var linkCompletionItems: ((LinkCompletion.Place) -> LinkCompletionItems)?
    var onTopLineChanged: ((Double) -> Void)?
    /// 键盘、格式条盖住正文多高，变了报一次。并排时预览的文末和滚动条照着让
    private(set) var coveredHeight: CGFloat = 0
    var onCoveredHeightChanged: ((CGFloat) -> Void)?
    /// 一下滚出了排过版的那一片（拖滚动条），行号等排好再报
    private var reportsTopLineAfterLayout = false
    /// 用户在编辑区里动了（开始拖动、移动插入点）：并排时从这时起由编辑区带预览滚（ScrollSyncLogic）
    var onUserInteraction: (() -> Void)?
    /// 滚动状态报给顶栏收起逻辑（ScrollChromeState，Chrome 式跟手收起）
    var onScrollChromeUpdate: ((ScrollChromeSample) -> Void)?
    /// ⌘W：交给本窗口的 WindowModel 关标签页（由文稿页在接上编辑器时设置）。
    var onPerformClose: (() -> Void)? {
        didSet { textView.onPerformClose = onPerformClose }
    }

    private var contentStorage: NSTextContentStorage? {
        textView.textLayoutManager?.textContentManager as? NSTextContentStorage
    }

    init(preferences: EditorPreferences) {
        self.preferences = preferences
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("不从 nib 加载")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.overrideUserInterfaceStyle = preferences.theme.uiStyle
        textView.overrideUserInterfaceStyle = preferences.theme.uiStyle
        configureTextView()
        assembleModules()
        layoutViews()
        observeTraitsAndActivation()
        lastForegroundInterfaceStyle = traitCollection.userInterfaceStyle
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        // 钉到这个窗口的键盘上沿。从窗口摘下来时约束跟着没了，每次上屏重新钉
        guard let guide = view.window?.rootViewController?.view.keyboardLayoutGuide else { return }
        // 键盘收起或浮起时不把底部安全区计入遮挡，安全区已算在底栏留白里
        guide.usesBottomSafeArea = false
        keyboardGuideConstraint?.isActive = false
        keyboardGuideConstraint = keyboardGuideTracker.topAnchor.constraint(equalTo: guide.topAnchor)
        keyboardGuideConstraint?.isActive = true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateContainerBackground()
        stylingModule.updateBackgroundColor()
        lineNumberModule.updateGutterAppearance()
        let style = traitCollection.userInterfaceStyle
        if style != lastForegroundInterfaceStyle {
            lastForegroundInterfaceStyle = style
            structureModule.restyleVisibleViewport()
            textView.setNeedsDisplay()
            lineNumberModule.refreshFromCurrentViewport()
        }
        if !needsLayoutSyncAfterLoad { goToPendingPlace() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if !needsLayoutSyncAfterLoad, pendingPlace == nil, let place { pendingPlace = .line(place) }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        if view.bounds.size != textView.bounds.size { updateReadingInsets() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateReadingInsets()

        let currentWidth = textView.bounds.width
        guard currentWidth > 1 else { return }

        if needsLayoutSyncAfterLoad {
            // 高度也有了才能恢复位置
            guard textView.bounds.height > 0 else { return }
            needsLayoutSyncAfterLoad = false
            needsLineNumberRefreshAfterLayout = false
            lastLayoutWidth = currentWidth
            performRealWidthLayoutSync()
            return
        }
        if currentWidth != lastLayoutWidth || needsLineNumberRefreshAfterLayout {
            needsLineNumberRefreshAfterLayout = false
            lastLayoutWidth = currentWidth
            lineNumberModule.refreshFromCurrentViewport()
        }
    }

    /// 正文那一栏换宽（转屏、拉窗口、开关边栏和并排）一口气做完：先滚到顶，宽度和左右边距一起换，当场排好，不带动画，再跳回原来那一行。
    ///
    /// 分两步换、中间没排版的话，TextKit 会把某一段答成 y = 0，以后也一直这么答：正好是顶端那一段时，`UITextView` 照着滚就回到了文首；
    /// 是文末那几段时，它们从头排起，内容高度塌掉。带着动画的话，它要等动画完了才把位置找回来，滚动位置还一路滑过去，转屏时正文是空白的
    /// （docs/pitfalls/editor-layout.md）。
    private func changeColumn(_ change: () -> Void) {
        // 刚载入、第一次拿到真实宽度：没有要守的位置，排好以后由 performRealWidthLayoutSync 恢复
        let line = needsLayoutSyncAfterLoad ? nil : place
        scrollingProgrammatically {
            UIView.performWithoutAnimation {
                // 文本视图自己也记着顶端那一段，换宽以后从文首附近一屏一屏排过去找它，停得越深找得越久，开关并排的动画就卡了。
                // 滚到顶，它就没什么可找的。滚过去要先排一次再换：文末还留在视口里就换的话，内容高度会塌掉
                let top = -textView.adjustedContentInset.top
                if line != nil, textView.contentOffset.y != top {
                    textView.setContentOffset(CGPoint(x: 0, y: top), animated: false)
                    textView.layoutIfNeeded()
                }
                change()
                textView.layoutIfNeeded()
                guard let line else { return }
                syncScroll(toTopLine: line)
                if repairCollapsedLayoutIfNeeded() { syncScroll(toTopLine: line) }
            }
        }
        keptTopLine = line
    }

    /// 字号、行号这些变了，整篇都要重排：停的位置和换宽一样守。不在屏幕上的先不排，回来再去记着的那一行。
    /// 正文那一栏按字宽取整，字号变了跟着变，一趟排完。
    private func relayoutEverything(_ change: () -> Void) {
        guard view.window != nil else { return change() }
        changeColumn {
            change()
            if let column = readingColumn() { textView.textContainerInset = column.insets }
        }
    }

    /// 边排边挪，中间停过哪些地方不往外报，停稳了报一次，并排时预览跟过去。
    private func scrollThenReport(_ scroll: () -> Void) {
        let start = textView.contentOffset
        scrollingProgrammatically(scroll)
        if textView.contentOffset != start { scrollViewDidScroll(textView) }
    }

    /// 这里面的滚动是程序做的，不当成用户滚的：不回报位置，不收起顶栏。可以套着用。
    private func scrollingProgrammatically(_ scroll: () -> Void) {
        let outer = isProgrammaticScroll
        isProgrammaticScroll = true
        scroll()
        isProgrammaticScroll = outer
    }

    /// iOS 27.2 TextKit 2 的已知问题（docs/pitfalls/editor-layout.md）：容器宽度变化时，某些先后顺序会把末段坐标缓存成 0，
    /// 内容高度只剩末段那么高，正文滚不动。换宽一口气做完以后没再见过，留着兜底：排好以后查一次，卡死了让整篇重新排版，返回重排了没有。
    /// 只让末段或视口重新排版救不回来，整篇失效才行（EditorInteractionTests 的边栏用例）。
    @discardableResult
    private func repairCollapsedLayoutIfNeeded() -> Bool {
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager
        else { return false }
        textView.layoutIfNeeded()
        let documentRange = contentManager.documentRange
        guard let lastLocation = contentManager.location(documentRange.endLocation, offsetBy: -1),
              let lastFragment = layoutManager.textLayoutFragment(for: lastLocation),
              lastFragment.rangeInElement.location.compare(documentRange.location) == .orderedDescending,
              lastFragment.layoutFragmentFrame.minY < 1
        else { return false }
        layoutManager.invalidateLayout(for: layoutManager.documentRange)
        textView.setNeedsLayout()
        textView.layoutIfNeeded()
        return true
    }

    // MARK: - 视图配置与模块装配

    private func configureTextView() {
        textView.delegate = self
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.spellCheckingType = .yes
        textView.autocorrectionType = .default
        // Markdown 源码不自动替换成弯引号和长破折号，也不自动插删空格（同 Runestone / iA Writer）
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.writingToolsBehavior = .complete
        // iOS 27.1+ 默认 layoutMargins 为 0（docs/pitfalls/layout-and-sizing.md）
        textView.preservesSuperviewLayoutMargins = false
        // 全屏穿透滚动：顶部与底部悬浮玻璃栏（含安全区）由 chromeTopInset / chromeBottomInset 精确控制，顶部启用原生柔和边缘虚化
        textView.contentInsetAdjustmentBehavior = .never
        // 滚动条的边距也自己给（applyScrollIndicatorInsets）。不关的话系统会补上安全区，横屏时滚动条贴不到屏幕边
        textView.automaticallyAdjustsScrollIndicatorInsets = false
        textView.topEdgeEffect.style = .soft

        contentStorage?.delegate = self
        assert(textView.textStorage.delegate == nil, "文本存储已有代理，避免静默覆盖")
        textView.textStorage.delegate = self
        textView.onToggleBoldface = { [weak self] in self?.toggleBoldfaceFromKeyboard() }
        textView.onToggleItalics = { [weak self] in self?.toggleItalicsFromKeyboard() }
        textView.onViewportLayout = { [weak self] in self?.viewportDidLayout() }
    }

    private func assembleModules() {
        structureModule = DocumentStructureModule(textView: textView)
        stylingModule = StylingModule(textView: textView, structure: structureModule, preferences: preferences)
        lineNumberModule = LineNumberModule(textView: textView, structure: structureModule, preferences: preferences)
        listModule = ListEditingModule(textView: textView, structure: structureModule) { [weak self] in self?.didEditForUser() }
        linkCompletionModule = LinkCompletionModule(
            textView: textView, structure: structureModule, items: { [weak self] in self?.linkCompletionItems?($0) ?? .ready([]) },
            surroundings: { [weak self] in self?.completionSurroundings },
            onDidProgrammaticEdit: { [weak self] in self?.handleTextDidChange() }
        )
        formatBarModule = FormatBarModule(
            textView: textView,
            structure: structureModule,
            preferences: preferences,
            onDidProgrammaticEdit: { [weak self] in self?.didEditForUser() }
        )
        clipboardModule = ClipboardModule(
            textView: textView,
            preferences: preferences,
            onDidProgrammaticEdit: { [weak self] in self?.didEditForUser() },
            onShowToast: { [weak self] msg in self?.onShowToast?(msg) },
            onSaveAttachment: { [weak self] url, name, kind in await self?.onSaveAttachment?(url, name, kind) },
            imagePasteFormat: { [weak self] in self?.imagePasteFormat?() ?? .original }
        )
        linkActionModule = LinkActionModule(
            structure: structureModule,
            onOpenLink: { [weak self] url, inNewTab in self?.onOpenLink?(url, inNewTab) }
        )
        writingToolsModule = WritingToolsModule(textView: textView, structure: structureModule)
        findModule = FindModule(
            textView: textView,
            scroll: { [weak self] in self?.scrollThenReport($0) },
            bringIntoLayout: { [weak self] in self?.bringIntoLayout(utf16Offset: $0) }
        )
        scrollAnchorModule = ScrollAnchorModule(textView: textView) { [weak self] in self?.isProgrammaticScroll == true }
        hitTestingModule = HitTestingModule(textView: textView) { [weak self] in self?.scrollAnchorModule.drawn ?? [] }
        caretModule = CaretModule(
            textView: textView,
            drawn: { [weak self] in self?.scrollAnchorModule.drawn ?? [] },
            place: { [weak self] in
                guard let self else { return }
                align(utf16Offset: $0, headroom: $1 - textView.adjustedContentInset.top)
            },
            bringIntoLayout: { [weak self] in self?.bringIntoLayout(utf16Offset: $0) },
            scroll: { [weak self] in self?.scrollThenReport($0) }
        )

        modules = [
            structureModule,
            stylingModule,
            lineNumberModule,
            listModule,
            linkCompletionModule,
            formatBarModule,
            clipboardModule,
            linkActionModule,
            writingToolsModule,
            findModule,
            scrollAnchorModule,
            hitTestingModule,
            caretModule,
        ]
        for module in modules {
            module.install()
        }
        updateContainerBackground()
    }

    /// 缩进、格式栏、粘贴改完了字。光标前面碰巧是 `/` 的，不是人打的，写链接时的候选不出来，开着的也收起。
    private func didEditForUser() {
        handleTextDidChange()
        linkCompletionModule.close()
    }

    /// 写链接时的候选能摆在哪：窗口的安全区以内，键盘和格式条上面。
    private var completionSurroundings: LinkCompletionModule.Surroundings? {
        guard let window = view.window else { return nil }
        let own = view.convert(view.bounds, to: nil), covered = keyboardOverlapHeight
        var area = window.bounds.inset(by: window.safeAreaInsets).insetBy(dx: 16, dy: 0)
        // 系统的弹出框自己也躲键盘，要离开 16 点：留得少了会被它往上挪，压住正在写的那一行（iOS 27.3 模拟器）
        area.size.height = (covered > 0 ? min(own.maxY, window.bounds.maxY) - covered - 16 : area.maxY) - area.minY
        return .init(area: area, chromeBottom: own.minY + textView.adjustedContentInset.top)
    }

    private func layoutViews() {
        // 文本视图铺满整个视图，安全区、行号栏都留在文字的左右边距里。
        // 文本视图不挂约束，大小只由 `updateReadingInsets` 换：属性动画里约束算得晚一步，会把刚换好的宽度又改回去，来回抢着换，正文一路往上漂
        view.addSubview(textView)

        keyboardGuideTracker.translatesAutoresizingMaskIntoConstraints = false
        keyboardGuideTracker.isHidden = true
        keyboardGuideTracker.isUserInteractionEnabled = false
        view.addSubview(keyboardGuideTracker)

        NSLayoutConstraint.activate([
            keyboardGuideTracker.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardGuideTracker.widthAnchor.constraint(equalToConstant: 0),
            keyboardGuideTracker.heightAnchor.constraint(equalToConstant: 0),
        ])
    }

    private func observeTraitsAndActivation() {
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: EditorViewController, _) in
            self.updateContainerBackground()
            self.stylingModule.updateBackgroundColor()
            self.lineNumberModule.updateGutterAppearance()
            // 后台系统切换浅/深快照时绝不重套整个文档，防止 TextKit 2 渲染面锁死
            guard UIApplication.shared.applicationState != .background else { return }
            self.lastForegroundInterfaceStyle = self.traitCollection.userInterfaceStyle
            self.structureModule.restyleVisibleViewport()
            self.textView.setNeedsDisplay()
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: EditorViewController, _) in
            self.relayoutEverything { self.stylingModule.contentSizeCategoryDidChange() }
            self.lineNumberModule.refreshFromCurrentViewport()
            self.view.setNeedsLayout()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidBecomeActive(_:)),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc private func handleAppDidBecomeActive(_ note: Notification) {
        updateContainerBackground()
        stylingModule.updateBackgroundColor()
        lineNumberModule.updateGutterAppearance()
        let style = traitCollection.userInterfaceStyle
        if style != lastForegroundInterfaceStyle {
            lastForegroundInterfaceStyle = style
            structureModule.restyleVisibleViewport()
        }
        textView.setNeedsDisplay()
        lineNumberModule.refreshFromCurrentViewport()
    }

    private func updateContainerBackground() {
        view.backgroundColor = EditorPreferences.editorBackgroundColor(usesOLEDBlack: preferences.usesOLEDBlack)
    }

    /// 文首在顶栏下面另外空多少。预览的见 `DocumentTabView.previewSurface`，两边的第一行一样高。
    private static let spaceAboveText: CGFloat = 14

    /// 正文那一栏的左右边距，和行号栏摆在哪。横着放在哪由 `MarkdownCore.ReadingColumn` 算。还没拿到宽度时为 nil。
    private func readingColumn() -> (insets: UIEdgeInsets, gutter: CGRect, isGutterAtEdge: Bool)? {
        let visibleWidth = view.bounds.width - safeLeadingInset - safeTrailingInset
        // 行号字号跟着正文字号走，每次现问
        gutterWidth = lineNumberModule.preferredWidth
        guard visibleWidth > gutterWidth else { return nil }
        // 字离屏幕边至少 16 点，系统的标准边距；容器自己还让出 padding
        let gap: CGFloat = 8, padding = Double(textView.textContainer.lineFragmentPadding)
        let column = ReadingColumn(
            width: Double(visibleWidth), maxWidth: preferences.maxTextWidth + 2 * padding, margin: gutterWidth > 0 ? Double(gap) : 16 - padding,
            gutter: gutterWidth > 0 ? Double(gutterWidth + gap) : 0, padding: padding,
            characterWidth: Double(stylingModule.characterWidth), punctuationExcess: Double(stylingModule.punctuationExcess),
            scale: Double(max(1, traitCollection.displayScale))
        )
        // 文末到底边留的空。键盘、格式条盖住的那一截算在 contentInset 里（`updateBottomInset`），这里只要剩下的
        let covered = keyboardOverlapHeight, left = safeLeadingInset + column.leading
        let insets = UIEdgeInsets(
            top: Self.spaceAboveText, left: left, bottom: ReadingColumn.spaceAfterEnd(chrome: chromeBottomInset, covered: covered) - covered,
            right: safeTrailingInset + column.trailing
        )
        let gutter = CGRect(x: column.isGutterAtEdge ? safeLeadingInset : left - gap - gutterWidth, y: 0, width: gutterWidth, height: 0)
        return (insets, gutter, column.isGutterAtEdge)
    }

    /// 宽屏行宽上限 + 顶部/底部悬浮玻璃栏穿透留白。文本视图铺满整个视图，它的宽度也在这里换。
    private func updateReadingInsets() {
        guard let column = readingColumn() else { return }
        let covered = keyboardOverlapHeight, oldInset = textView.textContainerInset
        // 只差 1 点也算换宽：动画的最后一步常常就差这么多
        if textView.bounds.width != view.bounds.width || oldInset.left != column.insets.left || oldInset.right != column.insets.right {
            changeColumn {
                updateTopInset()
                textView.contentInset.bottom = covered
                textView.textContainerInset = column.insets
                textView.frame = view.bounds
            }
        } else {
            if textView.bounds.height != view.bounds.height { textView.frame = view.bounds }
            updateTopInset()
            updateBottomInset(covered: covered, containerInset: column.insets)
        }
        // 行号跟着正文一步到位，不随外面的动画慢慢挪
        UIView.performWithoutAnimation {
            lineNumberModule.place(x: column.gutter.minX, width: column.gutter.width, isAtEdge: column.isGutterAtEdge)
        }

        applyScrollIndicatorInsets()
        findModule.viewportChanged(keyboardOverlap: covered)
        linkCompletionModule.layoutDidChange()
        if coveredHeight != covered {
            coveredHeight = covered
            onCoveredHeightChanged?(covered)
        }
    }

    /// 顶部悬浮地址栏留白通过 contentInset.top 实现，确保第 1 行起于玻璃栏下方，滚动时平滑穿透到玻璃栏后方。
    /// 要在改动 textContainerInset 之前调：改左右边距会令 TextKit 2 布局失效，没排好之前不能 setContentOffset。
    private func updateTopInset() {
        let oldTopInset = textView.contentInset.top
        guard abs(oldTopInset - chromeTopInset) > 0.5 else { return }
        let offset = textView.contentOffset.y
        // 停在最顶的跟着让位，滚到中间的不动。正在打字时也不动，只在光标那一行要被盖住时让出来：
        // 横幅出来时整篇往下推的话，正在写的那一行就到键盘后面去了。
        // 光标在第一行就贴住最顶：行比光标高，按光标算会差几点，打着字从横屏转回竖屏，正文比原来高出一截
        let target = if let caret = visibleCaret(topInset: oldTopInset) {
            caret.minY < textView.textContainerInset.top + caret.height / 2 ? -chromeTopInset : min(offset, caret.minY - 12 - chromeTopInset)
        } else {
            offset <= -oldTopInset + 4 ? -chromeTopInset : offset
        }
        textView.contentInset.top = chromeTopInset
        let y = max(target, -chromeTopInset)
        if y != offset {
            scrollingProgrammatically { textView.setContentOffset(CGPoint(x: 0, y: y), animated: false) }
        }
    }

    /// 键盘、格式条盖住的高度放进 `contentInset`：系统只认它，出键盘、打字时才知道光标被盖住了，自己让出来（docs/pitfalls/keyboard.md）。
    /// 正文边距跟着一增一减，两样加起来是文末到底边的空。先加后减：先减的话，停在文末附近的会被截住，正文跳一下。
    private func updateBottomInset(covered: CGFloat, containerInset: UIEdgeInsets) {
        let isGrowing = covered > textView.contentInset.bottom
        if isGrowing {
            textView.contentInset.bottom = covered
            // 停在最底时，文本视图一直记着「在最底」，内容高度一变就钉到新的最底，整页被推上去。照新的留白让它重新记一次
            let offset = textView.contentOffset
            textView.contentOffset = offset
        }
        if textView.textContainerInset != containerInset { textView.textContainerInset = containerInset }
        if covered < textView.contentInset.bottom { textView.contentInset.bottom = covered }
        if isGrowing, covered < SoftwareKeyboard.minimumCoveredHeight { caretModule.formatBarDidCover() }
    }

    /// 正在打字、看得见的光标。换宽的那一轮不算，换完按顶端那一行对。
    private func visibleCaret(topInset: CGFloat) -> CGRect? {
        guard textView.isFirstResponder, view.bounds.width == lastLayoutWidth,
              let end = textView.selectedTextRange?.end else { return nil }
        let caret = textView.caretRect(for: end), top = textView.contentOffset.y
        let isVisible = caret.maxY > top + topInset && caret.minY < top + textView.bounds.height - keyboardOverlapHeight
        return isVisible ? caret : nil
    }

    private func applyScrollIndicatorInsets() {
        let top = max(0, scrollIndicatorTopInset)
        let bottom = max(scrollIndicatorBottomInset, keyboardOverlapHeight)
        // 右边不让安全区：横屏时滚动条贴着屏幕边，和 Safari、预览一样，只有正文避开刘海
        if abs(textView.verticalScrollIndicatorInsets.top - top) > 0.5
            || abs(textView.verticalScrollIndicatorInsets.bottom - bottom) > 0.5
        {
            textView.verticalScrollIndicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
        }
    }

    /// 行号栏的宽窄变了，正文那一栏要重摆。
    private func checkGutterWidth() {
        if lineNumberModule.preferredWidth != gutterWidth { view.setNeedsLayout() }
    }

    /// 载入以后第一次拿到真实宽度，已经排好：停到该停的地方。
    /// 不要在这里再整篇 `invalidateLayout`：TextKit 会把一部分高度记错，往上滚到没排过的段落时正文跳一下（docs/pitfalls/editor-layout.md）。
    private func performRealWidthLayoutSync() {
        // 恢复位置前先修正内容高度，否则会把长文的滚动距离限制到 0。
        repairCollapsedLayoutIfNeeded()
        let minY = -textView.adjustedContentInset.top
        if pendingPlace != nil {
            goToPendingPlace()
        } else if textView.contentOffset.y > minY + 1 && abs(textView.contentOffset.y) < 2 {
            // 首次进入文档时对齐到顶部悬浮地址栏下方，确保第 1 行不被遮挡且可立即下滑
            isProgrammaticScroll = true
            textView.setContentOffset(CGPoint(x: 0, y: minY), animated: false)
            isProgrammaticScroll = false
        }
        lineNumberModule.refreshFromCurrentViewport()
    }

    private func goToPendingPlace() {
        let pending = pendingPlace
        pendingPlace = nil
        switch pending {
        case .jump(let line): scrollToZeroBasedLine(line)
        case .line(let line): syncScroll(toTopLine: line)
        case .points(let distance): applyRestoredScrollY(distance)
        case nil: break
        }
    }

    private func applyRestoredScrollY(_ distanceFromTop: CGFloat) {
        let minY = -textView.adjustedContentInset.top
        let maxY = max(minY, textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom)
        let targetY = minY + max(0, distanceFromTop)
        isProgrammaticScroll = true
        textView.setContentOffset(CGPoint(x: 0, y: min(max(targetY, minY), maxY)), animated: false)
        isProgrammaticScroll = false
        lineNumberModule.refreshFromCurrentViewport()
    }

    // MARK: - 对外接口（供 DocumentSession 与 SwiftUI 桥接调用）

    var currentText: String {
        textView.text ?? ""
    }

    var currentSelection: NSRange {
        textView.primarySelectedRange
    }

    /// 相对文稿顶部的已滚动距离（0 表示停在顶部悬浮栏正下方，不随刘海/灵动岛高度变化）。还没排过版时是旧版留下、等着恢复的那个。
    var currentScrollDistanceFromTop: CGFloat {
        guard needsLayoutSyncAfterLoad else { return max(0, textView.contentOffset.y + textView.adjustedContentInset.top) }
        return if case .points(let distance) = pendingPlace { distance } else { 0 }
    }

    /// 停在第几行（0 基，带小数）：存位置、预览从哪儿开始都问它。不在屏幕上时是等着去的那一行，那时只有旧版留下的点数就答不出来。
    var place: Double? {
        switch pendingPlace {
        case .jump(let line): Double(line)
        case .line(let line): line
        case .points: nil
        case nil: needsLayoutSyncAfterLoad ? 0 : keptTopLine ?? currentTopLine
        }
    }

    /// 记住此刻顶端那一行，接下来换留白、换宽都守着它，一滚动就作废。只在留白和宽度要分两步变之前调：
    /// 光是留白变了正文不动，顶端就成了另一行，接着换宽守的就错了。
    func holdTopLine() {
        guard view.window != nil, !needsLayoutSyncAfterLoad, pendingPlace == nil, keptTopLine == nil else { return }
        keptTopLine = currentTopLine
    }

    /// 更新悬浮顶部/底部玻璃栏对应的滚动留白与滚动条可移动区域。
    func updateChromeInsets(
        top: CGFloat,
        bottom: CGFloat,
        indicatorTop: CGFloat? = nil,
        indicatorBottom: CGFloat? = nil,
        leading: CGFloat = 0,
        trailing: CGFloat = 0
    ) {
        let targetIndTop = indicatorTop ?? top
        let targetIndBottom = indicatorBottom ?? bottom
        let sidesChanged = abs(safeLeadingInset - leading) > 0.5 || abs(safeTrailingInset - trailing) > 0.5
        let chromeChanged = abs(chromeTopInset - top) > 0.5 || abs(chromeBottomInset - bottom) > 0.5
        let indicatorChanged = abs(scrollIndicatorTopInset - targetIndTop) > 0.5
            || abs(scrollIndicatorBottomInset - targetIndBottom) > 0.5
        guard sidesChanged || chromeChanged || indicatorChanged else { return }

        safeLeadingInset = leading
        safeTrailingInset = trailing
        chromeTopInset = top
        chromeBottomInset = bottom
        scrollIndicatorTopInset = targetIndTop
        scrollIndicatorBottomInset = targetIndBottom
        guard isViewLoaded else { return }

        if sidesChanged || chromeChanged {
            needsLineNumberRefreshAfterLayout = true
            // SwiftUI 先传入新的留白，UIKit 随后才更新 bounds：不在这里改 textContainerInset，等布局时和宽度一起换（`changeColumn`）
            view.setNeedsLayout()
        } else {
            applyScrollIndicatorInsets()
        }
    }

    /// 顶栏收了多少，滚动条的上端跟多少。逐帧来，只动滚动条，不重新布局。
    func moveScrollIndicator(below top: CGFloat) {
        scrollIndicatorTopInset = top
        guard isViewLoaded else { return }
        applyScrollIndicatorInsets()
    }

    /// 会话整篇换文字（`DocumentSession.applyExternalBatchReplacement`）：作为一次可撤销的编辑。
    func applyBatchReplacementPreservingUndo(_ newText: String, edit: TextEdit? = nil) {
        replaceDifferingRange(with: newText, edit: edit, registerUndo: true)
    }

    /// 同一篇文稿在另一个窗口里被编辑：同步文字，不进本窗口的撤销栈。
    /// 本窗口原有的撤销记录指向旧位置，同步后会错位，所以一并清空。
    func syncTextFromPeerWindow(_ newText: String, edit: TextEdit? = nil) {
        guard replaceDifferingRange(with: newText, edit: edit, registerUndo: false) else { return }
        textView.undoManager?.removeAllActions()
        formatBarModule.updateUndoRedoButtons()
    }

    /// 只替换新旧文本不同的那一段（UTF-16 公共前缀与后缀之外；知道改了哪一段的给 `edit`）。光标、顶端看着的那一行都跟着原来的文字走。
    @discardableResult
    private func replaceDifferingRange(with newText: String, edit known: TextEdit?, registerUndo: Bool) -> Bool {
        loadViewIfNeeded()
        guard !isTornDown else { return false }
        // 若正在输入法组字，先提交/取消临时态再替换，避免破坏 markedText 范围
        if textView.markedTextRange != nil {
            textView.unmarkText()
        }
        let follower = PlaceFollower(from: textView.textStorage.string, to: newText, edit: known)
        guard let edit = follower.edit else { return false }
        let oldRange = edit.oldRange, replacement = (newText as NSString).substring(with: edit.range)
        guard let start = textView.position(from: textView.beginningOfDocument, offset: oldRange.location),
              let end = textView.position(from: start, offset: oldRange.length),
              let range = textView.textRange(from: start, to: end)
        else { return false }

        let savedOffset = textView.contentOffset, savedSelection = textView.primarySelectedRange, savedPlace = place
        let topOffset = savedPlace.map { structureModule.lineIndex.utf16Offset(forZeroBasedLine: Int($0)) } ?? 0

        isApplyingSessionEdit = true
        if !registerUndo { textView.undoManager?.disableUndoRegistration() }
        textView.replace(range, withText: replacement)
        if !registerUndo { textView.undoManager?.enableUndoRegistration() }
        isApplyingSessionEdit = false

        let newStart = follower.offset(savedSelection.location), newEnd = follower.offset(NSMaxRange(savedSelection))
        textView.primarySelectedRange = NSRange(location: newStart, length: max(0, newEnd - newStart))
        scrollingProgrammatically { textView.setContentOffset(savedOffset, animated: false) }
        handleTextDidChange(notifySession: false)
        // 旧版留下的点数换不成行号，原样留着
        guard let line = savedPlace.map(follower.line) else { return true }
        if needsLayoutSyncAfterLoad || pendingPlace != nil {
            pendingPlace = .line(line)
        } else if edit.range.location <= topOffset {
            // 改在上面：多了几行、少了几行，看着的那一段跟着挪。改在下面的一点都不动
            syncScroll(toTopLine: line)
        }
        return true
    }

    /// 非 UTF-8 文稿在确认转换前只读；正在关闭的会话不再接受输入。
    /// 仅在系统 `UIDocument.disableEditing()` 短暂回读期间传 `resignsFirstResponderIfDisabled: false`，避免每次 iCloud 同步都收起正在打字的键盘。
    func setEditable(_ editable: Bool, resignsFirstResponderIfDisabled: Bool = true) {
        loadViewIfNeeded()
        let target = editable && !isTornDown
        guard textView.isEditable != target else { return }
        if !target && resignsFirstResponderIfDisabled && textView.isFirstResponder {
            textView.resignFirstResponder()
        }
        textView.isEditable = target
    }

    /// 拆除各模块、断开回调（会话关闭或窗口关闭时由 DocumentSession 调用；之后不再使用这个控制器）。
    func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        NotificationCenter.default.removeObserver(self)
        onUserTextEdit = nil
        onOpenLink = nil
        // onShowToast 留着：拆的时候还在读的图片粘贴不进来了，要告诉用户
        onSaveAttachment = nil
        imagePasteFormat = nil
        linkCompletionItems = nil
        onTopLineChanged = nil
        onCoveredHeightChanged = nil
        onUserInteraction = nil
        onScrollChromeUpdate = nil
        onPerformClose = nil
        guard isViewLoaded else { return }
        if textView.isFirstResponder {
            textView.resignFirstResponder()
        }
        textView.isEditable = false
        for module in modules.reversed() {
            module.teardown()
        }
    }

    /// 粘贴或拖进来的附件开始存了，链接还没进正文。
    var hasPendingAttachments: Bool { clipboardModule?.hasPendingAttachments == true }

    func waitForPendingAttachments() async { await clipboardModule?.waitForPendingAttachments() }

    /// 查找界面开着时先关掉（切换显示方式前调用，避免查找界面在容器转手时残留）。
    func dismissFindNavigatorIfActive() {
        guard isViewLoaded, let find = textView.findInteraction, find.isFindNavigatorVisible else { return }
        find.dismissFindNavigator()
    }

    /// 收起写链接时列着的候选，键盘不动。
    func dismissLinkCompletion() {
        guard isViewLoaded else { return }
        linkCompletionModule.close(animated: false)
    }

    /// 当前视口顶部对应的 0 基源码行号（带小数插值，供预览双向同步滚动）。
    ///
    /// 只在排过版的视口里数，数到末尾就停：再往下的段落没排过版，坐标不往下长，会一直数到文末，答出来的也是文末那一行
    /// （docs/pitfalls/editor-layout.md）。一下往下跳出了视口，就按坐标问 TextKit 那里大约是哪一段，等视口排好再读才准。
    var currentTopLine: Double {
        if let line = laidOutTopLine { return line }
        let probe = CGPoint(x: max(1, textView.textContainerInset.left), y: visibleTopY)
        return textView.textLayoutManager?.textLayoutFragment(for: probe).map(topLine(in:)) ?? 0
    }

    /// 露出来的正文从哪儿开始（文字容器的坐标）。
    private var visibleTopY: CGFloat { textView.contentOffset.y + textView.adjustedContentInset.top - textView.textContainerInset.top }

    /// 视口顶部在排过版的那一片里时，是第几行；不在时为 nil，那里的坐标是估的。
    private var laidOutTopLine: Double? {
        let visibleTopY = visibleTopY
        if visibleTopY <= 0 { return 0 }
        guard let layoutManager = textView.textLayoutManager, let viewport = layoutManager.textViewportLayoutController.viewportRange else { return nil }
        var top: NSTextLayoutFragment?
        layoutManager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.maxY >= visibleTopY { top = fragment }
            // 往上跳出去的，第一段就在它下面
            if top != nil, frame.minY > visibleTopY + 1 { top = nil; return false }
            return top == nil && fragment.rangeInElement.endLocation.compare(viewport.endLocation) == .orderedAscending
        }
        return top.map(topLine(in:))
    }

    private func topLine(in fragment: NSTextLayoutFragment) -> Double {
        guard let layoutManager = textView.textLayoutManager, let contentManager = layoutManager.textContentManager else { return 0 }
        let offset = contentManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
        let line = Double(structureModule.lineIndex.zeroBasedLine(atUTF16Offset: offset)), frame = fragment.layoutFragmentFrame
        return frame.height > 0 ? line + Double(min(1, max(0, (visibleTopY - frame.minY) / frame.height))) : line
    }

    /// 大纲里「当前位置」对应的 0 基源码行号。只看此刻的画面，不记状态：插入点在屏幕上就是它那一行，不在就是屏幕上最先看到的那一行。
    /// 大纲跳转会把插入点放到标题上，所以跳过去以后读到的就是那个标题；文末的短章节滚不到顶，光看顶端会认成前面的章节。
    var readingLine: Int {
        let lines = structureModule.lineIndex
        if isCaretOnScreen { return lines.zeroBasedLine(atUTF16Offset: textView.primarySelectedRange.location) }
        // 滚动位置按像素取整，一行正好在顶端时可能差一丁点，读成上一行的末尾，加一点补回来；
        // 顶端是空行时，最先看到的是下面有字的那一行
        return lines.firstLineWithText(from: Int(currentTopLine + 0.02), in: textView.textStorage.string as NSString)
    }

    /// 插入点（选中一段时是开头）在不在露出来的正文里，顶栏、底栏、键盘后面的不算。没在编辑时看不见光标，位置还在，一样算。
    private var isCaretOnScreen: Bool {
        let offset = textView.primarySelectedRange.location
        guard isViewLoaded, isLaidOut(offset), let position = textView.position(from: textView.beginningOfDocument, offset: offset)
        else { return false }
        // 光标露出一半以上才算：它比行高略高，整行被顶栏盖住时上下边还会差一点点
        let caret = textView.caretRect(for: position).midY - textView.contentOffset.y
        return caret > textView.adjustedContentInset.top
            && caret < textView.bounds.height - max(keyboardOverlapHeight, chromeBottomInset)
    }

    /// 正文里的这个位置在不在排过版的视口里。不在的，问出来的坐标是估的，不能照着判断、照着滚，也不为了量它去排版。
    private func isLaidOut(_ utf16Offset: Int) -> Bool {
        guard let layoutManager = textView.textLayoutManager, let contentManager = layoutManager.textContentManager,
              let viewport = layoutManager.textViewportLayoutController.viewportRange
        else { return false }
        let start = layoutManager.documentRange.location
        return utf16Offset >= contentManager.offset(from: start, to: viewport.location)
            && utf16Offset <= contentManager.offset(from: start, to: viewport.endLocation)
    }

    /// 把源码第 line 行（带小数）放到视口顶端并记着，是 `currentTopLine` 的反算。并排时跟着预览滚也用它。
    /// 和预览那一头（`GFMPreviewWebView.Coordinator.scrollToLine`）做的事一样：正在惯性滚动的先停下，
    /// 再滚到位；程序滚动不回报位置，不动插入点。
    func syncScroll(toTopLine line: Double) {
        guard isViewLoaded, !isTornDown, textView.bounds.height > 0, line.isFinite else { return }
        let line = min(max(0, line), Double(structureModule.lineIndex.lineCount))
        scrollingProgrammatically {
            if textView.isDecelerating {
                textView.setContentOffset(textView.contentOffset, animated: false)
            }
            // 换算和 `currentTopLine` 相反：小数部分是这一段的几分之几。只截行号，不截小数：最后一行可能是很长的一段。
            // `currentTopLine` 在可见区还没越过正文上边距时一律报 0，反过来第 0 行就是滚到最顶上
            let baseLine = min(Int(line), max(0, structureModule.lineIndex.lineCount - 1))
            align(
                utf16Offset: structureModule.lineIndex.utf16Offset(forZeroBasedLine: baseLine),
                fraction: CGFloat(min(1, line - Double(baseLine))), headroom: line <= 0 ? textView.textContainerInset.top : 0
            )
        }
        keptTopLine = line
    }

    /// 把 `utf16Offset` 所在的段落、再往下 `fraction` 段高的地方，放到顶栏下面 `headroom` 点处。返回挪了多少。
    ///
    /// 没排过版的段落位置是估的，换过宽度以后差得离谱（10万字长文，第788行估在离顶104点处），照着滚就落在文首：不在视口里的先用
    /// `relocateViewport(to:)` 把视口挪过去，滚到它给的位置，当场排好再问，对到不再动为止。
    /// 挪完、还没排的时候不能用段落自己报的位置，那还是旧的：看着已经对准，排完差着十几行、上百行。
    @discardableResult
    private func align(utf16Offset: Int, fraction: CGFloat = 0, headroom: CGFloat = 0) -> CGFloat {
        guard let layoutManager = textView.textLayoutManager, let storage = contentStorage,
              let location = storage.location(storage.documentRange.location, offsetBy: min(utf16Offset, textView.textStorage.length))
        else { return 0 }
        let viewport = layoutManager.textViewportLayoutController, start = textView.contentOffset.y
        let minY = -textView.adjustedContentInset.top
        for _ in 0..<6 {
            let relocated = viewport.viewportRange?.contains(location) == true ? nil : viewport.relocateViewport(to: location)
            guard let fragment = layoutManager.textLayoutFragment(for: location) else { break }
            layoutManager.ensureLayout(for: fragment.rangeInElement)
            let frame = fragment.layoutFragmentFrame
            let maxY = textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom
            let top = (relocated ?? frame.minY) + fraction * frame.height
            let target = top + textView.textContainerInset.top + minY - headroom
            // 下面不到一屏了，滚不到那么靠上。文末没排过的话，内容总高也是估的，会差几百点，照它截住就停不到真正的文末，
            // 下一次排版正文又挪走几千点：把剩下的排出来，下一趟量到的才是真的
            if target > maxY {
                var height: CGFloat = 0
                layoutManager.enumerateTextLayoutFragments(from: fragment.rangeInElement.location, options: [.ensuresLayout]) {
                    height += $0.layoutFragmentFrame.height
                    return height < textView.bounds.height
                }
            }
            let y = max(min(target, maxY), minY)
            if relocated == nil, abs(textView.contentOffset.y - y) < 0.5 { break }
            textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: y), animated: false)
            textView.layoutIfNeeded()
        }
        return abs(textView.contentOffset.y - start)
    }

    /// 查找跳到的地方没排过版：和大纲跳转一样先挪过去、排好、停准，再报一次停在哪儿，并排时预览跟过去。
    /// 已经排过的不动，有没有被遮住由 `FindModule` 量了再说。
    private func bringIntoLayout(utf16Offset: Int) {
        guard !isLaidOut(utf16Offset) else { return }
        scrollThenReport { align(utf16Offset: utf16Offset, headroom: FindModule.gap) }
    }

    func updatePreferences(_ newPreferences: EditorPreferences) {
        guard newPreferences != preferences else { return }
        preferences = newPreferences
        guard isViewLoaded else { return }
        view.overrideUserInterfaceStyle = newPreferences.theme.uiStyle
        updateContainerBackground()
        relayoutEverything {
            for module in modules { module.preferencesDidChange(newPreferences) }
        }
        needsLineNumberRefreshAfterLayout = true
        view.setNeedsLayout()
        textView.setNeedsDisplay()
    }

    /// 首次加载文档内容并可选恢复上次光标与滚动位置。有行号按行号，`restoreScrollY` 只给旧版留下的记录用。
    func loadDocumentText(_ text: String, restoreCaret: Int?, restoreScrollY: CGFloat?, restoreTopLine: Double? = nil) {
        loadViewIfNeeded()
        isProgrammaticReload = true
        keptTopLine = nil
        // 先于 textView.text 赋值重建跨段代码块/公式块/YAML 索引，避免首屏段落首次生成时漏掉代码的样式；
        // 随后通知其余模块重载，避免 DocumentStructureModule 重复解析整篇文档
        structureModule.resetIndex(for: text)
        textView.text = text
        for module in modules where !(module is DocumentStructureModule) {
            module.documentDidReload()
        }
        textView.undoManager?.removeAllActions()
        isProgrammaticReload = false

        let length = textView.textStorage.length
        let caret = min(max(0, restoreCaret ?? 0), length)
        textView.primarySelectedRange = NSRange(location: caret, length: 0)

        if textView.bounds.width < 1 || view.window == nil {
            needsLayoutSyncAfterLoad = true
            pendingPlace = restoreTopLine.map { .line($0) } ?? restoreScrollY.map { .points($0) }
        } else {
            needsLayoutSyncAfterLoad = false
            pendingPlace = nil
            if let restoreTopLine {
                textView.layoutIfNeeded()
                syncScroll(toTopLine: restoreTopLine)
            } else if let dist = restoreScrollY, dist > 0.5 {
                DispatchQueue.main.async { [weak self] in
                    self?.applyRestoredScrollY(dist)
                }
            } else {
                let topEdge = -textView.adjustedContentInset.top
                isProgrammaticScroll = true
                textView.setContentOffset(CGPoint(x: 0, y: topEdge), animated: false)
                isProgrammaticScroll = false
            }
        }
        checkGutterWidth()
        formatBarModule.updateUndoRedoButtons()
    }

    /// 外部磁盘修改后重载文本：光标、顶端看着的那一行都跟着原来的文字走。
    func reloadExternalText(_ text: String) {
        loadViewIfNeeded()
        let follower = PlaceFollower(from: currentText, to: text)
        loadDocumentText(
            text, restoreCaret: follower.offset(currentSelection.location),
            restoreScrollY: currentScrollDistanceFromTop, restoreTopLine: place.map(follower.line)
        )
    }

    /// 跳到第 line 行（0 基）：插入点放过去，那一行贴在顶部玻璃栏下方。
    /// `range` 是这一行里要露出来的几个字：段落很长、对准段首还看不到它时，再往下滚。
    func scrollToZeroBasedLine(_ line: Int, showing range: NSRange? = nil) {
        loadViewIfNeeded()
        let offset = structureModule.lineIndex.utf16Offset(forZeroBasedLine: max(0, line))
        let clamped = min(offset, textView.textStorage.length)
        textView.primarySelectedRange = NSRange(location: clamped, length: 0)
        // 不在屏幕上：记下来，上屏以后再跳，不回上次看的地方
        guard !needsLayoutSyncAfterLoad, view.window != nil else { return pendingPlace = .jump(line) }
        pendingPlace = nil
        keptTopLine = nil
        settleJump(utf16Offset: clamped, showing: range, remainingPasses: 3)
    }

    /// 跳到的那一段放在顶栏下面 10 点处，跳到开头就是停在最顶，连文首的留白一起露出来。下一轮布局还可能再估一次高，隔一轮再对，对到不动为止。
    private func settleJump(utf16Offset: Int, showing range: NSRange?, remainingPasses: Int) {
        var moved: CGFloat = 0
        scrollingProgrammatically {
            moved = align(utf16Offset: utf16Offset, headroom: utf16Offset == 0 ? textView.textContainerInset.top : 10)
            if let range { scrollDown(toShow: range) }
        }
        lineNumberModule.refreshFromCurrentViewport()
        guard remainingPasses > 1, moved > 0.5 || remainingPasses == 3 else { return }
        DispatchQueue.main.async { [weak self] in
            self?.settleJump(utf16Offset: utf16Offset, showing: range, remainingPasses: remainingPasses - 1)
        }
    }

    /// 这几个字还在屏幕下面、或者被底栏和键盘盖着时，往下滚到露出来的正文中间。已经看得到的不动。所在的段落要先排过版。
    private func scrollDown(toShow range: NSRange) {
        guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length) else { return }
        let inset = textView.adjustedContentInset, height = textView.bounds.height, x = textView.contentOffset.x
        let covered = max(inset.bottom, keyboardOverlapHeight, chromeBottomInset)
        guard textView.caretRect(for: end).maxY - textView.contentOffset.y > height - covered else { return }
        let y = textView.caretRect(for: start).midY - inset.top - (height - inset.top - covered) / 2
        let maxY = textView.contentSize.height - height + inset.bottom
        textView.setContentOffset(CGPoint(x: x, y: max(-inset.top, min(y, maxY))), animated: false)
        textView.layoutIfNeeded()
    }

    /// 从大纲跳到的标题弹一下。
    func flashHeading(_ heading: Heading) {
        guard isViewLoaded, let range = heading.titleRange(in: textView.textStorage.mutableString, lines: structureModule.lineIndex)
        else { return }
        flash(range)
    }

    /// 跳到的那几个字弹一下（`FindModule.flash`）。已经滚走的不弹：没排过版，气泡会摆错地方。
    func flash(_ range: NSRange) {
        guard isViewLoaded, view.window != nil, range.length > 0, NSMaxRange(range) <= textView.textStorage.length, isLaidOut(range.location)
        else { return }
        // 选区来回改这一下不是人挪的，并排时不改由谁带着滚
        scrollingProgrammatically { findModule.flash(range) }
    }

    /// 外接键盘 ⌘B、⌘I（系统「格式」菜单的 toggleBoldface: / toggleItalics:）。
    func toggleBoldfaceFromKeyboard() {
        formatBarModule.toggleBoldface()
    }

    func toggleItalicsFromKeyboard() {
        formatBarModule.toggleItalics()
    }

    func presentFindNavigator() {
        loadViewIfNeeded()
        textView.becomeFirstResponder()
        findModule.present()
    }

    func dismissKeyboard() {
        textView.resignFirstResponder()
    }

    // MARK: - 薄事件转发：NSTextContentStorageDelegate

    func textContentStorage(_ textContentStorage: NSTextContentStorage, textParagraphWith range: NSRange) -> NSTextParagraph? {
        guard let storage = textContentStorage.textStorage else { return nil }
        return stylingModule.makeDisplayParagraph(from: storage, range: range)
    }

    // MARK: - 薄事件转发：NSTextStorageDelegate

    func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorage.EditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard !isProgrammaticReload else { return }
        if editedMask.contains(.editedCharacters) {
            findModule.forgetResult()
            scrollAnchorModule.textDidChange()
            // 会话换进来的字不归它管：滚动位置由 `replaceDifferingRange` 自己放回去
            if !isApplyingSessionEdit { caretModule.textDidChange(at: editedRange.location) }
        }
        structureModule.textStorageDidProcessEditing(editedMask: editedMask, range: editedRange, changeInLength: delta)
        if editedMask.contains(.editedCharacters) {
            clipboardModule.textStorageDidProcessEditing(range: editedRange, changeInLength: delta)
            linkCompletionModule.textStorageDidProcessEditing(range: editedRange, changeInLength: delta)
        }
        // 样式重套与标脏挂在文本的变化上，不挂在按键上（规则 15）：在这里登记，下一轮运行循环合并处理一次。
        // 平常打字时 textViewDidChange 会先处理掉，这里就什么也不做；写作工具、拖放等不发那个回调的路径由这里兜底。
        guard editedMask.contains(.editedCharacters), !changeNeedsHandling else { return }
        changeNeedsHandling = true
        pendingChangeNotifiesSession = !isApplyingSessionEdit
        DispatchQueue.main.async { [weak self] in
            guard let self, self.changeNeedsHandling, !self.isTornDown else { return }
            self.handleTextDidChange(notifySession: self.pendingChangeNotifiesSession)
        }
    }

    /// 拆除前把还排着的变化当场交给会话，等组完字才插的链接也插进去：写作工具、拖放这些不发 `textViewDidChange` 的改动要等下一轮运行循环才通知，
    /// 编辑器一拆就没人通知了（会话取正文时还可能取的是另一个窗口的编辑器）。
    func flushPendingTextChange() {
        guard !isTornDown else { return }
        clipboardModule?.insertHeld()
        guard changeNeedsHandling else { return }
        handleTextDidChange(notifySession: pendingChangeNotifiesSession)
    }

    // MARK: - 薄事件转发：UITextViewDelegate

    func textView(
        _ textView: UITextView,
        shouldChangeTextInRanges ranges: [NSValue],
        replacementText text: String
    ) -> Bool {
        linkCompletionModule.shouldChangeText(in: ranges, replacementText: text) && listModule.shouldChangeText(in: ranges, replacementText: text)
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !isProgrammaticReload, !isApplyingSessionEdit else { return }
        handleTextDidChange()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        // 不带动画：接着就要出来的常驻文件面板、另一页，不能和它叠在一起
        linkCompletionModule.close(animated: false)
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        formatBarModule.updateUndoRedoButtons()
        linkCompletionModule.selectionDidChange()
        // 用户在编辑区里挪插入点（点按、方向键），编辑区会跟着插入点滚，这时该由编辑区带预览
        if textView.isFirstResponder, !isProgrammaticReload, !isProgrammaticScroll, !isApplyingSessionEdit {
            onUserInteraction?()
        }
    }

    func textView(
        _ textView: UITextView,
        editMenuForTextInRanges ranges: [NSValue],
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard let linkGroup = linkActionModule.linkMenuGroup(for: ranges) else { return nil }
        return UIMenu(children: [linkGroup] + suggestedActions)
    }

    func textView(
        _ textView: UITextView,
        writingToolsIgnoredRangesInEnclosingRange enclosingRange: NSRange
    ) -> [NSValue] {
        writingToolsModule.ignoredRanges(in: enclosingRange)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        lineNumberModule.scrollViewDidScroll()
        linkCompletionModule.layoutDidChange()
        // 滚动位置在补，看着的正文没动：不是人滚的，顶端还是那一行
        if scrollAnchorModule.isCorrecting {
            onScrollChromeUpdate?(ScrollChromeSample(.contentShifted, scrollView: scrollView))
            return
        }
        keptTopLine = nil
        guard !isProgrammaticReload && !isProgrammaticScroll else { return }
        if let line = laidOutTopLine { onTopLineChanged?(line) } else { reportsTopLineAfterLayout = true }
        onScrollChromeUpdate?(ScrollChromeSample(.scrolled, scrollView: scrollView))
    }

    /// 视口排完一轮。拖滚动条一下滚出去很远，当场还没排版，读到的行号差几十行，松手以后又不会再报，并排的预览就停在别处：等到这时再报。
    private func viewportDidLayout() {
        guard reportsTopLineAfterLayout, let line = laidOutTopLine else { return }
        reportsTopLineAfterLayout = false
        onTopLineChanged?(line)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        pendingPlace = nil
        findModule.forgetResult()
        onUserInteraction?()
        onScrollChromeUpdate?(ScrollChromeSample(.dragBegan, scrollView: scrollView))
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        onScrollChromeUpdate?(ScrollChromeSample(decelerate ? .dragEnded : .scrollEnded, scrollView: scrollView))
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        onScrollChromeUpdate?(ScrollChromeSample(.scrollEnded, scrollView: scrollView))
    }

    private func handleTextDidChange(notifySession: Bool = true) {
        changeNeedsHandling = false
        keptTopLine = nil
        structureModule.flushPendingRestyleIfNeeded()
        lineNumberModule.textDidChange()
        checkGutterWidth()
        lineNumberModule.refreshFromCurrentViewport()
        formatBarModule.updateUndoRedoButtons()
        clipboardModule.textDidChange()
        if notifySession { linkCompletionModule.textDidChange() } else { linkCompletionModule.close() }
        if notifySession {
            onUserTextEdit?()
        }
    }
}
