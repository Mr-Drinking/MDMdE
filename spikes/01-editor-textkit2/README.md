# 实验 01：编辑器内核（UITextView + TextKit 2）

**这是全项目最先要验证的一项。** 如果它不达标，后面的一切都要换路线。

## 要回答的问题（结论写进 `docs/decisions.md`，主要是 ADR-001、ADR-002）

1. 打开「10 万字长文」样例，用拼音输入法连续输入、快速滚动、在文中间插入，是否流畅？光标有没有跳动？
2. 状态栏里的「段落样式均值」是多少微秒？敲出一行 ``` 时（整篇重新排版）卡不卡？
3. 状态栏是否始终显示「TextKit 2」？出现「已退回 TextKit 1」时，记下是哪个操作触发的。
4. 打开行号：行号与文字是否对齐、滚动是否跟手？标题是否**没有**放大（这是需求）？
5. 关闭行号：标题是否按级别放大，标记字符是否变淡但仍可见？
6. 选中「“重点”」点加粗，是否得到 `<strong>“重点”</strong>`，而且“重点”显示成粗体；选中普通词是否得到 `**词**`？
   斜体、删除线按钮同理，得到 `<em>`、`<del>` 时内容显示成斜体、删除线（汉字的斜体保持直立）。
7. 系统的查找替换、拼写检查红线、写作工具（需要支持 Apple Intelligence 的设备）是否可用？
   写作工具改写时是否跳过了代码块？
8. 在列表行尾回车是否自动续行，空的列表项回车是否结束列表？
9. 单个段落很长时（把长文样例里的几千字合成一段），输入是否仍然跟手？这决定要不要做「只在敲到特殊符号时才重算整段」的快速路径。
10. 中英文之间的间距由系统排版处理，App 不插入空格。确认在行号模式（等宽字体）和表格里，它没有破坏列对齐。
11. 中文字形是否正确？把系统语言切到英文或日文再看一遍：没有指定回退列表时，汉字可能被换成别的地区的字形。
12. 撤销的粒度是否合适？系统文本视图会把不间断的输入并成一步撤销。格式栏、列表续行、表格对齐各自是不是一步撤销？
13. 旋转屏幕、软键盘弹出与收起、外接键盘、浮动键盘几种情况下，编辑区域的边界和状态栏位置是否都正确，光标是否始终可见？
    原型的做法是让文本视图的下边缘跟着键盘布局参考线走；Paper 的做法是把滚动视图的底部内边距设成键盘高度。两种都试一下。
14. 给链接范围加上链接属性后，在可编辑状态下点按、长按，系统的预览和菜单会不会出现？苹果文档写的是只有不可编辑的文本视图里
    链接才能交互，所以预期是不会。确认之后决定编辑器里「长按链接」走编辑菜单还是自定义手势。试法见下面的代码片段。
15. `*中文 English*`：汉字是否保持直立、西文是否变斜？这是需求（中文不做斜体，ADR-013），不是缺陷。
16. 选中一段带格式标记的文字，复制后粘贴到「备忘录」和「邮件」：得到的是不是纯 Markdown 源码，有没有带上编辑器的字体和颜色？

## 怎么跑

```bash
brew install xcodegen
```

```bash
xcodegen generate
```

```bash
open EditorSpike.xcodeproj
```

**状态（2026-12-05）：在 Xcode 27.2 上编译通过，没有警告；在 iPad Pro 11 英寸（M5）的 iOS 27.2 模拟器上运行过。**
三个样例都能打开，状态栏一直显示 TextKit 2；开关行号、敲出和删掉围栏后整篇重新套样式、撤销，在模拟器上都正常。
途中修了一处样式不刷新的缺陷，见下面「踩到的坑」。**以上只是模拟器上的结果，上面 16 个问题都还要在真机上回答。**

在真机上运行，要在 Xcode 里给 EditorSpike 目标选签名团队。工程是生成的，重新运行 `xcodegen generate` 之后要再选一次。

## 第 11、14 项要临时加的代码

这些代码没有编译过。其中回退列表的属性名、文本项的两个代理方法和菜单配置的构造方法，对照苹果文档核对过（2026-12-05）。

第 11 项，给正文字体指定回退顺序（加在 `applyMode()` 里，用得到的字体代替 `base`），再对比系统语言不是中文时的字形：

```swift
let cjk = UIFontDescriptor(fontAttributes: [.family: "PingFang SC"])
let descriptor = base.fontDescriptor.addingAttributes([.cascadeList: [cjk]])
let withFallback = UIFont(descriptor: descriptor, size: base.pointSize)
```

第 14 项，先在 `MarkdownStyler` 给链接文字加链接属性（放进处理链接的那个循环里）：

```swift
if let url = URL(string: ns.substring(with: match.range(at: 4))) {
    paragraph.addAttribute(.link, value: url, range: match.range(at: 2))
}
```

再在 `MarkdownTextViewController` 里加两个代理方法，看编辑状态下它们会不会被调用：

```swift
func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
    print("点按文本项", textItem.range)
    return defaultAction
}

