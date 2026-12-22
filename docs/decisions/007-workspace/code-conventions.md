# ADR-007 · 代码约定

[返回ADR-007](README.md)

这些是写法上的规矩，防的是「几份记录要手工保持一致、漏改一处编译器不提醒」。每个类型开头的注释里有更细的说明，以代码为准。

## WorkspaceStore

- 拆成核心文件加若干扩展文件（清单在`WorkspaceStore.swift`开头）。存储属性和所有会改状态的操作都在核心文件里，写入一律私有；扩展文件只读（`private(set)`）或看不到。
- 扩展文件要改状态，调核心文件里起了名字的方法（如`managedRootFolderDidRename`、`managedRootFolderWasDeleted`）。不要为了让扩展文件能改而放开属性的写入；不可变的、只读的、不碰状态的函数可以放开。
- 存进偏好的键留在用它的代码旁边，保持私有。附件设置的键只在`assetSettingsKey(origin:folderName:id:)`里拼。
- **工作区列表和文件索引一起换**：`makeWorkspaceList`只算不改，新文件夹名在合成时就分配ID（`appDocumentsIDByName`、`iCloudDocumentsIDByName`），同一个文件夹算几遍都是同一个ID；后台扫描按这份列表出快照（`ScanSnapshot.workspaces`），`applyScanSnapshot`把列表和索引一起套上，中途又有改动这一轮作废。不要在别处给`workspaces`赋值；影响列表的东西变了，调`rescanAllWorkspacesAsync()`，等它回来再读。唯一的例外是卸载外部文件夹（安全作用域已放掉，马上从列表拿掉），理由写在那个函数里。
- `SharedAppStore`不再拆（作者定）：iCloud云盘和偏好同步的函数几乎都改状态，搬到扩展文件就得放开成`internal`。

## 外部文件夹的挂载表

- `ExternalFolderMounts`私有地持有三份记录（存下来的书签、解析出的工作区记录、占着的安全作用域），入口只有启动时调一次的`openSaved()`、`mount(…)`、`unmount(_:)`和交出一次访问的`beginAccess(to:)`。它不知道工作区列表和文件索引。`WorkspaceStore`里别处要影响它就加方法，不放开记录。
- 安全作用域靠凭据配对：要长期占着一个地址就存`SecurityScopedFileAccess`，建的时候开始访问、释放的时候结束，不自己调开始和结束。系统调用经`SecurityScopeSystem`注入，正式用`.live`，测试用记账的`App/Tests/FolderAccessLedger.swift`。
- **挂载、重新授权、卸载只动目标那一行。** 别的文件夹里可能正开着文稿，它们的访问不能停下又重新开始，书签这时失效也不碰（下次启动才变成等重新授权）。目标行的地址没变就接着用原来那次访问；变了就先开始新的，再放掉旧的。
- **已经坏掉的行例外**（`reopenBroken`）：原址上没有东西了的、等重新授权的，没有访问可断，回前台重新扫描和每次挂、卸时按书签再找一次，找得到就接回来，名字不变。所以在外面改了名、外接盘后来插上了，回到斟酌就好，不用逐个重选。找不到、当场打不开的原样留着，不在主线程上等提供器回应：盘可能只是断开一会儿，原样接回来还能接着用。
- 原址上换成了别的文件夹（文件标识变了）的，这一行从此指着它，访问不动，只重做书签；不重做的话，新来的那个删掉以后，书签会找回原先改了名的那个，和用户另挂的一行指到同一处。能用的行只比文件标识，不解析书签：在主线程上，慢提供器会卡。
- **列表、索引、名字同一刻换。** 挂载等扫描完，列表和索引一起换上；移除不等扫描，列表马上换，索引在内存里去掉它、顺移了名字的跟着改。两种都在换上的那一刻（`onIndexApplied`）由共享层把名字变化套给会话、标签页和收藏（`SharedAppStore.applyExternalNameChanges`）：先去掉移除的，再套改名。不要让发起挂载、移除的那一方等完了再来套：几笔交错时，先醒的那笔看到的是新列表配旧索引，好好的页会被当成原件没了。
- 变化按ID拿现在的列表和上层已经跟上的名字比（`consumeExternalNameChanges`），不由每笔挂载各记各的，否则同一次改名会套两遍。还挂着、只是和别的文件夹指到同一处而没列出来的，跟到列出来的那一个。移除按ID认，等文稿关好的时候名字可能已经顺移。
- 认「是不是已经挂着」先比记着的地址，对不上再解析各行的书签（只解析，不开始访问）：文件夹在外面改了名，再选一次接回原来那一行，ID不变。
- 给挂载加分支，先在`ExternalFolderMountTests`里加用例，断言带上`ledger.activeFolders`和`ledger.violations`；停下又重新开始光看`activeFolders`看不出来，用`startCount`、`interruptionCount`。新的操作加进`testRandomMountSequences`的模型（`MDMDE_MOUNT_SEED`重放，`MDMDE_MOUNT_SEQUENCES`调组数）。
- 挂载表里每一行都要有存下来的书签（见[open-and-workspaces.md](open-and-workspaces.md)）。
- **未验证**：启动时逐个解析书签、挂一个文件夹时认是不是已经挂着、回前台时再找坏掉的行，都在主线程上，外部文件夹多或在慢提供器上时会不会卡。外接盘拔插以后书签和访问的真实表现也没在真机上看过。

