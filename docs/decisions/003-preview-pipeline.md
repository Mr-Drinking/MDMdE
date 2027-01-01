# ADR-003 预览管线：WKWebView里的markdown-it（已验证）

[返回技术决策目录](../decisions.md)

只写现在有效的规则（`AGENTS.md`规则18）。整理前带日期的记录在`git show a987b8b:docs/decisions/003-preview-pipeline.md`，只供查证。

## 结论

- 预览是一个随包分发的网页：markdown-it加插件、MathJax、Mermaid、highlight.js、DOMPurify、github-markdown-css，渲染不联网。许可证见[ADR-009](009-license/dependencies.md)。
- 不用原生渲染：Mermaid需要浏览器的DOM；现有的原生渲染库都不支持内联HTML与脚注。
- **加粗、斜体、删除线能否生效照GitHub**，不照markdown-it。GitHub用的是cmark-gfm，停在CommonMark 0.29；markdown-it照0.31，把¥、℃、→这类符号也算标点，`价格**¥100**元`在它那里显示星号，GitHub上是粗体。`src/emphasis.mjs`换掉它的判断和配对，编辑区的`MarkdownCore`（`EmphasisRules`、`InlineParser`）是同一套：
  - 哪些字算标点是写死的一张表。GitHub的表停在旧版Unicode，后来新加的标点它不认，用系统或正则的`\p{P}`都对不上。
  - 扫`*`、`_`时当旁边的`~`不存在，扫`~`时照常看：`中**~~重点~~**中`生效，`中~~**“重点”**~~中`里的`**`不生效。
  - 单个的`~`也是删除线（作者定）：`工期3~5天，返工6~10天`会划掉「5天，返工6」，要原样显示就写成`\~`。一头一个、一头两个的不成对；三个以上连着的不是删除线。
  - 往回找开头时，找过没找到的下次不再往前找。GitHub记这一笔时不分「这一串能不能也当开头」，0.31分开记，`*`和`**`紧挨着混写时配对因此不同。
  - 对照用例由`scripts/gen-github-fixtures.mjs`向GitHub的接口取，编辑区和预览的测试共用。有意和GitHub不一样的列在脚本的`DIFFERENT`里。
- **`www.`开头的网址变成链接，照GitHub**（作者定）：前面得是行首、空格，或者`*`、`_`、`~`、`(`，还开着的方括号里不算；末尾的标点、多出来的右括号不算。`src/bare-links.mjs`和编辑区的`InlineParser`是同一套。
  - 和GitHub不同的一处：网址后面紧跟着中文标点时到标点为止，GitHub连后面的正文一起算进地址。
  - `http://`、`https://`开头的由linkify-it认，也到中文标点、全角符号为止；末尾的`*`、`_`、`~`和露出来的标点留给正文：`~~见 https://a.com/b.~~`。编辑区停在同一个字上，只有域名后面直接跟着符号的（`https://a.com**后`）和预览不一样。
  - `//a.com`这样没有协议的不算，和GitHub一样。
