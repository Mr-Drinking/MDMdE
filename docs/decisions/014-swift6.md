# ADR-014 Swift 6 语言模式（已定）

[返回技术决策目录](../decisions.md)

**结论。**

- 正式工程和 `Packages/` 一律用 Swift 6 语言模式。编译器跟着 Xcode 走：2026-12-05 是 Xcode 27.2 带的 Swift 6.4.2，2026-12-15 升级至 Xcode 27.3 带的 Swift 6.4.4；
  它接受的语言模式是 4、4.2、5、6，6 是最新的。
- App 目标打开 Approachable Concurrency，默认隔离（Default Actor Isolation）设为 MainActor，代码默认在主线程运行。
  这两项是 Xcode 27.2 新建 App 模板的默认值；模板的语言模式仍是 5，我们改成 6。
- `Packages/` 里的逻辑包不设默认隔离，纯逻辑任何线程都能调用：语言服务、字数统计可能在后台用到它们。
  要和界面同在主线程的类型显式标 `@MainActor`，比如 `MarkdownCore` 的文稿会话和会话池（ADR-007「代码约定」）。
- 实验保持 Swift 5，不迁移。它们是一次性的原型。

**依据。**

- 新工程只支持 iOS 27，没有旧代码要迁移，现在切成本最低；以后再切，要回头改已经写好的代码。
- Swift 6 模式把数据竞争变成编译错误。代码由代理写、一人验收，这类问题在审阅时最难看出来，出了问题也最难复现。
- 项目里有真实的跨线程场景：链接分析在自己队列上的 JSContext 里运行（ADR-004），libgit2 的耗时操作在后台（ADR-005），
  `UIDocument` 读写文件要协调，预览与 WKWebView 之间要传消息。

**实测**（2026-12-05，在 Mac 上把现有代码换成 Swift 6 模式试编译）：

- `MarkdownCore`：没有错误和警告，29 个测试全过。已经切换（`swift-tools-version: 6.0`，`swiftLanguageModes: [.v6]`）。
- 实验 05：没有错误。
- 实验 01：1 个错误，控制器对 `NSTextContentStorageDelegate` 的遵从跨进了主 actor；打开 Approachable Concurrency 后消失
  （编译器把这个遵从推断为只在主线程）。
- 实验 03 的 Swift 宿主：没有错误，6 个警告，都是在后台队列和回调之间传递不能跨线程共享的值（`[String: Any]`、回调闭包、`self`）。
  正式实现（`MarkdownCore.LinkAnalyzer`）做成了一个用自己队列的 actor，没有警告。

**备选。** 和 Xcode 模板一样用 Swift 5 模式加 Approachable Concurrency：迁移压力小，但数据竞争不会挡住构建。

**要验证。** 内容存储代理的遵从被推断为只在主线程之后，如果系统在后台线程调用它，Swift 6 模式下会在运行时报错，
而不是悄悄出错。预期系统只在主线程调用（未验证），正式工程上真机时留意。