## 文件协调

- 在后台协调着读写磁盘，一律用`MarkdownCore.FileCoordination.coordinate`，不直接调`NSFileCoordinator`的同步写法：iCloud或第三方提供器不回应时，同步写法一直占着协作线程，几个就占满，整个App的后台任务都停下。它等的时候不占线程，拿到访问以后在专用队列上执行，操作最多执行一次、调用方只收到一次结果，系统的错误原样抛出。几个地址要一次传进去，块里不再协调别的。
- **取消**：还没轮到就取消，马上返回`CancellationError`，磁盘没动；已经在执行的做完，照实返回结果。块不在任务里跑，`Task.checkCancellation()`在里面不起作用，用`grant.checkCancellation()`。
- **不能半途停的标`cancellable: false`**：会话读盘、写副本、冲突写入与清理、附件落盘。要连着做的几步放进同一次协调，不分几次等：经临时名改名用`grant.moveItem(from:through:to:)`。
- 等待期间条件会变（换号、冻结、目标换了），写之前在块里再核对一次；只用`grant.urls`里的地址。
- 移动用`grant.moveItem`：`willMoveTo`、移动、`didMoveTo`按这个先后，移动失败不发`didMoveTo`。系统头文件写明`willMoveTo`在iOS上不起作用，照着配对写着没有坏处。
- 只有同步写法的系统调用（`setUbiquitous`、`trashItem`、取iCloud容器地址、扫目录）用`FileCoordination.offPool`挪到另一条专用队列，执行期间取消不了。前两个外面仍不包协调（见[文件操作](file-operations.md#删除)）。
- 主线程上还有几处直接读不出目录或文件时才同步协调的后备（`directoryEntryNames`、`readTextFromDisk`、`isDirectoryReadable`等），只读，没改成异步：要当场拿到结果，改成等待会多出重入。
- 时序用包里的`FileCoordinationTests`（真协调器、假协调器和随机交错，`MDMDE_COORDINATION_SEED`、`MDMDE_COORDINATION_SEQUENCES`），各个文件操作的接线用`FileCoordinationIntegrationTests`。iCloud和第三方提供器响应慢时的表现真机**未验证**。

## iCloud的同步状态

- `MarkdownCore.ICloudItemStatusTable`（值类型）收着扫描给的磁盘状态、实时元数据、正在下载的路径和文件夹的汇总，只经七个修改方法改，每个方法在同一步里重算汇总。`WorkspaceStore`用`private(set) var iCloudItems`持有。
- 又有一种消息会影响同步状态（比如上传的经过），给状态表加方法，末尾调`rebuildFolderSummary()`，并加进`ICloudItemStatusTableTests.testSummaryMatchesFilesAfterAnySequenceOfChanges`的随机操作里。不要在`WorkspaceStore`里另存一份表。
- 并发下载的去重是`InFlightDownloads`（类，留在App里）：同一路径的请求搭在进行中的那一次上，等待的人各自可取消，一个不剩才取消底层任务。`Observer`只对算数的那一次按固定先后发通知（成功或失败，然后结束），接通知的代码不要自己判断是不是被顶掉了。
- 索引里的文件要按需下载，调`WorkspaceStore.ensureDownloaded`，不直接调注入的`downloadUbiquitousItem`：绕过去的下载状态表不知道，徽标不变，两个人也不会共用一次。
- `MarkdownCore.ICloudFreezeMachine`（值类型，`Packages/MarkdownCore/Sources/MarkdownCore/ICloudFreezeState.swift`）管理App级iCloud健康度、冻结代次、换号判断、已确认账号保留与待显示恢复横幅队列，由`SharedAppStore`在收到任何信号时零`await`同步驱动。冻结期间`WorkspaceStore.setICloudFrozen(true)`保留一份只读快照`frozenICloudTree`供文件树展示（`displayedWorkspaces`、`displayedChildren`、`displayedRootLooseFiles`），同时从实时索引移除全部iCloud项并凭`lastKnownICloudDocumentsDirectoryURL`继续拦截自家容器文件导入。
- `ICloudFreezeStateTests.swift`与`SessionFreezeTests.swift`覆盖纯逻辑状态机、会话冻结/全新`UIDocument`重载核对及故障注入随机交错序列（含`holdCoordination()`，用`MDMDE_FREEZE_SEED`重放、`MDMDE_FREEZE_SEQUENCES`调组数）；App层接线由`ICloudFreezeIntegrationTests.swift`与`ICloudUnsavedChangesTests.swift`验证。
- **未验证**：`iCloudItems`是一个被观察的属性，实时元数据每报一次，读过它的文件行都会重新求值。真机批量下载时文件面板卡的话先看这里（改法：拆成两个属性，或者让状态表自己是`@Observable`的类）。

## 会话和会话池

- `MarkdownCore/Sessions/`里的`DocumentSessionCore`管正文、编辑版本、保存、重载、冲突副本、冻结、断开和关闭。`SessionPool`管会话身份、路径索引、缓存、文件操作保护与iCloud整块冻结/统一重载。两者显式隔离在主线程，包不依赖UIKit。
- App的`DocumentSession`接编辑器、窗口回调、系统冲突版本和安全作用域。`DocumentSessionPool`负责创建会话、读写视口偏好和重试云端下载。`WindowModel`提供本批要关的页和其他页仍引用的会话。会话状态与关闭条件见[会话去留](sessions-and-saving.md#会话去留)。
- `MarkdownDocument`实现`SessionDocument`和`SessionFileEvents`，原件仍由`UIDocument`打开、保存和关闭。`DocumentWriteState`用`Synchronization.Mutex`保护写盘开关、移动序号和已保存快照。移动编号和删除锁在呈现者回调入口生效，锁内不做文件读写。`CoordinatedSessionFiles`实现`SessionFileSystem`，负责协调读取、文件信息与指纹、新建副本和移动。`SessionWorkspace`提供工作区的地址查询。定时保存、备份延时、预览刷新和副本时间戳用`SessionClock`。
- `SessionBackups`按取快照顺序安排读写，`BackupDirectory`负责应用私有目录，`SharedAppStore+Backups`提供来源、窗口与提示。备份时序和模拟重启用`SessionBackupTests`，系统接线用`BackupRecoveryTests`。
- 时序回归用`SessionTimingTests`，在`MarkdownCoreTests/Support/`用`MemoryDocument`、`MemoryFileSystem`和`ManualSessionClock`控制读写和通知顺序。多设备同步用`FakeDevice`，随机序列共用`SequenceRun`和`SeededGenerator`。协调器、编辑器与系统文稿的配合另在模拟器跑`MDMdEModelTests`。
- 随机序列不能每步都等上一步做完：用`holdCoordination()`把读写挂在协调区外、`advance(by:waiting: false)`推进时钟，在等待中途插入输入、外部修改和故障（`testRandomInterleavedSessionSequences`）。`MemoryFileSystem.history(at:)`按先后记着谁写了什么、会话读进了什么，用来检查有没有盖掉没读到的修改。
- `SessionRetentionTests.swift`覆盖状态转换、缓存、关页和换号。`testRandomRetentionSequences`按原件、副本正文和放弃操作独立检查会话去留，用`MDMDE_RETENTION_SEED`重放。
- 每个会话持有`SessionOperationQueue`。队列按顺序唤醒原任务，可取消操作在等待期间响应`Task.cancel()`立即退队；同批保存只共享未取消的失败结果，成功时不跳过后续等待者的状态复核；用任务局部值识别并拒绝等待自身的调用。关稿或冲突处理中的保存直接用队列内的方法。队列内实际写盘状态与等待提示计数分开记录，不相互干扰。输入、窗口和外部文件变化不受队列约束，保留版本、页面、引用和文件身份检查（`SessionGuardTests.swift`）。
- `SessionQueueTests.swift`覆盖排队、等待与执行期取消、嵌套等待、冲突共存、CRLF/BOM指纹同步（含备份）、父目录共享忙态、全局巡检不等卡住的文稿和跨文稿独立性。`testRandomQueuedSessionSequences`含冲突处理与状态残留核对，检查同篇进入写入的峰值和实际落盘版本，用`MDMDE_QUEUE_SEED`重放。

## 会话按窗口的状态

- `DocumentSession`替每个窗口记的东西在一张表`windows: [UUID: WindowState]`里，一个窗口一份；窗口关了`releaseEditorController(for:)`整份丢掉。新加按窗口记的东西，加成`WindowState`的属性，不另开按`windowID`索引的集合。
- 「最近用过的窗口」看`WindowState.editorAccessStamp`（每取一次编辑器加一），最大的那个就是。
- Swift对类的属性做独占访问检查：一句话正在改`windows`时，不在这句话里调编辑器的方法或任何回调（它们会回来读写同一张表），先取到局部变量再调。整张表清空时先换成空表，旧表出了函数再销毁。会不会真的触发运行时错误没有实测，是按语言规则预防。

## 预览前端

- 正式工程直接打包`Web/Preview/dist/`。前端按白名单生成`index.html`、`preview.js`、`preview.css`、`third-party-notices.json`和`vendor/`。演示页和供人阅读的声明放在包外。声明的生成与核对见[ADR-009](../009-license.md)。
- 仓库顶层的`samples/`单独打包给Debug和DeviceBench，正式工程只在Release移除它。测试服务器和DeviceBench把`/samples/`映射到各自的样例目录，文稿里的相对路径随文稿解析。
- `node Web/Preview/build.mjs --check`在系统临时目录重建，逐项核对整个`dist/`和同级的`THIRD-PARTY-NOTICES.md`，包括名称、类型和文件字节。检查结束后清理临时目录，遇到差异返回失败并保留原产物。
- 普通构建在`Web/Preview/`下的临时目录中生成并校验全部产物，再依次替换`dist/`和声明文件。声明替换失败时还原旧资源目录。
  进程在构建或替换途中被强制终止时，`Web/Preview/`下会留下`.mdmde-preview-*`目录；停在替换途中的，`dist/`可能缺失或与声明不属于同一次构建。删掉残留目录，重新构建并核对后再打包。

## 其他

- 文件操作被文稿挡下时抛出`MarkdownCore.FileOperationBlocked`。`.unsaved(path:reason:sessionID:)`和补救框的`PendingUnsavedClose.Reason`共用`UnsavedCloseReason`。
- 等回答的请求、标签页里记的路径怎么跟着变，见[sessions-and-saving.md](sessions-and-saving.md)「等用户回答的请求」。
