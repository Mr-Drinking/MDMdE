// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 格式栏与智能粘贴模块（ADR-012）：
//   · 键盘上方三段式原生 Liquid Glass 悬浮条：左侧「撤销、重做」胶囊 + 中间可横向滑动的格式胶囊 + 右侧「隐藏键盘」圆钮
//     （接着实体键盘时右侧是着色的「完成」对勾）；
//     按钮点按区 44×44pt，条高不变，符号跟随系统字号放大到放得下为止，再大的长按看大内容查看器；宽屏（iPad）中间胶囊按内容收拢居中，屏幕键盘自带快捷栏时只留它；
//   · iPad 接着实体键盘时收走系统快捷栏，只留斟酌自己的这条；
//   · 输入法组字中、光标在代码块或 YAML 头里时格式按钮不可用（不把拼音包进标记，不改写代码）；
//   · 格式按钮全部调用 MarkdownCore.FormatToggle（读取 DocumentStructureModule 的结构层，支持切换去除、中文标点改插 HTML、互斥块级切换、保留表格光标格）；
//   · 点击表格按钮弹出原生行列选择器（支持交互式网格与微调步进器新建任意行列数表格；光标已在表格内时额外提供一键对齐）；
//   · 接管粘贴：选中文字粘贴网址、「拷贝路径」拷的路径，变成 `[选中的文字](地址)`；路径粘进链接的地址里，写成链接认的（`FormatToggle.pasteLink`）。

import GameController
import MarkdownCore
import UIKit

extension Notification.Name {
    /// 编辑器的格式条进出屏幕：object 是文本视图，userInfo["onScreen"] 是 Bool。收起时等动画放完、从窗口里拿掉才发。
    /// 窄屏常驻面板等它完全退下再出来：接着实体键盘时系统不发键盘通知，只能靠这个（WorkspaceShell）
    static let editorFormatBarDidChangeVisibility = Notification.Name("MDMdE.editorFormatBarDidChangeVisibility")
}

final class FormatBarModule: NSObject, EditorModule, UIPopoverPresentationControllerDelegate {
    private unowned let textView: EditorTextView
    private unowned let structure: DocumentStructureModule
    /// 正在写的是哪一篇，写给人看的：拷的路径也是，粘进图片地址里要换成相对的。
    private let shownPath: () -> ShownPath?
    private let onDidProgrammaticEdit: () -> Void
    private let isHardwareKeyboardConnected: () -> Bool

    private var theme: AppTheme
    private var accessoryBar: FormatAccessoryBar?
    private weak var undoButton: UIButton?
    private weak var redoButton: UIButton?
    private weak var tableButton: UIButton?
    private weak var dismissButton: UIButton?
    /// 接没接实体键盘，还没查过时为 nil。
    private var hasHardwareKeyboard: Bool?
    /// 收走以前系统快捷栏里的按钮，拔掉实体键盘时放回去。
    private var systemShortcuts: (leading: [UIBarButtonItemGroup], trailing: [UIBarButtonItemGroup])?
    private var hardwareKeyboardObservers: [NSObjectProtocol] = []
    /// 受组字与代码块状态影响的格式按钮（撤销、重做、查找、隐藏键盘不在其中）。
    private var formatButtons: [UIButton] = []
    private var lastUndoState: (Bool, Bool)?
    private var lastFormatEnabled: Bool?

    init(
        textView: EditorTextView,
        structure: DocumentStructureModule,
        preferences: EditorPreferences,
        shownPath: @escaping () -> ShownPath?,
        isHardwareKeyboardConnected: @escaping () -> Bool = { GCKeyboard.coalesced != nil },
        onDidProgrammaticEdit: @escaping () -> Void
    ) {
        self.textView = textView
        self.structure = structure
        self.theme = preferences.theme
        self.shownPath = shownPath
        self.isHardwareKeyboardConnected = isHardwareKeyboardConnected
        self.onDidProgrammaticEdit = onDidProgrammaticEdit
        super.init()
    }

