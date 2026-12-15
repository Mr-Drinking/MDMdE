# 实验 02：预览管线（WKWebView 里的 markdown-it）

**状态：已在无头 Chromium 里实测通过；2026-12-06 在 iPhone 13 mini（iOS 27.3）的 WKWebView 里复核了余下的四件事，都通过（见文末）。** iPad 还没跑。

## 实测结果（2026-12-05，Linux 上的 Chromium，开启 JIT）

| 项目 | 结果 |
| --- | --- |
| 需求覆盖 | YAML 头表格、任务列表、表格、脚注、行内与块级公式、`math` 代码块、两张 Mermaid 图、代码着色、`kbd` / `sub` / `sup` / `details`、提示块、本地图片，全部渲染成功 |
| CJK 强调 | `这是**“重点”**后文` 按规范保持原样；`<strong>` 写法生效 |
| 中文不做斜体 | `*中文强调*` 里的汉字保持直立（斜体与正体的截图逐像素相同），`*English*` 仍是斜体；`<i>`、`<cite>` 里的汉字同样直立；四个公式的渲染不受影响。对照组：去掉这条样式后，汉字会被浏览器推斜 |
| 滚动同步 | 跳到指定源码行后，对应标题距视口顶部 0.39 像素；反查行号误差 0.014 行；带小数的行号可以往返 |
| 过滤 | `<script>`、`onerror`、`javascript:` 链接、`<iframe>` 全部被去掉，恶意代码没有执行；去掉内容安全策略复测结果相同 |
| 长文 | 10.8 万字符的文档，生成 HTML 约 35 到 70 毫秒 |
| 体积 | `preview.js` 936 KB（压缩后 296 KB）；`mermaid.min.js` 5.6 MB（压缩后 1.6 MB），只在文档含 mermaid 代码块时加载。2026-12-09 起 Mermaid 改为自己打包、不带 ELK，`preview.js` 410 KB（压缩后 145 KB），`mermaid.min.js` 3.9 MB（压缩后 1.1 MB） |
| 主题 | 浅色、深色跟随系统；纯黑通过 `MDPreview.setOLED(true)` 切换 |

截图在 `screenshots/`。

## 怎么跑

```bash
npm install
```

```bash
node build.mjs
```

```bash
node test/verify.mjs
```

想用手试滚动同步，起一个静态服务后打开演示页（左边的文本框代表原生编辑器）：

```bash
npx --yes http-server dist -p 8123 -c-1
```

然后访问 `http://127.0.0.1:8123/demo.html`。

## 踩到的坑（已处理，接入时别再踩）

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

## 原生端怎么接

- `dist/` 整个目录放进 App 包，用自定义协议（`WKURLSchemeHandler`）提供给 WKWebView。
- 构建时按 esbuild 的 metafile 生成第三方声明：`dist/THIRD-PARTY-NOTICES.md` 给人看，`dist/third-party-notices.json` 给 App 的「法律信息」页。
  打进来的包许可证不在 `AGENTS.md` 第 5 条的白名单里、或者包里没有许可证文本，构建失败（生成器在 `scripts/third-party-notices.mjs`）。
- 渲染：`MDPreview.render(markdown, { line })`；编辑器滚动时：`MDPreview.scrollToLine(line)`，`line` 可带小数。
- 页内锚点：`MDPreview.scrollToAnchor(id)`（不带 `#`），`MDPreview.anchorTarget(id)` 只找不滚。点 `#` 链接时页面自己调它；
  App 的桥接脚本在 `.defaultClient` 世界，调不到这两个，对 `#` 链接只拦默认行为。
- 页面回传：`webkit.messageHandlers.preview` 收到 `{ type: 'scroll' | 'link' | 'rendered' | 'ready' }`。
- 需求里的三个选项：打开预览时传一次 `line`，即「打开时同步进度」；双向持续传，即「进度一直绑定」；
  不传，即独立存在。
- 中西文之间的间距靠样式表里的 `text-autospace: normal`（Safari 18.4 起支持），代码块除外。这样预览与编辑器里系统排版的效果一致，源文件不被改动。
- 中文不做斜体（ADR-013）靠样式表里的 `font-synthesis-style: none`：字体没有斜体字形时，浏览器不再把字形推斜。
  西文字体有真斜体，不受影响。
- 上线时把内容安全策略里 `img-src` 和 `media-src` 的 `*` 换成工作区文件的自定义协议，`*` 不包含自定义协议。

## 真机复核（2026-12-06，iPhone 13 mini，iOS 27.3）

由实验 06（`spikes/06-device-bench`）在原生宿主里自动测，点一次「全部运行」。原来列的四件事：

1. **iOS 27 对非安全来源的页面停用 JIT，自定义协议的页面受不受影响？不受影响，JIT 开着。** 同一份小基准，预览页 52 毫秒，
   关闭 JIT 的对照页 459 毫秒。Mermaid 两张图首次 452 毫秒（含载入 5.6 MB 的脚本），之后 40 毫秒；
   10 万字长文生成 HTML 之后每次 29 毫秒（关闭 JIT 是 167 毫秒）。
   与 WebKit 源码对得上：Safari 27.0 停用 JIT 的「增强安全」启发式只在主框架导航到非本机的 `http:` 地址时触发（见 ADR-003）。
2. **视频经 `WKURLSchemeHandler` 的分段请求：正常。** 93 个请求全部以 206 回应，自动拖到五个位置都准确落点。
3. **预览进程被系统终止后的重新载入：正常。** 网页进程申请到约 1.3 GB 时被终止（4 GB 内存的 iPhone）；
   按终止前的源码行号重新渲染，284 毫秒回到原来的行。
4. **中文不做斜体：符合预期。** 苹方的汉字斜体与正体截图逐像素相同，西文变斜。

数字和做法见实验 06 的 README。

## 接入原生宿主时要注意的（2026-12-06，见实验 06）

`dist/` 经自定义协议 `mdpreview://app/` 载入 WKWebView：页面正常就绪，内容安全策略的 `'self'` 认这个来源。
模拟器回答不了 JIT 的问题（模拟器里所有环境都有 JIT），要看上面真机的结果。另外两点：

- **DOMPurify 会删掉自定义协议的绝对地址。** `<img src="mdpreview://…">`、`<video src="mdpreview://…">`、`![](mdpreview://…)`
  过滤后都没有了 `src`（在预览页里实测）。文档用相对路径就没事；要让原生端改写成绝对地址，得给 DOMPurify 设 `ALLOWED_URI_REGEXP`。
- **程序滚动不一定立刻生效。** 在 WKWebView 里，刚载入的页面中的程序滚动、连着两次不等待的程序滚动，偶尔要零点几秒才到位，
  中间可能回跳到旧位置（模拟器上各见过一次）。`scrollToLine` 之后只忽略 200 毫秒内的滚动事件，若常见回跳，这个窗口不够。
  iPhone 13 mini 上的滚动同步测试没有出现回跳，跳转都在 3 毫秒内到位。

调研细节见 `docs/research/preview_and_language_service.md`。
