# 已知的坑 · sheet 与常驻文件面板

[返回目录](../pitfalls.md)

- iOS 27.3的iPhone模拟器打开样例后，无障碍树里可能同时有两个`sheetControlBar`，都带「更多」。直接按标签点会报匹配到多个按钮。审计测试统一用`openMoreMenu`取首个匹配项，编辑中先用格式栏的「隐藏键盘」或「完成」结束编辑。真机未验证。

- 常驻 sheet 的内容比当前档位高时，SwiftUI 会把整块内容居中，顶部的按钮被挤到 sheet 可见区域外面
  （`.frame(maxHeight: .infinity, alignment: .top)` 拦不住：子视图比提议的高时，框跟着变高；`minHeight: 0`也给才拦得住）。要把内容钉在顶上，用 `GeometryReader` 包一层，
  多出来的部分往下溢出、被 sheet 裁掉（0.1.4（5）的常驻文件面板这样做过；0.1.5起按钮改用 `safeAreaBar` 放在面板底部，不再需要）。
- 收在小档位的 sheet 被系统缩成一块浮动的玻璃，里面再套一层胶囊时两层圆角不同心，看着对不齐：要么不套（常驻文件面板收起时用 `Glass.identity`），
  要么用 `ConcentricRectangle` 让里层的圆角跟着容器走。
- 常驻文件面板收在最低一档时，从底栏按钮打开菜单（点「更多」），系统把整块面板当成菜单的来源玻璃：面板被吸进菜单，关菜单时从中间长回来。
  停稳后约 0.7 秒，系统把过渡用的临时玻璃换回面板自己的玻璃（机制是推断），没有动画，玻璃里的虚影和边缘高光会跳一下，深色下明显（作者指出，iOS 27.2 模拟器录屏）。
  这是系统行为：这段时间面板的 SwiftUI 视图不重算，高度、圆角都不变；收起时不画控制栏那层透明度为 0 的玻璃也一样。
  中等高度时菜单从「…」那一小块玻璃长出来，没有这一跳；进出标签页总览也没有。其他按钮长按出的菜单、真机上的表现未验证。
- 在 sheet 里给列表加底部的 `safeAreaBar`，要挂在 `NavigationStack` 里面的列表上。挂在导航栈外面时，列表留的底部空白不够，
  滚到底最后一行仍压在栏下面（iOS 27.2 / 27.3 模拟器实测，`WorkspaceShell.PersistentFileSheet`）。
- iPad 上 sheet 刚出现时，里面的列表还是整个窗口那么高，随后才缩到 sheet 的高度（iPad Pro 11 英寸、iOS 27.3 模拟器：1210pt → 532pt → 584pt）。
  在 `onAppear` 里当场调 `ScrollViewProxy.scrollTo`，这一缩就丢了；放进 `.task` 也不行（推断是它当场就开始跑）。用 `DispatchQueue.main.async` 排到下一轮再滚就到位。
  iPhone 上当场滚也管用，只在 iPhone 上试发现不了（大纲面板 `OutlineSheet`，`testOutlineMarksTheSectionOnScreen` 要在 iPad 上也跑）。
- 常驻 sheet 里在拖动过程中切换导航栏的显隐（`.toolbar(.hidden/.visible, for: .navigationBar)`），列表和底部控制栏会跳，工具栏按钮的玻璃也会一下子冒出来。
  要跟着面板高度渐显的标题栏，导航栏一直显示，整块 `NavigationStack` 调透明度（0.1.9 的常驻文件面板）。这时底部的控制栏不能是列表的 `safeAreaBar`：
  最低一档里导航栏仍占着顶上的安全区，剩下的地方放不下控制栏，系统把它往下挤。控制栏叠在导航栈外面（`WorkspaceShell.PersistentFileSheet`）。
- `safeAreaBar` 里只放 `Color.clear`、或者改用 `safeAreaPadding` 留白时，系统不画边缘虚化，栏下面的列表露出清楚的字。要虚化又不想让栏里的东西显示，
  放一份同样的内容再 `.opacity(0)`（iOS 27.2 模拟器对比）。
