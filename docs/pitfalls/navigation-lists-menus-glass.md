# 已知的坑 · 导航栏、列表、菜单与玻璃

[返回目录](../pitfalls.md)

- 菜单项不要按「会话已经存在」决定显不显示。会话池的字典和标签页到会话的绑定都不参与观察，会话在文稿页求值时才建，
  菜单可能先求值、看到没有会话就藏起项目，之后建好也不刷新。显示只判断能不能，轻点时再取会话（`DocumentShareMenuItems`、
  `WindowModel.menuSession`）。界面上是否真会藏起**未复现**，由读代码确定。

- `.contextMenu` 挂在 `glassEffect` 里面时，菜单预览只有里面的内容，没有玻璃。贴着屏幕顶边的预览会被系统往下挪出边距，
  玻璃留在原地，内容就和玻璃分开了（地址栏：iPhone 竖屏约 16pt，iPad 全屏约 22pt，iOS 27.2 模拟器）。菜单要挂在玻璃外面。
  这时玻璃里如果包着 UIKit 输入框，点它没反应，所以输入框要叠在玻璃上面的一层，不放进菜单范围（`AddressCapsule`）。
- 几块玻璃放进一个`GlassEffectContainer`，玻璃就由容器来画，不在各自的视图里了。其中带`.contextMenu`的那一块，菜单挂在玻璃外面也抬不起来：长按时灰在原处，只多一圈影子
  （iPad，iOS 27.3模拟器，整排顶栏放进容器时的地址胶囊）。所以顶栏（`CompactTopBar`、`WideTopBar`）不套容器：苹果建议套，取背景从4次减到1次，抵不过这一条。
  只套不带菜单的左边两块，长按正常，可只少取1次，不值得。
- 玻璃取的背景包括垫在它下面的一切，同一个`GlassEffectContainer`里先画的也算，把底和玻璃放进一个容器挡不住（iOS 27.3模拟器）。
  标签条的胶囊下面是灰的轨道，普通玻璃在浅色下偏灰（正中242，Safari是253）、深色下偏亮（82，Safari是66），用`.tint`补（`TabStripStyle.glass`）。
- 导航栈里的内容不想给主屏指示条留底部安全区时，`.ignoresSafeArea(.container, edges: .bottom)` 要挂在导航栈里面（`safeAreaBar` 之后）：
  挂在 `NavigationStack` 外面不起作用，导航栈照样把安全区传给里面（iOS 27.2 / 27.3 模拟器实测）。
- 导航栏的大标题（含 `.inlineLarge`）只能在导航栏边距处，挪不动：放进 `ToolbarItem(placement: .title)` 会被居中、系统还另起一行画大标题；
  留着标题再 `.toolbar(removing: .title)` 去不掉，`.topBarLeading` 的项反被挤到右边。要对齐别的东西，就不设系统标题，
  在 `.topBarLeading` 放自己的字（`.sharedBackgroundVisibility(.hidden)`，字要 `.fixedSize()`，否则只给约 36pt 宽、被裁掉）。
- `List(.insetGrouped)`把每一节的行都照半径26点的圆角卡片裁，行没有底色（`.listRowBackground(Color.clear)`）、边距清零也照裁：贴着左下角的字缺一角，玻璃卡片的描边、阴影全没了。
  不是卡片的东西（大标题、横幅）放进节的`header`，那里不裁，可以只有`header`没有行。里面没写字号的图标会跟着分区标题变大，补`.font(.body)`（iOS 27.3模拟器，`StartPageView`）。
- 按钮里的 `.foregroundStyle(.primary)` 是相对当前前景样式的层级，在列表行按钮里等于强调色，文字会变蓝；要黑字用 `Color.primary`。
- 给 `Menu` 挂 `.tint(.primary)` 会渗进菜单项，把里面 `role: .destructive` 的图标染黑、只剩文字是红的（iOS 27.3 模拟器，`TabsOverviewButton`）。按钮图标要黑的直接在 `label` 里写 `.foregroundStyle(Color.primary)`，不给 `Menu` 设 `.tint`。
- 往下滚时整条导航栏收起、反向滚就恢复（「查找」的效果），用 iOS 27 的 `toolbarMinimizationBehavior(.onScrollDown, for: .navigationBar)`，sheet 里也能用。
- SwiftUI 的 `ShareLink` 放进 `.contextMenu` 里的 `ControlGroup` 时点击没有任何反应（iOS 27.2 iPhone 与 iPad 模拟器均复现；2026-12-15 iOS 27.3 `iPhone 18 Pro` 模拟器最小复现中，传 `String` 以及在 `sheet` / `NavigationStack` / `List(.sidebar)` 内传真实文件或文件夹 `URL` 均已能弹出 `ActivityListView`，但 iPad、完整 `PersistentFileSheet` 嵌套与真机未验证）。
  因部署目标仍为 27.2，且共享前要先落盘、弹的时候要钉住窄屏常驻面板，文件面板与地址栏的共享继续用普通 `Button` 调 `WindowModel.shareFileTreeItem(_:)`（先落盘再由 `ShareSheetPresenter` 呈现 `UIActivityViewController`，并算进 `hasAnyModalPresented`）。
