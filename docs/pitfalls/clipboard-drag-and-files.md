# 已知的坑 · 剪贴板、拖放与文件

[返回目录](../pitfalls.md)

- 组合重音和预组合字符在 Swift 中可能相等。磁盘判定用字节、更新编辑器却用字符串相等，会让关闭时写回旧字节。
  `testReviewUnicodeDisk` 同时检查编辑器、脏状态和关稿后的磁盘字节。
- `UIDocument`获取写协调前，文件呈现者仍可能改写原件。用`testPresenterChangingDiskDuringCoordinationBlocksSave`在让出写权限时改写，用`testCoordinatedSaveRejectsChangedBytesWithSameTimestamp`在取快照时保留原时间戳改写。保存前单看修改时间会漏掉这两种情况。
- 系统自动保存也会在另存等待期间进来，须接回会话队列（`testSystemAutosaveWaitsForCopyAndUsesLatestText`）。`UIDocument.close`也会请求自动保存，不能让它等排在关闭后面的保存。
  关闭途中来了新输入，自动保存拒绝它，`close`随之返回失败，这不是磁盘错误（`testFailedCloseWithLateInputReopensOriginalWithoutSaveError`）。
  主动中止一次写入（指纹不符或取消）后，状态通知可能晚一拍带上`.savingError`（`testLateSavingErrorNotificationAfterSuppressedWriteIsIgnored`）。
- 外部只改换行符或增删UTF-8 BOM时，归一化后的正文不变、原始字节变了。读盘比对按正文判为没变，写入核对和重启恢复（`SessionBackup.recovery`）按原始字节判为变了。
  判为没变时要把基线指纹换成磁盘当前的字节，否则下次保存撞上协调区的指纹核对，进假冲突（`testUnchangedCRLFOrBOMDoesNotCauseFalseConflictOnNextSave`、`testCoordinatedSaveAfterExternalCRLFChangeSucceedsWithoutFalseConflict`）。
  重启恢复也按原始字节比，备份里记的原件指纹要一起换（`testUnchangedCRLFRefreshesBackupFingerprintForRestart`）。
- `Task {}`会继承任务局部值。取快照时同步回调另起的共享任务，若继承队列占用标记，会被误当成队列在等自己。只在取快照的同步回调里清掉标记。用`testIndependentRequestFromSnapshotCallback`、`testTransferWaitsForEditsMadeDuringEarlierSave`和`testNestedSessionOperation`一起核对。
- 关稿发现冲突时可以同步返回，`Task.yield()`不保证能看到正在关闭的状态。验证关闭云盘期间再开开关时，先挂住同篇另存的目标目录，等关稿占用路径再拨开关（`SharedAppStoreCloudStateTests.enableDuringDisable`）。
- 测试慢速另存时，将原件放在存副本的目录之外。协调写整个目录时，里面打开的原件也会暂停编辑；只想占着文件夹不放，协调写的选项留空（`holdCopyDirectory(_:options:)`）。
  `testReviewEditsWhileSavingCopyOnClose` 在解除阻塞前先确认第二行真的进入会话。
- 批量关闭中，前面存好的文稿还能收到输入。关页前按整批核对，见 `testReleaseRevisitsEditsToAlreadySavedDocument`。最后一个窗口被系统注销后，只保留池内 ID 不够，
  备份写不进去还要给用户一个能打开的页面。正在关闭的空起始页也不能复用。
- 编辑器正文可能比变化通知早到。拆掉最后一个编辑器前要取当前文本，即使没有备份目录也要保留在会话里（`testReleasingLastEditorKeepsTextBeforeNotification`）。
  模拟器上直接改文本存储后立刻换号，备份完成时编辑版本已变。换号确认备份前要同时比版本和全文，必要时补写（`testAccountChangeAfterSaveCopyBacksUpOnlyRetypedDocument`）。
- 等实际显示的窗口接收备份。原文件不在时，历史页会先换成起始页，需要按原标签页ID绑回只读稿。用`testRestoreWaitsForPresentedWindow`检查未显示的窗口不能消费恢复清单。
- iCloud 发出连接通知后，主线程的工作区状态可能还是上一次的。收藏存规范路径、三方合并，不看文件索引，
  所以不用再等连接落定；显示路径（大小写照这台设备上的文件）由条目现算。
  `testChangesAfterReconnectNotificationWaitForConfirmation` 在通知后立即取消收藏，验证只删这一条、其他设备的新增条目仍在。
- 拷贝、共享先存盘，系统的保存失败回调可能先到。它进横幅，操作没做成另弹提示框，互不顶替，提示框上的「打开文稿」认原会话。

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
  （只看类型，不弹粘贴提示；`EditorTextView.acceptsFilePaste`；iOS 27.3 模拟器复测仍复现）。