- 读 sheet 此刻的圆角：放一块铺满 sheet、`cornerConfiguration` 设成 `.containerConcentric()` 的 UIView，在 `layoutSubviews` 里读 `effectiveRadius(corner:)`
  （`ContainerCornerRadiusReader`）。这块视图要 `.ignoresSafeArea()`，否则比 sheet 矮一截（底部主屏指示条那 34pt），读数偏小。
  读出来的是布局坐标：常驻 sheet 收起、浮在中等高度时系统把整块内容缩小显示。`containerCornerOffset(_:sizeToFit:)` 对 sheet 里的底栏没有作用。
- SwiftUI 的 `.alert`、`.confirmationDialog`、`.fileImporter`、`.quickLookPreview` 不能一个接一个地换着用，也不能中途撤下（iOS 27.3 模拟器，iPhone、iPad 一样）：
  - 前一个还在屏幕上就把状态换成下一个：提示框后面接操作表，后一个出不来；提示框自动撤下、后面还排着一个，36 次有 35 次出不来，旧的留在屏幕上。
  - 上一个快速查看刚收完就弹提示框，SwiftUI 会把它往后压 200 毫秒以上，UIKit 那边看不出来。这时撤下，过一会儿它照样冒出来，再也收不掉。
  - 弹出的那一刻状态又变了，挂在同一层上的 `.task(id:)`、`.onChange` 会漏掉这一次。
  - 所在的那一层没了（转屏时常驻面板收走），系统会把 `isPresented` 设回 `false`，和用户点了取消分不开。
- 直接用 UIKit 从主窗口的控制器弹也会撞上：`present` 遇到别的弹出收起没做完时会往后压；`UIDocumentPickerViewController`、`QLPreviewController` 要等另一个进程准备好才真的弹出来，
  头一次两三秒，这期间 `presentedViewController`、`presentingViewController` 都是空的。这时常驻面板收走又回来（转屏两次），SwiftUI 和 UIKit 对「面板在不在」记岔了，面板再也不出现。
  所以弹窗放在自己的窗口里（`DialogPresenter`），用 `present` 的完成回调认「弹上了」。
- 主窗口上有东西弹着、正在收起时再弹 `fullScreenCover`，全屏层会卡在屏幕上，同一层上以后的弹出也都失灵（提示框挂在主窗口时量到的）。
- 手机转成横屏、高度一变紧凑，系统默认把 sheet 当成盖住整屏的：胶囊变成方块，`presentationBackgroundInteraction(.enabled(upThrough: .medium))` 也不再算数，
  常驻文件面板收走的那零点几秒里整屏会暗一下（iOS 27.3 模拟器）。加 `.presentationCompactAdaptation(.sheet)`，紧凑高度时背景交互改用 `.enabled`（`PersistentFileSheet`）。
- 手机竖屏转横屏关闭常驻`.sheet`时，如果只对窄屏输入关掉退场动画（`!sheetVisible && !usesSidebar`），系统关闭动画会被并进转屏动画，面板会按竖屏样子跟着整屏转完并在横屏底部残留约0.7秒才撤下（iOS 27.3模拟器，13 mini实测，真机**未验证**）。切到边栏关闭面板时也要设`transaction.disablesAnimations = true`，同时不走窄屏输入时的快照下滑（`WorkspaceShell`）。
- 量 sheet 的高度，手指拖着时一帧一帧报；改 `selection` 换档位时，`onGeometryChange`、`GeometryReader` 一开始就报终点，画面还在路上，外面套 `.geometryGroup()` 也一样。
  要跟着画面走，读 `layer.presentation()`（`ShownHeightReader`，iOS 27.3 模拟器）。
- 透明度是 0 的玻璃系统不画。面板拉开的途中它才显出来，会从面板底下滑上来，那几帧按钮和列表里的字叠在一起。收着时也留 0.01（`SheetControlBar`，iOS 27.3 模拟器）。
- sheet 没有「不让拖」的公开开关。只留一个档位、加上 `interactiveDismissDisabled`，往上拽照样会弹性拉长，跟着高度显出来的内容就露出来了；
  临时只留一档还有一个毛病：面板正从中等高度往下收时，系统直接跳过去。放一个自己的 `UIPanGestureRecognizer`，在代理里让别的拖动都等它失败
  （`shouldBeRequiredToFailBy`），面板就不动（`SheetDragBlocker`，iOS 27.3 模拟器，真机**未验证**）。接这个手势的点按区只加在要拦的那一条上：
  加在整块面板上，里面带标识的无障碍容器（`sheetControlBar`）会被撑成整块面板那么大。
