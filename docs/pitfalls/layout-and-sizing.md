# 已知的坑 · 布局与尺寸

[返回目录](../pitfalls.md)

- iPhone 上尺寸恰好等于屏幕转 90 度的窗口（18 Pro Max 的 956×440、13 mini 的 812×375），一有根控制器就被系统改回场景大小；
  差 1pt 就不改，iPad 上不改（iOS 27.3 模拟器）。写死横屏尺寸的用例碰上同尺寸的机器，正文一直按竖屏宽度排版，要么断言失败，要么空过。
  测固定宽度时不改窗口的 `frame`，把容器放进固定大小的子视图，换宽后先断言正文的实际宽度（`EditorInteractionTests` 的 `FixedSizeHost`）。
- 测编辑器换容器时，每次新建一个容器来认领编辑器，再拆掉旧的。旧容器再认领一次排不到最新，编辑器会留在已经移出窗口的容器里，
  后面的断言都是空过（`EditorContainerController.claim(_:)`）。

- iOS 27.1 起 `UIView` 的默认布局边距是 0（27.2 发布说明；iOS 27.3 模拟器复测仍如此）。视图控制器的根视图仍有系统给的最小边距，
  子视图要沿用就设 `preservesSuperviewLayoutMargins = true`。
  SwiftUI 的 `List(.insetGrouped)` 也一样：放在 `NavigationStack` 里有边距，直接铺在页面上（起始页、搜索结果）左右是 0，卡片顶到屏幕边，要自己给。
  - `.contentMargins(.leading / .trailing, …, for: .scrollContent)` 从屏幕边算起，不加安全区：只给边距时，横屏手机的卡片伸进刘海那一截，iPad 的钻到边栏底下。要把安全区加进去。
  - `.listSectionMargins(.horizontal, …)` 挂在整个 `List` 上没有作用（iOS 27.3 模拟器）。
  - 顶上的留白有两种给法，各有各的坑：写进 `.contentMargins(.top, …)`，停在最顶时系统也当成内容滚到了顶栏底下，第一行的字顶被顶栏的虚化糊掉（`ScrollView` 不会）；
    写进 `.safeAreaPadding(.top, …)`，留白一变，滚到中间的内容也跟着跳。所以顶栏那段用安全区，会变的横幅那段用内容边距（`ListPage.swift`，`testStartPageOnlyMovesWhenItIsAtTheTop`）。
- SwiftUI页面里再嵌一个`UIHostingController`，它换一个SwiftUI父层，里面的视图全部重建，`@State`也丢：拿走时一次，放回来又一次，列表回到最顶上（iOS 27.3模拟器）。
  不加进父控制器、中间垫一个普通控制器、拿下来先停在窗口别处，都一样；放在纯UIKit的容器之间搬没有这个问题。所以留着控制器搬来搬去没有用：设置各级每次新建，只记翻到哪一行，下次滚回去（`ListPageController`）。
  要等列表头一次排好（`viewDidLayoutSubviews`）再滚，露面时（`viewIsAppearing`）还没有列表；没排过的行高度是估的，先滚到那一行，排好了再对准。
- 滚动条的安全区和正文的安全区是两个开关：`contentInsetAdjustmentBehavior = .never`只管正文，滚动视图身上带着安全区时，系统照样往滚动条的上下边距再加一份，
  `verticalScrollIndicatorInsets`里读不出来，要先减掉（`setVerticalIndicatorEnds`）。下面几条都是在iPhone 13 mini模拟器上量的（iOS 27.3）：
  - 横屏时要开着`automaticallyAdjustsScrollIndicatorInsets`：刘海、灵动岛在右边，是它让滚动条停在左侧，关了就钻到后面去；在左边时它照样贴着屏幕边。
    让出来的是40点，安全区是50点，没有公开的接口读，自己摆不准。
  - 竖屏两侧没有东西要让，就关着。编辑区在竖屏也开着它，测试进程里头一个窗口的编辑区会先排成28点宽，过两秒才到位（原因**未查清**，真的App冷启动没有这样）。
  - 滚动视图要真的拿得到左右的安全区，它才会让。`UIViewRepresentable`放进SwiftUI，中间夹着的几层把安全区清成了0；包一个自己的控制器、改用`UIViewControllerRepresentable`就传得到（`PreviewPageController`）。
    `UIHostingController`的`safeAreaRegions = []`也会清掉，起始页留着`.container`。里面有输入框的要`.all`，列表才让开键盘（`ListPageController`）。
