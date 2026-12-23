# 已知的坑 · 标签页与总览

[返回目录](../pitfalls.md)

- 同一份 DerivedData 下，iPhone 和 iPad 的两条 `xcodebuild test-without-building` 命令在同一秒启动，
  可能打印出同一个结果包路径。批次 1–3 验收时两份日志分别显示手机和 iPad 的测试，`xcresulttool` 在该路径只读到 iPad。
  并行跑不同设备时给每次运行单独的 `-resultBundlePath`，核对报告中的设备、通过数和跳过数。

- 2026-12-18 在 iOS 27.3 模拟器运行专项界面测试，iPhone 17e 的 `testScrollChromeRestoresAfterRotationAndForeground` 多次等不到动画完成通知，
  最终断言通过。iPad Pro 11 英寸（M5）的 `testWideDocumentShareAnchorsToAddressAndMore` 在长按地址栏时出现 `UIHostingController`
  子视图层级警告，两个共享入口的断言通过。原因和真机表现均**未验证**。

- 批次 1–3 复测时，iPad Pro 11 英寸（M5）的连续改名、删除用例也多次等不到动画完成通知。第一轮耗时约 14 分钟，
  画面里已填好新名字，日志仍停在等应用空闲。iPad（A16）第四轮也出现了长等待。两台设备各五轮的输入保留、删除确认、行数和应用状态断言都通过了。共享视图层级警告仍在。
  上述等待的原因和真机表现**未验证**。

- `drawHierarchy` 没画全时返回 `false`，图照样给。App 退到后台时网页已经不画了，拍到的是一片黑，返回值要看（`TabContentSnapshotter.capture`）。
  `UIGraphicsImageRendererFormat` 默认按广色域画，每个像素 8 字节；缩略图把 `preferredRange` 设成 `.standard`，小一半。
- 用 `drawHierarchy` 截滚动视图，会把系统的顶部边缘虚化一起截进去。要干净的图就裁掉顶栏后面那一截（虚化画在那里；
  渐隐会不会越过这一截未在真机验证），不要临时藏起虚化再 `afterScreenUpdates: true`：那样每次都要同步渲染一帧，
  屏幕上的虚化还会闪一下（`TabContentSnapshotter`）。
- SwiftUI 的 `reorderContainer(for: Item.self)` 按元素类型认条目：`.reorderable()` 所在的 `ForEach` 要直接遍历 `[Item]`。
  iOS 27.2 模拟器上，`LazyVGrid` 从前往后拖，松手时卡片会短暂消失，去掉 `.contextMenu` 也一样。
  总览用非懒加载的 `TabOverviewGridLayout` 保留长按菜单和系统重排；宽屏标签栏改回纯 SwiftUI 非惰性 `HStack` 配合 `.reorderable()` 与静态玻璃 `.glassEffect(.regular, in: Capsule())`（按下不整条回弹，见 `docs/decisions.md`；真机拖拽手感与重排未验证）。`.contextMenuPreview` 要包含名称，`.dragPreview` 只包含圆角缩略图。
- iPhone 横竖屏是两套布局（`WorkspaceShell` 的 `usesSidebar`）。转屏时退场的那套还会再排一次、再更新一次，和新的那套谁先谁后不一定，往共用的对象里写的都是错的；
  刚转过去又转回来时，系统接着用正在退场的那一套，不会再来一次 `onAppear`。所以布局上的事实每套各写各的一份（`WorkspaceScreen`），窗口按此刻用的那一套现取。
  不要让布局自己来登记「现在是我」：退场的那套会拿着旧值晚一拍来登记，之后再没有机会改回来（18 Pro Max 横着启动、第一次转成竖屏，缩略图时常只剩上半截）。
  编辑器的留白只听它挂着的那个容器（`EditorContainerController.configure`）。
- 转屏那一轮更新在 UIKit 的动画块里，这时才新建的视图、图层先按默认的样子出现，再动到要的样子（iOS 27.3 模拟器）：
  `NavigationSplitView` 设了透明背景，也会先白一下再慢慢变透明；透明度为 0 的文字先是实的再淡掉，转完又跳回来。
  关动画、当场改底色都拦不住。要么把新建的那一层先整个藏着（总览开好以后的页面那一层），要么不新建，一直留着、停在屏幕外面（总览的顶栏在竖屏手机上）。
