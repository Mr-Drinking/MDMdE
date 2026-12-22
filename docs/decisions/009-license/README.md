# ADR-009 许可证：GPL-3.0-only（已定）

[返回技术决策目录](../../decisions.md)

**含义。** 明确限定为GNU GPL仅第3版（`GPL-3.0-only`，按GPLv3第14条，不含「或任何更新版本」），并附`libgit2`链接例外（`LINKING-EXCEPTION.md`）。任何人可以拿到源码、修改、再分发，但衍生作品也必须以GPLv3开源。可以收费。

这一组文档只写现在有效的规则，改规则就改原文。各篇都不是法律意见，也没有经懂开源许可的律师审阅；正式收费上架及合并外部PR之前，先请律师看[这些问题](compliance.md#请律师看的问题)。

整理前带日期的记录（`git show f93c151:docs/decisions/009-license.md`）和2026-12-08的法律审计（`git show 1644b24^:docs/audit-legal-v0.1.3.md`）只供查证，不作依据。

## 分篇

| 文件 | 管什么 |
| --- | --- |
| [dependencies.md](dependencies.md) | 各依赖能不能并入、双许可选哪项、为什么不带ELK、MathJax字形的许可证；引入或升级依赖在这里记 |
| [notices.md](notices.md) | 第三方声明怎么生成、构建时拦什么、怎么离线校验 |
| [app-store-and-contributors.md](app-store-and-contributors.md) | App Store与GPL的冲突、贡献者条款与签署检查、只许官方App上架、提交署名与AI写的代码 |
| [brand.md](brand.md) | 名称、图标与其他品牌素材，官方图标的样子，开源后靠什么保护 |
| [compliance.md](compliance.md) | 一直要守的合规要求、上架前的待办、请律师看的问题 |
