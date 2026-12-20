# 已知的坑 · 布局与尺寸

[返回目录](../pitfalls.md)

- 测固定宽度下的正文边距时，把编辑器放进指定大小的子控制器。只设测试窗口的 `frame`、用编辑器容器做根控制器，
  iOS 27.3 模拟器 iPhone 18 Pro Max 上 956pt 宽的居中用例读到左边距 78pt，换成子控制器后与 iPad 一致为 128pt
  （`testContentSizeSurvivesSidebarLeadingAndResizeUpdates`）。

- iOS 27.1 起 `UIView` 的默认布局边距是 0（27.2 发布说明；iOS 27.3 模拟器复测仍如此）。视图控制器的根视图仍有系统给的最小边距，
  子视图要沿用就设 `preservesSuperviewLayoutMargins = true`。
- `GeometryReader` 量到的宽度是去掉左右安全区后的那一段；里面的视图忽略左右安全区铺满时，实际宽度是 `leading + width + trailing`。
  iPad 的边栏浮在正文上面，它的宽度算在左边的安全区里：按量到的宽度排并排视图，编辑区几乎全在边栏底下（`DocumentTabView.contentBody`）。
- `safeAreaBar` 里的视图伸出栏外的那一截点不到，触摸落到下面的滚动视图上。收起后顶栏的小胶囊 44pt 点按区按胶囊居中，
  横屏（第一行中线 30pt、收起后顶栏 49pt）下沿伸出 3pt，iPhone 13 mini 横屏点点按区 `dy = 0.95` 处没反应（iOS 27.3 模拟器，
  `testScrollChromeRestoresAfterRotationAndForeground`）。只把透明点按层用 `.offset(y:)` 挪进栏里，看得见的胶囊不动
  （`MarkdownCore.TopChromeHitArea`）。
