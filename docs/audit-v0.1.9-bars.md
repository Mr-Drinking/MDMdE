# 斟酌 v0.1.9 顶栏与底栏问题清单

2026-12-10。审查对象：`main` 的 `2718e1a`。只读审查，没有改代码。补上 `docs/audit-v0.1.9.md` 没覆盖的部分：
顶栏跟手收起（`MarkdownCore.ScrollChromeModel`，移植自 Chromium iOS 的全屏模型）以及它和底栏、编辑区、预览的接法；
顺带核对顶栏、底栏与 `docs/safari-tabs.md` 是否一致。交给能跑模拟器的会话照它改。

## 怎么审的

- 环境是 Linux，没有 Xcode。
  - `Packages/MarkdownCore`：Swift 6.4.3（Ubuntu 24.04）跑 `swift test`，128 个测试全部通过。
  - 另写了 6 个探针测试：照 `ScrollChromeState.handle`（`App/Sources/UI/ScrollChrome.swift:63–91`）的写法把滚动样本喂给真实的 `ScrollChromeModel`，看进度怎么变。
    探针只在临时副本里跑过，没有进仓库；场景和数字写在各条里，照抄 `handle` 的辅助代码见附录，改的时候直接写成失败的用例。
  - 对照 Chromium 主干的 `ios/chrome/browser/fullscreen/`：`ui_bundled/fullscreen_model.mm`、`ui_bundled/legacy_fullscreen_mediator.mm`、
    `ui_bundled/fullscreen_web_view_proxy_observer.mm`，以及新版的 `coordinator/fullscreen_mediator.mm`、`model/fullscreen_browser_agent.mm`。
- 没跑的：App 的编译、界面测试、任何模拟器和真机上的行为。
- 可信度：「确认」是实际运行看到的（包括探针跑真实的模型代码）；「代码推断」是读代码得出、还没跑过的。
- 严重度沿用 v0.1.3 审计：P0 崩溃、丢数据；P1 功能失效；P2 体验与规范；P3 细节。

## 作者已定的取舍（2026-12-10）

1. 编辑正文时顶栏也照常跟手收起，屏幕键盘、实体键盘一样；竖屏弹出屏幕键盘时不再强制展开。见第 5 条。
2. 窄屏底栏滑走如果在真机上测出掉帧：先做「面板收着时不建文件列表」；仍掉帧，就试不关面板的藏法；都不行，改成滚动时底栏不滑走，顶栏照旧收起。见风险第 1 条。
3. 「预览」按钮的长按菜单按设计文档，不列轻点时会用的那种方式。见第 10 条。

改完把这三处记进 `docs/decisions.md` 的 ADR-006 补记。

---

## 一、问题

### 1.【P1，模型的反应已确认；App 发出交错样本是代码推断】并排时拖编辑区，顶栏要么一碰就收、要么根本不收

路径：

1. 编辑区滚动时，`EditorViewController.scrollViewDidScroll` 先报当前行（`onTopLineChanged`），编辑区领头时 `DocumentSession` 调 `previewScrollHandler`（`DocumentSession.swift:182–189`），
   预览执行 `MDPreview.scrollToLine`，页面里 `window.scrollTo`（`PreviewWebView.swift:743–752`）。
2. 编辑区被预览带着滚时，`isProgrammaticScroll` 挡住上报（`EditorViewController.swift:892`）。预览没有对应的判断：原生 `scrollViewDidScroll` 一律报 `.scrolled`，程序滚动也报（`PreviewWebView.swift:954–956`）。
3. 两边报进同一个 `ScrollChromeState`（`DocumentTabView.swift:91–95`、`:290–292`）。模型只记一个 `yContentOffset`，每个样本都拿上一个样本的偏移算位移。
   两个滚动视图的坐标系不同：编辑区的 `adjustedContentInset.top` 是顶部安全区加顶栏留白，预览是 0（留白在网页的 CSS 里）；内容高也不同。交替进来时相邻两个样本差出几百点，方向每个样本都翻。
4. 方向一翻，模型按当前进度重定基准，这一个样本不改进度（`ScrollChromeModel.swift:182–188`，同 Chromium）。所以：
   - 预览偏移比编辑区大：第一个预览样本把进度直接打到 0，之后冻在 0，往回滚也出不来；
   - 预览偏移比编辑区小：进度冻在第一帧附近，往下滚也不收。
   哪种情况取决于这篇文稿两边排出来谁长，同一篇里不同位置也可能不一样。拖预览时没有这个问题：编辑区被带着滚时不报。