func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
    print("文本项菜单", textItem.range)
    return UITextItem.MenuConfiguration(preview: nil, menu: defaultMenu)
}
```

## 这份原型的做法

- 样式不写进文本存储，而是在 `NSTextContentStorageDelegate` 里按段落返回一份「只用于显示」的带样式副本。
  好处是文本存储里始终是纯文本，撤销、查找、写作工具都不受样式干扰。
- 高亮是逐段落的正则，属于原型级别。正式实现要换成一个手写的行内扫描器，但「按段落、只影响显示」的结构不变。
- 围栏代码块和 YAML 头的范围每次改动后整篇重扫一遍（线性时间）；范围变了就让整篇重新套样式。
- 字体对象在样式器初始化时建好并复用（Paper 的经验）。
- `<strong>`、`<em>`、`<del>` 等行内 HTML 强调标签：内容按对应样式显示，标签变淡（ADR-002）。嵌套时只认最外层。
- 列表续行用的是 `textView(_:shouldChangeTextInRanges:replacementText:)`。只传一个范围的旧方法在 iOS 27 已弃用。
- 所有功能写在一个控制器里，只为了原型好读。正式工程按 ADR-012 拆成模块。
- 原型没有保留解析出的结构，格式栏也只会「加」不会「去」。这两点是有意留给正式实现的，见 ADR-002。
- 行号栏枚举视口里的排版片段来画。iOS 27 提供了官方的视口扩展点（WWDC26 第 370 讲），
  这是要对比评估的第二种写法。

## 踩到的坑

- **只让排版失效，不会重新套样式。** `textLayoutManager.invalidateLayout(for:)` 只把已经生成的段落重新排版，
  不会再调用 `textContentStorage(_:textParagraphWith:)`，段落会停在旧样式。最初的写法因此有三个症状（2026-12-05 在模拟器上确认）：
  第一篇样例的 YAML 头没有显示成代码（换文本时代码块区间还是空的）；换到「10 万字长文」后，落在上一篇代码块位置上的标题和正文被画成了代码；
  敲出 ``` 之后，后面的段落没有变成代码。也就是说第 2 题的「整篇重排」其实没有发生，按旧写法量出来的耗时没有意义。
- **改法。** 换文本之前，先按新文本算好代码块区间；需要整篇重新套样式时，在 `performEditingTransaction` 里对文本存储调用
  `edited(.editedAttributes, range:changeInLength: 0)`，文字本身不变（`restyleDocument()`）。输入法组字期间先不做，等组字结束再做。
  开关行号一直是好的，是因为 `textView.font = …` 本身就改了文本存储的属性。
- 改完之后，撤销在模拟器上正常：删掉围栏再撤销，围栏回来，后面的段落重新变成代码。对拼音组字有没有影响，要在真机上看（第 1 题）。

## 不达标时的退路

1. 换成 Runestone 的主干版本（MIT）：它自带行号、拼写检查和写作工具，但折行规则偏代码，需要改中文段落的折行。
2. 退到 TextKit 1（FSNotes 的做法）：稳定，但失去内联写作工具和 iOS 27 的行号接口。

调研细节见 `docs/research/editor_engine.md`。
