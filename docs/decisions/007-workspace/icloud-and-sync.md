# ADR-007 · iCloud与同步

[返回ADR-007](README.md)

## 专属容器

- 容器标识`iCloud.io.github.mr-drinking.mdmde`。`App/Resources/MDMdE.entitlements`开通`CloudDocuments`和键值存储；`Info.plist`的`NSUbiquitousContainers`用公开文档作用域、`Any`层级，**省略`NSUbiquitousContainerName`**，由系统跟随`InfoPlist.strings`里的`CFBundleDisplayName`在「文件」App里显示「斟酌」或「MDMdE」。Xcode不对plist字典的键展开变量，改包名自建时要同步改`project.yml`里的这个键。
- `Config/Signing.xcconfig`默认启用这份entitlements；用免费个人团队在真机上自构建时，在不入库的`Config/Signing.local.xcconfig`里写`CODE_SIGN_ENTITLEMENTS =`置空。没有权限或没登录iCloud时代码静默降级。
- 不许原地挂外部iCloud云盘里的文件夹（提示移进「iCloud云盘 › 斟酌」）；外部iCloud单文件可以导入拷贝（见[open-and-workspaces.md](open-and-workspaces.md)）。已在专属容器里的自动导向对应项。

## 开关

- 设置 › iCloud里有「使用iCloud云盘」「同步设置与个人收藏」两个开关，**都默认关**。
- 从没手动设过「使用iCloud云盘」（`mdmde_iCloudDriveEnabled_v1`）的设备，后台只读探测容器`Documents/`（不建空目录），已存在且非空就自动打开；用户显式关过就永远尊重，不再自动开。
- **关「使用iCloud云盘」**：先弹确认框说明本机下载的副本会被移除（云端和别的设备不受影响）；确认后先存好、关掉所有iCloud会话（被开着的文稿挡下就中止，按原因提示，可「打开文稿」），再在后台不包外层协调调用`FileManager.evictUbiquitousItem`回收本机副本，隐藏iCloud工作区。iCloud收藏只是不显示，不清。
- 「设置 › 文件 › 默认新建位置」可选本地（默认）或iCloud；没有iCloud或关着时这一项置灰、显示本地。文件面板「＋」和起始页的新建落点一致：有「斟酌笔记」建在它下面，没有就建在根目录；iCloud不可用时回落本地。

## 「斟酌笔记」

- App不自己建「斟酌笔记」。用户在设置里**亲手打开**「使用iCloud云盘」、容器接好以后，容器`Documents/`里没有叫「斟酌笔记」的项目（不区分大小写，算上没下载的`.icloud`占位符，看刚扫好的索引）就问一次，已经有就不问；容器列不出的先不问，列得出了再说。
- 自动打开的、以前就开着的、容器重新连接的，都不问也不建。要问的标记（`asksAboutDefaultFolderOnNextConnection`）只在内存里：下一次容器接好时用掉，接不上就留着；关iCloud云盘时连同提示框一起丢掉。
- 三个按钮直接写动作：
  - 「等待同步」：不建，等别的设备同步过来。没有「斟酌笔记」时默认新建落在iCloud根目录。
  - 「新建“斟酌笔记”」：没有同名的才建，只建一个空文件夹，不盖掉云端已有的东西。等前面的容器状态处理（`iCloudStateTask`）做完再建，后面的处理不等它：iCloud不回应时新建一直停着，照样关得掉云盘、接得上换号以后的容器，晚到的新建按代次作废。按钮绑定提问时的那次连接，换号就作废；新容器仍缺目录、又有待答请求才重问。新建时遇到同名文件或写不进去就说明失败，已经有文件夹就直接用。
  - 「取消」：开关退回关闭，直接走关闭流程（`disableICloudDrive()`），不再弹关闭的确认框；关不掉按原因提示。