探针（真实的模型代码，编辑区和预览的样本交替喂，场景见附录）：

| 场景 | 现在 | 修好后应得 |
| --- | --- | --- |
| 只有编辑区报（对照） | 下滚 15pt 后 0.531，再上滚 60pt 回到 1 | 不变 |
| 预览偏移大于编辑区 | 第一组样本后 0.906 → 0；上滚 60pt 仍是 0；松手吸附成 0 | 同对照 |
| 预览偏移小于编辑区 | 下滚 120pt 后仍是 0.906；松手吸附成 1 | 下滚 32pt 后为 0 |

改法：手势进行中只认用户正在拖的那个滚动视图。样本带上来源（比如 `ObjectIdentifier(scrollView)`）；`dragBegan` 记下来源，
手势结束前 `scrolled`、`dragEnded`、`scrollEnded` 只收同一来源的，别的来源一律丢掉。手势之外的样本照旧（只更新基准、滚到最顶时展开，都无害）。
过滤逻辑放进 `MarkdownCore`，把上表写成先失败的用例（`AGENTS.md` 第 1 条）。

不建议只在预览那头加 `isDragging || isDecelerating` 才上报：点状态栏回到顶部是动画滚动，不算拖动也不算惯性，过滤掉以后「程序滚到最顶就展开」（`ScrollChrome.swift:75–79`）在预览里就不触发了。

验收（模拟器）：iPad 或手机横屏打开并排，在文稿开头、中间、结尾各试：拖编辑区往下约 32pt 顶栏收完，往回滚顶栏跟着出来；拖预览一样。

### 2.【P1，代码推断】来回转一次屏，窄屏底栏不见了

路径：

1. 窄屏底栏所在的常驻面板显不显示，看 `model.isScrollChromeCollapsed`（`WorkspaceShell.swift:114`）。
2. 这个标志只在 `TabDetailWorkspace` 的 `.onChange(of: scrollChrome.isCollapsed)` 里写（`WorkspaceShell.swift:853–855`），没有 `initial: true`，
   别处也不重置：全仓库只有这一处和声明（`AppModel.swift:784`）。
3. `scrollChrome` 是 `TabDetailWorkspace` 的 `@State`。窄屏与边栏布局是 `if usesSidebar { SidebarShell() } else { TabDetailWorkspace(...) }` 两个分支（`WorkspaceShell.swift:43–52`），
   手机横屏宽度不小于 560pt 就走边栏分支，窄屏那个实例连同状态一起销毁。
4. 复现：竖屏往下滚到顶栏收过一半（标志变 true，底栏滑走）→ 转横屏（实例销毁，标志留在 true）→ 转回竖屏。
   新实例从展开开始，`isCollapsed` 一直是 false，`onChange` 不触发：顶栏展开着，底栏不出来。
5. 切标签页也恢复不了：`restore()` 时进度本来就是 1，`publish` 在 `ScrollChrome.swift:102` 直接返回，`isCollapsed` 没变。
   只有在够长的文稿里往下滚过一半再滚回来才恢复；起始页上收起是停用的，恢复不了。iPad 在窄、宽之间切换（分屏、改窗口宽度）同样会触发。

改法：先改成 `.onChange(of: scrollChrome.isCollapsed, initial: true)` 止血。更稳的是不复制这份状态：把 `ScrollChromeState` 挪到 `WindowModel`（每个窗口一份），
或者让常驻面板直接读它，布局切换时就不会丢。风险第 1 条如果最后改成底栏不滑走，这一条随之取消。

验收：竖屏打开长文往下滚到底栏滑走，转横屏再转回，底栏立即出现；停在起始页时同样。可以在 `MDMdERegressionTests` 加一条：
滚到底栏消失、用 `XCUIDevice.shared.orientation` 转屏两次、断言 `sheetControlBar` 存在。

### 3.【P2，确认】只能滚一点点的短文也会收起

路径：

