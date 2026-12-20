# 已知的坑

系统框架、工具和依赖里踩过的坑，按区域分节。改到哪块，先读哪节（索引在 `AGENTS.md`「已知的坑」）。
踩到新坑写进对应的一节，写明系统版本、模拟器还是真机；没验证的标「未验证」。实验里的坑写回实验自己的 README。
改哪里都会碰到的几条不在这里，在 `AGENTS.md`。

## 预览与语言服务（JavaScript）

- Node的模块URL里空格和中文会转义，构建与验证脚本定位目录要用`fileURLToPath`。esbuild的`metafile.outputs`以`absWorkingDir`为基准，临时重建时要先把工作目录和临时目录都解析为真实绝对路径，再按工作目录还原输出键、相对当次输出目录生成声明里的文件名（`Web/Preview/build.mjs`，Node 26、macOS）。不区分大小写的卷上，只改文件名大小写仍能按原路径打开。`--check`要比对目录项的实际拼写。
- Node 26在macOS上会照原样返回相对的`TMPDIR`。若把相对的输出路径交给esbuild，它按工作目录写，Node却按启动目录读和清理。带`--preserve-symlinks-main`启动时，入口路径也可能保留软链接。测试服务要用解析后的资源根目录核对请求边界。
- DOMPurify 会删掉值里含 `-->` 的 HTML 属性：Mermaid 源码不能放进属性。
- DOMPurify 也会删掉自定义协议的绝对地址（`<img src="mdpreview://…">` 等）：预览里的图片、音视频用相对路径，靠 `<base>` 解析。
- Mermaid 自带的 `mermaid.min.js` 打包了 Eclipse ELK（EPL），不要直接复制进 `dist/`。预览页从 ESM 入口自己打包并去掉 ELK
  （`Web/Preview/build.mjs` 的 `noElk`）；升级 Mermaid 后构建报这一步的错，是它注册排版器的写法变了。
- MathJax 4 的字形和扩展按需加载：用 `tex2svgPromise`，同步的 `tex2svg` 遇到没加载的部分会抛出「重试」。新加 TeX 扩展要同时进
  `Web/Preview/src/mathjax.mjs` 的清单，否则不会打进包、也不放行。MathJax 文件里的字形按原字体的许可证另列（NewCM 是 GFL，
  部分符号取自 AMS msam10，是 OFL）；升级 MathJax 要先核对新版本的字形来源，再改 `scripts/third-party-notices.mjs` 的 `GLYPHS_IN`；
  还要查复制的文件里嵌了哪些别的 npm 包（找别人的版权注释，比如 mhchem 扩展里的 mhchemparser），再改 `EMBEDDED_IN`，不改就构建失败（ADR-009）。
- 预览页设置 `<base>` 之后，`#锚点` 链接会解析到别处，要由脚本接管。解析和滚动只在 `preview.js`（`anchorTarget`、`scrollToAnchor`）做；
  App 里桥接脚本对 `#` 链接只拦默认行为，两边都滚会抢同一段平滑滚动。桥接脚本在 `.defaultClient` 世界，拿不到 `.page` 世界的 `window.MDPreview`。
- DOMPurify 默认删掉值和 `document`、`<form>` 的属性同名的 `id`、`name`（`links`、`images`、`name`、`title` 等，防 DOM Clobbering）。
  标题 id 因此加 `user-content-` 前缀（同 GitHub），也免得 `# content` 和外壳的 `<article id="content">` 撞名；链接里照常写不带前缀的 `#slug`。
- `mermaid.initialize` 改的是全局配置，Mermaid 画图途中还会反复读它：`initialize` 要和 `render` 放在同一个串行任务里，
  否则画到一半换深浅色，排着队的图会按新主题画、却存进旧主题的缓存键。换深浅色时不要递增 `renderGeneration`：
  会打断正在进行的公式渲染、断开屏外公式的按需渲染，`render()` 也会提前返回、漏发 `rendered`。Mermaid 另按「轮」计数（`startMermaidRender`）。
- App 里预览的滚动位置由 `PreviewWebView.swift` 注入 `.defaultClient` 世界的桥接脚本上报；`Web/Preview/src/preview.js` 自己的 `scroll` 监听在 App 里不装
  （页面世界拿不到原生的消息处理器，只给演示页用）。改上报逻辑改桥接脚本；两个世界共用 DOM，程序滚动的「不回报」窗口放在 `dataset.ignoreScrollUntil` 上。
- 语言服务用的 Markdown 解析器必须识别 YAML 头，否则它会被当成二级标题。
- 构建脚本里不带语言环境参数的 `localeCompare`（`Intl.Collator()` 同此）跟着 `LC_ALL`、`LANG` 走：丹麦语环境把 `aa` 排在 `z` 后面。
  要在别的机器上重新生成也一字不差的文件（第三方声明），排序固定写 `'en'`（`scripts/third-party-notices.mjs` 的 `compareComponents`）。
- 判断「是不是直接运行本文件」要比真实路径：主模块的 `import.meta.url` 是解析过链接的路径，`process.argv[1]` 没解析。macOS 的 `/tmp`、`/var` 本身是链接，
  `node /tmp/x.mjs` 时 `path.resolve(process.argv[1])` 是 `/tmp/x.mjs`，`import.meta.url` 是 `/private/tmp/x.mjs`，两者对不上，入口就悄悄不执行
  （Node 26 实测）。用 `fs.realpathSync(process.argv[1])` 去比（`scripts/third-party-notices.mjs` 的 `isMain`）。
- MPL-2.0 标准全文自带 Exhibit B 的模板，正文好几处也写着「Incompatible With Secondary Licenses」：按关键词查 Exhibit B，凡附了标准全文的包都会被误拦（ADR-009「2026-12-16 补」）。

