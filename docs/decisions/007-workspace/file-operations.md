# ADR-007 · 文件操作

[返回ADR-007](README.md)

## 先关稿再动文件

- 删除、移动（含剪切后粘贴、同名时选替换）、拷贝替换、改名、生成副本、挪到本地或iCloud根目录、移除外部文件夹、关闭iCloud云盘，都先经`DocumentSessionPool.withClosedDocuments`把路径及其子路径下的会话存好、关掉（关的期间会话仍留在池里，界面不会另开一个），再经`NSFileCoordinator`动文件。
- 等里面的稿存完关掉的时候，外部文件夹可能换了名字，同一个名字已经是别的文件夹的。关完再比一次地址（`SessionPool.withClosedDocuments`），变了就报位置已改变、不做。移除外部文件夹按ID认，名字顺移了就按新名字再关一遍，不会移除错。
- 应用内的移动、改名、拷贝照旧跟随文稿：先存好再动，存不进（冲突、只读、iCloud不可用等）就挡下。不做「带着存不进的更改一起搬」（作者定）。
- 拷贝、共享之前先存盘（`flushSaves(under:)`）。
- 被开着的文稿挡住时（存不进、有冲突没处理、原件已删还有更改、iCloud不可用时锁住），这时还没动任何文件。报错带上挡住的那一篇和原因（`FileOperationBlocked.unsaved(path:reason:)`，原因就是补救框用的`PendingUnsavedClose.Reason`；操作的是文件夹时指里面那一篇），提示按原因各说一句，单纯的冲突不说成存不进。
- 这类提示框上有「打开文稿」（`WindowModel.openBlockingDocument`）：本窗口已经开着它就切过去；没有的话，当前页是空的起始页（`BrowserTab.isEmptyStartPage`：停在起始页、没有后退记录）就在这一页打开，否则新开一个标签页。打开的是池里那个会话，带着没存的字、横幅和冲突提示，不从磁盘重读；会话没了而文件还在就按平常打开，文件也没了提示找不到。设置页开着先收起。不看「从文件列表打开文稿时」的设置。首次拷贝或共享失败时也给这个按钮，提示不顶掉同时出现的其他错误。
- 一批移动、拷贝、永久删除中途出错时，做完的部分照常改标签页路径、关掉被替换或删除的，再报错（`PartialFileOperationError`）。
- 文件操作后的递归扫描在后台跑。

## 删除

- 首次确认和永久删除的确认都绑定当次请求、逐项磁盘身份与云端连接代次。第二次只问未能移到「最近删除」的原目标。按钮不读取后来弹出的请求。
- 重扫时复核提问的目标，即使路径集合没变也可能换了文件。执行前、关稿后、移到「最近删除」前和永久删除的协调区内再核对。只有同一会话在写协调里记录的保存前后身份能解释关稿时的原子替换。认不出就停止，重新发起删除。
- 移到「最近删除」在后台直接调`trashItem`，外面不包`.forDeleting`协调：主线程持着`.forDeleting`等`trashItem`时，系统在另一条队列协调移动、等同一个文件，会死锁（iOS 27.2、27.3模拟器都复现）。永久删除单独走`.forDeleting`。真机和第三方提供器**未验证**。

## 同名

- 移动和粘贴遇到同名项目时问替换、保留两者还是跳过。替换前先存好、关掉目标文稿；移进「最近删除」失败就停止替换，保留原件和标签页。
- 替换按磁盘上的真实文件名关闭对应的会话与标签页。

## 文件名

- **大小写**：iOS真机内置APFS区分大小写，模拟器（macOS）、多数外接盘和SMB不区分，iCloud云盘在同步层按不区分大小写判重。统一口径：
  - 保留大小写；写操作（新建、改名、导入、移动、粘贴、附件取名）按同目录不区分大小写判重（`MarkdownCore.FileNameCollisionRules`、`ExternalDocumentRules.uniqueName`），不在真机上造出只差大小写的同名项。协调建文件、目录时在锁里复查大小写冲突；批内替换也拦大小写撞名。
  - 只改大小写的重命名放行；外接盘或第三方提供器拒绝原地改名时经临时名两步改名，失败回滚。iCloud云盘上的表现**未验证**。
  - 扫描索引、会话池和已有目录按精确大小写保留，不统一转小写。判断两个URL是不是同一个文件或父子目录用`URLResourceKey.fileResourceIdentifierKey`。
  - 读与引用严格对齐磁盘真实大小写：预览媒体（`WorkspaceAssetSchemeHandler`）和文稿内链接跳转（`MarkdownCore.LocalLinkMatch`）严格校验，免得在模拟器上掩盖真机和GitHub上会断的链接；链接只差大小写时弹窗提示真实文稿、可直接打开，不引导新建撞名文件。地址栏和搜索先精确、后不区分大小写兜底。
  - 以后接链接语言服务，宿主的`stat`也要逐段核对真实大小写；接libgit2时注意模拟器探测到`core.ignorecase = true`，真机是`false`。
