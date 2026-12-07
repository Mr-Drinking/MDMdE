# 实验 04：libgit2 的 iOS 构建

**要回答的问题**（结论写进 `docs/decisions.md` 的 ADR-005）

1. 只含 HTTPS 的 libgit2 能否用一条脚本构建成 xcframework，并在 Swift 里 `import Clibgit2`？
2. 用系统的 Secure Transport 做 HTTPS，克隆 GitHub / Gitee 上的仓库是否正常？
3. 包体积增加多少？

**状态：2026-12-06 在 Mac 上跑通。** 脚本第一次运行就构建成功；测试 App 在 iPhone 18 Pro 模拟器（iOS 27.2）上
用 HTTPS 克隆 GitHub、Gitee 都成功，凭据回调和证书回调都被调用了。

**2026-12-07 装到 iPhone 13 mini 上跑了三轮。** 真机构建、签名、安装一次通过；GitHub 每轮都能克隆，凭据回调每轮都被调用；
Gitee 第一轮通过（很慢），后两轮在 TLS 握手时被断开。见下面「真机上的结果」。

## 结论

| 问题 | 结果 |
| --- | --- |
| 1. 构建 | 一次通过。cmake 4.5.1、Xcode 27.2（iOS 27.2 SDK），两次 cmake 构建加打包约 28 秒，零警告。产物有真机 arm64、模拟器 arm64 与 x86_64 两个切片。测试 App 直接 `import Clibgit2`，不用另设头文件搜索路径 |
| 2. 克隆 | 模拟器上三次运行全部成功（下表）。服务器要求认证时，GitHub、Gitee 都会调用一次凭据回调，允许的类型是用户名加密码，令牌走的就是这一种；证书回调拿到的是系统的校验结论（通过） |
| 3. 体积 | 真机 arm64 的可执行文件里，libgit2 占约 979 KB：只用到克隆、遍历提交、读索引，按链接映射文件统计。整个库全用上的上限约 1.4 MB：静态库各成员 `__TEXT` 加 `__DATA` 的合计 |

运行时报告的功能（`git_libgit2_feature_backend`）：HTTPS 是 securetransport；SSH 无；线程 pthread；HTTP 解析、正则、压缩、SHA1
都用自带的；编码转换 iconv；NTLM 用 ntlmclient；Negotiate 无。

模拟器上的克隆（2026-12-06，iPhone 18 Pro 模拟器、iOS 27.2，走 Mac 的网络；耗时是三次运行的范围）：

| 仓库 | 对象 | 下载 | 提交 | 文件 | 耗时 |
| --- | ---: | ---: | ---: | ---: | ---: |
| GitHub `libgit2/TestGitRepository` | 70 | 6 KB | 21 | 8 | 1.1～1.3 秒 |
| GitHub `github/gitignore` | 12,221 | 3.4 MB | 4,407 | 324 | 1.8～2.5 秒 |
| Gitee `mirrors/gitignore`（同一个仓库的镜像） | 12,192 | 3.2 MB | 4,397 | 324 | 2.7～2.9 秒 |

耗时含建立连接、下载、建索引和检出，受网络影响大，只看量级。

**Secure Transport 还能用多久。** iOS 27.2 SDK 里它还在：从 iOS 13 起标为弃用，头文件写的是 “No longer supported.
Use Network.framework.”，但没有标成不可用。libgit2 把它的 TLS 版本限定在 1.0 到 1.2（`src/libgit2/streams/stransport.c`），
证书交给系统的 `SecTrustEvaluate` 校验。GitHub、Gitee 都接受 TLS 1.2。libgit2 的源码里没有读取系统代理设置的调用，
所以在 iPad 的无线局域网设置里配的 HTTP 代理对它不起作用（推断，未实测）。

## 真机上的结果（2026-12-07，iPhone 13 mini）