## 编辑器排版（TextKit 2）

- 倾斜属性 `obliqueness` 和拉伸属性 `expansion` 在 TextKit 2 下不受支持（iOS 27.3 SDK 头文件仍为 `API_TO_BE_DEPRECATED`）。
- 文本视图里系统自带的链接点按与长按，触不触发看链接属性放在哪里，与能不能编辑无关（iOS 27.2 / 27.3 模拟器，ADR-008）：
  只加在显示副本上时不触发；加在文本存储上时，正在编辑也是一点就打开链接。苹果文档「只在不可编辑时可交互」的说法不成立。
- 一个段落只认第一个字符上的段落样式：段落样式要加在整段的范围上。
- 内容存储代理（`textContentStorage(_:textParagraphWith:)`）只在段落重新生成时被调用。`textLayoutManager.invalidateLayout(for:)`
  只重新排版，样式会停在旧的状态；要重新套样式，在 `performEditingTransaction` 里对文本存储标记一次属性改动（见实验 01 的 `restyle(_:)`；iOS 27.3 模拟器复测仍如此）。
- 重套样式的范围要小，只从改动处往后：让整篇失效，TextKit 2 会重新估算视口外的高度，长文里滚动位置会乱跳。
  判断代码块变了没有要先按改动换算位置再比较，在代码块前面打字只是平移（`MarkdownCore.CodeBlockMap.restyleRange`）。
- 代码与正文要同字号、同一个固定行高，否则段落在代码和正文之间切换时行高变化，下面的内容会挪。行高倍数（`lineHeightMultiple`）
  乘的是每行自己的自然高度，等宽字体的行比含汉字的正文行矮，不能用它。
- 带文字样式的正文字体（`preferredFont(forTextStyle: .body)`）自带约 1.72 点行距，TextKit 2 会把它叠在固定行高之上。
  要每行一样高，排版用同字号、不带文字样式的系统字体（见实验 01 的 `MarkdownStyler`；2026-12-15 iOS 27.3 模拟器复测仍如此）。
- UITextView 自己就是 `NSTextLayoutManager` 的代理（UIKit 内部类），不要覆盖。要自定义排版片段（比如画圆角底色），
  插一层转发，只在 UIKit 给的是普通 `NSTextLayoutFragment` 时才替换（见实验 01 的 `LayoutFragmentProvider`）。
- iOS 27 起 `UITextView` 遵从视口布局控制器的代理协议，子类可以覆盖那几个方法（ADR-008），但一律要调 super：
  头文件标了 `NS_REQUIRES_SUPER`。
- 中文和西文混排的表格，只有在中文恰为两个西文字宽的等宽字体下才看得出对齐。
- `NSTextTable` 在 iOS 27 开放给了 UIKit，但不要放进编辑器：macOS 的 `NSTextView` 遇到它会退回 TextKit 1，
  `UITextView` 在 iOS 27.3（24C64）模拟器实测同样会退回（2026-12-15：插入 `NSTextTableBlock` 后未访问 `layoutManager`，系统日志报 `switching to TextKit 1 compatibility mode`，`textLayoutManager` 变为 `nil`；真机未验证）。
- iOS 27.2 TextKit 2 `UITextView` 在改完左右 `textContainerInset`（布局失效）且视口尚未重排时，若紧接着单改底边距或调用 `setContentOffset`，
  随后再改 `frame` 宽度和左右边距，末段坐标会被缓存到 `y = 0`，`ui_contentSizeForLastContainerView` 从此只返回末段高度导致滚不动（纯原生 `UITextView` 模拟器实测）。
  不要在 `updateUIViewController` 或键盘通知里趁旧 `bounds` 同步改 `textContainerInset`，统一标 `setNeedsLayout()` 交由 `viewDidLayoutSubviews` 在最终 `bounds` 下一次性应用，
  且 `contentInset.top` / `setContentOffset` 写在 `textContainerInset` 之前（`EditorViewController`）。
  排好顺序躲不全：宽度先变、边距后到也会卡死（那一轮 UIKit 按旧边距算容器宽度，956pt 转 440pt 带 320pt 边栏只剩 26pt 宽）；
  iPad 横屏并排时分隔条动画只改宽度、不改边距，也时有时无地卡死（内容高度从约 3600pt 掉到 204pt），哪次卡跟布局时机有关，
  改动一处无关的约束更新都会让它从不出现变成三四次出一次；长文先在零宽度下写入、接上窗口后再排版，内容高度卡在 180pt。
  所以 `viewDidLayoutSubviews` 在宽度或左右边距变过之后查一次：末段不是首段、坐标却是 0，就让整篇 `invalidateLayout(for: documentRange)` 再排版
  （`EditorViewController.repairCollapsedLayoutIfNeeded`，10万字长文上检查约 0.06ms）。只让末段或视口重新排版、`layoutViewport()` 都救不回来。
  2026-12-15 iOS 27.3（24C64）模拟器复测仍复现：带 `NSTextContentStorageDelegate` 动画切换 956 ↔ 440pt 时首轮回宽即塌陷到 `h=196, y=0` 并持续锁死；纯原生改边距→`setContentOffset`→改宽后 `layoutViewport()` 也无法恢复，整篇失效并 `ensureLayout` 才恢复（零宽预载入 10 万字的简化探针本次未触发）。
  TextKit 2 的 `UITextView` 不认 `textContainer.widthTracksTextView = false`：设了以后改视图宽度，容器照样按「视图宽度减当前边距」变（iOS 27.2 模拟器日志；iOS 27.3 模拟器复测仍复现，设 500pt 后视图缩至 250pt 左右各 20pt 边距仍被改写为 210pt）。
