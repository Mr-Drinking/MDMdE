// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 格式栏与智能粘贴模块（ADR-012）：
//   · 参考 Paper / Bear / iA Writer 在 iPhone 窄屏上的做法：键盘上方放一条可横向滑动的紧凑格式条 + 右侧固定收起键盘按钮；
//   · 格式按钮全部调用 MarkdownCore.FormatToggle（读取 DocumentStructureModule 的结构层，支持切换去除、中文标点改插 HTML、互斥块级切换、保留表格光标格）；
//   · 内置撤销 / 重做按钮，在 iPhone 13 mini 上无需摇晃或三指手势即可快速测试与写作；
//   · 接管粘贴：选中文字粘贴网址自动变 `[选中文字](网址)`；剪贴板是图片时自动保存到文稿旁 `assets/` 并插入相对链接。

import MarkdownCore
import UIKit

final class FormatBarModule: NSObject, EditorModule {
    private unowned let textView: EditorTextView
    private unowned let structure: DocumentStructureModule
    private let onSavePastedImage: ((UIImage) -> String?)?
    private let onDidProgrammaticEdit: () -> Void
    private let onShowToast: ((String) -> Void)?

    private var accessoryBar: UIInputView?
    private weak var undoButton: UIButton?
    private weak var redoButton: UIButton?

    init(
        textView: EditorTextView,
        structure: DocumentStructureModule,
        onSavePastedImage: ((UIImage) -> String?)?,
        onDidProgrammaticEdit: @escaping () -> Void,
        onShowToast: ((String) -> Void)?
    ) {
        self.textView = textView
        self.structure = structure
        self.onSavePastedImage = onSavePastedImage
        self.onDidProgrammaticEdit = onDidProgrammaticEdit
        self.onShowToast = onShowToast
        super.init()
    }

    func install() {
        let bar = buildAccessoryBar()
        accessoryBar = bar
        textView.inputAccessoryView = bar
        textView.onCustomPaste = { [weak self] in
            self?.handleCustomPaste() ?? false
        }
        updateUndoRedoButtons()
    }

    func teardown() {
        textView.inputAccessoryView = nil
        textView.onCustomPaste = nil
        accessoryBar = nil
    }

    func updateUndoRedoButtons() {
        let canUndo = textView.undoManager?.canUndo ?? false
        let canRedo = textView.undoManager?.canRedo ?? false
        undoButton?.isEnabled = canUndo
        undoButton?.alpha = canUndo ? 1.0 : 0.35
        redoButton?.isEnabled = canRedo
        redoButton?.alpha = canRedo ? 1.0 : 0.35
    }

    // MARK: - 键盘上方原生 Liquid Glass 悬浮格式条（参考系统备忘录 iOS 27 风格）

    private func buildAccessoryBar() -> UIInputView {
        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 375, height: 54), inputViewStyle: .default)
        bar.allowsSelfSizing = true
        bar.backgroundColor = .clear

        let containerEffect = UIGlassContainerEffect()
        containerEffect.spacing = 8
        let glassContainer = UIVisualEffectView(effect: containerEffect)
        glassContainer.translatesAutoresizingMaskIntoConstraints = false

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

        let undoBtn = makeBarButton(symbol: "arrow.uturn.backward", label: "撤销") { [weak self] in
            self?.textView.undoManager?.undo()
            self?.onDidProgrammaticEdit()
            self?.updateUndoRedoButtons()
        }
        let redoBtn = makeBarButton(symbol: "arrow.uturn.forward", label: "重做") { [weak self] in
            self?.textView.undoManager?.redo()
            self?.onDidProgrammaticEdit()
            self?.updateUndoRedoButtons()
        }
        undoButton = undoBtn
        redoButton = redoBtn

        let buttons: [UIView] = [
            undoBtn,
            redoBtn,
            makeDivider(),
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
            makeBarButton(symbol: "tablecells", label: "对齐表格") { [weak self] in self?.alignTable() },
            makeBarButton(symbol: "magnifyingglass", label: "查找与替换") { [weak self] in
                self?.textView.findInteraction?.presentFindNavigator(showingReplace: true)
            },
        ]

        for view in buttons {
            stack.addArrangedSubview(view)
        }
        scroll.addSubview(stack)
        mainPill.contentView.addSubview(scroll)

        let dismissGlass = UIGlassEffect(style: .regular)
        dismissGlass.isInteractive = true
        let dismissPill = UIVisualEffectView(effect: dismissGlass)
        dismissPill.cornerConfiguration = .capsule()
        dismissPill.translatesAutoresizingMaskIntoConstraints = false

        let dismissBtn = makeBarButton(symbol: "keyboard.chevron.compact.down", label: "收起键盘") { [weak self] in
            self?.textView.resignFirstResponder()
        }
        dismissPill.contentView.addSubview(dismissBtn)

        glassContainer.contentView.addSubview(mainPill)
        glassContainer.contentView.addSubview(dismissPill)
        bar.addSubview(glassContainer)

        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 54),

            glassContainer.leadingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.leadingAnchor, constant: 10),
            glassContainer.trailingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.trailingAnchor, constant: -10),
            glassContainer.topAnchor.constraint(equalTo: bar.topAnchor, constant: 4),
            glassContainer.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8),

            mainPill.leadingAnchor.constraint(equalTo: glassContainer.contentView.leadingAnchor),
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

    private func makeBarButton(symbol: String? = nil, title: String? = nil, label: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.baseForegroundColor = .label
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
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
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 34),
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
        // 跨段落选区暂回退到单段内范围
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
            nextStyle = level < 3 ? .heading(level + 1) : .heading(level) // H3 再点一次移除标题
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

    private func alignTable() {
        let fullText = textView.text ?? ""
        let caret = textView.primarySelectedRange.location
        guard let edit = FormatToggle.formatTablePreservingCaret(in: fullText, caretOffset: caret) else {
            onShowToast?("请将光标放在Markdown表格内")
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
