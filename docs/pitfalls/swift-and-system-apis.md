# 已知的坑 · Swift 与系统接口

[返回目录](../pitfalls.md)

- Xcode 27.3在通用模拟器构建界面测试包时也运行App Intents元数据提取。若只在`MDMdEUITests`看到`Metadata extraction skipped, no AppIntents.framework dependency found`，核对该测试目标的系统框架依赖（`project.yml`）。正式App无需为此加依赖。

- Swift 调不了 C 的可变参数函数，比如 libgit2 的 `git_libgit2_opts`：要在 C 里包一层不带可变参数的函数。
- 旧编码（iOS 27.3模拟器，和同时期的macOS对照过）：
  - `String.localizedName(of:)`在iOS上只认Unicode那几种，GB 18030、Big5这些都返回空字符串；macOS上有名字。`availableStringEncodings`也不一样，iOS有88种，macOS有105种。
  - 同一种编码两边的宽严不同：遇到代码页950没定义的字节，macOS读不出（返回`nil`），iOS读成私用区的字，不报错，显示时那些字就没了。
    要判断读没读通，解出来以后再查有没有私用区、未分配的码点和0x80以上的控制字符（`LegacyEncoding.read`）。认编码的改动要在模拟器上跑，不能只看`swift test`。
- 系统框架的行为看不懂时，在自己的代码里下断点看调用栈里的方法名，或者对框架方法下符号断点。
- App数据容器的绝对地址会变，不要存进偏好或磁盘留到下次启动比。iOS 27.3模拟器上每次`simctl install`（同版本重装、升级、降级都算）都换一个目录名，
  里面的文件原样搬过去，inode和时间不变；真机更新App时变不变**未验证**。苹果DTS说iOS一直是这样，什么时候变没有文档，不该用绝对地址记自家容器里的东西
  （开发者论坛713793、741964）。自家容器里的存工作区里的路径（`WorkspacePath`）或文件名；备份里已经存了绝对地址，读回来先换成现在的（`SessionBackup.relocated`）。
  换算时问文件索引，不要拿`Documents`加路径拼：外部文件夹不在那里面，头一级是编号，不是磁盘上的名字。
  测试把整个容器目录改个名再启动（`BackupRecoveryTests.testDraftStaysEditableAfterTheContainerMoves`）。
- SwiftUI 的 `.onChange` 在这一轮 `body` 算完、`UIViewRepresentable.updateUIView` 已经拿到新属性之后才跑：在 `onChange` 里改的
  `@State` 要到下一轮才进得了 `updateUIView`。同一个标签页换文稿那一帧，预览拿到的是「新文稿 + 上一篇的行号」，已经加载好的页面当场就按它排了。
  要么按模型直接算出来，要么传闭包、用到时再取（`GFMPreviewWebView.initialLine`）。
- `UIColor`的动态取色闭包要标`@Sendable`。App目标默认隔离为`MainActor`，不标就算主线程的；SwiftUI放动画时会在它自己的渲染线程上取色，运行时一核对隔离就当场闪退
  （`_swift_task_checkIsolatedSwift`，长按标签条的一格就会，iOS 27.3模拟器）。只在UIKit里用的也一样标（`EditorPreferences`，`testColorsResolveOffTheMainThread`）。
- 在视图树里递归找东西，不要写`view.subviews.lazy.compactMap(find).first`：惰性的`compactMap`为了挑出头一个先算一遍，取它的值时又算一遍，套在递归里每深一层就多算一倍。
  找得浅、找不到时都看不出来。地址栏里打着字转屏，要从窗口往里找第十八层的输入框，这样写翻了176万次，主线程卡一秒上下（iOS 27.3模拟器，调试构建；优化过的约七分之一）。用`UIView.firstInTree`。
- 长字符串不要当SwiftUI视图的属性。外层每重算一次，SwiftUI就拿新旧两份属性逐个比，字符串用`==`；编辑器交出来的中文串走规范化的慢路，
  11万字比一遍上百毫秒（iOS 27.3模拟器）。顶栏胶囊缩放时每帧都重算，开着预览就一直掉帧。视图里只放版本号和取正文的闭包，用到时再取
  （`GFMPreviewWebView.markdown`）；版本号要在`body`里读，不然改了字不刷新。