iPhone 13 mini，iOS 27.3 测试版（24C5058a），Debug 构建，免费个人团队签名。用 `devicectl` 以 `-autorun -exit` 启动，
三轮在十分钟之内先后跑完。最后一列是第 3 轮之后马上在模拟器上跑的对照，走的是 Mac 的网络。

| 用例 | 第 1 轮 | 第 2 轮 | 第 3 轮 | 模拟器对照 |
| --- | --- | --- | --- | --- |
| GitHub 小仓库 | 通过，3.3 秒 | 通过，3.9 秒 | 通过，6.8 秒 | 握手中断 |
| GitHub `github/gitignore`（3.4 MB） | 通过，44.3 秒 | 通过，14.2 秒 | 通过，13.2 秒 | 握手中断 |
| Gitee 同一仓库的镜像（3.2 MB） | 通过，132.8 秒 | 握手中断 | 握手中断 | 通过，3.2 秒 |
| GitHub 需要认证的地址 | 凭据回调被调用 | 凭据回调被调用 | 凭据回调被调用 | 凭据回调被调用 |
| Gitee 需要认证的地址 | 凭据回调被调用 | 握手中断 | 握手中断 | 凭据回调被调用 |

- 「握手中断」都是同一个错误：TLS 握手进行到一半连接被断开，Secure Transport 报 -9806，SDK 里是 `errSSLClosedAbort`
  （“connection closed via error”）。证书回调还没走到。
- 不是协议不兼容：两个站点在真机上都完成过握手和克隆；通过的几次里，对象数、提交数、HEAD 与模拟器一致。
- 同一时间在 Mac 上用 curl 直连两边（限定 TLS 1.2），各试几次都正常。
- 失败像是跟着网络路径走（推断，未验证）：模拟器经 Mac 直连（Mac 开的是系统代理模式，libgit2 不走系统代理），国内的 Gitee 正常、
  国外的 GitHub 被断；手机上正好相反，像是手机的流量经代理类 App 绕到了境外。手机当时开没开代理类 App，没有记录。

## 步骤

```bash
brew install cmake
```

```bash
./build-libgit2.sh
```

产物是 `out/libgit2.xcframework`。然后生成并构建测试 App：

```bash
xcodegen generate
```

```bash
xcodebuild -scheme CloneTest -destination 'generic/platform=iOS Simulator' build
```

在模拟器上打开「克隆测试」，点「全部运行」。命令行验证：启动参数 `-autorun -exit` 让它跑完全部用例就退出，
每条结果以 `CLONETEST ` 开头写到标准错误：

```bash
xcrun simctl launch --console-pty booted io.github.mr-drinking.mdmde.spike.CloneTest -autorun -exit
```

装到真机：在 `spikes/Signing.local.xcconfig` 里写好团队 ID（见 `spikes/Signing.xcconfig`），`xcodegen generate` 之后
用 Xcode 打开 `CloneTest.xcodeproj` 运行；或者用命令行构建、安装、启动（`<UDID>` 换成设备的标识，`xcrun devicectl list devices` 里有）：

```bash
xcodebuild -scheme CloneTest -destination 'platform=iOS,id=<UDID>' -allowProvisioningUpdates build
```

```bash
xcrun devicectl device install app --device <UDID> <构建出的 CloneTest.app 的路径>
```

```bash
xcrun devicectl device process launch --console --terminate-existing --device <UDID> -- io.github.mr-drinking.mdmde.spike.CloneTest -autorun -exit
```

设备要解锁（锁着屏时系统拒绝启动，只能装上），并且和 Mac 在同一个 Wi-Fi 下或用线连着。

## 测试 App 里有什么

| 文件 | 内容 |
| --- | --- |
| `project.yml` | XcodeGen 工程：链接 `out/libgit2.xcframework`（静态库，不嵌入）、`Security.framework`、`CoreFoundation.framework`、`libiconv.tbd` |
| `Sources/LibGit2.swift` | 最小封装：初始化、版本与功能、克隆，以及进度、服务器消息、凭据、证书四个回调 |
| `Sources/CloneTestApp.swift` | 五个用例：GitHub 小仓库；GitHub 与 Gitee 上同一个中等仓库；两个需要认证的地址，预期失败，用来看凭据回调有没有被调用 |

