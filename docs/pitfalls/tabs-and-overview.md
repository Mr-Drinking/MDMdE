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

- 用 `drawHierarchy` 截滚动视图，会把系统的顶部边缘虚化一起截进去。要干净的图就裁掉顶栏后面那一截（虚化画在那里；
  渐隐会不会越过这一截未在真机验证），不要临时藏起虚化再 `afterScreenUpdates: true`：那样每次都要同步渲染一帧，
  屏幕上的虚化还会闪一下（`TabContentSnapshotter`）。
- SwiftUI 的 `reorderContainer(for: Item.self)` 按元素类型认条目：`.reorderable()` 所在的 `ForEach` 要直接遍历 `[Item]`。
  iOS 27.2 模拟器上，`LazyVGrid` 从前往后拖，松手时卡片会短暂消失，去掉 `.contextMenu` 也一样。
  总览用非懒加载的 `TabOverviewGridLayout` 保留长按菜单和系统重排；宽屏标签栏改回纯 SwiftUI 非惰性 `HStack` 配合 `.reorderable()` 与静态玻璃 `.glassEffect(.regular, in: Capsule())`（按下不整条回弹，见 `docs/decisions.md`；真机拖拽手感与重排未验证）。`.contextMenuPreview` 要包含名称，`.dragPreview` 只包含圆角缩略图。
- `.navigationTransition(.zoom)` 的起点只能在呈现方：被呈现的一层只能从起点视图里长出来、缩回起点视图。要「页面缩进卡片、卡片放大成页面」
  这种两头都对得上的效果，自己动截图：不带系统动画弹出透明的全屏层，在里面把截图从整页的位置挪到卡片的位置（`TabOverviewHost`）。
- 离开文稿前的存盘是异步的，回来以后不要再读 `currentIndex`、`selectedID`、`currentDocument`：这期间用户可能已经新开、切换或关掉了标签页，
  导航会落到别的标签页上，或者把刚换了文稿的标签页当成原来那篇关掉（0.3.2 构建 36）。发起时记下「哪个标签页上的哪篇文稿」，
  回来按标签页标识重新找，对不上就作废；收尾的闭包只用传给它的下标或标签页集合（`WindowModel.leaveDocument`、`closeTabs`）。
