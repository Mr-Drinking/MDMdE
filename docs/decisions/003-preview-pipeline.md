# ADR-003 预览管线：WKWebView 里的 markdown-it（已验证，iPhone 真机已复核）

[返回技术决策目录](../decisions.md)

**结论。** 预览是一个随包分发的网页：markdown-it 加插件、MathJax（`mathjax@4.1.3`，代码 Apache-2.0，字形许可证见 ADR-009）、Mermaid、highlight.js、DOMPurify、
github-markdown-css。滚动同步用「块级元素带源码行号、相邻标记之间插值」的做法。

**预览资源。** 前端在`Web/Preview/`，App从包内的`dist/index.html`加载页面。构建和样例目录的约定见[ADR-007](007-workspace/code-conventions.md#预览前端)。

**数学公式引擎变更（2026-12-08：KaTeX → MathJax）。** 真机实测发现 `@vscode/markdown-it-katex` + KaTeX 对复杂 LaTeX 环境、化学式（`\ce`）、无空行紧接段落的 `$$` 块、`\(...\)`/`\[...\]` 及部分中文紧邻公式兼容性不佳。改用单文件离线全扩展的 `mathjax@3.2.2`（`es5/tex-svg-full.js`，Apache-2.0，无外部字体请求），并与 Mermaid 一样按需懒加载（无公式文档零开销）；TeX 源码先写入 DOMPurify 过滤后的文本节点再由 MathJax 本地转成 SVG，避免属性过滤风险；Mermaid 恢复自然比例卡片展示（取消强制放大，保留 `min(100%, naturalWidth)`，不叠加按钮交互）。

**升级到 MathJax 4（2026-12-13）。** `mathjax@4.1.3`，字体跟上游默认用 NewCM（`@mathjax/mathjax-newcm-font`），化学式另带
`@mathjax/mathjax-mhchem-font-extension`。图的是更全的数学符号（小写黑板体、西里尔字母等 v3 会退回系统字体的字符）和与上游一致。
与 v3 的差别和对应做法：
- v3 的 `es5/tex-svg-full.js` 是单文件全扩展；v4 的 `tex-svg.js` 只带基础包，字形也拆成约 40 个按需加载的文件。构建脚本保留 MathJax 加载器的目录结构，
  整套放进 `dist/vendor/mathjax/`（主脚本、`ui/safe`、`a11y/assistive-mml`、允许的 TeX 扩展、NewCM 全部 SVG 字形、mhchem 字形）。
  `<base>` 指向文稿目录，加载器的路径要按预览页自己的地址解析（`src/mathjax.mjs`）。
- v3 全扩展版里自带、v4 不会自动加载的扩展（`cases`、`mathtools`、`upgreek` 等 8 个）启动时预载；其余扩展靠 `\require` 和自动加载，
  只放行随包分发的那些，不放行 `texhtml`、`setoptions`。构建脚本和预览页共用 `src/mathjax.mjs` 里的同一份清单。
- 同步的 `tex2svg` 遇到还没加载的字形或扩展会抛出「重试」，改用 `tex2svgPromise`；MathJax 4 自己会把并发的转换排队。
- 无障碍沿用 v3 的隐藏 MathML 交给系统朗读；v4 的语音、盲文和公式浏览要另起 Web Worker，关掉。
- 体积：MathJax 全部 11.7 MB（gzip 3.7 MB），v3 是 2.29 MB（gzip 0.72 MB）。只在文稿里有公式时加载，用到哪块字形才读哪块。
- `test/verify.mjs` 第 1c 节：14 个公式（化学式、mathtools、黑板体小写、哥特体、西里尔字母等）都要排出 SVG 路径，不出错误框、不退回系统字体，
  扩展和字形都从包内取到、不向外请求；`\require{setoptions}` 要报错且不发请求。iOS 27.2 模拟器构建通过；真机上的外观、长文里视口外公式的补渲染、
  VoiceOver 朗读还没看（未验证）。

**已验证。** 见[预览前端的验证记录](../../Web/Preview/README.md)：需求里的每种语法都渲染成功；同步误差小于一个像素；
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
- DOMPurify 禁用 `style` 属性、`autoplay`，去掉表单控件和非任务列表的 `<input>`；MathJax 载入 `safe` 扩展，`\require` 只放行随包分发的扩展（2026-12-13）。
- 公式和 Mermaid 按源码缓存、单页设上限、只渲染视口附近；网页进程连续崩溃两次就停止自动重载，提示用户手动重新载入。
- 验证：这批改动由另一个代理（Antigravity）用 macOS 上的 WKWebView 跑过一组探针（导航拦截、桥接隔离、`style`、表单控件、`autoplay` 都通过），
  `Web/Preview/test/verify.mjs`的过滤和内容安全策略回归已在Playwright WebKit通过。iOS真机上的这组探针未验证。

**2026-12-15 补：标题锚点同 GitHub，Mermaid 换深浅色不串色（修复重构计划 2A）。**
- **标题 id**：规则按 GitHub 用的 `github-slugger`：转小写；只留字母（Unicode 的 Alphabetic）、组合附加符号、十进制数字、连接标点（如 `_`）、
  连字符和 ASCII 空格；空格逐个换成连字符，不合并、不去首尾（`# Q & A` → `q--a`，`# 第一章 · 总论` → `第一章--总论`，`# 🚀 Features` → `-features`）。
  同名标题顺延 `-1`、`-2`，顺延出来的号和已有的撞了（`# a`、`# a-1`、`# a`）就接着往后数（第三个是 `a-2`）。
  id 加 `user-content-` 前缀（同 GitHub），文稿里的链接照常写 `#slug`。标题里的公式按源码算（`# 质能 $E=mc^2$` → `质能-emc2`），这是照 GitHub 推断的，没在 GitHub 上核对。
- **为什么加前缀**：DOMPurify 默认删掉值和 `document`、`<form>` 的属性同名的 `id`、`name`（防 DOM Clobbering），`# Links`、`# Images`、`# Name`
  这类标题原先没有 id，点目录链接没反应；`# content` 又和外壳的 `<article id="content">` 撞名，跳到页首。
- **解析**：`MDPreview.anchorTarget(rawId)` 先找 `user-content-<id>`（大小写不同也算，标题 id 全是小写），再在 `#content` 里找原样的 `id`、`name`
  （脚注 `fn1`、`fnref1` 和原始 HTML 的锚点不加前缀）；`scrollToAnchor` 滚过去，找不到时空锚点和 `#top` 回到页首（同浏览器）。
- **App 里只滚一次**：原先桥接脚本（`.defaultClient`）和 `preview.js`（`.page`）都接管 `#` 链接、各滚一次。现在桥接脚本只拦默认行为，
  解析和滚动只在 `preview.js` 做：桥接脚本拿不到 `.page` 世界的 `window.MDPreview`，规则也只维护一份。
- **Mermaid 换深浅色**：`mermaid.initialize` 改的是全局配置，原先在串行队列外调用。画到一半切深浅色，排着队的图按新主题画、却存进旧主题的缓存键，
  切回来拿到颜色不对的图。现在每张图在队列里先按自己的主题 `initialize` 再 `render`。Mermaid 另按「轮」计数：`render()` 和切深浅色各开一轮，
  新一轮作废旧一轮；不动 `renderGeneration`（动了会打断公式渲染、断开屏外公式的按需渲染，`render()` 也会漏发 `rendered`）。
  `render()` 等最新一轮画完再上报 `rendered` 和第二次 `scrollToLine`。
- **和链接语言服务的差别（留到接入时处理）**：实验 03 用的 VS Code `githubSlugifier` 去首尾空格、同名顺延不查撞号、正则按较旧的 Unicode 版本，
  取标题文字时还把图片的替代文字算进去。接入时给它传一个和预览一致的 slugifier；标题文字的取法在它内部，改不了，差别只能记在这里。
- **验证状态**：`test/verify.mjs` 第 7 节改为带前缀，新加第 8 节（锚点）、第 9 节（Mermaid 换深浅色），Playwright WebKit 下连跑 3 轮通过。
  第 9 节给 `mermaid.render` 加 150 ms 延迟，保证切换落在排队途中；旧实现上 3 轮都失败（切回浅色后 8 张图里 7 张是深色）。
  iPhone 13 mini（iOS 27.3 模拟器）上用一条不入库的临时 UI 用例点「全特性样例.md」预览里的脚注引用和返回箭头，都滚到位、没有离开预览。真机未验证。

**2026-12-16 补：预览按会话判断换没换文稿，起始行用到时再取（修复重构计划 2B）。**
- **按会话判断**：`GFMPreviewWebView` 带上会话的身份（`ObjectIdentifier(session)`），协调器按它判断换没换文稿，不再按路径。
  同一个会话换了路径（外部改名、移动）只跟上新路径（截图、滚动闭包里的守卫也按会话比），不清阅读位置、不当成新文稿重排、不复位熔断横幅。
  基地址从用过的值换成别的（跨目录移动）时，保留阅读位置重排一次：只换 `<base>` 不会让 WebKit 重新请求已经解析过的图片和视频。
  文稿页的 `previewCrashed` 也改成换了会话才复位。
- **起始行用到时再取**：原先 `DocumentTabView` 在 `.onChange(of: path)`、`.onChange(of: display)` 里更新 `previewInitialLine`，这两个回调晚于这一轮的
  `updateUIView`：同一个标签页换文稿那一帧，已经加载好的预览按「新文稿 + 上一篇的行号」排了。现在 `initialLine` 是闭包，
  协调器在外壳加载好、换了文稿时才调用，取会话的 `previewStartLine(for:)`：这个窗口在仅预览里滚到的那一行，没有就按编辑区此刻的顶行（不新建编辑器）。
- **没修的空档**（2026-12-16 已修：修复重构计划 3E-6 第 3 件，`e3a3f25`；现在的做法见 ADR-007「会话与保存」的「外部移动」）：「文件」App 改名、移动打开着的文稿以后，会话迁移到新路径要等重扫工作区，这期间标签页用旧路径取不到会话，文稿页闪一下、预览整个重建
  （模拟器上量到网页视图换了一个）。重建的预览从会话记下的阅读位置开始，阅读位置不丢；空档本身留作后续（`docs/pitfalls.md`「剪贴板、拖放与文件」）。
  现在会话记下搬走之前的地址，这一小段里按旧路径照样取得到会话，还是那个网页视图，阅读位置不用再靠重建接上。
- **验证状态**：iOS 27.3 模拟器 `MDMdEModelTests` 里托管文稿页的两条用例：换到另一篇已经在别的窗口打开的文稿，预览从它自己的位置开始（旧实现上从上一篇的第 120 行开始）；
  外部改名、跨目录移动以后预览留在原处、基地址换到新目录。协调器按会话判断另有一条白盒用例。真机未验证。