- 常驻的 `EditorViewController` 换容器（转屏、宽窄切换、进出并排）时新旧两棵视图树会短暂并存，旧容器的 update 晚到会把编辑器抢回去，
  随后旧容器拆除时编辑器被一起摘掉，正文整块空白（深色下全黑；机制是推断，按它改后复现用例通过）。只让最新认领的容器挂编辑器，拆除时交还给剩下的最新容器
  （`EditorContainerController.claim(_:)`、`releaseClaim()`）。这个问题浅色、接硬件键盘时复现不出来，要用深色加软键盘试。

## 键盘

- 接着实体键盘时，iOS 27.2 把键盘「最小化」，屏幕上只剩输入附件（格式条），系统**不发任何键盘位置通知**（`keyboardWillShow`、`WillChangeFrame`、`DidHide` 都没有）。
  要知道接没接键盘用 `GCKeyboard.coalesced`（App 刚启动时可能还没发现键盘，开始编辑时再查一次；2026-12-15 iOS 27.3 无头模拟器复测仍符合，但因弹出了软键盘，最小化实体键盘不发通知未在 27.3 复测）；要等格式条退下，看它的 `didMoveToWindow`（`FormatBarModule`、`WorkspaceShell`）。
  模拟器默认接着实体键盘，测屏幕键盘要先在 Device Hub 打开软键盘。
- 转屏换容器之后，`keyboardWillChangeFrame` 有时只报格式条那 60pt，主键盘那一块只在 `keyboardDidChangeFrame` 里出现一次，随后又被只报格式条的通知盖掉
  （iOS 27.2 模拟器，软键盘）；按通知算遮挡，转屏后文末会压在键盘下面。
  遮挡高度直接取 `view.keyboardLayoutGuide.layoutFrame` 与 `view.bounds` 的交集；只读这个值的话，格式条单独变高时没有布局回调，
  要放一块钉在键盘布局指南上沿的隐藏零尺寸视图，让它触发 `viewDidLayoutSubviews`（`EditorViewController.keyboardGuideTracker`）。

## 剪贴板、拖放与文件

- 组合重音和预组合字符在 Swift 中可能相等。磁盘判定用字节、更新编辑器却用字符串相等，会让关闭时写回旧字节。
  `testReviewUnicodeDisk` 同时检查编辑器、脏状态和关稿后的磁盘字节。
- `UIDocument`获取写协调前，文件呈现者仍可能改写原件。用`testPresenterChangingDiskDuringCoordinationBlocksSave`在让出写权限时改写，用`testCoordinatedSaveRejectsChangedBytesWithSameTimestamp`在取快照时保留原时间戳改写。保存前单看修改时间会漏掉这两种情况。
- 系统自动保存也会在另存等待期间进来，须接回会话队列（`testSystemAutosaveWaitsForCopyAndUsesLatestText`）。`UIDocument.close`也会请求自动保存，不能让它等排在关闭后面的保存；关闭途中因晚到输入返回失败时须兜底重开原件并补备份，不误报权限错（`testFailedCloseWithLateInputReopensOriginalWithoutSaveError`）。主动中止一次写入（指纹变化或取消）后，系统状态通知可能晚一拍带上`.savingError`，不要再报一次权限错误（`testLateSavingErrorNotificationAfterSuppressedWriteIsIgnored`）。
- 队列等待计数与实际写盘状态必须分开：排队等待中的保存如果共用「正在写盘」标记，会把排在它前面的冲突处理中止，也会让无改动的文稿误入`.saving`（`testConflictResolutionNotBlockedByQueuedSave`）。可取消的队列等待要用`withTaskCancellationHandler`立即退队，不能只靠`withCheckedContinuation`拖到前序慢操作结束（`testCancelledQueuedSaveReleasesSavingStateImmediately`）。
- 相邻合并的保存只能共享未取消的失败结果，不能盲目缓存成功：`continuation.resume()`到下一个等待者恢复之间，主线程仍可能到达新输入、冲突或断开，成功时必须让后续等待者做零I/O复核；调用方离开文稿回来也要复查`needsAttentionBeforeLeaving`（`testQueuedSaveBatchDoesNotReuseStaleSuccessAcrossNewEditsOrDetachment`）。
- 磁盘比对口径与协调写入指纹核对必须一致：外部仅改CRLF或增删UTF-8 BOM判为`.unchanged`时，须同步刷新基线记录的原始字节指纹，否则后续保存会在协调区反复撞`.diskChanged`进入假冲突（`testUnchangedCRLFOrBOMDoesNotCauseFalseConflictOnNextSave`、`testCoordinatedSaveAfterExternalCRLFChangeSucceedsWithoutFalseConflict`）。每次落盘用写入标识而非严格递增版本号去重，免得同版本再次写盘（如「保留我的版本」）漏刷备份的`fileID`（`testSameRevisionSaveRefreshesBackupFileIdentity`）。
- 改内部函数在关闭态的返回值（如`flushInQueue`在`isClosed`时由`true`改`false`）要同步巡检所有调用方；已放弃会话尚在队列收尾时，父目录的`isBusy(_:includingAncestors:)`和共享/拷贝前落盘都要把子路径算进忙态（`testFlushSavesUnderPrefixHandlesClosedAndClosingBoundSessions`）。
- 文稿页右上角的「正在保存…」用浮层显示、独立于主横幅测高，不计入编辑器和预览的顶部留白，避免文首编辑、并排预览或与断开/冲突横幅共存时正文反复跳动（`DocumentTabView`）。
- `Task {}`会继承任务局部值。取快照时同步回调另起的共享任务，若继承队列占用标记，会被误当成队列在等自己。只在取快照的同步回调里清掉标记。用`testIndependentRequestFromSnapshotCallback`、`testTransferWaitsForEditsMadeDuringEarlierSave`和`testNestedSessionOperation`一起核对。
- 关稿发现冲突时可以同步返回，`Task.yield()`不保证能看到正在关闭的状态。验证关闭云盘期间再开开关时，先挂住同篇另存的目标目录，等关稿占用路径再拨开关（`SharedAppStoreCloudStateTests.enableDuringDisable`）。
- 测试慢速另存时，将原件放在救稿目录之外。协调写整个目录时，里面打开的原件也会暂停编辑。
  `testReviewEditsWhileSavingCopyOnClose` 在解除阻塞前先确认第二行真的进入会话。
