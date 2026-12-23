# 复杂公式与图表

这份文档收的是容易渲染错的公式写法和图表，用来验证预览。

## 行内公式

紧邻中文的公式$E = mc^2$不用留空格；另一种写法\(a^2 + b^2 = c^2\)也算公式。

价格不是公式：这支笔卖$5，那支卖$10，两支一起$12。

## 行间公式

$$
\int_{-\infty}^{\infty} e^{-x^2} \, dx = \sqrt{\pi}
$$

\[
\sum_{n=1}^{\infty} \frac{1}{n^2} = \frac{\pi^2}{6}
\]

## 矩阵与分段函数

$$
A = \begin{pmatrix} a_{11} & a_{12} & \cdots & a_{1n} \\ a_{21} & a_{22} & \cdots & a_{2n} \\ \vdots & \vdots & \ddots & \vdots \\ a_{m1} & a_{m2} & \cdots & a_{mn} \end{pmatrix}
$$

$$
f(x) = \begin{cases} x^2 & x \ge 0 \\ -x & x < 0 \end{cases}
$$

## 不带美元符号的公式环境

\begin{align}
(x + y)^2 &= x^2 + 2xy + y^2 \\
(x - y)^2 &= x^2 - 2xy + y^2
\end{align}

## 化学式

$$
\ce{2H2 + O2 -> 2H2O}
$$

行内也可以写$\ce{CO2 + C <=> 2CO}$。

## 流程图

```mermaid
flowchart TD
    A[打开文稿] --> B{有没有公式}
    B -- 有 --> C[排版公式]
    B -- 没有 --> D[直接显示]
    C --> D
```

## 状态图

```mermaid
stateDiagram-v2
    [*] --> 编辑
    编辑 --> 预览: 轻点眼睛按钮
    预览 --> 编辑: 再点一次
    编辑 --> [*]
```

文档到这里结束。