- 不盖掉云端是作者定的：问的那一刻这台设备多半还看不到云端有什么。选错的代价只是多一个「斟酌笔记 2」或者少一个文件夹。
- 每个窗口都问，在哪个窗口答都算一次（见[弹窗和横幅](dialogs-and-notices.md#排队)）。
- iCloud冻结时同步撤下这条询问并作废旧回答，保留待询问标记，恢复解冻后仍需要才重问。

## 容器状态与下载

- 后台异步解析`url(forUbiquityContainerIdentifier:)`。冷启动还没有结果的时候，上次的云端标签页和最近记录都留着，首次接上正常、扫完以后自动打开并清理失效项（[各份数据齐不齐](index-and-mounts.md#各份数据齐不齐)；收藏不清，见下）；首次接上即不正常或运行中发生异常时进入整块冻结，不清理云端标签页和最近记录，保留灰显快照直到用户轻点「重新载入」（详见[会话与保存 · iCloud整块冻结与恢复](sessions-and-saving.md#icloud整块冻结与恢复)）。
- 账号标识暂时读不出时不抹掉`mdmde_lastUbiquityIdentityToken_v1`里已确认的账号标识，按不正常冻结；后续恢复读出后再比对是否换号。`WorkspaceStore`同时记住`lastKnownICloudDocumentsDirectoryURL`，冻结或关闭云盘期间仍准确识别自家容器文件并拒绝静默导入本地。
- 断网、iCloud空间满、占位符尚未下载均不触发冻结，编辑照常进行，联网后由系统上传；App内手动关「使用iCloud云盘」照旧走关闭与驱逐流程，不经过冻结。
- `NSMetadataQuery`跑在专用的串行后台`OperationQueue`上，重建前先停旧的；纯进度变化只刷新徽标，不触发全盘重扫。
- 扫描和预览资源解析都拦截用符号链接伪造的`.icloud`占位符。本地文件移进iCloud容器优先用`setUbiquitous`。
- 按需下载只经`WorkspaceStore.ensureDownloaded`（见[code-conventions.md](code-conventions.md)）；大目录最多4路并发、合并成一次重扫；预览同一文件的多个Range请求共用一次下载，磁盘可用性检查不在主线程。容器变化时立即撤下旧下载，迟到的旧任务不能把地址或状态交给新请求。
- 远端删除：覆写`accommodatePresentedItemDeletion`，写盘闸门阻断写回复活已删文件，会话断开并出横幅（见[sessions-and-saving.md](sessions-and-saving.md)）。

## 与Git互斥

- 目录判定先判iCloud再判`.git`（扫描时`hasGitDirectory(at:)`，结果记在`WorkspaceRecord.hasGitInsideICloudWarning`）：iCloud里含`.git`的文件夹仍归iCloud工作区，隐藏Git入口并显示风险警示。
- 不许把含`.git`的文件夹移入、拷贝或导入iCloud。iCloud工作区没有Git；这不影响保存冲突时比较两版，见[会话与保存](sessions-and-saving.md#冲突)。仓库目录放本机、iCloud文件夹当工作树的做法列在`docs/feature-backlog.md`「iCloud 工作区的本地历史」。

## 设置与收藏同步

编排在`MarkdownCore.PreferencesSyncEngine`（含`KeyValueCloudStoring`协议），App的`CloudPreferencesSync`只挂系统通知和等云端的定时器、读设备类别和账号标识。经`NSUbiquitousKeyValueStore`同步14项通用设置和专属容器里的个人收藏。设置按设备类别分桶（`SyncDeviceFamily`：iPhone只和iPhone同步，iPad只和iPad同步）；收藏在所有设备间同步。「远程图片和媒体」只存本机，不同步（见[ADR-003](../003-preview-pipeline.md#对不可信文稿设防)）；行号只同步默认值，单独给哪篇设过的只存本机（见[ADR-006](../006-main-ui-tabs.md#预览与编辑区)）。

**升级以后多出来的一项**：已经在同步的设备，基线里没有它，按默认值算。不算的话，本机没动过的默认值会当成刚改的，盖掉别的设备设好的值（`testASettingAddedLaterIsNotOverwrittenByItsDefault`）。存在本机的编辑器设置里，新加的字段要写成可以没有的，不然旧的整份都读不出来。

**阶段**（`PreferencesSyncEngine.Phase`）：`.disabled`不读不写；`.awaitingInitialSync`刚打开、还没确认云端；`.awaitingResolution`等用户选以哪边为准；`.active`正常同步。**只在`.active`和进入`.active`的那一步写KVS。**`UserDefaults`里的开关只在进入`.active`时记为开；等待期间开关显示成开着、旁边转圈。

**打开同步**：
- 云端状态算已确认：收到`InitialSyncChange`；或本机KVS缓存里已有斟酌写过的键；或这台设备以前和当前账号确认过（`mdmde_prefsSyncConfirmedAccount_v1`记着归档的`ubiquityIdentityToken`，冷启动时账号没变就直接进`.active`）。
- 等的时候严格不写；确认后整份读出云端这一类设备的键和收藏，和**本机此刻**的比（`MarkdownCore.InitialSyncComparison`）。一样就直接开始；云端全空就以本机开始，只写和默认值不一样的键；不一样就弹框「以云端为准」「以本机为准」「取消」。「以本机为准」每一项都写，收藏先删掉云端有、本机没有的，再写本机有的；800条上限只管新增，不为腾位子删云端已有、本机也有的。
- 8秒内既没等到通知、缓存里也没有键：开关退回关闭、不写，弹框「重试」「以本机开始同步」「取消」。
- 拿不到账号标识（没登录、iCloud云盘整个关着）不当成换号，保留已确认的标识；以后拿到了就补记。0.3.2及更早开着同步升级上来的设备按一直在同步处理。

**正常同步**：
- `MarkdownCore.ThreeWayMerge`合并本机、云端、基线三份「键→值」，设置和收藏共用：本机比基线、云端比基线，两边各自的改动都保留；同一个键两边都动过，以本机为准；两边已经相同的不动；没有基线时取并集，同一个键以云端为准，什么都不删。
- 设置每一项都比，云端明确写的默认值也算有值。云端缺的键、认不出的值当作没变（取基线里的）；斟酌不删设置键，改回默认值时写默认值。没有基线时云端缺的键不补默认值（缓存可能没到齐，补上会盖掉别的设备在服务器上的值）。
- 收到`didChangeExternallyNotification`、本机改了设置或收藏、回到前台、开关选完，都整份合并一次，主线程上一次做完，不等文件索引、不等容器接上。每次的步骤：查前提 → 读本机缓存 → 合并 → 刹车 → 算键数 → 先删后写 → 读回 → 改本机 → 存基线 → `synchronize()`。正在把合并结果套到本机时，本机的改动不再触发合并。
- **前提**，任何一条不满足就不合并、不写、基线不动：同步开着且在`.active`；本机的收藏和设置读得出；此刻的账号标识认得出时，和基线、确认标记记的一致（不一致按换号处理）；KVS里的**云端标记**`mdmde_sync_marker_v1`（随机编号）和基线记的一致。读不到标记先等通知（缓存可能没到），通知到了仍没有才按云端被清空处理；标记对不上、基线读不出或清空过，都清基线、重新比对，一样就接着同步，云端全空就以本机重新开始，不一样就弹三选。只有升级后第一次合并（这台设备从没存过新版基线，`mdmde_syncBaselineEstablished_v3`）按并集，并在云端没有标记时写一个。
- **基线**存在`UserDefaults`（`mdmde_syncBaselinePreferences_v3`、`mdmde_syncBaselineFavorites_v3`），各记账号标识和云端标记，**只记读得回的**：写完从KVS读回，和合并结果一致的键才按合并结果记，不一致的按读回的记，被拒的新增不进基线、下次仍算本机新增。换号、关同步、标记对不上时清空。
- **键数**：写之前按KVS里的全部键（含设置、标记、旧版本留下的键）算出写完的键数，不超过1000（系统上限1024），超了就少加收藏，从最早收藏的开始让出；先删后加。收到`QuotaViolationChange`或读回发现被拒：提示一次，之后不再新增（删掉一些后恢复，或下次启动重试），并把缓存里已经没有的收藏从基线去掉，免得服务器拒掉的新增被当成别的设备删的。
- **刹车**：一次自动合并要在本机或云端删掉超过10条收藏，或删光那一边的全部（2条及以上）时，收藏这次不合并、不写、基线不动，弹框「iCloud上的个人收藏和这台设备差别很大」，按钮同「以哪一边的设置与收藏为准」。设置照常合并。
- 收藏每条一个KVS键：`mdmde_fav_v2_`加规范路径身份（NFC、不区分大小写）的SHA-256前16字节，值含`path`、`folder`、`addedAt`。只同步专属iCloud容器里的收藏。同步的收藏最多800条，是本机往云端新增的软上限：两台设备同时新增可能略超，不删任何一方。
- **本机数据读不出**：收藏条目（`mdmde_favoriteEntries_v2`）分没有、读得出、读不出三种（`MarkdownCore.FavoriteEntryStorage`）；读不出时原数据追加另存到`mdmde_unreadableFavoriteEntries_v1`，能逐条认出的留着；编辑器设置解码失败同样另存（`mdmde_unreadableEditorPrefs_v1`）、先用默认值。两种都记`mdmde_localSyncDataUnreadable_v1`，同步不把这时的本机当成真实状态：前提满足时以云端为准套用一次（云端有的套到本机，本机独有的留着，这次不往云端写内容），和云端对上以后清掉标记。提示「个人收藏或设置无法读取……原有数据已另外保存。」
- **提示**：超限、空间满、读不出用横幅说，在窗口里露出来过才算提示过，冷启动等第一个窗口（见[弹窗和横幅](dialogs-and-notices.md#横幅)）。
- 旧键`mdmde_synced_icloud_favorites_v1`、`mdmde_synced_icloud_favorite_folders_v1`和旧版的`_v2`基线不再读写、不迁移。本机旧的路径数组和文件夹类型表启动时转成条目，新数据写好并读回核对以后才删旧键。

**换Apple账号**：不靠两个信号的先后。收到`AccountChange`立刻处理并返回，不接着读写；iCloud云盘报身份变化时，认得出新账号、和记下的不一样也按换号处理，认不出不算。换号时清掉确认标记和基线，原先开着的自动关闭并提示一次（没看到就关了App的下次补上），原先关着的不提示；本机去掉不属于新账号的iCloud收藏，不往云端写。启动时先比iCloud云盘记下的上次账号（`mdmde_lastUbiquityIdentityToken_v1`）和确认标记，对不上就先按换号处理、去掉旧账号的条目，再第一次合并。

## 收藏

- 本机收藏存成条目（`MarkdownCore.FavoriteEntry`：位置、是不是文件夹、收藏时间，iCloud条目另记所属的Apple账号；旧版转来的、收藏时认不出账号的记为空），按收藏时间从新到旧排，重新收藏就置顶；iCloud条目显示时再换算成本机路径。不属于此刻账号的不参与合并，启动和换号时去掉；记为空的在确知换号时一起去掉，否则归到此刻的账号。
- **只在用户明确的操作里去掉**：取消收藏（含起始页长按「从个人收藏中移除」）；在App里删掉（含移除外部文件夹、同名替换掉的）；换号时清本机的iCloud收藏。在App里改名、移动跟着改；iCloud收藏按规范身份（NFC、不区分大小写）对，云端记的大小写和磁盘的不同也对得上（`FavoriteEntries.rewriting`、`removing(under:)`）。别的设备上去掉了、云端没了的，这台设备跟着去掉。**不因为找不到而自动清**：清错了推上云端会抹掉别的设备的收藏。
- 云端来的收藏不管本机有没有那个文件都进列表；顶级文件夹这台设备上还没有时，按`iCloud:<文件夹名>`换算。文件到了以后大小写对不上的，下一次合并换成本机文件的写法；判断「找得到」时不放宽大小写（否则同一条会出现两份只差大小写的）。
- **起始页**（`WindowModel.favoriteStatus(of:)`，判断在`MarkdownCore.FavoriteStatus`）：
  - 找得到的，和外部文件夹里等重新授权的、还没扫到的、列不出的：照常显示、照常打开。
  - iCloud还没有结果（在连接，或者接好了、还没扫完）：照常显示，点了提示稍候，冷启动不先闪一下灰。所在的文件夹列不出的也照常显示，点了提示暂时无法访问。
  - iCloud冻结或不可用（含已恢复但尚未重新载入）：留着、灰着，点了提示不可用。
  - 别的都算找不到：灰着，点了提示找不到（iCloud里的说可能还没同步下来）。
  - 灰着的不开标签页，长按菜单只有「从个人收藏中移除」。灰色用`Color.secondary`（名称、图标、星标都是），和路径同色，不加深；图标不另画，按条目里记的是不是文件夹画（`folder.fill`、`doc.text`），找不到时也一样。旁白读出「找不到」「iCloud不可用」。
  - 提示遇到长文件名不缩短；收藏的副标题写全的路径（[路径的显示与输入](open-and-workspaces.md#路径的显示与输入)）。
- 只有起始页成列显示收藏。文件列表只在找得到的那一行画星标；星标查的按路径的字典可观察，收藏变了当场刷新。

## 未验证

双真机文件同步、dataless文件和`.icloud`占位符按需下载、自动开启、关闭时`evictUbiquitousItem`回收、两台设备增删收藏、离线设备能否收到KVS删除（不可靠就改删除标记）、升级后第一次合并、800条上限、超时后点「以本机开始同步」之后系统发来`ServerChange`的情形、「文件」App里「iCloud云盘 › 斟酌」的本地化显示。同步的前提：两个Apple账号的实际通知先后、超额写入是否在`set`后立即读不到、服务器拒写后本机缓存是否保留那个键、缓存未加载时读不到云端标记的时长、两台设备同时用掉最后的名额、文件树和多窗口的星标刷新、冷启动超限提示、「差别很大」弹框和读不出提示的样子。整块冻结：真机退出iCloud、系统设置关斟酌iCloud云盘与切换测试账号时`ubiquityIdentityToken`的变化与双信号先后、冷启动接上iCloud的耗时、账号标识是否短暂读不出及其频次、iCloud空间满时本机照常写入的表现，以及冻结/恢复横幅与灰显文件树在真机浅深色和旁白下的观感。