- 批量关闭中，前面存好的文稿还能收到输入。关页前按整批核对，见 `testReleaseRevisitsEditsToAlreadySavedDocument`。最后一个窗口被系统注销后，只保留池内 ID 不够，
  备份写不进去还要给用户一个能打开的页面。正在关闭的空起始页也不能复用。
- 编辑器正文可能比变化通知早到。拆掉最后一个编辑器前要取当前文本，即使没有备份目录也要保留在会话里（`testReleasingLastEditorKeepsTextBeforeNotification`）。
  模拟器上直接改文本存储后立刻换号，备份完成时编辑版本已变。换号确认备份前要同时比版本和全文，必要时补写（`testAccountChangeDoesNotCopyAgainWhatWasAlreadySavedAsACopy`）。
- 等实际显示的窗口接收备份。原文件不在时，历史页会先换成起始页，需要按原标签页ID绑回只读稿。用`testRestoreWaitsForPresentedWindow`检查未显示的窗口不能消费恢复清单。
- iCloud 发出连接通知后，主线程的工作区状态可能还是上一次的。R1 起收藏存规范路径、三方合并，不看文件索引，
  所以不用再等连接落定；显示路径（大小写、带序号的顶级文件夹名）由条目现算。
  `testChangesAfterReconnectNotificationWaitForConfirmation` 在通知后立即取消收藏，验证只删这一条、其他设备的新增条目仍在。
- 拷贝、共享先存盘，系统的保存失败回调可能先到。操作错误只接替同一会话的保存失败提示，保留原会话的「打开文稿」入口。

- 冷启动时，主窗口恢复收件箱和系统 `onOpenURL` 可能处理同一路径。模拟器模型测试里把回调放在导入完成之后，旧路径已经清掉，
  再读会误报「无法打开文稿」。启动时先认领路径，导入完成后忽略已经消失的收件箱拷贝。同路径又有新稿时接着处理。
  若读取第一份前就被替换，只能拿到新稿。第一份已复制后再交付的，两份都要保住。真实跨 App 交付时序未验证。
- `FileHandle` 原地等长改写能保留 inode 和创建日期。把修改时间也还原后，只查文件属性就会误删新交付，或误把已改写的副本当成原稿。
  iOS 27.3 模拟器上用 `testInboxRewriteWithPreservedMetadataIsNeverConsumedAsTheFirstDelivery` 覆盖两种情况。
  清理前在后台同时协调副本读取和来源删除，两边正文都与导入时一致才清来源。空目录用 `rmdir`，不能递归删除。
- 云盘刚接通时，导入和状态更新可能等待同一个扫描任务。两者恢复的顺序不定。把当前通知标为已处理要和换上容器状态一起做，
  等扫描结束才标记会让先恢复的导入误报位置改变（iOS 27.3 模拟器，`testColdInboxProcessesReplacementWhileClaimIsStillInFlight`）。
  自家云盘既可能是目标，也可能是未索引稿的来源。后一种即使导入本地，也要在下载后检查是否换了账号。真实换号未验证。
- 在 iOS 27.3 模拟器里，直接拷贝指向工作区外文件的符号链接，拷过来的链接仍指向原件。单文件导入时取链接指向的普通文件内容。
  测试要比较解析后的路径，并实际改写副本、核对原件。只比较链接与原件的文件标识会漏掉这个问题（`WorkspaceStoreStateTests`）。

- 不打开 `allowsEditingTextAttributes` 的 `UITextView` 只在剪贴板有文字或网址时给「粘贴」：从「照片」拷贝、截屏「拷贝并删除」的剪贴板只有图片，
  编辑菜单、⌘V、键盘上的粘贴按钮都不可用，设了 `pasteConfiguration` 也一样。要在 `canPerformAction` 里按 `UIPasteboard.hasImages` 放行
  （只看类型，不弹粘贴提示；`EditorTextView.acceptsImageOnlyPaste`；iOS 27.3 模拟器复测仍复现）。
- iPad 键盘快捷栏（键盘上方那一排）的「粘贴」按钮交来的内容，App 读不出图片和文件：`NSItemProvider` 和同步读 `UIPasteboard` 都报未授权
  （PBErrorDomain 13，iOS 27.2 模拟器）；长按菜单里的「粘贴」和 ⌘V 可以。读不出来时提示改用这两种（`ClipboardModule`）。
- 「文件」里拷贝或拖来的文件，除了 `public.file-url` 还登记一个 `public.url`：判断是不是网址要先排除带文件地址的，否则交给系统默认处理，
  插进来的是一长串本机 `file://` 路径。
- iOS 26 起 `UIDocument` 存只读的原件时（锁定的文件与 POSIX `0444` 只读权限均在模拟器实测；真机与第三方提供器未验证），会由系统服务把原件「导入」App 的 Documents 根目录、改存那一份
  （系统日志「document is readonly and will be imported now」，`UIDocument.didMoveToWritableLocationNotification`；2026-12-15 iOS 27.3 模拟器复测 `Documents/` 子目录下 `.immutable` 与 `0444` 文件的 `autosave()` 均返回 `false`，并静默拷贝导入到 `Documents/` 根目录且触发该通知），改动从此不进原件。
  定时自动保存走的是内部路径，不经过 `save(to:for:)`：两处都要拦（`MarkdownDocument.isReadOnlyOriginal`）。
