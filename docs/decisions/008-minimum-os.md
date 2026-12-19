# ADR-008 最低系统：只支持 iOS / iPadOS 27.2 及以后（已定）

[返回技术决策目录](../decisions.md)

**结论。** 部署目标是 iOS / iPadOS 27.2。2026-12-06 从 27.0 提上来，理由见下面「为什么是 27.2」。

**后果。**

- 27.1、27.2 的接口直接用，不写 `if #available`。
- 本机升级 Xcode 27.3 后，日常在 iOS 27.3（24C64）模拟器运行时上测（部署目标仍为 27.2，接口可用性由编译器兜底；默认不含 `iPhone 13 mini`，需按需新建）。
  勿因 27.3 上不再复现而删掉 `docs/pitfalls.md` 中的 27.2 绕过代码；修历史 27.2 缺陷时须先确认修前在 27.3 能否复现。仅在需要确认 27.2 专属修复、收到 27.2.x TestFlight 反馈或打算删除 27.2 兜底逻辑前临时下载 27.2 运行时。
  实验工程（`spikes/*/project.yml`）的部署目标仍是 27.0，用到 27.1 起的接口时再改。
- 可以直接用 iOS 27 给 `UITextView` 开放的视口排版扩展点做行号与折叠，不必为 iOS 26 手写一套。
- 可以用 Private Cloud Compute（32K 上下文）处理长稿的提交说明。前提是加入 App Store 小型企业计划、名下每个 App 首次下载
  都不到 200 万、获批托管授权；只在 Apple 智能可用的地区提供，中国大陆暂不可用（来源见 `docs/research/ios27_recheck.md`）。
- Liquid Glass 与场景生命周期是强制的，从第一天按它设计。用 27 SDK 构建而不用场景生命周期的 App 启动不了，
  没有启动屏的 App 上架会被拒（iOS 27 发布说明）。
- 编辑器只需要在一个系统版本上验收。
- 不支持 iPad 第 8 代、iPad mini 5、iPad Air 3、2018 款 iPad Pro。按 2026-11 的第三方统计，iOS 27 约占 61%。

**为什么是 27.2**（2026-12-06 定，原来是 27.0）。iPhone Duo 相关的接口从 27.1 才有（竖排栏的 `preferredVerticalBarBehavior`、
`toolbarVerticalBehavior(_:)`，铰链，视图的保留区域，`ArrangementView`），导航栏标题对齐（`titleAlignment`、`toolbarTitleAlignment(_:)`）
从 27.2 才有。部署目标停在 27.0，用它们就得加 `if #available`，和 `AGENTS.md` 第 7 条「不写向下兼容的分支」冲突；
而竖排栏会不会出现只看构建用的 SDK，与部署目标无关，这些接口迟早要用。放弃的人很少：27.2 在 2026-10-26 推送，
2026-12 的正式版已是 27.2.1；苹果的发布记录里普通设备是从 27.0 直接升到 27.2，27.1 看起来只给了 iPhone Duo（推断），
所以定 27.1 和定 27.2 对普通设备没有区别。各点版本的占比没有找到数据（未验证）。点版本不改支持的机型。

**注意。** iOS 27 的接口比多数模型的训练数据新，写之前先查文档；可用版本、弃用版本以本机 SDK 的头文件为准（`AGENTS.md` 第 7 条）。

**已经查到的变化**（2026-12-05 查苹果的开发者文档）：

- `textView(_:shouldChangeTextIn:replacementText:)` 和 `textView(_:editMenuForTextIn:suggestedActions:)`
  标为将来弃用（文档网站显示成「27.0 弃用」，原因见下面 12-06 的复核）。改用 iOS 26 引入的多段选区版本：`textView(_:shouldChangeTextInRanges:replacementText:)`、
  `textView(_:editMenuForTextInRanges:suggestedActions:)`。只实现旧方法时，系统会把各段选区的并集传给它。
  实验 01 的列表续行已改用新方法。
- 倾斜属性 `NSAttributedString.Key.obliqueness` 和拉伸属性 `.expansion`：文档注明 TextKit 2 不支持，标为将来弃用
  （文档网站显示成「27.3 弃用」）。
- 文本视图里的链接：文档写明只有「可选中但不可编辑」的文本视图里链接才能交互。这句话写在 iOS 17 起弃用的旧代理方法页面上，
  新的文本项接口（`UITextItem`）的页面没有重申，也没有说已经放开。所以编辑器里的「长按链接」不能指望系统自带的行为，
  见 `docs/scope.md` 和实验 01 第 14 项。2026-12-06 模拟器上的实验与这个说法不一致，见下面「实验后填写」。
- 写作工具：按范围排除用代理方法 `textView(_:writingToolsIgnoredRangesInEnclosingRange:)`（iOS 18.0 起，原型已接）。
  另有一个文本属性 `writingToolsExclusion`（iOS 18.2 起），要写进文本存储才有意义，我们的样式不进文本存储，用不上。

**2026-12-06 用本机 27.2 SDK 复核时查到的**（Xcode 27.2，SDK 24B8118；来源见 `docs/research/ios27_recheck.md`）：

- 弃用版本以头文件为准。上面两条原来写的「iOS 27 弃用」「27.3 起弃用」，在头文件里都是 `API_TO_BE_DEPRECATED`（将来弃用，不带版本号）。
  文档网站把这类接口一律显示成当前版本弃用：早就标了将来弃用的 `UITableViewCell.textLabel`，网站上同样显示「27.0 弃用」。
  改用新接口的结论不变。
