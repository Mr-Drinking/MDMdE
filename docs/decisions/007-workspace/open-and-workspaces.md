# ADR-007 · 打开与工作区

[返回ADR-007](README.md)

## 工作区与分区

- 文件面板按来源分三节：**本地工作区**（App自己的`Documents/`，含其中的本地Git仓库）、**iCloud工作区**（专属iCloud容器，见[icloud-and-sync.md](icloud-and-sync.md)）、**我的iPhone/我的iPad**（用「打开文件夹…」原地挂上的外部文件夹和外部Git仓库；没有内容时隐藏）。
- 逻辑路径的第一段是根文件夹，带作用域前缀区分来源：本地不带前缀，iCloud是`iCloud:<名字>`，外部是`Device:<名字>`。前缀让本机、iCloud、外部同名的根永不撞名。
- `Documents/`和iCloud容器`Documents/`下的散文稿直接平铺在各自分区的顶级文件夹下方，逻辑路径是`<文件名>`、`iCloud:<文件名>`，不包虚拟文件夹。
- 根文件夹靠图标区分：Git仓库`folder.fill.badge.gearshape`（橙色），iCloud用自定义的`ICloudFolderIcon`，其余`folder`。文件树里当前标签页路径上的节点（根、各级父文件夹、当前文稿；分区标题除外）用浅灰行底高亮，当前文稿行不加粗。
- 文件夹只用系统选择器选一次，存书签。默认工作区放在App自己的文稿目录。
- 文件面板「＋」菜单只有「新建文稿」「新建文件夹」「导入文件…」「打开文件夹…」。

## 打开与导入（前置A）

- **「打开文件夹…」原地挂载**外部文件夹（含外部Git仓库和第三方文件提供器）。外部iCloud云盘里的文件夹不许原地挂（`ExternalICloudNotAllowedError.folder`），提示移进「iCloud云盘 › 斟酌」后再编辑。
- **单个文件**都走`WorkspaceStore.receiveIncomingFile`：
  - 已在工作区里（本地`Documents/`、已启用的iCloud容器、已挂的外部文件夹）且已索引的，原地打开，不复制。为此`Info.plist`的`LSSupportsOpeningDocumentsInPlace`保持`true`（否则从「文件」App打开工作区里的文件也会被系统拷进`Documents/Inbox`）。
  - 工作区外的（从「文件」App打开、文件面板「导入文件…」、别的App交来的拷贝、启动时`Documents/Inbox`里剩下的）一律拷贝导入再打开，原件不动。外部iCloud单文件也允许导入拷贝，没下载的先按需下载。非选择器触发的打开与收件箱交付会在目标目录协调区按命名规则（`stem.ext`及`stem N.ext`，NFC、不区分大小写，`ExternalDocumentRules.matchingCopyCandidates`）查找大小与SHA-256完全一致的普通文件（跳过符号链接、占位符、无标识或读不出的候选）；命中时核对文件标识与容器代次后直接复用打开并轻提示，不重复复制。文件面板「＋ › 导入文件…」（`fromPicker: true`）和长按「在此处… › 导入文件…」仍始终创建新副本。
  - 选中的地址恰好是索引里某个文件的链接时按该地址打开；工作区里有链接指向区外原件时，直接选区外原件仍导入副本。
  - 导入目标和新建共用`MarkdownCore.FileTreeCreateRules.toolbarDestination`：按「默认新建位置」放进对应的「斟酌笔记」，没有就放该位置的根目录；iCloud不可用时回落本地；专属容器关着时提示先打开iCloud云盘。长按菜单「在此处…」导入到指定目录的规则不变（可多选文件、可导入整个文件夹）。
- **收件箱拷贝**：只有系统放在`Documents/Inbox`里的拷贝算交付（`WorkspaceStore.isInboxItem`）：主窗口恢复标签页以后再处理启动残留，重复的系统回调只导入一次，拷贝成功后只清对应的`Inbox`文件和空收件箱。临时目录等别处交来的文件按普通的工作区外文件拷进来，来源保留。
- 导入的取名：NFC、去掉前导点，重名加序号；多个窗口同时导入时在目标目录的协调写入里取名、复制（或复用已一致的副本）；重扫后核对副本的路径和文件标识再打开，并提示实际位置（新拷贝提示「打开的是副本」，复用现有文件提示「已打开……中的现有副本」）。来源和目标涉及专属iCloud的各自核对容器；等下载期间容器切换就停下，已复制或待复用但确认不了的提示「已导入，未打开」。收件箱删除前在后台分块算正文摘要、同时核对交付和副本（含复用的现有副本）；没确认的交付记在本机，重启后不自动重复复制。
- **没有「外部文稿」这个概念了**：不再有独立单文件登记、`Device:外部文稿`分区和相关特判，保留目录名只剩`Inbox`。磁盘上旧的`Documents/外部文稿/`当普通本地根文件夹显示，不删。旧记录`Device:外部文稿/<子路径>`：有同名外部挂载的仍指向外部；没有的，本地文件在就改写成`外部文稿/<子路径>`，不在就按「找不到」处理。

## 外部文件夹