- 文件的修改时间变了不等于内容变了：同步服务、别的设备存了同样的内容，都会只动时间戳。看到时间变了就 `revert` 再拿磁盘内容盖编辑器，
  会抹掉没保存的输入和文末留着的空行（0.3.2 构建 36 丢稿的原因）。时间只当「该去读盘」的信号，读出来比内容（`MarkdownCore.DiskReloadResult`）。
  读修改时间只用一个口径（先 `removeAllCachedResourceValues()` 再读 `contentModificationDateKey`），不要和 `attributesOfItem[.modificationDate]` 混着比。
- `await UIDocument.revert(toContentsOf:)` 恢复执行的时候，系统早已调过 `enableEditing()`：放开编辑到调用方恢复之间用户已经能打字
  （iOS 27.3 模拟器，`testTypingDuringExternalReloadOrRevertNotOverwritten`）。revert 之后不要再拿 revert 之前读到的内容去盖编辑器。
  revert 还会重入 `load(fromContents:)`，要不要换成磁盘内容在那里按当时读到的内容判别。
  冲突处理里调用 revert 时冲突标记还没清，`handleExternalReload` 的守卫会把读到的内容挡掉：要用就自己截下来
  （`DocumentSessionCore.revertCapturingContents()`）。
- 拿 `NSFileVersion.currentVersionOfItem(at:)` 当成要选用的版本去 `replaceItem(at:options:)`，抛 Objective-C 异常
  （`NSGenericException`，「You can't use it with current versions」），Swift 里接不住，进程直接退出（iOS 27.3 模拟器）。
  模拟器上本地文件也拿不到真的冲突版本：测「选用某个版本」时把版本内容放在普通文件里，换进原件的动作由调用方传
  （`DocumentSession.resolveConflict(choosingVersionAt:replaceItem:)`）。
- `UIDocument` 呈现着的文件，不要在主线程上同步做协调写入或移动（`NSFileCoordinator.coordinate(writingItemAt:…)`）：
  `UIDocument` 让出文件时要回主线程，两边互相等，永远卡住（iOS 27.3 模拟器，单元测试里模拟「文件」App 改名时踩到）。放到后台线程做。
- `super.presentedItemDidMove(to:)` 返回时 `fileURL` 已换成新地址，主线程收到通知、文件树重扫和标签页迁移都可能还没发生。
  在呈现者回调入口记录移动序号、暂停写入。主线程重扫后核对会话 ID、序号和现址。连移只认最后一次，旧回调不能解锁新一轮的写入。
  iOS 27.3 模拟器上，故意延后重扫后按旧父目录存盘，修前会把输入写到已经移出工作区的文件（`testPendingMoveOutsideDoesNotFlushToTheRemovedOriginal`）。
- 写盘暂停期间不能把改动交给 `updateChangeCount`（`UIDocument` 会去存），但也不能丢：`noteUserEdit` 只因移动暂停时先记下，确认新位置后补记，
  再重排一次自动保存。转为 UTF-8 这种字没变的改动只有这个标记，丢了文件就一直是旧编码；打字丢了标记，要等下一次输入才存
  （iOS 27.3 模拟器，`testConvertingToUTF8DuringAPendingMoveIsWrittenAfterTheMove`）。
- 移走又移回原址时新旧逻辑路径相同。这时不能按「原址上有文件」判断原址被另一篇占用：那个文件就是这一篇（`testRenamedBackKeepsTheClipboardAndSheetOfThatDocument`）。
- 按原路径找页面容易漏掉中途从新名字打开的预览，也会把后来占了旧名的另一篇一起改名。
  已打开的页按 `sessionIDByTab` 跟随自己的会话。应用内操作若需关稿，先完成这篇待处理的外移，再关稿，否则标签页会停在第一次移动前的名字
  （`testPreviewOpenedAtIntermediateNameFollowsTheSessionToItsFinalName`、`testInternalRenameDuringExternalMoveKeepsTheTabOnTheDocument`）。
- `detach` 当场退出路径索引。此后按路径查不到会话，无法据此断言已关稿。用 `session(id:)` 核对存活和释放，
  再从原标签页核对输入和本地副本正文。尚有未留下的改动时，清理缓存不能代替用户放弃（`testPruningCannotDiscardAnUnclaimedDetachedDraft`）。
- 文件操作先关稿时标签页不变，开着这篇的各页都还记着已关掉的会话 ID。只改正在显示的那一页不够：后台页的 `existingSession(for:)` 一直是 nil，
  判断别处是否还开着、修剪缓存和总览缩略图都会漏掉它。重开会话时把同一路径上记着已关会话的页一起改认（`testDuplicatingAnOpenDocumentRebindsItsOtherTabs`）。
- `UIDocument` 把呈现着的文件让给别的写入方（协调移动、改名）以后，要过一会儿才收回来（iOS 27.3 模拟器上约 0.5 秒，这期间
  `documentState` 带着 `.editingDisabled`）。收回来时文件不在它的地址上（这期间被不协调地直接删掉了），它当成被写入方删掉，
  自己把内容存一份回去（系统日志「document deleted by writer, so initiating save」），文件又冒出来，没有未存的改动也一样。
  补写用例时踩到：改名以后马上直接删掉文件，删早了就这样，测试里要等 `.editingDisabled` 放开再删
  （`ExternalDocumentMoveTests.testMovedAndThenReallyGoneStillEndsAsDeleted`）。连着两次协调移动没有这样（第二次在它收回来之前，
  中间的地址上没有冒出文件）。会话判成删除、锁住写盘以后它存不进去（`MarkdownDocument` 的 `contents(forType:)`、`writeContents`
  在锁住时抛错，读代码推的）。真机、iCloud 文稿上未验证。
