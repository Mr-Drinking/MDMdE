# 已知的坑 · 预览与语言服务（JavaScript）

[返回目录](../pitfalls.md)

- Node的模块URL里空格和中文会转义，构建与验证脚本定位目录要用`fileURLToPath`。esbuild的`metafile.outputs`以`absWorkingDir`为基准，临时重建时要先把工作目录和临时目录都解析为真实绝对路径，再按工作目录还原输出键、相对当次输出目录生成声明里的文件名（`Web/Preview/build.mjs`，Node 26、macOS）。不区分大小写的卷上，只改文件名大小写仍能按原路径打开。`--check`要比对目录项的实际拼写。
- Node 26在macOS上会照原样返回相对的`TMPDIR`。若把相对的输出路径交给esbuild，它按工作目录写，Node却按启动目录读和清理。带`--preserve-symlinks-main`启动时，入口路径也可能保留软链接。测试服务要用解析后的资源根目录核对请求边界。
- 网页停在最顶时，顶栏后面的虚化照样画着：顶上的留白是网页里的`padding`，系统只看到滚动视图的内容钻在顶栏底下，不知道那一截是空的（编辑区的留白在`contentInset`里，停在最顶时没有虚化）。
  虚化往下渐隐约20点，第一行离顶栏4点时，大标题的上沿整个糊掉；从16点开始排就和没有虚化时一样（iOS 27.3 模拟器，逐行比过）。
- 深色的线和底是半透明的，叠两层就更亮。`border-collapse: collapse`时相邻两格各画一遍边框，表格里面的线比外框亮；单元格和它那一行都有底色时，那一格也更亮。
  所以表格不合并边框，每条线只归一格画（`extra.css`），`test/verify.mjs`第2d节按画出来的颜色核对。
- WebKit滚动时舍掉小数：`scrollTo(0, 599.9999)`停在599。照行号换算回来的位置先取最近的整数，不然离开一页再回来会挪一个像素。
- 一个汉字多宽不能拿 `1em`、`1ic` 当，它们都等于字号；系统字体的汉字 17px 时排出来是 16.85px。用画布的 `measureText` 量，和排出来的差不到 0.001px
  （`preview.js` 的 `measureHan`）。和编辑区有两处不同：标点在网页里正好占一格，行末的也是；21px 起网页里的汉字更宽，21px 是 20.76，编辑区 20.05（iOS 27.3 模拟器）。
- WebKit 自带的中西文间距（`text-autospace`）在行内元素的边上画错地方：它只在碰到闭标签时才算交界，又把宽度记在开标签上（`InlineItemsBuilder::computeInlineBoxBoundaryTextSpacings`），
  「看`<a>`Swift`</a>`的」后面那一处就画到了链接前面。只量总宽看不出来，要逐字量位置。排过以后再关掉，原来的间距还留着，要比较得重新放一遍内容。
- 自己往字中间放间距（`src/autospace.mjs`）用空元素的边距。别的写法都试过（iOS 27.3 模拟器）：
  - 伪元素里放空格，断行最准，可旁白把零散的字连成一句时遇到伪元素就断开（`AXStitchUtilities.cpp`），一句话要分好几次念。
  - 给前一个字加 `letter-spacing`，得把那个字单独拆出来，链接「GitHub」会念成「GitHu」「b」两个。链接里的字拆开以后旁白不会再连，非拆不可时外面套一层 `role="text"`。
  - 删除线、下划线只画在字上，不画在空元素上，会在每处断开。所以这些字和链接（按住、指着时有下划线）里改用前一个字的 `letter-spacing`。
  - 边距落在行尾不会自己消失：一行汉字正好排满、后面接着链接时，最后一个字被挤到下一行。所以正文那一栏右边多留八分之一个字，有边、有底色、铺满一栏的块再收回去（`extra.css`）。
    新加这样的块要一起收，不然右边比代码块、标题的横线多出两个像素。量正文宽度时也要减掉这一份。
  - 间距两边的字拆成了几个节点，外面是弹性布局时每个节点各成一栏，提示块的标题就这样裂开过。所以拆开的字先整段套一层 `<span>`。