- `UITextView.selectedRange` 也标为将来弃用，改用 iOS 26 起的 `selectedRanges`。实验 01 的格式栏还在用旧的。
- 视口布局：iOS 27 起 `UITextView` 遵从 `NSTextViewportLayoutControllerDelegate`，子类可以覆盖 `viewportBounds(for:)`、
  `textViewportLayoutControllerWillLayout(_:)`、`textViewportLayoutController(_:configureRenderingSurfaceFor:)`、
  `textViewportLayoutControllerDidLayout(_:)`、`textViewportLayoutControllerReceivedSetNeedsLayout(_:)`，都要调 super。
  WWDC26 第 370 讲在排版时收集视口里各段的位置，画进文本视图旁边一个独立的视图，行号按段落编号；
  折叠段落另配 iOS 15 起的 `textContentManager(_:shouldEnumerate:options:)` 跳过收起的段落。配套示例代码两种都有。
  论坛上的苹果工程师还提醒：不要直接调 `layoutViewport()`，改用 `textViewportLayoutControllerReceivedSetNeedsLayout(_:)`（转述，帖子 832728）。
- 语法检查（iOS 27）：输入特性 `grammarCheckingType`，`UITextChecker` 新增语法检查，写作工具的协调器新增语法提示。
  苹果把打字时的语法建议算作 Apple 智能，中国大陆暂不可用。默认开不开、查不查中文、会不会把 Markdown 标记当成错误，
  都没写，未验证（`docs/scope.md`「拼写检查」一行）。
- Markdown 的类型标识系统自带了（`UTType.markdown`），见 ADR-007。

**2026-12-15 用本机 27.3 SDK 复核**（Xcode 27.3 / 27C47，SDK 24C60）：

- 项目导入的框架无 27.3 新增弃用或移除；上述 `API_TO_BE_DEPRECATED`、`SecureTransport` 仍可用、以及无公开文稿标签条控件和 CJK 自动间距开关的结论均不变。
- 27.3 新增的公开接口（`UINavigationController.barContainerBehavior` / `toolbarContainerBehavior(.local)`、`scrollGestureAxisLock(_:)`、`draggable(_:containerNamespace:)`、`UIPasteboardOption.concealed`）当前非刚需，部署目标维持 27.2。
- iPhone Duo 与可改尺寸的 iPhone、栏随滚动收起、按钮放不下时的优先级、关窗口前的确认，见 `docs/safari-tabs.md`。
- iOS 27.1 起 `UIView` 的默认布局边距是 0；`NSTextTable` 开放给了 UIKit，但编辑器里不用。都记在 `docs/pitfalls.md`。
- iOS 27.0 弃用：`canOpenURL(_:)`、`BGTaskScheduler.submit(_:)`（见 ADR-005）、`UIScreen` 的 `displayLink`，
  以及应用代理里的 `supportedInterfaceOrientationsForWindow`（改由场景代理提供）。
- 系统希望省电时（`systemPrefersReducedResourceUsage`，iOS 27，有对应的特征和通知），语言服务的重扫、预览的实时刷新可以放慢（还没设计）。
- 按需下载资源（`NSBundleResourceRequest`）在 iOS 27.0 弃用，苹果让改用 Background Assets。以后要按需下载 2:1 等宽的中文字体，就走它。

**实验后填写**（2026-12-06，iPad Pro 11 英寸 M5 模拟器，iOS 27.2；真机没试，推断与模拟器一致，未验证）。编辑状态下链接能否点按、长按：取决于链接属性放在哪里，与能否编辑无关。
链接属性只加在显示副本上（ADR-002 的做法）时，可编辑、不可编辑都不触发文本项的代理方法，没有系统的预览和菜单；
加在文本存储上时，可编辑、甚至正在编辑时，点按都会执行打开链接（光标落不进链接文字），长按出网页预览和系统菜单
（Open Link、Add to Reading List、Copy Link、Share，App 没有中文本地化所以是英文）。上面引的文档说法在 iOS 27.2 模拟器上不成立
　编辑器里打开链接的做法（已定，2026-12-08）：**编辑器里点按、长按链接都不打开它**，只放光标、选文字，方便修改。
要打开时，让光标或选区落在链接上，编辑菜单最前面是「打开链接」：实现 `textView(_:editMenuForTextInRanges:suggestedActions:)`，
从源码里找光标或选区所在的链接（以后再加预览、拷贝链接），原型里已能用。文档链接在新标签页打开，网页链接交给系统（原型里是打开 Safari）。
以后接外接键盘时再加 ⌘ 点按、⌘⏎，能不能和文本视图自带的手势共存，未验证。链接属性仍只加在显示副本上，不放进文本存储，
也不自己加长按手势。预览里的链接照样用 WKWebView 的长按预览和菜单。
同类写作 App 也是这样：iA Writer 在编辑区里用右键菜单、⌘ 点按或 ⌘⏎ 打开链接，预览里直接点
（[iA Writer 的 iPad 快捷键](https://ia.net/writer/support/basics/shortcuts/keyboard-shortcuts-ipad)）；Drafts 平时链接点不了，
切到「链接模式」才能点，那时不能编辑（[Drafts 的链接模式](https://docs.getdrafts.com/docs/editor/linkmode.html)）。细节见实验 01 第 14 题