- 有未保存的改动时不去更新 `UIDocument.fileModificationDate`（磁盘上的时间已经比它新），随后的 `autosave` 和 `save(to:for:)` 照常成功，
  不会因为时间戳陈旧被拒（iOS 27.3 模拟器，`testAutosaveStillSavesAfterTouchWhileDirty`；真机上的 iCloud 文稿未验证）。
- Apple ImageIO 的 `CGImageDestination` 在写入 PNG 与 TIFF 时均会静默丢弃 `HDRGainMap` / `ISOGainMap` 辅助图（即便手动调用 `CGImageDestinationAddAuxiliaryDataInfo` 也无效，仅 HEIC / JPEG / AVIF 保留；2026-12-14 实测；2026-12-15 iOS 27.3 模拟器复测 `HDRGainMap` 仍被 PNG 与 TIFF 丢弃，`ISOGainMap` 因未合成有效源图、未在 27.3 复测）。需要完整保留 HDR GainMap 或人像深度时只能保留原图或存 HEIF；PNG 遇 EXIF Orientation 2–8 须手动按原位深/色域无损重绘转正并将 `tiff:Orientation` 置为 1（`ClipboardModule.makeOrientedImage`）。
- 模拟器里测不出安全作用域配没配上，也别照文档假设「App 自己目录里的地址开始不了访问」：iOS 27.3 模拟器上，App 临时目录下的文件夹
  直接调 `startAccessingSecurityScopedResource()` 返回 true，做成书签再解析回来以后调也返回 true（真机上未验证）。开始、结束的次数从外面数不出来，
  要核对配对就把这几个调用换成记账的（`SecurityScopeSystem`，测试里的 `FolderAccessLedger`）。
  同一个文件夹先后做的书签逐字节一样，不能靠比较数据判断「存下来的是不是新做的那一份」；文件夹删掉以后书签解析报错。
- Darwin 上 `URL.resolvingSymlinksInPath()` 仅对磁盘上**已存在**的路径剥除 `/private` 前缀，对不存在的路径（例如仅有 `.foo.md.icloud` 占位符时的逻辑路径 `foo.md`）会保留 `/private/var/...`，与 `NSMetadataQuery` 上报的 `/var/...` 键不匹配；比较或索引路径前须统一剥除 `/private` 前缀（`ICloudWorkspaceRules.normalizeFilePath`；iOS 27.3 模拟器仍复现）。
- 用「打开文件夹…」挂「我的iPhone」里别的 App 的文件夹（例如 DJI Mimo），文件列表里这一项叫「Documents」，不是「文件」App 里显示的 App 名
  （作者 2026-12-16 iPhone 真机上看到）。选到的是那个 App 数据容器里的 `Documents` 目录，形如 `/private/var/mobile/Containers/Data/Application/<UUID>/Documents/`。
  App 在 Info.plist 里打开 `UIFileSharingEnabled`（再加 `LSSupportsOpeningDocumentsInPlace`）以后，「文件」App 把它的 `Documents` 列在「我的iPhone」下面，
  App 名和图标是「文件」App（系统的本机文件提供器）按 App 配上去的，磁盘上的目录就叫 `Documents`；斟酌自己的 `Documents` 在「文件」里也显示成「我的iPhone › 斟酌」。
  第三方 App 拿不到这个 App 名，没有公开接口：`nameKey`、`localizedNameKey` 给的是目录名，上一级容器的名字是 UUID；`FileManager.displayName(atPath:)`、
  `componentsToDisplay(forPath:)` 不换 UUID，`getFileProviderServicesForItem(at:)` 也给不出名字。本机 iOS 27.3 SDK 头文件里跟名字有关的资源键只有这两个、
  只管 iCloud 容器的 `ubiquitousItemContainerDisplayNameKey` 和卷名，文档选择器的回调只交回 URL。
  来源：Apple 开发者论坛 797469（2025 年 8 至 9 月，楼主在 iPhone 真机上实测了上面的路径和名字，iOS 版本没写；DTS 2025 年答复：这类信息不附在文件上，
  接口没有为此接好，返回 App 名还有隐私方面的顾虑，请报缺陷，楼主报了 FB19995901）、700624（DTS 2022 年：不确定有好办法）、
  722881（DTS 2023 年：「我的iPhone」是各个开了文件共享的 App 的 `Documents` 拼起来显示的）；本机 iOS 27.3 SDK 头文件。
  对斟酌：外部文件夹的名字（`MarkdownCore.ExternalFolderNaming`，原来在 `ExternalFolderMounts.friendlyFolderName`）先取 `localizedName`、再退回 `lastPathComponent`，
  得到的就是「Documents」，改它拿不到 App 名。
  挂两个这样的文件夹，列表里是「Documents」和「Documents 2」（读代码看到的），只能展开看内容猜是哪个 App；外部文件夹的根现在也改不了名
  （`FolderContextMenuItems.canRename` 只给 App 自己管的根）。要让列表里出现 App 名只能换设计（比如让用户自己起名），作者 2026-12-17 早上定照现状：仍显示「Documents」，不做改名，挂上时也不问名字
  （`docs/decisions/007-workspace/open-and-workspaces.md`「外部文件夹」）。iOS 27 真机上选到的确切路径和各个名字键的值没有亲眼看到，**未验证**；
  核对步骤在交接目录 `验收.md`「外部文件夹」。
