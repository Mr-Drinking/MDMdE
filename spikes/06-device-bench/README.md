# 实验 06：真机复核宿主（预览管线与链接语言服务）

一个能装到 iPad、iPhone 上的 App，把[预览页](../../Web/Preview/README.md)和实验03（链接语言服务）放进真正的原生宿主里跑，数字直接显示在界面上。

## 要回答的问题（结论写进 `docs/decisions.md` 的 ADR-003、ADR-004）

1. iOS 27 对非安全来源的页面停用 JIT。经自定义协议（`WKURLSchemeHandler`）载入的预览页，JIT 还开着吗？
2. 真机上 Mermaid 要多久？两张图的首次渲染（含载入 5.6 MB 的 `mermaid.min.js`）和之后各多少；10 万字长文生成 HTML 多少？
3. 视频经自定义协议播放时，分段请求（Range）能不能让进度条正常拖动？
4. 预览的网页进程被系统终止之后，能不能重新载入并回到原来的位置？要多久？网页进程用到多少内存会被终止？
5. 链接语言服务在真机的 JSContext（没有 JIT）里：1,000 篇笔记的首次索引、路径补全、断链检查、移动文件后的引用修改各多少毫秒，App 多用多少内存？
6. 顺带：WKWebView 里 `*中文*` 的汉字是否保持直立（ADR-013）；编辑器驱动预览滚动时，程序滚动多久生效、会不会回跳。

## 装到 iPad 上（作者做，大约十分钟）

1. 签名：`spikes/` 下若还没有 `Signing.local.xcconfig`，新建一个，写一行 `DEVELOPMENT_TEAM = 你的团队 ID`（见 `../Signing.xcconfig`）。给实验 01 建过就不用再建。
2. 生成并打开工程：

   ```bash
   cd spikes/06-device-bench && xcodegen generate && open DeviceBench.xcodeproj
   ```

3. Xcode 顶部选 iPad 作为运行目标，按 ⌘R。方案的「运行」已经设成 Release（量耗时用）。iPad 要开着「开发者模式」；
   用个人团队签名时，第一次要在 iPad 的「设置 → 通用 → VPN 与设备管理」里信任开发者。
4. 装好后在 Xcode 里点停止（断开调试器），从 iPad 主屏幕打开「真机复核」。
5. **预览页**：点「全部运行」。一两分钟，跑的时候别切换标签页、别锁屏（网页不在屏幕上时 WebKit 会降低它的优先级）。
   最后一步会故意让网页进程耗尽内存，系统把它终止之后预览区会白一下再恢复，这是测试的一部分。
   这一步会挤占整台 iPad 的内存，后台的 App 可能被系统关掉，跑之前把别的 App 里没存的东西存好。
   第一次运行会先现场生成一段约 30 MB 的测试视频（iPhone 13 mini 上约 21 秒）。跑完点「复制结果」，粘贴到备忘录或直接发过来。
6. **语言服务**：先从多任务界面把 App 划掉再打开（内存要在干净的进程里量，同一个进程里先跑过别的，数字会偏），
   切到「语言服务」，选 1,000 篇、磁盘，点「运行」，跑完点右上角的复制按钮。想要「内存」模式的数字，同样先划掉 App 再跑。

### 看哪里的数字

| `decisions.md` 里的空 | 看哪里 |
| --- | --- |
| ADR-003 自定义协议页面的 JIT | 预览页「JIT 判断」最后的结论。拿预览页本身与「自定义协议 + 关闭 JIT（对照组）」比 |
| ADR-003 真机上 Mermaid 耗时 | 「渲染耗时」里全特性样例 · 默认配置：首次 Mermaid（含载入脚本）和之后 3 次 |
| ADR-003 视频拖动 | 「视频与分段请求」的结论；另外可以点「只显示，不计时 → 视频页」手动拖，画面上的秒数应与进度条一致 |
| ADR-003 进程终止后的表现 | 「网页进程终止」里「网页进程被终止」那一行：多久重新渲染完、多久回到原位、终止前申请了多少内存 |
| ADR-004 首次索引、补全、内存 | 语言服务页的表格和「内存」一节；页面下方附了实验 03 在 Linux 的 jsc 上关闭 JIT 的数字作对照 |
| ADR-013 WKWebView 里的汉字 | 「中文不做斜体」：四行都打勾就符合预期 |

## 真机上的结果（2026-12-06，iPhone 13 mini）