凭据回调**不交出任何凭据**：记下被调用之后返回 `GIT_EUSER`，克隆随之终止。正式工程在这里交出令牌。

## 需要人在真机上验收的清单

- ~~在真机上跑全部用例~~：2026-12-07 在 iPhone 13 mini 上跑了三轮，见上面「真机上的结果」。iPad 没有跑。
- 克隆进行到一半时切到后台、锁屏，再回来：克隆是否中断。这里没有用 `BGContinuedProcessingTask`，预期会被挂起。
- 开着全局 VPN 或代理类 App 时克隆 GitHub 是否正常；在无线局域网设置里配 HTTP 代理时是否确实不走代理。

## 踩到的坑

- **Swift 调不了 C 的可变参数函数。** `git_libgit2_opts` 在 Swift 里报 “Variadic function is unavailable”。设置超时、
  User-Agent 这类全局选项，正式工程要写一层不带可变参数的 C 函数转一道。
- **回调返回 `GIT_EUSER` 时 libgit2 不记错误信息**，`git_error_last()` 给的是 “no error”。正式的封装要把自己的错误存进回调的上下文，
  克隆返回后再抛出。
- **C 回调不能捕获上下文。** 状态经 `payload` 指针传：`Unmanaged.passUnretained(self).toOpaque()`，调用方要保证克隆期间对象一直活着。
- **回调在克隆所在的后台线程上调用。** 界面读进度要加锁，或者搬回主线程；原型用锁加每 0.1 秒轮询。
- **TLS 握手会被中途断开**（2026-12-07，真机和模拟器都遇到）。Secure Transport 报 -9806（`errSSLClosedAbort`），
  libgit2 把它报成类别 16 或 12 的错误 -1，原文是 “unexpected return value from ssl handshake -9806” 或
  “SecureTransport error: OSStatus -9806”。同一个站点几分钟前后可以一次通过、一次被断。正式的封装要对这类传输错误自动重试，
  失败时给用户看得懂的提示，不能直接显示错误码。

## 还没试的

- 推送、拉取与合并、令牌登录：凭据回调的路径已经确认会走到，交出令牌之后的事没试。
- `.git` 放在 App 容器里、工作树在用户选的文件夹（ADR-005）：克隆时用 `repository_cb` 自己建仓库可以做到，没试。
- 取消正在进行的克隆：进度回调返回非零值即可中止，没接界面。

## 已知的取舍

- **首版只做 HTTPS**（已决定），所以不需要 libssh2 和 OpenSSL，构建只有 libgit2 一个库。
  以后加 SSH 时再引入 libssh2 1.11.1 加一个加密库，并把 `-DUSE_SSH=OFF` 改掉。
- **HTTPS 用 Secure Transport**（已定，见 ADR-005）。它的上限是 TLS 1.2，Apple 已把它标记为旧接口。碰上只配了 HTTP 代理的
  网络连不上，或者苹果宣布拿掉它，就换成基于 URLSession 的自定义传输（`git_transport_register`），顺带得到 TLS 1.3 和系统代理。
  证书校验现在已经交给系统（`SecTrustEvaluate`），换传输不会因此多得什么。
- **版本**：1.9.7 是 2026-08 的稳定版；2.0 还在候选阶段（2026-12-06 有 `v2.0.0-rc.1` 标签），正式发布后迁移可以得到
  按路径过滤的历史遍历和提交签名回调。
- 模拟器切片带了 x86_64，只有 Intel Mac 上的模拟器用得到，可以去掉。
- libgit2 的许可证是 GPLv2 加链接例外，与本项目选定的 GPLv3 可以组合。

调研细节见 `docs/research/git_on_ios.md`。