- 用「打开文件夹…」挂整个「我的iPhone」（选「我的iPhone」本身），「文件」App 在它下面列的各个 App 的文件夹，斟酌里一个都不显示
  （作者 2026-12-16 iPhone 真机上看到）。「我的iPhone」不是磁盘上的一个目录，是「文件」App 把两样东西拼成的一节：一是系统本机文件提供器自己的存储目录，
  形如 `/private/var/mobile/Containers/Shared/AppGroup/<UUID>/File Provider Storage/`（共享容器 `group.com.apple.FileProvider.LocalStorage`，第三方 App 加入不了），
  放用户直接存在「我的iPhone」里的文件夹和文稿，外加一个隐藏的废纸篓目录 `.Trash`；二是每个开了文件共享的 App 的 `Documents`，以 App 名显示（上一条）。
  选「我的iPhone」本身，App 拿到的只是前一个目录，安全作用域也只管它；各个 App 的文件夹在磁盘上不在它下面。第三方 App 没有公开接口把它们列出来：
  `FileManager`、`URL` 只看磁盘；`NSFileProviderManager` 的域和条目接口只对调用方自己的提供器有效；`UIDocumentBrowserViewController` 显示得出同样的一节，
  但只是系统界面，不把列表交给 App。
  来源：Apple 开发者论坛 722881（DTS 2023 年 1 月的采纳答案：「我的iPhone」不是磁盘上的真实位置，是各个 App 的 `Documents` 拼起来显示的）、
  797476（DTS 2025 年 9 月：选它时 App 只拿到根目录，只看得到直接建在里面的东西，系统应该处理得更好，请报缺陷，楼主报了 FB19995978；楼主读到的只有废纸篓目录）、
  700624（2022 年，给出同样的路径和共享容器）；Stack Overflow 62873254（2020 年，同样的路径，`FileManager.displayName` 也只给「File Provider Storage」）；
  本机 iOS 27.3 SDK 头文件；本机 iOS 27.3 模拟器的数据目录（只读看过，没有启动模拟器：这个共享容器下的 `File Provider Storage` 是空的，
  开了文件共享的 App 的 `Documents` 在 `data/Containers/Data/Application/<UUID>/Documents`，不在它下面）。
  对斟酌：`WorkspaceStore+Scanning.swift` 的 `scanDirectory` 按目录一层层读，只读得到这个目录里真有的东西，点开头的跳过（所以 `.Trash` 不显示）；
  不是斟酌滤掉的，论坛楼主没有过滤也只读到废纸篓目录。补不出各个 App 的文件夹，只能照样挂上；
  作者 2026-12-17 早上定照样挂、不加一次性的说明。
  这一行的名字：作者 2026-12-17 早上定叫「我的iPhone」（iPad 上叫「我的iPad」，和「文件」一致，也和文件面板这一节的标题同名），
  按目录名「File Provider Storage」认（`MarkdownCore.ExternalFolderNaming`）。原来叫「本地文件」：名字在挂上时取一次、存进挂载表，又是逻辑路径
  `Device:<名字>/…` 的第一段，标签页、收藏、最近打开都记着它，所以这以前挂上的照旧叫「本地文件」，退出 App 再打开、重新扫描都不改；
  移除以后重新打开（移除时收藏、最近打开里指着它的一起清掉，读代码看到的），或者对着它再用「打开文件夹…」选一次「我的iPhone」
  （名字照现在的取法换掉，标签页、收藏跟着改），才叫「我的iPhone」。作者真机上原来那一行叫什么作者没说过，按代码是「本地文件」（推断，**未验证**）。
  这个目录名也不是「我的iPhone」独有的，SDK 头文件写着老式文件提供器（`NSFileProviderExtension`）的存储根也叫这个，按目录名分不出来，
  挂那种提供器的根也会叫「我的iPhone」（读代码推的，没有试过，**未验证**）。
  这一行是空的还可能是另外两种情况：一是 ADR-007「已知问题」记的系统缺陷（论坛 807611，FB21290658；DTS 2026 年 1 月说看来是系统缺陷、原因不明，
  之后修没修没查到）：存下来的「我的iPad」书签过一阵还解析得回来、不报过期，但开始访问返回 false，读出来是空的，重新选一次就好；
  二是 DTS 在论坛 797469 提到的首次列目录偶尔为空（r.150542999），目录为空时可以重试一次，而斟酌读出空目录就当空，只在读失败时协调着再读一次。
  iOS 27 真机上选「我的iPhone」拿到的是不是还是这个目录（给出路径的资料是 2020、2022 年的），作者看到的「不显示」里有没有掺着 FB21290658，
  都**未验证**；核对步骤在交接目录 `验收.md`「外部文件夹」。

## 布局与尺寸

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

## 标签页与总览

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

## sheet 与常驻文件面板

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

## 导航栏、列表、菜单与玻璃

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
  因部署目标仍为 27.2 且共享前需先落盘并钉住窄屏常驻面板，文件面板与地址栏的共享继续用普通 `Button` 调 `WindowModel.shareFileTreeItem(_:)`（先落盘再由 `ShareSheetPresenter` 呈现 `UIActivityViewController`，并算进 `hasAnyModalPresented`）。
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
- `List` 的 `.swipeActions` 里，点了以后还要弹确认框、不一定真删的按钮，不能给 `role: .destructive`。带这个角色时，SwiftUI 认定按钮的动作会当场删掉这一行的数据：它在调用动作**之前**先对底下的 `UICollectionView` 做一次删行的批量更新（调用栈里是 `UISwipeOccurrence` → `UIContextualAction` 的处理闭包 → `UICollectionViewListCoordinatorBase.destructiveAction(collectionView:indexPath:useOnDelete:)` → `performBatchUpdates`）。数据没变，集合视图就比 SwiftUI 的数据少一行：确认框开着的时候，同一节末尾的那一行不见了；确认后真的删掉这一行，就抛 `NSInternalInconsistencyException`，崩在 `-[UICollectionView _Bug_Detected_In_Client_Of_UICollectionView_Invalid_Number_Of_Items_In_Section:]`（「更新前 6 行、更新后 6 行、删 1 行」）。在 iPad 边栏的文件列表上查实（iOS 27.3 模拟器，`testRenameRightAfterCreateKeepsLatestText`）：带角色的构建 5 轮全崩，给 `performBatchUpdates` 挂日志探针能看到动作之前那次删行；去掉角色后 5 轮全过，那次删行也没有了。崩不崩还看时序：同一份带角色的代码配早先那版用例，约 15 轮只崩 1 次，有几轮确认框弹出时行数又对上了，怎么对上的没查明。iPhone 上没崩过，没单独查；真机未验证。要红色就用 `.tint(.red)`（`FileTreeView.swift` 里的 `ConfirmedDeleteSwipeButton`）。长按菜单里的 `.destructive` 只管颜色，不受影响。