iPhone 13 mini（iPhone14,4，4 GB 内存），iOS 27.3（24C5058a），Release 构建，从主屏幕启动。预览页的「全部运行」和
语言服务页（1,000 篇、磁盘工作区、刚启动的进程）都已跑；iPad 还没跑。

**结论：自定义协议的预览页有 JIT；视频拖动正常；网页进程被终止后 0.3 秒回到原来的行；汉字不变斜。
语言服务在没有 JIT 的 JSContext 里首次索引约 0.5 秒、路径补全 32 ms，App 只多用约 23 MB。**

### JIT 判断

| 环境 | 合计 | 判断 |
| --- | ---: | --- |
| 预览页本身（自定义协议，默认配置） | 52 ms | 开着（对照组的 11%） |
| 自定义协议 + 关闭 JIT（对照组） | 459 ms | — |
| 模拟的 https 页面 | 50 ms | 开着 |
| 模拟的 http 页面 | 55 ms | 开着 |
| App 内的 JSContext | 527 ms | 关着（对照组的 115%） |

JSContext 与对照组相当，说明对照组确实只剩解释器，判断方法成立。模拟的 http 页面也有 JIT：iOS 27 对 http 页面停用 JIT 的规则
（WebKit bug 324968）在 `loadSimulatedRequest` 的载入上没有生效；真实的网络载入没有测，预览也用不到 http。

### 预览渲染（毫秒）

| 样例 | 配置 | 页面就绪 | 首次 HTML | 首次 Mermaid（含载入脚本） | 之后 HTML | 之后 Mermaid | 首次端到端 | 之后端到端 |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 全特性样例 | 默认 | 77 | 65 | 452 | 7 | 40 | 528 | 62 |
| 10 万字长文 | 默认 | 35 | 48 | — | 29 | — | 163 | 129 |
| 全特性样例 | 关闭 JIT | 318 | 40 | 539 | 18 | 112 | 614 | 138 |
| 10 万字长文 | 关闭 JIT | 19 | 180 | — | 167 | — | 296 | 274 |

JIT 让长文生成 HTML 快约 6 倍（29 对 167 ms），之后的 Mermaid 快约 3 倍（40 对 112 ms）；首次载入 Mermaid 两者相近
（452 对 539 ms）。模拟器上「关闭 JIT 首次反而更快」的现象，真机上没有出现。只跑了一次。

### 其余各项

- 视频：生成 28.8 MB 用了 21 秒（只在第一次）。取得元数据 88 ms；拖到 20、5、27.5、12.25、1 秒都准确落点，每次 6～92 ms，
  之后静音播放正常。93 个请求全部带 Range、全部以 206 回应，只取了 2.8 MB。
- 滚动同步：五次跳转都在 3 ms 内到位；连续跟随最多落后一步，停下后 1 ms 到位，没有回传消息。
- 进程终止：模拟（只清空页面）550 ms 渲染完、567 ms 回到原来的行。真的终止：网页进程申请到约 1,280 MB 时
  （另加页面本身占的内存）被系统终止，代理方法被调用，266 ms 渲染完、284 ms 回到第 1500.50 行（终止前 1500.51）。
- 中文不做斜体：四项都符合预期，`font-synthesis-style` 的计算值是 `none`。

### 链接语言服务（1,000 篇笔记，磁盘工作区，经 Swift 宿主读文件）

| 步骤 | iPhone 13 mini | 对照：实验 03，Linux 的 jsc 关闭 JIT |
| --- | ---: | ---: |
| 生成工作区（写 1,022 个文件） | 413 ms | — |
| 载入脚本（1.2 MB）并初始化 | 49 ms | — |
| 首次索引 + 标题搜索 | 494 ms | 429 ms |
| 路径补全 | 31.9 ms | 26.1 ms |
| 路径补全（再一次） | 32.2 ms | — |
| 标题锚点补全 | 0.7 ms | 0.8 ms |
| 大纲 | 0.2 ms | 0.2 ms |
| 断链检查 | 3.5 ms | 5.4 ms |
| 移动文件后的引用修改 | 565 ms | 604 ms |

全部检查通过。真机的 JSContext 没有 JIT，速度与 Linux 上关闭 JIT 的 jsc 相当；首次索引还包含经 Swift 宿主读 1,000 个文件。
路径补全再做一次没有变快（模拟器上有 JIT，第二次快一半）。

