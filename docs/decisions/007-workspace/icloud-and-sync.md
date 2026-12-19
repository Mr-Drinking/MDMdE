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

- App不自己建「斟酌笔记」。用户在设置里**亲手打开**「使用iCloud云盘」、容器接好以后，容器`Documents/`里没有叫「斟酌笔记」的项目（不区分大小写，算上没下载的`.icloud`占位符，`WorkspaceStore.hasICloudDefaultWorkspaceEntry(in:)`）就问一次，已经有就不问。
- 自动打开的、以前就开着的、容器重新连接的，都不问也不建。要问的标记（`asksAboutDefaultFolderOnNextConnection`）只在内存里：下一次容器接好时用掉，接不上就留着；关iCloud云盘时连同提示框一起丢掉。
- 三个按钮直接写动作：
  - 「等待同步」：不建，等别的设备同步过来。没有「斟酌笔记」时默认新建落在iCloud根目录。
  - 「新建“斟酌笔记”」：没有同名的才建，只建一个空文件夹，不盖掉云端已有的东西；和容器状态的处理排在同一条队上（`iCloudStateTask`）。按钮绑定提问时的那次连接，换号就作废；新容器仍缺目录、又有待答请求才重问。新建时遇到同名文件或写不进去就说明失败，已经有文件夹就直接用。
  - 「取消」：开关退回关闭，直接走关闭流程（`disableICloudDrive()`），不再弹关闭的确认框；关不掉按原因提示。
- 不盖掉云端是作者定的：问的那一刻这台设备多半还看不到云端有什么。选错的代价只是多一个「斟酌笔记 2」或者少一个文件夹。
- 提示框（`ICloudDefaultFolderPromptAlert`）设置面板开着时弹在面板上，否则弹在主界面，排在偏好同步的提示之后，同一时刻只有一处在显示。
- 将被R11取代的一处：冻结时这条询问撤下。

## 容器状态与下载

- 后台异步解析`url(forUbiquityContainerIdentifier:)`。启动加载期间凭`iCloud:`前缀保护上次的云端标签页和最近记录，解析结束后再清理失效项（收藏不清，见下）。
- `NSMetadataQuery`跑在专用的串行后台`OperationQueue`上，重建前先停旧的；纯进度变化只刷新徽标，不触发全盘重扫。
- 扫描和预览资源解析都拦截用符号链接伪造的`.icloud`占位符。本地文件移进iCloud容器优先用`setUbiquitous`。
- 按需下载只经`WorkspaceStore.ensureDownloaded`（见[code-conventions.md](code-conventions.md)）；大目录最多4路并发、合并成一次重扫；预览同一文件的多个Range请求共用一次下载，磁盘可用性检查不在主线程。容器变化时立即撤下旧下载，迟到的旧任务不能把地址或状态交给新请求。
- 远端删除：覆写`accommodatePresentedItemDeletion`，写盘闸门阻断写回复活已删文件，会话断开并出横幅（见[sessions-and-saving.md](sessions-and-saving.md)）。

## 与Git互斥

- 目录判定先判iCloud再判`.git`（`ICloudWorkspaceRules.isGitInsideICloud`）：iCloud里含`.git`的文件夹仍归iCloud工作区，隐藏Git入口并显示风险警示。
- 不许把含`.git`的文件夹移入、拷贝或导入iCloud。iCloud工作区没有Git，保存冲突照旧靠冲突副本。

## 设置与收藏同步

`CloudPreferencesSync`经`NSUbiquitousKeyValueStore`同步14项通用设置和专属容器里的个人收藏。设置按设备类别分桶（`SyncDeviceFamily`：iPhone只和iPhone同步，iPad只和iPad同步）；收藏在所有设备间同步。

**阶段**（`CloudPreferencesSync.Phase`）：`.disabled`不读不写；`.awaitingInitialSync`刚打开、还没确认云端；`.awaitingResolution`云端和本机不一样、等用户选；`.active`正常同步。**只在`.active`和进入`.active`的那一步写KVS。**`UserDefaults`里的开关只在进入`.active`时记为开；等待期间开关显示成开着、旁边转圈。

**打开同步**：
- 云端状态算已确认：收到`InitialSyncChange`；或本机KVS缓存里已有斟酌写过的键；或这台设备以前和当前账号确认过（`mdmde_prefsSyncConfirmedAccount_v1`记着归档的`ubiquityIdentityToken`，冷启动时账号没变就直接进`.active`）。
- 等的时候严格不写、不记快照；确认后整份读出云端这一类设备的键和收藏，和**本机此刻**的比（`MarkdownCore.InitialSyncComparison`）。一样就直接开始；云端全空就以本机开始，只写和默认值不一样的键；不一样就弹框「以云端为准」「以本机为准」「取消」。
- 8秒内既没等到通知、缓存里也没有键：开关退回关闭、不写，弹框「重试」「以本机开始同步」「取消」。已经在`.active`才收到`InitialSyncChange`（没确认就开始的、从备份恢复的设备）就重新比一次。
- 拿不到账号标识（没登录、iCloud云盘整个关着）不当成换号，保留已确认的标识用来判断换号；以后拿到了就补记确认标记。0.3.2及更早开着同步升级上来的设备按一直在同步处理。