1. `canCollapseToolbar` 移植了，但 App 里没人用；`actionForScroll` 只拦了「内容完全放得下」（`ScrollChromeModel.swift:171`），没拦「可滚的距离不够收完」。
2. Chromium 对短内容有两道：旧模型的 `UpdateDisabledCounterForContentHeight` 直接停用；新版 mediator 在往下滚且 `!_canCollapseToolbar` 时不收，往上滚照常展开。
   移植没搬，`ScrollChromeModel.swift` 文件头「没搬的」里也没列。
3. 探针：顶部留白 103、可见高 874、内容（含底部留白）791，只能滚 20pt；收完要 32pt。滚到底进度 0.375，松手吸附成 0，完全收起，窄屏底栏也跟着滑走。

另外两处要一起改：

- `canCollapseToolbar` 的公式要先改再用。App 喂的 `contentHeight` 含底部留白、不含顶部留白（`ScrollChrome.swift:39–40`），现在的 `contentHeight > scrollViewHeight + toolbarHeightDelta`
  少算了 topInset，应为 `contentHeight + topInset − scrollViewHeight > toolbarHeightDelta`，也就是可滚距离大于收起所需的距离。
- 它的文档注释写着「取反」，代码没有取反（`ScrollChromeModel.swift:74`）。

改法：照 Chromium 新版，可滚距离不够时往下的滚动不降低进度，往上照常；内容高度变了要重算（打字、换文稿）。写成模型的用例。

验收：探针场景松手后进度为 1；模拟器里打开一篇只比屏幕长一点的文稿，滚到底，顶栏、底栏都不动。

### 4.【P2，确认】滚到底以后，底栏不会回来

路径：Chromium 在「已经完全收起、又在页面底部开始拖」时把工具栏放出来（`legacy_fullscreen_mediator.mm` 的 `FullscreenModelScrollEventStarted`，`kBottomReached`；
新版 `fullscreen_mediator.mm` 的 `_startedDragAtBottom`）。移植只搬了 `FullscreenModelScrollEventEnded`；`isScrolledToBottom` 只在模型里用来忽略到底以后的回弹。

探针：内容 5000、可见 874，滚到底收起后在底部再拖一次，进度仍是 0。

影响：窄屏读到文末时，返回、前进、标签页都在滑走的底栏里，要先往回滚一点或者点小胶囊。

改法：`dragBegan` 时如果已经到底、进度为 0、能收起（用第 3 条改好的 `canCollapseToolbar`），就带动画展开。按 Chromium 的时机，在底部再拖一次时展开，
不在第一次滚到底时就展开（作者要求照抄 Chrome）。内容的底部留白固定（`expandedBottomChromeInset` 是 80pt，不随底栏变），展开后最后一行不会被底栏挡住，不用像 Chromium 新版那样再补滚一下。

验收：长文滚到底、顶栏收起后，在文末再往下拖一次（手指往上推），顶栏、底栏都出来。

### 5.【P2，代码推断；按作者取舍改】编辑正文时顶栏也照常跟手收起

现状：

- 键盘是否弹出只看 `keyboardWillShow` / `keyboardWillHide`（`WorkspaceShell.swift:836–848`）。弹出时竖屏强制展开并停用收起（`forcedChromeProgress`，`:684–688`；
  `handleScrollChromeUpdate`，`:877–880`；弹出那一刻还调 `restoreChrome()`），横屏手机强制收起。
- 接实体键盘时 iOS 27.2 不发键盘通知（`AGENTS.md`「已知的坑」），顶栏照常跟手收起：两种键盘表现不同。
- 这两个通知整个 App 都收到，`TabDetailWorkspace` 没按窗口过滤：iPad 多窗口时别的窗口弹键盘，这个窗口也被强制。`WorkspaceShell` 那边已经用 `SoftwareKeyboard.coveredHeight(note, in: ownWindow)` 过滤（`:99–103`）。

作者定：编辑正文时顶栏照常跟手收起，屏幕键盘、实体键盘一样。

改法：

- 常规高度（竖屏手机、iPad）弹出屏幕键盘时，不再强制展开、不再停用收起，也不再调 `restoreChrome()`。
- 横屏手机（紧凑高度）弹出屏幕键盘时维持现状：固定收起、模型停用。这是 v0.1.3 审计第四节 P1 的做法，不在这次的取舍里。
- 判断屏幕键盘按本窗口过滤，和 `WorkspaceShell` 用同一个 `SoftwareKeyboard`。
- `effectiveMinimized`（`:675–681`）跟着改：只有横屏手机弹出屏幕键盘时强制，其余看 `scrollChrome.isCollapsed`。

