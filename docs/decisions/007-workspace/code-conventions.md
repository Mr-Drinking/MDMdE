# ADR-007 · 代码约定

[返回ADR-007](README.md)

这些是写法上的规矩，防的是「几份记录要手工保持一致、漏改一处编译器不提醒」。每个类型开头的注释里有更细的说明，以代码为准。

## WorkspaceStore

- 拆成核心文件加若干扩展文件（清单在`WorkspaceStore.swift`开头）。存储属性和所有会改状态的操作都在核心文件里，写入一律私有；扩展文件只读（`private(set)`）或看不到。
- 扩展文件要改状态，调核心文件里起了名字的方法（如`managedRootFolderDidRename`、`managedRootFolderWasDeleted`）。不要为了让扩展文件能改而放开属性的写入；不可变的、只读的、不碰状态的函数可以放开。
- 存进偏好的键留在用它的代码旁边，保持私有。附件设置的键只在`assetSettingsKey(origin:folderName:id:)`里拼。
- 工作区列表和文件索引只在扫描完、移除外部文件夹时由核心文件换上，规则见[文件索引与外部文件夹的挂载](index-and-mounts.md)。
- `SharedAppStore`不再拆（作者定）：iCloud云盘和偏好同步的函数几乎都改状态，搬到扩展文件就得放开成`internal`。

## 文件协调

