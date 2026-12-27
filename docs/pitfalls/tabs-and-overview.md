# 已知的坑 · 标签页与总览

[返回目录](../pitfalls.md)

- 同一份 DerivedData 下，iPhone 和 iPad 的两条 `xcodebuild test-without-building` 命令在同一秒启动，
  可能打印出同一个结果包路径。批次 1–3 验收时两份日志分别显示手机和 iPad 的测试，`xcresulttool` 在该路径只读到 iPad。
  并行跑不同设备时给每次运行单独的 `-resultBundlePath`，核对报告中的设备、通过数和跳过数。

- `-only-testing`里的方法名拼错，Xcode 27.3会运行0条并报`TEST SUCCEEDED`。看结果包里的`passedTests`和`skippedTests`。
  反过来，`swift test --parallel`最后一行的0条可能只指Swift Testing，XCTest的数量看`--xunit-output`写出的报告。
- 测试方案（`.xctestplan`）的`defaultOptions`里不写`codeCoverage`，Xcode 27.3当成打开，App会带着插桩编译。scheme里不写则是关的。新建方案要写上`"codeCoverage" : false`。

- 2026-12-18 在 iOS 27.3 模拟器运行专项界面测试，iPhone 17e 的 `testScrollChromeRestoresAfterRotationAndForeground` 多次等不到动画完成通知，
  最终断言通过。iPad Pro 11 英寸（M5）的 `testWideDocumentShareAnchorsToAddressAndMore` 在长按地址栏时出现 `UIHostingController`
  子视图层级警告，两个共享入口的断言通过。原因和真机表现均**未验证**。

- 批次 1–3 复测时，iPad Pro 11 英寸（M5）的连续改名、删除用例也多次等不到动画完成通知。第一轮耗时约 14 分钟，
  画面里已填好新名字，日志仍停在等应用空闲。iPad（A16）第四轮也出现了长等待。两台设备各五轮的输入保留、删除确认、行数和应用状态断言都通过了。共享视图层级警告仍在。
  上述等待的原因和真机表现**未验证**。

- `drawHierarchy` 没画全时返回 `false`，图照样给。App 退到后台时网页已经不画了，拍到的是一片黑，返回值要看（`TabContentSnapshotter.shoot`）。
  `UIGraphicsImageRendererFormat` 默认按广色域画，每个像素 8 字节；把 `preferredRange` 设成 `.standard`，小一半。
- `drawHierarchy(afterScreenUpdates: false)` 按半倍率画不比全倍率快：iPhone 17e 模拟器上都是 25 到 30 毫秒，iPad 大小的窗口约 100 毫秒，全在主线程上。
  所以不在手指起手时拍。整页挪到屏幕外面再拍，编辑区、网页都画得全（iOS 27.3 模拟器；真机**未验证**）。
- 用 `drawHierarchy` 截滚动视图，会把系统的顶部边缘虚化一起截进去。要干净的图就裁掉顶栏后面那一截（虚化画在那里，渐隐越过约 20pt），
  不要临时藏起虚化再 `afterScreenUpdates: true`：那样每次都要同步渲染一帧，屏幕上的虚化还会闪一下。
  带着虚化的图再放回顶栏底下，系统会再画一层，字淡一点，要把那个滚动视图的 `topEdgeEffect` 藏起来；
  页面停在屏幕外面时拍，虚化在不在说不准（`PagePictureView`）。
- 网页说「换上了」不等于上了屏：刚建的 `WKWebView` 换好字以后还要两三百毫秒才看得见（iOS 27.3 模拟器），按固定的几十毫秒算，撤掉盖着的画面会白一下。
  让网页自己 `requestAnimationFrame` 两次再报（`GFMPreviewWebView.Coordinator.reachScreen`）。
