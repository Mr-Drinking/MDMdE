# 技术决策记录

每一项写明：结论、依据、还要验证什么。标「已定」的是用户已经做出的决定；标「待实验」的，
做完对应实验后把结果填进「实验后填写」。事实与来源见 `docs/research/`。

## ADR-001 编辑器内核：UITextView + TextKit 2（已定，2026-12-06）

**结论。** 用系统的 `UITextView`，开启 TextKit 2，外面包一层 SwiftUI 的 ViewRepresentable。

**依据。**

- 写作需要的系统能力全部自带：拼写检查、自动改正、听写、随手写、查找替换、内联的写作工具。
- 只有 TextKit 2 能得到完整的内联写作工具；iOS 27 的行号与折叠扩展点也只在 TextKit 2 上。
- Apple 工程师在 2026-06 的论坛答复（[帖子 832728](https://developer.apple.com/forums/thread/832728)：有人要在 iOS 27 上做带行号、
  高亮、折叠的编辑器，工程师推荐 UITextView 加新的视口代理）和 WWDC26 第 370 讲（Elevate your app's text experience with TextKit）
  都建议这条路线。做法见 ADR-008「2026-12-06 用本机 27.2 SDK 复核时查到的」。

**备选。** Runestone 主干（MIT，面向代码，中文段落折行要改）；TextKit 1（稳定，但失去内联写作工具）；
WKWebView 里的 CodeMirror 6（不是原生文本视图，只作兜底）。

**要验证。** 10 万字中文长文加拼音输入是否流畅；有没有光标跳动；有没有悄悄退回 TextKit 1。

**实验后填写**（2026-12-06）。设备与系统版本：iPad Pro 12.9 英寸（第 5 代），iPadOS 27.3 测试版（24C5049f）
　长文输入：10 万字长文中间用拼音连续输入流畅。起初提交候选词后视图乱跳，原因是原型整篇重套样式，
改成只重套变了的那一段后不再跳（见 ADR-002）　滚动：不卡　退回 TextKit 1 的情况：没有出现。只有代码用到 TextKit 1 的功能
（尤其是访问 `UITextView` 或其文本容器的 `.layoutManager`）才会退回，与文字内容、长度无关；原型里没有这样的代码
　结论：采用 UITextView + TextKit 2。只在 iPad 上测过，iPhone 未测。

**补记**（2026-12-07）。作者确认实验 01 的真机项早已测完，没有问题。这是口头确认，设备和具体数字没有记进文档。

**逐项核对**（2026-12-08）。上面的补记说得太笼统，逐题问过之后更正：实验 01 README「需要人在真机上看」清单里的
第 4、5、6、10、11、12、15 题和弯引号，作者都在 iPad Pro 12.9 英寸上看过，没有问题；第 14 题（链接的点按与长按）和
第 16 题（粘贴到备忘录、邮件）没试过。清单外留给真机的第 7 题（查找替换、拼写检查、写作工具）、第 13 题（旋转与各种键盘）也没试过。
没试的四题阶段 1 在正式工程里看，它们不改变本项和其他各项的结论。作者的两台设备都用不了 Apple 智能，写作工具在作者的设备上测不了。

## ADR-002 高亮与语义化样式：段落级、只影响显示（已定，2026-12-08）

**结论。**

- 文本存储里只有纯文本。样式在 `NSTextContentStorageDelegate` 里按段落生成一份只用于显示的副本。
- 输入时只重算当前段落；围栏代码块、YAML 头这类跨段落的状态另行维护。
- 全文结构（大纲、表格、链接）由后台的 cmark-gfm 或语言服务提供，不放在输入路径上。
- **开启行号时标题不放大，只加粗着色**（已定）。规则在 `MarkdownCore.SemanticStyle`，有单元测试。
- 标记字符始终可见，只是变淡。
- **行内 HTML 的强调标签照样显示样式**（已定，2026-12-05）：`<strong>`、`<b>` 的内容加粗，`<em>`、`<i>` 的内容用斜体字体
  （汉字照样直立，ADR-013），`<del>`、`<s>`、`<strike>` 的内容加删除线，标签本身变淡。格式栏在中文标点旁改插这些标签
  （`AGENTS.md` 第 9 条），插完必须看得出效果。原型已实现，嵌套时只认最外层。
- **行高**（已定，2026-12-06，对照「备忘录」在真机上挑的）：每行高度 = 系统正文的标准行高 × 行高倍数，默认 1.2 倍；
  以后在设置里做成 1.0～1.5 倍可调。用固定行高实现，正文、行内代码、代码块一样高，标题按字号等比放大。
- **代码**（已定，2026-12-06）：与正文同字号（`SemanticStyle.codeFontScale` = 1），用等宽字体和 Craft 式的圆角底色区分。
  行内代码一枚圆角底色，代码块（含 YAML 头）一整块通栏的圆角卡片。底色只画不改排版，段落在代码和正文之间切换时内容不挪动。
- 改动后只重新套「是不是代码」真的变了的那一段，范围从改动处往后，不碰上面的内容（`MarkdownCore.CodeBlockMap`）。
  整篇重套会让 TextKit 2 重新估算视口外的高度，长文里滚动位置乱跳（2026-12-06 真机上发现）。实现细节和踩到的坑见实验 01 的 README。

**依据。** cmark-gfm 解析 100 KB 约 1.7 毫秒，瓶颈在套属性而不在解析；FSNotes 与 Paper 都是按段落更新。

**行内扫描器与结构层（已定，2026-12-08）。**
- **行内扫描器：手写轻量段落扫描器，放进 `Packages/MarkdownCore`。** 直接复用 `EmphasisRules`（`AGENTS.md` 第 9 条），与格式栏共用同一套定界规则；直接产出开/内容/闭标记的精确 UTF-16 范围；原生配对 `<strong>`、`<em>`、`<del>` 等行内 HTML 强调标签；零 C 依赖，用 `markdown-it` 生成黄金对照用例由 `swift test` 持续校验。不引入 `cmark-gfm` 逐段解析（丢缩进列表上下文、UTF-8 行列换算复杂、HTML 强调只给零散标签、规则口径与 `EmphasisRules` 分裂）。
- **结构层：纯 Swift 旁路索引，放进 `Packages/MarkdownCore`。** 严格守住「文本存储里只放纯文本」（`AGENTS.md` 第 8 条），不往 `NSTextStorage` 写自定义属性。以 `CodeBlockMap` 维护全篇跨段代码区间，叠加按段落缓存的 `ParsedParagraph`（在 `didProcessEditing` 随改动范围局部失效），供样式器、格式栏切换语义、编辑菜单「打开链接」共同读取。切换深浅色时结构不动，只更新颜色并重生成显示副本。

**从 Paper 的做法里借鉴的**（[Nerdy internals of an Apple text editor](https://paper.pro/internals)，作者是 Paper 的开发者，基于 TextKit 1）：

- **要有一层「结构」，不只是样式。** Paper 的解析器先给文本标上不影响显示的「元属性」，相当于简化的语法树；
  样式、格式栏的切换、按章节跳转、大纲、重排章节、导出 HTML 都读这一层。正式实现已定用纯 Swift 旁路索引（见上「行内扫描器与结构层」）。
- **分清三类属性的更新代价。** 结构、影响排版的样式（字体、段落样式）、只影响颜色的装饰。切换深浅色只该动第三类。
- **打字的快速路径。** 不必每次击键都重新解析整段：只有当敲入的字符或它两侧是 Markdown 的特殊符号时才重算整段。
  中文长段落（一段几千字）下这一条可能是必要的，要在实验 01 里量。
- **代码块是唯一跨段落的结构。** 一次击键可能让整篇重新套样式。Paper 的办法是超过一定长度的文档不识别代码块；
  我们依赖 TextKit 2 只排版视口内的内容，是否够用同样要量。
- **缓存字体、颜色、段落样式对象。** 原型已照此修改。

三篇文章的完整要点见 `docs/paper-lessons.md`。

**字体回退（已定，2026-12-08）。** 字体缺字时系统会自动换一个能显示的。苹果文档写明，默认的回退顺序是
「用户所在语言与地区的系统默认列表」，所以系统语言不是简体中文的用户，汉字可能落到别的地区的字形上。
**决定：跟随系统，不指定回退顺序，也不给显示副本标文档语言。** 作者在真机上看过第 11 题后定的，没有采纳下面「实验后填写」里
标 `zh-Hans` 的建议。后果：系统语言是繁体中文、日文的用户看到的是当地字形；日文环境下冬青黑体缺的字落回苹方，
同一行会混着两种字体，字宽也不一样（模拟器上 15.9 对 16.85 点）。

**要验证。** 每段样式耗时；敲出围栏时整篇重排是否可接受；输入法组字期间套样式有没有副作用。

**实验后填写**（2026-12-06，部分）。段落样式均值：真机未记录，模拟器上每段几十到两百微秒
　整篇重排：不再整篇重排，只重套「是不是代码」变了的那一段（在文中敲出 ``` 时模拟器上重套 1815 字），真机上不卡
　组字期间：先不重套，组字结束再判断，真机上不跳　快速路径：约 6000 字的单个段落里打字，真机上挺流畅，暂不做
　扫描器方案：留到阶段 1 再定（见上面「未定」）　汉字字形与回退顺序：模拟器（iPad Pro 11 英寸 M5，iOS 27.2）上，英文环境下汉字照样落在苹方简体；繁体中文环境落在苹方繁体，
日文环境大多落在冬青黑体，字形都不同，日文环境下同一行还混着两种字体（冬青缺的字落回苹方）。给字体加 `cascadeList` 指定苹方简体管不住：
字体会按进程语言换用本地化字形，日文、繁体环境下仍有字变样，而且换成了非界面版的苹方（宽约 2.8%，标题只有 Semibold）。
给显示副本标语言 `zh-Hans`（`NSAttributedString.Key.languageIdentifier`）后，四种语言环境都与简体中文环境一致，TextKit 2 认这个属性。
建议：不指定回退顺序，改为在内容存储代理里给每段显示副本标上文档语言（默认简体中文，以后可在设置里改），文本存储不动。
细节见实验 01 第 11 题。2026-12-08 作者在真机上看过之后，没有采纳这条建议，见上面「字体回退」

**2026-12-09 补：尽量贴齐 GitHub（作者定，审计第十节第 4 部分「请作者定」一项）。**
- 段落内跨行强调：`ParagraphIndex` 把相邻的普通文本行合成一段做行内扫描，再把结果切回各行，`**a\nb**` 两行都显示粗体。
  为了不让长段落拖慢输入，向上、向下各最多看 24 行；超过的极长无空行段落里，跨度超过这个窗口的强调可能只显示一半（已知限制）。
- Setext 标题（下一行是 `===` 或 `---`）、4 空格或 Tab 缩进代码块、只认已闭合的 YAML 头（未闭合的 `---` 按分隔线处理）。
- 行内 HTML 标签补上 `<code>`（等宽加底色）、`<ins>`（下划线）、`<kbd>`（等宽加底色），标签本身变淡。
- 列表悬挂缩进（作者补充要求）：无序、有序、任务列表折行后对齐到正文第一个字，宽度按列表前缀的实际宽度算，嵌套过深时最多缩进 180pt。
- 只换颜色（深浅色、纯黑背景）时只重套视口附近，字号、行距、行号变化才整篇重套。

## ADR-003 预览管线：WKWebView 里的 markdown-it（已验证，iPhone 真机已复核）

**结论。** 预览是一个随包分发的网页：markdown-it 加插件、MathJax（`mathjax@3.2.2`，Apache-2.0）、Mermaid、highlight.js、DOMPurify、
github-markdown-css。滚动同步用「块级元素带源码行号、相邻标记之间插值」的做法。

**数学公式引擎变更（2026-12-08：KaTeX → MathJax）。** 真机实测发现 `@vscode/markdown-it-katex` + KaTeX 对复杂 LaTeX 环境、化学式（`\ce`）、无空行紧接段落的 `$$` 块、`\(...\)`/`\[...\]` 及部分中文紧邻公式兼容性不佳。改用单文件离线全扩展的 `mathjax@3.2.2`（`es5/tex-svg-full.js`，Apache-2.0，无外部字体请求），并与 Mermaid 一样按需懒加载（无公式文档零开销）；TeX 源码先写入 DOMPurify 过滤后的文本节点再由 MathJax 本地转成 SVG，避免属性过滤风险；Mermaid 恢复自然比例卡片展示（取消强制放大，保留 `min(100%, naturalWidth)`，不叠加按钮交互）。

**已验证。** 见 `spikes/02-preview-web/README.md`：需求里的每种语法都渲染成功；同步误差小于一个像素；
恶意 HTML 没有执行；10 万字文档生成 HTML 约 35 到 70 毫秒。

**中西文间距。** 不做「自动加空格」：编辑器里由系统排版处理，预览页在样式表里打开 `text-autospace`，都不改动源文件。

**为什么不是原生渲染。** Mermaid 需要浏览器 DOM；现有的原生渲染库都不支持内联 HTML 与脚注。

**要复核。** iOS 27 上自定义协议页面是否保留 JIT（按 WebKit 源码推断保留，见下）；视频经自定义协议的分段请求；预览进程被终止后的恢复。

**JIT（2026-12-06 查 WebKit 源码）。** iOS 27 没有公开宣布对哪类页面停用 JIT。Safari 27.0 对应的 WebKit 源码里，「增强安全」启发式
（`EnhancedSecurityHeuristicsEnabled`）在苹果平台默认打开，只在主框架导航到非本机的 `http:` 地址时触发；触发后页面换到不带 JIT 的进程，
据源码与 `WKWebpagePreferences.securityRestrictionMode` 设成 `.maximizeCompatibility` 是同一套机制。自定义协议不是 `http`，不会触发，
注册了 `WKURLSchemeHandler` 的协议还算安全上下文。所以预览只要不导航到 `http://`、不用 `http://` 作基址，就保留 JIT。
以上按源码推断，真机未验证，Mermaid 的耗时仍要在真机上量。

**传长文的备选（iOS 27，未试）。** `WKUserContentController.addBuffer(_:name:contentWorld:)` 把一块 `NSData` 直接挂到页面的
`window.webkit.buffers.<name>` 上，10 万字的原文可以不经 `evaluateJavaScript` 的字符串转义传进去。

**实验后填写**（2026-12-06，iPhone 13 mini，iOS 27.3（24C5058a），Release 构建；iPad 还没跑。工具是实验 06，`spikes/06-device-bench`）。
自定义协议页面的 JIT：**开着**。同一份小基准，预览页 52 ms，关闭 JIT 的对照组（`securityRestrictionMode = .maximizeCompatibility`）
459 ms，App 内的 JSContext 527 ms（没有 JIT，与对照组相当）。模拟的 http 页面（`loadSimulatedRequest`）也是 55 ms，有 JIT；
iOS 27 对 http 页面停用 JIT 的规则在这种载入上没有生效，真实的网络载入未测
　真机上 Mermaid 耗时：两张图首次 452 ms（含载入 5.6 MB 的脚本），之后 40 ms；关闭 JIT 时 539 / 112 ms。
10 万字长文生成 HTML 首次 48 ms、之后 29 ms（关闭 JIT 180 / 167 ms），连排版到下一帧 129～163 ms
　视频拖动：正常。经自定义协议的 93 个分段请求全部 206，自动拖到五个位置都准确落点（每次 6～92 ms），29 MB 的文件只取了 2.8 MB
　进程终止后的表现：网页进程申请到约 1.3 GB 时被系统终止（4 GB 内存的 iPhone），代理方法被调用；
按终止前的源码行号重新渲染，266 ms 渲染完、284 ms 回到原来的行。按行号恢复，不按像素
　另外：DOMPurify 会删掉 `mdpreview://` 这类自定义协议的绝对地址，文档里的图片、视频要用相对路径（靠 `<base>` 解析）。
程序滚动在真机上几毫秒内到位，没有出现模拟器上偶见的回跳。模拟器上的数字见实验 06 的 README。

**2026-12-09 补：预览对不可信文稿设防（审计第十节第 1、2 部分，两条 P0）。**
- 两个来源：预览外壳走 `mdmde-preview://app/`，工作区里的图片和音视频走独立的 `mdmde-asset://ws/`。资源路径解析符号链接后必须还在工作区根目录内，
  只放行图片和音视频扩展名，响应带 `Content-Security-Policy: default-src 'none'; sandbox`。`<base>` 指向文稿所在目录，`../` 的相对路径能正确解析。
- 导航只放行外壳 `index.html` 的载入，其余一律取消并转交 App 处理链接；导航一开始就把就绪状态清掉，不会把正文送给跳走后的页面。
- 桥接放进独立的 `WKContentWorld.defaultClient`，页面里拿不到原生消息通道；只收主框架、本来源的消息。长按链接只给「打开链接」「拷贝链接」，不预取。
- 默认不加载远程图片和音视频（CSP 只放行本地来源），文稿页提示「已阻止 N 个远程图片或媒体」，用户点「加载」后才按这篇文稿放行。
- DOMPurify 禁用 `style` 属性、`autoplay`，去掉表单控件和非任务列表的 `<input>`；MathJax 载入 `safe` 扩展。
- 公式和 Mermaid 按源码缓存、单页设上限、只渲染视口附近；网页进程连续崩溃两次就停止自动重载，提示用户手动重新载入。
- 验证：这批改动由另一个代理（Antigravity）用 macOS 上的 WKWebView 跑过一组探针（导航拦截、桥接隔离、`style`、表单控件、`autoplay` 都通过），
  iOS 上没跑。`test/verify.mjs` 已改成 Playwright 的 WebKit、截图写到临时目录、补了安全用例，但本机没装 Playwright，**还没跑过（未验证）**。

## ADR-004 链接语言服务的运行环境：JSContext（已验证，iPhone 真机已复核）

**结论。** `vscode-markdown-languageservice` 打成一个脚本，放进后台队列上的 `JSContext`，由 Swift 提供文件访问。

**已验证。** 见 `spikes/03-language-service/README.md`：在真正的 JavaScriptCore 上关闭 JIT，1,000 篇笔记
首次索引约 0.43 秒，路径补全约 26 毫秒，补全、锚点、大纲、断链检查、移动文件后的引用修改全部正确。

**备选。** 放进隐藏的 WKWebView（有 JIT，但多一个进程，通信是异步的）。目前看不需要。

**边界。** 只处理标准 Markdown 链接，不处理 `[[维基链接]]`。App 外发生的改名只能在重扫时推断。

**实验后填写**（2026-12-06，iPhone 13 mini，iOS 27.3（24C5058a），Release 构建；iPad 还没跑。工具是实验 06，`spikes/06-device-bench`）。
`host-swift` 的宿主编译通过；1,000 篇笔记写在磁盘上，由宿主读文件，全部操作结果正确。App 内的 JSContext 没有 JIT（见 ADR-003），
速度与实验 03 在 Linux 上关闭 JIT 的 jsc 相当。
真机上首次索引：494 ms（含经 Swift 宿主读 1,000 个文件；Linux 上关闭 JIT 是 429 ms）　补全：路径补全 32 ms，再补一次仍是 32 ms；
标题锚点补全 0.7 ms，大纲 0.2 ms，断链检查 3.5 ms；移动文件后的引用修改 565 ms（含第一次建链接索引）
　内存：App 进程多用约 23 MB（其中建 JSContext 并载入脚本约 9 MB），各步骤期间最高 52.7 MB；离系统给本进程的上限还有约 2 GB
（4 GB 内存的 iPhone）。模拟器上多用约 120 MB，不能代表真机
　结论：JSContext 够用，不必换成隐藏的 WKWebView。首次索引和移动文件后的引用修改各约半秒，要放在后台并缓存索引；
补全和断链检查在输入时直接算就行。5,000 篇和「内存工作区」模式没在真机上测，模拟器上的数字见实验 06 的 README。

## ADR-005 Git：libgit2，首版只做 HTTPS（已定方向；构建与克隆在模拟器和 iPhone 13 mini 上已验证）

**结论。**

- 引擎用 libgit2 1.9.7，自己维护构建脚本和一层 Swift 封装；2.0 正式发布后迁移。
- **首版只做 HTTPS**（已定）：令牌或网页登录。不引入 libssh2 和 OpenSSL。
- **网页登录只做 GitHub**（已定，2026-12-08），用设备码登录（OAuth Device Flow）：App 显示一个码，用户在弹出的 GitHub 页面里
  登录、输入这个码。这样 App 里不放应用密钥，只有公开的应用编号。GitLab、Gitee 和自建服务器，由用户自己生成令牌粘贴进来。
  令牌一律存钥匙串。注册成 OAuth App 还是 GitHub App（权限能限到选中的仓库，令牌默认会过期、要续期），阶段 2 再比较；
  注册要用作者自己的 GitHub 账号。三家的规定见下面「依据」。
- **HTTPS 用 libgit2 自带的 Secure Transport**（已定，2026-12-06）：首版不写自己的传输。碰上只配了 HTTP 代理（或 PAC）
  的网络连不上，或者苹果宣布拿掉 Secure Transport（每年看 WWDC 的 SDK 测试版），就直接换成基于 URLSession 的传输
  （`git_transport_register` 加 `git_transport_smart`）。不走只换加密层的 Network.framework（`git_stream_register`）：
  它解决 TLS 1.3 和弃用，代理照样不通，最后还是得写 URLSession 的传输。
- 提交签名用 SSH 签名格式，密钥由 CryptoKit 生成和保管（可放进安全隔区）。**签名不依赖 SSH 传输**，
  所以首版就可以做。
- `.git` 目录放在 App 容器里，工作树在容器里或用户选定的文件夹。iCloud 工作区不提供 Git。
- 耗时操作用 `BGContinuedProcessingTask`，并把服务器的进度消息也计入进度。提交任务用 iOS 27 的 `submitTaskRequest(_:)`
  （异步，头文件要求不在主线程调用）；旧的 `submit(_:)` 在 iOS 27.0 弃用。
- 提交说明生成用 Foundation Models，做成可缺省。作者的两台设备都用不了 Apple 智能（2026-12-08 确认），这一项排到 Git 功能的最后。
- **交互形态（已定，2026-12-07）**：Git 作为**独立标签页**承载（同一仓库去重，入口在文件树底栏 Git 按钮、根文件夹长按菜单、欢迎页与 `≡` 菜单），界面参考 VS Code Source Control 与 Xed-Editor，提供更改/暂存/逐块冲突解决/提交、分支轨道提交图与单文件时间线、分支与 HTTPS 远程管理、储藏（Stash）及面向 Markdown 写作的词级自动换行 Diff 视图（原型 UI 已在实验 05 第四轮跑通，正式工程再接入 libgit2 底层）。

**依据。** Working Copy、Code App、GitSync 都用 libgit2 上架；现有的 Swift 封装都不完整
（SwiftGitX 没有凭据回调，swift-libgit2 停在 1.9.1）。

HTTPS 的三条路：

| | Secure Transport | Network.framework（只换加密层） | URLSession（换掉整个 HTTP 层） |
| --- | --- | --- | --- |
| 要写的代码 | 不用写，实验 04 已跑通 | 一个 TLS 流，参照 libgit2 自带的 Secure Transport 流（386 行 C） | 一个传输，参照 libgit2 给 Windows 写的 WinHTTP 传输（1,718 行 C） |
| TLS 1.3 | 没有，最高 1.2 | 有 | 有 |
| 无线局域网设置里的 HTTP 代理、PAC | 不走 | 不走，连接仍由 libgit2 自己建 | 走 |
| 苹果的态度 | iOS 13 起弃用，iOS 27.2 的 SDK 里还在 | 推荐 | 推荐 |

眼下这些差别都不碍事：GitHub、Gitee 都接受 TLS 1.2；VPN 类的代理 App 接管全部流量，三条路按理都能用（未实测）。
以后再换，代价不比现在大：换传输只是启动时向 libgit2 注册一次，克隆、拉取、推送的调用和凭据回调都不用改。

网页登录，三家的规定（2026-12-08 查官方文档）。App 没有自己的服务器，关键是换令牌时要不要应用密钥（client secret）：

- GitHub：网页授权换令牌必须带密钥；设备码登录不用（[GitHub 文档](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps)）。
- GitLab：支持不用密钥的 PKCE；令牌两小时过期，每次续期都作废旧的续期凭证、发一个新的（[GitLab 文档](https://docs.gitlab.com/api/oauth2/)）。
- Gitee：文档里只有授权码和密码两种方式，换令牌都要带密钥；令牌一天过期（[Gitee 文档](https://gitee.com/api/v5/oauth_doc)）。
  密钥只能打进安装包，别人拆得出来。
- 安全隔区只能保管在设备上生成的密钥，存不了随安装包分发的密钥。它放 SSH 签名的私钥，帮不上藏应用密钥的忙。

**首版范围**（已定，2026-12-08）。首次带 Git 上架就照实验 05 的原型做全：分支切换、新建、合并，储藏，逐块解决冲突，标签。
这比路线图估阶段 2 工期时设想的「单分支同步、冲突时逐文件选一方」大，阶段 2 的工期开工前重估。

**实验后填写**（2026-12-06，iPhone 18 Pro 模拟器，iOS 27.2）。构建是否一次通过：是。cmake 4.5.1、Xcode 27.2，约 28 秒，零警告；
Swift 里直接 `import Clibgit2`　克隆 GitHub：通过，`github/gitignore`（12,221 个对象、3.4 MB、4,407 个提交）约 2 秒
　克隆 Gitee：通过，同一个仓库的镜像约 2.8 秒　体积增量：真机 arm64 可执行文件里约 979 KB（只用到克隆、遍历提交、读索引），
整个库全用上不超过约 1.4 MB。真机见下面「真机复核」。

另外确认了：

- 服务器要求认证时，GitHub、Gitee 都会调用凭据回调，允许的类型是用户名加密码，令牌登录就走这条路。证书回调拿到的是系统的校验结论。
- Secure Transport 在 iOS 27.2 SDK 里仍可用：iOS 13 起弃用，没有标成不可用。libgit2 把 TLS 限定在 1.0 到 1.2，证书交给系统校验；
  GitHub、Gitee 都接受。它不读系统的代理设置（按源码推断，未实测）。
- Swift 调不了可变参数的 `git_libgit2_opts`，正式的封装要加一层 C。

**真机复核**（2026-12-07，iPhone 13 mini，iOS 27.3 测试版（24C5058a），Debug 构建，三轮）。真机构建、签名、安装一次通过。
GitHub 两个仓库每轮都克隆成功（小仓库 3.3～6.8 秒，`github/gitignore` 13.2～44.3 秒），需要认证时凭据回调每轮都被调用。
Gitee 第一轮通过（镜像 132.8 秒），后两轮两个用例都在 TLS 握手时被断开（-9806，`errSSLClosedAbort`）。
紧接着在模拟器上对照（走 Mac 的网络），情况正相反：Gitee 通过，GitHub 的两个仓库握手被断开。两个站点在真机上都完成过握手和克隆，
所以不是协议不兼容；失败像是跟着网络路径走（推断，未验证），手机当时开没开代理类 App 没有记录。逐项数字见实验 04 的 README。

对阶段 2 的影响：

- 握手被中途断开在这种网络下确实会发生。正式的封装要对传输层错误自动重试几次，失败时给出看得懂的提示。
- 阶段 2 写 Git 时，在国内的网络下（开代理和不开代理各一次）对比 Secure Transport 与 URLSession 传输的成功率，再定是否提前换成
  URLSession 传输。URLSession 走系统的网络栈，系统代理、PAC、TLS 1.3 都有，能连上的站点与 Safari 一致。

细节见实验 04 的 README。

## ADR-006 主界面与标签页：纯 SwiftUI 优先 + Safari 式总览（已定，2026-12-07 重构，作者真机试用后定稿）

**结论。** 2026-12-07 依据新版手绘草图与前几轮踩坑教训（UIKit 外壳叠层维护成本高、自绘控件与侧边栏宽度不同步），
改定为**纯 SwiftUI 优先 + 原生 Liquid Glass** 架构：

- **单一标签页体系（取消「备忘录式只有文件树」状态）**：App 始终至少保有一个标签页；首次启动、新建标签页或关闭最后一个标签页，
  均停在「斟酌」欢迎页（启动［新建文件 / 打开文件夹 / 克隆 Git 仓库］、收藏、最近、Git 仓库快捷入口），文件树统一由按钮（窄屏浮层 Sheet）或侧边栏（宽屏）呼出。
- **顶栏与独立文件树按钮**：iPhone 竖屏顶栏左侧放独立的圆形 Liquid Glass「显示文件树」按钮（不硬嵌进搜索框内部避免输入手势冲突），
  右侧为自动撑满的地址/搜索胶囊；宽屏与横屏顶栏为 `[侧边栏] [< >] [居中地址栏] [≡ 👁 ⧉]`。
- **底栏与 `<` `>` 三种模式**：iPhone 竖屏底栏为一整条 5 键 Liquid Glass 胶囊（`<`、`>`、`≡`、`👁`、`⧉`）；
  `<` `>` 在设置里三选一（返回路径上一级 / 返回上一个文件 / 切换标签页），在「切换标签页」模式处于最右标签页时 `>` 平滑变形为 `+`（新建标签页），其余不可行时变灰。
- **极简 SwiftUI 标签条与 Safari 式总览（不含分组）**：iOS 27.2 仍没有公开的文稿标签条控件，宽屏/横屏标签条改用纯 SwiftUI
  （整条一块 `.glassEffect`，选中胶囊用 `matchedGeometryEffect` 滑动）放进 `NavigationSplitView` 的 `detail` 列顶部的 `.safeAreaBar(edge: .top)` 里，
  打开/收起侧边栏时自动跟随详情列实际宽度流畅缩放；标签页总览照抄 Safari（同层覆盖层、截图在整页与卡片之间放大缩小的开合过渡、
  多类型缩略图、`.reorderable()` 拖拽排序），明确**不做标签页分组**。
- **文件树与 Git 入口**：文件树单页就地展开，底栏放 `Git`（轻点选根文件夹打开对应 Git 独立标签页）、`选择`（多选批处理）、`新建文件（最后打开处）` 与 `新建文件夹`；长按文件/文件夹菜单顶部使用原生 `ControlGroup(.palette)` 三图标栏 `[拷贝 | 移动 | 共享]`，涵盖预览、打开方式、查找引用、时间线、拷贝路径、重命名与删除。
- **路径直达**：地址栏支持完整路径、相对路径（含 `..`）、跨工作区后缀、省略 `.md` 与文件夹定位，回车直接命中。
- **分栏判定规则**：所有 `horizontalSizeClass == .regular` 均启用 `NavigationSplitView` 侧边栏——`regular × regular` 横屏（iPad 横屏 / 展开后的 Duo）采用 `.balanced` 并排常开；`regular × regular` 竖屏（iPad 竖屏）与 `regular × compact`（大屏 iPhone 如 18 Pro Max 横屏）采用 `.prominentDetail` 浮层侧边栏（默认收起，点 `◫` 从左侧滑出，选中文档后自动收回）。切换/新建/关闭标签页、打开总览或呼出浮层文件树/侧边栏时主动收起软键盘。
- **预览的默认打开方式**（2026-12-08 定）：宽屏默认左右并排、跟着编辑同步滚动；窄屏在同一个标签页里切换编辑与预览。
  宽窄按水平尺寸类判断，不看设备类型。大屏 iPhone 横屏也是 regular，并排会不会太挤，阶段 1 在模拟器上看过再定。
  长按 `👁` 临时换别的方式，设置里可以改默认。

完整设计见 `docs/safari-tabs.md`。

**不做的事。** 不调用私有接口、不反编译 Safari；不做标签页分组；不做在地址栏上左右滑动切换标签页；不再用 UIKit 手动叠层托管标签条。

**2026-12-09 修订（总览开合、标签条重排、截图）。**
- 总览原先用 `fullScreenCover` + `.navigationTransition(.zoom)`，起点是 `⧉` 按钮：打开时整张网格从按钮里长出来，点卡片时整个总览缩回按钮，
  被点的卡片不会放大成页面，和 Safari 相反。zoom 的起点只能在呈现方，总览作为被呈现的一层做不出 Safari 的效果。另一条路是把总览做成
  NavigationStack 的根、网页从卡片 zoom 推出来，但整个工作区外壳都要变成被推出来的页面；启动直接落在网页上时，有报告说 zoom 的拖动退出会失灵
  （苹果论坛 792753，UIKit）。改为同层覆盖层＋`matchedGeometryEffect`，动截图（`TabOverviewHost`，`docs/safari-tabs.md`「标签页总览」）。
- 标签条的 `ForEach` 遍历 `enumerated()` 出来的元组，`reorderContainer(for: BrowserTab.self)` 认不出条目，拖动重排不起作用
  （`docs/audit-v0.1.3.md` 第十节 P1）；改为直接遍历 `[BrowserTab]`。重排与「关掉标签页后选中哪个」的规则移进 `MarkdownCore.TabListLogic` 并补了单元测试。
- 截图：卡片缩略图降到屏幕倍率的一半；顶栏后面那一截（顶部边缘虚化画在这里）直接裁掉，不再临时藏起虚化再同步渲染
  （原来每次截图都同步渲染一帧）。虚化的渐隐会不会越过这一截，未在真机验证。
- 以上是另一个对话的分支（PR #1）。2026-12-10 合回 main 时在模拟器上实测后又改了三处：
  - 同层覆盖层盖不住窄屏的常驻文件面板（sheet），改为不带系统动画弹出的透明全屏层，开合动画仍由 `TabOverviewHost` 自己做；
  - SwiftUI 的 `.reorderable()` 只要和 `.contextMenu` 一起用，松手时拖着的卡片就缩成一个点再冒出来（去掉菜单就正常，模拟器录屏）。
    总览网格和标签栏都改用 UIKit 的 `UICollectionView`：长按菜单、拖动让位、落回空位都是系统现成的。标签栏外面套系统的可交互玻璃
    （`UIGlassEffect.isInteractive`），按下去整条回弹（作者指出 SwiftUI 版没有）；
  - 截图底部也裁掉底栏后面那一截，打开总览的头几帧过渡图不再盖住底栏。

**iPhone Duo（阶段 1 设计）。** iPhone Duo 展开态为 `regular × regular`，自动采用 iPad 分栏布局；iOS 27.1+ 竖排栏与自定义顶栏胶囊的配合还没有核验。
2026-12-08 定 iPhone 先打磨、iPad 跟进，Duo 展开后的布局算在 iPhone 这边一起做。
作者的验收设备里没有 Duo，阶段 1 在 Duo 模拟器上设计和核验。2027 年 4 月起上架必须附 Duo 截图（`docs/roadmap.md`）。

**实验后填写**（2026-12-07，实验 05 第四轮，Xcode 27.2 零警告构建）。
- iPhone 17 竖屏（iOS 27.2 模拟器）：验证「斟酌」起始页、顶栏独立文件树按钮与搜索胶囊、92% 顶部微露文件树浮层、路径直达（在起始页输入 `docs/scope.md` 命中 `MDMdE/docs/scope.md`）、底栏 5 键胶囊及「切换标签页」模式最右 `>` 变 `+`、Safari 式总览网格。
- iPhone 18 Pro Max 横屏（iOS 27.2 模拟器）：验证 `regular × compact` 走单列宽顶栏 + 满宽标签条，不再挤出侧边栏。
- iPad Pro 13 英寸 M5（iOS 27.2 模拟器，浅/深色）：验证侧边栏并排展开时顶栏地址胶囊居中、标签条严格按详情列剩余宽度排版零溢出，以及 Git 独立标签页（更改/冲突/时间线/分支/储藏）。
- 2026-12-07 作者在真机上试用后，认为界面已经可以，设计方面尤其满意。主界面设计到此定稿，阶段 1 照它实现；原型冻结，不再修改。
- 原型里的编辑器（系统 `TextEditor`）、预览、Git 都是替身，切换标签页时文稿视图会销毁重建，每次按键都把整篇文字写回模型，
  这些不代表正式工程的做法。`spikes/05-tabs-ui/README.md` 清单里的手感项（地址栏的输入法组字、拖动重排、旋转、键盘与底栏）
  在正式工程里重新实现之后再验。

**2026-12-09 补：按 v0.1.3 审计修改（作者定的几项见括号）。**
- 窄屏的底栏和文件面板合成一张**常驻 sheet**（作者定）：最低一档 66pt 放 5 个按钮，上拉到中等、全高显示文件列表，拖动条和跟手由系统提供。
  编辑正文或地址栏时暂时收起；设置、大纲、标签页总览、各种提示框都从当前可见的那一层弹出。
- 宽屏边栏用系统的玻璃边栏，「文件」是系统导航栏标题，「＋」是工具栏菜单；iPad 一直用 `.balanced`，开合状态按窗口记住，选中文稿后不再强制收回。
  横屏手机（紧凑高度）保留 v0.1.3 的浮层边栏（`.prominentDetail`），打开文稿后收回。
  分栏样式只按高度尺寸类定，不再随键盘或宽高比在同一棵树里换类型（审计第一节第 2 条）。
- 文案里的「/」：只改非路径的 12 处，路径本身保留「/」（作者定）。
- 格式栏「标题」保持轻点循环，循环到 H4，图标换成 SF Symbol `number`（作者定）。按钮点按区 44pt，iPad 上隐藏与键盘快捷栏重复的撤销、重做、隐藏键盘。
- 宽顶栏（侧边栏按钮、返回前进、地址栏、右侧三键）仍是自绘的玻璃胶囊，没有迁进系统工具栏（审计第五节建议迁移，这次没做）。

**2026-12-09 补：0.1.4（5）真机反馈的修正。** 那个包打出来之前没在模拟器上跑过。
- 常驻面板收在最低一档时 5 个按钮看不见：内容比档位高，被整块居中挤出了可见区域。改为把内容钉在面板顶上。面板里的关闭按钮（✕）去掉，往下拖回到最低一档。
  面板在中等高度时直接点背后的正文，开始编辑时先退回最低一档，编辑结束后不会又弹回半屏。
- 按钮上下居中、图标加大（作者提）：系统把收起的面板整体缩小约 0.85 显示（13 mini 上 375pt 宽的内容缩进 319pt 宽的玻璃，66pt 的档位显示成 56pt 高，
  UI 测试读坐标得出）。按钮行占满整个档位；图标 24pt，缩小后约 20pt。
- 所有顶栏下的滚动边缘效果统一用 `ScrollEdgeEffectStyle.soft`（作者定）：窗口根、常驻面板、各个弹出页、起始页各设一次，编辑器和预览原来就是 soft。
- iPad 闪退：宽屏改用系统分栏后，系统自带「显示边栏」「隐藏边栏」（⌃⌘S），App 又注册了同快捷键的命令，构建菜单栏时抛异常。
  点正文、新建文稿时都会触发（模拟器复现）。App 的命令改为只在窄屏出现、叫「显示文件」「收起文件」，不占 ⌃⌘S。
- 起始页在 iPad 上铺到了边栏底下：宿主四边都忽略安全区所致，改回只忽略上下，横屏两侧的灰底由外层背景铺。
- iPad 边栏顶部与顶栏对齐（作者提，参照 Safari）：Safari 边栏的按钮和右侧工具栏中线都在 y=54（13 英寸横屏，UI 测试读坐标）；
  斟酌边栏的「文件」「＋」也在 54，自绘宽顶栏多下移了 4pt，去掉后对齐。
- 横屏手机的浮层边栏原来是不透明的白板：列表和分栏容器去掉底色，铺系统玻璃（`.glassEffect(.regular)`），贴边、不内缩（系统分栏做不出「邮件」那种内缩圆角面板）。
  它的开合状态挪进 `WindowModel.compactHeightSidebarVisibility`，顶栏边栏按钮的朗读跟着它走（原来读 iPad 的状态，收着也读成「隐藏边栏」）。
- iPhone 竖屏打字时转到横屏，正文整块空白（深色下全黑）：编辑器在新旧两个容器之间交接时被摘丢，见 `AGENTS.md`「已知的坑」。换容器前正在输入的，换完接着输入，转屏时键盘不收起。
- 起始页的系统列表左右边距被设成 0，分组铺满整行、没有圆角；文件名被按钮染成蓝色。改为窄屏用系统默认边距，文件名黑色粗体、第二行是灰色的文件夹图标加文件夹名（作者给的参照是「备忘录」的列表）。
- 回归测试：`MDMdERegressionTests` 加了两条（最低一档的 5 个按钮在面板里、打字时转屏正文还在）。

**2026-12-09 补：窄屏底栏改成 Safari 式控制栏（0.1.5，实验 08，作者定）。**
- 实验 08 的测试包做了三种：A 系统底部工具栏（一个 `ToolbarItemGroup(placement: .bottomBar)`）、A′ 用 `ToolbarSpacer` 拆成 2 + 3、
  B 自拼的整条玻璃胶囊。作者看过测试包后选 B（「B 挺好的」）：5 个按钮等分一整条 `.glassEffect(.regular.interactive(), in: .capsule)`，撑满整行、间距相等，
  用 `safeAreaBar(edge: .bottom)` 放在常驻面板底部（`BottomActionBar.swift` 的 `SheetControlBar`）。玻璃是系统材质，不算自绘控件。
  A 的问题：胶囊多宽、按钮怎么分布由系统决定；放进 sheet 后工具栏靠上，最低一档调高也不跟着下移，拖动条一直压着它（模拟器）。
- 最低一档由 66pt 改为 80pt（作者定）。收起时控制栏 52pt、上下各留 14pt，按钮在那一整块胶囊里上下居中，拖动条在按钮上方
  （起初是上 20、下 8，按钮偏下，作者指出）。收起时系统把面板缩小约 0.85 显示，按钮行约 288×44pt；
  上拉后胶囊 351×52pt，文件列表从它下面滚过，底部滚动边缘效果用 soft。
- 0.1.6：上拉后控制栏调低，贴近面板底边（作者要求，同「查找」）。原先按主屏指示条留安全区，中等高度时离面板底边约 40pt。
  现在面板里不留这块安全区：中等高度离面板底边 12pt（和两侧一样，面板本身浮在屏幕底边上方约 8pt，加起来离屏幕底边约 20pt），
  全高时面板到屏幕底边，留 20pt 让开主屏指示条。
- 0.1.6：面板标题「文件」与节标题「我的iPhone」的字左边对齐（作者要求）。系统画的标题只能在导航栏边距处（13 mini 上 x=16），
  节标题的字在 x=36，所以面板不设系统标题，左上角自己放一行同字号（`.largeTitle` 加粗）的「文件」，往右挪 20pt。
- 收在最低一档时面板本身就是一块胶囊，拖动条和 5 个按钮都在它里面，控制栏不垫自己的玻璃（`Glass.identity`），同「查找」收起时（作者定）。
  起初在面板里再套一层胶囊，两层圆角不同心、对不齐（作者指出）。上拉后控制栏才垫上玻璃胶囊；按钮离面板底边的距离不变，展开时不跳。
- 收在最低一档时文件列表淡出、标题栏藏起来，只露出拖动条和按钮；上拉后才显示「文件」标题和「＋」。
- `safeAreaBar` 要挂在导航栈里面的列表上：挂在导航栈外面时，滚到底最后一行仍压在控制栏下面（iPhone 13 mini 模拟器实测）。
  所以面板的 `NavigationStack` 从 `FileTreePanel` 挪到了 `PersistentFileSheet`。
- 回归测试 `testCollapsedFileSheetShowsFiveButtons` 改为量控制栏：5 个按钮间距相等、收起时在面板里上下居中（差 1.5pt 以内），
  拖动条在按钮上方，拉到全高后控制栏仍在底部。

**2026-12-10 补：0.1.7（作者在 0.1.6 上提的修改，含对照「查找」的录屏）。**
- 常驻面板的「文件」「＋」改成面板内容（`FileTreePanel.sheetHeader`，`safeAreaBar(edge: .top)`），导航栏一直藏着。原先在面板拉起约 2pt 时整条显示导航栏、收起时整条藏掉：
  「＋」的系统玻璃圆圈一下子冒出来，收起时控制栏往上跳约 20pt 再落回（模拟器录屏逐帧量的）。现在它们和列表一起按面板高度渐显，控制栏自己的玻璃胶囊也按高度渐显
  （SwiftUI 的 `glassEffect` 画在单独一层，调这一层的 `opacity` 能平滑渐变，模拟器录屏看过）。标题那一行占的高度随面板高度从 0 涨到 70pt：
  一直占 70pt 的话，它加上底部控制栏比最低一档高，控制栏被挤下去约 24pt（回归测试 `testCollapsedFileSheetShowsFiveButtons` 量出来的）。
- 往下滚时顶栏跟手收起（作者要求照抄 Chrome）：`MarkdownCore.ScrollChromeModel` 逐段移植 Chromium iOS 的 `FullscreenModel`（平滑滚动分支）和 `LegacyFullscreenMediator::FullscreenModelScrollEventEnded`，
  许可证见 ADR-009。编辑器和预览各自报按下、滚动、松手、停稳（预览改用网页视图滚动视图的代理，不再靠网页脚本报位移）。进度只在顶栏里读（`ProgressiveTopChrome`），
  整页不跟着每帧重算；进度不到一半时窄屏底栏整块滑走（作者定）。收起所需的滚动距离取两种顶栏的高度差，至少 32pt。
- 接着实体键盘编辑：iOS 27.2 这时把键盘「最小化」，不发任何键盘位置通知（模拟器关掉屏幕键盘后看日志，位置是 `{{0, 812}, {0, 0}}`），
  所以原来等 `keyboardDidHide` 再弹出底栏不管用：格式条还在往下退，底栏就上来了，被它顶高约 10pt 再落回。现在底栏还要等格式条从窗口里拿掉（`didMoveToWindow`）。
  格式条右端换成着色的「完成」（`GCKeyboard.coalesced` 判断接没接键盘，作者在三种做法里选的）。
- 行内代码、公式的灰底向两边各多出 3pt，紧挨着汉字时压字（作者截图）：在显示副本上给代码前一个字和代码最后一个字加 3pt 字距；前面是句末标点、后面是开引号开括号时不加。
- 标签栏的关闭按钮从深色实心圆叉改成 11pt 的灰色小叉（同 Safari，作者指出太大），点按区仍是 44pt。
- 文件长按菜单换回 0.1.3 的结构，左右滑分开（见 `docs/safari-tabs.md`）；新增设置「在新标签页中打开文稿链接」（默认开），链接的长按菜单另给一种打开方式。
- 起始页换回 0.1.3 的卡片样式（作者要求），标题层级和文案用 0.1.4 改过的；两张启动卡片上下各占一行，卡片圆角 26pt。
  文稿统计：上面田字格四张卡片，下面系统分组列表。非文本文件（SVG 等）改用系统全屏快速查看（`.quickLookPreview`），自带关闭；原先放在 sheet 里关不掉。
- 屏幕键盘收起时，常驻底栏等 `keyboardDidHide` 再出来：键盘还在往下收时就出来，会先被顶高约 20pt 再落回（作者指出）。
- 横屏时顶栏后面的边缘虚化铺满整个宽度（作者对照「Claude」「文件」App 指出原来在两侧断开）：编辑器、预览、起始页的滚动视图铺满左右安全区，文字按安全区往里缩。
  并排时按看得见的宽度对半分；iPad 的边栏浮在正文上面，算在左边的安全区里（按量到的宽度直接排的话编辑区几乎全在边栏底下，模拟器发现）。
- 去掉操作后的确认提示（拷贝、收藏、改名、复制、移动、删除、导入等），只留结果说明（全局替换的处数、文稿不存在、时间线尚未推出）；设置和快速打开里的两条用法提示去掉。
  界面文字里中西文之间手动加的空格去掉（系统排版会加）。

## ADR-007 工作区与文件

**结论。**

- 文件夹用系统选择器选一次，保存书签；默认工作区放在 App 自己的文稿目录。
- 每个打开的文件对应一个 `UIDocument`：自动保存、安全写入、别处修改后重新载入。
- 目录变化不能只靠系统通知：回到前台时重新扫描，并比对修改时间。有未保存内容时提示冲突，不静默覆盖。
- 读入先按 UTF-8，失败再让系统探测（候选 GB 18030、Big5）；写出恒为 UTF-8、无 BOM、LF。
  会改动内容的归一化，在 Git 工作区里先提示一次。
- 非 Markdown 文件在 App 内用快速查看；系统没有提供直接唤起「预览」App 的接口。

- 声明可以打开任何文本文件（`public.text`）和 Markdown（`UTType.markdown`）。iOS 27 起系统自带 Markdown 的类型声明
  （`net.daringfireball.markdown`，归在 `public.utf8-plain-text` 下，见 27.2 SDK 的 `UTCoreTypes.h`），不用再自己导入。
  `.md`、`.markdown` 两种扩展名是否都认，真机上确认（未验证）。
- SwiftUI 在 iOS 27 新增了 `Document`（`ReadableDocument` 加 `WritableDocument`），`FileDocument` 标为将来弃用。
  它配合 `DocumentGroup` 用（WWDC26 第 269 讲）；我们的文件夹工作区加标签页不走 `DocumentGroup`，仍用 `UIDocument`。
- 剪贴板（2026-12-08 真机试用后改定）：**默认（关闭行号，写作模式）复制富文本**（同时放干净的语义 HTML 与纯文本源码回退，粘贴到备忘录、邮件等应用直接保留格式）；**开启行号（源码模式）时默认复制纯 Markdown 源码**；编辑菜单与导出里同时提供另一方向的显式拷贝选项。
  富文本 HTML 不直接拷贝 KaTeX 渲染后的双份 DOM（`.katex-mathml` + 依赖外部样式表和字体的 `.katex-html`，粘贴到备忘录/邮件会重复且版面炸裂），改由纯 Swift 的 `MarkdownCore.RichTextHTMLRenderer` 同步生成无外部 CSS 依赖的语义 HTML，公式以干净可读的源码形式保留。
  在预览里选中文字复制，仍得到 WKWebView 自带的富文本。深色模式下从预览复制出去的文字会不会带着浅色，未验证。

**已知问题。**「我的 iPad」上的书签有过一段时间后访问失败的系统缺陷，要有重新选择文件夹的引导。

**实验后填写**（2026-12-06，iPad Pro 11 英寸 M5 模拟器，iOS 27.2；真机没试，见下）。剪贴板：编辑器里全选、拷贝带格式标记的文字，剪贴板只有一项、一种类型
`public.utf8-plain-text`，内容是 Markdown 源码原文，没有 RTF、HTML，也就没有字体和颜色（`allowsEditingTextAttributes` 保持默认的 false；
链接属性即使进了文本存储也一样）。「默认的复制只放纯文本」不用写代码就成立，细节见实验 01 第 16 题
　粘贴到备忘录、邮件：模拟器里没有这两个 App，真机上也没试（2026-12-08 确认）。剪贴板里只有纯文本，
粘贴出来应当也只是纯文本（推断，未验证），阶段 1 在正式工程里看

**2026-12-09 补：数据安全与多窗口（审计第一节第 3 条、第四节）。**
- 改名、移动前先等路径及其子路径下的会话保存并关闭（关闭期间会话仍留在池里，界面不会另开一个），再经 `NSFileCoordinator` 移动；
  关闭后的 `UIDocument` 锁死写盘，不会把内容写回旧路径。保存一律用 `document.fileURL`，保存失败弹警告框。
- 删除先确认，移到「最近删除」（`trashItem`）；所在位置不支持时再确认一次永久删除。移动遇到同名项目时询问替换、保留两者或跳过。
- 读入严格无损：UTF-8 失败后只接受无损的 GB 18030、Big5、UTF-16；非 UTF-8 或有损的文稿只读打开，确认「转为 UTF-8 并编辑」后才能写。
  尾空行归一化只对这次真的编辑过的文稿做，用局部替换，撤销记录保留。
- 外部修改冲突期间不写盘（`UIDocument` 的写盘闸门），覆写 `presentedItemDidChange` 感知前台的外部修改，`.inConflict` 时列出 `NSFileVersion` 冲突版本；
  保留本地版本前先把磁盘上的版本另存为「冲突副本」。判断磁盘变化是不是自己写的，用最近一次读入或写入的文本比对，自动保存不会被误报成冲突。
- 停笔两秒请 `UIDocument` 自动保存一次（原来的系统间隔可能超过 10 秒）。
- 多窗口（作者定：保留）：应用级 `SharedAppStore` 管工作区、会话池、偏好；每个窗口一个 `WindowModel`，标签页、弹窗、前后台状态各管各的。
  同一篇文稿在两个窗口里各有一个编辑器控制器，一边输入同步到另一边（另一边的撤销记录会清空）。只有第一个窗口的标签页会存下来，下次启动恢复。
- 首次启动的欢迎文稿改为正式文案；测试样例仍复制进「斟酌笔记」，方便这一轮真机验收（作者定），上架前再决定是否去掉。

## ADR-008 最低系统：只支持 iOS / iPadOS 27.2 及以后（已定）

**结论。** 部署目标是 iOS / iPadOS 27.2。2026-12-06 从 27.0 提上来，理由见下面「为什么是 27.2」。

**后果。**

- 27.1、27.2 的接口直接用，不写 `if #available`。
- 本机的 iOS 27.0 模拟器运行时跑不了正式工程，在 27.2 的运行时上测（iPhone 13 mini 要在 27.2 上新建一台）。
  实验工程（`spikes/*/project.yml`）的部署目标仍是 27.0，用到 27.1 起的接口时再改。
- 可以直接用 iOS 27 给 `UITextView` 开放的视口排版扩展点做行号与折叠，不必为 iOS 26 手写一套。
- 可以用 Private Cloud Compute（32K 上下文）处理长稿的提交说明。前提是加入 App Store 小型企业计划、名下每个 App 首次下载
  都不到 200 万、获批托管授权；只在 Apple 智能可用的地区提供，中国大陆暂不可用（来源见 `docs/research/ios27_recheck.md`）。
- Liquid Glass 与场景生命周期是强制的，从第一天按它设计。用 27 SDK 构建而不用场景生命周期的 App 启动不了，
  没有启动屏的 App 上架会被拒（iOS 27 发布说明）。
- 编辑器只需要在一个系统版本上验收。
- 不支持 iPad 第 8 代、iPad mini 5、iPad Air 3、2018 款 iPad Pro。按 2026-11 的第三方统计，iOS 27 约占 61%。

**为什么是 27.2**（2026-12-06 定，原来是 27.0）。iPhone Duo 相关的接口从 27.1 才有（竖排栏的 `preferredVerticalBarBehavior`、
`toolbarVerticalBehavior(_:)`，铰链，视图的保留区域，`ArrangementView`），导航栏标题对齐（`titleAlignment`、`toolbarTitleAlignment(_:)`）
从 27.2 才有。部署目标停在 27.0，用它们就得加 `if #available`，和 `AGENTS.md` 第 7 条「不写向下兼容的分支」冲突；
而竖排栏会不会出现只看构建用的 SDK，与部署目标无关，这些接口迟早要用。放弃的人很少：27.2 在 2026-10-26 推送，
2026-12 的正式版已是 27.2.1；苹果的发布记录里普通设备是从 27.0 直接升到 27.2，27.1 看起来只给了 iPhone Duo（推断），
所以定 27.1 和定 27.2 对普通设备没有区别。各点版本的占比没有找到数据（未验证）。点版本不改支持的机型。

**注意。** iOS 27 的接口比多数模型的训练数据新，写之前先查文档；可用版本、弃用版本以本机 SDK 的头文件为准（`AGENTS.md` 第 7 条）。

**已经查到的变化**（2026-12-05 查苹果的开发者文档）：

- `textView(_:shouldChangeTextIn:replacementText:)` 和 `textView(_:editMenuForTextIn:suggestedActions:)`
  标为将来弃用（文档网站显示成「27.0 弃用」，原因见下面 12-06 的复核）。改用 iOS 26 引入的多段选区版本：`textView(_:shouldChangeTextInRanges:replacementText:)`、
  `textView(_:editMenuForTextInRanges:suggestedActions:)`。只实现旧方法时，系统会把各段选区的并集传给它。
  实验 01 的列表续行已改用新方法。
- 倾斜属性 `NSAttributedString.Key.obliqueness` 和拉伸属性 `.expansion`：文档注明 TextKit 2 不支持，标为将来弃用
  （文档网站显示成「27.3 弃用」）。
- 文本视图里的链接：文档写明只有「可选中但不可编辑」的文本视图里链接才能交互。这句话写在 iOS 17 起弃用的旧代理方法页面上，
  新的文本项接口（`UITextItem`）的页面没有重申，也没有说已经放开。所以编辑器里的「长按链接」不能指望系统自带的行为，
  见 `docs/scope.md` 和实验 01 第 14 项。2026-12-06 模拟器上的实验与这个说法不一致，见下面「实验后填写」。
- 写作工具：按范围排除用代理方法 `textView(_:writingToolsIgnoredRangesInEnclosingRange:)`（iOS 18.0 起，原型已接）。
  另有一个文本属性 `writingToolsExclusion`（iOS 18.2 起），要写进文本存储才有意义，我们的样式不进文本存储，用不上。

**2026-12-06 用本机 27.2 SDK 复核时查到的**（Xcode 27.2，SDK 24B8118；来源见 `docs/research/ios27_recheck.md`）：

- 弃用版本以头文件为准。上面两条原来写的「iOS 27 弃用」「27.3 起弃用」，在头文件里都是 `API_TO_BE_DEPRECATED`（将来弃用，不带版本号）。
  文档网站把这类接口一律显示成当前版本弃用：早就标了将来弃用的 `UITableViewCell.textLabel`，网站上同样显示「27.0 弃用」。
  改用新接口的结论不变。
- `UITextView.selectedRange` 也标为将来弃用，改用 iOS 26 起的 `selectedRanges`。实验 01 的格式栏还在用旧的。
- 视口布局：iOS 27 起 `UITextView` 遵从 `NSTextViewportLayoutControllerDelegate`，子类可以覆盖 `viewportBounds(for:)`、
  `textViewportLayoutControllerWillLayout(_:)`、`textViewportLayoutController(_:configureRenderingSurfaceFor:)`、
  `textViewportLayoutControllerDidLayout(_:)`、`textViewportLayoutControllerReceivedSetNeedsLayout(_:)`，都要调 super。
  WWDC26 第 370 讲在排版时收集视口里各段的位置，画进文本视图旁边一个独立的视图，行号按段落编号；
  折叠段落另配 iOS 15 起的 `textContentManager(_:shouldEnumerate:options:)` 跳过收起的段落。配套示例代码两种都有。
  论坛上的苹果工程师还提醒：不要直接调 `layoutViewport()`，改用 `textViewportLayoutControllerReceivedSetNeedsLayout(_:)`（转述，帖子 832728）。
- 语法检查（iOS 27）：输入特性 `grammarCheckingType`，`UITextChecker` 新增语法检查，写作工具的协调器新增语法提示。
  苹果把打字时的语法建议算作 Apple 智能，中国大陆暂不可用。默认开不开、查不查中文、会不会把 Markdown 标记当成错误，
  都没写，未验证（`docs/scope.md`「拼写检查」一行）。
- Markdown 的类型标识系统自带了（`UTType.markdown`），见 ADR-007。
- iPhone Duo 与可改尺寸的 iPhone、栏随滚动收起、按钮放不下时的优先级、关窗口前的确认，见 `docs/safari-tabs.md`。
- iOS 27.1 起 `UIView` 的默认布局边距是 0；`NSTextTable` 开放给了 UIKit，但编辑器里不用。都记在 `AGENTS.md` 已知的坑。
- iOS 27.0 弃用：`canOpenURL(_:)`、`BGTaskScheduler.submit(_:)`（见 ADR-005）、`UIScreen` 的 `displayLink`，
  以及应用代理里的 `supportedInterfaceOrientationsForWindow`（改由场景代理提供）。
- 系统希望省电时（`systemPrefersReducedResourceUsage`，iOS 27，有对应的特征和通知），语言服务的重扫、预览的实时刷新可以放慢（还没设计）。
- 按需下载资源（`NSBundleResourceRequest`）在 iOS 27.0 弃用，苹果让改用 Background Assets。以后要按需下载 2:1 等宽的中文字体，就走它。

**实验后填写**（2026-12-06，iPad Pro 11 英寸 M5 模拟器，iOS 27.2；真机没试，推断与模拟器一致，未验证）。编辑状态下链接能否点按、长按：取决于链接属性放在哪里，与能否编辑无关。
链接属性只加在显示副本上（ADR-002 的做法）时，可编辑、不可编辑都不触发文本项的代理方法，没有系统的预览和菜单；
加在文本存储上时，可编辑、甚至正在编辑时，点按都会执行打开链接（光标落不进链接文字），长按出网页预览和系统菜单
（Open Link、Add to Reading List、Copy Link、Share，App 没有中文本地化所以是英文）。上面引的文档说法在 iOS 27.2 模拟器上不成立
　编辑器里打开链接的做法（已定，2026-12-08）：**编辑器里点按、长按链接都不打开它**，只放光标、选文字，方便修改。
要打开时，让光标或选区落在链接上，编辑菜单最前面是「打开链接」：实现 `textView(_:editMenuForTextInRanges:suggestedActions:)`，
从源码里找光标或选区所在的链接（以后再加预览、拷贝链接），原型里已能用。文档链接在新标签页打开，网页链接交给系统（原型里是打开 Safari）。
以后接外接键盘时再加 ⌘ 点按、⌘⏎，能不能和文本视图自带的手势共存，未验证。链接属性仍只加在显示副本上，不放进文本存储，
也不自己加长按手势。预览里的链接照样用 WKWebView 的长按预览和菜单。
同类写作 App 也是这样：iA Writer 在编辑区里用右键菜单、⌘ 点按或 ⌘⏎ 打开链接，预览里直接点
（[iA Writer 的 iPad 快捷键](https://ia.net/writer/support/basics/shortcuts/keyboard-shortcuts-ipad)）；Drafts 平时链接点不了，
切到「链接模式」才能点，那时不能编辑（[Drafts 的链接模式](https://docs.getdrafts.com/docs/editor/linkmode.html)）。细节见实验 01 第 14 题

## ADR-009 许可证：GPL-3.0-only（已定）

**含义。** 明确限定为 GNU GPL 仅第 3 版（`GPL-3.0-only`，按 GPLv3 第 14 条，不含「或任何更新版本」），
并附 `libgit2` 链接例外（`LINKING-EXCEPTION.md`）。任何人可以拿到源码、修改、再分发，但衍生作品也必须以 GPLv3 开源。可以收费。

**依赖是否兼容（同时满足 GPL-3.0-only 与 App Store 上架）。**

白名单（SPDX 标识，2026-12-08 按审计放宽并写成标识，`AGENTS.md` 第 5 条）：`MIT`、`ISC`、`BSD-2-Clause`、`BSD-3-Clause`、`Apache-2.0`、`Zlib`、
`BSL-1.0`、`0BSD`、`Unlicense`、`CC0-1.0`、`PSF-2.0`、不带 Exhibit B 的 `MPL-2.0`；字体另可用 `OFL-1.1`。下表按 2026-12-09 的锁文件和构建产物重列。

| 依赖 | 许可证 | 能否并入 |
| --- | --- | --- |
| libgit2 | GPLv2-only 加链接例外 | 可以，**须配合 `LINKING-EXCEPTION.md`**（libgit2 自身的链接例外避免它传染宿主，但 GPLv3 第 5(c)/6 条反过来要求对应源码整体按 GPLv3 授权，因此 MDMdE 一侧须按 GPLv3 第 7 条加链接例外；2026-12-08 照自由软件基金会的范本补上「或该库的修改版」） |
| libgit2 内含的 xdiff | `LGPL-2.1-or-later`（其中 `xhistogram.c` 是 BSD-3-Clause，据 Debian 的逐文件清单） | 可以，**唯一的 LGPL 例外**（2026-12-08）。LGPL-2.1 第 3 条允许改按 GPL 使用；第 6 条的重新链接按 6(a) 满足：每个版本公开完整对应源码（含所用 libgit2 的源码和构建脚本）。不改 xdiff，要改就公开改动；第三方声明里放 LGPL-2.1 全文。阶段 2 接入时按 libgit2 1.9.7 源码包的许可说明和 `deps/` 逐个核对 |
| 预览页（`spikes/02-preview-web/dist`）：markdown-it 及插件、highlight.js、github-markdown-css、Mermaid 及其依赖（d3、cytoscape、dagre-d3-es、KaTeX、lodash-es、marked、roughjs、dayjs、chevrotain 等） | MIT、ISC、BSD-2-Clause、BSD-3-Clause、Apache-2.0 | 可以。2026-12-09 的构建打进 77 个组件：ISC 32、MIT 31、Apache-2.0 7、BSD-3-Clause 6、BSD-2-Clause 1，逐个列在 `dist/THIRD-PARTY-NOTICES.md` |
| Eclipse ELK（`elkjs`，Mermaid 的可选排版引擎） | EPL-2.0 OR GPL-3.0-or-later | **不打进 App**（2026-12-08 定，12-09 做完），理由见表下 |
| MathJax（`mathjax@3.2.2`） | Apache-2.0 | 可以 |
| DOMPurify | MPL-2.0 或 Apache-2.0 | 可以（选用 Apache-2.0，避免 MPL 文件级 copyleft 义务） |
| 语言服务（`spikes/03-language-service/dist/mdls.js`，还没接进 App）：vscode-markdown-languageservice、vscode-languageserver 系列、markdown-it、node-html-parser、css-select 等 | MIT、BSD-2-Clause、ISC | 可以。27 个组件，列在 `dist/THIRD-PARTY-NOTICES.md`。`boolbase@1.0.0`、`@vscode/l10n@0.0.18` 的 npm 包没带许可证全文，2026-12-09 从上游仓库取来，放在 `scripts/third-party-licenses/` |
| FSNotes、Runestone、SwiftTerm | MIT | 可以（目前只参考做法，没有搬代码；审计时抽查过，没有逐一比对） |
| Chromium iOS 的全屏模型（`ios/chrome/browser/fullscreen/ui_bundled/fullscreen_model.mm`、`legacy_fullscreen_mediator.mm`，2026-12-10 主干） | BSD-3-Clause | 可以（2026-12-10，作者要求顶栏收起照抄 Chrome）。移植成 Swift：`MarkdownCore/ScrollChromeModel.swift`，源文件头保留 Chromium 的版权声明和许可证全文；以二进制分发时的声明放在 App 的「设置 → 法律信息 → 移植的代码」（`LegalInfoView.swift` 的 `chromiumNotice`）。只搬了算进度的部分 |
| Firefox iOS、Brave 的代码 | MPL-2.0 | 可以（前提是不带 Exhibit B 的「与次级许可证不兼容」声明；原文件保持 MPL-2.0） |
| DuckDuckGo、swift-markdown、OpenSSL 3 | Apache-2.0 | 可以 |
| STTextView | GPLv3 或商业 | **仅商业授权可以**；GPLv3 版不在 `APP_STORE.md` 豁免内，不可直接上 App Store |
| 其他第三方 LGPL（LGPLv2.1 / LGPLv3） | LGPL | **不引入**（iOS 静态链接与 App Store 签名/DRM 环境下难以满足用户替换重链接及 LGPLv3 反 DRM 要求，且不在 `APP_STORE.md` 豁免内）；xdiff 是唯一的例外，见上 |
| 仅 GPLv2 的代码（git 本体、BusyBox） | GPLv2-only | **不可以** |

**为什么不带 ELK**（2026-12-08 定）。Mermaid 12 把 ELK 当作可选的排版引擎一起打包，许可证是 `EPL-2.0 OR GPL-3.0-or-later`，审计前没有记录。
按 GPL 那一项用，就是把别人的 GPL 代码放上 App Store，正是本项目另向贡献者要授权才避开的冲突；按 EPL-2.0 用，第 3.2(b) 条要求分发所用的协议
代表 ELK 的全体贡献者排除担保和责任，苹果的标准最终用户许可协议只替开发者免责（推断）。所以不带：预览页从 Mermaid 的 ESM 入口自己打包，
打包时删掉 ELK 排版器的注册（`spikes/02-preview-web/build.mjs` 的 `noElk`；Mermaid 改了写法，构建就失败）。图里写了 `layout: elk`、
`flowchart-elk` 时，Mermaid 回退到默认的 dagre，照样出图，只是排版不同（`test/verify.mjs` 第 6 节）。`mermaid.min.js` 由 5.6 MB 降到 3.9 MB
（gzip 1.6 MB → 1.1 MB）。GitHub 网页支不支持 ELK 排版，没查到官方说法（未验证）。

**双许可的依赖**选其中一项并写在这里：DOMPurify 选 Apache-2.0。

**第三方声明**（2026-12-09）。两个 JS 构建都按 esbuild 的 metafile 列出真正打进产物的 npm 包，收集包里自带的许可证全文，生成
`dist/THIRD-PARTY-NOTICES.md`；预览页另生成 `dist/third-party-notices.json`，App 的「设置 → 关于 → 法律信息」读它。打进来的包许可证不在白名单里、
或者包里找不到全文，构建失败（`scripts/third-party-notices.mjs`）。整文件复制的（MathJax、GitHub 样式、highlight.js 的配色）在构建脚本里手工列；
产物末尾保留各包自带的许可注释（`legalComments: 'eof'`）。这个生成器只管 npm 包，阶段 2 接入 libgit2 时，它和 xdiff 等组件的声明要另外加进来。

**App Store。** FSF 认为 App Store 的条款与 GPL 冲突。对你自己写的代码没有影响：你是版权人，
可以用任何方式发行。有影响的是**别人以 GPL 贡献进来的代码**。两种常见做法：

1. 仿照 iSH 的 `LICENSE.IOS` 和 Mosh 的 `COPYING.iOS`，对所有人承诺不因 App Store 条款与 GPL 的冲突追究。
2. 保持对外为纯 GPLv3，由贡献者向项目维护者授予永久、不可撤销、免版税的 App Store 分发及书面转授权（轻量不对称 CLA）。

本项目采用第 2 种做法。没有沿用 iSH 的 `LICENSE.IOS` 文件名，改叫 `APP_STORE.md`，避免熟悉 iSH 的开发者或开源合规扫描器把它误认成「对所有人的对外例外」。

**外部贡献**（已定，2026-12-08）：接受。因为本项目是对外纯 GPLv3、对内额外收取 App Store 分发权的**不对称授权**，
GitHub 服务条款默认的 `inbound = outbound` 无法覆盖这项额外授权，所以贡献者要明确同意 `CONTRIBUTING.md` 里的贡献者条款。
2026-12-08 按审计把条款合并成唯一的一份第 1.1 版（以英文为准，附中文说明；`APP_STORE.md` 和 PR 模板只引用版本号）：

- 定义「维护者」（持有 GitHub 账号 `Mr-Drinking`、用户 ID 176790195 的人，该人控制或书面指定的官方 App 发行主体，以及继受人和受让人）
  和「Apple 分发渠道」（App Store、TestFlight、自定 App、其他应用商城、网页分发等由 Apple 运营、授权或要求的渠道）；
- 第 1 条：贡献按 `GPL-3.0-only` 发布，连同 `LINKING-EXCEPTION.md` 的附加许可和 `TRADEMARKS.md` 的附加条款；
- 第 2 条：另向维护者授予永久、不可撤销、全球、非排他、免版税的著作权许可及必要专利许可，可经 Apple 分发渠道免费或收费分发
  含该贡献的 MDMdE 或基于它的 App，不受渠道条款与 GPL 冲突的影响，并可书面转授给第三方；
- 第 3 条（2026-12-08 定，保留）：授权维护者代为给 MDMdE 整体（含该贡献）加 GPLv3 第 7 条的附加许可。以后要对所有人放开 App Store、
  或调整链接例外，不必回头找每位贡献者；贡献本身始终可按 `GPL-3.0-only` 使用；
- 第 4 条：第三方材料要在 PR 里标明来源和许可证，许可证须在白名单内，第 2、3 条只涉及贡献者自己持有的权利；
- 第 5 条：贡献者确认有权作出这些授权（含雇主、客户的权利）；第 6 条：不提供担保；第 7 条：版本，贡献按提交时同意的版本。

著作人身权（审计附录 A 的可选条款）没有放进 1.1 版，留给律师定（2026-12-08）。第 1.0 版没有外部贡献者签过，直接换成 1.1 版。

确认方式：PR 模板里勾选；PR 以外的补丁在提交说明里写「I agree to the MDMdE Contributor Terms version 1.1」。
**收第一份外部 PR 之前启用签署机器人**（2026-12-08 定），签署记录存在仓库里，条款升版后重签；候选 CLA Assistant Lite，
用之前确认它还在维护（未验证）。

**App Store 上架只许官方 App**（已定，2026-12-08）。起草时先照 Mosh 的 `COPYING.iOS`、iSH 的 `LICENSE.IOS` 写成对所有人的承诺
（只要其他方面遵守 GPL，就不因它与 App Store 条款冲突追究），作者看过后没有采用，那一稿没有公开过。改成只给官方 App 的理由：

- 放开容易收回难：对所有人的承诺一旦公开、被人依赖，又按它收了贡献，就很难收回；先只给官方 App，以后想放开随时能补一条声明。
- 作者靠 App Store 收费：放开之后，别人只要公开源码就能改名上架，名称和商标拦不住改了名的版本。
- 不放开就保留了投诉的办法：按自由软件基金会的看法，把 GPL 代码放上 App Store 本身就与 GPL 冲突。2010 年当时以 GPLv2 发布的 VLC
  有一位核心作者以此向苹果发起版权投诉，另一家公司移植的 VLC iOS 版在 2011 年 1 月被下架
  （[9to5Mac 的报道](https://9to5mac.com/2011/01/07/vlc-for-ios-removed-from-the-app-store/)）。这靠的是苹果处理版权投诉的做法，没有上过法庭。

代价：不对等，贡献者的代码官方 App 能上架，他们自己的分支却不能，可能劝退一些人；对用户有益的分支也要作者点头才能上架。
别人想上架分支，先开 issue 来问，作者个案书面许可（`APP_STORE.md` 的转授权已覆盖「基于 MDMdE 的 App」，可合法向改名改图标的第三方分支出具书面许可）。

**名称、图标与其他品牌素材**（已定，2026-12-08）：不随 GPL 授权，见 `TRADEMARKS.md`。

- 按 GPLv3 第 7(d)、7(e) 条的允许，不授予「MDMdE」「Mr. Drinking's Markdown Editor」「斟酌」「斟酌・Markdown 写作编辑器」及作者名「Mr. Drinking」的商标权利，也不得未经许可将作者名用于宣传背书；
- App 图标及其他官方品牌素材（徽标、字标等）保留一切著作权，不随 GPL 授权；
- 修改版按第 7(c) 条必须以合理方式标明与原版不同：不用这些名称和官方图标，不暗示官方；所有构建（改没改都一样）按第 7(e) 条不授予商标许可，
  用这些名称或官方图标、品牌素材对外分发须事先书面许可。后一条是商标政策，不是 GPL 的附加条件，不限制复制、修改、分发代码的权利
  （2026-12-08 按审计改：原来把「未修改也要换名」写成了许可条件，超出第 7 条允许的范围，接收者可以把它当作进一步限制删掉）；
- **与 GPL 对应源码的协调**：公开仓库默认使用开源占位图标，确保 GPL 源码可按第 4/6 条自由复制、编译与再分发；官方专有图标与品牌素材和默认构建隔离（如仓库里放有官方素材，仅限个人克隆与本地测试，不得带官方素材对外分发成品）；
- **中国大陆商标现实**：中国采用商标申请在先原则，「斟酌」属常用词，在未就第 9 类核准注册前，商标声明在大陆的维权力度有限（原创图标则自创作完成起享有著作权，必要时可做作品登记）。

**提交署名与 AI 写的代码**（2026-12-08）。作者本人的提交统一署名 Mr. Drinking（当天改写过一次历史，统一了作者身份）；
AI 编码代理写的提交保留它自己的署名（Claude），并带 `Co-Authored-By`，如实反映开发方式。完全由 AI 生成的内容能否受著作权保护，
各国结论不一（审计第 8 条）；GPL、「只许官方 App 上架」和版权投诉都以著作权为前提，所以保留人的创作证据（ADR、设计文档、审阅记录、
改动说明），商标也更要紧（见下面的待办）。审阅时留意 AI 有没有原样吐出别处的代码，尤其是 GPL 代码。

阶段 1 与上架前的合规待办（2026-12-09 更新状态）：

- 已完成（2026-12-08、09）：
  - 源文件头加注 `SPDX-License-Identifier: GPL-3.0-only` 及指向 `LINKING-EXCEPTION.md` 和 `TRADEMARKS.md` 的声明（正式工程、`Packages/`、预览页源码）；
    实验 02、03 的 `package.json` 改为 `GPL-3.0-only` 并加 `"private": true`。
  - 构建时生成第三方声明，去掉 ELK（见上）。
  - App 里的「设置 → 关于 → 法律信息」：版权、GPL 声明与不提供担保、GPL 全文、两份附加条款、源代码地址、第三方组件及其许可证全文
    （GPLv3 第 5(d) 条）。还没在模拟器上构建，等作者在 Mac 上验收。
  - 隐私清单（`App/Resources/PrivacyInfo.xcprivacy`：UserDefaults 原因 `CA92.1`，文件时间戳原因 `C617.1`、`3B52.1`、`DDA9.1`，不追踪、不收集）
    和出口合规键 `ITSAppUsesNonExemptEncryption: false`。阶段 2 接入 libgit2 的 HTTPS、SSH 和 CryptoKit 签名后重新判断出口合规；
    首发上欧盟区，法国对加密产品另有申报要求，到时一起看（未核实）。
- 上架前要做：
  - 仓库公开；每次上传 App Store Connect 都打标签（如 `v0.1.3-4`），标签里要有构建脚本、`project.yml`、锁文件、前端源码和 `dist/`
    （GPLv3 第 6(d) 条）。法律信息页的源码链接现在指向仓库首页，打标签后可以改成指向对应版本。阶段 2 起把 libgit2 源码包的 SHA-256 写进构建脚本，
    源码包挂在对应的 GitHub Release 上。
  - 公开仓库配置开源占位图标，官方图标与品牌素材放在独立路径并在发布构建时注入（审计建议集中到 `Config/Branding.xcconfig` 加一张字符串表）。
  - 商标：在国家知识产权局的商标网查「斟酌」「MDMdE」在第 9 类（软件）、第 42 类有没有在先注册，能注册就申请；「斟酌」是常用词，
    能否核准问代理机构。图标定稿后做作品登记；可以考虑计算机软件著作权登记，申请时如实说明开发方式。
  - 隐私政策网址：文稿只在本机和用户选的位置；预览遇到文档里的网络图片、音视频会直接连那些服务器；阶段 2 起 Git 只连用户配置的远端。
    App Store Connect 的隐私标签填「不收集数据」。中国大陆对 App 内展示隐私政策的方式另有要求，未核实。
  - 中国大陆区：ICP 备案（见 `docs/roadmap.md`）；生成式 AI 申报「否」（首发没有生成式 AI 功能）。
  - 欧盟区（2026-12-09 定首发就上）：在 App Store Connect 申报经营者身份，地址、电话、邮箱会公开显示在欧盟区的产品页上，作者接受公开
    （见 `docs/roadmap.md`）。
  - 商店文案、截图、关键词里不出现 Safari 及其图标，也不放别家 App 的名字（审核指南 5.2.5、2.3.7）。
  - 收第一份外部 PR 之前启用签署机器人（见上）。
- 以上都不是法律意见，也没有经懂开源许可的律师审阅，正式收费上架及合并外部 PR 前请专业律师过一遍最终文本
  （贡献者条款 1.1 版、`APP_STORE.md`、`TRADEMARKS.md`、`LINKING-EXCEPTION.md`），著作人身权要不要写进贡献者条款也请律师定。

**提醒。** 开源后别人可以拿源码自己构建、修改、分发，GPL 保证他们也得开源。App Store 上只许官方 App（见上）；在 App Store 以外的渠道，
GPL 不阻止他们发布，名称与品牌素材（`TRADEMARKS.md`）是主要的保护。

**2026-12-09 依赖：Playwright（Apache-2.0，只用于测试）。** 实验 02 的 `test/verify.mjs` 改用 Playwright 的 WebKit 测预览页（审计第十节第 2 部分），
`package.json` 的 `devDependencies` 加了 `playwright`。它不进 App 包，也不进 `dist/`，第三方声明里不列。`package-lock.json` 还没更新：
需要先 `npm install` 并下载 WebKit 浏览器（`npx playwright install webkit`）才能跑。MathJax 的 `ui/safe` 扩展随 MathJax（Apache-2.0）一起复制进 `dist/vendor/mathjax-safe.js`，第三方声明已重新生成。

## ADR-010 不做终端（已定）

**后果。**

- 不再需要 iSH 或 AOK-Workstation 的代码，许可证不再被迫选 GPL（现在的 GPLv3 是主动选择）。
- 审核指南 2.5.2 的风险基本消失：App 不下载、不执行任何外部代码。
- 路线图少一个阶段，约 2 到 3 个月。
- Git 的全部功能由 App 内的界面提供，没有命令行。需要命令行的用户可以把工作区放在「文件」里，
  用别的 App 打开同一个文件夹。

## ADR-011 命名（已定）

名称 Mr. Drinking's Markdown Editor，简称 MDMdE，中文区商店名「斟酌・Markdown 写作编辑器」；仓库名 `MDMdE`，
包名 `io.github.mr-drinking.mdmde`；署名一律写 Mr. Drinking。完整的命名表见 `docs/naming.md`。

**注意。** 包名在向 App Store Connect 上传过构建之后就不能再改。

## ADR-012 编辑器的功能按模块组织（已定，2026-12-08）

**结论。** 编辑器的每个功能（结构索引、语义样式与圆角底色、视口行号、列表续行、格式栏、表格辅助、链接编辑菜单、写作工具排除范围、滚动同步等）做成独立的模块：
有明确的建立与拆除时机，依赖通过初始化参数传入；`EditorTextView`、代理和 `EditorViewController` 只负责把事件转给模块。

模块之间直接调用方法，不用通知中心转一道：调用关系在代码里看得见，也能用编辑器跳转。

**壳层与多标签页保活（2026-12-08 定）。**
- `DocumentSession`：每个打开的文件唯一一个，持有 `UIDocument`、光标/滚动快照，并保活对应的 `EditorViewController`，切换标签页时不销毁重建，光标、滚动位置与撤销栈自然保留。
- `EditorTextView`：薄子类，只覆写必须子类化的能力——光标高度修正（`caretRect(for:)`）与 iOS 27 原生视口布局回调（`NSTextViewportLayoutControllerDelegate`，一律调 `super`）转发给 `LineNumberModule`。
- `EditorViewController`：负责模块装配/拆除、布局与行宽上限（Paper 规则），以及将 `UITextViewDelegate` / `NSTextContentStorageDelegate` / `NSTextStorageDelegate` 事件薄转发给对应模块。

**依据。** Paper 用这种结构维护了十一年，作者认为它避免了「一个巨大的文档控制器或文本视图」。
对 AI 代理也有利：一个模块一个文件，改动范围小，容易单独测试。

**与 Paper 的差别。** Paper 用故事板做依赖注入；我们的工程由 XcodeGen 生成，不用故事板，依赖在创建模块时传入。

**现状。** 正式工程按上述模块边界实现；实验 01 的单控制器原型保留归档。

## ADR-013 中文不做斜体（已定）

**结论。** 汉字没有斜体。编辑器和预览里，`*强调*` 包住的汉字都保持直立；同一段里的西文照常显示成斜体。

**做法。**

- 预览：样式表里加 `font-synthesis-style: none`。浏览器遇到没有斜体字形的字体，默认会把字形推斜来冒充斜体；
  这条样式把它关掉。有真斜体的西文字体不受影响，`<i>`、`<cite>` 这类默认斜体的标签同样适用。
- 编辑器：不给汉字做任何倾斜，不加倾斜矩阵。系统字体的斜体不含汉字，汉字落到苹方的正体上（模拟器上确认；iPad 真机上作者看过，汉字直立）。
  倾斜属性在 TextKit 2 下本来也不受支持（见 ADR-008）。
- 标记照常识别：`*` 仍然变淡，格式栏的斜体按钮仍然插入 `*` 或 `<em>`。源文件是标准 Markdown，不因这条决定而改变。

**已验证。** 预览在无头 Chromium 里实测（实验 02）：汉字的斜体与正体截图逐像素相同，西文仍是斜体，四个公式的渲染不变；
去掉这条样式后汉字会被推斜，说明起作用的正是它。

**真机复核**（都已完成，见下）。WKWebView 里用的是苹方，不是测试环境的文泉驿；编辑器里汉字是否确实保持直立（实验 01 第 15 项）。

**实验后填写**（2026-12-06，部分）。编辑器里的汉字：模拟器（iPad Pro 11 英寸 M5，iOS 27.2）上直立。`*中文 English 混排*` 里汉字落在苹方简体常规体，
字体矩阵没有倾斜，西文是 SF 的真斜体；日文环境下汉字落在冬青黑体，同样直立。截图放大一致，细节见实验 01 第 15 题
　WKWebView 里的汉字：真机（iPhone 13 mini，iOS 27.3）上直立。`*中文强调*`、`<i>`、`<cite>` 里的汉字，斜体与正体的截图逐像素相同，
`*English emphasis*` 不同（变斜了）；`font-synthesis-style` 的计算值是 `none`。iPad 未测，工具是实验 06
　编辑器里的汉字（2026-12-08 核对）：作者在 iPad Pro 12.9 英寸上看过第 15 题，汉字直立、西文变斜，没有问题

**后果。**

- 纯中文的 `*强调*` 在本 App 里没有可见的字形变化，只有标记变淡。需要醒目时用加粗。
- 同一份文档在 GitHub 网页上，汉字仍会被浏览器推斜。这是有意的差异：`AGENTS.md` 规则 9 管的是标记是否生效，不管字形。
- 这条样式对所有没有斜体字形的字体生效，日文、韩文的系统字体也一样。以后如果允许自选西文字体，要选带真斜体的，
  否则西文的斜体也会消失。

## ADR-014 Swift 6 语言模式（已定）

**结论。**

- 正式工程和 `Packages/` 一律用 Swift 6 语言模式。编译器跟着 Xcode 走：2026-12-05 是 Xcode 27.2 带的 Swift 6.4.2，
  它接受的语言模式是 4、4.2、5、6，6 是最新的。
- App 目标打开 Approachable Concurrency，默认隔离（Default Actor Isolation）设为 MainActor，代码默认在主线程运行。
  这两项是 Xcode 27.2 新建 App 模板的默认值；模板的语言模式仍是 5，我们改成 6。
- `Packages/` 里的逻辑包不设默认隔离，任何线程都能调用：语言服务、字数统计可能在后台用到它们。
- 实验保持 Swift 5，不迁移。它们是一次性的原型。

**依据。**

- 新工程只支持 iOS 27，没有旧代码要迁移，现在切成本最低；以后再切，要回头改已经写好的代码。
- Swift 6 模式把数据竞争变成编译错误。代码由代理写、一人验收，这类问题在审阅时最难看出来，出了问题也最难复现。
- 项目里有真实的跨线程场景：语言服务在后台队列的 JSContext 里运行（ADR-004），libgit2 的耗时操作在后台（ADR-005），
  `UIDocument` 读写文件要协调，预览与 WKWebView 之间要传消息。

**实测**（2026-12-05，在 Mac 上把现有代码换成 Swift 6 模式试编译）：

- `MarkdownCore`：没有错误和警告，29 个测试全过。已经切换（`swift-tools-version: 6.0`，`swiftLanguageModes: [.v6]`）。
- 实验 05：没有错误。
- 实验 01：1 个错误，控制器对 `NSTextContentStorageDelegate` 的遵从跨进了主 actor；打开 Approachable Concurrency 后消失
  （编译器把这个遵从推断为只在主线程）。
- 实验 03 的 Swift 宿主：没有错误，6 个警告，都是在后台队列和回调之间传递不能跨线程共享的值（`[String: Any]`、回调闭包、`self`）。
  正式实现要给语言服务设计好隔离，比如把它做成一个 actor（未验证）。

**备选。** 和 Xcode 模板一样用 Swift 5 模式加 Approachable Concurrency：迁移压力小，但数据竞争不会挡住构建。

**要验证。** 内容存储代理的遵从被推断为只在主线程之后，如果系统在后台线程调用它，Swift 6 模式下会在运行时报错，
而不是悄悄出错。预期系统只在主线程调用（未验证），正式工程上真机时留意。
