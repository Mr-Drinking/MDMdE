# ADR-012 编辑器的功能按模块组织（已定，2026-12-08）

[返回技术决策目录](../decisions.md)

**结论。** 编辑器的每个功能（结构索引、语义样式、视口行号、列表按键、格式栏、表格辅助、链接编辑菜单、写链接时的补全、写作工具排除范围、滚动锚定、按坐标找字、光标让位、滚动同步等）做成独立的模块：
有明确的建立与拆除时机，依赖通过初始化参数传入；`EditorTextView`、代理和 `EditorViewController` 只负责把事件转给模块。

模块之间直接调用方法，不用通知中心转一道：调用关系在代码里看得见，也能用编辑器跳转。

**壳层与多标签页保活（2026-12-08 定）。**
- `DocumentSession`：每个打开的文件唯一一个，持有 `UIDocument`、光标和停在第几行的快照（编辑区、只看预览时各记各的，重开 App、会话被回收后再打开都停在离开时那一行），并保活对应的 `EditorViewController`，切换标签页时不销毁重建，光标、滚动位置与撤销栈自然保留。
- `EditorTextView`：薄子类，只覆写必须子类化的能力——光标高度修正（`caretRect(for:)`）与 iOS 27 原生视口布局回调（`NSTextViewportLayoutControllerDelegate`，一律调 `super`）转发给 `LineNumberModule`、`ScrollAnchorModule`，系统要滚到光标时（`scrollRectToVisible`）先问 `CaretModule`，外接键盘的 Shift+Tab 转给 `ListEditingModule`，写链接时的候选开着就先归 `LinkCompletionModule`，上下键、Esc 这些也转给它；报出去的选区矩形、按坐标找字（`selectionRects(for:)`、`closestPosition(to:)`）先经 `HitTestingModule`。
- `EditorViewController`：负责模块装配/拆除、布局与行宽上限（Paper 规则），以及将 `UITextViewDelegate` / `NSTextContentStorageDelegate` / `NSTextStorageDelegate` 事件薄转发给对应模块。

**依据。** Paper 用这种结构维护了十一年，作者认为它避免了「一个巨大的文档控制器或文本视图」。
对 AI 代理也有利：一个模块一个文件，改动范围小，容易单独测试。

**与 Paper 的差别。** Paper 用故事板做依赖注入；我们的工程由 XcodeGen 生成，不用故事板，依赖在创建模块时传入。

**现状。** 正式工程按上述模块边界实现；实验 01 的单控制器原型保留归档。