## Swift 与系统接口

- Xcode 27.3在通用模拟器构建界面测试包时也运行App Intents元数据提取。若只在`MDMdEUITests`看到`Metadata extraction skipped, no AppIntents.framework dependency found`，核对该测试目标的系统框架依赖（`project.yml`）。正式App无需为此加依赖。

- Swift 调不了 C 的可变参数函数，比如 libgit2 的 `git_libgit2_opts`：要在 C 里包一层不带可变参数的函数。
- 系统框架的行为看不懂时，在自己的代码里下断点看调用栈里的方法名，或者对框架方法下符号断点。
- SwiftUI 的 `.onChange` 在这一轮 `body` 算完、`UIViewRepresentable.updateUIView` 已经拿到新属性之后才跑：在 `onChange` 里改的
  `@State` 要到下一轮才进得了 `updateUIView`。同一个标签页换文稿那一帧，预览拿到的是「新文稿 + 上一篇的行号」，已经加载好的页面当场就按它排了。
  要么按模型直接算出来，要么传闭包、用到时再取（`GFMPreviewWebView.initialLine`）。
- `NSUbiquitousKeyValueStore` 的 `InitialSyncChange` 按文档是「首次从 iCloud 下载之前的本地写入被丢弃了」才发的，每个账号在一台设备上只来一次。
  不要把「没收到它」等同于「云端状态未知」一直等下去：云端为空、本机又没写过任何键时可能根本不发（**未在真机验证**），关掉再打开同步时也不会再来。
  本机缓存里已有任何已知的键，或者这个账号以前确认过，都算确认；确认不了要有超时和出路（`CloudPreferencesSync`）。
- `NSUbiquitousKeyValueStore` 换了 Apple 账号（`AccountChange`）以后，缓存里已经是另一个账号的数据：处理函数里必须立刻返回，
  不能接着往下读键或写键。iCloud 云盘的身份变化（`NSUbiquityIdentityDidChange`）和 KVS 的 `AccountChange` 先后不定，
  App 也可能是在没运行时换的号：不能靠信号先后，也不能靠「清掉基线就安全」（R1 这样做，清了基线以后的那次合并按并集，
  把旧账号的收藏写进了新账号）。R1b 的做法是每次合并前核对账号标识和 KVS 里的云端标记，条目记所属账号，启动时先认账号再合并。
- `NSUbiquitousKeyValueStore` 读不到某个键，可能是缓存还没加载、同步失败，也可能是写入超额被拒，不一定是别的设备删了。
  三方合并里「基线有、云端没有」就是删除，所以基线只记写完读回一致的键；读不到云端标记时不合并（R1b）。
  超额按头文件说是 `set` 时就不加入存储（**未在真机验证**），服务器那头拒了以后本机缓存还留不留那个键也没验证。
- `NSUbiquitousKeyValueStore` 用 `removeObject(forKey:)` 删掉的键，离线过的设备回来能不能收到：头文件只说值变了会通知、
  带上变了的键，没写删除（**未在真机验证**，收藏取消收藏靠它）。不可靠就改成删除标记：值里写 `removed`，过一段时间再清。
- App目标打开Approachable Concurrency且默认隔离为`MainActor`时，`Task.detached { @MainActor in ... }`捕获`@Sendable`完成回调可能触发Swift 6隔离检查器内部错误（`pattern that the region-based isolation checker does not understand how to check`）。把主线程逻辑拆成`@MainActor`静态辅助方法供纯`Task.detached`调用即可（`MarkdownDocument.autosave`）。
- 测试目标没开 Approachable Concurrency（`project.yml` 只给它设了 Swift 6）：在测试里写 `await session.document.revert(toContentsOf:)` 报
  `sending value of non-Sendable type 'MarkdownDocument' risks causing data races`，同一句在 App 目标里能编译。
  测试里用带完成回调的那个重载，外面包一层 `withCheckedContinuation`（`testDeletedDocumentIgnoresUTF8ConversionAndLaterDiskReloads`）。
- `CharacterSet.controlCharacters` 不只是控制符：Foundation 把 Unicode 一般类别 Cc（控制符）和 Cf（格式字符）都算在里面。
  拿它过滤文件名，会把组合表情用的零宽连接符 U+200D（👨‍💻、🏳️‍🌈）、波斯文和印地文用的 U+200C、软连字符 U+00AD 一起拦掉或剥掉。
  只想拦控制符就按标量看 `properties.generalCategory == .control`，换行另外用 `CharacterSet.newlines`
  （`MarkdownCore.FileNameCollisionRules.isDisallowedControlScalar`）。测这类规则时把字符放在名字中间：放在首尾会先被去空白那一步裁掉；
  比较结果按标量逐个比：Swift 的字符串相等按规范等价算，文件系统还回来的名字换了规范化形式也看不出来。
