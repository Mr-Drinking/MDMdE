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
    private var gutterWidthConstraint: NSLayoutConstraint?

    // 独立模块（依赖通过 init 显式注入，模块间直接调方法）
    private var structureModule: DocumentStructureModule!
    private var stylingModule: StylingModule!
    private var lineNumberModule: LineNumberModule!
    private var listModule: ListContinuationModule!
    private var formatBarModule: FormatBarModule!
    private var clipboardModule: ClipboardModule!
    private var linkActionModule: LinkActionModule!
    private var writingToolsModule: WritingToolsModule!
    private var findModule: FindModule!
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
    private var pendingRestoreScrollY: CGFloat?
    private var lastLayoutWidth: CGFloat = 0
    /// 留白或偏好变化后，延后到 viewDidLayoutSubviews 补刷一次行号位置（视图宽度未变时也能更新）。
    private var needsLineNumberRefreshAfterLayout = false
    private var lastForegroundInterfaceStyle: UIUserInterfaceStyle = .unspecified

    /// 转屏换容器后，键盘通知可能只报格式条。按当前布局计算停靠键盘（含格式条）实际盖住编辑器的部分。
    private var keyboardOverlapHeight: CGFloat {
        view.bounds.intersection(view.keyboardLayoutGuide.layoutFrame).height
    }
    /// 钉在键盘上沿的隐藏零尺寸视图：键盘或格式条单独变高时也触发 viewDidLayoutSubviews，重算正文底部留白。
    private let keyboardGuideTracker = UIView()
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
    private var gutterLeadingConstraint: NSLayoutConstraint?

    // 直接回调给 DocumentSession（不经通知中心）
    var onUserTextEdit: (() -> Void)?
    /// 打开链接：第二个参数指定在不在新标签页打开，nil 按设置
    var onOpenLink: ((String, Bool?) -> Void)?
    var onShowToast: ((String) -> Void)?
    /// 把粘贴或拖入的原件挪进附件文件夹（参数：临时目录里的原件、原文件名、种类）
    var onSaveAttachment: ((URL, String?, AttachmentMarkup.Kind) async -> SavedAttachment?)?
    /// 粘贴或拖入图片的保存格式（全局设置，默认原图）
    var imagePasteFormat: (() -> ImagePasteFormat)?
    var onTopLineChanged: ((Double) -> Void)?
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
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 行号栏宽度在改变它的地方已立即更新；这里兜底（比如行号字号随正文字号变了），最多晚一轮布局。
        updateGutterWidth()
        let sidesChanged = updateReadingInsets()

        let currentWidth = textView.bounds.width
        guard currentWidth > 1 else { return }
        let widthChanged = abs(currentWidth - lastLayoutWidth) > 1

        if needsLayoutSyncAfterLoad {
            needsLayoutSyncAfterLoad = false
            needsLineNumberRefreshAfterLayout = false
            lastLayoutWidth = currentWidth
            performRealWidthLayoutSync()
            return
        }
        if widthChanged || sidesChanged {
            repairCollapsedLayoutIfNeeded()
        }
        if widthChanged || needsLineNumberRefreshAfterLayout {
            needsLineNumberRefreshAfterLayout = false
            lastLayoutWidth = currentWidth
            lineNumberModule.refreshFromCurrentViewport()
        }
    }

    /// iOS 27.2 TextKit 2 的已知问题（docs/pitfalls.md）：容器宽度变化时，某些先后顺序会把末段坐标缓存成 0，
    /// 内容高度只剩末段那么高，正文滚不动。触发的顺序不止一种（边栏收起加转屏、iPad 并排分隔条动画），
    /// 而且跟布局时机有关、时有时无，所以不靠排好顺序躲，宽度或左右边距变过就查一次，卡死了让整篇重新排版。
    /// 只让末段或视口重新排版救不回来，整篇失效才行（EditorInteractionTests 的边栏用例）。
    private func repairCollapsedLayoutIfNeeded() {
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager
        else { return }
        textView.layoutIfNeeded()
        let documentRange = contentManager.documentRange
        guard let lastLocation = contentManager.location(documentRange.endLocation, offsetBy: -1),
              let lastFragment = layoutManager.textLayoutFragment(for: lastLocation),
              lastFragment.rangeInElement.location.compare(documentRange.location) == .orderedDescending,
              lastFragment.layoutFragmentFrame.minY < 1
        else { return }
        layoutManager.invalidateLayout(for: layoutManager.documentRange)
        textView.setNeedsLayout()
        textView.layoutIfNeeded()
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
        // iOS 27.1+ 默认 layoutMargins 为 0（docs/pitfalls.md）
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
    }

    private func assembleModules() {
        structureModule = DocumentStructureModule(textView: textView)
        stylingModule = StylingModule(textView: textView, structure: structureModule, preferences: preferences)
        lineNumberModule = LineNumberModule(textView: textView, structure: structureModule, preferences: preferences)
        listModule = ListContinuationModule(textView: textView, structure: structureModule) { [weak self] in
            self?.handleTextDidChange()
        }
        formatBarModule = FormatBarModule(
            textView: textView,
            structure: structureModule,
            preferences: preferences,
            onDidProgrammaticEdit: { [weak self] in self?.handleTextDidChange() },
            onShowToast: { [weak self] msg in self?.onShowToast?(msg) }
        )
        clipboardModule = ClipboardModule(
            textView: textView,
            preferences: preferences,
            onDidProgrammaticEdit: { [weak self] in self?.handleTextDidChange() },
            onShowToast: { [weak self] msg in self?.onShowToast?(msg) },
            onSaveAttachment: { [weak self] url, name, kind in await self?.onSaveAttachment?(url, name, kind) },
            imagePasteFormat: { [weak self] in self?.imagePasteFormat?() ?? .original }
        )
        linkActionModule = LinkActionModule(
            structure: structureModule,
            onOpenLink: { [weak self] url, inNewTab in self?.onOpenLink?(url, inNewTab) }
        )
        writingToolsModule = WritingToolsModule(textView: textView, structure: structureModule)
        findModule = FindModule(textView: textView)

        modules = [
            structureModule,
            stylingModule,
            lineNumberModule,
            listModule,
            formatBarModule,
            clipboardModule,
            linkActionModule,
            writingToolsModule,
            findModule,
        ]
        for module in modules {
            module.install()
        }
        updateContainerBackground()
    }

    private func layoutViews() {
        let gutter = lineNumberModule.gutterView
        gutter.translatesAutoresizingMaskIntoConstraints = false
        textView.translatesAutoresizingMaskIntoConstraints = false

        // 文本视图铺满整个宽度，行号栏叠在它上面、让开左边的安全区；文字的左边距里留出安全区和行号栏
        view.addSubview(textView)
        view.addSubview(gutter)

        // 键盘收起或浮起时不把底部安全区计入遮挡，安全区已算在底栏留白里。
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        keyboardGuideTracker.translatesAutoresizingMaskIntoConstraints = false
        keyboardGuideTracker.isHidden = true
        keyboardGuideTracker.isUserInteractionEnabled = false
        view.addSubview(keyboardGuideTracker)

        let widthConstraint = gutter.widthAnchor.constraint(equalToConstant: lineNumberModule.preferredWidth)
        gutterWidthConstraint = widthConstraint
        let gutterLeading = gutter.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: safeLeadingInset)
        gutterLeadingConstraint = gutterLeading

        NSLayoutConstraint.activate([
            widthConstraint,
            gutterLeading,
            gutter.topAnchor.constraint(equalTo: view.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.topAnchor.constraint(equalTo: view.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            keyboardGuideTracker.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardGuideTracker.topAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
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
            self.stylingModule.contentSizeCategoryDidChange()
            self.lineNumberModule.refreshFromCurrentViewport()
            // 行号字号跟着正文字号走，刷新后宽度可能变了
            self.updateGutterWidth()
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

    /// 宽屏行宽上限 + 顶部/底部悬浮玻璃栏穿透留白。返回左右边距（也就是文本容器宽度）变没变。
    @discardableResult
    private func updateReadingInsets() -> Bool {
        let gutterWidth = gutterWidthConstraint?.constant ?? 0
        let leadingEdge = safeLeadingInset + gutterWidth
        let availableWidth = textView.bounds.width - leadingEdge - safeTrailingInset
        guard availableWidth > 0 else { return false }

        // 顶部悬浮地址栏留白通过 contentInset.top 实现，确保第 1 行起于玻璃栏下方，滚动时平滑穿透到玻璃栏后方。
        // 必须在改动 textContainerInset 之前调整 contentOffset：改变左右 textContainerInset 会令 TextKit 2 布局失效，
        // 若紧接着在布局重建前调用 setContentOffset，后续换宽会触发系统 TextKit 2 末段坐标归零（contentSize 卡死）。
        let oldTopInset = textView.contentInset.top
        if abs(oldTopInset - chromeTopInset) > 0.5 {
            let offset = textView.contentOffset.y
            // 停在最顶的跟着让位，滚到中间的不动。正在打字时也不动，只在光标那一行要被盖住时让出来：
            // 横幅出来时整篇往下推的话，正在写的那一行就到键盘后面去了
            let target = if let caret = visibleCaret(topInset: oldTopInset) {
                min(offset, caret.minY - 12 - chromeTopInset)
            } else {
                offset <= -oldTopInset + 4 ? -chromeTopInset : offset
            }
            textView.contentInset.top = chromeTopInset
            let y = max(target, -chromeTopInset)
            if y != offset {
                isProgrammaticScroll = true
                textView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                isProgrammaticScroll = false
            }
        }

        let minHorizontal: CGFloat = preferences.showsLineNumbers ? 8 : 16
        let horizontalInset: CGFloat
        if preferences.showsLineNumbers {
            horizontalInset = minHorizontal
        } else {
            let cap = CGFloat(max(420, preferences.maxLineWidth))
            let extra = max(0, availableWidth - cap)
            horizontalInset = max(minHorizontal, (extra / 2).rounded())
        }

        let bottomPadding: CGFloat = max(140, chromeBottomInset + 28, keyboardOverlapHeight + 56)
        let targetInset = UIEdgeInsets(
            top: 12,
            left: leadingEdge + horizontalInset,
            bottom: bottomPadding,
            right: safeTrailingInset + horizontalInset
        )
        let oldInset = textView.textContainerInset
        if oldInset != targetInset {
            textView.textContainerInset = targetInset
        }

        applyScrollIndicatorInsets()
        findModule.viewportChanged(keyboardOverlap: keyboardOverlapHeight)
        lineNumberModule.scrollViewDidScroll()
        return abs(oldInset.left - targetInset.left) > 0.5 || abs(oldInset.right - targetInset.right) > 0.5
    }

    /// 正在打字、看得见的光标。换了宽度的那一轮布局行还没重排，不算。
    private func visibleCaret(topInset: CGFloat) -> CGRect? {
        guard textView.isFirstResponder, abs(textView.bounds.width - lastLayoutWidth) <= 1,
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

    private func updateGutterWidth() {
        let target = lineNumberModule.preferredWidth
        if gutterWidthConstraint?.constant != target {
            gutterWidthConstraint?.constant = target
        }
        if gutterLeadingConstraint?.constant != safeLeadingInset {
            gutterLeadingConstraint?.constant = safeLeadingInset
        }
    }

    /// 文档在零宽下完成文本写入后，首次拿到真实视图宽度时强制重建 TextKit 2 布局与可滚动内容高度。
    private func performRealWidthLayoutSync() {
        if let layoutManager = textView.textLayoutManager {
            let containerWidth = max(1, textView.bounds.width - textView.textContainerInset.left - textView.textContainerInset.right)
            // UIKit TextKit 2 下 textContainer.size.height 必须保持极大值；设为 0 会导致第 1 行以下点击命中全回退到首行！
            layoutManager.textContainer?.size = CGSize(width: containerWidth, height: .greatestFiniteMagnitude)
            layoutManager.invalidateLayout(for: layoutManager.documentRange)
            textView.setNeedsLayout()
            textView.layoutIfNeeded()
            let visibleRect = CGRect(
                x: 0,
                y: max(0, textView.contentOffset.y + textView.adjustedContentInset.top),
                width: textView.bounds.width,
                height: max(1, textView.bounds.height)
            )
            layoutManager.ensureLayout(for: visibleRect)
        }
        // 恢复位置前先修正内容高度，否则 applyRestoredScrollY 会把长文的滚动距离限制到 0。
        repairCollapsedLayoutIfNeeded()
        let minY = -textView.adjustedContentInset.top
        if let y = pendingRestoreScrollY {
            pendingRestoreScrollY = nil
            applyRestoredScrollY(y)
        } else if textView.contentOffset.y > minY + 1 && abs(textView.contentOffset.y) < 2 {
            // 首次进入文档时对齐到顶部悬浮地址栏下方，确保第 1 行不被遮挡且可立即下滑
            isProgrammaticScroll = true
            textView.setContentOffset(CGPoint(x: 0, y: minY), animated: false)
            isProgrammaticScroll = false
        }
        lineNumberModule.refreshFromCurrentViewport()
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

    /// 相对文稿顶部的已滚动距离（0 表示停在顶部悬浮栏正下方，不随刘海/灵动岛高度变化）。
    var currentScrollDistanceFromTop: CGFloat {
        max(0, textView.contentOffset.y + textView.adjustedContentInset.top)
    }

    var bodyPointSize: CGFloat {
        isViewLoaded ? stylingModule.bodyPointSize : preferences.resolvedBodyPointSize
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

        if sidesChanged {
            // 行号栏的约束要赶在本轮布局前更新，正文边距仍等新宽度就位。
            updateGutterWidth()
        }
        if sidesChanged || chromeChanged {
            needsLineNumberRefreshAfterLayout = true
            // SwiftUI 的 makeUIViewController / updateUIViewController 先传入新边距，UIKit 随后才更新 bounds；
            // 不在此处按旧宽度同步改 textContainerInset（也不能把左右与底边距拆成两次写），
            // 统一交由 viewDidLayoutSubviews 在最新 bounds 下一次性生效，避免触发 TextKit 2 估算崩塌。
            view.setNeedsLayout()
        } else {
            applyScrollIndicatorInsets()
        }
    }

    /// 会话整篇换文字（`DocumentSession.applyExternalBatchReplacement`）：作为一次可撤销的编辑。
    func applyBatchReplacementPreservingUndo(_ newText: String) {
        replaceDifferingRange(with: newText, registerUndo: true)
    }

    /// 同一篇文稿在另一个窗口里被编辑：同步文字，不进本窗口的撤销栈。
    /// 本窗口原有的撤销记录指向旧位置，同步后会错位，所以一并清空。
    func syncTextFromPeerWindow(_ newText: String) {
        guard replaceDifferingRange(with: newText, registerUndo: false) else { return }
        textView.undoManager?.removeAllActions()
        formatBarModule.updateUndoRedoButtons()
    }

    /// 只替换新旧文本不同的那一段（UTF-16 公共前缀与后缀之外），光标按改动平移，滚动位置不变。
    @discardableResult
    private func replaceDifferingRange(with newText: String, registerUndo: Bool) -> Bool {
        loadViewIfNeeded()
        guard !isTornDown else { return false }
        // 若正在输入法组字，先提交/取消临时态再替换，避免破坏 markedText 范围
        if textView.markedTextRange != nil {
            textView.unmarkText()
        }
        let old = textView.textStorage.string as NSString
        let new = newText as NSString
        let oldLength = old.length
        let newLength = new.length
        let shorter = min(oldLength, newLength)

        var prefix = 0
        while prefix < shorter && old.character(at: prefix) == new.character(at: prefix) {
            prefix += 1
        }
        // 不把代理对（emoji、扩展区汉字）从中间切开
        if prefix > 0, prefix < shorter, UTF16.isLeadSurrogate(old.character(at: prefix - 1)) {
            prefix -= 1
        }
        var suffix = 0
        while suffix < shorter - prefix
            && old.character(at: oldLength - 1 - suffix) == new.character(at: newLength - 1 - suffix)
        {
            suffix += 1
        }
        if suffix > 0, suffix < shorter - prefix, UTF16.isTrailSurrogate(old.character(at: oldLength - suffix)) {
            suffix -= 1
        }

        let oldRange = NSRange(location: prefix, length: oldLength - prefix - suffix)
        let replacement = new.substring(with: NSRange(location: prefix, length: newLength - prefix - suffix))
        guard oldRange.length > 0 || !replacement.isEmpty else { return false }
        guard let start = textView.position(from: textView.beginningOfDocument, offset: oldRange.location),
              let end = textView.position(from: start, offset: oldRange.length),
              let range = textView.textRange(from: start, to: end)
        else { return false }

        let savedOffset = textView.contentOffset
        let savedSelection = textView.primarySelectedRange
        let delta = (replacement as NSString).length - oldRange.length

        isApplyingSessionEdit = true
        if !registerUndo { textView.undoManager?.disableUndoRegistration() }
        textView.replace(range, withText: replacement)
        if !registerUndo { textView.undoManager?.enableUndoRegistration() }
        isApplyingSessionEdit = false

        // 光标在改动之后的平移，在改动之内的落到替换段末尾
        func mapped(_ location: Int) -> Int {
            if location <= oldRange.location { return location }
            if location >= NSMaxRange(oldRange) { return location + delta }
            return oldRange.location + (replacement as NSString).length
        }
        let newStart = mapped(savedSelection.location)
        let newEnd = mapped(NSMaxRange(savedSelection))
        textView.primarySelectedRange = NSRange(location: newStart, length: max(0, newEnd - newStart))
        isProgrammaticScroll = true
        textView.setContentOffset(savedOffset, animated: false)
        isProgrammaticScroll = false
        handleTextDidChange(notifySession: false)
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
        onTopLineChanged = nil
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

    /// 截取纯编辑区画面。顶栏后面的留白（contentInset.top，顶缘虚化画在这里）和底栏后面的一截直接裁掉，卡片顶部不会出现模糊雾带。
    func capturePureContentSnapshot(_ quality: TabSnapshotQuality) -> TabContentSnapshot? {
        guard isViewLoaded else { return nil }
        return TabContentSnapshotter.capture(
            view,
            croppingTop: textView.frame.minY + textView.contentInset.top,
            bottom: max(0, view.bounds.maxY - textView.frame.maxY) + chromeBottomInset,
            quality: quality
        )
    }

    /// 当前视口顶部对应的 0 基源码行号（带小数插值，供预览双向同步滚动）。
    var currentTopLine: Double {
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager
        else { return 0 }
        let visibleTopY = textView.contentOffset.y + textView.adjustedContentInset.top - textView.textContainerInset.top
        if visibleTopY <= 0 { return 0 }

        let startLoc = layoutManager.textViewportLayoutController.viewportRange?.location
            ?? layoutManager.documentRange.location
        var matchedLine: Double?
        layoutManager.enumerateTextLayoutFragments(from: startLoc, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.maxY < visibleTopY { return true }
            let offset = contentManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
            let baseLine = Double(self.structureModule.lineIndex.zeroBasedLine(atUTF16Offset: offset))
            if frame.height > 0 {
                let fraction = min(1, max(0, (visibleTopY - frame.minY) / frame.height))
                matchedLine = baseLine + Double(fraction)
            } else {
                matchedLine = baseLine
            }
            return false
        }
        if let matchedLine { return matchedLine }

        let probePoint = CGPoint(x: max(1, textView.textContainerInset.left), y: max(0, visibleTopY))
        if let fragment = layoutManager.textLayoutFragment(for: probePoint) {
            let offset = contentManager.offset(from: layoutManager.documentRange.location, to: fragment.rangeInElement.location)
            return Double(structureModule.lineIndex.zeroBasedLine(atUTF16Offset: offset))
        }
        return 0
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
        guard isViewLoaded, let layoutManager = textView.textLayoutManager, let contentManager = layoutManager.textContentManager,
              let viewport = layoutManager.textViewportLayoutController.viewportRange
        else { return false }
        // 先按排过版的范围筛掉，插入点在很远的地方时不为了量它去排版
        let start = layoutManager.documentRange.location, offset = textView.primarySelectedRange.location
        guard offset >= contentManager.offset(from: start, to: viewport.location),
              offset <= contentManager.offset(from: start, to: viewport.endLocation),
              let position = textView.position(from: textView.beginningOfDocument, offset: offset)
        else { return false }
        // 光标露出一半以上才算：它比行高略高，整行被顶栏盖住时上下边还会差一点点
        let caret = textView.caretRect(for: position).midY - textView.contentOffset.y
        return caret > textView.adjustedContentInset.top
            && caret < textView.bounds.height - max(keyboardOverlapHeight, chromeBottomInset)
    }

    /// 并排时跟着预览滚：把源码第 line 行（带小数）放到视口顶端，是 `currentTopLine` 的反算。
    /// 和预览那一头（`GFMPreviewWebView.Coordinator.scrollToLine`）做的事一样：正在惯性滚动的先停下，
    /// 再滚到位；程序滚动不回报位置，不动插入点。
    func syncScroll(toTopLine line: Double) {
        guard isViewLoaded, !isTornDown, textView.bounds.height > 0, line.isFinite else { return }
        isProgrammaticScroll = true
        defer { isProgrammaticScroll = false }
        if textView.isDecelerating {
            textView.setContentOffset(textView.contentOffset, animated: false)
        }
        // TextKit 2 对视口外的段落高度是估算的：滚过去以后那一带真正排了版，目标段落的位置可能变，再对一次
        for _ in 0..<2 {
            guard let targetY = contentOffsetY(forTopLine: line) else { break }
            if abs(textView.contentOffset.y - targetY) < 0.5 { break }
            textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: targetY), animated: false)
            textView.layoutIfNeeded()
        }
    }

    /// 让源码第 line 行（带小数）落在视口顶端要用的 contentOffset.y。
    /// 换算和 `currentTopLine` 相反：可见区顶端（扣掉顶栏和正文上边距）= 这一行所在段落的顶 + 小数部分 × 段落高。
    private func contentOffsetY(forTopLine line: Double) -> CGFloat? {
        guard let storage = contentStorage, let layoutManager = textView.textLayoutManager else { return nil }
        let minY = -textView.adjustedContentInset.top
        let maxY = max(minY, textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom)
        // currentTopLine 在可见区还没越过正文上边距时一律报 0，反过来第 0 行就是滚到最顶上
        if line <= 0 { return minY }
        let maxLine = max(0, structureModule.lineIndex.lineCount - 1)
        let clampedLine = min(line, Double(maxLine))
        let baseLine = max(0, min(Int(clampedLine.rounded(.down)), maxLine))
        let fraction = CGFloat(max(0, clampedLine - Double(baseLine)))
        let offset = min(structureModule.lineIndex.utf16Offset(forZeroBasedLine: baseLine), textView.textStorage.length)
        guard let location = storage.location(storage.documentRange.location, offsetBy: offset),
              let fragment = layoutManager.textLayoutFragment(for: location)
        else { return nil }
        layoutManager.ensureLayout(for: fragment.rangeInElement)
        let frame = fragment.layoutFragmentFrame
        let visibleTopY = frame.minY + fraction * frame.height
        let y = visibleTopY - textView.adjustedContentInset.top + textView.textContainerInset.top
        return min(max(y, minY), maxY)
    }

    func updatePreferences(_ newPreferences: EditorPreferences) {
        guard newPreferences != preferences else { return }
        preferences = newPreferences
        guard isViewLoaded else { return }
        view.overrideUserInterfaceStyle = newPreferences.theme.uiStyle
        lineNumberModule.gutterView.overrideUserInterfaceStyle = newPreferences.theme.uiStyle
        updateContainerBackground()
        for module in modules {
            module.preferencesDidChange(newPreferences)
        }
        updateGutterWidth()
        needsLineNumberRefreshAfterLayout = true
        view.setNeedsLayout()
        textView.setNeedsDisplay()
    }

    /// 首次加载文档内容并可选恢复上次光标与滚动位置。
    func loadDocumentText(_ text: String, restoreCaret: Int?, restoreScrollY: CGFloat?) {
        loadViewIfNeeded()
        isProgrammaticReload = true
        // 先于 textView.text 赋值重建跨段代码块/公式块/YAML 索引，避免首屏段落首次生成时漏掉底色；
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
            pendingRestoreScrollY = restoreScrollY
        } else {
            needsLayoutSyncAfterLoad = false
            pendingRestoreScrollY = nil
            if let dist = restoreScrollY, dist > 0.5 {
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
        updateGutterWidth()
        formatBarModule.updateUndoRedoButtons()
    }

    /// 外部磁盘修改后重载文本，尽量维持当前滚动与光标位置。
    func reloadExternalText(_ text: String) {
        loadViewIfNeeded()
        let savedCaret = currentSelection.location
        let savedScrollDist = currentScrollDistanceFromTop
        loadDocumentText(text, restoreCaret: savedCaret, restoreScrollY: savedScrollDist)
    }

    /// 两阶段收敛跳转到指定 0 基行号：先让 TextKit 2 物化目标附近段落，再在视口估算稳定后精准贴齐顶部玻璃栏下方。
    func scrollToZeroBasedLine(_ line: Int, animated: Bool = false) {
        loadViewIfNeeded()
        let offset = structureModule.lineIndex.utf16Offset(forZeroBasedLine: max(0, line))
        let clamped = min(offset, textView.textStorage.length)
        textView.primarySelectedRange = NSRange(location: clamped, length: 0)

        isProgrammaticScroll = true
        textView.scrollRangeToVisible(NSRange(location: clamped, length: 0))
        textView.layoutIfNeeded()
        alignOffsetToTopOfViewport(utf16Offset: clamped, animated: false)
        isProgrammaticScroll = false

        settleJump(utf16Offset: clamped, remainingPasses: 2, animated: animated)
    }

    private func settleJump(utf16Offset: Int, remainingPasses: Int, animated: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isProgrammaticScroll = true
            let drift = self.alignOffsetToTopOfViewport(utf16Offset: utf16Offset, animated: animated && remainingPasses == 1)
            self.isProgrammaticScroll = false
            self.lineNumberModule.refreshFromCurrentViewport()
            if drift > 4, remainingPasses > 1 {
                self.settleJump(utf16Offset: utf16Offset, remainingPasses: remainingPasses - 1, animated: false)
            }
        }
    }

    @discardableResult
    private func alignOffsetToTopOfViewport(utf16Offset: Int, animated: Bool) -> CGFloat {
        guard let storage = contentStorage,
              let layoutManager = textView.textLayoutManager,
              let loc = storage.location(storage.documentRange.location, offsetBy: utf16Offset),
              let fragment = layoutManager.textLayoutFragment(for: loc)
        else { return 0 }
        layoutManager.ensureLayout(for: fragment.rangeInElement)
        let minY = -textView.adjustedContentInset.top
        let maxY = max(minY, textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom)
        let desiredY = fragment.layoutFragmentFrame.minY + textView.textContainerInset.top - textView.adjustedContentInset.top - 10
        let clampedY = min(max(desiredY, minY), maxY)
        let delta = abs(textView.contentOffset.y - clampedY)
        if delta > 1.5 {
            textView.setContentOffset(CGPoint(x: 0, y: clampedY), animated: animated)
            textView.layoutIfNeeded()
        }
        return delta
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
        textView.findInteraction?.presentFindNavigator(showingReplace: true)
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
        if editedMask.contains(.editedCharacters) { findModule.forgetResult() }
        structureModule.textStorageDidProcessEditing(editedMask: editedMask, range: editedRange, changeInLength: delta)
        if editedMask.contains(.editedCharacters) {
            clipboardModule.textStorageDidProcessEditing(range: editedRange, changeInLength: delta)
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
        listModule.shouldChangeText(in: ranges, replacementText: text)
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !isProgrammaticReload, !isApplyingSessionEdit else { return }
        handleTextDidChange()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        formatBarModule.updateUndoRedoButtons()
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
        guard !isProgrammaticReload && !isProgrammaticScroll else { return }
        onTopLineChanged?(currentTopLine)
        onScrollChromeUpdate?(ScrollChromeSample(.scrolled, scrollView: scrollView))
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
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
        structureModule.flushPendingRestyleIfNeeded()
        updateGutterWidth()
        lineNumberModule.refreshFromCurrentViewport()
        formatBarModule.updateUndoRedoButtons()
        clipboardModule.textDidChange()
        if notifySession {
            onUserTextEdit?()
        }
    }
}