- `UITextPasteItem.setResult` 以后，UIKit 要到下一轮主队列才调 `performPasteOf` 插入，编辑器不在窗口上也照样调。给的范围是那一刻的选区，不是粘贴时的：
  图片存得慢，这时选中的字会被换掉。返回以后它把光标放到返回范围的末尾，选中的字变成没选中（iOS 27.3 模拟器）。粘贴代理分不出内容是粘贴的还是拖进来的，
  `transform` 在 `paste(_:)` 里面同步调，靠这一点认（`EditorTextView.isPerformingPaste`）。字真插进去时 `paste(_:)` 早就返回了，那时再问已经是假，
  要知道「这次改字是粘贴的」，由插入的那一处自己说（`EditorViewController.didEditForUser`）。拖放的先后在模拟器里没触发出来，**未验证**。
- 用输入法组字的时候 `UITextView.replace` 会打断它，没组完的拼音留在正文里（iOS 27.3 模拟器）。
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
- **不要自己调 `UIDocument.revert(toContentsOf:)`。** 别的程序协调着写完文件，`UIDocument` 会自己重读；回到前台时，磁盘的修改时间和它记的
  `fileModificationDate` 不一样，也会自己重读。同一篇同时有两次打开或重读，就抛 `NSInternalInconsistencyException`
  （「attempt to open or a revert document that already has an open or revert operation in flight」），Swift 里接不住，进程退出
  （TestFlight 构建 50～52，iOS 27.4；iOS 27.3 模拟器复现，`testReloadWhileSystemRereadIsInFlight`）。要最新的内容就自己协调着读。
  它自己重读走的是`revert(toContentsOf:completionHandler:)`，再到`open(completionHandler:)`，都是公开的，子类覆盖了就知道有没有正在读（iOS 27.3 模拟器）；
  非要重新打开的，等那一次读完（`MarkdownDocument.openOriginal`）。
- `open()`读完内容以后，结果要再过几毫秒到半秒才回来，这一段里文稿已经开着，收得到通知，也会自己重读。打开时记的`fileModificationDate`
  是读到的那一版的，读完以后别处再存不会跟着变，和`contentModificationDateKey`逐位相等（iOS 27.3 模拟器）；要知道读完以后改没改过，拿它和磁盘比。
- `UIDocument` 自己重读时（iOS 27.3 反汇编，有测试名的另在模拟器上试过）：
  - 不看有没有没存的字。`load(fromContents:)` 之后先清掉改动标记，再放开编辑。编辑器里还有没存的字，要在 `enableEditing()` 里补标，
    不然系统的自动保存当成没有改动，不写盘却报成功（`testSystemRereadKeepsUnsavedTextMarkedForAutosave`）。
  - 写 `fileModificationDate` 只能免掉回前台那一次，挡不住别的程序写完以后的那一次；保存也不看它。
  - 已经开着又叫`open()`，会再读一遍，等于自己叫它重读，同样会撞上。再打开以前先看`documentState`是不是`.closed`。
  - 重读失败会把文稿变成已关闭，也不放开编辑。对已关闭的文稿再调 `close`，完成回调不会来，关之前先看 `documentState`。
- `UIDocument` 的 `.inConflict` 就是「有没有未解决的冲突版本」这次查询的结果，在后台晚一拍更新：冲突版本刚清完时它可能还是真的
  （iOS 27.3 反汇编，真的 iCloud 冲突上未验证）。要判断就直接查 `NSFileVersion.unresolvedConflictVersionsOfItem(at:)`。
- 拿 `NSFileVersion.currentVersionOfItem(at:)` 当成要选用的版本去 `replaceItem(at:options:)`，抛 Objective-C 异常
  （`NSGenericException`，「You can't use it with current versions」），Swift 里接不住，进程直接退出（iOS 27.3 模拟器）。
  模拟器上本地文件也拿不到真的冲突版本：测「选用某个版本」时把版本内容放在普通文件里，换进原件的动作由调用方传
  （`DocumentSession.resolveConflict(choosingVersionAt:replaceItem:)`）。
- `UIDocument` 呈现着的文件，不要在主线程上同步做协调写入或移动（`NSFileCoordinator.coordinate(writingItemAt:…)`）：
  `UIDocument` 让出文件时要回主线程，两边互相等，永远卡住（iOS 27.3 模拟器，单元测试里模拟「文件」App 改名时踩到）。放到后台线程做。