内存（App 进程的 phys_footprint）：开始前 28.6 MB，载入脚本后 37.5 MB，各步骤期间最高 52.7 MB，全部做完 51.2 MB，
共多用约 23 MB；垃圾回收之后不变。离系统给本进程的上限还有约 2 GB。**模拟器上同样的操作多用约 120 MB，
模拟器的内存数字不能代表真机。** 5,000 篇和「内存工作区」模式没在真机上测。

## 模拟器上的结果（2026-12-06）

Mac（Apple M5，16 GB，macOS 27.3），Xcode 27.2，iPhone 18 Pro 模拟器（iOS 27.2，24B8117），Release 构建。
**模拟器跑在 Mac 上：模拟器里连 JSContext 都有 JIT，网页进程也没有内存上限，所以 JIT 和内存两类问题只有真机能回答。**
下面的数字用来确认工具本身可用，并给真机结果一个参照。

### 预览渲染（毫秒）

WebKit 在这里的 `performance.now()` 只精确到 1 毫秒，个位数的数字看个大概。端到端是原生端看到的往返时间：
传入文档、渲染、Mermaid、排版到下一帧、结果传回。

| 样例 | 配置 | 首次 HTML | 首次 Mermaid（含载入脚本） | 之后 HTML | 之后 Mermaid | 首次端到端 | 之后端到端 |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 全特性样例 | 默认 | 82 | 463 | 4 | 29 | 550 | 43 |
| 10 万字长文 | 默认 | 24 | — | 16 | — | 81 | 71 |
| 全特性样例 | 关闭 JIT | 22 | 279 | 12 | 69 | 306 | 85 |
| 10 万字长文 | 关闭 JIT | 86 | — | 84 | — | 145 | 136 |

「之后」是三次的中位数。表里是三次完整运行中第二次的数字。波动最大的是默认配置的首次：首次 HTML 29～82 ms，
首次 Mermaid 342～560 ms；其余各项三次相差几毫秒。值得留意的一点：**首次**载入 Mermaid 时，关闭 JIT 反而更快
（三次都是：276～280 对 342～560 毫秒），热起来之后才是 JIT 快（28～29 对 69～72 毫秒）。推测是一次性执行的大段初始化代码，编译的开销大于收益（未验证）；
真机上没有这个现象，见上一节。

### JIT 判断（同一份小基准的总耗时）

| 环境 | 合计 |
| --- | ---: |
| 预览页本身（自定义协议，默认配置） | 27 ms |
| 自定义协议 + 关闭 JIT（对照组，`securityRestrictionMode = .maximizeCompatibility`） | 232 ms |
| 模拟的 https 页面（`loadSimulatedRequest`） | 28 ms |
| 模拟的 http 页面 | 29 ms |
| App 内的 JSContext | 29 ms |

对照组慢了约 8 倍，说明这个开关确实关掉了 JIT，判断方法可用。模拟器上其余环境（包括 http 页面和 JSContext）都有 JIT，
所以**模拟器回答不了问题 1**，要看真机。

### 视频与分段请求

现场生成的视频 29.2 MB，取得元数据 127 ms；自动拖到 20、5、27.5、12.25、1 秒，五次都正好落在目标位置，每次 6～52 ms，
之后静音播放正常。播放器一共发了 159 个请求，全部带 Range、全部以 206 回应，30 MB 的文件只取了约 3 MB。

### 滚动同步与进程终止后的恢复

- 程序跳转（间隔 0.6 秒，五次）都在 2 ms 内到位；每 16 毫秒滚一次的连续跟随，途中最多落后一步，停下后 1 ms 到位，
  没有多余的滚动消息回传。
- 模拟终止（只清空页面）：448 ms 重新渲染完，465 ms 回到第 1500.50 行（终止前 1500.51）。
- 真的终止：在 Mac 上用 `kill -9` 杀掉这台模拟器的 WebContent 进程，`webViewWebContentProcessDidTerminate` 被调用，
  688 ms 重新渲染完，722 ms 回到第 1500.50 行。模拟器上耗尽内存的办法终止不了网页进程（分配到 1 GB 的上限仍然活着），
  所以「全部运行」在模拟器上跳过这一步，真机上才做。

### 中文不做斜体

`*中文强调*`、`<i>`、`<cite>` 里的汉字，斜体与正体的截图逐像素相同；`*English emphasis*` 不同（变斜了）；
`font-synthesis-style` 的计算值是 `none`。与实验 02 在 Chromium 里的结论一致（模拟器的字体，真机待复核）。