- `makeUIViewController`、`updateUIViewController`、`dismantleUIViewController` 途中不能改界面跟着看的状态，放进 `Task` 晚一轮再改的话，这一轮里来问的都拿到旧答案。
  主线程忙时这一轮有几十毫秒：预览关掉马上又打开，新网页还是空的，`isCurrentPageDrawn` 却答「画好了」（iOS 27.3 模拟器量到 32 毫秒）。
  能晚的只有通知：事实当场记进 `@ObservationIgnored` 的属性，晚一轮再 `withMutation(keyPath:) {}`（`WorkspaceScreen.previewRendered`）。
  同一个回合里连着换两次页，中间也会更新一次视图，不要以为只看得到最后的样子（`testAPreviewIsNotDrawnFromTheMomentItIsReplaced`）。
- `withAnimation` 按 `.logicallyComplete` 收尾时，弹簧还剩一点尾巴（宽屏上约 1pt）。这时关掉动画把值设回原位，尾巴照样接着放，
  页面先偏一点再归位。要在修饰符里当场截住（`PageSwipe.swift` 的 `PageShift.isStill`）。
  起动速度大的弹簧，`.logicallyComplete` 来的时候还差将近一个百分点，宽屏上有 10pt，截住会看见跳一下，要等 `.removed`（`PagePush.depart`）。
- `Transaction()` 只设 `disablesAnimations` 挡不住外面套着的 `withAnimation`，要写 `Transaction(animation: nil)`（iOS 27.3 模拟器，`PagePush.still`）。
- SwiftUI 的 `reorderContainer(for: Item.self)` 按元素类型认条目：`.reorderable()` 所在的 `ForEach` 要直接遍历 `[Item]`。
- 网格里不要用 `.reorderable()`（iOS 27.3 模拟器，自定义 `Layout`、`LazyVGrid` 都这样，横屏三列最明显；一行排开的标签条没有这个问题）：
  - 它按卡片画面上此刻的位置认手指底下是谁。让位的卡片从手指底下滑过去，又算碰到一次，空位就停在旁边不动了。
  - 松手才把次序交回来，飞回去的画面停在半路，过一会儿跳到位。`LazyVGrid` 从前往后拖，松手时卡片还会闪没。
- SwiftUI 的 `.onDrag` 拖起来先缩到约八成，没有口子要原尺寸；从长按菜单里拖出来的，半路又会变回原来那么大。在放下的一方写 `prefersFullSizePreview` 没有用（iOS 27.3 模拟器）。
  要像 Safari 那样一直是原尺寸，得自己建 `UIDragInteraction`，由它的代理声明（`prefersFullSizePreviewsFor`，`OverviewDragAndDrop`）。
  - 要挂在 SwiftUI 挂着 `UIContextMenuInteraction` 的那一层，系统才会先出 `.contextMenu` 的菜单，手指一动再换成拖着走。那一层在宿主视图上，菜单晚一轮才挂上去。
  - 这一层上已经有一个 `UIDragInteraction` 时（标签条的 `.reorderable()` 会挂），菜单和它配了对：手指一动去问它，卡片拖不起来，菜单停在原处。把自己的插到前面、把它的 `isEnabled` 关掉都没用，
    要先拿下来，收起总览再放回去。竖屏手机没有标签条，看不出这个毛病。
  - 它管着整个宿主视图，手指按在哪儿都会来问，要自己看按到的是不是卡片。
  - 横屏手机上菜单摆在卡片旁边，出了菜单再往那边滑，算在选菜单项，滑出菜单才变成拖着走。这是系统的规则，Safari 一样。
  - 放下时，发起方的 `didEndWith` 一松手就来，画面还在落；落稳了是放下那一方的 `concludeDrop`。
- 系统照 `.contextMenuPreview`、`.dragPreview` 的轮廓投影，圈进没有底的文字，文字后面就透出一块灰。总览的只圈圆角缩略图；标签条的每一格垫一块和轨道同色的底（`TabTrack`）。
- 用了 `.reorderable()` 的 `ForEach`，`.transition(…)` 写在每一项上不起作用，删掉的那一项只会默认地淡出；要写在 `.reorderable()` 外面（iOS 27.3 模拟器）。
  `.zIndex`、偏好值（`PreferenceKey`）也传不出来，写在外面同样没用：不能指望哪一项压在别的上面，后一项总画在前一项上面。
  要让新插进来的那一项完整露着，就让后面的项在挪位的途中别画底（`TabStripCell`的`position`）。
