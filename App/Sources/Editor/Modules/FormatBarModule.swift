// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 格式栏与智能粘贴模块（ADR-012）：
//   · 键盘上方三段式原生 Liquid Glass 悬浮条：左侧独立「撤销 / 重做」双键胶囊 + 中间可横向滑动的格式胶囊 + 右侧固定收起键盘圆钮；
//   · 格式按钮全部调用 MarkdownCore.FormatToggle（读取 DocumentStructureModule 的结构层，支持切换去除、中文标点改插 HTML、互斥块级切换、保留表格光标格）；
//   · 点击表格按钮弹出原生行列选择器（支持交互式网格与微调步进器新建任意行列数表格；光标已在表格内时额外提供一键对齐）；
//   · 接管粘贴：选中文字粘贴网址自动变 `[选中文字](网址)`；剪贴板是图片时自动保存到文稿旁 `assets/` 并插入相对链接。

import MarkdownCore
import UIKit

final class FormatBarModule: NSObject, EditorModule, UIPopoverPresentationControllerDelegate {
    private unowned let textView: EditorTextView
    private unowned let structure: DocumentStructureModule
    private let onSavePastedImage: ((UIImage) -> String?)?
    private let onDidProgrammaticEdit: () -> Void
    private let onShowToast: ((String) -> Void)?

    private var theme: AppTheme
    private var accessoryBar: UIInputView?
    private weak var undoButton: UIButton?
    private weak var redoButton: UIButton?
    private weak var tableButton: UIButton?

    init(
        textView: EditorTextView,
        structure: DocumentStructureModule,
        preferences: EditorPreferences,
        onSavePastedImage: ((UIImage) -> String?)?,
        onDidProgrammaticEdit: @escaping () -> Void,
        onShowToast: ((String) -> Void)?
    ) {
        self.textView = textView
        self.structure = structure
        self.theme = preferences.theme
        self.onSavePastedImage = onSavePastedImage
        self.onDidProgrammaticEdit = onDidProgrammaticEdit
        self.onShowToast = onShowToast
        super.init()
    }

    func install() {
        let bar = buildAccessoryBar()
        bar.overrideUserInterfaceStyle = theme.uiStyle
        accessoryBar = bar
        textView.inputAccessoryView = bar
        textView.onCustomPaste = { [weak self] in
            self?.handleCustomPaste() ?? false
        }
        updateUndoRedoButtons()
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
        textView.inputAccessoryView = nil
        textView.onCustomPaste = nil
        accessoryBar = nil
    }

    func updateUndoRedoButtons() {
        let canUndo = textView.undoManager?.canUndo ?? false
        let canRedo = textView.undoManager?.canRedo ?? false
        applyEnabledAppearance(undoButton, enabled: canUndo)
        applyEnabledAppearance(redoButton, enabled: canRedo)
    }

    private func applyEnabledAppearance(_ button: UIButton?, enabled: Bool) {
        guard let button else { return }
        button.isEnabled = enabled
        var config = button.configuration
        config?.baseForegroundColor = enabled ? .label : .tertiaryLabel
        button.configuration = config
    }

    // MARK: - 键盘上方三段式原生 Liquid Glass 悬浮格式条（撤销/重做独立成左胶囊）

