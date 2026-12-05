# 实验 04：libgit2 的 iOS 构建

**要回答的问题**（结论写进 `docs/decisions.md` 的 ADR-005）

1. 只含 HTTPS 的 libgit2 能否用一条脚本构建成 xcframework，并在 Swift 里 `import Clibgit2`？
2. 用系统的 Secure Transport 做 HTTPS，克隆 GitHub / Gitee 上的仓库是否正常？
3. 包体积增加多少？

**状态：脚本未实际运行过。** 写它的环境没有 macOS。

## 步骤

```bash
brew install cmake
```

```bash
./build-libgit2.sh
```

产物是 `out/libgit2.xcframework`。把它拖进任意一个实验工程，再链接 `Security.framework`、
`CoreFoundation.framework` 和 `libiconv.tbd`，然后用下面的代码试一次克隆：

```swift
import Clibgit2

git_libgit2_init()
var repository: OpaquePointer?
var options = git_clone_options()
git_clone_options_init(&options, UInt32(GIT_CLONE_OPTIONS_VERSION))
let destination = FileManager.default.temporaryDirectory.appendingPathComponent("clone-test").path
let code = git_clone(&repository, "https://github.com/libgit2/TestGitRepository", destination, &options)
if code != 0, let error = git_error_last() { print(String(cString: error.pointee.message)) }
```

## 已知的取舍

- **首版只做 HTTPS**（已决定），所以不需要 libssh2 和 OpenSSL，构建只有 libgit2 一个库。
  以后加 SSH 时再引入 libssh2 1.11.1 加一个加密库，并把 `-DUSE_SSH=OFF` 改掉。
- **Secure Transport 的上限是 TLS 1.2**，Apple 已把它标记为旧接口。它能用，但长期方案是给 libgit2
  注册一个基于 URLSession 的自定义传输（`git_transport_register`），顺带得到 TLS 1.3、系统代理和系统证书校验。
- **版本**：1.9.7 是 2026-08 的稳定版；2.0 还在候选阶段，正式发布后迁移可以得到按路径过滤的历史遍历
  和提交签名回调。
- libgit2 的许可证是 GPLv2 加链接例外，与本项目选定的 GPLv3 可以组合。

调研细节见 `docs/research/git_on_ios.md`。
