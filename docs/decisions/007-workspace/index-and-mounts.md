# ADR-007 · 文件索引与外部文件夹的挂载

[返回ADR-007](README.md)

工作区列表、文件索引怎么扫、什么时候换上，外部文件夹怎么打开、怎么认。都在`WorkspaceStore`的「扫描与文件索引」「外部文件夹的挂载与卸载」两节、`WorkspaceStore+Scanning.swift`、`ExternalFolderMounts.swift`和包里的`ScanScheduler`、`FileIndex`、`ExternalFolderNaming`。

## 文件索引

- **文件索引分成几份，各扫各的**：本机文稿目录、iCloud容器、每个外部文件夹各一份（`IndexPart`），先后由`MarkdownCore.ScanScheduler`管。一份同时只扫一次，扫着的时候又要求的合成一次排在后面。扫描有依据（容器代次和地址、外部文件夹的书签），中途变了，那一次不作数，马上按新的重扫，等着的人改等新的。所以提供器一直不回应，只有它自己停在原来的样子，挡不住别处的操作，也挡不住换地址、移除和关iCloud。
- 改完磁盘调`rescan(touching:)`：各份都重新扫，只等改到的那几份。不要等全部，`rescanAllWorkspacesAsync()`只给测试用。
- **工作区列表和文件索引一起换**：扫完一份，`composeIndex`从各份重新合成列表和索引，同一刻换上，不读磁盘；不要在别处给它们赋值。没有变化的扫描不换。文稿目录和容器里的文件夹第一次合成时分配ID（`appDocumentsIDByName`、`iCloudDocumentsIDByName`），以后一直是同一个。
- **启动不等外部文件夹**：自己的文稿目录当场扫，外部文件夹先照上次在列表里的名字列出来，打开、核对、扫描都在后台。索引里查不到不等于没有了，见下一节。
- **列不出来的不算空的**：一个文件夹列不出，记进这一份的`unlisted`，里面少了的不报成删除；整份列不出的同样。以后每次扫描都再试。
- **外部文件夹的名字会变**，可能就在操作等扫描的时候。改磁盘的操作动手以前记下`folderNames()`，做完交回去的路径用`currentPath(_:since:)`换成现在的名字，否则标签页、收藏会改到顶了旧名字的另一个文件夹头上。

## 各份数据齐不齐

重开App、换号、拔盘的时候，各份数据有的到了、有的没到。要等的、要判断「是不是没有了」的，都问`WorkspaceStore.stage(of:)`、`stage(ofPath:)`（`MarkdownCore.DataStage`），不各自拿几个标志去拼：

| 阶段 | 什么时候 | 查不到的 |
| --- | --- | --- |
| `waiting` | 正在连接、刚收到新状态还没换上、第一次扫描还没回来 | 不知道，会自己来 |
| `incomplete` | 有文件夹列不出 | 不知道，下次扫描再试。只管列不出的那部分，`stage(ofPath:)`对别处照常 |
| `unavailable` | iCloud冻结、不可用，外部文件夹等重新授权 | 不知道，要用户做点什么 |
| `absent` | iCloud云盘关着，外部文件夹移除了 | 没有 |
| `complete` | 齐了 | 没有 |

- **照事实现算，不另存。** 阶段不记在变量里，也不靠通知推进，所以换号、重新连接以后没有旧阶段要作废。新加会影响它的事实，加进计算里，不在外面再加一个标志。
- **没齐的那一份，什么都不清**：标签页、前进后退、最近项目、最近关闭只在它那一份整个`complete`或`absent`时才和磁盘对，每份只对自己的（`SharedAppStore.dropMissingRecords`）。没齐的一直留着，齐了自己接着对，不用重启。例外有三个：
  - iCloud冻结过、同一账号接回来的，这次运行不清（文稿是陆续回来的）；换了账号的清，当前页留着原来的路径。
  - 等重新授权的那一行由用户重新选了文件夹的，这次运行不清：选的可能不是原来那个。
  - 有没存的字还在备份里等着的那一页留给它。