### 链接语言服务（1,000 篇笔记，每种模式单独一个进程）

| 步骤 | 磁盘（Swift 宿主） | 内存工作区 | 对照：实验 03，Linux 的 jsc 关闭 JIT |
| --- | ---: | ---: | ---: |
| 载入脚本（1.2 MB）并初始化 | 30 ms | 43 ms | — |
| 首次索引 + 标题搜索 | 90 ms | 49 ms | 429 ms |
| 路径补全 | 9.0 ms | 7.0 ms | 26.1 ms |
| 路径补全（再一次） | 4.6 ms | 4.3 ms | — |
| 标题锚点补全 | 0.6 ms | 0.6 ms | 0.8 ms |
| 大纲 | 0.1 ms | 0.2 ms | 0.2 ms |
| 断链检查 | 2.1 ms | 2.1 ms | 5.4 ms |
| 移动文件后的引用修改 | 101 ms | 75 ms | 604 ms |
| App 进程多用的内存（phys_footprint） | +120 MB | +119 MB | — |

全部检查通过（补全里有 `note-0.md` 和中文文件名，断链报出 `link.no-such-file`，引用修改指向 `archive/`）。
模拟器的 JSContext 有 JIT，这些是开 JIT 的数字；真机上预计慢几倍，可以参照对照列。磁盘与内存两列之差就是 Swift 宿主读文件的开销，
1,000 篇约 40 ms。5,000 篇（磁盘）：首次索引 369 ms，路径补全 26 ms，引用修改 453 ms，内存 +277 MB。
光是建 JSContext 并载入 `mdls.js` 就多出约 30 MB；内存随笔记数大致按「固定开销加每篇约 40 KB」增长（只有两个点，粗估）。

## 做法

- **页面怎么来的。** `project.yml`分别打包`Web/Preview/dist/`和仓库顶层的`samples/`。预览页和脚本由`BundleSchemeHandler`从包内`dist/`读取。
  `mdpreview://app/samples/…`从独立的样例目录取文稿与附件，`media/…`对应缓存目录里生成的视频。分段请求按 HTTP 的规矩回应
  （206、`Content-Range`、`Accept-Ranges`），文件分 512 KB 一块送出，WebKit 叫停（`stop`）之后不再回调。
- **JIT 怎么判断。** JavaScript 没有查询 JIT 的接口，只能比速度：`Resources/jit-probe.js` 里有五段小基准（整数循环、浮点与 Math、
  对象属性、正则、字符串）。对照组用 iOS 26.4 起的 `WKWebpagePreferences.securityRestrictionMode = .maximizeCompatibility`，
  SDK 头文件写明它 “JavaScript JIT compilation disabled (interpreter-only execution)”。总耗时不到对照组的一半算开着，
  超过四分之三算关着。临时的网页放进界面里跑，不在屏幕上的网页会被 WebKit 降低优先级。
- **渲染怎么计时。** 用 `callAsyncJavaScript` 把文档作为参数传进去，调用 `MDPreview.render`，取它回传的生成 HTML 与 Mermaid 耗时；
  另外在原生端量整个往返，包括排版到下一帧。每次计时前重新载入页面，首次的数字才是冷的。
- **进程终止怎么恢复。** 页面滚动时回传顶部的源码行号（带小数），原生端记住最后一个。`webViewWebContentProcessDidTerminate` 里
  重新载入预览页，按这个行号重新渲染，再等滚动位置真正到位（1.5 秒还没到就补滚一次，至今没有用上）。
  「真的终止」让页面每轮申请 4 块 64 MB 并逐页写入，直到系统终止网页进程。
- **语言服务。** 磁盘模式按 `make-workspace.js` 的规则在缓存目录写出同样的笔记，由实验 03 的
  `host-swift/MarkdownLanguageService.swift`（原文件直接参与编译）读文件；内存模式在 JSContext 里直接运行 `make-workspace.js`，
  步骤与 `test/jsc-driver.js` 相同。时间在服务队列的回调里截止。内存是 App 进程的 `phys_footprint`，另有一个采样器每 2 毫秒
  采一次，记下每一步期间的最高值。