    func install() {
        let bar = buildAccessoryBar()
        bar.overrideUserInterfaceStyle = theme.uiStyle
        accessoryBar = bar
        bar.onWindowChange = { [weak self] onScreen in
            self?.postVisibility(onScreen: onScreen)
        }
        textView.inputAccessoryView = bar
        textView.onCustomPaste = { [weak self] in
            self?.handleCustomPaste() ?? false
        }
        // 接没接实体键盘：开始编辑时、键盘接上或拔掉时各查一次（App 刚启动时 GameController 可能还没发现键盘）
        hardwareKeyboardObservers = [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkHardwareKeyboard() }
            }
        }
        hardwareKeyboardObservers.append(
            NotificationCenter.default.addObserver(
                forName: UITextView.textDidBeginEditingNotification,
                object: textView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkHardwareKeyboard() }
            }
        )
        checkHardwareKeyboard()
        updateUndoRedoButtons()
    }

    /// 格式条右端的按钮：平时是「隐藏键盘」；接着实体键盘时屏幕键盘不出来，「隐藏键盘」说不通，
    /// 换成「完成」（对勾，同「备忘录」，作者定，2026-12-10），点了一样结束编辑。
    /// 用 GameController 查有没有接键盘：这时系统不发键盘位置的通知（iOS 27.2 模拟器关掉屏幕键盘后实测），没法按键盘高度判断。
    private func checkHardwareKeyboard() {
        let usesDone = isHardwareKeyboardConnected()
        guard usesDone != hasHardwareKeyboard, let button = dismissButton else { return }
        hasHardwareKeyboard = usesDone
        let symbol = usesDone ? "checkmark" : "keyboard.chevron.compact.down"
        let label = usesDone ? "完成" : "隐藏键盘"
        var config = button.configuration
        config?.image = UIImage(systemName: symbol)
        config?.baseForegroundColor = usesDone ? .white : .label
        button.configuration = config
        // 键盘这个符号宽，再大就伸出圆钮
        button.maximumContentSizeCategory = usesDone ? nil : .extraLarge
        button.accessibilityLabel = label
        button.largeContentTitle = label
        button.largeContentImage = UIImage(systemName: symbol)
        accessoryBar?.setHasHardwareKeyboard(usesDone)
        setSystemShortcuts(hidden: usesDone)
    }

    /// iPad 接着实体键盘时，屏幕底下还有系统的一条快捷栏（B、I、U、听写……），格式条叠在它上面，被顶离底边，它时有时无，
    /// 格式条就跟着上下动。收走它，撤销、重做、「完成」由格式条自己给。用屏幕键盘时它是键盘的最上面一排，留着。iPhone 没有这一条。
    private func setSystemShortcuts(hidden: Bool) {
        let shortcuts = textView.inputAssistantItem
        if hidden, systemShortcuts == nil {
            systemShortcuts = (shortcuts.leadingBarButtonGroups, shortcuts.trailingBarButtonGroups)
            shortcuts.leadingBarButtonGroups = []
            shortcuts.trailingBarButtonGroups = []
        } else if !hidden, let saved = systemShortcuts {
            systemShortcuts = nil
            shortcuts.leadingBarButtonGroups = saved.leading
            shortcuts.trailingBarButtonGroups = saved.trailing
        } else {
            return
        }
        // 编辑到一半接上、拔掉键盘，要重新载入才换。组着字时不打断，下次开始编辑自然就换了
        if textView.isFirstResponder, textView.markedTextRange == nil { textView.reloadInputViews() }
    }

    func preferencesDidChange(_ preferences: EditorPreferences) {
        guard preferences.theme != theme else { return }
        theme = preferences.theme
        accessoryBar?.overrideUserInterfaceStyle = theme.uiStyle
        if textView.isFirstResponder {
            textView.reloadInputViews()
        }
    }

    func teardown() {
        hardwareKeyboardObservers.forEach { NotificationCenter.default.removeObserver($0) }
        hardwareKeyboardObservers = []
        // 拆除时格式栏可能还挂在键盘上面，它之后离开窗口的回调找不到已经释放的模块，「收起」就丢了，
        // WorkspaceShell 的 formatBarEditor 一直留着，窄屏底部常驻面板回不来（修复重构计划 2B）。
        // 先断开回调，还在屏幕上就当场补发一次「收起」
        if let bar = accessoryBar {
            bar.onWindowChange = nil
            if bar.window != nil { postVisibility(onScreen: false) }
        }
        textView.inputAccessoryView = nil
        if let saved = systemShortcuts {
            textView.inputAssistantItem.leadingBarButtonGroups = saved.leading
            textView.inputAssistantItem.trailingBarButtonGroups = saved.trailing
            systemShortcuts = nil
        }
        textView.onCustomPaste = nil
        accessoryBar = nil
        formatButtons = []
    }

    private func postVisibility(onScreen: Bool) {
        NotificationCenter.default.post(
            name: .editorFormatBarDidChangeVisibility,
            object: textView,
            userInfo: ["onScreen": onScreen]
        )
    }

    /// 撤销、重做与格式按钮的可用状态；只在状态真的变化时才重设按钮配置（每次击键都会调用）。
    func updateUndoRedoButtons() {
        let canMutate = textView.isEditable && textView.composedRange == nil
        let canUndo = canMutate && (textView.undoManager?.canUndo ?? false)
        let canRedo = canMutate && (textView.undoManager?.canRedo ?? false)
        if lastUndoState.map({ $0 != (canUndo, canRedo) }) ?? true {
            lastUndoState = (canUndo, canRedo)
            applyEnabledAppearance(undoButton, enabled: canUndo)
            applyEnabledAppearance(redoButton, enabled: canRedo)
        }
        let formatEnabled = isFormattingAllowed
        if lastFormatEnabled != formatEnabled {
            lastFormatEnabled = formatEnabled
            for button in formatButtons {
                applyEnabledAppearance(button, enabled: formatEnabled)
            }
        }
    }

    /// 组字中不动文本；光标在代码块或 YAML 头里时不套 Markdown 标记（审计第十节第 4 部分）。
    /// 文末已闭合块之后换行得到的新空行允许套格式，但未闭合的围栏/公式块仍保持禁用。
    var isFormattingAllowed: Bool {
        guard textView.isEditable, textView.composedRange == nil else { return false }
        let location = textView.primarySelectedRange.location
        let length = textView.textStorage.length
        guard length > 0 else { return true }
        if location >= length {
            let lastUnit = (textView.textStorage.string as NSString).character(at: length - 1)
            if lastUnit == 0x0A || lastUnit == 0x0D {
                return !structure.index.codeBlocks.isUnclosedAtEnd
            }
        }
        let probe = min(location, length - 1)
        return !structure.index.codeBlocks.isCode(at: probe)
    }

    private func applyEnabledAppearance(_ button: UIButton?, enabled: Bool) {
        guard let button else { return }
        button.isEnabled = enabled
        var config = button.configuration
        config?.baseForegroundColor = enabled ? .label : .tertiaryLabel
        button.configuration = config
    }

    // MARK: - 键盘上方三段式原生 Liquid Glass 悬浮格式条

    private func buildAccessoryBar() -> FormatAccessoryBar {
        let undoBtn = makeBarButton(symbol: "arrow.uturn.backward", label: "撤销") { [weak self] in
            guard let self, self.textView.isEditable, self.textView.composedRange == nil else { return }
            self.textView.undoManager?.undo()
            self.onDidProgrammaticEdit()
            self.updateUndoRedoButtons()
        }
        let redoBtn = makeBarButton(symbol: "arrow.uturn.forward", label: "重做") { [weak self] in
            guard let self, self.textView.isEditable, self.textView.composedRange == nil else { return }
            self.textView.undoManager?.redo()
            self.onDidProgrammaticEdit()
            self.updateUndoRedoButtons()
        }
        undoButton = undoBtn
        redoButton = redoBtn

        let tblBtn = makeBarButton(symbol: "tablecells", label: "表格") { [weak self] in
            self?.presentTablePicker()
        }
        tableButton = tblBtn

        // 按使用频率排序：放大后竖屏一屏只露四五个按钮
        let bold = makeBarButton(symbol: "bold", label: "粗体") { [weak self] in self?.toggleInline(.strong) }
        let heading = makeBarButton(symbol: "number", label: "标题") { [weak self] in self?.cycleHeading() }
        let bullet = makeBarButton(symbol: "list.bullet", label: "项目符号列表") { [weak self] in self?.cycleBullet() }
        let checklist = makeBarButton(symbol: "checklist", label: "核对清单") { [weak self] in self?.toggleBlock(.taskList) }
        let italic = makeBarButton(symbol: "italic", label: "斜体") { [weak self] in self?.toggleInline(.emphasis) }
        let link = makeBarButton(symbol: "link", label: "添加链接") { [weak self] in self?.insertLinkTemplate() }
        let quote = makeBarButton(symbol: "text.quote", label: "引用") { [weak self] in self?.toggleBlock(.blockquote) }
        let strike = makeBarButton(symbol: "strikethrough", label: "删除线") { [weak self] in self?.toggleInline(.strikethrough) }
        let code = makeBarButton(symbol: "chevron.left.forwardslash.chevron.right", label: "行内代码") { [weak self] in self?.toggleInlineCode() }
        let find = makeBarButton(symbol: "magnifyingglass", label: "查找和替换") { [weak self] in
            guard let self else { return }
            // 查找界面出来前先收起表格选择器之类的弹窗
            self.hostingViewController()?.presentedViewController?.dismiss(animated: false)
            self.textView.findModule?.present()
        }
        formatButtons = [bold, heading, bullet, checklist, italic, link, quote, strike, code, tblBtn]

        let dismissBtn = makeBarButton(symbol: "keyboard.chevron.compact.down", label: "隐藏键盘") { [weak self] in
            self?.textView.resignFirstResponder()
        }
        dismissButton = dismissBtn

        return FormatAccessoryBar(
            leadingButtons: [undoBtn, redoBtn],
            formatItems: [bold, heading, bullet, checklist, italic, link, makeDivider(), quote, strike, code, tblBtn, find],
            trailingButton: dismissBtn
        )
    }

    private func makeBarButton(
        symbol: String,
        label: String,
        action: @escaping () -> Void
    ) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.baseForegroundColor = .label
        config.contentInsets = .zero
        config.image = UIImage(systemName: symbol)
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.textView.discardPrediction()
            action()
        })
        // 符号跟随系统字号，封顶在格式条上统一设（FormatAccessoryBar）。大小在这里按按钮此刻的字号算：
        // 配置里写文字样式的话，开着的时候改字号，配置没变，按钮不重画
        button.configurationUpdateHandler = { [weak self] button in
            let size = UIFont.preferredFont(forTextStyle: .body, compatibleWith: button.traitCollection).pointSize
            // 「完成」的对勾加粗一档，同系统的完成按钮
            let isDone = button === self?.dismissButton && self?.hasHardwareKeyboard == true
            button.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: size, weight: isDone ? .semibold : .regular, scale: .large)
        }
        button.accessibilityLabel = label
        button.showsLargeContentViewer = true
        button.largeContentTitle = label
        button.largeContentImage = UIImage(systemName: symbol)
        button.addInteraction(UILargeContentViewerInteraction())
        // 放不下时中间那段横着滑，不把宽的符号压窄
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
        return button
    }

    private func makeDivider() -> UIView {
        let view = UIView()
        view.backgroundColor = .separator
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 0.5),
            view.heightAnchor.constraint(equalToConstant: 20),
        ])
        return view
    }

    // MARK: - 格式切换操作

    /// 外接键盘 ⌘B。
    func toggleBoldface() {
        textView.discardPrediction()
        guard isFormattingAllowed else { return }
        toggleInline(.strong)
    }

    /// 外接键盘 ⌘I。
    func toggleItalics() {
        textView.discardPrediction()
        guard isFormattingAllowed else { return }
        toggleInline(.emphasis)
    }

    private func currentParagraph() -> (range: NSRange, text: String, localSelection: NSRange)? {
        guard isFormattingAllowed else { return nil }
        let selection = textView.primarySelectedRange
        let fullText = textView.textStorage.string as NSString
        let paraRange = fullText.paragraphRange(for: NSRange(location: min(selection.location, fullText.length), length: 0))
        // 不用 NSIntersectionRange：文末无尾换行且光标在 NSMaxRange(paraRange) 时，NSIntersectionRange 会返回 {0, 0} 把光标甩回行首
        let paraStart = paraRange.location
        let paraEnd = NSMaxRange(paraRange)
        let clampedStart = min(max(selection.location, paraStart), paraEnd)
        let clampedEnd = min(max(NSMaxRange(selection), clampedStart), paraEnd)
        let localSel = NSRange(location: clampedStart - paraStart, length: clampedEnd - clampedStart)
        return (paraRange, fullText.substring(with: paraRange), localSel)
    }

    private func toggleInline(_ marker: InlineMarker) {
        guard isFormattingAllowed, let edit = FormatToggle.toggleInline(marker, selection: textView.primarySelectedRange, in: structure.index) else { return }
        applyDocumentEdit(edit)
    }

    private func toggleInlineCode() {
        guard let para = currentParagraph() else { return }
        let parsed = structure.parsedParagraph(text: para.text, at: para.range.location)
        let edit = FormatToggle.toggleInlineCode(in: para.text, selection: para.localSelection, parsed: parsed)
        applyLocalEdit(edit, paragraphOffset: para.range.location)
    }

    /// 标题循环：正文 → H1 → H2 → H3 → H4 → 正文（作者定：保持轻点循环，循环到 H4）。
    private func cycleHeading() {
        guard let para = currentParagraph() else { return }
        let edit = FormatToggle.cycleHeading(in: para.text, selection: para.localSelection, maxLevel: 4)
        applyLocalEdit(edit, paragraphOffset: para.range.location)
    }

    /// 项目符号循环：正文 → 一级 → 二级 → 正文（作者定，最多两级）。
    private func cycleBullet() {
        guard isFormattingAllowed else { return }
        applyDocumentEdit(ListEditing.cycleBullet(in: textView.textStorage.string as NSString, selection: textView.primarySelectedRange))
    }

    private func toggleBlock(_ style: BlockFormatStyle) {
        guard let para = currentParagraph() else { return }
        let edit = FormatToggle.toggleBlock(style, in: para.text, selection: para.localSelection)
        applyLocalEdit(edit, paragraphOffset: para.range.location)
    }

    /// 插入链接。已经在链接里的只挪插入点：写完文字再点一下就到圆括号里，接着打 `./` 列出文件；选好了再点一下，到链接后面接着写。
    private func insertLinkTemplate() {
        guard isFormattingAllowed else { return }
        guard let edit = FormatToggle.insertLink(selection: textView.primarySelectedRange, in: structure.index) else { return }
        guard edit.replacement.isEmpty else { return applyDocumentEdit(edit) }
        // 字没变，不当成改过
        textView.primarySelectedRange = edit.newSelection
        if let caret = textView.selectedTextRange?.end { textView.scrollRectToVisible(textView.caretRect(for: caret), animated: true) }
    }

    // MARK: - 表格新建（选行列数）与对齐弹窗

    private func presentTablePicker() {
        guard isFormattingAllowed, let host = hostingViewController() else { return }
        if host.presentedViewController != nil { return }
        textView.linkCompletion?.close()

        let fullText = textView.textStorage.string
        let caret = textView.primarySelectedRange.location
        let insideTable = FormatToggle.isCursorInsideTable(in: fullText, caretOffset: caret)

        let picker = TablePickerViewController(
            canAlignCurrentTable: insideTable,
            onInsert: { [weak self] rows, cols in
                // 选行列数的这一会儿，灰字预测可能又冒出来了
                self?.textView.discardPrediction()
                guard let self, self.isFormattingAllowed else { return }
                let edit = FormatToggle.insertTable(
                    rows: rows,
                    columns: cols,
                    in: self.textView.textStorage.string,
                    selection: self.textView.primarySelectedRange
                )
                self.applyDocumentEdit(edit)
                self.textView.becomeFirstResponder()
            },
            onAlignCurrentTable: { [weak self] in
                self?.textView.discardPrediction()
                guard let self, self.isFormattingAllowed else { return }
                self.alignTable()
                self.textView.becomeFirstResponder()
            }
        )
        picker.modalPresentationStyle = .popover
        if let popover = picker.popoverPresentationController {
            popover.delegate = self
            popover.permittedArrowDirections = [.down, .up]
            popover.sourceView = host.view
            if let button = tableButton, let btnWindow = button.window, let hostWindow = host.view.window {
                let rectInBtnWindow = button.convert(button.bounds, to: btnWindow)
                let rectInHostWindow = hostWindow.convert(rectInBtnWindow, from: btnWindow)
                let rectInHostView = host.view.convert(rectInHostWindow, from: hostWindow)
                let clampedX = min(max(24, rectInHostView.midX), max(24, host.view.bounds.width - 24))
                let clampedY = min(max(60, rectInHostView.minY), max(60, host.view.bounds.height - 60))
                popover.sourceRect = CGRect(x: clampedX - 18, y: clampedY, width: 36, height: 36)
            } else {
                popover.sourceRect = CGRect(x: host.view.bounds.midX - 18, y: host.view.bounds.midY, width: 36, height: 36)
            }
        }
        host.present(picker, animated: true)
    }

    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }

    private func hostingViewController() -> UIViewController? {
        var responder: UIResponder? = textView
        while let current = responder {
            if let vc = current as? UIViewController {
                return vc
            }
            responder = current.next
        }
        return nil
    }

    private func alignTable() {
        let fullText = textView.textStorage.string
        let caret = textView.primarySelectedRange.location
        guard let edit = FormatToggle.formatTablePreservingCaret(in: fullText, caretOffset: caret) else {
            return
        }
        applyDocumentEdit(edit)
    }

    // MARK: - 粘贴网址、路径时写成链接

    private func handleCustomPaste() -> Bool {
        let board = UIPasteboard.general, selection = textView.primarySelectedRange
        // 网页图片往往同时携带图片地址；剪贴板里有图片时交给 ClipboardModule 按图片处理（与 PasteContentRule 一致）
        guard isFormattingAllowed, textView.selectedRanges.count == 1, !board.hasImages else { return false }
        // 网址在哪儿都照原样写，没有选中字就不用读
        guard let address = CopiedPath.address ?? (selection.length > 0 ? board.string.flatMap(FormatToggle.webAddress) : nil),
              let document = shownPath(),
              let edit = FormatToggle.pasteLink(to: address, replacing: selection, in: structure.index, of: document)
        else { return false }
        applyDocumentEdit(edit)
        return true
    }

    // MARK: - 通过 UITextInput 替换（自然进入撤销栈）

    private func applyLocalEdit(_ edit: FormatEdit, paragraphOffset: Int) {
        let docEdit = FormatEdit(
            replaceRange: NSRange(location: paragraphOffset + edit.replaceRange.location, length: edit.replaceRange.length),
            replacement: edit.replacement,
            newSelection: NSRange(location: paragraphOffset + edit.newSelection.location, length: edit.newSelection.length)
        )
        applyDocumentEdit(docEdit)
    }

    private func applyDocumentEdit(_ edit: FormatEdit) {
        guard let start = textView.position(from: textView.beginningOfDocument, offset: edit.replaceRange.location),
              let end = textView.position(from: start, offset: edit.replaceRange.length),
              let textRange = textView.textRange(from: start, to: end)
        else { return }
        textView.replace(textRange, withText: edit.replacement)
        textView.primarySelectedRange = edit.newSelection
        onDidProgrammaticEdit()
        updateUndoRedoButtons()
    }
}

