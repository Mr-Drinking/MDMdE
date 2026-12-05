---
title: GFM 全特性样例
author: 测试
tags: [markdown, 预览, 测试]
date: 2026-12-05
---

# GFM 全特性样例

这份文档覆盖需求里列出的每一种语法，用来验证预览管线和滚动同步。

## 强调与 CJK 标点

普通的 **加粗**、*斜体*、~~删除线~~ 都正常。

下面这句在 CommonMark 里不会变粗（定界符紧邻中文标点）：

这是**“重点”**后文。

改用 HTML 标签就可以：这是<strong>“重点”</strong>后文。

## 任务列表

- [x] 已完成的事项
- [ ] 未完成的事项
  - [ ] 嵌套的子项

## 表格

| 功能 | 状态 | 备注 |
| :--- | :---: | ---: |
| 脚注 | 支持 | 见下文 |
| 数学公式 | 支持 | KaTeX |
| 流程图 | 支持 | Mermaid |

## 脚注

这里有一个脚注[^1]，还有一个带名字的脚注[^note]。

[^1]: 第一个脚注的内容。
[^note]: 带名字的脚注，可以包含 **格式**。

## 数学公式

行内公式 $E = mc^2$ 与 $\sum_{i=1}^{n} i = \frac{n(n+1)}{2}$。

块级公式：

$$
\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}
$$

GitHub 的 math 代码块写法：

```math
\begin{aligned}
a &= b + c \\
d &= e - f
\end{aligned}
```

## Mermaid

```mermaid
flowchart LR
    A[写作] --> B{需要同步?}
    B -- 是 --> C[提交并推送]
    B -- 否 --> D[继续写]
    C --> D
```

```mermaid
sequenceDiagram
    participant 编辑器
    participant 预览
    编辑器->>预览: 顶部可见行
    预览-->>编辑器: 滚动位置
```

## 代码

```swift
struct Note: Identifiable {
    let id: UUID
    var title: String
}
```

行内代码 `let x = 1`。

## 内联 HTML 标签

按 <kbd>⌘</kbd> + <kbd>B</kbd> 加粗；H<sub>2</sub>O 与 x<sup>2</sup>；<mark>高亮</mark>。

<details>
<summary>点开查看折叠内容</summary>

折叠块里的 **Markdown** 仍然会被渲染。

</details>

## 提示块

> [!NOTE]
> 这是 GitHub 风格的提示块。

> [!WARNING]
> 这是警告。

## 引用的媒体

![示例图片](assets/sample.svg)

## 链接

仓库内链接：[CJK 强调用例](cjk-emphasis-cases.md)；外部链接：<https://github.github.com/gfm/>；自动链接 https://commonmark.org 。

---

文档结束。