- 转屏的用例：只在 `UIView.animate` 里换窗口尺寸和尺寸类，次序和真转屏不一样，有的毛病不出现。要真转就用 `UIWindowScene.requestGeometryUpdate`；
  刚转完又来请求，系统会不理，没转过去要再请求一次（`testSnapshotAfterTurningFollowsTheCurrentLayout`）。
- 几条弹簧同时推一个视图时，不能放进同一个 `animatableData`：后来的那条会把先来的也换掉。一个值一个修饰符，各读各的（`TabOverviewTransition.swift` 的 `Animated`）。
- `withAnimation` 一调用，模型里的值就已经是终点了，画面还在路上。要等画面真走到头，让 `Animatable` 的修饰符逐帧报（`OverviewTransition.restsAt`）；
  拿模型里的值、或者别的动画的完成通知来收尾，最后一截会跳过去。
- App 退到后台时，系统会临时换一次深浅色，各拍一张多任务快照。不要在 `colorScheme` 变化时清掉缓存的截图，那样每切出去一次就全没了。
- 系统的缩放转场（`preferredTransition = .zoom`，总览作导航控制器的底层、页面推上去）做过原型，没有用。27.3 模拟器上：退场约 0.8 秒才收尾，
  这期间把同一个控制器再推上去，画面错位，要每次换一个外框；起点要是普通的 `UIView`，直接用 `UIHostingController.view`，缩略图会摆小约两成；
  导航控制器铺到 iPad 边栏底下会横向错开。只看日志里的状态会误判「接得上」，反悔要逐帧看。
  `.navigationTransition(.zoom)` 配全屏层更不行：起点只能在呈现方，被点的卡片不会放大成页面。
- `.accessibilityHidden(条件)` 在条件为假时也有作用：会把地址栏的玻璃底板露给旁白，多出一个没有名字的元素。要写成 `.accessibilityHidden(true, isEnabled: 条件)`。
  光把不透明度变成 0 也不够，旁白照样读得到（iPad，iOS 27.3 模拟器）。
- 旁白开着的界面测试按坐标点（`coordinate(withNormalizedOffset:)`）。对着 iPad 总览的「完成」直接 `tap()`，旁白的焦点不动，看着像点不到，其实 App 没有问题。
  iPhone 13 mini 的画面按 1125 点阵画、缩成 1080 显示，模拟器里的旁白没把触摸位置换算回来，越靠下偏得越多：点底栏的按钮，念的是它上面 30pt 处的东西。
  坐标要先除以 0.96（真机**未验证**）。旁白开着时用 `doubleTap()` 激活按钮也不稳（iPhone 17e 上 8 遍里有 3 遍没激活），先把界面打开再开旁白
  （`testVoiceOverReachesTheOverviewByTouch`）。
- XCUITest 的 `doubleTap()` 两下只隔几毫秒，第二下还落在原来的东西上，测不到「第二下点到刚换上来的东西」。用模型测试在真窗口里做 `hitTest`，看手指底下是谁
  （`testPageTakesTouchesOnlyWhenNearlyInPlace`）。
- XCUITest 在总览里转屏以后，每一步都会等满 60 秒才往下走，App 其实是空闲的（iOS 27.3 模拟器，原因**未验证**）。转屏的用例放进模型测试里。
- 离开文稿前的存盘是异步的，回来以后不要再读 `currentIndex`、`selectedID`、`currentDocument`：这期间用户可能已经新开、切换或关掉了标签页，
  导航会落到别的标签页上，或者把刚换了文稿的标签页当成原来那篇关掉（0.3.2 构建 36）。发起时记下「哪个标签页上的哪篇文稿」，
  回来按标签页标识重新找，对不上就作废；收尾的闭包只用传给它的下标或标签页集合（`WindowModel.leaveDocument`、`closeTabs`）。
