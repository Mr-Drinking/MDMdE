# 斟酌的预览前端

App和DeviceBench都直接打包本目录下的`dist/`。构建App不需要安装Node.js。渲染规则见[ADR-003](../../docs/decisions/003-preview-pipeline.md)，依赖与许可见[ADR-009](../../docs/decisions/009-license/dependencies.md)。

## 构建与验证

**验收已有产物。** 在`Web/Preview/`下运行。第一次跑WebKit测试时，在`npm ci`之后用`npx playwright install webkit`安装浏览器。

```bash
npm ci
node build.mjs --check
npm test
```

`--check`比对的是当前工作树。验收某个提交或标签时，在该版本的干净副本中执行，避免本机尚未提交的文件掩盖遗漏。若发现差异，先核对报出的路径和内容，再决定是否更新。

**更新产物。** 修改源码、依赖或构建脚本后，用`node build.mjs`生成产物，再运行`node build.mjs --check && npm test`。提交前用`git status --short`检查新增和删除的文件，将源码、锁文件和相应产物一起提交。替换失败时的处理见[ADR-007](../../docs/decisions/007-workspace/code-conventions.md#预览前端)。

**检查构建脚本。** `npm test`先跑[构建测试](test/build.test.mjs)和[强调测试](test/emphasis.test.mjs)、[YAML头测试](test/front-matter.test.mjs)、[公式测试](test/math.test.mjs)、[间距测试](test/autospace.test.mjs)，再用`node test/verify.mjs`跑WebKit回归。只跑构建测试可用`node --test test/build.test.mjs`。改动构建流程时，保留以下三类断言。

- **内容正确。** 在软链接依赖的副本中生成声明，校验组件和许可证，逐个确认列出的产物存在，再与仓库里的两份声明比对。
- **路径变化不影响结果。** 从其他目录经软链接启动，覆盖中文、空格和相对`TMPDIR`。演示服务能读取页面与样例，越界请求仍返回404。
- **失败不覆盖原件。** 在临时副本里改坏产物，检查命令要指出差异并保留改坏的文件。再分别让构建中途失败、声明替换失败，核对旧资源仍完整。

**手动试滚动同步。** 运行`node test/verify.mjs --serve`，打开终端打印的本机网址。左侧文本框模拟编辑器，右侧显示预览。按Ctrl+C结束。演示页来自`public/demo.html`，样例来自仓库顶层的`samples/`，两者都不进`dist/`。

## 维护注意事项

1. **Mermaid 源码不能放进 HTML 属性。** DOMPurify 会删掉值里含 `-->` 的属性，而那正是 Mermaid 的箭头。
   现在源码放在 `<pre>` 的文本节点里。
2. **设置 `<base>` 之后，页内锚点会跳走。** 为了让相对路径的图片能解析，页面用 `<base>` 指向文档所在目录；
   这会让 `#fn1` 这类脚注链接解析到别的地址，所以点按由脚本接管，自己滚动。
3. **Mermaid 自带的 `mermaid.min.js` 里有 Eclipse ELK（`EPL-2.0 OR GPL-3.0-or-later`，ADR-009 不收）。** 现在从 Mermaid 的 ESM 入口
   （`src/mermaid-entry.js`）自己打包，打包时删掉 ELK 排版器的注册（`build.mjs` 的 `noElk`）。图里写了 `layout: elk`、
   `flowchart-elk` 时，Mermaid 改用默认的 dagre，照样出图（`test/verify.mjs` 第 6 节）。升级 Mermaid 后构建报 `noElk` 的错，
   先看它注册排版器的 `registerDefaultLayoutLoaders` 写法变了没有。
4. **MathJax 4 不是 v3 那样的单文件。**（2026-12-13 升到 4.1.3，字体 NewCM，见 ADR-003）`tex-svg.js` 只带基础包，
   扩展和字形都按需从 `dist/vendor/mathjax/` 加载，所以加载器的路径要按预览页自己的地址算（`<base>` 已经指向文稿）。
   同步的 `tex2svg` 遇到没加载的部分会抛出「重试」，要用 `tex2svgPromise`。v3 全扩展版里自带的 8 个扩展要预载，
   允许 `\require` 的扩展清单在 `src/mathjax.mjs`，构建脚本按同一份清单复制文件。`test/verify.mjs` 第 1c 节测这些。
5. **标题 id 带 `user-content-` 前缀。**（2026-12-15，修复重构计划 2A）DOMPurify 会删掉和 `document` 属性同名的 `id`（`links`、`images` 等），
   `# content` 又和外壳的 `<article id="content">` 撞名。规则同 GitHub 的 `github-slugger`，文稿里的链接照常写 `#slug`，
   由 `MDPreview.anchorTarget` 解析（`test/verify.mjs` 第 8 节）。
6. **`mermaid.initialize` 是全局配置。**（同上）要和 `mermaid.render` 放在同一个串行任务里，否则画到一半换深浅色，
   排着队的图按新主题画、却存进旧主题的缓存键（`test/verify.mjs` 第 9 节）。

7. **强调、`www.`网址照 GitHub，不照 markdown-it。** `src/emphasis.mjs` 重写了 markdown-it 的 `scanDelims` 和配对，`src/bare-links.mjs` 补上 `www.` 开头的网址，规则见
   [ADR-003](../../docs/decisions/003-preview-pipeline.md#结论)。升级 markdown-it 后它们若不再起作用，`test/emphasis.test.mjs` 会失败。
   对照用例和编辑区共用，在 `Packages/MarkdownCore/Tests/MarkdownCoreTests/Fixtures/`，用 `node scripts/gen-github-fixtures.mjs` 重新取。
8. **编辑区切块、认公式照这里。** `MarkdownCore`的`BlockParser`是照markdown-it和`src/markdown.mjs`移植的。升级markdown-it、改了块的认法，重新生成产物以后在`Packages/MarkdownCore`里跑`swift test --filter BlockParityTests`，不过就跟着改。
   改了`mathPlugin`，还要在仓库根目录跑`node scripts/gen-math-fixtures.mjs`重新取答案，改到`MathParityTests`通过。
   markdown-it会拿同一行反复问「是不是公式的开头」，记在`state`上的东西不能被后来的盖掉。

## 原生端怎么接

- `dist/` 整个目录放进 App 包，用自定义协议（`WKURLSchemeHandler`）提供给 WKWebView。
- 构建时按 esbuild 的 metafile 生成第三方声明：`THIRD-PARTY-NOTICES.md` 给人看，`dist/third-party-notices.json` 给 App 的「法律信息」页。
  打进来的包许可证不在 `AGENTS.md` 第 5 条的白名单里、或者包里没有许可证文本，构建失败（生成器在 `scripts/third-party-notices.mjs`）。
- 渲染：`MDPreview.render(markdown, { line })`；编辑器滚动时：`MDPreview.scrollToLine(line)`，`line` 可带小数。
- 转屏、改窗口大小、开关边栏不用原生端管位置：正文那一栏变宽变窄时，页面自己滚回原来那一行，也不会当成人滚的上报。
- 正文宽度：`MDPreview.setMaxTextWidth(px)`，一行字最宽多少，和编辑区一样；不调就是设置里默认的那一档。
- 留白：`MDPreview.setContentInsets(top, bottom, anchorOffset, left, right, spaceAfterEnd)`。`anchorOffset`是滚到某一行时那一行停在哪，`top`比它多出来的是文首另外空着的，只有停在最顶时看得到；换算行号时算在正文开头那一行里。
- 从大纲跳到标题：先`scrollToLine(line)`，紧接着`MDPreview.flashHeading(line)`让那一行的标题弹一下，样子照系统查找的气泡，过后自己收掉。不是标题的行不弹。
- 断链检查和反向链接用`dist/links.js`（源码`src/links.mjs`）：`MDLinks.analyze(markdown)`交回一段JSON，列出链接、各在哪儿、有哪些锚点、标题各在哪一行（从大纲里删掉一节以前核对用）。
  App在`JSContext`里跑，那里没有`document`、`URL`、`setTimeout`，网页不加载它。解析规则在`src/markdown.mjs`，和预览共用：加语法扩展改这一处，`test/verify.mjs`第10节核对两边认得一样。
  哪些锚点跳得到，对照表是`test/anchors.json`，`Packages/MarkdownCore`的测试也用它。
- 待办：`MDPreview.setTasksEnabled(on)`说能不能点，不说就是不能。点了方框不会当场变，要由原生端在捕获阶段拦下`input[data-task]`的`click`，`data-task`是源码第几行（从0数），
- 代码块的拷贝按钮：`render`给Markdown认出的代码块套一层`.mdmde-code`、放`button.mdmde-copy`。点按要由原生端在捕获阶段接：拷旁边`pre > code`的字（去掉末尾那个换行），给按钮加`is-copied`换成勾。`toRichTextHtml`不带这一层。
  改好源码再调`MDPreview.setTask(line, done)`换过去。`render`的`serial`写在`<html>`的`data-render-serial`上，用来认出点的是哪一遍画的。规则见[ADR-003](../../docs/decisions/003-preview-pipeline.md#待办)。
- 页内锚点：`MDPreview.scrollToAnchor(id)`（不带 `#`），`MDPreview.anchorTarget(id)` 只找不滚。点 `#` 链接时页面自己调它；
  App 的桥接脚本在 `.defaultClient` 世界，调不到这两个，对 `#` 链接只拦默认行为。
- App通过`mdmde-preview-status`事件把就绪和渲染状态交给隔离的桥接脚本。滚动与链接由桥接脚本监听，统一通过`webkit.messageHandlers.preview`上报。
- 需求里的三个选项：打开预览时传一次 `line`，即「打开时同步进度」；双向持续传，即「进度一直绑定」；
  不传，即独立存在。
- 中西文间距由`src/autospace.mjs`在画好以后加，规则照编辑区，见[ADR-003](../../docs/decisions/003-preview-pipeline.md)。规则表`src/autospace-table.mjs`和测试的答案`test/autospace.json`都是从模拟器里量来的，不手改：
  系统改了排法，App的`AutospaceTests`会失败，在仓库根目录跑`node scripts/gen-autospace-table.mjs <模拟器UDID>`重新量，再照新的答案改`src/autospace.mjs`。
- 中文不做斜体（ADR-013）靠样式表里的 `font-synthesis-style: none`：字体没有斜体字形时，浏览器不再把字形推斜。
  西文字体有真斜体，不受影响。
- 内容安全策略的`img-src`和`media-src`允许工作区资源协议`mdmde-asset:`，默认拦截远程媒体。`public/index.html`里这一句和`MarkdownCore.RemoteMediaPolicy`默认的一字不差，用户在设置里选了放行时App整句替换；改了一处要改另一处，`RemoteMediaTests`会核对。

## 实验02的验证记录

以下是迁移前的实验结果，截图见[test/screenshots/](test/screenshots/)。这组真机数据只覆盖当时的iPhone版本。

### 实测结果（2026-12-05，Linux 上的 Chromium，开启 JIT）

| 项目 | 结果 |
| --- | --- |
| 需求覆盖 | YAML 头表格、任务列表、表格、脚注、行内与块级公式、`math` 代码块、两张 Mermaid 图、代码着色、`kbd` / `sub` / `sup` / `details`、提示块、本地图片，全部渲染成功 |
| CJK 强调 | `这是**“重点”**后文` 按规范保持原样；`<strong>` 写法生效 |
| 中文不做斜体 | `*中文强调*` 里的汉字保持直立（斜体与正体的截图逐像素相同），`*English*` 仍是斜体；`<i>`、`<cite>` 里的汉字同样直立；四个公式的渲染不受影响。对照组：去掉这条样式后，汉字会被浏览器推斜 |
| 滚动同步 | 跳到指定源码行后，对应标题距视口顶部 0.39 像素；反查行号误差 0.014 行；带小数的行号可以往返 |
| 过滤 | `<script>`、`onerror`、`javascript:` 链接、`<iframe>` 全部被去掉，恶意代码没有执行；去掉内容安全策略复测结果相同 |
| 长文 | 10.8 万字符的文档，生成 HTML 约 35 到 70 毫秒 |
| 体积 | `preview.js` 936 KB（压缩后 296 KB）；`mermaid.min.js` 5.6 MB（压缩后 1.6 MB），只在文档含 mermaid 代码块时加载。2026-12-09 起 Mermaid 改为自己打包、不带 ELK，`preview.js` 410 KB（压缩后 145 KB），`mermaid.min.js` 3.9 MB（压缩后 1.1 MB） |
| 主题 | 浅色、深色跟随系统；页面不铺底色，露出网页视图的底色；纯黑背景由原生给，`MDPreview.setOLED(true)` 只把代码块、边框压暗 |

### 真机复核（2026-12-06，iPhone 13 mini，iOS 27.3）

由实验 06（`spikes/06-device-bench`）在原生宿主里自动测，点一次「全部运行」。原来列的四件事：

1. **iOS 27 对非安全来源的页面停用 JIT，自定义协议的页面受不受影响？不受影响，JIT 开着。** 同一份小基准，预览页 52 毫秒，
   关闭 JIT 的对照页 459 毫秒。Mermaid 两张图首次 452 毫秒（含载入 5.6 MB 的脚本），之后 40 毫秒；
   10 万字长文生成 HTML 之后每次 29 毫秒（关闭 JIT 是 167 毫秒）。
   与 WebKit 源码对得上：Safari 27.0 停用 JIT 的「增强安全」启发式只在主框架导航到非本机的 `http:` 地址时触发（见 ADR-003）。
2. **视频经 `WKURLSchemeHandler` 的分段请求：正常。** 93 个请求全部以 206 回应，自动拖到五个位置都准确落点。
3. **预览进程被系统终止后的重新载入：正常。** 网页进程申请到约 1.3 GB 时被终止（4 GB 内存的 iPhone）；
   按终止前的源码行号重新渲染，284 毫秒回到原来的行。
4. **中文不做斜体：符合预期。** 苹方的汉字斜体与正体截图逐像素相同，西文变斜。

数字和做法见[实验06的README](../../spikes/06-device-bench/README.md)。

### 接入原生宿主时要注意的（2026-12-06，见实验 06）

`dist/` 经自定义协议 `mdpreview://app/` 载入 WKWebView：页面正常就绪，内容安全策略的 `'self'` 认这个来源。
模拟器回答不了 JIT 的问题（模拟器里所有环境都有 JIT），要看上面真机的结果。另外两点：

- **DOMPurify 会删掉自定义协议的绝对地址。** `<img src="mdpreview://…">`、`<video src="mdpreview://…">`、`![](mdpreview://…)`
  过滤后都没有了 `src`（在预览页里实测）。文档用相对路径就没事。链接上放行斟酌自己的四种地址，图片、音视频不放行，规则见[ADR-003](../../docs/decisions/003-preview-pipeline.md#对不可信文稿设防)。
- **程序滚动不一定立刻生效。** 在 WKWebView 里，刚载入的页面中的程序滚动、连着两次不等待的程序滚动，偶尔要零点几秒才到位，
  中间可能回跳到旧位置（模拟器上各见过一次）。`scrollToLine` 之后只忽略 260 毫秒内的滚动事件，若常见回跳，这个窗口不够。
  iPhone 13 mini 上的滚动同步测试没有出现回跳，跳转都在 3 毫秒内到位。

调研细节见 `docs/research/preview_and_language_service.md`。