- 窄屏 `List(.sidebar)` 里嵌套 `DisclosureGroup` 时，每行底部分隔线默认对齐该行自己的文字左缘，子目录末项下方接较浅层级行时细线会缩在右边错位；
  按相邻两行里较浅的层级通过 `.alignmentGuide(.listRowSeparatorLeading)` 向左回退对应级数（每级 20pt，规则见 `MarkdownCore.FileTreeSeparatorRules`）。
- 字号调到辅助功能那几档（AX1 起）时，列表行里的 `Label` 改成文字绕着图标排：换行以后从图标底下写起，行分隔线也跟着从图标左边起。
  平时分隔线对齐文字，这时看着像图标「压在线上」。文件面板、大纲都这样，是系统的排法，不用改（iOS 27.3 模拟器，辅助功能「大」一档截图对照）。
- SwiftUI 用 `.blendMode(.destinationOut)` + `.compositingGroup()` 做的镂空角标图标放进 iPad `NavigationSplitView` 液态玻璃侧边栏时，
  侧边栏 vibrancy 会把镂空缝隙糊淡；在 `.foregroundStyle` 之后加随动态字体缩放的留白包裹 `.padding(canvasPadding).drawingGroup().padding(-canvasPadding)` 先离屏栅格化再交给侧边栏着色即可保持锐利且在 AX3–AX5 大字号下不裁切；另外对非正方形图标（如 `icloud.fill`）不能用放大一份做镂空（横竖间距不等），须用等比例 12 方向径向偏移扩展保证四周间距一致（`ICloudFolderIcon`）。
- SwiftUI `List(.sidebar)` 中，`DisclosureGroup` 的 `label:` 上挂 `.listRowBackground(...)` 会被系统忽略；必须挂在 `DisclosureGroup` 本身上，并在子行未高亮时显式恢复默认底色（窄屏分组卡片为 `Color(.secondarySystemGroupedBackground)`，宽屏边栏为 `Color.clear`），否则父级高亮会继承渗透给无关的兄弟子行（曾在 0.3.2 的路径高亮中实测，iOS 27.3 模拟器复测仍被忽略；现已改回单行 `List(selection:)`，不再需要）。
- `List(selection:)` 的选中在 XCUITest 里不体现在单元格上：单元格的 `isSelected` 一直是 false，标签也是空的；
  行里的按钮自己加的 `.accessibilityAddTraits(.isSelected)` 才读得到（iOS 27.3 iPad 模拟器）。
  外接键盘的方向键在边栏列表里移动选中，UI 测试做不出来：第一下 Tab 就把焦点给了编辑区（之后的 Tab 插进正文），
  Shift、Control、Option 加 Tab 和 Esc 都进不了边栏。托管列表后手动调集合视图的 `didSelectItemAt`，SwiftUI 的选中绑定不跟；
  `UIFocusSystem.requestFocusUpdate(to:)` 在 iPad 上能把焦点移到某一行，集合视图的 `selectionFollowsFocus` 也是真，选中却不跟过去
  （iPhone 竖屏没有焦点系统，`UIFocusSystem.focusSystem(for:)` 是 nil）。这类按键只能在真机上验（模型层见 `FileTreeHighlightTests`）。
- `.selectionDisabled(true)` 挂在 `DisclosureGroup` 上会连带它展开出来的子行：子行在集合视图里选不中（`shouldSelectItemAt` 为 false），
  `List(selection:)` 绑定的值指着它也不选中、不画选中底色，外接键盘的方向键也停不上去。子行自己再挂 `.selectionDisabled(false)` 就好，里层的生效；
  没有标签的文件夹行本来就选不中（iOS 27.3 模拟器，托管列表对照实测）。文件树的文件夹行在 `1ab628a`（v0.3.2-35 审计修复）加上这一句以后，
  文件夹里的当前文稿就没有选中底色了（`e0c679f` 在 iPhone、iPad 上截图确认过）。
