# ADR-009 许可证：GPL-3.0-only（已定）

[返回技术决策目录](../../decisions.md)

**含义。** 明确限定为 GNU GPL 仅第 3 版（`GPL-3.0-only`，按 GPLv3 第 14 条，不含「或任何更新版本」），
并附 `libgit2` 链接例外（`LINKING-EXCEPTION.md`）。任何人可以拿到源码、修改、再分发，但衍生作品也必须以 GPLv3 开源。可以收费。

这一组文档里说的「审计」指 2026-12-08 的法律与许可审计（`docs/audit-legal-v0.1.3.md`）。2026-12-10 把只记在它里面的事挪进[合规待办](compliance.md#阶段-1-与上架前的合规待办)和
[请律师看的问题](compliance.md#请律师看的问题)之后，那份审计删掉了，原文用 `git log -- docs/audit-legal-v0.1.3.md` 找。

## 分篇

| 文件 | 管什么 |
| --- | --- |
| [dependencies.md](dependencies.md) | 许可证白名单、各依赖能不能并入、双许可选哪项、为什么不带ELK、依赖记录、MathJax字形的许可证 |
| [notices.md](notices.md) | 第三方声明怎么生成、构建时拦什么、怎么离线核对 |
| [app-store-and-contributors.md](app-store-and-contributors.md) | App Store与GPL的冲突、贡献者条款与签署检查、只许官方App上架、提交署名与AI写的代码 |
| [brand.md](brand.md) | 名称、图标与其他品牌素材，开源后靠什么保护 |
| [compliance.md](compliance.md) | 阶段1与上架前的合规待办、请律师看的问题 |