**正常同步（R1）**：
- `MarkdownCore.ThreeWayMerge`合并本机、云端、基线三份「键→值」，设置和收藏共用：本机比基线、云端比基线，两边各自的改动都保留；同一个键两边都动过，以本机为准；两边已经相同的不动；没有基线时取并集，同一个键以云端为准，什么都不删。设置只比和默认值不一样的字段（云端没有的键按默认值算），改回默认值时写默认值、不删键；认不出的云端值当作没变。
- 收到`didChangeExternallyNotification`、本机改了设置或收藏、回到前台、开关选完，都整份合并一次，主线程上一次做完，不等文件索引、不等容器接上。正在把合并结果套到本机时，本机的改动不再触发合并。
- 收藏每条一个KVS键：`mdmde_fav_v2_`加规范路径身份（NFC、不区分大小写）的SHA-256前16字节，值含`path`、`folder`、`addedAt`。本机收藏存成条目（`MarkdownCore.FavoriteEntry`，键`mdmde_favoriteEntries_v2`：位置、是不是文件夹、收藏时间），按收藏时间从新到旧排，重新收藏就置顶，取消收藏删掉这个键；iCloud条目显示时再换算成本机路径。只同步专属iCloud容器里的收藏。
- 基线存在`UserDefaults`（设置、收藏各一份），换号、关同步时清空；清空以后第一次合并按并集。
- 同步的收藏最多800条，超出的只留本机，提示一次。
- 旧键`mdmde_synced_icloud_favorites_v1`、`mdmde_synced_icloud_favorite_folders_v1`不再读写、不迁移，新旧构建之间收藏不互通（测试期允许）。本机旧的路径数组和文件夹类型表启动时转成条目后删掉。

**换Apple账号**：收到`AccountChange`立刻处理并返回，不接着拉取或写入：清掉确认标记和基线；原先开着的自动关闭并提示一次（没看到就关了App的下次补上），原先关着的不提示；本机清掉旧账号的iCloud收藏。App没在运行时换的号，下次启动账号对不上，同样处理。

## 收藏

- **只在用户明确的操作里去掉**：取消收藏（含起始页长按「从个人收藏中移除」）；在App里删掉（含移除外部文件夹、同名替换掉的）；换号时清本机的iCloud收藏。在App里改名、移动跟着改。别的设备上去掉了、云端没了的，这台设备跟着去掉。**不因为找不到而自动清**：清错了推上云端会抹掉别的设备的收藏。
- 云端来的收藏不管本机有没有那个文件都进列表；顶级文件夹这台设备上还没有时，按`iCloud:<文件夹名>`换算。文件到了以后大小写对不上的，下一次合并换成本机文件的写法；判断「找得到」时不放宽大小写（否则同一条会出现两份只差大小写的）。
- **起始页**（`WindowModel.favoriteStatus(of:)`，判断在`MarkdownCore.FavoriteStatus`）：
  - 找得到的、等重新授权的外部文件夹：照常显示、照常打开。
  - iCloud还在连接：照常显示，点了提示稍候。容器刚接好、索引还没按新地址扫完（`isAwaitingICloudIndex`，比较`WorkspaceStore.indexedICloudDocumentsURL`）也算连接中，免得冷启动时先闪一下灰。
  - iCloud不可用：留着、灰着，点了提示不可用。
  - 别的都算找不到：灰着，点了提示找不到（iCloud里的说可能还没同步下来）。
  - 灰着的不开标签页，长按菜单只有「从个人收藏中移除」。灰色用`Color.secondary`（名称、图标、星标都是），和路径同色，不加深；图标不另画，按条目里记的是不是文件夹画（`folder.fill`、`doc.text`），找不到时也一样。旁白读出「找不到」「iCloud不可用」。
  - 提示遇到长文件名不缩短；收藏的副标题保留`Workspace/`、`iCloud/`、`iPhone/`等来源前缀。
- 只有起始页成列显示收藏。文件列表只在找得到的那一行画星标。

## 未验证

双真机文件同步、dataless文件和`.icloud`占位符按需下载、自动开启、关闭时`evictUbiquitousItem`回收、两台设备增删收藏、离线设备能否收到KVS删除（不可靠就改删除标记）、升级后第一次合并、800条上限、超时后点「以本机开始同步」之后系统发来`ServerChange`的情形、「文件」App里「iCloud云盘 › 斟酌」的本地化显示。