- 文件夹行的`.swipeActions`要挂在`DisclosureGroup`的`label:`上，不能挂在`DisclosureGroup`本身上：挂在外面会原样加给它展开出来的每一行，
  逐层累加，子行自己的`.swipeActions`盖不掉它。三层深的文稿左滑有6个按钮，右滑有3个「收藏」。排在边上的是这一行自己的，往里依次是上级、再上级文件夹的：
  靠里的「删除」删的是文件夹，「收藏」不问就收藏文件夹；一滑到底执行的是这一行自己的。根文件夹的「删除」同样会渗下去
  （外部文件夹的「移除」是同一段代码，没单独测）。挂在标签上时整行连同展开箭头照样跟着滑，只有一份（iOS 27.3模拟器，iPhone、iPad横竖屏实测）。
  反过来，`.listRowInsets`写在标签里不起作用，要挂在`DisclosureGroup`本身上（iOS 27.3模拟器，搜索结果的`SearchHitRow`）。
  和上面的`listRowBackground`、`selectionDisabled`是同一类：往`DisclosureGroup`本身上挂行修饰符，先想想子行会不会也得到一份。
  测试要数按钮个数，取`firstMatch`发现不了（`testSwipeButtonsBelongToTheSwipedRow`、`testRootFolderSwipeButtonStaysOnItsOwnRow`）。
- 卡片整块带`.glassEffect(.regular.interactive(), …)`、里面放`Menu`时，菜单弹出来盖着卡片的那一截点不中，没盖着的正常（iOS 27.3模拟器）。
  放菜单的卡片用`.regular`（`BannerCard`的`hasMenu`），别的照样有响应。
- `List` 的 `.swipeActions` 里，点了以后还要弹确认框、不一定真删的按钮，不能给 `role: .destructive`。带这个角色时，SwiftUI 认定按钮的动作会当场删掉这一行的数据：它在调用动作**之前**先对底下的 `UICollectionView` 做一次删行的批量更新（调用栈里是 `UISwipeOccurrence` → `UIContextualAction` 的处理闭包 → `UICollectionViewListCoordinatorBase.destructiveAction(collectionView:indexPath:useOnDelete:)` → `performBatchUpdates`）。数据没变，集合视图就比 SwiftUI 的数据少一行：确认框开着的时候，同一节末尾的那一行不见了；确认后真的删掉这一行，就抛 `NSInternalInconsistencyException`，崩在 `-[UICollectionView _Bug_Detected_In_Client_Of_UICollectionView_Invalid_Number_Of_Items_In_Section:]`（「更新前 6 行、更新后 6 行、删 1 行」）。在 iPad 边栏的文件列表上查实（iOS 27.3 模拟器，`testRenameRightAfterCreateKeepsLatestText`）：带角色的构建 5 轮全崩，给 `performBatchUpdates` 挂日志探针能看到动作之前那次删行；去掉角色后 5 轮全过，那次删行也没有了。崩不崩还看时序：同一份带角色的代码配早先那版用例，约 15 轮只崩 1 次，有几轮确认框弹出时行数又对上了，怎么对上的没查明。iPhone 上没崩过，没单独查；真机未验证。要红色就用 `.tint(.red)`（`FileTreeView.swift` 里的 `ConfirmedDeleteSwipeButton`）。长按菜单里的 `.destructive` 只管颜色，不受影响。
- 侧边栏样式的列表里，`Section(isExpanded:content:header:)`的标题上挂`.contextMenu`不生效：长按被当成点按，分区收起来（iOS 27.3模拟器）。
  要在标题上给菜单，放一个`Menu`按钮；它和收起分区的点按互不影响，点按区用`.contentShape(Rectangle().inset(by:))`往外放大。
- 系统的整页右滑返回（`UINavigationController.interactiveContentPopGestureRecognizer`，iOS 26 起）只弹导航控制器自己的页面，页面原地换内容的要自己接一个 `UIPanGestureRecognizer`（`PageSwipeInstaller`）。
  苹果只说它会避开有竞争的交互（WWDC25 第 284 场）。对着系统导航量到的（iOS 27.3 模拟器）：文字（正在编辑、有选中也一样）、按钮、网页正文上都返回，按钮不触发；
  能横着滚的视图整块让给它，滚到最左也让，网页里的横向滚动块也是；滑块让给它；页面还在滚时，横着划也归滚动视图，不返回；不接 Apple Pencil（随手写要用）。不能滚的页面上 40 度还算横滑、50 度不算；竖着滚的页面上 25 度返回、30 度起是滚动。
  竖着滚的视图不接横着的拖动，两边不抢，不用让它的滚动等返回手势失败（等的话每次上下滚都晚一点才开始）。只对能横着滚的视图用 `shouldRequireFailureOf`。
  放手时怎么判、滑着时什么样，也是对着它量的，数值和量法写在 `MarkdownCore.PageSwipeRules`。
- 文件列表里移动一项以后，列表会自己滚到它那儿。列表比屏幕长时，滚出屏幕的行不在界面树里，界面测试按名字找不到
  （`testRootFolderSwipeButtonStaysOnItsOwnRow`，iPhone 13 mini、17e）。所以用例自己新建的文稿跑完要删掉，留在「斟酌笔记」里会害后面的用例这样失败。
