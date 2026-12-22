# ADR-009 · App Store与贡献者条款

[返回ADR-009](README.md)

## App Store与GPL的冲突

自由软件基金会认为App Store的条款与GPL冲突。作者自己写的代码不受影响：版权人可以用任何方式发行。有影响的是**别人以GPL贡献进来的代码**。

已定：对外保持纯GPLv3，由贡献者向项目维护者授予永久、不可撤销、免版税的App Store分发及书面转授权（轻量不对称CLA）。另一种常见做法是仿照iSH的`LICENSE.IOS`和Mosh的`COPYING.iOS`，对所有人承诺不因App Store条款与GPL的冲突追究，这里不采用，理由见[App Store上架只许官方App](#app-store上架只许官方app)。

政策文件叫`APP_STORE.md`，不沿用`LICENSE.IOS`这个文件名，避免熟悉iSH的开发者或开源合规扫描器把它误认成「对所有人的对外例外」。

## 外部贡献

已定：接受。因为本项目是对外纯GPLv3、对内额外收取App Store分发权的**不对称授权**，GitHub服务条款默认的`inbound = outbound`无法覆盖这项额外授权，所以贡献者要明确同意贡献者条款。

- **正文只有一份**，在`CONTRIBUTING.md`里（现行第1.1版，以英文为准，附中文说明），「维护者」「Apple分发渠道」的定义也在那里。`APP_STORE.md`和PR模板只引用版本号。
- 要点：贡献按`GPL-3.0-only`发布，连同`LINKING-EXCEPTION.md`的附加许可和`TRADEMARKS.md`的附加条款；另向维护者授予著作权许可及必要专利许可，可经Apple分发渠道免费或收费分发，不受渠道条款与GPL冲突的影响，并可书面转授给第三方。第三方材料要标明来源和许可证，许可证须在白名单内。
- 第3条授权维护者代为给MDMdE整体（含该贡献）加GPLv3第7条的附加许可。以后要对所有人放开App Store、或调整链接例外，不必回头找每位贡献者；贡献本身始终可按`GPL-3.0-only`使用。
- 著作人身权没有写进条款，留给律师定，候选文本见[请律师看的问题](compliance.md#请律师看的问题)。
- 怎样算同意，写在`CONTRIBUTING.md`「怎样表示同意」里：提PR时勾选模板里的两项，PR发起人、每个提交的作者和共同作者再各用自己的账号发一条签署评论，每版签一次；不走PR的补丁，在提交说明里写同一句英文声明。

### 签署检查

用仓库内的GitHub Actions工作流（`.github/workflows/cla.yml`、`scripts/cla.mjs`），现成的[CLA Assistant Lite](https://github.com/contributor-assistant/github-action)已归档，不用它。工作流只执行主仓库`main`的脚本，按完整提交SHA固定`actions/checkout`，运行时只用Node.js内置模块和GitHub API。

- 每个提交及其共同作者按GitHub返回的数字ID去重，连同PR发起人逐人检查，只有维护者ID 176790195豁免。账号无法关联、单个提交的作者清单不完整或读取失败时不放行。维护者应核查提交归属，尤其是AI代理署名和第三方材料。
- 只认新建的PR对话评论。签名写入独立分支`cla-signatures`的`v<版本>/<数字ID>.json`，同版复用。每版留存英文快照`v<版本>/TERMS.md`。摘要从英文标题到中文说明前的引文末尾，末尾只保留一个LF。
- `main`的必需提交状态为`MDMdE CLA`，写在PR最新提交上。存档分支要求`MDMdE CLA archive`，禁止普通用户删除和强推。两项检查均指定来源GitHub Actions（App ID 15368），管理员可绕过。日常直接推送不经过PR签署检查。
- 条款升版时同步更新`CONTRIBUTING.md`、PR模板、其他版本引用及脚本里的版本号和摘要，运行`node --test scripts/cla.test.mjs`。更改进入`main`后，工作流会保存新快照并重查所有打开的PR。可在Actions的MDMdE Contributor Terms中手动重跑；单个PR可评论`cla recheck`。重查只读取既有签名，存档失败需重跑原签署事件或新发评论。

## App Store上架只许官方App

已定：不对所有人承诺「只要其他方面遵守GPL，就不因它与App Store条款冲突追究」，只有官方App能上架。理由：

- 放开容易收回难：对所有人的承诺一旦公开、被人依赖，又按它收了贡献，就很难收回；先只给官方App，以后想放开随时能补一条声明。
- 作者靠App Store收费：放开之后，别人只要公开源码就能改名上架，名称和商标拦不住改了名的版本。
- 不放开就保留了投诉的办法：按自由软件基金会的看法，把GPL代码放上App Store本身就与GPL冲突。2010年当时以GPLv2发布的VLC有一位核心作者以此向苹果发起版权投诉，另一家公司移植的VLC iOS版在2011年1月被下架（[9to5Mac的报道](https://9to5mac.com/2011/01/07/vlc-for-ios-removed-from-the-app-store/)）。这靠的是苹果处理版权投诉的做法，没有上过法庭。

代价：不对等，贡献者的代码官方App能上架，他们自己的分支却不能，可能劝退一些人；对用户有益的分支也要作者点头才能上架。

别人想上架分支，先开issue来问，作者个案书面许可。贡献者条款第2条的转授权覆盖「基于MDMdE的App」，可合法向改名改图标的第三方分支出具书面许可。

## 提交署名与AI写的代码

- 作者本人的提交统一署名Mr. Drinking，邮箱用公开邮箱`shenzehou@gmail.com`。AI编码代理写的提交保留它自己的署名（Claude），并带`Co-Authored-By`，如实反映开发方式。
- 完全由AI生成的内容能否受著作权保护，各国结论不一：美国版权局2025-01-29的报告（Copyright and Artificial Intelligence, Part 2: Copyrightability）认为完全由AI生成的内容不受保护，只给提示词一般不够，人对AI产出的选择、编排、修改可以受保护；北京互联网法院2023年11月的李某诉刘某案认定体现了人的智力投入（提示词、参数、反复调整和筛选）的AI生成图片构成作品，之后的案件要求拿出生成过程的记录作证据。
- GPL、「只许官方App上架」和版权投诉都以著作权为前提，所以保留人的创作证据（ADR、设计文档、审阅记录、改动说明；会话记录方便的话按版本存档），商标也更要紧（见[上架前的待办](compliance.md#上架前的待办)）。
- 发版权投诉时，主张人写的部分（设计、文档、界面文字、对代码的选择与编排、人工修改）以及整体作为汇编作品的权利；「© 2026 Mr. Drinking」照写，但不要把它当作证明（推断）。
- 审阅时留意AI有没有原样吐出别处的代码，尤其是GPL代码。