验收：竖屏用屏幕键盘、用实体键盘编辑时拖动正文，顶栏一样跟手收起；横屏手机弹出屏幕键盘时顶栏仍固定收起；iPad 开两个窗口，一个弹键盘，另一个的顶栏不受影响。

### 6.【P3，代码推断】吸附动画中途再按下，顶栏跳一下

路径：`.scrollEnded` 立刻把模型进度设成目标值（`ScrollChrome.swift:84–86`），屏幕上还在播 0.28 秒的 `.snappy` 动画。这期间再按下、往和吸附相反的方向拖，
新基准按目标值算，第一个不带动画的更新让顶栏从动画中间直接跳到新值。Chromium 在新一次滚动开始时先停掉动画，把模型进度同步成动画当下的值
（`FullscreenModelScrollEventStarted` 里的 `StopAnimating(true)`）。

改法：吸附动画期间收到 `dragBegan`，用动画当下的进度作模型的起点。SwiftUI 读不到动画中途的值，可以自己算（记下起止值和开始时间，换成能算的曲线），
或者把这一跳本身做成很短的动画。

验收：松手后 0.3 秒内再反向拖，顶栏不跳。

### 7.【P3，代码推断】回到前台时不复位

Chromium 新版在 App 进后台、回前台时把工具栏放出来（`fullscreen_mediator.mm` 的 `applicationDidEnterBackground`、`applicationWillEnterForeground`）。这里没有：
回来时顶栏还是收起的小胶囊，窄屏底栏也不在。改法：本窗口的 `scenePhase` 变为 `.active` 时 `restoreChrome()`。

### 8.【P3，代码推断】收起后的小胶囊点按区只有 28pt 高

`MinimizedAddressPill`（`AddressBarView.swift:11–40`）的按钮是 28pt 高（`:33`），外面的边距不在按钮里，低于 44pt；`.caption` 字号放大后在 28pt 里会被裁。
改法：看得见的胶囊不变，点按区扩到 44pt 高；高度随字号放大。

### 9.【P3，代码推断】不可用的按钮，VoiceOver 读不出不可用

返回、前进、预览不可用时只把图标变灰（`BottomActionBar.swift:143`、`:242`、`:374`）。为了保留长按菜单没有用 `.disabled`，VoiceOver 仍读成可用。
改法：不可用时补 `accessibilityValue`（比如「不可用」）。另外，预览按钮在非文稿页长按时菜单是空的（`:356–369` 只在 `isDoc` 时有内容）。

### 10.【P3，代码推断；按作者取舍改】「预览」长按菜单列出了轻点会用的那种方式

设计（`docs/safari-tabs.md` 底栏表第 4 行）：长按「列出当前未选择的其他预览方式临时使用」。实现把「自动」以外的方式全列了出来（`BottomActionBar.swift:351–353`）。

作者定：按设计文档。

改法：排除轻点时会用的那一种。设置是「自动」时按当前能不能并排换算（能就算「并排」，不能算「在当前标签页预览」）；设置是「并排」但放不下时同样算「在当前标签页预览」，
规则同 `AppModel.showPreview`（`AppModel.swift:1785–1804`）。宽屏顶栏的同一个按钮（`WideTrailingToolsCapsule`）用的是同一个视图，一起生效。

### 不在这次范围

「更多」菜单比设计少了「历史版本/时间线」「查找文件引用」「打开 Git 工作台」：分别要等 Git 和语言服务接进来（`docs/audit-v0.1.9.md` 第二节），不是栏的问题。

---

## 二、需要在模拟器、真机上确认的风险

1. **底栏滑走的开销。** 滑走靠关掉、再重新弹出常驻面板（`WorkspaceShell.swift:56–66`、`:114`），每次弹出都重建 `PersistentFileSheet`（导航栈、文件列表），又正赶上手指在滚。
   来回翻转不是问题：探针里手指在阈值附近抖 1pt，0.5 秒内最多翻转 1 次（方向一反转，那个样本不改进度）。要看的是单次重新弹出的开销：Instruments 的 Hitches，以及录屏看滚动中底栏回来那一下。
   作者定的处理顺序：掉帧 → 面板收在最低一档时不建文件列表 → 仍掉帧 → 试不关面板的藏法（保持弹出，只把内容和玻璃藏起来）→ 都不行 → 改成滚动时底栏不滑走，顶栏照旧收起（第 2 条随之取消）。