- `ZStack`里用`if`拿掉的那一层，退场时排到别的后面去：原来盖在上面的，看不到淡出，一下子就没了。写上`zIndex`，或者放进一个一直在的容器里（搜索页、地址栏的输入框，iOS 27.3模拟器）。
- `GeometryReader` 量到的宽度是去掉左右安全区后的那一段；里面的视图忽略左右安全区铺满时，实际宽度是 `leading + width + trailing`。
  iPad 的边栏浮在正文上面，它的宽度算在左边的安全区里：按量到的宽度排并排视图，编辑区几乎全在边栏底下（`DocumentTabView.contentBody`）。
- `GeometryReader`的闭包里，只在某个条件成立时才读的`@State`，条件头一回成立时读到的是旧值（iOS 27.3模拟器）：平时没人读它，它变了外层的`body`不重算，闭包里抓着的还是上一次的那份。
  轻提示弹出来时才读卡片高度，读到0，压在卡片上（`WorkspaceShell`的`pageCardInset`）。在条件外面先读一次，或者放进`@Observable`。用例要先测条件头一回就成立的那种次序，先弹过一次就查不出来。
- `.offset` 参与排版：视图一挪开就不再贴着屏幕边、浮动边栏，里面 `ignoresSafeArea` 伸出去的那一截当场缩回来。整页跟着手指走的时候，横屏手机的页面左边缘一起手就跳出刘海那么宽，
  iPad 的编辑区从 1194pt 重排成 874pt（iOS 27.3 模拟器）。整页平移、缩放用 `GeometryEffect` 加 `.ignoredByLayout()`（`PageSwipeStage`、`TabOverviewTransition.swift`）。
  这样动的时候，对里面的 `UIView` 用 `convert(_:to:)`，动画没停稳以前读到的一直是起点，画面其实已经走了；要看走到哪儿，读各层的 `presentation()`。
- `safeAreaBar` 里的视图伸出栏外的那一截点不到，触摸落到下面的滚动视图上。收起后顶栏的小胶囊 44pt 点按区按胶囊居中，
  横屏（第一行中线 30pt、收起后顶栏 49pt）下沿伸出 3pt，iPhone 13 mini 横屏点点按区 `dy = 0.95` 处没反应（iOS 27.3 模拟器，
  `testScrollChromeRestoresAfterRotationAndForeground`）。只把透明点按层用 `.offset(y:)` 挪进栏里，看得见的胶囊不动
  （`MarkdownCore.TopChromeHitArea`）。
- 滚动内容顶上的留白会变的（横幅出来、收起），用 `.contentMargins(.top, …, for: .scrollContent)`，不用内容的 `.padding(.top)`：滚到中间时改内边距，画面跟着跳；
  `contentMargins` 停在最顶才跟着让，滚到中间不动（iOS 27.3 模拟器，`testStartPageOnlyMovesWhenItIsAtTheTop`）。预览页的留白是 CSS 内边距，同样会跳，
  `preview.js` 的 `setContentInsets` 里留白变多少就补滚多少。
- 铺满整页、大部分透明的一层（横幅只占顶上一小块），不要把 `.accessibilityHidden(_:)` 加在铺满的框上：值是 false 也会在辅助功能树里留下一个盖住整页的节点。点按不受影响，
  旁白用手指摸、XCUITest 对元素 `tap()` 却落不到下面的正文上（iOS 27.3 模拟器，`testRenameRightAfterCreateKeepsLatestText`）。加在里面真正有内容的那一块上。
- SwiftUI 里的自定义 `Layout` 要排两遍：先按能给的宽度量一遍，再把 `sizeThatFits` 给出的总宽当成 `proposal` 传回来，照它摆（iOS 27.3 模拟器，`AddressLabelLayout`）。
  两遍分得不一样，外层仍按第一遍的宽度居中，看得见的字就偏。规则和用例在 `MarkdownCore.AddressLabelRules`，写别的 `Layout` 也要拿总宽再排一遍核对：
  - 3x 屏上的宽度带 1/3 点的小数，相加再减回去会差 `1e-14`。代码里比较放不放得下时要留容差。
  - 文字整个字整个字地截，截完可能就低于「太窄就不写」的门槛，量完要再比一次。
  - 量文字时照实给，不要多给：系统文字少给 0.0002 点以内照样不截（480 种字、字号、屏幕量的），多给半点会多排出一个字。
- 开着的时候改系统字号，`UIButton.Configuration`的按钮跟不全（iOS 27.3模拟器）：`preferredSymbolConfigurationForImage`写成`textStyle`的，符号停在原来的大小；带字的，字当场变，高度却停在上一档。
  符号在`configurationUpdateHandler`里按按钮此刻的字号算出`pointSize`（读过的特征变了，系统会再调它），带字的在字号变化时调`invalidateIntrinsicContentSize()`（`FormatBarModule`）。
  新打开的都是对的，所以两种都要测：已经是大字号时打开，开着的时候改。
