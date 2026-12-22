# 已知的坑 · 导航栏、列表、菜单与玻璃

[返回目录](../pitfalls.md)

- 菜单项不要按「会话已经存在」决定显不显示。会话池的字典和标签页到会话的绑定都不参与观察，会话在文稿页求值时才建，
  菜单可能先求值、看到没有会话就藏起项目，之后建好也不刷新。显示只判断能不能，轻点时再取会话（`DocumentShareMenuItems`、
  `WindowModel.menuSession`）。界面上是否真会藏起**未复现**，由读代码确定。

- `.contextMenu` 挂在 `glassEffect` 里面时，菜单预览只有里面的内容，没有玻璃。贴着屏幕顶边的预览会被系统往下挪出边距，
  玻璃留在原地，内容就和玻璃分开了（地址栏：iPhone 竖屏约 16pt，iPad 全屏约 22pt，iOS 27.2 模拟器）。菜单要挂在玻璃外面。
  这时玻璃里如果包着 UIKit 输入框，点它没反应，所以输入框要叠在玻璃上面的一层，不放进菜单范围（`AddressCapsule`）。
- 导航栈里的内容不想给主屏指示条留底部安全区时，`.ignoresSafeArea(.container, edges: .bottom)` 要挂在导航栈里面（`safeAreaBar` 之后）：
  挂在 `NavigationStack` 外面不起作用，导航栈照样把安全区传给里面（iOS 27.2 / 27.3 模拟器实测）。
- 导航栏的大标题（含 `.inlineLarge`）只能在导航栏边距处，挪不动：放进 `ToolbarItem(placement: .title)` 会被居中、系统还另起一行画大标题；
  留着标题再 `.toolbar(removing: .title)` 去不掉，`.topBarLeading` 的项反被挤到右边。要对齐别的东西，就不设系统标题，
  在 `.topBarLeading` 放自己的字（`.sharedBackgroundVisibility(.hidden)`，字要 `.fixedSize()`，否则只给约 36pt 宽、被裁掉）。
- 按钮里的 `.foregroundStyle(.primary)` 是相对当前前景样式的层级，在列表行按钮里等于强调色，文字会变蓝；要黑字用 `Color.primary`。
- 往下滚时整条导航栏收起、反向滚就恢复（「查找」的效果），用 iOS 27 的 `toolbarMinimizationBehavior(.onScrollDown, for: .navigationBar)`，sheet 里也能用。
- SwiftUI 的 `ShareLink` 放进 `.contextMenu` 里的 `ControlGroup` 时点击没有任何反应（iOS 27.2 iPhone 与 iPad 模拟器均复现；2026-12-15 iOS 27.3 `iPhone 18 Pro` 模拟器最小复现中，传 `String` 以及在 `sheet` / `NavigationStack` / `List(.sidebar)` 内传真实文件或文件夹 `URL` 均已能弹出 `ActivityListView`，但 iPad、完整 `PersistentFileSheet` 嵌套与真机未验证）。
  因部署目标仍为 27.2，且共享前要先落盘、弹的时候要钉住窄屏常驻面板，文件面板与地址栏的共享继续用普通 `Button` 调 `WindowModel.shareFileTreeItem(_:)`（先落盘再由 `ShareSheetPresenter` 呈现 `UIActivityViewController`，并算进 `hasAnyModalPresented`）。
- 窄屏 `List(.sidebar)` 里嵌套 `DisclosureGroup` 时，每行底部分隔线默认对齐该行自己的文字左缘，子目录末项下方接较浅层级行时细线会缩在右边错位；
  按相邻两行里较浅的层级通过 `.alignmentGuide(.listRowSeparatorLeading)` 向左回退对应级数（每级 20pt，规则见 `MarkdownCore.FileTreeSeparatorRules`）。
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
  和上面的`listRowBackground`、`selectionDisabled`是同一类：往`DisclosureGroup`本身上挂行修饰符，先想想子行会不会也得到一份。
  测试要数按钮个数，取`firstMatch`发现不了（`testSwipeButtonsBelongToTheSwipedRow`、`testRootFolderSwipeButtonStaysOnItsOwnRow`）。
- `List` 的 `.swipeActions` 里，点了以后还要弹确认框、不一定真删的按钮，不能给 `role: .destructive`。带这个角色时，SwiftUI 认定按钮的动作会当场删掉这一行的数据：它在调用动作**之前**先对底下的 `UICollectionView` 做一次删行的批量更新（调用栈里是 `UISwipeOccurrence` → `UIContextualAction` 的处理闭包 → `UICollectionViewListCoordinatorBase.destructiveAction(collectionView:indexPath:useOnDelete:)` → `performBatchUpdates`）。数据没变，集合视图就比 SwiftUI 的数据少一行：确认框开着的时候，同一节末尾的那一行不见了；确认后真的删掉这一行，就抛 `NSInternalInconsistencyException`，崩在 `-[UICollectionView _Bug_Detected_In_Client_Of_UICollectionView_Invalid_Number_Of_Items_In_Section:]`（「更新前 6 行、更新后 6 行、删 1 行」）。在 iPad 边栏的文件列表上查实（iOS 27.3 模拟器，`testRenameRightAfterCreateKeepsLatestText`）：带角色的构建 5 轮全崩，给 `performBatchUpdates` 挂日志探针能看到动作之前那次删行；去掉角色后 5 轮全过，那次删行也没有了。崩不崩还看时序：同一份带角色的代码配早先那版用例，约 15 轮只崩 1 次，有几轮确认框弹出时行数又对上了，怎么对上的没查明。iPhone 上没崩过，没单独查；真机未验证。要红色就用 `.tint(.red)`（`FileTreeView.swift` 里的 `ConfirmedDeleteSwipeButton`）。长按菜单里的 `.destructive` 只管颜色，不受影响。
- 侧边栏样式的列表里，`Section(isExpanded:content:header:)`的标题上挂`.contextMenu`不生效：长按被当成点按，分区收起来（iOS 27.3模拟器）。
  要在标题上给菜单，放一个`Menu`按钮；它和收起分区的点按互不影响，点按区用`.contentShape(Rectangle().inset(by:))`往外放大。