- **一定有书签**：挂载只有`WindowModel.mountFolder` → `WorkspaceStore.mountExternalFolder` → `ExternalFolderMounts.mount`一条路（起始页卡片、文件面板「＋」、底栏「更多」、⌘O、文件夹行的「重新选择…」、拖文件夹进文件面板、在「文件」App里用斟酌打开文件夹都走它）。先做书签（默认选项，再试`.minimalBookmark`），做不出就不挂、表不变：读不了的报读不了，读得了的报「斟酌无法记住“X”的位置。」（`ExternalFolderNotRememberableError`）。所以重开App时每个外部文件夹要么能用，要么留一行「暂时无法访问这个文件夹」等重新授权，不会悄悄没了。要加「先挂着、书签以后再补」一类的退路，先问作者。
- 刚做的书签解析不回来、而选的地址读得了：这次运行直接用它，下次启动那一行等重新授权。
- 重复挂同一个目录续用它的书签；替某个工作区重新授权换成新书签，ID不变。挂载后等扫描，列表和索引一起换上（新文件夹连内容一起出现）；卸载时先放掉安全作用域、马上从列表拿掉，索引随后跟上。
- 这些位置不挂：App自己的文稿目录、自己的iCloud容器、别的云盘。
- **取名**（`MarkdownCore.ExternalFolderNaming`）：系统给的显示名（`localizedName`）有且不全是空白就用它，否则用目录名；目录名是「File Provider Storage」叫「我的」加设备名（「我的iPhone」「我的iPad」，在`WorkspaceDisplayScope.sectionTitle`一处拼），「com~apple~CloudDocs」叫「iCloud云盘」，都没有叫「外部文件夹」。重名的按不区分大小写去重，后挂的加「 2」。
- 名字只在挂上、重新选的那一下取一次，存进挂载表，是逻辑路径`Device:<名字>/…`的第一段。不要在重新解析（`ExternalFolderMounts.reload`）时按新取法重取。已经挂着、存成「本地文件」的不改名；要换名就重新选一次那个文件夹，名字跟着选的文件夹走，改名报给上层，标签页、收藏、最近打开跟着迁，工作区ID不变。
- **系统限制，照现状**（作者定）：挂别的App的文件夹（如DJI Mimo）拿到的是那个App容器里的`Documents`，名字就显示「Documents」；挂整个「我的iPhone」只拿到文件提供器的存储目录，看不到各App的文件夹，也不加提示。系统没有公开接口拿到「文件」App显示的App名或那一节的内容（DTS答复，论坛700624、722881、797469、797476；FB19995901、FB19995978）。要改先问作者，不用系统内部接口，不读别的App容器里的文件。
- 「在“文件”中显示」「在“文件”中打开iCloud文件夹」用的`shareddocuments://`是Apple没写进文档的地址，作者接受这个依赖；系统哪天不认了就提示打不开，不会崩溃。

## 文件类型

- 声明能打开任何文本（`public.text`）和Markdown（`UTType.markdown`，iOS 27起系统自带`net.daringfireball.markdown`的声明，不用自己导入）。`.md`、`.markdown`是否都认，**未验证**。
- 非Markdown文件（SVG、图片、PDF等）用系统的全屏快速查看。系统没有直接唤起「预览」App的接口。
- 不用SwiftUI的`Document`/`DocumentGroup`：文件夹工作区加标签页不走`DocumentGroup`，每篇文稿仍是一个`UIDocument`（见[sessions-and-saving.md](sessions-and-saving.md)）。

## 路径的显示与输入

- 界面上展示的路径（起始页副标题、搜索结果、文稿统计「位置」、移动选择器、地址栏编辑态）带来源前缀：`Workspace/`、`iCloud/`、`iPhone/`或`iPad/`。地址栏平时的胶囊仍显示工作区内的相对路径。
- 地址栏输入接受这些前缀和别名（`工作区/`、`本地工作区/`、`iCloud工作区/`、`我的iPhone/`、`我的iPad/`、`本机/`、`外部/`），也可以省略前缀。`PathResolver.resolve`先按当前文稿所在上下文的相对路径匹配，再按前缀解析，所以名叫`iCloud`、`Workspace`的普通文件夹不会被前缀劫持。前缀只去掉一次：「iPhone/我的iPhone/a.md」落到叫「我的iPhone」的根文件夹里。
- 多个根下有同名文稿时，短地址先按设备分区查找；要指定根文件夹用完整地址。只写「我的iPhone/a.md」的歧义见[README.md](README.md)「未定」。
- 「设置 › 文件 › 拷贝路径」可选相对路径（默认，从所属根文件夹内部开始，不含根名）或绝对路径（带来源前缀）。
- 文件列表的选中是独立的高亮（`WindowModel.fileTreeHighlight`）：外接键盘的方向键只移动它，焦点在列表里按回车打开；点按一行照旧打开；当前文稿变了高亮回到当前文稿；焦点离开列表后高亮留在原处（同「文件」App的边栏）。文稿行显式挂`.selectionDisabled(false)`（文件夹行的`.selectionDisabled(true)`会连带子行）。