    private func buildAccessoryBar() -> UIInputView {
        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 375, height: 54), inputViewStyle: .default)
        bar.allowsSelfSizing = true
        bar.backgroundColor = .clear

        let containerEffect = UIGlassContainerEffect()
        containerEffect.spacing = 8
        let glassContainer = UIVisualEffectView(effect: containerEffect)
        glassContainer.translatesAutoresizingMaskIntoConstraints = false

        // 1. 左侧独立「撤销 / 重做」玻璃胶囊（不随格式工具滚动出视口）
        let undoRedoGlass = UIGlassEffect(style: .regular)
        undoRedoGlass.isInteractive = true
        let undoRedoPill = UIVisualEffectView(effect: undoRedoGlass)
        undoRedoPill.cornerConfiguration = .capsule()
        undoRedoPill.translatesAutoresizingMaskIntoConstraints = false

        let undoBtn = makeBarButton(symbol: "arrow.uturn.backward", label: "撤销", minWidth: 34) { [weak self] in
            self?.textView.undoManager?.undo()
            self?.onDidProgrammaticEdit()
            self?.updateUndoRedoButtons()
        }
        let redoBtn = makeBarButton(symbol: "arrow.uturn.forward", label: "重做", minWidth: 34) { [weak self] in
            self?.textView.undoManager?.redo()
            self?.onDidProgrammaticEdit()
            self?.updateUndoRedoButtons()
        }
        undoButton = undoBtn
        redoButton = redoBtn

        let undoRedoStack = UIStackView(arrangedSubviews: [undoBtn, redoBtn])
        undoRedoStack.axis = .horizontal
        undoRedoStack.alignment = .center
        undoRedoStack.spacing = 0
        undoRedoStack.translatesAutoresizingMaskIntoConstraints = false
        undoRedoPill.contentView.addSubview(undoRedoStack)

        // 2. 中间可横向滑动的格式胶囊
        let mainGlass = UIGlassEffect(style: .regular)
        mainGlass.isInteractive = true
        let mainPill = UIVisualEffectView(effect: mainGlass)
        mainPill.cornerConfiguration = .capsule()
        mainPill.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false

        let tblBtn = makeBarButton(symbol: "tablecells", label: "表格") { [weak self] in
            self?.presentTablePicker()
        }
        tableButton = tblBtn

        let buttons: [UIView] = [
            makeBarButton(symbol: "bold", label: "加粗") { [weak self] in self?.toggleInline(.strong) },
            makeBarButton(symbol: "italic", label: "斜体") { [weak self] in self?.toggleInline(.emphasis) },
            makeBarButton(symbol: "strikethrough", label: "删除线") { [weak self] in self?.toggleInline(.strikethrough) },
            makeBarButton(symbol: "chevron.left.forwardslash.chevron.right", label: "行内代码") { [weak self] in self?.toggleInlineCode() },
            makeDivider(),
            makeBarButton(title: "H", label: "标题") { [weak self] in self?.cycleHeading() },
            makeBarButton(symbol: "text.quote", label: "引用") { [weak self] in self?.toggleBlock(.blockquote) },
            makeBarButton(symbol: "list.bullet", label: "无序列表") { [weak self] in self?.toggleBlock(.bulletList) },
            makeBarButton(symbol: "checklist", label: "任务列表") { [weak self] in self?.toggleBlock(.taskList) },
            makeBarButton(symbol: "link", label: "插入链接") { [weak self] in self?.insertLinkTemplate() },
            tblBtn,
            makeBarButton(symbol: "magnifyingglass", label: "查找与替换") { [weak self] in
                self?.textView.findInteraction?.presentFindNavigator(showingReplace: true)
            },
        ]

        for view in buttons {
            stack.addArrangedSubview(view)
        }
        scroll.addSubview(stack)
        mainPill.contentView.addSubview(scroll)

        // 3. 右侧独立收起键盘圆钮
        let dismissGlass = UIGlassEffect(style: .regular)
        dismissGlass.isInteractive = true
        let dismissPill = UIVisualEffectView(effect: dismissGlass)
        dismissPill.cornerConfiguration = .capsule()
        dismissPill.translatesAutoresizingMaskIntoConstraints = false

        let dismissBtn = makeBarButton(symbol: "keyboard.chevron.compact.down", label: "收起键盘") { [weak self] in
            self?.textView.resignFirstResponder()
        }
        dismissPill.contentView.addSubview(dismissBtn)

        glassContainer.contentView.addSubview(undoRedoPill)
        glassContainer.contentView.addSubview(mainPill)
        glassContainer.contentView.addSubview(dismissPill)
        bar.addSubview(glassContainer)

        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 54),

            glassContainer.leadingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.leadingAnchor, constant: 10),
            glassContainer.trailingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.trailingAnchor, constant: -10),
            glassContainer.topAnchor.constraint(equalTo: bar.topAnchor, constant: 4),
            glassContainer.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8),

            undoRedoPill.leadingAnchor.constraint(equalTo: glassContainer.contentView.leadingAnchor),
            undoRedoPill.centerYAnchor.constraint(equalTo: glassContainer.contentView.centerYAnchor),
            undoRedoPill.heightAnchor.constraint(equalToConstant: 42),

            undoRedoStack.leadingAnchor.constraint(equalTo: undoRedoPill.contentView.leadingAnchor, constant: 4),
            undoRedoStack.trailingAnchor.constraint(equalTo: undoRedoPill.contentView.trailingAnchor, constant: -4),
            undoRedoStack.topAnchor.constraint(equalTo: undoRedoPill.contentView.topAnchor),
            undoRedoStack.bottomAnchor.constraint(equalTo: undoRedoPill.contentView.bottomAnchor),

            mainPill.leadingAnchor.constraint(equalTo: undoRedoPill.trailingAnchor, constant: 8),
            mainPill.topAnchor.constraint(equalTo: glassContainer.contentView.topAnchor),
            mainPill.bottomAnchor.constraint(equalTo: glassContainer.contentView.bottomAnchor),
            mainPill.trailingAnchor.constraint(equalTo: dismissPill.leadingAnchor, constant: -8),

            scroll.leadingAnchor.constraint(equalTo: mainPill.contentView.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: mainPill.contentView.trailingAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: mainPill.contentView.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: mainPill.contentView.bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: scroll.frameLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.frameLayoutGuide.bottomAnchor),

            dismissPill.trailingAnchor.constraint(equalTo: glassContainer.contentView.trailingAnchor),
            dismissPill.centerYAnchor.constraint(equalTo: glassContainer.contentView.centerYAnchor),
            dismissPill.widthAnchor.constraint(equalToConstant: 42),
            dismissPill.heightAnchor.constraint(equalToConstant: 42),

            dismissBtn.centerXAnchor.constraint(equalTo: dismissPill.contentView.centerXAnchor),
            dismissBtn.centerYAnchor.constraint(equalTo: dismissPill.contentView.centerYAnchor),
            dismissBtn.widthAnchor.constraint(equalToConstant: 42),
            dismissBtn.heightAnchor.constraint(equalToConstant: 42),
        ])

        return bar
    }

    private func makeBarButton(
        symbol: String? = nil,
        title: String? = nil,
        label: String,
        minWidth: CGFloat = 34,
        action: @escaping () -> Void
    ) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.baseForegroundColor = .label
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 7, bottom: 6, trailing: 7)
        if let symbol {
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        }
        if let title {
            var attr = AttributedString(title)
            attr.font = .systemFont(ofSize: 15, weight: .semibold)
            config.attributedTitle = attr
        }
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = label
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth),
            button.heightAnchor.constraint(equalToConstant: 34),
        ])
        return button
    }

    private func makeDivider() -> UIView {
        let view = UIView()
        view.backgroundColor = .separator
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 0.5),
            view.heightAnchor.constraint(equalToConstant: 18),
        ])
        return view
    }

    // MARK: - 格式切换操作

    private func toggleInline(_ marker: InlineMarker) {
        let selection = textView.primarySelectedRange
        let fullText = (textView.text ?? "") as NSString
        let paraRange = fullText.paragraphRange(for: NSRange(location: min(selection.location, fullText.length), length: 0))
        let clippedSel = NSIntersectionRange(selection, paraRange)
        let localSel = NSRange(location: max(0, clippedSel.location - paraRange.location), length: clippedSel.length)
        let paraText = fullText.substring(with: paraRange)
        let parsed = structure.parsedParagraph(text: paraText, at: paraRange.location)

        let edit = FormatToggle.toggleInline(marker, in: paraText, selection: localSel, parsed: parsed)
        applyLocalEdit(edit, paragraphOffset: paraRange.location)
    }

    private func toggleInlineCode() {
        let selection = textView.primarySelectedRange
        let fullText = (textView.text ?? "") as NSString
        let paraRange = fullText.paragraphRange(for: NSRange(location: min(selection.location, fullText.length), length: 0))
        let clippedSel = NSIntersectionRange(selection, paraRange)
        let localSel = NSRange(location: max(0, clippedSel.location - paraRange.location), length: clippedSel.length)
        let paraText = fullText.substring(with: paraRange)
        let parsed = structure.parsedParagraph(text: paraText, at: paraRange.location)

        let edit = FormatToggle.toggleInlineCode(in: paraText, selection: localSel, parsed: parsed)
        applyLocalEdit(edit, paragraphOffset: paraRange.location)
    }

    /// 标题循环：普通段落 → H1 → H2 → H3 → 普通段落（单按钮顺手操作，类似 iA Writer / Bear）。
    private func cycleHeading() {
        let selection = textView.primarySelectedRange
        let fullText = (textView.text ?? "") as NSString
        let paraRange = fullText.paragraphRange(for: NSRange(location: min(selection.location, fullText.length), length: 0))
        let paraText = fullText.substring(with: paraRange)
        let parsed = structure.parsedParagraph(text: paraText, at: paraRange.location)

        let nextStyle: BlockFormatStyle
        if case .heading(let level, _, _) = parsed.blockKind {
            nextStyle = level < 3 ? .heading(level + 1) : .heading(level)
        } else {
            nextStyle = .heading(1)
        }
        toggleBlock(nextStyle)
    }

    private func toggleBlock(_ style: BlockFormatStyle) {
        let selection = textView.primarySelectedRange
        let fullText = (textView.text ?? "") as NSString
        let paraRange = fullText.paragraphRange(for: NSRange(location: min(selection.location, fullText.length), length: 0))
        let localSel = NSRange(
            location: max(0, selection.location - paraRange.location),
            length: min(selection.length, max(0, NSMaxRange(paraRange) - selection.location))
        )
        let paraText = fullText.substring(with: paraRange)
        let edit = FormatToggle.toggleBlock(style, in: paraText, selection: localSel)
        applyLocalEdit(edit, paragraphOffset: paraRange.location)
    }

    private func insertLinkTemplate() {
        let sel = textView.primarySelectedRange
        let ns = (textView.text ?? "") as NSString
        if sel.length > 0 {
            let selected = ns.substring(with: sel)
            let replacement = "[\(selected)]()"
            let edit = FormatEdit(
                replaceRange: sel,
                replacement: replacement,
                newSelection: NSRange(location: sel.location + (selected as NSString).length + 3, length: 0)
            )
            applyDocumentEdit(edit)
        } else {
            let edit = FormatEdit(
                replaceRange: sel,
                replacement: "[]()",
                newSelection: NSRange(location: sel.location + 1, length: 0)
            )
            applyDocumentEdit(edit)
        }
    }

    // MARK: - 表格新建（选行列数）与对齐弹窗

    private func presentTablePicker() {
        guard let host = hostingViewController() else { return }
        if host.presentedViewController != nil { return }

        let fullText = textView.text ?? ""
        let caret = textView.primarySelectedRange.location
        let insideTable = FormatToggle.isCursorInsideTable(in: fullText, caretOffset: caret)

        let picker = TablePickerViewController(
            canAlignCurrentTable: insideTable,
            onInsert: { [weak self] rows, cols in
                guard let self else { return }
                let edit = FormatToggle.insertTable(
                    rows: rows,
                    columns: cols,
                    in: self.textView.text ?? "",
                    selection: self.textView.primarySelectedRange
                )
                self.applyDocumentEdit(edit)
                self.textView.becomeFirstResponder()
            },
            onAlignCurrentTable: { [weak self] in
                self?.alignTable()
                self?.textView.becomeFirstResponder()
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
        let fullText = textView.text ?? ""
        let caret = textView.primarySelectedRange.location
        guard let edit = FormatToggle.formatTablePreservingCaret(in: fullText, caretOffset: caret) else {
            return
        }
        applyDocumentEdit(edit)
    }

    // MARK: - 智能粘贴（选中文字粘贴网址变链接 / 粘贴图片自动存进 assets/）

    private func handleCustomPaste() -> Bool {
        let pb = UIPasteboard.general

        // 1. 选中文字 + 剪贴板是网址 → 自动变成 `[选中文字](网址)`
        if let pastedString = pb.string {
            let sel = textView.primarySelectedRange
            if let edit = FormatToggle.pasteURL(pastedString, replacing: sel, in: textView.text ?? "") {
                applyDocumentEdit(edit)
                return true
            }
            return false
        }

        // 2. 剪贴板只有图片（无文本）→ 保存进文稿同级 assets/ 并插入相对路径图片链接
        if let image = pb.image, let relativePath = onSavePastedImage?(image) {
            let sel = textView.primarySelectedRange
            let insertion = "![](\(relativePath))"
            let edit = FormatEdit(
                replaceRange: sel,
                replacement: insertion,
                newSelection: NSRange(location: sel.location + 2, length: 0)
            )
            applyDocumentEdit(edit)
            onShowToast?("已保存图片到\(relativePath)")
            return true
        }

        return false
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

    init(
        canAlignCurrentTable: Bool,
        onInsert: @escaping (_ rows: Int, _ columns: Int) -> Void,
        onAlignCurrentTable: @escaping () -> Void
    ) {
        self.canAlignCurrentTable = canAlignCurrentTable
        self.onInsert = onInsert
        self.onAlignCurrentTable = onAlignCurrentTable
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 268, height: canAlignCurrentTable ? 372 : 320)
    }

    required init?(coder: NSCoder) {
        fatalError("不从 nib 加载")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        buildUI()
        refreshSelectionUI()
    }

    private func buildUI() {
        let rootStack = UIStackView()
        rootStack.axis = .vertical
        rootStack.spacing = 10
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            rootStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            rootStack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -14),
        ])

        if canAlignCurrentTable {
            var alignConfig = UIButton.Configuration.tinted()
            alignConfig.title = "对齐当前表格"
            alignConfig.image = UIImage(systemName: "text.alignleft")
            alignConfig.imagePadding = 6
            alignConfig.cornerStyle = .medium
            let alignBtn = UIButton(configuration: alignConfig, primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                self.dismiss(animated: true) {
                    self.onAlignCurrentTable()
                }
            })
            alignBtn.heightAnchor.constraint(equalToConstant: 36).isActive = true
            rootStack.addArrangedSubview(alignBtn)

            let sep = UIView()
            sep.backgroundColor = .separator
            sep.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
            rootStack.addArrangedSubview(sep)
        }

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .secondaryLabel
        titleLabel.textAlignment = .center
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
        for r in 0..<gridRows {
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

        rootStack.addArrangedSubview(makeStepperRow(title: "列数", valueLabel: colsValueLabel, stepper: colsStepper))
        rootStack.addArrangedSubview(makeStepperRow(title: "行数（含表头）", valueLabel: rowsValueLabel, stepper: rowsStepper))

        var insertConfig = UIButton.Configuration.filled()
        insertConfig.cornerStyle = .capsule
        insertButton.configuration = insertConfig
        insertButton.heightAnchor.constraint(equalToConstant: 38).isActive = true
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
        nameLabel.font = .systemFont(ofSize: 13)
        nameLabel.textColor = .label

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        valueLabel.textColor = .secondaryLabel
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [nameLabel, valueLabel, stepper])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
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
        titleLabel.text = "新建表格：\(selectedCols)列 × \(selectedRows)行（含表头）"
        colsValueLabel.text = "\(selectedCols)"
        rowsValueLabel.text = "\(selectedRows)"

        var config = insertButton.configuration
        config?.title = "插入 \(selectedCols)×\(selectedRows) 表格"
        insertButton.configuration = config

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