- DOMPurify 会删掉值里含 `-->` 的 HTML 属性：Mermaid 源码不能放进属性。
- DOMPurify 也会删掉它不认识的协议，图片的`src`、链接的`href`都删：预览里的图片、音视频用相对路径，靠 `<base>` 解析。
  要在链接上放行某一种，用`uponSanitizeAttribute`钩子只留`<a>`、`<area>`的`href`（`preview.js`）；`ALLOWED_URI_REGEXP`连`src`、`poster`一起管，不能用它。钩子留下的是原来的值，前后的空白要自己去掉。
- markdown-it 把`协议://`后面当成主机名拆开再拼：开头的`@`、整个括着的方括号会丢掉，`iCloud://[归档]/甲.md`成了`iCloud://归档/甲.md`，指到另一个文件夹。斟酌自己的地址不拆，只做百分号编码（`markdown.mjs`的`appAddresses`）。
- Mermaid 自带的 `mermaid.min.js` 打包了 Eclipse ELK（EPL），不要直接复制进 `dist/`。预览页从 ESM 入口自己打包并去掉 ELK
  （`Web/Preview/build.mjs` 的 `noElk`）；升级 Mermaid 后构建报这一步的错，是它注册排版器的写法变了。
- MathJax 4 的字形和扩展按需加载：用 `tex2svgPromise`，同步的 `tex2svg` 遇到没加载的部分会抛出「重试」。新加 TeX 扩展要同时进
  `Web/Preview/src/mathjax.mjs` 的清单，否则不会打进包、也不放行。MathJax 文件里的字形按原字体的许可证另列（NewCM 是 GFL，
  部分符号取自 AMS msam10，是 OFL）；升级 MathJax 要先核对新版本的字形来源，再改 `scripts/third-party-notices.mjs` 的 `GLYPHS_IN`；
  还要查复制的文件里嵌了哪些别的 npm 包（找别人的版权注释，比如 mhchem 扩展里的 mhchemparser），再改 `EMBEDDED_IN`，不改就构建失败（ADR-009）。
- 预览页设置 `<base>` 之后，`#锚点` 链接会解析到别处，要由脚本接管。解析和滚动只在 `preview.js`（`anchorTarget`、`scrollToAnchor`）做；
  App 里桥接脚本对 `#` 链接只拦默认行为，两边都滚会抢同一段平滑滚动。桥接脚本在 `.defaultClient` 世界，拿不到 `.page` 世界的 `window.MDPreview`。
- 长按菜单给的`linkURL`、网页里的`a.href`都是解析过的：照`<base>`补全，多出来的`../`被吞掉，协议转成小写（`iCloud://`成了`icloud://`）；原生拿到的还比`a.href`多编几个字（`|`、`[`、落单的`%`）。
  要文稿里原样写的，在网页里照地址找回那个`<a>`，读`getAttribute('href')`（桥接脚本的`linkAt`）。几个链接解析以后一样时取刚按着的那个；旁白打开菜单没有按，取头一个。
- DOMPurify 默认删掉值和 `document`、`<form>` 的属性同名的 `id`、`name`（`links`、`images`、`name`、`title` 等，防 DOM Clobbering）。
  标题 id 因此加 `user-content-` 前缀（同 GitHub），也免得 `# content` 和外壳的 `<article id="content">` 撞名；链接里照常写不带前缀的 `#slug`。
- `mermaid.initialize` 改的是全局配置，Mermaid 画图途中还会反复读它：`initialize` 要和 `render` 放在同一个串行任务里，
  否则画到一半换深浅色，排着队的图会按新主题画、却存进旧主题的缓存键。换深浅色时不要递增 `renderGeneration`：
  会打断正在进行的公式渲染、断开屏外公式的按需渲染，`render()` 也会提前返回、漏发 `rendered`。Mermaid 另按「轮」计数（`startMermaidRender`）。
