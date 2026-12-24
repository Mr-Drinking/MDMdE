# ADR-009 · 合规待办与请律师看的问题

[返回ADR-009](README.md)

## 一直要守的要求

- **源文件头**照`AGENTS.md`规则5写，`Packages/`、`scripts/`和预览页源码也一样。预览页和语言服务的`package.json`写`GPL-3.0-only`，并加`"private": true`。
- **法律信息页**（设置 › 关于斟酌 › 法律信息）要有版权、GPL声明、不提供担保和GPL全文（GPLv3第5(d)条），还有两份附加条款、源代码地址、第三方组件及其许可证全文，以及移植代码的声明（BSD-3-Clause、MIT要求）。真机和人工验收**未验证**。
- **隐私清单**（`App/Resources/PrivacyInfo.xcprivacy`）：UserDefaults原因`CA92.1`，文件时间戳原因`C617.1`、`3B52.1`、`DDA9.1`，不追踪、不收集。苹果要求声明原因的接口还有开机时间、磁盘空间、活动键盘三类，现在没用到，用到了就补上。
- **出口合规**：`ITSAppUsesNonExemptEncryption: false`（`project.yml`）。阶段2接入libgit2的HTTPS、SSH和CryptoKit签名后重新判断；首发上欧盟区，法国对加密产品另有申报要求，到时一起看（未核实）。苹果文档还提醒，用豁免加密的可能要向美国政府交年度自我分类报告，适不适用也到时确认（未验证）。
- **对应源码**：每次上传App Store Connect都打标签（写法见`AGENTS.md`规则17），标签里要有构建脚本、`project.yml`、锁文件、前端源码、`dist/`和`Web/Preview/THIRD-PARTY-NOTICES.md`（GPLv3第6(d)条）。阶段2起把libgit2源码包的SHA-256写进构建脚本，源码包挂在对应的GitHub Release上。
- **外部PR**合并前，核实每位贡献者的签署记录和第三方材料声明（见[外部贡献](app-store-and-contributors.md#外部贡献)）。

## 上架前的待办

- **品牌名集中到一处。**「斟酌」现在写死在`project.yml`、`InfoPlist.strings`和多处Swift界面文字里，建议集中到`Config/Branding.xcconfig`加一张字符串表。
- **源码链接**：法律信息页的链接指向仓库首页，可以改成指向对应版本的标签。
- **商标**：在国家知识产权局的商标网查「斟酌」「MDMdE」在第9类（软件）、第42类有没有在先注册，能注册就申请；作者2026-12-13检索过，几个待选商标都没有被注册。「斟酌」是常用词，能否核准问代理机构。图标定稿后做作品登记；可以考虑计算机软件著作权登记，申请时如实说明开发方式。
- **隐私政策网址**，要写清：
  - 文稿存在本机和用户选的位置；打开iCloud云盘后，iCloud工作区的文稿存在用户自己的iCloud里。打开「同步设置与个人收藏」后，这两样经用户自己的iCloud同步。
  - 预览默认不加载远程图片和音视频，用户在设置里选了「仅HTTPS」或「HTTPS与HTTP」以后，打开文稿时才直接连那些服务器；其中`http:`的没有加密。
  - 阶段2起Git只连用户配置的远端。
  - 中国大陆对App内展示隐私政策的方式另有要求，未核实。
- **App传输安全例外**：`NSAllowsArbitraryLoadsInWebContent`（`project.yml`）给预览里的`http:`图片和音视频用（见[ADR-003](../003-preview-pipeline.md#对不可信文稿设防)）。提交审核时要向苹果说明理由，可能引来额外的审核（[苹果的要求](https://developer.apple.com/documentation/security/preventing-insecure-network-connections)，2026-12-22查）。可以写：文稿引用的图片在别人的服务器上，没法要求它们都支持https；默认不加载，用户在设置里选了「HTTPS与HTTP」以后才连；只放开网页内容，App自己的请求仍只用https。
- **隐私标签**填「不收集数据」。苹果说的「收集」是把数据传出设备，让开发者或合作方能取得并留存（2026-12-22查）；存进用户自己iCloud的不算（推断）。
- **中国大陆区**：ICP备案（见`docs/roadmap.md`）；生成式AI申报「否」（首发没有生成式AI功能）。阶段2做提交说明生成（Foundation Models）之前，重查它在国行设备上能不能用、怎么申报：苹果中国官网说iOS 27.3起陆续开放Apple智能（`docs/research/apple_platform.md`）。按App Store Connect的说明，功能在那里没有或关掉时可以申报「否」，所以在中国大陆区关掉这个功能风险最低。
- **欧盟区**首发就上（已定）：在App Store Connect申报经营者身份，地址、电话、邮箱会公开显示在欧盟区的产品页上，作者接受公开（见`docs/roadmap.md`）。
- **商店文案、截图、关键词**里不出现Safari及其图标，也不放别家App的名字（审核指南5.2.5、2.3.7）。

## 请律师看的问题

正式收费上架及合并外部PR之前，请懂开源许可的专业律师看：

1. 最终文本：贡献者条款1.1版、`APP_STORE.md`、`TRADEMARKS.md`、`LINKING-EXCEPTION.md`。
2. ADR-009各篇按条文推出来的几条结论：别人的GPL代码不能随官方App上架；xdiff（LGPL-2.1+）按第6(a)条为每个版本公开完整对应源码就够；「所有构建都不授予商标许可」是商标政策，不算GPL的进一步限制。
3. 著作人身权：要不要写进贡献者条款。中国著作权法里的署名权、修改权、保护作品完整权不能转让，官方App会改动贡献者的代码。候选文本（未经律师审阅）：

   ```
   Moral rights. To the extent permitted by applicable law, you agree not to
   assert moral rights in your contribution against the Maintainer's exercise
   of the rights granted in section 2. Attribution is kept in the project's
   version history.
   ```

4. 准据法和争议解决：贡献者条款都没写。
5. 署名（可选，作者没定）：要不要按GPLv3第7(b)条再加一条附加条款，要求分支保留「基于MDMdE（Mr. Drinking）」这样的署名。法律信息页显示了第5(d)条的适当法律声明，有交互界面的分支也得照样显示版权声明和许可说明；7(b)管的是在此之外的署名（推断）。