- 文本存储、`UITextView.text`交出来的是系统字符串（桥接过来的`NSString`）：整份拿到手几乎不花时间，逐个去取很慢。108万字，`Array(text.utf16)`约7毫秒，
  按UTF-8字节比一遍约100毫秒，逐行`lineRange`加`substring`再按`Character`看约70毫秒（Mac，发布构建）。要看全文就先整块取成码元，不到0.1毫秒，再在数组上看
  （`MarkdownCore`的`String.utf16Units`）。先`makeContiguousUTF8()`没有用，光转换就要45毫秒。
  - 按码元看和按`Character`看，结果会不一样：`Character`把后面的组合附加符号、变体选择符算在一起，还认规范等价（U+1FEF等于反引号）。
    认Markdown标记一律按码元，和预览用的markdown-it一致（`BlockParser`）。
    链接里的`#`、`?`也是：「## ⚙️ 设置」的锚点以U+FE0F开头，HTML里照原样写时和`#`凑成一个`Character`，`split(separator: "#")`、`hasPrefix("#")`都认不出
    （`String.split(atFirst:)`按Unicode标量切）。
    路径里的`/`也一样：名字以单独的附标、零宽连接符、变体选择符开头的（键盘打不出，从别处拷来才有），`split(separator: "/")`切不开、`hasPrefix(文件夹 + "/")`认不出，
    结果是整个文件夹改名、移动时漏掉它，里面开着的稿没先存好。工作区里的路径不写成文字，用`WorkspacePath`；链接、磁盘地址这类本来就是文字的，切用`WorkspacePath.components(of:)`，
    看在不在文件夹里用`PathIdentity.isSameOrDescendant`，都按字节比。
  - 半个代理项只有系统字符串留得住，写成UTF-8、换成Swift原生串都变成U+FFFD。测这种情形要用`NSString(characters:length:)`造。
- 名字里的`:`：`lastPathComponent`、`contentsOfDirectory`给的是`:`，系统的显示名（`localizedName`、`FileManager.displayName`）写成`/`，反过来磁盘上也不会有`/`。拿显示名当文件夹的名字，要先换回来
  （`ExternalFolderNaming`），不然路径断成两截。
- 等一件异步的事办完，不要用 `.onChange(of:)` 盯一个布尔值：界面刷新之前变真又变回假的，看不到；几件事共用这个值时，别的事没完它就一直是真，一直等不到。
  用 `Observations` 直接等要的那个事实，它先给现在的值，之后变了再给（`PageSwipe.turnPage` 等标签页存完盘，`testPageComesBackOnScreenWhenLeavingIsRefused`）。
- `NSUbiquitousKeyValueStore` 的 `InitialSyncChange` 按文档是「首次从 iCloud 下载之前的本地写入被丢弃了」才发的，每个账号在一台设备上只来一次。
  不要把「没收到它」等同于「云端状态未知」一直等下去：云端为空、本机又没写过任何键时可能根本不发（**未在真机验证**），关掉再打开同步时也不会再来。
  本机缓存里已有任何已知的键，或者这个账号以前确认过，都算确认；确认不了要有超时和出路（`CloudPreferencesSync`）。
- `NSUbiquitousKeyValueStore` 换了 Apple 账号（`AccountChange`）以后，缓存里已经是另一个账号的数据：处理函数里必须立刻返回，
  不能接着往下读键或写键。iCloud 云盘的身份变化（`NSUbiquityIdentityDidChange`）和 KVS 的 `AccountChange` 先后不定，
  App 也可能是在没运行时换的号：不能靠信号先后，也不能靠「清掉基线就安全」（起初这样做，清了基线以后的那次合并按并集，
  把旧账号的收藏写进了新账号）。现在每次合并前核对账号标识和 KVS 里的云端标记，条目记所属账号，启动时先认账号再合并。
  iCloud 冻结也是这样：两条通知都只当作「去核对一次」，按读到的账号决定。起初给两条通知配对去重、再加等待时限，
  修了三轮，每轮都漏掉一种先后次序（先重探后通知、冷启动、退出和登录各报一次）。