2. **顶栏高度每帧变，下面整块的安全区也每帧变。** 顶栏在 `safeAreaBar` 里（`WorkspaceShell.swift:806–808`），`ProgressiveTopChrome` 的高度随进度变（`ScrollChrome.swift:157`）。
   编辑区、预览忽略了安全区，UIKit 视图的 frame 不动；但页面本身的 frame 随安全区变，`DocumentSessionContentView.contentBody` 的 `GeometryReader`（`DocumentTabView.swift:207`）会每帧重算，
   两个 representable 每帧 update，和 ADR-006 0.1.7 补记里「整页不跟着每帧重算」的本意不一致。
   验法：收起手势中给 `GFMPreviewWebView.updateUIView`、`EditorHostView.updateUIViewController` 计数。可能的改法：在 `currentPageView` 这一层就忽略顶部安全区
   （内容位置本来就靠传进去的 `topSafeArea + chromeTopInset`），页面的 frame 不再随顶栏变；改后确认顶栏后面的边缘虚化仍跟着变矮。
   顺带：`GFMPreviewWebView.updateUIView` 每次都调 `onRegisterReloadHandler`（`PreviewWebView.swift:560–562`），它写的是 `DocumentSessionContentView` 的 `@State`（`DocumentTabView.swift:307–309`），
   是在视图更新过程中改状态。看控制台有没有 SwiftUI 的「Modifying state during view update」；有就改成只在 `makeUIView` 注册一次，或者存在不触发刷新的地方。
3. **宽屏标签条的玻璃在渐隐时可能画错。** 标签条是 UIKit 的 `UIVisualEffectView` + `UIGlassEffect`（`TabStripView.swift:93–96`），收起时跟着顶栏被 SwiftUI 的 `.opacity` 渐隐（`ScrollChrome.swift:140`）。
   `UIVisualEffectView` 的文档说，它或任何父视图的 alpha 小于 1 时，很多效果会画错或不显示。SwiftUI 的 `glassEffect` 渐隐录屏验证过，这条 UIKit 的没有。
   验法：宽屏开两个以上标签，慢慢拖到半收，录屏逐帧看标签条。画错的话：收起一开始就让标签条整条退场（不渐隐），或者在动画里改它的 `effect`。
4. **惯性中用手指按停、不拖。** UIKit 如果不回调 `scrollViewDidEndDecelerating`，模型停在 `isScrolling = true`，进度停在半截、不吸附，直到下一次拖动。
   验法：快速甩一下，在顶栏收到一半时按住停下再松开。不回调的话要另找信号（比如滚动视图 pan 手势的状态）当作停稳。
   Chromium 对「程序改 `contentOffset` 打断惯性」有同类补丁（`fullscreen_web_view_proxy_observer.mm` 的 `webViewScrollViewDidScroll:`）。

---

## 三、核对过、没问题的

- `ScrollChromeModel` 与 Chromium 平滑滚动分支逐段一致：忽略回弹的条件、方向反转时重定基准、`UpdateBaseOffset` / `UpdateProgress` 的公式、松手过半吸附。7 个用例通过。
- 界面喂进去的量是对的：`topInset` 取 `adjustedContentInset.top`，`contentHeight` 加上了底部留白，「到底」「放得下」的判断与滚动视图的真实范围一致。
- 编辑区的程序滚动（`isProgrammaticScroll`）不报；点小胶囊、换标签页时清掉 `isScrolling`，剩下的惯性不会马上又把栏收回去，效果等同 Chromium 的 `IgnoreRemainderOfCurrentScroll`。
- 文件面板的顶栏用 iOS 27 的 `toolbarMinimizationBehavior(.onScrollDown, for: .navigationBar)`，是系统控件。
- 顶栏、底栏的按钮和菜单与 `docs/safari-tabs.md` 一致（第 10 条和「不在这次范围」除外）：窄屏 5 个按钮、「切换标签页」模式下最右的 `>` 变 `+`、
  各按钮的长按菜单、宽屏 `[边栏] [< >] [地址栏] [⋯ 👁 ⧉]`、地址栏的长按菜单。

---