- 在后台协调着读写磁盘，一律用`MarkdownCore.FileCoordination.coordinate`，不直接调`NSFileCoordinator`的同步写法：iCloud或第三方提供器不回应时，同步写法一直占着协作线程，几个就占满，整个App的后台任务都停下。它等的时候不占线程，拿到访问以后在专用队列上执行，操作最多执行一次、调用方只收到一次结果，系统的错误原样抛出；返回之前，操作里拿着的东西（访问凭据）已经放掉。几个地址要一次传进去，块里不再协调别的。
- **取消**：还没轮到就取消，马上返回`CancellationError`，磁盘没动；已经在执行的做完，照实返回结果。块不在任务里跑，`Task.checkCancellation()`在里面不起作用，用`grant.checkCancellation()`。取消不是失败，不能接着走失败的后路（比如当成移不进「最近删除」，去问要不要永久删除）。用户取消一整笔文件操作见[进度和取消](file-operations.md#进度和取消)。
- **成批在后台读的带上`lane`**（在哪一份索引里，`IndexPart.readingLane`；外部文件夹按编号，停住的那个移除以后，后来的可能还叫这个名字），每一处各排一条队列，一条最多8个线程。盘停住时读到一半的取消不了、一直占着线程：不分开的话，搜索一次、打开一次「链接与引用」就能把专用队列占满，保存、新建也排不进去。`WorkspaceStore.loadText`读很多篇时都带。
- **不能半途停的标`cancellable: false`**：写副本、冲突写入与清理、附件落盘。会话读盘能取消，但只由会话自己取消，见[外部修改](sessions-and-saving.md#外部修改)。要连着做的几步放进同一次协调，不分几次等：经临时名改名用`grant.moveItem(from:through:to:)`。
- 等待期间条件会变（换号、冻结、目标换了），写之前在块里再核对一次；只用`grant.urls`里的地址。协调着写的函数都要给`isCurrent`，没有默认放行；碰到iCloud的交[许可](#icloud的写入许可)的核对。
- 移动用`grant.moveItem`：`willMoveTo`、移动、`didMoveTo`按这个先后，移动失败不发`didMoveTo`。系统头文件写明`willMoveTo`在iOS上不起作用，照着配对写着没有坏处。
- 只有同步写法、或者可能一直不回的系统调用（`setUbiquitous`、`trashItem`、取iCloud容器地址、扫目录）用`FileCoordination.offPool`挪到另一条专用队列，执行期间取消不了。前两个会改磁盘，用`offPoolUnlessCancelled`：还没开始就取消了便不做；开始以后由系统自己协调，等提供器也算在做。它们外面仍不包协调（见[文件操作](file-operations.md#删除)）。
- **主线程上不协调，也不列目录。** 没打开的文稿取正文用`WorkspaceStore.loadText`，在后台看很多篇用`SharedAppStore.documentTexts(of:)`加`MarkdownCore.DocumentSweep`；打开着的用编辑器里的字，不去协调着读它：那会逼着它先存盘。查重名、取名用`findEntry`、`hasConflictingEntry`、`findUniqueFileName`，移进iCloud以前找`.git`用`rejectGitRepositories`，都在后台；命名框里的建议名照索引算，真正建的时候再判重。`directoryEntryNames`在主线程上调会触发断言。主线程停没停住用`MainThreadTests`量。
- 时序用包里的`FileCoordinationTests`（真协调器、假协调器和随机交错，`MDMDE_COORDINATION_SEED`、`MDMDE_COORDINATION_SEQUENCES`），各个文件操作的接线用`FileCoordinationIntegrationTests`。iCloud和第三方提供器响应慢时的表现真机**未验证**。

## iCloud的写入许可

动iCloud里的文件（写进去、移走、拷出来、删除）都凭`ICloudImportPermit`。它记着签的时候是哪个账号、哪个容器、第几代，`isCurrent`现看。

- **点按的那一刻签，一路传到写盘。** 轮到再签，认的可能已经是另一个账号，旧请求就写进新账号了。所以存储层的入口没带许可直接拒绝，不补签；删除没认下目标的也不删。
  - 窗口层经`WindowModel.run(_:on:touching:)`签。命名框、找不到链接的询问弹出时签，带在请求里。导入的落点（`importDestinationSnapshot`）弹出选择器时定，来源（`importSources`）选好时定，系统交来的开始导入时一起定，许可带在里面。
  - 附件不另签，跟着文稿走：贴的时候记住是哪一份`UIDocument`，存和插都认它。冻结时它永久锁写，重新载入换的是新的一份。
- **只看许可就够，只在三处看。** 冻结、断开、重新连接、关iCloud云盘，都在同一拍里换代次（`iCloudImportFence`），不用再问工作区现在能不能写。以后给`canUseICloudImportGeneration`加条件，变成不能写的那一拍也要换代次。
  - 三处是：入口；写盘，等协调前后各一次，拷贝的改成正式名字以前再一次；扫描完、交回去打开或提问以前，因为扫的时候换了号，同一个路径已经是另一篇。
  - 中间要等的步骤（下载、查重名、扫描）用`WorkspaceStore.whilePermitted`包着：等完不作数了，不管那一步报什么，都报`FileImportIssue.iCloudUnavailable`，不报成取消、文件不存在。改过磁盘的步骤不能包，不然做成的那一项没人知道。
  - 关稿的时候冻结了，报的是位置变了，`WindowModel.run`凭`with:`里的许可换成同一句。被没存的字挡下的、做了一半的、拷好了没打开的不换，自己说得更清楚。
- 用例：从点按到打开、代次守没守住在`ICloudPermitTests`（随机序列`PERMIT`）；等协调时换号，在`ICloudFreezeIntegrationTests.testEveryCloudWriteStopsWhenTheAccountChangesWhileWaiting`，加了写入点就在那张表里加一行。

## iCloud的同步状态

- `MarkdownCore.ICloudItemStatusTable`（值类型）收着扫描给的磁盘状态、实时元数据、正在下载的路径和文件夹的汇总，只经七个修改方法改，每个方法在同一步里重算汇总。`WorkspaceStore`用`private(set) var iCloudItems`持有。
- 又有一种消息会影响同步状态（比如上传的经过），给状态表加方法，末尾调`rebuildFolderSummary()`，并加进`ICloudItemStatusTableTests.testSummaryMatchesFilesAfterAnySequenceOfChanges`的随机操作里。不要在`WorkspaceStore`里另存一份表。
- 并发下载的去重是`InFlightDownloads`（类，留在App里）：同一路径的请求搭在进行中的那一次上，等待的人各自可取消，一个不剩才取消底层任务。`Observer`只对算数的那一次按固定先后发通知（成功或失败，然后结束），接通知的代码不要自己判断是不是被顶掉了。只要文件、不改状态的用`download(path:operation:)`：冻结后的重新载入、预览里的图片和视频。
- 索引里的文件要按需下载，调`WorkspaceStore.ensureDownloaded`，不直接调注入的`downloadUbiquitousItem`：绕过去的下载状态表不知道，徽标不变，两个人也不会共用一次。
- **iCloud冻没冻、接上没有，整个App只有一份**：`WorkspaceStore.iCloudFreeze`（`MarkdownCore.ICloudFreezeMachine`，值类型，只记一个阶段`Phase`）。会话池经`SessionWorkspace.iCloudFreeze`来读（协议里不给默认实现，漏写了编译不过），`SharedAppStore`和界面转读，都不另存。灰着的文件树`frozenICloudTree`也是算出来的：冻结着，就给最近一次列出来的iCloud部分。
  - 信号由`SharedAppStore.applyICloudFreezeSignal`零`await`送进去。返回`shouldFreezeNow`的，当场先锁会话（`SessionPool.freezeICloudSessions`），再撤索引、换代次（`WorkspaceStore.withdrawICloudIndex`）。不能看`isFrozen`：没有页要等重新载入时，锁完旧容器马上就是正常。
  - 解冻只翻这一份（`endICloudFreeze`）。冻结期间凭`lastKnownICloudDocumentsDirectoryURL`继续拦截自家容器文件导入。
  - 状态机、会话的冻结和重新载入在`ICloudFreezeStateTests`、`SessionFreezeTests`里测（随机序列`FREEZE`），App的接线在`ICloudFreezeIntegrationTests`、`ICloudUnsavedChangesTests`。
- **未验证**：`iCloudItems`是一个被观察的属性，实时元数据每报一次，读过它的文件行都会重新求值。真机批量下载时文件面板卡的话先看这里（改法：拆成两个属性，或者让状态表自己是`@Observable`的类）。

## 会话和会话池

- `MarkdownCore/Sessions/`里的`DocumentSessionCore`管正文、编辑版本、保存、重载、冲突副本、冻结、断开和关闭。`SessionPool`管会话身份、路径索引、缓存、文件操作保护，冻结时锁会话、统一重载。两者显式隔离在主线程，包不依赖UIKit。
- App的`DocumentSession`接编辑器、窗口回调、系统冲突版本和安全作用域。`DocumentSessionPool`负责创建会话、读写视口偏好和重试云端下载。`WindowModel`提供本批要关的页和其他页仍引用的会话。会话状态与关闭条件见[会话去留](sessions-and-saving.md#会话去留)。
- `MarkdownDocument`实现`SessionDocument`和`SessionFileEvents`，原件仍由`UIDocument`打开、保存和关闭。`DocumentWriteState`用`Synchronization.Mutex`保护写盘开关、移动序号和已保存快照。移动编号和删除锁在呈现者回调入口生效，锁内不做文件读写。`CoordinatedSessionFiles`实现`SessionFileSystem`，负责协调读取、文件信息与指纹、新建副本和移动。`SessionWorkspace`提供工作区的地址查询和iCloud冻没冻。定时保存、备份延时、预览刷新和副本时间戳用`SessionClock`。
- `SessionBackups`按取快照顺序安排读写，`BackupDirectory`负责应用私有目录，`SharedAppStore+Backups`提供来源、窗口与提示。备份时序和模拟重启用`SessionBackupTests`，系统接线用`BackupRecoveryTests`。
- 时序回归用`SessionTimingTests`，在`MarkdownCoreTests/Support/`用`MemoryDocument`、`MemoryFileSystem`和`ManualSessionClock`控制读写和通知顺序。多设备同步用`FakeDevice`，随机序列共用`SequenceRun`和`SeededGenerator`。协调器、编辑器与系统文稿的配合另在模拟器跑`MDMdEModelTests`。
- 随机序列不能每步都等上一步做完：用`holdCoordination()`把读写挂在协调区外、`advance(by:waiting: false)`推进时钟，在等待中途插入输入、外部修改和故障（`testRandomInterleavedSessionSequences`，打开也不等它做完，打开途中的固定用例在`SessionOpeningTests.swift`；外部文件夹换了地方、两行并成一行时的在途操作用`FolderInterleavingTests`）。`MemoryFileSystem.history(at:)`按先后记着谁写了什么、会话读进了什么，用来检查有没有盖掉没读到的修改。
  收尾要核对编辑器是不是磁盘上这一版的，先用`WatchedSession.waitForChecks()`等会话自己排的检查做完。不靠让出几拍（[坑](../../pitfalls/swift-and-system-apis.md)），也不另外叫它查一次来等：会话漏了没查的，会被那一次补上，测不出来。
- `SessionRetentionTests.swift`覆盖状态转换、缓存、关页和换号。`testRandomRetentionSequences`按原件、副本正文和放弃操作独立检查会话去留，用`MDMDE_RETENTION_SEED`重放。
- 每个会话持有`SessionOperationQueue`。队列按顺序唤醒原任务，可取消操作在等待期间响应`Task.cancel()`立即退队；同批保存只共享未取消的失败结果，成功时不跳过后续等待者的状态复核；用任务局部值识别并拒绝等待自身的调用。关稿或冲突处理中的保存直接用队列内的方法。队列内实际写盘状态与等待提示计数分开记录，不相互干扰。输入、窗口和外部文件变化不受队列约束，保留版本、页面、引用和文件身份检查（`SessionGuardTests.swift`）。
- `SessionQueueTests.swift`覆盖排队、等待与执行期取消、嵌套等待、冲突共存、CRLF/BOM指纹同步（含备份）、父目录共享忙态、全局巡检不等卡住的文稿和跨文稿独立性。`testRandomQueuedSessionSequences`含冲突处理与状态残留核对，检查同篇进入写入的峰值和实际落盘版本，用`MDMDE_QUEUE_SEED`重放。

## 会话按窗口的状态

- `DocumentSession`替每个窗口记的东西在一张表`windows: [UUID: WindowState]`里，一个窗口一份；窗口关了`releaseEditorController(for:)`整份丢掉。新加按窗口记的东西，加成`WindowState`的属性，不另开按`windowID`索引的集合。
- 「最近用过的窗口」看`WindowState.editorAccessStamp`（每取一次编辑器加一），最大的那个就是。
- Swift对类的属性做独占访问检查：一句话正在改`windows`时，不在这句话里调编辑器的方法或任何回调（它们会回来读写同一张表），先取到局部变量再调。整张表清空时先换成空表，旧表出了函数再销毁。会不会真的触发运行时错误没有实测，是按语言规则预防。

## 预览前端

- 正式工程直接打包`Web/Preview/dist/`。前端按白名单生成`index.html`、`preview.js`、`preview.css`、`links.js`（断链检查用，网页不加载）、`third-party-notices.json`和`vendor/`。演示页和供人阅读的声明放在包外。声明的生成与核对见[ADR-009](../009-license/notices.md)。
- 仓库顶层的`samples/`单独打包给Debug和DeviceBench，正式工程只在Release移除它。测试服务器和DeviceBench把`/samples/`映射到各自的样例目录，文稿里的相对路径随文稿解析。
- `node Web/Preview/build.mjs --check`在系统临时目录重建，逐项核对整个`dist/`和同级的`THIRD-PARTY-NOTICES.md`，包括名称、类型和文件字节。检查结束后清理临时目录，遇到差异返回失败并保留原产物。
- 普通构建在`Web/Preview/`下的临时目录中生成并校验全部产物，再依次替换`dist/`和声明文件。声明替换失败时还原旧资源目录。
  进程在构建或替换途中被强制终止时，`Web/Preview/`下会留下`.mdmde-preview-*`目录；停在替换途中的，`dist/`可能缺失或与声明不属于同一次构建。删掉残留目录，重新构建并核对后再打包。

## 其他

- 文件操作被文稿挡下时抛出`MarkdownCore.FileOperationBlocked`。`.unsaved(path:reason:sessionID:)`和补救框的`PendingUnsavedClose.Reason`共用`UnsavedCloseReason`。
- 弹窗、标签页里记的路径怎么跟着变，见[弹窗和横幅](dialogs-and-notices.md#目标变了)。
