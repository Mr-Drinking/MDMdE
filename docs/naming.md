# 命名

| 项目 | 定为 | 说明 |
| --- | --- | --- |
| 英文区商店名 | Mr. Drinking's Markdown Editor | 30 个字符，正好是商店名称的上限，不能再加字 |
| 英文副标题 | Markdown, served neat. | 纯饮即不加料，对应「纯 Markdown」；上限同为 30 个字符 |
| 中文区商店名 | 斟酌・Markdown 写作编辑器 | 17 个字符。「斟」「酌」本义都是倒酒，合起来是反复推敲文字 |
| 中文副标题 | 字斟句酌，纯 Markdown 写作 | 18 个字符 |
| 简称 | MDMdE | MD 既是 Mr. Drinking，也是 Markdown；只用在书面上 |
| 口头称呼 | 斟酌 | |
| 图标下的名字 | 中文系统显示「斟酌」，其他语言显示「MDMdE」 | 显示名按语言本地化；全称放不下 |
| 仓库名 | MDMdE | |
| 包名 | `io.github.mr-drinking.mdmde` | 全小写；包名允许字母、数字、连字符和句点，所以带连字符没有问题。实验工程用 `io.github.mr-drinking.mdmde.spike.*` |
| 作者署名 | Mr. Drinking | 中英文场合都用这个，不另起中文署名 |

## 注意

- **包名定了就不能改。** 第一次往 App Store Connect 上传构建之后，这个 App 的包名就固定了。
  `io.github.<用户名>` 对应的是 GitHub 用户名 `mr-drinking`，即 `mr-drinking.github.io` 倒过来写；改用户名之前要想到这一点。
- **商店名称不能与已有 App 重名。** 目前确认没有重名（2026-12-05）。App Store Connect里已经建好App记录，中文名占住了；英文区商店名有没有占住，上架前核对。
- **由包名派生的标识符**按同一个前缀起名：iCloud 容器 `iCloud.io.github.mr-drinking.mdmde`，App 组 `group.io.github.mr-drinking.mdmde`。
  iCloud 容器标识已核实允许连字符（遵循逆向域名规范）；App组现在没用到，做小组件或分享扩展时再建。
- **代码里的标识符用小写的 `mdmde`**（模块名、URL 协议、文件名），避免大小写不一致。
  预览页与工作区文件的自定义协议可以叫 `mdmde-preview`、`mdmde-file`。