- 删掉的那一项淡出的途中还在求值。它要是自己去模型里查内容，这时已经查不到，会换成另一幅，和原来那幅叠成重影。
  `ForEach` 的闭包对删掉的项不再执行，把内容当值从闭包里传进去就定住了（`OverviewPicture`）。
- 菜单收回时，系统把它缩回弹出它的那个按钮，动画走完才撤掉画着按钮的那一层。选了一项、按钮所在的栏同时在退场，按钮就在新页面上多停半秒（iOS 27.3 模拟器）。
  选的那一刻给 `Menu` 换个 `.id`，它没有可缩回的，菜单就地淡掉（`OverviewMenuButton`）。
- `.transaction(value:)` 里设的动画管它里面的所有东西，里面明写了 `withAnimation(nil)` 或者别的弹簧也被换掉。标签条冒出来、收走的那条动画套在整个详情列上，
  iPad 上两页关成一页时，总览的卡片也跟着变成 0.24 秒那一条。总览开着时不套（`TabDetailWorkspace` 的 `wantsTabStrip`）。
- 由排版带着滑动的视图，途中换上来的内容直接出现在终点，要在它外面加 `.geometryGroup()`，才跟着一起走（iOS 27.3 模拟器）。
  它只带得动位置，带不动宽度：途中换上来的照停稳的宽度排，和旧的错开。`.glassEffect` 从 `.identity` 换成 `.regular` 时，里面的字也算新换上来的。
  宽度也在变的，把宽度做成 `Animatable` 的值，里面每一帧照它排（`TabStripCell`）。
- 滚动视图里的内容因为增删而变宽时，`contentSize` 也跟着动画一帧帧地长。这时 `scrollTo` 行尾新插进来的那一个，会被此刻的宽度截住，一点不动；
  `ScrollPosition` 直接给横坐标、晚一轮再发都一样（iOS 27.3 模拟器）。滚动视图这一层不带动画、只在内容里面带，宽度就当场到位（`TabStripView`）。变窄时仍要带着，不然偏移一下跳回来。
- 整条变淡时，`.opacity` 是一层层各淡各的：同色的两层叠在一起，平时看不出，淡到一半就露出一块深的。外面先 `.compositingGroup()`（iOS 27.3 模拟器）。
- **紧挨着的两笔更改，后一笔可能永远画不出来**（iOS 27.3 模拟器）。前一笔（收起文件面板）还没画，又带着另一种动画改 `@Observable` 的属性（换标签页）时，
  SwiftUI 会在新值写进去之前先把前一笔画掉，有时在同一次通知里连画两遍：第二遍把「选中的变了」也用掉了，读到的却还是旧值。写进去以后没有人再通知，页面就停在旧的一篇上，
  直到别的事让它重画。同一条操作路径（在大纲里取消一次删除，再从「链接与引用」跳到开着的另一篇）重放 16 次，至少 7 次这样；单独搭的小例子一次都没有复现。
  所以决定屏幕上是哪一页、上面盖着什么的几样，改完再通知一次（`WindowModel.announceAgain`）。加这一类状态时也这样做，再补进 `testPagesDrawnTooEarlyAreToldAgain`。
- 不要用 if/else 按尺寸给整页套两种结构。转屏时新旧两棵视图树会同时活一阵：退场的那棵还会再排一次、再更新一次，和新的谁先谁后不一定，往共用的对象里写的都是错的；
  横屏转竖屏时，退场的分栏还会把详情列重建一次，迟迟不拆，把编辑器带走；刚转过去又转回来时，系统接着用正在退场的那一棵，不会再来一次 `onAppear`（iOS 27.3 模拟器）。
  所以外壳只有一棵树，按尺寸只换参数（`WorkspaceShell.swift` 的 `SidebarShell`、`OverviewPageLayer`）。