- **`> [!NOTE] 标题`画成带标题的提示块**（作者定），GitHub和编辑区当普通引用。
- **编辑区切块是照这里移植的**（`MarkdownCore.BlockParser`，[ADR-002](002-semantic-styling.md)）。升级markdown-it、改了`src/markdown.mjs`里块的认法，重新生成产物以后跑`BlockParityTests`，不过就跟着改。`links.js`多交出`MDLinks.md`、`MDLinks.createMarkdown`，只给测试用，后一个是格式栏的测试拿来换回markdown-it原来的强调规则的。
- **YAML头只认已闭合的**，规则见ADR-002「贴齐GitHub」。
- 滚动同步用「块级元素带源码行号、相邻标记之间插值」的做法。并排时哪一边带哪一边见[ADR-006](006-main-ui-tabs.md#预览与编辑区)。
- **样子照GitHub的Preview页**（作者定）：标题、颜色、代码、引用、表格用github-markdown-css原样的，不往编辑区或系统的样子靠，只换一两样会两头都不像。
  读起来的宽窄、大小跟设置走，和编辑区一样：字号、正文宽度、深浅色。例外是底色、汉字网格和列表缩进、中文不做斜体（[ADR-013](013-no-cjk-italic.md)），各见那一条。
- **代码块右上角有拷贝按钮**，照GitHub网页。只给Markdown认出的代码块（围栏的、缩进的）：公式、Mermaid、YAML头不给，文稿里用标签写的`<pre>`也不给，它能用`hidden`藏字，看到的和拷到的会不一样。拷的是页面上的代码，末尾的换行不带（贴进终端不会直接执行），换成勾停两秒，旁白报「已拷贝」。代码比这一块宽时，往左拖到底能露出按钮盖住的字。拷成富文本时不带按钮。
- **页面自己不铺底色**，露出网页视图的底色，和编辑区是同一个系统颜色：换深浅色、开纯黑背景、iPad窗口化时系统把深色底从纯黑抬成深灰，两边都一起变。代码块、表格、边框用半透明的灰，垫在哪种底色上都合适。
- 文末底下留的空：并排时和编辑区同一个数（`MarkdownCore.ReadingColumn.spaceAfterEnd`），一边滚到底，另一边也到底（文末是长表格时预览还差一截，见[已知问题](../known-issues.md#编辑器和预览)）；只看预览时留大半页，文末的短章节也滚得到顶。
- **正文宽度取整数个汉字**，摆在正中，离看得见的两边至少16px，最宽不超过设置里的「正文宽度」（`EditorPreferences.maxTextWidth`），和编辑区同一条规矩（[ADR-006](006-main-ui-tabs.md#预览与编辑区)「正文那一栏」，作者定）。列表缩进两个汉字，编号有三位数以上的，照这个列表里最长的编号加宽，仍是整数个字（几位由`preview.js`的`countDigits`数），列表里的字右边也齐。一个汉字多宽由`preview.js`的`measureHan`按字号量，摆在哪儿全由样式表算，换宽时不用等脚本。
- **中西文间距照编辑区**（作者定），源文件不动，不做「自动加空格」。编辑区的是系统排版加的，规则没有文档，逐个字符量过，只看相邻两个字：
  - 汉字、假名、全角的字母和数字，挨着字母、数字、`%`、`+`、`/`、`@`，和`¥`、`€`、`×`、`→`这类符号，加字号的12.5%。`(`只在前面加，`)`只在后面加。`#`、`$`、`=`、`<`、`>`、`,`、`.`、`-`、`:`、引号、emoji不加。
  - 「日」「月」挨着0到9只加4%，挨着别的不加；「了、弓、卜、丨、丫、卩、彡、彳」一律不加。它们两边留白大。
  - 链接、加粗这些标签不算隔开。行内代码、`<kbd>`整块当成一个西文字，不管里面写的是什么，间距留在底色外面，里面不加。公式、图片前后不加。
  - 系统的语言列表里没有中文、日文时，编辑区一处都不加，预览照加。
  - 不用WebKit自带的`text-autospace`，它的规则不同，链接、加粗的边上还会画错地方。判断和摆放在`Web/Preview/src/autospace.mjs`，两套规则结果一样的那些字才让WebKit自己加。
- 前端在`Web/Preview/`，App从包内的`dist/index.html`加载页面。构建和样例目录的约定见[ADR-007](007-workspace/code-conventions.md#预览前端)。改前端以前先读[维护注意事项](../../Web/Preview/README.md#维护注意事项)和[预览的坑](../pitfalls/preview-and-language-service.md)；回归在`Web/Preview/test/verify.mjs`，跑法见同一份README。

## 公式与图表

- **公式用MathJax 4**（`mathjax@4.1.3`），字体跟上游默认用NewCM，化学式另带mhchem的字形扩展。用第4版，图的是更全的数学符号（小写黑板体、西里尔字母等，第3版会退回系统字体）和与上游一致。
- 不用KaTeX：真机上试过，它对复杂的LaTeX环境、化学式（`\ce`）、紧接段落没有空行的`$$`块、`\(...\)`和`\[...\]`、部分紧挨中文的公式兼容不好。公式的各种写法由`markdown.mjs`的`mathPlugin`识别，认得比GitHub宽：`\(…\)`、`\[…\]`和紧挨中文的`中文$x$中文`，在GitHub上都不是公式；`\[1\]`在GitHub上显示成`[1]`，这里会变成公式。所以App自己插入的链接文字不写`\[`、`\]`（`AttachmentMarkup`）。
- **独占几行的公式**：`$$`、`\[`从行首开始，往下找头一个没转义的收尾，它后面到行尾没有别的字才算；还有字的（`$$E=mc^2$$ 是质能方程`）交给行内，照样是公式，后面的字留在正文里。不能只找在行尾的收尾，那样会一直吞到下一个公式。
- 编辑区认的公式和预览一样（[ADR-002](002-semantic-styling.md)）。改了`mathPlugin`，`MarkdownCore`的`BlockParser`（独占几行的）、`InlineParser`（夹在字里的）跟着改，用`scripts/gen-math-fixtures.mjs`重新取答案，两边的测试共用它。
- MathJax和Mermaid都只在文稿里用到时才加载，MathJax的扩展和字形也是用到哪块才从包里读哪块。能用哪些TeX扩展只看`src/mathjax.mjs`里的清单，构建脚本和预览页共用；自动加载和`\require`只放行随包分发的，不放行`texhtml`、`setoptions`。
- 公式的朗读靠隐藏的MathML，交给系统。MathJax自带的语音、盲文和公式浏览要另起Web Worker，关掉。
- Mermaid图放在卡片里按自然大小显示，比正文宽才缩小，不放大，也不另加按钮。打包时去掉ELK，见[ADR-009](009-license/dependencies.md#为什么不带elk)。
- 公式和图按源码缓存，单页画多少有上限（`MAX_MATH_ITEMS`、`MAX_MERMAID_ITEMS`）；数量多时先画视口附近的，其余滚到附近再画。
- 切换深浅色只重画Mermaid，不打断公式的渲染，做法见[预览的坑](../pitfalls/preview-and-language-service.md)。

## 标题锚点

- **规则同GitHub用的`github-slugger`**（`markdown.mjs`的`slugifyHeading`）：转小写；只留字母（Unicode的Alphabetic）、组合附加符号、十进制数字、连接标点（如`_`）、连字符和ASCII空格；空格逐个换成连字符，不合并、不去首尾。比如`# Q & A`是`q--a`，`# 第一章 · 总论`是`第一章--总论`，`# 🚀 Features`是`-features`。
- 同名标题顺延`-1`、`-2`，顺延出来的号和已有的撞了（`# a`、`# a-1`、`# a`）就接着往后数，第三个是`a-2`。
- 标题里的公式按源码算（`# 质能 $E=mc^2$`是`质能-emc2`），和GitHub一致（2026-12-25用GitHub的Markdown接口核对过）。
- **id加`user-content-`前缀**（同GitHub），文稿里的链接照常写`#slug`。不加的话，`# Links`、`# Images`、`# Name`这类标题的id会被DOMPurify删掉，`# content`又和外壳的`<article id="content">`撞名。
- 链接由`MDPreview.anchorTarget`解析：先找带前缀的标题（大小写不同也算），再在`#content`里找原样的`id`、`name`（脚注和原始HTML的锚点不加前缀）。`scrollToAnchor`滚过去；找不到时，空锚点和`#top`回到页首（同浏览器），其余不动。
- 解析和滚动只在`preview.js`做，App的桥接脚本对`#`链接只拦默认行为，原因见[预览的坑](../pitfalls/preview-and-language-service.md)。
- 解析规则、公式和标题锚点都在`src/markdown.mjs`，断链检查用的`links.js`和预览共用这一份（[ADR-004](004-language-service.md)）。

## 对不可信文稿设防

文稿可能来自别人，预览一律按不可信的内容处理。

- **两个来源**：预览外壳走`mdmde-preview://app/`，工作区里的图片和音视频走独立的`mdmde-asset://ws/`（`PreviewWebView.swift`的两个协议处理器）。
  - 资源路径解析符号链接后必须还在工作区根目录内，大小写要和磁盘一致（见[ADR-007](007-workspace/file-operations.md#文件名)），只放行图片和音视频扩展名；从iCloud下载到位的，发出去以前再核对一遍。
  - 资源的响应带`Content-Security-Policy: default-src 'none'; sandbox`。
  - `<base>`指向文稿所在目录，文稿里的图片、音视频写相对路径，`../`能正确解析，出不了根文件夹。
  - DOMPurify删掉它不认识的协议。只在链接上放行斟酌自己的四种地址（`Local://`、`iCloud://`、`External://`、`Settings://`，[ADR-004](004-language-service.md#指到哪里)），图片、音视频上的照删；大小写写错、少了斜杠的也放行，点了由App说出正确的写法。`obsidian://`这类的只剩文字，和GitHub一样。
- **导航**只放行外壳`index.html`的载入，其余一律取消并转交App处理链接（打开的规则见[ADR-008](008-minimum-os.md#编辑器里的链接)）。导航一开始就把就绪状态清掉，不会把正文送给跳走后的页面。
- **桥接**放进独立的`WKContentWorld.defaultClient`，页面里拿不到原生消息通道；只收主框架、外壳来源的消息。
- **长按链接**只给「打开链接」「拷贝链接」，指向别的文稿、设置的再给另一种打开方式（新标签页或当前标签页），页内锚点不出菜单；都不预取。
  打开、拷贝用文稿里原样写的地址，不用系统交来的那个（[坑](../pitfalls/preview-and-language-service.md)）。拷贝时只把汉字的编码解开，`%20`、`%23`留着，贴回文稿还是同一个链接。
- **默认不加载远程图片和音视频**（加载了，存放它们的网站就知道用户打开了这篇文稿）。放行哪些看设置里的「远程图片和媒体」，三档由作者定：「不加载」（默认）、「仅HTTPS」、「HTTPS与HTTP」。规则和内容安全策略在`MarkdownCore.RemoteMediaPolicy`。
  - 选了哪一档，所有文稿都照那一档直接生效。不逐篇询问，也不提示拦下了几个（作者不要多一个点「加载」的界面）；拦下的图片显示替代文字。
  - 选「HTTPS与HTTP」以后，别人的文稿一打开就能让预览向局域网里的设备发请求（比如`![](http://192.168.1.1/…)`）。文稿里没有脚本，读不到结果。网页视图的流量不要本地网络授权（[苹果的说明](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)，2026-12-22查），系统不会替用户拦，所以在设置里写明。
  - 这项设置只存本机，不随「同步设置与个人收藏」走：放宽的是这台设备的网络安全，每台各自决定。
  - 系统的App传输安全默认拦下`http:`，所以`project.yml`对网页内容放开了它（`NSAllowsArbitraryLoadsInWebContent`）。它写死在包里，不能跟着设置变：拦不拦`http:`只靠内容安全策略，`https:`的远程图片也不再受它对TLS的额外要求。App自己的网络请求不受影响。上架时要说明理由，见[ADR-009](009-license/compliance.md#上架前的待办)。
- **过滤**（`preview.js`的`PURIFY`）：DOMPurify禁用`style`属性、`autoplay`，去掉表单控件、`<iframe>`一类的嵌入内容和非任务列表的`<input>`。表格的列对齐markdown-it写成`style`，过滤以前改写成`align`属性，和GitHub的输出一样；文稿里用标签写的`style`照样去掉，`align`留着。公式和图的源码放在文本节点里过滤，不放进属性（值里有`-->`的属性会被删掉）；过滤以后才画成SVG，画出来的不再过滤，靠MathJax的`safe`扩展和Mermaid的`securityLevel: 'strict'`。

## 待办

在预览里点待办的方框，源码里对应的那一个字跟着改（作者定）。改动和在编辑区里打字一样：能在编辑区撤销，别的窗口跟着换，自动保存。

- **网页只报第几行、要改成什么样，改不改由会话定**（`DocumentSessionCore.setTask`）。桥接脚本把点按拦下来，方框不当场变；源码改好了才换过去（`MDPreview.setTask`），没改成就还是原来的样子。
- **网页上画着的就是此刻的正文才改。** 停笔260毫秒才重画，画也要时间，这期间行号可能已经对不上，照着改会改到别的待办，还会盖掉刚打的字。所以拿网页画的那份正文逐字比（不比`textRevision`，打字时它晚一拍才变）；新的一版发过去了、网页还没换上时，点到的是旧的那一版，靠第几遍（`renderSerial`）认出来。对不上就不改，重画以后再点。
- **改完不重画，只换那个方框。** 整页重画的话图要重新载入，还没画到的公式又收起来，正文会跳。
- 只读的（旧编码、冲突、断开、冻结）方框是灰的，点不了。用HTML标签自己写的方框对不上源码，也点不了。
- 哪几行有方框由网页认（`data-task`），`MarkdownCore.TaskList`只在那一行里找它的位置。两边共用一张用例表`Web/Preview/test/tasks.json`。
- 方框外面包一层`<label>`多接一圈点按，上下不碰到相邻的两项（`extra.css`）。

## 换文稿和阅读位置

- **换没换文稿看会话，不看路径**（`GFMPreviewWebView.documentIdentity`）。同一个会话仅改大小写或Unicode规范化形式时只更新路径，不清阅读位置、不当成新文稿重排、不复位崩溃提示，换了会话才清。
- 同一个会话的基地址变了（比如所在文件夹只改了大小写），保留阅读位置重排一次：只换`<base>`不会让WebKit重新请求已经解析过的图片和视频。
- **起始行用到时再取**：`initialLine`是闭包，建好预览、外壳加载好、换了文稿时才调用，取会话的`previewStartLine(for:)`：这个窗口在仅预览里滚到、跳到的那一行（和编辑区的位置一起存盘，重开App接着看），没有就按编辑区停的那一行（不新建编辑器）。提前在`.onChange`里算好会晚一帧，见[Swift与系统接口的坑](../pitfalls/swift-and-system-apis.md)。
- 同一个网页换成另一篇，字换上以前上面还是前一篇：原生盖一层底色，画好了再露出来（`DocumentTabView`）；这期间网页报来的滚动也是前一篇的，不收（`shownDocumentIdentity`）。
- **正文也是用到时再取**：`markdown`是闭包，绑着那一刻的会话，判定要渲染时（正文版本`textRevision`变了、换了文稿、外壳重新载入）才取一次。不能把全文存成视图的属性，顶栏一缩放SwiftUI就要拿新旧两份全文比，见[Swift与系统接口的坑](../pitfalls/swift-and-system-apis.md)。
- 外部移动以后，旧页的相对链接仍以原文稿目录为基准，打开新位置时按新会话重建预览（见[ADR-007](007-workspace/sessions-and-saving.md#外部移动与文件变化通道)）。

## 重画

停笔260毫秒后，改过的正文整篇重画一遍。网页换字和排版是一口气做完的，开始了停不下来：11万字约0.1秒，108万字约1秒（iPhone模拟器）。

- **同一篇同一时刻只画一遍**（`GFMPreviewWebView.Coordinator.updateIfNeeded`）。画的途中又改了，先不发给网页；这一遍到了屏幕上，再取那一刻的正文画，中间几版不画。画完拿正文版本比一次就知道要不要再画，不另记「还有一版等着」。
- **只等字，不等公式和图**：它们慢，来了新的一版要让路。
- 正在画的那一遍不能挡住别的：

| 情况 | 怎么办 |
| --- | --- |
| 换了文稿 | 不等，马上画新的一篇 |
| 网页重新载入、进程没了 | 正在画的作废，载入好了从头画 |
| 脚本出错 | 也算画完，下一版照常画 |
| 网页看不见（拆下来了、窗口在后台） | 到不了屏幕上，不等，字换上就算画完 |

## 网页进程没了

- 自动重新载入，按终止前的源码行号恢复，不按像素。从大纲跳过去、跟着编辑区滚过去的也算，不只是用手滚到的。
- **接连没了两次就停下**，出横幅让用户点「重新载入」（`MarkdownCore.PreviewCrashLimit`），不然会一直重载、反复白屏。停下以后网页是空的：不再算画好，总览的缩略图不能照着拍；也不会再画了，从总览、侧滑回到这一页时不等它（`WorkspaceScreen.stoppedPreview`）。横幅只看停没停下（`hasStopped`）：从头数了就收；改设置引起的重新载入，画好了才收。
- **画好了不算过去，画好以后撑过30秒才算**：图片是字、公式和图都画好以后才解码的，图太多的文稿画完才超出内存。从重新载入后头一次画好算起，并排打字时一遍遍重画不往后推。只自动载入一次、撑过30秒从头数，都照WebKit自己的做法（`WebPageProxy.cpp`，它从载入完成算起）。
- **看不见时不重新载入，回到前台再来**（WebKit自己也这样）：后台里的网页常被系统收走，当场载入多半又被收走，iPad上藏着的窗口还会一直载入下去。系统的回调不说原因，所以在后台没了的一概不算文稿的问题。
- **从头数**：换了文稿、用户点了「重新载入」、关掉预览再打开（网页是新建的）、回到前台。已经停下的，回到前台不自己再试，等用户点；改「远程图片和媒体」也会重新载入，但不从头数，画好以后要再撑过30秒。
- 管不到的：图片来得特别慢（外接盘、不让缓存的远程图片），画好30多秒以后才超出内存的，仍会隔一阵重来一次。

## JIT与传正文

- **自定义协议的页面有JIT**，真机上量过（iPhone 13 mini，iOS 27.3测试版，[实验06](../../spikes/06-device-bench/README.md)）；App内的JSContext没有。没有JIT时，长文和图表都明显变慢。
- 预览不导航到`http://`，也不用`http://`作基址，否则可能丢掉JIT。依据是Safari 27.0对应的WebKit源码（标签`WebKit-7625.1.29`，2026-12-22查）：「增强安全」启发式（`EnhancedSecurityHeuristicsEnabled`）在苹果平台默认打开，主框架导航到非本机的`http:`地址时，页面换到不带JIT的进程，和`WKWebpagePreferences.securityRestrictionMode`设成`.maximizeCompatibility`是同一套机制。自定义协议不触发，注册了`WKURLSchemeHandler`的协议还算安全上下文。没查到苹果公开说明对哪类页面停用JIT。图片和音视频走`http:`不是导航，不触发；主框架真的导航到`http`网页没测，预览也用不到。
- 正文经`callAsyncJavaScript`的参数传进页面，不拼进脚本。长文传得慢的话，备选是iOS 27起的`WKUserContentController.addBuffer(_:name:to:)`，把一块数据直接挂到页面的`window.webkit.buffers.<name>`上（未试）。

## 未验证

- 视频拖动、网页进程终止后的恢复在真机上通过，但那是实验06自己的协议处理器，只跑过iPhone 13 mini（iPad不单独跑，见`docs/roadmap.md`）。正式工程分成两个来源，不带结尾的分段请求每次有上限，还会按需下载iCloud里的文件，这些在真机上没验证。音频没单独测。
- 正式工程的预览在真机上：导航拦截、桥接隔离和过滤；点标题锚点和脚注；切换深浅色；换文稿时的起始行，外部移动以后的旧页。
- 图太多的文稿在真机上是不是一两次后就停下（模拟器的网页没有内存上限，只能自己杀掉进程来试）；App从挂起恢复时，「网页没了」的回调和回到前台的通知谁先到（iOS 27.3模拟器上先说没了，代码两种次序都管）。
- 选「HTTPS与HTTP」以后，真机上`http:`的图片和音视频能不能加载；局域网里的地址是不是真的不弹本地网络授权。
- MathJax 4在真机上的外观、长文里视口外公式的补渲染、VoiceOver朗读。