- 在 `@concurrent` 函数或 `Task.detached` 里同步协调，等的时候一直占着协作线程，线程数和处理器核数差不多。文件被占着不放时，几十个这样的操作
  会让全部后台任务停下（iOS 27.3 模拟器上，`testManyStuckOperationsDoNotStopTheRest` 换回同步写法以后连测试自己都不再往下走）。用 `FileCoordination`（ADR-007「文件协调」）。
- 空间满了，`Data.write(to:options: .withoutOverwriting)` 会留下一个空的正式文件，`copyItem` 拷文件夹会留下已经拷过去的那几个。
  单个文件的 `copyItem`、跨磁盘的 `moveItem` 和 `.atomic` 写入会自己清干净（macOS 27.4 上用小磁盘映像试的；前两种在 iOS 27.3 模拟器上用 `RLIMIT_FSIZE` 也试出来了）。
  往用户的文件夹里放东西用 `MarkdownCore.UnfinishedItem`。
- 书签先按地址解析，地址上没有东西了才去找改了名、挪了位置的原件（iOS 27.3 模拟器）。挂着的文件夹在外面改了名、旧地址上又有了同名的新文件夹，
  原来的书签解析出来的是新来的那个，认不出是换了一个，要认只能比打开时记下的文件标识。新来的那个以后删掉了，同一份书签又会找回原先改了名的那个。
- `super.presentedItemDidMove(to:)` 返回时 `fileURL` 已换成新地址。不跟随外部移动，必须在 `super.presentedItemDidMove(to:)` 之前同步永久锁写（仅大小写/NFC与已确认云端工作区的对应占位符除外），随后经100ms核对断开。
- iOS 27.3模拟器上，应用内改名后马上打开、再经另一协调器移动，两个操作共用中间地址。按近期操作地址放行回调会把输入存到外部终点，内容指纹一样也挡不住。用`testR6AuditRegistryGraceMustNotLetOldDraftWriteAtExternalDestination`读回终点核对。冲突副本和版本替换另有写入入口，不能只靠`UIDocument.writeContents`。
- 删除确认期间换入同名稿，扫描前后的路径集合会完全一样（`testR6AuditPermanentConfirmationCannotDeleteNewOccupant`）。核对原件身份时还要考虑本会话关稿保存换了文件标识，见`testDeleteAllowsSaveByTheSameSessionOnClose`。
- 100ms 外部移动核对期内，`onWillUnbindPath` 已解绑旧路径槽位但重扫可能尚未结束，`isDetached` 仍为 `false`。若 `WindowModel.documentSession` 只检查 `isDetached`，SwiftUI 下一帧重画会漏进 `sessions.obtain`、新建幽灵会话并覆盖 `sessionIDByTab`（iOS 27.3 模拟器，`PreviewTabTests.testExternalRenameAndMoveKeepPreviewReadingPosition` 复现）。须同时保护 `isPendingExternalMoveDetach`、`isCheckingExternalRemoval` 与 `backing.isWriteLockedPermanently`（`ExternalDocumentMoveTests.testQueryingTabSessionDuringPendingExternalMoveKeepsOriginalSession`）。
- 暂停写盘期间不能把改动交给 `updateChangeCount`，也不能丢。写盘锁着时 `noteUserEdit` 什么都不记，解开的那一刻由会话按正文比对补记一次（`resumeAfterVerification`、冲突处理、解冻各自补）。不要另设「欠着一笔」的标记：核对途中进了冲突，标记没人清，「保留我的版本」写成了也走不出冲突（`testKeepingLocalAfterTypingDuringAPauseLeavesTheConflict`）。也不要靠把编辑器设成只读来省这笔账：目录访问不到时会一直只读且没有提示（`testTypingDuringRemovalCheckIsSavedOnceOriginalReturns`）。
- 会话只处理呈现者最新一条通知。只改写法的移动被紧接着的删除盖过时，`originalURL` 还是旧写法、`fileURL` 已是新写法，核对要先按 `fileURL` 补上写法，否则一直停在核对中（`testCaseRenameHiddenByLaterDeletionDoesNotLeaveSessionPaused`，内存文件系统复现，真机未验证）。
- Swift 的 `Set<String>` 按规范等价（NFC 与 NFD 视为相等）比较元素，做索引差分（`FileChangeCoalescer.diff`）时直接用 `Set.subtracting` 会漏掉仅 NFC/NFD 写法变化。差分须按 UTF-8 字节集合判断。
- iOS 27.3 模拟器上，`Data.write(to:options:.atomic)` 与 `FileManager.replaceItemAt` 不会让经 100ms 核对的会话误判为「已移走」；原子重载后系统会短暂置 `.editingDisabled`，测试里紧接着调 `applyExternalBatchReplacement` 前须先等 `session.canEdit` 并核对正文已进入会话（`ExternalDocumentMoveTests.testAtomicWriteAndReplaceItemAtDoNotDetach`）。真机、第三方 App 原子写与真实 iCloud 下未验证。
- `detach` 当场退出路径索引。此后按路径查不到会话，无法据此断言已关稿。用 `session(id:)` 核对存活和释放，
  再从原标签页核对输入和本地副本正文。尚有未留下的改动时，清理缓存不能代替用户放弃（`testPruningCannotDiscardAnUnclaimedDetachedDraft`）。