- `NavigationSplitView` 换样式会整棵重建：用 if/else 换 `.prominentDetail`、`.balanced`，在自定义 `NavigationSplitViewStyle` 的 `makeBody` 里分支，都一样。
  要就地换，就在 `makeBody` 里把两种系统样式的 `makeBody(configuration:)` 都调一遍，都包成 `AnyView` 再挑一个（iOS 27.3 模拟器）。
  靠的是两者的实际类型相同，没有文档保证，系统升级后看 `testTurningAndResizingKeepsThePage`。
- 转屏那一轮更新在 UIKit 的动画块里，这时才新建的视图、图层先按默认的样子出现，再动到要的样子（iOS 27.3 模拟器）：
  `NavigationSplitView` 设了透明背景，也会先白一下再慢慢变透明；透明度为 0 的文字先是实的再淡掉，转完又跳回来。
  关动画、当场改底色都拦不住。不要新建，一直留着、停在屏幕外面（总览的顶栏在竖屏手机上）。
- `safeAreaBar` 里的东西拿掉、以后再放回来，底下的系统视图还照拿掉那一刻的缩放来画，外面的缩放早变回来了也一样（iOS 27.3 模拟器）：
  在总览里转过屏，回到页面再转成横屏，顶栏就照卡片的大小缩在角上。所以总览开好以后页面不缩着（`OverviewPageEffect`），那时搬走顶栏就没有比例可记。
- 一直留着的视图上，`.animation(_:value:)` 的那个值不要跟着尺寸变：转屏那一刻值也变了，整页会套上这条动画，编辑区跟着一帧帧地改宽度、重排，转一次屏换十几次（iOS 27.3 模拟器）。
  要么把尺寸从值里去掉，动画只在该动的布局里加（`TabDetailWorkspace` 的标签条）。
- 转屏的用例：只在 `UIView.animate` 里换窗口尺寸和尺寸类，次序和真转屏不一样，有的毛病不出现。要真转就用 `UIWindowScene.requestGeometryUpdate`；
  刚转完又来请求，系统会不理，没转过去要再请求一次（`testSnapshotAfterTurningCoversTheContentRegion`）。
- 几条弹簧同时推一个视图时，不能放进同一个 `animatableData`：后来的那条会把先来的也换掉。一个值一个修饰符，各读各的（`TabOverviewTransition.swift` 的 `Animated`）。
- `withAnimation` 一调用，模型里的值就已经是终点了，画面还在路上。要等画面真走到头，让 `Animatable` 的修饰符逐帧报（`OverviewFlight.shown`）；
  拿模型里的值、或者别的动画的完成通知来收尾，最后一截会跳过去。报的那个视图可能半路被拿掉（标签页关了），等它「到位」的地方要把它去掉，不然一直等不到。
- 不带动画地改值，打断不了正在走的弹簧，画面照旧把它走完（Mac 上的小实验）。一份视图要半路换到另一处重新开始，就别让它自己跑弹簧：
  弹簧在别的视图里跑、逐帧报出此刻的值，它不带动画地照着摆，同一帧就跟得上（`PageRide`，iOS 27.3 模拟器录屏看过）。
- 弹簧带着 `.delay` 时，等的那一会儿旧的弹簧还在走。半路掉头的那一次不要延迟，否则刚点过的按钮会先接着淡掉再回来。
- 飞在半空的按钮，在它停稳的位置点，不一定接得到（`ignoredByLayout` 的变换，iOS 27.3 模拟器）：`Menu` 底下是 UIKit 按钮，按画面上此刻的位置接；
  `safeAreaBar` 里的 SwiftUI 按钮，手指要先落在那条栏画面上此刻的范围里，再按停稳的位置找按钮：点半空中的「✓」，会点成停稳后在那里的「＋」。
  要按画面上的位置接，就把缩放加在栏里的东西上、不套在整条栏外面，并且去掉 `ignoredByLayout`（`overviewReveal` 的 `hitsWhereDrawn`）。
  Mac 上用 `NSHostingView` 试，按钮一律按停稳的位置接，这个结果不能拿来推断手机。
- UIKit 动画（`UIView.animate(.spring(…))` 改 `transform`）相反：一开始就按停稳的位置接，玻璃效果和长按菜单从按钮此刻飞到的位置出来，Safari 就是这样（iOS 27.3 模拟器，小实验）。
  这样缩放装着 `UIHostingController` 的容器，安全区会跟着重算、页面重排；`safeAreaRegions` 设成 `[]`，再从外面传 `safeAreaPadding` 进去，就不重排。