- 界面测试发的拖动（`press(forDuration:thenDragTo:withVelocity:thenHoldForDuration:)`）松手前会急刹。系统导航把放手前的减速也算进去，滑过了半屏都可能弹回，
  `PageSwipeRules.turnsPage` 照它判，也一样。测返回要滑得慢、滑得远（`MDMdERegressionTests.swipePage`，300pt/s）；要量系统按什么判，用能逐点指定轨迹的模拟器工具发匀速的滑动。
- 网页里拖音视频的进度条，WebKit 不替它挡住别的手势，手势挂在网页视图外面、挂在它身上都一样，页面会跟着一起滑走
  （iOS 27.3 模拟器，页内播放的视频；全屏播放时没事。WebKit 关掉自己的整页右滑也是因为这个，bug 295448）。
  让返回手势等网页自己的滚动手势失败也不行：横着拖的时候它不会失败，网页上的右滑就整个不灵了。由网页报出音视频占着哪几块，手指落在上面就不接
  （`PreviewWebView.swift` 的 `reportMedia`、`hasMedia(at:)`，`PageSwipeInstaller`）。
- 屏幕边缘的拖动手势（`UIScreenEdgePanGestureRecognizer`）来问 `gestureRecognizerShouldBegin` 时，手指可能还没动：竖屏问的时候已经有速度，手机横屏时手指刚落下就问，速度和位移都是 0
  （iOS 27.3 模拟器，真机**未验证**）。要求「速度大于 0」会在横屏整个失灵，系统分栏接着把边栏拉出来。只在往反方向动时拒绝（`MarkdownCore.PageSwipeRules`）；
  手势因此会在手指没动时就开始，收键盘、露出上一页要等真的动了再做。
  界面测试（XCUITest）重现不了：它的触摸不带屏幕边缘标记，落下就滑时边缘手势根本不识别，先按住 0.02 秒才识别，那时已经有速度。模拟器工具从屏幕边 3pt 内起手的滑动带这个标记。
- `UISplitViewController.presentsWithGesture` 设成 `false` 关不住 SwiftUI 的 `NavigationSplitView`：翻几页以后又变回 `true`，左边缘照样拉出边栏（iOS 27.3 模拟器）。
  只靠自己的边缘手势抢在前面也不够：它有不接的时候（斜着滑、上一次还没收尾），一放过去就轮到分栏。竖屏的边栏是空的，拉出来一块白板，停在那里不走。
  要整个挡住，就在页面上另挂一个手势，手指一落下就开始、什么也不做，让分栏的手势都等它失败（`shouldBeRequiredToFailBy`，`PageSwipeInstaller` 的 `SidebarBlocker`）。分栏的手势按挂在哪一层上认，不按名字。
- `LabeledContent` 在 `NavigationLink`、`Button` 那样的整行里，标题折行时只占字宽，右边的箭头跟着往左缩，和别的行对不齐（iOS 27.3 模拟器）。没有值可写就不要套它，标题自己占满整行（`SettingsLink`）。
- 系统玻璃越小越透，是慢慢变的：弹出框68点高（一行）时底下的字还读得出，到104点左右才和文件面板一样糊成一片（iOS 27.3模拟器）。
  这是系统的样子，不要另外垫底去补（作者定）：垫在内容里的和外框对不齐，露出两圈圆角；换成`backgroundEffect`就不是玻璃了，描边和阴影也没有。
- 弹出框（`permittedArrowDirections = []`）的圆角是34点，一个角要占1.53倍半径的高，矮于104点时放不下，系统就画小，画出来是「高÷3.06」。
  报给里面的（`concentricCornerRadii`、`effectiveRadius(corner:)`）还是34，内容也照34裁。里面的东西要和外框同心，自己照着改过来（`LinkCompletionList`，iOS 27.3模拟器）。
- 不带箭头的弹出框设了`backgroundColor`，外框的形状就不对了：矮的变成胶囊，高的变成直角（iOS 27.3模拟器）。
- 系统的弹出框按下去没有玻璃的触摸响应（整张鼓起、手指底下一团光），也没有公开的开关。留着弹出框又想要响应，试过的都不行（iOS 27.3模拟器）：
  - `backgroundEffect`给一个`isInteractive`的`UIGlassEffect`：按下去照样不动，内容盖在玻璃上面，触摸到不了它；描边和阴影也没有了。
  - `backgroundEffect`给空的`UIVisualEffect`，内容自己带`.glassEffect(.regular.interactive(), in: …)`：有响应，可是弹出框照自己的形状裁内容，描边、阴影、鼓出来的边都裁掉了。
  - 要响应就不能用弹出框，得自己摆一块`UIGlassEffect`：不被裁的话，静止时和弹出框看不出差别。
- `ConcentricRectangle`、`containerConcentric`只管贴着容器角的那几个角，列表中间的行算出来是直角，要给`minimum`。