- **自动运行。** 启动参数 `-autorun preview`、`-autorun language`、`-autorun all`，或单项 `-autorun preview:jit`
  （还有 `render`、`video`、`scroll`、`italics`、`simulate`、`real`），结果写进 App 的「文稿」目录（`preview-results.md`、
  `language-service-<模式>-<篇数>.md`）。模拟器上用 `xcrun simctl get_app_container <设备> io.github.mr-drinking.mdmde.spike.DeviceBench data` 取。
  `-workspace memory`、`-noteCount 5000` 改语言服务的设置。

## 踩到的坑（已处理，接入正式工程时别再踩）

1. **DOMPurify 会删掉自定义协议的绝对地址。** `mdpreview://…` 不在它默认的地址白名单里：`<img src>`、`<video src>`、
   Markdown 的 `![](…)` 写成绝对地址时，`src` 都被删掉（2026-12-06 在模拟器的预览页里实测）。相对路径没问题，靠 `<base>` 解析。
   正式工程里文档照常用相对路径；如果要让原生端改写成绝对地址，得给 DOMPurify 设 `ALLOWED_URI_REGEXP`。
2. **程序滚动不一定立刻生效。** 刚载入的页面里，渲染时顺带的滚动有一次在渲染返回后读到的还是 0，零点几秒后才到位；
   两次程序滚动之间完全不等时，有一次先回跳到前一次的位置，约 0.5 秒后才到新位置。都是在模拟器上偶然看到的；
   后来的滚动同步测试（跳转间隔 0.6 秒、连续跟随每 16 毫秒一次）和恢复流程里都没再出现，iPhone 13 mini 上也没有出现。
   所以恢复时要等位置真正到位再算完成，量滚动结果也要等一会儿。实验 02 的滚动同步只忽略程序滚动后 200 毫秒内的滚动事件，
   如果真机上回跳常见，这个窗口不够，编辑器会被反向带动（「滚动同步」一节量的就是这个，真机待复核）。
3. **页面的内容安全策略不挡原生端的调用。** 预览页禁止了 `eval`，但 `evaluateJavaScript` 和 `callAsyncJavaScript` 照常工作，
   文档可以作为参数整段传进去，不用自己转义。`script-src 'self'` 也认自定义协议的来源，`preview.js` 正常载入。
4. **内存数字与进程的经历有关。** 同一个进程里先跑过别的测试，语言服务的内存增量会明显偏小或偏大（释放的内存会被复用，
   JIT 代码也占地方）。量内存要在刚启动的进程里。另外 `JSGarbageCollect` 之后 `phys_footprint` 不会立刻下降。
5. **`UIFileSharingEnabled` 没有对应的 `INFOPLIST_KEY_` 构建设置**（Xcode 27.2 的支持列表里没有），在 `project.yml` 里写了也不会进
   Info.plist。结果文件因此没有放到「文件」App 里，改由「复制结果」取。
6. **iOS 27 把 AVAssetWriter 的拉取式接口标为弃用**（`requestMediaDataWhenReady`、`AVAssetWriterInputPixelBufferAdaptor` 等，
   新的是 `inputPixelBufferReceiver(for:pixelBufferAttributes:)` 加 `append(_:with:)`）。生成测试视频的代码仍用旧接口，能用，
   编译有弃用警告；新接口要配合新的 CoreVideo Swift 类型，没有为这个一次性工具去迁。
7. **启动参数里的值会被当作属性列表解析。** 以 `(` 或 `[` 开头的值会变成数组，`UserDefaults.string(forKey:)` 取不到；
   数字是字符串，要用 `integer(forKey:)`。

## 结构

- `project.yml`：XcodeGen 工程定义，签名经 `configFiles` 引用 `../Signing.xcconfig`。
- `Sources/BundleSchemeHandler.swift`：自定义协议，含分段请求。
- `Sources/PreviewBench.swift`、`PreviewBenchView.swift`：预览页的各项测试与界面。
- `Sources/JITProbe.swift`、`Resources/jit-probe.js`：JIT 判断。
- `Sources/TestVideoMaker.swift`：现场生成测试视频。
- `Sources/LanguageServiceBench.swift`、`LanguageServiceBenchView.swift`：工作区生成、两种语言服务宿主、计时与内存。
- `Sources/DeviceInfo.swift`：设备信息、`phys_footprint`、结果文件。
- 引用的外部文件：`../../Web/Preview/dist/`、`../../samples/`、`../03-language-service/dist/mdls.js`、`../03-language-service/test/make-workspace.js`、
  `../03-language-service/host-swift/MarkdownLanguageService.swift`。