- App 里预览的滚动位置由 `PreviewWebView.swift` 注入 `.defaultClient` 世界的桥接脚本上报；`Web/Preview/src/preview.js` 自己的 `scroll` 监听在 App 里不装
  （页面世界拿不到原生的消息处理器，只给演示页用）。改上报逻辑改桥接脚本；两个世界共用 DOM，程序滚动的「不回报」窗口放在 `dataset.ignoreScrollUntil` 上。
- 取消等着 `callAsyncJavaScript` 的任务，只是不再管它，已经发给网页的照样执行；网页里换字和排版是一口气做完的，也没法半路停下。
  连着发就排成队：108 万字连着停 6 次笔，最后一版晚 4.1 秒才出来，同一时刻只画一遍以后是 0.9 秒（iPhone 18 Pro Max 模拟器）。要少画就别发，不能指望取消。
- 网页看不见时（从窗口拆下来、App 在后台）`requestAnimationFrame` 不触发，等它的 `callAsyncJavaScript` 不会返回，等的时候网页视图也一直被留着：
  关掉预览正好撞上，整个网页就再也放不掉。等上屏用 `reachScreen`，它看不见时不等。
- 网页进程没了时，还没返回的 `callAsyncJavaScript` 都以错误返回，比 `webViewWebContentProcessDidTerminate` 还早，错误码是「返回值类型不支持」，看不出是进程没了。
  重新载入时，旧页面上还等着的则不会马上返回，要等网页里垃圾回收。所以不看错误码、不等它，重新载入时取消掉（`cancelPendingRender`；WebKit 源码，27.3 SDK 对应的标签 `WebKit-7626.1.17.10.5`）。
- 等一个没人引用、一直不兑现的 promise，它会被网页当垃圾回收，`callAsyncJavaScript` 带着错误返回，看着像等到了。用例里造「一直画不完」的图，要把 `resolve` 存到 `window` 上（iOS 27.3 模拟器）。
- 网页报 `rendered`（字、公式和图都排好了）不等于撑住了：图片这以后才解码，图太多的文稿是画完才超出内存、被系统收走的。不能拿它清崩溃次数（ADR-003「网页进程没了」）。
- 透明的网页视图（`isOpaque = false`）滚动条一律是黑的：WebKit只替不透明的按页面背景挑黑白，透明的当成浅色背景，深色页面上就看不见。
  `scrollView.indicatorStyle`设成`.default`等于交还给它挑，还是黑的，要按深浅色写明`.white`、`.black`，并在`UITraitUserInterfaceStyle`变化时重设
  （`PreviewWebView.swift`的`updateIndicatorStyle`，iOS 27.3模拟器）。页面里的代码块、宽表格、公式各有自己的滚动视图，跟着系统深浅色走，不用管。
- iPad上窗口不占满屏幕时，系统把深色的`systemBackground`从纯黑抬成`#1C1C1E`（`userInterfaceLevel`变成`elevated`）。网页里问不到这个，样式表写死黑色，预览就和旁边的编辑区差一块。
  所以页面不铺底色，露出网页视图的底色；代码块、边框也用半透明的灰（`extra.css`）。测试里用`traitOverrides.userInterfaceLevel = .elevated`造得出来。
- App传输安全不拦本机地址：预览里`http://127.0.0.1`的图片，去掉`project.yml`里的`NSAllowsArbitraryLoadsInWebContent`照样能加载，换成真实域名才被拦（iOS 27.3模拟器）。
  用本机服务写的用例证明不了这一项有没有用，所以`PreviewTabTests`另外直接核对`Info.plist`。手动对照时要先清掉App的WebKit缓存，否则上一轮加载过的图会从缓存里出来，看着像没拦。
- 改 markdown-it 判断强调的规则，换`md.utils`里的`isPunctChar`没用：`StateInline.scanDelims`直接调模块里的函数。要换成`md.inline.State`的子类、重写`scanDelims`，
  它挂在每个实例上，不影响别的实例（15.0.3，`Web/Preview/src/emphasis.mjs`）。配对在`ruler2`的`balance_pairs`里，要一起换：只换`scanDelims`，配上谁还是照CommonMark 0.31。脚注、任务列表、提示块、YAML头这几个插件自己不判断标点。