- 用户按了提示框的按钮、在选择器里选好了文件、关掉快速查看，回调都在控制器从屏幕上消失的同一刻到，不会更晚（iOS 27.3 模拟器）。往下划掉文件选择器，也会来 `documentPickerWasCancelled`。
- 共享表单从常驻文件面板上弹，面板随键盘显隐会把它一起带走。这类弹出和「马上就要弹窗」的等待状态都要算进 `pinsPersistentSheetVisibility`，把面板钉住（0.2.3 验收 4.6）。
  共享要先下载、存盘，能等上几分钟，这一段不算，真要弹的那一刻才钉（`isShareSheetOnScreen`）：一直钉着，打字时面板不收，横屏发起再转回竖屏底栏整条不见。
  正要换成设置、大纲这类表单时例外：面板不收走，表单弹不出来。
- 跨转屏保留状态的二级弹窗（`ActiveSheet`：设置、大纲、统计、移动目标选择）不能重复挂在随宽窄屏显隐的 `PersistentFileSheet` 里：
  否则 iPhone 竖屏转横屏时 `PersistentFileSheet` 卸载会连带关掉二级弹窗再由主视图重建（导航栈丢失）。统一只挂在主视图 `ZStack` 上（`ActiveSheetPresenter`），
  从窄屏弹出前先收起 `PersistentFileSheet` 并在 `onDismiss` 经 `pendingActiveSheet` 呈现（`WorkspaceShell`、`AppModel`）。
- 量到的尺寸又拿去排自己里面的东西时，量的那一块上限、下限都要给（`.frame(minHeight: 0, maxHeight: .infinity)`），多大只由外面定。
  不然内容撑得动它：量到的数改了内容，内容又改了量到的数。平时几轮就收敛，偶尔收到最后一位小数时在两个相邻的值之间来回跳。
  `onGeometryChange`完全相等才算没变，于是一次排版永远做不完，主线程占满，整个App卡死。
  - 常驻文件面板这样卡死过。键盘弹出时整块盖住收着的面板，键盘的安全区（527点）比面板（80点）还高，留给内容的高度压成0，被底栏撑开；
    `ignoresSafeArea`再往外伸一整个安全区，量出559点，过了窗口高度的55%。底栏离底边的距离（`barInsets`）跟着变，又撑出另一个高度。
    iPhone 18 Pro Max模拟器（iOS 27.3）上弹真键盘，上方垫随机高度的附件条，154次卡住2次；加上框以后174次没有再卡。真机**未验证**。用例是`testTheControlBarCannotStretchThePanel`。
  - 查这类卡死不用真弹键盘：给面板的控制器设`additionalSafeAreaInsets`，20秒能试一千多种高度。
  - 顶栏（`TopChromeLayout`）也是量里面、定外框，靠每一行高度写死和`.top`对齐才没有来回。往顶栏里放高度不定的东西（会换行的字、不给高度的`GeometryReader`），或者改掉对齐之前，先想这一条。
- 键盘整块盖住面板时，SwiftUI给出的高度本身就是假的，加上框也一样：80点的面板量成三四百点，内容按拉高了的样子排，「文件」标题叠到5个按钮上，键盘底下透出它的虚影。
  所以收着的面板不留在键盘底下：打字、编辑地址栏、弹窗里输名字时都收走（`WorkspaceShell.persistentSheetVisible`）。想让它留着，得先解决假高度，下面两种都不行（iOS 27.3模拟器）：
  - 沿响应链找到面板的`UIHostingController`，把`safeAreaRegions`设成`.container`：iPhone上好了，iPad上收着的面板却量成100点，按钮掉下去，露出文件列表的虚影。
  - 盖住时改按上一次量到的高度排：按钮先往下掉一截。
- iPad 上跑 `WindowDialogPresentationTests`，十几条一起报「主窗口没拿回键盘」：弹窗收完以后，键窗口被测试宿主 App 自己的那个窗口拿走了，没回到测试窗口（iOS 27.3 模拟器）。
  宿主 App 留着以前跑出来的状态时才这样，时好时坏；先卸掉测试包再跑就全过。真 App 一个场景只有一个主窗口，碰不到。
