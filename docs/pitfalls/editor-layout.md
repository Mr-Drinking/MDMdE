# 已知的坑 · 编辑器排版（TextKit 2）

[返回目录](../pitfalls.md)

- 倾斜属性 `obliqueness` 和拉伸属性 `expansion` 在 TextKit 2 下不受支持（iOS 27.3 SDK 头文件仍为 `API_TO_BE_DEPRECATED`）。
- 文本视图里系统自带的链接点按与长按，触不触发看链接属性放在哪里，与能不能编辑无关（iOS 27.2 / 27.3 模拟器，ADR-008）：
  只加在显示副本上时不触发；加在文本存储上时，正在编辑也是一点就打开链接。苹果文档「只在不可编辑时可交互」的说法不成立。
- 一个段落只认第一个字符上的段落样式：段落样式要加在整段的范围上。
- 内容存储代理（`textContentStorage(_:textParagraphWith:)`）只在段落重新生成时被调用。`textLayoutManager.invalidateLayout(for:)`
  只重新排版，样式会停在旧的状态；要重新套样式，在 `performEditingTransaction` 里对文本存储标记一次属性改动（见实验 01 的 `restyle(_:)`；iOS 27.3 模拟器复测仍如此）。
- 重套样式的范围要小，只从改动处往后：让整篇失效，TextKit 2 会重新估算视口外的高度，长文里滚动位置会乱跳。
  判断代码块变了没有要先按改动换算位置再比较，在代码块前面打字只是平移（`MarkdownCore.CodeBlockMap.restyleRange`）。
- 代码与正文要同字号、同一个固定行高，否则段落在代码和正文之间切换时行高变化，下面的内容会挪。行高倍数（`lineHeightMultiple`）
  乘的是每行自己的自然高度，等宽字体的行比含汉字的正文行矮，不能用它。
- 带文字样式的正文字体（`preferredFont(forTextStyle: .body)`）自带约 1.72 点行距，TextKit 2 会把它叠在固定行高之上。
  要每行一样高，排版用同字号、不带文字样式的系统字体（见实验 01 的 `MarkdownStyler`；2026-12-15 iOS 27.3 模拟器复测仍如此）。
- UITextView 自己就是 `NSTextLayoutManager` 的代理（UIKit 内部类），不要覆盖。要自定义排版片段（比如画圆角底色），
  插一层转发，只在 UIKit 给的是普通 `NSTextLayoutFragment` 时才替换（见实验 01 的 `LayoutFragmentProvider`）。
- iOS 27 起 `UITextView` 遵从视口布局控制器的代理协议，子类可以覆盖那几个方法（ADR-008），但一律要调 super：
  头文件标了 `NS_REQUIRES_SUPER`。
- 中文和西文混排的表格，只有在中文恰为两个西文字宽的等宽字体下才看得出对齐。
- `NSTextTable` 在 iOS 27 开放给了 UIKit，但不要放进编辑器：macOS 的 `NSTextView` 遇到它会退回 TextKit 1，
  `UITextView` 在 iOS 27.3（24C64）模拟器实测同样会退回（2026-12-15：插入 `NSTextTableBlock` 后未访问 `layoutManager`，系统日志报 `switching to TextKit 1 compatibility mode`，`textLayoutManager` 变为 `nil`；真机未验证）。
- iOS 27.2 TextKit 2 `UITextView` 在改完左右 `textContainerInset`（布局失效）且视口尚未重排时，若紧接着单改底边距或调用 `setContentOffset`，
  随后再改 `frame` 宽度和左右边距，末段坐标会被缓存到 `y = 0`，`ui_contentSizeForLastContainerView` 从此只返回末段高度导致滚不动（纯原生 `UITextView` 模拟器实测）。
  不要在 `updateUIViewController` 或键盘通知里趁旧 `bounds` 同步改 `textContainerInset`，统一标 `setNeedsLayout()` 交由 `viewDidLayoutSubviews` 在最终 `bounds` 下一次性应用，
  且 `contentInset.top` / `setContentOffset` 写在 `textContainerInset` 之前（`EditorViewController`）。
  排好顺序躲不全：宽度先变、边距后到也会卡死（那一轮 UIKit 按旧边距算容器宽度，956pt 转 440pt 带 320pt 边栏只剩 26pt 宽）；
  iPad 横屏并排时分隔条动画只改宽度、不改边距，也时有时无地卡死（内容高度从约 3600pt 掉到 204pt），哪次卡跟布局时机有关，
  改动一处无关的约束更新都会让它从不出现变成三四次出一次；长文先在零宽度下写入、接上窗口后再排版，内容高度卡在 180pt。
  所以 `viewDidLayoutSubviews` 在宽度或左右边距变过之后查一次：末段不是首段、坐标却是 0，就让整篇 `invalidateLayout(for: documentRange)` 再排版
  （`EditorViewController.repairCollapsedLayoutIfNeeded`，10万字长文上检查约 0.06ms）。只让末段或视口重新排版、`layoutViewport()` 都救不回来。
  2026-12-15 iOS 27.3（24C64）模拟器复测仍复现：带 `NSTextContentStorageDelegate` 动画切换 956 ↔ 440pt 时首轮回宽即塌陷到 `h=196, y=0` 并持续锁死；纯原生改边距→`setContentOffset`→改宽后 `layoutViewport()` 也无法恢复，整篇失效并 `ensureLayout` 才恢复（零宽预载入 10 万字的简化探针本次未触发）。
  TextKit 2 的 `UITextView` 不认 `textContainer.widthTracksTextView = false`：设了以后改视图宽度，容器照样按「视图宽度减当前边距」变（iOS 27.2 模拟器日志；iOS 27.3 模拟器复测仍复现，设 500pt 后视图缩至 250pt 左右各 20pt 边距仍被改写为 210pt）。
- 常驻的 `EditorViewController` 换容器（转屏、宽窄切换、进出并排）时新旧两棵视图树会短暂并存，旧容器的 update 晚到会把编辑器抢回去，
  随后旧容器拆除时编辑器被一起摘掉，正文整块空白（深色下全黑；机制是推断，按它改后复现用例通过）。所以挂在哪儿统一由`EditorContainerController.holder(of:)`定：窗口此刻用的那套布局里最新认领的；都不在里面时取最新认领的；拆除时交还给剩下的。
  不能只看先后：横屏转竖屏时，退场的分栏会把详情列重建一次，冒出一个更新的容器来认领，有时迟迟不拆，新的那一页就一直空着（iOS 27.3 模拟器，18 Pro Max，整组用例连着跑才出现）
  （`EditorContainerController.claim(_:)`、`releaseClaim()`）。这个问题浅色、接硬件键盘时复现不出来，要用深色加软键盘试。