- linkify-it 6起`fuzzyLink`默认关着，`www.`开头的不变成链接。打开它，`a.com`这样光写域名的也会变，GitHub不会；所以另写了一条行内规则（`Web/Preview/src/bare-links.mjs`）。
  markdown-it取字的规则一口气取到下一个标记，夹在中间的`www.`轮不到别的规则看，要让它在那里停一下。
- 语言服务用的 Markdown 解析器必须识别 YAML 头，否则它会被当成二级标题。
- `vscode-markdown-languageservice`（0.5.0）的断链检查用正则找链接，只管 CommonMark：正文里的`write[s]`、脚注`[^1]`、YAML 头里的列表都报成断链。
  App 的断链检查不用它，用预览的解析（[ADR-004](../decisions/004-language-service.md)）。
- markdown-it 的行内记号不带位置，表格单元格的`inline`连行号都没有（`map`是空的），行内脚注`^[…]`的字还会挪到文末。要知道链接写在哪儿，在规则认出它的时候记下
  它是这一段内容的第几个字，再换算回源码（`Web/Preview/src/links.mjs`）。只拿原文去找会指错：一样的字可能先在代码、图片、别的链接里出现。跨行的链接，源码的行首多出缩进和引用的`>`；表格里的竖线，源码写的是`\|`。
- `JSContext`里没有`URL`、`TextDecoder`、`setTimeout`、`structuredClone`、`performance`，有`console`、`Intl`、`Promise`和`\p{…}`正则（macOS 27上试的，iOS 上没逐个试）。
  能限制执行时间的`JSContextGroupSetExecutionTimeLimit`是私有接口，不能用。
- 构建脚本里不带语言环境参数的 `localeCompare`（`Intl.Collator()` 同此）跟着 `LC_ALL`、`LANG` 走：丹麦语环境把 `aa` 排在 `z` 后面。
  要在别的机器上重新生成也一字不差的文件（第三方声明），排序固定写 `'en'`（`scripts/third-party-notices.mjs` 的 `compareComponents`）。
- 判断「是不是直接运行本文件」要比真实路径：主模块的 `import.meta.url` 是解析过链接的路径，`process.argv[1]` 没解析。macOS 的 `/tmp`、`/var` 本身是链接，
  `node /tmp/x.mjs` 时 `path.resolve(process.argv[1])` 是 `/tmp/x.mjs`，`import.meta.url` 是 `/private/tmp/x.mjs`，两者对不上，入口就悄悄不执行
  （Node 26 实测）。用 `fs.realpathSync(process.argv[1])` 去比（`scripts/third-party-notices.mjs` 的 `isMain`）。
- MPL-2.0 标准全文自带 Exhibit B 的模板，正文好几处也写着「Incompatible With Secondary Licenses」：按关键词查 Exhibit B，凡附了标准全文的包都会被误拦（[ADR-009](../decisions/009-license/notices.md#构建时拦什么)）。
- 拿GitHub的Markdown接口（`POST https://api.github.com/markdown`）核对渲染，要传`mode: gfm`。`markdown`模式不渲染提示块、任务列表和公式，标准写法也原样返回，会误当成GitHub不支持。`gfm`是评论用的规则，单个换行会变成`<br>`，文件里不会。不登录一小时只能调60次。
  要比几万条时，用cmark-gfm的源码在本机编一份当标准，先拿取回来的样例核对。0.29.0.gfm.6和GitHub现在的差三处：`~`和`~~`配不上时两头都要作废，往回找开头的下界按位置比，十节以上的域名可以带下划线。
- 网页在移动的途中头一次画好，旁白记着的元素位置就停在半路：停稳以后量到的还是差着一截，圈出来一直偏着，滚一下才重算（iOS 27.3 模拟器）。过场停稳后替它滚一丝再滚回来（`PreviewPageWebView.nudge`）。
