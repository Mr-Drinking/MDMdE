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
    private var modules: [EditorModule] = []

    /// 避免重载文档文本时把初始化写入当成用户编辑。
    private var isProgrammaticReload = false
    /// 避免大纲跳转或状态恢复的编程滚动误触 Safari 收起逻辑。
    private var isProgrammaticScroll = false
    /// 若文档在零宽离屏状态载入（例如十万字长文还在加载页），首次获得真实宽度时同步 TextKit 2 布局。
    private var needsLayoutSyncAfterLoad = false
    private var pendingRestoreScrollY: CGFloat?
    private var lastLayoutWidth: CGFloat = 0
    private var lastObservedScrollY: CGFloat = 0
    private var lastForegroundInterfaceStyle: UIUserInterfaceStyle = .unspecified

    /// 键盘占用的底部高度，用于更新滚动底部留白。
    private var keyboardOverlapHeight: CGFloat = 0
    /// 顶部与底部悬浮玻璃栏的额外留白（文字可流畅滚动到两道玻璃下方）。
    private var chromeTopInset: CGFloat = 0
    private var chromeBottomInset: CGFloat = 0
    /// 滚动条可移动区域的上下边距（上下控制栏收起后随之拉长）。
    private var scrollIndicatorTopInset: CGFloat = 0
    private var scrollIndicatorBottomInset: CGFloat = 0

    // 直接回调给 DocumentSession（不经通知中心）
    var onUserTextEdit: (() -> Void)?
    var onOpenLink: ((String) -> Void)?
    var onShowToast: ((String) -> Void)?
    var onSavePastedImage: ((UIImage) -> String?)?
    var onTopLineChanged: ((Double) -> Void)?
    var onScrollChromeUpdate: ((_ deltaY: CGFloat, _ isAtTop: Bool) -> Void)?
    var onKeyboardVisibilityChanged: ((Bool) -> Void)?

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
        observeKeyboardAndTraits()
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
        updateGutterWidth()
        updateReadingInsets()

        let currentWidth = textView.bounds.width
        guard currentWidth > 1 else { return }

        if needsLayoutSyncAfterLoad {
            needsLayoutSyncAfterLoad = false
            lastLayoutWidth = currentWidth
            performRealWidthLayoutSync()
        } else if abs(currentWidth - lastLayoutWidth) > 1 {
            lastLayoutWidth = currentWidth
            lineNumberModule.refreshFromCurrentViewport()
        }
    }

    // MARK: - 视图配置与模块装配

    private func configureTextView() {
        textView.delegate = self
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.spellCheckingType = .yes
        textView.autocorrectionType = .default
        // Markdown 源码不自动替换成弯引号和长破折号
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.isFindInteractionEnabled = true
        textView.writingToolsBehavior = .complete
        // iOS 27.1+ 默认 layoutMargins 为 0（AGENTS.md 已知的坑）
        textView.preservesSuperviewLayoutMargins = false
        // 全屏穿透滚动：顶部与底部悬浮玻璃栏（含安全区）由 chromeTopInset / chromeBottomInset 精确控制，顶部启用原生柔和边缘虚化
        textView.contentInsetAdjustmentBehavior = .never
        textView.topEdgeEffect.style = .soft

        contentStorage?.delegate = self
        assert(textView.textStorage.delegate == nil, "文本存储已有代理，避免静默覆盖")
        textView.textStorage.delegate = self
    }

    private func assembleModules() {
        structureModule = DocumentStructureModule(textView: textView)
        stylingModule = StylingModule(textView: textView, structure: structureModule, preferences: preferences)
        lineNumberModule = LineNumberModule(textView: textView, structure: structureModule, preferences: preferences)
        listModule = ListContinuationModule(textView: textView) { [weak self] in
            self?.handleTextDidChange()
        }
        formatBarModule = FormatBarModule(
            textView: textView,
            structure: structureModule,
            preferences: preferences,
            onSavePastedImage: { [weak self] image in self?.onSavePastedImage?(image) },
            onDidProgrammaticEdit: { [weak self] in self?.handleTextDidChange() },
            onShowToast: { [weak self] msg in self?.onShowToast?(msg) }
        )
        clipboardModule = ClipboardModule(
            textView: textView,
            preferences: preferences,
            onDidProgrammaticEdit: { [weak self] in self?.handleTextDidChange() },
            onShowToast: { [weak self] msg in self?.onShowToast?(msg) }
        )
        linkActionModule = LinkActionModule(
            structure: structureModule,
            onOpenLink: { [weak self] url in self?.onOpenLink?(url) },
            onCopyLink: { [weak self] url in self?.onShowToast?("已拷贝链接：\(url)") }
        )
        writingToolsModule = WritingToolsModule(structure: structureModule)

        modules = [
            structureModule,
            stylingModule,
            lineNumberModule,
            listModule,
            formatBarModule,
            clipboardModule,
            linkActionModule,
            writingToolsModule,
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

        view.addSubview(gutter)
        view.addSubview(textView)

        let widthConstraint = gutter.widthAnchor.constraint(equalToConstant: lineNumberModule.preferredWidth)
        gutterWidthConstraint = widthConstraint

        NSLayoutConstraint.activate([
            widthConstraint,
            gutter.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            gutter.topAnchor.constraint(equalTo: view.topAnchor),
            gutter.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            textView.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.topAnchor.constraint(equalTo: view.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func observeKeyboardAndTraits() {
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
        }

        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(handleKeyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleKeyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
        center.addObserver(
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

    @objc private func handleKeyboardWillChangeFrame(_ note: Notification) {
        let endFrame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        updateKeyboardOverlap(endFrameInScreen: endFrame)
    }

    @objc private func handleKeyboardWillHide(_ note: Notification) {
        keyboardOverlapHeight = 0
        updateReadingInsets()
        onKeyboardVisibilityChanged?(false)
    }

    private func updateKeyboardOverlap(endFrameInScreen: CGRect?) {
        guard let endFrame = endFrameInScreen, let window = view.window else {
            keyboardOverlapHeight = 0
            updateReadingInsets()
            onKeyboardVisibilityChanged?(false)
            return
        }
        let localFrame = view.convert(endFrame, from: window.coordinateSpace)
        let overlap = max(0, view.bounds.maxY - localFrame.minY)
        keyboardOverlapHeight = overlap
        updateReadingInsets()
        onKeyboardVisibilityChanged?(overlap > 60)
    }

    private func updateContainerBackground() {
        view.backgroundColor = EditorPreferences.editorBackgroundColor(usesOLEDBlack: preferences.usesOLEDBlack)
    }

    /// 宽屏行宽上限 + 顶部/底部悬浮玻璃栏穿透留白。
    private func updateReadingInsets() {
        let availableWidth = textView.bounds.width
        guard availableWidth > 0 else { return }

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
        let targetInset = UIEdgeInsets(top: 12, left: horizontalInset, bottom: bottomPadding, right: horizontalInset)
        if textView.textContainerInset != targetInset {
            textView.textContainerInset = targetInset
        }

        // 顶部悬浮地址栏留白通过 contentInset.top 实现，确保第 1 行起于玻璃栏下方，滚动时平滑穿透到玻璃栏后方
        let oldTopInset = textView.contentInset.top
        let wasAtTop = textView.contentOffset.y <= -oldTopInset + 4
        if abs(oldTopInset - chromeTopInset) > 0.5 {
            textView.contentInset.top = chromeTopInset
            if wasAtTop {
                isProgrammaticScroll = true
                textView.setContentOffset(CGPoint(x: 0, y: -chromeTopInset), animated: false)
                isProgrammaticScroll = false
                lastObservedScrollY = -chromeTopInset
            }
        }
        applyScrollIndicatorInsets()
        lineNumberModule.scrollViewDidScroll()
    }

    private func applyScrollIndicatorInsets() {
        let top = max(0, scrollIndicatorTopInset)
        let bottom = max(scrollIndicatorBottomInset, keyboardOverlapHeight)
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
        lastObservedScrollY = textView.contentOffset.y
        lineNumberModule.refreshFromCurrentViewport()
    }

    private func applyRestoredScrollY(_ distanceFromTop: CGFloat) {
        let minY = -textView.adjustedContentInset.top
        let maxY = max(minY, textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom)
        let targetY = minY + max(0, distanceFromTop)
        isProgrammaticScroll = true
        textView.setContentOffset(CGPoint(x: 0, y: min(max(targetY, minY), maxY)), animated: false)
        isProgrammaticScroll = false
        lastObservedScrollY = textView.contentOffset.y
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
        indicatorBottom: CGFloat? = nil
    ) {
        let targetIndTop = indicatorTop ?? top
        let targetIndBottom = indicatorBottom ?? bottom
        let chromeChanged = abs(chromeTopInset - top) > 0.5 || abs(chromeBottomInset - bottom) > 0.5
        let indicatorChanged = abs(scrollIndicatorTopInset - targetIndTop) > 0.5
            || abs(scrollIndicatorBottomInset - targetIndBottom) > 0.5
        guard chromeChanged || indicatorChanged else { return }
        chromeTopInset = top
        chromeBottomInset = bottom
        scrollIndicatorTopInset = targetIndTop
        scrollIndicatorBottomInset = targetIndBottom
        guard isViewLoaded else { return }
        if chromeChanged {
            updateReadingInsets()
            lineNumberModule.refreshFromCurrentViewport()
        } else {
            applyScrollIndicatorInsets()
        }
    }

    /// 退出或关闭 Markdown 文稿时将末尾换行归一化为单一尾换行，不打断当前滚动位置。
    func applyTrailingNewlineNormalization(_ normalized: String) {
        loadViewIfNeeded()
        guard normalized != currentText else { return }
        let savedOffset = textView.contentOffset
        let savedSelection = textView.primarySelectedRange
        isProgrammaticReload = true
        structureModule.resetIndex(for: normalized)
        textView.text = normalized
        for module in modules {
            module.documentDidReload()
        }
        isProgrammaticReload = false
        let newLen = textView.textStorage.length
        let clampedLoc = min(savedSelection.location, newLen)
        let clampedLen = min(savedSelection.length, newLen - clampedLoc)
        textView.primarySelectedRange = NSRange(location: clampedLoc, length: clampedLen)
        isProgrammaticScroll = true
        textView.setContentOffset(savedOffset, animated: false)
        isProgrammaticScroll = false
        lastObservedScrollY = textView.contentOffset.y
        updateGutterWidth()
        lineNumberModule.refreshFromCurrentViewport()
    }

    /// 截取纯编辑区截图（临时隐藏顶缘虚化遮罩，避免卡片顶部出现模糊雾带）。
    func capturePureContentSnapshot() -> UIImage? {
        guard isViewLoaded,
              view.window != nil,
              !view.isHidden,
              view.bounds.width > 40,
              view.bounds.height > 40
        else { return nil }
        let wasHidden = textView.topEdgeEffect.isHidden
        textView.topEdgeEffect.isHidden = true
        defer { textView.topEdgeEffect.isHidden = wasHidden }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(max(view.traitCollection.displayScale, 1.0), 2.0)
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds, format: format)
        return renderer.image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: !wasHidden)
        }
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
        updateReadingInsets()
        textView.setNeedsDisplay()
    }

    /// 首次加载文档内容并可选恢复上次光标与滚动位置。
    func loadDocumentText(_ text: String, restoreCaret: Int?, restoreScrollY: CGFloat?) {
        loadViewIfNeeded()
        isProgrammaticReload = true
        // 先于 textView.text 赋值重建跨段代码块/公式块/YAML 索引，避免首屏段落首次生成时漏掉底色
        structureModule.resetIndex(for: text)
        textView.text = text
        for module in modules {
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
                lastObservedScrollY = topEdge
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
            self.lastObservedScrollY = self.textView.contentOffset.y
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
        structureModule.textStorageDidProcessEditing(editedMask: editedMask, range: editedRange, changeInLength: delta)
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
        guard !isProgrammaticReload else { return }
        handleTextDidChange()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        formatBarModule.updateUndoRedoButtons()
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
        let y = scrollView.contentOffset.y
        let deltaY = y - lastObservedScrollY
        lastObservedScrollY = y

        guard !isProgrammaticReload && !isProgrammaticScroll else { return }
        onTopLineChanged?(currentTopLine)

        let topEdge = -scrollView.adjustedContentInset.top
        let isAtTop = y <= topEdge + 4
        let hasEnoughContentToCollapse = scrollView.contentSize.height + chromeTopInset > scrollView.bounds.height + 24
        if isAtTop {
            onScrollChromeUpdate?(deltaY, true)
        } else if hasEnoughContentToCollapse && (scrollView.isDragging || scrollView.isDecelerating) {
            onScrollChromeUpdate?(deltaY, false)
        }
    }

    private func handleTextDidChange() {
        structureModule.flushPendingRestyleIfNeeded()
        updateGutterWidth()
        lineNumberModule.refreshFromCurrentViewport()
        formatBarModule.updateUndoRedoButtons()
        onUserTextEdit?()
    }
}