// MARK: - 格式条视图（按尺寸类决定是否显示撤销、重做与隐藏键盘）

private final class FormatAccessoryBar: UIInputView {
    private let undoRedoPill: UIVisualEffectView
    private let mainPill: UIVisualEffectView
    private let dismissPill: UIVisualEffectView
    private let stack = UIStackView()
    private let scroll = UIScrollView()
    private var fullWidthConstraints: [NSLayoutConstraint] = []
    private var compactCenteredConstraints: [NSLayoutConstraint] = []
    /// 宽屏上左右两个胶囊也在时
    private var sidePillsConstraints: [NSLayoutConstraint] = []
    private var hasHardwareKeyboard = false
    /// 格式条进出键盘窗口时调用（true = 进来）。收起时等动画放完、从窗口里拿掉才调用
    var onWindowChange: ((Bool) -> Void)?

    init(leadingButtons: [UIButton], formatItems: [UIView], trailingButton: UIButton) {
        func glass() -> UIVisualEffectView {
            let effect = UIGlassEffect(style: .regular)
            effect.isInteractive = true
            let view = UIVisualEffectView(effect: effect)
            view.cornerConfiguration = .capsule()
            view.translatesAutoresizingMaskIntoConstraints = false
            return view
        }
        undoRedoPill = glass()
        mainPill = glass()
        dismissPill = glass()
        super.init(frame: CGRect(x: 0, y: 0, width: 375, height: 60), inputViewStyle: .default)
        allowsSelfSizing = true
        // 条高不随字号变，再大一档符号就高过44pt的按钮，上下被切掉
        maximumContentSizeCategory = .extraExtraExtraLarge
        backgroundColor = .clear

        let containerEffect = UIGlassContainerEffect()
        containerEffect.spacing = 8
        let glassContainer = UIVisualEffectView(effect: containerEffect)
        glassContainer.translatesAutoresizingMaskIntoConstraints = false

        let undoRedoStack = UIStackView(arrangedSubviews: leadingButtons)
        undoRedoStack.axis = .horizontal
        undoRedoStack.alignment = .center
        undoRedoStack.translatesAutoresizingMaskIntoConstraints = false
        undoRedoPill.contentView.addSubview(undoRedoStack)

        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        for item in formatItems {
            stack.addArrangedSubview(item)
        }
        scroll.addSubview(stack)
        mainPill.contentView.addSubview(scroll)

        trailingButton.translatesAutoresizingMaskIntoConstraints = false
        dismissPill.contentView.addSubview(trailingButton)

        glassContainer.contentView.addSubview(undoRedoPill)
        glassContainer.contentView.addSubview(mainPill)
        glassContainer.contentView.addSubview(dismissPill)
        addSubview(glassContainer)

        let content = glassContainer.contentView
        let height = heightAnchor.constraint(equalToConstant: 60)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height,

            glassContainer.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 10),
            glassContainer.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -10),
            glassContainer.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            glassContainer.heightAnchor.constraint(equalToConstant: 48),
            glassContainer.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),

            undoRedoPill.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            undoRedoPill.heightAnchor.constraint(equalToConstant: 48),

            undoRedoStack.leadingAnchor.constraint(equalTo: undoRedoPill.contentView.leadingAnchor, constant: 2),
            undoRedoStack.trailingAnchor.constraint(equalTo: undoRedoPill.contentView.trailingAnchor, constant: -2),
            undoRedoStack.centerYAnchor.constraint(equalTo: undoRedoPill.contentView.centerYAnchor),

            mainPill.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            mainPill.heightAnchor.constraint(equalToConstant: 48),

            scroll.leadingAnchor.constraint(equalTo: mainPill.contentView.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: mainPill.contentView.trailingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: mainPill.contentView.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: mainPill.contentView.bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.frameLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.frameLayoutGuide.bottomAnchor),

            dismissPill.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            dismissPill.widthAnchor.constraint(equalToConstant: 48),
            dismissPill.heightAnchor.constraint(equalToConstant: 48),

            trailingButton.centerXAnchor.constraint(equalTo: dismissPill.contentView.centerXAnchor),
            trailingButton.centerYAnchor.constraint(equalTo: dismissPill.contentView.centerYAnchor),
        ])

        // 窄屏：左右两个胶囊贴着两边，中间胶囊拉满
        fullWidthConstraints = [
            undoRedoPill.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            dismissPill.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            mainPill.leadingAnchor.constraint(equalTo: undoRedoPill.trailingAnchor, constant: 8),
            mainPill.trailingAnchor.constraint(equalTo: dismissPill.leadingAnchor, constant: -8),
        ]
        // 宽屏：中间胶囊按内容收拢后居中，左右两个挨着它，三个排成一簇：放到两头的话，一个压在边栏上，一个压着窗口的调整手柄。
        // 窗口窄了先往一边挪，再把中间的变窄
        let fitWidth = mainPill.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: 8)
        fitWidth.priority = .defaultHigh
        let center = mainPill.centerXAnchor.constraint(equalTo: content.centerXAnchor)
        center.priority = .defaultHigh - 1
        sidePillsConstraints = [
            undoRedoPill.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor),
            undoRedoPill.trailingAnchor.constraint(equalTo: mainPill.leadingAnchor, constant: -8),
            dismissPill.leadingAnchor.constraint(equalTo: mainPill.trailingAnchor, constant: 8),
            dismissPill.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor),
        ]
        compactCenteredConstraints = [
            // 接着实体键盘时它就在屏幕底边，居中的胶囊正对着主屏指示条，让到指示条上面
            glassContainer.bottomAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.bottomAnchor),
            center,
            mainPill.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor),
            fitWidth,
        ]

        registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) { (self: FormatAccessoryBar, _) in
            self.applyLayoutForCurrentTraits()
        }
        applyLayoutForCurrentTraits()
    }

    required init?(coder: NSCoder) {
        fatalError("不从 nib 加载")
    }

    /// 「完成」用着色的玻璃（同系统的突出样式按钮），「隐藏键盘」用普通玻璃。
    func setHasHardwareKeyboard(_ connected: Bool) {
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        effect.tintColor = connected ? .tintColor : nil
        dismissPill.effect = effect
        hasHardwareKeyboard = connected
        applyLayoutForCurrentTraits()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?(window != nil)
    }

    /// 横竖都是常规尺寸类时（iPad 全屏或宽窗口）屏幕键盘带快捷栏，撤销、重做、隐藏键盘它都有，不重复；接着实体键盘时没有它
    /// （`FormatBarModule.setSystemShortcuts`）。iPhone 横屏宽度虽是常规，但键盘没有快捷栏，仍显示全部按钮。
    private func applyLayoutForCurrentTraits() {
        let isWide = traitCollection.horizontalSizeClass == .regular && traitCollection.verticalSizeClass == .regular
        let showsSidePills = !isWide || hasHardwareKeyboard
        undoRedoPill.isHidden = !showsSidePills
        dismissPill.isHidden = !showsSidePills
        NSLayoutConstraint.deactivate(fullWidthConstraints + compactCenteredConstraints + sidePillsConstraints)
        NSLayoutConstraint.activate(
            isWide ? compactCenteredConstraints + (showsSidePills ? sidePillsConstraints : []) : fullWidthConstraints
        )
    }
}

