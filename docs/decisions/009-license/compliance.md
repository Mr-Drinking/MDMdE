# ADR-009 · 合规待办与请律师看的问题

[返回ADR-009](README.md)

## 阶段 1 与上架前的合规待办

2026-12-10 更新状态：

- 已完成（2026-12-08、09）：
  - 源文件头加注 `SPDX-License-Identifier: GPL-3.0-only` 及指向 `LINKING-EXCEPTION.md` 和 `TRADEMARKS.md` 的声明（正式工程、`Packages/`、预览页源码）；
    预览页和语言服务的`package.json` 改为 `GPL-3.0-only` 并加 `"private": true`。
  - 构建时生成第三方声明，去掉 ELK（见[第三方声明](notices.md)、[为什么不带 ELK](dependencies.md#为什么不带-elk)）。
  - App 里的「设置 → 关于 → 法律信息」：版权、GPL 声明与不提供担保、GPL 全文、两份附加条款、源代码地址、第三方组件及其许可证全文
    （GPLv3 第 5(d) 条）。`testLegalInformationPage`已在iOS 27.3的iPhone模拟器通过，真机和人工验收未验证。
  - 隐私清单（`App/Resources/PrivacyInfo.xcprivacy`：UserDefaults 原因 `CA92.1`，文件时间戳原因 `C617.1`、`3B52.1`、`DDA9.1`，不追踪、不收集）
    和出口合规键 `ITSAppUsesNonExemptEncryption: false`。阶段 2 接入 libgit2 的 HTTPS、SSH 和 CryptoKit 签名后重新判断出口合规；
    首发上欧盟区，法国对加密产品另有申报要求，到时一起看（未核实）。苹果文档还提醒，用豁免加密的可能要向美国政府交年度自我分类报告，
    适不适用也到时确认（未验证）。2026-12-10 按 v0.1.9 的代码重扫，要声明原因的接口仍只有 UserDefaults 和文件时间戳，隐私清单不用改。
- 上架前要做：
  - 仓库公开；每次上传 App Store Connect 都打标签（如 `v0.1.3-4`），标签里要有构建脚本、`project.yml`、锁文件、前端源码、`dist/`和`Web/Preview/THIRD-PARTY-NOTICES.md`
    （GPLv3 第 6(d) 条）。法律信息页的源码链接现在指向仓库首页，打标签后可以改成指向对应版本。阶段 2 起把 libgit2 源码包的 SHA-256 写进构建脚本，
    源码包挂在对应的 GitHub Release 上。
  - 公开仓库不附带图标，官方图标与品牌素材放在独立路径并在发布构建时注入（审计建议集中到 `Config/Branding.xcconfig` 加一张字符串表）。
    2026-12-10 查：`AppIcon.appiconset` 里没有图标；「斟酌」写死在 `project.yml`、`InfoPlist.strings` 和 10 个 Swift 文件里。
    2026-12-11 起正式图标用 Icon Composer 做，放在不入库的 `Config/Branding/`。2026-12-12（作者定）：图标内容缩到 97%（图层的 `position.scale`；先试过 93%，当天改回比原来小 3%）；
    默认图标 `AppIcon.icon` 一直是黑色，样子与原来深色外观下的一样；原来跟随深浅外观切换的那套改名 `AppIcon-Adaptive.icon`，作为备选图标
    在设置 › 外观里切换。同日（作者定）去掉这个开关，不再打备选图标；随后默认改回白色：跟随深浅外观的那套改回 `AppIcon.icon`（浅色主屏白底黑字，深色主屏黑底白字），一直黑色的那套已删除。图标带玻璃、中性阴影（50%）和半透明（30%）三项特效，两个图层相同。2026-12-13（作者定）：公开仓库不配置开源占位图标，保持 `AppIcon.appiconset` 为空即可，正式图标继续放在不入库的 `Config/Branding/`。
  - 商标：在国家知识产权局的商标网查「斟酌」「MDMdE」在第 9 类（软件）、第 42 类有没有在先注册，能注册就申请；「斟酌」是常用词，
    能否核准问代理机构。2026-12-13 作者已检索，几个待选商标目前均未被注册。图标定稿后做作品登记；可以考虑计算机软件著作权登记，申请时如实说明开发方式。
  - 隐私政策网址：文稿只在本机和用户选的位置；预览遇到文档里的网络图片、音视频会直接连那些服务器；阶段 2 起 Git 只连用户配置的远端。
    App Store Connect 的隐私标签填「不收集数据」。中国大陆对 App 内展示隐私政策的方式另有要求，未核实。
  - 中国大陆区：ICP 备案（见 `docs/roadmap.md`）；生成式 AI 申报「否」（首发没有生成式 AI 功能）。阶段 2 做提交说明生成（Foundation Models）之前，
    重查它在国行设备上能不能用、怎么申报：苹果中国官网说 iOS 27.3 起陆续开放 Apple 智能（`docs/research/apple_platform.md`）。按 App Store Connect 的说明，
    功能在那里没有或关掉时可以申报「否」，所以在中国大陆区关掉这个功能风险最低（审计第 7 条）。
  - 欧盟区（2026-12-09 定首发就上）：在 App Store Connect 申报经营者身份，地址、电话、邮箱会公开显示在欧盟区的产品页上，作者接受公开
    （见 `docs/roadmap.md`）。
  - 商店文案、截图、关键词里不出现 Safari 及其图标，也不放别家 App 的名字（审核指南 5.2.5、2.3.7）。
  - 首份外部 PR 合并前核实每位贡献者的签署记录和第三方材料声明（见[外部贡献](app-store-and-contributors.md#外部贡献)）。
- 以上和 ADR-009 其他各篇都不是法律意见，也没有经懂开源许可的律师审阅。正式收费上架及合并外部 PR 之前，请专业律师看下面这些问题。

## 请律师看的问题

2026-12-10 从审计里挪过来：

1. 最终文本：贡献者条款 1.1 版、`APP_STORE.md`、`TRADEMARKS.md`、`LINKING-EXCEPTION.md`。
2. ADR-009 各篇按条文推出来的几条结论：别人的 GPL 代码不能随官方 App 上架；xdiff（LGPL-2.1+）按第 6(a) 条为每个版本公开完整对应源码就够；
   「所有构建都不授予商标许可」是商标政策，不算 GPL 的进一步限制。
3. 著作人身权：要不要写进贡献者条款。中国著作权法里的署名权、修改权、保护作品完整权不能转让，官方 App 会改动贡献者的代码。
   审计起草的候选文本（未经律师审阅）：

   ```
   Moral rights. To the extent permitted by applicable law, you agree not to
   assert moral rights in your contribution against the Maintainer's exercise
   of the rights granted in section 2. Attribution is kept in the project's
   version history.
   ```

4. 准据法和争议解决：贡献者条款都没写。
5. 署名（可选，作者没定）：要不要按 GPLv3 第 7(b) 条再加一条附加条款，要求分支保留「基于 MDMdE（Mr. Drinking）」这样的署名。
   法律信息页显示了第 5(d) 条的适当法律声明，有交互界面的分支也得照样显示版权声明和许可说明；7(b) 管的是在此之外的署名（推断）。