- 由排版带着动的视图（`withAnimation`里增删、换次序），SwiftUI按画面此刻的位置接触摸，`onGeometryChange`报的却是停稳的位置，动画一开始就报（iOS 27.3模拟器）。
  所以关掉一张卡片，后面的滑过来补位，隔100、150毫秒在原处再点「×」，点中的是正滑过去的缩略图，会打开它。就按这样，不另外处理（作者定）。
- 完全透明的视图收不到触摸。要从第一帧起就点得到，最淡也留 0.02（`OverviewTransition.faintest`），看不出来。
  后面垫着接触摸的底色（`Color`）时还不够：淡到1/16以下就争不过它，点卡片落在底色上，冷启动第一次打开总览，头0.2秒里全丢。底色要写`allowsHitTesting(false)`。
  在变淡的外面紧跟一层`allowsHitTesting(…)`也管用，但这条没有文档，修饰符挪一下就又丢了（iOS 27.3模拟器）。
- 点得很快时，下一下在画面更新以前就送到了，还落在原来的按钮上。两个叠在一处、轮流出现的按钮，做的都要写成「切换」，不能一个只管开、一个只管收。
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
- 模型测试把 `WorkspaceShell` 挂进自己建的窗口时，进程里头一个显示文稿的窗口会报一次 `Cycle detected through attribute`，
  之后从编辑着的一页换到预览着的一页，网页建不出来，第二个窗口起就正常（iOS 27.3 模拟器）。界面回归里真的 App 没有这个告警，原因**未验证**。
  用例先开一个窗口扔掉（`SwipeTestCase.openInAWindow`）。
- XCUITest 的 `doubleTap()` 两下只隔几毫秒，第二下还落在原来的东西上，测不到「第二下点到刚换上来的东西」。用模型测试在真窗口里做 `hitTest`，看手指底下是谁
  （`testPageTakesTouchesOnlyWhenNearlyInPlace`）。SwiftUI 的点按区没有自己的视图，点到它时返回的是装着整页的那一层；按钮、顶栏、正文各有各的
  （`testTappingTheToggleSpotHalfwayNeverReachesThePage`）。
- 要让两下点按真隔开一百来毫秒，没有公开的办法，只能在扔掉的临时用例里合成手指。用XCTest的私有接口合成时，没有手指按着的空档会被压掉，两下之间实际隔0毫秒：
  让另一根手指按在屏幕外（-100，-100）垫满空档就准了，App收不到它（iOS 27.3模拟器）。隔了多久以App里的`touch.timestamp`为准。
- XCUITest 的 `isHittable` 会误判。iPad 上从总览回到页面以后，顶栏的「标签页」「更多」一直报点不到（iOS 27.3 模拟器），手指点有反应，旁白摸也念得对，
  App 里用 `accessibilityHitTest(_:event:)` 查也找得到。出不出这个毛病看不出规律：`TabDetailWorkspace` 的侧滑状态从 `@State` 换成窗口共用的对象就出，换回去又没了。
  这两个按钮在用例里按坐标点，再看总览开没开；怀疑真的点不到时，开旁白或用 `accessibilityHitTest` 核对，不要照着它改 App。
- XCUITest 在总览里转屏以后，每一步都会等满 60 秒才往下走，App 其实是空闲的（iOS 27.3 模拟器，原因**未验证**）。转屏的用例放进模型测试里。
- 离开文稿前的存盘是异步的，回来以后不要再读 `currentIndex`、`selectedID`、`currentDocument`：这期间用户可能已经新开、切换或关掉了标签页，
  导航会落到别的标签页上，或者把刚换了文稿的标签页当成原来那篇关掉（0.3.2 构建 36）。发起时记下「哪个标签页上的哪篇文稿」，
  回来按标签页标识重新找，对不上就作废；收尾的闭包只用传给它的下标或标签页集合（`WindowModel.leaveDocument`、`closeTabs`）。
