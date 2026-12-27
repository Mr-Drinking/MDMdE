# ADR-008 最低系统：只支持iOS / iPadOS 27.2及以后（已定）

[返回技术决策目录](../decisions.md)

只写现在有效的规则（`AGENTS.md`规则18）。整理前带日期的记录在`git show a987b8b:docs/decisions/008-minimum-os.md`，只供查证。

## 结论

- 部署目标是iOS / iPadOS 27.2（`project.yml`）。27.1、27.2的接口直接用，不写`if #available`。
- 27.3新增的公开接口（`UINavigationController.barContainerBehavior`、`toolbarContainerBehavior(_:)`、`scrollGestureAxisLock(_:)`、`draggable(_:containerNamespace:)`、`UIPasteboardOption.concealed`）当前非刚需，部署目标维持27.2。
- 不支持iPad第8代、iPad mini 5、iPad Air 3、2018款iPad Pro。

## 为什么是27.2

- iPhone Duo相关的接口从27.1才有：竖排栏的`preferredVerticalBarBehavior`、`toolbarVerticalBehavior(_:)`，铰链，视图的保留区域，`ArrangementView`。导航栏标题对齐（`titleAlignment`、`toolbarTitleAlignment(_:)`）从27.2才有。部署目标停在27.0，用它们就得加`if #available`，和`AGENTS.md`规则7冲突。
- 竖排栏会不会出现只看构建用的SDK，与部署目标无关（[苹果的说明](https://developer.apple.com/iphone-duo/prepare/)），这些接口迟早要用。
- 放弃的人很少。按TelemetryDeck的统计，2026年11月底iOS 27约占61%（[大版本](https://telemetrydeck.com/survey/apple/iOS/majorSystemVersions/)），其中绝大多数已经是27.2，27.0不到一成、还在下降（[点版本](https://telemetrydeck.com/survey/apple/iOS/minorSystemVersions/)）。样本含iPad，偏欧美的独立开发者App。
- 27.1只给iPhone Duo，普通设备从27.0.1直接升到27.2（[苹果的安全更新列表](https://support.apple.com/en-us/100100)，2026-12-22查），所以定27.1和定27.2对普通设备没有区别。点版本不改支持的机型。

## 在哪个系统上测

- 编辑器只需要在一个系统版本上验收。日常在iOS 27.3模拟器上测，接口能不能用由编译器按部署目标兜底。
- 27.2的运行时平时不装，只在这三种情况下临时下载：要确认27.2专属的修复，收到27.2.x的TestFlight反馈，打算删除27.2的兜底逻辑。
- 不要因为27.3上不再复现，就删掉`docs/pitfalls/`里记着的27.2绕过代码。修历史上27.2的缺陷时，先确认修前的代码在27.3能否复现。
- 实验工程的部署目标各写各的（`spikes/*/project.yml`，有的还是27.0），用到27.1起的接口时再改。

## iOS 27的硬性要求

- 场景生命周期和启动屏：用27 SDK构建而不用场景生命周期的App启动不了，没有启动屏的App上架会被拒（iOS 27发布说明）。`project.yml`里的`UIApplicationSceneManifest`、`UILaunchScreen`不能去掉。
- Liquid Glass也是强制的，界面按它设计。

## 编辑器用到的接口

- **多段选区**：用iOS 26引入的带`Ranges`的代理方法和`selectedRanges`，旧的都标为将来弃用（哪几个见`AGENTS.md`「已知的坑」）。只实现旧方法时，系统会把各段选区的并集传给它。
- **视口排版**：iOS 27起`UITextView`遵从`NSTextViewportLayoutControllerDelegate`，子类可以覆盖`viewportBounds(for:)`、`textViewportLayoutControllerWillLayout(_:)`、`textViewportLayoutController(_:configureRenderingSurfaceFor:)`、`textViewportLayoutControllerDidLayout(_:)`、`textViewportLayoutControllerReceivedSetNeedsLayout(_:)`，都要调super。
  - 行号（`LineNumberModule`）照WWDC26第370讲：在排版时收集视口里各段的位置，按段落编号。讲里画在文本视图旁边，我们画在文本视图里面、文字底下（[ADR-006](006-main-ui-tabs.md#预览与编辑区)）。
  - 标题折叠还没做，另配iOS 15起的`textContentManager(_:shouldEnumerate:options:)`跳过收起的段落，同一讲的示例代码里有。
  - 不要直接调`layoutViewport()`，改用`textViewportLayoutControllerReceivedSetNeedsLayout(_:)`（论坛上苹果工程师的提醒，转述，[帖子832728](https://developer.apple.com/forums/thread/832728)）。
- **写作工具**：按范围排除用代理方法`textView(_:writingToolsIgnoredRangesInEnclosingRange:)`（iOS 18.0起，`WritingToolsModule`）。另有一个文本属性`writingToolsExclusion`（iOS 18.2起），要写进文本存储才有意义，我们的样式不进文本存储，用不上。
- **语法检查**（iOS 27）：输入特性`grammarCheckingType`，`UITextChecker`和写作工具的协调器也有对应的接口。苹果把打字时的语法建议算作Apple智能（中国大陆的情况见下面「其他接口」）。默认开不开、查不查中文、会不会把Markdown标记当成错误，都没写，**未验证**。
- **没有公开接口的**：文稿标签条（`TabsPickerStyle`是分段选择器），中西文自动间距的开关。
- TextKit 2不支持倾斜（`obliqueness`）、拉伸（`expansion`）属性；`NSTextTable`开放给了UIKit，但编辑器里不用。都见[编辑器排版的坑](../pitfalls/editor-layout.md)。

## 编辑器里的链接

**编辑器里点按、长按链接都不打开它**（已定），只放光标、选文字，方便修改。

- 要打开时，让光标或选区落在链接上，编辑菜单最前面是「打开链接」，指向别的文稿、设置的再给另一种打开方式，最后是「拷贝链接」；页内锚点只给「拷贝链接」。做法是从源码里找光标或选区所在的链接（`LinkActionModule`）。以后再加预览。
- 编辑器和预览打开链接是同一套规则（`WindowModel.openMarkdownLink`）：指着文稿、设置的按设置在新标签页或当前标签页打开，指得到哪里见[ADR-004](004-language-service.md#指到哪里)；网页、邮件、电话、短信链接先问，再交给系统；别的App的不打开，说明不支持。预览里的长按菜单见[ADR-003](003-preview-pipeline.md#对不可信文稿设防)。
- 链接只在显示副本上着色，不加链接属性，也不自己加长按手势。链接属性不能放进文本存储（[ADR-002](002-semantic-styling.md)）：系统自带的点按和长按只认那里的属性，放进去以后正在编辑时一点就打开，光标落不进链接文字（见[编辑器排版的坑](../pitfalls/editor-layout.md)，试验在实验01第14题）。
- 以后接外接键盘时再加⌘点按、⌘⏎，能不能和文本视图自带的手势共存，**未验证**。
- 同类写作App也是这样（2026-12-22查）：iA Writer在编辑区里用⌘点按或⌘⏎打开链接，预览里直接点（[快捷键](https://ia.net/writer/support/basics/shortcuts)）；Drafts默认要切到「链接模式」才能点，那时不能编辑（[链接模式](https://docs.getdrafts.com/docs/editor/linkmode)）。

点按、长按只放光标，编辑菜单里打开链接，都只在模拟器上看过，真机**未验证**。

## 其他接口

- iOS 27.0弃用，不要再用：`canOpenURL(_:)`、`BGTaskScheduler.submit(_:)`、`UIScreen`的`displayLink`（换成什么见`AGENTS.md`「已知的坑」），以及应用代理里的`application(_:supportedInterfaceOrientationsFor:)`（改由场景代理提供）。
- 弃用版本以头文件为准（`AGENTS.md`规则7）。头文件里标`API_TO_BE_DEPRECATED`（将来弃用，不带版本号）的，文档网站照样显示一个弃用版本：早就标了将来弃用的`UITableViewCell.textLabel`，网站上显示「27.0弃用」（2026-12-22查）。
- 按需下载资源（`NSBundleResourceRequest`）在iOS 27.0弃用，苹果让改用Background Assets。以后要按需下载2:1等宽的中文字体，就走它。
- 系统希望省电时（`systemPrefersReducedResourceUsage`，iOS 27，有对应的特征和通知），语言服务的重扫、预览的实时刷新可以放慢（还没设计）。
- 可以用Private Cloud Compute（32K上下文）处理长稿的提交说明。前提是加入App Store小型企业计划、名下每个App首次下载都不到200万、获批托管授权；只在Apple智能可用的地区提供（[苹果的说明](https://developer.apple.com/private-cloud-compute/)，2026-12-22查）。
- Apple智能在中国大陆从27.3起开放了一部分功能，写作工具在内（[苹果的清单](https://support.apple.com/en-us/127035)，2026-12-22查）。打字时的语法建议、Private Cloud Compute、Foundation Models不在清单里，能不能用**未验证**。

写在别处的：

- iPhone Duo与可改尺寸的iPhone：[主界面设计](../safari-tabs.md#系统控件策略与-iphone-duo)、[ADR-006](006-main-ui-tabs.md#宽窄与分栏)。
- 栏随滚动收起：[ADR-006](006-main-ui-tabs.md#顶栏)。
- Markdown的类型标识`UTType.markdown`：[ADR-007](007-workspace/open-and-workspaces.md#文件类型)。
- iOS 27.1起`UIView`的默认布局边距是0：[布局与尺寸的坑](../pitfalls/layout-and-sizing.md)。
- Secure Transport还能不能用：[ADR-005](005-git-libgit2.md)。
- 按钮放不下时的优先级、关窗口前的确认，还没用上：接口记在`docs/research/ios27_recheck.md`。
