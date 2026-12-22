# 已知的坑 · sheet 与常驻文件面板

[返回目录](../pitfalls.md)

- iOS 27.3的iPhone模拟器打开样例后，无障碍树里可能同时有两个`sheetControlBar`，都带「更多」。直接按标签点会报匹配到多个按钮。审计测试统一用`openMoreMenu`取首个匹配项，编辑中先用格式栏的「隐藏键盘」或「完成」结束编辑。真机未验证。

- 常驻 sheet 的内容比当前档位高时，SwiftUI 会把整块内容居中，顶部的按钮被挤到 sheet 可见区域外面
  （`.frame(maxHeight: .infinity, alignment: .top)` 拦不住：子视图比提议的高时，框跟着变高）。要把内容钉在顶上，用 `GeometryReader` 包一层，
  多出来的部分往下溢出、被 sheet 裁掉（0.1.4（5）的常驻文件面板这样做过；0.1.5起按钮改用 `safeAreaBar` 放在面板底部，不再需要）。
- 收在小档位的 sheet 被系统缩成一块浮动的玻璃，里面再套一层胶囊时两层圆角不同心，看着对不齐：要么不套（常驻文件面板收起时用 `Glass.identity`），
  要么用 `ConcentricRectangle` 让里层的圆角跟着容器走。
- 常驻文件面板收在最低一档时，从底栏按钮打开菜单（点「更多」），系统把整块面板当成菜单的来源玻璃：面板被吸进菜单，关菜单时从中间长回来。
  停稳后约 0.7 秒，系统把过渡用的临时玻璃换回面板自己的玻璃（机制是推断），没有动画，玻璃里的虚影和边缘高光会跳一下，深色下明显（作者指出，iOS 27.2 模拟器录屏）。
  这是系统行为：这段时间面板的 SwiftUI 视图不重算，高度、圆角都不变；收起时不画控制栏那层透明度为 0 的玻璃也一样。
  中等高度时菜单从「…」那一小块玻璃长出来，没有这一跳；进出标签页总览也没有。其他按钮长按出的菜单、真机上的表现未验证。
- 在 sheet 里给列表加底部的 `safeAreaBar`，要挂在 `NavigationStack` 里面的列表上。挂在导航栈外面时，列表留的底部空白不够，
  滚到底最后一行仍压在栏下面（iOS 27.2 / 27.3 模拟器实测，`WorkspaceShell.PersistentFileSheet`）。
- 常驻 sheet 里在拖动过程中切换导航栏的显隐（`.toolbar(.hidden/.visible, for: .navigationBar)`），列表和底部控制栏会跳，工具栏按钮的玻璃也会一下子冒出来。
  要跟着面板高度渐显的标题栏，导航栏一直显示，整块 `NavigationStack` 调透明度（0.1.9 的常驻文件面板）。这时底部的控制栏不能是列表的 `safeAreaBar`：
  最低一档里导航栏仍占着顶上的安全区，剩下的地方放不下控制栏，系统把它往下挤。控制栏叠在导航栈外面（`WorkspaceShell.PersistentFileSheet`）。
- `safeAreaBar` 里只放 `Color.clear`、或者改用 `safeAreaPadding` 留白时，系统不画边缘虚化，栏下面的列表露出清楚的字。要虚化又不想让栏里的东西显示，
  放一份同样的内容再 `.opacity(0)`（iOS 27.2 模拟器对比）。
- 读 sheet 此刻的圆角：放一块铺满 sheet、`cornerConfiguration` 设成 `.containerConcentric()` 的 UIView，在 `layoutSubviews` 里读 `effectiveRadius(corner:)`
  （`ContainerCornerRadiusReader`）。这块视图要 `.ignoresSafeArea()`，否则比 sheet 矮一截（底部主屏指示条那 34pt），读数偏小。
  读出来的是布局坐标：常驻 sheet 收起、浮在中等高度时系统把整块内容缩小显示。`containerCornerOffset(_:sizeToFit:)` 对 sheet 里的底栏没有作用。
- iPhone 竖屏的常驻文件面板随键盘显隐，弹窗挂在当前可见的那一层。新加的弹窗、以及「马上就要弹窗」的等待状态，都要算进 `hasAnyModalPresented`，
  把面板钉住：否则收键盘时面板正往上弹，弹框挂到半路的面板上弹不出来，面板也跟着不见（0.2.3 验收 4.6，「更改存不进」漏了这一项）。
- 跨转屏保留状态的二级弹窗（`ActiveSheet`：设置、大纲、统计、移动目标选择）不能重复挂在随宽窄屏显隐的 `PersistentFileSheet` 里：
  否则 iPhone 竖屏转横屏时 `PersistentFileSheet` 卸载会连带关掉二级弹窗再由主视图重建（导航栈丢失）。统一只挂在主视图 `ZStack` 上（`ActiveSheetPresenter`），
  从窄屏弹出前先收起 `PersistentFileSheet` 并在 `onDismiss` 经 `pendingActiveSheet` 呈现（`WorkspaceShell`、`AppModel`）。
- 模型测试里另开一个窗口让编辑器成为第一响应者，键盘一弹，测试宿主自己的常驻文件面板会跟着重新布局，见过一次停不下来（主线程一直在 `UISheetPresentationController` 的布局里，
  iOS 27.3 模拟器）。用不到键盘的用例不要成为第一响应者（`AttachmentPasteTests`）。App 里没有见过。