- `NSUbiquitousKeyValueStore` 读不到某个键，可能是缓存还没加载、同步失败，也可能是写入超额被拒，不一定是别的设备删了。
  三方合并里「基线有、云端没有」就是删除，所以基线只记写完读回一致的键；读不到云端标记时不合并。
  超额按头文件说是 `set` 时就不加入存储（**未在真机验证**），服务器那头拒了以后本机缓存还留不留那个键也没验证。
- `NSUbiquitousKeyValueStore` 用 `removeObject(forKey:)` 删掉的键，离线过的设备回来能不能收到：头文件只说值变了会通知、
  带上变了的键，没写删除（**未在真机验证**，收藏取消收藏靠它）。不可靠就改成删除标记：值里写 `removed`，过一段时间再清。
- App目标打开Approachable Concurrency且默认隔离为`MainActor`时，`Task.detached { @MainActor in ... }`捕获`@Sendable`完成回调，Xcode 27.3报隔离检查器内部错误（`pattern that the region-based isolation checker does not understand how to check`）。把主线程逻辑拆成`@MainActor`静态辅助方法供纯`Task.detached`调用即可（`MarkdownDocument.autosave`）。升级Xcode后可以再试原写法。
- `withCheckedContinuation`不响应任务取消：挂在上面的等待要等到有人`resume`才回来。要能取消，外面包一层`withTaskCancellationHandler`，取消时把自己从等待表里摘掉再`resume`。
  `onCancel`可能在任意线程调用，摘除要回到主线程做（`SessionOperationQueue`，`testCancelledQueuedSaveReleasesSavingStateImmediately`）。
- `Task.yield()`让出几拍，保证不了主线程上别的任务先做完。让出一拍、没标`@MainActor`的`Task.detached`起头、叫醒停在`withCheckedContinuation`上的任务，都要绕一趟后台线程池，两头都在主线程也一样；
  谁先回来由系统定，和优先级、构建配置都有关系（macOS 27.4，把线程池占满20毫秒试出来的）。随机序列的收尾原来只让出8拍，同一个种子调试版跑300遍都过，发布版七成在会话读完盘以前就核对，报成漏读。
  要等的事，拿着它的任务等（测试里的`WatchedSession`）。
- 测试目标没开 Approachable Concurrency（`project.yml` 只给它设了 Swift 6）：在测试里写 `await session.document.revert(toContentsOf:)` 报
  `sending value of non-Sendable type 'MarkdownDocument' risks causing data races`，同一句在 App 目标里能编译。
  测试里用带完成回调的那个重载，外面包一层 `withCheckedContinuation`（`testDeletedDocumentIgnoresUTF8ConversionAndLaterDiskReloads`）。
- 用例没接住 `callAsyncJavaScript` 抛出的错时，XCTest 报成 `failed: caught error: "InvalidTransition { phase: idle … }"`（iOS 27.3 模拟器）。
  那是系统私有框架 `Gestures` 的内部错误，和用例、网页都没有关系；在用例里 `do`/`catch` 打出来才是真的，多半是网页还没载入完，`Can't find variable: MDPreview`。
  直接抛的 `NSError`、Swift 错误都照实报。为什么会报错对象**未验证**。
- `CharacterSet.controlCharacters` 不只是控制符：Foundation 把 Unicode 一般类别 Cc（控制符）和 Cf（格式字符）都算在里面。
  拿它过滤文件名，会把组合表情用的零宽连接符 U+200D（👨‍💻、🏳️‍🌈）、波斯文和印地文用的 U+200C、软连字符 U+00AD 一起拦掉或剥掉。
  只想拦控制符就按标量看 `properties.generalCategory == .control`，换行另外用 `CharacterSet.newlines`
  （`MarkdownCore.FileNameCollisionRules.isDisallowedControlScalar`）。测这类规则时把字符放在名字中间：放在首尾会先被去空白那一步裁掉；
  比较结果按标量逐个比：Swift 的字符串相等按规范等价算，文件系统还回来的名字换了规范化形式也看不出来。
- 取消正在`for await`一个`AsyncStream`的任务，取消以前`yield`进去的那些照样会收到。旧的作废、换新的一份时，循环里每次先看`Task.isCancelled`：
  连打两个`#`，上一个`#`的标题混进新列表，选了就写成断链（`LinkCompletionModule.load`）。
