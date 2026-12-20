# 已知的坑 · 键盘

[返回目录](../pitfalls.md)

- 接着实体键盘时，iOS 27.2 把键盘「最小化」，屏幕上只剩输入附件（格式条），系统**不发任何键盘位置通知**（`keyboardWillShow`、`WillChangeFrame`、`DidHide` 都没有）。
  要知道接没接键盘用 `GCKeyboard.coalesced`（App 刚启动时可能还没发现键盘，开始编辑时再查一次；2026-12-15 iOS 27.3 无头模拟器复测仍符合，但因弹出了软键盘，最小化实体键盘不发通知未在 27.3 复测）；要等格式条退下，看它的 `didMoveToWindow`（`FormatBarModule`、`WorkspaceShell`）。
  模拟器默认接着实体键盘，测屏幕键盘要先在 Device Hub 打开软键盘。
- 转屏换容器之后，`keyboardWillChangeFrame` 有时只报格式条那 60pt，主键盘那一块只在 `keyboardDidChangeFrame` 里出现一次，随后又被只报格式条的通知盖掉
  （iOS 27.2 模拟器，软键盘）；按通知算遮挡，转屏后文末会压在键盘下面。
  遮挡高度直接取 `view.keyboardLayoutGuide.layoutFrame` 与 `view.bounds` 的交集；只读这个值的话，格式条单独变高时没有布局回调，
  要放一块钉在键盘布局指南上沿的隐藏零尺寸视图，让它触发 `viewDidLayoutSubviews`（`EditorViewController.keyboardGuideTracker`）。