- **NFC与路径身份**：NFC与大小写判断集中在`MarkdownCore.PathIdentity`，口径不变（保留磁盘精确大小写，写盘判重和收藏同步按不区分大小写的NFC规范身份比较，仅大小写/NFC写法变化由`PathIdentity.isCaseOrNFCOnlyChange`识别）。`WorkspaceStore.volumeSupportsCaseSensitiveNames(at:)`封装`volumeSupportsCaseSensitiveNamesKey`探测（iCloud容器与第三方文件提供器上的返回值**未验证**）。新建和改名统一NFC规范化。
- **不许出现的字符**只有Unicode一般类别Cc的控制符（U+0000–001F、U+007F–009F）和各种换行（含U+2028、U+2029）；Cf格式字符全部放行（零宽连接符组合的表情、带U+200C的波斯文等），和APFS、Finder一致。判断只在`MarkdownCore.FileNameCollisionRules.isDisallowedControlScalar`一处，文件和文件夹名、附件文件夹名、附件名、冲突副本里的设备名都调它。双向控制符和只由零宽字符组成的名字有意不拦。
- 不许把含`.git`的文件夹移入、拷贝或导入iCloud（见[icloud-and-sync.md](icloud-and-sync.md)）。

## 附件

- 粘贴、拖进文稿的图片放进附件文件夹，位置和文件夹名每个根文件夹各自设置（设置 › 附件），规则在`MarkdownCore.AssetFolderRules`：
  - 就近（默认）：从文稿所在文件夹往上找到根，用最近的一个，没有就在文稿旁边新建。统一：从根往下找，用最上层的一个，没有就在根里新建。
  - 文件夹名默认`assets`，不许空、不许带`/`和`:`、不许以`.`开头。查找时不区分大小写复用已有目录，写进文稿的是磁盘上的真实目录名。插进文稿的是相对链接，空格、括号等转成百分号编码。
  - 设置存在App里（每台设备各设一次），不往用户的文件夹写配置。文档目录、iCloud容器里的根按文件夹名记（每次启动拿到新ID），改名跟着走；别的根按ID记。根目录本身也可以设，系统保留名`Inbox`不许用。
- 优先存剪贴板给的原始数据（GIF、HEIC、JPEG、PNG）。同一秒收到多张图加序号。附件写入统一进一个`NSFileCoordinator`写块，不嵌套。附件文件夹不连上级一起建：等的时候整个文件夹被挪走的，不在原址再造一个。
- **存附件要等文件夹，等的时候照常能写。** 链接插在粘贴的地方：位置从粘贴那一刻记起，跟着前面的增删走（`MarkdownCore.PastePlace`）。粘贴时选中的字没再动过才换掉；用户又选了别处、接着写的，什么都不换、光标不动。正用输入法组字就等组完。连着粘贴几次按先后排开。拖进来的插在放手的位置。
- **图片和链接一起进去，不然就说一声。** 关稿、改名、移动先等开始存了的附件连同链接进正文，再锁编辑器；修剪跳过这样的会话。图片还没读出来就关了的不等它，提示没粘贴。存好了却插不进去的（这时来了冲突、iCloud冻结），提示图片在附件文件夹里。
- 粘贴的内容同时有文字和图片时文字优先（Numbers、Excel拷单元格会附带一张图）；文字只是一个网址时仍存图（网页上拷图片会附带地址）。规则在`MarkdownCore.PasteContentRule`。
- 这一版只管图片。视频、音频、PDF以后再做（视频要后台拷贝、显示进度）。
- **图片格式**（设置 › 附件 › 图片格式，全局）：原图（默认）、PNG、HEIF（`MarkdownCore.ImagePasteFormat`）。
  - 只转换静态位图，经`ImageTranscodeGate`串行在后台转（防多张大图并发吃光内存）。主帧按`CGImageSourceGetPrimaryImageIndex`取。动图、多帧、多页、ICO、SVG和本来就是目标格式的保留原图不重编码；多类型剪贴板优先按目标格式取原始类型。
  - 永远保留原图的全部元数据（EXIF、GPS、XMP、DPI、ICC、HDR GainMap等）。PNG用`CGImageDestinationAddImageFromSource`无损编码；EXIF方向2–8时按矩阵无损转正像素、方向归一为1，保留位深、色域和透明通道。HEIF存为`.heic`并保留GainMap。
  - 不加TIFF：ImageIO写PNG和TIFF都会静默丢掉HDR GainMap，设置说明里写明。
  - 转码后去掉原文件名里旧的图片扩展名（`AttachmentMarkup.fileName`），不生成`IMG_0001.HEIC.png`。预览白名单放行`.heif`、`.tif`、`.tiff`。
- 粘贴或拖入图片后，光标停在第一张图`![](…)`的`[]`里（`PasteContentRule.combinedPaste`）；粘贴纯文本或非图片不挪光标。编辑器关闭智能插删空格（`smartInsertDeleteType = .no`）。
- 真机上从照片库拷贝、文稿内拖放文字、HDR照片转码**未验证**。

## 剪贴板

- 关闭行号（写作模式）时默认复制富文本：同时放干净的语义HTML和纯文本源码，粘贴到备忘录、邮件等直接保留格式。开启行号（源码模式）时默认复制Markdown源码。编辑菜单和导出里提供另一方向的显式拷贝。
- 富文本HTML由纯Swift的`MarkdownCore.RichTextHTMLRenderer`同步生成，不拷KaTeX渲染出的双份DOM（粘贴后会重复、版面乱），公式以源码形式保留。
- 在预览里选中复制，得到WKWebView自带的富文本。深色模式下从预览复制出去的文字会不会带着浅色，**未验证**。
- 剪贴板和拖入的代码在`ClipboardModule`（ADR-012）。