- **等的人各等各的**：备份等它那篇所在的地方，`waiting`、`incomplete`都不接回来（列不出时系统文稿打不开，硬接会成只读页）。点开还没扫到的外部文稿，先到那一页等着；点iCloud的说正在连接。最近关闭、「前进」里的在有结果以前不丢。
- **等有时限**：要等iCloud才定得下落点的（导入、挂自家容器里的文件夹），用`waitForResult(of:atMost:)`最多等5秒，到时限就当没有iCloud接着做。还不知道iCloud里有什么的时候，新建和导入落本地（`acceptsNewICloudItems`）。
- **一处不回来，不拖住别处**：`updateICloudState`替当前代次等扫描，代次一换（换号、重新连接、开始关iCloud云盘）马上放行，扫描可以一直不回来。处理iCloud状态的任务一个接一个排着，里面不要等可能不回来的事。取不到容器地址时关iCloud云盘，等5秒就先关，以后取到了再回收本机副本。
- **先冻结会话，再换索引**：索引一换，等着iCloud的备份马上接回来，会话池那时要已经知道是冻结。
- 冻结状态机的`isColdStartConnecting`、会话池的同名开关管的是能不能动iCloud里的东西，不用来判断齐不齐。设置与收藏同步有自己的阶段（[iCloud与同步](icloud-and-sync.md#设置与收藏同步)），不等索引。
- 确定的用例在`LaunchStageTests`；几份数据按任意先后到、中间又断开的随机序列在`LaunchStageSequenceTests`（`TEST_RUNNER_MDMDE_LAUNCH_SEED`重放，`TEST_RUNNER_MDMDE_LAUNCH_SEQUENCES`调组数）。改等待、清理、恢复备份的写法时各多跑几百组。
- **未验证**：真机冷启动时各份的先后和耗时；第三方文件提供器离线时是列不出还是一直不回来。

## 外部文件夹的挂载表

- `ExternalFolderMounts`私有地持有两样：存下来的书签和名字、打开着的地址和占着的访问。认文件夹、做书签、解析书签、看读不读得了都可能等提供器回应，一律在后台做（`inspect`、`open`）；表只在主线程上改（`mount`、`adopt`、`unmount`），改的时候不碰磁盘。它不知道工作区列表和文件索引。`WorkspaceStore`里别处要影响它就加方法，不放开记录。
- 安全作用域靠凭据配对：要长期占着一个地址就存`SecurityScopedFileAccess`，建的时候开始访问、释放的时候结束，不自己调开始和结束。解析书签带`.withoutImplicitStartAccessing`，不然系统会顺手开始一次没人结束的访问。系统调用经`SecurityScopeSystem`注入，正式用`.live`，测试用记账的`App/Tests/FolderAccessLedger.swift`。
- 一行的打开和它的扫描是同一次，各行互不相干。**开着的行不动**：原址上还是那个文件夹，访问不停下又重新开始，里面可能正开着文稿；书签这时失效也不碰（下次启动才变成等重新授权）。重新选过、地址没变的，接着用原来那次访问；变了就先开始新的，再放掉旧的。
- **坏掉的行每次扫描都再找一次**：原址上没有东西了的、等重新授权的，没有访问可断，按书签找得到就接回来，名字不变。所以在外面改了名、外接盘后来插上了，回到斟酌、或者在斟酌里随便做点什么就好，不用逐个重选。找不到的原样留着：盘可能只是断开一会儿，原样接回来还能接着用。
- 原址上换成了别的文件夹（文件标识变了）的，这一行从此指着它，访问不动，只重做书签；不重做的话，新来的那个删掉以后，书签会找回原先改了名的那个，和用户另挂的一行指到同一处。
- **列表、索引、名字同一刻换。** 挂载等这一行扫描完，列表和索引一起换上；移除不等扫描，列表和索引马上去掉它，顺移了名字的跟着改。两种都在换上的那一刻（`onIndexApplied`）由共享层把名字变化套给会话、标签页和收藏（`SharedAppStore.applyExternalNameChanges`）：先去掉移除的，再套改名。不要让发起挂载、移除的那一方等完了再来套：几笔交错时，先醒的那笔看到的是新列表配旧索引，好好的页会被当成原件没了。
- 变化按ID拿现在的列表和上层已经跟上的名字比（`consumeExternalNameChanges`），不由每笔挂载各记各的，否则同一次改名会套两遍。跟上的名字存进偏好（`mdmde_followedExternalNames_v1`），收藏、标签页都改好了才存：中间被关掉的，重开以后扫到了再跟一遍。还挂着、只是和别的文件夹指到同一处而没列出来的，跟到列出来的那一个；移除列出来的那一个，指着同一处的一起移除。
- 认「是不是已经挂着」（`inspect`）：先认打开时记下的文件标识，再看各行的地址上现在是什么，最后看书签指到哪。文件夹在外面改了名、地址又被别的占了，再选一次照样接回原来那一行，ID不变。看的时候认出来的那一行，这期间移除了，移除算数。重新授权时选中了另一个已经挂着的文件夹，等重新授权的那一行等另一行换上了才取下。
- 改了挂载，先在`ExternalFolderMountTests`、`FolderScanTests`里加用例，断言带上`ledger.activeFolders`和`ledger.violations`；停下又重新开始光看`activeFolders`看不出来，用`startCount`、`interruptionCount`。挂载表自己的随机序列是`testRandomMountSequences`（`TEST_RUNNER_MDMDE_MOUNT_SEED`重放，`TEST_RUNNER_MDMDE_MOUNT_SEQUENCES`调组数），几个窗口同时打开、重选、移除，外面同时改名的是`ExternalFolderSequenceTests`（`TEST_RUNNER_MDMDE_FOLDER_SEED`、`TEST_RUNNER_MDMDE_FOLDER_SEQUENCES`）。模拟器里跑的用例，环境变量都要带`TEST_RUNNER_`。
- 挂载表里每一行都要有存下来的书签（见[open-and-workspaces.md](open-and-workspaces.md)）。
- **未验证**：真的慢提供器（用例里用别的程序占着、又列不出的目录代替）；外接盘拔插以后书签和访问的真实表现。