## 四、建议的修复顺序

1. 第 2 条：先加 `initial: true` 止血，再决定状态挪不挪。
2. 第 1 条：来源过滤放进 `MarkdownCore`，先写失败的用例（附录的场景）。
3. 第 3、4 条：在模型里补 Chromium 的两条规则，带用例。
4. 第 5 条（作者已定）。
5. 第 6–10 条。
6. 风险 1–4 在模拟器、真机上确认；第 1 条按作者定的顺序处理。

改完：三处取舍记进 ADR-006 补记；更新 `ScrollChromeModel.swift` 文件头的「没搬的」；按 `AGENTS.md` 第 2 条列真机验收清单。这份清单用完后照 v0.1.3 的先例删掉。

---

## 附录：探针

照抄 `ScrollChromeState.handle`（去掉 SwiftUI 动画），放在 `MarkdownCoreTests` 里就能跑。改了 `handle` 或者把过滤挪进模型以后，按新接口调整。

```swift
import XCTest
@testable import MarkdownCore

private struct Sample {
    enum Phase { case dragBegan, scrolled, dragEnded, scrollEnded }
    let phase: Phase
    let offsetY, topInset, contentHeight, viewportHeight: Double
}

/// 照抄 App/Sources/UI/ScrollChrome.swift 的 ScrollChromeState.handle
private struct StateMirror {
    var model = ScrollChromeModel(toolbarHeightDelta: 32)   // 窄屏两种顶栏只差约 14pt，按代码取下限 32

    mutating func handle(_ s: Sample, isEnabled: Bool = true) {
        model.topInset = s.topInset
        model.contentHeight = s.contentHeight
        model.scrollViewHeight = s.viewportHeight
        model.isEnabled = isEnabled
        switch s.phase {
        case .dragBegan:
            model.setYContentOffset(s.offsetY)
            model.setDragging(true)
            model.setScrolling(true)
        case .scrolled:
            model.setYContentOffset(s.offsetY)
            if !model.isScrolling, s.offsetY <= -s.topInset + 1, model.progress < 1 {
                model.resetForNavigation()
            }
        case .dragEnded:
            model.setDragging(false)
        case .scrollEnded:
            model.setDragging(false)
            if let target = model.setScrolling(false) { model.animationEnded(withProgress: target) }
        }
    }
}

// 编辑区：adjustedContentInset.top = 顶部安全区 + 顶栏留白（取 103）；预览：留白在 CSS 里，adjustedContentInset.top = 0
private func editor(_ p: Sample.Phase, _ y: Double) -> Sample {
    Sample(phase: p, offsetY: y, topInset: 103, contentHeight: 20_000, viewportHeight: 874)
}
private func preview(_ p: Sample.Phase, _ y: Double) -> Sample {
    Sample(phase: p, offsetY: y, topInset: 0, contentHeight: 30_000, viewportHeight: 874)
}
```

| 场景 | 喂法 | 现在 | 修好后应得 |
| --- | --- | --- | --- |
| 对照 | `editor(.dragBegan, 2000)`；5 次每次 +3pt；再 20 次每次 −3pt | 0.531，然后 1 | 不变 |
| 并排，预览靠下（第 1 条） | 同上，每个编辑区样本后跟一个 `preview(.scrolled, e * 1.4 + 100)`；最后 `editor(.scrollEnded, e)` | 第一组后 0；上滚后仍 0；吸附 0 | 0.531，然后 1；吸附 1 |
| 并排，预览靠上（第 1 条） | 40 次每次 +3pt，每个后跟 `preview(.scrolled, e * 0.6)`；最后 `scrollEnded` | 0.906；吸附 1 | 0；吸附 0 |
| 短文（第 3 条） | `topInset` 103、`contentHeight` 791、`viewportHeight` 874；从 −103 拖到 −83；`scrollEnded` | 0.375；吸附 0 | 1；吸附 1 |
| 到底（第 4 条） | `contentHeight` 5000；从底部上方 200pt 每次 +10pt 滚到底并 `scrollEnded`；在底部再 `dragBegan` | 0 | 1（或展开动画的目标为 1） |
| 阈值附近抖动（风险 1） | 进度到 0.5 后，每 2 帧 +1pt、2 帧 −1pt，共 30 帧 | `isCollapsed` 翻转 1 次 | 仅供参考 |