// MARK: - 原生表格行列数选择器弹窗（交互网格 + 行列微调 + 可选对齐当前表格）

private final class TablePickerViewController: UIViewController {
    private let canAlignCurrentTable: Bool
    private let onInsert: (_ rows: Int, _ columns: Int) -> Void
    private let onAlignCurrentTable: () -> Void

    private var selectedRows = 3
    private var selectedCols = 3
    private let gridRows = 5
    private let gridCols = 6

    private var cellViews: [[UIView]] = []
    private let gridContainer = UIView()
    private let titleLabel = UILabel()
    private let colsValueLabel = UILabel()
    private let rowsValueLabel = UILabel()
    private let colsStepper = UIStepper()
    private let rowsStepper = UIStepper()
    private let insertButton = UIButton(configuration: .filled())
    private var alignButton: UIButton?
    private var stepperRows: [UIStackView] = []

    init(
        canAlignCurrentTable: Bool,
        onInsert: @escaping (_ rows: Int, _ columns: Int) -> Void,
        onAlignCurrentTable: @escaping () -> Void
    ) {
        self.canAlignCurrentTable = canAlignCurrentTable
        self.onInsert = onInsert
        self.onAlignCurrentTable = onAlignCurrentTable
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 280, height: canAlignCurrentTable ? 372 : 320)
    }

    private let scrollView = UIScrollView()
    private let rootStack = UIStackView()

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 不写死高度：按内容算；横屏高度不够时外层可以滚动，步进器和插入按钮不会被挤掉（审计第二节第 5 条）
        let fitting = rootStack.systemLayoutSizeFitting(
            CGSize(width: 280 - 28, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        let target = CGSize(width: 280, height: ceil(fitting.height + 28))
        if abs(preferredContentSize.height - target.height) > 1 {
            preferredContentSize = target
        }
    }

    required init?(coder: NSCoder) {
        fatalError("不从 nib 加载")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        buildUI()
        refreshSelectionUI()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: TablePickerViewController, _) in
            self.arrangeForTextSize()
        }
        arrangeForTextSize()
    }

    /// 辅助功能的大字号下步进器那行放不下，名称单占一行，数字和步进器在它下面；「对齐当前表格」不带图标，宽度都给字。
    private func arrangeForTextSize() {
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        for row in stepperRows {
            row.axis = isLarge ? .vertical : .horizontal
            row.alignment = isLarge ? .fill : .center
        }
        alignButton?.configuration?.image = isLarge ? nil : UIImage(systemName: "text.alignleft")
        // 开着的时候改字号，按钮的字当场变，高度却停在上一档
        for button in [alignButton, insertButton] { button?.invalidateIntrinsicContentSize() }
    }

    private func buildUI() {
        rootStack.axis = .vertical
        rootStack.spacing = 10
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = false
        view.addSubview(scrollView)
        scrollView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            rootStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 14),
            rootStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -14),
            rootStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 14),
            rootStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -14),
            rootStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -28),
        ])

        if canAlignCurrentTable {
            var alignConfig = UIButton.Configuration.tinted()
            alignConfig.title = "对齐当前表格"
            alignConfig.imagePadding = 6
            alignConfig.cornerStyle = .medium
            let alignBtn = UIButton(configuration: alignConfig, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.dismiss(animated: true) {
                    self.onAlignCurrentTable()
                }
            })
            alignBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
            alignButton = alignBtn
            rootStack.addArrangedSubview(alignBtn)

            let sep = UIView()
            sep.backgroundColor = .separator
            sep.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
            rootStack.addArrangedSubview(sep)
        }

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.text = "新建表格"
        titleLabel.accessibilityTraits.insert(.header)
        rootStack.addArrangedSubview(titleLabel)

        // 交互式 6列 × 5行 预览网格（支持点选与滑动选择，第 1 行标示为表头）
        gridContainer.translatesAutoresizingMaskIntoConstraints = false
        let gridVStack = UIStackView()
        gridVStack.axis = .vertical
        gridVStack.spacing = 5
        gridVStack.distribution = .fillEqually
        gridVStack.translatesAutoresizingMaskIntoConstraints = false
        gridContainer.addSubview(gridVStack)

        NSLayoutConstraint.activate([
            gridVStack.leadingAnchor.constraint(equalTo: gridContainer.leadingAnchor),
            gridVStack.trailingAnchor.constraint(equalTo: gridContainer.trailingAnchor),
            gridVStack.topAnchor.constraint(equalTo: gridContainer.topAnchor),
            gridVStack.bottomAnchor.constraint(equalTo: gridContainer.bottomAnchor),
            gridContainer.heightAnchor.constraint(equalToConstant: 124),
        ])

        cellViews = []
        for _ in 0..<gridRows {
            let rowStack = UIStackView()
            rowStack.axis = .horizontal
            rowStack.spacing = 5
            rowStack.distribution = .fillEqually
            var rowCells: [UIView] = []
            for _ in 0..<gridCols {
                let cell = UIView()
                cell.layer.cornerRadius = 5
                cell.layer.cornerCurve = .continuous
                cell.layer.borderWidth = 0.75
                cell.isUserInteractionEnabled = false
                rowStack.addArrangedSubview(cell)
                rowCells.append(cell)
            }
            gridVStack.addArrangedSubview(rowStack)
            cellViews.append(rowCells)
        }

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleGridGesture(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleGridGesture(_:)))
        gridContainer.addGestureRecognizer(tap)
        gridContainer.addGestureRecognizer(pan)
        rootStack.addArrangedSubview(gridContainer)

        // 精确步进器（支持超出网格范围的任意行列数，最多 12 列 × 30 行）
        colsStepper.minimumValue = 1
        colsStepper.maximumValue = 12
        colsStepper.value = Double(selectedCols)
        colsStepper.addTarget(self, action: #selector(stepperChanged), for: .valueChanged)

        rowsStepper.minimumValue = 2
        rowsStepper.maximumValue = 30
        rowsStepper.value = Double(selectedRows)
        rowsStepper.addTarget(self, action: #selector(stepperChanged), for: .valueChanged)

        colsStepper.accessibilityLabel = "列数"
        rowsStepper.accessibilityLabel = "行数（含表头）"
        rootStack.addArrangedSubview(makeStepperRow(title: "列数", valueLabel: colsValueLabel, stepper: colsStepper))
        rootStack.addArrangedSubview(makeStepperRow(title: "行数（含表头）", valueLabel: rowsValueLabel, stepper: rowsStepper))

        var insertConfig = UIButton.Configuration.filled()
        insertConfig.cornerStyle = .capsule
        insertConfig.title = "插入表格"
        insertButton.configuration = insertConfig
        insertButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        insertButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let r = self.selectedRows
            let c = self.selectedCols
            self.dismiss(animated: true) {
                self.onInsert(r, c)
            }
        }, for: .touchUpInside)
        rootStack.addArrangedSubview(insertButton)
    }

    private func makeStepperRow(title: String, valueLabel: UILabel, stepper: UIStepper) -> UIView {
        let nameLabel = UILabel()
        nameLabel.text = title
        nameLabel.font = .preferredFont(forTextStyle: .subheadline)
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = .label
        nameLabel.isAccessibilityElement = false
        nameLabel.numberOfLines = 0
        // 横排时多出来的宽度给名称，数字紧挨着步进器
        nameLabel.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)

        let digits = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        valueLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: digits)
        valueLabel.adjustsFontForContentSizeCategory = true
        valueLabel.isAccessibilityElement = false
        valueLabel.textColor = .secondaryLabel
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        stepper.setContentHuggingPriority(.required, for: .horizontal)
        stepper.setContentCompressionResistancePriority(.required, for: .horizontal)

        let controls = UIStackView(arrangedSubviews: [valueLabel, stepper])
        controls.alignment = .center
        controls.spacing = 8
        let row = UIStackView(arrangedSubviews: [nameLabel, controls])
        row.spacing = 8
        stepperRows.append(row)
        return row
    }

    @objc private func handleGridGesture(_ recognizer: UIGestureRecognizer) {
        let pt = recognizer.location(in: gridContainer)
        let w = max(1, gridContainer.bounds.width)
        let h = max(1, gridContainer.bounds.height)
        let col = min(gridCols, max(1, Int((pt.x / w) * CGFloat(gridCols)) + 1))
        let row = min(gridRows, max(2, Int((pt.y / h) * CGFloat(gridRows)) + 1))
        if col != selectedCols || row != selectedRows {
            selectedCols = col
            selectedRows = row
            colsStepper.value = Double(col)
            rowsStepper.value = Double(row)
            refreshSelectionUI()
        }
    }

    @objc private func stepperChanged() {
        selectedCols = Int(colsStepper.value)
        selectedRows = Int(rowsStepper.value)
        refreshSelectionUI()
    }

    private func refreshSelectionUI() {
        // 行列数只在步进器旁边显示一次（原来标题、步进器、按钮里各重复一遍）
        colsValueLabel.text = "\(selectedCols)"
        rowsValueLabel.text = "\(selectedRows)"
        colsStepper.accessibilityValue = "\(selectedCols)列"
        rowsStepper.accessibilityValue = "\(selectedRows)行"
        gridContainer.accessibilityLabel = "\(selectedCols)列，\(selectedRows)行"

        let visibleCols = min(selectedCols, gridCols)
        let visibleRows = min(selectedRows, gridRows)
        for r in 0..<gridRows {
            for c in 0..<gridCols {
                let cell = cellViews[r][c]
                let active = (r < visibleRows) && (c < visibleCols)
                if active {
                    // 第 1 行为表头，色调略深以示区分
                    cell.backgroundColor = r == 0 ? UIColor.tintColor.withAlphaComponent(0.55) : UIColor.tintColor.withAlphaComponent(0.22)
                    cell.layer.borderColor = UIColor.tintColor.withAlphaComponent(0.8).cgColor
                } else {
                    cell.backgroundColor = UIColor.tertiarySystemFill
                    cell.layer.borderColor = UIColor.separator.withAlphaComponent(0.45).cgColor
                }
            }
        }
    }
}
