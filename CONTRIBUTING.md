# 参与贡献

欢迎提问题、提建议，也欢迎贡献代码。斟酌（MDMdE）由一人把关、AI 编码代理参与开发；
改动较大时，请先开一个 issue 说说想法，免得白做。

## 许可

- **开源代码许可证**：本项目代码以 **GPL-3.0-only** 发布（全文见 `LICENSE`），附
  `libgit2` 链接例外（见 `LINKING-EXCEPTION.md`）。
- **官方 App Store 分发与贡献者许可**：官方的斟酌（MDMdE）App 通过 Apple App Store
  **免费或收费**发行。App Store 条款可能与 GPL 冲突，因此贡献者须额外授予维护者一项
  App Store 分发及书面转授权（详见 `APP_STORE.md`）。
- **名称与品牌素材**：名称、App 图标及其他品牌素材不随 GPL 授权，见 `TRADEMARKS.md`。

提交 Pull Request 时，须在 PR 模板（`.github/PULL_REQUEST_TEMPLATE.md`）中勾选确认
同意下面的贡献者许可条款；通过其他方式提交补丁的，须在提交说明中书面写明同意。

### Contributor License Terms (Authoritative English Text)

> By submitting a contribution (a pull request, patch, documentation, or other
> copyrightable material) to this project and confirming acceptance, you agree
> that:
>
> 1. Your contribution is licensed under the GNU General Public License,
>    version 3 only (`GPL-3.0-only`), together with the `libgit2` linking
>    exception in `LINKING-EXCEPTION.md` and the section 7 terms in
>    `TRADEMARKS.md`.
> 2. You grant Mr. Drinking (GitHub user `@Mr-Drinking`), and his successors
>    and assigns, a perpetual, irrevocable, worldwide, non-exclusive,
>    royalty-free copyright license and license under your essential patent
>    claims (as defined in section 11 of the GPLv3) to reproduce, modify,
>    compile, distribute, and make available your contribution, and
>    modifications or derivative works thereof, as part of MDMdE or any app
>    based on MDMdE, together with MDMdE's names, icon, and other branding
>    assets, free of charge or for a fee, through Apple's App Store (including
>    TestFlight and Apple's other App Store distribution channels), despite any
>    conflict between the App Store terms and the GPL, and to sublicense or
>    extend this permission in writing to third parties (as further described
>    in `APP_STORE.md`).
> 3. You have the legal right to grant the licenses above: the contribution is
>    your original work (and not subject to conflicting employer, client, or
>    third-party rights), or you have obtained all necessary permissions to
>    submit it under these terms.

### 中文说明（以上面的英文条款为准）

向本项目提交贡献（拉取请求、补丁、文档或其他受著作权保护的材料）并勾选/书面确认后，
即表示你同意：

1. 该贡献以 `GPL-3.0-only` 发布，同时适用 `LINKING-EXCEPTION.md` 中的 `libgit2`
   链接例外与 `TRADEMARKS.md` 中的 GPLv3 第 7 条声明；
2. 你授予 Mr. Drinking（GitHub 用户 `@Mr-Drinking`）及其继受人和受让人一项永久、
   不可撤销、全球范围、非排他、免版税的著作权许可及必要专利权利要求许可（定义同
   GPLv3 第 11 条）：允许复制、修改、编译、分发及向公众提供该贡献及其修改版或衍生
   作品，作为 MDMdE 或任何基于 MDMdE 的 App 的一部分，连同 MDMdE 的名称、图标及其他
   品牌素材，免费或收费通过 Apple 的 App Store（含 TestFlight 及 Apple 其他 App Store
   分发渠道）分发，不受 App Store 条款与 GPL 冲突的影响，并可将上述许可书面转授或扩展
   给第三方（详见 `APP_STORE.md`）；
3. 你有合法权利作出上述授权：内容是你自己的原创作品（且不受雇主、客户或第三方冲突
   权利的限制），或者你已取得按上述条件提交该内容所需的全部许可。

想把你的分支上架 App Store，请先开 issue 来问（见 `APP_STORE.md`）。

要引入新的第三方依赖，先在 issue 里说明它的许可证；能用哪些许可证见 `AGENTS.md` 第 5 条
（不接受第三方 GPL 或 LGPL 依赖）。

## 工程约定

代码放在哪里、提交前跑哪些测试、文本文件的格式，都写在 `AGENTS.md` 里，人和编码代理一样遵守。几条最常碰到的：

- 能脱离界面的逻辑放进 `Packages/`，带单元测试，`swift test` 通过才算完成。
- 工程由 `project.yml` 经 XcodeGen 生成，不手改 `.xcodeproj`。
- 只用公开接口。
- 文本文件一律 UTF-8、无 BOM、LF。
- 界面文字用简体中文，代码注释用中文，标识符用英文。

改了界面，请在说明里列出需要在真机上验收的项目。
