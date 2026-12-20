# ADR-005 Git：libgit2，首版只做 HTTPS（已定方向；构建与克隆在模拟器和 iPhone 13 mini 上已验证）

[返回技术决策目录](../decisions.md)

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
- `.git` 目录放在 App 容器里，工作树在容器里或用户选定的文件夹。iCloud 工作区不提供 Git（本机影子仓库列在 `docs/feature-backlog.md`「iCloud 工作区的本地历史」）。
- 耗时操作用 `BGContinuedProcessingTask`，并把服务器的进度消息也计入进度。提交任务用 iOS 27 的 `submitTaskRequest(_:)`
  （异步，头文件要求不在主线程调用）；旧的 `submit(_:)` 在 iOS 27.0 弃用。
- 提交说明生成用 Foundation Models，做成可缺省。作者的两台设备都用不了 Apple 智能（2026-12-08 确认），这一项排到 Git 功能的最后。
- **交互形态（已定，2026-12-07）**：Git 作为**独立标签页**承载（同一仓库去重，入口在文件树底栏 Git 按钮、根文件夹长按菜单、欢迎页与 `≡` 菜单），界面参考 VS Code Source Control 与 Xed-Editor，提供更改/暂存/逐块冲突解决/提交、分支轨道提交图与单文件时间线、分支与 HTTPS 远程管理、储藏（Stash）及面向 Markdown 写作的词级自动换行 Diff 视图（原型 UI 已在实验 05 第四轮跑通，正式工程再接入 libgit2 底层）。
- Diff 视图要能直接比两段文字（`git_diff_buffers`），不只比仓库里的版本：保存冲突时的「比较」也用它，iCloud 工作区和不是仓库的文件夹里的文稿同样能用（ADR-007「会话与保存」的冲突一节）。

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
- Secure Transport 在 iOS 27.2 / 27.3 SDK 里仍可用：iOS 13 起弃用，没有标成不可用。libgit2 把 TLS 限定在 1.0 到 1.2，证书交给系统校验；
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