- 文件操作先关稿时标签页不变，开着这篇的各页都还记着已关掉的会话 ID。只改正在显示的那一页不够：后台页的 `existingSession(for:)` 一直是 nil，
  判断别处是否还开着、修剪缓存和总览缩略图都会漏掉它。重开会话时把同一路径上记着已关会话的页一起改认（`testDuplicatingAnOpenDocumentRebindsItsOtherTabs`）。
- `UIDocument` 把呈现着的文件让给别的写入方（协调移动、改名）以后，要过一会儿才收回来（iOS 27.3 模拟器上约 0.5 秒，这期间
  `documentState` 带着 `.editingDisabled`）。收回来时文件不在它的地址上（这期间被不协调地直接删掉了），它当成被写入方删掉，
  自己把内容存一份回去（系统日志「document deleted by writer, so initiating save」），文件又冒出来，没有未存的改动也一样。
  补写用例时踩到：改名以后马上直接删掉文件，删早了就这样，测试里要等 `.editingDisabled` 放开再删。
  会话判成删除、锁住写盘以后它存不进去（`MarkdownDocument` 的 `contents(forType:)`、`writeContents`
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
  核对步骤在斟酌的iCloud文件夹里的`MDMdE 未来文档/真机清单.md`「外部文件夹」。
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
  对斟酌：`WorkspaceStore+Scanning.swift` 的 `scanLevel` 按目录一层层读，只读得到这个目录里真有的东西，点开头的跳过（所以 `.Trash` 不显示）；
  不是斟酌滤掉的，论坛楼主没有过滤也只读到废纸篓目录。补不出各个 App 的文件夹，只能照样挂上；
  作者 2026-12-17 早上定照样挂、不加一次性的说明。
  这一行的名字：作者 2026-12-17 早上定叫「我的iPhone」（iPad 上叫「我的iPad」，和「文件」一致，也和文件面板这一节的标题同名），
  按目录名「File Provider Storage」认（`MarkdownCore.ExternalFolderNaming`）。原来叫「本地文件」：名字只在挂上、重新选的那一下取，存在挂载表里，
  所以这以前挂上的照旧叫「本地文件」，退出 App 再打开、重新扫描都不改；
  移除以后重新打开（移除时收藏、最近打开里指着它的一起清掉，读代码看到的），或者对着它再用「打开文件夹…」选一次「我的iPhone」
  （只换列表里的名字，标签页、收藏认的是编号，不用动），才叫「我的iPhone」。作者真机上原来那一行叫什么作者没说过，按代码是「本地文件」（推断，**未验证**）。
  这个目录名也不是「我的iPhone」独有的，SDK 头文件写着老式文件提供器（`NSFileProviderExtension`）的存储根也叫这个，按目录名分不出来，
  挂那种提供器的根也会叫「我的iPhone」（读代码推的，没有试过，**未验证**）。
  这一行是空的还可能是另外两种情况：一是[已知问题](../known-issues.md#系统限制)记的系统缺陷（论坛 807611，FB21290658；DTS 2026 年 1 月说看来是系统缺陷、原因不明，
  之后修没修没查到）：存下来的「我的iPad」书签过一阵还解析得回来、不报过期，但开始访问返回 false，读出来是空的，重新选一次就好；
  二是 DTS 在论坛 797469 提到的首次列目录偶尔为空（r.150542999），目录为空时可以重试一次，而斟酌读出空目录就当空，只在读失败时协调着再读一次。
  iOS 27 真机上选「我的iPhone」拿到的是不是还是这个目录（给出路径的资料是 2020、2022 年的），作者看到的「不显示」里有没有掺着 FB21290658，
  都**未验证**；核对步骤在斟酌的iCloud文件夹里的`MDMdE 未来文档/真机清单.md`「外部文件夹」。
- 模拟器会和Mac同步剪贴板，两台同时跑贴图用例会互相顶掉内容，随机哪一条报「等待异步粘贴完成超时」（iOS 27.3模拟器）。
  链接补全粘贴文字、文件列表拷贝地址也会写同一个剪贴板。按[测试分组](../testing.md#模型测试)串行跑。
